# raspberry provisioning toolkit — the macOS-side, all-Nix companion to the in-tree
# firmware-secrets capsule (modules/features/firmware-secrets/, formerly the
# nix-firmware-secrets flake). Returns three `writeShellApplication`s
# (shellcheck'd at `nix flake check`), wired as flake apps in modules/parts/packages.nix:
#
#   nix run .#raspberry-flash       — acquire image (--release download / --image / build)
#                                 + verified dd + auto-plant (fresh reflash)
#   nix run .#raspberry-provision   — plant token/wifi onto a mounted card (update either)
#   nix run .#raspberry-wifi-creds  — emit a wpa_supplicant.conf from the hand-placed Wi-Fi
#                                 roster (§ THE ROSTER below), or from --ssid (repeatable:
#                                 first = preferred AP, the rest are ranked fallbacks)
#
# A rotated connector token goes into the vault with agenix itself (docs/secrets-and-keychain.md
# § 1), not a wrapper of ours.
#
# These are the ONLY supported way to provision an SD card, so the runbook is
# executable, not prose. Design notes:
#   * The SD card's FAT FIRMWARE partition is the one thing macOS can write, so it
#     carries the secrets a fresh flash needs (host-key-independent — see the module
#     and hosts/raspberry.nix for why NOT agenix).
#   * macOS-only tools are called by absolute path (house style);
#     age/zstd/grep/etc. are pinned via runtimeInputs.
#   * The token vault (secrets/cloudflared-token.age) is read from the WORKING TREE
#     (run these from the repo root) so a freshly re-encrypted token is
#     planted without a rebuild.
{
  callPackage,
  writeShellApplication,
  age,
  zstd,
  coreutils,
  gnugrep,
  gnused,
  gawk,
  gh,
  gitMinimal,
  jq,
  orgName,
  repoName,
}:
let
  operatorKey = "$HOME/.ssh/id_ed25519";
  # The conf RENDERER (encoding, validation, ranking) lives apart so the Linux check
  # raspberry-wifi-conf can parse its output with the real wpa_supplicant; this file
  # keeps only the macOS half (roster, Keychain).
  confRenderer = callPackage ./raspberry-wifi-conf.nix { };
  vault = "secrets/cloudflared-token.age";

  # Shared: echo the mount point of the FAT volume named FIRMWARE, or fail.
  firmwareMountFn = ''
    firmware_mount() {
      local mp
      mp=$(/usr/sbin/diskutil info -plist FIRMWARE 2>/dev/null \
            | /usr/bin/plutil -extract MountPoint raw - 2>/dev/null) || true
      if [ -z "''${mp:-}" ] || [ "$mp" = "(null)" ] || [ ! -d "$mp" ]; then
        echo "raspberry: FIRMWARE partition not mounted — insert a freshly-flashed raspberry card." >&2
        return 1
      fi
      printf '%s\n' "$mp"
    }
  '';

  # Shared: require CWD to be the repo root (the vault must be reachable).
  requireRepoRootFn = ''
    require_repo_root() {
      if [ ! -f "${vault}" ]; then
        echo "raspberry: run this from the nix-config repo root (${vault} not found here)." >&2
        return 1
      fi
    }
  '';

  # Shared: decrypt secrets/cloudflared-token.age with the operator SSH key.
  # age prompts on /dev/tty for an encrypted key — that fails in agent/non-TTY
  # shells ("/dev/tty: device not configured"), which is exactly how a reflash
  # often runs. Order:
  #   1) unencrypted key → age -d directly
  #   2) TTY available → age prompts natively on /dev/tty
  #   3) no TTY (macOS) → osascript hidden dialog, temp-unlock a key copy via
  #      ssh-keygen -p, age -d, then wipe the copy (never log the passphrase)
  decryptVaultFn = ''
        decrypt_operator_vault() {
          # $1 = destination path for plaintext (TUNNEL_TOKEN=…)
          local dest="''${1:?}"
          local key="${operatorKey}"
          local vault_path="${vault}"
          local tmpkey="" pass=""

          if [ ! -f "$key" ]; then
            echo "raspberry: operator key not found: $key" >&2
            return 1
          fi
          if [ ! -f "$vault_path" ]; then
            echo "raspberry: vault not found: $vault_path (run from repo root)." >&2
            return 1
          fi

          _raspberry_vault_cleanup() {
            if [ -n "''${tmpkey:-}" ] && [ -f "$tmpkey" ]; then
              # Best-effort overwrite then unlink (macOS has no shred by default).
              /bin/dd if=/dev/urandom of="$tmpkey" bs=1024 count=4 conv=notrunc >/dev/null 2>&1 || true
              rm -f "$tmpkey"
            fi
            unset pass tmpkey 2>/dev/null || true
          }

          # Unencrypted private key: no passphrase needed.
          if SSH_ASKPASS_REQUIRE=force SSH_ASKPASS=/usr/bin/false DISPLAY=dummy \
            /usr/bin/ssh-keygen -y -f "$key" </dev/null >/dev/null 2>&1; then
            age -d -i "$key" "$vault_path" >"$dest"
            return 0
          fi

          # Encrypted key + real TTY: let age prompt (never capture the passphrase).
          # PROBE BY OPENING, not by `-r`/`-w` (2026-09-21): /dev/tty always exists
          # and is 0666, so the permission test passes in a process with NO
          # controlling terminal (Claude Code's Bash tool, `nohup … &`, launchd),
          # where open(2) then fails with ENXIO "Device not configured". That
          # made age die on the "real TTY" branch and the osascript fallback below
          # was never reached — measured on a raspberry-flash run that wrote the
          # image fine and then planted an EMPTY cloudflared-token. Opening the
          # device is the only test that answers the question being asked.
          if ( : </dev/tty ) 2>/dev/null && ( : >/dev/tty ) 2>/dev/null; then
            # age reads the passphrase from the controlling terminal.
            if age -d -i "$key" "$vault_path" >"$dest" </dev/tty 2>/dev/tty; then
              return 0
            fi
            echo "raspberry: vault decrypt failed (wrong passphrase or corrupt vault?)." >&2
            return 1
          fi

          # No TTY (Claude Code Bash, launchd, piped CI, …): macOS GUI prompt.
          if [ ! -x /usr/bin/osascript ]; then
            echo "raspberry: operator key is passphrase-protected and no TTY is available." >&2
            echo "raspberry: re-run in Terminal.app, or unlock is not possible headless here." >&2
            return 1
          fi

          # EXACTLY ONE `on error` handler: a second one (e.g. a dedicated
          # `on error number -128` for Cancel) is a hard AppleScript syntax
          # error — osascript rejects the whole script with "Expected end but
          # found on", so `pass` comes back empty and every GUI unlock reports a
          # bogus "cancelled". Cancel already surfaces as an empty result here.
          pass=$(/usr/bin/osascript <<'APPLESCRIPT'
    try
      text returned of (display dialog "Passphrase for ~/.ssh/id_ed25519" & return & "(decrypts the raspberry Cloudflare tunnel token vault)" with title "raspberry-provision" default answer "" with hidden answer buttons {"Cancel", "OK"} default button "OK")
    on error
      return ""
    end try
    APPLESCRIPT
    ) || true

          if [ -z "''${pass:-}" ]; then
            echo "raspberry: vault decrypt cancelled (no passphrase)." >&2
            return 1
          fi

          # Explicit cleanup only — do NOT install EXIT/RETURN traps here: raspberry-flash
          # already owns EXIT for its image tmpdir, and a nested trap would clobber it.
          tmpkey=$(mktemp "''${TMPDIR:-/tmp}/raspberry-opkey.XXXXXX")
          /bin/cp "$key" "$tmpkey"
          /bin/chmod 600 "$tmpkey"
          # Unlock a throwaway copy (empty passphrase) so age needs no TTY.
          # -P is briefly visible in ps(1); accepted for this short-lived GUI path.
          if ! /usr/bin/ssh-keygen -p -f "$tmpkey" -P "$pass" -N "" -q; then
            echo "raspberry: wrong passphrase (or ssh-keygen could not unlock the key)." >&2
            _raspberry_vault_cleanup
            return 1
          fi
          unset pass

          if ! age -d -i "$tmpkey" "$vault_path" >"$dest"; then
            echo "raspberry: vault decrypt failed after unlock." >&2
            _raspberry_vault_cleanup
            return 1
          fi
          _raspberry_vault_cleanup
          return 0
        }
  '';

  wifi-creds = writeShellApplication {
    name = "raspberry-wifi-creds";
    # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path (audited 2026-11-28).
    inheritPath = false;
    runtimeInputs = [
      coreutils
      gnused
      gawk
      jq
      gnugrep
    ];
    text = ''
      # Emit a wpa_supplicant.conf for raspberry. With no arguments it emits the operator's
      # Wi-Fi ROSTER (below); --current emits the one network this Mac is on.
      #
      # --ssid is REPEATABLE. Each one opens a new network={} block and the --psk
      # that FOLLOWS it belongs to it; blocks are emitted in the order given and
      # carry a descending `priority=`, so the first --ssid is the one raspberry
      # prefers and the rest are fallbacks. A lone single-block network gets no
      # priority line (there is nothing to rank).
      #
      # WHY FALLBACKS ARE WORTH THE COMPLEXITY: raspberry is headless, and its only REMOTE
      # route in is the Cloudflare tunnel (local.lanRecovery is LAN-only) — which needs
      # WORKING INTERNET, not merely a LAN. One
      # network={} therefore makes its single AP a single point of failure whose
      # recovery is a physical SD-card pull (~40 min,
      # docs/raspberry-sd-flashing-runbook.md). A second block is the difference
      # between "the router got reset" and that trip to the shelf. Measured
      # 2026-09-22: a two-block config failed over to the backup AP in ~6 s.
      #
      # Prints to stdout. raspberry-provision takes it as a FILE, not a pipe: see its
      # usage line (`--wifi-conf FILE`).
      ssids=()
      psks=()
      secs=()
      bands=()
      roles=()
      country=""
      current=""
      # A new --ssid opens a block with EMPTY psk/security/band slots; --psk,
      # --security and --band fill the slots of the most recent one. --psk before
      # any --ssid is the auto-detect case (one network, this Mac's), so it seeds
      # slot 0.
      new_block() { ssids+=("$1"); psks+=(""); secs+=(""); bands+=(""); roles+=(""); }
      while [ $# -gt 0 ]; do
        case "$1" in
          --ssid) new_block "''${2:?}"; shift 2 ;;
          --psk | --security | --band)
            if [ ''${#ssids[@]} -eq 0 ]; then new_block ""; fi
            last=$((''${#ssids[@]} - 1))
            case "$1" in
              --psk) psks[last]="''${2:?}" ;;
              --security) secs[last]="''${2:?}" ;;
              --band) bands[last]="''${2:?}" ;;
            esac
            shift 2 ;;
          --country) country="''${2:?}"; shift 2 ;;
          --current) current=1; shift ;;
          -h | --help) echo "usage: raspberry-wifi-creds [--ssid SSID [--psk PSK] [--security wpa2|wpa3|transition] [--band any|2.4|5]]... [--current] [--country CC]"; exit 0 ;;
          *) echo "raspberry-wifi-creds: unknown argument: $1" >&2; exit 1 ;;
        esac
      done
      # ---- THE ROSTER ------------------------------------------------------------
      # Which networks, in which order, is the operator's DATA, so it is read at run
      # time from a hand-placed file and never baked into this public flake (the global
      # no-data rule). The same lane as the hand-placed git include: an XDG path the
      # operator symlinks into Drive's Machine Config folder, overridable per run:
      #   RASPBERRY_WIFI_ROSTER   (default: $XDG_CONFIG_HOME/nix-config/raspberry-wifi-roster.json)
      # Shape, ORDERED most-preferred FIRST (array order IS `priority=`; `role` is a
      # label for the human reading the card, never consulted for ranking):
      #   {"country":"CA",
      #    "networks":[{"ssid":"<house AP>","role":"primary"},
      #                {"ssid":"<phone hotspot>","role":"failover",
      #                 "security":"wpa3","band":"2.4"}]}
      # Optional: top-level `country` (else --country, else this Mac's locale, else
      # US); per network `security` = wpa2 (default) | wpa3 | transition (SAE block +
      # WPA2 fallback block) and `band` = any (default) | 2.4 | 5 (a freq_list). The
      # renderer (packages/raspberry-wifi-conf.py) owns what each emits.
      # SSIDs only: the PSKs stay in the Keychain, read below.
      #
      # FAIL CLOSED when it is missing. The old default, "whatever Wi-Fi THIS MAC is on",
      # is how the two-network ladder was lost on the 2026-10-01 reflash, so an absent
      # roster is an error naming the path, not a silent one-AP card. --current is the
      # explicit way to ask for that card; --ssid replaces the roster for one run.
      roster="''${RASPBERRY_WIFI_ROSTER:-''${XDG_CONFIG_HOME:-$HOME/.config}/nix-config/raspberry-wifi-roster.json}"
      if [ ''${#ssids[@]} -eq 0 ] && [ -z "$current" ]; then
        if [ ! -r "$roster" ]; then
          echo "raspberry-wifi-creds: no Wi-Fi roster at $roster" >&2
          echo "  create it (symlinked into Drive), most-preferred network FIRST:" >&2
          echo '    {"networks":[{"ssid":"<house AP>","role":"primary"},{"ssid":"<hotspot>","role":"failover"}]}' >&2
          echo "  or pass --ssid (repeatable) for a one-off, or --current for this Mac's network." >&2
          exit 1
        fi
        # Validated BEFORE anything is read or printed: a roster that parses but holds a
        # blank or non-string SSID would otherwise plant a block that cannot associate.
        # The VALUES of security/band are the renderer's to judge (it names the bad
        # network); only their JSON types are checked here.
        if ! jq -e '(.networks | type == "array" and length > 0)
                    and ((.country // "") | type == "string")
                    and all(.networks[]; (.ssid | type == "string" and length > 0)
                      and all(.security, .band; . == null or type == "string" or type == "number"))' \
             "$roster" >/dev/null 2>&1; then
          echo "raspberry-wifi-creds: $roster is not a valid roster: need a non-empty .networks array whose every entry has a non-empty string .ssid." >&2
          exit 1
        fi
        # NUL-delimited, so an SSID is taken byte-for-byte whatever it contains.
        while IFS= read -r -d "" s; do new_block "$s"; done \
          < <(jq --raw-output0 '.networks[].ssid' "$roster")
        i=0
        while IFS= read -r -d "" r && IFS= read -r -d "" sec && IFS= read -r -d "" band; do
          roles[i]="$r" secs[i]="$sec" bands[i]="$band"
          i=$((i + 1))
        done < <(jq --raw-output0 '.networks[] | ((.role // ""), (.security // ""), (.band // "")) | tostring' "$roster")
        if [ -z "$country" ]; then country=$(jq -r '.country // ""' "$roster"); fi
      fi

      if [ ''${#ssids[@]} -eq 0 ]; then new_block ""; fi

      # Only reached with --current, or a --psk given before any --ssid.
      if [ -z "''${ssids[0]}" ]; then
        wifi_dev=$(/usr/sbin/networksetup -listallhardwareports \
          | awk '/Wi-Fi/{getline; print $2; exit}')
        wifi_dev="''${wifi_dev:-en0}"
        # Modern macOS gates `networksetup -getairportnetwork` behind Location
        # privacy (it lies "not associated"); `ipconfig getsummary` reports the SSID
        # without that. Fall back to networksetup if ipconfig ever comes up empty.
        ssids[0]=$(/usr/sbin/ipconfig getsummary "$wifi_dev" 2>/dev/null \
          | sed -n 's/^[[:space:]]*SSID : //p' | head -1)
        if [ -z "''${ssids[0]}" ]; then
          ssids[0]=$(/usr/sbin/networksetup -getairportnetwork "$wifi_dev" \
            | sed 's/^Current Wi-Fi Network: //')
        fi
      fi

      # Every block needs a resolvable SSID and PSK before anything is printed —
      # a half-written conf that plants cleanly and then cannot associate is the
      # failure this tool exists to prevent.
      for i in "''${!ssids[@]}"; do
        case "''${ssids[i]}" in
          "" | *"not associated"* | *"not currently"*)
            echo "raspberry-wifi-creds: could not determine the current Wi-Fi SSID; pass --ssid (and --psk)." >&2
            exit 1 ;;
        esac

        # PSK: --psk wins; else read it from the keychain for this SSID (may prompt
        # for keychain auth). Band-split networks (e.g. a separate '<name>-5G') can
        # be saved under a different name than the one you flash — pass --ssid/--psk
        # then.
        if [ -z "''${psks[i]}" ]; then
          # `cur`, not the array element inline: inside a Nix indented string a
          # doubled apostrophe is an escape marker, so an apostrophe written
          # immediately before an escaped interpolation is swallowed as part of it
          # and the interpolation becomes REAL Nix. nixfmt then reformats the
          # expression into the middle of the message, which is how this was caught.
          # A braceless `$cur` cannot collide. (The same trap is why this comment
          # spells the characters out instead of showing them.)
          cur="''${ssids[i]}"
          if ! psks[i]=$(/usr/bin/security find-generic-password -wa "$cur" 2>/dev/null) || [ -z "''${psks[i]}" ]; then
            echo "raspberry-wifi-creds: no saved password for '$cur' in the keychain; pass --psk." >&2
            exit 1
          fi
        fi
      done

      if [ -z "$country" ]; then
        country=$(/usr/bin/defaults read -g AppleLocale 2>/dev/null | sed 's/.*_//' | cut -c1-2)
        [ -n "$country" ] || country="US"
      fi

      # Encoding, validation and ranking are the renderer's (packages/raspberry-wifi-conf.py,
      # parsed by the real wpa_supplicant in checks.<system>.raspberry-wifi-conf). It
      # validates EVERY block before printing anything and exits 6 naming the bad one,
      # since wpa_supplicant drops the whole file over one bad block. Records go
      # NUL-delimited on stdin: printf is a bash builtin, so no PSK reaches an argv.
      for i in "''${!ssids[@]}"; do
        printf '%s\0' "''${ssids[i]}" "''${psks[i]}" "''${secs[i]}" "''${bands[i]}" "''${roles[i]}"
      done | ${confRenderer}/bin/raspberry-wifi-conf --country "$country"
    '';
  };

  provision = writeShellApplication {
    name = "raspberry-provision";
    # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path (audited 2026-11-28).
    inheritPath = false;
    runtimeInputs = [
      age
      coreutils
      gnugrep
    ];
    text = ''
      # Plant the connector token and/or Wi-Fi config onto the mounted FIRMWARE
      # partition of a raspberry SD card. Default --all; --token / --wifi for updates.
      ${firmwareMountFn}
      ${requireRepoRootFn}

      what="all"
      wifi_conf=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --token) what="token"; shift ;;
          --wifi) what="wifi"; shift ;;
          --all) what="all"; shift ;;
          --wifi-conf) wifi_conf="''${2:?}"; shift 2 ;;
          -h | --help) echo "usage: raspberry-provision [--all|--token|--wifi] [--wifi-conf FILE]"; exit 0 ;;
          *) echo "raspberry-provision: unknown argument: $1" >&2; exit 1 ;;
        esac
      done

      mnt=$(firmware_mount)

      if [ "$what" = "token" ] || [ "$what" = "all" ]; then
        require_repo_root
        ${decryptVaultFn}
        decrypt_operator_vault "$mnt/cloudflared-token"
        if ! grep -q '^TUNNEL_TOKEN=' "$mnt/cloudflared-token"; then
          echo "raspberry-provision: decrypted token is malformed (no TUNNEL_TOKEN= line)." >&2
          exit 1
        fi
        echo "raspberry-provision: planted cloudflared-token."
      fi

      if [ "$what" = "wifi" ] || [ "$what" = "all" ]; then
        # Built BESIDE the card's copy and renamed over it only once valid. A bare
        # `> "$mnt/wpa_supplicant.conf"` truncates the card's working conf BEFORE the
        # generator runs, so any failure (no roster, a missing Keychain PSK) left a
        # card with an EMPTY Wi-Fi config — worse than not running at all.
        staged="$mnt/wpa_supplicant.conf.new"
        if [ -n "$wifi_conf" ]; then
          cp "$wifi_conf" "$staged"
        elif ! ${wifi-creds}/bin/raspberry-wifi-creds > "$staged"; then
          rm -f "$staged"
          echo "raspberry-provision: Wi-Fi conf NOT generated; the card's existing wpa_supplicant.conf is untouched." >&2
          exit 1
        fi
        if ! grep -q '^country=' "$staged"; then
          rm -f "$staged"
          echo "raspberry-provision: wpa_supplicant.conf missing a country= line (radio stays blocked)." >&2
          exit 1
        fi
        mv -f "$staged" "$mnt/wpa_supplicant.conf"
        echo "raspberry-provision: planted wpa_supplicant.conf."
      fi

      sync
      /usr/bin/osascript -e 'display notification "FIRMWARE partition provisioned" with title "raspberry"' >/dev/null 2>&1 || true
      echo "raspberry-provision: done ($mnt). Eject and boot the Pi."
    '';
  };

  flash = writeShellApplication {
    name = "raspberry-flash";
    runtimeInputs = [
      zstd
      coreutils
      gnused
      gh
      # For the provenance line below — the attestation's own JSON is the only place
      # the bound nix-config commit exists on the operator's side.
      jq
      # --release reads the checkout's origin to tell the operator's fleet from a fork.
      gitMinimal
    ];
    text = ''
            # Fresh reflash: acquire the image → decompress → verified dd → auto-plant.
            # Three ways to acquire it, in precedence order:
            #   --image FILE.img.zst  a prebuilt image on disk (skips build/download)
            #   --release             download the latest CI-built image from the
            #                         installer-latest GitHub release (needs `gh` auth; NO
            #                         Nix, NO aarch64-linux builder — the Mac path)
            #   (default)             `nix build` the sdImage. With the kattakath Cachix
            #                         warm this substitutes the kernel/intermediates, but
            #                         the final image assembly still needs an aarch64-linux
            #                         builder — so on the Mac, prefer --release (CI-prebuilt).
            #   --repo OWNER/NAME     whose installer-latest --release downloads. Without it,
            #                         --release takes the fleet's own repo and REFUSES unless
            #                         this checkout's origin is that repo (see below).
            ${firmwareMountFn}

            disk=""
            image=""
            use_release=""
            release_repo=""
            wifi_conf=""
            # Collected verbatim and handed to raspberry-wifi-creds in ORDER: --ssid is
            # repeatable there (first = preferred, rest = fallbacks), and flattening
            # the pairs here would silently drop every AP but one.
            wc_args=()
            country=""
            while [ $# -gt 0 ]; do
              case "$1" in
                --disk) disk="''${2:?}"; shift 2 ;;
                --image) image="''${2:?}"; shift 2 ;;
                --release) use_release=1; shift ;;
                --repo) release_repo="''${2:?}"; shift 2 ;;
                --wifi-conf) wifi_conf="''${2:?}"; shift 2 ;;
                --ssid) wc_args+=(--ssid "''${2:?}"); shift 2 ;;
                --psk) wc_args+=(--psk "''${2:?}"); shift 2 ;;
                --current) wc_args+=(--current); shift ;;
                --country) country="''${2:?}"; shift 2 ;;
                -h | --help) echo "usage: raspberry-flash --disk /dev/diskN [--image FILE.img.zst | --release [--repo OWNER/NAME]] [--wifi-conf FILE | [--ssid SSID [--psk PSK]]... [--current] [--country CC]]"; exit 0 ;;
                *) echo "raspberry-flash: unknown argument: $1" >&2; exit 1 ;;
              esac
            done
            case "$disk" in
              "") echo "raspberry-flash: --disk /dev/diskN is required." >&2; exit 1 ;;
              /dev/disk0 | disk0) echo "raspberry-flash: refusing to write the internal disk0." >&2; exit 1 ;;
              /dev/disk*) : ;;
              *) echo "raspberry-flash: --disk must be /dev/diskN." >&2; exit 1 ;;
            esac

            # ---- WHOSE IMAGE --release FLASHES (public-user safety) --------------------
            # The installer-latest image is the operator's LIVE Pi: it trusts the operator's
            # SSH keys. A fork that never changed orgName/repoName would still download it,
            # and the card it writes would let the OPERATOR in, not the person flashing it.
            # So without an explicit --repo, --release runs only from a checkout whose origin
            # IS the fleet repo this tool was built for (${orgName}/${repoName}, from the
            # flake's identity). Checked before anything is read, downloaded or written.
            if [ -n "$release_repo" ] && [ -z "$use_release" ]; then
              echo "raspberry-flash: --repo only applies to --release." >&2; exit 1
            fi
            if [ -n "$use_release" ] && [ -z "$release_repo" ]; then
              fleet_repo="${orgName}/${repoName}"
              origin=$(git config --get remote.origin.url 2>/dev/null || true)
              origin_repo=$(printf '%s\n' "$origin" \
                | sed -E 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)##; s#\.git$##; s#/$##')
              if [ "''${origin_repo,,}" != "''${fleet_repo,,}" ]; then
                echo "raspberry-flash: REFUSING --release: this checkout's origin (''${origin:-none})" >&2
                echo "  is not $fleet_repo, whose installer-latest image is that fleet's LIVE Pi and" >&2
                echo "  trusts ITS operator's SSH keys, not yours." >&2
                echo "  Flash your own fork's release:    --release --repo <you>/<your-repo>" >&2
                echo "  Or knowingly take the fleet's:    --release --repo $fleet_repo" >&2
                echo "  Forking? docs/how-to/fork-this-fleet.md § Running your own Pi." >&2
                exit 1
              fi
              release_repo="$fleet_repo"
            fi

            tmp=$(mktemp -d)
            trap 'rm -rf "$tmp"' EXIT

            # Wi-Fi FIRST, before anything is downloaded or written: the roster is a
            # hand-placed file that can be missing (raspberry-wifi-creds § THE ROSTER), and
            # finding that out AFTER the dd would leave a wiped card. With no Wi-Fi args
            # this is the roster; --ssid/--current replace it.
            if [ -z "$wifi_conf" ]; then
              wifi_conf="$tmp/wpa.conf"
              if [ -n "$country" ]; then wc_args+=(--country "$country"); fi
              ${wifi-creds}/bin/raspberry-wifi-creds "''${wc_args[@]}" > "$wifi_conf"
            fi

            if [ -n "$image" ] && [ -n "$use_release" ]; then
              echo "raspberry-flash: --image and --release are mutually exclusive." >&2; exit 1
            fi
            if [ -z "$image" ] && [ -n "$use_release" ]; then
              echo "raspberry-flash: downloading the latest prebuilt raspberry image ($release_repo installer-latest release)…"
              # Pick by updatedAt (newest wins), not shell glob order. installer-latest is
              # a rolling slot that can briefly hold multiple nixos-sd-image-*.img.zst
              # names (nixpkgs rev in the basename); alphabetical $1 would flash the
              # OLDEST — e.g. a pre-key-rotate image — and lock the operator out.
              # Download only that one asset (multi-GB). The publish path also retires
              # stale assets; this is defense in depth for residual multi-asset slots.
              asset=$(gh release view installer-latest -R "$release_repo" --json assets \
                --jq '[.assets[] | select(.name | test("^nixos-sd-image-.*\\.img\\.zst$"))]
                      | if length == 0 then empty else sort_by(.updatedAt) | last | .name end')
              if [ -z "''${asset:-}" ]; then
                echo "raspberry-flash: no raspberry image asset found on installer-latest." >&2
                exit 1
              fi
              echo "raspberry-flash: selected asset: $asset"
              gh release download installer-latest -R "$release_repo" \
                -p "$asset" -D "$tmp" --clobber
              image="$tmp/$asset"
              [ -f "$image" ] || { echo "raspberry-flash: download failed: $image" >&2; exit 1; }

              # ---- PROVENANCE GATE: prove the bytes before decompressing them ---------
              # Until 2026-09-30 this path went download -> zstd -d -> dd with NO
              # integrity check at all. CLAUDE.md's "verified dd" verifies the WRITE (the
              # byte count), not the ARTIFACT — and that wording read as cover for a gap
              # that was really there.
              #
              # build-installers-impl.yml now signs the image with a GitHub OIDC identity
              # (actions/attest-build-provenance). This verifies that signature BEFORE
              # zstd touches the file, so a tampered or wrong-provenance asset fails while
              # it is still inert bytes on disk rather than mid-way through a multi-GB write
              # to a block device.
              #
              # --repo pins WHICH repo's workflow may have produced it: an attestation
              # from another repo is rejected even though it is validly signed.
              # BRACES ARE LOAD-BEARING. Written as `$asset…` this was a FATAL
              # unbound-variable error under `set -u`: the ellipsis is multibyte and
              # bash took its bytes as part of the identifier, so the name became
              # `asset…` and the flash died on its first run -- after the download, at
              # the line that was supposed to protect the write.
              echo "raspberry-flash: verifying build provenance of ''${asset}…"
              # `--format json` so ONE verification serves both purposes: its EXIT STATUS is
              # still the gate (a failure below is fatal exactly as it was before), and its
              # payload is the only place the operator's side can learn WHICH nix-config commit
              # these bytes are bound to. A second `verify` call just to read the JSON would
              # re-hash 1.7 GB for nothing. The trade, stated: on SUCCESS gh now prints nothing
              # of its own (its whole report IS the JSON we captured), which the line below
              # replaces with strictly more information. On FAILURE gh still writes to stderr,
              # so the diagnosis is unchanged.
              if ! gh attestation verify "$image" --repo "$release_repo" \
                   --format json > "$tmp/attestation.json"; then
                echo "" >&2
                echo "raspberry-flash: PROVENANCE VERIFICATION FAILED for $asset." >&2
                echo "  The asset is NOT provably built by $release_repo's" >&2
                echo "  installer workflow. REFUSING to decompress or flash it." >&2
                echo "" >&2
                echo "  If this image predates provenance (added 2026-09-30), re-run the" >&2
                echo "  build-installers workflow to republish it attested. Do NOT bypass" >&2
                echo "  this to flash an unverified image: the card becomes a live," >&2
                echo "  Access-gated fleet host." >&2
                exit 1
              fi

              # ---- SAY WHICH nix-config COMMIT THE ATTESTATION BINDS -------------------
              # The signature has bound the workflow run — and through it the commit — since
              # #697/#719, but that fact reached no human: `provenance OK` proved the bytes were
              # OURS without ever saying which REVISION of ours. The published filename now
              # carries `-cfg-<rev>` as well (build-installers-impl.yml), and the two are
              # deliberately independent: a filename is a label anyone can retype, this one is
              # signed.
              #
              # THE PATH WAS MEASURED, NOT GUESSED — on the live installer-latest asset
              # (sha256:b4be766b…, run 37077094075):
              #   .[0].verificationResult.statement.predicate.buildDefinition
              #       .resolvedDependencies[].digest.gitCommit
              # Two neighbours look right and are not: `externalParameters` carries only the
              # workflow's {ref,repository,path} with NO commit anywhere in it, and
              # `runDetails.metadata.invocationId` is the run URL, not the commit.
              #
              # FAIL SOFT, deliberately — the inverse trade from the gate above. Verification has
              # ALREADY passed by the time this runs, so a missing field, a shape change in a
              # future gh, or a truncated file must never abort a flash over a cosmetic line.
              # Every read is guarded and "no answer" is a valid answer.
              bound=""
              run_id=""
              if [ -s "$tmp/attestation.json" ]; then
                bound=$(jq -r '[ .[0].verificationResult.statement.predicate.buildDefinition.resolvedDependencies[]?
                                 | select(.digest.gitCommit) | .digest.gitCommit ] | first // empty' \
                          "$tmp/attestation.json" 2>/dev/null) || bound=""
                run_id=$(jq -r '.[0].verificationResult.statement.predicate.runDetails.metadata.invocationId // empty' \
                          "$tmp/attestation.json" 2>/dev/null) || run_id=""
                # .../actions/runs/<id>/attempts/<n>  ->  <id>
                run_id="''${run_id##*/runs/}"
                run_id="''${run_id%%/*}"
              fi
              if [ -n "$bound" ]; then
                echo "raspberry-flash: provenance OK (nix-config ''${bound:0:7}, run ''${run_id:-unknown})"
              else
                # NOT an error, and worded so it cannot read as one: the gate above PASSED. Say
                # the label is missing rather than implying the proof was weaker.
                echo "raspberry-flash: provenance OK (attestation named no bound commit — cosmetic only)"
              fi
            fi
            if [ -z "$image" ]; then
              echo "raspberry-flash: building the sdImage (needs an aarch64-linux builder — see --release)…"
              # TTL 0: an earlier query's 404 must not outlive the Cachix warm-up
              # and turn this fetch into a local build (docs/map/hosts.md).
              out=$(nix build --no-link --print-out-paths --narinfo-cache-negative-ttl 0 \
                ".#nixosConfigurations.raspberry.config.system.build.sdImage")
              set -- "$out"/sd-image/*.img.zst
              image="$1"
            fi
            [ -f "$image" ] || { echo "raspberry-flash: image not found: $image" >&2; exit 1; }

            echo "raspberry-flash: decompressing $image …"
            zstd -d -q -f "$image" -o "$tmp/raspberry.img"
            size=$(/usr/bin/stat -f%z "$tmp/raspberry.img")

            model=$(/usr/sbin/diskutil info "$disk" | sed -n 's/.*Device \/ Media Name: *//p')
            human=$(/usr/sbin/diskutil info "$disk" | sed -n 's/.*Disk Size: *\([^(]*\).*/\1/p')
            # $model/$human are hardware-reported diskutil metadata, not fixed
            # strings — passed via env + AppleScript's `system attribute`, never
            # interpolated into the AppleScript source, so a crafted media-name
            # (e.g. embedding a `"`) can't break out of the string literal.
            if ! DISK_CONFIRM_DEVICE="$disk" DISK_CONFIRM_MODEL="$model" DISK_CONFIRM_SIZE="$human" \
              /usr/bin/osascript <<'APPLESCRIPT' >/dev/null 2>&1
      set diskName to system attribute "DISK_CONFIRM_DEVICE"
      set modelName to system attribute "DISK_CONFIRM_MODEL"
      set humanSize to system attribute "DISK_CONFIRM_SIZE"
      display dialog "Flash to " & diskName & " (" & modelName & ", " & humanSize & ")?" & return & "This ERASES the card." buttons {"Cancel", "Flash"} default button "Cancel" with icon caution
      APPLESCRIPT
            then
              echo "raspberry-flash: cancelled."; exit 1
            fi

            /usr/sbin/diskutil unmountDisk "$disk"
            rdisk=$(printf '%s' "$disk" | sed 's|/dev/disk|/dev/rdisk|')
            echo "raspberry-flash: writing $size bytes to $rdisk (several minutes)…"
            sudo -v
            ddlog=$(sudo /bin/dd "if=$tmp/raspberry.img" "of=$rdisk" bs=4m 2>&1)
            echo "$ddlog"
            copied=$(printf '%s\n' "$ddlog" | sed -n 's/^\([0-9]*\) bytes transferred.*/\1/p')
            if [ "$copied" != "$size" ]; then
              echo "raspberry-flash: WRITE INCOMPLETE ($copied != $size bytes) — do NOT boot; re-run." >&2
              exit 1
            fi
            sync
            # macOS auto-mounts FIRMWARE the moment dd closes the device and writes
            # .fseventsd/.Spotlight-V100 into it, which made every read-back below fail at
            # byte 8,390,660, 2,052 bytes into FIRMWARE (study R12; runbook §4b). Unmount
            # at the earliest point so macOS stops writing before cmp reads. It cannot undo
            # a write macOS already made in the gap, so a mismatch inside FIRMWARE still
            # needs the runbook's manual confirmation. A failed unmount only warns: the
            # read-back still runs, and its verdict is the one that counts.
            if ! /usr/sbin/diskutil unmountDisk "$disk"; then
              echo "raspberry-flash: could not unmount $disk before the read-back; a FIRMWARE mismatch may be macOS, not the card." >&2
            fi
            echo "raspberry-flash: dd reported $copied bytes. Reading the card back…"

            # ---- READ-BACK VERIFICATION -------------------------------------------
            # A BYTE COUNT IS NOT A VERIFICATION, and this cost a server. Until this
            # block existed, the line above said "verified full write" on the strength
            # of dd's own report — i.e. that dd BELIEVES it wrote N bytes, never that
            # the card HOLDS them. A card that accepts writes and stores them wrong
            # (failing or counterfeit flash) passes that check cleanly.
            #
            # MEASURED CONSEQUENCE, 2026-10-02: raspberry booted from a card flashed this
            # way and its ext4 rootfs was corrupt from the FIRST MOUNT —
            #   First error time:      epoch + 5s
            #   First error function:  ext4_validate_block_bitmap   EFSCORRUPTED
            #   Last checked:          1980  (never fsck'd)
            #   FS Error count:        82
            # Corruption in the BLOCK BITMAP at first mount is a damaged image on
            # disk, not wear from use. It served for 23 hours accumulating errors
            # while every check in this repo stayed green, then blocked its own
            # deploy and needed a forced fsck. The flash step reported success.
            #
            # So: hash what the card actually returns over the region we wrote, and
            # compare it to the image. `/dev/rdisk` is the RAW character device (no
            # buffer cache), which is what makes this a read of the MEDIA rather than
            # a read of the page cache that still holds what we just wrote.
            #
            # `cmp`, NOT two hashes. It fails at the FIRST differing byte and prints
            # the offset, which is diagnostic — "differs at byte 4198400" tells you
            # where the card went wrong; two mismatched hashes tell you only that it
            # did. Streaming both sides also avoids reading the card twice.
            #
            # `head -c "$size"` bounds the read: the card is LARGER than the image, so
            # an unbounded cmp runs past the image end and reports EOF as a failure.
            if ! sudo /bin/dd "if=$rdisk" bs=4m 2>/dev/null \
                 | head -c "$size" \
                 | cmp - "$tmp/raspberry.img"; then
              echo "raspberry-flash: READ-BACK MISMATCH — the card does NOT hold the image." >&2
              echo "raspberry-flash: the offset above is where it first differs." >&2
              echo "raspberry-flash: DO NOT BOOT THIS CARD. It accepted the write and stored" >&2
              echo "raspberry-flash: something else — the signature of failing or counterfeit" >&2
              echo "raspberry-flash: flash. Booting it produces a filesystem corrupt before" >&2
              echo "raspberry-flash: Linux ever touches it (measured 2026-10-02)." >&2
              echo "raspberry-flash: Try a DIFFERENT card before re-running." >&2
              exit 1
            fi

            # SAY WHAT WAS COMPARED, NOT "VERIFIED". The old line said "verified full
            # write" on the strength of a byte count, and that word is what made a
            # corrupt card look flashed. This check is strictly stronger and still
            # does NOT prove durability: a card with internal remapping can satisfy
            # one read-back and fail later, and nothing here tests retention. So the
            # claim is bounded to exactly what happened.
            echo "raspberry-flash: read back $size bytes from $rdisk — identical to the image."
            echo "raspberry-flash: (a matching read-back does not prove the card will RETAIN"
            echo "raspberry-flash:  it; it proves the write landed. Durability is untested.)"

            /usr/sbin/diskutil mount "''${disk}s1" >/dev/null 2>&1 || true
            # The Wi-Fi conf was generated before the write (top of this script).
            prov_args=(--all --wifi-conf "$wifi_conf")
            ${provision}/bin/raspberry-provision "''${prov_args[@]}"
            /usr/sbin/diskutil eject "$disk"
            echo "raspberry-flash: done. Insert the card and boot the Pi."
    '';
  };
in
{
  inherit
    wifi-creds
    provision
    flash
    ;
}

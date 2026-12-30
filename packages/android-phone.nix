# Deterministic ADB wired/wireless operator + scrcpy mirroring.
#
# Plus ONE per-app fix that also lives on ADB: `kdeconnect-grants`. Android 10+
# blocks background clipboard reads, so KDE Connect can push Mac -> phone but never
# phone -> Mac. Its documented workaround is two ADB grants (READ_LOGS, so it sees
# the clipboard-changed log line; the overlay app-op, so it can read the clipboard
# then). A reinstall drops both. The Mac side is modules/home/kdeconnect.nix.
#
# adb/scrcpy already do the real work (mDNS discovery, TLS pairing, TCP/IP
# bootstrap) — this wrapper just gives their scattered primitives one
# consistent CLI surface instead of remembering which of six adb subcommands
# to reach for. Deliberately does NOT vendor a third-party pairing tool
# (adb-qr, adb-wifi, …): those add an untrusted dependency for something adb's
# own `mdns`/`pair`/`connect` already do. `adb` is the Android SDK's platform-tools copy
# (hosts/macos.nix "Android: one adb"), a nixpkgs androidenv store path since
# 2026-11-28. modules/home/default.nix passes that platform-tools dir in, and it is the
# DEFAULT: `$ADB` still wins when set, so mobile-mcp, scrcpy and this tool drive the
# same adb either way. It is not a `runtimeInput`, so it never lands on PATH.
#
# `scrcpy` stays resolved from PATH (the Home Manager profile's nixpkgs copy): baking
# its store path in would drag nixpkgs android-tools into this closure as scrcpy's own
# wrapper dependency, the second adb this header avoids.
#
# Nuance this wrapper encodes so you don't have to re-learn it each time:
#   - "pairing port" (Settings > Wireless debugging > Pair device with
#     pairing code) and "connect port" (the main Wireless debugging screen)
#     are DIFFERENT and unrelated — adb pair uses the former, adb connect
#     the latter. `mdns services` distinguishes them via distinct service
#     types (_adb-tls-pairing._tcp vs _adb-tls-connect._tcp).
#   - the connect port changes on Wi-Fi reconnect or device reboot — there
#     is no stable address to hardcode, which is why `connect` auto-resolves
#     from mDNS by default instead of taking a fixed ip:port.
#   - adb's mDNS view can be EMPTY while the phone advertises (stale cache, a blind
#     Bonjour backend). `mdns_raw` then asks macOS's own resolver (`dns-sd`) and
#     connects by ip:port. It NEVER restarts the adb server: tcp:5037 is SHARED
#     (Escrcpy, the emulator, `adb forward` rules), and a kill strands every other
#     client (measured 2026-11-07: Escrcpy stayed dead until relaunched).
#   - adb has NO "unpair"/"forget" primitive — pairing trust can only be
#     revoked ON the device (Settings > Wireless debugging > tap device >
#     Forget). `unpair` here is best-effort: disconnect + jump the device to
#     that settings screen via an intent; it does not fake a real unpair.
{
  writeShellApplication,
  coreutils,
  gnugrep,
  gnused,
  gawk,
  findutils,
  # The SDK's platform-tools dir, passed by modules/home/default.nix. null (the flake's
  # standalone `packages.android-phone`, which carries no licence-gated SDK) falls back
  # to $ADB, then PATH.
  androidPlatformTools ? null,
  lib,
  # Per-device-name video settings for `app` windows, from modules/home/default.nix's
  # androidMirrorProfiles (the source Escrcpy's scopes derive from too). { } (the
  # standalone flake package) gives every device the bare fallback below.
  mirrorProfiles ? { },
}:
let
  defaultAdb = if androidPlatformTools == null then "" else "${androidPlatformTools}/adb";
  # One `name) printf …` case arm per profile; any other name or raw id gets a
  # --new-display of the device's own main-display size.
  profileArms = lib.concatStrings (
    lib.mapAttrsToList (name: p: ''
      ${name}) printf '%s\n' ${
        lib.escapeShellArgs [
          "--new-display=${p.display}"
          "--video-codec=${p.videoCodec}"
          "--video-bit-rate=${p.videoBitRate}"
          "--max-fps=${toString p.maxFps}"
        ]
      } ;;
    '') mirrorProfiles
  );
in
writeShellApplication {
  name = "android-phone";
  runtimeInputs = [
    coreutils
    gnugrep
    gnused
    gawk
    findutils
  ];
  excludeShellChecks = [
    "SC2012"
    "SC2016"
    "SC2034"
    "SC2086"
    "SC2318"
  ];
  text = ''
    set -euo pipefail

    # adb: $ADB when set (the same SDK copy, exported fleet-wide), else the baked-in SDK
    # copy, else PATH. scrcpy: $SCRCPY, else PATH (see the header).
    ADB="''${ADB:-${defaultAdb}}"
    if [ -z "$ADB" ]; then
      ADB=$(command -v adb 2>/dev/null || true)
    fi
    SCRCPY="''${SCRCPY:-}"
    if [ -z "$SCRCPY" ]; then
      SCRCPY=$(command -v scrcpy 2>/dev/null || true)
    fi

    die() { echo "android-phone: $*" >&2; exit 1; }
    info() { echo "android-phone: $*" >&2; }
    ok() { echo "android-phone: $*" >&2; }

    usage() {
      cat >&2 <<'EOF'
    usage: android-phone <command> [args]

    Deterministic wired/wireless ADB + scrcpy mirroring for a physical device.
    (For the VIRTUAL emulator, use `android-emu` instead — unrelated tool.)

      list                    USB devices, connected wireless, discoverable-but-
                              not-yet-paired devices (three clearly labeled sections)
      pair <ip:port> [code]   pair using the code from Settings > Wireless
                              debugging > "Pair device with pairing code"
                              (omit code to be prompted; that screen's ip:port
                              is DIFFERENT from the main wireless-debugging one)
      connect [ip:port|name]  connect to an already-paired device; with no arg,
                              auto-resolves the sole mDNS-advertised connectable
                              device (errors with a pick-list if there's >1).
                              A phone NAME connects that phone (by its serial in
                              its mDNS name); an emulator NAME boots it through
                              android-emu if it is not running (never creates an
                              AVD). Pairing and unlocking stay manual
      disconnect [ip:port]    disconnect one connection, or all if omitted
      unpair [serial]         best-effort: disconnect + open the device's
                              Wireless debugging settings screen so you can tap
                              Forget — adb has no scriptable unpair, see below
      tcpip [serial] [port]   USB-connected device only: switch it to TCP/IP
                              mode on `port` (default 5555) and connect, without
                              launching a mirror (for adb shell/install workflows)
      wireless [serial]       USB-connected device only: bootstrap to wireless
                              AND start mirroring in one step (delegates to
                              `scrcpy --tcpip`, which does its own IP discovery)
      mirror [serial] [--] [scrcpy-args...]
                              start scrcpy; auto-picks the sole authorized
                              device if serial is omitted and only one exists
                              (scrcpy-args need a serial or `--` before them).
                              Adds --keep-active (scrcpy has no flag to undo it):
                              ANDROID_PHONE_KEEP_ACTIVE=0 leaves it out
      doctor                  tool paths, which mDNS backend is live, adb's view
                              vs the SYSTEM's view (they disagree when adb goes
                              blind), and connected devices
      kdeconnect-grants [serial]
                              let KDE Connect sync the clipboard phone -> Mac:
                              grant READ_LOGS + the overlay app-op for Android
                              user 0, exempt it from battery optimisation (so
                              Doze cannot kill it), restart the app, then verify
                              all three (exit 1 if any is missing). Safe to
                              re-run; re-run after a reinstall or a phone reset
      resolve <name|adb-id>   print the live adb id for a device name
      app <device> <app> [-- scrcpy-args...]
                              open ONE app in its own window on a new virtual
                              display (connects a named device first). <app> is a
                              package or a name: exact package, then exact name,
                              then name prefix; several or no matches list the
                              candidates and exit 1. An open window for that app
                              is brought forward, not doubled. Exits 0 only once
                              the device shows the app on the new display
      apps <device>           list the device's launchable apps (name, package)
      dial [device] <number>  open the dialer with <number> filled in (you press
                              Call); sms opens a new SMS to it (you type and send).
      sms [device] <number>   Without a device: the sole name in the devices file.
                              <number> is + and digits after dropping spaces,
                              dots, dashes and parentheses; anything else exits 2

    Device names: every [serial] above also takes a NAME (and disconnect does too),
    resolved at call time to the live adb id; an unknown or disconnected name exits 1.
    `pixel` is built in (the running emulator whose AVD is pixel). Others come
    from the hand-placed file $ANDROID_PHONE_DEVICES, default
    ~/.config/nix-config/android-devices, one line each:
      <name> serial <ro.serialno>     e.g. from: adb -s <id> shell getprop ro.serialno
      <name> avd <avd-name>

    Examples:
      android-phone list
      android-phone pair 192.168.1.50:41273 482910
      android-phone connect
      android-phone wireless
      android-phone mirror <serial> --stay-awake --turn-screen-off
      android-phone mirror samsung
      android-phone app pixel Clock
      android-phone app samsung com.sec.android.app.popupcalculator
      adb -s "$(android-phone resolve pixel)" shell getprop ro.build.version.release
    EOF
    }

    # ---- device names ---------------------------------------------------------
    # Every command that takes a serial also takes a NAME, resolved to the live adb id
    # at call time, because adb ids are not stable: a wireless phone's ip:port changes
    # on reboot and an emulator's port depends on start order. adb has no alias
    # feature, so this does not wrap adb itself. `android-phone resolve <name>` prints
    # the id: adb -s "$(android-phone resolve samsung)" shell …
    # The map is the operator's hand-placed file (docs/new-mac-runbook.md § Hand-placed
    # files), never the public repo: one `<name> <kind> <value>` line each, where kind
    # is `serial` (matched against the device's ro.serialno) or `avd` (matched against
    # `adb emu avd name`). `pixel avd pixel` is built in, since that AVD name is not
    # private (android-emu's default).
    DEVICES_FILE="''${ANDROID_PHONE_DEVICES:-''${XDG_CONFIG_HOME:-$HOME/.config}/nix-config/android-devices}"

    device_entry() { # $1 name -> "kind value", or nothing
      local e=""
      if [ -r "$DEVICES_FILE" ]; then
        e=$(awk -v n="$1" '$1 == n && NF >= 3 { print $2, $3; exit }' "$DEVICES_FILE")
      fi
      if [ -z "$e" ] && [ "$1" = pixel ]; then e="avd pixel"; fi
      printf '%s' "$e"
    }

    device_names() {
      { [ -r "$DEVICES_FILE" ] && awk 'NF >= 3 && $1 !~ /^#/ { print $1 }' "$DEVICES_FILE"; echo pixel; } | sort -u | paste -sd, -
    }

    # $1 = a connected adb id or a name -> the live adb id on stdout. Never falls through
    # to another device: an unknown or disconnected name exits 1.
    resolve_device() {
      local arg="$1" ids entry kind want id got match=""
      ids=$("$ADB" devices 2>/dev/null | awk 'NR > 1 && $2 == "device" { print $1 }')
      if printf '%s\n' "$ids" | grep -qxF -- "$arg"; then printf '%s\n' "$arg"; return 0; fi
      entry=$(device_entry "$arg")
      if [ -z "$entry" ]; then
        if [ ! -r "$DEVICES_FILE" ]; then
          die "'$arg' is not a connected adb id or a known name (known: pixel). To name a phone, create $DEVICES_FILE with a line: <name> serial <ro.serialno>, the value from: adb -s <id> shell getprop ro.serialno"
        fi
        die "'$arg' is not a connected adb id or a name in $DEVICES_FILE (names: $(device_names))"
      fi
      kind=''${entry%% *}
      want=''${entry#* }
      for id in $ids; do
        case "$kind" in
          serial)
            case "$id" in emulator-*) continue ;; esac
            got=$("$ADB" -s "$id" shell getprop ro.serialno 2>/dev/null | tr -d '\r') || true
            ;;
          avd)
            case "$id" in emulator-*) ;; *) continue ;; esac
            got=$("$ADB" -s "$id" emu avd name 2>/dev/null | head -1 | tr -d '\r') || true
            ;;
          *) die "bad kind '$kind' for '$arg' in $DEVICES_FILE (use serial or avd)" ;;
        esac
        [ "$got" = "$want" ] || continue
        # Prefer the mDNS transport, as `connect` does: its id survives a reboot.
        case "$id" in *_adb-tls-connect._tcp) match=$id; break ;; esac
        [ -n "$match" ] || match=$id
      done
      [ -n "$match" ] || die "'$arg' is not connected (no live device matches its $kind) — connect it first: android-phone connect, or android-emu"
      printf '%s\n' "$match"
    }

    # $1 = device name -> its video profile's scrcpy args, one per line.
    profile_args() {
      case "$1" in
        ${profileArms}
        *) printf '%s\n' --new-display ;;
      esac
    }

    require_adb() { [ -n "$ADB" ] && [ -x "$ADB" ] || die "adb not found at $ADB — activate the macos host (it builds the SDK), or point ADB at one"; }
    require_scrcpy() { [ -n "$SCRCPY" ] && [ -x "$SCRCPY" ] || die "scrcpy not found — activate the macos host (it is a nixpkgs package in home.packages), or put scrcpy on PATH"; }

    # ---- adb devices -l parsing --------------------------------------------
    # USB lines carry a `usb:` field; already-connected wireless lines have a
    # serial of the form ip:port and no `usb:` field; anything else (emulator-*,
    # unauthorized/offline) is left out of the pretty sections but still shown.
    usb_devices() {
      "$ADB" devices -l 2>/dev/null | tail -n +2 | grep -E '\susb:' || true
    }
    wireless_connected_devices() {
      "$ADB" devices -l 2>/dev/null | tail -n +2 | grep -E '^[0-9]+(\.[0-9]+){3}:[0-9]+\s' || true
    }
    other_devices() {
      "$ADB" devices -l 2>/dev/null | tail -n +2 | grep -vE '\susb:' | grep -vE '^[0-9]+(\.[0-9]+){3}:[0-9]+\s' | grep -v '^$' || true
    }

    # adb can list the SAME physical device twice — once by its resolved
    # ip:port and once by its raw mDNS instance name — when it's both
    # mDNS-paired and explicitly `adb connect`ed; they're two live transports
    # to one device, not two devices. Confirmed live 2026-08-19 on adb 37.0.1.
    # Dedupe by the model:/device: signature adb reports, preferring the
    # ip:port-style serial (stable, scrcpy -s friendly) over the mDNS name.
    dedup_authorized_devices() {
      "$ADB" devices -l 2>/dev/null | tail -n +2 | grep -w device | awk '
        {
          sig = ""
          for (i = 1; i <= NF; i++) if ($i ~ /^model:/ || $i ~ /^device:/) sig = sig $i
          is_ip = ($1 ~ /^[0-9]+(\.[0-9]+){3}:[0-9]+$/) ? 1 : 0
          if (!(sig in best) || is_ip > best_is_ip[sig]) {
            best[sig] = $0
            best_is_ip[sig] = is_ip
          }
        }
        END { for (k in best) print best[k] }
      ' || true
    }

    # ---- adb mdns services parsing -----------------------------------------
    # Two distinct service types: pairing-mode (device showing a pairing code)
    # and connect-ready (already paired, reachable). Format:
    #   adb-XXXX._adb-tls-connect._tcp. 192.168.1.50:5555
    #
    # adb's own view can come back empty while the phone advertises (stale
    # cache 2026-08-19, blind backend 2026-10-06), so an empty answer falls
    # through to mdns_via_system below instead of restarting the shared server
    # (see the header).
    #
    # macOS's own mDNS resolver, as a SECOND instrument of a different shape. It
    # found the phone on EVERY attempt on 2026-10-06 — including while adb's view
    # was empty — and it is what diagnosed the blindness in the first place. Emits
    # the same three fields mdns_raw's callers parse: instance, service type,
    # ip:port. /usr/bin/dns-sd and /usr/bin/dscacheutil are macOS SYSTEM tools, so
    # this is a runtime probe rather than a runtimeInputs entry — nothing to add to
    # the closure, and nothing for nixpkgs to package.
    #
    # The guard is DEFENSIVE, not load-bearing: this package is macOS-only today
    # (home.packages adds it under `lib.optionals isMacosHost`, and there is no
    # packages.aarch64-linux.android-phone output — verified 2026-10-06, after an
    # earlier draft of this comment claimed the opposite). It costs one `test -x`
    # and keeps a `die` out of a non-Darwin path if that ever changes.
    mdns_via_system() {
      [ -x /usr/bin/dns-sd ] && [ -x /usr/bin/dscacheutil ] || return 0
      local svc inst hostport host port ip
      for svc in _adb-tls-connect._tcp _adb-tls-pairing._tcp; do
        inst=$(timeout 4 /usr/bin/dns-sd -B "$svc" 2>/dev/null |
          awk -v s="$svc." '$0 ~ s { for (j = 7; j <= NF; j++) printf "%s%s", $j, (j < NF ? " " : ""); print "" }' |
          tail -1) || true
        [ -n "$inst" ] || continue
        hostport=$(timeout 5 /usr/bin/dns-sd -L "$inst" "$svc" 2>/dev/null |
          grep -oE '[A-Za-z0-9._-]+\.local\.:[0-9]+' | tail -1) || true
        [ -n "$hostport" ] || continue
        host=''${hostport%%:*}
        port=''${hostport##*:}
        # dns-sd -G's own output is awkward to parse reliably; dscacheutil answers
        # the same question in one field and was the form that worked when measured.
        ip=$(/usr/bin/dscacheutil -q host -a name "''${host%.}" 2>/dev/null |
          awk '/^ip_address:/ { print $2; exit }') || true
        [ -n "$ip" ] || continue
        printf '%s\t%s.\t%s:%s\n' "$inst" "$svc" "$ip" "$port"
      done
    }

    has_services() { printf '%s' "''${1:-}" | grep -q '_adb-tls-'; }

    mdns_raw() {
      require_adb
      local out
      out=$("$ADB" mdns services 2>/dev/null || true)

      # Test for SERVICE LINES, never for emptiness: `adb mdns services` always
      # prints its "List of discovered mdns services" header (measured with od -c,
      # 2026-10-06), so an emptiness test is never true.
      # Nothing from adb: ask the OS, which disagreed with adb every time it
      # mattered. A disagreement here is the signal to trust, not to average.
      if ! has_services "$out"; then
        out=$(mdns_via_system) || true
      fi
      echo "$out"
    }

    cmd_list() {
      require_adb
      local usb wireless mdns_raw_out mdns_c mdns_p
      usb=$(usb_devices)
      wireless=$(wireless_connected_devices)
      mdns_raw_out=$(mdns_raw)
      mdns_c=$(echo "$mdns_raw_out" | grep '_adb-tls-connect\._tcp' | awk '{print $NF}' || true)
      mdns_p=$(echo "$mdns_raw_out" | grep '_adb-tls-pairing\._tcp' | awk '{print $NF}' || true)

      echo "USB:"
      if [ -n "$usb" ]; then printf '  %s\n' "$usb"; else echo "  (none)"; fi

      echo "Wireless (connected):"
      if [ -n "$wireless" ]; then printf '  %s\n' "$wireless"; else echo "  (none)"; fi

      echo "Wireless (discoverable via mDNS, not yet connected):"
      if [ -n "$mdns_c" ]; then
        printf '  %s\n' "$mdns_c" | while read -r addr; do
          if echo "$wireless" | grep -q "^$addr"; then continue; fi
          # NOT "(paired)". This label is derived from the mDNS SERVICE TYPE, and
          # _adb-tls-connect._tcp is advertised whenever Wireless debugging is ON,
          # paired or not. Calling it "paired" was a FALSE ALL-CLEAR on 2026-10-06:
          # trust had been revoked, the label said paired, and the real failure
          # (needs re-pairing) was hunted as a network problem instead. Only an
          # actual `connect` can tell the two apart.
          echo "  $addr  (connectable — run: android-phone connect $addr; if it fails, trust was revoked and you need 'pair' with a code)"
        done
      fi
      if [ -n "$mdns_p" ]; then
        printf '  %s\n' "$mdns_p" | while read -r addr; do
          echo "  $addr  (pairing mode — run: android-phone pair $addr)"
        done
      fi
      if [ -z "$mdns_c" ] && [ -z "$mdns_p" ]; then
        echo "  (none — adb's mDNS view AND a macOS mDNS cross-check both came back empty, so this is a real not-found rather than adb's view going stale. Check Wireless debugging is ON and the phone is on this Wi-Fi network; 'android-phone doctor' shows both views, and a manual ip:port from the device still works as a last resort)"
      fi
    }

    cmd_pair() {
      require_adb
      local target="''${1:-}" code="''${2:-}"
      [ -n "$target" ] || die "usage: android-phone pair <ip:port> [code] (ip:port from Settings > Wireless debugging > Pair device with pairing code)"
      if [ -n "$code" ]; then
        "$ADB" pair "$target" "$code"
      else
        "$ADB" pair "$target"
      fi
    }

    # ---- connect by name -----------------------------------------------------
    # `connect <name>`: a `serial` name connects THAT phone (its mDNS instance is
    # `adb-<ro.serialno>-<6 chars>`, measured 2026-12-23); an `avd` name makes sure that
    # emulator runs, through android-emu only: a bare `emulator -avd` quick-boots, and a
    # quick-boot snapshot rewinds the disk. Pairing and unlocking stay manual.
    connected_id() { # $1 name -> live id on stdout, or nothing (never dies)
      ( resolve_device "$1" 2>/dev/null ) || true
    }

    connect_named() {
      local name="$1" entry kind want id addr got
      entry=$(device_entry "$name")
      kind=''${entry%% *}
      want=''${entry#* }
      id=$(connected_id "$name")
      if [ -n "$id" ]; then
        ok "$name is connected ($id)"
        return 0
      fi
      case "$kind" in
        serial)
          addr=$(mdns_raw | awk -v p="adb-$want-" '$2 ~ /_adb-tls-connect\._tcp/ && index($1, p) == 1 { print $NF; exit }')
          [ -n "$addr" ] || die "$name is not advertising Wireless debugging on this network — turn Wireless debugging on (and pair once: android-phone pair …)"
          # `adb connect` exits 0 even when it fails ("failed to connect …"), and a
          # phone that revoked pairing trust still advertises and accepts TCP, so the
          # serial read comes back EMPTY. Empty is "could not talk to it", never a
          # mismatch (measured 2026-12-30; android-phone issues.md C3).
          "$ADB" connect "$addr" >/dev/null 2>&1 || true
          got=$("$ADB" -s "$addr" shell getprop ro.serialno 2>/dev/null | tr -d '\r') || true
          if [ -z "$got" ]; then
            local paddr
            "$ADB" disconnect "$addr" >/dev/null 2>&1 || true
            paddr=$(mdns_raw | awk -v p="adb-$want-" '$2 ~ /_adb-tls-pairing\._tcp/ && index($1, p) == 1 { print $NF; exit }')
            die "$name is advertising at $addr but adb could not connect — pairing trust was likely revoked: on the phone open Wireless debugging → Pair device with pairing code, then run android-phone pair ''${paddr:-<pairing ip:port>}"
          fi
          if [ "$got" != "$want" ]; then
            "$ADB" disconnect "$addr" >/dev/null 2>&1 || true
            die "the device at $addr is not $name (serial mismatch) — disconnected it"
          fi
          drop_ip_duplicate "$addr"
          ;;
        avd) start_avd "$name" "$want" ;;
        *) die "bad kind '$kind' for '$name' in $DEVICES_FILE (use serial or avd)" ;;
      esac
      id=$(connected_id "$name")
      [ -n "$id" ] || die "$name did not come up as a connected adb device"
      ok "$name is connected ($id)"
    }

    # $1 name, $2 avd. Boots it detached via android-emu and waits for boot_completed.
    start_avd() {
      local name="$1" avd="$2" emu log id t=0
      emu=$(command -v android-emu 2>/dev/null) || die "android-emu not found on PATH — activate the macos host"
      [ -d "$HOME/.android/avd/$avd.avd" ] || die "no AVD named '$avd' — create it on purpose with: android-emu $avd (android-phone never creates one)"
      # An emulator that is still booting has no adb transport yet: never start a second.
      if pgrep -f -- "-avd $avd( |$)" >/dev/null 2>&1; then
        info "$name's emulator is already starting — waiting for it"
      else
        log="''${XDG_STATE_HOME:-$HOME/.local/state}/android-phone/emu-$avd.log"
        mkdir -p "$(dirname "$log")"
        nohup "$emu" "$avd" </dev/null >"$log" 2>&1 &
        info "starting $name via android-emu (log: $log)"
      fi
      while [ "$t" -lt 300 ]; do
        id=$(connected_id "$name")
        if [ -n "$id" ] && [ "$("$ADB" -s "$id" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ]; then
          return 0
        fi
        sleep 3
        t=$((t + 3))
      done
      die "$name did not finish booting within 300 s (log: ''${log:-see android-emu})"
    }

    cmd_connect() {
      require_adb
      if [ -n "''${1:-}" ] && [ -n "$(device_entry "$1")" ]; then
        connect_named "$1"
        return 0
      fi
      local target="''${1:-}" candidates n
      if [ -z "$target" ]; then
        candidates=$(mdns_raw | grep '_adb-tls-connect\._tcp' | awk '{print $NF}' || true)
        n=$(echo "$candidates" | grep -c . || true)
        if [ "''${n:-0}" -eq 0 ]; then
          die "no mDNS-advertised connectable device found — pair first (android-phone pair …), or connect explicitly: android-phone connect <ip:port>"
        elif [ "$n" -gt 1 ]; then
          info "multiple connectable devices found — pick one:"
          printf '  %s\n' "$candidates" >&2
          die "re-run: android-phone connect <ip:port>"
        fi
        target="$candidates"
      fi
      # A bare word is neither an ip:port nor an mDNS service name: an unknown NAME.
      case "$target" in
        *:* | *.*) ;;
        *) die "'$target' is not an ip:port or a device name in $DEVICES_FILE (names: $(device_names))" ;;
      esac
      "$ADB" connect "$target"
      drop_ip_duplicate "$target"
    }

    # $1 = the ip:port just connected.
    drop_ip_duplicate() {
      local target="$1"
      # Drop the duplicate. adb auto-connects mDNS-advertised devices under their
      # service name, so after an ip:port connect the SAME phone can appear twice —
      # `10.0.0.250:44089` and `adb-XXXX._adb-tls-connect._tcp`. Every bare `adb shell`
      # then dies with "adb: more than one device/emulator", which reads like a second
      # phone is attached (measured twice on 2026-10-06; it turned real package answers
      # into "absent").
      # KEEP the mDNS transport, drop the ip:port one. The port changes on every reboot
      # or Wi-Fi rejoin, while the mDNS name held across a reboot (measured 2026-12-23:
      # same name before and after, reconnected in ~31 s). Escrcpy keys its device
      # names and per-device settings by that id, so an ip:port id goes stale. Only a
      # transport with the SAME serial counts as the duplicate.
      local dupe tserial dserial
      case "$target" in *_adb-tls-connect._tcp) return 0 ;; esac
      tserial=$("$ADB" -s "$target" get-serialno 2>/dev/null | tr -d '\r') || true
      [ -n "$tserial" ] || return 0
      for dupe in $("$ADB" devices 2>/dev/null | awk '/^adb-.*_adb-tls-connect\._tcp[[:space:]]/ { print $1 }'); do
        dserial=$("$ADB" -s "$dupe" get-serialno 2>/dev/null | tr -d '\r') || true
        if [ "$tserial" = "$dserial" ]; then
          "$ADB" disconnect "$target" >/dev/null 2>&1 || true
          info "kept the stable mDNS transport ($dupe) and dropped the duplicate $target, so bare 'adb shell' keeps working"
          return 0
        fi
      done
    }

    cmd_disconnect() {
      require_adb
      local target="''${1:-}"
      if [ -z "$target" ] || [ "$target" = "all" ]; then
        "$ADB" disconnect
        ok "disconnected all wireless connections"
      else
        # A NAME resolves; anything else (an offline ip:port too) goes to adb as given.
        if [ -n "$(device_entry "$target")" ]; then target=$(resolve_device "$target"); fi
        "$ADB" disconnect "$target"
      fi
    }

    cmd_unpair() {
      require_adb
      local serial="''${1:-}" usb wireless
      if [ -z "$serial" ]; then
        usb=$(usb_devices | awk '{print $1}')
        wireless=$(wireless_connected_devices | awk '{print $1}')
        serial=$(printf '%s\n%s\n' "$usb" "$wireless" | grep -v '^$' | head -1 || true)
        [ -n "$serial" ] || die "no connected device — connect (USB or wireless) first, or pass a serial: android-phone unpair <serial>"
      else
        serial=$(resolve_device "$serial")
      fi
      info "adb has no scriptable unpair — Android only lets you revoke pairing trust ON the device."
      "$ADB" -s "$serial" shell am start -a android.settings.WIRELESS_DEBUGGING_SETTINGS >/dev/null 2>&1 \
        || "$ADB" -s "$serial" shell am start -a android.settings.APPLICATION_DEVELOPMENT_SETTINGS >/dev/null 2>&1 \
        || info "could not open settings automatically (older Android?) — go to Settings > Developer options > Wireless debugging yourself"
      "$ADB" disconnect "$serial" >/dev/null 2>&1 || true
      ok "disconnected $serial and opened Wireless debugging settings (if supported) — tap the device under Paired devices > Forget to finish"
    }

    cmd_tcpip() {
      require_adb
      local serial="''${1:-}" port="''${2:-5555}" ip route_out
      if [ -z "$serial" ]; then
        serial=$(usb_devices | awk '{print $1}' | head -1)
        [ -n "$serial" ] || die "no USB device found — connect one first (tcpip bootstrap requires USB)"
      else
        serial=$(resolve_device "$serial")
      fi
      "$ADB" -s "$serial" tcpip "$port"
      sleep 1
      route_out=$("$ADB" -s "$serial" shell ip route get 1.1.1.1 2>/dev/null || true)
      ip=$(echo "$route_out" | grep -oE 'src [0-9.]+' | awk '{print $2}' | head -1)
      [ -n "$ip" ] || die "could not determine device IP (ip route get failed) — find it manually in Settings > Wireless debugging and run: android-phone connect <ip>:$port"
      "$ADB" connect "$ip:$port"
      ok "connected $ip:$port"
    }

    cmd_wireless() {
      require_adb
      require_scrcpy
      local serial="''${1:-}"
      if [ -n "$serial" ]; then
        "$SCRCPY" "--tcpip=$serial"
      else
        "$SCRCPY" --tcpip
      fi
    }

    # --keep-active by default: without it a dozing phone opened no mirror window, and a
    # lock screen that timed out within seconds blanked a running one (2026-12-23, scrcpy
    # 5.0.1). Not added twice when the caller already passes it.
    keep_active=()
    want_keep_active() {
      [ "''${ANDROID_PHONE_KEEP_ACTIVE:-1}" != 0 ] || return 1
      local a
      for a in "$@"; do [ "$a" != --keep-active ] || return 1; done
      return 0
    }

    cmd_mirror() {
      require_adb
      require_scrcpy
      local serial="''${1:-}" authorized n
      # A leading `--` means "no serial": drop it so scrcpy never sees it.
      if [ "$serial" = "--" ]; then
        shift
        serial=""
      fi
      if [ -n "$serial" ]; then
        shift
        serial=$(resolve_device "$serial")
        # ...and a `--` after the serial, the form `mirror SERIAL -- args` documents.
        if [ "''${1:-}" = "--" ]; then shift; fi
        if want_keep_active "$@"; then keep_active=(--keep-active); fi
        "$SCRCPY" -s "$serial" "''${keep_active[@]}" "$@"
        return 0
      fi
      if want_keep_active "$@"; then keep_active=(--keep-active); fi
      authorized=$(dedup_authorized_devices)
      n=$(echo "$authorized" | grep -c . || true)
      if [ "''${n:-0}" -gt 1 ]; then
        info "multiple authorized devices — pick one:"
        printf '  %s\n' "$authorized" >&2
        die "re-run: android-phone mirror <serial>"
      fi
      "$SCRCPY" "''${keep_active[@]}" "$@"
    }

    # User 0 only, on purpose: a work profile or Samsung Secure Folder is a separate
    # Android user with its own copy of the app, and a grant does not cross users.
    cmd_kdeconnect_grants() {
      require_adb
      local serial="''${1:-}" pkg=org.kde.kdeconnect_tp authorized n
      if [ -z "$serial" ]; then
        authorized=$(dedup_authorized_devices)
        n=$(echo "$authorized" | grep -c . || true)
        [ "''${n:-0}" -eq 1 ] || die "need exactly one authorized device (found ''${n:-0}) — pass a serial: android-phone kdeconnect-grants <serial>"
        serial=$(echo "$authorized" | awk 'NF {print $1; exit}')
      else
        serial=$(resolve_device "$serial")
      fi
      local a=("$ADB" -s "$serial")
      "''${a[@]}" shell pm path --user 0 "$pkg" >/dev/null 2>&1 || die "$pkg is not installed for Android user 0 on $serial"
      "''${a[@]}" shell pm grant --user 0 "$pkg" android.permission.READ_LOGS
      "''${a[@]}" shell appops set --user 0 "$pkg" SYSTEM_ALERT_WINDOW allow
      # Battery-optimisation exemption (Settings > Apps > Battery > Unrestricted), so Doze
      # cannot stop the sync. `+pkg` on a package already listed is a no-op, so this is
      # safe to re-run. It was added by hand on 2026-12-23; a phone reset drops it.
      "''${a[@]}" shell dumpsys deviceidle whitelist "+$pkg" >/dev/null
      # Grants only reach a fresh process: stop it, then start it again.
      "''${a[@]}" shell am force-stop --user 0 "$pkg"
      "''${a[@]}" shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
      # Verify against the device, not the commands' exit codes. dumpsys lists one
      # READ_LOGS line per Android user; user 0's line carries no `userId=` suffix.
      local logs overlay idle
      logs=$("''${a[@]}" shell dumpsys package "$pkg" | grep -E 'android.permission.READ_LOGS: granted=true$' || true)
      overlay=$("''${a[@]}" shell appops get --user 0 "$pkg" SYSTEM_ALERT_WINDOW | grep -E '^SYSTEM_ALERT_WINDOW: allow' || true)
      # The whitelist prints `user,<pkg>,<uid>` for a user-added exemption (measured
      # 2026-12-23); adb shell adds CRs, hence tr.
      idle=$("''${a[@]}" shell dumpsys deviceidle whitelist | tr -d '\r' | grep -E "^user,$pkg(,|$)" || true)
      [ -n "$logs" ] || die "READ_LOGS is NOT granted for user 0 — check: adb -s $serial shell dumpsys package $pkg | grep READ_LOGS"
      [ -n "$overlay" ] || die "SYSTEM_ALERT_WINDOW is NOT allowed for user 0"
      [ -n "$idle" ] || die "$pkg is NOT exempt from battery optimisation — check: adb -s $serial shell dumpsys deviceidle whitelist"
      ok "KDE Connect on $serial: READ_LOGS granted, overlay allowed, battery-optimisation exempt, app restarted — phone -> Mac clipboard sync is on"
    }

    # ---- app windows ------------------------------------------------------------
    # `app <device> <app>`: one app in its own window on a NEW virtual display, a thin
    # wrapper over scrcpy's --new-display + --start-app. Measured 2026-12-23 (scrcpy
    # 5.0.1), and why each step exists:
    #   · scrcpy exits 0 when it launches NOTHING ("No app found", "No unique app"), so
    #     the app is resolved here to an exact package first, and success is read from
    #     the device (`cmd activity stack list`: a visible task of that package on a
    #     display that did not exist before), never from scrcpy's exit code.
    #   · three scrcpy starts at once collided on local port 27183 and crossed their
    #     connections, so every start (and --list-apps, which starts a server too) runs
    #     under one lock, held until the new window is confirmed.
    #   · an app on a virtual display can run while the phone is LOCKED, so the lock
    #     screen is only named in a failure, never treated as one by itself.
    STATE_DIR="''${XDG_STATE_HOME:-$HOME/.local/state}/android-phone"
    LOCK_DIR="$STATE_DIR/scrcpy-start.lock"
    lock_held=0

    lock_acquire() {
      local t=0 holder
      mkdir -p "$STATE_DIR"
      until mkdir "$LOCK_DIR" 2>/dev/null; do
        holder=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
        # A holder that died leaves its lock behind: take it over.
        if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
          rm -f "$LOCK_DIR/pid"
          rmdir "$LOCK_DIR" 2>/dev/null || true
          continue
        fi
        [ "$t" -lt 120 ] || die "another scrcpy start has held $LOCK_DIR for 60 s (pid ''${holder:-?})"
        sleep 0.5
        t=$((t + 1))
      done
      echo "$$" > "$LOCK_DIR/pid"
      lock_held=1
    }
    lock_release() {
      if [ "$lock_held" = 1 ]; then
        rm -f "$LOCK_DIR/pid"
        rmdir "$LOCK_DIR" 2>/dev/null || true
        lock_held=0
      fi
    }
    trap lock_release EXIT

    # $1 id -> "label<TAB>package" lines (call with the lock held).
    app_list() {
      "$SCRCPY" -s "$1" --list-apps 2>&1 |
        sed -nE 's/^ [*-] (.*[^ ]) +([A-Za-z0-9_.]+)$/\1\t\2/p'
    }

    # $1 id, $2 package -> ids of displays showing a visible task of that package.
    displays_with() {
      "$ADB" -s "$1" shell cmd activity stack list 2>/dev/null | tr -d '\r' |
        awk -v p="$2/" '
          /^RootTask / { d = ""; for (i = 1; i <= NF; i++) if ($i ~ /^displayId=/) d = substr($i, 11) }
          /^ +taskId=/ && /visible=true/ && index($2, p) == 1 { print d }
        ' | sort -u
    }

    # $1 id, $2 package -> pid of a running scrcpy window for that app on that device
    # (ours, Escrcpy's, or one started by hand: both -s ID and --serial=ID forms).
    # No early `exit` in the awk: ps would die of SIGPIPE, and pipefail + set -e then
    # killed the whole command silently (exit 141, measured 2026-12-23).
    app_window_pid() {
      ps -axo pid=,args= | awk -v id="$1" -v pkg="$2" '
        !found && $0 ~ /scrcpy/ && (index($0, " -s " id " ") || index($0, "--serial=" id " ")) {
          n = split($0, a, " ")
          for (i = 1; i <= n; i++) if (a[i] == "--start-app=" pkg || a[i] == "--start-app=+" pkg) { print $1; found = 1; break }
        }'
    }

    # $1 query, stdin "label<TAB>package" -> "pkg<TAB>label" on a unique match (exit 0);
    # else the candidates on stdout and exit 1 (none: no output). Tiers, first hit
    # wins: exact package, exact name (any case), name prefix (any case).
    match_app() {
      awk -F'\t' -v q="$1" '
        { lab[NR] = $1; pk[NR] = $2 }
        END {
          lq = tolower(q)
          for (tier = 1; tier <= 3; tier++) {
            delete seen; n = 0
            for (i = 1; i <= NR; i++) {
              hit = (tier == 1) ? (pk[i] == q) : (tier == 2) ? (tolower(lab[i]) == lq) : (index(tolower(lab[i]), lq) == 1)
              if (hit && !(pk[i] in seen)) { seen[pk[i]] = lab[i]; order[++n] = pk[i] }
            }
            if (n == 1) { print order[1] "\t" seen[order[1]]; exit 0 }
            if (n > 1) { for (j = 1; j <= n; j++) printf "  %-30s %s\n", seen[order[j]], order[j]; exit 1 }
          }
          exit 1
        }'
    }

    # $1 device (name or id) -> the live id, connecting a named device first.
    app_device_id() {
      if [ -n "$(device_entry "$1")" ]; then connect_named "$1"; fi
      resolve_device "$1"
    }

    # dial/sms: `adb shell` hands its words to the DEVICE's shell, which re-parses them, so
    # safe host argv is no protection. The allowlist is: + then 2-20 digits, nothing else.
    cmd_intent() { # $1 dial|sms, then [device] number
      require_adb
      local verb="$1" dev num id action uri
      shift
      case $# in
        1) dev=$(awk 'NF >= 3 && $1 !~ /^#/ { print $1 }' "$DEVICES_FILE" 2>/dev/null | sort -u)
           [ "$(printf '%s\n' "$dev" | grep -c .)" -eq 1 ] \
             || die "android-phone $verb: name a device (names: $(device_names))"
           num="$1" ;;
        2) dev="$1"; num="$2" ;;
        *) die "usage: android-phone $verb [device] <number>" ;;
      esac
      num=$(printf '%s' "$num" | tr -d ' .()-')
      if ! printf '%s' "$num" | grep -Eqx '\+?[0-9]{2,20}'; then
        echo "android-phone $verb: not a phone number" >&2
        exit 2
      fi
      id=$(app_device_id "$dev")
      case "$verb" in
        dial) action=android.intent.action.DIAL; uri="tel:$num" ;;
        sms) action=android.intent.action.SENDTO; uri="smsto:$num" ;;
      esac
      "$ADB" -s "$id" shell am start -a "$action" -d "$uri" >/dev/null
    }

    cmd_apps() {
      require_adb
      require_scrcpy
      [ $# -eq 1 ] || die "usage: android-phone apps <device>"
      local id
      id=$(app_device_id "$1")
      lock_acquire
      app_list "$id" | awk -F'\t' '{ printf "%-30s %s\n", $1, $2 }'
      lock_release
    }

    cmd_app() {
      require_adb
      require_scrcpy
      [ $# -ge 2 ] || die "usage: android-phone app <device> <app> [-- scrcpy-args...]"
      local dev="$1" query="$2" id pkg label hit pid before now new log t=0 ks
      shift 2
      if [ "''${1:-}" = "--" ]; then shift; fi
      id=$(app_device_id "$dev")
      lock_acquire
      if "$ADB" -s "$id" shell pm path "$query" >/dev/null 2>&1; then
        pkg=$query
        label=$query
      else
        if ! hit=$(app_list "$id" | match_app "$query"); then
          if [ -n "$hit" ]; then
            info "'$query' matches several apps on $dev — name one exactly (name or package):"
            printf '%s\n' "$hit" >&2
          else
            info "no app on $dev matches '$query' — list them: android-phone apps $dev"
          fi
          exit 1
        fi
        pkg=''${hit%%$'\t'*}
        label=''${hit#*$'\t'}
      fi

      pid=$(app_window_pid "$id" "$pkg")
      if [ -n "$pid" ]; then
        lock_release
        # Best effort: needs the one-time Automation grant for System Events.
        /usr/bin/osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $pid) to true" >/dev/null 2>&1 || true
        ok "$label is already open on $dev (scrcpy pid $pid) — brought it forward"
        return 0
      fi

      local -a args
      mapfile -t args < <(profile_args "$dev")
      if want_keep_active "$@"; then args+=(--keep-active); fi
      args+=(--display-ime-policy=local --no-audio "--window-title=$label · $dev" "--start-app=$pkg")
      before=$(displays_with "$id" "$pkg")
      log="$STATE_DIR/app-$dev-$pkg.log"
      # Detached, with no inherited stdin/stdout, so the window outlives this command
      # and a caller's $(…) does not wait on it.
      nohup "$SCRCPY" -s "$id" "''${args[@]}" "$@" </dev/null >"$log" 2>&1 &
      pid=$!
      while [ "$t" -lt 25 ]; do
        sleep 1
        t=$((t + 1))
        if ! kill -0 "$pid" 2>/dev/null; then
          lock_release
          tail -5 "$log" >&2 || true
          die "scrcpy exited before $label appeared on $dev (log: $log)"
        fi
        now=$(displays_with "$id" "$pkg")
        new=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$now") | grep -v '^$' | head -1 || true)
        if [ -n "$new" ]; then
          lock_release
          ok "opened $label on $dev: virtual display $new, scrcpy pid $pid (log: $log)"
          return 0
        fi
      done
      kill "$pid" 2>/dev/null || true
      lock_release
      ks=$("$ADB" -s "$id" shell dumpsys window 2>/dev/null | tr -d '\r' | grep -c 'isKeyguardShowing=true' || true)
      tail -5 "$log" >&2 || true
      if [ "''${ks:-0}" -gt 0 ]; then
        die "$label did not appear on a new display of $dev within 25 s, and $dev's LOCK SCREEN is showing — unlock it and retry (log: $log)"
      fi
      die "$label did not appear on a new display of $dev within 25 s — closed the window (log: $log)"
    }

    cmd_doctor() {
      echo "adb:            ''${ADB:-MISSING}"
      echo "scrcpy:         ''${SCRCPY:-MISSING}"
      if [ -n "''${ADB:-}" ] && [ -x "$ADB" ]; then
        # NOT `adb mdns check` — it printed "adb discovery 0.0.0" under BOTH
        # backends while one of them was returning nothing (2026-10-06), so it
        # cannot discriminate working discovery from blind discovery and reads as
        # reassuring either way. `mdns services` is the real signal: a count of
        # what was actually found, with the backend named so a zero is diagnosable.
        # The backend is whatever the RUNNING server picked at startup, so ask it.
        echo "mdns backend:   $("$ADB" server-status 2>/dev/null | awk -F': ' '/^mdns_backend:/ { print $2 }' || true)"
        # ONE query, reused: mdns_raw can poll for up to 15s, so calling it per
        # field would make `doctor` take a minute and report three different scans.
        local svcs
        svcs=$(mdns_raw)
        echo "adb mdns view:  $(printf '%s' "$svcs" | grep -c '_adb-tls-connect\._tcp' || true) connect, $(printf '%s' "$svcs" | grep -c '_adb-tls-pairing\._tcp' || true) pairing"
        if [ -x /usr/bin/dns-sd ]; then
          echo "system mdns:    $(mdns_via_system | grep -c '_adb-tls-' || true) advertised (independent cross-check — if this is non-zero while the line above is 0, adb's backend is blind, not the network)"
        fi
      fi
      echo
      cmd_list
    }

    cmd="''${1:-}"
    if [ -n "$cmd" ]; then shift; fi
    case "$cmd" in
      "" | -h | --help | help) usage; exit 0 ;;
      list | devices | find) cmd_list ;;
      pair) cmd_pair "$@" ;;
      connect) cmd_connect "$@" ;;
      disconnect) cmd_disconnect "$@" ;;
      unpair) cmd_unpair "$@" ;;
      tcpip) cmd_tcpip "$@" ;;
      wireless) cmd_wireless "$@" ;;
      mirror) cmd_mirror "$@" ;;
      doctor) cmd_doctor ;;
      kdeconnect-grants) cmd_kdeconnect_grants "$@" ;;
      app) cmd_app "$@" ;;
      apps) cmd_apps "$@" ;;
      dial | sms) cmd_intent "$cmd" "$@" ;;
      resolve)
        require_adb
        [ $# -eq 1 ] || die "usage: android-phone resolve <name|adb-id>"
        resolve_device "$1"
        ;;
      *) die "unknown command: $cmd (try: android-phone --help)" ;;
    esac
  '';
}

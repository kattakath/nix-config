# `wg-egress-run [--check] <consumer>` — the render-at-start launcher (ADR-023,
# docs/wireproxy-bind-adr.md). One script for every consumer in the roster: launchd runs it
# for an always-on consumer, and `wg-lease` runs it for an on-demand one.
#
# Two-stage function: `import` this file with the tools, then call the result with the
# roster. The module passes the agenix paths; the launcher check passes fixture paths. No
# environment variable redirects a secret path.
#
# THE SECRET-HANDLING CONTRACT, checked by ../checks/launcher.nix:
#   * Secret bytes move file-to-file only: `cat role >> conf`, redirects and the bash
#     builtins `read`/`printf`. Every variable that ever holds a secret byte is named
#     `sec_*`, and no line naming one may call an external command or write to stderr.
#   * `wireproxy -n` is classified by exit code alone; its output goes to /dev/null,
#     because its key-decode error quotes the key (`encodeBase64ToHex`, pinned wireproxy
#     config.go).
#   * `sing-box check` (the socks5-udp kind) likewise: exit code only, output to /dev/null.
#   * Every failure writes a status class to ~/.local/state/wg-egress/status/<consumer>
#     (non-secret by construction) and exits 78 (EX_CONFIG). Nothing ever runs `set -x`.
#
# NO UNLINK-AFTER-LISTEN HELPER YET (gate M-ONCE). The rendered conf stays in its 0700
# render directory while wireproxy runs and is wiped at the next start (step 1). Pinned
# wireproxy reads it once — `ParseConfig` has one caller, cmd/wireproxy/main.go — but the
# plan gates the helper on a measurement, not on the source.
{
  lib,
  writeShellApplication,
  coreutils,
  wireproxy,
  sing-box,
}:
{
  # Strict mode (pairSharing = false) turns on A8: two labels on one host fail the render.
  strict,
  # The in-tunnel resolver(s), rendered as the [Interface] DNS line.
  dns,
  # The provider-wide server key, or null when wg-endpoints carries `pub=` per label.
  peerPublicKey,
  # Decrypted wg-endpoints (one `sN = host:port [socks=host:port] [pub=b64]` line per label).
  endpointsPath,
  # agenix's generation symlink, recorded in the status line for the stale-generation gauge.
  secretsDir,
  # name -> { rolePath; server; listener = { kind; port; socksTarget; }; }
  consumers,
}:
let
  q = lib.escapeShellArg;
  # One case arm per consumer: every value here is public (a path, a label, a port).
  arms = lib.concatStrings (
    lib.mapAttrsToList (name: c: ''
      ${q name})
        role_file=${q c.rolePath}
        server=${q c.server}
        kind=${q c.listener.kind}
        port=${toString c.listener.port}
        socks_target=${if c.listener.socksTarget then "1" else "0"}
        ;;
    '') consumers
  );
in
writeShellApplication {
  name = "wg-egress-run";
  runtimeInputs = [
    coreutils
    wireproxy
    sing-box
  ];
  text = ''
    umask 077

    check=0
    if [ "''${1:-}" = --check ]; then
      check=1
      shift
    fi
    if [ "$#" -ne 1 ]; then
      echo "usage: wg-egress-run [--check] <consumer>" >&2
      exit 64
    fi
    consumer=$1

    role_file=""
    server=""
    kind=""
    port=""
    socks_target=0
    case "$consumer" in
    ${arms}
      *)
        echo "wg-egress-run: $consumer is not in the wg-egress roster" >&2
        exit 64
        ;;
    esac

    endpoints=${q endpointsPath}
    strict=${if strict then "1" else "0"}
    status_dir="$HOME/.local/state/wg-egress/status"
    render_dir="$HOME/Library/Caches/wg-egress/run/$consumer"
    conf="$render_dir/wireproxy.conf"
    classified=0

    write_status() {
      mkdir -p "$status_dir"
      printf '%s %s%s\n' "$1" "$(date +%s)" "''${2:+ $2}" > "$status_dir/$consumer.tmp"
      mv -f "$status_dir/$consumer.tmp" "$status_dir/$consumer"
    }

    # The one failure path: wipe the render, record the class, exit 78.
    fail() {
      classified=1
      rm -f "$conf"
      write_status "render-invalid:$1" || true
      echo "wg-egress-run: $consumer: render-invalid:$1" >&2
      exit 78
    }

    # errexit can stop the script anywhere; an unclassified exit is still a classified one.
    on_exit() {
      rc=$?
      if [ "$classified" = 0 ] && [ "$rc" != 0 ]; then
        rm -f "$conf"
        write_status "render-invalid:internal" || true
        echo "wg-egress-run: $consumer: render-invalid:internal" >&2
        exit 78
      fi
    }
    trap on_exit EXIT

    # 1. A clean 0700 render directory: any conf a previous run left behind goes first.
    rm -rf "$render_dir"
    mkdir -p "$render_dir"
    chmod 0700 "$render_dir"

    # 2. Fail closed on a missing or empty input, then check the role file by KEY NAMES only.
    [ -s "$role_file" ] || fail role-missing
    [ -s "$endpoints" ] || fail endpoints-missing

    n_key=0
    n_addr=0
    n_other=0
    sec_pk=""
    sec_addr=""
    while IFS= read -r sec_line || [ -n "$sec_line" ]; do
      [[ "$sec_line" =~ ^[[:space:]]*$ ]] && continue
      sec_key=''${sec_line%%=*}
      sec_key=''${sec_key//[[:space:]]/}
      case "$sec_key" in
        PrivateKey) n_key=$((n_key + 1)); sec_pk=''${sec_line#*=} ;;
        Address) n_addr=$((n_addr + 1)); sec_addr=''${sec_line#*=} ;;
        *) n_other=$((n_other + 1)) ;;
      esac
    done < "$role_file"
    sec_line=""
    sec_key=""
    [ "$n_key" = 1 ] && [ "$n_addr" = 1 ] && [ "$n_other" = 0 ] || fail role-keys

    # 3. Resolve this consumer's label. In strict mode, two labels on one host fail (A8).
    declare -A sec_hosts=()
    declare -A labels=()
    found=0
    sec_ep=""
    sec_socks=""
    sec_pub=""
    while IFS= read -r sec_line || [ -n "$sec_line" ]; do
      [[ "$sec_line" =~ ^[[:space:]]*(#|$) ]] && continue
      [[ "$sec_line" =~ ^[[:space:]]*(s[0-9]+)[[:space:]]*=(.*)$ ]] || fail endpoints-syntax
      label=''${BASH_REMATCH[1]}
      sec_rest=''${BASH_REMATCH[2]}
      [ -z "''${labels[$label]:-}" ] || fail endpoints-syntax
      labels[$label]=1
      sec_l_ep=""
      sec_l_socks=""
      sec_l_pub=""
      set -f
      # shellcheck disable=SC2206 # word splitting into fields is the point; globbing is off
      sec_fields=($sec_rest)
      set +f
      for sec_f in "''${sec_fields[@]}"; do
        case "$sec_f" in
          socks=*) sec_l_socks=''${sec_f#socks=} ;;
          pub=*) sec_l_pub=''${sec_f#pub=} ;;
          *=*) fail endpoints-syntax ;;
          *) [ -z "$sec_l_ep" ] || fail endpoints-syntax; sec_l_ep=$sec_f ;;
        esac
      done
      [[ "$sec_l_ep" =~ ^[^[:space:]]+:[0-9]+$ ]] || fail endpoints-syntax
      sec_host=''${sec_l_ep%:*}
      sec_host=''${sec_host,,}
      if [ "$strict" = 1 ]; then
        [ -z "''${sec_hosts[$sec_host]:-}" ] || fail endpoint-dup
        sec_hosts[$sec_host]=1
      fi
      if [ "$label" = "$server" ]; then
        found=1
        sec_ep=$sec_l_ep
        sec_socks=$sec_l_socks
        sec_pub=$sec_l_pub
      fi
    done < "$endpoints"
    sec_line=""
    sec_rest=""
    sec_fields=()
    sec_hosts=()
    [ "$found" = 1 ] || fail label

    # Both peer-key shapes (gate M-PK picks the values): the Nix option, or `pub=` per label.
    ${
      if peerPublicKey == null then
        ''[ -n "$sec_pub" ] || fail pub-missing''
      else
        ''[ -z "$sec_pub" ] || fail pub-ambiguous''
    }
    if [ "$socks_target" = 1 ]; then
      [ -n "$sec_socks" ] || fail socks-missing
    fi

    # 4b. socks5-udp: sing-box instead of wireproxy, whose SOCKS5 is CONNECT-only. The values
    #     are checked against a strict alphabet first, so nothing in them can break the JSON;
    #     then the same `sec_*` builtins-only rule writes them file-to-file (printf is a builtin).
    if [ "$kind" = socks5-udp ]; then
      conf="$render_dir/sing-box.json"
      sec_pk=''${sec_pk//[[:space:]]/}
      sec_addr=''${sec_addr//[[:space:]]/}
      [[ "$sec_pk" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail role-values
      [[ "$sec_addr" =~ ^[0-9a-fA-F:./,]+$ ]] || fail role-values
      ${
        if peerPublicKey == null then
          ''[[ "$sec_pub" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail endpoints-syntax''
        else
          "sec_pub=${q peerPublicKey}"
      }
      sec_host=''${sec_ep%:*}
      sec_host=''${sec_host#[}
      sec_host=''${sec_host%]}
      sec_port=''${sec_ep##*:}
      [[ "$sec_host" =~ ^[A-Za-z0-9.:-]+$ ]] || fail endpoints-syntax
      # No IPv6 tunnel address: resolve A records only, or a dual-stack name dials a dead family.
      strategy=prefer_ipv4
      [[ "$sec_addr" == *:* ]] || strategy=ipv4_only
      {
        printf '{"log":{"level":"warn"},\n'
        printf '"dns":{"servers":[{"type":"local","tag":"local"},{"type":"udp","tag":"tunnel","server":"%s","detour":"wg"}],"final":"tunnel","strategy":"%s"},\n' ${q (lib.head dns)} "$strategy"
        # mixed = SOCKS5 (UDP ASSOCIATE kept: same socks.HandleConnectionEx, UDP on) plus HTTP
        # CONNECT on the same port, for clients whose SOCKS path is broken (Jackett's
        # SocksWebProxy bridge got HTTP 400 here, 2026-12-31) at no extra WireGuard session.
        printf '"inbounds":[{"type":"mixed","tag":"in","listen":"127.0.0.1","listen_port":%s}],\n' "$port"
        printf '"endpoints":[{"type":"wireguard","tag":"wg","system":false,"domain_resolver":"local",'
        printf '"address":["%s"],' "''${sec_addr//,/\",\"}"
        printf '"private_key":"%s",' "$sec_pk"
        printf '"peers":[{"address":"%s","port":%s,"public_key":"%s",' "$sec_host" "$sec_port" "$sec_pub"
        printf '"allowed_ips":["0.0.0.0/0","::/0"],"persistent_keepalive_interval":25}]}],\n'
        printf '"route":{"rules":[{"action":"resolve","server":"tunnel"}],"final":"wg","default_domain_resolver":"tunnel"}}\n'
      } > "$conf"
      sec_pk=""
      sec_addr=""
      sec_ep=""
      sec_host=""
      sec_port=""
      sec_pub=""
      sec_socks=""

      # sing-box's own parser, classified by exit code; its output is never shown.
      sing-box check -c "$conf" > /dev/null 2>&1 || fail sing-box-check
      gen=$(readlink ${q secretsDir} 2> /dev/null || echo none)
      write_status ok "gen=$gen"
      if [ "$check" = 1 ]; then
        rm -f "$conf"
        classified=1
        exit 0
      fi
      classified=1
      trap - EXIT
      exec sing-box run -c "$conf"
    fi
    sec_pk=""
    sec_addr=""

    # 4. Render ONE file, secret bytes file-to-file. The role file may lack a final newline,
    #    so a newline always follows it.
    {
      printf '[Interface]\n'
      cat "$role_file"
      printf '\nDNS = %s\n\n[Peer]\n' ${q (lib.concatStringsSep ", " dns)}
      ${
        if peerPublicKey == null then
          ''printf 'PublicKey = %s\n' "$sec_pub"''
        else
          "printf 'PublicKey = %s\\n' ${q peerPublicKey}"
      }
      printf 'Endpoint = %s\n' "$sec_ep"
      printf 'AllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n\n'
      case "$kind" in
        http) printf '[http]\nBindAddress = 127.0.0.1:%s\n' "$port" ;;
        socks5) printf '[Socks5]\nBindAddress = 127.0.0.1:%s\n' "$port" ;;
        tcp-forward) printf '[TCPClientTunnel]\nBindAddress = 127.0.0.1:%s\nTarget = %s\n' "$port" "$sec_socks" ;;
      esac
    } > "$conf"
    sec_ep=""
    sec_socks=""
    sec_pub=""

    # 5. wireproxy's own parser, classified by exit code; its output is never shown.
    wireproxy -n -c "$conf" > /dev/null 2>&1 || fail wireproxy-n

    # 6. The status line the gauges read: class, epoch, agenix generation.
    gen=$(readlink ${q secretsDir} 2> /dev/null || echo none)
    write_status ok "gen=$gen"

    if [ "$check" = 1 ]; then
      rm -f "$conf"
      classified=1
      exit 0
    fi

    # 7. exec, never -d: launchd (or wg-lease) supervises the real wireproxy pid.
    classified=1
    trap - EXIT
    exec wireproxy -c "$conf"
  '';
}

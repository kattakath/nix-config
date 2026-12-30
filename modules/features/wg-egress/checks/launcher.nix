# The launcher, run in the build sandbox against throwaway keys made with `wg genkey` AT
# BUILD TIME (never committed). Every negative case asserts the exit code AND the status
# class, and the positive controls reach `ok` through the real `wireproxy -n` (`--check`
# stops before the exec).
#
# The fixture paths are unknown at eval, so the launchers are built with `@FIX@` paths and
# the test runs a copy with the fixture directory substituted in; the built originals are
# what shellcheck passed. Endpoints are TEST-NET IP literals: `wireproxy -n` resolves the
# Endpoint, and the sandbox has no DNS. HOME is a fresh writable directory, so no "expect
# 78" case can pass because a mkdir failed.
{
  pkgs,
  # ../packages/wg-egress-run.nix, imported with its tools by ../flake-module.nix.
  mkLauncher,
}:
let
  consumers = {
    c-http = {
      rolePath = "@FIX@/role";
      server = "s1";
      listener = {
        kind = "http";
        port = 18101;
        socksTarget = false;
      };
    };
    c-socks = {
      rolePath = "@FIX@/role";
      server = "s2";
      listener = {
        kind = "socks5";
        port = 18102;
        socksTarget = false;
      };
    };
    c-fwd = {
      rolePath = "@FIX@/role";
      server = "s1";
      listener = {
        kind = "tcp-forward";
        port = 18103;
        socksTarget = true;
      };
    };
    c-udp = {
      rolePath = "@FIX@/role";
      server = "s2";
      listener = {
        kind = "socks5-udp";
        port = 18105;
        socksTarget = false;
      };
    };
    c-miss = {
      rolePath = "@FIX@/role";
      server = "s9";
      listener = {
        kind = "http";
        port = 18104;
        socksTarget = false;
      };
    };
  };
  common = {
    dns = [ "10.64.0.1" ];
    endpointsPath = "@FIX@/endpoints";
    secretsDir = "@FIX@/agenix";
    inherit consumers;
  };
  # Per-label `pub=` (peerPublicKey null), strict.
  perLabel = mkLauncher (
    common
    // {
      strict = true;
      peerPublicKey = null;
    }
  );
  # The same, pairSharing = true (A8 off).
  sharing = mkLauncher (
    common
    // {
      strict = false;
      peerPublicKey = null;
    }
  );
  # The single provider-wide key from Nix (a public value; 32 zero bytes is a valid shape).
  nixPub = mkLauncher (
    common
    // {
      strict = true;
      peerPublicKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
    }
  );
in
pkgs.runCommand "wg-egress-launcher"
  {
    nativeBuildInputs = [
      pkgs.wireguard-tools
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
    ];
  }
  ''
    set -euo pipefail
    fail() { echo "FAIL: $*" >&2; exit 1; }

    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    fx="$TMPDIR/fx"
    mkdir -p "$fx"
    for v in perLabel:${perLabel} sharing:${sharing} nixPub:${nixPub}; do
      sed "s|@FIX@|$fx|g" "''${v#*:}/bin/wg-egress-run" > "$TMPDIR/''${v%%:*}"
      chmod +x "$TMPDIR/''${v%%:*}"
    done

    # ---- static: no xtrace, and no sec_* variable on an external command or stderr ----
    script=${perLabel}/bin/wg-egress-run
    if grep -nE 'set -[a-z]*x|xtrace' "$script"; then fail "the launcher turns on xtrace"; fi
    if grep -nE 'sec_' "$script" \
      | grep -E '(^|[^a-z_])(echo|cat|rm|mkdir|mv|date|readlink|wireproxy|sing-box|chmod|export|env|logger)([^a-z_]|$)|>&2'; then
      fail "a sec_* variable reaches an external command or stderr"
    fi

    # ---- fixtures, made now ----
    priv=$(wg genkey)
    pub=$(printf '%s' "$priv" | wg pubkey)
    good_role() { printf 'PrivateKey = %s\nAddress = 10.66.0.2/32\n' "$priv" > "$fx/role"; }
    endpoints() { printf '%s\n' "$@" > "$fx/endpoints"; }
    std_endpoints() {
      endpoints "s1 = 192.0.2.1:51820 socks=10.64.0.1:1080 pub=$pub" "s2 = 192.0.2.2:51820 pub=$pub"
    }

    status_of() { cut -d' ' -f1 "$HOME/.local/state/wg-egress/status/$1"; }
    # case <name> <launcher> <consumer> <exit> <status class or ->
    case_() {
      local name=$1 launcher=$2 consumer=$3 want_rc=$4 want_class=$5 rc=0
      "$TMPDIR/$launcher" --check "$consumer" > "$TMPDIR/out" 2>&1 || rc=$?
      [ "$rc" = "$want_rc" ] || fail "$name: exit $rc, wanted $want_rc"
      if [ "$want_class" != - ]; then
        got=$(status_of "$consumer")
        [ "$got" = "$want_class" ] || fail "$name: status $got, wanted $want_class"
      fi
      # No fixture key text anywhere the launcher writes, and no render left behind.
      for k in "$priv" GARBAGEKEYMARKER; do
        if grep -rqF -- "$k" "$TMPDIR/out" "$HOME/.local/state"; then fail "$name: key text leaked"; fi
      done
      if [ -d "$HOME/Library/Caches/wg-egress/run/$consumer" ]; then
        [ -z "$(ls -A "$HOME/Library/Caches/wg-egress/run/$consumer")" ] || fail "$name: render residue"
        [ "$(stat -c %a "$HOME/Library/Caches/wg-egress/run/$consumer")" = 700 ] || fail "$name: render dir not 0700"
      fi
      echo "ok $name"
    }

    good_role
    std_endpoints
    # Positive controls, through the real `wireproxy -n`; a stale file must be wiped.
    mkdir -p "$HOME/Library/Caches/wg-egress/run/c-http"
    echo stale > "$HOME/Library/Caches/wg-egress/run/c-http/stale"
    case_ http-ok perLabel c-http 0 ok
    grep -q ' gen=none$' "$HOME/.local/state/wg-egress/status/c-http" || fail "status lacks gen="
    case_ socks-ok perLabel c-socks 0 ok
    case_ tcp-forward-ok perLabel c-fwd 0 ok
    # socks5-udp: the sing-box render, through the real `sing-box check`, both peer-key shapes.
    case_ socks5-udp-ok perLabel c-udp 0 ok
    printf 'PrivateKey = %s\nAddress = 10.66.0.2/32, fd00:66::2/128\n' "$priv" > "$fx/role"
    case_ socks5-udp-dual-stack perLabel c-udp 0 ok
    printf 'PrivateKey = GARBAGEKEYMARKER\nAddress = 10.66.0.2/32\n' > "$fx/role"
    case_ socks5-udp-garbage-key perLabel c-udp 78 render-invalid:role-values
    printf 'PrivateKey = %s\nAddress = 10.66.0.2/32"}\n' "$priv" > "$fx/role"
    case_ socks5-udp-json-break perLabel c-udp 78 render-invalid:role-values
    good_role
    endpoints "s2 = 192.0.2.2:51820"
    case_ socks5-udp-nix-pub nixPub c-udp 0 ok
    endpoints 's2 = bad"host:51820 pub='"$pub"
    case_ socks5-udp-bad-host perLabel c-udp 78 render-invalid:endpoints-syntax
    std_endpoints

    # Role files: no final newline and blank lines are fine; key NAMES are checked.
    printf 'PrivateKey = %s\nAddress = 10.66.0.2/32' "$priv" > "$fx/role"
    case_ role-no-final-newline perLabel c-http 0 ok
    printf '\nPrivateKey = %s\n\nAddress = 10.66.0.2/32\n\n' "$priv" > "$fx/role"
    case_ role-blank-lines perLabel c-http 0 ok
    printf 'PrivateKey = %s\nAdress = 10.66.0.2/32\n' "$priv" > "$fx/role"
    case_ role-bad-key-name perLabel c-http 78 render-invalid:role-keys
    printf 'PrivateKey = %s\nAddress = 10.66.0.2/32\nDNS = 1.1.1.1\n' "$priv" > "$fx/role"
    case_ role-extra-key perLabel c-http 78 render-invalid:role-keys
    printf 'PrivateKey = %s\nPrivateKey = %s\nAddress = 10.66.0.2/32\n' "$priv" "$priv" > "$fx/role"
    case_ role-two-keys perLabel c-http 78 render-invalid:role-keys
    # Valid names, garbage value: this one reaches wireproxy -n, whose error quotes the key.
    printf 'PrivateKey = GARBAGEKEYMARKER\nAddress = 10.66.0.2/32\n' > "$fx/role"
    case_ wireproxy-n-garbage-key perLabel c-http 78 render-invalid:wireproxy-n
    : > "$fx/role"
    case_ role-empty perLabel c-http 78 render-invalid:role-missing
    rm -f "$fx/role"
    case_ role-missing perLabel c-http 78 render-invalid:role-missing
    good_role

    # Endpoints.
    rm -f "$fx/endpoints"
    case_ endpoints-missing perLabel c-http 78 render-invalid:endpoints-missing
    std_endpoints
    case_ missing-label perLabel c-miss 78 render-invalid:label
    endpoints "s1 = 192.0.2.1:51820 pub=$pub" "s1 = 192.0.2.2:51820 pub=$pub"
    case_ duplicate-label perLabel c-http 78 render-invalid:endpoints-syntax
    endpoints "s1 = 192.0.2.1:51820 pub=$pub" "s2 = 192.0.2.3 pub=$pub"
    case_ endpoint-without-port perLabel c-http 78 render-invalid:endpoints-syntax
    endpoints "s1 = 192.0.2.1:51820 pub=$pub color=blue"
    case_ unknown-field perLabel c-http 78 render-invalid:endpoints-syntax
    # A8: two labels on one host (case-insensitive) fail in strict mode only.
    endpoints "s1 = 192.0.2.1:51820 pub=$pub" "s2 = 192.0.2.1:51821 pub=$pub"
    case_ endpoint-dup-strict perLabel c-http 78 render-invalid:endpoint-dup
    case_ endpoint-dup-sharing sharing c-http 0 ok
    std_endpoints

    # Peer-key shapes: pub= per label, the Nix option, neither, both.
    endpoints "s1 = 192.0.2.1:51820 socks=10.64.0.1:1080"
    case_ pub-missing perLabel c-http 78 render-invalid:pub-missing
    case_ nix-pub-ok nixPub c-http 0 ok
    case_ tcp-forward-nix-pub nixPub c-fwd 0 ok
    std_endpoints
    case_ pub-ambiguous nixPub c-http 78 render-invalid:pub-ambiguous
    endpoints "s1 = 192.0.2.1:51820 pub=$pub"
    case_ socks-missing perLabel c-fwd 78 render-invalid:socks-missing
    std_endpoints

    # Usage errors.
    case_ unknown-consumer perLabel nobody 64 -
    rc=0
    "$TMPDIR/perLabel" > /dev/null 2>&1 || rc=$?
    [ "$rc" = 64 ] || fail "no argument: exit $rc"

    touch "$out"
  ''

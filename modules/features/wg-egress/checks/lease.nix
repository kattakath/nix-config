# wg-lease in the build sandbox, against a REAL wireproxy (the launcher execs it) and
# throwaway keys made with `wg genkey` at build time (never committed). Endpoints are
# TEST-NET literals: nothing handshakes, but wireproxy opens its loopback listener, which
# is what the listener-accept readiness probe waits for. One variant keeps a real probe
# URL and must read 69.
#
# Covered: N slots + 1 -> 75 (and the rejection line); the pair lock (A9); exit-code
# pass-through; fds 8/9 never reach the command (by behaviour: a command's leftover
# background process does not keep the slot); the SIGKILL matrix (wrapper killed -> the
# orphan wireproxy keeps the slot until it exits; wireproxy killed -> the wrapper exits
# 69 and frees it); the detached cool-down (the caller returns at once, the slot stays
# held, then frees); render-invalid -> 78 with no cool-down; a roster with no slots.
#
# Like checks/launcher.nix, the scripts are built with `@FIX@` paths and run as copies
# with the fixture directory (and the copied launcher's path) substituted in.
{
  pkgs,
  # ../packages/wg-egress-run.nix and ../packages/wg-lease.nix, imported with their tools.
  mkLauncher,
  mkLease,
}:
let
  inherit (pkgs) lib;
  od = role: server: kind: port: {
    mode = "on-demand";
    inherit role server;
    listener = {
      inherit kind port;
      socksTarget = kind == "tcp-forward";
    };
  };
  roster = {
    od-a = od "r1" "s1" "http" 18201;
    od-b = od "r2" "s2" "socks5" 18202;
    od-c = od "r3" "s3" "http" 18203;
    # The same (role, label) as od-a: the pair lock must exclude it.
    od-pair = od "r1" "s1" "http" 18204;
    od-miss = od "r1" "s9" "http" 18205;
    fwd = od "r3" "s1" "tcp-forward" 18207;
    ao = (od "r2" "s3" "http" 18206) // {
      mode = "always-on";
    };
  };
  launcher = mkLauncher {
    strict = true;
    dns = [ "10.64.0.1" ];
    peerPublicKey = null;
    endpointsPath = "@FIX@/endpoints";
    secretsDir = "@FIX@/agenix";
    consumers = lib.mapAttrs (_: c: {
      rolePath = "@FIX@/role";
      inherit (c) server listener;
    }) roster;
  };
  leaseOf =
    {
      slots,
      cooldownSeconds ? 0,
      probeUrl ? null,
      readySeconds ? 15,
      consumers ? roster,
    }:
    mkLease {
      inherit
        slots
        cooldownSeconds
        probeUrl
        readySeconds
        launcher
        ;
      strict = true;
      consumers = lib.mapAttrs (_: c: {
        inherit (c) mode role server;
        inherit (c.listener) kind port;
        leaseWaitSeconds = 0;
      }) consumers;
    };
  variants = {
    L = leaseOf { slots = 2; };
    Lcool = leaseOf {
      slots = 1;
      cooldownSeconds = 5;
    };
    Lprobe = leaseOf {
      slots = 1;
      probeUrl = "http://192.0.2.9/";
      readySeconds = 2;
    };
    # The live host today: every consumer always-on.
    Lzero = leaseOf {
      slots = 0;
      consumers = {
        inherit (roster) ao;
      };
    };
  };
in
pkgs.runCommand "wg-egress-lease"
  {
    nativeBuildInputs = [
      pkgs.wireguard-tools
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
      pkgs.util-linux
      pkgs.procps
    ];
    # Loopback listeners inside the darwin sandbox.
    __darwinAllowLocalNetworking = true;
  }
  ''
    set -euo pipefail
    fail() { echo "FAIL: $*" >&2; exit 1; }

    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    fx="$TMPDIR/fx"
    mkdir -p "$fx"
    st="$HOME/.local/state/wg-egress"

    sed "s|@FIX@|$fx|g" ${launcher}/bin/wg-egress-run > "$TMPDIR/wg-egress-run"
    chmod +x "$TMPDIR/wg-egress-run"
    ${lib.concatStrings (
      lib.mapAttrsToList (n: v: ''
        sed -e "s|${launcher}/bin/wg-egress-run|$TMPDIR/wg-egress-run|g" ${v}/bin/wg-lease > "$TMPDIR/${n}"
        chmod +x "$TMPDIR/${n}"
        grep -q "$TMPDIR/wg-egress-run" "$TMPDIR/${n}" || fail "${n}: launcher path not substituted"
      '') variants
    )}
    L="$TMPDIR/L"

    # ---- static ----
    if grep -nE 'set -[a-z]*x|xtrace' ${variants.L}/bin/wg-lease; then fail "wg-lease turns on xtrace"; fi

    # ---- fixtures ----
    priv=$(wg genkey)
    pub=$(printf '%s' "$priv" | wg pubkey)
    printf 'PrivateKey = %s\nAddress = 10.66.0.2/32\n' "$priv" > "$fx/role"
    printf '%s\n' "s1 = 192.0.2.1:51820 socks=10.64.0.1:1080 pub=$pub" \
      "s2 = 192.0.2.2:51820 pub=$pub" "s3 = 192.0.2.3:51820 pub=$pub" > "$fx/endpoints"

    rc_of() { local rc=0; "$@" > "$TMPDIR/out" 2>&1 || rc=$?; echo "$rc"; }
    expect() { local want=$1 name=$2 got; shift 2; got=$(rc_of "$@"); [ "$got" = "$want" ] || { cat "$TMPDIR/out" >&2; fail "$name: exit $got, wanted $want"; }; echo "ok $name"; }
    busy() { ! flock -n "$st/slots/$1" true; }
    free() { [ ! -e "$st/slots/$1" ] || flock -n "$st/slots/$1" true; }
    until_() { for _ in $(seq 1 100); do if "$@"; then return 0; fi; sleep 0.2; done; return 1; }
    holder_pid() { local a b p e; read -r a b p e < "$st/holders/$1"; echo "$p"; }
    is_held() { busy "$1" && grep -q "^held $2 " "$st/holders/$1" 2> /dev/null && (: <> "/dev/tcp/127.0.0.1/$3") 2> /dev/null; }
    alive() { kill -0 "$1" 2> /dev/null; }

    # ---- usage, mode, env ----
    expect 64 no-args "$L"
    expect 64 no-dashdash "$L" run od-a true
    expect 64 unknown-consumer "$L" run nobody -- true
    expect 64 always-on-run "$L" run ao -- true
    expect 64 always-on-hold "$L" hold ao
    expect 0 env-http "$L" env od-a
    grep -qx 'export HTTPS_PROXY=http://127.0.0.1:18201' "$TMPDIR/out" || fail "env http"
    expect 0 env-socks "$L" env od-b
    grep -qx 'export all_proxy=socks5h://127.0.0.1:18202' "$TMPDIR/out" || fail "env socks5"
    expect 64 env-tcp-forward "$L" env fwd
    expect 0 mode-on-demand "$L" mode od-a
    [ "$(cat "$TMPDIR/out")" = on-demand ] || fail "mode on-demand"
    expect 0 mode-always-on "$L" mode ao
    [ "$(cat "$TMPDIR/out")" = always-on ] || fail "mode always-on"
    expect 64 mode-unknown "$L" mode nobody
    expect 64 mode-no-arg "$L" mode

    # ---- a lease runs the command against a live listener, passes its exit code ----
    expect 0 run-true "$L" run od-a -- true
    expect 7 run-exit-code "$L" run od-a -- bash -c 'exit 7'
    expect 0 listener-live-under-lease "$L" run od-a -- bash -c ': <> /dev/tcp/127.0.0.1/18201'
    free 0 || fail "slot 0 still held after run (cool-down 0)"
    [ ! -e "$st/holders/0" ] || fail "holder file left behind"
    [ "$(cut -d' ' -f1 "$st/status/od-a")" = ok ] || fail "launcher status not ok"

    # fds 8/9: the command's leftover background process must not keep the slot.
    expect 0 cmd-leaves-orphan "$L" run od-a -- bash -c 'sleep 30 < /dev/null > /dev/null 2>&1 & echo $! > '"$TMPDIR"'/orphan'
    alive "$(cat "$TMPDIR/orphan")" || fail "orphan fixture not running"
    free 0 || fail "the command's orphan holds the slot: fd 9 leaked into the command"
    for f in "$st"/pairs/*; do flock -n "$f" true || fail "the command's orphan holds a pair lock: fd 8 leaked"; done
    kill "$(cat "$TMPDIR/orphan")"
    echo "ok fds-8-9-not-inherited"

    # ---- N slots + 1 -> 75, and the pair lock ----
    "$L" hold od-a > /dev/null 2>&1 &
    ha=$!
    until_ is_held 0 od-a 18201 || fail "hold od-a never held slot 0"
    "$L" hold od-b > /dev/null 2>&1 &
    hb=$!
    until_ is_held 1 od-b 18202 || fail "hold od-b never held slot 1"
    "$L" status > "$TMPDIR/status"
    grep -q '^slot 0 held od-a pid ' "$TMPDIR/status" && grep -q '^slot 1 held od-b pid ' "$TMPDIR/status" || fail "status: $(cat "$TMPDIR/status")"
    expect 75 n-plus-one "$L" run od-c -w 0 -- true
    grep -q ' od-c$' "$st/rejections" || fail "no rejection line for od-c"
    t0=$(date +%s)
    expect 75 n-plus-one-waits "$L" run od-c -w 2 -- true
    [ $(($(date +%s) - t0)) -ge 2 ] || fail "-w 2 gave up early"
    kill -TERM "$hb"
    wait "$hb" || true
    until_ free 1 || fail "hold od-b released nothing"
    expect 75 pair-lock "$L" run od-pair -w 0 -- true
    grep -q 'pair r1@s1 is busy' "$TMPDIR/out" || fail "pair-lock reason"
    expect 0 other-pair-free "$L" run od-c -w 0 -- true
    kill -TERM "$ha"
    wait "$ha" || true
    until_ free 0 || fail "hold od-a released nothing"

    # ---- SIGKILL matrix ----
    # The wrapper: the orphan wireproxy keeps the slot (fail-safe) until it exits.
    rm -f "$TMPDIR/cmdpid"
    "$L" run od-a -- bash -c 'echo $$ > '"$TMPDIR"'/cmdpid; exec sleep 60' > /dev/null 2>&1 &
    w=$!
    until_ is_held 0 od-a 18201 || fail "run od-a never held"
    until_ test -s "$TMPDIR/cmdpid" || fail "command never started"
    wp=$(holder_pid 0)
    kill -KILL "$w"
    sleep 1
    alive "$wp" || fail "wireproxy died with its wrapper"
    busy 0 || fail "wrapper SIGKILL freed the slot while wireproxy runs (over-admits)"
    kill -TERM "$wp"
    until_ free 0 || fail "slot not freed after the orphan wireproxy exited"
    kill "$(cat "$TMPDIR/cmdpid")"
    echo "ok sigkill-wrapper"
    # wireproxy: the wrapper sees it, stops the command, exits 69, frees the slot.
    rm -f "$TMPDIR/cmdpid"
    "$L" run od-a -- bash -c 'echo $$ > '"$TMPDIR"'/cmdpid; exec sleep 60' > /dev/null 2>&1 &
    w=$!
    until_ is_held 0 od-a 18201 || fail "run od-a never held (2)"
    until_ test -s "$TMPDIR/cmdpid" || fail "command never started"
    kill -KILL "$(holder_pid 0)"
    rc=0
    wait "$w" || rc=$?
    [ "$rc" = 69 ] || fail "wrapper exit $rc after wireproxy SIGKILL, wanted 69"
    free 0 || fail "slot held after wireproxy SIGKILL"
    sleep 0.5
    ! alive "$(cat "$TMPDIR/cmdpid")" || fail "command left running after wireproxy died"
    echo "ok sigkill-wireproxy"

    # ---- cool-down: detached, the caller returns at once ----
    t0=$(date +%s)
    said=$("$TMPDIR/Lcool" run od-a -- echo hi)
    [ "$said" = hi ] || fail "cool-down: output $said"
    [ $(($(date +%s) - t0)) -le 3 ] || fail "the caller waited for the 5 s cool-down"
    busy 0 || fail "slot not cooling after release"
    grep -q '^cooling od-a ' "$st/holders/0" || fail "holder not marked cooling"
    expect 75 cooling-slot-busy "$TMPDIR/Lcool" run od-b -w 0 -- true
    until_ free 0 || fail "cool-down never ended"
    echo "ok cooldown-detached"

    # ---- render-invalid -> 78, slot freed at once (no session, no cool-down) ----
    expect 78 render-invalid "$TMPDIR/Lcool" run od-miss -- true
    [ "$(cut -d' ' -f1 "$st/status/od-miss")" = render-invalid:label ] || fail "status class"
    free 0 || fail "render-invalid left the slot cooling"
    for k in "$priv"; do
      if grep -rqF -- "$k" "$st" "$TMPDIR/out"; then fail "key text in state or output"; fi
    done

    # ---- not ready -> 69 ----
    expect 69 not-ready "$TMPDIR/Lprobe" run od-a -- true
    free 0 || fail "not-ready left the slot held"

    # ---- a roster with no slots (every consumer always-on) ----
    expect 64 zero-slots-always-on "$TMPDIR/Lzero" run ao -- true
    expect 0 zero-slots-status "$TMPDIR/Lzero" status
    grep -q '^slots: 0' "$TMPDIR/out" || fail "zero-slot status"

    touch "$out"
  ''

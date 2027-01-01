# `opera-cdp`: Opera's CDP port, OPEN ONLY WHILE SOMETHING NEEDS IT (operator decision
# 2026-12-09, replacing always-on). Wired by the opera.nix module
# (programs.browser.opera.remoteDebugging), which states the threat model.
#
# Why on demand: Chromium M149 dropped the --enable-unsafe-extension-debugging gate on
# Extensions.loadUnpacked, so any local process that reaches the port can load an
# unpacked extension into the signed-in Opera (measured on Opera 141 = Chromium 158; it
# lasts until Opera quits). No flag closes that, so the port itself must be closed.
#
# The port needs a LAUNCH flag, so opening or closing it relaunches Opera: a graceful
# quit, then `open -a Opera --args --restore-last-session` with or without the flag.
#
# EVERY RELAUNCH CARRIES A TAB SAFETY NET (operator decision 2026-12-09). A relaunch of
# the operator's own profile came back with NO page tabs, although a throwaway profile
# restored 2/2 under every quit path tried (the cause is still open). So before any quit,
# relaunch() snapshots every normal window's page URLs through Opera's AppleScript
# dictionary (./opera-cdp-tabs.js; it needs no CDP port) into a 0600 file in the state
# dir. After the relaunch settles it reopens whatever did not come back, and posts a
# notification with COUNTS only. If the snapshot fails (no Automation consent, say),
# nothing quits. URLs are personal data: they are never printed or logged, and the file
# is deleted once every tab is back.
#
#   status            exit 0 open, 2 closed; prints live leases
#   on | off [--force]  open / close (off refuses while a lease is live, unless --force)
#   exec -- CMD…      take a LEASE, open if closed, run CMD, release. The port then STAYS
#                     open for idle-close (closeOnLastLease = false, the default); with
#                     it true, the last lease out closes it. Wrap a whole batch in one exec.
#   apply-prefs -- CMD  quit Opera, run CMD (the Preferences merge), reopen it in its old
#                     mode, all in the lock; Opera closed: just CMD. 75 under a live lease;
#                     --closed-only: 3 if Opera is running (nothing quit, CMD not run)
#   idle-close        for the launchd tick: close only if no lease, the port has gone
#                     unused for idleMinutes, AND the user has been idle that long
# Exit: 0 ok/open, 1 failure, 2 closed (status), 64 usage. `exec`: 75 (EX_TEMPFAIL) when NO
# lease was obtained (lock timeout, or Opera could not be opened, e.g. CDP busy under
# another caller's lease): CMD did not run, so a caller may retry later. Otherwise CMD's own
# exit code passes through.
#
# NEVER RESTART UNDER A LEASE. A relaunch closes every CDP target, which killed a 3-hour
# run twice on 2026-12-09. So: `on` while open is a no-op; `off` and idle-close refuse
# while any lease is live; and every open/close/lease decision happens inside one lock,
# so an `exec` joining an already-open port only adds its lease. checks.<system>.opera-cdp
# runs two overlapping leases against a stub and asserts exactly ONE relaunch.
#
# `exec` exports OPERA_CDP_PORT and OPERA_CDP_URL to CMD. From a launchd job with a
# minimal PATH, call the stable profile path /etc/profiles/per-user/<user>/bin/opera-cdp.
#
# Leases are files named by PID under $XDG_STATE_HOME/opera-cdp/leases; a lease whose
# PID is gone is pruned, so a crashed caller cannot hold the port open forever.
# OPERA_CDP_STUB (tests only): a program called as `<stub> probe|running|open-cdp|
# open-plain|quit|user-idle|snapshot FILE|count|reconcile FILE|notify MSG`, replacing
# Opera, curl, ioreg and osascript.
{
  writeShellApplication,
  curl,
  coreutils,
  gnused,
  jq,
  port ? 9222,
  closeOnLastLease ? false,
  idleMinutes ? 15,
  # Opera's Default/Preferences (the module passes its one `profile` binding). null keeps
  # the standard macOS path, resolved at run time (tests and standalone builds).
  prefsFile ? null,
}:
let
  tabsJs = ./opera-cdp-tabs.js;
in
writeShellApplication {
  name = "opera-cdp";
  runtimeInputs = [
    curl
    coreutils
    gnused
    jq
  ];
  text = ''
    port=${toString port}
    close_on_last=${if closeOnLastLease then "1" else "0"}
    idle_s=$(( ${toString idleMinutes} * 60 ))
    state="''${XDG_STATE_HOME:-$HOME/.local/state}/opera-cdp"
    leases="$state/leases"
    stamp="$state/last-use"
    mkdir -p "$leases"
    stub="''${OPERA_CDP_STUB:-}"
    prefs_file=${
      if prefsFile == null then
        ''"$HOME/Library/Application Support/com.operasoftware.Opera/Default/Preferences"''
      else
        builtins.toJSON prefsFile
    }

    cdp_up() {
      if [ -n "$stub" ]; then "$stub" probe; return; fi
      # grep -c reads the whole body: -q exits at the first match, curl then fails writing into
      # the closed pipe, and pipefail reads that as DOWN, which makes `on`/`exec` relaunch Opera.
      curl -fsS --max-time 2 "http://127.0.0.1:$port/json/version" 2>/dev/null | grep -c 'OPR/' >/dev/null
    }
    running() { if [ -n "$stub" ]; then "$stub" running; else /usr/bin/pgrep -xq Opera; fi; }
    # --restore-last-session is MANDATORY on every launch: the operator's profile does NOT
    # restore tabs on a plain `open -a Opera` relaunch (measured 2026-12-09: 0 of 4 web tabs
    # back without it, 1/1 with it). The safety net below covers a case where it still
    # does not. The stub gets the same argv, so checks.<system>.opera-cdp asserts the flag.
    open_cdp() {
      local a=(--restore-last-session --remote-debugging-port="$port" --remote-debugging-address=127.0.0.1)
      if [ -n "$stub" ]; then "$stub" open-cdp "''${a[@]}"; return; fi
      /usr/bin/open -a Opera --args "''${a[@]}"
    }
    open_plain() {
      local a=(--restore-last-session)
      if [ -n "$stub" ]; then "$stub" open-plain "''${a[@]}"; return; fi
      /usr/bin/open -a Opera --args "''${a[@]}"
    }
    tabs() { # tabs snapshot FILE | count | reconcile FILE
      if [ -n "$stub" ]; then "$stub" "$@"; return; fi
      /usr/bin/osascript -l JavaScript ${tabsJs} "$@"
    }
    notify() {
      if [ -n "$stub" ]; then "$stub" notify "$1"; return; fi
      /usr/bin/osascript -e "display notification \"$1\" with title \"opera-cdp\"" >/dev/null 2>&1 || true
    }
    snapfile="$state/tabs.json"
    between=() # apply-prefs: the command relaunch runs while Opera is down
    # A quit Apple Event that meets Opera's "Quit Opera?" dialog stays PENDING inside
    # Opera after we give up: a later click on Quit (or a stray Return on the default
    # button) then exits Opera with no relaunch. A sent event cannot be revoked, so the
    # quit is never sent unless the profile has that warning OFF
    # (ui.warn_on_quitting_opera_with_multiple_tabs = false, declared in programs.browser.opera;
    # unset or true shows the dialog with 3+ tabs, measured on throwaways 2026-12-09).
    # The bounded timeout keeps osascript from blocking for the default 120 s.
    quit_warning_off() {
      if [ -n "$stub" ]; then [ "$("$stub" quit-warn)" = false ]; return; fi
      [ "$(jq -r '.ui.warn_on_quitting_opera_with_multiple_tabs' "$prefs_file" 2>/dev/null)" = false ]
    }
    quit() {
      if [ -n "$stub" ]; then "$stub" quit; return; fi
      /usr/bin/osascript -e 'with timeout of 20 seconds' -e 'tell application "Opera" to quit' -e 'end timeout' >/dev/null 2>&1 || true
    }
    # Extensions loaded through CDP Extensions.loadUnpacked carry INSTALLED_VIA_CDP
    # (creation flag 1 << 15), and Chromium DELETES them on every start
    # (ExtensionPrefs::CleanUpCdpInstalledExtensions; reproduced on a throwaway Opera
    # profile 2026-12-21: gone from both prefs files after one restart). opera-cdp cannot
    # keep them, since Secure Preferences is HMAC-protected, so a relaunch only WARNS
    # (operator decision 2026-12-21). A real "Load unpacked" has no such flag and survives.
    # Opera keeps them under extensions.opsettings; stock Chromium under .settings.
    cdp_ext_count() {
      if [ -n "$stub" ]; then "$stub" cdp-exts; return; fi
      jq '[(.extensions.opsettings // {}), (.extensions.settings // {}) | .[]
           | select(((.creation_flags // 0) / 32768 | floor) % 2 == 1)] | length' \
        "$(dirname "$prefs_file")/Secure Preferences" 2>/dev/null || echo 0
    }
    user_idle_s() {
      if [ -n "$stub" ]; then "$stub" user-idle; return; fi
      # awk reads ALL of ioreg's output: an early `exit` kills ioreg with SIGPIPE, which
      # pipefail + set -e turned into exit 141 on every tick (2,672 runs to 2026-12-21),
      # so idle-close never reached its close decision.
      /usr/sbin/ioreg -c IOHIDSystem | /usr/bin/awk '/HIDIdleTime/ && !done {print int($NF/1000000000); done = 1}'
    }
    touch_use() { : > "$stamp"; }

    # ONE critical section for every open/close and lease decision. Without it two
    # `exec`s arriving while the port is closed would BOTH relaunch Opera, and the
    # second relaunch kills every CDP target of the first. A directory is an atomic
    # lock on any POSIX filesystem; it carries its owner's PID so a crashed holder's
    # lock is reclaimed instead of wedging every later caller.
    lockdir="$state/lock"
    lock() {
      for _ in $(seq 1 600); do
        if mkdir "$lockdir" 2>/dev/null; then echo "$$" > "$lockdir/pid"; return 0; fi
        owner="$(cat "$lockdir/pid" 2>/dev/null || true)"
        if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then rm -rf "$lockdir"; continue; fi
        sleep 0.2
      done
      echo "opera-cdp: lock held for 2 min by PID ''${owner:-?}; giving up" >&2
      return 1
    }
    unlock() { rm -rf "$lockdir"; }

    live_leases() {
      local f n=0
      for f in "$leases"/*; do
        [ -e "$f" ] || continue
        if kill -0 "$(basename "$f")" 2>/dev/null; then n=$((n + 1)); else rm -f "$f"; fi
      done
      echo "$n"
    }
    # Live leases other than this process's own (exec takes its lease before do_on).
    other_leases() {
      local f n=0
      for f in "$leases"/*; do
        [ -e "$f" ] || continue
        [ "$(basename "$f")" = "$$" ] && continue
        if kill -0 "$(basename "$f")" 2>/dev/null; then n=$((n + 1)); fi
      done
      echo "$n"
    }
    # A durable record of every relaunch decision, COUNTS ONLY (never a URL): a caller's
    # stderr is lost with its terminal, and the 11:25 incident could not be replayed.
    log_event() { printf '%s pid=%s %s: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" "$cmd" "$1" >>"$state/events.log"; }

    wait_for() { # wait_for <up|down>
      for _ in $(seq 1 40); do
        if [ "$1" = up ] && cdp_up; then return 0; fi
        if [ "$1" = down ] && ! cdp_up; then return 0; fi
        sleep 0.5
      done
      return 1
    }

    # After a relaunch: wait until the page-tab count holds still for 3 polls (restore
    # loads windows one by one), up to 30 s.
    settle() {
      local last=-1 same=0 n
      for _ in $(seq 1 30); do
        n="$(tabs count 2>/dev/null || echo -1)"
        if [ "$n" = "$last" ] && [ "$n" != -1 ]; then same=$((same + 1)); else same=0; fi
        [ "$same" -ge 2 ] && return 0
        last="$n"
        sleep 1
      done
    }

    relaunch() { # relaunch <cdp|plain>
      local had=0 snapped=0
      if running; then
        had=1
        if ! quit_warning_off; then
          echo "opera-cdp: Opera's \"Quit Opera?\" warning is on, so a quit could stall and exit later with no relaunch; not quitting (programs.browser.opera.preferences.ui.warn_on_quitting_opera_with_multiple_tabs = false, then activate while Opera is quit)" >&2
          return 1
        fi
        # The snapshot comes FIRST and gates the quit: no snapshot, no quit.
        if ! snapped="$( (umask 077; tabs snapshot "$snapfile") 2>/dev/null)"; then
          echo "opera-cdp: could not snapshot Opera's tabs (Automation consent for Opera?); not quitting" >&2
          return 1
        fi
        log_event "relaunch $1: snapshot $snapped tab(s), per window $(jq -c 'map(length)' "$snapfile" 2>/dev/null), $(live_leases) live lease(s)"
        local nx
        nx="$(cdp_ext_count)"
        if [ "''${nx:-0}" -gt 0 ] 2>/dev/null; then
          echo "opera-cdp: $nx extension(s) loaded over CDP (Extensions.loadUnpacked); Opera drops them on restart. Load them with opera://extensions > Load unpacked to keep them" >&2
          log_event "relaunch $1: $nx CDP-loaded extension(s) will be dropped by Opera"
          notify "Relaunching Opera drops $nx CDP-loaded extension(s). Use Load unpacked to keep them."
        fi
        quit
        for _ in $(seq 1 60); do running || break; sleep 0.5; done
        if running; then
          echo "opera-cdp: Opera did not quit (a dialog open?). Nothing relaunched; if it exits later, reopen with: open -a Opera --args --restore-last-session (tab snapshot kept)" >&2
          notify "Opera did not quit. If it exits later, reopen it from opera-cdp's note; tabs are snapshotted."
          return 1
        fi
      fi
      # apply-prefs' merge runs HERE: Opera is down and the caller holds the lock, so no
      # other `exec` can reopen Opera before the merge lands. Opera is reopened either way.
      local brc=0
      if [ "''${#between[@]}" -gt 0 ]; then
        "''${between[@]}" || brc=$?
        log_event "relaunch $1: between-step exited $brc"
      fi
      local orc=0
      if [ "$1" = cdp ]; then open_cdp || orc=$?; else open_plain || orc=$?; fi
      if [ "$orc" != 0 ]; then
        # Nothing launched: settling and reconciling would only time out. Keep the snapshot.
        echo "opera-cdp: \`open -a Opera\` failed (exit $orc); Opera is NOT running. Tab snapshot kept at $snapfile" >&2
        log_event "relaunch $1: open failed (exit $orc); snapshot kept"
        notify "Opera could not be reopened (open exit $orc). Its tabs are snapshotted."
        return 1
      fi
      if [ "$brc" != 0 ]; then echo "opera-cdp: the step run while Opera was down failed (exit $brc)" >&2; fi
      [ "$had" = 1 ] || return "$brc"
      settle
      local r
      if ! r="$(tabs reconcile "$snapfile" 2>/dev/null)"; then
        echo "opera-cdp: relaunched; could not check the $snapped tab(s), snapshot kept at $snapfile" >&2
        notify "Relaunched Opera; could not verify $snapped tab(s). Snapshot kept."
        return "$brc"
      fi
      # Counts only, never a URL.
      local restored reopened failed
      restored="$(printf %s "$r" | sed -nE 's/.*"restored":([0-9]+).*/\1/p')"
      reopened="$(printf %s "$r" | sed -nE 's/.*"reopened":([0-9]+).*/\1/p')"
      failed="$(printf %s "$r" | sed -nE 's/.*"failed":([0-9]+).*/\1/p')"
      echo "opera-cdp: tabs after relaunch: $restored/$snapped restored by Opera, $reopened reopened, $failed failed" >&2
      log_event "after relaunch: $restored/$snapped restored by Opera, $reopened reopened, $failed failed"
      if [ "''${reopened:-0}" -gt 0 ] || [ "''${failed:-0}" -gt 0 ]; then
        notify "Opera restored $restored of $snapped tabs; reopened $reopened, failed $failed."
      fi
      if [ "''${failed:-1}" = 0 ]; then rm -f "$snapfile"; fi
      return "$brc"
    }

    do_on() {
      if cdp_up; then touch_use; return 0; fi
      # A live lease held by ANOTHER caller means the port was open a moment ago: a failed
      # probe is a busy Opera (the probe times out at 2 s), not a closed port. Relaunching
      # then would kill that caller's CDP targets, so re-probe and fail rather than
      # relaunch (found 2026-12-09: up to 3 overlapping lease cycles at 11:25).
      if [ "$(other_leases)" -gt 0 ]; then
        for _ in $(seq 1 20); do
          sleep 1
          if cdp_up; then touch_use; return 0; fi
        done
        echo "opera-cdp: CDP did not answer for 20 s, but $(other_leases) other lease(s) are live; NOT relaunching under them" >&2
        log_event "refused relaunch: CDP probe failing under $(other_leases) other live lease(s)"
        return 1
      fi
      relaunch cdp || return 1
      if ! wait_for up; then echo "opera-cdp: Opera relaunched, but CDP did not come up on 127.0.0.1:$port" >&2; return 1; fi
      touch_use
      echo "opera-cdp: open on 127.0.0.1:$port" >&2
    }

    do_off() {
      if ! cdp_up; then return 0; fi
      relaunch plain || return 1
      if ! wait_for down; then echo "opera-cdp: Opera relaunched, but the port is still open" >&2; return 1; fi
      echo "opera-cdp: closed" >&2
    }

    cmd="''${1:-status}"
    [ "$#" -gt 0 ] && shift
    case "$cmd" in
      status)
        n="$(live_leases)"
        if cdp_up; then echo "opera-cdp: OPEN on 127.0.0.1:$port ($n lease(s))"; exit 0; fi
        echo "opera-cdp: closed ($n lease(s)); \`opera-cdp exec -- CMD\` opens it for CMD"
        exit 2
        ;;
      on)
        lock || exit 1
        rc=0
        do_on || rc=1
        unlock
        exit "$rc"
        ;;
      off)
        lock || exit 1
        n="$(live_leases)"
        if [ "$n" -gt 0 ] && [ "''${1:-}" != --force ]; then
          unlock
          echo "opera-cdp: $n live lease(s) hold the port open; not closing (--force overrides)" >&2
          exit 1
        fi
        rc=0
        do_off || rc=1
        unlock
        exit "$rc"
        ;;
      exec)
        [ "''${1:-}" = -- ] && shift
        [ "$#" -gt 0 ] || { echo "usage: opera-cdp exec -- CMD [ARGS]" >&2; exit 64; }
        # Take the lease and open the port in ONE critical section: a caller that
        # joins an already-open port only adds its lease, it never relaunches Opera.
        lease="$leases/$$"
        lock || exit 75
        : > "$lease"
        if ! do_on; then rm -f "$lease"; unlock; exit 75; fi
        unlock
        # shellcheck disable=SC2329 # invoked by `trap release EXIT` below
        release() {
          lock || return 0
          rm -f "$lease"
          touch_use
          if [ "$close_on_last" = 1 ] && [ "$(live_leases)" -eq 0 ]; then do_off || true; fi
          unlock
        }
        trap release EXIT
        # The endpoint for the child, so no consumer hard-codes the port.
        export OPERA_CDP_PORT="$port" OPERA_CDP_URL="http://127.0.0.1:$port"
        set +e
        "$@"
        rc=$?
        set -e
        exit "$rc"
        ;;
      apply-prefs)
        # quit -> CMD -> relaunch, all inside the ONE lock, so an `exec` arriving meanwhile
        # waits and then joins the reopened port instead of reopening Opera before CMD
        # (the race that lost two activations on 2026-12-22). CMD is the Preferences merge.
        # Opera closed: CMD runs under the lock and Opera stays closed. Open: it reopens in
        # the mode it was in (CDP or plain), tabs snapshotted and reconciled. Refuses under
        # another caller's live lease (that would kill its CDP targets): exit 75, CMD not run.
        # --closed-only (activation's mode, operator decision 2026-12-22): never restart Opera;
        # if it is running, exit 3 with CMD not run.
        closed_only=0
        if [ "''${1:-}" = --closed-only ]; then closed_only=1; shift; fi
        [ "''${1:-}" = -- ] && shift
        [ "$#" -gt 0 ] || { echo "usage: opera-cdp apply-prefs [--closed-only] -- CMD [ARGS]" >&2; exit 64; }
        lock || exit 75
        rc=0
        if ! running; then
          "$@" || rc=$?
        elif [ "$closed_only" = 1 ]; then
          rc=3
        elif [ "$(live_leases)" -gt 0 ]; then
          echo "opera-cdp: $(live_leases) live lease(s) are using Opera; not restarting it under them. Retry when they end" >&2
          log_event "refused apply-prefs: $(live_leases) live lease(s)"
          rc=75
        else
          between=("$@")
          mode=plain
          if cdp_up; then mode=cdp; fi
          relaunch "$mode" || rc=$?
          between=()
        fi
        unlock
        exit "$rc"
        ;;
      idle-close)
        lock || exit 0
        rc=0
        if cdp_up && [ "$(live_leases)" -eq 0 ]; then
          if [ ! -e "$stamp" ]; then
            touch_use
          else
            unused=$(( $(date +%s) - $(stat -c %Y "$stamp") ))
            idle="$(user_idle_s)"
            if [ "$unused" -ge "$idle_s" ] && [ "''${idle:-0}" -ge "$idle_s" ]; then
              echo "opera-cdp: idle-close (port unused ''${unused}s, user idle ''${idle}s)" >&2
              do_off || rc=1
            fi
          fi
        fi
        unlock
        exit "$rc"
        ;;
      -h | --help | help)
        echo "usage: opera-cdp status | on | off [--force] | exec -- CMD... | apply-prefs [--closed-only] -- CMD... | idle-close" >&2
        ;;
      *)
        echo "usage: opera-cdp status | on | off [--force] | exec -- CMD... | apply-prefs [--closed-only] -- CMD... | idle-close" >&2
        exit 64
        ;;
    esac
  '';
}

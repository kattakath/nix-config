# Runtime health check for every launchd unit this fleet installs.
#
# Covers the gaps that CANNOT be flake checks, because every one is a property of
# the RUNNING machine, not of the evaluated config:
#   (a) declared but not loaded — a plist on disk whose job is absent from its
#       domain — plus a non-zero last exit, which is the exit-78 class
#   (b) loaded but not declared — a plist no current generation ships. THE INVERSE
#       of (a), and it needs its own check: nix-darwin's removal loop is
#       single-transition, so an orphan it misses once is orphaned permanently
#   (c) log growth — rotation IS live, and it is two mechanisms, not one
#       (modules/darwin/logging.nix, 2026-09-22): `system.newsyslog` rename+create
#       for the jobs that re-exec, and an hourly `logrotate --copytruncate` tick
#       for the long-lived KeepAlive ones, which newsyslog BY DESIGN can never
#       reclaim — launchd's fd survives the rename. So a log over the threshold
#       here means a BROKEN rotator (tick out of its domain, unwritable state
#       file, wrong tier), not an absent one
#   (d) a fleet label launchd has DISABLED — it refuses to bootstrap with error
#       119 until `launchctl enable`. ONLY `disabled` is reported: launchd has no
#       operation to DELETE a key (`enable` on an enabled key is a no-op, and the
#       only removal is hand-editing disabled.<uid>.plist), so an `enabled`
#       leftover is untouchable and printing it is noise wearing a remedy
#   (e) fleet-shaped logs in ~/Library/Logs that no installed plist writes (any
#       plist in the scanned dirs, not only fleet ones, claims its own logs)
#   (f) UNBOUNDED power assertions — a `caffeinate` holding one with no release
#       condition at all. Not a launchd unit, and the one section here that is
#       not; it is here because a leaked wake assertion has exactly the shape
#       this doctor exists for (invisible to `nix flake check`, visible only on
#       the running machine) and because this fleet now TAKES such assertions:
#       modules/darwin/github-runner.nix holds one per CI job, since a Mac with
#       `pmset sleep 1` was killing long jobs mid-flight. A fleet that asserts
#       needs somewhere a leak shows up, and the alternative — a second doctor
#       for one grep — is surface for its own sake.
#
# (d) AND (e) SHARE A ROOT, and it is worth naming: this doctor knows what the
# fleet DECLARES AS LAUNCHD UNITS, not everything that lives in the same
# namespace. Unscoped, (d) reported every leftover key as if it were actionable
# and (e) reported macOS's own fsck_hfs.log as fleet litter. Both are now scoped
# to what the check can actually prove — (e) twice over: lowercase-kebab names
# only (Apple and third-party logs are CamelCase, spaced, or snake_case), and
# never a basename that still resolves to a /nix/store command, which is what
# keeps android-emu.log off the list while packages/spotlight-launchers.nix
# still launches it.
# `nix flake check` proves what the config SAYS. Only this proves what launchd DID.
#
# NO NIX-TIME THREADING, deliberately — same contract as claude-otel-doctor.nix.
# The installed plists ARE the declared set: nix-darwin writes /Library/Launch*
# and Home Manager writes ~/Library/LaunchAgents, so reading them back is exactly
# the "declared" side of declared-vs-loaded. Threading a Nix manifest in would
# make the doctor agree with the config by construction, which is the one thing a
# drift check must not do. The ONE build-time input, `heartbeatLabels`, is not the
# declared set: it only names units whose non-zero exit another alarm (a healthchecks.io
# `/fail`) already owns, so the doctor stays silent on that one fault instead of
# alerting twice. Every other section still judges those units.
#
# `--json`: the same findings, machine-readable, one array per section, plus the
# exit code — `{"scope":N,"sections":{"loaded":[…],…},"heartbeatCovered":[…],"units":[…],"rc":N}`
# on stdout, exit code unchanged. `units` is every LOADED fleet unit's raw `runs`,
# `last exit code` and `state` (not findings; fleet-gauges reads it).
# The human report is the default and is not touched: in JSON mode it is still
# produced, line for line, and sent to /dev/null, while each finding ALSO records
# an object through `note`. One code path, two renderings — a separate JSON pass
# would be a second copy of every test, and the two would drift.
#
# READ-ONLY. It prints remedies; it never runs them. Bootstrapping a daemon needs
# root and is the operator's call.
#
# Why (a) exists at all: nix-darwin's launchd activation is diff-gated
# (modules/system/launchd.nix:19), so an unchanged plist means a dead daemon is
# never re-bootstrapped. modules/darwin/launchd-reconcile.nix fixes the recovery;
# this reports it, and stays useful as the check-only twin.
{
  lib,
  writeShellApplication,
  coreutils,
  findutils,
  gnugrep,
  gnused,
  jq,
  # Launchd Label -> healthchecks.io slug of the heartbeat that already watches that
  # unit's exit (see `heartbeat` in the script). Empty = report every non-zero exit,
  # which is what `nix run .#launchd-doctor` does.
  heartbeatLabels ? { },
}:
let
  heartbeatArray = lib.concatStrings (
    lib.mapAttrsToList (
      label: slug: " [${lib.escapeShellArg label}]=${lib.escapeShellArg slug}"
    ) heartbeatLabels
  );
in
writeShellApplication {
  name = "launchd-doctor";
  # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path (audited 2026-11-28).
  inheritPath = false;
  # SC2016: every `$name` inside a single-quoted jq program is jq's variable, not the shell's.
  excludeShellChecks = [ "SC2016" ];
  runtimeInputs = [
    coreutils
    findutils
    gnugrep
    gnused
    jq
  ];
  text = ''
    json=""
    for arg in "$@"; do
      case "$arg" in
        --json) json=1 ;;
        -h | --help)
          echo "usage: launchd-doctor [--json]"
          echo "Report fleet launchd drift both ways: declared-but-not-loaded and loaded-but-undeclared,"
          echo "plus non-zero exits, log growth, disabled fleet labels and log orphans."
          echo "Exit: 0 clean; 1 findings; 2 bad usage."
          exit 0
          ;;
        *)
          echo "usage: launchd-doctor [--json]" >&2
          exit 2
          ;;
      esac
    done

    # Findings per section, each a newline-separated list of compact JSON objects.
    # Recorded in both modes (cheap); only --json prints them.
    declare -A found=(
      [loaded]="" [orphaned]="" [logSize]="" [disabled]="" [strayLogs]="" [powerAssertions]=""
    )
    note() {
      local section=$1
      shift
      found[$section]+="$(jq -nc "$@")"$'\n'
    }
    if [ -n "$json" ]; then
      # Keep stdout for the JSON document; the human report goes nowhere.
      exec 3>&1 1>/dev/null
    fi

    # TEST SEAM, and nothing else sets these: checks.<system>.launchd-doctor points them
    # at a fixture tree and stub launchctl/pmset. Unset = the real machine.
    R=''${LAUNCHD_DOCTOR_ROOT:-}
    LAUNCHCTL=''${LAUNCHD_DOCTOR_LAUNCHCTL:-/bin/launchctl}
    PMSET=''${LAUNCHD_DOCTOR_PMSET:-/usr/bin/pmset}

    # Label -> healthchecks.io slug, baked at build time from fleet.heartbeats'
    # `launchdAgent` (modules/parts/heartbeats.nix, via modules/home/fleet-gauges.nix).
    # A non-zero exit of such a unit is NOT a finding here: its run pings `/fail`, so the
    # heartbeat already alerts on exactly that, and reporting it too alerted twice on one
    # fault. Only the exit is ceded: not-loaded, orphaned, disabled and log size stay
    # findings, because a weekly heartbeat takes up to a week (+ grace) to notice those.
    declare -A heartbeat=(${heartbeatArray})
    covered=""
    units=""

    rc=0
    uid=$(id -u)
    # Size at which an unrotated agent log is worth reporting (KiB).
    warn_kb=''${LAUNCHD_DOCTOR_WARN_KB:-5120}

    # Only units THIS fleet installs. Everything else on the box (Apple, Google,
    # Microsoft, Wireshark) is out of scope and must not be reported as drift.
    ours='^(org\.nixos|org\.nix-community\.home|com\.kattakath)\.'
    # ...except the units the NIX INSTALLER places and no generation ever declares.
    # org.nixos.darwin-store unlocks and mounts the encrypted /nix volume at boot
    # (installer-written since ADR-018; .claude/rules/launchd-naming.md, Known
    # upstream exceptions). It shares the org.nixos prefix, so without this the
    # orphan check below reports it and prints `rm` as the remedy — following that
    # leaves the next boot without /nix. Measured 2026-11-27, right after the reboot.
    installer_owned='^org\.nixos\.darwin-store$'

    plists=()
    for d in "$HOME/Library/LaunchAgents" "$R/Library/LaunchAgents" "$R/Library/LaunchDaemons"; do
      [ -d "$d" ] || continue
      while IFS= read -r p; do
        base=$(basename "$p" .plist)
        echo "$base" | grep -Eq "$installer_owned" && continue
        if echo "$base" | grep -Eq "$ours"; then plists+=("$p"); fi
      done < <(find "$d" -maxdepth 1 -name '*.plist' | sort)
    done

    domain_of() {
      case "$1" in
        "$R"/Library/LaunchDaemons/*) echo "system" ;;
        *) echo "gui/$uid" ;;
      esac
    }

    # NOTE: /usr/bin/stat, not stat. `coreutils` is in runtimeInputs and its GNU
    # stat shadows Apple's on PATH — GNU wants -c%s and dies on -f%z. Same reason
    # /usr/bin/plutil and /bin/launchctl are absolute here.
    logs_of() {
      /usr/bin/plutil -extract StandardOutPath raw -o - "$1" 2>/dev/null || true
      /usr/bin/plutil -extract StandardErrorPath raw -o - "$1" 2>/dev/null || true
    }

    # What the CURRENT generations ship. Hoisted above (a) because (a)'s remedy
    # depends on it: telling the operator to bootstrap a plist that no generation
    # declares would RESURRECT a retired agent.
    gen_declared=$(
      {
        ls "$HOME/.local/state/home-manager/gcroots/current-home/LaunchAgents" 2>/dev/null
        ls "$R/run/current-system/user/Library/LaunchAgents" 2>/dev/null
        ls "$R/run/current-system/Library/LaunchDaemons" 2>/dev/null
      } | sort -u
    )

    echo "=== launchd doctor ==="
    echo "scope: ''${#plists[@]} unit(s) installed by this fleet"
    echo

    # ---- (a) declared vs loaded, and non-zero exits --------------------------
    echo "--- loaded ---"
    for p in "''${plists[@]}"; do
      label=$(basename "$p" .plist)
      target="$(domain_of "$p")/$label"
      if ! out=$("$LAUNCHCTL" print "$target" 2>/dev/null); then
        echo "  NOT LOADED  $label"
        note loaded --arg label "$label" --arg plist "$p" --arg domain "$(domain_of "$p")" \
          --argjson declared "$(echo "$gen_declared" | grep -qxF "$(basename "$p")" && echo true || echo false)" \
          '{kind: "not-loaded", label: $label, plist: $plist, domain: $domain, declaredByGeneration: $declared}'
        echo "              plist is on disk but the job is absent from $(domain_of "$p")."
        if echo "$gen_declared" | grep -qxF "$(basename "$p")"; then
          echo "              remedy: sudo launchctl bootstrap $(domain_of "$p") $p"
        else
          # Do NOT offer bootstrap here: no generation declares this unit, so
          # starting it would resurrect something deliberately retired.
          echo "              and NO generation declares it — see 'orphaned plists' below."
        fi
        rc=1
        continue
      fi
      # The exit-code half is what catches the exit-78 class: loaded, present in
      # the domain, and failing every single spawn.
      code=$(echo "$out" | grep -m1 'last exit code' | sed 's/.*= *//' || true)
      runs=$(echo "$out" | grep -m1 -E '^[[:blank:]]runs = ' | sed 's/.*= *//' || true)
      state=$(echo "$out" | grep -m1 -E '^[[:blank:]]state = ' | sed 's/.*= *//' || true)
      # Every LOADED unit, finding or not: fleet-gauges turns runs into a restart counter,
      # so a crash loop reads as a rising number even while each exit looks routine.
      units+="$(jq -nc --arg label "$label" --arg runs "$runs" --arg code "$code" --arg state "$state" \
        '{label: $label, runs: $runs, lastExit: $code, state: $state}')"$'\n'
      case "$code" in
        ""|0|"(never exited)") ;;
        *)
          # The agenix boot race, left unfixed ON PURPOSE (.claude/rules/launchd-naming.md
          # § A CRASH is retried): a runner daemon that started before /run/agenix held
          # its key exits 1 once, KeepAlive restarts it, and it ends up RUNNING with
          # runs = 2. Only that exact shape is expected; exit 78, runs = 1, or a runner
          # that is not running stay findings.
          case "$label" in
            org.nixos.github-runner-macos-*)
              if [ "$code" = 1 ] && [ "$runs" = 2 ] && [ "$state" = running ]; then
                echo "  ok         $label  (exit 1, runs 2, running: the expected agenix boot race)"
                continue
              fi
              ;;
          esac
          if [ -n "''${heartbeat[$label]:-}" ]; then
            echo "  ok         $label  (exit $code: heartbeat ''${heartbeat[$label]} alerts on it)"
            covered+="$(jq -nc --arg label "$label" --arg code "$code" --arg slug "''${heartbeat[$label]}" \
              '{label: $label, lastExitCode: $code, heartbeat: $slug}')"$'\n'
            continue
          fi
          echo "  EXIT $code     $label"
          note loaded --arg label "$label" --arg code "$code" --arg runs "$runs" --arg state "$state" \
            '{kind: "nonzero-exit", label: $label, lastExitCode: $code, runs: $runs, state: $state}'
          rc=1
          ;;
      esac
    done
    echo

    # ---- (b) installed, but in NO current generation --------------------------
    # The INVERSE of (a), and it needs its own check: (a) asks "is what we declare
    # actually loaded", this asks "is what is loaded still declared".
    #
    # Found the hard way on 2026-09-22. nix-darwin removes a retired user agent by
    # scanning /run/current-system/user/Library/LaunchAgents and deleting whatever
    # the NEW generation lacks (modules/system/launchd.nix:150-161). That is a
    # SINGLE-TRANSITION mechanism: it only ever sees the one generation boundary
    # where the agent disappeared. Miss that boundary and the plist is orphaned
    # permanently — the loop can never see it again, because the directory it
    # scans no longer lists it either. org.nixos.open-docker survived exactly that
    # way, kept running `open -a Docker` against an app deleted six days earlier,
    # and was caught only incidentally by its non-zero exit in (a). An orphan that
    # exits 0 would have been invisible.
    echo "--- orphaned plists (installed, in no current generation) ---"
    if [ -z "$gen_declared" ]; then
      echo "  SKIPPED — found no generation manifest to compare against."
      note orphaned '{kind: "skipped", reason: "no generation manifest to compare against"}'
    else
      for p in "''${plists[@]}"; do
        base=$(basename "$p")
        if ! echo "$gen_declared" | grep -qxF "$base"; then
          echo "  ORPHANED  ''${base%.plist}"
          note orphaned --arg label "''${base%.plist}" --arg plist "$p" --arg domain "$(domain_of "$p")" \
            '{kind: "orphaned", label: $label, plist: $plist, domain: $domain}'
          echo "            installed at $p, but no current generation declares it."
          echo "            remedy: launchctl bootout $(domain_of "$p")/''${base%.plist} ; rm $p"
          rc=1
        fi
      done
    fi
    echo

    # ---- (c) log growth ------------------------------------------------------
    echo "--- log size (warn at ''${warn_kb} KiB) ---"
    declare -a seen=()
    for p in "''${plists[@]}"; do
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        # Dedupe on PATH, not per unit: media-queue and media-queue-power declare
        # the same file, and most units declare it twice (stdout AND stderr).
        for s in "''${seen[@]:-}"; do [ "$s" = "$f" ] && continue 2; done
        seen+=("$f")
        [ -f "$f" ] || continue
        kb=$(( $(/usr/bin/stat -f%z "$f") / 1024 ))
        if [ "$kb" -ge "$warn_kb" ]; then
          echo "  $(printf '%8d' "$kb") KiB  $f"
          note logSize --arg path "$f" --argjson kib "$kb" --argjson warn "$warn_kb" \
            '{kind: "log-over-threshold", path: $path, kib: $kib, warnKib: $warn}'
          rc=1
        fi
      done < <(logs_of "$p")
    done
    echo "  (unlisted = under threshold)"
    echo

    # ---- (d) fleet labels launchd has DISABLED -------------------------------
    # A leftover key reading `enabled` is NOT reported: there is nothing to run.
    # Reporting it also drifted with every unrelated change (9, then 10, then 11
    # depending on which plists existed that hour), which is how a section ends
    # up costing attention without ever being actionable.
    echo "--- launchd disabled-DB (fleet labels reading 'disabled') ---"
    for dom in "gui/$uid" system; do
      while IFS= read -r label; do
        echo "  $dom  $label"
        note disabled --arg domain "$dom" --arg label "$label" '{kind: "disabled", domain: $domain, label: $label}'
        echo "      remedy: /bin/launchctl enable $dom/$label"
        rc=1
      done < <("$LAUNCHCTL" print-disabled "$dom" 2>/dev/null |
        grep '=> disabled' | grep -oE '"[^"]+"' | tr -d '"' | grep -E "$ours")
    done
    echo "  (silent = no fleet label is disabled; a disabled one fails"
    echo "   bootstrap with error 119 until enabled)"
    echo

    # ---- (e) fleet-shaped logs no installed unit writes ----------------------
    echo "--- ~/Library/Logs: fleet-shaped, written by no installed unit ---"
    # A log is CLAIMED by any plist in the scanned dirs, fleet-labelled or not: a
    # hand-placed non-fleet agent whose StandardOutPath/StandardErrorPath is a
    # kebab-case ~/Library/Logs file is that agent's live log, not fleet litter.
    # (a)-(d) stay fleet-only; only this ownership lookup widens. No label is
    # printed for a non-fleet plist — the log is simply skipped.
    declare -a declared=()
    for d in "$HOME/Library/LaunchAgents" "$R/Library/LaunchAgents" "$R/Library/LaunchDaemons"; do
      [ -d "$d" ] || continue
      while IFS= read -r p; do
        while IFS= read -r f; do [ -n "$f" ] && declared+=("$f"); done < <(logs_of "$p")
      done < <(find "$d" -maxdepth 1 -name '*.plist')
    done
    while IFS= read -r f; do
      for d in "''${declared[@]:-}"; do [ "$d" = "$f" ] && continue 2; done
      # A live fleet CLI with no launchd unit of its own still writes here.
      # Looking the basename up in the profile bin dirs is the RUNTIME way to
      # see that, and keeps the no-nix-time-threading contract in the header.
      #
      # NOT `command -v`: writeShellApplication pins PATH to runtimeInputs, so
      # the operator's own profile is invisible from inside this script. Measured
      # — android-emu lives at /etc/profiles/per-user/<user>/bin and `command -v`
      # found nothing, which is the false positive this whole section is about.
      base=$(basename "$f" .log)
      owned=""
      for b in "/etc/profiles/per-user/$(/usr/bin/id -un)/bin" \
               "$HOME/.nix-profile/bin" /run/current-system/sw/bin; do
        [ -e "$b/$base" ] && owned=1 && break
      done
      [ -n "$owned" ] && continue
      kb=$(( $(/usr/bin/stat -f%z "$f") / 1024 ))
      echo "  $(printf '%8d' "$kb") KiB  $f"
      note strayLogs --arg path "$f" --argjson kib "$kb" '{kind: "candidate", path: $path, kib: $kib}'
    done < <(find "$HOME/Library/Logs" -maxdepth 1 -name '*.log' |
      grep -E '/[a-z0-9]+(-[a-z0-9]+)*\.log$' | sort)
    echo "  a candidate, NOT a verdict: this compares against installed launchd"
    echo "  units only. Confirm the owning feature is gone before removing."
    echo

    # ---- (f) unbounded power assertions --------------------------------------
    # EVERY caffeinate assertion is NAMED identically ("caffeinate command-line
    # tool"), so the name tells you nothing about who holds it or whether it ever
    # ends. The `Details:` line does, and it is the whole classifier — measured
    # 2026-10-02, one line per invocation shape:
    #
    #   caffeinate -i              -> "asserting forever"                  LEAK
    #   caffeinate -i -t 300       -> "asserting for 300 secs"             bounded
    #   caffeinate -i -w <pid>     -> "asserting on behalf of Process ID …" bounded
    #   caffeinate -i <utility>    -> "asserting on behalf of '<util>' …"   bounded
    #
    # Only the first has no release condition: nothing to exit, no timer, no
    # watched pid. On a host with `pmset sleep 1` that is a Mac that never sleeps
    # again until someone notices, which is the failure this reports.
    #
    # The fleet's own CI assertion is the `-w` row and is deliberately NOT
    # flagged. Reporting bounded holders would make this section fire during
    # every CI job — a check that cries wolf on correct behaviour gets ignored,
    # and then so does the row that matters.
    echo "--- unbounded power assertions (caffeinate with no release condition) ---"
    while IFS= read -r line; do
      echo "  UNBOUNDED  $line"
      note powerAssertions --arg line "$line" '{kind: "unbounded", assertion: $line}'
      echo "             a caffeinate holding a wake assertion with no utility,"
      echo "             no -t timeout and no -w pid: it ends only when killed."
      echo "             remedy: kill that pid, then give the caller a -w/-t/utility."
      rc=1
    done < <("$PMSET" -g assertions |
      grep -B3 'asserting forever' |
      grep -oE 'pid [0-9]+\(caffeinate\): .*' || true)
    echo "  (silent = every caffeinate assertion is bound to a process or a timer)"
    echo

    if [ -n "$json" ]; then
      for k in "''${!found[@]}"; do
        printf '%s' "''${found[$k]}" | jq -sc --arg k "$k" '{($k): .}'
      done | jq -s --argjson rc "$rc" --argjson scope "''${#plists[@]}" \
        --argjson covered "$(printf '%s' "$covered" | jq -sc .)" \
        --argjson units "$(printf '%s' "$units" | jq -sc .)" \
        '{scope: $scope, sections: add, heartbeatCovered: $covered, units: $units, rc: $rc}' >&3
      exit "$rc"
    fi

    if [ "$rc" -ne 0 ]; then
      echo "launchd-doctor: findings above"
    else
      echo "launchd-doctor: clean"
    fi
    exit "$rc"
  '';
}

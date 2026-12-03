# `terranix-drift` — the daily drift check over every terranix stack (ADR-012 § 5 step 1).
#
# It runs each stack's `*-plan` wrapper with `-detailed-exitcode -lock=false` and classes
# the exit: 0 clean, 2 drift, anything else error. An auth failure is an ERROR, never
# drift and never clean; a lapsed Google login is labelled `reauth` (same severity) and
# the run ends with the re-login command. It prints one line per stack (counts only), keeps each plan's
# full output 0600 under its own state dir, and writes `summary.json` there. The hourly
# fleet-gauges push reads that file and sends it to Grafana (packages/fleet-gauges.py).
#
# THE STACK LIST IS DERIVED, not typed: modules/parts/terranix.nix passes every flake
# package named `*-plan`, so a new stack's plan app is covered without an edit here. Its
# Keychain credential comes from that wrapper's `passthru.terranixDriftEnv`, and each plan
# is handed ONLY its own. They were merged into one environment until 2026-11-15, where
# two stacks naming the same variable collided and the last name won: cf-mcp-portals ran
# with the cf-zones token and failed every day with 403 "Authentication error". A plan with
# no entry still runs. Its unset-token guard then exits 1, which is class `error`, so the
# run pings /fail. An uncovered credential is loud, never silently clean.
#
# ALERTING is the heartbeat `nix-config-terranix-drift` (modules/parts/heartbeats.nix),
# through runitor: success when every stack is clean, /fail otherwise. A run that never
# happens alerts on its own (the monitor's grace).
#
# IT PLANS PUBLISHED main, NOT THE ACTIVATED GENERATION. Each run pins `mainRef` to one
# rev, builds every `*-plan` wrapper from that rev, and records the rev in summary.json.
# The baked-in wrappers lagged every infra commit until the next `activate`, so the live
# (new) config read as drift BACKWARDS (2026-11-09: grafana "~2" was
# `timeSeriesList -> promQL`, the old render). A wrapper that cannot be fetched or built
# is class `error`, never a fallback to the baked-in one: that fallback IS the stale
# render. The stack list and Keychain credentials still come from this generation; a stack
# main added or removed since shows up as `error` until the next `activate`.
#
# upstream-first: plan exit codes are tofu's own `-detailed-exitcode`. The pinger is
# runitor, the healthchecks.io-recommended runner raspberry's service-heartbeat already uses.
# No community tool owns "plan N encrypted-state stacks from a laptop on a timer"
# (searched nixpkgs: terraform drift, driftctl, tfdrift). driftctl is in maintenance mode
# (last release v0.40.0, 2023-12) and still rejected: it has no Cloudflare, Grafana or
# healthchecks provider, and cannot read OpenTofu-encrypted state.
# The CI shapes (Atlantis drift, Spacelift) would need the state passphrase in CI,
# which ADR-012 § 6 rejects.
{
  lib,
  writeShellApplication,
  coreutils,
  gnugrep,
  jq,
  runitor,
  # name -> the `*-plan` wrapper derivation (modules/parts/terranix.nix).
  plans,
  # Published main as a flake ref (modules/parts/terranix.nix builds it from
  # config.fleet). git+https, not `github:`: a plain git fetch is not counted against the
  # GitHub API's 60/h unauthenticated limit, which a shared VPN exit IP can exhaust.
  mainRef,
  # The system whose `packages.<system>.<stack>-plan` to build from it.
  system,
  # The two GCP ADC `export`s, scoped exactly as the devShell scopes them
  # (modules/_lib/gcloud-scope.nix, handed in by modules/parts/terranix.nix).
  gcloudScope,
  # The Home Manager profile whose `bin/secret` to call. null = `secret` from PATH, the
  # interactive `nix run .#terranix-drift` case.
  homeProfileDir ? null,
  # The heartbeat it pings (modules/parts/heartbeats.nix), ONE spelling. Named here, in
  # quotes, so checks.<system>.heartbeat-workflow-parity's agentPingers leg sees it.
  slug ? "nix-config-terranix-drift",
  # The Keychain item NAME runitor reads PING_KEY from (modules/_lib/keychain-items.nix).
  pingKeyItem,
  # Its state dir under $XDG_STATE_HOME (modules/_lib/terranix-stacks.nix); fleet-gauges
  # reads summary.json from the same name.
  stateDirName,
}:
let
  # Every plan must STATE its credential, even as `{ }` (ADR-012 coverage): a new stack
  # whose wrapper forgets fails here at eval, not as a daily /fail nobody can explain.
  uncovered = lib.attrNames (lib.filterAttrs (_: p: !(p ? terranixDriftEnv)) plans);
  names =
    assert lib.assertMsg (uncovered == [ ])
      "terranix-drift: set passthru.terranixDriftEnv (Keychain item NAMES, or { }) on: ${toString uncovered}";
    lib.attrNames plans;
  # One `case` arm per stack: the `VAR=item` words `secret exec` takes, item NAMES only.
  # Per stack on purpose — see the header for the collision a merged set caused.
  credArms = lib.concatMapStrings (
    n:
    let
      words = lib.mapAttrsToList (k: v: lib.escapeShellArg "${k}=${v}") (
        plans.${n}.terranixDriftEnv or { }
      );
    in
    "${lib.removeSuffix "-plan" n}) creds=(${lib.concatStringsSep " " words}) ;;\n"
  ) names;
  secretBin = if homeProfileDir == null then "secret" else "${homeProfileDir}/bin/secret";
  stackLines = lib.concatMapStrings (
    n: "${lib.removeSuffix "-plan" n} ${n} ${plans.${n}.meta.mainProgram or n}\n"
  ) names;
  # nix-darwin's system Nix (`nix.package`, the daemon's own version): launchd's
  # PATH has no `nix`. It was Determinate's default-profile binary until ADR-018.
  nixBin = "/run/current-system/sw/bin/nix";

  run = writeShellApplication {
    name = "terranix-drift-run";
    runtimeInputs = [
      coreutils
      gnugrep
      jq
    ];
    text = ''
      # One fixed working directory. Each wrapper then cd's into its own pinned state
      # dir, so tofu never runs in a stray CWD (state was lost twice that way).
      dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stateDirName}"
      mkdir -p "$dir"
      chmod 700 "$dir"
      cd "$dir"
      umask 077
      export TF_INPUT=0 TF_IN_AUTOMATION=1

      started=$(date +%s)
      results="[]"
      worst=0
      reauth=0
      # Pin main ONCE, so every stack is planned against the same rev.
      rev=$(${nixBin} flake metadata --json --refresh ${lib.escapeShellArg mainRef} 2>"$dir/main-ref.log" | jq -er .locked.rev) || rev=""
      if [ -n "$rev" ]; then
        echo "terranix-drift: planning origin/main @ ''${rev:0:12}"
      else
        echo "terranix-drift: could not resolve main (see $dir/main-ref.log); every stack is an error"
      fi
      while read -r stack attr bin; do
        [ -n "$stack" ] || continue
        log="$dir/$stack.log"
        plan=""
        if [ -n "$rev" ]; then
          out=$(${nixBin} build --no-link --print-out-paths \
            "${mainRef}&rev=$rev#packages.${system}.$attr" 2>"$log") && plan="$out/bin/$bin"
        fi
        # This stack's own credentials, and nothing another stack named.
        creds=()
        case "$stack" in
        ${credArms}        esac
        runner=("$plan")
        if [ "''${#creds[@]}" -gt 0 ]; then
          runner=(${secretBin} exec "''${creds[@]}" -- "$plan")
        fi
        if [ -z "$plan" ]; then
          echo "terranix-drift: not planned: main unresolved or $attr failed to build at main" >> "$log"
          rc=127
        elif "''${runner[@]}" -detailed-exitcode -lock=false -input=false -no-color > "$log" 2>&1; then
          rc=0
        else
          rc=$?
        fi
        case "$rc" in
          0) status=clean; code=0 ;;
          2) status=drift; code=1 ;;
          *) status=error; code=2 ;;
        esac
        # A lapsed Google login (Workspace session control's periodic reauth) fails every
        # GCS-backed stack the same way. Name it, so the alert reads as "log in again"
        # rather than as five broken stacks. Same severity (code 2): it still pings /fail.
        if [ "$status" = error ] && grep -qE 'invalid_rapt|reauth related error|Reauthentication failed' "$log"; then
          status=reauth
          reauth=1
        fi
        [ "$code" -gt "$worst" ] && worst=$code
        # "Plan: 1 to add, 0 to change, 0 to destroy." — counts only, never the diff.
        counts=$(grep -Eo 'Plan: [0-9]+ to add, [0-9]+ to change, [0-9]+ to destroy' "$log" | tail -1 | grep -Eo '[0-9]+' | tr '\n' ' ' || true)
        read -r add change destroy <<< "''${counts:-0 0 0}"
        if [ "$status" = reauth ]; then
          echo "$stack: reauth (Google login expired)"
        elif [ "$status" = error ]; then
          echo "$stack: error (exit $rc; see $log)"
        else
          echo "$stack: $status (add $add, change $change, destroy $destroy)"
        fi
        results=$(jq -c --arg s "$stack" --arg st "$status" --argjson c "$code" --argjson rc "$rc" \
          --argjson a "$add" --argjson ch "$change" --argjson d "$destroy" \
          '. + [{stack: $s, status: $st, code: $c, exit: $rc, add: $a, change: $ch, destroy: $d}]' <<< "$results")
      done <<'STACKS'
      ${stackLines}STACKS

      jq -n --argjson t "$started" --argjson f "$(date +%s)" --argjson r "$results" --arg rev "$rev" \
        '{started: $t, finished: $f, rev: $rev, stacks: $r}' > summary.json.tmp
      mv summary.json.tmp summary.json
      echo "terranix-drift: $(jq '[.stacks[] | select(.code == 0)] | length' summary.json)/$(jq '.stacks | length' summary.json) clean"
      if [ "$reauth" = 1 ]; then
        echo "ACTION: the Google login expired. Run: CLOUDSDK_CONFIG=~''${CLOUDSDK_CONFIG#"$HOME"} gcloud auth application-default login"
      fi
      # Non-zero for any drift or error: runitor turns it into /fail.
      exit "$worst"
    '';
  };
in
writeShellApplication {
  name = "terranix-drift";
  runtimeInputs = [ runitor ];
  text = ''
    # GCP ADC, scoped exactly as the devShell scopes it (modules/_lib/gcloud-scope.nix).
    # launchd sets neither variable, and every GCS-backed stack's `tofu init` reads ADC,
    # so without these a plan would act as whoever last ran the global gcloud login.
    ${gcloudScope}

    # --no-ping: plan and summarise, ping nothing (a manual look).
    if [ "''${1:-}" = "--no-ping" ]; then
      exec ${lib.getExe run}
    fi
    # Values arrive only through `secret exec`'s environment, never argv. runitor reads
    # PING_KEY itself and sends the run's output (counts only) as the ping body. The
    # stacks' own credentials are fetched per plan, inside the run.
    exec ${secretBin} exec PING_KEY=${pingKeyItem} -- \
      runitor -slug ${lib.escapeShellArg slug} -on-nonzero-exit fail -- ${lib.getExe run}
  '';
}

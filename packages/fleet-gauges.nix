# `fleet-gauges` — hourly fleet-health gauges (credential expiry, open security alerts,
# workflow health, unarmed pull requests, healthchecks.io status, launchd-doctor, Time
# Machine, the terranix drift summary, the doctors' finding counts, the egress proxies' end-to-end probes, the wg-egress launcher status and lease slots, agenix's generation link, the unpushed-work RPO counts) pushed to Grafana Cloud as OTLP JSON. ADR-011 step 7. The family list is
# fleet-gauges.py's docstring.
#
# The shape copies agentic-jobseek's scripts/evidence-metrics.py: a deterministic script,
# best-effort per source, credentials only from the environment. The wrapper builds that
# environment with `secret exec`, so no value reaches argv, the store or a log.
#
# no community tool owns this (searched: nixpkgs for "credential expiry exporter",
# "github security alerts exporter", "time machine exporter"): the nearest, a
# Prometheus exporter per vendor, would be three daemons for three hourly API calls.
{
  lib,
  writers,
  writeShellApplication,
  gnugrep,
  curl,
  # The Home Manager profile whose `bin/secret` to call. null = `secret` from PATH (the
  # `nix run .#fleet-gauges` case), as in packages/terranix-drift.nix.
  homeProfileDir ? null,
  # Keychain item NAMES (modules/_lib/keychain-items.nix), handed in by the calling module.
  items,
  cloudflareItems ? [ ],
  # What to probe, from the calling module; empty = probe none (the generic package
  # carries no owner or region of its own).
  githubOrgs ? [ ],
  githubUsers ? [ ],
  gcomRegions ? [ ],
  # owner/repo whose installer-latest SD image age is reported; null = not probed.
  sdReleaseRepo ? null,
  # The launchd-doctor package to run with --json; null = not probed (the flake-check build).
  launchdDoctor ? null,
  # The unpushed-report package (the RPO gauges); null = not probed (the flake-check build).
  unpushedReport ? null,
  # terranix-drift's state dir name (modules/_lib/terranix-stacks.nix), where summary.json is.
  driftStateDirName,
  # The doctors' state dir name (same file), where each doctor's `latest` run is.
  doctorStateDirName,
  # The Claude state archive's state dir name (same file), where its status.json is; null =
  # the archive is not enabled on this host, so it is not read (the flake-check build).
  claudeArchiveStateDirName ? null,
  # The weekly Drive audit's state dir name (same file), where its counts-only summary.json
  # is; null = the audit is not enabled on this host (the flake-check build).
  driveOrganizeStateDirName ? null,
  # The red-PR watcher's state dir name (modules/_lib/pr-fix-watch.nix), where its counts-only
  # summary.json is; null = the watcher is not enabled on this host.
  prFixWatchStateDirName ? null,
  # The Grafana stack URL (config.fleet); null = public dashboards are not probed.
  grafanaUrl ? null,
  # Egress probes: wireproxy instance name -> { mode; config = a hand-placed conf PATH
  # (the listener is read from it at run time) } for a legacy agent, or { mode; url } for
  # a wg-egress consumer (the URL comes from the roster), and mail-cloak's own config
  # path. Empty / null = not probed (the flake-check build).
  egressWireproxy ? { },
  # services.torrent.server's loopback health URLs, service -> URL; empty = not probed.
  torrentStack ? { },
  mailCloakConfig ? null,
  # The SOCKS port mail-cloak's probe uses when its config sets none: the wg-egress `mail`
  # consumer's listener port, from the calling module (one source); null = none.
  mailCloakDefaultPort ? null,
  # wg-egress consumer name -> mode, whose launcher status files are read; empty = none.
  wgEgressConsumers ? { },
  # wg-lease's slot count (the roster's S_od); null = the lease gauges are not probed.
  wgLeaseSlots ? null,
  # agenix's generation link (age.secretsDir); null = agenix health is not probed.
  agenixSecretsDir ? null,
  # The brew executable and the declared names, kind -> list (homebrew.prefix and
  # homebrew.brews / homebrew.casks of the darwin config); null = not probed.
  brewBin ? null,
  brewDeclared ? null,
  # The mas executable (nix-darwin programs.mas), for the MAS half of brew_outdated; null =
  # MAS not probed. `brew bundle check` is never the MAS instrument (it over-reports).
  masBin ? null,
  # The activate package, run as `activate --json` (the FD-F unactivated check); null = not
  # probed (the flake-check build).
  activate ? null,
  # The macos-drift package, run with --json (fleet-doctor E23/E24's no-privilege checks);
  # null = not probed (the flake-check build).
  macosDrift ? null,
  # The torrent-stack-check package (fleet-doctor E15), run with --json; null = not probed.
  torrentStackCheck ? null,
}:
let
  script = writers.writePython3Bin "fleet-gauges-run" {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./fleet-gauges.py);
  cfEnv = builtins.concatStringsSep " " (
    builtins.genList (i: "CF_TOKEN_${toString i}=${builtins.elemAt cloudflareItems i}") (
      builtins.length cloudflareItems
    )
  );
  # One fine-grained PAT per GitHub owner (one covers exactly one owner), same index
  # pairing as CF_TOKEN_<n>. No owner = no GH_TOKEN_<n> (the flake-check build).
  ghOwners = githubOrgs ++ githubUsers;
  ghItems = map items.githubPat ghOwners;
  ghEnv = builtins.concatStringsSep " " (
    builtins.genList (i: "GH_TOKEN_${toString i}=${builtins.elemAt ghItems i}") (
      builtins.length ghItems
    )
  );
  secretBin = if homeProfileDir == null then "secret" else "${homeProfileDir}/bin/secret";
  words = builtins.concatStringsSep " ";
  optEnv = name: v: if v == null then "" else "export ${name}=${v}";
  exposureItem = items.grafana.exposureReaderToken;
  expiryItem = items.grafana.exposureReaderExpiry;
  # `secret exec` aborts the WHOLE run on a missing item, and both items exist only after
  # the out-of-band mint. So each is requested only once the index lists it; until then
  # the script reports the gap as a grafana-exposure error. Read the index once.
  # Not `grep -q`: it can exit before the listing ends, and pipefail would read the
  # SIGPIPE as "not listed".
  exposure = lib.optionalString (grafanaUrl != null) ''
    export GRAFANA_URL=${grafanaUrl} GRAFANA_EXPOSURE_ITEM=${exposureItem}
    listed=$(${secretBin} ls)
    for pair in GRAFANA_EXPOSURE_TOKEN=${exposureItem} GRAFANA_EXPOSURE_EXPIRY=${expiryItem}; do
      if printf '%s\n' "$listed" | grep -xF "''${pair#*=}" >/dev/null; then
        exposure_env+=("$pair")
      fi
    done
  '';
in
writeShellApplication {
  name = "fleet-gauges";
  runtimeInputs = [ gnugrep ];
  text = ''
    export CF_TOKEN_NAMES="${words cloudflareItems}"
    export GH_TOKEN_OWNERS="${words ghOwners}" GH_TOKEN_NAMES="${words ghItems}"
    export GH_ORGS="${words githubOrgs}" GH_USERS="${words githubUsers}" GCOM_REGIONS="${words gcomRegions}"
    ${optEnv "SD_RELEASE_REPO" sdReleaseRepo}
    ${optEnv "LAUNCHD_DOCTOR" (
      if launchdDoctor == null then null else "${launchdDoctor}/bin/launchd-doctor"
    )}
    ${optEnv "UNPUSHED_REPORT" (if unpushedReport == null then null else lib.getExe unpushedReport)}
    # The daily drift check's summary: packages/terranix-drift.nix writes it into its
    # fixed working dir, whose name both packages are handed. Exported so the script does not guess.
    export TERRANIX_DRIFT_SUMMARY="''${XDG_STATE_HOME:-$HOME/.local/state}/${driftStateDirName}/summary.json"
    # The doctors' published runs; an operator-set DOCTOR_REPORT_DIR wins, as it does in doctor-report.
    export DOCTOR_REPORT_DIR="''${DOCTOR_REPORT_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/${doctorStateDirName}}"
    ${lib.optionalString (claudeArchiveStateDirName != null) ''
      export CLAUDE_ARCHIVE_STATUS="''${XDG_STATE_HOME:-$HOME/.local/state}/${claudeArchiveStateDirName}/status.json"
    ''}
    ${lib.optionalString (driveOrganizeStateDirName != null) ''
      export DRIVE_ORGANIZE_SUMMARY="''${XDG_STATE_HOME:-$HOME/.local/state}/${driveOrganizeStateDirName}/summary.json"
    ''}
    ${lib.optionalString (prFixWatchStateDirName != null) ''
      export PR_FIX_WATCH_SUMMARY="''${XDG_STATE_HOME:-$HOME/.local/state}/${prFixWatchStateDirName}/summary.json"
    ''}
    export CURL=${curl}/bin/curl
    export EGRESS_WIREPROXY=${lib.escapeShellArg (builtins.toJSON egressWireproxy)}
    export TORRENT_STACK=${lib.escapeShellArg (builtins.toJSON torrentStack)}
    export WG_EGRESS=${lib.escapeShellArg (builtins.toJSON wgEgressConsumers)}
    ${optEnv "WG_LEASE_SLOTS" (if wgLeaseSlots == null then null else toString wgLeaseSlots)}
    ${optEnv "AGENIX_SECRETS_DIR" (
      if agenixSecretsDir == null then null else lib.escapeShellArg agenixSecretsDir
    )}
    ${optEnv "EGRESS_MAIL_CLOAK_CONFIG" (
      if mailCloakConfig == null then null else lib.escapeShellArg mailCloakConfig
    )}
    ${optEnv "EGRESS_MAIL_CLOAK_DEFAULT_PORT" (
      if mailCloakDefaultPort == null then null else toString mailCloakDefaultPort
    )}
    ${optEnv "BREW" (if brewBin == null then null else lib.escapeShellArg brewBin)}
    ${optEnv "BREW_DECLARED" (
      if brewDeclared == null then null else lib.escapeShellArg (builtins.toJSON brewDeclared)
    )}
    ${optEnv "MAS" (if masBin == null then null else lib.escapeShellArg masBin)}
    ${optEnv "ACTIVATE" (if activate == null then null else lib.getExe activate)}
    ${optEnv "MACOS_DRIFT" (if macosDrift == null then null else lib.getExe macosDrift)}
    ${optEnv "TORRENT_STACK_CHECK" (
      if torrentStackCheck == null then null else lib.getExe torrentStackCheck
    )}
    exposure_env=()
    ${exposure}
    # shellcheck disable=SC2086 # cfEnv and ghEnv are fixed lists of ENV=item words
    exec ${secretBin} exec \
      GRAFANA_OTLP_ENDPOINT=${items.grafana.otlp.endpoint} \
      GRAFANA_OTLP_INSTANCE=${items.grafana.otlp.instance} \
      GRAFANA_OTLP_TOKEN=${items.grafana.otlp.token} \
      GCOM_TOKEN=${items.grafana.cloudToken} \
      HC_API_KEY=${items.healthchecksApi} \
      ${cfEnv} \
      ${ghEnv} \
      "''${exposure_env[@]}" \
      -- ${script}/bin/fleet-gauges-run
  '';
}

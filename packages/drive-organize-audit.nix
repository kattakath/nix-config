# `drive-organize-audit` — a weekly, REPORT-ONLY check that the synced Google Drive still
# matches its filing map. It runs `organize sim` (never `run`) over the Drive root and counts
# findings per rule. The run itself: packages/drive-organize-audit.py.
#
# TWO HAND-PLACED SYMLINKS, never repo paths (no data in the repo; the Drive path embeds the
# account's email):
#   ~/.config/nix-config/drive-filing-map.yaml  -> the filing map's file in the synced Drive
#                                                  (its folder is the operator's, not named here)
#   ~/.config/nix-config/drive-organize-root    -> the synced Drive's root
# Either missing is class `error` (/fail), never clean. The rules file names personal
# folders, so it is data and lives in Drive (operator's choice, 2026-12-23).
#
# TRUST, because organize exits 0 for almost everything: it swallows permission errors, and a
# missing folder is zero findings. The run is an error unless the rules file passes an
# allowlist (echo-only actions, name/date/size filters only, so no online-only file is
# downloaded), organize exits 0, its JSONL starts with `simulate: true`, ends with a REPORT
# of 0 errors, carries only `echo` messages with a declared label, and the CONTROL rule
# matched EXACTLY once.
#
# PRIVACY: stdout is counts per rule label (R1..Rn) only, never a name; it is the heartbeat's
# ping body and the launchd log. organize's JSONL (it holds paths) and stderr stay 0600 in the
# state dir; summary.json there is counts only, and fleet-gauges re-sends it hourly.
#
# ALERTING is the heartbeat `nix-config-drive-organize-audit` (modules/parts/heartbeats.nix)
# through runitor: success when clean, /fail on any finding or error (the backlog was
# cleared first, operator's choice 2026-12-23). A run that never happens alerts by grace.
#
# upstream-first: organize (tfeldmann/organize, MIT) is the rules engine; this file only
# runs it and refuses an untrustworthy reading. The pinger is runitor, as in
# packages/terranix-drift.nix. No community tool owns "audit a Drive tree against a filing
# map, report-only" (searched nixpkgs: organize, drive lint, folder audit; organize itself is
# the closest and is used).
{
  lib,
  writers,
  writeShellApplication,
  python3Packages,
  runitor,
  organize-tool,
  # The Home Manager profile whose `bin/secret` to call. null = `secret` from PATH.
  homeProfileDir ? null,
  # The heartbeat it pings (modules/parts/heartbeats.nix), ONE spelling, bound so
  # checks.<system>.heartbeat-workflow-parity's agentPingers leg sees it.
  slug ? "nix-config-drive-organize-audit",
  # The Keychain item NAME runitor reads PING_KEY from (modules/_lib/keychain-items.nix).
  pingKeyItem,
  # Its state dir under $XDG_STATE_HOME (modules/_lib/terranix-stacks.nix); fleet-gauges
  # reads summary.json from the same name.
  stateDirName,
}:
let
  run = writers.writePython3Bin "drive-organize-audit-run" {
    libraries = [ python3Packages.pyyaml ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ./drive-organize-audit.py);
  secretBin = if homeProfileDir == null then "secret" else "${homeProfileDir}/bin/secret";
in
writeShellApplication {
  name = "drive-organize-audit";
  runtimeInputs = [ runitor ];
  text = ''
    cfg="''${XDG_CONFIG_HOME:-$HOME/.config}/nix-config"
    args=(
      ${lib.getExe organize-tool}
      "''${DRIVE_ORGANIZE_RULES:-$cfg/drive-filing-map.yaml}"
      "''${DRIVE_ORGANIZE_ROOT:-$cfg/drive-organize-root}"
      "''${XDG_STATE_HOME:-$HOME/.local/state}/${stateDirName}"
    )
    # --no-ping: audit and summarise, ping nothing (a manual look, and the flake check).
    if [ "''${1:-}" = "--no-ping" ]; then
      exec ${lib.getExe run} "''${args[@]}"
    fi
    # The ping key arrives only through `secret exec`'s environment, never argv.
    exec ${secretBin} exec PING_KEY=${pingKeyItem} -- \
      runitor -slug ${lib.escapeShellArg slug} -on-nonzero-exit fail -- ${lib.getExe run} "''${args[@]}"
  '';
  passthru = { inherit run; };
}

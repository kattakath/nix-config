# `macos-drift` — the read-only Mac drift checks that need neither root nor Full Disk Access:
# declared defaults read back, Home Manager links overwritten, dead application-firewall
# entries, and this user's non-loopback TCP listeners. The section list and their verdicts
# are macos-drift.py's docstring. Read by fleet-doctor E23/E24 and by the fleet-gauges push,
# so the scheduled run and the doctor share one implementation.
#
# no community tool owns this (searched nixpkgs for "macos drift", "defaults diff",
# "home-manager verify"): osquery has no Darwin-27 TCC/BTM tables and is Linux-only in
# nixpkgs (the 2026-12-29 audit plan's rejected list). Python stdlib only (plistlib).
{ writers }:
writers.writePython3Bin "macos-drift" {
  flakeIgnore = [
    "E501"
    "W503"
  ];
} (builtins.readFile ./macos-drift.py)

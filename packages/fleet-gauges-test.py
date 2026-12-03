"""Tests fleet-gauges.py's pure parsers on synthetic fixtures (no network, no launchd).

Usage: python3 -I fleet-gauges-test.py <fleet-gauges.py>

Imports the script by path; it only reads the environment at import time, and main() is
never called. Every label, pid and count below is synthetic.
"""

import importlib.util
import sys

spec = importlib.util.spec_from_file_location("fleet_gauges", sys.argv[1])
fg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fg)
failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


# ---- launchd_unit_runs_total / launchd_unit_last_exit ----------------------------
UNITS = [
    {"label": "org.nix-community.home.crashing-bot", "runs": "1036", "lastExit": "1", "state": "running"},
    {"label": "org.nix-community.home.fresh", "runs": "1", "lastExit": "(never exited)", "state": "running"},
    {"label": "org.nixos.github-runner-host-org-01", "runs": "2", "lastExit": "1", "state": "running"},
    {"label": "org.nixos.github-runner-host-org-02", "runs": "5", "lastExit": "0", "state": "running"},
    {"label": "org.nixos.tart-runner-some-vm", "runs": "3", "lastExit": "-15", "state": "running"},
    {"label": "org.nixos.gitlab-runner", "runs": "1", "lastExit": "78: EX_CONFIG", "state": "spawn scheduled"},
    {"label": "com.kattakath.sweep", "runs": "", "lastExit": "", "state": ""},
]
series = fg.unit_series(UNITS)
check("crash loop keeps its runs and exit", series["org.nix-community.home.crashing-bot"] == (1036, 1))
check("never exited -> no last exit", series["org.nix-community.home.fresh"] == (1, None))
check("github runner instances merge: runs summed, largest exit kept",
      series["org.nixos.github-runner"] == (7, 1))
check("tart runner collapses to its kind; a signal exit survives", series["org.nixos.tart-runner"] == (3, -15))
check("gitlab-runner label unchanged; leading integer of '78: EX_CONFIG'",
      series["org.nixos.gitlab-runner"] == (1, 78))
check("empty fields read as 0 runs and no exit", series["com.kattakath.sweep"] == (0, None))
check("no label value carries a runner instance name",
      not any(k.endswith(("-01", "-02", "some-vm")) for k in series))
check("one point per label (Mimir rejects a push with duplicate label sets)", len(series) == 6)

if failures:
    print(f"\n{len(failures)} failure(s)")
    sys.exit(1)
print("\nfleet-gauges parsers: all checks passed")

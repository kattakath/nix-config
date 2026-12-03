"""Tests fleet-gauges.py's pure parsers on synthetic fixtures (no network, no launchd).

Usage: python3 -I fleet-gauges-test.py <fleet-gauges.py>

Imports the script by path; it only reads the environment at import time, and main() is
never called. Labels are synthetic; the orphan fixture's PIDs and names mirror the live
2026-12-03 case (pid, ppid and process name only, never argv).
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

# ---- orphan_processes ----------------------------------------------------------
# The live shape of 2026-12-03: two wireproxy processes, both PPID 1; only one is a launchd
# job (the scrape-egress agent). The other, a mail-cloak wireproxy, is under no label.
SYSTEM = """system = {
\ttype = System
\tservices = {
\t\t       0      - \tcom.apple.example.idle
\t\t    1577      - \torg.nixos.ollama
\t\t   17515      - \torg.nixos.github-runner-host-org-01
\t}
\tendpoints = {
\t\t    2222      - \tnot.a.service.pid
\t}
}
"""
GUI = """gui/501 = {
\tservices = {
\t\t   12777    -15 \torg.nix-community.home.wireproxy-scrape-egress
\t\t    1787      - \torg.nixos.gitlab-runner
\t}
}
"""
PS = """    1     0 launchd
 1299     1 wireproxy
 1577     1 ollama
 1787     1 gitlab-runner
 2222     1 cloudflared
12777     1 wireproxy
17515     1 Runner.Listener
17600 17515 Runner.Worker
 4000   900 ollama
 4100     1 SomeVendorAgent
garbage line
"""
managed = fg.launchd_pids(SYSTEM) | fg.launchd_pids(GUI)
check("launchd_pids reads only the services block, skipping pid 0",
      managed == {1577, 17515, 12777, 1787})
procs = fg.parse_ps(PS)
check("parse_ps keeps well-formed rows only", len(procs) == 10 and procs[1] == (1299, 1, "wireproxy"))
counts = fg.orphan_counts(procs, managed)
check("today's case: the unlabelled wireproxy (PID 1299) is the one wireproxy orphan", counts["wireproxy"] == 1)
check("a PID listed outside `services` is not managed: that cloudflared counts", counts["cloudflared"] == 1)
check("a job pid (system or gui domain) is never an orphan",
      counts["ollama"] == 0 and counts["gitlab-runner"] == 0 and counts["Runner.Listener"] == 0)
check("a daemon binary under a non-launchd parent is not an orphan (ollama under pid 900)", counts["ollama"] == 0)
check("every kind gets a point, zero included; only allowlisted kinds",
      sorted(counts) == sorted(fg.ORPHAN_KINDS) and counts["tart"] == 0)

if failures:
    print(f"\n{len(failures)} failure(s)")
    sys.exit(1)
print("\nfleet-gauges parsers: all checks passed")

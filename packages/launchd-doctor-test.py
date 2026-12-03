"""Tests launchd-doctor (packages/launchd-doctor.nix) against a fixture tree, no launchd.

Usage: python3 -I launchd-doctor-test.py <doctor-with-heartbeat-labels> <doctor-plain>

The first build is made with heartbeatLabels = { com.kattakath.covered = "covered-slug";
com.kattakath.covered-gone = "gone-slug"; }, the second with none (the negative control).
The doctor's test seam (LAUNCHD_DOCTOR_ROOT/_LAUNCHCTL/_PMSET) points it at a temporary
root, a stub launchctl that answers `print` from the table below, and a pmset that reports
no assertion. Every label, pid and count is synthetic.
"""

import json
import os
import subprocess
import sys
import tempfile

COVERED, PLAIN = sys.argv[1], sys.argv[2]
failures = []


def check(name, ok):
    print(("ok   " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


# label -> (domain dir, `launchctl print` body or None = not loaded)
UNITS = {
    "com.kattakath.ok": ("agents", "\tstate = not running\n\truns = 9\n\tlast exit code = 0\n"),
    "com.kattakath.crashing": ("agents", "\tstate = running\n\tpid = 4242\n\truns = 1036\n\tlast exit code = 1\n"),
    "com.kattakath.covered": ("agents", "\tstate = not running\n\truns = 3\n\tlast exit code = 2\n"),
    "com.kattakath.covered-gone": ("agents", None),
    "com.kattakath.not-loaded": ("agents", None),
    "org.nixos.never": ("daemons", "\tstate = running\n\tpid = 77\n\truns = 1\n\tlast exit code = (never exited)\n"),
    "com.kattakath.orphan": ("agents", "\tstate = not running\n\truns = 1\n\tlast exit code = 0\n"),
    # Out of scope: installer-owned, and not a fleet prefix.
    "org.nixos.darwin-store": ("daemons", "\truns = 1\n\tlast exit code = 0\n"),
    "com.example.vendor": ("agents", "\truns = 5\n\tlast exit code = 1\n"),
}
NOT_DECLARED = {"com.kattakath.orphan"}

root = tempfile.mkdtemp()
home = os.path.join(root, "home")
dirs = {
    "agents": os.path.join(home, "Library", "LaunchAgents"),
    "daemons": os.path.join(root, "Library", "LaunchDaemons"),
}
gen = {
    "agents": os.path.join(root, "run", "current-system", "user", "Library", "LaunchAgents"),
    "daemons": os.path.join(root, "run", "current-system", "Library", "LaunchDaemons"),
}
os.makedirs(os.path.join(home, "Library", "Logs"))
for d in list(dirs.values()) + list(gen.values()):
    os.makedirs(d)
for label, (kind, _) in UNITS.items():
    with open(os.path.join(dirs[kind], label + ".plist"), "w") as f:
        f.write(f'<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
                f"<key>Label</key><string>{label}</string></dict></plist>\n")
    if label not in NOT_DECLARED:
        open(os.path.join(gen[kind], label + ".plist"), "w").close()

table = os.path.join(root, "launchctl.json")
with open(table, "w") as f:
    json.dump({label: body for label, (_, body) in UNITS.items()}, f)
launchctl = os.path.join(root, "launchctl")
with open(launchctl, "w") as f:
    f.write(f"""#!{sys.executable} -I
import json, sys
table = json.load(open({table!r}))
if sys.argv[1] == "print":
    body = table.get(sys.argv[2].rsplit("/", 1)[-1])
    if body is None:
        sys.exit(113)
    sys.stdout.write(body)
elif sys.argv[1] == "print-disabled":
    pass
""")
pmset = os.path.join(root, "pmset")
with open(pmset, "w") as f:
    f.write("#!/bin/sh\nexit 0\n")
os.chmod(launchctl, 0o755)
os.chmod(pmset, 0o755)


def run(doctor, name):
    env = dict(os.environ, HOME=home, LAUNCHD_DOCTOR_ROOT=root,
               LAUNCHD_DOCTOR_LAUNCHCTL=launchctl, LAUNCHD_DOCTOR_PMSET=pmset)
    r = subprocess.run([doctor, "--json"], env=env, capture_output=True, text=True)
    if r.stderr.strip():
        print(r.stderr, file=sys.stderr)
    report = json.loads(r.stdout)
    check(f"{name}: exit code equals rc",
          r.returncode == report["rc"])
    return report


def loaded(report):
    return sorted((f["kind"], f["label"]) for f in report["sections"]["loaded"])


# ---- with heartbeat labels -----------------------------------------------------
rep = run(COVERED, "with labels")
check("scope counts fleet units only (no darwin-store, no vendor)", rep["scope"] == 7)
check("covered unit's non-zero exit is NOT a finding; the uncovered one is",
      loaded(rep) == [("nonzero-exit", "com.kattakath.crashing"),
                      ("not-loaded", "com.kattakath.covered-gone"),
                      ("not-loaded", "com.kattakath.not-loaded")])
check("a covered unit that is NOT LOADED stays a finding (only the exit is ceded)",
      ("not-loaded", "com.kattakath.covered-gone") in loaded(rep))
check("heartbeatCovered names the ceded exit and its slug",
      rep["heartbeatCovered"] == [{"label": "com.kattakath.covered", "lastExitCode": "2",
                                   "heartbeat": "covered-slug"}])
check("orphan section still judges every unit",
      [f["label"] for f in rep["sections"]["orphaned"]] == ["com.kattakath.orphan"])
check("rc is 1 (findings remain)", rep["rc"] == 1)
units = {u["label"]: u for u in rep["units"]}
check("units lists every LOADED fleet unit, and only those",
      sorted(units) == ["com.kattakath.covered", "com.kattakath.crashing", "com.kattakath.ok",
                        "com.kattakath.orphan", "org.nixos.never"])
check("units carries runs + last exit raw, finding or not (covered included)",
      units["com.kattakath.crashing"]["runs"] == "1036" and units["com.kattakath.crashing"]["lastExit"] == "1"
      and units["com.kattakath.covered"]["runs"] == "3")
check("a never-exited unit keeps launchd's text", units["org.nixos.never"]["lastExit"] == "(never exited)")

# ---- negative control: no labels baked in ---------------------------------------
plain = run(PLAIN, "without labels")
check("without labels the covered exit IS a finding",
      ("nonzero-exit", "com.kattakath.covered") in loaded(plain))
check("without labels heartbeatCovered is empty", plain["heartbeatCovered"] == [])

if failures:
    print(f"\n{len(failures)} failure(s)")
    sys.exit(1)
print("\nlaunchd-doctor: all checks passed")

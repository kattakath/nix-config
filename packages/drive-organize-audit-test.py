"""checks.<system>.drive-organize-audit-fixture: the BUILT audit on synthetic Drive trees.

Usage: python3 -I drive-organize-audit-test.py <drive-organize-audit binary>

It drives the real wrapper (`--no-ping`) and the real organize binary. The rules here are
SYNTHETIC, with made-up names: the operator's filing map is data and stays in Drive, so this
proves the wrapper's trust and privacy logic, not that map's rules.
"""

import json
import os
import stat
import subprocess
import sys
import tempfile

BIN = sys.argv[1]
SECRET = "ZZ-private-name-must-not-leak"

RULES = """
rules:
  - name: "CONTROL"
    targets: dirs
    locations:
      - path: "{env.DRIVE_ROOT}"
        max_depth: 0
    filters:
      - regex: '^Anchor$'
    actions:
      - echo: "control"
  - name: "R1 loose top-level file"
    locations:
      - path: "{env.DRIVE_ROOT}"
        max_depth: 0
    actions:
      - echo: "R1"
  - name: "R2 repeated folder name"
    targets: dirs
    locations:
      - path: "{env.DRIVE_ROOT}"
        max_depth: 2
    filters:
      - regex: ' \\(\\d\\)$'
    actions:
      - echo: "R2"
"""

failures = []


def case(name, root_setup, rules_text=RULES, want_code=0, want_status=None, want_reason="",
         want_rules=None, rules_present=True, root_link=True):
    # A variant whose replace() matched nothing would silently test the clean file.
    if want_reason == "rules-refused" and rules_text == RULES:
        failures.append(name)
        print(f"FAIL {name}: the rules variant did not change the file")
        return
    tmp = tempfile.mkdtemp()
    home = os.path.join(tmp, "home")
    os.makedirs(home)
    root = os.path.join(tmp, "drive")
    os.makedirs(root)
    root_setup(root)
    rules = os.path.join(tmp, "map.yaml")
    if rules_present:
        with open(rules, "w") as f:
            f.write(rules_text)
    link = os.path.join(tmp, "root-link")
    if root_link:
        os.symlink(root, link)
    state_home = os.path.join(tmp, "state")
    env = {
        "PATH": os.environ.get("PATH", ""),
        "HOME": home,
        "XDG_STATE_HOME": state_home,
        "XDG_CONFIG_HOME": os.path.join(home, ".config"),
        "DRIVE_ORGANIZE_RULES": rules,
        "DRIVE_ORGANIZE_ROOT": link,
    }
    p = subprocess.run([BIN, "--no-ping"], env=env, capture_output=True, text=True)
    state = os.path.join(state_home, "nix-config-drive-organize-audit")
    problems = []
    if p.returncode != want_code:
        problems.append(f"exit {p.returncode}, want {want_code}")
    if SECRET in p.stdout or SECRET in p.stderr:
        problems.append("a file or folder NAME reached stdout/stderr")
    summary_path = os.path.join(state, "summary.json")
    if not os.path.exists(summary_path):
        problems.append("no summary.json")
    else:
        raw = open(summary_path).read()
        if SECRET in raw:
            problems.append("a NAME reached summary.json")
        s = json.loads(raw)
        if want_status and s["status"] != want_status:
            problems.append(f"status {s['status']}, want {want_status}")
        if s["reason"] != want_reason:
            problems.append(f"reason {s['reason']!r}, want {want_reason!r}")
        if want_rules is not None and s["rules"] != want_rules:
            problems.append(f"rules {s['rules']}, want {want_rules}")
        if stat.S_IMODE(os.stat(state).st_mode) != 0o700:
            problems.append("state dir is not 0700")
        for fname in os.listdir(state):
            mode = stat.S_IMODE(os.stat(os.path.join(state, fname)).st_mode)
            if mode & 0o077:
                problems.append(f"{fname} is readable by others ({oct(mode)})")
    verdict = "ok  " if not problems else "FAIL"
    print(f"{verdict} {name}: exit {p.returncode}; {p.stdout.strip()}")
    if problems:
        print(f"     {'; '.join(problems)}\n     stderr: {p.stderr.strip()[-400:]}")
        failures.append(name)


def anchor(root):
    os.makedirs(os.path.join(root, "Anchor"))


def with_findings(root):
    anchor(root)
    open(os.path.join(root, f"{SECRET}.pdf"), "w").close()
    os.makedirs(os.path.join(root, "Anchor", f"{SECRET} (1)"))


case("clean", anchor, want_code=0, want_status="clean", want_rules={"R1": 0, "R2": 0})
case("findings counted per rule, names withheld", with_findings, want_code=1,
     want_status="findings", want_rules={"R1": 1, "R2": 1})
case("CONTROL missing (empty or unreadable Drive) is an error, never clean",
     lambda r: None, want_code=2, want_status="error", want_reason="control")
case("CONTROL twice is an error", lambda r: (anchor(r), os.makedirs(os.path.join(r, "x", "Anchor"))),
     rules_text=RULES.replace("max_depth: 0\n    filters:\n      - regex: '^Anchor$'",
                              "max_depth: 1\n    filters:\n      - regex: '^Anchor$'"),
     want_code=2, want_status="error", want_reason="control")
case("rules file missing", anchor, rules_present=False, want_code=2, want_status="error",
     want_reason="rules-missing")
case("Drive root link missing", anchor, root_link=False, want_code=2, want_status="error",
     want_reason="root-missing")
case("a non-echo action is refused before organize runs", anchor,
     rules_text=RULES.replace('- echo: "R1"', '- move: "{env.DRIVE_ROOT}/elsewhere/"'),
     want_code=2, want_status="error", want_reason="rules-refused")
case("a content-reading filter is refused (it would download online-only files)", anchor,
     rules_text=RULES.replace("- regex: ' \\(\\d\\)$'", "- hash"),
     want_code=2, want_status="error", want_reason="rules-refused")
case("an echo text that is not a label is refused (it could carry a name)", anchor,
     rules_text=RULES.replace('- echo: "R1"', '- echo: "{path}"'),
     want_code=2, want_status="error", want_reason="rules-refused")

if failures:
    print(f"\n{len(failures)} case(s) FAILED: {', '.join(failures)}")
    sys.exit(1)
print("\nall cases passed")

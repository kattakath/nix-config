"""drive-organize-audit: one report-only `organize sim` over the synced Google Drive.

The Nix wrapper (packages/drive-organize-audit.nix) holds the why; this file holds the run.

Exit codes, the heartbeat's /fail line: 0 clean, 1 findings, 2 the check could not trust its
own reading (a failure, never "clean"). Stdout is COUNTS ONLY: it is the healthchecks.io
ping body and the launchd log. Anything carrying a name (organize's JSONL, its stderr) goes
0600 into the state dir.
"""

import json
import os
import re
import subprocess
import sys
import time

import yaml

LABEL = re.compile(r"^(control|R[0-9]+)$")
# Filters that read only names, stat dates or sizes. Anything else (filecontent, hash,
# duplicate, exif, mimetype, python, shell, ...) could open an online-only file, which makes
# Drive download it, or run code. An allowlist, so a new organize filter is refused until
# someone reads it.
SAFE_FILTERS = {
    "name",
    "extension",
    "regex",
    "created",
    "lastmodified",
    "date_added",
    "date_lastused",
    "size",
    "empty",
}
SAFE_ACTIONS = {"echo"}
TIMEOUT_S = 1800


def entries(value):
    """organize accepts a filter or action list as a list of str-or-{name: args}."""
    if value is None:
        return []
    if not isinstance(value, list):
        value = [value]
    out = []
    for item in value:
        if isinstance(item, str):
            out.append((item, None))
        elif isinstance(item, dict) and len(item) == 1:
            out.append(next(iter(item.items())))
        else:
            raise ValueError("an entry that is neither a name nor a one-key mapping")
    return out


def check_rules(path):
    """Refuse a rules file that could act, read contents, or emit an unknown label.

    Returns the declared labels in file order, so a rule with no match still reports 0.
    The rules file lives outside the repo, so its own comments are no guard: this is.
    """
    with open(path) as f:
        doc = yaml.safe_load(f)
    rules = doc.get("rules") if isinstance(doc, dict) else None
    if not isinstance(rules, list) or not rules:
        raise ValueError("no `rules:` list")
    labels = []
    for i, rule in enumerate(rules):
        if not isinstance(rule, dict):
            raise ValueError(f"rule {i} is not a mapping")
        if rule.get("enabled", True) is False:
            continue
        for name, _ in entries(rule.get("filters")):
            base = name.split(" ", 1)[1] if name.startswith("not ") else name
            if base not in SAFE_FILTERS:
                raise ValueError(f"rule {i}: filter `{base}` is not on the safe list")
        acts = entries(rule.get("actions"))
        if not acts:
            raise ValueError(f"rule {i}: no actions")
        for name, arg in acts:
            if name not in SAFE_ACTIONS:
                raise ValueError(f"rule {i}: action `{name}` is not echo")
            msg = arg.get("msg") if isinstance(arg, dict) else arg
            if not isinstance(msg, str) or not LABEL.match(msg):
                raise ValueError(f"rule {i}: echo text must be `control` or R<n>")
            if msg in labels:
                raise ValueError(f"rule {i}: label {msg} is used twice")
            labels.append(msg)
    if "control" not in labels:
        raise ValueError("no CONTROL rule (echo: control)")
    return labels


def write_private(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(data)


def audit(organize, rules, root_link, state):
    """Returns (status, reason, labels, counts). status: clean | findings | error."""
    if not os.path.isfile(rules):
        return "error", "rules-missing", [], {}
    try:
        labels = check_rules(rules)
    except Exception as e:  # noqa: BLE001
        # The message names rule numbers and filter names, never paths or folder names.
        write_private(os.path.join(state, "rules-refused.txt"), f"{e}\n")
        return "error", "rules-refused", [], {}
    root = os.path.realpath(root_link) if os.path.lexists(root_link) else ""
    if not root or not os.path.isdir(root):
        return "error", "root-missing", labels, {}

    env = dict(os.environ, DRIVE_ROOT=root)
    try:
        proc = subprocess.run(
            [organize, "sim", rules, "--format", "JSONL"],
            cwd=state,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=TIMEOUT_S,
        )
    except subprocess.TimeoutExpired:
        return "error", "organize-timeout", labels, {}
    write_private(os.path.join(state, "last.jsonl"), proc.stdout)
    write_private(os.path.join(state, "last.stderr"), proc.stderr)
    if proc.returncode != 0:
        return "error", "organize-exit", labels, {}

    counts = {label: 0 for label in labels}
    started = report = None
    for line in proc.stdout.splitlines():
        if not line.strip():
            continue
        try:
            ev = json.loads(line)
        except ValueError:
            return "error", "output-not-jsonl", labels, {}
        kind = ev.get("type")
        if kind == "START":
            started = ev
        elif kind == "REPORT":
            report = ev
        elif kind == "MSG":
            if ev.get("level", "info") != "info":
                return "error", "organize-warned", labels, {}
            if ev.get("sender") != "echo" or ev.get("msg") not in counts:
                return "error", "unexpected-message", labels, {}
            counts[ev["msg"]] += 1
        else:
            # CONFIRM or anything new: sim must never ask, so this is not a reading.
            return "error", "unexpected-event", labels, {}
    if not started or started.get("simulate") is not True:
        return "error", "not-a-simulation", labels, {}
    if report is None:
        return "error", "no-report", labels, {}
    if report.get("error_count", 0) != 0:
        return "error", "organize-errors", labels, counts
    # organize swallows permission errors and a missing folder alike, exiting 0 with nothing
    # found. CONTROL names one folder that must exist: anything but exactly 1 means the
    # reading cannot be trusted.
    if counts["control"] != 1:
        return "error", "control", labels, counts
    findings = sum(n for label, n in counts.items() if label != "control")
    return ("findings" if findings else "clean"), "", labels, counts


def main():
    organize, rules, root_link, state = sys.argv[1:5]
    os.makedirs(state, exist_ok=True)
    os.chmod(state, 0o700)
    os.umask(0o077)
    started = int(time.time())
    status, reason, labels, counts = audit(organize, rules, root_link, state)
    code = {"clean": 0, "findings": 1}.get(status, 2)
    rule_counts = {k: v for k, v in counts.items() if k != "control"}
    summary = {
        "started": started,
        "finished": int(time.time()),
        "status": status,
        "code": code,
        "reason": reason,
        "control": counts.get("control"),
        "findings": sum(rule_counts.values()),
        "rules": rule_counts,
    }
    write_private(os.path.join(state, "summary.json.tmp"), json.dumps(summary) + "\n")
    os.replace(os.path.join(state, "summary.json.tmp"), os.path.join(state, "summary.json"))

    shown = ", ".join(f"{k} {v}" for k, v in rule_counts.items()) or "no counts"
    if status == "error":
        print(f"drive-organize-audit: ERROR {reason} ({shown}); detail in the state dir")
    else:
        print(f"drive-organize-audit: {status}, {summary['findings']} finding(s) ({shown})")
    return code


if __name__ == "__main__":
    sys.exit(main())

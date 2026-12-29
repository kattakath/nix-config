"""macos-drift: the Mac drift checks that need neither root nor Full Disk Access.

Usage: macos-drift [--json]

Four read-only sections, each {"examined": N, "findings": [...], "skipped": <why>|null}:

  defaults    every `defaults write` nix-darwin's activation script carries
              (/run/current-system/activate), read back with `defaults export`.
              A missing key or a different value is a finding. KNOWN_WALLS are keys a
              system daemon rewrites away (docs/macos-settings-surface.md §7); they are
              counted as examined and reported under "walls", never as findings.
  hm          every leaf of the current Home Manager generation's home-files tree, against
              its $HOME target. BROKEN = target absent; OVERWRITTEN = target present but not
              a link into a home-manager-files tree (a tool replaced it). A link into ANOTHER
              generation's tree is "stale" (activation pending), not a finding.
  firewall    the application firewall's `socketfilterfw --listapps` entries whose path no
              longer exists (a GC'd /nix/store binary, a removed app).
  listeners   TCP listeners of THIS user's processes (lsof without root sees no other user's)
              bound to a non-loopback address, minus EXPECTED_LISTENERS.

Exit 0 when no section has a finding, 1 when one does, 2 on a usage error. A section that
cannot read its input reports examined 0 and a "skipped" reason; that is VACUOUS, never clean.
Findings name keys, paths and process names only, never a value read from a file.

Consumers: fleet-doctor steps E23/E24 (.claude/skills/fleet-doctor/SKILL.md) and the
macos_drift_* gauges (packages/fleet-gauges.py). One implementation for both.
"""

import json
import os
import plistlib
import re
import subprocess
import sys

ACTIVATE = os.environ.get("MACOS_DRIFT_ACTIVATE", "/run/current-system/activate")
HM_GENERATION = os.environ.get(
    "MACOS_DRIFT_HM_GENERATION",
    os.path.expanduser("~/.local/state/home-manager/gcroots/current-home"))
HOME = os.environ.get("MACOS_DRIFT_HOME", os.path.expanduser("~"))
DEFAULTS = os.environ.get("MACOS_DRIFT_DEFAULTS", "/usr/bin/defaults")
SOCKETFILTERFW = os.environ.get("MACOS_DRIFT_SOCKETFILTERFW", "/usr/libexec/ApplicationFirewall/socketfilterfw")
LSOF = os.environ.get("MACOS_DRIFT_LSOF", "/usr/sbin/lsof")

# (domain as the activation script writes it, key). softwareupdated rewrites the plist
# without this key after activation; `softwareupdate --schedule` is the live check.
KNOWN_WALLS = {("/Library/Preferences/com.apple.SoftwareUpdate", "AutomaticCheckEnabled")}

# Non-loopback listeners that are expected. ControlCenter (AirPlay) is fleet-doctor E16's,
# so it is excluded here rather than reported twice.
EXPECTED_LISTENERS = {"rapportd", "kdeconnectd", "ControlCenter"}

# One `defaults write` per declared key; the value is a quoted XML plist. The user-domain
# writes are wrapped in `launchctl asuser … sudo --user=… --`, which the prefix allows.
WRITE = re.compile(r"defaults (-currentHost )?write (\S+) (\S+) '(<\?xml.*?</plist>)'", re.S)


def parse_activate(text):
    """[(currentHost, domain, key, value)] for every `defaults write` in TEXT."""
    out = []
    for m in WRITE.finditer(text):
        out.append((bool(m.group(1)), m.group(2), m.group(3), plistlib.loads(m.group(4).encode())))
    return out


def same(want, have):
    """Declared WANT matches live HAVE. A dict is a subset match: macOS adds keys of its own."""
    if isinstance(want, dict):
        return isinstance(have, dict) and all(k in have and same(v, have[k]) for k, v in want.items())
    if isinstance(want, list):
        return isinstance(have, list) and len(want) == len(have) and all(same(a, b) for a, b in zip(want, have))
    # `defaults` stores a declared bool as 0/1 and an int as a float now and then.
    if isinstance(want, (bool, int, float)) and isinstance(have, (bool, int, float)):
        return abs(float(want) - float(have)) < 1e-6
    return want == have


def export_domain(domain, current_host, run):
    """The live plist of DOMAIN as a dict, or None when it cannot be read."""
    args = [DEFAULTS] + (["-currentHost"] if current_host else []) + ["export", os.path.expanduser(domain), "-"]
    rc, out = run(args)
    if rc != 0 or not out:
        return None
    try:
        return plistlib.loads(out)
    except Exception:  # noqa: BLE001 — an unreadable domain is "cannot read", not a crash
        return None


def defaults_section(text, run):
    writes = parse_activate(text)
    if not writes:
        return {"examined": 0, "findings": [], "walls": [], "skipped": "no defaults write in the activation script"}
    cache, findings, walls = {}, [], []
    for current_host, domain, key, want in writes:
        if (domain, key) in KNOWN_WALLS:
            walls.append({"domain": domain, "key": key})
            continue
        if (domain, current_host) not in cache:
            cache[(domain, current_host)] = export_domain(domain, current_host, run)
        live = cache[(domain, current_host)]
        if live is None or key not in live:
            # A ByHost path written without the host UUID: macOS reads the -currentHost copy.
            alt = export_domain(os.path.basename(domain), True, run) if "/ByHost/" in domain else None
            if alt is not None and key in alt and same(want, alt[key]):
                continue
            findings.append({"kind": "key-missing", "domain": domain, "key": key})
        elif not same(want, live[key]):
            findings.append({"kind": "value-differs", "domain": domain, "key": key})
    return {"examined": len(writes), "findings": findings, "walls": walls, "skipped": None}


def hm_leaves(tree):
    """Relative paths of every leaf under a home-files TREE (a link to a dir is a leaf)."""
    for root, dirs, files in os.walk(tree):
        for d in list(dirs):
            if os.path.islink(os.path.join(root, d)):
                dirs.remove(d)
                yield os.path.relpath(os.path.join(root, d), tree)
        for f in files:
            yield os.path.relpath(os.path.join(root, f), tree)


def hm_section(generation, home):
    tree = os.path.join(generation, "home-files")
    if not os.path.isdir(tree):
        return {"examined": 0, "findings": [], "skipped": f"no home-files tree at {generation}"}
    # HM links each target to `<the generation's home-files link target>/<rel>`.
    bases = {os.path.realpath(tree), os.readlink(tree) if os.path.islink(tree) else tree}
    findings, examined, stale = [], 0, 0
    for rel in sorted(hm_leaves(tree)):
        examined += 1
        target = os.path.join(home, rel)
        if not os.path.lexists(target):
            findings.append({"kind": "broken", "path": "~/" + rel})
        elif not os.path.islink(target):
            findings.append({"kind": "overwritten", "path": "~/" + rel})
        else:
            dest = os.readlink(target)
            if dest in {os.path.join(b, rel) for b in bases}:
                continue
            if re.search(r"-home-manager-files/", dest) and dest.endswith("/" + rel):
                stale += 1
                continue
            findings.append({"kind": "overwritten", "path": "~/" + rel})
    return {"examined": examined, "findings": findings, "stale": stale, "skipped": None}


def parse_listapps(text):
    """The app paths `socketfilterfw --listapps` prints, one per `N : <path>` line."""
    return [m.group(1).strip() for m in re.finditer(r"^\s*\d+\s*:\s*(\S.*?)\s*$", text, re.M)]


def firewall_section(run, exists=os.path.exists):
    rc, out = run([SOCKETFILTERFW, "--listapps"])
    if rc != 0:
        return {"examined": 0, "findings": [], "skipped": f"socketfilterfw --listapps exited {rc}"}
    paths = parse_listapps(out.decode(errors="replace"))
    if not paths:
        return {"examined": 0, "findings": [], "skipped": "socketfilterfw --listapps listed no app"}
    return {"examined": len(paths), "findings": [{"kind": "dead-path", "path": p} for p in paths if not exists(p)],
            "skipped": None}


LOOPBACK = re.compile(r"^(127\.|\[::1\]|localhost)")


def parse_lsof(text):
    """[(command, address)] from `lsof -F cn` output."""
    out, cmd = [], None
    for line in text.splitlines():
        if line.startswith("c"):
            cmd = line[1:]
        elif line.startswith("n") and cmd is not None:
            out.append((cmd, line[1:]))
    return out


def listeners_section(run):
    rc, out = run([LSOF, "-nP", "-iTCP", "-sTCP:LISTEN", "+c", "0", "-F", "cn"])
    pairs = sorted(set(parse_lsof(out.decode(errors="replace")))) if out else []
    if not pairs:
        return {"examined": 0, "findings": [], "skipped": f"lsof listed no listener (exit {rc})"}
    findings = [{"kind": "exposed", "command": c, "address": a} for c, a in pairs
                if not LOOPBACK.match(a) and c not in EXPECTED_LISTENERS]
    return {"examined": len(pairs), "findings": findings, "skipped": None}


def run_cmd(args):
    try:
        p = subprocess.run(args, capture_output=True, timeout=120)
        return p.returncode, p.stdout
    except (OSError, subprocess.TimeoutExpired):
        return 127, b""


def report(run=run_cmd):
    try:
        with open(ACTIVATE, encoding="utf-8", errors="replace") as f:
            defaults = defaults_section(f.read(), run)
    except OSError as e:
        defaults = {"examined": 0, "findings": [], "walls": [], "skipped": f"cannot read {ACTIVATE}: {e.strerror}"}
    sections = {
        "defaults": defaults,
        "hm": hm_section(HM_GENERATION, HOME),
        "firewall": firewall_section(run),
        "listeners": listeners_section(run),
    }
    rc = 1 if any(s["findings"] for s in sections.values()) else 0
    return {"rc": rc, "sections": sections}


def text(rep):
    lines = []
    for name, s in rep["sections"].items():
        if s["skipped"]:
            lines.append(f"{name}: skipped: {s['skipped']}")
            continue
        lines.append(f"{name}: examined {s['examined']}, findings {len(s['findings'])}")
        for f in s["findings"]:
            lines.append("  " + " ".join(f"{k}={v}" for k, v in f.items()))
        for w in s.get("walls", []):
            lines.append(f"  known-wall domain={w['domain']} key={w['key']}")
    return "\n".join(lines)


def main(argv):
    if argv not in ([], ["--json"]):
        print("usage: macos-drift [--json]", file=sys.stderr)
        return 2
    rep = report()
    print(json.dumps(rep, indent=2) if argv else text(rep))
    return rep["rc"]


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

"""host-census: no retired item survives on this host (fleet-doctor E25).

Reads docs/retire/*.toml and checks the host-side kinds against the home directory:
  launchd-label  `launchctl list` output and ~/Library/LaunchAgents/<label>.plist
  plugin-id      installed_plugins.json keys, settings.json enabledPlugins keys set
                 to true, and ~/.claude/plugins/data/<plugin>-<marketplace>/
  path           an identifier starting with `~/`: does it exist under --home
Other kinds are repo-side and belong to residue-gate; they are ignored here.

Exit codes: 0 clean, 1 residue found, 2 something could not be read (never a silent 0).
Read-only: it reads only those JSON keys and file names, and never prints file contents.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path
from typing import NamedTuple

LAUNCHCTL = "launchctl"
RETIRE_DIR = "docs/retire"
HOST_KINDS = {"launchd-label", "plugin-id", "path"}
ALL_KINDS = HOST_KINDS | {"option", "job-name", "secret-handle", "shared-copy", "check-name"}


class Retired(NamedTuple):
    identifier: str
    kind: str
    replacement: str
    phase: str


class Hit(NamedTuple):
    kind: str
    identifier: str
    where: str


class Unreadable(Exception):
    pass


def load_retired(retire_dir):
    retired = []
    # A missing or empty dir must not read as "nothing retired": that is a vacuous clean.
    if not os.path.isdir(retire_dir):
        raise Unreadable(retire_dir)
    names = sorted(n for n in os.listdir(retire_dir) if n.endswith(".toml"))
    if not names:
        raise Unreadable(retire_dir)
    for name in names:
        try:
            with open(os.path.join(retire_dir, name), "rb") as f:
                doc = tomllib.load(f)
        except (OSError, tomllib.TOMLDecodeError) as e:
            raise Unreadable(f"{retire_dir}/{name}") from e
        for e in doc.get("retired", []):
            if e["kind"] not in ALL_KINDS:
                raise ValueError(f"{name}: unknown kind {e['kind']!r}")
            retired.append(Retired(e["identifier"], e["kind"], e["replacement"], e["phase"]))
    return retired


def read_json(path):
    """Parsed JSON, None when the file is absent; Unreadable when present but bad."""
    if not path.exists():
        return None
    try:
        with open(path, "rb") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        raise Unreadable(path.name) from e


def json_keys(doc, path, key=None):
    """The keys of doc[key] (or of doc itself when key is None); a wrong shape is unreadable."""
    node = doc if key is None else doc.get(key) if isinstance(doc, dict) else None
    if node is None and key is not None:
        return {}
    if not isinstance(node, dict):
        raise Unreadable(path.name)
    return node


def launchctl_labels():
    """Labels of `launchctl list`, or None when launchctl is absent."""
    exe = shutil.which(LAUNCHCTL)
    if exe is None:
        return None
    r = subprocess.run([exe, "list"], capture_output=True, text=True)
    if r.returncode != 0:
        raise Unreadable("launchctl list")
    # Columns: PID, last exit status, label. The header row's label column reads "Label".
    return {line.split("\t")[-1].strip() for line in r.stdout.splitlines()[1:] if line.strip()}


def census(home: Path, retired: list) -> list:
    hits = []
    labels = [r for r in retired if r.kind == "launchd-label"]
    plugins = [r for r in retired if r.kind == "plugin-id"]
    paths = [r for r in retired if r.kind == "path" and r.identifier.startswith("~/")]

    if labels:
        live = launchctl_labels()
        if live is None:
            print("SKIP launchd: launchctl not found")
            live = set()
        agents = home / "Library" / "LaunchAgents"
        for r in labels:
            if r.identifier in live:
                hits.append(Hit(r.kind, r.identifier, "launchctl list"))
            if (agents / f"{r.identifier}.plist").exists():
                hits.append(Hit(r.kind, r.identifier, f"~/Library/LaunchAgents/{r.identifier}.plist"))

    if plugins:
        base = home / ".claude"
        inst_path = base / "plugins" / "installed_plugins.json"
        inst = read_json(inst_path)
        installed = set()
        if inst is not None:
            installed = set(json_keys(inst, inst_path, "plugins") or json_keys(inst, inst_path))
        sett_path = base / "settings.json"
        sett = read_json(sett_path)
        enabled = set()
        if sett is not None:
            enabled = {k for k, v in json_keys(sett, sett_path, "enabledPlugins").items() if v is True}
        for r in plugins:
            if r.identifier in installed:
                hits.append(Hit(r.kind, r.identifier, "installed_plugins.json"))
            if r.identifier in enabled:
                hits.append(Hit(r.kind, r.identifier, "settings.json"))
            plugin, _, market = r.identifier.partition("@")
            data = f"{plugin}-{market}" if market else plugin
            if (base / "plugins" / "data" / data).exists():
                hits.append(Hit(r.kind, r.identifier, f"~/.claude/plugins/data/{data}"))

    for r in paths:
        if (home / r.identifier[2:]).exists():
            hits.append(Hit(r.kind, r.identifier, "exists"))
    return hits


def main(argv):
    p = argparse.ArgumentParser(prog="host-census", description=__doc__.splitlines()[0])
    p.add_argument("--phase", help="only identifiers retired in this phase")
    p.add_argument("--home", default=os.path.expanduser("~"), help="home directory to inspect")
    p.add_argument("--json", action="store_true", help="print hits as a JSON list")
    p.add_argument(
        "--retire-dir",
        default=RETIRE_DIR,
        help="directory of phase-*.toml files (default: ./docs/retire, run from a nix-config checkout)",
    )
    args = p.parse_args(argv)

    try:
        retired = load_retired(args.retire_dir)
        if args.phase:
            retired = [r for r in retired if r.phase == args.phase]
        items = [r for r in retired if r.kind in HOST_KINDS]
        hits = census(Path(args.home), retired)
    except Unreadable as e:
        print(f"could not read {e}")
        return 2
    if args.json:
        print(json.dumps([h._asdict() for h in hits]))
    else:
        for h in hits:
            print(f"CENSUS {h.kind} {h.identifier} {h.where}")
    if hits:
        return 1
    if not args.json:
        if args.phase and not items:
            print(f"host-census: 0 item(s) for phase {args.phase}, 0 residue")
        else:
            print(f"host-census: {len(items)} item(s), 0 residue")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

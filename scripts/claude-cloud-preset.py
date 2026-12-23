"""Snapshot Claude Code's cloud "Default allowed domains" into modules/_lib/claude-cloud-preset.json.

Usage: claude-cloud-preset.py [--check] [--source FILE]
  (no flag)  fetch the docs page and rewrite the snapshot
  --check    fetch, compare with the committed snapshot, print the diff; exit 1 on drift
  --source   parse a saved copy of the page's Markdown instead of fetching it
Exit 2 when the page cannot be fetched or parsed: a failed read is never reported as drift.

The source is code.claude.com/docs/en/cloud-environments, section "## Default allowed domains".
That list applies under Limited network access with "Allow package managers" checked. The
docs publish no machine-readable copy, so this parses the page's Markdown (the `.md` URL):
one `> [accordion] <group>` header per category, one `> * <host>` bullet per host. Bullets
come escaped (`raw\\.githubusercontent.com`, `\\*.gcr.io`), linked
(`[www.x.com](http://www.x.com)`) or annotated (`packagist.org (PHP Composer)`). All three
are undone here, so the snapshot holds bare hosts in the page's own order. Consumer:
modules/home/agent-sandbox.nix. Drift check: update-flake-lock.yml's `claude-cloud-preset` job.
"""
import json
import re
import sys
import urllib.request

URL = "https://code.claude.com/docs/en/cloud-environments.md"
OUT = "modules/_lib/claude-cloud-preset.json"
SECTION = "## Default allowed domains"
MIN_GROUPS = 17  # the page's count on 2026-12-22; fewer means the parser lost its anchor
HOST = re.compile(r"^(\*\.)?[a-z0-9-]+(\.[a-z0-9-]+)+$")


def fetch():
    req = urllib.request.Request(URL, headers={"User-Agent": "claude-cloud-preset-snapshot"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read().decode("utf-8")


def parse(md):
    start = md.find("\n" + SECTION + "\n")
    if start < 0:
        raise ValueError(f"section {SECTION!r} not found")
    body = md[start + len(SECTION) + 2 :]
    nxt = body.find("\n## ")
    body = body if nxt < 0 else body[:nxt]
    groups, current = {}, None
    for line in body.splitlines():
        m = re.match(r"^> \[accordion\] (.+?)\s*$", line)
        if m:
            current = m.group(1)
            if current in groups:
                raise ValueError(f"group {current!r} appears twice")
            groups[current] = []
            continue
        m = re.match(r"^> \* (.+?)\s*$", line)
        if not m:
            continue
        if current is None:
            raise ValueError(f"bullet before any group: {line!r}")
        host = m.group(1).replace("\\", "")
        host = re.sub(r"^\[([^\]]+)\]\([^)]*\)", r"\1", host)
        host = re.sub(r"\s+\(.*\)$", "", host).strip().lower()
        if not HOST.match(host):
            raise ValueError(f"unparseable host {host!r} in {current!r}")
        groups[current].append(host)
    if len(groups) < MIN_GROUPS:
        raise ValueError(f"only {len(groups)} groups (expected >= {MIN_GROUPS})")
    empty = [g for g, hs in groups.items() if not hs]
    if empty:
        raise ValueError(f"empty groups: {empty}")
    return {"source": URL.removesuffix(".md") + "#default-allowed-domains", "groups": groups}


def render(snapshot):
    return json.dumps(snapshot, indent=2) + "\n"


def main(argv):
    check = "--check" in argv
    try:
        if "--source" in argv:
            with open(argv[argv.index("--source") + 1], encoding="utf-8") as f:
                md = f.read()
        else:
            md = fetch()
        new = render(parse(md))
    except Exception as e:  # noqa: BLE001 - any read or parse failure is "unreadable", exit 2
        print(f"claude-cloud-preset: cannot read the preset: {e}", file=sys.stderr)
        return 2
    if not check:
        with open(OUT, "w", encoding="utf-8") as f:
            f.write(new)
        n = sum(len(v) for v in json.loads(new)["groups"].values())
        print(f"claude-cloud-preset: wrote {OUT} ({n} hosts)")
        return 0
    with open(OUT, encoding="utf-8") as f:
        old = json.load(f)["groups"]
    cur = json.loads(new)["groups"]
    lines = []
    for g in sorted(set(old) | set(cur)):
        a, b = set(old.get(g, [])), set(cur.get(g, []))
        for h in sorted(b - a):
            lines.append(f"+ {g}: {h}")
        for h in sorted(a - b):
            lines.append(f"- {g}: {h}")
    if not lines:
        print("claude-cloud-preset: snapshot matches the docs page")
        return 0
    print("\n".join(lines))
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

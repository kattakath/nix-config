"""lego-bump-scope: a lego-bump PR may move ONE kattakath `stable` node of flake.lock and nothing else.

Usage: lego-bump-scope --base <sha> --head <sha> --input <name> [--repo <dir>]

Exit 0 when, between base and head:
  - the diff touches only flake.lock;
  - no lock node is added or removed;
  - exactly one node changes: the one root input <name> points at;
  - that node's original.owner is "kattakath" and its original.ref is "stable" (base and head);
  - its locked.owner is "kattakath" and locked.type/repo/host/url are unchanged (Nix fetches
    `locked`, so only the rev and hashes may move).
Otherwise exit 1 with the first violation. Exit 2 when git or the lockfile cannot be read.
"""
import argparse
import json
import subprocess
import sys


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, text=True).stdout


def violation(msg):
    print(f"lego-bump-scope: {msg}")
    return 1


def check(base, head, name, changed_files):
    others = [f for f in changed_files if f != "flake.lock"]
    if others:
        return f"the diff touches {others[0]}, not only flake.lock"
    bn, hn = base["nodes"], head["nodes"]
    added = sorted(set(hn) - set(bn))
    removed = sorted(set(bn) - set(hn))
    if added:
        return f"node {added[0]} is added"
    if removed:
        return f"node {removed[0]} is removed"
    key = bn.get(base.get("root", "root"), {}).get("inputs", {}).get(name)
    if not isinstance(key, str):
        return f"{name} is not a root input of the base flake.lock"
    changed = sorted(k for k in bn if bn[k] != hn[k])
    extra = [k for k in changed if k != key]
    if extra:
        return f"node {extra[0]} changes besides {key}"
    if key not in changed:
        return f"node {key} does not change"
    for side, nodes in (("base", bn), ("head", hn)):
        orig = nodes[key].get("original", {})
        if orig.get("owner") != "kattakath":
            return f"{side} {key} original.owner is {orig.get('owner')!r}, not 'kattakath'"
        if orig.get("ref") != "stable":
            return f"{side} {key} original.ref is {orig.get('ref')!r}, not 'stable'"
    # Nix fetches `locked`, not `original`: the source may not move, only its rev and hashes.
    bl, hl = bn[key].get("locked", {}), hn[key].get("locked", {})
    if hl.get("owner") != "kattakath":
        return f"head {key} locked.owner is {hl.get('owner')!r}, not 'kattakath'"
    for field in ("type", "repo", "host", "url"):
        if bl.get(field) != hl.get(field):
            return f"{key} locked.{field} moves from {bl.get(field)!r} to {hl.get(field)!r}"
    return None


def main(argv=None):
    p = argparse.ArgumentParser(prog="lego-bump-scope")
    p.add_argument("--base", required=True)
    p.add_argument("--head", required=True)
    p.add_argument("--input", required=True)
    p.add_argument("--repo", default=".")
    a = p.parse_args(argv)
    try:
        files = [f for f in git(a.repo, "diff", "--name-only", a.base, a.head).splitlines() if f]
        base = json.loads(git(a.repo, "show", f"{a.base}:flake.lock"))
        head = json.loads(git(a.repo, "show", f"{a.head}:flake.lock"))
    except (subprocess.CalledProcessError, json.JSONDecodeError) as e:
        print(f"lego-bump-scope: could not read the lockfiles or the diff: {e}")
        return 2
    msg = check(base, head, a.input, files)
    if msg:
        return violation(msg)
    print(f"lego-bump-scope: ok, only {a.input} moved")
    return 0


if __name__ == "__main__":
    sys.exit(main())

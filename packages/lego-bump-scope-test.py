"""checks.<system>.lego-bump-scope-test: a lego-bump PR may move one kattakath stable node, nothing else.

Usage: python3 -I lego-bump-scope-test.py [<lego-bump-scope script>]

Every case commits a base and a head lockfile in a fresh temp git repo; nothing reads this repo.
"""
import contextlib
import copy
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "lego-bump-scope.py")

fails = []


def load():
    loader = importlib.machinery.SourceFileLoader("lego_bump_scope", SCRIPT)
    spec = importlib.util.spec_from_loader("lego_bump_scope", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def expect(cond, msg):
    if not cond:
        fails.append(msg)


def node(owner, repo, ref, rev):
    return {
        "locked": {"lastModified": 1, "narHash": f"sha256-{rev}", "owner": owner, "repo": repo, "rev": rev, "type": "github"},
        "original": {"owner": owner, "ref": ref, "repo": repo, "type": "github"},
    }


BASE = {
    "nodes": {
        "nix-egress": node("kattakath", "nix-egress", "stable", "a" * 40),
        "nix-secrets": node("kattakath", "nix-secrets", "stable", "b" * 40),
        "nixpkgs": node("NixOS", "nixpkgs", "nixos-unstable", "c" * 40),
        "root": {"inputs": {"nix-egress": "nix-egress", "nix-secrets": "nix-secrets", "nixpkgs": "nixpkgs"}},
    },
    "root": "root",
    "version": 7,
}


def git(repo, *args):
    subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True)


def commit(repo, files, msg):
    for path, body in files.items():
        with open(os.path.join(repo, path), "w") as f:
            f.write(body)
    git(repo, "add", "-A")
    git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", msg)
    out = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], check=True, capture_output=True, text=True)
    return out.stdout.strip()


def run(mod, head_lock, extra_files=None, name="nix-egress", base_lock=BASE):
    with tempfile.TemporaryDirectory() as repo:
        git(repo, "init", "-q")
        base = commit(repo, {"flake.lock": json.dumps(base_lock, indent=2)}, "base")
        files = {"flake.lock": json.dumps(head_lock, indent=2)}
        files.update(extra_files or {})
        head = commit(repo, files, "head")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            code = mod.main(["--repo", repo, "--base", base, "--head", head, "--input", name])
        return code, buf.getvalue()


def bumped(lock, key, rev):
    out = copy.deepcopy(lock)
    out["nodes"][key]["locked"]["rev"] = rev
    out["nodes"][key]["locked"]["narHash"] = f"sha256-{rev}"
    return out


def test_one_node_ok(mod):
    code, text = run(mod, bumped(BASE, "nix-egress", "d" * 40))
    expect(code == 0, f"one_node_ok: exit {code}, want 0 ({text})")


def test_second_node(mod):
    head = bumped(bumped(BASE, "nix-egress", "d" * 40), "nixpkgs", "e" * 40)
    code, text = run(mod, head)
    expect(code == 1, f"second_node: exit {code}, want 1 ({text})")
    expect("nixpkgs" in text, f"second_node: does not name nixpkgs ({text})")


def test_new_node(mod):
    head = bumped(BASE, "nix-egress", "d" * 40)
    head["nodes"]["flake-utils"] = node("numtide", "flake-utils", "main", "f" * 40)
    code, text = run(mod, head)
    expect(code == 1, f"new_node: exit {code}, want 1 ({text})")
    expect("flake-utils" in text, f"new_node: does not name flake-utils ({text})")


def test_removed_node(mod):
    head = bumped(BASE, "nix-egress", "d" * 40)
    del head["nodes"]["nix-secrets"]
    code, text = run(mod, head)
    expect(code == 1, f"removed_node: exit {code}, want 1 ({text})")


def test_owner_not_kattakath(mod):
    base = copy.deepcopy(BASE)
    base["nodes"]["nix-egress"] = node("someone-else", "nix-egress", "stable", "a" * 40)
    head = bumped(base, "nix-egress", "d" * 40)
    code, text = run(mod, head, base_lock=base)
    expect(code == 1, f"owner_not_kattakath: exit {code}, want 1 ({text})")
    expect("owner" in text, f"owner_not_kattakath: no owner reason ({text})")


def test_ref_not_stable(mod):
    head = bumped(BASE, "nix-egress", "d" * 40)
    head["nodes"]["nix-egress"]["original"]["ref"] = "main"
    code, text = run(mod, head)
    expect(code == 1, f"ref_not_stable: exit {code}, want 1 ({text})")
    expect("stable" in text, f"ref_not_stable: no ref reason ({text})")


def test_locked_repo_swapped(mod):
    # original still says kattakath/nix-egress stable, but Nix fetches `locked`.
    head = bumped(BASE, "nix-egress", "d" * 40)
    head["nodes"]["nix-egress"]["locked"]["owner"] = "attacker"
    code, text = run(mod, head)
    expect(code == 1, f"locked_repo_swapped: exit {code}, want 1 ({text})")
    expect("locked" in text, f"locked_repo_swapped: no locked reason ({text})")
    head = bumped(BASE, "nix-egress", "d" * 40)
    head["nodes"]["nix-egress"]["locked"]["repo"] = "nix-other"
    code, text = run(mod, head)
    expect(code == 1, f"locked_repo_swapped: repo change exit {code}, want 1 ({text})")


def test_non_lock_file(mod):
    code, text = run(mod, bumped(BASE, "nix-egress", "d" * 40), {"flake.nix": "{ }\n"})
    expect(code == 1, f"non_lock_file: exit {code}, want 1 ({text})")
    expect("flake.nix" in text, f"non_lock_file: does not name flake.nix ({text})")


def test_no_change(mod):
    # flake.lock rewritten (one root input key added then dropped would be a change), same nodes:
    # the file differs only in formatting, so no node moved.
    with tempfile.TemporaryDirectory() as repo:
        git(repo, "init", "-q")
        base = commit(repo, {"flake.lock": json.dumps(BASE, indent=2)}, "base")
        head = commit(repo, {"flake.lock": json.dumps(BASE)}, "head")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            code = mod.main(["--repo", repo, "--base", base, "--head", head, "--input", "nix-egress"])
    text = buf.getvalue()
    expect(code == 1, f"no_change: exit {code}, want 1 ({text})")
    expect("does not change" in text, f"no_change: wrong reason ({text})")


def test_unknown_input(mod):
    code, text = run(mod, bumped(BASE, "nix-egress", "d" * 40), name="nix-missing")
    expect(code == 1, f"unknown_input: exit {code}, want 1 ({text})")


def main():
    mod = load()
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t(mod)
    for f in fails:
        print("FAIL", f)
    print(f"lego-bump-scope-test: {len(tests) - len({f.split(':')[0] for f in fails})}/{len(tests)} cases pass")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())

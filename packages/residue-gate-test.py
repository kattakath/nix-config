"""checks.<system>.residue-gate: the fleet residue gate reports retired identifiers.

Usage: python3 -I residue-gate-test.py [<residue-gate script or built bin>]

Without an argument it imports the sibling residue-gate.py. Every fixture is a git repo
built in a temp dir and cloned over file://, so no network is used. Seven cases, each
named after the plan's Task 7 Step 1 list.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "residue-gate.py")

GIT_ENV = dict(
    os.environ,
    GIT_CONFIG_GLOBAL=os.devnull,
    GIT_CONFIG_NOSYSTEM="1",
    GIT_AUTHOR_NAME="t",
    GIT_AUTHOR_EMAIL="t@example.invalid",
    GIT_COMMITTER_NAME="t",
    GIT_COMMITTER_EMAIL="t@example.invalid",
)

fails = []


def load():
    loader = importlib.machinery.SourceFileLoader("residue_gate", SCRIPT)
    spec = importlib.util.spec_from_loader("residue_gate", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, env=GIT_ENV, check=True, capture_output=True)


def make_repo(base, owner_repo, files):
    """Commit `files` (path -> text) to a fixture repo; return its directory."""
    d = os.path.join(base, owner_repo)
    os.makedirs(d)
    git(d, "init", "-q", "-b", "main")
    for path, text in files.items():
        full = os.path.join(d, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as f:
            f.write(text)
    git(d, "add", "-A")
    git(d, "commit", "-q", "-m", "fixture")
    return d


def run_main(mod, base, repos, retired_toml, extra=()):
    """Run main() against fixtures under `base`; return (exit code, stdout lines)."""
    manifest = os.path.join(base, "fleet-repos.txt")
    with open(manifest, "w") as f:
        f.write("# fixture manifest\n" + "".join(f"github.com/{r}\n" for r in repos))
    retire = os.path.join(base, "retire")
    os.makedirs(retire, exist_ok=True)
    with open(os.path.join(retire, "phase-x.toml"), "w") as f:
        f.write(retired_toml)
    argv = [
        "--manifest", manifest,
        "--retire-dir", retire,
        "--url-base", "file://" + os.path.join(base, "origin"),
        "--clone-root", os.path.join(base, "clones"),
        *extra,
    ]
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = mod.main(argv)
    return code, out.getvalue().splitlines()


ENTRY = """
[[retired]]
identifier = "torrentStack"
kind = "option"
replacement = "torrent-ops"
phase = "phase-x"
"""

ALLOW = ENTRY + """
[allow]
paths = ["docs/superpowers/**"]
"""


def origin(base, owner_repo, files):
    return make_repo(os.path.join(base, "origin"), owner_repo, files)


def test_living_doc_hit(mod):
    with tempfile.TemporaryDirectory() as base:
        origin(base, "o/a", {"README.md": "intro\nuses torrentStack here\n"})
        code, lines = run_main(mod, base, ["o/a"], ENTRY)
        expect(code == 1, f"living doc: exit {code}, want 1")
        want = "RESIDUE o/a:README.md:2 torrentStack (retired in phase-x, use torrent-ops)"
        expect(lines == [want], f"living doc: lines {lines}")


def test_comment_and_assertion_hit(mod):
    text = '# torrentStack was here\nassert x, {"message": "enable torrentStack"}\n'
    with tempfile.TemporaryDirectory() as base:
        origin(base, "o/a", {"m.nix": text})
        code, lines = run_main(mod, base, ["o/a"], ENTRY)
        expect(code == 1, f"comment/assertion: exit {code}, want 1")
        expect(
            [line.split(" ")[1] for line in lines] == ["o/a:m.nix:1", "o/a:m.nix:2"],
            f"comment/assertion: lines {lines}",
        )


def test_allowlisted_history(mod):
    path = "docs/superpowers/specs/2026-12-30-x.md"
    with tempfile.TemporaryDirectory() as base:
        origin(base, "o/a", {path: "torrentStack\n"})
        code, lines = run_main(mod, base, ["o/a"], ALLOW)
        expect(code == 0, f"allowlisted history: exit {code}, want 0 ({lines})")
        expect(lines == ["residue-gate: 1 repo(s), 0 hit(s)"], f"allowlisted history: {lines}")


def test_default_allow(mod):
    with tempfile.TemporaryDirectory() as base:
        origin(base, "o/a", {"docs/retire/phase-x.toml": "identifier = \"torrentStack\"\n",
                             "packages/residue-gate-test.py": "torrentStack\n"})
        code, lines = run_main(mod, base, ["o/a"], ENTRY)
        expect(code == 0, f"default allow: exit {code}, want 0 ({lines})")


def test_unreachable_repo(mod):
    with tempfile.TemporaryDirectory() as base:
        origin(base, "o/a", {"README.md": "clean\n"})
        code, lines = run_main(mod, base, ["o/a", "o/missing"], ENTRY)
        expect(code == 2, f"unreachable: exit {code}, want 2")
        expect(
            any(line.startswith("could not scan o/missing: ") for line in lines),
            f"unreachable: lines {lines}",
        )


def test_scans_origin_not_worktree(mod):
    with tempfile.TemporaryDirectory() as base:
        d = origin(base, "o/a", {"README.md": "clean\n"})
        with open(os.path.join(d, "dirty.md"), "w") as f:
            f.write("torrentStack\n")  # untracked: not on the default branch
        code, lines = run_main(mod, base, ["o/a"], ENTRY)
        expect(code == 0, f"origin not worktree: exit {code}, want 0 ({lines})")


def test_clean(mod):
    with tempfile.TemporaryDirectory() as base:
        origin(base, "o/a", {"README.md": "nothing retired\n"})
        origin(base, "o/b", {"x.txt": "fine\n"})
        code, lines = run_main(mod, base, ["o/a", "o/b"], ENTRY)
        expect(code == 0, f"clean: exit {code}, want 0")
        expect(lines == ["residue-gate: 2 repo(s), 0 hit(s)"], f"clean: {lines}")


def expect(cond, what):
    if not cond:
        fails.append(what)


def main():
    mod = load()
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        before = len(fails)
        t(mod)
        print(("ok   " if len(fails) == before else "FAIL ") + t.__name__)
    for f in fails:
        print("  " + f)
    print(f"residue-gate-test: {len(tests)} test(s), {len(fails)} failure(s)")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())

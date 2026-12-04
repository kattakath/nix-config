"""checks.<system>.unpushed-report-fixture: the built tool against throwaway repos.

  unpushed-report-test.py <git> <unpushed-report>

Builds, offline: a repo pushed to a local bare remote with one unpushed commit on main, an
upstream-less branch, a stash, a dirty file and an untracked file, a detached linked worktree
under .claude/worktrees with its own commit; a repo with NO remote; a repo whose remote path
does not exist. Asserts the JSON counts, that no message or file name leaks into the output,
and that every repo's refs, index, stash and config are byte-identical after the run.
"""

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from importlib.machinery import SourceFileLoader

GIT, TOOL = sys.argv[1], sys.argv[2]
fails = []


def sh(cwd, *args):
    subprocess.run([GIT, *args], cwd=cwd, check=True, capture_output=True)


def check(cond, msg):
    print(("ok   " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)


def fingerprint(repo):
    """Hash of everything a write would touch: refs, packed-refs, HEADs, index, logs, config."""
    h = hashlib.sha256()
    gitdir = os.path.join(repo, ".git")
    for base, _, files in sorted(os.walk(gitdir)):
        if "/objects" in base:
            continue
        for f in sorted(files):
            p = os.path.join(base, f)
            h.update(p.encode())
            h.update(open(p, "rb").read())
    return h.hexdigest()


tmp = tempfile.mkdtemp()
home = os.path.join(tmp, "home")
os.makedirs(home)
os.environ.update({
    "HOME": home, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t",
})
root = os.path.join(tmp, "Developer")
SECRET_MSG, SECRET_FILE = "msg-must-not-leak", "file-must-not-leak.txt"


def new_repo(rel):
    d = os.path.join(root, rel)
    os.makedirs(d)
    sh(d, "init", "-q", "-b", "main")
    sh(d, "commit", "-q", "--allow-empty", "-m", SECRET_MSG)
    return d


# a: pushed, then 1 ahead; branch `side` with 2 commits and no upstream; stash; dirty; worktree
bare = os.path.join(tmp, "remote-a.git")
sh(tmp, "init", "-q", "--bare", bare)
a = new_repo("forge/owner/a")
sh(a, "remote", "add", "origin", bare)
sh(a, "push", "-q", "-u", "origin", "main")
sh(a, "commit", "-q", "--allow-empty", "-m", SECRET_MSG)
sh(a, "branch", "side")
sh(a, "checkout", "-q", "side")
sh(a, "commit", "-q", "--allow-empty", "-m", SECRET_MSG)
sh(a, "checkout", "-q", "main")
with open(os.path.join(a, SECRET_FILE), "w") as f:
    f.write("x\n")
sh(a, "add", SECRET_FILE)
sh(a, "commit", "-q", "-m", SECRET_MSG)  # main is now 2 ahead
with open(os.path.join(a, SECRET_FILE), "w") as f:
    f.write("y\n")
sh(a, "stash", "-q")
with open(os.path.join(a, SECRET_FILE), "w") as f:
    f.write("z\n")  # 1 modified
with open(os.path.join(a, "untracked-" + SECRET_FILE), "w") as f:
    f.write("u\n")  # 1 untracked
with open(os.path.join(a, ".git", "info", "exclude"), "a") as f:
    f.write(".claude/worktrees/\n")  # as the fleet's repos ignore it; else `.claude/` is untracked
wt = os.path.join(a, ".claude", "worktrees", "w1")
sh(a, "worktree", "add", "-q", "--detach", wt, "origin/main")
# A distinct message: same parent + tree + message + second would be main's commit, same SHA.
sh(wt, "commit", "-q", "--allow-empty", "-m", SECRET_MSG + "-wt")  # 1 detached unpushed
# A slash-named worktree: its parent dir `feat` is NOT an orphan. `old` (files, no .git) is.
sh(a, "worktree", "add", "-q", "-b", "feat/x", os.path.join(a, ".claude", "worktrees", "feat", "x"), "main")
os.makedirs(os.path.join(a, ".claude", "worktrees", "old"))
with open(os.path.join(a, ".claude", "worktrees", "old", "leftover"), "w") as f:
    f.write("l\n")

b = new_repo("forge/owner/b")  # no remote at all
dot = new_repo("forge/owner/.dotrepo")  # a repo may be named `.github`; no remote either
c = new_repo("forge/owner/c")
sh(c, "remote", "add", "origin", os.path.join(tmp, "gone.git"))  # access lost

repos = [a, b, c, dot, wt]
before = {r: fingerprint(r) if os.path.isdir(os.path.join(r, ".git")) else None for r in repos}
run = subprocess.run([TOOL, "--root", root, "--json", "--timeout", "10"], capture_output=True, text=True)
check(run.returncode == 0, f"exit 0 (got {run.returncode}: {run.stderr.strip()[:200]})")
data = json.loads(run.stdout)
s = data["summary"]
text = subprocess.run([TOOL, "--root", root], capture_output=True, text=True).stdout

check(s["gitErrors"] == 0, f"no failed git read (got {s['gitErrors']})")
check(s["reposScanned"] == 4, f"4 repos scanned (got {s['reposScanned']})")
check(s["worktreesScanned"] == 6, f"6 worktrees scanned (got {s['worktreesScanned']})")
check(s["noRemote"] == ["forge/owner/.dotrepo", "forge/owner/b"], f"no-remote = .dotrepo, b (got {s['noRemote']})")
check(s["orphanWorktreeDirs"] == 1, f"1 orphan worktree dir, not the slash-name parent (got {s['orphanWorktreeDirs']})")
check(s["accessLost"] == ["forge/owner/c (origin)"], f"access lost = c (got {s['accessLost']})")
check(s["remoteAccess"].get("ok") == 1, f"a's remote ok (got {s['remoteAccess']})")
ra = next(r for r in data["repos"] if r["repo"] == "forge/owner/a")
br = {x["name"]: x for x in ra["branches"]}
check(br["main"]["unpushed"] == 2 and br["main"]["aheadOfUpstream"] == 2, f"main 2 unpushed, 2 ahead ({br['main']})")
check(br["side"]["unpushed"] == 2 and not br["side"]["hasUpstream"], f"side 2 unpushed, no upstream ({br['side']})")
check(ra["unpushedCommits"] == 3, f"a: 3 DISTINCT unpushed (main 2 + side 2 share 1) (got {ra['unpushedCommits']})")
check(s["unpushedCommits"] == 3 + 1 + 1 + 1, f"unpushed commits 6: a 3, b 1, c 1, .dotrepo 1 (got {s['unpushedCommits']})")
check(s["detachedUnpushedCommits"] == 1, f"detached unpushed 1 (got {s['detachedUnpushedCommits']}; {ra['worktrees']})")
check(s["stashes"] == 1, f"stashes 1 (got {s['stashes']})")
check(s["modifiedFiles"] == 1 and s["untrackedEntries"] == 1, f"1 modified + 1 untracked (got {s['modifiedFiles']}, {s['untrackedEntries']})")
check(s["dirtyWorktrees"] == 1, f"dirty worktrees 1 (got {s['dirtyWorktrees']})")
for out in (run.stdout, text):
    check(SECRET_MSG not in out and "must-not-leak" not in out, "no commit message or file name in the output")
    check(tmp not in out.replace(root, ""), "no remote URL or absolute path outside the root in the output")

# The classifier, on the stderr shapes real forges return (imported from the BUILT script).
loader = SourceFileLoader("unpushed_report", TOOL)
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("unpushed_report", loader))
loader.exec_module(mod)
for err, want in [
    ("remote: Repository not found.\nfatal: repository 'https://x/y' not found", "not-found-or-no-access"),
    ("fatal: unable to access 'https://x/': The requested URL returned error: 403", "not-found-or-no-access"),
    ("fatal: unable to access 'https://x/': The requested URL returned error: 404", "not-found-or-no-access"),
    ("git@x: Permission denied (publickey).\nfatal: Could not read from remote repository.", "not-found-or-no-access"),
    ("fatal: could not read Username for 'https://x': terminal prompts disabled", "not-found-or-no-access"),
    ("ssh: Could not resolve hostname x: nodename nor servname provided", "network"),
    ("fatal: unable to access 'https://x/': Could not resolve host: x", "network"),
    ("ssh: connect to host x port 22: Operation timed out", "network"),
    ("something else entirely", "error"),
]:
    got = mod.classify(err)
    check(got == want, f"classify -> {want} (got {got}) for {err.splitlines()[0][:50]}")

after = {r: fingerprint(r) if os.path.isdir(os.path.join(r, ".git")) else None for r in repos}
check(before == after, "refs, index, stash and config byte-identical after the run")
print(f"unpushed-report-fixture: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)

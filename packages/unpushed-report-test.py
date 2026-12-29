"""checks.<system>.unpushed-report-fixture: the built tool against throwaway repos.

  unpushed-report-test.py <git> <unpushed-report>

Builds, offline: a repo pushed to a local bare remote with one unpushed commit on main, an
upstream-less branch, a stash, a dirty file and an untracked file, a detached linked worktree
under .claude/worktrees with its own commit; a repo with NO remote; a repo whose remote path
does not exist. Asserts the JSON counts, that no message or file name leaks into the output,
and that every repo's refs, index, stash and config are byte-identical after the run.
RPO, under a second root: a 48 h unpushed branch and stash are stale, a young one is not,
exempt entries (a branch, `stash`, a bare repo line) count apart, an absent exempt file
exempts nothing, and a dangling one reads `unreadable`.
"""

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time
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

# ---- RPO: ages, stale and exempt, under a SECOND root so the counts above stay as they are.
# Backdated by GIT_COMMITTER_DATE per call: the age is the committer date (%ct).
root = os.path.join(tmp, "Developer-rpo")
OLD = "@%d +0000" % (time.time() - 48 * 3600)


def sh_at(cwd, date, *args):
    subprocess.run([GIT, *args], cwd=cwd, check=True, capture_output=True,
                   env={**os.environ, "GIT_COMMITTER_DATE": date, "GIT_AUTHOR_DATE": date})


def stash_at(d, date):
    with open(os.path.join(d, "f"), "a") as f:
        f.write("x\n")
    sh_at(d, date, "stash", "-q")


def pushed_repo(rel):
    d = os.path.join(root, rel)
    os.makedirs(d)
    sh(d, "init", "-q", "-b", "main")
    with open(os.path.join(d, "f"), "w") as f:
        f.write("0\n")
    sh(d, "add", "f")
    sh(d, "commit", "-q", "-m", SECRET_MSG)
    remote = os.path.join(tmp, rel.replace("/", "-") + ".git")
    sh(tmp, "init", "-q", "--bare", remote)
    sh(d, "remote", "add", "origin", remote)
    sh(d, "push", "-q", "-u", "origin", "main")
    return d


old = pushed_repo("forge/owner/old")  # main 48 h unpushed: STALE; `keep` 48 h: exempt; stash 48 h: STALE
sh_at(old, OLD, "commit", "-q", "--allow-empty", "-m", SECRET_MSG)
sh(old, "branch", "keep")
sh(old, "checkout", "-q", "keep")
sh_at(old, OLD, "commit", "-q", "--allow-empty", "-m", SECRET_MSG + "-keep")
sh(old, "checkout", "-q", "main")
stash_at(old, OLD)
young = os.path.join(root, "forge/owner/young")  # no remote, all of it made now: young, not stale
os.makedirs(young)
sh(young, "init", "-q", "-b", "main")
with open(os.path.join(young, "f"), "w") as f:
    f.write("0\n")
sh(young, "add", "f")
sh(young, "commit", "-q", "-m", SECRET_MSG)
stash_at(young, "@%d +0000" % time.time())
whole = os.path.join(root, "forge/owner/whole")  # 48 h, no remote, exempt by a bare repo line
os.makedirs(whole)
sh(whole, "init", "-q", "-b", "main")
with open(os.path.join(whole, "f"), "w") as f:
    f.write("0\n")
sh(whole, "add", "f")
sh_at(whole, OLD, "commit", "-q", "-m", SECRET_MSG)
stash_at(whole, OLD)
stashy = pushed_repo("forge/owner/stashy")  # pushed; one 48 h stash, exempt by `<repo> stash`
stash_at(stashy, OLD)

AGO = time.time() - 48 * 3600


def edit_at(d, name, when):
    with open(os.path.join(d, name), "a") as f:
        f.write("edit\n")
    os.utime(os.path.join(d, name), (when, when))


dirtyold = pushed_repo("forge/owner/dirtyold")  # pushed; a change uncommitted for 48 h: STALE dirty
edit_at(dirtyold, "f", AGO)
dirtyok = pushed_repo("forge/owner/dirtyok")  # the same, exempt by `<repo> dirty`
edit_at(dirtyok, "f", AGO)
dirtynew = pushed_repo("forge/owner/dirtynew")  # a change made now: not stale
edit_at(dirtynew, "f", time.time())
lonely = os.path.join(root, "forge/owner/lonely")  # NO remote, no commit, a 48 h untracked file
os.makedirs(lonely)
sh(lonely, "init", "-q", "-b", "main")
edit_at(lonely, "notes", AGO)

exempt = os.path.join(tmp, "exempt.txt")
with open(exempt, "w") as f:
    f.write("# comment line\n\nforge/owner/old keep   # trailing comment\nforge/owner/whole\n"
            "forge/owner/stashy stash\nforge/owner/gone main\nforge/owner/dirtyok dirty\n")
rpo_repos = [old, young, whole, stashy]
before.update({r: fingerprint(r) for r in rpo_repos})
repos += rpo_repos


def rpo_run(*extra):
    r = subprocess.run([TOOL, "--root", root, "--json", "--no-remote-check", *extra], capture_output=True, text=True)
    check(r.returncode == 0, f"rpo run exit 0 (got {r.returncode}: {r.stderr.strip()[:200]})")
    return json.loads(r.stdout)


d = rpo_run("--exempt-file", exempt)
rpo = d["rpo"]
by = {r["repo"]: r for r in d["repos"]}
ob = {b["name"]: b for b in by["forge/owner/old"]["branches"]}
check(rpo["exemptFile"] == "ok" and rpo["exemptEntries"] == 5, f"exempt file read, 5 repos listed ({rpo})")
check(rpo["staleDirtyWorktrees"] == 2, f"stale dirty = dirtyold + lonely; dirtyok exempt, dirtynew young ({rpo})")
check(rpo["staleNoRemoteRepos"] == 1, f"stale no-remote = lonely; young is young, whole is exempt ({rpo})")
check(by["forge/owner/dirtynew"]["worktrees"][0]["dirty"]["oldestChangeAgeHours"] < 1, "dirtynew: its age is now")
check(ob["main"]["stale"] and not ob["main"]["exempt"] and ob["main"]["oldestUnpushedAgeHours"] >= 47,
      f"old main: 48 h unpushed -> STALE ({ob['main']})")
check(ob["keep"]["exempt"] and not ob["keep"]["stale"], f"old keep: exempt, not stale ({ob['keep']})")
check(by["forge/owner/old"]["staleStashes"] == 1 and not by["forge/owner/old"]["stashesExempt"],
      f"old stash: 48 h -> STALE ({by['forge/owner/old']['stashAgesHours']})")
yb = by["forge/owner/young"]["branches"][0]
check(not yb["stale"] and yb["oldestUnpushedAgeHours"] < 1, f"young main: not stale ({yb})")
check(by["forge/owner/young"]["staleStashes"] == 0, "young stash: not stale")
check(by["forge/owner/whole"]["branches"][0]["exempt"] and by["forge/owner/whole"]["stashesExempt"],
      "whole: a bare repo line exempts its branch and its stash")
check(by["forge/owner/stashy"]["stashesExempt"], "stashy: `<repo> stash` exempts its stash")
check((rpo["staleItems"], rpo["staleBranches"], rpo["staleStashes"]) == (2, 1, 1),
      f"stale = old main + old stash (got {rpo['staleItems']}, {rpo['staleBranches']}, {rpo['staleStashes']})")
check(rpo["exemptItems"] == 4, f"exempt = old keep, whole main, whole stash, stashy stash (got {rpo['exemptItems']})")
check(rpo["exemptUnmatched"] == 1, f"one exempt entry matches nothing (got {rpo['exemptUnmatched']})")
check(all(k not in json.dumps(d) for k in ("oldestUnpushedAt", "stashTimes", "oldestChangeAt")),
      "no raw epoch in the output")
check("notes" not in json.dumps(d), "no file name in the output")
txt = subprocess.run([TOOL, "--root", root, "--no-remote-check", "--exempt-file", exempt],
                     capture_output=True, text=True).stdout
check("older than 24 h (RPO)" in txt and " STALE" in txt and " EXEMPT" in txt, "text output: the RPO line and verdicts")
check(SECRET_MSG not in txt + json.dumps(d), "no commit message in the RPO output")

a = rpo_run("--exempt-file", os.path.join(tmp, "absent.txt"))["rpo"]
check(a["exemptFile"] == "absent" and a["staleItems"] == 6 and a["exemptItems"] == 0,
      f"absent exempt file: nothing exempt, all 6 old items stale ({a})")
check((a["staleDirtyWorktrees"], a["staleNoRemoteRepos"]) == (3, 2),
      f"absent exempt file: dirtyok joins the stale dirty, whole the stale no-remote ({a})")
dangling = os.path.join(tmp, "dangling.txt")
os.symlink(os.path.join(tmp, "no-such-target"), dangling)
u = rpo_run("--exempt-file", dangling)["rpo"]
check(u["exemptFile"] == "unreadable", f"a dangling symlink is UNREADABLE, never absent ({u['exemptFile']})")
e = subprocess.run([TOOL, "--root", root, "--json", "--no-remote-check"], capture_output=True, text=True,
                   env={**os.environ, "UNPUSHED_REPORT_EXEMPT": exempt})
check(json.loads(e.stdout)["rpo"]["exemptItems"] == 4, "UNPUSHED_REPORT_EXEMPT names the exempt file")

after = {r: fingerprint(r) if os.path.isdir(os.path.join(r, ".git")) else None for r in repos}
check(before == after, "refs, index, stash and config byte-identical after the run")
print(f"unpushed-report-fixture: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)

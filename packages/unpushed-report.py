"""unpushed-report: what under ~/Developer exists only on this disk.

Operator rule: "not pushed = doesn't exist". This reports, per git repo under
<root>/<forge>/<owner>/<repo> and every worktree git knows for it, the work a
lost disk would take with it. NAMES AND COUNTS ONLY: repo paths relative to
<root>, branch and remote names, numbers. Never a URL (it can carry a token),
never a commit message, never a file name, never git's stderr.

READ-ONLY by construction: every git call goes through git(), which pins
--no-optional-locks (so `status` never rewrites the index under a peer
session), and the only network call is ls-remote. The argv allowlist below is
enforced at run time; checks.<system>.unpushed-report-read-only scans this
file for any other subcommand.

RPO (recovery point objective, the operator's ~one day): an ITEM is a local
branch with commits on no remote, or a stash. Its age is that of its OLDEST
such commit (committer date, so a rebase resets it), or the stash's own date.
An item older than --stale-hours (default: the RPO in modules/_lib/unpushed-rpo.nix,
filled in at build time) is STALE, unless the exempt file lists
it; exempt items are counted apart and never stale. Exempt file, read at run
time from outside the repo (UNPUSHED_REPORT_EXEMPT, else
$XDG_CONFIG_HOME/nix-config/recovery-rpo-exempt.txt), one entry per line:
  <repo path under the root> [<branch> | stash | dirty]     # a bare repo exempts all of it
Absent = nothing exempt. Present but unreadable (a dangling Drive symlink)
is an error in the summary, never "nothing exempt".

Two more RPO counts, apart from staleItems (the cloud-storage plan's Step 4): a DIRTY
WORKTREE is stale when its oldest uncommitted change (file mtime) is past --stale-hours
(staleDirtyWorktrees; exempt with `dirty`), and a repo with NO REMOTE is stale when any
of its work is (staleNoRemoteRepos; only a bare entry exempts it).
"""

import argparse
import json
import os
import signal
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

STASH_KEY = "stash"  # the exempt-file keyword for a repo's stashes
DIRTY_KEY = "dirty"  # ... and for its uncommitted changes (every worktree of it)

GIT = "@git@"

# Every subcommand this tool may run. A call outside it raises before git runs.
ALLOWED = {
    "rev-parse",
    "for-each-ref",
    "rev-list",
    "status",
    "remote",
    "config",
    "ls-remote",
    "worktree",
    "reflog",
}

NO_ACCESS = (
    "repository not found",
    "not found",
    "does not appear to be a git repository",
    "does not exist",
    "permission denied",
    "authentication failed",
    "could not read username",
    "could not read password",
    "terminal prompts disabled",
    "access denied",
    "403",
    "404",
    "host key verification failed",
    "invalid username or password",
)
NETWORK = (
    "could not resolve host",
    "could not resolve hostname",
    "timed out",
    "connection refused",
    "network is unreachable",
    "no route to host",
    "connection reset",
    "operation timed out",
    "failed to connect",
    "connection closed by remote host",
)


def git(repo, *args, timeout=60, env=None):
    sub = args[0]
    if sub not in ALLOWED:
        raise RuntimeError(f"unpushed-report: git {sub} is not on the read-only allowlist")
    if sub == "worktree" and args[1:2] != ("list",):
        raise RuntimeError("unpushed-report: only `git worktree list` is allowed")
    if sub == "reflog" and args[1:2] != ("show",):
        raise RuntimeError("unpushed-report: only `git reflog show` is allowed")
    if sub == "remote" and len(args) > 1:
        raise RuntimeError("unpushed-report: only a bare `git remote` is allowed")
    if sub == "config" and args[1:2] not in (("--get",), ("--get-regexp",)):
        raise RuntimeError("unpushed-report: only `git config --get` is allowed")
    argv = [GIT, "--no-optional-locks", "-C", repo, *args]
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout, env=env, check=False)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(argv, 124, "", "")  # one slow repo must not end the scan


ERRORS = []  # one entry per failed git read: a count of 0 must never hide a failure


def out(repo, *args):
    r = git(repo, *args)
    if r.returncode != 0:
        ERRORS.append(args[0])
        return ""
    return r.stdout


SKIP_DIRS = {"node_modules", ".venv", ".direnv", ".git"}


def is_git_dir(path):
    return os.path.exists(os.path.join(path, ".git"))


def discover(root, depth):
    """Every repo up to `depth` levels below root (forge/owner/repo is 3; GitLab subgroups and
    loose folders go deeper). Never descends into a repo, so vendored checkouts inside one are
    out of scope. Dot-dirs are skipped at the top level only: a repo may be named `.github`."""
    found = []

    def walk(d, level):
        if level and is_git_dir(d):
            found.append(d)
            return
        if level == depth:
            return
        try:
            entries = sorted(os.scandir(d), key=lambda e: e.name)
        except OSError:
            return
        for e in entries:
            if not e.is_dir(follow_symlinks=False) or e.name in SKIP_DIRS:
                continue
            if level == 0 and e.name.startswith("."):
                continue
            walk(e.path, level + 1)

    walk(root, 0)
    return found


def rel(root, path):
    home = os.path.expanduser("~")
    if path == root or path.startswith(root + os.sep):
        return os.path.relpath(path, root)
    if path.startswith(home + os.sep):
        return "~/" + os.path.relpath(path, home)
    return path


def common_dir(repo):
    d = out(repo, "rev-parse", "--path-format=absolute", "--git-common-dir").strip()
    return os.path.realpath(d) if d else None


def worktrees(repo):
    """[(path, detached, prunable)] for every worktree of repo, main first."""
    res, cur = [], None
    for line in out(repo, "worktree", "list", "--porcelain").splitlines():
        if line.startswith("worktree "):
            cur = {"path": line[len("worktree "):], "detached": False, "prunable": False, "bare": False}
            res.append(cur)
        elif cur is not None and line == "detached":
            cur["detached"] = True
        elif cur is not None and line.startswith("prunable"):
            cur["prunable"] = True
        elif cur is not None and line == "bare":
            cur["bare"] = True
    return res


def dirty(path):
    r = git(path, "status", "--porcelain=v1", "-z", "--untracked-files=normal")
    if r.returncode != 0:
        ERRORS.append("status")  # a failed status must not read as clean
        return None
    modified = untracked = 0
    oldest = None
    entries = r.stdout.split("\0")
    i = 0
    while i < len(entries):
        e = entries[i]
        if not e:
            i += 1
            continue
        if e.startswith("??"):
            untracked += 1
        else:
            modified += 1
            if e[0] in "RC":
                i += 1  # a rename/copy carries its source path as the next entry
        # The entry's mtime dates the change (a deleted path has none and is skipped);
        # the path itself is never kept.
        try:
            m = os.lstat(os.path.join(path, e[3:].rstrip("/"))).st_mtime
            oldest = m if oldest is None else min(oldest, m)
        except OSError:
            pass
        i += 1
    return {"modified": modified, "untracked": untracked, "oldestChangeAt": oldest}


def branches(repo):
    """Per local branch: commits not on ANY remote-tracking ref, and ahead of its upstream."""
    fmt = "%(refname)%00%(upstream)%00%(upstream:track)"
    res = []
    for line in out(repo, "for-each-ref", f"--format={fmt}", "refs/heads").splitlines():
        ref, upstream, track = (line.split("\0") + ["", ""])[:3]
        name = ref[len("refs/heads/"):]
        not_on_remote = int(out(repo, "rev-list", "--count", ref, "--not", "--remotes").strip() or 0)
        # A local-branch upstream (refs/heads/...) or a gone one is no upstream at all.
        ahead = None
        if upstream.startswith("refs/remotes/") and "gone" not in track:
            ahead = int(out(repo, "rev-list", "--count", f"{upstream}..{ref}").strip() or 0)
        res.append({"name": name, "unpushed": not_on_remote, "aheadOfUpstream": ahead,
                    "hasUpstream": ahead is not None,
                    "oldestUnpushedAt": oldest_unpushed(repo, ref) if not_on_remote else None})
    return res


def oldest_unpushed(repo, ref):
    """Committer epoch of the OLDEST commit of ref on no remote-tracking ref (None if unread)."""
    stamps = out(repo, "rev-list", "--no-commit-header", "--format=%ct", ref, "--not", "--remotes").split()
    return min((int(x) for x in stamps if x.isdigit()), default=None)


def detached_unpushed(path):
    """Commits at a detached HEAD that no local branch and no remote-tracking ref holds."""
    n = out(path, "rev-list", "--count", "HEAD", "--not", "--branches", "--remotes").strip()
    return int(n or 0)


def stash_times(repo):
    """One committer epoch per stash entry, newest first (a stash's commit is made when stashed)."""
    if git(repo, "rev-parse", "-q", "--verify", "refs/stash").returncode != 0:
        return []
    return [int(x) for x in out(repo, "reflog", "show", "--format=%ct", "refs/stash").split() if x.isdigit()]


def classify(stderr):
    s = stderr.lower()
    if any(k in s for k in NETWORK):
        return "network"
    if any(k in s for k in NO_ACCESS):
        return "not-found-or-no-access"
    return "error"


def probe_remote(repo, remote, timeout):
    """ok | empty | not-found-or-no-access | network | error. ls-remote ONLY."""
    ssh = git(repo, "config", "--get", "core.sshCommand").stdout.strip() or "ssh"  # exit 1 = unset
    env = dict(os.environ)
    env.update({
        "LC_ALL": "C",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_ASKPASS": "/usr/bin/false",
        "SSH_ASKPASS": "/usr/bin/false",
        "GCM_INTERACTIVE": "never",
        "GIT_SSH_COMMAND": f"{ssh} -o BatchMode=yes -o ConnectTimeout={max(1, timeout // 2)}",
    })
    argv = [GIT, "--no-optional-locks", "-C", repo, "ls-remote", "--exit-code", "-q", remote]
    # Own process group so a timeout also kills ssh and any credential helper below git.
    p = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
                         env=env, start_new_session=True)
    try:
        _, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        p.communicate()
        return "network"
    if p.returncode == 0:
        return "ok"
    if p.returncode == 2:
        return "empty"  # reachable, but holds no refs at all
    return classify(err or "")


def scan_repo(root, path, args):
    cdir = common_dir(path)
    remotes = out(path, "remote").split()
    wts = []
    for w in worktrees(path):
        if w["bare"]:
            continue
        entry = {"path": rel(root, w["path"]), "detached": w["detached"]}
        if w["prunable"] or not os.path.isdir(w["path"]):
            entry["missing"] = True
            wts.append(entry)
            continue
        entry["dirty"] = dirty(w["path"])
        if w["detached"]:
            entry["detachedUnpushed"] = detached_unpushed(w["path"])
        wts.append(entry)
    # Worktree dirs under .claude/worktrees that git no longer lists: orphans. A dir that is
    # an ANCESTOR of a listed worktree (a slash-named worktree, `feat/x`) is not one.
    listed = {os.path.realpath(w["path"]) for w in worktrees(path)}
    orphans = []
    wt_root = os.path.join(path, ".claude", "worktrees")
    if os.path.isdir(wt_root):
        for e in sorted(os.scandir(wt_root), key=lambda e: e.name):
            p = os.path.realpath(e.path)
            if not e.is_dir(follow_symlinks=False) or p in listed:
                continue
            if any(x.startswith(p + os.sep) for x in listed):
                continue
            orphans.append(rel(root, e.path))
    br = branches(path)
    stashed = stash_times(path)
    return {
        "stashTimes": stashed,
        "repo": rel(root, path),
        "commonDir": cdir,
        "remotes": [{"name": r, "access": None} for r in remotes],
        "branches": br,
        # Distinct commits across ALL local branches; the per-branch counts overlap.
        "unpushedCommits": int(out(path, "rev-list", "--count", "--branches", "--not", "--remotes").strip() or 0) if br else 0,
        "stashes": len(stashed),
        "worktrees": wts,
        "orphanWorktreeDirs": orphans,
    }


def default_exempt_path():
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return os.environ.get("UNPUSHED_REPORT_EXEMPT") or os.path.join(base, "nix-config", "recovery-rpo-exempt.txt")


def load_exempt(path):
    """({repo: set of branch names / STASH_KEY, or None = the whole repo}, status).

    status: absent (no file, no dangling link: nothing exempt) | ok | unreadable. A dangling
    symlink or a read error is `unreadable`, never an empty list: under launchd a Drive
    link that does not resolve would otherwise turn every exempt item stale."""
    if not os.path.lexists(path):
        return {}, "absent"
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except (OSError, UnicodeDecodeError):
        return {}, "unreadable"
    entries = {}
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split(None, 1)
        repo = os.path.normpath(parts[0])
        if len(parts) == 1:
            entries[repo] = None
        elif entries.get(repo, set()) is not None:
            entries.setdefault(repo, set()).add(parts[1].strip())
    return entries, "ok"


def is_exempt(entries, repo, key):
    if repo not in entries:
        return False
    keys = entries[repo]
    return keys is None or key in keys


def hours(now, epoch):
    return None if epoch is None else round(max(0, now - epoch) / 3600, 1)


def apply_rpo(repos, entries, status, now, stale_hours):
    """Ages in hours on every unpushed branch and stash, and the stale / exempt verdicts.

    Raw epochs are dropped from the output: hours only. An item whose age could not be read
    is neither stale nor young; it is already a gitErrors count."""
    rpo = {"staleHours": stale_hours, "exemptFile": status, "exemptEntries": len(entries),
           "staleItems": 0, "staleBranches": 0, "staleStashes": 0, "exemptItems": 0,
           "exemptUnmatched": 0, "staleDirtyWorktrees": 0, "staleNoRemoteRepos": 0}
    matched = set()
    for r in repos:
        # Dirty worktrees, by their OLDEST uncommitted change (file mtime). Counted apart
        # from staleItems: a different kind of loss (never committed), its own alert.
        stale_dirty = 0
        for w in r["worktrees"]:
            d = w.get("dirty")
            if not d:
                continue
            epoch = d.pop("oldestChangeAt", None)
            if not (d["modified"] or d["untracked"]):
                continue
            d["oldestChangeAgeHours"] = hours(now, epoch)
            if is_exempt(entries, r["repo"], DIRTY_KEY):
                matched.add((r["repo"], DIRTY_KEY))
                continue
            if d["oldestChangeAgeHours"] is not None and d["oldestChangeAgeHours"] >= stale_hours:
                stale_dirty += 1
        rpo["staleDirtyWorktrees"] += stale_dirty
        r["staleDirtyWorktrees"] = stale_dirty
        for b in r["branches"]:
            epoch = b.pop("oldestUnpushedAt", None)
            if not b["unpushed"]:
                continue
            b["oldestUnpushedAgeHours"] = hours(now, epoch)
            b["exempt"] = is_exempt(entries, r["repo"], b["name"])
            b["stale"] = (not b["exempt"] and b["oldestUnpushedAgeHours"] is not None
                          and b["oldestUnpushedAgeHours"] >= stale_hours)
            if b["exempt"]:
                rpo["exemptItems"] += 1
                matched.add((r["repo"], b["name"]))
            elif b["stale"]:
                rpo["staleItems"] += 1
                rpo["staleBranches"] += 1
        ages = [hours(now, t) for t in r.pop("stashTimes", [])]
        r["stashAgesHours"] = ages
        r["stashesExempt"] = bool(ages) and is_exempt(entries, r["repo"], STASH_KEY)
        r["staleStashes"] = 0
        if r["stashesExempt"]:
            rpo["exemptItems"] += len(ages)
            matched.add((r["repo"], STASH_KEY))
        else:
            r["staleStashes"] = sum(1 for a in ages if a >= stale_hours)
            rpo["staleItems"] += r["staleStashes"]
            rpo["staleStashes"] += r["staleStashes"]
        # A repo with NO remote is wholly on this disk: stale when any of its work (a
        # branch, a stash, an uncommitted change) is past the RPO. Only a bare (whole-repo)
        # exempt entry takes it out; its items are still counted above as usual.
        if not r["remotes"] and entries.get(r["repo"], set()) is not None:
            if (any(b.get("stale") for b in r["branches"]) or r["staleStashes"] or stale_dirty):
                rpo["staleNoRemoteRepos"] += 1
    for repo, keys in entries.items():
        if keys is None:
            rpo["exemptUnmatched"] += 0 if any(m[0] == repo for m in matched) else 1
        else:
            rpo["exemptUnmatched"] += sum(1 for k in keys if (repo, k) not in matched)
    return rpo


def summarize(repos, remote_checked):
    s = {
        "reposScanned": len(repos),
        "worktreesScanned": sum(len(r["worktrees"]) for r in repos),
        "noRemote": [r["repo"] for r in repos if not r["remotes"]],
        "reposWithUnpushedBranches": 0,
        "unpushedBranches": 0,
        "unpushedCommits": 0,
        "branchesWithoutUpstream": 0,
        "detachedUnpushedCommits": 0,
        "reposWithStashes": 0,
        "stashes": 0,
        "dirtyWorktrees": 0,
        "modifiedFiles": 0,
        "untrackedEntries": 0,
        "missingWorktrees": 0,
        "orphanWorktreeDirs": sum(len(r["orphanWorktreeDirs"]) for r in repos),
        "remotes": 0,
        "remotesChecked": 0,
        "remoteAccess": {},
        "accessLost": [],
        "remoteCheck": remote_checked,
        "gitErrors": len(ERRORS),
    }
    for r in repos:
        ub = [b for b in r["branches"] if b["unpushed"]]
        if ub:
            s["reposWithUnpushedBranches"] += 1
        s["unpushedBranches"] += len(ub)
        s["unpushedCommits"] += r["unpushedCommits"]
        s["branchesWithoutUpstream"] += sum(1 for b in r["branches"] if not b["hasUpstream"])
        if r["stashes"]:
            s["reposWithStashes"] += 1
            s["stashes"] += r["stashes"]
        for w in r["worktrees"]:
            if w.get("missing"):
                s["missingWorktrees"] += 1
                continue
            d = w.get("dirty") or {"modified": 0, "untracked": 0}
            if d["modified"] or d["untracked"]:
                s["dirtyWorktrees"] += 1
            s["modifiedFiles"] += d["modified"]
            s["untrackedEntries"] += d["untracked"]
            s["detachedUnpushedCommits"] += w.get("detachedUnpushed", 0)
        for rm in r["remotes"]:
            s["remotes"] += 1
            if rm["access"] is None:
                continue
            s["remotesChecked"] += 1
            s["remoteAccess"][rm["access"]] = s["remoteAccess"].get(rm["access"], 0) + 1
            if rm["access"] == "not-found-or-no-access":
                s["accessLost"].append(f"{r['repo']} ({rm['name']})")
    return s


def print_text(repos, s, rpo):
    def line(label, n, extra=""):
        print(f"  {label:<34} {n}{extra}")

    print("unpushed-report: not pushed = doesn't exist")
    print("SUMMARY")
    line("repos scanned", s["reposScanned"], f"  ({s['worktreesScanned']} worktrees)")
    line("repos with NO remote", len(s["noRemote"]))
    line("repos with unpushed branches", s["reposWithUnpushedBranches"],
         f"  ({s['unpushedBranches']} branches, {s['unpushedCommits']} distinct commits)")
    line("branches without an upstream", s["branchesWithoutUpstream"])
    line("detached-HEAD unpushed commits", s["detachedUnpushedCommits"])
    line("stashes", s["stashes"], f"  (in {s['reposWithStashes']} repos)")
    line(f"older than {rpo['staleHours']:g} h (RPO)", rpo["staleItems"],
         f"  ({rpo['staleBranches']} branches, {rpo['staleStashes']} stashes; {rpo['exemptItems']} exempt)")
    if rpo["exemptFile"] == "unreadable":
        line("exempt file UNREADABLE", "nothing treated as exempt")
    elif rpo["exemptUnmatched"]:
        line("exempt entries matching nothing", rpo["exemptUnmatched"])
    line("dirty worktrees", s["dirtyWorktrees"],
         f"  ({s['modifiedFiles']} modified, {s['untrackedEntries']} untracked;"
         f" {rpo['staleDirtyWorktrees']} older than the RPO)")
    line("no-remote repos older than the RPO", rpo["staleNoRemoteRepos"])
    line("missing / orphan worktrees", f"{s['missingWorktrees']} / {s['orphanWorktreeDirs']}")
    if s["remoteCheck"]:
        acc = ", ".join(f"{k} {v}" for k, v in sorted(s["remoteAccess"].items())) or "none"
        line("remotes checked", f"{s['remotesChecked']} of {s['remotes']}", f"  ({acc})")
    else:
        line("remotes checked", f"0 of {s['remotes']}", "  (--no-remote-check)")
    if s["gitErrors"]:
        line("FAILED git reads (counts may be low)", s["gitErrors"])
    for name in s["noRemote"]:
        print(f"NO-REMOTE   {name}")
    for name in s["accessLost"]:
        print(f"ACCESS-LOST {name}")
    for r in repos:
        rows = []
        for b in r["branches"]:
            if b["unpushed"]:
                up = "no upstream" if not b["hasUpstream"] else f"{b['aheadOfUpstream']} ahead of upstream"
                rows.append(f"branch {b['name']}: {b['unpushed']} unpushed ({up}), oldest "
                            f"{b['oldestUnpushedAgeHours']} h{verdict(b['stale'], b['exempt'])}")
        if r["stashes"]:
            rows.append(f"stashes: {r['stashes']}, oldest {max(r['stashAgesHours'], default=None)} h"
                        f"{verdict(r['staleStashes'] > 0, r['stashesExempt'])}")
        for w in r["worktrees"]:
            if w.get("missing"):
                rows.append(f"worktree {w['path']}: MISSING (prunable)")
                continue
            d = w.get("dirty") or {"modified": 0, "untracked": 0}
            if d["modified"] or d["untracked"]:
                rows.append(f"worktree {w['path']}: {d['modified']} modified, {d['untracked']} untracked")
            if w.get("detachedUnpushed"):
                rows.append(f"worktree {w['path']}: detached HEAD, {w['detachedUnpushed']} unpushed")
        for o in r["orphanWorktreeDirs"]:
            rows.append(f"orphan worktree dir {o}")
        for rm in r["remotes"]:
            if rm["access"] not in (None, "ok", "empty"):
                rows.append(f"remote {rm['name']}: {rm['access']}")
        if rows:
            print(f"== {r['repo']}")
            for x in rows:
                print(f"   {x}")
    print("NOTE: unpushed = not on any LOCAL remote-tracking ref; nothing is fetched, so a branch "
          "deleted on the server still reads as pushed.")


def verdict(stale, exempt):
    return " EXEMPT" if exempt else (" STALE" if stale else "")


def main():
    ap = argparse.ArgumentParser(
        prog="unpushed-report",
        description="Read-only: repos under ~/Developer with no remote, unpushed commits, stashes, "
                    "dirty worktrees and remotes that refuse access. Names and counts only.")
    ap.add_argument("--root", default=os.environ.get("UNPUSHED_REPORT_ROOT", os.path.expanduser("~/Developer")))
    ap.add_argument("--depth", type=int, default=6, help="max levels below root to look for repos (default 6)")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    ap.add_argument("--no-remote-check", action="store_true", help="skip the ls-remote access probe (offline)")
    ap.add_argument("--timeout", type=int, default=20, help="seconds per remote probe (default 20)")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--stale-hours", type=float, default=float("@staleHours@"),
                    help="an unpushed branch or stash older than this is stale (default %(default)g, the RPO)")
    ap.add_argument("--exempt-file", default=default_exempt_path(),
                    help="exempt list (default $UNPUSHED_REPORT_EXEMPT, else "
                         "$XDG_CONFIG_HOME/nix-config/recovery-rpo-exempt.txt); absent = nothing exempt")
    args = ap.parse_args()
    root = os.path.realpath(args.root)
    paths = discover(root, args.depth)

    with ThreadPoolExecutor(max_workers=args.jobs) as ex:
        repos = list(ex.map(lambda p: scan_repo(root, p, args), paths))

    # A repo cloned twice shares nothing; a linked worktree checked out at depth 3 shares the
    # common dir, so its refs, stashes and remotes are counted once, under the first path.
    seen, uniq = set(), []
    for r in repos:
        if r["commonDir"] and r["commonDir"] in seen:
            continue
        seen.add(r["commonDir"])
        uniq.append(r)
    repos = uniq

    if not args.no_remote_check:
        jobs = [(r, rm) for r in repos for rm in r["remotes"]]
        with ThreadPoolExecutor(max_workers=args.jobs) as ex:
            results = list(ex.map(
                lambda j: probe_remote(os.path.join(root, j[0]["repo"]), j[1]["name"], args.timeout), jobs))
        for (r, rm), res in zip(jobs, results):
            rm["access"] = res

    for r in repos:
        r.pop("commonDir", None)
    entries, status = load_exempt(args.exempt_file)
    rpo = apply_rpo(repos, entries, status, time.time(), args.stale_hours)
    s = summarize(repos, not args.no_remote_check)
    if args.json:
        json.dump({"root": "~/" + os.path.relpath(root, os.path.expanduser("~")), "summary": s, "rpo": rpo,
                   "repos": repos}, sys.stdout, indent=2)
        print()
    else:
        print_text(repos, s, rpo)


if __name__ == "__main__":
    main()

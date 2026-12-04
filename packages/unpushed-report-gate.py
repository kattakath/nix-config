"""checks.<system>.unpushed-report-read-only: no write-capable git call in the tool.

The patterns live HERE, outside the scanned files, so the list cannot trip on itself.
They match git subcommands as QUOTED argv tokens, not words: the tool's own vocabulary
("unpushed", "push" in help text) must not trip it, a real `"push"` argv element must.

  unpushed-report-gate.py --self-test       every BAD line below must be flagged, once
  unpushed-report-gate.py FILE...           the shipped files must be clean
"""

import re
import sys

Q = r"""["']"""
FORBIDDEN = [
    # git subcommands that write refs, the index, the worktree, objects or config
    Q + r"(fetch|push|pull|gc|prune|reset|checkout|switch|restore|clean|rm|mv|add|stash|merge|"
    r"rebase|commit|cherry-pick|revert|am|apply|update-ref|update-index|symbolic-ref|branch|tag|"
    r"notes|replace|repack|maintenance|filter-branch|filter-repo|init|clone|submodule|lfs|"
    r"remote-https|pack-refs|reflog-expire)" + Q,
    Q + r"worktree" + Q + r"\s*,\s*" + Q + r"(add|remove|prune|move|lock|unlock|repair)" + Q,
    Q + r"remote" + Q + r"\s*,\s*" + Q + r"(add|remove|rm|rename|set-url|set-head|set-branches|prune|update)" + Q,
    Q + r"reflog" + Q + r"\s*,\s*" + Q + r"(expire|delete|drop)" + Q,
    Q + r"config" + Q + r"\s*,\s*" + Q + r"(?!--get)",
    r"--prune\b",
    # filesystem writes and string-to-shell paths
    r"\bos\.(remove|unlink|rmdir|rename|replace|system|exec\w*|spawn\w*)\b",
    r"\bshutil\.", r"rmtree", r"shell\s*=\s*True", r"\bopen\([^)]*[\"'][wax]",
]

# One line per form; each must be flagged exactly once by --self-test.
BAD = r"""git(repo, "fetch", "origin")
git(repo, "push")
[GIT, "-C", repo, "gc", "--auto"]
git(repo, "prune")
git(repo, 'reset', '--hard')
git(repo, "checkout", "main")
git(repo, "stash")
git(repo, "stash")  # STASH_KEY = "stash"
git(repo, "clean", "-fdx")
git(repo, "rm", "x")
git(repo, "branch", "-D", "x")
git(repo, "update-ref", "-d", "refs/heads/x")
git(repo, "worktree", "remove", "x")
git(repo, "remote", "set-url", "origin", "x")
git(repo, "reflog", "expire", "--all")
git(repo, "config", "user.name", "x")
git(repo, "for-each-ref", "--prune")
os.remove(p)
shutil.rmtree(p)
subprocess.run(cmd, shell=True)
open(p, "w")"""


# Exact code lines (comment stripped) that are data, not argv: the exempt file's keyword
# for a repo's stashes. Whole-line equality, so a git call on such a line still trips.
DATA_LINES = {'STASH_KEY = "stash"'}


def hits(line):
    if line.split("#", 1)[0].strip() in DATA_LINES:
        return []
    return [rx for rx in FORBIDDEN if re.search(rx, line)]


def main():
    if sys.argv[1:] == ["--self-test"]:
        lines = BAD.splitlines()
        missed = [ln for ln in lines if not hits(ln)]
        for ln in missed:
            print(f"self-test: NOT flagged: {ln}")
        print(f"unpushed-report-gate self-test: {len(lines) - len(missed)}/{len(lines)} forbidden forms flagged")
        sys.exit(1 if missed else 0)
    bad = 0
    for path in sys.argv[1:]:
        for n, line in enumerate(open(path, encoding="utf-8"), 1):
            for rx in hits(line):
                print(f"{path.split('-', 1)[-1]}:{n}: forbidden /{rx}/: {line.strip()}")
                bad += 1
            # Every argv that execs git must pin --no-optional-locks (status would rewrite the index).
            if "[GIT," in line and "--no-optional-locks" not in line:
                print(f"{path.split('-', 1)[-1]}:{n}: git argv without --no-optional-locks")
                bad += 1
    print(f"unpushed-report-read-only: {bad} forbidden call(s)")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

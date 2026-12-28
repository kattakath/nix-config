#!/usr/bin/env bash
# git-tidy against a local bare repo standing in for a non-GitHub remote (no network, no gh).
# Usage: git-tidy-test.sh <path-to-built-git-tidy>
#
# Cases: (1) a non-GitHub remote: no gh/gh-poi call, merged branches deleted by refs, an
# unmerged one kept; (2) the default branch held by another worktree: no switch, the run
# still cleans up; (3) --dry-run changes no branch and moves no ref; (4) a GitHub remote;
# (5) a rebase-landed worktree is swept by patch equivalence.
set -uo pipefail
T="$1"
pass=0
fail=0
S=$(mktemp -d)
trap 'rm -rf "$S"' EXIT
export HOME="$S/home" GIT_CONFIG_NOSYSTEM=1 GIT_TIDY_IDLE_HOURS=0
mkdir -p "$HOME"
git config --global user.name t
git config --global user.email t@t
git config --global init.defaultBranch main
git config --global advice.detachedHead false

ok() {
  if [ "$1" = "$2" ]; then
    printf '  ok    %s\n' "$3"
    pass=$((pass + 1))
  else
    printf '  FAIL  want=%s got=%s  %s\n' "$1" "$2" "$3"
    fail=$((fail + 1))
  fi
}
has() { git -C "$1" rev-parse --verify --quiet "refs/heads/$2" >/dev/null && echo yes || echo no; }

# A fresh remote + clone: main with one commit; `merged` merged into main on the remote;
# `open` with a commit main does not have. The clone is left on `merged`.
setup() {
  local d="$S/$1"
  git init -q --bare "$d/remote.git"
  git clone -q "$d/remote.git" "$d/seed" 2>/dev/null
  (
    cd "$d/seed" || exit 1
    git commit -q --allow-empty -m init
    git push -q origin main
  )
  git clone -q "$d/remote.git" "$d/clone"
  (
    cd "$d/clone" || exit 1
    git switch -q -c merged
    git commit -q --allow-empty -m merged-work
    git push -q origin merged
    git switch -q -c squash main
    echo s1 >s && git add s && git commit -q -m s1
    echo s2 >>s && git commit -q -am s2
    git push -q -u origin squash
    git switch -q -c open main
    # Real content: git-trim counts a branch whose every patch is already on main as merged
    # (patch equivalence; operator's choice 2026-12-21), so an empty commit would not be
    # "unmerged" to it.
    echo o >o && git add o && git commit -q -m open-work
    git switch -q merged
  )
  (
    cd "$d/seed" || exit 1
    git fetch -q origin
    git merge -q --ff-only origin/merged
    git merge -q --squash origin/squash >/dev/null && git commit -q -m "squash of squash"
    git push -q origin main
  )
}

echo "== a non-GitHub remote: refs only, no gh =="
setup a
out=$(cd "$S/a/clone" && "$T" 2>&1)
ok 0 "$?" "exits 0 (no gh / gh-poi call on a non-GitHub remote)"
ok main "$(git -C "$S/a/clone" branch --show-current)" "switched to the default branch"
ok "$(git -C "$S/a/clone" rev-parse origin/main)" "$(git -C "$S/a/clone" rev-parse main)" "main fast-forwarded to origin/main"
ok no "$(has "$S/a/clone" merged)" "a branch merged into main is deleted"
ok no "$(has "$S/a/clone" squash)" "a squash-merged branch is deleted"
ok yes "$(has "$S/a/clone" open)" "an unmerged branch is kept"
ok "main merged squash" "$(git -C "$S/a/remote.git" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' ' | sed 's/ $//')" "the remote's branches are untouched"
case "$out" in *gh-poi* | *"gh repo"*) ok none called "gh-poi named in the output" ;; *) ok none none "gh-poi not named in the output" ;; esac

echo "== the default branch held by another worktree: no switch =="
setup b
git -C "$S/b/clone" switch -q main
git -C "$S/b/clone" worktree add -q "$S/b/wt" -b side origin/main
before=$(git -C "$S/b/clone" rev-parse HEAD)
outb=$(cd "$S/b/wt" && "$T" 2>&1)
ok 0 "$?" "exits 0 although main is checked out elsewhere"
[ "$(has "$S/b/clone" merged)" = no ] || printf '%s\n' "$outb" | sed 's/^/        | /'
ok side "$(git -C "$S/b/wt" branch --show-current)" "the running worktree stays on its branch"
ok main "$(git -C "$S/b/clone" branch --show-current)" "the holding worktree is still on main"
ok "$before" "$(git -C "$S/b/clone" rev-parse HEAD)" "the holding worktree's main ref is untouched (no ref move under it)"
ok no "$(has "$S/b/clone" merged)" "the merged branch is still deleted"
ok no "$(has "$S/b/clone" squash)" "the squash-merged branch is still deleted"
ok yes "$(has "$S/b/clone" open)" "the unmerged branch is kept"

echo "== --dry-run changes no branch and moves no ref =="
setup c
refs_c() { git -C "$S/c/clone" for-each-ref --format='%(refname) %(objectname)' | sort; }
# The clone's origin/main is STALE here (the seed pushed after it cloned), so a fetch in the
# dry run would move it: the ref snapshot catches one.
refs_before=$(refs_c)
(cd "$S/c/clone" && "$T" --dry-run >/dev/null 2>&1)
ok 0 "$?" "dry run exits 0"
ok "$refs_before" "$(refs_c)" "dry run moves no ref, remote-tracking ones included (no fetch)"
ok merged "$(git -C "$S/c/clone" branch --show-current)" "dry run does not switch"
ok yes "$(has "$S/c/clone" merged)" "dry run deletes nothing"
ok yes "$(has "$S/c/clone" squash)" "dry run keeps the squash-merged branch too"

echo "== a GitHub remote: gh-poi runs, AND direct-push merges are cleaned =="
# A github.com URL that git rewrites (insteadOf) onto the local bare repo: GitHub-shaped to
# git-tidy, no network. The check builds git-tidy with a stub gh-poi that logs its calls to
# $GH_POI_LOG and deletes nothing, so any deletion here comes from the direct-push pass.
setup d
git -C "$S/d/clone" remote set-url origin https://github.com/example/repo.git
git config --global url."$S/d/remote.git".insteadOf https://github.com/example/repo.git
export GH_POI_LOG="$S/d/gh-poi.log"
(cd "$S/d/clone" && "$T" >/dev/null 2>&1)
ok 0 "$?" "exits 0 on a GitHub-shaped remote"
ok 1 "$(grep -c '' "$GH_POI_LOG" 2>/dev/null || echo 0)" "gh-poi runs once for a GitHub remote"
ok no "$(has "$S/d/clone" merged)" "a branch merged by DIRECT PUSH (no PR) is deleted"
ok no "$(has "$S/d/clone" squash)" "a squash-merged branch is deleted"
ok yes "$(has "$S/d/clone" open)" "an unmerged branch is kept"
git config --global --unset url."$S/d/remote.git".insteadOf

echo "== a REBASE-landed worktree (ci-land's shape) is swept by patch equivalence =="
# The worktree's branch carries one commit that landed on main as a different commit with the
# same patch (a rebase onto a newer main), so it is not an ancestor of origin/main.
setup e
git -C "$S/e/clone" worktree add -q "$S/e/wt" -b rebased origin/main
(cd "$S/e/wt" && echo r >r && git add r && git commit -q -m rebased-work)
(
  cd "$S/e/seed" || exit 1
  git fetch -q origin
  git merge -q --ff-only origin/main
  echo other >other && git add other && git commit -q -m newer-main
  git cherry-pick -q "$(git -C "$S/e/wt" rev-parse HEAD)" >/dev/null 2>&1 \
    || { git -C "$S/e/wt" format-patch -1 --stdout HEAD | git am -q; }
  git push -q origin main
)
(cd "$S/e/clone" && "$T" >/dev/null 2>&1)
ok 0 "$?" "exits 0 with a rebase-landed worktree"
ok no "$([ -d "$S/e/wt" ] && echo yes || echo no)" "the rebase-landed worktree is removed"
ok no "$(has "$S/e/clone" rebased)" "its branch is deleted (patch on main, not an ancestor)"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]

#!/usr/bin/env bash
# asb-base-gate-test.sh <asb-base-gate>: run the BUILT gate against local bare "GitHub"
# repos shaped like the clones W1 retired (2026-12-30). checks.<system>.asb-base-gate-fixture.
set -euo pipefail
gate=${1:?usage: asb-base-gate-test.sh <asb-base-gate>}
T=$(mktemp -d)
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git config --global init.defaultBranch main
git config --global advice.detachedHead false
BOT='1+asb[bot]@users.noreply.github.com'
op() { GIT_AUTHOR_NAME=op GIT_AUTHOR_EMAIL=op@example.invalid GIT_COMMITTER_NAME=op GIT_COMMITTER_EMAIL=op@example.invalid git "$@"; }
bot() { GIT_AUTHOR_NAME='asb[bot]' GIT_AUTHOR_EMAIL="$BOT" GIT_COMMITTER_NAME='asb[bot]' GIT_COMMITTER_EMAIL="$BOT" git "$@"; }
fail=0
expect() { # name want-exit dir
  local got=0
  "$gate" "$3" "$BOT" 2>"$T/err" || got=$?
  if [ "$got" = "$2" ]; then echo "ok   $1 (exit $got)"; else
    echo "FAIL $1: want exit $2, got $got"; sed 's/^/     /' "$T/err"; fail=1; fi
}
# upstream <name>: a bare "GitHub" repo with 3 operator commits on main.
upstream() {
  git init -q --bare "$T/$1.git"
  git init -q "$T/$1.seed"
  for i in 1 2 3; do op -C "$T/$1.seed" commit -q --allow-empty -m "up $i"; done
  git -C "$T/$1.seed" push -q "$T/$1.git" main
}

# 1. work/skills shape: non-bot commits on local main that upstream never had.
upstream a
git clone -q "$T/a.git" "$T/a"
# Thousands of them, as in the real clone: a long list must still exit 65, not SIGPIPE's 141.
for i in $(seq 1 3000); do printf 'commit refs/heads/main\ncommitter op <op@example.invalid> %s +0000\ndata 1\nx\n\n' "$i"; done |
  (cd "$T/a" && git fast-import --quiet --force && git reset -q --hard main)
expect "refuses stale local commits (work/skills shape)" 65 "$T/a"

# 2. work/nix-config shape: upstream history REWRITTEN after the clone; the clone's own
#    origin/main (and a since-deleted branch) still name the old history.
upstream b
git -C "$T/b.seed" push -q "$T/b.git" main:feat
git clone -q "$T/b.git" "$T/b"
git -C "$T/b.seed" checkout -q --orphan new
op -C "$T/b.seed" commit -q --allow-empty -m rewritten
git -C "$T/b.seed" push -q --force "$T/b.git" new:main
git -C "$T/b.seed" push -q "$T/b.git" :feat
git -C "$T/b" merge-base --is-ancestor HEAD origin/main # precondition: the clone's own ref says "nothing stale"
expect "refuses a clone whose tracking ref predates a rewrite (work/nix-config shape)" 65 "$T/b"
if git -C "$T/b" rev-parse -q --verify refs/remotes/origin/feat >/dev/null; then
  echo "FAIL the force-fetch did not prune the deleted origin/feat"; fail=1
else echo "ok   the force-fetch pruned the deleted origin/feat"; fi

# 3. A resumed job: its own bot commits ahead of origin/main on a work branch.
upstream c
git clone -q "$T/c.git" "$T/c"
git -C "$T/c" checkout -q -b job
bot -C "$T/c" commit -q --allow-empty -m "job 1"
bot -C "$T/c" commit -q --allow-empty -m "job 2"
printf '#!/bin/sh\ntouch "%s/hook-ran"\n' "$T" >"$T/c/.git/hooks/reference-transaction"
chmod +x "$T/c/.git/hooks/reference-transaction"
git -C "$T/c" config core.fsmonitor "$T/c/.git/hooks/reference-transaction"
expect "passes a resumed job with its own bot commits ahead" 0 "$T/c"
if [ -e "$T/hook-ran" ]; then echo "FAIL a hook the worker planted ran on the host"; fail=1; else
  echo "ok   a hook or fsmonitor the worker planted never runs on the host"; fi
rm -f "$T/c/.git/hooks/reference-transaction"

# 4. A release tag on a commit off main that upstream also has (design-system shape).
upstream d
git -C "$T/d.seed" checkout -q -b rel
op -C "$T/d.seed" commit -q --allow-empty -m "release"
git -C "$T/d.seed" tag v1
git -C "$T/d.seed" push -q "$T/d.git" v1
git clone -q "$T/d.git" "$T/d"
git -C "$T/d" rev-parse -q --verify refs/tags/v1 >/dev/null # precondition: the clone holds the tag
expect "passes a non-bot release tag upstream also has" 0 "$T/d"

# 5. A local tag left on rewritten history is stale history too.
git -C "$T/c" tag old "$(git -C "$T/c" rev-parse main)"
op -C "$T/c.seed" commit -q --amend --allow-empty -m "up 3 rewritten"
git -C "$T/c.seed" push -q --force "$T/c.git" main
git -C "$T/c" checkout -q job
expect "refuses a local tag left on rewritten history" 65 "$T/c"

# 6. A failed fetch is FATAL, never an FYI.
git -C "$T/a" remote set-url origin "$T/missing.git"
expect "refuses when the fetch fails" 75 "$T/a"

[ "$fail" = 0 ] && echo "asb-base-gate: all cases passed"
exit "$fail"

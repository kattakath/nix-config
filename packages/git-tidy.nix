# `git-tidy` — return a checkout to its default branch, fast-forwarded, with every
# local branch whose GitHub PR has MERGED deleted (and its clean, inactive worktree).
#
# The branch half is OFF-THE-SHELF: `gh-poi` (nixpkgs, seachicken/gh-poi) asks GitHub
# for each branch's PR state, so it deletes SQUASH-merged branches — which
# `git branch -d`, `--merged` and `--contains` all report as unmerged — and never a
# branch with no merged PR. It also removes a merged branch's linked worktree when
# that worktree is clean and not current. This wrapper adds only what gh-poi does
# not do: refuse a dirty tree, switch to the default branch, fast-forward it.
#
# Why a wrapper, with `set -e`: the hand-typed one-liner it replaced ran its branch sweep
# after a `;`, so a failed clean-tree guard did not stop it (2026-10-30). Here every step
# is fatal.
#
# Fast-forward ONLY: if the default branch has diverged (a history rewrite upstream,
# or local commits), it stops and says so rather than resetting anything.
#
# Off GitHub, gh-poi cannot ask a forge, so the branch half falls back to refs: a local
# branch merged into the remote default branch goes with `branch -d` (squash merges stay).
# When another worktree holds the default branch, it neither switches nor moves that ref.
# Both are pinned by checks.git-tidy (packages/git-tidy-test.sh).
#
# Usage: git-tidy [gh-poi flags]   e.g. `git-tidy --dry-run`, `git-tidy --state closed`
#
# `--dry-run` is dry for the WHOLE run, not just gh-poi: it reports the switch and
# fast-forward it would make and changes no branch. `git fetch --prune` still runs —
# the report would be stale without it.
# gh-poi takes its GitHub auth from the `gh` on PATH (programs.gh).
#
# Direct-push LANDED worktrees are swept too (global CLAUDE.md § Landing): gh-poi keys on a
# merged PR, and a direct push has none, so it listed every landed worktree as "not deleted"
# (measured 2026-12-04). The sweep's guards are in the script, beside the loop.
{
  writeShellApplication,
  git,
  gh-poi,
  coreutils,
  gawk,
  gnused,
  gnugrep,
  lsof,
}:
writeShellApplication {
  name = "git-tidy";
  runtimeInputs = [
    git
    gh-poi
    coreutils # GNU `stat -c %Y`; BSD stat spells it -f %m
    gawk
    gnused
    gnugrep
    lsof
  ];
  text = ''
    if [ -n "$(git status --porcelain)" ]; then
      echo "git-tidy: working tree is DIRTY — commit, stash or ignore first" >&2
      git status --short >&2
      exit 1
    fi

    git fetch --prune
    if ! def=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD); then
      git remote set-head origin --auto >/dev/null
      def=$(git symbolic-ref --short refs/remotes/origin/HEAD)
    fi
    branch=''${def#origin/}

    dry=0
    for a in "$@"; do [ "$a" = --dry-run ] && dry=1; done

    # Another worktree holding the default branch: `git switch` refuses (exit 128), and moving
    # the ref under that worktree would desync its index. So neither: report it and go on.
    top=$(git rev-parse --show-toplevel)
    holder=$(git worktree list --porcelain | awk -v b="refs/heads/$branch" -v t="$top" \
      '/^worktree /{p=substr($0,10)} $0=="branch " b && p!=t {print p}')

    if [ -n "$holder" ]; then
      echo "git-tidy: $branch is checked out in $holder — not switching to it or moving it"
    elif [ "$dry" = 1 ]; then
      cur=$(git branch --show-current)
      [ "$cur" = "$branch" ] || echo "git-tidy (dry run): would switch ''${cur:-detached HEAD} -> $branch"
      if ! git rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
        echo "git-tidy (dry run): would create $branch from $def"
      elif [ "$(git rev-parse "$branch")" = "$(git rev-parse "$def")" ]; then
        echo "git-tidy (dry run): $branch is up to date with $def"
      elif git merge-base --is-ancestor "$branch" "$def"; then
        echo "git-tidy (dry run): would fast-forward $branch to $def"
      else
        echo "git-tidy (dry run): $branch has DIVERGED from $def — a real run stops here" >&2
      fi
    else
      git switch "$branch"
      if ! git merge --ff-only "$def"; then
        echo "git-tidy: $branch has DIVERGED from $def — not resetting it; resolve by hand" >&2
        exit 1
      fi
    fi

    # gh-poi asks GitHub for PR state, so it runs only for a GitHub origin. Elsewhere the
    # branch half is refs only: every local branch merged into the remote default branch goes
    # with `branch -d` (never -D, so git refuses an unmerged or checked-out one). That misses
    # squash merges, which only a forge's PR state can see.
    case "$(git remote get-url origin)" in
      *github.com[:/]*) gh-poi "$@" ;;
      *)
        cur=$(git branch --show-current)
        git for-each-ref --merged "$def" --format='%(refname:short)' refs/heads | while read -r b; do
          [ "$b" != "$branch" ] && [ "$b" != "$cur" ] || continue
          if [ "$dry" = 1 ]; then echo "git-tidy (dry run): would delete merged branch $b"; continue; fi
          # `branch -d` checks against the upstream, else HEAD, and HEAD may be a stale branch
          # (the held-default case). Pointing the upstream at the default branch makes git's
          # own merge check the one this loop selected on; -d still refuses anything unmerged.
          { git branch -q --set-upstream-to="$def" "$b" && git branch -d "$b"; } || echo "git-tidy: kept $b" >&2
        done
        ;;
    esac
    [ "$dry" = 1 ] || git worktree prune

    # LANDED worktrees: a direct push has no PR, so gh-poi never sees its branch. A linked
    # worktree goes when its branch has 0 commits not on the default branch, its tree is
    # clean, no process has its cwd inside, and its HEAD reflog has been idle for
    # GIT_TIDY_IDLE_HOURS (24): an agent between landings is also 0-ahead and clean, and an
    # agent's cwd is often elsewhere, so idleness is the guard. Read before `git status`,
    # which refreshes the index and so touches the admin dir. `branch -d`, never -D.
    min=$(( ''${GIT_TIDY_IDLE_HOURS:-24} * 3600 )); now=$(date +%s)
    cwds=$(lsof -w -d cwd -Fn </dev/null 2>/dev/null | sed -n 's/^n//p' || true)
    git worktree list --porcelain | awk '/^worktree /{p=substr($0,10)} /^branch refs\/heads\//{print p "\t" substr($0,19)}' \
      | while IFS=$'\t' read -r wt br; do
        [ "$wt" != "$top" ] && [ "$br" != "$branch" ] || continue
        [ "$(git rev-list --count "$def..$br")" = 0 ] || continue
        adm=$(git -C "$wt" rev-parse --absolute-git-dir)
        last=$(stat -c %Y "$adm/logs/HEAD" 2>/dev/null || stat -c %Y "$adm/HEAD")
        [ $(( now - last )) -ge "$min" ] || continue
        [ -z "$(git -C "$wt" status --porcelain)" ] || continue
        # A here-string, not a pipe: under pipefail, grep -q closing early SIGPIPEs printf.
        if grep -q -x -F -e "$wt" <<<"$cwds" || grep -q -F -e "$wt/" <<<"$cwds"; then continue; fi
        if [ "$dry" = 1 ]; then echo "git-tidy (dry run): would remove landed worktree $wt ($br)"; continue; fi
        { git worktree remove "$wt" && git branch -d "$br"; } || echo "git-tidy: kept $wt ($br)" >&2
      done

    git branch -vv
    git worktree list
  '';
}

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
# git-trim then runs on every remote, GitHub included. It finds merged AND squash-merged
# branches from refs alone, so a direct-pushed branch (no PR) goes too (flags and trade-off:
# beside the call).
# When another worktree holds the default branch, it neither switches nor moves that ref.
# Both are pinned by checks.git-tidy (packages/git-tidy-test.sh).
#
# Usage: git-tidy [gh-poi flags]   e.g. `git-tidy --dry-run`, `git-tidy --state closed`
#
# `--dry-run` is dry for the WHOLE run, not just gh-poi: it reports the switch and
# fast-forward it would make and moves NO ref, so it skips the fetch and reports against
# the last one (beside the fetch).
# gh-poi takes its GitHub auth from the `gh` on PATH (programs.gh).
#
# Direct-push LANDED worktrees are swept too (global CLAUDE.md § Landing): gh-poi keys on a
# merged PR, and a direct push has none, so it listed every landed worktree as "not deleted"
# (measured 2026-12-04). The sweep's guards are in the script, beside the loop.
{
  writeShellApplication,
  git,
  gh-poi,
  git-trim,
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
    git-trim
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

    dry=0
    for a in "$@"; do [ "$a" = --dry-run ] && dry=1; done

    # A dry run moves no ref, remote-tracking ones included: `fetch --prune` deleted 1,081
    # local refs/remotes/origin/pull/* during a "dry run" (2026-12-28). It reports against
    # the last fetch instead, and says so.
    if [ "$dry" = 1 ]; then
      echo "git-tidy (dry run): no fetch; reporting against the last fetch of origin"
    else
      git fetch --prune
    fi
    if ! def=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD); then
      [ "$dry" = 1 ] && { echo "git-tidy (dry run): origin/HEAD unset; a real run sets it" >&2; exit 1; }
      git remote set-head origin --auto >/dev/null
      def=$(git symbolic-ref --short refs/remotes/origin/HEAD)
    fi
    branch=''${def#origin/}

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

    # gh-poi asks GitHub for PR state, so it runs only for a GitHub origin. git-trim (nixpkgs,
    # foriequal0/git-trim) then runs on EVERY remote: it finds merged and SQUASH-merged branches
    # from refs alone. On GitHub that covers what gh-poi cannot see, a branch landed by DIRECT
    # PUSH (ci-land), which has no PR (a fleet repo kept 4 such branches; measured 2026-12-21).
    # git-trim's flags are load-bearing, measured 2026-12-21 against a local bare remote:
    #   -d merged-local,local  local branches only. The DEFAULT `merged:origin` also deleted
    #                          the remote's merged branches.
    #   --no-detach            without it, it detached the worktree it ran in and deleted
    #                          that worktree's branch.
    #   --no-update            the fetch above already ran.
    # "Merged" here is PATCH equivalence (as in `git cherry`): a branch whose every patch is
    # already on the default branch is deleted even when it is not reachable from it. That is
    # what finds squash merges; the operator accepted it on 2026-12-21. It loses no content,
    # only the branch's own commit messages.
    # Rejected: git-delete-merged-branches, which needs interactive per-repo setup and exits 1
    # without a TTY, even with its keys supplied through GIT_CONFIG_COUNT. Rejected too:
    # git-gone (pinned nixpkgs a349d4b3ce42), which keys on a deleted upstream, not on
    # merged content, so it would prune an unmerged branch whose remote was removed.
    # The URL as configured, not `git remote get-url`, which expands insteadOf rewrites.
    case "$(git config --get remote.origin.url)" in
      *github.com[:/]*) gh-poi "$@" ;;
    esac
    trim=(--no-confirm --no-update --no-detach -d "merged-local,local")
    [ "$dry" = 1 ] && trim+=(--dry-run)
    git-trim "''${trim[@]}"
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
        # Landed = reachable from the default branch, OR every own commit's patch is already
        # on it (`git cherry`: no `+` line). ci-land REBASES before it pushes, so a landed
        # branch is often not an ancestor (two fork worktrees, 2026-12-28). A branch from
        # before a history rewrite matches neither (its shared history's content changed),
        # so it stays for a human. Patch-landed branches need -D: `branch -d` checks ancestry.
        del=-d
        if [ "$(git rev-list --count "$def..$br")" != 0 ]; then
          [ -z "$(git cherry "$def" "$br" | grep '^+' || true)" ] || continue
          del=-D
        fi
        adm=$(git -C "$wt" rev-parse --absolute-git-dir)
        last=$(stat -c %Y "$adm/logs/HEAD" 2>/dev/null || stat -c %Y "$adm/HEAD")
        [ $(( now - last )) -ge "$min" ] || continue
        [ -z "$(git -C "$wt" status --porcelain)" ] || continue
        # A here-string, not a pipe: under pipefail, grep -q closing early SIGPIPEs printf.
        if grep -q -x -F -e "$wt" <<<"$cwds" || grep -q -F -e "$wt/" <<<"$cwds"; then continue; fi
        if [ "$dry" = 1 ]; then echo "git-tidy (dry run): would remove landed worktree $wt ($br)"; continue; fi
        { git worktree remove "$wt" && git branch "$del" "$br"; } || echo "git-tidy: kept $wt ($br)" >&2
      done

    git branch -vv
    git worktree list
  '';
}

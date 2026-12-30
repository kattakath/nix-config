# asb-base-gate <checkout> <bot-email>: the asb-<name> launcher's pre-exec gate.
#
# 1. FORCE-FETCH origin, pruning: refs/remotes/origin/* then mirror GitHub exactly, so a
#    tracking ref left over from before a history rewrite cannot stand in for upstream.
#    Remote tags go to refs/asb/origin-tags/*, outside origin/* (whose prune would fight
#    them). Local refs/tags are never touched, so a stale local tag is still SEEN below. A failed fetch is FATAL (exit 75): the
#    alternative is a session on a base nobody checked.
# 2. REFUSE (exit 65) when any commit reachable from a local branch, a local tag or HEAD,
#    and from neither origin/<default> nor a remote tag, was authored by anyone but
#    <bot-email>. A sandbox session commits only as the bot, so a non-bot commit GitHub
#    does not have is history from somewhere else: a pre-rewrite clone (W1, 2026-12-30:
#    231 such commits in work/skills, 2,280 in work/nix-config).
#
# NOT a security boundary: a bypass-mode session can set its own author, and nothing here
# stops it. It catches STALE HISTORY before a branch carries it to a public repo.
# A resumed job whose base was rewritten upstream recovers with
#   git rebase --onto origin/<default> <old-base> <branch>
# which replays only its own (bot) commits onto the new history.
set -euo pipefail

dir=${1:?usage: asb-base-gate <checkout> <bot-email>}
bot=${2:?usage: asb-base-gate <checkout> <bot-email>}
# The checkout's .git/config belongs to a bypass-mode session, and this runs on the HOST:
# deny it every key that names a program (hooks, fsmonitor, ssh command, credential
# helpers) and every transport that can exec one. Command-line -c beats repo config.
g() {
  git -C "$dir" -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.sshCommand=false \
    -c credential.helper= -c protocol.ssh.allow=never -c protocol.ext.allow=never "$@"
}

if ! g fetch --quiet --force --prune --no-tags origin \
  '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/asb/origin-tags/*'; then
  echo "asb-base-gate: REFUSED: fetching origin failed in $dir; not launching on an unchecked base" >&2
  exit 75
fi

def=$(g symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
if [ -z "$def" ]; then
  g remote set-head origin --auto >/dev/null 2>&1 || true
  def=$(g symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)
fi
def=${def#origin/}
if [ -z "$def" ] || ! g rev-parse --quiet --verify "refs/remotes/origin/$def^{commit}" >/dev/null; then
  echo "asb-base-gate: REFUSED: cannot resolve origin's default branch in $dir" >&2
  exit 75
fi

# HEAD only when it resolves: a fresh `git init` has none.
heads=(--branches --tags)
g rev-parse --quiet --verify 'HEAD^{commit}' >/dev/null && heads+=(HEAD)

foreign=$(g log --format='%H %ae' "${heads[@]}" --not "refs/remotes/origin/$def" \
  --glob='refs/asb/origin-tags/*' | awk -v b="$bot" '$2 != b { print $1 }')
if [ -n "$foreign" ]; then
  # Here-strings, never `printf | head`: under pipefail, head closing the pipe on a long
  # list SIGPIPEs printf and the gate exits 141 instead of 65 (measured: 2,257 commits).
  n=$(grep -c . <<<"$foreign")
  {
    echo "asb-base-gate: REFUSED: $n commit(s) in $dir are on no origin/$def or remote tag and were not authored by the sandbox bot:"
    sed -n '1,5s/^/  /p' <<<"$foreign"
    [ "$n" -le 5 ] || echo "  … and $((n - 5)) more"
    echo "This clone carries history GitHub does not have (e.g. from before a history rewrite)."
    echo "Retire it: move $dir aside and relaunch (a fresh clone is made). A job of its own"
    echo "bot commits on a rewritten base: git rebase --onto origin/$def <old-base> <branch>."
  } >&2
  exit 65
fi

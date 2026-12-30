# asb-host run [claude args]: the asb-<name> launcher's host side (W4, Route B, operator's
# pick 2026-12-30). The worker cannot push: it holds a READ-ONLY App token and egress allows
# only fetches. The HOST pushes for it, after it exits, behind the fleet's leak gates.
#
# Why here and not GitHub: custom-pattern push protection needs GitHub Secret Protection,
# which a Free org or a user account cannot have (measured 2026-12-30: both owners on
# "free"; docs: "You must be on a GitHub Team or GitHub Enterprise plan"). A PR CI job runs
# after the push is already public. Upstream agent-sandbox has no user exit hook (its
# cleanup.py is launch.sh's own EXIT trap), so the step lives in this wrapper.
#
# Environment (set by modules/home/agent-sandbox.nix; tests override the GitHub side):
#   ASB_NAME ASB_INNER ASB_DIR ASB_REPO ASB_BOT ASB_BRANCH ASB_STATE  required
#   ASB_BRANCH      the GitHub branch to push: asb/<job id> (W2 finds the PR with
#                   `gh pr list --head asb/<job id>`); ending in / it is a prefix for the
#                   local branch name (the plain form: asb/interactive/<branch>)
#   ASB_TOKEN_CMD   an executable (no args) printing a WRITE installation token on stdout
#   ASB_GITHUB_URL  the repo's git URL (default https://github.com/$ASB_REPO.git)
#   ASB_GH          gh binary (default gh)
#   CI_GATES        ci-watch's ci-gates; LIT_SCAN its lit-scan.sh; CI_LAND_LITERALS as usual
#
# Steps:
# 1. Record every local branch tip in the worker's clone, then run the sandbox.
# 2. Supervise, not exec: TERM/HUP to this pid are forwarded to the sandbox's launch.sh
#    (whose EXIT trap stops the proxy) and this pid waits for it, so a killed session never
#    keeps its egress (measured 2026-12-22: a plain run-and-wait orphaned launch.sh and the
#    proxy). The child starts with INT/QUIT at their defaults and the real stdin: in a
#    non-interactive shell `cmd &` gets /dev/null and ignores both.
# 3. Print the proxy's denial digest (one FYI line, nothing when clean).
# 4. Push ONLY the branch checked out at exit, and only when its tip is new or moved this run
#    (operator's pick: older unpushed commits stay local, named once). Never from the
#    worker's clone: the worker owns its .git (hooks, config, origin/* refs). The tip is
#    fetched into a host-owned bare repo, which fetches GitHub itself, then:
#    - every commit GitHub lacks must be bot-authored (the asb-base-gate rule);
#    - ci-gates (gitleaks with the default branch's .gitleaks.toml, then the client
#      literals) over `<tip> --not --remotes`;
#    - the public text the commit scan cannot see (branch name, PR title and body, from the
#      worker's .git/asb-pr.md or the tip's subject) through the literal list;
#    - a plain push of that exact sha to refs/heads/$ASB_BRANCH. A non-fast-forward is
#      REFUSED and named, never forced (operator's pick).
#    Then the PR is found (`gh pr list --head`) or opened, and one stderr line
#    `asb-<name>: pr_url=<url>` reports it. Stdout stays the worker's own, except under
#    --json-schema, where the host fills `pr_url` into its one result object (step 2).
# Exit: the worker's status when non-zero (nothing pushed); else 0, 65 a gate refused,
# 66 a fetch, push or PR step failed.
set -euo pipefail

# Host git in a clone the worker owns: deny its .git/config every key that names a program.
safe_git() {
  local d=$1
  shift
  git -C "$d" -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.sshCommand=false \
    -c credential.helper= -c protocol.ssh.allow=never -c protocol.ext.allow=never "$@"
}

# asb-host prune <jobs-dir> <github-url> [days]: delete a job clone untouched for <days>
# (default 7) only when nothing in it can be lost: a clean tree, and every local commit
# either on one of its remote refs or under the tip GitHub holds as asb/<job id> (the host
# pushed it; the worker's clone never learns that). GitHub unreachable or anything else:
# kept, and named once. Replaces the @{u} test, which a host-pushed job never passes.
if [ "${1-}" = prune ]; then
  jobs=${2:?usage: asb-host prune <jobs-dir> <github-url> [days]} gh_url=${3:?usage: asb-host prune <jobs-dir> <github-url> [days]}
  days=${4:-7} kept=""
  while IFS= read -r old; do
    id=$(basename "$old") ok=0
    if [ -z "$(safe_git "$old" status --porcelain 2>/dev/null || echo dirty)" ]; then
      if [ -z "$(safe_git "$old" rev-list --max-count=1 --branches --not --remotes 2>/dev/null || echo err)" ]; then
        ok=1
      elif tip=$(safe_git "$old" rev-parse --verify --quiet 'HEAD^{commit}') &&
        [ "$(git ls-remote "$gh_url" "refs/heads/asb/$id" 2>/dev/null | cut -f1)" = "$tip" ] &&
        [ -z "$(safe_git "$old" rev-list --max-count=1 --branches --not --remotes "$tip" 2>/dev/null || echo err)" ]; then
        ok=1
      fi
    fi
    if [ "$ok" = 1 ]; then rm -rf "$old"; else kept="$kept $id"; fi
  done < <(find "$jobs" -mindepth 1 -maxdepth 1 -type d -mtime "+$days")
  [ -z "$kept" ] || echo "asb-${ASB_NAME:-host}: kept week-old job clones with work not on GitHub:$kept" >&2
  exit 0
fi

: "${ASB_NAME:?}" "${ASB_INNER:?}" "${ASB_DIR:?}" "${ASB_REPO:?}" "${ASB_BOT:?}" "${ASB_BRANCH:?}" "${ASB_STATE:?}"
: "${ASB_TOKEN_CMD:?}" "${CI_GATES:?}" "${LIT_SCAN:?}"
url=${ASB_GITHUB_URL:-https://github.com/$ASB_REPO.git}
gh_bin=${ASB_GH:-gh}
say() { echo "asb-$ASB_NAME: $*" >&2; }

[ "${1-}" = run ] || { echo "usage: asb-host run [claude args] | asb-host prune <jobs-dir> <github-url> [days]" >&2; exit 64; }
shift

# --- 1. snapshot -----------------------------------------------------------------------
wg() { safe_git "$ASB_DIR" "$@"; }
snap=$(wg for-each-ref --format='%(objectname) %(refname)' refs/heads)

# --- 2. supervise ----------------------------------------------------------------------
marker=$(mktemp)
started=$(date +%s)
# W2 result contract: a hub runs the worker with `--output-format json --json-schema
# {status, pr_url, questions[]}`. Claude prints ONE object whose schema answer is
# `.structured_output` (measured 2.1.337). The worker cannot know its PR (the host opens
# it), so in that mode its stdout is held here and printed at exit with `pr_url` filled
# in, and `status` set to token_expired on a token death. Anything that is not one JSON
# object passes through untouched; a worker killed before printing leaves stdout empty,
# which the hub reads as no-report (conduct.md). The stderr pr_url line stays.
json_mode=0
for a in "$@"; do case $a in --json-schema | --json-schema=*) json_mode=1 ;; esac; done
out_pr="" out_status=""
exec 3>&1
if [ "$json_mode" = 1 ]; then
  cap=$(mktemp)
  exec 3>"$cap"
  # shellcheck disable=SC2329 # invoked by the EXIT trap below
  emit() {
    if jq -e 'type == "object"' "$cap" >/dev/null 2>&1; then
      jq -c --arg u "$out_pr" --arg s "$out_status" \
        '(if $u != "" then .structured_output.pr_url = $u else . end)
         | (if $s != "" then .structured_output.status = $s else . end)' "$cap"
    else
      cat "$cap"
    fi
    rm -f "$cap"
  }
  trap emit EXIT
fi
(
  trap - INT QUIT
  exec "$ASB_INNER" "$@"
) <&0 >&3 &
child=$!
exec 3>&- # only the worker writes the capture; nothing the host runs inherits it
trap 'kill -TERM "$child" 2>/dev/null || true' TERM
trap 'kill -HUP "$child" 2>/dev/null || true' HUP
trap '' INT QUIT # a tty's ^C reaches the child's process group directly
rc=0
while :; do
  wait "$child" && rc=0 || rc=$?
  kill -0 "$child" 2>/dev/null || break
done
trap - TERM HUP

# --- 3. denial digest --------------------------------------------------------------------
# This run's session dir is the one made after $marker whose launch.pid is the child's pid
# (upstream launch.sh writes its own $$; the subshell above exec'd into it). Its proxy.log
# lines read "<time> blocked: <METHOD> <host[/path]> (<reason>)" (upstream src/proxy/main.go).
while IFS= read -r s; do
  if [ "$(cat "$s/launch.pid" 2>/dev/null)" = "$child" ]; then
    blocked=$(awk '$2 == "blocked:" { sub(/\?.*/, "", $4); print $4 }' "$s/proxy.log" 2>/dev/null |
      sort | uniq -c | awk '{ printf "%s%s%s", (NR > 1 ? ", " : ""), $2, ($1 > 1 ? " x" $1 : "") }')
    [ -z "$blocked" ] || say "FYI the sandbox blocked: $blocked ($s/proxy.log)"
  fi
done < <(find "$ASB_STATE" -mindepth 1 -maxdepth 1 -type d -name "*-asb-$ASB_NAME-inner" -newer "$marker" 2>/dev/null)
rm -f "$marker"

# --- 4. host push ------------------------------------------------------------------------
# Only a clean exit ships: a killed or failed run's work stays in the clone, and re-running
# the same job id resumes it.
if [ "$rc" != 0 ]; then
  # The App token is minted once and dies at 1 h (header of agent-sandbox.nix § TOKEN
  # LIFETIME). A failed run that outlived it reports token_expired so the hub resumes it
  # ONCE with `--job <id> --continue` (operator, 2026-12-30), instead of reading a
  # transient death as a real failure. 55 min leaves the mint and the boot their margin.
  if [ $(($(date +%s) - started)) -ge "${ASB_TOKEN_TTL_S:-3300}" ]; then
    say "status=token_expired: the run outlived its 1 h token (exit $rc); nothing pushed. Resume once: asb-$ASB_NAME --job <id> --continue"
    out_status=token_expired
    exit 75
  fi
  say "FYI nothing pushed: the session exited $rc"
  exit "$rc"
fi
head_ref=$(sed -n 's#^ref: ##p' "$ASB_DIR/.git/HEAD" 2>/dev/null || true)
case "$head_ref" in
  refs/heads/*) ;;
  *) say "FYI nothing pushed: HEAD is not on a branch"; exit "$rc" ;;
esac
# A trailing / names a prefix: the plain (non --job) form pushes asb/interactive/<branch>.
case "$ASB_BRANCH" in */) ASB_BRANCH=$ASB_BRANCH${head_ref#refs/heads/} ;; esac
tip=$(wg rev-parse --verify --quiet "$head_ref^{commit}" || true)
[ -n "$tip" ] || { say "FYI nothing pushed: ${head_ref#refs/heads/} has no commit"; exit "$rc"; }
if grep -qx "$tip $head_ref" <<<"$snap"; then
  ahead=$(wg rev-list --count "$tip" --not --remotes 2>/dev/null || echo "?")
  [ "$ahead" = 0 ] || say "FYI nothing pushed: ${head_ref#refs/heads/} did not move this run ($ahead older commit(s) stay local)"
  exit "$rc"
fi

hostrepo="$ASB_STATE/host/$ASB_NAME.git"
[ -d "$hostrepo" ] || git init -q --bare "$hostrepo"
hg() { git -C "$hostrepo" -c core.hooksPath=/dev/null "$@"; }
if ! hg fetch -q --force --prune --no-tags "$url" '+refs/heads/*:refs/remotes/origin/*'; then
  say "REFUSED: fetching $url failed; nothing pushed"
  exit 66
fi
def=$(git ls-remote --symref "$url" HEAD 2>/dev/null | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$#\1#p')
[ -n "$def" ] || { say "REFUSED: cannot resolve $url's default branch; nothing pushed"; exit 66; }
case "$ASB_BRANCH" in
  "$def" | "") say "REFUSED: will not push to the default branch"; exit 65 ;;
esac
hg fetch -q --no-tags "$ASB_DIR" "+$head_ref:refs/worker/tip"
[ "$(hg rev-parse refs/worker/tip)" = "$tip" ] || { say "REFUSED: the worker's branch moved during the push"; exit 66; }

foreign=$(hg log --format='%H %ae' "$tip" --not --remotes | awk -v b="$ASB_BOT" '$2 != b { print $1 }')
if [ -n "$foreign" ]; then
  say "REFUSED: $(grep -c . <<<"$foreign") commit(s) on ${head_ref#refs/heads/} that GitHub lacks are not bot-authored; nothing pushed"
  exit 65
fi

cfg=$(mktemp)
# Replaces step 2's EXIT trap, so it keeps the JSON emit.
trap 'rm -f "$cfg" "$pat" "$prfile"; [ "$json_mode" = 0 ] || emit' EXIT
pat=$(mktemp) prfile=$(mktemp)
if hg cat-file -e "refs/remotes/origin/$def:.gitleaks.toml" 2>/dev/null; then
  hg show "refs/remotes/origin/$def:.gitleaks.toml" >"$cfg"
  export GITLEAKS_CONFIG=$cfg
fi
glog="$ASB_STATE/host/$ASB_NAME.gates.log"
# Through bash, not its #!/usr/bin/env shebang: a Nix build sandbox has no /usr/bin/env.
if ! (cd "$hostrepo" && bash "$CI_GATES" --range "$tip" --not --remotes) >"$glog" 2>&1; then
  why=$(grep -E '^ci-gates:' "$glog" | tail -1 | sed -E 's/^ci-gates: //; s/ in .*//' || true)
  [ -n "$why" ] || why="ci-gates failed (see $glog)"
  say "REFUSED by the leak gates: $why; nothing pushed"
  exit 65
fi

# Public text the commit scan cannot see. A PR file the worker wrote wins; else the tip's subject.
if [ -s "$ASB_DIR/.git/asb-pr.md" ]; then
  cp "$ASB_DIR/.git/asb-pr.md" "$prfile"
else
  hg log -1 --format='%s%n%n%b' "$tip" >"$prfile"
fi
title=$(head -1 "$prfile")
[ -n "$title" ] || title="asb-$ASB_NAME: ${ASB_BRANCH}"
# shellcheck source=/dev/null
. "$LIT_SCAN"
lit_load "$(lit_path)" "$pat" || { [ $? -eq 1 ] || { say "REFUSED: no usable literal list; nothing pushed"; exit 65; }; }
hits=$({ printf '%s\n' "$ASB_BRANCH"; cat "$prfile"; } | _lit_hits "$pat") || { say "REFUSED: the literal patterns did not run; nothing pushed"; exit 65; }
if [ "$hits" != 0 ]; then
  say "REFUSED: the branch name or PR text matched $hits literal line(s); nothing pushed"
  exit 65
fi

tok=$("$ASB_TOKEN_CMD") || { say "REFUSED: minting the write token failed; nothing pushed"; exit 66; }
export ASB_PUSH_TOKEN=$tok
# The token reaches git through a credential helper reading the environment: never argv, never a URL.
# shellcheck disable=SC2016
helper='!f() { echo username=x-access-token; echo "password=$ASB_PUSH_TOKEN"; }; f'
if ! hg -c credential.helper= -c "credential.helper=$helper" push -q "$url" "$tip:refs/heads/$ASB_BRANCH" 2>"$ASB_STATE/host/$ASB_NAME.push.log"; then
  say "REFUSED by GitHub (a non-fast-forward is never forced): $ASB_BRANCH; see $ASB_STATE/host/$ASB_NAME.push.log"
  exit 66
fi
say "pushed $tip as $ASB_BRANCH (leak gates clean)"

pr=$(GH_TOKEN=$tok "$gh_bin" pr list --repo "$ASB_REPO" --head "$ASB_BRANCH" --state open --json url --jq '.[0].url // ""')
if [ -z "$pr" ]; then
  tail -n +2 "$prfile" >"$prfile.body"
  pr=$(GH_TOKEN=$tok "$gh_bin" pr create --repo "$ASB_REPO" --base "$def" --head "$ASB_BRANCH" \
    --title "$title" --body-file "$prfile.body") || { rm -f "$prfile.body"; say "pushed, but opening the PR failed"; exit 66; }
  rm -f "$prfile.body"
fi
say "pr_url=$pr"
out_pr=$pr
exit "$rc"

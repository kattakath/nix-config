#!/usr/bin/env bash
# asb-host-test.sh <asb-host>: run the BUILT host side against a fake sandbox (a script that
# plays the worker), a local bare "GitHub", a stub gh and a DUMMY literal list (never a real
# literal). checks.<system>.asb-host-fixture.
# shellcheck disable=SC2016,SC2034 # check()'s conditions are eval'd strings
set -euo pipefail
host=${1:?usage: asb-host-test.sh <asb-host>}
T=$(mktemp -d)
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$T/state" "$T/bin"
git config --global init.defaultBranch main
BOT='1+asb[bot]@users.noreply.github.com'
DUMMY=zz-dummy-client-literal-0451
printf '# test list\n%s\n' "$DUMMY" >"$T/literals"
export CI_LAND_LITERALS="$T/literals"
# Shebangs name the resolved bash: a Nix build sandbox has no /usr/bin/env (exit 126).
SH=$(command -v bash)
printf '#!%s\necho dummy-write-token\n' "$SH" >"$T/bin/token" && chmod +x "$T/bin/token"
printf '#!%s\n' "$SH" >"$T/bin/gh"
cat >>"$T/bin/gh" <<'EOF'
echo "$*" >>"$GH_LOG"
case "$1 $2" in
  "pr list") echo "" ;;
  "pr create") echo "https://example.invalid/pr/1" ;;
esac
EOF
chmod +x "$T/bin/gh"
# The fake sandbox: does what FAKE says inside the worker clone, as the bot, then exits.
printf '#!%s\n' "$SH" >"$T/bin/inner"
cat >>"$T/bin/inner" <<'EOF'
set -eu
export GIT_AUTHOR_NAME='asb[bot]' GIT_AUTHOR_EMAIL="$BOT" GIT_COMMITTER_NAME='asb[bot]' GIT_COMMITTER_EMAIL="$BOT"
echo $$ >"$T/inner.pid"
trap -p INT >"$T/inner.int"
[ -z "${JSON-}" ] || printf '%s\n' "$JSON"
case "$FAKE" in
  commit) echo "${CONTENT:-clean}" >>"$W/f"; git -C "$W" add f; git -C "$W" commit -q -m "${MSG:-work}" ;;
  amend) echo amended >>"$W/f"; git -C "$W" add f; git -C "$W" commit -q --amend -m rewritten ;;
  foreign) echo x >>"$W/f"; git -C "$W" add f
    GIT_AUTHOR_EMAIL=op@example.invalid git -C "$W" commit -q -m foreign ;;
  prfile) echo x >>"$W/f"; git -C "$W" add f; git -C "$W" commit -q -m work
    printf 'Title\n\nbody mentions %s\n' "$DUMMY" >"$W/.git/asb-pr.md" ;;
  stdin) read -r line; echo "$line" >"$T/inner.stdin" ;;
  sleep) trap 'echo TERM >"$T/inner.sig"; exit 143' TERM; while :; do sleep 0.1; done ;;
  fail) exit 3 ;;
  none) ;;
esac
EOF
chmod +x "$T/bin/inner"
export T BOT DUMMY GH_LOG="$T/gh.log"

git init -q --bare "$T/up.git"
git init -q "$T/seed"
GIT_AUTHOR_NAME=op GIT_AUTHOR_EMAIL=op@example.invalid GIT_COMMITTER_NAME=op GIT_COMMITTER_EMAIL=op@example.invalid \
  git -C "$T/seed" commit -q --allow-empty -m base
git -C "$T/seed" push -q "$T/up.git" main
export W="$T/w"
git clone -q "$T/up.git" "$W"
git -C "$W" checkout -q -b job

fail=0
run() { # name want-exit branch [env...]
  local name=$1 want=$2 br=$3 got=0
  shift 3
  env "$@" ASB_NAME=t ASB_INNER="$T/bin/inner" ASB_DIR="$W" ASB_REPO=o/r ASB_BOT="$BOT" \
    ASB_BRANCH="$br" ASB_STATE="$T/state" ASB_TOKEN_CMD="$T/bin/token" \
    ASB_GITHUB_URL="$T/up.git" ASB_GH="$T/bin/gh" "$host" run </dev/null 2>"$T/err" || got=$?
  if [ "$got" = "$want" ]; then echo "ok   $name (exit $got)"; else
    echo "FAIL $name: want exit $want, got $got"; sed 's/^/     /' "$T/err"
    [ ! -f "$T/state/host/t.gates.log" ] || tail -5 "$T/state/host/t.gates.log" | sed 's/^/     gates| /'
    fail=1; fi
}
# shellcheck disable=SC2329 # only called from check()'s eval'd condition strings
on_up() { git -C "$T/up.git" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; sed 's/^/     /' "$T/err"; fail=1; fi; }

# PASS: a clean bot commit is pushed as the asb/<job> branch and its PR opened.
run "a clean worker branch is pushed" 0 asb/j1 FAKE=commit
check "  ...as asb/j1, at the worker's tip" '[ "$(git -C "$T/up.git" rev-parse asb/j1 2>/dev/null)" = "$(git -C "$W" rev-parse job)" ]'
check "  ...and pr_url is reported" 'grep -q "pr_url=https://example.invalid/pr/1" "$T/err"'
check "  ...the token never reached argv" '! grep -q dummy-write-token "$GH_LOG"'

# REFUSE: the dummy literal in an added line, in a message, in the PR text; a non-bot commit.
run "refuses a dummy literal in an added line" 65 asb/j2 FAKE=commit CONTENT="see $DUMMY"
check "  ...by the client-literal gate, counts only" 'grep -q "client literals matched: 1 added line" "$T/err" && ! grep -q "$DUMMY" "$T/err"'
check "  ...and pushed nothing" '! on_up asb/j2'
git -C "$W" reset -q --hard asb/j1 2>/dev/null || git -C "$W" reset -q --hard "$(git -C "$T/up.git" rev-parse asb/j1)"
run "refuses a dummy literal in a commit message" 65 asb/j3 FAKE=commit MSG="fix $DUMMY"
check "  ...and pushed nothing" '! on_up asb/j3'
git -C "$W" reset -q --hard "$(git -C "$T/up.git" rev-parse asb/j1)"
run "refuses a dummy literal in the worker's PR text" 65 asb/j4 FAKE=prfile
check "  ...by the PR-text literal scan" 'grep -q "PR text matched 1 literal line" "$T/err"'
check "  ...and pushed nothing" '! on_up asb/j4'
rm -f "$W/.git/asb-pr.md"
git -C "$W" reset -q --hard "$(git -C "$T/up.git" rev-parse asb/j1)"
run "refuses a dummy literal in the branch name" 65 "asb/$DUMMY" FAKE=commit
git -C "$W" reset -q --hard "$(git -C "$T/up.git" rev-parse asb/j1)"
run "refuses a non-bot commit GitHub lacks" 65 asb/j5 FAKE=foreign
check "  ...and pushed nothing" '! on_up asb/j5'
git -C "$W" reset -q --hard "$(git -C "$T/up.git" rev-parse asb/j1)"
run "refuses to push the default branch" 65 main FAKE=commit
git -C "$W" reset -q --hard "$(git -C "$T/up.git" rev-parse asb/j1)"

# Only what moved this run; never a forced push; nothing after a failed session.
run "pushes nothing when the branch did not move" 0 asb/j1 FAKE=none
check "  ...and says so" 'grep -q "did not move this run" "$T/err"'
before=$(git -C "$T/up.git" rev-parse asb/j1)
run "refuses a non-fast-forward (never forced)" 66 asb/j1 FAKE=amend
check "  ...and asb/j1 is unchanged" '[ "$(git -C "$T/up.git" rev-parse asb/j1)" = "$before" ]'
run "a trailing / pushes under the local branch name" 0 asb/interactive/ FAKE=commit
check "  ...as asb/interactive/job" 'on_up asb/interactive/job'
run "pushes nothing after a failed session" 3 asb/j6 FAKE=fail
check "  ...nothing pushed" '! on_up asb/j6'
run "a failed run past the token lifetime reports token_expired (75)" 75 asb/j6e FAKE=fail ASB_TOKEN_TTL_S=0
check "  ...names it and the one resume" 'grep -q "status=token_expired.*--job <id> --continue" "$T/err"'
check "  ...nothing pushed" '! on_up asb/j6e'

# Supervision: stdin reaches the sandbox, INT is not ignored in it, TERM is forwarded.
got=0
echo hello | env ASB_NAME=t ASB_INNER="$T/bin/inner" ASB_DIR="$W" ASB_REPO=o/r ASB_BOT="$BOT" ASB_BRANCH=asb/j7 \
  ASB_STATE="$T/state" ASB_TOKEN_CMD="$T/bin/token" ASB_GITHUB_URL="$T/up.git" ASB_GH="$T/bin/gh" FAKE=stdin \
  "$host" run 2>"$T/err" || got=$?
check "stdin reaches the sandbox" '[ "$(cat "$T/inner.stdin" 2>/dev/null)" = hello ]'
check "INT is at its default inside the sandbox" '[ ! -s "$T/inner.int" ]'
env ASB_NAME=t ASB_INNER="$T/bin/inner" ASB_DIR="$W" ASB_REPO=o/r ASB_BOT="$BOT" ASB_BRANCH=asb/j8 \
  ASB_STATE="$T/state" ASB_TOKEN_CMD="$T/bin/token" ASB_GITHUB_URL="$T/up.git" ASB_GH="$T/bin/gh" FAKE=sleep \
  "$host" run </dev/null 2>"$T/err" &
hp=$!
for _ in $(seq 1 50); do [ -s "$T/inner.pid" ] && [ "$(cat "$T/inner.pid")" != "$(cat "$T/inner.pid.old" 2>/dev/null)" ] && break; sleep 0.1; done
sleep 0.3
kill -TERM "$hp"
got=0
wait "$hp" || got=$?
check "TERM to the launcher reaches the sandbox" '[ "$(cat "$T/inner.sig" 2>/dev/null)" = TERM ]'
check "  ...the launcher exits with its status (143)" '[ "$got" = 143 ]'
check "  ...and no sandbox process survives" '! kill -0 "$(cat "$T/inner.pid")" 2>/dev/null'

# W2 result contract: under --json-schema the host fills pr_url into the worker's one object.
jrun() { # branch fake json -> stdout in $T/jout, exit in $jrc
  jrc=0
  env FAKE="$2" JSON="$3" ASB_NAME=t ASB_INNER="$T/bin/inner" ASB_DIR="$W" ASB_REPO=o/r ASB_BOT="$BOT" \
    ASB_BRANCH="$1" ASB_STATE="$T/state" ASB_TOKEN_CMD="$T/bin/token" ASB_GITHUB_URL="$T/up.git" \
    ASB_GH="$T/bin/gh" ${4:+ASB_TOKEN_TTL_S=$4} "$host" run -p x --output-format json --json-schema '{}' \
    </dev/null >"$T/jout" 2>"$T/err" || jrc=$?
}
res='{"type":"result","structured_output":{"status":"done","questions":[]}}'
jrun asb/j9 commit "$res"
check "json: a pushed run's object gains pr_url" '[ "$jrc" = 0 ] && jq -e ".structured_output.pr_url | startswith(\"https://\")" "$T/jout" >/dev/null'
check "json: the worker's own fields survive" 'jq -e ".structured_output.status == \"done\" and .type == \"result\"" "$T/jout" >/dev/null'
check "json: the stderr pr_url line stays" 'grep -q "pr_url=" "$T/err"'
jrun asb/j10 fail "$res" 0
check "json: a token death sets status=token_expired (exit 75)" '[ "$jrc" = 75 ] && jq -e ".structured_output.status == \"token_expired\" and (.structured_output.pr_url == null)" "$T/jout" >/dev/null'
jrun asb/j11 fail "not json"
check "json: non-JSON output passes through untouched" '[ "$jrc" = 3 ] && [ "$(cat "$T/jout")" = "not json" ]'
jrun asb/j12 fail ""
check "json: a worker that printed nothing leaves stdout empty (no-report)" '[ ! -s "$T/jout" ]'

# Pruning week-old job clones (asb-host prune).
J="$T/jobs"
mkdir -p "$J"
mkjob() { git clone -q "$T/up.git" "$J/$1"; git -C "$J/$1" checkout -q -b "asb-$1"; }
botc() { GIT_AUTHOR_NAME=b GIT_AUTHOR_EMAIL="$BOT" GIT_COMMITTER_NAME=b GIT_COMMITTER_EMAIL="$BOT" \
  git -C "$J/$1" commit -q --allow-empty -m "$2"; }
mkjob landed # clean, nothing GitHub lacks
mkjob pushed && botc pushed "host-pushed" && git -C "$J/pushed" push -q "$T/up.git" HEAD:refs/heads/asb/pushed
mkjob unpushed && botc unpushed "never pushed"
mkjob dirty && echo x >"$J/dirty/untracked"
mkjob fresh && botc fresh "recent work"
printf '#!%s\ntouch "%s/prune-hook-ran"\n' "$SH" "$T" >"$J/pushed/.git/fsmon" && chmod +x "$J/pushed/.git/fsmon"
git -C "$J/pushed" config core.fsmonitor "$J/pushed/.git/fsmon"
for d in landed pushed unpushed dirty; do touch -t 202001010000 "$J/$d"; done
"$host" prune "$J" "$T/up.git" 2>"$T/err" || true
check "prune: deletes a clean job with nothing GitHub lacks" '[ ! -e "$J/landed" ]'
check "prune: deletes a clean job whose tip GitHub holds as asb/<id>" '[ ! -e "$J/pushed" ]'
check "prune: keeps a job with commits GitHub lacks" '[ -d "$J/unpushed" ]'
check "prune: keeps a dirty job" '[ -d "$J/dirty" ]'
check "prune: leaves a recent job alone" '[ -d "$J/fresh" ]'
check "prune: names what it kept" 'grep -q "kept week-old job clones with work not on GitHub: *.*unpushed" "$T/err"'
check "prune: a worker-set fsmonitor never runs on the host" '[ ! -e "$T/prune-hook-ran" ]'

[ "$fail" = 0 ] && echo "asb-host: all cases passed"
exit "$fail"

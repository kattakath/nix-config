#!/usr/bin/env bash
# plugin-script-shims against a fake ~/.claude/plugins/installed_plugins.json.
# Usage: plugin-script-shims-test.sh <dir-with-the-built-shims>
set -uo pipefail
B="$1"
pass=0
fail=0
S=$(mktemp -d)
trap 'rm -rf "$S"' EXIT
export HOME="$S/home"
P="$HOME/.claude/plugins"
mkdir -p "$P"
# An absolute shebang: the Linux build sandbox has no /usr/bin/env.
BASH_BIN=$(command -v bash)

ok() {
  if [ "$1" = "$2" ]; then
    printf '  ok    %s\n' "$3"
    pass=$((pass + 1))
  else
    printf '  FAIL  want=%s got=%s  %s\n' "$1" "$2" "$3"
    fail=$((fail + 1))
  fi
}
# plugin <id> <dir> <subdir> <name>: an installed plugin whose <subdir>/<name> echoes its args.
plugin() {
  mkdir -p "$2/$3"
  printf '#!%s\necho "%s:%s $*"\n' "$BASH_BIN" "$3" "$4" >"$2/$3/$4"
  chmod +x "$2/$3/$4"
}
installed() { # installed <id> <installPath> [<id> <installPath> ...]
  local body="" sep=""
  while [ $# -gt 0 ]; do
    body="$body$sep\"$1\":[{\"scope\":\"user\",\"installPath\":\"$2\"}]"
    sep=","
    shift 2
  done
  printf '{"version":2,"plugins":{%s}}\n' "$body" >"$P/installed_plugins.json"
}

echo "== scripts/ (plugin 2.0.0 layout) =="
plugin x "$S/ps2" scripts ghostty-split
plugin x "$S/ps2" scripts project-session
installed project-sessions@kattakath "$S/ps2"
ok "scripts:ghostty-split --type-only -- ls" "$("$B/ghostty-split" --type-only -- ls)" "ghostty-split runs scripts/ and passes args"
ok "scripts:project-session a b" "$("$B/project-session" a b)" "project-session runs scripts/"
ok no "$([ -e "$B/opera-bookmarks" ] && echo yes || echo no)" "no opera-bookmarks shim (modules/features/browser/packages/opera-bookmarks.nix owns it)"

echo "== bin/ fallback (the layout before 2.0.0) =="
plugin x "$S/ps1" bin ghostty-split
installed project-sessions@kattakath "$S/ps1"
ok "bin:ghostty-split x" "$("$B/ghostty-split" x)" "falls back to bin/"

echo "== exit code passes through =="
printf '#!%s\nexit 7\n' "$BASH_BIN" >"$S/ps1/bin/ghostty-split"
"$B/ghostty-split" >/dev/null 2>&1
ok 7 "$?" "the script's exit code is the shim's"

echo "== plugin not installed: a plain error, exit 127 =="
installed other@kattakath "$S/ps1"
err=$("$B/ghostty-split" 2>&1 >/dev/null)
ok 127 "$("$B/ghostty-split" >/dev/null 2>&1; echo $?)" "exits 127 like a missing command"
case "$err" in *project-sessions@kattakath*) ok named named "the error names the plugin to install" ;; *) ok named "$err" "the error names the plugin to install" ;; esac

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]

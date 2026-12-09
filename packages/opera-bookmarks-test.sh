#!/usr/bin/env bash
# opera-bookmarks in FILE mode against a SYNTHETIC Bookmarks file (no real titles or URLs:
# every URL is *.example.invalid). Run by checks.<system>.opera-bookmarks with the BUILT
# binary as $1. The live (CDP) half needs a real Opera; tests/ notes in the package header
# and the landing commit record that run, on a throwaway profile.
# SC2015 off file-wide: every assertion is `test && ok … || no …`, and ok() only echoes,
# so it always returns 0 and the `|| no` branch can never fire after a pass.
# shellcheck disable=SC2015
set -euo pipefail
bin="$1"
dir="$(mktemp -d)"
export OPERA_PROFILE="$dir"
export OPERA_CDP_PORT=1 # nothing listens: forces file mode
fail=0
no() { echo "FAIL $*" >&2; fail=1; }
ok() { echo "ok   $*"; }
rc() { set +e; "$bin" "$@" >/dev/null 2>&1; local r=$?; set -e; echo "$r"; }

cat >"$dir/Bookmarks" <<'JSON'
{ "checksum": "0", "version": 1, "roots": {
  "bookmark_bar": { "id": "1", "name": "Bar", "type": "folder", "children": [
    { "id": "20", "name": "Alpha", "type": "url", "url": "https://a.example.invalid/" },
    { "id": "21", "name": "Folder One", "type": "folder", "children": [
      { "id": "22", "name": "Alpha again", "type": "url", "url": "https://a.example.invalid/" },
      { "id": "23", "name": "Beta & <co>", "type": "url", "url": "https://b.example.invalid/?q=1&r=2" } ] } ] },
  "other": { "id": "2", "name": "Imported", "type": "folder", "children": [] },
  "synced": { "id": "3", "name": "Mobile", "type": "folder", "children": [] },
  "custom_root": {
    "unsorted": { "id": "4", "name": "Unsorted", "type": "folder", "children": [
      { "id": "24", "name": "Alpha third", "type": "url", "url": "https://a.example.invalid/" } ] },
    "userRoot": { "id": "5", "name": "Other", "type": "folder", "children": [] },
    "speedDial": { "id": "6", "name": "Speed Dials", "type": "folder", "children": [
      { "id": "10", "name": "Group", "type": "folder", "children": [
        { "id": "25", "name": "Dial", "type": "url", "url": "https://d.example.invalid/" } ] } ] },
    "pinboard": { "id": "7", "name": "Pinboard", "type": "folder", "children": [] },
    "unsyncedPinboard": { "id": "8", "name": "Unsynced Pinboard", "type": "folder", "children": [] },
    "trash": { "id": "9", "name": "Trash", "type": "folder", "children": [
      { "id": "26", "name": "Trashed alpha", "type": "url", "url": "https://a.example.invalid/" } ] } } } }
JSON

[ "$("$bin" mode)" = "file: no Opera on CDP port 1; reading $dir/Bookmarks" ] && ok "mode: file" || no "mode"

roots="$("$bin" roots --json)"
[ "$(jq -r 'map(.name) | sort | join(",")' <<<"$roots")" = "bar,other,pinboard,speeddial,trash,unsorted,unsynced-pinboard,user" ] \
  && ok "roots: all eight by key" || no "roots: $roots"
[ "$(jq -r '.[] | select(.name=="speeddial") | .id' <<<"$roots")" = 6 ] && ok "roots: speeddial resolves from custom_root.speedDial" || no "speeddial id"

[ "$("$bin" ls bar | cut -f1 | tr '\n' ' ')" = "20 21 " ] && ok "ls bar" || no "ls bar"
[ "$("$bin" ls 21 | cut -f1 | tr '\n' ' ')" = "22 23 " ] && ok "ls by id" || no "ls by id"
"$bin" tree speeddial | grep -qF '  [10] Group/' && ok "tree speeddial" || no "tree speeddial"
[ "$("$bin" tree --depth 0 | wc -l | tr -d ' ')" = 8 ] && ok "tree --depth 0: one line per root" || no "tree depth"

[ "$("$bin" find beta | cut -f1)" = 23 ] && ok "find by title" || no "find title"
[ "$("$bin" find d.example.invalid | cut -f1)" = 25 ] && ok "find by url" || no "find url"
[ "$(rc find no-such-thing)" = 1 ] && ok "find miss exits 1" || no "find miss rc"

prev="$("$bin" dedupe)"
grep -qF '2 duplicate(s) in 1 group(s); preview only' <<<"$prev" && ok "dedupe preview: 2 extras, Trash ignored" || no "dedupe preview: $prev"
grep -qE '^keep 20' <<<"$prev" && ok "dedupe keeps the first in tree order" || no "dedupe keep"

"$bin" export bar --format html | grep -qF '<DT><H3>Beta' && no "html: folder/bookmark mixup" || true
"$bin" export bar --format html | grep -qF '<A HREF="https://b.example.invalid/?q=1&amp;r=2">Beta &amp; &lt;co&gt;</A>' \
  && ok "export html escapes" || no "export html"
[ "$("$bin" export speeddial | jq -r '.children[0].children[0].url')" = "https://d.example.invalid/" ] \
  && ok "export json" || no "export json"

for args in "mkdir bar X" "add bar X https://x.example.invalid/" "mv 20 --to unsorted" "rm 20" "dedupe --apply"; do
  # shellcheck disable=SC2086 # word-split on purpose: one argv per case
  [ "$(rc $args)" = 3 ] && ok "file mode refuses: $args (exit 3)" || no "write in file mode: $args"
done
[ "$(rc bogus)" = 64 ] && ok "unknown command exits 64" || no "usage rc"
[ "$(rc ls)" = 64 ] && ok "missing folder exits 64" || no "missing folder rc"
[ "$(rc ls 999)" = 1 ] && ok "no such folder exits 1" || no "no such folder rc"

exit "$fail"

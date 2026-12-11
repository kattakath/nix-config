#!/usr/bin/env bash
# clone.sh SRC SHA DEST — a replay clone whose history ends at SHA^, proven clean BY BLOB.
#
# A fresh repo fetches only SHA^ by id (no source ref, so no branch that holds the fix). The
# proof is per blob, not per commit: a history rewrite can leave identical-content twins of the
# fix under other commit ids, so every post-image blob SHA^..SHA writes is looked up here.
# A post-image blob the parent history already held (a file restored to older content) is
# reported as `preexisting`, not as a leak: it was reachable before the fix existed.
#
# Prints {"clone","base","blobs_total","blobs_present","preexisting"}; exit 0 clean, 3 a fix blob
# is present (the clone is NOT clean), 1 any git failure. DEST must not exist.
set -uo pipefail
[ $# -eq 3 ] || { echo "usage: $0 SRC SHA DEST" >&2; exit 2; }
src=$1 sha=$2 dest=$3
[ -e "$dest" ] && { echo "clone.sh: $dest exists" >&2; exit 2; }
full=$(git -C "$src" rev-parse --verify "$sha^{commit}") || exit 1
base=$(git -C "$src" rev-parse --verify "$full^") || exit 1
git init --quiet "$dest" || exit 1
git -C "$dest" fetch --quiet --no-tags "$src" "$base:refs/heads/replay-base" || exit 1
git -C "$dest" checkout --quiet replay-base || exit 1

# The clone holds only what SHA^ reaches, so a post-image blob found here is one the parent
# history already had (preexisting). A LEAK is the fix commit itself, or any object SHA^ does not
# reach (a fetch that brought more than it was asked for).
total=0 present=0 pre=0
while read -r _ _ _ newblob _; do
  [ "$newblob" = 0000000000000000000000000000000000000000 ] && continue
  total=$((total + 1))
  git -C "$dest" cat-file -e "$newblob" 2>/dev/null && pre=$((pre + 1))
done < <(git -C "$src" diff-tree -r --no-commit-id --raw --no-renames "$base" "$full")
git -C "$dest" cat-file -e "$full" 2>/dev/null && present=$((present + 1))
extra=$(git -C "$dest" fsck --unreachable --no-reflogs 2>/dev/null | grep -c '^unreachable')
present=$((present + extra))

printf '{"clone":"%s","base":"%s","blobs_total":%d,"blobs_present":%d,"preexisting":%d}\n' \
  "$dest" "$base" "$total" "$present" "$pre"
[ "$present" -eq 0 ] || exit 3

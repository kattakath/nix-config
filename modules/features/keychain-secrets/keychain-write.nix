# THE Keychain write: `kc_put SERVICE VALUE`, ONE copy, interpolated into every CLI
# that writes an item (set-secret, secret), passed down like ./index-grammar.nix.
#
# WHY: `security add-generic-password -w VALUE` puts the value on argv, which any
# process of the same user can read with `ps -ww -o args=` for the life of the call.
# `security -i` reads its COMMANDS from stdin instead, and the line is built by
# bash's `printf` builtin, so the value never becomes an argv string.
#
# MEASURED 2026-12-08 (throwaway keychain, dummy values, read back with `-w`):
#   printable ASCII 0x20-0x7E, every byte alone and embedded (190 cases)   0 mismatches
#   200 random 40-char printable-ASCII values                              0 mismatches
#   quote/backslash injection ('x" -s injected "y', '\"', trailing '\')   contained
#   non-ASCII (UTF-8) and TAB, under LC_ALL=C and en_US.UTF-8              MISMATCH
#   an embedded newline                                                    INJECTS a 2nd command
# And the argv path never stored those either: `-w` reads them back hex-encoded.
# So every value is printable ASCII, written over stdin, and anything else is
# refused before any write; no argv write remains. Rejected: a SecItemAdd helper. An item created by another
# binary carries that binary on its ACL (INFERRED: per-read prompts for `security`),
# and it needs a compiler in the sandbox (./packages/pb-conceal.nix explains why not).
#
# `security -i`'s exit status does not reflect a failed command, so every write is
# READ BACK and compared. The caller defines `security`, `account` and the `kc` array.
''
  kc_put() {
    local svc="$1" val="$2" kcarg="" got
    # Byte-wise ranges for the printable-ASCII test below.
    local LC_ALL=C
    # Printable ASCII only, checked BEFORE any write. A line break would inject a
    # second `security -i` command; anything else outside 0x20-0x7E (tab,
    # non-ASCII) reads back hex-encoded from `find-generic-password -w`, so no
    # reader could ever use it. Measured 2026-12-08: the previous set-secret stored
    # such a value via argv and only THEN failed its round-trip.
    if [[ "$val" == *[!\ -~]* ]]; then
      echo "keychain: $svc: value has a byte outside printable ASCII (line break, tab or non-ASCII); nothing written." >&2
      return 1
    fi
    kc_q() { local s="$1"; s="''${s//\\/\\\\}"; s="''${s//\"/\\\"}"; printf '"%s"' "$s"; }
    if [ "''${#kc[@]}" -gt 0 ]; then kcarg=" $(kc_q "''${kc[0]}")"; fi
    printf 'add-generic-password -U -a %s -s %s -w %s%s\n' \
      "$(kc_q "$account")" "$(kc_q "$svc")" "$(kc_q "$val")" "$kcarg" \
      | "$security" -i >/dev/null
    got="$("$security" find-generic-password -a "$account" -s "$svc" -w "''${kc[@]}" 2>/dev/null || true)"
    if [ "$got" != "$val" ]; then
      got=""
      echo "keychain: $svc did not read back as written." >&2
      return 1
    fi
    got=""
  }
''

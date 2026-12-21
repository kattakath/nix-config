# RUNS the real `totp` script, built by the same ../packages/totp.nix, against
# stub `secret` / `pb-conceal` / `pbpaste` that keep the store and the pasteboard
# in plain files. The sandbox has no Keychain and no pasteboard, so this tests
# totp's OWN logic end to end: RFC 6238 vectors through `code` and `exec`,
# normalisation and refusals in `add`, the clipboard handoffs, `ls`, the `rm`
# gate, `doctor`. The Keychain half is `secret`'s, already covered by
# tests/grammar.sh and the other keychain-secrets checks.
#
# Not darwin-gated: nothing here touches macOS, so the linux leg, the one CI
# runs on every push to main, runs it too.
{
  pkgs,
  totpPackage,
  # ../service-pattern.nix, the pattern the REAL set-secret validates with. The
  # stub refuses any other name, exactly as `secret set` does.
  servicePattern,
  # ../cli-contract.nix: every totp flag and internal verb it declares must exist
  # in the built script, so the contract other repos read cannot drift from it.
  contract,
}:
let
  stubSecret = pkgs.writeShellApplication {
    name = "secret";
    text = ''
      s="$TOTP_TEST_STORE"
      case "$1" in
        ls) ls -1 "$s" ;;
        set)
          [ "$2" = --no-export ] || exit 9
          printf '%s' "$3" | grep -qE '^${servicePattern}$' \
            || { echo "set-secret: invalid SERVICE '$3' (must match ${servicePattern})" >&2; exit 1; }
          cat > "$s/$3" ;;
        exec)
          spec="$2"; [ "$3" = -- ] || exit 9; shift 3
          export "''${spec%%=*}=$(cat "$s/''${spec#*=}")"
          exec "$@" ;;
        copy) cat "$s/$2" > "$s/.clipboard"; echo "secret: $2 copied" ;;
        rm) rm "$s/$2" ;;
        *) exit 9 ;;
      esac
    '';
  };
  stubPbConceal = pkgs.writeShellApplication {
    name = "pb-conceal";
    text = ''
      cat > "$TOTP_TEST_STORE/.clipboard"
    '';
  };
  stubPbpaste = pkgs.writeShellScript "pbpaste" ''
    cat "$TOTP_TEST_STORE/.paste"
  '';
  stubs = {
    secret = stubSecret;
    pb-conceal = stubPbConceal;
    pbpaste = stubPbpaste;
  };
  # Fixed-clock build for the RFC vectors…
  totp = totpPackage.override (stubs // { testClock = true; });
  # …and the SHIPPED clock, to prove $TOTP_NOW is ignored there.
  totpShipped = totpPackage.override stubs;
in
pkgs.runCommand "keychain-secrets-totp-cli"
  {
    nativeBuildInputs = [
      totp
      pkgs.oath-toolkit
    ];
  }
  ''
    set -euo pipefail
    export TOTP_TEST_STORE="$TMPDIR/store"
    mkdir -p "$TOTP_TEST_STORE"
    fail() { echo "FAIL: $*" >&2; exit 1; }
    expect_rc() { want="$1"; shift; set +e; "$@" </dev/null >/dev/null 2>&1; got=$?; set -e
      [ "$got" = "$want" ] || fail "rc $got != $want: $*"; }

    # Contract drift: each declared flag and internal verb is a case arm in totp.
    for f in ${
      pkgs.lib.escapeShellArgs (
        pkgs.lib.unique (
          pkgs.lib.flatten (builtins.attrValues contract.totp.flags)
          ++ contract.totp.internalVerbs
          ++ contract.totp.verbs
        )
      )
    }; do
      # A case label: the name, preceded by indent or "| ", followed by ")" or " |".
      grep -qE -- "^ *([a-z_-]+ \\| )*''${f}( \\||\\))" ${totp}/bin/totp \
        || fail "contract names '$f' but totp has no case arm for it"
    done

    # RFC 6238 Appendix B seed (ASCII "12345678901234567890"), written the way
    # a site shows it: lower case, in groups of four.
    canon=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
    printf 'gezd gnbv gy3t qojq gezd gnbv gy3t qojq' | totp add example.com user@example.org
    [ "$(cat "$TOTP_TEST_STORE/totp:example.com:user_40example.org")" = "$canon" ] || fail "stored seed not normalised"
    # No --mirror: the seed is NOT handed back to the clipboard.
    [ ! -e "$TOTP_TEST_STORE/.clipboard" ] || fail "add re-copied the seed without --mirror"

    # Duplicate refused without --force; accepted with it. --mirror hands the key over.
    expect_rc 1 sh -c "printf %s $canon | totp add example.com user@example.org"
    printf %s "$canon" | totp add example.com user@example.org --force --mirror
    [ "$(cat "$TOTP_TEST_STORE/.clipboard")" = "$canon" ] || fail "--mirror did not hand the setup key to the clipboard"
    rm "$TOTP_TEST_STORE/.clipboard"

    # The SHIPPED build ignores $TOTP_NOW: its code matches the real clock (this
    # period or the next, if the boundary passes mid-test), never T=59's 287082.
    real="$(date +%s)"
    got="$(TOTP_NOW=59 ${totpShipped}/bin/totp code example.com user@example.org --print --no-clip 2>/dev/null)"
    a="$(printf %s "$canon" | oathtool --totp -b -N "@$real" -)"
    b="$(printf %s "$canon" | oathtool --totp -b -N "@$((real + 30))" -)"
    [ "$got" = "$a" ] || [ "$got" = "$b" ] || fail "shipped build honoured TOTP_NOW: $got"
    # …and its internal verb refuses a time far from the clock (no future codes).
    expect_rc 1 env TOTP_SEED="$canon" ${totpShipped}/bin/totp __gen 4102444800
    expect_rc 1 env TOTP_SEED="$canon" ${totpShipped}/bin/totp __gen

    # RFC 6238 SHA-1 vectors, low six digits (RFC 4226 5.3).
    for v in 59:287082 1111111109:081804 1111111111:050471 1234567890:005924 2000000000:279037 20000000000:353130; do
      t="''${v%%:*}"; want="''${v#*:}"
      got="$(TOTP_NOW="$t" totp code example.com user@example.org --print --no-clip 2>/dev/null)"
      [ "$got" = "$want" ] || fail "code at T=$t: $got != $want"
    done

    # Default `code`: clipboard only, nothing on stdout.
    o="$(TOTP_NOW=59 totp code example.com user@example.org 2>/dev/null)"
    [ -z "$o" ] || fail "code printed without --print"
    [ "$(cat "$TOTP_TEST_STORE/.clipboard")" = 287082 ] || fail "code not on the clipboard"

    # exec: code in $TOTP, seed NOT in the child's env. T=1234567890 has 30s left.
    got="$(TOTP_NOW=1234567890 totp exec example.com user@example.org -- sh -c '[ -z "''${TOTP_SEED:-}" ] && printf %s "$TOTP"')"
    [ "$got" = 005924 ] || fail "exec: $got"
    # T=59 has 1s left (< 5): exec waits and uses the T=60 period.
    want="$(printf %s "$canon" | oathtool --totp -b -N @60 -)"
    got="$(TOTP_NOW=59 totp exec example.com user@example.org -- sh -c 'printf %s "$TOTP"')"
    [ "$got" = "$want" ] || fail "exec did not roll to the next period: $got != $want"

    [ "$(totp ls)" = "example.com user@example.org" ] || fail "ls: $(totp ls)"

    # Encoding round-trip: '@', '+', '_' and ':' all go to _XX and come back in ls.
    printf %s "$canon" | totp add rt.example 'first.last+t_x:y@ex.org'
    [ -e "$TOTP_TEST_STORE/totp:rt.example:first.last_2Bt_5Fx_3Ay_40ex.org" ] || fail "encoded name: $(ls "$TOTP_TEST_STORE")"
    totp ls | grep -qxF 'rt.example first.last+t_x:y@ex.org' || fail "ls did not decode: $(totp ls)"
    [ "$(TOTP_NOW=59 totp code rt.example 'first.last+t_x:y@ex.org' --print --no-clip 2>/dev/null)" = 287082 ] || fail "code via encoded name"
    totp rm rt.example 'first.last+t_x:y@ex.org' --yes
    # '_' in an issuer is refused: the issuer is not encoded, so it must stay unambiguous.
    expect_rc 64 sh -c "printf %s $canon | totp add bad_issuer e@b.c"

    # otpauth:// via --from-clipboard: SHA1/6/30 accepted, anything else refused.
    printf 'otpauth://totp/Ex:a@b.c?secret=%s&issuer=Ex&algorithm=SHA1&digits=6&period=30' "$canon" > "$TOTP_TEST_STORE/.paste"
    totp add ex.org a@b.c --from-clipboard
    printf 'otpauth://totp/Ex:a@b.c?secret=%s&digits=8' "$canon" > "$TOTP_TEST_STORE/.paste"
    expect_rc 1 totp add ex.org d@b.c --from-clipboard
    [ ! -e "$TOTP_TEST_STORE/totp:ex.org:d_40b.c" ] || fail "refused URI was stored"

    # Refusals: bad key (1), bad names (64), no key source (64).
    expect_rc 1 sh -c 'printf not-base32 | totp add ex.org e@b.c'
    expect_rc 64 sh -c "printf %s $canon | totp add 'bad issuer' e@b.c"
    expect_rc 64 sh -c "printf %s $canon | totp add ex.org 'a b'"
    expect_rc 64 totp code ex.org a@b.c --no-clip
    expect_rc 64 totp exec ex.org a@b.c sh
    expect_rc 64 totp

    # rm: needs --yes without a terminal.
    expect_rc 64 totp rm ex.org a@b.c
    totp rm ex.org a@b.c --yes
    [ ! -e "$TOTP_TEST_STORE/totp:ex.org:a_40b.c" ] || fail "rm left the item"
    expect_rc 1 totp rm ex.org a@b.c --yes

    totp doctor
    echo ok > "$out"
  ''

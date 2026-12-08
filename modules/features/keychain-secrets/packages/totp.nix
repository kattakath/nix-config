# `totp <command> …` — RFC 6238 authenticator codes from seeds kept in the
# login Keychain, through the `secret` CLI (no second secret store).
#
# ENGINE: `oathtool` from nixpkgs `oath-toolkit` (OATH Toolkit). Vetted
# 2026-12-08 against RFC 6238 Appendix B before it was adopted: T=59 →
# 94287082, T=1111111109 → 07081804 (8 digits; the 6-digit codes below are the
# low six, RFC 4226 §5.3 `Snum mod 10^Digit`). Rejected: `ykman oath` (the seed
# lives on the YubiKey, which must be present, not in the Keychain), and
# ad-hoc TOTP CLIs (less adopted than OATH Toolkit, and each brings its own
# store, which would be a second copy of the seed).
#
# UPSTREAM-FIRST: grepped the pinned home-manager / nix-darwin modules for
# totp|oath|otp|authenticator: no option owns this. nixpkgs ships the engine
# (oathtool) and stores (pass-otp, gopass, ykman); none of them reads the
# macOS login Keychain, which is where every other secret on this Mac lives.
# Retire this when a Keychain-backed TOTP CLI with oathtool-grade adoption
# exists.
#
# THE SEED NEVER CROSSES argv OR stdout. `secret exec` puts it in the env of
# this same binary's hidden `__gen` / `__exec` verbs, which pipe it to
# `oathtool … -` (the `-` makes oathtool read the key from STDIN) and, for
# `exec`, UNSET it before the child runs.
#
# OPINIONATED: SHA-1, 6 digits, 30 s period, the defaults of RFC 6238 and of
# Google Authenticator. Almost every service issues exactly that. `add`
# refuses an otpauth:// URI with any other parameters rather than generating
# codes that would silently not match.
#
# EXIT CODES: 0 ok · 1 runtime failure (missing item, Keychain, oathtool,
# pasteboard) · 64 usage. `doctor`: 0 healthy, 1 broken.
#
# `secret`, `pb-conceal` and `pbpaste` are ARGUMENTS so that
# ../checks/totp-cli.nix can build this exact script against stubs and run it in
# the sandbox, which has no Keychain and no pasteboard.
{
  writeShellApplication,
  oath-toolkit,
  coreutils,
  gnugrep,
  gnused,
  secret,
  pb-conceal,
  pbpaste ? "/usr/bin/pbpaste",
  # true ONLY in ../checks/totp-cli.nix: honour $TOTP_NOW and skip the clock-skew
  # refusal, so the RFC vectors can run at fixed times. The installed build ignores
  # $TOTP_NOW, so no caller can mint a code for a future period.
  testClock ? false,
  # ../clipboard.nix: per-consumer pasteboard clear times.
  clipboard,
}:
writeShellApplication {
  name = "totp";
  runtimeInputs = [
    oath-toolkit
    coreutils
    gnugrep
    gnused
    secret
    pb-conceal
  ];
  text = ''
    # A non-interactive bash sources $BASH_ENV, the keychain-secrets loader, which
    # defines `secret` / `set-secret` SHELL FUNCTIONS. They would shadow the pinned
    # binaries below and route `secret set` to whatever `set-secret` the user's
    # PATH holds. Measured 2026-12-08: `totp doctor` reported `secret: secret`.
    unset -f secret set-secret 2>/dev/null || true
    self="${placeholder "out"}/bin/totp"
    period=30
    min_left=5

    usage() {
      printf '%s\n' \
        "usage: totp <command> [args]" \
        "  totp add  <issuer> <account> [--from-clipboard] [--force] [--mirror]" \
        "        store a setup key (stdin, --from-clipboard, or a hidden prompt);" \
        "        --mirror (humans only) then puts the KEY on the clipboard for Passwords.app" \
        "  totp code <issuer> <account> [--print] [--no-clip]" \
        "        current code to the clipboard (concealed, auto-cleared)" \
        "  totp exec <issuer> <account> -- CMD [ARGS]" \
        "        run CMD with the current code in \$TOTP (waits if <''${min_left}s left)" \
        "  totp ls                      list <issuer> <account> pairs" \
        "  totp rm   <issuer> <account> [--yes]" \
        "  totp doctor                  check oathtool, secret, the Keychain" \
        "" \
        "Keychain service: totp:<issuer>:<account> (via the 'secret' CLI)." \
        "Codes: SHA-1, 6 digits, 30 s (RFC 6238 defaults)." \
        "Exit: 0 ok, 1 failure, 64 usage." >&2
    }

    die() { echo "totp: $*" >&2; exit 1; }
    usage_die() { echo "totp: $*" >&2; usage; exit 64; }

    # The clock. Only the testClock build (the check) reads $TOTP_NOW.
    test_clock=${if testClock then "1" else "0"}
    if [ "$test_clock" = 1 ]; then
      now() { printf '%s' "''${TOTP_NOW:-$(date +%s)}"; }
    else
      now() { date +%s; }
    fi

    # The internal verbs take the time on ARGV (a timestamp is not secret) from
    # the outer verb, which read it once. Refuse a time more than one period from
    # the real clock: otherwise `secret exec TOTP_SEED=… -- totp __gen <future>`
    # would mint a code for later, the hole $TOTP_NOW used to be.
    inner_time() {
      local t="''${1:-}" real skew
      [[ "$t" =~ ^[0-9]+$ ]] || die "internal: missing time"
      if [ "$test_clock" != 1 ]; then
        real="$(date +%s)"
        skew=$((t > real ? t - real : real - t))
        [ "$skew" -le "$period" ] || die "internal: time is ''${skew}s from the clock; refusing"
      fi
      printf '%s' "$t"
    }

    # The account goes into secret's SERVICE, which allows only
    # [A-Za-z0-9_.:-] (../service-pattern.nix), but real accounts are e-mail
    # addresses. Encode every byte outside [A-Za-z0-9.-] as _XX (upper-case hex),
    # '_' included, so the mapping is reversible and `ls` shows the real name:
    # user@example.org -> user_40example.org. Same idea as RFC 3986
    # percent-encoding, with '_' because '%' is outside the grammar.
    enc() {
      local s="$1" out="" c h i
      local LC_ALL=C
      for ((i = 0; i < ''${#s}; i++)); do
        c="''${s:i:1}"
        case "$c" in
          [A-Za-z0-9.-]) out+="$c" ;;
          *)
            printf -v h '%02X' "'$c"
            out+="_''${h: -2}"
            ;;
        esac
      done
      printf '%s' "$out"
    }
    dec() {
      local s="$1" out="" h ch
      while [[ "$s" == *_* ]]; do
        out+="''${s%%_*}"
        s="''${s#*_}"
        h="''${s:0:2}"
        s="''${s:2}"
        printf -v ch '%b' "\\x$h"
        out+="$ch"
      done
      printf '%s' "$out$s"
    }

    # Validate the two name parts and print the Keychain service. The issuer
    # stays literal (a domain-like name, already inside the grammar); the
    # account is encoded by enc() above.
    service() {
      local issuer="$1" account="$2"
      printf '%s' "$issuer" | grep -qE '^[A-Za-z0-9.-]+$' \
        || usage_die "invalid issuer '$issuer' (allowed: A-Z a-z 0-9 . -)"
      [ -n "$account" ] || usage_die "missing <account>"
      case "$account" in
        *[[:space:]]*) usage_die "invalid account '$account' (no whitespace)" ;;
      esac
      printf 'totp:%s:%s' "$issuer" "$(enc "$account")"
    }

    exists() { secret ls | grep -qxF "$1"; }

    # Code from a seed on stdin, at time $1.
    gen_from_stdin() { oathtool --totp -b -N "@$1" -; }

    # Normalise a pasted setup key: otpauth:// URI or bare base32, any case,
    # spaces/dashes allowed. Prints the canonical base32 or fails.
    normalise() {
      local raw="$1" key
      case "$raw" in
        otpauth://totp/*)
          local q="''${raw#*\?}" p alg="" digits="" per=""
          key=""
          while [ -n "$q" ]; do
            p="''${q%%&*}"
            case "$p" in
              secret=*) key="''${p#secret=}" ;;
              algorithm=*) alg="''${p#algorithm=}" ;;
              digits=*) digits="''${p#digits=}" ;;
              period=*) per="''${p#period=}" ;;
            esac
            [ "$q" = "$p" ] && break
            q="''${q#*&}"
          done
          case "''${alg:-SHA1}" in SHA1 | sha1) ;; *) die "otpauth URI uses algorithm=$alg; totp supports SHA1 only" ;; esac
          [ "''${digits:-6}" = 6 ] || die "otpauth URI uses digits=$digits; totp supports 6 only"
          [ "''${per:-30}" = 30 ] || die "otpauth URI uses period=$per; totp supports 30 only"
          ;;
        otpauth://*) die "only otpauth://totp/ URIs are supported (HOTP is not)" ;;
        *) key="$raw" ;;
      esac
      key="$(printf '%s' "$key" | tr -d ' \t\r\n-' | tr '[:lower:]' '[:upper:]' | sed 's/=*$//')"
      printf '%s' "$key" | grep -qE '^[A-Z2-7]{16,}$' \
        || die "not a base32 setup key (expected >=16 chars of A-Z, 2-7)"
      printf '%s' "$key"
    }

    cmd="''${1:-}"
    [ "$#" -gt 0 ] && shift
    case "$cmd" in
      __gen)
        # Internal: reached only through `secret exec TOTP_SEED=…`. argv: <time>.
        [ -n "''${TOTP_SEED:-}" ] || die "__gen: no seed in the environment"
        t="$(inner_time "''${1:-}")"
        printf '%s' "$TOTP_SEED" | gen_from_stdin "$t"
        ;;
      __exec)
        # argv: <time> -- CMD…
        [ -n "''${TOTP_SEED:-}" ] || die "__exec: no seed in the environment"
        t="$(inner_time "''${1:-}")"
        shift
        [ "''${1:-}" = "--" ] && shift
        code="$(printf '%s' "$TOTP_SEED" | gen_from_stdin "$t")"
        unset TOTP_SEED
        export TOTP="$code"
        exec "$@"
        ;;
      __mirror)
        # `add --mirror`: the SEED to the pasteboard for Passwords.app, concealed
        # and auto-cleared. Never stdout.
        [ -n "''${TOTP_SEED:-}" ] || die "__mirror: no seed in the environment"
        printf '%s' "$TOTP_SEED" | pb-conceal --clear "''${TOTP_MIRROR_CLIP_TIME:-${toString clipboard.totpMirror}}" >/dev/null \
          || die "__mirror: pasteboard write failed"
        ;;

      add)
        from_clip=0
        force=0
        mirror=0
        args=()
        for a in "$@"; do
          case "$a" in
            --from-clipboard) from_clip=1 ;;
            --force) force=1 ;;
            --mirror) mirror=1 ;;
            -*) usage_die "add: unknown flag '$a'" ;;
            *) args+=("$a") ;;
          esac
        done
        [ "''${#args[@]}" -eq 2 ] || usage_die "add needs <issuer> <account>"
        svc="$(service "''${args[0]}" "''${args[1]}")"
        if exists "$svc" && [ "$force" -ne 1 ]; then
          die "$svc already exists; pass --force to replace it (the old seed is lost)"
        fi
        if [ "$from_clip" -eq 1 ]; then
          raw="$("${pbpaste}")"
        elif [ ! -t 0 ]; then
          raw="$(cat)"
        elif [ -t 2 ]; then
          printf 'Setup key for %s: ' "$svc" >&2
          IFS= read -rs raw
          printf '\n' >&2
        else
          usage_die "add: no key — pipe it in, pass --from-clipboard, or run in a terminal"
        fi
        [ -n "$raw" ] || die "add: empty key; nothing stored"
        key="$(normalise "$raw")"
        raw=""
        # Pre-check: oathtool must accept the key before anything is stored.
        t="$(now)"
        want="$(printf '%s' "$key" | gen_from_stdin "$t")" || die "add: oathtool rejected the key; nothing stored"
        printf '%s' "$key" | secret set --no-export "$svc" >/dev/null || die "add: secret set failed"
        key=""
        # Self-check through the STORED copy, the same path `code` uses. The
        # code is compared, never printed.
        got="$(secret exec TOTP_SEED="$svc" -- "$self" __gen "$t")" || die "add: stored, but reading it back failed"
        [ "$got" = "$want" ] || die "add: stored, but the read-back code does not match; run 'totp rm' and retry"
        want=""
        got=""
        echo "totp: stored $svc (self-check passed)." >&2
        # The seed is NOT re-copied by default: the human already copied it, and a
        # second copy is a second window. --mirror is the opt-in for Passwords.app.
        if [ "$mirror" -eq 1 ]; then
          secret exec TOTP_SEED="$svc" -- "$self" __mirror || die "add: stored, but the clipboard handoff failed"
          echo "totp: the SETUP KEY is on the clipboard (concealed, clears in ''${TOTP_MIRROR_CLIP_TIME:-${toString clipboard.totpMirror}}s); paste it into Passwords.app > Verification Code." >&2
        fi
        ;;

      code)
        print=0
        clip=1
        args=()
        for a in "$@"; do
          case "$a" in
            --print) print=1 ;;
            --no-clip) clip=0 ;;
            -*) usage_die "code: unknown flag '$a'" ;;
            *) args+=("$a") ;;
          esac
        done
        [ "''${#args[@]}" -eq 2 ] || usage_die "code needs <issuer> <account>"
        [ "$print" -eq 1 ] || [ "$clip" -eq 1 ] || usage_die "code: --no-clip without --print does nothing"
        svc="$(service "''${args[0]}" "''${args[1]}")"
        t="$(now)"
        left=$((period - t % period))
        code="$(secret exec TOTP_SEED="$svc" -- "$self" __gen "$t")" || die "code: no usable seed for $svc"
        if [ "$clip" -eq 1 ]; then
          clip_time="''${TOTP_CLIP_TIME:-${toString clipboard.totpCode}}"
          printf '%s' "$code" | pb-conceal --clear "$clip_time" >/dev/null || die "code: pasteboard write failed"
          echo "totp: $svc code copied (concealed, clears in ''${clip_time}s); ''${left}s left in this period." >&2
        else
          echo "totp: $svc; ''${left}s left in this period." >&2
        fi
        [ "$print" -eq 1 ] && printf '%s\n' "$code"
        code=""
        ;;

      exec)
        [ "$#" -ge 2 ] || usage_die "exec needs <issuer> <account> -- CMD"
        svc="$(service "$1" "$2")"
        shift 2
        [ "''${1:-}" = "--" ] || usage_die "exec: expected '--' before CMD"
        shift
        [ "$#" -gt 0 ] || usage_die "exec: missing CMD"
        t="$(now)"
        left=$((period - t % period))
        if [ "$left" -lt "$min_left" ]; then
          echo "totp: ''${left}s left in this period; waiting for the next code." >&2
          sleep "$left"
          t=$((t + left))
        fi
        exec secret exec TOTP_SEED="$svc" -- "$self" __exec "$t" -- "$@"
        ;;

      ls | list)
        [ "$#" -eq 0 ] || usage_die "ls takes no arguments"
        secret ls | sed -n 's/^totp:\([^:]*\):\(.*\)$/\1 \2/p' | while read -r i a || [ -n "$i" ]; do
          printf '%s %s\n' "$i" "$(dec "$a")"
        done
        ;;

      rm)
        yes=0
        args=()
        for a in "$@"; do
          case "$a" in
            --yes) yes=1 ;;
            -*) usage_die "rm: unknown flag '$a'" ;;
            *) args+=("$a") ;;
          esac
        done
        [ "''${#args[@]}" -eq 2 ] || usage_die "rm needs <issuer> <account>"
        svc="$(service "''${args[0]}" "''${args[1]}")"
        exists "$svc" || die "rm: no such item $svc"
        if [ "$yes" -ne 1 ]; then
          [ -t 0 ] || usage_die "rm: not a terminal; pass --yes to confirm deleting $svc"
          printf 'Delete %s? The seed cannot be recovered. [y/N] ' "$svc" >&2
          IFS= read -r ans
          case "$ans" in y | Y | yes) ;; *) die "rm: cancelled" ;; esac
        fi
        secret rm "$svc"
        ;;

      doctor)
        rc=0
        ok() { echo "ok   $*"; }
        bad() { echo "FAIL $*"; rc=1; }
        if v="$(oathtool --version 2>/dev/null | head -1)"; then ok "$v"; else bad "oathtool missing"; fi
        for b in secret pb-conceal; do
          if p="$(command -v "$b")"; then ok "$b: $p"; else bad "$b missing"; fi
        done
        # RFC 6238 Appendix B, SHA-1, T=59, low six digits of 94287082.
        if [ "$(printf '%s' GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ | gen_from_stdin 59)" = 287082 ]; then
          ok "RFC 6238 vector (T=59) matches"
        else
          bad "RFC 6238 vector (T=59) does not match"
        fi
        if n="$(secret ls 2>/dev/null)"; then
          ok "Keychain index readable ($(printf '%s\n' "$n" | grep -c '^totp:' || true) totp item(s))"
        else
          bad "Keychain index unreadable ('secret ls' failed)"
        fi
        exit "$rc"
        ;;

      -h | --help | help) usage ;;
      "") usage; exit 64 ;;
      *) usage_die "unknown command '$cmd'" ;;
    esac
  '';
}

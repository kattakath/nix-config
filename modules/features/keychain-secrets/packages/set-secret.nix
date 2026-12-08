# `set-secret <SERVICE> [VALUE]` — store a secret in the macOS login Keychain
# (encrypted at rest) and register it so every shell exports it. The inverse is
# `set-secret --remove <SERVICE> [--force]` (delete the item + unregister from the
# index). A removal first runs the READER SCAN below and refuses when anything still
# names the item, unless `--force`. `secret rm` and both shell functions reach this
# one branch, so the scan has one home. macOS-ONLY. What never reaches the Nix store or git: this capsule's module.nix
# header.
#
# A companion shell FUNCTION the home-manager module wraps this binary so a
# `set-secret KEY VALUE` at the prompt ALSO exports the value into the CURRENT
# shell immediately; new login shells load every registered secret via the
# export loop in that same module. Run bare (`nix run .#set-secret`) it only
# persists — a child process cannot mutate its parent shell's environment.
#
# Managed items (login Keychain, account = `id -un`):
#   service = <SERVICE>             -> the secret value
#   service = __set_secret_index__  -> space-separated INDEX, read by the loader
#
# ===========================================================================
# THE INDEX GRAMMAR — canonical definition. Every file citing this block
# parses it; they MUST agree or the store silently mis-reads.
#
#   index := token (" " token)*
#   token := ENV "=" SERVICE    exported into every shell as $ENV
#          |     "=" SERVICE    stored, NEVER exported (on-demand only)
#          |         SERVICE    legacy self-binding: exported as $SERVICE
#
#   SERVICE := [A-Za-z_][A-Za-z0-9_.:-]*   (may contain ':' and '.')
#   ENV     := [A-Za-z_][A-Za-z0-9_]*      (must be a shell identifier)
#
# Split ENV/SERVICE on the FIRST '=' (''${tok%%=*} / ''${tok#*=}), so a SERVICE
# may itself contain '='. Tokens never contain a space, and the index must stay
# newline-free: `security -w` returns any value containing a newline as HEX,
# which would corrupt it.
#
# WHY the separate ENV binding. Before this, the Keychain service name WAS the
# env var name, so the store could hold exactly one credential per provider —
# you could not keep, say, a full-scope and a read-only gitlab.com token side by
# side, because both wanted to be $GITLAB_TOKEN. Naming items
# `<tool>:<host>:<kind>` (the convention GitLab's own CLI uses in this very
# keychain — `glab:gitlab.com:token`, `:job_token`, `:oauth2_refresh_token`)
# makes per-audience, per-privilege credentials expressible, and the ENV column
# is what re-attaches them to consumers that still read an env var.
#
# The second thing it buys: a token with NO env binding is stored but never
# ambient. That is a per-secret answer to this module's own security caveat
# (secrets readable via `env` by any process in the tree, AI agents included) —
# high-privilege credentials can now be read only on demand, by the one wrapper
# that needs them.
#
# Prior art for the shape: 1Password's `op://vault/item/field` + `op run
# --env-file` is the same split (hierarchical id, explicit env binding), as is
# `pass`'s directory tree. This is that pattern on the one store macOS gives a
# shell.
# ===========================================================================
#
# Testing / advanced: export SET_SECRET_KEYCHAIN=/path/to.keychain to target a
# keychain other than the default login one.
{
  writeShellApplication,
  coreutils,
  gnugrep,
  findutils,
  git,
  indexService,
  indexGrammar,
  keychainWrite,
  envPattern,
  fence,
  # SERVICE's pattern, one binding (service-pattern.nix, passed down like indexService).
  servicePattern,
}:
writeShellApplication {
  name = "set-secret";
  # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path
  # (audited 2026-11-28; findutils + git added 2026-12-04 for the reader scan).
  inheritPath = false;
  runtimeInputs = [
    coreutils
    gnugrep
    findutils
    git
  ];
  text = ''
    security=/usr/bin/security
    account="$(id -un)"
    index_service="${indexService}"

    # Optional non-default keychain (positional trailing arg to `security`).
    kc=()
    if [ -n "''${SET_SECRET_KEYCHAIN:-}" ]; then
      kc=("$SET_SECRET_KEYCHAIN")
    fi

    usage() {
      printf '%s\n' \
        "usage: set-secret [--env ENV | --no-export] <SERVICE> [VALUE]" \
        "       set-secret --remove <SERVICE> [--force]   (aliases: -r, -f)" \
        "  --remove refuses while a reader still names SERVICE; --force deletes anyway." \
        "  Stores the value under SERVICE in the macOS login Keychain (encrypted" \
        "  at rest) and registers it so every shell exports it as \$ENV." \
        "" \
        "  SERVICE  ${servicePattern}  e.g. glab:gitlab.com:token" \
        "  --env    bind to this env var instead of SERVICE" \
        "  --no-export  store it, but never make it ambient (on-demand only)" \
        "" \
        "  ENV defaults to SERVICE when SERVICE is a valid shell identifier," \
        "  and to none otherwise — so a ':'-shaped name is opt-in to export." \
        "  Omit VALUE for a hidden prompt." >&2
    }

    valid_service() { printf '%s' "$1" | grep -qE '^${servicePattern}$'; }
    valid_env() { printf '%s' "$1" | grep -qE '^${envPattern}$'; }

    # The parser for THE INDEX GRAMMAR above (../index-grammar.nix, passed down).
    ${indexGrammar}
    ${keychainWrite}
    ${fence}

    if [ "''${1:-}" = "-h" ] || [ "''${1:-}" = "--help" ]; then
      usage
      exit 0
    fi

    # --remove/-r <SERVICE>: delete the Keychain item (idempotent — ignore "not
    # found") AND unregister it from the index, rebuilding the space-separated
    # list without the token whose SERVICE half matches. The inverse of the add
    # path; fixes index/Keychain drift.
    if [ "''${1:-}" = "--remove" ] || [ "''${1:-}" = "-r" ]; then
      shift
      key=""
      force=0
      for a in "$@"; do
        case "$a" in
          --force | -f) force=1 ;;
          *) key="$a" ;;
        esac
      done
      if [ -z "$key" ]; then
        echo "set-secret: --remove needs <SERVICE>. usage: set-secret --remove <SERVICE> [--force]" >&2
        exit 1
      fi
      if ! valid_service "$key"; then
        echo "set-secret: invalid SERVICE '$key' (must match ${servicePattern})" >&2
        exit 1
      fi

      # THE READER SCAN (CANON-32, 2026-12-04). A deletion is safe only when nothing
      # still names the item; a manual five-place grep missed the Drive-side configs
      # once and a project's runs stopped. It greps the item NAME, and the env var
      # the index binds it to, never the value. It prints LOCATIONS only (path:line):
      # a matching line can itself hold a value, so line content is always dropped.
      bound_env=""
      rest="$(read_index)"
      while [ -n "$rest" ]; do
        t="''${rest%% *}"
        rest="''${rest#"$t"}"
        rest="''${rest# }"
        [ -n "$t" ] || continue
        [ "$(tok_service "$t")" = "$key" ] && bound_env="$(tok_env "$t")"
      done
      pats=(-e "$key")
      if [ -n "$bound_env" ] && [ "$bound_env" != "$key" ]; then pats+=(-e "$bound_env"); fi
      refs_file="''${SECRETS_REFS_FILE:-''${XDG_CONFIG_HOME:-$HOME/.config}/secrets/refs.tsv}"
      # grep -R --null prints "PATH\0LINE:CONTENT\n"; keep PATH:LINE.
      grep_dir() { # grep_dir KIND DIR
        grep -RIFwn --null "''${pats[@]}" -- "$2" 2>/dev/null |
          while IFS= read -r -d "" f && IFS= read -r rest; do
            # The store's own backup manifest lists every backed-up name; not a reader.
            [ "$f" = "$refs_file" ] && continue
            printf '  %-7s %s:%s\n' "$1" "$f" "''${rest%%:*}"
          done || true
      }
      scan() {
        if [ -n "$bound_env" ]; then
          printf "  %-7s the index exports it as \$%s in every shell\n" binding "$bound_env"
        fi
        # 1. every repo under ~/Developer, at its committed HEAD. git grep --null
        #    prints "HEAD:PATH\0LINE\0CONTENT\n".
        if [ -d "$HOME/Developer" ]; then
          find "$HOME/Developer" -mindepth 2 -maxdepth 6 \
            \( -path '*/.claude/worktrees' -o -name node_modules \) -prune -o \
            -name .git -print0 -prune 2>/dev/null |
            while IFS= read -r -d "" g; do
              r="''${g%/.git}"
              git -C "$r" grep -IFwn --null "''${pats[@]}" HEAD -- 2>/dev/null |
                while IFS= read -r -d "" f && IFS= read -r -d "" ln && IFS= read -r _; do
                  printf '  %-7s %s/%s:%s\n' repo "$r" "''${f#HEAD:}" "$ln"
                done || true
            done || true
        fi
        # 2. launchd agents  3. ~/.config  4. the operator's extra dirs (Drive configs)
        [ -d "$HOME/Library/LaunchAgents" ] && grep_dir plist "$HOME/Library/LaunchAgents"
        [ -d "$HOME/.config" ] && grep_dir config "$HOME/.config"
        # The env var wins; unset, the hand-placed file (one dir per line, `#` comments) is read,
        # so new shells and non-interactive agents get the same list. No path lives in the repo.
        rdfile="''${XDG_CONFIG_HOME:-$HOME/.config}/secret/reader-dirs"
        if [ -z "''${SECRET_READER_DIRS:-}" ] && [ -r "$rdfile" ]; then
          SECRET_READER_DIRS="$(grep -v -E '^[[:space:]]*(#|$)' "$rdfile" | paste -s -d: -)"
        fi
        if [ -n "''${SECRET_READER_DIRS:-}" ]; then
          IFS=: read -r -a extra <<<"$SECRET_READER_DIRS"
          for d in "''${extra[@]}"; do
            [ -n "$d" ] || continue
            if [ -d "$d" ]; then grep_dir dir "$d"; else echo "set-secret: NOT scanned (missing): $d" >&2; fi
          done
        else
          echo "set-secret: NOT scanned: Drive project configs (SECRET_READER_DIRS is unset and ~/.config/secret/reader-dirs is absent; docs/secrets-and-keychain.md)" >&2
        fi
        return 0
      }
      readers="$(scan)"
      echo "set-secret: NOT scanned: the GCP backup. Check it with 'secrets-status --all'." >&2
      if [ -n "$readers" ]; then
        n="$(printf '%s\n' "$readers" | wc -l | tr -d ' ')"
        if [ "$force" = 1 ]; then
          echo "set-secret: WARNING: $key still has $n reader reference(s); --force deletes it anyway:" >&2
          printf '%s\n' "$readers" >&2
        else
          echo "set-secret: REFUSED: $key still has $n reader reference(s):" >&2
          printf '%s\n' "$readers" >&2
          echo "set-secret: nothing deleted. Remove the readers first, or re-run with --force." >&2
          exit 3
        fi
      fi

      "$security" delete-generic-password -a "$account" -s "$key" "''${kc[@]}" >/dev/null 2>&1 || true
      index="$(read_index)"
      new_index=""
      rest="$index"
      while [ -n "$rest" ]; do
        k="''${rest%% *}"
        rest="''${rest#"$k"}"
        rest="''${rest# }"
        [ -n "$k" ] || continue
        [ "$(tok_service "$k")" = "$key" ] && continue
        if [ -n "$new_index" ]; then new_index="$new_index $k"; else new_index="$k"; fi
      done
      kc_put "$index_service" "$new_index"
      echo "set-secret: removed $key (Keychain item deleted if present; unregistered from index)."
      exit 0
    fi

    # --env ENV / --no-export must precede SERVICE.
    env_name=""
    env_set=0
    while true; do
      case "''${1:-}" in
        --env)
          env_name="''${2:-}"
          env_set=1
          if [ -z "$env_name" ]; then
            echo "set-secret: --env needs a name." >&2
            exit 1
          fi
          shift 2
          ;;
        --no-export)
          env_name=""
          env_set=1
          shift
          ;;
        *) break ;;
      esac
    done

    key="''${1:-}"
    if [ -z "$key" ]; then
      echo "set-secret: missing <SERVICE>. usage: set-secret [--env ENV] <SERVICE> [VALUE]" >&2
      exit 1
    fi
    if ! valid_service "$key"; then
      echo "set-secret: invalid SERVICE '$key' (must match ${servicePattern})" >&2
      exit 1
    fi

    # Default binding: SERVICE itself when it is a usable shell identifier
    # (keeps every pre-existing FLAT_NAME working untouched), otherwise none —
    # so a ':'-shaped name never becomes ambient by accident.
    if [ "$env_set" -eq 0 ]; then
      if valid_env "$key"; then env_name="$key"; else env_name=""; fi
    fi
    if [ -n "$env_name" ] && ! valid_env "$env_name"; then
      echo "set-secret: invalid ENV '$env_name' (must match ${envPattern})" >&2
      exit 1
    fi
    # A reserved prefix (../reserved-prefixes.nix, ambient = false) is never
    # exported. ':' names already get no default binding, so only --env reaches here.
    if [ -n "$env_name" ] && no_ambient "$key"; then
      echo "set-secret: '$key' may never be exported (reserved prefix); drop --env." >&2
      exit 1
    fi

    if [ "$#" -ge 2 ]; then
      value="$2"
    elif [ ! -t 0 ]; then
      # Piped stdin — `docker login --password-stdin` semantics, and the ONLY way
      # to set a secret without it passing through a shell history, an argv, or
      # this session's transcript. `pbpaste | secret set KEY` is the intended use.
      #
      # Read ALL of stdin rather than `read`: `read` needs a delimiter and
      # returns 1 on a bare EOF, which under `set -e` aborted the command and
      # stored NOTHING while printing a prompt that looked like success. pbpaste
      # emits no trailing newline, so that was the common case, not the edge one.
      value="$(cat)"
    else
      # Interactive: read it hidden so it never hits history/ps.
      printf 'Value for %s: ' "$key" >&2
      IFS= read -rs value
      printf '\n' >&2
    fi
    if [ -z "$value" ]; then
      echo "set-secret: empty value; nothing stored." >&2
      exit 1
    fi
    # Refuse an embedded CR/LF BEFORE storing. `security find-generic-password -w`
    # returns data holding a non-printable byte HEX-ENCODED, so every reader
    # (`secret exec`, the loader, `-w` wrappers) would get a hex string, never the
    # value. Measured 2026-10-26: a 108-char token copied off a WRAPPED terminal line
    # stored as 109 bytes and read back as 220 hex chars -> API 401. The old order
    # stored it first and only then failed the round-trip, leaving the bad value in.
    case "$value" in
      *$'\n'* | *$'\r'*)
        echo "set-secret: value contains a line break; nothing stored." >&2
        echo "  The Keychain would hand it back hex-encoded. If a long token wrapped" >&2
        printf "%s\n" "  when copied, strip it: pbpaste | tr -d '\\r\\n' | secret set ..." >&2
        exit 1
        ;;
    esac

    # Store the secret encrypted. -U updates the item in place if it exists.
    kc_put "$key" "$value"

    # Register in the index, replacing any existing token for this SERVICE so a
    # re-set can CHANGE the binding. A legacy bare token is rewritten to the
    # explicit ENV=SERVICE form on its next set.
    if [ -n "$env_name" ]; then token="$env_name=$key"; else token="=$key"; fi
    index="$(read_index)"
    new_index=""
    rest="$index"
    while [ -n "$rest" ]; do
      k="''${rest%% *}"
      rest="''${rest#"$k"}"
      rest="''${rest# }"
      [ -n "$k" ] || continue
      [ "$(tok_service "$k")" = "$key" ] && continue
      if [ -n "$new_index" ]; then new_index="$new_index $k"; else new_index="$k"; fi
    done
    if [ -n "$new_index" ]; then new_index="$new_index $token"; else new_index="$token"; fi
    if [ "$new_index" != "$index" ]; then
      kc_put "$index_service" "$new_index"
    fi

    # Verify the value round-trips back out of the Keychain.
    got="$("$security" find-generic-password -a "$account" -s "$key" -w "''${kc[@]}" 2>/dev/null || true)"
    if [ "$got" != "$value" ]; then
      echo "set-secret: WARNING — $key did not round-trip out of the Keychain (a non-printable byte reads back hex-encoded)." >&2
      exit 1
    fi
    # Report LENGTH, never a prefix. The old message printed the first four
    # characters as "proof of round-trip" — a deliberate, unavoidable four-byte
    # disclosure into the terminal and this session's transcript on every single
    # set. Length proves the round-trip just as well and discloses nothing.
    if [ -n "$env_name" ]; then
      echo "set-secret: stored $key -> \$$env_name (len=''${#got})."
    else
      echo "set-secret: stored $key (NOT exported; use 'secret copy $key') (len=''${#got})."
    fi
  '';
}

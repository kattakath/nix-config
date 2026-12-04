# The WRITE / RECOVERY side of the Keychain store (ADR-004, Phase 2): four operator-invoked
# CLIs that make GCP Secret Manager the durable source of truth and the login Keychain a
# fast local cache. Nothing about the READ side changes — `secret exec`, Touch ID
# prompts and the index grammar are untouched.
#
#   secrets-status     EXCEPTIONS ONLY (drift, missing, un-mirrored remote secrets) + one summary
#                      line; --all prints the full table. Compares hashes, never values
#   secrets-rehydrate  pull every prefixed secret from Secret Manager into the Keychain
#   secrets-push       push ONE Keychain item to Secret Manager (never bulk); capped, keeps 1 version;
#                      --count prints the billable-version count the cap reads, writes nothing
#   secrets-resolve    print ONE value to stdout — the `mode = "reference"` runtime helper
#
# CONFIG IS READ AT RUNTIME, NOT BAKED. These derivations carry no project id, prefix or
# names, so the flake's perSystem `packages` and the home-manager module install the SAME
# drvs (the capsule's standing rule, see flake-module.nix). The loader exports the knobs
# when `local.keychainSecrets.backend.type != "none"`:
#     SECRETS_BACKEND          none|gcp            (unset ⇒ none: every command is offline)
#     SECRETS_BACKEND_PROJECT  GCP project id      (unset ⇒ `gcloud config get-value project`)
#     SECRETS_BACKEND_PREFIX   secret-id prefix    (unset ⇒ fleet-)
#     SECRETS_REFS_FILE        the local manifest  (unset ⇒ ~/.config/secrets/refs.tsv)
# so the PROJECT ID never has to be a Nix string in this public repo (ADR-004 §8.2).
#
# THE REFERENCE. A Secret Manager id may only contain [A-Za-z0-9_-] (gcloud secrets create
# --help), so `<prefix>/<service>/<account>` cannot be spelled literally. The id is
# sanitize("<prefix><service>") — every other character becomes `_` — and the exact SERVICE,
# ENV binding, account and mode ride on the secret as ANNOTATIONS, which is what rehydrate
# reads back. So the mapping is derivable in both directions and nothing has to be stored to
# make a fresh Mac work. The local manifest (refs.tsv: SERVICE REF MODE ENV, 0600, outside
# Nix and git) is a CACHE of that mapping plus the one thing that is not derivable: an
# operator's explicit override of a ref. `secrets-push --ref` writes such an override.
#
# `mode = "reference"`: the value is NOT cached in the Keychain and NOT exported; the loader
# exports `<ENV>_REF=<ref>` from the manifest instead, and the consuming tool calls
# `secrets-resolve "$<ENV>_REF"` when it actually needs the value. A bare resource name in an
# agent transcript is a pointer, useless without an SSO identity to dereference it.
#
# UPSTREAM FIRST (2026-09-20):
#   * gcloud comes from PATH, not runtimeInputs: the Mac installs the `gcloud-cli` Homebrew
#     cask (hosts/macos.nix) so `gcloud components` works; nixpkgs' google-cloud-sdk is a
#     ~1 GB second copy. A missing gcloud is a clear error, not a silent skip.
#   * The Keychain writer is `set-secret`, so rehydrate never
#     touches `__set_secret_index__` itself and `-U` already updates an item in place; there
#     is no delete-then-add here because the capsule's writer already solved that.
#   * Community tools considered: `teller` (tellerops) syncs Secret Manager → env/files but
#     not the macOS Keychain and knows nothing of this store's index; `chamber` is SSM-only;
#     `envchain` was already declined in module.nix. Custom, for the Keychain/index half only —
#     the cloud half is plain `gcloud secrets …`.
#
# NEVER RUN BY ACTIVATION. Enforced by ast-grep/rules/activation-must-not-touch-secrets.yml
# and the capsule's `keychain-secrets-backend-inert` check.
{
  writeShellApplication,
  coreutils,
  gnugrep,
  gawk,
  openssl,
  set-secret,
  secret,
  indexService,
  indexGrammar,
  freeTierVersions,
}:
let
  common = ''
    security=/usr/bin/security
    account="$(/usr/bin/id -un)"
    index_service="${indexService}"
    kc=()
    if [ -n "''${SET_SECRET_KEYCHAIN:-}" ]; then kc=("$SET_SECRET_KEYCHAIN"); fi

    backend="''${SECRETS_BACKEND:-none}"
    prefix="''${SECRETS_BACKEND_PREFIX:-fleet-}"
    refs="''${SECRETS_REFS_FILE:-''${XDG_CONFIG_HOME:-$HOME/.config}/secrets/refs.tsv}"

    die() { echo "$me: $*" >&2; exit 1; }

    require_backend() {
      if [ "$backend" = none ]; then
        die "no secret backend is configured (local.keychainSecrets.backend.type = \"none\"). The login Keychain is the ONLY copy of your secrets — back it up yourself. Set backend.type = \"gcp\" and re-activate to enable Secret Manager."
      fi
      [ "$backend" = gcp ] || die "backend '$backend' is not implemented (only gcp is)."
      command -v gcloud >/dev/null 2>&1 || die "gcloud is not on PATH (hosts/macos.nix installs the gcloud-cli cask)."
    }
    require_session() {
      gcloud auth print-access-token >/dev/null 2>&1 \
        || die "no active gcloud SSO session. Run:  gcloud auth login   (then retry)"
    }
    project() {
      if [ -n "''${SECRETS_BACKEND_PROJECT:-}" ]; then printf '%s' "$SECRETS_BACKEND_PROJECT"; return; fi
      p="$(gcloud config get-value project 2>/dev/null || true)"
      [ -n "$p" ] || die "no GCP project: set SECRETS_BACKEND_PROJECT (local.keychainSecrets.backend.project) or 'gcloud config set project <id>'."
      printf '%s' "$p"
    }
    # Secret Manager ids: [A-Za-z0-9_-], max 255. Everything else → '_'.
    sanitize() { printf '%s' "$1" | tr -c 'A-Za-z0-9_-' '_' | cut -c1-255; }
    sha() { openssl dgst -sha256 | awk '{print $NF}'; }

    # ---- the index grammar (canonical definition: packages/set-secret.nix) ------------
    ${indexGrammar}
    # Emit "SERVICE<TAB>ENV" per indexed item (ENV empty when unbound).
    index_rows() {
      rest="$(read_index)"
      while [ -n "$rest" ]; do
        t="''${rest%% *}"; rest="''${rest#"$t"}"; rest="''${rest# }"
        [ -n "$t" ] || continue
        printf '%s\t%s\n' "$(tok_service "$t")" "$(tok_env "$t")"
      done
    }
    # awk must DRAIN the pipe, not `exit` on the match: an early exit leaves index_rows
    # writing into a closed pipe, SIGPIPE + pipefail kill the script with 141 and no
    # message, and only the LAST indexed item ever survived (measured 2026-10-17).
    bound_env() { index_rows | awk -F'\t' -v s="$1" '$1==s && !f {print $2; f=1}'; }

    # ---- the local manifest: SERVICE  REF  MODE  ENV  (tab-separated, 0600) --------------
    manifest_get() { # manifest_get SERVICE COLUMN(2..4)
      [ -r "$refs" ] || return 0
      awk -F'\t' -v s="$1" -v c="$2" '$1==s {print $c; exit}' "$refs"
    }
    manifest_put() { # manifest_put SERVICE REF MODE ENV — idempotent line replacement
      mkdir -p "$(dirname "$refs")"
      tmp="$(mktemp "$(dirname "$refs")/.refs.XXXXXX")"
      { [ -r "$refs" ] && awk -F'\t' -v s="$1" '$1!=s' "$refs"; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; } | sort > "$tmp"
      chmod 600 "$tmp"; mv "$tmp" "$refs"
    }
    ref_for() { # SERVICE -> full resource name (manifest override, else derived)
      r="$(manifest_get "$1" 2)"
      if [ -n "$r" ]; then printf '%s' "$r"; else printf 'projects/%s/secrets/%s' "$(project)" "$(sanitize "$prefix$1")"; fi
    }
    mode_for() { m="$(manifest_get "$1" 3)"; printf '%s' "''${m:-cached}"; }
    secret_id() { printf '%s' "''${1##*/}"; }
    # Both *_sha helpers FETCH first and hash second. Piped straight into `sha`, a failed
    # read (NOT_FOUND, a missing Keychain item) hashed EMPTY input — sha256("") — which is
    # never empty, so `remote-missing` / `local-missing` / rehydrate's "no accessible
    # version" were dead code and every never-pushed secret read DRIFT (2026-12-03). The value
    # lives only in a function-local variable; printf is a builtin, so it never reaches an
    # argv or a file. `$(…)` drops trailing LFs and `tr` the rest: the same bytes as before.
    # checks/backend-cli.nix runs both against stubs.
    remote_sha() { # ID -> sha of latest version, or EMPTY when absent/unreadable
      local v
      v="$(gcloud --quiet secrets versions access latest --secret="$1" --project="$(project)" 2>/dev/null)" || return 0
      printf '%s' "$v" | tr -d '\n' | sha
    }
    # List this store's secret names, or die with gcloud's own first error line (API
    # disabled, no permission, wrong project). `--quiet` so gcloud can never PROMPT
    # ("enable the API?") from inside a script — a prompt is a hang under launchd and a
    # hidden y/N in a log. Measured 2026-09-20: without it, a disabled API prompted and the
    # run then reported "0 written" with exit 0 — a false success.
    list_secrets() { # gcloud secrets list ARGS…, or die with gcloud's first error line
      errf="$(mktemp)"
      if ! gcloud --quiet secrets list --project="$(project)" "$@" 2>"$errf"; then
        first="$(grep -m1 -E 'ERROR|not enabled|permission' "$errf" || head -1 "$errf")"; rm -f "$errf"
        die "cannot list secrets in project $(project): $first"
      fi
      rm -f "$errf"
    }
    list_remote() { list_secrets --filter="name~/secrets/$prefix" --format='value(name)'; }
    local_sha() { # SERVICE -> sha of the Keychain value, or EMPTY when absent/unreadable
      local v
      v="$("$security" find-generic-password -a "$account" -s "$1" -w "''${kc[@]}" 2>/dev/null)" || return 0
      printf '%s' "$v" | tr -d '\n' | sha
    }
  '';

  mk =
    name: text:
    writeShellApplication {
      inherit name;
      runtimeInputs = [
        coreutils
        gnugrep
        gawk
        openssl
        set-secret
        secret
      ];
      text = ''
        me=${name}
        ${common}
        ${text}
      '';
    };
in
{
  secrets-status = mk "secrets-status" ''
    usage() {
      printf '%s\n' \
        "usage: secrets-status [--all] [--offline]" \
        "  EXCEPTIONS ONLY by default: a row only for what needs action, then ONE summary" \
        "  line. An exception is (a) a backed-up item (its secret exists in Secret Manager," \
        "  or the manifest holds a ref for it) whose Keychain value differs (DRIFT), whose" \
        "  Keychain item is gone (local-missing), whose secret is gone (remote-missing) or" \
        "  cannot be read (unreadable); (b) a secret ANYWHERE in the project with no" \
        "  Keychain item (remote-only), unless it is reference-mode or carries the" \
        "  annotation keychain=none (never meant for the Keychain, e.g. a terranix-owned" \
        "  secret). A Keychain-only item is normal and silent: only what cannot be" \
        "  re-issued is pushed. --all prints every row; run it before wiping a Mac, since" \
        "  it is the view that shows what has NO durable copy. Values are compared by" \
        "  sha256, never printed. --offline (or no backend) touches no network; only a" \
        "  backed-up item missing from the Keychain is detectable then." \
        "  exit: 0 no exception; 2 exceptions listed; 1 could not check (no session," \
        "  gcloud failed, an unreadable secret); 64 usage." >&2
    }
    all=0; offline=0
    while [ "$#" -gt 0 ]; do
      case "$1" in -h|--help) usage; exit 0 ;; --all) all=1 ;; --offline) offline=1 ;; *) usage; exit 64 ;; esac
      shift
    done
    online=0; remote=""
    if [ "$backend" = gcp ] && [ "$offline" -eq 0 ]; then
      require_backend; require_session; online=1
      # The WHOLE project, not just the prefix: (b) asks which secrets have no Keychain
      # item, and another tool's secret is exactly that. One call carries every field a
      # row needs; a failed listing dies (exit 1), never reads as "nothing remote".
      remote="$(list_secrets --format='value[separator=";"](name,annotations.service,annotations.mode,annotations.keychain)')"
    fi
    ids=" "
    while IFS=';' read -r name _ _ _; do
      if [ -n "$name" ]; then ids="$ids$(secret_id "$name") "; fi
    done <<<"$remote"
    n_backed=0; n_exc=0; n_err=0; header=0
    row() { # SERVICE ENV KEYCHAIN MODE STATE REF CLASS(ok|exc|err)
      case "$7" in exc) n_exc=$((n_exc+1)) ;; err) n_err=$((n_err+1)) ;; esac
      if [ "$all" -eq 1 ] || [ "$7" != ok ]; then
        if [ "$header" -eq 0 ]; then printf '%-34s %-22s %-8s %-9s %-14s %s\n' SERVICE ENV KEYCHAIN MODE STATE REF; header=1; fi
        printf '%-34s %-22s %-8s %-9s %-14s %s\n' "$1" "$2" "$3" "$4" "$5" "$6"
      fi
    }
    seen=" "
    while IFS=$'\t' read -r svc env; do
      [ -n "$svc" ] || continue
      seen="$seen$svc "
      mode="$(mode_for "$svc")"
      lsha="$(local_sha "$svc")"
      if [ -n "$lsha" ]; then kcs=present; else kcs=MISSING; fi
      if [ -n "$(manifest_get "$svc" 2)" ]; then inman=1; else inman=0; fi
      if [ "$backend" = none ]; then row "$svc" "''${env:--}" "$kcs" "$mode" keychain-only - ok; continue; fi
      ref="$(ref_for "$svc")"; id="$(secret_id "$ref")"
      if [ "$online" -eq 0 ]; then
        if [ "$inman" -eq 1 ] && [ "$mode" = cached ] && [ -z "$lsha" ]; then st="local-missing"; c=exc
        else st="n/a (offline)"; c=ok; fi
      else
        # BACKED is decided by the LISTING (or the manifest), never by an empty remote_sha:
        # that helper swallows every failure, so a permission error would read Keychain-only.
        case "$ids" in
          *" $id "*)
            n_backed=$((n_backed+1))
            rsha="$(remote_sha "$id")"
            if [ -z "$rsha" ]; then st="unreadable"; c=err
            elif [ "$mode" = reference ]; then st="reference"; c=ok
            elif [ -z "$lsha" ]; then st="local-missing"; c=exc
            elif [ "$rsha" = "$lsha" ]; then st="in-sync"; c=ok
            else st="DRIFT"; c=exc; fi ;;
          *) if [ "$inman" -eq 1 ]; then st="remote-missing"; c=exc; else st="keychain-only"; c=ok; fi ;;
        esac
      fi
      row "$svc" "''${env:--}" "$kcs" "$mode" "$st" "$ref" "$c"
    done < <(index_rows)
    # (b): remote secrets no indexed item claimed. reference-mode ones are Keychain-free by
    # design (rehydrate never caches them); keychain=none is the secret's own opt-out.
    while IFS=';' read -r name s m k; do
      [ -n "$name" ] || continue
      if [ -n "$s" ]; then case "$seen" in *" $s "*) continue ;; esac; fi
      if [ "$m" = reference ]; then n_backed=$((n_backed+1)); row "$s" - - reference reference "$name" ok
      elif [ "$k" = none ]; then row "''${s:--}" - - - no-keychain "$name" ok
      else row "''${s:-?}" - - - remote-only "$name" exc; fi
    done <<<"$remote"
    plural() { if [ "$1" = 1 ]; then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi; }
    bad=$((n_exc + n_err))
    if [ "$online" -eq 1 ]; then
      if [ "$bad" -eq 0 ]; then echo "$me: $n_backed backed up, all in sync"
      else echo "$me: $(plural "$bad" exception), $n_backed backed up"; fi
    else
      if [ "$backend" = none ]; then what="no backend, nothing is backed up"; else what="offline, drift not checked"; fi
      if [ "$bad" -eq 0 ]; then echo "$me: $what"; else echo "$me: $(plural "$bad" exception), $what"; fi
    fi
    if [ "$n_err" -gt 0 ]; then exit 1; fi
    if [ "$n_exc" -gt 0 ]; then exit 2; fi
  '';

  secrets-rehydrate = mk "secrets-rehydrate" ''
    usage() {
      printf '%s\n' \
        "usage: secrets-rehydrate [--dry-run]" \
        "  Repopulate the login Keychain from Secret Manager: every secret under the prefix" \
        "  that carries this store's annotations is written back through set-secret, so" \
        "  bindings and the index are restored too. Idempotent:" \
        "  an item whose Keychain value already matches is skipped. reference-mode secrets" \
        "  are NOT cached — only their ref lands in the manifest. Needs an active gcloud SSO" \
        "  session; fails loudly without one. A secret that fails to write is reported by" \
        "  NAME and the run continues; the exit status is 1 if any failed. Never run by" \
        "  activation." >&2
    }
    dry=0
    case "''${1:-}" in -h|--help) usage; exit 0 ;; --dry-run) dry=1 ;; "") ;; *) usage; exit 64 ;; esac
    require_backend; require_session
    proj="$(project)"
    names="$(list_remote)" # dies loudly on API-disabled / no-permission; never prompts
    n_new=0; n_same=0; n_ref=0; n_skip=0; failed=()
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      id="$(secret_id "$name")"
      # ';' separator, not the default tab: tab is IFS whitespace, so an EMPTY env
      # annotation would collapse and shift `mode` into `env`.
      IFS=';' read -r svc env mode <<<"$(gcloud --quiet secrets describe "$id" --project="$proj" \
        --format='value[separator=";"](annotations.service,annotations.env,annotations.mode)' 2>/dev/null)"
      if [ -z "$svc" ]; then echo "$me: skip $id (no 'service' annotation — not written by secrets-push)" >&2; n_skip=$((n_skip+1)); continue; fi
      mode="''${mode:-cached}"
      if [ "$mode" = reference ]; then
        [ "$dry" -eq 1 ] || manifest_put "$svc" "$name" reference "$env"
        echo "$me: $svc -> reference only ($name)"; n_ref=$((n_ref+1)); continue
      fi
      rsha="$(remote_sha "$id")"
      if [ -z "$rsha" ]; then echo "$me: skip $id (no accessible version)" >&2; n_skip=$((n_skip+1)); continue; fi
      if [ "$rsha" = "$(local_sha "$svc")" ]; then
        [ "$dry" -eq 1 ] || manifest_put "$svc" "$name" cached "$env"
        n_same=$((n_same+1)); continue
      fi
      if [ "$dry" -eq 1 ]; then echo "$me: would write $svc (env=''${env:--})"; n_new=$((n_new+1)); continue; fi
      # Value travels over a PIPE into set-secret's stdin path — never argv, never a file.
      if [ -n "$env" ]; then flag=(--env "$env"); else flag=(--no-export); fi
      # Inside `if`, so one refused item (set-secret's validation, a failed gcloud
      # access) is RECORDED and the loop goes on. Bare, `set -e` + pipefail ended
      # the whole run at the first failure, leaving every later secret unrestored.
      if ! gcloud --quiet secrets versions access latest --secret="$id" --project="$proj" | set-secret "''${flag[@]}" "$svc" >/dev/null; then
        echo "$me: FAILED $svc (see the error above)" >&2; failed+=("$svc"); continue
      fi
      if ! manifest_put "$svc" "$name" cached "$env"; then
        echo "$me: FAILED $svc (written to the Keychain, but the manifest update failed)" >&2; failed+=("$svc"); continue
      fi
      echo "$me: wrote $svc -> \$''${env:--}"
      n_new=$((n_new+1))
    done <<<"$names"
    echo "$me: done — $n_new written, $n_same already current, $n_ref reference-only, $n_skip skipped, ''${#failed[@]} failed$( [ "$dry" -eq 1 ] && printf ' (dry run)' )"
    echo "$me: open a new shell (or 'secret load') to see restored bindings."
    # Service NAMES only — never a value.
    if [ "''${#failed[@]}" -gt 0 ]; then
      echo "$me: FAILED (''${#failed[@]}): ''${failed[*]}" >&2
      exit 1
    fi
  '';

  secrets-push = mk "secrets-push" ''
    usage() {
      printf '%s\n' \
        "usage: secrets-push <SERVICE> [<ACCOUNT>] [--mode cached|reference] [--ref REF] [--allow-billable]" \
        "       secrets-push --count" \
        "  Push ONE Keychain item to Secret Manager (create the secret if needed, add a version" \
        "  only when the value changed, then DESTROY every older version so only the latest bills)." \
        "  There is NO rollback: the previous value is gone once a changed value is pushed." \
        "  Always prints 'active versions: N/MAX', N being the billable (enabled + disabled)" \
        "  versions across the WHOLE project once this push is done. Refuses when N would pass" \
        "  \$SECRETS_BACKEND_MAX_VERSIONS (default ${toString freeTierVersions}, the free tier); --allow-billable accepts" \
        "  the charge. --count prints that line for the project as it stands and writes nothing." \
        "  Records SERVICE / ENV binding / ACCOUNT / MODE as" \
        "  annotations so rehydrate can map it back, and caches the ref in the local manifest." \
        "  --mode reference also unbinds the item so the value stops being ambient; consumers" \
        "  then read \$<ENV>_REF and call secrets-resolve. Never bulk. Never run by activation." >&2
    }
    mode=""; ref=""; svc=""; acct=""; allow=0; count_only=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -h|--help) usage; exit 0 ;;
        --mode) mode="''${2:-}"; shift 2 ;;
        --ref) ref="''${2:-}"; shift 2 ;;
        --allow-billable) allow=1; shift ;;
        --count) count_only=1; shift ;;
        --*) usage; exit 64 ;;
        *) if [ -z "$svc" ]; then svc="$1"; elif [ -z "$acct" ]; then acct="$1"; else usage; exit 64; fi; shift ;;
      esac
    done
    if [ "$count_only" = 1 ]; then
      if [ -n "$svc$mode$ref" ] || [ "$allow" = 1 ]; then usage; exit 64; fi
    elif [ -z "$svc" ]; then usage; exit 64; fi
    require_backend; require_session
    proj="$(project)"
    maxv="''${SECRETS_BACKEND_MAX_VERSIONS:-${toString freeTierVersions}}"
    # Billable = enabled + disabled; destroyed versions are free (cloud.google.com/
    # secret-manager/pricing). Every listing is captured before counting, so a failed
    # gcloud dies instead of counting as 0.
    live_versions() { # ID or full name -> one version number per line
      gcloud --quiet secrets versions list "$1" --project="$proj" \
        --filter='state=ENABLED OR state=DISABLED' --format='value(name.basename())'
    }
    # Every secret in the project, not just this store's prefix: the free tier is per
    # BILLING ACCOUNT, so a secret another tool owns spends it too.
    project_total() {
      local all s v t=0
      all="$(gcloud --quiet secrets list --project="$proj" --format='value(name)')" || die "cannot list secrets in project $proj."
      while IFS= read -r s; do
        [ -n "$s" ] || continue
        v="$(live_versions "$s")" || die "cannot list versions of $s."
        t=$((t + $(printf '%s' "$v" | grep -c . || true)))
      done <<<"$all"
      printf '%s' "$t"
    }
    if [ "$count_only" = 1 ]; then
      total="$(project_total)" || exit 1
      echo "$me: active versions: $total/$maxv"
      exit 0
    fi
    acct="''${acct:-$account}"
    env="$(bound_env "$svc")"
    mode="''${mode:-$(mode_for "$svc")}"
    case "$mode" in cached|reference) ;; *) die "--mode must be cached or reference" ;; esac
    ref="''${ref:-$(ref_for "$svc")}"
    id="$(secret_id "$ref")"
    if ! value="$("$security" find-generic-password -a "$acct" -s "$svc" -w "''${kc[@]}" 2>/dev/null)"; then
      die "no Keychain item '$svc' for account '$acct'."
    fi
    ann="service=$svc,account=$acct,mode=$mode''${env:+,env=$env}"
    exists=0
    if gcloud --quiet secrets describe "$id" --project="$proj" >/dev/null 2>&1; then exists=1; fi
    changed=1
    if [ "$exists" = 1 ] && [ "$(printf '%s' "$value" | tr -d '\n' | sha)" = "$(remote_sha "$id")" ]; then changed=0; fi
    # THE CAP, counted on what REMAINS: a changed value adds one version and the KEEP ONE
    # loop below destroys this secret's others, so it nets to total - own + 1. Only a
    # secret with no live version can raise the count; a rotation never does.
    own=0
    if [ "$exists" = 1 ]; then
      v="$(live_versions "$id")" || die "cannot list versions of $id."
      own="$(printf '%s' "$v" | grep -c . || true)"
    fi
    total="$(project_total)" || exit 1
    if [ "$changed" = 1 ]; then after=$((total - own + 1)); else after="$total"; fi
    if [ "$after" = "$total" ]; then echo "$me: active versions: $after/$maxv"
    else echo "$me: active versions: $after/$maxv (now $total)"; fi
    if [ "$after" -gt "$maxv" ] && [ "$allow" = 0 ]; then
      value=""
      die "refusing: this push leaves project $proj with $after billable version(s), over the cap of $maxv (local.keychainSecrets.backend.maxVersions — the free tier is ${toString freeTierVersions} per billing account). Push only what cannot be re-issued, delete a secret you no longer need, or pass --allow-billable to accept the charge."
    fi
    if [ "$exists" = 1 ]; then
      gcloud --quiet secrets update "$id" --project="$proj" --update-annotations="$ann" >/dev/null
    else
      gcloud --quiet secrets create "$id" --project="$proj" --replication-policy=automatic --set-annotations="$ann" >/dev/null
      echo "$me: created $ref"
    fi
    if [ "$changed" = 0 ]; then
      echo "$me: $svc already current in $ref"
    else
      new="$(printf '%s' "$value" | gcloud --quiet secrets versions add "$id" --project="$proj" --data-file=- --format='value(name.basename())')"
      # An empty $new would make every live version look "older" and destroy them all.
      [ -n "$new" ] || die "added a version to $ref but gcloud did not report its number; NOT pruning."
      echo "$me: added version $new of $svc to $ref (len=''${#value})"
      # KEEP ONE. Older versions bill until destroyed; this store never rolls back.
      v="$(live_versions "$id")" || die "added $new, but cannot list older versions of $id to destroy."
      while IFS= read -r old; do
        [ -n "$old" ] && [ "$old" != "$new" ] || continue
        gcloud --quiet secrets versions destroy "$old" --secret="$id" --project="$proj" >/dev/null
        echo "$me: destroyed older version $old of $ref"
      done <<<"$v"
    fi
    value=""
    manifest_put "$svc" "$ref" "$mode" "$env"
    if [ "$mode" = reference ] && [ -n "$env" ]; then
      secret unbind "$svc" >/dev/null
      echo "$me: $svc is reference-mode — unbound from \$$env; new shells get \$''${env}_REF=$ref"
    fi
  '';

  secrets-resolve = mk "secrets-resolve" ''
    if [ "''${1:-}" = "-h" ] || [ "''${1:-}" = "--help" ] || [ -z "''${1:-}" ]; then
      printf '%s\n' \
        "usage: secrets-resolve <REF|SECRET_ID|SERVICE>" \
        "  Print the latest value of ONE Secret Manager secret to stdout — nothing else, no" \
        "  trailing status line. The runtime helper for mode = \"reference\": a tool reads" \
        "  \$<ENV>_REF and calls this when it actually needs the value. Accepts a full" \
        "  projects/<p>/secrets/<id> ref, a bare id, or a registered SERVICE (resolved via" \
        "  the manifest / the derivation rule)." >&2
      exit 64
    fi
    require_backend; require_session
    case "$1" in
      projects/*) id="$(secret_id "$1")"; proj="$(printf '%s' "$1" | cut -d/ -f2)" ;;
      *) if index_rows | awk -F'\t' -v s="$1" '$1==s {f=1} END {exit !f}'; then r="$(ref_for "$1")"; id="$(secret_id "$r")"; proj="$(printf '%s' "$r" | cut -d/ -f2)"; else id="$1"; proj="$(project)"; fi ;;
    esac
    exec gcloud --quiet secrets versions access latest --secret="$id" --project="$proj"
  '';
}

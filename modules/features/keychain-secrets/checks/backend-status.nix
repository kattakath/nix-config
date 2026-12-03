# RUNS secrets-status and secrets-rehydrate --dry-run, the shipped binaries, against stub
# `gcloud` and `security`, so the DRIFT column's verdicts are tested and not just linted.
#
# Why it exists: `remote_sha` / `local_sha` used to pipe a FAILED read straight into `sha`,
# which hashed empty input to sha256("") — never empty — so `remote-missing`,
# `local-missing` and rehydrate's "no accessible version" skip could not fire, and every
# never-pushed secret read DRIFT (2026-12-03). Each row below pins one verdict.
#
# Only `gcloud` comes from PATH. The scripts hardcode `/usr/bin/security` and `/usr/bin/id`,
# and an env override for the Keychain binary would be a redirect seam in a secrets tool,
# so the check rewrites those two literals in a COPY. It FAILS CLOSED: each literal must
# match exactly once and no `/usr/bin/` may survive, or a darwin build that is not sandboxed
# could read the real login Keychain. Both stubs exit 99 on any call they were not written
# for. They mirror the real tools: `security -w` appends a newline, `gcloud … access`
# prints the raw bytes.
#
# Arguments, not `..` paths, for the capsule-invariant reason ./module-evaluates.nix
# states. Needs no Keychain and no macOS, so it runs on both systems.
{
  pkgs,
  secrets-status,
  secrets-rehydrate,
  indexService,
}:
let
  security = pkgs.writeShellScript "security-stub" ''
    # find-generic-password -a tester -s SERVICE -w   (no keychain argument)
    [ "$#" = 6 ] && [ "$1" = find-generic-password ] && [ "$2" = -a ] && [ "$3" = tester ] \
      && [ "$4" = -s ] && [ "$6" = -w ] || { echo "security stub: unexpected args: $*" >&2; exit 99; }
    if [ "$5" = ${indexService} ]; then printf '%s\n' "$STUB_INDEX"; exit 0; fi
    f="$STUB_DIR/kc/$5"
    [ -f "$f" ] || { echo "security: The specified item could not be found in the keychain." >&2; exit 44; }
    printf '%s\n' "$(cat "$f")"
  '';
  id = pkgs.writeShellScript "id-stub" ''
    [ "$*" = -un ] || { echo "id stub: unexpected args: $*" >&2; exit 99; }
    echo tester
  '';
  gcloud = pkgs.writeShellScriptBin "gcloud" ''
    p=--project=stub-project a="$*"
    case "$*" in
      "auth print-access-token") echo stub-token ;;
      "--quiet secrets list $p --filter=name~/secrets/fleet- --format=value(name)")
        for d in "$STUB_DIR"/gcp/*/; do d="''${d%/}"; printf 'projects/stub-project/secrets/%s\n' "''${d##*/}"; done ;;
      "--quiet secrets versions access latest --secret="*" $p")
        s="''${a#*--secret=}"; s="''${s%% *}"
        [ -f "$STUB_DIR/gcp/$s/value" ] || { echo "ERROR: (gcloud.secrets.versions.access) NOT_FOUND: Secret [$s] not found or has no versions." >&2; exit 1; }
        cat "$STUB_DIR/gcp/$s/value" ;;
      "--quiet secrets describe "*" $p --format=value(annotations.service)")
        s="''${a#--quiet secrets describe }"; s="''${s%% *}"
        cut -d';' -f1 "$STUB_DIR/gcp/$s/ann" ;;
      "--quiet secrets describe "*" $p --format=value[separator=\";\"](annotations.service,annotations.env,annotations.mode)")
        s="''${a#--quiet secrets describe }"; s="''${s%% *}"
        cat "$STUB_DIR/gcp/$s/ann" ;;
      *) echo "gcloud stub: unexpected args: $*" >&2; exit 99 ;;
    esac
  '';
  test = pkgs.writeText "backend-status-test.sh" ''
    set -euo pipefail
    : "''${STUB_DIR:?}"
    mkdir -p "$STUB_DIR/kc" "$STUB_DIR/gcp"
    # rewrite BIN OUT: the two hardcoded system paths -> stubs, failing closed.
    rewrite() {
      for lit in /usr/bin/security /usr/bin/id; do
        n="$(grep -c "$lit" "$1" || true)"
        [ "$n" = 1 ] || { echo "$1: expected exactly one $lit, found $n" >&2; exit 1; }
      done
      sed -e 's#/usr/bin/security#${security}#' -e 's#/usr/bin/id#${id}#' "$1" > "$2"
      if grep -q /usr/bin/ "$2"; then echo "$2: a /usr/bin/ path survived the rewrite" >&2; exit 1; fi
      chmod +x "$2"
    }
    rewrite ${secrets-status}/bin/secrets-status "$STUB_DIR/secrets-status"
    rewrite ${secrets-rehydrate}/bin/secrets-rehydrate "$STUB_DIR/secrets-rehydrate"

    # kc SERVICE VALUE / gcp SERVICE [VALUE] — VALUE is printf-format, so \n is a newline.
    # shellcheck disable=SC2059
    kc() { printf "$2" > "$STUB_DIR/kc/$1"; }
    gcp() {
      d="$STUB_DIR/gcp/fleet-''${1//:/_}"; mkdir -p "$d"
      printf '%s;;cached' "$1" > "$d/ann"
      # shellcheck disable=SC2059
      if [ "$#" -gt 1 ]; then printf "$2" > "$d/value"; fi
    }
    kc rm:x 'fake-rm'                                   # pushed never      -> remote-missing
    gcp lm:x 'fake-lm'                                  # Keychain lost it  -> local-missing
    : both:x                                            # neither side      -> remote-missing
    kc sync:x 'fake-sync'; gcp sync:x 'fake-sync'       # LF on the Keychain side only
    kc drift:x 'fake-a'; gcp drift:x 'fake-b'           #                   -> DRIFT
    kc nl:x 'fake-nl'; gcp nl:x 'fake-nl\n\n'           # extra LFs remote  -> in-sync
    kc ml:x 'fake-l1\nfake-l2'; gcp ml:x 'fake-l1\nfake-l2' # multi-line (a PGP key) -> in-sync
    gcp gone:x                                          # listed, no version, not indexed
    export STUB_INDEX='rm:x lm:x both:x sync:x drift:x nl:x ml:x'

    export PATH="${gcloud}/bin:$PATH" HOME="$STUB_DIR" SECRETS_BACKEND=gcp \
      SECRETS_BACKEND_PROJECT=stub-project SECRETS_REFS_FILE="$STUB_DIR/refs.tsv"
    unset SET_SECRET_KEYCHAIN SECRETS_BACKEND_PREFIX XDG_CONFIG_HOME

    fail=0
    out="$("$STUB_DIR/secrets-status")"
    printf '%s\n' "$out"
    want() { # SERVICE KEYCHAIN DRIFT
      got="$(awk -v s="$1" '$1==s {print $3, $5}' <<<"$out")"
      [ "$got" = "$2 $3" ] || { echo "FAIL $1: want '$2 $3', got '$got'" >&2; fail=1; }
    }
    want rm:x present remote-missing
    want lm:x MISSING local-missing
    want both:x MISSING remote-missing
    want sync:x present in-sync
    want drift:x present DRIFT
    want nl:x present in-sync
    want ml:x present in-sync
    want gone:x - remote-only

    rh="$("$STUB_DIR/secrets-rehydrate" --dry-run 2>&1)"
    printf '%s\n' "$rh"
    for line in \
      'secrets-rehydrate: skip fleet-gone_x (no accessible version)' \
      'secrets-rehydrate: would write lm:x (env=-)' \
      'secrets-rehydrate: would write drift:x (env=-)' \
      'secrets-rehydrate: done — 2 written, 3 already current, 0 reference-only, 1 skipped, 0 failed (dry run)'; do
      grep -qxF -- "$line" <<<"$rh" || { echo "FAIL rehydrate: missing line: $line" >&2; fail=1; }
    done
    [ "$fail" = 0 ]
  '';
in
pkgs.runCommand "keychain-secrets-backend-status" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
  shellcheck --shell=bash ${test} ${security} ${id} ${gcloud}/bin/gcloud
  STUB_DIR="$TMPDIR/stub" bash ${test}
  echo "secrets-status: remote-missing, local-missing, in-sync (LF-normalised), DRIFT, remote-only; rehydrate skips a versionless secret" > "$out"
''

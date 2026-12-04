# RUNS secrets-status, secrets-rehydrate --dry-run and secrets-push, the shipped binaries,
# against stub `gcloud` and `security`, so the DRIFT verdicts and the push CAP are tested
# and not just linted.
#
# Why it exists: `remote_sha` / `local_sha` used to pipe a FAILED read straight into `sha`,
# which hashed empty input to sha256("") — never empty — so `remote-missing`,
# `local-missing` and rehydrate's "no accessible version" skip could not fire, and every
# never-pushed secret read DRIFT (2026-12-03). Each status row below pins one verdict, and
# the status scenarios pin the EXCEPTIONS-ONLY default: its rows, its summary line and its
# exit code (0 clean, 2 exceptions, 1 could not check), with the silent-by-design cases
# (Keychain-only, reference-mode, a keychain=none secret) proven silent.
# The push scenarios pin the cap: under it a new secret is added, over it the push
# REFUSES and writes nothing, --allow-billable proceeds, and a rotation is counted on what
# REMAINS after the keep-one destroy (a naive total + 1 refuses it).
#
# Only `gcloud` comes from PATH. The scripts hardcode `/usr/bin/security` and `/usr/bin/id`,
# and an env override for the Keychain binary would be a redirect seam in a secrets tool,
# so the check rewrites those two literals in a COPY. It FAILS CLOSED: each literal must
# match exactly once and no `/usr/bin/` may survive, or a darwin build that is not sandboxed
# could read the real login Keychain. Both stubs exit 99 on any call they were not written
# for. They mirror the real tools: `security -w` appends a newline, `gcloud … access`
# prints the raw bytes.
#
# The gcloud stub LOGS every write verb (create, update, versions add/destroy) to
# $STUB_DIR/writes and every call it does not know — `disable` included — to
# $STUB_DIR/unexpected. An exit code alone is not enough: secrets-push calls `describe`
# under `>/dev/null 2>&1` and `remote_sha` swallows a failure, so a 99 there is silent.
# Each scenario asserts its exact write log and an empty unexpected log.
#
# Arguments, not `..` paths, for the capsule-invariant reason ./module-evaluates.nix
# states. Needs no Keychain and no macOS, so it runs on both systems.
{
  pkgs,
  secrets-status,
  secrets-rehydrate,
  secrets-push,
  indexService,
}:
let
  # Each stub is a writeShellApplication (shellchecked when it builds) used by its file
  # path. bashOptions = [ ]: they ran with no errexit/nounset before, and an unset
  # STUB_* variable is part of their contract.
  stubScript =
    name: text:
    pkgs.lib.getExe (
      pkgs.writeShellApplication {
        inherit name text;
        bashOptions = [ ];
      }
    );
  security = stubScript "security-stub" ''
    # find-generic-password -a tester -s SERVICE -w   (no keychain argument)
    [ "$#" = 6 ] && [ "$1" = find-generic-password ] && [ "$2" = -a ] && [ "$3" = tester ] \
      && [ "$4" = -s ] && [ "$6" = -w ] || { echo "security stub: unexpected args: $*" >&2; exit 99; }
    if [ "$5" = ${indexService} ]; then printf '%s\n' "$STUB_INDEX"; exit 0; fi
    f="$STUB_DIR/kc/$5"
    [ -f "$f" ] || { echo "security: The specified item could not be found in the keychain." >&2; exit 44; }
    printf '%s\n' "$(cat "$f")"
  '';
  id = stubScript "id-stub" ''
    [ "$*" = -un ] || { echo "id stub: unexpected args: $*" >&2; exit 99; }
    echo tester
  '';
  # State per secret: $STUB_DIR/gcp/<id>/{ann,value,versions}; `versions` holds the
  # live (enabled/disabled) version numbers, one per line.
  gcloud = pkgs.writeShellApplication {
    name = "gcloud";
    bashOptions = [ ];
    text = ''
      p=--project=stub-project a="$*" g="$STUB_DIR/gcp"
      live='--filter=state=ENABLED OR state=DISABLED --format=value(name.basename())'
      case "$*" in
        "auth print-access-token") echo stub-token ;;
        # The prefix filter is HONOURED, as real gcloud does: a secret outside it must not
        # reach rehydrate in the stub when it would not in life.
        "--quiet secrets list $p --filter=name~/secrets/fleet- --format=value(name)")
          for d in "$g"/fleet-*/; do [ -d "$d" ] || continue; d="''${d%/}"; printf 'projects/stub-project/secrets/%s\n' "''${d##*/}"; done ;;
        "--quiet secrets list $p --format=value(name)")
          for d in "$g"/*/; do [ -d "$d" ] || continue; d="''${d%/}"; printf 'projects/stub-project/secrets/%s\n' "''${d##*/}"; done ;;
        # secrets-status: the whole project, name;service;mode;keychain (empty when unset).
        # STUB_LIST_FAIL makes it fail the way a missing permission does.
        "--quiet secrets list $p --format=value[separator=\";\"](name,annotations.service,annotations.mode,annotations.keychain)")
          if [ -n "''${STUB_LIST_FAIL:-}" ]; then echo "ERROR: (gcloud.secrets.list) PERMISSION_DENIED: Permission denied on resource project stub-project." >&2; exit 1; fi
          for d in "$g"/*/; do
            [ -d "$d" ] || continue; d="''${d%/}"
            printf 'projects/stub-project/secrets/%s;%s;%s;%s\n' "''${d##*/}" \
              "$(cut -d';' -f1 "$d/ann")" "$(cut -d';' -f3 "$d/ann")" "$(cat "$d/keychain" 2>/dev/null || true)"
          done ;;
        "--quiet secrets versions access latest --secret="*" $p")
          s="''${a#*--secret=}"; s="''${s%% *}"
          [ -f "$g/$s/value" ] || { echo "ERROR: (gcloud.secrets.versions.access) NOT_FOUND: Secret [$s] not found or has no versions." >&2; exit 1; }
          cat "$g/$s/value" ;;
        "--quiet secrets versions list "*" $p $live")
          s="''${a#--quiet secrets versions list }"; s="''${s%% *}"; s="''${s##*/}"
          [ -d "$g/$s" ] || { echo "ERROR: NOT_FOUND: Secret [$s]" >&2; exit 1; }
          cat "$g/$s/versions" 2>/dev/null || true ;;
        "--quiet secrets describe "*" $p")
          s="''${a#--quiet secrets describe }"; s="''${s%% *}"
          [ -d "$g/$s" ] || { echo "ERROR: NOT_FOUND: Secret [$s]" >&2; exit 1; }
          echo "name: projects/stub-project/secrets/$s" ;;
        "--quiet secrets describe "*" $p --format=value[separator=\";\"](annotations.service,annotations.env,annotations.mode)")
          s="''${a#--quiet secrets describe }"; s="''${s%% *}"
          cat "$g/$s/ann" ;;
        # ---- write verbs: never real; each one is LOGGED so a scenario can assert on it ----
        "--quiet secrets create "*" $p --replication-policy=automatic --set-annotations="*)
          s="''${a#--quiet secrets create }"; s="''${s%% *}"
          mkdir -p "$g/$s"; : > "$g/$s/versions"; echo create >> "$STUB_DIR/writes" ;;
        "--quiet secrets update "*" $p --update-annotations="*)
          echo update >> "$STUB_DIR/writes" ;;
        "--quiet secrets versions add "*" $p --data-file=- --format=value(name.basename())")
          s="''${a#--quiet secrets versions add }"; s="''${s%% *}"
          cat > "$g/$s/value"   # the (fake) value lands in state, never in the log
          n=$(( $(sort -n "$g/$s/versions" | tail -1) + 1 ))
          echo "$n" >> "$g/$s/versions"; echo "add $n" >> "$STUB_DIR/writes"; echo "$n" ;;
        "--quiet secrets versions destroy "*" --secret="*" $p")
          n="''${a#--quiet secrets versions destroy }"; n="''${n%% *}"
          s="''${a#*--secret=}"; s="''${s%% *}"
          grep -vx "$n" "$g/$s/versions" > "$g/$s/versions.new" || true
          mv "$g/$s/versions.new" "$g/$s/versions"; echo "destroy $n" >> "$STUB_DIR/writes" ;;
        *) echo "$*" >> "$STUB_DIR/unexpected"; echo "gcloud stub: unexpected args: $*" >&2; exit 99 ;;
      esac
    '';
  };
  test = pkgs.writeText "backend-cli-test.sh" ''
    set -euo pipefail
    : "''${ROOT:?}"
    bin="$ROOT/bin"; mkdir -p "$bin"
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
    rewrite ${secrets-status}/bin/secrets-status "$bin/secrets-status"
    rewrite ${secrets-rehydrate}/bin/secrets-rehydrate "$bin/secrets-rehydrate"
    rewrite ${secrets-push}/bin/secrets-push "$bin/secrets-push"

    export PATH="${gcloud}/bin:$PATH" SECRETS_BACKEND=gcp SECRETS_BACKEND_PROJECT=stub-project
    unset SET_SECRET_KEYCHAIN SECRETS_BACKEND_PREFIX SECRETS_BACKEND_MAX_VERSIONS XDG_CONFIG_HOME
    # fresh NAME: a new, empty Keychain + project for one scenario.
    fresh() {
      export STUB_DIR="$ROOT/$1" HOME="$ROOT/$1" SECRETS_REFS_FILE="$ROOT/$1/refs.tsv"
      mkdir -p "$STUB_DIR/kc" "$STUB_DIR/gcp"; : > "$STUB_DIR/writes"; : > "$STUB_DIR/unexpected"
    }
    # kc SERVICE VALUE / gcp SERVICE [VALUE [NVERSIONS]] — VALUE is printf-format, so \n is
    # a newline. NVERSIONS (default 1 when a VALUE is given) live versions, numbered 1..N.
    # shellcheck disable=SC2059
    kc() { printf "$2" > "$STUB_DIR/kc/$1"; }
    gcp() { gcpid "fleet-''${1//:/_}" "$@"; }
    gcpid() { # ID SERVICE [VALUE [NVERSIONS]] — ID verbatim, for a secret outside the prefix
      d="$STUB_DIR/gcp/$1"; mkdir -p "$d"; : > "$d/versions"
      printf '%s;;cached' "$2" > "$d/ann"
      if [ "$#" -gt 2 ]; then
        # shellcheck disable=SC2059
        printf "$3" > "$d/value"
        seq 1 "''${4:-1}" > "$d/versions"
      fi
    }
    # nokc ID — the secret's own opt-out (annotation keychain=none, set by its terranix stack)
    nokc() { printf none > "$STUB_DIR/gcp/$1/keychain"; }
    # refmode ID SERVICE — a reference-mode secret: never cached, so never indexed on a fresh Mac
    refmode() { printf '%s;;reference' "$2" > "$STUB_DIR/gcp/$1/ann"; }
    fail=0
    no() { echo "FAIL $*" >&2; fail=1; }
    # writes SCENARIO EXPECTED: the exact write log (newline-joined), and nothing unexpected.
    writes() {
      [ "$(cat "$STUB_DIR/writes")" = "$2" ] || no "$1: writes were '$(tr '\n' ' ' < "$STUB_DIR/writes")', want '$(printf '%s' "$2" | tr '\n' ' ')'"
      [ ! -s "$STUB_DIR/unexpected" ] || no "$1: unexpected gcloud calls: $(cat "$STUB_DIR/unexpected")"
    }
    has() { grep -qF -- "$2" <<<"$3" || no "$1: missing '$2' in: $3"; }

    # ---- secrets-status / rehydrate: the verdicts ------------------------------------------
    # Default = exceptions only, exit 2 when any; --all = every row; 1 = could not check.
    fresh status
    kc rm:x 'fake-rm'                                   # never pushed      -> keychain-only (silent)
    gcp lm:x 'fake-lm'                                  # Keychain lost it  -> local-missing
    : both:x                                            # neither side      -> keychain-only (silent)
    kc sync:x 'fake-sync'; gcp sync:x 'fake-sync'       # LF on the Keychain side only
    kc drift:x 'fake-a'; gcp drift:x 'fake-b'           #                   -> DRIFT
    kc nl:x 'fake-nl'; gcp nl:x 'fake-nl\n\n'           # extra LFs remote  -> in-sync
    kc ml:x 'fake-l1\nfake-l2'; gcp ml:x 'fake-l1\nfake-l2' # multi-line (a PGP key) -> in-sync
    gcp gone:x                                          # listed, no version, not indexed -> remote-only
    gcpid tasks-mcp-jwt-signing-key "" 'fake-jwt'; nokc tasks-mcp-jwt-signing-key # marked -> no-keychain (silent)
    export STUB_INDEX='rm:x lm:x both:x sync:x drift:x nl:x ml:x'

    rc=0; out="$("$bin/secrets-status")" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 2 ] || no "status default: exit $rc, want 2"
    rows="$(sed '1d;$d' <<<"$out" | awk '{print $1, $5}' | sort | tr '\n' ' ')"
    [ "$rows" = 'drift:x DRIFT gone:x remote-only lm:x local-missing ' ] || no "status default: rows '$rows'"
    [ "$(tail -1 <<<"$out")" = 'secrets-status: 3 exceptions, 5 backed up' ] || no "status default: summary '$(tail -1 <<<"$out")'"

    rc=0; out="$("$bin/secrets-status" --all)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 2 ] || no "status --all: exit $rc, want 2"
    want() { # SERVICE KEYCHAIN STATE
      got="$(awk -v s="$1" '$1==s {print $3, $5}' <<<"$out")"
      [ "$got" = "$2 $3" ] || no "$1: want '$2 $3', got '$got'"
    }
    want rm:x present keychain-only
    want lm:x MISSING local-missing
    want both:x MISSING keychain-only
    want sync:x present in-sync
    want drift:x present DRIFT
    want nl:x present in-sync
    want ml:x present in-sync
    want gone:x - remote-only
    [ "$(awk '$5=="no-keychain" {print $6}' <<<"$out")" = projects/stub-project/secrets/tasks-mcp-jwt-signing-key ] \
      || no "status --all: the marked secret is not a no-keychain row"

    rh="$("$bin/secrets-rehydrate" --dry-run 2>&1)"
    printf '%s\n' "$rh"
    for line in \
      'secrets-rehydrate: skip fleet-gone_x (no accessible version)' \
      'secrets-rehydrate: would write lm:x (env=-)' \
      'secrets-rehydrate: would write drift:x (env=-)' \
      'secrets-rehydrate: done — 2 written, 3 already current, 0 reference-only, 1 skipped, 0 failed (dry run)'; do
      grep -qxF -- "$line" <<<"$rh" || no "rehydrate: missing line: $line"
    done
    writes status ""

    # all in sync, plus everything that is silent by design: exit 0 and the summary alone
    fresh clean
    kc sync:x 'fake-sync'; gcp sync:x 'fake-sync'       # backed up, in sync
    kc only:x 'fake-only'                               # Keychain-only: normal
    gcpid tasks-mcp-jwt-signing-key "" 'fake-jwt'; nokc tasks-mcp-jwt-signing-key
    gcp ref:x 'fake-ref'; refmode fleet-ref_x ref:x     # reference-mode, never indexed
    export STUB_INDEX='sync:x only:x'
    rc=0; out="$("$bin/secrets-status")" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 0 ] || no "clean: exit $rc, want 0"
    [ "$out" = 'secrets-status: 2 backed up, all in sync' ] || no "clean: got '$out'"
    writes clean ""

    # a backed-up item gcloud cannot read is an ERROR (exit 1), never "Keychain-only";
    # a manifest ref whose secret is gone is remote-missing
    fresh unread
    kc ur:x 'fake-ur'; gcp ur:x                         # listed, no readable version
    kc mf:x 'fake-mf'
    printf 'mf:x\tprojects/stub-project/secrets/fleet-mf_x\tcached\t\n' > "$SECRETS_REFS_FILE"
    export STUB_INDEX='ur:x mf:x'
    rc=0; out="$("$bin/secrets-status")" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 1 ] || no "unread: exit $rc, want 1"
    rows="$(sed '1d;$d' <<<"$out" | awk '{print $1, $5}' | sort | tr '\n' ' ')"
    [ "$rows" = 'mf:x remote-missing ur:x unreadable ' ] || no "unread: rows '$rows'"
    [ "$(tail -1 <<<"$out")" = 'secrets-status: 2 exceptions, 1 backed up' ] || no "unread: summary '$(tail -1 <<<"$out")'"

    # the listing itself fails: exit 1 with gcloud's own error, no table, no summary
    fresh listfail
    kc sync:x 'fake-sync'; gcp sync:x 'fake-sync'
    export STUB_INDEX='sync:x'
    rc=0; out="$(STUB_LIST_FAIL=1 "$bin/secrets-status" 2>&1)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 1 ] || no "listfail: exit $rc, want 1"
    has listfail 'secrets-status: cannot list secrets in project stub-project: ERROR: (gcloud.secrets.list) PERMISSION_DENIED' "$out"

    # ---- secrets-push: the cap ------------------------------------------------------------
    export STUB_INDEX='new:x rot:x same:x'
    # five billable secrets, one of them outside the prefix (another tool's, same project)
    others() { for i in 1 2 3 4; do gcp "o$i:x" 'fake-o' 1; done; gcpid run-key run 'fake-r' 1; }

    # under the cap: a NEW secret is created and its version added
    fresh under; gcp o1:x 'fake-o' 1; gcpid run-key run 'fake-r' 1; kc new:x 'fake-new'
    out="$("$bin/secrets-push" new:x 2>&1)" || no "under: refused: $out"
    printf '%s\n' "$out"
    has under 'secrets-push: active versions: 3/6 (now 2)' "$out"
    writes under $'create\nadd 1'

    # over the cap (6 billable, a NEW secret makes 7): REFUSES and writes NOTHING
    fresh over; others; gcp o5:x 'fake-o' 1; kc new:x 'fake-new'
    if out="$("$bin/secrets-push" new:x 2>&1)"; then no "over: push was not refused: $out"; fi
    printf '%s\n' "$out"
    has over 'secrets-push: active versions: 7/6 (now 6)' "$out"
    has over 'secrets-push: refusing: this push leaves project stub-project with 7 billable version(s), over the cap of 6' "$out"
    writes over ""

    # over the cap + --allow-billable: proceeds
    fresh allow; others; gcp o5:x 'fake-o' 1; kc new:x 'fake-new'
    out="$("$bin/secrets-push" new:x --allow-billable 2>&1)" || no "allow: refused: $out"
    printf '%s\n' "$out"
    has allow 'secrets-push: active versions: 7/6 (now 6)' "$out"
    writes allow $'create\nadd 1'

    # a ROTATION on a project over the cap (7 now, two of them this secret's): counted on
    # what remains (7 - 2 + 1 = 6), so it proceeds without the flag and prunes both olds
    fresh rotate; others; gcp rot:x 'fake-old' 2; kc rot:x 'fake-new'
    out="$("$bin/secrets-push" rot:x 2>&1)" || no "rotate: refused: $out"
    printf '%s\n' "$out"
    has rotate 'secrets-push: active versions: 6/6 (now 7)' "$out"
    writes rotate $'update\nadd 3\ndestroy 1\ndestroy 2'

    # an unchanged value: no version is added, the count is printed as it stands
    fresh same; others; gcp same:x 'fake-same' 1; kc same:x 'fake-same'
    out="$("$bin/secrets-push" same:x 2>&1)" || no "same: refused: $out"
    printf '%s\n' "$out"
    has same 'secrets-push: active versions: 6/6' "$out"
    has same 'secrets-push: same:x already current' "$out"
    writes same 'update'

    # --count: the line alone, read-only, no Keychain item needed
    fresh count; others; gcp o5:x 'fake-o' 1
    out="$("$bin/secrets-push" --count 2>&1)" || no "count: failed: $out"
    [ "$out" = 'secrets-push: active versions: 6/6' ] || no "count: got '$out'"
    writes count ""

    [ "$fail" = 0 ]
  '';
in
pkgs.runCommand "keychain-secrets-backend-cli" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
  shellcheck --shell=bash ${test}
  ROOT="$TMPDIR/stub" bash ${test}
  echo "secrets-status verdicts, exceptions-only default (exit 0/2/1), --all, keychain=none; rehydrate skips; secrets-push cap: under, over (refused, no writes), --allow-billable, rotation counted on what remains, unchanged, --count" > "$out"
''

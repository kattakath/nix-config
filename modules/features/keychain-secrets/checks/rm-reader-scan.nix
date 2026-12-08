# RUNS `set-secret --remove`, the shipped binary, against a stub `security` and a fake
# $HOME, so the reader scan's verdicts are tested and not just linted (CANON-32,
# 2026-12-04). `secret rm` and both shell functions forward to this one branch.
#
# Scenarios: a reader REFUSES (exit 3, nothing deleted); --force proceeds with a
# warning, on either side of KEY; 0 readers proceeds; and NO VALUE is printed: every
# matching line carries a fake value sentinel, and no output may contain it.
# The backup manifest (refs.tsv) names every backed-up item and must not count.
#
# Same fail-closed rewrite as ./backend-cli.nix: `/usr/bin/security` must occur exactly
# once and no `/usr/bin/` may survive, or a darwin build that is not sandboxed could
# delete a real login-Keychain item. The stub exits 99 on anything it was not written
# for, and LOGS each write verb so a scenario can assert what was (not) deleted.
# Needs no Keychain and no macOS, so it runs on both systems.
{
  pkgs,
  set-secret,
  indexService,
}:
let
  security = pkgs.lib.getExe (
    pkgs.writeShellApplication {
      name = "security-stub";
      bashOptions = [ ];
      text = ''
        # kc_put (../keychain-write.nix) writes over STDIN with `security -i`, one
        # `add-generic-password …` line, then reads it back; the stub keeps the last
        # index written so that read-back sees it, as the real Keychain would.
        if [ "$1" = -i ]; then
          IFS= read -r line
          mapfile -t a < <(printf '%s' "$line" | xargs -n1 printf '%s\n')
          [ "''${a[0]}" = add-generic-password ] && [ "''${a[5]}" = ${indexService} ] \
            || { echo "security stub: unexpected -i: $line" >&2; exit 99; }
          echo "index ''${a[7]}" >> "$STUB_DIR/writes"
          printf '%s' "''${a[7]}" > "$STUB_DIR/index"
          exit 0
        fi
        case "$1" in
          find-generic-password)
            [ "$5" = ${indexService} ] && [ "$6" = -w ] || { echo "security stub: unexpected: $*" >&2; exit 99; }
            if [ -e "$STUB_DIR/index" ]; then cat "$STUB_DIR/index"; echo; else printf '%s\n' "$STUB_INDEX"; fi ;;
          delete-generic-password) echo "delete $5" >> "$STUB_DIR/writes" ;;
          *) echo "security stub: unexpected: $*" >&2; exit 99 ;;
        esac
      '';
    }
  );
  test = pkgs.writeText "rm-reader-scan-test.sh" ''
    # shellcheck disable=SC2016 # literal $(…) and $ENVA are the fixture text, not expansions
    set -euo pipefail
    : "''${ROOT:?}"
    mkdir -p "$ROOT"
    bin="$ROOT/set-secret"
    n="$(grep -c /usr/bin/security ${set-secret}/bin/set-secret || true)"
    [ "$n" = 1 ] || { echo "expected exactly one /usr/bin/security, found $n" >&2; exit 1; }
    sed 's#/usr/bin/security#${security}#' ${set-secret}/bin/set-secret > "$bin"
    if grep -q /usr/bin/ "$bin"; then echo "a /usr/bin/ path survived the rewrite" >&2; exit 1; fi
    chmod +x "$bin"
    unset SET_SECRET_KEYCHAIN SECRETS_REFS_FILE XDG_CONFIG_HOME SECRET_READER_DIRS
    VALUE=fake-VALUE-sentinel
    fail=0
    no() { echo "FAIL $*" >&2; fail=1; }
    has() { grep -qF -- "$2" <<<"$3" || no "$1: missing '$2' in: $3"; }
    hasnt() { if grep -qF -- "$2" <<<"$3"; then no "$1: must not print '$2': $3"; fi; }
    # fresh NAME: a new $HOME with one repo, a launchd plist, ~/.config and a Drive-like dir,
    # every one naming svc:a:token or its bound env var ENVA on a line that also holds VALUE.
    fresh() {
      export HOME="$ROOT/$1" STUB_DIR="$ROOT/$1/stub"
      mkdir -p "$STUB_DIR"; : > "$STUB_DIR/writes"
      r="$HOME/Developer/example.org/owner/repo"
      mkdir -p "$r" "$HOME/Library/LaunchAgents" "$HOME/.config/app" "$HOME/.config/secrets" "$HOME/drive/p/config"
      printf 'line one\nT=$(secret exec svc:a:token) # %s\n' "$VALUE" > "$r/run.sh"
      git -C "$r" init -q
      git -C "$r" add run.sh
      git -C "$r" -c user.name=t -c user.email=t@example.invalid commit -qm init
      printf '<string>ENVA=%s</string>\n' "$VALUE" > "$HOME/Library/LaunchAgents/x.plist"
      printf 'token_env = ENVA %s\n' "$VALUE" > "$HOME/.config/app/conf"
      printf 'svc:a:token\tprojects/p/secrets/x\tcached\t\n' > "$HOME/.config/secrets/refs.tsv"
      printf 'a\nkey: svc:a:token # %s\n' "$VALUE" > "$HOME/drive/p/config/c.yaml"
      export STUB_INDEX='ENVA=svc:a:token =svc:b:token'
    }

    # 1. a reader REFUSES: exit 3, every place listed as path:line, nothing written
    fresh refuse
    rc=0; out="$(SECRET_READER_DIRS="$HOME/drive/p/config:$HOME/missing" "$bin" --remove svc:a:token 2>&1)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 3 ] || no "refuse: exit $rc, want 3"
    has refuse 'REFUSED: svc:a:token still has 5 reader reference(s)' "$out"
    has refuse 'the index exports it as $ENVA in every shell' "$out"
    has refuse "repo    $HOME/Developer/example.org/owner/repo/run.sh:2" "$out"
    has refuse "plist   $HOME/Library/LaunchAgents/x.plist:1" "$out"
    has refuse "config  $HOME/.config/app/conf:1" "$out"
    has refuse "dir     $HOME/drive/p/config/c.yaml:2" "$out"
    has refuse "NOT scanned (missing): $HOME/missing" "$out"
    has refuse "secrets-status --all" "$out"
    hasnt refuse refs.tsv "$out"
    hasnt refuse "$VALUE" "$out"
    [ ! -s "$STUB_DIR/writes" ] || no "refuse: wrote: $(cat "$STUB_DIR/writes")"

    # 2. --force proceeds with a warning, before or after KEY
    for form in after before; do
      fresh "force-$form"
      if [ "$form" = after ]; then set -- --remove svc:a:token --force; else set -- -r --force svc:a:token; fi
      rc=0; out="$("$bin" "$@" 2>&1)" || rc=$?
      printf '%s\n' "$out"
      [ "$rc" = 0 ] || no "force-$form: exit $rc, want 0"
      has "force-$form" 'WARNING: svc:a:token still has 4 reader reference(s); --force deletes it anyway' "$out"
      has "force-$form" 'NOT scanned: Drive project configs (SECRET_READER_DIRS is unset' "$out"
      hasnt "force-$form" "$VALUE" "$out"
      [ "$(cat "$STUB_DIR/writes")" = $'delete svc:a:token\nindex =svc:b:token' ] \
        || no "force-$form: writes '$(tr '\n' ' ' < "$STUB_DIR/writes")'"
    done

    # 3. 0 readers (an unbound item nothing names) proceeds with no flag
    fresh none
    rc=0; out="$(SECRET_READER_DIRS="$HOME/drive/p/config" "$bin" --remove svc:b:token 2>&1)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 0 ] || no "none: exit $rc, want 0"
    hasnt none 'reader reference' "$out"
    has none 'removed svc:b:token' "$out"
    hasnt none "$VALUE" "$out"
    [ "$(cat "$STUB_DIR/writes")" = $'delete svc:b:token\nindex ENVA=svc:a:token' ] \
      || no "none: writes '$(tr '\n' ' ' < "$STUB_DIR/writes")'"

    # 4. env var unset: the hand-placed ~/.config/secret/reader-dirs file supplies the dirs
    fresh file
    mkdir -p "$HOME/.config/secret"
    printf '# a comment\n%s\n\n' "$HOME/drive/p/config" > "$HOME/.config/secret/reader-dirs"
    rc=0; out="$("$bin" --remove svc:b:token 2>&1)" || rc=$?
    printf '%s\n' "$out"
    [ "$rc" = 0 ] || no "file: exit $rc, want 0"
    hasnt file 'NOT scanned: Drive project configs' "$out"
    hasnt file "$VALUE" "$out"
    rm -f "$HOME/.config/secret/reader-dirs"

    [ "$fail" = 0 ]
  '';
in
pkgs.runCommand "keychain-secrets-rm-reader-scan"
  {
    nativeBuildInputs = [
      pkgs.shellcheck
      pkgs.git
    ];
  }
  ''
    shellcheck --shell=bash ${test}
    ROOT="$TMPDIR/stub" bash ${test}
    echo "set-secret --remove reader scan: refuses with a reader (exit 3, no write), --force before/after KEY proceeds, 0 readers proceeds, refs.tsv ignored, no value printed" > "$out"
  ''

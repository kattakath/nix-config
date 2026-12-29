# home-manager module: local.keychainSecrets
#
# A macOS login-Keychain secret store exposed as a noun-verb CLI plus a loader
# that exports your registered secrets into EVERY shell — login, non-login,
# interactive or not (including the bash an AI coding agent spawns for its tools).
# Nothing secret (not even the key NAMES) is written to the Nix store or to git.
#
# macOS-ONLY: the config is gated on stdenv.hostPlatform.isDarwin, so enabling it on a Linux
# host is a clean no-op (safe for mixed nix-darwin + NixOS fleets).
#
# SECURITY MODEL — read this before enabling: this deliberately makes secrets
# AMBIENT in every shell, so any process in the tree (including an AI agent) can
# read them via `env`. That's the point for laptop/dev API keys, and the wrong
# model for high-value secrets — use sops-nix/agenix/1Password for those.
#
# PRIOR ART DECLINED — why this isn't just envchain. `pkgs.envchain` IS in this
# repo's pinned nixpkgs (pkgs/by-name/en/envchain/package.nix:41, "Set environment
# variables with macOS keychain or D-Bus secret service"), and it is the obvious
# off-the-shelf answer. It does not fit the requirement stated above, for reasons
# read off its own source (envchain.c:53-61 usage, execvp at :294):
#   * WRAPPER-SCOPED, not ambient. envchain's only exec form is
#     `envchain NAMESPACE CMD [ARG ...]` — it execs ONE child with the vars set.
#     Its usage lists set / exec / list / unset and no ambient or eval mode. The
#     requirement here is EVERY shell, including the non-interactive bash an agent
#     spawns per tool call, which nobody gets to wrap.
#   * No cross-shell load state. The readable-index sentinel below exists so a
#     LOCKED Keychain retries in a later shell instead of caching an empty load —
#     state that only makes sense for an ambient loader, so wrapping envchain in a
#     shell hook would still leave all of this to write.
#   * `maintainers = [ ]` in nixpkgs (package.nix:45), upstream pinned at v1.1.0.
# Upstream searched (pinned nixpkgs a349d4b3ce42): `nix search` envchain|keychain also
# finds `pkgs.ks` (loteoo/ks 0.4.2, "secrets manager powered by macOS keychains") —
# it owns the CRUD verbs, not this: its usage is add/show/cp/rm/ls/rand/init with no
# env, exec or load form, and it writes no index, so an item it adds is invisible to
# the ambient loader. Retire `secret`'s CRUD half only if a tool gains index-aware load.
# Also grepped the pinned home-manager for an upstream option: no `envchain`
# anywhere in home-manager/modules, and `programs.keychain` is a name lookalike —
# the funtoo ssh-agent/gpg-agent wrapper (modules/programs/keychain.nix
# `options.programs.keychain.keys`, default `id_rsa`), unrelated to the macOS Keychain.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.keychainSecrets;
  # The index item's Keychain service name — one binding for the whole capsule
  # (./index-service.nix), passed to every package that touches the index.
  indexService = import ./index-service.nix;
  # The CLIs' index parser, one copy (./index-grammar.nix), passed down the same way.
  indexGrammar = import ./index-grammar.nix;
  freeTierVersions = import ./free-tier-versions.nix;
  keychainWrite = import ./keychain-write.nix;
  # Patterns, prefixes, clear times, contract and fence: ./bindings.nix, the same
  # assembly ./flake-module.nix uses, so both install byte-identical CLIs.
  b = pkgs.callPackage ./bindings.nix { };
  setSecret = pkgs.callPackage ./packages/set-secret.nix {
    inherit
      indexService
      indexGrammar
      keychainWrite
      ;
    inherit (b) servicePattern envPattern fence;
  };
  # The pasteboard half `secret copy` pipes to. Installed alongside the CLI so
  # it is usable on its own with any value on stdin, not only via the Keychain.
  pbConceal = pkgs.callPackage ./packages/pb-conceal.nix { };
  secretCmd = pkgs.callPackage ./packages/secret.nix {
    set-secret = setSecret;
    pb-conceal = pbConceal;
    inherit indexService indexGrammar keychainWrite;
    inherit (b)
      servicePattern
      envPattern
      fence
      clipboard
      contractJson
      ;
  };
  # ADR-004 Phase 2: the write/recovery side. Config-free derivations (they read
  # SECRETS_BACKEND* from the environment the loader exports), so these are the
  # SAME drvs flake-module.nix publishes as packages.
  backendCmds = pkgs.callPackage ./packages/secrets-backend.nix {
    set-secret = setSecret;
    secret = secretCmd;
    inherit indexService indexGrammar freeTierVersions;
  };
  # TOTP codes over the same `secret` + `pb-conceal` (./packages/totp.nix) — the
  # SAME drv flake-module.nix publishes as `packages.totp`.
  totpCmd = pkgs.callPackage ./packages/totp.nix {
    secret = secretCmd;
    pb-conceal = pbConceal;
    inherit (b) clipboard;
  };
  refsPath = "${config.home.homeDirectory}/${cfg.refsRelPath}";
  loaderPath = "${config.home.homeDirectory}/${cfg.loaderRelPath}";

  # The loader.sh body: a one-time-per-process-tree Keychain load + the
  # set-secret/secret shell functions (which also mutate the
  # current shell, something a bare binary cannot do).
  loaderBody = ''
        # -- one-time-per-tree Keychain load ------------------------------------
        if [ -z "''${__SECRETS_KEYCHAIN_LOADED:-}" ]; then
          __ss_dbg() {
            if [ -n "''${SECRETS_DEBUG:-}" ]; then printf 'secrets: %s
    ' "$1" >&2; fi
            return 0
          }
          __ss_account="$(/usr/bin/id -un)"
          # Honour SET_SECRET_KEYCHAIN like `secret` and `set-secret` do. Without
          # this the loader was the ONE component that always read the login
          # keychain, so a test that sourced it silently operated on real
          # secrets while believing it was isolated — which is exactly how a
          # live value ends up echoed into a log. Not a privilege boundary:
          # anything able to set this variable can already read the environment
          # it would be loading into.
          __ss_kc=""
          if [ -n "''${SET_SECRET_KEYCHAIN:-}" ]; then __ss_kc="$SET_SECRET_KEYCHAIN"; fi
          # Capture the index read's exit code: rc != 0 means the index item is
          # UNREADABLE (Keychain locked, or nothing registered yet) — distinct from a
          # readable-but-empty index. Only a readable index sets the sentinel.
          __ss_index="$(/usr/bin/security find-generic-password -a "$__ss_account" -s ${indexService} -w ''${__ss_kc:+"$__ss_kc"} 2>/dev/null)"
          __ss_rc=$?
          if [ "$__ss_rc" -ne 0 ]; then
            __ss_dbg "index unreadable (rc=$__ss_rc): Keychain locked or no secrets registered; NOT caching — a later shell will retry"
          else
            __ss_loaded=0
            __ss_failed=0
            __ss_skipped=0
            # Peel the SPACE-separated index one token at a time with POSIX parameter
            # expansion — identical in zsh and bash (a `for k in $index` would NOT
            # word-split in zsh). No subshell, so exports land in THIS shell.
            __ss_rest="$__ss_index"
            while [ -n "$__ss_rest" ]; do
              __ss_k="''${__ss_rest%% *}" # first token
              __ss_rest="''${__ss_rest#"$__ss_k"}" # drop it
              __ss_rest="''${__ss_rest# }" # trim one leading space
              [ -n "$__ss_k" ] || continue
              # Split ENV=SERVICE on the FIRST '=' — see THE INDEX GRAMMAR in
              # packages/set-secret.nix, which is the canonical definition. A
              # bare token (no '=') is the legacy self-binding form. The CLIs'
              # copy is index-grammar.nix; this one is inlined under `__ss_`
              # names because it runs in the interactive shell itself.
              case "$__ss_k" in
                *=*)
                  __ss_e="''${__ss_k%%=*}"
                  __ss_s="''${__ss_k#*=}"
                  ;;
                *)
                  __ss_e="$__ss_k"
                  __ss_s="$__ss_k"
                  ;;
              esac
              # No ENV half: stored deliberately WITHOUT an env binding, so it
              # must never become ambient. Use it on demand with `secret exec` / `copy` / `reveal`.
              if [ -z "$__ss_e" ]; then
                __ss_skipped=$((__ss_skipped + 1))
                __ss_dbg "not exported: $__ss_s (no env binding; on-demand only)"
                continue
              fi
              if __ss_v="$(/usr/bin/security find-generic-password -a "$__ss_account" -s "$__ss_s" -w ''${__ss_kc:+"$__ss_kc"} 2>/dev/null)"; then
                export "$__ss_e=$__ss_v"
                __ss_loaded=$((__ss_loaded + 1))
                __ss_dbg "loaded $__ss_s -> \$$__ss_e (len=''${#__ss_v})"
              else
                __ss_failed=$((__ss_failed + 1))
                __ss_dbg "MISSING $__ss_s (listed in index but not found in Keychain)"
              fi
            done
            # Sentinel = "index consulted, every listed secret attempted". Set on a
            # readable index even if empty (nothing to load is a valid loaded state)
            # and EXPORTED so descendants skip this whole block.
            #
            # CAVEAT (by design): the sentinel is per-secret-set, not per-secret. If a
            # child shell drops a single var (`unset FOO`, or is spawned with
            # `env -u FOO`), this loader will NOT restore it — the inherited sentinel
            # short-circuits the whole block. To get FOO back, either open a shell
            # without the sentinel, or force a reload in place:
            #   unset __SECRETS_KEYCHAIN_LOADED && source ~/.config/secrets/loader.sh
            # (a fresh login shell / new process tree always reloads from scratch).
            export __SECRETS_KEYCHAIN_LOADED=1
            # Non-interactive bash's only startup hook is $BASH_ENV — propagate it so
            # bash descendants of this (possibly zsh) shell also self-load / short-circuit.
            export BASH_ENV="${loaderPath}"
            __ss_dbg "done: $__ss_loaded loaded, $__ss_skipped not-exported, $__ss_failed missing (sentinel set)"
            unset __ss_loaded __ss_failed __ss_skipped
          fi
          unset __ss_account __ss_kc __ss_index __ss_rc __ss_rest __ss_k __ss_v __ss_e __ss_s
          unset -f __ss_dbg 2>/dev/null || true
        fi${
          lib.optionalString (cfg.backend.type != "none") ''

            # -- ADR-004: the secret backend, and reference-mode refs ---------------------
            # Static knobs for the secrets-* CLIs. Read at runtime, never baked, so the
            # project id is not a Nix string in this public repo (backend.project stays
            # null here and the CLIs fall back to `gcloud config get-value project`).
            export SECRETS_BACKEND=${cfg.backend.type}
            ${lib.optionalString (
              cfg.backend.project != null
            ) "export SECRETS_BACKEND_PROJECT=${lib.escapeShellArg cfg.backend.project}"}
            export SECRETS_BACKEND_PREFIX=${lib.escapeShellArg cfg.backend.prefix}
            export SECRETS_BACKEND_MAX_VERSIONS=${toString cfg.backend.maxVersions}
            export SECRETS_REFS_FILE=${lib.escapeShellArg refsPath}
            # mode = "reference": the VALUE is neither cached nor exported; only the
            # resource name is, as $<ENV>_REF, for the consumer to secrets-resolve.
            if [ -r "$SECRETS_REFS_FILE" ]; then
              while IFS="$(printf '\t')" read -r __sr_svc __sr_ref __sr_mode __sr_env; do
                if [ "$__sr_mode" = reference ] && [ -n "$__sr_env" ]; then
                  export "''${__sr_env}_REF=$__sr_ref"
                fi
              done < "$SECRETS_REFS_FILE"
              unset __sr_svc __sr_ref __sr_mode __sr_env
            fi''
        }

        # -- interactive helpers (defined always; touch the Keychain only if called) --
        # Resolve SERVICE -> its ENV binding via the index, then export (or, for
        # an unbound secret, do nothing — that is the point of leaving it
        # unbound). Shared by set-secret/adopt so one grammar reader serves both.
        # Prints the bound name on stdout so callers can unset it later.
        __secrets_bound_env() {
          __sbe_idx="$(/usr/bin/security find-generic-password -a "$(/usr/bin/id -un)" -s ${indexService} -w ''${SET_SECRET_KEYCHAIN:+"$SET_SECRET_KEYCHAIN"} 2>/dev/null || true)"
          __sbe_rest="$__sbe_idx"
          while [ -n "$__sbe_rest" ]; do
            __sbe_t="''${__sbe_rest%% *}"
            __sbe_rest="''${__sbe_rest#"$__sbe_t"}"
            __sbe_rest="''${__sbe_rest# }"
            [ -n "$__sbe_t" ] || continue
            case "$__sbe_t" in
              *=*)
                __sbe_e="''${__sbe_t%%=*}"
                __sbe_s="''${__sbe_t#*=}"
                ;;
              *)
                __sbe_e="$__sbe_t"
                __sbe_s="$__sbe_t"
                ;;
            esac
            if [ "$__sbe_s" = "$1" ]; then
              printf '%s' "$__sbe_e"
              unset __sbe_idx __sbe_rest __sbe_t __sbe_e __sbe_s
              return 0
            fi
          done
          unset __sbe_idx __sbe_rest __sbe_t __sbe_e __sbe_s
          return 1
        }
        __secrets_export() {
          __se_env="$(__secrets_bound_env "$1" || true)"
          if [ -n "$__se_env" ]; then
            export "$__se_env=$(/usr/bin/security find-generic-password -a "$(/usr/bin/id -un)" -s "$1" -w ''${SET_SECRET_KEYCHAIN:+"$SET_SECRET_KEYCHAIN"} 2>/dev/null)"
          fi
          unset __se_env
        }
        # Strip leading `--env NAME` / `--no-export` flags and echo the SERVICE.
        __secrets_service_arg() {
          while [ "$#" -gt 0 ]; do
            case "$1" in
              --env)
                shift 2 || return 1
                ;;
              --no-export)
                shift
                ;;
              *)
                printf '%s' "$1"
                return 0
                ;;
            esac
          done
          return 1
        }
        # Persist to (or remove from) the Keychain, then apply the change to THIS
        # shell right away (a bare binary can't mutate its parent's env): an add
        # re-exports the value, a --remove unsets it here too.
        set-secret() {
          # Capture the binding BEFORE a removal — afterwards the index no longer
          # says which env var this secret was exported as.
          __ss_fn_pre=""
          case "''${1:-}" in
            --remove | -r)
              # KEY may sit on either side of --force. A refused removal (the
              # reader scan) exits non-zero below, so the var stays set.
              for __ss_a in "$@"; do
                case "$__ss_a" in
                  --remove | -r | --force | -f) ;;
                  *) __ss_fn_pre="$(__secrets_bound_env "$__ss_a" || true)" ;;
                esac
              done
              unset __ss_a
              ;;
          esac
          command set-secret "$@" || {
            unset __ss_fn_pre
            return 1
          }
          case "''${1:-}" in
            --remove | -r)
              [ -n "$__ss_fn_pre" ] && unset "$__ss_fn_pre" 2>/dev/null
              ;;
            *)
              __ss_fn_svc="$(__secrets_service_arg "$@" || true)"
              [ -n "$__ss_fn_svc" ] && __secrets_export "$__ss_fn_svc"
              unset __ss_fn_svc
              ;;
          esac
          unset __ss_fn_pre
          return 0
        }
        # Primary noun-verb interface: `secret <set|rm|ls|adopt|bind|unbind|load|…>`. The
        # mutating verbs update THIS shell (set/adopt→export, rm→unset) by delegating
        # to the set-secret function above (adopt runs in the binary,
        # then exports here); `load` re-reads the whole store into the current shell
        # (the fix for a manually-unset var — see the sentinel caveat above);
        # ls/help and everything else fall through to the `secret` binary.
        secret() {
          case "''${1:-}" in
            set)
              shift
              set-secret "$@"
              ;;
            rm | remove | unset)
              shift
              set-secret --remove "$@"
              ;;
            adopt)
              shift
              command secret adopt "$@" || return
              # A newly-adopted secret goes live in THIS shell too, like `secret set`
              # — but only if the index actually binds it to an env var.
              [ -n "''${1:-}" ] && __secrets_export "$1"
              ;;
            load)
              unset __SECRETS_KEYCHAIN_LOADED
              [ -r "${loaderPath}" ] && . "${loaderPath}" || true
              ;;
            bind | unbind)
              # MUST be listed explicitly. Anything not matched here falls to the
              # `*)` arm below, which passes it straight to the binary — so a missing verb here
              # still binds/unbinds in the Keychain, but THIS shell never exports/unsets the
              # var, which reads as a bug in the binary rather than a gap here.
              # Capture the binding BEFORE the call; afterwards the index no
              # longer says what it was.
              __ss_verb="$1"
              __ss_pre="$(__secrets_bound_env "''${2:-}" || true)"
              command secret "$@" || {
                unset __ss_verb __ss_pre
                return 1
              }
              case "$__ss_verb" in
                unbind) [ -n "$__ss_pre" ] && unset "$__ss_pre" 2>/dev/null ;;
                bind) __secrets_export "''${2:-}" ;;
              esac
              unset __ss_verb __ss_pre
              ;;
            reveal | get | copy | clip | -c | exec | fp | fingerprint | ls | list | -h | --help | "")
              # Every verb the binary knows MUST be listed. Anything missing
              # falls to `*)` below, which used to mean "treat it as a KEY and
              # print it" — a missing verb silently became a disclosure.
              command secret "$@"
              ;;
            *)
              # No longer "print it". The binary refuses unknown words and
              # names the alternatives; just pass it through and let it say so.
              command secret "$@"
              ;;
          esac
        }
  '';

  sourceLoader = ''[ -r "${loaderPath}" ] && . "${loaderPath}" || true'';
in
{
  options.local.keychainSecrets = {
    enable = lib.mkEnableOption "macOS login-Keychain secret store + every-shell loader (secret/set-secret)";
    loaderRelPath = lib.mkOption {
      type = lib.types.str;
      default = ".config/secrets/loader.sh";
      description = "Path of the generated loader script, relative to the home directory.";
    };

    # ---- ADR-004 Phase 2: durable source of truth behind the Keychain cache -------------
    # All defaults make every existing item behave EXACTLY as before: with `type = "none"`
    # the loader text, home.activation and the host's drv are byte-identical to the
    # pre-ADR-004 tree, and the four secrets-* CLIs are not even installed.
    backend = {
      type = lib.mkOption {
        type = lib.types.enum [
          "none"
          "gcp"
        ];
        default = "none";
        description = ''
          Where the real values live. `gcp` = Google Secret Manager (the only implemented
          backend; chosen because every human here has a Workspace identity by definition —
          ADR-004 §2). `none` = the login Keychain is the ONLY copy; secrets-rehydrate exits
          with an explanation and touches nothing.
        '';
      };
      project = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          GCP project id. LEAVE NULL IN A PUBLIC REPO: a project id is reconnaissance, and
          the CLIs fall back to `gcloud config get-value project` at runtime (or to
          SECRETS_BACKEND_PROJECT in the environment). A private consumer flake may set it.
        '';
      };
      prefix = lib.mkOption {
        type = lib.types.str;
        default = "fleet-";
        description = ''
          Prefix of every secret id this store owns in the project. Shape, not content.
          Secret Manager ids allow only [A-Za-z0-9_-], so a `/`-style prefix cannot be
          spelled; `-` stands in for it. The full ref of SERVICE is
          projects/<project>/secrets/<sanitize(prefix + SERVICE)>.
        '';
      };
      maxVersions = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = freeTierVersions;
        description = ''
          Hard cap on billable (enabled + disabled) secret versions in the project.
          secrets-push refuses a push that would exceed it unless given --allow-billable,
          and prints the count on every run (`secrets-push --count` alone). The
          default is Secret Manager's free tier, which is 6 active versions per BILLING
          ACCOUNT (not per project), so lower it if other projects on that account use
          Secret Manager too.
        '';
      };
    };

    refsRelPath = lib.mkOption {
      type = lib.types.str;
      default = ".config/secrets/refs.tsv";
      description = ''
        The local manifest (SERVICE, REF, MODE, ENV — tab-separated, 0600) that caches each
        item's Secret Manager ref and its mode, written by secrets-push / secrets-rehydrate,
        read by the loader for `mode = "reference"` exports. Outside Nix and git by design:
        it names a project.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [
      secretCmd
      setSecret
      pbConceal
      totpCmd
    ]
    # ADR-004: the four backend CLIs arrive ONLY when a backend is declared. With
    # `backend.type = "none"` nothing is installed and nothing changes — measured before
    # `macos` enabled the gcp backend (./checks/backend-inert.nix keeps the activation +
    # loader half): home.activation, the loader and the darwin-system drv stay byte-identical.
    # Declaring ≠ installing.
    ++ lib.optionals (cfg.backend.type != "none") [
      backendCmds.secrets-status
      backendCmds.secrets-rehydrate
      backendCmds.secrets-push
      backendCmds.secrets-resolve
    ];

    # The loader file (a REAL file so $BASH_ENV can name it).
    home.file.${cfg.loaderRelPath}.text = loaderBody;

    # Non-interactive bash's only startup hook.
    home.sessionVariables.BASH_ENV = loaderPath;

    # Per-shell source lines. Harmless if a given shell module is not enabled
    # (the option value is just ignored). zsh via .zshenv (EVERY zsh); bash via
    # .bash_profile (login) + .bashrc (interactive non-login); non-interactive
    # non-login bash via $BASH_ENV above.
    programs.zsh.envExtra = lib.mkAfter sourceLoader;
    programs.bash.profileExtra = lib.mkAfter sourceLoader;
    programs.bash.bashrcExtra = lib.mkAfter sourceLoader;
  };
}

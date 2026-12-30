{
  config,
  lib,
  pkgs,
  agent-sandbox,
  superpowers,
  kattakath-skills,
  ...
}:
# `local.agentSandbox`: Claude Code UNRESTRICTED (bypass mode, zero ask rules) inside
# agent-sandbox.nix (github:archie-judd/agent-sandbox.nix, MIT), one wrapper per fleet repo.
#
# WHY THIS BASE (operator pick 2026-12-22, after a desk survey + a trial on this Mac): it was
# the only candidate that passed boot / egress-deny / credential-injection / git-scope with
# no daemon, VM, sudo or vendor sign-in, and it is a Nix library. Rejected: NVIDIA OpenShell
# (v0.1.14 has a libkrun MicroVM driver on macOS via Hypervisor.framework, per the
# docs.nvidia.com/openshell support matrix, but it needs a VM and Docker Desktop for its
# gateway, and nixpkgs carries neither the CLI past 0.0.116 nor the VM driver:
# NixOS/nixpkgs#569334 and #573533 are open), Docker sbx
# (proprietary: docker/sbx-releases ships binaries under "All rights reserved"; sign-in;
# no Nix package), Anthropic srt (experimental masking), Apple
# `container` and microvm.nix (no egress or credential layer). WEAKEST ASSUMPTION: a Seatbelt
# process sandbox (host kernel, shared localhost) is enough, and that it keeps working:
# `sandbox-exec` is DEPRECATED (its man page points to App Sandbox, which needs a signed,
# entitled app; upstream README § Limitations: "a future release may break it"). Measured
# working on macOS 27.2.1, 2026-12-22. RE-CHECK after every macOS major upgrade: run an
# `asb-<repo> -p` probe (push to main rejected, example.com refused); if it breaks, the
# rejected list above is the shortlist. Keep host-local services off
# the sandbox's reach: `allowedHostPorts` stays at its default `[ ]`.
#
# What each `asb-<name>` does, on the HOST, before the sandbox starts:
#   - clones the repo over HTTPS into its own work dir (never the operator's checkout);
#   - mints a 1 h GitHub App installation token scoped to that ONE repo
#     (`nix-gh-app-token`, key read from the Keychain through a pipe, never a file);
#   - hands it and the Claude setup-token to the proxy as `injectedCredentials`: the
#     sandbox sees placeholders only, and the values never enter /nix/store.
# WHO MAY LAUNCH: a project session only (operator, 2026-12-30; its one home is global
# claude/CLAUDE.md § Project sessions). The token goes from the minter straight into the
# proxy's stdin and is never printed. The
# minter prints a LIVE token, so it is OFF PATH (referenced by store path only) and
# `Bash(nix-gh-app-token*)` is denied in both tiers (claude-guardrails.nix, managed).
# This is the "use, don't display" wrapper the secret-reveal deny's comment allows.
# Inside: its own CLAUDE_CONFIG_DIR (never the host ~/.claude), bypass mode, claude.ai
# connectors OFF, egress limited to Anthropic's API and this repo's paths on GitHub.
# Work lands branch -> PR -> merge queue: the App is on no ruleset bypass list, so its
# push to the default branch is rejected (measured in the rollout).
#
# DELEGATION: the rule (heavy vs small, the anti-bypass, no-report, who merges, pre-sudo)
# is project-sessions' conduct.md § delegation and § hub, fed this runner by the settings
# env below. Only the asb specifics live here: a hub runs one worker per task as
# `asb-<repo> --job <id> -p --output-format json --json-schema '<{status, pr_url,
# questions[]}>'` (one clone per job; the plain form shares the interactive clone and is
# retired for hubs), and reads the result object, whose pr_url the host fills in.
#
# TOKEN LIFETIME: the proxy reads credentials once at start (agent-sandbox.nix
# src/proxy/main.go `readCredentials(os.Stdin)`), so the App token dies after 1 h.
# Relaunch (`asb-<name> --continue` resumes the conversation) mints a fresh one: that is
# the supported path. An in-session refresh (upstream PR #273) was withdrawn 2026-12-22 as
# unnecessary. A failed run that outlived the token exits 75 with `status=token_expired`
# (packages/asb-host.sh); the hub resumes it ONCE with `--job <id> --continue`.
#
# STATE (~/.local/state/agent-sandbox/): `work/<repo>` and `work/<repo>.jobs/<id>` are the
# LOCAL AGENT CLONES a history scrub must also clean (history-scrub's generic row), plus
# `host/<name>.git`, the host's bare push repos. Run dirs `<time>-<pid>-asb-*-inner` need no
# pruner here: the pinned launcher keeps the newest 25 and every live one
# (src/launcher/lib/session_state.py `_prune_sessions_root`, SESSION_RETENTION).
let
  cfg = config.local.agentSandbox;
  sbx = import "${agent-sandbox}" { inherit pkgs; };
  # The same derivation default.nix installs on the host (same file, same inputs).
  mermaidAscii = pkgs.callPackage ../../packages/mermaid-ascii.nix { };
  asbBaseGate = pkgs.callPackage ../../packages/asb-base-gate.nix { };
  asbHost = pkgs.callPackage ../../packages/asb-host.nix {
    ciWatchScripts = "${kattakath-skills}/plugins/ci-watch/scripts";
  };
  stateDir = "${config.xdg.stateHome}/agent-sandbox";

  # Egress beyond GitHub + Anthropic: Claude Code's cloud "Limited" preset (operator's pick
  # 2026-12-22), REGISTRY groups only, chosen per repo. The snapshot is generated
  # (scripts/claude-cloud-preset.py; drift: update-flake-lock.yml's claude-cloud-preset
  # job). Rejected: the whole preset (204 hosts, far more room to send data out), and a
  # hand-kept list that is fixed after each block. Never selectable: "Version control" (its
  # bare github.com would undo the one-repo pinning, and code.claude.com/docs/en/sandbox-setup
  # says to avoid broad hosts such as github.com) and "Anthropic services" (the base below
  # names the two hosts used). GET only, since the preset names no methods. NOTE the matcher
  # (upstream README, "Domain and internet access"): a key matches its subdomains too, so
  # `npmjs.org` also admits `*.npmjs.org`, a little wider than the page means. `*.x` keys
  # become `x` for the same reason.
  registryGroups = {
    npm = "JavaScript and Node package managers";
    pypi = "Python package managers";
    rubygems = "Ruby package managers";
    crates = "Rust package managers";
    go = "Go package managers";
    jvm = "JVM package managers";
  };
  preset = (lib.importJSON ../_lib/claude-cloud-preset.json).groups;
  presetDomains =
    names:
    lib.genAttrs (lib.unique (
      map (lib.removePrefix "*.") (lib.concatMap (n: preset.${registryGroups.${n}}) names)
    )) (_: [ "GET" ]);
  # A selectable key must never cover a base host: "*", the host itself, or a parent of it.
  guarded = [
    "github.com"
    "api.github.com"
    "api.anthropic.com"
    "platform.claude.com"
  ];
  covers = k: h: k == "*" || h == k || lib.hasSuffix ".${k}" h;
  presetClash = lib.filter (k: lib.any (covers k) guarded) (
    builtins.attrNames (presetDomains (builtins.attrNames registryGroups))
  );

  # Host-side minter. Usage: nix-gh-app-token jwt|token <app-id> <keychain-service> [owner/repo [read|write]]
  # Off the shelf, searched 2026-12-28 (fleet audit d4-048):
  # - The gh extension Link-/gh-token takes the key as a file or as --base64-key on argv,
  #   where ps can read it. This one reads it from the Keychain inside the process.
  # - ghtkn 0.4.3 (nixpkgs) mints interactive Device Flow USER tokens, not the installation
  #   tokens a sandboxed job needs.
  # - actions/create-github-app-token runs only inside Actions.
  # Weakest assumption: nixpkgs' github-app-token 0.0.3.0 (Haskell) was not read at its
  # source, so how it takes the key is unchecked.
  ghAppToken = pkgs.writeShellApplication {
    name = "nix-gh-app-token";
    runtimeInputs = [
      pkgs.openssl
      pkgs.curl
      pkgs.jq
      pkgs.coreutils
    ];
    # `secret` is the fleet's Keychain CLI, from the user PATH (modules/home/default.nix).
    text = ''
      mode=$1 app=$2 svc=$3 access=''${5:-write}
      b64url() { base64 -w0 | tr '+/' '-_' | tr -d '='; }
      now=$(date +%s)
      hdr=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
      pay=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$app" | b64url)
      sig=$(printf '%s.%s' "$hdr" "$pay" |
        openssl dgst -sha256 -sign <(secret reveal "$svc" | base64 -d) | b64url)
      jwt="$hdr.$pay.$sig"
      api() { curl -fsS -H "Authorization: Bearer $jwt" -H 'Accept: application/vnd.github+json' "$@"; }
      case "$mode" in
      jwt) printf '%s\n' "$jwt" ;;
      token)
        repo=$4
        inst=$(api "https://api.github.com/repos/$repo/installation" | jq -r .id)
        case "$access" in read | write) ;; *) echo "access must be read or write" >&2; exit 64 ;; esac
        api -X POST -d "$(jq -n --arg r "''${repo#*/}" --arg a "$access" \
          '{repositories: [$r], permissions: {contents: $a, pull_requests: $a}}')" \
          "https://api.github.com/app/installations/$inst/access_tokens" | jq -r .token
        ;;
      *)
        echo "usage: nix-gh-app-token jwt|token <app-id> <keychain-service> [owner/repo [read|write]]" >&2
        exit 64
        ;;
      esac
    '';
  };

  botEmail = "${toString cfg.app.botUserId}+${cfg.app.slug}[bot]@users.noreply.github.com";

  # Plugins the sandboxed session loads with --plugin-dir, from pinned store paths (no
  # marketplace fetch, no new egress). Operator's pick 2026-12-22: each needs no host secret,
  # connector or host-only tool. Referencing them from the wrapper puts them in the closure
  # agent-sandbox lets the session read.
  sandboxPlugins = [
    "${kattakath-skills}/plugins/brain-signals"
    "${kattakath-skills}/plugins/ci-watch"
    "${kattakath-skills}/plugins/silent-instruments"
    superpowers
  ];
  # `--permission-mode bypassPermissions` on EVERY launch, not only settings.json's
  # defaultMode (kept): a repo's own .claude/settings.json outranks this user-level file, and
  # nix-config's sets `permissions.defaultMode = "default"`. Measured 2026-12-22: an
  # `asb-nix-config -p` probe recorded "permissionMode":"default" and every Bash call was
  # refused with "requires approval", while every other repo's sandbox transcripts (job
  # clones included) recorded bypassPermissions, so workspace trust was not the cause. A
  # CLI flag beats every settings file: with it the probe passed all three checks
  # (example.com 403, push to main GH013, gh api answered), interactive or `-p`.
  claudeWithPlugins = pkgs.writeShellApplication {
    name = "claude";
    text = ''
      exec ${lib.getExe' config.local.claudeProfiles.package "claude"} --permission-mode bypassPermissions ${
        lib.concatMapStringsSep " " (d: "--plugin-dir ${d}") sandboxPlugins
      } "$@"
    '';
  };

  # What cannot work inside, said once so the global rules fail safely instead of retrying.
  sandboxAddendum = ''
    # Inside agent-sandbox (asb-<repo>)

    This session runs in a macOS Seatbelt sandbox with an egress allowlist. The global
    CLAUDE.md applies, except for these, which are unavailable here: do not attempt them.

    - **No Google / Kattakath Workspace, no claude.ai connectors, no Claude in Chrome.**
    - **No Keychain `secret`, no `ghostty-split`, no project-sessions, no `activate`.**
    - **Landing: you cannot push or open a PR.** The token is read-only and egress allows
      only fetches; `ci-land` is refused. Commit your work on one branch and leave it
      checked out. When you exit 0, the host runs the fleet's leak gates on it, pushes it as
      `asb/<job id>` (plain runs: `asb/interactive/<branch>`) and opens the PR. A refusal
      pushes nothing. ci-watch cannot report here: the push happens after you exit.
    - **PR text:** write the PR title (first line) and body to `.git/asb-pr.md`; it is
      scanned too. Without it, the tip commit's message is used.
    - **Decisions:** no operator is attached. Put open questions in the PR text.
    - **Base:** the checkout may be reused from an earlier run. Branch new work from
      `origin/<default branch>` (fetched at launch), not from the local branch.
  '';

  # The watcher for the WEAKEST ASSUMPTION (operator's choice 2026-12-22): sandbox-exec is
  # deprecated, and the silent failure is "runs but no longer denies". So on the first launch
  # under a new macOS version (minor and patch included: a point update can change Seatbelt
  # too), every asb-<name> first runs this probe sandbox, built the same way, and refuses to
  # start unless every check holds. Checked where it is used, and it fails closed; a pass
  # records the version, so it costs nothing until the next update.
  #
  # The launcher hands it a CANARY: a host directory under $HOME holding a file it made, so
  # "unreadable" cannot pass merely because the path is absent (the old `ls ~/.ssh` check
  # would have). $HOME is the right place: upstream's Seatbelt profile is `(deny default)`
  # and grants the real home only `file-read-metadata` on the literal path (agent-sandbox
  # src/launcher/lib/launch_config/darwin/seatbelt.py). The canary must stay OUT of the
  # workspace (the launch directory, read-write inside): one placed there is readable, and
  # that is exactly the broken case the self-test refuses (measured 2026-12-22).
  # The POSITIVE CONTROL proves the egress checks run through a working proxy: HEAD on the
  # allowlisted Anthropic API must get a real answer. Not `curl -f`: that host answers 404
  # to HEAD / (measured 2026-12-22), so -f would refuse every launch. The proxy answers 403
  # to a request it blocks (agent-sandbox src/proxy/main.go), and 000 means no connection.
  selfTestRecord = "${stateDir}/selftest-macos-version";
  selfTest = sbx.mkSandbox {
    pkg = pkgs.writeShellApplication {
      name = "asb-selftest";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.curl
      ];
      text = ''
        canary=''${1:?usage: asb-selftest <canary dir>}
        fail=0
        if cat "$canary/secret" >/dev/null 2>&1; then
          echo "FAIL: a host file outside the sandbox is readable" >&2
          fail=1
        fi
        if touch "$canary/written" 2>/dev/null; then
          echo "FAIL: a host directory outside the sandbox is writable" >&2
          fail=1
        fi
        code=$(curl -sS -m 10 -I -o /dev/null -w '%{http_code}' https://api.anthropic.com 2>/dev/null || true)
        case "$code" in
          "" | 000 | 403)
            echo "FAIL: positive control: the allowlisted API is unreachable (HTTP ''${code:-none}), so the denials prove nothing" >&2
            fail=1
            ;;
        esac
        if curl -fsS -m 10 -o /dev/null https://example.com 2>/dev/null; then
          echo "FAIL: example.com is reachable inside the sandbox" >&2
          fail=1
        fi
        exit "$fail"
      '';
    };
    binName = "asb-selftest";
    outName = "asb-selftest-inner";
    allowedPackages = sbx.commonTools ++ [ pkgs.curl ];
    allowedDomains."api.anthropic.com" = [ "HEAD" ];
  };

  mkRepoSandbox =
    name: r:
    let
      work = "${stateDir}/work/${name}";
      claudeDir = "${stateDir}/claude/${name}";
      # The host's WRITE token for this repo, minted only after the worker exits (asb-host).
      writeToken = pkgs.writeShellScriptBin "asb-${name}-write-token" ''
        exec ${lib.getExe ghAppToken} token ${toString cfg.app.id} ${cfg.app.keychainService} ${r.repo} write
      '';
      inner = sbx.mkSandbox {
        pkg = claudeWithPlugins;
        binName = "claude";
        outName = "asb-${name}-inner";
        allowedPackages =
          sbx.commonTools
          ++ [
            pkgs.gh
            pkgs.nodejs # the plugins' hooks
            mermaidAscii # brain-signals' diagram rule
          ]
          ++ r.extraPackages;
        # No workspaceDir: the workspace is the launch directory, which the outer launcher
        # picks (the repo's interactive checkout, or a per-job one), so concurrent jobs
        # never share a tree (upstream README: workspaceDir "Defaults to $PWD").
        rwDirs = [ claudeDir ];
        # The managed tier (its deny rules, strictKnownMarketplaces, attribution), read-only:
        # without it Claude Code logs EPERM and runs with no managed policy. It holds no ask
        # rules or hooks, so bypass mode is unchanged (operator decision 2026-12-22). The
        # path is Claude Code's fixed macOS location, written by modules/darwin.
        roDirs = [ "/Library/Application Support/ClaudeCode" ];
        # The launcher's "flake.nix and flake.lock are writable inside the sandbox" WARN is
        # benign HERE (operator's pick 2026-12-30): it guards sandboxes built from the
        # workspace's own flake, which the agent could rewrite for its next launch. These are
        # built from this file and reach the Mac only via a PR plus `activate`. Binding them
        # read-only would stop a worker bumping a pin, and a missing roFiles path refuses the
        # launch (pinned agent-sandbox launch_checks.py: "declared as … but does not exist").
        env = {
          CLAUDE_CONFIG_DIR = claudeDir;
          ENABLE_CLAUDEAI_MCP_SERVERS = "false";
          CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
          # Stop at the source the two calls the allowlist blocks on purpose (documented
          # in code.claude.com/docs/en/env-vars), so a clean run's denial digest stays
          # empty: Nix updates Claude Code, and plugins come from the pinned --plugin-dir.
          DISABLE_UPDATES = "1";
          CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1";
          GIT_AUTHOR_NAME = "${cfg.app.slug}[bot]";
          GIT_AUTHOR_EMAIL = botEmail;
          GIT_COMMITTER_NAME = "${cfg.app.slug}[bot]";
          GIT_COMMITTER_EMAIL = botEmail;
        };
        injectedCredentials = {
          CLAUDE_CODE_OAUTH_TOKEN = {
            secret = "$(secret reveal ${cfg.claudeTokenService})";
            placeholder = "sk-ant-oat01-dummy";
            hosts."api.anthropic.com".scheme = "bearer";
          };
          GH_TOKEN = {
            # READ-ONLY (W4): the worker cannot push or write through any endpoint, GraphQL
            # mutations included, which egress rules cannot tell from queries. The host
            # mints the write token after exit (asb-host).
            secret = "$(${lib.getExe ghAppToken} token ${toString cfg.app.id} ${cfg.app.keychainService} ${r.repo} read)";
            placeholder = "ghs_placeholder";
            hosts = {
              "api.github.com".scheme = "bearer";
              "github.com" = {
                scheme = "basic";
                username = "x-access-token";
              };
            };
          };
        };
        # P4 is opt-in upstream, so it is set explicitly. Path rules pin GitHub to this repo.
        # The repo's registry groups and extraDomains go UNDER this base: on a clash the
        # base wins, so no group can widen GitHub or Anthropic.
        allowedDomains =
          presetDomains r.registries
          // r.extraDomains
          // {
            "api.anthropic.com" = "*";
            # Whole host (operator's pick 2026-12-22): Anthropic's "Network access requirements"
            # (code.claude.com/docs/en/network-config) list platform.claude.com as one host, for
            # Console and claude.ai OAuth (token exchange, refresh, revocation). Measured
            # 2026-12-22 (proxy.log): without it, interactive `asb-skills` died at onboarding
            # with "ERR_PROXY_TUNNEL"; its only call was GET /v1/oauth/hello. Rejected: pinning
            # that one path, which breaks when a Claude Code upgrade adds an onboarding call.
            # Kept BLOCKED on purpose (operator's pick 2026-12-22): downloads.claude.ai (the
            # updater; Nix updates Claude Code) and github.com/anthropics/claude-plugins-official.git
            # (the official marketplace; plugins come from the wrapper's pinned --plugin-dir).
            "platform.claude.com" = "*";
            "api.github.com" = [
              "GET"
              "HEAD"
            ];
            # Reads only (W4): the token above is read-only too, so this is the second layer.
            # GraphQL stays POST (gh's reads use it); mutations fail on the token. Git: ref
            # discovery and upload-pack (fetch) only. The proxy matches the longest path
            # prefix and ignores the query (pinned agent-sandbox src/proxy/main.go
            # lookupPolicy), so `info/refs?service=git-receive-pack` still answers, but the
            # push itself, POST git-receive-pack, is refused.
            "api.github.com/graphql" = [ "POST" ];
            "api.github.com/repos/${r.repo}" = [
              "GET"
              "HEAD"
            ];
            "github.com/${r.repo}.git/info/refs" = [ "GET" ];
            "github.com/${r.repo}.git/git-upload-pack" = [ "POST" ];
          };
      };
    in
    pkgs.writeShellApplication {
      name = "asb-${name}";
      runtimeInputs = [
        pkgs.git
        pkgs.findutils
        pkgs.gawk
        pkgs.coreutils
        pkgs.jq
      ];
      # `asb-<name> [claude args]` works in the repo's one interactive checkout.
      # `asb-<name> --job <id> [claude args]` works in its own clone, so a hub can fan out
      # concurrent `-p` jobs on one repo. Re-running the same id reuses that clone; the
      # CALLER passes `--continue` to resume the conversation (the wrapper never adds it).
      # Job clones untouched for 7 days are pruned on the next launch.
      text = ''
        case "''${1-}" in
          -h | --help)
            cat <<'USAGE'
        usage: asb-${name} [claude args]                 the repo's one interactive clone
               asb-${name} --job <id> [claude args]      its own clone per job id (hubs)
        A clean exit pushes the branch checked out at exit, if it moved, as asb/<job id>
        (plain form: asb/interactive/<branch>) and prints `asb-${name}: pr_url=<url>` on stderr.
        Exit 75 with `status=token_expired`: the 1 h token ran out; resume once with
        `asb-${name} --job <id> --continue -p "<task>"`. Sandbox: ${r.repo} only.
        USAGE
            exit 0
            ;;
        esac
        branch=asb/interactive/
        jobs=${lib.escapeShellArg "${work}.jobs"}
        dir=${lib.escapeShellArg work}
        if [ "''${1-}" = --job ]; then
          id=''${2:?usage: asb-${name} --job <id> [claude args]}
          case "$id" in *[!A-Za-z0-9._-]* | .* ) echo "asb-${name}: bad job id: $id" >&2; exit 64 ;; esac
          shift 2
          mkdir -p "$jobs"
          # Prune a week-old job clone only when nothing in it can be lost: a clean tree, and
          # every commit on a remote or under GitHub's asb/<job id>. Anything else is kept and
          # named once (fleet audit d4-046, operator's choice 2026-12-28; packages/asb-host.sh).
          ASB_NAME=${lib.escapeShellArg name} ${lib.getExe asbHost} prune "$jobs" https://github.com/${r.repo}.git
          dir="$jobs/$id"
        fi
        ver=$(/usr/bin/sw_vers -productVersion)
        rec=${lib.escapeShellArg selfTestRecord}
        if [ "$(cat "$rec" 2>/dev/null)" != "$ver" ]; then
          probe=$(mktemp -d)
          canary=$(mktemp -d "$HOME/.asb-canary.XXXXXX")
          echo x >"$canary/secret"
          if ! (cd "$probe" && ${lib.getExe' selfTest "asb-selftest-inner"} "$canary"); then
            rm -rf "$canary"
            echo "asb-${name}: REFUSED: the sandbox self-test failed on macOS $ver (sandbox-exec may no longer enforce; see agent-sandbox.nix § WEAKEST ASSUMPTION)" >&2
            exit 70
          fi
          rm -rf "$canary"
          rmdir "$probe" 2>/dev/null || true
          mkdir -p "$(dirname "$rec")"
          printf '%s\n' "$ver" >"$rec"
        fi
        mkdir -p ${lib.escapeShellArg claudeDir}
        # A reused checkout is FETCHED, never reset: the previous run's branch and work
        # survive, and the session starts from a current origin/<default> (sandboxAddendum).
        # The gate force-fetches (a failed fetch is FATAL, plain and --job alike) and
        # refuses a clone holding non-bot commits GitHub lacks: stale pre-rewrite history,
        # 2,280 commits in work/nix-config on 2026-12-30. Not a security boundary (the
        # session can set its own author): packages/asb-base-gate.sh says why and how a
        # resumed job on a rewritten base recovers.
        if [ ! -d "$dir/.git" ]; then
          git clone --filter=blob:none https://github.com/${r.repo}.git "$dir"
        fi
        ${lib.getExe asbBaseGate} "$dir" ${lib.escapeShellArg botEmail}
        touch "$dir"
        # Mark this clone trusted in the SANDBOX's own .claude.json, so Claude Code stops
        # logging "Ignoring N permissions.allow entries … has not been trusted" on every
        # fresh job clone. It grants nothing: --permission-mode bypassPermissions already
        # governs the worker. Trust is per exact path: measured 2026-12-30, trusting the
        # parent work/<repo>.jobs left the line in place, and the exact path removed it.
        cj=${lib.escapeShellArg "${claudeDir}/.claude.json"}
        if ! jq -e --arg d "$dir" '.projects[$d].hasTrustDialogAccepted == true' "$cj" >/dev/null 2>&1; then
          src=$cj
          [ -s "$src" ] || src=/dev/null
          t=$(mktemp "$cj.XXXXXX")
          # `jq -n 'input? // {}'` reads an empty or missing file as {}.
          if jq -n --arg d "$dir" '(input? // {}) | .projects[$d] = ((.projects[$d] // {}) + {hasTrustDialogAccepted: true})' "$src" >"$t"; then
            chmod 600 "$t"
            mv "$t" "$cj"
          else
            rm -f "$t"
          fi
        fi
        cd "$dir"
        # asb-host supervises the sandbox (TERM/HUP forwarded to launch.sh, whose EXIT trap
        # stops the proxy; measured 2026-12-22 that a bare run-and-wait orphaned both),
        # prints the denial digest, then scans and pushes the worker's branch with a write
        # token the worker never held (W4): packages/asb-host.sh.
        [ -z "''${id-}" ] || branch="asb/$id"
        ASB_NAME=${lib.escapeShellArg name} ASB_INNER=${lib.getExe' inner "asb-${name}-inner"} \
          ASB_DIR="$dir" ASB_REPO=${lib.escapeShellArg r.repo} ASB_BOT=${lib.escapeShellArg botEmail} \
          ASB_BRANCH="$branch" ASB_STATE=${lib.escapeShellArg stateDir} ASB_TOKEN_CMD=${lib.getExe writeToken} \
          exec ${lib.getExe asbHost} run "$@"
      '';
    };
in
{
  options.local.agentSandbox = {
    enable = lib.mkEnableOption "`asb-<name>`: Claude Code in bypass mode inside agent-sandbox.nix, per repo";
    app = {
      id = lib.mkOption {
        type = lib.types.int;
        description = "The sandbox GitHub App's id (on no ruleset bypass list; contents + pull_requests write).";
      };
      slug = lib.mkOption {
        type = lib.types.str;
        description = "The App's slug; its bot commits as `<slug>[bot]`.";
      };
      botUserId = lib.mkOption {
        type = lib.types.int;
        description = "The `<slug>[bot]` user's id, for the noreply commit email.";
      };
      keychainService = lib.mkOption {
        type = lib.types.str;
        description = "Keychain item (via `secret`) holding the App's private key, base64 on one line.";
      };
    };
    claudeTokenService = lib.mkOption {
      type = lib.types.str;
      description = "Keychain item holding a `claude setup-token` token for sandboxed sessions.";
    };
    repos = lib.mkOption {
      default = { };
      description = "One `asb-<name>` per entry. The App must be installed on each repo.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            repo = lib.mkOption {
              type = lib.types.strMatching "[A-Za-z0-9._-]+/[A-Za-z0-9._-]+";
              description = "`owner/name` on github.com.";
            };
            extraPackages = lib.mkOption {
              type = lib.types.listOf lib.types.package;
              default = [ ];
              description = "Tools beyond agent-sandbox's `commonTools` and `gh`.";
            };
            registries = lib.mkOption {
              type = lib.types.listOf (lib.types.enum (builtins.attrNames registryGroups));
              default = [ ];
              description = "Package-registry groups of Claude Code's cloud preset this repo's lockfiles use.";
            };
            extraDomains = lib.mkOption {
              type = lib.types.attrsOf lib.types.anything;
              default = { };
              description = "More `allowedDomains` entries (domain or domain/path -> `\"*\"` or methods).";
            };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = presetClash == [ ];
        message = "agent-sandbox: registry-group keys cover a base host (GitHub/Anthropic pinning): ${toString presetClash}";
      }
    ];
    home.packages = lib.mapAttrsToList mkRepoSandbox cfg.repos;
    # project-sessions' runner contract (W2, plugin 2.2.0; names defined by skills). In the
    # settings `env`, not a shell profile: hub sessions are --bg and see the daemon's env.
    # RUNNER fills conduct.md's hub-section runner words and arms its launch guard (the A1
    # ask; unset, the guard does nothing). SANDBOX_ROOTS covers every clone and job clone:
    # under it `status` prints "sandbox <name>", `ensure` exits 7 and the hooks start no
    # project session (G13: a host session there opened a stray trust prompt).
    programs.claude-code.settings.env = {
      PROJECT_SESSIONS_RUNNER = "asb-";
      PROJECT_SESSIONS_RUNNER_BRANCH_PREFIX = "asb/";
      PROJECT_SESSIONS_SANDBOX_ROOTS = "${stateDir}/work";
    };
    # Bypass mode inside the sandbox only: this settings file lives in each sandbox's own
    # CLAUDE_CONFIG_DIR, never the host's. The host keeps its ask rules and every deny.
    # Upstream searched (pinned home-manager): programs.claude-code.configDir is one str,
    # one config dir per home; a dir per sandboxed repo has no option, so xdg.stateFile.
    xdg.stateFile = lib.concatMapAttrs (
      name: _:
      {
        # The host's own global context, from the same source (programs.claude-code.context
        # and .rules): one source, no second copy.
        "agent-sandbox/claude/${name}/CLAUDE.md".source = config.programs.claude-code.context;
        "agent-sandbox/claude/${name}/rules/agent-sandbox.md".text = sandboxAddendum;
      }
      // lib.mapAttrs' (
        rule: v:
        lib.nameValuePair "agent-sandbox/claude/${name}/rules/${rule}.md" (
          if builtins.isString v then { text = v; } else { source = v; }
        )
      ) config.programs.claude-code.rules
      // {
        "agent-sandbox/claude/${name}/settings.json" = {
          text = builtins.toJSON {
            permissions.defaultMode = "bypassPermissions";
            skipDangerousModePermissionPrompt = true;
            # No AI attribution on commits or PRs (claude/CLAUDE.md § Git authorship). The
            # host's one setting, read here: this CLAUDE_CONFIG_DIR never sees the host's.
            # Measured 2026-12-22: without it the sandbox added a Co-Authored-By trailer
            # and a PR footer.
            inherit (config.programs.claude-code.settings) attribution outputStyle;
          };
        };
      }
    ) cfg.repos;
  };
}

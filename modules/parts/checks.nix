# ---- Checks: `nix flake check` enforces formatting + lint + hooks ------
# Lint/format only, to keep merge CI fast. The host toplevels are
# deliberately NOT checks: BUILDING them is too slow for merge CI (sized when
# the Pi's uncached vendor kernel took ~1h, before 2026-12-21's mainline switch;
# raspberry's toplevel is built by warm-raspberry-cache.yml;
# see docs/map/hosts.md). Merge CI instead EVALUATES the host configs
# (cheap, catches config/eval errors) without building — see
# .github/workflows/nix-ci.yml.
#
# `checks.formatting` and `checks.pre-commit` are NOT here: they come from the
# treefmt-nix / git-hooks.nix flakeModules in modules/parts/devshell.nix, and
# `checks.deploy-schema` from modules/parts/deploy.nix. flake-parts declares `checks` as
# `lazyAttrsOf types.package` (pinned modules/checks.nix:14), so every file that
# declares checks merges into one per-system attrset — and every entry must be a derivation,
# which is why none of these are a bare `runCommand` argument set.
{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  inherit (config.fleet.identityArgs) loginName;
  # Read from config.fleet — NOT identityArgs, which is the attrset a consumer replaces.
  inherit (config.fleet) domainName;

  # ---- the documentation INDEXES, in one place -----------------------------
  #
  # DERIVED, not listed: CLAUDE.md, docs/repo-map.md and every docs/map/*.md.
  # The per-path detail lives in the map files (hosts/ in docs/map/hosts.md,
  # docs/*.md in docs/map/docs-index.md), so a hand-listed set rots on a MOVE.
  # readDir means a twelfth domain file is an index the moment it exists — the same reason nix-ci.yml's `legs` job reads the host
  # systems out of the flake rather than restating them. Two shapes because the two consumers differ: hosts-documented
  # greps STORE PATHS, docs-indexed resolves link targets relative to each
  # index's own directory inside `${self}` and so needs REPO-RELATIVE names.
  mapIndexNames = lib.naturalSort (
    lib.attrNames (
      lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".md" n) (builtins.readDir ../../docs/map)
    )
  );
  docIndexNames = [
    "CLAUDE.md"
    "docs/repo-map.md"
  ]
  ++ map (n: "docs/map/${n}") mapIndexNames;
  docIndexPaths = [
    ../../CLAUDE.md
    ../../docs/repo-map.md
  ]
  ++ map (n: ../../docs/map + "/${n}") mapIndexNames;

  # ---- GENERATED documentation (ADR-012 § 5 step 5) --------------------------
  #
  # Hand-kept inventories rot; 75 of 146 line citations once had. So the two lists a
  # reader most needs exactly right — which hosts exist on which system, and which
  # `nix run .#<app>` exists on which system — are RENDERED from the flake into a marked
  # block in docs/map/entry-points.md. `hosts-documented` fails when the committed block
  # differs from this render, and `nix run .#docs-generate` rewrites the block.
  #
  # Facts only, no prose column: a role or description column would be prose again, and
  # CLAUDE.md § Overview keeps that. Not `nixosOptionsDoc`: ADR-002 §9.5 measured it and
  # held it back ("At `warningsAreErrors = false` it is a gate that cannot fail", and
  # `home-manager.users` renders as one opaque row), and a host or app list needs none of
  # it. The checks inventory is NOT rendered: a check reading `attrNames` of the checks
  # set it belongs to recurses.
  #
  # ADR-014 § 5 step 2 made it N named spans: `generatedBlocks` maps a span name to the doc
  # that holds it and the lines between its markers. ONE check (`hosts-documented`) proves
  # every span equals its render, and ONE writer (`docs-generate`) rewrites every span, both
  # from the same `render`, so the two cannot disagree. A new span is one attribute here.
  generatedMarkers = name: {
    begin = "<!-- BEGIN GENERATED: ${name}, regenerate with: nix run .#docs-generate -->";
    end = "<!-- END GENERATED: ${name} -->";
  };
  generatedBlocks =
    lib.mapAttrs
      (
        name: b:
        let
          m = generatedMarkers name;
        in
        b
        // {
          inherit (m) begin end;
          render =
            lib.concatStringsSep "\n" (
              [
                m.begin
                ""
              ]
              ++ b.lines
              ++ [
                ""
                m.end
              ]
            )
            + "\n";
        }
      )
      {
        flake-outputs = {
          doc = "docs/map/entry-points.md";
          lines = flakeOutputsLines;
        };
      };
  # One TSV row per span (name, repo-relative doc, doc in the store, render, begin, end):
  # what the check and the writer both loop over.
  generatedManifest =
    pkgs:
    pkgs.writeText "generated-blocks.tsv" (
      lib.concatStrings (
        lib.mapAttrsToList (
          name: b:
          "${name}\t${b.doc}\t${../.. + "/${b.doc}"}\t${pkgs.writeText "${name}.md" b.render}\t${b.begin}\t${b.end}\n"
        ) generatedBlocks
      )
    );
  flakeOutputsLines =
    let
      code = s: "`${s}`";
      hostRow =
        output: name: c:
        let
          profile = "hosts/${name}.nix";
        in
        "| ${code name} | ${code output} | ${code c.pkgs.stdenv.hostPlatform.system} | ${
          if builtins.pathExists (../../hosts + "/${name}.nix") then code profile else "—"
        } |";
      hostRows =
        lib.mapAttrsToList (hostRow "darwinConfigurations") config.flake.darwinConfigurations
        ++ lib.mapAttrsToList (hostRow "nixosConfigurations") config.flake.nixosConfigurations;
      appSystems = lib.attrNames config.flake.apps;
      appNames = lib.naturalSort (
        lib.unique (lib.concatMap (s: lib.attrNames config.flake.apps.${s}) appSystems)
      );
      appRow =
        n:
        "| ${code n} | "
        + lib.concatMapStringsSep " | " (s: if config.flake.apps.${s} ? ${n} then "yes" else "") appSystems
        + " |";
    in
    [
      "| Host | Output | System | Profile |"
      "|---|---|---|---|"
    ]
    ++ hostRows
    ++ [
      ""
      ("| App | " + lib.concatMapStringsSep " | " code appSystems + " |")
      ("|---|" + lib.concatMapStrings (_: "---|") appSystems)
    ]
    ++ map appRow appNames;

  # The ONE shared shape in this file, born for the per-host daemon checks
  # (`nix-daemon-{macos,raspberry}`). The bar for reaching for it: the check
  # wants exactly this behaviour — report EVERY broken leg, not the first.
  mkHostContract =
    {
      pkgs,
      name,
      subject,
      expect,
      advice,
    }:
    let
      broken = builtins.filter (e: !e.ok) expect;
    in
    pkgs.runCommand name { } (
      if broken == [ ] then
        ''
          echo "${subject}: ${toString (builtins.length expect)} assertions ok" > "$out"
        ''
      else
        ''
          echo "${name}: ${subject} — broken." >&2
          ${lib.concatMapStringsSep "\n" (e: ''echo "  ✘ ${e.name}" >&2'') broken}
          echo "" >&2
          ${lib.concatMapStringsSep "\n" (l: ''echo "${l}" >&2'') advice}
          exit 1
        ''
    );
in
{
  perSystem =
    { pkgs, self', ... }:
    {
      checks =
        # DARWIN-ONLY, and only where a darwin DERIVATION must be built or run, never
        # because a check merely evaluates darwinConfigurations.macos (that evaluates on
        # linux, and push CI builds only checks.aarch64-linux). Three checks qualify:
        #   claude-settings-merger   EXECUTES macos's activation text, which calls
        #                            aarch64-darwin store paths (jq, coreutils).
        #   claude-managed-settings  takes system.build.claudeManagedSettings, a
        #                            darwin-built derivation, as a build input.
        #   raspberry-wifi-roster    runs packages.raspberry-wifi-creds, which exists
        #                            on aarch64-darwin only (a Keychain tool).
        #   raspberry-wifi-push-generate  runs packages.raspberry-wifi-push, whose
        #                            no---conf path is that same Keychain tool.
        # Anything else goes in an all-systems block, or the push lane never runs it.
        lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          # ---- the claude-code settings merger, exercised on its REAL activation text ----
          #
          # modules/home/claude-code-settings.nix merges the Nix floor, the operator overlay
          # and the live file through home-manager's mkImpureConfigMerger plus three
          # pre-checks. Those were tested by hand once (b7b3e71e); this replays the same cases
          # on every darwin check run. It takes macos's own claudeCodeSettingsMerge entry
          # (`.data`), rewrites the home paths into the build's $TMPDIR, stubs the three
          # home-manager helpers (run/warnEcho/errorEcho), and asserts. darwin-only: the
          # script's jaq/coreutils are darwin store paths.
          claude-settings-merger =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              script = pkgs.writeText "claude-settings-merge.sh" hm.home.activation.claudeCodeSettingsMerge.data;
              inherit (hm.home) homeDirectory;
              overlay = "${hm.xdg.configHome}/nix-config/claude-settings.overlay.json";
              storeJson = pkgs.writeText "store-settings.json" "{}";
            in
            pkgs.runCommand "claude-settings-merger"
              {
                nativeBuildInputs = [
                  pkgs.jq
                  pkgs.gnused
                ];
              }
              ''
                set -u
                H=$TMPDIR/home
                mkdir -p "$H"
                # Placeholder pass, so the second rule cannot re-match the first one's output.
                sed -e "s|${overlay}|@OV@|g" -e "s|${homeDirectory}|@H@|g" ${script} \
                  | sed -e "s|@OV@|$H/overlay.json|g" -e "s|@H@|$H|g" > merge.sh
                if grep -qF "${homeDirectory}" merge.sh; then echo "real home path left in merge.sh"; exit 1; fi
                cat > stubs.sh <<'EOS'
                errorEcho() { echo "ERROR: $*" >&2; }
                warnEcho() { echo "WARN: $*" >&2; }
                run() { if [[ -v DRY_RUN ]]; then echo "would: $*"; else "$@"; fi; }
                EOS
                S=$H/.claude/settings.json
                merge() { bash -c "set -eu; source $PWD/stubs.sh; source $PWD/merge.sh"; }
                fresh() { rm -rf "$H/.claude" "$H/.claude-work" "$H/overlay.json"; mkdir -p "$H/.claude"; }
                fail() { echo "FAIL: $*"; exit 1; }
                mode() { stat -c %a "$1"; }

                # 1 precedence (live < overlay < Nix) and array REPLACE
                fresh
                echo '{"model":"mine","keepMe":1,"permissions":{"deny":["OLD"]}}' > "$S"
                echo '{"model":"overlay","ovKey":true}' > "$H/overlay.json"
                merge || fail "1 merge rc"
                [ "$(jq -r .model "$S")" = overlay ] || fail "1 overlay must beat the live file"
                [ "$(jq -r .keepMe "$S")" = 1 ] || fail "1 a live-only key must survive"
                [ "$(jq -r .ovKey "$S")" = true ] || fail "1 an overlay key must land"
                jq -e '.permissions.deny | index("OLD") == null' "$S" >/dev/null || fail "1 the Nix deny list must replace, not append"
                echo "ok 1 precedence + array replace"

                # 2 truncated file -> backed up, reset, mode 600
                fresh; printf '{"a":' > "$S"
                merge 2>/dev/null || fail "2 rc"
                ls "$H/.claude" | grep -q corrupt || fail "2 no backup"
                jq -e 'type == "object"' "$S" >/dev/null || fail "2 not an object"
                [ "$(mode "$S")" = 600 ] || fail "2 mode"
                echo "ok 2 corrupt file backed up and reset"

                # 3 two JSON values -> treated as corrupt
                fresh; printf '{}{}' > "$S"
                merge 2>/dev/null || fail "3 rc"
                ls "$H/.claude" | grep -q corrupt || fail "3 no backup"
                echo "ok 3 {}{} treated as corrupt"

                # 4 existing 644 -> forced 600
                fresh; echo '{}' > "$S"; chmod 644 "$S"
                merge || fail "4 rc"
                [ "$(mode "$S")" = 600 ] || fail "4 mode $(mode "$S")"
                echo "ok 4 force 600"

                # 5 store symlink -> replaced by a real file
                fresh; ln -s ${storeJson} "$S"
                merge || fail "5 rc"
                [ ! -L "$S" ] || fail "5 still a symlink"
                [ "$(mode "$S")" = 600 ] || fail "5 mode"
                echo "ok 5 store symlink migrated"

                # 6 corrupt overlay -> ignored, merge still succeeds
                fresh; echo '{"x":1}' > "$S"; echo nope > "$H/overlay.json"
                merge 2>/dev/null || fail "6 rc"
                [ "$(jq -r .x "$S")" = 1 ] || fail "6 live key lost"
                echo "ok 6 corrupt overlay ignored"

                # 7 idempotent
                fresh; merge; cp "$S" first.json; merge
                cmp -s "$S" first.json || fail "7 second run changed the file"
                echo "ok 7 idempotent"

                # 8 DRY_RUN writes nothing
                fresh; echo '{"d":1}' > "$S"
                bash -c "set -eu; DRY_RUN=1; source $PWD/stubs.sh; source $PWD/merge.sh" >/dev/null
                [ "$(cat "$S")" = '{"d":1}' ] || fail "8 DRY_RUN wrote"
                echo "ok 8 DRY_RUN"

                # 9 concurrency: paired parallel runs, no failure, no EEXIST, valid 600 result
                fresh; merge; : > cc.err; f=0
                for i in $(seq 25); do
                  echo "{\"r\":$i}" > "$S"
                  merge 2>>cc.err & p1=$!; merge 2>>cc.err & p2=$!
                  wait $p1 || f=$((f+1)); wait $p2 || f=$((f+1))
                done
                grep -q 'File exists' cc.err && fail "9 EEXIST"
                jq -e 'type == "object"' "$S" >/dev/null || fail "9 invalid JSON"
                [ "$(mode "$S")" = 600 ] || fail "9 mode"
                # A conflict refusal ("changed during activation") is the merger working as
                # designed, so only failures WITHOUT that message count.
                other=$(grep -v 'changed during activation' cc.err | grep -c ERROR || true)
                [ "$other" = 0 ] || fail "9 unexpected errors: $(cat cc.err)"
                echo "ok 9 concurrency ($f conflict refusals of 50)"

                touch "$out"
              '';
        }
        # ALL SYSTEMS from here to `nix-daemon-macos`. These seven only READ text and
        # EVALUATE values (darwinConfigurations included: evaluating a darwin config
        # needs no darwin builder), so no aarch64-darwin derivation enters their build
        # closure. Never move them back under isDarwin: push CI is linux-only, so a
        # darwin-gated check is never built on main (rule1d-guard-knows-the-pi went RED
        # unseen that way, 2026-12-02).
        // {
          # ---- gmail-filters-plan keeps terranix-drift's exit contract -------------------
          #
          # The real wrapper (packages/gmail-filters.nix passthru.plan) over a stub gmailctl:
          # an empty diff is 0, a non-empty one 2 (drift), a failing gmailctl 1 (error, never
          # drift, even when it printed something), and a missing token 1. Portable: the
          # wrapper needs no Keychain, the stub needs no Gmail.
          gmail-filters-plan =
            let
              stub = pkgs.writeShellScriptBin "gmailctl" ''
                printf '%s' "$STUB_OUT"
                exit "$STUB_RC"
              '';
              inherit ((pkgs.callPackage ../../packages/gmail-filters.nix { gmailctl = stub; })) plan;
            in
            pkgs.runCommand "gmail-filters-plan-check" { } ''
              export GMAIL_FILTERS_CLIENT_ID=id GMAIL_FILTERS_CLIENT_SECRET=secret
              export GMAIL_FILTERS_DIR=$TMPDIR/gmail XDG_STATE_HOME=$TMPDIR/state
              mkdir -p "$GMAIL_FILTERS_DIR" "$XDG_STATE_HOME/gmail-filters"
              touch "$GMAIL_FILTERS_DIR/config.jsonnet"
              echo '{}' > "$XDG_STATE_HOME/gmail-filters/token.json"
              expect() {
                # `stub_out`, never `out`: $out is this derivation's output path.
                want=$1 stub_out=$2 rc=$3
                got=0
                STUB_OUT=$stub_out STUB_RC=$rc ${plan}/bin/gmail-filters-plan -detailed-exitcode -lock=false > /dev/null 2>&1 || got=$?
                [ "$got" = "$want" ] || { echo "gmail-filters-plan: out=[$stub_out] rc=$rc gave $got, want $want" >&2; exit 1; }
              }
              expect 0 "" 0
              expect 2 "Filters:" 0
              expect 1 "" 1
              expect 1 "partial" 3
              rm "$XDG_STATE_HOME/gmail-filters/token.json"
              expect 1 "" 0
              touch "$out"
            '';

          # ---- bootstrap.sh is the highest-stakes unwrapped script, not the ONLY one -
          #
          # Two tracked `.sh` files are `builtins.readFile`d into a
          # `writeShellApplication` and so shellchecked by BUILDING it
          # (packages/design-tokens/build.sh, packages/email-signature/signature.sh).
          # The others are unwrapped:
          #
          #   bootstrap.sh                 gated — by this check.
          #   scripts/drv-snapshot.sh      gated — by `drv-snapshot-lint`, in the
          #     ungated block below.
          #   nix-secrets' tests/grammar.sh
          #     gated — by `keychain-secrets-grammar-lint`, in that lego's own
          #     checks/ dir. It cannot be a derivation (its assertions need a login
          #     Keychain the build sandbox has not got), but "cannot be RUN" is not
          #     "cannot be CHECKED" — shellcheck needs no Keychain.
          #   .claude/hooks/tests/*.sh DELIBERATELY NOT LINTED: claude-config-lint.yml
          #     RUNS them under `gate` (stronger than a lint), and shellcheck's only
          #     findings there (SC2016/SC1003) are false positives by construction —
          #     the single quotes hold the literal command text the guard judges.
          #
          # And there is no blanket fallback: treefmt.nix is REWRITE-only by design
          # and enables no shellcheck or shfmt, so the only shellcheck this tree has
          # is `writeShellApplication`'s, actionlint's `-shellcheck` over `run:`
          # blocks, and the checks named above.
          #
          # SHELLCHECK IS A BASH GATE, NOT A SHELL GATE. It refuses zsh outright
          # (SC1071, "ShellCheck only supports sh/bash/dash/ksh"), so nothing here
          # covers a `.zsh` file or a zsh-shebanged script — and zsh's lack of
          # implicit IFS field splitting makes `for f in $files` a silent one-shot
          # loop that exits 0, exactly the class of bug a lint is wanted for. No
          # tracked `.sh` file is zsh today, so the gap is latent rather than live; it
          # goes live the day someone adds a zsh script.
          #
          # bootstrap.sh still earns being named first. It CANNOT be wrapped: it runs
          # on a Mac that has no Nix yet, so it is plain bash copied out-of-band
          # through `curl … | bash` — and it runs as the user, calls sudo, and
          # deletes an APFS volume.
          #
          # It also asserts the ONE invariant bootstrap.sh shares with the flake:
          # its clone dir (`$HOME/Developer/github.com/$FLAKE_OWNER/$FLAKE_REPO`)
          # must equal hosts.nix's `operatorFlakeRelPath`. If they disagree the
          # /etc/nix-darwin symlink silently dangles, activation still SUCCEEDS, and
          # `activate` builds through a pointer at nothing. A string compare sees it.
          bootstrap-lint =
            let
              expectedPrefix = "Developer/github.com/${config.fleet.orgName}/${config.fleet.repoName}";
              expectedFlake = "github:${config.fleet.orgName}/${config.fleet.repoName}";
              script = builtins.readFile ../../bootstrap.sh;
              problems =
                lib.optional (
                  !lib.hasInfix ''FLAKE_DEFAULT="${expectedFlake}"'' script
                ) "bootstrap.sh's FLAKE_DEFAULT is not ${expectedFlake}"
                ++ lib.optional (
                  !lib.hasInfix ''REPO_DIR="$HOME/Developer/github.com/$FLAKE_OWNER/$FLAKE_REPO"'' script
                ) "bootstrap.sh no longer builds the clone path as $HOME/Developer/github.com/<owner>/<repo>";
            in
            pkgs.runCommand "bootstrap-lint" { nativeBuildInputs = [ pkgs.shellcheck ]; } (
              ''
                shellcheck --shell=bash ${../../bootstrap.sh}
              ''
              + (
                if problems == [ ] then
                  ''
                    echo "bootstrap.sh clones to ~/${expectedPrefix}, which is what hosts.nix symlinks /etc/nix-darwin at" > "$out"
                  ''
                else
                  ''
                    echo "bootstrap-lint: bootstrap.sh and the flake disagree about where this repo lives." >&2
                    ${lib.concatStringsSep "\n" (map (x: ''echo "  ✘ ${x}" >&2'') problems)}
                    echo "modules/parts/hosts.nix builds /etc/nix-darwin -> ~/${expectedPrefix}/flake.nix." >&2
                    echo "A disagreement leaves that symlink DANGLING, and a dangling one is silent:" >&2
                    echo "activation succeeds and darwin-rebuild ignores the broken link." >&2
                    exit 1
                  ''
              )
            );

          # ---- The shell-init ORDERING contract, tested for the first time ----
          #
          # TWO modules write into the SAME three home-manager options, and the
          # whole correctness argument is which one lands first:
          #
          #   nix-secrets' modules/home/client.nix  lib.mkAfter  (= 1500)
          #     exports every registered Keychain secret into the shell.
          #   modules/home/claude-bedrock-gate.nix        lib.mkOrder 1600
          #     reads CLAUDE_CODE_USE_BEDROCK and unsets it when no AWS identity
          #     resolves from ~/.aws/config.
          #
          # Run the gate BEFORE the loader and it sees an UNSET variable and does
          # nothing — silently, surfacing only as "no model responds". 1500 is
          # implicit in `mkAfter` and 1600 a bare literal in another file, so
          # nothing else ties them together.
          #
          # It reads the REAL macos config, not a fixture (a fixture would prove
          # nothing about the host); eval-only, so it runs on every system. The
          # loader's marker is DERIVED from `loaderRelPath`, so it cannot go stale.
          # ---- claude-plugin-install-order: add the marketplace, THEN install --------------
          #
          # claudeCodePluginInstall must sort after claudeCodePlugins (`marketplace add` of
          # every store-path marketplace) and before claudeCodeSettingsReassert (which
          # re-applies the Nix floor after install writes settings.json). 2026-12-31 G3a:
          # it sorted before the add, so a NEW marketplace's plugin failed to install on its
          # first activation while the old copy was already forced off. Reads the REAL macos
          # DAG through home-manager's own topoSort; eval-only, so it runs on every system.
          claude-plugin-install-order =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              sorted = inputs.home-manager.lib.hm.dag.topoSort hm.home.activation;
              names = map (e: e.name) (sorted.result or (throw "home.activation has a cycle"));
              pos = n: lib.lists.findFirstIndex (x: x == n) (throw "${n} is not in home.activation") names;
              claudeOrder = lib.filter (n: lib.hasPrefix "claudeCode" n) names;
              ok =
                pos "claudeCodeMarketplaceRepoint" < pos "claudeCodePluginInstall"
                && pos "claudeCodePlugins" < pos "claudeCodePluginInstall"
                && pos "claudeCodePluginInstall" < pos "claudeCodeSettingsReassert";
            in
            pkgs.runCommandLocal "claude-plugin-install-order" { } ''
              if [ ${lib.boolToString ok} != true ]; then
                echo "FAIL: claudeCodePluginInstall must follow claudeCodeMarketplaceRepoint and claudeCodePlugins and precede claudeCodeSettingsReassert"
                echo "actual order: ${lib.concatStringsSep " -> " claudeOrder}"
                exit 1
              fi
              touch "$out"
            '';

          bedrock-gate-after-loader =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              loaderMark = hm.programs.secrets.loaderRelPath;
              # From claude-bedrock-gate.nix's `gateShell`. A shell variable
              # PRIVATE to that snippet, so it marks the gate without pinning the
              # test's shape: it used to be `CLAUDE_CODE_USE_BEDROCK+x` (a
              # presence test, correct while anthropics/claude-code#8063 made
              # every string truthy) and became a truthiness `case` once that was
              # fixed. This check is about ORDERING, not about how the gate
              # decides, so it should survive the next such change too.
              gateMark = "__bedrock_on";

              surfaces = {
                "programs.zsh.envExtra (~/.zshenv)" = hm.programs.zsh.envExtra;
                "programs.bash.profileExtra (~/.bash_profile)" = hm.programs.bash.profileExtra;
                "programs.bash.bashrcExtra (~/.bashrc)" = hm.programs.bash.bashrcExtra;
              };

              # Ordering without an index-of: split on the loader line, then ask
              # whether the gate appears in what came BEFORE it.
              verdict =
                text:
                if !(lib.hasInfix loaderMark text) then
                  "the Keychain loader line is missing entirely"
                else if !(lib.hasInfix gateMark text) then
                  "the Bedrock gate is missing entirely"
                else if lib.hasInfix gateMark (builtins.head (lib.splitString loaderMark text)) then
                  "the Bedrock gate runs BEFORE the Keychain loader"
                else
                  null;

              broken = lib.filterAttrs (_: v: v != null) (lib.mapAttrs (_: verdict) surfaces);
            in
            pkgs.runCommand "bedrock-gate-after-loader" { } (
              if broken == { } then
                ''
                  echo "shell-init order ok on ${toString (lib.length (lib.attrNames surfaces))} surfaces: loader (mkAfter/1500) then bedrock gate (mkOrder 1600)" > "$out"
                ''
              else
                ''
                  echo "bedrock-gate-after-loader: the shell-init ordering contract broke." >&2
                  ${lib.concatStringsSep "\n" (lib.mapAttrsToList (k: v: ''echo "  ✘ ${k}: ${v}" >&2'') broken)}
                  echo "" >&2
                  echo "modules/home/claude-bedrock-gate.nix uses lib.mkOrder 1600 and MUST" >&2
                  echo "run after nix-secrets' modules/home/client.nix lib.mkAfter" >&2
                  echo "(= mkOrder 1500), which is what exports CLAUDE_CODE_USE_BEDROCK from" >&2
                  echo "the Keychain in the first place. Reversed, the gate reads an unset" >&2
                  echo "variable, does nothing, and Claude Code silently keeps a Bedrock" >&2
                  echo "route it cannot use. Fix the priorities; do not relax this." >&2
                  exit 1
                ''
            );

          # ---- Rule 1d names the Pi in JavaScript, twice --------------------
          #
          # `.claude/hooks/pretooluse-bash-guard.js` is the ONLY mechanical block
          # on the fleet's most expensive irreversible failure: a build on the
          # LIVE Pi's SD card, recoverable only by physically reflashing it
          # (~40 min, docs/raspberry-sd-flashing-runbook.md). It identifies the Pi
          # with a literal regex, `raspberry(?:-\d+)?(?:\.kattakath\.com|\.local)?`, because a
          # hook is plain node with no access to this flake.
          #
          # The hostname comes from nixosConfigurations and the domain from
          # config.fleet.domainName. Rename either and the guard matches nothing
          # — and the hook FAILS OPEN by construction (its catch emits
          # `{"decision":"approve"}`), so a non-match and a crash are
          # indistinguishable from "allowed". The rule-1d test suite carries the
          # SAME literal by hand, so it would keep passing against a guard that no
          # longer matches the real host. Two copies, one green CI, zero guard.
          #
          # This cannot make the hook read Nix, but it can make the rename LOUD:
          # a domain or host change now fails the build until both copies follow.
          rule1d-guard-knows-the-pi =
            let
              guard = builtins.readFile ../../.claude/hooks/pretooluse-bash-guard.js;
              suite = builtins.readFile ../../.claude/hooks/tests/rule1d-no-build-on-raspberry.sh;
              piName = "raspberry";
              # As it appears INSIDE the regex literal, where dots are escaped.
              escapedDomain = lib.replaceStrings [ "." ] [ "\\." ] domainName;
              problems =
                lib.optional (
                  !(config.flake.nixosConfigurations ? ${piName})
                ) "nixosConfigurations.${piName} is gone — rule 1d guards a host that no longer exists"
                ++
                  # ONE joined needle: the host and its domain as they sit side by side
                  # in the regex. Two separate substrings pass on the ~20 comment
                  # mentions of the host even when the PI_HOSTS literal is broken.
                  # The host is followed by an avahi-suffix group before the domain:
                  # `raspberry(?:-\d+)?(?:\.<domain>`.
                  lib.optional (!(lib.hasInfix "${piName}(?:-\\d+)?(?:\\.${escapedDomain}" guard))
                    "the guard's PI_HOSTS does not name ${piName}.${domainName} — it now matches NOTHING, and the hook fails open"
                ++
                  lib.optional (!(lib.hasInfix "${piName}.${domainName}" suite))
                    "the rule-1d suite does not exercise ${piName}.${domainName}, so it would pass against a disarmed guard";
            in
            pkgs.runCommand "rule1d-guard-knows-the-pi" { } (
              if problems == [ ] then
                ''
                  echo "rule 1d and its suite both name ${piName}.${domainName}" > "$out"
                ''
              else
                ''
                  echo "rule1d-guard-knows-the-pi: the raspberry build-block is out of sync with the fleet." >&2
                  ${lib.concatStringsSep "\n" (map (p: ''echo "  ✘ ${p}" >&2'') problems)}
                  echo "Update PI_HOSTS in .claude/hooks/pretooluse-bash-guard.js AND the PI=" >&2
                  echo "assignment in .claude/hooks/tests/rule1d-no-build-on-raspberry.sh." >&2
                  exit 1
                ''
            );

          # raspberry's journal redaction (modules/_lib/log-redactions.nix) fed real-shaped
          # lines through GO's `regexp` — Alloy's own engine — in Alloy's order. The 2026-11-03
          # hygiene audit found the old pattern redacting clock times and missing every
          # compressed IPv6 address; each case below pins one side of that.
          log-redaction =
            let
              patterns = import ../_lib/log-redactions.nix;
              canary = import ../_lib/redaction-canary.nix;
              cases = [
                # [ input expected ]
                [
                  "2026/11/03 12:34:56 started"
                  "2026/11/03 12:34:56 started"
                ]
                [
                  "took 1:02:03"
                  "took 1:02:03"
                ]
                [
                  "fe80::1 up"
                  "<ip6> up"
                ]
                [
                  "from 2001:db8::1 port 22"
                  "from <ip6> port 22"
                ]
                [
                  "2607:f2c0:e000::1234"
                  "<ip6>"
                ]
                [
                  "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
                  "<ip6>"
                ]
                [
                  "fe80::1%wlan0"
                  "<ip6>%wlan0"
                ]
                [
                  "bssid aa:bb:cc:dd:ee:ff"
                  "bssid <mac>"
                ]
                [
                  "AA-BB-CC-DD-EE-FF"
                  "<mac>"
                ]
                [
                  "std::vector<int> fmt::Display"
                  "std::vector<int> fmt::Display"
                ]
                [
                  "Failed password from 10.1.2.3 port 5"
                  "Failed password from <ip> port 5"
                ]
                [
                  "listening on ::1"
                  "listening on ::1"
                ]
                # The active canary's own line must come out fully redacted, or its
                # "arrived unredacted" rule would fire every day.
                [
                  "${canary.marker} ${lib.concatStringsSep " " canary.values}"
                  "${canary.marker} <ip6> <ip6> <mac>"
                ]
              ];
              main = pkgs.writeText "redact.go" ''
                package main

                import (
                	"encoding/json"
                	"fmt"
                	"os"
                	"regexp"
                )

                type pat struct{ Name, Expr, Replace string }

                func main() {
                	var ps []pat
                	var cs [][2]string
                	json.Unmarshal([]byte(os.Getenv("PATTERNS")), &ps)
                	json.Unmarshal([]byte(os.Getenv("CASES")), &cs)
                	bad := 0
                	for _, c := range cs {
                		got := c[0]
                		for _, p := range ps {
                			got = regexp.MustCompile(p.Expr).ReplaceAllLiteralString(got, p.Replace)
                		}
                		if got != c[1] {
                			bad++
                			fmt.Fprintf(os.Stderr, "  ✘ %q -> %q, want %q\n", c[0], got, c[1])
                		}
                	}
                	if bad > 0 {
                		os.Exit(1)
                	}
                	fmt.Printf("%d lines, %d patterns: all redacted as expected\n", len(cs), len(ps))
                }
              '';
            in
            pkgs.runCommand "log-redaction"
              {
                nativeBuildInputs = [ pkgs.go ];
                PATTERNS = builtins.toJSON patterns;
                CASES = builtins.toJSON cases;
              }
              ''
                export HOME="$TMPDIR" GOCACHE="$TMPDIR/go-cache" GO111MODULE=off
                cp ${main} redact.go
                go run redact.go > "$out"
              '';

          # The bash guard's TERRANIX_MUTATING_APP is DERIVED from the `-apply` suffix, so a
          # new stack is nudged the day it lands — but the per-stack worst case is a
          # hand-kept JS map, and it missed grafana and github once. Every `*-apply`
          # package must have a key there, or the nudge ships without its worst case.
          terranix-guard-knows-every-apply =
            let
              guard = builtins.readFile ../../.claude/hooks/pretooluse-bash-guard.js;
              stacks = map (lib.removeSuffix "-apply") (
                lib.filter (lib.hasSuffix "-apply") (lib.attrNames self'.packages)
              );
              # A key sits in the map as `"cf-zones":` or, when a bare identifier, `grafana:`.
              known = s: lib.hasInfix "\n  \"${s}\": " guard || lib.hasInfix "\n  ${s}: " guard;
              missing = lib.filter (s: !(known s)) stacks;
            in
            pkgs.runCommand "terranix-guard-knows-every-apply" { } (
              if missing == [ ] then
                ''
                  echo "TERRANIX_APPLY_WORST_CASE names every *-apply stack" > "$out"
                ''
              else
                ''
                  echo "terranix-guard-knows-every-apply: no worst case for: ${lib.concatStringsSep " " missing}" >&2
                  echo "Add each to TERRANIX_APPLY_WORST_CASE in .claude/hooks/pretooluse-bash-guard.js." >&2
                  exit 1
                ''
            );

          # ---- The composition API, exercised AS A STRANGER WOULD -------------
          #
          # `lib.mkDarwin` / `lib.mkNixos` are published outputs (flakehub-publish
          # ships this flake `visibility: public`), and every in-tree caller is the
          # operator, so consumer holes evaluate cleanly for the fleet (in 2026-09
          # mkDarwin/mkNixos leaked the operator's account, runners, casks and SSH
          # key to a stranger). This calls the builders the way
          # templates/default/flake.nix does and FORCES the attributes that carried
          # those failures. Eval-only, which is all it needs.
          #
          # Nothing else covers the template: the built-in templates schema never
          # evaluates it, and the template pins PUBLISHED main, so evaluating it as
          # a flake would test the release, not the working tree.
          #
          # HOW: `import` the template's flake.nix and call `outputs` with a STUB
          # engine whose `lib.mkDarwin` is the identity function, capturing the real
          # argument set; feed it to THIS tree's `config.flake.lib.mkDarwin`. That is
          # the only pure way to swap the engine (no getFlake, no --override-input).
          # Parsing the file as TEXT was rejected: it never exercises a builder.
          #
          # THE FIELD-SET LEG IS A PRECONDITION; the order is load-bearing.
          # `identity` travels via `specialArgs`, outside the type system, so a
          # renamed field fails as `attribute 'fullName' missing` deep inside
          # modules/home/default.nix with no mention of the template. So fields are
          # compared FIRST against the CLOSED `config.fleet.identityArgs`, and the
          # deep legs sit behind `lib.optionals fieldsAgree` (measured: a renamed
          # field gives a named RED instead of that stack trace).
          #
          # Forcing the right leaf is load-bearing for the rest. `home.stateVersion`
          # and an agent's `.enable` both pass while an identityArg is missing;
          # `home-manager.extraSpecialArgs` is the seam where all four values land, so
          # comparing it against the captured identity proves every field — domainName
          # included, which has no other observable leaf on `generic-darwin`.
          #
          # NOT COVERED: that the scaffolded flake works as a FLAKE. Its `apps` output
          # and its `self` reference are never forced (the stub `throw`s for both), and
          # nothing here fetches `inputs.nix-config` — so a broken `apps.macos` or a
          # bad input ref beyond the url string is still only found by running
          # `nix flake init -t` for real.
          template-consumer =
            let
              # The template, as Nix rather than as text. A SOURCE PATH LITERAL, so
              # `./hosts/macos.nix` inside it resolves next to it in the store copy.
              templateFlake = import ../../templates/default/flake.nix;

              captured =
                (templateFlake.outputs {
                  # Only the template's `apps` output reads these, and this check
                  # forces `darwinConfigurations` alone. `throw` rather than a dummy:
                  # if the template ever starts reading them on THIS path, that must
                  # be a loud failure asking for this check to be taught, not a quiet
                  # evaluation against a lie.
                  self = throw "checks.template-consumer: the template's `self` is a flake-time value this check does not have";
                  nix-config = {
                    # The capture. Returns the argument set instead of building it.
                    lib.mkDarwin = args: args;
                    inputs = throw "checks.template-consumer: the template's nixpkgs is only needed by its `apps` output, which this check does not force";
                  };
                }).darwinConfigurations.macos;

              templateIdentity = captured.identity;
              templateLogin = templateIdentity.loginName;

              # The engine's accepted field set, read from the CLOSED submodule's
              # value rather than restated. Both lists come from `attrNames`, so they
              # are sorted and a plain `==` is a set comparison.
              engineFields = lib.attrNames config.fleet.identityArgs;
              templateFields = lib.attrNames templateIdentity;
              fieldsAgree = templateFields == engineFields;

              mac = config.flake.lib.mkDarwin captured;
              macHm = mac.config.home-manager.users.${templateLogin};

              # The same consumer, but with its host NAMED "macos" — which
              # hosts/generic-darwin.nix tells it to set for a bare darwin-rebuild.
              # Operator-only gates read local.operatorHost
              # (modules/darwin/operator-host.nix), never the hostname, so this
              # must still get none of them.
              namedMacos = config.flake.lib.mkDarwin (
                captured
                // {
                  extraModules = (captured.extraModules or [ ]) ++ [ { networking.hostName = "macos"; } ];
                }
              );
              namedHm = namedMacos.config.home-manager.users.${templateLogin};

              # mkNixos is the other half of the published API and the template does
              # NOT call it, so it rides the captured identity: these legs are the
              # 2026-09-16 operator-account leak, kept rather than dropped for want of
              # a template that exercises them.
              box = config.flake.lib.mkNixos {
                system = "aarch64-linux";
                hostname = "generic-linux";
                identity = templateIdentity;
                # Deliberately NO operatorSshKey — a consumer does not pass one.
                extraModules = [
                  {
                    system.stateVersion = "24.05";
                    networking.hostName = "templatebox";
                  }
                ];
              };
              boxUsers = box.config.users.users;

              # ---- C9: a stranger NAMING the operator's Pi ----------------------
              # mkNixos defaults `hostModule` to hosts/<hostname>.nix, so a consumer
              # passing `hostname = "raspberry"` with their OWN identity loads the
              # operator's whole Pi host. Two things must hold for that call:
              #   (a) it does not evaluate. The fail-closed slug assertion in
              #       modules/nixos/service-heartbeat.nix fires: hosts/raspberry.nix
              #       pings `raspberry-serving`, and a consumer's fleetHeartbeats is {}.
              #   (b) even past (a) — a consumer who ALSO passes the fleet's slug
              #       registry — it grants no operator key and no operator account.
              # The control is (b)'s own call: it MUST evaluate, so (a) failing proves
              # the assertion fired, not that this leg was misspelt into a vacuous red.
              # `tryEval` is shallow, so each forces the toplevel's drvPath inside it.
              strangerPi =
                extra:
                config.flake.lib.mkNixos (
                  {
                    system = "aarch64-linux";
                    hostname = "raspberry";
                    identity = templateIdentity;
                  }
                  // extra
                );
              evaluates =
                c: (builtins.tryEval (builtins.seq c.config.system.build.toplevel.drvPath true)).success;
              strangerPiBare = strangerPi { };
              strangerPiSlugged = strangerPi { fleetHeartbeats = config.fleet.heartbeats; };
              strangerPiKeys = lib.concatMap (u: u.openssh.authorizedKeys.keys or [ ]) (
                lib.attrValues strangerPiSlugged.config.users.users
              );
              operatorKeys = [
                (import ../../secrets/operator-key.nix)
                (import ../../secrets/operator-yubikey-ssh.nix)
              ];

              fieldList = f: lib.concatStringsSep ", " f;

              # `alwaysOnIds` in modules/home/claude-plugins.nix (sorted, so `==`
              # against `attrNames` is a set comparison). Written out
              # rather than read back: the check pins what a consumer MUST get, and a
              # change to the floor should have to change this line on purpose.
              consumerPluginFloor = [
                "brain-signals@kattakath"
                "nix-flake-kit@kattakath"
                "superhook@kattakath"
              ];

              problems =
                lib.optional (!fieldsAgree)
                  "templates/default/flake.nix's 'identity' declares { ${fieldList templateFields} }, but fleet.identityArgs accepts { ${fieldList engineFields} } — a consumer scaffolded from this template cannot evaluate"
                ++
                  lib.optional (templateFlake.inputs.nix-config.url != config.fleet.flakeRef)
                    "the template pins '${templateFlake.inputs.nix-config.url}', not ${config.fleet.flakeRef} — 'nix flake init -t' would scaffold a flake pointing at the wrong engine"
                ++ lib.optionals fieldsAgree (
                  # Forces the whole darwin + home-manager fixpoint for the TEMPLATE's
                  # own arguments.
                  lib.optional (
                    templateLogin == loginName
                  ) "the template ships the OPERATOR's login (${loginName}) as its placeholder identity"
                  ++
                    lib.optional
                      (
                        builtins.intersectAttrs templateIdentity mac.config.home-manager.extraSpecialArgs
                        != templateIdentity
                      )
                      "the template's identity does not survive into home-manager.extraSpecialArgs — some field is dropped or rewritten between mkDarwin and the home profile"
                  ++ lib.optional (
                    macHm.programs.git.settings.user.name != templateIdentity.fullName
                    || macHm.programs.git.settings.user.email != templateIdentity.userEmail
                  ) "the consumer's git identity is not the one the template declares"
                  ++
                    lib.optional
                      (mac.config.users.users ? ${loginName} || mac.config.system.primaryUser != templateLogin)
                      "the template's 'hostname' selected a host that creates the OPERATOR's account (${loginName}) — this is the 2026-09-15 regression, via the template"
                  ++
                    lib.optional
                      (
                        namedMacos.config.local.operatorHost
                        || namedHm.home.activation ? emailSignature
                        || namedHm.local.claudeOtel.enable
                      )
                      "a consumer whose host is NAMED 'macos' got operator-only behaviour — gate on local.operatorHost, never the hostname"
                  # Plugin choices are runtime state, not fleet shape: a consumer
                  # renders the always-on floor and nothing else. Compared on the RENDERED keys, so a personal id
                  # reaching the consumer by any path goes red, not just via `declared`.
                  ++
                    lib.optional
                      (lib.attrNames macHm.programs.claude-code.settings.enabledPlugins != consumerPluginFloor)
                      "the consumer's enabledPlugins are { ${fieldList (lib.attrNames macHm.programs.claude-code.settings.enabledPlugins)} }, expected only the always-on floor { ${fieldList consumerPluginFloor} } — gate the operator's plugin ids on local.operatorHost"
                  # The operator's personal CLIs (his data paths and Keychain items) are
                  # gated on local.operatorHost in modules/home/default.nix; a platform gate
                  # (isDarwin) would hand them to every consumer's Mac.
                  ++ (
                    let
                      # buku (his bookmark DB), jobspy (his job search), resend (his Keychain key);
                      # the generic dev CLIs next to them stay on every Mac by decision (#1028).
                      operatorOnlyTools = [
                        "buku"
                        "jobspy"
                        "resend"
                      ];
                      leaked = lib.filter (n: lib.elem n operatorOnlyTools) (map lib.getName macHm.home.packages);
                    in
                    lib.optional (leaked != [ ])
                      "the consumer's home.packages carry the operator's own CLIs { ${fieldList leaked} } — gate them on local.operatorHost (isMacosHost), not the platform"
                  )
                  ++ lib.optional (
                    boxUsers ? ${loginName}
                  ) "mkNixos created the OPERATOR's account (${loginName}) on a consumer's host"
                  ++ lib.optional (
                    boxUsers.${templateLogin}.openssh.authorizedKeys.keys != [ ]
                  ) "mkNixos granted SSH keys a consumer never asked for"
                  ++ lib.optional (lib.elem loginName box.config.nix.settings.trusted-users) "mkNixos put the operator in a consumer's nix trusted-users"
                  ++ lib.optional (evaluates strangerPiBare) "mkNixos { hostname = \"raspberry\"; } with a FOREIGN identity evaluated — the heartbeat-slug assertion no longer stops a stranger loading the operator's Pi host (C9)"
                  ++
                    lib.optional (!(evaluates strangerPiSlugged))
                      "control: mkNixos { hostname = \"raspberry\"; fleetHeartbeats = <fleet's>; } with a foreign identity did NOT evaluate, so the C9 leg above proves nothing — fix the leg"
                  ++
                    lib.optional (lib.any (k: lib.elem k operatorKeys) strangerPiKeys)
                      "mkNixos { hostname = \"raspberry\"; } with a FOREIGN identity granted the OPERATOR's SSH key (C9)"
                  ++
                    lib.optional (strangerPiSlugged.config.users.users ? ${loginName})
                      "mkNixos { hostname = \"raspberry\"; } with a FOREIGN identity created the OPERATOR's account (${loginName}) (C9)"
                );
            in
            pkgs.runCommand "template-consumer" { } (
              if problems == [ ] then
                ''
                  echo "templates/default/flake.nix's own arguments build mkDarwin (+ mkNixos on the same identity): ${fieldList templateFields}, host ${captured.hostname}, no operator state; mkNixos { hostname = raspberry; } refuses that identity" > "$out"
                ''
              else
                ''
                  echo "template-consumer: the published composition API leaks or breaks." >&2
                  ${lib.concatStringsSep "\n" (map (p: ''echo "  ✘ ${p}" >&2'') problems)}
                  echo "" >&2
                  echo "This check READS templates/default/flake.nix and builds with its own" >&2
                  echo "arguments; fix the template or the engine, never this literal — there" >&2
                  echo "isn't one any more. See modules/parts/compose.nix (identityArgs is" >&2
                  echo "REPLACED by a consumer; fleet constants belong in" >&2
                  echo "mkHomeManagerModule's inherit list) and modules/parts/identity.nix" >&2
                  echo "(the CLOSED submodule that defines the accepted field set)." >&2
                  exit 1
                ''
            );

          # ---- nix-darwin owns this daemon, and its settings must reach it ------
          #
          # Every host runs upstream Nix (ADR-018). The settings that make the fleet work —
          # the Cachix substituter + key, the operator's trusted-user grant (the
          # only escape from the raspberry narinfo negative-cache trap is a client-side
          # --narinfo-cache-negative-ttl that an untrusted daemon discards), and
          # flakes, which upstream still marks experimental — all arrive through
          # `nix.settings` now, so this asserts they are there.
          #
          # NOT COVERED: eval only. Whether the daemon RUNNING on the Mac picked
          # them up is a runtime fact (docs/new-mac-runbook.md).
          nix-daemon-macos =
            let
              mac = config.flake.darwinConfigurations.macos.config;
              ns = mac.nix.settings or { };
              daemons = mac.launchd.daemons or { };
            in
            mkHostContract {
              inherit pkgs;
              name = "nix-daemon-macos";
              subject = "macos: nix-darwin owns /etc/nix/nix.conf";
              expect = [
                {
                  name = "nix.enable is true — nix-darwin owns the daemon";
                  ok = mac.nix.enable or false;
                }
                {
                  name = "the Cachix substituter is in nix.settings";
                  ok = (ns.extra-substituters or [ ]) != [ ];
                }
                {
                  name = "its trusted public key rides the same path";
                  ok = (ns.extra-trusted-public-keys or [ ]) != [ ];
                }
                {
                  name = "the operator is in extra-trusted-users";
                  ok = (ns.extra-trusted-users or [ ]) != [ ];
                }
                {
                  name = "flakes + nix-command are on";
                  ok = lib.all (f: lib.elem f (ns.experimental-features or [ ])) [
                    "nix-command"
                    "flakes"
                  ];
                }
                {
                  name = "programs.nh.clean runs the fleet retention policy";
                  ok = daemons ? nh-clean;
                }
                {
                  name = "the Linux builder is nix-darwin's nix.linux-builder (darwin.linux-builder-vz)";
                  ok = mac.nix.linux-builder.enable or false;
                }
              ];
              advice = [
                "modules/parts/compose.nix owns these nix.settings; modules/darwin/nix.nix"
                "owns nh-clean and nix.linux-builder. With any of them missing, the Mac"
                "loses the cache, the trusted grant, flakes or its Linux builds."
              ];
            };
        }
        # The second darwin-only stretch; the block comment above `claude-settings-merger`
        # says why each check here cannot run on linux.
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          # ---- torrent-stack-start-gate: qbittorrent-nox never starts on an unproxied ini ----
          #
          # The agent's first argument must be the gate, and the gate must refuse (78) a
          # missing ini (a fresh Mac) and an exposed one before it can exec qbittorrent-nox,
          # and must end by exec'ing it on the module's port. The run uses the REAL
          # torrent-stack-check wrapper with HOME pointed at a scratch tree, so the ini it
          # reads is the fixture. The exposed fixture is the clean one with only [WebUI]
          # Address=* changed, and the clean one is proven clean by the check itself (never
          # by the gate: that would exec the daemon), so the 78 can only come from
          # WEBUI-NOT-LOOPBACK. Password_PBKDF2 is a dummy: the check tests presence only.
          torrent-stack-start-gate =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              ts = hm.services.torrent.server;
              gate = builtins.head hm.launchd.agents.qbittorrent-nox.config.ProgramArguments;
              iniWith = address: ''
                [BitTorrent]
                Session\AnonymousModeEnabled=true
                Session\LSDEnabled=false
                Session\ProxyPeerConnections=true

                [Network]
                PortForwardingEnabled=false
                Proxy\HostnameLookupEnabled=true
                Proxy\IP=127.0.0.1
                Proxy\Port=${toString ts.lanePort}
                Proxy\Profiles\BitTorrent=true
                Proxy\Profiles\Misc=true
                Proxy\Profiles\RSS=true
                Proxy\Type=SOCKS5

                [WebUI]
                Address=${address}
                Password_PBKDF2=dummy
              '';
              cleanIni = pkgs.writeText "qBittorrent-clean.ini" (iniWith "127.0.0.1");
              exposedIni = pkgs.writeText "qBittorrent-exposed.ini" (iniWith "*");
            in
            pkgs.runCommand "torrent-stack-start-gate" { } ''
              grep -q 'torrent-stack-check --ini-only' ${gate} || { echo "gate does not run torrent-stack-check --ini-only"; exit 1; }
              last=$(grep -v '^[[:space:]]*$' ${gate} | tail -n1)
              printf '%s\n' "$last" | grep -Eq '^[[:space:]]*exec [^ ]*qbittorrent-nox .*--webui-port=${toString ts.webuiPort}$' \
                || { echo "gate does not end with exec qbittorrent-nox --webui-port=${toString ts.webuiPort}: $last"; exit 1; }
              export HOME="$TMPDIR/home"
              ini="$HOME/.config/qBittorrent/qBittorrent.ini"
              mkdir -p "$(dirname "$ini")"
              rc=0; ${gate} > out 2>&1 || rc=$?
              [ "$rc" = 78 ] || { echo "missing ini: gate exited $rc, want 78"; cat out; exit 1; }
              cat ${cleanIni} > "$ini"
              rc=0; ${lib.getExe ts.check} --ini-only > out 2>&1 || rc=$?
              [ "$rc" = 0 ] || { echo "clean fixture: torrent-stack-check exited $rc, want 0"; cat out; exit 1; }
              cat ${exposedIni} > "$ini"
              rc=0; ${gate} > out 2>&1 || rc=$?
              [ "$rc" = 78 ] || { echo "exposed ini: gate exited $rc, want 78"; cat out; exit 1; }
              [ "$(sed -n 1,2p out)" = "$(printf 'FINDINGS\nWEBUI-NOT-LOOPBACK')" ] && ! sed -n 3p out | grep -q '^[A-Z-]*$' \
                || { echo "exposed ini: want exactly one finding, WEBUI-NOT-LOOPBACK"; cat out; exit 1; }
              echo "ok: gate refuses a missing ini and a WEBUI-NOT-LOOPBACK one (78); ends with exec qbittorrent-nox" > "$out"
              cat "$out"
            '';

          # ---- torrent-library-agents: Radarr, Sonarr, Jackett stay on loopback and on the lane ----
          #
          # Reads the three agents' REAL run scripts. Radarr and Sonarr must export the loopback
          # bind, the lane as ALL_PROXY and NO_PROXY for loopback, with updates and analytics
          # off. Jackett's FIRST command must be its gate, and the gate is RUN here against
          # scratch dirs: absent config seeds the required keys (0600), a config with another
          # ProxyType is refused (78) naming the key and printing no key material. The
          # library roots must lie outside savePath, and library.enable=false removes the agents.
          # The torrent capsule's off switches (lego-flakes P2 T3 Step 4, split in T3b): with both
          # services.torrent.{server,client}.enable off, the capsule contributes no agent, no package, no
          # plugin registration and no seeded config. The ON config must have all four, so the
          # check cannot pass vacuously.
          torrent-off-switch =
            let
              user = config.flake.darwinConfigurations.macos;
              agentNames = [
                "qbittorrent-nox"
                "torrent-policy"
                "prowlarr"
                "radarr"
                "sonarr"
                "jackett"
              ];
              pkgPrefixes = [
                "qbittorrent"
                "torrent-"
                "recyclarr"
              ];
              pick =
                c:
                let
                  h = c.home-manager.users.${loginName};
                in
                {
                  agents = lib.filter (n: lib.elem n agentNames) (lib.attrNames h.launchd.agents);
                  packages = lib.filter (n: lib.any (p: lib.hasPrefix p n) pkgPrefixes) (
                    map (p: p.pname or p.name or "") h.home.packages
                  );
                  plugins = lib.filter (n: n == "torrent-ops@kattakath") (
                    lib.attrNames h.programs.claude-code.settings.enabledPlugins
                  );
                  # The torrent-ops seed and Recyclarr's rendered app data.
                  configs = lib.filter (n: lib.hasPrefix "torrent-ops/" n || lib.hasInfix "recyclarr" n) (
                    lib.attrNames h.xdg.configFile
                  );
                };
              on = pick user.config;
              with' =
                roles:
                pick
                  (user.extendModules {
                    modules = [
                      {
                        home-manager.users.${loginName}.services.torrent = lib.mapAttrs (_: v: {
                          enable = lib.mkForce v;
                        }) roles;
                      }
                    ];
                  }).config;
              off = with' {
                server = false;
                client = false;
              };
              # The roles are independent (T3b): the client alone keeps the CLI, its seeded config
              # and the plugin, and runs no agent.
              clientOnly = with' {
                server = false;
                client = true;
              };
              nonEmpty = s: s.agents != [ ] && s.packages != [ ] && s.plugins != [ ] && s.configs != [ ];
              total = s: lib.length (s.agents ++ s.packages ++ s.plugins ++ s.configs);
            in
            assert lib.assertMsg (nonEmpty on)
              "torrent-off-switch: the ON config lacks a torrent contribution, so the check would pass vacuously: ${builtins.toJSON on}";
            assert lib.assertMsg (
              total off == 0
            ) "torrent-off-switch: both torrent roles off still contribute ${builtins.toJSON off}";
            assert lib.assertMsg
              (
                clientOnly.agents == [ ]
                && clientOnly.packages == [ "torrent-ops" ]
                && clientOnly.plugins == [ "torrent-ops@kattakath" ]
                && clientOnly.configs == [ "torrent-ops/config.json" ]
              )
              "torrent-off-switch: the client role alone should give only the CLI, its config and the plugin: ${builtins.toJSON clientOnly}";
            pkgs.runCommand "torrent-off-switch" { }
              "echo 'torrent off: 0 agents, 0 packages, 0 plugin registrations, 0 seeded configs' > $out";

          # The browser capsule's off switches (lego-flakes P2 T4 Step 4): with
          # programs.browser.{opera,opera.bookmarks,pinnedChrome}.enable off, the capsule contributes no
          # package, agent, session variable, activation step, seeded config or agy MCP server. The
          # bookmarks module gates on its own flag, not opera's, so "off" names all three. The ON
          # config must have every kind, so the check cannot pass vacuously.
          browser-off-switch =
            let
              user = config.flake.darwinConfigurations.macos;
              pick =
                c:
                let
                  h = c.home-manager.users.${loginName};
                in
                {
                  packages = lib.filter (
                    n:
                    lib.hasPrefix "opera-" n
                    || lib.elem n [
                      "playwright-chrome-mcp"
                      "chrome-devtools-cft-mcp"
                    ]
                  ) (map (p: p.pname or p.name or "") h.home.packages);
                  agents = lib.filter (lib.hasPrefix "opera-") (lib.attrNames h.launchd.agents);
                  sessionVariables = lib.filter (n: lib.hasPrefix "OPERA_" n || n == "PUPPETEER_EXECUTABLE_PATH") (
                    lib.attrNames h.home.sessionVariables
                  );
                  activation = lib.filter (
                    n:
                    lib.elem n [
                      "operaPreferences"
                      "qwenPageTools"
                    ]
                  ) (lib.attrNames h.home.activation);
                  configs = lib.filter (lib.hasPrefix "opera-bookmarks/") (lib.attrNames h.xdg.configFile);
                  extraDependencies = lib.filter (n: n == "pinned-chrome-layout-check") (
                    map (d: d.pname or d.name or "") h.home.extraDependencies
                  );
                  agyServers = lib.filter (
                    n:
                    lib.elem n [
                      "playwright"
                      "chrome-devtools"
                    ]
                  ) (lib.attrNames (h.programs.antigravity-cli.mcpServers or { }));
                };
              on = pick user.config;
              with' =
                flags: extra:
                pick
                  (user.extendModules {
                    modules = [
                      {
                        home-manager.users.${loginName}.programs.browser = {
                          opera.enable = lib.mkForce flags.opera;
                          opera.bookmarks.enable = lib.mkForce flags.bookmarks;
                          pinnedChrome.enable = lib.mkForce flags.pinnedChrome;
                        };
                      }
                      { home-manager.users.${loginName}.programs.browser = extra; }
                    ];
                  }).config;
              off = with' {
                opera = false;
                bookmarks = false;
                pinnedChrome = false;
              } { };
              # The two halves are independent: pinned Chrome alone keeps its launchers, its
              # PUPPETEER path, qwen's page-tools step and agy's servers, and nothing of Opera.
              chromeOnly = with' {
                opera = false;
                bookmarks = false;
                pinnedChrome = true;
              } { };
              # The seeded config ON: one bookmarks setting off its default (a loopback bind, so the
              # bind assertion holds) writes config.json, and nothing else moves.
              overridden = with' {
                opera = true;
                bookmarks = true;
                pinnedChrome = true;
              } { opera.bookmarks.settings.cdp.bind = lib.mkForce "::1"; };
              # The bookmarks module gates on its own flag: with Opera off it still gives its two
              # CLIs and their Node paths, and nothing of Opera's launcher or pinned Chrome.
              bookmarksOnly = with' {
                opera = false;
                bookmarks = true;
                pinnedChrome = false;
              } { };
              kinds = s: lib.attrValues s;
              total = s: lib.length (lib.concatLists (kinds s));
              # The bookmarks config.json is written only when a setting differs from the plugin's
              # defaults (none on macos), so the plain ON config cannot require it; `overridden` does.
            in
            assert lib.assertMsg (lib.all (l: l != [ ]) (kinds (removeAttrs on [ "configs" ])))
              "browser-off-switch: the ON config lacks a browser contribution of some kind, so the check would pass vacuously: ${builtins.toJSON on}";
            assert lib.assertMsg (
              total off == 0
            ) "browser-off-switch: every browser flag off still contributes ${builtins.toJSON off}";
            assert lib.assertMsg
              (
                chromeOnly.agents == [ ]
                && chromeOnly.configs == [ ]
                && chromeOnly.extraDependencies == [ "pinned-chrome-layout-check" ]
                &&
                  lib.sort lib.lessThan chromeOnly.packages == [
                    "chrome-devtools-cft-mcp"
                    "playwright-chrome-mcp"
                  ]
                && chromeOnly.sessionVariables == [ "PUPPETEER_EXECUTABLE_PATH" ]
                && chromeOnly.activation == [ "qwenPageTools" ]
                && chromeOnly.agyServers != [ ]
              )
              "browser-off-switch: pinned Chrome alone should give only its launchers, PUPPETEER path, qwen step and agy servers: ${builtins.toJSON chromeOnly}";
            assert lib.assertMsg
              (
                overridden.configs == [ "opera-bookmarks/config.json" ]
                && removeAttrs overridden [ "configs" ] == removeAttrs on [ "configs" ]
              )
              "browser-off-switch: a bookmarks override should add only config.json to the ON config: ${builtins.toJSON overridden}";
            assert lib.assertMsg
              (
                lib.sort lib.lessThan bookmarksOnly.packages == [
                  "opera-bookmarks"
                  "opera-pinboards"
                ]
                &&
                  lib.sort lib.lessThan bookmarksOnly.sessionVariables == [
                    "OPERA_BOOKMARKS_NODE"
                    "OPERA_PINBOARDS_NODE"
                  ]
                &&
                  total (
                    removeAttrs bookmarksOnly [
                      "packages"
                      "sessionVariables"
                    ]
                  ) == 0
              )
              "browser-off-switch: bookmarks alone should give only its two CLIs and their Node paths: ${builtins.toJSON bookmarksOnly}";
            pkgs.runCommand "browser-off-switch" { }
              "echo 'browser off: 0 packages, 0 agents, 0 session variables, 0 activation steps, 0 seeded configs, 0 agy servers, 0 extra dependencies; an override adds only config.json; bookmarks alone gives its 2 CLIs' > $out";

          torrent-library-agents =
            let
              user = config.flake.darwinConfigurations.macos;
              hm = user.config.home-manager.users.${loginName};
              ts = hm.services.torrent.server;
              off =
                (user.extendModules {
                  modules = [
                    { home-manager.users.${loginName}.services.torrent.server.library.enable = lib.mkForce false; }
                  ];
                }).config.home-manager.users.${loginName}.launchd.agents;
              script = name: builtins.head hm.launchd.agents.${name}.config.ProgramArguments;
              outside = lib.all (d: d != ts.savePath && !(lib.hasPrefix "${ts.savePath}/" d)) [
                ts.library.libraryMoviesDir
                ts.library.libraryTamilMoviesDir
                ts.library.librarySeriesDir
              ];
              absentWhenOff = !(off ? radarr || off ? sonarr || off ? jackett);
              lane = toString ts.lanePort;
            in
            assert outside;
            assert absentWhenOff;
            pkgs.runCommand "torrent-library-agents" { nativeBuildInputs = [ pkgs.jq ]; } ''
              fail() { echo "$1"; exit 1; }
              for spec in "radarr RADARR ${toString ts.library.radarrPort}" "sonarr SONARR ${toString ts.library.sonarrPort}"; do
                set -- $spec
                s=$( [ "$1" = radarr ] && echo ${script "radarr"} || echo ${script "sonarr"} )
                for line in \
                  "export $2__SERVER__BINDADDRESS=127.0.0.1" \
                  "export $2__SERVER__PORT=$3" \
                  "export $2__UPDATE__AUTOMATICALLY=false" \
                  "export $2__UPDATE__MECHANISM=external" \
                  "export $2__LOG__ANALYTICSENABLED=false" \
                  "export ALL_PROXY=socks5://127.0.0.1:${lane}" \
                  "export NO_PROXY=127.0.0.1,localhost,::1"; do
                  grep -qxF "$line" "$s" || fail "$1: missing: $line"
                done
              done
              j=${script "jackett"}
              grep -qxF "export ALL_PROXY=socks5://127.0.0.1:${lane}" "$j" || fail "jackett: ALL_PROXY not the lane"
              grep -qxF "export NO_PROXY=127.0.0.1,localhost,::1" "$j" || fail "jackett: NO_PROXY missing"
              grep -Eq -- '^exec [^ ]*/jackett --NoUpdates --Port ${toString ts.library.jackettPort} --ListenPrivate -d ' "$j" || fail "jackett: exec line lacks --NoUpdates/--ListenPrivate/port"
              first=$(grep -Ev '^(#|set |export PATH=|$)' "$j" | head -n1)
              gate=''${first%% *}
              case "$gate" in */jackett-gate) ;; *) fail "jackett: first command is not the gate: $first" ;; esac

              export TMPDIR="$PWD"
              # Fresh Mac: absent config is seeded, mode 0600 in a 0700 dir.
              d="$PWD/fresh"
              "$gate" "$d" || fail "gate refused a fresh dir"
              [ "$(stat -c %a "$d")" = 700 ] || fail "data dir not 0700"
              [ "$(stat -c %a "$d/ServerConfig.json")" = 600 ] || fail "ServerConfig.json not 0600"
              jq -e '.Port == ${toString ts.library.jackettPort} and .LocalBindAddress == "127.0.0.1" and .AllowExternal == false and .UpdateDisabled == true and .ProxyType == 0 and .ProxyUrl == "127.0.0.1" and .ProxyPort == ${lane}' "$d/ServerConfig.json" > /dev/null || fail "seeded config lacks the required keys"
              # Existing config is never rewritten.
              jq '. + {APIKey: "fixture-secret-key"}' "$d/ServerConfig.json" > "$d/t" && mv "$d/t" "$d/ServerConfig.json"
              "$gate" "$d" || fail "gate refused a clean config"
              jq -e '.APIKey == "fixture-secret-key"' "$d/ServerConfig.json" > /dev/null || fail "gate rewrote an existing config"
              # Refusals: each wrong key exits 78, names itself, leaks nothing.
              for pair in 'ProxyType=2' 'ProxyUrl="10.0.0.1"' 'ProxyPort=1' 'LocalBindAddress="*"' 'AllowExternal=true'; do
                key=''${pair%%=*}
                jq --argjson v "''${pair#*=}" ". + {\"$key\": \$v}" "$d/ServerConfig.json" > "$d/bad.json"
                mkdir -p "$PWD/bad-$key"
                cp "$d/bad.json" "$PWD/bad-$key/ServerConfig.json"
                rc=0; "$gate" "$PWD/bad-$key" > out 2>&1 || rc=$?
                [ "$rc" = 78 ] || fail "$key: gate exited $rc, want 78"
                grep -q "$key" out || fail "$key: refusal does not name the key"
                ! grep -q 'fixture-secret-key' out || fail "$key: refusal printed key material"
              done
              echo "ok: radarr/sonarr bind loopback on the lane; jackett gate first, seeds, refuses 5 wrong keys (78); roots outside savePath; agents absent when disabled" > "$out"
              cat "$out"
            '';

          # ---- torrent-ops-on-path: the plugin's CLI is on the USER PATH, not only in sessions ----
          #
          # Same contract as opera-bookmarks-on-path (modules/features/torrent/packages/torrent-ops.nix says why): the
          # wrapper is in macos's home.packages (eval), it runs the pinned plugin on the Nix Node
          # (`--help` prints the usage and exits 0; the build sandbox has no `node` on PATH, so
          # that only works because the wrapper sets TORRENT_OPS_NODE), and with no launcher
          # anywhere it exits 127 instead of guessing.
          torrent-ops-on-path =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              wrappers = builtins.filter (p: (p.name or "") == "torrent-ops") hm.home.packages;
              wrapper = builtins.head wrappers;
              pinned = pkgs.callPackage ../features/torrent/packages/torrent-ops.nix {
                src = "${inputs.kattakath-skills}/plugins/torrent-ops";
              };
              absent = pkgs.callPackage ../features/torrent/packages/torrent-ops.nix {
                src = "/nonexistent-torrent-ops";
              };
            in
            assert lib.assertMsg (wrappers != [ ])
              "torrent-ops is not in macos's home.packages: shells lose the CLI (see modules/features/torrent/packages/torrent-ops.nix).";
            pkgs.runCommand "torrent-ops-on-path" { } ''
              export HOME="$TMPDIR"
              ${pinned}/bin/torrent-ops --help | grep -q '^usage: torrent-ops <verb>' \
                || { echo "torrent-ops --help did not print the usage"; exit 1; }
              rc=0; ${absent}/bin/torrent-ops --help > out 2>&1 || rc=$?
              [ "$rc" = 127 ] || { echo "no launcher: exited $rc, want 127"; cat out; exit 1; }
              echo "ok torrent-ops runs the pinned plugin on Node 22, exits 127 with no launcher (${wrapper.name} on macos's PATH)" > "$out"
              cat "$out"
            '';

          # ---- torrent-ops-schema-parity: the seeded config.json only holds real schema leaves ----
          #
          # modules/features/torrent/client.nix seeds ~/.config/torrent-ops/config.json with what
          # nix-config knows. Every seeded key must be a leaf of the pinned plugin's
          # config.schema.json (a renamed or removed leaf turns this RED at the pin bump, not in
          # the operator's shell), nothing else may be in the file, the URLs and paths must
          # follow services.torrent.server's options (one source), and output.maxRows stays unseeded.
          torrent-ops-schema-parity =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              ts = hm.services.torrent.server;
              schema = builtins.fromJSON (
                builtins.readFile "${inputs.kattakath-skills}/plugins/torrent-ops/config.schema.json"
              );
              leaves =
                prefix: node:
                lib.concatLists (
                  lib.mapAttrsToList (
                    k: v:
                    if v.type == "object" then
                      leaves (prefix ++ [ k ]) v
                    else
                      [ (lib.concatStringsSep "." (prefix ++ [ k ])) ]
                  ) node.properties
                );
              expected = {
                "qbittorrent.url" = "http://127.0.0.1:${toString ts.webuiPort}";
                "qbittorrent.ini" = "~/.config/qBittorrent/qBittorrent.ini";
                "prowlarr.url" = "http://127.0.0.1:${toString ts.prowlarrPort}";
                "prowlarr.configPath" = "~/${ts.prowlarrDataDir}/config.xml";
                "radarr.url" = "http://127.0.0.1:${toString ts.library.radarrPort}";
                "radarr.configPath" = "~/${ts.library.radarrDataDir}/config.xml";
                "sonarr.url" = "http://127.0.0.1:${toString ts.library.sonarrPort}";
                "sonarr.configPath" = "~/${ts.library.sonarrDataDir}/config.xml";
                "jackett.url" = "http://127.0.0.1:${toString ts.library.jackettPort}";
                "jackett.configPath" = "~/${ts.library.jackettDataDir}/ServerConfig.json";
                "policy.path" = "~/.config/nix-config/torrent-policy.json";
              };
              seeded = hm.xdg.configFile."torrent-ops/config.json".source;
            in
            pkgs.runCommand "torrent-ops-schema-parity" { nativeBuildInputs = [ pkgs.jq ]; } ''
              printf '%s\n' ${lib.escapeShellArgs (leaves [ ] schema)} | sort > schema-leaves
              jq -r '[paths(scalars) | join(".")] | .[]' ${seeded} | sort > seeded-keys
              [ -s seeded-keys ] || { echo "seeded config.json is empty"; exit 1; }
              unknown="$(comm -13 schema-leaves seeded-keys)"
              [ -z "$unknown" ] || { echo "seeded keys that are not schema leaves at the pin:"; echo "$unknown"; exit 1; }
              want="$(printf '%s\n' ${lib.escapeShellArgs (builtins.attrNames expected)} | sort)"
              [ "$want" = "$(cat seeded-keys)" ] || { echo "seeded keys differ from the expected set:"; cat seeded-keys; exit 1; }
              ${lib.concatStringsSep "\n" (
                lib.mapAttrsToList (k: v: ''
                  [ "$(jq -r '.${k}' ${seeded})" = ${lib.escapeShellArg v} ] || { echo "${k}: want ${v}, got $(jq -r '.${k}' ${seeded})"; exit 1; }
                '') expected
              )}
              echo "ok: ${toString (builtins.length (builtins.attrNames expected))} seeded keys, all schema leaves at the pin; output.maxRows unseeded" > "$out"
              cat "$out"
            '';

          # ---- The managed floor is not silently empty -------------------------
          #
          # modules/darwin/claude-managed-settings.nix installs a ROOT-OWNED policy
          # file that outranks user and project scope, and its secret-value denies
          # are a hand-maintained DUPLICATE of the user-scope list in
          # modules/home/claude-guardrails.nix. That duplication is deliberate —
          # deriving one from the other yields [ ] the moment a rule is reworded,
          # and a well-formed EMPTY floor is the failure this repo has recorded
          # twice — but a duplicate with no gate drifts the first time only one
          # side is edited.
          #
          # This reads the BYTES the module installs (system.build.claudeManagedSettings,
          # the very derivation the activation script copies) rather than rebuilding
          # the attrset, because a check that re-derives its subject agrees with
          # itself while the file on disk says something else.
          #
          # THE CLASSIFIER IS ITSELF GATED, and that is the point. `secretRules`
          # below selects the secret-value family out of the user list by pattern.
          # If a future reword made that pattern match NOTHING, the superset test
          # would pass over an empty set — the exact vacuum this check exists to
          # catch, reintroduced inside the check. So the count is asserted first:
          # the classifier must keep finding at least as many rules as it finds
          # today, or this check fails and asks to be re-read.
          #
          # NOT COVERED: that Claude Code ACCEPTS every key. `pkgs.formats.json`
          # guarantees the bytes parse, and a superset test guarantees nothing was
          # dropped — but an unrecognised key is accepted, listed and enforces
          # nothing, which only `/status` on the running Mac can reveal. That step
          # is in docs/new-mac-runbook.md, and it is a runtime fact, not an eval one.
          claude-managed-settings =
            let
              mac = config.flake.darwinConfigurations.macos.config;
              hm = mac.home-manager.users.${loginName};
              userDeny = hm.programs.claude-code.settings.permissions.deny or [ ];
              # The secret-value family: the verbs that PRINT a secret and the paths that HOLD one. The
              # environment dumps are matched as WHOLE rules, anchored at both
              # ends: they are exact-match denies, and a bare `env|set|export`
              # substring would also count unrelated rules and inflate the total.
              secretRules = builtins.filter (
                r:
                builtins.match ".*(secret reveal|find-generic-password|find-internet-password|agenix|\\(age |/run/agenix|/\\.local/state/nix-config-|/\\.aws/sso/cache|/wg-egress/).*" r
                != null
                ||
                  builtins.match "Bash\\((env|printenv|set|export|export -p|declare -[xp]|typeset -[xp])\\)" r != null
              ) userDeny;
              # Today's count, pinned. Raise it deliberately when the family grows;
              # a DROP means either a real retraction or a reworded rule the pattern
              # above no longer sees, and both deserve a human.
              minSecretRules = 37;
              # The SECOND hand-kept duplicate in that file: strictKnownMarketplaces'
              # exact `git` entries restate every non-store marketplace source the
              # home profile declares, and a source missing there is REFUSED at
              # `marketplace add`. Store paths are the home module's own isStorePath
              # split (claude-plugins.nix), covered by the `pathPattern` entry.
              gitMarketplaces = builtins.filter (s: !(lib.hasPrefix "/nix/store/" s)) (
                map (m: m.source) (lib.attrValues hm.local.claudePlugins.marketplaces)
              );
            in
            pkgs.runCommand "claude-managed-settings"
              {
                managed = mac.system.build.claudeManagedSettings;
                nativeBuildInputs = [ pkgs.jq ];
              }
              ''
                if [ "${toString (builtins.length secretRules)}" -lt "${toString minSecretRules}" ]; then
                  echo "claude-managed-settings: the secret-rule CLASSIFIER now matches only ${toString (builtins.length secretRules)} rules (expected >= ${toString minSecretRules})." >&2
                  echo "" >&2
                  echo "This check filters modules/home/claude-guardrails.nix's deny list by pattern to" >&2
                  echo "decide what the managed floor must also carry. A shrinking match means a rule was" >&2
                  echo "reworded out of the pattern, not that policy relaxed — so the superset test below" >&2
                  echo "would have started passing over a smaller set. Re-read both lists, then either fix" >&2
                  echo "the pattern or lower minSecretRules on purpose." >&2
                  exit 1
                fi

                jq -e 'type == "object"' "$managed" > /dev/null

                managedDeny=$(jq -r '.permissions.deny // [] | .[]' "$managed")
                if [ -z "$managedDeny" ]; then
                  echo "claude-managed-settings: the MANAGED permissions.deny list is EMPTY." >&2
                  echo "A well-formed, root-owned, completely empty floor is the silent-vacuum failure" >&2
                  echo "modules/home/claude-guardrails.nix records twice. Restore the rules." >&2
                  exit 1
                fi

                missing=0
                while IFS= read -r rule; do
                  [ -n "$rule" ] || continue
                  if ! printf '%s\n' "$managedDeny" | grep -qxF "$rule"; then
                    echo "  MISSING from the managed floor: $rule" >&2
                    missing=1
                  fi
                done <<< "${lib.concatStringsSep "\n" secretRules}"

                if [ "$missing" -ne 0 ]; then
                  echo "" >&2
                  echo "claude-managed-settings: modules/home/claude-guardrails.nix denies the rules above," >&2
                  echo "but modules/darwin/claude-managed-settings.nix does not. The two lists are a" >&2
                  echo "deliberate duplicate (deriving one yields [ ] on a reword), so an edit to one" >&2
                  echo "must be made in the other. Add them and re-run." >&2
                  exit 1
                fi

                if [ "${toString (builtins.length gitMarketplaces)}" -eq 0 ]; then
                  echo "claude-managed-settings: no git marketplace read from local.claudePlugins.marketplaces —" >&2
                  echo "the allowlist leg below would pass over an empty set. Re-read that option." >&2
                  exit 1
                fi
                allowedGit=$(jq -r '.strictKnownMarketplaces // [] | .[] | select(.source == "git") | .url' "$managed")
                unlisted=0
                while IFS= read -r url; do
                  [ -n "$url" ] || continue
                  if ! printf '%s\n' "$allowedGit" | grep -qxF "$url"; then
                    echo "  NOT in strictKnownMarketplaces: $url" >&2
                    unlisted=1
                  fi
                done <<< "${lib.concatStringsSep "\n" gitMarketplaces}"

                if [ "$unlisted" -ne 0 ]; then
                  echo "" >&2
                  echo "claude-managed-settings: local.claudePlugins.marketplaces declares the sources above," >&2
                  echo "but modules/darwin/claude-managed-settings.nix's strictKnownMarketplaces has no" >&2
                  echo "byte-identical git entry for them, so 'marketplace add' is refused by policy." >&2
                  echo "Add the exact URL there; the list is restated, not derived, on purpose." >&2
                  exit 1
                fi

                # The reverse leg: an exact `git` entry no declared marketplace uses is a
                # stale trust grant — the restated list outlived the source it was for.
                stale=0
                while IFS= read -r url; do
                  [ -n "$url" ] || continue
                  if ! printf '%s\n' "${lib.concatStringsSep "\n" gitMarketplaces}" | grep -qxF "$url"; then
                    echo "  NOT a declared marketplace: $url" >&2
                    stale=1
                  fi
                done <<< "$allowedGit"

                if [ "$stale" -ne 0 ]; then
                  echo "" >&2
                  echo "claude-managed-settings: modules/darwin/claude-managed-settings.nix's" >&2
                  echo "strictKnownMarketplaces allows the git sources above, but" >&2
                  echo "local.claudePlugins.marketplaces declares none of them. Remove the entry," >&2
                  echo "or declare the marketplace it was added for." >&2
                  exit 1
                fi

                echo "managed floor carries all ${toString (builtins.length secretRules)} secret-value rules from the user scope, and allows exactly the ${toString (builtins.length gitMarketplaces)} declared git marketplaces" > "$out"
              '';

          # ---- Grok managed config: the BYTES, not a re-derivation ---------------------
          #
          # modules/darwin/grok-managed-config.nix renders /etc/grok/managed_config.toml from
          # the evaluated Claude lists (ADR-025). This reads system.build.grokManagedConfig, so a
          # drift between the module and what lands on disk is caught, and asserts: it parses;
          # the carried-over keys are intact; each permission list is at or above today's
          # count (a drop means a reworded rule the translator no longer sees, so look
          # before lowering a floor); and every secret-value rule of the Claude MANAGED floor
          # reaches Grok (Bash verbatim, `Read(//p)` as `Read(/p)`).
          grok-managed-config =
            let
              mac = config.flake.darwinConfigurations.macos.config;
              hm = mac.home-manager.users.${mac.system.primaryUser};
              # deny 41 - 2 Skill() + 6 Read(//) that also gain an Edit(); ask 77, none dropped
              # (105 until 2026-12-22, when ffcd5f55 removed 28 reversible connector asks,
              # the list in modules/_lib/connector-ask-relaxed.nix).
              # Hand-kept on purpose. Rejected: deriving both floors from the Claude lists. A
              # derived floor moves with its source, so a rule dropped from the source itself
              # would pass unseen; a hand floor makes every shrink a reviewed edit here.
              minDeny = 45;
              minAsk = 77;
              # The calibration flag FORCED each way, so the check holds whatever the host sets.
              calArm =
                on:
                (config.flake.darwinConfigurations.macos.extendModules {
                  modules = [ { local.grokManagedConfig.calibrationRules = lib.mkForce on; } ];
                }).config.system.build.grokManagedConfig;
            in
            pkgs.runCommand "grok-managed-config"
              {
                grok = mac.system.build.grokManagedConfig;
                managed = mac.system.build.claudeManagedSettings;
                marker = mac.system.build.grokEnforcedMarker;
                guardRun = mac.system.build.grokGuardRun;
                askHook = mac.system.build.grokAskHook;
                askPaths = mac.system.build.grokAskPaths;
                askVerbs = mac.system.build.grokAskVerbs;
                # Phase 2: the sandbox profile Home Manager installs, the data it must carry, and
                # the installer activation runs (its own cases run against the built copy).
                sandbox = hm.local.grokSandbox.file;
                secretPaths = builtins.toJSON (import ../_lib/secret-read-paths.nix);
                sandboxMustRead = builtins.toJSON hm.local.grokSandbox.mustStayReadable;
                sandboxInstall = pkgs.callPackage ../../packages/grok-sandbox-install.nix { };
                # The command activation REALLY runs: the cases above drive `install` directly, so
                # they could not see the module call it without its subcommand (2026-12-11:
                # activation stopped on a usage error).
                sandboxActivation = hm.home.activation.grokSandbox.data;
                # The secrets loader as rendered, so the env policy's sentinel is the loader's own.
                loader = pkgs.writeText "secrets-loader.sh" hm.home.file.${hm.programs.secrets.loaderRelPath}.text;
                # Phase 3: the requirements file AS /etc RECEIVES IT (environment.etc, not only the
                # system.build copy), the version it must pin, and the allowlist's one source.
                requirementsEtc = (mac.environment.etc."grok/requirements.toml" or { }).source or "";
                requirementsBuild = mac.system.build.grokRequirements;
                requirementsEnabled = lib.boolToString mac.local.grokManagedConfig.enable;
                grokVersion = config.flake.darwinConfigurations.macos.pkgs.grok-build.version;
                gitMarketplaces = builtins.toJSON (
                  builtins.filter (s: !(lib.hasPrefix "/nix/store/" s)) (
                    map (m: m.source) (lib.attrValues hm.local.claudePlugins.marketplaces)
                  )
                );
                autoUpdaterEnv = hm.home.sessionVariables.GROK_DISABLE_AUTOUPDATER or "";
                calOn = calArm true;
                calOff = calArm false;
                calSource = ../../claude/grok-rules/clause-check.md;
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.jq
                ];
              }
              ''
                python3 -I ${../../packages/grok-sandbox-install-test.py} "$sandboxInstall/bin/grok-sandbox-install" "$sandbox" >&2
                printf '%s' "$sandboxActivation" | grep -q 'bin/grok-sandbox-install install --grok ' \
                  || { echo "home.activation.grokSandbox does not call 'grok-sandbox-install install'" >&2; exit 1; }
                printf '%s' "$secretPaths" > secret-paths.json
                jq '.permissions.deny // []' "$managed" > managed-deny.json
                python3 -I - "$grok" managed-deny.json ${toString minDeny} ${toString minAsk} "$marker" "$guardRun" ${mac.local.grokManagedConfig.guardMode} \
                  ${mac.local.grokManagedConfig.askMode} "$askHook" "$askPaths" "$askVerbs" "$sandbox" secret-paths.json "$loader" <<'PY' > "$out"
                import fnmatch, json, os, sys, tomllib
                grok, managed, min_deny, min_ask = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
                marker, guard_run, mode = sys.argv[5], sys.argv[6], sys.argv[7]
                cfg = tomllib.load(open(grok, "rb"))
                fail = []
                if cfg.get("marketplace", {}).get("sources", [{}])[0].get("name") != "kattakath":
                    fail.append("[[marketplace.sources]] kattakath lost")
                if not cfg.get("plugins", {}).get("enabled"):
                    fail.append("[plugins].enabled is empty")
                sk = cfg.get("skills", {})
                if not sk.get("ignore") or not sk.get("disabled"):
                    fail.append("[skills] ignore/disabled lost")
                perm = cfg.get("permission", {})
                deny, ask = perm.get("deny", []), perm.get("ask", [])
                if len(deny) < min_deny:
                    fail.append(f"[permission].deny has {len(deny)} rules, floor {min_deny}")
                if len(ask) < min_ask:
                    fail.append(f"[permission].ask has {len(ask)} rules, floor {min_ask}")
                if any(r.startswith("Skill(") or "(//" in r for r in deny + ask):
                    fail.append("an untranslated Skill() or // rule reached Grok")
                # The enforced Bash guard: one hook, Bash matcher, the wrapper that exists in the
                # store, failClosed only in enforce mode, and a marker naming exactly that guard.
                pre = cfg.get("hooks", {}).get("PreToolUse", [])
                if mode == "off":
                    if pre:
                        fail.append("guardMode off but a PreToolUse hook is rendered")
                else:
                    handlers = [h for g in pre if g.get("matcher") == "Bash" for h in g.get("hooks", [])]
                    if len(handlers) != 1:
                        fail.append(f"expected exactly one Bash PreToolUse handler, found {len(handlers)}")
                    else:
                        h = handlers[0]
                        if h.get("command") != guard_run + "/bin/grok-guard-run" or not os.access(h["command"], os.X_OK):
                            fail.append("hook command is not the built grok-guard-run")
                        if h.get("failClosed") is not (mode == "enforce"):
                            fail.append(f"failClosed is {h.get('failClosed')} but guardMode is {mode}")
                    if json.load(open(marker)) != {"pretooluse-bash-guard.js": mode}:
                        fail.append("enforced-hooks.json does not list exactly the Bash guard in the current mode")
                # The ask hooks (C3b/C3c): the connector matcher compiles and selects every parsed
                # verb in both spellings; the path hook reads a non-empty list of the 23 path asks.
                import re
                ask_mode, ask_hook, ask_paths, ask_verbs = sys.argv[8], sys.argv[9], sys.argv[10], sys.argv[11]
                groups = {}
                for g in pre:
                    for h in g.get("hooks", []):
                        if h.get("command") == ask_hook + "/bin/grok-ask-hook":
                            groups[tuple(h.get("args", []))] = (g.get("matcher"), h)
                if ask_mode == "off":
                    if groups:
                        fail.append("askMode off but an ask hook is rendered")
                else:
                    if set(groups) != {("connector",), ("paths",)}:
                        fail.append(f"expected the connector and paths ask hooks, found {sorted(groups)}")
                    for m, h in groups.values():
                        if h.get("failClosed") is not (ask_mode == "enforce"):
                            fail.append(f"ask hook {h.get('args')} failClosed is {h.get('failClosed')} but askMode is {ask_mode}")
                    verbs = json.load(open(ask_verbs))
                    # The floor is what was left after ffcd5f55 (2026-12-22) moved the
                    # reversible connector asks to modules/_lib/connector-ask-relaxed.nix.
                    if len(verbs) < 30:
                        fail.append(f"{len(verbs)} connector verbs parsed, floor 30")
                    if ("connector",) in groups:
                        rx = re.compile(groups[("connector",)][0])
                        for v in verbs:
                            v = v.replace("*", "x")
                            for name in (f"srv__{v}", f"mcp__srv__{v}"):
                                if not rx.search(name):
                                    fail.append(f"connector matcher misses {name}")
                        for name in ("srv__read_note", "read_file", "run_terminal_command"):
                            if rx.search(name):
                                fail.append(f"connector matcher selects {name}")
                    if ("paths",) in groups and groups[("paths",)][0] != "Write|Edit|MultiEdit|Read":
                        fail.append("path ask hook matcher changed")
                    paths = json.load(open(ask_paths))
                    if len(paths) < 23 or {p["tool"] for p in paths} != {"Read", "Edit"}:
                        fail.append(f"path ask list has {len(paths)} rules (floor 23, both Read and Edit)")
                missing = []
                for r in json.load(open(managed)):
                    want = r
                    if r.startswith("Read(//"):
                        want = "Read(/" + r[len("Read(//"):]
                    if want not in deny:
                        missing.append(r)
                if missing:
                    fail.append("managed-floor rules absent from Grok deny: " + "; ".join(missing))
                # Phase 2 (C4): the sandbox profile denies every secret path, read from the same
                # data the Bash guard and Claude's denies render, plus Grok's own profile.
                sandbox_file, sp = sys.argv[12], json.load(open(sys.argv[13]))
                raw = open(sandbox_file).read()
                prof = tomllib.loads(raw).get("profiles", {}).get("fleet-guard", {})
                # A `workspace` base keeps Grok's built-in write-deny of its config, trust and hooks
                # (devbox drops it); `read_write = ["~"]` gives back the $HOME writes fleet scripts
                # need (ADR-025 § Gaps, measured 2026-12-11).
                if prof.get("extends") != "workspace":
                    fail.append(f"sandbox fleet-guard extends {prof.get('extends')!r}, want 'workspace'")
                if "~" not in prof.get("read_write", []):
                    fail.append("sandbox fleet-guard read_write lacks \"~\": fleet scripts could not write under $HOME")
                # requirements.toml is NOT wanted: the base write-denies it, and Grok 1.0.116 refuses
                # every session when it cannot read it (ADR-025); mustStayReadable keeps it out.
                want = sp["absolute"] + ["~/" + p for p in sp["underHome"]] + ["~/.grok/sandbox.toml"]
                if not sp["absolute"] or not sp["underHome"]:
                    fail.append("secret-read-paths.nix lost a class: the sandbox floor would shrink")
                gone = [p for p in want if p not in prof.get("deny", [])]
                if gone:
                    fail.append("sandbox fleet-guard deny misses: " + ", ".join(gone))
                if "//" in raw:
                    fail.append("a // reached sandbox.toml (Grok refuses an empty path segment)")
                # A `deny` covering Grok's own config, trust or hooks also blocks Grok's own reads:
                # `grok inspect` still exits 0, so activation's smoke would pass it (ADR-025 § Gaps).
                must_read = json.loads(os.environ["sandboxMustRead"])
                if not must_read:
                    fail.append("local.grokSandbox.mustStayReadable is empty")
                if "~/.grok/requirements.toml" not in must_read:
                    fail.append("local.grokSandbox.mustStayReadable lacks ~/.grok/requirements.toml: a deny on it refuses every Grok 1.0.116 session")
                for p in must_read:
                    for d in prof.get("deny", []):
                        dn = d.rstrip("/") or "/"
                        if p == dn or p.startswith(dn.rstrip("/") + "/"):
                            fail.append(f"sandbox fleet-guard deny {d!r} covers {p}: Grok could no longer read it")
                # C5: the env policy keeps the environment but drops the loader's hooks and the
                # built-in secret-name patterns. The loader's sentinel must still ARRIVE (as 1), or
                # a child zsh's .zshenv re-loads every Keychain secret into the agent's shell. The
                # sentinel's name is read from the rendered loader, and Grok's documented order is
                # replayed: inherit, built-in patterns, `exclude`, then `set` (18-sandbox.md).
                import re
                ep = cfg.get("shell_environment_policy", {})
                def arrives(name):
                    n = name.upper()
                    gone = (ep.get("ignore_default_excludes") is False and any(fnmatch.fnmatchcase(n, p) for p in ("*KEY*", "*SECRET*", "*TOKEN*"))) \
                        or any(fnmatch.fnmatchcase(n, x.upper()) for x in ep.get("exclude", []))
                    return ep.get("set", {}).get(name, None if gone else "inherited")
                sentinels = re.findall(r"export (__[A-Z_]+_LOADED)=1\b", open(sys.argv[14]).read())
                if not sentinels:
                    fail.append("no `export __…_LOADED=1` sentinel found in the rendered secrets loader")
                for s in sentinels:
                    if arrives(s) not in ("1", "inherited"):
                        fail.append(f"the env policy drops the loader sentinel {s} (got {arrives(s)!r}): a child zsh re-loads every secret")
                if ep.get("inherit") != "all":
                    fail.append(f"shell_environment_policy.inherit is {ep.get('inherit')!r}, want 'all'")
                if not {"BASH_ENV", "ENV"} <= set(ep.get("exclude", [])):
                    fail.append("shell_environment_policy.exclude lacks BASH_ENV or ENV")
                if ep.get("ignore_default_excludes") is not False:
                    fail.append("shell_environment_policy.ignore_default_excludes is not false: *KEY*/*SECRET*/*TOKEN* reach the agent's shell")
                # Phase 3 (C6/C7): /etc/grok/requirements.toml. Read from what environment.etc
                # places, so a wiring slip (a dropped etc entry, a different file) fails here.
                env = os.environ
                if env["requirementsEnabled"] == "true" and env["requirementsEtc"] != env["requirementsBuild"]:
                    fail.append("environment.etc.\"grok/requirements.toml\" is not system.build.grokRequirements (or is missing)")
                req = tomllib.load(open(env["requirementsBuild"], "rb"))
                v = env["grokVersion"]
                c = req.get("cli", {})
                if c.get("auto_update") is not False:
                    fail.append(f"requirements cli.auto_update is {c.get('auto_update')!r}, want false")
                if c.get("required_minimum_version") != v or c.get("required_maximum_version") != v:
                    fail.append(f"requirements pins {c.get('required_minimum_version')!r}..{c.get('required_maximum_version')!r}, want pkgs.grok-build.version {v!r} both ends")
                # The pinned profile must be one the installed sandbox.toml defines: a pin naming a
                # missing profile refuses every grok start, `grok login` included (measured).
                pinned = req.get("sandbox", {}).get("profile")
                if pinned not in tomllib.loads(raw).get("profiles", {}):
                    fail.append(f"requirements pins sandbox profile {pinned!r}, which the rendered sandbox.toml does not define: grok would refuse to start")
                skm = req.get("strict_known_marketplaces")
                want_mp = set(json.loads(env["gitMarketplaces"]))
                if not skm or not want_mp:
                    fail.append("strict_known_marketplaces is empty or absent (empty = every add refused; absent = unrestricted)")
                else:
                    if any(set(e) != {"source", "url"} or e.get("source") != "git" for e in skm):
                        fail.append("a strict_known_marketplaces entry is not exactly {source = \"git\", url}")
                    got_mp = {e.get("url") for e in skm}
                    for u in sorted(want_mp - got_mp):
                        fail.append(f"declared marketplace NOT in Grok's allowlist (adds refused): {u}")
                    for u in sorted(got_mp - want_mp):
                        fail.append(f"Grok allowlist entry no declared marketplace uses (stale grant): {u}")
                # Deliberately NOT set (design D-a; ADR-025 phase 3), in either /etc file.
                for name, doc in (("requirements", req), ("managed config", cfg)):
                    if "allow_managed_hooks_only" in doc or "allowManagedHooksOnly" in doc:
                        fail.append(f"{name} sets allow_managed_hooks_only: plugin hooks would stop loading")
                    if "disable_bypass_permissions_mode" in doc.get("ui", {}):
                        fail.append(f"{name} sets ui.disable_bypass_permissions_mode (decision D-a: not set)")
                    if "require_sha" in doc.get("marketplace", {}):
                        fail.append(f"{name} sets marketplace.require_sha: third-party marketplaces publish no sha")
                if "denied_mcp_servers" in req or "deniedMcpServers" in req:
                    fail.append("requirements sets denied_mcp_servers: a bare-name deny blocks Grok's only route to that server (ADR-025 phase 3); re-read the ADR before adding one")
                if env["autoUpdaterEnv"] != "1":
                    fail.append("home.sessionVariables.GROK_DISABLE_AUTOUPDATER is not \"1\"")
                # Calibration rules (task #32), read from each forced arm's GENERATED file: on lists
                # exactly one absolute dir holding the source's bytes as its only *.md, DIRECTLY
                # (Grok scans no subdirectory); off emits no `paths`; on differs only by `paths`.
                on_cfg = tomllib.load(open(env["calOn"], "rb"))
                off_cfg = tomllib.load(open(env["calOff"], "rb"))
                dirs = on_cfg.get("paths", {}).get("extra_rule_dirs")
                if not isinstance(dirs, list) or len(dirs) != 1:
                    fail.append(f"calibrationRules on: paths.extra_rule_dirs is {dirs!r}, want exactly one dir")
                else:
                    d = dirs[0]
                    mds = sorted(n for n in os.listdir(d) if n.endswith(".md")) if os.path.isabs(d) and os.path.isdir(d) else None
                    rule = os.path.join(d, "clause-check.md")
                    if mds != ["clause-check.md"] or not os.path.isfile(rule):
                        fail.append(f"calibrationRules on: {d} must hold clause-check.md directly as its only *.md, found {mds!r}")
                    elif open(rule, "rb").read() != open(env["calSource"], "rb").read():
                        fail.append("calibrationRules on: the rendered clause-check.md differs from claude/grok-rules/clause-check.md")
                if "paths" in off_cfg:
                    fail.append(f"calibrationRules off: a [paths] table is emitted ({off_cfg['paths']!r})")
                if {k: v for k, v in on_cfg.items() if k != "paths"} != off_cfg:
                    fail.append("calibrationRules changes more of the managed config than [paths]")
                if fail:
                    print("grok-managed-config:\n  " + "\n  ".join(fail), file=sys.stderr)
                    sys.exit(1)
                print(f"grok managed config parses; deny {len(deny)} (floor {min_deny}), ask {len(ask)} (floor {min_ask}); every managed-floor rule reaches Grok; sandbox fleet-guard denies all {len(want)} secret paths; env policy drops BASH_ENV/ENV; requirements pins {v}, profile {pinned}, allowlist = the {len(want_mp)} declared git marketplaces; calibrationRules on lists one rule dir holding clause-check.md, off emits no [paths]")
                PY
              '';

          # ---- The Grok guard wrapper and the guard's own suites, on the STORE copy ------
          #
          # .claude/hooks/tests/grok-guard-run.sh needs the Nix-built wrapper, so the node-only CI
          # lane skips it; this is where it runs for real. The same step re-points every Bash-guard
          # suite at the store tree (GUARD_PATH), so one set of cases covers both routes.
          grok-guard-run =
            let
              mac = config.flake.darwinConfigurations.macos.config;
              src = lib.fileset.toSource {
                root = ../..;
                fileset = lib.fileset.unions [
                  ../../.claude/hooks/tests
                  ../../modules/_lib/secret-read-paths.nix
                ];
              };
            in
            pkgs.runCommand "grok-guard-run"
              {
                # The suites drive modes through env seams, so they run against a seamed build;
                # the deployed (sealed) builds are asserted to ignore those seams.
                run = mac.system.build.grokGuardRun.override { allowSeams = true; };
                sealed = mac.system.build.grokGuardRun;
                ask = mac.system.build.grokAskHook.override { allowSeams = true; };
                askSealed = mac.system.build.grokAskHook;
                tree = mac.system.build.grokGuardTree;
                nativeBuildInputs = [
                  pkgs.nodejs_22
                  pkgs.python3
                  pkgs.jq
                  pkgs.gawk
                ];
              }
              ''
                cp -r ${src} work && chmod -R u+w work && cd work
                export GUARD_PATH="$tree/.claude/hooks/pretooluse-bash-guard.js"
                export GROK_GUARD_RUN="$run/bin/grok-guard-run" GROK_GUARD_TREE="$tree" HOME="$TMPDIR"
                export GROK_ASK_HOOK="$ask/bin/grok-ask-hook"
                ${lib.optionalString (
                  mac.local.grokManagedConfig.guardMode == "enforce"
                ) ''export GROK_GUARD_RUN_SEALED="$sealed/bin/grok-guard-run"''}
                export GROK_ASK_HOOK_SEALED="$askSealed/bin/grok-ask-hook"
                for t in grok-guard-run grok-ask-hook guard-no-blanket-approve rule1-wrangler rule1-terranix-apply-vs-destroy \
                  rule1c-secret-egress rule1d-no-build-on-raspberry rule1e-env-dump rule1f-secret-path-argv \
                  rule1g-deploy-over-tunnel rule2-cloudflare-docs; do
                  echo "── $t"
                  bash ".claude/hooks/tests/$t.sh"
                done
                echo "grok-guard-run and the Bash-guard suites pass against the store tree" > "$out"
              '';

          # ---- The raspberry Wi-Fi roster is DATA, read at provision time --------------
          #
          # The SSIDs `raspberry-wifi-creds` ranks into `priority=` blocks are operator
          # data in a hand-placed file (packages/raspberry-provision.nix § THE ROSTER).
          # A check cannot grep for values it must not contain, so this pins the
          # MECHANISM, both halves:
          #   * STRUCTURE — no `config.fleet` binding and no argument of the provisioning
          #     package is named for Wi-Fi/SSIDs, so the slot that held them is gone.
          #   * BEHAVIOUR — the BUILT tool reads the roster from its env/XDG path, in
          #     array order, lets --ssid replace it, and FAILS CLOSED (absent, unparsable,
          #     empty, blank SSID) without printing a conf. Every case stops before the
          #     Keychain lookup succeeds (a fixture SSID has no item), so the sandbox
          #     needs no Keychain and no networksetup.
          raspberry-wifi-roster =
            let
              wifiNamed = names: lib.filter (n: builtins.match ".*(wifi|ssid).*" (lib.toLower n) != null) names;
              slots =
                wifiNamed (lib.attrNames config.fleet)
                ++ wifiNamed (
                  lib.attrNames (builtins.functionArgs (import ../../packages/raspberry-provision.nix))
                );
              bin = "${self'.packages.raspberry-wifi-creds}/bin/raspberry-wifi-creds";
            in
            pkgs.runCommand "raspberry-wifi-roster" { } (
              if slots != [ ] then
                ''
                  echo "raspberry-wifi-roster: a Wi-Fi roster slot is back in the repo: ${toString slots}" >&2
                  echo "  The SSIDs are the operator's data — packages/raspberry-provision.nix § THE ROSTER." >&2
                  exit 1
                ''
              else
                ''
                  fail() { echo "raspberry-wifi-roster: $*" >&2; exit 1; }
                  # case NAME RC EXPECTED-STDERR CMD... — must exit with RC (the tool's
                  # documented code: 2 roster, 4 Keychain), print NOTHING on stdout (no half
                  # conf), and say EXPECTED on stderr.
                  case_() {
                    name=$1 rc_want=$2 want=$3; shift 3
                    rc=0; "$@" > out.txt 2> err.txt || rc=$?
                    [ "$rc" = "$rc_want" ] || { cat err.txt >&2; fail "$name: exit $rc, want $rc_want"; }
                    [ ! -s out.txt ] || fail "$name: printed a conf on stdout"
                    grep -qF -- "$want" err.txt || { cat err.txt >&2; fail "$name: stderr lacks: $want"; }
                    echo "ok  $name" >> "$out"
                  }
                  export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/xdg"
                  mkdir -p "$HOME" xdg/nix-config
                  dflt="$PWD/xdg/nix-config/raspberry-wifi-roster.json"

                  case_ "absent, default XDG path" 2 "no Wi-Fi roster at $dflt" env -u RASPBERRY_WIFI_ROSTER ${bin}
                  case_ "absent, RASPBERRY_WIFI_ROSTER" 2 "no Wi-Fi roster at $PWD/nope.json" env RASPBERRY_WIFI_ROSTER="$PWD/nope.json" ${bin}
                  printf '{' > bad.json
                  case_ "unparsable" 2 "is not a valid roster" env RASPBERRY_WIFI_ROSTER="$PWD/bad.json" ${bin}
                  printf '{"networks":[]}' > empty.json
                  case_ "empty networks" 2 "is not a valid roster" env RASPBERRY_WIFI_ROSTER="$PWD/empty.json" ${bin}
                  printf '{"networks":[{"ssid":"fixture-primary"},{"ssid":""}]}' > blank.json
                  case_ "blank ssid" 2 "is not a valid roster" env RASPBERRY_WIFI_ROSTER="$PWD/blank.json" ${bin}

                  printf '%s' '{"networks":[{"ssid":"fixture-primary","role":"primary"},{"ssid":"fixture-failover","role":"failover"}]}' > "$dflt"
                  # RASPBERRY_WIFI_KEYCHAINS points at nothing, so no real keychain is read.
                  case_ "valid roster read in order" 4 "no saved password for 'fixture-primary'" env -u RASPBERRY_WIFI_ROSTER RASPBERRY_WIFI_KEYCHAINS="$PWD/none.keychain" ${bin}
                  case_ "--ssid replaces the roster" 4 "no saved password for 'fixture-oneoff'" env -u RASPBERRY_WIFI_ROSTER RASPBERRY_WIFI_KEYCHAINS="$PWD/none.keychain" ${bin} --ssid fixture-oneoff
                ''
            );

          # ---- raspberry-wifi-push's in-process generation path (no --conf) ----------
          #
          # The darwin package runs raspberry-wifi-creds itself and sends what it wrote.
          # Against the same fake Pi as checks.<system>.raspberry-wifi-push, fed by a
          # throwaway keychain the build creates: the card must hold the renderer's exact
          # bytes, no secret may reach argv/stdout/stderr, the staged conf is 0600 and gone
          # afterwards, and a network missing from the keychain is exit 2 with nothing sent.
          # Cases: packages/raspberry-wifi-push-test.bash § generation path.
          # Weakest assumption: /usr/bin/security (and --pick's networksetup probe) are
          # reachable because darwin builds run UNSANDBOXED here (`sandbox = false`).
          raspberry-wifi-push-generate =
            pkgs.runCommand "raspberry-wifi-push-generate"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.coreutils
                  pkgs.findutils
                  pkgs.gnugrep
                  pkgs.gnused
                  pkgs.gawk
                  pkgs.python3
                ];
              }
              ''
                bash ${../../packages/raspberry-wifi-push-test.bash} \
                  ${lib.getExe self'.packages.raspberry-wifi-push} "$out" \
                  ${pkgs.callPackage ../../packages/raspberry-wifi-conf.nix { }}/bin/raspberry-wifi-conf
              '';

          # ---- opera-prefs-drift-user-styles: every declared User CSS, rendered and watched --
          #
          # programs.browser.opera.userStyles renders each entry into Opera's user_styles (array, owned
          # whole by the merge). For EVERY entry this re-derives the marker from the file's
          # own sha256 (outside Nix's hashFile) and pins the body after it to the file byte
          # for byte, then runs the macos drift tool on PATH: the declared prefs read in
          # sync, and a style missing its last byte exits 2 naming that entry's path.
          opera-prefs-drift-user-styles =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              drifts = builtins.filter (p: (p.name or "") == "opera-prefs-drift") hm.home.packages;
              declared =
                (pkgs.formats.json { }).generate "opera-preferences.json"
                  hm.programs.browser.opera.preferences;
              entries = lib.imap0 (i: s: {
                inherit i;
                inherit (s) id;
                inherit (s) file marker;
              }) hm.programs.browser.opera.userStyles;
            in
            assert lib.assertMsg (
              drifts != [ ]
            ) "opera-prefs-drift is not in macos's home.packages (modules/features/browser/opera.nix).";
            assert lib.assertMsg (
              entries != [ ]
            ) "macos declares no programs.browser.opera.userStyles; this check has nothing to watch.";
            pkgs.runCommand "opera-prefs-drift-user-styles" { nativeBuildInputs = [ pkgs.jq ]; } ''
              drift=${lib.getExe (builtins.head drifts)}
              "$drift" ${declared}
              ${lib.concatMapStrings (e: ''
                style=$(jq -j '.user_styles.styles[${toString e.i}].style' ${declared}; printf x); style=''${style%x}
                want="html { ${e.marker}: \"$(sha256sum ${e.file} | cut -c1-12)\"; }"
                [ "$(printf %s "$style" | head -n1)" = "$want" ] || { echo "${e.id}: marker is not the file's hash"; exit 1; }
                printf %s "$style" | tail -n +2 | cmp - ${e.file}
                jq '.user_styles.styles[${toString e.i}].style |= .[:-1]' ${declared} > changed.json
                rc=0; "$drift" changed.json > report.txt || rc=$?
                [ "$rc" = 2 ] || { cat report.txt; echo "${e.id}: expected exit 2, got $rc"; exit 1; }
                grep -qx '  user_styles.styles.${toString e.i}.style' report.txt
                echo "ok ${e.id}: marker = file hash, body = file, drift sees a change" >> "$out"
              '') entries}
              cat "$out"
            '';
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          # ---- raspberry's wpa_supplicant.conf, judged by wpa_supplicant itself -------
          #
          # The renderer behind raspberry-wifi-creds (packages/raspberry-wifi-conf.nix, the
          # SAME derivation the Mac tool runs) is fed synthetic networks covering every
          # encoding rule, and each conf is parsed by the pinned wpa_supplicant's own
          # validate-only mode (`-c FILE`, no `-i`: wpa_supplicant_parse_config). The test
          # compares the parser's dumped SSID/PSK/sae_password BYTES to the intended ones,
          # with wpa_passphrase as a second PBKDF2 witness. Linux-only because
          # wpa_supplicant is (meta.platforms); the renderer itself is platform-neutral.
          # Cases, and the two negative controls: packages/raspberry-wifi-conf-test.py.
          raspberry-wifi-conf =
            let
              renderer = pkgs.callPackage ../../packages/raspberry-wifi-conf.nix { };
            in
            pkgs.runCommand "raspberry-wifi-conf"
              {
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.coreutils
                ];
              }
              ''
                python3 -I ${../../packages/raspberry-wifi-conf-test.py} \
                  ${renderer}/bin/raspberry-wifi-conf \
                  ${pkgs.wpa_supplicant}/bin/wpa_supplicant \
                  ${pkgs.wpa_supplicant}/bin/wpa_passphrase > "$out"
                cat "$out"
              '';

          # ---- raspberry's wifi-reject-bounce, run for real ----------------------------
          #
          # The DEPLOYED script (local.uplinkWatchdog.wifiRejectBounce.package) is driven
          # twice: with a fake clock and a stub wpa_cli through the rate limit (first
          # reject bounces, +30 s suppressed, +61 s bounces and doubles, the cap, a held
          # CONNECTED resets), then with the pinned wpa_cli in interactive mode against a
          # fake control socket, proving a pushed ASSOC-REJECT event reaches the handler
          # and DISCONNECT + RECONNECT reach the socket. Linux-only: wpa_supplicant is.
          wifi-reject-bounce =
            let
              pi = config.flake.nixosConfigurations.raspberry;
            in
            pkgs.runCommand "wifi-reject-bounce"
              {
                nativeBuildInputs = [ pkgs.python3 ];
              }
              ''
                python3 -I ${../nixos/wifi-reject-bounce-test.py} \
                  ${pi.config.local.uplinkWatchdog.wifiRejectBounce.package}/bin/wifi-reject-bounce \
                  ${pi.pkgs.wpa_supplicant}/bin/wpa_cli > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- raspberry's uplink state-change lines, run for real ---------------------
          #
          # The DEPLOYED announcer (local.uplinkWatchdog.announcePackage) with a temp state
          # dir: one WARNING line per primary<->fallback change and none per tick, the daily
          # `restate` re-log (once per boot, then only on fallback), the exact
          # shape the Loki rule matches, and every line (plus the heal and bounce action
          # lines) unchanged by the shipper's own redaction list. Linux-only: it is the
          # raspberry derivation, and it sits beside wifi-reject-bounce.
          uplink-watchdog-announce =
            let
              pi = config.flake.nixosConfigurations.raspberry;
              redactions = pkgs.writeText "log-redactions.json" (
                builtins.toJSON (import ../_lib/log-redactions.nix)
              );
            in
            pkgs.runCommand "uplink-watchdog-announce" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              python3 -I ${../nixos/uplink-watchdog-announce-test.py} \
                ${pi.config.local.uplinkWatchdog.announcePackage}/bin/uplink-watchdog-announce \
                ${redactions} > "$out" || { cat "$out"; exit 1; }
              cat "$out"
            '';

          # ---- raspberry's Nix must SUBSTITUTE, never build ------------------------
          #
          # raspberry runs nixpkgs' Nix (ADR-018). The expensive failure guarded here
          # is ONE substituter: nixpkgs' Nix comes from cache.nixos.org, and losing that default
          # substituter means raspberry's next generation compiles Nix from C++ source
          # on an SD card that CLAUDE.md says must never build.
          #
          # Every lookup goes through `or`, so a missing attribute reads as a
          # failed expectation with the explanation below, not a stack trace.
          nix-daemon-raspberry =
            let
              pi = config.flake.nixosConfigurations.raspberry.config;
              execStart = toString (pi.systemd.services.nix-daemon.serviceConfig.ExecStart or "");
            in
            mkHostContract {
              inherit pkgs;
              name = "nix-daemon-raspberry";
              subject = "raspberry: upstream Nix runs the daemon, its Nix substitutes from cache.nixos.org";
              expect = [
                {
                  name = "nix.package is nixpkgs' Nix";
                  ok = (pi.nix.package.pname or "") == "nix";
                }
                {
                  name = "nix-daemon.service does not exec determinate-nixd";
                  ok = !(lib.hasInfix "determinate-nixd" execStart);
                }
                {
                  name = "nix.enable is true — NixOS owns the daemon";
                  ok = pi.nix.enable or false;
                }
                {
                  name = "flakes + nix-command are on";
                  ok = lib.all (f: lib.elem f (pi.nix.settings.experimental-features or [ ])) [
                    "nix-command"
                    "flakes"
                  ];
                }
                {
                  name = "cache.nixos.org is a substituter, or this Pi BUILDS Nix from source";
                  ok = lib.elem "https://cache.nixos.org/" (pi.nix.settings.substituters or [ ]);
                }
              ];
              advice = [
                "raspberry must never build (CLAUDE.md). Its Nix substitutes from"
                "cache.nixos.org; fix the wiring, never answer this by building on the Pi."
              ];
            };
        }
        // {
          # totp-guard-pinned: the totp plugin's guard and the contract it reads both ship from
          # the nix-secrets lego, whose own totp-guard-contract check proves the guard builds on
          # lib.cliContract and copies none of its values. Glue, not the lego: it pins what THIS
          # repo relies on. Building it builds the LOCKED lego's check, and the contract's hash
          # is committed here, so a pin bump that changes the contract goes RED until a human
          # reads the change and updates `contractSha256`.
          totp-guard-pinned =
            let
              system = pkgs.stdenv.hostPlatform.system;
              fixture = "${inputs.nix-secrets}/plugins/totp/tests/fixtures/contract.json";
              contractSha256 = "3a3daacbd78a1890b8f52956856ce8a28575ab13f44a08e0592405bbc8efb6a8";
              got = if builtins.pathExists fixture then builtins.hashFile "sha256" fixture else "absent";
              lego = inputs.nix-secrets.checks.${system}.totp-guard-contract;
            in
            pkgs.runCommand "totp-guard-pinned" { } ''
              echo "ok   the locked lego's totp-guard-contract builds: ${lego}"
              ${
                if got == contractSha256 then
                  ''
                    echo "ok   the locked contract.json hashes to the committed sha256"
                    echo ok > "$out"
                  ''
                else
                  ''
                    echo "FAIL the locked contract.json hashes to ${got}, not the committed ${contractSha256}." >&2
                    echo "totp-guard-pinned: the nix-secrets pin changed the totp contract. Read the change, then set contractSha256 in modules/parts/checks.nix." >&2
                    exit 1
                  ''
              }
            '';

          # mail-cloak's gate, re-checked on every nix-egress pin bump. Glue, not the lego: it
          # pins what THIS repo relies on, the id mail-cloak@nix-egress (home/claude-plugins.nix)
          # and the PreToolUse guard behind it. Building it builds the LOCKED lego's own guard
          # and egress case suites; the legs read the locked source tree at eval time (no IFD).
          mail-cloak-gate-contract =
            let
              src = inputs.nix-egress;
              lego = inputs.nix-egress.checks.${pkgs.stdenv.hostPlatform.system};
              readJSON = f: if builtins.pathExists f then builtins.fromJSON (builtins.readFile f) else { };
              market = readJSON "${src}/.claude-plugin/marketplace.json";
              plugin = readJSON "${src}/plugins/mail-cloak/.claude-plugin/plugin.json";
              hooks = readJSON "${src}/plugins/mail-cloak/hooks/hooks.json";
              preToolUse = lib.concatMap (m: m.hooks or [ ]) (hooks.hooks.PreToolUse or [ ]);
              legs = [
                {
                  name = "the locked marketplace is named nix-egress (the @nix-egress in the plugin id)";
                  ok = (market.name or "") == "nix-egress";
                }
                {
                  name = "it lists mail-cloak at ./plugins/mail-cloak";
                  ok = lib.any (p: p.name == "mail-cloak" && p.source == "./plugins/mail-cloak") (
                    market.plugins or [ ]
                  );
                }
                {
                  name = "plugins/mail-cloak/.claude-plugin/plugin.json names mail-cloak";
                  ok = (plugin.name or "") == "mail-cloak";
                }
                {
                  name = "a PreToolUse hook runs scripts/mail-cloak-guard.js";
                  ok = lib.any (h: lib.hasInfix "mail-cloak-guard.js" (h.command or "")) preToolUse;
                }
              ];
              bad = builtins.filter (l: !l.ok) legs;
            in
            pkgs.runCommand "mail-cloak-gate-contract"
              {
                guardCases = lego.mail-cloak-guard-cases;
                egressCases = lego.mail-cloak-egress-cases;
              }
              ''
                ${lib.concatMapStrings (
                  l: "echo ${lib.escapeShellArg "${if l.ok then "ok  " else "FAIL"} ${l.name}"}\n"
                ) legs}
                ${
                  if bad == [ ] then
                    ''echo ok > "$out"''
                  else
                    ''
                      echo "mail-cloak-gate-contract: ${toString (builtins.length bad)} leg(s) failed. The locked nix-egress moved the marketplace, the plugin or its guard hook; fix home/claude-plugins.nix's id or the lego, then bump the pin." >&2
                      exit 1
                    ''
                }
              '';

          # ---- launchd-doctor, run against a fixture tree --------------------------------
          #
          # The doctor reads launchd through absolute system paths, so it is driven through
          # its test seam (LAUNCHD_DOCTOR_ROOT/_LAUNCHCTL/_PMSET): synthetic plists, a stub
          # launchctl, and two builds — one with heartbeat labels baked in, one without as
          # the negative control. Proves a heartbeat-covered unit's non-zero exit is ceded
          # to its healthchecks.io /fail while its other findings stay. All systems: the
          # script is plain bash + jq, and the push lane runs only aarch64-linux.
          launchd-doctor =
            let
              doctor =
                heartbeatLabels: pkgs.callPackage ../../packages/launchd-doctor.nix { inherit heartbeatLabels; };
              covered = doctor {
                "com.kattakath.covered" = "covered-slug";
                "com.kattakath.covered-gone" = "gone-slug";
              };
            in
            pkgs.runCommand "launchd-doctor" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              python3 -I ${../../packages/launchd-doctor-test.py} \
                ${covered}/bin/launchd-doctor ${doctor { }}/bin/launchd-doctor > "$out" || { cat "$out"; exit 1; }
              cat "$out"
            '';

          # ---- macos-drift, run against synthetic fixtures --------------------------------
          #
          # Every command goes through the script's `run` seam, stubbed by the test; the HM
          # check runs on a temp tree. Each section has a negative control. All systems: it is
          # stdlib Python.
          macos-drift = pkgs.runCommand "macos-drift" { nativeBuildInputs = [ pkgs.python3 ]; } ''
            python3 -I ${../../packages/macos-drift-test.py} ${../../packages/macos-drift.py} > "$out" || { cat "$out"; exit 1; }
            cat "$out"
          '';

          # ---- torrent-stack-check (fleet-doctor E15), run against a fixture ini ----------
          #
          # A stub Prowlarr HTTP server on loopback stands in for the real one; the test also
          # pins its class set to the table in fleet-doctor's SKILL.md. All systems: it is
          # stdlib Python.
          torrent-stack-check =
            pkgs.runCommand "torrent-stack-check" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../features/torrent/packages/torrent-stack-check-test.py} ${../features/torrent/packages/torrent-stack-check.py} ${../../.claude/skills/fleet-doctor/SKILL.md} > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- torrent-library-setup: idempotence, dry run, lists, client, no key in output ----
          #
          # Stateful stub qBittorrent, Radarr, Sonarr, Prowlarr and Jackett on loopback; the end
          # state is then fed to torrent-stack-check's own library classes. All systems: stdlib Python.
          torrent-library-setup =
            pkgs.runCommand "torrent-library-setup" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../features/torrent/packages/torrent-library-setup-test.py} ${../features/torrent/packages/torrent-library-setup.py} ${../features/torrent/packages/torrent-stack-check.py} > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- torrent-library-recyclarr-offline: Recyclarr never clones, no key in the store ----
          #
          # Reads the REAL rendered files of macos's home profile: settings.yml's trash-guides
          # provider points at a store path and replaces the default (so a sync never fetches),
          # and the config carries the API keys only as `!env_var` tags, with the
          # `Language: Not Original` format scored negative in both apps and the profile cutoff
          # at 1080p. settings.yml is JSON (YAML's subset), so jq reads it.
          torrent-library-recyclarr-offline =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              files = hm.xdg.configFile;
            in
            pkgs.runCommand "torrent-library-recyclarr-offline" { nativeBuildInputs = [ pkgs.jq ]; } ''
              fail() { echo "$1"; exit 1; }
              # `.text`, rewritten with this system's pkgs: `.source` is a darwin derivation, and
              # push CI builds checks on aarch64-linux only (a platform mismatch, 2026-12-31).
              s=${pkgs.writeText "recyclarr-settings.yml" files."recyclarr/settings.yml".text}
              c=${pkgs.writeText "recyclarr-library.yml" files."recyclarr/configs/library.yml".text}
              # Both provider types are local and replacing: the built-in config-templates one
              # git-fetches at every sync (measured), so it must not survive either.
              jq -e '.resource_providers | length == 2 and all(.[]; .replace_default == true and (.path | startswith("/nix/store/")) and (has("clone_url") | not)) and ([.[].type] | sort == ["config-templates", "trash-guides"])' "$s" > /dev/null \
                || fail "settings.yml: a provider is not a replacing /nix/store path, or a type is missing"
              grep -q '"api_key":!env_var RADARR_API_KEY' "$c" || fail "radarr api_key is not an !env_var tag"
              grep -q '"api_key":!env_var SONARR_API_KEY' "$c" || fail "sonarr api_key is not an !env_var tag"
              [ "$(grep -o 'api_key' "$c" | wc -l)" = 2 ] || fail "api_key appears other than twice"
              # One trash_id per app: Recyclarr refuses Radarr's id for Sonarr (measured 2026-12-31).
              [ "$(grep -o 'd6e9318c875905d6cfb5bee961afcea9' "$c" | wc -l)" = 1 ] || fail "radarr's Language: Not Original id is not there once"
              [ "$(grep -o 'ae575f95ab639ba5d15f663bf019e3e8' "$c" | wc -l)" = 1 ] || fail "sonarr's Language: Not Original id is not there once"
              [ "$(grep -o '"score":-10000' "$c" | wc -l)" = 2 ] || fail "Language: Not Original is not scored to block in both apps"
              [ "$(grep -o '"until_quality":"1080p"' "$c" | wc -l)" = 2 ] || fail "the cutoff is not 1080p in both apps"
              ! grep -Eq '[0-9a-f]{32}' <(sed -e 's/d6e9318c875905d6cfb5bee961afcea9//g' -e 's/ae575f95ab639ba5d15f663bf019e3e8//g' "$c") || fail "a 32-hex string (an API key?) is in the config"
              echo "ok: recyclarr reads a replacing /nix/store trash-guides provider; keys are !env_var tags; Language: Not Original blocks in radarr and sonarr; cutoff 1080p" > "$out"
              cat "$out"
            '';

          # ---- torrent-policy-render: schema, fail-closed exits, the run entry ------------
          #
          # The renderer is the policy's validator; `run` is driven with a fake qbit_manage on
          # PATH and a stub qBittorrent API on loopback. All systems: it is stdlib Python.
          torrent-policy-render =
            pkgs.runCommand "torrent-policy-render" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../features/torrent/packages/torrent-policy-render-test.py} ${../features/torrent/packages/torrent-policy-render.py} > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- disk-report stays READ-ONLY -------------------------------------------------
          #
          # The tool's promise is that it measures and never frees. This scans every file it
          # ships for a delete, a GC or a cleanup call and fails on any. The patterns live
          # HERE, outside the scanned set, so the list cannot trip on itself. Case-sensitive
          # whole words: `~/.Trash` (a rule) and `PermissionError` do not match. `--gc` is
          # allowed only as `--gc --print-dead`, the dry run. All systems: it is a text scan.
          #
          # The per-item `cleaner` strings (the commands an operator may approve) are DATA in
          # packages/disk-report-rules.toml, deliberately NOT scanned: they must say `trash`
          # and `prune`. What keeps that honest: (1) this scan still covers all CODE, plus the
          # ways code could run a string (os.system, Popen, shell=True, exec*/spawn*) and any
          # line that hands a `cleaner` to run()/subprocess; (2) disk-report-cleaners below
          # runs build() with `run` stubbed and fails on any argv off a read-only allowlist.
          disk-report-read-only =
            let
              scan = pkgs.writeText "disk-report-read-only.py" ''
                import re, sys
                FORBIDDEN = [
                    r"\brm\b", r"\brmdir\b", r"\bunlink\b", r"rmtree", r"\bos\.remove\b",
                    r"\bremove\(", r"\btrash\b", r"--delete\b", r"\bdelete\b", r"\bprune\b",
                    r"\bclean\b", r"nix-collect-garbage", r"nix\s+store\s+(gc|delete)",
                    r"""--gc(?!["',\s]*--print-dead)""", r"send2trash", r"shutil\.move",
                    r"\bos\.rename\b", r"\btruncate\b",
                    r"os\.system", r"\bPopen\b", r"shell\s*=\s*True", r"os\.exec", r"os\.spawn",
                    r"\b(run|subprocess\.\w+)\(.*\bcleaner\b",
                ]
                bad = 0
                for path in sys.argv[1:]:
                    for n, line in enumerate(open(path, encoding="utf-8"), 1):
                        for rx in FORBIDDEN:
                            if re.search(rx, line):
                                print(f"{path.split('-', 1)[-1]}:{n}: forbidden /{rx}/: {line.strip()}")
                                bad += 1
                print(f"disk-report-read-only: {bad} forbidden call(s)")
                sys.exit(1 if bad else 0)
              '';
            in
            pkgs.runCommand "disk-report-read-only" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              python3 -I ${scan} ${../../packages/disk-report.py} ${../../packages/disk-report.nix} > "$out" || { cat "$out"; exit 1; }
              cat "$out"
            '';

          # ---- disk-report's cleaners: complete, and never run ----------------------------
          #
          # Every non-keep rule names a cleaner or the reason there is none, keep rules never
          # carry one, and a build() with `run` stubbed hands only read-only probes to a
          # subprocess (packages/disk-report-test.py lists the assertions). Imports the BUILT
          # script, so the rules file and retention values are the shipped ones.
          disk-report-cleaners =
            pkgs.runCommand "disk-report-cleaners" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../packages/disk-report-test.py} \
                  ${
                    pkgs.callPackage ../../packages/disk-report.nix { }
                  }/bin/disk-report > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- residue-gate: the fleet residue gate's self-test ---------------------------
          #
          # Seven cases on fixture git repos cloned over file:// (packages/residue-gate-test.py):
          # a living-doc hit, a comment and an assertion string, the allowlist, the default
          # allow, an unreachable repo (exit 2), origin-not-worktree, and a clean run. No network.
          residue-gate =
            pkgs.runCommand "residue-gate"
              {
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.git
                ];
              }
              ''
                python3 -I ${../../packages/residue-gate-test.py} \
                  ${pkgs.callPackage ../../packages/residue-gate.nix { }}/bin/residue-gate > "$out" \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- host-census-test: the host census reports retired items on a host ----------
          #
          # Fixture homes in a temp dir (packages/host-census-test.py): plugin installed, plugin
          # data dir, enabledPlugins true-only, a launchd plist, a clean home, an unreadable
          # JSON (exit 2), and launchctl absent (SKIP). Nothing reads the real home.
          host-census-test =
            pkgs.runCommand "host-census-test"
              {
                nativeBuildInputs = [ pkgs.python3 ];
              }
              ''
                python3 -I ${../../packages/host-census-test.py} \
                  ${pkgs.callPackage ../../packages/host-census.nix { }}/bin/host-census > "$out" \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- lego-bump-scope-test: a lego-bump PR moves one kattakath stable node ------
          #
          # Fixture lock pairs in temp git repos (packages/lego-bump-scope-test.py): one node
          # ok; a second node, an added or removed node, a non-kattakath owner, a non-stable
          # ref, a swapped locked owner or repo, a non-lock file, no change and an unknown
          # input all exit 1.
          lego-bump-scope-test =
            pkgs.runCommand "lego-bump-scope-test"
              {
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.git
                ];
              }
              ''
                export HOME=$TMPDIR
                python3 -I ${../../packages/lego-bump-scope-test.py} ${../../packages/lego-bump-scope.py} > "$out" \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- lego-inputs-declared: every name lego-bump.yml accepts is a flake input ----
          #
          # .github/lego-inputs.txt is the receiver's allow list (validate's grep -Fxq). A
          # line that names no input would let a dispatch reach update-flake-lock for nothing;
          # an empty file would accept nothing. Eval-only.
          lego-inputs-declared =
            let
              lines = lib.filter (l: l != "") (
                lib.splitString "\n" (builtins.readFile ../../.github/lego-inputs.txt)
              );
              missing = lib.filter (l: !(inputs ? ${l})) lines;
              ok = lines != [ ] && missing == [ ];
            in
            pkgs.runCommandLocal "lego-inputs-declared" { } ''
              if [ ${lib.boolToString ok} != true ]; then
                echo "FAIL: .github/lego-inputs.txt must be non-empty and name flake inputs only; not inputs: ${lib.concatStringsSep " " missing}"
                exit 1
              fi
              echo "${toString (builtins.length lines)} lego input(s) declared" > "$out"
            '';

          # ---- skills-cli-contracts: disk-report still offers what disk-cleanup uses ------
          #
          # The pinned kattakath/skills disk-cleanup plugin requires disk-report's flags and
          # its per-item `cleaner` field; the contract is READ from the pinned plugin
          # (packages/skills-cli-contracts.py). gif-meme's contract with media-gif lives in
          # the media-cli capsule (media-cli-gif-meme-contract), whose script is also the one
          # skill-flag extractor this check loads.
          # ---- opera-bookmarks-on-path: the CLI is on the USER PATH, not only in sessions ----
          #
          # c7dde179 left it only on the plugin's bin/ (PATH inside Claude sessions), which
          # broke a LaunchAgent service that calls `opera-bookmarks` (2026-12-09). This
          # asserts macos's home.packages carries the wrapper (eval), and that the wrapper
          # actually runs the pinned plugin (`version` prints a semver).
          opera-bookmarks-on-path =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              wrappers = builtins.filter (p: (p.name or "") == "opera-bookmarks") hm.home.packages;
              wrapper = builtins.head wrappers;
            in
            assert lib.assertMsg (wrappers != [ ])
              "opera-bookmarks is not in macos's home.packages: LaunchAgents and shells lose the CLI (see modules/features/browser/packages/opera-bookmarks.nix).";
            pkgs.runCommand "opera-bookmarks-on-path" { } ''
              export HOME="$TMPDIR"
              v="$(${
                pkgs.callPackage ../features/browser/packages/opera-bookmarks.nix {
                  src = "${inputs.kattakath-skills}/plugins/opera-bookmarks";
                }
              }/bin/opera-bookmarks version)"
              echo "$v" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+' || { echo "opera-bookmarks version printed: $v"; exit 1; }
              echo "ok opera-bookmarks $v on macos's PATH (${wrapper.name})" > "$out"
              cat "$out"
            '';

          # ---- opera-pinboards-on-path: the sibling CLI is on the USER PATH too -------------
          #
          # Same contract as opera-bookmarks-on-path, for modules/features/browser/packages/opera-pinboards.nix: in
          # macos's home.packages (eval), and the wrapper runs the pinned plugin (`version`).
          opera-pinboards-on-path =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              wrappers = builtins.filter (p: (p.name or "") == "opera-pinboards") hm.home.packages;
              wrapper = builtins.head wrappers;
              plugins = "${inputs.kattakath-skills}/plugins";
            in
            assert lib.assertMsg (wrappers != [ ])
              "opera-pinboards is not in macos's home.packages (see modules/features/browser/packages/opera-pinboards.nix).";
            pkgs.runCommand "opera-pinboards-on-path" { } ''
              export HOME="$TMPDIR"
              v="$(${
                pkgs.callPackage ../features/browser/packages/opera-pinboards.nix {
                  opera-bookmarks = pkgs.callPackage ../features/browser/packages/opera-bookmarks.nix {
                    src = "${plugins}/opera-bookmarks";
                  };
                  src = "${plugins}/opera-pinboards";
                  bookmarksSrc = "${plugins}/opera-bookmarks";
                }
              }/bin/opera-pinboards version)"
              echo "$v" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+' || { echo "opera-pinboards version printed: $v"; exit 1; }
              echo "ok opera-pinboards $v on macos's PATH (${wrapper.name})" > "$out"
              cat "$out"
            '';

          skills-cli-contracts =
            pkgs.runCommand "skills-cli-contracts" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../packages/skills-cli-contracts.py} \
                  ${inputs.kattakath-skills}/plugins \
                  ${../../packages/disk-report.py} \
                  ${pkgs.callPackage ../../packages/disk-report.nix { }}/bin/disk-report \
                  ${../features/media-cli/checks/gif-meme-contract.py} > "$out" \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- opera-bookmarks, as PACKAGED here, against the plugin's own tests ---------
          #
          # The code and its tests live in the kattakath/skills plugin (packages/
          # opera-bookmarks.nix says why). This runs the plugin's three synthetic suites
          # (*.example.invalid only) against THIS packaging, so a pin bump that breaks the
          # launcher or the Node pin turns RED here: tests/file-mode.sh (roots by key, ls/
          # tree/find/export, dedupe preview, every write exiting 3 with no Opera, usage
          # codes), tests/doctor-audit.sh (doctor, config precedence, audit log) and
          # tests/pipe-drain.sh (a piped `export` is never cut at one pipe buffer).
          opera-bookmarks =
            let
              src = "${inputs.kattakath-skills}/plugins/opera-bookmarks";
              # The plugin's OWN launcher, as Claude Code runs it, on the Node that
              # modules/features/browser/opera-bookmarks.nix exports as OPERA_BOOKMARKS_NODE. Since
              # 1.2.2 it uses shell builtins only, so it also runs in a linux sandbox.
              # scripts/ since plugin 2.0.0 (claude.ai's marketplace sync skips a plugin with bin/).
              bin = "${src}/scripts/opera-bookmarks";
            in
            # node: doctor-audit.sh and pipe-drain.sh run it directly, beside the launcher.
            pkgs.runCommand "opera-bookmarks-check"
              {
                nativeBuildInputs = [
                  pkgs.jq
                  pkgs.nodejs_22
                ];
                # live-cdp.mjs serves a stub CDP endpoint on 127.0.0.1 (loopback only).
                __darwinAllowLocalNetworking = true;
              }
              ''
                export HOME="$TMPDIR"
                export OPERA_BOOKMARKS_NODE=${pkgs.nodejs_22}/bin/node
                {
                  bash ${src}/tests/file-mode.sh ${bin} \
                    && bash ${src}/tests/doctor-audit.sh ${bin} \
                    && bash ${src}/tests/pipe-drain.sh ${bin} \
                    && bash ${src}/tests/launcher-node.sh ${bin} \
                    && node ${src}/tests/live-cdp.mjs ${bin}
                } > "$out" 2>&1 \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- opera-cdp: never relaunch Opera under a lease ------------------------------
          #
          # Against a stub Opera (modules/features/browser/packages/opera-cdp-test.sh): overlapping leases cause ONE
          # relaunch and the last lease out leaves the port open (the default); the opt-in
          # closeOnLastLease build closes on the last lease; a concurrent cold start opens
          # once; off and idle-close refuse under a lease; idle-close needs port AND user
          # idle; a dead-PID lease is pruned; exec passes its exit code and OPERA_CDP_URL.
          # The stub bypasses the real `ioreg | awk` idle read, so its SIGPIPE (an awk that
          # exits early, killing ioreg under pipefail: exit 141 on every idle-close tick until
          # 2026-12-21) is guarded by the text instead: no `exit` inside that awk program.
          opera-cdp = pkgs.runCommand "opera-cdp-check" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
            if grep -nE "ioreg .*\| */usr/bin/awk '[^']*exit[^']*'" ${../features/browser/packages/opera-cdp.nix}; then
              echo "opera-cdp: the ioreg | awk idle read exits early (SIGPIPE -> 141 under pipefail)" >&2
              exit 1
            fi
            shellcheck ${../features/browser/packages/opera-cdp-test.sh}
            bash ${../features/browser/packages/opera-cdp-test.sh} \
              ${pkgs.callPackage ../features/browser/packages/opera-cdp.nix { }}/bin/opera-cdp \
              ${
                pkgs.callPackage ../features/browser/packages/opera-cdp.nix { closeOnLastLease = true; }
              }/bin/opera-cdp > "$out" 2>&1 \
              || { cat "$out"; exit 1; }
            cat "$out"
          '';

          # ---- opera-devtools-mcp: attach only, never relaunch Opera ----------------------
          #
          # The launcher built with the stub-driven opera-cdp and a fake chrome-devtools-mcp
          # (modules/features/browser/packages/opera-devtools-mcp-test.sh): a closed port is never opened, an open one
          # is joined under one lease that ends with the process.
          opera-devtools-mcp =
            let
              # answers each tools/call with the live lease count; "slow" answers after $FAKE_SLOW s
              fake = pkgs.writeShellScriptBin "chrome-devtools-mcp" ''
                echo "argv=$*" >> "$FAKE_LOG"
                while IFS= read -r line; do
                  id=$(${lib.getExe pkgs.jq} -r 'select(.method == "tools/call") | .id' <<<"$line")
                  [ -n "$id" ] || continue
                  [ "$(${lib.getExe pkgs.jq} -r .params.name <<<"$line")" = slow ] && sleep "$FAKE_SLOW"
                  n=$(find "$XDG_STATE_HOME/opera-cdp/leases" -type f 2>/dev/null | wc -l | tr -d ' ')
                  printf '{"jsonrpc":"2.0","id":%s,"result":{"leases":%s}}\n' "$id" "$n"
                done
              '';
              opera-cdp = pkgs.callPackage ../features/browser/packages/opera-cdp.nix { };
              launcher = pkgs.callPackage ../features/browser/packages/opera-devtools-mcp.nix {
                inherit opera-cdp;
                chrome-devtools-mcp = fake;
              };
            in
            pkgs.runCommand "opera-devtools-mcp-check" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
              shellcheck ${../features/browser/packages/opera-devtools-mcp-test.sh}
              bash ${../features/browser/packages/opera-devtools-mcp-test.sh} ${lib.getExe launcher} ${lib.getExe opera-cdp} > "$out" 2>&1 \
                || { cat "$out"; exit 1; }
              cat "$out"
            '';

          # ---- git-tidy: works off GitHub, never switches onto a held default branch --------
          #
          # Against a local bare repo standing in for a non-GitHub remote
          # (packages/git-tidy-test.sh): no gh / gh-poi call there, merged branches go by refs,
          # an unmerged one stays; a default branch checked out in another worktree is never
          # switched to or moved; --dry-run changes no branch.
          git-tidy =
            pkgs.runCommand "git-tidy-check"
              {
                nativeBuildInputs = [
                  pkgs.shellcheck
                  pkgs.git
                ];
              }
              ''
                shellcheck ${../../packages/git-tidy-test.sh}
                bash ${../../packages/git-tidy-test.sh} \
                  ${
                    pkgs.callPackage ../../packages/git-tidy.nix {
                      # A stub: no network, no GitHub auth. It logs each call and deletes nothing.
                      gh-poi = pkgs.writeShellScriptBin "gh-poi" ''echo "gh-poi $*" >> "''${GH_POI_LOG:-/dev/null}"'';
                    }
                  }/bin/git-tidy > "$out" 2>&1 \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- plugin-script-shims: plugin CLIs stay on PATH after bin/ -> scripts/ ----------
          #
          # Against a fake installed_plugins.json (packages/plugin-script-shims-test.sh):
          # scripts/ wins, bin/ is the fallback, args and exit code pass through, and a missing
          # plugin exits 127 naming it.
          plugin-script-shims =
            pkgs.runCommand "plugin-script-shims-check" { nativeBuildInputs = [ pkgs.shellcheck ]; }
              ''
                shellcheck ${../../packages/plugin-script-shims-test.sh}
                bash ${../../packages/plugin-script-shims-test.sh} \
                  ${pkgs.callPackage ../../packages/plugin-script-shims.nix { }}/bin > "$out" 2>&1 \
                  || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- cf-tunnel-rotate: the old state intact, or the new state complete -------------
          #
          # The BUILT tool against a fake Cloudflare API and a fake Pi
          # (packages/cf-tunnel-rotate-test.bash): the hygiene and compromise flows, --rehearse,
          # the boot unit's `pending`, and a fault at every step (SSH drop or kill before the
          # arm, after it, after the PATCH and mid-install; a PATCH refused, unanswered or 502,
          # landed or not; the replica never ready; a FAT cmp mismatch; a connector that never
          # comes back; a read-only /var/lib; a failed DELETE; >1 connector; bad tokens). The
          # tool is built with a test account, host and a cf-tunnel-token that execs the
          # test's stub. All systems.
          cf-tunnel-rotate =
            let
              tool = pkgs.callPackage ../../packages/cf-tunnel-rotate.nix {
                tokenHelper = pkgs.writeShellApplication {
                  name = "cf-tunnel-token";
                  text = ''exec "$FAKE_HELPER" "$@"'';
                };
                accountId = "0123456789abcdef0123456789abcdef";
                sshHost = "raspberry.example.invalid";
              };
            in
            pkgs.runCommand "cf-tunnel-rotate"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.coreutils
                  pkgs.diffutils
                  pkgs.findutils
                  pkgs.gnugrep
                  pkgs.gnused
                  pkgs.gawk
                  pkgs.jq
                  pkgs.util-linux
                  pkgs.shellcheck
                ];
              }
              ''
                shellcheck ${../../packages/cf-tunnel-rotate-test.bash}
                bash ${../../packages/cf-tunnel-rotate-test.bash} ${lib.getExe tool} ${tool.remote} \
                  0123456789abcdef0123456789abcdef "$out"
              '';

          # ---- unpushed-report stays READ-ONLY -------------------------------------------
          #
          # Its only network call is `git ls-remote`, and every git argv pins
          # --no-optional-locks. The gate's patterns live in their own file, outside the
          # scanned set, and match git subcommands as QUOTED argv tokens, so the tool's own
          # vocabulary ("unpushed") cannot trip it. `--self-test` first: every forbidden form
          # in the gate's fixture must be flagged, or a gate that catches one of N still passes.
          unpushed-report-read-only =
            pkgs.runCommand "unpushed-report-read-only" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../packages/unpushed-report-gate.py} --self-test > "$out" || { cat "$out"; exit 1; }
                python3 -I ${../../packages/unpushed-report-gate.py} \
                  ${../../packages/unpushed-report.py} ${../../packages/unpushed-report.nix} >> "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- unpushed-report on throwaway repos: counts right, nothing written ----------
          #
          # Offline (local bare remote, a missing remote path). Runs the BUILT tool, asserts
          # the JSON counts, that no message or file name leaks, and that every repo's refs,
          # index, stash and config hash identically before and after.
          unpushed-report-fixture =
            pkgs.runCommand "unpushed-report-fixture"
              {
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.git
                ];
              }
              ''
                python3 -I ${../../packages/unpushed-report-test.py} ${lib.getExe pkgs.git} \
                  ${
                    pkgs.callPackage ../../packages/unpushed-report.nix { }
                  }/bin/unpushed-report > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- asb-base-gate, on local bare "GitHub" repos -------------------------------
          #
          # Runs the BUILT gate the asb-<name> launcher execs against clones shaped like the
          # ones W1 retired (2026-12-30): stale local commits (work/skills; 3,000 of them, so a
          # long list still exits 65, not SIGPIPE's 141), a tracking ref older than an upstream
          # rewrite (work/nix-config), a local tag on rewritten history and a failed fetch are
          # refused; a resumed job of bot commits and a release tag upstream has pass.
          # All systems, for the push lane.
          asb-base-gate-fixture =
            pkgs.runCommand "asb-base-gate-fixture" { nativeBuildInputs = [ pkgs.git ]; }
              ''
                bash ${../../packages/asb-base-gate-test.sh} \
                  ${
                    lib.getExe (pkgs.callPackage ../../packages/asb-base-gate.nix { })
                  } > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- asb-host, with a fake sandbox, a bare "GitHub" and a DUMMY literal ----------
          #
          # Runs the BUILT host side (W4, Route B): a clean bot branch is pushed as asb/<job>
          # and its pr_url reported; a dummy literal in an added line, a commit message, the PR
          # text or the branch name, a non-bot commit and the default branch are refused with
          # nothing pushed; an unmoved branch, a non-fast-forward (never forced) and a failed
          # session push nothing; TERM reaches the sandbox and none of it survives; stdin and
          # a default INT reach it. All systems, for the push lane.
          asb-host-fixture =
            pkgs.runCommand "asb-host-fixture"
              {
                nativeBuildInputs = [
                  pkgs.git
                  pkgs.jq
                ];
              }
              ''
                bash ${../../packages/asb-host-test.sh} ${
                  lib.getExe (
                    pkgs.callPackage ../../packages/asb-host.nix {
                      ciWatchScripts = "${inputs.kattakath-skills}/plugins/ci-watch/scripts";
                    }
                  )
                } > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- claude-state-archive, on synthetic Claude trees -----------------------------
          #
          # Runs the BUILT tool against fixture profiles with a throwaway age identity made in
          # the sandbox: refusals (no config, missing or dangling destination), catch-up
          # sealing of a missing past month, a sealed file never rewritten, every archive
          # decrypting, the excluded trees absent, memory only in the month-to-date archive,
          # and --dry-run-roundtrip OK/FAIL. All systems, for the push lane.
          claude-state-archive-fixture =
            pkgs.runCommand "claude-state-archive-fixture"
              {
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.age
                  pkgs.zstd
                  pkgs.gnutar
                ];
              }
              ''
                python3 -I ${../../packages/claude-state-archive-test.py} \
                  ${lib.getExe self'.packages.claude-state-archive} > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- drive-organize-audit, on synthetic Drive trees ------------------------------
          #
          # Runs the BUILT audit (real organize, `--no-ping`) against made-up trees and a
          # synthetic rules file: clean, findings counted per rule with no name in stdout or
          # summary.json, CONTROL missing or doubled as an error, rules file or Drive link
          # missing, and a non-echo action, content filter or non-label echo refused. Every
          # state file 0600. All systems, for the push lane.
          drive-organize-audit-fixture =
            pkgs.runCommand "drive-organize-audit-fixture" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../packages/drive-organize-audit-test.py} \
                  ${lib.getExe self'.packages.drive-organize-audit} > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # ---- fleet-gauges' pure parsers, on synthetic fixtures -------------------------
          #
          # The script is otherwise only exercised live, hourly, on the Mac. This imports it
          # by path and feeds the parsers fixtures: the per-unit launchd series (runner
          # instances merged so no runner name becomes a label value, one point per label),
          # and the orphan count (the 2026-12-03 unlabelled wireproxy is found; job PIDs in
          # either launchd domain, and children of other parents, are not), and the egress
          # probe's parsers (the wireproxy/mail-cloak listener, the 204 verdict, a missing
          # config as an error, on-demand consumers left unprobed, the run streak), and the
          # wg-egress launcher status / agenix link readers (render failed, stale
          # generation, a missing always-on status as an error, consumer-only labels).
          # All systems, for the push lane.
          fleet-gauges-parsers =
            pkgs.runCommand "fleet-gauges-parsers" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../packages/fleet-gauges-test.py} ${../../packages/fleet-gauges.py} > "$out" || { cat "$out"; exit 1; }
                cat "$out"
              '';

          # The li run-metadata allowlist (modules/_lib/li-runs-pipeline.nix) run through the
          # REAL otelcol-contrib, with the same attrsets the Mac's collector ships with. Every
          # fixture is synthetic and carries the things that must never leave: a text slug in
          # the path, URLs and paths in msg, a page excerpt, an address-shaped path, a
          # free-text framework line and a non-JSON line. The test fails if any of them, or
          # any key outside the allowlist, reaches the exporter.
          li-runs-allowlist =
            let
              pipe = import ../_lib/li-runs-pipeline.nix {
                runsDir = "RUNS_DIR";
                storageDir = "STORAGE_DIR";
              };
              runFile = "2026-01-02T03_04_05Z-fetch-ads-desktop-abc123.log.jsonl";
              line = builtins.toJSON;
              at = "2026-01-02T03:04:06.123Z";
              base = e: {
                inherit at;
                event = e;
                level = "info";
                logger = "tool_x.run";
                msg = "see https://site.invalid/cat/list-a/region-b/secret-slug-words-12345678";
              };
              fixtures = [
                (base "start" // { run_id = "ignored"; })
                (
                  base "run_card"
                  // {
                    card = {
                      command = "fetch-ads";
                      stage = "2/7";
                      purpose = "free text purpose";
                      live_log.path = "/cloud/someone@mail.invalid/My Drive/x.log.jsonl";
                      scale = {
                        eta_s = 60;
                        per_minute = 7;
                        planned = {
                          ad = 3;
                          robots = 1;
                        };
                        blocking = "free text blocking";
                      };
                      triggered_by = {
                        user = "someone";
                        proxy = "vpn.host.invalid:1080";
                      };
                    };
                  }
                )
                (
                  base "preflight"
                  // {
                    egress = {
                      loc = "XX";
                      trace_url = "https://trace.invalid/cdn-cgi/trace";
                    };
                  }
                )
                (
                  base "request"
                  // {
                    kind = "ad";
                    path = "/cat/list-a/region-b/secret-slug-words-12345678";
                    final_path = "/cat/list-a/region-b/secret-slug-words-12345678";
                    status = 200;
                    ms = 1482.7;
                    hops = 0;
                    counts.ad_pages = 1;
                  }
                )
                (
                  base "request"
                  // {
                    kind = "ad";
                    path = "/cat/list-a/region-b/other-slug-words-87654321";
                    status = null;
                    ms = 10.2;
                  }
                )
                (
                  base "request"
                  // {
                    kind = "list";
                    path = "/cat/list-a/region-b";
                    page = 10;
                    status = 200;
                    ms = 900.1;
                  }
                )
                (base "gone" // { reason = "expired_notice"; })
                (
                  base "challenge"
                  // {
                    level = "warning";
                    reason = "signin_wall";
                    path = "/cat/list-a/region-b/secret-slug-words-12345678";
                    evidence = {
                      status = 200;
                      hops = 0;
                      excerpt = "page excerpt text";
                      title = "page title text";
                      cf_ray = "ray-id";
                      snapshot = "STATE:snap/x.html.gz";
                    };
                  }
                )
                (
                  base "subresources"
                  // {
                    msg = "site sub-resources per page: blocked 15.0 / answered 39.8 / sent 9.0 (4 pages)";
                  }
                )
                (base "probe" // { msg = "probe clean"; })
                (
                  base "stop"
                  // {
                    level = "warning";
                    code = 6;
                    msg = "stopped (exit 6): 3 challenges for site.invalid within 0:10:00 (last: unexpected_page at https://site.invalid/cat/list-a/region-b/secret-slug-words-12345678 aborted";
                    counts = {
                      ad_pages = 57;
                      robots = 2;
                    };
                  }
                )
              ];
              rawLines = map line fixtures ++ [
                (line {
                  inherit at;
                  level = "info";
                  logger = "framework.crawler";
                  msg = "free text with https://site.invalid/cat/list-a/region-b/secret-slug-words-12345678";
                })
                "not json at all https://site.invalid/secret-slug-words"
              ];
              want = builtins.length fixtures;
              config = {
                inherit (pipe) extensions receivers processors;
                exporters.file.path = "OUT_FILE";
                service = {
                  extensions = lib.attrNames pipe.extensions;
                  telemetry.metrics.level = "none";
                  pipelines."logs/li_runs" = pipe.pipeline // {
                    exporters = [ "file" ];
                  };
                };
              };
              assertPy = pkgs.writeText "li-runs-assert.py" ''
                import json, sys
                out, allow, want = sys.argv[1], set(json.loads(sys.argv[2])), int(sys.argv[3])
                def val(v):
                    return next(iter(v.values())) if v else None
                recs = []
                for raw in open(out):
                    for rl in json.loads(raw)["resourceLogs"]:
                        res = {a["key"]: val(a["value"]) for a in rl["resource"].get("attributes", [])}
                        for sl in rl["scopeLogs"]:
                            for lr in sl["logRecords"]:
                                a = {x["key"]: val(x["value"]) for x in lr.get("attributes", [])}
                                recs.append((res, val(lr["body"]), a))
                bad = []
                if len(recs) != want: bad.append(f"{len(recs)} records, want {want}")
                blob = json.dumps(recs)
                for s in ("slug", "://", "mail.invalid", "excerpt", "title text", "STATE:", "free text", "vpn.host", "ray-id", "someone", "not json"):
                    if s in blob: bad.append(f"leaked {s!r}")
                for res, body, a in recs:
                    if res != {"service.name": "li-runs"}: bad.append(f"resource {res}")
                    if body != a.get("event"): bad.append(f"body {body!r}")
                    extra = set(a) - allow
                    if extra: bad.append(f"{a.get('event')}: keys outside the allowlist {sorted(extra)}")
                    if a.get("run_id") != "2026-01-02T03:04:05Z-fetch-ads-desktop-abc123": bad.append(f"run_id {a.get('run_id')}")
                by = {}
                for _, b, a in recs: by.setdefault(b, []).append(a)
                ad = [a for a in by.get("request", []) if a.get("req_kind") == "ad"]
                if sorted(a.get("ad_id") for a in ad) != ["12345678", "87654321"]: bad.append(f"ad ids {ad}")
                if [a.get("redirected") for a in ad if "redirected" in a] != [False]: bad.append("redirected")
                if not any(a.get("status") == "none" for a in ad): bad.append("status none")
                if by["challenge"][0].get("ad_id") != "12345678": bad.append("challenge ad_id")
                st = by["stop"][0]
                if (st.get("stop_reason"), st.get("stop_scope"), st.get("c_ad_pages")) != ("unexpected_page", "budget", 57): bad.append(f"stop {st}")
                if by["subresources"][0].get("sub_answered") != "39.8": bad.append("subresources")
                if by["probe"][0].get("result") != "clean": bad.append("probe")
                if by["preflight"][0].get("result") != "passed": bad.append("preflight")
                if by["run_card"][0].get("planned_ad") != 3: bad.append("run_card")
                if bad:
                    print("\n".join("  x " + b for b in bad), file=sys.stderr); sys.exit(1)
                print(f"{len(recs)} records, {len(allow)} allowed keys: nothing outside the allowlist left")
              '';
            in
            pkgs.runCommand "li-runs-allowlist"
              {
                nativeBuildInputs = [
                  (import ../_lib/otelcol-contrib.nix pkgs)
                  pkgs.python3
                ];
                CONFIG = builtins.toJSON config;
                LINES = lib.concatStringsSep "\n" rawLines + "\n";
              }
              ''
                mkdir runs storage
                export HOME="$TMPDIR"
                printf '%s' "$CONFIG" | sed -e "s#RUNS_DIR#$PWD/runs#" -e "s#STORAGE_DIR#$PWD/storage#" \
                  -e "s#OUT_FILE#$PWD/out.jsonl#" -e 's#"start_at":"end"#"start_at":"beginning"#' > config.json
                printf '%s' "$LINES" > runs/${runFile}
                otelcol-contrib --config config.json > collector.log 2>&1 &
                pid=$!
                for _ in $(seq 1 60); do
                  [ "$(grep -o '"timeUnixNano"' out.jsonl 2>/dev/null | wc -l)" -ge ${toString want} ] && break
                  sleep 0.5
                done
                kill "$pid" 2>/dev/null || true
                wait "$pid" 2>/dev/null || true
                [ -s out.jsonl ] || { cat collector.log >&2; echo "no output" >&2; exit 1; }
                python3 ${assertPy} out.jsonl '${builtins.toJSON pipe.allowlist}' ${toString want} > "$out"
              '';

          # ---- the hook scripts, type-checked against Anthropic's OWN hook types ----
          #
          # `.claude/hooks/*.js` speak the hook protocol by hand: they parse the event
          # JSON from stdin and print a decision object. `// @ts-check` + JSDoc typedefs
          # imported from `@anthropic-ai/claude-agent-sdk` (PreToolUseHookInput,
          # StopHookInput, SyncHookJSONOutput, and the `sdk-tools` BashInput /
          # FileWriteInput / FileEditInput) make tsc check both ends of that protocol, plus
          # `strict` over everything in between. Types only: the scripts still run under
          # plain `node`, with no dependency, and the annotations are comments.
          #
          # Pins: typescript is nixpkgs' own (7.0.2 at this pin) — the native compiler,
          # so no node in the closure; every compiler option is explicit in
          # .claude/hooks/tsconfig.json, because TS 6/7 flipped the defaults. The npm
          # pins live with the tree: packages/hook-types-node-modules.nix, which the
          # devShell also links into the worktree for the editor (packages/link-hook-types.nix).
          #
          # A flake check, not an `npx tsc` CI step, for the `actionlint` reason below.
          # The hook types resolve fully (negative controls 2026-11-07: a wrong
          # `hook_event_name`, a number `command` and `decision: "allow"` each failed).
          hook-types =
            let
              hooks = lib.fileset.toSource {
                root = ../../.claude/hooks;
                fileset = lib.fileset.unions [
                  (lib.fileset.fileFilter (f: f.hasExt "js") ../../.claude/hooks)
                  ../../.claude/hooks/tsconfig.json
                ];
              };
            in
            pkgs.runCommand "hook-types" { nativeBuildInputs = [ pkgs.typescript ]; } ''
              cp -r ${hooks} hooks
              chmod -R u+w hooks
              # A symlink to the store tree, the same shape link-hook-types gives the editor.
              ln -s ${self'.packages.hook-types-node-modules} hooks/node_modules
              if ! tsc -p hooks; then
                echo "" >&2
                echo "hook-types: fix the type errors above in .claude/hooks/*.js. Annotations are" >&2
                echo "JSDoc only — never change what a hook does to satisfy the checker." >&2
                exit 1
              fi
              echo "hook-types: $(ls hooks/*.js | wc -l | tr -d " ") hook scripts type-check (strict) against ${self'.packages.hook-types-node-modules.name}" > "$out"
            '';

          # The hook types must describe the CLI macos actually runs. The SDK tarball's
          # package.json carries `claudeCodeVersion`; this compares it with the version of
          # macos's picked claude-code (local.claudeProfiles.package), whichever source the
          # picker chose. RED on any claude-code move that leaves the SDK pin behind (it
          # drifted once: SDK 0.3.330 against claude-code 2.1.332, 85469bac).
          hook-types-sdk-version =
            let
              picked =
                self.darwinConfigurations.macos.config.home-manager.users.${loginName}.local.claudeProfiles.package.version;
            in
            pkgs.runCommand "hook-types-sdk-version" { nativeBuildInputs = [ pkgs.jq ]; } ''
              sdk=$(jq -er .claudeCodeVersion ${self'.packages.hook-types-node-modules}/@anthropic-ai/claude-agent-sdk/package.json)
              if [ "$sdk" != "${picked}" ]; then
                echo "hook-types-sdk-version: the claude-agent-sdk pin targets claude-code $sdk, macos runs ${picked}." >&2
                echo "Fix: nix run .#hook-types-sdk-sync   (rewrites packages/hook-types-sdk.json; update-flake-lock.yml runs it on bump PRs)" >&2
                exit 1
              fi
              echo "hook-types-sdk-version: SDK targets claude-code $sdk = macos's" > "$out"
            '';

          # ---- The fleet manifest is a subset of the shared-gate rulesets ------------
          #
          # A fleet repo lands by direct push, so the shared `gate` ruleset is what keeps
          # bots and forks in their lane there. A manifest line with no ruleset entry runs
          # under fleet rules with no gate, silently. infra/github/repos.nix is the wider
          # set (its header says why the manifest cannot be its source), so this is ⊆, not =.
          fleet-manifest-rulesets =
            let
              rulesets = import ../../infra/github/repos.nix;
              manifest = (import ../_lib/fleet-manifest.nix lib).lines;
              inRulesets =
                line:
                let
                  parts = lib.splitString "/" line;
                  owner = builtins.elemAt parts 1;
                  repo = builtins.elemAt parts 2;
                in
                builtins.length parts == 3
                && builtins.head parts == "github.com"
                && rulesets ? ${owner}
                && rulesets.${owner} ? ${repo};
            in
            mkHostContract {
              inherit pkgs;
              name = "fleet-manifest-rulesets";
              subject = "every fleet-repos.txt repo has a shared-gate ruleset in infra/github/repos.nix";
              expect = [
                {
                  name = "the manifest lists at least one repo (else this proves nothing)";
                  ok = manifest != [ ];
                }
              ]
              ++ map (line: {
                name = "${line} has a ruleset entry";
                ok = inRulesets line;
              }) manifest;
              advice = [
                "Create the repo's ruleset (apply-ruleset.sh), add it to infra/github/repos.nix,"
                "then run github-plan; or drop the line from .claude/skills/fleet-doctor/fleet-repos.txt."
              ];
            };

          # ---- Workflow literals that restate a fleet fact -----------------------
          #
          # GitHub Actions YAML cannot import Nix, so two fleet facts are RE-TYPED in
          # .github/workflows/: the Cachix public key (every `extra-trusted-public-keys`
          # line) and the heartbeat slug + cron of the two scheduled workflows that ping
          # healthchecks.io. A second copy is a bug with a delayed fuse, so these gate
          # the copies against the one source (config.fleet.cachixKey,
          # config.fleet.heartbeats) instead of trusting them. Rendering the YAML from
          # Nix was the alternative; it loses because a workflow is proven only by the
          # run it changes, and a generated file would still need this comparison to
          # catch a hand edit.
          cachix-key-parity =
            let
              dir = ../../.github/workflows;
              files = lib.attrNames (
                lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".yml" n) (builtins.readDir dir)
              );
              # Every `<cache>.cachix.org-1:<base64>` literal in a file.
              keysIn =
                n:
                map builtins.head (
                  builtins.filter builtins.isList (
                    builtins.split "([a-z0-9-]+\\.cachix\\.org-1:[A-Za-z0-9+/=]+)" (builtins.readFile (dir + "/${n}"))
                  )
                );
              found = lib.concatMap (n: map (k: { inherit n k; }) (keysIn n)) files;
              wrong = builtins.filter (e: e.k != config.fleet.cachixKey) found;
            in
            mkHostContract {
              inherit pkgs;
              name = "cachix-key-parity";
              subject = "every workflow's Cachix key literal equals config.fleet.cachixKey";
              expect = [
                {
                  name = "at least one workflow carries the key (else this check proves nothing)";
                  ok = found != [ ];
                }
              ]
              ++ map (e: {
                name = "${e.n}: ${e.k} != config.fleet.cachixKey";
                ok = false;
              }) wrong;
              advice = [
                "The key is defined once, in modules/parts/identity.nix (cachixKey). Fix the"
                "workflow literal to match it; rotate the key there first, then here."
              ];
            };

          # warm-raspberry-cache.yml and build-installers.yml both publish the raspberry closure,
          # so their `on.push.paths` must name the same sources: a path missing from one
          # silently stops that publish job (for warm-raspberry-cache, the Mac and the Pi then
          # plan a BUILD). Each file's own `.github/workflows/*` self-references differ on
          # purpose and are dropped before comparing. yq-go reads `on.push.paths` structurally
          # (YAML 1.2, so the `on` key stays a string; a PyYAML-based yq reads it as `true`).
          raspberry-closure-paths-parity =
            pkgs.runCommand "raspberry-closure-paths-parity" { nativeBuildInputs = [ pkgs.yq-go ]; }
              ''
                set -u
                paths() { yq -r '.on.push.paths[] | select(test("^\.github/workflows/") | not)' "$1" | sort -u; }
                paths ${../../.github/workflows/warm-raspberry-cache.yml} > warm
                paths ${../../.github/workflows/build-installers.yml} > installers
                if [ ! -s warm ] || [ ! -s installers ]; then
                  echo "raspberry-closure-paths-parity: a workflow's on.push.paths parsed empty (else this check proves nothing)" >&2
                  exit 1
                fi
                comm -23 warm installers | sed 's/$/: in warm-raspberry-cache.yml, missing from build-installers.yml/' > diff
                comm -13 warm installers | sed 's/$/: in build-installers.yml, missing from warm-raspberry-cache.yml/' >> diff
                if [ -s diff ]; then
                  echo "raspberry-closure-paths-parity: the two raspberry-closure publishers watch different paths." >&2
                  sed 's/^/  ✘ /' diff >&2
                  echo "Add the path to the other workflow's on.push.paths too: both publish the" >&2
                  echo "raspberry closure, so a source only one of them watches goes stale silently." >&2
                  exit 1
                fi
                echo "raspberry-closure-paths-parity: $(wc -l < warm) paths, identical in both workflows" > "$out"
              '';

          # The repo-scope `.claude/settings.json` repeats the user-scope `attribution` block
          # (modules/home/claude-guardrails.nix) on purpose: Codespaces, devcontainer and cloud
          # sessions read only the repo's settings, never ~/.claude (audit A1). The two copies
          # must stay equal, so this ties them. Eval-only, on every system.
          claude-attribution-parity =
            let
              repo = (lib.importJSON ../../.claude/settings.json).attribution or null;
              user =
                config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName}.programs.claude-code.settings.attribution;
            in
            mkHostContract {
              inherit pkgs;
              name = "claude-attribution-parity";
              subject = ".claude/settings.json attribution equals the user-scope claude-guardrails.nix value";
              expect = [
                {
                  name = "repo attribution ${builtins.toJSON repo} == user attribution ${builtins.toJSON user}";
                  ok = repo == user;
                }
              ];
              advice = [
                "Edit programs.claude-code.settings.attribution in modules/home/claude-guardrails.nix"
                "and the \"attribution\" key in .claude/settings.json together: all three keys, same values."
              ];
            };

          # EXIT WATCHER for modules/darwin/nix.nix's `nix.package` override (Nix 2.36's
          # root chmod fix). Its mkIf goes inert once pkgs.nix catches up, silently leaving a
          # dead block; this goes RED on that bump instead. Compares the two versions, so the
          # threshold lives only in nix.nix. Eval-only, on every system.
          nix-package-override-exit =
            let
              mac = config.flake.darwinConfigurations.macos;
              stock = mac.pkgs.nix.version;
              running = mac.config.nix.package.version;
            in
            mkHostContract {
              inherit pkgs;
              name = "nix-package-override-exit";
              subject = "macos: the nix.package override still runs a newer Nix than pkgs.nix";
              expect = [
                {
                  name = "pkgs.nix ${stock} is older than macos's nix.package ${running}";
                  ok = lib.versionOlder stock running;
                }
              ];
              advice = [
                "pkgs.nix caught up: the override is inert. Delete it:"
                "  - modules/darwin/nix.nix: the nix.package mkIf block and its comment"
                "  - this check"
              ];
            };

          heartbeat-workflow-parity =
            let
              dir = ../../.github/workflows;
              # slug -> the workflow that pings it. Kept HERE, not as a field on the
              # registry type: it is a fact about this repo's YAML, not about a check.
              pingers = {
                nix-config-update-flake-lock = "update-flake-lock.yml";
                nix-config-gitleaks = "gitleaks.yml";
                nix-config-grafana-rollup = "grafana-rollup.yml";
                nix-config-bump-watch = "bump-watch.yml";
              };
              # Scheduled workflows that deliberately ping NO heartbeat, each with its reason.
              # Every other workflow with a `cron:` must be a pinger above, so a new scheduled
              # job cannot go silent unwatched.
              unwatched = {
                # A sweeper, not a job with an outcome: a missed run delays an arming that the
                # next run (or a manual click) does, and the PRs it arms are visible anyway.
                "arm-dependabot.yml" = "best-effort sweeper; a missed run only delays the next arming";
                # A probe whose FAILURE is the signal (a failed scheduled run emails the owner).
                # What it cannot report is its own silence; making it a pinger needs a
                # fleet.heartbeats entry and an hc-checks apply (FOLLOW-UP).
                "mcp-portal-probe.yml" = "a failed run is the alert; a heartbeat waits on an hc-checks apply";
                # Housekeeping with no outcome to watch: a missed weekly prune only lets GHCR versions
                # accumulate until the next run, and a failed run emails the owner.
                "prune-devcontainer.yml" = "housekeeping; a missed run only defers deleting old image versions";
              };
              cronFiles = builtins.filter (n: lib.hasInfix "cron:" (builtins.readFile (dir + "/${n}"))) (
                lib.attrNames (
                  lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".yml" n) (builtins.readDir dir)
                )
              );
              pingerFiles = lib.attrValues pingers;
              unwatchedCron = builtins.filter (n: !(lib.elem n pingerFiles) && !(unwatched ? ${n})) cronFiles;
              # slug -> the in-repo file that pings it from the Mac. A fact about this
              # repo's files, like `pingers`. Each entry is a `period`, so there is no
              # cron to compare: the legs are "registered" + "binds the slug". The second
              # leg matches a `slug` BINDING (`slug ? "<s>"` or `slug = "<s>"`), not any
              # quoted occurrence: another literal of the same string (a command name)
              # would satisfy a bare match while runitor's `-slug` drifted. deadnix fails
              # the build on an unused binding, so a bound slug is a used one.
              agentPingers = {
                # the launchd agent nix-terranix-drift; its package holds the slug default
                nix-config-terranix-drift = ../../packages/terranix-drift.nix;
                # the launchd agent nix-jobseek-weekly; its module binds the slug
                jobseek-weekly = ../../modules/home/jobseek-weekly.nix;
                # the launchd agent nix-jobseek-career-sites; its module binds the slug
                jobseek-career-sites = ../../modules/home/jobseek-career-sites.nix;
                # the launchd agent nix-drive-organize-audit; its package holds the slug default
                nix-config-drive-organize-audit = ../../packages/drive-organize-audit.nix;
                # the launchd agent nix-torrent-policy; its module binds the slug
                torrent-policy = ../features/torrent/server.nix;
              };
              hb = config.fleet.heartbeats;
              # The registry's `launchdAgent` field names the SAME pingers by agent; it is
              # what launchd-doctor's heartbeat skip reads, so the two lists must agree and
              # each named agent must exist on macos, or the skip silently covers nothing.
              withAgent = lib.filterAttrs (_: e: e.launchdAgent != null) hb;
              macAgents =
                config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName}.launchd.agents;
              # Scheduled macos agents (StartCalendarInterval or StartInterval, enabled) that
              # deliberately ping NO heartbeat, each with its reason: the agent twin of
              # `unwatched`. Every other scheduled agent must be a launchdAgent in the
              # registry, so a new periodic job cannot go silent unwatched. The healthchecks
              # free plan has 20 checks; these fall back to the failure rule.
              unwatchedAgents =
                let
                  failRule = "failures: grafana fleet-home-agent-failed (infra/grafana/fleet.nix); no did-it-run signal";
                in
                {
                  claude-state-archive = "${failRule}; fleet-claude-archive-stale also alerts on a stale archive";
                  colima-power = failRule;
                  file-rotation-desktop = failRule;
                  file-rotation-downloads = failRule;
                  file-rotation-logs = failRule;
                  fleet-gauges = "${failRule}; fleet_gauges_last_run makes a missed hour visible";
                  # A 21st heartbeat would pass the free plan's 20 (operator, 2026-12-30).
                  jobseek-posting-watch = failRule;
                  media-queue-power = failRule;
                  opera-cdp-idle = failRule;
                  tart-base-images = failRule;
                };
              scheduledAgents = lib.attrNames (
                lib.filterAttrs (
                  _: v:
                  v.enable
                  && ((v.config.StartCalendarInterval or null) != null || (v.config.StartInterval or null) != null)
                ) macAgents
              );
              heartbeatAgents = map (e: e.launchdAgent) (lib.attrValues withAgent);
              agentGap = builtins.filter (
                n: !(lib.elem n heartbeatAgents) && !(unwatchedAgents ? ${n})
              ) scheduledAgents;
              staleExempt = builtins.filter (n: !(lib.elem n scheduledAgents)) (lib.attrNames unwatchedAgents);
              agentFieldLegs = [
                {
                  name = "every scheduled macos launchd agent has a heartbeat or an unwatchedAgents reason (neither: ${toString agentGap})";
                  ok = agentGap == [ ];
                }
                {
                  name = "every unwatchedAgents entry is a scheduled macos agent (stale: ${toString staleExempt})";
                  ok = staleExempt == [ ];
                }
                {
                  name = "every unwatchedAgents reason is non-empty";
                  ok = lib.all (r: r != "") (lib.attrValues unwatchedAgents);
                }
                {
                  name = "fleet.heartbeats with launchdAgent (${toString (lib.attrNames withAgent)}) == agentPingers (${toString (lib.attrNames agentPingers)})";
                  ok = lib.attrNames withAgent == lib.attrNames agentPingers;
                }
              ]
              ++ lib.mapAttrsToList (slug: e: {
                name = "${slug}: launchdAgent ${e.launchdAgent} is a macos launchd.agents entry";
                ok = macAgents ? ${e.launchdAgent};
              }) withAgent;
              agentLegs = lib.concatLists (
                lib.mapAttrsToList (slug: file: [
                  {
                    name = "${slug} is in fleet.heartbeats with a period";
                    ok = (hb.${slug} or null) != null && hb.${slug}.period != null;
                  }
                  {
                    name = "${baseNameOf file} binds the slug ${slug}";
                    ok =
                      let
                        src = builtins.readFile file;
                      in
                      lib.hasInfix "slug ? \"${slug}\"" src || lib.hasInfix "slug = \"${slug}\"" src;
                  }
                ]) agentPingers
              );
              legs = lib.concatLists (
                lib.mapAttrsToList (
                  slug: file:
                  let
                    text = builtins.readFile (dir + "/${file}");
                    entry = hb.${slug} or null;
                  in
                  [
                    {
                      name = "${slug} is in fleet.heartbeats with a cron schedule";
                      ok = entry != null && entry.schedule != null;
                    }
                    {
                      name = "${slug}: timezone is UTC, the only zone GitHub cron runs in";
                      ok = entry != null && entry.timezone == "UTC";
                    }
                    {
                      name = "${file} schedules the registry cron (${toString (entry.schedule or "")})";
                      ok = entry != null && lib.hasInfix "cron: \"${toString entry.schedule}\"" text;
                    }
                    {
                      # Either an in-file ping step, or a thin caller handing the slug to
                      # a reusable workflow's `heartbeat-slug` input (update-flake-lock.yml).
                      name = "${file} pings the slug ${slug}";
                      ok = lib.hasInfix "/\${PING_KEY}/${slug}" text || lib.hasInfix "heartbeat-slug: ${slug}\n" text;
                    }
                  ]
                ) pingers
              );
              # A new `nix-config-*` entry is a workflow pinger by naming convention, so
              # it must be added to `pingers` (or `agentPingers`) above or this check
              # cannot see it.
              unmapped = builtins.filter (
                n: lib.hasPrefix "nix-config-" n && !(pingers ? ${n}) && !(agentPingers ? ${n})
              ) (lib.attrNames hb);
            in
            mkHostContract {
              inherit pkgs;
              name = "heartbeat-workflow-parity";
              subject = "the workflow heartbeat pingers match fleet.heartbeats (slug + cron)";
              expect =
                legs
                ++ agentLegs
                ++ agentFieldLegs
                ++ [
                  {
                    name = "every nix-config-* heartbeat has a pinger in pingers or agentPingers (unmapped: ${toString unmapped})";
                    ok = unmapped == [ ];
                  }
                  {
                    name = "every workflow with a cron: is a pinger or listed in unwatched (neither: ${toString unwatchedCron})";
                    ok = unwatchedCron == [ ];
                  }
                ];
              advice = [
                "modules/parts/heartbeats.nix is the registry; the workflow's `cron:` and its"
                "Heartbeat ping step's slug must restate it exactly, or the check alerts on a"
                "schedule the workflow does not run (or never hears its pings)."
              ];
            };

          # ---- Linting the acceptance harness WITHOUT packaging it ---------------
          #
          # scripts/drv-snapshot.sh is the second test suite (CLAUDE.md § Testing):
          # it captures `nix flake show --json` plus every host toplevel, package and
          # check drvPath, so a refactor can be accepted on an empty diff. It is
          # deliberately NOT a flake package (that would add a row to the set it
          # measures), so this gates it as `bootstrap-lint` does: shellcheck over a
          # SOURCE PATH LITERAL, a derivation that is not an output of anything.
          #
          # It does not perturb the baseline: it takes ONE FILE, not `self`, so its
          # drvPath moves only when drv-snapshot.sh moves (like `bootstrap-lint`).
          # Do not add it to EXCLUDE_RE, which is for per-commit churn. Ungated:
          # shellcheck's verdict on plain bash is platform-independent.
          #
          # NOT COVERED: that the harness WORKS. A `--compare` that compared ZERO
          # files would be shellcheck-clean (it once reported REJECTED on every
          # clean run for weeks; story: #768). Running the harness is the only test.
          drv-snapshot-lint =
            pkgs.runCommand "drv-snapshot-lint" { nativeBuildInputs = [ pkgs.shellcheck ]; }
              ''
                shellcheck --shell=bash ${../../scripts/drv-snapshot.sh}
                echo "scripts/drv-snapshot.sh is shellcheck-clean" > "$out"
              '';

          # ---- The two indexes CLAUDE.md promises to keep, kept -----------------
          #
          # CLAUDE.md opens by calling itself "an index, not an encyclopedia" and
          # binds the author: "When you change repo shape, update the one-liner
          # here AND the section there." Both halves had drifted before this gate
          # existed. Eval plus an echo on both systems, so ungated.
          #
          # SUBSTRING for hosts-documented: a host profile is named in prose and
          # table cells, never linked, and a prose parser would break on every
          # reflow. A RESOLVED LINK for docs-indexed: a substring test was GREEN on
          # 38 links in docs/repo-map.md that all pointed at a nonexistent
          # docs/docs/ — "mentioned" is not "reachable". docs-links-resolve below
          # asks the same resolution question of EVERY markdown link.
          #
          # The substring test is `grep -F` IN THE BUILDER — NOT lib.hasInfix at
          # eval time. Do not "simplify" it back. hasInfix compiles to
          # `builtins.match ".*<needle>.*"`; the leading `.*` makes std::regex
          # recurse once per input character, and on docs/repo-map.md (~175 KB) that
          # overflows the nix-eval-jobs worker: SIGSEGV, reported as "possible
          # infinite recursion". It fails on aarch64-linux while PASSING on
          # aarch64-darwin (different frame sizes) — measured 2026-09-21, green on
          # the Mac and red on every Linux CI leg. hosts-documented was one
          # unmentioned host away from the same crash, so both moved.
          #
          # NOT COVERED: that the mention is TRUE or current. A row naming a file
          # and describing it wrongly passes both checks. These catch absence, not
          # rot — and rot is what /hygiene and a reader are for.
          hosts-documented =
            let
              hostFiles = lib.naturalSort (
                lib.attrNames (
                  lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".nix" n) (builtins.readDir ../../hosts)
                )
              );
            in
            pkgs.runCommand "hosts-documented"
              {
                indexes = docIndexPaths;
                # The second half (ADR-012 § 5 step 5): the GENERATED host + app block
                # must equal the render. A diff in the builder, never lib.hasInfix — the
                # SIGSEGV note above. Extending this check rather than adding a sibling
                # keeps it inside drv-snapshot's EXCLUDE_RE, which already lists it.
                manifest = generatedManifest pkgs;
              }
              ''
                ${lib.optionalString (hostFiles == [ ] || docIndexPaths == [ ]) ''
                  echo "hosts-documented: VACUOUS — ${toString (lib.length hostFiles)} host files, ${toString (lib.length docIndexPaths)} indexes. An empty side is never a pass." >&2
                  exit 1
                ''}
                stale=
                while IFS=$'\t' read -r name doc docPath render begin end; do
                  awk -v b="$begin" -v e="$end" '
                    $0 == b { f = 1 } f { print } $0 == e { f = 0 }
                  ' "$docPath" > committed.md
                  if ! diff -u committed.md "$render" > generated.diff; then
                    echo "hosts-documented: the GENERATED $name span in $doc differs from the flake." >&2
                    if [ ! -s committed.md ]; then
                      echo "  Its BEGIN/END GENERATED markers are missing." >&2
                    fi
                    cat generated.diff >&2
                    stale=1
                  fi
                done < "$manifest"
                if [ -n "$stale" ]; then
                  echo "" >&2
                  echo "The flake changed under a generated span. Regenerate every span:" >&2
                  echo "  nix run .#docs-generate" >&2
                  exit 1
                fi
                undocumented=()
                for f in ${lib.escapeShellArgs hostFiles}; do
                  hit=
                  for idx in $indexes; do
                    if grep -qF -- "$f" "$idx"; then
                      hit=1
                      break
                    fi
                  done
                  [ -n "$hit" ] || undocumented+=("$f")
                done

                if [ ''${#undocumented[@]} -eq 0 ]; then
                  echo "hosts/: all ${toString (lib.length hostFiles)} host profiles are named in one of the ${toString (lib.length docIndexPaths)} documentation indexes; every generated span (${lib.concatStringsSep ", " (lib.attrNames generatedBlocks)}) matches the flake" > "$out"
                  exit 0
                fi

                echo "hosts-documented: host profiles that no index names." >&2
                printf '  %s\n' "''${undocumented[@]}" >&2
                echo "" >&2
                echo "CLAUDE.md calls itself an index and binds the author to update it when repo" >&2
                echo "shape changes. A host file named nowhere is invisible to the next reader and" >&2
                echo "to every agent that reads CLAUDE.md as its map. Name it in the hosts/ row of" >&2
                echo "CLAUDE.md, or in docs/map/hosts.md, and re-run." >&2
                exit 1
              '';

          # ADR-014 § 5 step 3. infra.md's stack table keeps prose columns (state, credential,
          # blast radius), which are judgment and stay hand-written. Its ROW SET is a fact, and
          # modules/_lib/terranix-stacks.nix owns it (every wrapper's state_dir reads it), so
          # this gates the rows both ways instead of generating a second copy of the table.
          # CLAUDE.md's infra/ row points here rather than listing stacks (the copy that
          # missed `cf-ai-search`, hygiene NH-A-map-drift 2026-11-25).
          infra-stacks-documented =
            let
              names = lib.naturalSort (import ../_lib/terranix-stacks.nix).names;
            in
            pkgs.runCommand "infra-stacks-documented"
              {
                doc = ../../docs/map/infra.md;
                want = pkgs.writeText "stacks.txt" (lib.concatMapStrings (n: n + "\n") names);
              }
              ''
                ${lib.optionalString (names == [ ]) ''
                  echo "infra-stacks-documented: VACUOUS — terranix-stacks.nix lists no stacks." >&2
                  exit 1
                ''}
                # The table opens at its `| Stack | State |` header and ends at the first
                # non-table line. Column 1 is the stack name in backticks.
                awk '/^\| Stack \| State \|/ { t = 1; next }
                     t && !/^\|/ { exit }
                     t && /^\| `/ { split($0, c, "`"); print c[2] }' "$doc" | sort > have.txt
                sort "$want" > want.txt
                if [ ! -s have.txt ]; then
                  echo "infra-stacks-documented: no stack table (| Stack | State | header) in docs/map/infra.md." >&2
                  exit 1
                fi
                if ! diff -u want.txt have.txt > rows.diff; then
                  echo "infra-stacks-documented: docs/map/infra.md's stack table and modules/_lib/terranix-stacks.nix disagree." >&2
                  echo "  - = a stack with no row; + = a row for no stack." >&2
                  cat rows.diff >&2
                  exit 1
                fi
                echo "infra.md: all ${toString (lib.length names)} terranix stacks have a row, and every row is a stack" > "$out"
              '';

          # ADR-014 § 4 B — value once. A literal that has a binding is written ONLY in that
          # binding; docs and comments name the binding. Each entry reads its value from the
          # evaluated config (never a second literal here), and the check fails if the value,
          # as a whole word, appears in any tracked file but `home`, or twice in `home`.
          # The first entry, fleetAppId (hygiene found its digits ~10 times, NH-C-fact-twice,
          # 2026-11), left with its binding when the bare-metal runner lane retired 2026-12-10.
          values-once =
            let
              vmForward =
                guestPort:
                toString
                  (lib.findFirst (
                    f: f.guest.port == guestPort
                  ) null self.nixosConfigurations.nixos.config.virtualisation.vmVariant.virtualisation.forwardPorts)
                  .host.port;
              entries = [
                {
                  name = "the nixos VM's SSH forward";
                  home = "hosts/nixos.nix";
                  value = vmForward 22;
                  # A PID in a `ps`/`lsof` fixture, not the port.
                  exclude = [ "packages/fleet-gauges-test.py" ];
                }
                {
                  name = "the nixos VM's RDP forward";
                  home = "hosts/nixos.nix";
                  value = vmForward 3389;
                }
                {
                  name = "local.meTube.port";
                  home = "modules/home/metube.nix";
                  value =
                    toString
                      self.darwinConfigurations.macos.config.home-manager.users.${loginName}.local.meTube.port;
                }
                {
                  name = "local.ytDlpWebUi.port";
                  home = "modules/home/yt-dlp-web-ui.nix";
                  value =
                    toString
                      self.darwinConfigurations.macos.config.home-manager.users.${loginName}.local.ytDlpWebUi.port;
                }
                {
                  # Also mail-cloak's listener, so fleet-gauges reads it from here.
                  name = "services.egress.server.consumers.mail.listener.port";
                  home = "hosts/macos.nix";
                  value = toString self.darwinConfigurations.macos.config.services.egress.server.consumers.mail.listener.port;
                }
              ];
            in
            pkgs.runCommand "values-once"
              {
                nativeBuildInputs = [
                  pkgs.gnugrep
                  pkgs.coreutils
                ];
              }
              ''
                cd ${self}
                bad=
                ${lib.concatMapStrings (e: ''
                  hits=$(grep -rnwF --exclude-dir=.git -- ${lib.escapeShellArg e.value} . | grep -v -F -- "./${e.home}:"${
                    lib.concatMapStrings (x: " | grep -v -F -- ${lib.escapeShellArg "./${x}:"}") (e.exclude or [ ])
                  } || true)
                  inHome=$(grep -cwF -- ${lib.escapeShellArg e.value} ${lib.escapeShellArg e.home} || true)
                  if [ -n "$hits" ] || [ "$inHome" != 1 ]; then
                    echo "values-once: ${e.name}'s value must appear once, in ${e.home} (found $inHome there)." >&2
                    [ -n "$hits" ] && printf '%s\n' "$hits" | sed 's/^/  copy: /' >&2
                    bad=1
                  fi
                '') entries}
                if [ -n "$bad" ]; then
                  echo "Name the binding instead of writing its value." >&2
                  exit 1
                fi
                echo "values-once: ${lib.concatMapStringsSep ", " (e: e.name) entries} each written once" > "$out"
              '';

          # ---- Hand-kept mirrors a human pastes or reads, held to their source ------
          #
          # Both docs exist to be read or pasted by hand, so neither is generated; each is
          # checked against its source at eval instead (ADR-014 § 4's row-set form).

          # docs/macos-settings-surface.md's "Keys set today" table: per typed domain, the
          # backticked key names in its row EQUAL the keys macos sets (non-null) in
          # system.defaults.<domain>. Names only; the values are prose.
          macos-defaults-documented =
            let
              defaults = self.darwinConfigurations.macos.config.system.defaults;
              domains = [
                "dock"
                "finder"
                "NSGlobalDomain"
                "trackpad"
                "screensaver"
                "loginwindow"
                "SoftwareUpdate"
                "screencapture"
              ];
              # Skip invisible options: a mkRenamedOptionModule alias is `visible = false`, and
              # reading one prints an "Obsolete option" trace on every flake check. The new
              # name is enumerated on its own. tryEval: a removed option throws when read.
              opts = self.darwinConfigurations.macos.options.system.defaults;
              setKeys =
                d:
                builtins.filter (
                  k:
                  let
                    r = builtins.tryEval defaults.${d}.${k};
                  in
                  (opts.${d}.${k}.visible or true) != false && r.success && r.value != null
                ) (builtins.attrNames defaults.${d});
              lines = lib.splitString "\n" (builtins.readFile ../../docs/macos-settings-surface.md);
              row =
                d:
                let
                  prefix = "| `${d}` | ";
                  hits = builtins.filter (lib.hasPrefix prefix) lines;
                in
                if hits == [ ] then null else lib.removePrefix prefix (builtins.head hits);
              docKeys =
                d:
                lib.unique (
                  builtins.filter (k: builtins.match "[A-Za-z_][A-Za-z0-9_-]*" k != null) (
                    map (m: builtins.head (lib.splitString "=" (builtins.head m))) (
                      builtins.filter builtins.isList (builtins.split "`([^`]+)`" (row d))
                    )
                  )
                );
              sorted = l: lib.sort (a: b: a < b) l;
            in
            mkHostContract {
              inherit pkgs;
              name = "macos-defaults-documented";
              subject = "docs/macos-settings-surface.md's Keys set today table matches system.defaults";
              expect = map (
                d:
                let
                  want = setKeys d;
                  have = if row d == null then [ ] else docKeys d;
                in
                {
                  name = "${d}: set but not in the doc [${toString (lib.subtractLists have want)}], in the doc but not set [${toString (lib.subtractLists want have)}]";
                  ok = row d != null && sorted want == sorted have;
                }
              ) domains;
              advice = [
                "Update the domain's row in docs/macos-settings-surface.md: backtick every key macos sets,"
                "and only those (write an unset key without backticks)."
              ];
            };

          # docs/claude-desktop-instructions.md holds the generic half of claude.ai's
          # account-level instructions, pasted by hand. That block is a plain-language
          # paraphrase, so it carries § Motto (claude/CLAUDE.md's `> ` block) in its own words.
          # `pairs` pins each motto sentence (`—` as `--`, emphasis dropped, whitespace
          # collapsed) to the block phrases that carry it, or to [ ] (not carried). It fails
          # when the motto's sentences stop matching the keys (re-pair) or the block drops a
          # pinned phrase (edit the block, re-paste the field).
          # Since 2026-12-21 it is also the read-only drift check for the behavioural rules:
          # all 10 § Motto handle rows are paired with the block (or [ ]), every Home
          # pointer resolves to a heading, and the decision-reminder line exists where
          # brain-signals reads it. Proved by planting a divergent block: it fails.
          desktop-instructions-motto =
            let
              pairs = {
                "Off-the-shelf over hand-rolled -- and look before concluding nothing is off the shelf" = [
                  "Prefer off-the-shelf over hand-rolled, but search before concluding nothing exists."
                ];
                "Proven patterns over reinvented wheels" = [
                  "Prefer proven patterns over reinvented wheels"
                ];
                "Community Legos over proprietary monoliths" = [
                  "community building blocks over proprietary monoliths"
                ];
                "One source of truth; a second copy is a bug with a delayed fuse" = [
                  "Keep one source of truth. A second copy is a bug with a delayed fuse."
                ];
                "Every choice carries its evidence -- the math, the data, or the precedent -- checked at the source, and names the alternative it beat" =
                  [
                    "Back every non-trivial choice with math, data you measured, or a cited precedent. Name the alternative it beat."
                    "Treat a summary or a memory as a lead, not a fact. Check at the source."
                  ];
              };
              phrases = lib.concatLists (builtins.attrValues pairs);
              norm =
                s:
                lib.concatStringsSep " " (
                  builtins.filter (x: builtins.isString x && x != "") (
                    builtins.split "[[:space:]]+" (
                      builtins.replaceStrings
                        [
                          "—"
                          "**"
                          "*"
                        ]
                        [
                          "--"
                          ""
                          ""
                        ]
                        s
                    )
                  )
                );
              mottoText = norm (
                lib.concatMapStringsSep " " (lib.removePrefix "> ") (
                  builtins.filter (lib.hasPrefix "> ") (
                    lib.splitString "\n" (builtins.readFile ../../claude/CLAUDE.md)
                  )
                )
              );
              sentences = builtins.filter (x: builtins.isString x && x != "") (
                builtins.split "\\. " (lib.removeSuffix "." mottoText)
              );
              pasteLines = lib.splitString "\n" (builtins.readFile ../../docs/claude-desktop-instructions.md);
              afterOpen = lib.drop (
                1 + lib.lists.findFirstIndex (l: l == "```text") (builtins.length pasteLines) pasteLines
              ) pasteLines;
              block = norm (
                lib.concatStringsSep "\n" (
                  lib.take (lib.lists.findFirstIndex (l: l == "```") (builtins.length afterOpen) afterOpen) afterOpen
                )
              );

              # ---- the behavioural rules (one home per rule, 2026-12-21) ----
              # Every § Motto handle row maps to the block phrases that carry it, or to [ ]
              # (not carried). The keys must be exactly the table's handles, so a new or
              # renamed row fails until it is paired, the same contract as `pairs` above.
              handlePairs = {
                "look first" = [ "search before concluding nothing exists" ];
                "one source" = [ "Keep one source of truth" ];
                "as-code" = [ ];
                "receipts" = [ "Name the alternative it beat" ];
                "staff work" = [ "Put the recommended option first and mark it \"(Recommended)\"" ];
                "exceptions only" = [ ];
                "gates" = [ "Confirm before anything irreversible or outward-facing" ];
                "plain shape" = [
                  "Verdict first"
                  "Use active voice"
                ];
                "no data" = [ "Repos hold code and generic config only" ];
                "push main" = [ ];
              };
              mdLines = lib.splitString "\n" (builtins.readFile ../../claude/CLAUDE.md);
              headings = map (lib.removePrefix "## ") (builtins.filter (lib.hasPrefix "## ") mdLines);
              rows = builtins.filter (lib.hasPrefix "| **") mdLines;
              cells = r: map lib.trim (lib.init (lib.drop 1 (lib.splitString "|" r)));
              handleOf = r: builtins.head (lib.splitString "**" (lib.removePrefix "| **" r));
              handles = map handleOf rows;
              # A Home cell is `;`-separated: `this row`, `bullets below`, or `§ <heading prefix>`.
              homeRefs = r: map lib.trim (lib.splitString ";" (lib.last (cells r)));
              resolves =
                ref:
                builtins.elem ref [
                  "this row"
                  "bullets below"
                ]
                || (lib.hasPrefix "§ " ref && lib.any (lib.hasPrefix (lib.removePrefix "§ " ref)) headings);
              # The per-turn reminder line: the first non-empty line after the marker
              # (brain-signals' decision-reminder.js reads it the same way, 600 chars max).
              markerAt = lib.lists.findFirstIndex (lib.hasInfix "<!-- decision-reminder -->") null mdLines;
              reminder =
                if markerAt == null then
                  ""
                else
                  lib.findFirst (l: l != "") "" (map lib.trim (lib.drop (markerAt + 1) mdLines));
            in
            mkHostContract {
              inherit pkgs;
              name = "desktop-instructions-motto";
              subject = "the Desktop block and every rule pointer agree with their home in claude/CLAUDE.md";
              expect = [
                {
                  name = "the handle table has exactly the 10 paired handles (else pair the new row in handlePairs)";
                  ok = lib.sort lib.lessThan handles == builtins.attrNames handlePairs;
                }
                {
                  name = "the decision-reminder marker is followed by one non-comment rule line of at most 600 chars";
                  ok =
                    reminder != ""
                    && !(lib.hasPrefix "<!--" reminder)
                    && builtins.stringLength reminder <= 600
                    && lib.hasInfix "AskUserQuestion" reminder
                    && lib.hasInfix "(Recommended)" reminder;
                }
                {
                  name = "the Desktop block carries the reminder's rule (labelled options, recommended first)";
                  ok = lib.hasInfix (norm "(Recommended)") block && lib.hasInfix (norm "2-4 labelled options") block;
                }
              ]
              ++ lib.concatMap (
                r:
                map (ref: {
                  name = "${handleOf r}: Home pointer \"${ref}\" resolves to a heading of claude/CLAUDE.md";
                  ok = resolves ref;
                }) (homeRefs r)
              ) rows
              ++ lib.concatLists (
                lib.mapAttrsToList (
                  h: ps:
                  map (p: {
                    name = "${h}: in the block: ${p}";
                    ok = lib.hasInfix (norm p) block;
                  }) ps
                ) handlePairs
              )
              ++ [
                {
                  name = "the motto's sentences are exactly the keys of pairs (else re-pair)";
                  ok = lib.sort lib.lessThan sentences == builtins.attrNames pairs;
                }
                {
                  name = "the block is not empty and some motto sentence is paired (else this proves nothing)";
                  ok = block != "" && phrases != [ ];
                }
              ]
              ++ map (p: {
                name = "in the block: ${p}";
                ok = lib.hasInfix (norm p) block;
              }) phrases;
              advice = [
                "Motto changed: re-pair its sentences in the pairs attrset (modules/parts/checks.nix)."
                "Phrase missing: edit the fenced block in docs/claude-desktop-instructions.md, then"
                "re-paste the field (Claude Desktop -> Settings -> Your Claude -> Instructions)."
                "Handle row added or renamed: pair it in handlePairs. A Home pointer that does not resolve:"
                "fix the § name in the row or the heading. Reminder broken: one rule line right after"
                "<!-- decision-reminder --> in claude/CLAUDE.md § Decisions."
              ];
            };

          # Every closure CI publishes (the NixOS hosts: public Cachix, raspberry's public
          # Release SD image; the devcontainer image: public GHCR) must carry no package whose nixpkgs license says
          # `redistributable = false`. One source: the license metadata, never a
          # hand-kept name list. Scope: each host's top-level packages (system +
          # Home Manager), not transitive dependencies. claude-code left the Linux
          # hosts for this on 2026-11-25. darwin is out of scope: its closure is
          # built on the Mac and pushed nowhere.
          ci-closures-redistributable =
            let
              nonRedist =
                p: lib.any (l: (l.redistributable or true) == false) (lib.toList (p.meta.license or [ ]));
              topLevel =
                c:
                c.config.environment.systemPackages
                ++ lib.concatMap (u: u.home.packages or [ ]) (lib.attrValues (c.config.home-manager.users or { }));
              names =
                ps: lib.unique (map (p: p.pname or p.name) (lib.filter (p: lib.isDerivation p && nonRedist p) ps));
              scan = c: names (topLevel c);
              # The public devcontainer image too: what it ships is its passthru.basePackages.
              images = lib.mapAttrs' (
                sys: ps:
                lib.nameValuePair "devcontainerImage.${sys}" (names ps.devcontainerImage.passthru.basePackages)
              ) (lib.filterAttrs (_: ps: ps ? devcontainerImage) self.packages);
              hits = lib.filterAttrs (_: v: v != [ ]) (lib.mapAttrs (_: scan) self.nixosConfigurations // images);
              hosts = lib.attrNames self.nixosConfigurations;
            in
            pkgs.runCommand "ci-closures-redistributable" { } (
              if hosts == [ ] then
                ''
                  echo "ci-closures-redistributable: VACUOUS - no nixosConfigurations" >&2
                  exit 1
                ''
              else if hits == { } then
                ''
                  echo "ci-closures-redistributable: ${toString (lib.length hosts)} NixOS hosts and ${toString (lib.length (lib.attrNames images))} devcontainer images carry no non-redistributable package" > "$out"
                ''
              else
                ''
                  echo "ci-closures-redistributable: these hosts would publish packages licensed redistributable = false:" >&2
                  ${lib.concatStrings (
                    lib.mapAttrsToList (h: v: "echo '  ${h}: ${lib.concatStringsSep ", " v}' >&2
") hits
                  )}
                  echo "Their closures reach public Cachix (and raspberry's the public SD image). Keep such packages darwin-only." >&2
                  exit 1
                ''
            );

          # ADR-014 § 4 C, mechanized. A paragraph in one live agent-facing doc that is a
          # near-copy of one in another fails; scope, method and the measurement that set the
          # threshold are in the script's header. Pure Python over the source, no network.
          # Every cachix-action push site must filter Anthropic's All-rights-reserved
          # artifacts out of the PUBLIC cache. The rule, the samples and why: the script header.
          # The samples are the REAL protected store paths (macos's picked claude-code, its
          # claude.zst source, the SDK tarball, hook-types-node-modules). Context is
          # discarded: the regexes need only the names, and nothing here may build them.
          cachix-push-filters =
            let
              claudeCode =
                self.darwinConfigurations.macos.config.home-manager.users.${loginName}.local.claudeProfiles.package;
              hookTypes = self'.packages.hook-types-node-modules;
              samples = map (p: builtins.unsafeDiscardStringContext "${p}") [
                claudeCode
                claudeCode.src
                hookTypes.agentSdk
                hookTypes
              ];
              # Ours, and it must stay cacheable: a filter that swallowed every claude-* path
              # would also block it.
              keep = builtins.unsafeDiscardStringContext "${self.darwinConfigurations.macos.config.system.build.claudeManagedSettings
              }";
            in
            pkgs.runCommand "cachix-push-filters" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              python3 -I ${../../scripts/cachix-push-filters.py} ${self} --keep ${lib.escapeShellArg keep} ${lib.escapeShellArgs samples} > "$out"
            '';

          # raspberry-wifi-push against a FAKE Pi: a stub ssh runs each remote step in a temp
          # root with recording stubs for systemctl/systemd-run/wpa_cli/wpa_supplicant. Arm
          # before swap, confirm, no-association and lost-SSH rollbacks (the recorded timer is
          # fired), wlan0/tunnel/no-carrier refusals, invalid conf, --dry-run, --rollback.
          # All systems, so the Linux push lane runs it; the package itself is darwin-only.
          raspberry-wifi-push =
            let
              tool = pkgs.callPackage ../../packages/raspberry-wifi-push.nix { };
            in
            pkgs.runCommand "raspberry-wifi-push"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.coreutils
                  pkgs.findutils
                  pkgs.gnugrep
                  pkgs.gnused
                  pkgs.gawk
                ];
              }
              ''
                bash ${../../packages/raspberry-wifi-push-test.bash} ${lib.getExe tool} "$out"
              '';

          # The CLI contract over every flake app, READ-ONLY and STATIC (it reads each built
          # program, it never runs one). The contract's one home is kattakath/skills'
          # nix-dev-toolkit skill; rules, the ratchet and why static: scripts/cli-contract.sh.
          # The baseline (scripts/cli-contract-baseline.txt) holds today's accepted violations,
          # so this fails only on NEW drift or on a fixed-but-still-listed line.
          #
          # The darwin-only `nixos` app keeps its row but NOT its program: that wrapper embeds the
          # aarch64-linux build-VM (see `nixosRunner` in modules/parts/packages.nix for why it is
          # kept out of `packages`), so reading it forces the guest closure onto the darwin leg,
          # which has no Linux builder. An unreadable program reports `?`, never a violation;
          # its description and mainProgram columns are eval-only and still checked.
          cli-contract =
            let
              linuxGuestApps = [ "nixos" ];
              program = n: a: if lib.elem n linuxGuestApps then "/dev/null" else a.program;
              mainProgram =
                n:
                if self'.packages ? ${n} then
                  (if self'.packages.${n}.meta ? mainProgram then "1" else "0")
                else
                  "-";
              rows = lib.mapAttrsToList (
                n: a:
                lib.concatStringsSep "\t" [
                  n
                  (program n a)
                  (if (a.meta.description or "") != "" then "1" else "0")
                  (mainProgram n)
                ]
              ) self'.apps;
              tsv = pkgs.writeText "cli-contract-apps.tsv" (lib.concatStringsSep "\n" rows + "\n");
            in
            pkgs.runCommand "cli-contract" { nativeBuildInputs = [ pkgs.gnugrep ]; } ''
              bash ${../../scripts/cli-contract.sh} ${tsv} ${../../scripts/cli-contract-baseline.txt} "$out"
            '';

          # bump-watch.yml's LOCAL logic against a stubbed GraphQL read: every decide.jq state,
          # the 2 h threshold, a stable body for an unchanged situation, and exit 1 with no
          # output on a broken read. Its fixture is a real read of this repo (scripts/bump-watch/).
          # The issue writes are kattakath/.github's issue-keeper, tested in that repo.
          bump-watch =
            pkgs.runCommand "bump-watch"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.jq
                  pkgs.coreutils
                  pkgs.gnugrep
                ];
              }
              ''
                cp -r ${../../scripts/bump-watch} bw
                set -o pipefail
                bash bw/test.sh | tee "$out"
                # skills-pin.sh reads the sandbox plugin list from agent-sandbox.nix, two up.
                mkdir -p r/scripts r/modules/home
                cp -r bw r/scripts/bump-watch
                cp ${../../modules/home/agent-sandbox.nix} r/modules/home/agent-sandbox.nix
                bash r/scripts/bump-watch/skills-pin-test.sh | tee -a "$out"
              '';

          # The agent-replay measuring instruments (ADR-024; task #3's amendments): the
          # contamination audit, patch similarity/normalisation and the blob-proven clean clone.
          # Every case is synthetic (fixture transcripts, patches, a throwaway repo).
          agent-replay-tools =
            pkgs.runCommand "agent-replay-tools"
              {
                nativeBuildInputs = [
                  pkgs.bash
                  pkgs.python3
                  pkgs.git
                  pkgs.coreutils
                  pkgs.gnugrep
                  pkgs.nix # nix-instantiate --parse, for the repair cases
                ];
              }
              ''
                export HOME=$TMPDIR
                cp -r ${../../scripts/agent-replay} ar
                set -o pipefail
                bash ar/test.sh | tee "$out"
              '';

          docs-near-duplicates =
            pkgs.runCommand "docs-near-duplicates" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../scripts/near-duplicates.py} ${self} ${inputs.kattakath-skills} > "$out"
              '';

          # The operator's login home in TEXT: Markdown and Nix comments, which ast-grep's
          # nix-hardcoded-home-path (string values only) cannot see (audit login-home-path-in-
          # public-docs, personal-data-path-in-repo). The repo is public, so write `$HOME`,
          # `<login>` or `<loginName>`. ast-grep/ is exempt: that rule's own fixtures quote it.
          home-path-in-text = pkgs.runCommand "home-path-in-text" { nativeBuildInputs = [ pkgs.gnugrep ]; } ''
            cd ${self}
            if hits=$(grep -rn -E '/(Users|home)/${loginName}([^A-Za-z0-9_-]|$)' \
                --include='*.md' --include='*.nix' --exclude-dir=ast-grep --exclude-dir=.git .); then
              printf '%s\n' "$hits" | sed 's/^/home-path-in-text: /' >&2
              echo "home-path-in-text: the operator's login home is in tracked text; use \$HOME or <login>" >&2
              exit 1
            fi
            # A path INTO a Drive account (audit personal-data-path-in-repo, § No data: paths to
            # personal data stay out too). A generic GoogleDrive-* glob names no account and passes.
            if hits=$(grep -rn -E 'GoogleDrive-[A-Za-z0-9._%+-]+@' \
                --include='*.md' --include='*.nix' --exclude-dir=.git .); then
              printf '%s\n' "$hits" | sed 's/^/home-path-in-text: /' >&2
              echo "home-path-in-text: a Drive account path is in tracked text; use an env var or an operator symlink" >&2
              exit 1
            fi
            echo "home-path-in-text: no login home and no Drive account path in tracked *.md or *.nix" > "$out"
          '';

          # Every flake.lock input owned by a fleet owner is a fleet-manifest repo or carries a
          # reason here (audit fleet-input-outside-manifest): fleet-doctor sweeps only the
          # manifest, so an unlisted fleet-owned input is never checked. Owners come from the
          # manifest itself; a reason that names no locked input fails too (no dead allowlist).
          fleet-input-in-manifest =
            let
              manifest = (import ../_lib/fleet-manifest.nix lib).lines;
              listed = map (l: lib.toLower (lib.removePrefix "github.com/" l)) manifest;
              owners = lib.unique (map (r: builtins.head (lib.splitString "/" r)) listed);
              outsideManifest = {
                ircc-whatsapp-bot = "an app this Mac runs, not fleet plumbing (flake.nix, beside its input)";
              };
              inherit ((builtins.fromJSON (builtins.readFile ../../flake.lock))) nodes;
              fleetOwned = lib.filterAttrs (
                _: v:
                (v.original.type or "") == "github" && builtins.elem (lib.toLower (v.original.owner or "")) owners
              ) nodes;
              slug = v: lib.toLower "${v.original.owner}/${v.original.repo}";
              unlisted = lib.attrNames (
                lib.filterAttrs (n: v: !(builtins.elem (slug v) listed) && !(outsideManifest ? ${n})) fleetOwned
              );
              dead = lib.filter (n: !(fleetOwned ? ${n}) || outsideManifest.${n} == "") (
                lib.attrNames outsideManifest
              );
            in
            assert manifest != [ ] && fleetOwned != { };
            pkgs.runCommand "fleet-input-in-manifest" { } (
              if unlisted == [ ] && dead == [ ] then
                ''echo "fleet-input-in-manifest: ${toString (lib.length (lib.attrNames fleetOwned))} fleet-owned inputs, all listed or reasoned" > "$out"''
              else
                ''
                  echo "fleet-input-in-manifest: not in fleet-repos.txt and no reason: ${toString unlisted}" >&2
                  echo "fleet-input-in-manifest: reason names no fleet-owned locked input, or is empty: ${toString dead}" >&2
                  exit 1
                ''
            );

          # Every ADR, plan and spec opens its Status with one word of a closed vocabulary, and an
          # open one (PROPOSED/DRAFT) is decided within 30 days (audit d8-10: 11 status lines with no
          # final word). "Now" is the commit's lastModified, never the build clock, so a cached pass
          # stays true for that commit. Vocabulary and rules: packages/docs-status-terminal.py.
          docs-status-terminal =
            pkgs.runCommand "docs-status-terminal" { nativeBuildInputs = [ pkgs.python3 ]; }
              ''
                python3 -I ${../../packages/docs-status-terminal.py} ${self} ${
                  toString (self.lastModified or 0)
                } > "$out"
              '';

          # ONE question: is every document under docs/ named by a link, in one of
          # the indexes (CLAUDE.md, docs/repo-map.md, every docs/map/*.md), whose
          # target RESOLVES to that document's own path. Subjects are docs/*.md
          # (minus the root index) plus docs/map/*.md — both subject and index,
          # deliberately: an unreachable domain file is exactly the rot to catch,
          # and a file's breadcrumb points up at ../repo-map.md, never at itself.
          #
          # NOT in scope: whether the target EXISTS (`realpath -m` is lexical;
          # that is docs-links-resolve's question), fragment-only and URL targets
          # (dropped), anything outside docs/, and whether the link text is TRUE.
          #
          # NON-EMPTY, asserted: `readDir` filtered on `t == "regular"` drops
          # directories — the docs/map/ split would have escaped this check by the
          # very commit that created it. So the builder fails on an empty subject
          # list, an empty index list, or no docs/map/ entries.
          docs-indexed =
            let
              docFiles =
                lib.naturalSort (
                  lib.attrNames (
                    lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".md" n && n != "repo-map.md") (
                      builtins.readDir ../../docs
                    )
                  )
                )
                ++ map (n: "map/${n}") mapIndexNames;
            in
            pkgs.runCommand "docs-indexed" { nativeBuildInputs = [ pkgs.coreutils ]; } ''
              ${lib.optionalString (docFiles == [ ] || docIndexNames == [ ] || mapIndexNames == [ ]) ''
                echo "docs-indexed: VACUOUS — ${toString (lib.length docFiles)} documents, ${toString (lib.length docIndexNames)} indexes, ${toString (lib.length mapIndexNames)} docs/map entries. An empty side is never a pass." >&2
                exit 1
              ''}
              cd ${self}

              # Collect every link target the two indexes carry, each resolved
              # against ITS OWN directory. That per-index resolution is the whole
              # correction: the identical string `docs/x.md` is correct written
              # from CLAUDE.md at the repo root and broken written from
              # docs/repo-map.md one level inside docs/.
              #
              # `realpath -m` is purely lexical and does NOT require the target to
              # exist, which is what we want here — a broken link still resolves to
              # some path, it just will not match any real document, and that
              # mismatch is the failure this check reports. Whether the path exists
              # at all is docs-links-resolve's question, not this one.
              #
              # Dropped before resolving: fragment-only links (`#section`) and
              # anything carrying a URL scheme (https:, mailto:). Neither can name
              # a file in this repo.
              linked="$TMPDIR/linked"
              : > "$linked"
              for idx in ${lib.escapeShellArgs docIndexNames}; do
                grep -oE '\]\([^)[:space:]]+\)' "$idx" \
                  | sed -e 's/^](//' -e 's/)$//' -e 's/#.*$//' \
                  | grep -vE '^[a-zA-Z][a-zA-Z0-9+.-]*:' \
                  | grep -v '^$' \
                  | while IFS= read -r target; do
                      realpath -m --relative-to=. "$(dirname "$idx")/$target"
                    done >> "$linked"
              done

              unlinked=()
              for f in ${lib.escapeShellArgs docFiles}; do
                grep -qxF -- "docs/$f" "$linked" || unlinked+=("$f")
              done

              if [ ''${#unlinked[@]} -eq 0 ]; then
                echo "docs/: all ${toString (lib.length docFiles)} documents are reachable by a resolving link from one of the ${toString (lib.length docIndexNames)} indexes" > "$out"
                exit 0
              fi

              echo "docs-indexed: documents that no index LINKS TO resolvably." >&2
              printf '  docs/%s\n' "''${unlinked[@]}" >&2
              echo "" >&2
              echo "An unlinked document is one nobody finds and nobody updates, which is how a" >&2
              echo "runbook rots into a trap. Link it from CLAUDE.md's Documentation list or from" >&2
              echo "docs/map/docs-index.md — or, for a docs/map/ file, from the Contents table" >&2
              echo "in docs/repo-map.md. Only docs/repo-map.md itself is exempt: it is the root" >&2
              echo "index, not an entry." >&2
              echo "" >&2
              echo "NOTE: being MENTIONED is no longer enough — the link target must resolve to" >&2
              echo "the file. From CLAUDE.md (repo root) that is docs/<name>.md; from" >&2
              echo "docs/map/docs-index.md (one level deeper) it is ../<name>.md. Writing the" >&2
              echo "root-relative form from inside docs/ yields docs/docs/<name>.md and fails here." >&2
              exit 1
            '';

          # ---- every relative markdown link must RESOLVE on disk ----------------
          #
          # docs-indexed above answers "is this document reachable from an index".
          # This answers the other half, for every link: does the target EXIST
          # (38 docs/docs/* links once passed a substring gate — the second shape
          # in docs/false-success-signals.md).
          #
          # OFF THE SHELF: lychee --offline; its aarch64-linux build substitutes, so
          # the Mac compiles no Rust. Rejected: mlc and linkchecker (HTTP crawlers),
          # markdown-link-check (npm, per-file JSON config), hand-rolled
          # grep + realpath (fragment/scheme handling lychee already gets right).
          #
          # OUT OF SCOPE: `#anchor` fragments (no --include-fragments; heading rot is
          # /hygiene's job) and scheme-bearing URLs (--offline excludes them, which
          # is what lets this run in the sandbox). `${self}` is the git-tracked tree,
          # so the walk sees what CI sees; scope is EVERY tracked .md.
          #
          # THE VACUITY GUARD IS LOAD-BEARING. `lychee` given an input that
          # matches no file prints "No files found for this input source" to
          # stderr and EXITS 0 — measured, with `lychee --offline 'docs/nope-*.md'`
          # reporting "0 Total" and success. A renamed directory would therefore
          # turn this gate green by checking nothing, which is the "green build
          # over an empty directory" failure the retired userscript gate's note
          # further down warns was worse than having no gate. Both halves are
          # asserted: that warning is fatal here, and a zero link total is fatal.
          docs-links-resolve =
            let
              mdFiles =
                let
                  walk =
                    prefix: dir:
                    lib.concatLists (
                      lib.mapAttrsToList (
                        name: type:
                        let
                          rel = if prefix == "" then name else "${prefix}/${name}";
                        in
                        if type == "directory" then
                          walk rel (dir + "/${name}")
                        else if type == "regular" && lib.hasSuffix ".md" name then
                          [ rel ]
                        else
                          [ ]
                      ) (builtins.readDir dir)
                    );
                in
                lib.naturalSort (walk "" ../..);
            in
            pkgs.runCommand "docs-links-resolve"
              {
                nativeBuildInputs = [
                  pkgs.lychee
                  pkgs.jq
                ];

                # NOT a network dependency, and nothing here ever opens a socket —
                # the sandbox has no network and --offline resolves no URL. lychee
                # builds its reqwest HTTP client during startup regardless of mode,
                # and that constructor refuses to exist without a trust store:
                # "No CA certificates were loaded from the system". nixpkgs points
                # SSL_CERT_FILE at the deliberately absent /no-cert-file.crt inside
                # the sandbox precisely so this surfaces, so the client must be
                # handed real roots or lychee cannot start.
                #
                # A ONE-PLATFORM failure (measured 2026-10-02): green on
                # aarch64-darwin, red on aarch64-linux (different TLS backends).
                # Build every check on BOTH systems.
                SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
              }
              ''
                cd ${self}

                report="$TMPDIR/report.json"
                warnings="$TMPDIR/lychee.err"

                rc=0
                lychee --offline --no-progress --format json \
                  ${lib.escapeShellArgs mdFiles} > "$report" 2> "$warnings" || rc=$?

                # lychee exits 2 for "link errors found" and 1 for its own
                # failures, so only 0 and 2 mean the run itself worked and left a
                # parseable report behind.
                if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
                  echo "docs-links-resolve: lychee itself failed (exit $rc), so NOTHING was checked." >&2
                  cat "$warnings" >&2
                  exit 1
                fi

                if grep -q 'No files found for this input source' "$warnings"; then
                  echo "docs-links-resolve: lychee was handed an input that matched no file." >&2
                  grep 'No files found for this input source' "$warnings" >&2
                  echo "" >&2
                  echo "This exits 0 in lychee, so the gate would have passed having checked nothing." >&2
                  echo "The input list is built by an eval-time walk of the tracked tree, so this means" >&2
                  echo "a file moved between eval and build — re-run, and if it persists, report it." >&2
                  exit 1
                fi

                total=$(jq -er '.total' "$report")
                errors=$(jq -er '.errors' "$report")

                if [ "$total" -eq 0 ]; then
                  echo "docs-links-resolve: zero links examined across ${toString (lib.length mdFiles)} markdown files." >&2
                  echo "That is not a pass. Either every link vanished or the inputs did." >&2
                  exit 1
                fi

                if [ "$errors" -ne 0 ]; then
                  echo "docs-links-resolve: $errors unresolvable link target(s)." >&2
                  echo "" >&2
                  jq -r '
                    .error_map
                    | to_entries[]
                    | .key as $file
                    | .value[]
                    | "  \($file):\(.span.line // 0): \(.url)"
                  ' "$report" >&2
                  echo "" >&2
                  echo "Each target above was resolved relative to the file CONTAINING the link and" >&2
                  echo "does not exist. The classic case is a root-relative path written from inside a" >&2
                  echo "subdirectory: docs/<name>.md from docs/repo-map.md resolves to" >&2
                  echo "docs/docs/<name>.md. From inside docs/ use the bare sibling name." >&2
                  echo "" >&2
                  echo "Anchors, http(s) URLs and mailto: links are NOT checked here and cannot be" >&2
                  echo "the cause of a failure above." >&2
                  exit 1
                fi

                echo "markdown links: $total examined across ${toString (lib.length mdFiles)} tracked files, every relative target resolves" > "$out"
              '';

          # ---- no LINE NUMBERS into this repo's own files, in living text --------
          #
          # A `path:N` citation into a file this repo edits stops pointing at what
          # it names the moment that file grows above line N, and nothing notices
          # (measured 2026-10-17: 75 of 146 had drifted; #839/#840 re-pointed them
          # at constructs). This gate keeps it that way.
          #
          # A FORBID lint, not a drift detector: drift needs git history the sandbox
          # lacks. Rejected: ast-grep and Semgrep (neither resolves a path against
          # the tree), docref (symbol-hash lockfile, no Nix support).
          #
          # `P:N` is IN-REPO when P, as written, names a tracked file: from the
          # root, from the citing file's directory, or (no slash) as a basename
          # exactly one tracked file carries. Citing a PINNED input stays allowed
          # and is told apart by leading with the input's name —
          # `home-manager/modules/launchd/default.nix:411`, `nix-darwin/flake.nix:59`
          # — which no tracked path starts with. That is not a suppression marker;
          # it answers "which default.nix?", which a bare basename never did.
          #
          # Living text is every tracked .nix/.md/.js/.sh/.yml EXCEPT the as-of
          # records: ADRs, studies, plans and the retired mcp-* docs, where a
          # pointer into code that has since moved is the expected state, and
          # .claude/agent-memory. A `./` or `../` prefix is part of the path. Bare `:N` continuations and the second half of
          # an `:N-M` range are not parsed; the first number of a range is.
          #
          # The scanner runs on two fixtures BEFORE the tree — one citation that
          # must be flagged and one input-qualified citation that must not — so it
          # cannot rot into a green check that matches nothing. A zero count of
          # examined citations is fatal for the same reason.
          line-refs-cite-constructs =
            pkgs.runCommand "line-refs-cite-constructs"
              {
                nativeBuildInputs = [
                  pkgs.findutils
                  pkgs.gnugrep
                  pkgs.gawk
                  pkgs.coreutils
                ];
              }
              ''
                set -euo pipefail

                # scan ROOT -> stdout: "<file>:<line>: <citation>" per in-repo
                # line citation; stderr's last line: the count of citations seen.
                scan() (
                  cd "$1"
                  files="$TMPDIR/files.$$"
                  uniq_base="$TMPDIR/uniq.$$"
                  find . -type f -printf '%P\n' | LC_ALL=C sort > "$files"
                  awk -F/ '{print $NF}' "$files" | LC_ALL=C sort | uniq -u > "$uniq_base"
                  seen=0
                  while IFS= read -r f; do
                    d=$(dirname "$f")
                    while IFS= read -r hit; do
                      seen=$((seen + 1))
                      ln=''${hit%%:*}
                      tok=''${hit#*:}
                      p=''${tok%:*}
                      p=''${p#./}
                      if [ -f "$p" ] || [ -f "$d/$p" ] \
                        || { [ "''${p#*/}" = "$p" ] && grep -qxF -- "$p" "$uniq_base"; }; then
                        echo "$f:$ln: $tok"
                      fi
                    done < <(grep -noP '(?<![A-Za-z0-9_./-])(?:\.\.?/)*[A-Za-z0-9_][A-Za-z0-9_./-]*\.(?:nix|js|sh|ya?ml|md|py|json|toml):[0-9]+' "$f" || true)
                  done < <(grep -E '\.(nix|md|js|sh|ya?ml)$' "$files" \
                    | grep -vE '^(docs/[^/]*-adr\.md|docs/[^/]*study[^/]*\.md|docs/[^/]*-plan\.md|docs/mcp-[^/]*\.md|\.claude/agent-memory/.*)$')
                  echo "$seen" >&2
                )

                fx="$TMPDIR/fixture"
                mkdir -p "$fx/a" "$fx/y"
                echo x > "$fx/y/z.nix"
                printf '# see y/z.nix:3\n' > "$fx/a/bad.nix"
                printf '# see nix-darwin/y/z.nix:3\n' > "$fx/a/ok.nix"
                # A `./`-relative citation must be flagged too — the regex once
                # could not start a match at `.`, so the `p#./` strip never ran.
                printf '# see ./z.nix:3\n' > "$fx/y/rel.nix"
                want=$(printf '%s\n' "a/bad.nix:1: y/z.nix:3" "y/rel.nix:1: ./z.nix:3")
                got=$(scan "$fx" 2>/dev/null)
                if [ "$got" != "$want" ]; then
                  echo "line-refs-cite-constructs: the scanner failed its own fixture." >&2
                  echo "  want exactly: $want" >&2
                  echo "  got:          ''${got:-<nothing>}" >&2
                  exit 1
                fi

                hits=$(scan ${self} 2> "$TMPDIR/seen")
                seen=$(tail -n1 "$TMPDIR/seen")
                if [ "$seen" -eq 0 ]; then
                  echo "line-refs-cite-constructs: examined 0 citations in the tree, so NOTHING was checked." >&2
                  exit 1
                fi
                if [ -n "$hits" ]; then
                  echo "line-refs-cite-constructs: line-number citations into this repo's OWN files." >&2
                  printf '%s\n' "$hits" | sed 's/^/  /' >&2
                  echo "" >&2
                  echo "A line number into a file this repo edits points at the wrong line as soon as" >&2
                  echo "that file changes above it. Cite the construct instead: the option, binding" >&2
                  echo "or block (e.g. \"hosts/macos.nix's homebrew.casks\"), which grep finds forever." >&2
                  echo "Citing a PINNED input is fine: lead the path with the input's name, e.g." >&2
                  echo "home-manager/modules/launchd/default.nix:411 or nix-darwin/flake.nix:59." >&2
                  echo "As-of records (ADRs, studies, plans, retired mcp-* docs) are not scanned." >&2
                  exit 1
                fi
                echo "file:line citations: $seen examined in living text, none into this repo's own files" > "$out"
              '';

          # ---- the uplink watchdog and firmware provisioning name the same file -
          #
          # The watchdog and the firmware-secrets capsule share three facts, and
          # NOTHING but this check makes them agree: the runtime wpa config path,
          # the card filename behind it, and the unit that consumes it. Rename any
          # of them in one place and the watchdog keeps evaluating, keeps starting,
          # and silently rewrites or restarts the wrong thing — the failure only
          # shows up during an outage, which is the one moment nobody wants to be
          # debugging it. Since 2026-10-01 `local.lanRecovery` gives that moment a
          # LAN sshd to debug FROM, but only while the Pi is on a segment you are
          # also on; a renamed interface breaks that path too, which is the third
          # thing `raspberry-security-posture` now joins to these two.
          #
          # Ungated on purpose, like raspberry-security-posture below: every edit it
          # guards is made ON the Mac, so Linux-gating it would let `/eval` pass
          # clean and leave the operator to learn otherwise from CI minutes later.
          # Only strings escape into the derivation, so it costs no aarch64-linux
          # build.
          uplink-watchdog-paths-agree =
            let
              pi = config.flake.nixosConfigurations.raspberry.config;
              w = pi.local.uplinkWatchdog;
              wifi = pi.local.firmwareProvisioning.files.wifi or null;
              problems =
                lib.optional (
                  !w.enable
                ) "local.uplinkWatchdog is disabled on raspberry — the fallback ladder is dead code"
                ++ lib.optional (
                  wifi == null
                ) "local.firmwareProvisioning.files.wifi is gone — the watchdog rewrites a file nothing plants"
                ++ lib.optionals (wifi != null) (
                  lib.optional (toString w.wpaRuntimeConf != toString wifi.target)
                    "watchdog wpaRuntimeConf (${toString w.wpaRuntimeConf}) != firmware wifi target (${toString wifi.target})"
                  ++
                    lib.optional (!(lib.hasSuffix wifi.source (toString w.wpaSourceConf)))
                      "watchdog wpaSourceConf (${toString w.wpaSourceConf}) does not end in the planted filename (${wifi.source})"
                  ++
                    lib.optional (!(builtins.elem w.supplicantUnit (wifi.before or [ ])))
                      "watchdog restarts ${w.supplicantUnit}, which is not among the units the planted file is ordered before"
                );
            in
            pkgs.runCommand "uplink-watchdog-paths-agree" { } (
              if problems == [ ] then
                ''
                  echo "uplink watchdog agrees with firmware provisioning on ${toString w.wpaRuntimeConf}" > "$out"
                ''
              else
                ''
                  echo "uplink-watchdog-paths-agree: the watchdog and firmware provisioning disagree." >&2
                  ${lib.concatStringsSep "\n" (map (x: ''echo "  ✘ ${x}" >&2'') problems)}
                  echo "Fix modules/nixos/uplink-watchdog.nix or hosts/raspberry.nix so both name the same file." >&2
                  exit 1
                ''
            );

          # ---- raspberry's reject bounce is wired to the right supplicant ------------
          #
          # Eval-only and ungated, for the reason above. The bounce is only useful while
          # it listens on the interface the supplicant serves and lives and dies with that
          # unit; a renamed interface or unit leaves it running against nothing. Its logic
          # is tested by the Linux-only `wifi-reject-bounce` check.
          wifi-reject-bounce-unit =
            let
              pi = config.flake.nixosConfigurations.raspberry.config;
              w = pi.local.uplinkWatchdog;
              unit = pi.systemd.services.wifi-reject-bounce or { };
              execStart = toString (unit.serviceConfig.ExecStart or "");
              has = l: x: builtins.elem x (unit.${l} or [ ]);
            in
            mkHostContract {
              inherit pkgs;
              name = "wifi-reject-bounce-unit";
              subject = "raspberry: wifi-reject-bounce watches ${w.wifiInterface} through wpa_cli";
              expect = [
                {
                  name = "local.uplinkWatchdog.wifiRejectBounce.enable is true";
                  ok = w.wifiRejectBounce.enable or false;
                }
                {
                  name = "systemd.services.wifi-reject-bounce exists";
                  ok = unit != { };
                }
                {
                  name = "ExecStart runs wpa_cli";
                  ok = lib.hasInfix "/bin/wpa_cli" execStart;
                }
                {
                  name = "ExecStart passes -i ${w.wifiInterface}";
                  ok = lib.hasInfix "-i ${w.wifiInterface}" execStart;
                }
                {
                  name = "${w.wifiInterface} is a networking.supplicant interface";
                  ok = builtins.hasAttr w.wifiInterface pi.networking.supplicant;
                }
                {
                  name = "bindsTo, after and wantedBy ${w.supplicantUnit}";
                  ok =
                    has "bindsTo" w.supplicantUnit && has "after" w.supplicantUnit && has "wantedBy" w.supplicantUnit;
                }
                {
                  name = "Restart=always";
                  ok = (unit.serviceConfig.Restart or "") == "always";
                }
              ];
              advice = [
                "Fix modules/nixos/uplink-watchdog.nix (wifiRejectBounce) or hosts/raspberry.nix"
                "so the bounce listens on the interface the supplicant serves."
              ];
            };

          # ---- raspberry's FIRMWARE boot chain, pinned ---------------------------
          #
          # Eval-only and ungated, for the reason above. nixos-hardware rides the weekly
          # flake bump, and nixpkgs already did: between them they move config.txt, the
          # FIRMWARE installer, U-Boot and the GPU firmware. The activation script writes
          # those to ONE shared partition, and they take effect at the next reboot, which
          # magic rollback never sees. So any move fails this check (and with it the bump
          # PR) until a human reviews it and updates modules/_lib/raspberry-boot-chain.nix.
          raspberry-boot-chain =
            let
              pi = config.flake.nixosConfigurations.raspberry.config;
              fw = pi.hardware.raspberry-pi.firmware;
              pinned = import ../_lib/raspberry-boot-chain.nix;
              seen = {
                configTxt = builtins.hashString "sha256" pi.hardware.raspberry-pi.configtxt.file.text;
                gpuFirmware = fw.package.name;
                uboot = fw.uboot.package.name;
                installer = builtins.hashFile "sha256" "${inputs.nixos-hardware}/raspberry-pi/common/firmware.nix";
              };
            in
            mkHostContract {
              inherit pkgs;
              name = "raspberry-boot-chain";
              subject = "raspberry: the FIRMWARE boot chain matches its reviewed pin";
              expect = lib.mapAttrsToList (k: v: {
                name = "${k} is ${pinned.${k} or "unpinned"} (now ${v})";
                ok = v == (pinned.${k} or null);
              }) seen;
              advice = [
                "A flake bump moved the Pi boot chain. It lands on FIRMWARE at the next deploy"
                "and takes effect at the next REBOOT, outside magic rollback. Review the change,"
                "then update modules/_lib/raspberry-boot-chain.nix."
              ];
            };

          # ---- The four names a reflash depends on, pinned ---------------------
          #
          # The dangerous edit to the connector capsule is a RENAME: three modules
          # agree on strings and nothing type-checks the agreement:
          #
          #   hosts/raspberry.nix orders the firmware-planted token
          #     `before`/`requiredBy` "cloudflared-connector.service", a name the
          #     CAPSULE owns.
          #   local.firmwareProvisioning derives "firmware-file-<key>.service"
          #     from each attribute key, and hosts/raspberry.nix's supplicant override
          #     names "firmware-file-wifi.service" back by hand.
          #   The /run targets are the handoff between the firmware partition and
          #     the two consumers.
          #
          # A rename anywhere in that triangle still EVALUATES, still passes
          # `nix flake check`, and still passes `--dry-activate` on a card that was
          # provisioned before the rename — the units are already on disk. It only
          # bites on the NEXT FLASH, when the ordering edge silently no longer
          # exists: the connector starts before its token is copied, or the Wi-Fi
          # supplicant before its conf. On a headless Pi reachable REMOTELY only
          # through that connector, that is a ~40-minute trip to the shelf and a full
          # verified re-flash (docs/raspberry-sd-flashing-runbook.md).
          #
          # Ungated for the reason uplink-watchdog-paths-agree gives: the rename it
          # catches is made on the Mac.
          raspberry-firmware-names =
            let
              c = config.flake.nixosConfigurations.raspberry.config;
              svc = c.systemd.services;

              # EVERY lookup goes through these, and that is the point. Reading
              # `svc.cloudflared-connector` directly makes the FIRST failure mode
              # this check exists to catch — a renamed unit — come out as
              # `error: attribute 'cloudflared-connector' missing` from inside a
              # trivial-builder stack trace, instead of the explanation below.
              # Measured: it does exactly that. A guard that degrades into an
              # eval error is a guard whose message nobody reads.
              unit = n: svc.${n} or { };
              has = n: svc ? ${n};
              orders = n: field: lib.elem "cloudflared-connector.service" ((unit n).${field} or [ ]);

              expect = [
                {
                  name = "unit firmware-file-cloudflared-token.service exists";
                  ok = has "firmware-file-cloudflared-token";
                }
                {
                  name = "unit firmware-file-wifi.service exists";
                  ok = has "firmware-file-wifi";
                }
                {
                  name = "unit cloudflared-connector.service exists";
                  ok = has "cloudflared-connector";
                }
                {
                  name = "connector reads /run/cloudflared-token as its EnvironmentFile";
                  ok =
                    (unit "cloudflared-connector").serviceConfig.EnvironmentFile or null == "/run/cloudflared-token";
                }
                {
                  name = "the planted token is ordered before cloudflared-connector.service";
                  ok = orders "firmware-file-cloudflared-token" "before";
                }
                {
                  name = "cloudflared-connector.service requires the planted token";
                  ok = orders "firmware-file-cloudflared-token" "requiredBy";
                }
                {
                  name = "supplicant reads /run/wpa_supplicant-firmware.conf";
                  ok = c.networking.supplicant.wlan0.configFile.path == "/run/wpa_supplicant-firmware.conf";
                }
                {
                  name = "supplicant is gated on /run/wpa_supplicant-firmware.conf existing";
                  ok =
                    (unit "supplicant-wlan0").unitConfig.ConditionPathExists or null
                    == "/run/wpa_supplicant-firmware.conf";
                }
                {
                  name = "supplicant is ordered after firmware-file-wifi.service";
                  ok = lib.elem "firmware-file-wifi.service" ((unit "supplicant-wlan0").after or [ ]);
                }
              ];
            in
            mkHostContract {
              inherit pkgs expect;
              name = "raspberry-firmware-names";
              subject = "raspberry firmware/connector contract";
              advice = [
                "These names are agreed by STRING across hosts/raspberry.nix,"
                "modules/features/cloudflared-connector/ and"
                "modules/features/firmware-secrets/. A break here evaluates fine"
                "and --dry-activates fine on an"
                "ALREADY-PROVISIONED card; it only surfaces on the next flash, as a"
                "Pi that never brings its tunnel up. Fix the name, do not relax this."
              ];
            };

          # ---- raspberry's security posture, which until now only PROSE held ------
          #
          # modules/nixos/core.nix's services.openssh block carries three careful paragraphs on why
          # sshd binds loopback only, why `openFirewall = false` is the knob that
          # actually keeps 22 shut, and why the TCP allow-list stays tiny. A
          # comment cannot fail a build. Every one of those lines is a one-token
          # edit away from reopening the LAN path that the Cloudflare Access
          # application in front of raspberry.<domain> is meant to be the only REMOTE
          # way through (the LAN path is local.lanRecovery's, scoped per interface) — and Access enforces at the EDGE, so a LAN connection to
          # port 22 is not merely unauthenticated, it produces NO ACCESS LOG AT
          # ALL. There is nothing to notice afterwards. That is what makes this
          # worth an eval-time gate rather than a comment.
          #
          # Each leg names its own silent-failure mode:
          #
          #   openFirewall — upstream's default is TRUE (pinned nixpkgs
          #     nixos/modules/services/networking/ssh/sshd.nix:312, and :874 feeds
          #     cfg.ports straight into allowedTCPPorts). It is false ONLY because
          #     core.nix's `openFirewall = false` says so, so deleting that one line reopens 22 on the
          #     LAN with no other file changing.
          #   listenAddresses NON-EMPTY is its own leg, and deliberately comes
          #     before the all-loopback leg: an EMPTY list emits no ListenAddress
          #     line at all, and OpenSSH then binds the WILDCARD. `all isLoopback
          #     [ ]` is true — the vacuous pass would assert the exact opposite of
          #     the truth. The loopback leg is then a sorted EQUALITY rather than
          #     a subset test, so it also proves both families are still bound.
          #   the RENDERED ListenAddress lines are a leg of their own, because
          #     reading the listenAddresses OPTION is not the same as reading what
          #     sshd will parse. `services.openssh.extraConfig` is where upstream
          #     puts its OWN generated block (mkOrder 0, sshd.nix:893-902); an
          #     operator's text merges AFTER it (types.lines, :749-752), and
          #     sshd.nix:85-89 cats the whole string into sshd_config verbatim.
          #     sshd treats ListenAddress CUMULATIVELY, so
          #     `extraConfig = "ListenAddress 0.0.0.0"` adds a wildcard bind while
          #     listenAddresses — and therefore every option-reading leg here —
          #     stays exactly as it was. Measured: all thirteen legs this check
          #     had before went green under precisely that override. The corollary
          #     is why the leg PARSES rather than greps: `hasInfix "ListenAddress"
          #     extraConfig` is TRUE on a healthy host, because upstream's own
          #     generated block lives in the same string. Note the direction:
          #     extraConfig is CUMULATIVE, so it can only ever ADD a bind. Now that
          #     the expected pair IS the wildcard, this leg no longer catches a
          #     widening — it catches a THIRD address appearing, and the option leg
          #     beside it is what catches a narrowing.
          #   no explicit `port` on a listen address, because nixpkgs renders
          #     `ListenAddress ::1:22` UNBRACKETED (sshd.nix:901). OpenSSH reads
          #     that as the address ::0.1.0.34, the v6 bind fails EADDRNOTAVAIL,
          #     and sshd SURVIVES (a failed bind is fatal only if EVERY bind
          #     fails) — so v6 loopback silently vanishes. Measured with
          #     `sshd -G`; the transcript is in core.nix's listenAddresses comment.
          #   the firewall allow-list is SEVERAL legs, not one. raspberry runs the
          #     IPTABLES backend (networking.nftables.enable is false, measured),
          #     and firewall-iptables.nix renders the same `-j nixos-fw-accept`
          #     rule from three independent inputs: allowedTCPPorts (:164-165),
          #     allowedTCPPortRanges (:182-183), and — for both of those — the
          #     PER-INTERFACE sets, since every one of those loops walks
          #     `cfg.allInterfaces`, which is `interfaces` merged under a
          #     "default" key (firewall.nix:305-311). Measured: a
          #     `[ { from = 22; to = 22; } ]` range and an
          #     `interfaces.eth0.allowedTCPPorts = [ 22 ]` EACH reopened 22 with
          #     the allowedTCPPorts leg still green. `trustedInterfaces` is the
          #     bluntest: :149 accepts ALL traffic arriving on a named
          #     interface, no port list consulted. Upstream sets it to [ "lo" ]
          #     itself (firewall.nix:334), so the leg pins that value rather than
          #     emptiness.
          #     SINCE 2026-10-01 the per-interface path is no longer purely a
          #     widening risk — it is where raspberry's LAN recovery ingress lives. So
          #     it is read TWICE, in opposite directions: that a per-interface list
          #     exists at all and names exactly what `local.lanRecovery` declares
          #     (a narrowing guard), and that each entry carries nothing but the
          #     sshd port on any protocol (the widening guard the leg always was).
          #     The GLOBAL list stays pinned to [ 80 ] separately, because that one
          #     renders with no `-i` and so has no interface scope to speak of.
          #   buildMachines empty is a SEPARATE leg from distributedBuilds,
          #     because upstream says in its own words that the latter does not
          #     inhibit the former: nixos/modules/config/nix-remote-build.nix:227,
          #     with :248 rendering /etc/nix/machines on `buildMachines != [ ]`
          #     alone. A stale machines file then sits there for any later
          #     `--builders @/etc/nix/machines` to pick up. `nix.settings.builders`
          #     is a third leg because upstream nulls it only WHILE
          #     distributedBuilds is false (:253) — reading the rendered value
          #     catches an edit that re-enables one without the other.
          #
          # The TCP leg pins [ 80 ] rather than [ ], because that is the truth:
          # hosts/raspberry.nix's allowedTCPPorts opens the Caddy ORIGIN port (443 omitted — TLS
          # terminates at Cloudflare's edge) and core.nix's `allowedTCPPorts = [ ]` MERGES with
          # it. Port 80 is therefore genuinely reachable on the LAN today; this
          # check's job is to make WIDENING that list loud, not to bless its
          # current width. A legitimate new port means editing this literal on
          # purpose — that friction is the feature, so do not answer a failure
          # here by deleting the leg.
          #
          # Why not nixpkgs' own `assertions`: its only natural home is
          # modules/nixos/core.nix, which nixos and every `lib.mkNixos` consumer
          # also import — baking "exactly one open TCP port" in there breaks a
          # stranger's host, the precise leak the template-consumer check above
          # exists to prevent. `assertions` also reports one message where
          # mkHostContract reports every broken leg. This is a FLEET contract
          # about one named host, not a host contract.
          #
          # Every lookup goes through `or`, with the default chosen to FAIL —
          # `allowedTCPPorts or null`, never `or [ ]` — for the reason
          # raspberry-firmware-names gives above: a dropped module must produce THIS
          # message, not "attribute missing" from inside a trivial-builder stack
          # trace.
          #
          # `or` does NOT cover a listen address's `addr`, and assuming it did
          # was a live bug here. The submodule declares `addr` as `nullOr str`
          # with default null (sshd.nix:325-328), so the attribute always EXISTS:
          # `a.addr or ""` never fires, and a malformed entry reached
          # `null < "127.0.0.1"` — a throw, which is precisely the
          # trivial-builder stack trace the paragraph above refuses to emit. The
          # addresses are therefore collected, swept for null by a leg of their
          # own, and only then compared. `&&` is lazy in its right operand, and
          # BOTH guarded legs need that: the same malformed entry also makes
          # upstream's own render throw, because sshd.nix:901 interpolates
          # `addr` straight into a string ("cannot coerce null to a string",
          # measured), and the rendered-ListenAddress leg is the one thing here
          # that forces extraConfig.
          #
          # Ungated: an eval plus an echo, and the edits it guards are made ON the
          # Mac, so Linux-gating it would let `/eval` pass clean. Cost: one extra
          # raspberry module eval (~1 s, measured 2026-09-21), no aarch64-linux build.
          #
          # NOT COVERED: THIS CHECK CANNOT TELL YOU THE PI IS UP. It is EVAL, not
          # runtime — no `sshd -G`, no `iptables -S`, no TCP connect — and on
          # 2026-10-01 every leg was GREEN while the host was unreachable by every
          # route. A green build means "the config still declares the posture",
          # nothing more. Reachability is not checkable from a derivation (a network
          # probe would be cached and non-hermetic); what IS checked is that the
          # config still declares a SECOND ingress. Runtime health is a monitor's job.
          #
          # Three further CONFIG paths are known and deliberately ungated:
          #
          #   `networking.firewall.extraCommands` — the iptables backend's raw
          #     escape hatch (firewall-iptables.nix:235, option at :290). It is
          #     already NON-EMPTY on raspberry (the nat module contributes its own
          #     teardown preamble), so there is no empty-string baseline to
          #     assert, and a hand-written
          #     `ip46tables -A nixos-fw --dport 22 -j nixos-fw-accept` inside it
          #     is invisible to every leg above.
          #   `extraInputRules` — not a path on this host at all: it exists only
          #     in firewall-nftables.nix (:24-26, rendered at :179), and raspberry is
          #     on iptables. Flipping networking.nftables.enable moves the whole
          #     rule set to a renderer none of these legs read, so that flip needs
          #     new legs rather than an edit to these.
          #   the rest of sshd_config. A `Port` smuggled through extraConfig is
          #     harmless here — the binds are pinned and the allow-list is
          #     pinned — but nothing above reads, say, a `Match` block that
          #     relaxes one of the auth settings.
          #
          # It cannot see the MAC side either: "raspberry must never BUILD" stays
          # owned by .claude/hooks/pretooluse-bash-guard.js Rule 1d and deploy.nix's
          # `remoteBuild = false`. The build legs here are about the Pi growing
          # OUTBOUND build trust (buildMachines makes it a build CLIENT) and a stray
          # /etc/nix/machines, NOT about the Pi compiling: max-jobs is "auto", so a
          # cache miss still grinds the SD card (`max-jobs = 0` would mechanise
          # that; deliberately not asserted here). The Access application lives in
          # Cloudflare's API (infra/cloudflare/raspberry-tunnel.nix), invisible to
          # eval. And it says nothing about nixos, which shares core.nix.
          raspberry-security-posture =
            let
              pi = config.flake.nixosConfigurations.raspberry.config;
              fw = pi.networking.firewall or { };
              ssh = pi.services.openssh or { };
              sshSettings = ssh.settings or { };
              listen = ssh.listenAddresses or [ ];
              sshPorts = ssh.ports or [ ];
              # null, not [ ]: "the module vanished" must read as BROKEN, and the
              # legs below refuse to compare against it rather than throw.
              tcp = fw.allowedTCPPorts or null;
              tcpRanges = fw.allowedTCPPortRanges or null;
              trusted = fw.trustedInterfaces or null;
              # `allInterfaces`, not `interfaces`: it is the internal option the
              # backend actually iterates (firewall.nix:305-311), so a future
              # upstream route into those same loops surfaces here as a new key
              # rather than slipping past a read of the user-facing option. The
              # `default` pseudo-interface is the GLOBAL list under another name
              # (firewall.nix:308-311) and is covered by its own legs, so the
              # per-interface legs drop it and read what is genuinely `-i`-scoped.
              perIface = lib.filterAttrs (n: _: n != "default") (fw.allInterfaces or { });
              perIfaceEntries = lib.attrValues perIface;

              sortStrings = lib.sort (a: b: a < b);
              perIfaceKeys = sortStrings (lib.attrNames perIface);

              # The SECOND INGRESS half. `or null` so a deleted module reads as
              # broken here rather than throwing from inside the builder.
              lan = pi.local.lanRecovery or null;
              lanIfaces = if lan == null then null else sortStrings lan.interfaces;

              # The same two interface names, spelled independently TWICE more on
              # this host — the watchdog's wired interface and the supplicant
              # instances. Joining them here is what makes a rename loud: rename
              # the radio to wlp2s0 in one place and the LAN port silently never
              # opens there, which (like the watchdog paths above) only shows up
              # during an outage, the one moment nobody can debug it.
              namedIfaces = sortStrings (
                lib.unique (
                  lib.optional (
                    pi.local.uplinkWatchdog.wiredInterface or null != null
                  ) pi.local.uplinkWatchdog.wiredInterface
                  ++ lib.attrNames (pi.networking.supplicant or { })
                )
              );
              # mDNS is the LAN ingress's ENTRY POINT (`raspberry.local`), and it is
              # scoped to the wired interface alone: two interfaces on one LAN make
              # avahi lose a probe race against itself and rename the host for good
              # (measured 2026-10-17, avahi#117 — hosts/raspberry.nix). `or null` so a
              # vanished option reads as broken rather than throwing.
              avahi = pi.services.avahi or { };
              avahiIfaces = avahi.settings.server.allow-interfaces or null;
              wiredIface = pi.local.uplinkWatchdog.wiredInterface or null;
              addrs = map (a: a.addr or null) listen;
              addrsWellFormed = !(lib.elem null addrs);

              # Parse the MERGED extraConfig — upstream's generated block plus
              # whatever was appended after it — back into the addresses sshd
              # will bind. sshd reads keywords case-insensitively and accepts
              # `=` as a separator, hence the lowercase and the character class;
              # a leading `#` is not whitespace, so comments do not match.
              listenArg =
                l:
                let
                  m = builtins.match "[[:space:]]*listenaddress[[:space:]=]+([^[:space:]]+).*" (lib.toLower l);
                in
                if m == null then null else builtins.head m;
              renderedAddrs = lib.remove null (map listenArg (lib.splitString "\n" (ssh.extraConfig or "")));

              # The two WILDCARD families, mirroring the loopback pair core.nix
              # declares for every other host. They do not collide: sshd sets
              # IPV6_V6ONLY on every AF_INET6 listener (openssh sshd.c:851-853 via
              # misc.c:2044-2056, read at the source), so these are two disjoint
              # sockets rather than one dual-stack bind plus a duplicate.
              wildcard = [
                "0.0.0.0"
                "::"
              ];
              # The GLOBAL UDP lists. #718 added a per-interface leg that asserts UDP is
              # empty on each `-i`-scoped interface, which left the GLOBAL list — the
              # one that renders with NO interface match — unasserted on every
              # protocol but TCP. mDNS is why it is non-empty: avahi publishes
              # `raspberry.local`, which is the entry point the LAN ingress is reached by,
              # so 5353 is load-bearing and named rather than merely tolerated.
              udp = fw.allowedUDPPorts or null;
              udpRanges = fw.allowedUDPPortRanges or null;
              mdns = [ 5353 ];

              # A RADIO is not a port, so nothing above can see it. `hardware.bluetooth`
              # is the specific one worth pinning: enabling it powers the controller at
              # boot (`powerOnBoot` DEFAULTS TO TRUE) in the default `ControllerMode =
              # "dual"`, i.e. the dangerous direction is the default, and it changes the
              # host's attack surface without touching a single firewall option.
              bt = pi.hardware.bluetooth or { };
              btUnits = lib.filter (n: n == "bluetooth") (lib.attrNames (pi.systemd.services or { }));

              caddyOrigin = [ 80 ]; # hosts/raspberry.nix networking.firewall.allowedTCPPorts
            in
            mkHostContract {
              inherit pkgs;
              name = "raspberry-security-posture";
              subject = "raspberry: TWO declared ingresses, LAN-scoped sshd, no build trust";
              expect = [
                {
                  name = "the firewall is enabled at all";
                  ok = fw.enable or false;
                }
                {
                  name = "the GLOBAL TCP allow-list is EXACTLY the Caddy origin port — it has not grown";
                  ok = tcp == caddyOrigin;
                }
                {
                  name = "the GLOBAL TCP port-RANGE allow-list is empty — a range reaches the same accept rule";
                  ok = tcpRanges == [ ];
                }
                {
                  name = "trustedInterfaces is loopback alone — a trusted interface accepts EVERYTHING on it";
                  ok = trusted == [ "lo" ];
                }
                {
                  name = "no sshd port appears in the GLOBAL TCP allow-list — that renders with no interface match";
                  ok = tcp != null && sshPorts != [ ] && !(lib.any (p: lib.elem p tcp) sshPorts);
                }
                {
                  name = "services.openssh.openFirewall is false (upstream defaults it TRUE, and it writes the GLOBAL list)";
                  ok = !(ssh.openFirewall or true);
                }
                # ---- NOT TCP, AND NOT A PORT. Everything above reads TCP, so the
                # check stayed green against two whole classes of widening: a UDP
                # service added to the global list, and a RADIO, which has no port at
                # all. Same failure shape as the outage itself — a check that cannot
                # fail for the thing you are worried about.
                {
                  name = "the GLOBAL UDP allow-list is mDNS alone — 5353 is how raspberry.local resolves, nothing else belongs";
                  ok = udp == mdns;
                }
                {
                  name = "no GLOBAL UDP port RANGES — a range is the cheapest way to widen past the leg above";
                  ok = udpRanges == [ ];
                }
                {
                  name = "hardware.bluetooth is DISABLED — enabling it powers the controller at boot (powerOnBoot defaults TRUE)";
                  ok = !(bt.enable or false);
                }
                {
                  name = "no bluetooth unit reached the closure — the option above is the declared knob, this is the rendered result";
                  ok = btUnits == [ ];
                }
                # ---- the SECOND INGRESS. A build-time check cannot reach a running
                # host, so none of this proves the LAN path WORKS. What these
                # legs do is make its DELETION a build failure: the day someone
                # restores loopback-only sshd or drops the per-interface allow-list,
                # the single-point-of-failure comes back silently and green, which
                # is exactly how this check sat passing through a total outage on
                # 2026-10-01. Deleting a leg here to make a red build go away
                # recreates that.
                {
                  name = "local.lanRecovery is ENABLED — without it the tunnel is the SOLE ingress again";
                  ok = lan != null && (lan.enable or false);
                }
                {
                  name = "a per-interface TCP allow-list EXISTS — this is the LAN half of the second ingress";
                  ok = perIfaceKeys != [ ];
                }
                {
                  name = "the per-interface allow-list names EXACTLY the interfaces local.lanRecovery declares";
                  ok = lanIfaces != null && perIfaceKeys == lanIfaces;
                }
                {
                  name = "those interface names match the ones the watchdog and the supplicants independently spell";
                  ok = lanIfaces != null && lanIfaces == namedIfaces;
                }
                {
                  name = "avahi is ON and publishes on EXACTLY the wired interface — a second LAN interface makes it rename itself (avahi#117)";
                  ok = (avahi.enable or false) && wiredIface != null && avahiIfaces == [ wiredIface ];
                }
                {
                  name = "each LAN interface opens EXACTLY the sshd port, and nothing else on any protocol";
                  ok =
                    perIfaceEntries != [ ]
                    && sshPorts != [ ]
                    && lib.all (
                      e:
                      (e.allowedTCPPorts or null) == sshPorts
                      && (e.allowedTCPPortRanges or null) == [ ]
                      && (e.allowedUDPPorts or null) == [ ]
                      && (e.allowedUDPPortRanges or null) == [ ]
                    ) perIfaceEntries;
                }
                {
                  name = "listenAddresses is NON-EMPTY — an empty list is the WILDCARD bind";
                  ok = listen != [ ];
                }
                {
                  # No backticks in any leg name or advice line — see the note in
                  # secrets-sync below: they land inside a double-quoted echo in
                  # the builder, where bash runs them as command substitution and
                  # the quoted text silently DISAPPEARS from the message.
                  name = "every listen address carries a string addr — it defaults to null, which no sort can order";
                  ok = addrsWellFormed;
                }
                {
                  name = "sshd binds the wildcard EXPLICITLY, and BOTH families — the LAN half needs an off-loopback bind";
                  ok = addrsWellFormed && sortStrings addrs == wildcard;
                }
                {
                  name = "the RENDERED ListenAddress lines are that same wildcard pair — nothing smuggled through extraConfig";
                  ok = addrsWellFormed && sortStrings renderedAddrs == wildcard;
                }
                {
                  name = "no listen address carries an explicit port (it renders unbracketed)";
                  ok = lib.all (a: (a.port or null) == null) listen;
                }
                {
                  name = "sshd refuses passwords";
                  ok = !(sshSettings.PasswordAuthentication or true);
                }
                {
                  name = "sshd refuses keyboard-interactive";
                  ok = !(sshSettings.KbdInteractiveAuthentication or true);
                }
                {
                  name = "root may not log in over ssh";
                  ok = (sshSettings.PermitRootLogin or "yes") == "no";
                }
                {
                  name = "nix.distributedBuilds is off";
                  ok = !(pi.nix.distributedBuilds or true);
                }
                {
                  name = "nix.buildMachines is empty — it alone renders /etc/nix/machines";
                  ok = (pi.nix.buildMachines or null) == [ ];
                }
                {
                  name = "the rendered nix.settings.builders is null";
                  ok = (pi.nix.settings.builders or "missing") == null;
                }
              ];
              advice = [
                "modules/nixos/core.nix owns the sshd and firewall DEFAULTS;"
                "modules/nixos/lan-recovery.nix owns the LAN ingress that overrides them;"
                "hosts/raspberry.nix owns the one globally open port (Caddy's origin, 80)"
                "and the interface list the LAN ingress is scoped to."
                "raspberry has TWO ingresses on purpose. The tunnel connector dials"
                "localhost:22 and is the only INTERNET path and the only one"
                "Cloudflare Access gates; the LAN path answers on the named"
                "interfaces alone and does NOT traverse Access, so it is neither"
                "identity-gated nor logged there. That cost was accepted on"
                "2026-10-01, when a dead connector left no way in but a 40-minute"
                "physical reflash; the exposure analysis is in lan-recovery.nix."
                "So there are two opposite ways to break this host here. WIDENING:"
                "the GLOBAL list, a port RANGE or a trusted interface all reach the"
                "same iptables accept rule with no interface match, which is why"
                "each has its own leg. NARROWING: putting sshd back on loopback, or"
                "dropping the per-interface list, restores the single point of"
                "failure that cost the reflash. Fix the config; relax neither half."
                "The build legs keep this leaf host free of outbound build trust and"
                "of a stray /etc/nix/machines."
              ];
            };

          # ---- Every Grafana alert rule names its `area`, from the one allowed list ----
          #
          # The Fleet overview board's per-area tiles and its NEW/KNOWN counts select on the
          # `area` label (infra/grafana/areas.nix). A rule without one is invisible to every
          # tile, so the board reads quiet while it fires; a misspelt value lands in no tile
          # at all. Both legs read the RENDERED stack (flake.lib.terranixStackRenders, as
          # mcp-portal-posture does), not the domain files, so a rule added by any file or
          # helper is covered. Only uids are printed: rule names carry template braces.
          #
          # The same render also proves every mailing rule links a board (helpers.nix
          # boardLink): a hand-built rule that forgets it mails with no way to the board, and
          # a career rule pointed at fleet-overview would put career back on it (D3).
          #
          # NOT COVERED: whether the area is the RIGHT one for the rule, and whether a live
          # rule made by hand in Grafana carries one (it is outside the render).
          grafana-rule-areas =
            let
              res =
                (config.flake.lib.terranixStackRenders pkgs.stdenv.hostPlatform.system).grafana.config.resource;
              allowed = map (a: a.name) (import ../../infra/grafana/areas.nix);
              rules = lib.concatMap (g: g.rule) (lib.attrValues (res.grafana_rule_group or { }));
              missing = map (r: r.uid) (lib.filter (r: !(r.labels ? area)) rules);
              unknown = map (r: r.uid) (
                lib.filter (r: (r.labels ? area) && !(lib.elem r.labels.area allowed)) rules
              );
              # The canary never mails (an always-on mute timing), so it alone links nowhere.
              unlinked = map (r: r.uid) (
                lib.filter (
                  r:
                  (r.labels.area or null) != "canary"
                  && !((r.annotations or { }) ? __dashboardUid__ && (r.annotations or { }) ? __panelId__)
                ) rules
              );
              careerOnBoard = map (r: r.uid) (
                lib.filter (
                  r:
                  (r.labels.area or null) == "career" && (r.annotations.__dashboardUid__ or null) == "fleet-overview"
                ) rules
              );
            in
            mkHostContract {
              inherit pkgs;
              name = "grafana-rule-areas";
              subject = "grafana: every alert rule carries an area label from infra/grafana/areas.nix";
              expect = [
                {
                  name = "the render holds rules at all (${toString (lib.length rules)} found)";
                  ok = rules != [ ];
                }
                {
                  name = "every rule has an area label; missing on: ${lib.concatStringsSep ", " missing}";
                  ok = missing == [ ];
                }
                {
                  name = "every area is one of ${lib.concatStringsSep "|" allowed}; unknown on: ${lib.concatStringsSep ", " unknown}";
                  ok = unknown == [ ];
                }
                {
                  name = "every mailing rule sets __dashboardUid__ and __panelId__; missing on: ${lib.concatStringsSep ", " unlinked}";
                  ok = unlinked == [ ];
                }
                {
                  name = "no career rule links the Fleet overview; linked: ${lib.concatStringsSep ", " careerOnBoard}";
                  ok = careerOnBoard == [ ];
                }
              ];
              advice = [
                "Add area = <one of infra/grafana/areas.nix> to the rule's labels, or add the"
                "new area to areas.nix (it then gets its own tile on the Fleet overview board)."
                "A rule built without mkRule merges h.boardLink into its annotations."
              ];
            };

          # ---- The Workspace MCP portal's security posture, read off the RENDER --------
          #
          # The Workspace connectors reach Google through ONE Cloudflare MCP portal
          # (infra/cloudflare/mcp-portals.nix + workspace-mcp-apps.nix, stack cf-mcp-portals,
          # since 2026-11-14): every server attached with its tools OFF unless listed, each
          # user's own Google grant, an email-allowlisted Access app in front, and a DCR
          # callback list naming the MCP clients that may register. Every one of those is a
          # line someone can delete with a green plan, so each is a leg here, and the legs
          # read the RENDERED stack (`.config` of flake.lib.terranixStackRenders, the attrset
          # terranix serialises), not the apps file. Reading the apps file back at itself is
          # the failure mcp-launcher-parity's header records: a check that compares Nix with
          # itself cannot go red. trivy cannot do this: it reads no nested block from tf.json
          # (trivy-terranix's header has the measurement).
          #
          # The OAuth config reaches tofu only as the HCL string inside each server's
          # `auth_credentials` (a jsonencode, because the client id is a variable). Its
          # literals are plain text there, so the scope and endpoint legs EXTRACT them with a
          # regex and fail closed when it no longer matches — a reshaped string must turn
          # this red, never skip the leg.
          #
          # The guardrail leg pins modules/home/claude-guardrails.nix's ask rules for outward
          # connector verbs and high-impact phone tools. It is a deliberate SECOND COPY of
          # that list, like claude-managed-settings' deny floor: deriving the expectation from
          # the list it checks would pass on an emptied list.
          #
          # THE WRITE LEG (operator decision 2026-11-19, ALL, GUARDED): the portal may enable
          # an outward, destructive or edit tool only when BOTH guards name it: an ask
          # rule in claude-guardrails that matches its real connector name (the floor that
          # prompts under bypass), and the pinned kattakath-workspace plugin's write guard,
          # read from its generated references/guarded.json. Which tools NEED a guard is
          # decided HERE (outwardVerbs + editVerbs, on the bare upstream name), never from
          # guarded.json: deriving it from the plugin would pass an unguarded new tool. The
          # scope leg forbids only what no enabled tool needs (send, settings, full
          # Drive/Calendar/Chat, Keep).
          #
          # NOT COVERED: anything live — a dashboard edit, a server's one-time admin
          # authorization, a Google token minted before a scope was narrowed. The daily
          # mcp-portal-probe workflow covers the unauthenticated surface.
          #
          # NEGATIVE CONTROLS, 2026-11-14 — each turned exactly its leg RED and was reverted:
          # `default_disabled = false` in mcp-portals.nix (the attachment leg, naming all 8
          # servers); `https://*` and `http://evil.example.com/cb` added to allowed_uris
          # (the DCR leg, naming both).
          mcp-portal-posture =
            let
              stack = (config.flake.lib.terranixStackRenders pkgs.stdenv.hostPlatform.system).cf-mcp-portals;
              res = stack.config.resource or { };
              mcpApps = import ../../infra/cloudflare/workspace-mcp-apps.nix;
              portalHost = "${mcpApps.portalLabel}.${domainName}";

              portals = lib.attrValues (res.cloudflare_zero_trust_access_ai_controls_mcp_portal or { });
              servers = res.cloudflare_zero_trust_access_ai_controls_mcp_server or { };
              attached = lib.concatMap (p: p.servers or [ ]) portals;
              attachedIds = lib.sort lib.lessThan (map (s: s.server_id or "") attached);
              serverIds = lib.sort lib.lessThan (map (n: "${serverRef}${n}.id}") (lib.attrNames servers));
              # A `public` app (public data, no secret; operator 2026-11-19) is the ONE class
              # reached with no upstream credential and no per-user grant. Every other server
              # stays Google OAuth with on_behalf, as the 2026-11-14 audit decided.
              publicApps = lib.attrNames (lib.filterAttrs (_: a: a.public or false) mcpApps.apps);
              isPublic = n: lib.elem n publicApps;
              oauthServers = lib.filterAttrs (n: _: !(isPublic n)) servers;
              badPublic = lib.attrNames (
                lib.filterAttrs (
                  n: s:
                  isPublic n
                  && (
                    (s.auth_type or null) != "unauthenticated"
                    || s ? auth_credentials
                    || s ? client_secret
                    || builtins.match "https://[a-z0-9-]+\\.[a-z0-9-]+\\.run\\.app/mcp" (s.hostname or "") == null
                    || !(mcpApps.apps.${n} ? selfHosted)
                  )
                  || !(isPublic n) && (s.auth_type or null) != "oauth"
                ) servers
              );
              badAttach = lib.filter (
                s: (s.default_disabled or null) != true || (s.on_behalf or null) != !(isPublic (appOf s))
              ) attached;
              # A server id is an HCL reference to `<server>.<app>.id`; name the app, since
              # a dollar-brace inside a leg name is a bash substitution in mkHostContract's echo.
              serverRef = "\${cloudflare_zero_trust_access_ai_controls_mcp_server.";
              appOf = s: lib.removeSuffix ".id}" (lib.removePrefix serverRef (s.server_id or "?"));

              # ---- the Access apps in front of the portal and each server ----
              accessApps = res.cloudflare_zero_trust_access_application or { };
              portalApps = lib.filter (a: (a.type or "") == "mcp_portal") (lib.attrValues accessApps);
              unguarded = lib.attrNames (lib.filterAttrs (_: a: (a.policies or [ ]) == [ ]) accessApps);
              # The access policy admits exactly the Workspace domain: one include, an
              # email_domain equal to domainName. Never `everyone`, never another domain.
              allowPolicy = res.cloudflare_zero_trust_access_policy.allowed or { };
              allowInclude = allowPolicy.include or [ ];

              # ---- DCR: who may register as an MCP client ----
              dcr = map (a: a.oauth_configuration.dynamic_client_registration or { }) portalApps;
              uris = lib.concatMap (d: d.allowed_uris or [ ]) dcr;
              # https with a literal host (a `*` only in the path), or an exact custom scheme.
              uriOk =
                u:
                builtins.match "https://[a-z0-9.-]+(/[^*]*(\\*)?)?" u != null
                || (builtins.match "[a-z][a-z0-9+.-]*://[^*]+" u != null && !(lib.hasPrefix "http" u));
              badUris = lib.filter (u: !(uriOk u)) uris;

              # ---- the Google OAuth literals inside each server's auth_credentials ----
              grab =
                k: s:
                let
                  m = builtins.match ".*${k} = \"([^\"]*)\".*" (s.auth_credentials or "");
                in
                if m == null then null else builtins.head m;
              authEndpoints = lib.mapAttrsToList (_: grab "authorization_endpoint") oauthServers;
              googleAuth = "https://accounts.google.com/o/oauth2/v2/auth?";
              badEndpoints = lib.filter (
                e: e == null || !(lib.hasPrefix googleAuth e) || !(lib.hasInfix "access_type=offline" e)
              ) authEndpoints;
              scopeStrings = lib.mapAttrsToList (_: grab "scope") oauthServers;
              scopes = lib.concatMap (s: lib.filter (w: w != "") (lib.splitString " " s)) (
                lib.filter (s: s != null) scopeStrings
              );
              auth = "https://www.googleapis.com/auth/";
              # Scopes no enabled tool needs (2026-11-19): each is wider than the narrowest
              # one its tools accept (workspace-mcp-apps.nix cites the per-tool pages).
              # Sending, mail settings, full Drive/Calendar/Chat, and Keep stay out.
              forbiddenScopes = [
                "https://mail.google.com/"
                "${auth}gmail.send"
                "${auth}gmail.send.self"
                "${auth}calendar"
                "${auth}calendar.acls"
                "${auth}drive"
                "${auth}chat.messages"
                "${auth}chat.memberships"
                "${auth}chat.spaces"
                "${auth}chat.delete"
                "${auth}keep"
              ];
              # Whole strings, never substrings: `calendar` is a prefix of the allowed
              # `calendar.events.readonly`. The one family matched by prefix is
              # gmail.settings.*, every member of which can forward mail out.
              badScopes = lib.filter (
                s: lib.elem s forbiddenScopes || lib.hasPrefix "${auth}gmail.settings." s
              ) scopes;
              badUpstreams = lib.attrNames (
                lib.filterAttrs (
                  _: s:
                  # Google's own servers, or a self-hosted one on Cloud Run (operator's
                  # pick 2026-11-18: any run.app host, for the Tasks server).
                  builtins.match
                    "https://([a-z0-9-]+\\.googleapis\\.com/mcp(/v1)?|[a-z0-9-]+\\.[a-z0-9-]+\\.run\\.app/mcp)"
                    (s.hostname or "") == null
                  || (s.client_secret or "") != "\${var.google_oauth_client_secret}"
                ) oauthServers
              );

              # ---- the live probe probes what the render serves ----
              probe = builtins.readFile ../../.github/workflows/mcp-portal-probe.yml;
              probeVar =
                k:
                let
                  m = builtins.match ".*\n      ${k}: ([^\n]*)\n.*" probe;
                in
                if m == null then null else builtins.head m;

              # ---- the local floor: claude-guardrails' ask rules ----
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              ask = hm.programs.claude-code.settings.permissions.ask or [ ];
              # ---- the cloud floor: a cloud session reads the repo's settings, never ~/.claude ----
              # So every server the user scope denies must be denied in .claude/settings.json too;
              # otherwise an unsigned or write-enabled plugin server runs in cloud sessions
              # (measured 2026-11-14: aws-core, aws-serverless and desktop-commander all did).
              serverNames = l: map (d: d.serverName or "") l;
              userDenied = serverNames (hm.programs.claude-code.settings.deniedMcpServers or [ ]);
              repoDenied = serverNames (
                (builtins.fromJSON (builtins.readFile ../../.claude/settings.json)).deniedMcpServers or [ ]
              );
              cloudMissingDeny = lib.filter (n: !(lib.elem n repoDenied)) userDenied;
              outwardVerbs = [
                "send_message"
                "send_email"
                "forward"
                "reply"
                "share_file"
                "download_gmail_attachment"
                "create_event"
                "update_event"
                "delete_event"
                "respond_to_event"
                "update_doc"
                "update_presentation"
                "update_values"
                "update_formulas"
                "append_values"
                "copy_sheet_to_another_spreadsheet"
                "update_file"
                "trash_*"
                "delete_*"
                "mark_*_spam"
                # Google Home (portal trial 2026-11-14): its only scope also controls devices.
                "run_home_actions"
                "save_automation"
                "submit_feedback"
              ];
              phoneTools = map (t: "mcp__plugin_android-phone_mobile-mcp__mobile_${t}") [
                "install_app"
                "uninstall_app"
                "clear_app_data"
                "clipboard"
                "open_url"
                "launch_app"
              ];
              # Full app-prefixed names no bare verb reaches (claude-guardrails.nix, 2026-12-04).
              fullNameAsks = map (t: "mcp__*__${t}") [
                "slack_send_message"
                "slack_schedule_message"
                "slack_create_canvas"
                "delete"
              ];
              # Relaxed on purpose 2026-12-22: exempt from the ask leg only; the write leg
              # (guarded.json) below still covers them.
              relaxed = import ../_lib/connector-ask-relaxed.nix;
              missingAsk = lib.filter (r: !(lib.elem r ask)) (
                map (v: "mcp__*__${v}") (lib.subtractLists relaxed.verbs outwardVerbs) ++ phoneTools ++ fullNameAsks
              );
              # ---- the write leg: every enabled outward/edit tool carries BOTH guards ----
              # Edits that no outward verb names but that change or hide the user's data.
              editVerbs = [
                "unlabel_*"
                "update_message_labels"
                "apply_sensitive_*"
                "mark_as_*"
                "update_notification_settings"
                "update_spreadsheet"
                "insert_dimension"
              ];
              globRe = g: lib.replaceStrings [ "*" ] [ "[a-z_]*" ] g;
              enabledByApp = lib.concatMap (
                s:
                map (t: {
                  app = appOf s;
                  tool = t.name;
                }) (lib.filter (t: t.enabled or false) (s.updated_tools or [ ]))
              ) attached;
              enabledTools = map (x: x.tool) enabledByApp;
              needGuard = map (x: "${x.app}_${x.tool}") (
                lib.filter (
                  x: lib.any (v: builtins.match (globRe v) x.tool != null) (outwardVerbs ++ editVerbs)
                ) enabledByApp
              );
              # An ask rule's `*` read as "any characters", matched against the name
              # claude.ai's connector really gives the tool. That is the PERMISSIVE reading,
              # so a stricter matcher could miss a rule this passes; the guardrails use full
              # `mcp__*__<app>_<tool>` names, which match under either reading.
              connectorName = n: "mcp__claude_ai_Kattakath_Workspace__${n}";
              askMatches =
                n:
                lib.any (r: builtins.match (lib.replaceStrings [ "*" ] [ ".*" ] r) (connectorName n) != null) (
                  lib.filter (lib.hasPrefix "mcp__") ask
                );
              noAsk = lib.filter (n: !(askMatches n) && !(lib.elem n relaxed.tools)) needGuard;
              guardedFile = "${inputs.kattakath-skills}/plugins/kattakath-workspace/skills/kattakath-workspace/references/guarded.json";
              # Fail closed: a missing file, or one without a `tools` list, guards nothing.
              guarded =
                if builtins.pathExists guardedFile then
                  (builtins.fromJSON (builtins.readFile guardedFile)).tools or [ ]
                else
                  [ ];
              noHook = lib.filter (n: !(lib.elem n guarded)) needGuard;
            in
            mkHostContract {
              inherit pkgs;
              name = "mcp-portal-posture";
              subject = "workspace MCP portal: tools off unless listed, per-user grants, gated apps, listed DCR clients";
              expect = [
                {
                  name = "ONE portal, at ${portalHost}, attaching every declared server exactly once";
                  ok =
                    lib.length portals == 1
                    && ((lib.head portals).hostname or null) == portalHost
                    && serverIds != [ ]
                    && attachedIds == serverIds;
                }
                {
                  name = "every attached server has default_disabled = true, and on_behalf = true unless its app is public (broken: ${toString (map appOf badAttach)})";
                  ok = attached != [ ] && badAttach == [ ];
                }
                {
                  name = "only a `public` self-hosted app is unauthenticated: run.app /mcp, no credential, no secret; every other server is oauth (broken: ${toString badPublic})";
                  ok = badPublic == [ ];
                }
                {
                  name = "every enabled outward/destructive/edit tool has an ask rule matching its connector name (missing: ${toString noAsk})";
                  ok = enabledTools != [ ] && needGuard != [ ] && noAsk == [ ];
                }
                {
                  name = "every enabled outward/destructive/edit tool is in the pinned write guard's guarded.json (missing: ${toString noHook})";
                  ok = guarded != [ ] && noHook == [ ];
                }
                {
                  name = "one mcp_portal Access app, and EVERY Access app has a policy (none: ${toString unguarded})";
                  ok = lib.length portalApps == 1 && unguarded == [ ];
                }
                {
                  name = "the allow policy admits exactly the Workspace domain (one email_domain include = ${domainName}), never everyone";
                  ok =
                    (allowPolicy.decision or null) == "allow"
                    && allowInclude == [ { email_domain.domain = domainName; } ];
                }
                {
                  name = "every DCR callback is https on a literal host or an exact custom scheme (bad: ${toString badUris})";
                  ok = uris != [ ] && badUris == [ ];
                }
                {
                  name = "every oauth server authorizes at Google with access_type=offline (unmatched or wrong: ${toString (lib.length badEndpoints)})";
                  ok = authEndpoints != [ ] && badEndpoints == [ ];
                }
                {
                  name = "every server's scope literal parses, and none is a send, mail-settings or full Drive/Calendar/Chat/Keep scope (found: ${toString badScopes})";
                  ok = scopeStrings != [ ] && !(lib.elem null scopeStrings) && badScopes == [ ];
                }
                {
                  name = "every server's upstream is a googleapis.com or run.app MCP endpoint and its secret is the variable (broken: ${toString badUpstreams})";
                  ok = badUpstreams == [ ];
                }
                {
                  name = "mcp-portal-probe.yml probes exactly the portal host this stack serves";
                  ok = "${toString (probeVar "PORTAL")}.${toString (probeVar "ZONE")}" == portalHost;
                }
                {
                  name = "the guardrails ASK before every outward connector verb and high-impact phone tool (missing: ${toString missingAsk})";
                  ok = missingAsk == [ ];
                }
                {
                  name = "the repo's .claude/settings.json denies every MCP server the user scope denies, so cloud sessions inherit the deny list (missing: ${toString cloudMissingDeny})";
                  ok = cloudMissingDeny == [ ];
                }
              ];
              advice = [
                "infra/cloudflare/workspace-mcp-apps.nix owns each app's tools and scopes;"
                "infra/cloudflare/mcp-portals.nix renders the servers, the portal and its Access apps;"
                "modules/home/claude-guardrails.nix owns the local ask rules."
                "Each leg is a decision of the 2026-11-14 security audit or the 2026-11-19 ALL, GUARDED"
                "decision. A red write leg: add the tool's ask rule in claude-guardrails AND a write-guard"
                "rule in kattakath/skills, then bump the kattakath-skills pin. To WIDEN a leg on purpose,"
                "change this check in the same commit and say why in its header — a red leg"
                "deleted to make the build pass is the silent widening this check exists for."
              ];
            };

          # ---- The rules file and the ciphertexts beside it, joined by a human -
          #
          # `secrets/secrets.nix` is consumed by exactly ONE thing — the `agenix`
          # CLI — and is never imported into a host config, so nothing in this
          # flake has ever forced it to agree with the directory it describes.
          # Its top-level keys ARE the filenames, the .age files sit next to it,
          # and the join between the two lists is performed by eye.
          #
          # Both directions fail silently, and differently:
          #
          #   on disk, undeclared : `agenix -r` — the re-key you run after
          #     changing recipients — iterates the RULES, not the directory. A
          #     ciphertext the rules do not name is skipped, so it keeps its old
          #     recipient set while its siblings move to the new one. Nothing says
          #     so until a host cannot decrypt it at activation.
          #   declared, absent    : `agenix -e <name>` CREATES a missing file
          #     rather than complaining, so a typo'd key here reads as "that
          #     secret was never set up" instead of "you have been editing a file
          #     the fleet does not read".
          #
          # The fleet's concrete exposure: a ciphertext dropped from the rules keeps
          # its old recipients through every re-key, and nobody looks at it until
          # the host cannot decrypt it at activation (for the GitHub App key, until
          # CI stops registering runners).
          #
          # NOT COVERED here: this compares NAMES. Whether each ciphertext really
          # names the `macos` host key is `secrets-host-stanza` below (it reads the
          # cleartext header).
          #
          # Ungated: it is a readDir plus two list comparisons, identical and
          # cheap on both systems, and the rules file is not platform-specific.
          secrets-sync =
            let
              onDisk = lib.attrNames (
                lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".age" n) (builtins.readDir ../../secrets)
              );
              declared = lib.attrNames (import ../../secrets/secrets.nix);
              unlisted = lib.subtractLists declared onDisk;
              absent = lib.subtractLists onDisk declared;
              # No backticks in any of these strings: they land inside a
              # double-quoted `echo` in the builder, where bash runs them as
              # command substitution and the quoted tool name silently
              # DISAPPEARS from the message (measured while proving this check
              # can fail). Quote command names with '' instead.
              problems =
                map (
                  f: "secrets/${f} is COMMITTED but secrets.nix does not declare it — 'agenix -r' will skip it"
                ) unlisted
                ++ map (f: "secrets.nix DECLARES ${f}, but no such ciphertext exists under secrets/") absent;
            in
            pkgs.runCommand "secrets-sync" { } (
              if problems == [ ] then
                ''
                  echo "secrets/: ${toString (lib.length onDisk)} .age files on disk, and secrets.nix declares exactly those ${toString (lib.length declared)}" > "$out"
                ''
              else
                ''
                  echo "secrets-sync: secrets/secrets.nix and secrets/ disagree." >&2
                  ${lib.concatStringsSep "\n" (map (p: ''echo "  ✘ ${p}" >&2'') problems)}
                  echo "" >&2
                  echo "The rules file is the ONLY index agenix has: a file it does not name is" >&2
                  echo "never re-keyed, and a name with no file is silently created on first edit." >&2
                  exit 1
                ''
            );

          # ---- Every ciphertext's header names the `macos` host key ------------
          #
          # secrets-sync above compares NAMES. This one reads what each committed
          # .age file actually says about its recipients, without any private key:
          # an age v1 header is cleartext, one stanza per recipient, ending at the
          # line that starts with three dashes. For an ssh-ed25519 recipient the
          # stanza is "-> ssh-ed25519 TAG SHARE", and TAG is the first 4 bytes of
          # SHA-256 over the key's SSH wire encoding, raw-std base64 (filippo.io/age,
          # agessh/agessh.go, sshFingerprint: sha256.Sum256(pk.Marshal()) and
          # format.EncodeToString(h[:4])). The tag below is DERIVED from
          # secrets/macos-host-key.nix, never pinned, so a host-key rotation moves
          # it too.
          #
          # What it catches: a file encrypted without the host key (an `age -R`
          # with the wrong recipients file, an `agenix -e` against stale rules, a
          # rule edit with no `agenix -r`). Activation would then fail to decrypt it
          # at the next switch, far from the cause. It also fails when a file's
          # RULE lacks the host key, so dropping `macos` from secrets.nix cannot
          # make the header test vacuous.
          #
          # NOT COVERED: the operator stanzas (X25519 carries no tag, and the
          # YubiKey stanza is the plugin's format), and whether the header MAC is
          # valid. Reading only up to the dash line keeps the binary payload out.
          #
          # Ungated: plain coreutils, identical on both systems.
          secrets-host-stanza =
            let
              rules = import ../../secrets/secrets.nix;
              macosKey = import ../../secrets/macos-host-key.nix;
              keyBlob = builtins.elemAt (lib.splitString " " macosKey) 1;
              files = lib.attrNames (
                lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".age" n) (builtins.readDir ../../secrets)
              );
              ruleLacksHost = lib.filter (f: !(lib.elem macosKey (rules.${f}.publicKeys or [ ]))) files;
            in
            pkgs.runCommand "secrets-host-stanza" { } ''
              set -eu
              tag=$(printf '%s' '${keyBlob}' | base64 -d | sha256sum | cut -c1-8 | tr a-f A-F | basenc --base16 -d | base64 | tr -d '=')
              if [ "''${#tag}" -ne 6 ]; then
                echo "secrets-host-stanza: derived tag has the wrong length (''${#tag}), refusing to judge" >&2
                exit 1
              fi
              bad=0
              if [ ${toString (lib.length files)} -eq 0 ]; then
                echo "secrets-host-stanza: no .age file under secrets/, nothing to prove" >&2
                exit 1
              fi
              ${lib.concatMapStrings (f: ''
                echo "  ✘ secrets.nix gives ${f} no macos host-key recipient" >&2
                bad=1
              '') ruleLacksHost}
              ${lib.concatMapStrings (f: ''
                hdr=$(LC_ALL=C sed -n '1,/^---/p' ${../../secrets + "/${f}"})
                if [ "$(printf '%s\n' "$hdr" | head -n1)" != "age-encryption.org/v1" ]; then
                  echo "  ✘ secrets/${f} does not start with a binary age v1 header" >&2
                  bad=1
                elif ! printf '%s\n' "$hdr" | grep -q -e "^-> ssh-ed25519 $tag "; then
                  echo "  ✘ secrets/${f} has no ssh-ed25519 stanza with tag $tag (the macos host key)" >&2
                  bad=1
                fi
              '') files}
              if [ "$bad" -ne 0 ]; then
                echo "" >&2
                echo "Activation decrypts every secret with the macos host key. A file above would" >&2
                echo "fail at the next switch. Re-key with AGENIX_RULES=secrets/secrets.nix agenix -r" >&2
                echo "(docs/secrets-and-keychain.md), or re-encrypt the gh-app pair with age -R." >&2
                exit 1
              fi
              echo "secrets/: all ${toString (lib.length files)} .age headers carry the macos host-key stanza (tag $tag)" > "$out"
            '';

          # THERE IS NO `flake-inputs-follows` CHECK, and that is a finding, not
          # an omission. The job — prove the hand-maintained `follows` graph in
          # flake.lock is deduped — is owned upstream by `nix-auto-follow`
          # (--check mode), but the PINNED nixpkgs does not package it (measured
          # 2026-09-21: absent from legacyPackages on both systems). Vendoring it,
          # fetching it at eval time, or hand-rolling a lock-graph walker are all
          # worse than not having it. Add the check the day nixpkgs packages the
          # tool; until then a `follows` edit is shape-only (`nix flake lock`).
          #
          # A naive dedupe checker would be WRONG here anyway:
          # `flake-parts` is a direct input whose `nixpkgs-lib` cannot be
          # `follows = ""` (that REBINDS to this flake rather than removing), so
          # any adopted tool must be shown to tolerate that case before it gates
          # anything.

          # ---- the workflow YAML is linted by actionlint --------------------------
          # Nothing else covers `.github/workflows/*.yml`: treefmt-nix's actionlint is
          # `brokenPlatforms = darwin` and lints file-by-file, without the project root
          # caller→callee checks need. A broken workflow once made the REQUIRED gate
          # report green over a failing eval.
          #
          # `-shellcheck` is the point: the real bugs live inside `run:` blocks, which
          # YAML linting cannot see. A flake CHECK, not a third-party action: the CLI
          # comes from the pinned nixpkgs and runs locally too.
          #
          # The SC2086 findings are disabled INLINE with their reason rather than fixed
          # or globally ignored: each relies on word-splitting deliberately (e.g. printf reusing
          # its format per word; `printf | wc -l` counting attrs), so quoting would be
          # the regression.
          actionlint =
            pkgs.runCommand "actionlint"
              {
                nativeBuildInputs = [
                  pkgs.actionlint
                  pkgs.shellcheck
                ];
              }
              ''
                # A PROJECT, not a bare store copy of workflows/: actionlint resolves a
                # local `uses: ./.github/workflows/<x>.yml` against the project root it
                # finds by walking up to a `.git`. From the store copy alone it found
                # none and SKIPPED caller->callee validation silently — measured
                # 2026-10-18: an undefined input passed to nix-ci-impl.yml exited 0 from
                # the bare copy, and failed `[workflow-call]` once an empty `.git`
                # marker sat above `.github/workflows`. The WHOLE `.github` tree is
                # copied, not just workflows/: with only workflows/ present, a bad input
                # to the local composite action `uses: ./.github/actions/nix-setup` also
                # exited 0, and failed `[action]` once `.github/actions` sat beside it
                # (actionlint 1.7.12). (Store names cannot start with `.`, hence the
                # renamed `builtins.path` and the copy.)
                mkdir -p proj/.git
                cp -r ${
                  builtins.path {
                    path = ../../.github;
                    name = "dot-github";
                  }
                } proj/.github
                cd proj/.github/workflows
                # actionlint resolves `shellcheck` from PATH; nativeBuildInputs puts it there.
                if ! actionlint -shellcheck=shellcheck ./*.yml; then
                  echo "" >&2
                  echo "actionlint: fix the findings above, or add an inline" >&2
                  echo "\`# shellcheck disable=SCxxxx\` WITH A ONE-LINE REASON next to the" >&2
                  echo "line it covers. Do not add a blanket ignore — these files hold the" >&2
                  echo "required \`gate\`, and two silent-green bugs have already shipped" >&2
                  echo "in them." >&2
                  exit 1
                fi
                echo "actionlint: $(ls ./*.yml | wc -l | tr -d " ") workflow files clean (with shellcheck)"
                touch "$out"
              '';

          # ---- zizmor: the SECURITY lint actionlint is not ----------------------------
          #
          # actionlint proves a workflow is well-formed; zizmor asks whether it is SAFE:
          # template injection, over-broad tokens, dangerous triggers, unpinned actions.
          # Same lane as actionlint — the CLI from the pinned nixpkgs (zizmor 1.31.0), run
          # as a check, not as a third-party action.
          #
          # Accepted findings live in the repo-root zizmor.yml with a reason each, per
          # FILE and never per line.
          #
          # NOT COVERED: zizmor's ONLINE audits (impostor-commit, known-vulnerable-actions,
          # ref-confusion, stale-action-refs). They need the GitHub API; the sandbox has no
          # network, so `--offline` drops them. Pinning every action by SHA (already true)
          # is what stands in for them.
          #
          # COVERAGE IS ASSERTED, not assumed: zizmor exits 0 when it audits NOTHING.
          # Measured 2026-11-14: given `..` from inside .github/workflows it reported 0
          # findings over a tree that had 28. So the check counts the inputs zizmor says it
          # completed and requires every workflow file among them.
          #
          # NEGATIVE CONTROL (2026-11-14): a seeded workflow with an issue title expanded
          # inside `run:` turned this check RED (template-injection, high); the seed was
          # then deleted.
          zizmor =
            pkgs.runCommand "zizmor"
              {
                nativeBuildInputs = [ pkgs.zizmor ];
                # A PROJECT root, like actionlint above, so the reported paths read
                # `.github/workflows/<x>.yml` (what zizmor.yml's ignores match).
                github = builtins.path {
                  path = ../../.github;
                  name = "dot-github";
                };
                config = ../../zizmor.yml;
              }
              ''
                mkdir proj && cp -r "$github" proj/.github && chmod -R u+w proj && cd proj
                export HOME="$TMPDIR" XDG_CACHE_HOME="$TMPDIR/cache"
                status=0
                zizmor --offline --no-progress --color never --show-audit-urls never \
                  --render-links never --config "$config" .github > ../report.txt 2> ../log.txt || status=$?
                expected=$(ls .github/workflows/*.yml | wc -l)
                audited=$(grep -c 'completed \.github/workflows/.*\.yml$' ../log.txt || true)
                if [ "$audited" -ne "$expected" ]; then
                  cat ../log.txt >&2
                  echo "zizmor: audited $audited of $expected workflow files — a scan that skips files is not a gate." >&2
                  exit 1
                fi
                if [ "$status" -ne 0 ]; then
                  cat ../report.txt >&2
                  echo "" >&2
                  echo "zizmor: fix the findings above. An accepted one goes in the repo-root" >&2
                  echo "zizmor.yml, per FILE, with a one-line reason; never per line, which rots." >&2
                  exit 1
                fi
                echo "zizmor: $audited workflow files clean ($(tail -1 ../report.txt))" > "$out"
              '';

          # ---- trivy over EVERY rendered terranix stack -------------------------------
          #
          # `trivy config` (pinned nixpkgs, 0.76.0) over each stack's config.tf.json,
          # rendered exactly as its *-plan wrapper renders it (flake.lib.terranixStackRenders,
          # which throws if a stack in modules/_lib/terranix-stacks.nix has no renderer).
          # No credentials: a render is pure Nix. HERMETIC: `--skip-check-update` makes
          # trivy fall back to the checks bundle compiled into the binary (its log says
          # "Falling back to embedded checks" at ERROR level — expected, not a failure), so
          # the rules are whatever 0.76.0 shipped and move only with a nixpkgs bump.
          #
          # Accepted findings live in the repo-root .trivyignore.yaml, each scoped to its stack.
          #
          # THE BLIND SPOT, measured 2026-11-14 and the reason this is not the MCP portal's
          # posture check: trivy reads NO NESTED BLOCK from Terraform JSON. A world-open
          # firewall (`allow` block) gave 0 findings as tf.json and 3 as the same HCL; a
          # bucket with `versioning.enabled = true` still fired "versioning disabled". It
          # reads top-level attributes correctly (an `allUsers` member, a bucket without
          # uniform access). So: false NEGATIVES on anything nested, false POSITIVES on
          # nested-block checks. The portal's server list, DCR callbacks and OAuth scopes
          # live in nested and string values, so `mcp-portal-posture` asserts them in Nix. Rejected alternatives: checkov 3.3.26 (its closure pulls
          # python3.14-ecdsa, marked INSECURE in the pin — a scanner that needs an
          # insecure-package exemption), json2hcl 0.2.0 (emits HCL1 `"allow" = { }`, an
          # attribute, not a block — JSON alone cannot say which is which without the
          # provider schema), and trivy's plan-JSON scanner (a plan needs credentials).
          #
          # THE SCANNER MUST STILL SEE: a canary stack with a public bucket (`allUsers`)
          # is scanned with no ignore file and must report GCP-0001, and every stack must
          # appear as a scanned target. Without both, an emptied bundle or a skipped
          # directory reads as clean.
          #
          # NEGATIVE CONTROL (2026-11-14): adding a bucket IAM member `allUsers` on the
          # state bucket in infra/gcp/foundation.nix turned this check RED (GCP-0001);
          # reverted.
          trivy-terranix =
            let
              renders = config.flake.lib.terranixStackRenders pkgs.stdenv.hostPlatform.system;
              canary = pkgs.writeText "canary.tf.json" (
                # The member must REFERENCE a declared bucket, as the real stacks do:
                # with a bare bucket name trivy links it to nothing and reports nothing.
                builtins.toJSON {
                  resource.google_storage_bucket.canary = {
                    name = "canary";
                    location = "US";
                    uniform_bucket_level_access = true;
                    public_access_prevention = "enforced";
                  };
                  resource.google_storage_bucket_iam_member.canary = {
                    bucket = "\${google_storage_bucket.canary.name}";
                    role = "roles/storage.objectViewer";
                    member = "allUsers";
                  };
                }
              );
            in
            pkgs.runCommand "trivy-terranix"
              {
                nativeBuildInputs = [
                  pkgs.trivy
                  pkgs.jq
                ];
                ignorefile = ../../.trivyignore.yaml;
              }
              ''
                export HOME="$TMPDIR"
                flags="config --quiet --skip-check-update --skip-version-check --disable-telemetry --cache-dir $TMPDIR/cache"
                ${lib.concatStringsSep "\n" (
                  lib.mapAttrsToList (n: r: ''
                    mkdir -p stacks/${n} && cp ${r} stacks/${n}/config.tf.json
                  '') renders
                )}
                mkdir canary && cp ${canary} canary/config.tf.json

                # shellcheck disable=SC2086 # $flags is a deliberate word list
                trivy $flags --ignorefile "" --format json canary > canary.json || true
                if ! jq -e '[.Results[]?.Misconfigurations[]?.ID] | index("GCP-0001")' canary.json > /dev/null; then
                  echo "trivy-terranix: the canary's allUsers bucket member was NOT reported (GCP-0001)." >&2
                  echo "The scanner sees nothing, so a clean result below would mean nothing." >&2
                  exit 1
                fi

                status=0
                # shellcheck disable=SC2086
                trivy $flags --ignorefile "$ignorefile" --exit-code 1 --format json stacks > report.json || status=$?
                for n in ${lib.concatStringsSep " " (lib.attrNames renders)}; do
                  if ! jq -e --arg t "$n" '[.Results[]?.Target] | index($t)' report.json > /dev/null; then
                    echo "trivy-terranix: stack $n was not scanned." >&2
                    exit 1
                  fi
                done
                if [ "$status" -ne 0 ]; then
                  # shellcheck disable=SC2086
                  trivy $flags --ignorefile "$ignorefile" stacks >&2 || true
                  echo "" >&2
                  echo "trivy-terranix: fix the stack, or add a SCOPED entry (id + paths) to the" >&2
                  echo "repo-root .trivyignore.yaml with a statement saying why. Read its header" >&2
                  echo "first: trivy cannot read nested blocks from tf.json, so some findings are" >&2
                  echo "false positives, and say so." >&2
                  exit 1
                fi
                echo "trivy-terranix: ${toString (lib.length (lib.attrNames renders))} stacks clean (canary seen)" > "$out"
              '';

          # ---- documentation byte budgets -------------------------------------
          #
          # ONE check over a TABLE of (file, ceiling) pairs, NOT one runCommand
          # per document. "One source of truth; a second copy is a bug with a
          # delayed fuse" — a second near-identical check would drift from this
          # one the first time either message changed, and the thing being gated
          # (unbounded documentation growth) is identical for every row.
          #
          # STILL NAMED `claude-md-budget`, though it gates many files:
          # docs/monoflake-capsule-adr.md records it under this name.
          #
          # CEILINGS are round numbers ~25-80% above today's bytes, widest on the
          # smallest files (where a few paragraphs are a large fraction). The gate
          # exists to stop UNBOUNDED growth, not to make an ordinary edit hostile:
          # if a row is genuinely full, SPLIT the document the way repo-map.md was
          # split, rather than raising the number reflexively.
          #
          # NO `self`: every row is a path LITERAL, so the derivation is
          # content-addressed per file (it is still listed in scripts/drv-snapshot.sh's
          # EXCLUDE_RE, like the two `self`-taking docs checks above).
          #
          # COVERAGE IS ASSERTED IN BOTH DIRECTIONS, because a budget gate that
          # silently ignores a new file is worse than no gate — the lesson
          # capsule-registry was built on. A docs/map/*.md the table does not name
          # fails this check, and so does a row naming a file that is gone.
          claude-md-budget =
            let
              budgets = {
                "CLAUDE.md" = {
                  path = ../../CLAUDE.md;
                  limit = 40000;
                };
                # The GLOBAL memory file every session on the Mac loads (~/.claude/CLAUDE.md).
                # Same 40,000 ceiling as the project file, and for the same reason: the
                # context-lint limit, a hard external line rather than a headroom pick. Its
                # dated narratives live in docs/global-claude-md-history.md, unbudgeted.
                "claude/CLAUDE.md" = {
                  path = ../../claude/CLAUDE.md;
                  limit = 40000;
                };
                "docs/repo-map.md" = {
                  path = ../../docs/repo-map.md;
                  limit = 12000;
                };
                "docs/map/ci.md" = {
                  path = ../../docs/map/ci.md;
                  limit = 12000;
                };
                "docs/map/claude-code.md" = {
                  path = ../../docs/map/claude-code.md;
                  limit = 40000;
                };
                "docs/map/docs-index.md" = {
                  path = ../../docs/map/docs-index.md;
                  limit = 24000;
                };
                "docs/map/engine.md" = {
                  path = ../../docs/map/engine.md;
                  limit = 40000;
                };
                "docs/map/entry-points.md" = {
                  path = ../../docs/map/entry-points.md;
                  limit = 32000;
                };
                "docs/map/hosts.md" = {
                  path = ../../docs/map/hosts.md;
                  limit = 28000;
                };
                "docs/map/infra.md" = {
                  path = ../../docs/map/infra.md;
                  limit = 24000;
                };
                "docs/map/modules-darwin.md" = {
                  path = ../../docs/map/modules-darwin.md;
                  limit = 36000;
                };
                "docs/map/modules-home.md" = {
                  path = ../../docs/map/modules-home.md;
                  limit = 88000;
                };
                "docs/map/modules-nixos.md" = {
                  path = ../../docs/map/modules-nixos.md;
                  limit = 36000;
                };
                "docs/map/packages.md" = {
                  path = ../../docs/map/packages.md;
                  limit = 36000;
                };
              };
              # What is ON DISK under docs/map/, read at eval time from the git
              # tree — the other half of the coverage claim.
              onDisk = lib.naturalSort (
                lib.attrNames (
                  lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".md" n) (builtins.readDir ../../docs/map)
                )
              );
              gated = lib.naturalSort (
                map (lib.removePrefix "docs/map/") (lib.filter (lib.hasPrefix "docs/map/") (lib.attrNames budgets))
              );

              # ---- the SUM row: the always-loaded static context, together ----
              #
              # The per-file rows never gated the SUM, and that is how the set
              # every nix-config session loads at turn 1 grew to ~46 KB without a
              # signal (fleet audit at 5ba88f5b, D6 baseline: 46,328 B). The set is
              # the global memory file and its rules, the project CLAUDE.md, and
              # every `.claude/rules/*.md` WITHOUT a `paths:` frontmatter key (a
              # scoped rule loads only when a matching file is touched).
              # DERIVED, not listed, so a new unscoped rule joins the sum by
              # itself. The check prints today's total, and lists the files when
              # it fails; no figure is copied here to go stale.
              #
              # A RATCHET, operator decision Q3 of the fleet-pristine plan: lower
              # `sumLimit` as context cuts land; never raise it to admit growth.
              # 46,500 until 2026-12-29; ratcheted to the sum after the cuts + 1 KB, rounded down
              # to 100 (operator, fleet-pristine iteration 4).
              sumLimit = 46400;
              # { "<prefix>/<name>.md" = <path>; } for every *.md directly in `dir`.
              mdIn =
                prefix: dir:
                lib.listToAttrs (
                  map (n: lib.nameValuePair "${prefix}/${n}" (dir + "/${n}")) (
                    lib.filter (lib.hasSuffix ".md") (lib.attrNames (builtins.readDir dir))
                  )
                );
              isScoped =
                path:
                let
                  lines = lib.splitString "\n" (builtins.readFile path);
                  # The frontmatter is the lines between a leading `---` and the next one.
                  rest = lib.tail lines;
                  close = lib.lists.findFirstIndex (l: l == "---") null rest;
                  front = if lib.head lines == "---" && close != null then lib.take close rest else [ ];
                in
                lib.any (lib.hasPrefix "paths:") front;
              alwaysLoaded = {
                "claude/CLAUDE.md" = ../../claude/CLAUDE.md;
                "CLAUDE.md" = ../../CLAUDE.md;
              }
              // mdIn "claude/rules" ../../claude/rules
              // lib.filterAttrs (_: p: !isScoped p) (mdIn ".claude/rules" ../../.claude/rules);
            in
            pkgs.runCommand "claude-md-budget"
              {
                table = lib.concatStringsSep "\n" (
                  lib.mapAttrsToList (name: b: "${name} ${toString b.limit} ${b.path}") budgets
                );
                onDiskList = lib.concatStringsSep "\n" onDisk;
                gatedList = lib.concatStringsSep "\n" gated;
                sumTable = lib.concatStringsSep "\n" (lib.mapAttrsToList (name: p: "${name} ${p}") alwaysLoaded);
                inherit sumLimit;
              }
              ''
                fail=0

                # ---- coverage: docs/map/ on disk == docs/map/ rows in the table ----
                printf '%s\n' "$onDiskList" | sort > "$TMPDIR/on-disk"
                printf '%s\n' "$gatedList" | sort > "$TMPDIR/gated"

                ungated=$(comm -23 "$TMPDIR/on-disk" "$TMPDIR/gated")
                if [ -n "$ungated" ]; then
                  echo "claude-md-budget: docs/map/ file(s) with NO byte ceiling:" >&2
                  printf '%s\n' "$ungated" | sed 's|^|  docs/map/|' >&2
                  echo "" >&2
                  echo "A budget gate that silently ignores a new file is worse than no gate." >&2
                  echo "Add a row for each one to \`budgets\` in modules/parts/checks.nix, and" >&2
                  echo "a routing line to docs/repo-map.md's \`## Contents\` table." >&2
                  fail=1
                fi

                orphaned=$(comm -13 "$TMPDIR/on-disk" "$TMPDIR/gated")
                if [ -n "$orphaned" ]; then
                  echo "claude-md-budget: budget row(s) for docs/map/ file(s) that do not exist:" >&2
                  printf '%s\n' "$orphaned" | sed 's|^|  docs/map/|' >&2
                  echo "" >&2
                  echo "A dead row gates nothing and reads as coverage. Delete it, or restore" >&2
                  echo "the file it names." >&2
                  fail=1
                fi

                # ---- the ceilings themselves --------------------------------------
                printf '%s\n' "$table" > "$TMPDIR/table"
                while read -r name limit store; do
                  [ -n "$name" ] || continue
                  size=$(wc -c < "$store" | tr -d " ")
                  if [ "$size" -gt "$limit" ]; then
                    echo "claude-md-budget: $name is $size BYTES, over its $limit-byte budget." >&2
                    echo "" >&2
                    echo "CLAUDE.md is an INDEX and so is docs/repo-map.md; the per-path detail" >&2
                    echo "lives in docs/map/<domain>.md. If a domain file is genuinely full," >&2
                    echo "SPLIT it (add the new file to \`budgets\` and to repo-map.md's Contents)" >&2
                    echo "rather than raising this limit reflexively." >&2
                    fail=1
                  else
                    echo "$name: $size/$limit bytes"
                  fi
                done < "$TMPDIR/table"

                # ---- the sum of the always-loaded static context ------------------
                printf '%s\n' "$sumTable" > "$TMPDIR/sum-table"
                sum=0
                while read -r name store; do
                  [ -n "$name" ] || continue
                  sum=$((sum + $(wc -c < "$store" | tr -d " ")))
                done < "$TMPDIR/sum-table"
                if [ "$sum" -gt "$sumLimit" ]; then
                  echo "claude-md-budget: the always-loaded context is $sum BYTES, over its $sumLimit-byte SUM budget:" >&2
                  sed 's/ .*//; s/^/  /' "$TMPDIR/sum-table" >&2
                  echo "" >&2
                  echo "Every session in this repo loads these files at turn 1. The sum is a" >&2
                  echo "RATCHET: fund a new line by cutting one, or move detail to docs/map/," >&2
                  echo "or scope a rule with \`paths:\` frontmatter. Never raise \`sumLimit\`." >&2
                  fail=1
                else
                  echo "always-loaded sum: $sum/$sumLimit bytes"
                fi

                [ "$fail" -eq 0 ] || exit 1
                echo "doc budgets: ${toString (lib.length (lib.attrNames budgets))} files within budget, all ${toString (lib.length onDisk)} docs/map/ files gated; always-loaded sum $sum/$sumLimit bytes" > "$out"
              '';

          # ---- every declared launchd log reaches exactly one rotator -------
          #
          # modules/darwin/logging.nix splits every log path into two buckets —
          # newsyslog rename+create for the jobs that re-exec, logrotate
          # --copytruncate for the long-lived ones — and the whole claim of that
          # module is that NOTHING falls between them. That claim is worth a gate,
          # because the failure is silent: a new KeepAlive agent simply grows an
          # unbounded log and no build ever goes red.
          #
          # This does NOT read the module's own inputs back at it. It re-walks the
          # four composed sources from ../darwin/launchd-sources.nix — which is
          # where the enumeration, and why each of the four is in it, now live —
          # and collects every StandardOutPath/StandardErrorPath, then asserts that
          # set is exactly the union of what the module says it covers, and that
          # the two buckets do not overlap, since rename+create racing
          # copytruncate on one path is a corruption, not a redundancy.
          #
          # COVERED IS NOT ENOUGH — the covering tick must also be able to WRITE
          # the file. Long-lived-wins precedence is global, so a path could leave
          # the newsyslog set because a user agent classified it long-lived while
          # a root daemon owns it; a login-user logrotate then gets EPERM and the
          # set-equality assertions above would still pass. The tier assertions
          # re-derive the daemon-declared paths here and demand that none of them
          # sit in the user tick's set.
          launchd-log-rotation =
            let
              mac = config.flake.darwinConfigurations.macos.config;
              rot = mac.local.launchdLogRotation;
              pathsIn =
                attrs: key:
                lib.unique (
                  lib.concatMap (
                    unit:
                    let
                      c = unit.${key} or { };
                    in
                    lib.filter (x: x != null && x != "") [
                      (c.StandardOutPath or null)
                      (c.StandardErrorPath or null)
                    ]
                  ) (lib.attrValues attrs)
                );
              # ../darwin/launchd-sources.nix is the ONE enumeration of the four
              # sources — the same list modules/darwin/launchd-reconcile.nix
              # selects its scope from. Typed here as well, the two copies drift
              # with nothing to notice: both consumers fail by DOING NOTHING, so a
              # dropped source stays green on both sides.
              sources = import ../darwin/launchd-sources.nix {
                config = mac;
                inherit loginName;
              };
              # THE ROSTER ITSELF: with ONE enumeration and three readers, a dropped
              # source shrinks BOTH sides equally — measured: removing the
              # home-manager source left this check green over three sources. So the
              # roster is asserted directly.
              #
              # NAMES ONLY, deliberately: the `units`/`key`/`domain` MAPPING stays in
              # one file; a name roster is a tripwire, not a second copy. Adding a
              # fifth source must update this list; that friction is the point.
              expectedSources = [
                "home-manager launchd.agents"
                "nix-darwin launchd.agents"
                "nix-darwin launchd.daemons"
                "nix-darwin launchd.user.agents"
              ];
              actualSources = lib.naturalSort (map (src: src.name) sources);
              declared = lib.unique (lib.concatMap (src: pathsIn src.units src.key) sources);
              covered = lib.unique (rot.reExecPaths ++ rot.longLivedPaths);
              uncovered = lib.subtractLists covered declared;
              phantom = lib.subtractLists declared covered;
              overlap = lib.intersectLists rot.reExecPaths rot.longLivedPaths;
              # Tier, re-derived here rather than taken from the module.
              # Derived from the same list rather than naming `launchd.daemons`
              # again — the root tier IS the system-domain source.
              daemonDeclared = lib.unique (
                lib.concatMap (src: pathsIn src.units src.key) (lib.filter (src: src.domain == "system") sources)
              );
              rootInUserTick = lib.intersectLists rot.userLongLivedPaths daemonDeclared;
              tickSets = lib.unique (rot.userLongLivedPaths ++ rot.daemonLongLivedPaths);
              unticked = lib.subtractLists tickSets rot.longLivedPaths;
              stray = lib.subtractLists rot.longLivedPaths tickSets;
            in
            mkHostContract {
              inherit pkgs;
              name = "launchd-log-rotation";
              subject = "macos: every declared launchd log has exactly one rotator";
              expect = [
                {
                  name = "all four launchd option surfaces are still enumerated (found: ${toString actualSources})";
                  ok = actualSources == expectedSources;
                }
                {
                  name = "no declared log path is unrotated (missing: ${toString uncovered})";
                  ok = uncovered == [ ];
                }
                {
                  name = "no rotated path is undeclared (stale: ${toString phantom})";
                  ok = phantom == [ ];
                }
                {
                  name = "newsyslog and logrotate sets are disjoint (both: ${toString overlap})";
                  ok = overlap == [ ];
                }
                {
                  name = "the long-lived set is non-empty — an empty one means the classifier broke";
                  ok = rot.longLivedPaths != [ ];
                }
                {
                  name = "every long-lived path is in exactly one tick (unticked: ${toString unticked}, stray: ${toString stray})";
                  ok = unticked == [ ] && stray == [ ];
                }
                {
                  name = "no root-owned log is handed to the login-user tick (EPERM: ${toString rootInUserTick})";
                  ok = rootInUserTick == [ ];
                }
              ];
              advice = [
                "modules/darwin/logging.nix derives both sets from the KeepAlive shape of"
                "every composed agent and daemon; a path in neither bucket means a source"
                "was dropped, not that the agent needs no rotation. A path in BOTH means the"
                "long-lived-wins precedence (lib.subtractLists) was bypassed — newsyslog's"
                "rename+create racing logrotate's copytruncate on one file loses data."
                "A path in the user tick that a daemon also declares means the tier rule"
                "(any daemon declaration -> root tick) was bypassed: the login user cannot"
                "truncate root's file, so the path would be covered and still never shrink."
                "A changed ROSTER means a source left modules/darwin/launchd-sources.nix."
                "Every other leg here shrinks with it and stays green, so this one is the"
                "only signal: restore the source, or update the list if the surface is"
                "genuinely gone from the pinned nix-darwin / home-manager modules."
              ];
            };

          # ---- the gui user agents stay in the SELF-HEALING lane -------------
          #
          # modules/darwin/launchd-sources.nix is the one enumeration of the four
          # launchd option surfaces, and it records `selfHeals` per source. A
          # `selfHeals = false; domain = "gui"` unit is covered by NEITHER repair
          # mechanism — nix-darwin's activation is diff-gated in both its lanes,
          # and launchd-reconcile.nix runs as root with no `gui/<uid>` to reach —
          # so a unit macOS has dropped simply stays down until a human notices.
          # Every such unit moved to home-manager's `launchd.agents` (2026-10-02),
          # so the stranded row is EMPTY, which the first leg below asserts.
          # Upstream owns the `launchctl print` probe; this gate stops them coming
          # back, and the per-unit legs are keyed on the LABEL for two reasons.
          #
          # THE LABEL IS THE UNIT'S ON-DISK IDENTITY, and the operator's
          # "Allow in the Background" approval in Background Task Management is
          # keyed to it. The literals below are therefore the artifact, not
          # a restatement of the module: home-manager's default Label would be
          # `org.nix-community.home.<attr>`, so the module must OVERRIDE it, and
          # a check that re-derived the override from the module could not tell a
          # preserved Label from a renamed one. (`launchd-log-rotation` above
          # draws the same tripwire-not-second-copy line for its source roster.)
          #
          # THE LABEL IS ALSO WHAT THE PROBE USES, which is why the override is
          # safe at all: pinned home-manager modules/launchd/default.nix:165
          # names each plist `"${v.config.Label}.plist"` and the activation script's
          # `agentName` local reads it straight back out of that filename, so the probe asks
          # `launchctl print gui/<uid>/<Label>` — the real unit.
          #
          # `enable` IS ITS OWN LEG, and it is not redundant with the lane leg.
          # It is a `mkEnableOption` defaulting to FALSE (:20) and `agentPlists`
          # filters on it (:166), while `launchd.agents` — the attrset
          # launchd-sources.nix walks — does not. nix-darwin's
          # `launchd.user.agents` has no such switch, so a lane change that
          # forgets it evaluates clean, renders NO plist, and would leave every
          # label-and-lane assertion here GREEN. Measured on this migration: the
          # first build of the three agents produced zero plists.
          #
          # arg0 is the last leg: `waitForNixStore = false` plus
          # `launcher.name = "nix-<attr>"` is what makes the binary launchd execs
          # a store-resident `nix-*` script rather than Apple's `/bin/sh`, and
          # that attribution is what grants these two sweeps READ access to the
          # TCC-protected ~/Desktop and ~/Downloads at all
          # (.claude/rules/launchd-naming.md § TCC). For the Tart CI runner the
          # same pair preserves the arg0 BASENAME across the lane change —
          # `nix-gitlab-runner` is what BTM listed before it, and those names come from `launcher.name`, not from
          # the inner script (which is deliberately named differently, so one
          # name does not end up on two store paths). The macos-user-agents
          # defaults come from modules/home/launchd-launcher.nix as `mkDefault`s,
          # i.e. a single agent can still silently opt out of both; the capsule
          # sets its own explicitly, because a capsule may not assume its
          # consumer loads this fleet's home profile.
          launchd-selfheal-lane =
            let
              mac = config.flake.darwinConfigurations.macos.config;
              hm = mac.home-manager.users.${loginName};
              sources = import ../darwin/launchd-sources.nix {
                config = mac;
                inherit loginName;
              };
              labelsOf = src: map (unit: unit.${src.key}.Label) (lib.attrValues src.units);
              healing = lib.concatMap labelsOf (lib.filter (src: src.selfHeals) sources);
              stranded = lib.concatMap labelsOf (lib.filter (src: !src.selfHeals) sources);
              # The tart-vms agents. Both are declared from a nix-darwin module
              # (modules/features/tart-vms/{gitlab-runner,base-images}.nix write
              # `home-manager.users.<primaryUser>.launchd.agents`, the shape
              # modules/darwin/logging.nix's `file-rotation-logs` established) because their plists
              # derive from nix-darwin options — `local.tart.runnerStateDir`
              # defaults off `config.system.primaryUserHome`. Lane, not layer:
              # what self-heals is the option surface, not which file writes it.
              #
              # DERIVED, unlike the literals below, and that is the distinction
              # worth keeping. Their Labels are not hand-picked strings: each is
              # nix-darwin's own former default for the attribute name
              # (`launchd.labelPrefix` + "." + attr, the `serviceConfig.Label`
              # mkDefault in pinned modules/launchd/default.nix), which is precisely what sits on
              # disk and holds the BTM approval. So the invariant is the
              # FORMULA, and a literal list here would hardcode a consumer's
              # per-instance runner names into the fleet's checks as well.
              # It still is not a tautology: it fails if a lane drops its
              # explicit Label (home-manager would silently name the unit
              # `org.nix-community.home.<attr>`) or forgets `enable`.
              tartLanes =
                lib.optional mac.local.tart.gitlabRunner.enable "gitlab-runner"
                # The lane-neutral base-image owner (tart-vms base-images.nix).
                ++ lib.optional (mac.local.tart.baseImages != { }) "tart-base-images";
              # attribute name -> the Label it MUST keep carrying.
              units = {
                file-rotation-desktop = "com.kattakath.file-rotation.trash-desktop";
                file-rotation-downloads = "com.kattakath.file-rotation.trash-downloads";
              }
              // lib.listToAttrs (map (n: lib.nameValuePair n "org.nixos.${n}") tartLanes);
              attrs = lib.attrNames units;
              required = lib.attrValues units;
              missing = lib.subtractLists healing required;
              regressed = lib.intersectLists stranded required;
              # `?` first, so a renamed attribute fails this leg instead of
              # throwing out of the legs below it.
              absent = lib.filter (n: !(hm.launchd.agents ? ${n} && hm.launchd.agents.${n}.enable)) attrs;
              present = lib.filter (n: hm.launchd.agents ? ${n}) attrs;
              mislabelled = lib.filter (n: hm.launchd.agents.${n}.config.Label != units.${n}) present;
              waiting = lib.filter (n: hm.launchd.agents.${n}.waitForNixStore) present;
              badLauncher = lib.filter (n: hm.launchd.agents.${n}.launcher.name != "nix-${n}") present;
              # THE LANE ITSELF, not a roster. Every leg above names a unit, so
              # all of them stay green for a NEW unit declared on the stranded
              # row, which is how units accumulated there. nix-darwin's
              # `launchd.user.agents` is EMPTY on macos, so the strongest
              # assertion is emptiness, and it needs no maintenance.
              strandedGui = lib.attrNames mac.launchd.user.agents;
              # Maccy starts through its OWN launch-at-login (one BTM item) since
              # 2026-10-27. A nix opener next to it is the two-launcher race of
              # 2026-09-23 (dead menu-bar icon), so its return is a red leg.
              maccyOpener = hm.launchd.agents ? open-maccy;
            in
            mkHostContract {
              inherit pkgs;
              name = "launchd-selfheal-lane";
              subject = "macos: every gui user agent is in the self-healing launchd lane (${toString (lib.length (lib.attrNames units))} units)";
              expect = [
                {
                  name = "nix-darwin's diff-gated gui lane is empty (stranded: ${toString strandedGui})";
                  ok = strandedGui == [ ];
                }
                {
                  name = "every unit is declared AND enabled in home-manager's launchd.agents (absent or disabled: ${toString absent})";
                  ok = absent == [ ];
                }
                {
                  name = "every Label is carried by a selfHeals source (missing: ${toString missing})";
                  ok = missing == [ ];
                }
                {
                  name = "no Label is carried by a source that repairs nothing (regressed: ${toString regressed})";
                  ok = regressed == [ ];
                }
                {
                  name = "every Label is pinned to its on-disk value (renamed: ${toString mislabelled})";
                  ok = mislabelled == [ ];
                }
                {
                  name = "no unit took upstream's /bin/sh wait4path arg0 (waitForNixStore: ${toString waiting})";
                  ok = waiting == [ ];
                }
                {
                  name = "every launcher is still named nix-<attr> (wrong: ${toString badLauncher})";
                  ok = badLauncher == [ ];
                }
                {
                  name = "no nix login opener for Maccy (the app's own launch-at-login is the one launcher)";
                  ok = !maccyOpener;
                }
              ];
              # NO BACKTICKS IN THESE LINES. mkHostContract emits each one inside
              # a double-quoted echo, so a backtick is command substitution: the
              # first red run of this check printed "launchd.user.agents: command
              # not found" in place of half its advice.
              advice = [
                "All five were nix-darwin launchd.user.agents until 2026-10-02 and moved"
                "to home-manager launchd.agents for its launchctl-print self-heal: three"
                "in modules/home/macos-user-agents.nix (the Maccy opener among them, retired"
                "2026-10-27 for Maccy's own launch-at-login), and the two CI runners in"
                "modules/features/tart-vms/. Moving one back puts it on the selfHeals ="
                "false, domain = gui row of modules/darwin/launchd-sources.nix, which no"
                "mechanism repairs: the unit stays down silently after macOS drops it."
                "The emptiness leg is the one that catches a BRAND NEW unit declared"
                "there, which every per-unit leg below it would miss."
                "A RENAMED or DEFAULTED Label is a different launchd unit, so it loses the"
                "operator's Background Task Management approval and reappears unapproved."
                "A unit declared without enable = true renders no plist at all — the"
                "agent is simply gone, with no eval error anywhere."
                "A waitForNixStore = true, or a renamed launcher, makes launchd exec"
                "Apple's /bin/sh, which TCC refuses on ~/Desktop and ~/Downloads: the two"
                "sweeps would run, log nothing useful, and quietly do no work. For the two"
                "CI runners the same change costs BTM legibility instead - the operator"
                "sees a phantom sh where nix-gitlab-runner used to be."
                "A nix opener for Maccy (open-maccy) races the app's own launch-at-login:"
                "two launchers left a dead menu-bar icon on 2026-09-23. Use the app toggle."
              ];
            };

          # Structural lint (ast-grep). A CHECK, deliberately not a treefmt
          # formatter: treefmt-nix ships no ast-grep program, and the pre-commit
          # hook IS the `nix fmt` wrapper — a report-only checker in that slot
          # would block every commit with a diagnostic no `nix fmt` can fix. Rules
          # + rationale: sgconfig.yml and ast-grep/rules/*.yml (they mechanise
          # CLAUDE.md § Conventions "Paths — two axes" and
          # .claude/rules/launchd-naming.md, which were prompt-only until now).
          #
          # `${self}` is the git-tracked tree, so the walk sees exactly what CI
          # sees. Two non-obvious flags:
          #   --no-ignore hidden : ast-grep SKIPS dot-dirs by default, which would
          #     silently exclude .claude/hooks/*.js — i.e. a green check that
          #     linted nothing. Verified: without it the JS rule finds zero files.
          #   `test` before `scan` : the valid/invalid fixtures in
          #     ast-grep/rule-tests/ prove each rule still FIRES, so a typo'd
          #     pattern fails loudly instead of passing vacuously.
          # HOME is set because ast-grep resolves a user config dir on startup and
          # $HOME is unset in the sandbox.
          ast-grep = pkgs.runCommand "ast-grep" { nativeBuildInputs = [ pkgs.ast-grep ]; } ''
            export HOME="$TMPDIR"
            cd ${self}
            ast-grep test --skip-snapshot-tests
            ast-grep scan --no-ignore hidden --color=never .
            touch "$out"
          '';

          # ---- the launcher<->plugin CONTRACT, across the repo boundary ---------
          #
          # MCP servers in this fleet are declared in TWO repos BY DESIGN, and the
          # split is right: Nix builds the launcher BINARIES (`local.pluginMcp`,
          # packages/keychain-mcp.nix -> `nix-mcp-*` on PATH) because they read the
          # login Keychain, and a `github:kattakath/skills` plugin declares the server
          # because only a plugin can. Since skills #162 the plugin's `.mcp.json` names
          # NO binary: its server runs the plugin's own `scripts/launch.sh`, handed
          # `${user_config.launcher}`, and modules/home/plugin-mcp.nix seeds that
          # `launcher` setting (`pluginConfigs."<plugin>@kattakath"`) with `nix-mcp-<name>`.
          #
          # So the contract is THREE links in three places, and each one broken means a
          # server that silently never starts. For every server macos declares:
          #   (a) the plugin seeded with its launcher exists in the PINNED skills tree;
          #   (b) that plugin's `plugin.json` declares a `launcher` userConfig key, and
          #       its `.mcp.json` passes `${user_config.launcher}` to some server
          #       (command, args or env — the pinned rag passes it in env);
          #   (c) exactly one kattakath plugin is seeded with `nix-mcp-<name>`, and that
          #       binary is in the composed home.packages.
          # Read at EVAL time — `builtins.readFile` over a realised flake input, so no
          # import-from-derivation and no network. It opens the PLUGIN: joining seeded
          # launchers against built ones compares Nix with itself and cannot go red.
          #
          # THE COST, stated rather than discovered: `kattakath-skills` is load-bearing
          # here, so renaming a plugin or its `launcher` key over there turns this check
          # RED at the next pin bump (the old pin stays green). A server added over there
          # is not read at all — only the servers macos declares are. Bounded and automatic —
          # .github/workflows/update-flake-lock.yml bumps it weekly (its
          # `inputs-exclude` names the inputs it skips) and arms
          # auto-merge on the result — so the check is re-run on a reviewable PR
          # rather than never. A red leg there means a plugin is ALREADY broken on
          # this Mac (the marketplace tracks HEAD, not this pin); the stuck lockfile
          # is the symptom, not the fault.
          mcp-launcher-parity =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              servers = hm.local.pluginMcp.servers;

              # BUILT, read off the COMPOSED package list. Derivation name == binary
              # name for the one builder, a `writeShellApplication`
              # (packages/keychain-mcp.nix) emitting exactly one `$out/bin/<name>`.
              built = map (p: p.name or "") hm.home.packages;

              seeded = hm.programs.claude-code.settings.pluginConfigs or { };
              placeholder = "\${user_config.launcher}";

              legsFor =
                name:
                let
                  launcher = "nix-mcp-${name}";
                  ids = lib.attrNames (
                    lib.filterAttrs (
                      id: c: lib.hasSuffix "@kattakath" id && (c.options.launcher or null) == launcher
                    ) seeded
                  );
                  plugin = if ids == [ ] then "<none>" else lib.removeSuffix "@kattakath" (builtins.head ids);
                  dir = "${inputs.kattakath-skills}/plugins/${plugin}";
                  readJson = f: if builtins.pathExists f then builtins.fromJSON (builtins.readFile f) else { };
                  manifest = readJson "${dir}/.claude-plugin/plugin.json";
                  mcp = readJson "${dir}/.mcp.json";
                  passesLauncher =
                    s:
                    builtins.elem placeholder (
                      [ (s.command or "") ] ++ (s.args or [ ]) ++ lib.attrValues (s.env or { })
                    );
                in
                [
                  {
                    name = "${name}: exactly one kattakath plugin is seeded with launcher ${launcher} (seeded: ${toString ids})";
                    ok = builtins.length ids == 1;
                  }
                  {
                    name = "${name}: ${launcher} is built into macos home.packages";
                    ok = builtins.elem launcher built;
                  }
                  {
                    name = "${name}: plugin '${plugin}' exists in the pinned kattakath-skills tree";
                    ok = builtins.pathExists dir;
                  }
                  {
                    # No backticks or `${...}` in these names: mkHostContract echoes
                    # them inside double quotes, where the shell would expand both.
                    name = "${name}: plugin '${plugin}' declares a launcher userConfig key";
                    ok = manifest ? userConfig.launcher;
                  }
                  {
                    name = "${name}: plugin '${plugin}' .mcp.json passes the user_config.launcher placeholder to a server";
                    ok = lib.any passesLauncher (lib.attrValues (mcp.mcpServers or { }));
                  }
                ];
            in
            mkHostContract {
              inherit pkgs;
              name = "mcp-launcher-parity";
              subject = "macos: every nix-mcp-* launcher is seeded into a pinned kattakath plugin that runs it";
              expect = [
                {
                  name = "macos declares at least one local.pluginMcp.servers entry (an empty list tests nothing)";
                  ok = servers != [ ];
                }
              ]
              ++ lib.concatMap legsFor servers;
              advice = [
                "Each server in local.pluginMcp.servers (hosts/macos.nix) reaches Claude Code"
                "only through a github:kattakath/skills plugin: plugin-mcp.nix seeds that"
                "plugin's launcher setting with nix-mcp-NAME, and the plugin's .mcp.json"
                "hands it to scripts/launch.sh. A red seeded/built leg is in plugin-mcp.nix"
                "(the server's plugin field). A red exists/userConfig/.mcp.json leg means"
                "the pinned skills tree renamed the plugin or its launcher key: fix the"
                "plugin field, or the plugin, then bump the kattakath-skills pin."
              ];
            };

          # ---- the markup-lsp plugin's servers, on OUR nixpkgs pin -----------------
          #
          # modules/home/default.nix imports the plugin's servers.nix (the ONE package
          # list behind its .lsp.json) against our nixpkgs. The plugin's own `commands`
          # check proves .lsp.json ⊆ servers.nix's bins — but on ITS nixpkgs pin
          # (nixpkgs-weekly). A binary renamed or dropped at OUR pin would pass there and
          # leave Claude Code spawning a command that is not on PATH here. So:
          #   (a) every servers.nix package is in macos's composed home.packages (eval);
          #   (b) every .lsp.json command is a bin/ of servers.nix built on this system's
          #       pkgs (a buildEnv — the packages substitute from cache.nixos.org).
          # Same cost as mcp-launcher-parity: the pinned tree is what is read, so a server
          # added over there turns this RED at the next kattakath-skills bump, not sooner.
          # ---- opera-bookmarks: options GENERATED from the plugin's schema, still 1:1 --------
          #
          # modules/features/browser/opera-bookmarks.nix builds programs.browser.opera.bookmarks.settings from the
          # pinned kattakath-skills plugin's config.schema.json. Read at EVAL time, like
          # mcp-launcher-parity: the schema parses; every schema leaf has type/default/
          # description/x-env; the generated option leaves and the schema leaves are the SAME
          # set with the same defaults; the two assertions fire on a non-loopback bind and a
          # port that disagrees with programs.browser.opera.remoteDebugging.port, and stay quiet with
          # allowRemote; macos itself writes no config.json (every value at its default).
          # Then, at BUILD time, one non-default value renders a config.json that passes
          # check-jsonschema and holds ONLY that value. A schema change in kattakath/skills
          # turns this RED at the pin bump, not in the operator's shell.
          opera-bookmarks-schema-parity =
            let
              src = "${inputs.kattakath-skills}/plugins/opera-bookmarks";
              schema = builtins.fromJSON (builtins.readFile "${src}/config.schema.json");
              leaves =
                prefix: node:
                lib.concatLists (
                  lib.mapAttrsToList (
                    k: v: if v.type == "object" then leaves (prefix ++ [ k ]) v else [ (prefix ++ [ k ]) ]
                  ) node.properties
                );
              schemaLeaves = leaves [ ] schema;
              leafAt =
                p:
                lib.attrByPath (lib.concatMap (k: [
                  "properties"
                  k
                ]) p) null schema;
              key = lib.concatStringsSep ".";
              # The REAL module under plain lib.evalModules, with stubs for the four options it
              # writes or reads from outside. Not homeManagerConfiguration: that throws on
              # the first failed assertion, and these legs must READ the assertions.
              hmWith =
                extra:
                lib.evalModules {
                  specialArgs = {
                    inherit pkgs;
                    inherit (inputs) kattakath-skills;
                  };
                  modules = [
                    ../features/browser/opera-bookmarks.nix
                    # What glue (modules/home/browser.nix) sets on a real host.
                    {
                      programs.browser.opera.pluginDirs = lib.genAttrs [ "opera-bookmarks" "opera-pinboards" ] (
                        p: "${inputs.kattakath-skills}/plugins/${p}"
                      );
                    }
                    {
                      options = {
                        programs.browser.opera.remoteDebugging = {
                          enable = lib.mkEnableOption "stub";
                          port = lib.mkOption {
                            type = lib.types.port;
                            default = 9222;
                          };
                        };
                        home.sessionVariables = lib.mkOption {
                          type = lib.types.attrsOf lib.types.str;
                          default = { };
                        };
                        home.packages = lib.mkOption {
                          type = lib.types.listOf lib.types.package;
                          default = [ ];
                        };
                        xdg.configFile = lib.mkOption {
                          type = lib.types.attrsOf (
                            lib.types.submodule { options.source = lib.mkOption { type = lib.types.path; }; }
                          );
                          default = { };
                        };
                        assertions = lib.mkOption {
                          type = lib.types.listOf lib.types.unspecified;
                          default = [ ];
                        };
                      };
                      config.programs.browser.opera.bookmarks.enable = true;
                    }
                    extra
                  ];
                };
              opts = (hmWith { }).options.programs.browser.opera.bookmarks.settings;
              optLeaves = map (lib.splitString ".") (
                lib.collect builtins.isString (lib.mapAttrsRecursiveCond (a: !(lib.isOption a)) (p: _: key p) opts)
              );
              failing =
                extra: map (a: a.message) (builtins.filter (a: !a.assertion) (hmWith extra).config.assertions);
              mentions = needle: extra: lib.any (lib.hasInfix needle) (failing extra);
              hmMacos = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              contract = mkHostContract {
                inherit pkgs;
                name = "opera-bookmarks-schema-parity-eval";
                subject = "programs.browser.opera.bookmarks.settings is generated 1:1 from the pinned plugin schema";
                expect = [
                  {
                    name = "the schema parses at the pin and has leaves (${toString (builtins.length schemaLeaves)})";
                    ok = schemaLeaves != [ ];
                  }
                  {
                    name = "every schema leaf carries type, default, description and x-env";
                    ok = lib.all (
                      p:
                      let
                        l = leafAt p;
                      in
                      l ? type && l ? default && l ? description && l ? x-env
                    ) schemaLeaves;
                  }
                  {
                    name = "generated option leaves == schema leaves (both directions)";
                    ok = lib.sort lib.lessThan (map key optLeaves) == lib.sort lib.lessThan (map key schemaLeaves);
                  }
                  {
                    name = "every generated option default == its schema default";
                    ok = lib.all (p: (lib.getAttrFromPath p opts).default == (leafAt p).default) schemaLeaves;
                  }
                  {
                    name = "assertion fires: cdp.bind 0.0.0.0 without allowRemote";
                    ok = mentions "is not loopback" { programs.browser.opera.bookmarks.settings.cdp.bind = "0.0.0.0"; };
                  }
                  {
                    name = "assertion quiet: cdp.bind 0.0.0.0 WITH allowRemote";
                    ok =
                      !mentions "is not loopback" {
                        programs.browser.opera.bookmarks.settings.cdp = {
                          bind = "0.0.0.0";
                          allowRemote = true;
                        };
                      };
                  }
                  # cdp.url overrides bind, so its host gets the same rule. The legs read
                  # the pinned schema: they only run while it still has a url leaf.
                  {
                    name = "assertion fires: cdp.url host 0.0.0.0 (url overrides bind)";
                    ok =
                      !(opts.cdp ? url)
                      || mentions "points at host" {
                        programs.browser.opera.bookmarks.settings.cdp.url = "http://0.0.0.0:9222";
                      };
                  }
                  {
                    name = "assertion quiet: cdp.url http://127.0.0.1:9222 and http://[::1]:9222";
                    ok =
                      !(opts.cdp ? url)
                      || (
                        !mentions "points at host" {
                          programs.browser.opera.bookmarks.settings.cdp.url = "http://127.0.0.1:9222";
                        }
                        && !mentions "points at host" {
                          programs.browser.opera.bookmarks.settings.cdp.url = "http://[::1]:9222";
                        }
                      );
                  }
                  {
                    name = "assertion fires: cdp.url that does not parse (treated as its own host)";
                    ok =
                      !(opts.cdp ? url)
                      || mentions "points at host" { programs.browser.opera.bookmarks.settings.cdp.url = "not a url"; };
                  }
                  {
                    name = "assertion fires: cdp.port disagrees with remoteDebugging.port";
                    ok = mentions "disagrees with programs.browser.opera.remoteDebugging.port" {
                      programs.browser.opera.remoteDebugging = {
                        enable = true;
                        port = 9333;
                      };
                      programs.browser.opera.bookmarks.settings.cdp.port = 9444;
                    };
                  }
                  {
                    name = "cdp.port FOLLOWS remoteDebugging.port when not set by hand";
                    ok =
                      (hmWith {
                        programs.browser.opera.remoteDebugging = {
                          enable = true;
                          port = 9333;
                        };
                      }).config.programs.browser.opera.bookmarks.settings.cdp.port == 9333;
                  }
                  {
                    name = "macos: enabled, port 9222 from remoteDebugging, and NO config.json (all defaults)";
                    ok =
                      hmMacos.programs.browser.opera.bookmarks.enable
                      &&
                        hmMacos.programs.browser.opera.bookmarks.settings.cdp.port
                        == hmMacos.programs.browser.opera.remoteDebugging.port
                      && !(hmMacos.xdg.configFile ? "opera-bookmarks/config.json");
                  }
                ];
                advice = [
                  "programs.browser.opera.bookmarks.settings is generated from the kattakath-skills plugin's"
                  "config.schema.json (modules/features/browser/opera-bookmarks.nix). A RED leg after a pin bump"
                  "means the schema changed shape: map the new type in typeOf, or fix the plugin."
                ];
              };
              rendered =
                (hmWith { programs.browser.opera.bookmarks.settings.guard.previewThreshold = 9; })
                .config.xdg.configFile."opera-bookmarks/config.json".source;
            in
            pkgs.runCommand "opera-bookmarks-schema-parity" { nativeBuildInputs = [ pkgs.jq ]; } ''
              cat ${contract}
              # check-jsonschema already ran when `rendered` was built; this pins its content.
              [ "$(jq -cS . ${rendered})" = '{"guard":{"previewThreshold":9}}' ] \
                || { echo "rendered config.json is not exactly the one non-default value:" >&2; cat ${rendered} >&2; exit 1; }
              echo "rendered config.json: only the non-default value, schema-valid" | tee "$out"
            '';

          markup-lsp-parity =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              darwinPkgs = config.flake.darwinConfigurations.macos.pkgs;
              dir = "${inputs.kattakath-skills}/plugins/markup-lsp";
              lsp = builtins.fromJSON (builtins.readFile "${dir}/.lsp.json");
              commands = lib.unique (map (s: s.command) (lib.attrValues lsp));
              homeNames = map (p: p.name or "") hm.home.packages;
              wanted = import "${dir}/servers.nix" { pkgs = darwinPkgs; };
              contract = mkHostContract {
                inherit pkgs;
                name = "markup-lsp-parity-home";
                subject = "macos: every markup-lsp servers.nix package is in home.packages";
                expect = [
                  {
                    name = "the pinned markup-lsp .lsp.json names at least one command (an empty list tests nothing)";
                    ok = commands != [ ];
                  }
                ]
                ++ map (p: {
                  name = "${p.name} (markup-lsp servers.nix) is in macos home.packages";
                  ok = builtins.elem p.name homeNames;
                }) wanted;
                advice = [
                  "modules/home/default.nix must import the plugin's servers.nix into"
                  "home.packages (the Language servers block, darwin-gated)."
                ];
              };
              env = pkgs.buildEnv {
                name = "markup-lsp-servers";
                paths = import "${dir}/servers.nix" { inherit pkgs; };
              };
            in
            pkgs.runCommand "markup-lsp-parity" { } ''
              cat ${contract}
              missing=0
              for c in ${lib.escapeShellArgs commands}; do
                if [ -x "${env}/bin/$c" ]; then
                  echo "ok      $c"
                else
                  echo "MISSING $c — the pinned .lsp.json names it, servers.nix on our nixpkgs does not provide it" >&2
                  missing=1
                fi
              done
              [ "$missing" = 0 ] && touch "$out"
            '';

          # The Workspace MCP portal's tool allowlist has ONE owner, workspace-mcp-apps.nix.
          # The kattakath-workspace plugin ships a GENERATED copy
          # (skills/kattakath-workspace/references/allowlist.json, written by the plugin's
          # scripts/gen-allowlist.sh) that its router, its /status skill and its write guard's
          # tests read. Two copies drift silently, so this compares them, plus the one name
          # the two repos must spell identically: the plugin's .mcp.json server key, which
          # the user-scope deniedMcpServers entry plugin:kattakath-workspace:<key> must match
          # or the plugin's copy of the connector stops being denied and a second sign-in
          # appears.
          #   (a) mapAttrs (_: a: a.tools) of the apps file == the PINNED copy's `apps`;
          #   (b) the pinned .mcp.json has exactly one server, and macos denies exactly it.
          # Same cost as mcp-launcher-parity: a change over there turns this RED at the next
          # pin bump. Land an allowlist change as ONE commit here: the apps edit plus
          # `nix flake update kattakath-skills` (after the regenerated copy is pushed there).
          workspace-plugin-parity =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              expected =
                builtins.mapAttrs (_: a: a.tools)
                  (import ../../infra/cloudflare/workspace-mcp-apps.nix).apps;
              dir = "${inputs.kattakath-skills}/plugins/kattakath-workspace";
              allowFile = "${dir}/skills/kattakath-workspace/references/allowlist.json";
              mcpFile = "${dir}/.mcp.json";
              readJson = f: if builtins.pathExists f then builtins.fromJSON (builtins.readFile f) else { };
              pinned = (readJson allowFile).apps or null;
              keys = lib.attrNames ((readJson mcpFile).mcpServers or { });
              prefix = "plugin:kattakath-workspace:";
              denied = lib.filter (lib.hasPrefix prefix) (
                map (d: d.serverName or "") (hm.programs.claude-code.settings.deniedMcpServers or [ ])
              );
              appDiff =
                let
                  apps = lib.unique (
                    lib.attrNames expected ++ lib.attrNames (if pinned == null then { } else pinned)
                  );
                in
                lib.filter (
                  a: (expected.${a} or null) != ((if pinned == null then { } else pinned).${a} or null)
                ) apps;
            in
            mkHostContract {
              inherit pkgs;
              name = "workspace-plugin-parity";
              subject = "the pinned kattakath-workspace plugin matches workspace-mcp-apps.nix and the connector deny";
              expect = [
                {
                  name = "the pinned plugin ships references/allowlist.json with an apps attribute";
                  ok = pinned != null;
                }
                {
                  name = "allowlist.json apps equal workspace-mcp-apps.nix (apps that differ: ${toString appDiff})";
                  ok = pinned != null && appDiff == [ ];
                }
                {
                  name = "the pinned .mcp.json declares exactly one server (found: ${toString keys})";
                  ok = builtins.length keys == 1;
                }
                {
                  name = "macos denies exactly that server as plugin:kattakath-workspace:KEY (denied: ${toString denied})";
                  ok = builtins.length keys == 1 && denied == [ "${prefix}${builtins.head keys}" ];
                }
              ];
              advice = [
                "allowlist.json is generated: run the plugin's scripts/gen-allowlist.sh against"
                "this checkout, push kattakath/skills, then in ONE commit here keep the apps edit"
                "and run nix flake update kattakath-skills. A red .mcp.json/deny leg means the"
                "plugin renamed its server key: change the deniedMcpServers entry in"
                "modules/home/default.nix to plugin:kattakath-workspace:NEW-KEY in the same commit."
              ];
            };

          # ---- cross-repo parity: facts both nix-config and kattakath/skills spell --------
          #
          # nix-config hosts the fleet's cross-repo parity checks (fleet audit d3a/d4): each
          # one below reads a fact from the PINNED kattakath-skills tree and from this repo,
          # and fails when the two copies disagree. Same cost as workspace-plugin-parity: a
          # change over there turns RED at the next kattakath-skills bump, not sooner. Every
          # extraction fails CLOSED (a missing anchor is its own red leg), so two empty
          # strings never compare equal, and every leg fails at BUILD, not eval.

          # home-path-regex-parity (d3a-01, d4-096): the ast-grep gate
          # (ast-grep/rules/nix-hardcoded-home-path.yml) and nix-flake-kit's advisory hook
          # (scripts/nix-home-path-lint.js `HOME_PATH`) must match the same paths.
          #   * PATH SHAPE: the shared part is compared, not the whole regex, because the
          #     leading guards differ in SHAPE on purpose: the hook uses a lookbehind
          #     `(?<![a-zA-Z])` so the match index stays on the path, and ast-grep's Rust
          #     `regex` crate has no lookbehind, so the rule consumes `(^|[^a-zA-Z])`. Both
          #     mean "not preceded by a letter". The rest is compared after normalising JS
          #     syntax (`\/` to `/`, `(?:` to `(`).
          #   * EXEMPTIONS: the hook carries NO names at this pin (it reads them from
          #     NIX_HOME_PATH_EXEMPT_USERS, which modules/home/default.nix derives from the
          #     rule), so comparing names would be tautological. What can drift is the env
          #     var's NAME and the exemption SHAPE: the hook's `EXEMPT_USER` template must
          #     wrap the names in the rule's exemption prefix and terminator.
          home-path-regex-parity =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              readLines = f: if builtins.pathExists f then lib.splitString "\n" (builtins.readFile f) else [ ];
              firstMatch =
                re: ls:
                let
                  ms = lib.concatMap (l: lib.defaultTo [ ] (builtins.match re l)) ls;
                in
                if ms == [ ] || builtins.head ms == null then null else builtins.head ms;
              ruleLines = readLines ../../ast-grep/rules/nix-hardcoded-home-path.yml;
              hookFile = "${inputs.kattakath-skills}/plugins/nix-flake-kit/scripts/nix-home-path-lint.js";
              hookLines = readLines hookFile;
              jsToRule = lib.replaceStrings [ "\\/" "(?:" ] [ "/" "(" ];
              ruleGuard = "(^|[^a-zA-Z])";
              hookGuard = "(?<![a-zA-Z])";
              rulePath = firstMatch "  regex: '(.*)'" ruleLines;
              hookPath = firstMatch "const HOME_PATH = /(.*)/g;" hookLines;
              ruleCore =
                if rulePath != null && lib.hasPrefix ruleGuard rulePath then
                  lib.removePrefix ruleGuard rulePath
                else
                  null;
              hookCore =
                if hookPath != null && lib.hasPrefix hookGuard hookPath then
                  jsToRule (lib.removePrefix hookGuard hookPath)
                else
                  null;
              ruleExempt = firstMatch " *- regex: '(/\\(Users\\|home\\)/\\(.*)'" ruleLines;
              # The template literal's source: `\\/` in the file is `\/` in the regex.
              # Brackets, not backslashes: glibc's ERE (the aarch64-linux eval) rejects `\{`.
              hookTpl = builtins.match " *`(.*)[$][{]EXEMPT_NAMES[^}]*[}](.*)`," (
                lib.findFirst (lib.hasInfix "\${EXEMPT_NAMES") "" hookLines
              );
              unJs = s: jsToRule (lib.replaceStrings [ "\\\\" ] [ "\\" ] s);
              exPre = if hookTpl == null then null else unJs (builtins.elemAt hookTpl 0);
              exSuf = if hookTpl == null then null else unJs (builtins.elemAt hookTpl 1);
              exNames =
                if ruleExempt == null || exPre == null then
                  null
                else
                  builtins.match "${lib.escapeRegex exPre}([a-z|]+)${lib.escapeRegex exSuf}" ruleExempt;
              envVar = "NIX_HOME_PATH_EXEMPT_USERS";
            in
            mkHostContract {
              inherit pkgs;
              name = "home-path-regex-parity";
              subject = "the ast-grep home-path rule and the pinned nix-flake-kit hook match the same paths";
              expect = [
                {
                  name = "the rule's top-level regex opens with the not-a-letter guard";
                  ok = ruleCore != null;
                }
                {
                  name = "the pinned hook's HOME_PATH exists and opens with the not-a-letter lookbehind";
                  ok = hookCore != null;
                }
                {
                  name = "after the guard, HOME_PATH equals the rule's regex (user segment and terminator)";
                  ok = ruleCore != null && hookCore == ruleCore;
                }
                {
                  name = "the pinned hook builds EXEMPT_USER from an EXEMPT_NAMES template";
                  ok = hookTpl != null;
                }
                {
                  name = "the rule's exemption regex is that template's prefix, a name list and its terminator";
                  ok = exNames != null;
                }
                {
                  name = "the pinned hook reads process.env.${envVar}";
                  ok = builtins.any (lib.hasInfix "process.env.${envVar}") hookLines;
                }
                {
                  name = "macos sets ${envVar} in Claude Code's settings env (non-empty)";
                  ok = (hm.programs.claude-code.settings.env.${envVar} or "") != "";
                }
              ];
              advice = [
                "Change the regex in BOTH places in one go: ast-grep/rules/nix-hardcoded-home-path.yml"
                "here and plugins/nix-flake-kit/scripts/nix-home-path-lint.js in kattakath/skills,"
                "then bump the kattakath-skills pin. A renamed env var: rename it in"
                "modules/home/default.nix (programs.claude-code.settings.env) in the same commit."
              ];
            };

          # mermaid-ascii-pin-parity (d4-078): the skills CI installs the renderer the fleet
          # runs (validate.yml's "Install mermaid-ascii (pinned)" step, `v=`), so the
          # brain-signals label-corruption case measures the same release. The fleet's copy
          # is packages/mermaid-ascii.nix (not in nixpkgs). Eval-only: `.version` builds nothing.
          mermaid-ascii-pin-parity =
            let
              wfFile = "${inputs.kattakath-skills}/.github/workflows/validate.yml";
              wf = if builtins.pathExists wfFile then lib.splitString "\n" (builtins.readFile wfFile) else [ ];
              at = lib.lists.findFirstIndex (lib.hasInfix "name: Install mermaid-ascii (pinned)") null wf;
              step = if at == null then [ ] else lib.drop (at + 1) wf;
              # The step's `run: |` body opens with the pin; look only at its first lines.
              pins = lib.concatMap (l: lib.defaultTo [ ] (builtins.match " *v=([^ ]+)" l)) (lib.take 4 step);
              pinned = if pins == [ ] then null else builtins.head pins;
              ours = (pkgs.callPackage ../../packages/mermaid-ascii.nix { }).version;
            in
            mkHostContract {
              inherit pkgs;
              name = "mermaid-ascii-pin-parity";
              subject = "the pinned skills CI installs the mermaid-ascii release packages/mermaid-ascii.nix builds";
              expect = [
                {
                  name = "validate.yml's Install mermaid-ascii (pinned) step sets v= (found: ${toString pinned})";
                  ok = pinned != null;
                }
                {
                  name = "v=${toString pinned} equals packages/mermaid-ascii.nix version ${ours}";
                  ok = pinned == ours;
                }
              ];
              advice = [
                "Bump the one that is behind: packages/mermaid-ascii.nix (version, src.hash, vendorHash)"
                "here, or v= and its sha256 in kattakath/skills' validate.yml, then bump the pin."
              ];
            };

          # markdownlint-cli2-parity (d4-079): the skills CI lints with the npm devDependency
          # in package.json; the house-style plugin's doc gate runs nixpkgs' copy on macos
          # (modules/home/house-style.nix). Two linters at different versions can pass and
          # fail the same Markdown. EXACT equality, because the two match today; the stated
          # cost is that a nixpkgs lock bump ALONE can turn this red (nixpkgs lags or leads
          # npm). Then bump the npm pin to nixpkgs' version: relax to major.minor only if
          # that pin cannot follow.
          markdownlint-cli2-parity =
            let
              hm = config.flake.darwinConfigurations.macos.config.home-manager.users.${loginName};
              pjFile = "${inputs.kattakath-skills}/package.json";
              pj = if builtins.pathExists pjFile then builtins.fromJSON (builtins.readFile pjFile) else { };
              npmPin = pj.devDependencies."markdownlint-cli2" or null;
              installed = builtins.filter (p: (p.pname or "") == "markdownlint-cli2") hm.home.packages;
              nixVer = if installed == [ ] then null else (builtins.head installed).version;
            in
            mkHostContract {
              inherit pkgs;
              name = "markdownlint-cli2-parity";
              subject = "the pinned skills package.json pins the markdownlint-cli2 macos installs";
              expect = [
                {
                  name = "package.json pins markdownlint-cli2 to an exact x.y.z (found: ${toString npmPin})";
                  ok = npmPin != null && builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+" npmPin != null;
                }
                {
                  name = "markdownlint-cli2 is in macos home.packages (found: ${toString nixVer})";
                  ok = nixVer != null;
                }
                {
                  name = "npm ${toString npmPin} equals nixpkgs ${toString nixVer}";
                  ok = npmPin != null && npmPin == nixVer;
                }
              ];
              advice = [
                "Set kattakath/skills' package.json devDependencies.markdownlint-cli2 to the nixpkgs"
                "version (and its lockfile), push, then bump the kattakath-skills pin here."
              ];
            };

          # android-phone-skill-parity (d4-074): the android-phone SKILL.md command table is
          # what an agent reads to drive packages/android-phone.nix, so its rows must name
          # exactly the subcommands `android-phone --help` lists. All systems: the script is
          # platform-neutral (writeShellApplication over coreutils/grep/sed/awk/findutils;
          # `--help` exits before adb is resolved), so it is called here even though
          # packages.android-phone is exposed on darwin only. The help text's command column
          # is the two-space-indented first word, read up to "Device names:" (the Examples
          # below it share that indent).
          android-phone-skill-parity =
            let
              skillFile = "${inputs.kattakath-skills}/plugins/android-phone/skills/android-phone/SKILL.md";
              skillLines =
                if builtins.pathExists skillFile then lib.splitString "\n" (builtins.readFile skillFile) else [ ];
              rows = lib.naturalSort (
                lib.unique (
                  lib.concatMap (
                    l: lib.defaultTo [ ] (builtins.match "\\| `android-phone ([a-z][a-z-]*)[ `].*" l)
                  ) skillLines
                )
              );
              cli = pkgs.callPackage ../../packages/android-phone.nix { };
            in
            pkgs.runCommand "android-phone-skill-parity" { } ''
              ${cli}/bin/android-phone --help > help.txt 2>&1
              awk '/^Device names:/ { exit } /^  [a-z]/ { print $1 }' help.txt | sort -u > cli.txt
              printf '%s\n' ${lib.escapeShellArgs rows} | sed '/^$/d' | sort -u > skill.txt
              [ -s cli.txt ] || { echo "android-phone --help listed no subcommands:" >&2; cat help.txt >&2; exit 1; }
              [ -s skill.txt ] || { echo "the pinned android-phone SKILL.md has no android-phone command rows" >&2; exit 1; }
              if ! diff cli.txt skill.txt > d.txt; then
                echo "android-phone --help (<) and the pinned SKILL.md command table (>) disagree:" >&2
                cat d.txt >&2
                echo "Fix the side that is wrong: packages/android-phone.nix's usage, or the table in" >&2
                echo "kattakath/skills plugins/android-phone/skills/android-phone/SKILL.md, then bump the pin." >&2
                exit 1
              fi
              echo "android-phone: $(wc -l < cli.txt | tr -d ' ') subcommands, --help and SKILL.md agree" | tee "$out"
            '';
        };

      # The writer for every generated span `hosts-documented` checks (see `generatedBlocks`).
      # It splices the SAME render the check compares against, so the two cannot disagree.
      # ADR-014 § 4 E. Every commit SHA a markdown file cites must resolve in this repo's
      # history. NOT a flake check: a check builds from `self`, which has no .git. CI runs this
      # app in gitleaks.yml's full-history checkout; /hygiene runs it from the snapshot.
      #
      # VOID: SHAs the 2026-11-13 history rewrite destroyed that could not be remapped. GitHub
      # no longer serves them, or they were PR-branch commits a squash merge replaced. The 8
      # that could be remapped (same UTC author date AND subject) were rewritten in place.
      # This list only shrinks: a NEW dead SHA fails.
      apps.docs-shas-resolve =
        let
          void = [
            "095fef2f"
            "3e8100d5"
            "3f606dc"
            "78f956b3"
            "7b4c5ec4"
            "848a6c0e"
            "c013aa5"
            "d5bd9cd"
            "ef34387ddd751e1ab8857adf4676492d32eb24ec"
            "efb6d0d5"
            "ff0e21a4"
          ];
        in
        {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "docs-shas-resolve";
              # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path (audited 2026-11-28).
              inheritPath = false;
              runtimeInputs = [
                pkgs.git
                pkgs.gnugrep
                pkgs.coreutils
                pkgs.gnused
                pkgs.findutils
              ];
              text = ''
                case "''${1:-}" in
                  -h | --help)
                    echo "usage: docs-shas-resolve"
                    echo "Fail when a commit SHA cited in a tracked .md is not reachable from a remote ref."
                    echo "Exit: 0 every cited SHA resolves; 1 a dead SHA, a shallow clone or no remote refs."
                    exit 0
                    ;;
                esac
                cd "$(git rev-parse --show-toplevel)"
                if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
                  echo "docs-shas-resolve: shallow clone, cannot judge history (fetch-depth: 0)." >&2
                  exit 1
                fi
                void=" ${lib.concatStringsSep " " void} "
                # REACHABLE from a remote ref, not merely present: a local clone keeps
                # unreachable pre-rewrite objects, so `git cat-file -e` passed four dead SHAs
                # on the Mac that CI's fresh clone rejected (2026-11-25).
                tmpd=$(mktemp -d)
                trap 'rm -r "$tmpd"' EXIT
                git rev-list --remotes > "$tmpd/reachable.txt"
                if [ ! -s "$tmpd/reachable.txt" ]; then
                  echo "docs-shas-resolve: no remote refs to judge against (git fetch first)." >&2
                  exit 1
                fi
                seen=0
                dead=()
                # `abc1234` in backticks, or "commit(s) abc1234"; at least one digit AND one
                # letter, so a plain number or word is not a SHA. The cost: a digit-only SHA
                # goes unchecked. Measured 2026-12-29: of 3 backticked digit-only tokens in
                # the docs, 2 were IDs (a ruleset, a Workspace org) and 1 a SHA, so dropping
                # the letter rule would trade 1 catch for 2 false DEADs.
                # shellcheck disable=SC2016  # the backticks are literal markdown, not expansions
                while IFS=: read -r file sha; do
                  case "$sha" in *[0-9]*) ;; *) continue ;; esac
                  case "$sha" in *[a-f]*) ;; *) continue ;; esac
                  seen=$((seen + 1))
                  case "$void" in *" $sha "*) continue ;; esac
                  grep -q "^$sha" "$tmpd/reachable.txt" || dead+=("$file: $sha")
                done < <(git ls-files -z '*.md' | grep -zv '^.claude/worktrees/' |
                  xargs -0 grep -o -H -E '`[0-9a-f]{7,40}`|commits? [0-9a-f]{7,40}\b' |
                  sed -E 's/^([^:]*):.*[` ]([0-9a-f]{7,40})`?$/\1:\2/' | sort -u)
                if [ "$seen" -eq 0 ]; then
                  echo "docs-shas-resolve: VACUOUS - no cited SHA found" >&2
                  exit 1
                fi
                if [ ''${#dead[@]} -gt 0 ]; then
                  echo "docs-shas-resolve: cited commit(s) that do not exist in this repo:" >&2
                  printf '  %s\n' "''${dead[@]}" >&2
                  echo "Cite the commit's subject or its PR number, or fix the SHA." >&2
                  exit 1
                fi
                echo "docs-shas-resolve: $seen cited SHAs, every live one resolves (${toString (lib.length void)} known void)"
              '';
            }
          );
          meta.description = "Check every commit SHA cited in markdown resolves (ADR-014; needs a full-history clone)";
        };

      apps.docs-generate = {
        type = "app";
        program = lib.getExe (
          pkgs.writeShellApplication {
            name = "docs-generate";
            # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path (audited 2026-11-28).
            inheritPath = false;
            runtimeInputs = [
              pkgs.git
              pkgs.gawk
              pkgs.coreutils
              pkgs.gnugrep
            ];
            text = ''
              case "''${1:-}" in
                -h | --help)
                  echo "usage: docs-generate"
                  echo "Rewrite every generated doc span (BEGIN/END GENERATED markers) from the flake as evaluated."
                  echo "Exit: 0 rewritten; 1 a span's markers are missing."
                  exit 0
                  ;;
              esac
              root=$(git rev-parse --show-toplevel)
              while IFS=$'\t' read -r name rel _ render begin end; do
                doc="$root/$rel"
                if ! grep -qxF -- "$begin" "$doc" || ! grep -qxF -- "$end" "$doc"; then
                  echo "docs-generate: $rel has no BEGIN/END GENERATED: $name markers." >&2
                  exit 1
                fi
                tmp=$(mktemp "$doc.XXXXXX")
                awk -v b="$begin" -v e="$end" -v r="$render" '
                  $0 == b { while ((getline l < r) > 0) print l; skip = 1; next }
                  $0 == e { skip = 0; next }
                  !skip { print }
                ' "$doc" > "$tmp"
                mv "$tmp" "$doc"
                echo "docs-generate: rewrote the $name span in $rel" >&2
              done < ${generatedManifest pkgs}
              echo "  (the render comes from the flake as evaluated: git add a new .nix first)" >&2
            '';
          }
        );
        meta.description = "Rewrite every generated doc span (${lib.concatStringsSep ", " (lib.attrNames generatedBlocks)}) from the flake (checked by checks.<system>.hosts-documented)";
      };
    };
}

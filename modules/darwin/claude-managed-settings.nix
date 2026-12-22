# Root-owned Claude Code MANAGED settings for `macos`: the fleet's strongest agent-policy
# floor, one tier ABOVE (and additive to) the user-scope floor in
# modules/home/claude-guardrails.nix. What managed scope buys (deny lists UNION, cannot be
# retracted in-session; `attribution` resolves managed-first), the upstream-first record,
# the kill switch and why no managed-mcp.json: docs/map/modules-darwin.md
# § claude-managed-settings.nix.
#
# THE PATH comes from the 2.1.260 binary's own string table: macOS
# "/Library/Application Support/ClaudeCode/managed-settings.json"; Linux/WSL
# "/etc/claude-code/"; Windows "C:/Program Files/ClaudeCode/".
#
# ── UPSTREAM FIRST ─────────────────────────────────────────────────────────────
# `grepped nix-darwin/modules for etc / Library / file / path, and enumerated
#  options.environment on the live macos config — no option writes an arbitrary
#  /Library file → custom, because both file-placing surfaces are hard-coded to
#  /etc and /Library/Launch*.` Rejected near-misses: system.patches (reverses a diff
# over existing files), CustomSystemPreferences (a defaults DOMAIN, not a file),
# Anthropic's MDM profile (no MDM here), Home Manager's programs.claude-code (user-owned,
# under $HOME). `no community tool owns this (searched: nix-darwin managed-settings,
#  claude-code managed settings nix, nixpkgs claude managed)`.
#
# ── NO managed-mcp.json, so nobody re-adds it ──────────────────────────────────
# Deploying it SUPPRESSES the claude.ai connectors this fleet runs, unless
# `allowAllClaudeAiMcps` is set alongside it.
#
# ── `merge` vs `allowManagedPermissionRulesOnly` ───────────────────────────────
# That key IGNORES "permission rules from user, project, and local settings"; the managed
# file is not in that list, so under `merge` a deny HERE should survive a remote lock
# where a user-scope deny would not. [A] INFERENCE, not measured (needs a Team/Enterprise
# session with the key set remotely). It does NOT justify promoting the `--force` rules
# (user-scope ASK) into this file: § SCOPE RULE's test rejects it, because the operator
# could then not force-push on repos he owns without a root-owned edit and a rebuild.
# An org policy that ALLOWS cannot defeat a lower-scope deny ("if a tool is denied at any
# level, no other level can allow it"); only the ignore-key can drop a lower rule.
#
# ── SEVEN MANAGED-ONLY KEYS ARE DELIBERATELY UNSET (foot-guns at this strength) ──
# `allowManagedPermissionRulesOnly` (silently disables this repo's .claude/settings.json
# AND the user-scope floor), `allowManagedHooksOnly` (this repo's guards arrive as
# superhook plugin hooks, not managed hooks), `allowManagedMcpServersOnly`,
# `disableSideloadFlags` (rejects --mcp-config / --plugin-dir / --agents),
# `permissions.defaultMode`, `managedMcpServers`, `availableModels`. All verified present
# in the 2.1.260 binary: unset on purpose, not for lack of a spelling.
#
# ── SCOPE RULE for adding an entry, one notch stricter than the user floor ────
# A `permissions` entry must ALREADY be in modules/home/claude-guardrails.nix, AND be pure
# "never print a secret value" or "never sign work as an AI". Nothing that merely narrows
# a workflow: there is NO in-session override (deny beats ask beats allow, and 2.1.260
# refuses the retraction: "Cannot delete permission rules from read-only settings"), so
# undoing a wrong entry is a rebuild. The operator's escape hatches stay: a `!`-prefixed
# command and a plain terminal bypass the permission system.
#
# AMENDMENT (#674, 2026-09-30): SUPPLY-CHAIN GATES are a second admitted class. A gate
# on the PROVENANCE of loaded code restrains an unvetted UPSTREAM, not the operator; its
# failure is self-describing ("Plugins from <owner>/<repo> are blocked by your
# organization's managed settings"), unlike a mis-spelled permission that matches nothing;
# and owner wildcards bound its cost to a rebuild per NEW OWNER. It is not a licence to
# widen further, and it does not loosen the `permissions` rule.
#
# ── PATHS: ONLY `//` AND `~/`, AND THAT IS LOAD-BEARING ───────────────────────
# A SINGLE leading `/` anchors at the settings SOURCE, undocumented for the managed tier:
# `Read(/run/agenix/**)` spelled that way would match NOTHING, silently, which is NO
# floor. The Read rules below port verbatim from claude-guardrails.nix; do not re-spell.
#
# ── COVERAGE LIMIT ────────────────────────────────────────────────────────────
# Managed settings do NOT reach an Anthropic-hosted cloud session (only server-managed
# ones do), so the user- and project-scope layers stay.
#
# ── VERIFY, because `nix flake check` cannot ──────────────────────────────────
# `/status` must list `Enterprise managed settings (file)` under `Setting sources`; if
# absent, the file is misplaced and enforces nothing. `pkgs.formats.json` guarantees it
# PARSES, so `/status` confirms PLACEMENT. Unclosed gap: a key this build does not
# recognise is accepted, listed, and enforces nothing.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.claudeManagedSettings;

  # One source: the marketplaces the primary user's settings.json already declares.
  userMarketplaces =
    config.home-manager.users.${config.system.primaryUser}.programs.claude-code.settings.extraKnownMarketplaces
      or { };

  systemDir = "/Library/Application Support/ClaudeCode";
  target = "${systemDir}/managed-settings.json";
  ownedMarker = "${systemDir}/.nix-config-owned";

  # The kill switch is only real because the disabled branch DELETES. The marker
  # makes that safe in BOTH directions, and it took three pieces to get there:
  # `removeScript` refuses to delete without it, `ownershipCheck` refuses to
  # write over a file that lacks it, and `installScript` writes it FIRST. Any one
  # of those missing and the marker states an invariant the code does not have.
  ownedMarkerFile = pkgs.writeText "claude-managed-settings-owner" ''
    Written by modules/darwin/claude-managed-settings.nix. It claims
    managed-settings.json in this directory for that module: while this marker is
    present, local.claudeManagedSettings.enable = false may delete that file;
    while it is absent, activation REFUSES to write one. So an MDM payload or a
    hand-placed file here is neither overwritten nor deleted.
  '';

  settingsFile = (pkgs.formats.json { }).generate "claude-managed-settings.json" {
    # ── THE KEY THAT KEEPS THIS WHOLE FILE FROM BEING IGNORED ────────────────
    # Managed SOURCES are ranked, and the default is NOT a merge:
    #   "first-wins, the default: Claude Code uses the highest-ranked source that
    #    delivers at least one policy key and ignores the rest rather than merging
    #    them. […] Claude Code shows NO WARNING for the sources it skips."
    #     — code.claude.com/docs/en/managed-settings
    # Ranking, highest first: (1) remote/server-managed from claude.ai or a Claude
    # apps gateway, (2) MDM or OS policy (the macOS plist), (3) THIS FILE plus
    # managed-settings.d/*.json, (4) the Windows HKCU fallback.
    #
    # This fleet plants rank 3. So a rank-1 or rank-2 source arriving with ONE
    # unrelated policy key would silently void everything below — the
    # secret-value denies, the attribution keys and strictKnownMarketplaces.
    # Silently: no warning, and `nix flake check`
    # structurally cannot see it either, because this file is PLANTED rather than
    # evaluated.
    #
    # WHY IT IS INERT TODAY, AND WHY THAT IS NOT A GUARANTEE. Measured 2026-10-02:
    #   rank 1  `claude doctor` -> "Managed settings (remote): not fetched —
    #           requires an Enterprise or Team subscription" and "Organization
    #           policy: not applicable to Pro and Max accounts"
    #   rank 2  /Library/Managed Preferences/ DOES NOT EXIST on this Mac
    #   rank 3  managed-settings.json present, no managed-settings.d/
    # So rank 3 is the only managed source present and first-wins cannot fire.
    # (Since 2026-11-24 a managed-settings.d/ exists too, hand-placed and owned
    # OUTSIDE this repo. It is the same rank 3: merged after this file, lists
    # union. Across ranks, though, strictKnownMarketplaces is "taken whole from
    # the highest-ranked source that sets it" — managed-settings docs, merge table.)
    # The dependency is the ACCOUNT TIER, not this config — the day this account
    # becomes Team or Enterprise, rank 1 starts being fetched and the floor can be
    # skipped without anyone touching the repo.
    #
    # "merge" applies every admin source instead: "on most keys the higher-ranked
    # source's value applies, lists union, and locks take the strictest value."
    # Lists union and locks take the strictest value is exactly the posture a
    # guardrail floor wants — an org policy can only ever ADD to the denies here,
    # never replace them wholesale.
    #
    # Needs Claude Code >= v2.1.242. It is one of the two
    # CONTROL keys (with wslInheritsWindowsSettings), not a policy key — so a file
    # containing only control keys does not count as "present" and Claude Code
    # moves to the next source. That is harmless here: this file carries plenty of
    # policy keys below.
    #
    # Verify with `/status` in a session: the `Setting sources` line ends in
    # ", merged" when composition is active, and a `Skipped sources` line names any
    # source that was passed over. `claude doctor` does NOT print either line.
    managedSourcesBehavior = "merge";

    # ── AI attribution on git artifacts: OFF (claude/CLAUDE.md § Git authorship)
    # Byte-identical to modules/home/claude-guardrails.nix's user-scope copy.
    # ALL THREE OR NOTHING, and that is upstream's rule rather than a preference:
    # once `commit` or `pr` is set, Claude Code ignores the deprecated
    # `includeCoAuthoredBy` and falls back to its DEFAULT text for whichever of
    # the two was left unset — so a lone `commit = ""` revives the PR footer.
    #
    # `sessionUrl = false` is the OMIT direction, settled against the 2.1.260
    # binary rather than inferred: "Whether to append the claude.ai session link
    # to commits and PRs created from web or Remote Control sessions (default:
    # true). Set to false to omit the Claude-Session trailer and PR-body link."
    # Recorded here because the polarity reads backwards at a glance and has
    # already been queried once; do not "fix" it to true.
    attribution = {
      commit = "";
      pr = "";
      sessionUrl = false;
    };

    permissions.deny = [
      # ── Secret VALUES reaching the transcript ──────────────────────────────
      # This list is the SECRET-VALUE group of
      # modules/home/claude-guardrails.nix, and nothing else. Every entry is
      # fleet-wide policy already written down twice — claude/CLAUDE.md § Redact
      # ("`.age` plaintext", Keychain reads) and CLAUDE.md § Security ("Never
      # display a secret value") — and wrong in every repo, which is what earns
      # a root-owned floor. USING a secret stays fine: `secret exec`,
      # passwordCommand wrappers, launchd.
      #
      # RESTATED, NOT DERIVED, and that is deliberate. The DRY move — filtering
      # the shared list down to these entries by string match — yields `[ ]` the
      # moment an upstream rule is reworded, producing a well-formed and
      # completely EMPTY floor. That is the exact silent-vacuum failure
      # claude-guardrails.nix records in its `attribution` note —
      # a rule matching nothing is not a weak floor but NO floor. The cost is
      # real and accepted: an edit to the secret-value rules must touch BOTH —
      # and claude-guardrails.nix carries the matching pointer beside the very
      # group an editor opens, so the duplication is signposted from both ends
      # rather than only from the copy nobody has a reason to open.
      "Bash(secret reveal *)"
      # The agent-sandbox App-token minter prints a LIVE token (modules/home/agent-sandbox.nix).
      "Bash(nix-gh-app-token*)"
      "Bash(security find-generic-password -w*)"
      "Bash(security find-generic-password * -w*)"
      "Bash(security find-internet-password -w*)"
      "Bash(security find-internet-password * -w*)"
      # -g twins: -g prints the value too.
      "Bash(security find-generic-password -g*)"
      "Bash(security find-generic-password * -g*)"
      "Bash(security find-internet-password -g*)"
      "Bash(security find-internet-password * -g*)"
      # Environment dumps (2026-10-21). The keychain-secrets loader exports every
      # bound secret into every shell, so a bare `env` prints them. EXACT match
      # only: `Bash(env *)` would deny `env FOO=bar cmd`. The measurement that an
      # exact entry still fires inside `env | grep X`, `true && env` and
      # `echo $(env)` lives beside the twin list in claude-guardrails.nix — and
      # so does the 2.1.330 finding that `Bash(export)` now also denies
      # `export X=1; …`, kept deliberately (use `X=1 cmd` / `env X=1 cmd`).
      "Bash(env)"
      "Bash(printenv)"
      "Bash(set)"
      "Bash(export)"
      "Bash(export -p)"
      "Bash(declare -x)"
      "Bash(declare -p)"
      "Bash(typeset -x)"
      "Bash(typeset -p)"
      # Host-decrypted agenix plaintext on macos, plus the two OpenTofu state
      # dirs holding a tunnel connector token (and an Access service-token
      # secret) in plaintext. A Read deny also blocks Edit/Write.
      #
      # FOUR AGENIX SPELLINGS, NOT ONE (2026-10-07). `/run` is a SYMLINK on
      # darwin — measured that day: `/run -> private/var/run` and
      # `/run/agenix -> /run/agenix.d/1`. A `Read()` glob matches the path TEXT
      # a tool call carries and does NOT resolve a symlink, so the single
      # `//run/agenix/**` rule that stood here never covered a read spelled
      # `/private/var/run/agenix.d/1/…` — the real file. The other three close
      # that, and they are a WIDENING of this floor, not a restatement of it.
      #
      # The twin list in modules/home/claude-guardrails.nix renders these from
      # modules/_lib/secret-read-paths.nix. This copy stays HAND-WRITTEN on the
      # "RESTATED, NOT DERIVED" rule above, which is about not deriving a floor
      # from something that can silently match nothing — and the
      # `claude-managed-settings` check is what makes the duplication safe: it
      # FAILED THE BUILD when the guardrails half gained these three and this
      # half did not. The cost the note above calls "real and accepted" is
      # exactly that build failure, working as designed.
      "Read(//run/agenix/**)"
      "Read(//run/agenix.d/**)"
      "Read(//private/var/run/agenix/**)"
      "Read(//private/var/run/agenix.d/**)"
      # Chrome's enrollment token is LINKED here from /run/agenix (chrome-enterprise.nix).
      "Read(//Library/Google/Chrome/**)"
      "Read(~/.local/state/nix-config-cf-tunnel/**)"
      "Read(~/.local/state/nix-config-mcp-public/**)"
      "Read(~/.aws/sso/cache/**)"
      # WireGuard egress: the logs can echo key text; the render dir holds keyed confs.
      "Read(~/Library/Logs/wg-egress/**)"
      "Read(~/Library/Caches/wg-egress/**)"
      # Both flag positions, because `-i/--identity` may precede the verb.
      "Bash(agenix -d*)"
      "Bash(agenix --decrypt*)"
      "Bash(agenix * -d*)"
      "Bash(agenix * --decrypt*)"
      # `nix develop -c` is an environment runner, and upstream deliberately
      # keeps those out of the fixed wrapper list it strips before matching — so
      # the one-shot spelling needs its own pair rather than inheriting above.
      "Bash(nix develop * agenix -d*)"
      "Bash(nix develop * agenix --decrypt*)"
      # `age` matters MORE than `agenix`: agenix is a devShell-only wrapper here,
      # while `age` is brew-installed (hosts/macos.nix) and on PATH in every repo.
      "Bash(age -d*)"
      "Bash(age --decrypt*)"
      "Bash(age * -d*)"
      "Bash(age * --decrypt*)"
      # NOT elevated to this tier, on purpose — they stay as user-scope ASK rules,
      # because they narrow a WORKFLOW rather than protect a value, and a wrong one here has no in-session undo: the imperative-MCP
      # group (`claude mcp add *`, `Edit(~/.claude.json)`) and the irreversible
      # remote group (the four `git push --force` spellings).
    ];

    # ── SUPPLY-CHAIN GATE: which marketplace SOURCES may be added at all ───────
    # #674's chosen mitigation (option B-prime). This is the ONE workflow-narrowing
    # family the SCOPE RULE above admits, and the header says why: it restrains an
    # unvetted THIRD PARTY, not the operator.
    #
    # OWNER WILDCARDS are the whole reason this is affordable. `owner/*` is legal
    # ONLY in the managed policy lists, quoted verbatim from the 2.1.268 binary:
    #   "ONLY in the managed-settings policy lists (strictKnownMarketplaces /
    #    blockedMarketplaces) the owner-wildcard form "owner/*" matches every
    #    repository under exactly that owner. Everywhere else (marketplace add,
    #    extraKnownMarketplaces, known_marketplaces.json) the value must name a
    #    single repository — a wildcard is taken literally and fails to clone."
    # So `/plugin` → Add marketplace KEEPS WORKING for any repo under a trusted
    # owner; a rebuild is needed only to trust a NEW OWNER. That is what makes this
    # a gate rather than a padlock, and it is why the all-or-nothing version of this
    # option was rejected.
    #
    # THE GATE DOES NOT REGISTER — the binary's own note on this key:
    #   "this is a policy gate only — it does NOT register marketplaces. To
    #    pre-register allowed marketplaces for users, also set
    #    extraKnownMarketplaces."
    # That half lives in modules/home/claude-plugins.nix. Both are required: this
    # list decides what MAY be added, that one decides what IS added.
    #
    # WHY THE EXACT `git` ENTRIES ARE HERE ALONGSIDE THE WILDCARDS, and do not
    # delete them as redundant: a `github`-form wildcard does NOT match a
    # marketplace DECLARED as a `git` source (as every non-store one of ours is).
    # MEASURED, not inferred — 2026-11-24, Claude Code 2.1.323, against the real
    # managed file from an isolated CLAUDE_CONFIG_DIR. With `anthropics/*` on this
    # list and no exact `git` entry for the repo, `marketplace add` refused both
    #   https://github.com/anthropics/claude-plugins-official.git
    #   git@github.com:anthropics/claude-plugins-official.git#main
    # as "blocked by enterprise policy". So the wildcards admit ONLY the
    # `owner/repo` (github) form, and every exact entry below is LOAD-BEARING:
    # delete one and that marketplace is refused.
    # (The test has to run against the real file. `strictKnownMarketplaces`
    # enforces only from it, and CLAUDE_CODE_MANAGED_SETTINGS_PATH does NOT deliver
    # it: an allowlist naming only a nonexistent owner still permitted
    # `kattakath/skills` — measured 2026-09-30, isolated CLAUDE_CONFIG_DIR.)
    # Strings must match BYTE FOR BYTE — `.git`, a trailing slash and an `ssh://`
    # spelling are different values. `ref` is part of the match in both
    # directions: an entry without `ref` does not cover a source that sets one,
    # and an entry WITH `ref` refused the same URL added without it (measured the
    # same day).
    #
    # NEVER let this list reach `[]`, not even transiently: an empty array is not
    # "unset", it is "allow nothing" (upstream's own table), which would block the
    # official marketplace fleet-wide. Edit it in one complete change.
    #
    # `pathPattern` covers any store-path marketplace (a `directory` source) that
    # local.claudePlugins.marketplaces accepts — none is declared today; kept so the
    # option's store-path form is not silently refused by policy. An exact path is impossible here for the same reason
    # `allowedMcpServers` was rejected in #674 — the hash rotates on every rebuild
    # and a stale entry fails SILENTLY. `^/nix/store/` is the right trust boundary
    # instead: only the Nix daemon can write there, so a path under it is already
    # something this flake put in place.
    #
    # `skills-dir` is NOT optional. Its own description: "In strictKnownMarketplaces:
    # opt the scan back IN (by default ANY allowlist blocks it)." Omitting it would
    # silently kill the ~/.claude/skills/ auto-load the moment this key appears.
    strictKnownMarketplaces = [
      # Owners trusted wholesale — a new repo under these needs no rebuild.
      {
        source = "github";
        repo = "kattakath/*";
      }
      {
        source = "github";
        repo = "anthropics/*";
      }
      {
        source = "github";
        repo = "upstash/*";
      }
      {
        source = "github";
        repo = "trailofbits/*";
      }

    ]
    # Every git-source marketplace the operator's Home Manager profile declares,
    # DERIVED from the very `extraKnownMarketplaces` it renders
    # (modules/home/claude-plugins.nix), so the spelling matches byte for byte, `ref`
    # included. A declared marketplace missing here is REFUSED at `marketplace add`
    # ("blocked by enterprise policy", measured 2026-10-26), and the hand-spelled
    # list this replaced did exactly that: it had no `ref`, so the 2026-11-25 pins
    # (`stable` + four SHAs) left 32 plugins "added but ignored" in BOTH profiles.
    ++ lib.filter (src: src.source == "git") (lib.mapAttrsToList (_: mp: mp.source) userMarketplaces)
    ++ [
      # The store-path marketplace, and the ~/.claude/skills/ auto-load.
      {
        source = "pathPattern";
        pathPattern = "^/nix/store/";
      }
      { source = "skills-dir"; }
    ];
  };

  # The install half of the ownership invariant. `install` on its own will happily
  # clobber an MDM payload and then plant our marker over it, which would make the
  # marker's claim false the moment it mattered, so the refusal has to live
  # somewhere activation can still back out of cleanly.
  #
  # nix-darwin's `checks` slot is exactly that place: spliced at
  # modules/system/activation-scripts.nix:116, BEFORE /etc, launchd, defaults and
  # Homebrew run. A guard in postActivation (:140) would instead abort with the
  # whole system already rewritten and /run/current-system not yet moved — a
  # half-applied generation, traded for nothing. Shape lifted from nix-darwin's
  # own answer to the identical problem, modules/system/etc.nix:81-91: name the
  # file, tell the operator to rename it, exit 2.
  #
  # It also runs from the boot-time activate-system daemon
  # (modules/services/activate-system/default.nix:68), where it lands AFTER
  # /run/current-system is set — so a foreign file planted while the Mac was off
  # costs that boot's `etc` and `keyboard` steps, not the generation. Same blast
  # radius as etc.nix's check, which is upstream's accepted trade.
  ownershipCheck = ''
    if [ -e ${lib.escapeShellArg target} ] && [ ! -e ${lib.escapeShellArg ownedMarker} ]; then
      printf >&2 "\x1B[1;31merror: unowned Claude Code managed settings, aborting activation\x1B[0m\n"
      printf >&2 "  %s\n" ${lib.escapeShellArg target}
      printf >&2 "exists, but this module's ownership marker does not:\n"
      printf >&2 "  %s\n" ${lib.escapeShellArg ownedMarker}
      printf >&2 "so an MDM payload or a hand-placed file owns that path and would be\n"
      printf >&2 "silently overwritten. Check there is nothing critical in it, rename it by\n"
      printf >&2 "adding .before-nix-darwin to the end, and try again — or set\n"
      printf >&2 "local.claudeManagedSettings.enable = false to leave the path alone.\n"
      exit 2
    fi
  '';

  # `install` comes from coreutils, which nix-darwin puts on the activation PATH
  # (modules/system/activation-scripts.nix:17-21, `makeBinPath [ gnugrep
  # coreutils ]`), and activation runs as root (same file, line 94 `export
  # USER=root`). So content, mode AND ownership are ASSERTED on every activation
  # by `install` itself rather than hoped for — a hand-chmod drifts back on the
  # next `activate`. `wheel` is gid 0 on macOS.
  #
  # MARKER BEFORE POLICY, and the order is the whole point. Activation runs under
  # `set -e` + `set -o pipefail` (activation-scripts.nix:88-89), so any one
  # `install` failing ends the run where it stands. Policy-first meant a marker
  # that failed to land (disk full, `chflags uchg`, EIO) stranded a root-owned
  # policy file `removeScript` could then never delete — the kill switch broken by
  # the very activation meant to arm it. Marker-first inverts the worst case to a
  # marker with no policy, which `enable = false` cleans up.
  #
  # escapeShellArg is load-bearing, not style: "Application Support" contains a
  # space, and an unquoted path would write to /Library/Application, exit 0, and
  # leave no policy and no error — a vacuous install.
  installScript = ''
    install -d -m 0755 -o root -g wheel ${lib.escapeShellArg systemDir}
    install -m 0644 -o root -g wheel ${ownedMarkerFile} ${lib.escapeShellArg ownedMarker}
    install -m 0644 -o root -g wheel ${settingsFile} ${lib.escapeShellArg target}
  '';

  # Without this branch `enable = false` would merely stop REWRITING the file:
  # the root-owned copy would survive and keep enforcing forever, and the option
  # would be decorative. `rmdir` only succeeds on an empty directory, so anything
  # else living here survives untouched.
  removeScript = ''
    if [ -e ${lib.escapeShellArg ownedMarker} ]; then
      rm -f ${lib.escapeShellArg target} ${lib.escapeShellArg ownedMarker}
      rmdir ${lib.escapeShellArg systemDir} 2>/dev/null || true
    fi
  '';
in
{
  options.local.claudeManagedSettings.enable = lib.mkEnableOption ''
    root-owned Claude Code managed settings at
    /Library/Application Support/ClaudeCode/managed-settings.json — the tier that
    outranks user, project and `--settings` scope. Disabling it REMOVES the file
    on the next activation, not merely stops rewriting it
  '';

  # Gated on isDarwin like modules/darwin/ollama-daemon.nix, even though only
  # hosts/macos.nix imports this: the path is macOS-specific (§ THE PATH above),
  # so the gate keeps the module honest if it is ever imported more widely.
  config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    # mkAfter, matching modules/system/etc.nix:42: nix-darwin's own
    # `system.checks` (macOS version, primaryUser, build users, Determinate) must
    # run first, and its `checkActivation` early-exit sits at the end of that
    # block — so a `darwin-rebuild check` skips this one, exactly as it skips
    # etc.nix's. Only the enabled branch guards: `removeScript` does its own
    # marker test and never writes.
    system.activationScripts.checks.text = lib.mkAfter (lib.optionalString cfg.enable ownershipCheck);

    # postActivation.text is `types.lines` and MERGES — core.nix, ollama-daemon.nix and
    # home-manager's nix-darwin module (nix-darwin/default.nix, user activation) all define
    # it. mkBefore: the policy must be live BEFORE home-manager runs, because HM's
    # claudeCodeMarketplaceRepoint calls `claude plugin marketplace add <url>#<ref>`, and
    # strictKnownMarketplaces only allows the pinned ref. Written after HM (measured
    # 2026-12-09: HM at line 3875 of activate, this install at 3885), every pin bump was
    # refused against the PREVIOUS allowlist, and the bumped plugin stopped loading.
    system.activationScripts.postActivation.text = lib.mkBefore (
      if cfg.enable then installScript else removeScript
    );

    # The rendered policy, surfaced so `checks.<system>.claude-managed-settings`
    # can read the BYTES this module installs rather than re-deriving them — a
    # check that rebuilt the attrset would pass while the file on disk said
    # something else. Inert: `system.build` is a plain attrset of derivations,
    # so nothing is added to the closure or to activation by naming it here.
    # Defined unconditionally, because a check that vanishes when someone sets
    # `enable = false` is a check that stops asking the question at exactly the
    # moment the answer changed.
    system.build.claudeManagedSettings = settingsFile;
  };
}

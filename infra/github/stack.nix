# ---- GitHub: repo settings, rulesets, the merge queue, Actions variables, one environment --
#
# ADR-012 step 3, GitHub half (docs/declarative-gaps-adr.md § 3 row 2). Rendered by
# modules/parts/terranix.nix (`github-plan` / `github-apply`); state encrypted in the shared
# GCS bucket like the others. Scope is the operator's two GitHub owners only (repos.nix).
#
# ADOPTED, NOT CREATED: every object predates this stack and has an `import` block, which is
# also the empty-state guard (the grafana stack's shape): with state lost, each block
# re-adopts its live object instead of creating a duplicate. The wrapper refuses an
# empty-state run where the import count and the resource count differ.
#
# ONE SOURCE FOR THE RULESET SHAPE: `kattakath/.github`'s rulesets/{main,merge-queue}.json,
# read from the pinned `kattakath-dotgithub` input. Its scripts/apply-ruleset.sh CREATES only
# (bootstrap-only since kattakath/.github 8369364d: it refuses a repo whose default branch
# already has a ruleset); this stack is the SOLE updater.
# Provider 6.13.0 does not model three pull_request fields the API returns
# (required_reviewers, dismissal_restriction, require_extra_approval_for_unattributed_changes;
# `-generate-config-out` omits them), so a drift in those three is invisible here.
# WORSE ON UPDATE: an in-place ruleset update is a full PUT without them, and GitHub then
# sets require_extra_approval_for_unattributed_changes to TRUE (measured 2026-11-26 on
# free-rag's rename; it was false). github-apply's postApply (modules/parts/terranix.nix,
# mkGithubTofu) reads every rendered ruleset back and PUTs those fields to the template's
# values, so a clean re-plan plus that step's "N checked, 0 restored" is the full check. It
# runs only after a SUCCESSFUL apply: if tofu fails partway, rulesets it already updated stay
# flipped until a re-run of github-apply (a no-change apply still runs the step).
# The same postApply writes each repo's pull_request_target allow policy over REST (no
# provider resource) and deletes it from a repo no longer listed; github-plan exits 2
# (drift) while one is missing, differs or is stray: actions-policies.nix.
#
# RENAMES: a changed repo name or slug is a REPLACE, which prevent_destroy turns into a plan
# error. Rename on GitHub first, then list it in `renamedRepos`, which renders the `moved`
# blocks (the drop guard reads them, so a move is not a drop).
#
# ORDER, declared: on Tier A, QUEUE_ENABLED makes own-branch PRs skip the heavy suite, so it
# must never exist without the merge_queue rule. `depends_on` creates the ruleset first.
#
# NOT DECLARED, on purpose:
#   - Actions SECRETS, the deploy environment's two included: the provider keeps a secret's
#     value in state (ADR-012 § 3). The user repos' CI_BOT_APP_PRIVATE_KEY is kept current
#     over REST instead (ci-bot-key.nix, modules/parts/terranix.nix ciBotKeyStep).
#   - Pages (ADR-016 § 5): deleting it turns the feature off. `pages` stays unset, so the
#     provider keeps reading it and never writes it.
#   - Private, archived and forked repos (no private name enters this public repo).
#
# SECURITY SETTINGS (operator decision 2026-12-04, fleet audit F2): this stack is the ONE
# writer of the five that kattakath/.github's apply-ruleset.sh sets at repo creation, on
# every repo in repo-settings.nix.
#   - secret scanning + push protection: `security_and_analysis` on github_repository. Only
#     those two blocks: provider 6.13.0 reads back nothing else but advanced_security
#     (flattenSecurityAndAnalysis), and a public repo returns no advanced_security, so any
#     other block would plan forever. The PATCH carries the block only when it changed.
#   - vulnerability alerts: github_repository_vulnerability_alerts. Rejected: the repo
#     resource's `vulnerability_alerts`, deprecated in 6.13.0 for this resource.
#   - Dependabot security updates: github_repository_dependabot_security_updates,
#     per repo from repo-settings.nix (default on).
#   - private vulnerability reporting: provider 6.13.0 has no resource (upstream #2399,
#     PR #2969 open), so github-apply PUTs it over REST and github-plan exits 2 while it is
#     off (modules/parts/terranix.nix, pvrStep). Retire that step when the provider ships it.
#   Both resources' delete DISABLES the feature, so they carry `lifecycle.destroy = false`
#   (a dropped entry is forgotten, never switched off), like the repos.
#
# REPOSITORIES (ADR-016 § 5, superseding the old "never declare github_repository"): every
# public repo in repo-settings.nix, with `lifecycle.destroy = false` (OpenTofu 1.12+; read at
# the pinned 1.13.9's resources/behavior.mdx): a destroy, a replace or a dropped entry becomes
# a FORGET, so tofu can never delete a repo. Every attribute is pinned at its live value
# (an unset one is sent as false or the provider default), so the first apply is import-only.
# Topics live on the same resource. `default_branch` is deprecated on it, so
# github_branch_default carries it. Rejected: archive_on_destroy (never read back, so every
# imported repo plans an update) and a wide ignore_changes (it declares nothing).
#   - Organization rulesets: the API answers 403 on the Free plan.
#   - Org package-creation policy and package visibility: neither has a REST endpoint (the
#     OpenAPI description has only GET/DELETE/restore on a package). Set by hand on
#     2026-11-25: org Settings > Packages allows Public + Private, and the
#     `devcontainer` container package is PUBLIC (irreversible; it bakes nothing
#     non-redistributable since then, which ci-closures-redistributable keeps true).
#     /fleet-doctor § E17 reads the visibility (FD-E17-ghcr-visibility).
#
# VARIABLE VALUES: derivable ones are declared (QUEUE_ENABLED, GRAFANA_URL, ROLLUP_WRITER_SA,
# the org-level OPERATOR_ID).
# The rest are per-person data (the no-data rule): the wrapper reads each from GitHub at run
# time into a TF variable, so for those the stack owns EXISTENCE, not the value. A deleted
# one fails the read, so the plan errors loudly instead of reading clean. CI_BOT_CLIENT_ID is
# read once, from the org variable, so every personal-repo copy is checked against it.
{
  lib,
  rulesetTemplates,
  orgOwner,
  # The operator's user account, the one other owner in repos.nix.
  userOwner,
  # This repo (config.fleet.repoName), whose Actions carry the rollup variables.
  fleetRepo,
  grafanaUrl,
  # The operator's numeric GitHub user id, derived (modules/parts/terranix.nix), never typed.
  operatorId,
  rollupWriterSa,
  ...
}:
let
  repos = import ./repos.nix;
  # Archived (or made private) repos the stack has stopped managing (the `removed` blocks below).
  # `securityResources = false` marks an entry that left before the security resources were
  # declared (2026-12-04), so it has none in state; a new entry omits it.
  retiredRepos = [
    {
      owner = userOwner;
      repo = "dotfiles";
      securityResources = false;
      # Its Actions variables (state addresses <slug>_<name>), forgotten with it.
      variables = [ "ci_bot_client_id" ];
    }
    {
      owner = userOwner;
      repo = "website";
      securityResources = false;
      variables = [
        "ci_bot_client_id"
        "resume_json_gist"
      ];
    }
  ];
  # Renamed repos (the `moved` blocks below). Rename on GitHub FIRST: the variable and
  # default-branch resources look the NEW name up at plan time and force a replace on a 404
  # (provider 6.13.0 util_diff.go diffRepository); a live rename keeps the repo id, which
  # makes it an in-place update.
  # An OWNER change (a transfer) is the same mechanism: `toOwner` names the new owner, and a pair
  # whose two addresses are equal is skipped (the ruleset's address carries no owner). Transfer on
  # GitHub FIRST, as for a rename. A user-to-org transfer takes TWO applies (measured 2027-01-01,
  # scrape-harness, in a scratch-state plan):
  #   1. The user repo's per-repo CI_BOT_CLIENT_ID and OPERATOR_ID stay declared, now under the org
  #      provider: state ties them to github.user, whose token gets 403 on an org repo, so neither
  #      a refresh, a destroy nor a `removed` block can reach them until the provider moves.
  #      QUEUE_ENABLED is CREATED, not imported (it does not exist yet; the ORDER rule above forbids
  #      making it by hand before the merge-queue rule).
  #   2. `userVariablesDropped = true` drops both (the org's copies reach an org repo); the drop
  #      guard names exactly those two addresses.
  renamedRepos = [
    {
      owner = userOwner;
      from = "workspace-studio";
      to = "free-rag";
      securityResources = false;
      variables = [ "ci_bot_client_id" ];
    }
    # D11 (lego-flakes Phase 2 G1c): transferred to the org on 2027-01-01; it keeps its repo id.
    {
      owner = userOwner;
      toOwner = orgOwner;
      from = "scrape-harness";
      to = "scrape-harness";
      variables = [ ];
      userVariablesDropped = true; # stage 2, after apply 1 on 2027-01-01
    }
  ];
  transfersToOrg = lib.filter (
    r: (r.toOwner or r.owner) == orgOwner && r.owner != orgOwner
  ) renamedRepos;
  # Stage 1 of a transfer (above): the old user-repo variables, kept under the org provider.
  keepsUserVariables = map (r: r.to) (
    lib.filter (r: !(r.userVariablesDropped or false)) transfersToOrg
  );
  # QUEUE_ENABLED is created on a transferred repo, never imported. Once applied it is in state,
  # so a later import block would be a no-op; leaving it out for good keeps this list stable.
  # Cost: on an EMPTY-state rebuild the import count is one short per entry, so the empty-state
  # guard refuses (loudly); drop the entry from queueCreated for that run.
  queueCreated = map (r: r.to) transfersToOrg;
  repoSettings = import ./repo-settings.nix;
  readTemplate = f: builtins.fromJSON (builtins.readFile "${rulesetTemplates}/rulesets/${f}");

  # An address-safe name: `.github` -> dotgithub, `kattakath.github.io` -> kattakath_github_io.
  slug =
    repo:
    lib.replaceStrings [ "." "-" ] [ "_" "_" ] (
      if lib.hasPrefix "." repo then "dot" + lib.removePrefix "." repo else repo
    );
  providerFor = owner: lib.optionalAttrs (owner != orgOwner) { provider = "github.user"; };

  # The REST shape (a list of typed rules) -> the provider's one `rules` block.
  unmodelled = [
    "required_reviewers"
    "dismissal_restriction"
    "require_extra_approval_for_unattributed_changes"
  ];
  toRule =
    r:
    if r.type == "pull_request" then
      { pull_request = removeAttrs r.parameters unmodelled; }
    else if r.type == "required_status_checks" then
      {
        required_status_checks = {
          inherit (r.parameters) do_not_enforce_on_create strict_required_status_checks_policy;
          required_check = map (c: {
            inherit (c) context integration_id;
          }) r.parameters.required_status_checks;
        };
      }
    else if r.type == "merge_queue" then
      { merge_queue = r.parameters; }
    else if
      lib.elem r.type [
        "creation"
        "deletion"
        "update"
        "non_fast_forward"
        "required_linear_history"
        "required_signatures"
      ]
      && !(r ? parameters)
    then
      { ${r.type} = true; }
    else
      throw "infra/github: ruleset rule type '${r.type}' has no mapping to the provider schema";

  toRuleset =
    owner: repo: api:
    providerFor owner
    // {
      inherit (api) name target enforcement;
      repository = repo;
      conditions.ref_name = api.conditions.ref_name;
      inherit (api) bypass_actors;
      rules = lib.foldl' (acc: r: acc // toRule r) { } api.rules;
      # A destroy drops the branch protection, and with Tier A's QUEUE_ENABLED still set an
      # own-branch PR would merge with the suite skipped.
      lifecycle.prevent_destroy = true;
    };

  # Tier is derived from the owner (repos.nix header); the queue rule only on Tier A.
  mainTemplate =
    owner:
    let
      base = readTemplate "main.json";
    in
    if owner == orgOwner then
      base // { rules = base.rules ++ [ (readTemplate "merge-queue.json") ]; }
    else
      base;

  # The one bespoke ruleset (repos.nix): release tags may not be deleted, moved or forced.
  releaseTags = {
    name = "release tags";
    target = "tag";
    enforcement = "active";
    conditions.ref_name = {
      include = [ "refs/tags/v*" ];
      exclude = [ ];
    };
    bypass_actors = [ ];
    rules = map (type: { inherit type; }) [
      "deletion"
      "non_fast_forward"
      "update"
    ];
  };

  rulesetEntries = lib.concatLists (
    lib.mapAttrsToList (
      owner: byRepo:
      lib.concatLists (
        lib.mapAttrsToList (
          repo: ids:
          [
            {
              inherit owner repo;
              addr = slug repo;
              id = ids.main;
              value = toRuleset owner repo (mainTemplate owner);
            }
          ]
          ++ lib.optional (ids ? releaseTags) {
            inherit owner repo;
            addr = "${slug repo}_release_tags";
            id = ids.releaseTags;
            value = toRuleset owner repo releaseTags;
          }
        ) byRepo
      )
    ) repos
  );

  # Variables: one entry per (repo, name). `value` is a literal or a `var.*` reference.
  variableEntries = lib.concatLists (
    lib.mapAttrsToList (
      owner: byRepo:
      lib.concatLists (
        lib.mapAttrsToList (
          repo: _:
          let
            mk = name: value: extra: {
              inherit owner repo name;
              addr = "${slug repo}_${lib.toLower name}";
              value =
                providerFor owner
                // {
                  repository = repo;
                  variable_name = name;
                  inherit value;
                }
                // extra;
            };
          in
          (
            if owner == orgOwner then
              [
                (
                  mk "QUEUE_ENABLED" "true" { depends_on = [ "github_repository_ruleset.${slug repo}" ]; }
                  // lib.optionalAttrs (lib.elem repo queueCreated) { noImport = true; }
                )
              ]
              ++ lib.optionals (lib.elem repo keepsUserVariables) [
                (mk "CI_BOT_CLIENT_ID" "\${var.ci_bot_client_id}" { })
                (mk "OPERATOR_ID" operatorId { })
              ]
            else
              # An org variable never reaches a user-owned repo, so these two are per repo.
              # OPERATOR_ID gates the shared auto-merge arm (kattakath/.github) to the
              # operator's own PRs; unset there it fails closed (operator decision 2026-12-22).
              [
                (mk "CI_BOT_CLIENT_ID" "\${var.ci_bot_client_id}" { })
                (mk "OPERATOR_ID" operatorId { })
              ]
          )
          ++ lib.optionals (owner == orgOwner && repo == fleetRepo) [
            (mk "GRAFANA_URL" grafanaUrl { })
            (mk "ROLLUP_SHEET_ID" "\${var.rollup_sheet_id}" { })
            (mk "ROLLUP_WIF_PROVIDER" "\${var.rollup_wif_provider}" { })
            (mk "ROLLUP_WRITER_SA" rollupWriterSa { })
            # Read by the gws-chrome wrapper at run time; without either, that stack cannot plan.
            (mk "GWS_CUSTOMER_ID" "\${var.gws_customer_id}" { })
            (mk "GWS_CHROME_ORG_UNIT_ID" "\${var.gws_chrome_org_unit_id}" { })
          ]
        ) byRepo
      )
    ) repos
  );

  # One entry per public repo. Both owners have a `.github`, so the address carries the owner.
  repositoryEntries = lib.concatLists (
    lib.mapAttrsToList (
      owner: byRepo:
      lib.mapAttrsToList (repo: settings: {
        inherit owner repo;
        addr = "${if owner == orgOwner then "org" else "user"}_${slug repo}";
        id = repo;
        value =
          providerFor owner
          // removeAttrs settings [
            "default_branch"
            "dependabot_security_updates"
          ]
          // {
            name = repo;
            security_and_analysis = {
              secret_scanning.status = "enabled";
              secret_scanning_push_protection.status = "enabled";
            };
            lifecycle = {
              destroy = false;
              # `archived` defaults to false and the provider PATCHes it on any update, so
              # a repo archived by hand would be UNARCHIVED by the next apply (provider
              # 6.13.0 resourceGithubRepositoryUpdate skips only when the new value is
              # true). Ignoring it keeps the live value, which makes that update a no-op.
              ignore_changes = [ "archived" ];
            };
          };
        branch = providerFor owner // {
          repository = "\${github_repository.${
            if owner == orgOwner then "org" else "user"
          }_${slug repo}.name}";
          branch = settings.default_branch;
          lifecycle.destroy = false;
        };
        # Security resources (header § SECURITY SETTINGS); both import by the bare repo name.
        vulnerabilityAlerts = providerFor owner // {
          repository = repo;
          enabled = true;
          lifecycle.destroy = false;
        };
        dependabotSecurityUpdates = providerFor owner // {
          repository = repo;
          enabled = settings.dependabot_security_updates or true;
          # GitHub refuses Dependabot security updates while alerts are off.
          depends_on = [
            "github_repository_vulnerability_alerts.${if owner == orgOwner then "org" else "user"}_${slug repo}"
          ];
          lifecycle.destroy = false;
        };
      }) byRepo
    ) repoSettings
  );

  byAddr = entries: lib.listToAttrs (map (e: lib.nameValuePair e.addr e.value) entries);
  importOf =
    type: e:
    {
      to = "${type}.${e.addr}";
      id = "${e.repo}:${toString (e.id or e.name)}";
    }
    // providerFor e.owner;

  # sensitive: keeps the ids out of saved plan output (the drift check's logs).
  dataVar = description: {
    type = "string";
    sensitive = true;
    inherit description;
  };
  # Inside a value, not around the module: a top-level assert forces the module arguments
  # while the module system is still computing them (infinite recursion).
  checked =
    assert lib.assertMsg (repos ? ${orgOwner}) "infra/github/repos.nix has no '${orgOwner}' owner";
    assert lib.assertMsg (
      userOwner != orgOwner && repos ? ${userOwner}
    ) "infra/github/repos.nix has no '${userOwner}' owner";
    assert lib.assertMsg (
      lib.length (lib.attrNames repos) == 2
    ) "infra/github/repos.nix must hold exactly the org and the personal owner";
    # The variable entries match on these names with lib.optional(s), so a rename that
    # missed repos.nix would silently drop the variables instead of failing.
    assert lib.assertMsg (
      repos.${orgOwner} ? ${fleetRepo}
    ) "infra/github/repos.nix has no '${orgOwner}/${fleetRepo}' (fleetRepo)";
    assert lib.assertMsg (lib.allUnique (
      map (e: e.addr) (rulesetEntries ++ variableEntries)
    )) "infra/github: two repos slug to one resource address";
    assert lib.assertMsg (lib.allUnique (
      map (e: e.addr) repositoryEntries
    )) "infra/github: two repos slug to one repository address";
    assert lib.assertMsg (
      lib.attrNames repoSettings == lib.attrNames repos
    ) "infra/github/repo-settings.nix must hold exactly the owners repos.nix holds";
    lib.id;
in
{
  terraform.required_providers.github.source = "integrations/github";

  # The default provider is the org; `github.user` is the operator's personal account.
  # One fine-grained token per owner (a fine-grained PAT covers exactly one): the default
  # reads GITHUB_TOKEN from the environment, the alias takes its own via a TF variable.
  provider.github = checked [
    { owner = orgOwner; }
    {
      alias = "user";
      owner = userOwner;
      token = "\${var.github_user_token}";
    }
  ];

  variable = {
    ci_bot_client_id = dataVar "The CI App's client id (org variable CI_BOT_CLIENT_ID).";
    rollup_sheet_id = dataVar "Drive id of the fleet-history Sheet (repo variable ROLLUP_SHEET_ID).";
    rollup_wif_provider = dataVar "The rollup's WIF provider path (repo variable ROLLUP_WIF_PROVIDER).";
    gws_customer_id = dataVar "The Workspace customer id (repo variable GWS_CUSTOMER_ID).";
    gws_chrome_org_unit_id = dataVar "The enrolled-browsers unit id (repo variable GWS_CHROME_ORG_UNIT_ID).";
    # A credential, not data, in the same sensitive-string shape (TF_VAR_github_user_token).
    github_user_token = dataVar "The ${userOwner} owner's fine-grained PAT (Keychain).";
  };

  import =
    # A repository and its default branch import by the bare repo name.
    lib.concatMap (
      e:
      map
        (
          type:
          {
            to = "${type}.${e.addr}";
            inherit (e) id;
          }
          // providerFor e.owner
        )
        [
          "github_repository"
          "github_branch_default"
          "github_repository_vulnerability_alerts"
          "github_repository_dependabot_security_updates"
        ]
    ) repositoryEntries
    ++ map (importOf "github_repository_ruleset") rulesetEntries
    ++ map (importOf "github_actions_variable") (lib.filter (e: !(e.noImport or false)) variableEntries)
    ++ [
      {
        to = "github_actions_organization_variable.ci_bot_client_id";
        id = "CI_BOT_CLIENT_ID";
      }
      {
        to = "github_repository_environment.jsonresume_connect_production";
        id = "jsonresume-connect:production";
      }
    ];

  # RETIRED repos (ADR-016 § 8): archived on GitHub, so the stack stops managing them.
  # A `removed` block with destroy = false is a FORGET, never a delete (OpenTofu 1.7+);
  # their entries leave repo-settings.nix and repos.nix in the same change. The drop guard
  # still lists these addresses, and its override (GITHUB_ALLOW_DROPS=1) approves EVERY
  # dropped address, not just these: before typing yes, check its list names only them.
  removed = lib.concatMap (
    r:
    map
      (from: {
        inherit from;
        lifecycle.destroy = false;
      })
      (
        [
          "github_repository.${if r.owner == orgOwner then "org" else "user"}_${slug r.repo}"
          "github_branch_default.${if r.owner == orgOwner then "org" else "user"}_${slug r.repo}"
          "github_repository_ruleset.${slug r.repo}"
        ]
        # securityResources = false: retired or renamed before these were declared (never in state).
        ++ lib.optionals (r.securityResources or true) (
          map (t: "${t}.${if r.owner == orgOwner then "org" else "user"}_${slug r.repo}") [
            "github_repository_vulnerability_alerts"
            "github_repository_dependabot_security_updates"
          ]
        )
        ++ map (v: "github_actions_variable.${slug r.repo}_${v}") r.variables
      )
  ) retiredRepos;

  # RENAMED repos: each address that carries the slug moves to the new slug, so a rename is
  # an in-place update, never a replace (which prevent_destroy refuses). Except the two
  # security resources: `repository` is ForceNew on both (6.13.0), so they plan a replace,
  # which destroy = false makes forget + create (re-enable only; the plan lists FORGETS).
  moved = lib.concatMap (
    r:
    let
      sideOf = o: if o == orgOwner then "org" else "user";
      fromSide = sideOf r.owner;
      toSide = sideOf (r.toOwner or r.owner);
      # f gets the side and the slug, so an owner change moves the owner-keyed addresses.
      pair = f: {
        from = f fromSide (slug r.from);
        to = f toSide (slug r.to);
      };
    in
    lib.filter (p: p.from != p.to) (
      [
        (pair (side: s: "github_repository.${side}_${s}"))
        (pair (side: s: "github_branch_default.${side}_${s}"))
        (pair (_: s: "github_repository_ruleset.${s}"))
      ]
      ++ lib.optionals (r.securityResources or true) [
        (pair (side: s: "github_repository_vulnerability_alerts.${side}_${s}"))
        (pair (side: s: "github_repository_dependabot_security_updates.${side}_${s}"))
      ]
      ++ map (v: pair (_: s: "github_actions_variable.${s}_${v}")) r.variables
    )
  ) renamedRepos;

  # The deploy gate's reviewer, read by login so no account id is written here.
  data.github_user.operator = {
    provider = "github.user";
    username = userOwner;
  };

  resource = {
    # The one deploy gate in the fleet: a release there pushes to a live Apps Script
    # deployment, and this environment is what makes that wait for the operator
    # (read 2026-11-18: one required reviewer, protected branches only). Its two secrets
    # stay out, for the reason given for Actions secrets above. prevent_destroy because
    # deleting an environment deletes those secrets with it.
    github_repository_environment.jsonresume_connect_production = {
      provider = "github.user";
      repository = "jsonresume-connect";
      environment = "production";
      can_admins_bypass = true;
      prevent_self_review = false;
      reviewers = [ { users = [ "\${data.github_user.operator.id}" ]; } ];
      deployment_branch_policy = [
        {
          protected_branches = true;
          custom_branch_policies = false;
        }
      ];
      lifecycle.prevent_destroy = true;
    };
    github_repository = byAddr repositoryEntries;
    github_branch_default = lib.listToAttrs (
      map (e: lib.nameValuePair e.addr e.branch) repositoryEntries
    );
    github_repository_vulnerability_alerts = lib.listToAttrs (
      map (e: lib.nameValuePair e.addr e.vulnerabilityAlerts) repositoryEntries
    );
    github_repository_dependabot_security_updates = lib.listToAttrs (
      map (e: lib.nameValuePair e.addr e.dependabotSecurityUpdates) repositoryEntries
    );
    github_repository_ruleset = byAddr rulesetEntries;
    github_actions_variable = byAddr variableEntries;
    github_actions_organization_variable.ci_bot_client_id = {
      variable_name = "CI_BOT_CLIENT_ID";
      value = "\${var.ci_bot_client_id}";
      visibility = "all";
    };
    # The ONE home workflows read the operator's id from (`vars.OPERATOR_ID`), in place of
    # the numeric literal each guard and assignee used to type. A DERIVABLE value, so declared outright
    # (VARIABLE VALUES above); the daily terranix-drift plan reports a hand edit. Unset,
    # `vars.OPERATOR_ID` is "" and coerces to 0 in an `==`, so an id guard fails CLOSED.
    github_actions_organization_variable.operator_id = {
      variable_name = "OPERATOR_ID";
      value = operatorId;
      visibility = "all";
    };
  };
}

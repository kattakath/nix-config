# ---- terranix (Nix -> OpenTofu JSON) and its tofu app families (`nix flake show`) -
#
# Renderers + `writeShellApplication` wrappers, moved verbatim from flake.nix's
# `let` (ADR-002 wave 2). Every guard here — the site-free refusal, the
# unpublish refusal, the pinned 0700 state directory — is a recorded incident,
# not hygiene; none of it is rewritten, only rehomed.
#
# `cfTunnelConfig` joins `flake.lib`
# ALONGSIDE the builders in modules/parts/compose.nix. That is only possible
# because `flake.lib` is declared `lazyAttrsOf raw` in
# modules/parts/lib-option.nix — under flake-parts' freeform `types.unique`
# default, these two files would be a merge conflict.
#
# upstream option terranix.flakeModule (`perSystem.terranix.terranixConfigurations`,
# pinned terranix/flake-module.nix) exists → NOT using it, because (read 2026-11-28):
#   · its default package/app IS `result.scripts.apply` (terranix/flake-module.nix:214),
#     so a bare `nix run .#<stack>` would apply with no saved, reviewed plan;
#   · it ships a `destroy` script per stack (terranix/flake-module.nix:166) the bash
#     guard would have to block;
#   · `workdir` DEFAULTS to the bare stack name (terranix/flake-module.nix:95,
#     `default = name`), used as `cd ${workdir}` (:126) — CWD-relative unless every stack
#     overrides it with an absolute path, and tofu running in whatever the CWD happened
#     to be is how state was lost TWICE.
# It would remove ~15 lines of preamble per wrapper; every guard below would still have
# to live in its `prefixText`. Revisit if upstream gains a plan-first default app and an
# absolute default state dir.
{
  config,
  inputs,
  withSystem,
  ...
}:
let
  inherit (inputs) nixpkgs terranix;

  # Keychain item NAMES, one spelling each (modules/_lib/keychain-items.nix).
  items = import ../_lib/keychain-items.nix;

  # The stack list and each stack's state dir name; the Claude guardrails read the same list.
  stacks = import ../_lib/terranix-stacks.nix;

  # The login-Keychain item every Cloudflare stack's unset-token guard tells the operator to use.
  cfTokenItem = items.cloudflare.api;

  # The healthchecks.io project API key's handle. One project, one key, so `api` rather
  # than a per-stack name.
  hcApiKeyItem = items.healthchecksApi;

  # The Grafana stack's two Keychain items (ADR-012 step 2).
  grafanaTokenItem = items.grafana.terranixToken;
  grafanaSmTokenItem = items.grafana.smToken;
  grafanaCloudTokenItem = items.grafana.cloudToken;
  grafanaLiLogsTokenItem = items.grafana.otlp.liLogsToken;

  # The GitHub stack's credentials (ADR-012 step 3): one fine-grained PAT per owner, since
  # a fine-grained token covers exactly one. Each needs Administration + Variables WRITE
  # even for a plan: the API returns a ruleset's `bypass_actors` only to a writer, so a
  # read-only token plans a phantom diff. The org token also feeds gws-chrome.
  githubOrgTokenItem = items.githubPat orgName;
  githubUserTokenItem = items.githubPat userName;

  inherit (config.fleet)
    domainName
    cloudflareAccountId
    cloudflareZoneId
    hostedSites
    heartbeats
    heartbeatChannels
    accessOrg
    gcpBillingAccountId
    gcpBudgetAmount
    gcpBudgetCurrency
    gcpAutomationServiceAccount
    addonGcpProjectId
    gcpProjectId
    gcpProjectNumber
    gcpStateBucket
    gcpStateBucketLocation
    googleAccount
    orgName
    repoName
    userName
    grafanaRegion
    grafanaUrl
    grafanaExposureReader
    ;

  # The Grafana rollup's writer service account, ONE spelling: infra/gcp/foundation.nix
  # creates it from this account id, and infra/github/stack.nix is handed its email.
  rollupWriterAccountId = "grafana-rollup-writer";

  # The Chrome-policy service account, ONE spelling for the same reason:
  # infra/gcp/foundation.nix creates it from this account id, and the gws-chrome
  # stack is handed its email to mint a token for.
  wsDomainAdminAccountId = "ws-domain-admin";

  # kattakath.com's records, as a PLAIN LIST rather than a `fleet.*` option.
  # Reading them through the module system recursed: `config` inside a terranix
  # `_module.args` block resolves to that module's own config (measured
  # 2026-09-22, the error names `dnsRecords` rather than the cause). One consumer,
  # so an option bought nothing anyway.
  dnsRecords = import ../../infra/cloudflare/kattakath-dns.nix;

  zoneRedirects = import ../../infra/cloudflare/kattakath-redirects.nix;

  # Per-system nixpkgs accessor (legacyPackages avoids a redundant eval). The
  # tofu builders below take a `system` rather than a `pkgs`, so they keep
  # their original shape; inside `perSystem` this is the same value as the
  # `pkgs` module argument (flake-parts modules/nixpkgs.nix:18-22 defines that
  # as `inputs'.nixpkgs.legacyPackages`).
  pkgsFor = system: nixpkgs.legacyPackages.${system};

  # ---- Guard snippets the wrappers share -----------------------------------
  # One body each, so a fix to a guard lands on every stack that carries it. Only the
  # per-stack WORDS are parameters; each call site keeps its own comment on why the
  # stack needs the guard. Each returns text with no trailing newline, so a call on a
  # line of its own renders exactly the block it replaced.
  #
  # Every word parameter lands inside double quotes in a REFUSAL path, so `literal`
  # refuses at eval any text holding " $ ` or \ — a backtick there would run as a
  # command in the very guard meant to stop the run.
  literal =
    l:
    assert nixpkgs.lib.assertMsg (
      builtins.match ".*[\"$`\\\\].*" l == null
    ) "terranix guard text must be literal (no \" $ ` or \\): ${l}";
    l;

  # stateListGuard: absent state and UNREADABLE state are different answers. `tofu
  # state list` exits 1 for both, so it discriminates on "No state file was found"
  # (mkCfTunnelTofu has the measurement). Absent is an empty roster; unreadable refuses.
  stateListGuard =
    whyLines:
    nixpkgs.lib.concatStringsSep "\n" (
      [
        "if ! tofu state list > .state-addrs.raw 2> .state-list.err; then"
        "  if grep -qF \"No state file was found\" .state-list.err; then"
        "    : > .state-addrs.raw"
        "  else"
        "    echo \"REFUSING: 'tofu state list' failed, so this run cannot tell whether\" >&2"
      ]
      ++ map (l: "    echo \"  ${literal l}\" >&2") whyLines
      ++ [
        "    sed 's/^/    /' .state-list.err >&2"
        "    exit 1"
        "  fi"
        "fi"
      ]
    );

  # dropGuard: state MINUS render MINUS moved-from (comm -23 over the sorted address lists the caller
  # wrote) is what an apply would DELETE. Refuses unless `<env>_ALLOW_DROPS=1`, an
  # override of its own so standing down another guard never stands this one down.
  dropGuard =
    {
      name,
      env,
      what,
      whyLines,
    }:
    nixpkgs.lib.concatStringsSep "\n" (
      [
        # A `moved` block's FROM is a move, not a drop. Its TO must be rendered, or tofu
        # would move the object to an address nothing declares and then delete it.
        "jq -r '.moved // [] | .[].from' config.tf.json | sort > .moved-from"
        "unrendered=$(jq -r '.moved // [] | .[].to' config.tf.json | sort | comm -23 - .render-addrs)"
        "if [ -n \"$unrendered\" ]; then"
        "  echo \"REFUSING: a 'moved' block targets an address the render does not declare:\" >&2"
        "  printf '%s\\n' \"$unrendered\" | sed 's/^/    /' >&2"
        "  exit 1"
        "fi"
        "dropped=$(comm -23 .state-addrs .render-addrs | comm -23 - .moved-from)"
        "if [ -n \"$dropped\" ]; then"
        "  echo \"REFUSING: this render DROPS ${literal what} that state already holds:\" >&2"
        "  printf '%s\\n' \"$dropped\" | sed 's/^/    /' >&2"
      ]
      ++ map (l: "  echo \"  ${literal l}\" >&2") whyLines
      ++ [
        "  echo \"    ${env}_ALLOW_DROPS=1 nix develop -c nix run .#${name}\" >&2"
        "  [ \"\${${env}_ALLOW_DROPS:-}\" = \"1\" ] || exit 1"
        "  echo \"WARNING: ${env}_ALLOW_DROPS=1 set — proceeding with the deletions.\" >&2"
        "fi"
      ]
    );

  # refuseAutoApprove: an unattended apply skips the one read the guards exist to force.
  refuseAutoApprove =
    lines:
    nixpkgs.lib.concatStringsSep "\n" (
      [
        "for a in \"$@\"; do"
        "  case \"$a\" in"
        "    -auto-approve|--auto-approve)"
      ]
      ++ map (l: "      echo \"${literal l}\" >&2") lines
      ++ [
        "      exit 1"
        "      ;;"
        "  esac"
        "done"
      ]
    );

  # ---- Cloudflare TUNNEL provisioning (terranix -> OpenTofu) --------------
  # Renders infra/cloudflare/raspberry-tunnel.nix (the remotely-managed tunnel +
  # ingress + proxied CNAME + connector-token output for raspberry) to its own
  # config.tf.json, per system.
  cfTunnelConfig =
    {
      system,
      # Same hostedSites shape/default as mkNixos. cf-tunnel-plan/-apply below pass
      # config.fleet.hostedSites; cf-tunnel-destroy passes nothing (zero sites).
      hostedSites ? [ ],
    }:
    terranix.lib.terranixConfiguration {
      inherit system;
      # domainName is the zone name, plus the account/zone ids — threaded from
      # the single flake bindings above (one source of truth, no re-hardcoding).
      modules = [
        ../../infra/cloudflare/raspberry-tunnel.nix
        ../../infra/cloudflare/tunnel-connector-probe.nix
        (tofuGcsBackend "cf-tunnel")
        {
          _module.args = {
            # heartbeats: the connector probe's slug and cron (tunnel-connector-probe.nix).
            inherit domainName hostedSites heartbeats;
            accountId = cloudflareAccountId;
            zoneId = cloudflareZoneId;
            accessIdpId = accessOrg.googleIdp.id;
            # The operator's Workspace account, as the DELIVERY ADDRESS for this
            # stack's incoming `cloudflare_notification_policy`
            # (alert_type = "tunnel_health_event"). A notification policy carries
            # its recipients inline, so the address has to reach the render.
            # `config.fleet.googleAccount` is the CANONICAL identity
            # (docs/identity-and-offboarding.md); an email literal in
            # raspberry-tunnel.nix would be a second copy. Same name as
            # gcpFoundationConfig's `operatorAccount`, so one value has one spelling.
            operatorAccount = googleAccount;
          };
        }
      ];
    };

  # `--help` for every terranix wrapper (the CLI contract: kattakath/skills' nix-dev-toolkit
  # skill). It is the FIRST line of each wrapper's text, so --help prints and exits 0 before any
  # credential check, tofu call or state directory is touched. Checked by
  # checks.<system>.cli-contract (static) and checks.<system>.terranix-help (it runs --help).
  # `state` is the builder's to say: mkGcpFoundationTofu passes "local, on purpose" (that
  # stack creates the bucket every other backend lives in); every other wrapper has a GCS backend.
  tofuHelp = tofuHelpWithState "its GCS backend";
  tofuHelpWithState =
    state: name:
    let
      action = nixpkgs.lib.last (nixpkgs.lib.splitString "-" name);
    in
    ''
      case "''${1:-}" in
        -h | --help)
          cat <<'TOFUHELP'
      ${name}: OpenTofu `${action}` for this stack's terranix render (state: ${state}).
      Usage: nix develop -c nix run .#${name}
        Run it bare first: a missing credential fails before tofu runs, and the error names
        the exact `secret exec` line. Every stack has a -plan; run it before any -apply.
        -h, --help   print this and exit 0 (runs nothing, touches no state)
      Exit: 0 done; 1 failed or a guard refused. Docs: docs/map/infra.md
      TOFUHELP
          exit 0
          ;;
      esac
    '';

  # writeShellApplication wrapper around `tofu <action>` for the rendered
  # raspberry tunnel config (guards on CLOUDFLARE_API_TOKEN, copies the read-only
  # rendered config out of the store first). It never prints the connector token: the one
  # reader of it is cf-tunnel-token below, which writes it to a FILE.
  mkCfTunnelTofu =
    {
      system,
      name,
      action,
      hostedSites ? [ ],
    }:
    let
      pkgs = pkgsFor system;
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      inherit name;
      # The Keychain item packages/terranix-drift.nix hands this stack (names only).
      passthru.terranixDriftEnv.CLOUDFLARE_API_TOKEN = cfTokenItem;
      # coreutils/gnugrep/gnused/jq are for the DROPPED-RECORD guard below (jq reads
      # the render's `moved` blocks). Pinning them is the point: the guard is the
      # thing standing between a bad render and four deleted zones, so it must not
      # resolve `comm` or `jq` off the caller's ambient PATH.
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.jq
      ];
      # SEVEN scopes, not four: since #737 the stack owns the SSH Access app + policy, and a
      # four-scope token 403s on the policy (measured 2026-10-02, see mkCfTunnelImport).
      # The 7th, Workers Scripts:Edit, is for the rogue-connector detector Worker
      # (infra/cloudflare/tunnel-connector-probe.nix). The live token holds it (2026-12-09).
      # The two Account group NAMES come from Cloudflare's permission registry, not the
      # 403, and have not yet been exercised with a re-scoped token.
      text = ''
        ${tofuHelp name}
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN is unset." >&2
          echo "  Which handle: infra/cloudflare/raspberry-tunnel.nix, its ADOPTION IS IMPORT-FIRST block:" >&2
          echo "    nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:<handle> -- nix run .#${name}" >&2
          echo "  The token needs SEVEN scopes (the Account ones below are easy to miss):" >&2
          echo "    Account > Workers Scripts:Edit            the rogue-connector detector Worker" >&2
          echo "    Account > Cloudflare Tunnel:Edit          (Personal account only)" >&2
          echo "    Account > Access: Apps and Policies:Edit  the SSH gate + its policy (#737)" >&2
          echo "    Account > Notifications:Edit              the tunnel-health alert policy" >&2
          echo "    Zone    > DNS:Edit                       on ${domainName} + every hosted site zone" >&2
          echo "    Zone    > Zone Settings:Edit             on the same zones" >&2
          echo "    Zone    > Dynamic URL Redirects:Edit     on the same zones (www->apex rulesets)" >&2
          echo "  Without the Access group this stack 403s on the POLICY, not on the" >&2
          echo "  tunnel — the token reads the tunnel token data source fine first." >&2
          echo "  See cf-tunnel-import for the MEASURED 403: the handle, request and response." >&2
          exit 1
        fi
        # DURABLE STATE DIR — the root cause of losing state twice was running
        # `tofu` in whatever directory happened to be the CWD, leaving a
        # gitignored, unbacked-up state file behind. Pin the working directory
        # to an XDG state path instead, so state has one stable home no matter
        # where the app is invoked from. NOTE: the state PAYLOAD carries the tunnel
        # connector token (a `data` source result) — encrypted at rest since
        # ADR-005, but the dir is still 0700 and must never be committed or synced.
        ${savedPlanArgs pkgs action}
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "cf-tunnel"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        # 0600 on everything written from here on. The umask covers the local
        # scratch — the rendered config.tf.json and the guards' address lists.
        umask 077
        # The tfstate chmod is NOT a GCS-era vestige, and this is the one line of
        # why for every wrapper that carries it: ADR-005 moved this stack's state to the bucket
        # but did not delete the local copy tofu wrote during the migration, so a
        # `terraform.tfstate.backup` still sits in this XDG dir. Measured
        # 2026-09-22 by reading the bytes: it is ENCRYPTED, same
        # `key_provider.pbkdf2.fleet` envelope as the remote object, one serial
        # behind it — NOT the pre-migration plaintext an earlier draft of this
        # comment claimed. It is a redundant offline snapshot, not an exposure.
        # Only gcp-foundation still writes these files live (and its local state is
        # encrypted too); the others keep the line because 0600 on a stale
        # encrypted state costs nothing and the file is real.
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${cfTunnelConfig { inherit system hostedSites; }} config.tf.json

        # SITE-FREE GUARD — the twin of the `deploy` trap. A caller that passes
        # no `hostedSites` (or an accidentally emptied one) renders a tunnel
        # whose ingress is SSH + the catch-all 404 and NO site DNS/redirects. A
        # successful apply of that would take every site dark and delete the
        # records/rulesets from state, while reporting SUCCESS.
        # One ingress entry == SSH only; two == SSH + catch-all, still site-free.
        ingress_count=$(
          ${pkgs.jq}/bin/jq '
            [.resource.cloudflare_zero_trust_tunnel_cloudflared_config.raspberry.config.ingress[]?]
            | length' config.tf.json
        )
        if [ "''${ingress_count:-0}" -le 2 ]; then
          echo "REFUSING: rendered config is SITE-FREE (ingress entries: ''${ingress_count})." >&2
          echo "  Applying it would blank the live tunnel's ingress and delete" >&2
          echo "  every site CNAME + www->apex ruleset that is in state." >&2
          echo "  Override only if you genuinely mean a site-free tunnel:" >&2
          echo "    CF_TUNNEL_ALLOW_SITE_FREE=1 nix develop -c nix run .#${name}" >&2
          [ "''${CF_TUNNEL_ALLOW_SITE_FREE:-}" = "1" ] || exit 1
          echo "WARNING: CF_TUNNEL_ALLOW_SITE_FREE=1 set — proceeding site-free." >&2
        fi

        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        # DROPPED-RECORD GUARD — the site-free check above is an ABSOLUTE FLOOR,
        # so it only fires when EVERY site is gone. A render that keeps one site
        # and drops three sails past it (ingress 3 > 2) and then deletes three
        # CNAMEs and three www->apex rulesets while reporting success. The floor
        # cannot see that, because it never looks at what is already live.
        # This does: compare the addresses state holds against the addresses this
        # render declares, and refuse on any DROP.
        #
        # Read through an `if`, never `|| true`: a locked, corrupt or
        # otherwise-unreadable state would yield an empty list, which reads as
        # "nothing to lose" — a guard that fails OPEN exactly when it matters.
        # Refuses unconditionally: this used to fall through to a "first apply,
        # nothing to drop" branch whenever a local `terraform.tfstate` was absent,
        # which ADR-005 made ALWAYS true by moving state to GCS — so the guard
        # failed open in precisely the case it exists for.
        # ABSENT state and UNREADABLE state are different answers, and conflating
        # them either way is a wrong diagnosis. `tofu state list` exits 1 for BOTH
        # (measured against the pinned opentofu: absent state prints
        # "No state file was found"), so discriminate on the message: absent means
        # an empty roster and the actionable guards below, unreadable means this
        # run genuinely cannot tell and must refuse.
        ${stateListGuard [
          "an apply would delete live records. Proceeding blind is the one"
          "thing this guard exists to prevent. tofu said:"
        ]}
        # EVERY cloudflare_* type, not an allow-list of two. The first version of
        # this guard named `dns_record|ruleset` and therefore inspected 2 of the 6
        # types the config renders — so a render dropping
        # `cloudflare_zero_trust_access_application.raspberry_ssh` (the SSH Access gate
        # that VANISHED on 2026-08-20 and took ssh plus both deploy legs with it)
        # or any `cloudflare_zone_setting` (the ssl=strict / min_tls / HSTS floor)
        # passed both this check and the floor above, and was applied. An
        # allow-list is the wrong shape here: the failure mode of forgetting to
        # add a type is silent deletion, so the default must be "covered".
        grep -E '^cloudflare_[a-z0-9_]+\.' .state-addrs.raw \
          | sort > .state-addrs || true
        ${pkgs.jq}/bin/jq -r '
          .resource // {} | to_entries[] | .key as $type
          | .value | keys[] | $type + "." + .
        ' config.tf.json | sort > .render-addrs
        # EMPTY-STATE GUARD — the mirror of the drop check, and the hole it
        # closes was found the same day the drop check shipped. The comparison
        # above is state MINUS render, so an EMPTY state yields an empty
        # difference and refuses nothing, while the floor check passes because
        # the render is full. Both guards are blind to a CREATE over live infra.
        #
        # That is not hypothetical here: tofu state is per-USER, under this
        # account's XDG_STATE_HOME. A second admin on this Mac has no such
        # directory, so `tofu` from their session sees a pristine workspace and
        # plans to create a tunnel, DNS records and Access objects that already
        # exist. State has been lost twice before from a wrong working directory;
        # this is the same wound through a different door.
        #
        # A genuine first apply is indistinguishable from that by construction —
        # both are "no state, full render" — so this refuses BOTH and makes the
        # first apply say so explicitly. First applies are rare and deliberate;
        # the accident is neither.
        render_count=$(wc -l < .render-addrs | tr -d ' ')
        if [ ! -s .state-addrs ] && [ "''${render_count:-0}" -gt 0 ]; then
          echo "REFUSING: state is EMPTY but this render declares ''${render_count} resource(s)." >&2
          echo "  Working directory: $state_dir" >&2
          echo "  Applying now would try to CREATE infrastructure that may already" >&2
          echo "  exist, and a tofu apply has NO rollback." >&2
          echo "  Most likely you are running as a DIFFERENT USER than the one whose" >&2
          echo "  state holds the live stack — tofu state here is per-user." >&2
          echo "  If this really is the first apply for this account, say so:" >&2
          echo "    CF_TUNNEL_ALLOW_CREATE=1 nix develop -c nix run .#${name}" >&2
          [ "''${CF_TUNNEL_ALLOW_CREATE:-}" = "1" ] || exit 1
          echo "WARNING: CF_TUNNEL_ALLOW_CREATE=1 set — proceeding against empty state." >&2
        fi

        # Its OWN override variable. Sharing CF_TUNNEL_ALLOW_SITE_FREE would mean an
        # operator standing down the floor for a legitimate site removal also
        # silently stood down this check on the same run.
        ${dropGuard {
          inherit name;
          env = "CF_TUNNEL";
          what = "resources";
          whyLines = [
            "Applying it would DELETE each of them at Cloudflare, and a tofu"
            "apply has NO rollback — not a generation, not magicRollback."
            "Usually this means hostedSites lost an entry it should still have."
            "Override only if you genuinely mean to delete them:"
          ];
        }}

        # "$@" is forwarded LAST so a caller can add flags (-auto-approve,
        # -target, -refresh=false) without a second app. It cannot weaken the
        # guards above: those run before tofu ${action} is invoked at all, and
        # refusing exits the script rather than falling through to this line.
        ${savedPlanRun pkgs action name}
      '';
    };

  # cf-tunnel-token: the ONE reader of raspberry's connector token, and the cf-tunnel
  # state's only consumer outside the plan/apply wrappers. It replaced the operator-only
  # agenix vault (secrets/cloudflared-token.age, retired 2026-12-10): the state already held
  # the token (a data source), so the vault was a second copy that went stale on every
  # rotation. Two verbs:
  #   --tunnel-id   the tunnel's id, from state, on stdout (no secret; no API call)
  #   --out FILE    REFRESH the token data source, then write `TUNNEL_TOKEN=<token>` to FILE
  #                 (0600, renamed into place). Never stdout. Callers: raspberry-provision,
  #                 raspberry-flash and cf-tunnel-rotate.
  # WHY THE REFRESH. The token is a data source, so a rotation leaves state holding the OLD
  # value: `tofu output` keeps returning it and every plan shows "Changes to Outputs"
  # (measured 2026-12-10 against pinned OpenTofu: a changed data source makes plan exit 2,
  # and `tofu output` stays stale until a refresh). A refresh-only apply TARGETED at the data
  # source writes only that read into state and touches nothing at Cloudflare, so its
  # -auto-approve skips nothing the plan/apply guards exist for (they guard writes).
  mkCfTunnelToken =
    {
      system,
      hostedSites ? [ ],
    }:
    let
      pkgs = pkgsFor system;
      dataSource = "data.cloudflare_zero_trust_tunnel_cloudflared_token.raspberry";
    in
    pkgs.writeShellApplication {
      inheritPath = false;
      name = "cf-tunnel-token";
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
        pkgs.gnugrep
      ];
      meta.mainProgram = "cf-tunnel-token";
      text = ''
        usage="usage: cf-tunnel-token --tunnel-id | --out FILE   (FILE gets TUNNEL_TOKEN=<token>, 0600)"
        mode="" dest=""
        case "''${1:-}" in
          --tunnel-id) mode=id ;;
          --out) mode=out; dest="''${2:?$usage}" ;;
          -h | --help) echo "$usage"; exit 0 ;;
          *) echo "$usage" >&2; exit 1 ;;
        esac
        if [ "$mode" = out ]; then
          if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
            echo "cf-tunnel-token: CLOUDFLARE_API_TOKEN is unset; the token is refreshed from Cloudflare first:" >&2
            echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${cfTokenItem} -- <the command>" >&2
            exit 1
          fi
          # A file, never a terminal or a pipe: the value must not be shown.
          if [ -e "$dest" ] && [ ! -f "$dest" ]; then
            echo "cf-tunnel-token: --out must name a regular file." >&2
            exit 1
          fi
          dest=$(realpath -m -- "$dest")
        fi
        # The SAME pinned state dir as the cf-tunnel wrappers (mkCfTunnelTofu has the why).
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "cf-tunnel"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        rm -f config.tf.json
        cp ${cfTunnelConfig { inherit system hostedSites; }} config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init -input=false >/dev/null
        if [ "$mode" = id ]; then
          tofu output -raw raspberry_tunnel_id
          echo
          exit 0
        fi
        # Its output is not shown: on success it is noise, and only `Error` lines are kept
        # on failure (the token is a sensitive attribute, but the log is not needed).
        if ! tofu apply -refresh-only -auto-approve -input=false -no-color \
          -target=${dataSource} >.token-refresh.log 2>&1; then
          echo "cf-tunnel-token: the refresh of ${dataSource} failed:" >&2
          grep -A3 'Error' .token-refresh.log >&2 || true
          rm -f .token-refresh.log
          exit 1
        fi
        rm -f .token-refresh.log
        tmp_out=$(mktemp "$(dirname "$dest")/.cf-tunnel-token.XXXXXX")
        { printf 'TUNNEL_TOKEN='; tofu output -raw raspberry_connector_token; echo; } >"$tmp_out"
        if ! grep -qE '^TUNNEL_TOKEN=[A-Za-z0-9+/]{40,}={0,2}$' "$tmp_out"; then
          rm -f "$tmp_out"
          echo "cf-tunnel-token: the state holds no well-formed connector token." >&2
          exit 1
        fi
        mv -f "$tmp_out" "$dest"
      '';
    };

  # The cf-tunnel ADOPTION import, as an APP rather than a paragraph in a runbook
  # — same reason cf-access-org-import is one. Doing it by hand means
  # reconstructing `TF_ENCRYPTION` in an interactive shell, which puts the state
  # passphrase into the operator's own history. That is the one secret-handling
  # regression every other wrapper here exists to avoid, so it gets a wrapper too.
  #
  # WHAT IT ADOPTS, and why an apply alone will not do: PR #737 moved
  # `cloudflare_zero_trust_access_policy.raspberry_ssh_operator` into
  # infra/cloudflare/raspberry-tunnel.nix but never imported the live object. No
  # wrapper guard catches that — mkCfTunnelTofu compares state-minus-render and
  # empty-state, and a `+ create` is in neither set — so a bare apply mints a
  # SECOND policy and leaves `raspberry_ssh` pinned to the old one. The full runbook,
  # including the measured evidence that the live policy survived the mcp-public
  # teardown, is in raspberry-tunnel.nix's §(e2).
  #
  # It imports and STOPS: no plan, no apply, nothing that can write to Cloudflare.
  mkCfTunnelImport =
    {
      system,
      hostedSites ? [ ],
    }:
    let
      pkgs = pkgsFor system;
      # The LIVE policy's id, a literal because it is an attribute of an object
      # Cloudflare already created — nothing in this repo can derive it, and the
      # whole point of an import is that state does not know it yet. The account
      # id is NOT a literal: it is the one `cloudflareAccountId` binding every
      # other stack renders from.
      policyId = "b3bd8c38-e231-4203-ba6b-69fe16e498b3";
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      name = "cf-tunnel-import";
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
      ];
      text = ''
        ${tofuHelp "cf-tunnel-import"}
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN is unset." >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${cfTokenItem} -- nix run .#cf-tunnel-import" >&2
          echo "" >&2
          echo "  NOT ${items.cloudflare.raspberryTunnel}. MEASURED 2026-10-02: that handle" >&2
          echo "  reads the tunnel token data source fine, then 403s on the POLICY:" >&2
          echo "    GET /accounts/<acct>/access/policies/<id> -> 403 code 1010 auth.forbidden" >&2
          echo "  The tunnel token carries no Access scope, and this stack grew an Access" >&2
          echo "  POLICY in #737." >&2
          exit 1
        fi

        # The SAME pinned state dir the cf-tunnel-{plan,apply,destroy} wrappers
        # use. Importing anywhere else writes the adoption into a state file those
        # apps will never read — the wound that cost this repo its state twice.
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "cf-tunnel"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${cfTunnelConfig { inherit system hostedSites; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        # Read-only at Cloudflare: an import is a GET plus a state write.
        echo "Importing the live SSH Access policy into state (no Cloudflare writes)..." >&2
        tofu import \
          cloudflare_zero_trust_access_policy.raspberry_ssh_operator \
          ${cloudflareAccountId}/${policyId}

        echo "" >&2
        echo "Imported. NEXT, and do not skip it:" >&2
        echo "  nix develop -c nix run .#cf-tunnel-plan" >&2
        echo "" >&2
        echo "ACCEPTABLE: 'No changes', or '~ update in-place' on the POLICY ONLY," >&2
        echo "  every line of it exclude/require/session_duration going '[] -> null'." >&2
        echo "STOP on any of these:" >&2
        echo "  '+ create' on the policy       -> the import did NOT happen; an apply" >&2
        echo "                                   would mint a DUPLICATE policy" >&2
        echo "  '-/+ replace' or '- destroy'   -> would DELETE the object raspberry_ssh" >&2
        echo "                                   references and LOCK THE PI OUT" >&2
        echo "  any change to 'include'        -> the render disagrees with the live" >&2
        echo "                                   rule; who can SSH would change" >&2
        echo "  any change to raspberry_ssh itself -> expected BEFORE this import, a BUG" >&2
        echo "                                   after it" >&2
      '';
    };

  # ---- kattakath.com ZONE RECORDS (terranix -> OpenTofu) -------------------
  # Renders infra/cloudflare/zones.nix. The third stack; see that file's header
  # for why mail does not ride in the Pi's plan.
  cfZonesConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/cloudflare/zones.nix
        (tofuGcsBackend "cf-zones")
        {
          _module.args = {
            inherit domainName dnsRecords zoneRedirects;
            accountId = cloudflareAccountId;
            zoneId = cloudflareZoneId;
          };
        }
      ];
    };

  cfAccessOrgConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/cloudflare/access-org.nix
        (tofuGcsBackend "cf-access-org")
        {
          _module.args = {
            accountId = cloudflareAccountId;
            inherit (accessOrg)
              authDomain
              loginDesign
              googleIdp
              dashSso
              ;
            inherit domainName;
            orgName = accessOrg.name;
          };
        }
      ];
    };

  # A FOURTH Cloudflare stack, for ONE resource, and that is the right shape:
  # `cloudflare_zero_trust_organization` owns `auth_domain`, the sign-in host for
  # EVERY Access application in the account. Breaking it takes out raspberry's SSH
  # gate and any future Access app together — a blast radius that shares nothing with a
  # tunnel or a DNS record, which is exactly when ADR-005 §4 says to split.
  #
  # The guard here is not the zones stack's "did the render shrink". There is
  # exactly ONE organisation per account and it has existed since 2026-07-03, so
  # the damaging shape is an apply against EMPTY state: that is a create where
  # only an import is correct.
  mkCfAccessOrgTofu =
    {
      system,
      name,
      action,
    }:
    let
      pkgs = pkgsFor system;
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      inherit name;
      # The Keychain item packages/terranix-drift.nix hands this stack (names only).
      passthru.terranixDriftEnv.CLOUDFLARE_API_TOKEN = cfTokenItem;
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.jq
      ];
      text = ''
        ${tofuHelp name}
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN is unset." >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${cfTokenItem} -- nix run .#${name}" >&2
          echo "  (needs Account > Access: Organizations:Edit)" >&2
          exit 1
        fi

        ${savedPlanArgs pkgs action}
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "cf-access-org"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${cfAccessOrgConfig { inherit system; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        echo "auth_domain this render declares: $(jq -r '
          .resource.cloudflare_zero_trust_organization.fleet.auth_domain // "MISSING"
        ' config.tf.json)" >&2

        # EMPTY STATE = an import has not happened. Applying here would try to
        # CREATE an organisation that already exists.
        # Unconditional, as in mkCfTunnelTofu — and here the old fall-through was
        # also a WRONG diagnosis: an unreadable state was reported as "not tracked
        # yet", sending the operator at an import against state that is fine.
        # ABSENT state and UNREADABLE state are different answers, and conflating
        # them either way is a wrong diagnosis. `tofu state list` exits 1 for BOTH
        # (measured against the pinned opentofu: absent state prints
        # "No state file was found"), so discriminate on the message: absent means
        # an empty roster and the actionable guards below, unreadable means this
        # run genuinely cannot tell and must refuse.
        ${stateListGuard [ "the organisation is already tracked. tofu said:" ]}
        if ! grep -q '^cloudflare_zero_trust_organization\.' .state-addrs.raw; then
          echo "REFUSING: state does not track the organisation yet." >&2
          echo "  There is exactly ONE per account and it has existed since" >&2
          echo "  2026-07-03, so the correct first move is an IMPORT, never a" >&2
          echo "  create:" >&2
          echo "    nix develop -c nix run .#cf-access-org-import" >&2
          echo "  then re-run nix develop -c nix run .#${name} and read the plan: it must show NO changes" >&2
          echo "  before any apply." >&2
          exit 1
        fi

        # ---- The guard that matters: a NULL-WRITE check -----------------------
        # Everything below is one mechanism, so read it once rather than per-test.
        # The provider's encoder (internal/apijson/encoder.go:406-409 @ 5.25.0; the file
        # is byte-identical at 5.29.0, re-read 2026-11-19)
        # omits a key only when it is null in BOTH plan and state; when it is null
        # in the plan and SET in state it sends an explicit JSON `null`, and
        # Update marshals against prior state (resource.go:129). So for this
        # resource "absent from the render" means DELETE, not "leave alone".
        #
        # `computed_optional` attributes are exempt — the framework refills them
        # from state — which leaves exactly these seven able to be silently deleted
        # (5.29.0 model.go: `mfa_ssh_piv_key_requirements` was RENAMED to
        # `mfa_piv_key_requirements`, and `service_token_inactivity` is new; both
        # optional, not computed).
        # They are absent from the render because they are unset live; if anyone
        # sets one in the dashboard, this refuses instead of reverting it.
        state_json=$(tofu show -json 2>show.err || true)
        if [ -z "$state_json" ]; then
          echo "REFUSING: could not read state as JSON, so this run cannot tell" >&2
          echo "  whether an apply would null out an organisation attribute. tofu said:" >&2
          sed 's/^/    /' show.err | head -20 >&2
          exit 1
        fi
        # NOT `|| true`. A jq that errors here would yield an empty result, which
        # reads identically to "nothing would be clobbered" — the fail-OPEN shape
        # this repo already hit once on the mcp-public drop guard. Tested against
        # a populated state, a clean state and malformed input (jq exits 5).
        if ! clobbered=$(printf '%s' "$state_json" | jq -r --slurpfile cfg config.tf.json '
          ($cfg[0].resource.cloudflare_zero_trust_organization.fleet) as $render
          | [ "session_duration", "user_seat_expiration_inactive_time",
              "warp_auth_session_duration", "custom_pages", "mfa_config",
              "mfa_piv_key_requirements", "service_token_inactivity" ] as $risky
          | ( .values.root_module.resources // [] )
          | map(select(.type == "cloudflare_zero_trust_organization"))
          | .[0].values // {}
          | to_entries
          | map(select((.key | IN($risky[])) and .value != null and ($render[.key] == null)))
          | .[].key
        '); then
          echo "REFUSING: could not evaluate the null-write guard against state." >&2
          echo "  An empty result and a failed query look the same, so this run" >&2
          echo "  cannot tell whether an apply would delete an org attribute." >&2
          exit 1
        fi
        if [ -n "$clobbered" ]; then
          echo "REFUSING: state holds attributes this render does not declare." >&2
          printf '%s\n' "$clobbered" | sed 's/^/    /' >&2
          echo "" >&2
          echo "  For THIS resource an omission is not a no-op — the provider sends" >&2
          echo "  an explicit null, which DELETES the setting at Cloudflare. Each" >&2
          echo "  name above is a live Access policy (session lifetimes, custom" >&2
          echo "  pages, MFA configuration) that an apply would silently clear." >&2
          echo "  Declare it in infra/cloudflare/access-org.nix with its live value," >&2
          echo "  then re-run. Do not override this one." >&2
          exit 1
        fi

        # auth_domain: compare the render against STATE, not against "". An
        # omission already fails at EVAL (it is a required module argument), so
        # the reachable failure is a WRONG value — a typo in identity.nix — and
        # only state can catch that.
        render_ad=$(jq -r '
          .resource.cloudflare_zero_trust_organization.fleet.auth_domain // ""
        ' config.tf.json)
        if ! state_ad=$(printf '%s' "$state_json" | jq -r '
          ( .values.root_module.resources // [] )
          | map(select(.type == "cloudflare_zero_trust_organization"))
          | .[0].values.auth_domain // ""
        '); then
          echo "REFUSING: could not read auth_domain out of state." >&2
          exit 1
        fi
        if [ -n "$state_ad" ] && [ "$render_ad" != "$state_ad" ]; then
          echo "REFUSING: this render CHANGES the sign-in host." >&2
          echo "    state:  $state_ad" >&2
          echo "    render: $render_ad" >&2
          echo "  auth_domain is the sign-in host for EVERY Access application in" >&2
          echo "  the account. Rewriting it locks raspberry's SSH gate (today the only" >&2
          echo "  Access app) in the same apply. If this is a typo in" >&2
          echo "  modules/parts/identity.nix (fleet.accessOrg.authDomain), fix it." >&2
          echo "  If you genuinely mean to move the sign-in host:" >&2
          echo "    CF_ACCESS_ORG_ALLOW_AUTH_DOMAIN_CHANGE=1 nix develop -c nix run .#${name}" >&2
          [ "''${CF_ACCESS_ORG_ALLOW_AUTH_DOMAIN_CHANGE:-}" = "1" ] || exit 1
          echo "WARNING: proceeding with an auth_domain change." >&2
        fi

        ${pkgs.lib.optionalString (action == "apply") ''
          # The interactive confirmation is the last line of defence here, because
          # unlike the sibling stacks this one has no address-level drop guard —
          # its whole risk is at the ATTRIBUTE level, inside one resource.
          ${refuseAutoApprove [
            "REFUSING: -auto-approve on the Access organisation."
            "  Read the diff. An unattended apply here can rewrite the"
            "  sign-in host for every Access application in the account."
          ]}
        ''}

        ${savedPlanRun pkgs action name}
      '';
    };

  # The import, as an APP rather than a paragraph in a runbook. Both other
  # cf-access-org apps refuse until state tracks the organisation, so the import
  # is MANDATORY — and doing it by hand means reconstructing `TF_ENCRYPTION` in an
  # interactive shell, which puts the state passphrase into the operator's own
  # history. That is the one secret-handling regression every other wrapper here
  # exists to avoid, so it gets a wrapper too. It imports and stops: no plan, no
  # apply, nothing that can write to Cloudflare.
  mkCfAccessOrgImport =
    { system }:
    let
      pkgs = pkgsFor system;
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      name = "cf-access-org-import";
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
      ];
      text = ''
        ${tofuHelp "cf-access-org-import"}
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN is unset." >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${cfTokenItem} -- nix run .#cf-access-org-import" >&2
          exit 1
        fi

        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "cf-access-org"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        rm -f config.tf.json
        cp ${cfAccessOrgConfig { inherit system; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        # Read-only at Cloudflare: the provider's ImportState reads the org with
        # a GET (resource.go:229-270). The registry docs for 5.25.0 claim this
        # resource has no import support; the source disagrees and the source is
        # what runs. If it ever stops working, that claim is where to look first.
        echo "Importing the Zero Trust organisation into state (no writes)..." >&2
        tofu import cloudflare_zero_trust_organization.fleet ${cloudflareAccountId}

        echo "" >&2
        echo "Imported. NEXT, and do not skip it:" >&2
        echo "  nix develop -c nix run .#cf-access-org-plan" >&2
        echo "It must report NO changes. Anything else — especially a line ending" >&2
        echo "in '-> null' — means the render is missing something state holds." >&2
      '';
    };

  # Its own builder, its own state dir, its own guard — one builder per stack,
  # never a parameter on another's. The failure mode here is unique: this stack
  # is ALL data and no infrastructure, so the damaging mistake is not a bad
  # tunnel, it is a SHRUNKEN render silently deleting mail records.
  mkCfZonesTofu =
    {
      system,
      name,
      action,
    }:
    let
      pkgs = pkgsFor system;
      # The floor. Not a magic number: a render that has lost records relative to
      # state is the only way this stack can hurt you, and MX/DKIM/DMARC loss is
      # not something a plan skimmed at speed reliably catches.
      minRecords = 20;
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      inherit name;
      # The Keychain item packages/terranix-drift.nix hands this stack (names only).
      passthru.terranixDriftEnv.CLOUDFLARE_API_TOKEN = cfTokenItem;
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.jq
      ];
      text = ''
        ${tofuHelp name}
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN is unset." >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${cfTokenItem} -- nix run .#${name}" >&2
          echo "  (needs Zone > DNS:Edit on ${domainName})" >&2
          exit 1
        fi

        # Its OWN state directory. 0700 + umask 077 like the others; this state
        # holds no token, but it holds the zone, and the two prior state losses
        # were both about a stray working directory rather than about secrets.
        ${savedPlanArgs pkgs action}
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "cf-zones"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${cfZonesConfig { inherit system; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        rendered=$(jq '[.resource.cloudflare_dns_record // {} | keys[]] | length' config.tf.json)
        echo "rendered records: $rendered" >&2

        # FLOOR GUARD — catches "the data file lost half its records" before the
        # delta guard below has to reason about which ones.
        if [ "''${rendered:-0}" -lt ${toString minRecords} ]; then
          echo "REFUSING: render declares ''${rendered} records, under the ${toString minRecords} floor." >&2
          echo "  infra/cloudflare/kattakath-dns.nix has probably lost entries. Applying this" >&2
          echo "  would DELETE the missing ones — including mail records." >&2
          echo "    CF_ZONES_ALLOW_SHRINK=1 nix develop -c nix run .#${name}   # only if you truly mean it" >&2
          [ "''${CF_ZONES_ALLOW_SHRINK:-}" = "1" ] || exit 1
          echo "WARNING: CF_ZONES_ALLOW_SHRINK=1 — proceeding under the floor." >&2
        fi

        # Same three-part guard the cf-tunnel stack carries, and for the same
        # reasons. See mkCfTunnelTofu for the full rationale on each.
        # Unconditional, as in mkCfTunnelTofu: there is no local state left to probe.
        # ABSENT state and UNREADABLE state are different answers, and conflating
        # them either way is a wrong diagnosis. `tofu state list` exits 1 for BOTH
        # (measured against the pinned opentofu: absent state prints
        # "No state file was found"), so discriminate on the message: absent means
        # an empty roster and the actionable guards below, unreadable means this
        # run genuinely cannot tell and must refuse.
        ${stateListGuard [ "an apply would delete live records. tofu said:" ]}
        grep -E '^cloudflare_[a-z0-9_]+\.' .state-addrs.raw | sort > .state-addrs || true
        jq -r '
          .resource // {} | to_entries[] | .key as $type
          | .value | keys[] | $type + "." + .
        ' config.tf.json | sort > .render-addrs

        render_count=$(wc -l < .render-addrs | tr -d ' ')
        if [ ! -s .state-addrs ] && [ "''${render_count:-0}" -gt 0 ]; then
          echo "REFUSING: state is EMPTY but this render declares ''${render_count} resource(s)." >&2
          echo "  Working directory: $state_dir" >&2
          echo "  For THIS stack that is the expected shape of a first IMPORT, and" >&2
          echo "  applying instead of importing would try to CREATE records that" >&2
          echo "  already exist at Cloudflare. Import first (ADR-005 phase 2)." >&2
          echo "    CF_ZONES_ALLOW_CREATE=1 nix develop -c nix run .#${name}" >&2
          [ "''${CF_ZONES_ALLOW_CREATE:-}" = "1" ] || exit 1
          echo "WARNING: CF_ZONES_ALLOW_CREATE=1 set — proceeding against empty state." >&2
        fi

        ${dropGuard {
          inherit name;
          env = "CF_ZONES";
          what = "objects";
          whyLines = [
            "Applying it would DELETE each record at Cloudflare, and a tofu"
            "apply has NO rollback. If one of these is mail, the failure is"
            "silent until a message bounces."
          ];
        }}

        ${savedPlanRun pkgs action name}
      '';
    };

  # The GCS backend, as a module each remote-state stack composes in. One `prefix`
  # per stack inside ONE bucket: separate state objects, shared lifecycle and
  # versioning, and no second bucket to forget to configure.
  #
  # Credentials are ADC (the operator). Deliberately not the automation service
  # account: the backend is read/written by every stack including the Cloudflare
  # ones, which have no google provider at all, and the operator is the identity
  # that already owns the bucket.
  tofuGcsBackend = prefix: {
    terraform.backend.gcs = {
      bucket = gcpStateBucket;
      inherit prefix;
    };
  };

  # ---- Remote state: the GCS backend's encryption, shared ------------------
  # ADR-005 phase 1. The invariant is ENCRYPTION, not remoteness: every stack
  # source this, including gcp-foundation, which keeps state LOCAL on purpose (it
  # declares the bucket every other stack lives in) and still encrypts it. So the
  # encryption can never be configured on one stack and forgotten on another.
  #
  # ENCRYPTION IS NOT OPTIONAL HERE. One of these states holds a secret in
  # PLAINTEXT today — the cf-tunnel connector token. (The mcp-public Access
  # service-token secret was the second until that stack was deleted 2026-10-02.)
  # Moving it into object storage unencrypted would take a secret that is
  # currently 0600 on one disk and put it in a bucket. The ADR says encryption
  # ships with the backend or the phase does not ship.
  #
  # The passphrase is read from the login Keychain at RUN TIME and handed over in
  # TF_ENCRYPTION, so the whole encryption config exists only in the process
  # environment — never in /nix/store (world-readable), never in argv, never in
  # the rendered config.tf.json. Same shape as every other secret wrapper in this
  # repo (see packages/keychain-mcp.nix).
  #
  # LOSE THE PASSPHRASE AND THE STATE IS UNREADABLE. It lives in the login
  # Keychain as `tofu:state:passphrase`. The bucket keeps 10 versions and every
  # one of them is encrypted with this key, so the key is the backup that matters.
  tofuRemoteStatePrelude = ''
    pass="$(/usr/bin/security find-generic-password -a "$(id -un)" -s tofu:state:passphrase -w 2>/dev/null || true)"
    if [ -z "$pass" ]; then
      echo "ERROR: no state-encryption passphrase in the login Keychain." >&2
      echo "  Expected service: tofu:state:passphrase" >&2
      echo "  Without it this stack's remote state cannot be decrypted." >&2
      exit 1
    fi
    export TF_ENCRYPTION="
      key_provider \"pbkdf2\" \"fleet\" {
        passphrase = \"$pass\"
      }
      method \"aes_gcm\" \"fleet\" {
        keys = key_provider.pbkdf2.fleet
      }
      state {
        method = method.aes_gcm.fleet
        enforced = true
      }
      plan {
        method = method.aes_gcm.fleet
        enforced = true
      }
    "
    unset pass
  '';

  # ---- Saved plans: `<stack>-plan -out=<file>`, then `<stack>-apply <file>` -
  # ADR-012 § 5 step 5. A reviewed plan is applied EXACTLY, instead of a fresh plan
  # that may differ from the one that was read.
  #
  # THE WRAPPER OWNS THE CONFIRMATION, because tofu does not. Pinned `tofu apply -help`:
  # given a plan file, tofu "will take the actions described in that plan without any
  # confirmation prompt". Before this, `<stack>-apply /abs/x.tfplan` already reached
  # tofu through the forwarded "$@" and applied with no prompt at all — on the stacks
  # that refuse -auto-approve too. So this closes a hole as much as it adds a feature.
  #
  # THE PLAN IS BOUND TO THE RENDER. A saved plan carries its own config snapshot, and
  # every guard in these wrappers reads the CURRENT render (drops, site-free, the
  # Access org's auth_domain and null-clobber fields, the dotgithub pin). So `-plan
  # -out` writes `<file>.render` = "<stack> <sha256 of config.tf.json>", and `-apply
  # <file>` refuses unless both match this run. Then the guards that just passed
  # judged the very config the plan was made from, and a plan from ANOTHER stack is
  # refused too (they share one passphrase, so tofu alone would accept it). What the
  # binding does not cover — state that moved since the plan — tofu's own stale-plan
  # check refuses.
  #
  # Three helpers, shared by every stack so no wrapper drifts from the others:
  #   · savedPlanArgs runs BEFORE the wrapper's `cd` into its state dir and makes a
  #     relative `-out=<file>` / `-out <file>` (plan) or trailing `<file>` (apply)
  #     absolute. Otherwise the file lands in, or is looked up in, the state dir.
  #   · savedPlanRun replaces the bare `tofu <action> "$@"`, after every existing guard.
  #     On a saved-plan apply it checks the binding, shows the plan, refuses any
  #     delete/replace/forget in it, and asks for a typed `yes` on the terminal. Only
  #     the exact `-auto-approve` spelling skips that question, and the strict stacks
  #     have refused it before this point.
  #   · tofuRemoteStatePrelude's `plan` block encrypts the file. A plan embeds a state
  #     snapshot — cf-tunnel's holds the connector token — so it is as sensitive as
  #     state, and the wrappers' `umask 077` makes it 0600 as well.
  # The plan file is detected as the LAST argument when it names an existing file and
  # is not a flag, which is where tofu's own usage (`apply [options] [PLAN]`) puts it.
  savedPlanArgs =
    pkgs: action:
    if action == "plan" then
      ''
        sp_out=""
        sp_args=()
        sp_next_out=""
        for a in "$@"; do
          if [ -n "$sp_next_out" ]; then
            a=$(${pkgs.coreutils}/bin/realpath -m -- "$a")
            sp_out="$a"
            sp_next_out=""
          else
            case "$a" in
              -out=* | --out=*)
                sp_out=$(${pkgs.coreutils}/bin/realpath -m -- "''${a#*out=}")
                a="-out=$sp_out"
                ;;
              -out | --out) sp_next_out=1 ;;
            esac
          fi
          sp_args+=("$a")
        done
        set -- "''${sp_args[@]}"
      ''
    else if action == "apply" then
      ''
        saved_plan=""
        if [ "$#" -gt 0 ]; then
          sp_last="''${!#}"
          case "$sp_last" in
            -*) ;;
            *)
              if [ -f "$sp_last" ]; then
                saved_plan=$(${pkgs.coreutils}/bin/realpath -- "$sp_last")
                set -- "''${@:1:$#-1}" "$saved_plan"
              fi
              ;;
          esac
        fi
      ''
    else
      "";

  savedPlanRun =
    pkgs: action: name:
    let
      stack = pkgs.lib.removeSuffix "-${action}" name;
      renderId = "${stack} $(${pkgs.coreutils}/bin/sha256sum < config.tf.json | ${pkgs.coreutils}/bin/cut -d' ' -f1)";
    in
    if action == "plan" then
      ''
        if [ -n "$sp_out" ]; then
          sp_rc=0
          tofu plan "$@" || sp_rc=$?
          # -detailed-exitcode: 2 is "changes present", still a written plan.
          if [ "$sp_rc" -eq 0 ] || [ "$sp_rc" -eq 2 ]; then
            echo "${renderId}" > "$sp_out.render"
            echo "saved plan: $sp_out — apply it with: nix run .#${stack}-apply -- $sp_out" >&2
          fi
          exit "$sp_rc"
        fi
        tofu plan "$@"
      ''
    else if action == "apply" then
      ''
        if [ -n "$saved_plan" ]; then
          sp_want="${renderId}"
          sp_have=$(cat "$saved_plan.render" 2>/dev/null || true)
          if [ "$sp_have" != "$sp_want" ]; then
            echo "REFUSING: $saved_plan is not bound to this stack's current render." >&2
            echo "  made by : ''${sp_have:-<no $saved_plan.render — not made by .#${stack}-plan -out>}" >&2
            echo "  this run: $sp_want" >&2
            echo "  Every guard above judged THIS render. Re-plan: nix run .#${stack}-plan -- -out=<file>" >&2
            exit 1
          fi
          echo "SAVED PLAN: $saved_plan — applying exactly this, not a fresh plan." >&2
          tofu show -no-color "$saved_plan"
          sp_deletes=$(tofu show -json "$saved_plan" |
            ${pkgs.jq}/bin/jq -r '.resource_changes[]? | select(.change.actions | (index("delete") or index("forget"))) | "\(.change.actions | join("/"))  \(.address)"')
          if [ -n "$sp_deletes" ]; then
            echo "REFUSING: this saved plan DELETES, REPLACES or FORGETS:" >&2
            printf '%s\n' "$sp_deletes" | sed 's/^/    /' >&2
            echo "  Override only if you mean every one of them:" >&2
            echo "    TOFU_SAVED_PLAN_ALLOW_DELETES=1 nix develop -c nix run .#${name} -- $saved_plan" >&2
            [ "''${TOFU_SAVED_PLAN_ALLOW_DELETES:-}" = "1" ] || exit 1
            echo "WARNING: TOFU_SAVED_PLAN_ALLOW_DELETES=1 set — proceeding with them." >&2
          fi
          sp_auto=""
          for a in "$@"; do
            case "$a" in -auto-approve | --auto-approve) sp_auto=1 ;; esac
          done
          if [ -z "$sp_auto" ]; then
            if ! { exec 3<>/dev/tty; } 2>/dev/null; then
              echo "REFUSING: a saved plan applies with NO prompt from tofu, and there is no" >&2
              echo "  terminal to ask on. Run it interactively." >&2
              exit 1
            fi
            printf 'Apply EXACTLY this saved plan? Only "yes" is accepted: ' >&3
            read -r sp_answer <&3 || sp_answer=""
            exec 3<&-
            if [ "$sp_answer" != "yes" ]; then
              echo "Apply cancelled." >&2
              exit 1
            fi
          fi
        fi
        tofu apply "$@"
      ''
    else
      ''
        tofu ${action} "$@"
      '';

  # ---- GCP foundation (terranix -> OpenTofu) -------------------------------
  # Renders infra/gcp/foundation.nix: enabled APIs, the automation service
  # account and its three bindings, and the OpenTofu state bucket. Everything in
  # it was created by hand on 2026-09-22 and is imported, so the plan reads empty.
  gcpFoundationConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/gcp/foundation.nix
        {
          _module.args = {
            projectId = gcpProjectId;
            projectNumber = gcpProjectNumber;
            addonProjectId = addonGcpProjectId;
            billingAccountId = gcpBillingAccountId;
            operatorAccount = googleAccount;
            automationServiceAccount = gcpAutomationServiceAccount;
            stateBucket = gcpStateBucket;
            stateBucketLocation = gcpStateBucketLocation;
            rollupRepo = "${orgName}/${repoName}";
            inherit rollupWriterAccountId wsDomainAdminAccountId;
          };
        }
      ];
    };

  mkGcpFoundationTofu =
    {
      system,
      name,
      action,
    }:
    let
      pkgs = pkgsFor system;
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      inherit name;
      # No Keychain credential: ADC, which packages/terranix-drift.nix scopes for every stack.
      passthru.terranixDriftEnv = { };
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
        pkgs.jq
      ];
      text = ''
        ${tofuHelpWithState "local, on purpose" name}
        adc="''${GOOGLE_APPLICATION_CREDENTIALS:-''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/application_default_credentials.json}"
        if [ ! -f "$adc" ]; then
          echo "ERROR: no Application Default Credentials at $adc" >&2
          echo "  Inside 'nix develop':  gcloud auth application-default login" >&2
          exit 1
        fi
        echo "ADC: $adc" >&2

        # LOCAL STATE, deliberately — this stack declares the bucket every other
        # stack's state lives in, so it cannot live there itself. See the header
        # of infra/gcp/foundation.nix.
        ${savedPlanArgs pkgs action}
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "gcp-foundation"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${gcpFoundationConfig { inherit system; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        # The refusal that matters here is DELETION of the state bucket: it holds
        # every other stack's state, and `prevent_destroy` in the resource only
        # stops tofu, not a render that drops the resource entirely.
        if ! jq -e '.resource.google_storage_bucket.tofu_state' config.tf.json >/dev/null; then
          echo "REFUSING: this render declares NO state bucket." >&2
          echo "  Every other stack keeps its state there. Applying would orphan" >&2
          echo "  or delete it." >&2
          exit 1
        fi

        ${savedPlanRun pkgs action name}
      '';
    };

  # ---- GCP billing budget (terranix -> OpenTofu) ---------------------------
  # Renders infra/gcp/budget.nix. The FIFTH stack, and the second non-Cloudflare
  # one after gcp-foundation above: a different provider, a different credential
  # (ADC, not an API token) and a different blast radius. Mixing it into a
  # Cloudflare stack would mean one plan that can fail for two unrelated reasons.
  gcpBudgetConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/gcp/budget.nix
        (tofuGcsBackend "gcp-budget")
        {
          _module.args = {
            billingAccountId = gcpBillingAccountId;
            budgetAmount = gcpBudgetAmount;
            budgetCurrency = gcpBudgetCurrency;
            automationServiceAccount = gcpAutomationServiceAccount;
          };
        }
      ];
    };

  # No API token to check here: the google provider authenticates via ADC, which
  # the devShell scopes to this repo (GOOGLE_APPLICATION_CREDENTIALS, set from its
  # CLOUDSDK_CONFIG — modules/parts/devshell.nix).
  # That is exactly why the guard below checks for ADC rather than an env var — an
  # unset CLOUDFLARE_API_TOKEN fails loudly, but a MISSING ADC file makes the
  # provider fall back to whatever other credential it can find, which is how you
  # apply to the wrong account without noticing.
  mkGcpBudgetTofu =
    {
      system,
      name,
      action,
    }:
    let
      pkgs = pkgsFor system;
    in
    pkgs.writeShellApplication {
      # Pinned PATH only (measured: everything it executes is in runtimeInputs).
      inheritPath = false;
      inherit name;
      # No Keychain credential: ADC, which packages/terranix-drift.nix scopes for every stack.
      passthru.terranixDriftEnv = { };
      runtimeInputs = [
        pkgs.opentofu
        pkgs.coreutils
        pkgs.jq
      ];
      text = ''
        ${tofuHelp name}
        adc="''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/application_default_credentials.json"
        if [ ! -f "$adc" ]; then
          echo "ERROR: no Application Default Credentials at $adc" >&2
          echo "  The google provider reads ADC, not 'gcloud auth login'. Both are needed:" >&2
          echo "    gcloud auth login" >&2
          echo "    gcloud auth application-default login" >&2
          echo "  Run them inside 'nix develop', so they land in this repo's scoped" >&2
          echo "  gcloud config dir rather than the global one." >&2
          exit 1
        fi
        echo "ADC: $adc" >&2

        # NO quota project, and that is the fix rather than an omission.
        #
        # Measured 2026-09-22, in this order: user ADC 403s on billingbudgets
        # without a quota project; setting one (ADC field AND the provider's
        # GOOGLE_BILLING_PROJECT) then 403s on `serviceusage.services.use` even
        # with roles/owner held DIRECTLY on the project. The reason the second
        # error looks like the first is that a quota project makes the client
        # attach `x-goog-user-project` to EVERY call — including the
        # impersonation call — and that header is itself serviceusage-gated.
        #
        # With impersonation the final API call carries the SERVICE ACCOUNT's
        # credential, which needs no quota project at all. So the quota project
        # was never the fix; it was the thing breaking impersonation.

        ${savedPlanArgs pkgs action}
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName "gcp-budget"}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${gcpBudgetConfig { inherit system; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        tofu init ''${TOFU_INIT_UPGRADE:+-upgrade}

        # The budget is ONE object, so the elaborate delta guards the Cloudflare
        # stacks carry would be ceremony here. The one mistake worth refusing is
        # the opposite of theirs: a render that would DELETE the alarm and leave
        # the account unwatched.
        rendered=$(jq '[.resource.google_billing_budget // {} | keys[]] | length' config.tf.json)
        # The `&& [ -s terraform.tfstate ]` this carried could never be true —
        # gcp-budget is GCS-backed too (ADR-005) — so the refusal never fired. A
        # render with no budget is wrong whatever state holds, so drop the probe.
        if [ "''${rendered:-0}" -lt 1 ]; then
          echo "REFUSING: render declares no budget." >&2
          echo "  Applying would DELETE the spend alarm and leave the billing" >&2
          echo "  account unwatched. That is never an accident worth allowing." >&2
          exit 1
        fi

        ${savedPlanRun pkgs action name}
      '';
    };

  # ---- Workspace MCP portals (terranix -> OpenTofu) ------------------------
  # Renders infra/cloudflare/mcp-portals.nix: ONE Cloudflare MCP server portal with a
  # server per Workspace app, which replaced the Pomerium gateway on Cloud Run (the
  # gcp-workspace-gateway stack, retired 2026-11-14). Its own stack: its blast radius is every Workspace connector and the per-user Google grants
  # Cloudflare holds, which shares nothing with a DNS record or the tunnel.
  cfMcpPortalsConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/cloudflare/mcp-portals.nix
        (tofuGcsBackend "cf-mcp-portals")
        {
          _module.args = {
            inherit domainName;
            accountId = cloudflareAccountId;
            accessIdpId = accessOrg.googleIdp.id;
            projectNumber = gcpProjectNumber;
          };
        }
      ];
    };

  # A token that can write MCP portals: `cf:cloudflare.com:api` cannot (measured
  # 2026-11-14, "Authentication error" on /access/ai-controls/mcp/*). Three tofu
  # variables from the Keychain, never the repo: the Google OAuth client id, its secret
  # (write-only at Cloudflare) and the email allowlist.
  mkCfMcpPortalsTofu =
    {
      system,
      name,
      action,
    }:
    mkAdoptedTofu {
      inherit system name action;
      stack = "cf-mcp-portals";
      typePrefix = "cloudflare_";
      envPrefix = "CF_MCP_PORTALS";
      label = "mcp-portals";
      plugins = null;
      emptyStateOnPlan = false;
      renderer = cfMcpPortalsConfig;
      driftEnv = {
        CLOUDFLARE_API_TOKEN = items.cloudflare.mcpPortals;
        TF_VAR_google_oauth_client_id = items.workspaceGateway.oauthClientId;
        TF_VAR_google_oauth_client_secret = items.workspaceGateway.oauthClientSecret;
      };
      vars = "";
      credentialCheck = ''
        adc="''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/application_default_credentials.json"
        if [ ! -f "$adc" ]; then
          echo "ERROR: no Application Default Credentials at $adc (the GCS state backend needs them)" >&2
          echo "  Inside 'nix develop': gcloud auth application-default login" >&2
          exit 1
        fi
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ] || [ -z "''${TF_VAR_google_oauth_client_id:-}" ] \
          || [ -z "''${TF_VAR_google_oauth_client_secret:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN and the two TF_VARs must all be set (secrets, kept out of the repo):" >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${items.cloudflare.mcpPortals} TF_VAR_google_oauth_client_id=${items.workspaceGateway.oauthClientId} TF_VAR_google_oauth_client_secret=${items.workspaceGateway.oauthClientSecret} -- nix run .#${name}" >&2
          exit 1
        fi
      '';
      createLine = "The others would be CREATED. Expected ONLY on this stack's first apply; read the plan first.";
      dropLines = [
        "Applying it would DELETE each one: a portal or server holds every user's"
        "Google grant for its app, and deleting it disconnects that connector."
        "tofu apply has NO rollback."
      ];
      autoApproveWhy = "Read the plan: a replaced portal or server drops every user's grant for that app.";
    };

  # Renders infra/cloudflare/ai-search.nix: the ONE AI Search instance holding the RAG
  # corpus (moved off the Mac's ragdb, 2026-11-19). Its own stack: a token no other stack
  # has (AI Search Edit), and a blast radius, "retrieval goes away", that shares nothing
  # with the portal's per-user grants. The content is data, uploaded by API, never here.
  cfAiSearchConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/cloudflare/ai-search.nix
        (tofuGcsBackend "cf-ai-search")
        { _module.args.accountId = cloudflareAccountId; }
      ];
    };

  mkCfAiSearchTofu =
    {
      system,
      name,
      action,
    }:
    mkAdoptedTofu {
      inherit system name action;
      stack = "cf-ai-search";
      typePrefix = "cloudflare_";
      envPrefix = "CF_AI_SEARCH";
      label = "AI Search";
      plugins = null;
      emptyStateOnPlan = false;
      renderer = cfAiSearchConfig;
      driftEnv.CLOUDFLARE_API_TOKEN = items.cloudflare.aiSearch;
      vars = "";
      credentialCheck = ''
        adc="''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/application_default_credentials.json"
        if [ ! -f "$adc" ]; then
          echo "ERROR: no Application Default Credentials at $adc (the GCS state backend needs them)" >&2
          echo "  Inside 'nix develop': gcloud auth application-default login" >&2
          exit 1
        fi
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN must be set (Account > AI Search: Edit):" >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${items.cloudflare.aiSearch} -- nix run .#${name}" >&2
          exit 1
        fi
      '';
      createLine = "The instance would be CREATED. Expected ONLY on this stack's first apply.";
      dropLines = [
        "Applying it would DELETE the instance and EVERY item in it: the whole RAG"
        "corpus, which lives nowhere else once the local ragdb is retired."
        "tofu apply has NO rollback."
      ];
      autoApproveWhy = "Read the plan: a replaced instance loses every indexed item.";
    };

  # Renders infra/cloudflare/gateway.nix: Gateway DNS policies, device posture and the
  # account's security notifications (2026-12-22 hardening). Its own stack so a Gateway
  # or posture change never rides with cf-access-org, which every Access sign-in needs.
  cfGatewayConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/cloudflare/gateway.nix
        (tofuGcsBackend "cf-gateway")
        {
          _module.args = {
            inherit domainName;
            accountId = cloudflareAccountId;
            operatorAccount = googleAccount;
            accessIdpId = accessOrg.googleIdp.id;
            zoneId = cloudflareZoneId;
          };
        }
      ];
    };

  mkCfGatewayTofu =
    {
      system,
      name,
      action,
    }:
    mkAdoptedTofu {
      inherit system name action;
      stack = "cf-gateway";
      typePrefix = "cloudflare_";
      envPrefix = "CF_GATEWAY";
      label = "Gateway";
      plugins = null;
      emptyStateOnPlan = false;
      renderer = cfGatewayConfig;
      driftEnv.CLOUDFLARE_API_TOKEN = cfTokenItem;
      vars = "";
      credentialCheck = ''
        adc="''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/application_default_credentials.json"
        if [ ! -f "$adc" ]; then
          echo "ERROR: no Application Default Credentials at $adc (the GCS state backend needs them)" >&2
          echo "  Inside 'nix develop': gcloud auth application-default login" >&2
          exit 1
        fi
        if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
          echo "ERROR: CLOUDFLARE_API_TOKEN must be set (Account > Zero Trust: Edit, Notifications: Edit):" >&2
          echo "  nix develop -c secret exec CLOUDFLARE_API_TOKEN=${cfTokenItem} -- nix run .#${name}" >&2
          exit 1
        fi
      '';
      createLine = "The others would be CREATED. Expected ONLY on this stack's first apply; read the plan first.";
      dropLines = [
        "Applying it would DELETE each one: a Gateway policy stops filtering, a posture"
        "rule stops reporting, a notification stops alerting."
        "tofu apply has NO rollback."
      ];
      autoApproveWhy = "Read the plan: a dropped policy silently stops filtering or alerting.";
    };

  # ---- healthchecks.io checks (terranix -> OpenTofu) -----------------------
  # Renders infra/healthchecks/checks.nix: one `healthchecksio_check` per
  # `config.fleet.heartbeats` entry (modules/parts/heartbeats.nix). The SIXTH
  # stack and the only one whose provider is neither Cloudflare nor Google — a
  # different credential (a healthchecks.io project API key), a different vendor
  # outage mode, and a blast radius that is only "an alarm goes quiet".
  hcChecksConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/healthchecks/checks.nix
        (tofuGcsBackend "hc-checks")
        {
          _module.args = {
            inherit heartbeats;
            channels = heartbeatChannels;
          };
        }
      ];
    };

  # Auth is HEALTHCHECKSIO_API_KEY (the provider's own env var, read at
  # healthchecksio/config.go `APIKeyEnvName` in the pinned 2.3.0 — not the
  # HEALTHCHECKS_API_KEY spelling the vendor's docs use). Same Keychain-handle +
  # `secret exec` lane as every cf-* wrapper, so the value never reaches argv, the
  # store or a rendered file.
  #
  # NO `-import` app: the checks are created by the first apply. The registry is the
  # source of truth, and no check pre-exists at the monitor, so there is nothing to
  # adopt (contrast cf-tunnel / cf-access-org, whose objects predate their stacks).
  #
  # Built on mkAdoptedTofu below, whose guards are the ones this stack's own failure
  # modes need:
  #   (1) DROP guard — a render that no longer declares a check state holds would
  #       DELETE it at the monitor, silencing that alarm with a clean-looking plan.
  #   (2) EMPTY-STATE guard, apply only (`emptyStateOnPlan = false`) — with no import
  #       blocks, an apply with no state would CREATE checks that may already exist
  #       (state lost, or the wrong backend prefix). The first-ever apply is the
  #       legitimate case, so it is a conscious override, and its plan stays readable.
  #   (3) no `-auto-approve` — an unattended apply here is exactly what the drop
  #       guard exists to make you read.
  mkHcChecksTofu =
    {
      system,
      name,
      action,
    }:
    mkAdoptedTofu {
      inherit system name action;
      stack = "hc-checks";
      typePrefix = "healthchecksio_";
      envPrefix = "HC_CHECKS";
      label = "healthchecks.io";
      # The provider comes from the OpenTofu registry, not nixpkgs (infra/healthchecks/checks.nix).
      plugins = null;
      emptyStateOnPlan = false;
      autoApproveWhy = "Read the plan: a dropped or replaced check silences its alarm.";
      renderer = hcChecksConfig;
      driftEnv.HEALTHCHECKSIO_API_KEY = hcApiKeyItem;
      vars = "";
      createLine = "Correct ONLY for the first-ever apply. Otherwise (state lost, wrong backend prefix) it would CREATE duplicates of live checks. Run the matching *-plan first and read it.";
      dropLines = [
        "Applying it would DELETE each check at healthchecks.io: the alarm"
        "goes quiet, and a quiet dead man's switch looks exactly like a"
        "healthy host. tofu apply has NO rollback."
      ];
      credentialCheck = ''
        if [ -z "''${HEALTHCHECKSIO_API_KEY:-}" ]; then
          echo "ERROR: HEALTHCHECKSIO_API_KEY is unset." >&2
          echo "  nix develop -c secret exec HEALTHCHECKSIO_API_KEY=${hcApiKeyItem} -- nix run .#${name}" >&2
          echo "  The value is the healthchecks.io project's READ-WRITE API key" >&2
          echo "  (Project Settings -> API Access) — NOT the ping key hosts hold, which can" >&2
          echo "  only ping. Store it once:  secret set ${hcApiKeyItem}" >&2
          exit 1
        fi
      '';
    };

  # ---- Grafana Cloud stack (terranix -> OpenTofu) --------------------------
  # Renders infra/grafana/stack.nix: the alerting, datasources, dashboard and probe ADR-011
  # built by hand, adopted by `import` blocks (ADR-012 step 2). The first stack
  # whose provider comes from nixpkgs (`opentofu.withPlugins`), per ADR-012 § 3.
  grafanaConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/grafana/stack.nix
        (tofuGcsBackend "grafana")
        {
          _module.args = {
            operatorEmail = googleAccount;
            inherit
              gcpProjectId
              gcpProjectNumber
              addonGcpProjectId
              grafanaUrl
              grafanaRegion
              grafanaExposureReader
              domainName
              heartbeats
              ;
            publicSiteUrl = "https://${(builtins.head hostedSites).domain}/";
          };
        }
      ];
    };

  # ---- GitHub stack (terranix -> OpenTofu) ---------------------------------
  # Renders infra/github/stack.nix: every public repo's settings (ADR-016 § 5), the fleet
  # repos' rulesets (merge queue included) and Actions variables, adopted by `import` blocks (ADR-012 step 3, GitHub half). Provider
  # from nixpkgs (`opentofu.withPlugins`), like grafana.
  githubConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/github/stack.nix
        (tofuGcsBackend "github")
        {
          _module.args = {
            rulesetTemplates = inputs.kattakath-dotgithub;
            orgOwner = orgName;
            userOwner = userName;
            fleetRepo = repoName;
            inherit grafanaUrl;
            rollupWriterSa = "${rollupWriterAccountId}@${gcpProjectId}.iam.gserviceaccount.com";
            # The operator's immutable GitHub user id, PARSED from the one place it already
            # lives: identityArgs.userEmail, GitHub's `<id>+<login>@users.noreply.github.com`
            # address. Not a new literal, and not a fifth identityArgs field (a template
            # consumer's identity stays four fields). A non-noreply address throws here.
            operatorId =
              let
                m = builtins.match "([0-9]+)\\+[^@]+@users\\.noreply\\.github\\.com" config.fleet.identityArgs.userEmail;
              in
              if m == null then
                throw "infra/github: identityArgs.userEmail is not a GitHub noreply address, so OPERATOR_ID cannot be derived"
              else
                builtins.head m;
          };
        }
      ];
    };

  # ---- Google Workspace Chrome policy stack (terranix -> OpenTofu) ----------
  # Renders infra/google-workspace/chrome.nix: the force-installed extensions on the
  # unit that holds enrolled browsers, adopted by `import` blocks (ADR-005 § 3.3's
  # narrow reopening). Both providers come from the registry, pinned in
  # infra/provider-pins.nix.
  gwsChromeConfig =
    { system }:
    terranix.lib.terranixConfiguration {
      inherit system;
      modules = [
        ../../infra/google-workspace/chrome.nix
        (tofuGcsBackend "gws-chrome")
        {
          _module.args.chromePolicyServiceAccount = "${wsDomainAdminAccountId}@${gcpProjectId}.iam.gserviceaccount.com";
        }
      ];
    };

  # TWO credentials, neither a new secret: the operator's ADC (the `google` provider
  # mints the Chrome-policy token from it INSIDE the plan — the stack file says how),
  # and GITHUB_TOKEN (the org's fine-grained PAT), which `gh` uses to read the two
  # per-tenant ids below.
  mkGwsChromeTofu =
    {
      system,
      name,
      action,
    }:
    mkAdoptedTofu {
      inherit system name action;
      stack = "gws-chrome";
      # Explicit: the defaults would be `gws-chrome_` (no such resource type) and
      # `GWS-CHROME` (not a shell variable name, which the builder asserts).
      typePrefix = "googleworkspace_";
      envPrefix = "GWS_CHROME";
      label = "Chrome browser policy";
      plugins = null;
      renderer = gwsChromeConfig;
      driftEnv.GITHUB_TOKEN = githubOrgTokenItem;
      autoApproveWhy = "Read the plan: every row here is force-installed on every enrolled browser.";
      credentialCheck = ''
        if [ -z "''${GITHUB_TOKEN:-}" ]; then
          echo "ERROR: GITHUB_TOKEN must be set." >&2
          echo "  nix develop -c secret exec GITHUB_TOKEN=${githubOrgTokenItem} -- nix run .#${name}" >&2
          echo "  It reads two Actions variables on ${orgName}/${repoName}." >&2
          exit 1
        fi
        export GH_TOKEN="$GITHUB_TOKEN"
        adc="''${GOOGLE_APPLICATION_CREDENTIALS:-''${CLOUDSDK_CONFIG:-$HOME/.config/gcloud}/application_default_credentials.json}"
        if [ ! -f "$adc" ]; then
          echo "ERROR: no Application Default Credentials at $adc" >&2
          echo "  Inside 'nix develop':  gcloud auth application-default login" >&2
          exit 1
        fi
      '';
      # Per-tenant ids are data (infra/google-workspace/chrome.nix § VARIABLE VALUES).
      vars = ''
        TF_VAR_customer_id=$(gh variable get GWS_CUSTOMER_ID -R ${orgName}/${repoName})
        TF_VAR_org_unit_id=$(gh variable get GWS_CHROME_ORG_UNIT_ID -R ${orgName}/${repoName})
        export TF_VAR_customer_id TF_VAR_org_unit_id
      '';
      createLine = "The others would be SET on the unit, over whatever the Admin console holds.";
      # Literal text. The second half is the trap the stack file's header measures.
      dropLines = [
        "A dropped row is NOT uninstalled: the API refuses to inherit an install type"
        "no parent unit sets, the provider hides that, and state then lies. Delete the"
        "row in the Admin console FIRST (Chrome browser > Apps & extensions)."
      ];
    };

  # ---- Adopted, import-guarded stacks: grafana, github and hc-checks --------
  # ONE builder for the stacks ADR-012 adopted with `import` blocks, plus hc-checks,
  # which needs the same three guards with no imports. The older wrappers above stay
  # as they are (moved verbatim, header) apart from the shared guard snippets; these
  # were the same script with different nouns, so they share one body and differ
  # only in data.
  #
  # Guards, every one from these stacks' own failure modes:
  #   (1) EMPTY-STATE: with no state, every resource must have an import block, or it
  #       would be CREATED next to (or upserted over) its live object.
  #       Override: <STACK>_ALLOW_CREATE=1. `emptyStateOnPlan = false` limits it to
  #       apply, for a stack whose first apply legitimately creates everything.
  #   (2) DROP guard (comm -23 state vs render): a render that stops declaring an object
  #       state holds would DELETE it. A clean-looking plan can hide that.
  #       Override: <STACK>_ALLOW_DROPS=1.
  #   (3) no `-auto-approve` on apply: an unattended apply is what (2) exists for.
  #   (4) `applyGuard`, a stack's own apply-only check (github: the dotgithub pin).
  # Then savedPlanRun, which owns the saved-plan binding and confirmation.
  #
  # Auth is each provider's own env vars, filled by `secret exec` from the Keychain
  # (`credentialCheck` refuses when they are unset), so no value reaches argv, the store
  # or a rendered file. `vars` exports the data-valued TF_VARs, read from GitHub
  # variables at run time (the no-data rule).
  mkAdoptedTofu =
    {
      system,
      name,
      action,
      # The state dir suffix (nix-config-<stack>).
      stack,
      # The resource-type prefix the state filter keeps (enforced at run time: a render
      # outside it is refused) and the <env>_ALLOW_* override prefix.
      typePrefix ? "${stack}_",
      envPrefix ? nixpkgs.lib.toUpper stack,
      label,
      # nixpkgs provider plugins, or null for a provider `tofu init` fetches from the
      # registry (pinned in infra/provider-pins.nix instead).
      plugins,
      renderer,
      driftEnv,
      credentialCheck,
      vars,
      # Literal text (shell-escaped): no expansion, so no `$var` either.
      createLine,
      # Literal text too (dropGuard refuses " $ ` or \ at eval).
      dropLines,
      # What the -auto-approve refusal tells the operator to look for.
      autoApproveWhy ? "Read the plan.",
      # false: the empty-state guard refuses only an APPLY. Its test is "fewer import
      # blocks than resources", so for a stack with no imports it means "state is empty
      # and the render is not" — an import block added later narrows it.
      emptyStateOnPlan ? true,
      applyGuard ? "",
      # Runs after a SUCCESSFUL apply only (errexit): a stack's own hand-off of outputs.
      postApply ? "",
      # Runs after a plan tofu completed (exit 0 or 2): a read-only check of what no
      # provider resource models. It exits 2 on drift and anything else on an error
      # (postPlanRun combines the two codes), and the plan's output and any -out file stay
      # as tofu wrote them.
      postPlan ? "",
    }:
    let
      pkgs = pkgsFor system;
      inherit (pkgs) lib;
      tofu = if plugins == null then pkgs.opentofu else pkgs.opentofu.withPlugins plugins;
      env =
        assert lib.assertMsg (
          builtins.match "[A-Z][A-Z0-9_]*" envPrefix != null
        ) "mkAdoptedTofu ${stack}: envPrefix '${envPrefix}' is not a shell variable name";
        envPrefix;
      emptyStateGuard = ''
        imports=$(jq '.import // [] | length' config.tf.json)
        render_count=$(wc -l < .render-addrs | tr -d ' ')
        if [ ! -s .state-addrs ] && [ "$imports" != "$render_count" ]; then
          echo "REFUSING: state is empty and only $imports of $render_count resources have an" >&2
          echo ${lib.escapeShellArg "  import block. ${createLine}"} >&2
          echo "    ${env}_ALLOW_CREATE=1 nix develop -c nix run .#${name}" >&2
          [ "''${${env}_ALLOW_CREATE:-}" = "1" ] || exit 1
          echo "WARNING: ${env}_ALLOW_CREATE=1 set — proceeding against empty state." >&2
        fi
      '';
    in
    pkgs.writeShellApplication {
      inherit name;
      # The Keychain items packages/terranix-drift.nix hands this stack (names only).
      passthru.terranixDriftEnv = driftEnv;
      # The caller's PATH does not leak in: everything this builder and its six stacks'
      # snippets execute is in runtimeInputs (measured 2026-11-28: coreutils, grep, sed, jq,
      # tofu and gh, nothing else), and a real plan of each stack proved it.
      inheritPath = false;
      runtimeInputs = [
        tofu
        pkgs.coreutils
        pkgs.gnugrep
        pkgs.gnused
        pkgs.jq
        pkgs.gh
      ];
      text = ''
        ${tofuHelp name}
        ${credentialCheck}
        ${vars}

        ${savedPlanArgs pkgs action}
        state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/${stacks.stateDirName stack}"
        mkdir -p "$state_dir"
        chmod 700 "$state_dir"
        cd "$state_dir"
        umask 077
        # mkCfTunnelTofu has the one line of why this survives remote state.
        chmod 600 terraform.tfstate terraform.tfstate.backup 2>/dev/null || true
        echo "tofu working directory: $state_dir" >&2

        rm -f config.tf.json
        cp ${renderer { inherit system; }} config.tf.json
        chmod 600 config.tf.json
        ${tofuRemoteStatePrelude}
        # -upgrade only with Nix-pinned plugins: there the withPlugins mirror holds one
        # version, so the lock file in this dir is not the pin, and a bare init would
        # refuse after a nixpkgs bump. A registry provider keeps its lock file, except
        # once after a pin bump in infra/provider-pins.nix: TOFU_INIT_UPGRADE=1 re-locks
        # it (every pin is EXACT, so -upgrade can only select that one version).
        # With Nix-pinned plugins the lock file is also DROPPED first: it records the
        # mirror binary's h1 hash, and a nixpkgs rebuild of the SAME provider version
        # changes that hash, which -upgrade does not re-record (measured 2026-11-25: the
        # github stack's Nov-3 lock refused integrations/github 6.13.0, "doesn't match
        # any of the checksums previously recorded"). The mirror is the pin; the lock
        # pins nothing there, and init rewrites it.
        ${lib.optionalString (plugins != null) "rm -f .terraform.lock.hcl"}
        tofu init${if plugins != null then " -upgrade" else " \${TOFU_INIT_UPGRADE:+-upgrade}"}

        ${stateListGuard [ "an apply would delete live ${label} objects. tofu said:" ]}
        grep -E '^${typePrefix}' .state-addrs.raw | sort > .state-addrs || true
        jq -r '.resource // {} | to_entries[] | .key as $t | .value | keys[] | $t + "." + .' \
          config.tf.json | sort > .render-addrs
        # The state filter above keeps only `typePrefix`. A render declaring any other
        # type would be invisible to guards (1) and (2), so refuse it: such a stack
        # needs its own prefix parameter, not this builder as-is.
        # ERE, like the state filter: a prefix may be an alternation, e.g. "(google|neon)_".
        if grep -qEv '^${typePrefix}' .render-addrs; then
          echo "REFUSING: the render declares resources outside '${typePrefix}':" >&2
          grep -Ev '^${typePrefix}' .render-addrs | sed 's/^/    /' >&2
          echo "  The drop and empty-state guards filter state by that prefix, so they" >&2
          echo "  could not see these. Give mkAdoptedTofu a separate prefix first." >&2
          exit 1
        fi
        # (1) The import blocks are the empty-state guard: with no state, a resource
        # WITHOUT one would be created.
        ${lib.optionalString (emptyStateOnPlan || action == "apply") emptyStateGuard}
        # (2)
        ${dropGuard {
          inherit name env;
          what = "${label} objects";
          whyLines = dropLines;
        }}

        ${lib.optionalString (action == "apply") ''
          ${applyGuard}
          # (3)
          ${refuseAutoApprove [ "REFUSING: -auto-approve on the ${label} stack. ${autoApproveWhy}" ]}
        ''}

        ${
          if action == "plan" && postPlan != "" then
            postPlanRun {
              run = savedPlanRun pkgs action name;
              post = postPlan;
            }
          else
            savedPlanRun pkgs action name
        }
        ${lib.optionalString (action == "apply") postApply}
      '';
    };

  mkGrafanaTofu =
    {
      system,
      name,
      action,
    }:
    mkAdoptedTofu {
      inherit system name action;
      stack = "grafana";
      label = "Grafana";
      plugins = p: [ p.grafana_grafana ];
      renderer = grafanaConfig;
      driftEnv = {
        GRAFANA_AUTH = grafanaTokenItem;
        GRAFANA_SM_ACCESS_TOKEN = grafanaSmTokenItem;
        GRAFANA_CLOUD_ACCESS_POLICY_TOKEN = grafanaCloudTokenItem;
      };
      credentialCheck = ''
        if [ -z "''${GRAFANA_AUTH:-}" ] || [ -z "''${GRAFANA_SM_ACCESS_TOKEN:-}" ] \
          || [ -z "''${GRAFANA_CLOUD_ACCESS_POLICY_TOKEN:-}" ]; then
          echo "ERROR: GRAFANA_AUTH, GRAFANA_SM_ACCESS_TOKEN and GRAFANA_CLOUD_ACCESS_POLICY_TOKEN must all be set." >&2
          echo "  nix develop -c secret exec GRAFANA_AUTH=${grafanaTokenItem} GRAFANA_SM_ACCESS_TOKEN=${grafanaSmTokenItem} GRAFANA_CLOUD_ACCESS_POLICY_TOKEN=${grafanaCloudTokenItem} -- nix run .#${name}" >&2
          echo "  The stack service account 'terranix' (Admin), the Synthetic Monitoring" >&2
          echo "  access token, and the gcom token (accesspolicies:write, for the li-logs policy)." >&2
          exit 1
        fi
      '';
      # The li-logs token goes from state straight into the Keychain: piped, never printed
      # (set-secret reads a piped stdin; --no-export keeps it out of every shell's env).
      # Gated on a NON-EMPTY string, not on the output existing: the API returns the value
      # only at create, so a token re-adopted after state loss reads null — and the Keychain
      # copy, which outlives state, must then be left alone rather than fail every apply.
      # set-secret by STORE PATH, never by name: this wrapper runs with inheritPath = false,
      # so no set-secret binary is on PATH, but BASH_ENV sources the secrets loader, whose
      # set-secret FUNCTION satisfied `command -v` and then failed on `command set-secret`
      # (loader.sh "set-secret: command not found") — every apply exited 1 after succeeding.
      # The Keychain exists only on darwin; elsewhere the warning below still fires.
      postApply =
        let
          setSecret = withSystem system ({ config, ... }: config.packages.set-secret or null);
        in
        ''
          if tofu output -json li_logs_token 2>/dev/null | jq -e 'type == "string" and length > 0' >/dev/null; then
            ${
              if setSecret == null then
                ''
                  echo "WARNING: no set-secret on ${system}; ${grafanaLiLogsTokenItem} was NOT stored." >&2
                  exit 1
                ''
              else
                ''
                  tofu output -raw li_logs_token | ${setSecret}/bin/set-secret --no-export ${grafanaLiLogsTokenItem}
                  echo "stored the li-logs token in Keychain item ${grafanaLiLogsTokenItem} (value not shown)" >&2
                ''
            }
          fi
        '';
      # The Sheet id comes from the ROLLUP_SHEET_ID repository variable (no data in the repo).
      vars = ''
        if [ -z "''${TF_VAR_rollup_sheet_id:-}" ]; then
          TF_VAR_rollup_sheet_id=$(gh variable get ROLLUP_SHEET_ID -R ${orgName}/${repoName})
          export TF_VAR_rollup_sheet_id
        fi
      '';
      createLine = "The others would be CREATED, or upserted over live objects.";
      # An alert rule group, the probe, a datasource whose key exists nowhere else.
      dropLines = [
        "Applying it would DELETE each one in Grafana Cloud. A dropped datasource"
        "takes its key with it (the key exists nowhere else). No rollback."
      ];
    };

  # PIN LAG: apply-ruleset.sh bootstraps a NEW repo's ruleset from the templates at that
  # repo's HEAD (it refuses one that has a ruleset), while this render reads the locked rev. Applying a stale pin would roll every ruleset back with a plain in-place
  # update, which neither prevent_destroy nor the drop guard sees. So github-apply refuses
  # while the pin's rulesets/ differs from main's. It compares the rulesets/ TREE (one git
  # tree sha per side, from the same API), not the commit: a push to that repo's workflows,
  # tests or VERSION cannot stale a ruleset render (operator, 2026-11-28, after four
  # render-neutral pin bumps in one afternoon). Fails closed when either tree is unreadable.
  # Tested by checks.<system>.github-templates-guard with a stubbed gh.
  templatesGuard =
    { rev, name }:
    ''
      pin_tree=$(gh api "repos/${orgName}/.github/git/trees/${rev}:rulesets" --jq .sha) || pin_tree=""
      live_tree=$(gh api "repos/${orgName}/.github/git/trees/main:rulesets" --jq .sha) || live_tree=""
      if [ "''${GITHUB_ALLOW_STALE_TEMPLATES:-}" != "1" ]; then
        if [ -z "$pin_tree" ] || [ -z "$live_tree" ]; then
          echo "REFUSING: could not read the rulesets/ tree of kattakath-dotgithub (pin ${rev} or main); not applying blind." >&2
          exit 1
        fi
        if [ "$pin_tree" != "$live_tree" ]; then
          echo "REFUSING: the kattakath-dotgithub pin's rulesets/ is not that repo's main rulesets/ (tree $pin_tree, main $live_tree)." >&2
          echo "  Bump it first (nix flake update kattakath-dotgithub), or override:" >&2
          echo "    GITHUB_ALLOW_STALE_TEMPLATES=1 nix develop -c nix run .#${name}" >&2
          exit 1
        fi
      fi
    '';

  # POST-PLAN EXIT CODES. tofu's -detailed-exitcode reads 0 clean, 2 drift, anything else an
  # error, and packages/terranix-drift.nix classes a plan wrapper's exit the same way. A
  # postPlan check keeps that contract: its 2 (drift) lifts a clean plan to 2, any other
  # non-zero is an error and wins, and a plan that failed (not 0 or 2) is returned as-is
  # without running the check, so a tofu 1 never reads as drift. The ERR trap turns a
  # command that fails INSIDE the check (jq or gh can exit 2) into 1, so only the check's
  # own `exit 2` reads as drift.
  # Tested by checks.<system>.github-prt-policy with a stubbed plan.
  postPlanRun =
    { run, post }:
    ''
      # run ends the script (savedPlanRun's exit, or tofu plan as the last command), so
      # it runs in a subshell. Its own `set -e` holds: the subshell is not in a ||.
      set +e
      (
        set -e
        ${run}
      )
      plan_rc=$?
      if [ "$plan_rc" -eq 0 ] || [ "$plan_rc" -eq 2 ]; then
        (
          set -eE
          trap 'exit 1' ERR
          ${post}
        )
        post_rc=$?
        if [ "$post_rc" -eq 2 ]; then
          plan_rc=2
        elif [ "$post_rc" -ne 0 ]; then
          plan_rc=$post_rc
        fi
      fi
      set -e
      exit "$plan_rc"
    '';

  # PULL_REQUEST_TARGET ALLOW POLICY (infra/github/actions-policies.nix). Since 2026-12-02
  # GitHub blocks `pull_request_target` on a public repo with no applicable Actions event
  # policy, and provider 6.13.0 has no resource for one. So github-apply writes one policy
  # per listed repo over REST (mode "apply": GET, then POST when absent or PUT when it
  # differs, nothing when it matches) and github-plan exits 2, tofu's drift code, while one
  # is missing or differs (mode "check": the same GETs, no write). One snippet for both, so
  # they cannot disagree. The default block is INVISIBLE to the API: an empty list is the
  # blocked state.
  # MANAGED BY NAME: the policy name below is this step's. Every repo in repo-settings.nix
  # (the one list of public repos) is read, and one NOT in the registry that holds a policy
  # of that name gets it DELETED by apply and reported as drift by check, so dropping a
  # registry row removes the policy. A policy of any other name is never touched. Cost: one
  # list GET per declared repo per run (pagination aside), plus one GET per registered
  # policy, plus, in check mode, one contents GET per registered caller outside this repo.
  # Retire this REST step and the drift GET when integrations/terraform-provider-github#3683
  # ships a resource; then declare it as a resource.
  # Tested by checks.<system>.github-prt-policy with a stubbed gh.
  prtPolicyName = "allow-pull_request_target-status-labels";
  # A workflow's trigger set, sorted, from its YAML as JSON: `on` may be a string, a list or
  # a map. One program for checks.<system>.github-prt-triggers and the check mode's GET.
  prtTriggersJq = ''.on | (if type == "object" then keys elif type == "array" then . elif type == "string" then [.] else [] end) | sort'';
  # owner -> repo -> caller, each entry validated: owner and repo must be in
  # repo-settings.nix, the one list of public repos (no second list here). May be empty.
  prtPolicyRegistry =
    let
      inherit (nixpkgs) lib;
      settings = import ../../infra/github/repo-settings.nix;
      entry =
        owner: repo: caller:
        assert lib.assertMsg (
          owner == orgName || owner == userName
        ) "infra/github/actions-policies.nix: owner '${owner}' is neither ${orgName} nor ${userName}";
        assert lib.assertMsg (
          settings ? ${owner} && settings.${owner} ? ${repo}
        ) "infra/github/actions-policies.nix: ${owner}/${repo} is not in repo-settings.nix";
        # Never an empty or wildcard caller: see the ALLOWLIST TRAP in prtPolicyStep.
        assert lib.assertMsg (builtins.match "\\.github/workflows/[A-Za-z0-9._-]+\\.ya?ml" caller != null)
          "infra/github/actions-policies.nix: ${owner}/${repo}'s caller '${caller}' is not one .github/workflows/<file>.yml";
        caller;
    in
    lib.mapAttrs (owner: lib.mapAttrs (entry owner)) (import ../../infra/github/actions-policies.nix);
  # owner<TAB>repo<TAB>caller, one line per DECLARED public repo; caller `-` = not in the
  # registry (any policy of the managed name there is a stray). deepSeq forces every
  # registry assert, including an entry whose owner the declared list lacks.
  prtPolicyRows =
    let
      inherit (nixpkgs) lib;
      settings = import ../../infra/github/repo-settings.nix;
      rows = lib.concatLists (
        lib.mapAttrsToList (
          owner: repos:
          map (repo: "${owner}\t${repo}\t${prtPolicyRegistry.${owner}.${repo} or "-"}") (
            builtins.attrNames repos
          )
        ) settings
      );
    in
    builtins.deepSeq prtPolicyRegistry (lib.concatStringsSep "\n" rows);
  prtPolicyStep =
    {
      mode,
      name,
      # The yq-go binary (a store path): the check mode parses a remote caller's YAML.
      yq,
      rows ? prtPolicyRows,
    }:
    assert builtins.elem mode [
      "apply"
      "check"
    ];
    let
      apply = mode == "apply";
      api = "-H 'X-GitHub-Api-Version: 2026-03-10'";
    in
    ''
      pp_rows=${nixpkgs.lib.escapeShellArg rows}
      pp_fail() {
        echo "ERROR: ${
          if apply then "the apply LANDED, but the" else "the"
        } pull_request_target policy step stopped at $1." >&2
        echo "  ${
          if apply then "Re-run ${name}: a no-change apply re-runs the step." else "Nothing was written."
        }" >&2
        exit 1
      }
      # The comparison is over this projection, so fields GitHub adds to a stored policy
      # (id, source, target, timestamps, null parameters) are not a difference.
      pp_norm='{name, enforcement,
        conditions: {workflow_path: {include: (.conditions.workflow_path.include // null),
          exclude: (.conditions.workflow_path.exclude // [])}},
        rules: [(.rules // [])[] | {type,
          parameters: ((.parameters // {}) | with_entries(select(.value != null)))}]}'
      pp_read=0
      pp_checked=0
      pp_changed=0
      ${if apply then "pp_refused=0" else ""}
      while IFS=$'\t' read -r pp_owner pp_repo pp_caller; do
        [ -n "$pp_caller" ] || continue
        pp_tok=$GITHUB_TOKEN
        if [ "$pp_owner" = ${userName} ]; then
          pp_tok=$TF_VAR_github_user_token
        fi
        # has_parents=false: only this repo's own policies, so an org policy of the same
        # name is never PUT or DELETEd at a repo path; source_type is the same guarantee read
        # from the row itself, in case the server ever ignores the filter (untested live: no
        # org policy exists). --paginate + slurp: no silent 100-row cut.
        pp_live=$(GH_TOKEN=$pp_tok gh api ${api} --paginate \
          "repos/$pp_owner/$pp_repo/actions/policies?has_parents=false&per_page=100" |
          jq -sc '[.[].policies[] | select(.name == "${prtPolicyName}" and (.source_type // "Repository") == "Repository")]') ||
          pp_fail "reading $pp_owner/$pp_repo's Actions policies"
        pp_read=$((pp_read + 1))
        pp_n=$(jq length <<<"$pp_live")
        if [ "$pp_caller" = "-" ]; then
          # Not in the registry: the managed name must be absent here.
          [ "$pp_n" -gt 0 ] || continue
          ${
            if apply then
              ''
                # A dropped row deletes a LIVE policy, and a no-change tofu apply shows no
                # prompt, so the delete needs the same explicit override as the stacks'
                # other drops. Skipped, not fatal: tofu has already applied and the other
                # repos' writes still land; the step exits 1 at the end.
                if [ "''${GITHUB_PRT_ALLOW_DROPS:-}" != "1" ]; then
                  echo "REFUSED: $pp_owner/$pp_repo is not in actions-policies.nix but has $pp_n Actions policy named ${prtPolicyName}; not deleted." >&2
                  pp_refused=$((pp_refused + 1))
                  continue
                fi
                pp_ids=$(jq -r '.[].id' <<<"$pp_live")
                for pp_id in $pp_ids; do
                  GH_TOKEN=$pp_tok gh api -X DELETE ${api} "repos/$pp_owner/$pp_repo/actions/policies/$pp_id" \
                    --silent || pp_fail "deleting $pp_owner/$pp_repo's policy $pp_id"
                  echo "deleted $pp_owner/$pp_repo Actions policy $pp_id (${prtPolicyName}; the repo is not in actions-policies.nix)" >&2
                  pp_changed=$((pp_changed + 1))
                done
              ''
            else
              ''
                echo "DRIFT: $pp_owner/$pp_repo is not in actions-policies.nix but has $pp_n Actions" >&2
                echo "  policy named ${prtPolicyName}; github-apply deletes it only with GITHUB_PRT_ALLOW_DROPS=1." >&2
                pp_changed=$((pp_changed + 1))
              ''
          }
          continue
        fi
        # ALLOWLIST TRAP: a restrict_action_events rule is an ALLOWLIST. A policy WITHOUT
        # the workflow_path include would allow ONLY pull_request_target for EVERY workflow
        # in the repo and block push, merge_group, schedule and the rest. The API makes the
        # omission easy: a create without workflow_path "targets all workflows", an update
        # without it "preserves the existing workflow targeting" (OpenAPI,
        # actions-policy-workflow-path-condition). So the body always carries exactly one
        # caller, and this refuses to send one that does not.
        pp_want=$(jq -nc --arg c "$pp_caller" '{name: "${prtPolicyName}", enforcement: "active",
          conditions: {workflow_path: {include: [$c], exclude: []}},
          rules: [{type: "restrict_action_events",
            parameters: {allowed_events: ["pull_request_target"]}}]}')
        jq -e '.conditions.workflow_path.include | length == 1 and (.[0] | length > 0)' \
          <<<"$pp_want" >/dev/null || pp_fail "an empty workflow_path for $pp_owner/$pp_repo"
        if [ "$pp_n" -gt 1 ]; then
          pp_fail "$pp_owner/$pp_repo, which has $pp_n policies named ${prtPolicyName} (delete the extra one by hand)"
        fi
        pp_want_n=$(jq -cS "$pp_norm" <<<"$pp_want")
        pp_have_n=""
        if [ "$pp_n" -eq 1 ]; then
          # The list is used for the id only. The schema makes `conditions` and `rules`
          # optional on a policy object, and the rulesets list omits them, so the
          # comparison reads the single policy by id.
          pp_id=$(jq -r '.[0].id' <<<"$pp_live")
          pp_have_n=$(GH_TOKEN=$pp_tok gh api ${api} "repos/$pp_owner/$pp_repo/actions/policies/$pp_id" |
            jq -cS "$pp_norm") || pp_fail "reading $pp_owner/$pp_repo's policy $pp_id"
        fi
        pp_checked=$((pp_checked + 1))
        ${
          if apply then
            ''
              if [ "$pp_n" -eq 0 ]; then
                GH_TOKEN=$pp_tok gh api -X POST ${api} "repos/$pp_owner/$pp_repo/actions/policies" \
                  --input - --silent <<<"$pp_want" ||
                  pp_fail "creating $pp_owner/$pp_repo's policy"
                echo "created $pp_owner/$pp_repo Actions policy ${prtPolicyName} (caller $pp_caller)" >&2
                pp_changed=$((pp_changed + 1))
              elif [ "$pp_have_n" != "$pp_want_n" ]; then
                GH_TOKEN=$pp_tok gh api -X PUT ${api} "repos/$pp_owner/$pp_repo/actions/policies/$pp_id" \
                  --input - --silent <<<"$pp_want" ||
                  pp_fail "updating $pp_owner/$pp_repo's policy $pp_id"
                echo "restored $pp_owner/$pp_repo Actions policy $pp_id (${prtPolicyName}, caller $pp_caller)" >&2
                pp_changed=$((pp_changed + 1))
              fi
            ''
          else
            ''
              if [ "$pp_n" -eq 0 ]; then
                echo "DRIFT: $pp_owner/$pp_repo has no Actions policy named ${prtPolicyName}," >&2
                echo "  so GitHub's default BLOCKS its pull_request_target workflow ($pp_caller)." >&2
                pp_changed=$((pp_changed + 1))
              elif [ "$pp_have_n" != "$pp_want_n" ]; then
                echo "DRIFT: $pp_owner/$pp_repo's Actions policy ${prtPolicyName} differs from the declared one." >&2
                echo "  live: $pp_have_n" >&2
                echo "  want: $pp_want_n" >&2
                pp_changed=$((pp_changed + 1))
              fi
              # TRIGGER GUARD, remote half: the policy is a path-scoped ALLOWLIST, so any
              # other trigger on the caller is silently blocked. This repo's own callers
              # are read from source by checks.<system>.github-prt-triggers; another
              # repo's file cannot be, so it is read here, from that repo's default branch.
              if [ "$pp_owner/$pp_repo" != "${orgName}/${repoName}" ]; then
                pp_events=$(GH_TOKEN=$pp_tok gh api ${api} "repos/$pp_owner/$pp_repo/contents/$pp_caller" |
                  jq -r '.content | gsub("\\s"; "") | @base64d' | ${yq} -o json '.' |
                  jq -c ${nixpkgs.lib.escapeShellArg prtTriggersJq}) ||
                  pp_fail "reading $pp_owner/$pp_repo's $pp_caller"
                if [ "$pp_events" != '["pull_request_target"]' ]; then
                  pp_extra=$(jq -r 'map(select(. != "pull_request_target")) | join(", ")' <<<"$pp_events")
                  echo "DRIFT: $pp_owner/$pp_repo's $pp_caller triggers on $pp_events; the policy allows" >&2
                  echo "  only pull_request_target for it, so GitHub BLOCKS: ''${pp_extra:-nothing else, but pull_request_target is missing}." >&2
                  echo "  Move those triggers to another workflow file." >&2
                  pp_changed=$((pp_changed + 1))
                fi
              fi
            ''
        }
      done <<<"$pp_rows"
      ${
        if apply then
          ''
            echo "pull_request_target policy step: $pp_read repos read, $pp_checked registered, $pp_changed written or deleted" >&2
            if [ "$pp_refused" -gt 0 ]; then
              echo "ERROR: the apply LANDED, but $pp_refused pull_request_target policy deletion(s) above were refused." >&2
              echo "  Each repo left actions-policies.nix. If that is meant, delete them with:" >&2
              echo "    GITHUB_PRT_ALLOW_DROPS=1 nix develop -c nix run .#${name}" >&2
              exit 1
            fi
          ''
        else
          ''
            if [ "$pp_changed" -gt 0 ]; then
              echo "DRIFT: $pp_changed pull_request_target policy finding(s) above ($pp_read repos read, $pp_checked registered)." >&2
              echo "  The tofu plan above cannot show them (no provider resource). github-apply's" >&2
              echo "  post-apply step writes or deletes the policies; a saved plan from this run is still applicable." >&2
              exit 2
            fi
            echo "pull_request_target policy check: $pp_read repos read, $pp_checked registered, all match" >&2
          ''
      }
    '';

  # SEVERAL post-plan checks in one postPlanRun `post`: each runs in its own subshell, so one
  # check's drift (2) does not skip the next. Any error (not 0 or 2) wins, else any 2 is 2.
  # Not `( ... ) || rc=$?`: errexit and the ERR trap are ignored inside an || operand, so a
  # check would stop failing closed. postPlanRun's ERR trap is lifted around the subshells,
  # or a check's 2 would fire it and read as 1. Tested by checks.<system>.github-pvr.
  combinePostChecks = checks: ''
    trap - ERR
    set +e
    pc_rcs=""
    ${nixpkgs.lib.concatMapStrings (c: ''
      (
        set -eE
        trap 'exit 1' ERR
        ${c}
      )
      pc_rcs="$pc_rcs $?"
    '') checks}
    set -e
    trap 'exit 1' ERR
    pc_drift=0
    for pc_rc in $pc_rcs; do
      if [ "$pc_rc" -eq 2 ]; then
        pc_drift=2
      elif [ "$pc_rc" -ne 0 ]; then
        exit "$pc_rc"
      fi
    done
    exit "$pc_drift"
  '';

  # PRIVATE VULNERABILITY REPORTING (infra/github/stack.nix § SECURITY SETTINGS): on for every
  # repo in repo-settings.nix. Provider 6.13.0 has no resource (upstream #2399, PR #2969),
  # so this is the prtPolicyStep shape: mode "apply" GETs each repo and PUTs only one that
  # is off; mode "check" makes the same GETs and exits 2 (drift) while any is off. A failed
  # read is an error (1), never drift. Owned ON only: nothing here ever turns it off.
  # Retire this step when the provider ships a resource; declare that resource instead.
  # Tested by checks.<system>.github-pvr with a stubbed gh.
  pvrRows =
    let
      inherit (nixpkgs) lib;
      settings = import ../../infra/github/repo-settings.nix;
    in
    lib.concatStringsSep "\n" (
      lib.concatLists (
        lib.mapAttrsToList (
          owner: repos: map (repo: "${owner}\t${repo}") (builtins.attrNames repos)
        ) settings
      )
    );
  pvrStep =
    {
      mode,
      name,
      rows ? pvrRows,
    }:
    assert builtins.elem mode [
      "apply"
      "check"
    ];
    let
      apply = mode == "apply";
    in
    ''
      pv_read=0
      pv_off=0
      while IFS=$'\t' read -r pv_owner pv_repo; do
        [ -n "$pv_repo" ] || continue
        pv_tok=$GITHUB_TOKEN
        if [ "$pv_owner" = ${userName} ]; then
          pv_tok=$TF_VAR_github_user_token
        fi
        pv_on=$(GH_TOKEN=$pv_tok gh api "repos/$pv_owner/$pv_repo/private-vulnerability-reporting" |
          jq '.enabled | if type == "boolean" then . else error("no enabled field") end') || {
          echo "ERROR: ${
            if apply then "the apply LANDED, but the" else "the"
          } private vulnerability reporting step could not read $pv_owner/$pv_repo." >&2
          exit 1
        }
        pv_read=$((pv_read + 1))
        if [ "$pv_on" = true ]; then
          continue
        fi
        # An empty 200 body makes jq print nothing: an error, not "off".
        if [ "$pv_on" != false ]; then
          echo "ERROR: $pv_owner/$pv_repo's private vulnerability reporting read back '$pv_on'." >&2
          exit 1
        fi
        pv_off=$((pv_off + 1))
        ${
          if apply then
            ''
              GH_TOKEN=$pv_tok gh api -X PUT "repos/$pv_owner/$pv_repo/private-vulnerability-reporting" --silent || {
                echo "ERROR: the apply LANDED, but turning on private vulnerability reporting failed on $pv_owner/$pv_repo." >&2
                echo "  Re-run ${name}: a no-change apply re-runs the step." >&2
                exit 1
              }
              echo "turned on private vulnerability reporting on $pv_owner/$pv_repo" >&2
            ''
          else
            ''
              echo "DRIFT: $pv_owner/$pv_repo has private vulnerability reporting OFF; github-apply turns it on." >&2
            ''
        }
      done <<<${nixpkgs.lib.escapeShellArg rows}
      if [ "$pv_read" -eq 0 ]; then
        echo "ERROR: the private vulnerability reporting step read no repos." >&2
        exit 1
      fi
      ${
        if apply then
          ''
            echo "private vulnerability reporting step: $pv_read repos read, $pv_off turned on" >&2
          ''
        else
          ''
            if [ "$pv_off" -gt 0 ]; then
              echo "DRIFT: $pv_off repo(s) with private vulnerability reporting off (no provider resource, so the tofu plan above cannot show it)." >&2
              exit 2
            fi
            echo "private vulnerability reporting check: $pv_read repos read, all on" >&2
          ''
      }
    '';

  # CI BOT APP KEY COVERAGE (infra/github/ci-bot-key.nix): every `${userName}` repo in
  # repos.nix holds the CI bot App key as repo secret CI_BOT_APP_PRIVATE_KEY. Actions secrets
  # stay out of tofu (the provider keeps the value in state, stack.nix header), so this is the
  # pvrStep shape over REST: mode "check" lists each repo's secrets (names and dates only;
  # the API never returns a value) and exits 2 while one is MISSING or its updated_at is
  # before `rotatedAt`; mode "apply" re-sets only those from the Keychain item, then reads
  # each back. The value goes Keychain -> `secret exec` env -> base64 -d -> gh's stdin:
  # never argv, never printed. A failed or shapeless read is an error (1), never drift.
  # `secret` is a store path (null where the flake has none): this wrapper runs with
  # inheritPath = false, and BASH_ENV's loader defines a same-named function (grafana
  # postApply). The inner shell drops BASH_ENV for the same reason.
  # Replaced kattakath/.github new-repo.sh's step 4, which set it once at creation only.
  # Tested by checks.<system>.github-ci-bot-key with a stubbed gh and secret.
  ciBotKeyRows = nixpkgs.lib.concatStringsSep "\n" (
    builtins.attrNames (import ../../infra/github/repos.nix).${userName}
  );
  ciBotKeyStep =
    {
      mode,
      name,
      secret,
      bash,
      rows ? ciBotKeyRows,
      rotatedAt ? (import ../../infra/github/ci-bot-key.nix).rotatedAt,
    }:
    # `rows` must hold the key. On top of them, every other unarchived repo the user owns
    # that ALREADY holds it is rotated too, found at run time (operator, 2027-01-02): a private
    # consumer gets the key without its name ever entering a public file, and no second list
    # exists to drift. A repo without the secret is not a holder and is never given one.
    assert builtins.elem mode [
      "apply"
      "check"
    ];
    assert nixpkgs.lib.assertMsg (
      builtins.match "[0-9]{4}-[0-9]{2}-[0-9]{2}" rotatedAt != null
    ) "infra/github/ci-bot-key.nix: rotatedAt '${rotatedAt}' is not YYYY-MM-DD";
    let
      apply = mode == "apply";
      inherit (nixpkgs.lib) escapeShellArg;
      # One line per repo: FRESH|STALE <updated_at>, or MISSING -. Anything else errors.
      readState = escapeShellArg ''
        if (.secrets | type) != "array" then error("no secrets array") else
          ([.secrets[] | select(.name == "CI_BOT_APP_PRIVATE_KEY")][0]) as $s
          | if $s == null then "MISSING -"
            elif ($s.updated_at | type) != "string"
              or ($s.updated_at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T") | not)
              then error("updated_at is not a timestamp")
            elif $s.updated_at[0:10] < $r then "STALE \($s.updated_at)"
            else "FRESH \($s.updated_at)" end
        end
      '';
    in
    ''
      ck_read=0
      ck_stale=0
      ck_state() {
        ck_s=$(GH_TOKEN=$TF_VAR_github_user_token gh api "repos/${userName}/$1/actions/secrets?per_page=100" |
          jq -r --arg r ${escapeShellArg rotatedAt} ${readState}) || ck_s=""
        case "$ck_s" in
          "FRESH "* | "STALE "* | "MISSING -") ;;
          *)
            echo "ERROR: the CI bot key step could not read ${userName}/$1's Actions secrets." >&2
            exit 1
            ;;
        esac
      }
      ck_rows=${escapeShellArg rows}
      ck_owned=$(GH_TOKEN=$TF_VAR_github_user_token gh api "user/repos?affiliation=owner&per_page=100" --paginate |
        jq -r '.[] | select(.archived | not) | .name') || ck_owned=""
      if [ -z "$ck_owned" ]; then
        echo "ERROR: the CI bot key step could not list ${userName}'s repos to find other holders." >&2
        exit 1
      fi
      ck_nl=$'\n'
      while IFS= read -r ck_repo; do
        case "$ck_nl$ck_rows$ck_nl" in *"$ck_nl$ck_repo$ck_nl"*) continue ;; esac
        ck_state "$ck_repo"
        [ "$ck_s" = "MISSING -" ] || ck_rows="$ck_rows$ck_nl$ck_repo"
      done <<<"$ck_owned"
      while IFS= read -r ck_repo; do
        [ -n "$ck_repo" ] || continue
        ck_state "$ck_repo"
        ck_read=$((ck_read + 1))
        [ "''${ck_s%% *}" != FRESH ] || continue
        ck_stale=$((ck_stale + 1))
        ${
          if apply then
            ''
              ${
                if secret == null then
                  ''
                    echo "ERROR: the apply LANDED, but ${userName}/$ck_repo's CI_BOT_APP_PRIVATE_KEY is ''${ck_s%% *} and there is no secret command on this system to re-set it." >&2
                    exit 1
                  ''
                else
                  ''
                    # shellcheck disable=SC2016 # expands inside the child, where secret exec put the value
                    GH_TOKEN=$TF_VAR_github_user_token ${secret} exec CI_BOT_APP_PRIVATE_KEY=${items.ciBotAppKey} -- \
                      env -u BASH_ENV ${bash} -c 'printf %s "$CI_BOT_APP_PRIVATE_KEY" | base64 -d | gh secret set CI_BOT_APP_PRIVATE_KEY -R "$1"' _ "${userName}/$ck_repo" || {
                      echo "ERROR: the apply LANDED, but setting CI_BOT_APP_PRIVATE_KEY on ${userName}/$ck_repo failed." >&2
                      echo "  Re-run ${name}: a no-change apply re-runs the step." >&2
                      exit 1
                    }
                    ck_state "$ck_repo"
                    if [ "''${ck_s%% *}" != FRESH ]; then
                      echo "ERROR: ${userName}/$ck_repo's CI_BOT_APP_PRIVATE_KEY still reads $ck_s after the set." >&2
                      exit 1
                    fi
                    echo "re-set CI_BOT_APP_PRIVATE_KEY on ${userName}/$ck_repo from Keychain item ${items.ciBotAppKey} (value not shown; now ''${ck_s#* })" >&2
                  ''
              }
            ''
          else
            ''
              if [ "$ck_s" = "MISSING -" ]; then
                echo "DRIFT: ${userName}/$ck_repo CI_BOT_APP_PRIVATE_KEY is MISSING; github-apply sets it." >&2
              else
                echo "DRIFT: ${userName}/$ck_repo CI_BOT_APP_PRIVATE_KEY is STALE (updated ''${ck_s#* }, before infra/github/ci-bot-key.nix rotatedAt ${rotatedAt}); github-apply re-sets it." >&2
              fi
            ''
        }
      done <<<"$ck_rows"
      if [ "$ck_read" -eq 0 ]; then
        echo "ERROR: the CI bot key step read no repos." >&2
        exit 1
      fi
      ${
        if apply then
          ''
            echo "CI bot key step: $ck_read repos read, $ck_stale re-set" >&2
          ''
        else
          ''
            if [ "$ck_stale" -gt 0 ]; then
              echo "DRIFT: $ck_stale repo(s) with a missing or stale CI_BOT_APP_PRIVATE_KEY (no provider resource, so the tofu plan above cannot show it)." >&2
              exit 2
            fi
            echo "CI bot key check: $ck_read repos read, all set on or after ${rotatedAt}" >&2
          ''
      }
    '';

  mkGithubTofu =
    {
      system,
      name,
      action,
    }:
    let
      yq = "${(pkgsFor system).yq-go}/bin/yq";
      ciBotKeyArgs = {
        inherit name;
        secret =
          let
            p = withSystem system ({ config, ... }: config.packages.secret or null);
          in
          if p == null then null else "${p}/bin/secret";
        bash = "${(pkgsFor system).bash}/bin/bash";
      };
    in
    mkAdoptedTofu {
      inherit system name action;
      stack = "github";
      label = "GitHub";
      plugins = p: [ p.integrations_github ];
      renderer = githubConfig;
      # Two fine-grained PATs, one per owner: GITHUB_TOKEN (the org, the default provider)
      # and TF_VAR_github_user_token (the `github.user` alias, infra/github/stack.nix).
      driftEnv = {
        GITHUB_TOKEN = githubOrgTokenItem;
        TF_VAR_github_user_token = githubUserTokenItem;
      };
      credentialCheck = ''
        if [ -z "''${GITHUB_TOKEN:-}" ] || [ -z "''${TF_VAR_github_user_token:-}" ]; then
          echo "ERROR: GITHUB_TOKEN (${orgName}) and TF_VAR_github_user_token (${userName}) must both be set." >&2
          echo "  nix develop -c secret exec GITHUB_TOKEN=${githubOrgTokenItem} TF_VAR_github_user_token=${githubUserTokenItem} -- nix run .#${name}" >&2
          echo "  Each needs Administration + Variables (write: bypass_actors) on its owner;" >&2
          echo "  ${userName}'s also Secrets (read and write: the CI bot key step)." >&2
          exit 1
        fi
        export GH_TOKEN="$GITHUB_TOKEN"
      '';
      # `gh` reads the data-valued variables with the org's token (infra/github/stack.nix
      # header): every one lives on the org or this repo. A missing one fails here, which
      # the drift check classes as an error.
      vars = ''
        TF_VAR_ci_bot_client_id=$(gh variable get CI_BOT_CLIENT_ID --org ${orgName})
        TF_VAR_rollup_sheet_id=$(gh variable get ROLLUP_SHEET_ID -R ${orgName}/${repoName})
        TF_VAR_rollup_wif_provider=$(gh variable get ROLLUP_WIF_PROVIDER -R ${orgName}/${repoName})
        TF_VAR_gws_customer_id=$(gh variable get GWS_CUSTOMER_ID -R ${orgName}/${repoName})
        TF_VAR_gws_chrome_org_unit_id=$(gh variable get GWS_CHROME_ORG_UNIT_ID -R ${orgName}/${repoName})
        export TF_VAR_ci_bot_client_id TF_VAR_rollup_sheet_id TF_VAR_rollup_wif_provider
        export TF_VAR_gws_customer_id TF_VAR_gws_chrome_org_unit_id
      '';
      createLine = "The others would be CREATED next to their live objects.";
      # prevent_destroy stops a ruleset delete inside tofu too; this refuses before tofu.
      dropLines = [
        "Applying it would DELETE each one (a ruleset is a repo's branch protection),"
        "UNLESS a 'removed' block with destroy = false names it (infra/github/stack.nix,"
        "retiredRepos): then the plan shows a FORGET and nothing on GitHub is deleted."
      ];
      applyGuard = templatesGuard {
        rev = inputs.kattakath-dotgithub.rev;
        inherit name;
      };
      # UNMODELLED RULESET FIELDS (infra/github/stack.nix header): provider 6.13.0 updates a
      # ruleset with a full PUT that omits three pull_request fields, and GitHub then sets
      # require_extra_approval_for_unattributed_changes to true (measured 2026-11-26). The
      # plan cannot show it, so after every apply each rendered ruleset is read back and any
      # of those fields that differs from the pinned template is PUT back; an unchanged
      # ruleset gets no write. Not apply-ruleset.sh: it creates only, and refuses a repo
      # that already has a ruleset (bootstrap-only since kattakath/.github 8369364d). Retire this when the provider models the
      # fields (integrations/terraform-provider-github#3664).
      postApply = ''
        rs_want=$(jq -c '[.rules[] | select(.type == "pull_request") | .parameters
          | with_entries(select(.key | IN("required_reviewers", "dismissal_restriction",
              "require_extra_approval_for_unattributed_changes")))][0] // {}' \
          "${inputs.kattakath-dotgithub}/rulesets/main.json")
        if [ "$rs_want" != "{}" ]; then
          # The list is read into a variable first, so a failing jq stops here (errexit)
          # instead of feeding the loop nothing and reporting a clean "0 restored".
          rs_list=$(jq -r '.import[] | select(.to | startswith("github_repository_ruleset."))
            | [(.provider // "org"), (.id | split(":")[0]), (.id | split(":")[1])] | @tsv' config.tf.json)
          rs_fail() {
            echo "ERROR: the apply LANDED, but the ruleset post-check stopped at $1." >&2
            echo "  Rulesets after it are unchecked. Re-run github-apply: a no-change apply re-runs the check." >&2
            exit 1
          }
          rs_checked=0
          rs_restored=0
          while IFS=$'\t' read -r rs_prov rs_repo rs_id; do
            [ -n "$rs_id" ] || continue
            rs_owner=${orgName}
            rs_tok=$GITHUB_TOKEN
            if [ "$rs_prov" = "github.user" ]; then
              rs_owner=${userName}
              rs_tok=$TF_VAR_github_user_token
            fi
            rs_live=$(GH_TOKEN=$rs_tok gh api "repos/$rs_owner/$rs_repo/rulesets/$rs_id" --jq .rules) ||
              rs_fail "reading $rs_owner/$rs_repo ruleset $rs_id"
            rs_fixed=$(jq -c --argjson w "$rs_want" \
              'map(if .type == "pull_request" then .parameters += $w else . end)' <<<"$rs_live")
            if [ "$(jq -c . <<<"$rs_live")" != "$rs_fixed" ]; then
              GH_TOKEN=$rs_tok gh api -X PUT "repos/$rs_owner/$rs_repo/rulesets/$rs_id" \
                --input - --silent <<<"{\"rules\": $rs_fixed}" ||
                rs_fail "writing $rs_owner/$rs_repo ruleset $rs_id"
              echo "restored $rs_owner/$rs_repo ruleset $rs_id to the template's $rs_want" >&2
              rs_restored=$((rs_restored + 1))
            fi
            rs_checked=$((rs_checked + 1))
          done <<<"$rs_list"
          if [ "$rs_checked" -eq 0 ]; then
            echo "ERROR: the ruleset post-check found no rulesets in the render, so it checked nothing." >&2
            exit 1
          fi
          echo "ruleset post-check: $rs_checked checked, $rs_restored restored (fields the provider does not model)" >&2
        fi
        ${prtPolicyStep {
          mode = "apply";
          inherit name yq;
        }}
        ${pvrStep {
          mode = "apply";
          inherit name;
        }}
        ${ciBotKeyStep (ciBotKeyArgs // { mode = "apply"; })}
      '';
      postPlan = combinePostChecks [
        (prtPolicyStep {
          mode = "check";
          inherit name yq;
        })
        (pvrStep {
          mode = "check";
          inherit name;
        })
        (ciBotKeyStep (ciBotKeyArgs // { mode = "check"; }))
      ];
    };

in
{
  # The renderers, exported for private/external callers (see the header).
  flake.lib = {
    inherit
      cfTunnelConfig
      ;
    # EVERY stack's render, keyed by its name in ../_lib/terranix-stacks.nix, exactly as
    # its *-plan wrapper renders it (cf-tunnel with the real hostedSites). Read by the
    # security checks in modules/parts/checks.nix: trivy-terranix scans each derivation,
    # and mcp-portal-posture reads `.config`, the attrset terranix serialised, so
    # no check needs import-from-derivation. Keyed by `stacks.names` so a stack added
    # there without a renderer here throws at eval instead of going unscanned.
    terranixStackRenders =
      system:
      let
        renders = {
          cf-tunnel = cfTunnelConfig { inherit system hostedSites; };
          cf-access-org = cfAccessOrgConfig { inherit system; };
          cf-zones = cfZonesConfig { inherit system; };
          gcp-foundation = gcpFoundationConfig { inherit system; };
          gcp-budget = gcpBudgetConfig { inherit system; };
          cf-mcp-portals = cfMcpPortalsConfig { inherit system; };
          cf-ai-search = cfAiSearchConfig { inherit system; };
          cf-gateway = cfGatewayConfig { inherit system; };
          hc-checks = hcChecksConfig { inherit system; };
          grafana = grafanaConfig { inherit system; };
          github = githubConfig { inherit system; };
          gws-chrome = gwsChromeConfig { inherit system; };
        };
        names = builtins.attrNames renders;
        sorted = builtins.sort builtins.lessThan stacks.names;
      in
      assert nixpkgs.lib.assertMsg (names == sorted)
        "terranixStackRenders: renders (${toString names}) != terranix-stacks.nix names (${toString sorted})";
      renders;
  };

  perSystem =
    {
      config,
      system,
      pkgs,
      ...
    }:
    {
      # Every terranix wrapper's --help, RUN (unlike cli-contract, which only reads them): in the
      # sandbox, with an empty HOME and no network. It must exit 0 with text on stdout and
      # create nothing under HOME (no state dir), which also proves it reached no tofu, gh or
      # gcloud call: any of those would fail here.
      checks.terranix-help =
        let
          wrappers = nixpkgs.lib.filterAttrs (
            n: _: builtins.match ".*-(plan|apply|import|destroy)" n != null
          ) config.apps;
          runs = nixpkgs.lib.concatStringsSep "\n" (
            nixpkgs.lib.mapAttrsToList (n: a: "check ${n} ${a.program}") wrappers
          );
        in
        (pkgsFor system).runCommand "terranix-help" { } ''
          fails=0 n=0
          check() {
            local name=$1 prog=$2 h
            h=$(mktemp -d)
            n=$((n + 1))
            if ! HOME=$h XDG_STATE_HOME=$h/state "$prog" --help > "$h.out" 2> "$h.err"; then
              echo "FAIL $name: --help exited non-zero: $(head -c 300 "$h.err")"; fails=1; return
            fi
            [ -s "$h.out" ] || { echo "FAIL $name: --help printed nothing on stdout"; fails=1; return; }
            [ -z "$(ls -A "$h")" ] || { echo "FAIL $name: --help created $(ls -A "$h") under HOME"; fails=1; return; }
            grep -q "Usage: nix develop -c nix run .#$name" "$h.out" || { echo "FAIL $name: no usage line"; fails=1; return; }
          }
          ${runs}
          [ "$n" -gt 0 ] || { echo "terranix-help: VACUOUS - no wrapper found"; exit 1; }
          [ "$fails" = 0 ] || exit 1
          echo "terranix-help: $n wrappers print --help on stdout, exit 0, touch no state" > "$out"
        '';

      # github-apply's templatesGuard, the SAME text the wrapper runs, against a stubbed gh
      # (the stub prints the tree sha that real gh's --jq .sha would). Cases: main moved but
      # rulesets/ unchanged -> pass; rulesets/ changed -> refuse; an unreadable tree -> refuse
      # (fail closed, the negative control); the documented override -> pass.
      checks.github-templates-guard =
        let
          guard = pkgs.writeText "templates-guard.sh" (templatesGuard {
            rev = "PINREV";
            name = "github-apply";
          });
        in
        pkgs.runCommand "github-templates-guard" { nativeBuildInputs = [ pkgs.bash ]; } ''
          mkdir bin
          cat > bin/gh <<EOS
          #!${pkgs.bash}/bin/bash
          case "\$2" in
            *trees/PINREV:rulesets) [ "\$PIN_TREE" = fail ] && exit 1; echo "\$PIN_TREE" ;;
            *trees/main:rulesets) [ "\$LIVE_TREE" = fail ] && exit 1; echo "\$LIVE_TREE" ;;
            *) echo "stub gh: unexpected \$*" >&2; exit 2 ;;
          esac
          EOS
          chmod +x bin/gh
          export PATH=$PWD/bin:$PATH
          run() { PIN_TREE=$1 LIVE_TREE=$2 GITHUB_ALLOW_STALE_TEMPLATES=''${3:-} bash -euo pipefail ${guard} 2>err; }
          fail() { echo "FAIL: $*"; cat err; exit 1; }
          run aaa aaa || fail "same rulesets/ tree (main moved elsewhere) must pass"
          if run aaa bbb; then fail "a changed rulesets/ tree must refuse"; fi
          grep -q "is not that repo's main rulesets/" err || fail "the refusal must name the rulesets/ tree"
          grep -q "nix flake update kattakath-dotgithub" err || fail "the refusal must keep its remedy"
          if run fail aaa; then fail "an unreadable pin tree must refuse (fail closed)"; fi
          if run aaa fail; then fail "an unreadable main tree must refuse (fail closed)"; fi
          run aaa bbb 1 || fail "the documented override must pass"
          echo "github-templates-guard: 5 cases pass" > "$out"
        '';

      # prtPolicyStep, the SAME text github-apply and github-plan run, against a stubbed gh
      # that serves a list page, a policy object and a caller file per repo and logs every
      # call with the token it got. The check mode runs inside postPlanRun, the wrapper's
      # exit combiner, with a stubbed plan exiting $TOFU_RC. Rows: one registered repo per
      # owner (token routing; the user repo's caller is "remote", so check GETs its file) and
      # one unregistered org repo. Cases: absent (apply POSTs the full body, check exits 2),
      # matching with GitHub's extra fields (no write, check 0, or tofu's 2), differing (apply
      # PUTs the full body to /<id>, check 2), a failed plan (its 1 stays 1, nothing read), an
      # unreadable list or policy and a duplicate name (both modes fail closed with 1, never
      # 2), a stray managed policy in an unregistered repo (apply DELETEs it and only it,
      # check 2), an empty registry (deletes only), and a caller with an extra push trigger
      # (check 2, naming the file and the trigger).
      checks.github-prt-policy =
        let
          yq = "${pkgs.yq-go}/bin/yq";
          rows2 = "${orgName}\t${repoName}\t.github/workflows/a.yml\n${userName}\tuserscripts\t.github/workflows/b.yml\n${orgName}\tskills\t-";
          rows0 = "${orgName}\t${repoName}\t-\n${userName}\tuserscripts\t-\n${orgName}\tskills\t-";
          applyStep =
            rows:
            pkgs.writeText "prt-policy-apply.sh" (prtPolicyStep {
              inherit rows yq;
              mode = "apply";
              name = "github-apply";
            });
          checkStep =
            rows:
            pkgs.writeText "prt-policy-check.sh" (postPlanRun {
              run = ''exit "$TOFU_RC"'';
              post = prtPolicyStep {
                inherit rows yq;
                mode = "check";
                name = "github-plan";
              };
            });
          # The full object, served at /policies/<id>; the list serves it WITHOUT conditions
          # and rules, so a step that compared the list items would never match.
          policy = id: name: caller: enforcement: {
            inherit id name enforcement;
            source = "x";
            source_type = "Repository";
            target = "repository";
            conditions.workflow_path = {
              include = [ caller ];
              exclude = [ ];
            };
            rules = [
              {
                type = "restrict_action_events";
                parameters = {
                  allowed_events = [ "pull_request_target" ];
                  allowed_actors = null;
                };
              }
            ];
          };
          listOf = ps: {
            total_count = builtins.length ps;
            policies = map (
              p:
              removeAttrs p [
                "conditions"
                "rules"
              ]
            ) ps;
          };
          # serve <caller> <enforcement>: two quoted shell words, the list page and the object.
          serve =
            caller: enforcement:
            let
              p = policy 7 prtPolicyName caller enforcement;
            in
            "'${builtins.toJSON (listOf [ p ])}' '${builtins.toJSON p}'";
          # A stray managed policy (id 9) next to one of another name (id 10): a list page.
          strayList = builtins.toJSON (listOf [
            (policy 9 prtPolicyName ".github/workflows/x.yml" "active")
            (policy 10 "someone-elses-policy" ".github/workflows/x.yml" "active")
          ]);
        in
        pkgs.runCommand "github-prt-policy"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.jq
            ];
          }
          ''
            mkdir bin fix
            cat > bin/gh <<EOS
            #!${pkgs.bash}/bin/bash
            m=GET; u=
            while [ \$# -gt 0 ]; do
              case "\$1" in -X) m=\$2; shift ;; repos/*) u=\$1 ;; esac
              shift
            done
            echo "\$m \''${u%%\?*} \$GH_TOKEN" >> "\$GH_LOG"
            case "\$m" in
              GET)
                f="\$FIX/\$(echo "\''${u%%\?*}" | tr / _)"
                [ -f "\$f" ] || exit 1
                cat "\$f" ;;
              DELETE) ;;
              *) cat > "\$GH_LOG.\$m.\$(echo "\$u" | tr / _)" ;;
            esac
            EOS
            chmod +x bin/gh
            export PATH=$PWD/bin:$PATH FIX=$PWD/fix GH_LOG=$PWD/log
            export GITHUB_TOKEN=orgtok TF_VAR_github_user_token=usertok
            a=repos_${orgName}_${repoName}_actions_policies
            b=repos_${userName}_userscripts_actions_policies
            c=repos_${orgName}_skills_actions_policies
            bwf=repos_${userName}_userscripts_contents_.github_workflows_b.yml
            # put <fixture> <list page> <object>
            put() { echo "$2" > "fix/$1"; echo "$3" > "fix/$1_7"; }
            # caller <yaml>: serve it as b.yml's contents object (base64 with line breaks, as GitHub does)
            caller() { printf '%s' "$1" > wf.yml; jq -n --arg c "$(base64 < wf.yml)" '{content: $c, encoding: "base64"}' > fix/$bwf; }
            # rc <script> [tofu rc]: run it, print its exit code
            rc() { rm -f log log.*; touch log; r=0; TOFU_RC=''${2:-0} bash -euo pipefail "$1" 2>err || r=$?; echo "$r"; }
            fail() { echo "FAIL: $*"; cat err; [ -f log ] && cat log; exit 1; }
            expect() { got=$(rc "$2" "''${3:-0}"); [ "$got" = "$1" ] || fail "$4 (exit $got, want $1)"; }
            empty='{"total_count":0,"policies":[]}'
            writes() { grep -c '^\(POST\|PUT\|DELETE\)' log || true; }
            caller $'name: x\non:\n  pull_request_target:\n    types: [closed]\njobs: {}\n'

            # 1 absent
            echo "$empty" > fix/$a; echo "$empty" > fix/$b; echo "$empty" > fix/$c
            expect 0 ${applyStep rows2} 0 "absent: apply must succeed"
            grep -qx "POST repos/${orgName}/${repoName}/actions/policies orgtok" log || fail "absent: org repo must POST with the org token"
            grep -qx "POST repos/${userName}/userscripts/actions/policies usertok" log || fail "absent: user repo must POST with the user token"
            grep -qx "GET repos/${orgName}/skills/actions/policies orgtok" log || fail "absent: an unregistered declared repo must be read"
            jq -e '.name == "${prtPolicyName}" and .enforcement == "active"
              and .conditions.workflow_path == {include: [".github/workflows/a.yml"], exclude: []}
              and .rules == [{type: "restrict_action_events", parameters: {allowed_events: ["pull_request_target"]}}]' \
              log.POST.$a >/dev/null || fail "absent: the POST body is not the declared policy"
            expect 2 ${checkStep rows2} 0 "absent: check must exit 2 (drift) after a clean plan"
            grep -q "has no Actions policy named" err || fail "absent: check must say what is missing"
            [ "$(writes)" = 0 ] || fail "check mode must never write"
            expect 1 ${checkStep rows2} 1 "a failed plan: tofu's 1 must stay 1"
            [ ! -s log ] || fail "a failed plan: the policy check must not run"
            expect 3 ${checkStep rows2} 3 "a failed plan: any other tofu code is returned as-is"

            # 2 match
            put $a ${serve ".github/workflows/a.yml" "active"}
            put $b ${serve ".github/workflows/b.yml" "active"}
            expect 0 ${applyStep rows2} 0 "match: apply must succeed"
            [ "$(writes)" = 0 ] || fail "match: apply must not write"
            grep -qx "GET repos/${orgName}/${repoName}/actions/policies/7 orgtok" log || fail "match: must read the policy by id"
            expect 0 ${checkStep rows2} 0 "match: check must pass"
            grep -qx "GET repos/${userName}/userscripts/contents/.github/workflows/b.yml usertok" log || fail "match: check must read the remote caller"
            ! grep -q "contents/.github/workflows/a.yml" log || fail "match: this repo's caller is checked from source, not GET"
            expect 2 ${checkStep rows2} 2 "match: tofu's drift (2) must stay 2"

            # 3 differs
            put $a ${serve ".github/workflows/a.yml" "disabled"}
            expect 0 ${applyStep rows2} 0 "differs: apply must succeed"
            grep -qx "PUT repos/${orgName}/${repoName}/actions/policies/7 orgtok" log || fail "differs: must PUT to the policy id"
            [ "$(writes)" = 1 ] || fail "differs: only the differing repo is written"
            jq -e '.enforcement == "active" and .conditions.workflow_path.include == [".github/workflows/a.yml"]' \
              log.PUT.''${a}_7 >/dev/null || fail "differs: the PUT must carry the full body, workflow_path included"
            expect 2 ${checkStep rows2} 0 "differs: check must exit 2"
            grep -q "differs from the declared one" err || fail "differs: check must say it differs"
            put $a ${serve ".github/workflows/a.yml" "active"}

            # 4 unreadable: an error (1), never drift (2)
            rm fix/''${a}_7
            expect 1 ${applyStep rows2} 0 "unreadable policy: apply must fail closed"
            expect 1 ${checkStep rows2} 0 "unreadable policy: check must exit 1"
            expect 1 ${checkStep rows2} 2 "unreadable policy: an error beats tofu's 2"
            rm fix/$a
            expect 1 ${applyStep rows2} 0 "unreadable list: apply must fail closed"
            expect 1 ${checkStep rows2} 0 "unreadable list: check must exit 1"
            put $a ${serve ".github/workflows/a.yml" "active"}
            rm fix/$bwf
            expect 1 ${checkStep rows2} 0 "unreadable caller file: check must exit 1"
            caller $'on: {pull_request_target: {}}\n'

            # 5 duplicate
            jq -c '.policies += .policies | .total_count = 2' fix/$b > fix/$a
            expect 1 ${applyStep rows2} 0 "duplicate: apply must refuse"
            [ "$(writes)" = 0 ] || fail "duplicate: apply must not write"
            expect 1 ${checkStep rows2} 0 "duplicate: check must refuse with 1"
            put $a ${serve ".github/workflows/a.yml" "active"}

            # 6 stray managed policy in an unregistered repo
            echo '${strayList}' > fix/$c
            expect 1 ${applyStep rows2} 0 "stray without GITHUB_PRT_ALLOW_DROPS: apply must refuse"
            [ "$(writes)" = 0 ] || fail "stray without the override: nothing may be DELETEd"
            grep -q "REFUSED: ${orgName}/skills is not in actions-policies.nix" err || fail "stray: the refusal must name the repo"
            grep -q "GITHUB_PRT_ALLOW_DROPS=1" err || fail "stray: the refusal must print the override"
            export GITHUB_PRT_ALLOW_DROPS=1
            expect 0 ${applyStep rows2} 0 "stray: apply must succeed"
            grep -qx "DELETE repos/${orgName}/skills/actions/policies/9 orgtok" log || fail "stray: apply must DELETE the managed policy with the org token"
            [ "$(writes)" = 1 ] || fail "stray: exactly one write, never the other-named policy (10)"
            expect 2 ${checkStep rows2} 0 "stray: check must exit 2"
            grep -q "skills is not in actions-policies.nix" err || fail "stray: check must name the repo"
            [ "$(writes)" = 0 ] || fail "stray: check must not write"
            echo "$empty" > fix/$c

            # 7 empty registry: the step only enforces absence
            expect 0 ${applyStep rows0} 0 "empty registry: apply must succeed"
            grep -qx "DELETE repos/${orgName}/${repoName}/actions/policies/7 orgtok" log || fail "empty registry: org policy must be DELETEd"
            grep -qx "DELETE repos/${userName}/userscripts/actions/policies/7 usertok" log || fail "empty registry: user policy must be DELETEd with the user token"
            ! grep -q '^\(POST\|PUT\)' log || fail "empty registry: deletes only"
            expect 2 ${checkStep rows0} 0 "empty registry with policies: check must exit 2"
            echo "$empty" > fix/$a; echo "$empty" > fix/$b
            expect 0 ${applyStep rows0} 0 "empty registry, none live: apply must succeed"
            [ "$(writes)" = 0 ] || fail "empty registry, none live: no writes"
            expect 0 ${checkStep rows0} 0 "empty registry, none live: check must pass"
            unset GITHUB_PRT_ALLOW_DROPS
            put $a ${serve ".github/workflows/a.yml" "active"}
            put $b ${serve ".github/workflows/b.yml" "active"}

            # 8 a remote caller gains a push trigger
            caller $'on:\n  pull_request_target:\n  push:\n    branches: [main]\n'
            expect 2 ${checkStep rows2} 0 "push trigger: check must exit 2"
            grep -q "\.github/workflows/b.yml triggers on" err || fail "push trigger: must name the file"
            grep -q "BLOCKS: push\." err || fail "push trigger: must name the offending trigger"
            caller $'on: [pull_request_target, schedule]\n'
            expect 2 ${checkStep rows2} 0 "list-form schedule trigger: check must exit 2"
            grep -q "BLOCKS: schedule\." err || fail "list form: must name schedule"
            caller $'on: pull_request_target\n'
            expect 0 ${checkStep rows2} 0 "string-form pull_request_target only: check must pass"

            echo "github-prt-policy: 8 cases pass" > "$out"
          '';

      # pvrStep (the text github-apply and github-plan run) against a stubbed gh, plus
      # combinePostChecks, github-plan's post-plan combiner, inside postPlanRun. Cases: off
      # (apply PUTs with the owner's token, check 2), on (no write, check 0), unreadable or
      # shapeless (1 in both modes, never 2), and the combiner (a drift does not skip the
      # next check, an error beats a drift, a check's own failing command is 1, not 2).
      checks.github-pvr =
        let
          rows = "${orgName}\t${repoName}\n${userName}\tuserscripts";
          step =
            mode:
            pkgs.writeText "pvr-${mode}.sh" (postPlanRun {
              run = "exit 0";
              post = combinePostChecks [
                (pvrStep {
                  inherit mode rows;
                  name = "github-x";
                })
              ];
            });
          combo =
            a: b:
            pkgs.writeText "combo.sh" (postPlanRun {
              run = "exit 0";
              post = combinePostChecks [
                a
                b
              ];
            });
        in
        pkgs.runCommand "github-pvr" { nativeBuildInputs = [ pkgs.jq ]; } ''
          mkdir bin fix
          cat > bin/gh <<EOS
          #!${pkgs.bash}/bin/bash
          m=GET; u=
          while [ \$# -gt 0 ]; do
            case "\$1" in -X) m=\$2; shift ;; repos/*) u=\$1 ;; esac
            shift
          done
          echo "\$m \$u \$GH_TOKEN" >> "\$GH_LOG"
          if [ "\$m" = GET ]; then
            f="\$FIX/\$(echo "\$u" | tr / _)"
            [ -f "\$f" ] || exit 1
            cat "\$f"
          fi
          EOS
          chmod +x bin/gh
          export PATH=$PWD/bin:$PATH FIX=$PWD/fix GH_LOG=$PWD/log
          export GITHUB_TOKEN=orgtok TF_VAR_github_user_token=usertok
          a=repos_${orgName}_${repoName}_private-vulnerability-reporting
          b=repos_${userName}_userscripts_private-vulnerability-reporting
          rc() { rm -f log; touch log; r=0; bash -euo pipefail "$1" 2>err || r=$?; echo "$r"; }
          fail() { echo "FAIL: $*"; cat err log; exit 1; }
          expect() { got=$(rc "$2"); [ "$got" = "$1" ] || fail "$3 (exit $got, want $1)"; }

          # 1 off on the user repo
          echo '{"enabled":true}' > fix/$a; echo '{"enabled":false}' > fix/$b
          expect 0 ${step "apply"} "off: apply must succeed"
          grep -qx "PUT repos/${userName}/userscripts/private-vulnerability-reporting usertok" log || fail "off: PUT with the user token"
          [ "$(grep -c '^PUT' log)" = 1 ] || fail "off: only the off repo is written"
          grep -qx "GET repos/${orgName}/${repoName}/private-vulnerability-reporting orgtok" log || fail "off: org read with the org token"
          expect 2 ${step "check"} "off: check must exit 2"
          grep -q "userscripts has private vulnerability reporting OFF" err || fail "off: check must name the repo"
          ! grep -q '^PUT' log || fail "check must never write"

          # 2 all on
          echo '{"enabled":true}' > fix/$b
          expect 0 ${step "apply"} "on: apply must succeed"
          ! grep -q '^PUT' log || fail "on: no write"
          expect 0 ${step "check"} "on: check must pass"

          # 3 unreadable or shapeless: an error, never drift
          rm fix/$b
          expect 1 ${step "apply"} "unreadable: apply must fail closed"
          expect 1 ${step "check"} "unreadable: check must exit 1"
          echo '{}' > fix/$b
          expect 1 ${step "check"} "no enabled field: check must exit 1"
          : > fix/$b
          expect 1 ${step "check"} "empty body: check must exit 1, not drift"
          echo '{"enabled":true}' > fix/$b

          # 4 the combiner
          expect 2 ${combo "exit 2" "touch second"} "drift then ok: 2"
          [ -f second ] || fail "a drift must not skip the next check"
          expect 1 ${combo "exit 2" "exit 1"} "drift then error: the error wins"
          expect 1 ${combo "false; exit 2" "exit 0"} "a failing command inside a check is 1, not drift"
          expect 0 ${combo "exit 0" "exit 0"} "both clean: 0"

          echo "github-pvr: 4 cases pass" > "$out"
        '';

      # ciBotKeyStep against a stubbed gh and a stubbed `secret` (the Keychain is not in the
      # sandbox). The stub item holds the base64 of a sentinel, so the test can prove the
      # decoded value reached `gh secret set` on stdin (its hash) and never argv, stdout,
      # stderr or a log. Cases: stale + missing + fresh (check 2 naming each holder, never a
      # write or a Keychain read; apply re-sets only the two, then a re-plan passes), all
      # fresh (no write), a failed or shapeless read (1, never drift), a set that does not
      # take (the re-read fails the apply), no `secret` on the system (1).
      checks.github-ci-bot-key =
        let
          rows = "free-rag\nrepo-kit\nuserscripts";
          step =
            mode: secret:
            pkgs.writeText "ci-bot-key-${mode}.sh" (postPlanRun {
              run = "exit 0";
              post = combinePostChecks [
                (ciBotKeyStep {
                  inherit mode rows secret;
                  name = "github-x";
                  rotatedAt = "2026-12-10";
                  bash = "${pkgs.bash}/bin/bash";
                })
              ];
            });
          stubSecret = pkgs.writeShellScript "secret" ''
            # secret exec ENV=ITEM -- CMD...: the item's value is the base64 of $SENTINEL.
            [ "$1" = exec ] || exit 64
            spec=$2
            [ "$3" = -- ] || exit 64
            shift 3
            echo "exec $spec" >> "$SECRET_LOG"
            export "''${spec%%=*}=$(printf %s "$SENTINEL" | ${pkgs.coreutils}/bin/base64 -w0)"
            exec "$@"
          '';
        in
        pkgs.runCommand "github-ci-bot-key"
          {
            nativeBuildInputs = [
              pkgs.jq
              pkgs.coreutils
            ];
          }
          ''
            mkdir bin fix
            cat > bin/gh <<EOS
            #!${pkgs.bash}/bin/bash
            # argv and GH_TOKEN to the log; a 'secret set' logs only the HASH of its stdin.
            echo "\$* \$GH_TOKEN" >> "\$GH_LOG"
            if [ "\$1" = api ]; then
              f="\$FIX/\$(echo "\$2" | tr '/?=' '___')"
              [ -f "\$f" ] || exit 1
              cat "\$f"
            elif [ "\$1 \$2" = "secret set" ]; then
              echo "stdin-sha256 \$(sha256sum | cut -d' ' -f1)" >> "\$GH_LOG"
              r=\''${5#*/}
              f="\$FIX/repos_ismailkattakath_\''${r}_actions_secrets_per_page_100"
              [ -n "\''${NOFLIP:-}" ] ||
                echo '{"total_count":1,"secrets":[{"name":"CI_BOT_APP_PRIVATE_KEY","updated_at":"2026-12-21T09:00:00Z"}]}' > "\$f"
            else
              exit 64
            fi
            EOS
            chmod +x bin/gh
            export PATH=$PWD/bin:$PATH FIX=$PWD/fix GH_LOG=$PWD/log SECRET_LOG=$PWD/slog
            export GITHUB_TOKEN=orgtok TF_VAR_github_user_token=usertok
            export SENTINEL=SENTINEL-PEM-0b5e7c
            want_hash=$(printf %s "$SENTINEL" | sha256sum | cut -d' ' -f1)
            fx() { echo "$PWD/fix/repos_${userName}_$1_actions_secrets_per_page_100"; }
            sec() { echo "{\"total_count\":2,\"secrets\":[{\"name\":\"OTHER\",\"updated_at\":\"2026-12-20T00:00:00Z\"},{\"name\":\"CI_BOT_APP_PRIVATE_KEY\",\"updated_at\":\"$1\"}]}"; }
            rc() { rm -f log slog; touch log slog; r=0; bash -euo pipefail "$1" >stdout 2>err || r=$?; echo "$r"; }
            fail() { echo "FAIL: $*"; cat err log slog; exit 1; }
            # The owned-repo listing discovery reads; by default it adds nothing beyond `rows`.
            own() { echo "$1" > "$PWD/fix/user_repos_affiliation_owner&per_page_100"; }
            own '[{"name":"free-rag","archived":false},{"name":"repo-kit","archived":false},{"name":"userscripts","archived":false}]'
            expect() { got=$(rc "$2"); [ "$got" = "$1" ] || fail "$3 (exit $got, want $1)"; }
            no_leak() {
              b64=$(printf %s "$SENTINEL" | base64 -w0)
              ! grep -qF -e "$SENTINEL" -e "$b64" stdout err log slog || fail "$1: the key value leaked"
            }

            # 1 stale (free-rag), missing (repo-kit), fresh (userscripts)
            sec 2026-11-02T20:16:22Z > "$(fx free-rag)"
            echo '{"total_count":1,"secrets":[{"name":"OTHER","updated_at":"2026-12-20T00:00:00Z"}]}' > "$(fx repo-kit)"
            sec 2026-12-10T00:00:01Z > "$(fx userscripts)"
            expect 2 ${step "check" stubSecret} "stale: check must exit 2"
            grep -q "${userName}/free-rag .*STALE.*2026-11-02T20:16:22Z" err || fail "check must name the stale holder and its date"
            grep -q "${userName}/repo-kit .*MISSING" err || fail "check must name the missing holder"
            ! grep -q userscripts err || fail "check must not name a fresh holder"
            ! grep -q "secret set" log || fail "check must never write"
            [ ! -s slog ] || fail "check must never read the Keychain"
            grep -q "api repos/${userName}/free-rag/actions/secrets?per_page=100 usertok" log || fail "reads use the user token"

            expect 0 ${step "apply" stubSecret} "stale: apply must succeed"
            [ "$(grep -c '^secret set' log)" = 2 ] || fail "apply sets exactly the two stale holders"
            grep -qx "secret set CI_BOT_APP_PRIVATE_KEY -R ${userName}/free-rag usertok" log || fail "free-rag set with the user token"
            grep -qx "secret set CI_BOT_APP_PRIVATE_KEY -R ${userName}/repo-kit usertok" log || fail "repo-kit set"
            ! grep -q "userscripts usertok$" <(grep '^secret set' log) || fail "a fresh holder is never written"
            [ "$(grep -c "^stdin-sha256 $want_hash$" log)" = 2 ] || fail "the DECODED key must reach gh on stdin"
            [ "$(grep -c '^exec CI_BOT_APP_PRIVATE_KEY=${items.ciBotAppKey}$' slog)" = 2 ] || fail "one Keychain read per stale holder"
            no_leak "apply"
            expect 0 ${step "check" stubSecret} "after apply: a re-plan must pass"

            # 2 all fresh: no write, no Keychain read
            expect 0 ${step "apply" stubSecret} "fresh: apply must succeed"
            ! grep -q "secret set" log || fail "fresh: no write"
            [ ! -s slog ] || fail "fresh: no Keychain read"
            expect 0 ${step "check" null} "fresh with no secret binary: check needs none"

            # 3 a failed or shapeless read is an error, never drift
            mv "$(fx repo-kit)" held
            expect 1 ${step "check" stubSecret} "unreadable: check must exit 1"
            expect 1 ${step "apply" stubSecret} "unreadable: apply must fail closed"
            echo '{"message":"x"}' > "$(fx repo-kit)"
            expect 1 ${step "check" stubSecret} "no secrets array: check must exit 1"
            : > "$(fx repo-kit)"
            expect 1 ${step "check" stubSecret} "empty body: check must exit 1"
            sec yesterday > "$(fx repo-kit)"
            expect 1 ${step "check" stubSecret} "malformed updated_at: check must exit 1"
            mv held "$(fx repo-kit)"

            # 4 a set that does not take: the re-read fails the apply
            sec 2026-11-02T20:16:22Z > "$(fx free-rag)"
            export NOFLIP=1
            expect 1 ${step "apply" stubSecret} "unchanged after set: apply must exit 1"
            unset NOFLIP
            grep -q "free-rag" err || fail "the failed re-read must name the repo"

            # 5 no secret binary on this system: a stale holder cannot be re-set
            expect 1 ${step "apply" null} "no secret binary: apply must exit 1"
            ! grep -q "secret set" log || fail "no secret binary: no write"

            # 6 discovery: an owned repo outside `rows` that already holds the key is rotated;
            # one without the secret, or archived, never is
            sec 2026-12-10T00:00:01Z > "$(fx free-rag)"
            own '[{"name":"free-rag","archived":false},{"name":"repo-kit","archived":false},{"name":"userscripts","archived":false},{"name":"holder","archived":false},{"name":"bare","archived":false},{"name":"frozen","archived":true}]'
            sec 2026-11-02T20:16:22Z > "$(fx holder)"
            echo '{"total_count":0,"secrets":[]}' > "$(fx bare)"
            sec 2026-11-02T20:16:22Z > "$(fx frozen)"
            expect 2 ${step "check" stubSecret} "discovered stale holder: check must exit 2"
            grep -q "${userName}/holder .*STALE" err || fail "check must name the discovered holder"
            ! grep -q -e "/bare " -e "/frozen " err || fail "a non-holder or archived repo is never named"
            grep -q "api user/repos?affiliation=owner&per_page=100 --paginate usertok" log || fail "discovery lists with the user token"
            expect 0 ${step "apply" stubSecret} "discovered holder: apply must succeed"
            grep -qx "secret set CI_BOT_APP_PRIVATE_KEY -R ${userName}/holder usertok" log || fail "the discovered holder is re-set"
            ! grep -q -e "-R ${userName}/bare " -e "-R ${userName}/frozen " log || fail "a non-holder or archived repo is never given the key"
            no_leak "discovery apply"
            expect 0 ${step "check" stubSecret} "after discovery apply: a re-plan must pass"

            # 7 the listing fails or is empty: an error, never a silent rows-only pass
            rm "$PWD/fix/user_repos_affiliation_owner&per_page_100"
            expect 1 ${step "check" stubSecret} "unlistable: check must exit 1"
            own '[]'
            expect 1 ${step "check" stubSecret} "empty listing: check must exit 1"

            echo "github-ci-bot-key: 7 cases pass" > "$out"
          '';

      # TRIGGER GUARD, local half: each registered caller in THIS repo must trigger on
      # pull_request_target and nothing else, because its policy is a path-scoped ALLOWLIST
      # and GitHub would silently block any other event (push, schedule, workflow_dispatch,
      # merge_group, pull_request, workflow_call, ...). Read from source with yq-go (YAML 1.2,
      # so the key `on` stays a string). Callers in other repos cannot be read hermetically:
      # github-plan's check mode GETs those (prtPolicyStep). A negative control proves the
      # guard fires on an extra push trigger.
      checks.github-prt-triggers =
        let
          local = nixpkgs.lib.attrByPath [ orgName repoName ] null prtPolicyRegistry;
          files = nixpkgs.lib.optional (local != null) "${../.. + "/${local}"}=${local}";
          bad = pkgs.writeText "bad.yml" "on:\n  pull_request_target:\n  push:\n";
        in
        pkgs.runCommand "github-prt-triggers"
          {
            nativeBuildInputs = [
              pkgs.yq-go
              pkgs.jq
            ];
          }
          ''
            on=${nixpkgs.lib.escapeShellArg prtTriggersJq}
            # guard <file> <label>: fail unless the trigger set is exactly pull_request_target
            guard() {
              ev=$(yq -o json . "$1" | jq -c "$on")
              if [ "$ev" != '["pull_request_target"]' ]; then
                extra=$(jq -r 'map(select(. != "pull_request_target")) | join(", ")' <<<"$ev")
                echo "$2 triggers on $ev; its Actions policy allows only pull_request_target, so GitHub BLOCKS: ''${extra:-nothing else, but pull_request_target is missing}." >&2
                echo "  Move those triggers to another workflow file, or drop $2 from infra/github/actions-policies.nix." >&2
                return 1
              fi
            }
            if guard ${bad} bad.yml 2>err; then echo "negative control: an extra push trigger passed"; exit 1; fi
            grep -q "BLOCKS: push\." err || { echo "negative control: the error must name push"; cat err; exit 1; }
            n=0
            for pair in ${nixpkgs.lib.escapeShellArgs files}; do
              guard "''${pair%%=*}" "''${pair#*=}"
              n=$((n + 1))
            done
            echo "github-prt-triggers: $n local caller(s) trigger on pull_request_target only" > "$out"
          '';

      # Cloudflare tunnel provisioning apps (terranix -> OpenTofu), exposed as
      # packages too so `nix flake check` builds them and runs the
      # writeShellApplication shellcheck on each wrapper.
      packages = {
        # This stack had no plan app until 2026-09-23, which made CLAUDE.md's
        # "*-plan first" unfollowable for the LARGEST blast radius — the Pi's
        # tunnel. Its apply was the only look you got. The builder already gates
        # every apply-only side effect on `action == "apply"` (the connector-token
        # echo), so plan is the same wrapper with the same guards and no writes.
        cf-tunnel-plan = mkCfTunnelTofu {
          inherit system hostedSites;
          name = "cf-tunnel-plan";
          action = "plan";
        };
        cf-tunnel-apply = mkCfTunnelTofu {
          inherit system hostedSites;
          name = "cf-tunnel-apply";
          action = "apply";
        };
        cf-tunnel-token = mkCfTunnelToken { inherit system hostedSites; };
        # Rotation of the Pi's tunnel token (packages/cf-tunnel-rotate.nix). Its test is
        # checks.<system>.cf-tunnel-rotate (modules/parts/checks.nix).
        cf-tunnel-rotate = pkgs.callPackage ../../packages/cf-tunnel-rotate.nix {
          tokenHelper = config.packages.cf-tunnel-token;
          accountId = cloudflareAccountId;
          sshHost = (import ../_lib/derived-names.nix).raspberrySshHostname domainName;
        };
        cf-zones-apply = mkCfZonesTofu {
          inherit system;
          name = "cf-zones-apply";
          action = "apply";
        };
        # No `cf-zones-destroy`. Tearing down this stack means deleting every DNS
        # record for the zone — mail included — and there is no scenario where
        # that is a thing you reach for as an app. Remove records from
        # infra/cloudflare/kattakath-dns.nix instead and let the drop guard make you confirm.
        cf-zones-plan = mkCfZonesTofu {
          inherit system;
          name = "cf-zones-plan";
          action = "plan";
        };
        # No `cf-access-org-destroy` — but NOT because destroy is dangerous here.
        # It is the opposite, and the distinction is worth getting right because
        # it is the panic button: the provider's Delete is an EMPTY function
        # (resource.go:225-227 @ 5.25.0), and its ModifyPlan says so out loud —
        # "will remove the resource from the Terraform state but will not change
        # it in the API". So `tofu destroy` / `tofu state rm` DETACHES Terraform
        # from the organisation and touches nothing at Cloudflare. That is the
        # right move the moment an apply looks wrong.
        #
        # It gets no app only because it is a one-line recovery in the state dir,
        # not something to make routine. Do not "fix" this comment back into
        # saying destroy is unsafe: an earlier draft claimed exactly that, and it
        # would have cost a reader the safest move available at the worst moment.
        # Same shape, same reason as cf-access-org-import below: an adoption that
        # must happen once, in the stack's own state dir, without the passphrase
        # passing through an interactive shell.
        cf-tunnel-import = mkCfTunnelImport { inherit system hostedSites; };
        cf-access-org-import = mkCfAccessOrgImport { inherit system; };
        cf-access-org-plan = mkCfAccessOrgTofu {
          inherit system;
          name = "cf-access-org-plan";
          action = "plan";
        };
        cf-access-org-apply = mkCfAccessOrgTofu {
          inherit system;
          name = "cf-access-org-apply";
          action = "apply";
        };
        gcp-foundation-plan = mkGcpFoundationTofu {
          inherit system;
          name = "gcp-foundation-plan";
          action = "plan";
        };
        gcp-foundation-apply = mkGcpFoundationTofu {
          inherit system;
          name = "gcp-foundation-apply";
          action = "apply";
        };
        gcp-budget-plan = mkGcpBudgetTofu {
          inherit system;
          name = "gcp-budget-plan";
          action = "plan";
        };
        gcp-budget-apply = mkGcpBudgetTofu {
          inherit system;
          name = "gcp-budget-apply";
          action = "apply";
        };
        cf-mcp-portals-plan = mkCfMcpPortalsTofu {
          inherit system;
          name = "cf-mcp-portals-plan";
          action = "plan";
        };
        cf-mcp-portals-apply = mkCfMcpPortalsTofu {
          inherit system;
          name = "cf-mcp-portals-apply";
          action = "apply";
        };
        cf-gateway-plan = mkCfGatewayTofu {
          inherit system;
          name = "cf-gateway-plan";
          action = "plan";
        };
        cf-gateway-apply = mkCfGatewayTofu {
          inherit system;
          name = "cf-gateway-apply";
          action = "apply";
        };
        cf-ai-search-plan = mkCfAiSearchTofu {
          inherit system;
          name = "cf-ai-search-plan";
          action = "plan";
        };
        cf-ai-search-apply = mkCfAiSearchTofu {
          inherit system;
          name = "cf-ai-search-apply";
          action = "apply";
        };
        # No `hc-checks-destroy`, and no `hc-checks-import`: destroy would silence
        # every dead man's switch at once (remove an entry and let the drop guard make
        # you confirm), and the checks are created by the first apply, not adopted.
        hc-checks-plan = mkHcChecksTofu {
          inherit system;
          name = "hc-checks-plan";
          action = "plan";
        };
        hc-checks-apply = mkHcChecksTofu {
          inherit system;
          name = "hc-checks-apply";
          action = "apply";
        };
        grafana-plan = mkGrafanaTofu {
          inherit system;
          name = "grafana-plan";
          action = "plan";
        };
        grafana-apply = mkGrafanaTofu {
          inherit system;
          name = "grafana-apply";
          action = "apply";
        };
        github-plan = mkGithubTofu {
          inherit system;
          name = "github-plan";
          action = "plan";
        };
        github-apply = mkGithubTofu {
          inherit system;
          name = "github-apply";
          action = "apply";
        };
        # No `gws-chrome-destroy`: a destroy does not uninstall anything (the stack
        # file's trap 2), it only makes state lie.
        gws-chrome-plan = mkGwsChromeTofu {
          inherit system;
          name = "gws-chrome-plan";
          action = "plan";
        };
        gws-chrome-apply = mkGwsChromeTofu {
          inherit system;
          name = "gws-chrome-apply";
          action = "apply";
        };
        # destroy intentionally keeps hostedSites at its [ ] default: rendering
        # "nothing" against non-empty state is exactly what trips the guards
        # above, so tearing down the real stack still needs the explicit
        # CF_TUNNEL_ALLOW_SITE_FREE=1 override. That friction is a "do you really
        # mean to destroy this" gate, independent of whether this repo also holds
        # the real data.
        cf-tunnel-destroy = mkCfTunnelTofu {
          inherit system;
          name = "cf-tunnel-destroy";
          action = "destroy";
        };

        # ADR-012 § 5 step 1: the daily drift check. Its stack list is EVERY package
        # named `*-plan`, read off the merged perSystem set, so a stack added in any
        # module (the grafana one included) is covered with no edit here. Names only
        # are read to build the list (`lazyAttrsOf`), so this does not recurse.
        terranix-drift = (pkgsFor system).callPackage ../../packages/terranix-drift.nix {
          plans = nixpkgs.lib.filterAttrs (n: _: nixpkgs.lib.hasSuffix "-plan" n) config.packages;
          mainRef = "git+https://github.com/${orgName}/${repoName}?ref=main&shallow=1";
          inherit system;
          gcloudScope = import ../_lib/gcloud-scope.nix;
          pingKeyItem = items.healthchecksPingKey;
          stateDirName = stacks.driftStateDirName;
        };
      };

      # `nix run .#cf-tunnel-apply` / `.#cf-tunnel-destroy` — render
      # infra/cloudflare/raspberry-tunnel.nix (terranix) then `tofu init` + apply
      # (destroy). Provisions raspberry's remotely-managed tunnel + ingress +
      # proxied CNAME. The connector token is never printed: cf-tunnel-token writes it to a
      # file for raspberry-provision, and cf-tunnel-rotate rotates it. The token's scopes are
      # enumerated in ONE place — mkCfTunnelTofu's unset-token message above. This
      # comment carried a second, shorter copy ("Account Cloudflare Tunnel:Edit +
      # Zone DNS:Edit") which was already missing four of the six; a pointer cannot
      # rot out of step with the thing it points at.
      #
      # All need a live token in the environment, e.g.
      #   CLOUDFLARE_API_TOKEN=<scoped> nix run .#cf-tunnel-apply
      apps = {
        cf-tunnel-plan = {
          type = "app";
          program = "${config.packages.cf-tunnel-plan}/bin/cf-tunnel-plan";
          meta.description = "Render infra/cloudflare/raspberry-tunnel.nix (terranix) and tofu PLAN raspberry's tunnel + ingress + zone settings — read-only, run it before cf-tunnel-apply (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-tunnel-apply = {
          type = "app";
          program = "${config.packages.cf-tunnel-apply}/bin/cf-tunnel-apply";
          meta.description = "Render infra/cloudflare/raspberry-tunnel.nix (terranix) and tofu apply it; never prints the connector token (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-tunnel-rotate = {
          type = "app";
          program = "${config.packages.cf-tunnel-rotate}/bin/cf-tunnel-rotate";
          meta.description = "Rotate raspberry's tunnel token: the Pi proves and installs the new token in a detached unit armed before the PATCH (hygiene), or PATCH + drop every connection + LAN-only delivery (--compromise); needs CLOUDFLARE_API_TOKEN";
        };
        gcp-foundation-plan = {
          type = "app";
          program = "${config.packages.gcp-foundation-plan}/bin/gcp-foundation-plan";
          meta.description = "Render infra/gcp/foundation.nix (terranix) and tofu PLAN the GCP APIs, automation identity and state bucket — read-only (needs ADC)";
        };
        gcp-foundation-apply = {
          type = "app";
          program = "${config.packages.gcp-foundation-apply}/bin/gcp-foundation-apply";
          meta.description = "tofu apply the GCP foundation — enabled APIs, the impersonated automation service account, and the OpenTofu state bucket (needs ADC)";
        };
        gcp-budget-plan = {
          type = "app";
          program = "${config.packages.gcp-budget-plan}/bin/gcp-budget-plan";
          meta.description = "Render infra/gcp/budget.nix (terranix) and tofu PLAN the GCP spend ALERT — read-only (needs ADC, not an API token)";
        };
        gcp-budget-apply = {
          type = "app";
          program = "${config.packages.gcp-budget-apply}/bin/gcp-budget-apply";
          meta.description = "tofu apply the GCP billing budget — an ALERT at thresholds, NOT a spending cap; Google offers no hard cap (needs ADC)";
        };
        cf-mcp-portals-plan = {
          type = "app";
          program = "${config.packages.cf-mcp-portals-plan}/bin/cf-mcp-portals-plan";
          meta.description = "Render infra/cloudflare/mcp-portals.nix (terranix) and tofu PLAN the Workspace MCP portals, servers and Access apps — read-only (needs ADC, a portal-capable CLOUDFLARE_API_TOKEN and three TF_VARs)";
        };
        cf-mcp-portals-apply = {
          type = "app";
          program = "${config.packages.cf-mcp-portals-apply}/bin/cf-mcp-portals-apply";
          meta.description = "tofu apply the Workspace MCP portals stack — refuses a render that drops an object state holds, an apply against empty state, and -auto-approve";
        };
        cf-gateway-plan = {
          type = "app";
          program = "${config.packages.cf-gateway-plan}/bin/cf-gateway-plan";
          meta.description = "Plan the cf-gateway stack (Gateway policies, posture, notifications)";
        };
        cf-gateway-apply = {
          type = "app";
          program = "${config.packages.cf-gateway-apply}/bin/cf-gateway-apply";
          meta.description = "Apply the cf-gateway stack (Gateway policies, posture, notifications)";
        };
        cf-ai-search-plan = {
          type = "app";
          program = "${config.packages.cf-ai-search-plan}/bin/cf-ai-search-plan";
          meta.description = "Render infra/cloudflare/ai-search.nix (terranix) and tofu PLAN the RAG corpus's AI Search instance — read-only (needs ADC and an AI Search CLOUDFLARE_API_TOKEN)";
        };
        cf-ai-search-apply = {
          type = "app";
          program = "${config.packages.cf-ai-search-apply}/bin/cf-ai-search-apply";
          meta.description = "tofu apply the AI Search stack — refuses a render that drops the instance (every indexed item goes with it), an apply against empty state, and -auto-approve";
        };
        hc-checks-plan = {
          type = "app";
          program = "${config.packages.hc-checks-plan}/bin/hc-checks-plan";
          meta.description = "Render infra/healthchecks/checks.nix (terranix) and tofu PLAN the healthchecks.io dead-man's-switch checks from fleet.heartbeats — read-only, run it before hc-checks-apply (needs HEALTHCHECKSIO_API_KEY)";
        };
        hc-checks-apply = {
          type = "app";
          program = "${config.packages.hc-checks-apply}/bin/hc-checks-apply";
          meta.description = "tofu apply the healthchecks.io checks — refuses a render that drops a check, an apply against empty state, and -auto-approve (needs HEALTHCHECKSIO_API_KEY)";
        };
        grafana-plan = {
          type = "app";
          program = "${config.packages.grafana-plan}/bin/grafana-plan";
          meta.description = "Render infra/grafana/stack.nix (terranix) and tofu PLAN the Grafana Cloud stack (alerting, datasources, dashboard, probe) — read-only, run it before grafana-apply (needs GRAFANA_AUTH + GRAFANA_SM_ACCESS_TOKEN)";
        };
        grafana-apply = {
          type = "app";
          program = "${config.packages.grafana-apply}/bin/grafana-apply";
          meta.description = "tofu apply the Grafana Cloud stack — refuses a render that drops an object state holds, and -auto-approve (needs GRAFANA_AUTH + GRAFANA_SM_ACCESS_TOKEN)";
        };
        github-plan = {
          type = "app";
          program = "${config.packages.github-plan}/bin/github-plan";
          meta.description = "Render infra/github/stack.nix (terranix) and tofu PLAN every public repo's settings, the fleet repos' rulesets (merge queue included) and Actions variables — read-only, run it before github-apply (needs GITHUB_TOKEN + TF_VAR_github_user_token)";
        };
        github-apply = {
          type = "app";
          program = "${config.packages.github-apply}/bin/github-apply";
          meta.description = "tofu apply the GitHub stack — refuses a render that drops an object state holds, an empty state without imports, and -auto-approve (needs GITHUB_TOKEN + TF_VAR_github_user_token)";
        };
        gws-chrome-plan = {
          type = "app";
          program = "${config.packages.gws-chrome-plan}/bin/gws-chrome-plan";
          meta.description = "Render infra/google-workspace/chrome.nix (terranix) and tofu PLAN Chrome's force-installed extensions on the enrolled-browser unit — read-only, run it before gws-chrome-apply (needs GITHUB_TOKEN + ADC)";
        };
        gws-chrome-apply = {
          type = "app";
          program = "${config.packages.gws-chrome-apply}/bin/gws-chrome-apply";
          meta.description = "tofu apply the Chrome browser policy stack — refuses a render that drops a row state holds, an empty state without imports, and -auto-approve (needs GITHUB_TOKEN + ADC)";
        };
        cf-zones-plan = {
          type = "app";
          program = "${config.packages.cf-zones-plan}/bin/cf-zones-plan";
          meta.description = "Render infra/cloudflare/zones.nix (terranix) and tofu PLAN kattakath.com's DNS records — read-only, run it before cf-zones-apply (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-tunnel-import = {
          type = "app";
          program = "${config.packages.cf-tunnel-import}/bin/cf-tunnel-import";
          meta.description = "Import the EXISTING raspberry SSH Access policy into the cf-tunnel state — read-only at Cloudflare, and the mandatory first step after PR #737 declared it; without it cf-tunnel-apply mints a DUPLICATE policy and leaves the Pi's gate pinned to the old one (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-access-org-import = {
          type = "app";
          program = "${config.packages.cf-access-org-import}/bin/cf-access-org-import";
          meta.description = "Import the EXISTING Cloudflare Zero Trust organisation into state — read-only at Cloudflare, and the mandatory first step before any cf-access-org plan or apply (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-access-org-plan = {
          type = "app";
          program = "${config.packages.cf-access-org-plan}/bin/cf-access-org-plan";
          meta.description = "Render infra/cloudflare/access-org.nix (terranix) and tofu PLAN the Access organisation + login-page branding — read-only; it must report NO changes (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-access-org-apply = {
          type = "app";
          program = "${config.packages.cf-access-org-apply}/bin/cf-access-org-apply";
          meta.description = "tofu apply the Access organisation — refuses an un-imported state, an auth_domain change, and any attribute state holds that the render omits (an omission here DELETES it); -auto-approve is rejected (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-zones-apply = {
          type = "app";
          program = "${config.packages.cf-zones-apply}/bin/cf-zones-apply";
          meta.description = "tofu apply kattakath.com's DNS records (mail included) — refuses a shrunken render, an empty state, or any dropped record (needs CLOUDFLARE_API_TOKEN)";
        };
        cf-tunnel-destroy = {
          type = "app";
          program = "${config.packages.cf-tunnel-destroy}/bin/cf-tunnel-destroy";
          meta.description = "tofu destroy the raspberry Cloudflare tunnel/ingress/CNAME (needs CLOUDFLARE_API_TOKEN)";
        };
      };
    };
}

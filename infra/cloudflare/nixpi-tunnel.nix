# infra/cloudflare/nixpi-tunnel.nix — terranix (Nix -> OpenTofu/Terraform JSON)
# module provisioning nixpi's REMOTELY-MANAGED Cloudflare Tunnel itself.
#
# It provisions declaratively (no imperative `curl`):
#   (a) a remotely-managed tunnel named "nixpi"
#       (cloudflare_zero_trust_tunnel_cloudflared, config_src = "cloudflare");
#   (b) the tunnel ingress: the SSH route (nixpi.<domain> -> local sshd), ONE
#       web route per hosted site (<domain> -> local Caddy on :80), and the
#       mandatory catch-all 404;
#   (c) per hosted site: a proxied apex CNAME -> <tunnel-id>.cfargotunnel.com
#       (so the ingress rule is reachable), and — when the site opts into www
#       (`www ? true`, false for a subdomain) — a proxied www CNAME -> apex plus a
#       www->apex 301 edge Single Redirect (cloudflare_ruleset,
#       http_request_dynamic_redirect); PLUS the SSH host's own proxied CNAME;
#   (d) the connector token, surfaced as a SENSITIVE `output` via the
#       cloudflare_zero_trust_tunnel_cloudflared_token data source, so
#       `nix run .#cf-tunnel-apply` prints it for the operator to store in the
#       vault (`nix run .#nixpi-vault-token` -> secrets/cloudflared-token.age) and
#       plant on the FIRMWARE partition — NEVER written to git or the store.
#
# The SITES it serves are single-sourced as `hostedSites` in modules/parts/identity.nix
# ([ { domain; zoneId ? null; root; www ? true; ownTunnel ? false } ]) and threaded
# here via _module.args, so adding a site is ONE list entry — the ingress rule is
# generated for every site EXCEPT those with `ownTunnel = true`; the apex CNAME and
# (when www) the www CNAME + redirect are generated ONLY for sites that set
# `zoneId` (a site whose zone lives in a different Cloudflare account can omit it —
# e.g. to keep that account's zone id out of this public repo — and its DNS +
# redirect are then managed out-of-band, directly in that account). A site whose
# zone lives in a DIFFERENT Cloudflare account from this tunnel MUST also set
# `ownTunnel = true`: a `cfargotunnel.com` CNAME only resolves within the tunnel's
# own account, so it needs its own separate tunnel + connector rather than an ingress
# rule here (none is running today — see hosts/nixpi.nix's single-connector note). hosts/nixpi.nix generates the
# matching Caddy vhost from the same list for EVERY site, needing only domain/root.
# accountId / zoneId (the SSH host's zone) / domainName also come from modules/parts/identity.nix's
# single sources (via _module.args in cfTunnelConfig).
#
# The runtime connector unit (the in-tree `modules/features/cloudflared-connector/`
# capsule, formerly the `nix-cloudflared-connector` flake) is UNTOUCHED: it
# reads the token at /run/cloudflared-token, which local.firmwareProvisioning
# copies off the FAT FIRMWARE partition at boot (host-key-independent, so a fresh
# SD flash does not lock out the tunnel — see hosts/nixpi.nix).
#
# Schemas verified against the current Cloudflare Terraform provider v5 docs
# (cloudflare/terraform-provider-cloudflare, docs/resources + docs/data-sources).
{
  domainName,
  accountId,
  zoneId,
  hostedSites,
  # The canonical Workspace identity (modules/parts/identity.nix's
  # `fleet.googleAccount`), threaded by modules/parts/terranix.nix's `googleAccount` arg under the
  # SAME name it already uses for infra/gcp/foundation.nix — one spelling for one
  # value. It is the notification destination below; never a literal, because a
  # literal address in a public repo is both an identity leak and a second source
  # of truth.
  operatorAccount,
  # The Google Workspace IdP's id (modules/parts/identity.nix `accessOrg.googleIdp`),
  # declared by cf-access-org. Threaded rather than a literal so the two stacks name
  # one object from one place.
  accessIdpId,
  ...
}:
let
  # nixpi is the only tunnelled host: macos is a client only, nixos has no
  # public ingress.
  tunnelName = "nixpi";
  # The SSH ingress host — one spelling shared with deploy-rs and ~/.ssh/config.
  publicHostname = (import ../../modules/_lib/derived-names.nix).nixpiSshHostname domainName;
  # The rename's new name. Access covers it BEFORE any ingress or DNS routes it
  # (rename step 3a), so the edge never serves it ungated.
  renamedHostname = (import ../../modules/_lib/derived-names.nix).raspberrySshHostname domainName;

  tunnelId = "\${cloudflare_zero_trust_tunnel_cloudflared.raspberry.id}";

  # A stable Terraform resource key from a domain: kattakath.com -> kattakath_com.
  siteKey = domain: builtins.replaceStrings [ "." "-" ] [ "_" "_" ] domain;

  # ---- Per-site generation (one entry in modules/parts/identity.nix's hostedSites -> all of this) ----
  # Web ingress rule: <domain> -> the local Caddy on :80. Excludes sites that opt
  # into `ownTunnel = true` — a `cfargotunnel.com` CNAME only resolves within the
  # SAME Cloudflare account as the tunnel (confirmed via Cloudflare's own docs), so
  # a site whose zone lives in a DIFFERENT account (e.g. dontsell.ai, in the
  # separate DontSell account) cannot be routed by this (Personal-account) tunnel
  # at all — it needs its own connector (hosts/nixpi.nix runs exactly one today; see its
  # note on the retired dontsell.ai connector).
  siteIngress = map (s: {
    hostname = s.domain;
    service = "http://localhost:80";
  }) (builtins.filter (s: !(s.ownTunnel or false)) hostedSites);

  # Proxied apex CNAME -> tunnel (makes the ingress rule reachable) + proxied
  # www CNAME -> apex (so the edge redirect below fires). ttl = 1 == automatic
  # (required for proxied records). The www record is emitted only when the site
  # opts into it (`www ? true`) — a SUBDOMAIN site sets `www = false`, since
  # www.<subdomain> is nonsense.
  siteDnsRecords = builtins.listToAttrs (
    builtins.concatMap (
      s:
      if !(s ? zoneId) then
        [ ]
      else
        let
          k = siteKey s.domain;
        in
        [
          {
            name = "${k}_apex";
            value = {
              zone_id = s.zoneId;
              name = s.domain;
              type = "CNAME";
              content = "${tunnelId}.cfargotunnel.com";
              proxied = true;
              ttl = 1;
            };
          }
        ]
        ++ (
          if (s.www or true) then
            [
              {
                name = "${k}_www";
                value = {
                  zone_id = s.zoneId;
                  name = "www.${s.domain}";
                  type = "CNAME";
                  content = s.domain;
                  proxied = true;
                  ttl = 1;
                };
              }
            ]
          else
            [ ]
        )
    ) hostedSites
  );

  # Single Redirect (http_request_dynamic_redirect phase) per site: any request whose
  # Host is www.<domain> gets a permanent 301 to the apex, query string preserved.
  # Executes at Cloudflare's edge BEFORE any origin/tunnel fetch — www is never served
  # directly, so there is deliberately no www ingress rule on the tunnel.
  siteRulesets = builtins.listToAttrs (
    builtins.concatMap (
      s:
      let
        k = siteKey s.domain;
      in
      if !(s ? zoneId) || !(s.www or true) then
        [ ]
      else
        [
          {
            name = "redirect_www_${k}";
            value = {
              zone_id = s.zoneId;
              name = "redirect-www-to-apex-${k}";
              kind = "zone";
              phase = "http_request_dynamic_redirect";
              rules = [
                {
                  ref = "redirect_www_to_apex_${k}";
                  description = "301 www.${s.domain} -> ${s.domain} (canonical host)";
                  expression = ''(http.host eq "www.${s.domain}")'';
                  action = "redirect";
                  enabled = true;
                  action_parameters = {
                    from_value = {
                      status_code = 301;
                      preserve_query_string = true;
                      target_url = {
                        expression = ''concat("https://${s.domain}", http.request.uri.path)'';
                      };
                    };
                  };
                }
              ];
            };
          }
        ]
    ) hostedSites
  );
  # ---- (e) Zone settings: the TLS floor, declared rather than clicked ---------
  # These were applied by hand during the 2026-09-12 audit and existed nowhere in
  # Nix, so nothing reproduced them and they would drift silently. Declared here
  # for every zone THIS module manages — the SSH host's zone plus each hosted
  # site's zone. Zones outside this module (aloshy.ai, etuper.com,
  # dontsell.ai and a client zone) are deliberately NOT covered: they have no
  # terranix module anywhere. dontsell.ai had one in the private flake until
  # 2026-09-14; its apex moved to Vercel out-of-band, the module drifted from
  # live DNS on every record, and it was deleted rather than re-synced.
  #
  # `value` is schema-typed `dynamic`, so a string for the scalar settings and an
  # attrset for security_header — matching exactly what the API returns, so
  # `tofu plan` reads clean rather than fighting the provider.
  # Zone -> a readable Terraform resource key, DEDUPED BY ZONE ID. Two things
  # force this shape: a Terraform resource name may not start with a digit (so a
  # raw zone id is illegal), and a hosted site sitting in the SSH host's own zone
  # would make domain-keying declare that zone's settings twice, with the two
  # resources fighting. NO site does that today — the sole entry, snoringirl.com,
  # has its own zone. The dedupe is DEFENSIVE, kept because re-adding such a site
  # is a one-line change (ismail.kattakath.com was exactly that case until it
  # moved off nixpi 2026-09-16) and the breakage would surface only at plan time.
  zoneKeyPairs = [
    {
      key = siteKey domainName;
      id = zoneId;
    }
  ]
  ++ (map (s: {
    key = siteKey s.domain;
    id = s.zoneId;
  }) (builtins.filter (s: (s.zoneId or null) != null) hostedSites));

  dedupedZones = builtins.foldl' (
    acc: pair: if builtins.any (q: q.id == pair.id) acc then acc else acc ++ [ pair ]
  ) [ ] zoneKeyPairs;

  zoneSettings = {
    # Origin certificates are validated. Safe for every hostname here: the origin
    # is either the tunnel (Cloudflare-issued cert) or a Cloudflare-internal
    # service, never a bare self-signed host.
    ssl = "strict";
    # TLS 1.0/1.1 were accepted until 2026-09-12. Below the modern baseline and
    # every PCI profile since 3.2.1.
    min_tls_version = "1.2";
    # Plaintext HTTP served a real 200 before this.
    always_use_https = "on";
  };

  # HSTS: include_subdomains stays FALSE on purpose. Any subdomain without its own
  # working TLS would be hard-broken by it, and the wildcard cert does not cover
  # two-label names like <x>.ismail.<domain>. Revisit only after auditing every
  # subdomain's certificate coverage.
  hstsValue = {
    strict_transport_security = {
      enabled = true;
      max_age = 15768000;
      include_subdomains = false;
      preload = false;
      nosniff = true;
    };
  };

in
{
  # ---- Provider: API token from the CLOUDFLARE_API_TOKEN env var --------------
  provider.cloudflare = { };

  terraform.required_providers.cloudflare = {
    source = "cloudflare/cloudflare";
    # Exact, from ../provider-pins.nix — a `>= 5.0.0` floor until 2026-11-02.
    version = "= ${(import ../provider-pins.nix).cloudflare}";
  };

  # ---- (a) The remotely-managed tunnel --------------------------------------
  # config_src = "cloudflare" => ingress/config live in the Cloudflare account
  # (declared in (b) below), NOT in an on-origin YAML. No tunnel_secret: that is
  # a locally-managed-only field.
  resource.cloudflare_zero_trust_tunnel_cloudflared.raspberry = {
    account_id = accountId;
    name = tunnelName;
    config_src = "cloudflare";
  };

  # ---- (b) The tunnel ingress ------------------------------------------------
  # SSH to the public hostname, one web route per hosted site (-> local Caddy),
  # and the mandatory trailing catch-all 404.
  resource.cloudflare_zero_trust_tunnel_cloudflared_config.raspberry = {
    account_id = accountId;
    tunnel_id = tunnelId;
    config = {
      ingress = [
        # SSH ingress — nixpi.<domain> -> local sshd. Reached client-side with
        # `cloudflared access ssh --hostname nixpi.<domain>` (keys-only, the operator's
        # static key in modules/nixos/core.nix), behind the `raspberry_ssh` Access app below.
        {
          hostname = publicHostname;
          service = "ssh://localhost:22";
        }
        # The same sshd under the rename's new name (step 3b). Access covered it first
        # (step 3a: the app's second destination).
        {
          hostname = renamedHostname;
          service = "ssh://localhost:22";
        }
      ]
      ++ siteIngress
      ++ [
        # Required catch-all: any unmatched request returns 404.
        { service = "http_status:404"; }
      ];

      # WARP routing is ON in the live account. It MUST be declared here: the
      # provider sends the whole `config` block, so omitting it would silently
      # flip the live tunnel's warp-routing off on the next apply. Private
      # network reachability is gated by the Gateway L4 "Default deny for
      # private traffic" rule, not by this switch.
      warp_routing.enabled = true;
    };
  };

  # ---- (c) DNS: SSH host CNAME + per-site apex/www CNAMEs ---------------------
  # The SSH host's proxied CNAME lives in the primary zone (`zoneId`); the per-site
  # apex/www records live in each site's own zone (s.zoneId), all -> the same tunnel.
  resource.cloudflare_dns_record = {
    nixpi = {
      zone_id = zoneId;
      name = publicHostname;
      type = "CNAME";
      content = "${tunnelId}.cfargotunnel.com";
      proxied = true;
      ttl = 1;
    };
    # The rename's new name: a SECOND record (add-then-remove), never an edit of the
    # one above, so both names resolve through the alias window.
    raspberry = {
      zone_id = zoneId;
      name = renamedHostname;
      type = "CNAME";
      content = "${tunnelId}.cfargotunnel.com";
      proxied = true;
      ttl = 1;
    };
  }
  // siteDnsRecords;

  # ---- (c2) Single Redirects: www.<domain> -> <domain> (301) per site --------
  resource.cloudflare_ruleset = siteRulesets;

  # ---- (e) Zone settings + the Access application, as resources --------------
  resource.cloudflare_zone_setting = builtins.listToAttrs (
    builtins.concatMap (
      zp:
      (builtins.attrValues (
        builtins.mapAttrs (setting: val: {
          name = "${zp.key}_${setting}";
          value = {
            zone_id = zp.id;
            setting_id = setting;
            value = val;
          };
        }) zoneSettings
      ))
      ++ [
        {
          name = "${zp.key}_security_header";
          value = {
            zone_id = zp.id;
            setting_id = "security_header";
            value = hstsValue;
          };
        }
      ]
    ) dedupedZones
    # The PRIMARY zone only: on there since 2026-04-14 (read 2026-11-18) and never
    # declared. Not in `zoneSettings`, which reaches every site zone, where this
    # setting was not read.
    ++ [
      {
        name = "${siteKey domainName}_hotlink_protection";
        value = {
          zone_id = zoneId;
          setting_id = "hotlink_protection";
          value = "on";
        };
      }
    ]
  );

  # The Access application fronting the SSH host. This was hand-created and
  # ALREADY VANISHED ONCE (2026-08-20) — when it does, `cloudflared access ssh`
  # fails with "failed to find token" and BOTH deploy paths die with it, since the
  # only route to this host from off the LAN is the tunnel. Declaring it means a rebuild restores
  # the gate instead of an operator rediscovering it.
  #
  # Enforcement is at the EDGE only: cloudflared proxies raw TCP to localhost:22,
  # so the origin never sees a JWT. That is why modules/nixos/core.nix binds sshd
  # to loopback by default. nixpi's LAN path (modules/nixos/lan-recovery.nix) is the
  # deliberate exception: it reaches sshd WITHOUT this gate.
  #
  # ---- (e2) The ONE policy that gates it, declared HERE as of 2026-10-02 -------
  # It was declared in infra/cloudflare/mcp-public.nix and referenced from here by
  # LITERAL ID, because one tofu stack cannot reference another's resource. That
  # file was deleted 2026-10-02 with the rest of the dead MCP gateway, which left
  # this policy live at Cloudflare and declared nowhere — the Pi's only gate, back
  # to being clicked rather than declared, which is exactly what the 2026-08-20
  # vanishing cost. So it moves into the stack that actually needs it.
  #
  # IT SURVIVED THE TEARDOWN. Measured against the API 2026-10-02, not assumed —
  # `GET /accounts/<accountId>/access/policies/b3bd8c38-…` returned every settable
  # field this resource declares and nothing else:
  #   name "mcp-allow-operator" · decision "allow"
  #   include [ { email_domain = { domain = "kattakath.com" } } ]
  #   exclude [] · require [] · NO session_duration
  #   reusable true · app_count 1 · updated_at 2026-09-22T15:53:39Z
  # and `GET …/access/apps/d1fd740e-…` confirmed nixpi.kattakath.com carries
  # exactly this one policy at precedence 1. The teardown DID destroy the three
  # mcp tier policies and the service-token policy; two reusable policies survive
  # account-wide and this is one of them.
  #
  # THE NAME STILL READS `mcp-allow-operator`, DELIBERATELY. It is an API
  # attribute, so renaming is an in-place update and its own plan line — never
  # bundled into the adoption below, where a diff must mean something went wrong.
  # The Terraform resource name is local to state, so that one describes the job.
  #
  # OMITTED ON PURPOSE, verified against the provider's own schema docs rather
  # than guessed: `reusable` is READ-ONLY (computed), so declaring it is an error,
  # not a tightening. `exclude`, `require` and `session_duration` are Optional and
  # are left out to match what mcp-public.nix declared — the configuration this
  # account has already imported and applied once, which is better evidence than
  # an untested variant of it. Consequence, stated rather than discovered: an
  # omitted Optional whose state holds `[]` can print a `-> null` line. The
  # 2026-09-22 apply recorded exactly that for `session_duration` and called it
  # API noise. Expect up to three such lines; see step 3.
  #
  # ============== ADOPTION IS IMPORT-FIRST. AN APPLY ALONE IS NOT SAFE. =========
  # A bare apply plans `+ create`, mints a SECOND policy, and leaves raspberry_ssh
  # pinned to the old one. No wrapper guard catches it: mkCfTunnelTofu compares
  # state-minus-render and empty-state, and a create is in neither set.
  #
  #   1-2. nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- \
  #          nix run .#cf-tunnel-import
  #      The broad `:api` handle, as cf-tunnel-import's own error says: `:nixpi-tunnel`
  #      was MEASURED 403ing on this policy (2026-10-02) until it gains the Access scope.
  #      One app, not a hand-run `tofu import`: it cd's into the pinned state dir
  #      (`nix-config-cf-tunnel` — do NOT run tofu elsewhere, state has been lost
  #      twice that way) and reconstructs TF_ENCRYPTION from the Keychain itself.
  #      Doing it by hand needs that passphrase in an interactive shell, i.e. in
  #      the operator's history — the one regression every wrapper here avoids.
  #      The import id is `<account_id>/<policy_id>`; the app renders the account
  #      id from `cloudflareAccountId` and carries the policy id as the literal
  #      it has to be (state does not know it yet — that is what an import is for).
  #
  #   3. nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- \
  #        nix run .#cf-tunnel-plan   (same handle, same reason)
  #      ACCEPTABLE: "No changes", or `~ update in-place` on the POLICY ONLY whose
  #        every line is `exclude`/`require`/`session_duration` going `[] -> null`.
  #      STOP on any of these:
  #        `+ create` on the policy        -> the import did not happen; applying
  #                                           mints a duplicate
  #        `-/+ replace` or `- destroy`    -> would DELETE the object raspberry_ssh
  #                                           references and lock the Pi out
  #        any change to `include`         -> the render disagrees with the live
  #                                           rule; who can SSH would change
  #        any change to raspberry_ssh itself  -> expected BEFORE the import (the
  #                                           policy id is then unknown), and a
  #                                           bug AFTER it
  #
  # NOT RUN HERE: a plan needs the Cloudflare token, the GCS backend and the state
  # passphrase, and the operator has not authorised an Access apply. The expected
  # output above is derived from the provider's Optional/Computed split plus this
  # repo's own recorded 2026-09-22 plan — predicted, not measured today. That is
  # the weakest claim on this block; step 3 is where it gets checked.
  resource.cloudflare_zero_trust_access_policy.raspberry_ssh_operator = {
    account_id = accountId;
    # A DOMAIN rule, not a mailbox: every account on the Workspace domain, through
    # the Workspace IdP pinned on the application below. That is what makes
    # offboarding one lever — suspend the Workspace account, no Terraform change
    # (ADR-004 phase 3, applied 2026-09-22). It is also a WIDENING over the
    # original `email = <operator mailbox>` rule: with one human on the domain the
    # admitted set is unchanged, with a second they are in, which is the intent.
    name = "mcp-allow-operator";
    decision = "allow";
    include = [ { email_domain.domain = domainName; } ];
  };

  resource.cloudflare_zero_trust_access_application.raspberry_ssh = {
    account_id = accountId;
    # An Access application is named after what it points at. "nixpi SSH" was prose
    # that duplicated the Type column and had to be kept in sync by hand.
    # The host's primary name since rename step 8; `publicHostname` (nixpi.<domain>)
    # stays a second destination until the aliases retire.
    name = renamedHostname;
    type = "self_hosted";
    domain = renamedHostname;
    # `self_hosted_domains` is DEPRECATED and mutually exclusive with
    # `destinations` — the provider errors with "Attribute self_hosted_domains
    # cannot be specified when destinations is specified". The API returns both
    # (it mirrors one into the other), so read the live object and declare only
    # `destinations`.
    destinations = [
      {
        type = "public";
        uri = publicHostname;
      }
      {
        type = "public";
        uri = renamedHostname;
      }
    ];
    # Google Workspace only. Leaving this empty accepts EVERY configured IdP,
    # including Cloudflare's own dashboard login — a loop where the account that
    # administers Access is also a login to it.
    allowed_idps = [ accessIdpId ];
    session_duration = "1h";
    app_launcher_visible = false;
    auto_redirect_to_identity = false;
    http_only_cookie_attribute = true;
    # Both are `false` live. Declared explicitly rather than omitted: leaving them
    # out makes the provider plan `false -> null`, i.e. hand them back to whatever
    # the API defaults to. Declaring reality keeps the plan genuinely zero-diff.
    enable_binding_cookie = false;
    options_preflight_bypass = false;
    # A RESOURCE REFERENCE, not the literal UUID it was until 2026-10-02. The id
    # only ever had to be hardcoded because the policy lived in a different stack;
    # now that it is declared above, the reference is what keeps the two from
    # drifting. The UUID survives in that block as the `tofu import` target — the
    # one place it is still load-bearing.
    policies = [
      {
        id = "\${cloudflare_zero_trust_access_policy.raspberry_ssh_operator.id}";
        precedence = 1;
      }
    ];
  };

  # ---- (d) Connector token (data source) -------------------------------------
  # The token authenticates the `cloudflared` connector unit. It is a SECRET:
  # surfaced only as a sensitive output so `cf-tunnel-apply` prints it to the
  # operator's terminal for storage in the vault (secrets/cloudflared-token.age)
  # and planting on the FIRMWARE partition. It is NEVER written into git or a store path.
  data.cloudflare_zero_trust_tunnel_cloudflared_token.raspberry = {
    account_id = accountId;
    tunnel_id = tunnelId;
  };

  # ---- (f) Tunnel health notification ----------------------------------------
  # CLOUDFLARE OBSERVES THE TUNNEL, NOT THE PI. That is the entire point. The
  # 2026-09-23 -> 10-01 outage ran EIGHT DAYS while `checks.*.nixpi-security-posture`
  # was green 18/18, because every in-tree check evaluates Nix and none of them can
  # see reachability — the check now says so itself: "THIS CHECK CANNOT TELL YOU THE
  # PI IS UP". This alert fires from the edge, so it survives a dead userspace, a
  # dead uplink and a dead host alike.
  #
  # SCHEMA VERIFIED AGAINST THE PROVIDER, NOT THE DOCS, and that distinction is
  # load-bearing: this stack is on provider v5 and the v4 docs describe an
  # INCOMPATIBLE shape. v4 had `email_integration` as a BLOCK SET and `filters` as a
  # BLOCK LIST; terranix renders a block as a JSON ARRAY, which is the wrong type for
  # both in v5. Confirmed identical at v5.0.0, 5.5.0, 5.8.0 and 5.26.0, so no
  # `tofu init -upgrade` is needed — which matters, because an upgrade would rewrite
  # the lock for the whole stack.
  #   mechanisms        SingleNestedAttribute, REQUIRED      (schema.go:128-131)
  #   mechanisms.email  SetNestedAttribute; `id` IS the address (schema.go:132-143)
  #   filters           SingleNestedAttribute, Optional      (schema.go:178-181)
  #   filters.tunnel_id ListAttribute of String
  #   alert_type enum carries "tunnel_health_event"          (schema.go:116)
  #
  # NO `new_status` FILTER, AND THAT IS DELIBERATE — DO NOT "TIDY IT UP".
  # Two reasons, both measured:
  #   1. v5 gives `filters` NO VALIDATOR (schema.go:297-301 declares only `Optional`
  #      and `ElementType`). A mistyped status is ACCEPTED, applies clean, and then
  #      never matches — an alert that exists, reports configured, and is dead. That
  #      is the exact failure class this change was written to end.
  #   2. The v4 docs compound it: they label `status` "Status to alert on", but
  #      `status` belongs to HEALTH CHECKS. Tunnels use `new_status`. A plan written
  #      against `status` applies cleanly and NEVER FIRES.
  # Omitting the filter alerts on every health transition for this one tunnel, which
  # fails LOUD instead of silent and yields a recovery notice too. One tunnel, so the
  # ceiling is one email per real transition. Narrow it only after reading the live
  # object back from the API.
  #
  # `enabled` is Optional+Computed with a provider default of true
  # (schema.go:419-423), so omitting it would still be true. Declared anyway: "the
  # alert was silently off" is this resource's one catastrophic failure mode, and it
  # should be visible in the file rather than inherited.
  #
  # REJECTED ALTERNATIVE, with the price as the reason: a standalone Cloudflare
  # Health Check probing a Caddy health path would need no credential on the Pi at
  # all — strictly less machinery. It is PAID. Cloudflare's own availability table
  # gives Free **0 checks**, Pro 10. `tunnel_health_event` is included on all Zero
  # Trust plans. Measured 2026-10-02.
  resource.cloudflare_notification_policy.raspberry_tunnel_health = {
    account_id = accountId;
    name = "${tunnelName} tunnel health";
    alert_type = "tunnel_health_event";
    enabled = true;
    description = "nixpi's tunnel is its ONLY remote path in. Observed from Cloudflare's side, so it fires when the Pi cannot.";
    # `id` IS the address for an email mechanism — the provider's own schema wording.
    mechanisms.email = [ { id = operatorAccount; } ];
    # A `${}` REFERENCE, not a literal id. Only this stack can produce the tunnel id,
    # which is the whole argument for the alert living here: a separate stack would
    # need the id as a literal, and this repo already learned where that ends —
    # `mcp_allow_operator` was referenced by one stack and declared by none.
    filters.tunnel_id = [ tunnelId ];
  };

  # ---- Outputs ---------------------------------------------------------------
  output.raspberry_tunnel_id = {
    value = tunnelId;
  };
  # SECRET — printed by cf-tunnel-apply for storage in the vault + FIRMWARE plant.
  # `tofu output -raw raspberry_connector_token` yields the bare token.
  output.raspberry_connector_token = {
    value = "\${data.cloudflare_zero_trust_tunnel_cloudflared_token.raspberry.token}";
    sensitive = true;
  };

  # ---- Key renames (nixpi → raspberry, 2026-12) ------------------------------
  # State-only moves: each object keeps its Cloudflare id, so the plan must show
  # "has moved to" and nothing else. NOT the SSH DNS record: the new hostname is a
  # second record beside the old one (add-then-remove), so `cloudflare_dns_record.nixpi`
  # keeps its key until the old name is retired. Drop these blocks once every state
  # that held the old addresses has been applied past them.
  moved =
    map
      (k: {
        from = "${k.type}.${k.from}";
        to = "${k.type}.${k.to}";
      })
      [
        {
          type = "cloudflare_zero_trust_tunnel_cloudflared";
          from = "nixpi";
          to = "raspberry";
        }
        {
          type = "cloudflare_zero_trust_tunnel_cloudflared_config";
          from = "nixpi";
          to = "raspberry";
        }
        {
          type = "cloudflare_zero_trust_access_policy";
          from = "nixpi_ssh_operator";
          to = "raspberry_ssh_operator";
        }
        {
          type = "cloudflare_zero_trust_access_application";
          from = "nixpi_ssh";
          to = "raspberry_ssh";
        }
        {
          type = "cloudflare_notification_policy";
          from = "nixpi_tunnel_health";
          to = "raspberry_tunnel_health";
        }
      ];
}

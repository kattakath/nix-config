# infra/cloudflare/raspberry-tunnel.nix — terranix (Nix -> OpenTofu/Terraform JSON)
# module provisioning raspberry's REMOTELY-MANAGED Cloudflare Tunnel itself.
#
# It provisions declaratively (no imperative `curl`):
#   (a) a remotely-managed tunnel named "raspberry"
#       (cloudflare_zero_trust_tunnel_cloudflared, config_src = "cloudflare");
#   (b) the tunnel ingress: the SSH route (raspberry.<domain> -> local sshd), ONE
#       web route per hosted site (<domain> -> local Caddy on :80), and the
#       mandatory catch-all 404;
#   (c) per hosted site: a proxied apex CNAME -> <tunnel-id>.cfargotunnel.com
#       (so the ingress rule is reachable), and — when the site opts into www
#       (`www ? true`, false for a subdomain) — a proxied www CNAME -> apex plus a
#       www->apex 301 edge Single Redirect (cloudflare_ruleset,
#       http_request_dynamic_redirect); PLUS the SSH host's own proxied CNAME;
#   (d) the connector token, surfaced as a SENSITIVE `output` via the
#       cloudflare_zero_trust_tunnel_cloudflared_token data source. Its one reader is
#       cf-tunnel-token (modules/parts/terranix.nix), which writes it to a FILE for
#       raspberry-provision to plant on the FIRMWARE partition — never printed, never in
#       git or the store.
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
# rule here (none is running today — see hosts/raspberry.nix's single-connector note). hosts/raspberry.nix generates the
# matching Caddy vhost from the same list for EVERY site, needing only domain/root.
# accountId / zoneId (the SSH host's zone) / domainName also come from modules/parts/identity.nix's
# single sources (via _module.args in cfTunnelConfig).
#
# The runtime connector unit (the in-tree `modules/features/cloudflared-connector/`
# capsule, formerly the `nix-cloudflared-connector` flake) is UNTOUCHED: it
# reads the token at /run/cloudflared-token, which local.firmwareProvisioning
# copies off the FAT FIRMWARE partition at boot (host-key-independent, so a fresh
# SD flash does not lock out the tunnel — see hosts/raspberry.nix).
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
  # raspberry is the only tunnelled host: macos is a client only, nixos has no
  # public ingress.
  tunnelName = "raspberry";
  # The SSH ingress host — one spelling shared with deploy-rs and ~/.ssh/config.
  publicHostname = (import ../../modules/_lib/derived-names.nix).raspberrySshHostname domainName;

  tunnelId = "\${cloudflare_zero_trust_tunnel_cloudflared.raspberry.id}";

  # A stable Terraform resource key from a domain: kattakath.com -> kattakath_com.
  siteKey = domain: builtins.replaceStrings [ "." "-" ] [ "_" "_" ] domain;

  # ---- Per-site generation (one entry in modules/parts/identity.nix's hostedSites -> all of this) ----
  # Web ingress rule: <domain> -> the local Caddy on :80. Excludes sites that opt
  # into `ownTunnel = true` — a `cfargotunnel.com` CNAME only resolves within the
  # SAME Cloudflare account as the tunnel (confirmed via Cloudflare's own docs), so
  # a site whose zone lives in a DIFFERENT account (e.g. dontsell.ai, in the
  # separate DontSell account) cannot be routed by this (Personal-account) tunnel
  # at all — it needs its own connector (hosts/raspberry.nix runs exactly one today; see its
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

  # Per site zone, beside the records above (2026-12-22 hardening). The site zones send
  # no mail and have no MX, so they publish NULL MAIL: SPF `-all`, DMARC reject and an
  # empty DKIM key, which tells receivers to refuse anything forged From the domain (M3AAWG
  # "Protecting Parked Domains"). CAA is the shared set in ./caa.nix. These are records,
  # owned where the zone's other records are, so the one-owner rule holds.
  # The primary zone is excluded: cf-zones owns its records and DNSSEC, so a site inside
  # it must never get a second owner here.
  siteZones = builtins.filter (s: (s.zoneId or null) != null && s.zoneId != zoneId) hostedSites;
  siteHardeningRecords = builtins.listToAttrs (
    builtins.concatMap (
      s:
      let
        k = siteKey s.domain;
        txt = n: name: content: {
          name = "${k}_${n}";
          value = {
            zone_id = s.zoneId;
            inherit name content;
            type = "TXT";
            proxied = false;
            ttl = 1;
          };
        };
      in
      [
        (txt "null_spf" s.domain "\"v=spf1 -all\"")
        (txt "null_dmarc" "_dmarc.${s.domain}" "\"v=DMARC1; p=reject; sp=reject;\"")
        (txt "null_dkim" "*._domainkey.${s.domain}" "\"v=DKIM1; p=\"")
      ]
      ++ map (c: {
        name = "${k}_caa_${c.key}";
        value = {
          zone_id = s.zoneId;
          name = s.domain;
          type = "CAA";
          data = {
            flags = 0;
            inherit (c) tag value;
          };
          proxied = false;
          ttl = 1;
        };
      }) (import ./caa.nix)
    ) siteZones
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
  # moved off the Pi 2026-09-16) and the breakage would surface only at plan time.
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
  # (declared in (b) below), NOT in an on-origin YAML.
  #
  # `tunnel_secret` is NOT declared, and that is what keeps a rotation out of this plan.
  # It is NOT locally-managed-only: a PATCH of it rotates this remotely-managed tunnel
  # (measured 2026-12-10), which is how cf-tunnel-rotate works. In the pinned provider
  # (v5.29.0, internal/services/zero_trust_tunnel_cloudflared) it is Optional + Sensitive,
  # never Computed, tagged `no_refresh` in model.go, and both Read and Update copy the
  # prior state's value back over the API response. So an out-of-band PATCH never reaches
  # state, and with the attribute absent from config (null = null) no plan diffs it.
  # Declaring it would put the secret in state AND make every rotation a drift. What a
  # rotation DOES move is the token data source (d) below; cf-tunnel-token refreshes it.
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
        # SSH ingress — raspberry.<domain> -> local sshd. Reached client-side with
        # `cloudflared access ssh --hostname raspberry.<domain>` (keys-only, the operator's
        # static key in modules/nixos/core.nix), behind the `raspberry_ssh` Access app below.
        # (The old name's rule was retired at rename step 10b.)
        {
          hostname = publicHostname;
          service = "ssh://localhost:22";
        }
      ]
      ++ siteIngress
      ++ [
        # Required catch-all: any unmatched request returns 404.
        { service = "http_status:404"; }
      ];
      # No `warp_routing`: provider v5 has no such attribute (its v4->v5 state migration
      # drops it), so declaring it was a no-op. The API marks it deprecated and read-only,
      # cloudflared ignores it since 2023.10.0, and only a tunnel ROUTE enables private access.
      # This tunnel has none: zero routes, zero Gateway rules (read-only census,
      # 2026-12-09). Least privilege is "no route", not a switch.
    };
  };

  # ---- (c) DNS: SSH host CNAME + per-site apex/www CNAMEs ---------------------
  # The SSH host's proxied CNAME lives in the primary zone (`zoneId`); the per-site
  # apex/www records live in each site's own zone (s.zoneId), all -> the same tunnel.
  resource.cloudflare_dns_record = {
    # The old name's record was retired at rename step 10 (2026-12-03).
    raspberry = {
      zone_id = zoneId;
      name = publicHostname;
      type = "CNAME";
      content = "${tunnelId}.cfargotunnel.com";
      proxied = true;
      ttl = 1;
    };
  }
  // siteDnsRecords
  // siteHardeningRecords;

  # DNSSEC per site zone (2026-12-22 hardening), owned beside the records it signs: the
  # same shape and reason as zones.nix's kattakath.com block. prevent_destroy because a
  # destroy turns signing off while the registrar may still publish the DS record, and
  # every validating resolver would then refuse the zone. The registrar is NOT Cloudflare,
  # so signing is only half of it: the DS record (key tag, algorithm, digest from
  # `GET /zones/<id>/dnssec`) is added at the registrar by hand after the first apply.
  resource.cloudflare_zone_dnssec = builtins.listToAttrs (
    map (s: {
      name = siteKey s.domain;
      value = {
        zone_id = s.zoneId;
        status = "active";
        lifecycle.prevent_destroy = true;
      };
    }) siteZones
  );

  # ---- (c2) Single Redirects: www.<domain> -> <domain> (301) per site --------
  # Plus ONE rate-limit rule on the primary zone (2026-12-22 hardening, operator's pick).
  # The Free plan allows exactly one rule: keyed on colo + IP, a 10 s period and a 10 s
  # block, matched on the path only (developers.cloudflare.com/waf/rate-limiting-rules/,
  # plan table). It guards /mcp, the Workspace MCP portal and the zone's only API. 100
  # requests in 10 s is far above one connector session's burst. Rejected: the Access
  # callback (/cdn-cgi/...), which WAF phases may never see.
  resource.cloudflare_ruleset = siteRulesets // {
    "${siteKey domainName}_ratelimit" = {
      zone_id = zoneId;
      name = "rate limit";
      kind = "zone";
      phase = "http_ratelimit";
      rules = [
        {
          ref = "mcp_portal_burst";
          description = "Block an IP sending over 100 requests in 10 s to /mcp";
          expression = ''(http.request.uri.path eq "/mcp")'';
          action = "block";
          enabled = true;
          ratelimit = {
            characteristics = [
              "cf.colo.id"
              "ip.src"
            ];
            period = 10;
            requests_per_period = 100;
            mitigation_timeout = 10;
          };
        }
      ];
    };
  };

  # ---- (c3) Bot settings per zone (2026-12-22 hardening, operator's picks) ----------
  # Bot Fight Mode runs outside the Ruleset Engine, so NO rule can exempt a hostname
  # (developers.cloudflare.com/bots/get-started/bot-fight-mode/). So it is ON for the
  # static site zones only. It stays OFF on the primary zone, which serves the MCP portal
  # (server-to-server calls from claude.ai) and `cloudflared access` SSH. The API
  # refuses fight_mode without enable_js (code 10400, measured on another zone).
  # AI policy: training crawlers are BLOCKED everywhere. The search and agent policies
  # keep their live values, because "agent" covers Claude-User-style fetchers. The
  # deprecated `ai_bots_protection` is not declared: ai_training, aisearch and ai_user
  # replace it.
  resource.cloudflare_bot_management = builtins.listToAttrs (
    map (
      zp:
      let
        site = zp.id != zoneId;
      in
      {
        name = zp.key;
        value = {
          zone_id = zp.id;
          fight_mode = site;
          enable_js = site;
          ai_training = "block";
          aisearch = "disabled";
          ai_user = "only_on_ad_pages";
          # Live true on both zones (read 2026-12-22); the provider default would turn
          # Cloudflare's managed robots.txt OFF, which publishes the AI policy above.
          is_robots_txt_managed = true;
        };
      }
    ) dedupedZones
  );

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
  # to loopback by default. raspberry's LAN path (modules/nixos/lan-recovery.nix) is the
  # deliberate exception: it reaches sshd WITHOUT this gate.
  #
  # ---- (e2) The ONE policy that gates it, declared HERE since 2026-10-02 -------
  # Its old home, infra/cloudflare/mcp-public.nix, was deleted with the MCP gateway; the live
  # policy survived (measured via the API that day: `b3bd8c38-…`, the Pi's app's only policy
  # at precedence 1), so it moved into the stack that needs it rather than go undeclared.
  # THE NAME STILL READS `mcp-allow-operator`, DELIBERATELY: renaming is an API update and
  # its own plan line, never bundled into the adoption, where a diff must mean trouble.
  # `reusable` is READ-ONLY (computed) so it is not declared; `exclude`, `require` and
  # `session_duration` are omitted to match what was applied before, so up to three
  # `[] -> null` lines are expected API noise.
  #
  # ============== ADOPTION IS IMPORT-FIRST. AN APPLY ALONE IS NOT SAFE. =========
  # A bare apply plans `+ create`, mints a SECOND policy, and leaves raspberry_ssh
  # pinned to the old one; no wrapper guard catches a create. Run `nix run
  # .#cf-tunnel-import` (with the broad `cf:cloudflare.com:api` handle — `:raspberry-tunnel`
  # was MEASURED 403ing on this policy), then `cf-tunnel-plan`. STOP on `+ create` on the
  # policy, `-/+ replace` / `- destroy` (locks the Pi out), any `include` change, or any
  # change to raspberry_ssh after the import. Never a hand-run `tofu import`: that puts the
  # state passphrase in shell history. Procedure: docs/map/infra.md § cf-tunnel-import.
  # The expected plan is PREDICTED (provider schema + the 2026-09-22 plan), not measured.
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
    # An Access application is named after what it points at. "<host> SSH" was prose
    # that duplicated the Type column and had to be kept in sync by hand.
    name = publicHostname;
    type = "self_hosted";
    domain = publicHostname;
    # `self_hosted_domains` is DEPRECATED and mutually exclusive with
    # `destinations` — the provider errors with "Attribute self_hosted_domains
    # cannot be specified when destinations is specified". The API returns both
    # (it mirrors one into the other), so read the live object and declare only
    # `destinations`.
    # (The old name's destination was retired last, at rename step 10c.)
    destinations = [
      {
        type = "public";
        uri = publicHostname;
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
  # The token authenticates the `cloudflared` connector unit. It is a SECRET: surfaced
  # only as a sensitive output, which cf-tunnel-token writes to a file for planting on
  # the FIRMWARE partition. A rotation changes it, and a data source is re-read on every
  # plan, so state keeps the OLD value (and every plan shows "Changes to Outputs") until
  # cf-tunnel-token's targeted refresh; cf-tunnel-rotate runs that as its last step.
  data.cloudflare_zero_trust_tunnel_cloudflared_token.raspberry = {
    account_id = accountId;
    tunnel_id = tunnelId;
  };

  # ---- (f) Tunnel health notification ----------------------------------------
  # CLOUDFLARE OBSERVES THE TUNNEL, NOT THE PI. The 2026-09-23 -> 10-01 outage ran EIGHT
  # DAYS under a green `raspberry-security-posture` check, because no Nix check can see
  # reachability. This alert fires from the edge, surviving a dead userspace, uplink or host.
  #
  # SCHEMA VERIFIED AGAINST THE PROVIDER, NOT THE DOCS: this stack is on provider v5, and
  # the v4 docs' BLOCK shapes render as JSON arrays, the wrong type in v5. Identical at
  # v5.0.0, 5.5.0, 5.8.0 and 5.26.0, so no `tofu init -upgrade` (which rewrites the lock).
  #   mechanisms        SingleNestedAttribute, REQUIRED      (schema.go:128-131)
  #   mechanisms.email  SetNestedAttribute; `id` IS the address (schema.go:132-143)
  #   filters           SingleNestedAttribute, Optional      (schema.go:178-181)
  #   filters.tunnel_id ListAttribute of String
  #   alert_type enum carries "tunnel_health_event"          (schema.go:116)
  #
  # NO `new_status` FILTER, AND THAT IS DELIBERATE — DO NOT "TIDY IT UP".
  #   1. v5 gives `filters` NO VALIDATOR (schema.go:297-301): a mistyped status applies
  #      clean and never matches — an alert that reports configured and is dead.
  #   2. The v4 docs label `status` "Status to alert on", but that is for HEALTH CHECKS;
  #      tunnels use `new_status`. A plan using `status` applies cleanly and NEVER FIRES.
  # Unfiltered, it alerts on every transition of this one tunnel (recovery included) and
  # fails LOUD. Narrow it only after reading the live object back from the API.
  #
  # `enabled` defaults to true (schema.go:419-423) but is declared anyway: "silently off"
  # is this resource's one catastrophic failure mode.
  #
  # REJECTED: a standalone Cloudflare Health Check on a Caddy path (no credential on the Pi)
  # is PAID — Free gets 0 checks (measured 2026-10-02); `tunnel_health_event` is on all
  # Zero Trust plans.
  resource.cloudflare_notification_policy.raspberry_tunnel_health = {
    account_id = accountId;
    name = "${tunnelName} tunnel health";
    alert_type = "tunnel_health_event";
    enabled = true;
    description = "raspberry's tunnel is its ONLY remote path in. Observed from Cloudflare's side, so it fires when the Pi cannot.";
    # `id` IS the address for an email mechanism — the provider's own schema wording.
    mechanisms.email = [ { id = operatorAccount; } ];
    # A `${}` REFERENCE, not a literal id. Only this stack can produce the tunnel id,
    # which is the whole argument for the alert living here: a separate stack would
    # need the id as a literal, and this repo already learned where that ends —
    # `mcp_allow_operator` was referenced by one stack and declared by none.
    filters.tunnel_id = [ tunnelId ];
  };

  # Adopt the per-zone singletons instead of creating them: both already exist live (bot
  # settings at their defaults, DNSSEC disabled). An import makes the plan show the real
  # per-field delta, not a "known after apply" create. Both types import by bare zone id.
  import =
    map (zp: {
      to = "cloudflare_bot_management.${zp.key}";
      inherit (zp) id;
    }) dedupedZones
    ++ map (s: {
      to = "cloudflare_zone_dnssec.${siteKey s.domain}";
      id = s.zoneId;
    }) siteZones;

  # ---- Outputs ---------------------------------------------------------------
  output.raspberry_tunnel_id = {
    value = tunnelId;
  };
  # SECRET — read by cf-tunnel-token (to a file) for the FIRMWARE plant; never printed.
  output.raspberry_connector_token = {
    value = "\${data.cloudflare_zero_trust_tunnel_cloudflared_token.raspberry.token}";
    sensitive = true;
  };
}

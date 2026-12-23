# ---- Zero Trust Gateway, device posture and security notifications (stack cf-gateway) ----
#
# Hardening of the Personal account, 2026-12-22. Its own stack because of blast radius:
# a broken Gateway policy or posture rule must never ride in the same apply as the Access
# organization (cf-access-org), which every Access sign-in depends on. Breaking THIS stack
# loses DNS filtering, posture data and a few alerts, and signs nobody out.
#
# What does NOT live here, so each object has ONE owner:
#   - the WARP device profile (cf-access-org's `device_default_profile`);
#   - the tunnel-health alert (cf-tunnel, which alone can reference the tunnel id).
#
# Census before this stack (read-only API, 2026-12-22): 0 Gateway rules, 0 posture rules,
# one notification policy (tunnel health), activity log unset.
#
# COVERAGE: a Gateway DNS policy sees only queries that REACH Gateway
# (developers.cloudflare.com/cloudflare-one/traffic-controls/dns-policies/). The Mac runs
# WARP in posture-only mode (operator's pick, 2026-12-22), so these policies filter
# nothing yet. They are declared so that choosing a DNS mode later is a one-line change.
{
  accountId,
  operatorAccount,
  domainName,
  accessIdpId,
  zoneId,
  ...
}:
let
  # "Security threats" (parent 21), the FREE class (GET /gateway/categories, 2026-12-22).
  # Left out on purpose:
  #   134 Private IP Address  public names that answer a LAN address (a router UI) break;
  #    68 Anonymizer          the VPN provider's own domains fall in it;
  #   177 Newly Seen Domains  premium class, so the Free plan cannot block it.
  threatCategories = [
    80 # Command and Control & Botnet
    83 # Cryptomining
    117 # Malware
    131 # Phishing
    151 # Spam
    153 # Spyware
    175 # DNS Tunneling
    176 # DGA Domains
    178 # Brand Embedding
    187 # Compromised Domain
    188 # Potentially unwanted software
    191 # Scam
  ];
  set = ids: "{${builtins.concatStringsSep " " (map toString ids)}}";

  email = [ { id = operatorAccount; } ];
in
{
  terraform.required_providers.cloudflare = {
    source = "cloudflare/cloudflare";
    version = "= ${(import ../provider-pins.nix).cloudflare}";
  };

  resource.cloudflare_zero_trust_gateway_policy.block_security_threats = {
    account_id = accountId;
    name = "Block security threats";
    description = "DNS: malware, phishing, C2/botnet and the rest of the free Security threats class.";
    action = "block";
    enabled = true;
    filters = [ "dns" ];
    precedence = 1000;
    traffic = "any(dns.security_category[*] in ${set threatCategories})";
  };

  # Gateway's account settings are ONE object, written whole. Every field the live object
  # holds is declared, so the PUT cannot null one out: the certificate binding (the
  # account's Gateway root CA, active since 2026-09-07) and the block page stay as read.
  # TLS decryption stays OFF by brief. The activity log is the one change.
  resource.cloudflare_zero_trust_gateway_settings.this = {
    account_id = accountId;
    settings = {
      activity_log.enabled = true;
      tls_decrypt.enabled = false;
      certificate.id = "d9f22f3f-44b0-4f49-8038-7d731a126da0";
      # The API stores the disabled block page as empty strings and reads them back as
      # such; a null here re-diffs on every plan (measured after the first apply).
      block_page = {
        enabled = false;
        mode = "";
        footer_text = "";
        header_text = "";
        mailto_address = "";
        mailto_subject = "";
        logo_path = "";
        background_color = "";
        name = "";
        suppress_footer = false;
        target_uri = "";
        include_context = false;
      };
    };
  };

  # Device posture. WARP (posture-only) reports these, and an Access policy can require
  # them later. The OS floor is the CURRENT major (the Mac reads 27.2.1), so a device
  # left a whole major behind fails.
  resource.cloudflare_zero_trust_device_posture_rule = {
    macos_version = {
      account_id = accountId;
      name = "macOS 27 or later";
      type = "os_version";
      match = [ { platform = "mac"; } ];
      # No `operating_system`: `match` names the platform, and the API drops the field on
      # read, so declaring it re-diffs on every plan (measured after the first apply).
      input = {
        operator = ">=";
        version = "27.0.0";
      };
    };
    macos_filevault = {
      account_id = accountId;
      name = "FileVault on";
      type = "disk_encryption";
      match = [ { platform = "mac"; } ];
      input.require_all = true;
    };
  };

  # Notifications, emailed like the tunnel-health alert. Each type comes from
  # GET /alerting/v3/available_alerts on this account (2026-12-22). Without `filters`
  # they cover every zone in the account.
  # Skipped: Advanced DDoS (Enterprise only); expiring Access service tokens (needs a
  # paid Access plan, and not offered to this account).
  resource.cloudflare_notification_policy = {
    ddos_l7 = {
      account_id = accountId;
      name = "HTTP DDoS attack";
      alert_type = "dos_attack_l7";
      enabled = true;
      description = "Fires when Cloudflare mitigates an HTTP DDoS attack on any zone.";
      mechanisms.email = email;
    };
    universal_ssl = {
      account_id = accountId;
      name = "Universal SSL certificate event";
      alert_type = "universal_ssl_event_type";
      enabled = true;
      description = "Edge certificate issuance, renewal or validation failure on any zone.";
      mechanisms.email = email;
    };
    security_insights = {
      account_id = accountId;
      name = "Security Center insight";
      alert_type = "security_insights_alert";
      enabled = true;
      description = "A new Security Center finding on the account.";
      mechanisms.email = email;
    };
  };

  # Device enrollment: WHO may register a WARP client to this org. Without an app of
  # type `warp` the org refuses every registration (read 2026-12-22: none existed, and
  # `warp-cli status` said "Registration Missing"). Same rule as the SSH gate: the
  # Workspace domain, through the pinned Google IdP, so offboarding stays one lever.
  # Its own policy, not a reference to another stack's (ADR-004 §9.10).
  resource.cloudflare_zero_trust_access_policy.warp_enroll = {
    account_id = accountId;
    name = "warp-enroll-workspace-domain";
    decision = "allow";
    include = [ { email_domain.domain = domainName; } ];
  };

  resource.cloudflare_zero_trust_access_application.warp_enroll = {
    account_id = accountId;
    name = "Warp Login App";
    type = "warp";
    allowed_idps = [ accessIdpId ];
    auto_redirect_to_identity = true;
    session_duration = "24h";
    policies = [
      {
        id = "\${cloudflare_zero_trust_access_policy.warp_enroll.id}";
        precedence = 1;
      }
    ];
  };

  # Posture-only mode identifies the device by a client certificate the WARP client
  # generates and installs, and the org issues one only where a zone has provisioning on
  # (developers.cloudflare.com/cloudflare-one/…/modes/device-information-only/ step 1).
  # Off, the client stops at CF_FAILED_TO_SET_MTLS (measured 2026-12-22). The primary
  # zone, where the Access apps live.
  resource.cloudflare_zero_trust_device_default_profile_certificates.primary = {
    zone_id = zoneId;
    enabled = true;
  };

  import = [
    {
      to = "cloudflare_zero_trust_gateway_settings.this";
      id = accountId;
    }
    # No import for the certificates setting: the pinned provider refuses one
    # ("Resource Import Not Implemented"). Its create is a PATCH of a per-zone singleton,
    # so it adopts the live object, which read `enabled: false` on 2026-12-22.
  ];
}

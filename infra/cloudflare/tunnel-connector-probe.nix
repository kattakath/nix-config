# infra/cloudflare/tunnel-connector-probe.nix — the raspberry tunnel's off-device
# rogue-connector detector (A+ step 4, Zero Trust review 2026-12-09). Part of the cf-tunnel
# stack because it watches that stack's tunnel.
#
# WHY A WORKER CRON: Cloudflare has no notification for "a new connector registered", and
# GitHub's scheduler is too unreliable for it (measured 2026-12-09 local, 12-10 UTC: bump-watch's hourly
# cron fired 16 of 168 slots in 7 days, median gap 8.6 h). Workers Free allows 5 cron
# triggers per account (developers.cloudflare.com/workers/platform/limits). Logic and
# alert semantics: ./tunnel-connector-probe.js.
#
# SECRETS NEVER ENTER STATE: CF_TUNNEL_READ_TOKEN (Account > Cloudflare Tunnel > Read)
# and HC_PING_KEY are set out of band as secret_text bindings, and `keep_bindings`
# tells the provider to leave them in place. This module owns the code and the plain
# bindings only.
{ accountId, ... }:
let
  scriptName = "raspberry-tunnel-connector-probe";
in
{
  resource.cloudflare_workers_script.tunnel_connector_probe = {
    account_id = accountId;
    script_name = scriptName;
    # `$${` is Terraform's escape for a literal `${`: without it the JS template literals
    # are parsed as Terraform interpolations ("Extra characters after interpolation").
    content = builtins.replaceStrings [ "\${" ] [ "$\${" ] (
      builtins.readFile ./tunnel-connector-probe.js
    );
    main_module = "worker.js";
    compatibility_date = "2026-12-01";
    keep_bindings = [ "secret_text" ];
    # Workers Logs, so a probe error (logged, never pinged) can be read afterwards.
    # Spelled out in full: with only `enabled`, Cloudflare stores its defaults for the rest
    # and every plan tried to null them (measured 2026-12-10, "1 to change" right after
    # apply). These are exactly the values the API returned.
    observability = {
      enabled = true;
      head_sampling_rate = 1;
      logs = {
        enabled = true;
        head_sampling_rate = 1;
        invocation_logs = true;
        persist = true;
      };
      traces = {
        enabled = false;
        head_sampling_rate = 1;
        persist = true;
      };
    };
    bindings = [
      {
        type = "plain_text";
        name = "ACCOUNT_ID";
        text = accountId;
      }
      {
        type = "plain_text";
        name = "TUNNEL_ID";
        text = "\${cloudflare_zero_trust_tunnel_cloudflared.raspberry.id}";
      }
      {
        # fleet.heartbeats slug (modules/parts/heartbeats.nix); the check's period matches
        # the cron below.
        type = "plain_text";
        name = "HC_SLUG";
        text = "raspberry-tunnel-connectors";
      }
    ];
  };

  resource.cloudflare_workers_cron_trigger.tunnel_connector_probe = {
    account_id = accountId;
    script_name = "\${cloudflare_workers_script.tunnel_connector_probe.script_name}";
    schedules = [ { cron = "*/15 * * * *"; } ];
  };
}

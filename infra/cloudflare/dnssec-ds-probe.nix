# infra/cloudflare/dnssec-ds-probe.nix — the account's DNSSEC DS drift check (stack
# cf-gateway, beside the account's other alerts). Logic and alert semantics:
# ./dnssec-ds-probe.js; its pure parts are unit-tested by checks.<system>.dnssec-ds-probe-test.
#
# WHY: no Terraform provider or documented registrar API manages a DS record at the
# registrar (the community registrar providers stop at A/AAAA/CNAME/MX/NS/SOA/SRV/TXT), so
# the DS can only be WATCHED. Same shape as ./tunnel-connector-probe.nix: a Worker cron
# and a healthchecks.io heartbeat that pages when the Worker stops pinging. Workers Free
# allows 5 cron triggers per account (developers.cloudflare.com/workers/platform/limits).
#
# This Worker and its stack hard-code no zone name: the Worker lists the account's zones at run time.
#
# SECRETS NEVER ENTER STATE: CF_DNS_READ_TOKEN (Zone > Zone > Read, Zone > DNS > Read) and
# HC_PING_KEY are set out of band as secret_text bindings, and `keep_bindings` leaves them
# in place.
{
  accountId,
  heartbeats,
  ...
}:
let
  scriptName = "dnssec-ds-probe";
  # The cron is DERIVED from the registry's period, so the two cannot disagree: whole
  # hours dividing a day become `M */H * * *`.
  hcSlug = "dnssec-ds";
  inherit (heartbeats.${hcSlug}) period;
  everyHours = period / 3600;
  cron =
    assert
      period != null && period == everyHours * 3600 && 24 == (24 / everyHours) * everyHours
      || throw "dnssec-ds-probe: heartbeat ${hcSlug}'s period (${toString period}) must be whole hours dividing a day, to be a `*/H` cron";
    "23 */${toString everyHours} * * *";
in
{
  resource.cloudflare_workers_script.dnssec_ds_probe = {
    account_id = accountId;
    script_name = scriptName;
    # `$${` escapes a literal `${` for Terraform (see tunnel-connector-probe.nix).
    content = builtins.replaceStrings [ "\${" ] [ "$\${" ] (builtins.readFile ./dnssec-ds-probe.js);
    main_module = "worker.js";
    compatibility_date = "2026-12-01";
    keep_bindings = [ "secret_text" ];
    # Spelled out in full, as the API stores it (tunnel-connector-probe.nix § observability).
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
        name = "HC_SLUG";
        text = hcSlug;
      }
    ];
  };

  resource.cloudflare_workers_cron_trigger.dnssec_ds_probe = {
    account_id = accountId;
    script_name = "\${cloudflare_workers_script.dnssec_ds_probe.script_name}";
    schedules = [ { inherit cron; } ];
  };
}

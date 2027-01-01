# ---- The fleet's heartbeat (dead man's switch) REGISTRY ---------------------
#
# ONE place that names every check the fleet expects to hear from. Its readers:
#
#   infra/healthchecks/checks.nix   renders one `healthchecksio_check` per entry
#   modules/nixos/service-heartbeat.nix   asserts, at eval time, that the slug it
#                                         pings exists here (mkNixos threads this
#                                         attrset in as the `heartbeats` specialArg)
#   checks.<system>.heartbeat-workflow-parity   asserts every workflow pinger
#                                         below carries the same slug + cron as here,
#                                         and that each Mac-side pinger names its slug
#
# EVERY ENTRY IS WIRED: each entry's own `WIRED:` comment names its pinger, and
# checks.<system>.heartbeat-workflow-parity gates the in-repo ones (`pingers`,
# `agentPingers`). An entry pinged from ANOTHER repo says so; nothing here can check it.
#
# PURE DATA, NO SECRETS. A slug names a check; it does not authorise a ping. The
# ping KEY (the project secret in `https://hc-ping.com/<ping-key>/<slug>`) is
# planted per host and never appears in this repo — modules/nixos/heartbeat.nix.
#
# The attribute name IS the healthchecks.io slug, URL path segment and resource
# label, so renaming an entry is a destroy+create at the monitor. `?create=1` is
# deliberately NOT used: a typo'd slug would silently mint a stray check.
#
# DECLARED ≠ WIRED: a never-pinged check stays `new` and NEVER alerts
# (healthchecks `Check.get_status`), so the alarm arms when the pinger lands.
#
# Typed here, not in identity.nix: a second declaration of `options.fleet` merges at
# the submodule level, so this file need not touch the identity's owner.
{ lib, ... }:
let
  inherit (lib) types mkOption;

  heartbeatType = types.submodule {
    options = {
      schedule = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "0 14 * * 1";
        description = ''
          Five-field cron expression for a job that runs on a calendar. Set EXACTLY
          ONE of `schedule` and `period` — the provider takes `schedule` and
          `timeout` as alternatives, and infra/healthchecks/checks.nix refuses a
          render that sets both or neither.
        '';
      };
      period = mkOption {
        type = types.nullOr (types.ints.between 60 31536000);
        default = null;
        example = 300;
        description = ''
          Expected seconds between pings, for a job that runs on an interval.
          Rendered as the provider's `timeout`. Bounds are the provider's own
          `IntBetween(60, 31536000)`.
        '';
      };
      timezone = mkOption {
        type = types.str;
        default = "UTC";
        description = "IANA zone the `schedule` is evaluated in. Meaningless with `period`.";
      };
      grace = mkOption {
        type = types.ints.between 60 31536000;
        description = ''
          Seconds the monitor waits AFTER a missed deadline before it alerts. No
          default, on purpose: it is the one number that decides crying-wolf versus
          late news, so every entry must state its reasoning. Rule of thumb used
          here: 3x the interval for a frequent pinger; the worst measured schedule
          delay plus margin for a GitHub cron.
        '';
      };
      tags = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Free-form labels shown in the dashboard.";
      };
      desc = mkOption {
        type = types.str;
        default = "";
        description = "One line saying what silence from this check means.";
      };
      launchdAgent = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "terranix-drift";
        description = ''
          The operator Mac's Home Manager `launchd.agents` attribute whose run pings this
          check, or null for a check pinged from anywhere else. Read by the fleet-gauges
          module (via modules/parts/hosts.nix): launchd-doctor skips a non-zero-exit finding
          for that agent's Label, because the check's `/fail` already alerts on it. NOT
          rendered by infra/healthchecks/checks.nix; it is a fact about the pinger.
        '';
      };
    };
  };
in
{
  options.fleet = lib.mkOption {
    type = types.submodule {
      options = {
        heartbeats = mkOption {
          type = types.attrsOf heartbeatType;
          default = { };
          description = ''
            The heartbeat registry: attribute name = healthchecks.io slug.
            Lowercase letters, digits, `-` and `_` only (the provider's validator).
          '';
        };

        heartbeatChannels = mkOption {
          readOnly = true;
          type = types.listOf types.str;
          default = [ ];
          description = ''
            healthchecks.io integration (channel) UUIDs every check notifies.
            EMPTY BY DEFAULT, and empty means "the project's email integration",
            found at plan time by a guarded `data "healthchecksio_channel"` lookup
            (infra/healthchecks/checks.nix § ALERT CHANNELS) — so this public repo
            carries no per-account UUID. Set it only to OVERRIDE that default (e.g.
            to add ntfy or Telegram); the provider validates the list as UUIDs.
          '';
        };
      };
    };
  };

  config.fleet = {
    heartbeats = {
      # WIRED: the Cloudflare Worker raspberry-tunnel-connector-probe
      # (infra/cloudflare/tunnel-connector-probe.{nix,js}), whose cron is DERIVED from this
      # period. /fail = a second connector on the raspberry tunnel for over 10 min (a cloned
      # SD card). A probe that cannot read the API sends nothing, so it pages as overdue,
      # never as /fail. grace 1800 lets one missed tick pass without
      # paging. A Worker, not a workflow, so heartbeat-workflow-parity has no pinger for it.
      raspberry-tunnel-connectors = {
        period = 900;
        grace = 1800;
        tags = [
          "raspberry"
          "fleet"
          "security"
        ];
        desc = "Rogue-connector detector for the raspberry tunnel. /fail = 2+ connectors for over 10 min (cloned card?). Silence = the Worker cron stopped or the probe cannot read the API.";
      };

      # WIRED: modules/nixos/service-heartbeat.nix on raspberry (under runitor).
      #
      # period 300 = `local.serviceHeartbeat.interval` (5min; the module asserts they match). grace 900 = 3x that,
      # per the interval option's own advice: a single missed ping must not page
      # anyone. Silence means raspberry is not SERVING — see the module header for why
      # absence is the signal.
      raspberry-serving = {
        period = 300;
        grace = 900;
        tags = [
          "raspberry"
          "fleet"
        ];
        desc = "raspberry (the Pi) self-test passes (Caddy answers, rootfs writable, required units active). Silence = not verified healthy.";
      };

      # WIRED: the operator Mac's `nix-jobseek-weekly` agent (modules/home/jobseek-weekly.nix,
      # under runitor) runs agentic-jobseek's weekly-strategy.sh. Success = exit 0; /fail =
      # any other exit (what each code means: that script). A
      # `period` for the same reason as terranix-drift: the agent fires Monday 07:00 LOCAL
      # and launchd runs a missed calendar job on wake. grace 6 h (that repo's ask).
      jobseek-weekly = {
        period = 604800;
        grace = 21600;
        launchdAgent = "jobseek-weekly";
        tags = [
          "jobseek"
          "macos"
          "weekly"
        ];
        desc = "Weekly job-strategy run from the operator Mac. Silence = the agent did not run; /fail = the run exited non-zero.";
      };

      # WIRED: the operator Mac's `nix-jobseek-career-sites` agent
      # (modules/home/jobseek-career-sites.nix, under runitor) runs agentic-jobseek's
      # career-sites-pull.py. Success = exit 0 (saved, already saved, or rehearsed); /fail =
      # any other exit. A `period` for the same reason as jobseek-weekly: Thursday 07:00 LOCAL,
      # and a missed calendar run fires on wake. grace 6 h (that repo's plan, Task 4).
      jobseek-career-sites = {
        period = 604800;
        grace = 21600;
        launchdAgent = "jobseek-career-sites";
        tags = [
          "jobseek"
          "macos"
          "weekly"
        ];
        desc = "Weekly career-site pull from the operator Mac. Silence = the agent did not run; /fail = the pull exited non-zero.";
      };

      # WIRED: the operator Mac's weekly `nix-drive-organize-audit` agent
      # (modules/home/drive-organize-audit.nix, under runitor). Success = the Drive matches
      # its filing map; /fail = any finding, or a reading it cannot trust (CONTROL, a
      # missing rules file or Drive link). A `period` for the same reason as jobseek-weekly:
      # Monday 08:00 LOCAL, and a missed calendar run fires on wake. grace 1 day.
      nix-config-drive-organize-audit = {
        period = 604800;
        grace = 86400;
        launchdAgent = "drive-organize-audit";
        tags = [
          "nix-config"
          "macos"
          "weekly"
        ];
        desc = "Weekly report-only Drive filing audit from the operator Mac. Silence = the agent did not run; /fail = a finding, or the Drive could not be read.";
      };

      # WIRED: the operator Mac's hourly `nix-torrent-policy` agent (modules/features/torrent/server.nix,
      # under runitor). Success = qbit_manage ran to exit 0; /fail = any other exit, a policy
      # refusal (78) included. A `period` = the agent's StartInterval (3600); a run missed while
      # the Mac sleeps is simply the next one (StartInterval does not queue). grace 1 day, the
      # terranix-drift precedent for a Mac that sleeps: an overnight sleep is not an incident, a
      # day of silence is.
      torrent-policy = {
        period = 3600;
        grace = 86400;
        launchdAgent = "torrent-policy";
        tags = [
          "nix-config"
          "macos"
          "hourly"
        ];
        desc = "Hourly torrent-policy (qbit_manage) run from the operator Mac. Silence = the agent did not run; /fail = the run exited non-zero (78 = policy refused) or a library app (Prowlarr, Radarr, Sonarr, Jackett) was unreachable or reported a health error.";
      };

      # WIRED in ANOTHER repo: agentic-jobseek's evidence-discover cloud routine pings
      # it. Monday 14:00 UTC.
      # grace 1 day: a weekly job that is a few hours late is not an incident.
      evidence-discover = {
        schedule = "0 14 * * 1";
        timezone = "UTC";
        grace = 86400;
        tags = [
          "jobseek"
          "weekly"
        ];
        desc = "Weekly career-evidence discovery run. Silence = the run did not complete.";
      };

      # WIRED: kattakath/.github's reusable workflow pings it, via the caller's
      # `heartbeat-slug` input. Cron must
      # equal .github/workflows/update-flake-lock.yml's (`23 4 * * 1`, Monday 04:23
      # UTC) — checks.<system>.heartbeat-workflow-parity asserts it. grace 1 day because that workflow's own header
      # measured GitHub starting :00-adjacent schedules 0.5-6 h late and DROPPING one
      # outright (2026-09-21) — a tighter grace would page on GitHub's queueing.
      nix-config-update-flake-lock = {
        schedule = "23 4 * * 1";
        timezone = "UTC";
        grace = 86400;
        tags = [
          "nix-config"
          "ci"
          "weekly"
        ];
        desc = "Weekly flake.lock update workflow. Silence = the schedule did not fire or the job died.";
      };

      # WIRED: the operator Mac's daily `nix-terranix-drift` agent
      # (modules/home/terranix-drift.nix, under runitor). Success = every terranix stack
      # planned clean; /fail = a stack drifted or could not plan (an auth failure too).
      # A `period`, not a cron: the agent fires at 06:00 LOCAL, and launchd runs a
      # calendar job missed during sleep on wake, so the ping time follows the Mac,
      # not a zone this repo would have to name. grace 1 day: a Mac asleep or away for
      # a day is not drift; two silent days is worth an email.
      nix-config-terranix-drift = {
        period = 86400;
        grace = 86400;
        launchdAgent = "terranix-drift";
        tags = [
          "nix-config"
          "macos"
          "daily"
        ];
        desc = "Daily terranix drift check from the operator Mac. Silence = the agent did not run; /fail = a stack drifted or could not plan.";
      };

      # WIRED: the workflow's "Heartbeat ping" step (scheduled runs only). Cron must
      # equal .github/workflows/gitleaks.yml's (`41 2 * * 0`, Sunday 02:41 UTC) —
      # same parity check. Same 1-day grace and for the same reason.
      nix-config-gitleaks = {
        schedule = "41 2 * * 0";
        timezone = "UTC";
        grace = 86400;
        tags = [
          "nix-config"
          "ci"
          "weekly"
        ];
        desc = "Weekly full-history secret scan. Silence = the schedule did not fire or the job died.";
      };

      # WIRED: .github/workflows/grafana-rollup.yml's "Heartbeat ping" step (scheduled
      # runs only); same parity check. grace 24 h, like the weekly checks: the old 12 h
      # paged on GitHub's queueing, not on a dead job. Scheduled starts ran 9-20 h late
      # (observability study, 2026-12-03), past the 6 h update-flake-lock measured. A
      # DROPPED daily run now pages a day later rather than the same day; that costs
      # nothing, because a missed day is backfilled with the workflow's `date` input.
      # Weakest assumption: lateness stays under 24 h (re-measure with
      # `gh run list --workflow grafana-rollup.yml` if this pages with the cron alive).
      nix-config-grafana-rollup = {
        schedule = "17 6 * * *";
        timezone = "UTC";
        grace = 86400;
        tags = [
          "nix-config"
          "ci"
          "daily"
        ];
        desc = "Daily Grafana KPI rollup into the history Sheet. Silence = the schedule did not fire or the job died.";
      };

      # WIRED: .github/workflows/bump-watch.yml's "Heartbeat ping" step (scheduled runs
      # only); same parity check. It watches the weekly bump PR, so its own silence would
      # hide a stuck bump again. grace 48 h, not the hourly cron's face value: GitHub fired
      # only 9 of ~108 hourly slots between 2026-11-28 and 12-03, and the gaps between
      # scheduled runs GREW to 21.7 h (12-02 00:18 -> 22:00 UTC). The old 6 h grace paged
      # on that throttling with every run green. 48 h is ~2.2x the worst gap measured over
      # only 5 days (the weakest assumption: re-measure if this check pages while
      # `gh run list --workflow bump-watch.yml` shows the cron alive). A dead scheduler
      # still pages within 2 days, inside the 38 h to 6 day spans stuck bumps sat before.
      nix-config-bump-watch = {
        schedule = "41 * * * *";
        timezone = "UTC";
        grace = 172800;
        tags = [
          "nix-config"
          "ci"
          "hourly"
        ];
        desc = "Hourly watcher of the weekly flake.lock bump PR. Silence = the schedule did not fire or the job died.";
      };
    }
    # WIRED in OTHER repos: each repo-kit consumer's update-flake-lock.yml (repo-kit v1.0.0's
    # template) passes `heartbeat-slug: "<repo>-update-flake-lock"` to kattakath/.github's
    # reusable workflow, which pings with `curl -f` once the repo holds HC_PING_KEY, so the
    # check must exist first. Cron = the template's (`23 4 * * 1`), grace 1 day as for
    # nix-config-update-flake-lock above. Another repo's YAML, so heartbeat-workflow-parity
    # cannot read it; repo-kit's repo-shape check owns the caller side.
    //
      lib.genAttrs
        (map (r: "${r}-update-flake-lock") [
          "agentic-ledger"
          "agentic-nomad"
          "apify-structured-data"
          "design-system"
          "free-rag"
          "jsonresume-connect"
          "nix-apify"
          "userscripts"
        ])
        (slug: {
          schedule = "23 4 * * 1";
          timezone = "UTC";
          grace = 86400;
          tags = [
            (lib.removeSuffix "-update-flake-lock" slug)
            "ci"
            "weekly"
          ];
          desc = "Weekly flake.lock update workflow (repo-kit template). Silence = the schedule did not fire or the job died.";
        });
  };
}

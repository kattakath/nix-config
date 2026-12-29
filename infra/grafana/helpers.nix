# The shared builders of the Grafana stack's resources: alert rules (`mkRule`, `ruleNode`),
# the Cloud Monitoring query and panel builders, the Fleet overview panel builders, and the
# values several domains read (raspberry units, the redaction canary). One copy, handed to
# each domain file by resources.nix as `h`; a domain file never imports another.
{
  gcpProjectId,
  publicSiteUrl,
  # config.fleet.heartbeats (modules/parts/heartbeats.nix), for the hc rule's career split.
  heartbeats,
}:
rec {
  # The `area` label's allowed values, in board order (areas.nix has the why).
  areas = import ./areas.nix;
  areaNames = map (a: a.name) areas;
  # The always-firing rule (fleet.nix) the board's counts are guarded by (wallpaper.nix).
  canaryRuleUid = "fleet-wallpaper-canary";
  # A doctor report older than this is stale: twice the weekly cadence ADR-013 § 6 ran the
  # doctors at (docs/doctors-coverage-adr.md), the study's M4. One binding for the
  # Fleet overview's Doctors tile and the doctors rule (fleet.nix), so they cannot disagree.
  doctorStaleDays = 14;
  # fleet-gauges is late past this many hours: the "fleet-gauges stopped reporting" rule's
  # line and the board's Mac-inputs stamp, one binding so they cannot disagree (study D2).
  fleetGaugesStaleHours = 26;
  # The Claude state archive's POOL GUARD, in GiB (the claude-archive-pool rule, fleet.nix).
  # The archive lives in a SHARED storage pool, so it must alert long before it could crowd
  # out the pool's other users. 30 GiB is ~2.5 years of growth at the recovery study's
  # projected rate (§ 3, 2026-12-03). Raise it deliberately, not to silence it.
  claudeArchiveCapGiB = 30;
  # A day's run plus a missed wake: no success for longer than this fires (study § 3).
  claudeArchiveStaleHours = 36;
  # The drive-critical snapshot's POOL GUARD, in GiB (the drive-critical-pool rule). It sits
  # in the iCloud FREE tier beside the phone and WhatsApp backups, which win (cloud-storage
  # plan Step 2). Keep-2 is 2 x ~1.04 GB, and write-then-prune briefly holds 3 (3.1 GB);
  # 3.5 GiB alerts once the set grows past that. Measured fallback: `brctl quota` cannot be
  # read under launchd (BRCloudDocs 141, 2026-12-29), so this is the set's own bytes, not the
  # account's free space (operator's decision).
  driveCriticalCapGiB = 3.5;
  # A copy a month, checked daily: no new copy for longer than this fires (a missed month
  # plus a few days of a Mac that was away).
  driveCriticalStaleDays = 35;
  # Where an alert mail links: Grafana adds a dashboard/panel link to a notification when the
  # rule's annotations carry __dashboardUid__ and __panelId__, which must be set together
  # (grafana/grafana pkg/services/ngalert/models/alert_rule.go DashboardUIDAnnotation,
  # PanelIDAnnotation; provider 4.53.0 docs/resources/rule_group.md). Every rule takes one:
  # mkRule defaults to the Fleet overview's "Firing now", a rule built by hand merges
  # boardLink into its own annotations, and a rule with its own board names it.
  # A panel is named by TITLE, not id: provider 4.53.0 deletes every top-level panel id
  # before it sends a dashboard (resource_dashboard.go NormalizeDashboardConfigJSON, the
  # config_json StateFunc), and Grafana then numbers the panels by place (fleet-overview
  # read 1..32 on 2026-12-03, rows' children after their row). So an id cannot be pinned;
  # resources.nix turns the title into its place, so a reorder re-points every link with it.
  fleetOverviewBoard = {
    uid = "fleet-overview";
    panel = "Firing now";
  };
  boardLink =
    { uid, panel }:
    {
      __dashboardUid__ = uid;
      # Resolved to __panelId__ by resources.nix; never rendered.
      __panelTitle__ = panel;
    };
  # How long a Mac-side rule holds its last sample through a sleep: the same 26 h the other
  # fleet-gauges rules read (`last_over_time(...[26h])`). Shorter, a sleep ends the series,
  # the rule resolves through NoData (mkRule no_data_state = OK) and fires again on wake,
  # mailing a standing fault as new (study D4). Replayed 2026-12-03 over 13 d against
  # GRAFANA_ALERTS: the hc rule 17 -> 12 episodes, Mac disk 7 -> 4; no onset later, no
  # episode added or lost. Its weakest point: a sleep over 26 h still resolves them.
  macHoldHours = 26;
  macHold = "${toString macHoldHours}h";
  # The same hold in a rule's `for`: fleet-gauges-source-errors fires after a source has
  # errored through one whole hold.
  macHoldFor = "${toString macHoldHours}h0m0s";
  # The unpushed-work RPO line, in hours: the same binding unpushed-report's --stale-hours
  # default is filled from (the gauge counts against it; the rule only names it).
  unpushedStaleHours = (import ../../modules/_lib/unpushed-rpo.nix).staleHours;
  # The board's fleet-gauges stamp turns AMBER past this many hours (may be stale, no rule
  # fires); RED is fleetGaugesStaleHours (operator's choice 2026-12-03, study D2).
  fleetGaugesAmberHours = 2;
  # raspberry's redaction canary logs once a day; its two rules read this window, a day
  # plus 2 h of slack for the timer's jitter.
  canaryWindowHours = 26;

  # ---- healthchecks.io heartbeats, split by area ----
  # The career heartbeats are the registry entries tagged `jobseek` (heartbeats.nix), read
  # here rather than listed, so a new jobseek check lands in the career rule by itself. They
  # alert under area=career (career.nix), never under jobs: the board keeps career off by the
  # operator's D3 (areas.nix), and a jobs row would put them back on it (study D1).
  careerHeartbeatSlugs = builtins.filter (s: builtins.elem "jobseek" heartbeats.${s}.tags) (
    builtins.attrNames heartbeats
  );
  # The launchd agents a heartbeat already watches (launchdAgent set in the registry):
  # launchd-doctor skips their non-zero exits for the same reason, so a rule on
  # launchd_unit_last_exit excludes them instead of paging twice.
  heartbeatAgentLabels = map (s: "org[.]nix-community[.]home[.]${heartbeats.${s}.launchdAgent}") (
    builtins.filter (s: (heartbeats.${s}.launchdAgent or null) != null) (builtins.attrNames heartbeats)
  );
  hcOverdue =
    { career }:
    assert careerHeartbeatSlugs != [ ];
    "max by (slug) (last_over_time(hc_check_overdue{slug${if career then "=~" else "!~"}\"${builtins.concatStringsSep "|" careerHeartbeatSlugs}\"}[${macHold}]))";
  # The hc rule's shared body: fleet.nix's fleet-hc-status and career.nix's career-hc-status
  # differ only in the slug selector (and their uid, name, description and labels).
  hcStatusRule =
    { career }:
    {
      summary = "healthchecks.io check {{ $labels.slug }} is down, or never pinged past its first due time";
      expr = hcOverdue { inherit career; };
      op = "gt";
      threshold = 0;
      for = "1h0m0s";
    };

  # The public site's host, from the same hostedSites entry the probe targets.
  publicSiteHost = builtins.head (builtins.match "https://([^/]+)/" publicSiteUrl);
  # The Synthetic Monitoring probes public_site runs from, and their cities for the alert
  # text, side by side so a probe change edits both.
  smProbeIds = [
    3
    44
    45
  ];
  smProbeCities = "Montreal, Calgary, Ohio";
  # The units hosts/raspberry.nix ships; the alert watches the long-running ones only.
  # Imported by relative path, as infra/cloudflare/raspberry-tunnel.nix does derived-names.nix.
  raspberryUnits = (import ../../modules/_lib/raspberry-units.nix).longRunning;
  # The planted line (ADR-013); its values carry no regex metacharacters, so they join as-is.
  canary = import ../../modules/_lib/redaction-canary.nix;
  raspberryUnitRegex = "(${
    builtins.concatStringsSep "|" (
      map (u: builtins.replaceStrings [ ".service" ] [ "" ] u) raspberryUnits
    )
  })\\\\.service";

  # The canary matches with the SAME shapes Alloy's redact stage rewrites, so it can only
  # fire when that stage was not applied. IPv4 is left out: the shapes ADR-011 § 5 names
  # for this canary are MACs and IPv6. Each expr carries its own (?i), hoisted once here.
  leakShapes = builtins.concatStringsSep "|" (
    map (r: builtins.replaceStrings [ "(?i)" ] [ "" ] r.expr) (
      builtins.filter (
        r:
        builtins.elem r.name [
          "mac"
          "ipv6-full"
          "ipv6-compressed"
        ]
      ) (import ../../modules/_lib/log-redactions.nix)
    )
  );

  # ---- Google Maps Platform usage, read on demand from Cloud Monitoring ----
  # Datasource `gcp-monitoring` (stock `stackdriver` plugin) queries the project's Cloud
  # Monitoring with the timeSeriesList builder (the projects.timeSeries.list filter API), so
  # none of this costs a Grafana series. Not PromQL: plugin 12.6.4 panics (nil pointer
  # dereference) on EVERY PromQL query, even `up`, while timeSeriesList over the same data
  # answers (measured 2026-11-08). Every Maps Platform API reports
  # `serviceruntime.googleapis.com/api/request_count` on the `consumed_api` resource; the
  # `*-backend` services are the legacy Maps web services (geocoding-, places-, directions-,
  # distance-matrix-, elevation-, timezone-, maps-, static-maps-backend), the rest are the
  # newer Maps APIs. Windows are FIXED alignment periods: Cloud Monitoring aligns buckets to
  # the END of the range, so one period over an equal range is a rolling window ending now.
  mapsDatasource = "gcp-monitoring";
  # One backslash reaches the filter's monitoring.regex.full_match (RE2).
  mapsServiceRe = builtins.concatStringsSep "|" [
    ".*-backend\\.googleapis\\.com"
    "places\\.googleapis\\.com"
    "routes\\.googleapis\\.com"
    "addressvalidation\\.googleapis\\.com"
    "geolocation\\.googleapis\\.com"
    "roads\\.googleapis\\.com"
  ];
  day = 86400;
  geocodeService = "geocoding-backend.googleapis.com";
  # The plugin's filter list: [ key op value "AND" key op value ... ].
  requestFilter =
    metric: service: extra:
    [
      "metric.type"
      "="
      "serviceruntime.googleapis.com/api/${metric}"
      "AND"
      "resource.type"
      "="
      "consumed_api"
      "AND"
      "resource.label.service"
    ]
    ++ (
      if service == null then
        [
          "=~"
          mapsServiceRe
        ]
      else
        [
          "="
          service
        ]
    )
    ++ extra;
  non2xx = [
    "AND"
    "metric.label.response_code_class"
    "!="
    "2xx"
  ];
  mapsSeries =
    {
      filters,
      period,
      aligner ? "ALIGN_DELTA",
      reducer ? "REDUCE_SUM",
      groupBys ? [ ],
    }:
    {
      queryType = "timeSeriesList";
      timeSeriesList = {
        projectName = gcpProjectId;
        inherit filters groupBys;
        crossSeriesReducer = reducer;
        perSeriesAligner = aligner;
        alignmentPeriod = "+${toString period}s";
      };
    };
  # Request counts per alignment period, over every Maps API (service = null) or one.
  requests =
    {
      period,
      service ? null,
      groupBys ? [ ],
      extra ? [ ],
      aligner ? "ALIGN_DELTA",
    }:
    mapsSeries {
      filters = requestFilter "request_count" service extra;
      inherit period groupBys aligner;
    };
  # quota/limit is written sparsely (measured 2026-11-07), so ALIGN_NEXT_OLDER over a week
  # always finds the latest value.
  geocodeQuota = mapsSeries {
    filters = [
      "metric.type"
      "="
      "serviceruntime.googleapis.com/quota/limit"
      "AND"
      "resource.type"
      "="
      "consumer_quota"
      "AND"
      "resource.label.service"
      "="
      geocodeService
      "AND"
      "metric.label.limit_name"
      "="
      "BillableDefaultPerDayPerProject"
    ];
    period = 7 * day;
    aligner = "ALIGN_NEXT_OLDER";
    reducer = "REDUCE_MAX";
  };
  # Geocoding is an Essentials SKU: 10,000 free calls a month, then 5 USD per 1,000
  # (https://developers.google.com/maps/billing-and-pricing/pricing, since 2025-03-01).
  # The 300/day quota in infra/gcp/foundation.nix keeps a 31-day month at 9,300.
  geocodeFreePerMonth = 10000;
  geocodeUsdPerCall = 0.005;
  # abs() only turns the -0 of `0 * negative` into 0; the product is never below zero.
  geocodeCostExpr =
    ref:
    "abs((${ref} > ${toString geocodeFreePerMonth}) * (${ref} - ${toString geocodeFreePerMonth}) * ${toString geocodeUsdPerCall})";
  # Grafana server-side expressions, shared by the panels and the rules. Reducing an ABSENT
  # series yields nothing, so an expression over it is no data (the rules map that to OK).
  reduceLast = expression: {
    inherit expression;
    reducer = "last";
    settings.mode = "dropNN";
    type = "reduce";
  };
  math = expression: {
    inherit expression;
    type = "math";
  };
  mapsTarget =
    refId: query:
    query
    // {
      datasource = {
        type = "stackdriver";
        uid = mapsDatasource;
      };
      inherit refId;
    };
  exprTarget =
    refId: model:
    model
    // {
      datasource = {
        type = "__expr__";
        uid = "__expr__";
      };
      inherit refId;
    };
  # An intermediate query or expression: computed, not drawn.
  hidden = t: t // { hide = true; };

  mapsPanel =
    {
      title,
      type,
      description,
      gridPos,
      targets,
      unit ? "none",
      thresholds ? null,
      extraDefaults ? { },
      options ? { },
      # A fixed window for a rolling-total panel, independent of the dashboard's range.
      timeFrom ? null,
      hideTimeOverride ? false,
    }:
    (if timeFrom == null then { } else { inherit timeFrom hideTimeOverride; })
    // {
      datasource = {
        type = "stackdriver";
        uid = mapsDatasource;
      };
      inherit
        title
        type
        description
        gridPos
        targets
        options
        ;
      fieldConfig = {
        defaults = {
          inherit unit;
          min = 0;
        }
        // extraDefaults
        // (
          if thresholds == null then
            { }
          else
            {
              color.mode = "thresholds";
              thresholds = {
                mode = "absolute";
                steps = thresholds;
              };
            }
        );
        overrides = [ ];
      };
    };

  # One extra rule data node for mkRule's extraData: a datasource query (pass its uid and
  # its lookback in seconds) or, by default, a server-side expression.
  ruleNode =
    {
      refId,
      model,
      datasource ? "__expr__",
      rangeSeconds ? 0,
    }:
    {
      datasource_uid = datasource;
      model = builtins.toJSON (model // { inherit refId; });
      ref_id = refId;
      relative_time_range = [
        {
          from = rangeSeconds;
          to = 0;
        }
      ];
    }
    // (if model ? queryType then { query_type = model.queryType; } else { });

  # ---- Fleet overview dashboard: one screen over series that already arrive ----
  # Hand-written because its top row is this fleet's own gauges (packages/fleet-gauges.py),
  # which no catalogue board knows. The grafana.com catalogue does carry boards for otelcol
  # hostmetrics and for Claude Code; this one takes two panels from each subject, not a copy.
  fleetProm = {
    type = "prometheus";
    uid = "grafanacloud-prom";
  };
  # The Mac's Data volume: APFS volumes share one container, so its free space is the
  # container's. Same 10% line as fleet-doctor's FD-E-disk-free. `window`: the chart reads
  # 1h, so a sleep shows as a gap; the rule reads macHold, so a sleep does not resolve it.
  macDiskFreePct =
    window:
    let
      sel =
        state:
        ''system_filesystem_usage_bytes{service_name="macos-host",mountpoint="/System/Volumes/Data",state${state}}'';
    in
    "100 * sum(last_over_time(${sel ''="free"''}[${window}])) / sum(last_over_time(${sel ''=~"free|used"''}[${window}]))";
  # A backlog number: shown, never judged. No thresholds and a fixed text colour, so a
  # count that only a doctor run or a triage pass can lower never paints the board red
  # (the 2026-12-03 observability study's M1: red that never clears teaches blindness).
  # Its rule was deleted on purpose; the number lives here and nowhere alerts on it.
  backlogStat =
    {
      title,
      expr,
      x,
      y,
      w ? 4,
      h ? 4,
      description ? null,
    }:
    {
      datasource = fleetProm;
      inherit title;
      fieldConfig = {
        defaults.color = {
          mode = "fixed";
          fixedColor = "text";
        };
        overrides = [ ];
      };
      gridPos = {
        inherit
          h
          w
          x
          y
          ;
      };
      options = {
        colorMode = "none";
        graphMode = "none";
        reduceOptions = {
          calcs = [ "lastNotNull" ];
          fields = "";
          values = false;
        };
      };
      targets = [
        {
          datasource = fleetProm;
          inherit expr;
          instant = true;
          refId = "A";
        }
      ];
      type = "stat";
    }
    // (if description == null then { } else { inherit description; });
  fleetSeries =
    {
      title,
      expr,
      legend,
      x,
      y,
      w ? 12,
      unit ? "short",
      description ? null,
    }:
    {
      datasource = fleetProm;
      inherit title;
      fieldConfig = {
        defaults = { inherit unit; };
        overrides = [ ];
      };
      gridPos = {
        h = 8;
        inherit w x y;
      };
      options.legend = {
        displayMode = "list";
        placement = "bottom";
      };
      targets = [
        {
          datasource = fleetProm;
          inherit expr;
          legendFormat = legend;
          refId = "A";
        }
      ];
      type = "timeseries";
    }
    // (if description == null then { } else { inherit description; });

  # One Grafana-managed rule in the generated rules' exact shape (query A, threshold C),
  # so a new rule is its distinct fields only. Explicit uids keep the plan free of churn.
  mkRule =
    {
      uid,
      name,
      summary,
      description,
      expr ? null,
      op,
      threshold,
      for,
      labels,
      rangeSeconds ? 86400,
      datasource ? "grafanacloud-prom",
      repeat ? "1d",
      # The query model; a non-Prometheus datasource passes its own shape here.
      # Loki ignores `instant` and answers a range series, which alerting refuses ("only
      # reduced data can be alerted on"): its switch is queryType (measured 2026-11-18,
      # 1561 points against 1). That error kept one canary rule firing for two weeks.
      model ?
        if datasource == "grafanacloud-logs" then
          {
            inherit expr;
            queryType = "instant";
          }
        else
          {
            inherit expr;
            instant = true;
          },
      # Insert a reduce node B (last value) between A and the threshold. Needed by a
      # datasource whose backend only answers range queries: the stackdriver plugin calls
      # query_range alone, and Grafana refuses to alert on a series that is not reduced.
      reduce ? false,
      # More nodes after A (and B), built with ruleNode: a second query, its reduce, the
      # math that combines them. thresholdOn names the node C tests.
      extraData ? [ ],
      thresholdOn ? if reduce then "B" else "A",
      # Mute timing names (grafana_mute_timing) applied to this rule's notifications. The
      # rule still evaluates and still fires (and so still reaches GRAFANA_ALERTS); only the
      # e-mail is held. The wallpaper canary uses core.nix's always-on timing.
      muteTimings ? [ ],
      # The board and panel the alert mail links to (boardLink); null for no link.
      board ? fleetOverviewBoard,
    }:
    # The default model with no expr would render `"expr": null` and evaluate nothing.
    assert (model.expr or "") != null;
    {
      annotations = {
        inherit description summary;
      }
      // (if board == null then { } else boardLink board);
      condition = "C";
      data = [
        {
          datasource_uid = datasource;
          model = builtins.toJSON (model // { refId = "A"; });
          # Grafana copies the model's queryType onto the query; undeclared, every plan
          # shows `query_type = "promQL" -> null` (measured 2026-11-07). null = unset.
          query_type = model.queryType or null;
          ref_id = "A";
          relative_time_range = [
            {
              from = rangeSeconds;
              to = 0;
            }
          ];
        }
      ]
      ++ builtins.filter (_: reduce) [
        {
          datasource_uid = "__expr__";
          model = builtins.toJSON {
            expression = "A";
            reducer = "last";
            refId = "B";
            settings.mode = "dropNN";
            type = "reduce";
          };
          ref_id = "B";
          relative_time_range = [
            {
              from = 0;
              to = 0;
            }
          ];
        }
      ]
      ++ extraData
      ++ [
        {
          datasource_uid = "__expr__";
          model = builtins.toJSON {
            conditions = [
              {
                evaluator = {
                  params = [ threshold ];
                  type = op;
                };
              }
            ];
            expression = thresholdOn;
            refId = "C";
            type = "threshold";
          };
          ref_id = "C";
          relative_time_range = [
            {
              from = 0;
              to = 0;
            }
          ];
        }
      ];
      exec_err_state = "Alerting";
      inherit
        for
        labels
        name
        uid
        ;
      is_paused = false;
      missing_series_evals_to_resolve = 0;
      no_data_state = "OK";
      notification_settings = [
        {
          active_timings = [ ];
          contact_point = "operator-email";
          group_by = [ ];
          mute_timings = muteTimings;
          repeat_interval = repeat;
        }
      ];
    };
}

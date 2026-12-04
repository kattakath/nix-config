# The Fleet overview board's top block: the page he opens from an alert mail (the
# fleet-overview interactive study, 2026-12-03, Q1 option 1 "lean interactive"). It returns
# a panel LIST that fleet.nix puts above its two collapsed rows, plus `height`, the grid
# rows it takes. Layout (24 columns):
#   y 0  | NEW verdict (16)                 | KNOWN (8)          | h4
#   y 4  | Firing now table (12)            | 9 area tiles, 3x3  | h9
#   y 13 | Mac inputs (8) | Stacks drifted (8) | raspberry (8)   | h3
#
# Every count reads GRAFANA_ALERTS, the series Grafana Cloud writes for each alert instance
# with its rule's labels, so no panel copies a rule's threshold: the rules decide red, the
# board only counts. Three rules of construction:
#   - Off-board areas (areas.nix `onBoard = false`: career, canary) are excluded from every
#     query, so a screen share never shows them. The career rules still e-mail.
#   - Every count is canary-guarded: `(count(X) or vector(0)) and on() <canary firing>`.
#     Canary present: 0 means quiet. Canary absent: empty, and the panel reads NO SIGNAL.
#   - NEW vs KNOWN is firing time, not a list anyone curates: KNOWN = firing now AND firing
#     in >= 20 of the last 24 h (240 of the 288 five-minute steps of a subquery); NEW = the
#     rest, so a flapper stays NEW. GRAFANA_ALERTS is written every minute (60 samples per
#     firing hour, measured 2026-12-03), and the fixed-step subquery makes the count
#     independent of that interval. A single `offset 24h` point was rejected in the study:
#     it classifies a flapper by luck.
# Tiles come from areas.nix in its order. An area no rule carries (`ruleIndex`, read off
# the merged rule groups by resources.nix) renders as a TEXT panel with no query, so it
# can never read "ok": a count over an empty set is 0, which would look green.
# No panel sets an id: the provider strips them and Grafana numbers panels by place. Alert
# mails link to "Firing now" by title (helpers.nix boardLink), resolved in resources.nix.
{
  h,
  ruleIndex,
}:
let
  inherit (h)
    fleetProm
    areas
    canaryRuleUid
    doctorStaleDays
    fleetGaugesStaleHours
    fleetGaugesAmberHours
    macHold
    ;
  ruleAreas = map (r: r.area) ruleIndex;
  onBoard = builtins.filter (a: a.onBoard or true) areas;
  offBoardNames = map (a: a.name) (builtins.filter (a: !(a.onBoard or true)) areas);
  offBoardRe = builtins.concatStringsSep "|" offBoardNames;
  # The off-board rules by uid, not area: GRAFANA_ALERTS rows from before the area label
  # (2026-12-03) carry none, and the history below reaches 24 h back.
  offBoardUidRe = builtins.concatStringsSep "|" (
    map (r: r.uid) (builtins.filter (r: builtins.elem r.area offBoardNames) ruleIndex)
  );

  firing = ''GRAFANA_ALERTS{alertstate="firing", area!~"${offBoardRe}"}'';
  # KNOWN keys on the rule and instance, never on `area`: a relabel re-keys the series, and
  # a count per full label set restarted every instance at NEW for ~20 h (study D3; K1 in
  # the data notes, tested 2026-12-03: 1 KNOWN where the per-labelset count read 0).
  # `sum without (area)` joins the series from before and after an area change.
  known = ''sum without (area) (count_over_time(GRAFANA_ALERTS{alertstate="firing", grafana_rule_uid!~"${offBoardUidRe}"}[24h:5m])) >= 240'';
  newAlerts = "${firing} unless ignoring(area) (${known})";
  knownAlerts = "${firing} and ignoring(area) (${known})";
  canary = ''GRAFANA_ALERTS{alertstate="firing", grafana_rule_uid="${canaryRuleUid}"}'';
  guardedCount = sel: "(count(${sel}) or vector(0)) and on() ${canary}";
  noSignal = "NO SIGNAL: the alert feed is silent (canary missing)";
  # The labels that tell one instance of a rule from another: every `by (...)` the rendered
  # rules group on, plus the labels the live feed carried over 14 d (measured 2026-12-03).
  # Joined into one `subject` column, so the row says WHICH check, repo or unit is red.
  # Not `instance` itself as the target: the egress rule groups by it.
  identityLabels = [
    "slug"
    "source"
    "section"
    "repo"
    "workflow"
    "owner"
    "instance"
    "name"
    "release"
    "kind"
    "doctor"
  ];

  verdictH = 4;
  tileW = 4;
  tileH = 3;
  tileRows = (builtins.length onBoard + 2) / 3;
  stripY = verdictH + tileRows * tileH;
  stripH = 3;

  target = refId: expr: {
    datasource = fleetProm;
    inherit expr refId;
    instant = true;
  };
  grid = x: y: w: h': {
    inherit x y w;
    h = h';
  };
  reduceLast = {
    calcs = [ "lastNotNull" ];
    fields = "";
    values = false;
  };
  zeroText = text: {
    type = "value";
    options."0" = {
      inherit text;
      index = 0;
    };
  };
  # Quiet at 0, red with a word from 1: never colour alone.
  loud = [
    {
      color = "text";
      value = null;
    }
    {
      color = "red";
      value = 1;
    }
  ];
  staleSteps = after: [
    {
      color = "text";
      value = null;
    }
    {
      color = "red";
      value = after;
    }
  ];
  # Amber from `warn` (a heads-up, no rule behind it), red from `after` (where a rule fires).
  staleStepsWarn = warn: after: [
    {
      color = "text";
      value = null;
    }
    {
      color = "orange";
      value = warn;
    }
    {
      color = "red";
      value = after;
    }
  ];
  staleText = after: {
    type = "range";
    options = {
      from = after;
      to = null;
      result = {
        text = "STALE !";
        index = 0;
      };
    };
  };
  # A second value on a stat: an age in seconds beside the count, named, red with STALE
  # past `after`. Overrides by query, so the count keeps its own colours and mappings.
  ageOverride = name: after: {
    matcher = {
      id = "byFrameRefID";
      options = "B";
    };
    properties = [
      {
        id = "displayName";
        value = name;
      }
      {
        id = "unit";
        value = "s";
      }
      {
        id = "noValue";
        value = "no sample";
      }
      {
        id = "color";
        value.mode = "thresholds";
      }
      {
        id = "thresholds";
        value = {
          mode = "absolute";
          steps = staleSteps after;
        };
      }
      {
        id = "mappings";
        value = [ (staleText after) ];
      }
    ];
  };
  # ageOverride with an amber step at `warn` before the red one.
  ageOverrideWarn =
    name: warn: after:
    let
      base = ageOverride name after;
    in
    base
    // {
      properties = map (
        p:
        if p.id == "thresholds" then
          p
          // {
            value = p.value // {
              steps = staleStepsWarn warn after;
            };
          }
        else
          p
      ) base.properties;
    };
  stat =
    {
      title,
      expr,
      gridPos,
      description,
      unit ? "none",
      steps ? null,
      mappings ? [ ],
      noValue ? noSignal,
      links ? [ ],
      extraTargets ? [ ],
      overrides ? [ ],
    }:
    {
      datasource = fleetProm;
      inherit title description gridPos;
      fieldConfig = {
        defaults = {
          inherit
            unit
            mappings
            noValue
            links
            ;
          decimals = 0;
          color =
            if steps == null then
              {
                mode = "fixed";
                fixedColor = "text";
              }
            else
              { mode = "thresholds"; };
        }
        // (
          if steps == null then
            { }
          else
            {
              thresholds = {
                mode = "absolute";
                inherit steps;
              };
            }
        );
        inherit overrides;
      };
      options = {
        colorMode = if steps == null && overrides == [ ] then "none" else "background";
        graphMode = "none";
        justifyMode = "center";
        textMode = if extraTargets == [ ] then "value" else "value_and_name";
        reduceOptions = reduceLast;
      };
      targets = [ (target "A" expr) ] ++ extraTargets;
      type = "stat";
    };

  # ---- A: the verdict band ----
  verdict = [
    (stat {
      title = "NEW: needs a look";
      description = "Alert instances firing now that were NOT firing for 20 of the last 24 h. Career and the canary are left out. NO SIGNAL means the alert feed itself is silent.";
      expr = guardedCount newAlerts;
      gridPos = grid 0 0 16 verdictH;
      unit = "suffix: NEW !";
      steps = loud;
      mappings = [ (zeroText "all quiet: 0 new") ];
    })
    (stat {
      title = "KNOWN (firing 20 h+ of the last 24 h)";
      description = "Long-standing alert instances: still firing, still e-mailing on their own repeat interval, shown dim here. Silence one in Grafana to stop its e-mail.";
      expr = guardedCount knownAlerts;
      gridPos = grid 16 0 8 verdictH;
      unit = "suffix: known";
      mappings = [ (zeroText "0 known") ];
    })
  ];

  # ---- B: Firing now, NEW and KNOWN rows; a row opens its rule ----
  # Every alert mail links here (helpers.nix mkRule __panelId__). KNOWN rows stay, so the
  # 1-day repeat mail of a standing fault lands on its row and not on an empty table.
  # The columns are an allow-list (filterFieldsByName), so a new rule label never widens
  # the table; grafana_rule_uid is in it but hidden, because the row link reads it.
  identityArgs = builtins.concatStringsSep ", " (map (l: ''"${l}"'') identityLabels);
  # label_join leaves a space per absent label; the outer label_replace trims the ends.
  firingRows = ''label_replace(label_join((label_replace(${newAlerts}, "status", "NEW", "", "") or label_replace(${knownAlerts}, "status", "known", "", "")) and on() ${canary}, "subject", " ", ${identityArgs}), "subject", "$1", "subject", " *(.*?) *")'';
  byName = name: properties: {
    matcher = {
      id = "byName";
      options = name;
    };
    inherit properties;
  };
  firingNow = {
    datasource = fleetProm;
    title = "Firing now";
    description = "One row per alert instance firing now, NEW first. Empty also when the feed is silent: the verdict above says which. Click a row for its rule.";
    gridPos = grid 0 verdictH 12 (tileRows * tileH);
    fieldConfig = {
      defaults = {
        noValue = "nothing firing";
        # `$$`: OpenTofu would read `${...}` in the rendered JSON as its own interpolation.
        links = [
          {
            title = "Open the rule";
            url = "/alerting/grafana/$${__data.fields.grafana_rule_uid}/view";
          }
        ];
      };
      overrides = [
        (byName "grafana_rule_uid" [
          {
            id = "custom.hideFrom.viz";
            value = true;
          }
        ])
        (byName "status" [
          {
            id = "custom.width";
            value = 70;
          }
        ])
        (byName "area" [
          {
            id = "custom.width";
            value = 110;
          }
        ])
        (byName "subject" [
          {
            id = "displayName";
            value = "instance";
          }
          {
            id = "custom.minWidth";
            value = 180;
          }
          {
            id = "custom.wrapText";
            value = true;
          }
        ])
        (byName "alertname" [
          {
            id = "displayName";
            value = "alert";
          }
          {
            id = "custom.wrapText";
            value = true;
          }
        ])
      ];
    };
    options = {
      showHeader = true;
      cellHeight = "sm";
      sortBy = [
        {
          displayName = "status";
          desc = false;
        }
      ];
    };
    targets = [ (target "A" firingRows // { format = "table"; }) ];
    transformations = [
      {
        id = "filterFieldsByName";
        options.include.names = [
          "status"
          "alertname"
          "subject"
          "area"
          "grafana_rule_uid"
        ];
      }
      {
        id = "organize";
        options.indexByName = {
          status = 0;
          alertname = 1;
          subject = 2;
          area = 3;
          grafana_rule_uid = 4;
        };
      }
    ];
    type = "table";
  };

  # ---- C: one tile per on-board area, three per row; a tile opens its firing rules ----
  # The Doctors tile also shows the oldest report's age: the doctors run on demand, so the
  # age is the reminder, and its red line is the doctors rule's own (doctorStaleDays).
  tileAge.doctors = {
    extraTargets = [
      (target "B" "time() - min(last_over_time(doctor_report_timestamp_seconds[30d]))")
    ];
    # Name A too: in value_and_name mode a label-less series would otherwise show its query.
    overrides = [
      (ageOverride "last run" (doctorStaleDays * 86400))
      {
        matcher = {
          id = "byFrameRefID";
          options = "A";
        };
        properties = [
          {
            id = "displayName";
            value = "firing";
          }
        ];
      }
    ];
  };
  tile =
    i: a:
    let
      pos = grid (12 + tileW * (i - 3 * (i / 3))) (verdictH + tileH * (i / 3)) tileW tileH;
    in
    if builtins.elem a.name ruleAreas then
      stat (
        {
          inherit (a) title;
          description =
            "Alert instances firing now with area=${a.name}, KNOWN and NEW together. Click for the firing rules."
            + (if a ? note then " Blind spot: ${a.note}." else "");
          expr = guardedCount ''GRAFANA_ALERTS{alertstate="firing", area="${a.name}"}'';
          gridPos = pos;
          unit = "suffix: firing !";
          steps = loud;
          mappings = [ (zeroText (if a ? note then "ok · ${a.note}" else "ok")) ];
          links = [
            {
              title = "${a.title}: firing rules";
              url = "/alerting/list?search=label:area%3D${a.name}%20state:firing";
            }
          ];
        }
        // (tileAge.${a.name} or { })
      )
    else
      {
        inherit (a) title;
        description = "No alert rule carries area=${a.name}, so nothing here can turn red. This is a coverage gap, not an all-clear.";
        gridPos = pos;
        options = {
          mode = "markdown";
          content = "**? no coverage**\n\nno rule watches this area";
        };
        type = "text";
      };
  tiles = builtins.genList (i: tile i (builtins.elemAt onBoard i)) (builtins.length onBoard);

  # ---- D: freshness and deploy. How old the inputs behind the tiles are ----
  # Six areas read fleet-gauges (hourly, Mac awake only) through [macHold], so a sleeping Mac
  # leaves their tiles showing old values as current: ONE stamp covers them. AMBER at
  # fleetGaugesAmberHours
  # (the tiles may be stale; no rule fires), RED at the line of the "fleet-gauges stopped
  # reporting" rule (fleetGaugesStaleHours), so the stamp is never red without an alert
  # (a 2 h RED tile was red 6.7 % of a week with no rule firing: study X6, D2; operator's
  # choice 2026-12-03, both bound in helpers.nix).
  driftStaleAfter = 48 * 3600;
  strip = [
    (stat {
      title = "Mac inputs (fleet-gauges)";
      description = "When fleet-gauges last pushed: the hourly Mac-side source of the Jobs, CI, Egress, Secrets and Exposure tiles. They hold their last value through a sleep: amber past ${toString fleetGaugesAmberHours} h (may be stale), STALE at ${toString fleetGaugesStaleHours} h, where its rule fires.";
      expr = "max(last_over_time(fleet_gauges_last_run_timestamp_seconds[3d])) * 1000";
      gridPos = grid 0 stripY 8 stripH;
      unit = "dateTimeAsLocalNoDateIfToday";
      noValue = "NO SIGNAL: no push in 3 d";
      extraTargets = [
        (target "B" "time() - max(last_over_time(fleet_gauges_last_run_timestamp_seconds[3d]))")
      ];
      overrides = [
        (ageOverrideWarn "age" (fleetGaugesAmberHours * 3600) (fleetGaugesStaleHours * 3600))
        {
          matcher = {
            id = "byFrameRefID";
            options = "A";
          };
          properties = [
            {
              id = "displayName";
              value = "as of";
            }
          ];
        }
      ];
    })
    # Count AND age in one panel: `or vector(0)` would read 0 over a dead drift job, so the
    # count is shown only while the last run is under 48 h old, and reads STALE otherwise.
    (stat {
      title = "Stacks drifted";
      description = "terranix stacks that drifted (1) or could not plan (2), from the daily drift check via fleet-gauges (so up to an hour behind the run). Empty past 48 h without a run.";
      expr = "(count(max by (stack) (last_over_time(terranix_drift_status[${macHold}])) > 0) or vector(0)) and on() ((time() - max(last_over_time(terranix_drift_last_run_timestamp_seconds[3d]))) < ${toString driftStaleAfter})";
      gridPos = grid 8 stripY 8 stripH;
      steps = loud;
      mappings = [ (zeroText "clean") ];
      noValue = "STALE: no drift run in 48 h";
      extraTargets = [
        (target "B" "time() - max(last_over_time(terranix_drift_last_run_timestamp_seconds[3d]))")
      ];
      overrides = [
        (ageOverride "last run" driftStaleAfter)
        {
          matcher = {
            id = "byFrameRefID";
            options = "A";
          };
          properties = [
            {
              id = "displayName";
              value = "drifted";
            }
          ];
        }
      ];
    })
    (stat {
      title = "raspberry: last metric";
      description = "Age of the Pi's newest node_uname_info sample (Alloy). STALE past 15 min; NO SIGNAL once it is over 5 min old and drops out of the instant query.";
      expr = ''time() - max(timestamp(node_uname_info{instance="raspberry"}))'';
      gridPos = grid 16 stripY 8 stripH;
      unit = "s";
      noValue = "NO SIGNAL: no sample";
      steps = staleSteps 900;
      mappings = [ (staleText 900) ];
    })
  ];
in
{
  panels = verdict ++ [ firingNow ] ++ tiles ++ strip;
  height = stripY + stripH;
}

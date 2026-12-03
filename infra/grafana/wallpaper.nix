# The Fleet overview board's top block: the "wallpaper" read at a glance (observability
# study 2026-12-03, M3 and § 6). It returns a panel LIST that fleet.nix puts above the
# existing charts, plus `height`, the grid rows it takes.
#
# Every count reads GRAFANA_ALERTS, the series Grafana Cloud writes for each alert instance
# with its rule's labels, so no panel copies a rule's threshold: the rules decide red, the
# board only counts. Three rules of construction:
#   - Off-board areas (areas.nix `onBoard = false`: career, canary) are excluded from every
#     query, so a screen share never shows them. The career rule still e-mails.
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

  # ---- Fit: the block fills the Mac's screen in kiosk; the Details row is its last strip ----
  # The screen is the built-in display, 3024x1964 px at @2x = 1512x982 CSS px (= pt).
  # A Grafana grid row is 30 px plus an 8 px gap, so a block of N rows is 38N - 8 px.
  # Measured 2026-12-03 with the stack's renderer at 1512x945, kiosk + hideTimePicker: the
  # grid starts at y = 18 and the 15-row block ended at 580 (18 + 38*15 - 8); the page frame
  # ends at ~910 and a "Powered by Grafana" strip takes the last ~35 px. Usable: 945 - 18
  # - 35 - 8 (bottom gap) = 884 px -> N = floor((884 + 8) / 38) = 23 rows (866 px).
  # 945 is the height below the 37 pt menu bar; at the full 982 px the same 23 rows still
  # fit. The collapsed Details row starts at 18 + 38 * 23 = 892 px, so its one-line header
  # shows under the data-age row and its charts stay folded; 24 rows would hide it but clip
  # the data-age row at 945. Split 4 (verdict) + 15 (NEW table | 3 rows of 5-row
  # tiles) + 4 (data age) = 23. No pinned font size: stat values auto-size to the panel,
  # so the taller panels are the larger text, and a pinned size would clip the long
  # mapped texts (NO SIGNAL, the Exposure note).
  verdictH = 4;
  ageH = 4;

  target = expr: {
    datasource = fleetProm;
    inherit expr;
    instant = true;
    refId = "A";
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
    }:
    {
      datasource = fleetProm;
      inherit title description gridPos;
      fieldConfig = {
        defaults = {
          inherit unit mappings noValue;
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
        overrides = [ ];
      };
      options = {
        colorMode = if steps == null then "none" else "background";
        graphMode = "none";
        justifyMode = "center";
        textMode = "value";
        reduceOptions = reduceLast;
      };
      targets = [ (target expr) ];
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

  # ---- B: the NEW list ----
  newList = {
    datasource = fleetProm;
    title = "NEW alerts";
    description = "One row per NEW instance. Empty also when the feed is silent: the verdict above says which.";
    gridPos = grid 0 verdictH 12 (tileRows * tileH);
    fieldConfig = {
      defaults.noValue = "nothing new";
      overrides = [ ];
    };
    options = {
      showHeader = true;
      cellHeight = "lg";
    };
    targets = [
      (
        target "${newAlerts} and on() ${canary}"
        // {
          format = "table";
        }
      )
    ];
    transformations = [
      {
        id = "organize";
        options = {
          excludeByName = {
            Time = true;
            Value = true;
            __name__ = true;
            alertstate = true;
            grafana_alertstate = true;
            grafana_folder = true;
            grafana_rule_uid = true;
            domain = true;
          };
          indexByName = {
            area = 0;
            alertname = 1;
            severity = 2;
          };
          renameByName.alertname = "alert";
        };
      }
    ];
    type = "table";
  };

  # ---- C: one tile per on-board area, three per row ----
  tileW = 4;
  tileH = 5;
  tile =
    i: a:
    let
      pos = grid (12 + tileW * (i - 3 * (i / 3))) (verdictH + tileH * (i / 3)) tileW tileH;
    in
    if builtins.elem a.name ruleAreas then
      stat {
        inherit (a) title;
        description =
          "Alert instances firing now with area=${a.name}, KNOWN and NEW together."
          + (if a ? note then " Blind spot: ${a.note}." else "");
        expr = guardedCount ''GRAFANA_ALERTS{alertstate="firing", area="${a.name}"}'';
        gridPos = pos;
        unit = "suffix: firing !";
        steps = loud;
        mappings = [ (zeroText (if a ? note then "ok · ${a.note}" else "ok")) ];
      }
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
  tileRows = (builtins.length onBoard + 2) / 3;

  # ---- D: data age. Freshness of the producers the rules read; no rule copies it ----
  ageY = verdictH + tileRows * tileH;
  age =
    {
      title,
      expr,
      staleAfter,
      x,
      description,
    }:
    stat {
      inherit title expr description;
      gridPos = grid x ageY 6 ageH;
      unit = "s";
      noValue = "NO SIGNAL: no sample";
      steps = [
        {
          color = "text";
          value = null;
        }
        {
          color = "red";
          value = staleAfter;
        }
      ];
      mappings = [
        {
          type = "range";
          options = {
            from = staleAfter;
            to = null;
            result = {
              text = "STALE !";
              index = 0;
            };
          };
        }
      ];
    };
  ages = [
    (age {
      title = "fleet-gauges: last push";
      description = "Hourly while the Mac is awake. STALE past 2 h. last_over_time over 3 d, because an hourly gauge drops out of an instant query after 5 min.";
      expr = "time() - max(last_over_time(fleet_gauges_last_run_timestamp_seconds[3d]))";
      staleAfter = 2 * 3600;
      x = 0;
    })
    (age {
      title = "terranix drift: last run";
      description = "The daily drift check. STALE past 48 h.";
      expr = "time() - max(last_over_time(terranix_drift_last_run_timestamp_seconds[3d]))";
      staleAfter = 48 * 3600;
      x = 6;
    })
    (age {
      title = "Doctor reports: oldest";
      description = "The oldest of the latest /hygiene and /fleet-doctor reports. STALE past ${toString doctorStaleDays} d, the line the doctors rule fires on.";
      expr = "time() - min(last_over_time(doctor_report_timestamp_seconds[30d]))";
      staleAfter = doctorStaleDays * 86400;
      x = 12;
    })
    (age {
      title = "raspberry: last metric";
      description = "Age of the Pi's newest node_uname_info sample (Alloy). STALE past 15 min; NO SIGNAL once it is over 5 min old and drops out of the instant query.";
      expr = ''time() - max(timestamp(node_uname_info{instance="raspberry"}))'';
      staleAfter = 900;
      x = 18;
    })
  ];
in
{
  panels = verdict ++ [ newList ] ++ tiles ++ ages;
  height = ageY + ageH;
}

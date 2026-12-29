# The fleet's own board and rule groups: the Fleet overview dashboard, the fleet-health
# group (gauges, CI, credentials, the Mac) and the free-tier group. The add-on's panels
# and rule are appended from addon.nix.
{
  h,
  addon,
  # Every rule's uid and area, across all domain files (resources.nix), for the board.
  ruleIndex,
}:
let
  inherit (h)
    publicSiteHost
    smProbeCities
    macDiskFreePct
    backlogStat
    fleetSeries
    mkRule
    ;
  # Appended LAST to fleet-health: the provider diffs `rule` blocks by position, so an
  # append plans as pure adds where an insert re-plans every later rule.
  wgEgressRules = [
    # wg-egress (ADR-023): the render-at-start launcher (packages/wg-egress-run.nix)
    # writes a non-secret status line per consumer, and fleet-gauges turns it into
    # wg_render_failed / wg_stale_generation (packages/fleet-gauges.py wg_points). The
    # labels are the consumer name only, never a server, host or exit IP. A missing or
    # unparseable always-on status is fleet_gauges_source_errors{source="wg-egress:…"}
    # and the source-errors rule, never a quiet 0 here. Both stay empty (NoData = OK)
    # until the first roster consumer lands.
    (mkRule {
      uid = "fleet-egress-render-failed";
      name = "wg-egress render failed";
      summary = "The wg-egress consumer {{ $labels.consumer }} failed its last render-at-start";
      description = "From wg_render_failed (fleet-gauges, hourly). The failure class is the first field of ~/.local/state/wg-egress/status/<consumer>; launchctl print gui/$UID shows the agent's last exit (78). Never open the render or log directories: they are denied to agents.";
      expr = "max by (consumer) (last_over_time(wg_render_failed[${h.macHold}]))";
      op = "gt";
      threshold = 0;
      # Two hourly samples (as fleet-launchd-doctor): with last_over_time one sample
      # holds for an hour, so a 1 h `for` would fire on one bad start that launchd's
      # retry (ThrottleInterval 30 s) already fixed.
      for = "2h0m0s";
      labels = {
        area = "egress-vpn";
        domain = "infra";
        host = "macos";
        severity = "warning";
      };
    })
    # A 1 means the running render read an agenix generation that is no longer current.
    # agenix moves the link at every boot and on any secret's change, so it is also a 1
    # after an unrelated rotation until the consumer restarts: info, weekly mail, 6 h.
    (mkRule {
      uid = "fleet-egress-stale-generation";
      name = "wg-egress consumer on an old agenix generation";
      summary = "The wg-egress consumer {{ $labels.consumer }} still runs a render from an earlier agenix generation";
      description = "From wg_stale_generation (fleet-gauges, hourly). Restart that consumer's wireproxy agent (launchctl kickstart -k on its label from launchctl print gui/$UID) so it re-renders from the current secrets.";
      expr = "max by (consumer) (last_over_time(wg_stale_generation[${h.macHold}]))";
      op = "gt";
      threshold = 0;
      for = "6h0m0s";
      labels = {
        area = "egress-vpn";
        domain = "infra";
        host = "macos";
        severity = "info";
      };
      repeat = "1w";
    })
    # agenix's own health: its daemon's last exit (launchd-doctor's units, re-sent by
    # fleet-gauges as launchd_unit_last_exit) and whether its secrets link resolves
    # (agenix_link_present). Each side is reduced to one unlabelled 0/1 with its own
    # `or vector(0)`, so one absent series cannot empty the sum. abs(): a signal exit
    # is negative. Rejected: one rule per signal (the same fault would mail twice).
    # for = 2h: fleet-gauges pushes hourly, so a single transient sample (a gauge run while
    # activation moves the link) must not fire; two samples must agree.
    (mkRule {
      uid = "fleet-agenix-failed";
      name = "agenix failed on the Mac";
      summary = "agenix on the Mac: the decrypt daemon exited non-zero or the secrets link does not resolve";
      description = "From launchd_unit_last_exit{label=\"org.nixos.activate-agenix\"} and agenix_link_present (fleet-gauges, hourly). Read launchctl print system/org.nixos.activate-agenix and re-run activate. Every agenix consumer (wg-egress, the GitLab runner) starts without its secrets until it is fixed.";
      expr = ''(max(abs(last_over_time(launchd_unit_last_exit{label="org.nixos.activate-agenix"}[${h.macHold}]))) > bool 0 or vector(0)) + (max(1 - last_over_time(agenix_link_present[${h.macHold}])) or vector(0))'';
      op = "gt";
      threshold = 0;
      for = "2h0m0s";
      labels = {
        area = "secrets-expiry";
        domain = "infra";
        host = "macos";
        severity = "warning";
      };
    })
    # wg-lease turned a caller away (exit 75: no slot, or its pair busy, within -w). The
    # REJECTION rate, never saturation: every slot held is normal use (plan §4, review
    # R14). wg_lease_rejections_total only grows (one line per exit 75), so increase()
    # returns to 0 once a hold-window passes with none; over the 26 h hold a night's sleep
    # keeps the onset rather than resolving and re-firing on wake. A window with one sample
    # is no data (NoData = OK), never a false fire.
    (mkRule {
      uid = "fleet-egress-lease-rejected";
      name = "wg-lease rejected a caller";
      summary = "wg-lease turned away on-demand egress requests in the last ${h.macHold} ({{ $values.A }}, increase): no slot or pair lock was free";
      description = "From wg_lease_rejections_total (fleet-gauges, hourly; one line per exit 75 in ~/.local/state/wg-egress/rejections). Run wg-lease status: a slot held far longer than its job is a stuck lease (its wireproxy pid is in the line). If callers keep queueing, raise their -w or free a session (an always-on consumer to on-demand); never lower reserve or headroom without a dated source.";
      expr = "max(increase(wg_lease_rejections_total[${h.macHold}]))";
      op = "gt";
      threshold = 0;
      for = "0s";
      labels = {
        area = "egress-vpn";
        domain = "infra";
        host = "macos";
        severity = "info";
      };
      repeat = "1w";
    })
    # Any Home Manager agent whose last run failed: the watcher for the agents no
    # heartbeat covers (the healthchecks free plan has 20 checks; heartbeats keep the
    # "did not run" signal for the jobs that matter most). Same source as the agenix rule
    # above; by (label) makes each failing agent its own alert instance, named. Heartbeat
    # agents (h.heartbeatAgentLabels) are excluded: their heartbeat already pages. Overlaps
    # fleet-launchd-doctor's count, as the agenix rule does; this one names the agent.
    # Rejected: one hc check per agent (16 unwatched agents, 2 free checks).
    (mkRule {
      uid = "fleet-home-agent-failed";
      name = "A Home Manager agent failed on the Mac";
      summary = "{{ $labels.label }} last exited non-zero";
      description = "From launchd_unit_last_exit for org.nix-community.home.* agents with no heartbeat (fleet-gauges, hourly). Run launchd-doctor, then read the agent's log under ~/Library/Logs.";
      expr = ''count by (label) (abs(last_over_time(launchd_unit_last_exit{label=~"org[.]nix-community[.]home[.].*", label!~"${builtins.concatStringsSep "|" h.heartbeatAgentLabels}"}[${h.macHold}])) > 0) or vector(0)'';
      op = "gt";
      threshold = 0;
      for = "2h0m0s";
      labels = {
        area = "jobs";
        domain = "infra";
        host = "macos";
        severity = "warning";
      };
    })
  ];
  # Appended after wgEgressRules, so the plan stays a pure add (the provider diffs `rule`
  # blocks by position). fleet-gauges' brew and activate sources (packages/fleet-gauges.py).
  macGaugeRules = [
    # A declared Homebrew name that brew no longer knows (deleted or renamed upstream): the
    # next `brew bundle` at activation fails on it. Persistent until the config changes,
    # so two hourly samples must agree before it fires.
    (mkRule {
      uid = "fleet-brew-declared-missing";
      name = "A declared Homebrew formula or cask no longer exists";
      summary = "{{ $values.A }} declared Homebrew name(s) are unknown to brew (deleted or renamed upstream)";
      description = "From brew_declared_missing{kind} (fleet-gauges, hourly). The names are in ~/Library/Logs/fleet-gauges.log; fix homebrew.brews / homebrew.casks, then activate.";
      expr = "sum(last_over_time(brew_declared_missing[${h.macHold}])) or vector(0)";
      op = "gt";
      threshold = 0;
      for = "2h0m0s";
      labels = {
        area = "fleet-hosts";
        domain = "infra";
        host = "macos";
        severity = "warning";
      };
    })
    # FD-F as an alert: the running system is not what the main checkout evaluates to.
    # Normal for a while after a landing (activate is run by hand), so it waits a day and
    # only informs.
    (mkRule {
      uid = "fleet-macos-unactivated";
      name = "macos runs an older generation than its main checkout";
      summary = "/run/current-system differs from the main checkout's evaluated toplevel for over a day";
      description = "From macos_generation_unactivated (fleet-gauges, hourly: activate --json's runningMatchesFlake). Run activate. It compares the main checkout as it sits, so fast-forward it to origin/main first.";
      expr = "max(last_over_time(macos_generation_unactivated[${h.macHold}])) or vector(0)";
      op = "gt";
      threshold = 0;
      for = "24h0m0s";
      labels = {
        area = "fleet-hosts";
        domain = "infra";
        host = "macos";
        severity = "info";
      };
    })
  ];
  # The top block (wallpaper.nix), then two collapsed rows, so the answer is the first
  # screen and the rest is one click away. A collapsed row holds its children in its own
  # `panels`; they are laid out from y = 0 here and shifted below their row.
  wallpaper = import ./wallpaper.nix { inherit h ruleIndex; };
  row =
    {
      title,
      y,
      children,
    }:
    {
      type = "row";
      inherit title;
      collapsed = true;
      gridPos = {
        h = 1;
        w = 24;
        x = 0;
        inherit y;
      };
      panels = map (
        p:
        p
        // {
          gridPos = p.gridPos // {
            y = p.gridPos.y + y + 1;
          };
        }
      ) children;
    };
  # Numbers no rule fires on (their rules were deleted 2026-12-03: they fired for weeks and
  # never cleared), shown neutral. A count a rule already fires on is NOT repeated here:
  # its area tile counts it and links to it (study § 7, R4).
  backlog = row {
    title = "Backlog (no rule fires)";
    y = wallpaper.height;
    children = [
      (backlogStat {
        title = "Doctor findings (backlog)";
        description = "From the latest published /hygiene and /fleet-doctor runs; it changes only when a doctor runs. A backlog, not an alert: no rule fires on it.";
        expr = "sum(max by (doctor) (last_over_time(doctor_findings[${h.macHold}]))) or vector(0)";
        x = 0;
        y = 0;
        w = 6;
        h = 8;
      })
      (fleetSeries {
        title = "Open security alerts (backlog)";
        description = "Open code-scanning, Dependabot and secret-scanning alerts across public non-fork repos (fleet-gauges, hourly). A backlog, not an alert: no rule fires on it. Triage at github.com/<owner>/<repo>/security.";
        expr = "sum by (owner, kind) (last_over_time(github_security_open_alerts[${h.macHold}]))";
        legend = "{{owner}} {{kind}}";
        x = 6;
        y = 0;
        w = 18;
      })
    ];
  };
  charts = row {
    title = "Charts";
    y = wallpaper.height + 1;
    children = [
      (fleetSeries {
        title = "Mac: free space on the Data volume";
        description = "The alert line is 10%. A gap is the Mac asleep.";
        expr = macDiskFreePct "1h";
        legend = "free";
        unit = "percent";
        x = 0;
        y = 0;
      })
      (fleetSeries {
        title = "raspberry: SoC temperature";
        expr = ''max(node_thermal_zone_temp{instance="raspberry"})'';
        legend = "SoC";
        unit = "celsius";
        x = 12;
        y = 0;
      })
    ]
    ++ map (
      p:
      p
      // {
        gridPos = p.gridPos // {
          y = 8;
        };
      }
    ) addon.panels;
  };
  panels = wallpaper.panels ++ [
    backlog
    charts
  ];
in
{
  grafana_dashboard = {
    # One page over what already arrives: the counts are the alert rules' own selectors on
    # GRAFANA_ALERTS, so the board and the alerts cannot disagree; every tile and row links
    # to its rules, and every rule's mail links back here (mkRule __dashboardUid__).
    fleet_overview = {
      config_json = builtins.toJSON {
        editable = true;
        graphTooltip = 1;
        links = [ ];
        inherit panels;
        # A page he opens, not a wall display: its inputs are hourly or server-side and the
        # push channel is e-mail, so 5m loses nothing a 1m refresh would show (study X4).
        refresh = "5m";
        schemaVersion = 42;
        tags = [ "fleet" ];
        templating.list = [ ];
        # 7 d spans a weekend and half the 14 d metrics retention; only the charts read it,
        # the top block is instant queries (study X5).
        time = {
          from = "now-7d";
          to = "now";
        };
        timezone = "browser";
        title = "Fleet overview";
        uid = "fleet-overview";
      };
      folder = "fleet";
      message = null;
      overwrite = null;
    };
  };
  grafana_rule_group = {
    fleet_health = {
      disable_provenance = true;
      folder_uid = "fleet";
      interval_seconds = 60;
      name = "fleet-health";
      rule = [
        {
          annotations = {
            description = "Outside-in view; ICMP stayed green through the 2026-10 outage. Check the tunnel first (raspberry-liveness-probing), then Caddy.";
            summary = "${publicSiteHost} failing from most Synthetic Monitoring probes (${smProbeCities})";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-prom";
              model = builtins.toJSON {
                expr = "avg(avg_over_time(probe_success{job=\"raspberry-public-site\"}[10m]))";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 900;
                  to = 0;
                }
              ];
            }
            {
              datasource_uid = "__expr__";
              model = builtins.toJSON {
                conditions = [
                  {
                    evaluator = {
                      params = [
                        0.5
                      ];
                      type = "lt";
                    };
                  }
                ];
                expression = "A";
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
          for = "5m0s";
          is_paused = false;
          labels = {
            area = "services";
            domain = "infra";
            host = "raspberry";
            severity = "critical";
          };
          missing_series_evals_to_resolve = 0;
          name = "Public site down from outside";
          no_data_state = "Alerting";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "6h";
            }
          ];
          uid = "fg353r9p1dhq8a";
        }
        {
          annotations = {
            description = "Sources: fleet_credential_expiry_timestamp_seconds (packages/fleet-gauges.nix) and probe_ssl_earliest_cert_expiry.";
            summary = "A fleet credential or the public TLS certificate expires in under 14 days ({{ $values.A }} d)";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-prom";
              model = builtins.toJSON {
                expr = "min((last_over_time(fleet_credential_expiry_timestamp_seconds[${h.macHold}]) - time()) / 86400) or min((probe_ssl_earliest_cert_expiry{job=\"raspberry-public-site\"} - time()) / 86400)";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 86400;
                  to = 0;
                }
              ];
            }
            {
              datasource_uid = "__expr__";
              model = builtins.toJSON {
                conditions = [
                  {
                    evaluator = {
                      params = [
                        14
                      ];
                      type = "lt";
                    };
                  }
                ];
                expression = "A";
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
          for = "1h0m0s";
          is_paused = false;
          labels = {
            area = "secrets-expiry";
            domain = "infra";
            severity = "warning";
          };
          missing_series_evals_to_resolve = 0;
          name = "Credential or TLS certificate expires within 14 days";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "1d";
            }
          ];
          uid = "ag353rk641ou8e";
        }
        {
          annotations = {
            description = "Check ~/Library/Logs/fleet-gauges.log and launchctl print gui/$UID/org.nix-community.home.fleet-gauges.";
            summary = "No fleet-gauges push for {{ $values.A }} h (it runs hourly while the Mac is awake)";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-prom";
              model = builtins.toJSON {
                expr = "(time() - max(last_over_time(fleet_gauges_last_run_timestamp_seconds[2d]))) / 3600 or vector(999)";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 172800;
                  to = 0;
                }
              ];
            }
            {
              datasource_uid = "__expr__";
              model = builtins.toJSON {
                conditions = [
                  {
                    evaluator = {
                      params = [
                        h.fleetGaugesStaleHours
                      ];
                      type = "gt";
                    };
                  }
                ];
                expression = "A";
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
          for = "30m0s";
          is_paused = false;
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
          missing_series_evals_to_resolve = 0;
          name = "fleet-gauges stopped reporting";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "1d";
            }
          ];
          uid = "dg353sam3ckxse";
        }
        (mkRule (
          h.hcStatusRule { career = false; }
          // {
            uid = "fleet-hc-status";
            name = "healthchecks.io check down or overdue";
            description = "From hc_check_overdue (fleet-gauges, hourly): down, or still new after its first ping was due (first seen + period or next cron fire + grace), so a just-created weekly check does not page. healthchecks.io emails on down itself; this catches a pinger that never pinged. The career checks alert from the career group instead.";
            labels = {
              area = "jobs";
              domain = "infra";
              severity = "warning";
            };
          }
        ))
        (mkRule {
          uid = "fleet-gauges-source-errors";
          name = "fleet-gauges source failing";
          summary = "fleet-gauges source {{ $labels.source }} has errored for ${toString h.macHoldHours} h";
          description = "One source failing every run; its gauges are missing. The reason is in ~/Library/Logs/fleet-gauges.log.";
          expr = "max by (source) (last_over_time(fleet_gauges_source_errors[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = h.macHoldFor;
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        (mkRule {
          uid = "fleet-launchd-doctor";
          name = "launchd-doctor findings";
          summary = "launchd-doctor: {{ $values.A }} finding(s) in {{ $labels.section }}";
          description = "Run `nix run .#launchd-doctor` on the Mac for the remedies; it is read-only.";
          expr = "max by (section) (last_over_time(launchd_doctor_findings[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = "2h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        (mkRule {
          uid = "fleet-workflow-failing";
          name = "GitHub workflow failing on main";
          summary = "{{ $labels.repo }}: workflow {{ $labels.workflow }} failed its latest main run";
          description = "From github_workflow_last_conclusion_ok (fleet-gauges, latest completed main-branch run per workflow).";
          expr = "min by (repo, workflow) (last_over_time(github_workflow_last_conclusion_ok[${h.macHold}]))";
          op = "lt";
          threshold = 1;
          for = "2h0m0s";
          labels = {
            area = "ci";
            domain = "ci";
            severity = "warning";
          };
        })
        (mkRule {
          uid = "fleet-sd-image-stale";
          name = "raspberry SD image release older than 30 days";
          summary = "The installer-latest raspberry SD image is {{ $values.A }} days old";
          description = "build-installers.yml republishes it when the raspberry closure changes; an old asset means a reflash would boot a stale generation.";
          expr = "max(last_over_time(raspberry_sd_release_age_seconds[${h.macHold}])) / 86400";
          op = "gt";
          threshold = 30;
          for = "1h0m0s";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "info";
          };
          repeat = "1w";
        })
        (mkRule {
          uid = "fleet-unarmed-prs";
          name = "Pull requests open with no auto-merge armed";
          summary = "{{ $labels.owner }}: {{ $values.A }} pull request(s) open over 8 h with no auto-merge armed";
          description = "From github_unarmed_prs (fleet-gauges, hourly): non-draft PRs in repos that carry auto-merge.yml. The arming workflows run on a schedule, so a count here means one did not arm, or a PR was opened by hand and left. Draft it, arm it or close it.";
          expr = "max by (owner) (last_over_time(github_unarmed_prs[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = "2h0m0s";
          labels = {
            area = "ci";
            domain = "ci";
            severity = "info";
          };
          repeat = "1w";
        })
        (mkRule {
          uid = "fleet-mac-disk-free";
          name = "Mac: under 10% free on the Data volume";
          summary = "The Mac's Data volume has {{ printf \"%.1f\" $values.A.Value }}% free";
          description = "From the collector's hostmetrics (service_name macos-host). APFS volumes share the container, so this is the container's free space. Same line as fleet-doctor's FD-E-disk-free.";
          expr = macDiskFreePct h.macHold;
          op = "lt";
          threshold = 10;
          # 6 h, not 1 h: the live value sits near the line, and a short `for` would flap. The
          # hold (macHold) keeps a sleep from resolving it; the chart keeps its 1 h window.
          for = "6h0m0s";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # The RPO (operator's decision 2026-12-03: ~one day). Work only this disk holds,
        # older than h.unpushedStaleHours, is an exception; younger is no alert at all, and the
        # hand-placed exempt file (unpushed-report's docstring) takes known keep-local items
        # out. The line lives in unpushed-report, so `for` only debounces a push in flight.
        # No repo label exists to group by: names are data. An unreadable exempt file is a
        # fleet_gauges_source_errors{source="unpushed"} and the source-errors rule, never 0.
        (mkRule {
          uid = "fleet-unpushed-stale";
          name = "Unpushed work older than ${toString h.unpushedStaleHours} h";
          summary = "{{ $values.A }} unpushed branch(es) or stash(es) older than ${toString h.unpushedStaleHours} h on the Mac";
          description = "From unpushed_stale_items (fleet-gauges, hourly; packages/unpushed-report.nix). Run `unpushed-report` for which ones: push them, or list a keep-local one in ~/.config/nix-config/recovery-rpo-exempt.txt.";
          expr = "max(last_over_time(unpushed_stale_items[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = "1h0m0s";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # The same RPO for work that is not even committed, and for repos that have no remote
        # at all (the cloud-storage plan's Step 4): counted apart from unpushed_stale_items by
        # unpushed-report, so each says what to do. Exempt with `<repo> dirty` / a bare line.
        (mkRule {
          uid = "fleet-unpushed-dirty-stale";
          name = "Uncommitted work older than ${toString h.unpushedStaleHours} h";
          summary = "{{ $values.A }} worktree(s) hold changes uncommitted for over ${toString h.unpushedStaleHours} h on the Mac";
          description = "From unpushed_stale_dirty_worktrees (fleet-gauges, hourly; packages/unpushed-report.nix). Run `unpushed-report` for which: commit and push, or list `<repo> dirty` in ~/.config/nix-config/recovery-rpo-exempt.txt.";
          expr = "max(last_over_time(unpushed_stale_dirty_worktrees[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = "1h0m0s";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        (mkRule {
          uid = "fleet-unpushed-no-remote";
          name = "Repo with no remote holds work older than ${toString h.unpushedStaleHours} h";
          summary = "{{ $values.A }} repo(s) with NO remote hold work older than ${toString h.unpushedStaleHours} h on the Mac";
          description = "From unpushed_stale_no_remote_repos (fleet-gauges, hourly; packages/unpushed-report.nix). Run `unpushed-report` for which: add a remote and push, or list the repo alone on a line in ~/.config/nix-config/recovery-rpo-exempt.txt.";
          expr = "max(last_over_time(unpushed_stale_no_remote_repos[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = "1h0m0s";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # The Claude state archive (packages/claude-state-archive.nix, daily 03:30; the
        # recovery study's § 3). Freshness per profile (personal / work, the only label):
        # hours since the last success, from the archive's own status.json, which
        # fleet-gauges re-sends hourly, so the 30 d lookback shows the true age even after
        # a long stop. A profile that never succeeded sends no timestamp; it is a
        # fleet_gauges_source_errors{source="claude-archive"} and the source-errors rule.
        (mkRule {
          uid = "fleet-claude-archive-stale";
          name = "Claude state archive older than ${toString h.claudeArchiveStaleHours} h";
          summary = "The {{ $labels.profile }} Claude archive last succeeded {{ printf \"%.0f\" $values.A.Value }} h ago";
          description = "From claude_state_archive_last_success_timestamp_seconds (fleet-gauges, hourly). Read ~/Library/Logs/claude-state-archive.log; the usual cause is the destination link ~/.config/nix-config/claude-state-archive-dest not resolving (Drive not mounted).";
          expr = "(time() - max by (profile) (last_over_time(claude_state_archive_last_success_timestamp_seconds[30d]))) / 3600";
          rangeSeconds = 30 * 86400;
          op = "gt";
          threshold = h.claudeArchiveStaleHours;
          for = "1h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # POOL GUARD: the archive lives in a shared storage pool, so it
        # alerts well before it could crowd anyone out (cap and why: helpers.nix
        # claudeArchiveCapGiB). Apparent size (st_size), so an online-only folder still counts.
        (mkRule {
          uid = "fleet-claude-archive-pool";
          name = "Claude state archive over ${toString h.claudeArchiveCapGiB} GiB";
          summary = "The Claude archive holds {{ printf \"%.1f\" $values.A.Value }} GiB of the shared Drive pool";
          description = "From claude_state_archive_total_bytes (fleet-gauges, hourly). Prune or move old sealed months, or raise claudeArchiveCapGiB in infra/grafana/helpers.nix on purpose.";
          expr = "max(last_over_time(claude_state_archive_total_bytes[${h.macHold}])) / 1073741824";
          op = "gt";
          threshold = h.claudeArchiveCapGiB;
          for = "1h0m0s";
          labels = {
            area = "costs-quotas";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # ONLINE-ONLY GUARD: the archive folder must be Drive "Online only" (one Finder click,
        # docs/new-mac-runbook.md; no CLI sets it). An online-only file holds ~0 blocks, so
        # on-disk near the apparent size means the click is missing and the whole archive
        # also sits on the Mac's disk. Over half, for a day (operator's choice 2026-12-10,
        # canon review kattakath/.github#8): Drive evicts lazily, so fresh months stay local
        # for a while; a day lets that settle. Weakest assumption: eviction finishes within
        # a day for a large archive (unmeasured).
        (mkRule {
          uid = "fleet-claude-archive-on-disk";
          name = "Claude state archive kept on the Mac's disk";
          summary = "{{ printf \"%.0f\" $values.A.Value }}% of the Claude archive is stored on the Mac's disk";
          description = "From claude_state_archive_on_disk_bytes / claude_state_archive_total_bytes (fleet-gauges, hourly). In Finder, right-click the archive folder > Offline access > Online only (docs/new-mac-runbook.md).";
          expr = "100 * max(last_over_time(claude_state_archive_on_disk_bytes[${h.macHold}])) / max(last_over_time(claude_state_archive_total_bytes[${h.macHold}]))";
          op = "gt";
          threshold = 50;
          for = "24h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "info";
          };
          repeat = "1w";
        })
        # ---- drive-critical, the off-Google Drive snapshot (cloud-storage plan Step 4) ----
        # No heartbeat: the healthchecks free plan's 20 checks are taken (operator's decision
        # 2026-12-29), so a failed run is fleet-home-agent-failed and did-it-run is the
        # freshness rule below. All five read its status.json, re-sent hourly by fleet-gauges;
        # a set that never wrote a copy is a fleet_gauges_source_errors{source="drive-critical"}.
        # FRESHNESS: a copy a month, checked daily; 35 days = a missed month plus slack.
        (mkRule {
          uid = "fleet-drive-critical-stale";
          name = "drive-critical: no new copy for ${toString h.driveCriticalStaleDays} days";
          summary = "The last drive-critical copy was written {{ printf \"%.0f\" $values.A.Value }} days ago";
          description = "From drive_critical_last_success_timestamp_seconds (fleet-gauges, hourly). Read ~/Library/Logs/drive-critical.log: an expired Google login (`CLOUDSDK_CONFIG=~/.config/gcloud-nix-config gcloud auth application-default login`), a missing link, or a freeze (see the -frozen rule).";
          expr = "(time() - max(last_over_time(drive_critical_last_success_timestamp_seconds[60d]))) / 86400";
          rangeSeconds = 60 * 86400;
          op = "gt";
          threshold = h.driveCriticalStaleDays;
          for = "1h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # POOL: this set's own bytes in the shared iCloud free tier (cap: helpers.nix).
        (mkRule {
          uid = "fleet-drive-critical-pool";
          name = "drive-critical copies over their iCloud cap";
          summary = "The drive-critical copies hold {{ printf \"%.2f\" $values.A.Value }} GiB of the shared iCloud free tier";
          description = "From drive_critical_dest_bytes (fleet-gauges, hourly). The include list grew, or a prune is held back (see the -uploaded rule). Trim ~/.config/nix-config/drive-critical-include, or raise driveCriticalCapGiB in infra/grafana/helpers.nix on purpose after checking the phone and WhatsApp backups still fit.";
          expr = "max(last_over_time(drive_critical_dest_bytes[${h.macHold}])) / 1073741824";
          op = "gt";
          threshold = h.driveCriticalCapGiB;
          for = "1h0m0s";
          labels = {
            area = "costs-quotas";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # UPLOADED: the newest copy is not confirmed in iCloud (fileproviderctl). Each daily
        # run re-checks it and waits 30 min, so two days unconfirmed is a stuck upload or a
        # full account, and no older copy is pruned meanwhile.
        (mkRule {
          uid = "fleet-drive-critical-uploaded";
          name = "drive-critical copy not uploaded to iCloud";
          summary = "The newest drive-critical copy is still not confirmed uploaded to iCloud";
          description = "From drive_critical_uploaded (fleet-gauges, hourly). Read ~/Library/Logs/drive-critical.log. Usual causes: the iCloud account is full (System Settings > Apple Account > iCloud), or iCloud Drive is signed out or paused.";
          expr = "min(last_over_time(drive_critical_uploaded[${h.macHold}]))";
          op = "lt";
          threshold = 1;
          for = "48h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # FROZEN: the damage guard refused a snapshot (counts dropped, content churned, or an
        # export is missing). Nothing is written or pruned until the operator accepts.
        (mkRule {
          uid = "fleet-drive-critical-frozen";
          name = "drive-critical frozen by its damage guard";
          summary = "The drive-critical snapshot is frozen: its damage guard refused the current Drive state";
          description = "From drive_critical_frozen (fleet-gauges, hourly). Read the FROZEN line in ~/Library/Logs/drive-critical.log for the reason. If the Drive change is intended, run `drive-critical --accept`; if not, restore the Drive files first (the two kept copies are untouched).";
          expr = "max(last_over_time(drive_critical_frozen[${h.macHold}]))";
          op = "gt";
          threshold = 0;
          for = "1h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "critical";
          };
        })
        # INTEGRITY: the monthly re-hash found a recorded copy missing or changed.
        (mkRule {
          uid = "fleet-drive-critical-integrity";
          name = "drive-critical copy failed its SHA-256 re-check";
          summary = "A drive-critical copy in iCloud is missing or no longer matches its SHA-256";
          description = "From drive_critical_integrity_ok (fleet-gauges, hourly). `drive-critical --verify` names the copy in its output. The next monthly run writes a fresh copy; until then one good copy is left at most.";
          expr = "min(last_over_time(drive_critical_integrity_ok[${h.macHold}]))";
          op = "lt";
          threshold = 1;
          for = "1h0m0s";
          labels = {
            area = "jobs";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # The doctors run on demand only: ADR-013 § 6 retired their weekly schedule on
        # 2026-11-19, and nothing (launchd, CI, a Desktop or cloud task) schedules them since.
        # So this rule is the reminder: it fires when the OLDER of the two latest published
        # runs passes doctorStaleDays (helpers.nix; twice the retired weekly cadence). The
        # longest gap between run days so far was 6 d (2026-11-19 -> 11-25), so it does not
        # fire on the on-demand rhythm the operator keeps. The count is never alerted on
        # (backlogStat); only the age is. 30 d lookback: the gauge is re-sent hourly while
        # the file exists, so a stopped fleet-gauges still shows the true age.
        (mkRule {
          uid = "fleet-doctor-report-age";
          name = "Doctor report older than ${toString h.doctorStaleDays} days";
          summary = "The oldest doctor report is {{ printf \"%.1f\" $values.A.Value }} days old";
          description = "Run /fleet-doctor and /hygiene (both audit by default; ADR-013). Age from doctor_report_timestamp_seconds (fleet-gauges, the doctors' latest runs).";
          expr = "(time() - min(last_over_time(doctor_report_timestamp_seconds[30d]))) / 86400";
          rangeSeconds = 30 * 86400;
          op = "gt";
          threshold = h.doctorStaleDays;
          for = "1h0m0s";
          labels = {
            area = "doctors";
            domain = "infra";
            host = "macos";
            severity = "info";
          };
          repeat = "1w";
        })
        # Egress: an HTTPS request THROUGH each local proxy (every local.wgEgress
        # consumer, plus mail-cloak) must get its 204 (fleet-gauges,
        # hourly; packages/fleet-gauges.py egress()). A port probe would stay green through
        # a revoked WireGuard key; only a request that crosses the tunnel goes red.
        # "Down for 2 consecutive samples" is a VALUE, not a window: fleet-gauges counts the
        # runs in a row that found the proxy down (egress_proxy_down_streak, a state file),
        # and the rule fires at 2, so `for` is 0s. Rejected: `last_over_time + for = 1h`
        # (while the Mac sleeps it repeats ONE bad sample, so `for` fires on one sample),
        # and "every sample in 150 min bad AND at least two" (the count fell below 2 on
        # most nights, measured 2026-12-03, so a standing fault resolved nightly and
        # re-fired on wake as NEW). The macHold lookback holds the streak through a night.
        # A proxy whose config is missing sends no sample: that is a fleet_gauges_source_errors
        # {source="egress"} and the source-errors rule, never a quiet 0 here.
        (mkRule {
          uid = "fleet-egress-proxy-down";
          name = "Egress proxy down";
          summary = "Egress through the {{ $labels.instance }} proxy failed its last {{ $values.A }} probes in a row";
          description = "An HTTPS request through the local proxy did not return the probe's 204 twice in a row. Read ~/Library/Logs/wg-egress/<instance>.log (mail-cloak: the plugin's doctor.sh). A revoked or replaced WireGuard key looks exactly like this.";
          expr = "max by (instance) (last_over_time(egress_proxy_down_streak[${h.macHold}]))";
          op = "gt";
          threshold = 1;
          for = "0s";
          labels = {
            area = "egress-vpn";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # The orphan_processes{kind="wireproxy"} count (G4): a wireproxy whose parent is
        # launchd but which is no launchd job carries traffic nobody supervises. Same
        # two-run streak as the probe (orphan_processes_streak, runs in a row with one).
        (mkRule {
          uid = "fleet-egress-wireproxy-orphan";
          name = "Unsupervised wireproxy running";
          summary = "A wireproxy has run under no launchd job for {{ $values.A }} fleet-gauges runs in a row";
          description = "From orphan_processes{kind=\"wireproxy\"} and its streak (fleet-gauges). Find it with ps -axo pid,ppid,ucomm | grep wireproxy, and compare with launchctl print gui/$UID. Stop it, or make it a local.wgEgress consumer.";
          expr = ''max(last_over_time(orphan_processes_streak{kind="wireproxy"}[${h.macHold}]))'';
          op = "gt";
          threshold = 1;
          for = "0s";
          labels = {
            area = "egress-vpn";
            domain = "infra";
            host = "macos";
            severity = "warning";
          };
        })
        # Public dashboards stay at zero (operator decision D4, 2026-12-03: a guard rule
        # only; the stack-level switch stays as the 2026-11-08 decision left it). The
        # feature is ON for the stack, and one click publishes a board, its queries and its
        # data to anyone with the link. The count comes from fleet-gauges (packages/
        # fleet-gauges.py: GET /api/dashboards/public-dashboards with the exposure_reader
        # service account's token, stack.nix, basic role Viewer).
        # SNAPSHOTS ARE NOT WATCHED (D4 option b). GET /api/dashboard/snapshots lists every
        # org snapshot only for basic role Admin and the caller's OWN otherwise (Grafana
        # 13.4.0, pkg/services/dashboardsnapshots/database/database.go
        # SearchDashboardSnapshots: `GetOrgRole() == org.RoleAdmin`), so a Viewer would read
        # a false 0. The operator chose a Viewer reader over an Admin token on an hourly
        # agent; the Exposure tile shows the gap (areas.nix `note`).
        # Chosen over the stack's grafanacloud-infinity datasource calling the same API: that
        # puts a token in a datasource secret and makes the rule depend on a plugin, where
        # the gauge route reuses the hourly pipeline every other fleet rule reads. The family
        # matches with or without `_total` (OTLP name translation). A failed read (401, no
        # token yet) emits no count but fleet_gauges_source_errors{source="grafana-exposure"},
        # so the fleet-gauges-source-errors rule fires after macHold while this one reads 0.
        (mkRule {
          uid = "fleet-public-exposure";
          name = "Grafana: a public dashboard exists";
          summary = "{{ $values.A }} public dashboard(s) exist on the Grafana stack: anyone with the link can read them (snapshots: not watched (needs Admin))";
          description = "Delete it unless it was meant: Dashboards > Shared dashboards. Count from fleet-gauges (grafana_public_dashboards_total), hourly. Snapshots: not watched (needs Admin); check Dashboards > Snapshots by hand.";
          expr = ''max(last_over_time({__name__=~"grafana_public_dashboards(_total)?"}[${h.macHold}])) or vector(0)'';
          op = "gt";
          threshold = 0;
          for = "0s";
          labels = {
            area = "exposure";
            domain = "infra";
            severity = "warning";
          };
        })
        # The wallpaper canary: always firing, never e-mailed (an always-on mute timing).
        # The "Watchdog" pattern from kube-prometheus. The board's counts are
        # `(count(...) or vector(0)) and on() <this rule firing>`: with it present a 0 is a
        # real 0; with it absent (GRAFANA_ALERTS stopped, the ruler is down) every count is
        # empty and reads NO SIGNAL instead of a false all-clear.
        (mkRule {
          uid = h.canaryRuleUid;
          name = "Wallpaper canary";
          summary = "Always firing on purpose: it proves the alert feed behind the Fleet overview board is live";
          description = "Muted forever (mute timing always-muted), so it never e-mails. If the board reads NO SIGNAL, this rule is not reaching GRAFANA_ALERTS.";
          expr = "vector(1)";
          rangeSeconds = 600;
          op = "gt";
          threshold = 0;
          for = "0s";
          labels = {
            area = "canary";
            domain = "infra";
            severity = "none";
          };
          muteTimings = [ "\${grafana_mute_timing.always.name}" ];
          # It never mails, so it links nowhere.
          board = null;
        })
      ]
      ++ addon.rules
      ++ wgEgressRules
      ++ macGaugeRules;
    };
    free_tier = {
      disable_provenance = true;
      folder_uid = "fleet";
      interval_seconds = 60;
      name = "free-tier";
      rule = [
        {
          annotations = {
            description = "Cut per ADR-011 § 5 (nix-config docs/observability-hub-adr.md): top consumers are raspberry node_exporter (Alloy), Mac hostmetrics and Claude Code metrics (both via claude-otel).";
            summary = "Grafana Cloud active series above 70% of the free 10k";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-usage";
              model = builtins.toJSON {
                expr = "max(grafanacloud_org_metrics_billable_series) / max(grafanacloud_org_metrics_included_series)";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 3600;
                  to = 0;
                }
              ];
            }
            {
              datasource_uid = "__expr__";
              model = builtins.toJSON {
                conditions = [
                  {
                    evaluator = {
                      params = [
                        0.7
                      ];
                      type = "gt";
                    };
                  }
                ];
                expression = "A";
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
          for = "1h0m0s";
          is_paused = false;
          labels = {
            area = "costs-quotas";
            domain = "saas-cost";
            severity = "warning";
          };
          missing_series_evals_to_resolve = 0;
          name = "Free tier: active series over 70%";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "1d";
            }
          ];
          uid = "fg34rivwd1f5se";
        }
        {
          annotations = {
            description = "Check ADR-011 § 5 volume bombs: unified log, unfiltered Claude logs, journald debug lines.";
            summary = "Grafana Cloud log ingest above 70% of the free 50 GB";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-usage";
              model = builtins.toJSON {
                expr = "max(grafanacloud_org_logs_usage) / max(grafanacloud_org_logs_included_usage)";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 3600;
                  to = 0;
                }
              ];
            }
            {
              datasource_uid = "__expr__";
              model = builtins.toJSON {
                conditions = [
                  {
                    evaluator = {
                      params = [
                        0.7
                      ];
                      type = "gt";
                    };
                  }
                ];
                expression = "A";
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
          for = "1h0m0s";
          is_paused = false;
          labels = {
            area = "costs-quotas";
            domain = "saas-cost";
            severity = "warning";
          };
          missing_series_evals_to_resolve = 0;
          name = "Free tier: logs over 70%";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "1d";
            }
          ];
          uid = "ag34rj3px3e9sa";
        }
      ];
    };
  };
}

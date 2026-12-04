# raspberry: its rule group (units, filesystem, SoC, the redaction canary) and the outside-in
# Synthetic Monitoring checks of the public site and of the SSH hostname's Access gate.
{
  h,
  publicSiteUrl,
  domainName,
}:
let
  inherit (h)
    smProbeIds
    canary
    raspberryUnitRegex
    leakShapes
    mkRule
    ;
  sshHostname = (import ../../modules/_lib/derived-names.nix).raspberrySshHostname domainName;
in
{
  grafana_rule_group = {
    raspberry = {
      disable_provenance = true;
      folder_uid = "fleet";
      interval_seconds = 60;
      name = "raspberry";
      rule = [
        {
          annotations = {
            description = "From Alloy's node_systemd_unit_state (ADR-011 step 4). Its journal: {service_name=\"raspberry-journal\"} | unit=\"{{ $labels.name }}\" in grafanacloud-logs.";
            summary = "raspberry unit {{ $labels.name }} is not active";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-prom";
              model = builtins.toJSON {
                expr = "max by (name) (node_systemd_unit_state{instance=\"raspberry\", state=\"active\", name=~\"${raspberryUnitRegex}\"})";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 600;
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
                        1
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
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
          missing_series_evals_to_resolve = 0;
          name = "raspberry: service not active";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "12h";
            }
          ];
          uid = "fg34wq2wcbvggd";
        }
        {
          annotations = {
            description = "The 2026-10-01 failure shape: the SD card corrupted, the tunnel stayed up. See docs/raspberry-sd-flashing-runbook.md.";
            summary = "raspberry rootfs remounted read-only (errors=remount-ro)";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-prom";
              model = builtins.toJSON {
                expr = "max(node_filesystem_readonly{instance=\"raspberry\", mountpoint=\"/\"})";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 600;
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
                        0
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
          for = "2m0s";
          is_paused = false;
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "critical";
          };
          missing_series_evals_to_resolve = 0;
          name = "raspberry: root filesystem read-only";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "6h";
            }
          ];
          uid = "dg34wqbapje9sc";
        }
        {
          annotations = {
            description = "Value 100 means silence: Alloy is down or the token was lost. The healthchecks.io raspberry-serving check covers 'site down'.";
            summary = "raspberry SoC above 75 C (throttles at 80), or no node metrics for 15 min";
          }
          // h.boardLink h.fleetOverviewBoard;
          condition = "C";
          data = [
            {
              datasource_uid = "grafanacloud-prom";
              model = builtins.toJSON {
                expr = "(max(node_thermal_zone_temp{instance=\"raspberry\"}) > 75) or (absent_over_time(node_uname_info{instance=\"raspberry\"}[15m]) * 100)";
                instant = true;
                refId = "A";
              };
              ref_id = "A";
              relative_time_range = [
                {
                  from = 1800;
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
                        0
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
          for = "10m0s";
          is_paused = false;
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
          missing_series_evals_to_resolve = 0;
          name = "raspberry: SoC hot or telemetry silent";
          no_data_state = "OK";
          notification_settings = [
            {
              active_timings = [ ];
              contact_point = "operator-email";
              group_by = [ ];
              mute_timings = [ ];
              repeat_interval = "12h";
            }
          ];
          uid = "eg34wqldz9slcb";
        }
        (mkRule {
          uid = "raspberry-canary-unredacted";
          name = "raspberry: redaction canary arrived unredacted";
          summary = "The daily redaction canary reached Loki with a planted address intact: the redact stage is not running";
          description = "modules/_lib/redaction-canary.nix plants reserved addresses in one WARNING line a day; this matches any of them verbatim.";
          datasource = "grafanacloud-logs";
          expr = "sum(count_over_time({service_name=\"raspberry-journal\"} |= `${canary.marker}` |~ `${builtins.concatStringsSep "|" canary.values}` [${toString h.canaryWindowHours}h]))";
          rangeSeconds = h.canaryWindowHours * 3600;
          op = "gt";
          threshold = 0;
          for = "0s";
          labels = {
            area = "exposure";
            domain = "infra";
            host = "raspberry";
            severity = "critical";
          };
        })
        (mkRule {
          uid = "raspberry-canary-missing";
          name = "raspberry: redaction canary missing";
          summary = "No redaction canary line from raspberry in ${toString h.canaryWindowHours} h: journal shipping (or its timer) is broken";
          description = "The redaction-canary timer logs one line a day; `or vector(0)` makes its absence a 0 rather than no data.";
          datasource = "grafanacloud-logs";
          expr = "sum(count_over_time({service_name=\"raspberry-journal\"} |= `${canary.marker}` [${toString h.canaryWindowHours}h])) or vector(0)";
          rangeSeconds = h.canaryWindowHours * 3600;
          op = "lt";
          threshold = 1;
          for = "1h";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
        })
        (mkRule {
          uid = "raspberry-redaction-canary";
          name = "raspberry: journal redaction gap";
          summary = "{{ $values.A }} raspberry journal line(s) in the last hour still carry a MAC or IPv6 address";
          description = "Same shapes as Alloy's redact stage (modules/_lib/log-redactions.nix), so this means the stage was not applied, not that a shape is missing. Find them: {service_name=\"raspberry-journal\"} |~ the rule's regex, in grafanacloud-logs.";
          datasource = "grafanacloud-logs";
          expr = "sum(count_over_time({service_name=\"raspberry-journal\"} |~ `(?i)(?:${leakShapes})` [1h]))";
          rangeSeconds = 3600;
          op = "gt";
          threshold = 0;
          for = "0s";
          labels = {
            area = "exposure";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
        })
        # Card health (raspberry study R6): the read-only rule above fires only once the card
        # has already failed; these two fire on the way there. Kernel lines do reach Loki:
        # they carry no unit, and Alloy's PRIORITY 0-4 match keeps them, since ext4 logs at
        # KERN_CRIT and the block layer's "I/O error, dev" at KERN_ERR (measured 2026-12-02:
        # unit="" kernel warnings present). `mmc0` is the SD slot (emmc2) under the Pi 4
        # device tree's mmc0 alias; the Wi-Fi SDIO host is a different index and stays out.
        (mkRule {
          uid = "raspberry-card-errors";
          name = "raspberry: SD card or filesystem errors in the kernel log";
          summary = "{{ $values.A }} kernel line(s) in the last hour report an ext4, mmc0 or block I/O error on raspberry";
          description = "The precursor of the 2026-10-01 corruption. Find them: {service_name=\"raspberry-journal\"} |~ the rule's regex, in grafanacloud-logs. Plan a reflash: docs/raspberry-sd-flashing-runbook.md.";
          datasource = "grafanacloud-logs";
          expr = "sum(count_over_time({service_name=\"raspberry-journal\"} |~ `EXT4-fs error|mmc0: .*error|I/O error` [1h]))";
          rangeSeconds = 3600;
          op = "gt";
          threshold = 0;
          for = "0s";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "critical";
          };
        })
        # The heartbeat's zero-byte write passes on a full disk, so nothing else sees it.
        # Same 10% line as the Mac's rule (fleet-mac-disk-free); 93.9% free measured 2026-12-02.
        (mkRule {
          uid = "raspberry-root-free";
          name = "raspberry: under 10% free on the root filesystem";
          summary = "raspberry's root filesystem has {{ printf \"%.1f\" $values.A.Value }}% free";
          description = "From Alloy's node exporter (mountpoint=\"/\", the SD card's ext4). Free space: nix-collect-garbage on the Pi, or a smaller closure.";
          expr = "100 * min(node_filesystem_avail_bytes{instance=\"raspberry\", mountpoint=\"/\"} / node_filesystem_size_bytes{instance=\"raspberry\", mountpoint=\"/\"})";
          op = "lt";
          threshold = 10;
          for = "1h";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
        })
        # Patch drift (raspberry study R5). nixpkgs moves the Pi's kernel roughly weekly, so
        # one running kernel `release` for 12+ days means the Pi was not deployed, or not
        # rebooted after a deploy. The age is how long the CURRENT node_uname_info series
        # has existed (`and on (release)` drops the retired ones); measured 2026-12-02:
        # 6.95 days for 6.18.60. 12, not 30: this stack keeps 14 days of metrics (the
        # retired 6.18.50 series measured 13.99 days, capped), so the age can never pass
        # ~14 and a 30-day threshold would never fire. Rejected: comparing `release` with main's kernel version
        # (rendered at plan time), which needs a grafana-apply on every kernel bump. The
        # exact booted-vs-current-vs-main check is fleet-doctor's FD-E8-generation-drift.
        # `raspberry` is the host's name after the rename; both match until it lands.
        (mkRule {
          uid = "raspberry-kernel-stale";
          name = "raspberry: running kernel unchanged for 12+ days";
          summary = "raspberry has run kernel {{ $labels.release }} for {{ $values.A }} days: deploy or reboot it";
          description = "Age of the current node_uname_info series. Check: fleet-doctor FD-E8-generation-drift (booted vs current vs main).";
          expr = "max by (release) (((time() - min_over_time(timestamp(node_uname_info{instance=\"raspberry\"})[14d:1h])) / 86400) and on (release) node_uname_info{instance=\"raspberry\"})";
          op = "gt";
          threshold = 12;
          for = "1h";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
        })
        # Wi-Fi failover (study S3). modules/nixos/uplink-watchdog.nix logs one WARNING line
        # per state change, `uplink-watchdog: state=<primary|fallback> iface=<name>` (its
        # internal `normal` is primary, `degraded` is fallback), which
        # Alloy ships (it keeps PRIORITY 0-4). The value is the state of the NEWEST such line
        # across every stream (`last_over_time ... by ()`; 1 = fallback, 0 = primary), so a
        # failover that was later restored resolves. Measured on existing journal lines
        # 2026-12-03, with one line kind mapped to 1 and the rest to 0: one series, and the
        # value flipped 1 -> 0 between two evaluation times 5 s apart that straddled the
        # next line, so the newest line wins, not any line. 7 d window (the journal stream is
        # ~66 kB a week): with no state line in it the rule is no data, which is OK, so the
        # watchdog re-logs its state at start and daily while on fallback (its
        # uplink-watchdog-restate unit and timer). 15 min `for`: a
        # brief flip and back never e-mails.
        (mkRule {
          uid = "raspberry-uplink-fallback";
          name = "raspberry: on the fallback uplink";
          summary = "raspberry is running on its fallback uplink (the primary uplink is down)";
          description = "From the uplink watchdog's state lines (modules/nixos/uplink-watchdog.nix). Find them: {service_name=\"raspberry-journal\"} |= `uplink-watchdog: state=` in grafanacloud-logs. Check the router's WAN first; the watchdog's own state is `degraded` while this fires.";
          datasource = "grafanacloud-logs";
          expr = "last_over_time({service_name=\"raspberry-journal\"} |= `uplink-watchdog: state=` | regexp `uplink-watchdog: state=(?P<uplink_state>primary|fallback)` | label_format uplink_fallback=`{{ if eq .uplink_state \"fallback\" }}1{{ else }}0{{ end }}` | unwrap uplink_fallback | __error__=\"\" [7d]) by ()";
          rangeSeconds = 604800;
          op = "gt";
          threshold = 0;
          for = "15m";
          labels = {
            area = "fleet-hosts";
            domain = "infra";
            host = "raspberry";
            severity = "warning";
          };
        })
        # The Access gate probe (`raspberry_ssh_access` below). Two consecutive failures
        # (15-min frequency) before alerting, so one dropped probe never pages.
        (mkRule {
          uid = "raspberry-ssh-access-gate";
          name = "raspberry: SSH hostname not behind Access";
          summary = "The raspberry SSH hostname no longer redirects to the Cloudflare Access login: the Access app may be gone, so sshd is reachable behind its key alone";
          description = "Synthetic Monitoring job raspberry-ssh-access expects a 302 to *.cloudflareaccess.com. Check the Access app in infra/cloudflare/raspberry-tunnel.nix (cf-tunnel-plan) first.";
          expr = "max(max_over_time(probe_success{job=\"raspberry-ssh-access\"}[35m]))";
          rangeSeconds = 2100;
          op = "lt";
          threshold = 1;
          for = "0s";
          labels = {
            area = "exposure";
            domain = "infra";
            host = "raspberry";
            severity = "critical";
          };
        })
      ];
    };
  };
  grafana_synthetic_monitoring_check = {
    public_site = {
      alert_sensitivity = "";
      basic_metrics_only = true;
      enabled = true;
      frequency = 300000;
      job = "raspberry-public-site";
      labels = {
        domain = "infra";
        host = "raspberry";
      };
      probes = smProbeIds;
      settings = [
        {
          http = [
            {
              fail_if_not_ssl = true;
              fail_if_ssl = false;
              ip_version = "V4";
              method = "GET";
              valid_status_codes = [
                200
              ];
            }
          ];
        }
      ];
      target = publicSiteUrl;
      timeout = 10000;
    };
    # The Access gate in front of the Pi's SSH hostname (the Pi study's R10, operator choice:
    # detect, not enforce at the origin). Access answers an unauthenticated request with a
    # 302 to the team's cloudflareaccess.com login. If the Access application vanishes again
    # (it did on 2026-08-20), the edge forwards straight to the tunnel and that redirect
    # stops. Chosen over origin-side JWT enforcement (`originRequest.access`), which nothing
    # documents for `cloudflared access ssh` and which would 403 every SSH session if wrong;
    # and over a scheduled Cloudflare-API probe, which needs a token in CI that this repo
    # does not hold. One probe every 15 min keeps it cheap on the free tier.
    raspberry_ssh_access = {
      alert_sensitivity = "";
      basic_metrics_only = true;
      enabled = true;
      frequency = 900000;
      job = "raspberry-ssh-access";
      labels = {
        domain = "infra";
        host = "raspberry";
      };
      probes = [ (builtins.head smProbeIds) ];
      settings = [
        {
          http = [
            {
              fail_if_not_ssl = true;
              fail_if_ssl = false;
              ip_version = "V4";
              method = "GET";
              no_follow_redirects = true;
              valid_status_codes = [ 302 ];
              fail_if_header_not_matches_regexp = [
                {
                  header = "Location";
                  regexp = "^https://[a-z0-9-]+\\.cloudflareaccess\\.com/";
                  allow_missing = false;
                }
              ];
            }
          ];
        }
      ];
      target = "https://${sshHostname}/";
      timeout = 10000;
    };
  };
}

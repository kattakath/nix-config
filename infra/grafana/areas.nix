# ---- The `area` label: which part of the fleet a rule watches ----
# Every rule carries exactly one, from this list. helpers.nix exposes it as `h.areas`;
# checks.<system>.grafana-rule-areas reads the RENDERED stack and fails on a rule without
# one or with a value not listed here.
# It drives the Fleet overview's per-area tiles, in this order; `panelId` pins each tile's
# id, so a reorder here moves a tile without renumbering it. `area`, not `section`:
# launchd_doctor_findings already carries a `section` metric label that reaches
# GRAFANA_ALERTS (section="loaded"); `area` was unused in infra/, packages/, modules/ and
# in grafanacloud-prom's label values (all checked 2026-12-03). Not `domain`: that label
# stays as it was, so no routing or existing filter churns.
# `onBoard = false`: never a wallpaper tile and never counted on the board. `career`
# is the operator's D3 (the board is visible in every screen share; the rule still
# alerts by e-mail), `canary` is the always-firing rule that proves the feed is live.
[
  {
    name = "fleet-hosts";
    panelId = 10;
    title = "Hosts";
  }
  {
    name = "jobs";
    panelId = 11;
    title = "Jobs & schedules";
  }
  {
    name = "ci";
    panelId = 12;
    title = "CI";
  }
  {
    name = "services";
    panelId = 13;
    title = "Services";
  }
  {
    name = "egress-vpn";
    panelId = 14;
    title = "Egress / VPN";
  }
  {
    name = "secrets-expiry";
    panelId = 15;
    title = "Secrets & expiry";
  }
  {
    name = "costs-quotas";
    panelId = 16;
    title = "Costs & quotas";
  }
  {
    name = "exposure";
    panelId = 17;
    title = "Exposure";
    # `note`: a blind spot the tile shows in its quiet text, so its 0 never reads as an
    # all-clear for what no rule watches. Snapshots list only the caller's own below basic
    # role Admin, and the reader is a Viewer (decision D4, option b; stack.nix).
    note = "snapshots: not watched (needs Admin)";
  }
  {
    name = "doctors";
    panelId = 18;
    title = "Doctors";
  }
  {
    name = "career";
    title = "Career";
    onBoard = false;
  }
  {
    name = "canary";
    title = "Canary";
    onBoard = false;
  }
]

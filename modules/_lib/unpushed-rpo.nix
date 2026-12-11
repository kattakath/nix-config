# The unpushed-work RPO (recovery point objective): an unpushed branch or stash older than
# this many hours is STALE. One value for its two readers: packages/unpushed-report.nix
# (filled into the script's --stale-hours default) and the grafana stack's unpushed rule
# (infra/grafana/helpers.nix unpushedStaleHours), which counts against it and names it.
{
  staleHours = 24;
}

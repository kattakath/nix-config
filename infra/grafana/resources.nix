# Every live object of the Grafana Cloud stack, adopted by `import` blocks (stack.nix) and
# GENERATED, not hand-written: `tofu plan -generate-config-out` over the live stack, then a
# deterministic HCL -> Nix conversion (2026-11-03, ADR-012 step 2). A `builtins.toJSON` value is
# exactly what the provider stores (rule models, the dashboard, datasource settings).
#
# Edit it like any Nix file. The plan is the judge: any change here shows up as a diff
# against the live stack. Per-person values arrive as arguments (identity.nix) or as the
# `rollup_sheet_id` tofu variable, never as literals.
#
# One file per domain since 2026-11-18, merged here. helpers.nix holds the shared builders;
# a domain file returns `{ <resource type>.<name> = …; }`. Two objects span domains (the
# Fleet overview board and the fleet-health group): addon.nix exports list fragments and
# fleet.nix appends them, so their order is written once, not left to a merge.
{
  operatorEmail,
  gcpProjectId,
  # For the self-hosted MCP servers' run.app URLs (self-hosted-mcp.nix).
  gcpProjectNumber,
  addonGcpProjectId,
  publicSiteUrl,
  domainName,
  # config.fleet.heartbeats: the hc rule splits its slugs by tag (helpers.nix hcOverdue).
  heartbeats,
}:
let
  h = import ./helpers.nix { inherit gcpProjectId publicSiteUrl heartbeats; };
  addon = import ./addon.nix { inherit h addonGcpProjectId; };
  domains = {
    core = import ./core.nix { inherit h operatorEmail gcpProjectId; };
    access = import ./access.nix { };
    fleet = import ./fleet.nix { inherit h addon ruleIndex; };
    career = import ./career.nix { inherit h; };
    maps = import ./maps.nix { inherit h gcpProjectId; };
    self-hosted-mcp = import ./self-hosted-mcp.nix { inherit h gcpProjectId gcpProjectNumber; };
    raspberry = import ./raspberry.nix { inherit h publicSiteUrl domainName; };
  };
  # Two levels deep, and a resource address declared by two files THROWS: a plain `//`
  # would let one file silently drop another's resource.
  disjoint =
    type:
    builtins.zipAttrsWith (
      name: defs:
      if builtins.length defs == 1 then
        builtins.head defs
      else
        throw "infra/grafana: ${type}.${name} is declared by more than one domain file"
    );
  merged = builtins.zipAttrsWith disjoint (builtins.attrValues domains);
  # Every rule's uid and `area`, across all domain files: the board draws a live tile for
  # the areas present and a "no coverage" tile for the rest, and leaves the off-board
  # rules' uids out of its NEW/KNOWN history (wallpaper.nix). Lazy, so the board can read
  # the merged rules: no rule list depends on this value, only the board does.
  ruleIndex = builtins.concatMap (
    g:
    map (r: {
      inherit (r) uid;
      area = r.labels.area or null;
    }) g.rule
  ) (builtins.attrValues merged.grafana_rule_group);

  # A rule's mail link names its panel by title (helpers.nix boardLink); Grafana numbers the
  # panels by place, so the title becomes its 1-based place among the board's panels. Only a
  # panel above the first row qualifies: how Grafana numbers rows' children against a later
  # row is not measured, and every linked panel today sits above any row.
  boards = builtins.listToAttrs (
    map (
      d:
      let
        j = builtins.fromJSON d.config_json;
      in
      {
        name = j.uid;
        value = j.panels;
      }
    ) (builtins.attrValues merged.grafana_dashboard)
  );
  panelPlace =
    uid: title:
    let
      panels =
        boards.${uid} or (throw "infra/grafana: a rule links board ${uid}, which no domain file declares");
      n = builtins.length panels;
      above = builtins.filter (i: (builtins.elemAt panels i).type != "row") (
        builtins.genList (i: i) (
          builtins.foldl' (
            first: i: if first == n && (builtins.elemAt panels i).type == "row" then i else first
          ) n (builtins.genList (i: i) n)
        )
      );
      hits = builtins.filter (i: ((builtins.elemAt panels i).title or null) == title) above;
    in
    if builtins.length hits == 1 then
      builtins.head hits + 1
    else
      throw "infra/grafana: board ${uid} has ${toString (builtins.length hits)} panels titled \"${title}\" above its first row; a mail link needs exactly one";
  resolveLink =
    r:
    if r.annotations ? __panelTitle__ then
      r
      // {
        annotations = builtins.removeAttrs r.annotations [ "__panelTitle__" ] // {
          __panelId__ = toString (panelPlace r.annotations.__dashboardUid__ r.annotations.__panelTitle__);
        };
      }
    else
      r;
in
merged
// {
  grafana_rule_group = builtins.mapAttrs (
    _: g: g // { rule = map resolveLink g.rule; }
  ) merged.grafana_rule_group;
}

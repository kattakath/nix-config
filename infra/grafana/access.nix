# Who can READ which folder: the stack's basic role Viewer sees the Fleet folder only.
#
# Why: least privilege for any Viewer: a Viewer must not read the career boards. No Viewer
# user exists today; the Plash wallpaper signs in with the operator's own session (the
# planned dedicated Viewer user was dropped, operator's choice 2026-12-03). Fleet keeps Grafana's default grant (role Viewer: View), so it has no
# resource here. `li-private` already grants no basic role but Admin (live read
# 2026-12-03), and this stack does not own that folder, so it is not declared here either.
#
# A `grafana_folder_permission` REPLACES the folder's whole permission set ("Permissions
# that aren't specified when applying this resource will be removed", terraform-provider-
# grafana v4.53.0 docs/resources/folder_permission.md). So each one restates the live set
# (GET /api/folders/<uid>/permissions, 2026-12-03) and changes one thing: the role
# Viewer's View is dropped.
#
# The exposure reader is a Viewer too. Its public-dashboard list is filtered to what it
# can read (stack.nix), so a folder that drops the Viewer role grants it View by id, or
# fleet-gauges would stop seeing a public dashboard in that folder. The provider strips
# the `<orgID>:` prefix from the service account's id (common_resource_permission.go,
# stripOrgScopedIDPlanModifier), so the reference needs no parsing.
#
# SERIAL, ON PURPOSE: the four resources apply one after another (depends_on chain).
# Adding one principal to several objects at once makes each write create the same
# managed role (`managed:users:<id>:permissions`); in parallel those transactions blocked
# each other until the provider's fixed 30 s client timeout (measured 2026-12-03: two
# applies failed "context deadline exceeded" on all four; one at a time, ~1 s each).
_:
let
  exposureReader = {
    user_id = "\${grafana_service_account.exposure_reader.id}";
    permission = "View";
  };
  # The folder creator's grant (stack user 18, the operator), restated as live.
  creatorAdmin = {
    user_id = "18";
    permission = "Admin";
  };
  editorsEdit = {
    role = "Editor";
    permission = "Edit";
  };
  grafanaCloudFolder = "eg01oz9l4sr28f";
  rootDashboards = {
    alert_groups_insights = "c4f593b6-d59d-43c4-9352-ac44cb6a61a0";
    incident_insights = "9e775f6c-dab6-4fe1-bf97-223bc5d48c86";
  };
in
{
  grafana_folder_permission = {
    agentic_jobseek = {
      folder_uid = "agentic-jobseek";
      permissions = [
        creatorAdmin
        editorsEdit
        exposureReader
      ];
    };
    # Grafana Cloud's own folder (billing, usage and cardinality boards), made by the
    # platform, not by this stack: live set role Viewer View + role Editor Edit. If the
    # platform re-provisions it, the drift plan shows the Viewer grant back.
    grafana_cloud = {
      depends_on = [ "grafana_folder_permission.agentic_jobseek" ];
      folder_uid = grafanaCloudFolder;
      permissions = [
        editorsEdit
        exposureReader
      ];
    };
  };
  # The two IRM insight boards at the root (no folder), each with its own live grant:
  # role Viewer View + role Editor Edit. Same change as the folders.
  grafana_dashboard_permission = {
    alert_groups_insights = {
      depends_on = [ "grafana_folder_permission.grafana_cloud" ];
      dashboard_uid = rootDashboards.alert_groups_insights;
      permissions = [
        editorsEdit
        exposureReader
      ];
    };
    incident_insights = {
      depends_on = [ "grafana_dashboard_permission.alert_groups_insights" ];
      dashboard_uid = rootDashboards.incident_insights;
      permissions = [
        editorsEdit
        exposureReader
      ];
    };
  };
}

# Who can READ which folder: the stack's basic role Viewer sees the Fleet folder only.
#
# Why: the Plash wallpaper signs in as a dedicated Viewer user, and a Viewer must not read
# the career boards. Fleet keeps Grafana's default grant (role Viewer: View), so it has no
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
  };
}

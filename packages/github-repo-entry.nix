# `github-repo-entry OWNER/NAME`: print a repo's infra/github/repo-settings.nix entry, read
# from the live REST repo object, so a new fleet repo's first apply is import-only.
#
# The key list is NOT typed here: it is every key that EVERY entry of repo-settings.nix
# carries (an intersection, so a per-repo exception such as dependabot_security_updates is
# not asked of the API), passed in by modules/parts/packages.nix. kattakath/.github's
# new-repo.sh used to carry its own copy of the list (fleet audit d3a-09) and calls this.
{
  lib,
  writeShellApplication,
  coreutils,
  gh,
  jq,
  keys,
}:
writeShellApplication {
  name = "github-repo-entry";
  runtimeInputs = [
    coreutils
    gh
    jq
  ];
  inheritPath = false;
  text = ''
    usage() {
      echo "usage: github-repo-entry OWNER/NAME" >&2
      echo "Prints the repo's infra/github/repo-settings.nix entry from its live REST object." >&2
    }
    case "''${1:-}" in
      -h | --help) usage; exit 0 ;;
      */*) repo=$1 ;;
      *) usage; exit 2 ;;
    esac
    # The schema's homepage_url is the API's homepage; every other key is the API's own name.
    # NOT `.[$k] // x`: jq's // also replaces false, which would print every false setting as null.
    gh api "repos/$repo" | jq -r --argjson keys ${lib.escapeShellArg (builtins.toJSON keys)} '
      def nix: if type == "string" then @json elif type == "array" then "[ " + (map(@json) | join(" ")) + " ]" else tostring end;
      "    \(.name | @json) = {",
      ($keys[] as $k
       | (if $k == "homepage_url" then "homepage" else $k end) as $api
       | (.[$api]) as $v
       | "      \($k) = \(if $v == null and $api == "homepage" then "" else $v end | nix);"),
      "    };"'
  '';
}

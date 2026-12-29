# lib -> { lines, repos }: fleet-doctor's manifest (.claude/skills/fleet-doctor/fleet-repos.txt),
# parsed ONCE. The agent-sandbox repo list (hosts/macos.nix) and the manifest checks
# (fleet-manifest-rulesets, fleet-input-in-manifest) each used to split and filter it themselves.
#
#   lines  every non-empty, non-comment line, trimmed ("github.com/<owner>/<repo>")
#   repos  "<owner>/<repo>" of each github.com line
lib:
let
  lines = lib.filter (l: l != "" && !lib.hasPrefix "#" l) (
    map lib.trim (
      lib.splitString "\n" (builtins.readFile ../../.claude/skills/fleet-doctor/fleet-repos.txt)
    )
  );
in
{
  inherit lines;
  repos = lib.concatMap (
    l:
    let
      m = builtins.match "github\\.com/([^/ ]+/[^ #]+).*" l;
    in
    lib.optional (m != null) (builtins.head m)
  ) lines;
}

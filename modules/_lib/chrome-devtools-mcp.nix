# Google's chrome-devtools-mcp at ONE pin, shared by every rail that runs it
# (modules/home/pinned-chrome.nix launches the pinned CfT; modules/home/opera.nix attaches
# to the operator's Opera). Not in nixpkgs, so it rides a pinned npx spec (the kapture-mcp
# precedent, docs/declarative-gaps-adr.md). Bump the version here and both rails follow.
pkgs:
pkgs.writeShellApplication {
  name = "chrome-devtools-mcp";
  runtimeInputs = [ pkgs.nodejs ];
  text = ''exec npx -y chrome-devtools-mcp@1.13.0 --no-usage-statistics "$@"'';
}

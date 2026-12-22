# Google's chrome-devtools-mcp at ONE pin, shared by every rail that runs it
# (modules/home/pinned-chrome.nix launches the pinned CfT; modules/home/opera.nix attaches
# to the operator's Opera). The package and its version: packages/chrome-devtools-mcp.nix.
pkgs: pkgs.callPackage ../../packages/chrome-devtools-mcp.nix { }

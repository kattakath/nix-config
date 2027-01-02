# Glue for the nix-browser lego (lego-flakes Phase 2 T4 in-tree, T7 lifted, T9 plugins moved in):
# what the capsule needs from nix-config and may not reach for itself (a capsule may not read
# outside its directory; ast-grep capsule-must-not-reach-out).
#
# - pinnedChrome.pageToolsMarketplace: the git marketplace qwen installs page-tools from, the
#   lego itself since T9. The opera-* plugin trees (`opera.pluginDirs`) are the lego's own defaults.
_: {
  programs.browser.pinnedChrome.pageToolsMarketplace = "https://github.com/kattakath/nix-browser";
}

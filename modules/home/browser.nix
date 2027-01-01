# Glue for the browser capsule (modules/features/browser/, lego-flakes Phase 2 T4): what the
# capsule needs from nix-config and may not reach for itself (a capsule may not read outside its
# directory; ast-grep capsule-must-not-reach-out).
#
# - opera.pluginDirs: the opera-bookmarks and opera-pinboards plugin trees their CLI wrappers run.
#   The skills pin until the nix-browser lift (T9) points them at that lego's marketplace.
# - pinnedChrome.pageToolsMarketplace: the git marketplace qwen installs page-tools from
#   (modules/_lib/skills-marketplace.nix is the one spelling).
{
  lib,
  kattakath-skills,
  ...
}:
{
  programs.browser.opera.pluginDirs = lib.genAttrs [ "opera-bookmarks" "opera-pinboards" ] (
    p: lib.mkDefault "${kattakath-skills}/plugins/${p}"
  );
  programs.browser.pinnedChrome.pageToolsMarketplace = (import ../_lib/skills-marketplace.nix).url;
}

# ---- CAPSULE: browser (lego-flakes Phase 2, T4: nix-browser in-tree) ------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. The operator's Opera (./opera.nix: the
# declared Preferences, User CSS, the CDP lease `opera-cdp` and the Opera devtools rail), the
# opera-bookmarks and opera-pinboards plugins' Nix side (./opera-bookmarks.nix: the schema-generated
# config.json and the two PATH wrappers), and the pinned Chrome for Testing with the two agent
# browser-rail launchers (./pinned-chrome.nix), with their packages and tests under ./packages/.
# This directory is what the nix-browser lego lifts (T9).
#
# What the capsule cannot know comes from glue, modules/home/browser.nix (the plugin trees and
# qwen's page-tools marketplace).
#
# All three modules ride the RAW seam (modules/parts/capsules.nix § The RAW module seam): a
# deferredModule wrapper would reorder `home.packages` and move `darwin-system`. compose.nix
# passes them as browserPinnedChromeModule / browserOperaModule / browserOperaBookmarksModule,
# imported at the same places in modules/home/default.nix's list where the three files sat, so the
# module order is unchanged.
#
# The checks that exercise these packages stay in modules/parts/checks.nix for now (the engine
# may reach in); they move with the capsule at the lift.
_: {
  capsules = [ "browser" ];

  capsuleModules.homeManager = {
    browser-pinned-chrome = ./pinned-chrome.nix;
    browser-opera = ./opera.nix;
    browser-opera-bookmarks = ./opera-bookmarks.nix;
  };
}

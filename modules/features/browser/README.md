# browser capsule

The browser side of the operator's Mac, staged in-tree for the nix-browser lego (lego-flakes Phase 2).

| File | Role |
|---|---|
| `opera.nix` | `programs.browser.opera`: Opera's declared Preferences and User CSS, the CDP lease `opera-cdp`, and the page-tools rail onto this Opera |
| `opera-bookmarks.nix` | `programs.browser.opera.bookmarks`: the opera-bookmarks plugin's schema-generated `config.json`, and the opera-bookmarks and opera-pinboards PATH wrappers |
| `pinned-chrome.nix` | `programs.browser.pinnedChrome`: a content-hash-pinned Chrome for Testing as `PUPPETEER_EXECUTABLE_PATH`, and the two agent browser-rail launchers |
| `opera-pinboard.css` | the generic Pinboard thumbnail-wall User CSS, exposed as `programs.browser.opera.pinboardThumbwallCss` |
| `packages/` | `opera-cdp`, the Opera devtools rail, chrome-devtools-mcp (its one pin), the two PATH wrappers and the Pinboard canary, with their tests |
| `flake-module.nix` | registration: the capsule list and the three RAW-seam modules |

Glue lives outside, in `modules/home/browser.nix`. It sets the plugin trees the two wrappers run
(`programs.browser.opera.pluginDirs`) and the marketplace qwen installs page-tools from
(`programs.browser.pinnedChrome.pageToolsMarketplace`).

The host's own choices stay in `modules/home/default.nix` and `hosts/`: which Opera keys, which User
CSS entries, the CDP port, and `local.operatorHost`, which is host identity, not browser.

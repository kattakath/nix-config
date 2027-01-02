# The operator's own plugin marketplace repo, ONE value for every agent that installs from it:
# Claude Code's marketplace entry (modules/home/default.nix) and Grok's managed config
# (modules/darwin/grok-managed-config.nix). Each appends its own tool's suffix. qwen's
# page-tools install reads the nix-browser lego since lego-flakes P2 T9 (modules/home/browser.nix).
{
  url = "https://github.com/kattakath/skills";
}

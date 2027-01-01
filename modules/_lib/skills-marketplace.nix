# The operator's own plugin marketplace repo, ONE value for every agent that installs from it:
# Claude Code's marketplace entry (modules/home/default.nix), Grok's managed config
# (modules/darwin/grok-managed-config.nix) and qwen's page-tools extension
# (modules/features/browser/pinned-chrome.nix). Each appends its own tool's suffix.
{
  url = "https://github.com/kattakath/skills";
}

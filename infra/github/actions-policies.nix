# ---- Repos whose status-labels caller may run on pull_request_target -------------------
#
# GitHub blocks `pull_request_target` by default on a public repo that has no applicable
# Actions event policy (changelog 2026-12-02). Each entry here is `owner.repo = caller`: that
# repo gets ONE repository Actions policy that allows `pull_request_target` for the caller
# workflow file only. Provider 6.13.0 has no resource for it, so github-apply writes it over
# REST after the apply and github-plan fails when it is missing or differs (both in
# modules/parts/terranix.nix, `prtPolicyStep`).
#
# Owner and repo must already be in repo-settings.nix (every public repo; the default block
# only hits public ones), and the owner picks the token, as for the rulesets. The caller is
# the repo-relative path of the workflow that holds the `pull_request_target` trigger.
#
# STAGED ROLLOUT: nix-config first. The rest are one line each once its first run is green:
#   kattakath.".github" = ".github/workflows/status-labels-caller.yml";
#   ismailkattakath."agentic-jobseek" = ".github/workflows/status-labels.yml";
#   ismailkattakath.userscripts = ".github/workflows/status-labels.yml";
{
  kattakath."nix-config" = ".github/workflows/status-labels.yml";
}

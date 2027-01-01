# ---- Repos whose status-labels caller may run on pull_request_target -------------------
#
# GitHub blocks `pull_request_target` by default on a public repo that has no applicable
# Actions event policy (changelog 2026-12-02). Each entry here is `owner.repo = caller`: that
# repo gets ONE repository Actions policy that allows `pull_request_target` for the caller
# workflow file only. Provider 6.13.0 has no resource for it, so github-apply writes it over
# REST after the apply and github-plan exits 2 (drift) when it is missing or differs (both in
# modules/parts/terranix.nix, `prtPolicyStep`).
#
# REMOVING an entry deletes the policy: the step owns the policy NAME, and on every repo in
# repo-settings.nix that is not listed here apply DELETEs a policy of that name (plan reports
# it), but only with GITHUB_PRT_ALLOW_DROPS=1; without it apply refuses each such delete and
# exits 1 after the other writes. An empty set `{ }` is valid and leaves no policy anywhere.
# Still apply ONLY from an up-to-date main: a checkout that lacks a newer row reads that row's
# live policy as a drop.
#
# Owner and repo must already be in repo-settings.nix (every public repo; the default block
# only hits public ones), and the owner picks the token, as for the rulesets. The caller is
# the repo-relative path of the workflow that holds the `pull_request_target` trigger.
#
# THE CALLER MUST TRIGGER ON pull_request_target ONLY: the policy is a path-scoped allowlist,
# so GitHub silently blocks any other event on that file (push, schedule, workflow_dispatch,
# ...). A caller in nix-config is checked from source by checks.<system>.github-prt-triggers;
# another repo's file cannot be read hermetically, so github-plan GETs it and exits 2 on an
# extra trigger.
#
# Rolled out nix-config first (2026-12-03): its probe PR's status-labels run started under the
# policy, and the next push's workflows started too, so matching is on the CALLER path.
{
  kattakath."nix-config" = ".github/workflows/status-labels.yml";
  kattakath.".github" = ".github/workflows/status-labels-caller.yml";
  ismailkattakath."agentic-jobseek" = ".github/workflows/status-labels.yml";
  ismailkattakath.userscripts = ".github/workflows/status-labels.yml";
  ismailkattakath."agentic-ledger" = ".github/workflows/status-labels.yml";
  ismailkattakath."agentic-nomad" = ".github/workflows/status-labels.yml";
  ismailkattakath."free-rag" = ".github/workflows/status-labels.yml";
  ismailkattakath."jsonresume-connect" = ".github/workflows/status-labels.yml";
  kattakath."ircc-whatsapp-bot" = ".github/workflows/status-labels.yml";
  kattakath."ismail-landing" = ".github/workflows/status-labels.yml";
  kattakath."kattakath.github.io" = ".github/workflows/status-labels.yml";
  kattakath."nix-apify" = ".github/workflows/status-labels.yml";
  kattakath."apify-structured-data" = ".github/workflows/status-labels.yml";
  kattakath."scrape-harness" = ".github/workflows/status-labels.yml";
  kattakath."nix-egress" = ".github/workflows/status-labels.yml";
  kattakath."nix-secrets" = ".github/workflows/status-labels.yml";
  kattakath."nix-torrent" = ".github/workflows/status-labels.yml";
  kattakath."nix-browser" = ".github/workflows/status-labels.yml";
  ismailkattakath."design-system" = ".github/workflows/status-labels.yml";
}

# pr-fix-watch's shared arguments (packages/pr-fix-watch.nix), for its two instantiations:
# modules/parts/packages.nix (built and tested on every system) and
# modules/home/pr-fix-watch.nix (scheduled on the Mac).
{ userName }:
{
  # The fleet list the PR steward reads too: one list, never a copy.
  fleetRepos = ../../.claude/skills/fleet-doctor/fleet-repos.txt;
  # Authors whose red PRs start a fix session: the operator, and the CI App that opens the
  # flake-bump PRs (its login, measured on nix-config's PRs 2027-01-02). Left out: Dependabot,
  # whose bumps are third-party code (it gets the package's superseding lane instead), and the
  # agent-sandbox App (an asb job's own hub fixes it, ADR-019 § 8).
  authors = [
    userName
    "app/${userName}-ci"
  ];
  # The CI App's one held-pin branch: the third-party marketplace bump, which waits for the
  # steward's pin vet (nix-config's update-flake-lock.yml, the `marketplaces` job).
  skipBranches = [ "update-flake-lock-marketplaces" ];
  stateDirName = "pr-fix-watch";
}

# Your host deltas, layered on top of the engine's identity-free
# hosts/generic-darwin.nix (which mkDarwin imports via `hostname = "generic-darwin"`).
# Same module system: anything set here MERGES with the engine's modules; use
# lib.mkForce to replace an engine value outright.
{ loginName, ... }:
{
  # No runner kill-switch is needed: the engine ships no GitHub runner module (the
  # operator's bare-metal lane retired 2026-12-10). A `lib.mkForce false` on its old
  # option — what this file carried until 2026-09-20 — made every consumer eval FAIL
  # with "option does not exist"; ADR-004 §9.9.

  home-manager.users.${loginName} = {

    # ---- Cloud CLIs and secrets recovery — both OFF until you flip them ---------
    # `local.cloudCli.aws.enable` installs the AWS CLI + aws-sso-util and writes
    # ~/.aws/config.example (placeholders only; the real ~/.aws/config is yours).
    # `local.keychainSecrets.backend.type = "gcp"` makes GCP Secret Manager the
    # durable copy of your Keychain secrets: `gcloud auth login` then
    # `secrets-rehydrate` on a fresh Mac. README § Your secrets on a new machine.
    # local.cloudCli.aws.enable = true;
    # local.keychainSecrets.backend.type = "gcp";
  };

  # Homebrew apps for THIS Mac. Nix lists merge: the fleet's homebrew module
  # already brings the `firefox` cask to every darwin host, so list only the extras.
  homebrew = {
    brews = [
      "gh"
    ];
    casks = [
      "rectangle"
    ];
  };
}

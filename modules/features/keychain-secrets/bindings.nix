# The capsule's one-binding DATA, assembled once. ./flake-module.nix (the flake
# packages) and ./module.nix (the home-manager install) both import this, so the
# two install byte-identical CLIs without restating a list of imports twice.
{ writeText }:
let
  servicePattern = import ./service-pattern.nix;
  envPattern = import ./env-pattern.nix;
  reservedPrefixes = import ./reserved-prefixes.nix;
  clipboard = import ./clipboard.nix;
  contract = import ./cli-contract.nix {
    inherit
      servicePattern
      envPattern
      reservedPrefixes
      clipboard
      ;
  };
in
{
  inherit
    servicePattern
    envPattern
    clipboard
    contract
    ;
  fence = import ./fence.nix contract;
  contractJson = writeText "keychain-secrets-contract.json" (builtins.toJSON contract);
}

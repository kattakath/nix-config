# The rename shim to `programs.secrets` (the keychain-secrets capsule's old local.* name;
# lego-flakes Phase 1, T9). Glue, never the lego: spec R5 keeps `local.*` out of a lego. Every
# reader in this repo uses the new name; this keeps an out-of-tree consumer (a hand-placed
# overlay, the template's users) working with one warning.
#
# UPSTREAM FIRST: upstream option lib.mkRenamedOptionModule exists (nixpkgs lib/modules.nix)
# → using it. On G4's removal date, 2027-01-31, it becomes lib.mkRemovedOptionModule, so a stale read throws.
{ lib, ... }:
{
  imports = [
    (lib.mkRenamedOptionModule [ "local" "keychainSecrets" ] [ "programs" "secrets" ])
  ];
}

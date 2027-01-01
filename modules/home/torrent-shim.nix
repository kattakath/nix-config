# The rename shim to `services.torrent.server` (the torrent capsule's old local.* name;
# lego-flakes Phase 2, T3). Glue, never the lego: spec R5 keeps `local.*` out of a lego. Every
# reader in this repo uses the new name; this keeps an out-of-tree consumer working with one
# warning. checks.<system>.torrent-shim-admission proves it (modules/parts/rename-shims.nix).
# One exception: `local.torrentStack.pluginDir` maps to a `server.pluginDir` that T3b moved to
# `services.torrent.client.pluginDir`, so setting it errors "option does not exist". It lived two
# days and only glue set it, so there is no alias.
#
# UPSTREAM FIRST: upstream option lib.mkRenamedOptionModule exists (nixpkgs lib/modules.nix)
# → using it. On G4's removal date, 2027-01-31, it becomes lib.mkRemovedOptionModule, so a stale read throws.
{ lib, ... }:
{
  imports = [
    (lib.mkRenamedOptionModule [ "local" "torrentStack" ] [ "services" "torrent" "server" ])
  ];
}

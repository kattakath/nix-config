# ---- CAPSULE: torrent (lego-flakes Phase 2, T3: nix-torrent in-tree) -------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. The torrent stack's server role
# (./server.nix: qbittorrent-nox, Prowlarr, the library apps, the policy agent) and the
# torrent-ops plugin's client role (./client.nix: the PATH wrapper and seeded config), with their
# packages and tests under ./packages/. This directory is what the nix-torrent lego lifts (T6).
#
# What the capsule cannot know comes from glue, modules/home/torrent.nix (the plugin tree and the
# ping key's Keychain handle), and from the host's egress roster (osConfig.services.egress.server).
#
# Both modules ride the RAW seam (modules/parts/capsules.nix § The RAW module seam): a
# deferredModule wrapper would reorder `home.packages` and move `darwin-system`. compose.nix
# passes them as torrentServerModule / torrentClientModule, imported at the same place in
# modules/home/default.nix's list where the two files sat, so the module order is unchanged.
#
# The checks that exercise these packages stay in modules/parts/checks.nix for now (the engine
# may reach in); they move with the capsule at the lift.
_: {
  capsules = [ "torrent" ];

  capsuleModules.homeManager = {
    torrent-server = ./server.nix;
    torrent-client = ./client.nix;
  };
}

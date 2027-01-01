# Glue for the torrent capsule (modules/features/torrent/, lego-flakes Phase 2 T3): what the
# capsule needs from nix-config and may not reach for itself (a capsule may not read outside its
# directory; ast-grep capsule-must-not-reach-out).
#
# - pluginDir: the torrent-ops plugin tree. The skills pin until the nix-torrent lift (T6) points
#   it at that lego's marketplace store path.
# - pingKeyItem: the Keychain item NAME for the policy agent's heartbeat (a handle, never a value;
#   modules/_lib/keychain-items.nix is the one spelling).
{
  lib,
  kattakath-skills,
  ...
}:
{
  services.torrent.server = {
    pluginDir = lib.mkDefault "${kattakath-skills}/plugins/torrent-ops";
    pingKeyItem = (import ../_lib/keychain-items.nix).healthchecksPingKey;
  };
}

# Glue for the nix-torrent lego (lego-flakes Phase 2 T6; the torrent capsule until then): the
# options its roles leave without a default, which only nix-config knows.
#
# - client.pluginDir: the torrent-ops plugin tree. The skills pin until T8 moves the plugin into
#   nix-torrent's marketplace.
# - server.pingKeyWrapper: this Mac's `secret exec`, binding the Keychain item NAME for the policy
#   agent's heartbeat as PING_KEY (a handle, never a value; modules/_lib/keychain-items.nix is the
#   one spelling). G1b chose this wrapper over a key file.
# - server.library.trashGuides: the pinned TRaSH guides input, threaded in by compose.nix.
# - server.lane: the egress roster's `torrent` consumer (port and kind), so the capsule never names
#   the egress lego (spec W1). The roster's `proxy` confinement assertion lives here for the same
#   reason (Phase 1 T5b's pattern).
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  kattakath-skills,
  trash-guides,
  ...
}:
let
  roster = osConfig.services.egress.server or null;
  server = config.services.torrent.server;
in
{
  services.torrent.client.pluginDir = lib.mkDefault "${kattakath-skills}/plugins/torrent-ops";

  services.torrent.server = {
    pingKeyWrapper = "${config.home.profileDirectory}/bin/secret exec PING_KEY=${(import ../_lib/keychain-items.nix).healthchecksPingKey} --";
    library.trashGuides = "${trash-guides}";
    lane =
      if roster != null && roster.enable && roster.consumers ? torrent then
        { inherit (roster.consumers.torrent.listener) port kind; }
      else
        null;
  };

  assertions = lib.mkIf (server.enable && pkgs.stdenv.hostPlatform.isDarwin) [
    {
      # The proxy confinement is what keeps a down lane "refused at 127.0.0.1, never direct"
      # (the capsule's § EGRESS); the roster advertises the modes its platform offers.
      assertion = roster == null || lib.elem "proxy" roster.offers.confinement;
      message = "services.torrent.server: the egress roster offers no `proxy` confinement on this host (it offers ${
        lib.concatStringsSep ", " (if roster == null then [ ] else roster.offers.confinement)
      }), so nothing keeps qBittorrent and Prowlarr off the direct route. Keep the lane on a host whose egress offers proxy.";
    }
  ];
}

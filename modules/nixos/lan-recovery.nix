# ---- LAN recovery path: a SECOND ingress, so the tunnel is not the only one --
#
# WHY: on 2026-10-01 the Cloudflare connector died and, with sshd loopback-only, the
# host was unreachable by EVERY route; recovery was a ~40-minute physical SD reflash.
# Story, the rejected alternatives and the exposure statement:
# docs/map/modules-nixos.md § lan-recovery.nix.
#
# The scope is an INTERFACE, never a subnet: on hotspot failover the subnet is
# DHCP-assigned and unknown, so a 10.0.0.0/24 rule is dead exactly when needed. Upstream's
# `networking.firewall.interfaces.<iface>.allowedTCPPorts` renders `-i <iface>`. Entry
# point is mDNS (`ssh ismail@raspberry.local`), published from the wired interface only
# (avahi#117), so with the cable out wlan0 is reached by its DHCP address.
#
# UPSTREAM FIRST (pinned nixpkgs, 2026-10-01): OpenSSH has no bind-to-interface keyword;
# `BindToDevice` takes one device per socket unit (REJECTED: forks sshd's lifecycle);
# `extraInputRules` is nftables-only and raspberry is on iptables (REJECTED:
# `extraCommands` would be raw shell, invisible to `raspberry-security-posture`).
#
# EXPOSURE: TCP 22 on the two LAN interfaces, keys-only, one operator key, NOT
# internet-reachable. A LAN connection bypasses Cloudflare Access (no identity gate, no
# log) — accepted, because Caddy's :80 already answers on the LAN. It cannot help a host
# that is off, corrupt, or off-segment; the physical console is the last break-glass path.
{
  config,
  lib,
  ...
}:
let
  cfg = config.local.lanRecovery;
in
{
  options.local.lanRecovery = {
    enable = lib.mkEnableOption ''
      a second SSH ingress on the LAN interfaces, so a dead tunnel connector is
      not a total loss of the host
    '';

    interfaces = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "end0"
        "wlan0"
      ];
      description = ''
        Interfaces on which sshd's port is opened. Empty by default (opens nothing):
        interface names are hardware- and host-specific, and a wrong guess here
        fails open (the port simply never opens) rather than loudly. On raspberry the
        list is cross-checked against the interfaces the uplink watchdog and the
        wpa_supplicant instances actually name — see `raspberry-security-posture` in
        modules/parts/checks.nix, which fails the build if they drift apart.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # mkForce, not an append: core.nix pins the two loopback addresses as a plain
    # value, and listenAddresses is a LIST, so adding to it would leave sshd with
    # `127.0.0.1` AND `0.0.0.0` on the same port. sshd sets SO_REUSEADDR but not
    # SO_REUSEPORT (sshd.c:844), so the wildcard bind would then lose to the
    # already-bound specific address with EADDRINUSE — and a failed bind is fatal
    # only if EVERY bind fails (sshd.c:857-863 `continue`s), so the LAN path would
    # silently not exist. Replacing the list is the only correct merge.
    #
    # BOTH families are named explicitly, mirroring core.nix's loopback pair, and
    # they do not collide: sshd.c:851-853 sets IPV6_V6ONLY on every AF_INET6
    # listener (misc.c:2044-2056), so `0.0.0.0` and `::` are two disjoint sockets
    # rather than a dual-stack one plus a duplicate. An explicit pair is also
    # preferred over `listenAddresses = [ ]` — which would give the same binds via
    # sshd's default — because the empty list is the ACCIDENTAL wildcard this
    # fleet guards against, and a check cannot tell an intentional deletion from a
    # careless one. The wildcard covers loopback, so the connector's
    # `localhost:22` dial is unaffected.
    services.openssh.listenAddresses = lib.mkForce [
      { addr = "0.0.0.0"; }
      { addr = "::"; }
    ];

    # Derived from services.openssh.ports rather than a literal 22: the port is
    # already declared once, and a second copy of it here would be a copy that
    # can drift. The global allow-list is untouched on purpose — opening the port
    # there would render a rule with no `-i` and expose sshd on every interface,
    # which is the thing this module is careful NOT to do.
    networking.firewall.interfaces = lib.genAttrs cfg.interfaces (_: {
      allowedTCPPorts = config.services.openssh.ports;
    });
  };
}

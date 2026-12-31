# The self-hosted WireGuard stub adapter: the G4 proof that a provider swap touches only an
# adapter (spec §9 Phase 1). One peer, no account caps, no default endpoint (R1: the host
# passes `servers` and `endpointsFile`, as for every adapter).
#
# Same shape as adapters/privatevpn.nix; module.nix picks one by `cfg.adapter`.
{ lib }:
{
  # No licence caps: `account.*` does not exist under this adapter.
  accountOptions = { };

  # Nothing to count external devices against, and every on-demand lane gets its own slot.
  budget =
    { onDemand, ... }:
    {
      ext = 0;
      slots = lib.length (lib.attrNames onDemand);
    };

  assertions =
    { assertion, servers, ... }:
    [
      (assertion "WG1" (lib.length servers == 1)
        "the wireguard adapter has one peer: `servers` lists ${toString (lib.length servers)} labels, not 1"
      )
    ];
}

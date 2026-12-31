# The PrivateVPN adapter, the default (spec W3: a provider's quirks stay inside its adapter).
#
# Floating licences: the account allows `maxSessions` live devices and `maxKeys` keys. The
# option PATHS stay services.egress.server.account.*, so the rename shim maps 1:1. Under any
# other adapter the `account` submodule declares nothing, so setting a cap there fails
# evaluation ("does not exist") instead of being silently ignored.
#
# A plain function, not a module: module.nix picks one adapter by `cfg.adapter` inside the
# option TYPE and the derived values, where a conditional `imports` would recurse.
{ lib }:
let
  inherit (lib) types mkOption;
in
{
  accountOptions = {
    maxSessions = mkOption {
      type = types.ints.positive;
      default = 10;
      description = "Simultaneous devices the provider account allows (provider FAQ: 10).";
    };
    maxKeys = mkOption {
      type = types.ints.positive;
      default = 8;
      description = "Keys the provider control panel allows (cap: 8).";
    };
    reserve = mkOption {
      type = types.ints.unsigned;
      default = 2;
      description = "Sessions kept free for the phone and other devices (operator decision D-G).";
    };
    headroom = mkOption {
      type = types.ints.unsigned;
      default = 1;
      description = "Sessions that absorb a session lingering after a swap.";
    };
  };

  # EXT and S_od (the lease-slot count) from the roster and the account.
  budget =
    {
      account,
      roles,
      ao,
      ...
    }:
    let
      wgApp = lib.any (r: r.external == "wgApp") (lib.attrValues roles);
      devices = lib.count (r: r.external == "device") (lib.attrValues roles);
      # WireGuard.app holds one session whatever its entries; devices beyond `reserve` are
      # not covered by it and count on top.
      ext = (if wgApp then 1 else 0) + lib.max 0 (devices - account.reserve);
    in
    {
      inherit ext;
      slots = account.maxSessions - account.reserve - account.headroom - ao - ext;
    };

  # A1 (the session sum) and A2 (the key count); the on-demand half of A1 is the core's.
  assertions =
    {
      assertion,
      account,
      roles,
      ao,
      ext,
      ...
    }:
    [
      (assertion "A1" (ao + ext + account.reserve + account.headroom <= account.maxSessions)
        "always-on ${toString ao} + external ${toString ext} + reserve ${toString account.reserve} + headroom ${toString account.headroom} exceeds maxSessions ${toString account.maxSessions} (EXT = wgApp ? 1 : 0, plus devices beyond reserve)"
      )
      (assertion "A2" (lib.length (lib.attrNames roles) <= account.maxKeys)
        "${toString (lib.length (lib.attrNames roles))} roles (external included) exceed maxKeys ${toString account.maxKeys}"
      )
    ];
}

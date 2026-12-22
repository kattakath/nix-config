# nix.conf settings every host's daemon shares, as ONE attrset merged into `nix.settings` by
# the darwin daemon settings (modules/parts/compose.nix) and NixOS (modules/nixos/core.nix).
# Siblings: the GC floor in store-retention.nix, the cache TTL in binary-cache.nix.
{
  # Deduplicate as paths land. darwin: with it off, a first `nix store optimise` returned
  # ~4 GiB more (2026-09-15). raspberry: on for parity, not space (a manual optimise freed
  # only 88.9 MiB), and it avoids a full-store optimise inside deploy-rs's confirm window.
  # Cost: a hash+link step per store write.
  auto-optimise-store = true;

  # Upstream defaults to false and then BUILDS every allowSubstitutes = false wrapper
  # (boot.json, a system toplevel, deploy-rs's activatable) instead of fetching it: seen on
  # the 2026-11-27 raspberry deploy. Determinate's nix.conf used to set it.
  always-allow-substitutes = true;
}

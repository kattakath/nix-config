# The fleet's binary-cache client settings that every host shares — one value, read by
# modules/nixos/nix-cache.nix (the NixOS hosts) and the darwin daemon settings in
# modules/parts/compose.nix. The cache URL and key are identity (modules/parts/identity.nix).
{
  # One day, not Nix's 30-day default: a cached narinfo HIT can outlive a NAR that Cachix
  # has since garbage-collected, and the fetch then fails "nar … does not exist in binary
  # cache" (fleet audit NIX-5, 2026-12-04: 27 such 404s on darwin checks; GC is the
  # suspected, unproven cause).
  narinfoCachePositiveTtl = 86400;
}

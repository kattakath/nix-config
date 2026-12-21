# An overlay: xAI's stable grok ahead of the pinned nixpkgs, on nixpkgs' OWN recipe.
#
# ONE source for every grok the fleet resolves: mkDarwin's `nixpkgs.overlays`
# (modules/parts/compose.nix) feeds hosts/macos.nix's systemPackages, the Home Manager
# sandbox install (useGlobalPkgs) and /etc/grok/requirements.toml's version pin
# (modules/darwin/grok-managed-config.nix), and `packages.<system>.grok`
# (modules/parts/packages.nix) imports nixpkgs with this same overlay. They cannot
# disagree, so the min = max pin never refuses the installed binary.
#
# SELF-RETIRING: applied only while nixpkgs' grok-build is older than `version` below.
# Once a nixpkgs bump reaches it, nixpkgs' own derivation passes through untouched and
# this file is dead: delete it and its two call sites. Rejected: bumping the nixpkgs input
# (master was 1.0.112 and unstable 1.0.104 on 2026-12-21, so no bump reaches xAI stable,
# and it moves the whole system) and a hand-written package (a second recipe to drift).
#
# Only `version` and `src` change; nixpkgs' install, version check and meta stay. The URL
# shape, platform names and hash format are nixpkgs' (pkgs/by-name/gr/grok-build
# package.nix `platform` / `sourceData`, and its update.sh). Hashes: `nix store
# prefetch-file https://x.ai/cli/grok-<version>-<platform>`.
_final: prev:
let
  inherit (prev) lib;
  version = "1.0.116";
  platform = {
    x86_64-linux = "linux-x86_64";
    aarch64-linux = "linux-aarch64";
    aarch64-darwin = "macos-aarch64";
  };
  hash = {
    x86_64-linux = "sha256-lrfUNtdAXri02lrV/Z+XyQC41jF1aCqkHbEZpewcKcA=";
    aarch64-linux = "sha256-psotDZNXm08DUDfnkeDCB5kppMkFzmGm/gN86CY28Hw=";
    aarch64-darwin = "sha256-+aYbsoDU+ZlQVZhv8x1/gC/Uh31l/UCC4SqYyH1uCA8=";
  };
  inherit (prev.stdenvNoCC.hostPlatform) system;
in
{
  grok-build =
    if lib.versionOlder prev.grok-build.version version then
      prev.grok-build.overrideAttrs (_: {
        inherit version;
        src = prev.fetchurl {
          url = "https://x.ai/cli/grok-${version}-${platform.${system}}";
          hash = hash.${system};
        };
      })
    else
      prev.grok-build;
}

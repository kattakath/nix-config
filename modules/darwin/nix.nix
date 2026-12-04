# nix-darwin's own Nix services on every darwin host: the store GC and the
# Linux builder. Both assert `nix.enable`, so neither could run while
# Determinate Nix owned the daemon (until 2026-11-27, ADR-018); the daemon
# settings themselves live in modules/parts/compose.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  retention = import ../_lib/store-retention.nix;
  # True once the pinned nixpkgs' run-builder roots its keys share itself, which
  # makes the gcroot prepend below a candidate to delete (read from pkgs.path, so a
  # bump flips it; it only warns).
  upstreamRootsBuilderKeys = lib.hasInfix "--add-root" (
    builtins.readFile "${pkgs.path}/nixos/modules/profiles/nix-builder.nix"
  );
in
{
  options.local.linuxBuilder.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      Run nixpkgs' `darwin.linux-builder-vz` through nix-darwin's
      `nix.linux-builder`. Off only where no Linux VM can run, such as a macOS
      guest (a guest cannot nest one).
    '';
  };

  config = {
    # Flakes only: no `nix-channel` command or channel state (nix-darwin
    # modules/nix/default.nix `nix.channel.enable`, default true). Every host
    # resolves `nixpkgs` through the flake registry instead.
    nix.channel.enable = false;

    # The fleet retention policy (../_lib/store-retention.nix), the same
    # `nh clean all` NixOS hosts run through nixpkgs' programs.nh.clean.
    programs.nh = {
      enable = true;
      clean = {
        enable = true;
        interval = [ retention.launchdCalendar ];
        extraArgs = "--keep ${toString retention.keep} --keep-since ${retention.keepSince}";
      };
    };
    # nix-darwin's programs.nh daemon sets no log keys, so its exit 1 (2026-11-28/29,
    # runs = 2) left nothing to read. ✅ upstream option launchd.daemons.<name>.serviceConfig
    # exists → using it (as clat-guard.nix does); logging.nix rotates every declared path.
    launchd.daemons.nh-clean.serviceConfig = {
      StandardOutPath = "/var/log/nh-clean.log";
      StandardErrorPath = "/var/log/nh-clean.log";
    };

    # GC aborted on all 4 logged runs (to 2026-12-03) at a dead tart store path:
    # `fchmodat ".../Applications/tart.app": Operation not permitted`. Nix
    # chmods each directory before emptying it, and macOS App Management denies
    # a mode change on a LAUNCHED app bundle (com.apple.macl) even to root —
    # though root may still delete it. Nix 2.36.0 skips that chmod for root on
    # Darwin (NixOS/nix#16626, ca82d93; issue NixOS/nix#6765); nixpkgs'
    # `nix` (nixVersions.stable) is still 2.35.6. Backport only the libutil
    # hunk (the test hunks do not apply to 2.35). nh-clean runs this Nix too:
    # nix-darwin's programs/nh.nix sets the daemon's `path = [ config.nix.package ]`.
    # grepped nix-darwin modules/programs/nh.nix for exclude/skip/gc options —
    # none exist, and no `programs.nh.clean` flag can step over a path.
    # Rejected: an App Management grant for nix-daemon (a TCC change, and the
    # adhoc-signed store binary changes identity on every Nix bump); deleting
    # the path by hand (the live tart is launched too, so it recurs).
    # Retires itself once `pkgs.nix` reaches 2.36; then delete this block.
    nix.package =
      lib.mkIf (lib.versionOlder pkgs.nix.version "2.36")
        (pkgs.nixVersions.nixComponents_2_35.appendPatches [
          (pkgs.fetchpatch {
            name = "nix-darwin-root-delete-skips-chmod.patch";
            url = "https://github.com/NixOS/nix/commit/ca82d934549cb96b5f3ba8d62b1ec97efa1cdda9.patch";
            includes = [ "src/libutil/unix/file-system.cc" ];
            hash = "sha256-objeqgxlu9VlZRqMMMaR24zIqCDg8outr/LKPzCE/I8=";
          })
        ]).nix-everything;

    # Virtualization.framework + Rosetta, boots on demand, stops after 10 idle
    # minutes. ADR-017 § 3a and ADR-018 G2 measured it against Determinate's
    # builder; its size is set per host (hosts/macos.nix).
    nix.linux-builder = lib.mkIf config.local.linuxBuilder.enable {
      enable = true;
      package = pkgs.darwin.linux-builder-vz;
      systems = [
        "aarch64-linux"
        "x86_64-linux"
      ];
    };

    # Root the guest's `keys` share so the store GC cannot delete it under the
    # builder. nixpkgs' run-builder (nixos/modules/profiles/nix-builder.nix,
    # mkRunBuilder) shares a `nix-store --add` of the public key with NO GC
    # root; only vzvm's open fd keeps it alive, and vzvm drops that fd when
    # the guest idles out. 2026-12-03: the 03:18 nh-clean deleted
    # .../zwyffbpis...-keys, the 03:38 connection failed "A directory sharing
    # device configuration is invalid" and vzvm exited 70 (launchd-doctor's
    # nonzero-exit). Same bytes, same path: re-adding the key the way
    # mkRunBuilder does reproduced zwyffbpis...-keys exactly. A DIRECT root
    # under gcroots/ (not auto/), which nh clean never ages out (nh 4.4.2
    # gcroot_matches_filter). `script` is types.lines, so mkBefore prepends
    # to nix-darwin's own script (modules/nix/linux-builder.nix).
    # grepped nix-darwin modules/nix/linux-builder.nix for gcroot/keys/
    # add-root — no option exists → this prepend.
    # Warns at eval once mkRunBuilder passes --add-root (upstreamRootsBuilderKeys);
    # then delete this block. It stays ON until then: a second root is harmless, and
    # a false match must not bring the 2026-12-03 failure back. A change that stops
    # storing the keys instead is not detected.
    warnings = lib.optional upstreamRootsBuilderKeys "modules/darwin/nix.nix: nixpkgs' run-builder now roots its keys share; delete the linux-builder gcroot prepend.";
    launchd.daemons.linux-builder.script = lib.mkIf config.local.linuxBuilder.enable (
      lib.mkBefore ''
        if [ -r keys/builder_ed25519.pub ]; then
          keysTmp=$(${pkgs.coreutils}/bin/mktemp -d)
          ${pkgs.coreutils}/bin/install -Dm444 keys/builder_ed25519.pub "$keysTmp/keys/builder_ed25519.pub"
          ${config.nix.package}/bin/nix-store --add-root /nix/var/nix/gcroots/linux-builder-keys \
            --realise "$(${config.nix.package}/bin/nix-store --add "$keysTmp/keys")" >/dev/null \
            || echo "linux-builder: could not root the keys share" >&2
          ${pkgs.coreutils}/bin/rm -rf "$keysTmp"
        fi
      ''
    );
  };
}

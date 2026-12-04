# Single source of truth for the nix-ld runtime library set — the shared
# libraries that dynamically-linked, NON-Nix binaries (VS Code Server, prebuilt
# language servers, downloaded toolchains) expect to find at runtime.
#
# A `pkgs`-taking function so every consumer imports the SAME list and they
# never drift. Two consumers:
#   modules/nixos/core.nix          → programs.nix-ld.libraries (NixOS hosts)
#   packages/devcontainer-image.nix → NIX_LD_LIBRARY_PATH / LD_LIBRARY_PATH (distroless image)
#
# Widen HERE and both follow — this is the one place that grows if a future
# foreign binary needs a new library, instead of a per-soname shim in any consumer.
# Widening it also FIRES CI: `modules/_lib/**` is a path filter in
# build-devcontainer.yml, warm-raspberry-cache.yml and build-installers.yml. It was
# missing from the first of those all along (ADR-009 §9b, fixed 2026-10-02).
#
# WHY `modules/_lib/`: import-tree (a pinned input) documents the `/_` convention for
# helper code that "shouldn't be auto-imported" (its dendritic guide, § "The `/_`
# Convention"). Rejected: a top-level `lib/` (no pinned input backs it) and
# `modules/nixos/` (`packages/ → modules/nixos/` would cross a fenced layer).
#
# NOT auto-imported, and the underscore is MECHANICAL, not decorative: flake.nix's
# `.match` ACCUMULATES with import-tree's default `nixFilter`
# (`andNot (hasInfix "/_") …`) rather than replacing it. MEASURED 2026-10-02: a probe
# at `modules/_lib/parts/probe.nix` that DID satisfy the `.match` regex was still not
# loaded, so only the `/_` filter can account for it. Imported by hand by the two
# consumers above; treefmt and `ast-grep scan` still cover it.
pkgs: with pkgs; [
  stdenv.cc.cc # libstdc++.so.6, libgcc_s.so.1
  glibc
  zlib
  openssl
  curl
  util-linux
  libGL
]

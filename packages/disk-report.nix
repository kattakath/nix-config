# `disk-report` — a READ-ONLY account of where this Mac's disk went: per item of 1 GiB or
# more, WHERE / WHAT (category) / RECLAIM (an upper bound) / RISK (safe, ask, keep), plus
# the APFS volume table, container free space, purgeable space, local snapshots, Nix dead
# paths, Docker's reclaimable figure, cloud placeholders and sparse VM images. `--deep`
# walks deeper; `--json` for machines; `--redact` hides names under client folders,
# Documents, Desktop and the cloud roots. It has no flag that frees a byte, by
# construction: checks.<system>.disk-report-read-only scans this file and the script.
#
# The walk is NOT ours. dua-cli (nixpkgs `dua`) does it, run twice: plain, and with
# `--deduplicate-apfs-clones`, which counts a fully shared APFS clone once across the run
# (measured 2026-12-03 on a 64 MiB `cp -c` pair: 128 MiB plain, 64 MiB deduplicated). It
# walked the whole home dir (480 GB) in ~10 s. Ours is only the glue: the generic
# category/risk rules, the FDA probe, the cloud-placeholder scan (lstat flags, never an
# open), and the volume/snapshot/Nix/Docker/simulator probes.
#
# no community tool owns this (searched: dust, gdu, dua-cli, diskus, ncdu, nix-du,
# nix-tree, Mole, mac-cleanup-py, Pearcleaner): the walkers MEASURE and say nothing about
# risk; the cleaners ship a code path that frees files, which this tool must not have.
# - Mole (tw93/Mole, `mo analyze` + a dry-run of its cleaner): not in nixpkgs (nixpkgs
#   `mole` is an SSH tunnel tool), and its cleaner/purge subcommands free files;
#   mac-cleanup-py frees files by design; Pearcleaner is an app uninstaller.
#   DaisyDisk / GrandPerspective are GUI-only.
# - Purgeable is Foundation's NSURLVolumeAvailableCapacityForImportantUsageKey minus the
#   container's free space (via osascript's ObjC bridge); no CLI exposes the Storage
#   settings' own category split.
# - gdu 5.39.0 (pinned): `--exclusive-size` (APFS private size, the true "deleting this
#   frees N") is "Linux only"; dundee/gdu#729 adds macOS but merged 2026-11-12, after
#   that release. RETIRE the upper-bound RECLAIM when a gdu with it reaches nixpkgs:
#   switch the walk to `gdu --exclusive-size -o -`.
# - dust: shared extents are still counted per file (bootandy/dust#590, open).
# - ncdu (Homebrew, hosts/macos.nix): interactive, no clone handling, and like every
#   walker it silently drops what TCC denies; kept for browsing, not used here.
# - nix-du: sizes LIVE roots, not dead paths; nix-tree: an interactive closure viewer.
#
# Category, risk and the per-item `cleaner` live in ONE data file, disk-report-rules.toml,
# not in the script: the read-only check scans the script and this file as CODE, and the
# rules file holds the command strings the report prints for approval. The Nix store
# cleaner's retention comes from ../modules/_lib/store-retention.nix, the same values the
# nightly launchd daemon runs with, so neither file restates them.
#
# RECLAIM math (the 2026-12-11 landscape audit, disk-report-test.py `gap N:` cases):
# - an item's reclaim is its size minus the APFS clone share held elsewhere; a residual row
#   nets out its own clone share; a rule's `reclaim = "none"` (code-sign clones, stateful
#   AVDs) reports 0 whatever the size.
# - Nix dead bytes are hard-link-aware: an inode counts only when every link outside
#   `.links` is in the dead set (`shared_with_live` reports the rest).
# - CoreSimulator reclaim is the unavailable devices' `dataPathSize` (`simctl list devices
#   -j`); a same-version runtime tie keeps the build `simctl runtime match list` chooses.
# - Rule fields beyond category/risk/cleaner: `reclaim`, `min_age_days` (a per-job cleaner is
#   offered only when nothing under it changed for that long), `[gcroots]`, `simdevices`.
# - The keep list ($DISK_REPORT_KEEP_PATHS or `keep = [...]` in the rules file above) covers
#   everything BELOW a kept path, so no narrower rule offers a cleaner inside it.
# - KNOWN LIMITATION: the stale-gcroot list goes by age alone (older than the store
#   retention's keepSince); it cannot tell a root outside the current config, and with a
#   3-day window it lists dozens of week-old auto roots. Information only; no tuning yet.
{
  lib,
  writers,
  writeText,
  dua,
}:
let
  retention = import ../modules/_lib/store-retention.nix;
  rules = writeText "disk-report-rules.toml" (
    lib.replaceStrings [ "@keep@" "@keepSince@" ] [ (toString retention.keep) retention.keepSince ] (
      builtins.readFile ./disk-report-rules.toml
    )
  );
in
writers.writePython3Bin "disk-report"
  {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  }
  (
    lib.replaceStrings [ "@dua@" "@rules@" ] [ (lib.getExe dua) "${rules}" ] (
      builtins.readFile ./disk-report.py
    )
  )

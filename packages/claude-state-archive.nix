# `claude-state-archive` — age-encrypted, streamed archives of Claude Code state (the
# recovery study's § 3, 2026-12-03): a sealed archive per finished month, kept forever, and
# one month-to-date archive rewritten each run, per profile, into a Drive folder reached
# through a hand-placed symlink. The design, the keep set and the exit codes are the
# script's docstring (./claude-state-archive.py). modules/home/claude-state-archive.nix
# renders the config and runs it daily; checks.<system>.claude-state-archive-fixture runs
# it against synthetic trees with a throwaway age identity.
#
# no community tool owns this (probed the pinned nixpkgs 2026-12-04: restic 0.19.1, rustic
# 0.11.4, kopia 0.23.1, borgbackup 1.4.5, rclone 1.76.0, duplicity 3.0.7, bupstash 0.12.0;
# no `age-backup` attr). restic, rustic, kopia and borg key the repo with a PASSWORD, and
# rclone crypt is password-based too: a second crypto system and a second secret to keep.
# duplicity is public-key but GnuPG only (its crypto is duplicity/gpg.py), and the YubiKey
# here is an age PIV identity, not an OpenPGP card. bupstash uses its own key files
# (`new-key`, `new-sub-key`): again a second key system. The study weighed them at ~2x and
# they still lost (§ 3 "Rejected format"): monthly sealing already avoids re-upload, and age
# recipients reuse the agenix recovery roots. RETIRE this if one gains age recipients.
#
# age-plugin-yubikey is on PATH because age needs the plugin to ENCRYPT to an
# `age1yubikey1…` recipient; the device itself is needed only to decrypt.
{
  lib,
  writers,
  writeShellApplication,
  writeText,
  age,
  age-plugin-yubikey,
  zstd,
  gnutar,
  rclone,
  # The rendered JSON config (a path), or null: the bare package then needs --config and
  # refuses to run without it, so it never chooses a tree by itself.
  archiveConfig ? null,
  # The command's name. A snapshot set gets its own (drive-critical), so its `--accept`
  # reads as what it is and two instances can share home.packages.
  name ? "claude-state-archive",
}:
let
  script = writers.writePython3Bin "claude-state-archive-run" {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./claude-state-archive.py);
  cfgArg = lib.optionalString (
    archiveConfig != null
  ) "--config ${writeText "claude-state-archive.json" (builtins.toJSON archiveConfig)}";
in
writeShellApplication {
  inherit name;
  # GNU tar, not bsdtar: --null -T - --no-recursion --ignore-failed-read, and the restore's
  # --keep-newer-files (docs/new-mac-runbook.md).
  runtimeInputs = [
    age
    age-plugin-yubikey
    zstd
    gnutar
    # A snapshot set's source (a local tree or Drive); the sealed+MTD profiles never call it.
    rclone
  ];
  text = ''
    exec ${script}/bin/claude-state-archive-run ${cfgArg} "$@"
  '';
}

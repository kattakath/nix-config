# Keep the Tor Browser profile out of Time Machine.
#
# Upstream-first: grepped nix-darwin/modules and home-manager/modules for
#   tmutil | TimeMachine | time-machine | SkipPaths | ExcludeByPath | addexclusion
# — zero hits; neither input models Time Machine exclusions. Apple's `tmutil` is the
# off-the-shelf tool; this module only calls it.
#
# PRE-EMPTIVE, not a fix: on 2026-10-06 the Mac had no Time Machine destination, so
# nothing had leaked. A destination added later would capture the profile on its first
# backup. Story: docs/map/modules-home.md § tor-browser-backup-exclusion.nix.
#
# NOT COVERED, by operator decision that day: Spotlight content-indexes ~/Downloads,
# and the unified log records the launch (~23.5 h retention). This narrows backups only.
#
# `tmutil addexclusion` on a path needs NO privilege (verified as the login user), so
# there is deliberately no sudo: if macOS ever needs elevation, this must FAIL VISIBLY.
# `/usr/bin/tmutil` by absolute path: Nix's coreutils shadow BSD tools on PATH.
# Idempotent and non-fatal: the profile dir does not exist until Tor Browser first runs,
# and activation must never break on that.
{
  config,
  lib,
  osConfig ? { },
  ...
}:
let
  # HOST SCOPE: `macos` only — `tmutil` exists on no Linux host and the path is
  # macOS-shaped. The shared gate (../_lib/is-macos-host.nix) also excludes a Tart
  # darwin guest, and yields false where there is no OS parent at all.
  isMacosHost = import ../_lib/is-macos-host.nix osConfig;

  # Built from config.home.homeDirectory, never a /Users/<name> literal in a Nix
  # value (ast-grep nix-hardcoded-home-path enforces this).
  profileDir = "${config.home.homeDirectory}/Library/Application Support/TorBrowser-Data";
in
{
  home.activation = lib.mkIf isMacosHost {
    torBrowserBackupExclusion = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      dir=${lib.escapeShellArg profileDir}
      if [ -d "$dir" ]; then
        /usr/bin/tmutil addexclusion "$dir" \
          && echo "tor-browser: excluded from Time Machine → $dir" >&2 \
          || echo "tor-browser: tmutil addexclusion FAILED for $dir (not fatal)" >&2
      else
        echo "tor-browser: profile absent — nothing to exclude yet ($dir)" >&2
      fi
    '';
  };
}

# mkService (spec O2, decided 2026-12-31 in Phase 0 Task 3): one service description,
# rendered per platform. `exec` is an argv list, so it maps 1:1 onto modular services'
# `process.argv` if nix-darwin ever ships a launchd consumer for them.
#
# `darwin` returns a home-manager `launchd.agents.<name>` value. The `nixos` half
# (`systemd.services.<name>`) lands with its first consumer (nix-torrent's server role,
# Phase 2): with no caller it would be untested surface.
{
  darwin =
    {
      # The agent name; its launcher (arg0, as BTM shows it) is `nix-<name>`.
      name,
      exec,
      shell,
      keepAlive,
      log,
      restartTriggers ? [ ],
    }:
    {
      # REQUIRED: home-manager renders no plist without it.
      enable = true;
      # Explicit, because a capsule may not assume modules/home/launchd-launcher.nix.
      waitForNixStore = false;
      launcher = {
        name = "nix-${name}";
        inherit shell;
      };
      inherit restartTriggers;
      config = {
        ProgramArguments = exec;
        RunAtLoad = true;
        KeepAlive = keepAlive;
        ThrottleInterval = 30;
        ProcessType = "Background";
        StandardOutPath = log;
        StandardErrorPath = log;
      };
    };
}

# `torrent-policy-render` and `torrent-policy-run` — the torrent stack's qbit_manage policy job
# (torrent-ops design, rev 4). One Python file holds both (packages/torrent-policy-render.py:
# the policy schema, the exit codes and the config it renders); this wrapper bakes in the Web UI
# port, the expected save path, the log file, the qbit_manage binary and the policy path, so a caller runs plain
# `torrent-policy-run [--dry-run]` (the agent and the plugin's `policy dry-run` both do).
#
# The policy is `~/.config/nix-config/torrent-policy.json`, an operator-made symlink into Drive:
# no path to it is a literal here ($HOME is expanded at run time). The log file comes from the
# module (beside the other agents' logs), never into a repo. "$@" comes last so a test or the plugin can
# pass --dry-run.
#
# UPSTREAM FIRST: qbit_manage IS the off-the-shelf tool (nixpkgs `qbit-manage`, 5.0.0); this
# package only renders its config from the operator's policy and refuses to run unvalidated.
# Python stdlib only.
{
  lib,
  writers,
  writeShellApplication,
  symlinkJoin,
  qbit-manage,
  webuiPort,
  savePath,
  logFile,
  # [{ app; port; config; }]: `--probe` args for the hourly health check (config is relative to
  # $HOME, "" for jackett); empty = v1 behaviour, no probe.
  probes ? [ ],
}:
let
  script = writers.writePython3Bin "torrent-policy-py" {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./torrent-policy-render.py);
  render = writeShellApplication {
    name = "torrent-policy-render";
    text = ''
      exec ${lib.getExe script} "$@"
    '';
  };
  probeArgs = lib.concatMapStrings (
    p:
    "  --probe ${lib.escapeShellArg "${p.app}=${toString p.port}:"}${
        lib.optionalString (p.config != "") ''"$HOME/"${lib.escapeShellArg p.config}''
      } \\\n"
  ) probes;
  run = writeShellApplication {
    name = "torrent-policy-run";
    text = ''
      exec ${lib.getExe script} run \
        --policy "$HOME/.config/nix-config/torrent-policy.json" \
        --webui-port ${toString webuiPort} \
        --expected-save-path "$HOME/"${lib.escapeShellArg savePath} \
        --qbit-manage ${lib.getExe qbit-manage} \
        --log-file ${lib.escapeShellArg logFile} \
        ${probeArgs}"$@"
    '';
  };
in
symlinkJoin {
  name = "torrent-policy";
  paths = [
    render
    run
  ];
  meta.mainProgram = "torrent-policy-run";
}

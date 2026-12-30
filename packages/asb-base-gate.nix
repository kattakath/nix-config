# `asb-base-gate <checkout> <bot-email>`: the asb-<name> launcher's pre-exec gate
# (modules/home/agent-sandbox.nix). Its own package so checks.<system>.asb-base-gate-fixture
# runs the very script the launcher execs. Header of asb-base-gate.sh says what it refuses.
{
  writeShellApplication,
  git,
  gawk,
  gnugrep,
  coreutils,
  gnused,
}:
writeShellApplication {
  name = "asb-base-gate";
  runtimeInputs = [
    git
    gawk
    gnugrep
    coreutils
    gnused
  ];
  text = builtins.readFile ./asb-base-gate.sh;
}

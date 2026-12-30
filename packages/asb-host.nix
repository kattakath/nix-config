# `asb-host run [claude args]`: the asb-<name> launcher's host side (supervise the sandbox,
# then scan and push the worker's branch). Header of asb-host.sh says what and why.
# ciWatchScripts: the pinned ci-watch plugin's scripts/ (ci-gates + lit-scan.sh), so the host
# runs the same leak gates ci-land runs.
{
  writeShellApplication,
  ciWatchScripts,
  git,
  gh,
  gitleaks,
  gawk,
  jq,
  gnugrep,
  gnused,
  coreutils,
  findutils,
}:
writeShellApplication {
  name = "asb-host";
  runtimeInputs = [
    git
    gh
    gitleaks
    gawk
    gnugrep
    gnused
    coreutils
    findutils
    jq
  ];
  runtimeEnv = {
    CI_GATES = "${ciWatchScripts}/ci-gates";
    LIT_SCAN = "${ciWatchScripts}/lit-scan.sh";
  };
  text = builtins.readFile ./asb-host.sh;
}

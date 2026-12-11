# `grok-sandbox-install` — validates a rendered ~/.grok/sandbox.toml and installs it as a plain
# file, smoke-testing the profile only when the bytes change (ADR-025 phase 2). The logic and
# its rationale live in grok-sandbox-install.py; packages/grok-sandbox-install-test.py drives
# this build with a stub `grok`.
#
# no community tool owns this (searched nixpkgs: grok sandbox, sandbox.toml); it validates Grok's
# own profile schema, like grok-ask-hook beside it.
{
  runCommand,
  python3,
}:
runCommand "grok-sandbox-install"
  {
    meta.description = "Validate and install a Grok sandbox profile file";
  }
  ''
    mkdir -p $out/bin
    {
      echo '#!${python3}/bin/python3 -I'
      cat ${./grok-sandbox-install.py}
    } > $out/bin/grok-sandbox-install
    chmod +x $out/bin/grok-sandbox-install
  ''

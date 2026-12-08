# THE CLI CONTRACT: the machine-readable surface of `secret` and `totp` that other
# repos build against (the totp plugin's guard and SKILL in kattakath/skills).
# Rendered to <secret-out>/share/keychain-secrets/contract.json, in the SAME store
# path as bin/secret, so a consumer resolves it as
#   $(dirname $(dirname $(realpath $(type -P secret))))/share/keychain-secrets/contract.json
# and never through a mutable XDG path.
#
# Built from the one-binding files (passed in by ./flake-module.nix / ./module.nix),
# so a pattern, a prefix or a clear time has ONE home. The verb and flag lists are
# the declared surface of ./packages/{secret,totp}.nix; ./checks/totp-cli.nix fails
# if a flag listed here is missing from the built `totp`. No values, no item names.
{
  servicePattern,
  envPattern,
  reservedPrefixes,
  clipboard,
}:
assert reservedPrefixes != { };
let
  internalVerbs = [
    "__gen"
    "__exec"
    "__mirror"
  ];
in
{
  schema = 1;
  bins = [
    "secret"
    "set-secret"
    "totp"
    "oathtool"
    "pb-conceal"
  ];
  inherit servicePattern envPattern reservedPrefixes;
  noExportPrefixes = builtins.attrNames reservedPrefixes ++ [ "pw:" ];
  secret = {
    verbs = [
      "set"
      "reveal"
      "rm"
      "ls"
      "list"
      "exec"
      "copy"
      "clip"
      "-c"
      "fp"
      "fingerprint"
      "bind"
      "unbind"
      "adopt"
      "load"
    ];
    printVerbs = [ "reveal" ];
    fencedVerbs = [
      "exec"
      "copy"
      "clip"
      "-c"
      "reveal"
      "bind"
      "adopt"
    ];
    fencedCaller = {
      bin = "totp";
      argv1 = internalVerbs;
    };
  };
  totp = {
    verbs = [
      "add"
      "code"
      "exec"
      "ls"
      "list"
      "rm"
      "doctor"
    ];
    inherit internalVerbs;
    flags = {
      add = [
        "--from-clipboard"
        "--force"
        "--mirror"
      ];
      code = [
        "--print"
        "--no-clip"
      ];
      rm = [ "--yes" ];
    };
    humanOnlyFlags = [
      "--print"
      "--mirror"
    ];
    destructiveFlags = {
      add = [ "--force" ];
      rm = [ "--yes" ];
    };
    execEnv = "TOTP";
    servicePrefix = "totp:";
    issuerPattern = "[A-Za-z0-9.-]+";
    accountEncoding = "each byte outside [A-Za-z0-9.-] -> _XX (uppercase hex), '_' included; reversible";
  };
  clipboardSeconds = clipboard;
  exitCodes = {
    ok = 0;
    failure = 1;
    usage = 64;
  };
}

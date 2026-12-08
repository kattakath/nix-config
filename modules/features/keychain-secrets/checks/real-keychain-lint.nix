# The one gate ../tests/real-keychain.sh can have: shellcheck. Same shape and the
# same reason as ./grammar-lint.nix (no Keychain in the sandbox, so the test runs on
# a real macOS session; a syntax error must still fail the build). `script` is an
# argument for the capsule-invariant reason stated there.
{
  pkgs,
  script,
}:
pkgs.runCommand "keychain-secrets-real-keychain-lint" { nativeBuildInputs = [ pkgs.shellcheck ]; }
  ''
    shellcheck --shell=bash ${script}
    echo "keychain-secrets tests/real-keychain.sh is shellcheck-clean" > "$out"
  ''

# The ENV half of the index grammar (./packages/set-secret.nix § THE INDEX GRAMMAR):
# a shell identifier, as an ERE body without anchors. ONE binding, passed down by
# ./flake-module.nix and ./module.nix like ./service-pattern.nix. It retired the two
# hand-copied regexes in set-secret (valid_env) and secret (rebind).
"[A-Za-z_][A-Za-z0-9_]*"

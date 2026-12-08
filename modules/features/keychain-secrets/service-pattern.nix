# The SERVICE half of the index grammar (./packages/set-secret.nix § THE INDEX
# GRAMMAR), as an ERE body without anchors. ONE binding: set-secret.nix validates
# with it, and ./checks/totp-cli.nix's stub `secret` enforces the same pattern, so
# a name the real store refuses cannot pass that check (2026-12-08: an '@' account
# passed a stub that validated nothing, then failed on the operator's first enrolment).
"[A-Za-z_][A-Za-z0-9_.:-]*"

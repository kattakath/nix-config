# Single source of truth for the `macos` HOST's ed25519 SSH PUBLIC key
# (/etc/ssh/ssh_host_ed25519_key.pub): the agenix recipient that lets activation
# decrypt every committed secret to /run/agenix/. PUBLIC (safe to commit).
#
# Its own file, like ./operator-key.nix, because it has two readers and
# ./secrets.nix cannot export a binding (its top-level keys must be exactly the
# .age file names):
#   secrets/secrets.nix       → the `macos` recipient on every file
#   modules/parts/checks.nix  → `secrets-host-stanza`, which derives this key's
#                               age stanza tag and requires it in every .age header
#
# Re-checked 2026-08-23 against the live file, after a host-key rotation had
# silently invalidated the previous pin. Verify it again before reusing it on a
# reinstalled Mac (docs/new-mac-runbook.md).
"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMh/Us9PkRc8ZegkaoES6/AZNo10Iw8sxGq9uniLpHOK root@macos.local"

# Single source of truth for the OPERATOR's ed25519 SSH PUBLIC key — the sole
# network login credential across the fleet AND the agenix "keep editable"
# recipient. This is a PUBLIC key (safe to commit; publishing it grants nothing),
# so the secret-free raspberry sdImage embeds it freely.
#
# Imported as a plain string (this file evaluates to the bare key) by every
# consumer, so rotating the key touches ONE file instead of several in lockstep:
#   modules/parts/identity.nix → operatorSshKey → mkNixos specialArgs
#   modules/nixos/core.nix     → users.users.<op>.openssh.authorizedKeys.keys
#   secrets/secrets.nix        → the `operator` agenix recipient
#
# NOT from this file, so edit it BY HAND on rotation: ~/.config/git/allowed_signers
# (git SSH signature trust; hand-placed, see `gpg.ssh.allowedSignersFile` in
# modules/home/default.nix).
#
# After rotation also re-register the pubkey on GitHub as a *Signing* key
# (`gh ssh-key add --type signing …`) — Authentication alone does not verify commits.
"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKzKz1KIVlsRD4uxpG0QgM2SCy4pI+fwjf57U12AH2vY"

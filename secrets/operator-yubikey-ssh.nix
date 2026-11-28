# Single source of truth for the operator's BREAK-GLASS SSH public key: PIV slot 9a
# (authentication) on his YubiKey, ECC P-256, pin-policy once, touch-policy cached
# (2026-11-28). PUBLIC (safe to commit; publishing it grants nothing).
#
# Why it exists: ~/.ssh/id_ed25519 is the only other login on nixpi, so losing the Mac
# meant a physical SD reflash. This key lives on the YubiKey, so a NEW machine reaches
# nixpi with nothing but the key, its PIV PIN and a touch.
#
# Deliberately NOT the default identity: it is never loaded into the agent nor named in
# ~/.ssh/config (OpenSSH offers agent-held keys first, so a default sk/PIV key would
# either never be used or make every background SSH need a touch). Use it explicitly:
#   ssh -I <libykcs11.dylib from nixpkgs yubico-piv-tool> -o IdentitiesOnly=yes …
#
# NOT secrets/operator-key.nix: that key doubles as the agenix `operator` recipient, and
# age takes only ssh-ed25519/ssh-rsa SSH recipients, not this ecdsa key.
#
# Consumer: modules/parts/hosts.nix, nixpi's mkNixos call (the grant is written where the
# host is declared, as operatorSshKey's is).
"ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHtKXPz4Y7hX+DFHvge+XzQKZ2eCAL/JmzX7iKiYGuW9I4ksxB5lj2PKmhc9jiSurzCKPJgxIxBm3mE7k2Q23TM="

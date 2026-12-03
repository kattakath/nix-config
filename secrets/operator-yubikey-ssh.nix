# Single source of truth for the operator's BREAK-GLASS SSH public key: PIV slot 9a
# (authentication) on his YubiKey, ECC P-256, pin-policy once, touch-policy cached
# (2026-11-28). PUBLIC (safe to commit; publishing it grants nothing).
#
# Why it exists: ~/.ssh/id_ed25519 is the only other login on raspberry, so losing the Mac
# meant a physical SD reflash. This key lives on the YubiKey, so a NEW machine reaches
# raspberry with nothing but the key, its PIV PIN and a touch.
#
# Deliberately NOT the default identity: it is never loaded into the agent nor named in
# ~/.ssh/config (OpenSSH offers agent-held keys first, so a default sk/PIV key would
# either never be used or make every background SSH need a touch). Use it explicitly,
# as proven 2026-11-28 (PIV PIN + touch; raspberry accepted "PIV Authentication"):
#   ssh -F /dev/null -o IdentityAgent=none -o IdentityFile=none \
#     -I "$(dirname "$(readlink -f "$(command -v yubico-piv-tool)")")/../lib/libykcs11.dylib" \
#     -o ProxyCommand="cloudflared access ssh --hostname %h" ismail@raspberry.kattakath.com
# IdentityFile=none matters: without it OpenSSH still tries ~/.ssh/id_ed25519 (its default
# file). Do NOT add IdentitiesOnly=yes: with IdentityFile=none it drops the token keys too.
# readlink -f matters too: the Home Manager profile links only bin/, so lib/ is reached
# through the real store path (on a new Mac, `nix shell nixpkgs#yubico-piv-tool` is fine).
#
# NOT secrets/operator-key.nix: that key doubles as the agenix `operator` recipient, and
# age takes only ssh-ed25519/ssh-rsa SSH recipients, not this ecdsa key.
#
# Consumer: modules/parts/hosts.nix, raspberry's mkNixos call (the grant is written where the
# host is declared, as operatorSshKey's is).
"ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHtKXPz4Y7hX+DFHvge+XzQKZ2eCAL/JmzX7iKiYGuW9I4ksxB5lj2PKmhc9jiSurzCKPJgxIxBm3mE7k2Q23TM="

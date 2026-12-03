# `raspberry-wifi-conf` — the platform-neutral half of raspberry-wifi-creds: NUL-delimited
# (ssid, passphrase, security, band, role) records on stdin → a validated
# wpa_supplicant.conf on stdout. The Mac tool (packages/raspberry-provision.nix) feeds it
# from the roster + Keychain; checks.<system>.raspberry-wifi-conf feeds it synthetic
# networks on aarch64-linux and parses every result with the pinned wpa_supplicant itself.
# One derivation, both callers, so the check tests the bytes the card gets.
#
# Python, not bash: the passphrase-to-PMK step is PBKDF2-HMAC-SHA1, and the only shell
# routes (`openssl kdf`, `wpa_passphrase`) take the secret on argv; `wpa_passphrase` is also
# Linux-only in nixpkgs (meta.platforms), so it cannot run on the Mac that writes the card.
# It is the check's independent witness instead.
{ writers }:
writers.writePython3Bin "raspberry-wifi-conf" {
  # W503: black-style operator-first continuation lines (the FREQ_5 table).
  flakeIgnore = [ "W503" ];
} (builtins.readFile ./raspberry-wifi-conf.py)

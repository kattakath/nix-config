# The operator's age RECIPIENTS, all PUBLIC (encrypt-only): one home, three readers.
#   ./secrets.nix                         every agenix secret's `operatorKeys`
#   modules/parts/hosts.nix               the Claude state archive's recipients, and the
#                                         drive-critical snapshot's (the same list, into
#                                         iCloud Drive; modules/home/claude-state-archive.nix)
# Moved here from secrets.nix's `let` on 2026-12-04, because that file's top-level keys
# must be exactly the .age file names (agenix -r iterates them; checks.<system>.secrets-sync
# joins them to the directory), so it cannot export a binding for a second reader.
# A recipient change here strands nothing in agenix (`agenix -r` re-keys), but it does
# strand every SEALED Claude archive: re-encrypt those too (docs/new-mac-runbook.md). The
# drive-critical copies (keep-2, monthly) age out by themselves within two months.
let
  # operator (ismail) — ~/.ssh/id_ed25519.pub; NOT backed up (a lost keypair stays lost,
  # docs/new-mac-runbook.md; the YubiKey below is the recovery recipient), kept
  # editable. Single-sourced in ./operator-key.nix (also the fleet's authorizedKeys;
  # that file's header lists every consumer), so a key rotation is one edit there.
  operator = import ./operator-key.nix;
  # The operator's YubiKeys (age-plugin-yubikey, PIV), so a LOST ~/.ssh/id_ed25519 no longer
  # costs these secrets: decrypt with the key instead (docs/secrets-and-keychain.md § Recovery).
  # PUBLIC recipients; the per-device identity STUB (a slot pointer, not a key) stays out of
  # the repo at ~/.config/age/yubikey-agenix-<name>.txt. A spare key is one more entry here,
  # then `agenix -r`. Encrypting to one needs only the plugin on PATH, never the device.
  yubikeys = {
    # PIV retired slot 1, pin-policy once, touch-policy cached (2026-11-28).
    primary = "age1yubikey1qgsdjkq9fm6yvuh3rxxu43dymdr8d03euuscvucglczxk0fpgdz6kjr284a";
  };
  # The SECOND recovery root (2026-12-04): a plain age identity whose secret lives ONLY in the
  # operator's Apple Passwords (iCloud Keychain), entry "age identity: icloudPasswords". It
  # survives the loss of this Mac AND the YubiKey together, needing only the Apple ID. It was
  # generated straight to the clipboard (never printed or written to disk) and pasted there.
  # The AGE-SECRET-KEY line sits in the entry's PASSWORD field; Notes holds the 2 comment lines.
  # To use it: docs/new-mac-runbook.md § "Using the Passwords identity".
  icloudPasswords = "age1c5u3g366rs5eyaln3mchtpreqnt4qp9h0v9w20gmtessdyslwursrtrhga";
in
{
  inherit operator yubikeys icloudPasswords;
  # The full operator set: on EVERY agenix secret, and every Claude archive.
  operatorKeys = [
    operator
    icloudPasswords
  ]
  ++ builtins.attrValues yubikeys;
}

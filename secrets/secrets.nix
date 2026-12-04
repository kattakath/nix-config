# agenix rules — declares each committed .age secret and who may decrypt it.
# Consumed ONLY by the `agenix` CLI (agenix -e/-r), never imported into a system
# config. Recipients are SSH public keys directly (age's SSH support, no
# ssh-to-age step), plus the operator's YubiKeys (age-plugin-yubikey PIV recipients,
# `yubikeys` below) on every file. TWO MODELS live here and the split is 1/4 — assume neither:
# `cloudflared-token.age` ALONE is OPERATOR-ONLY (the operator's keys, never
# decrypted on any host). The other FOUR — both `gh-app-*-key` files,
# `gitlab-runner-token.age` and `chrome-enrollment-token.age` — are
# HOST-DECRYPTED on `macos` at activation, via `age.secrets.*` (hosts/macos.nix,
# modules/darwin/github-runner.nix, modules/darwin/chrome-enterprise.nix), so they
# also carry the `macos` host-key recipient below. A secret added without
# picking a model explicitly is one the host silently cannot decrypt.
#
# Edit / re-key: docs/secrets-and-keychain.md § agenix (the AGENIX_RULES form,
# inside `nix develop`; a bare `agenix -e secrets/<name>.age` fails).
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
  # On EVERY secret, the host-decrypted ones too: it costs nothing (activation still decrypts
  # with the host key; the YubiKey is never attached to it) and lets the operator recover them.
  operatorKeys = [
    operator
    icloudPasswords
  ]
  ++ builtins.attrValues yubikeys;
  # macos host key (/etc/ssh/ssh_host_ed25519_key.pub) — re-checked 2026-08-23
  # (revived github-runner module) since the last pinned value here predated a
  # host-key rotation; verify against the live file before reusing this again.
  macos = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMh/Us9PkRc8ZegkaoES6/AZNo10Iw8sxGq9uniLpHOK root@macos.local";
in
{
  # raspberry's Cloudflare Tunnel connector token (TUNNEL_TOKEN=…). OPERATOR-ONLY: the
  # operator decrypts it on the Mac to plant on the card's FIRMWARE partition (via
  # `nix run .#raspberry-provision -- --token`); raspberry never decrypts it on-device (a fresh
  # SD flash rotates the host key — see the firmware-secrets capsule,
  # modules/features/firmware-secrets/).
  "cloudflared-token.age".publicKeys = operatorKeys;
  # macos self-hosted GitHub Actions runner's GitHub App private key, for the
  # `dontsell-ai` org (modules/darwin/github-runner.nix, local.macosGithubRunner).
  # 2026-08-23: upgraded from a static PAT to a GitHub App — every registration
  # mints a fresh ~1hr installation token from this key rather than using a
  # long-lived bearer credential directly. Org-level registration serves every
  # dontsell-ai repo, not just app. Content is the raw .pem.
  #
  # 2026-09-06: the App behind this key changed. It was "dontsell-ai" (4689619,
  # org-owned, Self-hosted-runners RW only); it is now "ismailkattakath-ci"
  # (`fleetAppId`, hosts/macos.nix) — the SAME App as gh-app-fleet-key below. The old one was retired
  # because ismailkattakath-ci was already installed on dontsell-ai with
  # repos=all, so a second narrower credential for the same job protected
  # nothing that was still unprotected.
  #
  # SO THIS FILE AND gh-app-fleet-key.age NOW HOLD IDENTICAL KEY MATERIAL, and
  # that is deliberate, not duplication to clean up: an agenix secret has ONE
  # owner, and the two consumers run as different users — this one is owned by
  # root (the bare-metal launchd DAEMONS read it as root and drop to
  # `_github-runner-NN` to run jobs — modules/darwin/github-runner.nix § PRIVILEGE
  # SPLIT), the other by the login user (the Tart USER AGENTS, which need a GUI
  # session for Virtualization.framework). The Tart twin has NOT had that split
  # yet: its key is still readable by the uid its agents run as — an open
  # follow-up, not an oversight here. Rotating the App key means re-encrypting BOTH,
  # with `age -R` and a recipient-tag check — never `agenix -e`.
  "gh-app-dontsell-ai-key.age".publicKeys = operatorKeys ++ [ macos ];
  # The fleet-wide CI GitHub App ("ismailkattakath-ci", `fleetAppId` in hosts/macos.nix, PUBLIC
  # so it installs beyond its owning personal account) — ONE key serves every
  # install: kattakath + a client org + dontsell-ai and the personal
  # account. Powers local.tart.githubRunners.* — the ephemeral Tart-VM-per-job
  # runners (modules/features/tart-vms/github-runner.nix). Same
  # model as the dontsell key above: HOST-decrypted at activation. Content is
  # the raw .pem.
  #
  # 2026-09-06: this App REPLACED both "kattakath-fleet-ci" (4845230) and the
  # org-owned Actions bot "kattakath-ci" (4243998). Its permissions are the
  # union of those roles — Repository Contents/Pull-requests/Actions RW +
  # Metadata R, Organization Self-hosted-runners RW; Administration was
  # deliberately NOT granted (only repo-scoped runner registration needs it,
  # and every lane is org-scoped).
  #
  # SPLIT 2026-09-06 — agenix and the org secret are now DIFFERENT App keys.
  # The App issues up to TWO private keys; both authenticate as that App, and
  # each is revocable without touching the other:
  #   agenix (this file + gh-app-dontsell-ai-key)  pub-sha256 inRKykzB+W3Ppu…
  #   kattakath org secret CI_BOT_APP_PRIVATE_KEY  pub-sha256 QXTEhxCXS1TgXP…
  # (public-half digests, safe to record — they are how you confirm a rotation
  # landed without ever reading key material.)
  #
  # So rotating ONE side is now one download + one API write, not both places
  # at once. What the split does NOT change: App permissions are App-GLOBAL,
  # so either key still carries the full permission set on every installation.
  # This buys independent REVOCATION, not reduced blast radius.
  #
  # At two keys the App is at its ceiling: a future rotation must DELETE one
  # before generating its replacement.
  # The name is unchanged from the file's creation ("fleet key") because the
  # role is unchanged; only the App behind it moved.
  "gh-app-fleet-key.age".publicKeys = operatorKeys ++ [ macos ];
  # The macos GitLab runner's glrt- authentication token (runner
  # named by gitlabRunner.runnerName in hosts/macos.nix), for local.tart.gitlabRunner
  # (modules/features/tart-vms/gitlab-runner.nix): HOST-decrypted at
  # activation → the agent renders gitlab-runner's config.toml from it at
  # start, so the token lives only here and in the runner's 0600 runtime
  # config. Minted once via `gitlab-runner register`; rotating = re-register,
  # re-encrypt. Content is the bare token, one line.
  "gitlab-runner-token.age".publicKeys = operatorKeys ++ [ macos ];
  # Chrome Enterprise Core's browser ENROLLMENT token (local.chromeEnterprise,
  # modules/darwin/chrome-enterprise.nix): HOST-decrypted at activation and linked
  # to the one path Chrome reads without an MDM. It enrolls a browser into the
  # token's organizational unit and is not a login credential, but anyone holding
  # it can enroll a browser into the tenant, so it stays out of the store. Minted
  # in the Admin console (Chrome browser > Tokens); ONE active token per unit, so
  # rotating = revoke there, copy the new one, re-encrypt. An already-enrolled
  # browser keeps working across a rotation — it holds its own device token.
  # Content is the bare token, one line.
  "chrome-enrollment-token.age".publicKeys = operatorKeys ++ [ macos ];
}

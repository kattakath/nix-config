# agenix rules — declares each committed .age secret and who may decrypt it.
# Consumed ONLY by the `agenix` CLI (agenix -e/-r), never imported into a system
# config. Recipients are SSH public keys directly (age's SSH support, no
# ssh-to-age step), plus the operator's YubiKeys (age-plugin-yubikey PIV recipients,
# `yubikeys` in ./operator-recipients.nix) on every file. Every file here is
# HOST-DECRYPTED on `macos` at activation, via `age.secrets.*` (hosts/macos.nix,
# modules/darwin/chrome-enterprise.nix, modules/features/wg-egress), so each
# also carries the `macos` host-key recipient below; a secret added without it is one
# the host silently cannot decrypt. (The one OPERATOR-ONLY file, raspberry's tunnel
# token `cloudflared-token.age`, was retired 2026-12-10: the cf-tunnel state holds that
# token, and `cf-tunnel-token` reads it from there.)
#
# Edit / re-key: docs/secrets-and-keychain.md § agenix (the AGENIX_RULES form,
# inside `nix develop`; a bare `agenix -e secrets/<name>.age` fails).
let
  # The operator's recipients (the ssh key, the YubiKeys, the Apple Passwords identity) live
  # in ./operator-recipients.nix, which the Claude state archive reads too. On EVERY secret,
  # the host-decrypted ones too: it costs nothing (activation still decrypts with the host
  # key; the YubiKey is never attached to it) and lets the operator recover them.
  inherit (import ./operator-recipients.nix) operatorKeys;
  # The `macos` host key, single-sourced in ./macos-host-key.nix (checks.nix reads it too).
  macos = import ./macos-host-key.nix;
  # UNIFORM BY CONSTRUCTION: every committed secret is host-decrypted on `macos` at
  # activation, so every file gets the same set. A per-file `publicKeys` line could drop
  # `macos` and leave a secret the host silently cannot decrypt; a list cannot.
  # checks.<system>.secrets-host-stanza then proves each ciphertext's HEADER agrees.
  hostDecrypted = name: {
    inherit name;
    value.publicKeys = operatorKeys ++ [ macos ];
  };
in
builtins.listToAttrs (
  map hostDecrypted [
    # The "ismailkattakath-ci" GitHub App private key. NO CONSUMER since 2026-12-10: its
    # reader, the bare-metal `dontsell-ai` runner lane (local.macosGithubRunner), was
    # retired (docs/macvm-readd-runbook.md restores it). hosts/macos.nix keeps the
    # `age.secrets` declaration pending the operator's revoke decision. The history below
    # is the lane's, kept for a restore.
    #
    # 2026-08-23: upgraded from a static PAT to a GitHub App — every registration
    # mints a fresh ~1hr installation token from this key rather than using a
    # long-lived bearer credential directly. Org-level registration serves every
    # dontsell-ai repo, not just app. Content is the raw .pem.
    #
    # 2026-09-06: the App behind this key changed. It was "dontsell-ai" (4689619,
    # org-owned, Self-hosted-runners RW only); it is now the fleet-wide CI App
    # "ismailkattakath-ci" (PUBLIC so it installs
    # beyond its owning personal account). The old one was retired because
    # ismailkattakath-ci was already installed on dontsell-ai with repos=all, so a
    # second narrower credential for the same job protected nothing that was still
    # unprotected. That App REPLACED both "kattakath-fleet-ci" (4845230) and the
    # org-owned Actions bot "kattakath-ci" (4243998). Its permissions are the union
    # of those roles — Repository Contents/Pull-requests/Actions RW + Metadata R,
    # Organization Self-hosted-runners RW; Administration was deliberately NOT
    # granted (only repo-scoped runner registration needs it, and every lane is
    # org-scoped).
    #
    # Owned by root: the bare-metal launchd DAEMONS read it as root and dropped to
    # `_github-runner-NN` to run jobs (the retired module's § PRIVILEGE SPLIT). Until 2026-12-10 a login-user twin, gh-app-fleet-key.age, held the
    # SAME key material for the Tart GitHub lane; it was retired with that lane
    # (docs/macvm-readd-runbook.md), so this is now the only agenix copy. Rotate it
    # with `age -R` and a recipient-tag check — never `agenix -e`.
    #
    # SPLIT 2026-09-06 — agenix and the org secret are DIFFERENT App keys.
    # The App issues up to TWO private keys; both authenticate as that App, and
    # each is revocable without touching the other:
    #   agenix (this file)                           pub-sha256 inRKykzB+W3Ppu…
    #   kattakath org secret CI_BOT_APP_PRIVATE_KEY  pub-sha256 QXTEhxCXS1TgXP…
    # (public-half digests, safe to record — they are how you confirm a rotation
    # landed without ever reading key material.)
    #
    # So rotating ONE side is one download + one API write, not both places at
    # once. What the split does NOT change: App permissions are App-GLOBAL, so
    # either key still carries the full permission set on every installation.
    # This buys independent REVOCATION, not reduced blast radius.
    #
    # At two keys the App is at its ceiling: a future rotation must DELETE one
    # before generating its replacement.
    "gh-app-dontsell-ai-key.age"
    # The macos GitLab runner's glrt- authentication token (runner
    # named by gitlabRunner.runnerName in hosts/macos.nix), for local.tart.gitlabRunner
    # (modules/features/tart-vms/gitlab-runner.nix): HOST-decrypted at
    # activation → the agent renders gitlab-runner's config.toml from it at
    # start, so the token lives only here and in the runner's 0600 runtime
    # config. Minted once via `gitlab-runner register`; rotating = re-register,
    # re-encrypt. Content is the bare token, one line.
    "gitlab-runner-token.age"
    # Chrome Enterprise Core's browser ENROLLMENT token (local.chromeEnterprise,
    # modules/darwin/chrome-enterprise.nix): HOST-decrypted at activation and linked
    # to the one path Chrome reads without an MDM. It enrolls a browser into the
    # token's organizational unit and is not a login credential, but anyone holding
    # it can enroll a browser into the tenant, so it stays out of the store. Minted
    # in the Admin console (Chrome browser > Tokens); ONE active token per unit, so
    # rotating = revoke there, copy the new one, re-encrypt. An already-enrolled
    # browser keeps working across a rotation — it holds its own device token.
    # Content is the bare token, one line.
    "chrome-enrollment-token.age"
    # wg-egress role keys (modules/features/wg-egress, ADR-023): one per ROLE, never a place.
    # Content is exactly two lines from the provider's conf, `PrivateKey = …` and
    # `Address = …`; the launcher renders the rest at start. Sealed by the operator.
    "wg-scrape.age"
    "wg-mail.age"
    "wg-torrent.age"
    # The label map: one `sN = host:port` line per opaque roster label (operator data: which
    # server is which label stays out of the repo).
    "wg-endpoints.age"
  ]
)

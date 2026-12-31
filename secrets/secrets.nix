# agenix rules — declares each committed .age secret and who may decrypt it.
# Consumed ONLY by the `agenix` CLI (agenix -e/-r), never imported into a system
# config. Recipients are SSH public keys directly (age's SSH support, no
# ssh-to-age step), plus the operator's YubiKeys (age-plugin-yubikey PIV recipients,
# `yubikeys` in ./operator-recipients.nix) on every file. Every file here is
# HOST-DECRYPTED on `macos` at activation, via `age.secrets.*` (hosts/macos.nix,
# modules/darwin/chrome-enterprise.nix, the nix-egress lego's server module), so each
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
    # wg-egress role keys (the nix-egress lego, ADR-023): one per ROLE, never a place.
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

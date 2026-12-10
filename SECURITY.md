# Security Policy

## Reporting a vulnerability

If you find a security issue in this repository, please report it privately rather than opening a public issue.

- Preferred: open a [GitHub private security advisory](https://github.com/kattakath/nix-config/security/advisories/new).
- Alternatively, email **8927166+ismailkattakath@users.noreply.github.com**.

Please include enough detail to reproduce the issue. I'll acknowledge the report and work with you on a fix and disclosure timeline.

## Secrets model

This is infrastructure configuration, so how secrets are handled matters. The design principle is that **nothing sensitive is ever stored in plaintext in Nix or git** — the Nix store is world-readable, so a literal in a `.nix` file is effectively public.

- **System / service credentials** are committed **encrypted** with [agenix](https://github.com/ryantm/agenix) — recipients declared in `secrets/secrets.nix` (pure age/SSH, no `ssh-to-age`), ciphertext in `secrets/*.age`. The plaintext never touches git or the world-readable store. The full list is `secrets/secrets.nix`:
  - `secrets/gh-app-dontsell-ai-key.age` and `secrets/gh-app-fleet-key.age` (the same GitHub **App** RS256 private key, owned by root for the runner daemons and by the login user for the Tart agents), plus `secrets/gitlab-runner-token.age` — the `macos` self-hosted runners' credentials, encrypted to the operator **plus the `macos` SSH host key**, so they *are* host-decrypted at activation into root-only `/run/agenix/<name>` files. That trade-off is safe here for the reason it wasn't on `raspberry`: `macos` is a persistent machine whose host key isn't reflashed, and the keys never leave it. The App key only mints short-lived (~1 h) installation tokens for runner registration, so **no long-lived PAT sits behind the runners**. (The operator's own CLI and IaC tokens are personal tokens; see below.)

  (agenix replaced sops-nix on 2026-07-08.)
- **`raspberry`'s Cloudflare Tunnel connector token** is in no file in git. The tunnel's OpenTofu state (encrypted at rest) holds it, and the one reader, `cf-tunnel-token`, writes it to a 0600 file for planting on the SD card's FAT `FIRMWARE` partition, from where `raspberry` copies it into a root-only `/run` file at boot. It is **never** host-decrypted on `raspberry`: a fresh SD flash rotates the host key, which would kill the only remote path in. It rotates in place with `cf-tunnel-rotate`, and nothing prints it. (An operator-only agenix vault held a second copy until 2026-12-10.)
- **Personal tokens** (GitHub, Hugging Face, Docker, etc.) never enter Nix or git. They live in the macOS login Keychain or are established via one-time CLI logins.
- **Binary cache (Cachix):** the public `kattakath` cache is consumed **read-only** by every host and the devcontainer — consumers hold only the substituter URL and public key, never a token. The write credential exists in exactly two places: a GitHub Actions secret used by CI to push build outputs, and the operator's macOS login Keychain for ad-hoc local pushes. It is never present in Nix, in git, or on any consumer as a substitution credential.

If you believe any of the above assumptions has been violated (a committed secret, an over-scoped credential, a token that reached a consumer), please report it via the channels above.

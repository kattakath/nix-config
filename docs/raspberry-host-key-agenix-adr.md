# ADR-022: a stable host key for `raspberry`, injected at flash time; agenix for its monitoring credentials

**Status: DECIDED 2026-12-28** (proposed 2026-12-10; operator choices recorded below; not
built yet, scheduled for the fleet-pristine plan's iteration 2). Build only after a spare-card
rehearsal or a nixosTest settles the weakest assumptions. Relates to ADR-004 (secrets recovery) and
ADR-021 (Zero Trust access: this closes its trust-on-first-use gap after a reflash).

## Context

- `raspberry` receives four secrets as plaintext files on the SD card's FAT `FIRMWARE`
  partition: `cloudflared-token`, `wpa_supplicant.conf`, `heartbeat-ping-key` and
  `grafana-alloy.env`. The firmware-secrets capsule copies them to root-only `/run` at boot.
- agenix is deliberately not used on the Pi, because a fresh flash mints a new host key and the
  old key's ciphertexts stop decrypting.
- Two of the four files are planted **by hand**: `raspberry-provision` has no flag for them.
- Every reflash rotates the host key. The Mac therefore runs `StrictHostKeyChecking accept-new`,
  and the operator runs `ssh-keygen -R` after each flash.
  - That trust-on-first-use window lets a rogue connector (ADR-021's threat) sit in the middle
    of the first session after a flash.
- The community pattern: **pre-seed a stable host key from an operator vault**, then let
  agenix or sops decrypt with it. Precedent: nixos-anywhere's secrets how-to, `--extra-files`.

### Constraints, measured at the pinned sources

1. **agenix decrypts in the initrd.**
   - raspberry has no sysusers and no userborn, so agenix runs as activation scripts.
   - Under the systemd stage 1, boot activation is `initrd-nixos-activation`
     (`chroot /sysroot prepare-root`).
   - That runs **before any stage-2 mount**, so `/boot/firmware` is not mounted yet.
2. **A missing identity is skipped for good.** agenix logs a warning, and nothing re-runs it
   until the next activation. So a stage-2 unit that installs the key "before sshd" is too late
   for the first boot.
3. **FAT can't be mounted in the initrd.** With `neededForBoot`, nixos-hardware's
   `raspberry-pi-firmware` activation would rewrite every dtb, overlay and GPU blob on **every
   boot** (`copyForced`, unconditional). That exposes the bootloader to a power cut during boot.
4. **CI builds and publishes the image**, so the image can never contain the key.

## Decision

### 1. The host key lives in the operator Keychain (operator choice)

- The private key is the Keychain item `raspberry:ssh:host-key`, stored base64. It is written
  with `secret` and backed up to GCP by `secrets-push` (ADR-004).
- Only the public half lives in the repo: a new `secrets/host-keys.nix` (`{ macos; raspberry; }`).
  It is the ONE source for three readers:
  - the agenix recipients in `secrets/secrets.nix`;
  - nix-darwin `programs.ssh.knownHosts.raspberry`;
  - `raspberry-flash`, which derives the public key from the Keychain item and **refuses** when
    it differs from the pinned one.
- `services.openssh.hostKeys = [ ed25519 ]`. agenix's default `identityPaths` follows from it.

### 2. Injection: into the image's ext4 root, on the Mac, before the `dd`

- `raspberry-flash` already decompresses the image. It then runs e2fsprogs `debugfs -w` against
  `raspberry.img?offset=<root partition start>`:
  1. `mkdir /etc/ssh`;
  2. `write` the key and its `.pub`;
  3. `sif` mode 0600 / 0644, uid/gid 0.
- The key is read with `secret exec` into a 0600 temp file, never into argv.
- The existing read-back `cmp` covers the injected bytes too.
- `raspberry-provision --host-key` does the same on an already flashed card, through
  `/dev/rdiskNs2`.
- At first boot the key is already in place when the initrd activation runs:
  - agenix decrypts;
  - `sshd-keygen` skips, because the key file is not empty.
- Measured on a synthetic ext4 placed behind an offset: the writes land as specified, and
  `e2fsck -n -f` exits 0.

### 3. What moves to agenix (operator choice), and what stays

| Secret | Decision | Why |
|---|---|---|
| `heartbeat-ping-key` | **agenix** | Monitoring-only, and planted by hand today |
| `grafana-alloy.env` | **agenix** | Same as above |
| `cloudflared-token` | **stays on FAT** | Its single home is the cf-tunnel state (vault retired 2026-12-10). A ciphertext would bring back the second copy. |
| `wpa_supplicant.conf` | **stays on FAT** | `raspberry-wifi-push` and `uplink-watchdog` work on the FAT copy. The passwords belong to the household and must not enter a public repo. |

- **The Keychain stays the single home** for the ping key and the Grafana token, because Mac
  consumers read them too.
- **The `.age` files are derived.** A new `raspberry-secrets-seal` writes them: it reads the
  Keychain and runs `age -R` to the operator keys plus `raspberry`.
- **Rotation** becomes "re-seal, commit, deploy".

### 4. Host-key rotation is now explicit, no longer implied by a reflash

- **Hygiene rotation:**
  1. Mint a new key and store it with `secret set`.
  2. Re-seal to the old **and** new keys, then deploy.
  3. Over the LAN, install the new key and reload sshd, under a `systemd-run` rollback timer.
  4. Pin both public keys in `knownHosts`, then only the new one.
  5. Re-seal to the new key only.
- **Compromise rotation (lost card):** the same steps, **plus** new ping-key and Grafana values.
  Git history keeps every old ciphertext.
- **Never swap the sshd key inside a deploy-rs deploy:** the confirm session fails, and magic
  rollback reverts the swap.

### 5. Defaults

- **ed25519 host key only.** The mldsa44 hybrid key stays ephemeral.
- **A read-back mismatch inside the FIRMWARE byte range** triggers the runbook's mtools tree
  diff automatically. This is the known macOS remount false alarm.

## Consequences

### Lost-card blast radius

| | Today | After |
|---|---|---|
| FAT plaintext | token, Wi-Fi, ping key, Grafana env | token, Wi-Fi |
| Root ext4 | host key, token cache | same |
| What the host key unlocks | a man-in-the-middle until the next reflash | the two `.age` files (including git history), and a man-in-the-middle until an explicit rotation |

**Net:** no better at rest.

**Gained:**
- **No trust on first use** after any reflash: `StrictHostKeyChecking yes`, no `ssh-keygen -R`.
- **Two hand plants gone.**
- **Two secrets rotate through deploy.**
- **One secrets tool** on both hosts.

### Deleted when built

- In `hosts/raspberry.nix`, the `firmwareProvisioning.files` entries for the two credentials.
- The "NOT agenix" rationale in that file and in `modules/nixos/heartbeat.nix`.
- In the runbook: the §4b hand-plant block, and the §4d `ssh-keygen -R` step.
- The `raspberry-firmware-provision` skill rows for the two files.
- `StrictHostKeyChecking accept-new` for the tunnel host.
- **Kept:** the firmware-secrets capsule, which still serves the token and Wi-Fi, and
  `raspberry-provision`'s token and Wi-Fi plants.

### Gates

| Gate | Change |
|---|---|
| `raspberry-firmware-names` | The consumers point at `age.secrets.*.path`. No firmware unit is left for the two files. |
| `raspberry-security-posture` | `hostKeys` is exactly ed25519, and `age.identityPaths` equals it. Every `age.secrets` has mode 0400 and owner root. |
| NEW `secrets-recipients` | Every `raspberry-*.age` lists the `raspberry` recipient, and no `.age` file holds the host key |
| NEW `raspberry-host-key-inject` | Inject into a synthetic ext4 (and, on aarch64-linux, the real `sdImage`), then require `e2fsck -n -f` = 0, mode 0600 and uid 0 |

### Upstream-first

- **agenix:** its only boot-time hook is activation, and no option fetches an identity. So the
  key must exist before activation.
- **nixpkgs:** `boot.initrd.network.ssh.hostKeys` bakes the key in at build time, which a
  published CI image rules out. Nothing in nixpkgs seeds a host key.
- **nixos-anywhere `--extra-files`:** the same pattern, but it needs a booted installer.
- **`debugfs`** is the off-the-shelf writer for an ext4 that macOS can't mount.

## Rejected alternatives

| Option | Why it lost |
|---|---|
| FAT plant plus an early stage-2 unit | Runs after the initrd activation, by which time agenix has already skipped |
| `age.identityPaths` at a FAT path | FAT is not mounted at boot activation |
| FAT `neededForBoot` | Rewrites the bootloader on every boot |
| agenix in systemd-unit mode (sysusers or userborn) | A user-management migration on a live, remote-only host |
| Operator-only `secrets/raspberry-host-key.age` | Brings back the decrypt helper deleted in `7c7e97f5`, and adds a second vault (operator choice: Keychain) |
| Pi-only monitoring credentials | More stacks to change for the same blast radius at rest (operator choice: agenix) |
| sops-nix | A second secrets tool, with the same bootstrap problem |
| TPM-sealed key | A Pi 4 has no TPM |
| Status quo | Trust on first use after every flash, two hand plants, four plaintext FAT secrets |
| **caligula** for flashing (nixpkgs 0.5.0, upstream latest) | Measured: in non-interactive mode a failed write **exits 0**. A verify failure carries no offset, and the FAT false-alarm triage needs it. Would replace about 100 lines and none of the logic specific to this repo. Revisit if upstream fixes the exit code. |

## Migration (live Pi; no reflash)

1. **Adopt the live key** into the Keychain over the LAN: stdin, base64, never printed. The Mac
   already trusts it, so `known_hosts` doesn't change.
2. **Pin the key.** Land `secrets/host-keys.nix` and `knownHosts`, set
   `StrictHostKeyChecking yes`, then `activate`.
3. **Move the two credentials.**
   1. Run `raspberry-secrets-seal`.
   2. Land agenix for raspberry and repoint the consumers.
   3. Warm the cache, then deploy over the LAN with magic rollback.
   4. Check that `/run/agenix/*` is populated, the heartbeat is green and Alloy is shipping.
4. **Restrict host keys.** `hostKeys = [ ed25519 ]`, as its own deploy.
5. **Clean the card.** Remove the two plaintext files from the live FAT.
6. **Land the injection** and the new gates.
7. **Proof:** a spare-card flash boots with `/run/agenix` populated and accepts strict ssh.

## Weakest assumptions

1. **`debugfs` injection on the real CI image.** Settle it with the inject gate on aarch64-linux.
2. **First activation with a pre-seeded `/etc/ssh` on a never-booted root.** Settle it with a
   spare-card boot or a nixosTest.
3. **The live key has never been exposed.** The card has not been lost.

---
name: raspberry-firmware-provision
description: >
  Provision the raspberry host's (Raspberry Pi 4) SD card via the FAT FIRMWARE partition — the
  Cloudflare connector token and Wi-Fi credentials that a fresh flash needs, plus the
  optional heartbeat ping key and Grafana/Alloy env. Use when
  asked to "reflash raspberry", "flash the Pi", "plant the tunnel token", "update the
  connector token", "rotate the tunnel key", "set up / change raspberry Wi-Fi", "raspberry
  can't reach the tunnel after a reflash", "test a new SD card", "is this card fake", or
  "the card got corrupt again". The token and Wi-Fi go through the all-Nix flake apps
  (`nix run .#raspberry-*`) on the macOS host; the optional heartbeat key and Alloy env are
  planted with `secret exec` (see the body). Pairs with
  the in-tree firmware-secrets capsule, hosts/raspberry.nix, and
  docs/raspberry-sd-flashing-runbook.md.
---

# `raspberry` firmware provisioning

`raspberry` reads operator-planted files off the SD card's FAT `FIRMWARE` partition at
boot (`local.firmwareProvisioning`, the in-tree
`modules/features/firmware-secrets/` capsule),
copying each into a root-only `/run` file before its consumer starts:

| Planted file (`/boot/firmware/…`) | → `/run/…` | Consumer |
|---|---|---|
| `cloudflared-token` (`TUNNEL_TOKEN=…`) | `cloudflared-token` | `cloudflared-connector` |
| `wpa_supplicant.conf` (`country=` + `network={}`) | `wpa_supplicant-firmware.conf` | `supplicant-wlan0` (upstream `networking.supplicant`) |
| `heartbeat-ping-key` (the healthchecks.io project ping key, one line) — OPTIONAL | `heartbeat-ping-key` | `service-heartbeat` (`local.serviceHeartbeat`); absent ⇒ no heartbeat ⇒ the `raspberry-serving` check alerts until planted |
| `grafana-alloy.env` (`GRAFANA_OTLP_ENDPOINT=`, `GRAFANA_OTLP_INSTANCE=`, `GRAFANA_OTLP_TOKEN=` lines) — OPTIONAL | `grafana-alloy.env` | `alloy` (`local.alloyShipper`); absent ⇒ Alloy does not start ⇒ `raspberry` ships no metrics or journal |

**No tool plants the heartbeat key** — `raspberry-provision`/`raspberry-flash` have no flag for it.
Plant it from the Keychain item `hc:healthchecks.io:ping-key` over stdin (never argv):

```bash
secret exec K=hc:healthchecks.io:ping-key -- sh -c 'printf %s "$K" > /Volumes/FIRMWARE/heartbeat-ping-key'   # mounted card
secret exec K=hc:healthchecks.io:ping-key -- sh -c 'printf %s "$K" | ssh ismail@raspberry.kattakath.com "sudo tee /boot/firmware/heartbeat-ping-key >/dev/null && sudo systemctl restart firmware-file-heartbeat-ping-key.service"'   # live Pi
```

The copy unit (`firmware-file-heartbeat-ping-key`) runs at boot, so on a live Pi restart it
(or reboot) — otherwise the plant looks like it failed.

**No tool plants the Grafana credential either.** Same shape, from the three `grafana:otlp:*`
Keychain items; `printf` is a shell builtin, so the values never reach an argv. The token must
carry `logs:write` as well as `metrics:write` (the journal half — `hosts/raspberry.nix`):

```bash
secret exec E=grafana:otlp:endpoint I=grafana:otlp:instance T=grafana:otlp:token -- sh -c 'printf "GRAFANA_OTLP_ENDPOINT=%s\nGRAFANA_OTLP_INSTANCE=%s\nGRAFANA_OTLP_TOKEN=%s\n" "$E" "$I" "$T" > /Volumes/FIRMWARE/grafana-alloy.env'   # mounted card
secret exec E=grafana:otlp:endpoint I=grafana:otlp:instance T=grafana:otlp:token -- sh -c 'printf "GRAFANA_OTLP_ENDPOINT=%s\nGRAFANA_OTLP_INSTANCE=%s\nGRAFANA_OTLP_TOKEN=%s\n" "$E" "$I" "$T" | ssh ismail@raspberry.kattakath.com "sudo tee /boot/firmware/grafana-alloy.env >/dev/null && sudo systemctl restart firmware-file-grafana-alloy.service alloy.service"'   # live Pi
```

Its copy unit is `firmware-file-grafana-alloy`; restart it, then `alloy` (whose
`ConditionPathExists` skipped it while the file was absent). Full text: `docs/raspberry-sd-flashing-runbook.md` § 4b.

## Why not agenix (read this first)

agenix encrypts to `raspberry`'s SSH **host key**, but a NixOS SD image ships none, so every
fresh flash mints a new random host key — after which the agenix ciphertext no longer
decrypts, the tunnel never comes up, and (the tunnel being the only remote path in)
there is no way back in. The FAT partition is the one thing macOS can write, so
host-key-independent secrets live there. `secrets/cloudflared-token.age` stays the
operator-only **vault** of the token; the operator decrypts it to plant, the Pi never
decrypts it on-device.

## The tools (all macOS flake apps)

- `nix run .#raspberry-flash -- --disk /dev/diskN [--release | --image FILE.img.zst] [--pick [--save] | --from-current | --ssid NAME | --wifi-conf FILE]`
  — fresh reflash: acquire the image → verified `dd` (byte-count checked) → auto-plant
  token + Wi-Fi. Image source, in precedence: `--image` (local file); `--release`
  (download the latest CI-built image off the `installer-latest` GitHub release — needs
  `gh` auth, but **no Nix build and no aarch64-linux builder**, so this is the Mac path);
  default = `nix build` the sdImage (Cachix-warms the kernel, but the final assembly still
  needs an aarch64-linux builder). Wi-Fi defaults to the operator's **Wi-Fi roster** (below),
  generated BEFORE the `dd`, so a missing roster stops the flash with the card untouched;
  `--ssid`/`--wifi-conf` REPLACE it — see gotchas.
- `nix run .#raspberry-provision [--all|--token|--wifi] [--pick [--save] | --from-current]` — plant
  onto an already-mounted card; passes `raspberry-wifi-creds`' exit code on.
- `nix run .#raspberry-wifi-creds -- --out FILE [--pick [--save] | --from-current | (--ssid S [--psk P] [--security S] [--band B])...] [--country CC]`
  — write a `wpa_supplicant.conf` from the **Wi-Fi roster**: `$RASPBERRY_WIFI_ROSTER`, default
  `~/.config/nix-config/raspberry-wifi-roster.json`, a hand-placed file symlinked into Drive's
  `Machine Config/raspberry/` (the SSIDs are the operator's data, so the public repo holds none).
  Shape, most-preferred FIRST: `{"country":"CA","networks":[{"ssid":"…","role":"primary"},{"ssid":"…","role":"failover","security":"wpa3","band":"2.4"}]}`
  (`country`, `security` = wpa2|wpa3|transition, `band` = any|2.4|5 are optional).
  It **refuses to print to a terminal** (the conf holds PSKs): `--out FILE` or a pipe.
  `--pick` shows this Mac's SAVED networks (not redacted) and checks the choice is in the
  roster; `--save` appends a missing one (asks its role; never stores a PSK). `--from-current`
  exits 3 on today's macOS, which redacts the current SSID. The card is always the whole
  roster, in roster order. PSKs come only from `AirPort` Keychain items, System keychain first.
  Exit codes: 1 usage/TTY, 2 roster, 3 current SSID hidden, 4 no Keychain item or prompt
  denied, 5 not in roster, 6 conf invalid (network + field named).
  **`--ssid` is repeatable**: each one opens a `network={}` block, the `--psk` after it
  belongs to it, and the blocks are ranked by a descending `priority=` — first is the
  AP `raspberry` prefers, the rest are fallbacks it drops to when that one is gone.
  Encoding (hex SSIDs, PBKDF2 PSKs, SAE blocks) is `packages/raspberry-wifi-conf.py`'s,
  checked against the real wpa_supplicant by `checks.aarch64-linux.raspberry-wifi-conf`.
- A new token goes into the vault with `pbpaste | AGENIX_RULES=secrets/secrets.nix agenix -e cloudflared-token.age`
  inside `nix develop` (the `TUNNEL_TOKEN=` line; docs/secrets-and-keychain.md § 1).

Run them from the repo root (they read the vault at `secrets/cloudflared-token.age`).

## Scenarios

1. **A card new to `raspberry`** → f3-test the WHOLE card first (runbook §3c). A verified flash
   covers only the image's bytes; a fake-capacity card passes it, then corrupts once writes
   land past its real edge (2026-10-17: "32 GB" card, 15.2 GiB real).
2. **Fresh reflash** → `nix run .#raspberry-flash -- --disk /dev/diskN --release`, then insert +
   boot. (`--release` downloads the CI-prebuilt image; drop it to `nix build` locally instead —
   only works where an aarch64-linux builder exists. The image is secret-free, so the public
   release artifact is safe.)
3. **Re-plant the tunnel token**: it is a FULL apply, so run
   `CLOUDFLARE_API_TOKEN=… nix run .#cf-tunnel-plan` first (same handle as the apply) and STOP
   on any `+ create`, `-/+ replace` or `- destroy` of the Access policy, any change to its
   `include`, or any change to `raspberry_ssh` itself (infra/cloudflare/raspberry-tunnel.nix § ADOPTION IS
   IMPORT-FIRST). Then `CLOUDFLARE_API_TOKEN=… nix run .#cf-tunnel-apply` prints the
   tunnel's CURRENT token (a data source; no new token — a real rotation means replacing
   the tunnel resource) → copy the `TUNNEL_TOKEN=` line → `pbpaste | AGENIX_RULES=secrets/secrets.nix agenix -e cloudflared-token.age`
   (inside `nix develop`) → commit the vault →
   `nix run .#raspberry-provision -- --token` on a mounted card (or reflash), reboot.
4. **Update Wi-Fi** → `nix run .#raspberry-provision -- --wifi` on a mounted card, reboot.

## Gotchas

- **Re-plant every flash** — `dd` wipes the FAT partition. `raspberry-flash` does it for you.
- **`READ-BACK MISMATCH` at `char 8390660` is a false alarm** (macOS auto-mounts `FIRMWARE`
  after `dd` and writes into it; fix deferred). It aborts before the plant, so verify the write
  yourself and run `raspberry-provision` — runbook §4b says how. Any other offset is real.
- **Never cap with `sdImage.expandOnBoot = false`** — the same `mkIf` gates
  `nix-store --load-db`, leaving the store unregistered. The fence-partition cap (runbook §4c) is retired with the fake card.
- **Check a plant on the PI, not only on the Mac's mount.** 2026-11-09: `grafana-alloy.env`
  showed 3/3 non-empty keys on `/Volumes/FIRMWARE`, then booted as a **0-byte** file (its
  sibling `heartbeat-ping-key`, written just before it, landed intact), so Alloy crash-looped
  on an empty endpoint. Cause unproven (a `dot_clean -m` and the eject ran in between). After
  first boot: `sudo wc -c /run/{cloudflared-token,heartbeat-ping-key,grafana-alloy.env}`; a 0
  is re-planted with the live-Pi command above.
- **Wi-Fi needs `country=`** — the Pi 4 radio is rfkill-blocked without a regulatory domain.
- **`--ssid` REPLACES the roster** — a single pinned SSID plants a one-AP card, the single point
  of failure `raspberry-wifi-creds`'s WHY FALLBACKS comment describes. Leave the Wi-Fi args off; to change networks, edit
  the roster file in Drive (`raspberry-wifi-creds` § THE ROSTER), then `raspberry-provision -- --wifi`.
- **Changing the roster changes nothing on the live Pi by itself** — `raspberry` reads only the
  planted `wpa_supplicant.conf` (its `priority=` lines are the ladder `uplink-watchdog`
  re-scans). Re-plant the conf for a new network to take effect.
- **The token is plaintext on the FAT partition at rest** — accepted tradeoff for
  unattended first-boot; mitigate with physical security + rotate on card loss. The
  `/run` copy is root-only (0600).

## Full runbook

`docs/raspberry-sd-flashing-runbook.md` (§1 = the verified-write golden rule; §3c = the f3 card
test; §4b = the plant step).

# `raspberry` SD-Card Flashing Runbook

This document is the operator walkthrough for flashing the `raspberry` Raspberry Pi 4
NixOS SD image and confirming the Pi actually boots. It exists because a
**silently truncated SD write** cost an entire afternoon (2026-07-06): the Pi
would flash "successfully", flicker its green ACT LED once, then go dark with no
network — over and over. See §1 for the golden rule that would have caught it in
one command.

Everything here is grounded in the repo files:

- `modules/parts/hosts.nix` — exports `nixosConfigurations.raspberry` (the `sdImage` build target); `modules/parts/packages.nix` surfaces it as the `raspberry-sd-image` package that CI prebuilds and publishes to the `installer-latest` release
- `hosts/raspberry.nix` — the LIVE Pi profile, including its stage-1 comment (systemd stage-1 since 2026-11-07, and the rollback path if it hangs)
- `hosts/raspberry.nix` + the in-tree `modules/features/cloudflared-connector/` capsule — what `raspberry` does once booted (the Cloudflare Tunnel connector carrying static-key SSH + the Caddy landing page)

---

## 1. TL;DR / golden rule — verify the write ACTUALLY completed

> **A flash is not done when `dd` returns. It is done when `dd` prints a byte
> count equal to the decompressed image's size after several minutes of writing.** A `dd` that returns fast
> and silent did **not** write the full image — it wrote the small FAT boot
> partition and truncated the multi-GB ext4 ROOT partition. The Pi will load the
> kernel from FAT (one green flicker) and then hang forever on `rootwait`,
> unable to mount the half-written root. No network, no SSH, no mDNS.

The single habit that prevents this:

- **Decompress to a file first, then `dd if=file`** — never pipe
  `zstd -dc image.img.zst | dd`. When `dd` reads from a plain file it knows the
  total size and prints `<N> bytes transferred in <secs> secs` at the end; when
  it reads from a pipe an interrupted/short stream can end early with no visible
  total. The pipe form is exactly what produced the truncated-write failures.
- **Watch the numbers.** A healthy full write of the `raspberry` `sdImage` takes
  **several minutes** to a real SD card. It should end with
  `<N> bytes transferred in <secs> secs`, where `<N>` equals `ls -l` of the
  decompressed image — the same `copied == size` check `raspberry-flash` runs. If `dd` finishes in
  seconds, or never prints a byte count, **assume the write is incomplete and
  re-flash** — do not put the card in the Pi.
- Press **Ctrl-T** during the write to print an in-progress byte count at any
  time (macOS `dd` responds to SIGINFO).

If you remember one thing from this doc: **confirm `dd`'s byte count equals the image's size.**

---

## 2. Get the image — prebuilt (preferred) or build it yourself

The `raspberry` sdImage bakes **no secrets** (the tunnel token + Wi-Fi are planted on
the FAT `FIRMWARE` partition *after* the flash — see §4b), so it is a pure
function of the flake. CI (`build-installers`) prebuilds it and publishes it to
the rolling `installer-latest` GitHub release, and warms the closure into the
kattakath Cachix. **You almost never build it by hand.**

The one-command path (`nix run .#raspberry-flash`, §4) handles acquisition for you:

- **`--release`** — download the CI-prebuilt image off `installer-latest`. Needs
  `gh` auth but **no Nix build at all**, so it is fast and cheap. This is the
  normal path and what you want — the Mac *can* build the image itself now (next
  bullet), but this skips a heavy multi-GB build.
- **default (no flag)** — `nix build` the sdImage. The Cachix warm substitutes the
  kernel/intermediates, but the *final* image assembly is an `aarch64-linux` build.
  The client Mac can do this locally on its **Linux builder** (`nix.linux-builder`;
  sizing and limits: `docs/map/hosts.md` § The Linux builder), but that is an
  on-demand VM, so a full SD-image assembly is slow there — prefer `--release` unless you specifically want a from-source image.
  (It also completes on any other aarch64-linux builder, e.g. the devcontainer.)
- **`--image FILE.img.zst`** — flash a local prebuilt image you already have.

To build it manually on an aarch64-linux builder:

```bash
git add -A                                                            # flakes ignore untracked files
nix build .#nixosConfigurations.raspberry.config.system.build.sdImage    # → result/sd-image/*.img.zst
ls -lh result/sd-image/                                              # the compressed .img.zst
```

The build output is a **zstd-compressed** `*.img.zst` under
`result/sd-image/`. Decompressed it is a full FAT boot partition +
a multi-GB ext4 root — its `ls -l` size is the byte count you must see land on the card in §4.

---

## 3. Move the image to the Mac and verify it survived the copy

This step only applies if you built the image on a **separate** aarch64-linux
builder. If you used `--release` or built locally on the Mac (via its
Linux builder), the image is already on this machine — there is no copy to
verify, so skip straight to §4.

When you did build on a remote box, copy the compressed image over and confirm the
checksum matches the builder — so a corrupt *transfer* isn't mistaken for a bad
*write* later.

```bash
# on the builder:
sha256sum result/sd-image/*.img.zst

# copy to the Mac:
scp <builder>:.../result/sd-image/nixos-sd-image-*.img.zst ~/Downloads/

# on the Mac — must match the builder's sum:
shasum -a 256 ~/Downloads/nixos-sd-image-*.img.zst
```

Only proceed once the two sums are identical.

---

## 3b. Reflashing a card that FAILED? Image it first — the write destroys the evidence

**Skip this section only if the card is new or you do not care why the last one
died.** Everything else here is reversible; a `dd` over a failed card is not.

This exists because of 2026-10-02. The Pi went dark and the root cause was only
findable from the card itself: `tune2fs -l` reported **`FS Error count: 82`**,
**`First error time: epoch+5s`** and **`Last checked: 1980`** — the filesystem came
off the flash *already corrupt*, which is what identified
`packages/raspberry-provision.nix` verifying only `dd`'s byte count with no read-back
anywhere. One premature flash would have erased the only proof.

**Two things that are easy to get wrong, both corrected here:**

1. **The journal is NOT RAM-only.** `hosts/raspberry.nix` sets
   `services.journald.settings.Journal.Storage = "persistent"`, so the failing
   boot's journal is on the card's ext4 root in `/var/log/journal`. Do not skip
   capture believing a power-cycle already lost it.
2. **`journalctl -b -1` is the wrong tool.** You cannot run it on a host you
   cannot reach, and when the Pi is dark that is the whole problem. Capture happens
   **from the card, on the Mac** — never over SSH.

Rather than read a corrupt filesystem under time pressure, take one full image and
do forensics on the copy, as many times as you like:

```bash
# 1. Identify the reader. It is NOT disk0 (that is the internal Mac SSD).
diskutil list
diskutil unmountDisk /dev/diskN

# 2. Image the WHOLE card, raw device for speed.
sudo /bin/dd if=/dev/rdiskN of="$HOME/raspberry-forensic-$(date +%Y%m%d-%H%M).img" bs=4m
#    Same golden rule as §1, but against the whole CARD, not the image: the byte
#    count MUST equal the "Disk Size … (N Bytes)" of `diskutil info /dev/diskN`.
#    Ctrl-T prints progress. Returns in seconds with no count → incomplete, re-run.

# 3. The FIRMWARE partition is FAT, so macOS mounts it natively. The glob picks
#    up any cmdline.txt.bak a previous recovery's HAND-EDIT left behind.
mkdir -p ~/raspberry-forensic-firmware
cp -a /Volumes/FIRMWARE/cmdline.txt* ~/raspberry-forensic-firmware/
```

On that hand-edit: `hosts/raspberry.nix` now sets `boot.kernelParams` declaratively and
notes that it is rendered into the boot config verbatim (into `cmdline.txt` under
raspberry-pi-nix; into each generation's `extlinux.conf` APPEND line since the move to
nixos-hardware, which leaves `cmdline.txt` unused), *"so this
survives a reflash — unlike the hand-edit that was needed to recover this
incident."* So a fresh card should need no firmware hand-editing at all; finding a
`.bak` there means an earlier recovery predates #795, and the `.bak` is evidence
rather than something to restore.

Once step 2 prints its byte count, **the card is expendable** — proceed to §4.

**Forensics on the image, afterwards and offline.** macOS cannot mount ext4, so
this needs a Linux context (`nix run .#nixos`, or a Colima container via
`local.containers`). The three readings that diagnosed 2026-10-02:

```bash
tune2fs -l <ext4 partition>      # FS Error count, First/Last error time,
                                 #   Last checked, and Errors behavior — the
                                 #   superblock survives even when the fs will not mount
journalctl -D /var/log/journal   # the persistent journal from the failing boot
journalctl -D /var/log/journal -k | grep -i 'ext4\|EFSCORRUPTED'
```

A card whose superblock already shows a non-zero error count at first boot was either
**written** badly or is **fake-capacity**: first boot's `resize2fs` writes block-group
metadata across the card's whole *claimed* size, and a fake card loses everything past its
real edge — the same `ext4_validate_block_bitmap` / `EFSCORRUPTED` signature. Since #794
`raspberry-flash` reads the card back and `cmp`s it against the image, so a bad *write* now
aborts loudly instead of reporting success — but the read-back covers only the image's
bytes, so it can never catch a bad *card*. That is §3c's job.

**The 2026-10-02 "flasher bug" verdict is probably wrong (inferred, not proven).** That card
reported 33,554,432,000 bytes, was reflashed and put back, and is the card that §3c's f3 run
showed holding only 15.2 GiB on 2026-10-17. Run §3c before blaming the flasher.

---

## 3c. Test the CARD before trusting it — a verified write is not a healthy card

**Do this for every card that is new to `raspberry`.** A verified flash (§1, and `raspberry-flash`'s
read-back) proves only that the image's bytes landed. It says nothing about the rest of the
card — and `raspberry`'s first boot grows root to the size the card *claims*
(`sdImage.expandOnBoot`, default `true` — nixpkgs' `installer/sd-card/sd-image.nix` since the
move off raspberry-pi-nix). A fake-capacity card accepts every write past its
real size and hands back garbage later, so the image verifies clean, first boot works, and
ext4 corrupts on some later boot once data lands past the real edge.

**Measured 2026-10-17** on `raspberry`'s own "32 GB" card, which the kernel names
`mmcblk0: mmc0:0001 asdfg 31.3 GiB` (a placeholder product name, no brand's model code):
`f3read` reported `Data OK: 15.20 GB` and `Data LOST: 16.01 GB`, every lost sector
*Corrupted* and none *Overwritten* (so no wrap-around). The first bad sector is LBA
31,948,800 — exactly 15,600 MiB, a round number, which points at a programmed limit rather
than wear. A GC plus a reboot then left root with a block-bitmap checksum mismatch.

f3 (nixpkgs `f3`) is the off-the-shelf test. On macOS only `f3write`/`f3read` build —
`f3probe`/`f3fix` do not. It **erases the card**:

```bash
diskutil list                                   # find the card — NOT disk0
diskutil eraseDisk ExFAT F3TEST MBR diskN       # one volume across the whole card
sudo mdutil -i off /Volumes/F3TEST              # f3's docs: Spotlight indexing skews the run
F3=$(nix build --no-link --print-out-paths nixpkgs#f3 | head -1)/bin
"$F3/f3write" -p 1 /Volumes/F3TEST              # fills the card; live %, MB/s and ETA
diskutil eject diskN                            # then PHYSICALLY pull the card and reinsert it
"$F3/f3read" -p 1 /Volumes/F3TEST               # PASS = Data LOST is zero
```

- **The physical reinsert is not optional.** macOS lacks `posix_fadvise(DONTNEED)`, so f3
  cannot drop the cache itself, and f3's docs say to disconnect and reconnect between the two
  steps. Sanity check: `f3read` runs at tens of MB/s on an SD card; a read in the GB/s range
  is coming from the Mac's RAM, not the card.
- **Cost, measured on the 32 GB card:** `f3write` ~34 min at ~16 MB/s, `f3read` ~26 min at
  ~21 MB/s. Steady speed throughout is itself a good sign; a failing card tends to slow or
  stall.
- **Is it stuck?** `-p 1` is f3's own report. For an independent one, run
  `iostat -d -w 5 diskN` in a second terminal: it prints the card's real throughput, and a
  sustained `0.00` MB/s while f3 is still running is a stall.
- **A FAIL is not repairable.** No software fixes a fake or failing card; `f3fix` (Linux-only)
  only shrinks the partition to the real size. Use a different card (capping one below its
  bad region was done once and retired — §4c).

---

## 4. Flash (macOS) — the verified full-write procedure

```bash
# 1. Identify the SD reader. It is NOT disk0 (that is the internal Mac SSD).
diskutil list
#    Look for an ~external/removable disk the size of your card (e.g. /dev/disk4).
diskutil info /dev/diskN          # double-check: "Removable Media", size, "SD Card Reader"

# 2. Decompress to a plain file FIRST (so dd can report the total byte count).
zstd -d -k -f ~/Downloads/nixos-sd-image-*.img.zst -o /tmp/raspberry.img
ls -l /tmp/raspberry.img              # note the byte count step 4 must match — if it is tiny, the .zst is bad, re-copy (§3)

# 3. Unmount (not eject) so dd can open the raw device.
diskutil unmountDisk /dev/diskN

# 4. Write. Use the RAW device (/dev/rdiskN) — much faster than /dev/diskN.
sudo /bin/dd if=/tmp/raspberry.img of=/dev/rdiskN bs=4m   # /bin/dd: the PATH dd is GNU and rejects bs=4m
#    ^^^ THE CRITICAL STEP. This MUST run for several minutes and end with a line like:
#        <N> bytes transferred in <secs> secs (<rate> bytes/sec)
#    where <N> equals step 2's `ls -l` count (raspberry-flash's own `copied == size` check).
#    Press Ctrl-T at any time to print an in-progress byte count.
#    If this returns in seconds or prints NO byte count → the write is incomplete.
#    Do NOT boot the card; re-run this step.

# 5. Flush and eject.
sync
diskutil eject /dev/diskN
```

Notes:

- **`/dev/rdiskN` vs `/dev/diskN`:** the `r` (raw) node bypasses the buffer
  cache and writes several times faster. Same disk *number*, different node.
- **Get the disk number right.** `diskutil info /dev/diskN` before every `dd` —
  writing to `disk0` overwrites the Mac's own drive. There is no undo.
- **macOS re-mounts the FIRMWARE partition after the write.** Seeing the card
  reappear in Finder (as `FIRMWARE`, a small FAT volume) immediately after `dd`
  finishes is **normal** — that is the FAT boot partition, not evidence of a bad
  write. What matters is that the `dd` byte count matched the image's size and that
  `diskutil eject` succeeded / the prompt returned cleanly.

---

## 4b. Plant the connector token + Wi-Fi on the FIRMWARE partition

**Do this after every flash, before first boot.** A fresh flash wipes the whole
card, so the connector token (and Wi-Fi config, if used) must be re-planted onto the
FAT `FIRMWARE` partition each time. `hosts/raspberry.nix` reads them on boot via
`local.firmwareProvisioning` (the in-tree `modules/features/firmware-secrets/`
capsule): each
planted file is copied into a root-only `/run` file before its consumer starts.

**One command does §2–§4b** — build, verified write, and plant, with an `osascript`
confirm dialog:

```bash
nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- \
  nix run .#raspberry-flash -- --disk /dev/diskN          # + --image FILE.img.zst to skip build
```

It reads the connector token (and builds the Wi-Fi conf) BEFORE its `dd`, so a missing API
token or an unreadable cf-tunnel state fails with the card unwritten.

⚠ **`raspberry-flash` plants only AFTER its `dd`, which runs for several minutes.** If anything
backgrounds or detaches the command in that window — a wrapper's
command timeout, `nohup`, a CI step, an agent shell that moves long jobs to the background —
the plant step loses its controlling terminal.
**The write still succeeded**, so if the plant did not land, re-plant onto the mounted card
with the commands below rather than re-flashing. Run `raspberry-flash` in a real foreground TTY.

⚠ **`READ-BACK MISMATCH` at `char 8390660` is a known FALSE alarm on macOS** (mitigated, not fixed: `raspberry-flash` now unmounts the
card before reading it back, but a write macOS made in the gap can still trip it).
macOS auto-mounts `FIRMWARE` the moment `dd` finishes and writes `.fseventsd` and
`.Spotlight-V100` into it, so the read-back compares a card macOS has just touched against the
pristine image; byte 8,390,660 is 2,052 bytes into `FIRMWARE` (which starts at 8,388,608). It
reproduced on both 2026-10-17 flashes. It aborts **before** the plant, so confirm the write
yourself and then run `raspberry-provision` (below). A mismatch at any OTHER offset is real —
believe it. Confirmations that can come back red:

- **Root:** `sudo e2fsck -n -f /dev/diskNs2` (nixpkgs `e2fsprogs.bin`) must exit 0, and
  `sudo dumpe2fs -h` must show `Mount count: 0` / `Last mount time: n/a` (an untouched image). For
  bytes, hash the root partition on both sides with **measured** byte counts — slice the image
  stream with `tail -c`/`head -c`, never BSD `dd count=` (on a pipe it counts short reads as
  records and silently returns less).
- **FIRMWARE:** `dd` a copy of `/dev/rdiskNs1`, extract it and the image's FAT with mtools
  (`mcopy -s -i <copy> '::*' <dir>`), and `diff -rq` the two trees; the only extras allowed are
  `.fseventsd` and `.Spotlight-V100`. Don't `mount -t msdos` instead — on macOS 27 the msdosfs
  kext is refused ("Bad code signature"), and a diff of two empty mount points passes.

**Or plant onto an already-flashed, mounted card:**

```bash
# the token is read LIVE from Cloudflare, so --all and --token need the API token:
nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- nix run .#raspberry-provision
nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- nix run .#raspberry-provision -- --token
nix run .#raspberry-provision -- --wifi       # just refresh Wi-Fi (no API token needed)
```

- **Token** — read from the cf-tunnel OpenTofu state by `cf-tunnel-token --out`, which first
  refreshes the token data source from Cloudflare, and written as `cloudflared-token`. Nothing
  prints it. There is no vault: the state already held the token, so the old
  `secrets/cloudflared-token.age` was a second copy (retired 2026-12-10;
  [`secrets-and-keychain.md`](secrets-and-keychain.md)). It is deliberately NOT host-decrypted:
  a fresh flash mints a new SSH host key, so a host-bound secret would stop decrypting and the
  tunnel, the only remote path in, would die. A file on the macOS-writable FAT partition is immune.
- **Rotating the token** needs no card and no new tunnel. The tunnel's SECRET rotates in place
  (a `PATCH` of `cfd_tunnel/<id>`); a token is base64 of `{"a":account,"t":tunnel,"s":secret}`,
  so the new one is derived before anything changes. The catch, measured 2026-12-10: after the
  PATCH the running connector keeps its connections, but once they drop (any flap) it never
  reconnects on the old secret. `cf-tunnel-rotate` handles it in one of two modes:

  ```bash
  # HYGIENE (routine; the tunnel stays up). Over the tunnel, from anywhere:
  nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- nix run .#cf-tunnel-rotate
  # COMPROMISE (a leaked token or card; §4d). LAN only, or --no-push to plant the card:
  nix develop -c secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- nix run .#cf-tunnel-rotate -- --compromise --host raspberry.local
  ```

  | | Hygiene (default) | `--compromise` |
  |---|---|---|
  | Preflight | exactly ONE live connector, else refuse; the Pi idle (no deploy, no connector-refresh) | any count |
  | Order | arm the Pi, THEN `PATCH` (the point of no return) | `PATCH`, `DELETE` every connection, then deliver |
  | New token travels | over the tunnel, on stdin | over the LAN only (`--host raspberry.local`; the Pi refuses a tunnel session), or not at all (`--no-push`: plant the card with `raspberry-provision -- --token`) |
  | Afterwards | done | **reflash** (§4d): the card also leaked the host key |

  Run `-- --rehearse --dry-run` first: a replica on the CURRENT token must reach `/ready`, so a
  unit, port or DynamicUser problem shows before the point of no return.

  On the Pi a DETACHED transient unit does the switch, so a dropped SSH or a killed Mac cannot
  strand it. It holds the `cloudflared-connector-refresh` and `uplink-watchdog` timers, then
  starts a replica `cloudflared` on the staged token, whose `/ready` comes up only once
  Cloudflare holds the new secret. The Mac PATCHes only once the Pi reports `waiting` with the
  replica active. A 4xx with a JSON refusal disarms the Pi (nothing changed); any other answer
  (5xx, HTML, timeout) may have landed, so the Pi is told `committed` and the token is never
  thrown away again: kept as `/var/lib/cf-tunnel-rotate/unproven-token` if the replica never
  connects (`--resume` re-proves it; `--discard` drops it, and refuses when Cloudflare holds
  that very token). Proven: the unit keeps it as
  `proven-token`, writes FAT FIRST (temp, sync, `cmp`, rename, `cmp`), and only then the cache
  and `/run`, restarts `cloudflared-connector` (retried once; a NEW pid and connector id are
  required) and stops the replica. If the FAT write fails nothing else is touched (**do not
  reboot**: boot installs from FAT). If the connector never comes up, the replica keeps the
  tunnel until the hard stop (`--ready-timeout` plus a fixed margin; the default, the limits
  and the margin are bound once in `packages/cf-tunnel-rotate.nix`), under the
  rogue-connector detector's 10-minute settle. A reboot mid-rotation is finished by the
  boot unit `cf-tunnel-rotate-pending` (`hosts/raspberry.nix`): it tries a pending token
  (proven or not) only if the installed token no longer connects, writes FAT only after the
  pending one reached `/ready`, and sets a stale one aside as `*.stale`, never over a working FAT. The Mac then wants
  exactly one live connector, the one the Pi restarted, and refreshes the cf-tunnel state so
  `cf-tunnel-plan` reads "No changes" (the token output is a data source: without the refresh
  every plan, and the daily drift job, shows an output change). Exit codes: the tool's header
  (`packages/cf-tunnel-rotate.nix`). Exit **5** means the PATCH landed or may have landed and
  the work is unfinished: act at once, because the old connector holds only until the next
  flap. It names the fix: re-run, `--resume` or `--discard`.
- **Wi-Fi** — `nix run .#raspberry-provision -- --wifi` writes a `wpa_supplicant.conf` from
  `nix run .#raspberry-wifi-creds`. With no `--ssid` that is the operator's **Wi-Fi roster**
  (PSKs read from this Mac's `AirPort` Keychain items, System keychain first): `$RASPBERRY_WIFI_ROSTER`, default
  `~/.config/nix-config/raspberry-wifi-roster.json`, a hand-placed file symlinked into Drive's
  `Machine Config/raspberry/` — SSIDs are data, so this public repo holds none
  (`packages/raspberry-provision.nix` § THE ROSTER has the shape). A missing or invalid roster is
  an ERROR, and the card's existing `wpa_supplicant.conf` is left untouched; `raspberry-flash`
  generates the conf before its `dd`, so it fails with the card unwritten. An explicit
  `--ssid` REPLACES the roster, so passing one plants a one-AP card. `--pick` (on any of the
  three tools) shows this Mac's saved networks and checks the choice is in the roster;
  `--pick --save` appends a missing one. `--from-current` exits 3 on current macOS, which
  redacts the SSID. `raspberry-wifi-creds` refuses to print to a terminal (use `--out FILE`);
  its exit codes, 1–6, are listed in its header in `packages/raspberry-provision.nix`. The conf must carry
  `country=` (the Pi 4 radio is rfkill-blocked without a regulatory domain). Wi-Fi is
  OPTIONAL — without it the Pi is LAN-only. With it, a headless Pi reaches
  `raspberry.kattakath.com` from first boot with no LAN cable, keyboard, or monitor.
- **Plant a FALLBACK AP, not just one.** The roster (above) is where the fallback is
  declared — array order, most-preferred first — and the blocks come out ranked by
  `priority=`. A hand-typed `--ssid` list is a one-off that REPLACES the roster (above). The
  live Pi never reads the roster: `uplink-watchdog` only re-scans and restores the planted
  conf, so a roster edit reaches `raspberry` only by re-planting. One AP makes that AP a single point of failure whose recovery is
  this runbook (~40 min): off-site the only route in is the tunnel, and the tunnel
  needs working INTERNET rather than merely a LAN (the LAN sshd path, `local.lanRecovery`,
  helps only when you are on that LAN). Measured 2026-09-22: a two-block config failed
  over to the second AP in ~6 s and reached the internet through it.
- **The wired link does NOT make this redundant** when both interfaces face the same
  router. If that router keeps LAN carrier but loses its uplink, `end0` keeps a
  default route at metric 1002 and beats a working `wlan0` at 3003 — traffic
  blackholes down the wired path. Unplug Ethernet to force the failover.
- **Changing the Wi-Fi on the LIVE Pi needs no card pull:** `nix run .#raspberry-wifi-push`
  (`--conf FILE` from `raspberry-wifi-creds --out`, or no `--conf` to build one from the roster).
  It refuses unless the SSH session rides `end0` (default `--host raspberry.local`), lets the
  Pi's own `wpa_supplicant` parse the conf, keeps a `wpa_supplicant.conf.bak-<UTC>` on FIRMWARE,
  arms a `systemd-run` rollback timer (`--timeout`, default 180 s), then swaps and restarts
  `firmware-file-wifi` + `supplicant-wlan0`. Only a `wpa_state=COMPLETED` on `wlan0` confirms
  it; otherwise the old conf comes back. `--dry-run` checks only; `--rollback` restores the
  newest backup. Exit codes: the tool's header (`packages/raspberry-wifi-push.nix`).
  A reboot inside the rollback window drops the timer (it lives in `/run`), so the new conf
  stays: the same known limit as deploy-rs `magicRollback`.

- **Heartbeat ping key** (`heartbeat-ping-key` → `/run/heartbeat-ping-key`) — the THIRD planted
  file, and OPTIONAL: the healthchecks.io project ping key that `local.serviceHeartbeat` pings
  with (`hosts/raspberry.nix`). Absent ⇒ the Pi boots and serves but sends no heartbeat, so the
  `raspberry-serving` check alerts until it is planted — by design, not a fault. **`raspberry-provision`
  and `raspberry-flash` have no flag for it**; plant it by hand from the Keychain item
  `hc:healthchecks.io:ping-key`, so the key goes over stdin and never reaches argv:

  ```bash
  # onto a mounted card (macOS mounts FIRMWARE at /Volumes/FIRMWARE):
  secret exec K=hc:healthchecks.io:ping-key -- sh -c 'printf %s "$K" > /Volumes/FIRMWARE/heartbeat-ping-key'
  # onto the LIVE Pi — the copy unit runs at boot, so restart it (or reboot) afterwards:
  secret exec K=hc:healthchecks.io:ping-key -- sh -c 'printf %s "$K" | ssh ismail@raspberry.kattakath.com "sudo tee /boot/firmware/heartbeat-ping-key >/dev/null && sudo systemctl restart firmware-file-heartbeat-ping-key.service"'
  ```

If you skip planting, the Pi still boots and is reachable on the LAN (`raspberry.local`),
but the Cloudflare tunnel stays down — no `ssh raspberry` and no hosted site — until you
plant the token and reboot.

---

## 4c. Capping a fake card — RETIRED 2026-11-09

The fake card from §3c ran capped (root fenced below its bad region by a `0xda` partition) from
2026-10-17 until 2026-11-09, when it was binned and `raspberry` moved to a genuine 256 GB SanDisk
(CID `manfid 0x000003`, `oemid 0x5344`, `SK256`). A current card needs no cap: flash, plant,
boot. The procedure, should a capped card ever be needed again, is in git history:
`git log -S'mbr-cap' -- docs/raspberry-sd-flashing-runbook.md`.

## 4d. Lost or stolen card — rotate everything it carried

**Treat every credential on the card as public.** The FAT `FIRMWARE` partition holds the §4b
files in plaintext by design (no LUKS: a headless Pi has no unlock path). Anyone holding the
card can read all four:

| File | What it grants | Blast radius |
|---|---|---|
| `cloudflared-token` | Run a connector on the tunnel | A share of site traffic and of SSH sessions |
| `wpa_supplicant.conf` | The roster's Wi-Fi PSKs | The networks themselves |
| `heartbeat-ping-key` | Ping any check in the healthchecks.io project | Fake "up" pings silence every check, the Mac's too |
| `grafana-alloy.env` | Write metrics and logs to Grafana Cloud | Fake telemetry, alerts fed false data |

The root partition is plain ext4 and adds the token cache (`/var/lib/firmware-secrets`) and
`/etc/ssh/ssh_host_*`. With the host key, a rogue connector can pass `accept-new` and sit in
the middle of an SSH session. Rotate in this order, most dangerous first:

1. **Tunnel token.** `cf-tunnel-rotate --compromise` (§4b **Rotating the token**) is
   Cloudflare's "rotate a compromised token": a `PATCH` of `cfd_tunnel/<id>` with a new
   `tunnel_secret`, then a `DELETE` of the tunnel's connections, so any rogue connector is
   dropped and cannot reconnect. Source:
   [remote tunnel permissions](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/configure-tunnels/remote-tunnel-permissions/).
   It never sends the new token over the tunnel: `--host raspberry.local` from the LAN, or
   `--no-push` and plant the new card in step 5 (`raspberry-provision` reads the rotated token
   from the refreshed cf-tunnel state). Hygiene mode is refused here when a second connector is
   live, which is the clone signal.
2. **Heartbeat ping key.** Revoke and regenerate the project's ping key in healthchecks.io
   (project **Settings → Ping key**). Store the new value with `secret set
   hc:healthchecks.io:ping-key`, then `secrets-push`. Every host that pings uses this key,
   so re-plant the Pi and check the Mac's heartbeats still arrive.
3. **Grafana token.** Delete the Pi's access-policy token in Grafana Cloud (**Administration →
   Cloud access policies**), mint a new `metrics:write` + `logs:write` token, and write a new
   `grafana-alloy.env`.
4. **Wi-Fi.** The PSKs are shared with the household and are not ours to rotate. Tell the
   people who own those networks, and let them decide.
5. **Flash and plant a new card** (§4, §4b, plus the ping key and `grafana-alloy.env`). The
   reflash mints a new host key.
6. **Forget the old host key:** `ssh-keygen -R raspberry.kattakath.com`. The `raspberry.local`
   block and the LAN-IP include pin under that name through `HostKeyAlias`
   (`modules/home/default.nix`), so this one command clears all three routes.

## 5. First-boot expectations (don't mistake a slow-but-healthy boot for failure)

Insert the card and power the Pi with an adequate supply (**5V / 3A** — see §6).

- **First boot takes ~60-90s**, longer than steady-state reboots, because the
  root filesystem auto-expands to fill the card and fresh SSH host keys are generated on
  first boot. Measured: tunnel serving within 2 min 15 s of the card leaving the Mac
  (2026-10-17), and 130 s on the 256 GB card (2026-11-09: 235 G root) — upper bounds, since
  both include moving the card to the Pi.
- **The green ACT LED should stay active / blink through boot** (disk + kernel
  activity), not flicker once and die. A single flicker → dark is the
  truncated-write signature (§6).
- Once up, the host publishes `raspberry.local` over mDNS (avahi) — from the WIRED port
  only, so the name needs the cable in (`hosts/raspberry.nix`). Because a fresh
  flash **reuses the `raspberry.local` name with a brand-new host key**, clear the
  stale entry before the first SSH or it aborts with a host-identification
  warning:

```bash
ssh-keygen -R raspberry.local   # clear any stale host key first
```

SSH is the operator's static key (keys-only). On the LAN once mDNS is up:
`ssh ismail@raspberry.local`. **That LAN line only became TRUE on 2026-10-01** — it had
been written here for months while `modules/nixos/core.nix` bound sshd to loopback,
so mDNS resolved and the connection then timed out. `local.lanRecovery`
(`modules/nixos/lan-recovery.nix`) opens sshd's port on `end0`/`wlan0` and makes it
work. **Two consequences for a flash:**

- **A `--release` flash only carries it once CI has republished.** The image comes
  from the rolling `installer-latest` pre-release, rebuilt by
  `build-installers.yml` on any push to `main` touching a path in its `on.push.paths`.
  Flashing `--release` before that workflow finishes writes the
  OLD image — tunnel-only, no LAN path. Check the release is newer than the merge.
- **Verify the LAN path on the FIRST boot, not during the next outage.** It is the
  one ingress a dead `cloudflared` cannot take away, and a flash is the only moment
  you have hands on the hardware to notice it is missing:

```bash
ssh -o ConnectTimeout=5 ismail@raspberry.local true && echo "LAN recovery path LIVE"
```

Remotely (e.g. travelling), over the tunnel:
`ssh ismail@raspberry.kattakath.com` — the `ProxyCommand cloudflared access ssh --hostname
%h` is **declarative now**, in `modules/home/default.nix`'s `Host raspberry.kattakath.com`
block (with `StrictHostKeyChecking accept-new` for exactly the fresh-key case below).
Do **not** hand-edit `~/.ssh/config` to add it — that file is a read-only `/nix/store`
symlink owned by Home Manager; change the module and re-activate. The physical
serial/HDMI console is the break-glass path.

Same fresh-key gotcha applies to the tunnelled name, so after a reflash:
`ssh-keygen -R raspberry.kattakath.com` (`accept-new` still refuses a *changed* key).

**If the tunnel/SSH proxy fails with `cloudflared access ssh: failed to find
Access application`** while the public sites on the same tunnel are still
serving fine — that's not a tunnel/DNS/Pi problem, it's a missing Cloudflare
Zero Trust Access Application for `raspberry.kattakath.com` (declared in
`infra/cloudflare/raspberry-tunnel.nix` as `raspberry_ssh`; restore it with
`cf-tunnel-plan` → `cf-tunnel-apply`).

(Same stale-host-key gotcha every reprovision hits — the name is stable, the key
is not.)

---

## 5b. Mainline kernel — post-promotion checks

`raspberry` runs nixpkgs' mainline `linuxPackages` with
`boot.loader.generic-extlinux-compatible.useGenerationDeviceTree = true` (`hosts/raspberry.nix`
§ MAINLINE KERNEL). Both passed a spare-card trial on 2026-12-21 before the promotion. Run these
after the first reboot into a mainline generation, and after any reflash. A deploy alone does
not load the new kernel: magic rollback proves the switch, the reboot proves the kernel.

On the Pi (all read-only):

| Check | Command | Pass |
|---|---|---|
| Kernel | `uname -r` | nixpkgs' `linuxPackages` at this pin (`6.18.67` at f13cc226) |
| Generation dtb configured | `grep -c FDTDIR /boot/extlinux/extlinux.conf` | `1` or more |
| Generation dtb RECEIVED | `ls /proc/device-tree/__overrides__` | `No such file`: only the vendor dtb has that node |
| Board | `tr -d '\0' < /proc/device-tree/model` | `Raspberry Pi 4 Model B …` |
| Wi-Fi | `sudo wpa_cli -p /run/wpa_supplicant -i wlan0 status \| grep wpa_state` | `wpa_state=COMPLETED` |
| brcmfmac params | `modinfo -p brcmfmac \| grep -E 'roamoff\|feature_disable'`; `sudo cat /sys/module/brcmfmac/parameters/roamoff` | both listed; `1` |
| Ethernet | `ip -br link show end0`; `cat /sys/class/net/end0/carrier` | `UP`; `1` (cable in) |
| USB | `cat /sys/bus/usb/devices/*/product`, then plug a stick and a keyboard and run it + `lsblk` again (the image has no `lsusb`) | the VL805 hubs, then both new devices; the stick as `sdX` |
| Units | `systemctl --failed` | `0 loaded units listed` (after a reflash, a failed `expand-root-partition` is the § 6 row) |
| Kernel log | `sudo dmesg --level=err,warn` | only the benign lines below |
| config.txt | `grep dtoverlay /boot/firmware/config.txt` | `dtoverlay=vc4-kms-v3d`, unchanged |

**config.txt is expected to keep `dtoverlay=vc4-kms-v3d`.** The overlay shapes only the
VENDOR dtb the GPU firmware hands to U-Boot. With `FDTDIR`, U-Boot loads the generation's
mainline dtb for the kernel instead, so the overlay never reaches Linux (nixos-hardware#1946).

**Benign `dmesg` lines (measured on the 2026-12-21 trial):**

- **CMA reserve fails, then falls back:** the 512 MiB and 508 MiB reservations fail and a
  32 MiB pool is used. The firmware's `vc4-kms-v3d-pi4.dtbo` asks for 508 MiB, and U-Boot
  (`rpi.c` `update_fdt_from_fw`) copies that size over. The vendor kernel already fell back
  the same way, to 6 MiB.
- `cpufreq-dt` … `already registered`.
- Staging-module warnings from `vchiq`, `snd_bcm2835`, `bcm2835_v4l2` and `bcm2835_mmal_vchiq`.
- Dummy-regulator notices (`… using dummy regulator`).
- `wifi-pwrseq` … `deferred probe pending`.

The image ships the board-specific `brcmfmac43455-sdio.raspberrypi,4-model-b.{bin,txt,clm_blob}`,
so a `Direct firmware load` or `no clm_blob` warning for that chip is NOT expected. Record any
new line here.

**Not benign:** `Undervoltage detected`, any `mmc`/`EXT4-fs error`, `pcie … link down` or
`xhci` probe errors (USB is behind PCIe), brcmfmac with no `Firmware:` line.

**Rollback — the two paths differ.** The extlinux builder rewrites EVERY menu entry with the
flags of the generation that runs it (`extlinux-conf-builder.sh`, `addEntry`).

- **Switch back** (magic rollback, or deploying a pre-promotion commit): that generation's own
  installer runs with `-r`, so every entry loses `FDTDIR` again. That is the pre-promotion
  state (measured: the `9fcc98b4` toplevel's `install-extlinux-conf.sh` passes `-r`).
- **Pick an older entry at the U-Boot menu** (HDMI/serial) while a mainline generation is the
  default: that entry carries `FDTDIR` too, pointing at the vendor kernel's own dtbs. That
  combination was never booted: probably fine, but untested.

---

## 6. Symptom → cause table

| Symptom | Most likely cause | First action |
|---|---|---|
| Green ACT flickers **once** then goes DARK; Ethernet link LED is up but there is **no DHCP lease / no SSH / no mDNS** | **Truncated SD write** (by far the most common). The FAT boot partition read fine (the flicker), but the ext4 root is half-written so the kernel hangs on `rootwait`. | **Re-flash with a verified full write** (§4) — confirm `dd`'s byte count equals the image's size this time. Only if a *verified* full write still hangs, suspect stage-1 (next row). |
| Green ACT blinks normally for a while, then boot stalls with root never mounting (only visible on serial, or as "up but never reachable" after a *known-good* full write) | **systemd-initrd stage-1 hang** — the vendor `linux-rpi` kernel (6.6.x when measured; retired 2026-12-21) wedges mounting `/sysroot` under systemd stage-1. Recovery: the stage-1 comment in `hosts/raspberry.nix`. | Pick the previous extlinux entry at the U-Boot menu (HDMI/serial), per that comment. |
| A verified flash boots and serves fine, then root is **corrupt after a later reboot** (e2fsck: block-bitmap checksum mismatch), or first boot logs `EFSCORRUPTED` | **Fake-capacity card.** The image fits below its real edge, so the flash verifies; writes past the edge (first boot's `resize2fs`, store growth, a GC, the persistent journal) vanish | **f3-test the card** (§3c). On a FAIL, use another card |
| Green ACT **never blinks at all**; only the **red** power LED is on | Firmware can't read the card at all — the Pi never even loads the bootloader off FAT. | Check **power (needs a solid 5V/3A supply — undervoltage is a classic cause), the SD slot, and the card itself** (reseat / try another card). |
| Root is still ~3 GB and 98 % full after first boot; `systemctl --failed` lists `expand-root-partition.service` | nixpkgs' sd-image expand-root unit failed. Measured 2026-12-21 under `bash -x` on a spare card: `lsblk -npo MAJ:MIN` pads its output (`179:2  `), so `sfdisk -N'2  '` exits with "failed to parse partition number" before writing anything. Kernel-independent. Fixed upstream by the nixpkgs commit "nixos/sd-card: expand-root-partition - rely directly upon the kernel", which reads `/sys/class/block/<part>/partition`. The nixpkgs pin carries it since 890e42aa (2026-12-28); only a card flashed from an older image needs the manual steps. It runs only while `/nix-path-registration` exists, and `register-nix-paths` deletes that file on first boot, so it never retries | Run the unit's own steps by hand: `echo ',+,' \| sudo sfdisk -N2 --no-reread /dev/mmcblk0`, then `sudo nix shell nixpkgs#parted -c partprobe` (the unit's own tool, not on the host's PATH; the unit already keeps it in the store), then `sudo resize2fs /dev/mmcblk0p2`. Check with `df -h /` |

---

## 7. Debugging a boot hang with NO serial console (initrd SSH)

When there is no serial cable and the Pi hangs before userspace, you can still
get a shell — put an **SSH server** (OpenSSH, not dropbear, in the pinned nixpkgs'
`initrd-ssh.nix`) in the initrd (written for the scripted initrd; `raspberry` boots systemd
stage-1 since 2026-11-07, so re-verify the network bring-up first) and bring up the
network *before* root is mounted, then SSH in and inspect why the root mount is
failing. This is the technique that actually diagnosed the truncated-write hang.

Add to a **debug** build of `hosts/raspberry.nix` (do not ship this to the live
host):

```nix
boot.kernelParams = [ "ip=dhcp" ];          # bring up eth0 in the initrd
boot.initrd.network.enable = true;
boot.initrd.network.ssh = {
  enable = true;                            # OpenSSH in the initrd  
  port = 22;
  authorizedKeys = [ "ssh-ed25519 AAAA... your-debug-key" ];
  hostKeys = [ /path/to/an/initrd_host_key ];
};
```

Rebuild, flash (with a **verified full write** — §4, or you'll be debugging the
wrong thing), boot, and:

```bash
ssh root@<pi-dhcp-lease-ip>     # lands in the initrd shell, BEFORE root is mounted
                                #   (the initrd runs no mDNS, so raspberry.local does not resolve)
dmesg | tail -40                # look for ext4 mount / rootwait errors
ls -l /dev/disk/by-partuuid/    # is the ROOT partuuid even present? (absent ⇒ truncated write)
# then attempt the mount by hand to see the exact failure:
mount /dev/disk/by-partuuid/<root-partuuid> /mnt
```

If `/dev/disk/by-partuuid/` is missing the root partition entirely, the write
was truncated — go re-flash. If the partition is present but the mount fails on
ext4 errors, the card or write is corrupt.

> **Gotcha — the Ethernet driver depends on the kernel.** On the vendor `linux-rpi`
> kernel (6.6.51 when measured) GENET was **built into the image**: listing `bcmgenet` or
> `genet` in `boot.initrd.availableKernelModules` failed the initrd build with a fatal
> missing-module error (`boot.initrd.allowMissingModules` defaults `false`). The mainline
> kernel the host runs now ships it as a MODULE (`kernel/drivers/net/ethernet/broadcom/genet/genet.ko.xz`
> in 6.18.67), so that build failure no longer applies. Listing `genet` is probably what
> `ip=dhcp` now needs to find `end0` (unverified: no initrd-ssh build has run on mainline).

---

## 8. Cross-references

- **Stage-1:** systemd; why, and the rollback path, is the stage-1 comment in
  `hosts/raspberry.nix` (the only initrd nixpkgs ships since the scripted one was removed).
  A systemd-initrd hang is invisible to eval / generic-kernel QEMU — only a real Pi
  (or serial) shows it.
- **What `raspberry` does once booted:** `hosts/raspberry.nix` +
  the `modules/features/cloudflared-connector/` capsule — the Cloudflare Tunnel connector carrying
  Access-gated SSH (`ssh://localhost:22`) and Caddy serving whatever
  `hostedSites` the composing flake passed. **That list lives in THIS repo** —
  `config.fleet.hostedSites` in `modules/parts/identity.nix`, **one entry today**
  (`snoringirl.com`). `mkNixos`'s parameter still defaults to `[ ]`, so a `templates/`
  consumer that passes nothing gets zero vhosts. Token + Wi-Fi are planted per
  §4b (raspberry-firmware-provision skill).

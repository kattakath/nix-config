# New Mac runbook

Standing up a Mac — brand new, or freshly wiped — from nothing.

## The one command — but run `--check` first on a RESET Mac

```bash
# 1. Dry run. Reports state, changes NOTHING. On a freshly-reset Mac, do this first.
curl -fsSL https://raw.githubusercontent.com/kattakath/nix-config/main/bootstrap.sh | bash -s -- --check

# 2. Real run.
curl -fsSL https://raw.githubusercontent.com/kattakath/nix-config/main/bootstrap.sh | bash
```

**Why `--check` is not optional on a reset Mac.** A macOS reset leaves the
`Nix Store` APFS volume and its `/etc` entries behind. Step 1 below deletes them
and then **reboots** — and a `curl … | bash` stream cannot resume itself, so you
finish the job by re-running the command **by hand**. So a reset Mac is a
*two-command* bootstrap with a restart in the middle, and `--check` is what tells
you that before you start rather than twenty minutes in. Read its output for:

| `--check` line | What it means for your next hour |
|---|---|
| `[STALE] 'Nix Store' volume …` | The reboot branch WILL fire. Expect two runs. |
| `[KEEP] 'Nix Store' volume … holds N bytes` | A real store, just unmounted. `sudo diskutil mount` it — do not let anything delete it. |
| `[STALE] /etc/synthetic.conf has a nix entry` | Also reboot-forcing (an `/etc/fstab`-only hit is not). |
| `[?] … root-only and sudo is not cached` | Run `sudo -v`, then re-check — it is not a "no". |
| all `[ok]`/`[note]` | Single pass, no restart. A brand-new Mac always reads this way. |

It does four things, and only the first three are irreducible:

1. clears a leftover "Nix Store" APFS volume + stale `/etc/synthetic.conf`/`/etc/fstab`
   entries from a previous install (a macOS reset leaves these behind and the
   installer then dies mounting `/nix`)
2. installs upstream Nix with the NixOS installer
   (`channels.nixos.org/nix-latest/nix-installer … install --no-confirm --enable-flakes`).
   nix-darwin's first switch renames the installer's `/etc/nix` and shell files to
   `*.before-nix-darwin` itself
3. refuses a leftover Determinate install (`/usr/local/bin/determinate-nixd`) and points at
   `scripts/nix-impl-switch.sh`
4. clones this repo to `~/Developer/github.com/kattakath/nix-config` and activates
   `#macos` under `sudo -H`

The clone path is **load-bearing**: `modules/parts/hosts.nix` plants
`/etc/nix-darwin/flake.nix` pointing there, which is what lets every later rebuild
be a bare `activate` from any directory. Change one, change the other.

That first activation is the only time the long form is needed. Afterwards
`activate` is on `PATH` and `/etc/nix-darwin` exists, so rebuilding is:

```bash
activate                 # from anywhere; self-elevates, prompts Touch ID
```

## It does not manage your SSH keys — on purpose

Key custody is a personal choice, and this fleet's posture is that **a lost
machine's keypair stays lost**. There is no recovery kit, no key transport, no
passphrase-encrypted blob in iCloud. (There used to be — `key-backup`/`key-recover`,
removed 2026-09-15 as early-days scaffolding. Its iCloud Drive leftovers,
`nix-key-recovery/` and two `*.keychain-db` files, outlived it until 2026-12-04, when
they went to the Trash.) The agenix secrets survive a lost keypair anyway. Every one has
two recovery recipients besides the SSH key:
- the operator's **YubiKey** (since 2026-11-28,
  [`secrets-and-keychain.md` § Recovery](secrets-and-keychain.md#recovery--the-yubikey-recipient));
- a plain **age identity kept only in Apple Passwords**, in iCloud Keychain (since
  2026-12-04; `secrets/operator-recipients.nix`). This one survives losing the Mac AND the YubiKey,
  and needs only the Apple ID.

**The iCloud bootstrap kit holds NO secrets:** a README, the bootstrap one-liner, and where
each layer restores from. Secret material lives only in Apple Passwords (that identity), on
the YubiKey, and in GCP Secret Manager. Never put it in iCloud Drive.

**Rotating the Passwords identity: keep it off the clipboard.** macOS's "Allow Handoff" switch
turned itself back ON within minutes, twice, on 2026-12-04, with no click. Each time it had
been verified OFF. So "Handoff off" does not keep a clipboard secret on this Mac: Universal
Clipboard can copy it to the operator's other devices. Type the identity into the Passwords
entry by hand, or accept that brief copy. Pause Maccy either way
(`defaults write org.p0deje.Maccy ignoreEvents -bool true`, then `false`).

**Where it is:** the Passwords entry "age identity: icloudPasswords (nix-config agenix +
claude-state archive)". Its **Password** field holds only the `AGE-SECRET-KEY-1…` line, 74
characters. Its Notes hold the two comment lines, including the public key.

**Using the Passwords identity** (restore, decrypt):
```bash
umask 077; f=$(mktemp)
# Copy the entry's Password field first. Strip whitespace anyway: pasting into the entry
# once added trailing spaces.
{ pbpaste | tr -d '[:space:]'; echo; } > "$f"; pbcopy < /dev/null
AGENIX_RULES=secrets/secrets.nix agenix -d <name>.age -i "$f"   # or: age -d -i "$f" …
rm -f "$f"
```

**Checking it without revealing it:** derive the public key from the field and compare it
with `icloudPasswords` in `secrets/operator-recipients.nix`, printing only match or mismatch:
`age-keygen -y`, with no trimming, so a stray space shows up as a mismatch. Done 2026-12-04
after the line moved into the Password field: 74 characters, no whitespace, MATCH.

Nothing is unrecoverable, because nothing here is a *key to enter*. Every agenix
secret is re-issuable by the vendor that minted it:

| Secret | Re-issue from |
|---|---|
| `gitlab-runner-token.age` | GitLab — re-register the runner |

## After activating, on a Mac whose old keypair is gone

1. **Generate a keypair.** `ssh-keygen -t ed25519`.
2. **Re-upload the pubkey** wherever passwordless auth is wanted — GitHub, GitLab,
   and any host you SSH to.
3. **Repoint agenix** at the new keys, from the repo root inside `nix develop`: put the
   new pubkey in `secrets/operator-key.nix`, and replace the `macos` recipient in
   `secrets/macos-host-key.nix` with the live `/etc/ssh/ssh_host_ed25519_key.pub`. Then `rm`
   each old `.age` and re-create it with its fresh vendor value, by the `agenix -e` command in
   [`secrets-and-keychain.md`](secrets-and-keychain.md) § agenix — two vault models.
   Delete first: `agenix -e` decrypts an existing file before editing, and the new key
   cannot open it. The old ciphertext is encrypted to the
   lost key and to the lost host key; it is not coming back, and does not need to.
4. **Commit and push** `secrets/operator-key.nix`, `secrets/macos-host-key.nix` and the re-encrypted `.age` files.
5. **Finish the rotation by hand** — the steps that do NOT read `operator-key.nix` are listed in
   its own header (`allowed_signers`, and re-adding the key on GitHub as a *signing* key).

Until step 4 lands and you `activate`, `/run/agenix/*` stays empty. That does **not** block activation —
agenix decrypts from its own `org.nixos.activate-agenix` launchd daemon, not
inline in `activate` — but the self-hosted GitLab runner will fail to start until
its token exists. Expected, and harmless if you are not
running CI that hour.

### `raspberry` is the one real lock-out risk

`modules/nixos/core.nix` gives the Pi `authorizedKeys = [ operatorSshKey ]` with
`PasswordAuthentication = false`. Lose the operator key and you cannot SSH, which
means you cannot deploy a replacement key — the fix is a **physical SD reflash**
([`raspberry-sd-flashing-runbook.md`](raspberry-sd-flashing-runbook.md), ~40 min).

AWS hands you a new keypair from its console; a Pi on a shelf does not. The
durable answer is to stop treating a static key as the credential at all —
Cloudflare Access for Infrastructure issues short-lived, IdP-gated SSH
certificates, so the Pi trusts a CA rather than a key you have to keep.

## Conventions worth not re-litigating

- **Upstream Nix via the NixOS installer** (ADR-018), the same one the Tart guests use.
- **Activation goes through this flake's own `#macos` app**, so it uses the
  nix-darwin pinned in `flake.lock`. An earlier bootstrap called the nix-darwin
  flake unpinned and broke mid-run when upstream removed `darwin-rebuild`'s sudo
  self-elevation.
- **`osascript` is for notifications and confirmations only — never for
  authentication or secrets.** Privilege escalation goes through `sudo` (Touch ID,
  via `security.pam.services.sudo_local.touchIdAuth`). Every dialog degrades to a
  terminal prompt when there is no GUI session, so nothing wedges a headless run.

## Manual steps Nix can't do

`darwin-rebuild switch` restores everything declarative, but a few browser/GUI
one-time steps are inherently manual — do these after activating a fresh Mac:

- **App logins / personal tokens** — `gh` / `hf` / `docker` one-time CLI logins, plus one
  Claude Code `/login` per profile (`claude`, then `claude-work` as the work
  account), and any Keychain-stored personal tokens are re-established by hand (Nix
  manages only the *service* secrets via agenix — see
  [`secrets-and-keychain.md`](secrets-and-keychain.md), not personal logins).
- **Claude Code's MANAGED settings need a `/status` check — `nix flake check` cannot verify
  this.** `local.claudeManagedSettings` (on `macos`) writes a root-owned
  `/Library/Application Support/ClaudeCode/managed-settings.json` at activation. Open Claude
  Code and run **`/status`**: `Enterprise managed settings (file)` must appear under **Setting
  sources**. If that line is absent the file is misplaced or unparsed and the whole tier
  enforces nothing, however green the flake check was — claude-code 2.1.260's own words for
  that case are "Managed settings document could not be parsed as a JSON object; none of its
  settings are in effect." `pkgs.formats.json` already guarantees the bytes PARSE, so what
  `/status` actually confirms is PLACEMENT. The residual gap nothing in this repo closes is a
  key this build does not recognise: accepted, listed, enforcing nothing.
  If the fresh Mac already carries an MDM or hand-placed file at that path, activation does not
  clobber it — it ABORTS with exit 2 and names both paths; rename the foreign file by appending
  `.before-nix-darwin`, or set `local.claudeManagedSettings.enable = false`.
- **Tart VM disks are NOT restored by a rebuild.** They live under `~/.tart/`; nothing in this repo restores them.
- **Google Takeout video shows the generic MP4 icon — re-encode with
  `media-transcode`.** Google's Storage Saver tier transcodes to
  **VP9-in-MP4** server-side, and macOS ships no VP9 decoder, so QuickLook can
  never decode a frame. Duration and dimensions still display (container header,
  not a decoded frame), which makes it read as a thumbnail-cache bug rather than
  a codec gap — and only *some* files are affected, since anything Google left
  alone comes back as H.264 and thumbnails fine. Find them with
  `mdfind -onlyin ~/Pictures 'kMDItemCodecs == "vp09"'`, then run
  `media-transcode <file>...` (on PATH from the `modules/features/media-cli/` capsule via
  `local.mediaCli.enable`; it left this repo in the 2026-09-05 extraction, was renamed
  there, and came back in-tree with ADR-002 wave 5)
  — it detects the codec, re-encodes on the hardware encoder, preserves
  the dates, and skips anything already editor-safe. The container is not the
  problem, so a remux cannot help; only a re-encode does.

  A QuickLook plug-in is **not** a way around this. `quicklook-video`
  (Marginal/QLVideo) was tried and removed: what it ships are macOS **Media
  Extensions**, and its format reader's `MTFileNameExtensionArray` claims
  mkv/webm/avi/wmv/flv/rm but **not `mp4`** — Apple parses MP4 natively, so the
  extension is bypassed before the codec question is asked. Its decoder also
  advertises VP9 as `VP9 `, while the tag MP4 actually carries
  (`kCMVideoCodecType_VP9`) is `vp09`. Verified on macOS 26.6.2 with QLVideo
  3.11, extensions enabled and rebooted: no thumbnail, and no `qlvideo` process
  ever spawned — a lossless remux to `.mkv` did not help either.

- **A daemon-level `nix.settings` change: check the daemon took it.** nix-darwin owns
  the daemon (`org.nixos.nix-daemon`) and `/etc/nix/nix.conf`. On a changed `nix.conf`, the
  pinned nix-darwin's `system.activationScripts.nix-daemon` sends the daemon a `HUP`
  (`modules/nix/default.nix` in that input). Whether every setting reloads on `HUP` is not
  measured here. If a setting looks ignored, restart it (needs sudo):

  ```bash
  sudo launchctl kickstart -k system/org.nixos.nix-daemon
  ```

  Determinate era (before 2026-11-27): activation never restarted Determinate's daemon, so a
  changed `trusted-users` stayed inert across two activations (measured 2026-09-15).

  **Verify BEHAVIOURALLY, never with `nix config show`.** That command reports
  the client's parse of the file, so it says "true"
  the moment activation finishes and can never distinguish a daemon that picked
  the setting up from one that did not. Each setting needs its own probe. For
  `trusted-users`, attempt a restricted override (e.g.
  `--narinfo-cache-negative-ttl 0`) and check it is not refused. For
  `auto-optimise-store`, add two differently-NAMED files with IDENTICAL bytes
  and compare inodes — different store paths, one inode means the daemon
  deduplicated on the way in:

  ```bash
  d=$(mktemp -d); echo probe-$$ > "$d/alpha.txt"; cp "$d/alpha.txt" "$d/beta.txt"
  a=$(nix store add-path "$d/alpha.txt"); b=$(nix store add-path "$d/beta.txt")
  [ "$(stat -c %i "$a")" = "$(stat -c %i "$b")" ] && echo deduplicated || echo NOT
  ```

  (`stat -c` is GNU syntax on purpose: this fleet puts GNU coreutils ahead of
  the BSD tools on `PATH`, so a bare `stat` is GNU's — reach for
  `/usr/bin/stat -f` only when you specifically want the BSD one. The two probe
  paths are garbage and the background collector now reaps them on its own.)

## Hand-placed files that never come back from a rebuild (ADR-004, 2026-09-20)

These are the operator's CONTENT; the flake ships only their shape. A fresh Mac needs them
restored — a missing one degrades silently. A row marked **Drive** has ONE copy, in the
operator's Google Drive (`Machine Config`), and its local path is a symlink into it: sign in to
Google Drive for desktop, mark that folder *Available offline* (a missing `local.inc` makes git
commit as the default identity without a word), then recreate the symlink. The **Shape** column
is for writing one from scratch.

| File | Why it is not in Nix | Shape |
|---|---|---|
| `~/.aws/config` | account ids / start-URL ids are reconnaissance; every user's differs | **Drive.** copy `~/.aws/config.example` (written by `local.cloudCli.aws`) or `aws configure sso` |
| `~/.config/git/local.inc` | which org/folder authors as which identity is the operator's alone | **Drive.** the ONE include `modules/home/default.nix` names unconditionally; holds `[includeIf "gitdir:…"]` / `[includeIf "hasconfig:remote.*.url:…"]` blocks, each `path = <identity>.inc`. |
| `~/.config/git/<identity>.inc` (each one `local.inc` routes to) | personal/work/client mailboxes | **Drive.** `[user]` + `email` (+ `name` where the identity's name differs) |
| `~/.config/git/allowed_signers` | lists every mailbox you author as | **Drive.** `<mailbox> namespaces="git" <your ssh public key>`, one line per address; signing works without it, only VERIFYING needs it |
| `~/.config/nix-config/claude-settings.overlay.json` | optional local settings | **None needed since 2026-11-01** (no private repo; client sign-ins are official connectors). Hand-place only if you want a local override, then `activate` |
| the login Keychain's secrets | never in Nix | `macos` runs `programs.secrets.backend.type = "gcp"` (since 2026-10-17): `gcloud auth login` → `secrets-rehydrate`, both under `CLOUDSDK_CONFIG=~/.config/gcloud-nix-config`. Or `secret set …` by hand |
| the PGP secret key (GnuPG keyring) | a private key; it travels as a Keychain entry instead | AFTER `secrets-rehydrate`: `secret exec V=<pgp-key-entry> -- sh -c 'printf %s "$V" \| base64 -d \| gpg --import'` (find the entry with `secret ls`; swap `--import` for `--show-keys` to check the entry without importing — that is the form tested 2026-10-17; the `pgp-ops` plugin's skill carries the full procedure). `~/.gnupg/gpg-agent.conf` is DECLARED (`hosts/macos.nix`) and comes back by itself |
| `~/.config/nix-config/raspberry-wifi-roster.json` | the household SSIDs and which one is the failover are the operator's alone | **Drive** (`Machine Config/raspberry/wifi-roster.json`). `{"networks":[{"ssid":"…","role":"primary"},{"ssid":"…","role":"failover"}]}`, most-preferred FIRST; SSIDs only, PSKs stay in the Keychain. Without it `raspberry-wifi-creds`/`raspberry-provision --wifi`/`raspberry-flash` REFUSE (by design) — `packages/raspberry-provision.nix` § THE ROSTER |
| `~/.config/nix-config/torrent-policy.json` (a symlink) | the share limits and orphan age are the operator's alone | **Drive** (`Machine Config/`). Schema v2 (each `shareLimits[]` item has a non-empty `categories`; a v1 file still renders, but `torrent-policy-run` refuses it with 78 once a `radarr`, `sonarr` or `imported` torrent exists): `modules/features/torrent/packages/torrent-policy-render.py`. Missing or dangling, the hourly `nix-torrent-policy` agent exits 78 (zero deletes): that is the safe default. Before enabling the policy, in this order: (1) set qBittorrent's default save path to `~/Downloads/torrents` (`services.torrent.server.savePath`) in Settings > Downloads: the job sweeps that folder for orphans and refuses (78) on any other path; (2) move every existing torrent into it (select all > Set location): `torrent-policy-run` refuses (78) while any torrent's save path lies outside, because a share-limit delete there skips the recycle bin and is permanent; (3) run `torrent-policy-run --dry-run` with the policy still `enabled:false` (a dry run runs anyway; a plain run while disabled prints `torrent-policy-run: policy disabled; skipped`); (4) set `enabled:true` |
| `~/.config/qBittorrent/qBittorrent.ini` | the app owns it and rewrites it; Nix never writes it | **Configure BEFORE the first `activate`.** The start gate requires exactly these keys (`torrent-stack-check --ini-only` names each class still wrong; fleet-doctor SKILL.md § E15 maps them): `[Network]` `Proxy\Type=SOCKS5`, `Proxy\IP=127.0.0.1`, `Proxy\Port=` the roster's `torrent` listener port (`services.torrent.server.lanePort`), `Proxy\AuthEnabled` absent or `false`, no `Proxy\Username`/`Proxy\Password` key at all, `Proxy\Profiles\BitTorrent=true`, `Proxy\Profiles\Misc=true`, `Proxy\Profiles\RSS=true`, `Proxy\HostnameLookupEnabled=true`, `PortForwardingEnabled=false`; `[BitTorrent]` `Session\ProxyPeerConnections=true`, `Session\LSDEnabled=false`, `Session\AnonymousModeEnabled=true` (DHT and PeX may stay on: the lane is `socks5-udp`); `[WebUI]` `Address=127.0.0.1` and a `Password_PBKDF2` line. Not gated, but Prowlarr's client needs it: `[WebUI] LocalHostAuth=false`. **The hash:** qBittorrent writes `Password_PBKDF2` only when a password is set in its Web UI (`qbittorrent-nox --help` has no password flag), so either copy that line from the old Mac's ini, or bootstrap once: when `torrent-stack-check --ini-only` reports `WEBUI-TEMP-PASSWORD` as its ONLY finding (the proxy keys are clean, so it runs proxied), run `qbittorrent-nox --confirm-legal-notice` by hand, log in at `http://127.0.0.1:8080` with the temporary password it prints, set one in Tools > Options > Web UI, then Ctrl-C it at once (left running, the agent passes the gate within 30 s and restart-loops on the held port). Until it is clean, the `nix-qbittorrent-nox` start gate exits 78 and never execs (`torrent-stack-check --ini-only`; a missing ini counts as not clean), and launchd retries it every 30 s (`ThrottleInterval`), so seeding it needs no restart |
| `~/.local/state/{radarr,sonarr,prowlarr,jackett}` (each app's own database) | the apps own them and keep their settings there, which only their API writes | **Only with `services.torrent.server.library.enable`. After the FIRST activation** (the four agents up, `torrent-stack-check` clean), run in order: `torrent-library-sync` (Recyclarr over the pinned TRaSH guides, offline: the `Malayalam` quality profile, sizes and the `Language: Not Original` format), then `torrent-library-setup` (idempotent; `--dry-run` reads only; prints `set`/`ok <app> <key>` lines, never a key or a title; exit 78 = an app is down). The lists' automatic add stays **off** until you re-run with `--auto-add on` after seeing the first list counts. Sonarr's TMDb Discover list needs your TMDb sign-in in its UI first (setup prints `need sonarr tmdb-signin` and enforces the list on the next run); Jackett's server proxy is seeded by its start gate, not by setup |
| `~/.config/nix-config/android-devices` (a symlink) | ties a device name (`samsung`) to its hardware serial | **Drive** (`Machine Config/android-devices`, mode 0600). One `<name> serial <ro.serialno>` or `<name> avd <avd-name>` line each; the serial comes from `adb -s <id> shell getprop ro.serialno`. Without it only the built-in `pixel` name (the emulator) resolves — `packages/android-phone.nix` § device names |
| WireGuard tunnel confs | each holds a private key | **Drive** (`Machine Config/WireGuard/<NAME>.conf`, mode **0600**), with NO local symlink: import each into WireGuard.app straight from that folder, except the archived download of a key that is now a wg-egress role (one key, one consumer). The `nixos` guest has no WireGuard (`hosts/nixos.nix`). Adding or retiring one: § WireGuard confs below |
| `~/.config/mail-cloak` (a symlink into Drive's `Machine Config`) | the SMTP-egress config: mailboxes and the SOCKS port | **Drive.** No WireGuard conf is read from it: the SMTP proxy is the wg-egress consumer `mail` (agenix role key, `hosts/macos.nix` `services.egress.server`, ADR-023) |
| the wg-egress role keys (`secrets/wg-<role>.age`) | private keys | **agenix**, written by the operator with `agenix -e` (`.claude/rules/wg-egress.md`). They come back with the agenix host key; no `~/.config` file and no Drive conf is read by a lane |
| `~/.claude/rules/operator-persona.md` (a symlink) | who the operator is (role, background) fails "the same for a different person?" | **Drive** (`Machine Config/claude/operator-persona.md`). A Markdown rule beside the Home Manager `brain-signals-context` one, so it reaches subagents too; absent, agents just lose the calibration |
| `~/.config/nix-config/claude-state-archive-dest` (a symlink) | where the Claude archive lands is the operator's Drive | **Drive, a symlink to the FOLDER** `Backups/claude-state`, then mark that folder **Online only** (§ Restoring Claude state). Absent or dangling, the daily archive fails loudly and its freshness alert fires |
| `~/.gnupg/gpg.conf` | names the key id, and the public repo must not | **Drive.** `encrypt-to <your fingerprint>` + `default-key <your fingerprint>` — `encrypt-to` makes every message also readable by you later |

### WireGuard confs — adding and retiring one

WireGuard.app is the only system tunnel (`masApps.WireGuard`, `hosts/macos.nix`). Drive holds
the one durable copy of each conf: a provider that does not keep client private keys shows the
key only in the file downloaded when the slot is generated, so a lost file means a regenerated
slot. One conf is one account key slot. Whether a server change edits only the `Endpoint` line
depends on the provider: it does when every server shares one server key (compare the peer
`PublicKey` across two confs), but where each server has its own key the peer `PublicKey`
changes too, and an Endpoint-only edit gives a handshake that silently never completes.

**Add** — Drive first, then the app:

1. `install -m 600 <download> "<Drive>/Machine Config/WireGuard/<NAME>.conf"` — `install -m 600`,
   not `cp`: a browser download lands **0644**. Some providers name every download the same
   (`wireguard.conf`), so the install step is also where the file gets its slot's `<NAME>`.
2. Verify the copy by key HASH, never by printing the key: run
   `grep -i '^PrivateKey' <file> | shasum -a 256 | cut -c1-12` on both files; the two must match.
   An agent's `grep` (or `cat`, or Read) on a conf in that folder is denied
   (`readOnlyGlobs`, `modules/_lib/secret-read-paths.nix`), so this check is the operator's.
3. Import the Drive file into WireGuard.app, connect once, and check the exit in Display My IP.
   A freshly generated key can take ~20 s to its first handshake: wait ~30 s (or retry once)
   before calling the exit dead. "Connected" alone proves nothing, so a dead key shows it too.
   A key that becomes a wg-egress role (below) skips this import: check its exit through its
   lane's listener instead.
4. Delete the `~/Downloads` copy only once Drive has the file: a local, checkable signal is
   a Drive item-id extended attribute on the Drive copy
   (`xattr <file> | grep -q '^com\.google\.drivefs\.item-id'` succeeds; the attribute's full
   name carries a `#S` suffix, so `xattr -p` with the bare name fails). Never keep a copy there.

**One key, one consumer.** A key that is a wg-egress role (`secrets/wg-<role>.age`) is **never
imported** into WireGuard.app, not even as a standby that is never started: WireGuard roams each
key to its last authenticated endpoint, so two live peers on one key knock each other's egress
off, and an imported tunnel is one click from being live. A lane that needs a slot gets its own
role. Its downloaded conf may stay in Drive as an archive; `/fleet-doctor` § E13 then lists it as
`DRIVE-ONLY`, which is never cleared by importing it. E13 compares names only, so it cannot see an
app tunnel that shares a role's key: keeping them apart is this routine's job.

**Verify a provider-panel change by reload AND slot count.** After deleting or generating a slot
in the provider's web panel, reload the page fresh and count the slots against what you expect:
the page can lag the server (measured 2026-12-03: one reload still showed a deleted slot and
lacked a newly created one). Do not file or retire a conf on a single page view.

**Retire** — no lane reads a Drive conf by path (wg-egress reads its role keys from agenix), so
retiring a role's key is a roster change first (`agenix -e` and `hosts/macos.nix`). Then remove
the tunnel in WireGuard.app, if any, and move the conf to the Trash. The same check applies before a rename. `/fleet-doctor` § E13
reports app-only and Drive-only names, and any conf not at mode 0600.

## Restoring Claude state from the archive

`local.claudeStateArchive` (`modules/home/claude-state-archive.nix`) writes, per profile
(`personal` = `~/.claude` + `~/.claude.json`, `work` = `~/.claude-work`), into
`<dest>/<profile>/`, where `<dest>` is the folder the hand-placed link above points at:

| File | Holds | Kept |
|---|---|---|
| `claude-<profile>-YYYY-MM.sealed.tar.zst.age` | transcripts, subagents, tool results and plans last modified in that month | forever |
| `claude-<profile>-mtd.tar.zst.age` | this month's changes **plus the small set in full**: memory, `history.jsonl`, `.claude.json`, `skills/`, personal `plans/`, and (personal) the encrypted `gcp-foundation` tfstate | latest only, rewritten daily 03:30 |

Every file is encrypted to `operatorKeys` (`secrets/operator-recipients.nix`): the operator
SSH key, the YubiKey and the Apple Passwords identity. Member paths are relative to `$HOME`.

**Work profile — dated exception (2026-12-04):** no employer store is named for it, so the
work archive sits in personal Drive (its own `work/` folder, ciphertext only). The note is in
the module's header; revisit when an employer store exists.

**Online only:** Google Drive for desktop has no CLI, `defaults` key or file attribute that
sets a folder online-only (checked 2026-12-04: its 22 documented config keys, its
`fileproviderctl` actions, and its bundled MCP server's tools). It is ONE click: in Finder,
right-click that folder ▸ **Offline access** ▸ **Online only**. Without it, a folder under a
parent pinned *Available offline* inherits the pin, and the whole archive is also kept on
the Mac's disk (check: the `claude_state_archive_on_disk_bytes` gauge, or status.json's
`destOnDiskBytes`, near `destTotalBytes` = still downloaded).

**Restore**, BEFORE the first `claude` / `claude-work` session in each profile (do `/login`
last, or the new session's `.claude.json` and `history.jsonl` collide with the archive's):

```bash
# The identity: the YubiKey stub, or the Passwords identity (§ "Using the Passwords
# identity" above, into "$f"). Plaintext goes only to the pipe, then into ~.
id=~/.config/age/yubikey-agenix-primary.txt          # re-create: age-plugin-yubikey --identity
d="<dest>/personal"                                  # then again for work; the path has spaces
for a in "$d"/*.sealed.tar.zst.age "$d"/*-mtd.tar.zst.age; do   # globs sort, so months go oldest-first
  age -d -i "$id" "$a" | zstd -d | tar -x --keep-newer-files -C ~
done
```

- **Order matters:** sealed months oldest-first, the month-to-date LAST. Transcripts are
  append-only, so the newest copy of a file wins. Memory comes only from the month-to-date,
  so a memory file deleted on purpose stays deleted.
- **If a session already ran,** extract `.claude.json` and `history.jsonl` from the
  month-to-date to a side path and merge by hand.
- **The tfstate** lands at `~/.local/state/nix-config-gcp-foundation/terraform.tfstate`;
  `nix run .#gcp-foundation-plan` must read clean.
- **Verify the recipients without restoring:** `claude-state-archive --dry-run-roundtrip`
  encrypts a synthetic payload to the real recipients and decrypts it with the YubiKey (PIN
  and touch at a TTY); it prints only `ROUNDTRIP OK` or `ROUNDTRIP FAIL`.
- **A recipient change strands sealed months:** they stay readable only by the old set.
  On a YubiKey swap, re-encrypt each sealed file (`age -d -i <old> | age -R <new set>`),
  as `agenix -r` does for the secrets.

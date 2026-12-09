# Secrets — agenix vault + login Keychain

The detail behind [`CLAUDE.md`](../CLAUDE.md) § Security. `CLAUDE.md` states the hard rules;
this file holds the mechanism, the history, and the two documented footguns.

**The one rule above all:** the `/nix/store` is world-readable, so a plaintext secret never
goes in a `.nix` file — not as a literal, not in a comment, not in an `args` list.

## Three coexisting models — which one a secret uses is decided by WHERE it must exist

Not one model with exceptions: three, each owning a different place a secret has to be.

| Model | Owns | Bound to | Recovery |
|---|---|---|---|
| **agenix** (`secrets/*.age`) | host-bound material a NixOS or macOS *system* needs at activation — runner App keys, the GitLab token | an SSH host key (+ the operator key) | re-issue from the vendor; re-encrypt |
| **Firmware-partition planting** (`local.firmwareProvisioning`) | what `raspberry` needs *before* it has a host key at all — the tunnel token, Wi-Fi | the SD card's FAT `FIRMWARE` partition | `raspberry-flash` / `raspberry-provision` plant it again |
| **Secret Manager → login Keychain** (`local.keychainSecrets.backend`, ADR-004) | the operator's *personal* tokens, injected into every shell | the operator's Google identity; the Keychain is a fast local cache | `gcloud auth login` → `secrets-rehydrate` — off by default (`backend.type = "none"`); **`macos` runs `"gcp"` since 2026-10-17** (#826) |

The first two are unchanged by ADR-004 and never will be touched by `secrets-*`: agenix stays
the Pi/firmware side's owner. Only the third gains a durable source of truth, and only on a
host with `backend.type = "gcp"` — `macos` since 2026-10-17. Without it the login Keychain is the
ONLY copy. Even with it, the durable copy holds only what `secrets-push` has pushed, so run
`secrets-status --all` before wiping a Mac: plain `secrets-status` prints EXCEPTIONS ONLY
(drift or a missing side on a backed-up item, a project secret no Keychain item claims) and
exits `2` when there are any, so a Keychain-only item (normal: only what cannot be re-issued
is pushed) is silent there. A secret that never belongs in a Keychain carries the annotation
`keychain=none`, set by whatever owns it (`tasks-mcp-jwt-signing-key`'s terranix stack). `secrets-push` is CAPPED at `backend.maxVersions` billable
versions (default: the free tier, bound once in `modules/features/keychain-secrets/free-tier-versions.nix`;
`--allow-billable` accepts the charge, and every run prints `active versions: N/<cap>`, `secrets-push --count`
alone), so push only what cannot be re-issued. It keeps ONE version, so there is no rollback: the
capsule [README](../modules/features/keychain-secrets/README.md)'s `secrets-push` row is the one home of
those mechanics. Run every `secrets-*` command with
`CLOUDSDK_CONFIG=~/.config/gcloud-nix-config`, where the canonical Google account is active (the
`hosts/macos.nix` comment says why). The four commands (`secrets-status`, `secrets-rehydrate`,
`secrets-push`, `secrets-resolve`), the `mode = "reference"` export and the annotation-based
mapping are documented in the capsule's README § Backend; the rule that activation never calls
any of them is `ast-grep/rules/activation-must-not-touch-secrets.yml`.

## agenix — two vault models

Encrypted secrets are committed via **agenix**: recipients are declared in
`secrets/secrets.nix` (pure age/SSH, **no `ssh-to-age`**), ciphertext lives in
`./secrets/<name>.age`.

The committed secrets (`secrets/secrets.nix` is the list) follow **two different models** — one
operator-only, the rest host-decrypted. Assuming one model covers all of them is the mistake to avoid.

### 1. `cloudflared-token.age` — operator-only

`raspberry`'s Cloudflare tunnel token, encrypted to the **operator's keys alone**: `operatorKeys` in `secrets/operator-recipients.nix`, the one
list of them (§ Recovery).
This is the **operator-only vault** model: the operator decrypts it on the Mac and plants it on
`raspberry`'s SD card FIRMWARE partition, where the in-tree `modules/features/firmware-secrets/`
capsule's
`local.firmwareProvisioning` copies it into a `/run` file at boot. **`raspberry` never decrypts it
on-device.**

Why not host-decrypt it? agenix binds a secret to the host's SSH host key, and a fresh SD flash
**rotates that key** — which would break decryption and kill the tunnel, the sole remote path
into `raspberry`. For this secret, host-decryption is a lockout risk.

**Storing a rotated token.** The plaintext is ONE line, `TUNNEL_TOKEN=<token>` — the line
`cf-tunnel-apply` prints, and the shape `raspberry-provision` refuses to plant without. From the
repo root, inside `nix develop`, with `age-plugin-yubikey` on PATH (it is on `macos`; age needs it
to encrypt to the YubiKey recipient, never the device):

```bash
pbpaste | AGENIX_RULES=secrets/secrets.nix agenix -e cloudflared-token.age   # the copied TUNNEL_TOKEN= line
```

Piped stdin replaces the cleartext and needs no decrypt identity (agenix's `agenix.sh`: "Piped
input replaces the cleartext without needing a decryption identity"); without the pipe it opens
`$EDITOR` on the decrypted file instead. agenix encrypts to every `operatorKeys` recipient, so the
YubiKey stays on it. Commit the `.age`, then re-plant (`raspberry-provision -- --token`).

### 2–5. `gh-app-dontsell-ai-key.age`, `gh-app-fleet-key.age`, `gitlab-runner-token.age`, `chrome-enrollment-token.age` — host-decrypted on `macos`

The three credentials the `macos` CI runner lanes need, plus Chrome's browser enrollment token.
Recipients are the operator **plus the `macos` SSH host key**, so these *are* decrypted at
activation into `/run/agenix/<name>` by the host itself.

| Secret | Consumer | Content |
|---|---|---|
| `gh-app-dontsell-ai-key.age` | `local.macosGithubRunner` (`modules/darwin/github-runner.nix`) — the bare-metal runner **daemons**; root-owned, read before the drop to `_github-runner-NN` (`github-runner.nix` § PRIVILEGE SPLIT) | GitHub App RS256 `.pem` |
| `gh-app-fleet-key.age` | `local.tart.githubRunners.*` (the `tart-vms` capsule, `hosts/macos.nix`) — the login-user Tart **agents** | the *same* App's RS256 `.pem` |
| `gitlab-runner-token.age` | `local.tart.gitlabRunner` — renders `config.toml` at agent start | the bare `glrt-` token, one line |
| `chrome-enrollment-token.age` | `local.chromeEnterprise` (`modules/darwin/chrome-enterprise.nix`) — the only one with a custom `path`: agenix links it to `/Library/Google/Chrome/CloudManagementEnrollmentToken`, where Chrome reads it as the login user | the bare enrollment token, one line |

**The two `gh-app-*` files hold identical key material, and that is deliberate — not duplication
to clean up.** Both authenticate as the `ismailkattakath-ci` App (`fleetAppId` in `hosts/macos.nix`), but an agenix
secret has exactly **one** owner, and the consumers run as different users (root, for the runner
daemons, vs. the login user, whose Tart agents need a GUI session for Virtualization.framework).
Rotating the App key therefore means re-encrypting **both**, with `age -R` and a recipient-tag
check — never `agenix -e`. `secrets/secrets.nix` carries the full App history (this App replaced
the retired `kattakath-fleet-ci`, `kattakath-ci` and `dontsell-ai` Apps on 2026-09-06) and the
two-key split against the `kattakath` org secret `CI_BOT_APP_PRIVATE_KEY`.

That is safe here for the reason it wasn't for `raspberry`: `macos` is a persistent machine whose host
key isn't reflashed, and the keys never leave it. Every GitHub runner registration uses the App
key to mint a fresh ~1 h installation token, so no long-lived bearer credential is stored or
transmitted. (The GitLab `glrt-` token is the exception — it is long-lived by design; rotating it
means re-registering the runner.)

> **The host-decryption path is LIVE.** Earlier revisions of this repo's docs said agenix's
> host-decrypt mechanism was "used by NOTHING" — that was true only between the runner's
> retirement (2026-07-16) and its revival (2026-08-23). Don't repeat it.

When changing recipients, **re-key**: `AGENIX_RULES=secrets/secrets.nix agenix -r`. The `macos` host key pinned in
`secrets/secrets.nix` was re-verified 2026-08-23 after a host-key rotation had silently
invalidated the previous pin — verify it against the live
`/etc/ssh/ssh_host_ed25519_key.pub` before reusing that value.

Edit any secret from the repo root, inside `nix develop` (the only place `agenix` is installed):

```bash
AGENIX_RULES=secrets/secrets.nix agenix -e <name>.age    # uses ~/.ssh/id_ed25519 directly — no SOPS_AGE_KEY_FILE ceremony
```

The bare `agenix -e secrets/<name>.age` form fails: agenix looks for `secrets.nix` only in the
current directory, then resolves `<name>.age` from the rules file's own directory.

History: agenix was adopted **2026-07-08**, replacing **sops-nix** — a deliberate preference for
the simpler age/SSH model. The older `/etc/secrets` operator-placed model was retired in #109.
The `cloudflared-connector` module still *defaults* `tokenFile` to
`/etc/secrets/cloudflared-token` for hosts that don't opt into agenix, but `raspberry` overrides it
to a `/run` file planted from the FIRMWARE partition.

### Recovery — the YubiKey recipient

Every `.age` file has a second operator recipient since 2026-11-28: the operator's YubiKey, as
an `age-plugin-yubikey` PIV recipient (`yubikeys.primary` in `secrets/operator-recipients.nix`). So a lost
`~/.ssh/id_ed25519` no longer costs the operator-only secret, and the host-decrypted four are
recoverable too. The host side is unchanged: activation still decrypts with the `macos` host
key, and the YubiKey is never attached to it. (age's SSH recipients are `ssh-ed25519`/`ssh-rsa`
only, with no `-sk` FIDO2 keys, which is why the YubiKey enters through the PIV plugin.)

| Fact | Value |
|---|---|
| Slot | PIV retired slot 1, name `agenix-yubikey-primary`, pin-policy `once`, touch-policy `cached` |
| PIN / PUK | set by the operator (not the factory defaults); held by him, never written here |
| Management key | PIN-protected |
| Identity stub | `~/.config/age/yubikey-agenix-primary.txt` (mode 600): a slot pointer, not a key; per-device, never committed. `age-plugin-yubikey --identity` re-creates it from the key |
| Plugin | `age-plugin-yubikey`, on PATH on `macos` (home.packages). age needs it to ENCRYPT to the recipient (no device needed) and to decrypt (PIN + touch) |

```bash
# Decrypt with the YubiKey alone (to a file or a pipe you control; never to a terminal you share):
AGENIX_RULES=secrets/secrets.nix agenix -d <name>.age -i ~/.config/age/yubikey-agenix-primary.txt
# A lost id_ed25519: put the NEW operator key in secrets/operator-key.nix, then re-key from the YubiKey:
AGENIX_RULES=secrets/secrets.nix agenix -r -i ~/.config/age/yubikey-agenix-primary.txt
```

Both run inside `nix develop`. Both prompt (an SSH passphrase or the PIN, plus a touch), so
they need a real terminal. An agent hands them over with `ghostty-split --type-only`, and
`agenix -d` is deny-listed for it anyway. With `-i`, agenix uses ONLY that identity, so a pass
proves the YubiKey itself decrypts.

- **Lost YubiKey:** `id_ed25519` still decrypts everything. Generate a new slot identity on a
  replacement, swap the recipient in `yubikeys` (`secrets/operator-recipients.nix`), and `agenix -r`.
  The Claude state archive reads the same file: re-encrypt its sealed months too
  ([`new-mac-runbook.md`](new-mac-runbook.md) § Restoring Claude state).
- **A spare:** one more `yubikeys` entry, then `agenix -r`.
- **Both lost:** back to vendor re-issue (the runbook's posture).

The 2026-11-28 re-key was verified two ways. Every file's header gained one `piv-p256` stanza
with its SSH stanzas intact. A decrypt of `cloudflared-token.age` to /dev/null with only the
stub (PIN + touch) passed. `agenix -c` cannot check non-SSH recipients, so it reports the
YubiKey line as ✗ by design.

## Personal tokens — the login Keychain

Personal tokens live in the macOS **login Keychain** (the single source of truth) or come from
one-time CLI logins (`gh`/`hf`/`docker`/`claude`). Never literals in `.nix`.

A darwin-only loader (from the `modules/features/keychain-secrets/` capsule via
`local.keychainSecrets`, installed to `~/.config/secrets/loader.sh` — the path
`modules/darwin/core.nix` derives `launchd.user.envVariables.BASH_ENV` from, by reference, so
the two halves cannot drift) exports every registered secret into **every**
shell — sourced from zsh's `.zshenv` (via `envExtra`) and bash's profile + `.bashrc` +
`$BASH_ENV`, **NOT** just the login `~/.zprofile`/`~/.bash_profile`. The old login-only wiring
silently starved non-login shells: `zsh -c`, Claude Code's Bash tool, scripts, launchd.

It reads the Keychain at most **once per process tree** (a `__SECRETS_KEYCHAIN_LOADED`
sentinel, exported so descendants inherit and short-circuit; ~470 ms paid once at the tree
root). `SECRETS_DEBUG=1` reports which secrets loaded/failed (names + lengths + exit codes,
**never values**).

### The `secret` command

The store is managed with a single noun-verb command **`secret <verb>`** (the primary interface;
from the `modules/features/keychain-secrets/` capsule). **There is no `secret get`** — it was removed so that
printing a value is always an explicit, named act (`reveal`), never the path of least
resistance:

| Command | Effect |
|---|---|
| `secret set <KEY> [VALUE]` | store (hidden prompt if no VALUE) |
| `secret copy <KEY>` | to the clipboard, concealed + auto-cleared |
| `secret exec <KEY> -- CMD` | into the command's env; never stdout |
| `secret fp <KEY>` | digest + length + mdat, never the value |
| `secret reveal <KEY>` | PRINT it — the only printing verb, use last |
| `secret rm <KEY> [--force]` | remove; refuses while a reader names it (below) |
| `secret ls [--long]` | list (`list` also accepted) |
| `secret bind <KEY> <ENV>` | export it as `$ENV` in every shell |
| `secret unbind <KEY>` | stop exporting it; reach it via `copy`/`exec`/`fp` |
| `secret adopt <KEY>` | register a Keychain item added outside this CLI |
| `secret load` | reload the whole store into the current shell — the shell-function-only fix for a manually-unset var |

Each is a **shell function** (`set`/`rm`/`bind`/`unbind`/`load` also mutate the current shell —
export/unset/reload) backed by a **PATH binary** *and* a **`nix run .#secret -- …`** app (`load`
is function-only). `set-secret <KEY> [VALUE]` remains as a back-compat
**alias** for `secret set` (`remove-secret` was retired 2026-12-04: use `secret rm`); `set-secret` is also a flake app,
`nix run .#set-secret -- KEY [VALUE]`, which only persists (no shell to export into). The mutating verbs forward to `set-secret` so the
Keychain/index logic lives once, and the Keychain index (`__set_secret_index__`) is
authoritative — so **secret names sit in `.nix` only where a launcher needs one**.

**`secret rm` scans for readers first, and refuses while it finds one.** Repos alone are not
enough: under the no-data-in-repos rule, a project's live config often sits in the operator's
Drive data folders, and its repo holds only test fakes. The scan (in `set-secret --remove`, which
`secret rm` and both shell functions reach) greps the item NAME, and the env var the index binds
it to, across:
1. every repo under `~/Developer`, at its committed `HEAD` (`git grep`; worktrees skipped);
2. `~/Library/LaunchAgents`, and the item's own `secret bind` env binding;
3. `~/.config` (the backup manifest `refs.tsv` excepted: it names every backed-up item);
4. **every directory in `SECRET_READER_DIRS`** (colon-separated) or, when that is unset, in the
   hand-placed file `~/.config/secret/reader-dirs` (one directory per line, `#` comments, 0600).
   The file lets new shells and non-interactive agents share one list. Point it at the Drive
   folders holding configs that name Keychain items, such as a project's `config` folder and
   Machine Config. The repo carries no path. With neither set, the scan says `NOT scanned`,
   and so does a listed dir that is missing. (2026-12-04: an earlier manual "no reader" check
   skipped the Drive configs and cleared two live items for removal; this closes that gap.)

It prints LOCATIONS only, `path:line`, never the matching line (a line can hold a value). With
any reader it exits 3 and deletes nothing; `secret rm <KEY> --force` deletes anyway, after the
same list. With none, it deletes as before. It does not check GCP Secret Manager; it names that
check instead: run `secrets-status --all`. A doc that names the item counts as a reader too, so
retiring a documented item takes `--force` once the real readers are gone.
Tested by `checks.<system>.keychain-secrets-rm-reader-scan`.

Why (2026-12-04): a manual check that skipped the Drive configs cleared two `proxy:*`
placeholder items for removal. One Drive-side config still read them, and that project's runs
stopped (exit 8) until the items were restored.

### Cloudflare tokens — scoped, and deliberately NOT ambient

There are several Cloudflare entries, and the split is the point. **Which handle you reach
for is not cosmetic** — the broad one is refused on the newest API surface:

| Keychain entry | Scope | Bound to an env var? |
|---|---|---|
| `cf:cloudflare.com:raspberry-tunnel` | Account **Cloudflare Tunnel:Edit** (Personal only) + **DNS / Zone Settings / Dynamic URL Redirects :Edit** on `kattakath.com` + `snoringirl.com`. No Access scope, so the `cf-tunnel` stack uses `:api` for now (`infra/cloudflare/raspberry-tunnel.nix`, ADOPTION IS IMPORT-FIRST) | **no** — `secret exec` only |
| `cf:cloudflare.com:mcp-portals` | **Renamed 2026-12-03 from `cf:cloudflare.com:mcp-public`** (same token). **LIVE since 2026-11-14:** the `cf-mcp-portals` stack's token, and the only handle that works on `/access/ai-controls/mcp/*`. It had no consumer from 2026-10-02 (the `mcp-public` stack's deletion) until then. **Never `secret rm` it** | **no** |
| ~~`cf:cloudflare.com:mcp-connector`~~ | **ORPHANED 2026-10-02.** Was the published gateway's tunnel connector token (a credential the connector ran with, not an API token). `nix-mcp-tunnel-connector` no longer exists | **no** |
| `cf:cloudflare.com:api` | broad (both accounts, all zones) — ad-hoc work, and the stacks no scoped handle serves yet (the `cf-*` wrappers' own hints in `modules/parts/terranix.nix` name it) | **no** (was bound, now unbound) |

**Not Cloudflare, same lane:** `hc:healthchecks.io:api` is the healthchecks.io project's
read-write **API key**, used only by `hc-checks-{plan,apply}` as
`secret exec HEALTHCHECKSIO_API_KEY=hc:healthchecks.io:api -- …` (unbound, like the tokens above).
It is not the **ping key**, `hc:healthchecks.io:ping-key` — that one only pings, and reaches
`raspberry` as the FIRMWARE-planted `heartbeat-ping-key`, written from the Keychain over stdin
(`docs/raspberry-sd-flashing-runbook.md` § 4b; consumer `modules/nixos/heartbeat.nix`).

**Measured 2026-09-14, and worth keeping although its subject is gone:** `cf:cloudflare.com:api`,
despite being the **broad** token, returned **403 Forbidden** on
`/accounts/<id>/access/ai-controls/mcp/servers/*`. The `mcp-public` stack was deleted 2026-10-02 so
there is no longer a plan to abort — but the finding generalises and is the reason the split above
exists at all: **"broad" is not a superset on Cloudflare's newest API surfaces.** A token that
works everywhere you have tried is not evidence it works on an endpoint you have not. Expect to
mint a narrowly scoped handle for each new surface rather than assuming `:api` covers it.

`cf:cloudflare.com:dontsell-dns` was another entry, scoped to `dontsell.ai` only. That zone's
terranix module was deleted on 2026-09-14 (its apex had moved to Vercel out-of-band and the
module had drifted from live DNS on every record), so nothing in this fleet reaches for that
handle any more — it can be removed from the Keychain whenever convenient.

The broad token used to be `secret bind`-ed to `CLOUDFLARE_API_TOKEN`, so **every** shell — and
therefore every process the operator ever launched, including this repo's own agent tooling —
inherited write access to two accounts and seven zones. That is the opposite of what the
`cf-*` apps' own "export a scoped token" hint asked for. It is now unbound; reach any of them
explicitly. For the terranix apps, the canonical form is the
`nix develop -c bash -c 'secret exec …'` line in [`map/infra.md`](map/infra.md).

Verified by denial, not by reading the dashboard: the scoped token can read/write the two
tunnel zones and the tunnel itself, and is **refused** on aloshy.ai DNS, Workers, Gateway,
devices, listing API tokens, and any Access **write**. It does retain Access *read* (apps,
service tokens, IdPs) — that rides inside Cloudflare's own `Cloudflare Tunnel Write`
permission group and cannot be separated out.

### The threat model — ambient by design, and what that costs

Rehomed from `nix-keychain-secrets`' `SECURITY.md` when ADR-002 wave 4 absorbed the flake.
It is not a footnote: it is the reason this store exists *alongside* agenix rather than
instead of it.

**The loader makes every registered secret AMBIENT in every shell of a process tree — on
purpose.** The consequence is exact and worth saying out loud: **any process in that tree —
a compromised dependency, a `postinstall` script, an AI coding agent — can read every
exported value with `env`.** That is the right trade for *laptop/dev API keys*, where the
alternative is the token sitting in a dotfile in git. It is the **wrong** trade for
high-value, server, or shared-machine secrets; those belong in the agenix vault above (or
sops-nix / 1Password), which decrypt per-consumer and never reach a shell environment.

Two properties bound the blast radius, and neither softens the sentence above:

- Values rest in the **login Keychain** (encrypted at rest) and in process memory. Neither
  the values nor the key NAMES reach `/nix/store` or git — the index
  (`__set_secret_index__`) is itself a Keychain item.
- A secret can be stored **without** an env binding (`secret bind`/`unbind`, or the
  `=SERVICE` index form). Unbound secrets are never exported and are reached on demand with
  `copy`/`exec`/`fp`/`reveal` — which is exactly what the Cloudflare tokens above do.

**An agent's own `env` is the leak this costs in practice.** On 2026-10-21 a read-only audit
subagent checked the locale with `env | grep -E '^(LANG|LC_)'`; the prefix match printed three
API keys into its transcript, and they were rotated. In this repo the PreToolUse guard's
**Rule 1e** now blocks a whole-environment dump, piped or not
(`.claude/hooks/pretooluse-bash-guard.js`, where its gaps are listed). It is a habit guard,
not a boundary: it changes nothing in the paragraph above. Read one variable with
`printenv NAME`; list what is ambient with `secret ls --long`.

The upstream repo's "report a vulnerability" section did **not** come along: the flake is
archived, and this fleet's disclosure path is `SECURITY.md` at the repo root.

### `totp` and the credential fence (2026-12-08)

**Verdict: the agent NAMES a credential and never holds one. The CLI is the control; the
deny/ask rules and the totp plugin's guard are habit layers; everything left over is
declared in the table below, not closed.** Decision record: ADR-004 § 10
([`secrets-recovery-and-identity-adr.md`](secrets-recovery-and-identity-adr.md)).

- **`totp`** (keychain-secrets capsule, `packages/totp.nix`) keeps TOTP seeds as
  `totp:<issuer>:<account>` items through `secret` (one store). Usage: the capsule README.
- **Values never reach argv.** Every Keychain write goes through `kc_put`
  (`keychain-write.nix`): `security -i` on stdin. Printable ASCII only; anything else is
  refused before the write, because `-w` reads it back hex-encoded. Proven by
  `tests/real-keychain.sh` with an argv-logging `security` shim and a positive control.
- **No future codes.** The installed `totp` ignores `$TOTP_NOW` (it exists only in the
  check's `testClock` build), and its internal verbs refuse a time more than 30 s from the
  clock.
- **The fence.** `reserved-prefixes.nix` marks `totp:` as `fenced` and never ambient.
  `secret exec|copy|reveal|bind|adopt` refuse a fenced item unless the child is the pinned
  `/nix/store/<hash>-totp/bin/totp` running an internal verb; `set-secret --env` refuses it.
  **Honest scope:** same uid, so this narrows a fenced item from the SEED to a 30 s CODE. It
  is a habit control, not a boundary.
- **The contract.** `cli-contract.nix` renders `share/keychain-secrets/contract.json` into
  the `secret` store path. The totp plugin's guard reads it from `realpath(bin/secret)` and
  fails closed without it.
- **Durable copy: KEYCHAIN-ONLY** (operator, decision D2). `totp:` seeds are not pushed to
  Secret Manager. A lost Mac means re-enrolling each account from its recovery path.

**Declared residuals: open on purpose, each with its reason.**

| Surface | Why it stays open | Where it is accepted |
|---|---|---|
| **MCP shell tools** (desktop-commander `start_process`, macos-automator `execute_script`, page-tools `evaluate_script` / run-code / network tools) | Hooks and Bash rules match the `Bash` tool only, so these route around every Bash-text deny, ask and guard. Accepted credential bypass (decision D1) | `modules/home/plugin-mcp.nix` header (desktop-commander risk acceptance, 2026-11-01) |
| **`ps -E`** on the children of `secret exec` / `totp exec` | A bound value sits in the child's environment, which the same uid can read. Declared, not closed (decision D3). The ask rule on `ps -E…` is a habit layer | here |
| **Interpreters** (`python3 -c`, `node -e`, a script run by path) | A rule matches command text, not the program ("isn't a security boundary", code.claude.com/docs/en/permissions) | here |
| **The 30 s code** | `totp code`/`exec` hand out a code by design; the fence protects the seed only | here |
| **Indirection on UNFENCED items** (`S=…; secret exec X=$S`, `secret ls \| while read`) | Only reserved prefixes are fenced; any other item, legacy password items included, stays reachable until it is re-filed (decision D7: `pw:` by the operator) | here |
| **Clipboard read-back** during the clear window | pb-conceal hides a value from history and other Macs, not from a reader. `pbpaste` / `osascript …clipboard…` are ask rules | `packages/pb-conceal.nix` header |
| **Browser reads after a paste** | `evaluate_script`, network bodies and screenshots see the field. No agent fill flow is built (decision D5: re-check 1Password for Claude first) | here |
| **Both factors on one Mac** | The password and the TOTP seed live in one login Keychain | ADR-004 § 10 |
| **Opera's CDP port, on demand** (127.0.0.1:9222) | While open, any local process can drive the signed-in Opera (pages, cookies, script in any origin) AND load an unpacked extension (Chromium M149 dropped the gate; session-only, measured). So it opens only for `opera-cdp exec`, stays open after the last lease, and an idle tick closes it 15 min after last use once the user is idle too. Loopback only (operator decision 2026-12-09, replacing always-on) | `modules/home/opera.nix` § remote debugging; `packages/opera-cdp.nix` |
| **Recovery codes** | Human-only (decision D6); no agent verb, no storage yet | ADR-004 § 10 |

### Two documented behaviours (not bugs)

1. **The `$BASH_ENV` gap.** Non-interactive non-login **bash** is reached only via `$BASH_ENV`,
   so a bash started with `$BASH_ENV` scrubbed from its environment is the one residual gap.
   zsh has no such gap — `.zshenv` is filesystem-based.
2. **The sentinel is per-*set*, not per-secret.** A child that drops one var
   (`unset FOO` / `env -u FOO`) is **NOT** auto-restored, since the inherited sentinel
   short-circuits the loader. Reload with
   `unset __SECRETS_KEYCHAIN_LOADED && source ~/.config/secrets/loader.sh`, or just open a
   fresh shell.

## Cachix write token

`CACHIX_AUTH_TOKEN` lives in exactly two places — a **GitHub Actions secret** and (since
2026-08-21) the operator's **login Keychain** — never in Nix or git; read stays public and
tokenless on every consumer. Details in [`map/infra.md`](map/infra.md) § Binary cache.

## Never display a secret value

Reading a secret to *use* it (env var, `passwordCommand`) is fine; **displaying** it is not —
no `echo`/`cat`/log/commit/PR body/tool-output quote. Refer to a secret by its name/handle. When
unsure whether a string is sensitive, treat it as sensitive.

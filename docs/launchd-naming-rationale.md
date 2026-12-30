# Launchd naming — the rationale behind `.claude/rules/launchd-naming.md`

The rule file holds only the mandate, the boot-ordering exception in one line and the audit
command, because it loads on every `.nix` touch. This doc holds the why, the measurements and
the tables. Section references in code comments (`§ TCC`, `item 1`/`item 2`, `§ Known upstream
exceptions`, the boot-ordering exception) resolve here. Moved out of the rule 2026-12-04
(audit AGENT-5: the rule was 15,282 B in context on every `.nix` read).

## The mandate

Every launchd unit **this repo authors** MUST expose a first argument whose **basename is
`nix-<activity-in-kebab-case>`** — e.g. `nix-ollama-local`,
`nix-file-rotation-downloads`. The `arg0` the kernel execs (`ProgramArguments[0]`, or
`Program` if used) is what macOS's **Background Task Manager (BTM)** and *System Settings →
Login Items & Extensions* display. A bare interpreter there — `sh`, `bash`, `zsh`, `dash`,
`python`/`python3`, `node`, `perl`, `ruby`, `env` — is **forbidden**: it hides the
nix-config origin, is indistinguishable from third-party or malicious persistence, and is
the exact smell this rule exists to prevent.

## Why

BTM lists background agents by their executable basename. A `nix-*` basename **tags every
fleet agent as ours**, so the operator can audit "Allow in the Background" at a glance and
spot anything that is *not* ours. `sh`/`python3` defeats that entirely.

### The rule is load-bearing for TCC file access, not just BTM cosmetics

A `/nix/store` `arg0` is also what lets an agent **read** the TCC-protected user folders
(Desktop / Documents / **Downloads**). Measured on this machine:

| Agent `arg0` | Reading / enumerating `~/Downloads` |
|---|---|
| `/nix/store/…/bin/nix-<activity>` (what `writeShellScriptBin` produces — adhoc-signed) | **ALLOWED** |
| `/bin/sh` (i.e. `script =`, or an explicit `/bin/sh -c`) — identical job otherwise | **EPERM** |

TCC gates *reads* of those folders and attributes the access to the **responsible process**.
An adhoc-signed `/nix/store` binary has no stable code identity to attribute, so it falls
through to allow; Apple's own `/bin/sh` is attributable and gets denied without an explicit
grant. Consequence: **`script =` or a bare-interpreter `arg0` now silently loses Downloads
access** — the agent runs, logs nothing useful, and quietly does no work.

**Caveat:** this behaviour is **undocumented by Apple** and **verified on macOS 26.6.2 only**.
It could change in any OS update. Treat it as one more reason the `nix-*` wrapper is
mandatory, not as a security boundary to rely on. Live example:
`nix-file-rotation-downloads` in `modules/home/macos-user-agents.nix` (it was
`modules/darwin/core.nix` until 2026-10-02 — the lane changed, the arg0 rule did not).

## Mandatory behavior

1. **Home Manager user agents** (`launchd.agents.*` — home-manager's spelling; the
   `launchd.user.agents.*` path is **nix-darwin's**, a different layer, and confusing the two
   is how this line was wrong until 2026-09-22) are wrapped automatically by
   `modules/home/launchd-launcher.nix`, which forces `arg0` to `nix-<name>`. Do not bypass
   it — and therefore do NOT name the inner script `nix-<name>` as well, or one name maps to
   two store paths (`metube-run`, not `nix-metube`; see `modules/home/metube.nix`).
   `launchd-launcher.nix` is no longer a vendored fork: the 560-line copy of upstream's
   launchd module was RETIRED 2026-09-14 once the pinned home-manager grew the three
   options it needed
   (`waitForNixStore`, `launcher.name`, `launcher.shell`).
   This is upstream's own `waitForNixStore = false` trade, in its words (pinned
   home-manager `modules/launchd/default.nix:47-52`): the agent "appear[s] under its own
   name, rather than as 'sh' … but the agent will fail to start if launchd runs it before
   the Nix store is mounted." **There is no wait4path inside the wrapper** — the wrapper
   is itself a `/nix/store` script with a `/nix/store` interpreter, so launchd needs the
   store mounted just to exec it. Cover an early-boot start with `KeepAlive` (which makes
   launchd retry the failed exec), not with a wait4path line that cannot run.
2. **Any launchd unit you hand-write** — a nix-darwin `launchd.user.agents` or
   `launchd.daemons` entry, which the launcher in item 1 does NOT reach — MUST
   point `arg0` at a `nix-<activity>` wrapper (`pkgs.writeShellScriptBin`, or
   `pkgs.writeShellApplication` when the body is more than an `exec` and deserves
   ShellCheck), **never** directly at `${pkgs.bash}/bin/sh -c …` or
   `${python}/bin/python3 …`. Put the `exec` logic inside that wrapper — and NOT a
   `wait4path`, for the reason in item 1: it is unreachable from a store-resident wrapper.
   No hand-written user agent is left: the last one,
   `modules/features/tart-vms/darwin.nix`'s `launchd.user.agents.tart-vm-<name>` (arg0 a
   `writeShellApplication "nix-tart-vm-<name>"`), was retired 2026-11-02 and is the example
   to restore from git history if one is needed. Both CI runner lanes of the time
   (`tart-vms/gitlab-runner.nix`, the Tart `github-runner.nix`) moved to item 1's home-manager lane
   on 2026-10-02, as did `modules/darwin/core.nix`'s `open-maccy` (retired 2026-10-27) and two trash sweeps
   (`modules/home/macos-user-agents.nix`), where the launcher supplies the `nix-*` arg0 and
   the inner scripts are therefore named `file-rotation-<inbox>-sweep` (and was `open-maccy-run`).
3. **Before declaring any launchd change done**, mentally (or with the audit below) confirm
   the new unit's `arg0` basename starts with `nix-`.

## The boot-ordering exception — ours, and deliberate

**A unit whose executable lives in `/nix` and must start at BOOT cannot follow the
`arg0` rule.** `/nix` is a separate `noauto` APFS volume, mounted at boot by the Nix
installer's `org.nixos.darwin-store` daemon; launchd may try to exec a path that does not
exist yet. Measured on this machine, 2026-09-06 (Determinate era, when `determinate-nixd`
did the mount; not re-measured on upstream Nix):

```
12:33:27.417  launchd: "Missing executable detected" x2  -> exit 78 EX_CONFIG
12:33:28.393  determinate_nixd: "Unlocking and mounting /nix"   <- 976 ms TOO LATE
```

It then **never self-heals**: launchd parks the job on an "Executable appearance"
retry event that does **not** fire when the file arrives via a *volume mount*.
`local.macosGithubRunner`'s two daemons (retired 2026-12-10) sat at `runs = 1,
state = spawn scheduled` for an entire 10h52m uptime, and `darwin-rebuild switch`
did not recover them (nix-darwin only re-bootstraps daemons whose plist changed).

**No launchd setting fixes this.** Measured with a throwaway agent pointing at a
missing executable, then creating it:

| Setting | Retried the failed exec? |
|---|---|
| `StartInterval = 10` | **No** — `runs` stayed 1 |
| `KeepAlive = true` | **No** — `runs` stayed 1 |
| `KeepAlive.PathState` | **No** — dict keys are OR'd (defeats `Crashed = false`), and it does not fire on volume mounts either |

So the executable must exist when launchd *first* tries, which means `arg0` has to
be a path **outside** `/nix`. Use nix-darwin's own
`launchd.daemons.<name>.command` (`modules/launchd/default.nix:90-94`), which
emits `/bin/sh -c '/bin/wait4path /nix/store && exec <command>'` — the same shape
`activate-system` and `activate-agenix` use, for the same reason. **Then set
`launcher.name = "nix-<name>"`** (`modules/darwin/launchd-daemon-launchers.nix`, 2026-12-30):
it swaps that `/bin/sh -c` for a root-volume launcher at
`/usr/local/libexec/nix-launchd/nix-<name>` that keeps the `wait4path`, so BTM lists the
daemon by name instead of `sh`.

**Boot-verified 2026-12-29 22:06** (reboot after `29e902d6`): all five phase-1 daemons
(`ollama`, `ollama-metal-guard`, `ollama-pull`, `clat-guard`, `file-rotation-logs-system`)
started through their `nix-*` launchers with `runs ≥ 1` and no `last exit code = 78`; ollama
served 0.40.21; BTM listed each by name as **allowed**, and fleet-doctor E22 found 0
disallowed. The launcher wins the `/nix` mount race the same way upstream's `sh -c` does.

**Scope this narrowly.** It applies ONLY to a `launchd.daemons` unit that must run
at boot from a store path. It does NOT apply to user agents of either layer (they start
after login, long after `/nix` is mounted) — those keep the `nix-*` wrapper, which
`modules/home/launchd-launcher.nix` supplies for home-manager's `launchd.agents` and which
a nix-darwin `launchd.user.agents` entry must spell out by hand.

**Why the cost is acceptable here:** this rule's load-bearing half is TCC — an
adhoc-signed `/nix/store` `arg0` keeps read access to `~/Desktop`, `~/Documents`
and `~/Downloads`. The ollama daemon touches only `/var/lib`; it reads none of those. Only BTM
legibility was lost, and `launcher.name` now restores it. (The first unit to take this exception, the bare-metal GitHub runner,
retired 2026-12-10.)

Live example: `local.ollamaDaemon` in `modules/darwin/ollama-daemon.nix`.

### A CRASH is retried; a failed EXEC is not — that asymmetry is the whole bug

The table above says no launchd setting recovers a **failed exec**. It does not say
launchd never retries — it retries a **crash** just fine. That is why the boot has two
races and only one of them was fatal. Measured on the 2026-09-06 reboot that verified
this fix:

| Race | What launchd sees | Recovers? |
|---|---|---|
| daemon execs before `/nix` is mounted | **failed exec** (`Missing executable`, exit 78 EX_CONFIG) | **NO** — parks forever on an "Executable appearance" event that a volume mount does not fire |
| daemon runs before `activate-agenix` writes `/run/agenix/<key>` | **crash** (runner exits 1, `Could not open file ... No such file or directory`) | **YES** — `KeepAlive` restarts it |

Boot timeline, same reboot: boot `10:21:52` → daemons exec cleanly (`/nix` mounted in
time — `wait4path` did its job) → **exit 1**, secret absent → `10:22:40`
`activate-agenix` decrypts → launchd retries → `10:24:11` both runners
`Listening for Jobs`.

**So the agenix race is left unfixed on purpose.** It costs ~2 min of runner
unavailability at boot, when nothing is queued, and it self-heals. Do not "fix" it by
adding a second wait-for-file guard to the daemon command — a `runs = 2,
last exit code = 1` on these daemons is expected after a reboot and is **not** the boot
race. The one to alarm on is `runs = 1, last exit code = 78`.

## Known upstream exceptions — do NOT rename (they are not ours)

These system `LaunchDaemons` run `/bin/sh` and are **outside this repo's control**. They are
**expected** and must be left alone:

- **`org.nixos.activate-system`** — nix-darwin core's boot-time activation daemon
  (`/bin/sh -c 'wait4path /nix/store && exec …activate-system-start'`). Emitted by
  nix-darwin itself; renaming it fights nix-darwin internals and can break `darwin-rebuild`
  activation.
- **`org.nixos.activate-agenix`** — the `agenix` flake input's own activation daemon (same
  `/bin/sh -c 'wait4path ... && exec ...'` shape as `activate-system`). Emitted entirely by
  agenix's nix-darwin module — grep this repo's `.nix` files for `activate-agenix` and you
  get zero hits. Same rationale as `activate-system`: not ours to rename.
- **`org.nixos.nix-daemon`, `org.nixos.linux-builder`, `org.nixos.nh-clean`** — emitted by
  the pinned nix-darwin's own modules (`services/nix-daemon.nix`, `nix/linux-builder.nix`,
  `programs/nh.nix`); this repo only enables them (`modules/darwin/nix.nix`).
- **`org.nixos.darwin-store`** — the Nix installer's `/nix` volume unlock + mount
  (`/bin/sh -c '… diskutil apfs unlockVolume …'`). Placed by the installer, **not**
  Nix-managed; nix-darwin's tree has no such label.

Seeing these as `sh` in BTM is **not** a rule violation — the rule governs agents this
repo defines, and all of those must be `nix-*`. Do not "fix" these; do not report them as
violations.

## Quick audit

```bash
for p in "$HOME"/Library/LaunchAgents/*.plist /Library/LaunchAgents/*.plist /Library/LaunchDaemons/*.plist; do
  [ -e "$p" ] || continue
  a0=$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$p" 2>/dev/null)
  [ -z "$a0" ] && a0=$(/usr/bin/plutil -extract Program raw -o - "$p" 2>/dev/null)
  case "$(basename "$a0")" in sh|bash|zsh|dash|python|python3|node|perl|ruby|env)
    echo "BARE-INTERP: $(/usr/bin/plutil -extract Label raw -o - "$p") -> $a0 ($p)";; esac
done
```

**Expected hits, in full** — every `BARE-INTERP` line this audit prints on `macos` must match
a row below, and every row is fine. The last row is a rule, not a list: a hand list of our
units drifted twice (ollama-metal-guard, clat-guard), so the evaluated config enumerates them.

| Label | Why it is `/bin/sh` |
|---|---|
| `org.nixos.activate-system` | upstream nix-darwin (§ Known upstream exceptions) |
| `org.nixos.activate-agenix` | upstream agenix (§ Known upstream exceptions) |
| `org.nixos.nix-daemon`, `org.nixos.linux-builder`, `org.nixos.nh-clean` | upstream nix-darwin (§ Known upstream exceptions) |
| `org.nixos.darwin-store` | the Nix installer (§ Known upstream exceptions) |
| any other `org.nixos.<name>` | **a finding**: a `launchd.daemons` unit in `modules/darwin/` that sets `.command` must also set `launcher.name` (the boot-ordering exception above). Ours print no line: their arg0 is `/usr/local/libexec/nix-launchd/nix-<name>`. List the unnamed ones (only the upstream rows above should remain): `nix eval --json .#darwinConfigurations.macos.config.launchd.daemons --apply 'ds: builtins.filter (n: ds.${n}.command != "" && ds.${n}.launcher.name == null) (builtins.attrNames ds)'` |

## `arg0` carries the GROUPING, because the Label does not

BTM sorts by the **`arg0` basename**. The `Label` never appears in that list, so a
reverse-DNS grouping segment (`com.kattakath.file-rotation.*`) buys nothing an operator can
see. Put the group in `arg0`: the trash sweeps are `nix-file-rotation-desktop`/`-downloads`,
so they form one contiguous block instead of scattering under d/d.

Home Manager agents get this for free — `launchd.agents.<n>.launcher.name` defaults to
`nix-<attr>` (`modules/home/launchd-launcher.nix`), so `nix-media-queue` /
`nix-media-queue-power` already sort together — and since 2026-10-02 the trash sweeps get it the same way
(`modules/home/macos-user-agents.nix`; the Maccy opener did too until its 2026-10-27
retirement). The nix-darwin lane hand-rolls its
wrapper, which is where a prefix gets dropped — `mkNixAgent` passed `suffix = "maccy"` into
`nix-${suffix}` and lost the `open-` until 2026-09-22. That helper is gone with the move,
and the last hand-rolled wrapper (`tart-vms/darwin.nix`'s `nix-tart-vm-<name>`) was retired
2026-11-02.

**Two regroupings were considered and REJECTED, so they do not get re-proposed:**

- **The CI runners** (`nix-gitlab-runner`, `nix-tart-runner-*`, `nix-github-runner-macos-*` →
  `nix-runner-*`). It looks like the same one-token rename and is not:
  `nix-gitlab-runner` also names a **state directory**, `~/.config/nix-gitlab-runner`,
  rendered at agent start (`modules/features/tart-vms/gitlab-runner.nix`'s `confDir`), so the rename
  is a migration inside a capsule. And the two `github-runner-macos-*` daemons (retired
  2026-12-10) showed as `sh` in BTM regardless (the boot-ordering exception above), so renaming
  their inner binary was invisible there. Cost is real, benefit is alphabetical adjacency among ~25 rows.
- **Label sub-namespaces** for everything else. Labels are invisible in BTM; renaming one
  orphans a key in launchd's disabled DB and resets the operator's "Allow in the Background"
  toggle. Zero visible benefit, two real costs.

Anything else whose `Label` is one of ours (`org.nixos.*` — every nix-darwin unit this repo
authors carries that prefix, including `org.nixos.open-*` — or `org.nix-community.home.*`, or
`com.kattakath.*`, where the `com.kattakath.file-rotation.*` sweeps live) is a real violation:
fix it by wrapping
`arg0` in a `nix-<activity>` `writeShellScriptBin`.

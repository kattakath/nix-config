# `tart-vms` — the Tart macOS-guest capsule

> **Rehomed.** This was the standalone `github:kattakath/nix-tart-vms` flake
> until **ADR-002 wave 5** absorbed it into this repo as
> `modules/features/tart-vms/` ([`docs/monoflake-capsule-adr.md`](../../../docs/monoflake-capsule-adr.md)).
> History stays in the archived origin repo. The text below started as the
> satellite's own README; § Install has the in-tree spelling of every command.
>
> **Capsule rules that now apply to everything in here:** nothing in this
> directory may reach outside it with a `..` path literal
> (`ast-grep/rules/capsule-must-not-reach-out.yml`, severity `error`), and
> `flake-module.nix` is the only file anything outside imports. That header is
> the authoritative account of what moved and what did not.

Tart-VM-per-job CI on Apple Silicon: a declarative **GitLab** runner whose every
job runs in a disposable [Tart](https://tart.run) macOS guest, the **local base
images** those guests clone, and the host-wide **slot semaphore** that keeps
every guest inside Apple's two-concurrent-macOS-VM budget.

**Retired, restorable from git history** via
[`docs/macvm-readd-runbook.md`](../../../docs/macvm-readd-runbook.md):

| Piece | Retired |
|---|---|
| `local.tart.vms.<name>` host module (`darwin.nix`) | 2026-11-02 |
| the GitHub Tart lane (`local.tart.githubRunners.*`) | 2026-12-10 |
| the `tart-vm` lifecycle CLI (`create`/`pull`/`bake`/`bootstrap`/`doctor`), `packer-plugin-tart`, `tart-guest-agent`, the vanilla-tahoe Packer template | 2026-12-10 |

## Prerequisites

- **macOS on Apple Silicon** — Tart drives Apple's Virtualization.framework, so
  there is no Intel path.

  > **CORRECTED 2026-10-06.** This line used to read "there is no Intel or Linux
  > path". **The Linux half was false**, and it was not harmless: it propagated
  > into a wrong "tart is the wrong tool / zero Linux pipeline" conclusion the
  > same day, which the operator caught. Everything below is measured.
  >
  > **THIS CAPSULE does not do Linux. `tart` DOES.** Two different statements;
  > collapsing them is precisely what went wrong.
  >
  > **This capsule is still macOS-only:** the guests it clones are Cirrus macOS
  > runner images, and the retired `tart-vm` CLI's `create` ran
  > `tart create --from-ipsw=` and nothing else. That is a real, deliberate limit
  > of the wiring here.
  >
  > **What `tart` itself supports** — measured against the PINNED BINARY, which
  > is the authority here: nixpkgs packages a release tarball, not the Swift
  > sources (`pkgs/by-name/ta/tart/package.nix:20`), so upstream Swift line
  > numbers cannot be checked from this pin. `tart --version` → **2.37.0**:
  >
  > ```
  > $ tart create --help
  > USAGE: tart create <name> [--from-ipsw <path>] [--linux] [--disk-size …] [--disk-format …]
  >   --linux                 create a Linux VM
  >   --disk-format <…>       Disk image format (values: raw, asif; default: raw)
  > $ tart run --help
  >   --disk <path[:options]> … e.g. --disk="ubuntu.iso:ro", --disk="/dev/disk0"
  > ```
  >
  > So a Linux guest is first-class in `tart`: `--linux` creates the VM, `--disk`
  > attaches an installer ISO or a block device, the default disk format is
  > **raw**, and prebuilt images live at
  > `ghcr.io/cirruslabs/{ubuntu,debian,fedora}`.
  >
  > **A NixOS-under-tart path, sized honestly — "a day with one unverified
  > step".** Build a raw EFI aarch64 image with stock
  > `nixos/lib/make-disk-image.nix` (`format ? "raw"` at `:174`,
  > `partitionTableType` accepting `"efi"` at `:206-210` — the same primitive
  > `raspberry`'s `sdImage` already uses), then place it as the VM directory's
  > `disk.img`. **Two real frictions:** `tart import` takes **only** a compressed
  > `.tvm` produced by `tart export` (its own `--help` says so), so no raw-image
  > import is documented; and whether a NixOS systemd-boot EFI image boots under
  > Apple's minimal `VZEFIBootLoader` is **untested here**. Neither trivial nor
  > impossible.
  >
  > **nixpkgs already ships an in-tree alternative, a THIRD codebase** —
  > `pkgs.vzvm` (verified present: `vzvm-1.0.0`) with
  > `nixos/modules/virtualisation/vz-vm.nix`, which boots `toplevel/kernel` +
  > `toplevel/initrd` and a `cmdline` directly (`:60-62`): **no EFI, no boot disk
  > image.** It does still take a raw data disk for the writable store
  > (`virtualisation.vz.diskImage`, `:178`), so "no disk at all" would overstate
  > it. Independent of both tart and the Mac's Linux builder — worth knowing so
  > anyone evaluating "Linux on Virtualization.framework" sees all three options.
  >
  > **And this Mac already runs a Linux guest on Virtualization.framework in
  > production** — nix-darwin's `nix.linux-builder`, which is nixpkgs'
  > `darwin.linux-builder-vz` (`modules/darwin/nix.nix`). The pattern is
  > proven on this exact hardware, which is the fact the old line contradicted.
  >
  > (No URL needed fixing. Upstream moved `cirruslabs/tart` →
  > `github.com/openai/tart`, which is what nixpkgs fetches, but this README
  > never linked the tart repo — the `cirruslabs/*` links here are cirruslabs'
  > own.)
- **Nix** with flakes enabled.
- Disk space under `~/.tart/` — VM disks live there, **never** in the Nix store
  or this repo.

## Install — IN-TREE (there is no input any more)

Nothing to add to `flake.nix`. The capsule registers itself, so:

| Was (satellite) | Is (in-tree) |
|---|---|
| `nix run github:kattakath/nix-tart-vms#tart-vm -- …` | retired 2026-12-10 (git history; see the re-add runbook) |
| `packages.aarch64-darwin.{tart-vm,packer-plugin-tart,tart-guest-agent}` | retired 2026-12-10 (same) |
| `packages.aarch64-darwin.{gitlab-tart-executor,tart-gitlab-print-config}` | same attributes, on **this** flake |
| `darwinModules.default` / `.tart` | retired 2026-11-02 (git history; see the re-add runbook) |
| `darwinModules.github-runner` / `.runner` | retired 2026-12-10 (git history; see the re-add runbook) |
| `darwinModules.gitlab-runner` | `config.capsuleModules.darwin.tart-gitlab-runner` |

The GitLab runner module is already in `mkDarwin`'s base list
(`modules/parts/compose.nix`), so **every** darwin composition in the fleet has
the `local.tart.gitlabRunner` and `local.tart.baseImages` option surface; it is
inert until a host sets them, which `checks.<system>.tart-vms-inert` asserts
rather than assumes.

Use it as a bare PATH in a module list, never wrapped: it and `base-images.nix`
both `imports = [ ./slots.nix ]`, and the module system dedupes by **path identity**.

## Security model

- **No secret ever lands in the Nix store, git, or an image.** The GitLab
  runner token is read from a runtime file at agent start and rendered into a
  0600 config; nothing else here handles a credential.
- **Base images are digest-pinned by force.** `local.tart.baseImages.<name>.digest`
  must match `sha256:…` at eval; a moving tag alone is refused.
- **Guests are host-key pinned.** Every guest of a base shares one SSH host key,
  pinned once by a throwaway boot and checked under `StrictHostKeyChecking=yes`.
- Details and reporting: the repo-root [`SECURITY.md`](../../../SECURITY.md) —
  this capsule has no policy of its own (the archived `nix-tart-vms` satellite
  carried one; absorption folded reporting into the mono-repo's single policy).

## Used in production

The machinery here was extracted and generalized from
**[kattakath/nix-config](https://github.com/kattakath/nix-config)**, where it
ran a persistent `macvm` sandbox guest until 2026-09-05 (see its
[`docs/macvm-readd-runbook.md`](https://github.com/kattakath/nix-config/blob/main/docs/macvm-readd-runbook.md)
for what re-adding the guest would take).

## Local base images (`local.tart.baseImages.*`)

```nix
# Durable state shared by every Tart agent — slots, host-key pins and logs.
# Defaults to ~/.local/state/tart-runner (derived from nix-darwin's
# system.primaryUserHome). It must be reboot-durable, writable by the GUI login
# user, and whitespace-free; the module asserts all three.
local.tart.runnerStateDir = "/Users/me/.local/state/tart-runner";
local.tart.baseImages.xcode = {
  oci = "ghcr.io/cirruslabs/macos-tahoe-xcode:27.2";
  digest = "sha256:…";         # digest pin is mandatory
};
```

**On images and pins.** The local base clone *and* the SSH host-key pin are
content-keyed by `sha256(oci@digest)`, so **bumping the digest renames both** —
by design (a new image genuinely has a new host key, and a fixed pin path would
let a stale pin authenticate a new guest). It is therefore not a one-time
setup. **One owner, lane-neutral** (`base-images.nix`, since 2026-12-10): the
`tart-base-images` agent runs at load and hourly, and re-creates a missing base
by pulling with **no** VM slot held (a first pull is **hundreds** of GB:
`macos-runner:tahoe` measured 222 GB on 2026-09-06, and needed ~138 GB of free
space while staging; the slimmer `macos-tahoe-xcode` image is 86.31 GB of non-zero
chunks by its manifest, 2026-12-10), then takes a slot for the single throwaway pin boot. Only
once every declared base and pin exist does it delete superseded `tr-base-*`,
the declared images' OCI cache entries (the base is an APFS clone of one) and
pins of images no longer declared;
it fails closed on an empty live set or a failed `tart list`. The GitLab lane
clones it by name
(`gitlabRunner.defaultImage = config.local.tart.baseImageNames.<name>`). Watch
`<runnerStateDir>/base-images.log`. `tart-base-image-setup-<name> [image|pin|all]`
pre-warms a bump or debugs one by hand.

Provenance: the fail-closed host-key pin is from
[a1678991/github-tart-runner](https://github.com/a1678991/github-tart-runner)
(MIT, notice preserved in `packages/tart-base-images.nix`).

The ephemeral GitHub Actions lane (`local.tart.githubRunners.*`, a host-side
poll plus a JIT-registered runner per job in a disposable guest) was retired on
2026-12-10 with zero instances left;
[`docs/macvm-readd-runbook.md`](../../../docs/macvm-readd-runbook.md) restores it
from git history.

## GitLab CI on the same VM budget (`gitlab-tart`)

The GitLab half needs no custom controller — cirruslabs'
[gitlab-tart-executor](https://github.com/cirruslabs/gitlab-tart-executor)
already runs each GitLab CI job in an ephemeral Tart VM via gitlab-runner's
custom-executor interface. This flake packages its release binary (nixpkgs
carries it nowhere) and adds **slot shims** so its VMs share the host's
two-macOS-guest budget with every other guest on the host (the base owner's
pin boot) — `packages/tart-slots.nix` is the single semaphore protocol
(pid-owned slots for the base owner; GitLab slots are keyed by the executor's
deterministic `gitlab-<CI_JOB_ID>` VM name, since its prepare process exits
while the VM lives on).

The wait for a slot is **bounded** (`TR_SLOT_WAIT`):

| Waiter | Default | On expiry |
|---|---|---|
| Base owner (`tart-base-images`, pin boot) | 1800s | Defers the re-pin to its next hourly pass. |
| GitLab (`nix-gitlab-tart-prepare`) | 120s | Exits `$SYSTEM_FAILURE_EXIT_CODE`, so the failure is attributed to the runner, not the pipeline. gitlab-runner retries `prepare` a bounded number of times and then fails the job as `runner_system_failure` — it does **not** requeue it. Add `retry: { when: runner_system_failure }` to a job that should genuinely retry. Still far better than blocking, which burned the job's own timeout while the coordinator thought it was running. |

Both log a greppable `SLOT-WAIT-TIMEOUT`.

Two ways to wire gitlab-runner to it:

**Declarative** — `darwinModules.gitlab-runner` runs gitlab-runner itself as a
GUI-session LaunchAgent (`nix-gitlab-runner` arg0) and renders its config.toml
at agent start from a runtime token file, so the `glrt-…` token never enters
the Nix store. (nix-darwin's own `services.gitlab-runner` can't do this job:
it is a launchd *daemon* under a service user, and Tart guests only boot in
the GUI login session; it also still speaks the legacy registration-token
flow.) Registration — minting the token — stays a one-time manual act.

```nix
local.tart.gitlabRunner = {
  enable = true;
  runnerName = "my-mac";
  tokenFile = "/run/agenix/gitlab-runner-token"; # agenix, or any runtime path
  concurrent = 2; # may exceed the VM budget — the slot shims serialize
};
# Same option, same directory as the base owner above — that shared value IS
# the two-guest semaphore. Point them at different dirs and each gets its own
# budget, which Apple's framework will then refuse mid-job.
local.tart.runnerStateDir = "/Users/me/.local/state/tart-runner";
```

**Imperative** — keep your own `~/.gitlab-runner/config.toml`:

```sh
nix run .#tart-gitlab-print-config
# paste the printed [runners.custom] stanza into ~/.gitlab-runner/config.toml
```

gitlab-runner **always** runs the cleanup stage, even after a failed prepare,
so slots cannot leak past a job; a hard crash is covered by stale-slot
reclaim (`tart list` no longer shows the marker VM). macOS 15+ note: the
"Local Network" privacy gate can stall guest SSH — see upstream's README for
the privileged `localnetworkhelper` or the RFC1918 pre-allow.

## License

MIT © Ismail Kattakath — except the host-key-pin code from
[a1678991/github-tart-runner](https://github.com/a1678991/github-tart-runner)
(MIT; notice preserved in `packages/tart-base-images.nix`).

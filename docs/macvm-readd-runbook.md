# Re-adding the `macvm` Tart guest

`macvm` (the aarch64-darwin Tart sandbox guest) was **removed from this flake on
2026-09-05** — deliberately, as a thin layer over machinery that survives the
removal, so bringing it back is a bounded, mechanical exercise. This runbook is
the durable re-add path (it survives refactors where a `git revert` would not).

## What survives the removal

| Asset | Where it lives now |
|---|---|
| The live Tart CI machinery — local base images, the slot semaphore, the GitLab lane | **`modules/features/tart-vms/`, in THIS repo.** It was `github:kattakath/nix-tart-vms` until ADR-002 wave 5 absorbed it as a capsule; the origin repo is archived. |
| The generic lifecycle machinery — `tart-vm` CLI (plug-and-play `bootstrap`, packer golden-image `bake`), `packer-plugin-tart`, `tart-guest-agent` packaging, the vanilla-tahoe Packer template | **git history** — retired 2026-12-10 for having no consumer. § Restoring the 2026-12-10 retirements, below. |
| The GitHub Tart lane — `local.tart.githubRunners.*` and its engine | **git history** — retired 2026-12-10 with zero instances. § Restoring the 2026-12-10 retirements, below. |
| The `local.tart.vms.<name>` darwin module (`modules/features/tart-vms/darwin.nix`) | **git history** — retired 2026-11-02 for having no consumer. `git log --diff-filter=D -- modules/features/tart-vms/darwin.nix` names the retiring commit; `git show <sha>^:modules/features/tart-vms/darwin.nix` restores it. |
| A baked, operator-neutral **golden image** (`tahoe-golden`) | `~/.tart/vms/` on the macos host (imperative artifact — check `tart list` before assuming) |
| The removed thin layer, verbatim | git history — the removal commit is #459: `git log --diff-filter=D -1 --format=%h -- hosts/macvm.nix` names it, then `git show <sha>^:hosts/macvm.nix` etc. |

## Re-add procedure

0. **The `tart-vm` CLI back first** — steps 3 and 6 call it. § Restoring the 2026-12-10
   retirements, part B.

1. **Module back — no input, no lock change.** Restore
   `modules/features/tart-vms/darwin.nix` from git history (`git log --diff-filter=D -- modules/features/tart-vms/darwin.nix` names the commit, then `git show <sha>^:modules/features/tart-vms/darwin.nix` restores it),
   register it in the capsule's `flake-module.nix` as `capsuleModules.darwin.tart-vms = ./darwin.nix;`
   (and restore its `tart-vms-darwin-module` check from the same commit), then add it to
   `mkDarwin`'s base list in `modules/parts/compose.nix`, next to the runner module:

   ```nix
   inherit (config.capsuleModules.darwin) tart-gitlab-runner tart-vms;
   # … then in mkDarwin's `modules = [ … ]`:
   tart-vms
   ```

   Keep it a bare PATH in that list, not a wrapper — the capsule's modules
   `imports = [ ./slots.nix ]` and the module system dedupes by path identity.

2. **Host profile back**: restore `hosts/macvm.nix` from the removal commit
   (adjust for drift — e.g. option renames since; it consumed
   `local.folders.downloads` and the guest agent via `mkDarwin` specialArgs)
   and re-register `darwinConfigurations.macvm = mkDarwin { … }` plus the
   `#macvm` activation app.

3. **Veneer back**: restore `packages/macvm-tart.nix` (thin aliases over
   `tart-vm --vm macvm`) + its `packages`/`apps` wiring — or skip the veneer
   and use `nix run .#tart-vm -- <sub> --vm macvm`
   directly; the veneer only adds fleet defaults (identity, Downloads share,
   legacy `MACVM_*` env names).

4. **Home/host trimmings back** (the "left with the macvm host" comments that
   marked each removal site were deleted; `git show <sha>` (#459, above) shows every
   site): the `vpn` operator +
   its `home.packages` gate, `macvmTartStart` + the Spotlight "Mac VM"
   launcher, the ssh `Host macvm` block, the macvm screencapture shared-inbox
   override in `modules/darwin/core.nix`, `.claude/{commands/vpn.md,`
   `skills/{macvm-tart,wireguard-vpn}}`, `docs/{macvm-tart-runbook,wireguard-vpn}.md`.

5. **Private layer — UNFOLLOWABLE as written; there is no private layer.** This
   step used to say "restore [redacted]'s `darwinConfigurations.macvm` +
   `apps.macvm`". That flake was retired 2026-09-15 and its values folded into
   `hosts/macos.nix` + `modules/parts/identity.nix`, so there is no second repo
   to edit. Both halves live in THIS flake now, and step 2 already covers them:
   the host attribute goes in `flake.darwinConfigurations`
   (`modules/parts/hosts.nix`), and the `#macvm` activation app goes back beside
   `apps.macos` in `modules/parts/packages.nix` (`git show <sha> --
   flake.nix` shows the app as it was, before outputs moved to `modules/parts/`).

6. **VM itself**: `tart clone tahoe-golden macvm` (if the golden image
   survived) — else `tart-vm bake --vm macvm` (the tart-vms capsule's CLI) — then
   `tart-vm start --vm macvm` + `tart-vm bootstrap --vm macvm` (or the `macvm-tart-*`
   aliases, if you restored step 3's veneer; identity injects from
   `identityArgs`; the image is operator-neutral by design).

## Restoring the 2026-12-10 retirements

Two commits retired the rest of the generic and GitHub-side machinery. Restore from the
PARENT of each retiring commit, i.e. the last tree that still had the files:

| Restore from | Parent of | Retired |
|---|---|---|
| `4636e58a` | the commit `darwinConfigurations, checks, github, docs: retire the GitHub Tart lane engine and its fleet App key` | part A |
| `d3887c0d` | the commit `packages, checks, docs: retire the tart-vm, packer-plugin-tart, tart-guest-agent and vanilla-tahoe-template packages` (`d3887c0d` is part A's own commit) | part B |

To find them again, `git log --diff-filter=D -1 --format=%h -- <path>` names
the retiring commit for any path below; its parent is `<that>^`. Restore a file with
`git show <sha>:<path> > <path>`; `git show <that commit> -- <path>` shows the wiring hunks to
re-apply by hand (they will have drifted, which is why this is not a `git revert`).

**A. The GitHub Tart lane (`local.tart.githubRunners.*`), from `4636e58a`.**

1. Restore `modules/features/tart-vms/github-runner.nix` and
   `modules/features/tart-vms/packages/tart-runner.nix`.
   - **Reconcile the engine first.** `tart-runner.nix`'s `setup` and `baseImages` now live,
     unchanged, in `packages/tart-base-images.nix`, which `base-images.nix` imports. Delete
     those two from the restored file and take `setup` from `tart-base-images.nix`, so the
     base owner stays the one owner of pull, pin and GC.
2. Re-wire it: `capsuleModules.darwin.tart-github-runner` and the `tartRunner` build-check
   lines in the capsule's `flake-module.nix`; the `inherit` and base-list entry in
   `modules/parts/compose.nix`; the `githubRunners` map in `checks.launchd-selfheal-lane`
   (`modules/parts/checks.nix`).
3. Restore the checks: `runner-module` and the GitHub legs of `state-dir` (the alpha/beta
   wrappers, the controller pre-flight, the JIT/poll invariants) in
   `checks/module-evaluations.nix`. `slots.nix` already carries the `runnerSlots <= 2`
   assertion, which moved there from `github-runner.nix`.
4. **The key.** The lane needs the App key readable by the LOGIN user, so an agenix file owned
   by it: re-add `age.secrets."gh-app-fleet-key"` in `hosts/macos.nix` and its
   `secrets/secrets.nix` entry, and either restore `secrets/gh-app-fleet-key.age` from
   `4636e58a` or re-encrypt the App key afresh with `age -R` (`docs/secrets-and-keychain.md`).
   `checks.secrets-sync` and `checks.secrets-host-stanza` then prove the rules and the header.
5. Declare an instance, `local.tart.githubRunners.<name>`, with `baseImage` naming a
   `local.tart.baseImages` entry.

**B. The generic packages, from `d3887c0d`.**

1. Restore `modules/features/tart-vms/packages/{tart-vm,packer-plugin-tart,tart-guest-agent,vanilla-tahoe-template}.nix`.
2. Re-wire them in the capsule's `flake-module.nix`: the four `callPackage` lines
   (`tart-vm` takes `defaultTemplate = vanillaTahoeTemplate`), the
   `inherit packer-plugin-tart tart-guest-agent tart-vm;` in `packages`, their lines in the
   `tart-vms-packages` check, and `"packer"` + `"tart-guest-agent"` back in the
   `allowUnfreePredicate` list (tart-guest-agent's derivation marks itself unfree).
3. The capsule README's sections (Quick start, Bootstrap, Guest agent, Golden-image bake,
   Commands) come back from the same tree.

## Traps encoded during removal (do not relearn)

- The guest's `~/Downloads` must be the VirtioFS **symlink** into the host's;
  never rotate it guest-side (`mv` across filesystems = `cp`+`rm` — would copy
  host bytes into the guest and unlink them on the host). The macos-only gate
  on the sweeps (now in `modules/home/macos-user-agents.nix`) exists for exactly
  this reason.
- `masApps` fails activation on a host with no App Store login — keep the
  guest's `masApps = { }`.
- Guest captures on the guest's own Desktop are stranded — that's why the
  screencapture override pointed at the shared Downloads inbox.
- `tart-vm`'s grammar is `<subcommand> --vm NAME` (subcommand first).

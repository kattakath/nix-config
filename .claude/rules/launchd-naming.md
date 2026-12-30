---
# Scoped so it loads only when a .nix file is touched (every launchd unit is declared in one).
paths:
  - "**/*.nix"
---

# Launchd naming: `nix-<kebab>` arg0, never a bare interpreter

**Every launchd unit this repo authors MUST exec an `arg0` whose basename is
`nix-<activity>`** (e.g. `nix-file-rotation-downloads`). Never `sh`, `bash`, `zsh`, `dash`,
`python`/`python3`, `node`, `perl`, `ruby` or `env`.

- **Why:** BTM (Login Items) shows the `arg0` basename, so `nix-*` marks every agent as ours.
  It is also load-bearing for TCC: a `/nix/store` arg0 can read `~/Downloads`, `/bin/sh` gets EPERM.
- **Home Manager `launchd.agents`:** `modules/home/launchd-launcher.nix` sets `nix-<name>` for you.
  Do not also name the inner script `nix-<name>`.
- **Hand-written units** (nix-darwin `launchd.user.agents` / `launchd.daemons`): point arg0 at a
  `writeShellScriptBin`/`writeShellApplication` named `nix-<activity>`. No `wait4path` inside it.
- **Boot-ordering exception:** a `launchd.daemons` unit that must start at boot from `/nix` uses
  nix-darwin's `.command` plus `launcher.name = "nix-<name>"`
  (`modules/darwin/launchd-daemon-launchers.nix`: a root-volume launcher that keeps `wait4path`).
- **Upstream units are named too** (phase 2, same module): `activate-system`, `activate-agenix`,
  `nix-daemon`, `linux-builder`, `nh-clean`. **Only `org.nixos.darwin-store` stays `sh`**
  (installer-placed, not Nix-managed).

## Audit

```bash
for p in "$HOME"/Library/LaunchAgents/*.plist /Library/LaunchAgents/*.plist /Library/LaunchDaemons/*.plist; do
  [ -e "$p" ] || continue
  a0=$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$p" 2>/dev/null)
  [ -z "$a0" ] && a0=$(/usr/bin/plutil -extract Program raw -o - "$p" 2>/dev/null)
  case "$(basename "$a0")" in sh|bash|zsh|dash|python|python3|node|perl|ruby|env)
    echo "BARE-INTERP: $(/usr/bin/plutil -extract Label raw -o - "$p") -> $a0 ($p)";; esac
done
```

**Details:** measurements, the expected-hits table, rejected regroupings, and the sections code
comments cite: [`docs/launchd-naming-rationale.md`](../../docs/launchd-naming-rationale.md).
Mechanized by `ast-grep/rules/launchd-bare-interpreter-arg0.yml`.

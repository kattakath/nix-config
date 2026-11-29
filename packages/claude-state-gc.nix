# Reports — and on request prunes — the Claude Code runtime state a rebuild never
# touches.
#
# WHY THIS CANNOT BE A FLAKE CHECK OR AN ACTIVATION STEP, which is the same reason
# launchd-doctor exists: every byte here is a property of the RUNNING machine, written
# by Claude Code at runtime, and nothing in a generation describes it. `nix flake
# check` cannot see it and activation must not delete it — it is state activation does
# not own (ast-grep's activation-must-not-touch-secrets guards one such case), and silently removing an operator's
# transcripts on a rebuild is exactly the class of surprise that rule exists to stop.
#
# So this is an operator-invoked tool, DRY RUN BY DEFAULT. `--prune` is the opt-in.
#
# WHAT IT CLEANS, and why each is safe:
#   (a) orphaned plugin version directories. Claude Code installs a plugin at
#       cache/<marketplace>/<plugin>/<version>/ and leaves every previous version in
#       place on update. installed_plugins.json names the ONE version in use, so
#       anything else under that plugin is unreferenced. Measured 2026-10-01: 286
#       orphaned version dirs inside 266 MB of cache — a versionless marketplace
#       means a new directory per MERGE, so this grows with upstream activity rather
#       than with anything the operator does.
#   (b) `*.clone` scratch directories. Mid-update working copies; a leftover means an
#       update was interrupted. Never referenced once the update completes.
#
# WHAT IT ONLY REPORTS (read-only, and also as machine-readable modes, exit 3 = vacuous):
#   enabled plugins whose marketplace Nix does not register (`--plugins`), and installed
#   @kattakath plugins behind kattakath/skills' `stable` (`--lag`, a network read).
#
# WHAT IT DELIBERATELY DOES NOT TOUCH:
#   - the CURRENT version of every installed plugin, read from
#     installed_plugins.json rather than guessed from mtime. A heuristic that picked
#     "newest" would delete the live copy the moment an update was rolled back.
#   - `~/.claude/plugins/data/` — per-plugin runtime data. Some belongs to plugins no
#     longer installed, which LOOKS like garbage and is not: reinstalling a plugin is
#     routine, and its data surviving is the reason a reinstall is not a reset.
#   - transcripts and telemetry under ~/.claude. Large (~5 GB) but they are the
#     record, and deleting them is a judgement about what history is worth keeping —
#     not something a GC tool should decide. Reported, never pruned.
#   - ANY path under a `snapshots/` directory. Deliberately excluded by name:
#     ~/.local/state/claude-otel/snapshots/ holds deduped event extracts kept
#     OUTSIDE the collector's 50 MB x 5 rotation precisely so they survive it.
#     Sweeping them would destroy the only durable copy while the rotation keeps
#     doing its job.
{
  writeShellApplication,
  coreutils,
  findutils,
  jq,
  gnugrep,
  curl,
}:
writeShellApplication {
  name = "claude-state-gc";
  runtimeInputs = [
    coreutils
    findutils
    jq
    gnugrep
    curl
  ];
  text = ''
    prune=0
    # Enabled plugins a fresh Mac could not get back. Plugin enablement is a runtime choice
    # (modules/home/claude-plugins.nix, "NO SECOND LANE", re-affirmed by the operator
    # 2026-11-28), so a hand-enabled plugin is fine as long as Nix REGISTERS its
    # marketplace: a fresh Mac re-enables it with one /plugin click. The gap is a
    # marketplace Nix does not declare. settings.json's extraKnownMarketplaces is the
    # Nix-written set; `@synced` belongs to claude.ai account sync. Only this profile's
    # settings are read: the work profile's org plugins are deliberately not Nix-declared.
    # Prints one id per line. Returns 3 when settings.json is missing or unreadable: that
    # is VACUOUS, never an empty (clean) answer.
    settings="$HOME/.claude/settings.json"
    plugin_gaps() {
      [ -r "$settings" ] || return 3
      # `|| rc=$?`, never a bare call then `rc=$?`: writeShellApplication runs under
      # `set -e`, which would exit with jq's own code before the mapping below.
      rc=0
      jq -er '(.extraKnownMarketplaces // {} | keys) as $nix
              | [.enabledPlugins // {} | to_entries[]
                 | select(.value == true)
                 | select((.key | split("@") | last) as $mp
                          | $mp != "synced" and ($nix | index($mp) | not))
                 | .key] | .[]' "$settings" 2>/dev/null || rc=$?
      # jq -e exits 4 on empty output and 1 on a null/false last value: both mean
      # "parsed, no gap". 2 and 5 mean the file did not parse.
      case "$rc" in 0 | 1 | 4) return 0 ;; *) return 3 ;; esac
    }

    # Installed @kattakath plugins whose version LAGS kattakath/skills' `stable` (the ref the
    # marketplace auto-updates from). A stale install was the live carrier of the 2026-11-28
    # Google-rule incidents (the canon had moved; the plugin on disk had not). Read-only:
    # prints "<plugin> installed=<v> stable=<v>" per lagging plugin. Returns 3 (VACUOUS) when
    # the manifest is unreadable or stable cannot be read for ANY plugin, never "no lag".
    plugin_lag() {
      local manifest="$HOME/.claude/plugins/installed_plugins.json" ids id p inst st
      [ -r "$manifest" ] || return 3
      ids=$(jq -r '.plugins | keys[] | select(endswith("@kattakath"))' "$manifest" 2>/dev/null) || return 3
      [ -n "$ids" ] || return 0
      while IFS= read -r id; do
        p=''${id%@kattakath}
        inst=$(jq -r --arg id "$id" '.plugins[$id][0].version // empty' "$manifest")
        st=$(curl -fsS -m 10 "https://raw.githubusercontent.com/kattakath/skills/stable/plugins/$p/.claude-plugin/plugin.json" 2>/dev/null | jq -r '.version // empty') || st=
        [ -n "$st" ] || return 3
        [ "$inst" = "$st" ] || echo "$p installed=''${inst:-?} stable=$st"
      done <<< "$ids"
    }

    case "''${1:-}" in
      --prune) prune=1 ;;
      "" | --dry-run) ;;
      # The machine-readable form fleet-doctor § E12 reads. Exit 0 = the list (maybe
      # empty), 3 = vacuous.
      --plugins)
        plugin_gaps
        exit $?
        ;;
      # Machine-readable: lagging @kattakath plugins, one per line. 0 = list (maybe empty),
      # 3 = vacuous (manifest or stable unreadable).
      --lag)
        plugin_lag
        exit $?
        ;;
      *)
        echo "usage: claude-state-gc [--dry-run | --prune | --plugins | --lag]" >&2
        exit 2
        ;;
    esac

    root="$HOME/.claude/plugins"
    manifest="$root/installed_plugins.json"
    cache="$root/cache"

    if [ ! -r "$manifest" ]; then
      echo "claude-state-gc: no $manifest — nothing to do."
      exit 0
    fi

    # The ONE version per plugin that is actually installed. Read from the manifest,
    # never inferred: `installPath`'s basename is the version directory in use.
    keep=$(jq -r '.plugins | to_entries[]
                  | .key as $id
                  | ($id | split("@")) as $p
                  | .value[0].installPath
                  | select(. != null)
                  | sub(".*/cache/"; "")' "$manifest" 2>/dev/null || true)

    total=0
    count=0
    echo "== orphaned plugin version directories =="
    while IFS= read -r dir; do
      [ -n "$dir" ] || continue
      rel=''${dir#"$cache"/}
      # snapshots/ is never a candidate, wherever it appears.
      case "$rel" in */snapshots/* | snapshots/*) continue ;; esac
      if printf '%s\n' "$keep" | grep -qxF "$rel"; then continue; fi
      sz=$(du -sk "$dir" 2>/dev/null | cut -f1 || echo 0)
      total=$((total + sz))
      count=$((count + 1))
      if [ "$prune" -eq 1 ]; then
        rm -rf -- "$dir"
        echo "  pruned  $rel"
      else
        echo "  orphan  $rel"
      fi
    done <<EOF
    $(find "$cache" -mindepth 3 -maxdepth 3 -type d 2>/dev/null | sort)
    EOF

    echo "== interrupted-update scratch clones =="
    clones=0
    while IFS= read -r c; do
      [ -n "$c" ] || continue
      clones=$((clones + 1))
      if [ "$prune" -eq 1 ]; then
        rm -rf -- "$c"
        echo "  pruned  ''${c#"$root"/}"
      else
        echo "  leftover  ''${c#"$root"/}"
      fi
    done <<EOF
    $(find "$root" -maxdepth 4 -type d -name '*.clone' 2>/dev/null | sort)
    EOF

    echo
    echo "orphaned version dirs: $count  (~$((total / 1024)) MiB)"
    echo "scratch clones:        $clones"

    # REPORTED, NEVER PRUNED. Deleting the record is the operator's call, not a GC
    # tool's — and the figure is the point: it is what makes that call informed.
    if [ -d "$HOME/.claude/projects" ]; then
      echo "transcripts (~/.claude/projects): $(du -sh "$HOME/.claude/projects" 2>/dev/null | cut -f1) — NOT pruned, reported only"
    fi

    # REPORTED, NEVER PRUNED: plugin_gaps (top of the script). A missing or unreadable
    # settings.json is said out loud, never skipped: silence would read as "no gap".
    echo
    echo "== enabled plugins whose marketplace Nix does not register =="
    if gap=$(plugin_gaps); then
      if [ -n "$gap" ]; then
        printf '%s\n' "$gap" | sed 's/^/  /'
        echo "  fix (claude.ai only, never Nix): install the plugin from claude.ai so it arrives as @synced, then remove the local install that shadows it"
      else
        echo "  none"
      fi
    else
      echo "  NOT CHECKED: $settings is missing or unreadable"
    fi

    echo
    echo "== installed @kattakath plugins behind kattakath/skills stable =="
    if lag=$(plugin_lag); then
      if [ -n "$lag" ]; then
        printf '%s\n' "$lag" | sed 's/^/  /'
        echo "  fix: claude plugin marketplace update kattakath && claude plugin update <name>@kattakath"
      else
        echo "  none"
      fi
    else
      echo "  NOT CHECKED: installed_plugins.json unreadable or stable unreachable"
    fi

    if [ "$prune" -eq 0 ] && { [ "$count" -gt 0 ] || [ "$clones" -gt 0 ]; }; then
      echo
      echo "dry run. re-run with --prune to delete the above."
    fi
  '';
}

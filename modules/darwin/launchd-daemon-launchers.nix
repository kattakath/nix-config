# NAMED, BOOT-SAFE LAUNCHERS FOR nix-darwin `launchd.daemons` — so Login Items shows
# `nix-ollama`, not `sh`.
#
# RETIRE TRIGGER: delete this module when nix-darwin ships a named launcher for
# `launchd.daemons.<name>.command` (tracked upstream in nix-darwin issues #1219 and
# #1678; the maintainers' plan waits on PR #1205). Written as an upstream PR candidate:
# one option, no framework, no CLI, no registry.
#
# WHY. macOS Background Task Manager names a job by the BASENAME of its arg0
# (`sfltool dumpbtm`, measured 2026-12-29: Wireshark's `#!/bin/zsh` ChmodBPF script
# lists as "ChmodBPF"). Pinned nix-darwin `modules/launchd/default.nix` hard-codes
# `[ "/bin/sh" "-c" "/bin/wait4path /nix/store && exec <command>" ]`, so every
# `command =` daemon lists as "sh" — indistinguishable from foreign persistence
# (.claude/rules/launchd-naming.md).
#
# WHY NOT home-manager's shape (`modules/home/launchd-launcher.nix`). Its launcher is a
# /nix/store script, so it cannot run before the store mounts. A user agent can retry
# via KeepAlive; a boot daemon (clat-guard, ollama) must not depend on that. So the
# launcher lives on the root volume and keeps upstream's wait4path:
#
#   /usr/local/libexec/nix-launchd/<launcher.name>
#     #!/bin/sh
#     /bin/wait4path /nix/store && eval "$1"
#
# ONE CONSTANT SCRIPT, copied under each name (prior art: the "launchd trampoline"
# pattern in jpe-nix/nix-darwin and phinze/nix-config's launchd-launchers, both
# unlicensed — the pattern is cited, the code is ours). It embeds NO store path, so a
# rollback or a garbage collection can never strand it. `$1` is `exec <command>`,
# passed whole and eval'd, keeping upstream's shell-string semantics: `ollama serve`
# is a command line, not argv.
#
# Mirrors home-manager's `launcher.name` only. `waitForNixStore` and `launcher.shell`
# are NOT mirrored: a root-volume launcher must always wait and must be /bin/sh, so
# those would be options nothing can set (hygiene NH-B-dead-option).
#
# TCC: unchanged. These daemons already ran as /bin/sh; the responsible process is
# still /bin/sh (docs/launchd-naming-rationale.md § TCC).
#
# ROLLBACK: set `launcher.name = null` (the default) and the daemon goes back to
# upstream's `sh -c` shape. Stale launcher files are pruned on the next activation.
#
# SINGLE POINT OF FAILURE. Only activation writes /usr/local/libexec/nix-launchd; boot never
# reinstalls it.
# Once nix-daemon and activate-system run through it (phase 2), losing that directory
# means no Nix daemon and no /run/current-system after the next boot. Recovery runs
# without either: `sudo /nix/var/nix/profiles/system/activate` reinstalls it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  dir = "/usr/local/libexec/nix-launchd";

  trampoline = pkgs.writeText "nix-launchd-trampoline" ''
    #!/bin/sh
    # Installed by nix-config modules/darwin/launchd-daemon-launchers.nix. Do not edit.
    /bin/wait4path /nix/store && eval "$1"
  '';

  named = lib.filterAttrs (_: d: d.launcher.name != null) config.launchd.daemons;
  names = lib.mapAttrsToList (_: d: d.launcher.name) named;
in
{
  options.launchd.daemons = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { config, ... }:
        {
          options.launcher.name = lib.mkOption {
            type = lib.types.nullOr (lib.types.strMatching "nix-[a-z0-9][a-z0-9-]*");
            default = null;
            example = "nix-ollama";
            description = ''
              Name of the root-volume launcher (${dir}/<name>) the daemon's
              `command` is started through, instead of nix-darwin's `/bin/sh -c`.
              macOS lists the daemon under this name in System Settings > Login
              Items & Extensions. `null` keeps upstream's shape.
            '';
          };
          # Gate on the name ONLY. Gating on `command` too makes serviceConfig's shape
          # depend on it, and logging.nix reads serviceConfig to build that same
          # command (infinite recursion, measured). The assertion below covers it.
          config = lib.mkIf (config.launcher.name != null) {
            serviceConfig.ProgramArguments = lib.mkForce [
              "${dir}/${config.launcher.name}"
              "exec ${config.command}"
            ];
          };
        }
      )
    );
  };

  config = lib.mkMerge [
    # UPSTREAM UNITS (phase 2). Each name is gated on upstream's own enable flag:
    # an ungated `launcher.name` would create a command-less daemon where upstream
    # left it out. Set here, not in modules/darwin/nix.nix, because only a host that
    # imports this module has the option. Kept OUT of the `named != { }` mkIf below,
    # which reads launchd.daemons and would recurse.
    {
      launchd.daemons.nh-clean.launcher.name = lib.mkIf config.programs.nh.clean.enable "nix-nh-clean";
      launchd.daemons.linux-builder.launcher.name =
        lib.mkIf config.nix.linux-builder.enable "nix-linux-builder";
      # "nix-daemon", not "nix-nix-daemon": the binary's own name already carries the
      # prefix. Its reload paths (`launchctl kill HUP` / `kickstart` on the label in
      # pinned nix-darwin modules/nix/default.nix) are unaffected: the launcher execs,
      # so the label's PID is nix-daemon itself.
      launchd.daemons.nix-daemon.launcher.name = lib.mkIf config.nix.enable "nix-daemon";
      # On darwin this daemon is the ONLY thing that fills /run/agenix (pinned agenix
      # modules/age.nix: no activation-script path), at boot and on every plist reload.
      launchd.daemons.activate-agenix.launcher.name = lib.mkIf config.age.enable "nix-activate-agenix";
      # Always present (pinned nix-darwin modules/services/activate-system). At boot it
      # sets /run/current-system and runs ./launchd-reconcile.nix's boot half.
      launchd.daemons.activate-system.launcher.name = "nix-activate-system";
    }
    (lib.mkIf (named != { }) {
      assertions =
        lib.mapAttrsToList (n: d: {
          assertion = d.command != "";
          message = "launchd.daemons.${n}.launcher.name is set but the daemon has no `command`; the launcher only wraps `command`.";
        }) named
        ++ lib.mapAttrsToList (n: d: {
          assertion = lib.head d.serviceConfig.ProgramArguments == "${dir}/${d.launcher.name}";
          message = "launchd.daemons.${n}: ProgramArguments[0] is not its launcher; something else overrides it.";
        }) named
        ++ [
          {
            assertion = lib.length names == lib.length (lib.unique names);
            message = "launchd.daemons: two daemons share a launcher.name (${toString names}).";
          }
        ];

      # extraActivation runs BEFORE the launchd step (pinned nix-darwin
      # modules/system/activation-scripts.nix), so a launcher exists before its plist
      # loads. Atomic: write .new, then rename over the old file.
      system.activationScripts.extraActivation.text = lib.mkAfter ''
        echo "installing named launchd launchers in ${dir}..." >&2
        /usr/bin/install -d -m 0755 -o root -g wheel ${dir}
        for n in ${lib.escapeShellArgs names}; do
          /bin/cp ${trampoline} "${dir}/.$n.new"
          /usr/sbin/chown root:wheel "${dir}/.$n.new"
          /bin/chmod 0555 "${dir}/.$n.new"
          /bin/mv -f "${dir}/.$n.new" "${dir}/$n"
          if [ ! -x "${dir}/$n" ]; then
            echo "error: launcher ${dir}/$n is missing or not executable" >&2
            exit 1
          fi
        done
      '';

      # Prune AFTER the launchd step has unloaded any retired plist.
      system.activationScripts.postActivation.text = lib.mkAfter ''
        keep=" ${toString names} "
        for f in ${dir}/*; do
          [ -f "$f" ] || continue
          case "$keep" in
            *" $(/usr/bin/basename "$f") "*) ;;
            *) echo "removing retired launchd launcher $f" >&2; /bin/rm -f "$f" ;;
          esac
        done
      '';
    })
  ];
}

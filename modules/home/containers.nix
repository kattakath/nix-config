# The per-user container runtime (darwin only): Colima, declared through
# home-manager's own `services.colima`, replacing the Docker Desktop cask.
#
# WHY: Docker Desktop's privileged helper binds the system socket to ONE account's home,
# so it cannot be owned declaratively. Story: docs/map/modules-home.md § containers.nix.
#
# Upstream-first (pinned home-manager `modules/services/colima.nix`):
#   services.colima.enable                          :17
#   services.colima.profiles.<name>.isService       :121   one launchd agent per profile (`launchd.agents`)
#   services.colima.profiles.<name>.isActive        :130   `colima start --activate=true`
#   services.colima.profiles.<name>.setDockerHost   :143   exports DOCKER_HOST=unix://$COLIMA_HOME/<p>/docker.sock (`dockerHostProfile`)
#   services.colima.profiles.<name>.settings               rendered to $COLIMA_HOME/<p>/colima.yaml (`yamlFormat.generate`)
#   services.colima.colimaHomeDir                   :19    default `.colima` for stateVersion < 26.05, also sets $COLIMA_HOME
# `nix-darwin` has NO `virtualisation.*` namespace (grepped the pinned input's modules/ for
# `docker|colima|podman|virtualisation`), so the home-manager one is the whole surface.
# Per-user by construction: agent, $COLIMA_HOME and socket all live in the user's domain.
# The agent's arg0 is `nix-colima-default` via ./launchd-launcher.nix. Genuinely custom
# here: the `local.containers.enable` switch, the profile's `settings`, the docker client.
#
# `setDockerHost` and the profile flags are spelled out because the module's
# `setDockerHost` default is `versionAtLeast home.stateVersion "26.05"` (:74); on this
# fleet's 24.05 the `docker` CLI would otherwise look for Docker Desktop's socket.
# `isActive` also runs `docker context use colima` (DOCKER_HOST still wins; docker's
# one-line notice about it is expected).
#
# `runtime` in `settings` must NEVER be dropped: colima treats a colima.yaml with
# `Runtime == ""` as NO config (colima 0.10.3 `config/config.go:143`, `cmd/start.go:474`)
# and silently ignores every other key. `vmType = vz` is Apple's Virtualization framework
# (no qemu, native virtiofs mounts). `arch`, `vmType`, `mountType` and `runtime` are FIXED
# once the VM exists (`cmd/start.go` setFixedConfigs); changing them means `colima delete`.
#
# The docker CLI is nixpkgs' `docker-client`, whose wrapper already carries buildx and
# compose via `DOCKER_CLI_PLUGIN_DIRS` (pinned nixpkgs `pkgs/applications/virtualization/
# docker/default.nix`), so no ~/.docker/cli-plugins links. It is also colima's
# `dockerPackage`. Nothing in this repo consumes the socket.
#
# NOT `programs.docker-cli` (pinned home-manager `modules/programs/docker-cli.nix`): it
# links `config.json` READ-ONLY from the store, while `--activate` writes `currentContext`
# and `docker login` writes `auths` into it — both would fail.
#
# COST: one VM per LOGGED-IN account, started at login, holding `cpu`/`memory` below.
# `disk` is a sparse image and can only ever be INCREASED after creation.
#
# Defaults OFF, enabled per account: a second account's agents cannot be bootstrapped
# before its first login (`gui/<uid>` does not exist; bootstrapping aborts activation).
#
# First start downloads the ~200 MB Ubuntu guest image into $COLIMA_HOME; the
# agent logs to $XDG_STATE_HOME/colima/default.log (module default, :155).
#
# RESTART through the agent: `launchctl kickstart -k gui/$UID/org.nix-community.home.colima-default`.
# Never a bare `colima restart`: it stopped the VM, then refused to start it ("Resize
# instance colima's disk from 20GiB to 0B … disk shrinking is not supported", measured
# 2026-12-29), leaving colima down until a kickstart. Lima's `_config/override.yaml`
# (below) is read only at VM start, so a change to it needs this restart.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.containers;
  # One docker for the shell AND the colima agent — see the header.
  dockerClient = pkgs.docker-client;

  # PAUSE ON BATTERY. The idle VM costs ~18 CPU ms/s (powermetrics, 2026-12-21), and
  # nothing in this repo needs it on battery: the socket has no consumer (header), and
  # gitlab-runner uses the tart executor. Same shape as media-cli's media-queue-power: one
  # launchd StartInterval tick, no loop of its own, marker-gated so it never starts what
  # the operator stopped.
  # upstream-first: grepped the pinned home-manager modules/services/colima.nix and
  # modules/ for battery|pmset|power — no option. no community tool owns this (searched
  # nixpkgs for battery: battery-toolkit, batsignal and the rest gate charging or notify).
  # Stop = `launchctl bootout` of the upstream agent, not `colima stop`: that agent has
  # KeepAlive.SuccessfulExit, so a clean exit would restart it. Bootout SIGTERMs
  # `colima start -f`, which shuts the VM down (measured 2026-12-21: ~1 s, then
  # bootstrap brings it back). An `activate` on battery re-bootstraps the agent; the next
  # tick stops it again.
  colimaLabel = "org.nix-community.home.colima-default";
  colimaPowerMonitor = pkgs.writeShellApplication {
    name = "colima-power-monitor";
    text = ''
      domain="gui/$(/usr/bin/id -u)"
      plist="$HOME/Library/LaunchAgents/${colimaLabel}.plist"
      marker="${config.xdg.stateHome}/colima/power-paused"
      log() { echo "[$(/bin/date '+%Y-%m-%d %H:%M:%S')] $*"; }

      # First line of `pmset -g ps`: "Now drawing from 'AC Power'" or 'Battery Power'.
      # Needs no privilege. Fails OPEN: an unknown or empty source changes nothing.
      src=$(/usr/bin/pmset -g ps 2>/dev/null | /usr/bin/sed -n "1s/.*'\(.*\)'.*/\1/p")
      loaded() { /bin/launchctl print "$domain/${colimaLabel}" >/dev/null 2>&1; }

      case "$src" in
        "Battery Power")
          if loaded; then
            /bin/mkdir -p "$(dirname "$marker")"
            /usr/bin/touch "$marker"
            /bin/launchctl bootout "$domain/${colimaLabel}"
            log "colima: stopped on battery"
          fi
          ;;
        "AC Power")
          if [ -f "$marker" ]; then
            loaded || /bin/launchctl bootstrap "$domain" "$plist"
            /bin/rm -f "$marker"
            log "colima: started on AC"
          fi
          ;;
      esac
    '';
  };
in
{
  options.local.containers = {
    enable = lib.mkEnableOption ''
      the per-user Colima container runtime (`services.colima`) with the
      `docker` CLI pointed at this user's own socket via DOCKER_HOST
    '';
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [ dockerClient ];

    services.colima = {
      enable = true;
      dockerPackage = dockerClient;
      profiles.default = {
        isService = true;
        isActive = true;
        setDockerHost = true;
        settings = {
          # Load-bearing — see the header: an absent `runtime` makes colima treat
          # the whole file as empty.
          runtime = "docker";
          arch = "host";
          vmType = "vz";
          mountType = "virtiofs";
          # Home-manager's module default is an EXPLICIT `mounts = []`, which colima
          # treats as "share nothing" rather than falling back to its own CLI default
          # of auto-mounting `~`. Without this, every wp-env bind mount under $HOME
          # resolves to an empty root-owned dir inside the guest (a client's
          # local WordPress clone hit this 2026-09-24/28: "elementor plugin could not
          # be found" because wp-content/plugins was never actually shared).
          mounts = [
            {
              location = "~";
              writable = true;
            }
          ];
          # Sized for the 36 GiB / 12-core (6P+6E) M3 Pro, 2026-09-21: cpu = the
          # P-core count (idle vCPUs are free); memory is a hard budget, not a soft
          # cap — vz commits pages lazily, and Lima attaches a virtio balloon device but
          # never inflates it (zero `TargetVirtualMachineMemorySize` calls in
          # lima-vm/lima, checked 2026-09-21), so the guest page cache grows into it
          # and only a VM restart hands it back. 12 GiB (~33%) leaves ~24 GiB
          # for native Ollama models + GUI. The 4/4 before was Lima's builtin floor.
          cpu = 6;
          memory = 12;
          disk = 100;
        };
      };
    };

    # LOOPBACK-ONLY PORT FORWARDS. colima 0.10.3 (`environment/vm/lima/yaml.go`, the
    # "bind 0.0.0.0" block) emits a guest 0.0.0.0 -> host 0.0.0.0 rule, so every published
    # container port lands on every host interface. And Lima 2.3.0 forwards a guest
    # 127.0.0.1 port below 1024 on host 0.0.0.0 (`pkg/portfwd/listener_darwin.go`
    # pseudoLoopbackListener: it closes non-loopback peers only AFTER the TCP handshake).
    # The guest's own dnsmasq on 127.0.0.1:53 therefore showed up as `*:53` on the Mac,
    # and a LAN `nc -z <mac> 53` connected (measured 2026-12-29). Nothing on the host
    # resolves through the guest. Upstream first: colima has no knob for this
    # (`portForwarder` is only ssh/grpc/none), and home-manager's colima module has none.
    # Lima's own `$LIMA_HOME/_config/override.yaml` (`pkg/limayaml/load.go`) does: its
    # portForwards come FIRST (`defaults.go` FillDefault, `slices.Concat(o, y, d)`), and the
    # first matching rule wins. Rule 1 copies the shape of Lima's own SSH-port ignore rule
    # (`pkg/hostagent/port.go` portForwardRules). The override takes effect at the next VM start.
    home.file."${config.services.colima.colimaHomeDir}/_lima/_config/override.yaml".source =
      (pkgs.formats.yaml { }).generate "lima-override.yaml"
        {
          portForwards = [
            {
              guestIP = "0.0.0.0";
              guestIPMustBeZero = false;
              guestPort = 53;
              proto = "any";
              ignore = true;
            }
            {
              guestIP = "0.0.0.0";
              guestIPMustBeZero = true;
              guestPortRange = [
                1
                65535
              ];
              hostIP = "127.0.0.1";
              hostPortRange = [
                1
                65535
              ];
              proto = "any";
            }
          ];
        };

    launchd.agents.colima-power = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe colimaPowerMonitor) ];
        # 60 s: up to a minute of VM on battery after unplugging, for one wakeup a minute.
        StartInterval = 60;
        RunAtLoad = true;
        ProcessType = "Background";
        StandardOutPath = "${config.xdg.stateHome}/colima/power.log";
        StandardErrorPath = "${config.xdg.stateHome}/colima/power.log";
      };
    };
  };
}

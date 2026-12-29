# Ollama as a SYSTEM daemon, shared by every account on the Mac.
#
# WHY A DAEMON AND NOT THE PER-USER AGENT. home-manager's `services.ollama`
# emits `launchd.agents.ollama`, which lives inside ONE user's GUI session: it
# starts at that user's login and its models sit in that user's home — so the
# server exists only while that one account happens to be logged in, and any
# further account on the machine would need its own 31 GB model store. A system
# daemon has neither problem: one process, one model store, up from boot and
# reachable on loopback by whoever is logged in.
#
# upstream-first: grepped the pinned nix-darwin for an ollama service —
# `modules/services/` has NO ollama.nix and the string appears nowhere under
# `modules/`. Nothing models this, so the daemon is genuinely custom. It is
# still built on nix-darwin's own `launchd.daemons` primitive
# (modules/launchd/default.nix:155), not a hand-rolled plist.
#
# The `launchd-naming` rule's load-bearing half does not apply: that rule exists
# so an adhoc-signed /nix/store arg0 keeps TCC read access to ~/Desktop,
# ~/Documents and ~/Downloads. This daemon runs as root against
# `modelsPath` under /var/lib and reads none of those.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.ollamaDaemon;

  # Ollama's GPU probe is a ~30s watchdog around a `llama-server` discovery
  # subprocess. When it times out, ollama does not fail and does not retry — it
  # logs one WARN, records `library=cpu total_vram="0 B"`, drops the default
  # context from 32768 to 4096, and serves that way for the life of the process.
  # Measured 2026-09-22 on this Mac: three of four starts fell back, and a
  # config-unchanged `launchctl kickstart -k` recovered Metal every time.
  #
  # So the fault is TRANSIENT, not a misconfiguration. Nothing about running as
  # a root system daemon prevents Metal — verified by running the same binary
  # four ways (user+shell, root+shell, daemon with and without SessionCreate);
  # all four reached `library=Metal ... "Apple M3 Pro" 28.1 GiB`. Do not
  # "fix" this by converting the daemon to a per-user agent: that trades the
  # shared model store away for nothing.
  #
  # The log is the only signal. `/api/ps` reports `size_vram` solely while a
  # model is resident, so an idle server looks identical either way.
  metalGuard = pkgs.writeShellApplication {
    name = "nix-ollama-metal-guard";
    text = ''
      LOG=${lib.escapeShellArg cfg.logPath}
      STAMP=${lib.escapeShellArg (builtins.dirOf cfg.modelsPath + "/.metal-guard-stamp")}
      COOLDOWN=1800

      [ -r "$LOG" ] || exit 0

      # Bounded read: this log is append-only between rotations (logging.nix's root
      # tick copytruncates it), so a whole-file grep every interval is unbounded. The bounded tail
      # always contains the most recent startup banner.
      last=$(tail -n 2000 "$LOG" | grep 'inference compute' | tail -1 || true)
      [ -n "$last" ] || exit 0

      case "$last" in
        *library=cpu*) ;;
        *) exit 0 ;;
      esac

      # Rate limit. If a restart does NOT recover Metal, the next line would
      # still read library=cpu and we would kickstart forever. One attempt per
      # cooldown turns a permanent failure into a slow server instead of a
      # restart loop.
      now=$(date +%s)
      if [ -f "$STAMP" ]; then
        prev=$(cat "$STAMP" 2>/dev/null || echo 0)
        if [ $(( now - prev )) -lt "$COOLDOWN" ]; then exit 0; fi
      fi
      printf '%s\n' "$now" > "$STAMP"

      printf 'nix-ollama-metal-guard: ollama is on CPU; kickstarting org.nixos.ollama\n' >&2
      /bin/launchctl kickstart -k system/org.nixos.ollama
    '';
  };

  # `pullMissing`'s one-shot. Pulls each declared tag the daemon does not list, one
  # at a time, and nothing once all are present, so the hourly run costs a single
  # `ollama list`. Match on the captured list, not `ollama list | grep -q`: grep's
  # early exit SIGPIPEs `ollama list` (141), which reads as "absent" and re-pulls
  # every run (the trap local-rag's ollama-local-pull documents). A tag without
  # ":" is Ollama's ":latest".
  pullScript = pkgs.writeShellApplication {
    name = "nix-ollama-pull";
    runtimeInputs = [ cfg.package ];
    text = ''
      export OLLAMA_HOST=${lib.escapeShellArg "${cfg.host}:${toString cfg.port}"}
      # launchd gives a daemon NO $HOME, and the ollama CLIENT panics without one
      # ("panic: $HOME is not defined", exit 2; measured 2026-12-09, and this job
      # pulled nothing until it was set). Same home as the daemon's own HOME.
      export HOME=${lib.escapeShellArg (dirOf cfg.modelsPath)}
      for _ in $(seq 1 60); do ollama list >/dev/null 2>&1 && break; sleep 2; done
      if ! have="$(ollama list 2>&1)"; then
        echo "nix-ollama-pull: 'ollama list' failed on $OLLAMA_HOST (next run retries): $have" >&2
        exit 0
      fi
      rc=0
      for want in ${lib.escapeShellArgs cfg.models}; do
        case "$want" in *:*) tag="$want" ;; *) tag="$want:latest" ;; esac
        case $'\n'"$have" in
          *$'\n'"$tag "* | *$'\n'"$tag"$'\t'*) continue ;;
        esac
        echo "nix-ollama-pull: pulling $tag" >&2
        if ollama pull "$tag" >&2; then
          echo "nix-ollama-pull: pulled $tag" >&2
        else
          echo "nix-ollama-pull: FAILED $tag; next run retries" >&2
          rc=1
        fi
      done
      exit "$rc"
    '';
  };

  loopback = [
    "127.0.0.1"
    "::1"
    "localhost"
  ];
in
{
  options.local.ollamaDaemon = {
    enable = lib.mkEnableOption ''
      a machine-wide `ollama serve` on loopback, so every account shares one
      server and one model store instead of one per login
    '';

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = ''
        Bind address. Stays on LOOPBACK deliberately: a shared server is still
        a local one, and `0.0.0.0` would expose an unauthenticated model
        runtime to the network. Every consumer on this Mac reaches it over
        loopback regardless of which user they run as.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 11434;
      description = ''
        Ollama's own default. The home profile (modules/home/default.nix)
        threads `host` and this port into `local.mediaCli.ollamaHost` and
        `services.ollama.{host,port}`, so a change here reaches every consumer.
      '';
    };

    models = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        Model tags a consumer on this Mac needs. Never pulled by `activate`: that
        would make activation depend on the network and a multi-GB download.
        With `pullMissing` (below), a background launchd one-shot pulls the ones
        the daemon lacks. /fleet-doctor § E18 still reports a declared tag that
        is missing.
      '';
    };

    pullMissing = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Run `org.nixos.ollama-pull`: a launchd one-shot that pulls every declared
        `models` tag the daemon does not have, at load and hourly (so a boot with
        no network retries), and pulls nothing once all are present. It never runs
        inside `activate`. Prior art: NixOS `services.ollama.loadModels` (pinned
        nixpkgs nixos/modules/services/misc/ollama.nix, its
        `systemd.services.ollama-model-loader`), which nix-darwin lacks.
      '';
    };

    modelsPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/ollama/models";
      description = ''
        Shared model store, outside any user's home — that is the whole point.
        /var/lib, the system-daemon state convention.

        Moving an existing store here is a RENAME, not a copy: /Users and
        /private/var are firmlinked onto the same APFS data volume, so 31 GB
        relocates instantly.
      '';
    };

    noCloud = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set `OLLAMA_NO_CLOUD=1` ("Disable Ollama cloud features (remote inference and
        web search)", `ollama serve --help` at 0.40.15). Local models keep working;
        a `:cloud` tag stops working, and no consumer here uses one (grepped
        2026-12-09). Forced like OLLAMA_HOST, so an `environmentVariables`
        override cannot drop it by accident. Ollama itself documents no usage
        telemetry; this closes the cloud half.
      '';
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.ollama;
      defaultText = lib.literalExpression "pkgs.ollama";
      description = "The ollama build the daemon serves from.";
    };

    environmentVariables = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {
        # THE POWER BUDGET, and it is measured, not guessed. This Mac charges at
        # 35 W; one generation draws about 10 W, so the safe configuration is
        # "never more than one resident runner and never more than one request
        # in flight". Raising either of these is how a describe burst starts
        # outrunning the charger.
        #
        # These moved here from `services.ollama.environmentVariables` in
        # modules/home/default.nix when the server became a daemon. They HAD to
        # move: that option only reaches home-manager's own agent, so once the
        # capsule stopped managing the server the whole block went inert —
        # declared, evaluated, and reaching nothing. Keep the fact in ONE place,
        # next to the process it configures.
        # WHY 1, and not a round number: a 6.1 GB vision model IS the whole GPU.
        # media-describe serialises within a run, but that lock covers the
        # WORKER only — a hand-run `media-describe` alongside a draining queue
        # would otherwise put two inferences on one GPU.
        # Ollama queues rather than thrashes, so the failure mode is slow rather
        # than broken; this states the constraint where the resource actually
        # is, instead of in one of its callers.
        OLLAMA_MAX_LOADED_MODELS = "1";
        # Read by `ollama serve`, never by clients, so it cannot be set through
        # a shell variable — a login shell's environment never reaches a
        # launchd-started daemon.
        OLLAMA_NUM_PARALLEL = "1";
        # A bounded unload timer is a SAFETY NET, not an optimisation: the
        # idle-burn bug class (ollama#2129, #13232) is filed against qwen3-vl
        # variants, which is exactly the vision model this fleet runs. 10m keeps
        # batch describe runs warm between bursts while still guaranteeing an
        # idle Mac lets go of the GPU.
        OLLAMA_KEEP_ALIVE = "10m";
      };
      description = ''
        Extra environment for `ollama serve`. `OLLAMA_HOST` and
        `OLLAMA_MODELS` are set from the options above and always win, so this
        is for tuning only.
      '';
    };

    logPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/log/ollama-daemon.log";
      description = ''
        Where the daemon's stdout/stderr land. Named because `metalGuard` reads
        it: the CPU-fallback it heals is visible ONLY in this log.
      '';
    };

    metalGuard = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Watch for ollama's transient GPU-discovery timeout and restart the
        daemon once when it lands on CPU. The fallback is silent — one WARN,
        then an 8x smaller context and CPU inference for the life of the
        process — so without this the only symptom is "generation feels slow".
        Set false to observe the raw behaviour.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    # The store directory must exist before the daemon's first run, and it must
    # NOT be recreated under a user's ownership — root owns it, and clients only
    # ever reach the models through HTTP, never the filesystem. So 0755 is
    # enough: no client needs read access to the blobs.
    # preActivation, not postActivation: pinned nix-darwin
    # modules/system/activation-scripts.nix runs preActivation (:114) before
    # `launchd` (:128) loads the daemon and postActivation (:140) after it, so on a
    # first activation the RunAtLoad daemon would start before the dir existed.
    # Upstream searched (pinned inputs): nix-darwin has no ollama module and no
    # directory-creation option; home-manager's services.ollama is a per-user
    # launchd.agents with no models-path option, and this is a root daemon.
    system.activationScripts.preActivation.text = lib.mkBefore ''
      mkdir -p ${lib.escapeShellArg cfg.modelsPath}
    '';

    launchd.daemons.ollama = {
      # `command`, NOT `ProgramArguments`: the boot-ordering exception in
      # .claude/rules/launchd-naming.md (the measurements live there), not a
      # style choice. It runs as root against /var/lib/ollama and reads no
      # TCC-gated folder, so only BTM legibility is lost. The process after exec
      # is upstream `ollama` itself, not a nix-* wrapper.
      command = "${cfg.package}/bin/ollama serve";
      serviceConfig = {
        RunAtLoad = true;
        KeepAlive = true;

        # Same power brake the per-user agent carried. `ollama serve` will take
        # every CPU thread it is given; Background QoS is what keeps a
        # generation inside the charger's budget on battery rather than
        # spiking the package power.
        ProcessType = "Background";

        # Tuning first, then the two the module owns — so host/models cannot be
        # overridden out from under the daemon by an `environmentVariables` entry.
        EnvironmentVariables =
          cfg.environmentVariables
          // {
            OLLAMA_HOST = "${cfg.host}:${toString cfg.port}";
            OLLAMA_MODELS = cfg.modelsPath;
          }
          // lib.optionalAttrs cfg.noCloud {
            OLLAMA_NO_CLOUD = "1";
          }
          // {
            # ollama writes non-model state (history, keys) next to HOME. Without
            # this it would land in /var/root, which is both wrong and invisible.
            HOME = builtins.dirOf cfg.modelsPath;
          };

        StandardOutPath = cfg.logPath;
        StandardErrorPath = cfg.logPath;
      };
    };

    # A SECOND unit rather than logic inside `ollama serve`: the thing being
    # healed is the server's own startup, so the healer cannot live inside it.
    # StartInterval (not a hand-rolled sleep loop) is launchd's own primitive
    # for this, and the body is a bounded tail+grep — cheap enough that 5
    # minutes costs nothing and bounds the window spent on CPU.
    launchd.daemons.ollama-metal-guard = lib.mkIf cfg.metalGuard {
      # `command` for the same boot-ordering reason the daemon above documents:
      # a store-path arg0 with RunAtLoad loses the /nix mount race and NEVER
      # self-heals. After exec the process is `nix-ollama-metal-guard`, which is
      # what the launchd-naming rule is actually about.
      command = "${metalGuard}/bin/nix-ollama-metal-guard";
      serviceConfig = {
        RunAtLoad = true;
        StartInterval = 300;
        # Explicitly NOT KeepAlive: this is a periodic one-shot that exits 0.
        ProcessType = "Background";
        StandardOutPath = cfg.logPath;
        StandardErrorPath = cfg.logPath;
      };
    };

    # `pullMissing`: pull declared models the daemon lacks, OUTSIDE activation.
    # RunAtLoad covers a fresh declaration (a changed tag list changes the plist, so
    # launchd reloads and runs it); StartInterval retries a boot with no network.
    # launchd never runs two instances of one job, so a multi-GB pull cannot overlap
    # the next tick. `command` for the boot-ordering reason the daemon above states.
    launchd.daemons.ollama-pull = lib.mkIf (cfg.pullMissing && cfg.models != [ ]) {
      command = "${pullScript}/bin/nix-ollama-pull";
      serviceConfig = {
        RunAtLoad = true;
        StartInterval = 3600;
        ProcessType = "Background";
        StandardOutPath = cfg.logPath;
        StandardErrorPath = cfg.logPath;
      };
    };

    # The CLI, so `ollama list|run|pull` talk to this daemon (default host matches).
    environment.systemPackages = [ cfg.package ];

    assertions = [
      {
        assertion = lib.elem cfg.host loopback;
        message = "local.ollamaDaemon.host = \"${cfg.host}\" is not loopback. The Ollama API has no authentication; binding it off-loopback exposes model execution to the network.";
      }
    ];
  };
}

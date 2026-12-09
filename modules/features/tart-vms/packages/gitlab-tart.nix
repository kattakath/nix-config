# GitLab side of the shared-slot CI story: cirruslabs' first-party
# gitlab-tart-executor (ephemeral Tart VM per GitLab CI job, custom-executor
# interface) packaged from its release binary — nixpkgs carries it nowhere —
# plus SLOT SHIMS that make its VMs share the host's two-macOS-guest budget
# with the GitHub local.tart.githubRunners controllers (packages/tart-slots.nix is the
# single protocol; the executor itself knows nothing about slots).
#
# Shim contract (gitlab-runner config.toml [runners.custom] points at these):
#   nix-gitlab-tart-prepare  acquire a slot keyed vm=gitlab-<CI_JOB_ID>
#                            (the executor's own deterministic VM name:
#                            internal/gitlab/env.go `fmt.Sprintf("gitlab-%s",
#                            e.JobID)`), then exec the real prepare. The wait is
#                            BOUNDED (TR_SLOT_WAIT, default 120s): prepare runs
#                            after the coordinator has already assigned the job,
#                            so on expiry it exits SYSTEM_FAILURE_EXIT_CODE —
#                            the job then fails as runner_system_failure after
#                            gitlab-runner's bounded retries — instead of quietly eating
#                            the job's own timeout.
#   nix-gitlab-tart-run      passthrough.
#   nix-gitlab-tart-cleanup  real cleanup first (deletes the VM), then release
#                            the slot by vm name — gitlab-runner ALWAYS runs
#                            cleanup, even when prepare failed, so a slot can
#                            never leak past a job. Stale-slot reclaim (vm no
#                            longer in `tart list`) covers hard crashes.
#   nix-gitlab-tart-config   passthrough (executor's config stage).
# `tart-gitlab-print-config` prints the exact config.toml stanza with these
# store paths, for a hand-managed config.toml. The declarative alternative is
# ../gitlab-runner.nix (local.tart.gitlabRunner.*), which renders config.toml
# at agent start from a runtime token file — either way the glrt-… runner
# token never enters the store (the fleet's no-secrets-in-nix boundary).
#
# macOS 15+ note (upstream README): the "Local Network" privacy gate can stall
# VM SSH; either run prepare/run via the executor's privileged
# localnetworkhelper or pre-allow RFC1918 in com.apple.network.local-network.
{
  lib,
  stdenvNoCC,
  fetchurl,
  writeShellApplication,
  writeTextFile,
  shellcheck-minimal,
  coreutils,
  gnugrep,
  findutils,
  tart,
  # ../slot-defaults.nix, passed in by both callers (a capsule leaf takes what it needs
  # as an argument; no `..` path literal).
  slotDefaults,
}:
let
  version = "1.28.0";

  executor = stdenvNoCC.mkDerivation {
    pname = "gitlab-tart-executor";
    inherit version;
    src = fetchurl {
      url = "https://github.com/cirruslabs/gitlab-tart-executor/releases/download/${version}/gitlab-tart-executor-darwin-arm64";
      hash = "sha256-+cqtblS83EuqNQkJ0cO7AvR5lFAS5znavVnbB0LoNGg=";
    };
    dontUnpack = true;
    installPhase = ''
      install -D -m 0755 "$src" "$out/bin/gitlab-tart-executor"
    '';
    meta = {
      description = "GitLab Runner custom executor running jobs in ephemeral Tart VMs";
      homepage = "https://github.com/cirruslabs/gitlab-tart-executor";
      license = lib.licenses.mit;
      platforms = [ "aarch64-darwin" ];
      mainProgram = "gitlab-tart-executor";
    };
  };

  writeShellLib = import ./write-shell-lib.nix { inherit writeTextFile shellcheck-minimal; };
  slotsLib = import ./tart-slots.nix { inherit writeShellLib; };
  guestDns = import ./guest-dns.nix { inherit writeShellLib; };

  exe = lib.getExe executor;
  tartBin = lib.getExe tart;

  slotEnvDefaults = ''
    export TART="''${TART:-${tartBin}}"
    # Fallback ONLY for the imperative `tart-gitlab-print-config` route — the
    # declarative agent exports the real value (../gitlab-runner.nix).
    # Both fallbacks come from slot-defaults.nix, the file slots.nix's option
    # defaults are built from: if the two lanes ever resolved different slot dirs,
    # the two-guest semaphore would silently stop being shared and a third guest
    # would fail inside Virtualization.framework mid-job. The dir resolves from
    # $HOME at RUNTIME (the packages/tart-vm.nix pattern), never a /Users/<name> literal.
    export TR_SLOTS_DIR="''${TR_SLOTS_DIR:-$HOME/${slotDefaults.stateSubdir}/slots}"
    export TR_SLOTS_MAX="''${TR_SLOTS_MAX:-${toString slotDefaults.max}}"
    # Slot-wait ceiling (tart-slots.sh). This lane is the UNFORGIVING one: the
    # prepare stage runs only AFTER the coordinator has assigned the job, so the
    # wait is billed to that job's own timeout while GitLab believes it is
    # running. Wait ~2 min for a guest that is merely about to free up, then
    # refuse — versus the GitHub controller's 30 min, where a queued job costs
    # nothing (packages/tart-runner.nix).
    export TR_SLOT_WAIT="''${TR_SLOT_WAIT:-120}"
    # shellcheck disable=SC1091
    source ${slotsLib}
  '';

  mkShim =
    stage: body:
    writeShellApplication {
      name = "nix-gitlab-tart-${stage}";
      # `tart` too: gitlab-tart-executor, exec'd from these shims, shells out to a
      # BARE `tart` and inherits this PATH. $TART above covers only the slot code.
      # Without it every job failed in prepare with "tart command not found in
      # PATH" (measured 2026-09-23, once --default-image let prepare get that far).
      runtimeInputs = [
        coreutils
        gnugrep
        findutils
        tart
      ];
      text = body;
    };

  prepare = mkShim "prepare" ''
    ${slotEnvDefaults}
    vm="gitlab-''${CUSTOM_ENV_CI_JOB_ID:?}"
    # FREE-SPACE GUARD, before the slot wait. A job clone grows with every guest
    # write, and a job that names a remote `image:` pulls the whole image. On
    # 2026-12-08 jobs ran the root volume down to ~1 GB and died in prepare with
    # "tart: not enough space"; refusing up front keeps the Mac usable and reports
    # the cause. A SYSTEM failure, as for the slot timeout below.
    min_free_gb="''${TR_MIN_FREE_GB:-50}"
    tart_home="''${TART_HOME:-$HOME/.tart}"
    [ -d "$tart_home" ] || tart_home="$HOME"
    free_kb="$(df -Pk "$tart_home" | { read -r _; read -r _ _ _ avail _; printf '%s' "$avail"; })"
    if [ "$(( free_kb / 1048576 ))" -lt "$min_free_gb" ]; then
      echo "nix-gitlab-tart-prepare: DISK-LOW: $(( free_kb / 1048576 )) GB free on $tart_home, below TR_MIN_FREE_GB=$min_free_gb; refusing $vm as runner_system_failure" >&2
      exit "''${SYSTEM_FAILURE_EXIT_CODE:-1}"
    fi
    echo "nix-gitlab-tart-prepare: waiting for a VM slot ($vm), <=''${TR_SLOT_WAIT}s" >&2
    if ! slot_acquire_vm "$vm"; then
      # FAIL FAST, and as a SYSTEM failure — not a build failure. The
      # custom-executor protocol reserves $SYSTEM_FAILURE_EXIT_CODE (exported
      # by gitlab-runner itself) for "the environment could not host this job",
      # so the failure is attributed to the runner rather than marking the
      # user's pipeline red for a capacity problem that is not theirs.
      # Off-the-shelf mechanism: the runner already models exactly this case.
      #
      # WHAT IT DOES *NOT* DO — an earlier revision of this comment claimed it
      # "returns the job to pending". It does not. gitlab-runner RETRIES the
      # prepare stage a bounded number of times and then FAILS the job as
      # `runner_system_failure`. So this exit converts a silent stall into a
      # visible, correctly-attributed failure — an improvement, but not a free
      # requeue. A consuming project that wants a genuine retry must ask for
      # one: `retry: { when: runner_system_failure }`. TR_SLOT_WAIT is set low
      # for this lane precisely because failing fast and visibly beats blocking
      # (the old behaviour) and burning the job's own timeout while the
      # coordinator believed it was running.
      echo "nix-gitlab-tart-prepare: SLOT-WAIT-TIMEOUT after ''${TR_SLOT_WAIT}s — no VM slot for $vm; failing prepare as runner_system_failure" >&2
      exit "''${SYSTEM_FAILURE_EXIT_CODE:-1}"
    fi
    echo "nix-gitlab-tart-prepare: slot acquired" >&2
    ${exe} prepare "$@"
    # The guest is up (prepare waits for its SSH), and the job's `git clone` runs
    # in the LATER run stage. So this is the point to give the guest its own DNS
    # (packages/guest-dns.nix says why). Bounded, and never fatal: a guest that could not
    # be set keeps DHCP DNS.
    timeout 60 tart exec "$vm" /bin/bash -c "$(cat ${guestDns})" ||
      echo "nix-gitlab-tart-prepare: guest DNS step failed for $vm; guest keeps DHCP DNS" >&2
  '';

  run = mkShim "run" ''
    exec ${exe} run "$@"
  '';

  cleanup = mkShim "cleanup" ''
    ${slotEnvDefaults}
    vm="gitlab-''${CUSTOM_ENV_CI_JOB_ID:?}"
    rc=0
    ${exe} cleanup "$@" || rc=$?
    slot_release_vm "$vm"
    # Leftovers of an ABANDONED pull in Tart's tmp (a pull that died on a full disk
    # left ~5-8 GB per job, 2026-12-08). Conservative: only entries untouched for 2 h,
    # and only while no `tart pull`/`tart clone` runs (the GitHub lane's controller can
    # be mid-pull for hours, and its file keeps a fresh mtime). Never fatal.
    tart_tmp="''${TART_HOME:-$HOME/.tart}/tmp"
    if [ -d "$tart_tmp" ] && ! /usr/bin/pgrep -f -- 'tart (pull|clone) ' >/dev/null 2>&1; then
      find "$tart_tmp" -mindepth 1 -maxdepth 1 -mmin +120 -exec rm -rf -- {} + 2>/dev/null || true
    fi
    exit "$rc"
  '';

  configShim = mkShim "config" ''
    exec ${exe} config "$@"
  '';

  printConfig = writeShellApplication {
    name = "tart-gitlab-print-config";
    text = ''
      cat <<EOF
      # Paste into ~/.gitlab-runner/config.toml under your [[runners]] entry
      # (executor = "custom"). concurrent at top-level may exceed 2 — the slot
      # shims serialize VM starts against the host's two-guest budget.
        executor = "custom"
        [runners.feature_flags]
          FF_RESOLVE_FULL_TLS_CHAIN = false
        [runners.custom]
          config_exec = "${configShim}/bin/nix-gitlab-tart-config"
          prepare_exec = "${prepare}/bin/nix-gitlab-tart-prepare"
          run_exec = "${run}/bin/nix-gitlab-tart-run"
          cleanup_exec = "${cleanup}/bin/nix-gitlab-tart-cleanup"
      EOF
    '';
  };
in
{
  inherit
    executor
    prepare
    run
    cleanup
    configShim
    printConfig
    ;
}

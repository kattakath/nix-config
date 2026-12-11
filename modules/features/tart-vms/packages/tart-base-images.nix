# tart-base-images — the lane-neutral base-image engine every Tart CI lane clones
# from: `setup` (digest-pinned pull -> local base clone, then the host-key pin) and
# `baseImages` (the single owner of pull, pin and GC, run by ../base-images.nix's
# agent and its `tart-base-image-setup-<name>` commands).
#
# Split out of the GitHub lane's engine (tart-runner.nix) when that lane was retired
# on 2026-12-10; the two script bodies and their binary names moved unchanged, so
# the built scripts and their store paths did not move. docs/macvm-readd-runbook.md
# restores the GitHub lane from git history.
#
# Provenance: the fail-closed host-key pin is absorbed from
# a1678991/github-tart-runner (MIT, Copyright (c) 2026 a1678991 — notice
# preserved per license).
{
  lib,
  writeShellApplication,
  writeTextFile,
  shellcheck-minimal,
  coreutils,
  gnugrep,
  openssh,
  sshpass,
  tart,
}:
let
  tartBin = lib.getExe tart;
  writeShellLib = import ./write-shell-lib.nix { inherit writeTextFile shellcheck-minimal; };
  # The host-wide slot semaphore — SHARED with the GitLab executor shims
  # (packages/gitlab-tart.nix); packages/tart-slots.nix is the one protocol.
  slotsLib = import ./tart-slots.nix { inherit writeShellLib; };

  setup = writeShellApplication {
    name = "tart-runner-setup";
    runtimeInputs = [
      coreutils
      gnugrep
      openssh
      sshpass
    ];
    text = ''
      # Idempotent per-image bootstrap, in two independently runnable stages:
      #   image  digest-pinned pull -> local base clone (NO guest boots, so no
      #          VM slot is needed — this is the multi-GB, multi-hour half)
      #   pin    boot a throwaway clone once to pin the shared SSH host key
      #          (all clones of one image share it) — one guest, needs a slot
      #   all    both, in order (the default; what the operator runs by hand)
      # The controller calls the stages separately so it never holds one of
      # Apple's two guest slots during a pull. Env: TR_OCI_IMAGE TR_OCI_DIGEST
      # TR_BASE_IMAGE TR_KNOWN_HOSTS [TR_NAME TR_VM_USER/TR_VM_PASS].
      : "''${TR_OCI_IMAGE:?}" "''${TR_OCI_DIGEST:?}" "''${TR_BASE_IMAGE:?}" "''${TR_KNOWN_HOSTS:?}"
      TART=${tartBin}
      TR_VM_USER="''${TR_VM_USER:-admin}"
      stage="''${1:-all}"
      case "$stage" in image | pin | all) ;; *) echo "usage: tart-runner-setup [image|pin|all]" >&2; exit 2 ;; esac
      case "$TR_OCI_DIGEST" in sha256:*) ;; *) echo "TR_OCI_DIGEST must be sha256:… (digest pin is mandatory)" >&2; exit 2 ;; esac

      # A digest-pinned reference is `repo@sha256:…` with NO tag. Appending the
      # digest to a TAGGED image instead — `…/macos-runner:tahoe@sha256:…`, which
      # is what TR_OCI_IMAGE carries — is rejected by tart's own parser before a
      # byte is fetched:
      #
      #   failed to parse remote name: mismatched input '@' expecting
      #   {<EOF>, '.', '-', '_', DIGIT, LETTER} (character 38)
      #
      # (character 38 is exactly the '@'.) Docker tolerates tag+digest; tart,
      # containerd and the OCI grammar do not. This is why the 2026-09-05 digest
      # bump left the host with no base image and no pin: EVERY pull, manual or
      # automatic, failed instantly at parse. Verified against tart 2.36.0 —
      # the tag-stripped form reaches "pulling manifest" and only then 404s on a
      # deliberately bogus digest.
      #
      # Strip only a tag in the LAST path segment: a registry may carry a port
      # (`registry.example.com:5000/repo`), and `''${ref%:*}` alone would eat it.
      ociRef="$TR_OCI_IMAGE"
      case "''${ociRef##*/}" in *:*) ociRef="''${ociRef%:*}" ;; esac
      pinnedRef="$ociRef@$TR_OCI_DIGEST"

      # FAIL CLOSED on the listing: a `tart list` that errors must read as
      # "unknown", never as "base absent" — that misreading is the one route to
      # a needless ~222 GB re-pull.
      vms=$("$TART" list --quiet) || { echo "tart list failed; refusing to decide whether $TR_BASE_IMAGE exists" >&2; exit 1; }
      if [ "$stage" != pin ] && ! printf '%s\n' "$vms" | grep -qx "$TR_BASE_IMAGE"; then
        echo "pulling $pinnedRef" >&2
        "$TART" pull "$pinnedRef"
        "$TART" clone "$pinnedRef" "$TR_BASE_IMAGE"
      fi

      if [ "$stage" != image ] && [ ! -s "$TR_KNOWN_HOSTS" ]; then
        # Per-instance name so the controller's reaper can clean up a guest
        # stranded by a restart mid-pin without touching a sibling's.
        pin="pin-tmp-''${TR_NAME:-setup}-$$"
        echo "pinning host key via throwaway clone $pin" >&2
        "$TART" clone "$TR_BASE_IMAGE" "$pin"
        "$TART" run --no-graphics "$pin" >/dev/null 2>&1 &
        rp=$!
        # An IP is NOT readiness: `tart ip` reads the host's DHCP leases, and a
        # cirruslabs image reuses its MAC, so a lease left by an earlier guest
        # answers before this one has booted. A single keyscan then wrote an empty
        # pin (the xcode base's first pin, 2026-12-10, failed in 12 s). Retry the
        # IP and the scan together until a real ed25519 key line comes back.
        mkdir -p "$(dirname "$TR_KNOWN_HOSTS")"
        keyline=""; waited=0
        while [ -z "$keyline" ] && [ "$waited" -lt 300 ]; do
          sleep 3; waited=$((waited + 3))
          ip=$("$TART" ip "$pin" 2>/dev/null || true)
          [ -n "$ip" ] || continue
          keyline=$(ssh-keyscan -T 5 -t ed25519 "$ip" 2>/dev/null | grep -E "^$ip ssh-ed25519 [A-Za-z0-9+/=]+$" || true)
        done
        if [ -n "$keyline" ]; then
          printf '%s\n' "$keyline" | sed "s/^$ip/*/" > "$TR_KNOWN_HOSTS"
        fi
        # `tart stop` returns before the guest has actually gone, and `tart
        # delete` REFUSES a running VM — so the old stop-then-delete-then-|| true
        # swallowed the failure and leaked a RUNNING pin guest. That is worse
        # than a stray disk clone: it silently consumes one of Apple's two
        # concurrent macOS guests, which the slot semaphore cannot see (the pin
        # holds no slot marker of its own), so the next lane's boot fails inside
        # Virtualization.framework instead of queueing. Observed 2026-09-06.
        # Wait for the state to actually leave `running` before deleting.
        "$TART" stop "$pin" >/dev/null 2>&1 || true
        kill "$rp" 2>/dev/null || true; wait "$rp" 2>/dev/null || true
        gone=0
        for _ in $(seq 1 30); do
          "$TART" list --quiet 2>/dev/null | grep -qx "$pin" || { gone=1; break; }
          "$TART" delete "$pin" >/dev/null 2>&1 && { gone=1; break; }
          sleep 2
        done
        [ "$gone" = 1 ] || echo "WARNING: pin guest $pin still present — it consumes one of Apple's two guests" >&2
        [ -s "$TR_KNOWN_HOSTS" ] || { echo "host-key pin FAILED" >&2; exit 1; }
      fi
      echo "setup ok: base=$TR_BASE_IMAGE pin=$TR_KNOWN_HOSTS" >&2
    '';
  };

  # THE SINGLE OWNER of every local base image (since 2026-12-10): pull, pin,
  # and delete superseded tr-base-*, their OCI cache entries and stale pins. Run by the capsule's base-images.nix agent,
  # lane-neutral, so the GitLab lane's base survives with zero GitHub lanes.
  # Env: TR_BASE_SPECS (lines `name|oci|digest|base|pin`), TR_LIVE_BASES,
  # TR_SLOTS_DIR, TR_SLOTS_MAX [TR_PULL_TIMEOUT TR_SLOT_WAIT].
  # Exit 0 = every declared base and pin present (and GC ran); 1 = not yet.
  baseImages = writeShellApplication {
    name = "tart-base-images";
    runtimeInputs = [
      coreutils
      gnugrep
      setup
    ];
    text = ''
      set +e
      set -uo pipefail
      : "''${TR_BASE_SPECS:?}" "''${TR_SLOTS_DIR:?}" "''${TR_SLOTS_MAX:?}"
      TART=${tartBin}
      # A first pull of a Cirrus macOS runner image is HUNDREDS of GB:
      # macos-runner:tahoe measured 222 GB on 2026-09-06 (`tart list` Size
      # column) and staged ~138 GB in ~/.tart/tmp. Hours on a home link, so the
      # pull holds NO slot; bounded so a wedged pull cannot hold the agent forever.
      TR_PULL_TIMEOUT="''${TR_PULL_TIMEOUT:-14400}"
      TR_SLOT_WAIT="''${TR_SLOT_WAIT:-1800}"
      log() { echo "[$(date -u +%FT%TZ)] [base-images] $*" >&2; }
      # shellcheck disable=SC1091
      source ${slotsLib}

      # FAIL CLOSED: a failed listing means "unknown", so nothing is pulled
      # and nothing is deleted on this run.
      list_vms() { "$TART" list --quiet; }
      if ! vms=$(list_vms); then log "tart list failed; doing nothing this run"; exit 1; fi

      # A reload mid-pin (activation, logout) strands a RUNNING throwaway pin
      # guest with no slot marker: invisible to _slot_stale, and one of Apple's
      # two guests until deleted. Only this owner's pin-tmp-base-* prefix.
      for vm in $(printf '%s\n' "$vms" | grep '^pin-tmp-base-' || true); do
        log "reaping orphan $vm"
        "$TART" stop "$vm" >/dev/null 2>&1 || true
        "$TART" delete "$vm" >/dev/null 2>&1 || log "WARNING: delete $vm failed"
      done

      ready=1
      while IFS='|' read -r name oci digest base pin; do
        [ -n "$name" ] || continue
        export TR_NAME="base-$name" TR_OCI_IMAGE="$oci" TR_OCI_DIGEST="$digest" \
          TR_BASE_IMAGE="$base" TR_KNOWN_HOSTS="$pin"
        if ! printf '%s\n' "$vms" | grep -qx "$base"; then
          log "$name: base $base absent ($oci@$digest) — pulling; NO slot held"
          timeout "$TR_PULL_TIMEOUT" tart-runner-setup image || log "$name: pull FAILED"
          vms=$(list_vms) || { log "tart list failed after pull"; exit 1; }
        fi
        if printf '%s\n' "$vms" | grep -qx "$base" && [ ! -s "$pin" ]; then
          # The pin boots one throwaway guest, so it takes a slot.
          log "$name: pin $pin absent — re-pinning in a slot"
          if slot_acquire_pid; then
            tart-runner-setup pin || log "$name: re-pin FAILED"
            slot_release
          else
            log "$name: SLOT-WAIT-TIMEOUT after ''${TR_SLOT_WAIT}s — re-pin deferred"
          fi
        fi
        if printf '%s\n' "$vms" | grep -qx "$base" && [ -s "$pin" ]; then
          log "$name: ready ($base, $pin)"
        else
          ready=0
        fi
      done <<< "$TR_BASE_SPECS"

      # GC ORDER IS LOAD-BEARING: only once EVERY declared base and pin exist.
      # Deleting first means a wrong digest strands the host with no base, and
      # reverting costs a multi-hour re-pull.
      [ "$ready" = 1 ] || exit 1
      # Never with an empty live set: that would delete every tr-base-*.
      live=" ''${TR_LIVE_BASES:-} "
      [ -n "''${TR_LIVE_BASES:-}" ] || { log "TR_LIVE_BASES empty; GC refused"; exit 1; }
      for vm in $(printf '%s\n' "$vms" | grep '^tr-base-' || true); do
        case "$live" in *" $vm "*) continue ;; esac
        log "deleting superseded base image $vm"
        "$TART" delete "$vm" >/dev/null 2>&1 || log "WARNING: delete $vm failed"
      done

      # Same gate as above, so these run only once every base is cloned and pinned.
      # 1. The OCI cache entry a pull leaves behind. Measured 2026-12-10: deleting
      #    the xcode entry freed 36 KB, because the base is an APFS clone of it. It
      #    costs no space today, but `du` counts it twice, and it would keep a
      #    superseded image's blocks alive after a bump deletes the base.
      # 2. Host-key pins whose image is no longer declared (base-images.nix
      #    keys each pin by the same 12 hex as its base).
      live_pins=" "
      while IFS='|' read -r name oci digest _base pin; do
        [ -n "$name" ] || continue
        live_pins="$live_pins$pin "
        ref="$oci"
        case "''${ref##*/}" in *:*) ref="''${ref%:*}" ;; esac
        if printf '%s\n' "$vms" | grep -qxF "$ref@$digest"; then
          log "$name: dropping OCI cache entry $ref@$digest (base is a clone of it)"
          "$TART" delete "$ref@$digest" >/dev/null 2>&1 || log "WARNING: delete $ref@$digest failed"
        fi
      done <<< "$TR_BASE_SPECS"
      pin_dir=$(dirname "$(printf '%s\n' "$TR_BASE_SPECS" | head -n1 | cut -d'|' -f5)")
      for p in "$pin_dir"/*.known_hosts; do
        [ -e "$p" ] || continue
        case "$live_pins" in *" $p "*) continue ;; esac
        log "deleting stale pin $p (its image is no longer declared)"
        rm -f -- "$p" || log "WARNING: rm $p failed"
      done
      exit 0
    '';
  };
in
{
  inherit setup baseImages;
}

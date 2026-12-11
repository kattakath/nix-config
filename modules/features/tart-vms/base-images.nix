# local.tart.baseImages.<name> — the LANE-NEUTRAL local base VMs every Tart CI lane
# clones. Image {oci, digest} in; a content-keyed local base name and host-key pin
# path out (`baseImageNames`, `baseImagePins`, both read-only and derived).
#
# ONE OWNER for download, pin and deletion of superseded `tr-base-*`: the
# `tart-base-images` agent below (packages/tart-base-images.nix's `baseImages`).
# Until 2026-12-10 that job lived inside the GitHub controller, so the GitLab lane's
# base had an owner only while a GitHub lane was enabled. The GitLab lane imports
# this file; the GitHub lane was retired the same day (docs/macvm-readd-runbook.md).
#
# NEVER hand a lane the OCI ref instead of the local name: with Tart's OCI cache
# empty every job re-pulled the whole image (~222 GB for macos-runner:tahoe), which
# filled the disk on 2026-12-08. A clone of the local base is APFS copy-on-write
# (measured 0 s, 44 KB).
#
# The name formula is byte-identical to the GitHub controller's former `imageKey`
# (sha256 of "oci@digest", first 12 hex), so moving ownership renamed nothing: the
# live base and its pin stay where they are, with no re-pull and no re-pin.
#
# upstream-first: grepped pinned nix-darwin modules/ for `-w tart` — 0 hits; Tart
# has no nix-darwin or home-manager module → custom.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.tart;
  engine = pkgs.callPackage ./packages/tart-base-images.nix { };

  imageKey = img: lib.substring 0 12 (builtins.hashString "sha256" "${img.oci}@${img.digest}");
  baseNameOf = img: "tr-base-${imageKey img}";
  pinPathOf = img: "${cfg.runnerStateDir}/pins/${imageKey img}.known_hosts";

  specs = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: img:
      lib.concatStringsSep "|" [
        name
        img.oci
        img.digest
        (baseNameOf img)
        (pinPathOf img)
      ]
    ) cfg.baseImages
  );
  # Every base still wanted on this host; the owner deletes any other tr-base-*.
  liveBases = lib.concatStringsSep " " (
    lib.unique (lib.mapAttrsToList (_: baseNameOf) cfg.baseImages)
  );

  env = {
    TR_BASE_SPECS = specs;
    TR_LIVE_BASES = liveBases;
    TR_SLOTS_DIR = "${cfg.runnerStateDir}/slots";
    TR_SLOTS_MAX = toString cfg.runnerSlots;
  };
  envExports = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") env
  );
in
{
  imports = [ ./slots.nix ];

  options.local.tart = {
    baseImages = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            oci = lib.mkOption {
              type = lib.types.str;
              example = "ghcr.io/cirruslabs/macos-tahoe-xcode:27.2";
            };
            digest = lib.mkOption {
              type = lib.types.strMatching "sha256:[0-9a-f]{64}";
              description = "Mandatory digest pin — moving tags are refused.";
            };
          };
        }
      );
      default = { };
      description = "Tart base images to keep locally, by a name the lanes reference.";
    };
    baseImageNames = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      default = lib.mapAttrs (_: baseNameOf) cfg.baseImages;
      defaultText = lib.literalExpression ''{ <name> = "tr-base-<12 hex of sha256(oci@digest)>"; }'';
      description = "Local Tart base VM name per declared image (derived; clone it, never delete it by hand).";
    };
    baseImagePins = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      internal = true;
      default = lib.mapAttrs (_: pinPathOf) cfg.baseImages;
      description = "SSH host-key pin path per declared image (derived).";
    };
  };

  config = lib.mkIf (cfg.baseImages != { }) {
    # Same registration and state-dir mkdir as the GitLab lane; ./gitlab-runner.nix says why.
    system.requiresPrimaryUser = [ "local.tart.baseImages" ];
    system.activationScripts.preActivation.text = lib.mkAfter ''
      sudo --user=${config.system.primaryUser} -- /bin/mkdir -p ${lib.escapeShellArg cfg.runnerStateDir}
    '';

    # Home Manager's self-healing lane, Label pinned to the `org.nixos.<attr>`
    # formula the lanes use (./gitlab-runner.nix explains both choices). Not
    # KeepAlive: one pass per load and per hour. launchd never starts a second
    # copy of a job that is still running, so a multi-hour pull cannot overlap.
    home-manager.users.${config.system.primaryUser}.launchd.agents.tart-base-images = {
      enable = true;
      waitForNixStore = false;
      launcher = {
        name = "nix-tart-base-images";
        shell = pkgs.runtimeShell;
      };
      config = {
        Label = "org.nixos.tart-base-images";
        ProgramArguments = [
          "${
            pkgs.writeShellApplication {
              name = "tart-base-images-run";
              text = ''
                ${envExports}
                exec ${lib.getExe' engine.baseImages "tart-base-images"}
              '';
            }
          }/bin/tart-base-images-run"
        ];
        RunAtLoad = true;
        StartInterval = 3600;
        ProcessType = "Background";
        StandardOutPath = "${cfg.runnerStateDir}/base-images.log";
        StandardErrorPath = "${cfg.runnerStateDir}/base-images.log";
      };
    };

    # tart-base-image-setup-<name> [image|pin|all]: pre-warm a digest bump by hand.
    environment.systemPackages = lib.mapAttrsToList (
      name: img:
      pkgs.writeShellApplication {
        name = "tart-base-image-setup-${name}";
        text = ''
          export TR_NAME=${lib.escapeShellArg "base-${name}"}
          export TR_OCI_IMAGE=${lib.escapeShellArg img.oci}
          export TR_OCI_DIGEST=${lib.escapeShellArg img.digest}
          export TR_BASE_IMAGE=${lib.escapeShellArg (baseNameOf img)}
          export TR_KNOWN_HOSTS=${lib.escapeShellArg (pinPathOf img)}
          exec ${lib.getExe' engine.setup "tart-runner-setup"} "$@"
        '';
      }
    ) cfg.baseImages;
  };
}

# THE PACKAGE GRAPH, ONCE.
#
# This capsule's `flake-module.nix` and its `module.nix` both need every package
# here, wired to each other in exactly one way. When each spelled the graph out,
# `defaultModel = cfg.visionModel` existed on the module side alone, so the two
# `media-describe` drvs quietly differed: a copy of a graph is a place for an option
# to go missing. It sits at the capsule ROOT because a capsule may not use a `../`
# path literal at all (ast-grep/rules/capsule-must-not-reach-out.yml).
#
# Siblings are threaded in explicitly rather than re-instantiated: callPackage's
# defaults would otherwise build a SECOND media-fix-extension for media-fix and a
# third for media-describe, and the three could drift.
{
  pkgs,
  # Both default to the underlying package's own default, so a caller that
  # cares about neither passes neither and gets exactly what it got before.
  defaultModel ? null,
  defaultHost ? null,
}:
let
  inherit (pkgs) callPackage lib;
  # `lib.optionalAttrs` rather than always passing: `callPackage x { foo = null; }`
  # OVERRIDES the argument's own default with null, it does not fall back to it.
  describeArgs =
    lib.optionalAttrs (defaultModel != null) { inherit defaultModel; }
    // lib.optionalAttrs (defaultHost != null) { inherit defaultHost; };

  media-fix-extension = callPackage ./packages/media-fix-extension.nix { };
  media-transcode = callPackage ./packages/media-transcode.nix { };
  media-extract-audio = callPackage ./packages/media-extract-audio.nix { };
  media-gif = callPackage ./packages/media-gif.nix { };
  media-fix = callPackage ./packages/media-fix.nix { inherit media-fix-extension media-transcode; };
  media-describe = callPackage ./packages/media-describe.nix (
    { inherit media-fix-extension; } // describeArgs
  );
  # media-queue takes the two CLIs its worker dispatches to, NOT the
  # media-toolkit bundle — that bundle contains `media`, and `media` has a
  # `queue` verb, so the bundle would close an eval cycle.
  media-queue = callPackage ./packages/media-queue.nix { inherit media-fix media-describe; };
  media = callPackage ./packages/media.nix {
    inherit
      media-fix
      media-extract-audio
      media-describe
      media-queue
      ;
  };
  media-toolkit = callPackage ./packages/media-toolkit.nix {
    inherit
      media-transcode
      media-extract-audio
      media-gif
      media-fix-extension
      media-fix
      media-describe
      media
      ;
  };
in
{
  inherit
    media-fix-extension
    media-transcode
    media-extract-audio
    media-gif
    media-fix
    media-describe
    media-queue
    media
    media-toolkit
    ;
  media-quick-actions = callPackage ./packages/media-quick-actions.nix {
    inherit media-toolkit media-queue;
  };
  # Deliberately NOT in media-toolkit — see the two membership questions in
  # packages/media-toolkit.nix. Opt-in in the module: obs-fb-setup is inert
  # until you put FB_PERSISTENT_STREAM_KEY in the login Keychain.
  obs-fb-setup = callPackage ./packages/obs-fb-setup.nix { };
}

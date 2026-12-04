# media-toolkit — the fleet's local media-file CLIs, as one installable unit.
#
#   media <verb> ...                       the dispatcher; its verbs: media.nix `usage()`
#   media-describe <file-or-dir>...        write what an image IS into the image
#                                          (XMP description + keywords + rating)
#   media-fix <--video|--image> <path>...  repair a media file by CLASS, deciding
#                                          which of the below it actually needs
#   media-fix-extension <file-or-dir>...   rename a file whose extension lies
#                                          about its content
#   media-transcode <file>...              re-encode editor-hostile video
#   media-extract-audio [--mp3|…] <file>…  pull out the audio track
#   media-gif [--budget 1M] <video>        looping GIF that fits a byte budget
#
# NAMING: one domain prefix, verb first, flat — `media` is the bare dispatcher (as git,
# nix, docker) and everything else is `media-<verb>`, matching the fleet's other CLI sets.
# Renamed 2026-09-05 from three clashing schemes (fix-*, bare nouns, media-queue-*), with
# no aliases: fix-google-video → media-transcode (it re-encodes ANY editor-hostile codec,
# nothing Google-specific) and photo-describe → media-describe (it handles screenshots too).
#
# A symlinkJoin, not one dispatching binary: each CLI stays its own shellchecked
# derivation, and `home.packages` carries one entry that cannot drift as CLIs are added
# (media-extract-audio once shipped as a flake package but was missing from PATH).
#
# TWO DIFFERENT MEMBERSHIP QUESTIONS — conflating them is the mistake this comment prevents:
#   1. What ships in THIS CAPSULE? Media work added or stripped as one unit, behind one
#      `local.mediaCli.enable`. Generous.
#   2. What goes in THIS BUNDLE? Only a CLI that ACTS ON A MEDIA FILE the operator selected.
#      Strict, because `media-toolkit` is the Finder Services' PATH, so every member
#      becomes their runtime dependency.
# `obs-fb-setup` is YES to (1), NO to (2): it configures OBS and reads a Keychain secret,
# never a media file, so it stays out of this bundle (no Keychain read on the Services' PATH).
# Edge cases that DO belong: media-fix-extension (renames only, but repairs the selected
# file); media-fix (transforms nothing, but is the dispatcher the Services call — split
# from its members, the two drift); media-describe (rewrites only metadata, soft-depends
# on Ollama). The Ollama dependency is why describing stays a separate verb and not part
# of media-fix --image: a repair must finish offline and in bounded time.
{
  symlinkJoin,
  callPackage,
  media-transcode ? callPackage ./media-transcode.nix { },
  media-extract-audio ? callPackage ./media-extract-audio.nix { },
  media-gif ? callPackage ./media-gif.nix { },
  media-fix-extension ? callPackage ./media-fix-extension.nix { },
  media-fix ? callPackage ./media-fix.nix { },
  media-describe ? callPackage ./media-describe.nix { },
  media ? callPackage ./media.nix { },
}:
symlinkJoin {
  name = "media-toolkit";
  paths = [
    media-transcode
    media-extract-audio
    media-gif
    media-fix-extension
    media-fix
    media-describe
    media
  ];
  meta = {
    description = "Local media-file CLIs: media-transcode (re-encode editor-hostile video), media-extract-audio (pull out the audio track), media-gif (looping GIF from a short video, to a byte budget), media-fix-extension (rename files whose extension lies about their content), media-fix (repair a media file by class) and media-describe (write an image's description/keywords into its own XMP)";
    # `media`, not the first member alphabetically. The bundle's entry point is
    # the dispatcher — that is what `nix run` on this package should give you.
    mainProgram = "media";
  };
}

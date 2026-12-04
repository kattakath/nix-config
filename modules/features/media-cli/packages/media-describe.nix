# media-describe — make a photo describe ITSELF, so you can find it later.
#
#   media-describe [--dry-run] [--overwrite] [--no-caption]
#                  [--model NAME] [--min-score N] <file-or-dir>...
#
# Choosing which shot to post is a RETRIEVAL problem; this writes what the image is
# INTO the image, so Spotlight, Finder, Lightroom and Bridge can answer it with no database.
#
# THE DURABILITY RULE, the whole design: words go in the FILE, vectors in an INDEX. A
# caption survives model upgrades and moves; an embedding does not. `rclip` keeps its own
# rebuildable index of the PIXELS (not these captions). Nothing here writes a vector into a photo.
#
# Tags written:
#   XMP:Description   the sentence. VERIFIED: Spotlight indexes it as kMDItemDescription.
#   XMP:Subject       the labels; verified to land in kMDItemKeywords.
#   XMP:Rating        from the aesthetics score, for Lightroom/Bridge. NOT indexed by
#                     Spotlight (kMDItemStarRating stays null — measured).
#   IPTC:Keywords     the legacy IIM twin of dc:subject, for older tools.
#
# DELIBERATELY NOT WRITTEN: XMP-iptcCore:AltTextAccessibility. IPTC 2025.1 says alt text
# "should not be confused with" Description, and the HTML Standard (§4.8.4.4.14) tells
# generators to write NO alt text rather than a phony one; this tool sees pixels, not
# context. If these photos are published, their alt text wants a human. (For whoever adds
# it back: the family is `iptcCore`, NOT `iptcExt` — an `-XMP-iptcExt:` write silently fails.)
#
# THE WALK IS NOT REIMPLEMENTED: stage one is `media-fix-extension --only image --print0`,
# which brings the package refusal, the dataless-iCloud / in-flight / AppleDouble guards, and
# the lying-extension rename (`auge` and `exiftool` dispatch on the extension).
#
# THREE TARGETED `auge` CALLS, NEVER `--all`. Measured (auge 1.9.0, one 18 MP JPEG):
# --classify 0.07s, --aesthetics 0.12s, --face-quality 0.14s; --all 10.4s AND its stdout is
# not parseable JSON (Vision framework noise). Combining flags does NOT work either: `auge
# --classify --aesthetics` silently reports only the LAST mode.
#
# `is_utility` (screenshot/receipt/document) gets labels but never a caption: the VLM call is
# three orders of magnitude dearer than Vision, and a caption of a screenshot is worthless.
#
# THE CAPTION GOES THROUGH OLLAMA'S HTTP API, NOT `ollama run`: the CLI parses image paths
# out of the prompt string and breaks on spaces. Ollama is a soft dependency: without it the
# run still writes labels and rating, and says so.
#
# `temperature: 0` AND A FIXED SEED ARE LOAD-BEARING: at default sampling the same photo got
# a different caption on each of two runs (measured), so an index built from captions could
# never be rebuilt identically. The prompt asks for NOUNS, not mood: measured on three photos,
# noun-first recovered a camera, a wristwatch and a dispenser that mood-first dropped.
#
# HEIC is converted to a TEMPORARY JPEG for the caption step only; the original is only read.
# Idempotent: a file with an XMP:Description is skipped; `--overwrite` forces a re-describe.
#
# Output grammar (`done:` / `skip:` / `OK:` / `error:`, file in single quotes) is a CONTRACT
# shared with the other media CLIs (see media-fix-extension.nix): media-queue's worker counts
# `done:` lines, so invented vocabulary is reported as having done nothing.
#
# `-overwrite_original_in_place -P` is deliberate: plain `-overwrite_original` renames a new
# file over the original, dropping xattrs (Finder tags, kMDItemWhereFroms) and stamping a fresh
# mtime on every photo. No `_original` copies are left; only metadata segments are rewritten.
#
# `-P` MAKES MTIME A LIVENESS TRAP (incident 2026-09-05): a successful write never bumps mtime,
# so `ls -lt` / `find -newermt` read as "hung" on a healthy batch. Real probes:
#   exiftool -q -q -m -if '$XMP:Description' -p '1' "<folder>" | wc -l   # described so far
#   pgrep -afl curl | grep 11434                                          # model call in flight
# Story: docs/photo-system.md § Is a describe job actually running?
{
  lib,
  writeShellApplication,
  callPackage,
  auge,
  exiftool,
  jq,
  curl,
  coreutils,
  media-fix-extension ? callPackage ./media-fix-extension.nix { },
  # The caption model, as a BUILD-TIME override rather than an env var. It has
  # to be one or the other and it cannot be both: `--model` already owns the
  # per-run axis, and a third source of truth (env) between the Nix default and
  # the flag is exactly how "which model actually ran?" stops being answerable
  # from the derivation. A fork or the home-manager option sets this; an
  # operator uses --model.
  defaultModel ? "huihui_ai/qwen3-vl-abliterated:8b-instruct",
  # The Ollama endpoint, build-time for the SAME reason as defaultModel above —
  # and here it is not a style choice, it is the only delivery that works.
  # `OLLAMA_HOST` reaches an interactive shell through
  # `home.sessionVariables`; it does NOT reach the launchd queue worker, which
  # inherits no shell profile and whose plist carries no `EnvironmentVariables`.
  # So an env-only host silently applied to `media-describe` typed at a prompt
  # and NOT to the same tool driven by a Finder right-click — and because
  # Ollama is a soft dependency, the worker did not fail, it wrote labels with
  # no caption and reported "no ollama at ...". Baking the default in makes the
  # two paths agree by construction. `OLLAMA_HOST` still wins where it is set,
  # for the one-off.
  defaultHost ? "http://127.0.0.1:11434",
}:
writeShellApplication {
  name = "media-describe";
  runtimeInputs = [
    media-fix-extension
    auge
    exiftool
    jq
    curl
    coreutils
  ];
  text = ''
    prog=media-describe
    usage="usage: $prog [--dry-run] [--overwrite] [--no-caption] [--model NAME] [--min-score N] <file-or-directory>..."
    die() { echo "$prog: error: $*" >&2; exit 1; }
    info() { echo "$prog: $*" >&2; }

    dry=0
    overwrite=0
    caption=1
    # Qwen3-VL, abliterated. Same base as the stock `qwen3-vl:4b-instruct` this
    # replaced — chosen on PhotoPrism's 12-model captioning benchmark (best label
    # coverage at its size, and no animal-misidentification bug) — but with the
    # refusal behaviour removed.
    #
    # WHY THAT MATTERS FOR A PERSONAL LIBRARY: a safety-tuned captioner does not
    # refuse loudly on an ordinary private photo, it hedges — it generalises, omits
    # what it is unsure it should mention, and still returns a confident-looking
    # sentence. Measured here: the stock model captioned a dim bedroom photo as
    # "both bare-chested" when only one person is, which is the shape that failure
    # takes. Since every consumer of this metadata is the operator searching their
    # OWN photos, a hedge is pure loss — it makes the picture harder to find and
    # gives no one any protection.
    #
    # Override per run with --model; nothing here is load-bearing beyond the
    # default, and the caption step degrades to labels-only if the model is absent.
    model=${lib.escapeShellArg defaultModel}

    # Long-edge cap for the image handed to the vision model. See the
    # measurements at the downscale step for why 1024 and not 4000 or 256.
    CAPTION_MAX_PX=1024
    # EMPTY means "no gate", NOT zero. Apple's aesthetics score is NOT 0-1: it
    # goes NEGATIVE on poor images (measured -0.14 on a dark indoor snapshot).
    # A default of 0 therefore silently gated captioning off for exactly the
    # photos that most need a description to be findable — they got labels and
    # no sentence, with nothing in the output saying why.
    min_score=""
    # Assigned to its own variable first, NOT inlined as
    # `''${OLLAMA_HOST:-${"\${lib.escapeShellArg defaultHost}"}}`: escapeShellArg
    # emits single quotes, and inside a double-quoted `''${var:-word}` those
    # quotes are literal — the fallback host would arrive as `'http://...'`,
    # quotes and all, and every curl would fail on a URL nobody can see is wrong.
    default_host=${lib.escapeShellArg defaultHost}
    host="''${OLLAMA_HOST:-$default_host}"
    # Bare host:port is a legal OLLAMA_HOST; curl needs a scheme.
    case "$host" in http://*|https://*) ;; *) host="http://$host" ;; esac

    while [ $# -gt 0 ]; do
      case "$1" in
        --dry-run)    dry=1; shift ;;
        --overwrite)  overwrite=1; shift ;;
        --no-caption) caption=0; shift ;;
        --model)      model="''${2:-}"; [ -n "$model" ] || die "--model needs a name"; shift 2 ;;
        --min-score)  min_score="''${2:-}"; [ -n "$min_score" ] || die "--min-score needs a number"; shift 2 ;;
        --help|-h)
          echo "$usage" >&2
          echo "  writes XMP:Description + XMP:Subject + XMP:Rating into each image" >&2
          echo "  --no-caption   labels and rating only; never calls the vision model" >&2
          echo "  --min-score N  only caption photos whose aesthetics score is >= N (can be negative)" >&2
          echo "  --overwrite    re-describe files that already have a description" >&2
          echo "  directories are walked recursively" >&2
          exit 0 ;;
        --) shift; break ;;
        -*) die "unknown option: $1" ;;
        *)  break ;;
      esac
    done

    [ $# -ge 1 ] || die "$usage"

    # Stage one: the walk, the package/dataless/in-flight/AppleDouble guards and
    # the extension repair all belong to media-fix-extension. Its stdout is the
    # surviving file list (NUL-separated), its log goes to stderr.
    list=$(mktemp)
    tmpdir=$(mktemp -d)
    trap 'rm -rf "$list" "$tmpdir"' EXIT
    rc=0
    # --dry-run MUST be forwarded. Stage one RENAMES files whose extension lies
    # about their content, so without this the one command meant to preview
    # changes was itself mutating the tree. media-fix-extension's own --dry-run still
    # emits the paths on --print0, so the rest of this run previews normally.
    stage1_flags=()
    [ "$dry" -eq 1 ] && stage1_flags+=(--dry-run)
    media-fix-extension --only image --print0 ''${stage1_flags[@]+"''${stage1_flags[@]}"} "$@" \
      > "$list" 2> "$tmpdir/stage1.err" || rc=$?
    # Stage one's `OK:` lines say "nothing was wrong with the extension", which is
    # the normal case here and is never a reason for anything this CLI reports.
    # They must not reach the caller: media-queue lifts the FIRST skip:/OK: line
    # as the reason a batch changed nothing, so passing them through made a
    # right-click on an already-described photo announce "extension already
    # matches (image/jpeg)" instead of "already described". `done:`/`skip:`/
    # `error:` still pass — those are real outcomes the operator should see.
    grep -v ': OK: ' "$tmpdir/stage1.err" >&2 || true

    files=()
    while IFS= read -r -d "" f; do
      files+=("$f")
    done < "$list"

    if [ ''${#files[@]} -eq 0 ]; then
      # "readable" not "no image files": stage one also drops files it cannot
      # safely touch — a dataless iCloud placeholder, an in-flight download, a
      # macOS package, or a directory exiftool has no write access to. Reporting
      # those as "no image files" claimed the folder was empty when it was not.
      info "OK: 'selection' — no readable image files to look at"
      exit "$rc"
    fi

    # One reachability probe for the whole run, not one per file.
    ollama_up=0
    # WHY a caption is missing, carried into the per-file skip: line. A partial
    # result must say what was missing, or a whole batch run against a stopped
    # Ollama is indistinguishable from a complete one.
    vlm_gap="captions disabled"
    if [ "$caption" -eq 1 ]; then
      if curl -fsS -m 3 "$host/api/tags" -o "$tmpdir/tags.json" 2>/dev/null; then
        # `:latest` is IMPLICIT everywhere except here. Ollama registers an
        # untagged pull as `name:latest` and its /api/generate resolves a bare
        # name back to it, so a bare `--model foo` runs fine — but an exact
        # string match against /api/tags does not, and this check then reported a
        # present model as "not pulled" and silently downgraded every photo to
        # labels-only. Match the bare name OR its :latest form.
        if jq -e --arg m "$model" \
          '.models[]?.name | select(. == $m or . == ($m + ":latest"))' \
          "$tmpdir/tags.json" >/dev/null 2>&1; then
          ollama_up=1
        else
          vlm_gap="model '$model' not pulled"
          info "note: model '$model' is not pulled — writing labels only (ollama pull $model)"
        fi
      else
        vlm_gap="no ollama at $host"
        info "note: no ollama at $host — writing labels only"
      fi
    fi

    # EXIF:UserComment, NOT XMP:Identifier. Measured which fields survive an
    # edit by cropping a described file with `sips`: Description, Source,
    # photoshop:Instructions, IPTC:SpecialInstructions and UserComment all
    # survived — `XMP:Identifier` and `XMP:Label` were the only two DROPPED. The
    # stamp has to outlive the edit it exists to detect, so Identifier was
    # exactly the wrong choice. UserComment is the least semantically loaded of
    # the survivors; the prefix keeps it identifiable and stops this from ever
    # claiming a comment the operator wrote.
    stampPrefix="media-describe:pixhash="

    described=0
    skipped=0

    for f in "''${files[@]}"; do
      if [ "$overwrite" -eq 0 ]; then
        # Read the description AND the pixel hash in ONE call, as JSON. `-s3`
        # would omit an empty tag entirely, so two values could not be told
        # apart when one is missing; jq keys them by name instead.
        meta=$(exiftool -json -XMP:Description -EXIF:UserComment "$f" 2>/dev/null || true)
        existing=$(printf '%s' "$meta" | jq -r '.[0].Description // ""' 2>/dev/null || true)
        stamped=$(printf '%s' "$meta" | jq -r '.[0].UserComment // ""' 2>/dev/null || true)
        # The stamp carries the pixel hash AND the labels this tool last wrote:
        #   media-describe:pixhash=<md5>;labels=a,b,c
        # The label list is what makes a re-describe able to remove ITS OWN stale
        # keywords without touching the operator's. Keywords are append-only by
        # design (clearing them was destroying hand-authored ones), so nothing
        # else can retract a label that is no longer true — measured: a photo
        # cropped until no person remained kept `people, adult, eyeglasses` while
        # its regenerated caption said "zero people".
        prior_labels=""
        case "$stamped" in
          "$stampPrefix"*)
            stamped=''${stamped#"$stampPrefix"}
            case "$stamped" in
              *";labels="*)
                prior_labels=''${stamped#*";labels="}
                stamped=''${stamped%%";labels="*}
                ;;
            esac
            ;;
          *) stamped="" ;;
        esac
        if [ -n "$existing" ]; then
          # A DESCRIPTION IS NOT PROOF IT IS STILL TRUE. Skipping on its mere
          # presence meant an image edited after being described kept a caption
          # of content that no longer existed — measured: a photo captioned "A
          # man in a striped shirt stands before Tower Bridge" was cropped until
          # no person remained, and the re-run said "already described" while the
          # correct caption was "Tower Bridge spans a river; zero people
          # visible". Editors preserve XMP on save, so that is the DEFAULT
          # outcome of editing a described photo, not an edge case.
          #
          # ImageDataHash hashes the PIXELS only — writing metadata does not
          # change it (verified when proving these writes are lossless), so it is
          # exactly the signal for "has the picture itself changed". It costs
          # ~8ms against a 16s caption.
          #
          # An unstamped file was described before this existed: stamp it and
          # trust the caption rather than re-running the model on the whole
          # library the first time this ships.
          current=$(exiftool -api requesthash=md5 -s3 -ImageDataHash "$f" 2>/dev/null || true)
          if [ -z "$stamped" ] && [ -n "$current" ]; then
            # Report what actually happened. This used to `|| true` and then
            # announce the stamp unconditionally, so a file that cannot take an
            # EXIF write was told it had been stamped, every run, forever.
            if exiftool -m -overwrite_original_in_place -P -q -q \
                 "-EXIF:UserComment=$stampPrefix$current;labels=" "$f" 2>/dev/null; then
              info "OK: '$f' — already described (stamped for future edit detection)"
            else
              info "OK: '$f' — already described (edit-detection stamp is not writable)"
            fi
            skipped=$((skipped + 1))
            continue
          fi
          if [ -z "$current" ] || [ "$stamped" = "$current" ]; then
            skipped=$((skipped + 1))
            info "OK: '$f' — already described"
            continue
          fi
          info "re-describing '$f' — the image changed since it was described"
          # Retract exactly the labels WE wrote last time, before the new ones go
          # on. Anything the operator added is absent from this list and survives.
          if [ -n "$prior_labels" ]; then
            retract=()
            IFS=',' read -r -a old_labels <<< "$prior_labels"
            for ol in ''${old_labels[@]+"''${old_labels[@]}"}; do
              [ -n "$ol" ] || continue
              retract+=("-XMP:Subject-=$ol" "-IPTC:Keywords-=$ol")
            done
            [ ''${#retract[@]} -gt 0 ] && exiftool -m -overwrite_original_in_place -P -q -q \
              "''${retract[@]}" "$f" 2>/dev/null || true
          fi
        fi
      fi

      # --- Apple Vision: labels + aesthetics, on-device, no network ---
      labels=()
      vision_ok=0
      if auge --classify --top 12 --min-confidence 0.3 --json --compact "$f" > "$tmpdir/cls.json" 2>/dev/null; then
        vision_ok=1
        while IFS= read -r l; do
          [ -n "$l" ] && labels+=("$l")
        done < <(jq -r '.results.classifications[]?.label // empty' "$tmpdir/cls.json" 2>/dev/null || true)
      fi

      score=""
      utility=false
      if auge --aesthetics --json --compact "$f" > "$tmpdir/aes.json" 2>/dev/null; then
        vision_ok=1
        score=$(jq -r '.results.aesthetics.overall // empty' "$tmpdir/aes.json" 2>/dev/null || true)
        utility=$(jq -r '.results.aesthetics.is_utility // false' "$tmpdir/aes.json" 2>/dev/null || echo false)
      fi

      # A format Vision cannot read at all (WebP, PSD, ICO — none of which auge
      # handles) used to fall straight through to the exiftool call below with
      # NOTHING to add. The arg vector was then pure DELETION: it cleared the
      # file's keywords and wrote nothing back, and still reported `done:`.
      # Refuse the file instead. This must come BEFORE the arg vector is built,
      # not inside it, because the destructive part is the clear, not the write.
      if [ "$vision_ok" -eq 0 ]; then
        skipped=$((skipped + 1))
        info "skip: '$f' — no readable image data (unsupported format?)"
        continue
      fi

      # Apple's aesthetics score onto XMP's 0-5 stars, for Lightroom/Bridge.
      rating=""
      [ -n "$score" ] && rating=$(awk -v s="$score" 'BEGIN{ r=int(s*5+0.5); if(r>5)r=5; if(r<0)r=0; print r }')

      # --- the caption: skipped for screenshots, and for anything below the gate ---
      sentence=""
      caption_gap="$vlm_gap"
      want_caption=0
      if [ "$ollama_up" -eq 1 ] && [ "$utility" = "true" ]; then
        caption_gap="screenshot/document, not a photograph"
      fi
      if [ "$ollama_up" -eq 1 ] && [ "$utility" != "true" ]; then
        if [ -z "$score" ] || [ -z "$min_score" ] || awk -v s="$score" -v m="$min_score" 'BEGIN{ exit !(s >= m) }'; then
          want_caption=1
        else
          caption_gap="aesthetics $score below --min-score $min_score"
        fi
      fi

      if [ "$want_caption" -eq 1 ]; then
        caption_gap="the vision model returned nothing"
        shot="$f"
        # Case-folded: `.Heic` is rare from macOS but a `case` listing only the
        # two common spellings silently skipped the JPEG conversion, and the
        # model then rejected the file — a permanent, silent caption loss.
        case "$(printf '%s' "''${f##*.}" | tr '[:upper:]' '[:lower:]')" in
          heic|heif)
            shot="$tmpdir/shot.jpg"
            /usr/bin/sips -s format jpeg "$f" --out "$shot" >/dev/null 2>&1 || shot="$f" ;;
        esac

        # DOWNSCALE FOR THE MODEL. Qwen3-VL resizes to its own patch budget
        # anyway, so the megapixels past that budget are encoded, transferred
        # and thrown away. Measured on this Mac, one 4000x3000 JPEG, same model,
        # temperature 0 and seed 42, alternating runs to control for warm state:
        #
        #   4000px  21s   "...holds a smartphone in a tiled room with teal and
        #                  gray tiles"
        #   1024px  11s   "...holds a smartphone AND EARPHONES against a tiled
        #                  wall with gray and teal accents"
        #
        # Half the time, and the smaller input named a detail the full-resolution
        # one missed — the model is not seeing more at 4000px, it is picking
        # different salient objects. Content held steady down to 256px; 128px is
        # where it broke, turning a tiled room into "an office with white walls".
        # 1024 is the cap because it was both the fastest measured and the run
        # that caught the extra detail.
        #
        # ONLY EVER SHRINKS. `sips -Z` UPSCALES a smaller source — measured, a
        # 256px image came back 1024px — which would inflate every WhatsApp
        # thumbnail and screenshot in a Takeout dump into a bigger payload
        # carrying no more information. Hence the dimension check rather than an
        # unconditional call.
        #
        # The original is never touched: this writes a throwaway into $tmpdir,
        # and only the caption step ever sees it. OCR and face work are NOT
        # routed through here, because those genuinely need the pixels.
        long=$(/usr/bin/sips -g pixelWidth -g pixelHeight "$shot" 2>/dev/null \
               | awk '/pixel(Width|Height)/ { if ($2 > m) m = $2 } END { print m + 0 }')
        if [ "''${long:-0}" -gt "$CAPTION_MAX_PX" ]; then
          small="$tmpdir/shot-''${CAPTION_MAX_PX}.jpg"
          if /usr/bin/sips -s format jpeg -Z "$CAPTION_MAX_PX" "$shot" --out "$small" >/dev/null 2>&1; then
            shot="$small"
          fi
        fi
        if base64 < "$shot" | tr -d '\n' > "$tmpdir/b64" 2>/dev/null; then
          # ONE ASK, TWO PROMPTS, AND A BOUND. All three are measured, and none
          # of the obvious one-line fixes work — recorded here because each was
          # tried against this exact model and image before landing on this.
          #
          # THE MODEL THINKS, AND ollama RETURNS THAT SEPARATELY. Qwen3-VL emits
          # `.thinking` alongside `.response`; only `.response` is a caption.
          # On 12 of 461 photos in one folder the detailed prompt below sent it
          # into deliberation it never finished, so `.response` stayed EMPTY
          # while `.thinking` filled — and the run paid the full curl timeout,
          # 180s each, ~36 minutes a batch, to learn nothing.
          #
          # THINKING EXPANDS TO FILL ANY BUDGET. Measured on one such photo,
          # same prompt, same image, `.response` empty at every step:
          #     num_predict  120 ->  6s, thinking  459 chars, done=length
          #                  384 -> 33s, thinking 1281 chars, done=length
          #                  768 -> 33s, thinking 1665 chars, done=length
          #                 1536 -> 65s, thinking 2433 chars, done=length
          # So a "generous enough" cap does not exist, and `"think": false` does
          # not help either — measured, still timed out on 3/3 of those files.
          # The cap is therefore a BOUND ON WASTE, not the cure.
          #
          # 1024, AND NOT LOWER. Normal photos that answer fine spend real
          # tokens getting there — measured `eval_count` with `done=stop`: 213,
          # 220, 455 and 746. A tidy-looking 512 would have TRUNCATED that last
          # one, and a truncated sentence still reads like a sentence, so it
          # would have been written to the file and never questioned. 1024 sits
          # clear of the observed maximum.
          #
          # `done=length` IS NOT A CAPTION. Whatever comes back at the cap is by
          # definition unfinished, so it is refused and retried rather than
          # written. That is what makes the cap safe: it can re-route a photo,
          # never degrade one.
          #
          # THE FALLBACK IS THE SHORT PROMPT. The elaborate ask — count people,
          # name what they wear or hold — is what invites the deliberation;
          # asking plainly returns in ~12s with a good sentence on exactly the
          # photos the detailed ask never answers (measured, 3 of 3). Detailed
          # first because its captions are better on the other 449.
          ask() { # $1 = prompt text; sets `sentence`, `cap_gap`
            jq -n --arg m "$model" --arg p "$1" --rawfile b "$tmpdir/b64" \
              '{model:$m, stream:false, images:[$b], prompt:$p,
                options:{temperature:0, seed:42, num_predict:1024}}' \
              > "$tmpdir/req.json" 2>/dev/null || true
            sentence=""
            if curl -fsS -m 180 -H 'Content-Type: application/json' \
                 -d @"$tmpdir/req.json" "$host/api/generate" > "$tmpdir/resp.json" 2>/dev/null; then
              # `|| true`: every sibling jq here is guarded and this one was not.
              # A 200 response whose body is not JSON (a proxy interstitial in
              # front of a non-default OLLAMA_HOST) exits jq 5, and under
              # `set -euo pipefail` that aborted the WHOLE batch silently — no
              # grammar line, no summary, remaining files untouched.
              local why
              why=$(jq -r '.done_reason // "?"' "$tmpdir/resp.json" 2>/dev/null || true)
              sentence=$(jq -r '.response // empty' "$tmpdir/resp.json" 2>/dev/null | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' || true)
              if [ "$why" = length ]; then
                # Refused, not kept — see `done=length IS NOT A CAPTION` above.
                sentence=""
                cap_gap="the vision model hit the 1024-token cap still thinking, and never answered"
              elif [ -z "$sentence" ]; then
                cap_gap="the vision model returned an empty caption (done=$why)"
              fi
            else
              # curl's own exit code, NOT a generic "returned nothing". 28 is
              # specifically a timeout, and telling the two apart is the whole
              # reason this folder's failure took a day to understand.
              local rc=$?
              if [ "$rc" = 28 ]; then
                cap_gap="the vision model did not answer within 180s (curl timeout)"
              else
                cap_gap="could not reach the vision model at $host (curl exit $rc)"
              fi
            fi
          }
          cap_gap=""
          ask "Describe this photograph in one plain sentence under 25 words. Name the concrete things visible: how many people, what they wear or hold, the setting, and any notable objects. Prefer specific nouns over mood words. Do not begin with \"This image\" or \"The photo\"."
          if [ -z "$sentence" ]; then
            info "note: '$f' — the detailed caption ask did not answer ($cap_gap); retrying with the plain ask"
            ask "Describe this photograph in one plain sentence under 25 words."
          fi
          [ -n "$sentence" ] || caption_gap="$cap_gap"
        fi
      fi

      if [ "$dry" -eq 1 ]; then
        echo "$prog: would describe: $f"
        [ -n "$score" ]  && echo "    score:   $score (rating $rating, utility=$utility)"
        [ ''${#labels[@]} -gt 0 ] && echo "    labels:  ''${labels[*]}"
        [ -n "$sentence" ] && echo "    caption: $sentence"
        described=$((described + 1))
        continue
      fi

      # `-overwrite_original_in_place`, NOT `-overwrite_original`: the latter
      # writes a NEW file and renames it over the original, which silently drops
      # every extended attribute (Finder tags, and `com.apple.metadata:
      # kMDItemWhereFroms` — the download provenance) and stamps a fresh mtime on
      # every photo it touches. That reorders the library by Date Modified and
      # makes every backup re-upload the whole set. In-place keeps the inode;
      # `-P` preserves the modification date. Both verified.
      # `-m` (ignore minor errors) because a TRUNCATED EMBEDDED PREVIEW is not a
      # reason to refuse the caption. Samsung JPEGs commonly carry a broken
      # `OtherImageStart` pointer in IFD0; without `-m` exiftool aborts the whole
      # write ("Error reading OtherImageStart data in IFD0", 0 files updated), so
      # 19 of 461 photos in one measured folder silently got no description while
      # the log blamed a write failure. Measured on those files: with `-m` the
      # write succeeds and `ImageDataHash` is byte-identical before and after —
      # the pixels are untouched, only the unreadable preview is dropped.
      args=(-m -overwrite_original_in_place -P -q -q)
      # TWO WRITES, NOT ONE — and the split IS the fix. The XMP/IPTC payload
      # (labels, rating, caption) and the EXIF edit-detection stamp used to go in
      # a single atomic exiftool call, so a file whose EXIF cannot be rewritten
      # lost the CAPTION with it. Measured on a Galaxy S24 Ultra JPEG carrying a
      # broken `OtherImageStart` pointer in IFD0: every XMP and IPTC write
      # succeeds, every EXIF write fails, and `-m`, `-F`, `-MPF:all=` and
      # deleting the preview first make no difference — the error is not classed
      # minor, so nothing downgrades it. The caption had already cost a full
      # model round-trip and was discarded at the last step. The stamp is an
      # OPTIMIZATION (it lets a later run notice the pixels changed); the caption
      # is the product. Never spend the second to buy the first.
      stamp_args=()
      # APPEND, never clear. This used to clear XMP:Subject and IPTC:Keywords
      # first "so a re-describe replaces the list" — but that clear ran on the
      # DEFAULT path for every photo, so a file carrying keywords from Lightroom,
      # Photos or the operator's own hand lost them irreversibly, with no backup
      # (see -overwrite_original above). IPTC:Keywords is the legacy IIM twin of
      # dc:subject, written alongside it for the older tools that read only that one.
      # `-=` then `+=` per value is exiftool's add-if-absent idiom, and it is what
      # makes appending idempotent WITHOUT a clear: the delete removes only that
      # exact value if present, the add puts it back exactly once, and every other
      # keyword on the file is untouched. `-api NoDups` does NOT do this — measured
      # on exiftool 13.59, it leaves `alpha, alpha, beta` after a repeat `+=`.
      human_labels=()
      for l in ''${labels[@]+"''${labels[@]}"}; do
        # Apple's label identifiers are snake_case (`consumer_electronics`,
        # `wood_processed`). That underscore is an internal token, not a word:
        # it survives into Finder's Get Info, reads as machine output, and
        # breaks the substring search this metadata exists to serve.
        human=''${l//_/ }
        human_labels+=("$human")
        args+=(
          "-XMP:Subject-=$human" "-XMP:Subject+=$human"
          "-IPTC:Keywords-=$human" "-IPTC:Keywords+=$human"
        )
      done
      # RATING IS A HUMAN JUDGEMENT WHEREVER ONE EXISTS. Lightroom/Bridge stars
      # live in this field, and an aesthetics score is not entitled to overwrite
      # them. Write only into an empty field — unless --overwrite, which is the
      # operator explicitly asking for this tool's opinion instead.
      if [ -n "$rating" ]; then
        existing_rating=$(exiftool -s3 -XMP:Rating "$f" 2>/dev/null || true)
        if [ -z "$existing_rating" ] || [ "$overwrite" -eq 1 ]; then
          args+=("-XMP:Rating=$rating")
        fi
      fi
      # Stamp the pixel hash ALONGSIDE the caption, so a later run can tell
      # whether the picture still matches the words. Only when a caption is
      # actually written: stamping a labels-only file would claim a description
      # had been checked against these pixels when there is no description.
      if [ -n "$sentence" ]; then
        args+=("-XMP:Description=$sentence")
        pixhash=$(exiftool -api requesthash=md5 -s3 -ImageDataHash "$f" 2>/dev/null || true)
        # Never clobber a comment the operator wrote: only claim the field when it
        # is empty or already carries our prefix.
        prior=$(exiftool -s3 -EXIF:UserComment "$f" 2>/dev/null || true)
        case "$prior" in
          ""|"$stampPrefix"*)
            # The HUMANIZED forms, because those are what actually go on the
            # file — storing the raw snake_case ones meant `-=water_body` could
            # never match the written `water body`, so retraction silently
            # missed every multi-word label.
            written=$(IFS=,; echo "''${human_labels[*]-}")
            [ -n "$pixhash" ] && stamp_args+=("-EXIF:UserComment=$stampPrefix$pixhash;labels=$written")
            ;;
        esac
      fi

      # CAPTURE exiftool's stderr, do not discard it. `2>/dev/null` made every
      # write failure report the same generic "could not write metadata", which
      # reads as a permissions problem and is almost never one — the real cause
      # is a structure exiftool refuses to rewrite, and its own message names it
      # exactly. `-q -q` already mutes everything but warnings and errors, so
      # this captures the diagnosis and nothing else.
      if err=$(exiftool "''${args[@]}" "$f" 2>&1); then
        # Best-effort, and deliberately AFTER the payload landed: a stamp that
        # cannot be written costs edit detection on this one file and nothing
        # else. Announced rather than swallowed, because the whole reason this
        # bug survived a folder-wide run is that a silent failure looked
        # identical to success.
        if [ ''${#stamp_args[@]} -gt 0 ] \
          && ! exiftool -m -overwrite_original_in_place -P -q -q \
               "''${stamp_args[@]}" "$f" 2>/dev/null; then
          info "note: '$f' — caption written, edit-detection stamp is not writable"
        fi
        described=$((described + 1))
        if [ -n "$sentence" ]; then
          info "done: '$f' — $sentence"
        else
          # `skip:`, NOT `done:` — and it does not count as described. A photo
          # that got labels but no sentence is the tool's PARTIAL result, and
          # reporting it as done made a whole batch run with Ollama stopped look
          # like complete success. It is now visible in the grammar the queue
          # parses, so the queue's log can say what actually happened, and a
          # later run still picks the file up (idempotence keys on Description).
          described=$((described - 1))
          skipped=$((skipped + 1))
          info "skip: '$f' — labelled only, no caption ($caption_gap)"
        fi
      else
        # exiftool suffixes " - <file>" to its own errors, echoing back the
        # path AS GIVEN — and this loop passes a full path, so the suffix is the
        # full path, not a basename. `info` already names the file, so strip
        # exactly `$f`. Two wrong ways this was written first, both measured:
        # `s/ - [^-]*$//` cuts at the wrong dash (half a phone library's
        # filenames contain one, IMG-20230708-WA0220.jpg), and stripping
        # `$(basename "$f")` never matches at all, leaving the whole path in.
        # `"$f"` is quoted because the pattern half of `''${var%...}` is a GLOB
        # otherwise, and a filename may legitimately contain `[` or `?`.
        why=$(printf '%s\n' "$err" | grep -m1 '^Error' || true)
        why=''${why% - "$f"}
        info "error: '$f' — could not write metadata''${why:+ ($why)}"
        rc=1
      fi
    done

    # Summary WITHOUT the grammar prefix. `OK: 'selection' — …` matched the
    # worker's skip:/OK: grep, so every describe job scored a phantom +1 skip and
    # could have its reason lifted from a line that names no file. Only the
    # empty-selection case keeps the grammar form, exactly as media-fix does,
    # because there it IS the outcome.
    info "summary: $described described, $skipped skipped"
    exit "$rc"
  '';
}

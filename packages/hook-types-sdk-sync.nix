# `nix run .#hook-types-sdk-sync`: rewrite packages/hook-types-sdk.json to the
# claude-agent-sdk release whose package.json `claudeCodeVersion` equals the claude-code
# macos runs. `claudeCodeVersion` is baked in at eval, so running it on a branch whose
# flake.lock moved claude-code picks that branch's version.
#
# Selected by the registry's own `claudeCodeVersion` field, never by the 0.3.<patch> ↔
# 2.1.<patch> pattern: that pattern held for all 189 0.3.x releases (measured 2026-12-28),
# but nothing promises it survives a minor bump. The hash is the registry's
# `dist.integrity`, so the fixed-output fetch in hook-types-node-modules.nix verifies it.
# update-flake-lock.yml's `hook-types-sdk` job runs this on every bump PR, so a lock bump
# never needs a hand edit; checks.<system>.hook-types-sdk-version names it on a mismatch.
{
  writeShellApplication,
  coreutils,
  curl,
  jq,
  claudeCodeVersion,
}:
writeShellApplication {
  name = "hook-types-sdk-sync";
  inheritPath = false;
  runtimeInputs = [
    coreutils
    curl
    jq
  ];
  text = ''
    case "''${1:-}" in
      -h | --help)
        echo "usage: hook-types-sdk-sync [PIN_FILE]   (default packages/hook-types-sdk.json, from the repo root)"
        echo "Pins the claude-agent-sdk release whose claudeCodeVersion is ${claudeCodeVersion}."
        exit 0
        ;;
    esac
    pin=''${1:-packages/hook-types-sdk.json}
    [ -f "$pin" ] || { echo "hook-types-sdk-sync: $pin not found (run from the repo root)" >&2; exit 2; }
    want=${claudeCodeVersion}
    meta=$(curl -fsS --proto '=https' -m 60 --retry 3 https://registry.npmjs.org/@anthropic-ai/claude-agent-sdk)
    pick=$(jq -c --arg want "$want" '
      [.versions[] | select(.claudeCodeVersion == $want)
       | {version, integrity: .dist.integrity}]
      | sort_by(.version | split(".") | map(tonumber)) | last // empty' <<<"$meta")
    if [ -z "$pick" ]; then
      echo "hook-types-sdk-sync: no claude-agent-sdk release targets claude-code $want yet" >&2
      exit 1
    fi
    old=$(jq -r .version "$pin")
    new=$(jq -r .version <<<"$pick")
    jq . <<<"$pick" >"$pin.tmp" && mv "$pin.tmp" "$pin"
    if [ "$old" = "$new" ]; then
      echo "hook-types-sdk-sync: claude-agent-sdk $new already targets claude-code $want"
    else
      echo "hook-types-sdk-sync: claude-agent-sdk $old -> $new (targets claude-code $want)"
    fi
  '';
  meta.description = "Pin packages/hook-types-sdk.json to the claude-agent-sdk release built for the claude-code macos runs";
}

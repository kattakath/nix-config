# opera-devtools-mcp: the page-tools rail onto the operator's own Opera, i.e. Google's
# chrome-devtools-mcp (one pin: modules/_lib/chrome-devtools-mcp.nix) attached with --browserUrl.
#
# ATTACH ONLY (operator decision 2026-12-22): a plugin MCP server starts with every Claude
# session, so this never relaunches Opera. With the port open it runs under an
# `opera-cdp exec` lease (the port cannot idle-close under it; the lease goes with the
# process, measured 0.5 s on EOF and on SIGKILL). Closed, it runs unleased: the server
# connects lazily, so each tool call reports "Could not connect" until `opera-cdp on`.
# The race (the port closes between `status` and `exec`) would cost one relaunch; accepted.
#
# Vetted 2026-12-22 on Opera 142: no tool moved Opera's active tab or the frontmost app,
# except, by upstream design, new_page without background:true and select_page with
# bringToFront:true. Upstream has no background-only flag, so the page-tools plugin's
# PreToolUse guard blocks those two. checks.<system>.opera-devtools-mcp proves both modes.
{
  writeShellApplication,
  opera-cdp,
  chrome-devtools-mcp,
  port ? 9222,
}:
writeShellApplication {
  name = "opera-devtools-mcp";
  runtimeInputs = [
    opera-cdp
    chrome-devtools-mcp
  ];
  text = ''
    url=http://127.0.0.1:${toString port}
    if opera-cdp status >/dev/null 2>&1; then
      exec opera-cdp exec -- chrome-devtools-mcp --browserUrl "$url" "$@"
    fi
    echo "opera-devtools-mcp: Opera's CDP port is closed; tools fail until 'opera-cdp on' (never relaunched from here)" >&2
    exec chrome-devtools-mcp --browserUrl "$url" "$@"
  '';
}

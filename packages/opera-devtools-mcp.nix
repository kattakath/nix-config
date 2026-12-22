# opera-devtools-mcp: the page-tools rail onto the operator's own Opera, i.e. Google's
# chrome-devtools-mcp (one pin: modules/_lib/chrome-devtools-mcp.nix) attached with --browserUrl.
#
# ATTACH ONLY (operator decision 2026-12-22): a plugin MCP server starts with every Claude
# session, so this never relaunches Opera.
#
# PER-CALL LEASE (operator decision 2026-12-22): the server runs behind
# ./opera-devtools-mcp-proxy.mjs, which holds an `opera-cdp exec` lease only while a tool call
# is in flight (plus a 30 s linger), and only when the port is already open. An idle session
# holds none, so it blocks neither `opera-prefs-apply` nor idle-close; a call in flight blocks
# both. The server reconnects lazily after an Opera restart (upstream BrowserManager evicts a
# disconnected browser, and ensureBrowser connects again). Before this, every session held a
# lease for its whole life whenever the port was open: on 2026-12-22 three idle sessions
# blocked a prefs apply until their servers were stopped. With the port closed, a call reports
# "Could not connect" until `opera-cdp on`.
#
# Vetted 2026-12-22 on Opera 142: no tool moved Opera's active tab or the frontmost app,
# except, by upstream design, new_page without background:true and select_page with
# bringToFront:true. Upstream has no background-only flag, so the page-tools plugin's
# PreToolUse guard blocks those two. checks.<system>.opera-devtools-mcp proves the leases.
{
  writeShellApplication,
  nodejs_22,
  opera-cdp,
  chrome-devtools-mcp,
  port ? 9222,
}:
writeShellApplication {
  name = "opera-devtools-mcp";
  runtimeInputs = [
    nodejs_22
    opera-cdp
    chrome-devtools-mcp
  ];
  text = ''
    exec node ${./opera-devtools-mcp-proxy.mjs} chrome-devtools-mcp --browserUrl "http://127.0.0.1:${toString port}" "$@"
  '';
}

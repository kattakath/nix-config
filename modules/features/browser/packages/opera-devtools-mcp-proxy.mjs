// opera-devtools-mcp-proxy: an MCP stdio pass-through that holds an opera-cdp lease only while a tool call is in
// flight (plus LINGER_MS after the last one), so an idle session never blocks `opera-prefs-apply` or idle-close.
// usage: opera-devtools-mcp-proxy SERVER [ARGS...]   (../../packages/opera-devtools-mcp.nix runs it)
//
// Bytes pass through unchanged; each newline-delimited JSON-RPC message is only READ to count `tools/call`
// requests against their responses. The lease is an `opera-cdp exec` child that prints one line once it holds the
// lease and exits when its stdin closes, so the lease semantics stay opera-cdp's own. ATTACH ONLY: a lease is taken
// only while `opera-cdp status` says the port is open, since `exec` would otherwise open it (relaunch Opera).
// A call waits for the lease before it is forwarded, so a restart cannot begin under it; if the lease cannot be
// had (port closed, or opera-cdp busy restarting), the call goes through unleased and the server reports it.
// Off the shelf, searched 2026-12-28 (nixpkgs, then each README at its source):
// - mcp-proxy 0.13.0 (sparfenyuk) only bridges transports (stdio <-> SSE).
// - mcp-gateway 3.5.1 (MikkoParkkola) multiplexes servers and takes inbound webhooks.
// Neither documents a hook around each tools/call that could hold an external lease. Weakest
// assumption: that is a README-level check, so an undocumented hook would be missed.
import { spawn, spawnSync } from "node:child_process";
import { createInterface } from "node:readline";

const LINGER_MS = Number(process.env.OPERA_DEVTOOLS_LINGER_MS ?? 30000);
const HOLD_WAIT_MS = Number(process.env.OPERA_DEVTOOLS_HOLD_WAIT_MS ?? 15000);
const [cmd, ...args] = process.argv.slice(2);
const server = spawn(cmd, args, { stdio: ["pipe", "pipe", "inherit"] });

let holder = null; // the lease-holding `opera-cdp exec` child, once it has printed its ready line
let acquiring = null;
let lingerTimer = null;
const inflight = new Set();

const acquire = () => {
  if (holder) return Promise.resolve();
  if (acquiring) return acquiring;
  acquiring = new Promise((resolve) => {
    const done = () => { acquiring = null; resolve(); };
    if (spawnSync("opera-cdp", ["status"], { stdio: "ignore" }).status !== 0) return done();
    const h = spawn("opera-cdp", ["exec", "--", "sh", "-c", "echo held; exec cat >/dev/null"], { stdio: ["pipe", "pipe", "ignore"] });
    const timer = setTimeout(() => { h.kill(); done(); }, HOLD_WAIT_MS);
    h.stdout.once("data", () => { clearTimeout(timer); holder = h; done(); });
    h.once("exit", () => { clearTimeout(timer); if (holder === h) holder = null; done(); });
  });
  return acquiring;
};
const release = () => { if (holder) { holder.stdin.end(); holder = null; } };
const settle = () => {
  if (inflight.size) return;
  clearTimeout(lingerTimer);
  lingerTimer = setTimeout(release, LINGER_MS);
};

const messages = (line) => { try { const m = JSON.parse(line); return Array.isArray(m) ? m : [m]; } catch { return []; } };

// client -> server, in order: a tool call is held back until the lease is decided
let queue = Promise.resolve();
createInterface({ input: process.stdin, crlfDelay: Infinity }).on("line", (line) => {
  const calls = messages(line).filter((m) => m && m.method === "tools/call" && m.id !== undefined);
  queue = queue.then(async () => {
    if (calls.length) {
      clearTimeout(lingerTimer);
      for (const m of calls) inflight.add(JSON.stringify(m.id));
      await acquire();
    }
    server.stdin.write(line + "\n");
  });
}).on("close", () => { queue.then(() => server.stdin.end()); });

// server -> client: a response ends its call
createInterface({ input: server.stdout, crlfDelay: Infinity }).on("line", (line) => {
  process.stdout.write(line + "\n");
  for (const m of messages(line)) if (m && m.id !== undefined && ("result" in m || "error" in m)) inflight.delete(JSON.stringify(m.id));
  settle();
});

server.on("exit", (code, signal) => { release(); process.exit(code ?? (signal ? 1 : 0)); });
for (const s of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(s, () => { server.kill(s); });

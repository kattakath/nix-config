// opera-bookmarks: list, search, organise and export Opera's bookmarks, Speed Dial and
// Pinboards from the command line. Built for agents and scripts, so the output is plain
// text with a --json form.
//
// ONE TREE. Opera keeps bookmarks, Speed Dial and Pinboards in the same Chromium
// bookmark model: `Default/Bookmarks` holds the standard roots plus
// `roots.custom_root.{speedDial,pinboard,unsyncedPinboard,unsorted,trash,userRoot}`, and
// `chrome.bookmarks` on opera://bookmarks returns all of them (measured 2026-12-08, Opera
// 141). So one CLI covers all three.
//
// TWO BACKENDS.
//   live  Opera is running with --remote-debugging-port (OPERA_CDP_PORT, default 9222):
//         every verb runs chrome.bookmarks.* inside an opera://bookmarks page over CDP.
//         Opera makes the change itself, so Opera sync carries it.
//   file  otherwise: READ-ONLY from Default/Bookmarks. Writes refuse (exit 3). Editing the
//         file behind Opera's back was rejected: Chromium rewrites it from memory, and the
//         checksum + sync_metadata reconciliation of an offline edit is unmeasured.
// The live backend refuses an endpoint whose User-Agent lacks "OPR/", so a Chrome on the
// same port is never driven.
//
// ROOTS come from the Bookmarks file's root KEYS, never from localized titles. Their ids
// equal the API's ids (measured). Preferences' `speeddial.bookmarks_folder_guid` was the
// first candidate and resolves to no node at all, in a fresh or a long-lived profile.
//
// SAFE BY DEFAULT: `rm` moves into Opera's Trash root (never a hard delete), `dedupe`
// only previews until --apply, `mkdir` and `add` are idempotent (an existing folder of
// that title, or bookmark of that URL, in the parent is returned instead of a duplicate).
// `export` writes to stdout only.
//
// Exit codes: 0 ok, 1 failure, 3 a write needs live Opera, 64 usage.
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const ROOTS = {
  bar: ["bookmark_bar"],
  other: ["other"],
  speeddial: ["custom_root", "speedDial"],
  pinboard: ["custom_root", "pinboard"],
  "unsynced-pinboard": ["custom_root", "unsyncedPinboard"],
  unsorted: ["custom_root", "unsorted"],
  trash: ["custom_root", "trash"],
  user: ["custom_root", "userRoot"],
};

const PROFILE =
  process.env.OPERA_PROFILE ||
  join(homedir(), "Library", "Application Support", "com.operasoftware.Opera", "Default");
const PORT = process.env.OPERA_CDP_PORT || "9222";

class UsageError extends Error {}
class NeedsLive extends Error {}

const USAGE = `usage: opera-bookmarks <command> [args] [--json]
  roots                                 root name -> id, child count
  ls <folder>                           children of a folder
  tree [<folder>] [--depth N]           indented tree (default: every root)
  find <text> [--in <folder>]           title or URL contains <text> (case-insensitive)
  mkdir <parent> <title>                create a folder (returns the existing one if present)
  add <parent> <title> <url>            add a bookmark (returns the existing one for that URL)
  mv <id>... --to <folder> [--index N]  move nodes
  rm <id>...                            move nodes into Opera's Trash (never a hard delete)
  dedupe [<folder>] [--apply]           same-URL bookmarks: preview, or move extras to Trash
  export [<folder>] [--format json|html]  to stdout only
  mode                                  which backend is in use, and why
<folder> is a root name (${Object.keys(ROOTS).join(", ")}) or a node id.
Writes need Opera running with --remote-debugging-port=${PORT} (OPERA_CDP_PORT); without it
every read comes from ${PROFILE}/Bookmarks.
Exit: 0 ok, 1 failure, 3 write needs live Opera, 64 usage.`;

// ---------------------------------------------------------------- the file ----------
function readFileModel() {
  const raw = JSON.parse(readFileSync(join(PROFILE, "Bookmarks"), "utf8"));
  const rootIds = {};
  for (const [name, path] of Object.entries(ROOTS)) {
    let n = raw.roots;
    for (const k of path) n = n?.[k];
    if (n?.id) rootIds[name] = String(n.id);
  }
  const conv = (n, parentId) => ({
    id: String(n.id),
    parentId,
    title: n.name ?? "",
    ...(n.type === "url" ? { url: n.url } : { children: (n.children || []).map((c) => conv(c, String(n.id))) }),
  });
  const top = Object.entries(ROOTS)
    .map(([, path]) => {
      let n = raw.roots;
      for (const k of path) n = n?.[k];
      return n ? conv(n, "0") : null;
    })
    .filter(Boolean);
  return { rootIds, tree: { id: "0", title: "", children: top } };
}

// ---------------------------------------------------------------- CDP ---------------
async function cdpEndpoint() {
  try {
    const r = await fetch(`http://127.0.0.1:${PORT}/json/version`, { signal: AbortSignal.timeout(1500) });
    if (!r.ok) return null;
    const v = await r.json();
    if (!String(v["User-Agent"] || "").includes("OPR/")) {
      return { notOpera: true, browser: v.Browser };
    }
    return v;
  } catch {
    return null;
  }
}

class Cdp {
  constructor(wsUrl) {
    this.ws = new WebSocket(wsUrl);
    this.id = 0;
    this.pending = new Map();
    this.ws.addEventListener("message", (ev) => {
      const m = JSON.parse(ev.data);
      const p = this.pending.get(m.id);
      if (!p) return;
      this.pending.delete(m.id);
      m.error ? p.reject(new Error(m.error.message)) : p.resolve(m.result);
    });
  }
  open() {
    return new Promise((res, rej) => {
      this.ws.addEventListener("open", res, { once: true });
      this.ws.addEventListener("error", () => rej(new Error("CDP connection failed")), { once: true });
    });
  }
  send(method, params = {}, sessionId) {
    const id = ++this.id;
    this.ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
    return new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }));
  }
  close() {
    this.ws.close();
  }
}

// Runs inside opera://bookmarks. Callback API wrapped as promises, lastError surfaced.
const PAGE_LIB = `
  const B = (f, ...a) => new Promise((res, rej) => chrome.bookmarks[f](...a, (r) => {
    const e = chrome.runtime && chrome.runtime.lastError;
    e ? rej(new Error(e.message)) : res(r);
  }));
`;

async function liveSession(ep) {
  const cdp = new Cdp(ep.webSocketDebuggerUrl);
  await cdp.open();
  const { targetInfos } = await cdp.send("Target.getTargets");
  let target = targetInfos.find((t) => t.type === "page" && /^(opera|chrome):\/\/bookmarks/.test(t.url));
  let created = false;
  if (!target) {
    const { targetId } = await cdp.send("Target.createTarget", { url: "opera://bookmarks", background: true });
    target = { targetId };
    created = true;
  }
  const { sessionId } = await cdp.send("Target.attachToTarget", { targetId: target.targetId, flatten: true });
  const evaluate = async (body, args = []) => {
    const expression = `(async (...args) => { ${PAGE_LIB} ${body} })(...${JSON.stringify(args)})`;
    const r = await cdp.send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description || r.exceptionDetails.text);
    return r.result.value;
  };
  for (let i = 0; i < 40; i++) {
    if (await evaluate("return typeof chrome !== 'undefined' && !!chrome.bookmarks;")) break;
    await new Promise((r) => setTimeout(r, 250));
    if (i === 39) throw new Error("opera://bookmarks never exposed chrome.bookmarks");
  }
  return {
    evaluate,
    async end() {
      if (created) await cdp.send("Target.closeTarget", { targetId: target.targetId }).catch(() => {});
      cdp.close();
    },
  };
}

// ---------------------------------------------------------------- the model ---------
async function backend() {
  const { rootIds } = readFileModel(); // roots are fixed per profile; file read is read-only
  const ep = await cdpEndpoint();
  if (ep && !ep.notOpera) {
    const s = await liveSession(ep);
    return {
      mode: "live",
      why: `Opera on CDP port ${PORT}`,
      rootIds,
      async tree() {
        const t = await s.evaluate("return (await B('getTree'))[0];");
        return t;
      },
      write: s.evaluate,
      end: s.end,
    };
  }
  const why = ep?.notOpera
    ? `port ${PORT} is ${ep.browser || "not Opera"}, not Opera; refusing to drive it`
    : `no Opera on CDP port ${PORT}; reading ${PROFILE}/Bookmarks`;
  return {
    mode: "file",
    why,
    rootIds,
    async tree() {
      return readFileModel().tree;
    },
    async write() {
      throw new NeedsLive(
        `this command changes bookmarks and needs the running Opera (${why}). Run "opera-cdp restart" (or start Opera with --remote-debugging-port=${PORT}).`,
      );
    },
    async end() {},
  };
}

function index(tree) {
  const byId = new Map();
  const walk = (n, path) => {
    byId.set(n.id, { node: n, path });
    for (const c of n.children || []) walk(c, n.id === "0" ? [] : [...path, n.title]);
  };
  walk(tree, []);
  return byId;
}

function resolveFolder(be, byId, arg) {
  if (arg === undefined) throw new UsageError("missing <folder>");
  const id = Object.hasOwn(ROOTS, arg) ? be.rootIds[arg] : arg;
  const hit = id && byId.get(String(id));
  if (!hit) throw new Error(`no such folder: ${arg}`);
  if (!hit.node.children) throw new Error(`not a folder: ${arg}`);
  return hit.node;
}

const isRoot = (be, id) => Object.values(be.rootIds).includes(String(id));

// ---------------------------------------------------------------- output ------------
function line(n, path) {
  return n.url
    ? `${n.id}\t${[...path, n.title].join(" / ")}\t${n.url}`
    : `${n.id}\t${[...path, n.title].join(" / ")}/\t(${(n.children || []).length})`;
}

function treeLines(n, depth, max, out) {
  out.push(`${"  ".repeat(depth)}[${n.id}] ${n.title}${n.url ? `  <${n.url}>` : "/"}`);
  if (n.children && (max === undefined || depth < max)) for (const c of n.children) treeLines(c, depth + 1, max, out);
  return out;
}

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
function html(n, d = 1) {
  const pad = "    ".repeat(d);
  if (n.url) return `${pad}<DT><A HREF="${esc(n.url)}">${esc(n.title)}</A>\n`;
  return `${pad}<DT><H3>${esc(n.title)}</H3>\n${pad}<DL><p>\n${(n.children || []).map((c) => html(c, d + 1)).join("")}${pad}</DL><p>\n`;
}

// Same-URL groups in tree order; the first one is kept. Anything already in Trash is
// ignored, so a second dedupe never re-counts what the first one trashed.
function dupes(folder, trashId) {
  const seen = new Map();
  const groups = [];
  const walk = (n) => {
    if (n.id === trashId) return;
    if (n.url) {
      const g = seen.get(n.url);
      if (g) g.push(n);
      else seen.set(n.url, [n]);
    }
    for (const c of n.children || []) walk(c);
  };
  walk(folder);
  for (const g of seen.values()) if (g.length > 1) groups.push(g);
  return groups;
}

// ---------------------------------------------------------------- commands ----------
function parse(argv) {
  const pos = [];
  const opt = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--json" || a === "--apply") opt[a.slice(2)] = true;
    else if (["--to", "--index", "--in", "--depth", "--format", "--root"].includes(a)) {
      if (argv[i + 1] === undefined) throw new UsageError(`${a} needs a value`);
      opt[a.slice(2)] = argv[++i];
    } else if (a.startsWith("--")) throw new UsageError(`unknown flag ${a}`);
    else pos.push(a);
  }
  return { cmd: pos.shift(), pos, opt };
}

async function main(argv) {
  const { cmd, pos, opt } = parse(argv);
  if (!cmd || cmd === "help" || cmd === "-h") {
    console.log(USAGE);
    return cmd ? 0 : 64;
  }
  const known = ["roots", "ls", "tree", "find", "mkdir", "add", "mv", "rm", "dedupe", "export", "mode"];
  if (!known.includes(cmd)) throw new UsageError(`unknown command ${cmd}`);
  const be = await backend();
  try {
    const out = (human, json) => console.log(opt.json ? JSON.stringify(json, null, 2) : human);
    const tree = await be.tree();
    const byId = index(tree);
    const folderArg = pos[0] ?? opt.root;
    switch (cmd) {
      case "mode":
        out(`${be.mode}: ${be.why}`, { mode: be.mode, why: be.why });
        return 0;
      case "roots": {
        const rows = Object.entries(be.rootIds).map(([name, id]) => ({
          name,
          id,
          children: (byId.get(id)?.node.children || []).length,
        }));
        out(rows.map((r) => `${r.name}\t${r.id}\t${r.children}`).join("\n"), rows);
        return 0;
      }
      case "ls": {
        const f = resolveFolder(be, byId, folderArg);
        const path = [...byId.get(f.id).path, f.title];
        out(f.children.map((c) => line(c, path)).join("\n"), f.children);
        return 0;
      }
      case "tree": {
        const f = folderArg === undefined ? tree : resolveFolder(be, byId, folderArg);
        const max = opt.depth === undefined ? undefined : Number(opt.depth);
        const roots = f.id === "0" ? f.children : [f];
        out(roots.flatMap((r) => treeLines(r, 0, max, [])).join("\n"), f);
        return 0;
      }
      case "find": {
        if (!pos[0]) throw new UsageError("find needs <text>");
        const q = pos[0].toLowerCase();
        const scope = opt.in === undefined ? tree : resolveFolder(be, byId, opt.in);
        const hits = [...index(scope).values()].filter(
          ({ node }) => node.id !== scope.id && `${node.title}\n${node.url || ""}`.toLowerCase().includes(q),
        );
        out(hits.map(({ node }) => line(node, byId.get(node.id).path)).join("\n"), hits.map((h) => h.node));
        return hits.length ? 0 : 1;
      }
      case "export": {
        const f = folderArg === undefined ? tree : resolveFolder(be, byId, folderArg);
        if ((opt.format || "json") === "html") {
          process.stdout.write(
            `<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n${(f.id === "0" ? f.children : [f]).map((c) => html(c)).join("")}</DL><p>\n`,
          );
        } else console.log(JSON.stringify(f, null, 2));
        return 0;
      }
      case "dedupe": {
        const f = folderArg === undefined ? tree : resolveFolder(be, byId, folderArg);
        const trash = be.rootIds.trash;
        const groups = dupes(f, trash);
        const extras = groups.flatMap((g) => g.slice(1));
        const human = groups
          .map((g) => [`keep ${line(g[0], byId.get(g[0].id).path)}`, ...g.slice(1).map((n) => `  dup ${line(n, byId.get(n.id).path)}`)].join("\n"))
          .join("\n");
        if (!opt.apply) {
          out(`${human}\n${extras.length} duplicate(s) in ${groups.length} group(s); preview only, --apply moves them to Trash`, {
            groups,
            extras: extras.length,
          });
          return 0;
        }
        await be.write("for (const id of args[0]) await B('move', id, { parentId: args[1] }); return true;", [
          extras.map((n) => n.id),
          trash,
        ]);
        out(`moved ${extras.length} duplicate(s) to Trash`, { moved: extras.map((n) => n.id) });
        return 0;
      }
      case "mkdir": {
        if (pos.length !== 2) throw new UsageError("mkdir needs <parent> <title>");
        const parent = resolveFolder(be, byId, pos[0]);
        const r = await be.write(
          `const kids = await B('getChildren', args[0]);
           const hit = kids.find((k) => !k.url && k.title === args[1]);
           if (hit) return { id: hit.id, created: false };
           const n = await B('create', { parentId: args[0], title: args[1] });
           return { id: n.id, created: true };`,
          [parent.id, pos[1]],
        );
        out(`${r.id}\t${r.created ? "created" : "exists"}`, r);
        return 0;
      }
      case "add": {
        if (pos.length !== 3) throw new UsageError("add needs <parent> <title> <url>");
        const parent = resolveFolder(be, byId, pos[0]);
        const r = await be.write(
          `const kids = await B('getChildren', args[0]);
           const hit = kids.find((k) => k.url === args[2]);
           if (hit) return { id: hit.id, created: false };
           const n = await B('create', { parentId: args[0], title: args[1], url: args[2] });
           return { id: n.id, created: true };`,
          [parent.id, pos[1], pos[2]],
        );
        out(`${r.id}\t${r.created ? "created" : "exists"}`, r);
        return 0;
      }
      case "mv": {
        if (!pos.length || opt.to === undefined) throw new UsageError("mv needs <id>... --to <folder>");
        const to = resolveFolder(be, byId, opt.to);
        for (const id of pos) {
          if (!byId.get(id)) throw new Error(`no such node: ${id}`);
          if (isRoot(be, id)) throw new Error(`refusing to move a root: ${id}`);
        }
        const index0 = opt.index === undefined ? undefined : Number(opt.index);
        await be.write(
          "for (const [i, id] of args[0].entries()) await B('move', id, args[2] === null ? { parentId: args[1] } : { parentId: args[1], index: args[2] + i }); return true;",
          [pos, to.id, index0 ?? null],
        );
        out(`moved ${pos.length} node(s) to ${to.id}`, { moved: pos, to: to.id });
        return 0;
      }
      case "rm": {
        if (!pos.length) throw new UsageError("rm needs <id>...");
        for (const id of pos) {
          if (!byId.get(id)) throw new Error(`no such node: ${id}`);
          if (isRoot(be, id)) throw new Error(`refusing to remove a root: ${id}`);
        }
        await be.write("for (const id of args[0]) await B('move', id, { parentId: args[1] }); return true;", [
          pos,
          be.rootIds.trash,
        ]);
        out(`moved ${pos.length} node(s) to Trash`, { trashed: pos });
        return 0;
      }
    }
  } finally {
    await be.end();
  }
  return 0;
}

main(process.argv.slice(2)).then(
  (code) => process.exit(code ?? 0),
  (e) => {
    console.error(`opera-bookmarks: ${e.message}`);
    if (e instanceof UsageError) console.error(USAGE);
    process.exit(e instanceof UsageError ? 64 : e instanceof NeedsLive ? 3 : 1);
  },
);

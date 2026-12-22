// opera-pinboard-check: read-only canary for the Pinboard User CSS (modules/home/opera.nix).
// usage: opera-pinboard-check [--preview CANDIDATE.css]
//        (the wrapper runs this under `opera-cdp exec`, with the rendered sheet as argv[2])
//
// Opens ONE pinboard board in a BACKGROUND target of the running Opera, hovers a card with a real Input event
// (the page renders its toolbar only on hover), and prints, per style rule of the sheet, how many elements its
// selector matches, plus the key geometry. The rule list is read from the sheet itself, so it cannot drift.
// Exit 0 every rule matched; 2 a rule matched 0 elements (Opera likely renamed a class); 3 no board renders the
// Default layout; 1 any other failure. Board URLs carry tokens: they stay inside this process, never printed.
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";

// `--preview CANDIDATE.css`: count the CANDIDATE's rules instead, and print the layout before and after adopting it
// page-locally (document.adoptedStyleSheets: this tab only, nothing saved) at each PREVIEW_WIDTHS, so a style
// change is measured before the Opera restart that installs it.
const previewAt = process.argv.indexOf("--preview");
const preview = previewAt > 0 ? readFileSync(process.argv[previewAt + 1], "utf8") : null;
const css = preview ?? readFileSync(process.argv[2], "utf8");
const PREVIEW_WIDTHS = [1452, 1000];
const port = process.env.OPERA_CDP_PORT || "9222";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// The board is PICKED from `opera-pinboards boards --json` (no tokens): Default layout, most pins first.
// Only the edit page renders `main.default-layout` (a token-free /view/<id> page has no layout class, so
// the sheet's rules match nothing there; measured 2026-12-22), so the picked board's edit URL, which
// carries its token, is resolved by bookmarkId inside this process and never printed. opera-bookmarks
// 2.1+ masks tokens unless --unmasked; an older one has no such flag and does not mask.
const picked = JSON.parse(execFileSync("opera-pinboards", ["boards", "--json"], { encoding: "utf8" }))
  .filter((b) => b.layout === "default" && b.pins > 0)
  .sort((a, b) => b.pins - a.pins);
if (!picked.length) { console.error("opera-pinboard-check: no Default-layout board with pins"); process.exit(3); }
const marks = (() => {
  const ls = (extra) => JSON.parse(execFileSync("opera-bookmarks", ["ls", "pinboard", "--json", ...extra], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
  const plain = ls([]);
  return plain.some((m) => String(m.url).includes("<token>")) ? ls(["--unmasked"]) : plain;
})();
const boards = picked
  .map((b) => marks.find((m) => m.id === b.bookmarkId)?.url)
  .filter((u) => typeof u === "string" && /^https:\/\/pinboard\.opera\.com\/edit\//.test(u));
if (!boards.length) { console.error("opera-pinboard-check: no edit URL for the picked boards"); process.exit(3); }

const ver = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
const ws = new WebSocket(ver.webSocketDebuggerUrl);
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
let id = 0; const pend = new Map();
ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id && pend.has(d.id)) { const { r, j } = pend.get(d.id); pend.delete(d.id); d.error ? j(new Error(d.error.message)) : r(d.result); } };
const send = (method, params = {}, sessionId) => new Promise((r, j) => { const i = ++id; pend.set(i, { r, j }); ws.send(JSON.stringify({ id: i, method, params, sessionId })); });

// In the page: the wall's geometry. header = the app bar's height; buttons = its buttons in DOM order as left:WxH (a hidden one reads 0:0x0); top/inset = the first card's offset from the
// viewport; gutter = the gap between the first two cards in a row. Every value is a pixel, rounded.
const GEOMETRY = `(() => {
  const cs = [...document.querySelectorAll('main.default-layout .pinboard-item')];
  const R = (e) => e.getBoundingClientRect(); const rs = cs.map(R); const top = Math.min(...rs.map((r) => Math.round(r.top)));
  const row = rs.filter((r) => Math.round(r.top) === top).sort((a, b) => a.left - b.left);
  const hist = (a) => { const h = {}; for (const v of a) h[v] = (h[v] || 0) + 1; return h; };
  const header = document.querySelector('header');
  return { cards: cs.length, columns: row.length, header: header ? Math.round(R(header).height) : null,
    buttons: header ? [...header.querySelectorAll('button')].map((b) => Math.round(R(b).left) + ':' + Math.round(R(b).width) + 'x' + Math.round(R(b).height)) : null,
    top, inset: row.length ? Math.round(row[0].left) : null, gutter: row.length > 1 ? Math.round(row[1].left - row[0].right) : null,
    cardWidth: hist(rs.map((r) => Math.round(r.width))), labelHeight: hist(cs.map((c) => Math.round(R(c.querySelector('.item-link') || c).height))) };
})()`;

// In the page: walk the sheet (nesting resolved by hand), count each rule's matches, measure the grid.
const PAGE = (sheetText) => `(() => {
  const sheet = new CSSStyleSheet(); sheet.replaceSync(${JSON.stringify(sheetText)});
  const split = (s) => { const out = []; let d = 0, cur = '';
    for (const ch of s) { if (ch === '(' || ch === '[') d++; if (ch === ')' || ch === ']') d--; if (ch === ',' && d === 0) { out.push(cur.trim()); cur = ''; } else cur += ch; }
    if (cur.trim()) out.push(cur.trim()); return out; };
  const resolve = (sel, parents) => parents.length === 0 ? split(sel) : split(sel).flatMap((s) => parents.map((p) => s.includes('&') ? s.replaceAll('&', ':is(' + p + ')') : ':is(' + p + ') ' + s));
  const live = (s) => s.replace(/::?(before|after)\\b/g, '').replace(/:(hover|focus-within|focus-visible|focus)\\b/g, '');
  const rows = [];
  const walk = (rules, parents, inMedia) => { for (const r of rules) {
    if (r.selectorText !== undefined) { const sels = resolve(r.selectorText, parents);
      let n = 0; try { n = document.querySelectorAll(sels.map(live).join(', ')).length; } catch (e) { n = -1; }
      rows.push({ rule: r.selectorText.replace(/\\s+/g, ' ').slice(0, 90), depth: parents.length ? 1 : 0, matches: n });
      if (r.cssRules) walk(r.cssRules, sels, inMedia);
    } else if (r.cssRules) walk(r.cssRules, parents, true);
  } };
  walk(sheet.cssRules, [], false);
  return { rows, geometry: ${GEOMETRY} };
})()`;

let targetId; let code = 1;
try {
  for (const url of boards) {
    ({ targetId } = await send("Target.createTarget", { url, background: true }));
    const { sessionId } = await send("Target.attachToTarget", { targetId, flatten: true });
    const ev = async (e) => (await send("Runtime.evaluate", { expression: e, returnByValue: true, awaitPromise: true }, sessionId)).result.value;
    await send("Emulation.setDeviceMetricsOverride", { width: 1452, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId);
    let layout = null;
    for (let i = 0; i < 60 && !layout; i++) { await sleep(500); layout = await ev("document.readyState === 'complete' && document.querySelector('main .pinboard-item') ? document.querySelector('main').className : null"); }
    await sleep(1500); layout = await ev("document.querySelector('main')?.className");
    if (layout !== "default-layout") { await send("Target.closeTarget", { targetId }); targetId = null; continue; }
    const pt = await ev("(() => { const c = [...document.querySelectorAll('main .pinboard-item')].find((c) => { const q = c.getBoundingClientRect(); return q.top > 150 && q.bottom < innerHeight - 10; }); if (!c) return null; const q = c.getBoundingClientRect(); return [q.x + q.width / 2, q.y + q.height / 2]; })()");
    if (pt) { await send("Input.dispatchMouseEvent", { type: "mouseMoved", x: pt[0], y: pt[1] }, sessionId); await sleep(800); }
    const res = await ev(PAGE(css));
    for (const r of res.rows) console.log(`${String(r.matches).padStart(5)}  ${r.depth ? "  " : ""}${r.rule}`);
    console.log(JSON.stringify(res.geometry));
    if (preview) {
      const at = async (w) => { await send("Emulation.setDeviceMetricsOverride", { width: w, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId); await sleep(700); return ev(GEOMETRY); };
      const before = []; for (const w of PREVIEW_WIDTHS) before.push(await at(w));
      await ev(`(() => { const s = new CSSStyleSheet(); s.replaceSync(${JSON.stringify(preview)}); document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]; })()`);
      for (const [i, w] of PREVIEW_WIDTHS.entries()) console.log(`preview ${w}px\n  before ${JSON.stringify(before[i])}\n  after  ${JSON.stringify(await at(w))}`);
    }
    const zero = res.rows.filter((r) => r.matches <= 0);
    if (zero.length) { console.error(`opera-pinboard-check: ${zero.length} rule(s) matched nothing; Opera may have renamed a class`); code = 2; } else code = 0;
    break;
  }
  if (code === 1) { console.error("opera-pinboard-check: no bookmarked board renders the Default layout"); code = 3; }
} catch (e) { console.error(`opera-pinboard-check: ${e.message}`); code = 1; }
finally { if (targetId) await send("Target.closeTarget", { targetId }).catch(() => {}); ws.close(); }
process.exit(code);

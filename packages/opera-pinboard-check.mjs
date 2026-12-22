// opera-pinboard-check: read-only canary for the Pinboard User CSS (modules/home/opera.nix).
// usage: opera-pinboard-check [--list] [--preview CANDIDATE.css [--shot DIR]] [--dump]
//        (the wrapper runs this under `opera-cdp exec`, with the rendered sheet as argv[2])
// `--list` checks the boards overview (the app's root) instead of a Default board; one sheet serves both pages.
//
// Opens ONE pinboard board in a BACKGROUND target of the running Opera, hovers a card with a real Input event
// (the page renders its toolbar only on hover), and prints, per style rule of the sheet, how many elements its
// selector matches, plus the key geometry. The rule list is read from the sheet itself, so it cannot drift.
// Exit 0 every rule matched; 2 a rule matched 0 elements (Opera likely renamed a class); 3 no board renders the
// Default layout; 1 any other failure. Board URLs carry tokens: they stay inside this process, never printed.
import { readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";

// `--preview CANDIDATE.css`: count the CANDIDATE's rules instead, and print the layout before and after adopting it
// page-locally (document.adoptedStyleSheets: this tab only, nothing saved) at each PREVIEW_WIDTHS, so a style
// change is measured before the Opera restart that installs it.
const previewAt = process.argv.indexOf("--preview");
const preview = previewAt > 0 ? readFileSync(process.argv[previewAt + 1], "utf8") : null;
// `--shot DIR` (with --preview): also save `<before|after>-<width>.png` of the viewport, for a human to look at.
// `--dump`: print the page's element tree (tag, stable Mui*/pinboard-* classes, role, box), never its text.
const DUMP = process.argv.includes("--dump");
const DUMP_JS = `(() => { const out = []; const stable = (e) => [...e.classList].filter((c) => /^(Mui[A-Za-z]+-[a-zA-Z]+|pinboard-[a-z-]+)$/.test(c)).join(".");
  const walk = (e, d, path) => { if (d > 9 || e.closest(".pinboard-card > *")) return; const r = e.getBoundingClientRect(); if (r.width < 1 && r.height < 1 && d > 2) return;
    out.push("  ".repeat(d) + e.tagName.toLowerCase() + (stable(e) ? "." + stable(e) : "") + (e.getAttribute("role") ? "[role=" + e.getAttribute("role") + "]" : "") + (e.type ? "[type=" + e.type + "]" : "") + " " + path + " " + [r.x, r.y, r.width, r.height].map(Math.round).join(",") + (() => { const c = getComputedStyle(e); const f = [];
      if (c.position !== "static") f.push(c.position); for (const k of ["marginTop", "paddingTop", "paddingLeft", "gap"]) if (c[k] && c[k] !== "0px" && c[k] !== "normal") f.push(k + "=" + c[k]);
      if (c.backgroundColor !== "rgba(0, 0, 0, 0)") f.push("bg=" + c.backgroundColor); if (c.borderTopWidth !== "0px" || c.borderBottomWidth !== "0px") f.push("border=" + c.borderTopWidth + "/" + c.borderBottomWidth + " " + c.borderBottomColor);
      if (e.childElementCount === 0 || e.tagName === "BUTTON") f.push("color=" + c.color); return f.length ? " {" + f.join(" ") + "}" : ""; })());
    [...e.children].forEach((c, i) => walk(c, d + 1, path + ">" + (i + 1))); };
  walk(document.querySelector("#root"), 0, "#root"); return out.join("\\n"); })()`;
const shotAt = process.argv.indexOf("--shot");
const shotDir = shotAt > 0 ? process.argv[shotAt + 1] : null;
const css = preview ?? readFileSync(process.argv[2], "utf8");
const PREVIEW_WIDTHS = [1452, 1000];
const port = process.env.OPERA_CDP_PORT || "9222";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// The board is PICKED from `opera-pinboards boards --json` (no tokens): Default layout, most pins first.
// Only the edit page renders `main.default-layout` (a token-free /view/<id> page has no layout class, so
// the sheet's rules match nothing there; measured 2026-12-22), so the picked board's edit URL, which
// carries its token, is resolved by bookmarkId inside this process and never printed. opera-bookmarks
// 2.1+ masks tokens unless --unmasked; an older one has no such flag and does not mask.
// `--list`: check the boards overview (the app's root; no token in its URL) instead of a board.
const LIST = process.argv.includes("--list");
const LIST_URL = "https://pinboard.opera.com/";
const pickBoards = () => {
  const picked = JSON.parse(execFileSync("opera-pinboards", ["boards", "--json"], { encoding: "utf8" }))
    .filter((b) => b.layout === "default" && b.pins > 0)
    .sort((a, b) => b.pins - a.pins);
  if (!picked.length) { console.error("opera-pinboard-check: no Default-layout board with pins"); process.exit(3); }
  const ls = (extra) => JSON.parse(execFileSync("opera-bookmarks", ["ls", "pinboard", "--json", ...extra], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }));
  const plain = ls([]);
  const marks = plain.some((m) => String(m.url).includes("<token>")) ? ls(["--unmasked"]) : plain;
  const urls = picked
    .map((b) => marks.find((m) => m.id === b.bookmarkId)?.url)
    .filter((u) => typeof u === "string" && /^https:\/\/pinboard\.opera\.com\/edit\//.test(u));
  if (!urls.length) { console.error("opera-pinboard-check: no edit URL for the picked boards"); process.exit(3); }
  return urls;
};
const boards = LIST ? [LIST_URL] : pickBoards();

const ver = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
const ws = new WebSocket(ver.webSocketDebuggerUrl);
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
let id = 0; const pend = new Map();
ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id && pend.has(d.id)) { const { r, j } = pend.get(d.id); pend.delete(d.id); d.error ? j(new Error(d.error.message)) : r(d.result); } };
const send = (method, params = {}, sessionId) => new Promise((r, j) => { const i = ++id; pend.set(i, { r, j }); ws.send(JSON.stringify({ id: i, method, params, sessionId })); });

// In the page: the wall's geometry. header = the app bar's height; buttons = its buttons in DOM order as left:WxH (a hidden one reads 0:0x0); top/inset = the first card's offset from the
// viewport; gutter = the gap between the first two cards in a row. Every value is a pixel, rounded.
// The list page's cards are `.pinboard-card` (thumbnail = a background-image element, label `.pinboard-name`).
// One sheet serves both pages. A top-level rule that names only the OTHER page's marker belongs to that page: it is
// reported as `skip`, not as a 0 (a rule naming both markers, or neither, is shared and counted here).
const OWN = LIST ? ".pinboard-card" : "main.default-layout";
const OTHER = LIST ? "main.default-layout" : ".pinboard-card";
const CARD = LIST ? ".pinboard-card" : "main.default-layout .pinboard-item";
const LABEL = LIST ? ".pinboard-name" : ".item-link";
const GEOMETRY = `(() => {
  const cs = [...document.querySelectorAll('${CARD}')];
  const R = (e) => e.getBoundingClientRect(); const rs = cs.map(R); const top = Math.min(...rs.map((r) => Math.round(r.top)));
  const row = rs.filter((r) => Math.round(r.top) === top).sort((a, b) => a.left - b.left);
  const hist = (a) => { const h = {}; for (const v of a) h[v] = (h[v] || 0) + 1; return h; };
  const header = document.querySelector('header');
  return { cards: cs.length, columns: row.length, header: header ? Math.round(R(header).height) : null,
    buttons: header ? [...header.querySelectorAll('button')].map((b) => { const r = R(b), i = b.querySelector('svg'), q = i && R(i);
      const off = q && r.width ? '(' + [q.x + q.width / 2 - r.x - r.width / 2, q.y + q.height / 2 - r.y - r.height / 2].map((v) => Math.round(v * 2) / 2).join(',') + ')' : '';
      return Math.round(r.left) + ':' + Math.round(r.width) + 'x' + Math.round(r.height) + off; }) : null,
    headerBottom: header ? Math.round(R(header).bottom) : null,
    ...(() => { // legacy grays still painted, and the worst text contrast against its painted background (WCAG 2.x)
      const LEGACY = ['rgb(46, 46, 46)', 'rgb(62, 72, 82)'];
      const tag = (e) => e.tagName.toLowerCase() + [...e.classList].filter((c) => /^(Mui[A-Za-z]+-[a-zA-Z]+|pinboard-[a-z-]+)$/.test(c)).slice(0, 2).map((c) => '.' + c).join('') + (e.parentElement ? '<' + e.parentElement.tagName.toLowerCase() : '');
      const rgb = (c) => (c.match(/[\\d.]+/g) || []).map(Number);
      const lum = (c) => { const [r, g, b] = rgb(c).map((v) => v / 255).map((v) => v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
      const paint = (e) => { for (let a = e; a; a = a.parentElement) { const c = getComputedStyle(a).backgroundColor; const al = rgb(c)[3]; if (al === undefined || al >= 0.5) return c; } return getComputedStyle(document.body).backgroundColor; };
      const all = [...document.querySelectorAll('body *')].filter((e) => { const r = R(e); return r.width > 0 && r.height > 0 && !e.closest('${CARD}, .pinboard-example'); });
      const grays = {}; for (const e of all) { const c = getComputedStyle(e); for (const v of [c.backgroundColor, c.borderTopWidth !== '0px' ? c.borderTopColor : '', c.borderBottomWidth !== '0px' ? c.borderBottomColor : '']) if (LEGACY.includes(v)) { const at = v + ' ' + tag(e); grays[at] = (grays[at] || 0) + 1; } }
      let worst = null; for (const e of all) { if (getComputedStyle(e).opacity === '0' || e.type === 'checkbox' || e.type === 'radio') continue; // a native control a styled one hides
        if (![...e.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim()) && !(e.tagName === 'svg' && e.closest('button, a, [role=button]')) && e.tagName !== 'INPUT') continue; // a bare svg is a logo: exempt (WCAG 1.4.3)
        const fg = getComputedStyle(e).color, bg = paint(e); const [l1, l2] = [lum(fg), lum(bg)].sort((a, b) => b - a); const k = (l1 + 0.05) / (l2 + 0.05);
        if (!worst || k < worst.ratio) worst = { ratio: Math.round(k * 100) / 100, fg, bg, at: tag(e) }; }
      return { grays, contrast: worst, pageBg: getComputedStyle(document.body).backgroundColor }; })(),
    top, inset: row.length ? Math.round(row[0].left) : null, gutter: row.length > 1 ? Math.round(row[1].left - row[0].right) : null,
    cardWidth: hist(rs.map((r) => Math.round(r.width))), labelHeight: hist(cs.map((c) => Math.round(R(c.querySelector('${LABEL}') || c).height))),
    thumb: hist(cs.map((c) => { const t = c.querySelector('[style*="background-image"]'); return t ? Math.round(R(t).width) + 'x' + Math.round(R(t).height) : '-'; })) };
})()`;

// In the page: walk the sheet (nesting resolved by hand), count each rule's matches, measure the grid.
const PAGE = (sheetText) => `(() => {
  const sheet = new CSSStyleSheet(); sheet.replaceSync(${JSON.stringify(sheetText)});
  const split = (s) => { const out = []; let d = 0, cur = '';
    for (const ch of s) { if (ch === '(' || ch === '[') d++; if (ch === ')' || ch === ']') d--; if (ch === ',' && d === 0) { out.push(cur.trim()); cur = ''; } else cur += ch; }
    if (cur.trim()) out.push(cur.trim()); return out; };
  const resolve = (sel, parents) => parents.length === 0 ? split(sel) : split(sel).flatMap((s) => parents.map((p) => s.includes('&') ? s.replaceAll('&', ':is(' + p + ')') : ':is(' + p + ') ' + s));
  const live = (s) => s.replace(/:has\\(:(hover|focus-within|focus-visible|focus)\\)/g, '').replace(/::?(before|after)\\b/g, '').replace(/:(hover|focus-within|focus-visible|focus)\\b/g, '');
  const rows = [];
  const walk = (rules, parents, inMedia) => { for (const r of rules) {
    if (r.selectorText !== undefined) { const sels = resolve(r.selectorText, parents);
      if (!parents.length && r.selectorText.includes(${JSON.stringify(OTHER)}) && !r.selectorText.includes(${JSON.stringify(OWN)})) {
        rows.push({ rule: r.selectorText.replace(/\\s+/g, ' ').slice(0, 90), depth: 0, matches: 'skip' }); continue; }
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
    const ready = LIST ? "document.readyState === 'complete' && document.querySelector('.pinboard-card') ? 'list' : null"
      : "document.readyState === 'complete' && document.querySelector('main .pinboard-item') ? document.querySelector('main').className : null";
    for (let i = 0; i < 60 && !layout; i++) { await sleep(500); layout = await ev(ready); }
    await sleep(1500); if (!LIST) layout = await ev("document.querySelector('main')?.className");
    if (LIST && !layout) { console.error("opera-pinboard-check: the overview never rendered a .pinboard-card (redirected to a board?)"); code = 3; break; }
    if (!LIST && layout !== "default-layout") { await send("Target.closeTarget", { targetId }); targetId = null; continue; }
    const pt = await ev("(() => { const c = [...document.querySelectorAll('main .pinboard-item')].find((c) => { const q = c.getBoundingClientRect(); return q.top > 150 && q.bottom < innerHeight - 10; }); if (!c) return null; const q = c.getBoundingClientRect(); return [q.x + q.width / 2, q.y + q.height / 2]; })()");
    if (pt) { await send("Input.dispatchMouseEvent", { type: "mouseMoved", x: pt[0], y: pt[1] }, sessionId); await sleep(800); }
    if (DUMP) { console.log(await ev(DUMP_JS)); code = 0; break; }
    const res = await ev(PAGE(css));
    for (const r of res.rows) console.log(`${String(r.matches).padStart(5)}  ${r.depth ? "  " : ""}${r.rule}`);
    console.log(JSON.stringify(res.geometry));
    if (preview) {
      const shot = async (tag, w) => { if (!shotDir) return; const { data } = await send("Page.captureScreenshot", { format: "png" }, sessionId); writeFileSync(`${shotDir}/${tag}-${w}.png`, Buffer.from(data, "base64")); };
      const at = async (w, tag) => { await send("Emulation.setDeviceMetricsOverride", { width: w, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId); await sleep(700); await shot(tag, w); return ev(GEOMETRY); };
      const before = []; for (const w of PREVIEW_WIDTHS) before.push(await at(w, "before"));
      await ev(`(() => { const s = new CSSStyleSheet(); s.replaceSync(${JSON.stringify(preview)}); document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]; })()`);
      for (const [i, w] of PREVIEW_WIDTHS.entries()) console.log(`preview ${w}px\n  before ${JSON.stringify(before[i])}\n  after  ${JSON.stringify(await at(w, "after"))}`);
    }
    const zero = res.rows.filter((r) => r.matches <= 0);
    if (zero.length) { console.error(`opera-pinboard-check: ${zero.length} rule(s) matched nothing; Opera may have renamed a class`); code = 2; } else code = 0;
    break;
  }
  if (code === 1) { console.error("opera-pinboard-check: no bookmarked board renders the Default layout"); code = 3; }
} catch (e) { console.error(`opera-pinboard-check: ${e.message}`); code = 1; }
finally { if (targetId) await send("Target.closeTarget", { targetId }).catch(() => {}); ws.close(); }
// A board page makes the app queue its own thumbnail capture, which the next overview visit would upload over the
// board's real thumbnail: drop it (opera-pinboards 1.4.0+; ids only, idempotent).
if (!LIST) {
  try { execFileSync("opera-pinboards", ["thumbs", "clear-pending"], { stdio: ["ignore", "ignore", "pipe"] }); }
  catch (e) { console.error(`opera-pinboard-check: thumbs clear-pending failed; a queued capture may overwrite a thumbnail (${String(e.stderr || e.message).trim().split("\n")[0]})`); }
}
process.exit(code);

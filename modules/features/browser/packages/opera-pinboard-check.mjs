// opera-pinboard-check: the canary for the Pinboard User CSS (modules/features/browser/opera.nix); it changes no pin or board.
// usage: opera-pinboard-check [--help] [--list [--states]] [--preview CANDIDATE.css [--shot DIR]] [--dump]
//        (the wrapper runs this under `opera-cdp exec`, with the rendered sheet as argv[2]; --help opens nothing)
// `--list` checks the boards overview instead: grid, then list view and a no-match search (--states dumps them), and
// puts grid view and an empty search back (a row fails if not). It refuses while `thumbs pending` is not 0.
// Opens ONE board in a BACKGROUND target of the running Opera, and prints, per style rule of the sheet (each
// selector of a list on its own), how many elements it matches, the key geometry, then the v17 benchmark: one
// `BENCH PASS|FAIL` line per metric and width, real pointer and Tab events included.
// Exit 0 all pass; 2 a rule matched 0 elements (Opera likely renamed a class); 3 no Default board, or a capture is
// queued; 4 a benchmark row fails; 5 a row says WAIT (the page moved mid-run: re-run); 1 any other failure. Board
// URLs carry tokens: they never leave this process. PB_TRACE=1 logs navigation and a page snapshot per bench step.
import { readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";

if (process.argv.includes("--help") || process.argv.includes("-h")) {
  console.log(readFileSync(new URL(import.meta.url), "utf8").split("\n").filter((l) => l.startsWith("//")).slice(0, 11).map((l) => l.slice(3)).join("\n"));
  process.exit(0);
}

// `--preview CANDIDATE.css`: count the CANDIDATE's rules instead, and print the layout before and after adopting it
// page-locally (document.adoptedStyleSheets: this tab only, nothing saved) at each PREVIEW_WIDTHS, so a style
// change is measured before the Opera restart that installs it.
const previewAt = process.argv.indexOf("--preview");
const preview = previewAt > 0 ? readFileSync(process.argv[previewAt + 1], "utf8") : null;
// `--shot DIR` (with --preview): also save `<before|after>-<width>.png` of the viewport, for a human to look at.
// `--dump`: print the page's element tree (tag, stable Mui*/pinboard-* classes, role, box), never its text.
const DUMP = process.argv.includes("--dump");const DUMP_JS = `(() => { const out = []; const stable = (e) => [...e.classList].filter((c) => /^(Mui[A-Za-z]+-[a-zA-Z]+|pinboard-[a-z-]+)$/.test(c)).join(".");
  const walk = (e, d, path) => { if (d > 14 || e.closest("main .pinboard-item > *")) return; const r = e.getBoundingClientRect(); if (r.width < 1 && r.height < 1 && d > 2) return;
    out.push("  ".repeat(d) + e.tagName.toLowerCase() + (stable(e) ? "." + stable(e) : "") + (e.getAttribute("role") ? "[role=" + e.getAttribute("role") + "]" : "") + (e.type ? "[type=" + e.type + "]" : "") + " " + path + " " + [r.x, r.y, r.width, r.height].map(Math.round).join(",") + (() => { const c = getComputedStyle(e); const f = [];
      if (c.position !== "static") f.push(c.position); for (const k of ["marginTop", "paddingTop", "paddingLeft", "gap"]) if (c[k] && c[k] !== "0px" && c[k] !== "normal") f.push(k + "=" + c[k]);
      if (c.backgroundColor !== "rgba(0, 0, 0, 0)") f.push("bg=" + c.backgroundColor); if (c.borderTopWidth !== "0px" || c.borderBottomWidth !== "0px") f.push("border=" + c.borderTopWidth + "/" + c.borderBottomWidth + " " + c.borderBottomColor);
      if (e.childElementCount === 0 || e.tagName === "BUTTON") f.push("color=" + c.color); if (e.tagName === "path" && e.getAttribute("d")) f.push("d=" + e.getAttribute("d").slice(0, 16)); return f.length ? " {" + f.join(" ") + "}" : ""; })());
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
if (LIST) {
  let pending = "";
  try { pending = execFileSync("opera-pinboards", ["thumbs", "pending"], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }); }
  catch (e) { console.error(`opera-pinboard-check: thumbs pending failed (${String(e.stderr || e.message).trim().split("\n")[0]}); not opening the overview`); process.exit(3); }
  if (!/^0 pending\b/m.test(pending)) { console.error("opera-pinboard-check: an app thumbnail capture is queued; the overview would upload it. Run `opera-pinboards thumbs clear-pending` first"); process.exit(3); }
}
const boards = LIST ? [LIST_URL] : pickBoards();

const ver = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
const ws = new WebSocket(ver.webSocketDebuggerUrl);
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
let id = 0; const pend = new Map();
// PB_TRACE=1: navigation events and a page snapshot per bench step. A URL is compared, never printed (tokens).
const TRACE = !!process.env.PB_TRACE; let startPath = null; const t0 = Date.now();
const same = (u) => { try { return new URL(u).pathname === startPath; } catch { return null; } };
ws.onmessage = (m) => { const d = JSON.parse(m.data);
  if (TRACE && d.method?.startsWith("Page.") && /avigat/.test(d.method)) { const u = d.params.url ?? d.params.frame?.url;
    console.log(`TRACE +${Date.now() - t0}ms ${d.method}${d.params.frame?.parentId ? " (subframe)" : ""} same-path ${same(u)}${d.params.navigationType ? " " + d.params.navigationType : ""}`); }
  if (d.id && pend.has(d.id)) { const { r, j } = pend.get(d.id); pend.delete(d.id); d.error ? j(new Error(d.error.message)) : r(d.result); } };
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
  const live = (s) => s.replace(/:has\\(:(hover|active|focus-within|focus-visible|focus)\\)/g, '').replace(/::?(before|after)\\b/g, '').replace(/:(hover|active|focus-within|focus-visible|focus)\\b/g, '');
  const rows = [];
  const walk = (rules, parents, inMedia) => { for (const r of rules) {
    if (r.selectorText !== undefined) { const sels = resolve(r.selectorText, parents);
      if (!parents.length && r.selectorText.includes(${JSON.stringify(OTHER)}) && !r.selectorText.includes(${JSON.stringify(OWN)})) {
        rows.push({ rule: r.selectorText.replace(/\\s+/g, ' ').slice(0, 90), depth: 0, matches: 'skip' }); continue; }
      let n = 0; try { n = Math.min(...split(r.selectorText).map((part) => document.querySelectorAll(resolve(part, parents).map(live).join(', ')).length)); } catch (e) { n = -1; } // each selector of a list on its own: one dead hook is a 0
      rows.push({ rule: r.selectorText.replace(/\\s+/g, ' ').slice(0, 90), depth: parents.length ? 1 : 0, matches: n });
      if (r.cssRules) walk(r.cssRules, sels, inMedia);
    } else if (r.cssRules) walk(r.cssRules, parents, true);
  } };
  walk(sheet.cssRules, [], false);
  return { rows, geometry: ${GEOMETRY} };
})()`;

// The v17 benchmark: the plan's definition of done, one PASS/FAIL line per metric and width, measured on the sheet
// in force (the candidate's, under --preview). In-page probes are plain functions, serialised with their arguments.
const call = (ev, fn, ...args) => ev(`(${fn.toString()})(...${JSON.stringify(args)})`);
const BENCH_WIDTHS = [1452, 1000];
const COLUMN_WIDTHS = [1452, 1000, 800, 560]; // board: 3 from 900, 2 from 600, else 1; overview (--list): 2 from 600, else 1 (operator, 2026-12-30)
const DELETE_TRACE = process.env.PB_TRACE === "1"; // PB_TRACE=1 also prints the Delete probe's raw states
const BOARD_SCOPE = ["main.default-layout", ":has(.MuiCardMedia-root)"]; // where Share, Add tabs and the card menu may hide
// One source for every hook (hygiene NH-C-fact-twice, 2026-12-22): the icon paths the sheet hides (Share, Add tabs)
// are read from the sheet itself, and the floating buttons (Back, then Layout) from OPERA_PINBOARDS_THUMB_HIDE, which
// the wrapper exports from modules/features/browser/opera.nix.
const HIDDEN_HOOKS = Object.fromEntries([...new Set([...css.matchAll(/path\[d\^="([^"]+)"\]/g)].map((m) => m[0]))]
  .map((hook) => [`icon ${hook.slice(9, 17)}`, hook]).concat([["card menu", ".pinboard-menu-btn"]]));
const FAB_SELECTORS = (process.env.OPERA_PINBOARDS_THUMB_HIDE ?? "").split(/,\s*/).filter(Boolean);
if (!LIST && FAB_SELECTORS.length !== 2) { console.error("opera-pinboard-check: OPERA_PINBOARDS_THUMB_HIDE must list Back and Layout (the wrapper sets it)"); process.exit(1); }

// The Default board's Delete icon (operator, 2026-12-30): the page's ONE shared hover toolbar, shown on the hovered
// card. Never clicked (a delete is outward): its box, whether it sits in the card's top-right corner, what a pointer
// at its centre hits, and the toolbar's ancestry (stable classes and position only, no text), for a diagnosis.
function probeDelete(i) {
  const card = document.querySelectorAll("main.default-layout .pinboard-item")[i];
  const btn = document.querySelector("main.default-layout .remove-item-btn");
  const edit = document.querySelector("main.default-layout .edit-item-btn");
  const box = (e) => { const r = e.getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom].map(Math.round); };
  const shown = (e) => { if (!e) return false; const r = e.getBoundingClientRect(); if (r.width < 1 || r.height < 1) return false;
    for (let a = e; a; a = a.parentElement) { const c = getComputedStyle(a); if (c.visibility === "hidden" || +c.opacity === 0 || c.display === "none") return false; } return true; };
  const stable = (e) => [...e.classList].map((c) => (c.match(/Mui[A-Za-z]+-[a-zA-Z]+|pinboard-[a-z-]+|[a-z]+-item(-[a-z]+)?/) ?? [""])[0]).filter(Boolean).join(".");
  const chain = []; for (let a = btn, n = 0; a && n < 6; a = a.parentElement, n++) chain.push(a.tagName.toLowerCase() + (stable(a) ? "." + stable(a) : "") + "{" + getComputedStyle(a).position + "}");
  if (!btn || !card) return { btn: !!btn, card: !!card, chain };
  const b = box(btn), c = box(card), cx = (b[0] + b[2]) / 2, cy = (b[1] + b[3]) / 2, hit = document.elementFromPoint(cx, cy);
  return { b, c, size: [b[2] - b[0], b[3] - b[1]], inset: [b[1] - c[1], c[2] - b[2]], inside: b[0] >= c[0] && b[1] >= c[1] && b[2] <= c[2] && b[3] <= c[3],
    hit: !!hit && btn.contains(hit), hitAt: hit ? hit.tagName.toLowerCase() + (stable(hit) ? "." + stable(hit) : "") : null, shown: shown(btn), editShown: shown(edit),
    inCard: card.parentElement?.parentElement?.contains(btn) ?? false, owner: (() => { let w = btn; for (let n = 0; n < 4 && w; n++) w = w.parentElement; return [...document.querySelectorAll("main.default-layout .pinboard-item")].findIndex((x) => w?.contains(x)); })(), label: btn.getAttribute("aria-label") ?? btn.getAttribute("title"), chain };
}

// Every element whose box must not move: the cards, then the controls a pointer or the Tab key reaches.
function probeTargets(card) {
  scrollTo(0, 0);
  const vis = (e) => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && r.bottom > 0 && r.top < innerHeight && getComputedStyle(e).visibility !== "hidden"; };
  const cards = [...document.querySelectorAll(card)];
  const controls = [...document.querySelectorAll("header button, header input, .MuiGrid-container:has(> .MuiGrid-item .MuiInputBase-root) :is(button, input, [role=button])")].filter(vis);
  window.__pbAll = [...cards, ...controls]; window.__pbCard = card; window.__pbCount = cards.length;
  window.__pbBase = window.__pbAll.map((e) => { const r = e.getBoundingClientRect(); return [r.x, r.y + scrollY, r.width, r.height]; });
  return [...cards.filter(vis), ...controls].map((e) => { const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2, window.__pbAll.indexOf(e)]; });
}
function probeShift(focusIndex) {
  if (focusIndex >= 0) { const e = window.__pbAll[focusIndex]; const f = e.matches("button, input, a, [tabindex]") ? e : e.querySelector("button, input, a, [tabindex]"); f?.focus({ preventScroll: true }); }
  // a board edited elsewhere mid-run (a pin added or removed) moves every later card: that is no hover shift
  if (document.querySelectorAll(window.__pbCard).length !== window.__pbCount || window.__pbAll.some((e) => !e.isConnected)) return NaN;
  const d = window.__pbAll.reduce((s, e, i) => { const r = e.getBoundingClientRect(); const b = window.__pbBase[i]; return s + Math.abs(r.x - b[0]) + Math.abs(r.y + scrollY - b[1]) + Math.abs(r.width - b[2]) + Math.abs(r.height - b[3]); }, 0);
  if (focusIndex >= 0) document.activeElement?.blur();
  return Math.round(d * 10) / 10;
}
// The page in force, at this width: chrome above the wall, columns, controls reachable, and the floating buttons.
function probePage(card, list, fabSel) {
  scrollTo(0, 0);
  const R = (e) => e.getBoundingClientRect();
  const vis = (e) => !!e && R(e).width > 0 && R(e).height > 0 && getComputedStyle(e).visibility !== "hidden";
  const cs = [...document.querySelectorAll(card)]; const rs = cs.map(R);
  const top = Math.min(...rs.map((r) => Math.round(r.top)));
  const gap = parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--tw-gap")) || 0;
  const header = document.querySelector("header");
  const fabs = list ? [] : [...document.querySelectorAll("header button")].filter(vis);
  const wrap = header?.parentElement;
  const hit = (a, b) => Math.max(0, Math.min(a.right, b.right) - Math.max(a.left, b.left)) * Math.max(0, Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top));
  const rgb = (c) => (c.match(/[\d.]+/g) || []).map(Number);
  const lum = (c) => { const [r, g, b] = rgb(c).map((v) => v / 255).map((v) => v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
  const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return Math.round((x + 0.05) / (y + 0.05) * 100) / 100; };
  const atTop = fabs.map((b) => { const r = R(b); const at = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
    const icon = b.querySelector("path") || b.querySelector("svg");
    return { size: Math.round(r.width) + "x" + Math.round(r.height), inside: r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight,
      onTop: !!at && b.contains(at), overlap: Math.round(rs.reduce((s, q) => s + hit(r, q), 0)), focusable: b.tabIndex >= 0 && !b.disabled,
      contrast: icon ? ratio(getComputedStyle(icon).color, getComputedStyle(b).backgroundColor) : 0 }; });
  scrollTo(0, document.scrollingElement.scrollHeight);
  const atEnd = fabs.map((b) => Math.round(cs.reduce((s, c) => s + hit(R(b), R(c)), 0)));
  const wrapTopAtEnd = wrap ? Math.round(R(wrap).top) : null;
  scrollTo(0, 0);
  const row = rs.filter((r) => Math.round(r.top) === top);
  const reach = list
    ? { New: vis(header?.querySelector("button")), search: vis(document.querySelector(".MuiGrid-container input")),
        sort: [...document.querySelectorAll(".MuiGrid-container .MuiInputBase-root")].filter(vis).length >= 2,
        "view toggle": [...document.querySelectorAll(".MuiButtonGroup-grouped")].filter(vis).length >= 2 }
    : { Back: vis(document.querySelector(fabSel[0])), Layout: vis(document.querySelector(fabSel[1])) };
  // the scrollbar of whatever scrolls the wall (the document or an inner box), so insets are visible ones
  const sbw = (() => {
    let s = cs[0]?.parentElement; while (s && s !== document.documentElement && !(/(auto|scroll)/.test(getComputedStyle(s).overflowY) && s.scrollHeight > s.clientHeight)) s = s.parentElement;
    s = s || document.documentElement; const r = s === document.documentElement ? { right: innerWidth, left: 0 } : R(s);
    return r.right - (r.left + s.clientLeft + s.clientWidth); })();
  return { top, gap, headerH: header ? Math.round(R(header).height) : 0, headerBg: header ? getComputedStyle(header).backgroundColor : null,
    columns: row.length, reach, fabs: atTop, fabsAtEnd: atEnd, wrapTopAtEnd,
    sb: Math.round(sbw), gutter: row.length > 1 ? Math.round(row.sort((a, b) => a.left - b.left)[1].left - row[0].right) : null,
    // each floating button's distance to its two nearest visible edges: [top, left] and [top, right of the usable area]
    fabIns: fabs.length === 2 ? (() => { const [a, b] = fabs.map(R).sort((p, q) => p.left - q.left); 
      return [a.top, a.left, b.top, innerWidth - sbw - b.right].map((v) => Math.round(v * 2) / 2); })() : null,
    wall: rs.length ? [Math.round(Math.min(...rs.map((r) => r.left))), Math.round(Math.max(...rs.map((r) => r.right)))] : null, vw: innerWidth,
    fabX: fabs.map((b) => Math.round(R(b).left) + ".." + Math.round(R(b).right)).join(" ") };
}
// After a Tab press: is the focused element a header button, does it match :focus-visible, and how well does its
// outline read against the page (0 when it draws none)?
function probeFocusRing() {
  const a = document.activeElement; if (!a || a === document.body) return null;
  const c = getComputedStyle(a);
  const rgb = (v) => (v.match(/[\d.]+/g) || []).map(Number);
  const lum = (v) => { const [r, g, b] = rgb(v).map((x) => x / 255).map((x) => x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
  const drawn = c.outlineStyle !== "none" && parseFloat(c.outlineWidth) > 0;
  const [x, y] = [lum(c.outlineColor), lum(getComputedStyle(document.body).backgroundColor)].sort((p, q) => q - p);
  return { fab: !!a.closest("header") && a.tagName === "BUTTON", visible: a.matches(":focus-visible"), ring: drawn ? Math.round((x + 0.05) / (y + 0.05) * 100) / 100 : 0 };
}
// A board thumbnail's header band: rows at the top of the image that are one flat gray (the app bar, captured).
// The CDN sends no CORS header, so a page canvas would be tainted: Node fetches the bytes, the page decodes data URLs.
function probeThumbUrls() {
  return [...document.querySelectorAll('.pinboard-card [style*="background-image"]')].map((e) => (getComputedStyle(e).backgroundImage.match(/url\("?(.*?)"?\)/) || [])[1]).filter(Boolean);
}
function probeBands(urls) {
  return Promise.all(urls.map((u) => new Promise((ok) => { if (!u) return ok(-1); const img = new Image();
    img.onerror = () => ok(-1);
    img.onload = () => { try { const c = document.createElement("canvas"); c.width = img.naturalWidth; c.height = img.naturalHeight; const x = c.getContext("2d"); x.drawImage(img, 0, 0);
      const h = Math.ceil(c.height / 4); const d = x.getImageData(0, 0, c.width, h).data; let band = 0;
      for (let y = 0; y < h; y++) { let s = 0, s2 = 0; const x0 = Math.floor(c.width / 10), x1 = c.width - x0; for (let i = x0; i < x1; i++) { const o = (y * c.width + i) * 4; const l = 0.2126 * d[o] + 0.7152 * d[o + 1] + 0.0722 * d[o + 2]; s += l; s2 += l * l; }
        const n = x1 - x0, m = s / n, sd = Math.sqrt(Math.max(0, s2 / n - m * m)); if (sd < 3 && m > 10 && m < 80) band++; else break; }
      ok(band); } catch { ok(-1); } };
    img.src = u; })));
}

async function bench(ev, sessionId, rows) {
  const out = []; const row = (metric, at, pass, detail) => out.push({ metric, at, pass, detail });
  const mark = async (step) => { if (!TRACE) return; const s = await call(ev, (c) => ({ path: location.pathname, main: document.querySelector("main")?.className ?? null,
    cards: document.querySelectorAll(c).length, overview: !!document.querySelector(".pinboard-card, .pinboard-list-item"), focus: document.activeElement?.tagName.toLowerCase() ?? null,
    nav: (window.__pbNav ?? []).splice(0) }), CARD);
    console.log(`TRACE +${Date.now() - t0}ms ${step}: same-path ${s.path === startPath}, main ${s.main}, cards ${s.cards}, overview ${s.overview}, focus ${s.focus}${s.nav.length ? ", history " + JSON.stringify(s.nav) : ""}`); };
  if (TRACE) await call(ev, () => { window.__pbNav = []; for (const k of ["pushState", "replaceState"]) { const f = history[k].bind(history);
    history[k] = (st, t, u) => { window.__pbNav.push(k + " " + (new Error().stack.split("\n").slice(2, 4).map((l) => l.trim().slice(0, 60)).join(" < "))); return f(st, t, u); }; }
    addEventListener("popstate", () => window.__pbNav.push("popstate")); });
  await mark("bench start");
  const width = async (w) => { await send("Emulation.setDeviceMetricsOverride", { width: w, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId); await sleep(700); };
  // real input: :hover needs a pointer, and :focus-visible matches reliably only after a key press
  const mouse = (x, y) => send("Input.dispatchMouseEvent", { type: "mouseMoved", x, y }, sessionId);
  const tab = async () => { for (const type of ["keyDown", "keyUp"]) await send("Input.dispatchKeyEvent", { type, key: "Tab", code: "Tab", windowsVirtualKeyCode: 9 }, sessionId); };
  for (const w of COLUMN_WIDTHS) { await width(w); const p = await call(ev, probePage, CARD, LIST, FAB_SELECTORS);
    if (!LIST) { const fi = p.fabIns; // operator, 2026-12-22: the same top/side space for both buttons, on every screen
      row("button insets equal", w, !!fi && fi.every((v) => v === fi[0]), fi ? `left button top/left ${fi[0]}/${fi[1]}px, right button top/right ${fi[2]}/${fi[3]}px` : "buttons missing"); }
    const want = !LIST && w >= 900 ? 3 : w >= 600 ? 2 : 1; row("columns", w, p.columns === want, `${p.columns} (want ${want})`); }
  // the tab can leave the board mid-run (seen 2 of 14 runs, both within minutes of an Opera relaunch; cause not
  // found): every later row would measure another page, so they report WAIT instead of FAIL
  const left = () => LIST ? false : call(ev, (p, c) => location.pathname !== p || !document.querySelector(c), startPath, CARD);
  for (const w of BENCH_WIDTHS) {
    await width(w); await mark(`width ${w}`);
    if (await left()) { row("the board stayed open", w, "wait", "the tab left the board during the run: re-run"); break; }
    const p = await call(ev, probePage, CARD, LIST, FAB_SELECTORS);
    if (!LIST) row("chrome above the wall", w, p.headerH === 0 && p.top <= 2 * p.gap && p.headerBg === "rgba(0, 0, 0, 0)", `header ${p.headerH}px, background ${p.headerBg}, first card at ${p.top}px (one gutter = 2 x --tw-gap = ${2 * p.gap}px)`);
    const targets = await call(ev, probeTargets, CARD); let focus = 0;
    for (const [, , i] of targets) focus += await call(ev, probeShift, i);
    await mark(`${w} after the focus pass`);
    row("layout shift on focus", w, Number.isNaN(focus) ? "wait" : focus === 0, Number.isNaN(focus) ? "the board changed during the pass: re-run" : `${targets.length} targets: ${Math.round(focus)}px`);
    let hover = 0; await call(ev, probeTargets, CARD);
    for (const [n, [x, y, i]] of targets.entries()) { await mouse(x, y); await sleep(250); const d = await call(ev, probeShift, -1); hover += d;
      if (TRACE && (Number.isNaN(d) || d)) await mark(`${w} hover target ${n} (${i >= 0 ? "card/control #" + i : "?"}) at ${Math.round(x)},${Math.round(y)}: shift ${d}`); }
    await mouse(1, 1); await sleep(250); await mark(`${w} after the hover pass`);
    if (await left()) { row("the board stayed open", w, "wait", "the tab left the board during the hover pass: re-run"); break; }
    row("layout shift on hover", w, Number.isNaN(hover) ? "wait" : hover === 0, Number.isNaN(hover) ? "the board changed during the pass: re-run" : `${targets.length} targets, a real pointer on each: ${Math.round(hover)}px`);
    if (!LIST) {
      // Delete on the hovered card: pointer on the card's centre, then on the icon itself (a toolbar that leaves on
      // the card's mouseleave would vanish there), then away. The app's own hover logic decides; never clicked.
      const c0 = await call(ev, () => { const r = document.querySelector("main.default-layout .pinboard-item").getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; });
      // the app shows and hides the toolbar after a delay: poll (100 ms steps, 2 s cap) and keep how long it took
      const settle = async (want) => { let s; for (let t = 0; t <= 2000; t += 100) { s = await call(ev, probeDelete, 0); if (!!s.shown === want) return { ...s, ms: t }; await sleep(100); } return { ...s, ms: null }; };
      await mouse(c0[0], c0[1]); const onCard = await settle(true);
      if (onCard.b) await mouse((onCard.b[0] + onCard.b[2]) / 2, (onCard.b[1] + onCard.b[3]) / 2);
      if (DELETE_TRACE) { const tl = []; for (let t = 0; t <= 1500; t += 100) { const s = await call(ev, probeDelete, 0); tl.push(`${t}:${s.shown ? "card" + s.owner + "@" + (s.b ? s.b[1] : "?") : "-"}`); await sleep(100); } console.log(`TIMELINE ${w} ${tl.join(" ")}`); }
      await sleep(600); const onIcon = await call(ev, probeDelete, 0); await mouse(1, 1); const away = await settle(false);
      if (DELETE_TRACE) console.log(`DELETE ${w} ${JSON.stringify({ onCard, onIcon, away })}`);
      // judged on the hovered card; a synthetic hover in a background tab does not always start the app's timer
      // (measured 2026-12-30: the same run showed it once and not at all the next), so no toolbar is a WAIT.
      // Whether it stays with the pointer on the icon, and hides at rest, is reported, not failed.
      const d = onCard; const minSide = d.size ? Math.min(...d.size) : 0;
      row("delete icon on hover", w, !d.shown ? "wait" : d.owner === 0 && d.hit && d.inside && minSide >= 24 && !d.editShown,
        !d.shown ? `the app showed no toolbar within 2 s of a hover: re-run` : `card ${d.owner} after ${d.ms} ms, ${d.size.join("x")}px, top/right inset ${d.inset.join("/")}px, inside ${d.inside}, hit ${d.hit ? "the button" : d.hitAt}, Edit shown ${d.editShown}; pointer on the icon: ${onIcon.shown ? "card " + onIcon.owner : "gone"}; at rest: ${away.shown ? "still shown" : "hidden after " + away.ms + " ms"}`); }
    const named = Object.entries(p.reach); row("function reachable", w, named.every(([, v]) => v), named.map(([k, v]) => `${k} ${v ? "ok" : "MISSING"}`).join(", "));
    if (!LIST) {
      // the buttons float over the wall's top corners (operator, 2026-12-22: no side rails), so overlap is reported,
      // not failed; they must stay on top of it, inside the viewport, and the bar at 0 to the end of scroll
      const f = p.fabs; const ok = f.length === 2 && f.every((b) => b.size === "40x40" && b.inside && b.onTop) && p.wrapTopAtEnd === 0;
      const gut = 2 * p.gap, ins = p.wall ? [p.top, p.wall[0], p.vw - p.sb - p.wall[1]] : [];
      row("outer inset = gutter", w, ins.length === 3 && ins.every((v) => v === gut) && p.gutter === gut, `top/left/right ${ins.join("/")}px, gutter ${p.gutter}px (want ${gut})`);
      row("floating buttons", w, ok, `${f.length} buttons ${f.map((b) => b.size).join("/")}, inside ${f.every((b) => b.inside)}, on top ${f.every((b) => b.onTop)}, overlap ${f.map((b) => b.overlap).join("/")}px at scroll 0, ${p.fabsAtEnd.join("/")}px at the end, bar top ${p.wrapTopAtEnd}px at the end; buttons x ${p.fabX}, wall x ${p.wall?.join("..")} in ${p.vw}px`);
      row("buttons focusable", w, f.length === 2 && f.every((b) => b.focusable), `${f.filter((b) => b.focusable).length}/2 in the tab order`);
      // Tab resumes from the last focused element: start it at the top of the page, as a fresh load would
      await call(ev, () => { const s = document.createElement("span"); s.tabIndex = -1; document.body.prepend(s); s.focus(); s.remove(); }); const rings = [];
      for (let i = 0; i < 12 && rings.filter((r) => r?.fab).length < 2; i++) { await tab(); rings.push(await call(ev, probeFocusRing)); }
      const fr = rings.filter((r) => r?.fab);
      row("buttons by Tab, with a ring", w, fr.length === 2 && fr.every((r) => r.visible && r.ring >= 3),
        `${fr.length}/2 reached in ${rings.length} Tab presses, focus-visible ${fr.every((r) => r.visible)}, ring contrast ${fr.map((r) => r.ring + ":1").join(", ")}`);
      await call(ev, () => { document.activeElement?.blur(); }); await mark(`${w} after the Tab pass`);
      row("icon contrast (>= 3:1)", w, f.length > 0 && f.every((b) => b.contrast >= 3), f.map((b) => b.contrast + ":1").join(", "));
    }
    const g = await ev(GEOMETRY);
    row("text contrast (>= 4.5:1)", w, (g.contrast?.ratio ?? 99) >= 4.5, `${g.contrast?.ratio}:1`);
    row("legacy grays", w, Object.keys(g.grays).length === 0, `${Object.keys(g.grays).length}`);
  }
  await width(1452);
  // one source: every colour or size literal lives in the token block; an @media prelude cannot read a token
  const body = css.replace(/\/\*[\s\S]*?\*\//g, "").replace(/^\s*--[\w-]+:[^;]*;/gm, "").replace(/^html \{[\s\S]*?^\}/gm, "").replace(/@media[^{]*\{/g, "");
  const lits = [...body.matchAll(/#[0-9a-fA-F]{3,8}\b|rgba?\(\s*\d[^)]*\)|(?<![\w.-])\d*\.?\d+(px|em|rem|s|ms)(?![\w-])/g)].map((m) => m[0]);
  row("tokens (literals outside the token block)", "sheet", lits.length === 0, lits.length ? lits.join(" ") : "0");
  // a control may hide only inside the Default board or a grid card: Dense, Spacious and list view keep it
  const blocks = css.split(/\n(?=\S)/);
  const scoped = Object.entries(HIDDEN_HOOKS).map(([k, hook]) => { const bs = blocks.filter((b) => b.includes(hook));
    return [k, bs.length > 0 && bs.every((b) => BOARD_SCOPE.some((s) => b.split("\n")[0].includes(s) || b.includes(`${s} ${hook}`)))]; });
  row("hidden only where it is safe", "sheet", scoped.every(([, v]) => v), scoped.map(([k, v]) => `${k} ${v ? "scoped" : "LEAKS"}`).join(", "));
  const native = rows.filter((r) => !r.depth && r.rule !== "html" && !/main\.default-layout|\.pinboard-card/.test(r.rule));
  row("Dense/Spacious native", "sheet", native.length === 0, native.length ? native.map((r) => r.rule).join(" | ") : "every rule scoped to Default or the overview");
  // as-code: rename every page hook the sheet keys on; the rules that named one must drop to 0 (exit 2)
  const renamed = css.replaceAll("pinboard-menu-btn", "pinboard-menu-btn-renamed").replaceAll('d^="m', 'd^="zz').replaceAll('d^="M', 'd^="ZZ');
  const zeroAfter = (await ev(PAGE(renamed))).rows.filter((r) => r.matches === 0).length;
  row("a renamed hook fails the canary", "sheet", zeroAfter > 0, `${zeroAfter} rule(s) drop to 0`);
  if (LIST) {
    const data = await Promise.all((await call(ev, probeThumbUrls)).map(async (u) => { try { const r = await fetch(u); if (!r.ok) return null;
      return `data:${r.headers.get("content-type") || "image/png"};base64,${Buffer.from(await r.arrayBuffer()).toString("base64")}`; } catch { return null; } }));
    const b = await call(ev, probeBands, data); const bad = b.filter((v) => v !== 0);
    row("thumbnail header band", "served", b.length > 0 && bad.length === 0, `${b.length} thumbnails, band rows ${b.join("/")} (-1 = unreadable)`); }
  for (const r of out) console.log(`BENCH ${r.pass === "wait" ? "WAIT" : r.pass ? "PASS" : "FAIL"}  ${String(r.at).padEnd(6)} ${r.metric}: ${r.detail}`);
  waits = out.filter((r) => r.pass === "wait").length;
  return out.filter((r) => r.pass === false).length;
}

// The overview's other two states, list view and a search that matches nothing: each is visited, measured (rule
// matches, grays, contrast, the view toggle's reach, the empty-search message) and, with --states, dumped. Both are
// then put back (grid view, empty search): the view choice persists, so the operator's own overview must end as it
// began. A background tab acts on no real click, so the view switch is the button's own click() and the search field
// takes focus from the page; the text still goes in as input, and the search runs on Enter (it is a form).
const STATES = process.argv.includes("--states");
async function states(ev, sessionId, sheet) {
  const key = async (k, code, vk) => { for (const type of ["keyDown", "keyUp"]) await send("Input.dispatchKeyEvent", { type, key: k, code, windowsVirtualKeyCode: vk }, sessionId); };
  const search = 'input[type="search"], input[placeholder]';
  const grid = () => call(ev, () => document.querySelectorAll(".pinboard-card:has(.MuiCardMedia-root)").length);
  const view = async (i, done) => { for (let n = 0; n < 3 && !(await done()); n++) { await call(ev, (k) => { [...document.querySelectorAll(".MuiButtonGroup-grouped")][k]?.click(); }, i); await sleep(1500); } return done(); };
  const toGrid = () => view(0, grid);
  const measure = async (name) => { const at = [];
    for (const w of BENCH_WIDTHS) { await send("Emulation.setDeviceMetricsOverride", { width: w, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId); await sleep(700);
      at.push({ ...(await measureAt(name)), name: `${name} @${w}` }); }
    return at; };
  const measureAt = async (name) => { const res = await ev(PAGE(sheet));
    const extra = await call(ev, () => { const g = [...document.querySelectorAll(".MuiButtonGroup-grouped")].map((b) => b.getBoundingClientRect());
      const c = document.querySelector(".MuiContainer-root:has(.MuiButtonGroup-root)"); const m = c ? getComputedStyle(c, "::after").content : "none";
      return { toggleIn: g.length === 2 && g.every((r) => r.left >= 0 && r.right <= document.documentElement.clientWidth && r.top >= 0 && r.bottom <= innerHeight),
        toggleX: g.map((r) => Math.round(r.left) + ".." + Math.round(r.right)).join(" "), vw: document.documentElement.clientWidth,
        message: m && m !== "none" && m !== "normal" ? m : null, items: document.querySelectorAll(".pinboard-list-item").length }; });
    if (STATES) { console.log(`STATE ${name} @${innerWidth}`); console.log(await ev(DUMP_JS)); }
    return { name, rows: res.rows, geometry: res.geometry, ...extra }; };
  const out = {};
  if (!(await grid())) { console.log("STATE the overview opened in list view: grid view put back first"); await toGrid(); }
  try {
    if (await view(1, async () => (await call(ev, () => document.querySelectorAll(".pinboard-list-item").length)) > 0)) out.list = await measure("list view");
    await toGrid();
    if (await call(ev, (s) => { const e = document.querySelector(s); e?.focus(); return !!e && document.activeElement === e; }, search)) {
      await send("Input.insertText", { text: "zzqx no such board 0" }, sessionId); await key("Enter", "Enter", 13); await sleep(1500);
      const left = () => call(ev, () => document.querySelectorAll(".pinboard-card, .pinboard-list-item").length);
      if (await left()) { await call(ev, (s) => { document.querySelector(s)?.form?.requestSubmit(); }, search); await sleep(1500); }
      if (!(await left())) out.empty = await measure("empty search"); }
  } finally {
    // React owns the field's value: set it through the native setter and tell React with an input event, then submit
    for (let i = 0; i < 3 && await call(ev, (s) => !!document.querySelector(s)?.value, search); i++) {
      await call(ev, (s) => { const e = document.querySelector(s); Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(e, "");
        e.dispatchEvent(new Event("input", { bubbles: true })); e.form?.requestSubmit(); }, search); await sleep(1500); }
    await toGrid();
    out.restored = { search: await call(ev, (s) => document.querySelector(s)?.value ?? null, search), grid: await grid() };
    console.log("STATE restored: search", JSON.stringify(out.restored.search), "grid cards", out.restored.grid);
  }
  return out;
}

let targetId; let code = 1; let waits = 0;
try {
  for (const url of boards) {
    ({ targetId } = await send("Target.createTarget", { url, background: true }));
    const { sessionId } = await send("Target.attachToTarget", { targetId, flatten: true });
    const ev = async (e) => (await send("Runtime.evaluate", { expression: e, returnByValue: true, awaitPromise: true }, sessionId)).result.value;
    await send("Emulation.setDeviceMetricsOverride", { width: 1452, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId);
    let layout = null;
    const ready = LIST ? `document.readyState === 'complete' && document.querySelector('${STATES ? ".MuiButtonGroup-grouped" : ".pinboard-card"}') ? 'list' : null`
      : "document.readyState === 'complete' && document.querySelector('main .pinboard-item') ? document.querySelector('main').className : null";
    for (let i = 0; i < 60 && !layout; i++) { await sleep(500); layout = await ev(ready); }
    await sleep(1500); if (!LIST) layout = await ev("document.querySelector('main')?.className");
    if (LIST && !layout) { console.error("opera-pinboard-check: the overview never rendered a .pinboard-card (redirected to a board?)"); code = 3; break; }
    if (!LIST && layout !== "default-layout") { await send("Target.closeTarget", { targetId }); targetId = null; continue; }
    startPath = await ev("location.pathname"); if (TRACE) await send("Page.enable", {}, sessionId);
    const pt = await ev("(() => { const c = [...document.querySelectorAll('" + CARD + "')].find((c) => { const q = c.getBoundingClientRect(); return q.top > 40 && q.bottom < innerHeight - 10; }); if (!c) return null; const q = c.getBoundingClientRect(); return [q.x + q.width / 2, q.y + q.height / 2]; })()");
    if (pt) { await send("Input.dispatchMouseEvent", { type: "mouseMoved", x: pt[0], y: pt[1] }, sessionId); await sleep(800); }
    if (DUMP) { console.log(await ev(DUMP_JS)); code = 0; break; }    const res = await ev(PAGE(css));
    for (const r of res.rows) console.log(`${String(r.matches).padStart(5)}  ${r.depth ? "  " : ""}${r.rule}`);
    console.log(JSON.stringify(res.geometry));
    if (preview) {
      const shot = async (tag, w) => { if (!shotDir) return; const { data } = await send("Page.captureScreenshot", { format: "png" }, sessionId); writeFileSync(`${shotDir}/${tag}-${w}.png`, Buffer.from(data, "base64")); };
      const at = async (w, tag) => { await send("Emulation.setDeviceMetricsOverride", { width: w, height: 900, deviceScaleFactor: 2, mobile: false }, sessionId); await sleep(700); await shot(tag, w); return ev(GEOMETRY); };
      const before = []; for (const w of PREVIEW_WIDTHS) before.push(await at(w, "before"));
      await ev(`(() => { const s = new CSSStyleSheet(); s.replaceSync(${JSON.stringify(preview)}); document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]; })()`);
      for (const [i, w] of PREVIEW_WIDTHS.entries()) console.log(`preview ${w}px\n  before ${JSON.stringify(before[i])}\n  after  ${JSON.stringify(await at(w, "after"))}`);
    }
    let fails = await bench(ev, sessionId, res.rows);
    let zero = res.rows.map((r, i) => [r, i]).filter(([r]) => r.matches <= 0);
    if (LIST) { // the overview is three states: a rule is dead only when none of them matches it
      const st = await states(ev, sessionId, css); const seen = [...(st.list ?? []), ...(st.empty ?? [])];
      zero = zero.filter(([, i]) => seen.every((s) => s.rows[i].matches <= 0));
      for (const r of res.rows.map((r, i) => [r, i]).filter(([r, i]) => r.matches === 0 && !zero.some(([, j]) => j === i)))
        console.log(`  other state: ${r[0].rule} matches ${seen.map((s) => `${s.rows[r[1]].matches} in ${s.name}`).join(", ")}`);
      const rows = []; const row = (metric, pass, detail) => rows.push([metric, pass, detail]);
      for (const [state, all] of [["list view", st.list], ["empty search", st.empty]]) {
        row(`${state}: reached`, !!all, all ? `${all[0].items} list rows` : "could not switch to it");
        for (const s of all ?? []) { const name = s.name;
        row(`${name}: view toggle on screen`, s.toggleIn, `buttons x ${s.toggleX} in ${s.vw}px`);
        row(`${name}: legacy grays`, Object.keys(s.geometry.grays).length === 0, `${Object.keys(s.geometry.grays).length}${Object.keys(s.geometry.grays).length ? ": " + Object.keys(s.geometry.grays).join(", ") : ""}`);
        row(`${name}: text contrast (>= 4.5:1)`, (s.geometry.contrast?.ratio ?? 99) >= 4.5, `${s.geometry.contrast?.ratio}:1 at ${s.geometry.contrast?.at}`);
        if (state === "empty search") row(`${name}: says so`, !!s.message, s.message ?? "no message"); }
      }
      row("overview put back", st.restored.search === "" && st.restored.grid > 0, `search ${JSON.stringify(st.restored.search)}, grid cards ${st.restored.grid}`);
      for (const [m, p, d] of rows) console.log(`BENCH ${p ? "PASS" : "FAIL"}  states ${m}: ${d}`);
      fails += rows.filter(([, p]) => !p).length;
    }
    zero = zero.map(([r]) => r);
    if (zero.length) { console.error(`opera-pinboard-check: ${zero.length} rule(s) matched nothing; Opera may have renamed a class`); code = 2; }
    else if (fails) { console.error(`opera-pinboard-check: ${fails} benchmark row(s) FAIL`); code = 4; }
    else if (waits) { console.error(`opera-pinboard-check: ${waits} benchmark row(s) WAIT: the page moved during the run; re-run`); code = 5; } else code = 0;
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

// The flag model, shared by the service worker (toolbar icon) and the popup (the picker):
// ONE catalogue, ONE reader of the active mode, ONE drawing routine.
//
// - The catalogue: two built-in flags (Unprotected = DIRECT, Blocked) plus one per tunnel
//   declared in Nix (profiles.json, derived by activation from local.opera.vpn; never edited).
// - The active flag is read back from Chromium's effective proxy setting, so the extension
//   keeps no mode state of its own (chrome.proxy outranks the profile pref and the
//   --proxy-server launch flag; with nothing set by us, the profile pref's tunnel shows).
// - Every flag is a waving-flag emoji, so all share one shape and size: White 🏳️,
//   Blocked = 🏳️ tinted red, a tunnel = its exit country's flag (🏴 before one is known).

export const ECHO = "https://ifconfig.co/json";
// Blocked = a SOCKS proxy on a loopback port nothing listens on (profiles.json blockPort,
// from Nix): a single fixed proxy has no implicit DIRECT fallback, so every request fails.

const WHITE = "\u{1F3F3}\u{FE0F}";
const BLACK = "\u{1F3F4}";
const RED = "#d1242f";

export const flagOf = (iso) =>
  /^[A-Z]{2}$/.test(iso || "") ? String.fromCodePoint(...[...iso].map((c) => 0x1f1a5 + c.charCodeAt(0))) : BLACK;

export async function catalogue() {
  let cfg = {};
  try {
    const r = await fetch(chrome.runtime.getURL("profiles.json"), { cache: "no-store" });
    if (r.ok) cfg = await r.json();
  } catch (e) {
    cfg = {};
  }
  const list = [{ id: "direct", label: "Unprotected", kind: "direct" }];
  if (cfg.blockPort) list.push({ id: "blocked", label: "Blocked", kind: "block", port: cfg.blockPort });
  for (const t of cfg.tunnels || []) list.push({ id: t.id, label: t.label, kind: "socks", port: t.port });
  return list;
}

export function proxyValue(p) {
  if (p.kind === "direct") return { mode: "direct" };
  return { mode: "fixed_servers", rules: { singleProxy: { scheme: "socks5", host: "127.0.0.1", port: p.port } } };
}

// { flag, inControl }: flag is the catalogue entry the effective setting matches, or null.
export async function activeFlag(list) {
  const { value, levelOfControl } = await chrome.proxy.settings.get({});
  const inControl = levelOfControl.endsWith("by_this_extension");
  let match = null;
  if (value.mode === "direct") match = (p) => p.kind === "direct";
  const sp = value.mode === "fixed_servers" && value.rules && value.rules.singleProxy;
  if (sp && sp.host === "127.0.0.1") {
    match = (p) => p.kind !== "direct" && p.port === sp.port;
  }
  return { flag: (match && list.find(match)) || null, inControl };
}

// Health of each tunnel, written by the worker's check: { [id]: { cc, ok, bypassed, at } }.
export async function health() {
  return (await chrome.storage.local.get("health")).health || {};
}

// The look of a flag: { glyph, tint, grey, mark }. `active` = it is the chosen flag.
export function look(p, h, active) {
  if (!p) return { glyph: BLACK, grey: true, mark: "x" };
  if (p.kind === "direct") return { glyph: WHITE };
  if (p.kind === "block") return { glyph: WHITE, tint: RED };
  const s = h[p.id] || {};
  const glyph = flagOf(s.cc);
  if (!active) return { glyph, grey: true };
  if (s.ok === false) return { glyph, grey: true, mark: "x" }; // chosen, tunnel down: fails closed
  if (s.bypassed) return { glyph, mark: "!" };
  return { glyph };
}

// Draws a look onto a 2D context of size s. Greying is done per pixel (no ctx.filter
// dependency); the tint keeps the glyph's alpha, so the shape never changes.
export function draw(ctx, s, { glyph, tint, grey, mark }) {
  ctx.clearRect(0, 0, s, s);
  ctx.font = `${Math.round(s * 0.85)}px 'Apple Color Emoji'`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillText(glyph, s / 2, s / 2 + s * 0.06);
  if (tint) {
    ctx.globalCompositeOperation = "source-atop";
    ctx.globalAlpha = 0.85;
    ctx.fillStyle = tint;
    ctx.fillRect(0, 0, s, s);
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = "source-over";
  }
  if (grey) {
    const img = ctx.getImageData(0, 0, s, s);
    const d = img.data;
    for (let i = 0; i < d.length; i += 4) {
      const y = 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2];
      d[i] = d[i + 1] = d[i + 2] = y;
      d[i + 3] *= 0.55;
    }
    ctx.putImageData(img, 0, 0);
  }
  if (mark) {
    const r = s * 0.24, cx = s - r, cy = s - r;
    ctx.fillStyle = mark === "x" ? RED : "#bf8700";
    ctx.beginPath();
    ctx.arc(cx, cy, r, 0, 2 * Math.PI);
    ctx.fill();
    ctx.fillStyle = "#fff";
    ctx.font = `bold ${Math.round(r * 1.6)}px sans-serif`;
    ctx.fillText(mark === "x" ? "✕" : "!", cx, cy + r * 0.08);
  }
}

export function iconData(lk) {
  const imageData = {};
  for (const s of [16, 32]) {
    const ctx = new OffscreenCanvas(s, s).getContext("2d");
    draw(ctx, s, lk);
    imageData[s] = ctx.getImageData(0, 0, s, s);
  }
  return imageData;
}

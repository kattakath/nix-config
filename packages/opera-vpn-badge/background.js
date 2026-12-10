// VPN badge: asks one neutral IP echo, through Opera's own proxy, for the exit COUNTRY,
// and shows its FLAG as the toolbar icon (a red ✕ when the check fails); the tooltip says
// the country and when it was checked. The IP in the answer is never read, stored or shown.
// `alarms`: an MV3 service worker sleeps, so a timer cannot run. `proxy`: the click toggle.
//
// The flag is the country's emoji, drawn on an OffscreenCanvas: measured in this worker on
// macOS, Apple Color Emoji renders 🇵🇭 at 32 px with 341 of 417 inked pixels in colour
// (plain letters: 0), so no flag image set has to be bundled.
const ECHO = "https://ifconfig.co/json";

function icon(draw) {
  const imageData = {};
  for (const s of [16, 32]) {
    const ctx = new OffscreenCanvas(s, s).getContext("2d");
    draw(ctx, s);
    imageData[s] = ctx.getImageData(0, 0, s, s);
  }
  return chrome.action.setIcon({ imageData });
}

const flag = (iso) =>
  /^[A-Z]{2}$/.test(iso) ? String.fromCodePoint(...[...iso].map((c) => 0x1f1a5 + c.charCodeAt(0))) : "\u{1F310}";

function emoji(text) {
  return icon((ctx, s) => {
    ctx.font = `${Math.round(s * 0.85)}px 'Apple Color Emoji'`;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(text, s / 2, s / 2 + s * 0.06);
  });
}

function cross() {
  return icon((ctx, s) => {
    ctx.fillStyle = "#d1242f";
    ctx.beginPath();
    ctx.arc(s / 2, s / 2, s / 2, 0, 2 * Math.PI);
    ctx.fill();
    ctx.strokeStyle = "#fff";
    ctx.lineWidth = s / 8;
    ctx.lineCap = "round";
    ctx.beginPath();
    ctx.moveTo(s * 0.3, s * 0.3);
    ctx.lineTo(s * 0.7, s * 0.7);
    ctx.moveTo(s * 0.7, s * 0.3);
    ctx.lineTo(s * 0.3, s * 0.7);
    ctx.stroke();
  });
}

// DIRECT state: an exit in the HOME country means the traffic is not on the tunnel. The
// home country is a marker activation writes beside this file (home.json, resolved from a
// direct echo on the Mac; never in the repo). Read from the extension's own folder, so no
// permission is needed. No marker: this state is simply never shown.
async function homeCountry() {
  try {
    const r = await fetch(chrome.runtime.getURL("home.json"), { cache: "no-store" });
    return r.ok ? ((await r.json()).home || "").toUpperCase() : "";
  } catch (e) {
    return "";
  }
}

function bypassed() {
  return icon((ctx, s) => {
    ctx.fillStyle = "#bf8700";
    ctx.beginPath();
    ctx.arc(s / 2, s / 2, s / 2, 0, 2 * Math.PI);
    ctx.fill();
    ctx.fillStyle = "#fff";
    ctx.font = `bold ${Math.round(s * 0.75)}px sans-serif`;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText("!", s / 2, s / 2 + s * 0.04);
  });
}

// OFF state: a grey "off" disc. Drawn, like the others, so nothing is bundled.
function off() {
  return icon((ctx, s) => {
    ctx.fillStyle = "#6e7781";
    ctx.beginPath();
    ctx.arc(s / 2, s / 2, s / 2, 0, 2 * Math.PI);
    ctx.fill();
    ctx.fillStyle = "#fff";
    ctx.font = `bold ${Math.round(s * 0.4)}px sans-serif`;
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText("off", s / 2, s / 2 + s * 0.03);
  });
}

// The toggle is Chromium's own proxy API. An extension-controlled proxy outranks both the
// profile pref and the --proxy-server launch flag, so "off" = this extension sets DIRECT,
// and "on" = it clears its override and Opera falls back to the declared tunnel pref.
// The override persists across restarts on purpose: resetting it in onStartup would run
// after restored tabs had already loaded direct, while the icon claimed the VPN was on.
async function vpnOff() {
  const { value, levelOfControl } = await chrome.proxy.settings.get({});
  return levelOfControl === "controlled_by_this_extension" && value.mode === "direct";
}

chrome.action.onClicked.addListener(async () => {
  try {
    if (await vpnOff()) await chrome.proxy.settings.clear({ scope: "regular" });
    else await chrome.proxy.settings.set({ value: { mode: "direct" }, scope: "regular" });
  } catch (e) {
    await chrome.action.setTitle({ title: `VPN toggle FAILED: ${e.message}` });
    return;
  }
  await check();
});

async function check() {
  const at = new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  await chrome.action.setBadgeText({ text: "" });
  if (await vpnOff()) {
    await off();
    await chrome.action.setTitle({ title: `VPN OFF: Opera browses DIRECT. Click to turn the VPN on (${at})` });
    globalThis.lastState = { ok: false, off: true };
    return;
  }
  try {
    const r = await fetch(ECHO, { cache: "no-store", credentials: "omit" });
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    const { country, country_iso: iso } = await r.json();
    const cc = (iso || "").toUpperCase();
    const home = await homeCountry();
    if (home && cc === home) {
      await bypassed();
      await chrome.action.setTitle({ title: `VPN BYPASSED: the exit is your home country (${country || cc}), so this is DIRECT (checked ${at})` });
      globalThis.lastState = { ok: false, direct: true, cc };
      return;
    }
    await emoji(flag(cc));
    await chrome.action.setTitle({ title: `VPN exit: ${country || cc || "unknown"} (checked ${at}). Click to turn the VPN off` });
    globalThis.lastState = { ok: true, cc };
  } catch (e) {
    await cross();
    await chrome.action.setTitle({ title: `VPN check FAILED at ${at}: no answer through the proxy` });
    globalThis.lastState = { ok: false };
  }
}

chrome.runtime.onStartup.addListener(check);
chrome.runtime.onInstalled.addListener(check);
chrome.alarms.create("vpn-badge", { periodInMinutes: 5 });
chrome.alarms.onAlarm.addListener(check);

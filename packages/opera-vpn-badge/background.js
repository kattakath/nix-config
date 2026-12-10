// VPN badge, service worker: keeps the toolbar icon equal to the ACTIVE flag (flags.js).
// For a tunnel it asks one neutral IP echo, through Opera's own proxy, for the exit COUNTRY
// (the IP in the answer is never read, stored or shown) and records that tunnel's health.
// Permissions: `alarms` (an MV3 worker sleeps, so no timer), `proxy` (the flags), `storage`
// (last exit country + health, so the popup can draw tunnels that are not active).
import { ECHO, catalogue, activeFlag, health, look, iconData } from "./flags.js";

// The HOME country (activation writes home.json from a DIRECT echo on the Mac; never in the
// repo): an exit there means the tunnel is bypassed. No marker: never shown.
async function homeCountry() {
  try {
    const r = await fetch(chrome.runtime.getURL("home.json"), { cache: "no-store" });
    return r.ok ? ((await r.json()).home || "").toUpperCase() : "";
  } catch (e) {
    return "";
  }
}

async function check() {
  const at = new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  const list = await catalogue();
  const { flag: p, inControl } = await activeFlag(list);
  const h = await health();
  let title;
  if (!p) {
    title = "Opera's proxy matches no flag (set elsewhere). Pick a flag to take over.";
  } else if (p.kind === "direct") {
    title = `Unprotected: Opera browses DIRECT (${at})`;
  } else if (p.kind === "block") {
    title = `Blocked: every request fails (${at})`;
  } else {
    const prev = h[p.id] || {};
    try {
      const r = await fetch(ECHO, { cache: "no-store", credentials: "omit" });
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const { country, country_iso: iso } = await r.json();
      const cc = (iso || "").toUpperCase();
      const home = await homeCountry();
      const bypassed = Boolean(home && cc === home);
      h[p.id] = { cc, ok: true, bypassed, at };
      title = bypassed
        ? `${p.label}: BYPASSED, the exit is your home country (${country || cc}) (${at})`
        : `${p.label}: exit ${country || cc || "unknown"} (${at})`;
    } catch (e) {
      h[p.id] = { ...prev, ok: false, at };
      title = `${p.label}: NO answer through the tunnel; pages fail closed (${at})`;
    }
    await chrome.storage.local.set({ health: h });
  }
  if (!inControl && p) title += ". Note: another extension or a policy controls the proxy";
  await chrome.action.setIcon({ imageData: iconData(look(p, h, true)) });
  await chrome.action.setTitle({ title });
}

chrome.runtime.onStartup.addListener(check);
chrome.runtime.onInstalled.addListener(check);
chrome.proxy.settings.onChange.addListener(check);
chrome.alarms.create("vpn-badge", { periodInMinutes: 5 });
chrome.alarms.onAlarm.addListener(check);

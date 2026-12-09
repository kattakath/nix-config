// VPN badge: asks one neutral IP echo, through Opera's own proxy, for the exit COUNTRY.
// The IP in the answer is never read into a variable, stored or shown.
// `alarms` is the one permission: an MV3 service worker sleeps, so a timer cannot run.
const ECHO = "https://ifconfig.co/json";

async function check() {
  const at = new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  try {
    const r = await fetch(ECHO, { cache: "no-store", credentials: "omit" });
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
    const { country, country_iso: iso } = await r.json();
    const cc = (iso || "??").toUpperCase();
    await chrome.action.setBadgeBackgroundColor({ color: "#1a7f37" });
    await chrome.action.setBadgeText({ text: cc });
    await chrome.action.setTitle({ title: `VPN exit: ${country || cc} (checked ${at})` });
  } catch (e) {
    await chrome.action.setBadgeBackgroundColor({ color: "#d1242f" });
    await chrome.action.setBadgeText({ text: "✕" });
    await chrome.action.setTitle({ title: `VPN check FAILED at ${at}: no answer through the proxy` });
  }
}

chrome.runtime.onStartup.addListener(check);
chrome.runtime.onInstalled.addListener(check);
chrome.alarms.create("vpn-badge", { periodInMinutes: 5 });
chrome.alarms.onAlarm.addListener(check);

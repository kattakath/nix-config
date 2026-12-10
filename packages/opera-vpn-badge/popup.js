// VPN badge, popup: one button per flag (flags.js). A click makes it the active flag through
// chrome.proxy; the worker's proxy.settings.onChange listener then redraws the toolbar icon.
import { catalogue, activeFlag, health, look, draw, proxyValue } from "./flags.js";

const list = await catalogue();
const { flag: active, inControl } = await activeFlag(list);
const h = await health();
const row = document.getElementById("flags");

for (const p of list) {
  const isOn = Boolean(active && active.id === p.id);
  const b = document.createElement("button");
  b.className = isOn ? "on" : "";
  const s = h[p.id] || {};
  b.title = p.kind === "socks" && s.cc ? `${p.label} (last exit ${s.cc})` : p.label;
  const c = document.createElement("canvas");
  c.width = c.height = 64;
  draw(c.getContext("2d"), 64, look(p, h, isOn));
  const t = document.createElement("span");
  t.textContent = p.label;
  b.append(c, t);
  b.addEventListener("click", async () => {
    await chrome.proxy.settings.set({ value: proxyValue(p), scope: "regular" });
    window.close();
  });
  row.append(b);
}

if (!inControl) {
  document.getElementById("note").textContent =
    "Another extension or a policy controls Opera's proxy, so a flag may not take effect.";
}

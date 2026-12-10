// Off-device rogue-connector detector for the raspberry tunnel (Zero Trust review,
// 2026-12-09). Runs on a Cloudflare cron trigger (tunnel-connector-probe.nix), reads the
// tunnel's live connectors with a READ-ONLY token, and reports to healthchecks.io:
//   ping        exactly one settled connector (the Pi). Also 0: a down tunnel is
//               tunnel_health_event's job, so it is not alerted twice here.
//   ping /fail  2+ connectors connected for over SETTLE_MS: a second copy of the
//               token is running (a cloned SD card). /fail pages at once, past grace.
//   no ping     the probe could not read the API (retried once): grace absorbs a
//               transient error; a persistent one goes overdue and pages like a dead
//               cron. Reported to Workers logs, never as /fail (no false clone alarm).
//   silence     the cron stopped: healthchecks.io pages when the check goes overdue.
// "Settled" filters a legitimate restart: the old connector drops within seconds, so
// only a long-lived second connector counts. Origin IPs are deliberately NOT compared:
// the home line has no static IP, and a clone elsewhere is already caught by the count.
const SETTLE_MS = 10 * 60 * 1000;

export default {
  async scheduled(_event, env, ctx) {
    ctx.waitUntil(probe(env));
  },
};

async function connectors(env) {
  const url = `https://api.cloudflare.com/client/v4/accounts/${env.ACCOUNT_ID}/cfd_tunnel/${env.TUNNEL_ID}/connections`;
  const res = await fetch(url, { headers: { Authorization: `Bearer ${env.CF_TUNNEL_READ_TOKEN}` } });
  const json = await res.json();
  if (!json.success) throw new Error(`API ${res.status}: ${JSON.stringify(json.errors)}`);
  return json.result;
}

async function probe(env) {
  let result;
  try {
    result = await connectors(env);
  } catch (first) {
    try {
      result = await connectors(env);
    } catch (e) {
      console.error(`probe error (no ping; grace absorbs it): ${e.message}`);
      return;
    }
  }
  const now = Date.now();
  const live = result.filter((c) => (c.conns || []).length > 0);
  const settled = live.filter((c) => now - Date.parse(c.run_at) > SETTLE_MS);
  let body = `connectors=${live.length} settled=${settled.length}`;
  const rogue = settled.length >= 2;
  if (rogue) {
    body = `ROGUE CONNECTOR? ${body}: ` + settled.map((c) => `${c.id.slice(0, 8)} v${c.version} ${c.arch} since ${c.run_at}`).join("; ");
  }
  await fetch(`https://hc-ping.com/${env.HC_PING_KEY}/${env.HC_SLUG}${rogue ? "/fail" : ""}`, {
    method: "POST",
    body,
  });
}

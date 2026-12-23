// DNSSEC DS drift check for every zone in the account (dnssec-ds-probe.nix). Runs on a
// Cloudflare cron trigger with a READ-ONLY token (Zone > Zone > Read, Zone > DNS > Read).
//
// Why: the DS record lives at each zone's registrar, and no Terraform provider or
// documented registrar API manages it, so nothing in code can keep the two in step. A
// DS that drifts from the zone's key makes every validating resolver refuse the zone.
//
// For each zone, Cloudflare's DNSSEC state is compared with the DS the PARENT publishes
// (DNS-over-HTTPS to 1.1.1.1, type DS):
//   signing on (active or pending)  the parent must publish a DS equal to Cloudflare's
//                                   (key tag, algorithm, digest type, digest);
//   signing off                     the parent must publish NO DS (a leftover DS with
//                                   signing off makes the zone bogus).
// Reporting (exceptions only): every zone OK -> one ping. Any mismatch, missing DS or
// error -> logged and NO ping, so the healthchecks.io check goes overdue and alerts.
//
// NO ZONE NAME IS EVER LOGGED OR SENT anywhere but the DoH query itself: logs and the
// ping body carry zone ids and counts only. Zones come from the API at run time.

export default {
  async scheduled(_event, env, ctx) {
    ctx.waitUntil(run(env));
  },
};

const API = "https://api.cloudflare.com/client/v4";

async function api(env, path) {
  const res = await fetch(`${API}${path}`, { headers: { Authorization: `Bearer ${env.CF_DNS_READ_TOKEN}` } });
  const json = await res.json();
  if (!json.success) throw new Error(`api ${res.status} codes=${(json.errors || []).map((e) => e.code).join(",")}`);
  return json;
}

async function listZones(env) {
  const zones = [];
  for (let page = 1; ; page++) {
    const json = await api(env, `/zones?account.id=${env.ACCOUNT_ID}&per_page=50&page=${page}`);
    zones.push(...json.result.map((z) => ({ id: z.id, name: z.name })));
    if (page >= (json.result_info?.total_pages || 1)) return zones;
  }
}

async function parentDs(name) {
  const url = `https://cloudflare-dns.com/dns-query?name=${encodeURIComponent(name)}&type=DS`;
  const res = await fetch(url, { headers: { Accept: "application/dns-json" } });
  if (!res.ok) throw new Error(`doh http ${res.status}`);
  const json = await res.json();
  // RCODE 0 = NOERROR (DS present or empty answer). Anything else is an error, never "no DS".
  if (json.Status !== 0) throw new Error(`doh rcode ${json.Status}`);
  return (json.Answer || []).filter((a) => a.type === 43).map((a) => parseDs(a.data));
}

export function parseDs(text) {
  const [keyTag, algorithm, digestType, ...digest] = String(text).trim().split(/\s+/);
  return {
    keyTag: Number(keyTag),
    algorithm: Number(algorithm),
    digestType: Number(digestType),
    digest: digest.join("").toUpperCase(),
  };
}

// Pure: the verdict for ONE zone. `cf` is GET /zones/<id>/dnssec's result; `parent` is
// the list of DS records the parent publishes. Returns { ok, reason }.
export function judge(cf, parent) {
  const signing = cf.status === "active" || cf.status === "pending";
  if (!signing) {
    return parent.length === 0
      ? { ok: true, reason: "unsigned, no DS" }
      : { ok: false, reason: `signing ${cf.status} but the parent publishes ${parent.length} DS (zone is bogus)` };
  }
  if (parent.length === 0) return { ok: false, reason: `signing ${cf.status}, parent publishes NO DS` };
  const want = {
    keyTag: Number(cf.key_tag),
    algorithm: Number(cf.algorithm),
    digestType: Number(cf.digest_type),
    digest: String(cf.digest || "").toUpperCase(),
  };
  const match = parent.some(
    (d) =>
      d.keyTag === want.keyTag && d.algorithm === want.algorithm && d.digestType === want.digestType && d.digest === want.digest,
  );
  return match
    ? { ok: true, reason: `signing ${cf.status}, DS matches` }
    : { ok: false, reason: `signing ${cf.status}, none of ${parent.length} parent DS matches Cloudflare's` };
}

// Pure: the run's decision from every zone's verdict. Ping only when every zone is OK.
export function decide(verdicts) {
  const bad = verdicts.filter((v) => !v.ok);
  return { ping: verdicts.length > 0 && bad.length === 0, bad };
}

async function run(env) {
  let zones;
  try {
    zones = await listZones(env);
  } catch (e) {
    console.error(`zone list failed (no ping): ${e.message}`);
    return;
  }
  const verdicts = [];
  for (const z of zones) {
    try {
      const cf = (await api(env, `/zones/${z.id}/dnssec`)).result;
      const v = judge(cf, await parentDs(z.name));
      verdicts.push({ id: z.id, ...v });
    } catch (e) {
      // e.message is built above from status codes only, never from a URL or a name.
      verdicts.push({ id: z.id, ok: false, reason: `error: ${e.message}` });
    }
  }
  const { ping, bad } = decide(verdicts);
  for (const v of bad) console.error(`zone ${v.id}: ${v.reason}`);
  const summary = `zones=${verdicts.length} ok=${verdicts.length - bad.length} bad=${bad.length}`;
  console.log(summary);
  if (!ping) return;
  await fetch(`https://hc-ping.com/${env.HC_PING_KEY}/${env.HC_SLUG}`, { method: "POST", body: summary });
}

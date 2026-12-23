// Unit test for dnssec-ds-probe.js's pure decision logic (run by the flake check
// `dnssec-ds-probe-test`). Synthetic values only: no real zone, key or digest.
import { test } from "node:test";
import assert from "node:assert/strict";
import { decide, judge, parseDs } from "./dnssec-ds-probe.js";

const DIGEST = "AB".repeat(32);
const cf = (status, over = {}) => ({ status, key_tag: 12345, algorithm: "13", digest_type: "2", digest: DIGEST, ...over });
const ds = (over = {}) => ({ keyTag: 12345, algorithm: 13, digestType: 2, digest: DIGEST, ...over });

test("parseDs reads the DoH presentation form, digest upper-cased and unsplit", () => {
  assert.deepEqual(parseDs(`12345 13 2 ${DIGEST.slice(0, 32).toLowerCase()} ${DIGEST.slice(32)}`), ds());
});

test("matching DS is OK", () => {
  assert.equal(judge(cf("active"), [ds()]).ok, true);
});

test("a match among several parent DS is OK (rollover)", () => {
  assert.equal(judge(cf("active"), [ds({ keyTag: 1 }), ds()]).ok, true);
});

test("a wrong digest is a mismatch", () => {
  assert.equal(judge(cf("active"), [ds({ digest: "CD".repeat(32) })]).ok, false);
});

test("a wrong key tag, algorithm or digest type is a mismatch", () => {
  for (const over of [{ keyTag: 1 }, { algorithm: 8 }, { digestType: 1 }]) {
    assert.equal(judge(cf("active"), [ds(over)]).ok, false, JSON.stringify(over));
  }
});

test("signing pending with no DS at the parent is a failure", () => {
  assert.equal(judge(cf("pending"), []).ok, false);
});

test("signing off with a leftover DS is a failure (bogus zone)", () => {
  assert.equal(judge(cf("disabled"), [ds()]).ok, false);
});

test("signing off with no DS is OK", () => {
  assert.equal(judge(cf("disabled"), []).ok, true);
});

test("one bad zone among good ones skips the ping", () => {
  const verdicts = [
    { id: "z1", ...judge(cf("active"), [ds()]) },
    { id: "z2", ...judge(cf("active"), [ds({ digest: "EF".repeat(32) })]) },
  ];
  const d = decide(verdicts);
  assert.equal(d.ping, false);
  assert.deepEqual(d.bad.map((v) => v.id), ["z2"]);
});

test("every zone OK pings; no zones at all does not", () => {
  assert.equal(decide([{ id: "z1", ok: true }]).ping, true);
  assert.equal(decide([]).ping, false);
});

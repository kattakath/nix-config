#!/usr/bin/env node
/**
 * SessionStart digest for fleet-doctor staleness.
 *
 * Mirrors routing-review-digest.js's shape, but deliberately does NO network
 * or cross-repo work (no `git fetch`, no `gh`) — SessionStart hooks run on
 * every session and must stay fast/quiet. It nudges when the last PUBLISHED
 * fleet-doctor run is older than NUDGE_DAYS.
 *
 * ONE SOURCE (2026-12-04): the run time is read from doctor-report's own store,
 * `${DOCTOR_REPORT_DIR:-${XDG_STATE_HOME:-~/.local/state}/nix-config-doctors}/fleet-doctor/latest`
 * (packages/doctor-report.nix, `publish`). Its target is named `<UTC>.json`, and
 * that name IS the run time — the same parse `doctor-report weekly` does, since a
 * symlink's or a copy's mtime moves. The old second store, a `fleet-doctor-state.json`
 * stamped by a retired command step, drifted: it said 17 d while `latest` was 5 d old.
 *
 * NUDGE_DAYS is a provisional placeholder (2026-08-27, no usage data yet).
 *
 * This is a read-only reporter: it NEVER throws, NEVER blocks, and always
 * exits 0. Stdout from SessionStart is shown to the user and added to context.
 */

// @ts-check — types only, checked by checks.<system>.hook-types (tsconfig.json beside this file).

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const NUDGE_DAYS = 3;

try {
  const root =
    process.env.DOCTOR_REPORT_DIR ||
    path.join(process.env.XDG_STATE_HOME || path.join(os.homedir(), ".local", "state"), "nix-config-doctors");
  const latest = path.join(root, "fleet-doctor", "latest");

  let runAt = NaN;
  let base = "";
  try {
    base = path.basename(fs.realpathSync(latest));
    const m = base.match(/^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z\.json$/);
    if (m) runAt = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]);
  } catch {
    /* missing or dangling `latest` */
  }

  if (!Number.isFinite(runAt)) {
    // No readable published run — nudge once so the tool gets discovered.
    process.stdout.write(
      "fleet-doctor: no published run — run /fleet-doctor to sweep branches/PRs/CI/GC/drift/heartbeats/hosts across the fleet.\n",
    );
    process.exit(0);
  }

  const ageMs = Date.now() - runAt;
  if (ageMs < NUDGE_DAYS * 24 * 60 * 60 * 1000) process.exit(0);

  const ageDays = Math.floor(ageMs / (24 * 60 * 60 * 1000));
  process.stdout.write(
    `fleet-doctor: last published sweep was ${ageDays}d ago (${new Date(runAt).toISOString()}) — run /fleet-doctor when convenient.\n`,
  );
  process.exit(0);
} catch {
  // A digest reporter must never wedge SessionStart.
  process.exit(0);
}

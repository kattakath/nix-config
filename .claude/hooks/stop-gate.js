#!/usr/bin/env node
/**
 * Stop lifecycle gate for the Nix / Home-Manager mono-repo.
 *
 * Runs when an agent execution block is about to finish. It verifies the
 * configuration is in a trustworthy state before allowing the stop:
 *   1. Git purity — no untracked `.nix` files (flakes ignore untracked files).
 *   2. Syntax validity — every tracked `.nix` file parses.
 *   3. Flake evaluation — `nix flake check --no-build` evaluates (runs no check derivation; host system only) if `nix` is available;
 *      otherwise the gate degrades to syntax-only and says so explicitly. On host nix it runs
 *      in a DETACHED background worker; its red result blocks the next Stop on the same tree.
 * Checks 2 and 3 are skipped when a whole-tree key matches the stamp of the last
 * green host run (`$XDG_STATE_HOME/nix-config/stop-gate/`, one file per checkout).
 *
 * Protocol: reads the Stop hook event JSON from stdin, prints a decision
 * object to stdout, exits 0. `{"decision":"block","reason":...}` keeps the
 * agent working; `{"decision":"approve"}` lets it stop.
 *
 * `approve` stays HERE on purpose, unlike the PreToolUse guard (2026-11-07).
 * On Stop it grants no permission: the only `decision` value Stop acts on is
 * "block" (https://code.claude.com/docs/en/hooks, Stop decision control), so an
 * approve reads exactly like silence. It does carry one signal: superhook clears
 * its Stop loop counter only on an approve, so dropping it would let identical
 * blocks from DIFFERENT stops add up to a loop-break that waves a real failure
 * through.
 */

// @ts-check — types only, checked by checks.<system>.hook-types (tsconfig.json beside this file).
/** @typedef {import("@anthropic-ai/claude-agent-sdk").StopHookInput} StopHookInput */
/** @typedef {import("@anthropic-ai/claude-agent-sdk").SyncHookJSONOutput} SyncHookJSONOutput */
/** execSync's thrown error: a plain Error carrying the child's captured output. */
/** @typedef {Error & { stdout?: string, stderr?: string }} ExecError */

const { execSync } = require("node:child_process");
const fs = require("node:fs");

const projectDir = process.env.CLAUDE_PROJECT_DIR || process.cwd();
// Large enough for verbose `nix flake check` progress (default 1 MiB is tight
// under concurrent eval noise and can throw maxBuffer → false "check failed").
const BIG_BUF = 20 * 1024 * 1024;
/** @param {string} cmd */
const run = (cmd) =>
  execSync(cmd, {
    cwd: projectDir,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
    maxBuffer: BIG_BUF,
  });
/** @param {string} bin */
const has = (bin) => {
  try {
    run(`command -v ${bin}`);
    return true;
  } catch {
    return false;
  }
};
// Like `run`, but bounded by a timeout so a hung container start/eval cannot
// wedge the Stop gate forever.
/** @param {string} cmd @param {number} ms */
const runLong = (cmd, ms) =>
  execSync(cmd, {
    cwd: projectDir,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
    timeout: ms,
    maxBuffer: BIG_BUF,
  });
/** Prefer real error lines over the last N chars of progress spam. @param {ExecError} e */
const formatCheckFailure = (e) => {
  const raw = `${e.stdout || ""}\n${e.stderr || ""}\n${e.message || ""}`.trim();
  const lines = raw.split("\n");
  const hits = lines.filter((l) => /error:|failed|assertion|trace:/i.test(l));
  const body = (hits.length ? hits.join("\n") : raw).slice(-2500);
  const timedOut = /ETIMEDOUT|timed out/i.test(String(e.message || e.stderr || ""));
  if (timedOut) {
    return `timed out — re-run \`nix flake check --no-build\` manually (cold eval can exceed the gate budget).\n${body}`;
  }
  return body;
};
/**
 * The ENVIRONMENT broke under nix — not the configuration. `nix flake check`
 * exits nonzero either way, so exit code alone cannot tell "your .nix is wrong"
 * from "the machine could not run the check at all", and the gate would block
 * on a condition no edit can clear.
 *
 * MEASURED 2026-09-05: an EPERM opening `~/.cache/nix/fetcher-locks/*.lock`
 * (a file the operator owns, mode 0600) blocked Stop three times in a row on an
 * unchanged tree until superhook's loop-break broke the trap; the identical
 * command passed minutes later. The gate already degrades to an advisory when
 * nix is *absent* (`syntaxOnlyAdvisory`) — this is the same call for when nix is
 * present but the environment fails under it.
 *
 * Deliberately NOT a bare /Operation not permitted/: the native Linux builder's
 * real `cp --no-preserve=mode` EPERM (see CLAUDE.md § Important Notes) is a
 * genuine, config-relevant failure, and must keep blocking.
 */
const ENV_FAILURE =
  /opening lock file[^\n]*Operation not permitted|No space left on device|Too many open files|Cannot allocate memory/i;
const approve = () => {
  process.stdout.write(JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ ({ decision: "approve" })));
  process.exit(0);
};
/** @param {string} reason */
const block = (reason) => {
  process.stdout.write(JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ ({ decision: "block", reason })));
  process.exit(0);
};
// Syntax passed but full multi-system eval couldn't run locally (no host nix and
// no usable devcontainer fallback). Approve with an explicit advisory rather than
// silently — the REAL check must land in the devcontainer or CI.
const syntaxOnlyAdvisory = () => {
  finishOk(
    "⚠︎ stop-gate: nix unavailable on host and the devcontainer fallback couldn't run " +
        "(no `devcontainer` CLI, or the container failed to start — e.g. Docker daemon not running) — " +
        "validated .nix syntax only. For a REAL local check, start Docker and run " +
        "`devcontainer up --workspace-folder .` then " +
        "`devcontainer exec --workspace-folder . bash -lc 'git add -A && nix flake check -L'`. " +
        "Otherwise, full two-system `nix flake check` (aarch64-darwin, aarch64-linux) " +
      "must pass in CI / the target environment.",
  );
};

// Read the event payload so stdin is drained.
let raw = "";
try {
  raw = fs.readFileSync(0, "utf8");
} catch {
  /* no stdin — fine */
}
try {
  /** @type {Partial<StopHookInput>} */
  const evt = raw ? JSON.parse(raw) : {};
  // Avoid infinite loops: if a previous stop hook already blocked, don't re-block.
  if (evt.stop_hook_active) approve();
} catch {
  /* non-JSON stdin — proceed */
}

/** Terminal "the Nix side is fine" path — approve, with an optional advisory. */
/** @param {string} [systemMessage] */
const finishOk = (systemMessage) => {
  process.stdout.write(
    JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ (systemMessage ? { decision: "approve", systemMessage } : { decision: "approve" })),
  );
  process.exit(0);
};

// Not a git repo: nothing to gate. But ONLY that — this catch used to approve on
// ANY git failure, which made the entire Stop gate fail open in silence.
//
// Measured 2026-09-16 in a cross-owned checkout (a tree owned by one account,
// worked in as another): git refuses with "detected dubious ownership in
// repository", this catch swallowed it, and git-purity, the nix syntax check and
// the flake check were all reported green WITHOUT RUNNING. A gate that cannot
// fire is worse than no gate, because with no gate you at least know you are
// unprotected — this is the same class of defect as the audit that found it.
//
// So: distinguish the two. "not a git repository" is the legitimate no-op.
// Anything else — dubious ownership, a broken index, git missing from PATH —
// BLOCKS and says plainly that no gate ran.
try {
  run("git rev-parse --is-inside-work-tree");
} catch (/** @type {any} */ e) {
  const msg = `${(e && e.stderr) || ""}${(e && e.message) || ""}`;
  // if/else, NOT a bare `if` followed by block(). approve() ends in
  // process.exit(0), so a fallthrough is unreachable TODAY — but that makes the
  // control flow depend on a side effect in another function. Make approve()
  // returnable (unit-testing it is the obvious reason, and this file now has a
  // suite) and the fallthrough would silently turn the legitimate no-op into a
  // hard block on every non-git directory: fail-CLOSED everywhere. An explicit
  // else costs nothing and does not depend on what approve() does.
  // The second phrase is the same class: a .git FILE whose gitdir is missing.
  // git <=2.55 worded it "not a git repository: (null)" — a NULL-pointer bug
  // that 2.56 fixed (RelNotes 2.56.0, jk/setup-gitfile-diag-fix), restoring
  // setup.c's READ_GITFILE_ERR_NOT_A_REPO text. Other gitfile errors stay closed.
  if (/not a git repository|gitfile does not point to a valid repository/i.test(msg)) {
    approve();
  } else {
    block(
      `The Stop gate could not talk to git, so NOTHING was checked — not git purity, ` +
        `not nix syntax, not flake check. This is a hard block rather than a silent pass ` +
        `because a gate that cannot fire is worse than no gate.\n\n` +
        `git said: ${msg.trim().split("\n")[0] || "(no output)"}\n\n` +
        `The usual cause is a cross-owned checkout — working in a tree owned by another ` +
        `account, which git rejects as "dubious ownership". Fix the ownership, or work in ` +
        `the clone that /etc/nix-darwin/flake.nix resolves to, rather than adding an ` +
        `exception that would re-open this.`,
    );
  }
}

// Both `git ls-files` queries below inherit the rev-parse failure mode above: an
// empty answer and a failed query are indistinguishable, so swallowing one skips
// the gate it feeds while the stop still reports green.
/** @param {ExecError} e @param {string} what @param {string} skipped */
const gitQueryFailed = (e, what, skipped) => {
  const msg = `${(e && e.stderr) || ""}${(e && e.message) || ""}`;
  block(
    `The Stop gate could not ${what}, so ${skipped} — NOTHING was checked there. ` +
      `This is a hard block rather than a silent pass because a gate that cannot fire ` +
      `is worse than no gate.\n\n` +
      `git said: ${msg.trim().split("\n")[0] || "(no output)"}\n\n` +
      `Same causes as the rev-parse block above: a cross-owned checkout ("dubious ` +
      `ownership"), a broken index, or git missing from PATH.`,
  );
  // Unreachable TODAY — block() ends in process.exit(0). It is here for exactly
  // the reason the rev-parse branch above uses an explicit else: make block()
  // returnable (unit-testing it is the obvious reason, and this file has a suite)
  // and BOTH callers would fall through with an empty answer, silently restoring
  // the swallow this helper was written to remove — and emitting a second decision
  // object on stdout behind the first.
  process.exit(0);
};

// 1. Git purity — untracked .nix files make flake evaluation untrustworthy.
let untracked = "";
try {
  untracked = run("git ls-files --others --exclude-standard -- '*.nix'").trim();
} catch (/** @type {any} */ e) {
  gitQueryFailed(e, "list untracked files", "git purity did NOT run");
}
if (untracked) {
  block(
    `✘ stop-gate BLOCKED — git purity: untracked .nix files are invisible to flake evaluation. ` +
      `Run \`git add -A\` before finishing. Untracked:\n${untracked}`,
  );
}

// Green-run stamp: checks 2 and 3 cost ~30 s (measured 2026-12-04: p50 26.5 s over
// 955 Stops in 15 sessions, ~6 h) and re-prove an unchanged tree on every Stop.
// The key is the WHOLE tree: HEAD, the content hash of `git diff HEAD --binary`
// (every tracked file, staged or not — `--stat` was rejected, two different
// one-line edits share a stat), the untracked-file list, flake.lock, the nix
// version and this gate's own source. A `.nix`-only key was REJECTED: it misses
// flake.lock and the non-`.nix` files the checks read, so it could go silent-green.
// The key is computed BEFORE the checks and that same value is stamped after a
// green host run, so an edit made during the run is never stamped. Any failure to
// compute the key means "run the checks", never skip and never block.
/** @returns {string} */
const treeKey = () => {
  try {
    const crypto = require("node:crypto");
    const h = crypto.createHash("sha256");
    /** @param {string} label @param {string | Buffer} v */
    const add = (label, v) => h.update(`\0${label}\0`).update(v);
    add("head", run("git rev-parse HEAD"));
    add(
      "diff",
      execSync("git diff HEAD --binary", { cwd: projectDir, stdio: ["ignore", "pipe", "pipe"], maxBuffer: BIG_BUF }),
    );
    add("untracked", run("git ls-files --others --exclude-standard"));
    try {
      add("lock", fs.readFileSync(require("node:path").join(projectDir, "flake.lock")));
    } catch {
      add("lock", "absent");
    }
    add("nix", run("nix --version"));
    add("gate", fs.readFileSync(__filename));
    return h.digest("hex");
  } catch {
    return "";
  }
};
const stampFile = (() => {
  const path = require("node:path");
  const os = require("node:os");
  const dir = path.join(process.env.XDG_STATE_HOME || path.join(os.homedir(), ".local", "state"), "nix-config", "stop-gate");
  let real = projectDir;
  try {
    real = fs.realpathSync(projectDir);
  } catch {
    /* keep the raw path */
  }
  return path.join(dir, `${require("node:crypto").createHash("sha256").update(real).digest("hex").slice(0, 16)}.key`);
})();
/** @param {string} key */
const stampGreen = (key) => {
  if (!key) return;
  try {
    fs.mkdirSync(require("node:path").dirname(stampFile), { recursive: true });
    fs.writeFileSync(stampFile, `${key}\n`);
  } catch {
    /* a missing stamp only costs the next Stop a full run */
  }
};
// BACKGROUND FLAKE CHECK (2026-12-21, enforcement plan Phase 3c). The inline
// `nix flake check` made Stop p90 30.8 s (490 Stops since 2026-12-07, transcript
// durationMs). Now a changed tree gets a DETACHED worker (this file, `--worker <key>`)
// and the Stop approves at once. The worker stamps the key it was given: green
// (`.key`) or red (`.red`, with the failure). The next Stop on that same key BLOCKS
// with the stored failure, so a red check still stops the session; it just lands one
// Stop later. `asyncRewake` would wake an idle session sooner, but the docs do not
// confirm it on Stop hooks (checked 2026-12-21), so this relies on the next Stop.
const redFile = stampFile.replace(/\.key$/, ".red");
const workerFile = stampFile.replace(/\.key$/, ".worker");
/** @param {string} f @returns {any} */
const readJson = (f) => {
  try {
    return JSON.parse(fs.readFileSync(f, "utf8"));
  } catch {
    return null;
  }
};
/** @param {number} pid */
const alive = (pid) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};
if (process.argv[2] === "--worker") {
  const key = process.argv[3] || "";
  /** @type {"green" | "red" | "env"} */
  let outcome = "green";
  let detail = "";
  try {
    runLong("nix flake check --no-build 2>&1", 600_000);
  } catch (/** @type {any} */ e) {
    detail = formatCheckFailure(e);
    // An ENVIRONMENT failure is not the tree's fault: neither stamp, so the next
    // Stop simply starts the check again.
    outcome = ENV_FAILURE.test(detail) ? "env" : "red";
  }
  // Both stamps carry the tree key, and a Stop honours one only for that exact key, so
  // a worker that a newer tree overtook can stamp harmlessly.
  if (outcome === "green") stampGreen(key);
  if (outcome === "red") {
    try {
      fs.writeFileSync(redFile, JSON.stringify({ key, detail }));
    } catch {
      /* a lost red stamp only costs a re-run on the next Stop */
    }
  }
  const w = readJson(workerFile);
  if (w && w.pid === process.pid) fs.rmSync(workerFile, { force: true });
  process.exit(0);
}

const greenKey = has("nix") ? treeKey() : "";
if (greenKey) {
  let last = "";
  try {
    last = fs.readFileSync(stampFile, "utf8").trim();
  } catch {
    /* no stamp yet */
  }
  if (last === greenKey) {
    finishOk(
      "✔︎ stop-gate: tree unchanged since the last green `nix flake check --no-build` " +
        "(HEAD, diff, untracked list, flake.lock, nix version) — syntax and flake check skipped.",
    );
  }
}

// 2. Syntax — every tracked .nix file must parse.
let nixFiles = "";
try {
  nixFiles = run("git ls-files -- '*.nix'").trim();
} catch (/** @type {any} */ e) {
  gitQueryFailed(e, "list tracked .nix files", "neither the syntax check nor `nix flake check` ran");
}
// ONE parser call for every file: the per-file loop cost 15.4 s for 250 files, a single
// call 0.17 s (measured 2026-12-21). nix-instantiate names the file and line in its error.
if (nixFiles && has("nix-instantiate")) {
  const { spawnSync } = require("node:child_process");
  const r = spawnSync("nix-instantiate", ["--parse", ...nixFiles.split("\n").filter(Boolean)], {
    cwd: projectDir,
    encoding: "utf8",
    stdio: ["ignore", "ignore", "pipe"],
    maxBuffer: BIG_BUF,
  });
  if (r.status !== 0) {
    block(`✘ stop-gate BLOCKED — Nix syntax error:\n${(r.stderr || String(r.error || "")).trim()}`);
  }
}

// 3. Full evaluation. Prefer host nix; else run the REAL check inside the
//    prebuilt devcontainer; else degrade to the syntax-only advisory.
if (nixFiles && has("nix") && greenKey) {
  const red = readJson(redFile);
  if (red && red.key === greenKey) {
    block(
      `✘ stop-gate BLOCKED — the background \`nix flake check --no-build\` failed for this exact tree:\n` +
        `${red.detail}`,
    );
  }
  const w = readJson(workerFile);
  if (w && w.key === greenKey && alive(w.pid)) {
    finishOk("⏳ stop-gate: `nix flake check --no-build` is still running in the background for this tree; a failure blocks the next Stop.");
  }
  if (w && w.key !== greenKey && alive(w.pid)) {
    try {
      process.kill(-w.pid, "SIGTERM"); // the worker leads its own group: stop its nix too
    } catch {
      /* already gone */
    }
  }
  const { spawn } = require("node:child_process");
  const child = spawn(process.execPath, [__filename, "--worker", greenKey], {
    cwd: projectDir,
    detached: true,
    stdio: "ignore",
    env: { ...process.env, CLAUDE_PROJECT_DIR: projectDir },
  });
  child.unref();
  try {
    fs.mkdirSync(require("node:path").dirname(workerFile), { recursive: true });
    fs.writeFileSync(workerFile, JSON.stringify({ pid: child.pid, key: greenKey }));
  } catch {
    /* without the file, the next Stop may start a second worker: wasteful, never wrong */
  }
  finishOk("⏳ stop-gate: syntax OK; `nix flake check --no-build` started in the background for this tree. A failure blocks the next Stop.");
} else if (nixFiles && has("nix")) {
  // No tree key (it could not be computed), so nothing can be stamped: check inline.
  // Host has nix — evaluate directly. Budget matches superhook Stop timeout (10m).
  // Note: this only fully evaluates checks for the *host* system; other
  // systems are omitted unless --all-systems (CI covers aarch64-linux).
  try {
    runLong("nix flake check --no-build 2>&1", 600_000);
  } catch (/** @type {any} */ e) {
    const detail = formatCheckFailure(e);
    if (ENV_FAILURE.test(detail)) {
      finishOk(
        "⚠︎ stop-gate: `nix flake check --no-build` could not COMPLETE — the " +
          "ENVIRONMENT failed under nix, not the configuration. Nothing in the tree " +
          "can clear this; re-run the check manually, and treat CI as authoritative:\n" +
          detail,
      );
    }
    block(
      `✘ stop-gate BLOCKED — \`nix flake check --no-build\` failed on host:\n` +
        `${detail}`,
    );
  }
  stampGreen(greenKey);
  finishOk(
    "✔︎ stop-gate: `nix flake check --no-build` passed on host " +
      "(other systems deferred to CI when omitted as incompatible).",
  );
} else if (nixFiles && has("devcontainer")) {
  // No host nix, but the `devcontainer` CLI is available: run the REAL
  // `nix flake check` inside the prebuilt container. It evaluates both
  // systems and fully builds/runs the native aarch64-linux checks; only the
  // cross-arch BUILD (aarch64-darwin) still defers to CI.
  // ~90s cold / faster warm — the cost of the "every stop" gate on a Nix-less host.
  //
  // Starting the container needs a live Docker daemon. Rather than shell out to a
  // separate `docker` CLI probe, we just try `devcontainer up` (bounded by the
  // timeout) and treat a START failure (daemon down, image unavailable, …) as an
  // environment limitation → syntax-only advisory, NOT a config-eval block.
  const TEN_MIN = 600000;

  // Linked git worktrees (e.g. .claude/worktrees/<branch>) have a `.git` FILE,
  // not a directory, pointing at the main repo's git-common-dir via an
  // ABSOLUTE host path — and that common dir's `worktrees/<name>/gitdir`
  // backlink points back to this checkout via another absolute host path.
  // `devcontainer up`'s workspaceMount only bind-mounts the checkout folder
  // at /workspaces/nix-config, so neither absolute pointer resolves inside
  // the container → git (and libgit2, used by nix's `git+file://` self
  // input) fails with "fatal: not a git repository: (null)". Fix: when in a
  // worktree, bind-mount the main repo's `.git` dir AND this checkout's own
  // real host path at their identical absolute paths, mirroring the host
  // layout inside the container so both pointer chains resolve.
  let extraMountArgs = "";
  let extraSafeDirs = "";
  try {
    const path = require("node:path");
    if (fs.statSync(path.join(projectDir, ".git")).isFile()) {
      const commonDir = path.resolve(projectDir, run("git rev-parse --git-common-dir").trim());
      // Same JSON.stringify-as-shell-quoting technique as the nix-instantiate
      // call above — commonDir/projectDir are derived from git/env, not
      // attacker input, but quote them anyway for consistency and so a path
      // containing a `"` or space can't break the composed command.
      /** @param {string} dir */
      const mountArg = (dir) => `--mount ${JSON.stringify(`type=bind,source=${dir},target=${dir}`)}`;
      extraMountArgs = ` ${mountArg(commonDir)} ${mountArg(projectDir)}`;
      extraSafeDirs = `git config --global --add safe.directory ${JSON.stringify(commonDir)}; git config --global --add safe.directory ${JSON.stringify(projectDir)}; `;
    }
  } catch {
    /* main checkout (`.git` is a directory) or detection failed — no extra mounts needed */
  }

  try {
    runLong(`devcontainer up --workspace-folder .${extraMountArgs}`, TEN_MIN);
  } catch {
    // Container could not start — cannot verify here; degrade to the advisory.
    syntaxOnlyAdvisory();
  }
  let checkOut = "";
  try {
    // Merge stderr (where nix prints the "omitted incompatible systems" warning
    // and progress) into stdout so we can parse it, and emit a marker with the
    // container's own system so the summary reports the real native target.
    checkOut = runLong(
      "devcontainer exec --workspace-folder . bash -lc " +
        `'git config --global --add safe.directory /workspaces/nix-config; ${extraSafeDirs}` +
        "git add -A && nix flake check -L 2>&1 && " +
        'printf "\\nSTOPGATE_NATIVE=%s\\n" "$(nix eval --raw --impure --expr builtins.currentSystem)"\'',
      TEN_MIN,
    );
  } catch (/** @type {any} */ e) {
    block(
      `✘ stop-gate BLOCKED — \`nix flake check\` (run in the devcontainer) failed — configuration does not evaluate:\n` +
        `${(e.stdout || e.stderr || e.message || "").trim().slice(-2000)}`,
    );
  }
  // Compose the success message from what the run ACTUALLY did — never hardcode
  // the system list (it would drift when a system is added/removed). Be strictly
  // truthful: `nix flake check` in the container only BUILDS the native system's
  // checks; the "omitted" systems were NOT built/verified here and defer to CI.
  //   native   = the container's own system (STOPGATE_NATIVE marker)
  //   deferred = nix's "omitted these incompatible systems" warning (not built)
  const native = (checkOut.match(/STOPGATE_NATIVE=(\S+)/) || [])[1] || "";
  const deferred = ((checkOut.match(/omitted these incompatible systems:\s*([^\n]+)/i) || [])[1] || "")
    .split(/[,\s]+/)
    .map((s) => s.trim())
    .filter(Boolean);
  const nativeNote = native ? `native ${native} checks built & passed` : "native checks built & passed";
  const deferredNote =
    deferred.length > 0
      ? `builds for ${deferred.join(", ")} omitted as incompatible (not verified here) → defer to CI`
      : "all buildable checks passed — nothing omitted";
  finishOk(`✔︎ stop-gate: ran \`nix flake check\` in the devcontainer — ${nativeNote}; ${deferredNote}.`);
} else if (nixFiles) {
  // Neither host nix nor the devcontainer CLI: parsing passed, full multi-system
  // eval must run in the devcontainer or CI.
  syntaxOnlyAdvisory();
}

// No .nix files at all — nothing for checks 1-3.
finishOk();

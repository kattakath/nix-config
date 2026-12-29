#!/usr/bin/env node
/**
 * pretooluse-write-target.js — PreToolUse (Write|Edit): ASK before a write lands on
 * an OS system path, escapes the project with a literal `../`, or touches a file
 * that runs code or grants access at the next login, shell or git call.
 *
 * WHY A COMMAND HOOK: these path rules used to live in the prompt-type validator in
 * .claude/settings.json. A prompt hook can only return ok/not-ok, so every match was
 * a hard DENY — and an LLM judging paths was inconsistent (it approved a scratchpad
 * path and refused the same path minutes later, 2026-10-02). Operator decision
 * 2026-11-02: guards ASK, not block, wherever the action is recoverable. The prompt
 * hook keeps the one judgement that needs a model: a secret VALUE in the content.
 *
 * Silent (no decision) on the paths agents are told to use: the harness session
 * scratchpad, sibling repos, user data folders.
 * FAIL OPEN: a malformed payload prints nothing and exits 0, so the normal
 * permission flow runs. This is an ask gate, not a boundary.
 */
"use strict";
// @ts-check — types only, checked by checks.<system>.hook-types (tsconfig.json beside this file).
/** @typedef {import("@anthropic-ai/claude-agent-sdk").PreToolUseHookInput} PreToolUseHookInput */
/** @typedef {import("@anthropic-ai/claude-agent-sdk").SyncHookJSONOutput} SyncHookJSONOutput */
/** @typedef {import("@anthropic-ai/claude-agent-sdk/sdk-tools").FileWriteInput} FileWriteInput */
/** @typedef {import("@anthropic-ai/claude-agent-sdk/sdk-tools").FileEditInput} FileEditInput */
const fs = require("fs");
const os = require("os");
const path = require("path");

const HOME = os.homedir();
const SYSTEM_ROOTS = ["/etc/", "/usr/", "/var/", "/tmp/", "/System/", "/Library/", "/private/etc/", "/private/var/", "/private/tmp/"];
// The login paths are DATA in modules/_lib/login-config-paths.nix, also rendered as
// claude-guardrails.nix's Edit asks; read as text, as the Bash guard's Rule 1f reads
// secret-read-paths.nix. Unreadable or empty → every write under HOME asks (fail toward
// the prompt, not silence).
const LOGIN_PATHS_FILE = path.join(__dirname, "..", "..", "modules", "_lib", "login-config-paths.nix");
/** @returns {{ files: string[], dirs: string[] }} */
function loadLoginPaths() {
  let src;
  try {
    src = fs.readFileSync(LOGIN_PATHS_FILE, "utf8");
  } catch {
    return { files: [], dirs: [] };
  }
  const code = src.replace(/#.*$/gm, "");
  /** @param {string} name @returns {string[]} */
  const list = (name) => {
    const m = code.match(new RegExp(String.raw`\b${name}\s*=\s*\[([^\]]*)\]`));
    return m ? [...m[1].matchAll(/"([^"]+)"/g)].map((x) => x[1]) : [];
  };
  return { files: list("files"), dirs: list("dirs") };
}
const LOGIN_PATHS = loadLoginPaths();
const LOGIN_PATHS_LOADED = LOGIN_PATHS.files.length > 0 && LOGIN_PATHS.dirs.length > 0;
const LOGIN_FILES = LOGIN_PATHS.files.map((f) => path.join(HOME, f));
const LOGIN_DIRS = LOGIN_PATHS_LOADED ? LOGIN_PATHS.dirs.map((d) => path.join(HOME, d) + "/") : [HOME + "/"];

// Harness-provisioned working space, under a system root but meant for agents.
const SCRATCHPAD = /^\/(private\/)?tmp\/claude-\d+\/[^/]+\/[^/]+\/scratchpad(\/|$)/;

// APFS is case-insensitive and paths can be symlinks, so `~/.ZSHRC` or a link into
// /etc would slip past a plain string compare. Each rule is checked against the
// path as written AND its real path (the target's, or its nearest existing
// parent's for a file not yet written), case-folded on darwin.
/** @param {string} p */
const fold = (p) => (process.platform === "darwin" ? p.toLowerCase() : p);
const F_ROOTS = SYSTEM_ROOTS.map(fold);
const F_FILES = LOGIN_FILES.map(fold);
const F_DIRS = LOGIN_DIRS.map(fold);

/** @param {string} p @returns {string} */
function realish(p) {
  let head = p;
  const tail = [];
  for (;;) {
    try {
      return path.join(fs.realpathSync(head), ...tail);
    } catch (_) {
      const parent = path.dirname(head);
      if (parent === head) return p;
      tail.unshift(path.basename(head));
      head = parent;
    }
  }
}

/** @param {string} candidate @param {string} abs @returns {string | null} */
function verdictFor(candidate, abs) {
  const c = fold(candidate);
  if (F_FILES.includes(c) || F_DIRS.some((d) => c.startsWith(d))) {
    return `Write to ${abs} — a login/credential file Home Manager declares; it runs code or grants access next login. Allow anyway?`;
  }
  if (F_ROOTS.some((r) => c.startsWith(r))) {
    return `Write to ${abs} — an OS system path, outside the session scratchpad. Allow anyway?`;
  }
  return null;
}

/** @param {unknown} filePath @param {string | undefined} projectDir @returns {string | null} */
function verdict(filePath, projectDir) {
  if (typeof filePath !== "string" || !filePath) return null;
  const abs = path.resolve(projectDir || process.cwd(), filePath);
  // Silence is decided on the RESOLVED path only: a symlink planted in the scratchpad
  // that points at ~/.zshrc must still ask. (realish maps /tmp → /private/tmp, which
  // the allowlist regexes accept, so the spelled path is never needed for silence.)
  const real = realish(abs);
  const rc = fold(real);
  if (SCRATCHPAD.test(rc)) return null;
  for (const candidate of new Set([real, abs])) {
    const reason = verdictFor(candidate, abs);
    if (reason) return reason;
  }
  if (projectDir && filePath.split(/[\\/]/).includes("..")) {
    const rel = path.relative(path.resolve(projectDir), abs);
    if (rel.startsWith("..")) return `Write to ${abs} — a literal '../' escaping the project. Allow anyway?`;
  }
  return null;
}

if (require.main === module) {
  let raw = "";
  process.stdin.on("data", (d) => (raw += d)).on("end", () => {
    try {
      /** @type {Partial<PreToolUseHookInput>} */
      const input = JSON.parse(raw);
      const reason = verdict(/** @type {Partial<FileWriteInput | FileEditInput>} */ (input.tool_input || {}).file_path, process.env.CLAUDE_PROJECT_DIR || input.cwd);
      if (reason) {
        process.stdout.write(JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ ({
          hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: reason },
        })));
      }
    } catch (_) {
      // fail open: no output, normal permission flow
    }
    process.exit(0);
  });
}

module.exports = { verdict };

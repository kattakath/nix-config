#!/usr/bin/env node
/**
 * pretooluse-bash-guard.js — deterministic replacement for the former
 * `type: "prompt"` PreToolUse:Bash gate in .claude/settings.json.
 *
 * WHY THIS EXISTS (2026-08-19 incident): the prompt-type gate re-ran a fresh LLM
 * judgment call against a 4-rule natural-language prompt on EVERY single Bash
 * invocation. Three of those four rules are pure syntax (does argv0 match a
 * fixed list?) with zero need for semantic judgment, yet were paying LLM
 * latency (up to 15s) and — because a prompt is re-interpreted from scratch
 * each time with no memoization — inconsistent verdicts on similar commands.
 * It also had NO supervision: unlike every other decision-bearing hook in this
 * repo (Stop -> stop-gate.js), it could not be wrapped by superhook.js for
 * crash-safety/loop-breaking, because Claude Code evaluates prompt-type hooks
 * internally rather than spawning them as a subprocess superhook.js can
 * intercept (see superhook.js's own "Scope note" docstring). That combination
 * — unsupervised, non-deterministic, LLM-latency-per-call — is what made this
 * gate "frequent and annoying" (agent-parent conversation, 2026-08-19): it fired
 * on ordinary read-only lookups (a bare `find` for a settings file; `ls`+`ps`
 * inside an otherwise benign diagnostic one-liner) with no way to predict it in
 * advance and no aggregate visibility into how often it fired or why.
 *
 * FIX: port the same 4 rules to plain string/regex parsing (deterministic, near
 * -instant, fully unit-testable) and route through superhook.js — which already
 * lists "PreToolUse" in its DECISION_EVENTS set and already knows how to parse a
 * `{"decision":"block"}` payload from an inner command hook (proven
 * today by the Stop -> stop-gate.js wiring) — so a mis-firing/looping guard here
 * gets the exact same crash-safety and 3-strikes loop-breaker Stop already has,
 * which the old prompt hook structurally could never get.
 *
 * RULE NUMBERING — the "4 rules" above are the ORIGIN SET, not the current one.
 * Rules 1-4 are what the retired prompt gate carried and what this file first
 * ported; every number since is an addition made here. The code implements EIGHT
 * rules today: Rule 1 (Cloudflare API — terranix apply/destroy, wrangler,
 * api.cloudflare.com), Rule 1c (printing a secret VALUE), Rule 1d (building ON
 * raspberry), Rule 1e (dumping the environment, which holds the ambient Keychain
 * secrets), Rule 1f (a decrypted-secret PATH in any command's words), Rule 1g
 * (a nudge: deploying raspberry over the tunnel without `--hostname`), Rule 2
 * (Cloudflare docs fetches) and Rule 4 (no objection — NO decision, plus any
 * accumulated nudges as a bare `systemMessage`). Rule 3 was REMOVED 2026-10-07 (see below); its number
 * is left unused so the removal stays legible. Rule 1b was added after
 * the port and retired 2026-09-15 (see below). Numbers and letters are frozen
 * once assigned — a retired one is never reused — so every rule keeps the name
 * its test cases in .claude/hooks/tests/ and the incident notes already use.
 *
 * RULE 3 IS GONE (2026-10-07), AND ITS REASONING IS THE LESSON. It nudged a bare
 * `ls`/`find`/`stat`/`ps`/`kill` toward `mcp__desktop-commander__*`, on the
 * argument — quoted from the text this replaces — that it was "a TOOL-PREFERENCE
 * nudge, not a safety concern: nothing bad happens if `find` runs directly
 * instead of via the MCP tool."
 *
 * That was true when desktop-commander was a gateway server. It is now FALSE IN
 * THE OTHER DIRECTION, and the rule had quietly become the opposite of a
 * guardrail. Going through the MCP tool routes around THIS hook, around every
 * other PreToolUse hook, and around the whole permission system — `start_process`
 * is not the Bash tool. So the nudge was steering routine work off the guarded
 * path for no benefit.
 *
 * It was also naming a tool that cannot exist. Plugin MCP tools are
 * `mcp__plugin_<plugin>_<server>__<tool>`, so the live prefix is
 * `mcp__plugin_desktop-commander_desktop-commander__*` — the third time a
 * hardcoded MCP prefix in this fleet went stale (claude-guardrails.nix records
 * the first two), and a rule pointing at a non-existent tool is not a weak rule
 * but no rule.
 *
 * MEASURED LIVE before removal: `{"tool_name":"Bash","tool_input":{"command":"ls
 * -l /tmp"}}` piped into this file returned
 * `{"decision":"approve","systemMessage":"`ls` used standalone — prefer
 * mcp__desktop-commander__* …"}`. It was firing, via superhook's by-convention
 * discovery, on some of the most common commands there are. It also had ZERO test
 * coverage, alone among the rules here — the one rule nothing asserted was the one
 * that had inverted.
 *
 * NO OPPOSITE RULE CAN LIVE HERE: superhook's PreToolUse matcher is `"Bash"`, so
 * this file is only ever handed Bash calls and structurally cannot see an MCP
 * tool. desktop-commander is now the official plugin, which ships no such guard.
 *
 * DENY vs ASK (2026-11-02, operator decision): a rule hard-blocks only when the
 * damage is irreversible or a secret would print — terranix destroy, Rule 1c/1d/1e/1f.
 * Everything else that used to block now ASKS (`emitAsk`): `wrangler` and Rule 2.
 *
 * POLICY CHANGE (2026-08-19, a redirect-rule task): the plain "raw
 * request to api.cloudflare.com" sub-check of Rule 1 downgrades to a
 * non-blocking nudge (RULE1_API_HOST_BLOCKING = false below) — the same
 * nudge-not-block shape the since-removed Rule 3 used. Reason: the Cloudflare MCP's execute tool (named
 * mcp__cloudflare__execute at the time; read today's name from the session) had its OAuth grant confirmed (live
 * 9109 Unauthorized on both Rulesets and Page Rules writes, even after a full
 * reconnect) to NOT include WAF/Rulesets/Page-Rules write access — a limit of
 * Cloudflare's own official MCP app, not a fixable per-session scope — so the
 * MCP path is a genuine dead end for anything beyond DNS record CRUD. The
 * user holds a correctly-scoped personal CLOUDFLARE_API_TOKEN (Keychain) for
 * exactly these operations and explicitly asked to unblock raw calls after
 * being shown this tradeoff. The terranix apply/destroy check
 * (TERRANIX_MUTATING_APP) stayed gated (the bare `wrangler` check asks since 2026-11-02 — see DENY vs ASK) — those
 * mutate broader fleet infra (the raspberry tunnel) sight-unseen, a materially
 * bigger blast radius than one ad-hoc scoped API call. Flip
 * RULE1_API_HOST_BLOCKING to `true` to make it ASK again (an ask, not a block,
 * per the DENY vs ASK note above: a raw API call is recoverable).
 *
 * POLICY CHANGE (2026-09-22, publish-all-MCP-servers task): the terranix family
 * SPLITS. `-destroy` stays hard-blocked unconditionally; `-apply` downgrades to a
 * non-blocking nudge (RULE1_TERRANIX_APPLY_BLOCKING = false below).
 *
 * The 2026-08-19 note above justified the hard block with one word: apply/destroy
 * mutate fleet infra "sight-unseen". That word is what stopped being true, and
 * only for apply. Every `*-apply` app now renders its config, runs THREE guards
 * (empty-render, empty-state, drop-delta) and prints a full tofu plan before it
 * touches anything — so the operator sees the object list first. The block was
 * also self-defeating in practice: it fired on the sanctioned command while the
 * equivalent bare `tofu apply` in the same pinned state directory sailed through,
 * i.e. it pushed work AWAY from the guarded wrapper toward the unguarded path.
 * A guard that makes the safe route the inconvenient one is not a guard.
 *
 * `-destroy` keeps the hard block because none of that applies to it: teardown
 * has no plan worth reading (everything goes), the drop-delta guard is inverted
 * by design, and what the one surviving destroy app tears down is raspberry's ONLY
 * remote ingress — the tunnel, its ingress rules and the Access app in front of
 * sshd. That app vanished once on its own (2026-08-20) and took `ssh` plus both
 * deploy legs with it, leaving the LAN path as the sole way back in. Flip
 * RULE1_TERRANIX_APPLY_BLOCKING to `true` to make apply ASK (never block: an
 * apply prints its plan first, so it is the recoverable half).
 *
 * BOTH terranix halves match PER-SEGMENT, on a segment whose command is `nix run`
 * (after unwrap() peels wrappers and a `secret exec … --` prefix), plus the bodies
 * of `$(…)`/backticks. Until 2026-11-02 they were tested against the WHOLE command
 * string, so an `echo`, a `grep` or a `git commit -m` that merely NAMED the destroy
 * app was hard-blocked — the substring trap Rule 1d's comment records.
 *
 * RULE 1b IS RETIRED (2026-09-15). It hard-blocked the two live-fleet activations
 * this repo could launch — `deploy` and `darwin-rebuild switch --flake .#macos` —
 * because both reported SUCCESS while dropping the private [redacted] layer or
 * deploying a site-free raspberry. That layer was retired and folded into this repo,
 * so this tree now carries the real data and BOTH commands are the sanctioned
 * ones. The rule, its constants and its `permissions.deny` twin are all gone.
 *
 * RULE 1d REPLACED IT (2026-09-15), inverting what is dangerous: the risk is no
 * longer "which flake activates" but "which machine BUILDS". raspberry is a Pi 4 on
 * an SD card; a power cut mid-build corrupts the card and the fix needs hands on
 * the hardware. So 1d blocks the shapes that build ON the Pi (`--build-host <pi>`,
 * `deploy --remote-build`, `ssh <pi> nix build`, `--builders ssh://<pi>`) and
 * deliberately ALLOWS `--target-host` and `deploy --targets`, which build here and
 * only activate there. CI keeps that possible by warming the closure into Cachix
 * (.github/workflows/warm-raspberry-cache.yml).
 *
 * THIS HOOK IS NOT THE ONLY LAYER, AND MUST NOT BE (2026-09-06 audit). It runs
 * wrapped by superhook.js, whose FIRST job is crash safety: if this script
 * throws, times out, or exits non-zero, superhook (1.1.0+, kattakath/skills#192)
 * emits NO decision, so the call falls back to the normal permission flow and the
 * session is never wedged. (Before 1.1.0 it synthesized `{"decision":"approve"}`,
 * which on PreToolUse is an allow.) Either way a crash is a SILENT DISARM of
 * every rule here at once.
 * Measured 2026-09-15: retiring Rule 1b removed its constants but left the code
 * referencing them, and this file threw ReferenceError on EVERY Bash call —
 * approving everything, including the secret-egress block — with no gate noticing.
 * The fix is `.claude/hooks/tests/*.sh`, run by claude-config-lint.yml: each suite
 * asserts the must-BLOCK shapes, the must-stay-APPROVED shapes, AND that the hook
 * does not throw. Add a case there with every rule change.
 *
 * Contract (superhook.js, NOT the raw Claude Code hook protocol, since this
 * always runs wrapped): always exit 0; stdout is ONE of four shapes:
 *   EMPTY — no objection (noObjection below); the permission flow decides,
 *   `{"systemMessage":"..."}` — no objection plus a nudge, still NO decision,
 *   `{"decision":"block","reason":"...","systemMessage":"..."}`, or
 *   `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask",
 *     "permissionDecisionReason":"..."}}` (emitAsk below).
 * It NEVER emits `approve`/`allow`: that would skip the permission prompt for
 * every command no rule matched (measured — see noObjection). superhook 1.1.0
 * passes every shape through unchanged and keeps every PreToolUse block (a
 * repeated identical block is only logged as `loop-detected`; loop-breaking is
 * Stop-only), and an empty output stays empty.
 *
 * Input: hook JSON on stdin — tool_input.command.
 */
"use strict";
// @ts-check — types only, checked by checks.<system>.hook-types (tsconfig.json beside this file).
/** @typedef {import("@anthropic-ai/claude-agent-sdk").PreToolUseHookInput} PreToolUseHookInput */
/** @typedef {import("@anthropic-ai/claude-agent-sdk").SyncHookJSONOutput} SyncHookJSONOutput */
/** @typedef {import("@anthropic-ai/claude-agent-sdk/sdk-tools").BashInput} BashInput */
// `x.split("/").pop()` is cast to string below: split() always returns at least one element.

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const RULE1_API_HOST_BLOCKING = false; // see 2026-08-19 POLICY CHANGE above; true = ASK
const RULE1_TERRANIX_APPLY_BLOCKING = false; // see 2026-09-22 POLICY CHANGE above; true = ASK
// NOTE: `-destroy` is NOT covered by that flag and stays hard-blocked unconditionally.

// Rule 1: terranix apply/destroy apps that mutate Cloudflare infra via the API.
//
// Names DRIFT in BOTH directions, and this rule has been wrong each way. It
// used to read `cf-(?:tunnel|mcp)-(?:apply|destroy)`: `cf-mcp-*` was real, then
// was removed with the Opera/Kapture MCP servers (6ca8c46), while the terranix
// family that replaced it — `mcp-public-*` — was never added, so the one app
// this rule most needed to catch sailed straight through. Then that family was
// DELETED with its stack (2026-10-02, PR #737) and the alternation guarded a
// name no `nix run` can resolve. Derive this list from `nix flake show` when an
// infra app is added, renamed or removed, not from memory — the apps it names
// must still exist, or the rule reads as policy covering something it does not.
//
// Only `cf-tunnel` survives with both halves: of the terranix stacks only it
// exposes a `-destroy` app (the rest are plan/apply only —
// modules/parts/terranix.nix says why for each), so the DESTROY regex below has
// exactly one app to catch.
//
// THE APPLY REGEX IS DERIVED, NOT LISTED: it matches ANY flake app whose name
// ends in `-apply`. It used to be a hand-kept alternation, and it drifted twice —
// it named only cf-tunnel (the residue of a deleted `mcp-public` literal), then
// missed grafana-apply and github-apply when ADR-012 added those stacks. Every
// `*-apply` app in this flake is a terranix wrapper (read the set with
// `nix flake show`), so the suffix IS the family. CLAUDE.md states the policy
// this enforces — "ALWAYS *-plan first — every stack has one".
//
// Over-match is bounded: the name must END at `-apply` (`.#x-apply-foo` does not
// match), the segment must RUN `nix run`, and a match only nudges (no decision).
// A future non-terranix `*-apply` app would get the generic nudge, no worst case.
//
// Every wrapper has a REFUSING guard, so the nudge's claim holds for all of them;
// what differs is the worst case, which is why the nudge names it per stack —
// TERRANIX_APPLY_WORST_CASE below, verified in modules/parts/terranix.nix, not
// assumed. `checks.<system>.terranix-guard-knows-every-apply` fails the build when
// an `*-apply` package has no entry there, so a new stack cannot ship silently.
//
// Named TERRANIX_MUTATING_APP, not CF_*: several stacks are not Cloudflare, and
// a `CF_` prefix on a rule that catches `gcp-budget-apply` is the same
// misdescription this header warns about one paragraph up.
//
// The shape handles the two evasions a bare `\.#` misses: a quoted flake ref, and
// the `github:kattakath/nix-config#…` form that runs the same app without a
// checkout. Anchored at `^`: main() tests it against each UNWRAPPED segment
// (terranixRun), so only a segment that RUNS `nix run` can match — a mention
// inside an echo, a grep pattern or a commit message cannot. Capture 1 is the
// stack name, the key into TERRANIX_APPLY_WORST_CASE.
const TERRANIX_MUTATING_APP =
  /^(?:\S*\/)?nix\s+run\s+(?:-\S+\s+)*["']?(?:\.|github:kattakath\/nix-config)#([a-z][a-z0-9-]*)-apply(?=$|[\s"';)|&])/;

/** @type {Record<string, string>} */
const TERRANIX_APPLY_WORST_CASE = {
  "cf-tunnel": "a site-free render blanks raspberry's ingress",
  "cf-zones": "a render under the record floor DELETES mail records",
  "cf-access-org": "un-imported state, or reverting a dashboard auth_domain",
  "gcp-foundation": "a render declaring NO state bucket",
  "gcp-budget": "DELETES the spend alarm, leaving billing unwatched",
  "cf-mcp-portals": "a dropped portal or server DELETES every user's Google grant for its app and disconnects that connector",
  "hc-checks": "a render dropping a check DELETES its dead-man alarm, and silence reads as healthy",
  grafana: "a render dropping an object DELETES it in Grafana Cloud (alert rules, the contact point, a datasource whose key exists nowhere else)",
  github: "a dropped ruleset DELETES a fleet repo's branch protection, and a stale template pin rolls every ruleset back",
  "gws-chrome": "every row is force-installed on every enrolled browser, and a dropped row stays forced while state says it is gone",
  "cf-ai-search": "a replaced or dropped instance DELETES every indexed item, the whole RAG corpus, which lives nowhere else",
  "cf-gateway": "a dropped warp enrollment app or policy stops every new WARP registration, and a gateway_settings PUT nulls any field the render omits",
};

// The DESTROY half of that family, split out 2026-09-22 so `apply` can relax
// while teardown stays hard-blocked. See the POLICY CHANGE note in the header.
const CF_TERRANIX_DESTROY =
  /^(?:\S*\/)?nix\s+run\s+(?:-\S+\s+)*["']?(?:\.|github:kattakath\/nix-config)#cf-tunnel-destroy\b/;

// Rule 1c — the two ways a secret VALUE reaches stdout, and therefore this
// session's transcript.
//
// Matched in BOTH views this file keeps, because each sees exactly what the
// other structurally cannot:
//
//   WHOLE-COMMAND, anchored at command position (CMD_POS below) — catches the
//     substitution shapes, `echo $(secret reveal K)` and the backtick form,
//     which splitTopLevel cannot see at all: it splits on ; | & and newlines,
//     never on `$(`, so a substitution is INTERIOR to one segment whose argv0
//     is `echo`. Measured against five evasion shapes when this rule was
//     written: an argv0-per-segment match missed three of them, a
//     whole-command match caught 5/5.
//
//   PER-SEGMENT, against each segment with its transparent WRAPPER PREFIX
//     removed (unwrap() below) — catches what a prefix hides from that anchor.
//     Measured 2026-10-02: `sudo`, `env FOO=1`, `timeout 5`, `nice`, `command`,
//     `xargs`, `eval "…"`, `nix develop -c` and `sh -c '…'` each walked a
//     `secret reveal` straight past the whole-command anchor, which needs
//     start-of-string or a separator and a wrapper token is neither. For the
//     wrapper set Claude Code's own permission matcher strips (`timeout`,
//     `time`, `nice`, `command`, …) this hook was therefore WEAKER than the
//     `Bash(secret reveal *)` deny rule it exists to backstop.
//
// Neither view replaces the other, and their union needs no shell parser.
//
// WHAT THIS DOES NOT CLAIM — measured, not assumed. Still NOT matched:
//   - a wrapper prefix stacked deeper than unwrap()'s 256-iteration bound;
//   - a quoted payload whose quotes are BACKSLASH-ESCAPED inside an outer
//     payload (`sh -c "sh -c 'sh -c \"…\"'"`), and anything past segments()'
//     existing depth cap of 3;
//   - indirection through a program this file cannot enumerate: an operator's
//     own wrapper script, `python3 -c` reaching os.system, a shell function, a
//     here-doc fed to a shell. Enumeration cannot finish, by construction.
// So this is a HABIT guard, not a security boundary — the same thing upstream
// says of a permission rule, that it "covers the invocation Claude usually
// produces and isn't a security boundary around the program". The layers that
// actually hold are named further down, at the rule body: the Keychain's own
// ACL prompts, and not having the value ambient at all (`secret unbind`).
//
// `secret reveal` is the CLI's one printing verb (the keychain-secrets capsule). It
// exists so printing is deliberate and greppable; this rule is the grep.
// Anchored at COMMAND POSITION — start, or after a separator / substitution
// opener. A bare \bsecret\s+reveal\b matched the literal text ANYWHERE, so
// `git commit -m "...secret reveal..."` and `grep 'secret reveal'` were blocked
// as if they were leaks. This rule blocked its own commit within a minute of
// being written, then blocked the command that tried to fix it — which is the
// argument for command-position anchoring rather than a substring match, and
// why FALSE POSITIVES are this rule's known failure mode. That is also why the
// per-segment half above anchors at the START of an already-unwrapped segment
// instead of widening CMD_POS into a "separator OR wrapper token" alternation:
// widening a whole-command match is the substring direction that blocked this
// rule's own carrier commit twice.
// The separator must not be BACKSLASH-ESCAPED. A grep alternation inside a
// quoted argument is a regex, not a pipe into a command — and it blocked a
// search for this rule's own call sites. A real pipe is never written escaped.
const CMD_POS = String.raw`(?:^|(?<!\\)[\n;|&(]|\$\(|\x60)\s*`;
// The lookbehind above suppresses a separator preceded by a backslash, so a
// regex alternation (`grep 'a\|secret reveal b'`) is not read as a pipeline.
// On its own that is a BYPASS: in `printf 'a\\' | secret reveal K` the `\\` is
// an escaped backslash and the `|` is a REAL pipe, but the lookbehind sees only
// "backslash, then |" and steps aside. A lookbehind cannot count backslashes.
// So collapse escaped PAIRS to a non-backslash placeholder first; whatever
// backslash survives is genuinely escaping the character after it. Length is
// preserved (two chars in, two out) so reported offsets stay meaningful.
/** @param {string} c */
const unescapePairs = (c) => c.replace(/\\\\/g, "\0\0");
const SECRET_REVEAL = new RegExp(CMD_POS + String.raw`(?:\S*/)?secret\s+reveal\b`);
// The bypass that matters more: the agent does not need the CLI at all.
// `security find-generic-password -w` (or -g) prints the value directly, and
// blocking only `secret reveal` would be security theatre. -w prints the
// password alone; -g prints it to stderr alongside the attributes.
const SECURITY_PRINTS_VALUE = new RegExp(
  CMD_POS + String.raw`(?:\S*/)?security\b[^\n|;&]*\bfind-(?:generic|internet)-password\b[^\n|;&]*(?:\s-w\b|\s-g\b)`,
);
// ---- Rule 1e: dumping the environment (2026-10-21) --------------------------
// The keychain-secrets loader exports every BOUND secret into every shell —
// zsh's .zshenv, bash's $BASH_ENV — and so into this Bash tool too. That is
// ambient ON PURPOSE (docs/secrets-and-keychain.md § The threat model), so any
// command that prints the whole environment is a Rule 1c leak with no `secret`
// in it anywhere.
//
// THE INCIDENT. A read-only /hygiene auditor checked the locale with
// `env | grep -E '^(LANG|LC_)'`. `^LANG` is a PREFIX: it matched
// LANGCHAIN_API_KEY, LANGFUSE_SECRET_KEY and LANGFUSE_PUBLIC_KEY, three values
// landed in a subagent transcript, and the operator rotated them. That is why a
// FILTER downstream does not rescue a dump here. Whether a pattern can match a
// secret's NAME is exactly the judgement that failed, and this hook cannot make
// it either: the names live in the Keychain index, and a verdict that read this
// process's own environment would not be testable.
//
// Matched PER-SEGMENT, after the same unwrap() peel the other rules use, on the
// segment's own words — never a substring of the whole command — so text that
// merely MENTIONS `env` (a commit message, a grep pattern) stays approved.
// The verbs and their dumping shapes were MEASURED, not recalled: each ran in
// `env -i` with one dummy exported variable, under /bin/bash 3.2 and `zsh -f`,
// and the output was searched for its value:
//   dumps     env, env -u X, env FOO=1 (no command), printenv, set, export,
//             export -p, export -n, declare/typeset bare or -x -p -px,
//             bash `declare +x`, zsh `typeset -m PATTERN`
//   does not  env -i, printenv NAME, export -p NAME, export -f, set -o, set +,
//             declare -f / -F, zsh `typeset +x`, readonly, local, compgen -e
// `typeset +x` is blocked anyway: it is quiet in zsh but dumps in bash, and
// one rule for both shells beats a shell-sniffing branch for a rare shape.
//
// WHAT THIS DOES NOT CLAIM — measured gaps, listed the way Rule 1c lists its own:
//   - a dump inside a COMMAND SUBSTITUTION (`echo $(env)` or the backtick form).
//     Rule 1c's whole-command CMD_POS view would see it, but a backtick is a
//     CMD_POS opener, so a markdown-quoted `env` in a commit message would block
//     that commit — Rule 1c's own carrier-commit failure. Capturing a dump into a
//     variable is not a habit shape; a commit message about this rule is.
//   - an UNQUOTED `sh -c env`: segments() unwraps a QUOTED payload only.
//   - a program that reads the environment itself: `python3 -c` with os.environ,
//     `node -p process.env`, `jq -n env`, `ps -E`. Enumeration cannot finish.
//   - ONE named variable that happens to be a secret (`printenv SOME_API_KEY`,
//     `echo "$SOME_API_KEY"`). Naming it is a deliberate act, and telling it
//     from LANG needs the Keychain index this hook cannot read.
// And one known FALSE POSITIVE, on the side this file fails toward: a heredoc
// body is split into lines like any other text (see splitTopLevel), so a body
// line that IS a bare `env` blocks even under `cat <<'EOF'`. The block message
// says to write such a file with the Write tool.
const ENV_DUMP_VERBS = new Set(["printenv", "set", "export", "declare", "typeset"]);
// A redirection is not an operand: `env > f` and `env 2>/dev/null` are still a
// bare `env`. A bare operator owns the next token as its target, and
// splitTopLevel splits on `&`, so `2>&1` arrives here as a dangling `2>`.
const REDIRECT_TOK = /^\d*(?:>>?|<|>\||<>|>&|<&)/;
const REDIRECT_OP_ONLY = /^\d*(?:>>?|<|>\||<>|>&|<&)$/;
/** @param {string} s @returns {string[]} */
function operandWords(s) {
  const out = [];
  const toks = s.split(/\s+/).filter(Boolean);
  for (let i = 0; i < toks.length; i++) {
    if (REDIRECT_TOK.test(toks[i])) {
      if (REDIRECT_OP_ONLY.test(toks[i])) i++;
      continue;
    }
    out.push(toks[i]);
  }
  return out;
}
// Returns the dumping verb, or null. `--help`/`--version` print usage, not the env.
/** @param {string} w */
const asksUsage = (w) => w === "--help" || w === "--version";
/** @param {string} segment @returns {string | null} */
function envDump(segment) {
  // A subshell or group is not a command: `(env | grep X)` splits to `(env`.
  const s = segment.replace(/^[({\s]+/, "").replace(/[\s)}]+$/, "");
  const { tail } = unwrap(s);
  const prefix = s
    .slice(0, s.length - tail.length)
    .split(/\s+/)
    .filter(Boolean)
    .map((t) => /** @type {string} */ (t.split("/").pop()).toLowerCase());
  // `command -v env` LOOKS UP a name. unwrap() peels `command` and eats `-v` as a
  // wrapper flag, which would leave the bare `env` this rule blocks.
  if (prefix.some((t, i) => t === "command" && /^-[a-z]*v/i.test(prefix[i + 1] || ""))) return null;
  const words = operandWords(tail);
  // `env` is a TRANSPARENT_WRAPPER, so unwrap() has already peeled it and argv0
  // can never be "env". It dumps when NOTHING is left to run — unless -i (or a
  // lone `-`) emptied the environment first.
  const envAt = prefix.lastIndexOf("env");
  if (envAt >= 0 && !words.length) {
    const after = prefix.slice(envAt + 1);
    const emptied = after.some((t) => t === "-" || t === "--ignore-environment" || /^-[a-z0-9]*i/i.test(t));
    return emptied || after.some(asksUsage) ? null : "env";
  }
  if (!words.length) return null;
  const verb = /** @type {string} */ (words[0].split("/").pop()).toLowerCase();
  if (!ENV_DUMP_VERBS.has(verb)) return null;
  const args = words.slice(1);
  if (args.some(asksUsage)) return null;
  const flags = args.filter((a) => /^[-+]/.test(a));
  const named = args.length > flags.length;
  switch (verb) {
    case "set": // `set -e`, `set -o pipefail` and `set +` print no values
      return args.length ? null : verb;
    case "printenv": // `printenv -0` (GNU, which is first on PATH here) still dumps
    case "export":
      return named ? null : verb;
    default: // declare, typeset
      // -m takes a PATTERN, which is a filter over every name — the incident's shape.
      if (flags.some((f) => /^-[a-z]*m/i.test(f))) return verb;
      if (named) return null;
      return flags.length && flags.every((f) => /^-[fF]+$/.test(f)) ? null : verb;
  }
}

// ---- Rule 1f: a decrypted-secret PATH in a command's words (2026-10-30) ------
// The user-scope `Read()` denies on these paths (claude-guardrails.nix) bind only
// the readers Claude Code RECOGNISES. A 2026-10-30 audit probed two that it does
// not, against a nonexistent file so nothing leaked: `curl --data-binary @<path>`
// and `openssl dgst <path>` both RAN — and this project allows `Bash(curl:*)`.
// That file already names this hook as "the deeper, tested layer", and a deny
// rule "has no command-position anchor to reach for"; this rule is that layer.
//
// ONE SOURCE OF TRUTH. The paths are READ at runtime from
// modules/_lib/secret-read-paths.nix (its `absolute` and `underHome` lists — the
// same data the Read() denies render), never restated here. That file sits two directories up from this one in every
// checkout that carries this hook, because superhook finds the hook by
// convention in the repo root; `__dirname` is used, not CLAUDE_PROJECT_DIR, which
// is the session's LAUNCH cwd.
// A parse that comes back EMPTY is the silent-vacuum failure that file warns
// about, so it is LOUD here: every Bash call then carries a "DISARMED" message,
// and the rule1f suite fails in CI (it asserts the parse against an awk count of
// the same file, and against nix-instantiate where nix exists).
//
// WHAT COUNTS. Each segment (and every `sh -c`/`eval` payload, and every `$(…)`/
// backtick body — see substitutionBodies) is split into quote-aware WORDS, and a
// word is a hit when, after peeling a redirection, a `--opt=`/`VAR=`/`k=` prefix,
// a glued short flag, an `@`/`<` and a `file://`, it BEGINS with a listed path
// followed by `/` or nothing. Word-level, not substring, and that is what keeps
// prose safe: a quoted commit message is ONE word that begins with prose, so the
// path inside it never begins a word. (Rule 1c blocked its own carrier commit
// twice by matching a substring; this rule's test suite asserts it does not.)
//
// DIRECTORY VS CONTENT, decided: the secret is the CONTENT. Names are public —
// every one is spelled out in secrets/secrets.nix — so the commands that only
// LIST or STAT (`ls`, `stat`, `test`/`[`, `readlink`, `realpath`) may name the
// directory or a file in it. Every other command blocks on the bare directory
// too, because `cp -r`, `tar`, `grep -r` and `cd` all reach the content from it.
// A search tool's PATTERN is text, not a file, so the pattern word of grep/rg/
// `git grep` is skipped — and only that word: `grep . <path>` still blocks.
//
// WHAT THIS DOES NOT CLAIM — the same habit-guard caveat as Rule 1c:
//   - a path BUILT at runtime (`cat /run/$X/key`, `cd /run && cat agenix/key`, a
//     relative path from a cwd inside the directory) or written in a spelling the
//     list does not carry (a symlink of the operator's own);
//   - a substitution inside a command that ALSO has a heredoc: the heredoc body is
//     data (Claude Code's own commit shape), and this file does not parse
//     heredocs, so no `$(…)` is unpacked from such a command;
//   - a program that opens the file itself (`python3 -c 'open(…)'` with the path
//     assembled, a script of the operator's own).
// And one known FALSE POSITIVE: a top-level heredoc body line that BEGINS with a
// listed path blocks (splitTopLevel splits it into its own segment), the same
// limit Rule 1e documents. The block message routes that case to the Write tool.
const SECRET_PATHS_FILE = path.join(__dirname, "..", "..", "modules", "_lib", "secret-read-paths.nix");
function loadSecretPaths() {
  let src;
  try {
    src = fs.readFileSync(SECRET_PATHS_FILE, "utf8");
  } catch {
    return { absolute: [], underHome: [] };
  }
  // Line comments first: the header prose quotes Nix syntax. No string in either
  // list contains `#`, so a whole-line strip cannot cut one.
  const code = src.replace(/#.*$/gm, "");
  /** @param {string} name @returns {string[]} */
  const list = (name) => {
    const m = code.match(new RegExp(String.raw`\b${name}\s*=\s*\[([^\]]*)\]`));
    return m ? [...m[1].matchAll(/"([^"]+)"/g)].map((x) => x[1]) : [];
  };
  return { absolute: list("absolute"), underHome: list("underHome") };
}
const SECRET_PATHS = loadSecretPaths();
const SECRET_PATHS_LOADED = SECRET_PATHS.absolute.length > 0 && SECRET_PATHS.underHome.length > 0;
// Every spelling a home-relative path arrives in. `"$HOME"/…` lands here too,
// because quotes are removed from a word before it is compared.
const SECRET_PREFIXES = [
  ...SECRET_PATHS.absolute,
  ...SECRET_PATHS.underHome.flatMap((p) => ["~", "$HOME", "${HOME}", os.homedir()].map((h) => `${h}/${p}`)),
].map((p) => p.replace(/\/+$/, ""));
// Commands that never open a file's CONTENT. See DIRECTORY VS CONTENT above.
const NAME_ONLY_ARGV0 = new Set(["ls", "stat", "test", "[", "readlink", "realpath"]);
const PATTERN_ARGV0 = new Set(["grep", "egrep", "fgrep", "rg", "ag", "ack"]);

// Quote-aware whitespace split, quotes kept (they are removed per word later).
/** @param {string} s @returns {string[]} */
function shellWords(s) {
  const out = [];
  let cur = "";
  let quote = null;
  for (let i = 0; i < s.length; i++) {
    const ch = s[i];
    if (quote) {
      if (ch === "\\" && quote === '"' && i + 1 < s.length) {
        cur += ch + s[++i];
        continue;
      }
      if (ch === quote) quote = null;
      cur += ch;
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      cur += ch;
      continue;
    }
    if (ch === "\\" && i + 1 < s.length) {
      cur += ch + s[++i];
      continue;
    }
    if (/\s/.test(ch)) {
      if (cur) out.push(cur);
      cur = "";
      continue;
    }
    cur += ch;
  }
  if (cur) out.push(cur);
  return out;
}
// The path a word names, with its argument decoration peeled, or null if none.
// Returns "bare" for the directory itself, "inside" for anything under it.
/** @param {string} word @returns {"bare" | "inside" | null} */
function secretPathIn(word) {
  let w = word.replace(/['"]/g, "");
  w = w.replace(/^\d*[<>]+&?/, ""); // glued redirection: <f, >f, 2>f
  w = w.replace(/^[({]+/, "").replace(/[)};]+$/, ""); // subshell / group / substitution edges
  w = w.replace(/^-{0,2}[A-Za-z_][\w.-]*=/, ""); // --opt=, VAR=, if=, k= (curl -F k=@f)
  w = w.replace(/^-[A-Za-z](?=[@/~$<])/, ""); // glued short flag: -d@f, -o/path
  w = w.replace(/^[@<]+/, "");
  w = w.replace(/^file:\/\//, "");
  for (const p of SECRET_PREFIXES) {
    if (w === p) return "bare";
    if (w.startsWith(`${p}/`)) return /[^/]/.test(w.slice(p.length)) ? "inside" : "bare";
  }
  return null;
}
// The pattern word of a search tool is text, not a file. Returns the index set
// of words to skip: every `-e`/`--regexp` value, else the first operand.
/** @param {string[]} words @param {number} start @returns {Set<number>} */
function patternWordIndexes(words, start) {
  const skip = new Set();
  let sawE = false;
  for (let i = start; i < words.length; i++) {
    const w = words[i];
    if (w === "-e" || w === "--regexp") {
      skip.add(++i);
      sawE = true;
    } else if (/^--regexp=/.test(w) || /^-e./.test(w)) sawE = true;
  }
  if (sawE) return skip;
  for (let i = start; i < words.length; i++) {
    if (words[i] === "--") {
      skip.add(i + 1);
      break;
    }
    if (!words[i].startsWith("-")) {
      skip.add(i);
      break;
    }
  }
  return skip;
}
// "bare" | "inside" | null for one segment.
/** @param {string} seg @returns {"bare" | "inside" | null} */
function secretPathSegment(seg) {
  const words = shellWords(seg);
  const tailWords = shellWords(unwrap(seg).tail);
  const a0 = tailWords.length ? /** @type {string} */ (tailWords[0].replace(/^[({]+/, "").split("/").pop()).toLowerCase() : "";
  if (NAME_ONLY_ARGV0.has(a0)) return null;
  let skip = new Set();
  // The tail is the suffix of the segment, so its word i is the segment's word
  // (offset + i) — the skip set is computed in tail space, then shifted.
  const offset = words.length - tailWords.length;
  if (PATTERN_ARGV0.has(a0)) skip = patternWordIndexes(tailWords, 1);
  else if (a0 === "git" && tailWords[1] === "grep") skip = patternWordIndexes(tailWords, 2);
  /** @type {"bare" | "inside" | null} */
  let hit = null;
  words.forEach((w, i) => {
    if (hit === "inside" || skip.has(i - offset)) return;
    hit = secretPathIn(w) || hit;
  });
  return hit;
}
// `$(…)` and backtick bodies, outside single quotes. Skipped entirely for a
// command carrying a heredoc: see WHAT THIS DOES NOT CLAIM above.
/** @param {string} cmd @returns {string[]} */
function substitutionBodies(cmd) {
  if (/<<(?!<)/.test(cmd)) return [];
  const out = [];
  let single = false;
  // Tracked so an apostrophe INSIDE double quotes (`"don't $(…)"`) does not read
  // as opening a single-quoted region and hide the substitution after it.
  let double = false;
  for (let i = 0; i < cmd.length; i++) {
    const ch = cmd[i];
    if (ch === "\\" && !single) {
      i++;
      continue;
    }
    if (ch === "'" && !double) single = !single;
    if (single) continue;
    if (ch === '"') double = !double;
    if (ch === "$" && cmd[i + 1] === "(") {
      let depth = 1;
      let j = i + 2;
      for (; j < cmd.length && depth; j++) {
        if (cmd[j] === "(") depth++;
        else if (cmd[j] === ")") depth--;
      }
      out.push(cmd.slice(i + 2, depth ? j : j - 1));
      i += 1; // re-scan the body too, so nested substitutions are reached
    } else if (ch === "`") {
      const j = cmd.indexOf("`", i + 1);
      out.push(cmd.slice(i + 1, j < 0 ? cmd.length : j));
      if (j < 0) break;
      i = j;
    }
  }
  return out;
}

// `switch` vs `build`/`check`/`--dry-run` — only `switch` actually activates.
// Matched per-SEGMENT alongside an `argv0 === "darwin-rebuild"` test rather
// than as one big regex over the whole command, so flag ORDER is irrelevant.
const DARWIN_SWITCH_VERB = /\bswitch\b/;
// Commands that activate something. Used only for the non-blocking Bedrock
// heads-up below — never to block (see § Rule 1b retirement, 2026-09-15: this
// repo now carries its own real data, so activating it is no longer a trap).
const ACTIVATION_ARGV0 = new Set(["darwin-rebuild", "home-manager"]);

// ---- Rule 1d: never BUILD on raspberry (2026-09-15) -----------------------------
// raspberry is a Pi 4 on an SD card. A build there is slow, and a power cut mid-build
// corrupts the card — recoverable only by physically reflashing it
// (docs/raspberry-sd-flashing-runbook.md, ~40 min), which defeats the entire
// remotely-managed design. The Pi must only ever SUBSTITUTE a closure CI already
// built and pushed to Cachix (.github/workflows/warm-raspberry-cache.yml).
//
// This blocks the SHAPES that make the Pi build, and deliberately NOT the ones
// that build elsewhere and only activate there:
//   BLOCKED   nixos-rebuild … --build-host <pi>     (builds ON the Pi)
//   BLOCKED   deploy … --remote-build               (deploy-rs, same effect)
//   BLOCKED   ssh <pi> … nix build / nixos-rebuild  (a build in a remote shell)
//   ALLOWED   nixos-rebuild … --target-host <pi>    (builds HERE, activates there)
//   ALLOWED   deploy --targets .#raspberry          (remoteBuild = false)
// The distinction is the whole point: --target-host is the sanctioned path.
// The host was renamed 2026-12. `(?:-\d+)?` keeps an avahi-renamed
// `raspberry-2.local` blocked (avahi once gave the host a `-3` suffix); `(?![\w-])` stops
// `raspberry` matching `raspberry-pi-imager` or `raspberrypi.local`, which the plain
// `\b` the call sites add would allow (a hyphen is a word boundary).
const PI_HOSTS = String.raw`(?:\S+@)?raspberry(?:-\d+)?(?:\.kattakath\.com|\.local)?(?![\w-])`;
// --build-host pointing at the Pi, in any spelling (=, space, quoted).
const BUILD_HOST_PI = new RegExp(String.raw`--build-host[=\s]+["']?` + PI_HOSTS + String.raw`\b`, "i");
// deploy-rs' own flag for the same thing.
const DEPLOY_REMOTE_BUILD = /--remote-build\b/;
// `ssh <pi> … nix build|nixos-rebuild|nix-build` — a build dispatched into the Pi.
// `[\s\S]*`, NOT `[^\n|;&]*`. That character class existed to stop a match
// spanning two commands back when the splitter was quote-blind — but it also
// stopped the match at a separator INSIDE the remote payload, so
// `ssh raspberry 'true && nix build …'` sailed straight through. Segments are
// quote-bounded now (splitTopLevel), so the segment IS the boundary and the
// class only re-opened the hole it was meant to close.
const SSH_BUILD_ON_PI = new RegExp(
  String.raw`\bssh\b[\s\S]*\b` + PI_HOSTS + String.raw`\b[\s\S]*\b(?:nix(?:os-rebuild|-build)?\s+build|nixos-rebuild|nix-build)\b`,
  "i",
);
// A remote BUILDER pointed at the Pi (`--builders ssh://…raspberry`, `--store ssh://…`).
const BUILDERS_PI = new RegExp(String.raw`--(?:builders|store)[=\s]+["']?ssh(?:-ng)?://` + PI_HOSTS, "i");

// ---- Rule 1g: deploying raspberry over the tunnel it may restart (2026-11-03) ----
// `deploy.nodes.raspberry.hostname` is the TUNNELLED name (modules/parts/deploy.nix),
// so a plain `deploy --targets .#raspberry` rides the cloudflared connector. When
// the new generation's activation stops cloudflared, it cuts the deploy's own
// SSH; magic rollback then restores the old GENERATION but not the running
// units, and cloudflared + caddy stay STOPPED. Measured 2026-10-21: a 13-minute
// outage, ended by starting them by hand over the LAN. The LAN path
// (`--hostname <pi-lan-ip>`) does not ride the connector, so it survives that.
//
// A NUDGE, not an ask (RULE1G_DEPLOY_TUNNEL_ASKING = false): most deploys do not
// restart cloudflared, the risk is recoverable over the LAN, and operator policy
// (2026-11-02, DENY vs ASK above) adds no new asks. Know what that buys: the
// systemMessage reaches the OPERATOR, after the command is already allowed — a
// heads-up, not a gate. Flip the flag to make it ASK.
//
// Matched per-segment on a `deploy` argv0 (unwrap() peels `nix develop -c`), so
// a commit message or an echo that names the command stays silent. Fires on a
// flake ref whose fragment is `raspberry` (`.#raspberry`, `.#raspberry.system`, a
// `github:` ref), positional or after `--targets`. NOT on a bare `deploy` with
// no ref, which fans out over every node: CLAUDE.md already forbids that shape,
// and telling a flag VALUE from a ref needs deploy's whole flag table.
// deploy-rs spells the override only `--hostname` (pinned deploy-rs
// src/cli.rs: `#[arg(long)] hostname`, no short form).
const RULE1G_DEPLOY_TUNNEL_ASKING = false;
const DEPLOY_PI_REF = /(?:^|\s)["']?[^\s"'#]*#raspberry(?:\.[^\s"']*)?["']?(?=\s|$)/;
const DEPLOY_HOSTNAME = /(?:^|\s)--hostname(?:=|\s|$)/;
/** @param {string} tail */
function deploysPiOverTunnel(tail) {
  // `tail` starts at `deploy`; only deploy's OWN argv counts, so everything
  // after a bare `--` (extra `nix build` args) is dropped first.
  const args = tail.replace(/^\S+/, "").split(/\s--(?=\s|$)/)[0];
  return DEPLOY_PI_REF.test(args) && !DEPLOY_HOSTNAME.test(args);
}

// ---- the Bedrock trap (2026-08-30) -----------------------------------------
// CLAUDE_CODE_USE_BEDROCK lives in the login Keychain, so it SURVIVES any
// activation. Its companions AWS_REGION/AWS_PROFILE do NOT: since 2026-09-15 no
// repo declares them, so they are ordinary runtime state — the shell or the
// Keychain (`secret set AWS_PROFILE`), the hand-placed ~/.aws/config, and an SSO
// token in ~/.aws/sso/cache that expires every few hours. Any of those can be
// absent while the Keychain flag still says "use Bedrock": Bedrock stays selected
// with no region and no profile, Claude Code can reach no model, and the agent
// needed to fix it is the thing that just died.
// What CLOSES that trap is modules/home/claude-bedrock-gate.nix, which unsets
// the flag for a shell where no identity resolves. All this hook carries is the
// inverse heads-up below — identity live, flag off — and it is a nudge, never a
// block.
// PRESENCE is the test, not the value: per the operator, merely having the
// variable set selects Bedrock, so `=0` is not a safe "off".
const bedrockSelected = process.env.CLAUDE_CODE_USE_BEDROCK !== undefined;
const awsIdentityLive = ["AWS_REGION", "AWS_PROFILE"].filter((v) => process.env[v]);
// Rule 1/2: an http(s) URL's host, extracted so "cloudflare" merely appearing in
// a path/query on a local host is never mistaken for a real API call. `i` flag:
// schemes are case-insensitive (`HTTP://...` is shell/curl-valid and was
// previously missed — 2026-08-19 push-review finding).
const URL_HOST = /https?:\/\/([^/\s"'<>]+)/gi;
/** @param {string} h */
const isLocalHost = (h) => /^(127\.0\.0\.1|localhost|0\.0\.0\.0|\[::1\])(:\d+)?$/i.test(h);
/** @param {string} h */
const isCloudflareApiHost = (h) => /^(api\.cloudflare\.com|[^.]+\.[^.]*\bapi\.cloudflare\.com)$/i.test(h) || h.toLowerCase() === "api.cloudflare.com";
/** @param {string} h */
const isCloudflareDocsHost = (h) => /(^|\.)developers\.cloudflare\.com$/i.test(h);

/** @param {"block"} decision @param {string} reason @param {string} [systemMessage] @returns {never} */
function emit(decision, reason, systemMessage) {
  if (decision !== "block") throw new Error(`emit() only blocks; got ${decision} (use noObjection)`);
  process.stdout.write(JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ ({ decision, reason, systemMessage: systemMessage || reason })));
  process.exit(0);
}

// NO OBJECTION is SILENCE, never `approve` (2026-11-07). On PreToolUse the
// deprecated `decision: "approve"` maps to `permissionDecision: "allow"`, and an
// allow SKIPS the permission prompt (https://code.claude.com/docs/en/hooks —
// PreToolUse decision control). Exit 0 with no output "has no decision to report,
// so the tool call continues through the normal permission flow" (same page). So
// a guard that only ever objects must say nothing when it has no objection, or it
// grants permission for every command no rule matched. Measured 2026-11-07 on
// 2.1.300 (`claude -p`, default mode, a scratch project with no allow rule):
// `touch` with a silent hook was DENIED (no one to answer the prompt); with
// `{"decision":"approve"}` it RAN. An ask rule was NOT bypassed by either approve
// or allow (both denied, as the docs say ask/deny rules are evaluated regardless).
// A nudge is `systemMessage` alone: measured, it grants nothing (denied likewise).
/** @param {string} [systemMessage] @returns {never} */
function noObjection(systemMessage) {
  if (systemMessage) process.stdout.write(JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ ({ systemMessage })));
  process.exit(0);
}

// ASK, not block: the operator gets Claude Code's permission prompt with `reason`
// and decides. Headless (`-p`) a declined or unattended ask reaches Claude as this
// same reason. Whether a hook ask PROMPTS in an interactive bypass session is NOT
// settled (it was silent on 2.1.323): the one record is "the bypass floor" comment in
// modules/home/claude-guardrails.nix. Measured 2026-11-02 on 2.1.296:
// `additionalContext` beside an ask does NOT reach Claude, so the
// one line must serve both readers. Stays-deny rules keep `emit("block")`: superhook's
// loop breaker only counts that shape.
/** @param {string} reason @returns {never} */
function emitAsk(reason) {
  process.stdout.write(JSON.stringify(/** @satisfies {SyncHookJSONOutput} */ ({
    hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: reason },
  })));
  process.exit(0);
}

// ---- top-level command segmentation (best-effort, not a full shell parser) ----
// Splits on ;, &&, ||, |, and newlines — the granularity the retired prompt rule
// reasoned in ("this AND that", "piped into").
//
// QUOTE-AWARE, since 2026-09-16, and that is a correctness fix rather than
// polish. The previous splitter was a bare regex, so a ';' or a NEWLINE inside a
// quoted string read as a command boundary. That was survivable while every rule
// was gated on a segment's argv0 — a fragment of prose has a harmless argv0 —
// but the `sh -c` unwrap below made it reachable: a multi-line `git commit -m`
// whose body quoted `bash -c '<a blocked shape>'` had that line split into its
// own segment, unwrapped, and BLOCKED. This file's own test suite records the
// rule blocking its carrier commit twice already; that would have been a third.
//
// Not a shell parser. It tracks single quotes, double quotes and a backslash
// escape outside single quotes. Heredocs, $'…' and nested command substitution
// are out of scope — and every one of them fails toward MORE segments, i.e.
// toward the old behaviour, never toward silently merging two real commands.
/** @param {string} cmd @returns {string[]} */
function splitTopLevel(cmd) {
  const out = [];
  let cur = "";
  let quote = null;
  for (let i = 0; i < cmd.length; i++) {
    const ch = cmd[i];
    if (quote) {
      // Inside single quotes a backslash is literal; inside double quotes it escapes.
      if (ch === "\\" && quote === '"' && i + 1 < cmd.length) {
        cur += ch + cmd[++i];
        continue;
      }
      if (ch === quote) quote = null;
      cur += ch;
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      cur += ch;
      continue;
    }
    if (ch === "\\" && i + 1 < cmd.length) {
      cur += ch + cmd[++i];
      continue;
    }
    if (ch === ";" || ch === "\n" || ch === "|" || ch === "&") {
      // Consume the second character of `&&` / `||` so it does not open an
      // empty segment.
      if ((ch === "&" || ch === "|") && cmd[i + 1] === ch) i++;
      out.push(cur);
      cur = "";
      continue;
    }
    cur += ch;
  }
  out.push(cur);
  return out.map((x) => x.trim()).filter(Boolean);
}

// UNWRAP `sh -c` (2026-09-16). Every per-argv0 rule — 1d above all — asks "what
// command is this segment?" and falls through to `default: false` when the
// answer is unknown. An interpreter wrapper makes it permanently unknown:
// `bash -c '<anything>'` has argv0 === "bash", so the guard APPROVED a build on
// the Pi's SD card, and would approve every other per-argv0 rule's shape too.
//
// Anchored to the START of an already-split segment, NOT at a regex
// command-position over the whole string. That ordering is the fix: splitting
// first means a wrapper quoted inside someone's prose is still part of that
// prose's segment, so it is never mistaken for a wrapper that would RUN.
//
// It used to carry its OWN inline copy of the wrapper-prefix list
// (`sudo|doas|env|exec|nohup|setsid|time|nice`), already drifted from
// TRANSPARENT_WRAPPERS below by two names. That copy is GONE: segments() feeds
// this regex the UNWRAPPED tail instead, so the one token walk in unwrap() is
// the only place wrapper names are listed.
const SHELL_DASH_C_SEG = new RegExp(
  String.raw`^(?:\S*/)?(?:ba|z|da|k|a)?sh\s+-[a-zA-Z]*c\s+(['"])([\s\S]*)\1\s*$`,
  "i",
);
// A wrapper whose whole remaining argument is ONE quoted word is the same
// indirection by another spelling: `eval "<payload>"`,
// `nix develop -c '<payload>'`. Same capture shape as SHELL_DASH_C_SEG (quote
// at 1, payload at 2) so segments() can try either and read m[2] regardless.
// Only consulted when unwrap() actually CONSUMED a prefix — a bare quoted blob
// that was never introduced by a wrapper is data, not a payload.
const QUOTED_PAYLOAD = /^(['"])([\s\S]*)\1$/;

// The wrapper segment is KEPT as well as expanded: other rules still reason
// about it, and the payload's own segments are appended so `segs[i]` stays
// aligned with `rawSegs[i]`. Depth-capped at 3 for `bash -c "bash -c '…'"`.
/** @param {string} cmd @param {number} [depth] @returns {string[]} */
function segments(cmd, depth = 0) {
  const raw = splitTopLevel(cmd);
  if (depth >= 3) return raw;
  const out = [];
  for (const seg of raw) {
    out.push(seg);
    const { tail, stripped } = unwrap(seg);
    const m = tail.match(SHELL_DASH_C_SEG) || (stripped ? tail.match(QUOTED_PAYLOAD) : null);
    if (m && m[2].trim()) out.push(...segments(m[2], depth + 1));
  }
  return out;
}

// Transparent wrappers: each execs the REST of the segment, so the command that
// actually runs is a LATER token, not this one. `env`/`doas`/`nohup`/`setsid`
// were missing, which hid `env nixos-rebuild … --build-host raspberry` from every
// per-argv0 rule for the same reason `bash -c` did.
//
// `timeout`/`xargs`/`builtin`/`eval`/`noglob` were missing for exactly as long,
// and measured 2026-10-02 they hid `--build-host raspberry`, a bare `wrangler` and
// a `secret reveal` from every rule that reasons per-argv0. The first three of
// those are also in the fixed wrapper set Claude Code's OWN permission matcher
// strips before testing a deny rule, so their absence here made this hook
// weaker than the `permissions.deny` entries it exists to backstop.
const TRANSPARENT_WRAPPERS = new Set([
  "sudo",
  "doas",
  "exec",
  "command",
  "builtin",
  "eval",
  "noglob",
  "time",
  "timeout",
  "nice",
  "env",
  "nohup",
  "setsid",
  "stdbuf",
  "ionice",
  "xargs",
]);
// Wrapper flags that CONSUME the next token. Skipping the flag but not its value
// leaves argv0 === the username (`sudo -u alice nix …` -> "alice"), which falls
// through to default-approve just as silently as the wrapper itself did.
//
// Add only flags that are UNAMBIGUOUS across the set above. `-I` is xargs'
// replace-string and nothing else's; `-n` is deliberately ABSENT, because
// `sudo -n` takes no value and consuming one would eat the real command — the
// numeric rule below covers `nice -n 5` / `xargs -n 1` without that risk.
const WRAPPER_FLAGS_WITH_VALUE = new Set(["-u", "--user", "-g", "--group", "-C", "-p", "--prompt", "-I"]);
// A wrapper's own NUMERIC argument: `timeout 5`, `timeout 0.5s`, `nice -n 5`,
// `xargs -n 1 -P 4`. Consumed only once a wrapper has been seen. Safe where a
// value-consuming flag entry is not: no command is named `5`, so this cannot
// swallow a real argv0.
const WRAPPER_NUMERIC_ARG = /^\d+(?:\.\d+)?[smhd]?$/;
// `nix … develop … -c|--command <payload>` runs the payload, so the payload is
// argv0's real answer. Scoped to `develop` ON PURPOSE: `nix run`, `nix build`
// and bare `nix` are commands several rules reason about by name (Rule 1d's
// `case "nix"`, Rule 1's terranix match), and putting `nix` in the set above would hide
// all of them.
const SECRET_EXEC_PREFIX = /^(?:\S*\/)?secret\s+exec\s+(?:\S+\s+)*?--\s+/;
const NIX_DEVELOP_COMMAND =
  /^(?:\S*\/)?nix\s+(?:\S+\s+)*?develop\b(?:\s+\S+)*?\s+(?:-c|--command)\s+/i;

// Peel a segment's transparent prefix — leading VAR=val assignments, wrapper
// names, those wrappers' own flags and numeric arguments, and a
// `nix develop … -c` — and return what is left plus whether anything went.
//
// ONE token walk, THREE consumers: argv0() below, segments()' payload unwrap,
// and Rule 1c's per-segment half. Before 2026-10-02 the first had this walk,
// the second re-listed the wrapper names as its own inline regex, and the third
// did not ask at all and matched the raw string — which is why a wrapper prefix
// defeated Rule 1c completely while Rule 1d survived `sudo` but not `timeout`.
/** @param {string} segment @returns {{ tail: string, stripped: boolean }} */
function unwrap(segment) {
  let s = segment.trim();
  let sawWrapper = false;
  // ONE loop, not two. `env FOO=1 cmd` interleaves an assignment with a wrapper,
  // and two sequential loops stop at the first token that is not of the kind the
  // loop they are in is scanning for.
  //
  // Every branch below strictly SHORTENS s, so this terminates on its own. The
  // explicit bound is belt-and-braces against a future branch that consumes
  // nothing: a hang here is worse than a throw, since a throw at least fails
  // OPEN immediately (to the normal permission flow) instead of stalling the turn.
  // 256 is far past any real command and costs nothing (measured: a 200k-char
  // argument decides in well under a second). A wrapper stack DEEPER than that
  // is not peeled — and is also not the failure this rule is for, which is "a
  // printing command nobody meant to run", not a 257-deep evasion. The file
  // header is explicit that an agent with a shell can defeat any in-CLI check.
  for (let guard = 0; guard < 256; guard++) {
    const nd = s.match(NIX_DEVELOP_COMMAND);
    if (nd) {
      s = s.slice(nd[0].length).trim();
      sawWrapper = true;
      continue;
    }
    // `secret exec K=V … -- CMD` execs CMD with secrets in its env — the
    // sanctioned way to run every terranix app (docs/map/infra.md), so it is a
    // transparent wrapper too. Peeled only when the `--` is there.
    const se = s.match(SECRET_EXEC_PREFIX);
    if (se) {
      s = s.slice(se[0].length).trim();
      sawWrapper = true;
      continue;
    }
    const front = s.match(/^(\S+)\s*/);
    if (!front) break;
    const tok = front[1];
    const rest = s.slice(front[0].length);
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(tok)) {
      s = rest;
      continue;
    }
    // Path-stripped, so `/usr/bin/sudo` is skipped like a bare `sudo`. The old
    // list compared the RAW token, so an absolute path defeated it.
    if (TRANSPARENT_WRAPPERS.has(/** @type {string} */ (tok.split("/").pop()).toLowerCase())) {
      s = rest;
      sawWrapper = true;
      continue;
    }
    // Both branches below are gated on sawWrapper: a leading `-flag` or a bare
    // number at the head of a segment is the real command's own business, and
    // consuming it would misread argv0.
    if (sawWrapper && tok.startsWith("-")) {
      s = rest;
      if (WRAPPER_FLAGS_WITH_VALUE.has(tok)) {
        const val = s.match(/^(\S+)\s*/);
        if (val) s = s.slice(val[0].length);
      }
      continue;
    }
    if (sawWrapper && WRAPPER_NUMERIC_ARG.test(tok)) {
      s = rest;
      continue;
    }
    break;
  }
  // `s` is sliced, never re-joined, so a segment with nothing to peel comes
  // back byte-identical but for the outer trim: prose is not rewritten before a
  // rule reads it.
  return { tail: s, stripped: sawWrapper };
}

// First real token of a segment, path prefix stripped.
/** @param {string} segment @returns {string} */
function argv0(segment) {
  const head = unwrap(segment).tail.match(/^(\S+)/);
  return head ? /** @type {string} */ (head[1].split("/").pop()).toLowerCase() : "";
}

function main() {
  let stdin = "";
  try {
    stdin = fs.readFileSync(0, "utf8");
  } catch {
    /* no stdin */
  }
  /** @type {Partial<PreToolUseHookInput>} */
  let payload = {};
  try {
    payload = JSON.parse(stdin);
  } catch {
    noObjection();
  }
  const cmd = String((payload.tool_input && /** @type {Partial<BashInput>} */ (payload.tool_input).command) || "");
  if (!cmd.trim()) noObjection();

  // Computed once for the wrangler check (Rule 1) — argv0() strips path prefixes, so
  // `/opt/homebrew/bin/wrangler` and `./wrangler` are caught the same as a
  // bare `wrangler` (a raw-string regex previously missed both — 2026-08-19
  // push-review finding).
  // rawSegs keeps the FULL text of each segment (Rule 1d needs the flags, not
  // just argv0 — it matches on --build-host/--remote-build/--builders); segs is
  // the argv0-per-segment view every other rule reasons in.
  // tails is a THIRD view in the same index space: rawSegs[i] with its
  // transparent wrapper prefix peeled off, so its HEAD is segs[i]. Rule 1c
  // matches against it, because its anchor needs the real command FIRST.
  // Same index space throughout, so `segs[i]` is `rawSegs[i]`'s command name.
  const rawSegs = segments(cmd);
  const tails = rawSegs.map((seg) => unwrap(seg).tail);
  const segs = rawSegs.map(argv0);
  const nudges = [];

  // ---- Rule 1: Cloudflare API calls (terranix apply/destroy, wrangler, api.cloudflare.com) ----
  // Per-segment (see TERRANIX_MUTATING_APP): every segment's unwrapped tail, plus
  // the segments of each `$(…)`/backtick body, so `x=$(nix run .#…)` still counts.
  // A leading `(`/`{` is a subshell or group, not a command: stripped before the peel.
  const runViews = [...rawSegs, ...substitutionBodies(cmd).flatMap((b) => segments(b))].map(
    (seg) => unwrap(seg.replace(/^[({\s]+/, "")).tail,
  );
  /** @param {RegExp} re */
  const terranixRun = (re) => runViews.find((t) => re.test(t));
  if (terranixRun(CF_TERRANIX_DESTROY)) {
    emit(
      "block",
      "Runs a terranix Cloudflare DESTROY app, which tears down live infra via the API.",
      "This DESTROYS Cloudflare infra and tofu has no rollback. Re-run it manually if that is genuinely the intent.",
    );
  }
  const applyRun = terranixRun(TERRANIX_MUTATING_APP);
  if (applyRun) {
    // apply-only by here: the destroy branch above already returned.
    if (RULE1_TERRANIX_APPLY_BLOCKING) {
      emitAsk("Runs a terranix apply app, which mutates live infra via the API. Ran the stack's *-plan first? Allow anyway?");
    }
    // Non-null: applyRun is the string this same non-global regex just matched in
    // terranixRun, so exec() cannot miss (a /g flag would break that via lastIndex).
    const stack = /** @type {RegExpExecArray} */ (TERRANIX_MUTATING_APP.exec(applyRun))[1];
    const worst = TERRANIX_APPLY_WORST_CASE[stack];
    nudges.push(
      `Applies live infra via terranix (${stack}). Run its *-plan first: ` +
        "`tofu apply` has NO rollback. The wrapper's own REFUSING guard runs before tofu, " +
        `but it is a floor, not a review${worst ? ` — worst case here, ${worst}` : ""}.`,
    );
  }
  // (Rule 1b RETIRED 2026-09-15 — it blocked `deploy` and public-`#macos`
  // activation because both silently dropped the private [redacted] layer.
  // That layer is gone: this repo carries its own real data, so both commands
  // are now the correct, sanctioned ones. Its constants were deleted with it.)

  // ---- Rule 1d: never BUILD on raspberry ----------------------------------------
  // See the constants above for the full why. Ranked with the blocks because the
  // damage is physical: a power cut during an SD-card build corrupts the card and
  // the fix needs hands on the hardware.
  //
  // Matched PER-SEGMENT and gated on that segment's argv0, never as a substring
  // of the whole command — the same discipline the retired Rule 1b used, and for
  // the same reason: a `git commit -m "…--build-host raspberry…"` or an `echo` that
  // merely MENTIONS the shape must not be blocked. (Measured the day this rule
  // landed: a substring match blocked the very commit that introduced it.)
  {
    const buildsOnPi = rawSegs.some((seg, i) => {
      switch (segs[i]) {
        case "nixos-rebuild":
          return BUILD_HOST_PI.test(seg);
        case "deploy":
          return DEPLOY_REMOTE_BUILD.test(seg);
        case "ssh":
          return SSH_BUILD_ON_PI.test(seg);
        case "nix":
        case "nix-build":
          return BUILDERS_PI.test(seg) || BUILD_HOST_PI.test(seg);
        default:
          return false;
      }
    });
    if (buildsOnPi) {
      emit(
        "block",
        "This builds ON raspberry (a Pi 4 on an SD card). A build there is slow, and a power cut mid-build corrupts the card — which then needs a physical reflash (~40 min, docs/raspberry-sd-flashing-runbook.md) and defeats the remotely-managed design.",
        "The Pi should only SUBSTITUTE. CI warms the whole raspberry closure into Cachix on every closure change (.github/workflows/warm-raspberry-cache.yml), so after that lands use `nix run --inputs-from . nixpkgs#nixos-rebuild-ng -- switch --flake .#raspberry --target-host ismail@raspberry.kattakath.com --sudo` (builds HERE, activates there) or `nix develop -c deploy --targets .#raspberry` — over the LAN (`--hostname <pi-lan-ip>`) when it restarts cloudflared, per docs/map/hosts.md. If the Mac still wants to BUILD instead of fetch, the cache is merely not warm yet — or Nix negatively cached an earlier 404 for up to an hour; retry with `--narinfo-cache-negative-ttl 0` rather than moving the build onto the Pi.",
      );
    }
  }
  // ---- Rule 1g: deploying raspberry over the tunnel (no --hostname) --------------
  // After Rule 1d on purpose: a `--remote-build` deploy has already blocked.
  if (tails.some((t, i) => segs[i] === "deploy" && deploysPiOverTunnel(t))) {
    const why =
      "deploys raspberry over the Cloudflare tunnel (no `--hostname`). If this generation restarts cloudflared (any nixpkgs bump can), activation cuts the deploy's own SSH and magic rollback leaves cloudflared + caddy STOPPED — a 13-min outage on 2026-10-21.";
    if (RULE1G_DEPLOY_TUNNEL_ASKING) emitAsk(`This ${why} Allow anyway?`);
    nudges.push(
      `This ${why} Pass \`--hostname <pi-lan-ip>\` (the LAN path, docs/map/hosts.md), or accept the self-cut risk when cloudflared is not restarting.`,
    );
  }
  // ---- Rule 1c: printing a secret into the transcript ------------------------
  // Ranked with the blocks, not the nudges, for the reason the others are: it
  // succeeds and does its damage silently. A printed secret is not an error —
  // it is a value in a .jsonl that persists for cleanupPeriodDays (set in the
  // `settings` block in modules/home/default.nix; Claude Code's default is 30),
  // with no built-in redaction, and `/feedback` uploads that file.
  //
  // This is layer 4 of five, and the weakest of them by construction: superhook
  // FAILS OPEN if this script throws, and an agent with a shell can defeat any
  // in-CLI check (`script -q /dev/null` flips isatty while still capturing).
  // What actually holds is layer 1 (Keychain ACL prompts) and layer 2 (the
  // high-privilege secrets are not ambient at all — `secret unbind`). This rule
  // exists to make a leak LOUD AND DELIBERATE rather than habitual, which is
  // precisely the failure it was written for: three leaks in one session, all
  // from a printing command nobody meant to run.
  //
  // Not a veto. The operator runs either form by hand whenever they want, and
  // `secret reveal` is the right answer when a script genuinely needs the value
  // in its own process.
  // Match against the pair-collapsed form (see unescapePairs) so an escaped
  // BACKSLASH before a real separator cannot hide the command after it.
  // Two views (see the Rule 1c constants for why neither suffices alone): the
  // whole command, and each segment with its wrapper prefix peeled off. Both
  // are pair-collapsed first, and `tails` already includes the `sh -c`/`eval`
  // payloads segments() appended.
  const views = [unescapePairs(cmd), ...tails.map(unescapePairs)];
  /** @param {RegExp} re */
  const leaksVia = (re) => views.some((v) => re.test(v));
  if (leaksVia(SECRET_REVEAL) || leaksVia(SECURITY_PRINTS_VALUE)) {
    const via = leaksVia(SECRET_REVEAL) ? "`secret reveal`" : "`security find-generic-password -w/-g`";
    emit(
      "block",
      `${via} prints a secret VALUE to stdout, which lands verbatim in this session's transcript (~/.claude/projects/**.jsonl, kept for cleanupPeriodDays (modules/home/default.nix), no redaction).`,
      "Use the verb that fits: `secret copy KEY` hands it to the human via a concealed pasteboard; `secret exec KEY -- CMD` puts it only in the child's env; `secret fp KEY` proves which value it is (digest + length + mdat) without disclosing it. If you genuinely need it printed, run it yourself.",
    );
  }
  // ---- Rule 1e: dumping the environment --------------------------------------
  // Ranked with Rule 1c, for the same reason: it succeeds, and the damage is a
  // value in a transcript. Same caveat too — a habit guard, not a boundary. Any
  // process in the tree can still read the environment; what this stops is the
  // reflexive `env | grep …` that did it on 2026-10-21. See the constants.
  {
    const verb = rawSegs.map(envDump).find(Boolean);
    if (verb) {
      emit(
        "block",
        `\`${verb}\` prints the WHOLE environment, and the keychain-secrets loader exports every bound secret into every shell — this Bash tool included — so each value lands verbatim in this session's transcript. A filter does not make it safe: on 2026-10-21 \`env | grep -E '^(LANG|LC_)'\` printed LANGCHAIN_API_KEY and LANGFUSE_SECRET_KEY.`,
        "Read ONE variable by name: `printenv NAME` (or `echo \"$NAME\"`); for the locale, `locale`. To test a variable is set without printing it: `[ -n \"${NAME+x}\" ] && echo set`. To see which secrets are ambient: `secret ls --long` (names and their env bindings, never values). If this is text rather than a command — a heredoc body, a file you are writing — write it with the Write tool. Why: docs/secrets-and-keychain.md § The threat model. If you genuinely need the dump, run it yourself.",
      );
    }
  }
  // ---- Rule 1f: a decrypted-secret path in a command's words -----------------
  // Ranked with 1c/1e: a read of these files succeeds silently and its damage is
  // a value in a transcript, or one sent off the machine. See the constants.
  if (!SECRET_PATHS_LOADED) {
    nudges.push(
      `Rule 1f DISARMED: no secret paths parsed from ${SECRET_PATHS_FILE}, so a decrypted-secret path in a command is NOT being blocked. Fix the file or loadSecretPaths().`,
    );
  } else {
    const pathViews = [...rawSegs, ...substitutionBodies(cmd).flatMap((b) => segments(b))];
    const hits = pathViews.map(secretPathSegment).filter(Boolean);
    if (hits.length) {
      emit(
        "block",
        `This command names a path whose content is a DECRYPTED SECRET (the list in modules/_lib/secret-read-paths.nix). The Read() deny on those paths binds only the readers Claude Code recognises; \`curl --data-binary @<path>\` and \`openssl dgst <path>\` both ran past it (2026-10-30 audit), so this rule blocks the path in ANY command's words.`,
        "To check a secret is present, list or stat it: `ls`, `stat`, `test -r` are allowed (names are public in secrets/secrets.nix). To prove which value a Keychain secret holds without disclosing it: `secret fp KEY`; to hand one to a program: `secret exec KEY -- CMD`. To edit an agenix secret: `agenix -e` inside `nix develop`. If this is text rather than a command — a heredoc body, a file you are writing — write it with the Write tool. If you genuinely need the content, run it yourself.",
      );
    }
  }
  // A legitimate activation (`darwin-rebuild switch`, `home-manager switch`)
  // is approved — but if the AWS identity vars are live while the Keychain switch
  // is currently OFF, the trap is merely disarmed, not gone: restoring that one
  // Keychain entry re-arms it. Worth one line, never a block.
  if (!bedrockSelected && awsIdentityLive.length) {
    const activates = rawSegs.some(
      (seg, i) => ACTIVATION_ARGV0.has(segs[i]) && DARWIN_SWITCH_VERB.test(seg),
    );
    if (activates) {
      nudges.push(
        `${awsIdentityLive.join("/")} present but CLAUDE_CODE_USE_BEDROCK unset — Bedrock is currently OFF, so this activation is safe. It re-arms the moment that Keychain entry returns; \`nix-bedrock-gate\` reports the live verdict.`,
      );
    }
  }

  if (segs.includes("wrangler")) {
    emitAsk(
      "Direct `wrangler` call — a Cloudflare API change (Workers/Pages/D1/KV/R2/Queues); the claude.ai Cloudflare connector (mcp__claude_ai_cloudflare__*) is the usual route. Allow anyway?",
    );
  }
  {
    let m;
    URL_HOST.lastIndex = 0;
    while ((m = URL_HOST.exec(cmd))) {
      const host = m[1].split(/[/:]/)[0];
      if (isLocalHost(m[1])) continue; // a loopback URL is never a Cloudflare API call
      if (host.toLowerCase() === "api.cloudflare.com") {
        const reason = `Direct HTTP request to ${host} — a Cloudflare API endpoint.`;
        if (RULE1_API_HOST_BLOCKING) {
          emitAsk(`${reason} The claude.ai Cloudflare connector (mcp__claude_ai_cloudflare__*) is the usual route. Allow anyway?`);
        }
        // Non-blocking by default (see 2026-08-19 POLICY CHANGE in file header).
        nudges.push(`${reason} (the claude.ai Cloudflare connector (mcp__claude_ai_cloudflare__*) lacks Rulesets/Page-Rules write scope — raw call allowed.)`);
      }
      // ---- Rule 2: Cloudflare docs lookups ----
      if (isCloudflareDocsHost(host)) {
        emitAsk(`Direct fetch of ${host} — the claude.ai Cloudflare connector's docs tool (mcp__claude_ai_cloudflare__docs) is the usual route. Allow anyway?`);
      }
    }
  }

  // ---- Rule 3: REMOVED 2026-10-07 — it pointed the wrong way. See the header. ----
  // Do not re-add a nudge toward an MCP file/process tool from here. Going through
  // one bypasses this hook, and the rule numbering keeps the gap visible on purpose.

  // ---- Rule 4: no objection — silence, plus any accumulated nudges ----
  // NOT an approve: see noObjection(). The normal permission flow decides.
  noObjection(nudges.length ? nudges.join(" | ") : undefined);
}

// Test seam: print the parsed path lists, so the suite asserts the parse against
// the Nix file instead of restating the list. superhook never passes arguments.
if (process.argv[2] === "--list-secret-paths") {
  process.stdout.write(JSON.stringify(SECRET_PATHS));
  process.exit(0);
}

try {
  main();
} catch (/** @type {any} */ e) {
  // Never let a bug here wedge the session — superhook.js also crash-safes this,
  // but fail open locally too.
  // No decision: a crash falls back to the normal permission flow, never to allow.
  process.stdout.write(JSON.stringify({ systemMessage: `pretooluse-bash-guard error (ignored): ${String(e && e.message)}` }));
  process.exit(0);
}

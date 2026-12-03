# Reading Claude Code hook messages in this repo

This repo's hooks (where each one is wired: [`map/claude-code.md`](map/claude-code.md) § `.claude/hooks/`)
surface messages that the Claude Code harness labels with error-adjacent words even when nothing is broken. This is
the decoder: **scan the first keywords of the message, not the harness label.**

| You see | It actually is | Action |
|---|---|---|
| *(silence at turn end)* | Stop-gate approved **without evaluating any Nix** — one of its no-op exits (each bare `approve()` call, and the message-less `finishOk()` at the end of `.claude/hooks/stop-gate.js`). A Nix check that ran always says so (next row). | None |
| `✔︎ stop-gate: …passed…` / `⚠︎ stop-gate: …syntax only…` | Approve, with provenance (host check ran / degraded advisory). | None (⚠︎: rely on CI for full eval) |
| `⚠︎ stop-gate: …could not COMPLETE — the ENVIRONMENT failed…` | **Nothing is wrong with your tree.** `nix` ran but the *machine* failed under it — EPERM on a `~/.cache/nix` lock, disk full, fd exhaustion. No edit can clear it, so the gate approves with provenance instead of trapping the agent. | Re-run the check by hand; CI is authoritative |
| `✘ stop-gate BLOCKED — <category>: …` | **Not a malfunction.** The gate refusing to end the turn — git purity, a `.nix` syntax error and `nix flake check` failing among others; the full list is the header of `.claude/hooks/stop-gate.js`. Addressed to the agent, which must fix the repo before stopping. | Let the agent fix; it self-resolves |
| `superhook: inner <event> hook crashed (exit N) — safe-approving…` | The hook script itself broke; superhook **fails open** so the session is never wedged. Incident logged. | `/superhook-review` later |
| `superhook: <event> hook blocked Nx with an identical reason and was overridden…` | Loop-breaker: the gate kept failing identically (likely a gate bug, not a config bug). Logged. | `/superhook-review` |
| `Rule 1f DISARMED: no secret paths parsed from …secret-read-paths.nix…` | **A real gap, not noise.** The Bash guard reads its decrypted-secret path list from `modules/_lib/secret-read-paths.nix` at runtime, and got nothing — the file moved or its list layout changed. The command still runs; only that one rule is off. | Fix the file or `loadSecretPaths()` in `.claude/hooks/pretooluse-bash-guard.js`; `.claude/hooks/tests/rule1f-secret-path-argv.sh` goes red on the same cause |
| `This deploys raspberry over the Cloudflare tunnel (no --hostname)…` | **A heads-up, not a block** (Bash guard Rule 1g). The deploy is already running. It matters only when the new generation restarts cloudflared: then the deploy cuts its own SSH, and magic rollback leaves cloudflared + caddy stopped. | Usually none. On a nixpkgs bump, re-run with `--hostname <pi-lan-ip>` (docs/map/hosts.md) |
| A permission prompt quoting one line that ends `Allow anyway?` | **An ASK, not a block** (since 2026-11-02): a guard handing you the decision — `wrangler`, a Cloudflare docs fetch, a write outside the usual paths, `rm -rf`, force-push and similar. Declining hands the same line to the agent as its reason. In an unattended run it is a deny. | Approve or decline |
| `PreToolUse:Write hook error: [<the whole rubric>…]: DENY: <reason>` | **The misleading one.** Usually a *policy decision*, not an error: the prompt-based secret judge declining a write whose CONTENT embeds a secret value (write-target paths ASK instead, above). The harness renders prompt hooks as `[prompt text]: verdict`, so the hook's own ~40-line rubric is echoed before the verdict. **Only the text after the final `]:` matters.** | Read that final reason; if it looks wrong, `/pretooluse-review` |

## Why the labels mislead

- The harness prefixes every non-approve hook outcome with "error", including deliberate
  DENY/block decisions.
- `type: "prompt"` hooks (the Write|Edit gate) cannot be wrapped by `superhook`, and
  their full prompt is echoed in the rendering — the verdict hides at the end. Shortening
  the rubric would trade judge accuracy for cosmetics; not worth it.
- Command hooks under `superhook` always self-identify (`superhook:` / `stop-gate`),
  fail open on crashes, and break identical-reason loops after 3 hits — a hook problem is
  therefore loud but never session-fatal.

## Triage entry points

- `/superhook-review` — crash/loop incidents from the supervised command hooks.
- `/pretooluse-review` — gate REJECTIONS for Bash and Write|Edit, read from the harness's
  own OTel `tool_decision` stream (`~/.local/state/claude-otel/events.jsonl`). Prompt-type
  hooks keep no log of their own, but the stream records the `decision`, the `source`, and
  the deciding `hook_name` first-hand.

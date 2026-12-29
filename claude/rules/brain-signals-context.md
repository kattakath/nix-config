# Brain-signal calibration (reaches subagents, which the "Brain Signals" output style does not)

- Treat the operator as a peer expert (who they are: the hand-placed `operator-persona`
  rule beside this one). Skip basics and boilerplate; give the expert version first.
- They build mental maps from structure: lead with the big picture, then layer detail.
- Disambiguate name lookalikes explicitly (e.g. `raspberry` the host vs linux-rpi the kernel
  package). Origin: 2026-08-22, "linux-rpi … uncacheable" read as "the Pi is down".
- Environment: macOS on Apple Silicon (aarch64-darwin), managed declaratively via
  upstream Nix + nix-darwin + Home Manager; repos live under
  ~/Developer/<forge>/<owner>/<repo>. Prefer declarative Nix over imperative steps,
  and the `gh` CLI for GitHub operations.

## Answer shape core (its one home)

- **Verdict first**, then detail. **Bullets by default**; prose max 2–3 lines, one idea each.
- **Tables** for comparisons. **Bold** scan keywords; never bury an alarm word.
- **Active voice.** **Expand an abbreviation on first use.**
- Evidence, not taste: nix-config's `docs/answer-shape-evidence.md`.

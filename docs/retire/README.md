# `docs/retire/` — what each phase retired

One file per phase, `docs/retire/phase-<name>.toml`. `residue-gate` (see
`packages/residue-gate.nix`) reads every file here and fails when a listed identifier
still appears in any repo of `.claude/skills/fleet-doctor/fleet-repos.txt`, on its default
branch (design spec §9a). `residue-gate --phase <name>` checks only that phase's entries.

## Schema

```toml
[[retired]]
identifier  = "torrentStack"      # matched as a fixed string (git grep -F), case-sensitive
kind        = "option"            # path | option | plugin-id | launchd-label | job-name |
                                  # secret-handle | shared-copy | check-name
replacement = "torrent-ops"       # what to use now; printed in the report
phase       = "phase-1"           # the phase that retired it

[allow]
paths = ["docs/superpowers/**"]   # globs of paths that may still name a retired identifier
```

- **Every field of `[[retired]]` is required.** An unknown `kind` is an error.
- **`[allow] paths`** are fnmatch globs against the repo-relative path; `*` also crosses
  `/`. They apply to every repo and add up across files.
- **Always allowed, no entry needed:** `docs/retire/**` and `packages/residue-gate-test.py`.
- **Allow only history** (dated ADRs, specs, plans); living docs, comments and assertion
  messages must be current.

## Output and exit codes

| Exit | Output |
|---|---|
| 0 | `residue-gate: N repo(s), 0 hit(s)` |
| 1 | one `RESIDUE <repo>:<path>:<line> <identifier> (retired in <phase>, use <replacement>)` per hit |
| 2 | `could not scan <repo>: <reason>` (a failed clone or grep; takes precedence over 1) |

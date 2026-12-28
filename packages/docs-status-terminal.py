#!/usr/bin/env python3
"""docs-status-terminal: every ADR, plan and spec opens its Status with ONE word from a closed
vocabulary, and an open one does not stay open past its window.

Usage: docs-status-terminal.py <repo-root> <now-epoch-seconds> [max-open-days]

- Files: docs/*-adr.md, docs/superpowers/plans/*.md, docs/superpowers/specs/*.md.
- The Status line is the first line in the first 40 that names `Status` (bold or not, `:`
  inside or outside the bold). Its first word, upper-cased, must be in TERMINAL or OPEN.
- An OPEN status must carry an ISO date; older than max-open-days (default 30) fails.
- `now` comes from the flake source's lastModified, never the build clock, so a cached
  result means the same thing for the same commit.

Vocabulary (MADR-style; one word, then free text): a terminal word says the decision or plan
reached an end state, even when the text after it says "implementation in progress".
"""
import datetime as dt
import pathlib
import re
import sys

TERMINAL = {"ACCEPTED", "DECIDED", "IMPLEMENTED", "EXECUTED", "SUPERSEDED", "MOOT",
            "RETIRED", "REJECTED", "DEPRECATED"}
OPEN = {"PROPOSED", "DRAFT"}
STATUS = re.compile(r"^[\s>|\-]*\**\s*Status\s*\**\s*:?\s*\**\s*:?\s*(.*)$", re.I)
WORD = re.compile(r"[`*\s:]*([A-Za-z][A-Za-z+-]*)")
DATE = re.compile(r"\b(20\d\d-\d\d-\d\d)\b")


def main() -> int:
    root = pathlib.Path(sys.argv[1])
    now = dt.datetime.fromtimestamp(int(sys.argv[2]), dt.timezone.utc).date()
    max_open = int(sys.argv[3]) if len(sys.argv) > 3 else 30
    files = sorted(
        list((root / "docs").glob("*-adr.md"))
        + list((root / "docs/superpowers/plans").glob("*.md"))
        + list((root / "docs/superpowers/specs").glob("*.md"))
    )
    if not files:
        print("docs-status-terminal: VACUOUS: no ADR, plan or spec found", file=sys.stderr)
        return 1
    bad = []
    for f in files:
        rel = f.relative_to(root)
        rest = None
        for line in f.read_text(encoding="utf-8").splitlines()[:40]:
            m = STATUS.match(line)
            if m:
                rest = m.group(1)
                break
        if rest is None:
            bad.append(f"{rel}: no Status line in its first 40 lines")
            continue
        w = WORD.match(rest)
        word = w.group(1).upper() if w else ""
        if word in TERMINAL:
            continue
        if word in OPEN:
            d = DATE.search(rest)
            if not d:
                bad.append(f"{rel}: {word} without a date")
            elif (now - dt.date.fromisoformat(d.group(1))).days > max_open:
                bad.append(f"{rel}: {word} since {d.group(1)}, over {max_open} days: decide it or mark it REJECTED")
            continue
        bad.append(f"{rel}: Status opens with {word or '(nothing)'!r}, not one of "
                   f"{sorted(TERMINAL | OPEN)}")
    for b in bad:
        print(f"docs-status-terminal: {b}", file=sys.stderr)
    print(f"docs-status-terminal: {len(files)} documents, {len(bad)} failing")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

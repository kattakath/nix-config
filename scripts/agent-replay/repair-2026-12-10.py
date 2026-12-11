#!/usr/bin/env python3
"""Repair the one defect the 2026-12-10 history rewrite left in old commits (ADR-024).

The rewrite replaced a literal that could span two comment lines with a one-line phrase plus the
newlines it consumed, so where the match began mid-comment, the next line lost its leading `#`
and the file stopped parsing. That happened only in modules/darwin/encrypted-dns.nix, in the
first-parent commits of 2026-11-08 .. 2026-12-03. This restores the marker: a comment line that
holds the replacement phrase, followed by a line with no `#`, gets the `#` back at that line's
indent. Run from a checkout root (agent-replay's AGENT_REPLAY_PREP). A file that is absent or
already parses is left alone (exit 0); a repair that still does not parse is refused (exit 1).
  repair-2026-12-10.py [FILE]   (default modules/darwin/encrypted-dns.nix)"""
import os, re, subprocess, sys

PHRASE = "a VPN exit"
path = sys.argv[1] if len(sys.argv) > 1 else "modules/darwin/encrypted-dns.nix"
parses = lambda p: subprocess.run(["nix-instantiate", "--parse", p], capture_output=True).returncode == 0
if not os.path.exists(path) or parses(path):
    sys.exit(0)
lines = open(path).read().split("\n")
fixed = 0
for i in range(len(lines) - 1):
    cur, nxt = lines[i], lines[i + 1]
    if PHRASE in cur and cur.lstrip().startswith("#") and nxt.strip() and not nxt.lstrip().startswith("#"):
        indent = re.match(r"\s*", cur).group(0)
        lines[i + 1] = indent + "# " + nxt.lstrip()
        fixed += 1
tmp = path + ".repair"
open(tmp, "w").write("\n".join(lines))
if fixed and parses(tmp):
    os.replace(tmp, path)
    print(f"repaired {fixed} line(s) in {path}", file=sys.stderr)
    sys.exit(0)
os.remove(tmp)
print(f"cannot repair {path}", file=sys.stderr)
sys.exit(1)

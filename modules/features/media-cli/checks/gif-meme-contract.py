"""Drift check: media-gif still offers every flag the pinned kattakath/skills `gif-meme`
skill uses. The contract is READ FROM THE PINNED SKILL (every --flag after `media-gif` on a
line, inside its code span when it has one), never restated here. A pin bump that needs a
flag media-gif lacks turns this RED, and so does a media-gif change that drops one.

Usage: gif-meme-contract.py <gif-meme SKILL.md> <media-gif bin>
"""
import re
import subprocess
import sys

skill_md, gif_bin = sys.argv[1:3]
with open(skill_md, encoding="utf-8") as f:
    skill = f.read()

# --flags after `media-gif` inside its code span, plus a code span that is exactly one
# `--flag` on that line or the next two (prose); gifsicle's `--lossy=100` is not.
used = set()
lines = skill.splitlines()
for i, line in enumerate(lines):
    if "media-gif" not in line:
        continue
    for span in re.findall(r"`([^`]*)`", line) or [line]:
        if "media-gif" in span:
            used |= set(re.findall(r"(?<![\w-])--[a-z][a-z0-9-]*", span.split("media-gif", 1)[1]))
    for near in lines[i:i + 3]:
        used |= {s for s in re.findall(r"`([^`]*)`", near) if re.fullmatch(r"--[a-z][a-z0-9-]*", s)}
out = subprocess.run([gif_bin, "--help"], capture_output=True, text=True, check=False)
offered = set(re.findall(r"--[a-z][a-z0-9-]*", out.stdout + out.stderr))

fails = []
print(f"  {'ok  ' if used else 'FAIL'}  the skill invokes media-gif with flags ({', '.join(sorted(used)) or 'none found'})")
if not used:
    fails.append("no flags found")
for fl in sorted(used):
    good = fl in offered
    print(f"  {'ok  ' if good else 'FAIL'}  media-gif offers {fl}")
    if not good:
        fails.append(fl)
print(f"{'FAIL' if fails else 'ok'}: {len(fails)} contract failure(s)")
sys.exit(1 if fails else 0)

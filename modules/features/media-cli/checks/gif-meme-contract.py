"""Drift check: media-gif still offers every flag the pinned kattakath/skills `gif-meme`
skill uses. The contract is READ FROM THE PINNED SKILL (every --flag after `media-gif` on a
line, inside its code span when it has one), never restated here. A pin bump that needs a
flag media-gif lacks turns this RED, and so does a media-gif change that drops one.

Usage: gif-meme-contract.py <gif-meme SKILL.md> <media-gif bin>

THE ONE SKILL-FLAG EXTRACTOR: `flags_on_lines` and `help_flags` are also loaded by the
engine's packages/skills-cli-contracts.py (disk-cleanup -> disk-report), which is passed
this file's path. The engine may reach into a capsule; the capsule never reaches out.
"""
import re
import subprocess
import sys


def help_flags(binary):
    """Every --flag the binary's --help prints (stdout or stderr)."""
    out = subprocess.run([binary, "--help"], capture_output=True, text=True, check=False)
    return set(re.findall(r"--[a-z][a-z0-9-]*", out.stdout + out.stderr))


def flags_on_lines(text, word):
    """--flags the skill passes to `word`: those after `word` inside its own code span, plus
    any code span that is exactly one `--flag` on that line or the next two (prose like
    "add `--deep` only when ..."). A flag of ANOTHER tool in the same prose (gifsicle's
    `--lossy=100`) is not exactly `--flag`, or sits outside the window."""
    found = set()
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if word not in line:
            continue
        for span in re.findall(r"`([^`]*)`", line) or [line]:
            if word in span:
                found |= set(re.findall(r"(?<![\w-])--[a-z][a-z0-9-]*", span.split(word, 1)[1]))
        for near in lines[i:i + 3]:
            found |= {s for s in re.findall(r"`([^`]*)`", near) if re.fullmatch(r"--[a-z][a-z0-9-]*", s)}
    return found


def main(skill_md, gif_bin):
    with open(skill_md, encoding="utf-8") as f:
        used = flags_on_lines(f.read(), "media-gif")
    offered = help_flags(gif_bin)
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
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:3]))

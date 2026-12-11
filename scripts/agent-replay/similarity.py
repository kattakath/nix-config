#!/usr/bin/env python3
"""Patch similarity and normalisation for agent-replay (task #3).

  similarity.py compare A.patch B.patch   -> {"files_a","files_b","files_jaccard","lines_jaccard"}
  similarity.py normalise X.patch         -> the patch with every agent tell a judge could key on
                                             removed: index/mode lines, a/ b/ prefixes, trailing
                                             whitespace, hunk line numbers; files in path order

files_jaccard compares the sets of changed paths. lines_jaccard compares the sets of
(path, +/-, stripped line) over non-blank changed lines, so the same change at a different
line number still counts as the same. Both are 1.0 for two empty patches: two agents that
both changed nothing agree perfectly, which is the honest reading for a noise floor."""
import json, re, sys


def parse(text):
    files, cur = {}, None
    for line in text.splitlines():
        m = re.match(r"^diff --git a/(.*) b/(.*)$", line)
        if m:
            cur = m.group(2)
            files.setdefault(cur, [])
            continue
        if cur is None or line.startswith(("+++", "---", "index ", "@@")):
            continue
        if line[:1] in "+-" and line[1:].strip():
            files[cur].append((line[0], line[1:].strip()))
    return files


def jac(a, b):
    return 1.0 if not a and not b else len(a & b) / len(a | b)


def compare(pa, pb):
    fa, fb = parse(open(pa).read()), parse(open(pb).read())
    la = {(f, s, l) for f, ls in fa.items() for s, l in ls}
    lb = {(f, s, l) for f, ls in fb.items() for s, l in ls}
    return {"files_a": len(fa), "files_b": len(fb),
            "files_jaccard": round(jac(set(fa), set(fb)), 4),
            "lines_jaccard": round(jac(la, lb), 4)}


def normalise(text):
    blocks, cur = {}, None
    for line in text.splitlines():
        m = re.match(r"^diff --git a/(.*) b/(.*)$", line)
        if m:
            cur = m.group(2)
            blocks[cur] = [f"--- file: {cur}"]
            continue
        if cur is None or re.match(r"^(index |old mode|new mode|similarity index|rename |deleted file mode|new file mode|\+\+\+ |--- )", line):
            continue
        if line.startswith("@@"):
            blocks[cur].append("@@")
            continue
        blocks[cur].append(line.rstrip())
    return "\n".join(l for f in sorted(blocks) for l in blocks[f]) + ("\n" if blocks else "")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "compare":
        print(json.dumps(compare(sys.argv[2], sys.argv[3])))
    elif len(sys.argv) == 3 and sys.argv[1] == "normalise":
        sys.stdout.write(normalise(open(sys.argv[2]).read()))
    else:
        sys.exit("usage: similarity.py compare A.patch B.patch | normalise X.patch")

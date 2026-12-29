#!/usr/bin/env python3
"""Report-only (fleet-doctor E20): the bytes each context layer adds before a session's first reply.

Reads ONE Claude Code transcript (JSONL) and sums every attachment logged before the first
assistant message that carries `usage`: instructions (the CLAUDE.md set), skill and agent
listings, deferred tool names, MCP instructions, the output style, SessionStart hook context.
Bytes, not tokens: no tokenizer dependency, and the d6 audit lanes compare bytes too.

The transcript format is Claude Code's own and undocumented, so an unknown attachment type is
counted under its own name rather than dropped, and a file with no attachments prints
"no turn-1 layers" (a VACUOUS read, never a pass).

Usage: turn1-layers.py <transcript.jsonl>
"""
import collections
import json
import sys


def text_of(a):
    t = a.get("type")
    if t == "instructions":
        return "".join(f.get("content", "") for f in a.get("files", []))
    if t == "skill_listing":
        return a.get("content", "")
    if t in ("agent_listing_delta", "deferred_tools_delta"):
        return "\n".join(a.get("addedLines", []))
    if t == "mcp_instructions_delta":
        return "\n".join(a.get("addedBlocks", []))
    if t == "output_style_instructions":
        s = a.get("style")
        return s.get("prompt", "") if isinstance(s, dict) else str(s or "")
    if t == "hook_additional_context":
        c = a.get("content")
        return "\n".join(c) if isinstance(c, list) else (c or "")
    return json.dumps(a)


def main(path):
    layers = collections.Counter()
    once = {"instructions", "skill_listing", "output_style_instructions"}
    seen = set()
    with open(path, errors="replace") as fh:
        for line in fh:
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if o.get("type") == "assistant" and o.get("message", {}).get("usage"):
                break
            if o.get("type") != "attachment":
                continue
            a = o.get("attachment", {})
            t = a.get("type", "unknown")
            if t in once and t in seen:
                continue
            seen.add(t)
            key = f"hook:{a.get('hookName')}" if t == "hook_additional_context" else t
            layers[key] += len(text_of(a).encode())
    if not layers:
        print("turn-1 layers: no turn-1 layers found (VACUOUS)")
        return
    for k, b in layers.most_common():
        print(f"turn-1 layer {k}: {b} bytes")
    print(f"turn-1 layers total: {sum(layers.values())} bytes")


if __name__ == "__main__":
    main(sys.argv[1])

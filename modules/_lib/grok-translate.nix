# Claude permission rules -> Grok `[permission]` rules, as a TOTAL function: a rule shape
# outside the class table below is an eval ERROR, never silently dropped, so a reworded
# rule cannot shrink the rendered floor unnoticed (the vacuum risk claude-managed-settings
# warns about). Consumed by modules/darwin/grok-managed-config.nix; the design is
# docs/agent-grok-harness-adr.md (ADR-025).
#
# Class table (measured on the evaluated lists, 2026-12-10):
#   Bash(...)                 pass through (Grok scans chains, peels wrappers, reads bash -c)
#   Read(//abs...)            -> Read(/abs...) AND Edit(/abs...)   (Grok has no `//` form)
#   Edit|Write(//abs...)      -> same verb with the single-slash form
#   Read|Edit|Write(other)    pass through (`~/`, `**/`, `./` spellings fire in Grok)
#   mcp__*__<verb>            -> MCPTool(*__<verb>)   (the documented glob-server form)
#   mcp__<srv>[__<tool>]      pass through (Grok rewrites the `mcp__` spelling itself)
#   Skill(...)                dropped, recorded in `dropped` (Grok has no Skill tool)
{ lib }:
let
  classify =
    rule:
    let
      m = builtins.match "([A-Za-z]+)\\((.*)\\)" rule;
      verb = builtins.elemAt m 0;
      arg = builtins.elemAt m 1;
    in
    if lib.hasPrefix "mcp__*__" rule then
      {
        class = "mcp*verb";
        out = [ "MCPTool(*__${lib.removePrefix "mcp__*__" rule})" ];
      }
    else if lib.hasPrefix "mcp__" rule then
      {
        class = "mcpnamed";
        out = [ rule ];
      }
    else if m == null then
      throw "grok-translate: unknown rule shape ${builtins.toJSON rule}"
    else if verb == "Bash" then
      {
        class = "Bash";
        out = [ rule ];
      }
    else if verb == "Skill" then
      {
        class = "Skill";
        out = [ ];
        dropped = [ rule ];
      }
    else if
      builtins.elem verb [
        "Read"
        "Edit"
        "Write"
      ]
    then
      if lib.hasPrefix "//" arg then
        let
          abs = lib.removePrefix "/" arg;
        in
        {
          class = "${verb}//";
          out = [ "${verb}(${abs})" ] ++ lib.optional (verb == "Read") "Edit(${abs})";
        }
      else
        {
          class = verb;
          out = [ rule ];
        }
    else
      throw "grok-translate: unknown rule shape ${builtins.toJSON rule}";
in
{
  # rules: [string]; kind: "deny" | "ask" (names the error); require: classes that must be
  # present at least once, so an input that lost a whole class fails the build.
  translate =
    {
      rules,
      kind,
      require ? [ ],
    }:
    let
      parts = map (r: (classify r) // { inherit r; }) rules;
      counts = lib.mapAttrs (_: v: builtins.length v) (builtins.groupBy (p: p.class) parts);
      missing = lib.filter (c: !(counts ? ${c})) require;
    in
    if missing != [ ] then
      throw "grok-translate: ${kind} list has no rule of class ${builtins.concatStringsSep ", " missing}"
    else
      {
        out = lib.unique (lib.concatMap (p: p.out) parts);
        dropped = lib.concatMap (p: p.dropped or [ ]) parts;
        inherit counts;
      };
}

# The secret PATHS no agent may read, as DATA — one copy, rendered by each importer.
#
# WHY DATA AND NOT RULES. Each consumer renders its own spelling: Claude Code
# `permissions.deny` globs (claude-guardrails.nix) and the Bash guard hook's
# argv rule (.claude/hooks/pretooluse-bash-guard.js, Rule 1f; `absolute` and
# `underHome` only, never `readOnlyGlobs`). Data → strings cannot yield an empty floor on a
# reword the way a match-based derivation can; an EMPTY list is still caught by
# claude-guardrails.nix's assertion and the Bash guard hook's "Rule 1f DISARMED".
#
# WHAT BELONGS HERE: only paths whose CONTENT is a decrypted (or never-encrypted)
# secret. NOT a command shape (`agenix -d`, `secret reveal`, `security
# find-generic-password -w`) — those are Bash-text rules with no path to render, and they stay as
# literals in claude-guardrails.nix. The per-path rationale lives there too; this
# file holds the coordinates, not the argument.
#
# NOT auto-imported — `modules/_lib/` is excluded from import-tree by convention
# (see ./nix-ld-libraries.nix for why that exclusion is a pinned-input
# convention). Consumers `import` it explicitly.
{
  # Absolute paths. Rendered `Read(//<p>/**)` for Claude (its absolute spelling
  # doubles the leading slash).
  #
  # ALL FOUR AGENIX SPELLINGS, because `/run` is a SYMLINK on darwin: measured
  # 2026-10-07, `/run -> private/var/run` and `/run/agenix -> /run/agenix.d/1`.
  # Claude's `Read()` glob does NOT resolve symlinks — it matches the path text the
  # tool call carries — so `Read(//run/agenix/**)` alone never covered a read spelled
  # `/private/var/run/agenix.d/1/…`. Rendering all four closes that hole.
  #
  # `/Library/Google/Chrome` is the same hole from the other side: agenix links
  # Chrome's enrollment token THERE (modules/darwin/chrome-enterprise.nix), and a read
  # spelled through the link never names `/run/agenix`. The whole directory, because
  # every entry here renders as a subtree; its only other content is the
  # NativeMessagingHosts manifests, which hold no secret and cost nothing to deny.
  absolute = [
    "/run/agenix"
    "/run/agenix.d"
    "/private/var/run/agenix"
    "/private/var/run/agenix.d"
    "/Library/Google/Chrome"
  ];

  # Paths under $HOME, written WITHOUT a leading slash. Rendered `Read(~/<p>/**)`
  # for Claude.
  underHome = [
    # The tunnel stack's tofu state. A LITERAL, not ./terranix-stacks.nix's stateDirName:
    # the Bash guard hook parses this file's strings as text (loadSecretPaths).
    ".local/state/nix-config-cf-tunnel"
    ".local/state/nix-config-mcp-public"
    ".aws/sso/cache"
    # WireGuard egress logs: a wireproxy key-decode error quotes the key text.
    "Library/Logs/wg-egress"
    # The wg-egress render directory: each rendered conf holds a private key.
    "Library/Caches/wg-egress"
  ];

  # Globs that match a secret file WHEREVER it sits, rendered verbatim as
  # `Read(//<g>)` for Claude: `//` anchors at the filesystem root, so `//**/…` matches
  # at any depth, outside the session's cwd too. A bare `**/…` would anchor at the cwd
  # and never reach a Drive folder (code.claude.com/docs/en/permissions § How deep a
  # pattern matches). Measured 2026-12-03 with a scratch settings file and a synthetic
  # conf outside the cwd: the Read tool, `cat` and `grep` on it were denied, a sibling
  # file outside the folder read fine, and `install -m 600` INTO the folder still ran.
  #
  # READ-ONLY ON PURPOSE: the Bash guard parses only `absolute` and `underHome`
  # (loadSecretPaths), so these never reach Rule 1f. Rule 1f blocks a path in ANY
  # argv word, which would block the runbook's agent-run intake (`install -m 600 …
  # WireGuard/<NAME>.conf`). The cost: a reader Claude Code does not recognise still
  # runs, and transcripts are the backstop (/fleet-doctor § E14).
  #
  # The WireGuard confs (docs/new-mac-runbook.md § WireGuard confs): each holds a
  # private key. The folder name is generic and already public in that runbook.
  readOnlyGlobs = [
    "**/Machine Config/WireGuard/*.conf"
  ];
}

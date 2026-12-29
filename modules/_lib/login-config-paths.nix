# The home-relative files and directories that run code or grant access at the next
# login, shell or git call, as DATA: one copy, rendered by each importer.
#
# Consumers: claude-guardrails.nix renders `Edit(~/<file>)` and `Edit(~/<dir>/**)` asks
# (the rationale lives there), and .claude/hooks/pretooluse-write-target.js reads this
# file as text, the way the Bash guard's Rule 1f reads ./secret-read-paths.nix. The hook
# adds what a glob cannot: the REAL path (a symlink into these) and APFS case folding.
#
# Plain strings only, one per line, no `#` inside a string: the hook's parser strips
# line comments and reads the two lists by name.
#
# NOT auto-imported (`modules/_lib/` is excluded from import-tree); consumers `import` it.
{
  files = [
    ".zshrc"
    ".zshenv"
    ".zprofile"
    ".zlogin"
    ".bashrc"
    ".bash_profile"
    ".profile"
    ".gitconfig"
  ];
  dirs = [
    "Library/LaunchAgents"
    ".ssh"
    ".config/git"
  ];
}

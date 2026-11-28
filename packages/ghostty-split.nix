# `ghostty-split [--cwd DIR] [--wait | --type-only] -- <shell line> | <argv…>` — run (or type) a command in a NEW Ghostty split
# BELOW the focused pane of the front window, typed into the operator's own shell. The lane
# for "this needs his terminal or his eyes" (global claude/CLAUDE.md § Run it yourself):
# an interactive login, a TTY prompt, a long run he wants to watch.
#
# MECHANISM: Ghostty's own AppleScript dictionary (Ghostty 1.4.0, `sdef /Applications/
# Ghostty.app`): `split <terminal> direction down with configuration <cfg>`, where cfg is a
# `new surface configuration` carrying `initial working directory` and `initial input`.
# Chosen over `input text` into a plain split (two steps, racing the new shell's prompt) and
# over the configuration's `command` (it REPLACES the shell, so no rc files, PATH or direnv,
# and the output vanishes unless `wait after command`). Measured 2026-11-28: the configured
# split honoured cwd /tmp, delivered `it's "q" \ $HOME` verbatim and ran it in the login zsh.
#
# NO INJECTION: the command reaches AppleScript as an argv item (`on run argv`), never
# spliced into the script text, so quotes and backslashes cannot change the script.
#
# --wait: the dictionary reports no exit status, so the typed line ends with
# `( <cmd> ); printf %s $? > <marker>` (a subshell, so an `exit` in it cannot skip the write);
# ghostty-split polls the marker and exits with that status.
#
# --type-only: type the line but do NOT press Enter; he reads it and presses Enter himself.
# That is the HANDOVER mode, for a command a deny rule forbids an agent to run: typing it
# for him is fine, running it would be the tool swap past the guard that the canon forbids.
#
# NEVER PASS A SECRET VALUE: the command is typed visibly and lands in the split's shell
# history. Pass commands; a secret stays inside one (`secret exec NAME=item -- …`, or
# `secret copy item` for a value he must paste).
#
# Refuses, exit 69 (EX_UNAVAILABLE), when Ghostty is not running or has no window. It never
# launches Ghostty: a split needs a pane to sit below.
{
  writeShellApplication,
  writeText,
  coreutils,
}:
let
  script = writeText "ghostty-split.applescript" ''
    on run argv
      set theInput to item 1 of argv
      set theDir to item 2 of argv
      set pressEnter to (item 3 of argv) is "run"
      if application "Ghostty" is not running then error "Ghostty is not running" number 1001
      tell application "Ghostty"
        if (count of windows) is 0 then error "Ghostty has no window" number 1002
        set t to focused terminal of selected tab of front window
        set cfg to new surface configuration
        set initial working directory of cfg to theDir
        if pressEnter then
          set initial input of cfg to theInput & linefeed
        else
          set initial input of cfg to theInput
        end if
        set nt to split t direction down with configuration cfg
        return id of nt
      end tell
    end run
  '';
in
writeShellApplication {
  name = "ghostty-split";
  runtimeInputs = [ coreutils ];
  # osascript is macOS's own (/usr/bin), resolved from PATH; tests put a stub first.
  text = ''
    usage() { echo "usage: ghostty-split [--cwd DIR] [--wait | --type-only] -- <shell line> | <argv…>" >&2; exit 64; }
    cwd=$PWD wait=0 enter="run"
    while [ $# -gt 0 ]; do
      case "$1" in
        --cwd) [ $# -ge 2 ] || usage; cwd=$2; shift 2 ;;
        --wait) wait=1; shift ;;
        --type-only) enter="type"; shift ;;
        --) shift; break ;;
        -h | --help) usage ;;
        *) usage ;;
      esac
    done
    [ $# -gt 0 ] || usage
    if [ "$wait" = 1 ] && [ "$enter" = type ]; then echo "ghostty-split: --wait and --type-only exclude each other" >&2; exit 64; fi
    [ -d "$cwd" ] || { echo "ghostty-split: --cwd $cwd is not a directory" >&2; exit 64; }
    # ONE argument = a shell line, typed verbatim (pipes, &&, globs are the caller's);
    # SEVERAL = an argv, each word %q-quoted, so it runs exactly as given.
    if [ $# -eq 1 ]; then cmd=$1; else cmd=$(printf '%q ' "$@"); cmd=''${cmd% }; fi
    marker=""
    if [ "$wait" = 1 ]; then
      marker=$(mktemp "''${TMPDIR:-/tmp}/ghostty-split.XXXXXX")
      : > "$marker"
      # A subshell, so an `exit` inside the command cannot end the shell before the status
      # is written (it did: `exit 7` left --wait polling forever). The cost: a --wait command's
      # cd/export do not outlive it, which suits a wait-for-status run.
      cmd="( $cmd ); printf %s \$? > $(printf %q "$marker")"
    fi
    if ! id=$(osascript ${script} "$cmd" "$cwd" "$enter" 2>&1); then
      echo "ghostty-split: $id" >&2
      [ -n "$marker" ] && rm -f "$marker"
      exit 69
    fi
    echo "ghostty-split: opened split $id below the focused pane" >&2
    [ "$wait" = 1 ] || exit 0
    while [ ! -s "$marker" ]; do sleep 0.5; done
    status=$(cat "$marker"); rm -f "$marker"
    exit "$status"
  '';
}

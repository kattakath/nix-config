# Health check for the local Claude Code routing-telemetry OTel Collector
# (modules/home/claude-otel.nix, launchd label org.nix-community.home.
# claude-otel-collector, wrapped as nix-claude-otel-collector by
# modules/home/launchd-launcher.nix).
# Generic + runtime-introspecting — no Nix-time config
# threading, just checks what's actually running/listening/on-disk right now.
{
  writeShellApplication,
  coreutils,
  findutils,
}:
writeShellApplication {
  name = "claude-otel-doctor";
  # Pinned PATH only: every command it runs is in runtimeInputs or an absolute system path (audited 2026-11-28).
  inheritPath = false;
  runtimeInputs = [
    coreutils
    findutils
  ];
  excludeShellChecks = [ "SC2016" ];
  text = ''
    case "''${1:-}" in
      -h | --help)
        echo "usage: claude-otel-doctor"
        echo "Check the local Claude Code OTel Collector: launchd agent, OTLP port, events file."
        echo "Exit: 0 healthy; 1 a check failed."
        exit 0
        ;;
    esac
    rc=0
    echo "=== claude-otel doctor ==="

    label="org.nix-community.home.claude-otel-collector"
    if /bin/launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
      echo "launchd agent: loaded ($label)"
    else
      echo "launchd agent: NOT LOADED — activate the macos config (see docs/claude-code-observability-runbook.md)"
      rc=1
    fi

    otlp_host_port="''${CLAUDE_OTEL_OTLP_HOST_PORT:-127.0.0.1:4317}"
    if (exec 3<>"/dev/tcp/''${otlp_host_port%:*}/''${otlp_host_port##*:}") 2>/dev/null; then
      exec 3>&- 3<&-
      echo "otlp grpc endpoint: listening ($otlp_host_port)"
    else
      echo "otlp grpc endpoint: NOT LISTENING on $otlp_host_port"
      rc=1
    fi

    events_file="''${CLAUDE_OTEL_EVENTS_FILE:-$HOME/.local/state/claude-otel/events.jsonl}"
    if [ -f "$events_file" ]; then
      mtime=$(/usr/bin/stat -f %m "$events_file")
      now=$(/bin/date +%s)
      age=$(( now - mtime ))
      echo "events file: $events_file (last write ''${age}s ago)"
      if [ "$age" -gt 86400 ]; then
        echo "  note: no write in over 24h — expected if Claude Code hasn't run recently, not necessarily a fault"
      fi
    else
      echo "events file: absent ($events_file) — no Claude Code session has run telemetry through it yet"
    fi

    echo "=== $([ "$rc" -eq 0 ] && echo PASS || echo FAIL) ==="
    exit "$rc"
  '';
}

# Connector writes that carry NO `permissions.ask` rule since 2026-12-22 (operator decision),
# ONE list: claude-guardrails.nix leaves them out, and checks.<system>.mcp-portal-posture
# exempts them from its ask leg only. Each enabled one still needs the kattakath-workspace
# plugin's write guard (guarded.json), so a default-mode session still confirms it.
# Why each tier may skip the bypass prompt:
#   A: internal state Google keeps reversible (labels, read marks, untrash, unmark spam);
#   B: edits to the user's own files, which keep version history;
#   C: trash, which Gmail and Drive keep restorable for 30 days.
# Marking spam, deleting, sending, sharing and calendar writes still ask.
{
  # Bare verbs, as the outward-verb glob list spells them (`mcp__*__<verb>`).
  verbs = [
    "update_doc"
    "update_presentation"
    "update_values"
    "update_formulas"
    "append_values"
    "update_file"
    "trash_*"
  ];
  # Full app-prefixed Kattakath Workspace names (`mcp__*__<app>_<tool>`).
  tools = [
    # A
    "chat_mark_as_read"
    "chat_mark_as_unread"
    "chat_update_notification_settings"
    "gmail_unlabel_thread"
    "gmail_unlabel_message"
    "gmail_update_message_labels"
    "gmail_apply_sensitive_thread_label"
    "gmail_apply_sensitive_message_label"
    "gmail_untrash_thread"
    "gmail_untrash_message"
    "gmail_unmark_thread_spam"
    "gmail_unmark_message_spam"
    # B
    "docs_update_doc"
    "sheets_update_values"
    "sheets_update_formulas"
    "sheets_update_spreadsheet"
    "sheets_insert_dimension"
    "slides_update_presentation"
    # C
    "gmail_trash_thread"
    "gmail_trash_message"
    "drive_trash_file"
  ];
}

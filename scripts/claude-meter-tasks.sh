#!/bin/bash
# Claude Code PostToolUse hook (matcher: TodoWrite|TaskCreate|TaskUpdate).
# Appends each task tool call to a per-session file that Claude Meter reads to show "3/7" steps.
# No dependencies beyond bash/sed/grep. Always exits 0 so it never blocks Claude Code.
dir="$HOME/.claude/claude-meter-tasks"
mkdir -p "$dir" || exit 0

# JSON strings can't contain raw newlines, so removing them keeps the JSON valid and makes it one line.
line=$(tr -d '\n\r')
[ -n "$line" ] || exit 0

# First "session_id" in the payload; only safe file-name characters.
sid=$(printf '%s' "$line" | grep -o '"session_id"[[:space:]]*:[[:space:]]*"[A-Za-z0-9_-]*"' | head -n 1 | sed 's/.*"\([A-Za-z0-9_-]*\)"$/\1/')
[ -n "$sid" ] || sid="unknown"

printf '%s\n' "$line" >> "$dir/$sid.jsonl"

# Forget sessions untouched for over a day.
find "$dir" -name '*.jsonl' -mtime +1 -delete 2>/dev/null
exit 0

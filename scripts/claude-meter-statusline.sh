#!/bin/bash
# Writes Claude Code's status line JSON to a file Claude Meter reads, then prints a short status line.
# With several Claude Code sessions, the one that replied last wins.
out="$HOME/.claude/claude-meter-status.json"
input=$(cat)
# Atomic write: a unique temp file per call (so parallel sessions can't swap each other's
# half-written files), then a rename, so the app never reads a partial file.
tmp=$(mktemp "$out.XXXXXX") || exit 0
if printf '%s' "$input" > "$tmp"; then
    mv -f "$tmp" "$out"
else
    rm -f "$tmp"
fi
# If I already had a statusLine command, chain it here instead:  printf '%s' "$input" | <old command>
echo "Claude Meter"

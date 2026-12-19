#!/bin/bash
# Writes Claude Code's status line JSON to a file Claude Meter reads, then prints a short status line.
out="$HOME/.claude/claude-meter-status.json"
input=$(cat)
printf '%s' "$input" > "$out.tmp" && mv "$out.tmp" "$out"   # atomic: the app never reads a half-written file
# If I already had a statusLine command, chain it here instead:  printf '%s' "$input" | <old command>
echo "Claude Meter"

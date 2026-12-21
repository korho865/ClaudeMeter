# ClaudeMeter

A small macOS menu bar app that shows how much of your Claude subscription usage limit you've used.

> **Unofficial. Uses an undocumented Anthropic endpoint that may change at any time. Not affiliated with Anthropic.**

![ClaudeMeter panel](docs/screenshot.png)

## What it shows

- **In the menu bar:** a small bar colored green, yellow or red by how much you've used, with an optional `62%` label. It shows the 5-hour session limit or the weekly limit (your choice).
- **In the panel** (click the bar):
  - **Usage:** the 5-hour session limit and the weekly limit, each with % used and when it resets.
  - **Current session:** for the Claude Code CLI session you're using now: context window %, model and project folder. Optionally also its todo steps, e.g. `Steps 3/7` and the step being worked on.
  - **Settings:** which limit the menu bar shows, show percentage, refresh interval (2 / 5 / 10 min), yellow and red thresholds, show todo steps, launch at login.
  - **Info**, last updated time, Refresh and Quit.

There's no Dock icon, no window and no third-party code; it uses only Apple frameworks.

## Requirements

- macOS 14 or later
- Xcode to build it
- [Claude Code](https://code.claude.com) signed in with a Claude subscription (Pro or Max)

## Setup

### 1. Build

1. Clone the repo and open `ClaudeMeter/ClaudeMeter.xcodeproj` in Xcode.
2. Select the **ClaudeMeter** target → **Signing & Capabilities** → **Team**, and pick your team. A free Personal Team works (add your Apple ID in Xcode → Settings → Accounts).
   Use the same team every time: macOS ties Keychain permission to the app's signature, so a different signature makes it ask again.
3. Build with **Product → Build** (⌘B).

### 2. Copy to Applications

In the Project navigator, open **Products**, right-click **ClaudeMeter.app** → **Show in Finder**, and copy it into `/Applications`. Then open it from there.

Launch at login registers the copy that's running, so turn it on from the copy in `/Applications`.

### 3. Allow Keychain access

On first launch macOS asks whether ClaudeMeter may use your Claude Code login. Enter your Mac password and click **Always Allow**. There's one prompt per Claude Code login item. You'll usually see one for the CLI, and another if you also use Claude in Xcode or with a custom `CLAUDE_CONFIG_DIR`.

### 4. Set up the status line (for "Current session")

The Current session section reads a file that Claude Code's status line writes. Add this to `~/.claude/settings.json`, using the full path to the script in your clone:

```json
{
  "statusLine": {
    "type": "command",
    "command": "/path/to/ClaudeMeter/scripts/claude-meter-statusline.sh"
  }
}
```

If you already have a `statusLine` command, keep it and chain it from the script instead (see the comment in [`scripts/claude-meter-statusline.sh`](scripts/claude-meter-statusline.sh)).

Restart any running `claude` session. After the next reply, the panel shows the session.

**Only the Claude Code CLI runs the status line.** The Claude desktop app and Xcode's Claude integration don't, so their sessions don't appear under Current session. The usage limits include all of them.

### 5. Todo steps (optional)

To show how far Claude is through its task list (e.g. `Steps 3/7`), add a `PostToolUse` hook to `~/.claude/settings.json`, next to `statusLine`:

```json
{
  "hooks": {
    "PostToolUse": [
      {
        "matcher": "TodoWrite|TaskCreate|TaskUpdate",
        "hooks": [
          { "type": "command", "command": "/path/to/ClaudeMeter/scripts/claude-meter-tasks.sh" }
        ]
      }
    ]
  }
}
```

Then turn on **Settings → Show todo steps** in the panel.

- The hook saves each task tool call to `~/.claude/claude-meter-tasks/<session id>.jsonl`. Files untouched for a day are deleted automatically.
- Both task formats are supported: the older `TodoWrite` (sends the whole list) and the newer `TaskCreate` / `TaskUpdate` (send one change each). If the format isn't recognized, nothing is shown.
- Steps only appear while Claude actually keeps a task list, which it does for multi-step work. In Claude Code 2.1.311 the task tools weren't available in `claude -p` (non-interactive) mode.

## How it works

```mermaid
flowchart LR
    subgraph mac["Your Mac"]
        KC["macOS Keychain<br/>Claude Code-credentials*"]
        CLI["Claude Code CLI<br/>(claude in Terminal)"]
        SH["scripts/<br/>claude-meter-statusline.sh"]
        FILE["~/.claude/<br/>claude-meter-status.json"]
        HOOK["scripts/<br/>claude-meter-tasks.sh"]
        TASKS["~/.claude/claude-meter-tasks/<br/>one .jsonl file per session"]
        APP(["ClaudeMeter"])
        MB["Menu bar:<br/>colored bar + %"]
        PANEL["Panel:<br/>Usage · Current session<br/>Settings · Info"]
    end
    API["api.anthropic.com<br/>/api/oauth/usage<br/>(undocumented)"]

    KC -- "1 · OAuth token<br/>(read-only)" --> APP
    APP -- "2 · GET every 2–10 min" --> API
    API -- "3 · 5-hour & weekly %<br/>+ reset times" --> APP
    CLI -- "a · status line JSON<br/>after each reply" --> SH
    SH -- "b · writes" --> FILE
    FILE -- "c · context %, model, folder<br/>+ backup limits" --> APP
    CLI -. "d · task tool calls<br/>(PostToolUse hook)" .-> HOOK
    HOOK -. "e · appends" .-> TASKS
    TASKS -. "f · todo steps 3/7<br/>(optional)" .-> APP
    APP --> MB
    APP --> PANEL
```

- **Steps 1–3 (usage limits):** ClaudeMeter reads Claude Code's login token from the Keychain and asks Anthropic's usage endpoint how much of the 5-hour and weekly limits you've used. This covers Claude usage from every app: CLI, desktop, web, Xcode.
- **Steps a–c (current session):** after each reply, the Claude Code CLI runs its status line command. The bridge script saves that JSON to a file, and ClaudeMeter reads the file. If the endpoint fails, the limits in this file are used as a backup.
- **Steps d–f (todo steps, optional, dotted):** each time Claude creates or updates a task, a Claude Code hook saves the call to a file for that session. ClaudeMeter replays those calls to count finished steps. It uses the `session_id` from the status line to pick the right file.

| Data | Source |
|---|---|
| Usage limits | `GET https://api.anthropic.com/api/oauth/usage` (undocumented), authorized with Claude Code's OAuth token from the Keychain |
| Current session | Claude Code's official [`statusLine`](https://code.claude.com/docs/en/statusline) hook: [`scripts/claude-meter-statusline.sh`](scripts/claude-meter-statusline.sh) writes its JSON to `~/.claude/claude-meter-status.json` |
| Fallback | If the endpoint fails and the status line data is less than 10 minutes old, the limits come from the status line, with the caption "from Claude Code status line" |

- The endpoint is rate-limited and shared with Claude Code's own `/usage`, so ClaudeMeter polls gently: every 2–10 minutes, at most once a minute when you open the panel or press Refresh, and with a growing wait (up to 30 min) after a rate-limit response.
- The status line file is considered stale after 10 minutes without an update.

## Privacy and security

- The token is **only read**. ClaudeMeter never refreshes it and never writes to Claude Code's Keychain items. If every token has expired, it asks you to open Claude Code, which refreshes the login.
- The token is sent only to `api.anthropic.com`. It's never logged, saved or shown.
- The app isn't sandboxed: the sandbox would block reading Claude Code's Keychain item and `~/.claude`. Its only network request is to that one endpoint, and it collects no analytics.

## Troubleshooting

| Message | What to do |
|---|---|
| Claude Code login not found | Sign in to Claude Code first. |
| Keychain access denied | Open Keychain Access, find the `Claude Code-credentials` item, and allow ClaudeMeter under **Access Control**. Or quit, reopen ClaudeMeter and click **Always Allow**. |
| Open Claude Code to refresh login | The saved login expired. Use Claude Code once and the meter picks up the new login. |
| Rate limited, retrying in N min | The endpoint is shared with Claude Code; ClaudeMeter waits and retries. |
| Can't reach Anthropic | Check your connection. The last values stay visible, dimmed. |
| Usage format changed | The undocumented endpoint changed. The status line fallback is used if available. |
| No active Claude Code session | Check the `statusLine` setup above and that you're using the CLI. |

## Tests

```sh
xcodebuild test -project ClaudeMeter/ClaudeMeter.xcodeproj -scheme ClaudeMeter -destination 'platform=macOS'
```

## License

[MIT](LICENSE) © 2026 Juho Korhonen

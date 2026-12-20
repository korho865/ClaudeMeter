# Claude Meter — Handoff for Claude Code

> **To Claude Code:** Read this whole file first. Then work **one phase at a time** (section 10).
> After each phase: build, show the result, and wait for my OK before starting the next one.
> Items marked **VERIFY** are assumptions taken from community sources. Check them in Phase 0, and correct this file if one is wrong.

---

## 1. What we're building

Claude Meter is a macOS **menu bar app** (no Dock icon) that shows how much of my Claude subscription usage limit I've used.

- **In the menu bar:** a small colored progress bar, with an optional `62%` label.
- **Click it** to open a panel with:
  - the 5-hour session limit: % used and when it resets
  - the weekly limit: % used and when it resets
  - the current Claude Code session: context window %, model and project folder
  - settings (inline, in the same panel)
  - last-updated time, Refresh and Quit

It's for my personal use, and the source code goes to a public GitHub repo.

## 2. Decisions (settled — don't reopen these)

| Topic | Decision |
|---|---|
| Limit data | **Source A:** the undocumented endpoint `GET https://api.anthropic.com/api/oauth/usage`, using Claude Code's OAuth token from the Keychain |
| Current-session data | **Source B:** the official Claude Code `statusLine` hook writes its JSON to a file, and the app reads that file |
| Fallback | If A fails and B's data is fresh and includes `rate_limits`, show B's limit values |
| Token handling | **Read-only.** Never refresh the token and never write to Claude Code's Keychain items. Read **every** `Claude Code-credentials*` item and use the non-expired token with the latest `expiresAt` (decided in Phase 0, see 8.1). If all are expired, show "Open Claude Code to refresh login" |
| Todo steps (e.g. 3/7) | **Not in v1.** Later phase (Phase 5) |
| Extras in v1 | Launch at login, color by level |
| Settings in panel | Which limit the menu bar shows (Session / Weekly), show % text, refresh interval, color thresholds, launch at login |
| Distribution | Personal use only. **No App Sandbox, no notarization, not for the App Store** |
| Who writes the code | Claude Code writes all of it. No TODO(human) placeholders |

## 3. Non-goals (don't build these)

- Separate settings window, onboarding, analytics, crash reporting, auto-update
- Editing `~/.claude/settings.json` automatically (setup is a manual README step)
- Token refresh, accounts, login UI
- Reading `~/.claude/.credentials.json` (that's the Linux path; on macOS the token is in the Keychain)
- Notifications or alerts
- Any third-party dependency. Use only Apple frameworks.

## 4. Environment

- macOS **27.2.1**, Xcode **27.3**, Swift + **SwiftUI**
- **Deployment target: macOS 14.0.** This is the lowest version that has everything we need: `MenuBarExtra` (13+), `@Observable` (14+) and `SMAppService` (13+).
- Project folder: `~/Projects/ClaudeMeter/ClaudeMeter` (this folder; already a git repo). The outer `~/Projects/ClaudeMeter` only contains it
- App name `ClaudeMeter`, bundle ID `com.korho865.ClaudeMeter` (GitHub username: `korho865`)

## 5. Project setup

**I'll create the project in Xcode myself**, because the CLI can't reliably generate an `.xcodeproj`:
File → New → Project → macOS → App, Interface: SwiftUI, Language: Swift, Testing System: Swift Testing, Storage: None. Save it in `~/Projects/ClaudeMeter`.

**Status (2026-12-19): the project is created.** Layout:
```
~/Projects/ClaudeMeter/ClaudeMeter/          ← git repo root (HANDOFF.md, README.md, LICENSE, scripts/)
  ClaudeMeter/
    ClaudeMeter.xcodeproj                    ← Xcode 27 format: project.xcproj (JSON-like), not project.pbxproj
    ClaudeMeter/ClaudeMeterApp.swift, ContentView.swift, Assets.xcassets
    ClaudeMeterTests/ClaudeMeterTests.swift  ← Swift Testing unit tests
    ClaudeMeterUITests/                      ← came with the template; not needed for v1
```
The template defaults are still in place (`ENABLE_APP_SANDBOX = YES`, `ENABLE_USER_SELECTED_FILES = readonly`, `MACOSX_DEPLOYMENT_TARGET = 27.2`, no `LSUIElement`, no `.gitignore`). The settings below are **not done yet**: do them at the start of Phase 1. The new section 6 files go in `ClaudeMeter/ClaudeMeter/` and the tests in `ClaudeMeter/ClaudeMeterTests/`; `ContentView.swift` gets replaced by `MenuContentView.swift`.

**Then Claude Code changes these target settings:**
- **Info.plist:** `LSUIElement` = `YES` ("Application is agent (UIElement)"). This hides the Dock icon.
- **Deployment target:** set `MACOSX_DEPLOYMENT_TARGET = 14.0` (project and all targets).
- **Signing & Capabilities:** **remove App Sandbox.** The sandbox blocks reading another app's Keychain item and reading `~/.claude`. Keep the Hardened Runtime.
- **Signing:** use my personal team, or "Sign to Run Locally". A **stable** signature matters: the Keychain's "Always Allow" choice is tied to the app's signature, so a changing signature makes macOS ask again.
- `.gitignore`: `xcuserdata/`, `DerivedData/`, `.DS_Store`, `*.xcuserstate`, `build/`

## 6. Architecture (keep it this small)

```
ClaudeMeter/
  ClaudeMeterApp.swift      // @main, MenuBarExtra(.window style), owns the UsageStore
  UsageStore.swift          // @Observable @MainActor: state, polling timer, fallback logic
  UsageAPI.swift            // Keychain read + GET /api/oauth/usage + decoding  (Source A)
  StatusBridge.swift        // reads the status line JSON file + decoding        (Source B)
  MenuBarLabel.swift        // draws the bar as an NSImage for the menu bar
  MenuContentView.swift     // the panel: usage, current session, settings, footer
  Level.swift               // color by percent + thresholds (pure function, tested)
scripts/
  claude-meter-statusline.sh  // Source B bridge (see 8.2)
ClaudeMeterTests/
  DecodingTests.swift       // fixtures for A and B, including missing fields
  LevelTests.swift
README.md
```

Settings use `@AppStorage`:

| Key | Type | Default |
|---|---|---|
| `barLimit` | `"session"` / `"weekly"` | `"session"` |
| `showPercent` | Bool | `true` |
| `refreshMinutes` | Int (2, 5, 10) | `5` |
| `yellowAt` | Int | `60` |
| `redAt` | Int | `85` |

Launch at login is **not** stored in `@AppStorage`. Read and set it with `SMAppService.mainApp.status`, `register()` and `unregister()`, so the toggle always shows the system's real state.

## 7. UI spec

### 7.1 Menu bar label
- A rounded bar about **32×7 pt**, filled to the selected limit's %, colored by level. If `showPercent` is on, `62%` follows it in a small monospaced-digit font.
- **Gotcha:** a `MenuBarExtra` label only shows simple `Image` and `Text` views. A custom SwiftUI shape won't display there. So draw the bar into an `NSImage` (with `ImageRenderer` or `NSImage(size:flipped:drawingHandler:)`), set `isTemplate = false` so it keeps its colors, and show it with `Image(nsImage:)`.
- States:
  - loading: empty outlined bar
  - error or needs login: outlined bar with `–` instead of the number
  - stale (no update for more than 2× the refresh interval): the bar is dimmed

### 7.2 Panel (`.menuBarExtraStyle(.window)`, about 300 pt wide)
1. **Usage**
   - `Session (5h)`: bar, `37%`, "resets in 1h 48m". Use `Text(resetsAt, style: .relative)`; it updates by itself.
   - `Weekly`: bar, `12%`, "resets Tue 14:00"
   - If A failed and B is being used: a small caption "from Claude Code status line"
2. **Current session** (Source B)
   - context bar + `%`, model name, project folder name (last part of the path), "updated 2 min ago"
   - if the file is missing or older than 10 min: gray text "No active Claude Code session"
3. **Settings** (a `DisclosureGroup`, collapsed by default)
   - Menu bar shows: Picker (Session / Weekly)
   - Show percentage: Toggle
   - Refresh every: Picker (2 / 5 / 10 min)
   - Yellow at / Red at: Steppers in steps of 5, kept so that `yellowAt < redAt`
   - Launch at login: Toggle
4. **Footer:** "Updated 14:02" · Refresh button · Quit (`NSApp.terminate`)
5. **Error line** when there's an error (see section 9), shown above the footer

### 7.3 Color by level (`Level.swift`)
`percent < yellowAt` → green, `yellowAt ≤ percent < redAt` → yellow, `percent ≥ redAt` → red. Clamp the percent to 0–100. Use the system colors (`.green`, `.yellow`, `.red`).

## 8. Data sources

### 8.1 Source A — usage endpoint (undocumented)

**Reading the token from the Keychain**
- **Verified in Phase 0: there can be several items.** Claude Code uses service `Claude Code-credentials` for the default config dir (`~/.claude`, i.e. the CLI) and `Claude Code-credentials-<8 hex chars>` when a custom `CLAUDE_CONFIG_DIR` is used. Xcode's Claude integration uses its own config dir (`~/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig`), so it has its own item (on this Mac: `Claude Code-credentials-d8d19948`). In Phase 0 the CLI item was 44 h expired while the Xcode item was valid.
- So: find all generic-password items whose service starts with `Claude Code-credentials` (query `kSecClassGenericPassword` + `kSecReturnAttributes` + `kSecMatchLimitAll`, filter by `kSecAttrService` prefix; skip `Claude Safe Storage`), then read each one's data with `kSecAttrService = <that service>`, `kSecReturnData = true`, `kSecMatchLimitOne`. Use the non-expired token with the latest `expiresAt`.
- The value is JSON. **Verified** keys: `{"claudeAiOauth": {"accessToken": str, "refreshToken": str, "expiresAt": int, "refreshTokenExpiresAt": int, "scopes": [..], "subscriptionType": str, "subscriptionTypeSource": str, "rateLimitTier": str, ...}}`. The Xcode item also has `subscriptionTypeVerifiedAt`, `clientId`, `accountUuid`, `organizationUuid`.
- `expiresAt` is **milliseconds** since epoch (13 digits): divide by 1000.
- Use only `accessToken` and `expiresAt`. If every token's `expiresAt` has passed, go to the `.needsLogin` state **without calling the API**.
- The first time, macOS asks whether ClaudeMeter may use each item (one prompt per item). I'll click "Always Allow". Document this in the README.

**The request**
```
GET https://api.anthropic.com/api/oauth/usage
Authorization: Bearer <accessToken>
anthropic-beta: oauth-2025-04-20
```
- **Verified** response shape (Phase 0, 2026-12-19, HTTP 200, `application/json`):
  ```json
  {"five_hour": {"utilization": 13.0, "utilization_precise": 12.2, "resets_at": "2026-12-19T20:20:00+00:00",
                 "limit_dollars": null, "used_dollars": null, "remaining_dollars": null, "locked_reason": null},
   "seven_day": {"utilization": 9.0, "utilization_precise": 8.6, "resets_at": "2026-12-19T23:00:00+00:00", ...},
   "limits": [{"kind": "session", "group": "session", "percent": 13, "percent_precise": 12.2, "resets_at": "...", ...},
              {"kind": "weekly_all", "group": "weekly", ...}],
   ...about 40 other keys, mostly null}
  ```
  - `utilization` is 0–100 but rounded to a whole number. `utilization_precise` has one decimal: prefer it, fall back to `utilization`.
  - `resets_at` is ISO 8601 with a **`+00:00` offset and no fractional seconds**. Other timestamps in the response have 6-digit microseconds (`2026-12-19T16:17:43.779755+00:00`), so parse with and without fractional seconds, including more than 3 digits.
  - The `limits` array is an alternative source for the same data. Don't depend on it in v1.
- Decode leniently: every field optional, unknown keys ignored.
- With an expired token the endpoint returns HTTP 401 `{"type":"error","error":{"type":"authentication_error","message":"OAuth access token has expired. ..."}}` (verified).

**Polling and rate limits**
- The endpoint is **rate-limited per account and shared with Claude Code's own `/usage`**, so be gentle with it.
- Poll every `refreshMinutes`. Opening the panel or pressing Refresh fetches only if the last fetch was **more than 60 s ago**.
- On HTTP 429, double the interval each time, up to 30 min, and go back to normal after the next success.
- On HTTP 401: `.needsLogin`
- Use a URLSession timeout of 15 s.

**Security (the repo is public)**
- Never print, log or save the token, and never include it in error messages.
- Don't commit fixtures that contain real tokens. The usage response fixture must be made up.

### 8.2 Source B — status line bridge (official)

Claude Code runs the configured `statusLine.command` and sends a JSON payload on stdin. Docs: https://code.claude.com/docs/en/statusline

**`scripts/claude-meter-statusline.sh`** (no `jq`, no other dependencies):
```bash
#!/bin/bash
# Writes Claude Code's status line JSON to a file Claude Meter reads, then prints a short status line.
out="$HOME/.claude/claude-meter-status.json"
input=$(cat)
printf '%s' "$input" > "$out.tmp" && mv "$out.tmp" "$out"   # atomic: the app never reads a half-written file
# If I already had a statusLine command, chain it here instead:  printf '%s' "$input" | <old command>
echo "Claude Meter"
```
- **Setup (README, done by hand; ask me before touching `~/.claude/settings.json`):**
  ```json
  { "statusLine": { "type": "command", "command": "~/Projects/ClaudeMeter/ClaudeMeter/scripts/claude-meter-statusline.sh" } }
  ```
  If a `statusLine` is already set up, chain it as the comment in the script shows.

**Fields the app uses** (all optional; **verified** against a real CLI v2.1.311 payload in Phase 0, all present):
- `model.display_name` (e.g. `"Opus 5.5"`)
- `workspace.current_dir` (fallback: `cwd`)
- `context_window.used_percentage` (an **Int** in the real payload; decode as `Double` to be safe; may be `null` early in a session)
- `rate_limits.five_hour.used_percentage` (Int in the real payload; docs show decimals, so decode as `Double`), `rate_limits.five_hour.resets_at` (Unix epoch **seconds**, Int)
- `rate_limits.seven_day.*` (same shape)
- The values matched Source A (B: 14% / A: 12.2% a few minutes earlier; same `resets_at` times).
- Docs say: `rate_limits` appears only for Pro/Max/Ultra, and only after the session's first API response. Each window may be missing, and is dropped once `resets_at` has passed. One report says `rate_limits` was missing entirely in v2.1.96 ([issue #45133](https://github.com/anthropics/claude-code/issues/45133)).
- Docs: since v2.1.336, `context_window.used_percentage` is measured against the auto-compact window, not the full `context_window_size`.
- Other keys in the payload (ignored by v1): `session_id`, `transcript_path`, `version`, `effort`, `cost.*`, `context_window.{total_input_tokens, context_window_size, current_usage, remaining_percentage}`, `prompt_cache.*`, `workspace.{project_dir, added_dirs, repo}`, `fast_mode`, `thinking`, etc.

**How the app reads it**
- Read the file on every poll and whenever the panel opens.
- Freshness comes from the file's modification date: older than 10 min = no active session.
- `shortcut: when several Claude Code sessions run at once, the last one to write wins; key the file by session_id if that matters.`

## 9. States and errors

| Situation | Menu bar | Panel message |
|---|---|---|
| First fetch in progress | empty outline | "Loading…" |
| No Keychain item | `–` | "Claude Code login not found. Sign in to Claude Code first." |
| Keychain access denied | `–` | "Keychain access denied. Allow ClaudeMeter in Keychain Access." |
| Token expired / HTTP 401 | `–` | "Open Claude Code to refresh login." (no API calls until a new token appears) |
| HTTP 429 | last value, dimmed | "Rate limited, retrying in N min" |
| Offline / timeout / 5xx | last value, dimmed | "Can't reach Anthropic. Retrying." |
| Response shape changed (decode failed) | `–` | "Usage format changed. Update the app." (and use the Source B fallback if available) |

Always keep the **last good values** in memory, and show them dimmed rather than empty.

## 10. Phases and "done when"

**Phase 0: Verify (no app code yet).** ✅ **Done 2026-12-19.** Findings are written into sections 2, 4, 8.1, 8.2 and 12. `scripts/claude-meter-statusline.sh` was created; `~/.claude/settings.json` was restored afterwards (no `statusLine` set now).
1. Check the Keychain item's JSON **keys only**, without printing any values:
   `security find-generic-password -s "Claude Code-credentials" -w | python3 -c 'import sys,json; d=json.load(sys.stdin); print({k: list(v) if isinstance(v, dict) else type(v).__name__ for k, v in d.items()})'`
2. Call the endpoint once without echoing the token, and print the response **with the numbers left in**. The response has no secrets.
3. Temporarily set the bridge script as the `statusLine` (**ask me first**), run one Claude Code CLI prompt, and show the captured payload's keys.
4. Find out whether the Claude desktop app's Code tab and Xcode's Claude integration also run `statusLine`, or only the CLI does. Note the answer in section 12.

**Phase 1: Skeleton + Source A.** Done when: a menu bar bar shows the real 5-hour % from the endpoint, no Dock icon appears, and the decoding tests pass.

**Phase 2: Full panel + settings + launch at login + colors.** Done when: every setting changes the menu bar right away and survives a relaunch; the bar is green, yellow or red according to the thresholds; launch at login works for the copy in `/Applications` (`SMAppService` registers the app's current location, so copy it there first).

**Phase 3: Source B + fallback.** Done when: the current-session section shows the context %, model and folder while I use the CLI; it shows "No active session" 10 min after I stop; and if A is made to fail (e.g. a wrong URL in a debug build), the limits come from B with the caption.

**Phase 4: README + GitHub prep.** The README covers: what it is, a screenshot, the setup steps (build, copy to `/Applications`, Keychain prompt, `statusLine` config), and this disclaimer: *"Unofficial. Uses an undocumented Anthropic endpoint that may change at any time. Not affiliated with Anthropic."* Add an MIT license (confirm with me). **I'll do the `git init`, commit and push myself, unless I ask you to.**

**Phase 5 (later, not v1): Todo steps (e.g. 3/7).**
- First look at `~/.claude/tasks/` on my Mac. A community source says the newer Task tools save there; this isn't confirmed by Anthropic.
- Alternative: a `PostToolUse` hook with matcher `TaskCreate|TaskUpdate|TodoWrite` that adds each payload to a file.
- Caveat: Claude Code switched from `TodoWrite` (which sent the whole list) to `TaskCreate` and `TaskUpdate` (which send one change each) around v2.1.142. Anthropic's docs disagree on which is the default, so handle both shapes, keep it behind a toggle, and show nothing when the format isn't recognized.

## 11. Tests (Swift Testing, keep them few)

- Decode the Source A fixture: full payload, payload missing `seven_day`, date with and without fractional seconds.
- Decode the Source B fixture: full payload, payload without `rate_limits`, empty object `{}`.
- `Level`: boundaries at `yellowAt - 1`, `yellowAt`, `redAt`, plus values below 0 and above 100.
- Run them with: `xcodebuild test -scheme ClaudeMeter -destination 'platform=macOS'`

## 12. Open risks and unknowns

- **Source A is undocumented** and can change or disappear. Fallback: Source B. Watch for decode failures.
- **Expired token** (read-only by decision): if Claude Code isn't used for a while, the meter shows "Open Claude Code" until it refreshes the token.
- **Does `statusLine` run outside the CLI?** Answered in Phase 0: **only the CLI runs it.**
  - CLI (`entrypoint: cli`): yes, wrote the file.
  - Claude desktop app, Code tab (`entrypoint: claude-desktop`): **no.** A Desktop session was active after the CLI write and the file was not rewritten. The Desktop docs don't mention `statusLine` either.
  - Xcode's Claude integration: **no** with the planned setup. It uses its own config dir and does not read `~/.claude/settings.json`, and it runs on the Agent SDK, which has no status line UI.
  - So the current-session section only updates while I use the CLI. Source A (which covers all surfaces) stays the main limit source.
- **Several Keychain items:** each Claude Code config dir has its own token (see 8.1). The meter works while at least one of them is fresh.
- **`rate_limits` missing from the status line** in some Claude Code versions, so the B fallback may not always be available.
- **Keychain prompts:** re-signing with a different identity makes macOS ask again.
- **The name contains "Claude"**: fine for a personal repo with the disclaimer.

## 13. Sources

- Community apps using the same endpoint: https://github.com/ac3charland/claude-usage-menu-bar · https://github.com/miladbeigi/claude-usage-bar · https://github.com/LunaParker/claude-macos-menu-usage
- Status line docs: https://code.claude.com/docs/en/statusline
- Hooks guide: https://code.claude.com/docs/en/hooks-guide
- Todo/Task tools: https://code.claude.com/docs/en/agent-sdk/todo-tracking

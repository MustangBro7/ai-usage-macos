# AI Usage — macOS Menu Bar App — Specification v1

A production-quality macOS menu bar (status bar) app that shows live usage
limits for **Claude Code** (Anthropic) and **Codex** (OpenAI/ChatGPT),
refreshed continuously, with every auth/network edge case handled gracefully.

## Product behavior

### Status item (always visible in the menu bar)
- Compact text like: `✳ 83% ⬡ 2%` (✳ = Claude session %, ⬡ = Codex primary %).
- Shows the **most urgent** window per provider (highest used_percent among
  active windows; for Claude prefer the `session` limit since it moves fastest).
- If a provider is in an error/logged-out state, its segment shows `✳ –` and
  the tooltip explains why.
- If any shown percent ≥ 90, prefix that segment with `⚠`.
- Uses a monospaced-digit system font (NSFont.monospacedDigitSystemFont, size
  ~12) so the width doesn't jitter.

### Menu (opens on click)
Sections, in order:

1. **Claude Code — <Plan>** (e.g. "Claude Code — Pro"), disabled header item.
   - One line per limit window, e.g.:
     - `Session (5h)   83%  · resets 10:40 pm (in 2h 58m)`
     - `Weekly (all)    7%  · resets 4:29 am (in 8h)`
     - `Weekly (Fable) 11%  · resets 4:29 am (in 8h)`
   - Render a small textual progress bar in the item title using block chars:
     `▓▓▓▓▓▓▓▓░░ 83%` (10 cells). Attributed string; bar colored by severity:
     normal → labelColor(secondary), ≥70 warning → systemOrange, ≥90 → systemRed.
2. **Codex — <Plan>** (e.g. "Codex — Plus"), same rendering.
   - Windows labeled from `limit_window_seconds`: 18000→`Session (5h)`,
     604800→`Weekly`, else `~Nh window`.
   - If `credits.has_credits`, show `Credits: <balance>`.
3. **Status line**: `Updated 2m ago` (or per-provider error text, see States).
4. Actions:
   - `Refresh Now` (⌘R)
   - `Launch at Login` (checkbox, reflects SMAppService status)
   - `Quit AI Usage` (⌘Q)

### Refresh
- Poll both providers every **60 seconds** (independent async fetches,
  15 s request timeout each).
- Also refresh immediately when the menu is about to open (menuWillOpen) if
  last successful fetch is older than 10 s — menu must still open instantly
  with current data; the refresh updates it when it lands.
- On wake from sleep (NSWorkspace.didWakeNotification), refresh immediately.

### Provider states (edge cases — all must be handled)
Each provider independently resolves to one of:

| State | Detection | Menu display |
|---|---|---|
| OK | fetch + parse succeeded | usage lines |
| Not logged in | Claude: keychain item missing. Codex: `~/.codex/auth.json` missing or unreadable | `Not logged in — run \`claude\` / \`codex login\`` |
| Token expired / unauthorized | HTTP 401/403 | `Session expired — open Claude Code / Codex to re-login` |
| API-key mode (Codex only) | auth.json `auth_mode` != "chatgpt" or `tokens` null | `Signed in with API key — no plan limits to show` |
| Keychain denied (Claude only) | `security` exits non-zero with item present / access error | `Keychain access denied — click to retry` (clicking retries) |
| Network offline / timeout / 5xx | URLError / status ≥ 500 | keep LAST GOOD data, append `⚠ offline — data from 3:12 pm`; if no last-good data: `Can't reach <provider>` |
| Malformed response | JSON parse failure | `Unexpected response from <provider>` (never crash) |

Rules:
- One provider failing must never affect the other's display.
- Never crash on any input; all decoding tolerant (missing/extra/null fields OK).
- Last-good data is kept in memory only (no disk cache in v1).
- **Never log or print tokens.** No token ever appears in logs, errors, or UI.

## Data sources (verified working 2026-07-18)

### Claude Code
1. Credentials: run `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w`
   via `Process`. stdout is JSON:
   ```json
   {"claudeAiOauth":{"accessToken":"sk-ant-oat01-…","refreshToken":"…",
    "expiresAt":1784405657848,"scopes":[…],"subscriptionType":"pro",
    "rateLimitTier":"default_claude_ai"}}
   ```
   - Re-read on every poll (Claude Code rotates the token; we never refresh it
     ourselves and never write to the keychain).
   - `subscriptionType` → plan label (capitalize: "Pro", "Max").
   - If `expiresAt` (ms epoch) is in the past → treat as Token-expired state
     without even calling the API.
2. Usage: `GET https://api.anthropic.com/api/oauth/usage`
   Headers: `Authorization: Bearer <accessToken>`, `anthropic-beta: oauth-2025-04-20`.
   Response (sample, fields we use):
   ```json
   {"five_hour":{"utilization":83.0,"resets_at":"2026-07-18T17:09:59.76+00:00"},
    "seven_day":{"utilization":7.0,"resets_at":"…"},
    "limits":[
      {"kind":"session","group":"session","percent":83,"severity":"warning",
       "resets_at":"2026-07-18T17:09:59.76+00:00","scope":null,"is_active":true},
      {"kind":"weekly_all","group":"weekly","percent":7,"severity":"normal","resets_at":"…","scope":null},
      {"kind":"weekly_scoped","group":"weekly","percent":11,"severity":"normal","resets_at":"…",
       "scope":{"model":{"display_name":"Fable"}}}]}
   ```
   - Prefer `limits[]` when present and non-empty; map kind→label:
     `session`→`Session (5h)`, `weekly_all`→`Weekly (all)`,
     `weekly_scoped`→`Weekly (<scope.model.display_name>)`, unknown kind→titlecased kind.
   - Fallback if `limits` missing: build from `five_hour` (`Session (5h)`) and
     `seven_day` (`Weekly (all)`).
   - `resets_at` is ISO8601 with fractional seconds — parse with
     ISO8601DateFormatter with and without `.withFractionalSeconds`.

### Codex
1. Credentials: read `~/.codex/auth.json` (expand real home even in sandbox):
   ```json
   {"auth_mode":"chatgpt","tokens":{"access_token":"…JWT…",
    "account_id":"660e…"},"last_refresh":"…"}
   ```
   Re-read every poll. Plan type: decode the JWT payload (base64url, second
   segment) → `https://api.openai.com/auth` claim → `chatgpt_plan_type`
   ("plus" → "Plus"). If JWT decode fails, plan label is omitted — not an error.
2. Usage: `GET https://chatgpt.com/backend-api/wham/usage`
   Headers: `Authorization: Bearer <access_token>`,
   `chatgpt-account-id: <account_id>`, `User-Agent: ai-usage-macos/1.0`.
   Response (sample, fields we use):
   ```json
   {"plan_type":"plus",
    "rate_limit":{"primary_window":{"used_percent":2,"limit_window_seconds":604800,
      "reset_at":1784988408},"secondary_window":null},
    "credits":{"has_credits":false,"balance":"0"}}
   ```
   - Show primary_window and secondary_window (skip nulls). `reset_at` is unix
     seconds. `used_percent` may be Int or Double — accept both.
   - Prefer response `plan_type` over JWT for the plan label when present.

## Technical design

Swift 6.2 / AppKit / Swift Package Manager. **No third-party dependencies.**
macOS 13+ deployment target (`platforms: [.macOS(.v13)]`). App is a pure agent
app: `LSUIElement` in Info.plist, `NSApp.setActivationPolicy(.accessory)`.
Concurrency: use `@MainActor` app state + `async/await` URLSession; the
Process/keychain call runs off-main. Handle Swift 6 strict concurrency cleanly.

### Package layout
```
Package.swift                    // executable target "AIUsage", macOS 13
Sources/AIUsage/
  main.swift                     // entry: parses CLI args, starts NSApplication
  AppDelegate.swift              // status item, timer, wake notification
  Models.swift                   // ProviderSnapshot, LimitWindow, ProviderStatus enum
  ClaudeProvider.swift
  CodexProvider.swift
  UsageFormatter.swift           // bars, relative times, status item title
  MenuController.swift           // NSMenu build/update, actions, NSMenuDelegate
  LoginItem.swift                // SMAppService wrapper (guard #available)
  Diagnose.swift                 // --diagnose CLI mode
Tests/AIUsageTests/
  ParsingTests.swift             // decode fixtures incl. malformed/null cases
  FormatterTests.swift           // bar rendering, relative time, title building
```

### Core types (shape, junior engineer may refine)
```swift
enum ProviderStatus { case ok, notLoggedIn(hint: String), expired(hint: String),
  apiKeyMode, keychainDenied, offline(lastGood: Date?), badResponse }
struct LimitWindow { let label: String; let percent: Double; let resetsAt: Date? }
struct ProviderSnapshot { let name: String; let planLabel: String?;
  let windows: [LimitWindow]; let creditsLabel: String?; let status: ProviderStatus;
  let fetchedAt: Date? }
protocol UsageProvider { var name: String { get }; func fetch() async -> ProviderSnapshot }
```

### Testability / diagnostics (required)
- Env overrides read at startup:
  - `AIUSAGE_CODEX_AUTH_PATH` — alternate path for auth.json
  - `AIUSAGE_CLAUDE_KEYCHAIN_JSON_PATH` — if set, read Claude creds JSON from
    this file instead of the keychain (test hook)
  - `AIUSAGE_CLAUDE_USAGE_URL`, `AIUSAGE_CODEX_USAGE_URL` — alternate endpoints
    (lets tests point at local files via `file://` or a localhost server; if a
    file URL, just read it)
- `AIUsage --diagnose`: fetch both providers once, print a human-readable
  report of the resolved state (NO tokens, redact everything sensitive), exit 0.
  Must work without a GUI session.
- Unit tests must cover: full Claude sample above, full Codex sample above,
  Claude fallback path (no `limits`), Codex secondary window present, malformed
  JSON, empty JSON `{}`, 401 mapping, missing auth file mapping, ISO8601 with
  fractional seconds, relative-time formatting, bar rendering at 0/69/70/89/90/100.

### Formatting details
- Relative time: `in 2h 58m`, `in 45m`, `in <1m`; absolute: `h:mm a` local time.
  Reset line: `resets 10:40 pm (in 2h 58m)`. If resetsAt nil, omit.
- Percent display: round to whole number.
- "Updated Xs/Xm ago" from newest successful provider fetch.

### Build & install script
`scripts/build-app.sh` (bash, `set -euo pipefail`):
1. `swift build -c release --arch arm64`
2. Assemble `build/AI Usage.app/Contents/{MacOS,Resources}`; copy binary as
   `AI Usage.app/Contents/MacOS/AIUsage`.
3. Write `Info.plist`: CFBundleIdentifier `com.abhinav.aiusage`,
   CFBundleName `AI Usage`, CFBundleShortVersionString `1.0.0`, LSUIElement true,
   LSMinimumSystemVersion `13.0`, NSHumanReadableCopyright, CFBundleExecutable
   `AIUsage`, CFBundlePackageType `APPL`.
4. `codesign --force --deep --sign - "build/AI Usage.app"` (ad-hoc).
Keep the script idempotent.

## Non-goals (v1)
- No token refreshing, no keychain writes, no disk cache, no history charts,
  no Sparkle updates, no notarization (local personal tool, ad-hoc signed).

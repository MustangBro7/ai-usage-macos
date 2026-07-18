# AI Usage

A tiny macOS menu bar app that shows your **Claude Code** and **Codex
(ChatGPT)** subscription usage limits — live, side by side, all the time.

```
menu bar:   ✳ 83%  ⬡ 19%
```

Click it and you get the full picture: session and weekly windows for each
provider, per-model limits, reset times, credits — with color-coded progress
bars that go orange at 70% and red at 90%.

## What it shows

**Claude Code** (from your Claude subscription)
- Session (5-hour rolling window) — the one that usually bites
- Weekly (all models) and weekly per-model limits
- Plan label (Pro / Max)

**Codex** (from your ChatGPT subscription)
- Session (5-hour) and weekly rate-limit windows
- Extra metered limits (e.g. code review) when the API reports them
- Credits balance, plan label (Plus / Pro)

Data refreshes every 60 seconds, on wake from sleep, and when you open the
menu. When a provider can't be reached you keep the last good data with a
clear "offline — data from 3:12 pm" note.

## How it works (and why it's safe)

The app reads the credentials your CLIs already store locally and calls the
same usage endpoints the CLIs themselves use:

| Provider | Credentials read from | Endpoint |
|---|---|---|
| Claude Code | macOS Keychain item `Claude Code-credentials` (read-only) | `api.anthropic.com/api/oauth/usage` |
| Codex | `~/.codex/auth.json` (read-only) | `chatgpt.com/backend-api/wham/usage` |

- Tokens are **never** written, logged, displayed, or sent anywhere except to
  the official Anthropic/OpenAI endpoints over HTTPS.
- The app never refreshes or rotates tokens — that stays your CLIs' job. If a
  token expires the app tells you to open the CLI and re-login.
- No analytics, no third-party dependencies, no network calls other than the
  two above.

It also fills gaps smartly: Claude Code's own cached usage (`~/.claude.json`)
is used while the usage API is briefly rate-limited, and Codex session-window
data missing from the API is recovered from Codex CLI's local session logs.

## Edge cases handled

Not logged in (either or both), expired tokens, API-key-only Codex setups
(no plan limits to show), Keychain access denied (click to retry), offline /
timeouts / server errors (keeps last good data), API rate-limiting with
exponential backoff, malformed responses — one provider failing never affects
the other, and the app never crashes on bad input.

## Install

### Download (easiest)
1. Grab `AI.Usage.app.zip` from the [latest release](../../releases/latest).
2. Unzip and drag **AI Usage.app** into `/Applications`.
3. First launch: **right-click → Open** (the app is ad-hoc signed, not
   notarized). If macOS still refuses:
   `xattr -d com.apple.quarantine "/Applications/AI Usage.app"`
4. On first run it registers itself to start at login (you can toggle this
   off in the menu). macOS will ask once for permission to read the Claude
   Code Keychain item — click **Always Allow**.

Requires macOS 13+. The binary is universal (Apple Silicon + Intel).

### Build from source
```bash
git clone https://github.com/MustangBro7/ai-usage-macos.git
cd ai-usage-macos
bash scripts/build-app.sh          # runs checks, builds, signs
cp -R "build/AI Usage.app" /Applications/
open "/Applications/AI Usage.app"
```
Only needs the Xcode Command Line Tools (`xcode-select --install`).

## Troubleshooting

- **`✳ –` for Claude** — not logged in to Claude Code, token expired, or
  Keychain access was denied. The menu line tells you which.
- **`⬡ –` for Codex** — not logged in (`codex login`), or you're using an
  API key instead of a ChatGPT plan (plan limits don't apply).
- **Diagnostics** — run the binary with `--diagnose` for a one-shot text
  report: `"/Applications/AI Usage.app/Contents/MacOS/AIUsage" --diagnose`

## Development

- `swift build` — build
- `swift run AIUsageChecks` — run the check suite (no test framework needed,
  works with bare Command Line Tools)
- `bash scripts/build-app.sh` — full bundle build + checks + codesign
- Test hooks: `AIUSAGE_CLAUDE_KEYCHAIN_JSON_PATH`, `AIUSAGE_CODEX_AUTH_PATH`,
  `AIUSAGE_CLAUDE_USAGE_URL`, `AIUSAGE_CODEX_USAGE_URL` (accept `file://`
  URLs), `AIUSAGE_CODEX_SESSIONS_PATH`, `AIUSAGE_CLAUDE_CONFIG_PATH`

Built as an experiment in AI pair development: product direction, specs and
code review by Claude (Fable 5), implementation by GPT-5.6 Sol via Codex CLI.
See `WORKFLOW.md` and `SPEC.md`.

## Disclaimer

Not affiliated with Anthropic or OpenAI. Uses undocumented endpoints that the
CLIs use internally; they may change without notice. If a provider changes
its API the affected panel degrades gracefully until the app is updated.

## License

MIT — see [LICENSE](LICENSE).

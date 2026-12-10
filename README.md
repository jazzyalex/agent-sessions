# Agent Sessions for macOS

[![Build](https://github.com/jazzyalex/agent-sessions/actions/workflows/ci.yml/badge.svg)](https://github.com/jazzyalex/agent-sessions/actions/workflows/ci.yml)

## New in v8: Antigravity Desktop + CLI

Search your **Antigravity Desktop and CLI** conversations in one Mac app. Find work by project, follow child sessions, and resume supported CLI conversations. Quota Meter shows your Gemini and Other balances and estimates how fast each active Antigravity CLI session is using its quota.

Also search [Codex](https://jazzyalex.github.io/agent-sessions/guides/codex-local-history.html?campaign=github&ref=readme-guide), [Claude Code](https://jazzyalex.github.io/agent-sessions/guides/claude-code-jsonl-history.html?campaign=github&ref=readme-guide), and [Cursor](https://jazzyalex.github.io/agent-sessions/guides/cursor-agent-local-history.html?campaign=github&ref=readme-guide), and 13 other coding agents.

Open source. Your session history stays on your Mac. No telemetry.

<p align="center">
  <a href="https://github.com/jazzyalex/agent-sessions/releases/download/v8.0/AgentSessions-8.0.dmg"><b>Download Agent Sessions 8.0</b></a>
  ·
  <a href="https://jazzyalex.github.io/agent-sessions/?campaign=github&ref=readme-demo#antigravity-runway">Watch the Antigravity demo</a>
  ·
  <a href="#install">Quick start</a>
</p>

Requires macOS 14 or later.

<p align="center">
  <img src="docs/assets/antigravity-quota-meter-v8.png" alt="Quota Meter showing Gemini and Other balances and estimated weekly burn for Hydrogen and Sonnet sessions, alongside Codex and Claude Code" width="100%" style="max-width:760px;border-radius:8px;"/>
</p>

<p align="center"><em>Antigravity CLI sessions show their estimated burn under Gemini or Other, alongside Codex and Claude Code.</em></p>

## Install

Open [AgentSessions-8.0.dmg](https://github.com/jazzyalex/agent-sessions/releases/download/v8.0/AgentSessions-8.0.dmg) and drag **Agent Sessions.app** into Applications, or install with Homebrew.

```bash
brew install --cask jazzyalex/agent-sessions/agent-sessions
```

Open the app, select an agent in the source filter, and search for a file path or phrase you remember. Open a matching session to read the transcript.

Updates are signed, notarized, and delivered through Sparkle.

## What it does

- **Find past work.** Search terms, phrases, file paths, complete session IDs, prefixes, and Boolean queries across local agent histories. Press Return to verify the full eligible history and see explicit coverage.
- **Pick up where you left off.** Copy a resume command or open a supported CLI session in Terminal.app, iTerm2, Warp, Ghostty, or Macterm. Ghostty requires AppleScript support (verified with 1.4.0).
- **See which session is burning your quota.** Track live Codex and Claude burn, estimated Antigravity CLI burn, and OpenCode token and cost rates. Switch between quota, tokens, and estimated API-equivalent cost.
- **See what a session used.** Session Info opens beside every supported agent transcript, showing immediate provider-neutral metadata and detailed model, token, activity, or pricing data when the source records it.
- **Compare agent economics.** Analytics compares API-equivalent value and attributed quota by agent, model, and thinking effort, with explicit timing and coverage limits.
- **Keep transcripts on your Mac.** Agent Sessions builds its search index locally and does not upload session history.

<p align="center">
  <img src="docs/assets/sessions-main-window-with-current-quota.png" alt="Agent Sessions showing the selected Claude transcript and a floating Codex and Claude Quota Meter" width="100%" style="max-width:960px;border-radius:8px;"/>
</p>

<p align="center"><em>Browse local conversations in Sessions and see live burn in the floating Quota Meter.</em></p>

## What's new

- [8.0](https://github.com/jazzyalex/agent-sessions/releases/tag/v8.0) brings Antigravity Desktop and CLI together in Sessions. Browse conversations by project and see live estimated CLI burn in Quota Meter.
- [7.0.2](https://github.com/jazzyalex/agent-sessions/releases/tag/v7.0.2) fixes the Desktop Quota Meter crash and verifies newer session formats across eight agents.
- [7.0.1](https://github.com/jazzyalex/agent-sessions/releases/tag/v7.0.1) restores OpenCode 2.4.1 replies, ranks search results with excerpts, and lets you compare effort settings and open their transcripts in Economics.

Browse [all release notes](https://github.com/jazzyalex/agent-sessions/releases) or read the [changelog](docs/CHANGELOG.md).

## Supported sources

Browse and search 16 active agent formats and legacy Droid sessions. Session Info is available for every source. Resume depends on the source, session, and installed CLI version.

| Source | Local history | Resume |
|---|---|---|
| Codex | Desktop, CLI, VS Code | Supported sessions |
| Claude Code | Claude Desktop, Claude Code CLI | Supported sessions |
| Cursor | Agents Window, CLI | Supported sessions |
| GitHub Copilot CLI | CLI | Supported sessions |
| OpenCode | Desktop, TUI | Supported sessions |
| Antigravity | Desktop, CLI | Supported CLI sessions |
| Pi | CLI | Supported sessions |
| Kimi Code | CLI | Supported sessions |
| Grok CLI | CLI | Supported sessions |
| Hermes | CLI | Supported sessions |
| OpenClaw | CLI | Browse only |
| Qwen Code | CLI | Active sessions (end-to-end unverified) |
| Devin CLI | CLI | Supported active sessions |
| fx | CLI | Command tested (interactive reopen unverified) |
| Cline | Desktop, CLI | Browse only |
| DeepSeek Harness | CLI | Browse only |
| Droid | Legacy CLI sessions | Browse only |

Format-maintenance owners, verification dates, and tested versions are in [STEWARDS.md](STEWARDS.md). [Session-Bench](https://jazzyalex.github.io/agent-sessions/bench/?campaign=github&ref=readme-bench) compares ten agents across 20 evidence-backed format gates.

## Quota Meter

See your account balances and which active sessions are spending them.

- Per-session burn against available 5-hour and weekly windows.
- Four views: 5-hour, weekly, tokens per hour, and estimated API-equivalent dollars per hour.
- Per-model pricing when one session uses more than one model.
- Explicit unavailable states when a provider does not expose a usable limit.

The dollar view estimates cost at API rates. [See the Quota Meter in the MacBook notch](docs/assets/quota-meter-notch-small.gif).

<p align="center">
  <img src="docs/assets/quota-meter-session-burn.png" alt="Quota Meter showing weekly burn rates for active Codex sessions and a Claude session" width="100%" style="max-width:770px;border-radius:8px;"/>
</p>

The bars on the right show how quickly each active session is consuming its weekly quota.

### Antigravity CLI

Quota Meter shows your Antigravity account’s 5-hour and weekly balances and reset times for **Gemini** and **Other**. Claude and GPT models in Antigravity use the Other pool. Session Runway shows each active CLI session’s estimated pace under its pool. In Settings → Usage Tracking, turn on **Enable Antigravity tracking**.

<details>
  <summary>Watch Gemini Hydrogen and Claude Sonnet in Session Runway</summary>
  <p align="center">
    <img src="docs/assets/agy-runway.gif" alt="Antigravity Quota Meter showing Gemini Hydrogen under Gemini and Claude Sonnet under Other, with changing estimated weekly burn bars" width="100%" style="max-width:770px;border-radius:8px;"/>
  </p>
</details>

## Session Info

Open Session Info beside any supported agent transcript with ⇧⌘I or the gauge button in the toolbar. It starts with provider-neutral metadata from the loaded session row, then reads the session's own records when detailed telemetry is supported.

- **Quick info for every source** — provider, current model or configuration, and title when recorded.
- **Detailed telemetry where available** — price at published API rates, total tokens, request count, token mix, model history, and activity.
- **Honest boundaries** — unsupported cost, quota, token, and history fields stay labeled unavailable instead of being inferred.

The price is an API-equivalent estimate, not your subscription bill.

<p align="center">
  <img src="docs/assets/session-info-codex.png" alt="Session Info beside a Codex transcript, showing price at API rates, a 98% cached token mix, model and thinking effort, activity, and a history of model and effort changes" width="100%" style="max-width:816px;border-radius:8px;"/>
</p>

## Local-history guides

- [Find and search old Codex CLI, Desktop, and VS Code sessions](https://jazzyalex.github.io/agent-sessions/guides/codex-local-history.html?campaign=github&ref=readme-guide)
- [Find and search Claude Code JSONL history](https://jazzyalex.github.io/agent-sessions/guides/claude-code-jsonl-history.html?campaign=github&ref=readme-guide)
- [Search Cursor Agent transcripts](https://jazzyalex.github.io/agent-sessions/guides/cursor-agent-local-history.html?campaign=github&ref=readme-guide)
- [Browse OpenCode SQLite history](https://jazzyalex.github.io/agent-sessions/guides/opencode-sqlite-history.html?campaign=github&ref=readme-guide)
- [Browse GitHub Copilot CLI history](https://jazzyalex.github.io/agent-sessions/guides/copilot-cli-local-history.html?campaign=github&ref=readme-guide)
- [Browse Antigravity CLI history](https://jazzyalex.github.io/agent-sessions/guides/antigravity-cli-local-history.html?campaign=github&ref=readme-guide)
- [Browse Hermes Agent history](https://jazzyalex.github.io/agent-sessions/guides/hermes-agent-state-db-history.html?campaign=github&ref=readme-guide)
- [Browse OpenClaw history](https://jazzyalex.github.io/agent-sessions/guides/openclaw-local-agent-history.html?campaign=github&ref=readme-guide)

## Privacy and network access

- Transcript discovery, parsing, indexing, search, and navigation happen locally.
- Agent session folders are read rather than rewritten.
- Explicit actions can open resume commands or manage saved copies.
- Optional network access checks for signed Sparkle updates and fetches a public model-price list. Both requests exclude transcript data.
- OpenCode Go quota tracking is off by default. When you turn it on, Quota Meter polls `opencode.ai` with your stored OpenCode API key while its OpenCode Go section is visible. Only the usage request is sent; no transcript data.

Read the [privacy policy](docs/PRIVACY.md) and [security notes](docs/security.md).

## Contributing

Missing your agent? Use the [new source form](https://github.com/jazzyalex/agent-sessions/issues/new?template=new-agent-source.yml). You can contribute a sanitized fixture without writing Swift, adopt an existing format as a steward, or follow the [contribution guide](docs/CONTRIBUTING.md).

See the [development setup](docs/CONTRIBUTING.md#development-setup) for build and test commands.

Found a session you thought you had lost? [Star Agent Sessions](https://github.com/jazzyalex/agent-sessions) to help other developers find it.

## Also by me

[Living Wall](https://livingwallapp.com/gh) — a little living world on your Mac desktop. Waves roll in, a dog trots across the yard, fish drift by on the reef.

## License

MIT. See [LICENSE](LICENSE).

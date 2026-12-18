# Security (Agent Sessions)

Agent Sessions is a local-first app. Session data stays on your Mac and is not sent to a server.

## Data access model
- The app reads session logs from local folders you choose (or the default CLI locations).
- Supported default locations include local session stores for CLI tools, desktop apps, and app-bundled agents such as Cursor Agent, Hermes, OpenClaw, OpenCode, Codex Desktop, and Claude Desktop.
- The app may build a local index/database to enable search and navigation.
- Agent Sessions opens supported SQLite stores read-only when possible and does not write into agent-owned history databases.

## Network activity
- The app does not include telemetry, analytics, or remote logging.
- Optional update checking (Sparkle), if enabled, and an optional fetch of a public model-price list.
- Optional OpenCode Go quota polling, off by default. When **Enable OpenCode Go tracking** is on and the OpenCode Go section of Quota Meter is visible, the app sends a read-only HTTPS `GET` to `https://opencode.ai/inference/go/v1/usage` about every two minutes and when a quota window resets. It authenticates with the OpenCode API key already on your Mac (`OPENCODE_GO_API_KEY`, then a Go-specific `auth.json` entry, then `OPENCODE_API_KEY` or the generic `opencode` entry; only `api`-type entries are used). The key is sent only to opencode.ai, is never written to disk or logs, and the cached balance is cleared when the key changes or is removed. Polling stops, and any in-flight request is cancelled, when the section is hidden.

## Update integrity (Sparkle)
- Update checks use Sparkle.
- Updates are signed (EdDSA signatures generated via Sparkle `generate_appcast`).
- The appcast is served over HTTPS.

## Reporting
If you believe you have found a security issue, contact `jazzyalex@gmail.com` with details and reproduction steps.

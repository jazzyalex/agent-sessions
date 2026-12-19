# Privacy Policy (Agent Sessions)

Agent Sessions is a local-first app.

## Data collection
- No telemetry
- No analytics
- No remote logging
- No advertising identifiers

## Data processing
- Session logs are read from local folders you choose.
- Agent Sessions also reads supported default local agent storage, such as Codex, Claude, Cursor Agent, Hermes, OpenCode, OpenClaw, Gemini, Copilot, and Pi session stores.
- The app may build a local index/database to enable search and navigation.
- Cursor Agent support covers local `agent-transcripts` plus chat metadata. It does not upload or parse unrelated hosted Cursor data.

## Data sharing
- No session data is sent to any server.
- Optional update checks (Sparkle) and optional model-price updates for Session Runway download public files without sending personal or session data.
- If you turn on **Enable OpenCode Go tracking** in Settings → Usage Tracking (off by default), the app sends an authenticated read-only request to `https://opencode.ai/inference/go/v1/usage` about every two minutes and when a quota window resets while the OpenCode Go section of Quota Meter is visible. The request carries the OpenCode API key already stored on your Mac (`OPENCODE_GO_API_KEY`, `OPENCODE_API_KEY`, or OpenCode's `auth.json`) as a bearer token and receives your 5-hour, weekly, and monthly usage. No session or transcript data is sent, and the key is not stored or logged by Agent Sessions.

## Contact
jazzyalex@gmail.com

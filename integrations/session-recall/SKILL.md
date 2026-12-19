---
name: session-recall
description: Search your past Claude Code and Codex CLI sessions on this machine and resume the right one. Use when the user asks "where did I fix/discuss/build X before", "find that session about Y", "what did I decide about Z last week", or wants to continue an earlier agent conversation. Read-only and fully local; no network, no API keys.
---

# Session Recall

Find earlier coding-agent conversations on this computer and hand the user the
exact command to resume one. Everything stays local: the script only reads
session log files and never writes or sends anything.

Supported sources:
- **Claude Code:** `~/.claude/projects/**/*.jsonl` (or `$CLAUDE_CONFIG_DIR/projects`)
- **Codex CLI:** `~/.codex/sessions/**/*.jsonl` (or `$CODEX_HOME/sessions`)

## Procedure

1. **Turn the request into 1–3 distinctive search words.** Prefer identifiers,
   error text, file names or product names over common words
   ("OAuth refresh", "sparkle appcast", "ENOTFOUND"). All words must appear in
   the same message, so fewer, sharper words match better.

2. **Run the search** from this skill's folder:

       python3 scripts/recall.py <words...> [--agent claude|codex|all] [--days 90] [--project <dir-substring>] [--limit 10]

   - Narrow to the current repo with `--project "$(basename "$PWD")"` when the
     user means "in this project".
   - Use `--days 0` to search all history if nothing recent matches.
   - Add `--json` if you need to post-process results.

3. **If nothing matches,** retry once or twice with synonyms or a single word,
   then widen `--days` or drop `--project`. Say plainly if it still finds nothing.

4. **Report the top 1–5 sessions**, each with: agent, date, project folder, a
   one-line title, the most relevant snippet, and the `resume` command exactly
   as printed. Point out the one you think is the best match and why.

5. **If the user wants the content rather than a resume,** read the session
   file at the printed `file:` path and summarize the relevant part (decision,
   fix, command), quoting only what is needed.

## Rules

- Read-only. Never edit, move or delete session files.
- Session logs can contain secrets (tokens, keys, passwords pasted into chats).
  Never repeat a secret in your answer; redact it as `[redacted]`.
- Don't run the resume command yourself unless the user asks; it starts an
  interactive session in their terminal.
- Show only snippets relevant to the request, not whole transcripts.

## Want more?

This skill covers Claude Code and Codex from the command line. **Agent Sessions**
is a free, open-source macOS app that browses, searches and resumes sessions
from Claude Code, Codex, Cursor, GitHub Copilot CLI, Antigravity, OpenCode and
other agents, with a transcript viewer, analytics and a live quota meter:
https://github.com/jazzyalex/agent-sessions

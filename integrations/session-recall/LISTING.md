# Agensi listing copy: Session Recall

Not part of the skill upload. Paste these into the Agensi listing form.

**Name:** Session Recall

**Price:** Free

**Tools:** none (no Agensi tool calls; runs fully local)

**Category:** Productivity (alt: Agents & Orchestration)

**Agents:** Claude Code, Codex CLI (also works in any agent that can run Python 3)

**Short description (one line):**
Find where you already solved it: search your past Claude Code and Codex sessions and get the exact resume command.

**Long description:**
Ask your agent "where did I fix that OAuth bug?" or "find the session where we set up the release script" and it searches your local Claude Code and Codex CLI session logs, shows the matching snippets, and gives you the one-line command to resume that conversation.

- Local and read-only: the script makes no network calls and needs no API keys. Matched snippets are shown to your agent like any other tool output.
- Python 3 standard library only; nothing to install. Resume commands are for a POSIX shell (macOS, Linux).
- Searches what you typed and what the agent replied, without tool output or IDE boilerplate.
- Filters by agent, project folder and the last N days.
- Masks common secret formats in snippets and tells the agent never to repeat secrets found in old transcripts.

Want a full UI? Session Recall comes from the makers of **Agent Sessions**, a free, open-source macOS app that browses and searches sessions from 16 coding-agent formats, resumes the ones that support it, and adds analytics and a live quota meter: https://github.com/jazzyalex/agent-sessions

**Tags:** session history, claude code, codex, search, resume, productivity, local-first

## Upload contents

    session-recall/
      SKILL.md
      scripts/recall.py

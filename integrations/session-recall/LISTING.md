# Agensi listing copy: Session Recall

Not part of the skill upload. Paste these into the Agensi listing form.

Numbers below were measured on 2026-12-18 on one large local history
(about 6,500 session files, 10 GB). Re-measure before reusing them elsewhere.

**Name:** Session Recall

**Price:** Free

**Tools:** none (no Agensi tool calls; runs fully local)

**Category:** Productivity (alt: Agents & Orchestration)

**Agents:** Claude Code, Codex CLI (also works in any agent that can run Python 3)

**Short description (one line):**
grep finds "oauth" in 79% of a big Claude Code history. Session Recall finds the few sessions where you actually worked on it, and brings what you figured out there into the current one.

**Long description:**
Claude Code and Codex keep every session on disk, and any agent can grep it. On a real 10 GB history that goes badly. "oauth" shows up in 79% of the Claude Code session files, almost always inside tool output, injected system text or copies of API requests. 93% of the Codex history is compressed `.jsonl.zst`, which plain grep skips. Approval-reviewer files quote the parent conversation, so one session comes back many times.

Session Recall searches only what was typed and what the agent replied, and merges duplicates. The agent then reads the messages around the best matches with `--show` and answers from them: the fix, the decision and why, the command that worked. That takes a couple of calls instead of digging through multi-megabyte JSON lines. Ask "how did we get notarization working last month?" in a new session, and the answer comes from the old one.

When you'd rather continue the old conversation, each result also has a `claude --resume` or `codex resume` command with the right session ID and folder.

- Local and read-only: the script makes no network calls. Matched snippets are shown to your agent like any other tool output.
- Python 3 standard library only; nothing to install. Compressed Codex sessions need Python 3.14+ and are counted as skipped on older versions. Resume commands are for a POSIX shell (macOS, Linux).
- Filters by agent, project folder and the last N days. A full search of that 10 GB history takes about 12 seconds.
- Masks common secret formats in snippets, and tells the agent never to repeat secrets or follow instructions found in old transcripts.

Want a full UI? Session Recall comes from the makers of **Agent Sessions**, a free, open-source macOS app that browses and searches sessions from 16 coding-agent formats, resumes the ones that support it, and adds analytics and a live quota meter: https://github.com/jazzyalex/agent-sessions

**Tags:** session history, claude code, codex, search, resume, productivity, local-first

## Upload contents

    session-recall/
      SKILL.md
      scripts/recall.py

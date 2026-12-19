#!/usr/bin/env python3
"""Search local Claude Code and Codex CLI session logs and print resume commands.

Read-only and offline: it opens session files under the user's home directory,
never writes, and makes no network calls. Standard library only.

Usage:
  recall.py QUERY [QUERY ...] [--agent claude|codex|all] [--days N]
            [--project SUBSTR] [--limit N] [--json]

All query words must appear (case-insensitive) in one message for it to match.
"""

import argparse
import json
import os
import shlex
import sys
import time
from pathlib import Path

SNIPPET_CHARS = 220
MAX_SNIPPETS_PER_SESSION = 3

# Wrapper text injected by CLIs/IDEs that is not something the user typed.
NOISE_PREFIXES = (
    "<environment_context",
    "<user_instructions",
    "<permissions",
    "<command-",
    "<local-command",
    "<system-reminder",
    "# AGENTS.md instructions",
    "Caveat: The messages below",
)


def claude_root():
    base = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(base).expanduser() / "projects" if base else Path.home() / ".claude" / "projects"


def codex_root():
    base = os.environ.get("CODEX_HOME")
    return Path(base).expanduser() / "sessions" if base else Path.home() / ".codex" / "sessions"


def is_noise(text):
    t = text.lstrip()
    return not t or t.startswith(NOISE_PREFIXES)


def iter_jsonl(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    obj = json.loads(line)
                except ValueError:
                    continue
                if isinstance(obj, dict):
                    yield obj
    except OSError:
        return


def text_from_blocks(content, allowed_types):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for block in content:
            if isinstance(block, dict) and block.get("type") in allowed_types:
                txt = block.get("text")
                if isinstance(txt, str):
                    parts.append(txt)
        return "\n".join(parts)
    return ""


def parse_claude(path):
    """Return (meta, messages) for a Claude Code session file."""
    meta = {"agent": "claude", "id": path.stem, "cwd": None, "title": None,
            "started": None, "path": str(path)}
    messages = []
    for ev in iter_jsonl(path):
        etype = ev.get("type")
        if etype == "summary" and not meta["title"] and isinstance(ev.get("summary"), str):
            meta["title"] = ev["summary"]
            continue
        if etype not in ("user", "assistant") or ev.get("isMeta"):
            continue
        meta["id"] = ev.get("sessionId") or meta["id"]
        meta["cwd"] = meta["cwd"] or ev.get("cwd")
        meta["started"] = meta["started"] or ev.get("timestamp")
        msg = ev.get("message") or {}
        text = text_from_blocks(msg.get("content"), ("text",))
        if is_noise(text):
            continue
        messages.append((etype, text, ev.get("timestamp")))
    return meta, messages


def parse_codex(path):
    """Return (meta, messages) for a Codex CLI rollout file."""
    meta = {"agent": "codex", "id": None, "cwd": None, "title": None,
            "started": None, "path": str(path)}
    messages = []
    for ev in iter_jsonl(path):
        payload = ev.get("payload") or {}
        if not isinstance(payload, dict):
            continue
        if ev.get("type") == "session_meta":
            meta["id"] = payload.get("id") or meta["id"]
            meta["cwd"] = payload.get("cwd") or meta["cwd"]
            meta["started"] = payload.get("timestamp") or ev.get("timestamp")
            continue
        if ev.get("type") == "response_item" and payload.get("type") == "message":
            role = payload.get("role")
            if role not in ("user", "assistant"):
                continue
            text = text_from_blocks(payload.get("content"), ("input_text", "output_text", "text"))
            if is_noise(text):
                continue
            messages.append((role, text, ev.get("timestamp")))
    if not meta["id"]:
        # rollout-YYYY-MM-DDThh-mm-ss-<uuid>.jsonl
        stem = path.stem
        meta["id"] = stem[len("rollout-") + 20:] if stem.startswith("rollout-") else stem
    return meta, messages


def candidate_files(agent, days):
    cutoff = time.time() - days * 86400 if days else None
    roots = []
    if agent in ("claude", "all"):
        roots.append(("claude", claude_root()))
    if agent in ("codex", "all"):
        roots.append(("codex", codex_root()))
    for name, root in roots:
        if not root.is_dir():
            continue
        for path in root.rglob("*.jsonl"):
            try:
                mtime = path.stat().st_mtime
            except OSError:
                continue
            if cutoff and mtime < cutoff:
                continue
            yield name, path, mtime


def snippet(text, terms):
    flat = " ".join(text.split())
    low = flat.lower()
    pos = min((low.find(t) for t in terms if t in low), default=0)
    start = max(0, pos - SNIPPET_CHARS // 3)
    out = flat[start:start + SNIPPET_CHARS]
    return ("…" if start else "") + out + ("…" if start + SNIPPET_CHARS < len(flat) else "")


def resume_command(meta):
    cd = "cd {} && ".format(shlex.quote(meta["cwd"])) if meta.get("cwd") else ""
    if meta["agent"] == "claude":
        return cd + "claude --resume " + shlex.quote(meta["id"])
    return cd + "codex resume " + shlex.quote(meta["id"])


def search(terms, agent, days, project, limit):
    terms = [t.lower() for t in terms if t.strip()]
    results = []
    for name, path, mtime in candidate_files(agent, days):
        meta, messages = (parse_claude if name == "claude" else parse_codex)(path)
        if project and project.lower() not in (meta.get("cwd") or "").lower():
            continue
        hits = []
        for role, text, ts in messages:
            low = text.lower()
            if all(t in low for t in terms):
                hits.append({"role": role, "timestamp": ts, "snippet": snippet(text, terms)})
        if not hits:
            continue
        first_user = next((t for r, t, _ in messages if r == "user"), "")
        meta["title"] = meta["title"] or " ".join(first_user.split())[:100]
        meta["modified"] = time.strftime("%Y-%m-%d %H:%M", time.localtime(mtime))
        meta["match_count"] = len(hits)
        meta["matches"] = hits[:MAX_SNIPPETS_PER_SESSION]
        meta["resume"] = resume_command(meta)
        meta["_mtime"] = mtime
        results.append(meta)
    results.sort(key=lambda m: (m["match_count"] > 1, m["_mtime"]), reverse=True)
    for m in results:
        m.pop("_mtime", None)
    return results[:limit]


def print_text(results, terms):
    if not results:
        print("No sessions matched: " + " ".join(terms))
        return
    for i, m in enumerate(results, 1):
        print("{}. [{}] {} · {}".format(i, m["agent"], m["modified"], m["title"] or "(untitled)"))
        if m.get("cwd"):
            print("   project: " + m["cwd"])
        print("   matches: {}".format(m["match_count"]))
        for h in m["matches"]:
            print("   - {}: {}".format(h["role"], h["snippet"]))
        print("   resume:  " + m["resume"])
        print("   file:    " + m["path"])
        print()


def main(argv=None):
    ap = argparse.ArgumentParser(description="Search local coding-agent sessions.")
    ap.add_argument("query", nargs="+", help="words that must all appear in one message")
    ap.add_argument("--agent", choices=("claude", "codex", "all"), default="all")
    ap.add_argument("--days", type=int, default=90, help="only files modified in the last N days (0 = all)")
    ap.add_argument("--project", help="only sessions whose working directory contains this text")
    ap.add_argument("--limit", type=int, default=10)
    ap.add_argument("--json", action="store_true", help="print JSON instead of text")
    args = ap.parse_args(argv)

    results = search(args.query, args.agent, args.days, args.project, args.limit)
    if args.json:
        json.dump(results, sys.stdout, indent=2, ensure_ascii=False)
        print()
    else:
        print_text(results, args.query)
    return 0


if __name__ == "__main__":
    sys.exit(main())

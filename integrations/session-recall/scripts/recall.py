#!/usr/bin/env python3
"""Search local Claude Code and Codex CLI session logs, read the matching
messages back (--show), and print resume commands.

Read-only and offline: it opens session files under the user's home directory,
never writes, and makes no network calls. Standard library only. Cold Codex
rollouts (.jsonl.zst) are read with compression.zstd when the running Python
has it (3.14+); otherwise they are skipped and counted.

Usage:
  recall.py QUERY [QUERY ...] [--agent claude|codex|all] [--days N]
            [--project SUBSTR] [--limit N] [--json]
  recall.py --show SESSION_ID [QUERY ...] [--around N]

Only what a person typed and what the agent replied is searched: tool calls,
tool output, reasoning and harness-injected text are left out. All query words
must appear (case-insensitive) in one message for it to match.
"""

import argparse
import json
import os
import re
import shlex
import sys
import time
from pathlib import Path

try:  # Python 3.14+ ships zstd in the standard library.
    from compression import zstd
except ImportError:
    zstd = None

SNIPPET_CHARS = 220
MAX_SNIPPETS_PER_SESSION = 3
SHOW_MESSAGE_CHARS = 1500
CHUNK_BYTES = 8 << 20           # read big files in ~8 MB slices that end on a newline
FIRST_PROMPT_MAX_LINE = 2 << 20  # don't json-parse huge tool-result lines for a title
FIRST_PROMPT_MAX_TRIES = 200

UUID_RE = re.compile(r"^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$")
ROLLOUT_RE = re.compile(
    r"^rollout-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}-"
    r"([0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})\.jsonl(?:\.zst)?$")
TAG_OPEN_RE = re.compile(r"<([A-Za-z][\w-]*)(?:\s[^>]*)?>")
CODEX_CWD_RE = re.compile(r"<cwd>\s*(.*?)\s*</cwd>", re.S)
CLAUDE_CWD_RE = re.compile(rb'"cwd"\s*:\s*"((?:[^"\\]|\\.)*)"')
USER_MARKER_RE = {"claude": re.compile(rb'"type"\s*:\s*"user"'),
                  "codex": re.compile(rb'"role"\s*:\s*"user"')}

# Wrapper blocks that CLIs, IDEs and harnesses put in the user turn: <tag ...>…</tag>.
# They are stripped from the front of each text block; anything after them is kept.
WRAPPER_TAGS = frozenset((
    "system-reminder", "environment_context", "user_instructions", "permissions",
    "skills_instructions", "apps_instructions", "plugins_instructions",
    "recommended_plugins", "collaboration_mode", "app-context", "INSTRUCTIONS",
    "task-notification", "local-command-caveat", "local-command-stdout",
    "local-command-stderr", "bash-stdout", "bash-stderr", "turn_aborted",
    "user_shell_command", "guardian_context_omission", "artifact-content-auth",
    "subagent_notification", "side-sessions-event", "codex_internal_context",
    "external_codex_apps_open_page", "skill", "user_action", "image",
))
SINGLE_TAGS = frozenset(("image",))  # may appear without a closing tag
# Blocks that are harness text as a whole, not something a person typed.
NOISE_PREFIXES = (
    "Caveat: The messages below were generated",
    "Base directory for this skill:",
    "This session is being continued from a previous conversation",
    "[Request interrupted by user",
    "Stop hook feedback:",
    "Another Claude session",
    "[Image: ",
)
# Records too large and too repetitive to be worth parsing (Claude request copies).
SKIP_LINE_PREFIXES = (b'{"type":"api-request',)

# Best-effort secret redaction for everything this script prints.
REDACTIONS = [
    (re.compile(r"-----BEGIN [A-Z0-9 ]+-----.*?(?:-----END [A-Z0-9 ]+-----|\Z)", re.S), "[redacted PEM block]"),
    (re.compile(r"\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}"), "sk-[redacted]"),
    (re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"), "gh_[redacted]"),
    (re.compile(r"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"), "AKIA[redacted]"),
    (re.compile(r"\bxox[abposr]-[A-Za-z0-9-]{10,}"), "xox-[redacted]"),
    (re.compile(r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+"), "[redacted JWT]"),
    (re.compile(r"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{12,}"), r"\1 [redacted]"),
    (re.compile(r"(?i)\b((?:password|passwd|pwd|secret|client_secret|api[_-]?key|access[_-]?key|"
                r"auth[_-]?token|token)\b[\"']?\s*[:=]\s*[\"']?)[^\s\"',;]{4,}"), r"\1[redacted]"),
]
ANSI_RE = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])")
CONTROL_RE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069]")


# --------------------------------------------------------------------------- text

def redact(text):
    for rx, repl in REDACTIONS:
        text = rx.sub(repl, text)
    return text


def strip_controls(text):
    """Remove ANSI escapes, control and bidi characters before printing."""
    return CONTROL_RE.sub("", ANSI_RE.sub("", text or ""))


def safe(text):
    return redact(strip_controls(text))


def normalize(text):
    return " ".join(text.split()).lower()


def clean_block(text):
    """Return the part of one content block a person typed, or "" if it is noise."""
    rest = text
    while True:
        rest = rest.lstrip()
        if not rest:
            return ""
        if rest.startswith("<command-"):
            # Slash command: <command-name>/x</command-name> … <command-args>text</command-args>
            name = re.search(r"<command-name>(.*?)</command-name>", rest, re.S)
            args = re.search(r"<command-args>(.*?)</command-args>", rest, re.S)
            args = args.group(1).strip() if args else ""
            if not args:
                return ""
            return ((name.group(1).strip() + " ") if name else "") + args
        m = TAG_OPEN_RE.match(rest)
        if m and m.group(1) in WRAPPER_TAGS:
            close = rest.find("</" + m.group(1), m.end())
            if close < 0:
                if m.group(1) in SINGLE_TAGS:  # e.g. <image name=… path=…> placeholder
                    rest = rest[m.end():]
                    continue
                return ""
            end = rest.find(">", close)
            rest = rest[end + 1:] if end >= 0 else ""
            continue
        if rest.startswith("# AGENTS.md instructions"):
            close = rest.find("</INSTRUCTIONS>")
            if close < 0:
                return ""
            rest = rest[close + len("</INSTRUCTIONS>"):]
            continue
        if rest.startswith(NOISE_PREFIXES):
            return ""
        return rest


def block_texts(content, allowed_types):
    if isinstance(content, str):
        return [content]
    out = []
    if isinstance(content, list):
        for block in content:
            if isinstance(block, dict) and block.get("type") in allowed_types:
                txt = block.get("text")
                if isinstance(txt, str):
                    out.append(txt)
    return out


def as_str(value):
    return value if isinstance(value, str) and value else None


# ----------------------------------------------------------------- record shapes

def claude_message(ev):
    """(role, text, timestamp) for a Claude Code record, or None."""
    role = ev.get("type")
    if role not in ("user", "assistant") or ev.get("isMeta") or ev.get("isCompactSummary"):
        return None
    msg = ev.get("message")
    if not isinstance(msg, dict):
        return None
    parts = [clean_block(t) for t in block_texts(msg.get("content"), ("text",))]
    text = "\n".join(p for p in parts if p)
    return (role, text, as_str(ev.get("timestamp"))) if text else None


def codex_message(ev):
    """(role, text, timestamp) for a Codex rollout record (current or legacy), or None."""
    payload = ev.get("payload")
    if ev.get("type") == "response_item" and isinstance(payload, dict):
        item = payload
    elif ev.get("type") == "message" and "payload" not in ev:
        item = ev  # legacy rollouts: records are not wrapped in a payload
    else:
        return None
    if item.get("type") != "message" or item.get("role") not in ("user", "assistant"):
        return None
    parts = [clean_block(t) for t in block_texts(item.get("content"), ("input_text", "output_text", "text"))]
    text = "\n".join(p for p in parts if p)
    return (item["role"], text, as_str(ev.get("timestamp"))) if text else None


def codex_cwd_from(ev):
    """Legacy rollouts only record the folder inside <environment_context>."""
    item = ev.get("payload") if isinstance(ev.get("payload"), dict) else ev
    for t in block_texts(item.get("content"), ("input_text", "text")):
        m = CODEX_CWD_RE.search(t)
        if m and m.group(1):
            return m.group(1)
    return None


def codex_surface(source, originator):
    """Mirror of AgentSessions' classifyCodexSurface (SessionIndexer.swift)."""
    if isinstance(source, dict) and "subagent" in source:
        return "subagent"
    o = (originator or "").lower()
    s = source.lower() if isinstance(source, str) else ""
    if s in ("cli", "exec"):
        return "cli"
    if "desktop" in o or "app" in o:
        return "desktop"
    if o == "codex_vscode":
        return "vscode"
    if o in ("codex_cli_rs", "codex-tui"):
        return "cli"
    if s == "vscode":
        return "vscode"
    return "other"


def loads(line):
    try:
        obj = json.loads(line)
    except (ValueError, UnicodeDecodeError, RecursionError):
        return None
    return obj if isinstance(obj, dict) else None


# ------------------------------------------------------------------ file reading

def iter_chunks(path):
    """Yield slices of the (decompressed) file that each end on a line boundary."""
    if path.endswith(".zst"):
        fh = zstd.open(path, "rb")
    else:
        fh = open(path, "rb")
    with fh:
        if not path.endswith(".zst") and os.fstat(fh.fileno()).st_size <= CHUNK_BYTES:
            data = fh.read()  # most files: one read, no slicing copies
            if data:
                yield data
            return
        tail = b""
        while True:
            block = fh.read(CHUNK_BYTES)
            if not block:
                if tail:
                    yield tail
                return
            block = tail + block
            cut = block.rfind(b"\n")
            if cut < 0:
                tail = block
                continue
            tail = block[cut + 1:]
            yield block[:cut + 1]


def iter_lines(chunk):
    start = 0
    n = len(chunk)
    while start < n:
        end = chunk.find(b"\n", start)
        if end < 0:
            end = n
        if end > start:
            yield start, end
        start = end + 1


def candidate_lines(chunk, low, anchor, others):
    """Lines of chunk whose lowercased bytes contain every prefilter word."""
    pos = low.find(anchor)
    while pos >= 0:
        s = chunk.rfind(b"\n", 0, pos) + 1
        e = chunk.find(b"\n", pos)
        if e < 0:
            e = len(chunk)
        if all(o in low[s:e] for o in others):
            yield s, e
        pos = low.find(anchor, e)


# ------------------------------------------------------------------- the scanner

class Query:
    def __init__(self, terms):
        self.terms = [normalize(t) for t in terms if t.strip()]
        words = {w for t in self.terms for w in t.split()}
        # A word can be checked against raw JSON bytes only if JSON never escapes it.
        self.byte_words = sorted((w.encode() for w in words
                                  if w.isascii() and '"' not in w and "\\" not in w),
                                 key=len, reverse=True)

    def matches(self, text):
        norm = normalize(text)
        return all(t in norm for t in self.terms)


def scan_file(job):
    """Scan one session file. Returns a result dict; never raises."""
    agent, path, mtime, ctx = job
    try:
        return _scan_file(agent, path, mtime, ctx)
    except Exception as exc:  # malformed or unreadable file: skip it, keep going
        return {"error": "{}: {}".format(type(exc).__name__, exc), "path": path}


def _scan_file(agent, path, mtime, ctx):
    query = Query(ctx["terms"]) if ctx.get("terms") is not None else None
    project = (ctx.get("project") or "").lower()
    info = {"agent": agent, "path": path, "mtime": mtime, "id": None, "parent": None,
            "subagent": False, "cwd": None, "surface": None, "titles": {}, "hits": [],
            "match_count": 0}
    parts = Path(path).parts
    if agent == "claude":
        stem = Path(path).name[:-len(".jsonl")]
        if "subagents" in parts:
            i = len(parts) - 1 - parts[::-1].index("subagents")
            parent = parts[i - 1] if i > 0 else ""
            info["subagent"] = True
            info["parent"] = parent if UUID_RE.match(parent) else None
        elif UUID_RE.match(stem):
            info["id"] = stem
    else:
        m = ROLLOUT_RE.match(Path(path).name)
        if m:
            info["id"] = m.group(1)

    want_meta_only = query is None
    first_chunk = True
    for chunk in iter_chunks(path):
        if first_chunk:
            first_chunk = False
            if agent == "claude":
                m = CLAUDE_CWD_RE.search(chunk)
                decoded = loads(b'{"v":"' + m.group(1) + b'"}') if m else None
                if decoded:
                    info["cwd"] = as_str(decoded.get("v"))
                if info["id"] is None and not info["subagent"]:
                    for s, e in iter_lines(chunk):
                        ev = loads(chunk[s:e])
                        sid = as_str(ev.get("sessionId")) if ev else None
                        if sid and UUID_RE.match(sid):
                            info["id"] = sid
                            break
            else:
                nl = chunk.find(b"\n")
                ev = loads(chunk[:nl if nl >= 0 else len(chunk)]) or {}
                payload = ev.get("payload")
                if ev.get("type") == "session_meta" and isinstance(payload, dict):
                    # Use the FIRST session_meta only; payload.session_id names the parent.
                    info["id"] = as_str(payload.get("id")) or info["id"]
                    info["cwd"] = as_str(payload.get("cwd"))
                    source = payload.get("source")
                    info["surface"] = codex_surface(source, as_str(payload.get("originator")))
                    if info["surface"] == "subagent":
                        sub = source.get("subagent")
                        if isinstance(sub, dict) and sub.get("other") == "guardian":
                            return {"skipped": "guardian", "path": path}
                        spawn = sub.get("thread_spawn") if isinstance(sub, dict) else None
                        parent = (as_str(spawn.get("parent_thread_id")) if isinstance(spawn, dict) else None) \
                            or as_str(payload.get("parent_thread_id"))
                        info["subagent"] = True
                        info["parent"] = parent if parent and UUID_RE.match(parent) else None
                elif "type" not in ev and as_str(ev.get("id")):
                    info["id"] = info["id"] or as_str(ev.get("id"))  # legacy header line
                if info["cwd"] is None:
                    for s, e in iter_lines(chunk):
                        line = chunk[s:e]
                        if b"<cwd>" in line:
                            ev2 = loads(line)
                            cwd = codex_cwd_from(ev2) if ev2 else None
                            if cwd:
                                info["cwd"] = cwd
                                break
            if project and project not in (info["cwd"] or "").lower():
                return {"skipped": "project", "path": path}
        if agent == "claude":
            collect_claude_titles(chunk, info["titles"])
        if want_meta_only:
            continue
        scan_chunk(agent, chunk, query, info)

    if want_meta_only or info["match_count"]:
        if not info["titles"].get("custom") and not info["titles"].get("ai"):
            info["titles"]["first"] = first_prompt(agent, path)
    return info


def collect_claude_titles(chunk, titles):
    """custom-title (latest wins) > ai-title (first wins) > agent-name; see ClaudeSessionParser.swift."""
    # A bare "custom-title" (unescaped quotes) can only be JSON structure, never text
    # inside a string, so a plain byte search finds the records cheaply.
    for name, key, field, latest in (("custom-title", "custom", "customTitle", True),
                                     ("ai-title", "ai", "aiTitle", False),
                                     ("agent-name", "agent", "agentName", False)):
        if titles.get(key) and not latest:
            continue
        needle = ('"' + name + '"').encode()
        pos = chunk.rfind(needle) if latest else chunk.find(needle)
        for _ in range(20):
            if pos < 0:
                break
            s = chunk.rfind(b"\n", 0, pos) + 1
            e = chunk.find(b"\n", pos)
            e = len(chunk) if e < 0 else e
            ev = loads(chunk[s:e])
            value = as_str(ev.get(field)) if ev and ev.get("type") == name else None
            if value:
                titles[key] = value
                break
            pos = chunk.rfind(needle, 0, s) if latest else chunk.find(needle, e)


def scan_chunk(agent, chunk, query, info):
    to_message = claude_message if agent == "claude" else codex_message
    if query.byte_words:
        low = chunk.lower()
        lines = candidate_lines(chunk, low, query.byte_words[0], query.byte_words[1:])
    else:
        lines = iter_lines(chunk)
    for s, e in lines:
        line = chunk[s:e]
        if line.startswith(SKIP_LINE_PREFIXES):
            continue
        ev = loads(line)
        if not ev:
            continue
        msg = to_message(ev)
        if not msg or not query.matches(msg[1]):
            continue
        info["match_count"] += 1
        if len(info["hits"]) < MAX_SNIPPETS_PER_SESSION:
            info["hits"].append({"role": msg[0], "timestamp": msg[2],
                                 "snippet": snippet(msg[1], query.terms),
                                 "subagent": info["subagent"]})


def first_prompt(agent, path):
    """The first message a person typed, for sessions without a stored title."""
    marker = USER_MARKER_RE[agent]
    to_message = claude_message if agent == "claude" else codex_message
    tries = 0
    for chunk in iter_chunks(path):
        found = marker.search(chunk)
        while found and tries < FIRST_PROMPT_MAX_TRIES:
            pos = found.start()
            s = chunk.rfind(b"\n", 0, pos) + 1
            e = chunk.find(b"\n", pos)
            e = len(chunk) if e < 0 else e
            if e - s <= FIRST_PROMPT_MAX_LINE:
                tries += 1
                ev = loads(chunk[s:e])
                msg = to_message(ev) if ev else None
                if msg and msg[0] == "user":
                    return " ".join(msg[1].split())[:100]
            found = marker.search(chunk, e)
        if tries >= FIRST_PROMPT_MAX_TRIES:
            break
    return None


def snippet(text, terms):
    flat = " ".join(safe(text).split())
    low = flat.lower()
    found = [low.find(t) for t in terms if t in low]
    pos = min(found) if found else 0
    start = max(0, pos - SNIPPET_CHARS // 3)
    out = flat[start:start + SNIPPET_CHARS]
    return ("…" if start else "") + out + ("…" if start + SNIPPET_CHARS < len(flat) else "")


# ------------------------------------------------------------------ file finding

def claude_root():
    base = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(base).expanduser() / "projects" if base else Path.home() / ".claude" / "projects"


def codex_home():
    base = os.environ.get("CODEX_HOME")
    return Path(base).expanduser() if base else Path.home() / ".codex"


def list_files(agent, stats, cutoff=None):
    """Session files per agent: (agent, path, mtime). Plain Codex rollouts win over .zst."""
    out = []
    if agent in ("claude", "all") and claude_root().is_dir():
        for p in claude_root().rglob("*.jsonl"):
            try:
                out.append(("claude", str(p), p.stat().st_mtime))
            except OSError:
                pass
    if agent in ("codex", "all"):
        root = codex_home() / "sessions"
        plain, cold = {}, {}
        if root.is_dir():
            for p in root.rglob("rollout-*.jsonl*"):
                name = p.name
                if not ROLLOUT_RE.match(name):
                    continue
                try:
                    mt = p.stat().st_mtime
                except OSError:
                    continue
                if name.endswith(".zst"):
                    cold[str(p)[:-4]] = (str(p), mt)
                else:
                    plain[str(p)] = (str(p), mt)
        for key, (p, mt) in cold.items():
            if key in plain:
                continue
            if zstd is None:
                if not cutoff or mt >= cutoff:
                    stats["cold_unreadable"] += 1
                continue
            if not cutoff or mt >= cutoff:
                stats["cold"] += 1
            out.append(("codex", p, mt))
        out.extend(("codex", p, mt) for p, mt in plain.values())
    return out


def claude_project_root(path, cwd):
    """sessions-index.json originalPath beats the recorded cwd (ClaudeSessionIDHelper.swift)."""
    parts = Path(path).parts
    if "subagents" in parts:
        i = len(parts) - 1 - parts[::-1].index("subagents")
        project_dir = Path(*parts[:i - 1])
    else:
        project_dir = Path(path).parent
    try:
        with open(project_dir / "sessions-index.json", "rb") as fh:
            data = json.load(fh)
        original = as_str(data.get("originalPath")) if isinstance(data, dict) else None
        if original:
            return original
    except (OSError, ValueError):
        pass
    return cwd


def codex_titles(stats):
    """thread_name from ~/.codex/session_index.jsonl (last entry per id wins)."""
    names = {}
    try:
        with open(codex_home() / "session_index.jsonl", "rb") as fh:
            for line in fh:
                ev = loads(line)
                if ev and as_str(ev.get("id")) and as_str(ev.get("thread_name")):
                    names[ev["id"]] = ev["thread_name"]
    except OSError:
        pass
    return names


# ------------------------------------------------------------------- resume text

def resume_command(agent, sid, cwd, surface):
    """(command or None, note). Only well-formed ids and absolute folders are emitted."""
    if not sid or not UUID_RE.match(sid):
        return None, "no resumable session id recorded"
    if agent == "codex" and surface == "vscode":
        return None, "Codex VS Code sessions cannot be resumed in Codex CLI"
    ok_cwd = isinstance(cwd, str) and cwd.startswith("/") and not CONTROL_RE.search(cwd)
    note = ""
    if ok_cwd and not os.path.isdir(cwd):
        note = "project folder no longer exists"
    if agent == "claude":
        if not ok_cwd:
            return None, "no absolute project folder recorded"
        return "cd {} && claude --resume {}".format(shlex.quote(cwd), sid), note
    if ok_cwd:
        return "cd {} && codex resume {}".format(shlex.quote(cwd), sid), note
    return "codex resume " + sid, note


# ------------------------------------------------------------------- the search

def run_jobs(jobs, workers):
    if workers > 1 and len(jobs) > 8:
        try:
            from concurrent.futures import ProcessPoolExecutor
            jobs = sorted(jobs, key=lambda j: _size(j[1]), reverse=True)
            with ProcessPoolExecutor(max_workers=workers) as pool:
                return list(pool.map(scan_file, jobs, chunksize=1))
        except Exception:  # no process support here (sandbox, frozen app): go serial
            pass
    return [scan_file(j) for j in jobs]


def _size(path):
    try:
        return os.path.getsize(path)
    except OSError:
        return 0


def search(args, stats):
    cutoff = time.time() - args.days * 86400 if args.days else None
    files = list_files(args.agent, stats, cutoff)
    stats["files"] = len(files)
    ctx = {"terms": args.query, "project": args.project}
    jobs = [(a, p, mt, ctx) for a, p, mt in files if not cutoff or mt >= cutoff]
    stats["scanned"] = len(jobs)
    workers = args.jobs or min(8, os.cpu_count() or 1)
    raw = run_jobs(jobs, workers)
    by_path = {p: (a, mt) for a, p, mt in files}
    names = codex_titles(stats)

    merged = {}
    for r in raw:
        if "error" in r:
            stats["errors"] += 1
            continue
        if "skipped" in r:
            stats["skipped_" + r["skipped"]] = stats.get("skipped_" + r["skipped"], 0) + 1
            continue
        if not r["match_count"]:
            continue
        # A subagent transcript is not resumable on its own: its hits belong to the
        # parent session (ClaudeSessionIDHelper.swift / Codex thread_spawn parent).
        child = r["subagent"] and (r["agent"] == "claude" or r["parent"])
        sid = r["parent"] if child else r["id"]
        key = (r["agent"], sid or r["path"])
        m = merged.setdefault(key, {"agent": r["agent"], "id": sid, "main": None, "subs": [],
                                    "match_count": 0, "subagent_matches": 0, "hits": [], "mtime": 0})
        m["match_count"] += r["match_count"]
        m["mtime"] = max(m["mtime"], r["mtime"])
        if child:
            m["subagent_matches"] += r["match_count"]
            m["subs"].append(r)
        else:
            m["main"] = r
        # Main-session hits first, then subagent hits.
        m["hits"] = sorted(m["hits"] + r["hits"], key=lambda h: h["subagent"])[:MAX_SNIPPETS_PER_SESSION]

    results = []
    for (agent, _), m in merged.items():
        main = m["main"]
        if main is None and m["id"]:
            main = load_parent(agent, m["id"], m["subs"][0]["path"], files, args.project)
        src = main or m["subs"][0]
        surface = src.get("surface")
        cwd = src.get("cwd")
        if agent == "claude":
            cwd = claude_project_root(src["path"], cwd)
        titles = src.get("titles") or {}
        title = (titles.get("custom") or titles.get("ai") or names.get(m["id"] or "")
                 or titles.get("agent") or titles.get("first") or "")
        if main is None or main.get("subagent"):
            title = "[subagent] " + title
        if main is None:
            command, note = None, "only found in a subagent transcript whose parent session is missing"
        else:
            command, note = resume_command(agent, m["id"], cwd, surface)
        results.append({
            "agent": agent,
            "id": m["id"],
            "title": " ".join(safe(title).split())[:120] or "(untitled)",
            "cwd": strip_controls(cwd) if cwd else None,
            "modified": time.strftime("%Y-%m-%d %H:%M", time.localtime(m["mtime"])),
            "match_count": m["match_count"],
            "subagent_matches": m["subagent_matches"],
            "matches": m["hits"],
            "resume": command,
            "resume_note": note or None,
            "path": strip_controls((main or src)["path"]),
            "_mtime": m["mtime"],
        })
    # Ranking: a session that mentions the words more than once is more likely the
    # place where the topic was worked on than one passing mention, so those come
    # first; inside each group the most recently modified session wins.
    results.sort(key=lambda r: (r["match_count"] > 1, r["_mtime"]), reverse=True)
    for r in results:
        r.pop("_mtime")
    return results[:args.limit]


def load_parent(agent, sid, sub_path, files, project):
    """Metadata of the parent transcript for hits that were only in subagents."""
    if agent == "claude":
        parts = Path(sub_path).parts
        i = len(parts) - 1 - parts[::-1].index("subagents")
        candidate = str(Path(*parts[:i - 1]) / (sid + ".jsonl"))
        paths = [candidate] if os.path.exists(candidate) else []
    else:
        paths = [p for a, p, _ in files if a == "codex" and sid in Path(p).name]
    for p in paths:
        r = scan_file((agent, p, os.path.getmtime(p), {"terms": None, "project": None}))
        if "error" not in r and "skipped" not in r:
            return r
    return None


# --------------------------------------------------------------------- --show

def find_session_file(sid, stats):
    for agent, path, _ in list_files("all", stats):
        name = Path(path).name
        if agent == "claude" and "subagents" not in Path(path).parts and name == sid + ".jsonl":
            return agent, path
        if agent == "codex" and sid in name:
            return agent, path
    return None, None


def show(args, stats):
    agent, path = find_session_file(args.show, stats)
    if not path:
        print("No session file found for id " + strip_controls(args.show), file=sys.stderr)
        return 1
    query = Query(args.query) if args.query else None
    to_message = claude_message if agent == "claude" else codex_message
    messages = []
    for chunk in iter_chunks(path):
        for s, e in iter_lines(chunk):
            line = chunk[s:e]
            if line.startswith(SKIP_LINE_PREFIXES):
                continue
            ev = loads(line)
            msg = to_message(ev) if ev else None
            if msg:
                messages.append(msg)
    if query:
        hits = [i for i, m in enumerate(messages) if query.matches(m[1])]
        keep = sorted({j for i in hits for j in range(i - args.around, i + args.around + 1)
                       if 0 <= j < len(messages)})
    else:
        hits = []
        keep = sorted(set(range(min(5, len(messages)))) | set(range(max(0, len(messages) - 10), len(messages))))
    print("session: {}  ({} messages{})".format(
        strip_controls(path), len(messages), ", {} matching".format(len(hits)) if query else ""))
    prev = -1
    for i in keep:
        if prev >= 0 and i != prev + 1:
            print("   …")
        role, text, ts = messages[i]
        body = safe(text).strip()
        if len(body) > SHOW_MESSAGE_CHARS:
            body = body[:SHOW_MESSAGE_CHARS] + " …[truncated]"
        mark = "*" if i in hits else " "
        print("\n{}[{}] {} {}".format(mark, i, role, ts or ""))
        print(body)
        prev = i
    return 0


# ----------------------------------------------------------------------- output

def print_text(results, terms):
    if not results:
        print("No sessions matched: " + " ".join(terms))
        return
    script = os.path.abspath(__file__)
    for i, m in enumerate(results, 1):
        print("{}. [{}] {} · {}".format(i, m["agent"], m["modified"], m["title"]))
        if m.get("cwd"):
            print("   project: " + m["cwd"])
        extra = " ({} in subagents)".format(m["subagent_matches"]) if m["subagent_matches"] else ""
        print("   matches: {}{}".format(m["match_count"], extra))
        for h in m["matches"]:
            print("   - {}{}: {}".format(h["role"], " (subagent)" if h["subagent"] else "", h["snippet"]))
        # Reading the old session is the usual next step; resuming it is rarer.
        if m["id"] and UUID_RE.match(m["id"]):
            print("   show:    python3 {} --show {} {}".format(
                shlex.quote(script), m["id"], " ".join(shlex.quote(t) for t in terms)))
        if m["resume"]:
            print("   resume:  " + m["resume"])
        if m["resume_note"]:
            print("   note:    " + m["resume_note"])
        print("   file:    " + m["path"])
        print()


def report(stats, elapsed):
    bits = ["searched {} of {} session files in {:.1f}s".format(stats["scanned"], stats["files"], elapsed)]
    if stats.get("cold"):
        bits.append("{} cold Codex rollouts decompressed".format(stats["cold"]))
    if stats.get("cold_unreadable"):
        bits.append("{} cold Codex rollouts (.jsonl.zst) skipped: needs Python 3.14+".format(stats["cold_unreadable"]))
    if stats.get("skipped_guardian"):
        bits.append("{} Codex approval-reviewer rollouts skipped".format(stats["skipped_guardian"]))
    if stats.get("errors"):
        bits.append("{} unreadable files skipped".format(stats["errors"]))
    print("recall: " + "; ".join(bits), file=sys.stderr)


def positive_int(text):
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be >= 1")
    return value


def non_negative_int(text):
    value = int(text)
    if value < 0:
        raise argparse.ArgumentTypeError("must be >= 0")
    return value


def main(argv=None):
    ap = argparse.ArgumentParser(description="Search local Claude Code and Codex CLI sessions (read-only).")
    ap.add_argument("query", nargs="*", help="words that must all appear in one message")
    ap.add_argument("--agent", choices=("claude", "codex", "all"), default="all")
    ap.add_argument("--days", type=non_negative_int, default=90,
                    help="only files modified in the last N days (0 = all history)")
    ap.add_argument("--project", help="only sessions whose working directory contains this text (substring)")
    ap.add_argument("--limit", type=positive_int, default=10)
    ap.add_argument("--json", action="store_true", help="print JSON instead of text")
    ap.add_argument("--show", metavar="SESSION_ID", help="print the messages of one session (near the query words, if given)")
    ap.add_argument("--around", type=non_negative_int, default=2, help="with --show: messages of context around each match")
    ap.add_argument("--jobs", type=non_negative_int, default=0, help="worker processes (default: up to 8; 1 = no subprocesses)")
    args = ap.parse_args(argv)
    args.query = [q for q in args.query if q.strip()]
    stats = {"files": 0, "scanned": 0, "cold": 0, "cold_unreadable": 0, "errors": 0}

    if args.show:
        return show(args, stats)
    if not args.query:
        ap.error("give at least one search word")

    started = time.time()
    results = search(args, stats)
    if args.json:
        json.dump(results, sys.stdout, indent=2, ensure_ascii=False)
        print()
    else:
        print_text(results, args.query)
    report(stats, time.time() - started)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Search local Claude Code and Codex CLI session logs, read matches back
(--show), and print resume commands.

Read-only and offline: it opens session files under the home directory, never
writes, and makes no network calls. Standard library only. Cold Codex rollouts
(.jsonl.zst) need Python 3.14+ (compression.zstd); otherwise they are counted
and skipped. Only typed prompts and agent replies are searched, and every query
word must appear (case-insensitive) in one message.

  recall.py WORDS... [--agent claude|codex|all] [--days N] [--project TEXT] [--limit N] [--json]
  recall.py --show SESSION_ID [WORDS...] [--around N]
"""
import argparse, json, os, re, shlex, sys, time
from pathlib import Path

try:  # Python 3.14+
    from compression import zstd
except ImportError:
    zstd = None

SNIPPET, SNIPPETS, SHOW_CHARS, SHOW_HITS = 220, 3, 1500, 8
CHUNK, HEAD = 8 << 20, 256 << 10
UUID = r"[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}"
UUID_RE = re.compile("^%s$" % UUID)
ROLLOUT_RE = re.compile(r"^rollout-(\d{4}-\d\d-\d\dT\d\d-\d\d-\d\d)-(%s)\.jsonl(?:\.zst)?$" % UUID)
CODEX_CWD_RE = re.compile(r"<cwd>\s*(.*?)\s*</cwd>", re.S)
CLAUDE_CWD_RE = re.compile(rb'"cwd"\s*:\s*"((?:[^"\\]|\\.)*)"')
USER_RE = {"claude": re.compile(rb'"type"\s*:\s*"user"'), "codex": re.compile(rb'"role"\s*:\s*"user"')}
SKIP_LINES = (b'{"type":"api-request',)  # large copies of API requests

# Text that CLIs, IDEs and harnesses wrap into the user turn: <tag ...>…</tag>, removed anywhere.
WRAPPERS = (
    "system-reminder environment_context user_instructions permissions skills_instructions "
    "apps_instructions plugins_instructions recommended_plugins collaboration_mode app-context "
    "INSTRUCTIONS task-notification local-command-caveat local-command-stdout local-command-stderr "
    "bash-stdout bash-stderr turn_aborted user_shell_command guardian_context_omission "
    "artifact-content-auth subagent_notification side-sessions-event codex_internal_context skill "
    "user_action ide_opened_file ide_selection ide_diagnostics scheduled-task cross-session-message "
    "fork-boilerplate heartbeat goal_context in-app-browser-context codex_delegation "
    "user-prompt-submit-hook").split() + [r"external_codex_apps_[\w-]+"]
_TAGS = "|".join(t if "[" in t else re.escape(t) for t in WRAPPERS)
WRAP_RE = re.compile(r"<(%s)(?:\s[^>]*)?>.*?</\1\s*>" % _TAGS, re.S)
OPEN_RE = re.compile(r"<(?:%s)(?:\s[^>]*)?>" % _TAGS)
IMAGE_RE = re.compile(r"</?image\b[^>]*>")
NOISE = ("Caveat: The messages below were generated", "Base directory for this skill:",
         "This session is being continued from a previous conversation", "[Request interrupted by user",
         "Stop hook feedback:", "Another Claude session", "[Image: ")

# Best-effort masking of secrets in everything printed.
_KEY = (r"password|passwd|passphrase|pwd|pass|secret(?:[_-]?key)?|private[_-]?key|api[_-]?key|access[_-]?key"
        r"|auth[_-]?token|token|session[_-]?key|credentials?")
_VAL = r"(\"[^\"\n]*\"|'[^'\n]*'|[^\s\"',;]{4,})"
REDACTIONS = [(re.compile(rx), repl) for rx, repl in (
    (r"(?s)-----BEGIN [A-Z0-9 ]+-----.*?(?:-----END [A-Z0-9 ]+-----|\Z)", "[redacted PEM block]"),
    (r"\b(?:sk-(?:ant-|proj-)?[\w-]{16,}|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{20,}"
     r"|github_pat_\w{20,}|glpat-[\w-]{20,}|npm_[A-Za-z0-9]{30,}|hf_[A-Za-z0-9]{30,}|AIza[\w-]{30,}"
     r"|(?:AKIA|ASIA)[A-Z0-9]{16}|xox[abposr]-[A-Za-z0-9-]{10,}|eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]+)", "[redacted]"),
    (r"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{12,}", r"\1 [redacted]"),
    (r"(?i)(authorization[\"']?\s*[:=]\s*[\"']?(?:token\s+)?)[^\s\"',;]{8,}", r"\1[redacted]"),
    (r"(?i)\b([a-z][a-z0-9+.-]{0,30}://[^\s:/@\"']{1,256}:)[^\s/@\"']{1,256}@", r"\1[redacted]@"),
    (r"(?i)((?:^|\s)(?:-u|--user)[=\s]+[^\s:\"']+:)\S+", r"\1[redacted]"),
    (r"(?i)((?:^|\s)--(?:password|passwd|pass|token|secret|api-key)[=\s]+)" + _VAL, r"\1[redacted]"),
    (r"(?i)(?<![A-Za-z0-9])([\w-]{0,40}?(?:%s)[\"']?\s*[:=]\s*)%s" % (_KEY, _VAL), r"\1[redacted]"),
)]
ANSI_RE = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])")
# Control, bidi, zero-width, line-separator, BOM, soft-hyphen, lone-surrogate and tag characters.
CONTROL_RE = re.compile("[\x00-\x08\x0b-\x1f\x7f-\x9f\xad\u200b-\u200f\u2028-\u202e\u2060-\u2064"
                        "\u2066-\u2069\ufeff\ud800-\udfff\U000e0000-\U000e007f]")


def redact(text):
    for rx, repl in REDACTIONS:
        text = rx.sub(repl, text)
    return text


def strip_controls(text):
    return CONTROL_RE.sub("", ANSI_RE.sub("", text or ""))


def safe(text):
    return redact(strip_controls(text))


def one_line(text):
    return " ".join(strip_controls(text).split("\n")).replace("\t", " ")


def normalize(text):
    return " ".join(text.split()).lower()


def as_str(value):
    return value if isinstance(value, str) and value else None


def loads(line):
    try:
        obj = json.loads(line)
    except (ValueError, UnicodeDecodeError, RecursionError):
        return None
    return obj if isinstance(obj, dict) else None


def clean_block(text):
    """The part of one content block a person typed, or "" if it is harness text."""
    s = text.lstrip()
    if s.startswith("<command-"):  # slash command: keep "/name args"
        name = re.search(r"<command-name>(.*?)</command-name>", s, re.S)
        args = re.search(r"<command-args>(.*?)</command-args>", s, re.S)
        args = args.group(1).strip() if args else ""
        return ((name.group(1).strip() + " ") if name and args else "") + args
    s = IMAGE_RE.sub("", WRAP_RE.sub("", s)).strip()
    if s.startswith("# AGENTS.md instructions"):  # its <INSTRUCTIONS> block is already gone
        s = s.partition("\n")[2].strip()
    return "" if OPEN_RE.match(s) or s.startswith(NOISE) else s


def block_texts(content, kinds):
    if isinstance(content, str):
        return [content]
    return [b["text"] for b in content if isinstance(b, dict) and b.get("type") in kinds
            and isinstance(b.get("text"), str)] if isinstance(content, list) else []


def _message(role, content, ts, kinds):
    text = "\n".join(p for p in map(clean_block, block_texts(content, kinds)) if p)
    return (role, text, as_str(ts)) if text else None


def claude_message(ev):
    role, msg = ev.get("type"), ev.get("message")
    if role not in ("user", "assistant") or ev.get("isMeta") or ev.get("isCompactSummary") \
            or not isinstance(msg, dict):
        return None
    return _message(role, msg.get("content"), ev.get("timestamp"), ("text",))


def codex_message(ev):
    item = ev.get("payload")
    if not (ev.get("type") == "response_item" and isinstance(item, dict)):
        item = ev if ev.get("type") == "message" and "payload" not in ev else {}  # legacy records
    if item.get("type") != "message" or item.get("role") not in ("user", "assistant"):
        return None
    return _message(item["role"], item.get("content"), ev.get("timestamp"),
                    ("input_text", "output_text", "text"))


def codex_surface(source, originator):
    """Mirror of AgentSessions' classifyCodexSurface (SessionIndexer.swift)."""
    if isinstance(source, dict) and "subagent" in source:
        return "subagent"
    o, s = (originator or "").lower(), source.lower() if isinstance(source, str) else ""
    if s in ("cli", "exec"):
        return "cli"
    if "desktop" in o or "app" in o:
        return "desktop"
    if o == "codex_vscode" or (o not in ("codex_cli_rs", "codex-tui") and s == "vscode"):
        return "vscode"
    return "cli" if o in ("codex_cli_rs", "codex-tui") else "other"


def codex_meta(ev):
    """Fields of a first-line session_meta record, "guardian" for approval reviewers, or None."""
    p = ev.get("payload") if ev else None
    if not (ev and ev.get("type") == "session_meta" and isinstance(p, dict)):
        return None
    src = p.get("source")
    sub = src.get("subagent") if isinstance(src, dict) else None
    if isinstance(sub, dict) and sub.get("other") == "guardian":
        return "guardian"
    out = {"id": as_str(p.get("id")), "cwd": as_str(p.get("cwd")),
           "surface": codex_surface(src, as_str(p.get("originator")))}
    if out["surface"] == "subagent":  # payload.session_id names the parent too; never use it as the id
        spawn = sub.get("thread_spawn") if isinstance(sub, dict) else None
        parent = (as_str(spawn.get("parent_thread_id")) if isinstance(spawn, dict) else None) \
            or as_str(p.get("parent_thread_id"))
        out.update(subagent=True, parent=parent if parent and UUID_RE.match(parent) else None)
    return out


def claude_parent(parts):
    """<project>/<parent-id>/subagents/[workflows/wf_x/]agent-*.jsonl -> parent id."""
    i = len(parts) - 1 - parts[::-1].index("subagents")
    return parts[i - 1] if i > 0 and UUID_RE.match(parts[i - 1]) else None


def open_log(path):
    return zstd.open(path, "rb") if path.endswith(".zst") else open(path, "rb")


def first_line(path):
    try:
        with open_log(path) as fh:
            return loads(fh.readline(4 << 20))
    except Exception:
        return None


def iter_chunks(path, first=CHUNK):
    """Slices of the (decompressed) file that each end on a line boundary."""
    with open_log(path) as fh:
        tail, size = b"", first
        while True:
            block = fh.read(size)
            size = CHUNK
            if not block:
                if tail:
                    yield tail
                return
            block = tail + block
            cut = block.rfind(b"\n")
            tail, block = (block, b"") if cut < 0 else (block[cut + 1:], block[:cut + 1])
            if block:
                yield block


def iter_lines(chunk):
    start, n = 0, len(chunk)
    while start < n:
        end = chunk.find(b"\n", start)
        end = n if end < 0 else end
        if end > start:
            yield start, end
        start = end + 1


def line_at(chunk, pos):
    s = chunk.rfind(b"\n", 0, pos) + 1
    e = chunk.find(b"\n", pos)
    return s, len(chunk) if e < 0 else e


def candidate_lines(chunk, low, anchor, others):
    """Lines whose lowercased bytes contain every prefilter word."""
    pos = low.find(anchor)
    while pos >= 0:
        s, e = line_at(chunk, pos)
        if all(o in low[s:e] for o in others):
            yield s, e
        pos = low.find(anchor, e)


class Query:
    def __init__(self, terms):
        self.terms = [normalize(t) for t in terms if t.strip()]
        words = {w for t in self.terms for w in t.split()}
        # Only words that JSON never escapes can be checked against the raw bytes.
        self.byte_words = sorted((w.encode() for w in words if w.isascii() and '"' not in w and "\\" not in w),
                                 key=len, reverse=True)

    def matches(self, text):
        norm = normalize(text)
        return all(t in norm for t in self.terms)


def scan_file(job):
    agent, path, mtime, ctx = job
    try:
        return _scan_file(agent, path, mtime, ctx)
    except Exception as exc:  # unreadable or malformed file: skip it, keep going
        return {"error": "{}: {}".format(type(exc).__name__, exc), "path": path}


def _scan_file(agent, path, mtime, ctx):
    query = Query(ctx["terms"]) if ctx.get("terms") else None
    project = (ctx.get("project") or "").lower()
    info = {"agent": agent, "path": path, "mtime": mtime, "id": None, "parent": None, "subagent": False,
            "cwd": None, "surface": None, "titles": {}, "hits": [], "match_count": 0}
    name, parts = Path(path).name, Path(path).parts
    if agent == "codex":
        info["id"] = ROLLOUT_RE.match(name).group(2)
    elif "subagents" in parts:
        info.update(subagent=True, parent=claude_parent(parts))
    elif UUID_RE.match(name[:-6]):
        info["id"] = name[:-6]
    first = True
    for chunk in iter_chunks(path, HEAD if project else CHUNK):
        if first and agent == "codex":
            ev = loads(chunk[:chunk.find(b"\n") % (len(chunk) + 1)])
            meta = codex_meta(ev)
            if meta == "guardian":
                return {"skipped": "guardian", "path": path}
            if meta:
                info.update({k: v for k, v in meta.items() if v})
            elif ev and "type" not in ev and as_str(ev.get("id")):
                info["id"] = ev["id"]  # legacy header line
        elif first and info["id"] is None and not info["subagent"]:
            for s, e in iter_lines(chunk):
                ev = loads(chunk[s:e])
                if ev and as_str(ev.get("sessionId")) and UUID_RE.match(ev["sessionId"]):
                    info["id"] = ev["sessionId"]
                    break
        first = False
        if info["cwd"] is None:
            info["cwd"] = find_cwd(agent, chunk)
            if project and info["cwd"] is not None and project not in info["cwd"].lower():
                return {"skipped": "project", "path": path}
        if agent == "claude":
            collect_claude_titles(chunk, info["titles"])
        if query:
            scan_chunk(agent, chunk, query, info)
        elif agent == "codex" and info["cwd"] is not None:
            break  # metadata only: a Codex rollout has no later title records
    if project and project not in (info["cwd"] or "").lower():
        return {"skipped": "project", "path": path}
    return info


def find_cwd(agent, chunk):
    if agent == "claude":
        m = CLAUDE_CWD_RE.search(chunk)
        decoded = loads(b'{"v":"' + m.group(1) + b'"}') if m else None
        return as_str(decoded.get("v")) if decoded else None
    pos = chunk.find(b"<cwd>")  # legacy rollouts keep the folder in <environment_context>
    while pos >= 0:
        s, e = line_at(chunk, pos)
        ev = loads(chunk[s:e]) or {}
        item = ev.get("payload") if isinstance(ev.get("payload"), dict) else ev
        for t in block_texts(item.get("content"), ("input_text", "text")):
            m = CODEX_CWD_RE.search(t)
            if m and m.group(1):
                return m.group(1)
        pos = chunk.find(b"<cwd>", e)
    return None


def collect_claude_titles(chunk, titles):
    """custom-title (latest wins) > ai-title (first wins) > agent-name; see ClaudeSessionParser.swift."""
    # A bare "custom-title" (unescaped quotes) can only be JSON structure, so a byte search finds it.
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
            s, e = line_at(chunk, pos)
            ev = loads(chunk[s:e])
            value = as_str(ev.get(field)) if ev and ev.get("type") == name else None
            if value:
                titles[key] = value
                break
            pos = chunk.rfind(needle, 0, s) if latest else chunk.find(needle, e)


def scan_chunk(agent, chunk, query, info):
    to_message = claude_message if agent == "claude" else codex_message
    lines = candidate_lines(chunk, chunk.lower(), query.byte_words[0], query.byte_words[1:]) \
        if query.byte_words else iter_lines(chunk)
    for s, e in lines:
        line = chunk[s:e]
        ev = None if line.startswith(SKIP_LINES) else loads(line)
        msg = to_message(ev) if ev else None
        if not msg or not query.matches(msg[1]):
            continue
        info["match_count"] += 1
        if len(info["hits"]) < SNIPPETS:
            info["hits"].append({"role": msg[0], "timestamp": msg[2], "snippet": snippet(msg[1], query.terms),
                                 "subagent": info["subagent"]})


def first_prompt(agent, path):
    """The first message a person typed, for sessions without a stored title."""
    to_message, tries = claude_message if agent == "claude" else codex_message, 0
    try:
        for chunk in iter_chunks(path):
            found = USER_RE[agent].search(chunk)
            while found and tries < 200:
                s, e = line_at(chunk, found.start())
                if e - s <= 2 << 20:  # don't parse huge tool-result lines
                    tries += 1
                    ev = loads(chunk[s:e])
                    msg = to_message(ev) if ev else None
                    if msg and msg[0] == "user":
                        return msg[1][:2000]
                found = USER_RE[agent].search(chunk, e)
            if tries >= 200:
                break
    except Exception:
        pass
    return None


def snippet(text, terms):
    flat = " ".join(safe(text).split())
    low = flat.lower()
    found = [low.find(t) for t in terms if t in low]
    start = max(0, (min(found) if found else 0) - SNIPPET // 3)
    return ("…" if start else "") + flat[start:start + SNIPPET] + ("…" if start + SNIPPET < len(flat) else "")


def claude_root():
    base = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(base).expanduser() / "projects" if base else Path.home() / ".claude" / "projects"


def codex_home():
    base = os.environ.get("CODEX_HOME")
    return Path(base).expanduser() if base else Path.home() / ".codex"


def list_files(agent, stats, cutoff=None):
    """(agent, path, mtime) per session file. A plain Codex rollout wins over its .zst copy."""
    out = []
    if agent in ("claude", "all") and claude_root().is_dir():
        for p in claude_root().rglob("*.jsonl"):
            try:
                out.append(("claude", str(p), p.stat().st_mtime))
            except OSError:
                pass
    if agent in ("codex", "all"):
        plain, cold = {}, {}
        for root in (codex_home() / "sessions", codex_home() / "archived_sessions"):
            for p in root.rglob("rollout-*.jsonl*") if root.is_dir() else ():
                try:
                    if ROLLOUT_RE.match(p.name):
                        (cold if p.name.endswith(".zst") else plain)[str(p).rsplit(".zst", 1)[0]] = \
                            (str(p), p.stat().st_mtime)
                except OSError:
                    pass
        for key, (p, mt) in cold.items():
            if key in plain:
                continue
            recent = not cutoff or mt >= cutoff
            if zstd is None:
                stats["cold_unreadable"] += recent
                continue
            stats["cold"] += recent
            out.append(("codex", p, mt))
        out.extend(("codex", p, mt) for p, mt in plain.values())
    return out


def claude_project_root(path, cwd):
    """sessions-index.json originalPath beats the recorded cwd (ClaudeSessionIDHelper.swift)."""
    parts = Path(path).parts
    folder = Path(*parts[:len(parts) - 2 - parts[::-1].index("subagents")]) if "subagents" in parts \
        else Path(path).parent
    try:
        with open(folder / "sessions-index.json", "rb") as fh:
            data = json.load(fh)
        return (as_str(data.get("originalPath")) if isinstance(data, dict) else None) or cwd
    except (OSError, ValueError):
        return cwd


def codex_titles():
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


def resume_command(agent, sid, cwd, surface, path):
    """(command or None, note). Only well-formed ids and clean absolute folders are emitted."""
    if not sid or not UUID_RE.match(sid):
        return None, "no resumable session id recorded"
    if agent == "codex" and surface == "vscode":
        return None, "Codex VS Code sessions cannot be resumed in Codex CLI"
    ok = isinstance(cwd, str) and cwd.startswith("/") and not re.search(r"[\x00-\x1f\x7f]", cwd) \
        and not CONTROL_RE.search(cwd)
    note = "project folder no longer exists" if ok and not os.path.isdir(cwd) else ""
    if agent == "codex" and "archived_sessions" in Path(path).parts:
        note = "archived in Codex; unarchive it there if resume cannot find it"
    if agent == "claude" and not ok:
        return None, "no absolute project folder recorded"
    tool = "claude --resume " if agent == "claude" else "codex resume "
    return ("cd {} && ".format(shlex.quote(cwd)) if ok else "") + tool + sid, note


def run_jobs(jobs, workers):
    main_file = getattr(sys.modules.get("__main__"), "__file__", None)
    # Worker processes re-import the main script, so they need it as a real file (not stdin).
    if workers > 1 and len(jobs) > 8 and main_file and os.path.isfile(main_file):
        try:
            from concurrent.futures import ProcessPoolExecutor
            jobs = sorted(jobs, key=lambda j: _size(j[1]), reverse=True)
            with ProcessPoolExecutor(max_workers=workers) as pool:
                return list(pool.map(scan_file, jobs, chunksize=1))
        except Exception:  # no process support here: go serial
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
    ctx = {"terms": args.query, "project": args.project}
    jobs = [(a, p, mt, ctx) for a, p, mt in files if not cutoff or mt >= cutoff]
    stats.update(files=len(files), scanned=len(jobs))
    raw = run_jobs(jobs, args.jobs or min(8, os.cpu_count() or 1))

    merged = {}
    for r in raw:
        if "error" in r or "skipped" in r:
            key = "errors" if "error" in r else "skipped_" + r["skipped"]
            stats[key] = stats.get(key, 0) + 1
            continue
        if not r["match_count"]:
            continue
        # A subagent transcript is not resumable on its own: its hits belong to the parent session.
        child = r["subagent"] and (r["agent"] == "claude" or r["parent"])
        sid = r["parent"] if child else r["id"]
        m = merged.setdefault((r["agent"], sid or r["path"]), {
            "agent": r["agent"], "id": sid, "main": None, "subs": [], "match_count": 0,
            "subagent_matches": 0, "hits": [], "mtime": 0})
        m["match_count"] += r["match_count"]
        m["mtime"] = max(m["mtime"], r["mtime"])
        if child:
            m["subagent_matches"] += r["match_count"]
            m["subs"].append(r)
        else:
            m["main"] = r
        m["hits"] = sorted(m["hits"] + r["hits"], key=lambda h: h["subagent"])[:SNIPPETS]

    # A session that mentions the words more than once is more likely where the topic was
    # worked on than one passing mention, so those come first; then the newest wins.
    ranked = sorted(merged.values(), key=lambda m: (m["match_count"] > 1, m["mtime"]), reverse=True)
    names = codex_titles()
    results = []
    for m in ranked[:args.limit]:
        agent, main = m["agent"], m["main"]
        if main is None and m["id"]:
            main = load_parent(agent, m["id"], m["subs"][0]["path"], files)
        src = main or m["subs"][0]
        cwd = claude_project_root(src["path"], src["cwd"]) if agent == "claude" else src["cwd"]
        t = src["titles"]
        title = t.get("custom") or t.get("ai") or names.get(m["id"] or "") or t.get("agent") \
            or first_prompt(agent, src["path"]) or ""
        if main is None or main["subagent"]:
            title = "[subagent] " + title
        if main is None:
            command, note = None, "only found in a subagent transcript whose parent session is missing"
        else:
            command, note = resume_command(agent, m["id"], cwd, src["surface"], src["path"])
        results.append({
            "agent": agent, "id": m["id"],
            "title": " ".join(safe(title).split())[:120] or "(untitled)",
            "cwd": one_line(cwd) if cwd else None,
            "modified": time.strftime("%Y-%m-%d %H:%M", time.localtime(m["mtime"])),
            "match_count": m["match_count"], "subagent_matches": m["subagent_matches"],
            "matches": m["hits"], "resume": command, "resume_note": note or None,
            "path": one_line(src["path"]),
        })
    return results


def load_parent(agent, sid, sub_path, files):
    """Metadata of the parent transcript, for hits that were only in subagents."""
    if agent == "claude":
        parts = Path(sub_path).parts
        paths = [str(Path(*parts[:len(parts) - 2 - parts[::-1].index("subagents")]) / (sid + ".jsonl"))]
    else:
        paths = [p for a, p, _ in files if a == "codex" and ROLLOUT_RE.match(Path(p).name).group(2) == sid]
    for p in paths:
        r = scan_file((agent, p, _mtime(p), {})) if os.path.exists(p) else {"error": ""}
        if "error" not in r and "skipped" not in r:
            return r
    return None


def _mtime(path):
    try:
        return os.path.getmtime(path)
    except OSError:
        return 0


def find_sources(sid, stats, with_children):
    """[(agent, path, is_subagent)] for a session id: the main transcript first, then subagents."""
    files = list_files("all", stats)
    claude = [(p, "subagents" in Path(p).parts) for a, p, _ in files if a == "claude"]
    out = [("claude", p, False) for p, sub in claude if not sub and Path(p).name == sid + ".jsonl"]
    out += [("claude", p, True) for p, sub in claude if sub and claude_parent(Path(p).parts) == sid]
    if out:
        return sorted(out, key=lambda s: s[2])
    codex = [(p, ROLLOUT_RE.match(Path(p).name)) for a, p, _ in files if a == "codex"]
    main = [p for p, m in codex if m.group(2) == sid]
    if main and not with_children:
        return [("codex", main[0], False)]
    since = min(ROLLOUT_RE.match(Path(p).name).group(1) for p in main) if main else ""
    children = []
    for p, m in codex:  # subagents name their parent only inside session_meta
        if m.group(1) < since or p in main:
            continue
        meta = codex_meta(first_line(p))
        if isinstance(meta, dict) and meta.get("parent") == sid:
            children.append(p)
        elif isinstance(meta, dict) and meta["id"] == sid and not main:
            main.append(p)  # payload.id can differ from the file name
    return [("codex", p, False) for p in main[:1]] + [("codex", p, True) for p in sorted(children)]


def read_messages(agent, path):
    to_message, out = claude_message if agent == "claude" else codex_message, []
    for chunk in iter_chunks(path):
        for s, e in iter_lines(chunk):
            line = chunk[s:e]
            ev = None if line.startswith(SKIP_LINES) else loads(line)
            msg = to_message(ev) if ev else None
            if msg:
                out.append(msg)
    return out


def show(args, stats):
    sid = args.show.strip()
    query = Query(args.query) if args.query else None
    sources = find_sources(sid, stats, bool(query)) if UUID_RE.match(sid) else []
    if not sources:
        print("No session file found for id " + one_line(sid), file=sys.stderr)
        return 1
    shown = total = skipped_subs = 0
    for agent, path, is_sub in sources:
        if is_sub and not query:
            skipped_subs += 1
            continue
        messages = read_messages(agent, path)
        hits = [i for i, m in enumerate(messages) if query and query.matches(m[1])]
        if is_sub and not hits:
            continue
        total += len(hits)
        if query:
            take = hits[:max(0, SHOW_HITS - shown)]
            shown += len(take)
            keep = sorted({j for i in take for j in range(i - args.around, i + args.around + 1)
                           if 0 <= j < len(messages)})
        else:
            keep = sorted(set(range(min(5, len(messages)))) | set(range(max(0, len(messages) - 10), len(messages))))
        print("{}: {}  ({} messages{})".format("subagent" if is_sub else "session", one_line(path),
                                              len(messages), ", {} matching".format(len(hits)) if query else ""))
        prev = -1
        for i in keep:
            if prev >= 0 and i != prev + 1:
                print("   …")
            role, text, ts = messages[i]
            body = safe(text).strip()
            body = body[:SHOW_CHARS] + " …[truncated]" if len(body) > SHOW_CHARS else body
            print("\n{}[{}] {} {}\n{}".format("*" if i in hits else " ", i, role, one_line(ts or ""), body))
            prev = i
        print()
    if total > shown:
        print("… {} more matching messages not shown; add words to narrow it down.".format(total - shown))
    if skipped_subs:
        print("({} subagent transcripts not shown; add search words to search them too.)".format(skipped_subs))
    return 0


def print_text(results, terms):
    if not results:
        print("No sessions matched: " + " ".join(terms))
        return
    for i, m in enumerate(results, 1):
        print("{}. [{}] {} · {}".format(i, m["agent"], m["modified"], m["title"]))
        if m["cwd"]:
            print("   project: " + m["cwd"])
        extra = " ({} in subagents)".format(m["subagent_matches"]) if m["subagent_matches"] else ""
        print("   matches: {}{}".format(m["match_count"], extra))
        for h in m["matches"]:
            print("   - {}{}: {}".format(h["role"], " (subagent)" if h["subagent"] else "", h["snippet"]))
        # Reading the old session is the usual next step; resuming it is rarer.
        if m["id"] and UUID_RE.match(m["id"]):
            print("   show:    --show {} {}".format(m["id"], " ".join(shlex.quote(t) for t in terms)))
        for label, key in (("resume:  ", "resume"), ("note:    ", "resume_note")):
            if m[key]:
                print("   " + label + m[key])
        print("   file:    " + m["path"] + "\n")


def report(stats, elapsed):
    bits = ["searched {} of {} session files in {:.1f}s".format(stats["scanned"], stats["files"], elapsed)]
    for key, text in (("cold", "cold Codex rollouts decompressed"),
                      ("cold_unreadable", "cold Codex rollouts (.jsonl.zst) skipped: needs Python 3.14+"),
                      ("skipped_guardian", "Codex approval-reviewer rollouts skipped"),
                      ("errors", "unreadable files skipped")):
        if stats.get(key):
            bits.append("{} {}".format(stats[key], text))
    print("recall: " + "; ".join(bits), file=sys.stderr)


def count(minimum):
    def parse(text):
        value = int(text)
        if value < minimum:
            raise argparse.ArgumentTypeError("must be >= {}".format(minimum))
        return value
    return parse


def main(argv=None):
    for stream in (sys.stdout, sys.stderr):  # never crash on a terminal that can't print a character
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(errors="replace")
    ap = argparse.ArgumentParser(description="Search local Claude Code and Codex CLI sessions (read-only).")
    ap.add_argument("query", nargs="*", help="words that must all appear in one message")
    ap.add_argument("--agent", choices=("claude", "codex", "all"), default="all")
    ap.add_argument("--days", type=count(0), default=90, help="only files modified in the last N days (0 = all)")
    ap.add_argument("--project", help="only sessions whose working directory contains this text")
    ap.add_argument("--limit", type=count(1), default=10)
    ap.add_argument("--json", action="store_true", help="print JSON instead of text")
    ap.add_argument("--show", metavar="SESSION_ID", help="print one session's messages (near the words, if given)")
    ap.add_argument("--around", type=count(0), default=2, help="with --show: messages of context per match")
    ap.add_argument("--jobs", type=count(0), default=0, help="worker processes (default: up to 8; 1 = none)")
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
        print(json.dumps(results, indent=2, ensure_ascii=False))
    else:
        print_text(results, args.query)
    report(stats, time.time() - started)
    return 0


if __name__ == "__main__":
    sys.exit(main())

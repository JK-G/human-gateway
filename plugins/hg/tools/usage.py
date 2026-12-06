#!/usr/bin/env python3
"""usage.py - raw usage counters of one session, read from its conversation files.

Claude Code keeps every session in a conversation file (~/.claude/projects/<folder key>/<session id>.jsonl) and the
conversations of its subagents and workflow agents under <session id>/subagents/**/agent-*.jsonl. The format is
internal and changes between versions, so every field is read defensively and an unknown shape is skipped.

ingest(home, record, budget=None) reads only what was added since the last read (a byte offset per file, whole
lines only, from 0 again when a file got shorter) and appends one row per model message to
.gateway/sessions/<sid>.usage.jsonl. It then recomputes the totals of the record from that file. One response
appears on several lines that repeat its usage, so the rows are deduped by message id (the last one wins): summing
every line would count output tokens about 2.5 times.

Stored per message: id, time, model, whether it came from an agent file, and five token counts. Also stored: turn
rows (the line's uuid and time of a prompt a person typed), the title the conversation file gives the session, the
kind of session from its first user line, and the paths that Write, Edit, MultiEdit and NotebookEdit calls named
(rows k=turn, title, kind and file). A path in a never or exclude folder is dropped before it is written; a path in
a never folder also leaves one k=never row, and the record then keeps no title (what the conversation says about
that folder is its data) and is listed nowhere.
A line whose sessionId names another session is skipped: a resumed or forked session's file starts with a copy of
the earlier session's lines, which that session's own record already counts.
Never stored: message text, a prompt, a tool result. No price and no share of a plan is computed: these are raw counters.

Imports the standard library, kit_registry and thread_base only.
"""
import json
import os
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_registry as kr  # noqa: E402,F401
import thread_base as tb  # noqa: E402

LINE_MAX = 4 * 1024 * 1024  # a longer line is skipped whole
CHECK_EVERY = 2000  # lines between two looks at the clock
FILE_TOOLS = ("Write", "Edit", "MultiEdit", "NotebookEdit")
KINDS = ("input", "cache_write_5m", "cache_write_1h", "cache_read", "output")
TURN_SOURCES = ("typed", "queued", "suggestion_accepted")
FILES_MAX = 500
TIME_RE = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d")
NEEDLES = (b'"usage"', b'"ai-title"', b'"promptSource"', b'"origin"')


def norm_time(value):
    """A conversation-file timestamp (2026-12-03T12:00:00.123Z) at second precision, as the hooks write times."""
    value = str(value or "")
    return value[:19] + "Z" if TIME_RE.match(value) else ""


def conversation_files(transcript):
    """[(key, path)]: the main conversation file first, then every agent file under its subagents folder."""
    if not transcript:
        return []
    main = Path(transcript)
    out = [("main", main)]
    sub = Path(str(main)[:-6] if str(main).endswith(".jsonl") else str(main)) / "subagents"
    if sub.is_dir():
        found = []
        for dirpath, _, names in os.walk(str(sub)):
            for name in names:
                if name.startswith("agent-") and name.endswith(".jsonl"):
                    full = Path(dirpath) / name
                    rel = full.relative_to(sub.parent).as_posix()
                    found.append((rel, full))
        out += sorted(found)
    return out


def file_key(home, path):
    """A path as a record stores it: home-relative inside home, else absolute with forward slashes."""
    p = str(path or "").strip().replace("\\", "/")
    if not p:
        return ""
    if tb.WIN:
        m = re.match(r"^/([A-Za-z])/", p)
        if m:
            p = m.group(1) + ":" + p[2:]
    low = p.lower() if tb.WIN else p
    for top in tb.folder_forms(home):
        if low.startswith(top + "/"):
            return p[len(top) + 1:]
    return p


def abs_path(home, key):
    """The absolute form of a stored path (home-relative inside home)."""
    key = str(key or "")
    if key.startswith("/") or (len(key) > 2 and key[1] == ":"):
        return key
    return str(Path(home) / key)


def _int(value):
    try:
        return max(0, int(value or 0))
    except (TypeError, ValueError):
        return 0


def _counts(usage):
    """[input, cache_write_5m, cache_write_1h, cache_read, output] from a message's usage. Without the split of
    cache writes by lifetime, every cache write counts as 5 minutes."""
    split = usage.get("cache_creation")
    if isinstance(split, dict) and ("ephemeral_5m_input_tokens" in split or "ephemeral_1h_input_tokens" in split):
        w5, w1 = _int(split.get("ephemeral_5m_input_tokens")), _int(split.get("ephemeral_1h_input_tokens"))
    else:
        w5, w1 = _int(usage.get("cache_creation_input_tokens")), 0
    return [_int(usage.get("input_tokens")), w5, w1, _int(usage.get("cache_read_input_tokens")),
            _int(usage.get("output_tokens"))]


def _kind_of(line):
    """The kind of session a first user line shows: sdk, scheduled or interactive."""
    origin = line.get("origin") if isinstance(line.get("origin"), dict) else {}
    if line.get("entrypoint") == "sdk-cli" or line.get("promptSource") == "sdk" or line.get("turnOrigin") == "sdk":
        return "sdk"
    if line.get("turnOrigin") == "scheduled" or origin.get("kind") == "task-notification":
        return "scheduled"
    return "interactive"


def rows_of(home, line, agent, main, want_kind):
    """The rows one parsed line gives. Only the fields named in the module text are read."""
    rows = []
    kind = line.get("type")
    t = norm_time(line.get("timestamp"))
    if kind == "ai-title" and main:
        title = line.get("aiTitle")
        if isinstance(title, str) and title.strip():
            rows.append({"k": "title", "v": tb.safe(title)})
        return rows
    msg = line.get("message") if isinstance(line.get("message"), dict) else {}
    if kind == "assistant":
        usage, mid, model = msg.get("usage"), msg.get("id"), msg.get("model")
        if isinstance(usage, dict) and isinstance(mid, str) and mid and isinstance(model, str) and model \
                and not model.startswith("<"):
            rows.append({"id": mid, "t": t, "m": model, "a": 1 if agent else 0, "u": _counts(usage)})
        content = msg.get("content")
        for part in content if isinstance(content, list) else []:
            if not isinstance(part, dict) or part.get("type") != "tool_use" or part.get("name") not in FILE_TOOLS:
                continue
            inp = part.get("input") if isinstance(part.get("input"), dict) else {}
            target = inp.get("file_path") or inp.get("notebook_path")
            if isinstance(target, str) and target.strip():
                rows.append({"k": "file", "id": str(part.get("id") or ""), "t": t, "path": file_key(home, target),
                             "a": 1 if agent else 0})
    elif kind == "user" and main:
        if want_kind:
            rows.append({"k": "kind", "v": _kind_of(line)})
        origin = line.get("origin") if isinstance(line.get("origin"), dict) else {}
        if line.get("promptSource") in TURN_SOURCES or origin.get("kind") == "human":
            rows.append({"k": "turn", "id": str(line.get("uuid") or t), "t": t})
    return rows


def _read_file(home, path, offset, agent, main, state, rows, deadline):
    """Read whole lines from offset. Returns (new offset, finished)."""
    try:
        size = os.path.getsize(str(path))
    except OSError:
        return offset, True
    if size < offset:
        offset = 0  # the file was cut or replaced: read it again; the rows are deduped
    if size == offset:
        return offset, True
    try:
        fh = open(str(path), "rb")
    except OSError:
        return offset, True
    with fh:
        fh.seek(offset)
        n = 0
        while True:
            n += 1
            if n % CHECK_EVERY == 0 and deadline is not None and time.monotonic() > deadline:
                return offset, False
            line = fh.readline(LINE_MAX + 1)
            if not line:
                return offset, True
            if not line.endswith(b"\n"):
                if len(line) <= LINE_MAX:
                    return offset, True  # a line still being written: read it next time
                while line and not line.endswith(b"\n"):  # too long: skip to its end
                    line = fh.readline(LINE_MAX + 1)
                if not line:
                    return offset, True
                offset = fh.tell()
                continue
            offset += len(line)
            want_kind = main and not state.get("kind")
            if not any(needle in line for needle in NEEDLES) and not (want_kind and b'"user"' in line):
                continue
            try:
                obj = json.loads(line.decode("utf-8", "replace"))
            except ValueError:
                continue
            if not isinstance(obj, dict):
                continue
            other = obj.get("sessionId")
            if isinstance(other, str) and other and state.get("sid") and other != state["sid"]:
                continue  # copied from an earlier session (resume, fork): counted in that session's record
            try:
                got = rows_of(home, obj, agent, main, want_kind)
            except Exception:
                continue
            for row in got:
                if row.get("k") == "kind":
                    state["kind"] = row["v"]
            rows += got


def ingest(home, record, budget=None):
    """Read what the session's conversation files gained since the last read, append the rows, recompute the
    record's usage, turns, title, kind and the files named by tool calls. True when every file was read to its
    end within the budget (seconds); the offsets reached so far are kept either way."""
    sid = record.get("id") or ""
    if not tb.valid_sid(sid):
        return False
    deadline = None if budget is None else time.monotonic() + max(0.0, budget)
    ing = record.get("ingest") if isinstance(record.get("ingest"), dict) else {}
    offsets = ing.get("files") if isinstance(ing.get("files"), dict) else {}
    state = {"kind": ing.get("kind") or "", "sid": sid}
    rows, finished = [], True
    for key, path in conversation_files(record.get("transcript") or ""):
        if deadline is not None and time.monotonic() > deadline:
            finished = False
            break
        old = offsets.get(key) if isinstance(offsets.get(key), dict) else {}
        offset, done = _read_file(home, path, _int(old.get("offset")), key != "main", key == "main", state, rows,
                                  deadline)
        offsets[key] = {"offset": offset}
        if not done:
            finished = False
            break
    sc = tb.scope()
    if rows and (sc["never"] or sc["exclude"]):  # no file name from a never or exclude folder is ever stored
        never = any(r.get("k") == "file" and tb.hit(abs_path(home, r.get("path")), sc["never"]) for r in rows)
        rows = [r for r in rows if not (r.get("k") == "file" and tb.left_out(abs_path(home, r.get("path")), sc))]
        if never:
            rows.append({"k": "never"})
    if rows:
        data = "".join(json.dumps(r, ensure_ascii=False, sort_keys=True) + "\n" for r in rows).encode("utf-8")
        path = tb.session_file(home, sid, "usage")
        path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_APPEND | getattr(os, "O_BINARY", 0), 0o644)
        try:
            os.write(fd, data)
        finally:
            os.close(fd)
    record["ingest"] = {"at": tb.now_text(), "files": offsets}
    if state.get("kind"):
        record["ingest"]["kind"] = state["kind"]
    apply(home, record)
    return finished


def empty_usage():
    return {"main": {}, "agents": {}, "first": "", "last": "", "messages": 0}


def add_file(files, ids, key, use_id, t, via):
    """Count one write of a file in a record's files: {key: {n, first, last, via}}. A write seen both by the hook
    and in the conversation file carries the same tool use id and counts once."""
    if not key:
        return
    fkey = key.casefold() if tb.WIN else key
    for have in files:
        if (have.casefold() if tb.WIN else have) == fkey:
            key = have
            break
    entry = files.setdefault(key, {"n": 0, "first": "", "last": "", "via": []})
    seen = ids.setdefault(key, set())
    if not use_id or use_id not in seen:
        entry["n"] += 1
        if use_id:
            seen.add(use_id)
    if t:
        entry["first"] = min(entry["first"] or t, t)
        entry["last"] = max(entry["last"], t)
    if via not in entry["via"]:
        entry["via"].append(via)


def apply(home, record):
    """Recompute from the usage file: usage (deduped by message id, split main and agents by model and kind),
    turns (deduped by id), title (the last one), kind (the first one, when the file showed it), and the files the
    tool calls named (merged into record['files'], with record['_file_ids'] for the dedupe by tool use id)."""
    sid = record.get("id") or ""
    messages, turns, title, kind, never = {}, {}, "", "", False
    files = record.setdefault("files", {})
    ids = record.setdefault("_file_ids", {})
    for row in tb.read_lines(tb.session_file(home, sid, "usage")):
        k = row.get("k")
        if k is None and row.get("id") and isinstance(row.get("u"), list):
            messages[str(row["id"])] = row
        elif k == "turn" and row.get("id"):
            turns[str(row["id"])] = row
        elif k == "title" and row.get("v"):
            title = str(row["v"])
        elif k == "kind" and row.get("v") and not kind:
            kind = str(row["v"])
        elif k == "never":
            never = True
        elif k == "file":
            add_file(files, ids, str(row.get("path") or ""), str(row.get("id") or ""), str(row.get("t") or ""),
                     "transcript")
    usage = empty_usage()
    for row in messages.values():
        side = usage["agents" if row.get("a") else "main"]
        model = str(row.get("m") or "unknown")
        slot = side.setdefault(model, dict({name: 0 for name in KINDS}, messages=0))
        for name, value in zip(KINDS, row["u"]):
            slot[name] += _int(value)
        slot["messages"] += 1
        t = str(row.get("t") or "")
        if t:
            usage["first"] = min(usage["first"] or t, t)
            usage["last"] = max(usage["last"], t)
    usage["messages"] = len(messages)
    record["usage"] = usage
    record["turns"] = len(turns)
    record["_turn_last"] = max([str(r.get("t") or "") for r in turns.values()] or [""])
    if never:
        record["never_seen"], record["title"] = True, ""
    elif title:
        record["title"] = title
    if kind:
        record["kind"] = kind
    return record

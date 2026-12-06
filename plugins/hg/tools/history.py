#!/usr/bin/env python3
"""history.py - earlier versions of wiki pages, saved before every write, so that an entry of a thread can be undone
at the source.

The write guard calls on_write(root, conf, payload, rel) after it allowed a Write, Edit, MultiEdit or NotebookEdit,
before the tool changes the file. For a page under <vault>/wiki/ or <vault>/projects/ that ends in .md and is not in
a private folder, the bytes of the page as it is now are stored once at .gateway/history/blobs/<aa>/<sha256>, and one
line is appended to .gateway/history/index.jsonl:

  {"id": "h<10 hex>", "at", "session", "agent", "tool", "tool_use_id", "path": <home-relative>, "existed",
   "pre": <sha256 or "">, "size"}

A page that does not exist yet gets "existed": false and "pre": "". A file over 1 MiB gets "pre": "" and
"skipped": "size". No line is written for a true repeat of one tool call: the newest line for the same path and
session has the same tool_use_id (not empty) and holds the same version (only the last 64 KiB of the index are read
for that). Two calls that find the same bytes (a failed or refused Edit, then the real one) each keep their line:
thread_base.made_link places a logged change by these lines, and a skipped line would make it pick an older
version. A blob costs nothing twice (blobs are shared by hash); a line is about 300 bytes. A payload of a subagent
is saved like any other: the librarian is a subagent, and its writes are the session's writes; its agent_id is kept
on the line.

Nothing here decides what an earlier version belongs to: thread_base.made_link does, from these lines. Other
functions: save (the same capture, on demand, used by undo before it changes a page), read_blob, restore, prune
(lines older than threads.historyDays that no thread entry names, and the blobs nobody names any more), forget (the
saved versions of one page, removed on the person's word).

Imports the standard library, kit_registry and thread_base only: on_write runs inside the write guard on every
edit and must stay a few milliseconds.
"""
import hashlib
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_registry as kr  # noqa: E402
import thread_base as tb  # noqa: E402

MAX_BYTES = 1048576   # a page larger than this is not copied: its line says skipped: size
TAIL_BYTES = 65536    # the duplicate rule reads only this much of the end of the index
SHA_RE = re.compile(r"[0-9a-f]{64}")
OFF_WORDS = ("false", "0", "no", "off")
FRESH_SECONDS = 3600  # prune leaves a blob younger than this: on_write may be about to name it


def index_path(home_dir):
    return tb.history_dir(home_dir) / "index.jsonl"


def blob_path(home_dir, sha):
    return tb.history_dir(home_dir) / "blobs" / sha[:2] / sha


def recording(conf):
    """False when the folder's hg.json turns threads.record off: no earlier version is saved then."""
    return str(conf.get("THREADS_RECORD", "true")).strip().lower() not in OFF_WORDS


def _key(rel):
    rel = str(rel or "").replace("\\", "/")
    return rel.casefold() if tb.WIN else rel


def is_page(conf, rel):
    """True for a home-relative path of a page whose earlier versions are kept: under <vault>/wiki/ or
    <vault>/projects/, ending in .md, not in a private folder."""
    rel = str(rel or "").replace("\\", "/")
    low = rel.casefold()
    vault = tb.vault(conf).casefold()
    if not low.endswith(".md") or "/../" in "/%s/" % low:
        return False
    if not (low.startswith(vault + "/wiki/") or low.startswith(vault + "/projects/")):
        return False
    return not kr.is_private(rel, conf)


def _write_bytes(path, data):
    """Bytes to a file through a temporary file in the same folder and os.replace."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(".%s.%d.tmp" % (path.name, os.getpid()))
    try:
        with open(str(tmp), "wb") as fh:
            fh.write(data)
        os.replace(str(tmp), str(path))
    finally:
        if tmp.exists():
            tmp.unlink()


def _tail_lines(path, limit=TAIL_BYTES):
    """The JSON objects of the last `limit` bytes of a .jsonl file, oldest first. A line cut by the seek is dropped."""
    try:
        with open(str(path), "rb") as fh:
            fh.seek(0, os.SEEK_END)
            size = fh.tell()
            start = max(0, size - limit)
            fh.seek(start)
            data = fh.read()
    except OSError:
        return []
    lines = data.split(b"\n")
    if start > 0 and lines:
        lines = lines[1:]
    out = []
    for raw in lines:
        raw = raw.strip()
        if not raw:
            continue
        try:
            obj = json.loads(raw.decode("utf-8", "replace"))
        except ValueError:
            continue
        if isinstance(obj, dict):
            out.append(obj)
    return out


def _same_as_newest(home_dir, entry):
    """True when the newest line for this path and session is the same tool call (the same tool_use_id, not empty)
    and already holds this version: the guard saw one call twice."""
    if not entry["tool_use_id"]:
        return False
    key = _key(entry["path"])
    for old in reversed(_tail_lines(index_path(home_dir))):
        if _key(old.get("path")) == key and str(old.get("session") or "") == entry["session"]:
            return (str(old.get("tool_use_id") or "") == entry["tool_use_id"]
                    and bool(old.get("existed")) == entry["existed"] and str(old.get("pre") or "") == entry["pre"])
    return False


def _capture(home_dir, rel, session="", agent="", tool="", tool_use_id="", dedupe=True):
    """Save the file as it is now and append its line. Returns the line, or None when nothing was appended."""
    home_dir = Path(home_dir)
    rel = str(rel).replace("\\", "/")
    entry = {"id": "", "at": tb.now_text(), "session": tb.one_line(session, 80), "agent": tb.one_line(agent, 80),
             "tool": tb.one_line(tool, 40), "tool_use_id": tb.one_line(tool_use_id, 120), "path": rel,
             "existed": False, "pre": "", "size": 0}
    full = home_dir / rel
    try:
        size = os.stat(str(full)).st_size if full.is_file() else None
    except OSError:
        size = None
    if size is not None:
        entry["existed"], entry["size"] = True, size
        if size > MAX_BYTES:
            entry["skipped"] = "size"
        else:
            try:
                data = full.read_bytes()
            except OSError:
                data = None
            if data is None:
                entry["skipped"] = "unreadable"
            else:
                sha = hashlib.sha256(data).hexdigest()
                blob = blob_path(home_dir, sha)
                if not blob.is_file():
                    _write_bytes(blob, data)
                else:
                    try:
                        os.utime(str(blob))  # fresh again: prune leaves a blob a line is about to name
                    except OSError:
                        pass
                entry["pre"], entry["size"] = sha, len(data)
    index = index_path(home_dir)
    with tb.lock(home_dir, wait=0.05):  # appended anyway when the lock is not held: a write must never wait long
        if dedupe and _same_as_newest(home_dir, entry):
            return None
        try:
            offset = os.stat(str(index)).st_size
        except OSError:
            offset = 0
        # The time alone is not unique (KIT_TODAY pins it, and one tool call may be saved twice): the length of the
        # index at append time keeps two lines of the same call apart.
        seed = "\x1f".join((entry["at"], rel, entry["tool_use_id"], str(offset)))
        entry["id"] = "h" + hashlib.sha1(seed.encode("utf-8")).hexdigest()[:10]
        tb.append_line(index, entry)
    return entry


def on_write(root, conf, payload, rel):
    """Called by the write guard before an allowed write. Never raises on its own account and never blocks."""
    rel = str(rel or "").replace("\\", "/")
    if not recording(conf) or not is_page(conf, rel) or tb.hg_folder_left_out(root):
        return None
    payload = payload if isinstance(payload, dict) else {}
    return _capture(root, rel, session=str(payload.get("session_id") or ""),
                    agent=str(payload.get("agent_id") or ""), tool=str(payload.get("tool_name") or ""),
                    tool_use_id=str(payload.get("tool_use_id") or ""))


def save(home_dir, rel, session="", tool="undo"):
    """The same capture on demand, always appended (undo stores the page before it changes it). Returns the line."""
    return _capture(home_dir, rel, session=session, tool=tool, dedupe=False)


def read_blob(home_dir, sha):
    """The saved bytes of one version, or None when the blob is gone or does not match its name."""
    sha = str(sha or "")
    if not SHA_RE.fullmatch(sha):
        return None
    try:
        data = blob_path(home_dir, sha).read_bytes()
    except OSError:
        return None
    return data if hashlib.sha256(data).hexdigest() == sha else None


def restore(home_dir, rel, entry):
    """Write the version a line (or a made link) names back to the file, atomically. False when it is gone."""
    data = read_blob(home_dir, (entry or {}).get("pre"))
    if data is None:
        return False
    _write_bytes(Path(home_dir) / str(rel).replace("\\", "/"), data)
    return True


def _rows(data):
    """[(raw line, parsed dict or None)] of index bytes."""
    out = []
    for line in data.decode("utf-8", "replace").split("\n"):
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            obj = None
        out.append((line, obj if isinstance(obj, dict) else None))
    return out


def _rewrite(home_dir, change):
    """Rewrite the index: change(obj) returns the line to keep (the same dict or a new one) or None to drop it; an
    unreadable line is kept as it is. Called only while the lock is held, but on_write appends without the lock when
    it cannot take it within 50 ms: the lines appended after the first read are read again just before the replace
    and pass through the same change. This narrows the race, it does not close it: a line appended in the instant
    between the last read and the replace is lost (its blob stays until the next prune), and on Windows the replace
    can fail while an appender holds the file open (OSError to the caller). Returns (kept rows, dropped, changed), or
    None with no index."""
    path = index_path(home_dir)
    try:
        data = path.read_bytes()
    except OSError:
        return None
    cut = data.rfind(b"\n") + 1  # a line still being written belongs to the second read
    kept, dropped, changed = [], 0, 0

    def run(rows):
        nonlocal dropped, changed
        for line, obj in rows:
            if obj is None:
                kept.append((line, None))
                continue
            new = change(obj)
            if new is None:
                dropped += 1
            else:
                if new is not obj:
                    changed += 1
                kept.append((line, new))

    run(_rows(data[:cut]))
    if not dropped and not changed:
        return kept, 0, 0
    for _ in range(3):  # read what was appended meanwhile, until nothing more came
        try:
            with open(str(path), "rb") as fh:
                fh.seek(cut)
                more = fh.read()
        except OSError:
            break
        end = more.rfind(b"\n") + 1  # whole lines only: a line still being written is read on the next round
        if not end:
            break
        cut += end
        run(_rows(more[:end]))
    text = "".join((json.dumps(obj, ensure_ascii=False, sort_keys=True) if obj is not None else line) + "\n"
                   for line, obj in kept)
    tb.write_atomic(path, text)
    return kept, dropped, changed


def _drop_blob(home_dir, sha):
    try:
        blob_path(home_dir, sha).unlink()
    except OSError:
        return False
    return True


def prune(home_dir, conf):
    """Drop index lines older than threads.historyDays that no thread entry names (as pre_id or as upto: made_link
    places a later change of the same page after the upto line), then the blobs no remaining line names and that are
    older than an hour. Rewrites the index only while it holds the lock. Returns the number of lines dropped."""
    try:
        days = int(conf.get("THREADS_HISTORY_DAYS") or 90)
    except (TypeError, ValueError):
        days = 90
    import datetime
    import time
    cutoff = (tb.now() - datetime.timedelta(days=max(days, 1))).strftime("%Y-%m-%dT%H:%M:%SZ")
    with tb.lock(home_dir, wait=0.3) as held:
        if not held:
            return 0
        # The thread logs are read first: the index is read and replaced right after, so that on_write has only a
        # short window to append into (and what it appends there is carried over by _rewrite).
        named = set()
        for tid in tb.list_ids(home_dir, conf):
            for event in tb.read_events(home_dir, conf, tid):
                for link in event.get("links") or []:
                    if isinstance(link, dict):
                        for key in ("pre_id", "upto"):
                            if link.get(key):
                                named.add(str(link[key]))
        done = _rewrite(home_dir, lambda obj: obj if (str(obj.get("at") or "") >= cutoff
                                                     or str(obj.get("id") or "") in named) else None)
        if done is None:
            return 0
        kept, dropped, _ = done
        used = {str(obj.get("pre")) for _, obj in kept if obj is not None and obj.get("pre")}
        blobs = tb.history_dir(home_dir) / "blobs"
        fresh = time.time() - FRESH_SECONDS
        if blobs.is_dir():
            for folder in blobs.iterdir():
                if not folder.is_dir():
                    continue
                for blob in folder.iterdir():
                    if not SHA_RE.fullmatch(blob.name) or blob.name in used:
                        continue
                    try:
                        if os.stat(str(blob)).st_mtime > fresh:
                            continue
                    except OSError:
                        continue
                    _drop_blob(home_dir, blob.name)
    return dropped


def forget(home_dir, rel):
    """Remove the saved versions of one page (withdrawn, or cleaned because it held personal data or a secret):
    every blob its lines name is deleted unless a line of another page names the same blob, and its lines are
    rewritten with "pre": "" and "forgotten": true. Returns the number of lines changed, or -1 when the lock could
    not be taken (nothing was changed)."""
    key = _key(rel)
    gone = set()

    def change(obj):
        if _key(obj.get("path")) == key and obj.get("pre"):
            gone.add(str(obj["pre"]))
            return dict(obj, pre="", forgotten=True)
        return obj

    with tb.lock(home_dir) as held:
        if not held:
            return -1
        done = _rewrite(home_dir, change)
        if done is None or not done[2]:
            return 0
        kept, _, changed = done
        others = {str(obj.get("pre")) for _, obj in kept if obj is not None and obj.get("pre")}
        for sha in gone - others:
            _drop_blob(home_dir, sha)
    return changed

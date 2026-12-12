#!/usr/bin/env python3
"""record.py - the session record: what the hooks note about each session, folded into one record per session,
and the commands that list sessions and say which folders are recorded.

Usage:
  hg-tool thread sessions [--no-thread] [--days N] [--json]
  hg-tool thread sessions --sweep
  hg-tool thread sessions --dismiss <session> --by person
  hg-tool thread scope [show] [--json]
  hg-tool thread scope home <path> --by person
  hg-tool thread scope linked --by person
  hg-tool thread scope link <path> --by person | scope unlink <path> --by person
  hg-tool thread scope all (--exclude <path>... | --exclude-none) (--never <path>... | --never-none) --by person
  hg-tool thread scope exclude <path> --by person | scope include <path> --by person
  hg-tool thread scope never <path> --by person
  record.py hook start|stop|end   (bin/hg-tool, for a recorded folder that is not an hg folder; payload on stdin)

The hooks (session_start.py, guard_write.py, stop_hook.py, journal_append.py, and record.py hook outside an hg
folder) append lines to .gateway/sessions/<sid>.events.jsonl in home. fold() derives the record <sid>.json from that
file and from the session's conversation files (usage.py), so a fold can be repeated and two folds agree. A hook
always returns quietly: a recording bug never blocks a tool call and never prints into a session, and no hook
ever writes the scope file. A subagent or workflow agent is not a session of its own: its payload never starts,
stops or ends one, but its writes are its session's writes.

Imports the standard library, kit_registry and thread_base at the top; gate, solo, usage, thread_store and history
only inside the functions that need them.
"""
import contextlib
import datetime
import io
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_registry as kr  # noqa: E402
import thread_base as tb  # noqa: E402

FOLD_STALE = 60.0  # a fold lock older than this was left by a process that died
QUIET = 30 * 60  # a session whose event file changed this recently is open in another window: the sweep leaves it
IDLE_END = 12 * 3600  # a session with no activity for this long is ended by the sweep
PLANNED_DAYS = 7  # a session planned by thread start that never started is removed after this
ARCHIVE_DAYS = 60  # the files of a session that ended this long ago move to archive/<YYYY-MM>/
FILES_MAX = 500
OFF = ("false", "0", "no", "off")
STOP_BUDGET = 0.5
START_BUDGET = 0.1
END_BUDGET = 0.5
INDEX_TAIL = 262144  # bytes of the history index read to see which pages a hook saved


# ---- small helpers -------------------------------------------------------------------------------------------

def record_on(conf):
    """threads.record in hg.json: false, 0, no or off (any case) switch recording off for that folder."""
    return str(conf.get("THREADS_RECORD", "true")).strip().lower() not in OFF


def _sid(payload):
    sid = payload.get("session_id") if isinstance(payload, dict) else None
    return sid if tb.valid_sid(sid) else ""


def _agent(payload):
    return bool(isinstance(payload, dict) and (payload.get("agent_id") or payload.get("agent_type")))


def _str(value):
    return value.strip() if isinstance(value, str) else ""


def _conf_int(conf, key, default):
    try:
        return int(str(conf.get(key, default)).strip())
    except ValueError:
        return default


def _epoch(at):
    """Seconds since the epoch for a time written as YYYY-MM-DDTHH:MM:SSZ, else None."""
    try:
        return datetime.datetime.strptime(str(at or ""), "%Y-%m-%dT%H:%M:%SZ").replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except ValueError:
        return None


def _home_of(root):
    """The home a hook in `root` records into: the hg folder itself, else HG_HOME or the scope's home."""
    root = Path(root)
    if tb.is_hg_folder(root):
        return root
    return tb.home(root)


def _marker(home, sid):
    return tb.sessions_dir(home) / "open" / sid


def _set_marker(home, sid, on):
    path = _marker(home, sid)
    try:
        if on:
            if not path.exists():
                path.parent.mkdir(parents=True, exist_ok=True)
                with open(str(path), "a", encoding="utf-8"):
                    pass
        elif path.exists():
            path.unlink()
    except OSError:
        pass


def _unlink(path):
    try:
        os.unlink(str(path))
        return True
    except OSError:
        return False


@contextlib.contextmanager
def _fold_lock(path):
    """One process folds a session at a time: <sid>.lock, created with O_EXCL, taken over after 60 seconds."""
    held = False
    for _ in range(2):
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            fd = os.open(str(path), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, ("%d\n" % os.getpid()).encode("ascii"))
            os.close(fd)
            held = True
            break
        except FileExistsError:
            try:
                if time.time() - os.stat(str(path)).st_mtime > FOLD_STALE:
                    _unlink(path)
                    continue
            except OSError:
                pass
            break
        except OSError:
            break
    try:
        yield held
    finally:
        if held:
            _unlink(path)


def _ingest_at(rec):
    """When the record's conversation files were last read ('' for a record whose ingest is not a dict)."""
    ing = rec.get("ingest") if isinstance(rec, dict) else None
    return ing.get("at") if isinstance(ing, dict) else ""


def _abs(home, key):
    """The absolute form of a files key of a record (home-relative inside home)."""
    key = str(key)
    if key.startswith("/") or (len(key) > 2 and key[1] == ":"):
        return key
    return str(Path(home) / key)


# ---- the fold --------------------------------------------------------------------------------------------------

def _blank(sid):
    import usage
    return {"v": 1, "id": sid, "folder": "", "folder_shown": "", "transcript": "", "started": "", "last": "",
            "ended": "", "end_reason": "", "source": "", "model": "", "kind": "unknown", "parent": "",
            "planned": True, "planned_thread": "", "title": "", "never_seen": False, "turns": 0, "files": {}, "threads": [],
            "dismissed": False, "usage": usage.empty_usage(), "ingest": {}}


def derive(home, conf, sid, budget=None):
    """The record of a session as the event file and the conversation files show it now. From the stored record
    only planned_thread and ingest (the read offsets) are kept."""
    import usage
    home = Path(home)
    stored = tb.read_session(home, sid)
    rec = _blank(sid)
    rec["planned_thread"] = str(stored.get("planned_thread") or "")
    if isinstance(stored.get("ingest"), dict):
        rec["ingest"] = stored["ingest"]
    files, ids, times, attended = rec["files"], {}, [], True
    sc = tb.scope()
    events = tb.session_file(home, sid, "events")
    lines = tb.read_lines(events)
    tops = sc["never"] + sc["exclude"]
    if tops and any(x.get("e") == "touch" and x.get("path") and tb.hit(_abs(home, x["path"]), tops) for x in lines):
        # A touch line from the write hook (which reads no scope) named a file in a left-out folder: drop it from
        # the event file too, so the name is not kept anywhere in the record. A file in a never folder leaves a
        # never line: the session then keeps no title and is listed nowhere.
        try:
            _drop_paths(home, events, tops)
        except OSError:
            pass
        lines = tb.read_lines(events)
    never = False
    for line in lines:
        e, at = line.get("e"), str(line.get("at") or "")
        if e in ("start", "stop", "touch"):
            rec["planned"] = False
            rec["ended"], rec["end_reason"] = "", ""
            if at:
                times.append(at)
            cwd, transcript = _str(line.get("cwd")), _str(line.get("transcript"))
            if cwd and not rec["folder"]:
                rec["folder"], rec["folder_shown"] = tb.norm_folder(cwd), cwd.replace("\\", "/")
            if transcript:
                rec["transcript"] = transcript.replace("\\", "/")
        if e == "start":
            if not rec["started"]:
                rec["started"], rec["source"] = at, _str(line.get("source"))
                attended = line.get("attended") is not False
            if _str(line.get("model")):
                rec["model"] = _str(line.get("model"))
            if _str(line.get("parent")) and not rec["parent"]:
                rec["parent"] = _str(line["parent"])
        elif e == "touch":
            usage.add_file(files, ids, str(line.get("path") or "").replace("\\", "/"),
                           str(line.get("tool_use_id") or ""), at, _str(line.get("via")) or "hook")
        elif e == "end":
            rec["ended"], rec["end_reason"] = at or tb.now_text(), _str(line.get("reason"))
            if at:
                times.append(at)
        elif e == "thread" and line.get("thread") and line["thread"] not in rec["threads"]:
            rec["threads"].append(str(line["thread"]))
        elif e == "dismiss":
            rec["dismissed"] = True
        elif e == "never":
            never = True
    if not attended:
        rec["kind"] = "sdk"  # the conversation file still decides when it shows its first user line
    rec["_file_ids"] = ids
    if rec["transcript"] and not rec["planned"]:
        usage.ingest(home, rec, budget)
    else:
        usage.apply(home, rec)
    if never:
        rec["never_seen"], rec["title"] = True, ""
    turn_last = rec.pop("_turn_last", "")
    rec.pop("_file_ids", None)
    if tops:  # a file in a folder that is never recorded or left out is not stored
        for key in list(files):
            if tb.left_out(_abs(home, key), sc):
                del files[key]
    if len(files) > FILES_MAX:
        keep = sorted(files, key=lambda k: (files[k].get("first") or "", k))[:FILES_MAX]
        rec["files"] = {k: files[k] for k in keep}
    rec["last"] = max(times + [rec["usage"].get("last") or "", turn_last or ""] or [""])
    return rec


def fold(home, conf, sid, budget=None):
    """Write <sid>.json from the event file and the conversation files and return it. When another process is
    folding this session, return the stored record unchanged. The marker open/<sid> exists exactly while the
    session has started and not ended."""
    home = Path(home)
    if not tb.valid_sid(sid):
        return {}
    json_path = tb.session_file(home, sid)
    if not tb.session_file(home, sid, "events").exists() and not json_path.exists():
        return {}
    with _fold_lock(tb.sessions_dir(home) / (sid + ".lock")) as held:
        if not held:
            return tb.read_session(home, sid)
        rec = derive(home, conf, sid, budget)
        tb.write_atomic(json_path, json.dumps(rec, ensure_ascii=False, sort_keys=True, indent=1) + "\n")
        _set_marker(home, sid, not rec["ended"] and not rec["planned"])
    return rec


# ---- the hooks -------------------------------------------------------------------------------------------------

def _start(root, conf, payload):
    """(recorded, context). recorded is False when there was nothing to record."""
    sid = _sid(payload)
    if not sid or _agent(payload):
        return False, ""
    root = Path(root)
    hg = tb.is_hg_folder(root)
    if hg and not record_on(conf):
        return False, ""
    home = _home_of(root)
    if home is None:
        return False, ""
    folder = _str(payload.get("cwd")) or str(root)
    if not tb.recorded(folder, hg_folder=hg)[0]:
        return False, ""
    tb.LOCK_WAIT = 0.3
    events = tb.session_file(home, sid, "events")
    first = not any(line.get("e") == "start" for line in tb.read_lines(events))
    line = {"e": "start", "at": tb.now_text(), "cwd": folder, "source": _str(payload.get("source")),
            "model": _str(payload.get("model")), "transcript": _str(payload.get("transcript_path")),
            "attended": tb.attended(), "t": _clock()}  # t: the real clock, for the page scan window
    parent = os.environ.get("CLAUDE_CODE_SESSION_ID", "").strip()
    if tb.valid_sid(parent) and parent != sid:
        line["parent"] = parent
    tb.append_line(events, line)
    _set_marker(home, sid, True)
    rec = fold(home, conf, sid, START_BUDGET)
    env_file = os.environ.get("CLAUDE_ENV_FILE", "").strip()
    if env_file:
        try:
            with open(env_file, "a", encoding="utf-8", newline="\n") as fh:
                fh.write("export HG_SESSION_ID='%s'\n" % sid)
        except OSError:
            pass
    planned = str(rec.get("planned_thread") or "")
    if first and tb.valid_id(planned) and tb.card_path(home, conf, planned).is_file() \
            and planned not in tb.session_marks(home, sid)[0]:
        try:
            tb.append_event(home, conf, planned, "attach", tb.text(conf)["A1"], actor="tool", session=sid,
                            links=[{"kind": "session", "ref": sid, "role": "ref", "title": ""}])
        except Exception:
            pass
    if hg:
        try:
            with tb.lock(home) as held:
                if held:
                    import thread_store
                    sink = io.StringIO()  # reconcile prints machine lines (note<TAB>...): none reaches the session
                    with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
                        thread_store.reconcile(home, conf, session=sid)
        except Exception:
            pass
    if not tb.attended():
        return True, ""  # no person to answer: no sentence, and the folder's first-sight sentence is kept
    return True, context(home, conf, folder)


def context(home, conf, folder):
    """What a session start adds: the first-sight sentence once per folder, then the live threads (all of them in
    home, only the folder's own elsewhere). '' when there is nothing to say."""
    parts = []
    if not tb.seen(folder, remember=True):
        parts.append(tb.FIRST_SIGHT % tb.text(conf)["R1"])
    rows = [r for r in tb.index(home, conf) if r["stage"] in tb.LIVE]
    inside = not tb.outside(home, folder)
    if not inside:
        rows = [r for r in rows if tb.folder_match(r.get("folders"), folder)]
    rows = rows[:max(0, _conf_int(conf, "THREADS_CONTEXT_MAX", 25))]
    head = tb.LIST_HEAD if inside else tb.LIST_HEAD_FOLDER
    block, size = [head], len(head)
    for row in rows:
        line = "- %s: %s" % (row["id"], tb.safe(row.get("title") or row["id"]))
        aliases = ", ".join(tb.safe(a) for a in row.get("aliases") or [] if str(a).strip())
        if aliases:
            line += "; " + aliases
        line = tb.one_line(line, tb.CONTEXT_LINE_MAX)
        if size + 1 + len(line) > tb.CONTEXT_MAX_CHARS:
            break
        block.append(line)
        size += 1 + len(line)
    if len(block) > 1:
        parts.append("\n".join(block))
    return "\n\n".join(parts)


def session_start(root, conf, payload):
    """The SessionStart work of the record: append the start line, fold, export the
    session id, attach a planned session to its thread, reconcile the cards in an hg folder, and return the
    context to print ('' for an unattended run or when there is nothing to say)."""
    try:
        return _start(root, conf, payload)[1]
    except Exception:
        return ""


def on_write(root, conf, payload, rel):
    """An allowed write in an hg folder: one line in the session's event file, nothing else. A subagent's write is
    its session's write, with the agent id on the line. No file is created for a session that never started."""
    sid = payload.get("session_id") if isinstance(payload, dict) else None
    if not tb.valid_sid(sid):
        return
    path = tb.session_file(Path(root), sid, "events")
    if not path.exists():
        return
    tb.append_line(path, {"e": "touch", "at": tb.now_text(), "path": str(rel).replace("\\", "/"),
                          "tool": str(payload.get("tool_name") or ""),
                          "tool_use_id": str(payload.get("tool_use_id") or ""),
                          "agent": str(payload.get("agent_id") or "")})


def _clock():
    """The real time to the millisecond. Whole seconds would open the scan window before the session started, and a
    page written in that part of a second would count as the session's."""
    return int(time.time() * 1000) / 1000


def _scan_pages(home, conf, sid, rec):
    """Pages under <vault>/wiki/ and <vault>/projects/ changed since the session's last scan (else its start) that
    no hook saw: the edit went through Bash or PowerShell. Each scan leaves a scan line, so a fold, which moves
    ingest.at, never narrows the window. Modification times are compared with the real clock (t), the history
    index with the session's own times (at). With two sessions at once this is a guess."""
    events = tb.session_file(home, sid, "events")
    lines = tb.read_lines(events)
    since, since_text = None, ""
    for line in lines:  # the newest start or scan line: a resumed session starts a new window too
        if line.get("e") in ("start", "scan") and isinstance(line.get("t"), (int, float)):
            if since is None or line["t"] >= since:
                since, since_text = float(line["t"]), str(line.get("at") or "")
    if since is None:  # a record from before scan lines: since the last fold
        since = _epoch(_ingest_at(rec)) or _epoch(rec.get("started"))
        if since is None:
            return
        since_text = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(since))
    scanned = {"e": "scan", "at": tb.now_text(), "t": _clock()}
    files = rec.get("files") if isinstance(rec.get("files"), dict) else {}
    known = {k.casefold() for k in files}
    for line in lines:  # writes the hook saw after the last fold
        if line.get("e") == "touch" and line.get("path"):
            known.add(str(line["path"]).replace("\\", "/").casefold())
    index = tb.history_dir(home) / "index.jsonl"
    try:
        with open(str(index), "rb") as fh:
            fh.seek(max(0, os.path.getsize(str(index)) - INDEX_TAIL))
            for raw in fh.read().splitlines():
                try:
                    entry = json.loads(raw.decode("utf-8", "replace"))
                except ValueError:
                    continue
                if isinstance(entry, dict) and str(entry.get("at") or "") >= since_text:
                    known.add(str(entry.get("path") or "").replace("\\", "/").casefold())
    except OSError:
        pass
    vault = tb.vault(conf)
    for part in ("wiki", "projects"):
        top = Path(home) / vault / part
        stack = [top]
        while stack:
            try:
                entries = list(os.scandir(str(stack.pop())))
            except OSError:
                continue
            for entry in entries:
                try:
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(Path(entry.path))
                        continue
                    if not entry.name.endswith(".md") or entry.stat().st_mtime <= since:
                        continue
                except OSError:
                    continue
                rel = "%s/%s/%s" % (vault, part, Path(entry.path).relative_to(top).as_posix())
                if rel.casefold() in known:
                    continue
                known.add(rel.casefold())
                tb.append_line(events, {"e": "touch", "at": tb.now_text(), "path": rel, "tool": "",
                                        "tool_use_id": "", "agent": "", "via": "mtime"})
    tb.append_line(events, scanned)


def _scan_home(home, conf, sid, rec):
    """_scan_pages for a session that runs in the hg folder itself, at its end: the pages changed since the last
    scan of a throttled Stop. The sweep does not scan: another session's edits would land in an idle one."""
    folder = str((rec or {}).get("folder") or "")
    if not folder or tb.outside(home, folder):
        return
    try:
        _scan_pages(home, conf, sid, rec)
    except Exception:
        pass


def on_stop(root, conf, payload):
    """Stop: append a stop line (creating the record when the start hook was missed, only in an hg folder: elsewhere
    a session that was open before its folder was recorded is recorded from its next start), and at most
    every threads.usageEveryMinutes fold the session within 0.3 seconds and sweep with what is left of 0.5. Never
    prints."""
    sid = _sid(payload)
    if not sid or _agent(payload):
        return
    root = Path(root)
    hg = tb.is_hg_folder(root)
    if hg and not record_on(conf):
        return
    home = _home_of(root)
    if home is None:
        return
    tb.LOCK_WAIT = 0.3
    events = tb.session_file(home, sid, "events")
    line = {"e": "stop", "at": tb.now_text()}
    if not events.exists():
        if not hg:
            return  # a session open before its folder was recorded: recorded from its next start, with the sentence
        folder = _str(payload.get("cwd")) or str(root)
        if not tb.recorded(folder, hg_folder=hg)[0]:
            return
        line.update(cwd=folder, transcript=_str(payload.get("transcript_path")))
    tb.append_line(events, line)
    _set_marker(home, sid, True)
    rec = tb.read_session(home, sid)
    last_read = _epoch(_ingest_at(rec))
    every = max(0, _conf_int(conf, "THREADS_USAGE_MINUTES", 5)) * 60
    if last_read is not None and tb.now().timestamp() - last_read < every:
        return
    t0 = time.monotonic()
    if hg and rec:
        try:
            _scan_pages(home, conf, sid, rec)
        except Exception:
            pass
    fold(home, conf, sid, 0.3)
    left = STOP_BUDGET - (time.monotonic() - t0)
    if left > 0:
        sweep(home, conf, left, current=sid)


def on_end(root, conf, payload):
    """SessionEnd, best effort: an end line and a fold within 0.5 seconds. Nothing depends on it."""
    sid = _sid(payload)
    if not sid or _agent(payload):
        return
    home = _home_of(root)
    if home is None:
        return
    events = tb.session_file(home, sid, "events")
    if not events.exists():
        return
    tb.LOCK_WAIT = 0.3
    _scan_home(home, conf, sid, tb.read_session(home, sid))  # before the end line: a touch after it reopens
    tb.append_line(events, {"e": "end", "at": tb.now_text(), "reason": _str(payload.get("reason"))})
    fold(home, conf, sid, END_BUDGET)


# ---- the sweep -------------------------------------------------------------------------------------------------

def sweep(home, conf, budget=None, current=""):
    """Look at the sessions that have not ended (only the open/ folder is listed): fold one whose conversation file
    grew, end one with no activity for 12 hours (through an end line), leave alone one whose event file changed in
    the last 30 minutes. Then, once a day, the clean-up pass. Returns the number of sessions folded."""
    home = Path(home)
    deadline = None if budget is None else time.monotonic() + max(0.0, budget)
    left = (lambda: None if deadline is None else max(0.0, deadline - time.monotonic()))
    folded = 0
    try:
        markers = sorted(entry.name for entry in os.scandir(str(tb.sessions_dir(home) / "open")))
    except OSError:
        markers = []
    now_real, now = time.time(), tb.now().timestamp()
    for sid in markers:
        if deadline is not None and time.monotonic() > deadline:
            return folded
        if sid == current or not tb.valid_sid(sid):
            continue
        try:  # one record broken by hand never stops the sweep of the others
            folded += _sweep_one(home, conf, sid, now_real, now, left)
        except Exception:
            continue
    try:
        daily(home, conf, deadline)
    except Exception:
        pass
    return folded


def _sweep_one(home, conf, sid, now_real, now, left):
    """The sweep of one open session. Returns the number of folds it made."""
    folded = 0
    events = tb.session_file(home, sid, "events")
    try:
        if now_real - events.stat().st_mtime < QUIET:
            return 0
    except OSError:
        _set_marker(home, sid, False)  # a marker with no event file is left over
        return 0
    rec = tb.read_session(home, sid)
    rec = rec if isinstance(rec, dict) else {}
    ing = rec.get("ingest") if isinstance(rec.get("ingest"), dict) else {}
    offsets = ing.get("files") if isinstance(ing.get("files"), dict) else {}
    main = offsets.get("main") if isinstance(offsets.get("main"), dict) else {}
    try:
        grew = bool(rec.get("transcript")) and os.path.getsize(str(rec["transcript"])) != int(
            main.get("offset") or 0)
    except (OSError, ValueError, TypeError):
        grew = False
    if grew or not rec or rec.get("ended"):
        rec = fold(home, conf, sid, left())
        folded += 1
    if rec.get("ended"):
        return folded
    lines = tb.read_lines(events)
    last = max([str(rec.get("last") or "")] + [str(x.get("at") or "") for x in lines
                                               if x.get("e") in ("start", "stop", "touch")])
    at = _epoch(last)
    if at is None or now - at > IDLE_END:
        tb.append_line(events, {"e": "end", "at": last or tb.now_text(), "reason": "sweep"})
        fold(home, conf, sid, left())
        folded += 1
    return folded


def daily(home, conf, deadline=None):
    """Once a day (marker .gateway/history/pruned): remove planned records older than 7 days with their start
    files, move the files of sessions that ended more than 60 days ago to archive/<YYYY-MM>/ (nothing is deleted),
    and let the page history drop what it no longer needs. A file is skipped by its time before it is opened."""
    home = Path(home)
    marker = tb.history_dir(home) / "pruned"
    today = tb.now_text()[:10]
    try:
        if marker.read_text(encoding="utf-8").strip() == today:
            return
    except OSError:
        pass
    base = tb.sessions_dir(home)
    now_real, now = time.time(), tb.now().timestamp()
    try:
        entries = list(os.scandir(str(base)))
    except OSError:
        entries = []
    for entry in entries:
        if deadline is not None and time.monotonic() > deadline:
            return  # not done: the marker is not written, the pass runs again
        name = entry.name
        if not name.endswith(".json") or not tb.valid_sid(name[:-5]):
            continue
        sid = name[:-5]
        try:
            age = now_real - entry.stat().st_mtime
        except OSError:
            continue
        if age < PLANNED_DAYS * 86400:
            continue
        rec = tb.read_json(entry.path, {}) or {}
        if not isinstance(rec, dict):
            continue
        if rec.get("planned") and not tb.session_file(home, sid, "events").exists():
            _unlink(entry.path)
            _unlink(tb.start_dir(home) / (sid + ".md"))
            continue
        ended = _epoch(rec.get("ended"))
        if ended is None or age < ARCHIVE_DAYS * 86400 or now - ended < ARCHIVE_DAYS * 86400:
            continue
        month = (str(rec.get("last") or rec.get("ended")))[:7]
        dest = base / "archive" / month
        try:
            dest.mkdir(parents=True, exist_ok=True)
            for kind in ("json", "events", "usage"):
                src = tb.session_file(home, sid, kind)
                if src.exists():
                    os.replace(str(src), str(dest / src.name))
        except OSError:
            continue
        _set_marker(home, sid, False)
    try:
        import history
        history.prune(home, conf)
    except Exception:
        pass
    try:
        tb.write_atomic(marker, today + "\n")
    except OSError:
        pass


# ---- records under a folder ------------------------------------------------------------------------------------

def _record_dirs(home):
    base = tb.sessions_dir(home)
    dirs = [base]
    arch = base / "archive"
    if arch.is_dir():
        dirs += sorted(p for p in arch.iterdir() if p.is_dir())
    return dirs


def _sids_in(folder):
    out = set()
    try:
        names = os.listdir(str(folder))
    except OSError:
        return out
    for name in names:
        for suffix in (".json", ".events.jsonl", ".usage.jsonl"):
            if name.endswith(suffix) and tb.valid_sid(name[:-len(suffix)]):
                out.add(name[:-len(suffix)])
    return out


def _record_folder(folder, sid):
    rec = tb.read_json(Path(folder) / (sid + ".json"), {}) or {}
    if isinstance(rec, dict) and rec.get("folder"):
        return str(rec["folder"])
    for line in tb.read_lines(Path(folder) / (sid + ".events.jsonl")):
        if _str(line.get("cwd")):
            return line["cwd"]
    return ""


def remove_under(home, tops):
    """Delete every session record (live and archived) whose folder lies under one of `tops`, and drop the file
    paths under them from the records that stay. Returns the number of sessions removed."""
    if home is None or not tops:
        return 0
    home = Path(home)
    removed = 0
    for folder in _record_dirs(home):
        for sid in sorted(_sids_in(folder)):
            where = _record_folder(folder, sid)
            if where and tb.hit(where, tops):
                for suffix in (".json", ".events.jsonl", ".usage.jsonl", ".lock"):
                    _unlink(folder / (sid + suffix))
                _set_marker(home, sid, False)
                removed += 1
            else:
                _scrub(home, folder, sid, tops)
    return removed


def _drop_paths(home, src, tops):
    """Rewrite a usage or event file without its file and touch rows whose path lies under one of `tops`. When a
    dropped path lies in a never folder, one never row (usage) or line (events) takes its place. Returns True when
    such a path was dropped."""
    rows = tb.read_lines(src)
    keep = [r for r in rows if not (r.get("path") and r.get("k", r.get("e")) in ("file", "touch")
                                     and tb.hit(_abs(home, r["path"]), tops))]
    if len(keep) == len(rows):
        return False
    never_tops = tb.scope()["never"]
    never = any(tb.hit(_abs(home, r["path"]), never_tops) for r in rows if r not in keep)
    if never:
        keep.append({"k": "never"} if src.name.endswith(".usage.jsonl") else {"e": "never", "at": tb.now_text()})
    tb.write_atomic(src, "".join(json.dumps(r, ensure_ascii=False, sort_keys=True) + "\n" for r in keep))
    return never


def _scrub(home, folder, sid, tops):
    """Remove the paths under `tops` from one record that stays: its usage rows, its touch lines, its files. Each
    file is checked on its own: a path may be in the usage or event file before any fold put it in files."""
    never = False
    for suffix in (".usage.jsonl", ".events.jsonl"):
        never = _drop_paths(home, Path(folder) / (sid + suffix), tops) or never
    path = Path(folder) / (sid + ".json")
    rec = tb.read_json(path, {}) or {}
    files = rec.get("files") if isinstance(rec, dict) else None
    if not isinstance(files, dict):
        return
    never = never or any(tb.hit(_abs(home, k), tb.scope()["never"]) for k in files)
    if not never and not any(tb.hit(_abs(home, k), tops) for k in files):
        return
    rec["files"] = {k: v for k, v in files.items() if not tb.hit(_abs(home, k), tops)}
    if never:
        rec["never_seen"], rec["title"] = True, ""
    tb.write_atomic(path, json.dumps(rec, ensure_ascii=False, sort_keys=True, indent=1) + "\n")


# ---- hg-tool thread sessions ---------------------------------------------------------------------------------

def _last_part(folder):
    folder = str(folder or "").replace("\\", "/").rstrip("/")
    return folder.rsplit("/", 1)[-1] if folder else ""


def _row_line(conf, row):
    return tb.text(conf)["R9"].format(date=row["date"], title=row["title"], folder=row["folder"] or "-",
                                      files=row["files"])


def _rows(home, conf, days):
    today = tb.now().date()
    since = (today - datetime.timedelta(days=days)).isoformat()
    oldest = time.time() - (days + 2) * 86400
    dirs = _record_dirs(home) if days > ARCHIVE_DAYS else [tb.sessions_dir(home)]
    sc = tb.scope()
    untitled = tb.text(conf)["untitled"]
    rows = []
    for folder in dirs:
        try:
            entries = list(os.scandir(str(folder)))
        except OSError:
            continue
        for entry in entries:
            if not entry.name.endswith(".json") or not tb.valid_sid(entry.name[:-5]):
                continue
            try:
                if entry.stat().st_mtime < oldest:
                    continue
            except OSError:
                continue
            rec = tb.read_json(entry.path, {})
            sid = entry.name[:-5]
            if not isinstance(rec, dict) or rec.get("id") != sid or rec.get("planned"):
                continue
            if rec.get("kind") in ("sdk", "scheduled") or rec.get("never_seen"):
                continue
            if rec.get("folder") and tb.left_out(str(rec["folder"]), sc):
                continue
            last = str(rec.get("last") or rec.get("started") or "")
            if last[:10] < since:
                continue
            threads = list(rec.get("threads") or [])
            for tid in tb.session_marks(home, sid)[0]:
                if tid not in threads:
                    threads.append(tid)
            rows.append({"id": sid, "date": last[:10], "last": last, "kind": str(rec.get("kind") or "unknown"),
                         "threads": threads, "files": len(rec.get("files") or {}),
                         "folder": tb.safe(_last_part(rec.get("folder_shown") or rec.get("folder"))),
                         "title": tb.safe(rec.get("title") or "") or untitled})
    rows.sort(key=lambda r: r["id"])
    rows.sort(key=lambda r: r["last"], reverse=True)
    return rows


def _queue(home, conf):
    untitled = tb.text(conf)["untitled"]
    rows = []
    for item in tb.no_thread_sessions(home, tb.now().date()):
        rows.append({"id": item["session"], "date": item["date"], "last": item["last"], "kind": "interactive",
                     "threads": [], "files": item["files"], "folder": tb.safe(_last_part(item["folder"])),
                     "title": tb.safe(item["title"]) or untitled})
    return rows


def cmd_sessions(home, conf, argv):
    import gate
    opts, positional = gate.parse(argv, ("--days", "--dismiss", "--by", "--session"),
                                  flags=("--no-thread", "--json", "--sweep"))
    if positional:
        raise tb.Usage("sessions takes no positional argument")
    by = opts.get("--by", "agent")
    if by not in ("person", "agent"):
        raise tb.Usage("--by is person or agent")
    if opts.get("--sweep"):
        print("swept\t%d" % sweep(home, conf, 10.0, current=tb.session_id(opts.get("--session"))))
        return 0
    if "--dismiss" in opts:
        sid = opts["--dismiss"]
        if not tb.valid_sid(sid):
            raise tb.Usage("--dismiss needs a session id")
        if by != "person":
            raise tb.Refusal("person", [tb.text(conf)["W4"]])
        events = tb.session_file(home, sid, "events")
        if not events.exists() and not tb.session_file(home, sid).exists():
            raise tb.Refusal("unknown_session", detail="no record of the session %s" % sid)
        tb.append_line(events, {"e": "dismiss", "at": tb.now_text()})
        fold(home, conf, sid, 0.5)
        print("dismissed\t%s" % sid)
        print("say\t%s" % tb.text(conf)["R10"])
        return 0
    try:
        days = int(opts.get("--days", "30"))
    except ValueError:
        raise tb.Usage("--days needs a whole number")
    if days < 0:
        raise tb.Usage("--days needs a whole number")
    rows = _queue(home, conf) if opts.get("--no-thread") else _rows(home, conf, days)
    if opts.get("--json"):
        out = [{"id": r["id"], "date": r["date"], "kind": r["kind"], "threads": r["threads"], "files": r["files"],
                "folder": r["folder"], "title": r["title"], "line": _row_line(conf, r)} for r in rows]
        print(json.dumps({"sessions": out}, ensure_ascii=False))
        return 0
    for r in rows:
        print("session\t%s\t%s\t%s\t%s\t%d\t%s\t%s" % (r["id"], r["date"], r["kind"], ",".join(r["threads"]) or "-",
                                                        r["files"], r["folder"] or "-", r["title"]))
    return 0


# ---- hg-tool thread scope --------------------------------------------------------------------------------------

def _native(path):
    """A path as Windows Python can open it: Git Bash hands over /d/x or /tmp/x as typed (hg-tool turns argument
    rewriting off for thread)."""
    import scan
    return scan.native_path(str(path).strip())


def _forms(path, home, session, conf=None, never=False, check=True):
    """The stored forms of a path a scope command names; '.' is the folder of the session the command runs in.
    A folder that is not on the disk: refused for the never list (a never line cannot be removed), else a note line
    and R16, so a mistyped path is visible. A value that ends in * is not checked, nor one that is taken off a list
    (check=False)."""
    path = str(path).strip()
    if path in (".", "./"):
        path = tb.session_folder(home, session)
    path = _native(path)
    if check and not path.endswith("*") and not os.path.isdir(path):
        shown = tb.safe(tb.norm_folder(os.path.abspath(path)), 200)
        words = tb.text(conf or {})
        if never:
            raise tb.Refusal("no_such_folder", [words["R17"].format(path=shown)])
        print("note\tno_such_folder\t%s" % shown)
        print("say\t%s" % words["R16"].format(path=shown))
    return tb.folder_forms(path)


def _add(sc, tag, forms):
    for form in forms:
        if form not in sc[tag]:
            sc[tag].append(form)


def _distinct(values):
    """How many folders a list of scope lines names: a folder stored as given and as resolved counts once."""
    out = set()
    for value in values:
        star = "*" if value.endswith("*") else ""
        out.add(tb.folder_forms(value[:-1] if star else value)[-1] + star)
    return len(out)


def _write(sc):
    if not tb.write_scope(sc):
        raise tb.Refusal("other", detail="the scope file could not be written")


def cmd_scope(home, conf, argv):
    import gate
    opts, positional = gate.parse(argv, ("--by", "--session"), repeated=("--exclude", "--never"),
                                  flags=("--json", "--exclude-none", "--never-none"))
    sub = positional[0] if positional else "show"
    args = positional[1:]
    words = tb.text(conf)
    if sub not in ("show", "home", "linked", "link", "unlink", "all", "exclude", "include", "never"):
        raise tb.Usage("unknown scope command '%s'" % sub)
    by = opts.get("--by", "agent")
    if by not in ("person", "agent"):
        raise tb.Usage("--by is person or agent")
    session = tb.session_id(opts.get("--session"))
    if sub == "show":
        if args:
            raise tb.Usage("scope show takes no path")
        sc = tb.scope()
        if opts.get("--json"):
            print(json.dumps(sc, ensure_ascii=False, sort_keys=True))
            return 0
        print("mode\t%s" % (sc["mode"] or "-"))
        print("home\t%s" % (sc["home"] or "-"))
        for tag in tb.SCOPE_TAGS:
            for value in sc[tag]:
                print("%s\t%s" % (tag, value))
        return 0
    needs_path = sub in ("home", "link", "unlink", "exclude", "include", "never")
    if needs_path and len(args) != 1:
        raise tb.Usage("scope %s needs one path" % sub)
    if not needs_path and args:
        raise tb.Usage("scope %s takes no path" % sub)
    if sub == "all":
        if not (opts.get("--exclude") or opts.get("--exclude-none")) or (opts.get("--exclude")
                                                                         and opts.get("--exclude-none")):
            raise tb.Usage("scope all needs the folders to leave out: --exclude <path>... or --exclude-none")
        if not (opts.get("--never") or opts.get("--never-none")) or (opts.get("--never") and opts.get("--never-none")):
            raise tb.Usage("scope all needs the folders never to record: --never <path>... or --never-none")
    if tb.data_dir() is None:
        raise tb.Refusal("no_data", detail="HG_RECORD_DATA is not set, so there is nowhere to keep the scope")
    if by != "person":
        raise tb.Refusal("person", [words["W4"]])
    sc = tb.scope()
    path = args[0] if args else ""

    if sub == "home":
        if path in (".", "./"):
            target = kr.kit_root()
        else:
            target = Path(os.path.abspath(_native(path)))
        if not tb.is_hg_folder(target):
            raise tb.Refusal("not_hg", detail="%s is not an hg folder" % target)
        if tb.never_hit(str(target), sc):
            raise tb.Refusal("never", [words["R7"]])
        import solo
        sc["home"] = tb.folder_forms(str(target))[0]
        _write(sc)
        print("home\t%s" % sc["home"])
        if not solo.is_personal(target):
            print("say\t%s" % words["R14"])
        if solo.sync_root(target):
            print("say\t%s" % words["R15"])
        return 0
    if sub == "linked":
        sc["mode"] = "linked"
        _write(sc)
        print("mode\tlinked")
        print("say\t%s" % words["R11"])
        return 0
    if sub in ("link", "all") and not sc["home"]:
        raise tb.Refusal("no_home", [words["R13"]])
    if sub == "link":
        forms = _forms(path, home, session, conf)
        if tb.hit(forms[0].rstrip("*"), sc["never"]):
            raise tb.Refusal("never", [words["R7"]])
        _add(sc, "link", forms)
        if not sc["mode"]:
            sc["mode"] = "linked"
        _write(sc)
        print("link\t%s" % forms[0])
        print("rule\tallow\tBash(hg-tool thread *)")
        print("rule\task\tBash(hg-tool thread scope *)")
        print("say\t%s" % words["R5"].format(path=tb.safe(forms[0], 200)))
        return 0
    if sub == "unlink":
        forms = _forms(path, home, session, check=False)
        sc["link"] = [v for v in sc["link"] if v not in forms]
        _write(sc)
        print("unlinked\t%s" % forms[0])
        return 0
    if sub == "include":
        forms = _forms(path, home, session, check=False)
        if tb.hit(forms[0].rstrip("*"), sc["never"]):
            raise tb.Refusal("never", [words["R7"]])
        sc["exclude"] = [v for v in sc["exclude"] if v not in forms]
        _write(sc)
        print("included\t%s" % forms[0])
        return 0
    if sub == "all":
        new = []
        for tag in ("never", "exclude"):
            for item in opts.get("--" + tag) or []:
                forms = _forms(item, home, session, conf, never=tag == "never")
                _add(sc, tag, forms)
                new += forms
        sc["mode"] = "all"
        _write(sc)
        removed = remove_under(home, new)
        print("mode\tall")
        for tag in ("never", "exclude"):
            for value in sc[tag]:
                print("%s\t%s" % (tag, value))
        print("removed\t%d" % removed)
        print("say\t%s" % words["R4"].format(n=_distinct(sc["never"] + sc["exclude"])))
        return 0
    # exclude, never
    forms = _forms(path, home, session, conf, never=sub == "never")
    _add(sc, sub, forms)
    _write(sc)
    removed = remove_under(home, forms)
    if sub == "exclude":
        print("excluded\t%s" % forms[0])
        print("removed\t%d" % removed)
        print("say\t%s" % words["R2"].format(n=removed))
    else:
        print("never\t%s" % forms[0])
        print("removed\t%d" % removed)
        print("say\t%s" % words["R6"].format(path=tb.safe(forms[0], 200)))
    return 0


# ---- the hook entry outside an hg folder -----------------------------------------------------------------------

def hook(event, raw):
    """record.py hook start|stop|end: what bin/hg-tool runs in a recorded folder that is not an hg folder (the bash
    gate in record-gate.sh decided that). Returns the text to print: only for start, and only when the session was
    recorded and a person is there."""
    try:
        payload = json.loads(raw) if raw.strip() else {}
    except ValueError:
        payload = {}
    if not isinstance(payload, dict):
        payload = {}
    home = os.environ.get("HG_HOME", "").strip()
    if not home or not tb.is_hg_folder(home):
        return ""
    home = Path(home)
    root = (os.environ.get("HG_RECORD_ROOT", "").strip() or os.environ.get("CLAUDE_PROJECT_DIR", "").strip()
            or _str(payload.get("cwd")) or os.getcwd())
    data = tb.data_dir()
    if data is not None:
        try:
            (data / "beat").mkdir(parents=True, exist_ok=True)  # record-gate.sh writes there with builtins only
        except OSError:
            pass
    conf = kr.load_conf(home)
    if event == "start":
        recorded, extra = _start(root, conf, payload)
        if not recorded or not tb.attended():
            return ""
        return "\n".join([tb.OUTSIDE_HEAD, tb.THREAD_RULE] + (["", extra] if extra else []))
    if event == "stop":
        on_stop(root, conf, payload)
    elif event == "end":
        on_end(root, conf, payload)
    return ""


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if len(argv) != 2 or argv[0] != "hook":
        print("usage: record.py hook start|stop|end   (the sessions and scope commands run through hg-tool thread)",
              file=sys.stderr)
        return 0
    try:
        kr.stdio_utf8()
        raw = "" if sys.stdin is None or sys.stdin.isatty() else sys.stdin.buffer.read(65536).decode("utf-8",
                                                                                                    "replace")
    except Exception:
        raw = ""
    out = ""
    sink = io.StringIO()
    try:
        with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
            out = hook(argv[1], raw)
    except Exception:
        out = ""
    if out:
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())

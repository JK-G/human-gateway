#!/usr/bin/env python3
"""thread_surface.py - the threads section of today-data: what DASHBOARD.md, /hg:today and /hg:dayend show of the
threads, built from thread_base alone.

Reads cards, logs and session records through thread_base and writes nothing but the cache of the queue of sessions
with no thread (thread_base.no_thread_sessions): no reconcile, no log line, so a Stop hook that renders the
dashboard changes no thread. Every title, next step and folder goes through thread_base.safe before it sits in a
sentence. No token count, no time, no cost and no count per day or per person:
dates only, never "n days ago", so the section is the same for the same files.
"""
import datetime
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import thread_base as tb  # noqa: E402

LATEST = 10
NO_THREAD_SHOWN = 5
THREADS_EMPTY = {"open": 0, "latest": [], "no_thread_count": 0, "no_thread_line": "", "no_thread": []}


def empty():
    """A fresh copy of THREADS_EMPTY: a caller may change what it gets."""
    return {k: (list(v) if isinstance(v, list) else v) for k, v in THREADS_EMPTY.items()}


def last_part(folder):
    """The last part of a folder path, for a sentence: never the whole path."""
    parts = [p for p in str(folder or "").replace("\\", "/").split("/") if p]
    return parts[-1] if parts else ""


def local_date(stamp, tzname):
    """The day of a log time in the folder's zone. A log time is UTC ('...Z'); a date alone, a time that does not
    parse, or a zone this machine cannot load (Windows has no zone database without tzdata) keeps its first ten
    characters, which is the UTC day."""
    stamp = str(stamp or "")
    if len(stamp) <= 10 or not tzname or tzname.upper() == "UTC":
        return stamp[:10]
    try:
        from zoneinfo import ZoneInfo
        moment = datetime.datetime.strptime(stamp[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=datetime.timezone.utc)
        return moment.astimezone(ZoneInfo(tzname)).date().isoformat()
    except Exception:
        return stamp[:10]


def thread_row(row, conf, t, polish):
    title = tb.safe(row.get("title") or row.get("id") or "")
    stage = row.get("stage") if row.get("stage") in tb.STAGES else "now"
    stage_name = tb.STAGE_NAMES[polish][stage]
    date = local_date(row.get("last") or row.get("created"), conf.get("TIMEZONE", "UTC"))
    nxt = tb.safe(row.get("next") or "")
    fill = {"title": title, "stage": stage_name, "next": nxt, "date": date}
    return {"id": row["id"], "title": title, "stage": stage, "stage_name": stage_name, "date": date, "next": nxt,
            "path": "%s/threads/%s.md" % (tb.vault(conf), row["id"]),
            "line": (t["T1a"] if nxt else t["T1b"]).format(**fill)}


def session_row(row, t):
    title = tb.safe(row.get("title") or "") or t["untitled"]
    folder = tb.safe(last_part(row.get("folder")))
    date = str(row.get("date") or "")[:10]
    try:
        files = int(row.get("files") or 0)
    except (TypeError, ValueError):
        files = 0
    return {"session": str(row.get("session") or ""), "date": date, "title": title, "folder": folder,
            "files": files, "line": t["R9"].format(date=date, title=title, folder=folder, files=files)}


def queue(root, day, t):
    """The sessions with no thread, apart from the thread list: a session record that a newer or older fold wrote
    differently, or one edited by hand, costs only the queue, never the live threads. A row that cannot be shown is
    left out of the five shown, but still counts."""
    try:
        rows = tb.no_thread_sessions(root, day)
    except Exception:
        return 0, []
    shown = []
    for row in rows:
        if len(shown) >= NO_THREAD_SHOWN:
            break
        try:
            shown.append(session_row(row, t))
        except Exception:
            continue
    return len(rows), shown


def summary(root, conf, day):
    """The threads key of today-data. day is a datetime.date (today in the folder's zone, or KIT_TODAY)."""
    polish = tb.is_polish(conf)
    t = tb.TEXT[polish]
    live = [r for r in tb.index(root, conf) if r.get("stage") in tb.LIVE]
    latest = []
    for row in live:
        if len(latest) >= LATEST:
            break
        try:
            latest.append(thread_row(row, conf, t, polish))
        except Exception:
            continue
    n, shown = queue(root, day, t)
    return {"open": len(live),
            "latest": latest,
            "no_thread_count": n,
            "no_thread_line": t["R8"].format(n=n) if n else "",
            "no_thread": shown}

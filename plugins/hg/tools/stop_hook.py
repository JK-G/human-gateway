#!/usr/bin/env python3
"""stop_hook.py - the Stop hook: the session record notes the turn, then DASHBOARD.md is refreshed.

Usage: hg-tool stop   (Stop hook; the payload JSON on stdin)
Prints nothing at all and always exits 0: text from a Stop hook would continue the session's loop. Each step runs
in its own try, so a recording bug never stops the dashboard, and neither ever disturbs the session.
"""
import contextlib
import io
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_registry as kr  # noqa: E402


def main():
    kr.stdio_utf8()
    try:
        raw = sys.stdin.buffer.read(65536).decode("utf-8", "replace")
    except Exception:
        raw = ""
    sink = io.StringIO()
    try:
        with contextlib.redirect_stdout(sink), contextlib.redirect_stderr(sink):
            try:
                payload = json.loads(raw)
            except ValueError:
                payload = {}
            if not isinstance(payload, dict):
                payload = {}
            try:
                import record
                root = kr.kit_root()
                record.on_stop(root, kr.load_conf(root), payload)
            except Exception:
                pass
            try:
                import dashboard
                dashboard.refresh()
            except Exception:
                pass
    except Exception:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())

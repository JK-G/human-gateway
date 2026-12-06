#!/usr/bin/env python3
"""threads.py - the dispatcher of hg-tool thread <subcommand>: the person's threads, their log and the session record.

Usage: hg-tool thread <subcommand> [args]
  new find log attach state stage sub rename alias set merge   write commands      (thread_store.py)
  list show brief start                                         read commands       (thread_view.py)
  sessions scope                                                sessions and scope  (record.py)
  undo depends forget                                           undo at the source  (thread_undo.py)

Each subcommand is the function cmd_<subcommand>(home, conf, argv) -> int of its module, imported only when called.
Output is tab-separated machine lines, then say<TAB><sentence> lines to copy word for word and in order.
Exit 0: done. Exit 1: refused, with refused<TAB><reason> before the say lines. Exit 2: wrong command line (message on
stderr, prefixed thread: ). Exit 3: the subcommand's module is not built.

The dispatcher resolves home (thread_base.home()); scope is the one subcommand that runs without one. It applies the
never rule before every subcommand that may write (a session started in a folder that is never recorded writes
nothing), asks for --by person when the session's folder is not recorded at all (left out, or never linked), and holds the lock of the home around every subcommand but scope and sessions, so that the load, the check
and the writes of one command are one step.
"""
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_registry as kr  # noqa: E402

ROUTES = {}
for _module, _names in (("thread_store", "new find log attach state stage sub rename alias set merge"),
                        ("thread_view", "list show brief start"),
                        ("record", "sessions scope"),
                        ("thread_undo", "undo depends forget")):
    for _name in _names.split():
        ROUTES[_name] = _module

NO_NEVER_CHECK = ("scope", "sessions", "list", "show", "brief", "find", "depends")  # they write nothing to a thread
NO_LOCK = ("scope", "sessions")
RECORD_FREE = ("start",)  # prints a command; writes no title, summary or folder of the session's folder


def by_person(argv):
    """True when the command line carries --by person (the person asked for this change in their own words)."""
    return any(a == "--by" and b == "person" for a, b in zip(argv, argv[1:]))


def folder_recorded(home, folder):
    """False when the session runs in a folder that is not recorded (left out, or outside every recorded folder):
    there a write command acts only on the person's own request."""
    import thread_base as tb
    return tb.recorded(folder, hg_folder=not tb.outside(home, folder))[0]
BUSY = "another hg-tool thread command is still running; run this command again"


def usage():
    lines = ["usage: hg-tool thread <subcommand> [args]"]
    for module in ("thread_store", "thread_view", "record", "thread_undo"):
        lines.append("  %s" % " ".join(name for name, mod in ROUTES.items() if mod == module))
    print("\n".join(lines), file=sys.stderr)
    return 2


def handler(sub):
    """The cmd_<sub> function of the subcommand's module. ImportError when the module is not built."""
    module = __import__(ROUTES[sub])
    func = getattr(module, "cmd_%s" % sub, None)
    if func is None:
        raise ImportError("%s has no cmd_%s" % (ROUTES[sub], sub))
    return func


def run(sub, argv):
    import thread_base as tb
    home = tb.home()
    if home is None and sub != "scope":
        print("refused\tsetup")
        return 1
    conf = kr.load_conf(home) if home is not None else dict(kr.DEFAULTS)
    if sub not in NO_NEVER_CHECK:
        here = tb.session_folder(home, tb.session_id())
        tb.guard_never(conf, here)
        if sub not in RECORD_FREE and not by_person(argv) and not folder_recorded(home, here):
            raise tb.Refusal("person", [tb.text(conf)["W4"]])
    if sub in NO_LOCK:
        return call(sub, home, conf, argv)
    with tb.lock(home) as held:
        if not held:
            raise tb.Refusal("busy", detail=BUSY)
        return call(sub, home, conf, argv)


def call(sub, home, conf, argv):
    try:
        func = handler(sub)
    except ImportError:
        print("thread: '%s' is not built yet" % sub, file=sys.stderr)
        return 3
    return int(func(home, conf, argv) or 0)


def main(argv=None):
    kr.stdio_utf8()
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] not in ROUTES:
        if argv and argv[0] not in ("-h", "--help", "help"):
            print("thread: unknown subcommand '%s'" % argv[0], file=sys.stderr)
        return usage()
    sub, rest = argv[0], argv[1:]
    import gate
    import thread_base as tb
    try:
        return run(sub, rest)
    except (tb.Usage, gate.Usage) as exc:
        print("thread: %s" % exc, file=sys.stderr)
        return 2
    except tb.Refusal as exc:
        for line in exc.lines:
            print(line)
        print("refused\t%s" % exc.reason)
        for say in exc.says:
            print("say\t%s" % say)
        if exc.detail:
            print(exc.detail, file=sys.stderr)
        return 1
    except (gate.Refused, OSError) as exc:
        print("refused\tother")
        print(str(exc) or exc.__class__.__name__, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

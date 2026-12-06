#!/usr/bin/env python3
"""doctor.py - health check for a department workspace and the tools it needs.

Usage: hg-tool doctor [--root DIR]
Output: LEVEL<TAB>check<TAB>message, level OK, WARN or ERROR. Exit: 0 no errors, 1 at least one ERROR.

A personal folder (solo.py), and a folder with no .claude/hg.json yet, get the personal check set: a missing git
is a warning, gh is not looked for, and nothing about the messenger, the scanner copy, the marketplace or gates is
checked. A personal folder also gets a mode line, and the two nodes it has under their own ids.
"""
import hashlib
import json
import os
import shutil
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gate  # noqa: E402
import kit_registry as kr  # noqa: E402
import solo  # noqa: E402

REQUIRED_IGNORES = ("vault/daily/", "intake/", "vault/raw/", "vault/inbox/", "DASHBOARD.md", ".gateway/", ".claude/state/",
                    ".claude/settings.local.json", "CLAUDE.local.md", "vault/threads/")
NO_GIT_PERSONAL = "not found. Nothing in this folder needs it today."
TEMPLATE_SETTINGS = Path(__file__).resolve().parent.parent / "templates" / "workspace" / ".claude" / "settings.json"
JOURNAL_STALE_DAYS = 14


class Findings:
    def __init__(self):
        self.errors = 0

    def add(self, level, check, message):
        print("%s\t%s\t%s" % (level, check, message))
        if level == "ERROR":
            self.errors += 1


def check_programs(f, personal=False):
    f.add("OK", "python", "%d.%d" % sys.version_info[:2])
    if personal:
        if shutil.which("git"):
            f.add("OK", "git", "found")
        else:
            f.add("WARN", "git", NO_GIT_PERSONAL)
        return
    for name, level, message in (
            ("git", "ERROR", "not found, every department repo needs it. Run /hg:setup."),
            ("gh", "WARN", "not found. Needed only if git cannot sign in to GitHub by itself: then run /hg:setup.")):
        if shutil.which(name):
            f.add("OK", name, "found")
        else:
            f.add(level, name, message)


def find_git_bash():
    """Claude Code's own setting first, then next to git, then the installer's default folders."""
    candidates = [os.environ.get("CLAUDE_CODE_GIT_BASH_PATH") or ""]
    git = shutil.which("git")
    if git:  # git.exe sits in Git/cmd, Git/bin or Git/mingw64/bin
        candidates += [str(parent / "bin" / "bash.exe") for parent in list(Path(git).resolve().parents)[:3]]
    for var, tail in (("ProgramFiles", "Git"), ("ProgramFiles(x86)", "Git"), ("LOCALAPPDATA", "Programs/Git")):
        if os.environ.get(var):
            candidates.append(str(Path(os.environ[var]) / tail / "bin" / "bash.exe"))
    return next((c for c in candidates if c and Path(c).is_file()), None)


def check_git_bash(f):
    if os.name != "nt":
        return
    if find_git_bash():
        f.add("OK", "git-bash", "found")
    else:
        f.add("ERROR", "git-bash", "not found, the plugin's tools and hooks need it. Install Git for Windows or run /hg:setup.")


def check_config(f, root):
    path = root.joinpath(*kr.CONFIG_PARTS)
    if not path.is_file():
        f.add("ERROR", "config", ".claude/hg.json is missing. Run /hg:setup in this folder.")
        return None
    try:
        conf = kr.load_conf(root, strict=True)
    except kr.RegistryError as exc:
        f.add("ERROR", "config", str(exc))
        return None
    if conf["SCHEMA_VERSION"] != str(kr.EXPECTED_SCHEMA_VERSION):
        f.add("ERROR", "config", "schemaVersion %s, the plugin expects %d. Run /hg:setup --update."
              % (conf["SCHEMA_VERSION"], kr.EXPECTED_SCHEMA_VERSION))
    else:
        f.add("OK", "config", "schemaVersion %s" % conf["SCHEMA_VERSION"])
    return conf


def check_layout(f, root, conf):
    vault = root / conf["VAULT_DIR"]
    for rel in ("wiki", "raw"):
        if (vault / rel).is_dir():
            f.add("OK", "vault/" + rel, "present")
        else:
            f.add("ERROR", "vault/" + rel, "folder is missing. Run /hg:setup.")
    try:
        f.add("OK", "schema", "%d page types" % len(kr.load_registry(root, conf)["types"]))
    except kr.RegistryError as exc:
        f.add("ERROR", "schema", str(exc))


def check_gitignore(f, root):
    path = root / ".gitignore"
    text = path.read_text(encoding="utf-8", errors="replace") if path.is_file() else ""
    missing = [entry for entry in REQUIRED_IGNORES if entry not in text]
    if missing:
        f.add("WARN", "gitignore", "not ignored yet: %s. They could reach git." % ", ".join(missing))
    else:
        f.add("OK", "gitignore", "personal and generated files are ignored")


def check_raw(f, root, conf, personal=False):
    """A person's own files: none tracked, vault/raw/ ignored, and how many are here (5.12). In a personal folder git
    is asked only when the folder has a repository of its own."""
    import raw_ref  # imported here: only this check needs it
    vault = conf["VAULT_DIR"].strip("/")
    if personal:
        if solo.repo_dir(root) is not None and solo.git_usable():
            check_raw_git(f, root, conf, vault)
        rows = raw_ref.raw_files(root, conf)
        cited = raw_ref.cited(root, conf)
        uncited = sum(1 for ref, _ in rows if not ref or ref not in cited)
        f.add("OK", "raw", "%d source file(s) in this folder. hg makes no copy of them. %d of them %s no page yet."
              % (len(rows), uncited, "has" if uncited == 1 else "have"))
        return
    inside = gate.git(root, "rev-parse", "--is-inside-work-tree")
    if inside is None or inside.returncode != 0:
        f.add("WARN", "raw", "this folder is not a git repository, so whether a raw file is kept out of git was not checked. Run /hg:setup.")
    else:
        check_raw_git(f, root, conf, vault)
    rows = raw_ref.raw_files(root, conf)
    cited = raw_ref.cited(root, conf)
    here = {ref for ref, _ in rows if ref}
    uncited = sum(1 for ref, _ in rows if not ref or ref not in cited)
    f.add("OK", "raw", "%d source file(s) on this computer, outside git, with no backup. %d of them are not cited by any "
          "page yet." % (len(rows), uncited))
    away = len(cited - here)
    if away:
        f.add("OK", "raw", "%d reference(s) in tracked pages point to sources that are not on this computer. They stay "
              "with whoever brought them in." % away)


def check_raw_git(f, root, conf, vault):
    listed = gate.git(root, "ls-files", "-z")
    tracked = [p for p in (listed.stdout.split("\0") if listed and listed.returncode == 0 else []) if p and kr.is_private(p, conf)]
    if tracked:
        f.add("ERROR", "raw", "%d file(s) in a folder that must stay out of git are tracked by git. Tell the person "
              "who maintains this repository before anything else is published." % len(tracked))
    if not gate.is_ignored(root, "%s/raw/x/meetings/x.md" % vault):
        f.add("ERROR", "raw", "%s/raw/ is not ignored by git here, so a raw file could be committed. Run /hg:setup." % vault)


def check_mode(f, root):
    """A personal folder: never committed to, and where it lies."""
    head = None
    if solo.repo_dir(root) is not None and solo.git_usable():
        head = gate.git(root, "rev-parse", "-q", "--verify", "HEAD")
    if head is not None and head.returncode == 0:
        f.add("ERROR", "mode", "this personal folder holds a change history that hg did not make. Tell whoever set it "
              "up before anything else.")
    else:
        f.add("OK", "mode", "personal: one person's own folder. hg sends nothing from it.")
    if solo.sync_root(root):
        f.add("WARN", "place", "this folder lies under a folder this computer copies to a cloud service. hg sends "
              "nothing, but the files are not only on this computer.")
    if solo.repo_above(root) is not None:
        f.add("WARN", "place", "this folder lies inside another folder that has its own change history. hg does not use it.")


def check_marketplace(f, root):
    try:
        data = json.loads((root / ".claude" / "settings.json").read_text(encoding="utf-8-sig"))
        known = data.get("extraKnownMarketplaces") or {}
    except (OSError, ValueError, AttributeError):
        known = {}
    if isinstance(known, dict) and known.get("human-gateway"):
        f.add("OK", "marketplace", "configured in .claude/settings.json")
    else:
        f.add("WARN", "marketplace", "no marketplace in .claude/settings.json, so the next person cannot install the plugin from this repo")


def check_permissions(f, root, personal=False):
    """The template's deny rules, and its ask rule: Claude Code asks the person before hg-tool publish commit runs. A
    personal folder also asks before its control files change (solo.PERSONAL_ASK)."""
    template = json.loads(TEMPLATE_SETTINGS.read_text(encoding="utf-8"))["permissions"]
    if personal:
        template["ask"] = template.get("ask", []) + solo.PERSONAL_ASK
    try:
        have = json.loads((root / ".claude" / "settings.json").read_text(encoding="utf-8-sig"))["permissions"]
    except (OSError, ValueError, KeyError, TypeError):
        have = {}
    clean = True
    for kind in ("deny", "ask"):
        rules = have.get(kind) if isinstance(have, dict) else None
        missing = [rule for rule in template.get(kind, []) if not isinstance(rules, list) or rule not in rules]
        if missing:
            clean = False
            f.add("WARN", "permissions", "%s rules missing from .claude/settings.json: %s. Run hg-tool setup to add them."
                  % (kind, ", ".join(missing)))
    if clean:
        f.add("OK", "permissions", "deny and ask rules are in .claude/settings.json")


def file_hash(path):
    return hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def check_scanner(f, root):
    copy = root / ".github" / "hg" / "scan.py"
    if not copy.is_file():
        f.add("WARN", "scanner", ".github/hg/scan.py is missing, so CI cannot scan this repo. Run hg-tool setup.")
    elif file_hash(copy) != file_hash(Path(__file__).resolve().parent / "scan.py"):
        f.add("WARN", "scanner", ".github/hg/scan.py differs from the plugin's scanner. Run /hg:setup --update.")
    else:
        f.add("OK", "scanner", "the copy CI uses matches the plugin")


def check_notify(f, root):
    """The messenger's notifier: its workflow and copies, then, when a messenger is declared, the secret by name and
    the last run, through gh (notify.checks)."""
    import notify  # imported here: only this check needs it
    for level, check, message in notify.checks(root):
        f.add(level, check, message)


def check_nodes(f, root, personal=False):
    """One English line per node other than the messenger (check_notify covers it), then what nodes.* gets wrong.
    Offline: check_notify already asked gh about the secret, and the messenger's line is not printed here. A personal
    folder's two nodes are printed under their own ids."""
    import nodes  # imported here: only this check needs it
    if personal:
        for node in nodes.collect(root, online=False, polish=False, personal=True):
            f.add("OK", node["id"], node["line"])
        return
    for node in nodes.collect(root, online=False, polish=False, personal=False):
        if node["id"] != "messenger":
            f.add("OK", "node", node["line"])
    for message in nodes.warnings(root):
        f.add("WARN", "node", message)


def check_gate_names(f, root):
    ignored = gate.ignored_gate_files(root)
    if ignored:
        f.add("WARN", "gates", "%d file(s) in gates/ ignored: the name is not a gate id" % ignored)
    unreadable = gate.source_unreadable_count(root)
    if unreadable:
        f.add("WARN", "gates", "%d observation file(s) in gates/*.obs/ ignored: not a recorded check this tool can read. "
              "Only hg-tool gate observe writes there." % unreadable)


def check_journal(f, root):
    marker = root / ".claude" / "state" / "journal-last-run"
    if not marker.exists():
        f.add("WARN", "journal", "no session has been recorded on this machine yet")
        return
    days = (time.time() - marker.stat().st_mtime) / 86400
    if days > JOURNAL_STALE_DAYS:
        f.add("WARN", "journal", "last session recorded %d days ago, the SessionEnd hook may not be running" % days)
    else:
        f.add("OK", "journal", "recorded within %d days" % JOURNAL_STALE_DAYS)


def check_threads(f, root, conf):
    """The person's threads and the session record: kept out of git, and what is recorded, in words. Silent in a
    folder that has neither a thread nor a session record yet. No path is printed: a thread id is its title."""
    import thread_base as tb  # imported here: only this check needs it
    import record
    threads = tb.threads_dir(root, conf)
    sessions = tb.sessions_dir(root)
    if not threads.is_dir() and not sessions.is_dir():
        return
    vault = tb.vault(conf)
    in_git = (solo.repo_dir(root) is not None or solo.repo_above(root) is not None) and solo.git_usable()
    if in_git and threads.is_dir():
        inside = gate.git(root, "rev-parse", "--is-inside-work-tree")
        if inside is not None and inside.returncode == 0 and not gate.is_ignored(root, "%s/threads/x.md" % vault):
            if solo.is_personal(root):
                f.add("ERROR", "threads", "%s/threads/ is not left out of this folder's change history, so a thread "
                      "card could end up in it. Put back the file %s/threads/.gitignore with the one line * first."
                      % (vault, vault))
            else:
                f.add("ERROR", "threads", "%s/threads/ is not ignored by git here, so a thread card could be "
                      "committed. Put back the file .gitignore with the one line * in that folder before anything "
                      "is committed." % vault)
            return
    rows = tb.index(root, conf)
    live = sum(1 for r in rows if r["stage"] in tb.LIVE)
    records = opened = 0
    try:
        records = sum(1 for p in sessions.iterdir() if p.name.endswith(".json"))
        opened = sum(1 for _ in (sessions / "open").iterdir()) if (sessions / "open").is_dir() else 0
    except OSError:
        pass
    sc = tb.scope()
    here = tb.folder_forms(str(root))
    is_home = bool(sc["home"]) and sc["home"] in here
    if not record.record_on(conf):
        words = "recording is switched off in this folder (threads.record)"
    elif is_home and sc["mode"] == "all":
        left = record._distinct(sc["never"] + sc["exclude"])
        words = ("every session on this computer is recorded here, except in %d folder(s) left out" % left)
    elif is_home and sc["mode"] == "linked":
        words = "the sessions of this folder and of %d linked folder(s) are recorded here" % record._distinct(sc["link"])
    else:
        words = "only the sessions of this folder are recorded here"
    f.add("OK", "threads", "%d thread(s), %d of them live; %d session record(s), %d not ended. %s. Threads are "
          "private: hg sends them nowhere." % (len(rows), live, records, opened, words[:1].upper() + words[1:]))


def main(argv):
    kr.stdio_utf8()
    root = kr.kit_root(argv[1] if len(argv) == 2 and argv[0] == "--root" else None)
    f = Findings()
    state = solo.state(root)
    check_programs(f, personal=state in ("personal", "none"))
    check_git_bash(f)
    conf = check_config(f, root)
    if conf and state == "personal":
        check_mode(f, root)
        check_layout(f, root, conf)
        check_raw(f, root, conf, personal=True)
        check_gitignore(f, root)
        check_permissions(f, root, personal=True)
        check_nodes(f, root, personal=True)
        check_journal(f, root)
        check_threads(f, root, conf)
    elif conf:
        if solo.was_personal(root):
            f.add("ERROR", "mode", "this folder was set up as personal, but its mode key now says otherwise. Its pages "
                  "name people and were never cleaned, so hg-tool publish refuses it. Set the mode back to personal.")
        check_layout(f, root, conf)
        check_raw(f, root, conf)
        check_gitignore(f, root)
        check_marketplace(f, root)
        check_permissions(f, root)
        check_scanner(f, root)
        check_notify(f, root)
        check_nodes(f, root)
        check_gate_names(f, root)
        check_journal(f, root)
        check_threads(f, root, conf)
    return 1 if f.errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

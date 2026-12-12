#!/usr/bin/env python3
"""thread_store.py - the write commands of hg-tool thread and find: cards, their log, hand edits.

Called by the dispatcher threads.py as cmd_<name>(home, conf, argv) -> int, which already holds the lock of the home
and already refused a session whose folder is never recorded. Every handler parses its arguments with gate.parse,
runs reconcile (hand edits of cards become hand_edit events) and only then reads or writes.

  new '<title>' [--alias A]... [--tag T]... [--stage S] [--folder P]... [--project P] [--parent ID] [--state T]
  find ['<text>']... [--folder PATH] [--page PAGE]... [--all] [--wide] [--json]
  log <thread> '<summary>' [--link REF]... [--made PAGE]...
  attach <thread> [--session SID]
  state <thread> '<text>'
  stage <thread> <stage>
  sub add <thread> '<text>' | sub done|reopen|remove <thread> <subid>
  rename <thread> '<title>'
  alias <thread> add|remove '<alias>'
  set <thread> <key> [--add V]... [--remove V]... [V...]
  merge <from> <into>
Common options: --by person|agent (default agent), --session <id>, --json.

A card is written only through thread_base.save_card or accept_card, a log line only through
thread_base.append_event. Nothing here imports another thread package.
"""
import datetime
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gate  # noqa: E402
import kit_registry as kr  # noqa: E402
import thread_base as tb  # noqa: E402

COMMON_VALUES = ("--by", "--session")
COMMON_FLAGS = ("--json",)
SET_LIST_KEYS = ("tags", "folders", "blocked_by")
SET_SCALAR_KEYS = ("project", "parent")
TAG_RE = re.compile(r"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?")
DATE_RE = re.compile(r"\d{4}-\d{2}-\d{2}")
URL_RE = re.compile(r"https?://\S+")
UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
WORD_RE = re.compile(r"[^\W_]+")
SCORES = (("title", 100), ("alias", 90), ("page", 80), ("phrase", 70), ("folder", 60), ("alias_phrase", 55),
          ("page_title", 50), ("project", 45), ("tag", 40))
STRONG = 60
NARROW = ("title", "alias", "page", "folder")  # the reasons that count outside home without --wide
TOUCHING_OPS = ("hand_edit", "merge_into", "merge_from", "undo")


# ---- small helpers ----------------------------------------------------------------------------------------------

def emit(*fields):
    print("\t".join(str(f) for f in fields))


def say(sentence):
    print("say\t%s" % sentence)


def parse(argv, values=(), repeated=(), flags=()):
    """gate.parse with the common options. Returns (opts, positional, actor, session, own session)."""
    opts, positional = gate.parse(argv, tuple(values) + COMMON_VALUES, repeated, tuple(flags) + COMMON_FLAGS)
    actor = opts.get("--by", "agent")
    if actor not in ("person", "agent"):
        raise tb.Usage("--by is person or agent")
    explicit = opts.get("--session")
    if explicit is not None and explicit.strip() and not tb.valid_sid(explicit.strip()):
        raise tb.Usage("'%s' is not a session id" % explicit)
    own = tb.session_id()
    session = tb.session_id(explicit)
    return opts, positional, actor, session, own


def other_session(session, own):
    """True when the command names a session that is not the one it runs in. With no session of its own known
    (a command run outside Claude Code) a --session is taken as its own."""
    return bool(own) and bool(session) and session != own


def need_person(actor, conf):
    if actor != "person":
        raise tb.Refusal("person", [tb.text(conf)["W4"]])


def touches(event, field):
    if event.get("field") == field:
        return True
    return event.get("op") in TOUCHING_OPS and isinstance(event.get("after"), dict) and field in event["after"]


def set_by_person(events, field):
    """True when the newest active event that touched the field has actor person."""
    for event in reversed(tb.active(events)):
        if touches(event, field):
            return event.get("actor") == "person"
    return False


def guard_field(home, conf, tid, field, actor):
    if actor != "person" and set_by_person(tb.read_events(home, conf, tid), field):
        raise tb.Refusal("person", [tb.text(conf)["W4"]])


def read_card(home, conf, tid):
    """The parsed card with "id", or None when there is none. A byte order mark that an editor put at the start is
    dropped first, so that it alone does not make the card unreadable (the tool's next write leaves it out)."""
    try:
        content = tb.card_path(home, conf, tid).read_bytes().decode("utf-8", errors="replace")
    except OSError:
        return None
    card = tb.parse_card(content.replace("\r\n", "\n").lstrip("\ufeff"))
    card["id"] = tid
    return card


def _names(card):
    return [tb.fold(card["title"])] + [tb.fold(a) for a in card["aliases"]]


def resolve_name(home, conf, name):
    """thread_base.resolve, and when that finds no single card: the one thread every card of that name leads to.
    After a join the old title is both the joined card's title and an alias of the other card, one thread."""
    tid = tb.resolve(home, conf, name)
    if tid is not None:
        return tid
    want = tb.fold(tb.one_line(name))
    if not want:
        return None
    targets = set()
    for cand in tb.list_ids(home, conf):
        card = read_card(home, conf, cand)
        if card and want in _names(card):
            targets.add(tb.resolve(home, conf, cand) or cand)
    return targets.pop() if len(targets) == 1 else None


def unknown(conf, name):
    return tb.Refusal("unknown_thread", [tb.text(conf)["W5"].format(name=tb.quote(conf, name))])


def thread_of(home, conf, name, write=True):
    """(id, card) of the thread a command names. A card that cannot be read is refused before a write: saving it
    would replace what the person wrote with empty fields."""
    tid = resolve_name(home, conf, name)
    if tid is None:
        raise unknown(conf, name)
    card = read_card(home, conf, tid)
    if card is None:
        raise unknown(conf, name)
    if write and card.get("broken"):
        raise tb.Refusal("card_unreadable", lines=["thread\t%s" % tid],
                         detail="the frontmatter of the card %s/threads/%s.md cannot be read; the person fixes it "
                                "by hand, then the command can run" % (tb.vault(conf), tid))
    return tid, card


def check_state(card, state):
    """Exit 2 when the State text would not come back as itself from the card: a line that starts with '## ' ends
    the State section, and what follows it would land in Next or after it, with no event of its own."""
    probe = dict(card)
    probe["state"] = state
    if tb.parse_card(tb.render_card(probe))["state"] != state:
        raise tb.Usage("a line of the State cannot start with '## ' (it would end the State section of the card)")


def title_of(card):
    return card.get("title") or card.get("id") or ""


def event_line(event, tid):
    emit("event", event["id"], event["op"], tid)


MORE_FIELD_NAMES = {True: {"created": "data założenia"}, False: {"created": "the date it was created"}}


def field_name(conf, key):
    polish = tb.is_polish(conf)
    names = tb.FIELD_NAMES[polish]
    key = "sub" if key == "subs" else key
    return names.get(key) or MORE_FIELD_NAMES[polish].get(key, key)


def stage_name(conf, stage):
    return tb.STAGE_NAMES[tb.is_polish(conf)].get(stage, stage)


def shown(value):
    if isinstance(value, (list, tuple)):
        return ", ".join(str(v) for v in value)
    return str(value or "")


def norm_folder(path):
    import scan
    return tb.norm_folder(os.path.abspath(scan.native_path(str(path).strip())))


def has_folded(items, value):
    want = tb.fold(value)
    return any(tb.fold(i) == want for i in items)


def known_tags(home, conf):
    path = Path(home) / tb.vault(conf) / "wiki" / "TAGS.md"
    try:
        content = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return set()
    return set(re.findall(r"^\s*[-*]\s+`([a-z0-9][a-z0-9-]*)`", content, re.M))


def clean_tag(value):
    tag = tb.one_line(value).lower()
    if not TAG_RE.fullmatch(tag):
        raise tb.Usage("a tag is lowercase kebab-case: '%s'" % value)
    return tag


def tag_notes(home, conf, tags):
    listed = known_tags(home, conf)
    for tag in tags:
        if tag not in listed:
            emit("note", "tag_not_listed", tag)


# ---- paths and links --------------------------------------------------------------------------------------------

def full_path(home, conf, raw, page=False):
    """The absolute path a --link, --made or --page names: as given when absolute; a ref that starts with wiki/ or
    projects/ is the vault's page when that exists (always, with page=True: --made and --page name pages, which
    are vault-relative), so a project with its own wiki/ folder does not hide it; else the first that exists of
    the working directory, home and the vault, else where its shape points."""
    import scan
    given = scan.native_path(str(raw).strip())
    if os.path.isabs(given):
        return Path(os.path.abspath(given))
    home = Path(home)
    cands = [Path.cwd() / given, home / given, home / tb.vault(conf) / given]
    first = given.replace("\\", "/").split("/", 1)[0]
    if first in ("wiki", "projects") and (page or cands[2].exists()):
        return Path(os.path.abspath(str(cands[2])))
    for cand in cands:
        if cand.exists():
            return Path(os.path.abspath(str(cand)))
    if first in ("wiki", "projects"):
        return Path(os.path.abspath(str(cands[2])))
    if first == tb.vault(conf):
        return Path(os.path.abspath(str(cands[1])))
    return Path(os.path.abspath(str(cands[0])))


def home_rel(home, full):
    """The home-relative posix path, or None when the path is not inside home."""
    try:
        return Path(full).resolve().relative_to(Path(home).resolve()).as_posix()
    except (ValueError, OSError):
        return None


def page_ref_of(conf, rel):
    """The vault-relative ref of a page (wiki/... or projects/..., .md), or None."""
    if rel is None:
        return None
    parts = rel.split("/")
    if len(parts) >= 3 and parts[0] == tb.vault(conf) and parts[1] in ("wiki", "projects") and rel.endswith(".md"):
        return "/".join(parts[1:])
    return None


def page_hash(home, conf, ref):
    try:
        import canonicalize
        return canonicalize.page_hash(tb.page_abs(home, conf, ref))
    except Exception:
        return ""


def page_link(home, conf, ref):
    return {"kind": "page", "ref": ref, "role": "ref", "title": tb.page_title(home, conf, ref),
            "post": page_hash(home, conf, ref)}


def made_page(home, conf, raw):
    """The vault-relative ref of a --made page. Anything but a page under the vault's wiki or projects is exit 2."""
    ref = page_ref_of(conf, home_rel(home, full_path(home, conf, raw, page=True)))
    if ref is None:
        raise tb.Usage("--made takes a page under %s/wiki/ or %s/projects/: '%s'" % (tb.vault(conf), tb.vault(conf), raw))
    return ref


def link_of(home, conf, raw):
    """One --link, recognised by its shape."""
    ref = tb.one_line(raw)
    if not ref:
        raise tb.Usage("--link needs a value")
    if URL_RE.fullmatch(ref):
        return {"kind": "url", "ref": ref, "role": "ref", "title": ""}
    if ref.startswith("src:"):
        if not kr.SRC_REF_RE.fullmatch(ref):
            raise tb.Usage("not a source reference (src:<kind>:<YYYY-MM-DD>:<8 hex digits>): '%s'" % ref)
        return {"kind": "source", "ref": ref, "role": "ref", "title": ""}
    if ref.startswith("thread:"):
        tid, card = thread_of(home, conf, ref[len("thread:"):], write=False)
        return {"kind": "thread", "ref": tid, "role": "ref", "title": title_of(card)}
    if ref.startswith("gate:"):
        gid = ref[len("gate:"):]
        if not gid or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", gid):
            raise tb.Usage("not a gate id: '%s'" % ref)
        return {"kind": "gate", "ref": gid, "role": "ref", "title": ""}
    if ref.startswith("event:"):
        eid = ref[len("event:"):]
        if not tb.EVENT_RE.fullmatch(eid):
            raise tb.Usage("not an event id: '%s'" % ref)
        return {"kind": "event", "ref": eid, "role": "ref", "title": ""}
    if UUID_RE.fullmatch(ref) or (tb.valid_sid(ref) and tb.session_file(home, ref).is_file()):
        record = tb.read_session(home, ref)
        return {"kind": "session", "ref": ref, "role": "ref", "title": tb.one_line(record.get("title") or "", 80)}
    full = full_path(home, conf, ref)
    tb.guard_never(conf, str(full))
    rel = home_rel(home, full)
    page = page_ref_of(conf, rel)
    if page is not None:
        return page_link(home, conf, page)
    if rel is not None and rel.split("/")[:2] == [tb.vault(conf), "raw"]:
        import raw_ref
        source = raw_ref.ref_of(Path(home).resolve(), conf, str(full))
        return {"kind": "source", "ref": source, "role": "ref", "title": ""}
    if rel is not None:
        return {"kind": "file", "ref": rel, "role": "ref", "title": ""}
    return {"kind": "file", "ref": str(full).replace("\\", "/"), "role": "ref", "title": ""}


def blocked_entry(home, conf, raw):
    value = tb.one_line(raw)
    if value.startswith("thread:"):
        tid, _ = thread_of(home, conf, value[len("thread:"):], write=False)
        return "thread:" + tid
    if value.startswith("gate:") and len(value) > len("gate:"):
        return value
    if URL_RE.fullmatch(value):
        return value
    if DATE_RE.fullmatch(value):
        try:
            datetime.date.fromisoformat(value)
            return value
        except ValueError:
            pass
    raise tb.Usage("blocked_by takes thread:<id>, gate:<id>, an http(s) link or a date YYYY-MM-DD: '%s'" % raw)


# ---- reconcile: hand edits ----------------------------------------------------------------------------------------

def _give_ids(card):
    """Ids for subtask lines a person added without one. True when one was given."""
    given = False
    for sub in card["subs"]:
        if not sub.get("id"):
            sub["id"] = tb.sub_id(card, sub.get("text", ""))
            given = True
    return given


def _value(card, key):
    if key == "subs":
        return [{"id": s.get("id", ""), "text": s.get("text", ""), "done": bool(s.get("done"))}
                for s in card.get("subs") or []]
    return card.get(key)


def _extra_text(card):
    return bool(card.get("rest", "").strip() or card.get("next_extra"))


def reconcile(home, conf, session=""):
    """Take what a person changed in a card by hand into the log. Runs under the lock and returns at once when the
    lock is not held. Prints note<TAB>card_unreadable<TAB><id> for a card that cannot be read and
    note<TAB>card_extra_text<TAB><id> for a card it handled as changed that holds text after Next. Returns the note
    lines it printed. A hand edit is the person's and belongs to no session, so `session` is not written to it."""
    notes = []
    with tb.lock(home) as held:
        if not held:
            return notes
        polish = tb.is_polish(conf)
        for tid in tb.list_ids(home, conf):
            try:
                raw = tb.card_path(home, conf, tid).read_bytes().decode("utf-8", errors="replace")
            except OSError:
                continue
            content = raw.replace("\r\n", "\n").lstrip("\ufeff")  # a byte order mark alone is no edit
            try:
                shadow = tb.shadow_path(home, tid).read_text(encoding="utf-8", errors="replace")
                shadow = shadow.replace("\r\n", "\n").lstrip("\ufeff")
            except OSError:
                shadow = None
            if shadow is not None and shadow == content:
                continue
            card = tb.parse_card(content)
            card["id"] = tid
            if card.get("broken"):
                notes.append("note\tcard_unreadable\t%s" % tid)
                continue
            has_log = tb.log_path(home, conf, tid).exists()
            changed = False
            if shadow is None and not has_log:
                # A card a person made by hand: it becomes a thread with its own create event.
                if not card["title"]:
                    card["title"] = tid
                if not card["created"]:
                    card["created"] = tb.now_text()[:10]
                _give_ids(card)
                tb.save_card(home, conf, card)
                tb.append_event(home, conf, tid, "create", tb.TEXT[polish]["C1"], actor="person", before=None,
                                after=card["title"])
                changed = True
            elif shadow is None:
                # The accepted copy is gone: what is on disk becomes the accepted version.
                if _give_ids(card):
                    tb.save_card(home, conf, card)
                else:
                    tb.accept_card(home, tid, raw)
            else:
                old = tb.parse_card(shadow)
                old["id"] = tid
                ids_given = _give_ids(card)
                before, after = {}, {}
                for key in tb.SCALAR_KEYS + tb.LIST_KEYS + ("state", "subs"):
                    a, b = _value(old, key), _value(card, key)
                    if a != b:
                        before[key], after[key] = a, b
                changed = True
                if before:
                    fields = ", ".join(field_name(conf, key) for key in before)
                    tb.append_event(home, conf, tid, "hand_edit", tb.TEXT[polish]["H1"].format(fields=fields),
                                    actor="person", before=before, after=after)
                    tb.save_card(home, conf, card)
                elif ids_given:
                    tb.save_card(home, conf, card)
                else:
                    tb.accept_card(home, tid, raw)  # only the layout changed: the file stays byte for byte
            if changed and _extra_text(card):
                notes.append("note\tcard_extra_text\t%s" % tid)
    for line in notes:
        print(line)
    return notes


# ---- new -------------------------------------------------------------------------------------------------------

def _same_title(home, conf, title, skip=""):
    """The id (joins followed) and title of a card whose folded title equals `title`, or None."""
    want = tb.fold(title)
    for tid in tb.list_ids(home, conf):
        if tid == skip:
            continue
        card = read_card(home, conf, tid)
        if card and tb.fold(card["title"]) == want:
            target = tb.resolve(home, conf, tid) or tid
            if target == skip:
                continue
            shown_card = read_card(home, conf, target) or card
            return target, title_of(shown_card)
    return None


def _free_id(home, conf, title):
    import solo
    base = solo.slugify(title, 40)
    n = 1
    while True:
        tid = base if n == 1 else "%s-%d" % (base, n)
        if not (tb.card_path(home, conf, tid).exists() or tb.log_path(home, conf, tid).exists()
                or tb.shadow_path(home, tid).exists()):
            return tid
        n += 1


def page_projects(home, conf, refs):
    """The topics (projects) the pages belong to, without cross."""
    found = {str((tb.page_front(tb.page_abs(home, conf, ref))[0] or {}).get("project") or "") for ref in refs}
    return found - {"", "cross"}


def own_project(home, conf, folder, refs):
    """The one topic a session is about: the topic of the pages it wrote, else, inside home, the only topic the
    folder has. '' when there is none or more than one."""
    found = page_projects(home, conf, refs)
    if not found and not tb.outside(home, folder):
        found = set(kr.projects(conf))
    return found.pop() if len(found) == 1 else ""


def cmd_new(home, conf, argv):
    opts, pos, actor, session, own = parse(argv, values=("--stage", "--project", "--parent", "--state"),
                                           repeated=("--alias", "--tag", "--folder"))
    if len(pos) != 1 or not tb.one_line(pos[0]):
        raise tb.Usage("give the title of the new thread, in quotes")
    title = tb.one_line(pos[0])
    stage = opts.get("--stage", "now")
    if stage not in tb.STAGES:
        raise tb.Usage("a stage is one of: %s" % ", ".join(tb.STAGES))
    state = (opts.get("--state") or "").strip()
    if len(state) > tb.STATE_MAX:
        raise tb.Usage("the State is at most %d characters" % tb.STATE_MAX)
    tags = []
    for raw in opts.get("--tag", []):
        tag = clean_tag(raw)
        if tag not in tags:
            tags.append(tag)
    folders = []
    for raw in opts.get("--folder", []):
        tb.guard_never(conf, raw, norm_folder(raw))
        folder = norm_folder(raw)
        if folder not in folders:
            folders.append(folder)
    here = tb.session_folder(home, session)
    if here and tb.outside(home, here) and tb.recorded(here)[0]:  # a folder not recorded is not named on a card
        tb.guard_never(conf, here)
        folder = norm_folder(here)
        if folder not in folders:
            folders.append(folder)
    reconcile(home, conf, session)
    taken = _same_title(home, conf, title)
    if taken:
        raise tb.Refusal("exists", [tb.text(conf)["W8"].format(title=tb.safe(taken[1]))],
                         lines=["thread\t%s" % taken[0]])
    parent = ""
    if opts.get("--parent"):
        parent, _ = thread_of(home, conf, opts["--parent"], write=False)
    aliases = []
    for raw in opts.get("--alias", []):
        alias = tb.one_line(raw)
        if alias and tb.fold(alias) != tb.fold(title) and not has_folded(aliases, alias):
            aliases.append(alias)
    if "--project" in opts:
        project = tb.one_line(opts["--project"])
    else:
        project = own_project(home, conf, here, tb.unlogged_pages(home, conf, session))
    tid = _free_id(home, conf, title)
    card = tb.new_card(title, polish=tb.is_polish(conf))
    card.update(id=tid, stage=stage, state=state, tags=tags, folders=folders, aliases=aliases,
                project=project, parent=parent)
    check_state(card, state)
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "create", tb.text(conf)["C1"], actor=actor, session=session,
                            before=None, after=title)
    emit("thread", tid, stage, title)
    emit("event", event["id"], "create")
    emit("card", "%s/threads/%s.md" % (tb.vault(conf), tid))
    tag_notes(home, conf, tags)
    say(tb.text(conf)["W1"].format(title=tb.safe(title)))
    return 0


# ---- log and attach ------------------------------------------------------------------------------------------------

def _session_in(events, session):
    return bool(session) and any(e.get("session") == session for e in events)


def _unlogged(home, conf, session):
    for ref in tb.unlogged_pages(home, conf, session):
        emit("note", "unlogged_page", ref)


def cmd_log(home, conf, argv):
    opts, pos, actor, session, own = parse(argv, repeated=("--link", "--made"))
    if len(pos) != 2:
        raise tb.Usage("give the thread and one sentence: log <thread> '<summary>'")
    summary = tb.one_line(pos[1])
    if not summary:
        raise tb.Usage("the summary is empty")
    made = [made_page(home, conf, raw) for raw in opts.get("--made", [])]
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, pos[0])
    if other_session(session, own):
        need_person(actor, conf)
    links = []
    for raw in opts.get("--link", []):
        link = link_of(home, conf, raw)
        if not any(l["kind"] == link["kind"] and l["ref"] == link["ref"] for l in links):
            links.append(link)
    for ref in made:
        if not any(l["kind"] == "page" and l["ref"] == ref and l.get("role") == "made" for l in links):
            links.append(tb.made_link(home, conf, ref, session))
    first = not _session_in(tb.read_events(home, conf, tid), session)
    event = tb.append_event(home, conf, tid, "note", summary, actor=actor, session=session, links=links)
    emit("event", event["id"], "note", tid)
    if session and first:
        emit("attached", tid, title_of(card))
    if not links:
        emit("note", "no_link")
    _unlogged(home, conf, session)
    return 0


def cmd_attach(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 1:
        raise tb.Usage("give the thread: attach <thread> [--session SID]")
    if not session:
        raise tb.Usage("no session id is known here: pass --session <id>")
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, pos[0])
    if other_session(session, own):
        need_person(actor, conf)
    if _session_in(tb.active(tb.read_events(home, conf, tid)), session):
        emit("attached", tid, title_of(card), "already")
    else:
        record = tb.read_session(home, session)
        link = {"kind": "session", "ref": session, "role": "ref",
                "title": tb.one_line(record.get("title") or "", 80)}
        event = tb.append_event(home, conf, tid, "attach", tb.text(conf)["A1"], actor=actor, session=session,
                                links=[link])
        emit("event", event["id"], "attach", tid)
        emit("attached", tid, title_of(card))
    _unlogged(home, conf, session)
    return 0


# ---- state, stage, subtasks ----------------------------------------------------------------------------------------

def cmd_state(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 2:
        raise tb.Usage("give the thread and the text: state <thread> '<text>'")
    state = pos[1].strip()
    if len(state) > tb.STATE_MAX:
        raise tb.Usage("the State is at most %d characters" % tb.STATE_MAX)
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, pos[0])
    if card["state"] == state:
        emit("unchanged", tid)
        return 0
    check_state(card, state)
    before = card["state"]
    card["state"] = state
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "state", state or field_name(conf, "state"), actor=actor,
                            session=session, field="state", before=before, after=state)
    event_line(event, tid)
    return 0


def cmd_stage(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 2:
        raise tb.Usage("give the thread and the stage: stage <thread> <stage>")
    stage = pos[1].strip()
    if stage not in tb.STAGES:
        raise tb.Usage("a stage is one of: %s" % ", ".join(tb.STAGES))
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, pos[0])
    if stage != "now":
        need_person(actor, conf)
    if card["stage"] == stage:  # before the person check of the field: a change that does nothing is not asked for
        emit("unchanged", tid)
        return 0
    guard_field(home, conf, tid, "stage", actor)
    before = card["stage"]
    card["stage"] = stage
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "stage", "%s: %s" % (field_name(conf, "stage"), stage_name(conf, stage)),
                            actor=actor, session=session, field="stage", before=before, after=stage)
    emit("stage", tid, before, stage)
    event_line(event, tid)
    if actor == "person":
        say(tb.text(conf)["W3"].format(title=tb.safe(title_of(card)), stage=stage_name(conf, stage)))
    return 0


def cmd_sub(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 3 or pos[0] not in ("add", "done", "reopen", "remove"):
        raise tb.Usage("sub add <thread> '<text>' | sub done|reopen|remove <thread> <subid>")
    action, name, value = pos
    if action == "add" and not tb.one_line(value):
        raise tb.Usage("the subtask text is empty")
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, name)
    if action == "remove":
        need_person(actor, conf)
    if action == "add":
        text = tb.one_line(value)
        sid = tb.sub_id(card, text)
        sub = {"id": sid, "text": text, "done": False}
        card["subs"].append(dict(sub))
        tb.save_card(home, conf, card)
        event = tb.append_event(home, conf, tid, "sub_add", text, actor=actor, session=session, sub=sid,
                                before=None, after=sub)
        emit("sub", tid, sid, "open", text)
        event_line(event, tid)
        return 0
    want = value.strip().lstrip("^")
    match = [s for s in card["subs"] if s.get("id") == want]
    if not match:
        raise tb.Refusal("unknown_sub", detail="the thread %s has no subtask ^%s" % (tid, want))
    sub = match[0]
    old = {"id": sub["id"], "text": sub.get("text", ""), "done": bool(sub.get("done"))}
    if action == "remove":
        card["subs"] = [s for s in card["subs"] if s is not sub]
        tb.save_card(home, conf, card)
        event = tb.append_event(home, conf, tid, "sub_remove", old["text"], actor=actor, session=session,
                                sub=want, before=old, after=None)
        emit("sub", tid, want, "removed", old["text"])
        event_line(event, tid)
        return 0
    done = action == "done"
    emit("sub", tid, want, "done" if done else "open", old["text"])
    if old["done"] == done:
        emit("unchanged", tid)
        return 0
    sub["done"] = done
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "sub_done" if done else "sub_reopen", old["text"], actor=actor,
                            session=session, sub=want, before=not done, after=done)
    event_line(event, tid)
    return 0


# ---- rename, alias, set ----------------------------------------------------------------------------------------------

def cmd_rename(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 2 or not tb.one_line(pos[1]):
        raise tb.Usage("give the thread and the new title: rename <thread> '<title>'")
    title = tb.one_line(pos[1])
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, pos[0])
    need_person(actor, conf)
    old = title_of(card)
    if old == title:
        emit("unchanged", tid)
        return 0
    taken = _same_title(home, conf, title, skip=tid)
    if taken:
        raise tb.Refusal("exists", [tb.text(conf)["W8"].format(title=tb.safe(taken[1]))],
                         lines=["thread\t%s" % taken[0]])
    aliases = [a for a in card["aliases"] if tb.fold(a) != tb.fold(title)]
    if tb.fold(old) != tb.fold(title) and not has_folded(aliases, old):
        aliases.append(old)
    card["aliases"], card["title"] = aliases, title
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "rename", title, actor=actor, session=session, field="title",
                            before=old, after=title)
    emit("thread", tid, card["stage"], title)
    event_line(event, tid)
    say(tb.text(conf)["W7"].format(title=tb.safe(title)))
    return 0


def cmd_alias(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 3 or pos[1] not in ("add", "remove") or not tb.one_line(pos[2]):
        raise tb.Usage("alias <thread> add|remove '<alias>'")
    name, action, alias = pos[0], pos[1], tb.one_line(pos[2])
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, name)
    if action == "remove":
        need_person(actor, conf)
        keep = [a for a in card["aliases"] if tb.fold(a) != tb.fold(alias)]
        if len(keep) == len(card["aliases"]):
            emit("unchanged", tid)
            return 0
        gone = [a for a in card["aliases"] if tb.fold(a) == tb.fold(alias)][0]
        card["aliases"] = keep
        tb.save_card(home, conf, card)
        event = tb.append_event(home, conf, tid, "alias_remove", gone, actor=actor, session=session,
                                field="aliases", before=gone, after=None)
        event_line(event, tid)
        return 0
    if tb.fold(alias) == tb.fold(card["title"]) or has_folded(card["aliases"], alias):
        emit("unchanged", tid)
        return 0
    card["aliases"].append(alias)
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "alias_add", alias, actor=actor, session=session, field="aliases",
                            before=None, after=alias)
    event_line(event, tid)
    return 0


def _waits_on(card):
    out = [card["parent"]] if card.get("parent") else []
    out += [b[len("thread:"):] for b in card.get("blocked_by") or [] if str(b).startswith("thread:")]
    return out


def _cycle(home, conf, tid, changed):
    """True when the card `changed` (the new version of tid) would wait for itself through parent or blocked_by."""
    graph = {}
    for other in tb.list_ids(home, conf):
        card = changed if other == tid else read_card(home, conf, other)
        graph[other] = _waits_on(card) if card else []
    graph[tid] = _waits_on(changed)
    stack, seen = list(graph[tid]), set()
    while stack:
        node = stack.pop()
        if node == tid:
            return True
        if node in seen:
            continue
        seen.add(node)
        stack.extend(graph.get(node, []))
    return False


def _list_value(home, conf, key, raw):
    if key == "tags":
        return clean_tag(raw)
    if key == "folders":
        tb.guard_never(conf, raw, norm_folder(raw))
        return norm_folder(raw)
    return blocked_entry(home, conf, raw)


def cmd_set(home, conf, argv):
    opts, pos, actor, session, own = parse(argv, repeated=("--add", "--remove"))
    if len(pos) < 2:
        raise tb.Usage("set <thread> <key> [--add V]... [--remove V]... [V...]")
    name, key, values = pos[0], pos[1], pos[2:]
    if key not in SET_LIST_KEYS + SET_SCALAR_KEYS:
        raise tb.Usage("set takes one of: %s" % ", ".join(SET_LIST_KEYS + SET_SCALAR_KEYS))
    adds, removes = opts.get("--add", []), opts.get("--remove", [])
    if key in SET_SCALAR_KEYS and (adds or removes or len(values) != 1):
        raise tb.Usage("%s takes exactly one value ('' clears it)" % key)
    if key in SET_LIST_KEYS and not (values or adds or removes):
        raise tb.Usage("give the values, --add or --remove ('' empties the list)")
    if key == "folders":  # never paths are refused before anything is read or written
        for raw in values + adds:
            if raw.strip():
                tb.guard_never(conf, raw, norm_folder(raw))
    reconcile(home, conf, session)
    tid, card = thread_of(home, conf, name)
    guard_field(home, conf, tid, key, actor)
    before = list(card[key]) if key in SET_LIST_KEYS else card[key]
    new_tags = []
    if key in SET_LIST_KEYS:
        current = list(card[key])
        if values:
            current = []
            for raw in values:
                if raw.strip():
                    value = _list_value(home, conf, key, raw)
                    if value not in current:
                        current.append(value)
        for raw in adds:
            if raw.strip():
                value = _list_value(home, conf, key, raw)
                if value not in current:
                    current.append(value)
        for raw in removes:
            if not raw.strip():
                continue
            if key == "folders":
                drop = norm_folder(raw)
            elif key == "tags":
                drop = tb.one_line(raw).lower()
            else:
                drop = tb.one_line(raw)
                if drop.startswith("thread:"):
                    drop = "thread:" + (tb.resolve(home, conf, drop[len("thread:"):]) or drop[len("thread:"):])
            current = [v for v in current if v != drop]
        after = current
        if key == "tags":
            new_tags = [t for t in after if t not in before]
    else:
        raw = tb.one_line(values[0])
        if key == "parent" and raw:
            after, _ = thread_of(home, conf, raw, write=False)
        else:
            after = raw
    changed = dict(card)
    changed[key] = after
    if key in ("parent", "blocked_by") and _cycle(home, conf, tid, changed):
        raise tb.Refusal("cycle", [tb.text(conf)["W9"]])
    emit("field", tid, key, shown(after))
    if after == before:
        emit("unchanged", tid)
        return 0
    card[key] = after
    tb.save_card(home, conf, card)
    event = tb.append_event(home, conf, tid, "set", "%s: %s" % (field_name(conf, key), shown(after) or "-"),
                            actor=actor, session=session, field=key, before=before, after=after)
    event_line(event, tid)
    tag_notes(home, conf, new_tags)
    return 0


# ---- merge -------------------------------------------------------------------------------------------------------

def _next_id(home, conf, tid, op, summary, at):
    """The id append_event will give the next event of a thread at the time `at` (the line count is read the same
    way, under the lock the dispatcher holds)."""
    try:
        with open(str(tb.log_path(home, conf, tid)), "r", encoding="utf-8", errors="replace") as fh:
            n = sum(1 for _ in fh)
    except OSError:
        n = 0
    return tb.event_id(tid, at, n, op, tb.one_line(summary, tb.SUMMARY_MAX))


def _merge_source(home, conf, name):
    """(id, card) of the thread to join, the one named and not the one a join leads to: joining a thread that is
    already part of another would otherwise drop that other thread, which the person did not name."""
    name = tb.one_line(name)
    if tb.valid_id(name) and tb.card_path(home, conf, name).is_file():
        named = [name]
    else:
        want = tb.fold(name)
        named = [c for c in tb.list_ids(home, conf) if want and want in _names(read_card(home, conf, c) or
                                                                              {"title": "", "aliases": []})]
    for cand in named:
        card = read_card(home, conf, cand) or {}
        target = card.get("merged_into") or ""
        if target and tb.card_path(home, conf, target).is_file():
            final = tb.resolve(home, conf, cand) or target
            final_card = read_card(home, conf, final) or {}
            raise tb.Refusal("already_joined", [tb.text(conf)["W6"].format(a=tb.safe(title_of(card)),
                                                                            b=tb.safe(title_of(final_card)))],
                             lines=["thread\t%s" % final])
    if len(named) != 1:
        raise unknown(conf, name)
    return thread_of(home, conf, named[0])


def cmd_merge(home, conf, argv):
    opts, pos, actor, session, own = parse(argv)
    if len(pos) != 2:
        raise tb.Usage("merge <from> <into>")
    reconcile(home, conf, session)
    src, src_card = _merge_source(home, conf, pos[0])
    dst, dst_card = thread_of(home, conf, pos[1])
    need_person(actor, conf)
    if src == dst:
        raise tb.Usage("a thread cannot be joined into itself")
    words = tb.text(conf)
    src_title, dst_title = title_of(src_card), title_of(dst_card)
    old_src = {"stage": src_card["stage"], "merged_into": src_card["merged_into"]}
    old_dst = {"aliases": list(dst_card["aliases"]), "folders": list(dst_card["folders"])}
    aliases = list(dst_card["aliases"])
    for alias in [src_title] + list(src_card["aliases"]):
        if alias and tb.fold(alias) != tb.fold(dst_title) and not has_folded(aliases, alias):
            aliases.append(alias)
    folders = list(dst_card["folders"])
    for folder in src_card["folders"]:
        if folder not in folders:
            folders.append(folder)
    new_dst = {"aliases": aliases, "folders": folders}
    new_src = {"stage": "dropped", "merged_into": dst}
    into_summary = words["M2"].format(title=tb.safe(src_title))
    # The two events name each other: the second one's id is computed before the first is written. Both carry one
    # time, so that the id append_event gives is the one computed even when the clock passes a second in between.
    at = tb.now_text()
    src_card.update(stage="dropped", merged_into=dst)
    tb.save_card(home, conf, src_card)
    dst_card.update(aliases=aliases, folders=folders)
    tb.save_card(home, conf, dst_card)
    planned = _next_id(home, conf, dst, "merge_from", into_summary, at)
    first = tb.append_event(home, conf, src, "merge_into", words["M1"].format(title=tb.safe(dst_title)),
                            actor=actor, session=session, field="merged_into", before=old_src, after=new_src,
                            pair=planned, at=at)
    second = tb.append_event(home, conf, dst, "merge_from", into_summary, actor=actor, session=session,
                             before=old_dst, after=new_dst, pair=first["id"], at=at,
                             links=[{"kind": "thread", "ref": src, "role": "ref", "title": src_title}])
    if second["id"] != planned:
        print("thread: the joined event of %s has the id %s, not %s" % (dst, second["id"], planned), file=sys.stderr)
    emit("merged", src, dst)
    event_line(first, src)
    event_line(second, dst)
    say(words["W6"].format(a=tb.safe(src_title), b=tb.safe(dst_title)))
    return 0


# ---- find --------------------------------------------------------------------------------------------------------

def words_of(value):
    return WORD_RE.findall(tb.fold(value))


def _run_in(small, big):
    n = len(small)
    return n > 0 and any(big[i:i + n] == small for i in range(len(big) - n + 1))


def phrase(a, b):
    """Phrase containment: the words of one occur in the other as one run of whole words, and the contained side
    has at least 4 characters."""
    wa, wb = words_of(a), words_of(b)
    if not wa or not wb:
        return False
    if _run_in(wa, wb) and len(" ".join(wa)) >= 4:
        return True
    return _run_in(wb, wa) and len(" ".join(wb)) >= 4


def _page_key(ref):
    ref = str(ref or "").replace("\\", "/")
    return ref.casefold() if tb.WIN else ref


def _find_page(home, conf, raw):
    ref = page_ref_of(conf, home_rel(home, full_path(home, conf, raw, page=True)))
    return ref if ref is not None else str(raw).strip().replace("\\", "/")


def cmd_find(home, conf, argv):
    """The verdict: one (a single strong candidate, or a single one called exactly that while no other holds the
    page: the first candidate line), maybe (a single weak one: a yes or no question), several, none. The reason
    project: the candidate is the only live thread of the topic this session is about."""
    opts, pos, actor, session, own = parse(argv, values=("--folder",), repeated=("--page",),
                                           flags=("--all", "--wide"))
    texts = [tb.one_line(t) for t in pos if tb.one_line(t)]
    if opts.get("--json"):  # the output is one JSON object: the note lines of reconcile are left out
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            reconcile(home, conf, session)
    else:
        reconcile(home, conf, session)
    folder = opts.get("--folder") or tb.session_folder(home, session)
    if opts.get("--folder"):
        import scan
        folder = scan.native_path(folder.strip())
    given = [_find_page(home, conf, p) for p in opts.get("--page", []) if p.strip()]
    pages = {_page_key(ref) for ref in given}
    about = own_project(home, conf, folder, given)
    of_project = []  # the live threads of that topic
    narrow = tb.outside(home, folder) and not opts.get("--wide")
    folded = [tb.fold(t) for t in texts]
    scores = dict(SCORES)
    rows = []
    for row in tb.index(home, conf):
        if row["stage"] not in tb.LIVE and not opts.get("--all"):
            continue
        reasons = set()
        title = tb.fold(row["title"])
        aliases = [tb.fold(a) for a in row["aliases"]]
        if title in folded:
            reasons.add("title")
        if any(a in folded for a in aliases):
            reasons.add("alias")
        for t in folded:
            if t != title and phrase(t, title):
                reasons.add("phrase")
            if any(t != a and phrase(t, a) for a in aliases):
                reasons.add("alias_phrase")  # weak: a longer text that holds another name may be another topic
        if tb.folder_match(row["folders"], folder):
            reasons.add("folder")
        if any(t == tb.fold(tag) for t in folded for tag in row["tags"]):
            reasons.add("tag")
        linked = []
        if pages or texts or (about and not row["project"]):
            for event in tb.active(tb.read_events(home, conf, row["id"])):
                links = event.get("links")
                for link in links if isinstance(links, list) else []:  # a log edited by hand: skip what is not a link
                    if isinstance(link, dict) and link.get("kind") == "page" and isinstance(link.get("ref"), str)                             and link["ref"] and link["ref"] not in linked:
                        linked.append(link["ref"])
        if pages or texts:
            if pages and any(_page_key(ref) in pages for ref in linked):
                reasons.add("page")
            if texts:
                for ref in linked:
                    ptitle = tb.fold(tb.page_title(home, conf, ref))
                    if any(t == ptitle or phrase(t, ptitle) for t in folded):
                        reasons.add("page_title")
                        break
        if about and row["stage"] in tb.LIVE and (row["project"] or own_project(
                home, conf, (row["folders"] or [home])[0], linked)) == about:
            of_project.append(row["id"])
        if narrow:
            reasons &= set(NARROW)
        rows.append((row, reasons))
    found = []
    for row, reasons in rows:
        if of_project == [row["id"]] and not narrow:
            reasons.add("project")
        if not reasons:
            continue
        ordered = [name for name, _ in SCORES if name in reasons]
        found.append({"id": row["id"], "score": max(scores[r] for r in reasons), "reasons": ordered,
                      "stage": row["stage"], "title": row["title"], "last": row["last"]})
    found.sort(key=lambda c: c["score"], reverse=True)  # index() gave last activity, then id: the sort is stable
    strong = [c for c in found if c["score"] >= STRONG]
    named = [c for c in found if {"title", "alias"} & set(c["reasons"])]
    if len(named) == 1 and not any("page" in c["reasons"] for c in found if c is not named[0]):
        strong = named
    if len(strong) == 1:
        verdict = "one"
    elif len(found) == 1:
        verdict = "maybe"
    elif found:
        verdict = "several"
    else:
        verdict = "none"
    if opts.get("--json"):
        print(json.dumps({"verdict": verdict, "candidates": found}, ensure_ascii=False))
        return 0
    for c in found:
        emit("candidate", c["id"], c["score"], ",".join(c["reasons"]), c["stage"], c["title"])
    emit("verdict", verdict)
    if verdict == "maybe":
        emit("ask", tb.text(conf)["W2b"].format(title=tb.safe(found[0]["title"])))
    if verdict == "several":
        emit("ask", tb.text(conf)["W2"].format(titles=", ".join(tb.quote(conf, c["title"]) for c in found[:3])))
    return 0

#!/usr/bin/env python3
"""thread_undo.py - undo at the source: hg-tool thread undo, depends and forget.

  undo <event> --by person [--yes] [--force] [--session SID]
  depends <page>
  forget <page> --by person

Undo acts on the target, not on a copy. An entry that changed the card puts the card value back; an entry that only
pointed at something (a ref link) stops counting and nothing is touched; an entry that made a page restores the page
as it was before the change (an edited page whose earlier version is saved), or marks it retracted (a page the
session created, or a decision with no saved version). Nothing is ever deleted.

The flow:
  1. A plan that changes no page and has no conflict is applied at once.
  2. A plan that changes a page prints would, depends, the question (U1 for a retract, U2 for a restore) and
     confirm<TAB><event>, writes nothing, exit 0. The same command with --yes applies it.
  3. A conflict (a card value or a page changed again since the entry) prints changed lines, U3 or U11 and
     refused<TAB>changed, exit 1. The same command with --force applies it; a restored page whose conflict was
     answered this way is not asked about a second time (U3 already asked "undo anyway?").
  4. Before a page changes, history.save stores it; one vault log line per page (retract or restore, agent
     hg-thread, no note); card changes through thread_base.save_card; then one undo event per card, whose page
     links name the version history.save just made, so that the undo can itself be undone.
  5. undone<TAB><event><TAB><undo event>, next<TAB>index when a page changed, then the say lines.

The dispatcher (threads.py) holds the lock of the home around every command here.
"""
import hashlib
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import thread_base as tb  # noqa: E402

VALUE_KEYS = tb.SCALAR_KEYS + tb.LIST_KEYS + ("state", "subs")
ANY = object()  # no expected value: the change is made whatever the card holds now


# ---- small helpers ---------------------------------------------------------------------------------------------

def _parse(argv, values=(), flags=()):
    import gate
    return gate.parse(argv, values=("--by", "--session") + tuple(values), flags=tuple(flags))


def _by(opts):
    by = opts.get("--by", "agent")
    if by not in ("person", "agent"):
        raise tb.Usage("--by is person or agent")
    return by


def _need_person(conf, opts):
    if _by(opts) != "person":
        raise tb.Refusal("person", [tb.text(conf)["W4"]])


def _page_ref(home, conf, value):
    import wiki_graph
    ref = wiki_graph.normalize_ref(home, conf, value)
    if not ref:
        raise tb.Usage("name a page under %s/wiki/ or %s/projects/" % (tb.vault(conf), tb.vault(conf)))
    return ref


def _norm(key, value):
    if key == "subs":
        out = []
        for sub in value or []:
            if isinstance(sub, dict):
                out.append({"id": str(sub.get("id") or ""), "text": tb.one_line(sub.get("text") or ""),
                            "done": bool(sub.get("done"))})
        return out
    if key in tb.LIST_KEYS:
        if value is None or value == "":
            return []
        if isinstance(value, (list, tuple)):
            return [tb.one_line(v) for v in value if v is not None and tb.one_line(v)]
        return [tb.one_line(value)]
    if key == "state":
        return str(value or "").strip()
    return tb.one_line("" if value is None else value)


def _what(conf, key):
    names = tb.FIELD_NAMES[tb.is_polish(conf)]
    return names.get("sub" if key == "subs" else key, key)


def _page_hash(path):
    try:
        import canonicalize
        return canonicalize.page_hash(path) if Path(path).is_file() else ""
    except Exception:
        return ""


def _retracted_bytes(data):
    """The page with the status line of its frontmatter set to retracted (added when missing). None when the file
    has no frontmatter. Only that one line changes; line endings are kept."""
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return None
    eol = "\r\n" if "\r\n" in text.split("\n", 1)[0] + "\n" else "\n"
    lines = text.split(eol)
    if not lines or lines[0].lstrip("\ufeff").strip() != "---":
        return None
    close = next((k for k in range(1, len(lines)) if lines[k].strip() == "---"), None)
    if close is None:
        return None
    for k in range(1, close):
        if re.match(r"^status\s*:", lines[k]):
            lines[k] = "status: retracted"
            break
    else:
        lines.insert(close, "status: retracted")
    return eol.join(lines).encode("utf-8")


# ---- the plan --------------------------------------------------------------------------------------------------

class Plan:
    """What an undo would change. Card changes are made on working copies; nothing is written until apply."""

    def __init__(self, home, conf):
        self.home, self.conf = home, conf
        self.cards, self.order = {}, []   # thread id -> working card, in the order they were touched
        self.orig, self.new = {}, {}      # thread id -> {key: value before}, {key: value after}
        self.conflicts = []               # (thread id, key)
        self.pages = []                   # {"ref", "action": retract|restore, "link", "conflict", "title"}
        self.unlinked = False

    def card(self, tid):
        if tid not in self.cards:
            card = tb.load_card(self.home, self.conf, tid)
            if card is None:
                raise tb.Refusal("unknown_thread", [tb.text(self.conf)["W5"].format(name=tb.safe(tid))])
            self.cards[tid] = card
            self.order.append(tid)
        return self.cards[tid]

    def change(self, tid, key, new, expect=ANY):
        """Set one card value. A conflict when the card does not hold `expect` now (and does not already hold
        `new`): the change is still planned, and made only with --force."""
        if key not in VALUE_KEYS:
            return
        card = self.card(tid)
        cur, new = _norm(key, card.get(key)), _norm(key, new)
        if cur == new:
            return
        if expect is not ANY and cur != _norm(key, expect):
            self.conflicts.append((tid, key))
        self.orig.setdefault(tid, {}).setdefault(key, cur)
        self.new.setdefault(tid, {})[key] = new
        card[key] = new

    def subs(self, tid):
        return _norm("subs", self.card(tid).get("subs"))

    def page(self, link):
        """Plan what undoing a made page link does to the page."""
        ref = str(link.get("ref") or "")
        if not ref or any(p["ref"] == ref for p in self.pages):
            return
        T = tb.text(self.conf)
        path = tb.page_abs(self.home, self.conf, ref)
        title = tb.page_title(self.home, self.conf, ref)
        change = link.get("change") or "unknown"
        if change == "edited":
            import history
            rel = "%s/%s" % (tb.vault(self.conf), ref)
            forgotten = any(e.get("id") == link.get("pre_id") and e.get("forgotten")
                            for e in tb.preimages(self.home, rel))
            if forgotten or history.read_blob(self.home, link.get("pre")) is None:
                raise tb.Refusal("no_preimage", [T["U8"].format(page=tb.safe(title))], ["page\t%s" % ref])
            try:
                now = path.read_bytes() if path.is_file() else None
            except OSError:
                now = None
            if now is not None and hashlib.sha256(now).hexdigest() == link.get("pre"):
                return  # the page already is the earlier version
            conflict = _page_hash(path) != (link.get("post") or "")
            self.pages.append({"ref": ref, "action": "restore", "link": link, "conflict": conflict, "title": title})
            return
        data, _ = tb.page_front(path)
        if change == "unknown" and str((data or {}).get("type") or "") != "decision":
            raise tb.Refusal("no_preimage", [T["U8"].format(page=tb.safe(title))], ["page\t%s" % ref])
        if data is None:
            return  # nothing left to retract: the entry only stops counting
        try:
            current = path.read_bytes()
        except OSError:
            return
        if _retracted_bytes(current) is None:
            raise tb.Refusal("not_a_page", lines=["page\t%s" % ref],
                             detail="%s has no frontmatter: there is no status line to set" % ref)
        if str(data.get("status") or "") == "retracted":
            return
        self.pages.append({"ref": ref, "action": "retract", "link": link, "conflict": False, "title": title})


def _twins(home, conf, event):
    """[(thread id, event)] of the twin a join or an undo of a join brings along, when it still counts."""
    out = []
    if event.get("op") in ("merge_into", "merge_from") and event.get("pair"):
        tid, twin, events = tb.find_event(home, conf, event["pair"])
        if twin is not None and twin["id"] not in tb.undone(events):
            out.append((tid, twin))
    elif event.get("op") == "undo" and event.get("undo_of"):
        _, orig, _ = tb.find_event(home, conf, event["undo_of"])
        if orig is not None and orig.get("pair"):
            tid, twin_orig, events = tb.find_event(home, conf, orig["pair"])
            if twin_orig is not None:
                gone = tb.undone(events)
                for cand in reversed(events):
                    if cand.get("op") == "undo" and cand.get("undo_of") == twin_orig["id"] and cand["id"] not in gone:
                        out.append((tid, cand))
                        break
    return out


def _plan_event(plan, tid, event):
    """Add what undoing one event does to the plan."""
    op, field, before, after = event.get("op"), event.get("field") or "", event.get("before"), event.get("after")
    if op in ("stage", "state", "set") and field:
        plan.change(tid, field, before, expect=after)
    elif op == "rename":
        plan.change(tid, "title", before, expect=after)
        old = tb.fold(before or "")
        aliases = _norm("aliases", plan.card(tid).get("aliases"))
        if old and any(tb.fold(a) == old for a in aliases):
            plan.change(tid, "aliases", [a for a in aliases if tb.fold(a) != old])
    elif op == "alias_add":
        aliases, gone = _norm("aliases", plan.card(tid).get("aliases")), tb.fold(after or "")
        plan.change(tid, "aliases", [a for a in aliases if tb.fold(a) != gone])
    elif op == "alias_remove":
        aliases = _norm("aliases", plan.card(tid).get("aliases"))
        if before and not any(tb.fold(a) == tb.fold(before) for a in aliases):
            plan.change(tid, "aliases", aliases + [tb.one_line(before)])
    elif op in ("sub_add", "sub_done", "sub_reopen", "sub_remove"):
        _plan_sub(plan, tid, event)
    elif op == "create":
        plan.change(tid, "stage", "dropped")
    elif op in ("merge_into", "merge_from", "hand_edit", "undo"):
        before = before if isinstance(before, dict) else {}
        after = after if isinstance(after, dict) else {}
        for key in after:
            if key in VALUE_KEYS:
                plan.change(tid, key, before.get(key), expect=after[key])
    for link in event.get("links") or []:
        if not isinstance(link, dict):
            continue
        if link.get("kind") == "page" and link.get("role") == "made":
            plan.page(link)
        else:
            plan.unlinked = True


def _plan_sub(plan, tid, event):
    op, sid = event.get("op"), event.get("sub") or ""
    subs = plan.subs(tid)
    at = next((k for k, s in enumerate(subs) if s["id"] == sid), None)
    if op == "sub_add":
        if at is None:
            return  # the line is already gone
        added = _norm("subs", [event.get("after")])
        new = [s for s in subs if s["id"] != sid]
        expect = subs if added and added[0]["text"] == subs[at]["text"] else ANY
        plan.change(tid, "subs", new, expect=expect)
        if expect is ANY:
            plan.conflicts.append((tid, "subs"))
    elif op in ("sub_done", "sub_reopen"):
        done = op == "sub_reopen"  # undoing a tick unticks; undoing an untick ticks
        if at is None:
            plan.conflicts.append((tid, "subs"))
            return
        if subs[at]["done"] == done:
            return
        new = [dict(s, done=done) if s["id"] == sid else s for s in subs]
        plan.change(tid, "subs", new)
    elif op == "sub_remove":
        removed = _norm("subs", [event.get("before")])
        if not removed:
            return
        if at is not None:
            if subs[at]["text"] != removed[0]["text"]:
                plan.conflicts.append((tid, "subs"))
            return
        plan.change(tid, "subs", subs + removed)


# ---- undo ------------------------------------------------------------------------------------------------------

def cmd_undo(home, conf, argv):
    opts, pos = _parse(argv, flags=("--yes", "--force"))
    if len(pos) != 1:
        raise tb.Usage("undo needs one entry id")
    _need_person(conf, opts)
    T = tb.text(conf)
    eid = pos[0].strip()
    session = tb.session_id(opts.get("--session"))
    tid, event, events = tb.find_event(home, conf, eid) if tb.EVENT_RE.fullmatch(eid) else (None, None, [])
    if event is None:
        raise tb.Refusal("unknown_event", [T["U10"].format(name=tb.safe(eid))])
    if eid in tb.undone(events):
        raise tb.Refusal("undone", [T["U9"]])

    targets = [(tid, event)] + _twins(home, conf, event)
    plan = Plan(home, conf)
    plan.card(tid)
    for target_tid, target in targets:
        _plan_event(plan, target_tid, target)

    force, yes = bool(opts.get("--force")), bool(opts.get("--yes"))
    page_conflicts = [p for p in plan.pages if p["conflict"]]
    if (plan.conflicts or page_conflicts) and not force:
        lines, says = [], []
        for page in page_conflicts:
            lines.append("changed\t%s" % page["ref"])
            says.append(T["U3"].format(page=tb.safe(page["title"])))
        by_thread = {}
        for ctid, key in plan.conflicts:
            whats = by_thread.setdefault(ctid, [])
            if _what(conf, key) not in whats:
                whats.append(_what(conf, key))
                lines.append("changed\t%s" % key)
        for ctid, whats in by_thread.items():
            says.append(T["U11"].format(title=tb.safe(plan.card(ctid).get("title") or ctid), what=", ".join(whats)))
        raise tb.Refusal("changed", says, lines)

    if any(not p["conflict"] for p in plan.pages) and not yes:
        return _ask(home, conf, plan, eid, [t[1]["id"] for t in targets])
    return _apply(home, conf, plan, targets, session)


def _ask(home, conf, plan, eid, skip):
    """Step 2: what the undo would do to pages and what depends on them. Nothing is written."""
    import wiki_graph
    T = tb.text(conf)
    out, says = [], []
    for page in plan.pages:
        out.append("would\t%s\t%s\t%s" % (page["action"], page["ref"], tb.one_line(page["title"], 80)))
    for page in plan.pages:
        deps = wiki_graph.dependents(home, conf, page["ref"], skip_events=skip)
        for dep in deps:
            out.append("depends\t%s\t%s\t%s\t%s" % (dep["kind"], dep["ref"], dep["title"], dep["how"]))
        if page["conflict"]:
            continue  # asked already, with U3
        if page["action"] == "retract":
            pages, threads, other = wiki_graph.counts(deps)
            says.append(T["U1"].format(page=tb.safe(page["title"]), pages=pages, threads=threads, other=other))
        else:
            says.append(T["U2"].format(page=tb.safe(page["title"])))
    out.append("confirm\t%s" % eid)
    for line in out:
        print(line)
    for say in says:
        print("say\t%s" % say)
    return 0


def _apply(home, conf, plan, targets, session):
    import history
    import log_append
    T = tb.text(conf)
    vault = tb.vault(conf)
    # Every page's new bytes are made before the first page is written: a page that cannot be changed refuses the
    # whole undo while nothing is changed yet, so no page is restored or retracted without its undo event.
    for page in plan.pages:
        ref = page["ref"]
        path = tb.page_abs(home, conf, ref)
        if page["action"] == "retract":
            try:
                page["data"] = _retracted_bytes(path.read_bytes())
            except OSError:
                page["data"] = None
            if page["data"] is None:
                raise tb.Refusal("not_a_page", lines=["page\t%s" % ref])
        else:
            page["data"] = history.read_blob(home, page["link"].get("pre"))
            if page["data"] is None:
                raise tb.Refusal("no_preimage", [T["U8"].format(page=tb.safe(page["title"]))], ["page\t%s" % ref])
    page_links, done_pages = [], []
    for page in plan.pages:
        ref = page["ref"]
        rel = "%s/%s" % (vault, ref)
        path = tb.page_abs(home, conf, ref)
        entry = history.save(home, rel, session=session) or {}
        history._write_bytes(path, page["data"])
        front, _ = tb.page_front(path)
        page_links.append({"kind": "page", "ref": ref, "role": "made", "title": tb.page_title(home, conf, ref),
                           "change": "edited" if entry.get("pre") else "unknown", "pre_id": entry.get("id") or "",
                           "pre": entry.get("pre") or "", "post": _page_hash(path), "upto": entry.get("id") or ""})
        project = str((front or {}).get("project") or "cross")
        code, message = log_append.append(home, conf, page["action"], "hg-thread", project=project, outputs=ref)
        if code:
            print("note\tlog_failed\t%s" % ref)
            print("log: %s" % message, file=sys.stderr)
        done_pages.append(page)

    for tid in plan.order:
        if plan.new.get(tid):
            tb.save_card(home, conf, plan.cards[tid])

    main_tid, main_event = targets[0]
    undo_ids = {}
    for n, (tid, target) in enumerate(targets):
        if tid in undo_ids and n:
            continue
        before = dict(plan.orig.get(tid) or {}) or None
        after = dict(plan.new.get(tid) or {}) or None
        undo = tb.append_event(home, conf, tid, "undo", T["Z1"].format(event=target["id"]), actor="person",
                               session=session, links=page_links if n == 0 else [], before=before, after=after,
                               undo_of=target["id"], pair=undo_ids.get(main_tid, "") if n else "")
        undo_ids.setdefault(tid, undo["id"])
        if n == 0:
            print("undone\t%s\t%s" % (target["id"], undo["id"]))
    if done_pages:
        print("next\tindex")
    says = []
    for page in done_pages:
        key = "U4" if page["action"] == "retract" else "U5"
        says.append(T[key].format(page=tb.safe(page["title"])))
    for tid in plan.order:
        title = tb.safe(plan.cards[tid].get("title") or tid)
        for key in plan.new.get(tid) or {}:
            says.append(T["U6"].format(what=_what(conf, key), title=title))
    if plan.unlinked:
        says.append(T["U7"].format(title=tb.safe(plan.card(main_tid).get("title") or main_tid)))
    for say in says:
        print("say\t%s" % say)
    return 0


# ---- depends and forget ----------------------------------------------------------------------------------------

def cmd_depends(home, conf, argv):
    import wiki_graph
    opts, pos = _parse(argv)
    if len(pos) != 1:
        raise tb.Usage("depends needs one page")
    ref = _page_ref(home, conf, pos[0])
    for dep in wiki_graph.dependents(home, conf, ref):
        print("depends\t%s\t%s\t%s\t%s" % (dep["kind"], dep["ref"], dep["title"], dep["how"]))
    return 0


def cmd_forget(home, conf, argv):
    import history
    opts, pos = _parse(argv)
    if len(pos) != 1:
        raise tb.Usage("forget needs one page")
    _need_person(conf, opts)
    ref = _page_ref(home, conf, pos[0])
    n = history.forget(home, "%s/%s" % (tb.vault(conf), ref))
    if n < 0:
        raise tb.Refusal("busy", detail="another hg-tool thread command is still running; run this command again")
    print("forgotten\t%s\t%d" % (ref, n))
    if n:  # with nothing saved for the page (a mistyped name, too) nothing was removed, and U12 would say it was
        print("say\t%s" % tb.text(conf)["U12"].format(page=tb.safe(tb.page_title(home, conf, ref))))
    return 0


if __name__ == "__main__":
    print("run this through hg-tool thread undo|depends|forget", file=sys.stderr)
    sys.exit(2)

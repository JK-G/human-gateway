#!/usr/bin/env python3
"""wiki_graph.py - what depends on a wiki page, and whether a page is still the one to use.

Usage: hg-tool page-status <page>...
  status<TAB><page ref><TAB>active|superseded|retracted|missing<TAB><the page to use instead, or empty>
  A page is named vault-relative (wiki/<...>.md, projects/<...>.md), with the vault folder before it, as an
  absolute path inside the folder (a Git Bash /c/... path too), or by its file stem (as a [[link]] names it). A stem
  that names pages in two folders prints one line for each. superseded_by is followed for at most 5 steps; the last
  column is the first active page of the chain, empty when the chain ends at a retracted or missing page. Exit 0;
  exit 2 with no page.

dependents(home, conf, ref) lists what would be touched by retracting or restoring a page: pages that name it in
sources, derived_from or superseded_by, or link or transclude it in their body (outside code); threads with an
active entry that links it; gates (in a folder that has them) whose inputs hold its path. Used by hg-tool thread
undo and hg-tool thread depends. Reads text only: no process, no network.
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit_registry as kr  # noqa: E402
import thread_base as tb  # noqa: E402

CHAIN_STEPS = 5
FRONT_KEYS = ("sources", "derived_from", "superseded_by")
FENCE_RE = re.compile(r"^\s*(```|~~~)")
INLINE_CODE_RE = re.compile(r"(`+)(?:(?!\1).)+?\1")
WIKILINK_RE = re.compile(r"(!?)\[\[([^\]\|#\n]+)(?:#[^\]\|\n]*)?(?:\|[^\]\n]*)?\]\]")


def _key(ref):
    ref = str(ref or "").replace("\\", "/").strip()
    return ref.casefold() if tb.WIN else ref


def _stem_key(name):
    name = str(name or "").replace("\\", "/").strip().rsplit("/", 1)[-1]
    if name.casefold().endswith(".md"):
        name = name[:-3]
    return name.strip().casefold()


def page_files(home_dir, conf):
    """(vault-relative ref, path) of every page under <vault>/wiki/ and <vault>/projects/. The meta files are not
    pages; neither is anything under a folder or file whose name starts with _ (a template). The generated index
    files live at the vault root, outside both folders, so a page whose name starts with "index" is a page."""
    vault = Path(home_dir) / tb.vault(conf)
    out = []
    for top in ("wiki", "projects"):
        base = vault / top
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.md")):
            rel = path.relative_to(vault).as_posix()
            name = path.name
            if name in kr.META_FILES or any(part.startswith("_") for part in rel.split("/")):
                continue
            out.append((rel, path))
    return out


def normalize_ref(home_dir, conf, value, pages=None):
    """The vault-relative ref of a page named in any of the accepted forms, or '' when it names none. A stem that
    names no page, or two, gives '' (refs_of lists every page a stem names). A path is returned even when the page
    does not exist (it is then missing)."""
    refs = refs_of(home_dir, conf, value, pages)
    return refs[0] if len(refs) == 1 else ""


def refs_of(home_dir, conf, value, pages=None):
    """Every vault-relative ref a name stands for: one for a path, each page a stem names (several when pages in
    two folders share the stem), [] for none."""
    raw = str(value or "").strip().strip('"').strip("'")
    if raw.startswith("[[") and raw.endswith("]]"):
        raw = raw[2:-2].split("|")[0].split("#")[0]
    raw = raw.replace("\\", "/").strip()
    if not raw:
        return []
    vault = tb.vault(conf)
    if tb.WIN:
        drive = re.match(r"^/([A-Za-z])(/|$)", raw)  # a Git Bash path: /c/Users/... is C:/Users/...
        if drive:
            raw = "%s:/%s" % (drive.group(1).upper(), raw[3:])
    if re.match(r"^([A-Za-z]:)?/", raw):
        try:
            raw = Path(raw).resolve().relative_to((Path(home_dir) / vault).resolve()).as_posix()
        except (ValueError, OSError):
            return []
    while raw.startswith("./"):
        raw = raw[2:]
    if raw.casefold().startswith(vault.casefold() + "/"):
        raw = raw[len(vault) + 1:]
    low = raw.casefold()
    if (low.startswith("wiki/") or low.startswith("projects/")) and "/../" not in "/%s/" % low:
        return [raw if low.endswith(".md") else raw + ".md"]
    if "/" in raw:
        return []  # a path outside the page folders; only a bare stem is looked up
    want = _stem_key(raw)
    return [ref for ref, _ in (pages if pages is not None else page_files(home_dir, conf))
            if _stem_key(ref) == want]


def _entries(value):
    if value is None or value == "":
        return []
    if isinstance(value, (list, tuple)):
        return [str(v) for v in value if v is not None]
    return [str(value)]


def _body_links(body):
    """[(stem key, how)] of the wikilinks of a body outside fenced and inline code."""
    out, fenced, fence = [], False, ""
    for line in body.split("\n"):
        m = FENCE_RE.match(line)
        if m:
            if not fenced:
                fenced, fence = True, m.group(1)
            elif m.group(1) == fence:
                fenced = False
            continue
        if fenced:
            continue
        line = INLINE_CODE_RE.sub("", line)
        for bang, target in WIKILINK_RE.findall(line):
            out.append((_stem_key(target), "transclude" if bang else "link"))
    return out


def dependents(home_dir, conf, ref, skip_events=()):
    """[{"kind": page|thread|gate, "ref", "title", "how"}] of what depends on the page `ref` (vault-relative).
    skip_events: event ids not to count (the entry an undo is about to cancel)."""
    home_dir = Path(home_dir)
    target = normalize_ref(home_dir, conf, ref) or str(ref)
    want, stem = _key(target), _stem_key(target)
    vault = tb.vault(conf)
    out, seen = [], set()

    def add(kind, dep_ref, title, how):
        if (kind, dep_ref, how) not in seen:
            seen.add((kind, dep_ref, how))
            out.append({"kind": kind, "ref": dep_ref, "title": tb.one_line(title, 80), "how": how})

    pages = page_files(home_dir, conf)
    for rel, path in pages:
        if _key(rel) == want:
            continue
        data, body = tb.page_front(path)
        if data is None:
            continue
        hows = []
        for key in FRONT_KEYS:
            for entry in _entries(data.get(key)):
                entry = entry.replace("\\", "/").strip()
                if entry.casefold().startswith(vault.casefold() + "/"):
                    entry = entry[len(vault) + 1:]
                if _key(entry) == want:
                    hows.append(key)
        for link_stem, how in _body_links(body):
            if link_stem == stem:
                hows.append(how)
        for how in hows:
            add("page", rel, tb.page_title(home_dir, conf, rel), how)

    skip = set(skip_events or ())
    for tid in tb.list_ids(home_dir, conf):
        events = tb.read_events(home_dir, conf, tid)
        hows = []
        for event in tb.active(events):
            if event.get("id") in skip:
                continue
            for link in event.get("links") or []:
                if isinstance(link, dict) and link.get("kind") == "page" and _key(link.get("ref")) == want:
                    hows.append("made" if link.get("role") == "made" else "ref")
        if hows:
            card = tb.load_card(home_dir, conf, tid) or {}
            for how in hows:
                add("thread", tid, card.get("title") or tid, how)

    gates_dir = home_dir / "gates"
    if gates_dir.is_dir():
        try:
            import gate  # imported here: only a folder with gates needs it
            repo_rel = _key("%s/%s" % (vault, target))
            for path in sorted(gates_dir.glob("*.md")):
                if not gate.is_gate_file(path):
                    continue
                try:
                    meta = gate.meta_of(path.read_text(encoding="utf-8", errors="replace"))
                except OSError:
                    continue
                inputs, _ = gate.terms_of(meta)
                if any(_key(i) == repo_rel for i in inputs):
                    add("gate", path.stem, str(meta.get("title") or path.stem), "input")
        except Exception:
            pass
    return out


def counts(deps):
    """(pages, threads, other) as U1 names them: distinct pages, distinct threads, everything else."""
    pages = {d["ref"] for d in deps if d["kind"] == "page"}
    threads = {d["ref"] for d in deps if d["kind"] == "thread"}
    other = {(d["kind"], d["ref"]) for d in deps if d["kind"] not in ("page", "thread")}
    return len(pages), len(threads), len(other)


def status(home_dir, conf, ref, pages=None):
    """(status, the page to use instead or '') of one page ref. superseded_by is followed for at most 5 steps."""
    state, nxt = tb.page_status(home_dir, conf, ref)
    if state != "superseded":
        return state, ""
    seen = {_key(ref)}
    for _ in range(CHAIN_STEPS):
        cand = normalize_ref(home_dir, conf, nxt, pages)
        if not cand or _key(cand) in seen:
            return state, ""
        seen.add(_key(cand))
        cand_state, cand_next = tb.page_status(home_dir, conf, cand)
        if cand_state == "active":
            return state, cand
        if cand_state != "superseded":
            return state, ""
        nxt = cand_next
    return state, ""


def main(argv):
    kr.stdio_utf8()
    args = list(argv)
    if not args or args[0] != "status":
        print("usage: wiki_graph.py status <page>...", file=sys.stderr)
        return 2
    names = args[1:]
    if not names:
        print("page-status: name at least one page", file=sys.stderr)
        return 2
    home_dir = tb.home() or kr.kit_root()
    conf = kr.load_conf(home_dir)
    pages = page_files(home_dir, conf)
    for name in names:
        refs = refs_of(home_dir, conf, name, pages)
        if not refs:
            print("status\t%s\tmissing\t" % tb.one_line(name))
        for ref in refs:
            state, instead = status(home_dir, conf, ref, pages)
            print("status\t%s\t%s\t%s" % (ref, state, instead))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

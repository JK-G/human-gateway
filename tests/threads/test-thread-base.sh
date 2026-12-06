#!/usr/bin/env bash
# test-thread-base.sh - the shared layer of threads and the wiring around it: thread_base.py (the card, the log, the
# lock, the per-machine scope file, the session record as it is read, made_link, the sentence table), the dispatcher
# hg-tool thread (exit codes, the never rule, the lock), the Stop hook, the session start reading stdin, the guards
# that keep a card and its log out of reach of Write, Bash and PowerShell, and the thread folder as a private
# folder everywhere a private path is checked. Self-contained, no network, no model. Exit nonzero on failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TOOLS="$PLUGIN/tools"
WORDS="$REPO_ROOT/tests/solo/words.py"
TMP="$(temp_dir hg-thread-base)"
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_PROJECT_DIR OneDrive OneDriveCommercial OneDriveConsumer
# A suite is often run from inside a Claude Code session: nothing of that session may leak into it.
unset CLAUDE_CODE_SESSION_ID HG_SESSION_ID HG_HOME CLAUDE_ENV_FILE
export CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ATTENDED=1
export KIT_TODAY=2026-12-03
export CLAUDE_PLUGIN_DATA="$TMP/data"   # the places file of this test, never the user's own cache
export HG_RECORD_DATA="$TMP/record"     # which folders this computer records, for this test only
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok   - $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
t()    { if eval "$1"; then ok "$2"; else bad "$2" "${3:-}"; fi; }
has()  { printf '%s' "$1" | grep -qF -- "$2"; }
count_py() {  # count_py <output of a Python block that prints ok/FAIL lines>
  local out="$1" n
  printf '%s\n' "$out"
  n="$(printf '%s\n' "$out" | grep -c '^ok   - ')"; PASS=$((PASS + n))
  n="$(printf '%s\n' "$out" | grep -c '^FAIL - ')"; FAIL=$((FAIL + n))
  printf '%s\n' "$out" | grep -q '^DONE$' || bad "the Python block ran to its end" "$(printf '%s\n' "$out" | tail -n 5)"
}

H="$TMP/home"
hg setup --personal --new --root "$H" --language en >/dev/null
t '[ -f "$H/.claude/hg.json" ]' "the fixture home is an hg folder"
mkdir -p "$TMP/record"

# --- thread_base, from Python -------------------------------------------------------------------------------
out="$(cd "$TMP" && $PY - "$TOOLS" "$H" "$TMP" "$REPO_ROOT/tests/solo" <<'PY' 2>&1
import datetime, json, os, subprocess, sys, time
from pathlib import Path
TOOLS, H, TMP, SOLO = sys.argv[1:5]
sys.path.insert(0, TOOLS); sys.path.insert(0, SOLO)
import kit_registry as kr
import thread_base as tb
import words

def check(cond, label, detail=""):
    print(("ok   - %s" if cond else "FAIL - %s") % label)
    if not cond and detail:
        print("       %s" % detail)

conf = kr.load_conf(H)
home = Path(H)

# the card: flow and block lists, a hand-added key, a subtask with no id, a broken card
text = ("---\ntype: thread\ntitle: Acme Notes launch\naliases:\n  - launch\n  - start of sales\ntags: [web, sales]\n"
        "stage: next\nfolders: []\nmine: kept\ncreated: 2026-12-01\n---\nA line before.\n\n"
        "## State\nCopy is ready.\n\n## Next\n- [ ] write the page ^a1b\n- [x] pick a name\nloose line\n\n"
        "## Notes\nfree text\n")
card = tb.parse_card(text)
check(card["aliases"] == ["launch", "start of sales"] and card["tags"] == ["web", "sales"],
      "parse_card reads block and flow lists", repr(card))
check(card["stage"] == "next" and card["title"] == "Acme Notes launch" and not card["broken"], "parse_card reads scalars")
check(card["extra"] == ["mine: kept"], "a hand-added key is kept as it is", repr(card["extra"]))
check([s["id"] for s in card["subs"]] == ["a1b", ""] and card["subs"][1]["done"], "a subtask line with no id has id ''")
check(card["next_extra"] == ["loose line"] and card["rest"].startswith("## Notes"), "lines that are not subtasks stay")
again = tb.parse_card(tb.render_card(card))
owned = tb.SCALAR_KEYS + tb.LIST_KEYS + ("extra", "preamble", "state", "subs", "next_extra", "rest", "headings")
check(all(again[k] == card[k] for k in owned), "render_card then parse_card gives the card back",
      repr([k for k in owned if again[k] != card[k]]))
check("mine: kept" in tb.render_card(card), "the hand-added key is written back")
check(tb.parse_card("no frontmatter at all\n")["broken"], "a card with no frontmatter is broken")
broken = tb.parse_card("---\ntitle: [unclosed\n---\n## State\nstill here\n")
check(broken["broken"] and broken["state"] == "still here", "a card whose frontmatter fails keeps its body",
      repr(broken))

# accept_card leaves the card file alone
tb.ensure_dirs(home, conf)
cpath = tb.card_path(home, conf, "layout")
raw = "---\r\ntype: thread\r\ntitle: Layout\r\ntags:\r\n  - a\r\n---\r\n## State\r\n\r\n## Next\r\n"
cpath.write_bytes(raw.encode("utf-8"))
tb.accept_card(home, "layout", raw)
check(cpath.read_bytes() == raw.encode("utf-8"), "accept_card leaves the card file as it is")
check(tb.shadow_path(home, "layout").read_text(encoding="utf-8") == raw.replace("\r\n", "\n"),
      "accept_card stores the accepted text with LF")
check((tb.threads_dir(home, conf) / ".gitignore").read_text(encoding="utf-8") == "*\n",
      "the threads folder hides itself from git")

# events, undo, and undo of an undo
c = tb.new_card("Acme Notes launch"); c["id"] = "acme-notes-launch"; c["aliases"] = ["launch"]
tb.save_card(home, conf, c)
e1 = tb.append_event(home, conf, c["id"], "create", "created", actor="person")
e2 = tb.append_event(home, conf, c["id"], "note", "a note")
u1 = tb.append_event(home, conf, c["id"], "undo", "undo the note", undo_of=e2["id"])
ev = tb.read_events(home, conf, c["id"])
check([e["id"] for e in tb.active(ev)] == [e1["id"], u1["id"]], "an undone event is not active")
u2 = tb.append_event(home, conf, c["id"], "undo", "undo the undo", undo_of=u1["id"])
ev = tb.read_events(home, conf, c["id"])
check(e2["id"] in [e["id"] for e in tb.active(ev)] and u1["id"] not in [e["id"] for e in tb.active(ev)],
      "undoing an undo brings its target back")
check(tb.find_event(home, conf, e2["id"])[0] == c["id"], "find_event finds the thread of an event")
try:
    tb.append_event(home, conf, c["id"], "bogus", "x"); check(False, "an unknown op is refused")
except ValueError:
    check(True, "an unknown op is refused")

# index order: newest activity first, then id
for tid, day in (("older", "2026-12-01"), ("newer", "2026-12-02"), ("also-newer", "2026-12-02")):
    cc = tb.new_card(tid); cc["id"] = tid; tb.save_card(home, conf, cc)
    os.environ["KIT_TODAY"] = day
    tb.append_event(home, conf, tid, "create", "created")
os.environ["KIT_TODAY"] = "2026-12-03"
order = [r["id"] for r in tb.index(home, conf)]
check(order[:1] == ["acme-notes-launch"] and order.index("also-newer") < order.index("newer") < order.index("older"),
      "index lists the newest activity first, then by id", repr(order))

# resolve: by id, title, alias, and through merged_into
check(tb.resolve(home, conf, "acme-notes-launch") == "acme-notes-launch", "resolve by id")
check(tb.resolve(home, conf, "ACME notes LAUNCH") == "acme-notes-launch", "resolve by title, case folded")
check(tb.resolve(home, conf, "Launch") == "acme-notes-launch", "resolve by alias")
m = tb.new_card("Old name"); m["id"] = "old-name"; m["merged_into"] = "acme-notes-launch"; tb.save_card(home, conf, m)
check(tb.resolve(home, conf, "old-name") == "acme-notes-launch", "a joined card resolves to its target")
check(tb.resolve(home, conf, "nothing like it") is None, "an unknown name resolves to None")

# the lock
lock_file = home / ".gateway" / "threads" / "lock"
holder = ("import sys, time; sys.path.insert(0, %r); import thread_base as tb\n"
          "with tb.lock(%r) as held:\n    open(%r, 'w').write(str(held))\n    time.sleep(3)\n"
          % (TOOLS, H, str(Path(TMP) / "held")))
proc = subprocess.Popen([sys.executable, "-c", holder])
for _ in range(200):
    if (Path(TMP) / "held").exists():
        break
    time.sleep(0.05)
with tb.lock(home, wait=0.3) as held:
    check(held is False, "a second process does not get the lock while the first holds it")
proc.wait()
check(not lock_file.exists(), "the lock file is gone when the holder ends")
lock_file.parent.mkdir(parents=True, exist_ok=True)
lock_file.write_text("1\n")
old = time.time() - 60
os.utime(str(lock_file), (old, old))
with tb.lock(home, wait=0.3) as held:
    check(held is True, "a lock file 60 seconds old is taken over")
    with tb.lock(home, wait=0.0) as inner:
        check(inner is True, "the lock is reentrant inside one process")
cc = tb.new_card("Many"); cc["id"] = "many"; tb.save_card(home, conf, cc)
writer = ("import sys; sys.path.insert(0, %r); import thread_base as tb, kit_registry as kr\n"
          "conf = kr.load_conf(%r)\n"
          "for i in range(25): tb.append_event(%r, conf, 'many', 'note', 'w%%s %%d' %% (sys.argv[1], i))\n"
          % (TOOLS, H, H))
procs = [subprocess.Popen([sys.executable, "-c", writer, str(n)]) for n in range(4)]
for p in procs:
    p.wait()
many = tb.read_events(home, conf, "many")
check(len(many) == 100 and len({e["id"] for e in many}) == 100,
      "four processes appending 25 events each leave 100 lines with 100 ids", "%d lines" % len(many))

# data_dir and the scope file
check(str(tb.data_dir()) == str(Path(os.environ["HG_RECORD_DATA"])), "data_dir follows HG_RECORD_DATA")
saved = os.environ.pop("HG_RECORD_DATA")
check(tb.data_dir() is None and tb.scope() == tb.empty_scope(), "no HG_RECORD_DATA: no data dir, an empty scope")
check(tb.write_scope({"mode": "all"}) is False, "no HG_RECORD_DATA: the scope is not written")
os.environ["HG_RECORD_DATA"] = saved
check(tb.recorded(str(Path(TMP) / "anywhere"))[1] == "off", "no scope file: nothing outside an hg folder is recorded")
check(tb.recorded(str(Path(TMP) / "anywhere"), hg_folder=True) == (True, "home"), "no scope file: an hg folder is")
N, E, L, O = (str(Path(TMP) / x) for x in ("never-here", "excluded", "linked", "other"))
for d in (N, E, L, O, str(Path(TMP) / "copy-a"), str(Path(TMP) / "copy-b")):
    os.makedirs(d, exist_ok=True)
sc = {"mode": "all", "home": tb.norm_folder(H), "never": [tb.norm_folder(N)], "exclude": [tb.norm_folder(E)],
      "link": [tb.norm_folder(L)]}
check(tb.write_scope(sc), "write_scope writes the file")
lines = (Path(os.environ["HG_RECORD_DATA"]) / tb.SCOPE_FILE).read_text(encoding="utf-8").splitlines()
check([ln.split(" ")[0] for ln in lines] == ["never", "exclude", "link", "home", "mode"],
      "the scope file is written as never, exclude, link, home, mode", repr(lines))
read = tb.scope()
check(read["never"] == sc["never"] and read["home"] == sc["home"] and read["mode"] == "all", "scope reads it back")
check(tb.recorded(N) == (False, "never"), "a never folder is not recorded")
check(tb.recorded(str(Path(N) / "sub")) == (False, "never"), "a folder inside a never folder is not recorded")
check(tb.recorded(E) == (False, "exclude"), "an excluded folder is not recorded")
check(tb.recorded(H) == (True, "home"), "home is recorded")
check(tb.recorded(O) == (True, "all"), "mode all records any other folder")
check(tb.recorded(N, hg_folder=True) == (False, "never"), "never wins over an hg folder")
sc["mode"] = "linked"; tb.write_scope(sc)
check(tb.recorded(L) == (True, "link"), "mode linked records a linked folder")
check(tb.recorded(O) == (False, "off"), "mode linked does not record another folder")
sc["home"] = ""; tb.write_scope(sc)
check(tb.recorded(L) == (False, "off"), "no home in the scope: nothing outside an hg folder is recorded")
sc["home"] = tb.norm_folder(H); sc["mode"] = "all"
sc["never"].append(tb.norm_folder(str(Path(TMP) / "copy")) + "*"); tb.write_scope(sc)
check(tb.scope()["never"][-1].endswith("*"), "a line that ends in * is read with its star")
check(tb.recorded(str(Path(TMP) / "copy-b")) == (False, "never"), "a never line with * covers the folders beside it")
check(tb.never_hit(str(Path(N) / "file.md")) and not tb.never_hit(O), "never_hit for a file path and another folder")
try:
    tb.guard_never(conf, O, str(Path(N) / "x.md"))
    check(False, "guard_never refuses a path in a never folder")
except tb.Refusal as exc:
    check(exc.reason == "never" and exc.says == [tb.text(conf)["R7"]], "guard_never refuses with R7")
try:
    tb.guard_never(conf, O, "")
    check(True, "guard_never lets other paths through")
except tb.Refusal:
    check(False, "guard_never lets other paths through")
check(tb.left_out(E) and tb.left_out(N) and not tb.left_out(O), "left_out covers never and exclude only")
check(tb.outside(H, O) and not tb.outside(H, str(Path(H) / "vault")), "outside: another folder, not a folder of home")
check(tb.folder_match([L], str(Path(L) / "src")) and not tb.folder_match([L], O) and not tb.folder_match([L], ""),
      "folder_match: a folder inside a card's folder")

# attended, seen, session_id, session_folder
check(tb.attended(), "a cli session with a person is attended")
os.environ["CLAUDE_CODE_ENTRYPOINT"] = "sdk-cli"
check(not tb.attended(), "sdk-cli is not attended")
os.environ["CLAUDE_CODE_ENTRYPOINT"] = "cli"; os.environ["CLAUDE_CODE_SESSION_ATTENDED"] = "0"
check(not tb.attended(), "CLAUDE_CODE_SESSION_ATTENDED=0 is not attended")
os.environ["CLAUDE_CODE_SESSION_ATTENDED"] = "1"
check(not tb.seen(O) and not tb.seen(O, remember=True) and tb.seen(O), "seen: told once, then remembered")
SID_A, SID_B, SID_C = "aaaaaaaa-1111-2222-3333-444444444444", "bbbbbbbb-1111", "cccccccc-1111"
os.environ["HG_SESSION_ID"] = SID_C
check(tb.session_id() == SID_C, "session_id falls back to HG_SESSION_ID")
os.environ["CLAUDE_CODE_SESSION_ID"] = SID_B
check(tb.session_id() == SID_B, "CLAUDE_CODE_SESSION_ID comes before HG_SESSION_ID")
check(tb.session_id(SID_A) == SID_A and tb.session_id("bad id!") == SID_B, "--session comes first; a bad one is skipped")
del os.environ["CLAUDE_CODE_SESSION_ID"], os.environ["HG_SESSION_ID"]
check(tb.session_id() == "", "no session: ''")
tb.write_atomic(tb.session_file(home, SID_A), json.dumps({"id": SID_A, "folder": L, "folder_shown": O}))
os.environ["CLAUDE_PROJECT_DIR"] = E
check(tb.session_folder(home, SID_A) == O, "session_folder takes the folder its record shows")
check(tb.session_folder(home, SID_B) == E, "no record: session_folder takes CLAUDE_PROJECT_DIR")
del os.environ["CLAUDE_PROJECT_DIR"]
check(tb.session_folder(home, "") == os.getcwd(), "else the working directory")

# made_link and unlogged_pages
wiki = home / "vault" / "wiki"; wiki.mkdir(parents=True, exist_ok=True)
for name in ("a", "b", "c"):
    (wiki / ("%s.md" % name)).write_text("---\ntitle: Page %s\n---\nbody\n" % name.upper(), encoding="utf-8")
index_file = tb.history_dir(home) / "index.jsonl"
def saved_version(hid, page, existed=True, pre=None, session=SID_A):
    entry = {"id": hid, "path": "vault/wiki/%s" % page, "session": session, "existed": existed, "tool": "Edit"}
    if pre:
        entry["pre"] = pre
    tb.append_line(index_file, entry)
lt = tb.new_card("Pages"); lt["id"] = "pages"; tb.save_card(home, conf, lt)
check(tb.made_link(home, conf, "wiki/a.md", SID_A)["change"] == "unknown", "made_link: no saved version, unknown")
for n in (1, 2, 3):
    saved_version("h%d" % n, "a.md", pre="p%d" % n)
link = tb.made_link(home, conf, "wiki/a.md", SID_A)
check((link["change"], link["pre"], link["pre_id"], link["upto"]) == ("edited", "p1", "h1", "h3"),
      "made_link: three versions then a log, the oldest is the earlier version and upto the newest", repr(link))
check(link["title"] == "Page A", "made_link takes the page title")
check("wiki/a.md" in tb.unlogged_pages(home, conf, SID_A), "unlogged_pages lists a page no entry covers yet")
tb.append_event(home, conf, "pages", "note", "wrote a", session=SID_A, links=[link])
check("wiki/a.md" not in tb.unlogged_pages(home, conf, SID_A), "a logged page is not listed")
again = tb.made_link(home, conf, "wiki/a.md", SID_A)
check((again["change"], again["pre"], again["upto"]) == ("edited", "p1", "h3"),
      "made_link: logged again with nothing new, the same values", repr(again))
saved_version("h4", "a.md", pre="p4"); saved_version("h5", "a.md", pre="p5")
more = tb.made_link(home, conf, "wiki/a.md", SID_A)
check((more["change"], more["pre"], more["pre_id"], more["upto"]) == ("edited", "p4", "h4", "h5"),
      "made_link: two more versions, the first of them", repr(more))
check("wiki/a.md" in tb.unlogged_pages(home, conf, SID_A), "a page written again after its entry is listed again")
saved_version("h6", "b.md")
check(tb.made_link(home, conf, "wiki/b.md", SID_A)["change"] == "unknown", "made_link: a version with no pre, unknown")
saved_version("h7", "c.md", existed=False)
check(tb.made_link(home, conf, "wiki/c.md", SID_A)["change"] == "created", "made_link: a page that did not exist")
check(tb.made_link(home, conf, "wiki/c.md", "")["change"] == "unknown", "made_link: no session id, unknown")
check(sorted(tb.unlogged_pages(home, conf, SID_A)) == ["wiki/a.md", "wiki/b.md", "wiki/c.md"],
      "unlogged_pages lists every page of the session no entry covers", repr(tb.unlogged_pages(home, conf, SID_A)))

# no_thread_sessions
def record(sid, folder, last, age_days=0):
    path = tb.session_file(home, sid)
    tb.write_atomic(path, json.dumps({"id": sid, "kind": "interactive", "folder": folder, "files": {"x.md": 1},
                                      "last": last, "started": last, "title": "t"}))
    if age_days:
        when = time.time() - age_days * 86400
        os.utime(str(path), (when, when))
record("waiting-1111", O, "2026-12-02T10:00:00Z")
record("oldfile-1111", O, "2026-12-02T10:00:00Z", age_days=30)
record("excluded-1111", E, "2026-12-02T10:00:00Z")
rows = [r["session"] for r in tb.no_thread_sessions(home, datetime.date(2026, 12, 3))]
check("waiting-1111" in rows, "no_thread_sessions lists a session with changed files and no thread", repr(rows))
check("oldfile-1111" not in rows, "a record whose file is 30 days old is not opened")
check("excluded-1111" not in rows, "a record of an excluded folder is not listed")
check(SID_A not in rows, "a session that logged to a thread is not listed")

# link_state
(wiki / "gone.md").write_text("---\ntitle: Gone\nstatus: retracted\n---\nx\n", encoding="utf-8")
check(tb.link_state(home, conf, {"kind": "page", "ref": "wiki/gone.md"}) == "retracted", "link_state: retracted")
check(tb.link_state(home, conf, {"kind": "page", "ref": "wiki/none.md"}) == "missing", "link_state: missing page")
check(tb.link_state(home, conf, {"kind": "thread", "ref": "pages"}) == "current", "link_state: a thread")

# the sentence table
check(set(tb.TEXT[True]) == set(tb.TEXT[False]), "TEXT has the same keys in both languages",
      repr(set(tb.TEXT[True]) ^ set(tb.TEXT[False])))
dashes = [k for lang in (True, False) for k, v in tb.TEXT[lang].items() if chr(0x2014) in v or chr(0x2013) in v]
check(not dashes, "no dash characters in TEXT", repr(dashes))
hits = [(k, words.hits(v)) for lang in (True, False) for k, v in tb.TEXT[lang].items()
        if k not in tb.SHARED_ONLY and words.hits(v)]
check(not hits, "words.py finds nothing in TEXT", repr(hits))
print("DONE")
PY
)"
count_py "$out"

# --- HG_RECORD_DATA, not the plugin data folder -------------------------------------------------------------
line="$(grep -n 'export HG_RECORD_DATA=' "$PLUGIN/bin/hg-tool")"
t '[ -n "$line" ] && ! has "$line" CLAUDE_PLUGIN_DATA' "bin/hg-tool exports HG_RECORD_DATA without the plugin data variable" "$line"
got="$(CLAUDE_PLUGIN_DATA="$TMP/other" $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.data_dir().as_posix())' "$TOOLS")"
t '[ "$got" = "$HG_RECORD_DATA" ]' "data_dir ignores CLAUDE_PLUGIN_DATA" "$got"
out="$(env -u HG_RECORD_DATA HOME=/home/x bash -c 'eval "$(grep "^export HG_RECORD_DATA=" "$1")"; printf %s "$HG_RECORD_DATA"' _ "$PLUGIN/bin/hg-tool")"
t '[ "$out" = /home/x/.cache/hg ]' "HG_RECORD_DATA defaults to ~/.cache/hg" "$out"
out="$(env -u HG_RECORD_DATA -u HOME bash -c 'eval "$(grep "^export HG_RECORD_DATA=" "$1")"; printf %s "$HG_RECORD_DATA"' _ "$PLUGIN/bin/hg-tool")"
t '[ -z "$out" ]' "with HOME unset HG_RECORD_DATA stays empty" "$out"

# --- the dispatcher ---------------------------------------------------------------------------------------------
P="$TMP/plain"; mkdir -p "$P"
rm -f "$HG_RECORD_DATA/record-scope"
out="$(cd "$P" && CLAUDE_PROJECT_DIR="$P" hg thread bogus 2>&1)"; rc=$?
t '[ $rc -eq 2 ] && has "$out" "usage: hg-tool thread"' "an unknown subcommand: usage, exit 2" "$rc $out"
out="$(cd "$P" && CLAUDE_PROJECT_DIR="$P" hg thread 2>&1)"; rc=$?
t '[ $rc -eq 2 ]' "no subcommand: exit 2" "$rc $out"
out="$(CLAUDE_PROJECT_DIR="$H" $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import threads; threads.ROUTES["list"] = "thread_module_not_there"; sys.exit(threads.main(["list"]))' "$TOOLS" 2>&1)"; rc=$?
t '[ $rc -eq 3 ] && has "$out" "thread: '"'"'list'"'"' is not built yet"' "a module not built: exit 3 with its message" "$rc $out"
out="$(cd "$P" && CLAUDE_PROJECT_DIR="$P" hg thread new 'A title' 2>/dev/null)"; rc=$?
t '[ $rc -eq 1 ] && [ "$out" = "refused	setup" ]' "outside any home: refused setup" "$rc $out"
mkdir -p "$H/.gateway/threads"; : > "$H/.gateway/threads/lock"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" HG_LOCK_WAIT=0.3 hg thread new 'A title' 2>"$TMP/err")"; rc=$?
t '[ $rc -eq 1 ] && [ "$out" = "refused	busy" ] && grep -q "still running" "$TMP/err"' "the lock file held: refused busy" "$rc $out $(cat "$TMP/err")"
rm -f "$H/.gateway/threads/lock"
N="$TMP/never-folder"; mkdir -p "$N"
nf="$($PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.folder_forms(sys.argv[2])[0])' "$TOOLS" "$N")"
printf 'never %s\nhome %s\n' "$nf" "$($PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.norm_folder(sys.argv[2]))' "$TOOLS" "$H")" > "$HG_RECORD_DATA/record-scope"
R7="$($PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.TEXT[False]["R7"])' "$TOOLS")"
out="$(cd "$N" && CLAUDE_PROJECT_DIR="$N" HG_HOME="$H" hg thread new 'From a never folder' 2>/dev/null)"; rc=$?
t '[ $rc -eq 1 ] && [ "$out" = "$(printf "refused\tnever\nsay\t%s" "$R7")" ]' "new in a never folder: refused never with R7" "$rc $out"
t '[ ! -e "$H/vault/threads/from-a-never-folder.md" ]' "nothing was written for the never folder"
rm -f "$HG_RECORD_DATA/record-scope"

# --- the Stop hook and the session start ------------------------------------------------------------------------
rm -f "$H/DASHBOARD.md"
out="$(printf '{"session_id":"dddddddd-1111","hook_event_name":"Stop","cwd":%s}' "$(json_str "$H")" | CLAUDE_PROJECT_DIR="$H" hg stop 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "hg stop with a payload prints nothing and exits 0" "$rc $out"
t '[ -f "$H/DASHBOARD.md" ]' "hg stop refreshes DASHBOARD.md"
out="$(CLAUDE_PROJECT_DIR="$H" hg stop </dev/null 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "hg stop with </dev/null prints nothing and exits 0" "$rc $out"
out="$(printf 'garbage{' | CLAUDE_PROJECT_DIR="$H" hg stop 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "hg stop with garbage prints nothing and exits 0" "$rc $out"
out="$(CLAUDE_PROJECT_DIR="$P" hg stop </dev/null 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ] && [ ! -e "$P/DASHBOARD.md" ]' "hg stop is silent outside an hg folder" "$rc $out"
before="$(CLAUDE_PROJECT_DIR="$H" $PY -S "$TOOLS/session_start.py" </dev/null)"
t 'has "$before" "Run hg-tool only with the Bash tool"' "hg session-start </dev/null prints the rules" "$before"
out="$(CLAUDE_PROJECT_DIR="$H" hg session-start </dev/null 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ "$out" = "$before" ]' "hg session-start </dev/null prints the rules as before" "$out"
out="$(printf '{"session_id":"dddddddd-1111","source":"startup"}' | CLAUDE_PROJECT_DIR="$H" hg session-start 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "Run hg-tool only with the Bash tool"' "hg session-start with a payload prints the rules" "$out"
out="$(printf '{"session_id":"dddddddd-1111","reason":"exit"}' | CLAUDE_PROJECT_DIR="$H" hg journal 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "hg journal with a payload prints nothing and exits 0" "$rc $out"

# --- the guards -------------------------------------------------------------------------------------------------
write_payload() { printf '{"tool_name":%s,"tool_input":{"file_path":%s},"cwd":%s}' "$(json_str "$1")" "$(json_str "$2")" "$(json_str "$H")"; }
cmd_payload() { printf '{"tool_name":%s,"tool_input":{"command":%s},"cwd":%s}' "$(json_str "$1")" "$(json_str "$2")" "$(json_str "$H")"; }
write_payload Edit "$H/vault/threads/x.md" | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-write 2>"$TMP/err"; rc=$?
t '[ $rc -eq 2 ] && grep -q "written only by hg-tool thread" "$TMP/err"' "guard-write denies an Edit of a card" "$rc $(cat "$TMP/err")"
write_payload Write "$H/vault/threads/log/x.jsonl" | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-write 2>/dev/null; rc=$?
t '[ $rc -eq 2 ]' "guard-write denies a Write of a thread log" "$rc"
write_payload Edit "$H/vault/wiki/a.md" | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-write 2>/dev/null; rc=$?
t '[ $rc -eq 0 ]' "guard-write still allows a wiki page" "$rc"
write_payload Edit "$H/vault/threads/x.md" | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=1 hg guard-write 2>/dev/null; rc=$?
t '[ $rc -eq 0 ]' "HG_GUARD_BYPASS=1 skips the deny" "$rc"
printf 'not json' | CLAUDE_PROJECT_DIR="$H" hg guard-write >/dev/null 2>&1; rc=$?
t '[ $rc -eq 0 ]' "guard-write fails open on garbage" "$rc"
cmd_payload Bash 'echo x > vault/threads/x.md' | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-bash >/dev/null 2>&1; rc=$?
t '[ $rc -eq 2 ]' "guard-bash blocks a redirect into vault/threads/" "$rc"
cmd_payload Bash "hg-tool thread list" | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-bash >/dev/null 2>&1; rc=$?
t '[ $rc -eq 0 ]' "guard-bash lets hg-tool thread list through" "$rc"
cmd_payload PowerShell 'Set-Content vault/threads/x.md "x"' | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-ps >/dev/null 2>&1; rc=$?
t '[ $rc -eq 2 ]' "guard-ps blocks a command that names vault/threads/" "$rc"
cmd_payload PowerShell 'Get-ChildItem vault/wiki' | CLAUDE_PROJECT_DIR="$H" HG_GUARD_BYPASS=0 hg guard-ps >/dev/null 2>&1; rc=$?
t '[ $rc -eq 0 ]' "guard-ps still lets another folder through" "$rc"

# --- the thread folder is private everywhere --------------------------------------------------------------------
out="$($PY - "$TOOLS" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, scan
def check(cond, label):
    print(("ok   - %s" if cond else "FAIL - %s") % label)
check("vault/threads/" in kr.private_prefixes() and kr.is_private("vault/threads/x.md"), "kr: vault/threads/ is private")
check(scan.is_private("vault/threads/log/x.jsonl", "vault"), "scan: vault/threads/ is private")
check(kr.private_prefixes(dict(kr.DEFAULTS, VAULT_DIR="kb")) == scan.private_prefixes("kb"), "kr and scan agree")
for text in ("vault/threads/x.md", "../threads/log/x.jsonl", "[[threads/x]]", "see vault\\threads\\x-y.md here"):
    check(kr.names_private_path(text), "names_private_path is true for %s" % text)
for text in ("threads/x.md", "wiki/threads-overview.md", "myvault/threads/x.md"):
    check(not kr.names_private_path(text), "names_private_path is false for %s" % text)
check(len(kr.private_path_patterns()) == 3, "three private path patterns")
conf = kr.load_conf(None) if False else dict(kr.DEFAULTS)
check(conf["THREADS_RECORD"] == "true" and conf["THREADS_CONTEXT_MAX"] == "25", "the thread defaults")
print("DONE")
PY
)"
count_py "$out"
W="$TMP/ws"; mkdir -p "$W/.claude"
printf '{ "schemaVersion": 1, "projects": ["acme-notes"], "timezone": "UTC", "threads": { "contextMax": 7 } }\n' > "$W/.claude/hg.json"
got="$(CLAUDE_PROJECT_DIR="$W" hg conf THREADS_CONTEXT_MAX)"
t '[ "$got" = 7 ]' "threads.contextMax is read from hg.json" "$got"

# validate-plan refuses a page body that names a card; the log writes private for a card path
cp -R "$REPO_ROOT/tests/fixtures/workspace/vault" "$W/vault"
rm -f "$W/vault/log.jsonl"
FIX="$REPO_ROOT/tests/wiki/fixtures"
SRC="vault/raw/acme-notes/meetings/2026-01-15-example-kickoff.md"
HASH="$($PY -c 'import hashlib,sys; print(hashlib.sha1(open(sys.argv[1],"rb").read()).hexdigest())' "$W/$SRC" | tr -d '\r')"
REF="$(cd "$W" && CLAUDE_PROJECT_DIR="$W" hg raw-ref "$SRC")"
jedit "$FIX/valid-plan.json" "$W/plan.json" "d['source_hash']='sha1:$HASH'; d['edits'][0]['values']=['$REF']; d['new_pages'][0]['frontmatter']['sources']=['$REF']"
out="$(hg validate-plan --root "$W" "$W/plan.json" 2>&1)"; rc=$?
t '[ $rc -eq 0 ]' "the fixture plan passes" "$rc $out"
jedit "$W/plan.json" "$W/card.json" "d['new_pages'][0]['body']+='\nSee vault/threads/acme-launch.md for where it stands.\n'"
out="$(hg validate-plan --root "$W" "$W/card.json" 2>&1)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "[page.private_path]"' "validate-plan refuses a page body that names a card" "$rc $out"
CLAUDE_PROJECT_DIR="$W" hg log --op lint --agent test --note 'checked vault/threads/acme-launch.md and vault/threads/log/acme-launch.jsonl' 2>"$TMP/err"; rc=$?
last="$(tail -n 1 "$W/vault/log.jsonl")"
t '[ $rc -eq 0 ] && printf "%s" "$last" | jtrue "d[\"note\"]==\"checked private and private\""' "hg log --note with a card path stores private" "$rc $last $(cat "$TMP/err")"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

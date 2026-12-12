#!/usr/bin/env bash
# test-thread-store.sh - the write commands of hg-tool thread and find (thread_store.py): a card and its log for
# new, every write command with the fields of its event, who may do what (--by agent and --by person), hand edits of
# a card found by reconcile, a layout-only edit that changes nothing, find with its seven reasons and three verdicts
# inside and outside home, --made through thread_base.made_link, the unlogged_page and no_link notes, the never
# folders, two processes writing to one card, joining two threads and the cycle refusal; an unreadable card is never
# written over, a byte order mark alone does not make a card unreadable, a State with a heading line is exit 2,
# reconcile does nothing while the lock is held elsewhere. Self-contained, no network, no model. Exit nonzero on
# failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TOOLS="$PLUGIN/tools"
WORDS="$REPO_ROOT/tests/solo/words.py"
TMP="$(temp_dir hg-thread-store)"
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
in_dir() { local d="$1"; shift; (cd "$d" && CLAUDE_PROJECT_DIR="$d" hg "$@"); }
count_py() {  # count_py <output of a Python block that prints ok/FAIL lines>
  local out="$1" n
  printf '%s\n' "$out"
  n="$(printf '%s\n' "$out" | grep -c '^ok   - ')"; PASS=$((PASS + n))
  n="$(printf '%s\n' "$out" | grep -c '^FAIL - ')"; FAIL=$((FAIL + n))
  printf '%s\n' "$out" | grep -q '^DONE$' || bad "the Python block ran to its end" "$(printf '%s\n' "$out" | tail -n 5)"
}
text_of() {  # text_of pl|en <key>: one sentence of thread_base.TEXT
  $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; sys.stdout.reconfigure(encoding="utf-8")
print(tb.TEXT[sys.argv[2] == "pl"][sys.argv[3]])' "$TOOLS" "$1" "$2" | tr -d '\r'
}

P="$TMP/notatki"
E="$TMP/notes"
hg setup --personal --new --root "$P" --language pl >/dev/null
hg setup --personal --new --root "$E" --language en >/dev/null
mkdir -p "$TMP/record"
t '[ -f "$P/.claude/hg.json" ] && [ -f "$E/.claude/hg.json" ]' "a Polish and an English personal folder"

# --- hg-tool thread new, through the real dispatcher ---------------------------------------------------------------
out="$(in_dir "$P" thread new 'Moduł głosowy' --alias 'asystent głosowy' 2>&1)"; rc=$?
W1="$(text_of pl W1)"; W1="${W1/\{title\}/Moduł głosowy}"
t '[ $rc -eq 0 ]' "new: exit 0" "$rc $out"
t 'has "$out" "$(printf "thread\tmodul-glosowy\tnow\tModuł głosowy")" && has "$out" "$(printf "card\tvault/threads/modul-glosowy.md")"' \
  "new prints the thread and the card lines" "$out"
t 'printf "%s\n" "$out" | grep -qE "^event	e[0-9a-f]{8}	create$"' "new prints the create event line" "$out"
t '[ "$(printf "%s\n" "$out" | tail -n 1)" = "say	$W1" ]' "new says W1 in Polish, word for word" "$out"
t '[ -f "$P/vault/threads/modul-glosowy.md" ] && [ -f "$P/vault/threads/log/modul-glosowy.jsonl" ]' "the card and its log exist"
t '[ "$(cat "$P/vault/threads/.gitignore")" = "*" ]' "the thread folder hides itself from git"
t 'cmp -s "$P/vault/threads/modul-glosowy.md" "$P/.gateway/threads/shadow/modul-glosowy.md"' "the accepted copy equals the card"
t 'grep -q "^## Stan$" "$P/vault/threads/modul-glosowy.md" && grep -q "^## Dalej$" "$P/vault/threads/modul-glosowy.md"' \
  "a Polish card gets the Polish headings"
out="$(in_dir "$P" thread new 'MODUL Głosowy' 2>&1)"; rc=$?
W8="$(text_of pl W8)"; W8="${W8/\{title\}/Moduł głosowy}"
t '[ $rc -eq 1 ] && [ "$out" = "$(printf "thread\tmodul-glosowy\nrefused\texists\nsay\t%s" "$W8")" ]' \
  "the same folded title: refused exists, exit 1, W8" "$rc $out"
out="$(in_dir "$E" thread new 'Acme Notes launch' 2>&1)"; rc=$?
W1E="$(text_of en W1)"; W1E="${W1E/\{title\}/Acme Notes launch}"
t '[ $rc -eq 0 ] && [ "$(printf "%s\n" "$out" | tail -n 1)" = "say	$W1E" ]' "new says W1 in English" "$rc $out"
t 'grep -q "^## State$" "$E/vault/threads/acme-notes-launch.md"' "an English card gets the English headings"
out="$(in_dir "$E" thread new 'Acme' --colour red 2>&1)"; rc=$?
t '[ $rc -eq 2 ] && has "$out" "thread: "' "an unknown option: exit 2 with a thread: message" "$rc $out"
out="$(in_dir "$E" thread state acme-notes-launch "$(printf 'x%.0s' $(seq 1 601))" 2>&1)"; rc=$?
t '[ $rc -eq 2 ]' "a State over 600 characters: exit 2" "$rc"

# --- two processes add a subtask to the same card at once ----------------------------------------------------------
( cd "$E" && CLAUDE_PROJECT_DIR="$E" hg thread sub add acme-notes-launch 'write the page' >"$TMP/bg1" 2>&1 ) &
( cd "$E" && CLAUDE_PROJECT_DIR="$E" hg thread sub add acme-notes-launch 'pick the price' >"$TMP/bg2" 2>&1 ) &
wait
card="$(cat "$E/vault/threads/acme-notes-launch.md")"
t 'has "$card" "- [ ] write the page ^" && has "$card" "- [ ] pick the price ^"' "two processes: both subtask lines are on the card" "$card $(cat "$TMP/bg1" "$TMP/bg2")"
t '[ "$(grep -c "\"sub_add\"" "$E/vault/threads/log/acme-notes-launch.jsonl")" = 2 ]' "two processes: both events are in the log"

# --- everything else from one Python driver that calls the dispatcher in this process ------------------------------
# The driver is written to a file first: bash 3.2 (macOS) misparses a long here-document inside $(...).
cat > "$TMP/store_driver.py" <<'PY'
import contextlib, io, json, os, sys
from pathlib import Path
TOOLS, P, E, TMP, SOLO = sys.argv[1:6]
sys.path.insert(0, TOOLS); sys.path.insert(0, SOLO)
import kit_registry as kr
kr.stdio_utf8()
import thread_base as tb
import threads
import words

def check(cond, label, detail=""):
    print(("ok   - %s" if cond else "FAIL - %s") % label)
    if not cond and detail:
        print("       %s" % str(detail).replace("\n", "\n       "))

SAYS = []

def run(home, *argv, project=None, env=None, day=None):
    """hg-tool thread <argv> in this process: (exit code, stdout, stderr)."""
    change = {"CLAUDE_PROJECT_DIR": project or home, "KIT_TODAY": day or "2026-12-03"}
    change.update(env or {})
    saved = {k: os.environ.get(k) for k in change}
    here = os.getcwd()
    os.chdir(project or home)  # hg-tool runs in the session's folder
    for k, v in change.items():
        if v is None:
            os.environ.pop(k, None)
        else:
            os.environ[k] = v
    out = io.TextIOWrapper(io.BytesIO(), encoding="utf-8", newline="\n")
    err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8", newline="\n")
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = threads.main(list(argv))
    finally:
        os.chdir(here)
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
    out.flush(); err.flush()
    text = out.buffer.getvalue().decode("utf-8")
    SAYS.extend(line[4:] for line in text.splitlines() if line.startswith("say\t"))
    return rc, text, err.buffer.getvalue().decode("utf-8")

def rows(text, tag):
    return [line.split("\t")[1:] for line in text.splitlines() if line.split("\t")[0] == tag]

def says(text):
    return [line[4:] for line in text.splitlines() if line.startswith("say\t")]

def events(home, tid):
    return tb.read_lines(Path(home) / "vault" / "threads" / "log" / (tid + ".jsonl"))

def card(home, tid):
    return tb.parse_card((Path(home) / "vault" / "threads" / (tid + ".md")).read_text(encoding="utf-8"))

def card_bytes(home, tid):
    return (Path(home) / "vault" / "threads" / (tid + ".md")).read_bytes()

def write_card(home, tid, content):
    (Path(home) / "vault" / "threads" / (tid + ".md")).write_bytes(content.encode("utf-8"))

CP, CE = kr.load_conf(P), kr.load_conf(E)
TP, TE = tb.TEXT[True], tb.TEXT[False]
SID_A = "aaaaaaaa-1111-2222-3333-444444444444"
SID_B = "bbbbbbbb-1111-2222-3333-444444444444"
W4E, W4P = TE["W4"], TP["W4"]
F1 = os.path.join(TMP, "work", "site"); os.makedirs(F1, exist_ok=True)
O = os.path.join(TMP, "elsewhere"); os.makedirs(O, exist_ok=True)
NF = lambda p: tb.norm_folder(os.path.abspath(p))

# ---- new ------------------------------------------------------------------------------------------------------
ev = events(P, "modul-glosowy")
check(len(ev) == 1 and ev[0]["op"] == "create" and ev[0]["actor"] == "agent" and ev[0]["before"] is None
      and ev[0]["after"] == "Moduł głosowy" and ev[0]["summary"] == TP["C1"], "new: one create event, C1 in Polish", ev)
check(card(P, "modul-glosowy")["aliases"] == ["asystent głosowy"], "new: the alias is on the card")
rc, out, err = run(E, "new", "Acme: notes launch!", "--alias", "start of sales", "--alias", "ACME: NOTES LAUNCH!",
                   "--tag", "pricing", "--tag", "odd-tag", "--stage", "next", "--project", "acme", "--state",
                   "Copy is ready.", "--folder", F1, "--session", SID_A)
c = card(E, "acme-notes-launch-2")
check(rc == 0 and rows(out, "thread") == [["acme-notes-launch-2", "next", "Acme: notes launch!"]],
      "new: a taken id with another title gets the suffix -2", out + err)
check(c["aliases"] == ["start of sales"] and c["tags"] == ["pricing", "odd-tag"] and c["stage"] == "next"
      and c["project"] == "acme" and c["state"] == "Copy is ready." and c["folders"] == [NF(F1)],
      "new: aliases (no copy of the title), tags, stage, project, State and folder", c)
check(rows(out, "note") == [["tag_not_listed", "odd-tag"]], "new: a tag not in wiki/TAGS.md gives a note, not a refusal", out)
ev = events(E, "acme-notes-launch-2")
check(ev[0]["session"] == SID_A and ev[0]["summary"] == TE["C1"], "new: the event carries the session", ev)
rc, out, err = run(E, "new", "Acme notes-launch")
check(rc == 0 and rows(out, "thread")[0][0] == "acme-notes-launch-3", "new: then the suffix -3", out + err)
SCOPE = lambda **kw: tb.write_scope(dict({"never": [], "exclude": [], "link": [], "home": NF(E), "mode": "linked"}, **kw))
SCOPE(link=[NF(O)])
rc, out, err = run(E, "new", "Side project", project=O, env={"HG_HOME": E})
check(rc == 0 and card(E, "side-project")["folders"] == [NF(O)], "new from a linked folder outside home adds that folder",
      out + err)
U = os.path.join(TMP, "unlinked"); os.makedirs(U, exist_ok=True)
X = os.path.join(TMP, "left-out"); os.makedirs(X, exist_ok=True)
SCOPE(link=[NF(O)], exclude=[NF(X)])
n = len(events(E, "side-project"))
for where, name in ((U, "an unlinked folder"), (X, "a left-out folder")):
    rc, out, err = run(E, "new", "Offer from afar", project=where, env={"HG_HOME": E})
    check(rc == 1 and rows(out, "refused") == [["person"]] and says(out) == [W4E]
          and not (Path(E) / "vault" / "threads" / "offer-from-afar.md").exists(),
          "new from %s without --by person: refused person, no card" % name, out + err)
    rc, out, err = run(E, "log", "side-project", "Wrote the offer.", "--link", os.path.join(where, "offer.txt"),
                       project=where, env={"HG_HOME": E})
    check(rc == 1 and rows(out, "refused") == [["person"]] and len(events(E, "side-project")) == n,
          "log from %s without --by person: refused person, no entry" % name, out + err)
rc, out, err = run(E, "new", "Offer from afar", "--by", "person", project=X, env={"HG_HOME": E})
check(rc == 0 and card(E, "offer-from-afar")["folders"] == [],
      "new from a left-out folder with --by person: the card names no folder", out + err)
rc, out, err = run(E, "stage", "offer-from-afar", "dropped", "--by", "person", project=X, env={"HG_HOME": E})
(Path(os.environ["HG_RECORD_DATA"]) / tb.SCOPE_FILE).unlink()
check(card(E, "acme-notes-launch-3")["folders"] == [], "new in home adds no folder")
rc, out, err = run(E, "new", "Bad tag", "--tag", "Not A Tag")
check(rc == 2 and "thread: " in err, "new: a tag that is not kebab-case is exit 2", out + err)

# ---- log --------------------------------------------------------------------------------------------------------
wiki = Path(E) / "vault" / "wiki"
(wiki / "pricing.md").write_text("---\ntitle: Pricing notes\n---\nbody\n", encoding="utf-8")
raw = Path(E) / "vault" / "raw" / "acme" / "meetings"; raw.mkdir(parents=True, exist_ok=True)
(raw / "2026-12-01-kickoff.md").write_text("kickoff notes\n", encoding="utf-8")
import raw_ref
SRC = raw_ref.ref_of(Path(E).resolve(), CE, str(raw / "2026-12-01-kickoff.md"))
outside_file = os.path.join(O, "draft.txt")
first = events(E, "acme-notes-launch")[0]["id"]
rc, out, err = run(E, "log", "acme-notes-launch", "Wrote the pricing notes.", "--link", "https://example.com/a",
                   "--link", "src:meetings:2026-01-15:0123abcd", "--link", SID_B, "--link", "thread:side-project",
                   "--link", "gate:acme-launch", "--link", "event:" + first, "--link", "wiki/pricing.md",
                   "--link", "vault/raw/acme/meetings/2026-12-01-kickoff.md", "--link", "notes/todo.txt",
                   "--link", outside_file, "--session", SID_A)
ev = events(E, "acme-notes-launch")[-1]
kinds = [(l["kind"], l["ref"]) for l in ev["links"]]
check(rc == 0 and ev["op"] == "note" and ev["actor"] == "agent" and ev["session"] == SID_A
      and ev["summary"] == "Wrote the pricing notes.", "log: a note event with actor and session", out + err)
want = [("url", "https://example.com/a"), ("source", "src:meetings:2026-01-15:0123abcd"), ("session", SID_B),
        ("thread", "side-project"), ("gate", "acme-launch"), ("event", first), ("page", "wiki/pricing.md"),
        ("source", SRC), ("file", "notes/todo.txt"), ("file", outside_file.replace("\\", "/"))]
check(kinds == want, "log: every link form is recognised by its shape", kinds)
page = [l for l in ev["links"] if l["kind"] == "page"][0]
import canonicalize
check(page["title"] == "Pricing notes" and page["role"] == "ref" and page["post"] == canonicalize.page_hash(wiki / "pricing.md"),
      "log: a page link has its title and its hash", page)
check(not any("raw/" in json.dumps(l) for l in ev["links"]), "log: the path of a raw file is never stored")
check(rows(out, "event") == [[ev["id"], "note", "acme-notes-launch"]] and rows(out, "attached") ==
      [["acme-notes-launch", "Acme Notes launch"]] and not rows(out, "note"),
      "log: the event line and attached on the session's first entry, no note", out)
rc, out, err = run(E, "log", "acme-notes-launch", "Talked it over.", "--session", SID_A)
check(rc == 0 and not rows(out, "attached") and rows(out, "note") == [["no_link"]],
      "log: no attached line the second time, no_link for an entry with no link", out)
rc, out, err = run(E, "log", "acme-notes-launch", "x", "--made", "notes/todo.txt")
check(rc == 2 and "--made" in err, "log --made with something that is not a page: exit 2", out + err)
rc, out, err = run(E, "log", "no-such-thread", "x")
check(rc == 1 and rows(out, "refused") == [["unknown_thread"]] and says(out) == [TE["W5"].format(name='"no-such-thread"')],
      "log to an unknown thread: refused unknown_thread with W5", out)

# ---- attach -------------------------------------------------------------------------------------------------------
rc, out, err = run(E, "attach", "side-project", "--session", SID_B)
ev = events(E, "side-project")[-1]
check(rc == 0 and ev["op"] == "attach" and ev["summary"] == TE["A1"] and ev["session"] == SID_B
      and [(l["kind"], l["ref"]) for l in ev["links"]] == [("session", SID_B)], "attach: an attach event with A1", ev)
check(rows(out, "event") == [[ev["id"], "attach", "side-project"]] and rows(out, "attached") == [["side-project", "Side project"]],
      "attach: the event and attached lines", out)
n = len(events(E, "side-project"))
rc, out, err = run(E, "attach", "side-project", "--session", SID_B)
check(rc == 0 and rows(out, "attached") == [["side-project", "Side project", "already"]] and len(events(E, "side-project")) == n,
      "attach again: already, no event", out)
rc, out, err = run(E, "attach", "side-project", "--session", SID_A, env={"CLAUDE_CODE_SESSION_ID": SID_B})
check(rc == 1 and rows(out, "refused") == [["person"]] and says(out) == [W4E], "attach of another session by the agent: W4", out)
rc, out, err = run(E, "attach", "side-project", "--session", SID_A, "--by", "person", env={"CLAUDE_CODE_SESSION_ID": SID_B})
check(rc == 0 and events(E, "side-project")[-1]["actor"] == "person", "attach of another session by the person", out + err)
rc, out, err = run(E, "log", "side-project", "x", "--session", SID_A, env={"CLAUDE_CODE_SESSION_ID": SID_B})
check(rc == 1 and says(out) == [W4E], "log for another session by the agent: W4", out)
rc, out, err = run(E, "attach", "side-project")
check(rc == 2, "attach with no session known: exit 2", out + err)

# ---- state, stage ---------------------------------------------------------------------------------------------------
rc, out, err = run(E, "state", "acme-notes-launch", "Prices are set.\nThe page is next.")
ev = events(E, "acme-notes-launch")[-1]
check(rc == 0 and ev["op"] == "state" and ev["field"] == "state" and ev["before"] == "" and
      ev["after"] == "Prices are set.\nThe page is next." and card(E, "acme-notes-launch")["state"] == ev["after"],
      "state: the State is replaced, old and new in the event", ev)
check(rows(out, "event") == [[ev["id"], "state", "acme-notes-launch"]], "state: the event line", out)
rc, out, err = run(E, "stage", "acme-notes-launch", "later")
check(rc == 1 and rows(out, "refused") == [["person"]] and says(out) == [W4E] and card(E, "acme-notes-launch")["stage"] == "now",
      "stage later by the agent: refused person with W4, nothing changed", out)
rc, out, err = run(E, "stage", "acme-notes-launch", "later", "--by", "person")
ev = events(E, "acme-notes-launch")[-1]
check(rc == 0 and rows(out, "stage") == [["acme-notes-launch", "now", "later"]] and ev["op"] == "stage"
      and (ev["field"], ev["before"], ev["after"], ev["actor"]) == ("stage", "now", "later", "person"),
      "stage later by the person: the stage line and event", out)
check(says(out) == [TE["W3"].format(title="Acme Notes launch", stage="later")], "stage by the person says W3", out)
rc, out, err = run(E, "stage", "acme-notes-launch", "now")
check(rc == 1 and says(out) == [W4E], "stage now by the agent after the person set the stage: W4", out)
rc, out, err = run(E, "stage", "side-project", "now")
check(rc == 0 and rows(out, "unchanged") == [["side-project"]] and events(E, "side-project")[-1]["op"] != "stage",
      "the same stage: unchanged, no event", out)
rc, out, err = run(P, "stage", "modul-glosowy", "waiting", "--by", "person")
check(says(out) == [TP["W3"].format(title="Moduł głosowy", stage="czeka")], "W3 in Polish with the Polish stage name", out)
rc, out, err = run(P, "stage", "modul-glosowy", "now", "--by", "person")
rc, out, err = run(P, "stage", "modul-glosowy", "now")
check(rc == 0 and rows(out, "unchanged") == [["modul-glosowy"]] and not says(out),
      "stage now by the agent on a card the person already put at now: unchanged, not W4", out)
rc, out, err = run(E, "stage", "side-project", "soon")
check(rc == 2, "an unknown stage: exit 2", out + err)

# ---- subtasks -----------------------------------------------------------------------------------------------------
rc, out, err = run(E, "sub", "add", "side-project", "sketch the menu")
sid = rows(out, "sub")[0][1]
ev = events(E, "side-project")[-1]
check(rc == 0 and rows(out, "sub") == [["side-project", sid, "open", "sketch the menu"]] and ev["op"] == "sub_add"
      and ev["sub"] == sid and ev["before"] is None and ev["after"] == {"id": sid, "text": "sketch the menu", "done": False},
      "sub add: the sub line and a sub_add event", out)
rc, out, err = run(E, "sub", "done", "side-project", sid)
ev = events(E, "side-project")[-1]
check(rc == 0 and rows(out, "sub") == [["side-project", sid, "done", "sketch the menu"]] and ev["op"] == "sub_done"
      and (ev["before"], ev["after"]) == (False, True) and card(E, "side-project")["subs"][0]["done"], "sub done", out)
rc, out, err = run(E, "sub", "reopen", "side-project", sid)
ev = events(E, "side-project")[-1]
check(rc == 0 and ev["op"] == "sub_reopen" and (ev["before"], ev["after"]) == (True, False), "sub reopen", out)
rc, out, err = run(E, "sub", "remove", "side-project", sid)
check(rc == 1 and says(out) == [W4E], "sub remove by the agent: W4", out)
rc, out, err = run(E, "sub", "remove", "side-project", sid, "--by", "person")
ev = events(E, "side-project")[-1]
check(rc == 0 and rows(out, "sub") == [["side-project", sid, "removed", "sketch the menu"]] and ev["op"] == "sub_remove"
      and ev["before"] == {"id": sid, "text": "sketch the menu", "done": False} and ev["after"] is None
      and card(E, "side-project")["subs"] == [], "sub remove by the person", out)
rc, out, err = run(E, "sub", "done", "side-project", "fff")
check(rc == 1 and rows(out, "refused") == [["unknown_sub"]], "an unknown subtask: refused unknown_sub", out)

# ---- rename, alias ---------------------------------------------------------------------------------------------------
rc, out, err = run(E, "rename", "side-project", "Side site")
check(rc == 1 and says(out) == [W4E], "rename by the agent: W4", out)
rc, out, err = run(E, "rename", "side-project", "Side site", "--by", "person")
ev = events(E, "side-project")[-1]
c = card(E, "side-project")
check(rc == 0 and c["title"] == "Side site" and c["aliases"] == ["Side project"] and ev["op"] == "rename"
      and (ev["field"], ev["before"], ev["after"]) == ("title", "Side project", "Side site"),
      "rename by the person: the old title becomes an alias, the id stays", out)
check(rows(out, "thread") == [["side-project", "now", "Side site"]] and says(out) == [TE["W7"].format(title="Side site")],
      "rename: the thread line and W7", out)
rc, out, err = run(E, "alias", "side-project", "add", "the little site")
ev = events(E, "side-project")[-1]
check(rc == 0 and ev["op"] == "alias_add" and ev["after"] == "the little site" and ev["field"] == "aliases"
      and "the little site" in card(E, "side-project")["aliases"], "alias add by the agent", out)
n = len(events(E, "side-project"))
rc, out, err = run(E, "alias", "side-project", "add", "THE LITTLE SITE")
check(rc == 0 and len(events(E, "side-project")) == n, "a folded duplicate alias is not added twice", out)
rc, out, err = run(E, "alias", "side-project", "remove", "the little site")
check(rc == 1 and says(out) == [W4E], "alias remove by the agent: W4", out)
rc, out, err = run(E, "alias", "side-project", "remove", "the little site", "--by", "person")
ev = events(E, "side-project")[-1]
check(rc == 0 and ev["op"] == "alias_remove" and ev["before"] == "the little site"
      and "the little site" not in card(E, "side-project")["aliases"], "alias remove by the person", out)
check(tb.resolve(Path(E), CE, "side project") == "side-project", "the old title still finds the thread")

# ---- set and the cycle refusal ---------------------------------------------------------------------------------------
rc, out, err = run(E, "set", "side-project", "tags", "pricing", "made-up")
ev = events(E, "side-project")[-1]
check(rc == 0 and rows(out, "field") == [["side-project", "tags", "pricing, made-up"]] and ev["op"] == "set"
      and (ev["field"], ev["before"], ev["after"]) == ("tags", [], ["pricing", "made-up"]),
      "set tags by the agent: the field line and a set event", out)
check(rows(out, "note") == [["tag_not_listed", "made-up"]], "set tags: a note for the tag not listed", out)
rc, out, err = run(E, "set", "side-project", "tags", "--add", "ux", "--remove", "made-up")
check(rc == 0 and card(E, "side-project")["tags"] == ["pricing", "ux"], "set tags with --add and --remove", out)
rc, out, err = run(E, "set", "side-project", "blocked_by", "thread:acme-notes-launch", "gate:acme-launch",
                   "https://example.com/x", "2026-12-24")
check(rc == 0 and card(E, "side-project")["blocked_by"] == ["thread:acme-notes-launch", "gate:acme-launch",
      "https://example.com/x", "2026-12-24"], "set blocked_by takes a thread, a gate, a link and a date", out + err)
rc, out, err = run(E, "set", "side-project", "blocked_by", "--add", "tomorrow")
check(rc == 2, "set blocked_by with something else: exit 2", out + err)
rc, out, err = run(E, "set", "side-project", "project", "acme")
ev = events(E, "side-project")[-1]
check(rc == 0 and (ev["field"], ev["before"], ev["after"]) == ("project", "", "acme"), "set project", out)
rc, out, err = run(E, "set", "side-project", "parent", "acme-notes-launch-3")
check(rc == 0 and card(E, "side-project")["parent"] == "acme-notes-launch-3", "set parent", out + err)
rc, out, err = run(E, "set", "acme-notes-launch-3", "blocked_by", "thread:side-project")
check(rc == 1 and rows(out, "refused") == [["cycle"]] and says(out) == [TE["W9"]]
      and card(E, "acme-notes-launch-3")["blocked_by"] == [], "a thread waiting for itself: refused cycle with W9", out)
rc, out, err = run(E, "set", "acme-notes-launch", "parent", "acme-notes-launch")
check(rc == 1 and rows(out, "refused") == [["cycle"]], "a thread as its own parent: refused cycle", out)
rc, out, err = run(E, "set", "side-project", "parent", "")
check(rc == 0 and card(E, "side-project")["parent"] == "", "set parent '' clears it", out + err)
rc, out, err = run(E, "set", "side-project", "folders", F1)
check(rc == 0 and card(E, "side-project")["folders"] == [NF(F1)], "set folders replaces the list", out + err)
run(E, "new", "Guarded fields")
for key, mine, theirs in (("folders", F1, O), ("project", "acme", "other"), ("parent", "acme-notes-launch-3", "side-project"),
                          ("blocked_by", "2026-12-24", "2026-12-25")):
    rc1, out1, err1 = run(E, "set", "guarded-fields", key, mine, "--by", "person")
    rc, out, err = run(E, "set", "guarded-fields", key, theirs)
    check(rc1 == 0 and rc == 1 and rows(out, "refused") == [["person"]] and says(out) == [W4E],
          "set %s by the agent after the person set it: W4" % key, out1 + err1 + out)
rc, out, err = run(E, "set", "side-project", "colour", "red")
check(rc == 2, "set of a key it does not own: exit 2", out + err)

# ---- reconcile: a hand edit of stage, State and subtasks ---------------------------------------------------------------
rc, out, err = run(E, "sub", "add", "acme-notes-launch-3", "first step")
s1 = rows(out, "sub")[0][1]
before_n = len(events(E, "acme-notes-launch-3"))
text = card_bytes(E, "acme-notes-launch-3").decode("utf-8")
text = text.replace("stage: now", "stage: later").replace("## State\n", "## State\nDone by hand.\n")
text = text.replace("- [ ] first step ^%s" % s1, "- [x] first step ^%s\n- [ ] a line with no id" % s1)
write_card(E, "acme-notes-launch-3", text.replace("\n", "\r\n"))
rc, out, err = run(E, "find", "nothing matches this")
ev = events(E, "acme-notes-launch-3")
hand = [e for e in ev[before_n:] if e["op"] == "hand_edit"]
c = card(E, "acme-notes-launch-3")
check(len(ev) == before_n + 1 and len(hand) == 1 and hand[0]["actor"] == "person", "a hand edit: one hand_edit event, actor person", ev[before_n:])
h = hand[0] if hand else {"before": {}, "after": {}}
check(sorted(h["after"]) == ["stage", "state", "subs"] and h["before"]["stage"] == "now" and h["after"]["stage"] == "later"
      and h["before"]["state"] == "" and h["after"]["state"] == "Done by hand.", "hand_edit: before and after of stage and State", h)
new_sub = [s for s in c["subs"] if s["text"] == "a line with no id"]
check(new_sub and len(new_sub[0]["id"]) == 3 and h["after"]["subs"] == [{"id": s1, "text": "first step", "done": True},
      {"id": new_sub[0]["id"], "text": "a line with no id", "done": False}], "hand_edit: the subtasks, the new line got an id", h)
check(h.get("summary") == TE["H1"].format(fields="the stage, the state, a task"), "hand_edit: the summary H1", h.get("summary"))
check(b"\r\n" not in card_bytes(E, "acme-notes-launch-3") and "^%s" % new_sub[0]["id"] in card_bytes(E, "acme-notes-launch-3").decode("utf-8"),
      "after a hand edit the card is written again in its normal form")
rc, out, err = run(E, "stage", "acme-notes-launch-3", "now")
check(rc == 1 and says(out) == [W4E], "stage now by the agent after a hand edit of the stage: W4", out)
rc, out, err = run(E, "set", "side-project", "tags", "--add", "web")
rc2 = rc
text = card_bytes(E, "side-project").decode("utf-8").replace("tags: [pricing, ux, web]", "tags: [pricing]")
write_card(E, "side-project", text)
rc, out, err = run(E, "set", "side-project", "tags", "--add", "web")
check(rc2 == 0 and rc == 1 and says(out) == [W4E] and card(E, "side-project")["tags"] == ["pricing"],
      "set tags by the agent after the person changed the tags by hand: W4", out)
rc, out, err = run(E, "set", "side-project", "tags", "--add", "web", "--by", "person")
check(rc == 0 and card(E, "side-project")["tags"] == ["pricing", "web"], "the person may set them", out)

# a layout-only edit: lists rewritten as block lists, the way Obsidian writes them
n = len(events(E, "acme-notes-launch-2"))
text = card_bytes(E, "acme-notes-launch-2").decode("utf-8")
text = text.replace("aliases: [start of sales]", "aliases:\n  - start of sales")
text = text.replace("tags: [pricing, odd-tag]", "tags:\n  - pricing\n  - odd-tag")
text = text.replace("blocked_by: []", "blocked_by:")
write_card(E, "acme-notes-launch-2", text)
raw_before = card_bytes(E, "acme-notes-launch-2")
rc, out, err = run(E, "find", "nothing matches this")
check(len(events(E, "acme-notes-launch-2")) == n, "a layout-only edit logs nothing")
check(card_bytes(E, "acme-notes-launch-2") == raw_before, "a layout-only edit leaves the card file byte for byte")
shadow = (Path(E) / ".gateway" / "threads" / "shadow" / "acme-notes-launch-2.md").read_bytes()
check(shadow == raw_before, "a layout-only edit becomes the accepted copy")
rc, out, err = run(E, "find", "nothing matches this")
check(len(events(E, "acme-notes-launch-2")) == n and card_bytes(E, "acme-notes-launch-2") == raw_before,
      "and the next command does not rewrite it either")
# text after Next: a note only for a card handled as changed
text = card_bytes(E, "acme-notes-launch-2").decode("utf-8") + "\n## Notes\nfree text\n"
write_card(E, "acme-notes-launch-2", text)
rc, out, err = run(E, "find", "nothing matches this")
check(["card_extra_text", "acme-notes-launch-2"] in rows(out, "note"), "a changed card with text after Next: card_extra_text", out)
rc, out, err = run(E, "find", "nothing matches this")
check(not rows(out, "note"), "an unchanged card: no note", out)
# a card a person made by hand
write_card(P, "reczna", "---\ntitle: Ręczna karta\n---\n## Stan\nNapisana ręcznie.\n\n## Dalej\n- [ ] pierwszy krok\n")
rc, out, err = run(P, "find", "nic")
ev = events(P, "reczna")
check(len(ev) == 1 and ev[0]["op"] == "create" and ev[0]["actor"] == "person" and ev[0]["summary"] == TP["C1"],
      "a card made by hand gets a create event, actor person", ev)
check(card(P, "reczna")["subs"][0]["id"] != "", "a card made by hand: its subtask lines get ids")
write_card(P, "reczna", card_bytes(P, "reczna").decode("utf-8").replace("created: 2026-12-03", "created: 2026-11-30"))
rc, out, err = run(P, "find", "nic")
check(events(P, "reczna")[-1]["summary"] == TP["H1"].format(fields="data założenia"),
      "a hand edit of the creation date is named in Polish", events(P, "reczna")[-1])
write_card(P, "zepsuta", "---\ntitle: [unclosed\n---\n## Stan\nx\n")
rc, out, err = run(P, "find", "nic")
check(["card_unreadable", "zepsuta"] in rows(out, "note") and not events(P, "zepsuta"), "a broken card: card_unreadable, left alone", out)
(Path(P) / "vault" / "threads" / "zepsuta.md").unlink()
# a byte order mark that an editor put at the start is no reason to lose the card
run(E, "new", "Bom card")
n = len(events(E, "bom-card"))
write_card(E, "bom-card", "﻿" + card_bytes(E, "bom-card").decode("utf-8"))
rc, out, err = run(E, "sub", "add", "bom-card", "first")
c = card(E, "bom-card")
check(rc == 0 and c["title"] == "Bom card" and [e["op"] for e in events(E, "bom-card")[n:]] == ["sub_add"]
      and card_bytes(E, "bom-card").startswith(b"---\n"), "a card with a byte order mark: read, kept, written without it", out + err)
# a card whose frontmatter cannot be read is never written over
run(E, "new", "Gamma card", "--alias", "gee")
write_card(E, "gamma-card", card_bytes(E, "gamma-card").decode("utf-8").replace("aliases: [gee]", "aliases: [gee"))
broken, n = card_bytes(E, "gamma-card"), len(events(E, "gamma-card"))
shadow_g = (Path(E) / ".gateway" / "threads" / "shadow" / "gamma-card.md").read_bytes()
for args in (("state", "gamma-card", "new state"), ("sub", "add", "gamma-card", "x"), ("set", "gamma-card", "project", "p"),
             ("merge", "gamma-card", "bom-card", "--by", "person"), ("merge", "bom-card", "gamma-card", "--by", "person")):
    rc, out, err = run(E, *args)
    check(rc == 1 and rows(out, "refused") == [["card_unreadable"]] and card_bytes(E, "gamma-card") == broken
          and len(events(E, "gamma-card")) == n and card(E, "bom-card")["merged_into"] == ""
          and (Path(E) / ".gateway" / "threads" / "shadow" / "gamma-card.md").read_bytes() == shadow_g,
          "%s on an unreadable card: refused card_unreadable, nothing written" % args[0], out + err)
rc, out, err = run(E, "log", "bom-card", "x", "--link", "thread:gamma-card")
check(rc == 0 and events(E, "bom-card")[-1]["links"][0]["ref"] == "gamma-card", "an unreadable card can still be linked", out + err)
(Path(E) / "vault" / "threads" / "gamma-card.md").unlink()
# a State line that starts with '## ' would end the State section: exit 2, nothing written
before, n = card_bytes(E, "bom-card"), len(events(E, "bom-card"))
rc, out, err = run(E, "state", "bom-card", "line one\n## Next\n- [ ] injected task ^abc\n## Other\nfoo")
check(rc == 2 and card_bytes(E, "bom-card") == before and len(events(E, "bom-card")) == n,
      "state with a heading line: exit 2, the card and its log unchanged", out + err)
rc, out, err = run(E, "new", "Heading state", "--state", "a\n## Next\nb")
check(rc == 2 and not (Path(E) / "vault" / "threads" / "heading-state.md").exists(), "new --state with a heading line: exit 2, no card", out + err)
# reconcile returns at once and writes nothing while another process holds the lock
import thread_store
lockf = Path(E) / ".gateway" / "threads" / "lock"
shadow_b = (Path(E) / ".gateway" / "threads" / "shadow" / "bom-card.md").read_bytes()
write_card(E, "bom-card", before.decode("utf-8").replace("## State\n", "## State\nheld\n"))
edited = card_bytes(E, "bom-card")
lockf.write_text("999999\n", encoding="utf-8")
wait, tb.LOCK_WAIT = tb.LOCK_WAIT, 0.1
buf = io.StringIO()
try:
    with contextlib.redirect_stdout(buf):
        got = thread_store.reconcile(Path(E), CE)
finally:
    tb.LOCK_WAIT = wait
    lockf.unlink()
check(got == [] and buf.getvalue() == "" and len(events(E, "bom-card")) == n and card_bytes(E, "bom-card") == edited
      and (Path(E) / ".gateway" / "threads" / "shadow" / "bom-card.md").read_bytes() == shadow_b,
      "reconcile with the lock held elsewhere: returns at once, writes nothing", (got, buf.getvalue()))
write_card(E, "bom-card", before.decode("utf-8"))

# ---- --made through thread_base.made_link -------------------------------------------------------------------------
index_file = tb.history_dir(Path(E)) / "index.jsonl"
for name, title in (("plan", "Plan page"), ("fresh", "Fresh page"), ("lonely", "Lonely page"), ("other", "Other page")):
    (wiki / ("%s.md" % name)).write_text("---\ntitle: %s\n---\nbody\n" % title, encoding="utf-8")
def saved(hid, name, existed=True, pre=None):
    entry = {"id": hid, "path": "vault/wiki/%s.md" % name, "session": SID_A, "existed": existed, "tool": "Edit"}
    if pre:
        entry["pre"] = pre
    tb.append_line(index_file, entry)
for n in (1, 2, 3):
    saved("h%d" % n, "plan", pre="p%d" % n)
def made(out_tid):
    links = [l for l in events(E, out_tid)[-1]["links"] if l.get("role") == "made"]
    return links[0] if links else {}
rc, out, err = run(E, "log", "acme-notes-launch", "Wrote the plan.", "--made", "wiki/plan.md", "--session", SID_A)
m1 = made("acme-notes-launch")
check(rc == 0 and (m1.get("kind"), m1.get("ref"), m1.get("change"), m1.get("pre_id"), m1.get("pre"), m1.get("upto"))
      == ("page", "wiki/plan.md", "edited", "h1", "p1", "h3"), "--made after three edits: the oldest, upto the newest", m1)
check(m1.get("title") == "Plan page" and m1.get("post") == canonicalize.page_hash(wiki / "plan.md"), "--made: title and hash", m1)
rc, out, err = run(E, "log", "side-project", "The plan covers this too.", "--made", str(wiki / "plan.md"), "--session", SID_A)
m2 = made("side-project")
check((m2.get("change"), m2.get("pre_id"), m2.get("pre"), m2.get("upto")) == ("edited", "h1", "p1", "h3"),
      "the same change logged to a second thread: the same earlier version", m2)
saved("h4", "plan", pre="p4"); saved("h5", "plan", pre="p5")
rc, out, err = run(E, "log", "acme-notes-launch", "Changed the plan again.", "--made", "vault/wiki/plan.md", "--session", SID_A)
m3 = made("acme-notes-launch")
check((m3.get("change"), m3.get("pre_id"), m3.get("pre"), m3.get("upto")) == ("edited", "h4", "p4", "h5"),
      "two more edits then a log: the first of them", m3)
saved("h6", "fresh", existed=False)
rc, out, err = run(E, "log", "acme-notes-launch", "A new page.", "--made", "wiki/fresh.md", "--session", SID_A)
check(made("acme-notes-launch").get("change") == "created", "--made of a created page: created")
rc, out, err = run(E, "log", "acme-notes-launch", "No saved version.", "--made", "wiki/lonely.md", "--session", SID_A)
check(made("acme-notes-launch").get("change") == "unknown" and made("acme-notes-launch").get("pre_id") == "",
      "--made with no saved entry: unknown")
check(made("acme-notes-launch") == tb.made_link(Path(E), CE, "wiki/lonely.md", SID_A), "--made stores what made_link returns")
saved("h7", "other", pre="p7")
rc, out, err = run(E, "log", "acme-notes-launch", "Talked about it.", "--link", "https://example.com/b", "--session", SID_A)
check(rows(out, "note") == [["unlogged_page", "wiki/other.md"]], "log: an unlogged_page note for a page no entry covers", out)
rc, out, err = run(E, "attach", "acme-notes-launch-3", "--session", SID_A)
check(rows(out, "note") == [["unlogged_page", "wiki/other.md"]], "attach: the unlogged_page notes of that session", out)
rc, out, err = run(E, "log", "acme-notes-launch-3", "The other page.", "--made", "wiki/other.md", "--session", SID_A)
check(not rows(out, "note"), "once logged with --made the page is no longer listed", out)
(Path(E) / "release-notes-2026").write_text("x\n", encoding="utf-8")
rc, out, err = run(E, "log", "acme-notes-launch-3", "Release notes.", "--link", "release-notes-2026")
check(rc == 0 and [(l["kind"], l["ref"]) for l in events(E, "acme-notes-launch-3")[-1]["links"]] == [("file", "release-notes-2026")],
      "a file name with a hyphen and digits is a file, not a session", out + err)
W = os.path.join(TMP, "with-wiki"); os.makedirs(os.path.join(W, "wiki"), exist_ok=True)
for name in ("pricing", "plan", "only-here"):
    Path(W, "wiki", name + ".md").write_text("---\ntitle: Local %s\n---\n" % name, encoding="utf-8")
SCOPE(mode="all")
rc, out, err = run(E, "log", "acme-notes-launch-3", "From a project with its own wiki.", "--link", "wiki/pricing.md",
                   "--link", "wiki/only-here.md", "--made", "wiki/plan.md", project=W, env={"HG_HOME": E})
(Path(os.environ["HG_RECORD_DATA"]) / tb.SCOPE_FILE).unlink()
got = [(l["kind"], l["ref"], l["role"]) for l in events(E, "acme-notes-launch-3")[-1]["links"]]
check(rc == 0 and got == [("page", "wiki/pricing.md", "ref"), ("file", os.path.join(W, "wiki", "only-here.md").replace("\\", "/"), "ref"),
                          ("page", "wiki/plan.md", "made")],
      "wiki/ refs from a project with its own wiki/: the vault page when it exists, else the project's file", (got, out + err))

# ---- the never folders -------------------------------------------------------------------------------------------------
N = os.path.join(TMP, "never-here"); os.makedirs(N, exist_ok=True)
check(tb.write_scope({"never": [tb.norm_folder(N)], "exclude": [], "link": [], "home": "", "mode": ""}), "a never line is written")
rc, out, err = run(E, "new", "From afar", "--folder", os.path.join(N, "sub"))
check(rc == 1 and rows(out, "refused") == [["never"]] and says(out) == [TE["R7"]] and not (Path(E) / "vault" / "threads" / "from-afar.md").exists(),
      "new --folder in a never folder: refused never with R7, no card", out)
n = len(events(E, "side-project"))
rc, out, err = run(E, "set", "side-project", "folders", "--add", N)
check(rc == 1 and says(out) == [TE["R7"]] and NF(N) not in card(E, "side-project")["folders"], "set folders with a never folder: R7", out)
rc, out, err = run(E, "log", "side-project", "x", "--link", os.path.join(N, "secret.txt"))
check(rc == 1 and says(out) == [TE["R7"]] and len(events(E, "side-project")) == n, "a file link in a never folder: R7, no event", out)
(Path(os.environ["HG_RECORD_DATA"]) / tb.SCOPE_FILE).unlink()

# ---- merge -----------------------------------------------------------------------------------------------------------
rc, out, err = run(E, "new", "Launch copy", "--alias", "copy", "--folder", O)
rc, out, err = run(E, "sub", "add", "launch-copy", "a step left open")
rc, out, err = run(E, "merge", "launch-copy", "acme-notes-launch")
check(rc == 1 and says(out) == [W4E], "merge by the agent: W4", out)
rc, out, err = run(E, "merge", "launch-copy", "acme-notes-launch", "--by", "person")
fr, to = card(E, "launch-copy"), card(E, "acme-notes-launch")
check(rc == 0 and rows(out, "merged") == [["launch-copy", "acme-notes-launch"]], "merge by the person: the merged line", out + err)
check(fr["merged_into"] == "acme-notes-launch" and fr["stage"] == "dropped" and fr["subs"][0]["text"] == "a step left open",
      "merge: the joined card points to the other and keeps its subtasks", fr)
check("Launch copy" in to["aliases"] and "copy" in to["aliases"] and NF(O) in to["folders"],
      "merge: the receiving card gains the title, the aliases and the folders", to)
a, b = events(E, "launch-copy")[-1], events(E, "acme-notes-launch")[-1]
check(a["op"] == "merge_into" and b["op"] == "merge_from" and a["pair"] == b["id"] and b["pair"] == a["id"],
      "merge: two events that name each other", (a, b))
check(a["before"] == {"stage": "now", "merged_into": ""} and a["after"] == {"stage": "dropped", "merged_into": "acme-notes-launch"}
      and a["summary"] == TE["M1"].format(title="Acme Notes launch") and b["summary"] == TE["M2"].format(title="Launch copy")
      and [(l["kind"], l["ref"]) for l in b["links"]] == [("thread", "launch-copy")], "merge: the event fields and summaries", (a, b))
check(rows(out, "event") == [[a["id"], "merge_into", "launch-copy"], [b["id"], "merge_from", "acme-notes-launch"]]
      and says(out) == [TE["W6"].format(a="Launch copy", b="Acme Notes launch")], "merge: two event lines and W6", out)
check((Path(E) / "vault" / "threads" / "launch-copy.md").exists() and tb.resolve(Path(E), CE, "launch-copy") == "acme-notes-launch",
      "merge: nothing is deleted, the joined card resolves to the other")
n = len(events(E, "acme-notes-launch"))
for name in ("launch-copy", "Launch copy"):
    rc, out, err = run(E, "merge", name, "acme-notes-launch-3", "--by", "person")
    check(rc == 1 and rows(out, "refused") == [["already_joined"]] and says(out) == [TE["W6"].format(a="Launch copy", b="Acme Notes launch")]
          and card(E, "acme-notes-launch")["merged_into"] == "" and len(events(E, "acme-notes-launch")) == n,
          "merge of a thread already joined (%s): refused already_joined, the other thread untouched" % name, out + err)
rc, out, err = run(E, "log", "Launch copy", "The old name still works.")
check(rc == 0 and events(E, "acme-notes-launch")[-1]["summary"] == "The old name still works.",
      "the title of a joined thread, also an alias of the other, names the other", out + err)
# the two events of a join name each other even when the clock passes a second between them
run(E, "new", "Tick one"); run(E, "new", "Tick two")
import datetime
clock = [datetime.datetime(2026, 12, 4, 9, 0, 0, tzinfo=datetime.timezone.utc)]
def ticking():
    clock[0] += datetime.timedelta(seconds=1)
    return clock[0]
real_now, tb.now = tb.now, ticking
try:
    rc, out, err = run(E, "merge", "tick-one", "tick-two", "--by", "person", env={"KIT_TODAY": None})
finally:
    tb.now = real_now
a, b = events(E, "tick-one")[-1], events(E, "tick-two")[-1]
check(rc == 0 and a["pair"] == b["id"] and b["pair"] == a["id"] and a["at"] == b["at"] and not err,
      "merge with a clock that moves: one time, the pair ids match", (a, b, err))

# ---- find ------------------------------------------------------------------------------------------------------------
F2 = os.path.join(TMP, "orchard-work"); os.makedirs(os.path.join(F2, "src"), exist_ok=True)
(wiki / "soil.md").write_text("---\ntitle: Soil moisture study\n---\nbody\n", encoding="utf-8")
run(E, "new", "Orchard irrigation plan", "--alias", "water schedule", "--tag", "ux", "--folder", F2, day="2026-12-01")
run(E, "log", "orchard-irrigation-plan", "Read the study.", "--link", "wiki/soil.md", day="2026-12-01")
run(E, "new", "Orchard harvest", day="2026-12-02")
run(E, "new", "Orchard pruning", "--stage", "done", "--by", "person", day="2026-11-20")
def find(*args, **kw):
    rc, out, err = run(E, "find", *args, **kw)
    return rc, rows(out, "candidate"), (rows(out, "verdict") or [[""]])[0][0], out
for args, reason, score, label in ((("Orchard irrigation plan",), "title", "100", "a text equals the title"),
                                   (("WATER schedule",), "alias", "90", "a text equals an alias"),
                                   (("--page", "wiki/soil.md"), "page", "80", "a page the thread links"),
                                   (("irrigation plan",), "phrase", "70", "phrase containment"),
                                   (("--folder", os.path.join(F2, "src")), "folder", "60", "a folder inside one of its folders"),
                                   (("moisture study",), "page_title", "50", "the title of a linked page"),
                                   (("ux",), "tag", "40", "a tag")):
    rc, cands, verdict, out = find(*args)
    check(rc == 0 and cands == [["orchard-irrigation-plan", score, reason, "now", "Orchard irrigation plan"]],
          "find reason %s (%s), score %s" % (reason, label, score), out)
rc, cands, verdict, out = find("Orchard irrigation plan")
check(verdict == "one", "find: one candidate of 60 or more is verdict one", out)
rc, cands, verdict, out = find("moisture study")
def asks(out):
    ASKED.extend(r[0] for r in rows(out, "ask"))
    return [r[0] for r in rows(out, "ask")]
ASKED = []
check(verdict == "maybe" and asks(out) == [TE["W2b"].format(title="Orchard irrigation plan")] and not says(out),
      "find: a single weaker candidate is verdict maybe, a yes or no question", out)
rc, cands, verdict, out = find("orchard")
check(verdict == "several" and [c[0] for c in cands] == ["orchard-harvest", "orchard-irrigation-plan"],
      "find: two strong candidates, several, ties by last activity", cands)
check(asks(out) == [TE["W2"].format(titles='"Orchard harvest", "Orchard irrigation plan"')], "find: W2 names the candidates in order", out)
rc, cands, verdict, out = find("quince jam")
check(rc == 0 and verdict == "none" and not cands and not says(out), "find: no candidate, verdict none, exit 0", out)
rc, cands, verdict, out = find("orchard", "--all")
check([c[0] for c in cands] == ["orchard-harvest", "orchard-irrigation-plan", "orchard-pruning"],
      "find --all includes a closed thread", cands)
rc, cands, verdict, out = find("Launch copy")
check([c[0] for c in cands] == ["acme-notes-launch"] and cands[0][2].startswith("alias"), "find never lists a joined card", cands)
write_card(E, "acme-notes-launch-2", card_bytes(E, "acme-notes-launch-2").decode("utf-8").replace("Copy is ready.", "Copy is done."))
rc, out, err = run(E, "find", "irrigation plan", "--json")
try:
    data = json.loads(out)
except ValueError:
    data = {"verdict": "", "candidates": []}
check(events(E, "acme-notes-launch-2")[-1]["op"] == "hand_edit", "find --json still takes in a hand edit")
check(data["verdict"] == "one" and data["candidates"] == [{"id": "orchard-irrigation-plan", "score": 70, "reasons": ["phrase"],
      "stage": "now", "title": "Orchard irrigation plan", "last": "2026-12-01T12:00:00Z"}], "find --json", out)
# outside home: only title, alias, page and folder count, unless --wide
far = {"HG_HOME": E}
O2 = os.path.join(TMP, "far-away"); os.makedirs(O2, exist_ok=True)
rc, cands, verdict, out = find("irrigation plan", project=O2, env=far)
check(verdict == "none" and not cands, "find outside home: a phrase does not count", out)
rc, cands, verdict, out = find("irrigation plan", "--wide", project=O2, env=far)
check(verdict == "one" and cands and cands[0][2] == "phrase", "find outside home with --wide: the phrase counts", out)
rc, cands, verdict, out = find("ux", project=O2, env=far)
check(verdict == "none", "find outside home: a tag does not count", out)
rc, cands, verdict, out = find("water schedule", project=O2, env=far)
check(cands and cands[0][2] == "alias", "find outside home: an alias counts", out)
rc, cands, verdict, out = find(project=os.path.join(F2, "src"), env=far)
check(verdict == "one" and cands[0][:3] == ["orchard-irrigation-plan", "60", "folder"],
      "find outside home: the session's folder is the default and counts", out)
rc, out, err = run(E, "find", "quince jam", "--json")
check(rc == 0 and json.loads(out) == {"verdict": "none", "candidates": []}, "find --json with no candidate: verdict none", out)
tb.append_line(Path(E) / "vault" / "threads" / "log" / "orchard-harvest.jsonl",
               {"id": "e0000beef", "at": "2026-12-02T13:00:00Z", "actor": "person", "op": "note", "summary": "by hand",
                "links": ["wiki/soil.md", 7, None, {"kind": "page", "ref": ["x"]}]})
rc, out, err = run(E, "find", "orchard")
rc2, out2, err2 = run(E, "find", "--page", "wiki/soil.md")
check(rc == 0 and rc2 == 0 and "Traceback" not in err + err2 and rows(out2, "candidate")[0][0] == "orchard-irrigation-plan",
      "find skips links of a log edited by hand that are not links", out + err + out2 + err2)

# the reason project: the only live thread of the topic a session is about
S1 = os.path.join(TMP, "one-topic")
def hg_setup(*args):
    import subprocess
    env = {k: v for k, v in os.environ.items() if k != "CLAUDE_PROJECT_DIR"}
    done = subprocess.run([sys.executable, os.path.join(TOOLS, "setup_workspace.py")] + list(args), env=env, capture_output=True)
    check(done.returncode == 0, "setup for the topic tests: %s" % args[-1], done.stdout + done.stderr)
hg_setup("--personal", "--new", "--root", S1, "--language", "pl", "--focus", "Ogród")
w1 = Path(S1) / "vault" / "wiki" / "concepts"
(w1 / "a.md").write_text("---\ntitle: Pierwsza strona\nproject: ogrod\n---\nx\n", encoding="utf-8")
(w1 / "b.md").write_text("---\ntitle: Druga strona\nproject: cennik\n---\nx\n", encoding="utf-8")
def find1(*args, **kw):
    rc, out, err = run(S1, "find", *args, **kw)
    return rows(out, "candidate"), (rows(out, "verdict") or [[""]])[0][0], out
cands, verdict, out = find1("zakup nasion")
check(verdict == "none", "find in a folder with one topic and no thread: none", out)
run(S1, "new", "Grządki i podlewanie")
check(card(S1, "grzadki-i-podlewanie")["project"] == "ogrod" and card(S1, "grzadki-i-podlewanie")["folders"] == [],
      "new in a folder with one topic: the card has that topic and no folder", card(S1, "grzadki-i-podlewanie"))
cands, verdict, out = find1("zakup nasion")
check(verdict == "maybe" and cands[0][:3] == ["grzadki-i-podlewanie", "45", "project"] and asks(out) == [TP["W2b"].format(title="Grządki i podlewanie")],
      "find: the only live thread of the folder's only topic is asked about, never taken silently", out)
run(S1, "set", "grzadki-i-podlewanie", "project", "", "--by", "person")
cands, verdict, out = find1("zakup nasion")
check(verdict == "maybe" and cands[0][2] == "project", "find: a card with no topic, in a folder with one topic", out)
far1 = {"HG_HOME": S1}
cands, verdict, out = find1("zakup nasion", project=O2, env=far1)
check(verdict == "none", "find outside home: the topic does not count", out)
run(S1, "new", "Inny plan")
cands, verdict, out = find1("zakup nasion")
check(verdict == "none" and not cands, "find: with two live threads of the topic the topic decides nothing", out)
run(S1, "stage", "inny-plan", "done", "--by", "person")
hg_setup("--personal", "--root", S1, "--focus", "Cennik")
cands, verdict, out = find1("zakup nasion")
check(verdict == "none", "find in a folder with two topics and no page: the topic is not guessed", out)
run(S1, "new", "Bez tematu")
check(card(S1, "bez-tematu")["project"] == "", "new in a folder with two topics and no page: no topic")
run(S1, "log", "bez-tematu", "Strona.", "--made", "vault/wiki/concepts/b.md")
run(S1, "log", "grzadki-i-podlewanie", "Strona.", "--made", "vault/wiki/concepts/a.md")
(w1 / "c.md").write_text("---\ntitle: Trzecia strona\nproject: cennik\n---\nx\n", encoding="utf-8")
cands, verdict, out = find1("rabaty", "--page", "vault/wiki/concepts/c.md")
check(verdict == "maybe" and cands[0][:3] == ["bez-tematu", "45", "project"],
      "find --page: a thread whose pages belong to the page's topic", out)
# another name is exact or a question: a longer text that holds it may be another topic
run(E, "new", "Garden shed", "--alias", "new roof", day="2026-12-01")
rc, cands, verdict, out = find("new roof for the bicycle shop")
check(verdict == "maybe" and cands[0][:3] == ["garden-shed", "55", "alias_phrase"] and asks(out) == [TE["W2b"].format(title="Garden shed")],
      "find: a longer text around another name is asked about, never taken silently", out)
run(E, "alias", "orchard-harvest", "add", "orchard")
rc, cands, verdict, out = find("orchard")
check(verdict == "one" and cands[0][0] == "orchard-harvest" and len(cands) == 2,
      "find: after a pick the same name is verdict one, and the thread is the first candidate", out)
run(E, "log", "orchard-irrigation-plan", "Page again.", "--link", "wiki/soil.md")
rc, cands, verdict, out = find("orchard", "--page", "wiki/soil.md")
check(verdict == "several", "find: the name of one thread and the page of another stay a question", out)
# a new thread for another session: that session's pages, not this one's
other = "0b5e0000-0000-4000-8000-00000000000a"
rc, out, err = run(S1, "new", "Z kolejki", "--session", other, "--by", "person")
check(rc == 0 and card(S1, "z-kolejki")["project"] == "", "new --session: no topic is taken from the session that runs the command", out + err)
run(S1, "new", "Jawny", "--project", "ogrod")
check(card(S1, "jawny")["project"] == "ogrod", "new --project is kept as given")

# ---- sentences: Polish ones in the Polish folder, no dashes, no forbidden words ------------------------------------
rc, out, err = run(P, "rename", "modul-glosowy", "Moduł mowy", "--by", "person")
check(says(out) == [TP["W7"].format(title="Moduł mowy")], "W7 in Polish", out)
rc, out, err = run(P, "set", "modul-glosowy", "parent", "modul-glosowy")
check(says(out) == [TP["W9"]], "W9 in Polish", out)
rc, out, err = run(P, "stage", "modul-glosowy", "done")
check(says(out) == [W4P], "W4 in Polish", out)
rc, out, err = run(P, "log", "nie-ma", "x")
check(says(out) == [TP["W5"].format(name="„nie-ma”")], "W5 in Polish", out)
rc, out, err = run(P, "merge", "reczna", "modul-glosowy", "--by", "person")
check(says(out) == [TP["W6"].format(a="Ręczna karta", b="Moduł mowy")] and events(P, "reczna")[-1]["summary"] == TP["M1"].format(title="Moduł mowy"),
      "W6 and M1 in Polish", out)
run(P, "new", "Cennik sklepu", day="2026-12-01")
run(P, "new", "Cennik hurtowy", day="2026-12-02")
rc, out, err = run(P, "find", "cennik")
check(asks(out) == [TP["W2"].format(titles="„Cennik hurtowy”, „Cennik sklepu”")], "W2 in Polish", out)
SAYS.extend(ASKED)
bad = [s for s in SAYS if "—" in s or "–" in s]
check(SAYS and not bad, "no em or en dash in any say line (%d lines)" % len(SAYS), bad)
hits = [(s, words.hits(s)) for s in SAYS if words.hits(s)]
check(not hits, "words.py finds nothing in the say lines", hits)
print("DONE")
PY
out="$(cd "$TMP" && $PY "$TMP/store_driver.py" "$TOOLS" "$P" "$E" "$TMP" "$REPO_ROOT/tests/solo" 2>&1)"
count_py "$out"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

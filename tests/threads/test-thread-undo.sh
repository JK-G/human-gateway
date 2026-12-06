#!/usr/bin/env bash
# test-thread-undo.sh - undo at the source: earlier versions of pages saved by the write guard (history.py),
# hg-tool thread undo, depends and forget (thread_undo.py), what depends on a page and hg-tool page-status
# (wiki_graph.py), the two vault log ops retract and restore, and the wiki-query rule for withdrawn and replaced
# pages. Fixtures are built with thread_base from Python and with real guard-write payloads. Self-contained, no
# network, no model. Exit nonzero on failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TOOLS="$PLUGIN/tools"
TMP="$(temp_dir hg-thread-undo)"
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
field() { printf '%s\n' "$1" | grep "^$2	" | head -n 1 | cut -f"$3"; }

H="$TMP/home"
hg setup --personal --new --root "$H" --language en >/dev/null
HP="$TMP/notatki"
hg setup --personal --new --root "$HP" --language pl >/dev/null
t '[ -f "$H/.claude/hg.json" ] && [ -f "$HP/.claude/hg.json" ]' "the fixture folders are hg folders"
mkdir -p "$TMP/record" "$H/vault/wiki/concepts" "$H/vault/wiki/decisions" "$HP/vault/wiki/concepts"
SID="11111111-2222-4333-8444-555555555555"
INDEX="$H/.gateway/history/index.jsonl"

# fx: fixtures through thread_base, never through another package's commands. Prints an event id where it makes one.
cat > "$TMP/fx.py" <<'PY'
import json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
sys.stdout.reconfigure(encoding="utf-8", newline="\n")
import kit_registry as kr
import thread_base as tb
home = Path(sys.argv[2]); conf = kr.load_conf(home); cmd, args = sys.argv[3], sys.argv[4:]
J = lambda s: json.loads(s) if s else None
if cmd == "new":                       # new <tid> <title>
    card = tb.new_card(args[1], tb.is_polish(conf)); card["id"] = args[0]; tb.save_card(home, conf, card)
    print(tb.append_event(home, conf, args[0], "create", "C1", actor="person", after=args[1])["id"])
elif cmd == "op":                      # op <tid> <op> <field> <before json> <after json> [sub] [actor]
    tid, op, fld, before, after = args[0], args[1], args[2], J(args[3]), J(args[4])
    sub = args[5] if len(args) > 5 else ""
    actor = args[6] if len(args) > 6 else "agent"
    card = tb.load_card(home, conf, tid)
    if op in ("stage", "state", "set"):
        card[fld] = after
    elif op == "rename":
        card["title"] = after; card["aliases"].append(before)
    elif op == "alias_add":
        card["aliases"].append(after)
    elif op == "sub_add":
        card["subs"].append(after)
    elif op in ("sub_done", "sub_reopen"):
        for s in card["subs"]:
            if s["id"] == sub:
                s["done"] = after
    elif op == "hand_edit":
        for k, v in after.items():
            card[k] = v
    tb.save_card(home, conf, card)
    print(tb.append_event(home, conf, tid, op, op, actor=actor, field=fld, sub=sub, before=before, after=after)["id"])
elif cmd == "join":                    # join <from> <into>
    a, b = tb.load_card(home, conf, args[0]), tb.load_card(home, conf, args[1])
    old_b = {"aliases": list(b["aliases"]), "folders": list(b["folders"])}
    a["stage"], a["merged_into"] = "dropped", b["id"]; b["aliases"].append(a["title"])
    tb.save_card(home, conf, a); tb.save_card(home, conf, b)
    e1 = tb.append_event(home, conf, a["id"], "merge_into", "M1", actor="person", field="merged_into",
                         before={"stage": "now", "merged_into": ""}, after={"stage": "dropped", "merged_into": b["id"]})
    # the twin names the first; the first names the twin through a rewrite of its line (what thread_store does is
    # its own business: here only the pair matters)
    e2 = tb.append_event(home, conf, b["id"], "merge_from", "M2", actor="person", pair=e1["id"],
                         links=[{"kind": "thread", "ref": a["id"], "role": "ref", "title": a["title"]}],
                         before=old_b, after={"aliases": b["aliases"], "folders": b["folders"]})
    log = tb.log_path(home, conf, a["id"])
    lines = log.read_text(encoding="utf-8").splitlines()
    ev = json.loads(lines[-1]); ev["pair"] = e2["id"]; lines[-1] = json.dumps(ev, ensure_ascii=False, sort_keys=True)
    log.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(e1["id"])
elif cmd == "made":                    # made <tid> <ref> <session>
    link = tb.made_link(home, conf, args[1], args[2])
    print(tb.append_event(home, conf, args[0], "note", "made " + args[1], session=args[2], links=[link])["id"])
elif cmd == "link":                    # link <tid> <kind> <ref>  (a pointer, role ref)
    link = {"kind": args[1], "ref": args[2], "role": "ref", "title": args[2]}
    print(tb.append_event(home, conf, args[0], "note", "points at " + args[2], links=[link])["id"])
elif cmd == "card":                    # card <tid> <key>
    print(json.dumps((tb.load_card(home, conf, args[0]) or {}).get(args[1]), ensure_ascii=False, sort_keys=True))
elif cmd == "active":                  # active <tid> <eid>: yes when the event counts
    events = tb.read_events(home, conf, args[0])
    print("yes" if args[1] in [e["id"] for e in tb.active(events)] else "no")
elif cmd == "last":                    # last <tid>: the last event as JSON
    print(json.dumps(tb.read_events(home, conf, args[0])[-1], ensure_ascii=False, sort_keys=True))
elif cmd == "say":                     # say <key> k=v...: the sentence of the folder's language
    print(tb.text(conf)[args[0]].format(**dict(a.split("=", 1) for a in args[1:])))
elif cmd == "what":                    # what <key>
    print(tb.FIELD_NAMES[tb.is_polish(conf)][args[0]])
PY
fx()  { $PY "$TMP/fx.py" "$TOOLS" "$H" "$@" | tr -d '\r'; }
fxp() { $PY "$TMP/fx.py" "$TOOLS" "$HP" "$@" | tr -d '\r'; }
th()  { (cd "$H" && CLAUDE_PROJECT_DIR="$H" hg thread "$@"); }
thp() { (cd "$HP" && CLAUDE_PROJECT_DIR="$HP" hg thread "$@"); }
# gw <tool> <file> [agent_id] [tool_use_id] [session]: the payload the write guard gets before a Write or an Edit
gw() {
  local agent="" extra=""
  [ -n "${3:-}" ] && agent=",\"agent_id\":$(json_str "$3"),\"agent_type\":\"hg:wiki-librarian\""
  printf '{"session_id":%s,"tool_name":%s,"tool_use_id":%s,"tool_input":{"file_path":%s},"cwd":%s%s}' \
    "$(json_str "${5:-$SID}")" "$(json_str "$1")" "$(json_str "${4:-toolu_$RANDOM$RANDOM}")" "$(json_str "$2")" \
    "$(json_str "$H")" "$agent" | CLAUDE_PROJECT_DIR="$H" hg guard-write
}
lines_n() { if [ -f "$INDEX" ]; then wc -l < "$INDEX" | tr -d ' '; else echo 0; fi; }
last_index() { tail -n 1 "$INDEX"; }
sha256() { $PY -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1" | tr -d '\r'; }
page() {  # page <file> <title> <body line> [extra frontmatter line]
  printf -- '---\ntype: concept\ntitle: %s\nproject: cross\ntemporal: living\nstatus: active\nlast_verified: 2026-12-01\nsources: []\naliases: []\nsummary: %s.\n%s---\n# %s\n\n%s\n' \
    "$2" "$2" "${4:+$4
}" "$2" "$3" > "$1"
}
says_of() { printf '%s\n' "$1" | grep '^say	' | cut -f2-; }

# --- earlier versions: the write guard saves a page before it changes -----------------------------------------
A="$H/vault/wiki/concepts/alpha.md"
page "$A" "Alpha" "First version."
gw Edit "$A" "" toolu_a1; rc=$?
t '[ $rc -eq 0 ] && [ "$(lines_n)" = 1 ]' "a page edit through the guard appends one index line" "$rc $(cat "$INDEX" 2>/dev/null)"
L="$(last_index)"; SHA="$(sha256 "$A")"
t 'printf "%s" "$L" | jtrue "d[\"path\"]==\"vault/wiki/concepts/alpha.md\" and d[\"existed\"] and d[\"pre\"]==\"$SHA\" and d[\"session\"]==\"$SID\" and d[\"tool\"]==\"Edit\" and d[\"tool_use_id\"]==\"toolu_a1\" and d[\"agent\"]==\"\" and d[\"id\"].startswith(\"h\") and len(d[\"id\"])==11 and d[\"size\"]>0"' \
  "the line holds path, session, tool, tool_use_id, existed and the sha256 of the bytes" "$L"
t '[ -f "$H/.gateway/history/blobs/${SHA:0:2}/$SHA" ] && cmp -s "$A" "$H/.gateway/history/blobs/${SHA:0:2}/$SHA"' "the blob holds the page's bytes"
gw Edit "$A" "" toolu_a1 >/dev/null
t '[ "$(lines_n)" = 1 ]' "no line for a true repeat of one call: the same page, session and tool_use_id, the same version" "$(cat "$INDEX")"
gw Edit "$A" >/dev/null
t '[ "$(lines_n)" = 2 ]' "another call that finds the same version (a failed edit, then the real one) keeps its own line" "$(cat "$INDEX")"
gw Edit "$A" "" toolu_a1 "22222222-2222-4333-8444-555555555555" >/dev/null
t '[ "$(lines_n)" = 3 ]' "another session gets its own line for the same version"
page "$A" "Alpha" "Second version."
gw Edit "$A" agent-lib1 >/dev/null
L="$(last_index)"
t '[ "$(lines_n)" = 4 ] && printf "%s" "$L" | jtrue "d[\"agent\"]==\"agent-lib1\" and d[\"session\"]==\"$SID\""' \
  "a subagent's payload saves a version too, under the session id, with its agent id" "$L"
N="$H/vault/wiki/concepts/fresh.md"
gw Write "$N" >/dev/null
L="$(last_index)"
t 'printf "%s" "$L" | jtrue "d[\"path\"].endswith(\"fresh.md\") and d[\"existed\"]==False and d[\"pre\"]==\"\""' "a new page gives existed false and no pre" "$L"
BIG="$H/vault/wiki/concepts/big.md"
$PY -c 'import sys; open(sys.argv[1],"w").write("---\ntitle: Big\n---\n" + "x" * 1100000 + "\n")' "$BIG"
gw Edit "$BIG" >/dev/null
L="$(last_index)"
t 'printf "%s" "$L" | jtrue "d[\"path\"].endswith(\"big.md\") and d[\"existed\"] and d[\"pre\"]==\"\" and d.get(\"skipped\")==\"size\""' "a file over 1 MiB is not copied: skipped size" "$L"
n="$(lines_n)"
printf 'x\n' > "$H/vault/wiki/concepts/notes.txt"
gw Edit "$H/vault/wiki/concepts/notes.txt" >/dev/null
mkdir -p "$H/vault/daily"; printf 'day\n' > "$H/vault/daily/2026-12-03.md"
gw Edit "$H/vault/daily/2026-12-03.md" >/dev/null
gw Edit "$H/CLAUDE.md" >/dev/null
t '[ "$(lines_n)" = "$n" ]' "no line for a file that is not a page, a private page or a file outside the vault" "$(tail -n 3 "$INDEX")"
cp "$H/.claude/hg.json" "$TMP/hg.json.bak"
jedit "$TMP/hg.json.bak" "$H/.claude/hg.json" 'd["threads"]={"record": "off"}'
page "$A" "Alpha" "Third version."
gw Edit "$A" >/dev/null
t '[ "$(lines_n)" = "$n" ]' "no line when threads.record is off"
cp "$TMP/hg.json.bak" "$H/.claude/hg.json"
gw Edit "$A" "" toolu_rep >/dev/null
t '[ "$(lines_n)" = $((n+1)) ]' "and a line again when it is on"
# another process holds the lock of the home: the guard waits 50 ms, appends anyway and passes in silence
mkdir -p "$H/.gateway/threads"; printf '99999\n' > "$H/.gateway/threads/lock"
page "$A" "Alpha" "Fourth version."
n="$(lines_n)"
out="$(gw Edit "$A" "" toolu_locked 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(lines_n)" = $((n+1)) ] && last_index | jtrue "d[\"tool_use_id\"]==\"toolu_locked\""' "with the lock held by another process the line is still appended, exit 0, no output" "$rc $out"
t '[ -f "$H/.gateway/threads/lock" ] && [ "$(cat "$H/.gateway/threads/lock")" = 99999 ]' "and the other process's lock is left alone"
rm -f "$H/.gateway/threads/lock"
gw Edit "$A" "" toolu_rep >/dev/null
# the duplicate rule reads only the last 64 KiB of the index
$PY - "$INDEX" <<'PY'
import json, sys
with open(sys.argv[1], "a", encoding="utf-8", newline="\n") as fh:
    for k in range(700):
        fh.write(json.dumps({"id": "hpad%07d" % k, "at": "2026-12-03T12:00:00Z", "path": "vault/wiki/concepts/pad.md", "session": "padding-session",
                             "existed": True, "pre": "0" * 64, "note": "p" * 40}) + "\n")
PY
n="$(lines_n)"
t '[ "$(wc -c < "$INDEX")" -gt 65536 ]' "the index is padded beyond 64 KiB"
gw Edit "$A" "" toolu_rep >/dev/null
t '[ "$(lines_n)" = $((n+1)) ]' "the same call's newest line is beyond the last 64 KiB: a line is written (only the tail is read)"
gw Edit "$A" "" toolu_rep >/dev/null
t '[ "$(lines_n)" = $((n+1)) ]' "with its newest line in the tail of a large index, a repeat of the call writes no line"
t '$PY -c "import json,sys; [json.loads(l) for l in open(sys.argv[1],encoding=\"utf-8\")]" "$INDEX"' "every index line is still JSON"
SAVED=$(lines_n)
out="$(echo 'garbage' | CLAUDE_PROJECT_DIR="$H" hg guard-write 2>&1)"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(lines_n)" = "$SAVED" ]' "a payload that is not JSON saves nothing and passes" "$rc $out"

# --- undo of card changes ----------------------------------------------------------------------------------
E_CREATE="$(fx new launch 'Acme Notes launch')"
E_STAGE="$(fx op launch stage stage '"now"' '"next"')"
out="$(th undo "$E_STAGE")"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	person" && [ "$(says_of "$out")" = "$(fx say W4)" ]' "undo without --by person is refused with W4" "$rc $out"
out="$(th undo "$E_STAGE" --by person)"; rc=$?
UNDO_STAGE="$(field "$out" undone 3)"
t '[ $rc -eq 0 ] && [ "$(field "$out" undone 2)" = "$E_STAGE" ] && [ -n "$UNDO_STAGE" ] && [ "$(fx card launch stage)" = "\"now\"" ]' "undo of a stage puts the stage back" "$rc $out"
t '[ "$(says_of "$out")" = "$(fx say U6 what="$(fx what stage)" title="Acme Notes launch")" ] && ! has "$out" "next	index" && ! has "$out" "confirm	"' "U6 names the field and the thread, no page, no question" "$out"
L="$(fx last launch)"
t 'printf "%s" "$L" | jtrue "d[\"op\"]==\"undo\" and d[\"actor\"]==\"person\" and d[\"undo_of\"]==\"$E_STAGE\" and d[\"before\"]=={\"stage\":\"next\"} and d[\"after\"]=={\"stage\":\"now\"} and d[\"summary\"]==\"Entry $E_STAGE undone.\""' \
  "the undo event holds undo_of, before, after and the Z1 summary" "$L"
t '[ "$(fx active launch "$E_STAGE")" = no ]' "the undone event no longer counts"
out="$(th undo "$E_STAGE" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	undone" && [ "$(says_of "$out")" = "$(fx say U9)" ]' "undoing it again: refused undone, U9" "$rc $out"
out="$(th undo e00000000 --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	unknown_event" && [ "$(says_of "$out")" = "$(fx say U10 name=e00000000)" ]' "an unknown entry: refused unknown_event, U10" "$rc $out"
out="$(th undo "$UNDO_STAGE" --by person)"; rc=$?
t '[ $rc -eq 0 ] && [ "$(fx card launch stage)" = "\"next\"" ] && [ "$(fx active launch "$E_STAGE")" = yes ]' "undo of the undo brings the card value back, and the entry counts again" "$rc $out"

E_STATE="$(fx op launch state state '""' '"Copy is ready."')"
th undo "$E_STATE" --by person >/dev/null
t '[ "$(fx card launch state)" = "\"\"" ]' "undo of a state puts the old text back"
E_SET="$(fx op launch set tags '[]' '["web","sales"]')"
th undo "$E_SET" --by person >/dev/null
t '[ "$(fx card launch tags)" = "[]" ]' "undo of a set puts the old list back"
E_SUB="$(fx op launch sub_add '' 'null' '{"id":"a1b","text":"write the page","done":false}' a1b)"
E_DONE="$(fx op launch sub_done '' 'false' 'true' a1b)"
out="$(th undo "$E_DONE" --by person)"
t '[ "$(fx card launch subs)" = "[{\"done\": false, \"id\": \"a1b\", \"text\": \"write the page\"}]" ] && has "$out" "$(fx say U6 what="$(fx what sub)" title="Acme Notes launch")"' "undo of a ticked subtask unticks it" "$out $(fx card launch subs)"
th undo "$E_SUB" --by person >/dev/null
t '[ "$(fx card launch subs)" = "[]" ]' "undo of an added subtask removes its line"
E_REN="$(fx op launch rename title '"Acme Notes launch"' '"Sales start"')"
th undo "$E_REN" --by person >/dev/null
t '[ "$(fx card launch title)" = "\"Acme Notes launch\"" ] && [ "$(fx card launch aliases)" = "[]" ]' "undo of a rename puts the title back and drops the old title from the other names" "$(fx card launch title) $(fx card launch aliases)"
E_ALIAS="$(fx op launch alias_add aliases 'null' '"go-live"')"
th undo "$E_ALIAS" --by person >/dev/null
t '[ "$(fx card launch aliases)" = "[]" ]' "undo of an added alias removes it"
E_HAND="$(fx op launch hand_edit '' '{"stage":"next","state":""}' '{"stage":"waiting","state":"Waits for the printer."}' '' person)"
out="$(th undo "$E_HAND" --by person)"
t '[ "$(fx card launch stage)" = "\"next\"" ] && [ "$(fx card launch state)" = "\"\"" ] && [ "$(says_of "$out" | wc -l | tr -d " ")" = 2 ]' "undo of a hand edit puts every key back, one U6 per key" "$out"
out="$(th undo "$E_CREATE" --by person)"; rc=$?
t '[ $rc -eq 0 ] && [ "$(fx card launch stage)" = "\"dropped\"" ] && [ -f "$H/vault/threads/launch.md" ] && [ -f "$H/vault/threads/log/launch.jsonl" ]' "undo of a create drops the thread; the card and its log stay" "$rc $out"
th undo "$(field "$out" undone 3)" --by person >/dev/null
t '[ "$(fx card launch stage)" = "\"next\"" ]' "and undoing that brings the stage back"

# a join: both cards go back
fx new web 'Web shop' >/dev/null; fx new shop 'Shop' >/dev/null
E_JOIN="$(fx join web shop)"
t '[ "$(fx card web merged_into)" = "\"shop\"" ] && [ "$(fx card shop aliases)" = "[\"Web shop\"]" ]' "fixture: web is joined into shop"
out="$(th undo "$E_JOIN" --by person)"; rc=$?
t '[ $rc -eq 0 ] && [ "$(fx card web merged_into)" = "\"\"" ] && [ "$(fx card web stage)" = "\"now\"" ] && [ "$(fx card shop aliases)" = "[]" ]' "undo of a join puts both cards back" "$rc $out $(fx card shop aliases)"
L="$(fx last shop)"
t 'printf "%s" "$L" | jtrue "d[\"op\"]==\"undo\" and d[\"before\"]=={\"aliases\":[\"Web shop\"]} and d[\"after\"]=={\"aliases\":[]}"' "the twin card gets its own undo event" "$L"
t 'has "$out" "$(fx say U7 title="Web shop")"' "the join's thread link is only unlinked (U7)" "$out"

# a conflict on a card field, then --force
E_S1="$(fx op launch stage stage '"next"' '"later"')"
fx op launch stage stage '"later"' '"waiting"' >/dev/null
out="$(th undo "$E_S1" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "changed	stage" && has "$out" "refused	changed" && [ "$(says_of "$out")" = "$(fx say U11 title="Acme Notes launch" what="$(fx what stage)")" ] && [ "$(fx card launch stage)" = "\"waiting\"" ]' \
  "a field changed again since the entry: changed, U11, refused changed, nothing written" "$rc $out"
out="$(th undo "$E_S1" --by person --force)"; rc=$?
t '[ $rc -eq 0 ] && [ "$(fx card launch stage)" = "\"next\"" ]' "with --force the old value is put back" "$rc $out"

# --- a ref link only unlinks ---------------------------------------------------------------------------------
BEFORE_A="$(sha256 "$A")"
E_REF="$(fx link launch page wiki/concepts/alpha.md)"
out="$(th undo "$E_REF" --by person)"; rc=$?
t '[ $rc -eq 0 ] && [ "$(sha256 "$A")" = "$BEFORE_A" ] && [ "$(says_of "$out")" = "$(fx say U7 title="Acme Notes launch")" ] && ! has "$out" "would	"' "undo of a ref link only unlinks: the page is not touched, U7" "$rc $out"
E_FILE="$(fx link launch url https://sklep-test.pl/cennik)"
out="$(th undo "$E_FILE" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "$(fx say U7 title="Acme Notes launch")"' "undo of a link to an address only unlinks" "$rc $out"

# --- a made page, edited: the earlier version comes back byte for byte after --yes ----------------------------
B="$H/vault/wiki/concepts/beta.md"
page "$B" "Beta" "Before the session."
cp "$B" "$TMP/beta.v0"
gw Edit "$B" >/dev/null
page "$B" "Beta" "After the session."
cp "$B" "$TMP/beta.v1"
E_B="$(fx made launch wiki/concepts/beta.md "$SID")"
t '[ "$($PY -c "import json,sys; print(json.loads(sys.argv[1])[\"links\"][0][\"change\"])" "$(fx last launch)" | tr -d "\r")" = edited ]' "fixture: the made link says edited"
logn="$(wc -l < "$H/vault/log.jsonl" 2>/dev/null || echo 0)"
out="$(th undo "$E_B" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "would	restore	wiki/concepts/beta.md	Beta" && has "$out" "confirm	$E_B" && [ "$(says_of "$out")" = "$(fx say U2 page=Beta)" ]' "a restore prints would, U2 and confirm" "$rc $out"
t 'cmp -s "$B" "$TMP/beta.v1" && [ "$(fx active launch "$E_B")" = yes ] && [ "$(wc -l < "$H/vault/log.jsonl" 2>/dev/null || echo 0)" = "$logn" ]' "nothing is written before --yes"
out="$(th undo "$E_B" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && cmp -s "$B" "$TMP/beta.v0"' "after --yes the page is back byte for byte" "$rc $out"
t 'has "$out" "next	index" && [ "$(says_of "$out")" = "$(fx say U5 page=Beta)" ]' "next index and U5" "$out"
L="$(tail -n 1 "$H/vault/log.jsonl")"
t 'printf "%s" "$L" | jtrue "d[\"op\"]==\"restore\" and d[\"agent\"]==\"hg-thread\" and d[\"outputs\"]==[\"wiki/concepts/beta.md\"] and d[\"note\"]==\"\""' "one vault log line, op restore, agent hg-thread, no note" "$L"
L="$(fx last launch)"; IL="$(last_index)"
t 'printf "%s" "$L" | jtrue "d[\"op\"]==\"undo\" and len(d[\"links\"])==1 and d[\"links\"][0][\"role\"]==\"made\" and d[\"links\"][0][\"change\"]==\"edited\" and d[\"links\"][0][\"pre_id\"]==d[\"links\"][0][\"upto\"]"' "the undo event links the page as made, pre_id equal to upto" "$L"
t 'printf "%s" "$IL" | jtrue "d[\"tool\"]==\"undo\" and d[\"path\"]==\"vault/wiki/concepts/beta.md\"" && [ "$($PY -c "import json,sys; print(json.loads(sys.argv[1])[\"id\"])" "$IL" | tr -d "\r")" = "$($PY -c "import json,sys; print(json.loads(sys.argv[1])[\"links\"][0][\"pre_id\"])" "$L" | tr -d "\r")" ]' \
  "history.save stored the page before the undo, and the link names that entry" "$IL"
UNDO_B="$(field "$out" undone 3)"
out="$(th undo "$UNDO_B" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && cmp -s "$B" "$TMP/beta.v1" && [ "$(fx active launch "$E_B")" = yes ]' "undo of the undo brings the page back as the session left it" "$rc $out"

# a page conflict: the page changed after the entry
C="$H/vault/wiki/concepts/gamma.md"
page "$C" "Gamma" "v0"; cp "$C" "$TMP/gamma.v0"
gw Edit "$C" >/dev/null; page "$C" "Gamma" "v1"
E_C="$(fx made launch wiki/concepts/gamma.md "$SID")"
page "$C" "Gamma" "changed by hand later"
out="$(th undo "$E_C" --by person --yes)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "changed	wiki/concepts/gamma.md" && has "$out" "refused	changed" && [ "$(says_of "$out")" = "$(fx say U3 page=Gamma)" ] && grep -q "changed by hand later" "$C"' "a page changed after the entry: changed, U3, refused changed" "$rc $out"
out="$(th undo "$E_C" --by person --force)"; rc=$?
t '[ $rc -eq 0 ] && cmp -s "$C" "$TMP/gamma.v0" && [ "$(says_of "$out")" = "$(fx say U5 page=Gamma)" ]' "with --force the page is restored, without a second question" "$rc $out"

# two logged changes of one page: undoing the second restores what the first left
D="$H/vault/wiki/concepts/delta-two.md"
page "$D" "Delta two" "v0"
gw Edit "$D" >/dev/null; page "$D" "Delta two" "v1"
gw Edit "$D" >/dev/null; page "$D" "Delta two" "v2"
gw Edit "$D" >/dev/null; page "$D" "Delta two" "v3"; cp "$D" "$TMP/delta.v3"
E_FIRST="$(fx made launch wiki/concepts/delta-two.md "$SID")"
gw Edit "$D" >/dev/null; page "$D" "Delta two" "v4"
E_SECOND="$(fx made launch wiki/concepts/delta-two.md "$SID")"
out="$(th undo "$E_SECOND" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && cmp -s "$D" "$TMP/delta.v3"' "undo of the second of two logged changes restores exactly what the first left" "$rc $out $(cat "$D")"
# the same, with a call that changed nothing (a failed or refused edit) right before the first log
D2="$H/vault/wiki/concepts/delta-noop.md"
page "$D2" "Delta noop" "v0"
gw Edit "$D2" >/dev/null; page "$D2" "Delta noop" "v1"
gw Edit "$D2" >/dev/null; page "$D2" "Delta noop" "v2"; cp "$D2" "$TMP/delta-noop.v2"
gw Edit "$D2" >/dev/null   # the edit failed: the page stays v2
E_N1="$(fx made launch wiki/concepts/delta-noop.md "$SID")"
gw Edit "$D2" >/dev/null; page "$D2" "Delta noop" "v3"
E_N2="$(fx made launch wiki/concepts/delta-noop.md "$SID")"
out="$(th undo "$E_N2" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && cmp -s "$D2" "$TMP/delta-noop.v2"' "a failed edit before the first log: undo of the second still restores what the first left" "$rc $out $(cat "$D2")"

# --- a made page, created: retracted, never deleted --------------------------------------------------------
P="$H/vault/wiki/concepts/pricing.md"
gw Write "$P" >/dev/null
page "$P" "Pricing" "The new price list."
E_P="$(fx made launch wiki/concepts/pricing.md "$SID")"
page "$H/vault/wiki/concepts/uses-pricing.md" "Uses pricing" 'See [[pricing]] and ![[pricing#Tiers]].' 'derived_from: [wiki/concepts/pricing.md]'
page "$H/vault/wiki/concepts/code-only.md" "Code only" $'```\n[[pricing]]\n```\nAnd `[[pricing]]` inline.'
fx new prices 'Price list' >/dev/null
fx link prices page wiki/concepts/pricing.md >/dev/null
mkdir -p "$H/gates"
printf -- '---\nid: price-check\ntitle: Price check\nproject: cross\naccountable: role\ninputs:\n  - vault/wiki/concepts/pricing.md\n---\n# Price check\n' > "$H/gates/price-check.md"
cp "$P" "$TMP/pricing.before"
out="$(th undo "$E_P" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "would	retract	wiki/concepts/pricing.md	Pricing" && has "$out" "confirm	$E_P"' "a retract prints would and confirm" "$rc $out"
t 'has "$out" "depends	page	wiki/concepts/uses-pricing.md	Uses pricing	derived_from" && has "$out" "depends	page	wiki/concepts/uses-pricing.md	Uses pricing	link" && has "$out" "depends	page	wiki/concepts/uses-pricing.md	Uses pricing	transclude" && has "$out" "depends	thread	prices	Price list	ref" && has "$out" "depends	gate	price-check	Price check	input" && ! has "$out" "code-only"' \
  "dependents: frontmatter, link, transclusion, a thread, a gate; nothing from code" "$out"
t '[ "$(says_of "$out")" = "$(fx say U1 page=Pricing pages=1 threads=1 other=1)" ] && ! has "$out" "depends	thread	launch"' "U1 counts pages, threads and other places, without the entry being undone" "$out"
t 'cmp -s "$P" "$TMP/pricing.before"' "nothing is written before --yes"
dep="$(th depends wiki/concepts/pricing.md)"; rc=$?
t '[ $rc -eq 0 ] && has "$dep" "depends	thread	launch	Acme Notes launch	made" && has "$dep" "depends	gate	price-check"' "thread depends lists the same, the entry's own thread included" "$rc $dep"
out="$(th undo "$E_P" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && [ -f "$P" ] && grep -q "^status: retracted$" "$P" && [ "$(grep -c "^status:" "$P")" = 1 ] && [ "$(says_of "$out")" = "$(fx say U4 page=Pricing)" ]' "after --yes the created page is retracted and stays where it is (U4)" "$rc $out"
t '[ "$(diff "$TMP/pricing.before" "$P" | grep -c "^[<>]")" = 2 ]' "only the status line changed" "$(diff "$TMP/pricing.before" "$P")"
L="$(tail -n 1 "$H/vault/log.jsonl")"
t 'printf "%s" "$L" | jtrue "d[\"op\"]==\"retract\" and d[\"agent\"]==\"hg-thread\" and d[\"outputs\"]==[\"wiki/concepts/pricing.md\"]"' "one vault log line, op retract" "$L"
out="$(th undo "$(field "$out" undone 3)" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && cmp -s "$P" "$TMP/pricing.before"' "undo of the retract brings the page back" "$rc $out"

# a made page with nothing saved: a decision is retracted, another type is refused
DEC="$H/vault/wiki/decisions/cross--2026-12-03-price.md"
printf -- '---\ntype: decision\ntitle: Price decision\nproject: cross\ntemporal: snapshot\nlast_verified: 2026-12-03\nsources: []\naliases: []\nsummary: x.\ndecided: 2026-12-03\n---\n# Price decision\n' > "$DEC"
E_DEC="$(fx made launch wiki/decisions/cross--2026-12-03-price.md '')"
t '[ "$($PY -c "import json,sys; print(json.loads(sys.argv[1])[\"links\"][0][\"change\"])" "$(fx last launch)" | tr -d "\r")" = unknown ]' "fixture: a made link with no session is unknown"
out="$(th undo "$E_DEC" --by person --yes)"; rc=$?
t '[ $rc -eq 0 ] && grep -q "^status: retracted$" "$DEC"' "unknown on a decision: retracted (the status line is added when missing)" "$rc $out"
E_UNK="$(fx made launch wiki/concepts/alpha.md '')"
out="$(th undo "$E_UNK" --by person --yes)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	no_preimage" && [ "$(says_of "$out")" = "$(fx say U8 page=Alpha)" ]' "unknown on another type: refused no_preimage, U8" "$rc $out"

# --- forget --------------------------------------------------------------------------------------------------
F="$H/vault/wiki/concepts/secret.md"
page "$F" "Secret page" "held a secret"
cp "$F" "$H/vault/wiki/concepts/same-bytes.md"
gw Edit "$F" >/dev/null; gw Edit "$H/vault/wiki/concepts/same-bytes.md" >/dev/null
FSHA="$(sha256 "$F")"
page "$F" "Secret page" "cleaned"
gw Edit "$F" >/dev/null; FSHA2="$(sha256 "$F")"
page "$F" "Secret page" "cleaned twice"
E_F="$(fx made launch wiki/concepts/secret.md "$SID")"
out="$(th forget wiki/concepts/secret.md)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	person"' "forget needs --by person" "$rc $out"
out="$(th forget wiki/concepts/secret.md --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "forgotten	wiki/concepts/secret.md	2" && [ "$(says_of "$out")" = "$(fx say U12 page="Secret page")" ]' "forget prints the count and U12" "$rc $out"
t '[ ! -f "$H/.gateway/history/blobs/${FSHA2:0:2}/$FSHA2" ] && [ -f "$H/.gateway/history/blobs/${FSHA:0:2}/$FSHA" ]' "its blobs are removed, except one another page's line names"
t '$PY -c "import json,sys; L=[json.loads(l) for l in open(sys.argv[1],encoding=\"utf-8\")]; m=[l for l in L if l[\"path\"].endswith(\"secret.md\")]; sys.exit(0 if m and all(l[\"pre\"]==\"\" and l.get(\"forgotten\") is True for l in m) else 1)" "$INDEX"' "the page's lines say pre empty and forgotten true"
out="$(th undo "$E_F" --by person --yes)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	no_preimage" && [ "$(says_of "$out")" = "$(fx say U8 page="Secret page")" ] && grep -q "cleaned twice" "$F"' "a later undo of that entry: no_preimage, U8, the page untouched" "$rc $out"
out="$(th forget wiki/concepts/never-saved.md --by person)"; rc=$?
t '[ $rc -eq 0 ] && [ "$out" = "$(printf "forgotten\twiki/concepts/never-saved.md\t0")" ]' "forget of a page with nothing saved prints 0 and no U12 (nothing was removed)" "$rc $out"

# --- prune: old versions nobody names go, a version a thread entry names stays -------------------------------
out="$($PY - "$TOOLS" "$H" <<'PY' 2>&1
import hashlib, json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1]); sys.stdout.reconfigure(encoding="utf-8")
import kit_registry as kr, thread_base as tb, history
home = Path(sys.argv[2]); conf = kr.load_conf(home)
import os, time
def blob(data, age=86400):
    sha = hashlib.sha256(data).hexdigest(); p = history.blob_path(home, sha); p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data); t = time.time() - age; os.utime(str(p), (t, t)); return sha
old, kept, mid = blob(b"old version nobody names\n"), blob(b"old version a thread names\n"), blob(b"old version named as upto\n")
fresh = blob(b"a version on_write is about to name\n", age=0)
idx = history.index_path(home)
tb.append_line(idx, {"id": "hold0000001", "at": "2026-01-02T12:00:00Z", "session": "", "path": "vault/wiki/concepts/o.md", "existed": True, "pre": old})
tb.append_line(idx, {"id": "hold0000002", "at": "2026-01-02T12:00:00Z", "session": "", "path": "vault/wiki/concepts/k.md", "existed": True, "pre": kept})
tb.append_line(idx, {"id": "hold0000003", "at": "2026-01-02T12:00:00Z", "session": "", "path": "vault/wiki/concepts/k.md", "existed": True, "pre": mid})
tb.append_event(home, conf, "launch", "note", "names an old version", links=[{"kind": "page", "ref": "wiki/concepts/k.md", "role": "made", "change": "edited", "pre_id": "hold0000002", "pre": kept, "post": "", "upto": "hold0000003"}])
before = len(tb.read_lines(idx))
n = history.prune(home, conf)
ids = [e.get("id") for e in tb.read_lines(idx)]
print("ok" if n == 1 and len(ids) == before - 1 and "hold0000001" not in ids and "hold0000002" in ids else "bad %s %s" % (n, ids[-3:]))
print("ok" if not history.blob_path(home, old).exists() and history.blob_path(home, kept).exists() else "bad blobs")
print("ok" if "hold0000003" in ids and history.blob_path(home, mid).exists() else "bad upto")
print("ok" if history.blob_path(home, fresh).exists() else "bad fresh")
PY
)"
out="$(printf '%s' "$out" | tr -d '\r')"
t '[ "$out" = "$(printf "ok\nok\nok\nok")" ]' "prune drops an old line nobody names and its blob; keeps a line a thread entry names as pre_id or only as upto, and a blob younger than an hour" "$out"

# --- exit codes ----------------------------------------------------------------------------------------------
th undo --by person >/dev/null 2>&1; rc1=$?
th undo a b --by person >/dev/null 2>&1; rc2=$?
th depends >/dev/null 2>&1; rc3=$?
th forget vault/raw/x.md --by person >/dev/null 2>&1; rc4=$?
th undo "$E_STAGE" --by robot >/dev/null 2>&1; rc5=$?
t '[ $rc1 -eq 2 ] && [ $rc2 -eq 2 ] && [ $rc3 -eq 2 ] && [ $rc4 -eq 2 ] && [ $rc5 -eq 2 ]' "a wrong command line exits 2" "$rc1 $rc2 $rc3 $rc4 $rc5"

# --- the vault log ops, in the tool and in both schema files -------------------------------------------------
(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg log --op retract --agent test --outputs wiki/concepts/x.md); rc1=$?
(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg log --op restore --agent test --outputs wiki/concepts/x.md); rc2=$?
t '[ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ "$(tail -n 1 "$H/vault/log.jsonl" | cut -c1-1)" = "{" ]' "hg log accepts retract and restore" "$rc1 $rc2"
for f in "$PLUGIN/templates/workspace/vault/schema.md" "$REPO_ROOT/tests/fixtures/workspace/vault/schema.md"; do
  t 'grep -q "^| \`retract\` |" "$f" && grep -q "^| \`restore\` |" "$f"' "the two ops stand in $(basename "$(dirname "$(dirname "$(dirname "$f")")")")/vault/schema.md"
done

# --- page-status -------------------------------------------------------------------------------------------
W="$H/vault/wiki/concepts"
sedi() { sed -i.bak "$1" "$2" && rm -f "$2.bak"; }   # in-place edit that BSD sed (macOS) and GNU sed both take
page "$W/s1.md" "S1" "old" 'superseded_by: wiki/concepts/s2.md'; sedi 's/^status: active$/status: superseded/' "$W/s1.md"
page "$W/s2.md" "S2" "new"
page "$W/r1.md" "R1" "old" 'superseded_by: wiki/concepts/r2.md'; sedi 's/^status: active$/status: superseded/' "$W/r1.md"
page "$W/r2.md" "R2" "mid" 'superseded_by: wiki/concepts/r3.md'; sedi 's/^status: active$/status: superseded/' "$W/r2.md"
page "$W/r3.md" "R3" "gone"; sedi 's/^status: active$/status: retracted/' "$W/r3.md"
page "$W/m1.md" "M1" "old" 'superseded_by: wiki/concepts/nowhere.md'; sedi 's/^status: active$/status: superseded/' "$W/m1.md"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg page-status wiki/concepts/s1.md vault/wiki/concepts/r1.md r3 wiki/concepts/m1.md wiki/concepts/nowhere.md s2)"; rc=$?
exp="$(printf 'status\twiki/concepts/s1.md\tsuperseded\twiki/concepts/s2.md\nstatus\twiki/concepts/r1.md\tsuperseded\t\nstatus\twiki/concepts/r3.md\tretracted\t\nstatus\twiki/concepts/m1.md\tsuperseded\t\nstatus\twiki/concepts/nowhere.md\tmissing\t\nstatus\twiki/concepts/s2.md\tactive\t')"
t '[ $rc -eq 0 ] && [ "$out" = "$exp" ]' "page-status: superseded to active, a chain to a retracted page, retracted, to a missing page, missing, active" "$rc
$out"
i=1; prev=""
while [ $i -le 7 ]; do
  page "$W/c$i.md" "C$i" "link $i" "superseded_by: wiki/concepts/c$((i+1)).md"; sedi 's/^status: active$/status: superseded/' "$W/c$i.md"
  i=$((i+1))
done
page "$W/c8.md" "C8" "end"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg page-status wiki/concepts/c3.md wiki/concepts/c2.md)"
t '[ "$out" = "$(printf "status\twiki/concepts/c3.md\tsuperseded\twiki/concepts/c8.md\nstatus\twiki/concepts/c2.md\tsuperseded\t")" ]' "superseded_by is followed for at most 5 steps" "$out"
page "$W/indexing-strategy.md" "Indexing strategy" "a page whose name starts with index"
page "$W/twin.md" "Twin one" "one"; mkdir -p "$H/vault/wiki/entities"; page "$H/vault/wiki/entities/twin.md" "Twin two" "two"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg page-status indexing-strategy '[[indexing-strategy]]' twin)"
exp="$(printf 'status\twiki/concepts/indexing-strategy.md\tactive\t\nstatus\twiki/concepts/indexing-strategy.md\tactive\t\nstatus\twiki/concepts/twin.md\tactive\t\nstatus\twiki/entities/twin.md\tactive\t')"
t '[ "$out" = "$exp" ]' "page-status: a page named index-something is a page; a stem in two folders prints both" "$out"
case "$H" in
  [A-Za-z]:/*)
    MP="/$(printf '%s' "${H:0:1}" | tr 'A-Z' 'a-z')${H:2}/vault/wiki/concepts/s2.md"
    out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg page-status "$MP")"
    t '[ "$out" = "$(printf "status\twiki/concepts/s2.md\tactive\t")" ]' "page-status: a Git Bash /c/... path names the page" "$MP $out" ;;
esac
(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg page-status >/dev/null 2>&1); rc=$?
t '[ $rc -eq 2 ]' "page-status with no page exits 2"

# --- the wiki-query skill ------------------------------------------------------------------------------------
WQ="$PLUGIN/skills/wiki-query/SKILL.md"
t 'grep -qF "hg-tool page-status" "$WQ" && grep -qF "An index line flagged \`(retracted)\` is never a match" "$WQ"' "wiki-query runs page-status and never matches a retracted index line"
t 'grep -qF "drop a" "$WQ" && grep -qF "\`retracted\` or \`missing\` page" "$WQ" && grep -qF "replace a \`superseded\` page" "$WQ"' "wiki-query drops retracted and missing pages and replaces superseded ones"
t 'grep -qF "## Retracted" "$WQ" && grep -qF "## History" "$WQ" && grep -qF "not current knowledge" "$WQ"' "History and Retracted sections are not current knowledge"
t 'grep -qF "reports as \`active\`" "$WQ"' "derived_from lists only active pages"
t 'grep -qF "W notatkach nie ma aktualnej odpowiedzi. Wcześniejsza odpowiedź została wycofana." "$WQ" && grep -qF "The notes hold no current answer. An earlier answer was withdrawn." "$WQ"' "the sentence for every match dropped, in both languages"
t 'grep -qF "When it prints \`personal\`, the folder is one person'"'"'s own" "$WQ"' "the personal-folder wording stays"

# --- Polish sentences ----------------------------------------------------------------------------------------
E_PL="$(fxp new cennik 'Nowy cennik')"
E_PS="$(fxp op cennik stage stage '"now"' '"next"')"
out="$(thp undo "$E_PS" --by person)"; rc=$?
t '[ $rc -eq 0 ] && [ "$(says_of "$out")" = "$(fxp say U6 what="$(fxp what stage)" title="Nowy cennik")" ] && has "$out" "Cofnięte: etap w wątku „Nowy cennik”."' "Polish: U6 from thread_base.TEXT" "$out"
L="$(fxp last cennik)"
summary="$(printf '%s' "$L" | $PY -c 'import json,sys; sys.stdout.reconfigure(encoding="utf-8"); print(json.loads(sys.stdin.buffer.read().decode("utf-8"))["summary"])' | tr -d '\r')"
t '[ "$summary" = "$(fxp say Z1 event="$E_PS")" ] && [ "$summary" = "Cofnięto wpis $E_PS." ]' "Polish: the Z1 summary" "$summary"
out="$(thp undo "$E_PS" --by agent)"; rc=$?
t '[ $rc -eq 1 ] && [ "$(says_of "$out")" = "$(fxp say W4)" ]' "Polish: W4" "$out"
PP="$HP/vault/wiki/concepts/cennik.md"
page "$PP" "Cennik" "stary"; cp "$PP" "$TMP/cennik.v0"
printf '{"session_id":"%s","tool_name":"Edit","tool_use_id":"toolu_pl","tool_input":{"file_path":%s},"cwd":%s}' "$SID" "$(json_str "$PP")" "$(json_str "$HP")" | CLAUDE_PROJECT_DIR="$HP" hg guard-write
page "$PP" "Cennik" "nowy"
E_PM="$(fxp made cennik wiki/concepts/cennik.md "$SID")"
out="$(thp undo "$E_PM" --by person)"
t '[ "$(says_of "$out")" = "$(fxp say U2 page=Cennik)" ] && has "$out" "Cofnięcie przywróci stronę „Cennik”"' "Polish: U2" "$out"
out="$(thp undo "$E_PM" --by person --yes)"
t 'cmp -s "$PP" "$TMP/cennik.v0" && [ "$(says_of "$out")" = "$(fxp say U5 page=Cennik)" ]' "Polish: U5 and the page restored" "$out"
out="$(thp forget wiki/concepts/cennik.md --by person)"
t '[ "$(says_of "$out")" = "$(fxp say U12 page=Cennik)" ]' "Polish: U12" "$out"
out="$(thp undo e00000000 --by person)"
t '[ "$(says_of "$out")" = "$(fxp say U10 name=e00000000)" ]' "Polish: U10" "$out"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

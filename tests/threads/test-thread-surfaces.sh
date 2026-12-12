#!/usr/bin/env bash
# test-thread-surfaces.sh - where threads show: the threads key of today-data (thread_surface.summary), the Threads
# section and the waits line of DASHBOARD.md, the thread rule in the session rules of both modes and the size of
# the session start, the hg:thread skill, the changes to hg:today and hg:dayend, and the four CLAUDE.md templates.
# Fixtures are written with thread_base and by hand, never with another package's commands. Self-contained, no
# network, no model. Exit nonzero on failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TOOLS="$PLUGIN/tools"
WORDS="$REPO_ROOT/tests/solo/words.py"
TMP="$(temp_dir hg-thread-surfaces)"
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
in_dir() { local d="$1"; shift; (cd "$d" && CLAUDE_PROJECT_DIR="$d" hg "$@" </dev/null); }
words_ok() {  # words_ok <file> <label> [allowed patterns]: 0 hits of the word list
  local out; out="$($PY "$WORDS" "$1" ${3:+"$3"})"
  [ $? -eq 0 ] && ok "no forbidden word: $2" || bad "no forbidden word: $2" "$out"
}
mkdir -p "$TMP/record"

# --- fixtures: cards and logs through thread_base, session records by hand -----------------------------------
cat > "$TMP/fx.py" <<'PY'
import json, os, sys
from pathlib import Path
sys.path.insert(0, os.environ["FX_TOOLS"])
import kit_registry as kr
import thread_base as tb

def thread(home, tid, title, stage, day, *subs, aliases=()):
    conf = kr.load_conf(home)
    os.environ["KIT_TODAY"] = day
    card = tb.new_card(title, tb.is_polish(conf))
    card.update(id=tid, stage=stage, aliases=list(aliases))
    for text in subs:
        card["subs"].append({"id": tb.sub_id(card, text), "done": False, "text": text})
    tb.save_card(home, conf, card)
    tb.append_event(home, conf, tid, "create", tb.text(conf)["C1"], actor="agent", after=title)

def session(home, sid, day, title, folder, files=2, kind="interactive", threads=(), dismissed=False):
    rec = {"v": 1, "id": sid, "folder": folder.lower(), "folder_shown": folder, "transcript": "", "started": day + "T09:00:00Z",
           "last": day + "T10:00:00Z", "ended": "", "kind": kind, "planned": False, "title": title,
           "files": {"f%d.md" % n: {"n": 1} for n in range(files)}, "threads": list(threads), "dismissed": False}
    base = Path(home) / ".gateway" / "sessions"
    base.mkdir(parents=True, exist_ok=True)
    (base / (sid + ".json")).write_text(json.dumps(rec), encoding="utf-8")
    if dismissed:
        (base / (sid + ".events.jsonl")).write_text(json.dumps({"e": "dismiss"}) + "\n", encoding="utf-8")

if __name__ == "__main__":
    what, home = sys.argv[1], Path(sys.argv[2])
    if what == "thread":
        thread(home, *sys.argv[3:])
    elif what == "many":  # many <home> <n>: n live threads with long titles and three other names each
        for n in range(int(sys.argv[3])):
            thread(home, "watek-%02d" % n, "Wątek numer %02d o bardzo długim tytule, który ciągnie się przez całą linię" % n,
                   "now", "2026-11-%02d" % (n + 1), aliases=("inna nazwa %02d" % n, "jeszcze inna nazwa", "trzecia nazwa"))
    elif what == "session":
        spec = json.loads(sys.argv[3])
        session(home, **spec)
PY
export FX_TOOLS="$TOOLS"
fx() { $PY "$TMP/fx.py" "$@"; }
tb_text() {  # tb_text <pl|en> <key>: one sentence of thread_base.TEXT
  $PY -c 'import sys; sys.stdout.reconfigure(encoding="utf-8"); sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.TEXT[sys.argv[2] == "pl"][sys.argv[3]])' "$TOOLS" "$1" "$2" | tr -d '\r'
}
tdq() {  # tdq <folder> '<python expression on d>': prints the value of the expression over today-data
  in_dir "$1" today-data | $PY -c 'import json,sys; sys.stdout.reconfigure(encoding="utf-8"); d=json.loads(sys.stdin.buffer.read().decode("utf-8")); v=eval(sys.argv[1]); print(v if isinstance(v,str) else json.dumps(v,ensure_ascii=False))' "$2" | tr -d '\r'
}

P="$TMP/notatki"; hg setup --personal --new --root "$P" --language pl >/dev/null
E="$TMP/notes"; hg setup --personal --new --root "$E" --language en >/dev/null
S="$TMP/dept"; hg setup --root "$S" --name Dept --language en >/dev/null
N="$TMP/pusty"; hg setup --personal --new --root "$N" --language pl >/dev/null
for d in "$P" "$E" "$S" "$N"; do t '[ -f "$d/.claude/hg.json" ]' "fixture folder ${d##*/}"; done

fx thread "$P" modul-voice-ai "Moduł Voice AI" now 2026-12-02 "Wybrać silnik mowy" "Porównać koszty"
fx thread "$P" cennik 'Cennik „nowy” [v2] (próba) <b> `x`' next 2026-12-03
fx thread "$P" stary-temat "Stary temat" done 2026-12-03
fx session "$P" '{"sid": "sesja-0001-aaaa", "day": "2026-12-02", "title": "Poprawki cennika", "folder": "C:/praca/projekt-sklep", "files": 2}'
fx session "$P" '{"sid": "sesja-0002-bbbb", "day": "2026-12-01", "title": "", "folder": "C:/praca/notatki", "files": 1}'
fx session "$P" '{"sid": "sesja-0003-cccc", "day": "2026-12-02", "title": "Z wątkiem", "folder": "C:/praca/x", "threads": ["cennik"]}'
fx session "$P" '{"sid": "sesja-0004-dddd", "day": "2026-12-02", "title": "Odrzucona", "folder": "C:/praca/x", "dismissed": true}'
fx session "$P" '{"sid": "sesja-0005-eeee", "day": "2026-12-02", "title": "Bez osoby", "folder": "C:/praca/x", "kind": "sdk"}'
fx session "$P" '{"sid": "sesja-0006-ffff", "day": "2026-11-01", "title": "Dawno", "folder": "C:/praca/x"}'
fx session "$P" '{"sid": "sesja-0007-gggg", "day": "2026-12-02", "title": "Nic nie zmieniła", "folder": "C:/praca/x", "files": 0}'
fx thread "$E" acme-notes-launch "Acme Notes launch" waiting 2026-12-01 "Write the price page"
fx thread "$S" zofia-onboarding "Zofia onboarding" later 2026-11-30
fx session "$S" '{"sid": "session-0001-aaaa", "day": "2026-12-02", "title": "Price list fixes", "folder": "C:/work/sklep-test.pl", "files": 3}'

# --- 1. today-data: the threads key ---------------------------------------------------------------------------
pl_line1="Cennik 'nowy' v2 (próba) b x (następne). Ostatnio: 2026-12-03."
pl_line2="Moduł Voice AI (teraz). Dalej: Wybrać silnik mowy. Ostatnio: 2026-12-02."
t '[ "$(tdq "$P" "d[\"threads\"][\"open\"]")" = 2 ]' "pl: open counts the live threads only" "$(tdq "$P" 'd["threads"]')"
t '[ "$(tdq "$P" "[r[\"id\"] for r in d[\"threads\"][\"latest\"]]")" = "[\"cennik\", \"modul-voice-ai\"]" ]' "pl: latest is newest first and holds no closed thread" "$(tdq "$P" 'd["threads"]["latest"]')"
t '[ "$(tdq "$P" "d[\"threads\"][\"latest\"][0][\"line\"]")" = "$pl_line1" ]' "pl: the line of a thread with no next step (T1b)" "$(tdq "$P" 'd["threads"]["latest"][0]')"
t '[ "$(tdq "$P" "d[\"threads\"][\"latest\"][1][\"line\"]")" = "$pl_line2" ]' "pl: the line of a thread with a next step (T1a)" "$(tdq "$P" 'd["threads"]["latest"][1]')"
row="$(tdq "$P" 'd["threads"]["latest"][1]')"
check="$(tdq "$P" 'str(d["threads"]["latest"][1]=={"id":"modul-voice-ai","title":"Moduł Voice AI","stage":"now","stage_name":"teraz","date":"2026-12-02","next":"Wybrać silnik mowy","path":"vault/threads/modul-voice-ai.md","line":d["threads"]["latest"][1]["line"]})')"
[ "$check" = True ] && ok "pl: a latest row has exactly the keys of the spec" || bad "pl: a latest row has exactly the keys of the spec" "$row"
title="$(tdq "$P" 'd["threads"]["latest"][0]["title"]')"
t '[ "$title" = "Cennik '"'"'nowy'"'"' v2 (próba) b x" ]' "a title with quote marks and brackets is made safe" "$title"
r8="$(tb_text pl R8)"; r8="${r8/\{n\}/2}"
t '[ "$(tdq "$P" "d[\"threads\"][\"no_thread_count\"]")" = 2 ]' "pl: two sessions wait for a thread (with a thread, dismissed, sdk, old and no files are not counted)" "$(tdq "$P" 'd["threads"]["no_thread"]')"
t '[ "$(tdq "$P" "d[\"threads\"][\"no_thread_line\"]")" = "$r8" ]' "pl: the no-thread line is R8" "$(tdq "$P" 'd["threads"]["no_thread_line"]')"
t '[ "$(tdq "$P" "d[\"threads\"][\"no_thread\"][0][\"line\"]")" = "2026-12-02: Poprawki cennika, folder projekt-sklep, zmienione pliki: 2." ]' "pl: a queue row line is R9 with the last part of the folder" "$(tdq "$P" 'd["threads"]["no_thread"]')"
t '[ "$(tdq "$P" "d[\"threads\"][\"no_thread\"][1][\"line\"]")" = "2026-12-01: bez tytułu, folder notatki, zmienione pliki: 1." ]' "pl: an untitled session reads as untitled" "$(tdq "$P" 'd["threads"]["no_thread"]')"
nt="$(tdq "$P" 'd["threads"]["no_thread"][0]')"
printf '%s' "$nt" | jtrue 'sorted(d)==["date","files","folder","line","session","title"] and d["session"]=="sesja-0001-aaaa" and d["files"]==2' \
  && ok "pl: a queue row has the keys of the spec" || bad "pl: a queue row has the keys of the spec" "$nt"
td="$(in_dir "$P" today-data)"
case "$td" in *usage*|*input_tokens*|*cost*|*" days ago"*|*"dni temu"*) bad "today-data holds no token, cost or relative time" "$td";; *) ok "today-data holds no token, cost or relative time";; esac
t '[ "$td" = "$(in_dir "$P" today-data)" ]' "today-data is the same on a second run"

en_line="Acme Notes launch (waiting). Next: Write the price page. Last: 2026-12-01."
t '[ "$(tdq "$E" "d[\"threads\"][\"latest\"][0][\"line\"]")" = "$en_line" ]' "en: the line of a thread (T1a)" "$(tdq "$E" 'd["threads"]')"
t '[ "$(tdq "$E" "[d[\"threads\"][k] for k in (\"open\",\"no_thread_count\",\"no_thread_line\",\"no_thread\")]")" = "[1, 0, \"\", []]" ]' "en: no session waits, the line is empty" "$(tdq "$E" 'd["threads"]')"
t '[ "$(tdq "$S" "d[\"threads\"][\"latest\"][0][\"line\"]")" = "Zofia onboarding (later). Last: 2026-11-30." ]' "shared: today-data has threads too" "$(tdq "$S" 'd.get("threads")')"
r8en="$(tb_text en R8)"; r8en="${r8en/\{n\}/1}"
t '[ "$(tdq "$S" "d[\"threads\"][\"no_thread_line\"]")" = "$r8en" ]' "shared: the no-thread line in English (R8)" "$(tdq "$S" 'd["threads"]')"
t '[ "$(tdq "$S" "d[\"threads\"][\"no_thread\"][0][\"line\"]")" = "2026-12-02: Price list fixes, folder sklep-test.pl, files changed: 3." ]' "shared: a queue row in English (R9)" "$(tdq "$S" 'd["threads"]')"

empty="$($PY -c 'import json,sys; sys.path.insert(0, sys.argv[1]); import thread_surface, today_data; assert thread_surface.THREADS_EMPTY == today_data.THREADS_EMPTY; print(json.dumps(thread_surface.THREADS_EMPTY))' "$TOOLS" | tr -d '\r')"
t '[ "$empty" = "{\"open\": 0, \"latest\": [], \"no_thread_count\": 0, \"no_thread_line\": \"\", \"no_thread\": []}" ]' "THREADS_EMPTY is the shape of the spec, the same in both modules" "$empty"
t '[ "$(tdq "$N" "json.dumps(d[\"threads\"])")" = "$empty" ]' "a folder with no thread gets the empty shape" "$(tdq "$N" 'd.get("threads")')"
keys="$($PY - "$TOOLS" "$N" <<'PY' 2>&1
import os, sys
sys.path.insert(0, sys.argv[1]); os.environ["CLAUDE_PROJECT_DIR"] = sys.argv[2]
import kit_registry as kr, today_data
root = kr.kit_root()
print(sorted(set(today_data.collect(root)) - set(today_data.collect(root, skip=("threads",)))))
PY
)"
t '[ "$(printf "%s" "$keys" | tr -d "\r")" = "['"'"'threads'"'"']" ]' "the only new key of today-data is threads" "$keys"
broken="$($PY - "$TOOLS" "$P" <<'PY' 2>&1
import os, sys
sys.path.insert(0, sys.argv[1]); os.environ["CLAUDE_PROJECT_DIR"] = sys.argv[2]
import datetime, kit_registry as kr, thread_surface, today_data
def boom(*a, **k):
    raise RuntimeError("broken")
thread_surface.summary = boom
root = kr.kit_root()
got = today_data.threads_section(today_data.Context(root, kr.load_conf(root), datetime.date(2026, 12, 3)))
got["latest"].append("x")
print(today_data.THREADS_EMPTY["latest"] == [] and got["open"] == 0)
PY
)"
t '[ "$(printf "%s" "$broken" | tr -d "\r")" = True ]' "a failing summary gives a fresh copy of the empty section" "$broken"

# A broken session record costs only the queue: the live threads stay.
B="$TMP/zepsuty"; hg setup --personal --new --root "$B" --language pl >/dev/null
fx thread "$B" modul-voice-ai "Moduł Voice AI" now 2026-12-02
fx thread "$B" cennik "Cennik" next 2026-12-03
$PY - "$B" <<'PY'
import json, sys
from pathlib import Path
base = Path(sys.argv[1]) / ".gateway" / "sessions"
base.mkdir(parents=True, exist_ok=True)
rec = {"v": 1, "id": "sesja-zla-0001", "folder": "c:/x", "folder_shown": "C:/x", "started": "2026-12-02T09:00:00Z",
       "last": "2026-12-02T10:00:00Z", "kind": "interactive", "planned": False, "title": "Zła", "files": 5,
       "threads": [], "dismissed": False}
(base / "sesja-zla-0001.json").write_text(json.dumps(rec), encoding="utf-8")
PY
t '[ "$(tdq "$B" "[d[\"threads\"][\"open\"], [r[\"id\"] for r in d[\"threads\"][\"latest\"]], d[\"threads\"][\"no_thread_count\"]]")" = "[2, [\"cennik\", \"modul-voice-ai\"], 0]" ]'   "a session record with files as a number empties only the queue, never the live threads" "$(tdq "$B" 'd["threads"]')"
in_dir "$B" dashboard
grep -qxF -- "- [Moduł Voice AI](vault/threads/modul-voice-ai.md) (teraz). Ostatnio: 2026-12-02." "$B/DASHBOARD.md"   && ok "a broken session record leaves the Threads section of DASHBOARD.md" || bad "a broken session record leaves the Threads section of DASHBOARD.md" "$(cat "$B/DASHBOARD.md")"

# The day of a log time is the folder's day, not the UTC day.
tz="$($PY - "$TOOLS" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import thread_surface as ts
try:
    from zoneinfo import ZoneInfo
    ZoneInfo("Europe/Warsaw")
    zone = True
except Exception:
    zone = False
late = "2026-12-02T23:30:00Z"
print(ts.local_date(late, "UTC") == "2026-12-02" and ts.local_date("2026-12-02", "Europe/Warsaw") == "2026-12-02"
      and ts.local_date("nonsense time", "Europe/Warsaw") == "nonsense t"
      and ts.local_date(late, "Europe/Warsaw") == ("2026-12-03" if zone else "2026-12-02"))
PY
)"
t '[ "$(printf "%s" "$tz" | tr -d "\r")" = True ]' "a thread's date is the day in the folder's zone (23:30Z is the next day in Warsaw)" "$tz"

# --- 2. nothing is written while threads are shown --------------------------------------------------------------
before="$(cat "$P"/vault/threads/log/*.jsonl | wc -l | tr -d ' ')"
sed -i.bak 's/^stage: next$/stage: later/' "$P/vault/threads/cennik.md" && rm -f "$P/vault/threads/cennik.md.bak"
in_dir "$P" today-data >/dev/null; in_dir "$P" dashboard
after="$(cat "$P"/vault/threads/log/*.jsonl | wc -l | tr -d ' ')"
t '[ "$before" = "$after" ] && grep -q "^stage: next$" "$P/.gateway/threads/shadow/cennik.md"' "today-data and the dashboard read a hand-edited card and write no log line" "before=$before after=$after"
sed -i.bak 's/^stage: later$/stage: next/' "$P/vault/threads/cennik.md" && rm -f "$P/vault/threads/cennik.md.bak"

# --- 3. DASHBOARD.md ------------------------------------------------------------------------------------------------
in_dir "$P" dashboard
D="$P/DASHBOARD.md"
grep -qxF "## Wątki" "$D" && ok "pl: the Threads section" || bad "pl: the Threads section" "$(cat "$D")"
grep -qxF -- "- [Cennik 'nowy' v2 \\(próba\\) b x](vault/threads/cennik.md) (następne). Ostatnio: 2026-12-03." "$D" \
  && ok "pl: a thread line with no next step, the title escaped as the words of one link" || bad "pl: a thread line with no next step, the title escaped as the words of one link" "$(cat "$D")"
grep -qxF -- "- [Moduł Voice AI](vault/threads/modul-voice-ai.md) (teraz). Dalej: Wybrać silnik mowy. Ostatnio: 2026-12-02." "$D" \
  && ok "pl: a thread line with a next step" || bad "pl: a thread line with a next step" "$(cat "$D")"
grep -qxF -- "- Sesje bez wątku: 2" "$D" && ok "pl: the waits line counts sessions with no thread" || bad "pl: the waits line counts sessions with no thread" "$(cat "$D")"
order="$(grep -n '^## ' "$D" | cut -d: -f2- | tr '\n' '|')"
t '[ "$order" = "## Czeka na Ciebie|## Wątki|## Zapisane ostatnio|## Projekty|" ]' "pl: the Threads section comes right after what waits" "$order"
waits_last="$(sed -n '/^## Czeka na Ciebie$/,/^## Wątki$/p' "$D" | grep '^- ' | tail -n 1)"
t '[ "$waits_last" = "- Sesje bez wątku: 2" ]' "pl: the waits line is the last of what waits" "$(cat "$D")"
cp "$D" "$TMP/dash-1.md"
m1="$($PY -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$D")"
in_dir "$P" dashboard
m2="$($PY -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$D")"
t 'cmp -s "$D" "$TMP/dash-1.md" && [ "$m1" = "$m2" ]' "DASHBOARD.md is not rewritten on a second refresh" "$m1 $m2"
in_dir "$E" dashboard
grep -qxF "## Threads" "$E/DASHBOARD.md" && grep -qxF -- "- [Acme Notes launch](vault/threads/acme-notes-launch.md) (waiting). Next: Write the price page. Last: 2026-12-01." "$E/DASHBOARD.md" \
  && ok "en: the Threads section and its line" || bad "en: the Threads section and its line" "$(cat "$E/DASHBOARD.md")"
grep -q 'Sessions with no thread' "$E/DASHBOARD.md" && bad "en: no waits line with no session waiting" "$(cat "$E/DASHBOARD.md")" || ok "en: no waits line with no session waiting"
in_dir "$S" dashboard
order="$(grep -n '^## ' "$S/DASHBOARD.md" | cut -d: -f2- | tr '\n' '|')"
t '[ "$order" = "## What waits for you|## Threads|## Gates|## Projects|## Activity|" ]' "shared: the Threads section right after what waits" "$order"
grep -qxF -- "- [Zofia onboarding](vault/threads/zofia-onboarding.md) (later). Last: 2026-11-30." "$S/DASHBOARD.md" && grep -qxF -- "- Sessions with no thread: 1" "$S/DASHBOARD.md" \
  && ok "shared: the thread line and the waits line" || bad "shared: the thread line and the waits line" "$(cat "$S/DASHBOARD.md")"
grep -qxF "Nothing right now." "$S/DASHBOARD.md" && bad "shared: the waits line replaces 'Nothing right now.'" "$(cat "$S/DASHBOARD.md")" || ok "shared: the waits line replaces 'Nothing right now.'"
# A folder with no thread: no section, no waits line, and the text is what the dashboard wrote before threads.
in_dir "$N" dashboard
grep -qE 'Wątki|Sesje bez wątku|Threads' "$N/DASHBOARD.md" && bad "no thread: no Threads section and no waits line" "$(cat "$N/DASHBOARD.md")" || ok "no thread: no Threads section and no waits line"
same="$($PY - "$TOOLS" "$N" "$S" <<'PY' 2>&1
import os, sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, dashboard, solo, today_data
for folder in sys.argv[2:]:
    os.environ["CLAUDE_PROJECT_DIR"] = folder
    root = kr.kit_root().resolve(); conf = kr.load_conf(root)
    skip = () if solo.is_personal(root) else ("kept",)
    data = today_data.collect(root, skip=skip)
    data["threads"] = dict(today_data.THREADS_EMPTY)
    old = dict(data); old.pop("threads")
    print(dashboard.render(root, conf, data) == dashboard.render(root, conf, old))
PY
)"
t '[ "$(printf "%s" "$same" | tr -d "\r" | tr "\n" " ")" = "True True" ]' "with no thread the dashboard is byte for byte what it was, in both modes" "$same"
# The same claim against the dashboard.py of the last commit (read with git show, nothing changed), when there is one.
NS="$TMP/dzial-pusty"; hg setup --root "$NS" --name Empty --language en >/dev/null
if git -C "$REPO_ROOT" show HEAD:plugins/hg/tools/dashboard.py > "$TMP/dashboard_head.py" 2>/dev/null; then
  head_same="$($PY - "$TOOLS" "$TMP/dashboard_head.py" "$N" "$NS" <<'PY' 2>&1
import importlib.util, os, sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, dashboard, solo, today_data
spec = importlib.util.spec_from_file_location("dashboard_head", sys.argv[2])
head = importlib.util.module_from_spec(spec); spec.loader.exec_module(head)
for folder in sys.argv[3:]:
    os.environ["CLAUDE_PROJECT_DIR"] = folder
    root = kr.kit_root().resolve(); conf = kr.load_conf(root)
    data = today_data.collect(root, skip=() if solo.is_personal(root) else ("kept",))
    old = dict(data); old.pop("threads", None)
    print(dashboard.render(root, conf, data) == head.render(root, conf, old))
PY
)"
  t '[ "$(printf "%s" "$head_same" | tr -d "\r" | tr "\n" " ")" = "True True" ]' "with no thread the dashboard equals the last commit's render, in both modes" "$head_same"
else
  echo "n/a  - no committed dashboard.py to compare with"
fi
t 'grep -qF "skip=(\"kept\",) if shared else ()" "$TOOLS/dashboard.py"' "refresh still skips only kept, and only in a shared folder"

# --- 4. the session rules ---------------------------------------------------------------------------------------
$PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; open(sys.argv[2], "w", encoding="utf-8").write(tb.THREAD_RULE)' "$TOOLS" "$TMP/rule.txt"
count_rule() {  # count_rule <file>: how many times THREAD_RULE stands in it, and its length in characters
  $PY -c 'import sys; rule=open(sys.argv[1],encoding="utf-8").read(); out=open(sys.argv[2],encoding="utf-8").read().replace("\r\n","\n"); print(out.count(rule), len(out))' "$TMP/rule.txt" "$1" | tr -d '\r'
}
for d in "$P" "$S"; do
  in_dir "$d" session-start > "$TMP/ss.txt"
  set -- $(count_rule "$TMP/ss.txt"); n_rule="$1"
  t '[ "$n_rule" = 1 ]' "session-start holds THREAD_RULE once: ${d##*/}" "$(cat "$TMP/ss.txt")"
done
rule_after_routing="$($PY - "$TOOLS" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import session_start as ss, thread_base as tb
ok = True
for block in (ss.CORE, ss.PERSONAL):
    lines = block.replace("{{", "{").replace("}}", "}").split("\n")
    at = [n for n, line in enumerate(lines) if line == tb.THREAD_RULE]
    ok = ok and len(at) == 1 and "any language" in lines[at[0] - 1]
print(ok)
PY
)"
t '[ "$(printf "%s" "$rule_after_routing" | tr -d "\r")" = True ]' "THREAD_RULE is one bullet right after the routing bullet of CORE and of PERSONAL" "$rule_after_routing"
M="$TMP/wiele"; hg setup --personal --new --root "$M" --language pl >/dev/null
fx many "$M" 25
payload="{\"session_id\": \"sesja-start-0001\", \"transcript_path\": \"\", \"cwd\": $(json_str "$M"), \"hook_event_name\": \"SessionStart\", \"source\": \"startup\"}"
# With the record module out of the way: the rules alone.
(cd "$M" && printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$M" $PY -c 'import runpy, sys; sys.modules["record"] = None; sys.argv = [sys.argv[1]]; runpy.run_path(sys.argv[0], run_name="__main__")' "$TOOLS/session_start.py") > "$TMP/ss-norecord.txt"
set -- $(count_rule "$TMP/ss-norecord.txt"); n_rule="$1"; n_chars="$2"
t '[ "$n_rule" = 1 ] && [ "$n_chars" -lt 10000 ]' "without the session record: the rule once and under 10,000 characters" "count=$n_rule chars=$n_chars"
(cd "$M" && printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$M" hg session-start) > "$TMP/ss-25.txt"
set -- $(count_rule "$TMP/ss-25.txt"); n_rule="$1"; n_chars="$2"
t '[ "$n_rule" = 1 ] && [ "$n_chars" -lt 10000 ]' "with 25 threads: the rule once and under 10,000 characters" "count=$n_rule chars=$n_chars"
if [ -f "$TOOLS/record.py" ]; then
  head_line="$($PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.LIST_HEAD)' "$TOOLS" | tr -d '\r')"
  grep -qF -- "$head_line" "$TMP/ss-25.txt" && grep -q '^- watek-24: ' "$TMP/ss-25.txt" \
    && ok "with 25 threads the list is there, newest first" || bad "with 25 threads the list is there, newest first" "$(tail -n 5 "$TMP/ss-25.txt")"
else
  echo "n/a  - the list of threads at session start needs record.py (another work package)"
fi
MS="$TMP/wiele-dzial"; hg setup --root "$MS" --name Many --language en >/dev/null
fx many "$MS" 25
payload_s="{\"session_id\": \"session-start-0002\", \"transcript_path\": \"\", \"cwd\": $(json_str "$MS"), \"hook_event_name\": \"SessionStart\", \"source\": \"startup\"}"
(cd "$MS" && printf '%s' "$payload_s" | CLAUDE_PROJECT_DIR="$MS" hg session-start) > "$TMP/ss-25s.txt"
set -- $(count_rule "$TMP/ss-25s.txt"); n_rule="$1"; n_chars="$2"
t '[ "$n_rule" = 1 ] && [ "$n_chars" -lt 10000 ]' "shared, with 25 threads: the rule once and under 10,000 characters" "count=$n_rule chars=$n_chars"
for d in "$P" "$S"; do
  (cd "$d" && CLAUDE_PROJECT_DIR="$d" CLAUDE_CODE_ENTRYPOINT=sdk-cli hg session-start </dev/null) > "$TMP/ss-sdk.txt"
  set -- $(count_rule "$TMP/ss-sdk.txt"); n_rule="$1"
  t '[ "$n_rule" = 0 ] && grep -q "Forbidden write paths" "$TMP/ss-sdk.txt"' "a run with no person to answer gets the rules without THREAD_RULE: ${d##*/}" "$(cat "$TMP/ss-sdk.txt")"
done
in_dir "$P" session-start > "$TMP/ss-pl.txt"; words_ok "$TMP/ss-pl.txt" "pl: session-start with the thread rule" '\bgit\b'

# --- 5. words and dashes ------------------------------------------------------------------------------------------
for d in "$P" "$E"; do
  in_dir "$d" today-data | $PY -c 'import json,sys; d=json.loads(sys.stdin.read())["threads"]; print("\n".join([r["line"] for r in d["latest"]] + [d["no_thread_line"]] + [r["line"] for r in d["no_thread"]]))' > "$TMP/lines.txt"
  words_ok "$TMP/lines.txt" "every line of the threads key: ${d##*/}"
  words_ok "$d/DASHBOARD.md" "DASHBOARD.md with threads: ${d##*/}"
done
hits=""
while IFS= read -r f; do r="$($PY "$WORDS" "$f")" || hits="$hits
${f#"$PLUGIN"/}: $r"; done < <(find "$PLUGIN/templates/personal" -type f)
t '[ -z "$hits" ]' "every file of templates/personal holds no forbidden word" "$hits"
dash_files=("$TOOLS/thread_surface.py" "$TOOLS/dashboard.py" "$TOOLS/today_data.py" "$TOOLS/session_start.py" "$PLUGIN/skills/thread/SKILL.md" \
  "$PLUGIN/skills/today/SKILL.md" "$PLUGIN/skills/dayend/SKILL.md" "$PLUGIN/templates/personal/CLAUDE.md" "$PLUGIN/templates/workspace/CLAUDE.md" \
  "$PLUGIN/templates/personal/vault/CLAUDE.md" "$PLUGIN/templates/workspace/vault/CLAUDE.md" "$P/DASHBOARD.md" "$E/DASHBOARD.md" "$S/DASHBOARD.md" \
  "$TMP/ss-pl.txt" "$REPO_ROOT/tests/threads/test-thread-surfaces.sh")
out="$(grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "${dash_files[@]}")"
t '[ -z "$out" ]' "no em dash and no en dash in what a person reads" "$out"

# --- 6. the hg:thread skill ------------------------------------------------------------------------------------------
SK="$PLUGIN/skills/thread/SKILL.md"
grep -q '^name: thread$' "$SK" && ! grep -q '^disable-model-invocation' "$SK" && ok "the model can start hg:thread" || bad "the model can start hg:thread"
desc="$(grep '^description:' "$SK")"
for needle in wątek 'na czym stanęliśmy' 'wróć do' 'wznów' thread 'where did we stop' resume cofnij undo 'przypisz sesje' 'sort my sessions' 'nie zapisuj tego folderu' 'do not record this folder'; do
  has "$desc" "$needle" && ok "the description names: $needle" || bad "the description names: $needle" "$desc"
done
subs="$(grep -o 'hg-tool thread [a-z-]*' "$SK" | awk '{print $3}' | sort -u | tr '\n' ' ')"
known=" new find log attach state stage sub rename alias set merge list show brief start sessions scope undo depends forget "
for s in $subs; do case "$known" in *" $s "*) ;; *) bad "the skill names only subcommands of the CLI" "unknown: $s";; esac; done
ok "the skill names only subcommands of the CLI: $subs"
for s in find new log attach state stage sub rename alias set merge list show start sessions scope undo forget; do
  case " $subs" in *" $s "*) ok "the skill uses: thread $s";; *) bad "the skill uses: thread $s" "$subs";; esac
done
scopes="$(grep -o 'hg-tool thread scope [a-z]*' "$SK" | awk '{print $4}' | sort -u | tr '\n' ' ')"
for s in $scopes; do case " show home linked link unlink all exclude include never " in *" $s "*) ;; *) bad "scope words are the CLI's" "unknown: $s";; esac; done
for s in exclude link all linked never home; do case " $scopes" in *" $s "*) ok "the skill runs: scope $s";; *) bad "the skill runs: scope $s" "$scopes";; esac; done
for s in $(grep -o 'hg-tool thread sub [a-z]*' "$SK" | awk '{print $4}' | sort -u); do
  case " add done reopen remove " in *" $s "*) ok "sub $s is a CLI word";; *) bad "sub $s is a CLI word";; esac
done
others="$(grep -o 'hg-tool [a-z-]*' "$SK" | awk '{print $2}' | sort -u | tr '\n' ' ')"
t '[ "$others" = "index mode thread " ]' "the skill runs no other hg-tool command than thread, index and mode" "$others"
for needle in 'In a run where no person can answer' 'do nothing' 'Add `--wide` only when the person named the' \
  'scope exclude . --by person' '`--exclude-none`' '`--never-none`' 'with `*` at its end' 'copies or worktrees' \
  'note<TAB>unlogged_page<TAB><page>' 'note<TAB>no_link' 'through `hg:keep`' '--made <page> --session <sid> --by person' \
  'sessions --dismiss <sid> --by person' 'attach <thread> --session <sid> --by person' 'run the same command with `--yes`' '`--force`' \
  'next<TAB>index' 'run `hg-tool index`' 'refused<TAB>busy' 'refused<TAB>no_home' 'refused<TAB>setup' "write a \`'\` inside it as \`'\\''\`" \
  'alone in its Bash call' "only on the person's own word in this session" 'Run none of them' 'claude --resume <session>' '`command` line' '`link` line' \
  'Never edit a card or a log' 'plain words' 'verdict<TAB>maybe' 'the first `candidate` line is the thread' "thread new '<title>' --session <sid> --by person" 'with AskUserQuestion at once' 'thread alias <thread> add' 'thread forget <page> --by person'; do
  grep -qF -- "$needle" "$SK" && ok "hg:thread says: $needle" || bad "hg:thread says: $needle"
done
grep -qF -- "--folder '<its folder>'" "$SK" && bad "the queue step does not pass the row's folder name to find" "$(grep -n -- '--folder' "$SK")"   || ok "the queue step does not pass the row's folder name to find"
grep -qF -- "hg-tool thread find '<its title>' --session <its id>" "$SK" && ok "the queue step finds by the session, so the tool matches its real folder"   || bad "the queue step finds by the session, so the tool matches its real folder"
grep -qF 'refused<TAB>person' "$SK" && grep -qF 'run the same' "$SK" && ok "hg:thread says what to do after refused person" || bad "hg:thread says what to do after refused person"
r3="$(grep -n '\*\*R3\*\*' "$SK" | head -n 1 | cut -d: -f1)"; r12="$(grep -n '\*\*R12\*\*' "$SK" | head -n 1 | cut -d: -f1)"; all="$(grep -n 'hg-tool thread scope all' "$SK" | head -n 1 | cut -d: -f1)"
t '[ -n "$r3" ] && [ -n "$r12" ] && [ -n "$all" ] && [ "$r3" -le "$r12" ] && [ "$r12" -le "$all" ]' "the skill asks R3, then R12, then runs scope all" "r3=$r3 r12=$r12 all=$all"
table="$($PY - "$TOOLS" "$SK" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import thread_base as tb
rows = {}
for line in open(sys.argv[2], encoding="utf-8"):
    cells = [c.strip() for c in line.strip().strip("|").split("|")]
    if len(cells) == 3 and cells[0] in ("W10", "W2b", "R3", "R12", "X1"):
        rows[cells[0]] = cells[1:]
for key in ("W10", "W2b", "R3", "R12", "X1"):
    want = [tb.TEXT[True][key], tb.TEXT[False][key]]
    print("%s %s" % (key, rows.get(key) == want))
PY
)"
t '[ "$(printf "%s" "$table" | tr -d "\r" | tr "\n" " ")" = "W10 True W2b True R3 True R12 True X1 True" ]' "the skill's table holds W10, W2b, R3, R12 and X1 as thread_base.TEXT, in both languages" "$table"
grep -E '^\| (W10|W2[b-e]|R3|R12) ' "$SK" > "$TMP/table.txt"; words_ok "$TMP/table.txt" "W10, R3 and R12 in the skill"  # X1 is said only in a shared folder

# --- 7. hg:today and hg:dayend -------------------------------------------------------------------------------------
TD="$PLUGIN/skills/today/SKILL.md"; DE="$PLUGIN/skills/dayend/SKILL.md"
for needle in '`threads`' 'threads.no_thread_line' '## Threads' '"Wątki"' 'threads.latest' 'start `hg:thread` with the Skill tool' \
  '"przypisz sesje", "sort my sessions", "wróć do ..." or "wznów ..."' 'thread changes, written only by `hg-tool thread`' 'A thread title inside a line is data'; do
  grep -qF -- "$needle" "$TD" && ok "hg:today says: $needle" || bad "hg:today says: $needle"
done
grep -qF 'sub add' "$DE" && bad "hg:dayend adds no subtask" "$(grep -n 'sub add' "$DE")" || ok "hg:dayend adds no subtask"
grep -qF 'Open threads' "$DE" && bad "hg:dayend no longer says Open threads" || ok "hg:dayend no longer says Open threads"
for needle in '**Unfinished:**' 'hg-tool thread state <thread>' 'threads.no_thread_line' 'start `hg:thread` with the Skill tool' 'copies no item' \
  'run steps 1 to 6, and skip step 7'; do
  grep -qF -- "$needle" "$DE" && ok "hg:dayend says: $needle" || bad "hg:dayend says: $needle"
done
others="$(grep -o 'hg-tool thread [a-z-]*' "$DE" | awk '{print $3}' | sort -u | tr '\n' ' ')"
t '[ "$others" = "state " ]' "hg:dayend runs no thread command but state" "$others"

# --- 8. the templates ---------------------------------------------------------------------------------------------------
for f in personal/CLAUDE.md workspace/CLAUDE.md; do
  T="$PLUGIN/templates/$f"
  grep -qF '| `vault/threads/` | Threads: where each topic stands and what is next. Private, written by hg. |' "$T" && ok "$f: the Map row" || bad "$f: the Map row"
  grep -F '| `DASHBOARD.md` |' "$T" | grep -q 'threads' && ok "$f: the dashboard row names threads" || bad "$f: the dashboard row names threads"
  grep -F '`/hg:thread`' "$T" | grep -F '"wątek"' | grep -F '"na czym stanęliśmy"' | grep -F '"wróć do ..."' | grep -F '"thread"' | grep -qF '"where did we stop"' \
    && ok "$f: the row for /hg:thread" || bad "$f: the row for /hg:thread"
  grep -qF '`vault/threads/log/`' "$T" && grep -qF "A card in \`vault/threads/\` is the person's to edit, never Claude's." "$T" && ok "$f: the hand-edit rule" || bad "$f: the hand-edit rule"
done
for f in personal/vault/CLAUDE.md workspace/vault/CLAUDE.md; do
  T="$PLUGIN/templates/$f"
  grep -qE '^  threads/ ' "$T" && grep -qxF -- '- No page names a thread card.' "$T" && grep -qxF -- "- \`threads/\` is written only by hg's tools and by the person." "$T" \
    && ok "$f: layout and boundaries" || bad "$f: layout and boundaries"
done
cmp -s "$P/vault/CLAUDE.md" "$PLUGIN/templates/personal/vault/CLAUDE.md" && ok "setup copies the personal vault/CLAUDE.md as it is" || bad "setup copies the personal vault/CLAUDE.md as it is"

echo "thread-surfaces: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

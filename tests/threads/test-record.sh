#!/usr/bin/env bash
# test-record.sh - the session record: the hooks in an hg folder (start, a write through the guard, stop, end), the
# fold of the event file and the conversation files into one record (usage.py: deduped totals, offsets, a cut file,
# kind, title, files named by tool calls, subagent files), the bash gate outside an hg folder (record-gate.sh: which
# hook starts Python, the stop throttle, never and exclude first, lines that end in *), the scope commands and their
# refusals, the first-sight sentence and the list of threads a session start adds, the sessions command (the queue,
# dismiss, the sweep, the archive), and doctor's threads line. Self-contained, no network, no model. Exit nonzero on
# failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TOOLS="$PLUGIN/tools"
TMP="$(temp_dir hg-record)"
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_PROJECT_DIR OneDrive OneDriveCommercial OneDriveConsumer
# A suite is often run from inside a Claude Code session: nothing of that session may leak into it.
unset CLAUDE_CODE_SESSION_ID HG_SESSION_ID HG_HOME CLAUDE_ENV_FILE HG_BEAT_SECONDS HG_RECORD_ROOT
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
  printf '%s\n' "$out" | grep -q '^DONE$' || bad "the Python block ran to its end" "$(printf '%s\n' "$out" | tail -n 8)"
}
TEXT() {  # TEXT <pl|en> <key>: one sentence of thread_base.TEXT
  $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; sys.stdout.reconfigure(encoding="utf-8")
print(tb.TEXT[sys.argv[2] == "pl"][sys.argv[3]], end="")' "$TOOLS" "$1" "$2"
}
CONST() {  # CONST <name>: a constant of thread_base
  $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; sys.stdout.reconfigure(encoding="utf-8")
print(getattr(tb, sys.argv[2]), end="")' "$TOOLS" "$1"
}
pl() {  # pl <sid> <cwd> [transcript] [more JSON fields, starting with a comma]
  printf '{"session_id":%s,"cwd":%s,"transcript_path":%s,"hook_event_name":"x","source":"startup","model":"claude-test"%s}' \
    "$(json_str "$1")" "$(json_str "$2")" "$(json_str "${3:-}")" "${4:-}"
}
wpl() {  # wpl <sid> <cwd> <tool> <file> <tool use id> [more JSON fields]
  printf '{"session_id":%s,"cwd":%s,"tool_name":%s,"tool_use_id":%s,"tool_input":{"file_path":%s,"content":"x"}%s}' \
    "$(json_str "$1")" "$(json_str "$2")" "$(json_str "$3")" "$(json_str "$5")" "$(json_str "$4")" "${6:-}"
}
hook() {  # hook <folder> <hook command> <payload>: as Claude Code runs it, with another plugin data folder
  local d="$1" c="$2" p="$3"
  printf '%s' "$p" | (cd "$d" && CLAUDE_PROJECT_DIR="$d" CLAUDE_PLUGIN_DATA="$TMP/hookdata" hg "$c" 2>&1)
}
th() {  # th <folder> <thread args...>: a command as the Bash tool runs it (no plugin data variable)
  local d="$1"; shift
  (cd "$d" && env -u CLAUDE_PLUGIN_DATA CLAUDE_PROJECT_DIR="$d" bash "$HG_TOOL" thread "$@" 2>&1)
}
sess() { printf '%s/.gateway/sessions/%s' "$1" "$2"; }
jget() {  # jget <file> <python expression on d>
  $PY -c 'import json,sys; sys.stdout.reconfigure(encoding="utf-8"); d=json.load(open(sys.argv[1],encoding="utf-8")); print(eval(sys.argv[2]))' "$1" "$2" 2>&1
}
form0() { $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.folder_forms(sys.argv[2])[0])' "$TOOLS" "$1"; }
normf() { $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.norm_folder(sys.argv[2]))' "$TOOLS" "$1"; }
fsum() { if [ -f "$1" ]; then cksum < "$1"; else echo none; fi; }

H="$TMP/home"
hg setup --personal --new --root "$H" --language en >/dev/null
HP="$TMP/notatki"
hg setup --personal --new --root "$HP" --language pl >/dev/null
t '[ -f "$H/.claude/hg.json" ] && [ -f "$HP/.claude/hg.json" ]' "the fixture folders are hg folders"
CONV="$TMP/conv"; mkdir -p "$CONV"
SCOPE="$HG_RECORD_DATA/record-scope"
RULES="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg session-start </dev/null 2>&1)"
FS_EN="$(CONST FIRST_SIGHT | sed "s|%s|$(TEXT en R1)|")"
FS_PL="$(CONST FIRST_SIGHT | sed "s|%s|$(TEXT pl R1)|")"
OUT_HEAD="$(CONST OUTSIDE_HEAD)"
RULE="$(CONST THREAD_RULE)"

S1=aaaaaaaa-0000-4000-8000-000000000001
S2=aaaaaaaa-0000-4000-8000-000000000002
SAG=aaaaaaaa-0000-4000-8000-00000000000a
T1="$CONV/$S1.jsonl"

# A conversation file as Claude Code writes it: one response on several lines that repeat its usage, a cache write
# split by lifetime and one without the split, a title, two typed prompts, a tool result, a synthetic message, and
# a subagent file with an Edit call whose first line comes from the SDK.
$PY - "$T1" "$H" "$TMP" <<'PY'
import json, sys, os
T1, H, TMP = sys.argv[1:4]
def w(path, rows, tail=""):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        for r in rows:
            fh.write(json.dumps(r, separators=(",", ":")) + "\n")
        fh.write(tail)
u = lambda i, o, w5=0, w1=None, r=0: dict({"input_tokens": i, "output_tokens": o, "cache_read_input_tokens": r,
                                           "cache_creation_input_tokens": w5 + (w1 or 0)},
                                          **({"cache_creation": {"ephemeral_5m_input_tokens": w5,
                                                                 "ephemeral_1h_input_tokens": w1}} if w1 is not None else {}))
main = [
    {"type": "user", "timestamp": "2026-12-03T10:00:00.100Z", "uuid": "u-1", "entrypoint": "cli",
     "promptSource": "typed", "origin": {"kind": "human"}, "message": {"role": "user", "content": "SECRET-PROMPT-TEXT"}},
    {"type": "assistant", "timestamp": "2026-12-03T10:00:05.000Z", "message": {"id": "m1", "model": "claude-x",
     "usage": u(10, 5, 60, 40, 1000), "content": [{"type": "text", "text": "SECRET-ANSWER-TEXT"}]}},
    {"type": "assistant", "timestamp": "2026-12-03T10:00:06.000Z", "message": {"id": "m1", "model": "claude-x",
     "usage": u(10, 20, 60, 40, 1000), "content": [{"type": "tool_use", "id": "tu1", "name": "Write",
     "input": {"file_path": H + "/vault/wiki/page.md", "content": "SECRET-FILE-BODY"}}]}},
    {"type": "user", "timestamp": "2026-12-03T10:00:07.000Z", "uuid": "u-r", "message": {"role": "user",
     "content": [{"type": "tool_result", "tool_use_id": "tu1", "content": "ok"}]}},
    {"type": "assistant", "timestamp": "2026-12-03T10:01:00.000Z", "message": {"id": "m2", "model": "claude-y",
     "usage": u(1, 3, 7), "content": []}},
    {"type": "assistant", "timestamp": "2026-12-03T10:01:01.000Z", "message": {"id": "m9", "model": "<synthetic>",
     "usage": u(0, 0), "content": []}},
    {"type": "ai-title", "aiTitle": "Acme Notes \"pricing\" [draft]", "sessionId": os.path.basename(T1)[:-6]},
    {"type": "user", "timestamp": "2026-12-03T10:02:00.000Z", "uuid": "u-2", "promptSource": "typed",
     "message": {"role": "user", "content": "SECRET-PROMPT-TWO"}},
]
partial = json.dumps({"type": "assistant", "timestamp": "2026-12-03T10:03:00.000Z", "message": {"id": "m3",
                      "model": "claude-x", "usage": u(100, 100), "content": []}}, separators=(",", ":"))
w(T1, main, partial[:40])
sub = T1[:-6] + "/subagents/workflows/run-1/agent-a1.jsonl"
w(sub, [
    {"type": "user", "timestamp": "2026-12-03T10:00:10.000Z", "uuid": "s-u", "entrypoint": "sdk-cli",
     "promptSource": "sdk", "message": {"role": "user", "content": "SECRET-AGENT-PROMPT"}},
    {"type": "assistant", "timestamp": "2026-12-03T10:00:11.000Z", "message": {"id": "s1", "model": "claude-x",
     "usage": u(2, 50), "content": [{"type": "tool_use", "id": "tu2", "name": "Edit",
     "input": {"file_path": TMP + "/elsewhere/notes.txt", "old_string": "a", "new_string": "b"}}]}},
    {"type": "assistant", "timestamp": "2026-12-03T10:00:12.000Z", "message": {"id": "s1", "model": "claude-x",
     "usage": u(2, 60), "content": []}},
])
open(T1 + ".partial", "w", encoding="utf-8").write(partial[40:] + "\n")
PY
mkdir -p "$TMP/elsewhere"

# ===== 1. no scope file: the hooks of an hg folder, and nothing elsewhere ==========================================
O="$TMP/proj-acme"; mkdir -p "$O/sub"
out="$(hook "$O" session-start "$(pl "$S2" "$O")")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "no scope file: a session start outside an hg folder prints nothing" "rc=$rc $out"
t '[ ! -e "$SCOPE" ] && [ ! -d "$H/.gateway/sessions" ]' "no scope file: nothing is recorded and no hook makes the scope file"

out="$(hook "$H" session-start "$(pl "$S1" "$H" "$T1")")"; rc=$?
t '[ $rc -eq 0 ]' "session-start with a payload exits 0" "rc=$rc"
t '[ "${out#"$RULES"}" != "$out" ]' "session-start still prints the rules block first"
has "$out" "$FS_EN" && ok "the first session in a folder gets the first-sight sentence (English)" || bad "first sight in English" "$out"
t '! has "$out" "$(CONST LIST_HEAD)"' "no thread yet: no list of threads"
t '[ -f "$(sess "$H" "$S1").events.jsonl" ] && [ -f "$(sess "$H" "$S1").json" ] && [ -f "$H/.gateway/sessions/open/$S1" ]' \
  "the start makes the event file, the record and the open marker"
t '[ "$(jget "$(sess "$H" "$S1").events.jsonl" "d[\"e\"], d[\"attended\"], d[\"source\"], d[\"model\"]")" = "('"'"'start'"'"', True, '"'"'startup'"'"', '"'"'claude-test'"'"')" ]' \
  "the start line holds the event, attended, the source and the model" "$(cat "$(sess "$H" "$S1").events.jsonl")"
out2="$(hook "$H" session-start "$(pl "$S1" "$H" "$T1" ',"source":"resume"')")"
t '! has "$out2" "$FS_EN"' "the first-sight sentence comes once per folder"

out="$(hook "$H" guard-write "$(wpl "$S1" "$H" Write "$H/vault/wiki/page.md" tu1)")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "guard-write allows a page write, silently" "rc=$rc $out"
out="$(hook "$H" guard-write "$(wpl "$S1" "$H" Edit "$H/vault/wiki/other.md" tu3 ',"agent_id":"ag-1","agent_type":"wiki-librarian"')")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "guard-write allows a subagent's write, silently" "rc=$rc $out"
ev="$(cat "$(sess "$H" "$S1").events.jsonl")"
t 'has "$ev" "\"path\": \"vault/wiki/page.md\"" && has "$ev" "\"tool_use_id\": \"tu1\""' "a write lands in the session's event file" "$ev"
t 'has "$ev" "\"agent\": \"ag-1\"" && has "$ev" "vault/wiki/other.md"' "a subagent's write lands in its session, with the agent id" "$ev"
out="$(hook "$H" session-start "$(pl "$SAG" "$H" "$T1" ',"agent_id":"ag-2","agent_type":"Explore"')")"
t '[ ! -e "$(sess "$H" "$SAG").events.jsonl" ] && [ "$out" = "$RULES" ]' "an agent payload starts no session" "$out"
hook "$H" guard-write "$(wpl "$SAG" "$H" Write "$H/vault/wiki/x.md" tu9)" >/dev/null
t '[ ! -e "$(sess "$H" "$SAG").events.jsonl" ]' "a write of a session that never started makes no file"
out="$(hook "$H" stop "$(pl "$S1" "$H" "$T1")")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "stop prints nothing and exits 0" "rc=$rc $out"
out="$(hook "$H" stop "$(pl "$S1" "$H" "$T1" ',"agent_id":"ag-1"')")"
t '[ "$(grep -c "\"e\": \"stop\"" "$(sess "$H" "$S1").events.jsonl")" = 1 ]' "an agent's stop is not the session's stop"
out="$(hook "$H" journal '{"session_id":"'"$S1"'","reason":"prompt_input_exit","cwd":"'"$H"'"}')"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "the SessionEnd hook prints nothing and exits 0" "rc=$rc $out"
t '[ ! -e "$H/.gateway/sessions/open/$S1" ]' "an ended session has no open marker"
for c in session-start stop journal guard-write; do
  printf 'not json' | (cd "$H" && CLAUDE_PROJECT_DIR="$H" hg "$c" >/dev/null 2>&1); rc=$?
  t '[ $rc -eq 0 ]' "$c exits 0 on a payload that is not JSON"
done
t '[ ! -e "$SCOPE" ]' "no hook made the scope file"

# ===== 2. the record and the usage counters ==========================================================================
cat "$T1.partial" >> "$T1"   # the line that was still being written is now whole
out="$(cd "$TMP" && $PY - "$TOOLS" "$H" "$S1" "$T1" "$TMP" <<'PY' 2>&1
import json, os, sys
from pathlib import Path
TOOLS, H, S1, T1, TMP = sys.argv[1:6]
sys.path.insert(0, TOOLS)
import kit_registry as kr, thread_base as tb, record, usage
def check(cond, label, detail=""):
    print(("ok   - %s" if cond else "FAIL - %s") % label)
    if not cond and detail:
        print("       %s" % detail)
conf = kr.load_conf(H)
rec = json.load(open(tb.session_file(H, S1), encoding="utf-8"))
check(rec["ended"] == "2026-12-03T12:00:00Z" and rec["end_reason"] == "prompt_input_exit", "the end line sets ended and its reason", repr(rec["ended"]))
check(rec["started"] == "2026-12-03T12:00:00Z" and rec["source"] == "startup" and rec["model"] == "claude-test", "started, source and model come from the start line")
check(rec["folder"] == tb.norm_folder(H) and rec["folder_shown"] == H.replace("\\", "/"), "the folder of the session", rec["folder"])
check(rec["kind"] == "interactive", "kind interactive from the first user line of the main file, not the agent file", rec["kind"])
check(rec["title"] == "Acme Notes 'pricing' draft", "the title of the ai-title line, made safe", rec["title"])
check(rec["planned"] is False and rec["threads"] == [] and rec["dismissed"] is False, "planned, threads, dismissed")
# The partial line was not read at the start fold: m3 is not counted yet.
u = rec["usage"]
check(u["main"]["claude-x"] == {"input": 10, "cache_write_5m": 60, "cache_write_1h": 40, "cache_read": 1000, "output": 20, "messages": 1},
      "main totals deduped by message id, the last line wins, the 5m and 1h split", repr(u["main"].get("claude-x")))
check(u["main"]["claude-y"]["cache_write_5m"] == 7 and u["main"]["claude-y"]["cache_write_1h"] == 0, "a cache write without the split counts as 5 minutes")
check(u["agents"] == {"claude-x": {"input": 2, "cache_write_5m": 0, "cache_write_1h": 0, "cache_read": 0, "output": 60, "messages": 1}},
      "agent totals are kept apart and deduped", repr(u["agents"]))
check(u["messages"] == 3 and "<synthetic>" not in u["main"], "a synthetic model is skipped", repr(u))
check(rec["turns"] == 2, "two typed prompts are two turns; a tool result is not one", rec["turns"])
files = rec["files"]
check(set(files) == {"vault/wiki/page.md", "vault/wiki/other.md", (TMP + "/elsewhere/notes.txt").replace("\\", "/")},
      "files from the hook, the main file and the subagent file", repr(sorted(files)))
check(files["vault/wiki/page.md"]["n"] == 1 and sorted(files["vault/wiki/page.md"]["via"]) == ["hook", "transcript"],
      "a write seen by the hook and in the conversation file counts once", repr(files["vault/wiki/page.md"]))
check(files[(TMP + "/elsewhere/notes.txt").replace("\\", "/")]["via"] == ["transcript"], "an Edit in a subagent file counts")
raw = open(tb.session_file(H, S1, "usage"), encoding="utf-8").read() + open(tb.session_file(H, S1), encoding="utf-8").read()
check("SECRET" not in raw, "no message text, prompt or file body is stored")
ing = rec["ingest"]["files"]
check(set(ing) == {"main", "subagents/workflows/run-1/agent-a1.jsonl"}, "offsets per file", repr(ing))
size = os.path.getsize(T1)
check(ing["main"]["offset"] < size, "the line that was being written was not read")
rows_before = len(tb.read_lines(tb.session_file(H, S1, "usage")))
a = record.fold(H, conf, S1)
check(a["ingest"]["files"]["main"]["offset"] == size, "a second read takes the rest of the file", repr(a["ingest"]))
check(a["usage"]["main"]["claude-x"]["messages"] == 2 and a["usage"]["main"]["claude-x"]["input"] == 110, "the completed line is counted")
rows_after = len(tb.read_lines(tb.session_file(H, S1, "usage")))
check(rows_after == rows_before + 1, "the second read appends only the new row (offsets resume)", "%d %d" % (rows_before, rows_after))
b = record.fold(H, conf, S1)
check(a["usage"] == b["usage"] and a["turns"] == b["turns"] and a["files"] == b["files"], "two folds of one record give the same totals, turns and files")
check(len(tb.read_lines(tb.session_file(H, S1, "usage"))) == rows_after, "a fold with nothing new appends nothing")
# a cut file is read again from the start; the rows are deduped
lines = open(T1, encoding="utf-8").read().splitlines(True)
open(T1, "w", encoding="utf-8", newline="").write("".join(lines[:3]))
c = record.fold(H, conf, S1)
check(c["ingest"]["files"]["main"]["offset"] == os.path.getsize(T1), "a file shorter than its offset is read again from 0", repr(c["ingest"]))
check(c["usage"] == b["usage"] and c["turns"] == b["turns"], "reading it again changes no total")
open(T1, "w", encoding="utf-8", newline="").write("".join(lines))
check(c["ended"] and not (Path(H) / ".gateway/sessions/open" / S1).exists(), "the fold keeps an ended session ended, with no marker")
# kind from the first user line, read through ingest alone
for name, first, want in (("sdk", {"entrypoint": "sdk-cli"}, "sdk"), ("sched", {"turnOrigin": "scheduled"}, "scheduled"),
                          ("task", {"origin": {"kind": "task-notification"}}, "scheduled"), ("person", {"entrypoint": "cli", "promptSource": "typed"}, "interactive")):
    sid = "bbbbbbbb-0000-4000-8000-%012d" % len(name)
    path = Path(TMP) / "conv" / ("kind-%s.jsonl" % name)
    line = dict({"type": "user", "timestamp": "2026-12-03T09:00:00.000Z", "uuid": "k"}, **first)
    path.write_text(json.dumps(line) + "\n", encoding="utf-8")
    r = {"id": sid, "transcript": str(path), "kind": "unknown"}
    usage.ingest(H, r)
    check(r["kind"] == want, "kind %s from a first user line with %s" % (want, sorted(first)), r["kind"])
print("DONE")
PY
)"
count_py "$out"

# ===== 3. the scope commands ===========================================================================================
S="$TMP/shared"; mkdir -p "$S/.claude"; printf '{"version": 1}\n' > "$S/.claude/hg.json"
out="$(th "$H" scope link "$O" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	no_home" && has "$out" "say	$(TEXT en R13)"' "scope link without a home: no_home and R13" "rc=$rc $out"
out="$(th "$H" scope all --exclude-none --never-none --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	no_home" && has "$out" "say	$(TEXT en R13)"' "scope all without a home: no_home and R13" "rc=$rc $out"
out="$(th "$O" scope home "$H")"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	person" && has "$out" "say	$(TEXT en W4)"' "a scope change needs --by person" "rc=$rc $out"
out="$(th "$O" scope home "$O" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	not_hg"' "scope home refuses a folder that is not an hg folder" "rc=$rc $out"
out="$(th "$O" scope home "$S" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "say	$(TEXT en R14)"' "scope home in a shared folder says R14" "rc=$rc $out"
out="$(th "$H" scope home . --by person)"; rc=$?
t '[ $rc -eq 0 ] && ! has "$out" "say	" && [ "$(grep "^home " "$SCOPE" | cut -d" " -f2-)" = "$(form0 "$H")" ]' \
  "scope home . sets the hg folder it runs in; a personal folder needs no sentence" "rc=$rc $out $(cat "$SCOPE")"
out="$(th "$H" scope all --exclude-none --by person)"; rc=$?
t '[ $rc -eq 2 ]' "scope all without the never answer is a wrong command line" "rc=$rc $out"
out="$(th "$H" scope all --never-none --by person)"; rc=$?
t '[ $rc -eq 2 ]' "scope all without the exclusion answer is a wrong command line" "rc=$rc $out"
out="$(th "$O" scope link "$O" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "rule	allow	Bash(hg-tool thread *)" && has "$out" "rule	ask	Bash(hg-tool thread scope *)" && has "$out" "say	$(TEXT en R5 | sed "s|{path}|$(grep "^link " "$SCOPE" | head -n 1 | cut -d" " -f2-)|")"' \
  "scope link prints the allow and the ask rule, and R5" "rc=$rc $out"
t '[ "$(grep "^mode " "$SCOPE")" = "mode linked" ]' "the first link makes the mode linked"
show="$(th "$O" scope show)"
t 'has "$show" "mode	linked" && has "$show" "link	" && has "$show" "home	"' "scope show lists mode, home and links" "$show"

# ===== 4. a recorded folder that is not an hg folder (the real hook, another plugin data folder) ====================
S3=aaaaaaaa-0000-4000-8000-000000000003
S4=aaaaaaaa-0000-4000-8000-000000000004
before="$(fsum "$SCOPE")"
out="$(CLAUDE_CODE_SESSION_ATTENDED=0 hook "$O" session-start "$(pl "$S3" "$O")")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ]' "an unattended start prints nothing at all" "rc=$rc $out"
t '[ -f "$(sess "$H" "$S3").events.jsonl" ] && [ "$(jget "$(sess "$H" "$S3").json" "d[\"kind\"]")" = sdk ]' \
  "an unattended start is recorded, with kind sdk"
out="$(hook "$O" session-start "$(pl "$S2" "$O")")"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "$OUT_HEAD" && has "$out" "$RULE" && has "$out" "$FS_EN"' \
  "a recorded outside folder gets the outside head, the thread rule and the first-sight sentence (not used up before)" "rc=$rc $out"
t '[ -f "$(sess "$H" "$S2").json" ] && [ "$(jget "$(sess "$H" "$S2").json" "d[\"folder\"]")" = "$(normf "$O")" ]' \
  "the session of a linked folder is recorded in home"
out="$(hook "$O" session-start "$(pl "$S4" "$O")")"
t '[ "$out" = "$OUT_HEAD
$RULE" ]' "no first-sight sentence twice, no thread: only the head and the rule" "$out"
out="$(hook "$O" guard-write "$(wpl "$S4" "$O" Write "$O/x.txt" tu1)")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ] && ! grep -q touch "$(sess "$H" "$S4").events.jsonl"' "a write in an outside folder starts nothing" "rc=$rc $out"
mkdir -p "$HG_RECORD_DATA/beat"
out="$(hook "$O" stop "$(pl "$S4" "$O")")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ] && grep -q "\"stop\"" "$(sess "$H" "$S4").events.jsonl"' "a stop in an outside folder is recorded, silently" "rc=$rc $out"
out="$(hook "$O" journal "{\"session_id\":\"$S4\",\"reason\":\"clear\"}")"; rc=$?
t '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(jget "$(sess "$H" "$S4").json" "d[\"end_reason\"]")" = clear ]' "SessionEnd in an outside folder ends the record, silently" "rc=$rc $out"
t '[ "$(fsum "$SCOPE")" = "$before" ]' "no hook changed the scope file"

# ===== 5. the bash gate, with a marker script in place of Python ===================================================
MARK="$TMP/marker.sh"; MLOG="$TMP/marker.log"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %s\n' "$MLOG" > "$MARK"
gate() {  # gate <folder> <hook command> [payload]: Python is replaced by the marker script
  rm -f "$MLOG"
  printf '%s' "${3:-{\}}" | (cd "$1" && CLAUDE_PROJECT_DIR="$1" CLAUDE_PLUGIN_DATA="$TMP/hookdata" HG_PYTHON="bash $MARK" hg "$2" >/dev/null 2>&1)
  if [ -f "$MLOG" ]; then cat "$MLOG"; fi
}
U="$TMP/unrelated"; mkdir -p "$U"
t '[ -z "$(gate "$U" session-start)" ]' "an unrecorded folder: Python is not started"
t '[ -z "$(gate "$O" guard-write)" ] && [ -z "$(gate "$O" guard-bash)" ] && [ -z "$(gate "$O" guard-ps)" ] && [ -z "$(gate "$O" dashboard)" ]' \
  "a guard or the dashboard in a recorded outside folder: Python is not started"
m="$(gate "$O" session-start)"
t 'has "$m" "record.py hook start" && [ "$(printf "%s\n" "$m" | wc -l | tr -d " ")" = 1 ]' "session-start in a recorded folder starts record.py once" "$m"
t 'has "$(gate "$O/sub" session-start)" "hook start"' "a folder inside a linked folder is recorded"
m="$(gate "$O" journal)"
t 'has "$m" "record.py hook end"' "SessionEnd starts record.py hook end" "$m"
if [ -n "$(printf '%(%s)T' -1 2>/dev/null)" ]; then
  rm -f "$HG_RECORD_DATA/beat/"*
  m1="$(gate "$O" stop)"; m2="$(gate "$O" stop)"
  t 'has "$m1" "record.py hook stop" && [ -z "$m2" ]' "the first stop starts Python, the next within 600 s does not" "1: $m1 2: $m2"
  m3="$(HG_BEAT_SECONDS=0 gate "$O" stop)"
  t 'has "$m3" "hook stop"' "HG_BEAT_SECONDS overrides the throttle" "$m3"
else
  echo "n/a  - the stop throttle: printf '%(%s)T' does not work in this bash"
fi
# mode linked against mode all, never and exclude first, lines that end in *
OT="$TMP/other-folder"; mkdir -p "$OT"
t '[ -z "$(gate "$OT" session-start)" ]' "mode linked: a folder that is not linked is not recorded"
NV="$TMP/proj-secret"; mkdir -p "$NV" "$TMP/proj-secret-wt-a" "$TMP/proj-secretive"
EX="$TMP/excluded"; mkdir -p "$EX"
out="$(th "$H" scope all --exclude "$EX" --never "$NV*" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "mode	all" && has "$out" "say	$(TEXT en R4 | sed "s|{n}|2|")"' "scope all writes never, exclude and mode all, and says R4" "rc=$rc $out"
t 'has "$(gate "$OT" session-start)" "hook start"' "mode all: any other folder is recorded"
t '[ -z "$(gate "$EX" session-start)" ] && [ -z "$(gate "$EX" stop)" ]' "an exclude line wins over mode all"
t '[ -z "$(gate "$NV" session-start)" ] && [ -z "$(gate "$TMP/proj-secret-wt-a" session-start)" ]' "a never line that ends in * covers the folder and a worktree beside it"
CLAUDE_PROJECT_DIR="$NV" $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; sys.exit(0 if tb.recorded(sys.argv[2]) == (False, "never") else 1)' "$TOOLS" "$TMP/proj-secret-wt-a" \
  && ok "Python and the bash gate agree on the * line" || bad "Python and the bash gate agree on the * line"
out="$(th "$H" scope never "$O" --by person)"
t '[ -z "$(gate "$O" session-start)" ] && has "$out" "removed	3"' "a never line wins over a link line, and removes the folder's records" "$out"
t '[ ! -e "$(sess "$H" "$S2").json" ] && [ ! -e "$(sess "$H" "$S4").events.jsonl" ]' "the records of the never folder are gone"
t 'has "$out" "say	$(TEXT en R6 | sed "s|{path}|$(printf '%s' "$out" | grep "^never	" | cut -f2)|")"' "scope never says R6" "$out"
out="$(th "$H" scope include "$O" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	never" && has "$out" "say	$(TEXT en R7)"' "a never line cannot be removed with include" "rc=$rc $out"
out="$(th "$H" scope all --exclude-none --never-none --by person)"; th "$H" scope unlink "$O" --by person >/dev/null
t 'grep -q "^never .*proj-acme" "$SCOPE" && grep -q "^never .*proj-secret\*" "$SCOPE"' "no scope command takes a never line away" "$(cat "$SCOPE")"
out="$(th "$H" scope link "$NV" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	never"' "a never folder cannot be linked" "rc=$rc $out"

# the cross-process check: the scope written by a command without CLAUDE_PLUGIN_DATA is read by a hook with another one
X="$TMP/proj-x"; mkdir -p "$X/deep/below"
S5=aaaaaaaa-0000-4000-8000-000000000005
S6=aaaaaaaa-0000-4000-8000-000000000006
hook "$X" session-start "$(pl "$S5" "$X")" >/dev/null
hook "$X" session-start "$(pl "$S6" "$X")" >/dev/null
t '[ -f "$(sess "$H" "$S5").json" ] && [ -f "$(sess "$H" "$S6").json" ]' "home written by the command is where the hook records"
out="$(cd "$X/deep/below" && env -u CLAUDE_PLUGIN_DATA CLAUDE_CODE_SESSION_ID="$S5" bash "$HG_TOOL" thread scope exclude . --by person 2>&1)"; rc=$?
xf="$(form0 "$X")"
t '[ $rc -eq 0 ] && has "$out" "excluded	$xf" && has "$out" "removed	2" && has "$out" "say	$(TEXT en R2 | sed "s|{n}|2|")"' \
  "scope exclude . below the project folder excludes the session's folder and removes its records" "rc=$rc $out"
t '[ ! -e "$(sess "$H" "$S5").json" ] && [ ! -e "$(sess "$H" "$S6").events.jsonl" ]' "the excluded folder's records are gone"
t '[ -z "$(gate "$X" session-start)" ]' "the exclude line written by the command is read by the hook"
# a file path under a never folder is not stored
out="$(th "$H" scope never "$TMP/elsewhere" --by person)"
f1="$(jget "$(sess "$H" "$S1").json" "sorted(d[\"files\"])")"
t '! has "$f1" "elsewhere"' "scope never drops a file path under it from a record that stays" "$f1"
$PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import kit_registry as kr, record; record.fold(sys.argv[2], kr.load_conf(sys.argv[2]), sys.argv[3])' "$TOOLS" "$H" "$S1"
f1="$(jget "$(sess "$H" "$S1").json" "sorted(d[\"files\"])")"
t '! has "$f1" "elsewhere" && has "$f1" "vault/wiki/page.md"' "a fold does not bring it back" "$f1"
t '[ "$(jget "$(sess "$H" "$S1").json" "d[\"title\"], d[\"never_seen\"]")" = "('"'"''"'"', True)" ]' \
  "a session that wrote into a never folder keeps no title, also after a fold" "$(cat "$(sess "$H" "$S1").json")"
t '! has "$(th "$H" sessions)" "$S1"' "a session that wrote into a never folder is not listed"
t '! grep -q elsewhere "$(sess "$H" "$S1").usage.jsonl"' "the usage rows hold no path under the never folder"
# the never line first, the session after: the path is never written, not only scrubbed later
S10=aaaaaaaa-0000-4000-8000-000000000010
T10="$CONV/$S10.jsonl"
$PY - "$T10" "$TMP" "$H" <<'PY'
import json, sys
T10, TMP, H = sys.argv[1:4]
rows = [{"type": "assistant", "timestamp": "2026-12-03T11:00:00.000Z", "message": {"id": "n1", "model": "claude-x",
         "usage": {"input_tokens": 1, "output_tokens": 1}, "content": [
             {"type": "tool_use", "id": "tn1", "name": "Write", "input": {"file_path": TMP + "/elsewhere/private-plan.md"}},
             {"type": "tool_use", "id": "tn2", "name": "Write", "input": {"file_path": H + "/vault/wiki/kept-page.md"}}]}}]
open(T10, "w", encoding="utf-8", newline="\n").write("".join(json.dumps(r) + "\n" for r in rows))
PY
mkdir -p "$H/vault/wiki/hidden"
th "$H" scope never "$H/vault/wiki/hidden" --by person >/dev/null
hook "$H" session-start "$(pl "$S10" "$H" "$T10")" >/dev/null
hook "$H" guard-write "$(wpl "$S10" "$H" Write "$H/vault/wiki/hidden/page.md" tw1)" >/dev/null
t 'grep -q "hidden/page.md" "$(sess "$H" "$S10").events.jsonl"' "the write hook reads no scope: its touch line is appended as is"
$PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import kit_registry as kr, record; record.fold(sys.argv[2], kr.load_conf(sys.argv[2]), sys.argv[3])' "$TOOLS" "$H" "$S10"
t '! grep -q "private-plan" "$(sess "$H" "$S10").usage.jsonl" && grep -q "kept-page" "$(sess "$H" "$S10").usage.jsonl"' \
  "a path in a folder already on the never list is never written to the usage rows" "$(cat "$(sess "$H" "$S10").usage.jsonl")"
t '! grep -q "hidden/page.md" "$(sess "$H" "$S10").events.jsonl" && ! grep -q "hidden/page.md" "$(sess "$H" "$S10").json"' \
  "the fold drops a touch line in a never folder from the event file and the record" "$(cat "$(sess "$H" "$S10").events.jsonl")"
t 'grep -q "\"start\"" "$(sess "$H" "$S10").events.jsonl"' "the other lines of the event file stay"
# scrub works from the rows themselves, before any fold put the path in files
$PY - "$TOOLS" "$H" "$S10" "$TMP/later-never" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
import thread_base as tb
H, S10, LN = sys.argv[2:5]
tb.append_line(tb.session_file(H, S10, "usage"), {"k": "file", "id": "tx", "t": "", "path": LN + "/late.md", "a": 0})
PY
mkdir -p "$TMP/later-never"
mkdir -p "$TMP/later-never"
th "$H" scope never "$TMP/later-never" --by person >/dev/null
t '! grep -q "late.md" "$(sess "$H" "$S10").usage.jsonl"' "scope never removes a usage row that no fold had taken into files yet"

# ===== 6. threads at the session start: in home all, elsewhere only the folder's own ===============================
L="$TMP/proj-linked"; mkdir -p "$L"
$PY - "$TOOLS" "$H" "$L" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, thread_base as tb
H, L = sys.argv[2], sys.argv[3]
conf = kr.load_conf(H)
for n in range(30):
    c = tb.new_card("Acme topic number %02d " % n + "with a title long enough to be cut at the line limit " * 3)
    c["id"] = "topic-%02d" % n
    c["aliases"] = ["other %d" % n, "another name for the same topic %d, long enough to need the cut" % n,
                    "and a third name that the line limit has to cut off %d" % n]
    if n in (3, 7):
        c["folders"] = [tb.norm_folder(L)]
    if n == 5:
        c["stage"] = "done"
    tb.save_card(H, conf, c)
    tb.append_event(H, conf, c["id"], "create", "created", actor="person")
PY
S7=aaaaaaaa-0000-4000-8000-000000000007
S8=aaaaaaaa-0000-4000-8000-000000000008
out="$(hook "$H" session-start "$(pl "$S7" "$H")")"
ctx="${out#"$RULES"}"
n="$(printf '%s\n' "$ctx" | grep -c '^- topic-')"
LH="$(CONST LIST_HEAD)"
# Lengths in characters (a cut line ends in a three-byte ellipsis), counted by Python: the list block alone, and
# the longest and shortest thread line.
lens="$(printf '%s\n' "$ctx" | $PY -c 'import sys
sys.stdin.reconfigure(encoding="utf-8")
head = sys.argv[1]
lines = [l for l in sys.stdin.read().splitlines() if l.startswith("- topic-")]
print(len(head) + sum(1 + len(l) for l in lines), max(map(len, lines)), min(map(len, lines)))' "$LH")"
set -- $lens; blk="$1"; longest="$2"; shortest="$3"
t 'has "$ctx" "$LH" && [ "$n" -ge 10 ] && [ "$n" -lt 25 ] && [ "$blk" -le "$(CONST CONTEXT_MAX_CHARS)" ] && ! has "$ctx" "topic-05:"' \
  "in home the start lists live threads and stops at the 3000 character cap" "n=$n block=$blk"
t '[ "$longest" -le 160 ] && [ "$shortest" -ge 150 ]' "a long thread line is cut at 160 characters" "longest=$longest shortest=$shortest"
out="$(cd "$TMP" && $PY - "$TOOLS" "$H" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, record
conf = kr.load_conf(sys.argv[2])
conf["THREADS_CONTEXT_MAX"] = "5"
ctx = record.context(sys.argv[2], conf, sys.argv[2])
n = sum(1 for line in ctx.splitlines() if line.startswith("- topic-"))
print(("ok   - %s" if n == 5 else "FAIL - %s") % "at most threads.contextMax threads are listed")
print("DONE")
PY
)"
count_py "$out"
th "$H" scope link "$L" --by person >/dev/null
out="$(hook "$L" session-start "$(pl "$S8" "$L")")"
lst="$(printf '%s\n' "$out" | grep '^- topic-')"
t 'has "$out" "$(CONST LIST_HEAD_FOLDER)" && [ "$(printf "%s\n" "$lst" | wc -l | tr -d " ")" = 2 ] && has "$lst" "topic-03:" && has "$lst" "topic-07:"' \
  "outside home only the threads of that folder are listed" "$out"
# Polish, an hg folder of its own: unattended first, which uses nothing up
S9=aaaaaaaa-0000-4000-8000-000000000009
SA=aaaaaaaa-0000-4000-8000-00000000000b
# The rules of a run with no person to answer (session_start drops the thread rule there), without a payload.
RULES_PL="$(cd "$HP" && CLAUDE_PROJECT_DIR="$HP" CLAUDE_CODE_SESSION_ATTENDED=0 hg session-start </dev/null 2>&1)"
out="$(CLAUDE_CODE_SESSION_ATTENDED=0 hook "$HP" session-start "$(pl "$S9" "$HP")")"
t '[ "$out" = "$RULES_PL" ] && ! has "$out" "$RULE" && [ -f "$(sess "$HP" "$S9").json" ]' "an unattended start in an hg folder adds nothing to the rules and no thread rule" "$out"
out="$(hook "$HP" session-start "$(pl "$SA" "$HP")")"
t 'has "$out" "$FS_PL"' "the first-sight sentence in Polish" "$out"
out="$(cd "$TMP" && $PY - "$TOOLS" "$HP" <<'PY' 2>&1
import sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, record
print("ok   - no thread and already told: no context" if record.context(sys.argv[2], kr.load_conf(sys.argv[2]), sys.argv[2]) == "" else "FAIL - no thread and already told: no context")
print("DONE")
PY
)"
count_py "$out"

# reconcile at a start in an hg folder: its machine lines never reach the session
R="$TMP/reconcile"; hg setup --personal --new --root "$R" --language en >/dev/null
$PY - "$TOOLS" "$R" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, thread_base as tb
R = sys.argv[2]
conf = kr.load_conf(R)
c = tb.new_card("Acme pricing")
c["id"] = "acme-pricing"
tb.save_card(R, conf, c)
tb.append_event(R, conf, c["id"], "create", "created", actor="person")
path = tb.card_path(R, conf, "acme-pricing")
path.write_text(path.read_text(encoding="utf-8") + "\nA line typed by hand after Next.\n", encoding="utf-8")
(path.parent / "broken-one.md").write_text("no frontmatter at all\n", encoding="utf-8")
PY
SR=aaaaaaaa-0000-4000-8000-0000000000a1
out="$(hook "$R" session-start "$(pl "$SR" "$R")")"; rc=$?
t '[ $rc -eq 0 ] && ! printf "%s\n" "$out" | grep -q "^note	" && ! has "$out" "card_extra_text" && ! has "$out" "card_unreadable"' \
  "a start in an hg folder prints no note line of the card check" "$out"

# ===== 7. a planned session, the queue, dismiss ======================================================================
SP=aaaaaaaa-0000-4000-8000-0000000000aa
printf '{"v": 1, "id": "%s", "planned": true, "planned_thread": "topic-01", "started": ""}\n' "$SP" > "$(sess "$H" "$SP").json"
hook "$H" session-start "$(pl "$SP" "$H")" >/dev/null
att="$(grep "\"attach\"" "$H/vault/threads/log/topic-01.jsonl")"
t 'has "$att" "\"session\": \"$SP\"" && has "$att" "\"actor\": \"tool\"" && has "$att" "$(TEXT en A1)"' "a planned session is attached to its thread at start" "$att"
hook "$H" session-start "$(pl "$SP" "$H" "" ',"source":"resume"')" >/dev/null
t '[ "$(grep -c "\"attach\"" "$H/vault/threads/log/topic-01.jsonl")" = 1 ]' "a resumed planned session is not attached twice"
t '[ "$(jget "$(sess "$H" "$SP").json" "d[\"planned\"], d[\"planned_thread\"], d[\"threads\"]")" = "(False, '"'"'topic-01'"'"', ['"'"'topic-01'"'"'])" ]' "the record takes over the planned one and holds the thread" "$(cat "$(sess "$H" "$SP").json")"
SN=aaaaaaaa-0000-4000-8000-0000000000ab
TN="$CONV/$SN.jsonl"
$PY - "$TN" "$SN" "$H" <<'PY'
import json, sys
TN, SN, H = sys.argv[1:4]
rows = [{"type": "user", "timestamp": "2026-12-03T10:00:00.000Z", "uuid": "q-1", "promptSource": "typed", "sessionId": SN,
         "message": {"role": "user", "content": "x"}},
        {"type": "assistant", "timestamp": "2026-12-03T10:00:05.000Z", "sessionId": SN, "message": {"id": "q1",
         "model": "claude-x", "usage": {"input_tokens": 1, "output_tokens": 1}, "content": [
             {"type": "tool_use", "id": "tq1", "name": "Write", "input": {"file_path": H + "/vault/wiki/queue-a.md"}},
             {"type": "tool_use", "id": "tq2", "name": "Write", "input": {"file_path": H + "/vault/wiki/queue-b.md"}}]}},
        {"type": "ai-title", "aiTitle": "Acme Notes \"pricing\" [draft]", "sessionId": SN}]
open(TN, "w", encoding="utf-8", newline="\n").write("".join(json.dumps(r) + "\n" for r in rows))
PY
hook "$H" session-start "$(pl "$SN" "$H" "$TN")" >/dev/null
q="$(th "$H" sessions --no-thread --json)"; rc=$?
t '[ $rc -eq 0 ] && has "$q" "\"id\": \"$SN\"" && has "$q" "\"line\": \"$(TEXT en R9 | sed -e "s|{date}|2026-12-03|" -e "s|{title}|Acme Notes '"'"'pricing'"'"' draft|" -e "s|{folder}|home|" -e "s|{files}|2|")\""' \
  "sessions --no-thread --json lists the session with its R9 line" "rc=$rc $q"
t '! has "$q" "$S1"' "the session that wrote into a never folder is not in the queue" "$q"
t '! has "$q" "\"usage\"" && ! has "$q" "\"ingest\"" && ! has "$q" "1000"' "no usage, no ingest, no token number in the JSON" "$q"
t 'echo "$q" | jtrue "all(set(r) == {\"id\",\"date\",\"kind\",\"threads\",\"files\",\"folder\",\"title\",\"line\"} for r in d[\"sessions\"])"' "every row holds exactly the listed keys"
lst="$(th "$H" sessions)"
t 'has "$lst" "session	$SN	2026-12-03	interactive	-	2	home	" && has "$lst" "session	$SP	" && ! has "$lst" "$S3"' \
  "sessions lists interactive records, not the sdk one" "$lst"
out="$(th "$H" sessions --dismiss "$SN")"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	person"' "dismiss needs --by person" "rc=$rc $out"
out="$(th "$H" sessions --dismiss "$SN" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "say	$(TEXT en R10)"' "dismiss says R10" "rc=$rc $out"
t '! has "$(th "$H" sessions --no-thread)" "$SN"' "a dismissed session leaves the queue"

# ===== 8. the sweep and the archive ==================================================================================
SW=aaaaaaaa-0000-4000-8000-0000000000bb
SQ=aaaaaaaa-0000-4000-8000-0000000000cc
SO=aaaaaaaa-0000-4000-8000-0000000000dd
KIT_TODAY=2026-12-02 hook "$H" session-start "$(pl "$SW" "$H")" >/dev/null
KIT_TODAY=2026-12-01 hook "$H" session-start "$(pl "$SQ" "$H")" >/dev/null
$PY - "$TOOLS" "$H" "$SW" "$SO" <<'PY'
import json, os, sys, time
sys.path.insert(0, sys.argv[1])
import kit_registry as kr, thread_base as tb, record
H, SW, SO = sys.argv[2:5]
old = time.time() - 7200
os.utime(str(tb.session_file(H, SW, "events")), (old, old))
tb.append_line(tb.session_file(H, SO, "events"), {"e": "start", "at": "2026-10-01T09:00:00Z", "cwd": H})
tb.append_line(tb.session_file(H, SO, "events"), {"e": "end", "at": "2026-10-02T09:00:00Z", "reason": "exit"})
record.fold(H, kr.load_conf(H), SO)
very_old = time.time() - 61 * 86400
for kind in ("json", "events"):
    os.utime(str(tb.session_file(H, SO, kind)), (very_old, very_old))
PY
# a record whose ingest was broken by hand, sorted before the others: the sweep goes on past it
SB=aaaaaaaa-0000-4000-8000-0000000000a0
$PY - "$TOOLS" "$H" "$SB" <<'PY'
import json, os, sys, time
sys.path.insert(0, sys.argv[1])
import thread_base as tb
H, SB = sys.argv[2:4]
tb.append_line(tb.session_file(H, SB, "events"), {"e": "start", "at": "2026-12-01T08:00:00Z", "cwd": H})
tb.session_file(H, SB).write_text(json.dumps({"v": 1, "id": SB, "ingest": "broken", "transcript": H}), encoding="utf-8")
(tb.sessions_dir(H) / "open").mkdir(parents=True, exist_ok=True)
(tb.sessions_dir(H) / "open" / SB).write_text("", encoding="utf-8")
old = time.time() - 7200
os.utime(str(tb.session_file(H, SB, "events")), (old, old))
PY
rm -f "$H/.gateway/history/pruned"
out="$(th "$H" sessions --sweep)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "swept	" && ! has "$out" "Traceback"' "sessions --sweep runs, past a record broken by hand" "rc=$rc $out"
t 'grep -q "\"reason\": \"sweep\"" "$(sess "$H" "$SW").events.jsonl" && [ "$(jget "$(sess "$H" "$SW").json" "d[\"end_reason\"]")" = sweep ] && [ ! -e "$H/.gateway/sessions/open/$SW" ]' \
  "the sweep ends a session idle for 12 hours through an end line" "$(cat "$(sess "$H" "$SW").events.jsonl")"
t '! grep -q "\"end\"" "$(sess "$H" "$SQ").events.jsonl" && [ -e "$H/.gateway/sessions/open/$SQ" ]' "a session active in the last 30 minutes is left alone"
t '[ -f "$H/.gateway/sessions/archive/2026-10/$SO.json" ] && [ -f "$H/.gateway/sessions/archive/2026-10/$SO.events.jsonl" ] && [ ! -e "$(sess "$H" "$SO").json" ]' \
  "a session that ended 61 days ago moves to the archive" "$(ls "$H/.gateway/sessions")"
t '[ "$(cat "$H/.gateway/history/pruned" | tr -d "\r")" = 2026-12-03 ]' "the daily pass leaves its marker"
KIT_TODAY=2026-12-04 hook "$H" stop "$(pl "$SW" "$H")" >/dev/null
t '[ -z "$(jget "$(sess "$H" "$SW").json" "d[\"ended\"]")" ] && [ -e "$H/.gateway/sessions/open/$SW" ]' "a later stop makes the swept session live again"

# a page changed through the shell, seen only by its modification time
SM=aaaaaaaa-0000-4000-8000-0000000000ee
hook "$H" session-start "$(pl "$SM" "$H")" >/dev/null
printf '# Made by a shell\n' > "$H/vault/wiki/shell-made.md"
printf '# Older\n' > "$H/vault/wiki/older-page.md"
settime() { $PY -c 'import os, sys, calendar, time; t = calendar.timegm(time.strptime(sys.argv[2], "%Y-%m-%dT%H:%M:%S")); os.utime(sys.argv[1], (t, t))' "$1" "$2"; }
# shell-made.md keeps its real time: the scan window runs on the real clock from the start line
settime "$H/vault/wiki/older-page.md" 2026-12-01T08:00:00
KIT_TODAY=2026-12-04 hook "$H" stop "$(pl "$SM" "$H")" >/dev/null
t '[ "$(jget "$(sess "$H" "$SM").json" "d[\"files\"].get(\"vault/wiki/shell-made.md\", {}).get(\"via\")")" = "['"'"'mtime'"'"']" ] && [ "$(jget "$(sess "$H" "$SM").json" "\"vault/wiki/older-page.md\" in d[\"files\"]")" = False ]' \
  "a page changed since the last read and seen by no hook counts by its time" "$(cat "$(sess "$H" "$SM").json")"
# a session that starts within the second in which another page was written: that page is not the session's
cat > "$TMP/window.py" <<'PY'
import os, sys, time
from pathlib import Path
TOOLS, H = sys.argv[1:3]
sys.path.insert(0, TOOLS)
import kit_registry as kr, thread_base as tb, record
SN, conf = "aaaaaaaa-0000-4000-8000-0000000000ef", kr.load_conf(H)
second = int(time.time()) + 100
real, time.time = time.time, lambda: second + 0.6
try:
    tb.append_line(tb.session_file(H, SN, "events"), {"e": "start", "at": tb.now_text(), "cwd": H, "t": record._clock()})
finally:
    time.time = real
for name, at in (("window-before", second + 0.3), ("window-after", second + 0.9)):
    page = Path(H) / "vault" / "wiki" / (name + ".md")
    page.write_text("x\n", encoding="utf-8")
    os.utime(str(page), (at, at))
record._scan_pages(Path(H), conf, SN, {})
print(" ".join(sorted(Path(l["path"]).stem for l in tb.read_lines(tb.session_file(H, SN, "events")) if l.get("via") == "mtime")))
PY
out="$(cd "$TMP" && $PY "$TMP/window.py" "$TOOLS" "$H" 2>&1 | tr -d '\r')"
t '[ "$out" = window-after ]' "a page written earlier in the second a session starts in is not the session's" "$out"
rm -f "$H/vault/wiki/window-before.md" "$H/vault/wiki/window-after.md" "$(sess "$H" aaaaaaaa-0000-4000-8000-0000000000ef).events.jsonl"

# ===== 9. doctor =====================================================================================================
D="$TMP/fresh"; hg setup --personal --new --root "$D" --language en >/dev/null
out="$(cd "$D" && CLAUDE_PROJECT_DIR="$D" hg doctor 2>&1)"
t '! printf "%s\n" "$out" | grep -q "	threads	"' "doctor says nothing about threads in a folder with none" "$out"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg doctor 2>&1)"
line="$(printf '%s\n' "$out" | grep "	threads	")"
t 'has "$line" "OK	threads	30 thread(s), 29 of them live;" && has "$line" "Every session on this computer is recorded here, except in 7 folder(s) left out." && ! has "$line" "$TMP" && ! has "$line" "/threads"' \
  "doctor: one OK line with the counts and the recording mode, no path" "$line"
out="$(cd "$HP" && CLAUDE_PROJECT_DIR="$HP" hg doctor 2>&1)"
t 'has "$(printf "%s\n" "$out" | grep "	threads	")" "Only the sessions of this folder are recorded here"' "doctor: an hg folder that is not home records only itself" "$out"
G="$TMP/in-git"; hg setup --personal --new --root "$G" --language en >/dev/null
if command -v git >/dev/null 2>&1; then
  $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import kit_registry as kr, thread_base as tb; tb.ensure_dirs(sys.argv[2], kr.load_conf(sys.argv[2]))' "$TOOLS" "$G"
  out="$(cd "$G" && CLAUDE_PROJECT_DIR="$G" hg doctor 2>&1)"
  t 'printf "%s\n" "$out" | grep -q "^OK	threads	0 thread(s)"' "doctor: threads ignored inside a git repository" "$out"
  rm -f "$G/vault/threads/.gitignore"
  printf -- '---\ntitle: By hand\n---\n' > "$G/vault/threads/hand-made.md"
  t 'git -C "$G" check-ignore -q vault/threads/hand-made.md' "a card made by hand is ignored by the folder's .gitignore alone"
  grep -v '^vault/threads/' "$G/.gitignore" > "$G/.gitignore.new" && mv "$G/.gitignore.new" "$G/.gitignore"
  out="$(cd "$G" && CLAUDE_PROJECT_DIR="$G" hg doctor 2>&1)"
  t 'printf "%s\n" "$out" | grep -q "^ERROR	threads	vault/threads/ is not left out of this folder'"'"'s change history"' "doctor: an ERROR when a card would not be ignored by git" "$out"
  printf '%s\n' "$out" | grep "	threads	" | cut -f3 > "$TMP/doctor-threads.txt"
  words_out="$($PY "$REPO_ROOT/tests/solo/words.py" "$TMP/doctor-threads.txt")"
  t '[ -z "$words_out" ]' "the personal doctor lines about threads use no forbidden word" "$words_out"
else
  echo "n/a  - doctor in a git repository: git is not installed"
fi

# ===== 10. the gate under a C locale: a folder with a non-ASCII capital letter ==========================================
Z="$TMP/Żółw-Łódź"; mkdir -p "$Z"
th "$H" scope exclude "$Z" --by person >/dev/null
t 'grep -q "^exclude " "$SCOPE" && [ -z "$(LC_ALL=C gate "$Z" session-start)" ] && [ -z "$(gate "$Z" session-start)" ]' \
  "an exclude line with a non-ASCII capital letter matches in bash, also under a C locale" "$(cat "$SCOPE")"
t 'has "$(LC_ALL=C gate "$OT" session-start)" "hook start"' "under a C locale another folder is still recorded"

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]

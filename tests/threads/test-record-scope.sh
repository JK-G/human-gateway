#!/usr/bin/env bash
# test-record-scope.sh - the edges of what is recorded: a folder given to the scope commands in each path form
# (C:/x, C:\x and the Git Bash /c/x on Windows), a never folder that is not on the disk, a Stop with no start line
# outside an hg folder, a session started elsewhere that wrote into a never folder, copied lines of an earlier
# session in a resumed conversation file, an hg folder that is itself left out, the page scan at a session's end,
# and hg-tool run with a Windows-form PWD and no CLAUDE_PROJECT_DIR. Self-contained, no network, no model. Exit
# nonzero on failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TOOLS="$PLUGIN/tools"
TMP="$(temp_dir hg-record-scope)"
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_PROJECT_DIR OneDrive OneDriveCommercial OneDriveConsumer
unset CLAUDE_CODE_SESSION_ID HG_SESSION_ID HG_HOME CLAUDE_ENV_FILE HG_BEAT_SECONDS HG_RECORD_ROOT
export CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ATTENDED=1
export KIT_TODAY=2026-12-03
export CLAUDE_PLUGIN_DATA="$TMP/data"
export HG_RECORD_DATA="$TMP/record"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok   - $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
t()    { if eval "$1"; then ok "$2"; else bad "$2" "${3:-}"; fi; }
has()  { printf '%s' "$1" | grep -qF -- "$2"; }
TEXT() {
  $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; sys.stdout.reconfigure(encoding="utf-8")
print(tb.TEXT[sys.argv[2] == "pl"][sys.argv[3]], end="")' "$TOOLS" "$1" "$2"
}
CONST() {
  $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; sys.stdout.reconfigure(encoding="utf-8")
print(getattr(tb, sys.argv[2]), end="")' "$TOOLS" "$1"
}
pl() {  # pl <sid> <cwd> [transcript]
  printf '{"session_id":%s,"cwd":%s,"transcript_path":%s,"hook_event_name":"x","source":"startup","model":"claude-test"}' \
    "$(json_str "$1")" "$(json_str "$2")" "$(json_str "${3:-}")"
}
wpl() {  # wpl <sid> <cwd> <file> <tool use id>
  printf '{"session_id":%s,"cwd":%s,"tool_name":"Write","tool_use_id":%s,"tool_input":{"file_path":%s,"content":"x"}}' \
    "$(json_str "$1")" "$(json_str "$2")" "$(json_str "$4")" "$(json_str "$3")"
}
hook() {  # hook <folder> <hook command> <payload>
  local d="$1" c="$2" p="$3"
  printf '%s' "$p" | (cd "$d" && CLAUDE_PROJECT_DIR="$d" CLAUDE_PLUGIN_DATA="$TMP/hookdata" hg "$c" 2>&1)
}
th() {  # th <folder> <thread args...>: as the Bash tool runs it
  local d="$1"; shift
  (cd "$d" && env -u CLAUDE_PLUGIN_DATA CLAUDE_PROJECT_DIR="$d" bash "$HG_TOOL" thread "$@" 2>&1)
}
sess() { printf '%s/.gateway/sessions/%s' "$1" "$2"; }
jget() {
  $PY -c 'import json,sys; sys.stdout.reconfigure(encoding="utf-8"); d=json.load(open(sys.argv[1],encoding="utf-8")); print(eval(sys.argv[2]))' "$1" "$2" 2>&1
}
form0() { $PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.folder_forms(sys.argv[2])[0])' "$TOOLS" "$1"; }
SCOPE="$HG_RECORD_DATA/record-scope"
WIN=0
case "${OSTYPE:-}" in msys*|cygwin*) WIN=1 ;; esac

H="$TMP/home"
hg setup --personal --new --root "$H" --language en >/dev/null
CONV="$TMP/conv"; mkdir -p "$CONV"
RULE="$(CONST THREAD_RULE)"

# ===== 1. path forms in the scope commands ===========================================================================
N1="$TMP/never-one"; N2="$TMP/never-two"; E1="$TMP/left-one"; E2="$TMP/left-two"; L1="$TMP/linked-one"
mkdir -p "$N1" "$N2" "$E1" "$E2" "$L1"
if [ "$WIN" = 1 ]; then
  bashform() { local p; p="$(cygpath -m "$1")"; printf '/%s%s' "$(printf '%s' "${p:0:1}" | tr 'A-Z' 'a-z')" "${p:2}"; }  # /c/x
  winform() { cygpath -w "$1"; }
  out="$(th "$H" scope home . --by person)"
  out="$(th "$H" scope never "$(bashform "$N1")" --by person)"; rc=$?
  t '[ $rc -eq 0 ] && has "$out" "never	$(form0 "$N1")" && ! has "$out" "no_such_folder"' \
    "scope never /c/x stores the folder as c:/x" "rc=$rc $out"
  out="$(th "$H" scope exclude "$(winform "$E1")" --by person)"; rc=$?
  t '[ $rc -eq 0 ] && has "$out" "excluded	$(form0 "$E1")"' "scope exclude C:\\x stores c:/x" "rc=$rc $out"
  out="$(th "$H" scope exclude "$(cygpath -u "$E1")" --by person)"; rc=$?
  t '[ $rc -eq 0 ] && has "$out" "excluded	$(form0 "$E1")" && ! has "$out" "no_such_folder"' \
    "scope exclude in the form cygpath -u gives (/tmp/x or /c/x) stores the same folder" "rc=$rc $out"
  out="$(th "$H" scope link "$L1" --by person)"; rc=$?
  t '[ $rc -eq 0 ] && has "$out" "link	$(form0 "$L1")"' "scope link C:/x stores c:/x" "rc=$rc $out"
  out="$(th "$H" scope unlink "$(bashform "$L1")" --by person)"; rc=$?
  t '[ $rc -eq 0 ] && ! grep -q "^link " "$SCOPE"' "scope unlink /c/x takes the link line away" "$(cat "$SCOPE")"
  out="$(th "$H" scope all --never "$(bashform "$N2")" --exclude "$(bashform "$E2")" --by person)"; rc=$?
  t '[ $rc -eq 0 ] && grep -qxF "never $(form0 "$N2")" "$SCOPE" && grep -qxF "exclude $(form0 "$E2")" "$SCOPE"' \
    "scope all --never /c/x --exclude /c/x store c:/x" "$(cat "$SCOPE")"
  t '! grep -q "^[a-z]* [a-z]:/[a-z]/" "$SCOPE"' "no scope line holds a drive letter twice (c:/c/...)" "$(cat "$SCOPE")"
  i=0
  for f in "$N1" "$N2" "$E1" "$E2"; do
    i=$((i+1)); S=aaaaaaaa-0000-4000-8000-00000000000$i
    out="$(hook "$f" session-start "$(pl "$S" "$f")")"
    hook "$f" stop "$(pl "$S" "$f")" >/dev/null
    t '[ -z "$out" ] && ! ls "$H/.gateway/sessions" 2>/dev/null | grep -q "$S"' \
      "a session in $(basename "$f") prints nothing and writes no record" "$out"
  done
  out="$($PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.folder_forms(sys.argv[2])[0])' "$TOOLS" "$(bashform "$N1")")"
  t '[ "$out" = "$(form0 "$N1")" ]' "folder_forms reads /c/x as c:/x" "$out"
else
  echo "n/a  - the Git Bash path forms: not Windows"
  out="$(th "$H" scope home . --by person)"
  th "$H" scope all --never "$N1" --never "$N2" --exclude "$E1" --exclude "$E2" --by person >/dev/null
fi
th "$H" scope all --exclude-none --never-none --by person >/dev/null   # mode all from here on

# a folder that is not on the disk
before="$(cat "$SCOPE")"
out="$(th "$H" scope never "$TMP/no-such-folder" --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	no_such_folder" && has "$out" "say	$(TEXT en R17 | sed "s|{path}|$(form0 "$TMP/no-such-folder")|")" && [ "$(cat "$SCOPE")" = "$before" ]' \
  "scope never refuses a folder that is not on the disk, with R17, and writes nothing" "rc=$rc $out"
out="$(th "$H" scope all --never "$TMP/no-such-folder" --exclude-none --by person)"; rc=$?
t '[ $rc -eq 1 ] && has "$out" "refused	no_such_folder" && [ "$(cat "$SCOPE")" = "$before" ]' \
  "scope all --never refuses it too" "rc=$rc $out"
out="$(th "$H" scope exclude "$TMP/no-such-left" --by person)"; rc=$?
t '[ $rc -eq 0 ] && has "$out" "note	no_such_folder	$(form0 "$TMP/no-such-left")" && has "$out" "say	$(TEXT en R16 | sed "s|{path}|$(form0 "$TMP/no-such-left")|")"' \
  "scope exclude takes a folder that is not on the disk, with a note and R16" "rc=$rc $out"
out="$(th "$H" scope never "$TMP/no-such*" --by person)"; rc=$?
t '[ $rc -eq 0 ]' "a value that ends in * is not checked on the disk" "rc=$rc $out"

# ===== 2. a Stop with no start line outside an hg folder =============================================================
P="$TMP/parent"; mkdir -p "$P/work"
SL=bbbbbbbb-0000-4000-8000-000000000001
hook "$P" stop "$(pl "$SL" "$P")" >/dev/null
t '[ ! -e "$(sess "$H" "$SL").events.jsonl" ] && [ ! -e "$(sess "$H" "$SL").json" ]' \
  "a session open before its folder was recorded is not recorded at its Stop" "$(ls "$H/.gateway/sessions" 2>&1)"

# ===== 3. a session started elsewhere that wrote into a never folder ================================================
SE=bbbbbbbb-0000-4000-8000-000000000002
TE="$CONV/$SE.jsonl"
$PY - "$TE" "$SE" "$N1" "$P" <<'PY'
import json, sys
TE, SE, N1, P = sys.argv[1:5]
rows = [{"type": "user", "timestamp": "2026-12-03T10:00:00.000Z", "uuid": "e-1", "promptSource": "typed", "sessionId": SE,
         "message": {"role": "user", "content": "x"}},
        {"type": "assistant", "timestamp": "2026-12-03T10:00:05.000Z", "sessionId": SE, "message": {"id": "e1",
         "model": "claude-x", "usage": {"input_tokens": 1, "output_tokens": 1}, "content": [
             {"type": "tool_use", "id": "te1", "name": "Write", "input": {"file_path": N1 + "/offer.md"}},
             {"type": "tool_use", "id": "te2", "name": "Write", "input": {"file_path": P + "/work/notes.md"}}]}},
        {"type": "ai-title", "aiTitle": "Salary talks for the never-one application", "sessionId": SE}]
open(TE, "w", encoding="utf-8", newline="\n").write("".join(json.dumps(r) + "\n" for r in rows))
PY
hook "$P" session-start "$(pl "$SE" "$P" "$TE")" >/dev/null
$PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import kit_registry as kr, record; record.fold(sys.argv[2], kr.load_conf(sys.argv[2]), sys.argv[3])' "$TOOLS" "$H" "$SE"
rec="$(cat "$(sess "$H" "$SE").json")"
t '[ "$(jget "$(sess "$H" "$SE").json" "d[\"title\"], d[\"never_seen\"]")" = "('"'"''"'"', True)" ] && ! has "$rec" "Salary" && ! has "$rec" "offer.md"' \
  "a session that wrote into a never folder keeps no title and no path there" "$rec"
t 'has "$rec" "work/notes.md"' "its other files stay" "$rec"
t '! grep -q "Salary" "$(sess "$H" "$SE").usage.jsonl" || [ "$(jget "$(sess "$H" "$SE").json" "d[\"title\"]")" = "" ]' "the title is not used"
t '! has "$(th "$H" sessions)" "$SE" && ! has "$(th "$H" sessions --no-thread)" "$SE"' \
  "it is not listed by sessions nor in the queue"
out="$(th "$H" new "Pay talks" --by person)"
out="$(th "$H" attach pay-talks --session "$SE" --by person)"
t '! grep -q "Salary" "$H/vault/threads/log/pay-talks.jsonl"' "attaching it copies no title into the log" \
  "$(cat "$H/vault/threads/log/pay-talks.jsonl")"

# a never line added later: the record of a session started elsewhere loses its title too
SF=bbbbbbbb-0000-4000-8000-000000000003
TF="$CONV/$SF.jsonl"
N3="$TMP/never-later"; mkdir -p "$N3"
$PY - "$TF" "$SF" "$N3" <<'PY'
import json, sys
TF, SF, N3 = sys.argv[1:4]
rows = [{"type": "user", "timestamp": "2026-12-03T10:00:00.000Z", "uuid": "f-1", "promptSource": "typed", "sessionId": SF,
         "message": {"role": "user", "content": "x"}},
        {"type": "assistant", "timestamp": "2026-12-03T10:00:05.000Z", "sessionId": SF, "message": {"id": "f1",
         "model": "claude-x", "usage": {"input_tokens": 1, "output_tokens": 1}, "content": [
             {"type": "tool_use", "id": "tf1", "name": "Write", "input": {"file_path": N3 + "/plan.md"}}]}},
        {"type": "ai-title", "aiTitle": "Plan for the later folder", "sessionId": SF}]
open(TF, "w", encoding="utf-8", newline="\n").write("".join(json.dumps(r) + "\n" for r in rows))
PY
hook "$P" session-start "$(pl "$SF" "$P" "$TF")" >/dev/null
t '[ "$(jget "$(sess "$H" "$SF").json" "d[\"title\"]")" = "Plan for the later folder" ]' "before the never line the title is kept"
th "$H" scope never "$N3" --by person >/dev/null
t '[ "$(jget "$(sess "$H" "$SF").json" "d[\"title\"], d[\"never_seen\"]")" = "('"'"''"'"', True)" ]' \
  "scope never blanks the title of a record that wrote there" "$(cat "$(sess "$H" "$SF").json")"
$PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import kit_registry as kr, record; record.fold(sys.argv[2], kr.load_conf(sys.argv[2]), sys.argv[3])' "$TOOLS" "$H" "$SF"
t '[ "$(jget "$(sess "$H" "$SF").json" "d[\"title\"], d[\"never_seen\"]")" = "('"'"''"'"', True)" ]' \
  "a later fold does not bring the title back" "$(cat "$(sess "$H" "$SF").json")"

# ===== 4. copied lines of an earlier session ========================================================================
SO=bbbbbbbb-0000-4000-8000-000000000004
SR=bbbbbbbb-0000-4000-8000-000000000005
TR="$CONV/$SR.jsonl"
$PY - "$TR" "$SO" "$SR" "$P" <<'PY'
import json, os, sys
TR, SO, SR, P = sys.argv[1:5]
def a(sid, mid, out, path=None):
    content = [{"type": "tool_use", "id": "t" + mid, "name": "Write", "input": {"file_path": path}}] if path else []
    return {"type": "assistant", "timestamp": "2026-12-03T09:00:00.000Z", "sessionId": sid,
            "message": {"id": mid, "model": "claude-x", "usage": {"input_tokens": 1, "output_tokens": out}, "content": content}}
rows = [{"type": "user", "timestamp": "2026-12-03T09:00:00.000Z", "uuid": "o-1", "promptSource": "typed", "sessionId": SO,
         "message": {"role": "user", "content": "old"}},
        a(SO, "old1", 1000, P + "/work/old-file.md"), a(SO, "old2", 2000),
        {"type": "ai-title", "aiTitle": "The earlier session", "sessionId": SO},
        {"type": "user", "timestamp": "2026-12-03T11:00:00.000Z", "uuid": "r-1", "promptSource": "typed", "sessionId": SR,
         "message": {"role": "user", "content": "new"}},
        a(SR, "new1", 7, P + "/work/new-file.md"),
        {"type": "ai-title", "aiTitle": "The resumed session", "sessionId": SR}]
open(TR, "w", encoding="utf-8", newline="\n").write("".join(json.dumps(r) + "\n" for r in rows))
sub = TR[:-6] + "/subagents"
os.makedirs(sub, exist_ok=True)
open(sub + "/agent-old.jsonl", "w", encoding="utf-8", newline="\n").write(json.dumps(a(SO, "oldag", 500)) + "\n")
open(sub + "/agent-new.jsonl", "w", encoding="utf-8", newline="\n").write(json.dumps(a(SR, "newag", 3)) + "\n")
PY
hook "$P" session-start "$(pl "$SR" "$P" "$TR")" >/dev/null
$PY -c 'import sys; sys.path.insert(0, sys.argv[1]); import kit_registry as kr, record; record.fold(sys.argv[2], kr.load_conf(sys.argv[2]), sys.argv[3])' "$TOOLS" "$H" "$SR"
t '[ "$(jget "$(sess "$H" "$SR").json" "d[\"usage\"][\"main\"][\"claude-x\"][\"output\"], d[\"usage\"][\"agents\"][\"claude-x\"][\"output\"], d[\"usage\"][\"messages\"]")" = "(7, 3, 2)" ]' \
  "lines that carry another session's id are not counted, in the main file nor in an agent file" "$(cat "$(sess "$H" "$SR").json")"
$PY -c 'import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
sys.exit(0 if [k.rsplit("/", 1)[-1] for k in d["files"]] == ["new-file.md"] and d["turns"] == 1
         and d["title"] == "The resumed session" else 1)' "$(sess "$H" "$SR").json" \
  && ok "nor their files, turns or title" || bad "nor their files, turns or title" "$(cat "$(sess "$H" "$SR").json")"

# ===== 5. an hg folder that is itself left out ======================================================================
H2="$TMP/second"
hg setup --personal --new --root "$H2" --language en >/dev/null
th "$H" scope exclude "$H2" --by person >/dev/null
S2=bbbbbbbb-0000-4000-8000-000000000006
out="$(hook "$H2" session-start "$(pl "$S2" "$H2")")"
t '! has "$out" "$RULE"' "an hg folder on the exclude list gets no thread rule" "$out"
mkdir -p "$H2/vault/wiki"; printf '# p\n' > "$H2/vault/wiki/p.md"
hook "$H2" guard-write "$(wpl "$S2" "$H2" "$H2/vault/wiki/p.md" tw1)" >/dev/null
t '[ ! -e "$H2/.gateway/history/index.jsonl" ] && [ ! -e "$(sess "$H2" "$S2").events.jsonl" ]' \
  "and saves no earlier version of a page" "$(ls -R "$H2/.gateway" 2>&1)"

# ===== 6. the page scan at a session's end ==========================================================================
S6=bbbbbbbb-0000-4000-8000-000000000007
hook "$H" session-start "$(pl "$S6" "$H")" >/dev/null
hook "$H" stop "$(pl "$S6" "$H")" >/dev/null   # throttled: within threads.usageEveryMinutes of the start fold
printf '# by a shell\n' > "$H/vault/wiki/by-shell.md"
hook "$H" journal '{"session_id":"'"$S6"'","reason":"prompt_input_exit","cwd":"'"$H"'"}' >/dev/null
t '[ "$(jget "$(sess "$H" "$S6").json" "d[\"files\"].get(\"vault/wiki/by-shell.md\", {}).get(\"via\"), bool(d[\"ended\"])")" = "(['"'"'mtime'"'"'], True)" ]' \
  "a page changed through the shell after a throttled Stop is found at the session's end, which stays ended" \
  "$(cat "$(sess "$H" "$S6").json")"
t '! has "$(jget "$(sess "$H" "$S6").json" "sorted(d[\"files\"])")" "vault/wiki/TAGS.md"' \
  "pages older than the session's start are not taken" "$(jget "$(sess "$H" "$S6").json" "sorted(d[\"files\"])")"

# ===== 7. hg-tool with a Windows-form PWD and no CLAUDE_PROJECT_DIR =================================================
if [ "$WIN" = 1 ] && command -v timeout >/dev/null 2>&1; then
  W="$TMP/plain"; mkdir -p "$W"
  out="$(cd "$W" && env -u CLAUDE_PROJECT_DIR PWD="$(cygpath -m "$W")" timeout 30 bash "$HG_TOOL" thread scope show 2>&1)"; rc=$?
  t '[ $rc -ne 124 ]' "hg-tool ends with PWD in the form C:/x outside any repository" "rc=$rc $out"
else
  echo "n/a  - a Windows-form PWD: not Windows or no timeout"
fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]

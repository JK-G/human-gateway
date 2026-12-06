#!/usr/bin/env bash
# test-thread-e2e.sh - the thread packages working together, through the real hooks and commands only: a session
# starts in a personal folder, a page is edited through the write guard, the session finds no thread and creates
# one, logs the change with --made, the person undoes it and the page comes back, today-data and DASHBOARD.md show
# the thread, brief and start print a working package, and a session started from the thread is attached to it.
# Self-contained, no network, no model. Exit nonzero on failure.

set -u
. "$(cd "$(dirname "$0")/.." && pwd)/lib.sh"
PLUGIN="$REPO_ROOT/plugins/hg"
TMP="$(temp_dir hg-thread-e2e)"
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_PROJECT_DIR OneDrive OneDriveCommercial OneDriveConsumer
# A suite is often run from inside a Claude Code session: nothing of that session may leak into it.
unset CLAUDE_CODE_SESSION_ID HG_SESSION_ID HG_HOME CLAUDE_ENV_FILE
export CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ATTENDED=1
export KIT_TODAY=2026-12-03
export CLAUDE_PLUGIN_DATA="$TMP/data"
export HG_RECORD_DATA="$TMP/record"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "ok   - $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
t()    { if eval "$1"; then ok "$2"; else bad "$2" "${3:-}"; fi; }
has()  { printf '%s' "$1" | grep -qF -- "$2"; }
field() { printf '%s\n' "$1" | grep "^$2	" | head -n 1 | cut -f"$3"; }
mkdir -p "$TMP/record"

H="$TMP/notes"
hg setup --personal --new --root "$H" --language en >/dev/null
t '[ -f "$H/.claude/hg.json" ]' "the fixture folder is an hg folder"
SID="aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
PAGE_REL="wiki/concepts/acme-notes.md"
PAGE="$H/vault/$PAGE_REL"
mkdir -p "$H/vault/wiki/concepts"
printf -- '---\ntype: concept\ntitle: Acme Notes\nproject: cross\ntemporal: living\nstatus: active\nlast_verified: 2026-12-01\nsources: []\naliases: []\nsummary: How Acme Notes are kept.\n---\n# Acme Notes\n\nThe first version.\n' > "$PAGE"
ORIGINAL="$(cat "$PAGE")"

# The conversation file of the session: one typed prompt, one answer that edits the page, repeated as Claude Code
# writes it, and a title. Only the fields the recorder reads.
TRANSCRIPT="$TMP/conv/$SID.jsonl"
mkdir -p "$TMP/conv"
{
  printf '{"type":"user","uuid":"u1","timestamp":"2026-12-03T11:00:00Z","entrypoint":"cli","promptSource":"typed","message":{"role":"user","content":"x"}}\n'
  printf '{"type":"assistant","timestamp":"2026-12-03T11:00:05Z","message":{"id":"msg_1","model":"claude-test-1","usage":{"input_tokens":100,"cache_creation_input_tokens":20,"cache_read_input_tokens":300,"output_tokens":7},"content":[{"type":"text","text":"x"}]}}\n'
  printf '{"type":"assistant","timestamp":"2026-12-03T11:00:06Z","message":{"id":"msg_1","model":"claude-test-1","usage":{"input_tokens":100,"cache_creation_input_tokens":20,"cache_read_input_tokens":300,"output_tokens":40},"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"%s"}}]}}\n' "$PAGE"
  printf '{"type":"ai-title","aiTitle":"Acme Notes summary"}\n'
} > "$TRANSCRIPT"

payload() {  # payload <event> [session]: a hook payload of this session
  printf '{"session_id":%s,"transcript_path":%s,"cwd":%s,"hook_event_name":%s,"source":"startup","permission_mode":"default"}' \
    "$(json_str "${2:-$SID}")" "$(json_str "$TRANSCRIPT")" "$(json_str "$H")" "$(json_str "$1")"
}
th() { (cd "$H" && CLAUDE_PROJECT_DIR="$H" CLAUDE_CODE_SESSION_ID="$SID" hg thread "$@"); }
words() { $PY -c 'import sys; sys.stdout.reconfigure(encoding="utf-8"); sys.path.insert(0, sys.argv[1]); import thread_base as tb; print(tb.TEXT[False][sys.argv[2]].format(**dict(a.split("=", 1) for a in sys.argv[3:])))' "$PLUGIN/tools" "$@" | tr -d '\r'; }

# --- 1. the session starts -------------------------------------------------------------------------------------
out="$(payload SessionStart | CLAUDE_PROJECT_DIR="$H" hg session-start)"; rc=$?
t '[ "$rc" -eq 0 ]' "session-start exits 0 with a payload"
t '[ "$(printf "%s" "$out" | grep -cF -- "- Threads: a thread is")" -eq 1 ]' "the session rules hold the thread rule once" "$out"
t '[ -f "$H/.gateway/sessions/$SID.json" ] && [ -f "$H/.gateway/sessions/open/$SID" ]' "the session has a record and an open marker"

# --- 2. a page is edited through the write guard ---------------------------------------------------------------
out="$(printf '{"session_id":%s,"tool_name":"Edit","tool_use_id":"toolu_e2e1","tool_input":{"file_path":%s},"cwd":%s}' \
  "$(json_str "$SID")" "$(json_str "$PAGE")" "$(json_str "$H")" | CLAUDE_PROJECT_DIR="$H" hg guard-write 2>&1)"; rc=$?
t '[ "$rc" -eq 0 ] && [ -z "$out" ]' "the write guard allows the page edit silently" "rc=$rc $out"
t 'grep -q "\"session\": *\"$SID\"" "$H/.gateway/history/index.jsonl"' "the earlier version of the page is saved for this session"
t 'grep -q "\"e\": *\"touch\"" "$H/.gateway/sessions/$SID.events.jsonl"' "the session's event file records the write"
sed 's/The first version./The second version./' "$PAGE" > "$PAGE.tmp" && mv "$PAGE.tmp" "$PAGE"

# --- 3. no thread yet: find, then new ------------------------------------------------------------------------
out="$(th find 'Acme Notes' --page "$PAGE_REL")"
t '[ "$(field "$out" verdict 2)" = "none" ]' "find has no thread for the topic yet" "$out"
out="$(th new 'Acme Notes')"; rc=$?
TID="$(field "$out" thread 2)"
t '[ "$rc" -eq 0 ] && [ "$TID" = "acme-notes" ]' "new creates the thread acme-notes" "$out"
t 'has "$out" "say	$(words W1 title="Acme Notes")"' "new says W1 word for word" "$out"
t '[ -f "$H/vault/threads/acme-notes.md" ] && [ -f "$H/vault/threads/log/acme-notes.jsonl" ]' "the card and its log exist"
t 'git -C "$H" check-ignore -q vault/threads/acme-notes.md' "git ignores the card"

# --- 4. the change is logged with --made -----------------------------------------------------------------------
out="$(th log acme-notes 'Rewrote the first line of the Acme Notes page.' --made "$PAGE_REL")"; rc=$?
EID="$(field "$out" event 2)"
t '[ "$rc" -eq 0 ] && [ -n "$EID" ]' "log writes a note event" "$out"
t '! has "$out" "unlogged_page"' "after the log no page of the session is unlogged" "$out"
t 'grep -q "\"change\": *\"edited\"" "$H/vault/threads/log/acme-notes.jsonl"' "the made link says edited, with an earlier version"
out="$(th find 'Acme Notes')"
t '[ "$(field "$out" verdict 2)" = "one" ]' "find now names the one thread" "$out"
out="$(th find --page "$PAGE_REL")"
t 'has "$(field "$out" candidate 4)" "page"' "find by the page alone reaches the thread" "$out"

# --- 5. undo restores the page -----------------------------------------------------------------------------------
out="$(th undo "$EID")"; rc=$?
t '[ "$rc" -eq 1 ] && has "$out" "refused	person"' "undo without --by person is refused" "$out"
out="$(th undo "$EID" --by person)"; rc=$?
t '[ "$rc" -eq 0 ] && has "$out" "would	restore	$PAGE_REL" && has "$out" "confirm	$EID"' "undo first asks before it restores the page" "$out"
t 'grep -q "The second version." "$PAGE"' "nothing changed before the yes"
out="$(th undo "$EID" --by person --yes)"; rc=$?
t '[ "$rc" -eq 0 ] && has "$out" "undone	$EID"' "undo with --yes is done" "$out"
t '[ "$(cat "$PAGE")" = "$ORIGINAL" ]' "the page is back byte for byte" "$(cat "$PAGE")"
t 'has "$out" "say	$(words U5 page="Acme Notes")"' "undo says U5" "$out"
t 'grep -q "\"op\": *\"restore\"" "$H/vault/log.jsonl"' "the tracked log has one restore line"
t '! grep -q "threads/" "$H/vault/log.jsonl" && ! grep -q "$EID" "$H/vault/log.jsonl"' "nothing of the thread reaches the tracked log"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg page-status "$PAGE_REL")"
t '[ "$(field "$out" status 3)" = "active" ]' "page-status still calls the page active" "$out"

# --- 6. the Stop hook: usage, the record, the dashboard ----------------------------------------------------------
# The next day, so that the transcript read at Stop is not held back by threads.usageEveryMinutes.
out="$(payload Stop | KIT_TODAY=2026-12-04 CLAUDE_PROJECT_DIR="$H" hg stop 2>&1)"; rc=$?
t '[ "$rc" -eq 0 ] && [ -z "$out" ]' "stop prints nothing and exits 0" "rc=$rc $out"
rec="$H/.gateway/sessions/$SID.json"
vals="$($PY -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); u=r["usage"]["main"].get("claude-test-1",{}); print(r["kind"], r["title"], u.get("output"), u.get("messages"), r["turns"], ",".join(r["threads"]))' "$rec" | tr -d '\r')"
t '[ "$vals" = "interactive Acme Notes summary 40 1 1 acme-notes" ]' "the record holds kind, title, deduped counters, one turn and the thread" "$vals"
t '[ -s "$H/.gateway/sessions/$SID.usage.jsonl" ]' "the raw usage rows are kept per session"
t 'grep -q "^## Threads" "$H/DASHBOARD.md" && grep -q "\[Acme Notes\](vault/threads/acme-notes.md)" "$H/DASHBOARD.md"' "DASHBOARD.md lists the thread with a link to its card" "$(cat "$H/DASHBOARD.md")"
out="$(cd "$H" && CLAUDE_PROJECT_DIR="$H" hg today-data)"
vals="$(printf '%s' "$out" | $PY -c 'import json,sys; d=json.loads(sys.stdin.buffer.read().decode("utf-8"))["threads"]; print(d["open"], d["latest"][0]["id"], d["no_thread_count"])' | tr -d '\r')"
t '[ "$vals" = "1 acme-notes 0" ]' "today-data shows one open thread and no session waiting" "$vals"
out="$(th sessions --json)"
t 'has "$out" "$SID" && ! has "$out" "\"usage\""' "sessions --json lists the session and no token numbers" "$out"

# --- 7. brief and start ------------------------------------------------------------------------------------------
out="$(th brief acme-notes)"; rc=$?
t '[ "$rc" -eq 0 ] && [ "$(printf "%s\n" "$out" | head -n 1 | tr -d "\r")" = "# Thread: Acme Notes (acme-notes)" ]' "brief starts with the thread's head" "$out"
t 'has "$out" "person undo: $(words Z1 event="$EID")" && ! has "$out" "Rewrote the first line" && [ "${#out}" -le 9000 ]' "brief shows the undo and leaves the undone entry out" "$out"
NEW="12345678-1234-4234-8234-123456789abc"
out="$(KIT_UUID="$NEW" th start acme-notes)"; rc=$?
file="$(field "$out" file 2)"; cmd="$(field "$out" command 2)"; link="$(field "$out" link 2)"
t '[ "$rc" -eq 0 ] && [ "$(field "$out" session 2)" = "$NEW" ] && [ -f "$file" ]' "start prints the new session and writes its start file" "$out"
t '[ "$cmd" = "claude --session-id $NEW --append-system-prompt-file \"$file\" -n \"acme-notes\"" ]' "the command starts claude with the start file" "$cmd"
t 'has "$link" "claude-cli://open?cwd=" && has "$link" "&q="' "the link opens a terminal with the prompt filled" "$link"
t 'grep -qF "hg-tool thread brief acme-notes" "$file" && ! grep -q "Rewrote" "$file"' "the start file points to the live brief and copies no entry"
t '[ -f "$H/.gateway/sessions/$NEW.json" ]' "start writes a planned record"

# --- 8. the session started from the thread is attached at its start -----------------------------------------
out="$(payload SessionStart "$NEW" | CLAUDE_PROJECT_DIR="$H" hg session-start)"
t 'has "$out" "- acme-notes: Acme Notes"' "the next session start lists the live thread" "$out"
t 'grep -q "\"op\": *\"attach\"" "$H/vault/threads/log/acme-notes.jsonl" && grep -q "$NEW" "$H/vault/threads/log/acme-notes.jsonl"' "the planned session is attached to its thread by the start hook"

echo "thread-e2e: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]

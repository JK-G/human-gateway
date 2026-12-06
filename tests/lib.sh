# tests/lib.sh - shared helpers for the test scripts. Source it first.
#
# Git Bash rewrites path-like arguments for native programs. Tests use forward-slash Windows
# paths (C:/x) on Windows, so that rewriting is switched off and every path is passed as it is.

export MSYS2_ARG_CONV_EXCL='*'

# A suite never reads the terminal. Hook tools read their payload from stdin, so a suite started with an
# open stdin (an agent's shell, a background job) would wait for ever; a test that sends a payload pipes it.
exec </dev/null

native_path() {  # C:/x on Windows, unchanged elsewhere
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

temp_dir() {  # temp_dir <prefix>: a new temp folder in the native path form, as the tools print it
  local base="${TMPDIR:-/tmp}" d   # macOS sets TMPDIR with a trailing slash; a // in the path would not match what the tools print
  d="$(mktemp -d "${base%/}/$1.XXXXXX")" || return 1
  d="$(cd "$d" && pwd -P)"         # macOS: /var is a link to /private/var, and a tool's own folder is the resolved one
  # Windows: TEMP can hold an 8.3 short name (RUNNER~1 on CI); the tools print the long one.
  if command -v cygpath >/dev/null 2>&1; then cygpath -m -l "$d"; else printf '%s' "$d"; fi
}

# Which folders this computer records in threads lives in HG_RECORD_DATA (bin/hg-tool falls back to ~/.cache/hg).
# A suite never reads or writes the person's own: unless run-all.sh gave one, it is a folder that does not exist.
if [ -z "${HG_RECORD_DATA:-}" ]; then
  _hg_tmp="${TMPDIR:-/tmp}"
  export HG_RECORD_DATA="$(native_path "${_hg_tmp%/}")/hg-record.$$"
  unset _hg_tmp
fi

REPO_ROOT="$(native_path "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)")"
HG_TOOL="$REPO_ROOT/plugins/hg/bin/hg-tool"
hg() { bash "$HG_TOOL" "$@"; }
PY="$(hg python-cmd)"

json_str() {  # json_str <value>: a JSON string literal, built without jq
  local s="$1"
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"; s="${s//$'\t'/\\t}"
  printf '"%s"' "$s"
}

jtrue() {  # echo '{...}' | jtrue '<python expression on d>': exit 0 when true
  $PY -c 'import json,sys; d=json.loads(sys.stdin.read()); sys.exit(0 if eval(sys.argv[1]) else 1)' "$1" 2>/dev/null
}

jedit() {  # jedit <in> <out> '<python statements on d>'
  $PY -c 'import json,sys
d=json.load(open(sys.argv[1],encoding="utf-8"))
exec(sys.argv[3])
json.dump(d,open(sys.argv[2],"w",encoding="utf-8"),ensure_ascii=False)' "$1" "$2" "$3"
}

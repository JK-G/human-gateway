# record-gate.sh - sourced by bin/hg-tool for a hook outside an hg folder, when this computer has a scope file.
#
# Decides in bash builtins only (no subshell, no other program: each start costs tens of milliseconds on Windows)
# whether the session of this folder is recorded in the person's threads, and what the hook has to do:
#   not recorded (a never or exclude line matches, no home, or neither mode all, a link line nor home matches),
#   or a guard / dashboard hook                       -> exit 0
#   session-start                                     -> record.py hook start
#   stop, Python started for this folder < 600 s ago  -> exit 0
#   stop                                              -> record.py hook stop
#   journal (SessionEnd)                              -> record.py hook end
# To run Python it sets cmd=record-hook and exports HG_RECORD_EVENT, HG_HOME and HG_RECORD_ROOT (the folder).
#
# Reads cmd, ROOT and HG_RECORD_DATA. The scope file is written only by hg-tool thread scope, with its folders
# already normalized: forward slashes, d:/x for /d/x, no trailing slash. A line matches when ROOT is the folder or
# lies inside it; a value that ends in * matches every folder whose path starts with what stands before the star.
# On Windows (msys, cygwin) and macOS (darwin) the comparison ignores case. Bash 3.2 compatible.

_hg_r="${ROOT//\\//}"
_hg_nocase=0; _hg_lc=0
case "${OSTYPE:-}" in
  msys*|cygwin*)
    case "$_hg_r" in
      /[A-Za-z]) _hg_r="${_hg_r:1:1}:" ;;
      /[A-Za-z]/*) _hg_r="${_hg_r:1:1}:${_hg_r:2}" ;;
    esac
    ;;
esac
case "${OSTYPE:-}" in
  msys*|cygwin*|darwin*)
    if ! shopt -q nocasematch; then shopt -s nocasematch; _hg_nocase=1; fi
    # The scope file holds lower case paths (Python lowers non-ASCII letters too, L with stroke included), and
    # nocasematch folds only ASCII under a C locale: compare under a UTF-8 one, restored by _hg_done.
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
      *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) ;;
      *) _hg_lc_set="${LC_ALL+1}"; _hg_lc_old="${LC_ALL-}"; _hg_lc=1; LC_ALL=C.UTF-8 ;;
    esac
    ;;
esac
case "$_hg_r" in
  ?*/) _hg_r="${_hg_r%/}" ;;
esac

_hg_done() {  # leave the shell as it was found
  [ "$_hg_nocase" = 1 ] && shopt -u nocasematch
  if [ "$_hg_lc" = 1 ]; then
    if [ "$_hg_lc_set" = 1 ]; then LC_ALL="$_hg_lc_old"; else unset LC_ALL; fi
  fi
  unset -f _hg_match _hg_done
}

_hg_match() {  # _hg_match <scope value>: 0 when the folder is the value or lies inside it
  case "$1" in
    *\*) case "$_hg_r" in "${1%\*}"*) return 0 ;; esac ;;
    *) case "$_hg_r/" in "$1"/*) return 0 ;; esac ;;
  esac
  return 1
}

_hg_mode=""; _hg_home=""; _hg_link=0; _hg_line=""
while IFS= read -r _hg_line || [ -n "$_hg_line" ]; do
  _hg_line="${_hg_line%$'\r'}"
  _hg_tag="${_hg_line%% *}"
  _hg_val="${_hg_line#* }"
  if [ "$_hg_tag" = "$_hg_line" ] || [ -z "$_hg_val" ]; then
    _hg_line=""
    continue
  fi
  case "$_hg_tag" in
    never|exclude) if _hg_match "$_hg_val"; then _hg_done; exit 0; fi ;;
    link) if _hg_match "$_hg_val"; then _hg_link=1; fi ;;
    home) _hg_home="$_hg_val" ;;
    mode) _hg_mode="$_hg_val" ;;
  esac
  _hg_line=""
done < "$HG_RECORD_DATA/record-scope"

if [ -z "$_hg_home" ]; then _hg_done; exit 0; fi
if [ "$_hg_mode" = all ]; then
  :
elif [ "$_hg_mode" = linked ] && [ "$_hg_link" = 1 ]; then
  :
elif _hg_match "$_hg_home"; then
  :
else
  _hg_done; exit 0
fi

case "$cmd" in
  session-start) HG_RECORD_EVENT=start ;;
  journal) HG_RECORD_EVENT=end ;;
  stop)
    HG_RECORD_EVENT=stop
    _hg_now=""
    printf -v _hg_now '%(%s)T' -1 2>/dev/null   # bash 4.2 and later; on bash 3.2 there is no throttle
    case "$_hg_now" in ''|*[!0-9]*) _hg_now="" ;; esac
    if [ -n "$_hg_now" ]; then
      _hg_beat="$HG_RECORD_DATA/beat/${_hg_r//[!A-Za-z0-9]/-}"
      _hg_last=""
      if [ -f "$_hg_beat" ]; then IFS= read -r _hg_last < "$_hg_beat"; fi
      case "$_hg_last" in ''|*[!0-9]*) _hg_last=0 ;; esac
      _hg_every="${HG_BEAT_SECONDS:-600}"
      case "$_hg_every" in ''|*[!0-9]*) _hg_every=600 ;; esac
      if [ $((_hg_now - _hg_last)) -lt "$_hg_every" ]; then _hg_done; exit 0; fi
      # The folder beat/ is made by record.py; until then the write fails quietly and the next stop starts Python.
      printf '%s\n' "$_hg_now" 2>/dev/null > "$_hg_beat"
    fi
    ;;
  *) _hg_done; exit 0 ;;   # guard-write, guard-bash, guard-ps, dashboard: no hg rule applies here
esac

_hg_done
cmd=record-hook
export HG_RECORD_EVENT
export HG_HOME="$_hg_home"
export HG_RECORD_ROOT="$ROOT"

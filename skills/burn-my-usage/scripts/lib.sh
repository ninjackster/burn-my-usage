# Shared by the burn-my-usage scripts. Source it; don't run it.
# Works on bash 3.2 (macOS), Linux and Git Bash on Windows.

BMU_HOME=${BURN_MY_USAGE_HOME:-$HOME/.burn-my-usage}
# On Windows, keep the home in C:/... form. git and Node are native programs, and Git Bash
# doesn't convert a /c/Users/... path with an apostrophe in it for them: git then made item
# worktrees under C:\tmp or C:\c\Users instead of the burn home.
case "$BMU_HOME" in
  /*) command -v cygpath >/dev/null 2>&1 && BMU_HOME=$(cygpath -m "$BMU_HOME") ;;
esac
BMU_HOST=${BMU_HOST:-claude-code}

valid_host() {
  case "$BMU_HOST" in claude-code|codex) return 0 ;; *) return 1 ;; esac
}

marker_dir() {
  if [ "$BMU_HOST" = codex ]; then printf '%s\n' "$BMU_HOME/active/codex"; else printf '%s\n' "$BMU_HOME/active"; fi
}

# A path that Claude's Read and Write tools accept. On Windows that is C:/Users/x, not the
# /c/Users/x that Git Bash prints.
native_path() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -m "$1"
  else
    printf '%s\n' "$1"
  fi
}

# The first "key: value" line in config.md (a leading "- " is allowed), without any trailing
# "# comment". Prints the default when the key is missing or its value is blank, which
# includes a line holding only a comment ("inbox_page:   # ..."), as the template ships them.
config_value() {
  local v=""
  if [ -f "$BMU_HOME/config.md" ]; then
    v=$(sed -n "s/^[[:space:]]*[-*]\{0,1\}[[:space:]]*$1:[[:space:]]*//p" "$BMU_HOME/config.md" |
      head -n 1 | sed 's/^#.*$//; s/[[:space:]]#.*$//; s/[[:space:]]*$//; s/^`//; s/`$//')
  fi
  printf '%s\n' "${v:-${2:-}}"
}

# The folders in roots.txt, one per line: comments, surrounding spaces, a trailing slash and a
# leading ~ handled the way guard.sh reads them. Every script reads the file through this, so a
# line one of them accepts can't be refused by another halfway through a run.
read_roots() {
  local r
  [ -f "$BMU_HOME/roots.txt" ] || return 0
  while IFS= read -r r || [ -n "$r" ]; do
    # A comment starts the line or follows a space, so a folder named c# keeps its name.
    case "$r" in "#"*) continue ;; *[[:space:]]"#"*) r=${r%%[[:space:]]"#"*} ;; esac
    r=${r%$'\r'}
    r=${r#"${r%%[![:space:]]*}"}
    r=${r%"${r##*[![:space:]]}"}
    case "$r" in "~"/*) r="$HOME/${r#\~/}" ;; esac
    case "$r" in
      / | [A-Za-z]:[\\/]) ;;
      */) r=${r%/} ;;
    esac
    case "$r" in /* | [A-Za-z]:[\\/]*) printf '%s\n' "$r" ;; esac
  done <"$BMU_HOME/roots.txt"
}

# REPLY = the epoch second for the next HH:MM (24-hour, local) after now, or "" when the value
# isn't a time. Plain arithmetic, because BSD and GNU date parse times differently.
next_clock_time() {
  local now at
  REPLY=""
  [[ $1 =~ ^([01]?[0-9]|2[0-3]):([0-5][0-9])$ ]] || return 1
  at=$(( 10#${BASH_REMATCH[1]} * 3600 + 10#${BASH_REMATCH[2]} * 60 ))
  now=$(date '+%s %H %M %S')
  set -- $now
  at=$(( at - (10#$2 * 3600 + 10#$3 * 60 + 10#$4) ))
  [ "$at" -gt 0 ] || at=$((at + 86400))
  at=$(($1 + at))
  # The clocks may change before then, which makes that day an hour longer or shorter.
  now=$(date -r "$at" '+%H %M' 2>/dev/null || date -d "@$at" '+%H %M' 2>/dev/null) || now=""
  if [ -n "$now" ]; then
    set -- $now
    case $(( (10#${BASH_REMATCH[1]} * 60 + 10#${BASH_REMATCH[2]} - 10#$1 * 60 - 10#$2 + 1440) % 1440 )) in
      60) at=$((at + 3600)) ;;
      1380) at=$((at - 3600)) ;;
    esac
  fi
  REPLY=$at
}

# BURN IT ALL (burn-it-all.sh) lasts for one run. A sandboxed run can't delete the user's arm, so
# a spent one is noted beside it; a later one, typed after the note, counts again.
armed() {
  local arm="$BMU_HOME/burn-it-all/$1" spent="$BMU_HOME/arm-spent/$1"
  [ -f "$arm" ] || return 1
  [ ! -f "$spent" ] || [ "$arm" -nt "$spent" ]
}
disarm() {
  [ -f "$BMU_HOME/burn-it-all/$1" ] || return 0
  rm -f "$BMU_HOME/burn-it-all/$1" 2>/dev/null && return 0
  mkdir -p "$BMU_HOME/arm-spent" && : >"$BMU_HOME/arm-spent/$1"
}

# A last-night run (./burn run --last-night): the launcher, which only the user starts, arms the
# session like BURN IT ALL and writes when the week resets as a second line. REPLY = that time.
# The run can't change the file, so it can't move the time either.
LAST_NIGHT_MARGIN=900 # seconds before the reset that such a run stops
last_night() { # session
  REPLY=""
  valid_session "$1" && armed "$1" || return 1
  REPLY=$(sed -n 's/^last-night \([0-9][0-9]*\)$/\1/p' "$BMU_HOME/burn-it-all/$1" 2>/dev/null | head -n 1)
  [ -n "$REPLY" ]
}

valid_session() {
  case "$1" in
    "" | *[!A-Za-z0-9_-]*) return 1 ;;
  esac
  return 0
}

# The session ids to mark, one per line: the one passed in (the skill's ${CLAUDE_SESSION_ID})
# and CLAUDE_CODE_SESSION_ID, which Claude Code sets for the Bash tool. They are normally the
# same. If they ever differ, both are marked, so the guard can't miss the session. An id that
# was passed but is malformed is an error, not a reason to fall back.
session_ids() {
  local a=${1:-${BMU_SESSION_ID:-}} b=""
  valid_host || return 1
  [ "$BMU_HOST" = claude-code ] && b=${CLAUDE_CODE_SESSION_ID:-}
  if [ -n "$a" ] && ! valid_session "$a"; then
    return 1
  fi
  valid_session "$b" || b=""
  [ -n "$a" ] && echo "$a"
  [ -n "$b" ] && [ "$b" != "$a" ] && echo "$b"
  [ -n "$a$b" ]
}

# Until-limit runs (start.sh --until-limit): no stop line; Claude Code's usage limit ends them.
# until_limit_run: does the run holding the lock have that mode? Claude Code only.
# limit_hit: if the usage limit has stopped that run, REPLY = when, in local time.
lock_ids() {
  [ -f "$BMU_HOME/run.lock/owner" ] && sed -n '3,$p' "$BMU_HOME/run.lock/owner"
}
until_limit_run() {
  local sid
  [ "$BMU_HOST" = claude-code ] || return 1
  for sid in $(lock_ids); do
    valid_session "$sid" || continue
    grep -qx 'mode until-limit' "$BMU_HOME/active/$sid" 2>/dev/null && return 0
  done
  return 1
}
# REPLY = the "deadline" epoch of the run holding the lock (stop_by in config.md), or "".
run_deadline() {
  local sid
  REPLY=""
  [ "$BMU_HOST" = claude-code ] || return 0
  for sid in $(lock_ids); do
    valid_session "$sid" || continue
    REPLY=$(sed -n 's/^deadline \([0-9][0-9]*\)$/\1/p' "$BMU_HOME/active/$sid" 2>/dev/null | head -n 1)
    [ -z "$REPLY" ] || return 0
  done
  return 0
}
limit_hit() {
  local sid
  REPLY=""
  for sid in $(lock_ids); do
    valid_session "$sid" || continue
    if [ -f "$BMU_HOME/limit-hit/$sid" ]; then
      REPLY=$(sed -n '2p' "$BMU_HOME/limit-hit/$sid")
      REPLY=${REPLY:-an unrecorded time}
      return 0
    fi
  done
  return 1
}

#!/usr/bin/env bash
# Starts a burn run: marks this session active (which switches the guard on for it), makes a
# run folder, and prints what the run needs to know.
#   bash start.sh <session id>
#   bash start.sh --until-limit <session id>
#        no stop line: the run works until Claude Code's usage limit stops it, then wraps up
#        on the next turn (until-limit.sh). For clients whose status line doesn't refresh.
#        default_mode: until-limit in config.md makes this the mode of a run started with
#        neither flag.
#   bash start.sh --run <session id>
#        a run with usage checks and the stop line, whatever default_mode says.
#   bash start.sh --paths      print the paths and what exists; change nothing (plan, status)
set -eu
. "$(dirname "$0")/lib.sh"

until_limit=0
checked=0
case "${1:-}" in
  --until-limit)
    until_limit=1
    shift
    if [ "$BMU_HOST" != claude-code ]; then
      echo 'ERROR: --until-limit needs Claude Code, whose StopFailure hook reports the usage limit' >&2
      exit 2
    fi
    ;;
  --run)
    checked=1
    shift
    ;;
esac

report_files() {
  for f in config.md INBOX.md wishlist.md recurring.md recurring-state.md lessons.md lessons-proposed.md roots.txt usage.json guard.log; do
    if [ -f "$BMU_HOME/$f" ]; then echo "HAS_${f%%.*}=yes"; else echo "HAS_${f%%.*}=no"; fi
  done
}

# Local time with its UTC offset. Not the zone name: Git Bash on Windows derives it from the
# Windows zone and can get it wrong (a daylight-time zone under its standard-time name); the offset is right.
local_time() { date '+%Y-%m-%d %H:%M (UTC%z)'; }

# Which code is running: the plugin version, and the commit when these scripts run from a git
# checkout. The same version number can cover different code between releases.
report_version() {
  local root v c
  root=$(cd "$(dirname "$0")/../../.." 2>/dev/null && pwd) || root=""
  v=""
  [ -n "$root" ] && [ -f "$root/.claude-plugin/plugin.json" ] &&
    v=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$root/.claude-plugin/plugin.json" | head -n 1)
  echo "VERSION=${v:-unknown}"
  # Only the plugin's own checkout: .git right at its root (a folder, or a file in a linked
  # worktree). Comparing paths fails where one folder has two spellings (/tmp and C:/...).
  if [ -n "$root" ] && [ -e "$root/.git" ] && c=$(git -C "$(native_path "$root")" rev-parse --short HEAD 2>/dev/null); then
    echo "COMMIT=$c"
  fi
}

if [ "${1:-}" = --paths ]; then
  if ! valid_host; then echo 'ERROR: invalid BMU_HOST' >&2; exit 2; fi
  echo "BURN_HOME=$(native_path "$BMU_HOME")"
  report_version
  echo "LOCAL_TIME=$(local_time)"
  report_files
  echo "DEFAULT_MODE=$(config_value default_mode run)"
  exit 0
fi

if ! ids=$(session_ids "${1:-}"); then
  echo "ERROR: pass the session id (letters, digits, - and _ only)" >&2
  exit 2
fi

# No config means setup hasn't run. Start nothing: no burn home, no run folder, no guard marker.
if [ ! -f "$BMU_HOME/config.md" ]; then
  echo "BURN_HOME=$(native_path "$BMU_HOME")"
  report_files
  echo "NO_CONFIG: nothing was started. Tell the user to run /burn-my-usage setup."
  exit 3
fi

# No usable roots.txt means the guard would refuse every repository edit (it fails closed),
# so the run could do nothing. Usually a hand-copied template or a sync conflict: refuse.
has_root=0
[ -z "$(read_roots)" ] || has_root=1
if [ "$has_root" = 0 ]; then
  echo "BURN_HOME=$(native_path "$BMU_HOME")"
  report_files
  echo "NO_ROOTS: nothing was started. roots.txt in the burn home needs at least one absolute"
  echo "repository folder, one per line. Tell the user to run /burn-my-usage setup."
  exit 3
fi

# The user's default for a run started with neither flag. Only they set it: a run can't edit
# config.md (the guard refuses). Anything it can't use means a run with usage checks, the
# cautious choice.
from_config=0
mode_note=""
if [ "$until_limit" = 0 ] && [ "$checked" = 0 ]; then
  default_mode=$(config_value default_mode run)
  case "$default_mode" in
    run) ;;
    until-limit)
      if [ "$BMU_HOST" = claude-code ]; then
        until_limit=1
        from_config=1
      else
        mode_note="DEFAULT_MODE_IGNORED: default_mode until-limit needs Claude Code; this is a run with usage checks."
      fi
      ;;
    *) mode_note="DEFAULT_MODE_IGNORED: default_mode in config.md is '$default_mode', not run or until-limit; this is a run with usage checks." ;;
  esac
fi

# stop_by: a clock time the run finishes by, so it leaves the 5-hour window for whatever the
# user has scheduled after it. A value that isn't a time starts nothing: the user believes a
# limit is set.
stop_by=$(config_value stop_by "")
deadline=""
if [ -n "$stop_by" ] && [ "$BMU_HOST" != claude-code ]; then
  echo "ERROR: stop_by in config.md works with Claude Code only, and would be ignored here. Clear it first. Nothing was started." >&2
  exit 2
elif [ -n "$stop_by" ]; then
  if ! next_clock_time "$stop_by"; then
    echo "ERROR: stop_by in config.md is '$stop_by'; it needs a 24-hour time such as 02:30. Nothing was started." >&2
    exit 2
  fi
  deadline=$REPLY
fi
# A last-night run stops before the weekly reset instead, whatever stop_by says.
last_night=0
for sid in $ids; do
  last_night "$sid" || continue
  [ -z "$(find "$BMU_HOME/burn-it-all/$sid" -mmin +60 2>/dev/null)" ] || continue
  if [ "$((REPLY - LAST_NIGHT_MARGIN))" -le "$(date +%s)" ]; then
    echo "ERROR: the week resets too soon for a last-night run, or has already. Nothing was started." >&2
    exit 2
  fi
  last_night=1
  deadline=$((REPLY - LAST_NIGHT_MARGIN))
done

primary=${ids%%
*}
# The cross-provider claim is creating run.lock/owner with noclobber, which opens the file
# with O_EXCL: of two starts at the same moment, exactly one creates it. mkdir alone is not a
# claim: uutils mkdir, Ubuntu's default from 26.04, can report success to both of two
# simultaneous calls. Never infer that an old claim is abandoned.
other_run() {
  owner=$(sed -n '2p' "$BMU_HOME/run.lock/owner" 2>/dev/null || true)
  echo "OTHER_RUN_ACTIVE= ${owner:-unknown}"
  exit 4
}
mkdir "$BMU_HOME/run.lock" 2>/dev/null || other_run
if ! (set -C; printf '%s\n%s\n%s\n' "$BMU_HOST" "$primary" "$ids" >"$BMU_HOME/run.lock/owner") 2>/dev/null; then
  [ ! -f "$BMU_HOME/run.lock/owner" ] || other_run
  # Not a lost claim: the file couldn't be written. rmdir removes the folder only while it is
  # empty, so it never takes away a claim another start has made.
  rmdir "$BMU_HOME/run.lock" 2>/dev/null || true
  echo "ERROR: could not write $(native_path "$BMU_HOME")/run.lock/owner; nothing was started" >&2
  exit 1
fi
claimed=1
markers=""
run_dir=""
cleanup_failed_start() {
  [ "$claimed" = 1 ] || return 0
  if [ -n "$markers" ]; then
    for sid in $ids; do rm -f "$markers/$sid"; done
  fi
  [ -z "$run_dir" ] || rmdir "$run_dir" 2>/dev/null || true
  rm -f "$BMU_HOME/run.lock/owner"
  rmdir "$BMU_HOME/run.lock" 2>/dev/null || true
}
trap cleanup_failed_start EXIT
# Existing legacy markers also block a new run; they may belong to an older version.
existing=$(find "$BMU_HOME/active" -type f -print 2>/dev/null | head -n 1 || true)
if [ -n "$existing" ]; then
  rm -f "$BMU_HOME/run.lock/owner"
  rmdir "$BMU_HOME/run.lock"
  claimed=0
  echo "OTHER_RUN_ACTIVE= $(basename "$existing")"
  exit 4
fi
markers=$(marker_dir)
mkdir -p "$markers" "$BMU_HOME/runs"
# Answers saved from the inbox page by an earlier run are stale: the user may have changed or
# withdrawn them since, and a resumed session keeps its id. Only what this run saves counts
# as an approval (guard.sh, page_merge_approved), so a run never starts with any on disk.
if [ -e "$BMU_HOME/page-answers" ] && ! rm -rf "$BMU_HOME/page-answers"; then
  echo "ERROR: could not clear $BMU_HOME/page-answers (old inbox page answers); nothing was started" >&2
  exit 1
fi

stamp=$(date +%Y-%m-%d-%H%M%S)-$BMU_HOST-$primary-$$
candidate="$BMU_HOME/runs/$stamp"
mkdir "$candidate"
run_dir=$candidate
for sid in $ids; do
  # A limit an earlier run in this session hit doesn't end this one.
  rm -f "$BMU_HOME/limit-hit/$sid" "$BMU_HOME/limit-hit/$sid.told" 2>/dev/null || true
  printf 'started %s\nrun %s\n' "$(local_time)" "$stamp" >"$markers/$sid"
  [ "$until_limit" = 0 ] || echo 'mode until-limit' >>"$markers/$sid"
  [ -z "$deadline" ] || echo "deadline $deadline" >>"$markers/$sid"
  # Set by ./burn: the process that lives as long as the session, for recover.sh.
  [ -z "${BMU_LAUNCHER:-}" ] || printf 'launcher %s\n' "${BMU_LAUNCHER%%$'\n'*}" >>"$markers/$sid"
done
claimed=0
# BURN IT ALL typed in this session before the run started counts if it was within the hour;
# an older arm is dropped, so it can't carry into a much later run.
burn_all=0
for sid in $ids; do
  armed "$sid" || continue
  if [ -n "$(find "$BMU_HOME/burn-it-all/$sid" -mmin +60 2>/dev/null)" ]; then disarm "$sid" || true; else burn_all=1; fi
done

echo "BURN_HOME=$(native_path "$BMU_HOME")"
echo "RUN_DIR=$(native_path "$run_dir")"
echo "SESSION=$(echo $ids)"
case "$ids" in
  *"
"*)
    # Marking the calling session too means the guard can't miss it, but it also switches the
    # guard on in the session that ran this, even when the id passed was a test id.
    echo "SESSION_IDS_DIFFER: passed ${ids%%
*}, this session ${ids#*
}. Both are marked, so the guard is on in this session too; stop.sh with the passed id ends both."
    ;;
esac
report_version
echo "LOCAL_TIME=$(local_time)"
report_files
if [ "$last_night" = 1 ]; then
  echo "LAST_NIGHT=on: the user started a last-night run. Its stop line is 100%, and it stops $((LAST_NIGHT_MARGIN / 60)) minutes"
  echo "before the weekly reset, so none of next week's usage is spent. stop_by isn't used."
elif [ "$burn_all" = 1 ]; then
  echo "BURN_IT_ALL=on: the user typed BURN IT ALL; this run's stop line is 100%."
fi
if [ "$until_limit" = 1 ]; then
  echo "UNTIL_LIMIT=on: no stop line and no usage checks. The run works until Claude Code's usage"
  echo "limit stops it, then wraps up on the next turn. Extra usage must be off (claude.ai Settings >"
  echo "Usage): with it on, the limit never stops the run and the work past it is billed."
  [ "$from_config" = 0 ] || echo "  (default_mode in config.md; /burn-my-usage run starts a run with usage checks instead)"
fi
[ -z "$deadline" ] || [ "$last_night" = 1 ] || echo "STOP_BY=$stop_by: the run wraps up in the last 15 minutes and stops at that time."
[ -z "$mode_note" ] || echo "$mode_note"
echo "NEXT: run  echo burn-guard-selftest  . A denial that says 'self-test OK' means the guard is on."

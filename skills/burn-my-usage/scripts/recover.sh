#!/usr/bin/env bash
# For the user, after a run has died (a crash, a closed terminal, a restart) and its lock still
# blocks the next one. stop.sh can only be used by the run's own session; this can be used from
# any terminal once that session is closed.
#   bash recover.sh             show what the dead run left; change nothing
#   bash recover.sh --release   save what can be saved, then release the run
#   bash recover.sh --release --closed   the same, for a run that ./burn didn't start: nothing
#                               here can tell whether its session is open, so you say it's closed
#
# A run started with ./burn records its process, and is refused while that is still running.
# --release never deletes work. A clean item is bundled, checked and its worktree removed, as a
# normal finish does. Anything else (uncommitted changes, a proof worktree, a failed backup)
# stays in its folder, and its record moves to <burn home>/released/ so you can find it.
# The guard refuses this script inside a live run.
set -u
. "$(dirname "$0")/lib.sh"

release=0
closed=0
for arg in "$@"; do
  case "$arg" in
    --release) release=1 ;;
    --closed) closed=1 ;;
    *) echo "usage: recover.sh [--release [--closed]]" >&2; exit 2 ;;
  esac
done
[ "$BMU_HOST" = claude-code ] || { echo "ERROR: recover.sh supports Claude Code runs only" >&2; exit 2; }

if [ -f "$BMU_HOME/run.lock/owner" ] && [ "$(sed -n '1p' "$BMU_HOME/run.lock/owner")" != claude-code ]; then
  echo "ERROR: another host holds the run lock; recover.sh handles Claude Code runs only" >&2
  exit 2
fi

# The run's sessions: the lock's, plus any marker left without one.
ids=$( { lock_ids; ls "$BMU_HOME/active" 2>/dev/null; } | sort -u)
sessions=""
for sid in $ids; do
  valid_session "$sid" || continue
  [ -d "$BMU_HOME/active/$sid" ] || sessions="$sessions $sid"
done
if [ -z "$sessions" ] && [ ! -d "$BMU_HOME/run.lock" ]; then
  echo "NOTHING_TO_RECOVER: no run is active."
  exit 0
fi
for sid in $sessions; do
  if [ "$sid" = "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    echo "ERROR: this is the run's own session; end it with stop.sh" >&2
    exit 2
  fi
  # The start time too: a process number is used again after a restart.
  launcher=$(sed -n 's/^launcher //p' "$BMU_HOME/active/$sid" 2>/dev/null | head -n 1)
  pid=${launcher%% *}
  case "$pid" in
    "" | *[!0-9]*)
      if [ "$release" = 1 ] && [ "$closed" = 0 ]; then
        echo "ERROR: can't tell whether session $sid is still open. Close it, then add --closed" >&2
        exit 2
      fi
      ;;
    *)
      if [ "$(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null)" = "${launcher#* }" ]; then
        echo "STILL_RUNNING: the run's session is open (process $pid). Stop it there with /burn-my-usage:burn-my-usage stop, or close it first." >&2
        exit 2
      fi
      ;;
  esac
done

saved=0
kept=0
for sid in $sessions; do
  echo "RUN=$sid $(sed -n 's/^started /started /p' "$BMU_HOME/active/$sid" 2>/dev/null)"
  for owner in "$BMU_HOME/owned/$sid"/*; do
    [ -f "$owner" ] || continue
    item=$(basename "$owner")
    wt=""
    IFS= read -r wt <"$owner" || true
    wt=${wt%$'\r'}
    branch=""
    state="folder missing"
    if [ -e "$wt/.git" ] && git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
      branch=$(git -C "$wt" symbolic-ref -q --short HEAD || true)
      # A status that fails is not a clean one.
      if ! changes=$(git -C "$wt" status --porcelain 2>/dev/null); then
        state="could not be read"
      elif [ -n "$changes" ]; then
        state="uncommitted changes"
      else
        state="clean"
      fi
      case "$branch" in burn/proof-*) state="proof worktree" ;; burn/*) ;; *) state="unexpected branch" ;; esac
    fi
    if [ "$release" = 0 ]; then
      echo "ITEM=$item ($state) ${branch:-no branch} $wt"
      continue
    fi
    if [ "$state" = clean ]; then
      sha=$(git -C "$wt" rev-parse HEAD)
      name=${item%"-${branch#burn/????-??-??-}"}
      bundle="$BMU_HOME/backups/$name-${branch#burn/}-$sha.bundle"
      common=$(cd "$wt" && cd "$(git rev-parse --git-common-dir)" && pwd -P)
      if mkdir -p "$BMU_HOME/backups" && git -C "$wt" bundle create -q "$bundle" "$branch" &&
        git -C "$wt" bundle verify -q "$bundle" >/dev/null 2>&1; then
        rm -f "$owner"
        saved=$((saved + 1))
        echo "SAVED=$item $branch at $sha"
        # Files git ignores aren't in the bundle, so a folder that has any stays.
        if [ -n "$(git -C "$wt" status --porcelain --ignored 2>/dev/null)" ]; then
          echo "LEFTOVER=$wt (saved, but it also holds ignored files; delete it when you don't need them)"
          continue
        fi
        # Not forced: a folder git won't remove is the user's to look at.
        git --git-dir="$common" worktree remove "$wt" 2>/dev/null || echo "LEFTOVER=$wt"
        continue
      fi
      state="backup failed"
    fi
    if ! mkdir -p "$BMU_HOME/released/$sid" || ! mv "$owner" "$BMU_HOME/released/$sid/$item"; then
      echo "ERROR: could not move the record for $item; the run stays locked" >&2
      exit 1
    fi
    kept=$((kept + 1))
    echo "KEPT=$item ($state) ${branch:-no branch} $wt"
  done
done

if [ "$release" = 0 ]; then
  echo "Nothing changed. Make sure the run's session is closed, then: recover.sh --release"
  exit 0
fi
for sid in $sessions; do
  rm -f "$BMU_HOME/active/$sid" "$BMU_HOME/burn-it-all/$sid" "$BMU_HOME/limit-hit/$sid" "$BMU_HOME/limit-hit/$sid.told"
done
rm -f "$BMU_HOME/run.lock/owner"
if [ -d "$BMU_HOME/run.lock" ] && ! rmdir "$BMU_HOME/run.lock"; then
  echo "ERROR: $BMU_HOME/run.lock holds something unexpected; look inside before removing it" >&2
  exit 1
fi
echo "RELEASED: $saved saved, $kept left in place for you. The next run can start."

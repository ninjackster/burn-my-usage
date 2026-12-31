#!/usr/bin/env bash
# For the user: goes through the jobs that ./burn gather proposed, one at a time. A job you add
# goes on the wishlist, for the next run to build. One you drop isn't proposed again. Starts no
# session.
#   ./burn pick [<repo>]
# Only the Job line reaches the wishlist, and only after you have seen it here.
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
. "$here/user-lib.sh"
file="$BMU_HOME/proposed-jobs.md"
grep -q '^### ' "$file" 2>/dev/null || { echo "No proposed jobs. To look for some: burn gather"; exit 0; }
[ ! -d "$BMU_HOME/run.lock" ] || { echo "pick: a run is active; try again when it has finished" >&2; exit 2; }
only=${1:-}

cards() { # "<first line> <last line>" for each job
  awk '/^### / { if (s) print s, NR - 1; s = NR } END { if (s) print s, NR }' "$file"
}
remove() { # first, last
  sed "${1},${2}d" "$file" >"$file.new" && mv -f "$file.new" "$file"
}
ask() { # prompt -> REPLY; fails at the end of the input
  printf '%s' "$1"
  IFS= read -r REPLY || { REPLY=""; echo; return 1; }
  REPLY=$(printf '%s' "$REPLY" | plain | tr '\n\t' '  ')
}

added=0 dropped=0 skipped=0
while :; do
  # The file changes with every answer, so count from the top again, past the skipped ones.
  card="" n=0
  while IFS= read -r c; do
    title=$(sed -n "${c%% *}s/^### //p" "$file" | plain)
    repo=${title%% ·*}
    [ -z "$only" ] || [ "$repo" = "$only" ] || continue
    n=$((n + 1))
    [ "$n" -gt "$skipped" ] && [ -z "$card" ] && card=$c && picked=$title
  done < <(cards)
  [ -n "$card" ] || break
  title=$picked repo=${picked%% ·*} first=${card%% *} last=${card#* }
  job=$(sed -n "${first},${last}s/^\*\*Job\.\*\* *//p" "$file" | plain | head -n 1)

  echo
  echo "----------------------------------------------------------------"
  sed -n "${first},${last}p" "$file" | plain
  problem=""
  path=$(repo_named "$repo") || problem="$repo isn't one of your repositories"
  case "$job" in "$repo: "?*) ;; *) problem="its Job line doesn't start with \"$repo: \"" ;; esac
  [ "${#job}" -le 1500 ] || problem="its Job line is too long to read here"
  if [ -n "$problem" ]; then echo "!! This one can't be added: $problem."
  else
    w=$(waiting "$path" | grep -c .) m=$(config_value max_open_branches 3)
    [ "$w" -lt "$m" ] || echo "Note: $repo has $w branches waiting for you and the limit is $m, so a run starts this once you have answered some."
    echo "  a  add it to the wishlist"
  fi
  printf '  d  drop it, and never propose it again\n  s  skip for now\n  q  stop here\n'
  while :; do
    ask "$((n - skipped)) left > " || break 2
    case "$REPLY" in
      a | A)
        [ -z "$problem" ] || { echo "It can't be added: $problem."; continue; }
        bash "$here/wish.sh" "$job" >/dev/null || { echo "pick: could not add it" >&2; exit 1; }
        remove "$first" "$last" || { echo "pick: added, but could not update $file" >&2; exit 1; }
        added=$((added + 1)); echo "Added."; break ;;
      d | D)
        ask "Why? (Enter for no reason): " || break 2
        printf -- '- %s: %s%s\n' "$(date +%Y-%m-%d)" "$title" "${REPLY:+. Reason: $REPLY}" >>"$BMU_HOME/jobs-dropped.md" &&
          remove "$first" "$last" || { echo "pick: could not drop it" >&2; exit 1; }
        dropped=$((dropped + 1)); echo "Dropped."; break ;;
      s | S | "") skipped=$((skipped + 1)); break ;;
      q | Q) break 2 ;;
      *) echo "Type one of the letters above." ;;
    esac
  done
done
echo
echo "$added added, $dropped dropped, $(cards | wc -l | tr -d ' ') still waiting. To build what is on the wishlist: burn run"

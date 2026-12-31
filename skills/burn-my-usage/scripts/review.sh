#!/usr/bin/env bash
# For the user: goes through the open inbox cards one at a time and writes the answers into
# INBOX.md, where the next run acts on them. It merges and deletes nothing itself.
#   ./burn review [<repo>]
# A branch is only marked Merge if it still ends at the commit its card describes. The reason
# for a Bin goes into lessons.md, which later runs read.
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
. "$here/user-lib.sh"
. "$here/evidence-lib.sh"
inbox="$BMU_HOME/INBOX.md"
[ -f "$inbox" ] || { echo "review: no inbox at $inbox" >&2; exit 2; }
[ ! -d "$BMU_HOME/run.lock" ] || { echo "review: a run is active and may be writing the inbox; try again when it has finished" >&2; exit 2; }
only=${1:-}

# Open cards: "<first line> <last line> <section>", without those that already have an answer.
# After a "**Reopened" line, only the boxes below it count.
cards() {
  awk '
    function done() { if (start && !answered) print start, NR - 1, section; start = 0 }
    /^## / { done(); section = $2; next }
    /^### / { done(); if (section == "Decide" || section == "Review" || section == "Jobs") { start = NR; answered = 0 } }
    /^\*\*Reopened/ { answered = 0 }
    /^- \[[xX]\] / { answered = 1 }
    END { NR++; done() }' "$inbox"
}
boxes() { # first, last -> "<line> <text>" for each empty box of the newest set
  awk -v a="$1" -v b="$2" '
    NR < a || NR > b { next }
    /^\*\*Reopened/ { n = 0 }
    /^- \[ \] / { n++; line[n] = NR; t = substr($0, 7); gsub(/\*\*/, "", t); text[n] = t; more = 1; next }
    more && /^  +[^ ]/ { t = $0; sub(/^ +/, "", t); gsub(/\*\*/, "", t); text[n] = text[n] " " t; next }
    { more = 0 }
    END { for (i = 1; i <= n; i++) print line[i], text[i] }' "$inbox"
}
answer() { # line of the box, last line of the card, note, the card's first line, approved commit
  # The guard reads the approved commit from "tip:" in the card's comment line. A card that only
  # names it in its text gets that added, once the two are known to agree.
  NOTE=$3 awk -v box="$1" -v last="$2" -v first="$4" -v tip="${5:-}" '
    { l[NR] = $0 }
    NR > box && NR <= last && /^\*\*Note:\*\*/ { note = NR }
    tip != "" && NR > first && NR <= last && /^<!--.*-->/ && !/[^a-z-]tip:/ { sub(/ *-->/, " · tip: " tip " -->", l[NR]) }
    END {
      sub(/^- \[ \]/, "- [x]", l[box])
      if (ENVIRON["NOTE"] != "") { if (note) l[note] = l[note] " " ENVIRON["NOTE"]; else l[last] = l[last] "\n**Note:** " ENVIRON["NOTE"] }
      for (i = 1; i <= NR; i++) print l[i]
    }' "$inbox" >"$inbox.new" && mv -f "$inbox.new" "$inbox"
}
ask() { # prompt -> REPLY; fails at the end of the input
  printf '%s' "$1"
  IFS= read -r REPLY || { REPLY=""; echo; return 1; }
  REPLY=$(printf '%s' "$REPLY" | plain | tr '\n\t' '  ')
}

answered=0 skipped=" "
while :; do
  # The file changes with every answer, so find the next card again each time.
  card=""
  while IFS= read -r c; do
    set -- $c
    [ $# = 3 ] || continue
    title=$(sed -n "${1}s/^### //p" "$inbox")
    repo=${title%% ·*}
    [ -z "$only" ] || [ "$repo" = "$only" ] || continue
    id=$(printf '%s' "$title" | cksum | tr ' ' '-')
    case "$skipped" in *" $id "*) continue ;; esac
    card=$c
    break
  done < <(cards)
  [ -n "$card" ] || break
  set -- $card
  first=$1 last=$2 section=$3

  echo
  echo "----------------------------------------------------------------"
  # The boxes, with the lines that continue them, are listed below as choices.
  sed -n "${first},${last}p" "$inbox" | awk '
    /^- \[ \] / { box = 1; next }
    box && /^  +[^ ]/ { next }
    { box = 0 }
    /^<!--/ || /^\*\*Note:\*\* *$/ { next }
    { print }' | plain
  path="" branch="" sha=""
  if [ "$section" = Review ]; then
    branch=$(printf '%s' "$title" | sed -n 's/.*`\(burn\/[^`]*\)`.*/\1/p')
    path=$(repo_named "$repo") || path=""
    [ -z "$path" ] || [ -z "$branch" ] || sha=$(git -C "$path" rev-parse -q --verify "refs/heads/$branch^{commit}") || sha=""
    if [ -z "$sha" ]; then echo "!! This branch isn't in $repo any more."
    else
      refs=$(default_refs "$path")
      echo "Now at $(printf '%.7s' "$sha"):$(git -C "$path" diff --no-ext-diff --shortstat "${refs%%$'\n'*}...$sha" -- 2>/dev/null)"
      echo "Tests: $(evidence_line "$repo" "$branch" "$sha" | plain)"
    fi
  fi
  list=$(boxes "$first" "$last")
  echo
  n=0
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n=$((n + 1))
    printf '  %s  %s\n' "$n" "$(printf '%s' "${c#* }" | plain)"
  done <<<"$list"
  [ -z "$sha" ] || printf '  d  show the changes\n  v  run its tests again\n'
  printf '  s  skip for now\n  q  stop here\n'

  while :; do
    ask "> " || break 2
    case "$REPLY" in
      q | Q) break 2 ;;
      s | S | "") skipped="$skipped$id "; break ;;
      d | D)
        [ -n "$sha" ] || continue
        if [ -t 1 ]; then git -C "$path" diff --no-ext-diff --color=always "${refs%%$'\n'*}...$sha" -- | less -R
        else git -C "$path" diff --no-ext-diff "${refs%%$'\n'*}...$sha" -- | plain; fi
        ;;
      v | V) [ -z "$sha" ] || bash "$here/verify.sh" "$repo" "$branch" ;;
      *[!0-9]* | 0*) echo "Type a number, or one of the letters above." ;;
      *)
        c=$(printf '%s\n' "$list" | sed -n "${REPLY}p")
        [ -n "$c" ] || { echo "There is no choice $REPLY."; continue; }
        box=${c%% *} label=${c#* } note="" approved=""
        case "$section/$label" in
          Review/Merge*)
            [ -n "$sha" ] || { echo "There is no such branch to merge."; continue; }
            tip=$(sed -n "${first},${last}p" "$inbox" | sed -n 's/^<!--.*[^a-z-]tip:[[:space:]]*\([0-9a-f]\{7,40\}\).*/\1/p' | tail -n 1)
            [ -n "$tip" ] || tip=$(sed -n "${first},${last}p" "$inbox" | sed -n 's/.*[Tt]ip `\([0-9a-f]\{7,40\}\)`.*/\1/p' | tail -n 1)
            case "$sha" in
              "${tip:-none}"*) ;;
              *)
                echo "Not marked: the card describes commit ${tip:-(none given)} and the branch is now at $(printf '%.7s' "$sha")."
                echo "Skip it, or choose Needs changes and ask for a fresh card."
                continue
                ;;
            esac
            note="Approved at $sha." approved=$sha
            ;;
          Review/"Needs changes"*)
            ask "What should change? " || break 2
            [ -n "$REPLY" ] || { echo "A run needs to know what to change."; continue; }
            note=$REPLY
            ;;
          Review/Bin* | */Drop*)
            ask "Why? Later runs will read this (Enter for no reason): " || break 2
            note=$REPLY
            ;;
          *) ask "Note (Enter for none): " || break 2; note=$REPLY ;;
        esac
        answer "$box" "$last" "$note" "$first" "$approved" || { echo "review: could not write $inbox" >&2; exit 1; }
        case "$section/$label" in
          Review/Bin* | */Drop*)
            [ -z "$note" ] || printf -- '- %s: I turned down "%s". Reason: %s\n' "$(date +%Y-%m-%d)" "$title" "$note" >>"$BMU_HOME/lessons.md"
            ;;
        esac
        answered=$((answered + 1))
        printf 'Saved: %s\n' "$(printf '%s' "${label%%. *}" | plain)"
        break
        ;;
    esac
  done
done
echo
left=$(cards | wc -l | tr -d ' ')
echo "$answered answered, $left still open. The next run acts on the answers: burn run"

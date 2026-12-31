#!/usr/bin/env bash
# Runs an item's tests in its worktree and keeps the output with the commit it was run on.
#   bash evidence.sh <session> <repo path> <slug>
# It takes no command: that would be a way round the guard, which reads the commands a run gives.
# It runs the repository's own test command (evidence-lib.sh). Commit first; a changed worktree
# is refused, because the result would describe code that no commit holds.
# Exit: the tests' own status, or 2 when nothing was run.
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
. "$here/evidence-lib.sh"
[ $# = 3 ] || { echo "usage: evidence.sh <session> <repo> <slug>" >&2; exit 2; }
valid_session "$1" || exit 2
case "$3" in "" | *[!a-z0-9-]*) echo "invalid item slug" >&2; exit 2 ;; esac
name=$(basename "$2")
key=$1
[ "$BMU_HOST" != codex ] || key="codex/$1"
owner="$BMU_HOME/owned/$key/$name-$3"
[ -f "$owner" ] || { echo "this session has no open item $name/$3" >&2; exit 2; }
IFS= read -r wt <"$owner"
cd "$wt" 2>/dev/null || { echo "the item's worktree is missing" >&2; exit 2; }
[ -z "$(git status --porcelain)" ] || { echo "commit first: the result must describe a commit" >&2; exit 2; }
branch=$(git symbolic-ref --short HEAD) && sha=$(git rev-parse HEAD) || exit 2
cmd=$(test_command "$wt" "$name")
if [ -z "$cmd" ]; then
  echo "NO_TESTS: $name has no test command this script knows. Say on the card what was checked and how."
  exit 2
fi
out=$(evidence_file "$name" "$branch" "$sha" run)
mkdir -p "$(dirname "$out")" || exit 2
bash -c "$cmd" >"$out.log" 2>&1 </dev/null
rc=$?
result=passed
[ "$rc" = 0 ] || result="FAILED (exit $rc)"
{
  printf 'repo: %s\nbranch: %s\ncommit: %s\ncommand: %s\nresult: %s\ncounts: %s\nwhen: %s\nby: the run\n\n' \
    "$name" "$branch" "$sha" "$cmd" "$result" "$(test_counts "$out.log")" "$(date '+%Y-%m-%d %H:%M')"
  tail -n 60 "$out.log"
} >"$out" || exit 2
tail -n 15 "$out.log"
echo "EVIDENCE=$out"
echo "RESULT=$result $(test_counts "$out.log")"
exit "$rc"

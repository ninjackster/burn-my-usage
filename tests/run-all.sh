#!/usr/bin/env bash
# Runs every test suite and exits non-zero if any failed. The suites share nothing (each makes
# its own temp folder), so they run side by side, four at a time (BMU_TEST_JOBS to change it).
#   bash tests/run-all.sh
here=$(cd "$(dirname "$0")" && pwd)
status=0
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
jobs=${BMU_TEST_JOBS:-4}
# xargs -P rather than wait -n, which macOS's bash 3.2 doesn't have.
for t in "$here"/*.test.sh; do printf '%s\0' "$t"; done |
  BMU_TEST_OUT=$out xargs -0 -n 1 -P "$jobs" bash -c \
    'n=$(basename "$1"); bash "$1" >"$BMU_TEST_OUT/$n.txt" 2>&1; echo $? >"$BMU_TEST_OUT/$n.rc"' _
for t in "$here"/*.test.sh; do
  n=$(basename "$t")
  printf '== %s\n' "$n"
  cat "$out/$n.txt"
  # A suite with no result didn't run, which is a failure too.
  [ "$(cat "$out/$n.rc" 2>/dev/null)" = 0 ] || { echo "SUITE FAILED: $n"; status=1; }
done
if command -v node >/dev/null 2>&1; then
  # Node is a native program: on Windows, give it Windows paths. Git Bash doesn't convert a
  # path with an apostrophe in it, and Node would read /c/Users/... as C:\c\Users\...
  mjs=()
  for f in "$here"/*.test.mjs; do
    if command -v cygpath >/dev/null 2>&1; then mjs+=("$(cygpath -m "$f")"); else mjs+=("$f"); fi
  done
  node --test "${mjs[@]}" || status=1
else
  echo "SKIP optional release-scanner tests: Node 18+ is not installed"
fi
exit $status

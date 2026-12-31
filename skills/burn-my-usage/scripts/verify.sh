#!/usr/bin/env bash
# For the user: runs a branch's tests again in a fresh copy, so the answer doesn't rest on what the
# run wrote. Then, when the branch changes both code and tests, runs its tests on the old code,
# where they should fail: a test that passes there says nothing about the change.
#   ./burn verify                     every branch that waits for you
#   ./burn verify <repo> [<branch>]
# The code is the run's, so it is kept in: it can write only to a temporary folder, has no network,
# and doesn't see your home folder as its own. Packages are installed first, with the network but
# without their install scripts. That uses macOS's sandbox-exec; elsewhere, --unsandboxed runs it
# with none of those limits.
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
. "$here/user-lib.sh"
. "$here/evidence-lib.sh"
boxed=1
[ "${1:-}" != --unsandboxed ] || { boxed=0; shift; }
if [ "$boxed" = 1 ] && ! { command -v sandbox-exec >/dev/null 2>&1 && sandbox-exec -p '(version 1)(allow default)' true 2>/dev/null; }; then
  echo "verify: no sandbox-exec here, so a branch's code can't be kept in. To run it anyway: burn verify --unsandboxed ..." >&2
  exit 2
fi
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/burn-verify.XXXXXX")" && pwd -P) || exit 2
case "$work" in */burn-verify.*) ;; *) echo "verify: no temporary folder" >&2; exit 2 ;; esac
trap 'rm -rf "${work:?}"' EXIT
trap 'exit 130' INT TERM
mkdir -p "$work/home" "$work/tmp" "$work/cache"
{
  echo '(version 1)(allow default)(deny file-write*)'
  printf '(allow file-write* (subpath "%s") (subpath "/dev"))\n' "$work"
  extra_write | sed 's/["\\]/\\&/g; s/.*/(allow file-write* (subpath "&"))/'
} >"$work/install.sb"
{
  cat "$work/install.sb"
  # Tests may start a server and talk to it on this machine. Not "allow network*" with a local
  # address: an outgoing socket has none yet, and would match.
  echo '(deny network*)(allow network-bind network-inbound (local ip "localhost:*"))(allow network-outbound (remote ip "localhost:*"))'
} >"$work/test.sb"

inside() { # profile, folder, command
  (
    cd "$2" || exit 2
    export HOME="$work/home" TMPDIR="$work/tmp" npm_config_cache="$work/cache" PIP_CACHE_DIR="$work/cache/pip" CLANG_MODULE_CACHE_PATH="$work/cache/swift" SWIFTPM_MODULECACHE_OVERRIDE="$work/cache/swift" CI=1
    if [ "$boxed" = 1 ]; then exec sandbox-exec -f "$work/$1.sb" bash -c "$3"; else exec bash -c "$3"; fi
  ) </dev/null
}
prepare() { # folder -> installs what its tests need
  if [ -f "$1/package-lock.json" ]; then inside install "$1" 'npm ci --ignore-scripts --no-audit --no-fund'
  elif [ -f "$1/package.json" ] && grep -q 'ependencies"' "$1/package.json"; then
    inside install "$1" 'npm install --ignore-scripts --no-audit --no-fund --no-package-lock'
  elif [ -f "$1/requirements.txt" ]; then
    inside install "$1" 'python3 -m venv .venv && .venv/bin/pip install -q --only-binary :all: -r requirements.txt'
  fi
}
is_test() { # path
  case "/$1" in
    */test/* | */tests/* | */__tests__/* | */spec/* | *.test.* | *.spec.* | */test_*.py | *_test.*) return 0 ;;
  esac
  return 1
}

count=0
verify() { # repository, branch
  local repo=$1 branch=$2 name=${1##*/} sha base cmd copy log rc result old="" f tests=0 code=0 changed out ref
  sha=$(git -C "$repo" rev-parse -q --verify "refs/heads/$branch^{commit}") || { echo "verify: $name has no branch $branch" >&2; return 2; }
  ref=$(default_refs "$repo")
  ref=${ref%%$'\n'*}
  base=$(git -C "$repo" merge-base "$ref" "$sha" 2>/dev/null) || base=""
  printf '%s  %s  %.7s\n' "$name" "$branch" "$sha"
  count=$((count + 1))
  copy="$work/copy$count" log="$work/log$count"
  # --shared borrows the repository's objects by path, which the test sandbox can't write.
  git clone -q --shared --no-checkout "$repo" "$copy" && git -C "$copy" -c core.hooksPath=/dev/null checkout -q --detach "$sha" ||
    { echo "  could not copy the branch"; return 2; }
  if ! prepare "$copy" >"$log" 2>&1; then
    tail -n 8 "$log" | plain | sed 's/^/    /'
    echo "  could not install its packages, so nothing was tested"
    return 2
  fi
  cmd=$(test_command "$copy" "$name")
  if [ -z "$cmd" ]; then
    echo "  no test command found. To set one, add to config.md:  - test $name: <command>"
    return 2
  fi
  echo "  running: $cmd"
  inside test "$copy" "$cmd" >"$log" 2>&1
  rc=$?
  result=passed
  [ "$rc" = 0 ] || result="FAILED (exit $rc)"
  changed=$(git -C "$copy" -c core.quotePath=false diff --name-only --no-renames "$base" "$sha" --)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if is_test "$f"; then tests=$((tests + 1)); else case "$f" in *.md | *package-lock.json) ;; *) code=$((code + 1)) ;; esac; fi
  done <<<"$changed"
  if [ "$rc" != 0 ] || [ -z "$base" ]; then :
  elif [ "$tests" = 0 ]; then old="it adds or changes no tests"
  elif [ "$code" = 0 ]; then old="it changes tests only"
  else
    git -C "$copy" -c core.hooksPath=/dev/null checkout -q --force --detach "$base"
    while IFS= read -r f; do
      [ -n "$f" ] && is_test "$f" || continue
      if git -C "$copy" cat-file -e "$sha:$f" 2>/dev/null; then git -C "$copy" checkout -q "$sha" -- "$f"
      else git -C "$copy" rm -q --force -- "$f"; fi
    done <<<"$changed"
    if [ -z "$(test_command "$copy" "$name")" ]; then old="the old code has no test command to compare with"
    elif ! git -C "$copy" diff --quiet "$base" "$sha" -- package.json package-lock.json requirements.txt && ! prepare "$copy" >"$log.old" 2>&1; then
      old="the old code's packages could not be installed to compare"
    elif inside test "$copy" "$cmd" >"$log.old" 2>&1; then old="WARNING: its tests also pass on the old code, so they don't show the change works"
    else old="its tests fail on the old code, as they should"; fi
  fi
  out=$(evidence_file "$name" "$branch" "$sha" verify)
  mkdir -p "$(dirname "$out")"
  {
    printf 'repo: %s\nbranch: %s\ncommit: %s\ncommand: %s\nresult: %s\ncounts: %s\nold-code: %s\nwhen: %s\nby: burn verify, in a fresh copy\n\n' \
      "$name" "$branch" "$sha" "$cmd" "$result" "$(test_counts "$log")" "$old" "$(date '+%Y-%m-%d %H:%M')"
    tail -n 60 "$log"
  } >"$out"
  [ "$rc" = 0 ] || tail -n 25 "$log" | plain | sed 's/^/    /'
  printf '  %s\n  saved: %s\n' "$(evidence_line "$name" "$branch" "$sha" | plain)" "$out"
  [ "$rc" = 0 ]
}

bad=0
if [ $# -gt 1 ]; then
  repo=$(repo_named "$1") || { echo "verify: no repository named $1 under roots.txt" >&2; exit 2; }
  verify "$repo" "$2" || bad=1
else
  if [ $# = 1 ]; then list=$(repo_named "$1") || { echo "verify: no repository named $1 under roots.txt" >&2; exit 2; }
  else list=$(repos); fi
  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    while IFS= read -r b; do [ -z "$b" ] || verify "$repo" "$b" || bad=1; done < <(waiting "$repo")
  done <<<"$list"
  [ "$count" -gt 0 ] || echo "No branches wait for you."
fi
exit $bad

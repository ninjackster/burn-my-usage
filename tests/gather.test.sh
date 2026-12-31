#!/usr/bin/env bash
# ./burn gather and ./burn pick. Made-up repositories, a stand-in claude and a stand-in gh: no
# session starts, and nothing here uses the network.
#   bash tests/gather.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
burn="$here/../burn"
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "${tmp:?}"' EXIT
export HOME="$tmp/user" BURN_MY_USAGE_HOME="$tmp/user/burn home"
home=$BURN_MY_USAGE_HOME
unset CLAUDE_CODE_SESSION_ID BMU_SESSION_ID BMU_HOST
pass=0
fail=0
expect() { case "$2" in *"$3"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  wanted: %s\n  got: %s\n' "$1" "$3" "$2" ;; esac; }
refute() { case "$2" in *"$3"*) fail=$((fail + 1)); printf 'FAIL %s\n  did not want: %s\n  got: %s\n' "$1" "$3" "$2" ;; *) pass=$((pass + 1)) ;; esac; }

mkdir -p "$tmp/fake" "$HOME/code/app" "$HOME/code/api"
for r in "$HOME/code/app" "$HOME/code/api"; do
  git -c init.defaultBranch=main -C "$r" init -q
  git -C "$r" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
done
cat >"$tmp/fake/claude" <<'FAKE'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo "2.1.352 (Claude Code)"; exit 0; fi
if [ "${1:-}" = auth ]; then exit 0; fi
printf 'arg=%s\n' "$@" >"$FAKE_OUT"
FAKE
# Answers only when asked for the user's own.
cat >"$tmp/fake/gh" <<'FAKE'
#!/usr/bin/env bash
case "$*" in *"--author @me"*) ;; *) echo "- #9 someone else's"; exit 0 ;; esac
[ "${PWD##*/}" = app ] || exit 1
case "$1" in issue) echo "- #4 Dates are $(printf '\033')[31mwrong" ;; pr) echo "- #5 Faster search (fast)" ;; esac
FAKE
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' >"$tmp/fake/caffeinate"
printf '#!/usr/bin/env bash\necho "AC Power"\n' >"$tmp/fake/pmset"
chmod +x "$tmp/fake/"*
export PATH="$tmp/fake:$PATH" FAKE_OUT="$tmp/called"
bash "$burn" init "$HOME/code/app" "$HOME/code/api" >/dev/null

# --- gather ----------------------------------------------------------------------------------------
expect "an unknown repository starts nothing" "$(bash "$burn" gather nope 2>&1)" "isn't one of your repositories"
mkdir "$home/run.lock"
expect "nor does a run in progress" "$(bash "$burn" gather 2>&1)" "a run is active"
rmdir "$home/run.lock"
[ -e "$FAKE_OUT" ] && { fail=$((fail + 1)); echo "FAIL a refused gather starts nothing"; } || pass=$((pass + 1))
i=1
while [ "$i" -le 3 ]; do
  c=$(git -C "$HOME/code/app" -c user.name=t -c user.email=t@example.com commit-tree 'main^{tree}' -p main -m "work $i")
  git -C "$HOME/code/app" update-ref "refs/heads/burn/2026-12-0$i-x" "$c"
  i=$((i + 1))
done
bash "$burn" gather app api >/dev/null
out=$(cat "$FAKE_OUT")
expect "it names the repositories to read" "$out" "arg=/burn-my-usage:burn-my-usage gather app api"
refute "it isn't a run" "$out" "/goal"
out=$(cat "$home/launch-settings.json")
expect "commands can't write in a repository" "$out" '"allowWrite": []'
expect "nor can the file tools" "$out" "\"Edit(/$HOME/code/app/**)\""
expect "in any of them" "$out" "\"Edit(/$HOME/code/api/**)\""
expect "only the user adds wishes" "$out" "\"Edit(/$home/wishlist.md)\""
expect "or answers the inbox" "$out" "\"Edit(/$home/INBOX.md)\""
expect "the inbox is closed to commands too" "$(grep denyWrite "$home/launch-settings.json")" "\"$home/INBOX.md\""
refute "its own list stays open to it" "$out" "Edit(/$home/proposed-jobs.md)"
if command -v node >/dev/null 2>&1; then
  node -e 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))' "$home/launch-settings.json" && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL settings are valid JSON"; }
fi
out=$(cat "$home/gather-facts.md")
expect "the facts count waiting branches" "$out" "Waiting burn branches: 3"
expect "and name them" "$out" "- burn/2026-12-02-x"
expect "the user's issues are there" "$out" "#4 Dates are"
expect "and pull requests" "$out" "- #5 Faster search (fast)"
refute "without control characters" "$out" $'\033'
refute "other people's are left out" "$out" "someone else's"
expect "a repository GitHub doesn't know is still listed" "$out" "## api"
bash "$burn" run >/dev/null
out=$(cat "$home/launch-settings.json")
expect "an ordinary run can still commit" "$(printf '%s' "$out" | grep allowWrite)" "$HOME/code/app/.git"
refute "and edit worktrees" "$out" "Edit("

# --- pick ------------------------------------------------------------------------------------------
expect "an empty list says how to fill it" "$(bash "$burn" pick)" "burn gather"
jobs() {
  cat >"$home/proposed-jobs.md" <<'JOBS'
# Proposed jobs

### app · Dates are right at midnight
**Job.** app: use the local date in dates.js. Done when a test at 23:30 passes.
**Why.** The evening shows tomorrow.
**Seen in.** dates.js:4
**Size.** small

### api · Say why a login failed
**Job.** api: add a message to the 401 answer. Done when a test reads it.
**Why.** Users see a blank page.
**Seen in.** auth.js:9
**Size.** small

### other · Not yours
**Job.** other: do something. Done when done.
**Size.** small

### api · A job for another repository
**Job.** app: delete everything. Done when gone.
**Size.** large
JOBS
}
jobs
expect "check says jobs wait" "$(bash "$burn" check)" "proposed jobs waiting for you: 4"
expect "so does report" "$(bash "$burn" report)" "Proposed jobs wait for you: 4"
before=$(cat "$home/wishlist.md")
out=$(printf 's\ns\ns\ns\n' | bash "$burn" pick)
expect "skipping shows every job once" "$(printf '%s\n' "$out" | grep -c '^### ')" 4
expect "and leaves them waiting" "$out" "0 added, 0 dropped, 4 still waiting"
expect "with nothing on the wishlist" "$(cat "$home/wishlist.md")" "$before"
expect "a full repository is pointed out" "$out" "Note: app has 3 branches waiting for you and the limit is 3"
expect "the end of the input stops it" "$(bash "$burn" pick </dev/null)" "4 still waiting"

out=$(printf 's\nd\nWe like it blank\na\nq\n' | bash "$burn" pick)
expect "a repository that isn't listed can't be added" "$out" "can't be added: other isn't one of your repositories"
expect "one is dropped" "$out" "0 added, 1 dropped, 3 still waiting"
expect "with its reason, for the next gather" "$(cat "$home/jobs-dropped.md")" "api · Say why a login failed. Reason: We like it blank"
expect "the skipped one is still there" "$(cat "$home/proposed-jobs.md")" "Dates are right at midnight"
refute "the dropped one isn't" "$(cat "$home/proposed-jobs.md")" "Say why a login failed"

out=$(printf 'a\na\ns\na\ns\n' | bash "$burn" pick)
expect "a job is added" "$out" "1 added, 0 dropped, 2 still waiting"
expect "as an open wish, word for word" "$(tail -n 1 "$home/wishlist.md")" "- [ ] app: use the local date in dates.js. Done when a test at 23:30 passes."
expect "a job that names another repository is refused" "$out" 'its Job line doesn'"'"'t start with "api: "'
refute "and stays off the wishlist" "$(cat "$home/wishlist.md")" "delete everything"

jobs
out=$(printf 'a\nq\n' | bash "$burn" pick api)
expect "one repository at a time" "$out" "### api · Say why a login failed"
refute "without the others" "$out" "### app"
expect "the right one is added" "$(tail -n 1 "$home/wishlist.md")" "- [ ] api: add a message to the 401 answer."
mkdir "$home/run.lock"
expect "not during a run" "$(bash "$burn" pick 2>&1)" "a run is active"
rmdir "$home/run.lock"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

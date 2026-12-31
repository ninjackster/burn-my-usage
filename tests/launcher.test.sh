#!/usr/bin/env bash
# Tests for ./burn, the per-session launcher. A stand-in claude records how it was called; no
# session starts and no model is called.
#   bash tests/launcher.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
burn="$here/../burn"
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/user" BURN_MY_USAGE_HOME="$tmp/user/burn home"
home=$BURN_MY_USAGE_HOME
unset CLAUDE_CODE_SESSION_ID
pass=0
fail=0
expect() { case "$2" in *"$3"*) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); printf 'FAIL %s\n  wanted: %s\n  got: %s\n' "$1" "$3" "$2" ;; esac; }
refute() { case "$2" in *"$3"*) fail=$((fail + 1)); printf 'FAIL %s\n  did not want: %s\n  got: %s\n' "$1" "$3" "$2" ;; *) pass=$((pass + 1)) ;; esac; }
mkdir -p "$tmp/fake" "$HOME/code/app" "$HOME/Library/Mobile Documents/x/app2" "$HOME/other/app"
for r in "$HOME/code/app" "$HOME/Library/Mobile Documents/x/app2" "$HOME/other/app"; do
  git -c init.defaultBranch=main -C "$r" init -q
  git -C "$r" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
done
cat >"$tmp/fake/claude" <<'FAKE'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo "${FAKE_VERSION:-2.1.352} (Claude Code)"; exit 0; fi
if [ "${1:-}" = auth ]; then exit "${FAKE_AUTH:-0}"; fi
printf 'cwd=%s\n' "$PWD" >"$FAKE_OUT"
printf 'launcher=%s\n' "${BMU_LAUNCHER:-}" >>"$FAKE_OUT"
printf 'cache=%s\n' "${npm_config_cache:-}" >>"$FAKE_OUT"
printf 'arg=%s\n' "$@" >>"$FAKE_OUT"
FAKE
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' >"$tmp/fake/caffeinate"
cat >"$tmp/fake/pmset" <<'FAKE'
#!/usr/bin/env bash
echo "Now drawing from '${FAKE_POWER:-AC Power}'"
FAKE
chmod +x "$tmp/fake/"*
export PATH="$tmp/fake:$PATH" FAKE_OUT="$tmp/called"

# --- init ------------------------------------------------------------------------------------
expect "check before init says what to do" "$(bash "$burn" check 2>&1)" "run burn init"
expect "a synced repository is refused" "$(bash "$burn" init "$HOME/Library/Mobile Documents/x/app2" 2>&1)" "synced folder"
expect "a folder that isn't a repository is refused" "$(bash "$burn" init "$tmp" 2>&1)" "not a git repository"
expect "two repositories with one name are refused" "$(bash "$burn" init "$HOME/code/app" "$HOME/other/app" 2>&1)" "share a folder name"
[ -e "$home" ] && { fail=$((fail + 1)); echo "FAIL a refused init creates nothing"; } || pass=$((pass + 1))
bash "$burn" init "$HOME/code/app" >/dev/null || { fail=$((fail + 1)); echo "FAIL init"; }
expect "init writes the root" "$(cat "$home/roots.txt")" "$HOME/code/app"
expect "init never pushes" "$(cat "$home/config.md")" "push_branches: never"
expect "init lowers the stop line" "$(cat "$home/config.md")" "stop_at: 70"
expect "init turns ideas off" "$(cat "$home/config.md")" "ideas: no"
expect "three checks are on" "$(grep -c '^\*\*Status:\*\* on' "$home/recurring.md")" 3
expect "the mail check is off" "$(sed -n '/^## 7/,$p' "$home/recurring.md")" "**Status:** off"
[ -e "$HOME/.claude" ] && { fail=$((fail + 1)); echo "FAIL init leaves ~/.claude alone"; } || pass=$((pass + 1))
before=$(cat "$home/config.md")
expect "a second init is refused" "$(bash "$burn" init "$HOME/code/app" 2>&1)" "already has a config.md"
expect "and changes nothing" "$(cat "$home/config.md")" "$before"

# --- check -----------------------------------------------------------------------------------
out=$(bash "$burn" check); rc=$?
expect "a new home is ready" "$rc" 0
expect "check mentions stop_by" "$out" "no stop_by time"
expect "check mentions extra usage" "$out" "extra usage must be off"
expect "the examples aren't wishes" "$out" "your wishlist is empty"
refute "no battery note on mains power" "$out" "battery"
out=$(FAKE_POWER="Battery Power" bash "$burn" check); rc=$?
expect "battery power is mentioned" "$out" "note  on battery power"
expect "but doesn't stop a run" "$rc" 0
FAKE_VERSION=2.1.300 bash "$burn" check >/dev/null && { fail=$((fail + 1)); echo "FAIL an old Claude Code is refused"; } || pass=$((pass + 1))
expect "a signed-out claude is caught" "$(FAKE_AUTH=1 bash "$burn" check)" "claude auth login"
FAKE_VERSION=2.2.0 bash "$burn" check >/dev/null && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL a newer minor version passes"; }
sed 's/^- stop_by:/- stop_by: 9pm/' "$home/config.md" >"$tmp/c" && cp "$tmp/c" "$home/config.md"
expect "a bad stop_by is caught" "$(bash "$burn" check)" "FIX   stop_by is '9pm'"
expect "and nothing launches" "$(bash "$burn" plan 2>&1)" "fix the lines marked FIX"
[ -e "$FAKE_OUT" ] && { fail=$((fail + 1)); echo "FAIL claude isn't called"; } || pass=$((pass + 1))
sed 's/^- stop_by: 9pm/- stop_by: 02:30/' "$home/config.md" >"$tmp/c" && cp "$tmp/c" "$home/config.md"
expect "a good one is shown" "$(bash "$burn" check)" "ok    stops by 02:30"

# --- settings and launch ----------------------------------------------------------------------
out=$(bash "$burn" settings)
expect "connectors are off" "$out" '"disableClaudeAiConnectors": true'
expect "connector tools are denied" "$out" '"mcp__*"'
expect "web pages are off" "$out" '"WebFetch"'
expect "nothing leaves the sandbox" "$out" '"allowUnsandboxedCommands": false'
expect "no sandbox, no session" "$out" '"failIfUnavailable": true'
expect "commits can land" "$out" "\"allowWrite\": [\"$HOME/code/app/.git\"]"
expect "the config is read-only to programs" "$out" "\"$home/config.md\""
expect "so are git hooks" "$out" "\"$HOME/code/app/.git/hooks\""
if command -v node >/dev/null 2>&1; then
  printf '%s' "$out" | node -e 'JSON.parse(require("fs").readFileSync(0,"utf8"))' && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL settings are valid JSON"; }
fi
mkdir -p "$tmp/more"
cp "$home/config.md" "$tmp/config.extra"
printf -- '- extra_write: %s, relative, /, %s, %s\n' "$tmp/more" "$HOME" "$tmp" >"$home/config.md"
out=$(bash "$burn" settings | grep allowWrite)
expect "extra_write adds a folder" "$out" "\"$HOME/code/app/.git\", \"$tmp/more\"]"
cp "$tmp/config.extra" "$home/config.md"
# A repository git can't read must not make its checkout writable.
mkdir -p "$HOME/broken/app3"
printf 'gitdir: /nonexistent\n' >"$HOME/broken/app3/.git"
printf '%s\n' "$HOME/broken" >>"$home/roots.txt"
refute "a broken repository isn't opened for writing" "$(bash "$burn" settings | grep allowWrite)" "app3"
expect "and check says so" "$(bash "$burn" check)" "FIX   git can't read"
printf '%s\n' "$HOME/code/app" >"$home/roots.txt"
mkdir -p "$HOME/.work/code"
cp -R "$HOME/code/app" "$HOME/.work/code/app"
printf '%s\n' "$HOME/.work/code" >"$home/roots.txt"
expect "a hidden folder can be a root" "$(bash "$burn" check)" ".work/code/app"
expect "for the scan too" "$(bash "$here/../skills/burn-my-usage/scripts/repo-check.sh" --no-fetch "$HOME/.work/code")" "app  "
mkdir "$home/run.lock"
expect "a held lock blocks a run" "$(bash "$burn" check)" "FIX   a run holds the lock"
bash "$burn" status >/dev/null 2>&1 && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL status works during a run"; }
rmdir "$home/run.lock"
sed 's/^- allowed_hosts:.*/- allowed_hosts:   # none/' "$home/config.md" >"$tmp/c"
cp "$home/config.md" "$tmp/config.keep" && cp "$tmp/c" "$home/config.md"
expect "a blank host list means none" "$(bash "$burn" settings)" '"allowedDomains": []'
cp "$tmp/config.keep" "$home/config.md"
ln -s "$HOME/code" "$HOME/src"
printf '%s\n' "$HOME/src" >"$home/roots.txt"
expect "a linked folder of repositories is searched" "$(bash "$burn" check)" "/src/app"
printf '%s\n' "$HOME/code/app" >"$home/roots.txt"
bash "$burn" run >/dev/null
out=$(cat "$FAKE_OUT")
expect "starts in the burn home" "$out" "cwd=$home"
expect "loads this copy of the plugin" "$out" "arg=$(cd "$here/.." && pwd -P)"
expect "no other MCP servers" "$out" "arg=--strict-mcp-config"
case "$(sed -n 's/^launcher=//p' "$FAKE_OUT")" in [0-9]*:*) pass=$((pass + 1)) ;; *) [ -z "$(ps -o lstart= -p $$ 2>/dev/null)" ] || { fail=$((fail + 1)); echo "FAIL the session's process is recorded"; } ;; esac
expect "auto mode" "$out" "arg=auto"
refute "never bypass" "$out" "bypassPermissions"
expect "without the user's own settings" "$out" "arg=--setting-sources"
expect "the goal ends at STOPPED" "$out" "arg=/goal Run /burn-my-usage:burn-my-usage run to the end."
expect "caches stay in the burn home" "$out" "cache=$home/cache/npm"
bash "$burn" plan >/dev/null
expect "plan is not a goal" "$(cat "$FAKE_OUT")" "arg=/burn-my-usage:burn-my-usage plan"
sed 's/^- user_settings: no/- user_settings: yes/; s/^- web_fetch: no/- web_fetch: yes/; s/^- model:/- model: sonnet/' "$home/config.md" >"$tmp/c" && cp "$tmp/c" "$home/config.md"
bash "$burn" status >/dev/null
out=$(cat "$FAKE_OUT")
refute "user settings can be kept" "$out" "arg=--setting-sources"
expect "a model can be chosen" "$out" "arg=sonnet"
refute "web pages can be allowed" "$(cat "$home/launch-settings.json")" '"WebFetch"'

# --- the last night of the week ---------------------------------------------------------------------
resets() { printf '{"captured_at":1,"rate_limits":{"five_hour":{"used_percentage":1,"resets_at":5},"seven_day":{"used_percentage":40,"resets_at":%s}}}\n' "$(($(date +%s) + $1))" >"$home/usage.json"; }
rm -f "$FAKE_OUT" "$home/usage.json"
expect "no reset time, no last night" "$(bash "$burn" run --last-night 2>&1)" "burn plan once"
resets -60
expect "nor with one that has passed" "$(bash "$burn" run --last-night 2>&1)" "burn plan once"
resets 90000
expect "too early is refused" "$(bash "$burn" run --last-night 2>&1)" "in the 24 hours before that"
resets 1800
expect "so is too late" "$(bash "$burn" run --last-night 2>&1)" "too late to start"
resets 36000
expect "a mistyped option starts nothing" "$(bash "$burn" run --lastnight 2>&1)" "takes only --last-night"
[ -e "$FAKE_OUT" ] || [ -e "$home/burn-it-all" ] && { fail=$((fail + 1)); echo "FAIL a refusal starts and arms nothing"; } || pass=$((pass + 1))
out=$(bash "$burn" check --last-night)
expect "check shows the limit" "$out" "uses up to 100% of the week"
expect "and that stop_by isn't used" "$out" "stop_by (02:30) isn't used"
[ -e "$home/burn-it-all" ] && { fail=$((fail + 1)); echo "FAIL check arms nothing"; } || pass=$((pass + 1))
bash "$burn" run --last-night >/dev/null
sid=$(sed -n '/^arg=--session-id$/{n;s/^arg=//p;}' "$FAKE_OUT")
case "$sid" in ????????-????-????-????-????????????) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); echo "FAIL the session gets a UUID, got '$sid'" ;; esac
expect "that session is armed until the reset" "$(cat "$home/burn-it-all/$sid")" "last-night $(sed 's/.*"resets_at":\([0-9]*\)}}}/\1/' "$home/usage.json")"
bash "$burn" run >/dev/null
refute "an ordinary run isn't" "$(cat "$FAKE_OUT")" "arg=--session-id"
expect "only one arm was made" "$(ls "$home/burn-it-all" | wc -l | tr -d ' ')" 1
rm -rf "$home/burn-it-all"

# --- a whole item under the write limits, using macOS's own sandbox tool ---------------------------
if command -v sandbox-exec >/dev/null 2>&1 && sandbox-exec -p '(version 1)(allow default)' true 2>/dev/null; then
  sc="$here/../skills/burn-my-usage/scripts"
  app="$HOME/code/app"
  git -C "$app" config user.name t
  git -C "$app" config user.email t@example.com
  work="$tmp/scratch"
  mkdir -p "$work" "$home/burn-it-all"
  {
    echo '(version 1)(allow default)(deny file-write*)'
    printf '(allow file-write* (subpath "%s") (subpath "%s") (subpath "%s") (subpath "/dev"))\n' "$home" "$app/.git" "$work"
    echo '(deny file-write*'
    bash "$burn" settings | sed -n 's/.*"denyWrite": \[\(.*\)\].*/\1/p' | awk '{ n = split($0, p, /, /); for (i = 1; i <= n; i++) print "(subpath " p[i] ")" }'
    echo ')'
  } >"$tmp/limits.sb"
  boxed() { TMPDIR="$work" sandbox-exec -f "$tmp/limits.sb" "$@" 2>&1; }
  now=$(date +%s)
  printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":20,"resets_at":%s}}}\n' "$now" "$((now + 90000))" >"$home/usage.json"
  boxed bash "$sc/start.sh" --run box >/dev/null
  wt=$(boxed bash "$sc/work-item.sh" start box "$app" item | sed -n 's/^WORKTREE=//p')
  boxed sh -c "echo hi >'$wt/n.txt' && git -C '$wt' add n.txt && git -C '$wt' commit -qm n" >/dev/null
  for f in "$home/config.md" "$home/lessons.md" "$app/README.md" "$app/.git/hooks/pre-commit" "$app/.git/config" "$home/burn-it-all/box" "$HOME/x"; do
    expect "a program can't write ${f#"$HOME"/}" "$(boxed sh -c "echo x >>'$f'")" "not permitted"
  done
  tip=$(git -C "$app" rev-parse main)
  boxed git -C "$app" update-ref refs/heads/main "$(git -C "$wt" rev-parse HEAD)" >/dev/null
  expect "a program can't move main" "$(git -C "$app" rev-parse main)" "$tip"
  boxed git -C "$app" config core.hooksPath /x >/dev/null
  refute "or change git's settings" "$(cat "$app/.git/config")" hooksPath
  expect "an item is saved" "$(boxed bash "$sc/work-item.sh" finish box "$app" item)" "SAVED="
  boxed bash "$sc/work-item.sh" proof box "$app" item >/dev/null
  out=$(boxed bash "$sc/work-item.sh" discard box "$app" item)
  expect "a proof is discarded" "$out" "DISCARDED="
  refute "without an error" "$out" "error"
  refute "and its branch is gone" "$(git -C "$app" branch)" proof
  mkdir -p "$home/owned/box"
  printf '%s\n' "$tmp/gone" >"$home/owned/box/app-lost"
  out=$(boxed bash "$sc/stop.sh" --release-orphans box)
  expect "an orphan is released" "$out" "RELEASED=app-lost"
  expect "the run stops" "$out" "STOPPED"
  refute "with nothing failing on the way" "$out" "not permitted"
else
  echo "SKIP the sandboxed item: no sandbox-exec here"
fi

# --- wishes and lessons -----------------------------------------------------------------------
bash "$burn" wish "app: add a test. Done when it passes." >/dev/null
expect "wish adds a line" "$(tail -n 1 "$home/wishlist.md")" "- [ ] app: add a test. Done when it passes."
out=$(bash "$burn" check)
expect "check counts it" "$out" "ok    unticked wishes: 1"
refute "and the list isn't empty now" "$out" "wishlist is empty"
{ printf '%s\n' '- [ ] webapp: an example from an older template' ''; cat "$home/wishlist.md"; } >"$tmp/w" && cp "$tmp/w" "$home/wishlist.md"
expect "older examples above Items don't count" "$(bash "$burn" check)" "unticked wishes: 1"

# --- report ------------------------------------------------------------------------------------
rm -rf "$home/runs" "$FAKE_OUT"
out=$(bash "$burn" report)
expect "report before any run" "$out" "No run yet."
expect "an empty inbox" "$out" "Inbox: 0 to decide, 0 to review, 0 jobs"
mkdir -p "$home/runs/2026-12-01-230000-a" "$home/runs/2026-12-02-230000-b"
printf '# Old run\n' >"$home/runs/2026-12-01-230000-a/log.md"
printf 'x\n' >"$home/runs/plan-2026-12-03.md"
expect "a run that wrote no log is named" "$(bash "$burn" report)" "wrote no log: $home/runs/2026-12-02-230000-b"
printf '# Run\n\n**Outcome:** two \033[31mfixes.\n\n## Next for you\n\n1. Review it\n\n## Branches (merge order)\n\nlater part\n' >"$home/runs/2026-12-02-230000-b/log.md"
printf '# Burn inbox\n\n## Decide\n\n### app · A?\n\n### app · B?\n\n## Review\n\n### app · `burn/x`\n\n## Jobs\n\n## Done\n\n- old\n' >"$home/INBOX.md"
app="$HOME/code/app"
tree=$(git -C "$app" rev-parse 'main^{tree}')
open=$(git -C "$app" -c user.name=t -c user.email=t@example.com commit-tree "$tree" -p main -m "Fix the export")
git -C "$app" update-ref refs/heads/burn/2026-12-02-export "$open"
git -C "$app" update-ref refs/heads/burn/2026-12-01-merged main
# The remote's default branch is behind the local one, and has a merge of its own.
old=$(git -C "$app" -c user.name=t -c user.email=t@example.com commit-tree "$tree" -m "Merged on the remote")
git -C "$app" update-ref refs/remotes/origin/main "$old"
git -C "$app" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$app" update-ref refs/heads/burn/2026-11-30-remote "$old"
before=$(git -C "$app" for-each-ref; find "$home" -type f | sort)
out=$(bash "$burn" report)
expect "the newest run's outcome" "$out" "two [31mfixes."
refute "without its control characters" "$out" $'\033'
expect "what's next for the user" "$out" "1. Review it"
refute "the rest stays in the log" "$out" "later part"
refute "older runs aren't shown" "$out" "Old run"
expect "open cards are counted" "$out" "Inbox: 2 to decide, 1 to review, 0 jobs"
expect "a waiting branch" "$out" "app  burn/2026-12-02-export"
expect "with its last commit" "$out" "Fix the export"
refute "a branch merged here isn't waiting" "$out" "2026-12-01-merged"
refute "nor one merged on the remote" "$out" "2026-11-30-remote"
expect "report changes nothing" "$(git -C "$app" for-each-ref; find "$home" -type f | sort)" "$before"
[ -e "$FAKE_OUT" ] && { fail=$((fail + 1)); echo "FAIL report starts no session"; } || pass=$((pass + 1))
mkdir "$home/run.lock"
expect "report during a run says so" "$(bash "$burn" report)" "A run holds the lock"
rmdir "$home/run.lock"

printf '%s\n' '- 2026-12-01: use the lockfile' >"$home/lessons-proposed.md"
expect "check says lessons wait" "$(bash "$burn" check)" "lessons waiting"
echo | bash "$burn" lessons >/dev/null
expect "deciding later keeps them waiting" "$(cat "$home/lessons-proposed.md")" lockfile
refute "and out of lessons.md" "$(cat "$home/lessons.md")" lockfile
echo k | bash "$burn" lessons >/dev/null
expect "keeping adds them" "$(cat "$home/lessons.md")" lockfile
expect "none left" "$(bash "$burn" lessons)" "No lessons"
expect "no command prints help" "$(bash "$burn")" "./burn init"
expect "down to its last line" "$(bash "$burn")" "./burn settings"
refute "and no further" "$(bash "$burn")" "Installed the usual way"

# Through a symlink, as from ~/bin.
ln -s "$(cd "$here/.." && pwd -P)/burn" "$tmp/fake/burn"
expect "works through a symlink" "$(burn check)" "ok    never pushes"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

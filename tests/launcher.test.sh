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
printf 'cache=%s\n' "${npm_config_cache:-}" >>"$FAKE_OUT"
printf 'arg=%s\n' "$@" >>"$FAKE_OUT"
FAKE
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' >"$tmp/fake/caffeinate"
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
bash "$burn" run >/dev/null
out=$(cat "$FAKE_OUT")
expect "starts in the burn home" "$out" "cwd=$home"
expect "loads this copy of the plugin" "$out" "arg=$(cd "$here/.." && pwd -P)"
expect "no other MCP servers" "$out" "arg=--strict-mcp-config"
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

# --- a whole item under the write limits, using macOS's own sandbox tool ---------------------------
if command -v sandbox-exec >/dev/null 2>&1 && sandbox-exec -p '(version 1)(allow default)' true 2>/dev/null; then
  sc="$here/../skills/burn-my-usage/scripts"
  app="$HOME/code/app"
  git -C "$app" config user.name t
  git -C "$app" config user.email t@example.com
  work="$tmp/scratch"
  mkdir -p "$work"
  {
    echo '(version 1)(allow default)(deny file-write*)'
    printf '(allow file-write* (subpath "%s") (subpath "%s") (subpath "%s") (subpath "/dev"))\n' "$home" "$app/.git" "$work"
    printf '(deny file-write* (subpath "%s") (literal "%s") (literal "%s")\n' "$app/.git/hooks" "$app/.git/config" "$app/.git/config.lock"
    bash "$burn" settings | sed -n 's/.*"denyWrite": \[\(.*\)\].*/\1/p' | awk '{ n = split($0, p, /, /); for (i = 1; i <= n; i++) print "(literal " p[i] ")" }'
    echo ')'
  } >"$tmp/limits.sb"
  boxed() { TMPDIR="$work" sandbox-exec -f "$tmp/limits.sb" "$@" 2>&1; }
  now=$(date +%s)
  printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":20,"resets_at":%s}}}\n' "$now" "$((now + 90000))" >"$home/usage.json"
  boxed bash "$sc/start.sh" --run box >/dev/null
  wt=$(boxed bash "$sc/work-item.sh" start box "$app" item | sed -n 's/^WORKTREE=//p')
  boxed sh -c "echo hi >'$wt/n.txt' && git -C '$wt' add n.txt && git -C '$wt' commit -qm n" >/dev/null
  for f in "$home/config.md" "$home/lessons.md" "$app/README.md" "$app/.git/hooks/pre-commit" "$HOME/x"; do
    expect "a program can't write ${f#"$HOME"/}" "$(boxed sh -c "echo x >>'$f'")" "not permitted"
  done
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
printf '%s\n' '- 2026-12-01: use the lockfile' >"$home/lessons-proposed.md"
expect "check says lessons wait" "$(bash "$burn" check)" "lessons waiting"
echo | bash "$burn" lessons >/dev/null
expect "deciding later keeps them waiting" "$(cat "$home/lessons-proposed.md")" lockfile
refute "and out of lessons.md" "$(cat "$home/lessons.md")" lockfile
echo k | bash "$burn" lessons >/dev/null
expect "keeping adds them" "$(cat "$home/lessons.md")" lockfile
expect "none left" "$(bash "$burn" lessons)" "No lessons"
expect "no command prints help" "$(bash "$burn")" "./burn init"

# Through a symlink, as from ~/bin.
ln -s "$(cd "$here/.." && pwd -P)/burn" "$tmp/fake/burn"
expect "works through a symlink" "$(burn check)" "ok    never pushes"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

#!/usr/bin/env bash
# Saved test results (evidence.sh), ./burn verify and ./burn review. Made-up repositories only; no
# session starts, and nothing here uses the network.
#   bash tests/review.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
s="$here/../skills/burn-my-usage/scripts"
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

app="$HOME/code/app"
mkdir -p "$app/src" "$app/tests" "$home"
printf '%s\n' "$app" >"$home/roots.txt"
printf '# Lessons\n' >"$home/lessons.md"
# The test command is a shell script, so no package manager is needed.
printf -- '- stop_at: 90\n- test app: sh tests/run.sh\n' >"$home/config.md"
echo 1 >"$app/src/value"
# shellcheck disable=SC2016
printf 'for t in tests/*.test.sh; do sh "$t" || exit 1; done\necho "pass 1"; echo "fail 0"\n' >"$app/tests/run.sh"
printf 'test -s src/value\n' >"$app/tests/old.test.sh"
git -c init.defaultBranch=main -C "$app" init -q
git -C "$app" config user.name t
git -C "$app" config user.email t@example.com
git -C "$app" add -A && git -C "$app" commit -qm init
usage() { printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":20,"resets_at":%s}}}\n' "$(date +%s)" "$(($(date +%s) + 90000))" >"$home/usage.json"; }
usage

# --- evidence.sh, in a run -------------------------------------------------------------------------
expect "no item, no evidence" "$(bash "$s/evidence.sh" run-1 "$app" fix 2>&1)" "no open item"
bash "$s/start.sh" --run run-1 >/dev/null
wt=$(bash "$s/work-item.sh" start run-1 "$app" fix 2>/dev/null | sed -n 's/^WORKTREE=//p')
echo 2 >"$wt/src/value"
printf 'test "$(cat src/value)" = 2\n' >"$wt/tests/new.test.sh"
expect "uncommitted work is refused" "$(bash "$s/evidence.sh" run-1 "$app" fix 2>&1)" "commit first"
git -C "$wt" add -A && git -C "$wt" commit -qm "Fix the value"
out=$(bash "$s/evidence.sh" run-1 "$app" fix; echo "rc=$?")
expect "the tests ran" "$out" "RESULT=passed 1 passed, 0 failed"
expect "with their own status" "$out" "rc=0"
f=$(printf '%s\n' "$out" | sed -n 's/^EVIDENCE=//p')
expect "the result names its commit" "$(cat "$f")" "commit: $(git -C "$wt" rev-parse HEAD)"
out=$(bash "$s/work-item.sh" finish run-1 "$app" fix 2>&1)
refute "finish is content with it" "$out" "NO_EVIDENCE"
wt=$(bash "$s/work-item.sh" start run-1 "$app" weak 2>/dev/null | sed -n 's/^WORKTREE=//p')
echo 3 >"$wt/src/value"
printf 'test -e src/value\n' >"$wt/tests/weak.test.sh"
git -C "$wt" add -A && git -C "$wt" commit -qm "A test that shows nothing"
expect "finish notices a missing result" "$(bash "$s/work-item.sh" finish run-1 "$app" weak 2>&1)" "NO_EVIDENCE"
wt=$(bash "$s/work-item.sh" start run-1 "$app" broken 2>/dev/null | sed -n 's/^WORKTREE=//p')
printf 'echo to-stdout; echo "$HOME/escape"; echo x >"%s/escape"; exit 1\n' "$HOME" >"$wt/tests/bad.test.sh"
git -C "$wt" add -A && git -C "$wt" commit -qm "Broken"
bash "$s/work-item.sh" finish run-1 "$app" broken >/dev/null 2>&1
bash "$s/stop.sh" run-1 >/dev/null
day=$(git -C "$app" for-each-ref --format='%(refname:short)' 'refs/heads/burn/*-fix' | sed 's|burn/||; s|-fix||')
expect "report shows what the run saved" "$(bash "$burn" report)" "the run says: passed (1 passed, 0 failed)"
expect "and what is missing" "$(bash "$burn" report)" "no saved test result"

# --- burn verify -----------------------------------------------------------------------------------
if command -v sandbox-exec >/dev/null 2>&1 && sandbox-exec -p '(version 1)(allow default)' true 2>/dev/null; then
  before=$(git -C "$app" for-each-ref; git -C "$app" status --porcelain)
  out=$(bash "$burn" verify app "burn/$day-fix"; echo "rc=$?")
  expect "a good branch passes" "$out" "verified: passed (1 passed, 0 failed); its tests fail on the old code, as they should"
  expect "and says so to scripts" "$out" "rc=0"
  expect "a test that proves nothing is called out" "$(bash "$burn" verify app "burn/$day-weak")" "WARNING: its tests also pass on the old code"
  out=$(bash "$burn" verify app "burn/$day-broken"; echo "rc=$?")
  expect "a failure is a failure" "$out" "FAILED (exit 1)"
  expect "to scripts too" "$out" "rc=1"
  [ -e "$HOME/escape" ] && { fail=$((fail + 1)); echo "FAIL a branch's tests can't write outside the copy"; } || pass=$((pass + 1))
  expect "the repository is as it was" "$(git -C "$app" for-each-ref; git -C "$app" status --porcelain)" "$before"
  expect "report prefers it to the run's word" "$(bash "$burn" report)" "verified: passed"
  git -C "$app" checkout -q -b net main
  # shellcheck disable=SC2016
  # 192.0.2.1 is reserved for documentation, so nothing answers there even if this fails.
  printf 'out=$(perl -MSocket -e %s 2>&1); echo "$out"; case "$out" in *"away: Operation not permitted"*"here: ok"*) ;; *) exit 1 ;; esac\n' "'"'
    socket(A, PF_INET, SOCK_DGRAM, 0); print "away: ", (connect(A, sockaddr_in(9, inet_aton("192.0.2.1"))) ? "ok" : $!), "\n";
    socket(S, PF_INET, SOCK_STREAM, 0); bind(S, sockaddr_in(0, INADDR_LOOPBACK)); listen(S, 1); ($p) = sockaddr_in(getsockname(S));
    socket(B, PF_INET, SOCK_STREAM, 0); print "here: ", (connect(B, sockaddr_in($p, INADDR_LOOPBACK)) ? "ok" : $!), "\n";'"'" >"$app/tests/net.test.sh"
  git -C "$app" add -A && git -C "$app" commit -qm net && git -C "$app" branch "burn/$day-net" && git -C "$app" checkout -q main
  expect "no network for a branch's tests" "$(bash "$burn" verify app "burn/$day-net")" "verified: passed"
  git -C "$app" branch -q -D "burn/$day-net" net
  sed '/test app/d' "$home/config.md" >"$tmp/c" && cp "$tmp/c" "$home/config.md"
  expect "no test command is said, not guessed" "$(bash "$burn" verify app "burn/$day-fix")" "- test app: <command>"
else
  echo "SKIP verify: no sandbox-exec here"
  expect "without a sandbox it doesn't run" "$(bash "$burn" verify 2>&1)" "--unsandboxed"
fi
expect "an unknown repository is named" "$(bash "$burn" verify nope 2>&1)" "no repository named nope"

# --- burn review -----------------------------------------------------------------------------------
tip=$(git -C "$app" rev-parse --short=7 "burn/$day-fix")
card() { # branch slug, tip
  printf '### app · `burn/%s-%s`\n<!-- id: br-app-%s · kind: branch -->\n**What it does.** A thing. Tip `%s`.\n- [ ] **Merge**\n- [ ] Needs changes (say what in the note)\n- [ ] Bin\n- [ ] Defer\n**Note:**\n\n' "$day" "$1" "$1" "$2"
}
inbox() {
  {
    printf '# Burn inbox\n\n## Decide\n\n### app · Which one?\n<!-- id: app-q -->\n**Question.** Which?\n- [ ] **A. The first (recommended).** It is\n      longer than one line.\n- [ ] **B. The second.** Short.\n- [ ] Drop the question\n**Note:**\n\n## Review\n\n'
    card fix "$tip"
    card weak 0000000
    printf '## Jobs\n\n### app · Do it\n- [x] Done\n**Note:**\n\n## Done\n\n### old\n- [ ] never\n'
  } >"$home/INBOX.md"
}
inbox
review() { printf "$1" | bash "$burn" review 2>&1; }
out=$(review 'q\n')
expect "an option is shown whole" "$out" "A. The first (recommended). It is longer than one line."
expect "stopping changes nothing" "$out" "0 answered, 3 still open"
refute "an answered card isn't asked again" "$(review 's\ns\ns\n')" "Do it"
out=$(review '1\nwith a note\n1\ns\n')
expect "a choice is saved" "$(cat "$home/INBOX.md")" "- [x] **A. The first (recommended).** It is"
expect "with its note" "$(cat "$home/INBOX.md")" "**Note:** with a note"
expect "Merge is tied to the commit" "$(cat "$home/INBOX.md")" "Approved at $(git -C "$app" rev-parse "burn/$day-fix")."
expect "one box a card" "$(grep -c '^- \[x\]' "$home/INBOX.md")" 3
expect "and written where the guard looks" "$(cat "$home/INBOX.md")" "kind: branch · tip: $(git -C "$app" rev-parse "burn/$day-fix") -->"
# What review writes is what the guard accepts, for that commit only.
merging() { printf '{"session_id":"run-2","cwd":"%s","tool_name":"Bash","tool_input":{"command":"git merge --no-ff %s"}}' "$app" "$1" | bash "$s/guard.sh" 2>&1; }
usage
bash "$s/start.sh" --run run-2 >/dev/null
refute "the guard lets the next run merge it" "$(merging "burn/$day-fix")" '"deny"'
expect "but not one left open" "$(merging "burn/$day-weak")" '"deny"'
was=$(git -C "$app" rev-parse "burn/$day-fix")
git -C "$app" update-ref "refs/heads/burn/$day-fix" "$(git -C "$app" -c user.name=t -c user.email=t@example.com commit-tree "$was^{tree}" -p "$was" -m later)"
expect "nor the same branch with a later commit" "$(merging "burn/$day-fix")" '"deny"'
git -C "$app" update-ref "refs/heads/burn/$day-fix" "$was"
bash "$s/stop.sh" run-2 >/dev/null
expect "the rest stays open" "$out" "2 answered, 1 still open"
out=$(review '1\ns\n')
expect "a branch that moved can't be approved" "$out" "Not marked: the card describes commit 0000000"
expect "and isn't" "$(grep -c '^- \[x\]' "$home/INBOX.md")" 3
out=$(review '2\n\ns\n')
expect "Needs changes needs a reason" "$out" "needs to know what to change"
out=$(review '3\nToo \033[31mrisky for now\n')
expect "a Bin is saved" "$out" "Saved: Bin"
expect "its reason is a lesson" "$(tail -n 1 "$home/lessons.md")" "I turned down \"app · \`burn/$day-weak\`\". Reason: Too [31mrisky for now"
refute "without control characters" "$(cat "$home/lessons.md" "$home/INBOX.md")" $'\033'
git -C "$app" rev-parse -q --verify "burn/$day-weak" >/dev/null && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL review deletes nothing"; }
expect "nothing left" "$(review '')" "0 answered, 0 still open"
{ inbox; } && sed 's/^- \[ \] Defer/- [x] Defer/' "$home/INBOX.md" >"$tmp/i" && printf '## Review\n\n' >"$home/INBOX.md" && card fix "$tip" | sed 's/^- \[ \] Defer/- [x] Defer/; s/^\*\*Note:\*\*$/**Reopened 2026-12-02:**\n- [ ] **Merge**\n- [ ] Bin/' >>"$home/INBOX.md"
review '1\n' >/dev/null
expect "a reopened card is answered in its new set" "$(sed -n '/Reopened/,$p' "$home/INBOX.md")" "- [x] **Merge**"
mkdir "$home/run.lock"
expect "not during a run" "$(review '')" "a run is active"
rmdir "$home/run.lock"
expect "one repository at a time" "$(bash "$burn" review other </dev/null)" "0 answered"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

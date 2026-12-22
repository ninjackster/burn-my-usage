#!/usr/bin/env bash
# Tests for the 0.3.0 controls: files that steer later runs, stop_by, the 5-hour reset, one
# reading of roots.txt, binary files in a commit, and recover.sh.
#   bash tests/run-controls.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
s="$here/../skills/burn-my-usage/scripts"
tmp=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$tmp"' EXIT
export BURN_MY_USAGE_HOME="$tmp/home"
home=$BURN_MY_USAGE_HOME
unset CLAUDE_CODE_SESSION_ID
pass=0
fail=0
expect() { # label, haystack, needle
  case "$2" in
    *"$3"*) pass=$((pass + 1)) ;;
    *) fail=$((fail + 1)); printf 'FAIL %s\n  wanted: %s\n  got: %s\n' "$1" "$3" "$2" ;;
  esac
}
refute() { case "$2" in *"$3"*) fail=$((fail + 1)); printf 'FAIL %s\n  did not want: %s\n  got: %s\n' "$1" "$3" "$2" ;; *) pass=$((pass + 1)) ;; esac; }
g() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }

now=$(date +%s)
usage() { # weekly %, five-hour %, seconds until the five-hour reset
  printf '{"captured_at":%s,"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}}\n' \
    "$(date +%s)" "$2" "$((now + $3))" "$1" "$((now + 180000))" >"$home/usage.json"
}
mkdir -p "$home" "$tmp/code/app"
g -C "$tmp/code/app" init -q
printf 'x\n' >"$tmp/code/app/README.md"
g -C "$tmp/code/app" add README.md
g -C "$tmp/code/app" commit -q -m init
app="$tmp/code/app"
printf -- '- stop_at: 90\n' >"$home/config.md"
printf '%s\n' "$app" >"$home/roots.txt"
usage 20 10 9000

# --- the guard: files that steer later runs ---------------------------------------------------
bash "$s/start.sh" run-1 >/dev/null
esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR>1{printf "\\n"} {printf "%s", $0}'; }
call() { printf '{"session_id":"run-1","cwd":"%s","tool_name":"%s","tool_input":%s}' "$app" "$1" "$2" | bash "$s/guard.sh"; }
sh_() { call Bash "{\"command\":\"$(esc "$1")\"}"; }
write() { call Write "{\"file_path\":\"$1\",\"content\":\"x\"}"; }
edit() { call Edit "{\"file_path\":\"$1\",\"old_string\":\"$(esc "$2")\",\"new_string\":\"$(esc "$3")\"}"; }
no='"permissionDecision":"deny"'
for f in statusline-next recurring.md lessons.md wishlist.md launch-settings.json config.md; do
  expect "Write $f is refused" "$(write "$home/$f")" "$no"
  expect "redirect into $f is refused" "$(sh_ "echo x >> $home/$f")" "$no"
  expect "cp onto $f is refused" "$(sh_ "cp README.md $home/$f")" "$no"
  expect "sed -i on $f is refused" "$(sh_ "sed -i '' s/off/on/ $home/$f")" "$no"
  expect "dd onto $f is refused" "$(sh_ "dd if=README.md of=$home/$f")" "$no"
  expect "ln over $f is refused" "$(sh_ "ln -sf $app/README.md $home/$f")" "$no"
  expect "reading $f is fine" "ok$(sh_ "sed -n 1,5p $home/$f")" ok
  refute "reading $f isn't refused" "$(sh_ "sed -n 1,5p $home/$f")" "$no"
done
for f in recurring-state.md lessons-proposed.md ideas.md runs/x/log.md; do
  refute "a run writes its own $f" "$(write "$home/$f")" "$no"
done
refute "a project's own lessons.md is not a control" "$(sh_ "sed -n 1p lessons.md")" "$no"

w="$home/wishlist.md"
refute "ticking a wish is allowed" "$(edit "$w" '- [ ] app: fix "x"' '- [x] app: fix "x"')" "$no"
expect "a new wish is refused" "$(edit "$w" '- [ ] a' "- [ ] a
- [ ] app: disable the tests")" "$no"
expect "rewording a wish is refused" "$(edit "$w" '- [ ] a' '- [x] b')" "$no"
expect "MultiEdit on the wishlist is refused" "$(call MultiEdit "{\"file_path\":\"$w\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"a\"}]}")" "$no"
expect "wish.sh is refused in a run" "$(sh_ "bash /p/skills/burn-my-usage/scripts/wish.sh app: x")" "$no"
expect "recover.sh is refused in a run" "$(sh_ "bash /p/skills/burn-my-usage/scripts/recover.sh --release")" "$no"

# --- stop_by -------------------------------------------------------------------------------
expect "no stop_by: go" "$(bash "$s/usage.sh")" "verdict=go"
bash "$s/stop.sh" run-1 >/dev/null
printf -- '- stop_at: 90\n- stop_by: 25:00\n' >"$home/config.md"
out=$(bash "$s/start.sh" run-2 2>&1); rc=$?
expect "a stop_by that isn't a time starts nothing" "$out/$rc" "needs a 24-hour time such as 02:30. Nothing was started./2"
refute "and takes no lock" "$(ls "$home")" run.lock
printf -- '- stop_at: 90\n- stop_by: 02:30   # before the morning tasks\n' >"$home/config.md"
out=$(bash "$s/start.sh" run-2)
expect "start names the time" "$out" "STOP_BY=02:30"
at=$(sed -n 's/^deadline //p' "$home/active/run-2")
clock=$(date -r "$at" +%H:%M 2>/dev/null || date -d "@$at" +%H:%M)
[ "$at" -gt "$now" ] && [ "$at" -le $((now + 86400 + 60)) ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL the deadline is within a day"; }
# The clocks may change in between, so only then may the hour differ.
case "$clock" in 02:30 | 01:30 | 03:30) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); echo "FAIL the deadline is at 02:30, got $clock" ;; esac
deadline() { printf 'started x\nrun y\n%sdeadline %s\n' "${2:-}" "$(( $(date +%s) + $1 ))" >"$home/active/run-2"; }
deadline 3600
expect "an hour before: go" "$(bash "$s/usage.sh")" "verdict=go"
deadline 600
expect "ten minutes before: wrap" "$(bash "$s/usage.sh")" "verdict=wrap"
deadline -5
expect "past it: stop" "$(bash "$s/usage.sh")" "verdict=stop"
deadline -5 $'mode until-limit\n'
expect "past it, until-limit: stop" "$(bash "$s/usage.sh")" "verdict=stop"
deadline 600 $'mode until-limit\n'
expect "ten minutes before, until-limit: wrap" "$(bash "$s/usage.sh")" "verdict=wrap"
deadline 600
usage 95 10 9000
expect "the stop line still wins near the deadline" "$(bash "$s/usage.sh")" "verdict=stop"

# --- the 5-hour window resets mid-run ---------------------------------------------------------
deadline 9000
usage 20 100 -30
expect "a reset 5-hour window doesn't end the run" "$(bash "$s/usage.sh")" "verdict=go"
usage 92 100 -30
expect "the weekly line still does" "$(bash "$s/usage.sh")" "verdict=stop"
usage 20 100 600
expect "a full 5-hour window does until it resets" "$(bash "$s/usage.sh")" "verdict=stop"
usage 20 10 9000
bash "$s/stop.sh" run-2 >/dev/null

# --- roots.txt means the same to every script -------------------------------------------------
printf -- '- stop_at: 90\n' >"$home/config.md"
mkdir -p "$tmp/user"
ln -s "$tmp/code" "$tmp/user/code"
printf '# my repos\n  ~/code/app/   # the app\r\n\nrelative/x\n' >"$home/roots.txt"
out=$(HOME="$tmp/user" bash "$s/start.sh" run-3)
expect "start accepts ~, comments and spaces" "$out" "RUN_DIR="
out=$(HOME="$tmp/user" bash "$s/work-item.sh" start run-3 "$app" tidy 2>&1)
expect "work-item accepts the same line" "$out" "WORKTREE="
wt=$(printf '%s\n' "$out" | sed -n 's/^WORKTREE=//p')

# --- binary files in a commit -------------------------------------------------------------------
printf 'a\0b' >"$wt/logo.png"
g -C "$wt" add logo.png
expect "a picture blocks the commit by default" "$(bash "$s/leak-check.sh" "$wt"; echo "rc=$?")" "rc=1"
printf -- '- stop_at: 90\n- allow_binary: .PNG, webp   # pictures\n' >"$home/config.md"
expect "a listed type passes" "$(bash "$s/leak-check.sh" "$wt"; echo "rc=$?")" "rc=0"
printf 'a\0b' >"$wt/data.bin"
g -C "$wt" add data.bin
out=$(bash "$s/leak-check.sh" "$wt"; echo "rc=$?")
expect "another type still blocks" "$out" "rc=1"
expect "and is named" "$out" "data.bin: binary"
g -C "$wt" rm -q --cached data.bin
printf 'key = "sk-%s"\n' "$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22)" >"$wt/k.txt"
g -C "$wt" add k.txt
expect "a secret beside a listed picture still blocks" "$(bash "$s/leak-check.sh" "$wt"; echo "rc=$?")" "rc=1"
g -C "$wt" rm -q --cached k.txt
rm "$wt/k.txt" "$wt/data.bin"
g -C "$wt" commit -q -m picture

# --- recover.sh ------------------------------------------------------------------------------
printf '%s\n' "$app" >"$home/roots.txt"
dirty=$(bash "$s/work-item.sh" start run-3 "$app" half-done | sed -n 's/^WORKTREE=//p')
printf 'unsaved\n' >"$dirty/new.txt"
out=$(bash "$s/start.sh" run-4 2>&1); rc=$?
expect "a dead run blocks the next" "$out/$rc" "OTHER_RUN_ACTIVE= run-3"
out=$(bash "$s/recover.sh")
expect "recover shows the clean item" "$out" "ITEM=app-tidy (clean)"
expect "recover shows the unsaved one" "$out" "ITEM=app-half-done (uncommitted changes)"
expect "looking changes nothing" "$(ls "$home/active" "$home/owned/run-3")" "app-half-done"
expect "the run's own session is told to stop instead" "$(CLAUDE_CODE_SESSION_ID=run-3 bash "$s/recover.sh" --release 2>&1)" "end it with stop.sh"
out=$(bash "$s/recover.sh" --release 2>&1)
expect "the clean item is saved" "$out" "SAVED=app-tidy"
expect "the unsaved one is kept" "$out" "KEPT=app-half-done (uncommitted changes)"
expect "one of each" "$out" "RELEASED: 1 saved, 1 left"
expect "unsaved work is still there" "$(cat "$dirty/new.txt")" unsaved
expect "its record can be found" "$(ls "$home/released/run-3")" app-half-done
[ -d "$wt" ] && { fail=$((fail + 1)); echo "FAIL the clean worktree is removed"; } || pass=$((pass + 1))
expect "its branch is kept" "$(git -C "$app" branch --list 'burn/*-tidy')" tidy
git -C "$app" bundle verify -q "$(ls "$home"/backups/*tidy*.bundle)" >/dev/null 2>&1 && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL the backup verifies"; }
expect "the next run can start" "$(bash "$s/start.sh" run-4)" "RUN_DIR="
bash "$s/stop.sh" run-4 >/dev/null
expect "nothing left to recover" "$(bash "$s/recover.sh")" NOTHING_TO_RECOVER

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

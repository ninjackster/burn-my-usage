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

# By another route: a link to the home, a folder as the target, other spellings.
ln -s "$home" "$tmp/link"
mkdir -p "$tmp/x/sub"
printf 'x\n' >"$tmp/x/recurring.md"
ln -s "$home/lessons.md" "$tmp/x/notes"
expect "Write through a link to the home" "$(write "$tmp/link/statusline-next")" "$no"
expect "Edit through a link to the home" "$(edit "$tmp/link/recurring.md" off on)" "$no"
expect "Write to a link that is a control" "$(write "$tmp/x/notes")" "$no"
expect "redirect through a link" "$(sh_ "echo x > $tmp/link/recurring.md")" "$no"
expect "the wishlist through a link" "$(edit "$tmp/link/wishlist.md" a b)" "$no"
expect "a ticked inbox box through a link" "$(edit "$tmp/link/INBOX.md" '- [ ] **Merge**' '- [x] **Merge**')" "$no"
for c in "cp $tmp/x/recurring.md $home/" "cd $home && cp $tmp/x/recurring.md ." "mv $tmp/x/config.md $home" \
  "cp -R $tmp/x/. $home/" "cp $tmp/x/recurring.md $tmp/link/" "echo x >| $home/recurring.md" \
  "cp e $home/recurring\\.md" "cp e $home/recurring.m[d]" "rm $home/lesson*.md" "gsed -i s/a/b/ $home/config.md" \
  "sed -i '' -e s/a/b/ $home/config.md" "sed -i.bak s/a/b/ $home/config.md" "sed -n -i s/a/b/ $home/config.md"; do
  expect "refused: $c" "$(sh_ "$c")" "$no"
done
for f in CLAUDE.md CLAUDE.local.md AGENTS.md .mcp.json .claude/settings.json; do
  expect "a run can't leave $f in the home" "$(write "$home/$f")" "$no"
done
mkdir -p "$home/worktrees/run-1/app-x/docs"
wtx="$home/worktrees/run-1/app-x"
for c in "sed -i '' 's|https://example.com/a/.github/workflows/ci.yml|X|' README.md" "sed -i '' s/.claude/.agents/ docs/a.md" \
  "ln -s ../shared/x.md docs/x.md" "sed -n -e's/title//p' $home/wishlist.md" "cp README.md docs/" "sed -i '' s/a/b/ CLAUDE.md"; do
  refute "allowed in a worktree: $c" "$(sh_ "cd $wtx && $c")" "$no"
done

w="$home/wishlist.md"
refute "ticking a wish is allowed" "$(edit "$w" '- [ ] app: fix "x"' '- [x] app: fix "x"')" "$no"
expect "a new wish is refused" "$(edit "$w" '- [ ] a' "- [ ] a
- [ ] app: disable the tests")" "$no"
expect "unticking a wish is refused" "$(edit "$w" '- [x] a' '- [ ] a')" "$no"
expect "ticking every match is refused" "$(call Edit "{\"file_path\":\"$w\",\"old_string\":\"[ ]\",\"new_string\":\"[x]\",\"replace_all\":true}")" "$no"
expect "sed's w command is refused on a control" "$(sh_ "sed -n 'w $home/config.md' README.md")" "$no"
expect "and as a flag of s" "$(sh_ "cd $home && sed 's/a/b/w config.md' x")" "$no"
refute "sed's w command elsewhere is fine" "$(sh_ "sed -n 's/new /old /p' README.md")" "$no"
refute "a link to a folder above is fine" "$(sh_ "ln -s ../shared/node_modules node_modules")" "$no"
expect "a link would give a control a second name" "$(sh_ "ln -s $home/lessons.md notes")" "$no"
expect "rewording a wish is refused" "$(edit "$w" '- [ ] a' '- [x] b')" "$no"
expect "MultiEdit on the wishlist is refused" "$(call MultiEdit "{\"file_path\":\"$w\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"a\"}]}")" "$no"
expect "wish.sh is refused in a run" "$(sh_ "bash /p/skills/burn-my-usage/scripts/wish.sh app: x")" "$no"
expect "recover.sh is refused in a run" "$(sh_ "bash /p/skills/burn-my-usage/scripts/recover.sh --release")" "$no"

# --- stop_by -------------------------------------------------------------------------------
expect "no stop_by: go" "$(bash "$s/usage.sh")" "verdict=go"
expect "however they are called" "$(sh_ "cd /p/scripts && bash wish.sh app: x")" "$no"
expect "or reached" "$(sh_ "/p/scripts/./recover.sh")" "$no"
expect "and so is ./burn" "$(sh_ "./burn wish app: x")" "$no"
bash "$s/stop.sh" run-1 >/dev/null
# BURN IT ALL lasts for one run, even where the arm can't be deleted.
mkdir -p "$home/burn-it-all"
: >"$home/burn-it-all/run-1"
bash "$s/start.sh" run-1 >/dev/null
expect "an arm raises the line" "$(bash "$s/usage.sh")" "stop_at=100"
chmod a-w "$home/burn-it-all"
bash "$s/stop.sh" run-1 >/dev/null
sleep 1
bash "$s/start.sh" run-1 >/dev/null
[ -w "$home/burn-it-all" ] || expect "a spent arm doesn't" "$(bash "$s/usage.sh")" "stop_at=90"
chmod u+w "$home/burn-it-all"
rm -f "$home/burn-it-all/run-1"
bash "$s/stop.sh" run-1 >/dev/null
printf -- '- stop_at: 90\n- stop_by: 25:00\n' >"$home/config.md"
out=$(bash "$s/start.sh" run-2 2>&1); rc=$?
expect "a stop_by that isn't a time starts nothing" "$out/$rc" "needs a 24-hour time such as 02:30. Nothing was started./2"
refute "and takes no lock" "$(ls "$home")" run.lock
printf -- '- stop_at: 90\n- stop_by: 02:30   # before the morning tasks\n' >"$home/config.md"
expect "stop_by on another host is refused, not ignored" "$(BMU_HOST=codex bash "$s/start.sh" run-2 2>&1)" "Claude Code only"
out=$(bash "$s/start.sh" run-2)
expect "start names the time" "$out" "STOP_BY=02:30"
at=$(sed -n 's/^deadline //p' "$home/active/run-2")
clock=$(date -r "$at" +%H:%M 2>/dev/null || date -d "@$at" +%H:%M)
[ "$at" -gt "$now" ] && [ "$at" -le $((now + 86400 + 60)) ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL the deadline is within a day"; }
# 02:30 doesn't exist on the night the clocks go forward.
case "$clock" in 02:30 | 03:30) pass=$((pass + 1)) ;; *) fail=$((fail + 1)); echo "FAIL the deadline is at 02:30, got $clock" ;; esac
# Clock changes, in a zone that has them: the night of 13 March 2027 loses an hour, and the
# night of 31 October 2026 gains one. date is stood in for so that "now" is 23:00 the day before.
for when in "1805007600 2027-03-14" "1793511600 2026-11-01"; do
  got=$(
    export TZ=PST8PDT,M3.2.0,M11.1.0
    . "$s/lib.sh"
    start=${when%% *}
    date() {
      if [ "$1" = '+%s %H %M %S' ]; then
        command date -r "$start" "$1" 2>/dev/null || command date -d "@$start" "$1"
      else command date "$@"; fi
    }
    next_clock_time 06:00
    unset -f date
    date -r "$REPLY" '+%F %H:%M' 2>/dev/null || date -d "@$REPLY" '+%F %H:%M'
  )
  expect "06:00 after the clocks change on ${when#* }" "$got" "${when#* } 06:00"
done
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

# --- a last-night run ----------------------------------------------------------------------------
arm() { mkdir -p "$home/burn-it-all"; printf '%s\nlast-night %s\n' "$(date +%s)" "$(($(date +%s) + $1))" >"$home/burn-it-all/run-2"; }
bash "$s/stop.sh" run-2 >/dev/null
arm 600
out=$(bash "$s/start.sh" --run run-2 2>&1)
expect "too close to the reset starts nothing" "$out" "Nothing was started"
refute "and takes no lock" "$(ls "$home")" run.lock
arm 7200
out=$(bash "$s/start.sh" --run run-2)
expect "start says it is a last-night run" "$out" "LAST_NIGHT=on"
refute "and doesn't promise stop_by" "$out" "STOP_BY="
at=$(sed -n 's/^deadline //p' "$home/active/run-2")
expect "it ends 15 minutes before the reset" "$at" "$(($(sed -n 's/^last-night //p' "$home/burn-it-all/run-2") - 900))"
now=$(date +%s)
week() { printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":%s,"resets_at":%s}}}\n' "$(date +%s)" "$1" "$(($(date +%s) + $2))" >"$home/usage.json"; }
week 95 7200
out=$(bash "$s/usage.sh")
expect "past the usual line it goes on" "$out" "verdict=go"
expect "to 100%" "$out" "stop_at=100"
deadline 90000
arm 1500
week 95 1500
expect "it wraps up near the end, whatever the run's marker says" "$(bash "$s/usage.sh")" "verdict=wrap"
arm 800
week 95 800
out=$(bash "$s/usage.sh")
expect "and stops before the reset" "$out" "verdict=stop"
expect "saying why" "$out" "just before the weekly reset"
arm 7200
week 1 604800
expect "a week that reset early ends it" "$(bash "$s/usage.sh")" "a new week has started"
week 95 7200
printf '{"session_id":"run-2","prompt":"BURN IT ALL"}' | bash "$s/burn-it-all.sh" >/dev/null
expect "typing BURN IT ALL keeps its stop time" "$(cat "$home/burn-it-all/run-2")" "last-night "
expect "a run can't write its arm" "$(call Write "{\"file_path\":\"$home/burn-it-all/run-2\",\"content\":\"x\"}" | tr -d '\n')" "deny"
bash "$s/stop.sh" run-2 >/dev/null
refute "it lasts for one run" "$(ls "$home/burn-it-all")" run-2
bash "$s/start.sh" --run run-2 >/dev/null
week 20 90000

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
printf '%s/c#/app\n#%s/off\n' "$tmp" "$tmp" >"$home/roots.txt"
expect "a # inside a name is part of it" "$(BURN_MY_USAGE_HOME=$home bash -c '. "$1"; read_roots' _ "$s/lib.sh")" "c#/app"
refute "a commented line is skipped" "$(bash -c '. "$1"; read_roots' _ "$s/lib.sh")" "off"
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
printf 'a\0b' >"$wt/café.png"
g -C "$wt" add .
expect "so does one with an accent in its name" "$(bash "$s/leak-check.sh" "$wt"; echo "rc=$?")" "rc=0"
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
ign=$(bash "$s/work-item.sh" start run-3 "$app" ignored | sed -n 's/^WORKTREE=//p')
printf 'local.txt\n' >"$ign/.gitignore"
g -C "$ign" add .gitignore
g -C "$ign" commit -q -m ignore
printf 'keep me\n' >"$ign/local.txt"
out=$(bash "$s/start.sh" run-4 2>&1); rc=$?
expect "a dead run blocks the next" "$out/$rc" "OTHER_RUN_ACTIVE= run-3"
out=$(bash "$s/recover.sh")
expect "recover shows the clean item" "$out" "ITEM=app-tidy (clean)"
expect "recover shows the unsaved one" "$out" "ITEM=app-half-done (uncommitted changes)"
expect "looking changes nothing" "$(ls "$home/active" "$home/owned/run-3")" "app-half-done"
expect "the run's own session is told to stop instead" "$(CLAUDE_CODE_SESSION_ID=run-3 bash "$s/recover.sh" --release 2>&1)" "end it with stop.sh"
expect "a session nobody can check needs --closed" "$(bash "$s/recover.sh" --release 2>&1)" "add --closed"
sleep 60 & live=$!
printf 'launcher %s %s\n' "$live" "$(LC_ALL=C ps -o lstart= -p "$live" 2>/dev/null)" >>"$home/active/run-3"
if [ -n "$(LC_ALL=C ps -o lstart= -p "$live" 2>/dev/null)" ]; then
  expect "a live run is never released" "$(bash "$s/recover.sh" --release --closed 2>&1)" STILL_RUNNING
  expect "and keeps its marker" "$(ls "$home/active")" run-3
fi
kill "$live"; wait "$live" 2>/dev/null
out=$(bash "$s/recover.sh" --release --closed 2>&1)
expect "the clean item is saved" "$out" "SAVED=app-tidy"
expect "the unsaved one is kept" "$out" "KEPT=app-half-done (uncommitted changes)"
expect "counted" "$out" "RELEASED: 2 saved, 1 left"
expect "ignored files are kept" "$(cat "$ign/local.txt")" "keep me"
expect "unsaved work is still there" "$(cat "$dirty/new.txt")" unsaved
expect "its record can be found" "$(ls "$home/released/run-3")" app-half-done
[ -d "$wt" ] && { fail=$((fail + 1)); echo "FAIL the clean worktree is removed"; } || pass=$((pass + 1))
expect "its branch is kept" "$(git -C "$app" branch --list 'burn/*-tidy')" tidy
git -C "$app" bundle verify -q "$(ls "$home"/backups/*tidy*.bundle)" >/dev/null 2>&1 && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL the backup verifies"; }
expect "the next run can start" "$(bash "$s/start.sh" run-4)" "RUN_DIR="
bash "$s/stop.sh" run-4 >/dev/null
mkdir -p "$home/run.lock" "$home/active/codex"
printf 'codex\nc-1\nc-1\n' >"$home/run.lock/owner"
expect "another host's lock is left alone" "$(bash "$s/recover.sh" --release --closed 2>&1)$(ls "$home/run.lock")" "another host holds the run lock"
rm -r "$home/run.lock" "$home/active/codex"
expect "nothing left to recover" "$(bash "$s/recover.sh")" NOTHING_TO_RECOVER

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

#!/usr/bin/env bash
# Page-long commands are checked in time, and to their end. The hook has 15 seconds: past that Claude Code
# refuses the call without a reason or, before 2.1.295, runs it unchecked. In bash 3.2 (macOS) a command of
# 120 lines with quotes in it used to take the guard 20 to 48 seconds. Newer versions never were that slow,
# so for the times this suite says little unless bash is 3.2.
# Synthetic hook inputs only: none of the commands are executed.
#   bash tests/guard-speed.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
guard=${GUARD:-"$here/../skills/burn-my-usage/scripts/guard.sh"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
home="$tmp/home"
export BURN_MY_USAGE_HOME="$home"
mkdir -p "$tmp/code" "$home/active" "$home/runs"
git init -q -b burn/2026-12-29-pages "$tmp/repo"
printf 'active\n' >"$home/active/speed"
printf '%s\n' "$tmp/code" "$tmp/repo" >"$home/roots.txt"
printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":10,"resets_at":%s}}}' "$(date +%s)" "$(($(date +%s) + 86400))" >"$home/usage.json"
pass=0 fail=0
limit=12 # seconds, of the hook's 15
# bash 3.2 is slow at text in UTF-8, which is what macOS uses, and not in the C locale.
utf8="none, so the times say nothing"
for l in "${LC_ALL:-}" "${LANG:-}" C.UTF-8 en_US.UTF-8; do
  [ -n "$l" ] && [ "$(LC_ALL=$l bash -c 's=$1; echo ${#s}' x "$(printf '\303\251')" 2>/dev/null)" = 1 ] || continue
  export LC_ALL=$l
  utf8=$l
  break
done
printf 'the guard runs in bash %s, UTF-8 locale: %s\n' "$(bash -c 'echo "$BASH_VERSION"')" "$utf8"

# The text on stdin as a JSON string. With sed: bash 3.2 is as slow at this as the guard was.
json() { sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }'; }

# Prints a line $1 times, with its number for each @.
lines() { awk -v n="$1" '{ l = $0 } END { for (i = 1; i <= n; i++) { s = l; gsub(/@/, i, s); print s } }' <<<"$2"; }

ask() { # tool, folder. The command is on stdin. Sets output and took.
  { printf '{"session_id":"speed","cwd":"%s","tool_name":"%s","tool_input":{"command":"' "$tmp/$2" "$1"; json; printf '"}}'; } >"$tmp/input"
  SECONDS=0
  output=$(bash "$guard" <"$tmp/input")
  took=$SECONDS
}

result() { # label, 0 when it is as it should be, what to show if not
  if [ "$2" = 0 ]; then pass=$((pass + 1)); else printf 'FAIL %s\n  %s\n' "$1" "$3"; fail=$((fail + 1)); fi
}

# A command in three parts: what comes first, the page, what closes it. It is allowed as it is, and refused
# for the reason given with one more command at its end.
check() { # tool, folder, label, first part, page, last part, the command to refuse, words of the reason
  local ok reason='^\{"hookSpecificOutput":\{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"burn-my-usage guard: ([^"\\[:cntrl:]]+)"\}\}$'
  ask "$1" "$2" <<<"$4$5$6"
  [ -z "$output" ]; result "allowed: $3" "$?" "$output"
  [ "$took" -le "$limit" ]; result "in time: $3" "$?" "${took}s"
  ask "$1" "$2" <<<"$4$5$6"$'\n'"$7"
  # The whole answer is one line of JSON that Claude Code can read.
  ok=1
  if [[ $output =~ $reason ]]; then case "${BASH_REMATCH[1]}" in *"$8"*) ok=0 ;; esac; fi
  result "refused at its end: $3" "$ok" "$output"
  [ "$took" -le "$limit" ]; result "refused in time: $3" "$?" "${took}s"
}
nl=$'\n'

# The last command prints a variable: in quotes it would only be text, as all of the page is.
check Bash code 'a script in single quotes' "node -e '" \
  "$(lines 120 '  const part@ = { name: "part @", path: `src/${dir}/@.js`, end: /\\.(js|ts)$/ };')" "'" \
  'echo "it is" $GITHUB_TOKEN' 'expands a variable that looks like a secret'

# Both kinds of quote in one word.
check Bash code 'a script in double quotes, with both kinds and escapes in it' 'node -e "' \
  "$(lines 120 'const re@ = /^\\d+\\.js$/, text@ = \"it'\''s part @\\n\";')" '"' \
  "rm \"$home/\"'config.md'" 'changes a run control'

check Bash repo 'a commit message that names config.md' "git commit -m \"Notes$nl$nl" \
  "$(lines 120 '- see https://example.com/docs//a/@: it'\''s in \"part @\" of docs/config.md, not ~/notes/@.md')" '"' \
  "python3 -c \"open('$home//config.md', 'a')\"" 'config.md in the burn home'

check Bash code 'a page of commands' '' \
  "$(lines 120 'value_@=$(basename "$file") && test -n "$value_@" || echo "no part @"')" '' \
  'git push origin main' 'push_branches is never'

check Bash code 'a page of commands for another shell' "bash -c '" \
  "$(lines 120 'npm run build --part "@" && echo "part @ is done"')" "'" \
  "bash -c 'cd src && git push origin main'" 'push_branches is never'

# Every line names the burn home, and so does the last command.
check Bash code 'a page of notes with paths in the burn home' "cat >>notes.md <<'EOF'$nl" \
  "$(lines 120 '- @: ran "'"$home"'/runs/x/@.md" and `~/.burn-my-usage/runs/@` (see wishlist.md)')" "${nl}EOF" \
  "rm \"$home/lessons.md\"" 'changes a run control'

check Bash code 'one long line with both kinds of quote' 'node -e "' \
  "$(lines 300 'f@(\"a @\", '\''b'\'');' | tr '\n' ' ')" '"' \
  'rm ".git/config"' 'is in .git, which only git changes' # the reason quotes the word, quotes and all

check Bash code 'many files in one command' 'touch ' \
  "$(lines 400 'src/part-@/index.js' | tr '\n' ' ')" '' \
  "touch \"$home/wishlist.md\"" 'a run control'

check PowerShell code 'a table for a file, from PowerShell' "Set-Content notes.csv '" \
  "$(lines 120 '@,part @,"a, b",1,2,3,4,5,6,7,8,9,10,11,12,`code @`')" "'" \
  'Get-Content src,.env' 'looks like a secret or credential file'

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

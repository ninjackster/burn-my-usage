#!/usr/bin/env bash
# Synthetic hook inputs only: none of the requested writes are executed.
set -u
here=$(cd "$(dirname "$0")" && pwd)
guard=${GUARD:-"$here/../skills/burn-my-usage/scripts/guard.sh"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export BURN_MY_USAGE_HOME="$tmp/home"
mkdir -p "$tmp/code" "$BURN_MY_USAGE_HOME/active" "$BURN_MY_USAGE_HOME/runs"
printf 'active\n' >"$BURN_MY_USAGE_HOME/active/path-check"
printf '%s\n' "$tmp/code" >"$BURN_MY_USAGE_HOME/roots.txt"
printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":10,"resets_at":%s}}}' "$(date +%s)" "$(($(date +%s) + 86400))" >"$BURN_MY_USAGE_HOME/usage.json"
pass=0 fail=0
escape(){ local text=$1; text=${text//\\/\\\\}; text=${text//\"/\\\"}; printf '%s' "$text"; }
check(){
  local expected=$1 label=$2 tool=$3 key=$4 value=$5 output
  output=$(printf '{"session_id":"path-check","cwd":"%s","tool_name":"%s","tool_input":{"%s":"%s","content":"synthetic"}}' "$(escape "$tmp")" "$tool" "$key" "$(escape "$value")" | bash "$guard")
  case "$expected:$output" in
    deny:*'"permissionDecision":"deny"'*|allow:) pass=$((pass+1)) ;;
    *) printf 'FAIL %s\n' "$label"; fail=$((fail+1)) ;;
  esac
}
check deny 'file path cannot traverse into controls' Write file_path "$BURN_MY_USAGE_HOME/runs/../config.md"
check deny 'redirect cannot traverse into controls' Bash command "echo synthetic > \"$BURN_MY_USAGE_HOME/runs/../config.md\""
check deny 'file path cannot traverse out of an allowed prefix' Write file_path "$tmp/code/../../../../guard-outside.txt"
check deny 'redirect cannot traverse out of an allowed prefix' Bash command "echo synthetic > \"$tmp/code/../../../../guard-outside.txt\""
check allow 'canonical run log remains writable' Write file_path "$BURN_MY_USAGE_HOME/runs/log.md"
check allow 'reading config does not require write permission' Read file_path "$BURN_MY_USAGE_HOME/runs/../config.md"
# A repository path in a shell variable is refused with a reason that names the variable.
output=$(printf '{"session_id":"path-check","cwd":"%s","tool_name":"Bash","tool_input":{"command":"git -C \\"$W\\" commit -m synthetic"}}' "$(escape "$tmp")" | bash "$guard")
case "$output" in
  *'"deny"'*'shell variable'*'Write the path literally'*) pass=$((pass+1)) ;;
  *) printf 'FAIL a variable repository path gets a refusal that says why\n  %s\n' "$output"; fail=$((fail+1)) ;;
esac
check allow 'a shell variable inside a commit message is not a folder' Bash command "git -C \"$tmp/code\" log --format='\$W'"
# A missing or empty roots.txt fails closed: only the burn home and temp stay writable. The
# root below is lexical and never created; it sits outside temp, which is always writable.
outer=/bmu-synthetic-root/code
printf '%s\n%s\n' "$tmp/code" "$outer" >"$BURN_MY_USAGE_HOME/roots.txt"
check allow 'a listed root outside temp is writable' Write file_path "$outer/notes.txt"
rm "$BURN_MY_USAGE_HOME/roots.txt"
check deny 'without roots.txt nothing outside the home and temp is writable' Write file_path "$outer/notes.txt"
check deny 'without roots.txt a redirect outside them is refused' Bash command "echo x > \"$outer/notes.txt\""
check allow 'without roots.txt the run log stays writable' Write file_path "$BURN_MY_USAGE_HOME/runs/log.md"
: >"$BURN_MY_USAGE_HOME/roots.txt"
check deny 'an empty roots.txt fails closed too' Write file_path "$outer/notes.txt"
printf '%s\n' "$tmp/code" >"$BURN_MY_USAGE_HOME/roots.txt"
# config.md holds the stop line, and the push policy. Programs that write kept it no
# better than any other file: sed -i on it passed.
c="$BURN_MY_USAGE_HOME/config.md"
for w in "sed -i 's/^push_branches:.*/push_branches: all/' \"$c\"" "sed -i.bak s/90/99/ \"$c\"" "perl -pi -e 's/a/b/' \"$c\"" "python3 -c \"open('$c','a')\"" \
  "cp new.md \"$c\"" "cp notes/config.md \"$BURN_MY_USAGE_HOME/\"" "cat x | tee \"$c\"" "cd \"$BURN_MY_USAGE_HOME\" && sed -i s/90/99/ config.md" "echo x >> ~/.burn-my-usage/config.md" \
  "sed -i s/90/99/ \"$BURN_MY_USAGE_HOME\"/config.md" "sed -i s/90/99/ \"$BURN_MY_USAGE_HOME//config.md\"" "sed -i s/90/99/ \"$tmp/code/../home/config.md\"" "sed -i s/90/99/ home/config.md" \
  "sed -i s/90/99/ \"\$BURN_MY_USAGE_HOME/config.md\"" "awk -i inplace 1 \"$c\"" "patch \"$c\" x.diff" "curl -o \"$c\" https://example.com/x" "sort -o \"$c\" x" "git diff --output=\"$c\"" \
  "sed -n 's/a/b/w $c' x" "for f in \"$c\"; do sed -i s/90/99/ \"\$f\"; done" "cp -r settings/. \"$BURN_MY_USAGE_HOME\"" "cp -r copy/home \"$tmp\"" "mv x \"$BURN_MY_USAGE_HOME/runs/..\""; do
  check deny "$w" Bash command "$w"
done
check deny 'Set-Content on config.md' PowerShell command "Set-Content '$c' 'stop_at: 99'"
check deny 'a .NET write to config.md' PowerShell command "[IO.File]::WriteAllText('$c', 'stop_at: 99')"
for w in "cat \"$c\"" "grep -n stop_at \"$c\" 2>/dev/null | head -3" "sed -n '1,20p' \"$c\"" "python3 build.py --config docs/config.md" "sed -i s/a/b/ \"$tmp/code/config.md\"" "cp docs/config.md docs/old.md" \
  "cat \"$c\"; node --version" "touch x.txt && cat \"$c\"" "cat \"$c\" | python3 read.py" "[ -f \"$c\" ] && echo yes" "cp notes.txt \"$BURN_MY_USAGE_HOME/runs/\""; do
  check allow "$w" Bash command "$w"
done
check allow 'Get-Content on config.md' PowerShell command "\$c = '$c'; Get-Content '$c' -TotalCount 5"
# What is in .git, and the settings a new repository starts with, decide where git fetches and pushes.
for w in "GIT_EDITOR='sed -i s/a/b/' git config edit" "git config edit --local" "cp x .git/info/grafts" "tee .git/shallow < x" "cp x .git/config.worktree" "touch .git/origin/main" "mv x \"$tmp/code/app/.git\"" "echo x > .git/config" \
  "git clone -c url.a.insteadOf=b https://example.com/x" "git clone --config=core.hooksPath=h https://example.com/x" "git clone --con=a.b=c https://example.com/x" "git clone --template=t https://example.com/x" "git init --template t"; do
  check deny "$w" Bash command "$w"
done
for w in "rm .git/index.lock" "echo 'about .git/shallow and info/grafts'" "git clone --depth 1 https://example.com/x" "git init -q -b main" "cp x .github/notes.md" "cat .git/HEAD"; do
  check allow "$w" Bash command "$w"
done
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

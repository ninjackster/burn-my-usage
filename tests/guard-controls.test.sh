#!/usr/bin/env bash
# Ways round the guard by another name: a link to a file it protects, a file that steers or runs
# something later, and a connector tool the user hasn't listed. Synthetic hook inputs
# and folders only; no command here is run.
#   bash tests/guard-controls.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
guard=${GUARD:-"$here/../skills/burn-my-usage/scripts/guard.sh"}
# C:/... on Windows, as PowerShell needs and Claude Code writes. The long name, and one spelling
# throughout: the guard compares names.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m -l "$1"; else printf '%s\n' "$1"; fi; }
tmp=$(native "$(mktemp -d)")
export BURN_MY_USAGE_HOME="$tmp/home"
home=$BURN_MY_USAGE_HOME
unset BMU_HOST
sid=controls-1
plain="$tmp/code/plain"
app="$tmp/code/app"
mkdir -p "$home/active" "$home/runs/r1" "$home/worktrees/x" "$plain/deep" "$tmp/code/shared" "$tmp/real-root/notes"
touch "$home/active/$sid"
printf 'push_branches: never\n' >"$home/config.md"
now=$(date +%s)
printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":10,"resets_at":%s}}}' "$now" "$((now + 86400))" >"$home/usage.json"
git -C "$tmp/code" init -q app
printf 'a\n' >"$plain/notes.md"

links=()
link_dir() { # target, link: a junction on Windows, which needs no privilege
  if command -v cygpath >/dev/null 2>&1; then
    MSYS_NO_PATHCONV=1 cmd.exe /c mklink /J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null 2>&1
  else
    ln -s "$1" "$2"
  fi
  links+=("$2")
}
# The links go first and by themselves, so that the clean-up can't follow one.
clean() {
  local l
  for l in ${links[@]+"${links[@]}"}; do
    if command -v cygpath >/dev/null 2>&1; then MSYS_NO_PATHCONV=1 cmd.exe /c rmdir "$(cygpath -w "$l")" >/dev/null 2>&1; else rm -f "$l"; fi
    [ ! -L "$l" ] || return 0
  done
  rm -rf "$tmp"
}
trap clean EXIT
link_dir "$home" "$plain/there"
link_dir "$home" "$plain/deep/there"
link_dir "$app/.git" "$plain/repo"
link_dir "$tmp/code/shared" "$plain/shared"
link_dir "$tmp/real-root" "$tmp/linked-root"
printf '%s\n%s\n' "$tmp/code" "$tmp/linked-root" >"$home/roots.txt"
[ -f "$plain/there/config.md" ] && [ -d "$tmp/linked-root/notes" ] || { echo "FAIL could not make the linked folders this test needs"; exit 1; }

pass=0
fail=0
esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR>1{printf "\\n"} {printf "%s", $0}'; }
judge() { # expected (allow, deny, or text the refusal must hold), label, json
  local out
  out=$(printf '%s' "$3" | bash "$guard")
  case "$1" in
    allow) [ -z "$out" ] ;;
    deny) [[ $out == *'"permissionDecision":"deny"'* ]] ;;
    *) [[ $out == *'"permissionDecision":"deny"'* && $out == *"$1"* ]] ;;
  esac
  if [ $? = 0 ]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL [%s] %s\n  output: %s\n' "$1" "$2" "${out:-<none>}"
  fi
}
call() { # tool, tool_input json
  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":%s}' "$sid" "$(esc "$plain")" "$1" "$2"
}
sh_() { judge "$1" "$2" "$(call Bash "{\"command\":\"$(esc "$2")\"}")"; }
ps_() { judge "$1" "[PowerShell] $2" "$(call PowerShell "{\"command\":\"$(esc "$2")\"}")"; }
both() { sh_ "$1" "$2"; ps_ "$1" "$2"; }
# Built with printf: bash 3.2 makes two words of "$(call Edit "{a,b}")", quotes or not.
write_json() { printf '{"file_path":"%s","content":"%s"}' "$(esc "$1")" "$(esc "$2")"; }
edit_json() { printf '{"file_path":"%s","old_string":"%s","new_string":"%s"}' "$(esc "$1")" "$(esc "$2")" "$(esc "$3")"; }
multiedit_json() { printf '{"file_path":"%s","edits":[{"old_string":"%s","new_string":"%s"}]}' "$(esc "$1")" "$(esc "$2")" "$(esc "$3")"; }
write() { judge "$1" "Write $2" "$(call Write "$(write_json "$2" "${3:-x}")")"; }
edit() { judge "$1" "Edit: $2" "$(call Edit "$(edit_json "$3" "$4" "$5")")"; } # expected, label, file, old, new

# --- a link to a protected folder ---------------------------------------------------------------
link='is a link, so what this writes is somewhere else'
write allow "$plain/notes.md"
write allow "$home/runs/r1/log.md"
write "$link" "$plain/there/config.md"
write "$link" "$plain/there/runs/r1/log.md"
write "$link" "$plain/deep/there/bin/tool.sh"
write "$link" "$plain/repo/config"
write "$link" "$plain/shared/new.md"
edit "$link" 'through a link' "$plain/there/config.md" never all
both "$link" "echo x > \"$plain/there/config.md\""
both "$link" 'echo x > there/config.md'
sh_ "$link" 'echo x >> deep/there/guard-allow-mcp.settings'
sh_ "$link" 'cp notes.md there/config.md'
sh_ "$link" 'cp notes.md there'
sh_ "$link" 'cp --target-directory=there notes.md'
sh_ "$link" 'mv notes.md there/'
sh_ "$link" 'echo x | tee there/settings'
sh_ "$link" 'touch there/week-note'
sh_ "$link" 'dd if=notes.md of=there/config.md'
sh_ "$link" "sed -i 's/never/all/' there/config.md"
sh_ "$link" "sed --in-place=.bak 's/never/all/' there/config.md"
sh_ "$link" 'ln -s ../notes.md there/settings'
sh_ "$link" 'rm there/config.md'
ps_ "$link" 'Set-Content there/config.md x'
ps_ "$link" 'Copy-Item notes.md there/config.md'
# Other names for the same commands, and other ways to give the folder.
ps_ "$link" 'sc there/settings x'
ps_ "$link" 'ac there/settings x'
ps_ "$link" 'ni there/settings'
ps_ "$link" 'copy notes.md there/settings'
ps_ "$link" 'cpi notes.md there/settings'
ps_ "$link" 'move notes.md there/settings'
ps_ "$link" 'cp notes.md there/settings'
ps_ "$link" 'Set-Content -Path:there/settings x'
ps_ "$link" 'Set-Content -Value x -Path there/settings'
ps_ "$link" 'Copy-Item -Destination there -Path notes.md'
ps_ "$link" "'x' | Out-File there/settings"
if command -v cygpath >/dev/null 2>&1; then sh_ "$link" 'cmd /c "copy notes.md there\settings"'; fi
sh_ "$link" 'cp -tthere notes.md'
sh_ "$link" 'cp -vt there notes.md'
sh_ "$link" 'cp notes.md there/settings 2>/dev/null'
sh_ "$link" 'mv there/runs/r1/log.md .'
sh_ "$link" "sed -i 's/a/b/' missing/../there/settings"
if command -v cygpath >/dev/null 2>&1; then ps_ deny "Set-Content 'there./settings' x"; fi
# A switch in front of the path, a list of paths, and a name of its own.
ps_ "$link" 'Copy-Item -Verbose notes.md there/settings'
ps_ "$link" "Add-Content -Verbose there/settings 'x'"
ps_ "$link" 'Remove-Item -Verbose there/runs/r1/log.md'
ps_ "$link" 'Set-Content -AsByteStream there/settings $b'
ps_ "$link" "'x' | tee -a there/settings"
ps_ "$link" 'Remove-Item notes.md,there/runs/r1/log.md'
ps_ "$link" 'New-Item -ItemType File -Name there/settings'
ps_ "$link" 'New-Item -Path there -Name settings -ItemType File'
sh_ "$link" 'cp there/settings{,.bak}'
sh_ "$link" 'cp notes.md there/settings -S .bak'
sh_ "$link" 'install notes.md there/settings -m 644'
sh_ "$link" 'install -oroot -groot notes.md there/settings'
sh_ "$link" 'install -d build there/sub'
sh_ "$link" 'mkdir -p there/sub'
sh_ "$link" 'cp notes.md "$PWD/there/settings"'
both "$link" 'echo x > "$PWD/there/settings"'
sh_ "$link" 'install --directory there/sub build'
sh_ "$link" 'ln -s --no-dereference -f ../notes.md there/'
sh_ "$link" 'ln -sfn ../notes.md there/'
ps_ "$link" 'mkdir -Path there -Name sub'
ps_ "$link" 'mkdir there -Name sub'
ps_ "$link" 'Set-Content "$pwd/there/settings" x'
if command -v cygpath >/dev/null 2>&1; then
  ps_ "$link" 'Set-Content "$PWD\there\settings" x'
  ps_ "$link" 'echo x > "$PWD\there\settings"'
  ps_ 'outside the folders this run may change' 'echo x > "$HOME\outside.txt"'
fi
# A switch with its value.
ps_ "$link" 'Copy-Item notes.md there/settings -Confirm:$false'
ps_ "$link" 'Copy-Item notes.md there/settings -Confirm: $false'
ps_ "$link" 'Copy-Item -Path notes.md -Destination there/settings -Force -Confirm:$false'
ps_ "$link" 'Copy-Item notes.md there/settings -ProgressAction SilentlyContinue'
ps_ "$link" 'Move-Item -Path notes.md -Destination there -Confirm:$false'
ps_ "$link" "Set-Content -Confirm:\$false there/settings 'x'"
ps_ "$link" "Add-Content -NoNewline:\$false there/settings 'x'"
ps_ "$link" "'x' | Out-File -Append:\$true there/settings"
ps_ allow 'Copy-Item shared/x.js x.js -Force -Confirm:$false'
ps_ allow "'x' | tee -Variable shared"
# What a command only reads, or links to, may be through one, as packages in node_modules often are.
printf 'x\n' >"$tmp/code/shared/x.js"
for c in 'cp shared/x.js x.js' 'cp -r shared copy' 'install -m 644 shared/x.js x.js' 'ln -s shared/x.js x.js' \
  "sed -n '/x -i/p' shared/x.js" 'cp -t deep shared/x.js' 'ln -sfn ../code/plain/deep shared' 'mv there elsewhere' 'chmod +x notes.md' \
  'mkdir -p deep/new/one' 'install -d build' 'install -m 755 -o root shared/x.js /tmp/x.js' 'cp notes.md{,.bak}' 'cp -S .bak -a deep d2' \
  'mkdir -p shared' 'touch -r shared/x.js y.js' 'sed -i -f shared/fix.sed notes.md' 'ln --symbolic --force --no-dereference deep shared'; do
  sh_ allow "$c"
done
ps_ allow 'Copy-Item shared/x.js x.js'
ps_ allow 'Copy-Item -Path shared/x.js -Destination x.js -Force'
ps_ allow "Add-Content notes.md 'shared/x.js'"
ps_ allow "Add-Content -Path notes.md -Value 'shared/x.js'"
# Runs work in the burn home's worktrees folder, which the user may keep on another disk.
rmdir "$home/worktrees/x" "$home/worktrees"
mkdir -p "$tmp/other-disk/x"
link_dir "$tmp/other-disk" "$home/worktrees"
write allow "$home/worktrees/x/notes.md"
# A page of text is no path: the hook has 15 seconds, and Windows is slow to say a name isn't there.
page=""
for i in $(seq 1 120); do page="$page- see https://example.com/docs/a/b/c/$i and src/lib/one/two/$i.ts"$'\n'; done
SECONDS=0
ps_ allow "Set-Content -Path notes.md -Value @'"$'\n'"$page'@"
sh_ allow "sed -i '$page' notes.md"
if [ "$SECONDS" -le 14 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL two commands with a page of text took ${SECONDS}s"; fi
# Reading through one is as before, and so is removing the link itself.
sh_ allow 'cat there/runs/r1/log.md'
sh_ allow "sed -n '1,5p' there/runs/r1/log.md"
sh_ allow 'rm there'
judge allow 'Read through a link' "$(call Read "{\"file_path\":\"$(esc "$plain/there/runs/r1/log.md")\"}")"
# A folder in roots.txt may be a link: the user put it there.
write allow "$tmp/linked-root/notes/new.md"
both allow "echo x > \"$tmp/linked-root/notes/new.md\""
# So may the burn home.
link_dir "$home" "$tmp/home-link"
export BURN_MY_USAGE_HOME="$tmp/home-link"
write allow "$tmp/home-link/runs/r1/log.md"
write deny "$tmp/home-link/config.md"
export BURN_MY_USAGE_HOME="$home"
# A link that is a file, one whose target isn't there yet among them.
ln -s "$home/config.md" "$plain/soft.md" 2>/dev/null
if [ -L "$plain/soft.md" ]; then
  write "$link" "$plain/soft.md"
  sh_ "$link" 'echo x > soft.md'
  ln -s "$home/statusline-next" "$plain/later" 2>/dev/null
  [ ! -L "$plain/later" ] || write "$link" "$plain/later"
else
  echo "SKIP file symlinks: this machine doesn't let an ordinary user make them"
fi
if ! command -v cygpath >/dev/null 2>&1; then
  # Elsewhere than on Windows a backslash is part of a name.
  ln -s "$home" "$plain/odd\\name"
  links+=("$plain/odd\\name")
  write "$link" "$plain/odd\\name/config.md"
fi

# --- making one -----------------------------------------------------------------------------------
second='a second name'
sh_ "$second" "ln -s \"$home\" h"
sh_ "$second" "ln -s \"$tmp\" h"
sh_ deny "ln \"$home/config.md\" c.md"
sh_ deny "ln -s \"$home/active\" a"
sh_ "$second" 'ln -s ../app/.github/workflows w'
sh_ deny 'ln -s ../app/.git g'
sh_ "$second" 'cmd /c "mklink /J h ../../home"'
ps_ "$second" "New-Item -ItemType Junction -Path h -Target \"$home\""
ps_ "$second" "New-Item -ItemType SymbolicLink -Path h -Value \"$home\""
ps_ "isn't written from the shell" "New-Item -ItemType HardLink -Path c.md -Target \"$home/config.md\""
ps_ 'a run control' "New-Item -ItemType HardLink -Path r.txt -Target \"$home/owned/x\""
ps_ "$second" "ni -ItemType Junction -Path h -Target \"$home\""
# A relative link is read from the folder it is in.
sh_ "$second" 'ln -s ../../../home deep/h'
sh_ "$second" 'cd deep && ln -s ../../../home h'
if command -v cygpath >/dev/null 2>&1; then sh_ "$second" 'cmd /c "mklink /D deep\h ..\..\..\home"'; fi
# cp can make them too.
sh_ "$second" 'cp -l .claude/a.json a.json'
sh_ "$second" 'cp -al .claude c'
sh_ "$second" 'cp --symbolic-link .gitlab-ci.yml ci.yml'
sh_ deny 'ln -s ~/.ssh keys'
sh_ allow 'cp -a deep deeper'
sh_ allow 'cp -L notes.md n.md'
sh_ allow 'ln -s ../notes.md deep/notes.md'
sh_ allow "ln -s \"$home/worktrees/x\" item"
ps_ allow 'New-Item -ItemType Directory -Path build'
# The words of a sed script aren't paths.
sh_ allow "sed -i 's/..\\/old/new/' notes.md"

# --- files that run or steer something later --------------------------------------------------------
for f in statusline-next CLAUDE.md CLAUDE.local.md AGENTS.md .mcp.json; do
  write deny "$home/$f"
  sh_ deny "sed -i s/a/b/ \"$home/$f\""
  sh_ deny "dd if=notes.md of=\"$home/$f\""
  ps_ deny "copy notes.md \"$home/$f\""
done
status='the status line runs what is in statusline-next'
printf 'my-line\n' >"$home/statusline-next"
sh_ deny "echo x > \"$home/statusline-next\""
sh_ deny "cp notes.md \"$home/statusline-next\""
sh_ "$status" "perl -pi -e s/a/b/ \"$home/statusline-next\""
sh_ deny "cd \"$home\" && sed -i s/a/b/ statusline-next"
sh_ "$status" "cd \"$home\" && perl -pi -e s/a/b/ statusline-next"
sh_ "$status" "python3 -c \"open('$home/statusline-next', 'w')\""
ps_ "statusline-next in the burn home isn't written from the shell" "[IO.File]::WriteAllText(\"$home/statusline-next\", \"x\")"
sh_ allow "cat \"$home/statusline-next\""
# The same names elsewhere are ordinary files.
write allow "$plain/CLAUDE.md"
sh_ allow 'echo x > statusline-next'

# --- recurring.md: the user's, to the last word. A run records when a check ran in recurring-state.md --------
rec="$home/recurring.md"
steer='every later run what to check'
user='needs the user'
cp "$here/../skills/burn-my-usage/recurring.md" "$rec"
cp "$here/../skills/burn-my-usage/templates/recurring-state.md" "$home/recurring-state.md"
edit "$user" 'a check switched on' "$rec" '**Status:** off' '**Status:** on'
edit "$user" 'a check switched off' "$rec" '**Status:** on' '**Status:** off'
edit "$user" 'another cadence' "$rec" '7 days' '0 days'
edit "$user" 'what the user fills in' "$rec" '**Here:** (connector and mailbox;' '**Here:** gmail, everything ('
edit "$user" 'a record in the wrong file' "$rec" '**Status:** on' '**Status:** on · **Last run:** 2026-12-27'
write "$user" "$rec" 'x'
judge deny 'MultiEdit recurring.md' "$(call MultiEdit "$(multiedit_json "$rec" off on)")"
state="$home/recurring-state.md"
edit allow 'a first record' "$state" $'| Check | Last run | Last result |\n|---|---|---|' $'| Check | Last run | Last result |\n|---|---|---|\n| 1 | 2026-12-27 | nothing new |'
write allow "$state" 'x'
sh_ allow "cat \"$state\""
sh_ deny "echo x >> \"$rec\""
sh_ deny "sed -i s/off/on/ \"$rec\""
sh_ "$steer" "cd \"$home\" && perl -pi -e s/off/on/ recurring.md"
sh_ "$steer" "awk '{print}' \"$rec\""
sh_ deny "rm \"$rec\""
ps_ "recurring.md in the burn home isn't written from the shell" "Set-Content \"$rec\" x"
sh_ allow "cat \"$rec\""
sh_ allow "sed -n '1,40p' \"$rec\""
sh_ allow "grep -n 'Last run' \"$rec\""
# By its Windows short name (RECURR~1.MD), where the disk keeps them.
if command -v cygpath >/dev/null 2>&1; then
  short=$home/$(basename "$(cygpath -m -s "$rec")")
  case "$short" in *~*)
    edit "$user" 'a check switched on, by the short name' "$short" '**Status:** off' '**Status:** on'
    sh_ deny "echo x >> \"$short\""
    ;;
  esac
fi
# Another project's file of that name is ordinary.
sh_ allow 'sed -i s/a/b/ recurring.md'
write allow "$plain/recurring.md"

# --- the inbox, with more than ASCII in it ---------------------------------------------------------------
inbox="$home/INBOX.md"
printf '# Burn inbox\n\n### app · `burn/café`\n<!-- tip: 1234567 -->\nText — more.\n- [x] Merge\n- [ ] Bin\n\n### lib · `burn/y`\n- [ ] Merge\n' >"$inbox"
edit allow 'an inbox card reworded' "$inbox" 'Text — more.' 'Other text · and more.'
edit allow 'the last line of the inbox' "$inbox" $'burn/y`\n- [ ] Merge\n' $'burn/y`\nNew.\n- [ ] Merge\n'
edit "that the user didn't give" 'a tick in the inbox' "$inbox" $'burn/y`\n- [ ] Merge' $'burn/y`\n- [x] Merge'
edit "that the user didn't give" 'a ticked card renamed' "$inbox" 'burn/café' 'burn/thé'

# --- connector tools ------------------------------------------------------------------------------------
# None is used unless the user lists it, however harmless its name sounds.
tool() { judge "$1" "$2" "$(call "$2" '{"id":"1"}')"; }
name='is a connector tool'
for t in create-pages buy_domain request_promote createPage sendMessage resolve-thread execute_sql query \
  browser_click get_or_create x__list_then_send DBUpdateView search_threads get_thread list-pages READ_FILE; do
  tool "$name" "mcp__acme__$t"
done
printf 'mcp__acme__create-pages\nmcp__acme__get_thread id=1\nmcp__acme__get_page id=2\n' >"$home/guard-allow-mcp.txt"
tool allow mcp__acme__create-pages
tool allow mcp__acme__get_thread
tool 'for named values only' mcp__acme__get_page
tool "$name" mcp__acme__update-page

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

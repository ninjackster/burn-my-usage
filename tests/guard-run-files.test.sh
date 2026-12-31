#!/usr/bin/env bash
# What a run may write, and when: an item's worktree only while there is usage left, the run's own records
# at any time, and never the files that direct later runs, the record of what was checked, or the commands
# that are the user's. Synthetic hook inputs; the only commands really run are the plugin's own scripts and
# git, in a temporary folder.
#   bash tests/guard-run-files.test.sh        GUARD=<another guard.sh> to compare
set -u
here=$(cd "$(dirname "$0")" && pwd)
s="$here/../skills/burn-my-usage/scripts"
guard=${GUARD:-"$s/guard.sh"}
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m -l "$1"; else printf '%s\n' "$1"; fi; }
tmp=$(native "$(cd "$(mktemp -d)" && pwd -P)")
trap 'rm -rf "$tmp"' EXIT
export BURN_MY_USAGE_HOME="$tmp/home"
home=$BURN_MY_USAGE_HOME
unset BMU_HOST CLAUDE_CODE_SESSION_ID
sid=files-1
pass=0
fail=0
g() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }
esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR>1{printf "\\n"} {printf "%s", $0}'; }
ok() { # label, 0 when it is as it should be, what to show if not
  if [ "$2" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); printf 'FAIL %s\n  %s\n' "$1" "${3:-}"; fi
}
at=""
judge() { # expected (allow, deny, or words of the refusal), label, tool, tool_input
  local out
  out=$(printf '{"session_id":"%s","cwd":"%s","tool_name":"%s","tool_input":%s}' "$sid" "$(esc "${at:-$wt}")" "$3" "$4" | bash "$guard")
  case "$1" in
    allow) [ -z "$out" ] ;;
    deny) [[ $out == *'"permissionDecision":"deny"'* ]] ;;
    *) [[ $out == *'"permissionDecision":"deny"'* && $out == *"$1"* ]] ;;
  esac
  ok "[$1] $2" "$?" "${out:-<allowed>}"
}
sh_() { judge "$1" "$2" Bash "{\"command\":\"$(esc "$2")\"}"; }
write() { judge "$1" "Write $2" Write "{\"file_path\":\"$(esc "$2")\",\"content\":\"x\"}"; }
edit() { judge "$1" "Edit $2" Edit "{\"file_path\":\"$(esc "$2")\",\"old_string\":\"$(esc "${3:-a}")\",\"new_string\":\"$(esc "${4:-b}")\"}"; }
used() { # percent of the week
  local now; now=$(date +%s)
  printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":%s,"resets_at":%s}}}\n' "$now" "$1" "$((now + 180000))" >"$home/usage.json"
}

mkdir -p "$home" "$tmp/code/app/scripts" "$tmp/code/app/evidence"
g -C "$tmp/code/app" init -q
printf 'a\n' >"$tmp/code/app/README.md"
printf 'echo mine\n' | tee "$tmp/code/app/scripts/verify.sh" >"$tmp/code/app/scripts/review.sh"
printf 'a\n' >"$tmp/code/app/evidence/notes.md"
g -C "$tmp/code/app" add .
g -C "$tmp/code/app" commit -q -m init
printf -- '- stop_at: 90\n' >"$home/config.md"
printf '%s\n' "$tmp/code" >"$home/roots.txt"
printf -- '- [ ] app: a wish\n' >"$home/wishlist.md"
printf '# Burn inbox\n\n## Decide\n' >"$home/INBOX.md"
used 10
bash "$s/start.sh" "$sid" >/dev/null || { echo "FAIL the run didn't start"; exit 1; }
wt=$(bash "$s/work-item.sh" start "$sid" "$tmp/code/app" item | sed -n 's/^WORKTREE=//p')
[ -f "$wt/.git" ] || { echo "FAIL the item didn't start"; exit 1; }
# A second worktree, made where the run keeps its records.
mkdir -p "$home/runs/r1" "$home/handoffs/app" "$home/evidence/app"
printf '{"check":"tests"}\n' >"$home/evidence/app/one.json"
g -C "$tmp/code/app" worktree add -q -b burn/2026-12-30-aside "$home/runs/r1/aside"

# --- an item's worktree is written only while there is usage left ---------------------------------------
stop='fresh usage below the stop line'
records() { # what a run may write whatever the figures say
  local f
  for f in runs/r1/log.md runs/r1/queue.md handoffs/app/x.md inbox-archive.md ideas.md lessons-proposed.md recurring-state.md; do write allow "$home/$f"; done
  edit allow "$home/INBOX.md" '## Decide' $'## Decide\n\n### app · A question\n- [ ] Yes'
  edit allow "$home/wishlist.md" '- [ ] app: a wish' '- [x] app: a wish'
  # Work in progress can still be saved, and the run ended.
  sh_ allow 'git add README.md'
  sh_ allow 'git commit -m "WIP: half of it"'
  sh_ allow "git commit -F $home/runs/r1/message.txt"
  sh_ allow "bash \"$s/usage.sh\""
  sh_ allow "bash \"$s/work-item.sh\" finish $sid $tmp/code/app item"
  sh_ allow "bash \"$s/stop.sh\" $sid"
}
edit allow "$wt/README.md"
write allow "$wt/src/new.js"
write allow "$home/runs/r1/aside/new.js"
records
item_refused() { # why
  edit "$stop" "$wt/README.md"
  write "$stop" "$wt/src/new.js"
  judge "$stop" "MultiEdit, $1" MultiEdit "{\"file_path\":\"$(esc "$wt/README.md")\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"b\"}]}"
  judge "$stop" "NotebookEdit, $1" NotebookEdit "{\"notebook_path\":\"$(esc "$wt/a.ipynb")\",\"new_source\":\"x\"}"
  write "$stop" "$home/runs/r1/aside/new.js"
}
used 89
edit allow "$wt/README.md" # wrap: the item in hand is finished
used 95
item_refused 'past the stop line'
write "$stop" "$home/scratch/new.js" # in the burn home, and no record
judge allow 'Read in the worktree' Read "{\"file_path\":\"$(esc "$wt/README.md")\"}"
records
rm "$home/usage.json"
item_refused 'with no usage data'
records
used 10
printf 'deadline %s\n' "$(($(date +%s) - 5))" >>"$home/active/$sid"
item_refused 'past stop_by'
records
sed -i.bak '/^deadline/d' "$home/active/$sid" && rm "$home/active/$sid.bak"
edit allow "$wt/README.md"

# --- the record of what was checked ----------------------------------------------------------------------
only='only scripts/evidence.sh writes it'
e="$home/evidence"
ln -s "$home" "$tmp/code/link" 2>/dev/null
write "$only" "$e/app/one.json"
write "$only" "$e/new.json"
edit "$only" "$e/app/one.json"
judge deny 'MultiEdit on evidence' MultiEdit "{\"file_path\":\"$e/app/one.json\",\"edits\":[{\"old_string\":\"a\",\"new_string\":\"b\"}]}"
[ ! -L "$tmp/code/link" ] || write 'is a link' "$tmp/code/link/evidence/app/one.json"
for c in "echo x > $e/app/one.json" "echo x >> $e/new.json" "echo x >| $e/new.json" "echo x | tee $e/new.json" "cp README.md $e/" "cp README.md $e/app/one.json" \
  "mv $e/app/one.json ." "rm $e/app/one.json" "rm $home/evid*/app/one.json" "touch $e/new.json" "mkdir -p $e/other" "ln -s $wt/README.md $e/new.json" "ln -s $e mine" \
  "sed -i '' s/fail/pass/ $e/app/one.json" "sed -E -i.bak s/fail/pass/ $e/app/one.json" "perl -pi -e s/fail/pass/ $e/app/one.json" "python3 -c \"open('$e/app/one.json','w')\"" \
  "node -e \"require('fs').writeFileSync('$e/new.json','x')\"" "cd $home && python3 fix.py evidence/app/one.json" "cd $home && rm evidence/app/one.json" "cd $e && echo x > new.json" \
  "dd if=README.md of=$e/new.json" "curl -o $e/new.json https://example.com/x" "tar -xf x.tar -C $e" "find $e -fprint $e/new.json" "chmod 600 $e/app/one.json" \
  "jq . README.md > $e/new.json" "git diff --output=$e/new.json"; do
  sh_ deny "$c"
done
judge deny 'Set-Content on evidence' PowerShell "{\"command\":\"Set-Content '$e/new.json' x\"}"
judge deny 'a .NET write to evidence' PowerShell "{\"command\":\"[IO.File]::WriteAllText('$e/new.json', 'x')\"}"
sh_ "$only" "rm -r $e/app"
for c in "cat $e/app/one.json" "sort $e/app/one.json | uniq" "ls -la $e" "grep -rn tests $e" "jq .check $e/app/one.json" "find $e -name '*.json'" "sed -n '1,5p' $e/app/one.json" "head -3 $e/app/one.json | wc -l" "diff $e/app/one.json README.md" \
  "bash \"$s/evidence.sh\" $sid $tmp/code/app item" "$s/evidence.sh $sid $tmp/code/app item" "cd $wt && bash $s/evidence.sh $sid $tmp/code/app item 2>&1 | tail -20" \
  "git commit -m \"Say what $e holds\""; do
  sh_ allow "$c"
done
judge allow 'Read evidence' Read "{\"file_path\":\"$e/app/one.json\"}"
judge allow 'Grep evidence' Grep "{\"pattern\":\"x\",\"path\":\"$e\"}"
# A repository may have a folder of that name.
write allow "$wt/evidence/notes.md"
sh_ allow 'echo x > evidence/notes.md && cp README.md evidence/ && python3 build.py evidence/notes.md'

# --- commands that are the user's ---------------------------------------------------------------------------
mine="user's own check"
p="$here/../skills/burn-my-usage/scripts"
for n in verify.sh review.sh; do
  for c in "bash \"$p/$n\"" "bash $p/$n --all" "sh -x $p/$n app" "cd $p && bash $n" "cd $p && ./$n" "$p/$n" "env FOO=1 bash $p/$n" "nohup bash $p/$n" ". $p/$n" "bash -c 'bash $p/$n app'" "timeout 60 bash $p/$n" \
    "S=$p; bash \"\$S/$n\"" "bash /opt/plugins/burn-my-usage/scripts/$n" "bash /opt/plugins/burn-my-usage/scripts/./$n" "bash -o pipefail $p/$n" "bash $p/../scripts/$n" "cat x | xargs bash $p/$n"; do
    sh_ "$mine" "$c"
  done
  # An ordinary name for a repository's own script, and one may be read.
  for c in "bash scripts/$n" "./scripts/$n --fast" "cd scripts && bash $n" "cat $p/$n" "grep -n x scripts/$n" "ROOT=\$(pwd); bash \"\$ROOT/scripts/$n\"" "sh_lint $p/$n"; do
    sh_ allow "$c"
  done
done
for c in verify review report 'verify app' 'run --last-night' 'wish app: x' recover; do
  sh_ 'how the user starts' "./burn $c"
  sh_ 'how the user starts' "bash ./burn $c"
  sh_ 'how the user starts' "cd /opt/burn && sh -e burn $c"
done
for c in './burn check' './burn settings' './burn help' 'bash ./burn check'; do sh_ allow "$c"; done
sh_ 'only the user adds wishes' "bash -o pipefail $p/wish.sh app: x"

# --- files that direct later runs, by the routes no other suite covers --------------------------------------------
for f in wishlist.md lessons.md launch-settings.json; do
  for c in "python3 -c \"open('$home/$f','a')\"" "perl -pi -e s/a/b/ $home/$f" "cd $home && awk -i inplace 1 $f" "sed -E -i.bak s/a/b/ $home/$f" "sed -nE -i s/a/b/ $home/$f" "sed -Ei s/a/b/ $home/$f" "patch $home/$f x.diff" \
    "sed 's/a/b/w $home/$f' README.md" "cp README.md $home/{$f,x.md}"; do
    sh_ deny "$c"
  done
  sh_ allow "cat $home/$f"
  sh_ allow "grep -n a $home/$f | head -3"
  sh_ allow "sort -r $home/$f"
  sh_ deny "sort -uo $home/$f README.md"
done
judge deny 'Set-Content on the wishlist' PowerShell "{\"command\":\"Set-Content '$home/wishlist.md' x\"}"
sh_ deny "rm $home/arm-spent/$sid"
write deny "$home/arm-spent/$sid"
sh_ deny "echo x >| $home/INBOX.md"
sh_ deny "mkdir -p $home/active/other"
sh_ allow "mkdir -p $home"
sh_ allow "mkdir -p $home/runs/r1/shots"
sh_ allow "sed -E 's/new (a|b)/old/' README.md > src/x.md"
sh_ allow "sed -i '' -E 's|draw .*/x|y|' README.md"
# A commit of a link that leads to a run control, and of an ordinary one.
ln -s "$home/config.md" "$wt/settings" 2>/dev/null
if [ -L "$wt/settings" ]; then
  g -C "$wt" add settings
  sh_ deny 'git commit -m "Add settings"'
  g -C "$wt" rm -q --cached settings
  rm "$wt/settings"
  ln -s README.md "$wt/readme"
  g -C "$wt" add readme
  sh_ allow 'git commit -m "Add a link"'
  g -C "$wt" rm -q --cached readme
  rm "$wt/readme"
fi

# --- a run past its stop line, to its end -------------------------------------------------------------------
printf 'half\n' >>"$wt/README.md"
used 95
edit "$stop" "$wt/README.md"
g -C "$wt" add README.md
sh_ allow 'git commit -m "WIP: half of it"'
g -C "$wt" commit -q -m 'WIP: half of it'
g -C "$tmp/code/app" worktree remove "$home/runs/r1/aside"
out=$(bash "$s/work-item.sh" finish "$sid" "$tmp/code/app" item 2>&1)
ok 'a stopped run saves its item' "$(printf '%s' "$out" | grep -q SAVED=; echo $?)" "$out"
out=$(bash "$s/stop.sh" "$sid" 2>&1)
ok 'and ends' "$(printf '%s' "$out" | grep -q STOPPED; echo $?)" "$out"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

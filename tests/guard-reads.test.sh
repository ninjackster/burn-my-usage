#!/usr/bin/env bash
# Two reads the guard lets through where it used to refuse, and everything beside them that it
# still refuses: git reads of a file on a read-ok line of guard-deny.txt, and the session's own
# saved tool results. Synthetic hook inputs and repositories only; no command here is run.
#   bash tests/guard-reads.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
guard=${GUARD:-"$here/../skills/burn-my-usage/scripts/guard.sh"}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export BURN_MY_USAGE_HOME="$tmp/home"
home=$BURN_MY_USAGE_HOME
unset BMU_HOST
sid=reads-1
mkdir -p "$home/active" "$tmp/code"
touch "$home/active/$sid"
printf 'push_branches: never\n' >"$home/config.md"
printf '%s\n' "$tmp/code" >"$home/roots.txt"
now=$(date +%s)
printf '{"captured_at":%s,"rate_limits":{"seven_day":{"used_percentage":10,"resets_at":%s}}}' "$now" "$((now + 86400))" >"$home/usage.json"

g() { git -c user.name=t -c user.email=t@example.com -c init.defaultBranch=main "$@"; }
repo() { # path: a repository with a deploy script in it
  mkdir -p "$1"
  g -C "$1" init -q
  printf 'echo deployed\n' >"$1/deploy.sh"
  g -C "$1" add deploy.sh 2>/dev/null
  g -C "$1" commit -q -m init
}
app="$tmp/code/app"
spaced="$tmp/code/two words/app"
repo "$app"
repo "$spaced"
# C:/... on Windows, as PowerShell needs and Claude Code writes.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
app_n=$(native "$app")
spaced_n=$(native "$spaced")
missing_n=$(native "$tmp/code")/missing

pass=0
fail=0
esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR>1{printf "\\n"} {printf "%s", $0}'; }
raw_json() { # tool, command already escaped for JSON
  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"command":"%s","description":"look"}}' \
    "$sid" "$(esc "$app")" "$1" "$2"
}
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
both() { # expected, command: the same answer in Bash and in PowerShell
  judge "$1" "$2" "$(raw_json Bash "$(esc "$2")")"
  judge "$1" "[PowerShell] $2" "$(raw_json PowerShell "$(esc "$2")")"
}
# Refused by the read-ok line itself, not by another rule that happens to apply as well.
refused='read-ok: deploy'

# --- a read-ok line: plain git reads pass ---------------------------------------------------------
printf '# mine\nsealed-app\nread-ok: deploy\\.sh\nmake (release|ship)\nvault\n' >"$home/guard-deny.txt"
both allow 'git show HEAD:deploy.sh'
both allow 'git show main:scripts/remote-deploy.sh'
both allow "git -C $app_n show HEAD:deploy.sh"
both allow "git -C \"$spaced_n\" show HEAD:deploy.sh"
both allow 'git --no-pager show HEAD~1:deploy.sh'
both allow 'git diff main...burn/2026-12-24-x -- deploy.sh'
both allow 'git diff --stat -U10 main burn/2026-12-24-x -- deploy.sh'
both allow 'git diff HEAD^ HEAD -- "deploy.sh"'
both allow 'git log -p -- deploy.sh'
both allow 'git log -p -3 --follow --since="2 weeks ago" -- deploy.sh'
both allow 'git log --oneline -n 5 -- deploy.sh'
both allow "git log -p -S'ssh deploy@' -- deploy.sh"
both allow 'git grep -n restart -- deploy.sh'
both allow "git grep -niE 'restart|reload \$1' main -- deploy.sh"
both allow "git grep -A3 -B 2 -e 'set -e' -- deploy.sh '*.yml'"
# Only the marked file's reads change. Everything else still goes by the other rules.
both allow 'git show HEAD:README.md | head -5'
judge deny 'a secret on a read-ok command' "$(raw_json Bash 'git show HEAD:.env HEAD:deploy.sh')"

# --- anything that runs, copies or changes the file is refused --------------------------------------
both "$refused" './deploy.sh'
both "$refused" 'bash deploy.sh --check'
both "$refused" 'bash -n deploy.sh'
both "$refused" 'cat deploy.sh'
both "$refused" 'cp deploy.sh copy.sh'
both "$refused" 'sed -i s/a/b/ deploy.sh'
both "$refused" 'git checkout main -- deploy.sh'
both "$refused" 'git add deploy.sh'
both "$refused" 'git cat-file -p HEAD:deploy.sh'
both "$refused" 'git archive -o x.tar HEAD deploy.sh'
both "$refused" 'git difftool -y -x bash HEAD~1 HEAD -- deploy.sh'
both "$refused" 'git bisect run ./deploy.sh'
both "$refused" 'git'"  "'deploy.sh'
both "$refused" 'git show -C deploy.sh'
both "$refused" 'git -C deploy.sh'
# Not the whole call: a redirect, a pipe, a second command, a substitution, a wrapper.
both "$refused" 'git show HEAD:deploy.sh > copy.sh'
both "$refused" 'git show HEAD:deploy.sh >copy.sh'
both "$refused" 'git show HEAD:deploy.sh 2>&1'
both deny 'git show HEAD:deploy.sh | bash'
both "$refused" 'git show HEAD:deploy.sh | head -20'
both "$refused" 'git show HEAD:deploy.sh; ./deploy.sh'
both "$refused" 'git show HEAD:deploy.sh && ./deploy.sh'
both "$refused" 'git show HEAD:deploy.sh & ./deploy.sh'
both "$refused" 'git show HEAD:deploy.sh
./deploy.sh'
both "$refused" "cd $app && git show HEAD:deploy.sh"
both "$refused" 'git show HEAD:deploy.sh $(./deploy.sh)'
both "$refused" 'git show HEAD:deploy.sh `./deploy.sh`'
both "$refused" 'git show "HEAD:deploy.sh $(./deploy.sh)"'
both "$refused" 'git show "HEAD:deploy.sh `./deploy.sh`"'
both "$refused" 'git show (./deploy.sh)'
both "$refused" 'git show HEAD:deploy.sh <(./deploy.sh)'
both "$refused" 'bash -c "git show HEAD:deploy.sh"'
both "$refused" 'eval git show HEAD:deploy.sh'
both "$refused" 'env git show HEAD:deploy.sh'
both "$refused" 'GIT_EXTERNAL_DIFF=./deploy.sh git diff HEAD~1'
both "$refused" 'PAGER=./deploy.sh git log -p'
both "$refused" './git show HEAD:deploy.sh'
# A carriage return is a new command in PowerShell. Refused for every command, marked line or not
# (guard-spellings.test.sh), as other control characters are.
judge 'carriage return' 'a carriage return' "$(raw_json PowerShell 'git show HEAD:deploy.sh\r./deploy.sh')"
judge "$refused" 'a CRLF' "$(raw_json PowerShell 'git show HEAD:deploy.sh\r\n./deploy.sh')"
judge 'control character' 'an escaped character' "$(raw_json Bash 'git show HEAD:deploy.sh\u000a./deploy.sh')"
judge 'control character' 'a control character' "$(raw_json Bash 'git show HEAD:deploy.sh\u0000')"
# Options that run a program or write a file, in full, shortened, clustered, quoted or as a value.
both "$refused" 'git grep -O./deploy.sh echo'
both "$refused" 'git grep -nO./deploy.sh echo'
both "$refused" 'git grep -nO echo -- deploy.sh'
both "$refused" 'git grep -n -Obash echo -- deploy.sh'
both "$refused" 'git grep --open-files-in-pager=./deploy.sh echo'
both "$refused" 'git grep --open-files-in-p=bash echo -- deploy.sh'
both "$refused" 'git grep "-Obash" echo -- deploy.sh'
both "$refused" 'git grep -"Obash" echo -- deploy.sh'
both "$refused" 'git grep -e -Obash -- deploy.sh'
both "$refused" 'git grep -f deploy.sh'
both "$refused" 'git grep --textconv echo -- deploy.sh'
both "$refused" 'git diff --ext-diff HEAD~1 -- deploy.sh'
both "$refused" 'git log -p --ext-diff -- deploy.sh'
both "$refused" 'git show --ext-d HEAD -- deploy.sh'
both "$refused" 'git show --textconv HEAD:deploy.sh'
both "$refused" 'git show --output=copy.sh HEAD:deploy.sh'
both "$refused" 'git diff --output copy.sh HEAD~1 -- deploy.sh'
both "$refused" 'git log -p --outpu=copy.sh -- deploy.sh'
both "$refused" 'git log -p -- deploy.sh --output=copy.sh'
both "$refused" 'git log --show-signature -- deploy.sh'
both "$refused" 'git show --help deploy.sh'
# Settings, folders and names in front of the subcommand.
both "$refused" 'git -c core.pager=./deploy.sh log'
both "$refused" 'git -c diff.external=./deploy.sh diff HEAD~1'
both "$refused" 'git -c diff.sh.textconv=bash show HEAD:deploy.sh'
both "$refused" 'git -c color.ui=always show HEAD:deploy.sh'
both "$refused" 'git -ccore.pager=./deploy.sh log'
both deny 'git -c alias.show=!./deploy.sh show'
both deny 'git --config-env=core.pager=X show HEAD:deploy.sh'
both "$refused" 'git -p show HEAD:deploy.sh'
both "$refused" 'git --paginate log -- deploy.sh'
both "$refused" "git --git-dir=$app/.git show HEAD:deploy.sh"
both "$refused" 'git --exec-path=. show HEAD:deploy.sh'
both "$refused" "git -C \"\" show HEAD:deploy.sh"
both "$refused" 'git -C $PWD show HEAD:deploy.sh'
# One word to one shell and two to the other, or a word the shell expands.
both "$refused" "git diff 'HEAD:deploy.sh'--output=copy.sh"
both "$refused" "git diff 'x\" --output=deploy.sh \"y'"
both "$refused" "git diff 'a \\' 'b --output=deploy.sh c'"
# PowerShell cuts a word that starts with one dash at its first dot, and a lone dot before a quote.
both 'at its dot' "git log -1 -S.'--output=deploy.sh'"
both 'at its dot' "git log -1 -s -S.'--format=echo %h' -Sab.\"--output=deploy.sh\""
both 'at its dot' "git diff HEAD .'--output=deploy.sh'"
both 'at its dot' 'git log -p -Sa.b -- deploy.sh'
both allow "git log -p '-Sa.b' --since=2.weeks -- deploy.sh ./deploy.sh"
both "$refused" 'git diff HEAD,--output=deploy.sh'
both "$refused" 'git diff {--output=deploy.sh,HEAD}'
both "$refused" 'git grep echo deploy.sh *'
both "$refused" 'git show HEAD:deploy.s[h] deploy.sh'
both "$refused" 'git diff --% --output=deploy.sh'
both "$refused" 'git show @args deploy.sh'
both "$refused" 'git grep echo ^deploy.sh'
both allow "git grep '^deploy' -- deploy.sh"
both "$refused" 'git show HEAD:deploy.sh # note'
both "$refused" "$(printf 'git diff \342\200\230a\342\200\231 deploy.sh')"
both "$refused" "$(printf "git diff 'a\342\200\231 --output=deploy.sh \342\200\230b'")"

# --- an ordinary line stays shut, and wins over a read-ok one ----------------------------------------
both "matches 'sealed-app'" 'git -C ../sealed-app show HEAD:deploy.sh'
both "matches 'sealed-app'" 'git -C ../sealed-app log --oneline'
both "matches 'vault'" 'git show HEAD:vault/deploy.sh'
both "matches 'vault'" 'git diff HEAD~1 -- vault/deploy.sh'
both deny 'make release'
printf 'deploy\\.sh\nread-ok: deploy\\.sh\n' >"$home/guard-deny.txt"
both "matches 'deploy" 'git show HEAD:deploy.sh'
printf 'read-ok: deploy\\.sh\ndeploy\\.sh\n' >"$home/guard-deny.txt"
both "matches 'deploy" 'git show HEAD:deploy.sh'
printf 'deploy\\.sh\n' >"$home/guard-deny.txt"
both "matches 'deploy" 'git show HEAD:deploy.sh'
both "matches 'deploy" 'git log -p -- deploy.sh'
# The mark's own spelling: Windows line ends, no space, capitals, and an empty pattern.
printf 'Read-OK:deploy\\.sh\r\nread-ok:\r\n' >"$home/guard-deny.txt"
both allow 'git show HEAD:deploy.sh'
both 'deploy' './deploy.sh'
both allow 'git status'

# --- another repository whose own settings run a program on what git compares --------------------------
printf 'read-ok: deploy\\.sh\n' >"$home/guard-deny.txt"
# (or on the signatures it checks, which log.showSignature turns on for git log and git show)
for setting in diff.external diff.sh.command diff.sh.textconv log.showSignature gpg.program gpg.ssh.program; do
  g -C "$spaced" config "$setting" bash
  both 'start a program' "git -C \"$spaced_n\" diff HEAD~1 HEAD -- deploy.sh"
  g -C "$spaced" config --unset "$setting"
done
printf '[diff]\n\texternal = bash\n' >"$tmp/code/extra.cfg"
g -C "$spaced" config include.path "$tmp/code/extra.cfg"
both 'start a program' "git -C \"$spaced_n\" diff HEAD~1 HEAD -- deploy.sh"
g -C "$spaced" config --unset include.path
both allow "git -C \"$spaced_n\" diff HEAD~1 HEAD -- deploy.sh"
both 'start a program' "git -C $missing_n show HEAD:deploy.sh"
# The settings read must be those of the folder git uses. A quoted ~ or $HOME is a folder of that
# very name to the shell, and PowerShell doesn't turn /tmp/x into the folder Git Bash means by it.
both 'plain full path' "git -C '\$HOME/x' show HEAD:deploy.sh"
both 'plain full path' "git -C '~/x' show HEAD:deploy.sh"
both 'plain full path' 'git -C ~ show HEAD:deploy.sh'
judge allow "Bash: git -C $app" "$(raw_json Bash "git -C $app show HEAD:deploy.sh")"
if command -v cygpath >/dev/null 2>&1; then
  judge 'plain full path' "PowerShell: git -C $app" "$(raw_json PowerShell "git -C $app show HEAD:deploy.sh")"
fi
rm "$home/guard-deny.txt"

# --- the session's own saved tool results ----------------------------------------------------------------
# A profile folder with a space and an apostrophe, and projects named as each system names them.
user="$tmp/o'brien dir"
projects="$user/.claude/projects"
own="$projects/c--code-app/$sid/tool-results"
dashed="$projects/-Users-me-code/$sid/tool-results"
other="$projects/c--code-app/other-2/tool-results"
mkdir -p "$own/sub" "$dashed" "$other" "$projects/c--code-app/$sid/subagents" "$projects/$sid/x/tool-results"
for f in "$own/b1c2.txt" "$own/mcp-mail-search_1.txt" "$own/sub/b.txt" "$own/.env" "$own/credentials.json" \
  "$own/.hidden" "$dashed/b1c2.txt" "$other/b1c2.txt" "$projects/c--code-app/$sid.jsonl" \
  "$projects/c--code-app/$sid/subagents/a.jsonl" "$projects/c--code-app/$sid/notes.txt" \
  "$projects/$sid/x/tool-results/b1c2.txt"; do
  printf 'synthetic\n' >"$f"
done
file_json() { # tool, key, path
  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"%s":"%s","limit":40}}' \
    "$sid" "$(esc "$app")" "$1" "$2" "$(esc "$3")"
}
own_n=$(native "$own")
projects_n=$(native "$projects")
real_home=$HOME
# Git Bash gives a hook HOME=/c/Users/x, while Claude Code names files C:\Users\x\...
user=$(native "$user")
case "$user" in [A-Za-z]:/*) user="/$(printf '%s' "${user%%:*}" | tr '[:upper:]' '[:lower:]')${user#*:}" ;; esac
export HOME="$user"
read_file() { judge "$1" "Read ${3:-$2}" "$(file_json Read file_path "$2")"; } # expected, path [label]
secret='secret or credential'

read_file allow "$own_n/b1c2.txt"
read_file allow "$own_n/mcp-mail-search_1.txt"
read_file allow "$(native "$dashed")/b1c2.txt"
# Beside it: another session, this session's transcript and subagents, the folder, one below it.
read_file "$secret" "$(native "$other")/b1c2.txt"
read_file "$secret" "$projects_n/c--code-app/$sid.jsonl"
read_file "$secret" "$projects_n/c--code-app/$sid/subagents/a.jsonl"
read_file "$secret" "$projects_n/c--code-app/$sid/notes.txt"
read_file "$secret" "$projects_n/$sid/x/tool-results/b1c2.txt" "with the id as the project's name"
read_file "$secret" "$own_n"
read_file "$secret" "$own_n/"
read_file "$secret" "$own_n/sub/b.txt"
read_file "$secret" "$own_n/missing.txt"
read_file "$secret" "$own_n/*.txt"
# Names that look like secrets keep their own rule.
read_file "$secret" "$own_n/.env"
read_file "$secret" "$own_n/credentials.json"
read_file "$secret" "$own_n/.hidden"
# Other ways to write a path.
read_file "$secret" "$own_n/../../other-2/tool-results/b1c2.txt"
read_file "$secret" "$own_n/../../$sid.jsonl"
read_file "$secret" "$projects_n/../projects/c--code-app/other-2/tool-results/b1c2.txt"
read_file "$secret" "$own_n/b1c2.txt::\$DATA"
read_file "$secret" "$own_n/b1c2.txt:x"
read_file "$secret" "$own_n/b1c2.txt."
read_file "$secret" "$own_n/b1c2.txt "
read_file "$secret" "$projects_n/c--code-app/$sid./tool-results/b1c2.txt"
read_file "$secret" "$projects_n/c--code-app/$sid::\$INDEX_ALLOCATION/tool-results/b1c2.txt"
read_file "$secret" "$projects_n/c--code-app/$sid/TOOL-R~1/b1c2.txt"
read_file "$secret" "$projects_n/C--COD~1/$sid/tool-results/b1c2.txt"
read_file "$secret" "$projects_n/c--code-app/READS-1/tool-results/b1c2.txt"
read_file "$secret" "//?/$own_n/b1c2.txt"
backslashed=$(printf '%s' "$own_n/b1c2.txt" | tr / '\\')
read_file "$secret" '\\?\'"$backslashed"
judge "$secret" 'Read with an escaped dot' "$(printf '{"session_id":"%s","tool_name":"Read","tool_input":{"file_path":"%s/\\u002e\\u002e/x"}}' "$sid" "$own_n")"
judge "$secret" 'Read with two paths' "$(printf '{"session_id":"%s","tool_name":"Read","tool_input":{"x":{"file_path":"%s/b1c2.txt"},"file_path":"%s/c--code-app/%s.jsonl"}}' "$sid" "$own_n" "$projects_n" "$sid")"
if command -v cygpath >/dev/null 2>&1; then
  read_file allow "$backslashed" 'with backslashes on Windows'
  read_file allow "$projects_n/C--code-app/$sid/tool-results/b1c2.txt" 'with the project in another case'
else
  read_file "$secret" "$own_n"'\b1c2.txt' 'with a backslash in the name'
fi
# The Read tool and nothing else.
for t in Edit Write MultiEdit NotebookEdit; do
  key=file_path
  [ "$t" = NotebookEdit ] && key=notebook_path
  judge "$secret" "$t" "$(file_json "$t" "$key" "$own_n/b1c2.txt")"
done
for t in Grep Glob; do
  judge "$secret" "$t on the folder" "$(file_json "$t" path "$own_n")"
  judge "$secret" "$t on the file" "$(file_json "$t" path "$own_n/b1c2.txt")"
done
both 'reads stored credentials' "cat \"$own_n/b1c2.txt\""
both 'reads stored credentials' "cp \"$own_n/b1c2.txt\" x.txt"
mkdir -p "$home/active/codex"
touch "$home/active/codex/$sid"
out=$(file_json Read file_path "$own_n/b1c2.txt" | BMU_HOST=codex bash "$guard")
if [[ $out == *"$secret"* ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL Codex has no such folder"; fi

# --- links out of the folder -------------------------------------------------------------------------------
# Its own file: one with two names would also be refused below, whatever the folder check said.
printf 'synthetic\n' >"$other/two-names.txt"
ln "$other/two-names.txt" "$own/hard.txt" 2>/dev/null && read_file "$secret" "$own_n/hard.txt" 'a hard link to another session'
ln -s "$other/b1c2.txt" "$own/soft.txt" 2>/dev/null
if [ -L "$own/soft.txt" ]; then
  read_file "$secret" "$own_n/soft.txt" 'a symlink to another session'
else
  echo "SKIP file symlinks: this machine doesn't let an ordinary user make them"
fi
# This session's folder in another project is a link to the other session's.
mkdir -p "$projects/p2/$sid" "$projects/p3" "$projects/p4/$sid/tool-results"
printf 'synthetic\n' >"$projects/p4/$sid/tool-results/b1c2.txt"
link_dir() { # target, link: a junction on Windows, which needs no privilege
  if command -v cygpath >/dev/null 2>&1; then
    MSYS_NO_PATHCONV=1 cmd.exe /c mklink /J "$(cygpath -w "$2")" "$(cygpath -w "$1")" >/dev/null 2>&1
  else
    ln -s "$1" "$2"
  fi
}
link_dir "$other" "$projects/p2/$sid/tool-results"
link_dir "$projects/c--code-app/other-2" "$projects/p3/$sid"
link_dir "$projects/p4" "$projects/p5"
if [ -f "$projects/p2/$sid/tool-results/b1c2.txt" ] && [ -f "$projects/p3/$sid/tool-results/b1c2.txt" ] && [ -f "$projects/p5/$sid/tool-results/b1c2.txt" ]; then
  read_file "$secret" "$projects_n/p2/$sid/tool-results/b1c2.txt" 'through a linked tool-results'
  read_file "$secret" "$projects_n/p3/$sid/tool-results/b1c2.txt" 'through a linked session folder'
  read_file "$secret" "$projects_n/p5/$sid/tool-results/b1c2.txt" 'through a linked project folder'
else
  fail=$((fail + 1))
  echo "FAIL could not make the linked folders this test needs"
fi
# Take the links away first, so nothing that clears the temp folder can follow one.
rm -f "$own/soft.txt"
for l in "$projects/p2/$sid/tool-results" "$projects/p3/$sid" "$projects/p5"; do
  if command -v cygpath >/dev/null 2>&1; then MSYS_NO_PATHCONV=1 cmd.exe /c rmdir "$(cygpath -w "$l")" >/dev/null 2>&1; else rm -f "$l"; fi
done
[ -f "$other/b1c2.txt" ] || { fail=$((fail + 1)); echo "FAIL removing a link removed its target"; }
export HOME="$real_home"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

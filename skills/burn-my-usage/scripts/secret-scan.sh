#!/usr/bin/env bash
# Where one repository holds something shaped like a credential, for recurring check 2. Prints
# places and never the value, or any other part of the line: what a command prints is in the
# conversation.
#
#   bash secret-scan.sh <repo>
#
# It looks through the tracked files with the patterns below and, when gitleaks is installed,
# through the whole history as well. One line per place: "file:line: kind", or for the history
# "file:line: rule in commit abc1234", where the line is the file's as of that commit. The last
# line is SCANNED=tracked files or SCANNED=tracked files and history, with anything in this repo that
# was left out, or NOT_SCANNED=<why>.
#
# Exit 0: nothing found. 1: places found. 2: the tracked files or the history couldn't be
# scanned, which is never the same as clean. Read-only; its working files are in a temporary
# folder it removes.
set -u
LC_ALL=C
export LC_ALL

not_scanned() { echo "NOT_SCANNED=$1"; exit 2; }
[ "$#" = 1 ] || { echo "usage: secret-scan.sh <repo>" >&2; exit 2; }
repo=$1
# On Windows git is a native program, and Git Bash doesn't convert a path with an apostrophe for it.
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
repo=$(native "$repo")
git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 || not_scanned "not a git repository"
work=$(mktemp -d "${TMPDIR:-/tmp}/bmu-scan.XXXXXX") || not_scanned "no temporary folder"
trap 'rm -rf "$work"' EXIT

before='(^|[^A-Za-z0-9])'
kinds=("private key" "cloud key" "GitHub token" "API key" "chat token" "password in a URL" "password in a connection string")
patterns=(
  '-----BEGIN [A-Z ]*PRIVATE KEY'
  "$before(AKIA|ASIA)[0-9A-Z]{16}"
  '(gh[pousr]_|github_pat_)[A-Za-z0-9_]{20}'
  "$before"'sk-[A-Za-z0-9_-]{20}'
  'xox[abprs]-[0-9A-Za-z-]{10}'
  '://[^/ :@]*:[^/ @$<{%][^/ @]*@'
  '; *([Pp]assword|PASSWORD|[Pp]wd|PWD) *= *[^; $<{%]'
)
# A password for this machine, or for a made-up host, isn't worth stopping for. Only that address is
# taken off the line, which is then looked at again: a real one can be beside it.
harmless='://[^/ :@]*:[^/ @]*@(localhost|127\.0\.0\.1|\[::1\]|([A-Za-z0-9-]+\.)*example(\.[a-z]+)?|host|hostname)([^A-Za-z0-9.-]|$)'
s=$(printf '\001')

: >"$work/places"
real() { # the lines on standard input, less those whose only match was a harmless address
  if [ "$1" = "password in a URL" ]; then sed -E "s~$harmless~~g" | grep -aE "^[^$s]*$s[0-9]+[$s:].*$2"; else cat; fi
}
i=0
while [ "$i" -lt "${#kinds[@]}" ]; do
  # -z puts a NUL after the file's name, which can hold a colon itself. -a reads files that
  # .gitattributes calls binary. The matching lines stay in the pipe: only places are written down.
  git -C "$repo" -c grep.column=false -c grep.fullName=true grep --no-color -znaE -e "${patterns[$i]}" 2>/dev/null |
    tr '\000' '\001' | real "${kinds[$i]}" "${patterns[$i]}" |
    sed -E -e "s/^([^$s]+)$s([0-9]+)[$s:].*\$/\1:\2: ${kinds[$i]}/" -e t -e 's/.*/UNREADABLE/' >"$work/found"
  st=("${PIPESTATUS[@]}")
  # git grep and grep say 1 for no match. Any other failure on the way would look like no match too.
  if [ "${st[0]}" -gt 1 ] || [ "${st[1]}" -ne 0 ] || [ "${st[2]}" -gt 1 ] || [ "${st[3]}" -ne 0 ]; then not_scanned "the search failed"; fi
  ! grep -qx UNREADABLE "$work/found" || not_scanned "git grep's answer couldn't be read"
  cat "$work/found" >>"$work/places" || not_scanned "no room for a working file"
  i=$((i + 1))
done
scanned="tracked files" failed="" except=""
leave_out() { except="$except; not $1"; }
[ -z "$(git -C "$repo" ls-files -s 2>/dev/null | sed -n '/^160000 /p' | head -n 1)" ] || leave_out "its submodules"
if git -C "$repo" ls-files -t 2>/dev/null | grep -q '^S '; then leave_out "files its sparse checkout leaves out"; fi

if command -v gitleaks >/dev/null 2>&1; then
  # gitleaks reads `git log -p`. Some of the user's git settings (colour, other prefixes, no first
  # commit) make it find nothing and say so calmly, so they're set back for it (git 2.31 or later).
  (cd "$repo" && {
    n=0
    for setting in color.ui=false color.diff=false diff.noprefix=false diff.mnemonicPrefix=false \
      log.showRoot=true log.date=default format.pretty=medium log.showSignature=false; do
      export "GIT_CONFIG_KEY_$n=${setting%%=*}" "GIT_CONFIG_VALUE_$n=${setting#*=}"
      n=$((n + 1))
    done
    export GIT_CONFIG_COUNT=$n
    unset GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML
    # The history gitleaks reads by default, without the diff programs git can be set to run (Git for
    # Windows has one for Word files): their errors stop the scan, and they are programs.
    gitleaks git --log-opts="--full-history --all --no-textconv --no-ext-diff" --ignore-gitleaks-allow --redact --no-banner --no-color --exit-code 9 --report-format json \
    --report-path "$(native "$work")/report.json"; }) >"$work/log" 2>&1
  rc=$?
  if { [ "$rc" = 0 ] || [ "$rc" = 9 ]; } && [ -s "$work/report.json" ] && ! grep -qE '(^|[^A-Za-z])(ERR|FTL)([^A-Za-z]|$)' "$work/log"; then
    # Only these four fields leave the report. Their order differs between gitleaks versions, so a
    # finding is printed when the next one starts, or at the end.
    awk -F'"' '
      function finding() {
        if (file == "" && line == "" && rule == "") return
        print (file == "" ? "(file not given)" : file) ":" (line == "" ? "?" : line) ": " (rule == "" ? "secret" : rule) (commit == "" ? "" : " in commit " substr(commit, 1, 7))
        file = ""; line = ""; rule = ""; commit = ""
      }
      /^[ \t]*[{]/          { finding() }
      /^[ \t]*"StartLine":/ { line = $0; gsub(/[^0-9]/, "", line) }
      /^[ \t]*"File":/      { file = $4 }
      /^[ \t]*"RuleID":/    { rule = $4 }
      /^[ \t]*"Commit":/    { commit = $4 }
      END                   { finding() }' "$work/report.json" >"$work/found" || failed="gitleaks' report couldn't be read"
    if [ "$rc" = 9 ] && [ ! -s "$work/found" ]; then failed="gitleaks found something and its report gave no place"; fi
    cat "$work/found" >>"$work/places" || failed="no room for a working file"
    scanned="tracked files and history"
    [ "$(git -C "$repo" rev-parse --is-shallow-repository 2>/dev/null)" != true ] || leave_out "history before this shallow clone starts"
    [ ! -e "$repo/.gitleaks.toml" ] || leave_out "what its .gitleaks.toml allows in the history"
    [ ! -e "$repo/.gitleaksignore" ] || leave_out "what its .gitleaksignore lists"
    if git -C "$repo" ls-files -z | git -C "$repo" check-attr --stdin -z diff 2>/dev/null | tr '\000' '\n' | grep -qx unset; then
      leave_out "the history of files .gitattributes calls binary"
    fi
  else
    failed="gitleaks couldn't read the history"
  fi
  if grep -qE '(^|[^0-9])0 commits scanned' "$work/log" && git -C "$repo" rev-parse -q --verify HEAD >/dev/null; then
    failed="gitleaks read none of the history"
  fi
fi

# A file whose own name is shaped like a credential is named by its kind only.
all=$(printf '|%s' "${patterns[@]}")
sort -u "$work/places" |
  while IFS= read -r place; do
    name=${place%: *}
    if printf '%s\n' "${name%:*}" | grep -qE -e "${all#|}"; then echo "(a file whose name matches): ${place##*: }"; else printf '%s\n' "$place"; fi
  done
[ -z "$failed" ] || not_scanned "$failed; the tracked files were searched"
echo "SCANNED=$scanned$except"
[ ! -s "$work/places" ]

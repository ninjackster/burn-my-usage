#!/usr/bin/env bash
# Tests for scripts/secret-scan.sh, on throwaway repos with made-up values: it says where a value
# is, shows no part of it, and never calls a repo clean that it couldn't scan.
#   bash tests/secret-scan.test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
# SCAN points the suite at another copy, for mutation checks.
scan=${SCAN:-"$here/../skills/burn-my-usage/scripts/secret-scan.sh"}
guard="$here/../skills/burn-my-usage/scripts/guard.sh"
tmp=$(mktemp -d)
# Git Bash doesn't convert a path with an apostrophe for git, a native program on Windows.
if command -v cygpath >/dev/null 2>&1; then tmp=$(cygpath -m "$tmp"); fi
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1
# The user's own git settings can add colour or a column to git grep's output.
printf '[user]\n\tname = t\n\temail = t@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n[color]\n\tui = always\n[grep]\n\tcolumn = true\n[log]\n\tshowRoot = false\n\tdate = relative\n[format]\n\tpretty = oneline\n[diff]\n\tnoprefix = true\n' >"$GIT_CONFIG_GLOBAL"
pass=0 fail=0 out="" rc=0
check() { # label, then a test command
  local label=$1
  shift
  if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL $label"; printf '%s\n' "$out" | sed 's/^/    /'; fi
}
is() { [ "$out" = "$1" ]; }
has() { printf '%s\n' "$out" | grep -qF -- "$1"; }

# Two sets of programs: one with no gitleaks at all, and one with a stand-in that copies $GL_REPORT,
# logs $GL_LOG and exits $GL_EXIT.
mkdir -p "$tmp/fake"
printf '%s\n' '#!/usr/bin/env bash' 'while [ $# -gt 0 ]; do' '  [ "$1" != --report-path ] || [ -z "${GL_REPORT:-}" ] || cp "$GL_REPORT" "$2"' \
  '  shift' 'done' 'echo "${GL_LOG:-}"' 'exit "${GL_EXIT:-0}"' >"$tmp/fake/gitleaks"
chmod +x "$tmp/fake/gitleaks"
fake="$tmp/fake"
if command -v cygpath >/dev/null 2>&1; then fake=$(cygpath -u "$fake"); fi  # PATH splits on the colon of C:/
without=""
IFS=: read -r -a dirs <<<"$PATH"
for d in "${dirs[@]}"; do [ -e "$d/gitleaks" ] || [ -e "$d/gitleaks.exe" ] || without="$without:$d"; done
without=${without#:}
plain() { out=$(PATH="$without" bash "$scan" "$1" 2>&1); rc=$?; }
faked() { out=$(PATH="$fake:$without" bash "$scan" "$1" 2>&1); rc=$?; }

# Made-up values, assembled here so that this file holds nothing a scanner would match.
rep() { local s="" i=0; while [ "$i" -lt "$2" ]; do s="$s$1"; i=$((i + 1)); done; printf '%s' "$s"; }
GH="gh""p_Zq3Xr8Lm2Pd7Vt1Ns6Kw9Bh4Jc5Fy0Ga7Ue2Rb"
AWS="AK""IA$(rep Q 16)"
SK="sk""-$(rep aB3 9)"
XOX="xox""b-$(rep 12 8)"
PW="hunter2""hunter2"
repo="$tmp/some repo's"
git init -q "$repo"
printf 'one\ntoken = "%s"\n' "$GH" >"$repo/app.py"
printf '%s\n' "id = $AWS" "key = $SK" "chat = $XOX $GH" >"$repo/keys.txt"
printf '%s\n' "db = postgres://admin:$PW@db.corp.net/x" "cache = redis://:$PW@10.0.0.5" "Server=s;Uid=u;Password=$PW;" >"$repo/db.txt"
printf '%s\n' "-----BEGIN RSA PRIV""ATE KEY-----" "bm90IGEga2V5" >"$repo/id.pem"
printf '%s\n' 'see https://example.com/a:b' 'task-management''-system-overview-page' 'token = os.environ["TOKEN"]' \
  "postgres://postgres:postgres@localhost:5432/dev" "https://user:pass@db.example.com" 'Server=s;Password=$PW;' \
  'url = https://$USER:${PASS}@corp.net' >"$repo/fine.txt"
: >"$repo/$GH.txt"
printf 'x = %s\n' "$AWS" >>"$repo/$GH.txt"
git -C "$repo" add -A
git -C "$repo" commit -qm fixture
printf 'token = "%s"\n' "$GH" >"$repo/untracked.env"

shows_no_value() {
  local v
  for v in "$GH" "$AWS" "$SK" "$XOX" "$PW" Zq3Xr8 QQQQ aB3aB3 hunter bm90 admin; do
    case "$out" in *"$v"*) return 1 ;; esac
  done
}
want='app.py:2: GitHub token
db.txt:1: password in a URL
db.txt:2: password in a URL
db.txt:3: password in a connection string
(a file whose name matches): cloud key
id.pem:1: private key
keys.txt:1: cloud key
keys.txt:2: API key
keys.txt:3: GitHub token
keys.txt:3: chat token
SCANNED=tracked files'
plain "$repo"
check "each place in the tracked files is named, with its kind, and nothing else" is "$want"
check "...no part of a value shows" shows_no_value
check "...and it exits 1" [ "$rc" = 1 ]

clean="$tmp/clean"
git init -q "$clean"
cp "$repo/fine.txt" "$clean/"
git -C "$clean" add -A
git -C "$clean" commit -qm fixture
plain "$clean"
check "look-alikes, variables and local or example passwords are clean" is "SCANNED=tracked files"
check "...with exit 0" [ "$rc" = 0 ]
mkdir -p "$tmp/not a repo"
plain "$tmp/not a repo"
check "a folder that isn't a repo is not scanned, never clean" is "NOT_SCANNED=not a git repository"
check "...with exit 2" [ "$rc" = 2 ]

# --- what a repo's own settings and contents can hide -------------------------------------------------
odd="$tmp/odd"
git init -q "$odd"
printf '%s\n' "a = postgres://u:p@localhost/x b = postgres://admin:$PW@db.corp.net/x  # not user@example.com" >"$odd/two.txt"
printf 'token = "%s"\n' "$GH" >"$odd/data.bin"
printf '%s\n' '*.bin binary' >"$odd/.gitattributes"
git -C "$odd" add -A
git -C "$odd" commit -qm fixture
plain "$odd"
check "a real address beside a local one, and a file called binary, are both named" is "data.bin:1: GitHub token
two.txt:1: password in a URL
SCANNED=tracked files"
git -C "$odd" update-index --add --cacheinfo "160000,$(git -C "$odd" rev-parse HEAD),lib"
plain "$odd"
check "submodules are named as left out" has "SCANNED=tracked files; not its submodules"
hidden="$tmp/hidden"
git init -q "$hidden"
printf 'token = "%s"\n' "$GH" >"$hidden/kept-out.txt"
printf 'x\n' >"$hidden/a.txt"
git -C "$hidden" add -A
git -C "$hidden" commit -qm fixture
git -C "$hidden" update-index --skip-worktree kept-out.txt
rm "$hidden/kept-out.txt"
plain "$hidden"
check "a file git was told to leave out of the working tree is named as left out" is "SCANNED=tracked files; not files its sparse checkout leaves out"
# Windows can't hold a file name with a colon, so git's answer comes from a stand-in.
mkdir -p "$tmp/fakegit"
printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in' \
  '  *" grep "*"gh[pousr]_"*) printf "notes:old.txt\0007\000%s\n" "token = $FAKE_VALUE" ;;' \
  '  *" grep "*) exit 1 ;;' '  *" rev-parse "*) echo true ;;' 'esac' >"$tmp/fakegit/git"
chmod +x "$tmp/fakegit/git"
fakegit="$tmp/fakegit"
if command -v cygpath >/dev/null 2>&1; then fakegit=$(cygpath -u "$fakegit"); fi
out=$(FAKE_VALUE=$GH PATH="$fakegit:$without" bash "$scan" "$odd" 2>&1); rc=$?
check "a colon in a file's name doesn't show the line" is "notes:old.txt:7: GitHub token
SCANNED=tracked files"
sed 's/\\0007\\000/ 7 /' "$tmp/fakegit/git" >"$tmp/fakegit/git2" && cat "$tmp/fakegit/git2" >"$tmp/fakegit/git" && rm "$tmp/fakegit/git2"
out=$(FAKE_VALUE=$GH PATH="$fakegit:$without" bash "$scan" "$odd" 2>&1); rc=$?
check "an answer from git it can't read is a failure" is "NOT_SCANNED=git grep's answer couldn't be read"

# Each program on the way from git's answer to a place, failing.
mkdir -p "$tmp/broken"
broken="$tmp/broken"
if command -v cygpath >/dev/null 2>&1; then broken=$(cygpath -u "$broken"); fi
for tool in tr sed cat; do
  rm -f "$tmp/broken"/*
  printf '%s\n' '#!/usr/bin/env bash' 'exit 3' >"$tmp/broken/$tool"
  chmod +x "$tmp/broken/$tool"
  out=$(PATH="$broken:$without" bash "$scan" "$repo" 2>&1); rc=$?
  check "a $tool that fails isn't clean" [ "$rc" = 2 ]
done

# --- gitleaks' report, from the stand-in ------------------------------------------------------------
finding() { # new|old, file, line, rule, commit
  if [ "$1" = new ]; then
    printf ' {\n  "RuleID": "%s",\n  "StartLine": %s,\n  "EndLine": 9,\n  "Match": "REDACTED",\n  "File": "%s",\n  "Commit": "%s",\n  "Message": "says \\"File\\": \\"no.txt\\""\n }' "$4" "$3" "$2" "$5"
  else
    printf ' {\n  "StartLine": %s,\n  "EndLine": 9,\n  "Match": "REDACTED",\n  "File": "%s",\n  "Commit": "%s",\n  "RuleID": "%s"\n }' "$3" "$2" "$5" "$4"
  fi
}
export GL_EXIT=9
for form in new old; do
  { printf '[\n'; finding "$form" old.py 4 rule-a 0123456789abcdef; printf ',\n'; finding "$form" b.txt 7 rule-b fedcba9876543210; printf '\n]\n'; } >"$tmp/report"
  export GL_REPORT="$tmp/report"
  faked "$clean"
  check "the history's places come with their commit ($form field order)" is "b.txt:7: rule-b in commit fedcba9
old.py:4: rule-a in commit 0123456
SCANNED=tracked files and history"
done
printf '[]\n' >"$tmp/report"
faked "$clean"
check "a finding with no place in the report isn't clean" has "NOT_SCANNED="
export GL_EXIT=0
faked "$clean"
check "nothing found in either is clean" is "SCANNED=tracked files and history"
GL_LOG="12:00AM ERR failed to scan Git repository" faked "$clean"
check "an error gitleaks only logs isn't clean" [ "$rc" = 2 ]
GL_LOG="12:00AM INF 0 commits scanned." faked "$clean"
check "a gitleaks that read no commits isn't clean" is "NOT_SCANNED=gitleaks read none of the history; the tracked files were searched"
GL_LOG="12:00AM INF 10 commits scanned." faked "$clean"
check "...and ten commits are" [ "$rc" = 0 ]
printf 'x\n' >"$odd/.gitleaks.toml"
faked "$odd"
check "a repo's own gitleaks settings and binary files are named as left out" \
  has "SCANNED=tracked files and history; not its submodules; not what its .gitleaks.toml allows in the history; not the history of files .gitattributes calls binary"
printf '%s\n' '*.txt -diff' >"$hidden/.git/info/attributes"
faked "$hidden"
check "...and so is a history hidden by attributes that aren't in a tracked file" has "not the history of files .gitattributes calls binary"
git clone -q --depth 1 "file://$clean" "$tmp/shallow" 2>/dev/null
[ "$(git -C "$tmp/shallow" rev-parse --is-shallow-repository)" = true ] || { git -C "$clean" commit -q --allow-empty -m second; rm -rf "$tmp/shallow"; git clone -q --depth 1 "file://$clean" "$tmp/shallow"; }
faked "$tmp/shallow"
check "a shallow clone's missing history is named" has "not history before this shallow clone starts"
GL_EXIT=1 faked "$repo"
check "a gitleaks that fails isn't clean" [ "$rc" = 2 ]
check "...and the tracked files' places are still given" has "app.py:2: GitHub token"
GL_REPORT="" faked "$clean"
check "a gitleaks that writes no report isn't clean" [ "$rc" = 2 ]
unset GL_EXIT GL_REPORT

if command -v gitleaks >/dev/null 2>&1; then
  printf 'x = 1\n' >"$repo/app.py"
  git -C "$repo" commit -qam "take one out"
  out=$(bash "$scan" "$repo" 2>&1); rc=$?
  check "the real gitleaks: a value a later commit took out is still found" has " in commit "
  check "...with no part of a value shown" shows_no_value
  out=$(bash "$scan" "$clean" 2>&1); rc=$?
  check "the real gitleaks: a clean repo is clean" is "SCANNED=tracked files and history"
  printf 'token = "%s" # gitleaks:allow\n' "$GH" >"$clean/allowed.txt"
  git -C "$clean" add -A
  git -C "$clean" commit -qm allowed
  git -C "$clean" rm -q allowed.txt
  git -C "$clean" commit -qm gone
  printf '[allowlist]\npaths = [".*"]\n' >"$tmp/allow-all.toml"
  out=$(GITLEAKS_CONFIG="$tmp/allow-all.toml" bash "$scan" "$clean" 2>&1); rc=$?
  check "the real gitleaks: neither an allow comment nor the user's own settings hide a value" has "allowed.txt:1: "
  printf '%s\n' '*.doc diff=conv' >"$clean/.gitattributes"
  printf 'x\n' >"$clean/a.doc"
  git -C "$clean" add -A
  git -C "$clean" commit -qm converter
  git -C "$clean" config diff.conv.textconv "sh -c 'echo ran >>\"$tmp/converted\"; echo broken >&2; exit 1'"
  out=$(bash "$scan" "$clean" 2>&1); rc=$?
  check "the real gitleaks: a diff converter that fails doesn't stop the scan" has "SCANNED=tracked files and history"
  check "...because it isn't run" [ ! -e "$tmp/converted" ]
else
  echo "SKIP the real gitleaks: it isn't installed here"
fi

# --- recurring.md asks for this script, and the guard lets a run use it ------------------------------
section=$(tr -d '\r' <"$here/../skills/burn-my-usage/recurring.md" | awk '/^## 2\. /{on=1; next} /^## /{on=0} on')
out=$section
check "recurring check 2 runs the script" has 'secret-scan.sh" "<repo>"'
out=$(printf '%s\n' "$section" | grep -E 'git grep|trufflehog|gitleaks (git|dir|detect)')
check "...and gives no search of its own" is ""
export BURN_MY_USAGE_HOME="$tmp/home"
mkdir -p "$BURN_MY_USAGE_HOME/active"
printf '%s\n' "$tmp" >"$BURN_MY_USAGE_HOME/roots.txt"
printf 'x\n' >"$BURN_MY_USAGE_HOME/active/s1"
esc() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
guarded() {
  out=$(printf '{"session_id":"s1","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"%s","description":"x"}}' \
    "$(esc "$clean")" "$(esc "$1")" | bash "$guard" 2>&1)
  case "$out" in *'"deny"'*) return 1 ;; esac
}
refused() { ! guarded "$1"; }
check "the guard is on for this session" refused 'git push --force origin main'
check "the guard allows the scan" guarded "bash \"$scan\" \"$repo\""

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

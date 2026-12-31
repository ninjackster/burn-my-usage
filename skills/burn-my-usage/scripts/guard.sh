#!/usr/bin/env bash
# burn-my-usage guard: a PreToolUse hook.
#
# Enforces a burn run's hard rules in the one session that started the run, and does nothing
# anywhere else. A run marks itself active by writing <burn home>/active/<session id>. The
# guard pulls the session id out of the hook input with a bash regex and exits when there is
# no marker, so an ordinary session pays for one bash start per tool call and nothing more.
#
# It refuses an action by printing a PreToolUse "deny" decision with a reason Claude can act
# on, and exits 0 otherwise so the normal permission flow applies.
#
# It is a seatbelt against mistakes, not a sandbox. A model that writes a script and then
# runs it can route around any string match. SECURITY.md lists what it covers and what it
# cannot.
#
# Written for bash 3.2 (macOS) and Git Bash, with no jq and as few child processes as
# possible: on Windows each one costs tens of milliseconds, and this runs on every tool call.
# JSON string values are matched with a regex, which works because a JSON string cannot hold
# a raw newline or an unescaped quote. Matching is case-insensitive (nocasematch) except where
# a flag's case changes its meaning; those places use [ = ], which nocasematch doesn't touch.
set -u
set -f
shopt -s nocasematch

IFS= read -r -d '' input || true

home=${BURN_MY_USAGE_HOME:-$HOME/.burn-my-usage}
[ -d "$home/active" ] || exit 0
re='"session_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_-]+)"'
[[ $input =~ $re ]] || exit 0
session=${BASH_REMATCH[1]}
case "${BMU_HOST:-claude-code}" in
  claude-code) marker="$home/active/$session" ;;
  codex) marker="$home/active/codex/$session" ;;
  *) exit 1 ;;
esac
[ -f "$marker" ] || exit 0

# --- from here on, a run is active in this session ---------------------------------------

case "${OSTYPE:-}" in
  msys* | cygwin* | win*) windows=1 ;;
  *) windows=0 ;;
esac

# The splitter writes this control byte where a command substitution was, so 'git -C "$(...)" push'
# stays one command (split_commands). A folder written with it is unknown until the command runs.
# It has to be a byte no command can contain. A word such as @subst@ can be typed into a path, and
# a path that held it skipped the redirect check. Claude Code escapes control bytes in its JSON,
# and json_str keeps the escape as text, so check_shell refuses a raw byte if one gets through.
subst=$'\002'
# And this one in front of what it says about the text itself.
joint=$'\004'
# A line break inside quotes. It isn't the end of a command here, but it is one again when the
# quoted text is a script (check_text): bash -c 'npm test<LF>git push ...' is two commands.
softbreak=$'\005'

# What PowerShell reads as a space besides the space and the tab: U+0085, U+00A0, U+1680, U+2000 to
# U+200A, U+2028, U+2029, U+202F, U+205F and U+3000, in UTF-8. Both versions' own parsers were asked
# about every character up to U+FFFF; the rest of the answer is control characters (json_str).
ps_spaces=$'\302\205 \302\240 \341\232\200 \342\200\200 \342\200\201 \342\200\202 \342\200\203 \342\200\204 \342\200\205 \342\200\206 \342\200\207 \342\200\210 \342\200\211 \342\200\212 \342\200\250 \342\200\251 \342\200\257 \342\201\237 \343\200\200'

# Functions return strings in REPLY to avoid a subshell per call.

# Commands can be pages long, and the hook has 15 seconds. In bash 3.2 (macOS) ${x//a/b} tries every end
# for every place a match could start, and measures the text each time: taking the quotes out of a command
# of 120 lines took it 40 seconds. So whole commands go through the next three, which read the text once
# for each match, or once in all. ${x//a/b} is for what is short, such as a path.

# REPLY = $1 with every character of $2 made $3, which is one character or none. Not for spaces or line
# breaks in $2: the shell takes several of those for one when it splits.
swap_chars() {
  REPLY=$1
  case "$1" in *["$2"]*) ;; *) return 0 ;; esac
  local IFS=$2 to=$3
  set -- $1. # the dot keeps an empty last part
  IFS=$to
  REPLY="$*"
  REPLY=${REPLY%.}
}

# REPLY = $1 with $2 made $3 wherever it stands, in any case. $2 is plain text or, with re as $4, a regex,
# and then what its first group matched stays in front of $3.
swap_text() {
  local s=$1 pre match n=0
  local -a out
  out=()
  while :; do
    if [ "${4:-}" = re ]; then [[ $s =~ $2 ]] || break; else [[ $s =~ "$2" ]] || break; fi
    match=${BASH_REMATCH[0]}
    [ -n "$match" ] || break
    pre=${s%%"$match"*}
    out[n]=$pre${4:+${BASH_REMATCH[1]:-}}$3
    n=$((n + 1))
    s=${s:$((${#pre} + ${#match}))}
  done
  out[n]=$s
  local IFS=
  REPLY="${out[*]}"
}

# REPLY = $1 with a space for each part in single quotes.
drop_single_quoted() {
  local IFS=\' part n=0 last
  local -a out
  out=()
  set -- $1.
  last=$(($# - 1))
  for part in "$@"; do
    # Every second part is inside, unless the last quote is never closed.
    if [ $((n % 2)) = 1 ]; then
      if [ "$n" = "$last" ]; then part=\'$part; else part=" "; fi
    fi
    out[n]=$part
    n=$((n + 1))
  done
  IFS=
  REPLY="${out[*]}"
  REPLY=${REPLY%.}
}

# REPLY = the first string value for key $1, unescaped. Escaped newlines become real ones, so
# the command splitter can tell a new command from a line inside a quoted string.
# unread is 1 when an escape is left as text: JSON writes other control characters that way (\f,
# \u0000), and check_shell refuses them.
json_str() {
  local re="\"$1\"[[:space:]]*:[[:space:]]*\"(([^\"\\\\]|\\\\.)*)\""
  REPLY=""
  unread=0
  [[ $input =~ $re ]] || return 0
  REPLY=${BASH_REMATCH[1]}
  case "$REPLY" in *\\*) ;; *) return 0 ;; esac
  # Split at the backslashes, each part but the first starts with what one escapes. An empty part is a
  # backslash that escapes the next one, and what follows those two is text.
  local IFS=\\ part n=0 at=text
  local -a out
  out=()
  for part in $REPLY.; do
    case "$at:$part" in
      text:*) at="" ;;
      :) part=\\ at=text ;;
      :[\"/]*) ;;
      :n*) part=$'\n'${part#?} ;;
      :r*) part=$'\r'${part#?} ;;
      :t*) part=" "${part#?} ;;
      *) unread=1 part=\\$part ;;
    esac
    out[n]=$part
    n=$((n + 1))
  done
  IFS=
  REPLY="${out[*]}"
  REPLY=${REPLY%.}
}

# REPLY = $1 with one slash for each run of them and, with dots as $2, without the . parts inside it.
squeeze() {
  local IFS=/ part n=0
  local -a parts
  parts=()
  for part in ${1}x; do # the x keeps an empty last part
    if [ "$n" -gt 0 ]; then
      case "$part" in "") continue ;; .) [ "${2:-}" != dots ] || continue ;; esac
    fi
    parts[n]=$part
    n=$((n + 1))
  done
  REPLY="${parts[*]}"
  REPLY=${REPLY%x}
}

# REPLY = a path in one comparable form: forward slashes, no doubled or trailing slash, and on
# Windows /c/x becomes c:/x. Case is left alone; comparisons ignore it.
norm() {
  local p
  swap_chars "$1" \\ /
  p=$REPLY
  if [ "$windows" = 1 ] && [[ $p =~ ^/([a-z])(/.*)?$ ]]; then
    p="${BASH_REMATCH[1]}:${BASH_REMATCH[2]:-/}"
  fi
  case "$p" in *//* | */./*) squeeze "$p" dots; p=$REPLY ;; esac
  case "$p" in */.) p=${p%/.} ;; esac
  [ "$p" = / ] || p=${p%/}
  REPLY=$p
}

# Moves the next few hundred characters of s to piece, both the caller's. Taking a character off the front
# of a text costs as much as the text is long. A piece doesn't end in a quote or an escape while more
# follows, since what those mean can hang on the next character.
next_piece() {
  piece=${s:0:400}
  s=${s:400}
  while [ -n "$s" ]; do
    case "$piece" in *[\"\'\\\`]) piece=$piece${s:0:1}; s=${s:1} ;; *) return 0 ;; esac
  done
}

# REPLY = the word without its quotes. A quote inside the other kind is text, as in the shell:
# "C:/Users/O'Brien/x" is C:/Users/O'Brien/x, not C:/Users/OBrien/x. Backslashes are left alone
# (they are Windows separators as often as escapes); an escaped quote is dropped, as before.
unquote() {
  case "$1" in
    *\"*\'* | *\'*\"*) ;;
    *) swap_chars "$1" "\"'" ""; return 0 ;;
  esac
  local s=$1 q="" p c piece plain out=""
  while [ -n "$s" ]; do
    next_piece
    plain=""
    while :; do
      case "$q" in "'") p=${piece%%\'*} ;; \") p=${piece%%[\"\\]*} ;; *) p=${piece%%[\"\'\\]*} ;; esac
      plain=$plain$p
      piece=${piece:${#p}}
      [ -n "$piece" ] || break
      c=${piece:0:1}
      piece=${piece:1}
      case "$c" in
        \\) plain=$plain$c; case "$piece" in [\"\']*) piece=${piece:1} ;; esac ;;
        "$q") q="" ;;
        *) q=$c ;;
      esac
    done
    out=$out$plain
  done
  REPLY=$out
}

json_str tool_name
tool=$REPLY
json_str cwd
cwd=${REPLY:-$PWD}
norm "$home"
home_n=$REPLY

# Refuse the call, and append one line to guard.log so the run's report (and the user) can see
# what was refused. Logging failures never block the refusal itself.
#
# The reason often quotes the command. A control byte in it, this script's own marks included, would
# make the answer invalid JSON, and an answer Claude Code can't read refuses nothing.
deny() {
  local why LC_ALL=C # so that a control byte is one whatever stands around it
  swap_chars "$1" \" ""
  swap_chars "$REPLY" \\ /
  why=$REPLY
  case "$why" in *[[:cntrl:]]*) swap_text "$why" "$subst" '$(...)'; why=$(printf '%s' "$REPLY" | LC_ALL=C tr '\001-\037\177' ' ') ;; esac
  printf '%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$session" "$tool" "$why" >>"$home/guard.log" 2>/dev/null
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"burn-my-usage guard: %s (a burn run is active in this session; /burn-my-usage stop ends it)"}}\n' "$why"
  exit 0
}

# An until-limit run that the usage limit stopped (until-limit.sh) is over. If Claude Code
# carries on by itself after the reset, no message starts the turn to say so: refuse the first
# call once with the instruction to wrap up. A message from the user says it instead.
if [ -f "$home/limit-hit/$session" ] && [ ! -f "$home/limit-hit/$session.told" ] &&
  : >"$home/limit-hit/$session.told" 2>/dev/null; then
  deny "the usage limit stopped this until-limit run at $(sed -n 2p "$home/limit-hit/$session"), so the run is over. Start nothing new: commit the item in hand with WIP: in the message, update its card and finish the run (workflow section 7). If this call was part of that, repeat it"
fi

# --- paths --------------------------------------------------------------------------------

secret_path() {
  norm "$1"
  local p=$REPLY base=${REPLY##*/}
  case "$base" in
    .env.example | .env.sample | .env.template | .env.dist | .env.defaults | .env.test.example) return 1 ;;
    .env | .env.* | *.env) return 0 ;;
    # A glob such as .env* names every env file, and the shell expands it after this check.
    .env[*?[]* | *.env[*?[]*) return 0 ;;
    *.pem | *.key | *.p12 | *.pfx | *.keystore | *.jks | *.kdbx | *.ovpn | *.gpg | *.asc) return 0 ;;
    id_rsa* | id_dsa* | id_ecdsa* | id_ed25519* | .netrc | _netrc | .npmrc | .pypirc | .git-credentials) return 0 ;;
    credentials | credentials.json | token.json | tokens.json | *.tfstate | *.tfstate.backup) return 0 ;;
    secret.json | secrets.json | secret.yaml | secrets.yaml | secret.yml | secrets.yml | secrets.toml) return 0 ;;
    service-account*.json | service_account*.json) return 0 ;;
  esac
  case "/$p/" in
    */.ssh/* | */.aws/* | */.gnupg/* | */.kube/* | */.docker/config.json/* | */.config/gh/* | */.codex/auth.json/* | */.codex/.sandbox-secrets/* | */.codex/sessions/* | */.claude/.credentials.json/* | */.claude/.claude.json/* | */.claude/projects/*) return 0 ;;
    */.codex/*.sqlite* | */.claude/history.jsonl/*) return 0 ;;
  esac
  return 1
}

# REPLY = where a path really leads: a link in the last place is followed, and the deepest folder
# that exists is resolved. A name comparison alone is defeated by a link to the burn home, or by
# /private/tmp for /tmp. Resolving a folder starts a child process, so the last one is remembered.
real_from="" real_to=""
real_path() {
  local p=$1 rest="" l n=0
  REPLY=$p
  # A page of text, or one longer than any path may be, is no path.
  case "$p" in *$'\n'* | *"$softbreak"*) return 0 ;; /* | [A-Za-z]:/*) [ ${#p} -le 1024 ] || return 0 ;; *) return 0 ;; esac
  while [ -L "$p" ] && [ "$n" -lt 20 ]; do
    l=$(readlink "$p") || break
    case "$l" in /* | [A-Za-z]:/*) p=$l ;; *) p="${p%/*}/$l" ;; esac
    n=$((n + 1))
  done
  while [ ! -d "$p" ]; do
    case "$p" in */*) ;; *) return 0 ;; esac
    rest="/${p##*/}$rest"
    p=${p%/*}
    [ -n "$p" ] || p=/
  done
  if [ -z "$real_from" ] || [ "$p" != "$real_from" ]; then
    l=$(cd -P "$p" 2>/dev/null && pwd -P) || return 0
    real_from=$p real_to=$l
  fi
  norm "${real_to%/}$rest"
}

# REPLY = the path as it sits under the burn home ($home_n/...), however it was reached, or "".
home_real=""
home_form() {
  local p
  norm "$1"
  p=$REPLY
  if under "$p" "$home_n"; then return 0; fi
  if [ -z "$home_real" ]; then real_path "$home_n"; home_real=$REPLY; fi
  real_path "$p"
  if under "$REPLY" "$home_real"; then REPLY="$home_n${REPLY:${#home_real}}"; else REPLY=""; fi
}

# The files of the burn home that direct later runs, or that something runs or loads. Only programs
# known to read are given one of these by name (check_segment).
steering="config.md recurring.md lessons.md wishlist.md launch-settings.json statusline-next evidence"

# Files the run may read but never change: agent and CI configuration, git internals, and the
# run's own controls. $2 = named: compare the name only, without looking where the path leads.
protected_path() {
  norm "$1"
  local p=$REPLY
  case "/$p/" in
    */.claude/* | */.agents/* | */.codex/* | */.git/* | */.github/workflows/* | */.circleci/* | */.buildkite/* | */.gitlab/ci/*) return 0 ;;
    */.gitlab-ci.yml/* | */azure-pipelines.yml/* | */jenkinsfile/* | */bitbucket-pipelines.yml/*) return 0 ;;
  esac
  case "$p" in
    # The status line runs what is in statusline-next, outside every hook. A session opened in the burn
    # home would load the other four.
    "$home_n"/statusline-next | "$home_n"/claude.md | "$home_n"/claude.local.md | "$home_n"/agents.md | "$home_n"/.mcp.json) return 0 ;;
    # What directs later runs is the user's; a run ticks a wish it has built, and no more (check_wishlist_edit).
    "$home_n"/recurring.md | "$home_n"/lessons.md | "$home_n"/wishlist.md | "$home_n"/launch-settings.json) return 0 ;;
    # The record of what was checked, which scripts/evidence.sh writes. An arm that is spent stays so.
    "$home_n"/evidence | "$home_n"/evidence/* | "$home_n"/arm-spent | "$home_n"/arm-spent/*) return 0 ;;
    "$home_n"/config.md | "$home_n"/guard-deny.txt | "$home_n"/guard-allow-mcp.txt | "$home_n"/guard-allow-ssh.txt | "$home_n"/roots.txt | "$home_n"/bin | "$home_n"/bin/* | "$home_n"/active | "$home_n"/active/* | "$home_n"/owned | "$home_n"/owned/* | "$home_n"/run.lock | "$home_n"/run.lock/* | "$home_n"/usage | "$home_n"/usage/* | "$home_n"/usage.json | "$home_n"/guard.log | "$home_n"/burn-it-all | "$home_n"/burn-it-all/* | "$home_n"/limit-hit | "$home_n"/limit-hit/* | "$home_n"/page-answers | "$home_n"/page-answers/*) return 0 ;;
  esac
  [ -z "${2:-}" ] || return 1
  # The same file by another route.
  home_form "$p"
  [ -n "$REPLY" ] && [[ $REPLY != "$p" ]] && protected_path "$REPLY" named && return 0
  real_path "$p"
  [[ $REPLY != "$p" ]] && protected_path "$REPLY" named
}

# Refuses a shell command's write to a run control. $1 = the path. The home itself counts, since
# copying a folder onto it replaces what is inside, and so does a pattern that could match there.
deny_control() {
  local h
  home_form "$1"
  h=$REPLY
  [ -n "$h" ] || return 0
  [[ $h != "$home_n" ]] || deny "the command writes to the burn home itself; name a file in the run's own folder instead"
  case "$h" in "$home_n"/evidence | "$home_n"/evidence/*) own_file_refusal evidence ;; esac
  protected_path "$h" named && deny "the command changes a run control; use the run scripts to manage it"
  h=${h#"$home_n"/}
  case "${h%%/*}" in *[\*\?\[\{]*) deny "a pattern in the burn home could match a run control; name the file" ;; esac
  return 0
}

# Is this path ($1, from norm) one of the run's own records? Those can be written at any usage level: a run
# that stops for usage still has to write its log, handoffs, inbox and lessons. An item's worktree is no
# record, though it is in the burn home too.
own_record() {
  case "$1" in
    "$home_n"/runs/* | "$home_n"/handoffs/*) return 0 ;;
    "$home_n"/inbox.md | "$home_n"/inbox-archive.md | "$home_n"/ideas.md | "$home_n"/lessons-proposed.md | "$home_n"/recurring-state.md | "$home_n"/wishlist.md) return 0 ;;
  esac
  return 1
}

under() { # path, dir: is path inside dir (both normalised)?
  case "$1/" in "$2"/*) return 0 ;; esac
  return 1
}

# Prefix checks are lexical. A parent segment can cross a root or hide a control file.
# Reject it for writes rather than guessing the eventual filesystem destination.
reject_parent_write() {
  norm "$1"
  case "/$REPLY/" in
    */../*) deny "write paths containing a parent traversal are refused; use the canonical absolute path" ;;
  esac
}

# Windows opens config.md::$DATA as config.md, folder::$INDEX_ALLOCATION/x as folder/x, and may
# drop the dots or spaces that end a name, while the checks here compare names. No ordinary path
# has a colon after its drive, or a name that ends that way, so a write to one is refused.
# The colon of $env:TEMP or ${OUT:-x} belongs to the variable, and a name with a $ in it is none of
# the names checked here.
reject_other_spelling() {
  local p re='[^/.][. ]+/' var='\$\{?[A-Za-z_][A-Za-z0-9_]*:-?' d='$'
  [ "$windows" = 1 ] || return 0
  norm "$1"
  p=$REPLY
  case "$p" in [A-Za-z]:*) p=${p#??} ;; esac
  while [[ $p =~ $var ]]; do p=${p/"${BASH_REMATCH[0]}"/$d}; done
  case "$p" in *:*) deny "write paths with a colon after the drive letter (an NTFS stream) are refused; use the file's plain path" ;; esac
  [[ $p/ =~ $re ]] && deny "write paths with a name that ends in a dot or a space are refused; Windows drops it, so use the plain name"
  return 0
}

# REPLY = the path as Windows would read it: each name without a stream or the dots and spaces that
# end it. For the words of a shell command, which can be text as well as paths ("Set-Content x.txt
# 'Done.'"), so a colon or a final dot alone is no reason to refuse one.
plain_spelling() {
  local p drive="" name n=0
  local -a out
  norm "$1"
  [ "$windows" = 1 ] || return 0
  p=$REPLY
  case "$p" in [A-Za-z]:*) drive=${p:0:2}; p=${p:2} ;; esac
  local IFS=/
  out=()
  p=$p/x # keeps an empty last name. In the variable, since the shell splits nothing that is typed out
  for name in $p; do
    name=${name%%:*}
    while :; do case "$name" in . | ..) break ;; *. | *" ") name=${name%?} ;; *) break ;; esac; done
    out[n]=$name
    n=$((n + 1))
  done
  REPLY="${out[*]}"
  REPLY=$drive${REPLY%/x}
}

# REPLY = the Windows folder /tmp is mounted on, or "" elsewhere. On Windows a hook gets
# TEMP=/tmp (Git Bash's runtime rewrites the variable when Claude Code starts bash), while
# Claude Code names files with Windows paths, its session scratchpad in %TEMP% among them. One
# child process, and only when a write is checked.
win_tmp() {
  if [ -z "${wintmp_set:-}" ]; then
    wintmp=""
    if [ "$windows" = 1 ]; then
      wintmp=$(cygpath -m /tmp 2>/dev/null)
      [ -n "$wintmp" ] || wintmp=${LOCALAPPDATA:+$LOCALAPPDATA/Temp}
    fi
    wintmp_set=1
  fi
  REPLY=$wintmp
}

# REPLY = the path with its Windows 8.3 short names (GITHUB~1) expanded, or "" when it has none.
# Windows resolves them, so GITHUB~1/WORKFL~1/ci.yml is .github/workflows/ci.yml, while the checks
# here compare names. Callers use the long form only to refuse more, never less: %TEMP% is often a
# short path too. One child process, and only for a path with a ~digit in it.
long_name() {
  REPLY=""
  [ "$windows" = 1 ] || return 0
  case "$1" in *~[0-9]*) ;; *) return 0 ;; esac
  norm "$1"
  local p=$REPLY rest="" long
  REPLY=""
  while [ ! -e "$p" ]; do
    case "$p" in */*) ;; *) return 0 ;; esac
    rest="/${p##*/}$rest"
    p=${p%/*}
    [ -n "$p" ] || return 0
  done
  long=$(cygpath -m -l "$p" 2>/dev/null) || return 0
  REPLY=$long$rest
}

# Returns 0 (outside, so the caller refuses) unless the path is under a root in roots.txt, the
# burn home or a temp dir. A missing or empty roots.txt leaves only the burn home and temp:
# it fails closed. start.sh also refuses to start a run without a usable roots.txt.
outside_roots() {
  norm "$1"
  local p=$REPLY r
  under "$p" "$home_n" && return 1
  write_bases
  for r in "${bases[@]}"; do
    under "$p" "$r" && return 1
  done
  return 0
}

# bases = the folders outside_roots allows, normalised, the burn home first. Read once a call.
bases_set=""
write_bases() {
  local r
  [ -z "$bases_set" ] || return 0
  bases_set=1
  bases=("$home_n" "$home_n/worktrees")
  win_tmp
  for r in "${TMPDIR:-}" "${TEMP:-}" "${TMP:-}" /tmp /private/tmp /var/folders "$REPLY"; do
    [ -n "$r" ] || continue
    norm "$r"
    bases+=("$REPLY")
  done
  [ -s "$home/roots.txt" ] || return 0
  while IFS= read -r r || [ -n "$r" ]; do
    # A comment starts the line or follows a space, so a folder named c# keeps its name.
    case "$r" in "#"*) continue ;; *[[:space:]]"#"*) r=${r%%[[:space:]]"#"*} ;; esac
    r=${r%$'\r'}
    r=${r#"${r%%[![:space:]]*}"}
    r=${r%"${r##*[![:space:]]}"}
    [ -n "$r" ] || continue
    case "$r" in "~"/*) r="$HOME/${r#\~/}" ;; esac
    norm "$r"
    bases+=("$REPLY")
  done <"$home/roots.txt"
}

# REPLY = the first link a path goes through, or is itself, below the folder that makes it writable, or "".
# Everything here compares names, so a link to the burn home, or to a .git, would lead past all of it.
# A root, a temp folder, the burn home or its worktrees folder may itself be a link: that is the user's
# arrangement. So is one above them, and a path in none of them isn't looked at. The walk goes down
# from that folder and ends at the first name that isn't there, so a word that is really a page of
# text costs one look.
# $2 = above: a link that is the path itself doesn't count, for a command that removes the link.
link_on() {
  local p=$1 r base="" rest name slash=$'\002' nl=$'\n'
  REPLY=""
  case "$p" in "" | *"$nl"* | *"$softbreak"*) return 0 ;; esac
  write_bases
  if [ "$windows" = 1 ]; then
    plain_spelling "$p"
    p=$REPLY
  else
    # Here a backslash is part of a name, and norm makes it a slash.
    norm "${p//\\/$slash}"
    p=${REPLY//$slash/\\}
  fi
  REPLY=""
  for r in "${bases[@]}"; do
    under "$p" "$r" && [ ${#r} -gt ${#base} ] && base=$r
  done
  [ -n "$base" ] || return 0
  rest=${p:$((${#base} + 1))}
  p=$base
  while [ -n "$rest" ]; do
    name=${rest%%/*}
    case "$rest" in */*) rest=${rest#*/} ;; *) rest="" ;; esac
    [ -n "$rest" ] || [ "${2:-}" != above ] || return 0
    p=$p/$name
    if [ -L "$p" ]; then
      REPLY=$p
      return 0
    fi
    [ -e "$p" ] || return 0
  done
}

# Refuses a write through a link. $1 = the path, $2 as for link_on.
no_link() {
  link_on "$@"
  if [ -z "$REPLY" ]; then
    # Windows takes the .. out of a path before it looks, so a missing name in front of one is no end.
    norm "$1"
    case "/$REPLY/" in
      */../*) fold "$REPLY"; link_on "$REPLY" "${2:-}" ;;
      *) REPLY="" ;;
    esac
  fi
  [ -z "$REPLY" ] || deny "$REPLY is a link, so what this writes is somewhere else, where the guard can't tell which rules hold. Use the real path (readlink or realpath prints it)"
}

# The answers in an INBOX.md (on stdin), one a line: the card's heading, the first word of the ticked
# box and, for a Merge, the commit on the card (tip: in its comment line), which is what the user
# approved. A reopened card's earlier ticks don't count.
inbox_answers() {
  LC_ALL=C awk -v sep="$softbreak" '
    function flush(   i) { for (i = 1; i <= n; i++) print head sep box[i] sep (box[i] == "merge" ? tip : ""); n = 0 }
    { sub(/\r$/, ""); l = tolower($0) }
    l ~ /^#+ / { flush(); head = l; tip = ""; next }
    tip == "" && l ~ /^[ \t]*<!--/ && match(l, /[^a-z-]tip:[ \t]*[0-9a-f]+/) { tip = substr(l, RSTART, RLENGTH); sub(/.*[: \t]/, "", tip) }
    l ~ /^[ \t]*\*\*reopened/ { n = 0 }
    l ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]+\[x\]/ { l = substr(l, index(l, "[x]") + 3); sub(/^[ \t*]+/, "", l); sub(/[ \t.:*(].*/, "", l); box[++n] = l }
    END { flush() }'
}

# Sets text and after, the caller's: a file of the burn home before this edit and after it.
edit_text() { # the file's name
  local LC_ALL=C old new pre rest all=0
  text=""
  after=""
  # Its tabs as spaces, as json_str reads the edit's.
  [ ! -f "$home/$1" ] || text=$(tr -d '\r' <"$home/$1" | tr '\t' ' '; printf x)
  text=${text%x}
  if [ "$tool" = Write ]; then
    json_str content
    after=$REPLY
    return 0
  fi
  [ "$tool" = Edit ] || deny "change $1 with Edit or Write, one change at a time"
  [[ $input =~ \"replace_all\"[[:space:]]*:[[:space:]]*true ]] && all=1
  json_str old_string
  old=${REPLY//$'\r'/}
  json_str new_string
  new=$REPLY
  rest=$text
  pre=${rest%%"$old"*}
  [ -n "$old" ] && [ "$pre" != "$rest" ] ||
    deny "the guard can't find the text this edit replaces in $1, so it can't tell what it changes. Read the file and quote it exactly"
  while [ "$pre" != "$rest" ]; do
    after=$after$pre$new
    rest=${rest:$((${#pre} + ${#old}))}
    [ "$all" = 1 ] || break
    pre=${rest%%"$old"*}
  done
  after=$after$rest
}

# An edit may leave no answer in INBOX.md that wasn't there before: no new tick, and none moved to
# another box, another card or another commit.
check_inbox_edit() {
  local LC_ALL=C text after before line
  edit_text INBOX.md
  before=$(printf '%s' "$text" | inbox_answers)
  after=$(printf '%s' "$after" | inbox_answers)
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case $'\n'"$before"$'\n' in *$'\n'"$line"$'\n'*) ;; *) deny "this edit leaves an answer in INBOX.md that the user didn't give: a new tick, or one on another box, card or commit. Only the user answers. Leave every box empty; to ask again, or when a branch has moved, add a **Reopened <date>:** line with fresh boxes under it" ;; esac
  done <<<"$after"
}

# The wishlist, recurring.md and lessons.md direct later runs, so a run that was misled could
# queue work, switch a check on or teach the next run a bad habit. All three are the user's
# (protected_path). The one change a run may make is ticking a wish it has built, with Edit:
# apart from the ticks, the text before and after must be the same.
check_wishlist_edit() {
  local before after
  [ "$tool" = Edit ] || deny "wishlist.md is the user's list. A run only ticks an item it has built, with the Edit tool; suggestions go in ideas.md"
  local re='"replace_all"[[:space:]]*:[[:space:]]*true'
  [[ $input =~ $re ]] && deny "tick one wish at a time in wishlist.md, not every match"
  [ "$(json_all new_string | count_ticks)" -gt "$(json_all old_string | count_ticks)" ] ||
    deny "a run only ticks items in wishlist.md; it never unticks one"
  before=$(json_all old_string | sed 's/^"old_string"[[:space:]]*:[[:space:]]*//; s/\[[xX]\]/[ ]/g')
  after=$(json_all new_string | sed 's/^"new_string"[[:space:]]*:[[:space:]]*//; s/\[[xX]\]/[ ]/g')
  [ -n "$before" ] && [ "$before" = "$after" ] ||
    deny "this edit changes more than the ticks in wishlist.md. Only the user adds or rewords a wish; suggestions go in ideas.md"
}

count_ticks() { grep -oE '\[[xX]\]' | wc -l | tr -d ' '; }

# Every value for a key, still escaped.
json_all() {
  printf '%s' "$input" | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]|\\\\.)*\""
}

# The one thing a run may read under ~/.claude/projects. Claude Code saves a tool's output there
# when it is too long for a reply, as <project>/<session id>/tool-results/<name>, and tells the
# session to open it with Read. Everything around it is transcripts and other sessions. The Read
# tool only, one file directly in this session's own folder, its path spelled out plainly, and no
# link on the way. Anything else falls through to the secret-path check, which refuses it.
own_tool_result() { # the path as given
  local LC_ALL=C p base rest real plain=0 re
  [ "$tool" = Read ] && [ "${BMU_HOST:-claude-code}" = claude-code ] && key_once file_path || return 1
  # Elsewhere a backslash is part of a name, and norm would turn it into a slash.
  [ "$windows" = 1 ] || [[ $1 != *\\* ]] || return 1
  norm "$HOME/.claude/projects"
  base=$REPLY
  norm "$1"
  p=$REPLY
  under "$p" "$base" || return 1
  rest=${p:$((${#base} + 1))}
  # No dot first and no dot or space last, no colon and no ~: that leaves out .., NTFS streams and
  # short names. The session id is compared with its case.
  re="^[A-Za-z0-9_-]+/$session/tool-results/[A-Za-z0-9_-]([A-Za-z0-9._-]*[A-Za-z0-9_-])?\$"
  shopt -u nocasematch
  [[ $rest =~ $re ]] && plain=1
  shopt -s nocasematch
  [ "$plain" = 1 ] || return 1
  secret_path "${p##*/}" && return 1
  # The folder must really be where its name says (a symlink or a junction isn't), and the file a
  # plain file with one name: a hard link could be a transcript. Windows can spell the project's
  # folder in another case than Claude Code does (c--Code, C--Code).
  real=$({ cd "$base" && pwd -P && cd "./${rest%/*}" && pwd -P; } 2>/dev/null) || return 1
  [[ ${real#*$'\n'} == "${real%%$'\n'*}/${rest%/*}" ]] || return 1
  [ -n "$(find "$p" -prune -type f -links 1 2>/dev/null)" ]
}

check_file_tool() {
  local key=file_path p lp
  case "$tool" in
    NotebookEdit) key=notebook_path ;;
    Grep | Glob) key=path ;;
  esac
  json_str "$key"
  p=$REPLY
  [ -n "$p" ] || return 0
  own_tool_result "$p" && return 0
  long_name "$p"
  lp=$REPLY
  if secret_path "$p" || { [ -n "$lp" ] && secret_path "$lp"; }; then
    deny "$p looks like a secret or credential file. A burn run never reads or writes secrets; if the work needs one, write it up as a job for the user"
  fi
  case "$tool" in Read | Grep | Glob) return 0 ;; esac
  reject_parent_write "$p"
  reject_other_spelling "$p"
  no_link "$p"
  home_form "$p"
  if [[ $REPLY == "$home_n"/wishlist.md ]]; then
    check_wishlist_edit
    return 0
  fi
  case "$REPLY" in "$home_n"/evidence | "$home_n"/evidence/*) deny "$p is the record of what was checked, and only scripts/evidence.sh writes it. Reading it is fine" ;; esac
  if protected_path "$p" || { [ -n "$lp" ] && protected_path "$lp"; }; then
    deny "$p is agent, CI or git configuration, or one of the run's own controls. Changing it changes what runs with the user's credentials, so it needs the user: write it up as a question in the inbox"
  fi
  if outside_roots "$p"; then
    deny "$p is outside the folders this run may change (roots.txt in the burn home)"
  fi
  # Compared normalised, because Claude Code can send a Windows path with backslashes, which the raw
  # path never matched. Elsewhere a backslash is part of a file name, so a path with one isn't a record.
  norm "$p"
  { [ "$windows" = 1 ] || [[ $p != *\\* ]]; } && own_record "$REPLY" || cost_gate
  protect_checkout "$p"
  for p in "$p" "$lp"; do
    [ -n "$p" ] || continue
    home_form "$p"
    case "$REPLY" in "$home_n"/inbox.md) check_inbox_edit ;; esac
  done
}

# --- shell commands -----------------------------------------------------------------------

# REPLY = the folder a word names, or "" when it can't be known before the command runs: a
# command substitution, or a relative path from a folder that is itself unknown.
resolve_dir() { # word as typed, current dir
  unquote "$1"
  resolve_path "$REPLY" "$2"
}

# Like resolve_dir, for a word already unquoted. Unquoting twice would drop quotes that are
# part of the name: the apostrophe in "C:/Users/O'Brien" survives the first pass, not a second.
resolve_path() { # unquoted word, current dir
  local d=$1
  case "$d" in *"$subst"*) REPLY=""; return 0 ;; esac
  # The home folder written out, or $USERPROFILE, would otherwise resolve under the current folder.
  # By length, since PowerShell's $pwd is $PWD too, and with a backslash after it as often as a slash.
  case "$d" in
    '$PWD' | '$PWD'[/\\]*) d=.${d:4} ;;
    '${PWD}' | '${PWD}'[/\\]*) d=.${d:6} ;;
    '$HOME' | '$HOME'[/\\]*) d=$HOME${d:5} ;;
    '${HOME}' | '${HOME}'[/\\]*) d=$HOME${d:7} ;;
    '$USERPROFILE' | '$USERPROFILE'[/\\]*) d=${USERPROFILE:-$HOME}${d:12} ;;
    '${USERPROFILE}' | '${USERPROFILE}'[/\\]*) d=${USERPROFILE:-$HOME}${d:14} ;;
  esac
  case "$d" in
    "~") d=$HOME ;;
    "~"/*) d="$HOME/${d#\~/}" ;;
  esac
  # full: the path is the same whatever folder the command runs in.
  full=1
  case "$d" in
    /* | [A-Za-z]:* | \\*) REPLY=$d ;;
    *) full=0; if [ -n "$2" ]; then REPLY="$2/$d"; else REPLY=""; fi ;;
  esac
}
full=1

cost_ok=0 # 1 once this call has passed cost_gate

# 0 while the folder is only the guard's best guess: after a cd in a pipe, a background job, a
# condition or { }, one that may have failed, or popd (follow_cd, follow_joint). The guess still
# serves the rules about files; the rules about branches refuse (known_dir).
sure=1

# Rules that depend on the branch can't be checked in an unknown folder (resolve_dir), so they
# refuse there. Reads in that folder are fine.
known_dir() { # dir, what
  [ -n "$1" ] || deny "$2 runs in a folder named by a command substitution, so the guard can't tell which branch it is on. Use the repository's path instead: cd <path> && git ..."
  [ "$sure" = 1 ] || deny "the guard can't tell which folder $2 runs in: a cd in a pipe, a background job, a condition or braces, a cd that may fail, popd and --work-tree all leave that open. Use git -C <full path>, or start with cd <full path> &&"
}

current_branch() { git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null; }
repo_top() { git -C "$1" rev-parse --show-toplevel 2>/dev/null; }
commit_of() { git -C "$1" rev-parse -q --verify "$2^{commit}" 2>/dev/null; } # dir, name as git reads it

# The name a card has for the repository: its own folder's, also from a linked worktree elsewhere.
repo_name() { # dir
  local d
  d=$(git -C "$1" rev-parse --git-common-dir 2>/dev/null)
  case "$d" in /*/.git | [A-Za-z]:/*/.git) d=${d%/.git} ;; *) d=$(repo_top "$1") ;; esac
  printf '%s\n' "${d##*/}"
}

# The repository's default branch, found as repo-check.sh finds it. A rename on the remote can leave
# origin/HEAD naming a branch that is gone, and that one doesn't count.
default_branch() { # dir
  local b
  b=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
  if [ -n "$b" ] && [ -n "$(commit_of "$1" "refs/remotes/$b")" ]; then printf '%s\n' "${b#origin/}"; return 0; fi
  for b in main master trunk develop; do
    [ -z "$(commit_of "$1" "refs/remotes/origin/$b")$(commit_of "$1" "refs/heads/$b")" ] || { printf '%s\n' "$b"; return 0; }
  done
}

# Does a commit bring another burn/ branch in with it? True of a stacked branch until its base is
# merged. REPLY = that branch. One whose base has moved on since isn't seen: nothing in git says which
# of the two was the base.
holds_another() { # dir, commit, its branch, the full ref of the branch it goes onto
  local coming id name
  coming=$(git -C "$1" rev-list "$2" --not "$4" -- 2>/dev/null)
  while IFS=' ' read -r id name; do
    name=${name#refs/heads/}
    name=${name#refs/remotes/origin/}
    [ "$name" = "$3" ] || [ "$id" = "$2" ] || [[ $coming != *"$id"* ]] || { REPLY=$name; return 0; }
  done < <(git -C "$1" for-each-ref --format='%(objectname) %(refname)' --merged="$2" refs/heads/burn refs/remotes/origin/burn 2>/dev/null)
  return 1
}

# The burn home's own repository (if it is one), not a worktree that happens to live inside it. A
# .git that is a file would make the home a worktree of some other repository.
is_home_repo() {
  local top
  [ -d "$home/.git" ] || return 1
  top=$(repo_top "$1")
  [ -n "$top" ] || return 1
  norm "$top"
  [[ $REPLY == "$home_n" ]]
}

# Is Merge ticked in INBOX.md on a card whose heading names this repo and branch, and which names this
# commit? A card has the short form, so no other object in the repository may start the same.
merge_approved() { # branch, repo, full commit id, dir
  local head box tip dot=$'\302\267'
  [ -f "$home/INBOX.md" ] || return 1
  while IFS=$softbreak read -r head box tip; do
    head=" ${head//[\`*|:]/ } "
    head=${head//$dot/ }
    [ "$box" = merge ] && [ ${#tip} -ge 7 ] && [[ $head == *" $1 "* && $head == *" $2 "* ]] &&
      [ "$(git -C "$4" rev-parse --disambiguate="$tip" 2>/dev/null)" = "$3" ] && return 0
  done < <(inbox_answers <"$home/INBOX.md")
  return 1
}

# The same approval given on the inbox page: an answer saved this session by ArtifactData into
# <burn home>/page-answers/<session>/answers (a run control: no file tool writes it, and no shell command may name it) that says merge and
# names this repo, branch and commit. An answer saved more than 15 minutes ago doesn't count: the
# user may have changed it on the page since.
page_merge_approved() { # branch, repo, full commit id
  local d="$home/page-answers/$session/answers"
  [ -d "$d" ] || return 1
  find "$d" -type f -name '*.json' -mmin -15 -exec awk -v b="$1" -v r="$2" -v t="$3" '
    function flush() { if (m && gb && gr && gt) print "approved" }
    BEGIN { b = "\"branch\":\"" tolower(b) "\""; r = "\"repo\":\"" tolower(r) "\""; t = "\"tip\":\"" t "\"" }
    FNR == 1 { flush(); m = gb = gr = gt = 0 }
    {
      s = $0
      sub(/^[[:space:]]+/, "", s); sub(/,?[[:space:]]*$/, "", s)
      sub(/"[[:space:]]*:[[:space:]]*"/, "\":\"", s)
      l = tolower(s)
      if (l == "\"action\":\"merge\"") m = 1
      if (l == b) gb = 1
      if (l == r) gr = 1
      if (s == t) gt = 1
    }
    END { flush() }' {} + 2>/dev/null | grep -q approved
}

# A git switch or checkout earlier in the same command changes the branch later parts of the
# command run on, but the repository won't show it until the command runs. So the guard
# remembers it: switched_top is the repository, switched_branch the branch ("" if unknown).
#
# It counts as having worked only as far as && carries it (forget_switch). switched_lost: more than
# one repository was switched, or one the guard couldn't place, so no branch is known any more.
switched_top=""
switched_branch=""
switched_lost=0
switches=0     # how many the call holds so far
fresh_switch=0 # one of them is in the && list being read
alongside=0    # over 0 after a | or an &: the command before it may still be running
branch_in() { # the branch $1 will be on when this part of the command runs
  local top
  [ "$switched_lost" = 0 ] || return 0
  if [ -n "$switched_top" ]; then
    top=$(repo_top "$1")
    if [ -n "$top" ] && [ "$top" = "$switched_top" ]; then
      printf '%s\n' "$switched_branch"
      return 0
    fi
  fi
  current_branch "$1"
}

# The && list that holds a switch has ended, so what follows runs whether it worked or not. That
# makes no difference when it is the only one and both branches are burn/ ones.
forget_switch() {
  [ "$fresh_switch" = 1 ] || return 0
  fresh_switch=0
  if [ "$switches" = 1 ] && [ "$switched_lost" = 0 ]; then
    case "$switched_branch:$(current_branch "$switched_top")" in
      burn/proof-* | *:burn/proof-*) ;;
      burn/*:burn/*) return 0 ;;
    esac
  fi
  switched_branch=""
}

# A command that moves to a branch the guard doesn't read (gh pr checkout, git stash branch).
lose_branch() {
  switches=$((switches + 1))
  fresh_switch=1
  switched_lost=1
}

# Records the branch a git switch/checkout moves to. $1 = dir, $2 = switch|checkout, then args.
# A checkout of files (git checkout -- f, git checkout f, git checkout main f) moves nothing. Anything
# unclear (git checkout -, a commit, an option not listed here) counts as an unknown branch, which no
# rule treats as a burn/ one.
note_switch() {
  local dir=$1 sub=$2 a target="" known=0 odd=0 track=0 grab=0 cand="" names=0 top files=0
  shift 2
  for a in "$@"; do
    [ "$files" = 0 ] || return 0
    unquote "$a"
    a=$REPLY
    if [ "$grab" = 1 ]; then target=$a; known=1; grab=0; continue; fi
    case "$a" in
      # Files follow it, but git checkout main -- alone moves to main, and so does git switch -- main.
      --) [ "$sub" = switch ] || files=1 ;;
      -b | -B | --create | --force-create) grab=1 ;;
      -q | --quiet | --progress | --no-progress | --guess | --no-guess | -m | --merge | --ours | --theirs | --ignore-other-worktrees | --recurse-submodules | --no-recurse-submodules) ;;
      # Without -b or -c, git names the branch after what follows the first slash: y for burn/y.
      -t | --track | --no-track) track=1 ;;
      -*)
        # switch -c and -C create; for checkout they don't exist. A lone dash is the branch before this
        # one. Any other option may hold a name (-cmain), take the next word as its value, or switch
        # nothing (-p).
        if [ "$sub" = switch ] && { [ "$a" = -c ] || [ "$a" = -C ]; }; then grab=1; else odd=1; fi
        ;;
      *) names=$((names + 1)); [ -n "$cand" ] || cand=$a ;;
    esac
  done
  if [ "$odd" = 1 ] || [ "$track$known" = 10 ]; then
    target=""
    known=1
  elif [ "$known" = 0 ] && [ -n "$cand" ]; then
    # With two names, the first is a commit to take the others from.
    [ "$sub" = switch ] || [ "$names" -lt 2 ] || return 0
    # show-ref takes the exact name. rev-parse would take burn/x~0 for a branch as well.
    if [ "$sub" = switch ] ||
      git -C "$dir" show-ref -q --verify "refs/heads/$cand" 2>/dev/null ||
      git -C "$dir" show-ref -q --verify "refs/remotes/origin/$cand" 2>/dev/null; then
      target=$cand
      known=1
    # Not a commit and not a file: perhaps a branch made earlier in the same command.
    elif [ ! -e "$dir/$cand" ] || git -C "$dir" rev-parse -q --verify "$cand^{commit}" >/dev/null 2>&1; then
      known=1
    fi
  fi
  [ "$known" = 1 ] || return 0
  [ "$sub_text" = 0 ] || deny "a git $sub inside a command substitution moves the branch under the command around it. Run it first, on its own"
  # So does one that runs at the same time as what stands before it: git commit & git switch main.
  [ "$alongside" = 0 ] || deny "a git $sub in a pipe or beside a background job moves the branch under the other command. Run it on its own"
  switches=$((switches + 1))
  fresh_switch=1
  top=""
  [ -z "$dir" ] || [ "$sure" = 0 ] || top=$(repo_top "$dir")
  # Behind another word (! git switch x), && may not mean that it worked. follow_cd does the same.
  if [ -z "$top" ] || [ "$prefixed" -gt 0 ] || { [ -n "$switched_top" ] && [ "$top" != "$switched_top" ]; }; then switched_lost=1; fi
  switched_top=$top
  switched_branch=$target
  return 0
}

# Refuse ordinary file edits in primary/default checkouts. Non-repo scratch stays allowed.
protect_checkout() {
  local path=$1 parent top sure=1 # the path says where the file is, whatever folder this runs in
  case "$path" in /* | [A-Za-z]:* | \\*) ;; *) path="$cwd/$path" ;; esac
  parent=$(dirname "$path")
  while [ ! -d "$parent" ] && [ "$parent" != . ] && [ "$parent" != / ]; do
    top=$parent
    parent=$(dirname "$parent")
    # In Git Bash the folder above C: is C: again.
    [ "$parent" != "$top" ] || { parent=$parent/; break; }
  done
  top=$(repo_top "$parent")
  [ -n "$top" ] || return 0
  is_home_repo "$top" && return 0
  [ -f "$top/.git" ] || deny "file edits require a linked item worktree; leave the original checkout untouched"
  cost_gate # also for a worktree somebody made inside runs/
  require_burn_branch "$top" "file edit"
}

require_burn_branch() {
  local dir=$1 what=$2 br
  known_dir "$dir" "$what"
  is_home_repo "$dir" && return 0
  br=$(branch_in "$dir")
  case "$br" in burn/*) return 0 ;; esac
  # git -C "$W" commit: the hook sees the command before the shell expands $W, so the folder it
  # judged doesn't exist. Say so, rather than blame the branch.
  case "$dir" in *'$'*) deny "$what names its folder with a shell variable ($dir). The guard checks the command before variables expand, so it can't tell which branch that is. Write the path literally" ;; esac
  [ "$switches" -gt 0 ] && [ -z "$br" ] && deny "$what comes after a git switch or checkout that may not have worked, or whose branch the guard can't read. Join it on with &&: git switch burn/<name> && ..."
  deny "$what is only allowed on a burn/ branch, and $dir is on ${br:-a detached HEAD or no repository}. Create a burn/<date>-<item> branch first"
}

has_arg() { # case-sensitive: is $1 one of the remaining words?
  local want=$1 a
  shift
  for a in "$@"; do
    unquote "$a"
    [ "$REPLY" = "$want" ] && return 0
  done
  return 1
}

cost_gate() {
  local state
  # Once for a call: a page of redirects would start this for each, and it takes several programs.
  [ "$cost_ok" = 0 ] || return 0
  state=$(bash "$(dirname "$0")/usage.sh") || deny "usage check failed; save a handoff and stop"
  case "$state" in *"verdict=go"* | *"verdict=wrap"*) cost_ok=1; return 0 ;; esac
  deny "fresh usage below the stop line is required, and this run is past it or can't tell. Commit what is there with WIP: in the message, write the handoff and finish the run"
}

check_push() {
  local dir=$1 remote="" refs=0 a dst
  shift
  cost_gate
  local policy url github_repo
  . "$(dirname "$0")/lib.sh"
  policy=$(config_value push_branches never)
  case "$policy" in never) deny "push_branches is never; keep the branch and verified backup local" ;; private | all) ;; *) deny "invalid push policy" ;; esac
  for a in "$@"; do
    unquote "$a"
    a=$REPLY
    case "$a" in
      --force | --force-with-lease* | --force-if-includes | --mirror | --all | --tags | --prune | --follow-tags | --fo* | --m* | --al* | --ta* | --pru*)
        deny "git push $a is not allowed. Push one burn/ branch at a time, without force" ;;
      -o | --push-option* | --repo* | --receive-pack* | --exec*)
        deny "git push $a is not allowed in a burn run" ;;
      --*) continue ;;
      -*)
        # Short flags can be clustered: -uf is -u -f.
        case "${a#-}" in *f*) deny "git push $a includes -f, a force push" ;; esac
        continue
        ;;
    esac
    if [ -z "$remote" ]; then
      remote=$a
      [ "$remote" = origin ] || deny "pushes must name the configured origin remote"
      known_dir "$dir" "git push"
      url=$(git -C "$dir" remote get-url --push --all origin 2>/dev/null) || deny "origin push URL cannot be verified"
      [ -n "$url" ] || deny "origin has no effective push destination"
      case "$url" in *$'\n'*) deny "origin has multiple push destinations; configure one reviewed destination before an unattended run" ;; esac
      if [ "$policy" = private ]; then
        case "$url" in
          https://github.com/*) github_repo=${url#https://github.com/} ;;
          git@github.com:*) github_repo=${url#git@github.com:} ;;
          *) deny "private pushes require a verifiable GitHub origin" ;;
        esac
        github_repo=${github_repo%.git}
        [[ $github_repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || deny "invalid GitHub push destination"
        [ "$(gh repo view "$github_repo" --json isPrivate --jq .isPrivate 2>/dev/null)" = true ] ||
          deny "origin is public or its private visibility cannot be verified"
      fi
      continue
    fi
    refs=$((refs + 1))
    case "$a" in +*) deny "git push $a is a force push" ;; esac
    dst=$a
    case "$a" in *:*) dst=${a#*:} ;; esac
    # HEAD (or @) means the current branch.
    case "$dst" in HEAD | @) known_dir "$dir" "git push $a"; dst=$(branch_in "$dir") ;; esac
    case "$dst" in
      *..*) deny "git push $a names a branch with two dots in it, which isn't a branch name" ;;
      burn/proof-* | refs/heads/burn/proof-*) deny "burn/proof- branches are throwaway and never pushed. Discard it with work-item.sh discard" ;;
      burn/* | refs/heads/burn/*) ;;
      *) deny "git push may only push to burn/ branches, and $a is not one" ;;
    esac
  done
  [ "$refs" = 0 ] && deny "name the branch when pushing (git push -u origin burn/...), so nothing else can go up by accident"
  return 0
}

# A refspec (git fetch . burn/x:main) writes the branch it names, with no merge to check. Let one
# write only a burn/ branch, or origin's own copy of the same name.
check_refspecs() { # the words after git fetch or git pull
  local a remote="" skip=0 src dst odd=""
  for a in "$@"; do
    unquote "$a"
    a=$REPLY
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$a" in
      --refm*) deny "git --refmap changes which branches a fetch writes" ;;
      --std*) deny "git fetch --stdin takes refspecs the guard can't see. Name them in the command" ;;
      -o | --server-option | --upload-pack | --depth | --deepen | -j | --jobs) skip=1; continue ;;
      --*=* | -[aqvfpPtnkur46] | --quiet | --verbose | --force | --prune | --prune-tags | --tags | --no-tags | --all | --append | --atomic | --dry-run | --keep | --progress | --no-progress | --unshallow | --ff | --ff-only | --no-ff | --rebase | --no-rebase | --edit | --no-edit | --stat | --no-stat | --autostash | --no-autostash) continue ;;
      # Any other may take the next word as its value, and then that word isn't the remote.
      -*) odd=$a; continue ;;
    esac
    if [ -z "$remote" ]; then remote=$a; continue; fi
    case "$a" in *:*) ;; *) continue ;; esac
    src=${a%%:*}
    src=${src#+}
    dst=${a#*:}
    case "${dst#refs/heads/}" in "" | burn/*) continue ;; esac
    [ -z "$odd" ] || deny "with $odd in the command the guard can't tell which word is the remote. Write its value after an equals sign, or fetch $a without it"
    if [ "$remote" = origin ]; then
      [ "$dst" = "refs/remotes/origin/${src#refs/heads/}" ] && continue
      case "$src" in refs/tags/*) [ "$src" = "$dst" ] && continue ;; esac
    fi
    deny "the refspec $a writes $dst directly. Fetch only origin's own copy of a branch (git fetch origin), or into a burn/ branch"
  done
}

# kept = the words without redirections, which aren't arguments: git push origin burn/x 2>/dev/null
# pushes one branch, not two. An array, so a quoted string stays one word: git rebase -x "npm test"
# main.
drop_redirects() {
  local a skip=0
  local -a all
  kept=()
  all=("$@")
  set --
  for a in ${all[@]+"${all[@]}"}; do
    if [ "$skip" = 1 ]; then
      skip=0
    elif is_redirect "$a"; then
      case "$arrow$REPLY" in "<<") ;; "$arrow" | *"&") skip=1 ;; esac
    else
      kept[${#kept[@]}]=$a
    fi
  done
}

# Refuses git words with an escape the shell takes out before git sees them (--fo\rce, $'main', and
# a backtick in PowerShell). The rules here compare words as they are written.
plain_words() {
  local a escape='\\[A-Za-z0-9-]|\$"'
  [ "$tool" != PowerShell ] || escape='`'
  for a in "$@"; do
    read_quotes "$a"
    [[ $bare =~ $escape ]] && deny "an escape in $a hides what the word is. Write it plainly, with forward slashes in a path"
  done
  return 0
}

# Is one of these letters in a word of short options (-qB for B)? Case-sensitive.
short_has() { # word, letters
  local found=1
  shopt -u nocasematch
  case "$1" in --*) ;; -*[$2]*) found=0 ;; esac
  shopt -s nocasematch
  return "$found"
}

# checkout -B, switch -C and worktree add -B move a branch that exists, checked out or not. Only
# the plain spelling is read, with a burn/ branch after it: -Bmain, -qB main and --forc main are
# refused as they stand, whatever branch they name. $1 = the letter, then the words.
moves_branch() {
  local letter=$1 a value=0
  shift
  for a in "$@"; do
    unquote "$a"
    a=$REPLY
    if [ "$value" = 1 ]; then
      value=0
      case "$a" in burn/*) continue ;; esac
      deny "git $sub -$letter resets an existing branch; only burn/ branches may be reset, not $a"
    fi
    if [ "$a" = "-$letter" ] || [ "$a" = --force-create ]; then value=1; continue; fi
    case "$a" in
      --force-create=burn/*) continue ;;
      --force | -f) continue ;; # checkout and switch refuse these themselves
      --forc*) ;;
      *) short_has "$a" "$letter" || continue ;;
    esac
    deny "git $sub $a may reset an existing branch. Write it out: git $sub -$letter burn/<name>"
  done
}

# git rebase <upstream> <branch> switches to that branch and moves it, whatever branch the folder
# is on. $@ = the words after git rebase.
rebase_target() {
  local a names=0 last="" skip=0
  for a in "$@"; do
    unquote "$a"
    a=$REPLY
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    # Case matters: -S (sign) takes no separate value, -s (strategy) does.
    if [ "$a" = -s ] || [ "$a" = -x ] || [ "$a" = -X ]; then skip=1; continue; fi
    case "$a" in
      --exec | --onto | --strategy | --strategy-option | --empty) skip=1 ;;
      --update-r*) deny "git rebase --update-refs moves every branch along the way" ;;
      --root) names=$((names + 1)) ;;
      -?*) ;; # a dash by itself is the branch before this one
      *) names=$((names + 1)); last=$a ;;
    esac
  done
  [ "$names" -lt 2 ] && return 0
  case "$last" in burn/*) return 0 ;; esac
  deny "git rebase with two names switches to the second, $last, and moves it. Run it from the burn/ branch with one: git rebase <upstream>"
}

check_git() {
  # $1 = directory the command runs in, then the words after "git"
  # clash: --work-tree says where the files are, not which repository, and a -C after --git-dir
  # moves away from the one it named. Either way $dir isn't where the branch is.
  local dir=$1 sub="" a br ref sure=$sure gitdir=0 clash=0 settings=0
  shift
  while [ $# -gt 0 ]; do
    unquote "$1"
    a=$REPLY
    # An option's value can be missing (a truncated command), and shift 2 with one word left
    # shifts nothing, which would loop here for ever, so shift what is there.
    if [ "$a" = -C ]; then
      resolve_dir "${2:-.}" "$dir"
      dir=$REPLY
      [ "$full" = 1 ] && sure=1
      [ "$gitdir" = 0 ] || clash=1
      shift $(($# > 1 ? 2 : 1))
      continue
    fi
    if [ "$a" = -c ]; then
      # Without its quotes: git -c "remote.origin.pushurl=..." is the same setting.
      unquote "${2:-}"
      case "$REPLY" in
        remote.* | branch.* | url.* | include.* | includeif.* | *hookspath* | *credential* | *sshcommand* | *askpass* | *extraheader*)
          deny "git -c $REPLY changes hooks, credentials, where git pushes or which settings it loads" ;;
        alias.*) deny "git -c alias.* hides which git command runs" ;;
        *"$subst"*) deny "git -c with a command substitution hides which setting it changes" ;;
      esac
      settings=1
      shift $(($# > 1 ? 2 : 1))
      continue
    fi
    case "$a" in
      --no-verify) deny "--no-verify skips the repository's hooks; never skip them" ;;
      --config-env | --config-env=*) deny "git --config-env takes a setting from the environment, which hides its value" ;;
      # These take a value, and it can be the next word: read as the subcommand, the path in
      # git --git-dir <path> push let the push through unchecked. The repository or work tree
      # they name is the folder the branch rules judge.
      --git-dir | --work-tree)
        resolve_dir "${2:-.}" "$dir"
        dir=$REPLY
        case "$a" in --git-dir) gitdir=1; [ "$full" = 1 ] && sure=1 ;; *) clash=1 ;; esac
        shift $(($# > 1 ? 2 : 1))
        continue
        ;;
      --git-dir=* | --work-tree=*)
        resolve_path "${a#*=}" "$dir"
        dir=$REPLY
        case "$a" in --git-dir=*) gitdir=1; [ "$full" = 1 ] && sure=1 ;; *) clash=1 ;; esac
        shift
        continue
        ;;
      --namespace | --attr-source) shift $(($# > 1 ? 2 : 1)) ;;
      -*) shift ;;
      *) sub=$a; shift; break ;;
    esac
  done
  # me\rge, $'merge', {merge,...}, mer`ge and $(echo merge) are all merge to a shell. So is a
  # subcommand after a redirection (git 2>x push). Refuse any that isn't written as a plain word.
  case "$sub" in *[!A-Za-z0-9-]*) deny "the guard can't read the git command in $sub. Write it as a plain word straight after git and its options" ;; esac
  # A message or a format is often written $'...'. Nothing these are told moves a branch, and commit's
  # own rule refuses every option it doesn't know.
  case "$sub" in commit | log | show | diff | grep) ;; *) plain_words "$@" ;; esac
  [ "$clash" = 0 ] || sure=0
  drop_redirects "$@"
  set -- ${kept[@]+"${kept[@]}"}
  # args is the words without their quotes, for rules that refuse a flag wherever it stands. A rule
  # that lets a command through looks at whole words, since a message can say --abort too.
  local args=" "
  for a in "$@"; do
    unquote "$a"
    case "$REPLY" in --no-veri*) deny "--no-verify skips the repository's hooks; never skip them" ;; esac
    args="$args$REPLY "
  done
  # xargs adds words the guard never sees: git branch --merged | xargs git branch -d.
  if [ "$fed" = 1 ]; then
    case "$sub: $*" in
      add:* | blame:* | cat-file:* | check-ignore:* | diff:* | grep:* | log:* | ls-files:* | rev-parse:* | rm:* | show:* | status:* | "checkout: --") ;;
      *) deny "xargs hands git${sub:+ $sub} words the guard can't see. Name them in the command" ;;
    esac
  fi
  # A burn/proof-* branch (work-item.sh proof) is a throwaway: its edits break code on purpose
  # to show that a check catches it. Nothing from one goes anywhere else, and it is never
  # committed to, so no commit of it can be picked up by its hash either.
  case "$sub" in
    push | merge | pull | cherry-pick | rebase | revert | am | format-patch)
      case "$args" in *burn/proof-*) deny "burn/proof- branches are throwaway: nothing is pushed, merged, rebased or picked from one. Discard it with work-item.sh discard" ;; esac
      ;;
  esac

  # Another commit of the burn home's own repository, if it is one, could hold an INBOX.md with ticks
  # the user never made.
  case "$sub" in
    checkout | switch | merge | pull | rebase | cherry-pick | revert | reset | restore | stash | apply)
      is_home_repo "$dir" && deny "in the burn home's own repository a run only adds and commits; git $sub could bring in another INBOX.md. Leave it to the user" ;;
  esac

  case "$sub" in
    push) check_push "$dir" "$@" ;;
    am)
      case "$*" in --abort | --quit | --skip | --show-current-patch*) return 0 ;; esac
      deny "git am commits a patch without the staged checks. Apply it with git apply, review it, then commit"
      ;;
    commit | cherry-pick | revert | rebase)
      if [ "$sub" = rebase ]; then
        local exec_next=0
        for a in "$@"; do
          if [ "$exec_next" = 1 ]; then nested_command "$dir" "$a"; exec_next=0; continue; fi
          unquote "$a"
          # Case matters: -X is a merge strategy option.
          if [ "$REPLY" = -x ]; then exec_next=1; continue; fi
          case "$REPLY" in
            --ex*=*) nested_command "$dir" "${a#*=}" ;;
            --ex*) exec_next=1 ;;
            *) short_has "$REPLY" x && deny "git rebase $a runs a command the guard can't pick out. Write it as -x '<command>'" ;;
          esac
        done
        rebase_target "$@"
      fi
      if [ "$sub" = commit ]; then
        local value=0
        for a in "$@"; do
          if [ "$value" = 1 ]; then value=0; continue; fi
          case "$a" in
            -m | --message | -F | --file | -C | --reuse-message) value=1 ;;
            --message=* | --file=* | --allow-empty | --allow-empty-message | --amend | --no-edit | -s | --signoff | -v | --verbose | -q | --quiet | --dry-run) ;;
            # -n among them: it skips the repository's hooks.
            *) deny "commit only the staged index with -m or -F; automatic staging, path arguments and unknown flags bypass the staged scan" ;;
          esac
        done
      fi
      case "$*" in
        --abort | --quit) return 0 ;;
        # The rest of a rebase or a list is committed on what is checked out by now. During a rebase
        # that is no branch at all.
        --skip)
          known_dir "$dir" "git $sub"
          [ "$sub" != rebase ] || [ "$switches" -gt 0 ] || [ -n "$(current_branch "$dir")" ] || return 0
          ;;
      esac
      require_burn_branch "$dir" "git $sub"
      case "$(branch_in "$dir")" in
        burn/proof-*) deny "a proof branch is never committed to: change the files, run the checks, then discard it with work-item.sh discard" ;;
      esac
      if [ "$sub" = commit ]; then
        is_home_repo "$dir" || check_staged_paths "$dir"
        bash "$(dirname "$0")/leak-check.sh" "$dir" >/dev/null 2>&1 ||
          deny "staged leak check found a possible secret or could not run; run leak-check.sh for locations only"
      fi
      ;;
    fetch) check_refspecs "$@" ;;
    pull | merge)
      case "$*" in --abort | --quit) return 0 ;; esac
      [ "$sub" = merge ] || check_refspecs "$@"
      known_dir "$dir" "git $sub"
      br=$(branch_in "$dir")
      case "$br" in burn/*) return 0 ;; esac
      # What it names is looked up here, before the call runs, so nothing beside it may change that.
      [ "$commands" -le 1 ] || deny "git $sub onto a branch that isn't a burn/ one has to be the only command in the call (cd aside), so nothing beside it can change what it brings in. Run it by itself"
      # Only options that leave what comes in as it is. With -s ours git makes a commit of its own,
      # --ff-only or not, -X subtree puts files elsewhere, pull --append adds what was fetched before,
      # and a lone dash is the branch before this one.
      local odd="could change what lands on ${br:-this branch}. Leave it out"
      [ "$settings" = 0 ] || deny "git -c $odd"
      # Everything named that isn't an option or an option's value. For pull, the first is the
      # remote.
      local refs="" written="" named up want repo skip=0 remote_seen=0 only=""
      for a in "$@"; do
        unquote "$a"
        a=$REPLY
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        # git always gives these a separate value. Case matters: pull's -f takes none.
        if [ "$a" = -m ] || [ "$a" = -F ]; then skip=1; continue; fi
        case "$a" in
          --message | --file | --cleanup) skip=1; continue ;;
          --ff-only) only=${only:-1}; continue ;;
          --ff | --no-ff) only=0; continue ;;
          -m?* | --message=* | --file=* | --cleanup=* | -q | --quiet | -v | --verbose | -n | --stat | --no-stat | --progress | --no-progress | -e | --edit | --no-edit | --log | --log=* | --no-log | --signoff | --commit | --no-rebase | --autostash | --no-autostash | -p | --prune | -t | --tags | --no-tags | --recurse-submodules | --no-recurse-submodules) continue ;;
          -*) deny "git $sub $a $odd" ;;
        esac
        if [ "$sub" = pull ] && [ "$remote_seen" = 0 ]; then
          remote_seen=1
          [ "$a" = origin ] || deny "git pull from $a: a branch that isn't a burn/ one only follows its own upstream on origin"
          continue
        fi
        written="$written $a"
        a=${a#refs/remotes/}
        refs="$refs ${a#origin/}"
      done
      # With no ref, or only the branch's own upstream, and --ff-only, the branch can only move
      # to where origin already has it. A --no-ff in the same command would win.
      if [ "$only" = 1 ]; then
        case "$refs" in
          " $br")
            # A branch or a tag can be called origin/main as well, and git would take that one.
            [ "$sub" = pull ] || [ "$(commit_of "$dir" "${written# }")" = "$(commit_of "$dir" "refs/remotes/origin/$br")" ] ||
              deny "${written# } isn't origin's copy of $br: something else goes by that name here. Use git merge --ff-only refs/remotes/origin/$br"
            return 0
            ;;
          "" | " @{u}" | " @{upstream}")
            # git branch -u, push -u and fetch --set-upstream can point it at any branch, also at one with
            # no copy here for @{upstream} to name. With none set, git stops by itself.
            up="$(git -C "$dir" config --get-all "branch.$br.remote" 2>/dev/null) $(git -C "$dir" config --get-all "branch.$br.merge" 2>/dev/null)"
            [ "$up" = " " ] || [ "$up" = "origin refs/heads/$br" ] ||
              deny "the upstream of $br is $up, not origin's $br, so this could bring in commits the user hasn't approved"
            return 0
            ;;
        esac
      fi
      [ -n "$refs" ] || deny "git $sub on ${br:-this branch} without --ff-only can create commits that aren't on a burn/ branch"
      repo=$(repo_name "$dir")
      for named in $written; do
        ref=${named#refs/remotes/}
        ref=${ref#origin/}
        case "$ref" in
          burn/*)
            # Approved is one commit, for the default branch. want is the one git would merge.
            [ "$sub" = merge ] || deny "a pull merges whatever the remote holds by then, which may not be what the user approved. Merge the local branch: git merge --no-ff $ref"
            [[ -n $br && $br == "$(default_branch "$dir")" ]] || deny "the user approves a merge into the default branch, and $dir is on ${br:-no branch}"
            want=$(commit_of "$dir" "$named")
            [ -n "$want" ] && { merge_approved "$ref" "$repo" "$want" "$dir" || page_merge_approved "$ref" "$repo" "$want"; } ||
              deny "merging $named into $br needs the user's approval of the commit it is at now (${want:0:7}): Merge ticked in INBOX.md on a card with that commit as its tip:, or an Approve of it on the inbox page, read in the last 15 minutes. There isn't one"
            ! holds_another "$dir" "$want" "$ref" "refs/heads/$br" ||
              deny "$named holds the commits of $REPLY as well, and $br doesn't have those yet. Merge $REPLY first if the user approved it. If not, leave both and say on the card which one it waits for"
            ;;
          *) deny "the only merges allowed onto a non-burn branch are burn/ branches the user approved, and fast-forwards from the branch's own upstream" ;;
        esac
      done
      return 0
      ;;
    reset)
      case "$args" in *" --h"*) deny "git reset --hard throws away work. Use a new branch or git stash instead" ;; esac
      require_burn_branch "$dir" "git reset"
      ;;
    clean)
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in
          --f*) deny "git clean --force deletes untracked files, which may be the user's work" ;;
          --*) ;;
          -*f*) deny "git clean -f deletes untracked files, which may be the user's work" ;;
        esac
      done
      ;;
    checkout | switch)
      cost_gate
      for a in "$@"; do
        unquote "$a"
        a=$REPLY
        case "$a" in
          --force-c* | -[bc]*) ;; # a new branch, below
          --f* | --di*) deny "git $sub $a discards uncommitted work" ;;
          . | :/ | "*") deny "git $sub $a discards every uncommitted change in the tree" ;;
          *) short_has "$a" f && deny "git $sub $a discards uncommitted work" ;;
        esac
      done
      if [ "$sub" = switch ]; then moves_branch C "$@"; else moves_branch B "$@"; fi
      note_switch "$dir" "$sub" "$@"
      ;;
    restore)
      if has_arg --staged "$@" || has_arg -S "$@"; then
        has_arg --worktree "$@" || has_arg -W "$@" || return 0
      fi
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in . | :/ | "*") deny "git restore $REPLY discards every uncommitted change in the tree" ;; esac
      done
      ;;
    stash)
      unquote "${1:-}"
      case "$REPLY" in
        drop | clear) deny "git stash drop/clear deletes stashed work" ;;
        branch) lose_branch ;;
      esac
      # Stashes are shared by every worktree of a repo, so one made in a proof worktree could
      # be popped onto the item's real branch.
      known_dir "$dir" "git stash"
      case "$(branch_in "$dir")" in
        burn/proof-*) deny "nothing is stashed in a proof worktree: its edits are thrown away with work-item.sh discard" ;;
      esac
      ;;
    branch)
      local destructive=0 rename=0 names=0
      for a in "$@"; do
        unquote "$a"
        # Clustered (-qf) and shortened (--forc) too.
        case "$REPLY" in --d* | --mo* | --cop* | --forc*) destructive=1 ;; esac
        case "$REPLY" in --mo*) rename=1 ;; -*) ;; *) names=$((names + 1)) ;; esac
        short_has "$REPLY" mM && rename=1
        short_has "$REPLY" dDmMcCf && destructive=1
      done
      # On main, git branch -m burn/x would leave the name main free for a branch at any commit.
      [ "$rename" = 0 ] || [ "$names" -ge 2 ] || deny "git branch -m with one name renames the branch it is on. Name both: git branch -m burn/<old> burn/<new>"
      if [ "$destructive" = 1 ]; then
        for a in "$@"; do
          unquote "$a"
          case "$REPLY" in -* | burn/*) ;; *) deny "git branch with delete, move or force only applies to burn/ branches, not $REPLY" ;; esac
        done
      fi
      ;;
    tag)
      case "$args" in *" -d "* | *" --delete "* | *" -f "* | *" --force "*) deny "deleting or moving tags is not part of a burn run" ;; esac
      ;;
    update-ref | filter-branch | filter-repo | replace | gc | prune)
      deny "git $sub rewrites or prunes history" ;;
    fast-import | receive-pack) deny "git $sub writes branches without any of the checks here" ;;
    symbolic-ref)
      # With one name it reads; with two it points the first at the second.
      local names=0
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in -d | --d*) names=2 ;; -*) ;; *) names=$((names + 1)) ;; esac
      done
      [ "$names" -le 1 ] || deny "git symbolic-ref with a target or --delete changes what a branch name means; with one name it only reads"
      ;;
    reflog)
      case "$args" in *" expire "* | *" delete "*) deny "git reflog expire/delete removes recovery points" ;; esac ;;
    config)
      # Newer git: "git config get <key>" and "git config list". Older: one bare key reads it.
      unquote "${1:-}"
      case "$REPLY" in get | list) return 0 ;; esac
      local words=0
      # edit opens the file in whatever GIT_EDITOR names. By itself it would pass for a key.
      [ "$REPLY" != edit ] || words=99
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in
          --get | --get-* | -l | --list) return 0 ;;
          --global | --local | --system | --worktree | --show-origin | --show-scope | --includes | --null | -z | --type=* | --bool | --int | --path) ;;
          -*) words=99 ;;
          *) words=$((words + 1)) ;;
        esac
      done
      [ "$words" = 1 ] && return 0
      deny "git config changes are out of scope for a burn run; reading a key (git config <key>, --get, --list) is fine"
      ;;
    remote)
      while [[ ${1:-} == -* ]]; do shift; done
      unquote "${1:-}"
      case "$REPLY" in add | remove | rm | rename | set-url | set-branches | set-head) deny "git remote $REPLY changes where the repository pushes, or which branch is its default" ;; esac
      case "$args" in *" -- "*) deny "git remote update passes the words after -- on to git fetch, where the guard doesn't see them. Leave the -- out" ;; esac
      ;;
    worktree)
      case "$args" in *" add "*) cost_gate ;; esac
      # add runs git branch with the word after -b, and with those after --, as they are:
      # git worktree add -b -f ../w main is git branch -f main.
      local last=""
      for a in "$@"; do
        unquote "$a"
        case "$last $REPLY" in -*b\ -* | *" --") deny "git worktree add passes the word after -b, and those after --, on to git branch as they are. Name the branch straight after -b, and leave the -- out" ;; esac
        last=$REPLY
      done
      # Removing a worktree is allowed; --force also throws away its uncommitted work.
      moves_branch B "$@"
      unquote "${1:-}"
      if [ "$REPLY" = remove ]; then
        case "$args" in *" --f"* | *" -f"*) deny "git worktree remove --force throws away the uncommitted work in a worktree. Commit or stash it first" ;; esac
      fi
      ;;
    credential | credential-*) deny "git credential reads stored credentials" ;;
    send-pack | http-push) deny "git $sub pushes without the push checks; use git push -u origin burn/..." ;;
    send-email | imap-send) deny "git $sub sends the work out by mail" ;;
    daemon | instaweb) deny "git $sub serves the repository on the network" ;;
    # Commands git starts for itself are shell text of their own.
    submodule)
      while [[ ${1:-} == -* ]]; do shift; done
      unquote "${1:-}"
      case "$REPLY$args" in
        update*" --m"* | update*" --reb"* | update*" -m "* | update*" -r "*) deny "git submodule update with --merge or --rebase moves the branch each submodule is on. Leave that out" ;;
      esac
      if [ "$REPLY" = foreach ]; then
        sure=0 # in each submodule's folder
        shift
        while [[ ${1:-} == -* ]]; do shift; done
        nested_command "$dir" "$@"
      fi
      ;;
    bisect)
      lose_branch # each step checks out another commit, and reset can name a branch
      unquote "${1:-}"
      [ "$REPLY" = run ] && { shift; nested_command "$dir" "$@"; }
      ;;
    lfs)
      case "$args" in *" migrate "*) deny "git lfs migrate rewrites branches, or commits on the one it is on. Write it up for the user" ;; esac ;;
    merge-file | interpret-trailers | archive | bundle)
      case "$args" in *inbox.md*) deny "git $sub writes the file it is given, and INBOX.md holds the user's answers. Read it with Read or Grep, and change it with Edit" ;; esac ;;
    clone | init)
      # These write settings or hooks into the new repository, which every later command there goes by.
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in -c* | --c* | --te*) deny "git $sub $REPLY puts settings or hooks in the new repository. Leave it out" ;; esac
      done
      ;;
    # Commands that move no branch and run nothing of their own.
    "" | add | annotate | apply | blame | cat-file | check-attr | check-ignore | check-mailmap | check-ref-format | cherry | commit-tree | count-objects | describe | diff | diff-files | diff-index | diff-tree | fetch | for-each-ref | format-patch | fsck | grep | hash-object | help | log | ls-files | ls-remote | ls-tree | merge-base | merge-tree | mv | name-rev | notes | patch-id | range-diff | request-pull | rerere | rev-list | rev-parse | rm | shortlog | show | show-branch | show-ref | sparse-checkout | status | stripspace | update-index | var | verify-commit | verify-tag | version | whatchanged | write-tree) ;;
    # Any other may be an alias, which runs anything (alias.ship = push origin HEAD:main), one that
    # runs a program of its own (git difftool -x), or newer than this list: git history and git
    # replay move every branch in their way.
    *) deny "the guard has no rule for git $sub, which may be an alias or move a branch. Use an ordinary git command, or write it up for the user" ;;
  esac
  return 0
}

# A command git starts for itself (submodule foreach, rebase --exec, bisect run) is checked as
# shell text, since git hands it to sh. $1 = the folder, then its words. One word is a whole script.
nested_command() {
  local dir=$1 text
  shift
  text="$*"
  if [ $# = 1 ]; then read_quotes "$1"; text=$passed; fi
  [ -z "$text" ] || check_script sh "$dir" "$text" 1
}

# Protected files can change by routes the guard doesn't parse (sed -i, cp, tee, a script), so a
# commit that would include one is refused however it was edited: CI runs a pushed workflow with
# the repository's secrets. Renames count as a delete and an add, so moving one away is seen too.
check_staged_paths() {
  local f
  while IFS= read -r -d '' f; do
    # By name, since a page of files would start a process for each, except for a link, which may lead to one.
    if [ -L "$1/$f" ]; then set -- "$1" ""; else set -- "$1" named; fi
    protected_path "$1/$f" "$2" &&
      deny "the commit would include $f, which is agent, CI or git configuration. Unstage it (git restore --staged) and write the change up for the user"
  done < <(git -C "$1" diff --cached --name-only --no-renames -z 2>/dev/null)
  return 0
}

check_gh() {
  unquote "${1:-}"
  local sub=$REPLY act args=" $* "
  unquote "${2:-}"
  act=$REPLY
  case "$sub" in
    pr) case "$act" in
      checkout | co)
        case "$args" in *" --detach "*) lose_branch ;; *) deny "gh pr checkout can move a branch that is already here to the pull request's commit. Add --detach, or fetch it into a branch of the run's own: git fetch origin pull/<number>/head:burn/<name>" ;; esac ;;
      create | merge | close | comment | review | edit | ready | reopen | lock | unlock | update-branch) deny "gh pr $act acts on GitHub in the user's name; list it as a job for them instead" ;; esac ;;
    issue) case "$act" in create | close | comment | edit | delete | reopen | transfer | lock | unlock | pin | unpin | develop) deny "gh issue $act acts on GitHub in the user's name" ;; esac ;;
    release) case "$act" in create | upload | delete | delete-asset | edit) deny "gh release $act publishes" ;; esac ;;
    repo) case "$act" in create | delete | edit | fork | rename | archive | unarchive | sync | set-default | deploy-key) deny "gh repo $act changes a repository on GitHub" ;; esac ;;
    secret | variable | auth | ssh-key | gpg-key | codespace | extension | cache | ruleset | attestation)
      deny "gh $sub is out of scope for a burn run" ;;
    workflow) case "$act" in run | enable | disable) deny "gh workflow $act starts or changes CI" ;; esac ;;
    run) case "$act" in rerun | cancel | delete) deny "gh run $act changes CI runs" ;; esac ;;
    gist | label | project) case "$act" in list | view | "") ;; *) deny "gh $sub $act writes to GitHub" ;; esac ;;
    alias) case "$act" in set | import | delete) deny "gh alias $act changes what a gh command name runs" ;; esac ;;
    config) case "$act" in set) deny "gh config set changes gh's own settings" ;; esac ;;
    api)
      # Every method given must be GET, and fields or an input body need an explicit GET, since
      # gh sends them as a POST otherwise. A value follows its option as the next word, after
      # "=", or attached (-XPOST, -ftitle=x): matching only " -f " let the other forms through.
      local a nxt="" get=0 body=0
      shift
      for a in "$@"; do
        unquote "$a"
        a=$REPLY
        if [ "$nxt" = method ]; then
          [[ $a == GET ]] || deny "gh api -X $a writes to GitHub; only GET is allowed"
          get=1
          nxt=""
          continue
        fi
        if [ "$nxt" = value ]; then nxt=""; continue; fi
        case "$a" in
          -X | --method) nxt=method ;;
          --method=* | -X?*)
            a=${a#--method=}
            a=${a#-X}
            [[ $a == GET ]] || deny "gh api with method $a writes to GitHub; only GET is allowed"
            get=1
            ;;
          -f | -F | --field | --raw-field | --input) body=1; nxt=value ;;
          -f?* | -F?* | --field=* | --raw-field=* | --input=*) body=1 ;;
        esac
      done
      [ "$nxt" = method ] && deny "gh api -X without a method can't be checked"
      [ "$body" = 1 ] && [ "$get" = 0 ] && deny "gh api with fields or an input body sends a POST to GitHub; only GET is allowed"
      ;;
  esac
  return 0
}

# A recursive delete is refused in a run, except inside the run's own runs/ and worktrees/
# folders, which the run makes and clears itself. $1 = the command, $2 = the folder it runs in,
# then its words. find's -delete and -exec rm -r are refused too.
check_delete() {
  local w=$1 dir=$2 a t rec=0 targets=0 outside=0 exec_next=0 in_exec=0 exec_rm=0 execw="" sure=$sure
  shift 2
  if [ "$w" = find ]; then
    for a in "$@"; do
      unquote "$a"
      t=$REPLY
      [ "$t" = -delete ] && deny "find -delete removes files and whole folder trees in one step. A burn run doesn't delete recursively: write it up for the user"
      if [ "$exec_next" = 1 ]; then
        exec_next=0
        execw=$a
        case "$t" in rm | rimraf | rmdir) exec_rm=1 ;; esac
        continue
      fi
      case "$t" in
        -exec | -execdir | -ok | -okdir)
          exec_next=1 in_exec=1 exec_rm=0
          case "$t" in *dir) sure=0 ;; esac # in each file's own folder
          ;;
        ';' | '\;' | '+')
          # The command find runs for each file is checked like any other command.
          [ -z "$execw" ] || check_script sh "$dir" "$execw" 1
          execw=""
          in_exec=0
          exec_rm=0
          ;;
        *)
          [ "$in_exec" = 1 ] && execw="$execw $a"
          [ "$in_exec" = 1 ] && [ "$exec_rm" = 1 ] || continue
          case "$t" in
            rimraf) deny "find -exec rimraf deletes folder trees. A burn run doesn't do that: write it up for the user" ;;
            --recursive) deny "find -exec rm --recursive deletes folder trees. A burn run doesn't do that: write it up for the user" ;;
            --*) ;;
            -*[rR]*) deny "find -exec rm with -r deletes folder trees. A burn run doesn't do that: write it up for the user" ;;
          esac
          ;;
      esac
    done
    [ -z "$execw" ] || check_script sh "$dir" "$execw" 1
    return 0
  fi
  case "$w" in rimraf) deny "rimraf deletes folder trees. A burn run doesn't do that: write it up for the user" ;; esac
  for a in "$@"; do
    unquote "$a"
    t=$REPLY
    case "$t" in
      --recursive | /s) rec=1; continue ;;
      --*) continue ;;
      /[a-zA-Z]) continue ;;
      -*)
        # Short flags, possibly clustered (rm -rf). PowerShell's -Force has an r in it, so there
        # only -Recurse and its prefixes count.
        if [ "$tool" = PowerShell ]; then
          case "$t" in -r | -re | -rec | -recu | -recur | -recurs | -recurse) rec=1 ;; esac
        else
          case "$t" in *[rR]*) rec=1 ;; esac
        fi
        continue
        ;;
    esac
    targets=$((targets + 1))
    resolve_path "$t" "$dir"
    norm "$REPLY"
    case "$REPLY" in
      */../* | */..) outside=1 ;;
      "$home_n"/runs/* | "$home_n"/worktrees/*) ;;
      *) outside=1 ;;
    esac
  done
  [ "$rec" = 1 ] || return 0
  [ "$targets" -gt 0 ] && [ "$outside" = 0 ] && return 0
  deny "$w deletes a folder tree. A burn run only deletes inside its own runs/ and worktrees/ folders; write it up for the user, or remove a worktree with git worktree remove"
}

# Reads the quotes in some words as the shell does. $1 = the words, $2 = the quote left open before
# them, if any. REPLY = the one open after them. bare = the text outside quotes, with a " for each
# quoted part. passed = what the shell passes on: hi "say \"x\"" is hi say "x".
read_quotes() {
  local s=$1 q=${2:-} p c piece plain got
  bare="" passed=""
  while [ -n "$s" ]; do
    next_piece
    plain="" got=""
    while :; do
      case "$q" in "'") p=${piece%%\'*} ;; *) p=${piece%%[\"\'\\\`]*} ;; esac
      [ -n "$q" ] || plain=$plain$p
      got=$got$p
      piece=${piece:${#p}}
      [ -n "$piece" ] || break
      c=${piece:0:1}
      piece=${piece:1}
      case "$q$c" in
        \" | \') q=$c; plain="$plain\"" ;;
        \"\" | \'\')
          # PowerShell writes a quote inside its own kind twice.
          if [ "$tool" = PowerShell ] && [ "${piece:0:1}" = "$q" ]; then got=$got$c; piece=${piece:1}; else q=""; fi
          ;;
        \"\') got=$got$c ;;
        *) # an escape, and what it escapes
          p=${piece:0:1}
          piece=${piece:1}
          [ -n "$q" ] || plain=$plain$c$p
          case "$tool:$q$c$p" in
            PowerShell:*\`[nr]) p=$'\n' ;;
            PowerShell:*\`[tvf0]) p=" " ;;
            PowerShell:*\\?) p=$c$p ;; # no escape there
            PowerShell:* | *:\"\\[\"\\\$\`]) ;;
            *:\"*) p=$c$p ;; # nor in front of any other character inside "..."
          esac
          got=$got$p
          ;;
      esac
    done
    bare=$bare$plain
    passed=$passed$got
  done
  REPLY=$q
}

# words = the words of one simple command, with each quoted string whole. The split was on
# spaces, so "Burn Bot" or "C:/Users/Jane Doe/app" came out as two words, and every rule that
# walks the words lost its place: in GIT_COMMITTER_NAME="Burn Bot" git commit, Bot" was read as
# the command, and the commit went unchecked. Fails when a quote is never closed.
join_quoted() {
  local IFS=' ' a q="" n=0
  local -a all part
  words=()
  part=()
  # Out of $@ first, here and elsewhere: bash 3.2 copies all of it for each function called meanwhile.
  all=("$@")
  set --
  for a in ${all[@]+"${all[@]}"}; do
    part[n]=$a
    n=$((n + 1))
    # A word with none of these in it leaves the quotes as they are.
    case "$a" in *[\"\'\\\`]*) read_quotes "$a" "$q"; q=$REPLY ;; esac
    [ -z "$q" ] || continue
    words[${#words[@]}]="${part[*]}"
    part=()
    n=0
  done
  [ -z "$q" ]
}

# REPLY = the command a word runs, without its folder or .exe (or .cmd, .bat). Outside PowerShell a
# backslash in a bare name is an escape, not a folder separator: g\it runs git. In PowerShell a
# backtick is one.
command_name() {
  case "$tool:$1" in *:\$[\"\']*) deny "a command named by \$'...' can't be read. Write its name plainly" ;; esac
  unquote "$1"
  local w=$REPLY
  case "$tool:$w" in PowerShell:*) swap_chars "$w" \` ""; w=$REPLY ;; *:*/* | *:*:*) ;; *) swap_chars "$w" \\ ""; w=$REPLY ;; esac
  w=${w##*/}
  w=${w##*\\}
  w=${w%.[Ee][Xx][Ee]}
  w=${w%.[Cc][Mm][Dd]}
  REPLY=${w%.[Bb][Aa][Tt]}
}

# PowerShell takes any unambiguous prefix of a parameter's name (-Meth for -Method) and a value
# after a colon in the same word (-Method:Delete). Sets out, the caller's, to 1 for a body, an
# input file, a form or a method other than GET. $1 = 1 when -b counts as -Body, -f as -Form and -i as
# -InFile: for curl and wget under PowerShell those are curl's own options too, for a cookie, failing on
# an error and showing the headers. PowerShell joins a list of methods into one, and Get,Delete is
# DELETE: split_commands leaves the comma on the method, which then isn't GET.
ps_web() {
  local single=$1 a name val method=0
  shift
  for a in "$@"; do
    unquote "$a"
    a=$REPLY
    if [ "$method" = 1 ]; then
      [[ $a == GET ]] || out=1
      method=0
      continue
    fi
    case "$a" in -?*) ;; *) continue ;; esac
    name=${a%%:*}
    val=""
    case "$a" in *:*) val=${a#*:} ;; esac
    case "$name" in
      -me* | -cu* | -cm) if [ -n "$val" ]; then [[ $val == GET ]] || out=1; else method=1; fi ;;
      -bo* | -infi* | -fo | -for*) out=1 ;;
      -b | -f | -i | -in | -inf) [ "$single" = 1 ] && out=1 ;;
    esac
  done
  [ "$method" = 1 ] && out=1
  return 0
}

# REPLY = how many words come before the command itself: assignments (FOO=1) and commands that
# start another one (env, timeout, xargs, npx ...). fed is 1 when one of them is xargs.
skip_prefix() {
  local n=$#
  fed=0
  while [ $# -gt 0 ]; do
    unquote "$1"
    case "$REPLY" in
      *=*) shift ;;
      env)
        shift
        while [ $# -gt 0 ]; do
          case "$1" in
            -C* | --chdir* | -S* | --split-string*) deny "env $1 moves the command to another folder or builds it from a string, which the guard can't follow" ;;
            -u | --unset) shift $(($# > 1 ? 2 : 1)) ;;
            --) shift; break ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        [ $# -gt 0 ] || deny "env with no command prints every variable, tokens included"
        ;;
      xargs)
        fed=1
        shift
        # Case matters: -E, -I and -L take the next word, while -e, -i and -l take theirs attached.
        shopt -u nocasematch
        while [ $# -gt 0 ]; do
          case "$1" in
            -a | -d | -E | -I | -L | -n | -P | -s | --arg-file | --delimiter | --eof | --max-args | --max-chars | --max-lines | --max-procs | --replace) shift $(($# > 1 ? 2 : 1)) ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        shopt -s nocasematch
        ;;
      command | builtin | exec | time | nohup)
        shift
        while [ $# -gt 0 ]; do
          case "$1" in -a) shift $(($# > 1 ? 2 : 1)) ;; -*) shift ;; *) break ;; esac
        done
        ;;
      then | do | else | if | while | until | ! | return | coproc) shift ;;
      throw | exit | .) [ "$tool" = PowerShell ] || break; shift ;;
      # PowerShell takes one word after these for a label, and what follows that for a command.
      break | continue) [ "$tool" = PowerShell ] || break; shift $(($# > 1 ? 2 : 1)) ;;
      wsl | wsl.exe)
        shift
        while [ $# -gt 0 ]; do
          case "$1" in
            --cd*) deny "wsl --cd runs the command in a folder the guard doesn't follow; cd there first" ;;
            -d | --distribution | -u | --user | --shell-type) shift $(($# > 1 ? 2 : 1)) ;;
            -e | --exec | --) shift; break ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        ;;
      # Runners that start another command: look at the command they start.
      # Options with a value shift two words, or one if the value is missing (check_git).
      npx | bunx | pnpx | uvx | stdbuf | caffeinate | systemd-inhibit)
        shift
        while [ $# -gt 0 ]; do
          case "$1" in
            -p | --package | --from | --with) shift $(($# > 1 ? 2 : 1)) ;;
            --) shift; break ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        ;;
      timeout | nice | ionice)
        shift
        while [ $# -gt 0 ]; do
          case "$1" in
            -k | -s | -n | -c | --kill-after | --signal | --adjustment) shift $(($# > 1 ? 2 : 1)) ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        [ "$REPLY" = timeout ] && [ $# -gt 0 ] && shift
        ;;
      npm | pnpm | yarn | bun)
        unquote "${2:-}"
        case "$REPLY" in
          exec | x | dlx)
            shift 2
            while [ $# -gt 0 ]; do
              case "$1" in
                -p | --package) shift $(($# > 1 ? 2 : 1)) ;;
                --) shift; break ;;
                -*) shift ;;
                *) break ;;
              esac
            done
            ;;
          *) break ;;
        esac
        ;;
      *) break ;;
    esac
  done
  REPLY=$((n - $#))
}

ssh_flags_ok() {
  # $1 = a flag cluster such as -qT. Only flags that add nothing beyond the session itself. Case
  # matters (-a/-A, -x/-X, -t/-T), so this compares with [ = ], which nocasematch doesn't touch.
  local f=${1#-} c i
  [ -n "$f" ] || return 1
  for ((i = 0; i < ${#f}; i++)); do
    c=${f:i:1}
    [ "$c" = T ] || [ "$c" = q ] || [ "$c" = n ] || [ "$c" = x ] || [ "$c" = a ] || return 1
  done
}

ssh_option_ok() {
  # $1 = the value of one -o. Option names are case-insensitive in ssh, as they are here.
  [[ $1 =~ ^(batchmode=yes|stricthostkeychecking=yes|connecttimeout=[0-9]+|loglevel=(quiet|error))$ ]]
}

ssh_allowed() {
  # ssh to a host the user listed in guard-allow-ssh.txt (one name per line, exactly as typed
  # after ssh; the run can't edit the file). With no file, or any other host, ssh is refused
  # as before. Forwarding, jump hosts, other keys and config files, agent or X11 forwarding,
  # background and shared sessions are refused: only -T -q -n -x -a and four -o settings pass.
  # ssh reads options after the host too, up to the first word of the remote command, so they
  # are checked there as well. What the remote command does is the user's accepted risk; the
  # rest of the guard still reads its text (secret paths, guard-deny.txt).
  local host="" a line
  while [ $# -gt 0 ]; do
    unquote "$1"
    a=$REPLY
    case "$a" in
      --)
        shift
        if [ -z "$host" ] && [ $# -gt 0 ]; then unquote "$1"; host=$REPLY; fi
        break
        ;;
      -o)
        unquote "${2-}"
        ssh_option_ok "$REPLY" || { REPLY="ssh -o ${2-} isn't allowed in a burn run; only BatchMode=yes, StrictHostKeyChecking=yes, ConnectTimeout and LogLevel quiet or error"; return 1; }
        shift $(($# > 1 ? 2 : 1))
        ;;
      -o*)
        ssh_option_ok "${a#-o}" || { REPLY="ssh $a isn't allowed in a burn run; only BatchMode=yes, StrictHostKeyChecking=yes, ConnectTimeout and LogLevel quiet or error"; return 1; }
        shift
        ;;
      -*)
        ssh_flags_ok "$a" || { REPLY="ssh $a isn't allowed in a burn run: no forwarding, jump hosts, other keys or config files; only -T -q -n -x -a and -o"; return 1; }
        shift
        ;;
      *)
        [ -z "$host" ] || break
        host=$a
        shift
        ;;
    esac
  done
  REPLY="ssh reaches another machine; a burn run stays on this one unless the host is listed in guard-allow-ssh.txt"
  [ -n "$host" ] && [ -f "$home/guard-allow-ssh.txt" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    [ -n "$line" ] && [ "$line" = "$host" ] && return 0
  done <"$home/guard-allow-ssh.txt"
  return 1
}

# REPLY = a path with each .. folded into the folder in front of it.
fold() {
  local IFS=/ part
  local -a kept_parts
  kept_parts=()
  for part in $1; do
    case "$part" in
      ..) [ ${#kept_parts[@]} -le 1 ] || unset "kept_parts[${#kept_parts[@]}-1]" ;;
      *) kept_parts[${#kept_parts[@]}]=$part ;;
    esac
  done
  REPLY="${kept_parts[*]}"
}

# Does one of these words name a file of the burn home's own: as a path that leads there, or inside a
# program's text (python3 -c "open('<burn home>/config.md', 'a')")?
names_own() { # the file, directory, words
  local f=$1 dir=$2 a p h=$home_n
  shift 2
  [[ $h =~ ^([a-z]):/(.*)$ ]] && h="/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}"
  for a in "$@"; do
    [[ $a == *"$f"* ]] || continue
    unquote "$a"
    a=$REPLY
    resolve_path "$a" "$dir"
    plain_spelling "$REPLY"
    p=$REPLY
    swap_chars "$a" \\ /
    squeeze "$REPLY"
    a=$REPLY
    REPLY=$p
    case "$REPLY|$a" in
      "$home_n/$f|"* | *"$home/$f"* | *"$home_n/$f"* | *"$h/$f"* | */.burn-my-usage/"$f"* | *burn_my_usage_home/"$f"* | *burn_my_usage_home\}/"$f"*) return 0 ;;
      */../*"$f|"*) fold "$REPLY"; [[ $REPLY != "$home_n/$f" ]] || return 0 ;;
    esac
  done
  return 1
}

# REPLY = the command that an alias of PowerShell's, or one of cmd's own, stands for.
cmdlet() {
  case "$1" in
    sc) REPLY=set-content ;;
    ac) REPLY=add-content ;;
    clc) REPLY=clear-content ;;
    cpi | copy) REPLY=copy-item ;;
    mi | move) REPLY=move-item ;;
    ni) REPLY=new-item ;;
    ri | rd) REPLY=remove-item ;;
    rni | ren) REPLY=rename-item ;;
    tee-object) REPLY=tee ;;
    *) REPLY=$1 ;;
  esac
}

# Refuses one file a command writes, when that is through a link or is one of the run's own controls.
written_file() { # the word, without its quotes, and the command's folder
  resolve_path "$1" "$2"
  [ -n "$REPLY" ] || return 0
  local p=$REPLY
  no_link "$p"
  plain_spelling "$p"
  control_word "$REPLY" "$1" "$2"
}

# Refuses a word of a command that writes, when it names a run control. An escaped name is the same name
# to the shell (recurring\.md). $1 = the path it resolves to, $2 = the word, $3 = the command's folder.
control_word() {
  case "$1" in
    *$'\n'* | *"$softbreak"*) return 0 ;; # text
  esac
  deny_control "$1"
  case "$windows:$2" in
    0:*\\*)
      swap_chars "$2" \\ ""
      resolve_path "$REPLY" "$3"
      [ -z "$REPLY" ] || deny_control "$REPLY"
      ;;
  esac
  return 0
}

# sed writes when it edits in place, or when its script names a file (the w command, or the w flag
# of s). The script itself isn't a path, however much it looks like one.
check_sed() { # directory, then the words after sed
  local dir=$1 a line inplace=0 script=0 value=0 files IFS=$' \t\n'
  shift
  files=()
  for a in "$@"; do
    case "$a" in *"$softbreak"* | *$'\n'*) ;; *) unquote "$a"; a=$REPLY ;; esac
    if [ "$value" = 1 ]; then value=0 script=1
    else
      # Case matters: -E takes no value, and -e does.
      shopt -u nocasematch
      case "$a" in
        "" | --in-place* | -[iI]*) [ -z "$a" ] || inplace=1; a="" ;;
        --expression | --file) value=1 a="" ;;
        --expression=* | --file=*) script=1; a=${a#*=} ;;
        --*) a="" ;;
        -[Eanrsuz]*) # a cluster, which can end in i, e or f
          case "$a" in *[iI]*) inplace=1 ;; esac
          case "$a" in *[ef]) value=1 ;; esac
          a=""
          ;;
        -[ef]) value=1 a="" ;;
        -[ef]?*) script=1; a=${a:2} ;;
        -*) a="" ;;
        *) if [ "$script" = 1 ]; then files[${#files[@]}]=$a a=""; else script=1; fi ;;
      esac
      shopt -s nocasematch
    fi
    # What follows a w is the name of a file, to the end of its line.
    IFS=$'\n'"$softbreak"
    for line in $a; do
      case "$line" in *w[[:space:]]*) resolve_path "${line##*w[[:space:]]}" "$dir"; [ -z "$REPLY" ] || [ -d "$REPLY" ] || deny_control "$REPLY" ;; esac
    done
    IFS=$' \t\n'
  done
  [ "$inplace" = 1 ] || return 0
  for a in ${files[@]+"${files[@]}"}; do written_file "$a" "$dir"; done
}

# Wishes come only from the user, and recovery releases a run that has died: neither is a live
# run's to use. Nor is checking or reviewing its own work in the user's name (verify.sh, review.sh). Those
# two are ordinary names for a repository's own script, so they count only in this plugin's folder.
user_script() { # the script as it is named, the command's folder
  local name=${1##*/} p here=${0%/*}
  case "$name" in
    wish.sh) deny "only the user adds wishes; put a suggestion in ideas.md" ;;
    recover.sh) deny "recover.sh is for the user, after a run has died; a live run ends with stop.sh" ;;
    verify.sh | review.sh) ;;
    *) return 0 ;;
  esac
  resolve_path "$1" "$2"
  p=$REPLY
  norm "$p"
  # In a folder the guard can't know, the command says which one it means, or cds there.
  if [ -z "$p" ] || [[ $p == *'$'* ]]; then
    swap_chars "$cmd" \\ /
    [[ $REPLY == *burn-my-usage/scripts* || $REPLY == *"$here"* ]] || return 0
  elif [[ $REPLY != */burn-my-usage/scripts/$name ]] && ! [ "$p" -ef "$here/$name" ]; then
    # Its folder by a link, or a file that isn't there yet.
    [ "${p%/*}" -ef "$here" ] || return 0
  fi
  deny "$name is the user's own check of what runs did, so a run never starts it. It records its own checks with evidence.sh"
}

# ./burn starts, checks and manages runs for the user. A run may only look at its settings and help.
burn_command() { # the word after it
  unquote "${1:-}"
  case "$REPLY" in check | settings | help | "") ;; *) deny "./burn is how the user starts, checks and manages runs; a run never uses burn $REPLY" ;; esac
}

# Sets makes_link, the caller's, to 1 for a command that makes a link. A link to a file gives it a second
# name, and a hard link looks like an ordinary file.
links_made() { # the command, its words
  local LC_ALL=C a words=" $* "
  case "$1" in
    ln | mklink) makes_link=1 ;;
    new-item) [[ $words != *junction* && $words != *link* ]] || makes_link=1 ;;
    cp)
      [ "$tool" != PowerShell ] || return 0
      shopt -u nocasematch
      for a in "$@"; do
        [[ ! $a =~ ^(-[A-Za-z]*[ls][A-Za-z]*$|--link|--symbolic-link) ]] || makes_link=1
      done
      shopt -s nocasematch
      ;;
  esac
}

# Refuses a link to this path if a second name for it would lead past the rules here.
no_second_name() { # the path, the word as typed
  local p
  norm "$1"
  fold "$REPLY"
  plain_spelling "$REPLY"
  p=$REPLY
  [ -n "$p" ] || return 0
  [[ $home_n/ != "$p/"* ]] || deny "a link to the burn home or a folder above it would give the run's own controls a second name. Use the full path instead"
  protected_path "$p" && deny "$2 is agent, CI or git configuration, or one of the run's own controls, and a link would give it a second name"
  secret_path "$p" && deny "$2 looks like a secret or credential file, and a link would give it a second name"
  return 0
}

# Refuses a command that writes through a link (no_link). What it only reads, copies from or links to may
# go through one: packages in node_modules often are links. Removing or renaming a link leaves what it
# leads to alone. Sets dest, the caller's: where a copy, a move or a new link goes, or "".
check_links() { # the command, its folder, its words
  local LC_ALL=C verb=$1 dir=$2 a opt="" named="" name="" n=0 ps=0 dirs=0 above="" dest_above=""
  local -a words
  shift 2
  words=()
  drop_redirects "$@"
  set --
  [ ${#kept[@]} -gt 0 ] || return 0
  case "$verb" in
    *-content | *-item | out-file) ps=1 ;;
    cp | mv | rm | rmdir | del | erase | tee | mkdir) [ "$tool" != PowerShell ] || ps=1 ;;
  esac
  for a in "${kept[@]}"; do
    # Text of several lines is what to write, not a path, and unquote is slow on it.
    case "$a" in
      *"$softbreak"* | *$'\n'*) a=" " ;;
      *) unquote "$a"; a=$REPLY ;;
    esac
    if [ "$ps" = 1 ]; then
      # An option and its value are two words, or one with a colon.
      case "$a" in
        # A switch with its value: -Confirm:$false.
        -[a-z]*:'$true' | -[a-z]*:'$false' | -[a-z]*:[01] | '$true' | '$false') opt=""; continue ;;
        -[a-z]*:?*) opt=${a%%:*}; a=${a#*:} ;;
        -[a-z]*) opt=$a; continue ;;
        /[a-z]) continue ;; # copy /y
      esac
      case "$opt" in
        # What isn't a path: the value of one of these. An option that isn't listed here is a switch, and the
        # word after it is a path like any other.
        -va* | -pro* | -en* | -it* | -ty* | -st* | -del* | -filt* | -in* | -ex* | -cr* | -er* | -e[av] | -ou* | -o[vb] | -wa* | -wid* | -ta* | -newn* | -pi* | -pv | -iv)
          opt=""; continue ;;
        -d | -de | -des*) dest=$a; opt=""; continue ;;
        -na | -nam*) name=$a; opt=""; continue ;;
        -p | -pa | -pat* | -ps* | -l* | -fi*) named=y; opt="" ;;
        *)
          opt=""
          n=$((n + 1))
          case "$verb" in
            # The word after the path is what to write.
            set-content | add-content | out-file | tee) [ "$n$named" = 1 ] || continue ;;
            cp | mv | copy-item | move-item | rename-item) if [ "$n$named" != 1 ]; then dest=$a; continue; fi ;;
          esac
          ;;
      esac
    else
      case "$opt" in
        t) dest=$a; opt=done; continue ;;
        skip) opt=""; continue ;;
      esac
      case "$verb:$a" in
        *:--target-directory=?*) dest=${a#*=}; opt=done; continue ;;
        *:--target-directory) opt=t; continue ;;
        *:--suffix | install:--mode | install:--owner | install:--group | touch:-r | truncate:-r) opt=skip; continue ;;
        ln:--no-dereference | ln:--no-target-directory) dest_above=above; continue ;;
        install:--directory) dirs=1; continue ;;
        cp:-?* | mv:-?* | install:-?* | ln:-?*)
          shopt -u nocasematch
          case "$verb:$a" in
            # These take a value, in the next word or joined on.
            *:-S | install:-[mog]) [ "$opt" = done ] || opt=skip ;;
            *:-S* | install:-[mog]*) ;;
            *)
              [[ $verb != install || ! $a =~ ^-[A-Za-z]*d ]] || dirs=1
              if [[ $a =~ ^-[A-Za-su-z]*t(.*)$ ]]; then
                opt=t
                [ -z "${BASH_REMATCH[1]}" ] || { dest=${BASH_REMATCH[1]}; opt=done; }
              fi
              # ln -n and -T replace a link instead of writing in the folder it leads to.
              [[ $verb != ln || ! $a =~ ^-[A-Za-z]*[nT] ]] || dest_above=above
              ;;
          esac
          shopt -s nocasematch
          continue ;;
        *:-?* | mklink:/[a-z]) continue ;;
      esac
    fi
    words[${#words[@]}]=$a
  done
  n=${#words[@]}
  # New-Item -Path <folder> -Name <what to make in it>, and PowerShell's mkdir is the same.
  if [ -n "$name" ] && [[ $verb == new-item || $verb == mkdir ]]; then
    [ "$n" = 0 ] || name=${words[0]}/$name
    words[0]=$name
    n=1
  fi
  case "$verb" in
    # mkdir -p on a folder that is there already, a link or not, does nothing.
    rm | rmdir | del | erase | unlink | remove-item | mkdir) above=above ;;
    rename-item) above=above; dest="" ;;
    mklink) [ "$n" = 0 ] || dest=${words[0]}; dest_above=above; words=() ;;
    cp | install | ln | mv | copy-item | move-item)
      if [ "$ps" = 0 ] && [ -z "$dest" ] && [ "$dirs" = 0 ]; then
        # One word is cp file{,.bak}. For ln it is what the link leads to.
        if [ "$n" -gt 1 ] || { [ "$n" = 1 ] && [[ $verb != ln ]]; }; then
          dest=${words[$((n - 1))]}
          unset "words[$((n - 1))]"
        fi
      fi
      # A move takes the file away from where it was, through a link or not. install -d makes each folder.
      case "$verb$dirs" in mv0 | move-item0) above=above ;; install1) ;; *) words=() ;; esac
      ;;
    new-item) [ "$n" = 0 ] || dest=${words[0]} ;;
  esac
  # A slash after a link means the folder it leads to, ln -n or not.
  case "$verb:$dest" in ln:*/) dest_above="" ;; esac
  if [ -n "$dest" ]; then
    resolve_path "$dest" "$dir"
    no_link "$REPLY" "$dest_above"
  fi
  for a in ${words[@]+"${words[@]}"}; do
    resolve_path "$a" "$dir"
    no_link "$REPLY" "$above"
  done
}

# Refuses a shell command that could write one of these files of the burn home.
own_file_refusal() {
  local read="only programs the guard knows to read are given it (sed as sed -n '<lines>p' <file>). Read it with Read or Grep"
  case "$1" in
    config.md) deny "config.md in the burn home holds the user's settings, so $read, and ask for a change on a card" ;;
    recurring.md) deny "recurring.md in the burn home tells every later run what to check, so $read. When a check last ran goes in recurring-state.md" ;;
    lessons.md) deny "lessons.md in the burn home is what the user lets later runs learn, so $read. Propose one in lessons-proposed.md" ;;
    wishlist.md) deny "wishlist.md in the burn home is the user's list, so $read. Tick an item you have built with Edit" ;;
    launch-settings.json) deny "launch-settings.json in the burn home sets what a run may reach, so $read. Only ./burn writes it" ;;
    evidence) deny "the evidence folder is the record of what was checked, and only scripts/evidence.sh writes it. To read it, $read" ;;
    *) deny "the status line runs what is in $1, so $read. Only the user changes it" ;;
  esac
}

check_segment() {
  # $1 = directory, $2 = the command's name, then the words after it
  local dir=$1 w=$2 verb largs a target own into last="" dest="" makes_link=0
  shift 2
  largs=" $* "
  cmdlet "$w"
  verb=$REPLY
  # Direct filesystem mutators must not change run controls. Resolve each argument against
  # the command's working directory, so an unrelated project's config.md remains usable.
  case "$verb" in
    dd)
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in of=?*) written_file "${REPLY#of=}" "$dir" ;; esac
      done
      ;;
    mkdir | md)
      check_links mkdir "$dir" "$@"
      for a in "$@"; do
        unquote "$a"
        case "$REPLY" in -*) continue ;; esac
        resolve_path "$REPLY" "$dir"
        [ -n "$REPLY" ] || continue
        home_form "$REPLY"
        # mkdir -p on a folder that is there does nothing, so the home itself is fine.
        case "$REPLY" in "" | "$home_n" | "$home_n"/worktrees/*) ;; *) deny_control "$REPLY" ;; esac
      done
      ;;
    sed | gsed) check_sed "$dir" "$@" ;;
    bash | sh | zsh | dash | ksh | source | .)
      own=""
      for a in "$@"; do
        unquote "$a"
        case "$own:$REPLY" in
          burn:*) burn_command "$a"; break ;;
          value:*) own=""; continue ;;
          *:-o | *:+o | *:--rcfile | *:--init-file) own=value; continue ;;
          *:-*) continue ;;
        esac
        [[ ${REPLY##*/} != burn ]] || { own=burn; continue; }
        user_script "$REPLY" "$dir"
        break
      done
      ;;
    burn) burn_command "${1:-}" ;;
    *.sh) unquote "$command_word"; user_script "$REPLY" "$dir" ;;
    cp | mv | rm | rmdir | del | erase | unlink | truncate | touch | install | chmod | tee | set-content | add-content | out-file | clear-content | remove-item | move-item | copy-item | rename-item | new-item | ln | mklink)
      links_made "$verb" "$@"
      check_links "$verb" "$dir" "$@"
      into=""
      case "$verb" in cp | mv | install | ln | copy-item | move-item) [ -z "$dest" ] || { resolve_path "$dest" "$dir"; [ -n "$REPLY" ] && [ -d "$REPLY" ] && norm "$REPLY" && into=$REPLY; } ;; esac
      local -a all
      all=("$@")
      set --
      for a in ${all[@]+"${all[@]}"}; do
        unquote "$a"
        case "$verb:$REPLY" in
          *:--target-directory=?*) REPLY=${REPLY#*=} ;;
          cp:-t?* | mv:-t?* | install:-t?* | ln:-t?*) REPLY=${REPLY#-?} ;;
          *:-[a-z]*:?*) REPLY=${REPLY#*:} ;;
          *:-* | mklink:/[a-z]) continue ;;
        esac
        last=$REPLY
        resolve_path "$last" "$dir"
        target=$REPLY
        [ -n "$target" ] || continue
        norm "$target"
        target=$REPLY
        # A relative link is often written with .. in it, and nothing is written through that word.
        case "$verb" in
          ln | mklink) fold "$target"; target=$REPLY ;;
          *) reject_parent_write "$target" ;;
        esac
        plain_spelling "$target"
        target=$REPLY
        # A link's words are judged below: what it leads to, and with check_links where it goes.
        case "$makes_link:$verb" in
          1:*) [[ $home_n/ == "$target/"* ]] || control_word "$target" "$last" "$dir" ;;
          *:rm | *:unlink | *:del | *:erase | *:rmdir | *:remove-item | *:mv | *:move-item | *:rename-item)
            # Taking a link away changes the folder it is in, not what it leads to.
            if [ -L "$target" ] && [ "$target" != "$into" ]; then
              home_form "${target%/*}"
              [ -z "$REPLY" ] || control_word "$REPLY/${target##*/}" "" "$dir"
            else control_word "$target" "$last" "$dir"; fi
            ;;
          *) control_word "$target" "$last" "$dir" ;;
        esac
        # What is in .git decides what a branch's name means and where git fetches and pushes. A lock left
        # behind is only in the way.
        case "$verb:$target/" in
          rm:*/.git/*.lock/ | del:*/.git/*.lock/ | remove-item:*/.git/*.lock/) ;;
          *:*/.git/*) deny "$a is in .git, which only git changes. Use a git command, or write it up for the user" ;;
        esac
        # cp x/* <burn home>/ can put a config.md there without naming it, and so can a copy into a folder
        # above it.
        case "$verb" in cp | mv | install | copy-item | move-item) [[ $home_n/ != "$target/"* ]] || deny "copy by the file's full name, not into the burn home or a folder above it: a control such as config.md is the user's" ;; esac
        [ "$makes_link" = 0 ] || no_second_name "$target" "$a"
        # Into a folder, the file keeps its own name.
        if [ -n "$into" ]; then control_word "$into/${target##*/}" "" "$dir"; fi
      done
      # What a relative link leads to counts from the folder the link is in.
      if [ "$makes_link" = 1 ] && [ -n "$dest" ]; then
        resolve_path "$dest" "$dir"
        norm "$REPLY"
        target=$REPLY
        [ -d "$target" ] || target=${target%/*}
        for a in ${all[@]+"${all[@]}"}; do
          unquote "$a"
          case "$REPLY" in
            -[a-z]*:?*) REPLY=${REPLY#*:} ;;
            -* | /* | "~"* | [A-Za-z]:*) continue ;;
          esac
          resolve_path "$REPLY" "$target"
          no_second_name "$REPLY" "$a"
        done
      fi
      set -- ${all[@]+"${all[@]}"}
      ;;
  esac
  # config.md in the burn home holds the user's settings, the push policy among them. recurring.md, lessons.md
  # and wishlist.md direct later runs, launch-settings.json sets what one may reach, and the status line runs
  # what is in statusline-next. By whatever path, only programs known to read are given one.
  for own in $steering; do
    [[ $w$largs == *"$own"* ]] && names_own "$own" "$dir" "$w" "$@" || continue
    a=1
    case "$w" in
      cat | head | tail | nl | wc | ls | stat | file | cut | grep | egrep | fgrep | rg | diff | cmp | cd | echo | printf | test | "[" | "[[" | bash | sh | pwsh | powershell) a=0 ;;
      jq | du | less | more | shasum | sha256sum | realpath | readlink | basename | dirname | evidence.sh) a=0 ;;
      mkdir | md | ln | mklink) a=0 ;; # by their own rules, above
      find) [[ $largs == *" -"[fF][pPlL]* ]] || a=0 ;; # -fprint and -fls write a file, and check_delete reads -exec
      sort) [[ $largs == *" --o"* || $largs =~ [[:space:]]-[a-z]*o ]] || a=0 ;; # -o names the file to write
      get-content | gc | type | select-string | sls | get-childitem | gci | dir | get-item | gi | test-path | join-path | resolve-path | write-output | write-host) a=0 ;;
      git) swap_chars "$largs" "\"'" ""; [[ $REPLY == *" --o"* ]] || a=0 ;;
      sed) [ "${1:-}" = -n ] && [[ ${2:-} != *"$own"* && " ${*:3}" != *" -"* ]] && a=0 ;;
      *"("*) ;;
      *"$own") a=0 ;; # the path by itself: $c = 'C:/.../config.md'
    esac
    [ "$a" = 0 ] || own_file_refusal "$own"
  done
  # A tick in INBOX.md approves a merge, so its name is given only to programs known to read.
  case "$w$largs" in
    *inbox.md*)
      a=1
      case "$w" in
        cat | head | tail | nl | wc | ls | stat | file | cut | grep | egrep | fgrep | rg | diff | cmp | git) a=0 ;;
        # -i changes the file, and a w in the script writes the one it names.
        sed) [ "${1:-}" = -n ] && [[ ${2:-} != *inbox.md* && " ${*:3}" != *" -"* ]] && a=0 ;;
        cd | echo | printf | test | "[" | "[[" | for | bash | sh | pwsh | powershell) a=0 ;;
        get-content | gc | type | select-string | sls | get-childitem | gci | dir | get-item | gi | test-path | join-path | resolve-path | write-output | write-host) a=0 ;;
        *"("*) ;; # $f.CopyTo('C:/.../INBOX.md')
        *inbox.md) a=0 ;; # the path by itself: $box = 'C:/.../INBOX.md'
      esac
      [ "$a" = 0 ] || deny "only programs the guard knows to read are given INBOX.md, where the user answers (sed as sed -n '<lines>p' <file>). Read it with Read or Grep, and change it with Edit"
      ;;
  esac
  case "$w" in
    sudo | doas | su | runas) deny "$w runs as another user" ;;
    git) check_git "$dir" "$@" ;;
    git-*.*) ;; # a script's name
    git-*) check_git "$dir" "${w#git-}" "$@" ;; # $(git --exec-path)/git-push
    rm | rimraf | rmdir | rd | del | erase | ri | remove-item | find) check_delete "$w" "$dir" "$@" ;;
    gh) check_gh "$@" ;;
    ssh) ssh_allowed "$@" || deny "$REPLY" ;;
    scp | sftp | rsync | mosh | telnet) deny "$w reaches another machine; a burn run stays on this one" ;;
    vercel | netlify | flyctl | fly | heroku | wrangler | firebase | railway | surge | serverless | sls | eb | amplify | cdk | sam | gcloud | az | doctl | aws)
      deny "$w deploys or changes cloud resources" ;;
    kubectl | helm | terraform | tofu | pulumi | ansible-playbook | nomad | docker-compose)
      case "$w$largs" in
        "kubectl get "* | "kubectl describe "* | "kubectl logs "* | "helm list "* | "helm template "* | "terraform validate "* | "terraform fmt "* | "tofu validate "* | "tofu fmt "*) ;;
        *) deny "$w can change live infrastructure" ;;
      esac
      ;;
    docker | podman)
      case "$largs" in " push "* | " login "* | " logout "*) deny "$w ${1:-} publishes or handles credentials" ;; esac ;;
    npm | pnpm | yarn | bun)
      case "$largs" in
        *" publish "* | *" unpublish "* | *" deprecate "* | *" dist-tag "* | *" owner "* | *" adduser "* | *" login "* | *" token "*)
          deny "$w publishes or handles registry credentials" ;;
        *" -g "* | *" --global "*) deny "installing global packages changes the machine, not the repo" ;;
      esac
      ;;
    cargo)
      case "$largs" in " publish "* | " yank "* | " owner "* | " login "* | " install "*) deny "cargo ${1:-} publishes or changes the machine" ;; esac ;;
    dotnet)
      case "$largs" in *" nuget push "*) deny "dotnet nuget push publishes a package" ;; esac ;;
    twine | flit | hatch | poetry | uv | pdm | gem | mvn | mvnw | gradle | gradlew)
      case "$largs" in
        *" publish "* | *" upload "* | *" push "* | *" deploy "* | *" release "*) deny "$w publishes a package" ;;
        *" tool install "*) deny "uv tool install changes the machine, not the repo" ;;
      esac
      ;;
    pipx | brew | apt | apt-get | dnf | yum | pacman | winget | choco | scoop | snap | port)
      case "$largs" in
        *" install "* | *" upgrade "* | *" remove "* | *" uninstall "* | *" update "*) deny "$w changes the machine, not the repo" ;;
      esac
      ;;
    crontab | schtasks | launchctl | at | systemctl | service | reg | setx)
      case "$w$largs" in
        "systemctl status"* | "systemctl list"* | "systemctl is-"* | "service --status-all"* | "reg query"*) ;;
        *) deny "$w schedules jobs or changes the machine" ;;
      esac
      ;;
    invoke-webrequest | iwr | invoke-restmethod | irm)
      # These take none of curl's options: -TimeoutSec isn't its -T, and -Method Get is a GET.
      local out=0
      ps_web 1 "$@"
      [ "$out" = 0 ] || deny "$w sending data out (POST, PUT, uploads, forms) is not allowed; plain GETs are fine"
      ;;
    curl | wget | http | https)
      # Case matters here: curl -X sets the method but -x is a proxy, -F is a form but -f is
      # --fail, -d is data but -D only saves headers.
      local out=0 method_next=0 value_next=0 a opts flag takes_value
      for a in "$@"; do
        unquote "$a"; a=$REPLY
        if [ "$value_next" = 1 ]; then value_next=0; continue; fi
        if [ "$method_next" = 1 ]; then
          [ "$a" = GET ] || out=1
          method_next=0
          continue
        fi
        if [ "${a:0:1}" = - ] && [ "${a:1:1}" != - ]; then
          opts=${a#-}
          while [ -n "$opts" ]; do
            flag=${opts:0:1}; opts=${opts:1}
            if [ "$flag" = X ]; then
              if [ -n "$opts" ]; then [ "$opts" = GET ] || out=1; else method_next=1; fi
              break
            fi
            if [ "$flag" = d ] || [ "$flag" = F ] || [ "$flag" = T ]; then out=1; break; fi
            # These short options consume a value; its letters are not further options.
            takes_value=0
            shopt -u nocasematch
            case "$flag" in a|A|b|c|C|D|e|E|H|K|m|o|P|Q|r|t|u|U|w|x|y|Y|z) takes_value=1 ;; esac
            shopt -s nocasematch
            if [ "$takes_value" = 1 ]; then [ -n "$opts" ] || value_next=1; break; fi
          done
          # PowerShell parameter names are not curl short-option clusters.
          case "$a" in -method | -method=* | -body* | -infile*) ;; *) continue ;; esac
        fi
        case "$a" in
          --request | --method | -method) method_next=1 ;;
          --request=* | --method=* | -method=*) [ "${a#*=}" = GET ] || out=1 ;;
          --data* | --form* | --upload-file* | --json* | --post-data* | --post-file* | -body* | -infile*) out=1 ;;
        esac
      done
      [ "$method_next" = 1 ] && out=1
      # Windows PowerShell 5.1 runs curl and wget as Invoke-WebRequest, so they are read both ways.
      case "$tool:$w" in PowerShell:curl | PowerShell:wget) ps_web 0 "$@" ;; esac
      [ "$out" = 1 ] && deny "$w sending data out (POST, PUT, uploads, forms) is not allowed; plain GETs are fine"
      ;;
    printenv) deny "printenv can print tokens" ;;
    set | export | declare | typeset)
      [ $# -eq 0 ] && deny "$w with no arguments prints every variable, tokens included" ;;
    get-childitem | gci | dir | ls | get-item | gi | cat | type | get-content | gc)
      case "$largs" in *" env:"* | *" \$env:"*) deny "listing environment variables can print tokens" ;; esac ;;
    security | cmdkey | keyring | op | bw | pass | gopass | vault)
      deny "$w reads stored secrets" ;;
  esac
  return 0
}

# --- read-ok lines in guard-deny.txt ---------------------------------------------------------

# A read-ok line lets a run read a file the user won't let it run: a deploy script on another
# branch, say. It allows one thing, a git show, diff, log or grep that is the whole call. So this
# is a list of what is known to be a plain read, and anything else is refused, rather than a
# search for bad forms: git runs programs for -c settings, --ext-diff and git grep -O (also as
# -nO or --open-files-in-p), and writes files for --output. $1 = the command. REPLY = why not.
plain_git_read() {
  local why="run it by itself, with no pipe, redirect, second command, variable, unquoted wildcard or backslash (git -C <path> reaches another folder)"
  local json='"command"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)"' raw ok=0
  # In the C locale [ -~] is printable ASCII and nothing else.
  local LC_ALL=C
  # The JSON text, not $1, so nothing can hide in how json_str decodes an escape. The one a plain
  # read needs is \" for a quote. Nor any character past ASCII: PowerShell takes curly quotes for
  # quotes.
  [[ $input =~ $json ]] && raw=${BASH_REMATCH[1]//\\\"/} || raw="\\"
  case "$raw" in
    *\\* | *[!\ -~]*) ;;
    *)
      # Case matters from here: git grep -O runs a program, -o doesn't.
      shopt -u nocasematch
      git_read_words "$1" && ok=1
      shopt -s nocasematch
      ;;
  esac
  REPLY=$why
  [ "$ok" = 1 ]
}

# Sets why, plain_git_read's, when it can say more than that.
git_read_words() {
  local s=$1 w dir=$cwd sub="" want=git
  # The characters outside quotes leave out all that starts another command, expands to other words
  # or splits a word in any of the shells (a ^ in front can be a wildcard in zsh). A quoted part has
  # to end its word, since PowerShell makes two words of 'a'b, and holds no quote or backslash,
  # which Windows PowerShell passes on wrongly.
  local word="^(([A-Za-z0-9_./:=~+-][A-Za-z0-9_./:=~^+-]*)?)('[^'\"\\\\]+'|\"[^\"\\\\\$\`]+\")?( +|\$)"
  while [ -n "$s" ]; do
    [[ $s =~ $word ]] || return 1
    s=${s:${#BASH_REMATCH[0]}}
    w=${BASH_REMATCH[3]}
    [ -z "$w" ] || w=${w:1:${#w}-2}
    w=${BASH_REMATCH[1]}$w
    [ -n "$w" ] || continue
    # PowerShell cuts a word at a dot when the word starts with one dash, or is only that dot before
    # a quote: git log -S.'--output=x' hands git --output=x as an option of its own.
    case "${BASH_REMATCH[1]}:${BASH_REMATCH[3]}" in
      --*) ;;
      -*.*:* | .:?*) why="PowerShell splits $w at its dot. Quote the whole word"; return 1 ;;
    esac
    case "$want:$w" in
      git:git) want=sub ;;
      git:*) return 1 ;;
      # The settings read below have to be those of the folder git will use. In quotes, ~ and $HOME
      # are plain names to the shell, and PowerShell hands git /tmp/x as it is, which Git Bash
      # turns into a Windows path.
      dir:*)
        case "$tool:$windows:$w" in
          *:~* | *\$* | PowerShell:1:/*) why="give git -C a plain full path (in PowerShell on Windows, with its drive letter)"; return 1 ;;
        esac
        resolve_path "$w" "$dir"
        dir=$REPLY
        want=sub
        ;;
      sub:-C) want=dir ;;
      sub:--no-pager) ;;
      sub:show | sub:diff | sub:log | sub:grep) sub=$w; want=args ;;
      sub:*) why="git $w isn't one of the reads allowed here (show, diff, log and grep, after -C <path> or --no-pager only)"; return 1 ;;
      # Every word that starts with a dash is checked, an option's value or a path after -- too,
      # so nothing here depends on knowing which options take a value.
      args:-*) git_read_option "$sub" "$w" || { why="git $sub $w isn't on the guard's list of options that only read"; return 1; } ;;
    esac
  done
  [ "$want" = args ] || return 1
  # A repository's own settings can hand every file git compares to a program: with
  # diff.external=bash in another folder, git diff would run the script this command names.
  # So can the one that checks signatures, which log.showSignature starts for a signed commit. The
  # user's own settings (system and global) may, and Git for Windows ships one.
  s=$(git -C "$dir" config --show-scope --get-regexp '^(diff\.(external|.*\.(command|textconv))|log\.showsignature|gpg\.(.*\.)?program)$' 2>/dev/null)
  case "$?" in
    1) return 0 ;;
    0)
      s=$'\n'$s
      s=${s//$'\n'system$'\t'/}
      s=${s//$'\n'global$'\t'/}
      case "$s" in *$'\n'*) ;; *) return 0 ;; esac
      ;;
  esac
  why="the settings of the repository at $dir start a program for the files git compares or the signatures it checks, or can't be read"
  return 1
}

# Whole options only: git also takes the start of a long one (--open-files-in-p).
git_read_option() { # subcommand, word
  local re
  if [ "$1" = grep ]; then
    re='^(--|-[0-9]+|-[ABCm][0-9]*|-[aIiwvhHEGFPnlLocpWqrz]*e?|--(cached|untracked|line-number|column|ignore-case|word-regexp|invert-match|fixed-strings|basic-regexp|extended-regexp|perl-regexp|name-only|files-with-matches|files-without-match|only-matching|count|full-name|heading|break|show-function|function-context|text|and|or|not|all-match|color|no-color)|--(context|after-context|before-context|max-count|max-depth|color)=.*)$'
  else
    re='^(--|-[0-9]+|-[pusWwbaRMiEFz]|-n[0-9]*|-U[0-9]+|-[SGL].*|--(patch|no-patch|stat|shortstat|numstat|summary|name-only|name-status|raw|cached|staged|merge-base|function-context|word-diff|ignore-all-space|ignore-space-change|ignore-blank-lines|minimal|patience|histogram|text|no-renames|no-ext-diff|no-textconv|exit-code|quiet|color|no-color|oneline|graph|decorate|no-decorate|abbrev-commit|follow|all|reverse|first-parent|merges|no-merges|full-history|pickaxe-regex|pickaxe-all)|--(unified|stat|word-diff|diff-filter|diff-algorithm|color|max-count|skip|since|after|until|before|author|grep|date)=.*)$'
  fi
  [[ $2 =~ $re ]]
}

# Refuses text with a word in it that names a secret file.
secret_words() {
  local p
  for p in $1; do
    unquote "$p"
    p=$REPLY
    case "$p" in -* | *://*) continue ;; esac
    case "$p" in
      *.env* | *.pem | *.key | *id_rsa* | *id_ed25519* | *id_ecdsa* | *.ssh/* | *.aws/* | *credentials* | *token.json | *.tfstate* | *secrets.* | *.netrc | *.npmrc | *.pypirc | *.p12 | *.pfx)
        secret_path "$p" && deny "$p looks like a secret or credential file" ;;
    esac
  done
}

# check_shell looks for the names of secret files between spaces. PowerShell ends words elsewhere too:
# ".env"-Raw, .env,x. $_.Key is a property.
ps_secret_words() {
  local a
  local -a all
  all=("$@")
  set --
  for a in ${all[@]+"${all[@]}"}; do
    case "$a" in \$*[/\\]*) ;; \$* | "$subst"*) continue ;; esac
    swap_chars "$a" , " "
    secret_words "$REPLY"
  done
}

check_shell() {
  local cmd dir seg p re s readable=""
  json_str command
  cmd=$REPLY
  [ -n "$cmd" ] || deny "could not read the command, so it cannot be checked"
  case "$cmd" in *$'\001'* | *"$subst"* | *"$joint"* | *"$softbreak"*) deny "the command contains a control byte the guard uses internally, so it can't be checked" ;; esac
  # Characters that end a word or a command in a shell but not in the checks here, which would then
  # read git<form feed>reset as one word.
  [ "$unread" = 0 ] || deny "the command holds a control character, which a shell may not read as the guard does. Take it out, or write it as an escape sequence"
  # CRLF is a line end. In front of one, though, PowerShell reads a backtick by what comes before it,
  # and only Git Bash reads a backslash as it would before LF. A carriage return by itself is a new
  # command in PowerShell, nothing in Git Bash and part of the word in other Bash.
  if [ "$tool" = PowerShell ]; then
    re=$'[^[:space:]]`\r\n'
    [[ $cmd =~ $re ]] && deny "a backtick straight after a word, with a CRLF line end, may or may not continue the line. Put a space before the backtick, or end the lines with LF"
  elif [ "$windows" = 0 ]; then
    case "$cmd" in *$'\\\r\n'*) deny "a backslash before a CRLF line end doesn't continue the line in this shell. End the lines with LF" ;; esac
  fi
  swap_text "$cmd" $'\r\n' $'\n'
  cmd=$REPLY
  case "$cmd" in *$'\r'*) deny "the command holds a carriage return that isn't part of a line end, and shells don't agree on what that means. Use an ordinary line break" ;; esac
  if [ "$tool" = PowerShell ] || [[ $cmd == *pwsh* || $cmd == *powershell* ]]; then
    for p in $ps_spaces; do
      case "$cmd" in *"$p"*) deny "the command holds a character PowerShell reads as a space (a no-break space or a Unicode separator), which hides where words end. Use a plain space" ;; esac
    done
  fi

  case "$cmd" in *burn-guard-selftest*) deny "self-test OK, the guard is active for this session" ;; esac

  # Whole-command checks: the run's own controls, settings, stored credentials.
  # Reading the inbox or the guard's files from the shell is harmless; writing them is not.
  # Anything that names one of them and could write (a redirect into it, a file-moving tool,
  # an interpreter, or a git command that rewrites files) is refused.
  # BURN IT ALL is armed only by the user typing it (burn-it-all.sh, a UserPromptSubmit hook).
  # The run can't run that hook itself with a made-up message, or touch its folder at all.
  case "$cmd" in
    *burn-it-all*) deny "only the user can arm BURN IT ALL, by typing it; a run never runs or changes it" ;;
  esac
  # The record that the usage limit stopped an until-limit run (until-limit.sh): removing it
  # would let the run carry on into the next window instead of wrapping up.
  case "$cmd" in
    *limit-hit*) deny "the limit-hit folder records when the usage limit stopped an until-limit run; a run never changes it" ;;
  esac
  # The rule for these three is in check_segment, by the words of each command. In PowerShell a path can also
  # reach a cmdlet or a .NET method through brackets, which those words don't show.
  if [ "$tool" = PowerShell ]; then
    re='(set|add|clear)-content|out-file|(remove|move|copy|rename|new)-item|(\]::|\.)(write|append|delete|move|copy|replace|open|create)[a-z]*[[:space:]]*\('
    for p in $steering; do
      [[ $cmd == *"$p"* ]] && names_own "$p" "$cwd" "$cmd" && [[ $cmd =~ $re ]] || continue
      deny "$p in the burn home isn't written from the shell. Read it in a call of its own, and ask for a change on a card"
    done
  fi
  # What the user answered on the inbox page approves merges. Any program could write there, so none is
  # given the folder's name.
  case "$cmd" in
    *page-answers*) deny "the page-answers folder holds what the user answered on the inbox page, and only Claude Code's own tools write it. Open a file in it with Read" ;;
  esac
  case "$cmd" in
    *inbox.md* | *burn-my-usage/active* | *burn-my-usage\\active* | *"$home"/active* | *"$home_n"/active* | *run.lock* | *codex.json* | *guard.log* | *guard-deny.txt* | *guard-allow-mcp.txt* | *guard-allow-ssh.txt* | *roots.txt*)
      re='>[|]?[[:space:]]*["'"'"']?[^[:space:]]*(inbox\.md|/active|\\active|run\.lock|codex\.json|guard\.log|guard-deny\.txt|guard-allow-mcp\.txt|guard-allow-ssh\.txt|roots\.txt)'
      [[ $cmd =~ $re ]] && deny "INBOX.md, the run markers and the guard's files are never written from the shell. Edit the inbox with the Edit tool; the run ends with stop.sh"
      re='(^|[^a-z0-9_.-])(tee|mv|cp|rm|rmdir|del|erase|truncate|dd|ln|touch|install|chmod|unlink|shred|set-content|add-content|out-file|clear-content|remove-item|move-item|copy-item|rename-item|new-item|python3?|py|node|deno|bun|ruby|perl|php|awk|gawk)([^a-z0-9_-]|$)|sed[^|;&]*[[:space:]]-[a-z]*i|git[[:space:]][^|;&]*(checkout|restore|reset|stash|rm|mv|clean|apply|--outp)|\.(delete|moveto|copyto|openwrite|appendtext|createtext)\('
      [[ $cmd =~ $re ]] && deny "INBOX.md, the run markers and the guard's files are never changed from the shell. Read them with Read, edit the inbox with Edit; the run ends with stop.sh"
      ;;
  esac
  case "$cmd" in
    *.claude/settings* | *.claude\\settings* | *.git/hooks* | *.git\\hooks* | *core.hookspath*)
      deny "the command touches Claude Code settings or git hooks" ;;
    *.git/refs* | *.git\\refs* | *packed-refs*)
      deny "the command names the files git keeps its branches in. Read them with git (git rev-parse, git for-each-ref)" ;;
    *"gh auth token"* | *"git credential"* | *"auth print-access-token"* | *"configure get"* | *.git-credentials* | *.codex/auth.json* | *.codex\\auth.json* | *.codex/sessions* | *.codex\\sessions* | *.codex/.sandbox-secrets* | *.codex\\.sandbox-secrets* | *.codex/*.sqlite* | *.codex\\*.sqlite* | *.claude/.credentials.json* | *.claude\\.credentials.json* | *.claude/.claude.json* | *.claude\\.claude.json* | *.claude/projects* | *.claude\\projects* | *.claude/history.jsonl* | *.claude\\history.jsonl*)
      deny "the command reads stored credentials" ;;
  esac
  re='(curl|wget|iwr|invoke-webrequest|irm|invoke-restmethod)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?((ba|z|da|k)?sh|iex|invoke-expression|python3?|node|perl|ruby)([[:space:]]|$)'
  [[ $cmd =~ $re ]] && deny "piping a download into a shell runs code nobody has read"
  # Expanding an environment variable that looks like a secret prints it. Environment variables
  # are ALL CAPS by convention ($GITHUB_TOKEN), so lower-case names ($max_tokens, a PowerShell
  # $apiKey) and anything inside single quotes (a grep pattern, which nothing expands) pass.
  drop_single_quoted "$cmd"
  s=$REPLY
  re='\$env:[A-Za-z0-9_]*(token|secret|passw|api_?key|private_key|credential|access_key)'
  [[ $s =~ $re ]] && deny "the command expands an environment variable that looks like a secret"
  shopt -u nocasematch
  re='\$\{?[A-Z0-9_]*(TOKEN|SECRET|PASSW|API_?KEY|PRIVATE_KEY|CREDENTIAL|ACCESS_KEY)'
  if [[ $s =~ $re ]]; then
    shopt -s nocasematch
    deny "the command expands a variable that looks like a secret"
  fi
  # Git takes settings from the environment as well as from -c (aliases, push URLs, hooks,
  # credential helpers), and another repository, work tree or index, which the branch rules and
  # the staged scan wouldn't see. A burn run sets none of them. Shell names are case-sensitive;
  # PowerShell's $env: names are not.
  local gitenv='GIT_CONFIG_(COUNT|KEY_[0-9]+|VALUE_[0-9]+|PARAMETERS|GLOBAL|SYSTEM)|GIT_DIR|GIT_WORK_TREE|GIT_COMMON_DIR|GIT_INDEX_FILE|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|SSH_ASKPASS'
  # What a commit's name stands for: with replacements, merging an approved one brings in another.
  gitenv="$gitenv|GIT_REPLACE_REF_BASE|GIT_GRAFT_FILE|GIT_OBJECT_DIRECTORY|GIT_ALTERNATE_OBJECT_DIRECTORIES"
  re="(^|[^A-Za-z0-9_])($gitenv)="
  if [[ $s =~ $re ]]; then
    shopt -s nocasematch
    deny "the command sets git configuration, a repository or an index through the environment, which hides what git will do"
  fi
  shopt -s nocasematch
  re="\\\$env:($gitenv)[[:space:]]*="
  [[ $s =~ $re ]] && deny "the command sets git configuration, a repository or an index through the environment, which hides what git will do"
  # Text piped into a shell is commands nobody here can read: echo "git push ..." | sh. A shell
  # with only options after the pipe (or -s) reads them from the pipe; one given a -c script
  # doesn't. The full text is matched, so a quoted -c script still counts as one.
  local nl=$'\n'
  re='\|[[:space:]]*(sudo[[:space:]]+)?((ba|z|da|k|c|tc|fi)?sh|pwsh|powershell)(\.exe)?([[:blank:]]+-[A-Za-z-]*)*[[:blank:]]*($|[;&|)]|'"$nl"')'
  [[ $cmd =~ $re ]] && deny "piping text into a shell runs commands the guard can't read"
  re='\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|da|k|c|tc|fi)?sh(\.exe)?[[:blank:]]+(-[A-Za-z]+[[:blank:]]+)*-[A-Za-z]*s'
  [[ $cmd =~ $re ]] && deny "piping text into a shell runs commands the guard can't read"
  re='\|[[:space:]]*(iex|invoke-expression)([[:space:]]|$)'
  [[ $cmd =~ $re ]] && deny "piping text into Invoke-Expression runs commands the guard can't read"
  secret_words "$cmd"

  # An ordinary line refuses at once, wherever it is in the file, so it wins over a read-ok one.
  if [ -f "$home/guard-deny.txt" ]; then
    re='^[[:space:]]*read-ok[[:space:]]*:[[:space:]]*(.*)$'
    while IFS= read -r p || [ -n "$p" ]; do
      p=${p%$'\r'}
      case "$p" in "" | "#"*) continue ;; esac
      if [[ $p =~ $re ]]; then
        p=${BASH_REMATCH[1]}
        [ -n "$p" ] && [[ $cmd =~ $p ]] && readable=$p
        continue
      fi
      [[ $cmd =~ $p ]] && deny "the command matches '$p' in guard-deny.txt"
    done <"$home/guard-deny.txt"
    [ -z "$readable" ] || plain_git_read "$cmd" ||
      deny "the command matches 'read-ok: $readable' in guard-deny.txt, so only a plain git show, diff, log or grep may name it: $REPLY"
  fi

  check_text "$cwd" "$cmd" 0
}

# Splits shell text into simple commands, one per line, the way a shell would: separators
# (; & && || | and newlines) and subshells start a new command, but only outside quotes, so a
# commit message or a quoted grep pattern stays one argument.
#
# A command substitution ($( ), backticks, <( ) and >( ), and in PowerShell any ( )) runs as
# commands of its own, so its text becomes lines of its own, even inside double quotes. It is
# also an argument of the command around it, which keeps its other words with $subst in the
# substitution's place. Splitting that command apart instead left 'push origin main' from
# 'git -C "$(...)" push origin main' with no command name, so nothing checked it.
#
# A heredoc's body is data and is dropped, unless the heredoc feeds a shell (bash <<EOF),
# whose body is a script. In PowerShell ($2 = 1) a backtick escapes the next character instead of
# starting a command.
#
# Lines that start with $joint aren't commands. They say what stands between two commands (; && ||
# | & and brackets), where a substitution's text starts (S) and ends (E), what script a heredoc
# feeds to which shell (<, the shell and a space in front), or why the text can't be read (! and the
# reason), and check_text acts on them.
split_commands() {
  printf '%s' "$1" | LC_ALL=C awk -v ps="${2:-0}" -v ph="$subst" -v mk="$joint" -v brk="$softbreak" '
    function segword(   cur, n, i, w, a) {
      cur = substr(out, segstart)
      n = split(cur, a, /[ \t]+/)
      for (i = 1; i <= n; i++) {
        w = a[i]
        if (w == "" || w ~ /=/) continue
        gsub(/["\047]/, "", w)
        sub(/.*[\/\\]/, "", w)
        return tolower(w)
      }
      return ""
    }
    function join(o) { out = out "\n" mk o "\n"; segstart = length(out) + 1; last = o; wk = ""; called = 0 }
    function unread(why) { extra = extra mk "!" why "\n" }
    function seg() { return tolower(substr(out, segstart)) }
    # Does a comma here follow the method of a web request? It stays on that word and is none of its own,
    # which could stand where the command begins, as in env -u curl, git push.
    function method(   w) {
      w = seg()
      if (w !~ /[ \t]-(me|cu|cm)[^ \t:]*(:[ \t]*|[ \t]+)[^ \t]+[ \t]*$/) return 0
      gsub(/[`"\047]/, "", w)
      return w ~ /(^|[^a-z0-9_-])(invoke-webrequest|iwr|invoke-restmethod|irm|curl|wget)([^a-z0-9_-]|$)/
    }
    function runs(names) { return tolower(substr(out, segstart)) ~ ("(^|[ \t/\\\\])(" names ")([.]exe)?([ \t]|$)") }
    # Each open ( or substitution is a frame: ft = its closer, rq = the quote to restore after
    # it, ty = "sub" or "group". A substitution puts ph in the command around it, saves that
    # command (ob, os) and collects its own text in a fresh out, which joins extra on close.
    function open_sub(closer, quote) {
      sp++; wq[sp] = wk; cq[sp] = called
      out = out ph
      if (quote != "") instring++
      ft[sp] = closer; rq[sp] = quote; ty[sp] = "sub"; ob[sp] = out; os[sp] = segstart
      out = ""; segstart = 1; q = ""; wk = ""; called = 0
    }
    function open_group() { sp++; ft[sp] = ")"; rq[sp] = ""; ty[sp] = "group"; join("(") }
    function close_frame() {
      if (ty[sp] == "sub") {
        extra = extra mk "S\n" out "\n" mk "E\n"; out = ob[sp]; segstart = os[sp]; q = rq[sp]
        if (q != "") instring--
        called = cq[sp]; wk = (wq[sp] == "g") ? "g" : "e"
        sp--
        # A command can follow these on the same line: do { } while ($x) git push, param($x) git push.
        if (ps == 1 && q == "" && seg() ~ ("^[ \t]*(while|until|(\\[.*\\][ \t]*)?param)[ \t]*" ph "$")) join(";")
      }
      else { q = rq[sp]; sp--; join(")") }
    }
    # The { } of a PowerShell statement stand between commands. As an argument, { } and @{ } are a word of
    # the command around them, like ( ): their text comes in front of it, so that a cd in there counts
    # for what follows, and the command goes on behind them.
    function open_block() {
      sp++; ft[sp] = "}"; rq[sp] = ""; ty[sp] = "block"; cq[sp] = called
      if (seg() !~ /^[ \t]*((:[^ \t]+[ \t]+)?(if|elseif|else|while|for|foreach|switch|do|try|catch|finally|trap|function|filter|workflow|configuration|class|enum|begin|process|end|clean|dynamicparam|data)([ \t].*)?)?$/) {
        ty[sp] = (substr(out, length(out), 1) == "@") ? "hash" : "arg"; key[sp] = 1
        ob[sp] = substr(out, segstart) ph
        out = substr(out, 1, segstart - 1)
      }
      join("{")
    }
    function close_block() {
      join("}")
      if (ty[sp] != "block") { out = out ob[sp]; called = cq[sp]; wk = "e" }
      sp--
    }
    # Where a PowerShell word ends depends on how it began: "git"push is git and push, and so is $x.git-push
    # two words, though x"git"push and $x-push are one. wk is what the word being read is:
    #   ""  none yet                  e  a value that is complete: a closed quote or bracket
    #   g   an ordinary word          x  a word that nothing can carry on
    #   $   a variable                .  the dot behind a value (: the first of two colons)
    #   b   a variable in ${ }        n  the name behind that dot
    #   -   a parameter               v  one that is a value itself, as in -a:-b, a,-b and -- -b
    #   l   a label (:name)
    # edge() runs in front of each character outside quotes, and puts a space where one word ends and the
    # next begins without one. after is the comma, the > or the colon of a parameter that asks for a value.
    function edge() {
      was = after
      if (c !~ /^[ \t\n#]$/ && c nx != "`\n") after = ""
      if (c == "`" && nx == "\n") {
        if (wk ~ /^[g$b.v-]$/) unread("a backtick straight after a word doesn\047t just carry the line on in PowerShell. Put a space in front of it, or write the command on one line")
        wk = ""; return
      }
      if ((c == "%" || c nx == "`%") && substr(out, segstart) ~ /(^|[ \t])`?-`?-$/) unread("PowerShell passes on what follows --% as it stands, by rules of its own. Write the command without it")
      if (c ~ /^[ \t\n;|&)},]$/ || (c == "]" && sp > 0 && ft[sp] == "]")) { wk = ""; return }
      # A cast is no word of its own: [xml]@{ }, [string]"a".
      if (wk == "g" && c ~ /^[$@"\047([{]$/ && substr(out, segstart) ~ /(^|[ \t,])\[[^ \t]*\]$/ && expression()) wk = ""
      if (c == "<" || c == ">") { if (wk ~ /^[enx]$/) endword(); return }
      if (wk ~ /^[$ben]$/) {
        if (c == "." && nx !~ /^[ \t\n.]?$/) { wk = "."; return }
        if (c nx == "::" && wk != "b" && substr(s, i + 2, 1) !~ /^[ \t\n]?$/) { wk = ":"; return }
        if (c == "[") return
        if (c == "?" && wk ~ /^[en]$/ && nx ~ /^[.[]$/) { endword(); wk = "e"; return } # Windows PowerShell has no ?.
        if (c == "." || (c nx == "::" && wk != "b") || (c == "=" && wk == "$")) endword()
      }
      if (wk == ":") { wk = "."; return }
      if (wk == "$" && (named(c) || c == ":" || c == "?")) return
      if (wk ~ /^[.n]$/ && named(c) && c nx != "\342\200") { wk = "n"; return }
      if (c == "(" || c == "{") { if (wk !~ /^[.n]?$/) endword(); return }
      if (wk ~ /^[v-]$/) {
        if (c == ":") { after = (wk == "-") ? ":" : ""; wk = (wk == "-") ? "" : "x"; return }
        if (c == "\"" || c == "\047") wk = "g"
        if (c == "`" || c nx == "${") unread("PowerShell reads a backtick or a ${ } inside a parameter in a way of its own. Put a space or a colon in front of it")
        if (c !~ /^[.[]$/ && c nx != "$(") return
      }
      if (wk == "l") {
        if (named(c)) return
        if (c ~ /^["\047`]$/ || c nx ~ /^[$][({]$/) unread("PowerShell takes the character behind a word such as :name as it stands, a quote too. Put quotes around the whole word")
        wk = "g"
      }
      if (wk == "." && c == "@" && nx ~ /^[({]$/) return
      if (wk ~ /^[$b]$/ || (wk == "." && c !~ /^["\047$]$/)) wk = "g"
      if (wk == "g") return
      if (wk != "" && wk != ".") endword()
      if (c nx == "@$" && substr(s, i + 2, 1) ~ /^[({]$/) unread("a word can\047t start with @$( or @${. Put quotes around it")
      if (c == "$" || c == "@") { if (nx !~ /^[({]$/ && !here()) wk = (named(nx) || nx == ":") ? "$" : "g" }
      else if (c == "-") wk = !(nx ~ /^[A-Za-z_?]$/ || nx > "\177") ? "g" : (was != "" || seg() ~ /[ \t]--[ \t]/) ? "v" : "-"
      else if (c == ":") wk = named(nx) ? "l" : "g"
      else if (c == "]" || (c == "." && nx ~ /^["\047$({]$/)) wk = "x"
      else if (c !~ /^["\047#]$/) wk = "g"
    }
    function endword() { out = out " "; wk = "" }
    # A PowerShell variable in ${ } can have any name, quotes and brackets included. Its spaces go out as
    # underscores, since the words are split at those.
    function braced(   w) {
      w = substr(s, i + 1); k = index(w, "}"); w = substr(w, 1, k)
      if (k == 0 || w ~ /["\047`\n]/) unread("the name in ${ } holds a quote, an escape or a line break, or never ends. Use a plain name")
      gsub(/[ \t]/, "_", w)
      if (q == "") { out = out w; i += k + 1 }
    }
    function unmatched() { unread("a bracket in this command closes one that nothing opens") }
    function named(ch) { return ch ~ /^[A-Za-z0-9_]$/ || ch > "\177" }
    function here() { return c == "@" && (nx == "\047" || nx == "\"") && match(substr(s, i + 2), /^[ \t]*\n/) }
    # Does PowerShell read this as an expression ($x + 1, "a", "b") and not as a command?
    function expression() { return !called && seg() ~ ("^[ \t]*((return|throw|exit)[ \t]+)?(" ph "|[$\"\047@[0-9+!,-])") }
    BEGIN { RS = "\001" }
    {
      s = $0; n = length(s); out = ""; extra = ""; segstart = 1; q = ""; sp = 0; nh = 0; last = ""
      wk = ""; called = 0; after = ""; instring = 0
      i = 1
      while (i <= n) {
        c = substr(s, i, 1)
        nx = substr(s, i + 1, 1)
        if (ps == 1 && q == "") edge()
        if (ps == 1 && instring && q != "\047" && nx == "\"" && (c == "`" || c == nx)) unread("inside $( ) in a string, PowerShell takes an escaped or a doubled double quote for a plain one. Use \047 there, or put the command in front of the string")
        # An escape before a line break continues the line. Copied out as it is, the break would
        # split the command there and hide it: git `<LF> push came out as git and push.
        if (ps == 1 && c == "`" && q != "\047") {
          if (q == "" && nx ~ /^[ \t]$/) unread("a backtick in front of a space makes the space part of the word. Use quotes, or end the line at the backtick")
          if (substr(s, i + 1, 12) ~ /^u[{]0*[0-7]?[0-9A-Fa-f][}]/) unread("`u{ } spells a plain letter or sign by its number. Write it as it is")
          out = out (nx != "\n" ? c nx : q == "" ? " " : brk); i += 2; continue
        }
        # A backslash escapes nothing in PowerShell: "C:\" is a whole string. In front of a quote it
        # is written as a slash, since the rules that read the words later take \" for an escape.
        if (ps == 1 && c == "\\") { out = out (nx ~ /["\047]/ ? "/" : c); i++; continue }
        # PowerShell also takes curly quotes for quotes, except inside the other kind, and a long dash
        # in front of a word for a plain one. Bytes, since awk reads them so here.
        if (ps == 1 && c nx == "\342\200") {
          w = substr(s, i + 2, 1)
          if ((index("\230\231\232\233", w) && q != "\"") || (index("\234\235\236", w) && q != "\047")) unread("PowerShell takes curly quotes for quotes. Use plain ones")
          if (index("\223\224\225", w) && q == "" && substr(out, length(out), 1) ~ /^[ \t\n]?$/) unread("PowerShell takes a long dash in front of a word for a plain one. Use -")
          out = out c nx w; i += 3; continue
        }
        if (ps == 1 && q != "" && c == q) {
          # A doubled quote is a quote inside the same string.
          if (nx == q) { out = out c c; i += 2; continue }
          wk = (wk == "g") ? "g" : "e"
        }
        if (q == "\047") {
          out = out (c == "\n" ? brk : c)
          if (c == "\047") q = ""
          i++; continue
        }
        if (q == "\"") {
          if (ps == 1 && c nx == "${") braced()
          if (c == "\\") { out = out (nx == "\n" ? "" : c nx); i += 2; continue }
          if (substr(s, i, 2) == "$(") { open_sub(")", "\""); i += 2; continue }
          if (c == "`") { open_sub("`", "\""); i++; continue }
          if (c == "\"") q = ""
          out = out (c == "\n" ? brk : c)
          i++; continue
        }
        # The shell joins with nothing between: re\<LF>set is reset. An escaped space goes out in quotes,
        # since the words are split at the others: git -C /c/Jane\ Doe/app push is not git Doe/app.
        if (c == "\\") { out = out (nx == "\n" ? "" : nx ~ /^[ \t]$/ ? "\"" nx "\"" : c nx); i += 2; continue }
        # A comment: an apostrophe, a << or a last backslash in it is only text, and used to hide the
        # lines after it. In PowerShell one can start wherever a word can, and in an expression, such as
        # $x = 5# five, right after a number or a variable.
        if (ps == 1 && c == "#" && wk != "" && (expression() || (sp > 0 && ty[sp] == "index")) && substr(s, i) ~ /^[^\n]*["\047`(){}@]/) unread("a # straight after a word may start a comment, and what follows it holds a quote or a bracket. Put a space in front of the #")
        if (c == "#" && (ps == 1 ? wk == "" : substr(out, length(out), 1) ~ /^[ \t\n]?$/)) {
          if (sp > 0 && ft[sp] == "`") unread("a comment inside backticks hides where they end. Take it out")
          k = index(substr(s, i), "\n")
          i = (k > 0) ? i + k - 1 : n + 1
          continue
        }
        if (ps == 1 && c == "<" && nx == "#") unread("a <# comment #> can hold anything. Use lines that start with #")
        # A here-string: text, whatever quotes are in it, up to a line that starts with its closer. Only
        # where a word begins: in x@\047 the quote opens an ordinary string.
        if (ps == 1 && here()) {
          if (wk != "") unread("a here-string starts only where a word begins. Put a space in front of its @")
          j = i + 1 + RLENGTH
          k = index(substr(s, j), "\n" nx "@")
          if (k == 0) { unread("a here-string without its closing line hides what follows it"); k = n }
          w = substr(s, j, k - 1)
          if (nx == "\"" && w ~ /\$\(/) unread("PowerShell runs what $( ) holds in a here-string that starts with @\". Use one that starts with @\047")
          gsub(/["\047]/, " ", w); gsub(/\n/, brk, w); gsub(/\\/, "/", w)
          out = out "\047" w "\047"; i = j + k + 2; wk = "e"; continue
        }
        # In $\047...\047 a backslash is an escape, so \\\047 closes nothing.
        if (ps != 1 && c == "$" && nx == "\047") {
          for (j = i + 2; j <= n && substr(s, j, 1) != "\047"; j++) if (substr(s, j, 1) == "\\") j++
          w = substr(s, i + 2, j - i - 2)
          gsub(/\047/, " ", w); gsub(/\n/, brk, w)
          out = out "$\047" w "\047"; i = j + 1; continue
        }
        if (c == "\047" || c == "\"") { q = c; out = out c; i++; continue }
        if (c == "`") {
          if (sp > 0 && ft[sp] == "`") close_frame()
          else open_sub("`", "")
          i++; continue
        }
        if (substr(s, i, 2) == "$(") { open_sub(")", ""); i += 2; continue }
        if (c == "(") {
          pc = substr(s, i - 1, 1)
          if (ps == 1 || pc == "<" || pc == ">") open_sub(")", "")
          else open_group()
          i++; continue
        }
        if (c == ")") {
          if (sp > 0 && ft[sp] == ")") close_frame()
          else { if (ps == 1) unmatched(); join(";") }
          i++; continue
        }
        if (ps == 1) {
          if (c == "{") { open_block(); i++; continue }
          if (c == "}") { if (sp > 0 && ft[sp] == "}") close_block(); else unmatched(); i++; continue }
          # An index belongs to the value in front of it, spaces and line breaks included: $x[ 0 ].Name
          if (c == "[" && wk ~ /^[$ben]$/) { sp++; ft[sp] = "]"; ty[sp] = "index"; wk = ""; out = out c; i++; continue }
          if (c == "]" && sp > 0 && ft[sp] == "]") { sp--; wk = "e"; out = out c; i++; continue }
          if (c nx == "${") { out = out "$"; braced(); wk = (wk == "g") ? "g" : "b"; continue }
          if (c nx == "$$" && wk !~ /^[v-]$/) { out = out "$$"; i += 2; continue } # a variable, so $$(x) is no $( )
          # A > inside a word is part of it in PowerShell, and an & behind that one ends the command. What
          # it points at is checked as a file all the same, which only refuses more.
          if (c == ">") {
            w = (nx == ">") ? ">>" : ">"
            if (substr(out, segstart) ~ /(^|[ \t])[1-6*]?$/) {
              wk = ""; after = c
              if (substr(s, i + length(w), 2) ~ /^&[0-9]$/) { w = w substr(s, i + length(w), 2); wk = "x" }
            } else { out = out " "; if (wk !~ /^[v-]$/) wk = "g" }
            out = out w; i += length(w); continue
          }
          # The parts of a list are words of their own to a program (git push origin,main), and a line
          # that ends in a comma goes on. In an expression, "git","push" stays one word and runs nothing.
          # The method of a web request keeps its comma: a list of methods is one method (ps_web).
          if (c == ",") {
            if (expression()) out = out c
            else if (method()) { sub(/[ \t]+$/, "", out); out = out ", " }
            else out = out " "
            after = c; i++; continue
          }
          if (c == "\n" && (after == "," || (sp > 0 && ty[sp] == "index"))) { out = out " "; i++; continue }
          # What follows in, in foreach ($f in git ls-files), is a command.
          if (c ~ /^[ \t\n]$/ && sp > 0 && seg() ~ /^[ \t]*[$[][^ \t]*[ \t]+in$/) { join(";"); i++; continue }
          if (sp > 0 && ty[sp] == "hash") {
            # In @{ } the name in front of the first = is no command, and what follows it is one.
            if (c == "=" && key[sp]) { key[sp] = 0; out = substr(out, 1, segstart - 1); join(";"); i++; continue }
            if (c == ";" || (c == "\n" && (seg() !~ /^[ \t]*$/ || last == "}"))) key[sp] = 1
          }
        }
        # Set a redirection apart from the word in front of it (echo "a">x, echo \>>x), unless that is
        # the number or the * it starts with (2>x). >| is > to a file that may be there already.
        two = c nx
        if ((c == ">" || c == "<" || two == "&>") && nx != "(" && substr(out, segstart) !~ /((^|[ \t])[0-9*]*|(^|[^\\`])[<>&])$/) out = out " "
        if (two == ">|") { out = out ">"; i += 2; continue }
        if (substr(s, i, 3) == "<<<") {
          if (runs("bash|sh|zsh|dash|ksh|pwsh|powershell")) unread("a shell reads what follows <<< as its script. Hand it over with -c")
          out = out "<<<"; i += 3; continue
        }
        # PowerShell has no heredocs.
        if (ps != 1 && substr(s, i, 2) == "<<") {
          j = i + 2; tabs = 0; raw = 1
          if (substr(s, j, 1) == "-") { tabs = 1; j++ }
          while (substr(s, j, 1) == " ") j++
          d = ""; qc = substr(s, j, 1)
          if (qc == "\047" || qc == "\"") {
            k = index(substr(s, j + 1), qc)
            if (k > 0) { d = substr(s, j + 1, k - 1); j = j + k + 1; raw = 0 }
          } else {
            while (j <= n && substr(s, j, 1) ~ /[A-Za-z0-9_.-]/) { d = d substr(s, j, 1); j++ }
          }
          nh++; hd[nh] = d; ht[nh] = tabs; hr[nh] = raw
          # <<\EOF and <<E"O"F end at EOF, which this reads as something else.
          hx[nh] = (d == "" || (j <= n && substr(s, j, 1) !~ /[ \t\n;|&<>)]/))
          hs[nh] = (segword() == "." || runs("eval|source")) ? "eval" : runs("pwsh|powershell") ? "pwsh" : runs("bash|sh|zsh|dash|ksh") ? "bash" : ""
          out = out "<<"; i = j; continue
        }
        if (two == "&&" || two == "||") { join(two); i += 2; continue }
        # In front of a command, an & or a dot in PowerShell only runs it, and what a variable is given is
        # a command too: $out = git push.
        if (ps == 1 && (c == "&" || (c == "." && nx ~ /^[ \t]$/)) && seg() ~ /^[ \t]*((return|throw|exit|(break|continue)[ \t]+[^ \t]+)[ \t]+)?$/) { called = 1; wk = ""; i++; continue }
        if (ps == 1 && c == "=" && !called && seg() ~ ("^[ \t]*(@?" ph "|[$[])") && (sp == 0 || ty[sp] != "index")) { join(";"); i++; continue }
        # An & inside a redirection (2>&1, >&2, &>file) is part of it, not a separator.
        if (ps != 1 && c == "&" && (two == "&>" || substr(s, i - 1, 1) ~ /[<>]/)) { out = out c; i++; continue }
        # ${NAME} is one word, not a group: keep it whole, so ${HOME}/x is a single redirect target.
        # Only a plain name qualifies. ${x:-$(cmd)} must keep its substitution visible to the checks.
        if (substr(s, i, 2) == "${") { k = index(substr(s, i + 2), "}"); if (k > 1 && substr(s, i + 2, k - 1) ~ /^[A-Za-z_][A-Za-z0-9_]*$/) { out = out substr(s, i, k + 2); i += k + 2; continue } }
        # Bash reads { and } as brackets only with a space beside them. Inside a word they are part of
        # it (@{u}, {}), or a list that becomes several words: {git,push} runs git push. In a list of
        # files that hides nothing (git add src/{a,b}.js).
        if (ps != 1 && c == "{" && nx !~ /^[ \t\n]?$/) {
          w = substr(s, i); sub(/[} \t\n].*/, "", w)
          if (w ~ /,|\.\./ && (segword() == "" || runs("git") || tolower(w) ~ /git/) && substr(out, segstart) !~ /[ \t](add|rm|mv|diff|log|show|grep|restore|checkout[ \t].*--)[ \t]/) unread("a brace list ({a,b}) in or in place of a git command hides its words. Write them out")
          out = out c; i++; continue
        }
        if (ps != 1 && c == "}" && substr(out, length(out), 1) !~ /^[ \t\n]?$/) { out = out c; i++; continue }
        if (c == ";" || c == "|" || c == "&" || c == "{" || c == "}") { join(c); i++; continue }
        if (c == "\n") {
          # A line that ends in && or | goes on, and so what joins the commands is that.
          if (substr(out, segstart) !~ /^[ \t]*$/ || last !~ /^(&&|\|\||\|)$/) join(";")
          i++
          for (h = 1; h <= nh; h++) {
            line = ""; found = 0; w = ""
            if (hx[h]) unread("the word that ends a heredoc has to be one plain or quoted word, such as <<\047EOF\047")
            while (i <= n && !found) {
              k = index(substr(s, i), "\n")
              line = (k > 0) ? substr(s, i, k - 1) : substr(s, i)
              i = (k > 0) ? i + k : n + 1
              if (ht[h]) sub(/^[ \t]+/, "", line) # json_str made its tabs spaces
              if (line == hd[h]) found = 1
              else if (hr[h] && line ~ /\$\(|`/) unread("the shell runs what $( ) and backticks hold in a heredoc whose end word isn\047t quoted. Quote it: <<\047EOF\047")
              else w = w line brk
            }
            # Text that only looks like a heredoc (1<<4) would hide what follows it.
            if (!found) unread("no line ends the heredoc " hd[h] ", so what follows it can\047t be told from its text")
            if (hs[h] != "") { out = out "\n" mk "<" hs[h] " " w "\n"; join(";") }
          }
          nh = 0
          continue
        }
        out = out c; i++
      }
      if (ps == 1 && sp > 0) unread("a bracket in this command is never closed: " (ft[sp] == ")" ? "( )" : ft[sp] == "]" ? "[ ]" : "{ }"))
      # An unclosed substitution still gets checked.
      while (sp > 0) {
        if (ty[sp] == "sub") { extra = extra mk "S\n" out "\n" mk "E\n"; out = ob[sp]; segstart = os[sp] }
        sp--
      }
      print out
      printf "%s", extra
    }'
}

# Is this word a redirection? The splitter puts a space in front of each, so one never hangs on to
# the word before it: echo "a">x is echo, "a" and >x. arrow = the operator, REPLY = where it goes
# (&1 for 2>&1), or "" when that is the next word.
is_redirect() {
  local re='^([0-9]+|\*|&)?(<<<|<<|<>|<|>>|>)(.*)$'
  [[ $1 =~ $re ]] || return 1
  arrow=${BASH_REMATCH[2]}
  REPLY=${BASH_REMATCH[3]}
}

# Refuses redirects that write outside the allowed folders. $1 = directory, then the words, each
# quoted string whole: a > inside one (an awk program, a commit message) is text.
check_redirects() {
  local dir=$1 a next=0
  local -a all
  shift
  all=("$@")
  set --
  for a in ${all[@]+"${all[@]}"}; do
    if [ "$next" = 1 ]; then
      next=0
      REPLY=$a
    else
      is_redirect "$a" || continue
      # >&file sends both streams to a file. 2>&1 and >&2 duplicate a descriptor, so they're fine.
      case "$arrow$REPLY" in
        "<<") continue ;; # the splitter took its end word out
        "$arrow" | *"&") next=1; continue ;;
        *"&"[0-9-]*) continue ;;
      esac
    fi
    case "$arrow" in *">"*) redirect_target "$dir" "${REPLY#&}" ;; esac
  done
}

# Refuses one redirect target that writes outside the allowed folders. $1 = directory, $2 = word.
redirect_target() {
  local t target long
  unquote "$2"
  t=$REPLY
  case "$t" in "&"* | /dev/null | /dev/stdout | /dev/stderr | nul | NUL | '$null') return 0 ;; esac
  resolve_path "$t" "$1"
  # A target named by a command substitution can't be known in advance, like one in a variable.
  [ -n "$REPLY" ] || return 0
  target=$REPLY
  [ "$full" = 1 ] || [ "$sure" = 1 ] || deny "the guard can't tell which folder the redirect to $t writes in, after that cd. Write the file's full path"
  reject_parent_write "$target"
  reject_other_spelling "$target"
  no_link "$target"
  cost_gate
  protect_checkout "$target"
  outside_roots "$target" && deny "the redirect writes $t, outside the folders this run may change (roots.txt in the burn home)"
  protected_path "$target" && deny "the redirect writes $t, which is agent, CI or git configuration or one of the run's own controls"
  long_name "$target"
  long=$REPLY
  [ -n "$long" ] && protected_path "$long" && deny "the redirect writes $t, which is agent, CI or git configuration or one of the run's own controls"
  control_word "$target" "$t" "$1"
  return 0
}

# REPLY = the script a shell is given on its command line, as that shell gets it, or "". It is the
# word after the shell's own -c (-Command or a prefix of it, /c, a cluster such as -lc), or every
# word after eval. Reading the words after the shell, not the first " -c " in the text, keeps
# ionice -c 3 or -COMMAND from hiding the script. $1 = the shell, then its words.
script_of() {
  local shell=$1
  shift
  case "$shell" in
    eval | trap) ;;
    iex | invoke-expression) case "${1:-}" in -c*) shift ;; esac ;;
    *)
      while [ $# -gt 0 ]; do
        unquote "$1"
        shift
        case "$shell" in
          cmd) case "$REPLY" in /c | /k) break ;; esac ;;
          pwsh | powershell)
            case "$REPLY" in
              -e | -ec | -en*) deny "$shell $REPLY runs an encoded command, which can't be read before it runs" ;;
              -c | -co | -com | -comm | -comma | -comman | -command) break ;;
            esac
            ;;
          *)
            case "$REPLY" in -c | -[a-z]*c)
              # What follows bash -c '...' is that script's $0, $1 and so on.
              case "${1:-}" in *[\"\'\\]*) set -- "$1" ;; esac
              break
              ;;
            esac
            ;;
        esac
      done
      ;;
  esac
  case " $*" in *[[:space:]]\$[\"\']*) deny "a script in \$'...' can't be read here. Write it in plain quotes" ;; esac
  read_quotes "$*"
  REPLY=$passed
}

# Checks a script by the rules of the shell that runs it. $1 = the shell, then as for check_text.
check_script() {
  local tool=$tool
  case "$1" in
    pwsh | powershell) tool=PowerShell ;;
    bash | sh | zsh | dash | ksh) tool=Bash ;;
    cmd) case "$3" in *[\#\'\`^%]*) deny "cmd reads #, ', ^ and % in a way of its own. Run the command without cmd" ;; esac ;;
  esac
  shift
  check_text "$@"
}

# Checks the script a command or a heredoc hands to a shell, from inside check_text. One that runs
# in this very shell can leave it in another folder.
run_script() { # shell, script
  local moves='(^|[^A-Za-z0-9_-])(cd|pushd|popd|chdir|sl|(set|push|pop)-location)([^A-Za-z0-9_-]|$)'
  case "$1" in
    eval | trap | iex | invoke-expression)
      if [[ $2 =~ $moves ]]; then moved=1 moved_ever=1 firm=0 sure=0; fi
      ;;
  esac
  [ -z "$2" ] || check_script "$1" "$dir" "$2" $((depth + 1))
}

# The next two read and set check_text's own variables: dir and sure (above), op (what stands in
# front of the command), nest (open braces) and block (open if, for, case ...), and about cd: moved
# (one in this && list), firm (it can't have failed), just_moved (it was the last command) and
# moved_ever.

# Follows a cd, and says how far the new folder can be relied on. $@ = the words after it.
follow_cd() {
  local a target="" names=0
  drop_redirects "$@"
  for a in ${kept[@]+"${kept[@]}"}; do
    unquote "$a"
    case "$tool:$REPLY" in
      PowerShell:-path | PowerShell:-literalpath | *:--) ;;
      *:-*) names=9 ;;
      *) names=$((names + 1)); target=$a ;;
    esac
  done
  [ "$sub_text" = 1 ] && [ "$tool" = PowerShell ] && deny "a cd in parentheses moves the whole session in PowerShell. Put it on a line of its own"
  moved=1 just_moved=1 moved_ever=1 firm=0
  # cd alone, cd -, pushd +1
  if [ "$names" != 1 ]; then sure=0; return 0; fi
  resolve_dir "$target" "$dir"
  dir=$REPLY
  [ "$full" = 1 ] && sure=1
  # After || or in a pipe, in a condition or a loop, or behind another word (env cd x, ! cd x).
  if [ "$block" -gt 0 ] || [ "$prefixed" -gt 0 ] || [ "$op" = "|" ] || [ "$op" = "||" ]; then sure=0; return 0; fi
  # The first command of a list always runs, and into a folder that is there it works.
  case "$op" in ";" | "&" | "(") [ "$nest" = 0 ] && [ -n "$dir" ] && [ -d "$dir" ] && firm=1 ;; esac
  return 0
}

# What stands between two commands ends, or doesn't, what a cd or a git switch before it can
# promise. A wrong guess here only refuses: the folder or branch then counts as unknown.
follow_joint() { # what split_commands wrote
  local joint=$1
  # 2 lasts to the end: a job in the background, or brackets that run beside another command.
  case "$joint:$alongside" in
    "&":* | *:2 | "(:1" | "{:1") alongside=2 ;;
    "|":*) alongside=1 ;;
    *) alongside=0 ;;
  esac
  case "$joint" in
    S) # a substitution's text. It ran before or between the commands already read.
      op=";" nest=0 block=0 moved=0 just_moved=0 depths=0 sub_text=1
      dir=$start
      sure=$start_sure
      [ "$moved_ever" = 0 ] || sure=0
      return 0
      ;;
    E) sub_text=0; return 0 ;;
    "(")
      # Bash gives ( ) a shell of its own: what a cd does in it ends there. (PowerShell's are S.)
      depths=$((depths + 1))
      outer[depths]="$sure $moved $firm $nest $block $dir"
      moved=0 firm=0 nest=0 block=0
      ;;
    ")")
      forget_switch
      if [ "$depths" -gt 0 ]; then
        set -- ${outer[depths]}
        sure=$1 moved=$2 firm=$3 nest=$4 block=$5
        dir=${outer[depths]#* * * * * }
        depths=$((depths - 1))
      fi
      ;;
    "{") nest=$((nest + 1)) ;;
    "&&") ;;
    "|" | "||")
      [ "$joint:$just_moved" = "|:1" ] && sure=0
      [ "$joint:$moved:$firm" = "||:1:0" ] && sure=0
      forget_switch
      ;;
    *) # ; & and } end the list
      if [ "$moved" = 1 ] && { [ "$firm" = 0 ] || [ "$joint" = "&" ]; }; then sure=0; fi
      moved=0
      forget_switch
      [ "$joint" != "}" ] || [ "$nest" = 0 ] || nest=$((nest - 1))
      ;;
  esac
  op=$joint
  just_moved=0
}

# Checks shell text: each simple command in it, following cd so git knows which repo it is
# in. $1 = starting directory, $2 = text, $3 = nesting depth (bash -c inside bash -c ...).
commands=0 # how many the whole call holds so far, cd aside
command_word="" # the word that names the command being checked, as typed, with its folder
sub_text=0 # 1 inside a command substitution
check_text() {
  local dir=$1 depth=$3 seg s first prefixed ps=0 a
  local start=$1 sure=$sure start_sure=$sure sub_text=$sub_text
  local op=";" nest=0 block=0 moved=0 firm=0 just_moved=0 moved_ever=0 depths=0
  local -a outer
  [ "$depth" -gt 3 ] && deny "commands nested more than three shells deep cannot be checked"
  [ "$tool" != PowerShell ] || ps=1
  swap_chars "$2" "$softbreak" $'\n'
  s=$(split_commands "$REPLY" "$ps")
  local IFS=$'\n'
  # Counted before any is checked: a command after a merge counts too, since | and & run it
  # at the same time.
  for seg in $s; do
    seg=${seg#"${seg%%[![:space:]]*}"}
    case "$seg" in
      "$joint!"*) deny "${seg#??}" ;;
      "" | "$joint"* | cd | "cd "* | "set-location "*) ;;
      *) commands=$((commands + 1)) ;;
    esac
  done
  for seg in $s; do
    IFS=$' \t\n'
    case "$seg" in
      "$joint<"*)
        seg=${seg#??}
        run_script "${seg%% *}" "${seg#* }"
        IFS=$'\n'
        continue
        ;;
      "$joint"*) follow_joint "${seg#?}"; IFS=$'\n'; continue ;;
    esac
    set -- $seg
    if [ $# -gt 0 ]; then
      just_moved=0
      join_quoted "$@" || deny "a quote in this command is never closed, so it can't be read"
      set -- ${words[@]+"${words[@]}"}
      check_redirects "$dir" "$@"
      if [ "$ps" = 1 ]; then
        ps_secret_words "$@"
      else
        case "$1" in
          if | while | until | for | case | select) block=$((block + 1)) ;;
          # In quotes for bash 3.2 (macOS), which takes a plain esac here for the end of this case.
          fi | done | "esac") [ "$block" = 0 ] || block=$((block - 1)) ;;
        esac
      fi
      skip_prefix "$@"
      prefixed=$REPLY
      shift "$REPLY"
      command_word=${1:-}
      command_name "$command_word"
      first=$REPLY
      [ $# = 0 ] || shift
      case "$first" in
        "") ;;
        cd | pushd | set-location | sl | chdir | push-location) follow_cd "$@" ;;
        popd | pop-location) moved=1 just_moved=1 moved_ever=1 firm=0 sure=0 ;;
        *)
          case "$first" in
            bash | sh | zsh | dash | ksh | pwsh | powershell | cmd | eval | trap | iex | invoke-expression)
              # By itself, PowerShell's iex runs what the pipe brings. check_shell sees only an iex with a
              # space or nothing behind it: not iex; or & iex.
              case "$ps:$#:$first" in 1:0:iex | 1:0:invoke-expression) deny "piping text into Invoke-Expression runs commands the guard can't read" ;; esac
              script_of "$first" "$@"
              run_script "$first" "$REPLY"
              ;;
          esac
          check_segment "$dir" "$first" "$@"
          ;;
      esac
    fi
    IFS=$'\n'
  done
}

# --- the configured inbox page (ArtifactData only) -----------------------------------------

# The one exception to "nothing leaves the machine except burn/ branches" (workflow.md
# section 0): a run may read the inbox page the user published in setup (config.md
# `inbox_page`) and write its `items` collection, one document at a time. The page is the
# user's own private artifact and holds the card text INBOX.md already allows. A run never
# writes `answers` (only the user's taps do), never batches, never touches another artifact,
# and the Artifact tool itself (publish, read, delete, pin...) stays refused.
#
# The only place a read may save files is <burn home>/page-answers/<session>, and only for
# `answers`. That folder is a run control: file tools and the shell can't write it, so what
# is in it came from the page. page_merge_approved reads merge approvals from it.
#
# json_str reads the first "action", "url", "collection" or "out_dir" anywhere in the hook
# input, so a call that carries any of those keys twice (a document with a field of that
# name) is refused: the guard could be reading the document's value instead of the call's.

# True when the key appears at most once in the hook input.
key_once() {
  local re="\"$1\"[[:space:]]*:" rest=$input n=0
  while [[ $rest =~ $re ]]; do
    n=$((n + 1))
    [ "$n" -gt 1 ] && return 1
    rest=${rest#*"${BASH_REMATCH[0]}"}
  done
  return 0
}

check_artifact_data() {
  local k act aurl coll out page
  for k in action url collection out_dir; do
    key_once "$k" || deny "this ArtifactData call names \"$k\" more than once, so it can't be checked. Inbox items never use a field called action, url, collection or out_dir"
  done
  json_str action
  act=$REPLY
  json_str url
  aurl=$REPLY
  json_str collection
  coll=$REPLY
  json_str out_dir
  out=$REPLY
  . "$(dirname "$0")/lib.sh"
  page=$(config_value inbox_page "")
  [ -n "$page" ] || deny "no inbox page is set up (inbox_page in config.md), so a run uses INBOX.md only"
  [ "$aurl" = "$page" ] || deny "a run may only read or write its own inbox page, the inbox_page in config.md"
  if [ -n "$out" ]; then
    norm "$out"
    case "$act" in get | list | query) ;; *) deny "out_dir is only for reading answers" ;; esac
    [ "$coll" = answers ] || deny "only the answers collection is saved to disk; read items without out_dir"
    [[ $REPLY == "$home_n/page-answers/$session" ]] || deny "answers are saved only to $home_n/page-answers/$session"
    return 0
  fi
  case "$act" in
    get | list | query) return 0 ;;
    set | update | str_replace | delete)
      [ "$coll" = items ] || deny "a run writes only the items collection. Answers are the user's taps and are never written, changed or deleted by a run"
      return 0
      ;;
    batch) deny "write inbox items one at a time; a batch can't be checked" ;;
    *) deny "a run doesn't use ArtifactData ${act:-with no action}" ;;
  esac
}

# --- the inbox page through the claude-artifacts tools --------------------------------------

# Since December 2026 Claude Code also reaches the page through mcp__claude-artifacts__* tools.
# The rule is the one above: a run reads its own page and writes the page's items one document
# at a time. Every other tool on that server (publishing, declaring a page's access rules,
# editing, deleting, comments, pins, watches, uploads, copies) is refused, and so is any call
# on another artifact. The page is named by `slug`, its URL (inbox_page) or its id
# (inbox_page_id in config.md). read_file is refused too: given `paths`, it saves the files.
#
# These tools save nothing to disk, so a page approval read with them can't let a merge through; the
# user ticks Merge in INBOX.md instead.
#
# As with ArtifactData, the guard reads the first "slug", "path" or "op" in the input, so a
# call that names one twice is refused. Reads may name "op" more than once (db_query filters).
# Keys are matched as written: Claude Code parses the call and serialises it again before the
# hook sees it, so an escaped key ("slug") arrives spelled out and a repeated key arrives
# once. check_artifact_data relies on the same.
#
# A db_write's ops must be a real list of objects. Sent as text, or with an element that is
# text, its op and path would sit behind escaped quotes where these checks don't look, with
# decoys at the top level checked in their place; a server that parses that text would write
# what the guard never saw. So "ops" must open with [{, and no key named slug, ops, op or path
# may appear inside a text value, at any depth of escaping. The op and the path are compared
# with their case, as the server reads them.
check_artifact_tools() {
  local name=${tool#mcp__claude?artifacts__} slug page pid
  local ops_list='"ops"[[:space:]]*:[[:space:]]*\[[[:space:]]*[{]'
  local escaped_key='\\+"(slug|ops|op|path)\\+"'
  case "$name" in
    db_get | db_list | db_query | db_rules_get | get_artifact | read_artifact | list_files | db_write | db_str_replace) ;;
    *) deny "a burn run doesn't use $name. It reads its inbox page and writes the page's items, and does nothing else on claude.ai" ;;
  esac
  key_once slug || deny "this $name call names \"slug\" more than once, so it can't be checked. Inbox items never use a field called slug"
  json_str slug
  slug=$REPLY
  . "$(dirname "$0")/lib.sh"
  page=$(config_value inbox_page "")
  pid=$(config_value inbox_page_id "")
  [ -n "$page" ] || deny "no inbox page is set up (inbox_page in config.md), so a run uses INBOX.md only"
  if [ -z "$slug" ] || { [ "$slug" != "$page" ] && { [ -z "$pid" ] || [ "$slug" != "$pid" ]; }; }; then
    deny "a run may only read or write its own inbox page, the inbox_page (or inbox_page_id) in config.md"
  fi
  case "$name" in
    db_write)
      key_once ops || deny "this db_write names \"ops\" more than once, so it can't be checked. Inbox items never use a field called ops"
      [[ $input =~ $ops_list ]] || deny "a db_write's ops must be a list holding one write, [{...}], not text"
      [[ $input =~ $escaped_key ]] &&
        deny "this db_write quotes slug, ops, op or path inside a text value, which can't be checked. Write those words without double quotes on a card"
      key_once op || deny "write inbox items one at a time: this db_write names \"op\" more than once. Inbox items never use a field called op"
      json_str op
      shopt -u nocasematch
      case "$REPLY" in
        set | merge | update | delete) ;;
        *) deny "a run doesn't use db_write ${REPLY:-with no op}" ;;
      esac
      shopt -s nocasematch
      ;;
    db_str_replace) ;;
    *) return 0 ;;
  esac
  key_once path || deny "write inbox items one at a time: this $name names \"path\" more than once. Inbox items never use a field called path"
  json_str path
  shopt -u nocasematch
  [[ $REPLY =~ ^items/[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] ||
    deny "a run writes only the items collection (items/<id>). Answers are the user's taps and are never written, changed or deleted by a run"
  shopt -s nocasematch
  return 0
}

# --- connector tools the user allowed -------------------------------------------------------

# guard-allow-mcp.txt, one entry per line:
#   tool              every call of that tool
#   tool field=value  only calls whose input has exactly that value in that field, such as one
#                     document's id. Name a field the tool requires.
# The field may appear once in the whole input, counting nested objects and other spellings
# (document_id, DOCUMENTID): the guard reads the first match, so with two of them it could be
# reading a value the tool ignores. A line in any other form allows nothing. Sets scoped=1 when
# the tool is listed for some values only, so the refusal can say so.
mcp_allowed() {
  local list="$home/guard-allow-mcp.txt" line key want re='^([A-Za-z_][A-Za-z0-9_]*)=([^[:space:]]+)$'
  local input=${input#*\"tool_input\"} whole
  scoped=0
  [ -f "$list" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    [ "$line" = "$tool" ] && return 0
    [[ $line == "$tool "* ]] || continue
    scoped=1
    [[ ${line#"$tool "} =~ $re ]] || continue
    key=${BASH_REMATCH[1]}
    want=${BASH_REMATCH[2]}
    json_str "$key"
    [ "$REPLY" = "$want" ] || continue
    whole=$input
    input=$(printf '%s' "$input" | tr -d '_' | tr '[:upper:]' '[:lower:]')
    key_once "$(printf '%s' "$key" | tr -d '_' | tr '[:upper:]' '[:lower:]')" && return 0
    input=$whole
  done <"$list"
  return 1
}

# --- dispatch -----------------------------------------------------------------------------

# Does the call carry shell text in a field of its own? For tools with no rules here.
carries_command() {
  local re='"(command|commands|cmd)"[[:space:]]*:'
  [[ ${input#*\"tool_input\"} =~ $re ]]
}

case "$tool" in
  Bash | PowerShell | Monitor) check_shell ;;
  Read | Edit | Write | MultiEdit | NotebookEdit | Grep | Glob) check_file_tool ;;
  AskUserQuestion | ExitPlanMode)
    deny "the user is away. Write the question into INBOX.md as a card with options and a recommendation, then carry on with other work" ;;
  PushNotification)
    deny "a run sends no notification while it works. If the user asked for one, send it after stop.sh has printed STOPPED" ;;
  ArtifactData) check_artifact_data ;;
  mcp__claude-artifacts__* | mcp__claude_artifacts__*) check_artifact_tools ;;
  SendMessage | RemoteTrigger | CronCreate | CronDelete | Artifact | ArtifactComments | DesignSync)
    deny "$tool acts outside this machine or schedules more work; a burn run only changes local repos and pushes burn/ branches" ;;
  ScheduleWakeup)
    # It types its prompt into the session later on, when this run may be over. \u0042 is a B.
    re='burn[^a-z]+it[^a-z]+all|(^|[^\])(\\\\)*\\u00[0-7]'
    [[ $input =~ $re ]] && deny "only the user types BURN IT ALL; a run never does, now or later" ;;
  mcp__*)
    mcp_allowed && exit 0
    [ "$scoped" = 1 ] && deny "guard-allow-mcp.txt allows $tool for named values only, and this call isn't one of them"
    # Every other connector tool is refused, reads included. Judging a tool by the words in its name lets
    # through a verb nobody listed, and a read can bring in private data or text that carries instructions.
    deny "$tool is a connector tool, and a burn run uses none unless the user lists it by name in guard-allow-mcp.txt"
    ;;
  # Monitor ran shell commands with no check at all until it was named above. The next such tool
  # is refused until someone has looked at how it runs them.
  *) carries_command && deny "$tool takes a command, and the guard has no rules for this tool. Use Bash" ;;
esac
exit 0

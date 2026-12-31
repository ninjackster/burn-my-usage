# Test results kept with a branch, in <burn home>/evidence/<repo>/. Source it after lib.sh.
#   <branch>-<commit>.run      written by evidence.sh in a run: the tests, in the item's worktree
#   <branch>-<commit>.verify   written by ./burn verify for the user: the same, in a fresh copy
# The name holds the commit, so a result never stands for a later one.

evidence_file() { # repository name, branch, commit, kind
  local b=${2#burn/}
  printf '%s/evidence/%s/%s-%s.%s\n' "$BMU_HOME" "$1" "$(printf '%s' "$b" | tr '/' '-')" "$(printf '%.12s' "$3")" "$4"
}

# The command that runs a repository's tests: the user's "test <repo>:" line in config.md, else
# what the folder shows. Nothing when there is none.
test_command() { # folder, repository name
  local c
  c=$(config_value "test $2" "")
  if [ -n "$c" ]; then printf '%s\n' "$c"; return 0; fi
  if [ -f "$1/package.json" ] && grep -Eq '"test"[[:space:]]*:' "$1/package.json" &&
    ! grep -q 'no test specified' "$1/package.json"; then
    echo 'npm test'
  elif ls "$1"/tests/test_*.py >/dev/null 2>&1; then
    if [ -x "$1/.venv/bin/python" ]; then echo '.venv/bin/python -m unittest discover tests'
    else echo 'python3 -m unittest discover tests'; fi
  fi
}

# The counts a test runner printed last: node's "pass 12", or unittest's "Ran 12 tests".
test_counts() { # file
  LC_ALL=C sed -E "s/$(printf '\033')\[[0-9;]*m//g" "$1" | LC_ALL=C awk '
    /^[^A-Za-z0-9]*(pass|fail|skipped) [0-9]+$/ { v[$(NF-1)] = $NF }
    /^Ran [0-9]+ tests? in/ { ran = $2 }
    END {
      if ("pass" in v) { printf "%d passed, %d failed", v["pass"], v["fail"]; if (v["skipped"] > 0) printf ", %d skipped", v["skipped"] }
      else if (ran != "") printf "%d ran", ran
    }'
}

evidence_field() { sed -n "s/^$2: //p" "$1" | head -n 1; } # file, field

# One line on what is known about a branch's tests, for report and review.
evidence_line() { # repository name, branch, commit
  local v r
  v=$(evidence_file "$1" "$2" "$3" verify)
  r=$(evidence_file "$1" "$2" "$3" run)
  if [ -f "$v" ]; then
    printf 'verified: %s' "$(evidence_field "$v" result)"
    [ -z "$(evidence_field "$v" counts)" ] || printf ' (%s)' "$(evidence_field "$v" counts)"
    [ -z "$(evidence_field "$v" old-code)" ] || printf '; %s' "$(evidence_field "$v" old-code)"
  elif [ -f "$r" ]; then
    printf 'the run says: %s' "$(evidence_field "$r" result)"
    [ -z "$(evidence_field "$r" counts)" ] || printf ' (%s)' "$(evidence_field "$r" counts)"
    printf '. To check it yourself: burn verify %s' "$1"
  else
    printf 'no saved test result for this commit. To run the tests: burn verify %s' "$1"
  fi
}

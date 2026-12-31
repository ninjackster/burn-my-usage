# Shared by ./burn and the scripts only the user runs (verify.sh, review.sh). Source it after
# lib.sh; don't run it. Works on bash 3.2.

# Every repository under roots.txt, as deep as repo-check.sh looks.
repos() {
  local root r
  read_roots | while IFS= read -r root; do
    [ -d "$root" ] || continue
    if [ -e "$root/.git" ]; then
      printf '%s\n' "$root"
    else
      (cd "$root" && find . -mindepth 2 -maxdepth 3 -name .git -not -path '*/node_modules/*' \
        -not -path '*/vendor/*' -not -path '*/.*/.git' 2>/dev/null) | sed 's|/\.git$||; s|^\./||' | sort |
        while IFS= read -r r; do printf '%s/%s\n' "$root" "$r"; done
    fi
  done
}
# extra_write in config.md: more folders a run's commands may write to, for tools that insist on
# their own (Swift needs the Mac's temporary folder). Absolute paths only, never the root, the home
# folder or anything above it.
extra_write() {
  local p h
  h=$(cd "$HOME" 2>/dev/null && pwd -P) || h=$HOME
  config_value extra_write "" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | while IFS= read -r p; do
    case "$p" in /*) ;; *) continue ;; esac
    p=$(cd "$p" 2>/dev/null && pwd -P) || continue
    case "$HOME/ $h/" in *"$p/"*) case "$HOME/" in "${p%/}/"*) continue ;; esac; case "$h/" in "${p%/}/"*) continue ;; esac ;; esac
    [ "$p" = / ] || printf '%s\n' "$p"
  done
}
repo_named() { # folder name -> its path
  local r
  while IFS= read -r r; do
    [ "${r##*/}" = "$1" ] && { printf '%s\n' "$r"; return 0; }
  done < <(repos)
  return 1
}

# What a run writes is shown as text: no control characters reach the terminal.
plain() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }

# The default branch, here and on the remote: work merged into either isn't waiting.
default_refs() { # repository -> full ref names, one per line
  local g b
  g=$(git -C "$1" symbolic-ref -q refs/remotes/origin/HEAD)
  b=${g#refs/remotes/origin/}
  if [ -z "$b" ]; then
    for b in main master; do git -C "$1" show-ref -q --verify "refs/heads/$b" && break; done
  fi
  for b in "refs/heads/$b" "$g"; do
    [ -n "$b" ] && git -C "$1" show-ref -q --verify "$b" && printf '%s\n' "$b"
  done
}
merged() { # repository, branch, refs -> is the branch in one of them?
  local ref
  while IFS= read -r ref; do
    [ -n "$ref" ] && git -C "$1" merge-base --is-ancestor "refs/heads/$2" "$ref" 2>/dev/null && return 0
  done <<<"$3"
  return 1
}
waiting() { # repository -> its burn/ branches that aren't merged, newest first
  local refs b
  refs=$(default_refs "$1")
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    b=${b#refs/heads/}
    case "$b" in burn/proof-*) continue ;; esac
    merged "$1" "$b" "$refs" || printf '%s\n' "$b"
  done < <(git -C "$1" for-each-ref --sort=-committerdate --format='%(refname)' refs/heads/burn/)
}

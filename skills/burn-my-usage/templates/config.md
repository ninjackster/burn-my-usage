# burn-my-usage config

Every run reads this. Edit it freely; a run never changes it (the guard refuses).

## Settings

- roots:                 # folders that hold your repos, comma-separated
- stop_at: 90                   # stop at this % of the weekly limit, your own use included
- stop_by:                      # finish by this 24-hour time (02:30), so tasks after it have usage left; empty: no limit
- default_mode: run             # run, or until-limit: no stop line, Claude Code's limit ends it (extra usage off)
- push_branches: never        # private (only to private GitHub repos), all, or never
- max_open_branches: 3          # per repo: no new branch while this many await your answer
- require_guard: yes            # yes: if the guard isn't running, a run only writes briefs
- codex_bash:                   # Windows Codex package: absolute installed Git Bash path; BMU_BASH overrides it
- inbox_page:                   # your private inbox page on claude.ai, set by /burn-my-usage setup; empty: INBOX.md only
- inbox_page_id:                # that page's slug (a UUID), for the claude-artifacts tools; set by setup
- ideas: yes                    # finish an emptied queue with a batch of ideas in ideas.md
- allow_binary:                 # file types a commit may add unscanned (png, webp); empty: none
- issues: off                   # on: also work open issues with burn_label, by you or trusted authors
- burn_label: burn-ok
- trusted_issue_authors:        # GitHub logins besides your own, comma-separated

## Sessions started with ./burn

- model:                        # empty: your default
- allowed_hosts: github.com, registry.npmjs.org, pypi.org, files.pythonhosted.org   # all that commands may reach
- extra_write:                 # more folders commands may write to, absolute and comma-separated; empty: none
- web_fetch: no                 # yes: a run may open web pages, which can carry instructions and take data out
- user_settings: no             # yes: load your own Claude Code settings, hooks and plugins as well

## Tests

Runs and `./burn verify` use a repo's own `npm test`, or unittest for a `tests/` folder of Python
files. For any other repo, add a line: `- test <repo folder name>: <command>`.

## Repos

Tiers decide where usage goes first. A repo not listed counts as `normal` if it has had a
commit in the last 60 days, else `low`. `skip` repos are never touched.

- high:
- low:
- skip:

## Notes for the run

Anything else a run should know: how to run a repo's tests, things to leave alone, your
conventions.

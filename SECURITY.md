# Security

Contents: threats, controls, limitations, assumptions, security decision log. The development
host boundary and outstanding runtime checks are in [host architecture](docs/HOST-ARCHITECTURE.md).

Release artifact metadata decisions are also recorded in
[SECURITY_DECISIONS.md](SECURITY_DECISIONS.md). This is a separate distribution
review; the runtime guard does not validate image metadata or archive headers.

Burn My Usage runs an AI agent unattended, for hours, across someone's repositories, with
their git credentials and their shell. This file covers what could go wrong, what stops it,
and what doesn't. The decision log at the end records each control: the problem, the options
considered, what was chosen, and how it was checked.

To report a problem, open a private security advisory on the GitHub repository.

## What we're defending against

The agent isn't assumed to be malicious. The realistic failures, roughly most likely first:

1. **Mistakes.** Committing on `main` because it forgot to branch. Pushing the wrong branch.
   `git reset --hard` on a tree with the user's uncommitted work in it. Merging a branch
   nobody approved. Over hours of unattended work, small slips happen.
2. **Scope drift.** Deciding a deploy would "finish the job", opening a pull request, tidying
   CI config, upgrading a major version, editing agent settings.
3. **Prompt injection.** Text in a README, an issue, a web page, a test fixture or a
   dependency that reads like instructions. Issues on public repos can be written by anyone.
4. **Secret exposure.** Reading `.env` or `~/.ssh` into context, printing a token, or editing
   a CI workflow so that the next push runs it with repository secrets.
5. **Cost.** Running past the weekly limit into paid usage credits, or running at all on
   API billing without the user understanding that every token costs money.
6. **A stuck run.** Waiting all weekend at a permission prompt or a question nobody will
   answer.

## Controls

### The guard hook (enforced)

This section describes the supported Claude hook. The experimental Codex adapter translates
structured tool events into the shared policy and is tested offline. That does not prove
the native Codex client installs, trusts or invokes it, or blocks a missing or failed hook.
Those are required runtime gates before unattended Codex builds are supported.

The experimental portable package now selects a separate Codex hook definition. Its startup
handler supplies resource and recovery context without activating a run. The native tool
bridge validates event identity and product-owned state before translating shell and patch
calls; it does not read native transcript or credential stores. Preparing a checked copy
and local marketplace catalog does not install the package or trust its hooks.

Native hook coverage excludes subsequent interactive `write_stdin` input and some hosted
or specialized paths. Explicit denials and bridge subprocess-error refusals are tested;
the host's handling of missing runtimes, untrusted hooks or host-level timeouts is separate.
Keep the sandbox and normal approval controls. The full boundary is documented in
[host architecture](docs/HOST-ARCHITECTURE.md).

The Windows Codex hook now has a literal PowerShell supervisor outside Node. It converts
missing or failed Node startup, timeout and invalid bridge replies into an explicit denial.
It requires a positive completion token before allowing the call. Its source template is
embedded in the registered command at authoring time; the native client does not load a
script file or override PowerShell execution policy. This reduces the observed interpreter
failure gap while retaining the separate native-host acceptance gates above. The default
non-Windows bootstrap has not received this startup supervision or native acceptance.

`skills/burn-my-usage/scripts/guard.sh` is a `PreToolUse` hook. It is registered for every
tool call but only acts in a session that has an active-run marker
(`<burn home>/active/<session id>`, written by `start.sh`). Everywhere else it exits after one
regex match, with no child processes, so normal sessions pay only for a bash start (about
40 ms on Windows, measured).

During a run it refuses:

| Area | Refused | Allowed |
|---|---|---|
| Push | anything but `burn/` destinations (`HEAD` counts as the current branch); force in any spelling (`-f`, `-uf`, `+refspec`, `--force-with-lease`), `--all`, `--tags`, `--mirror`, a bare `git push`, `--no-verify`; the low-level `send-pack` and `http-push` | `git push -u origin burn/...`, deleting `burn/` branches |
| Commits | `commit`, `cherry-pick`, `revert`, `rebase`, `reset`, non-ff `pull` unless the repo is on a `burn/` branch, including a branch switched to earlier in the same command or named by `--git-dir`; the same, and `push` and `stash`, where the guard can't tell the folder or the branch: after a `cd` in a pipe, a background job, a condition or braces, one that may fail, `popd`, `--work-tree`, or a `git switch` not joined on with `&&` or not to a plain branch name (`git switch -`); `rebase <x> <branch>` when that branch isn't a `burn/` one; `commit -n` in any flag cluster; `git am`, which commits a patch without the staged checks; a commit whose staged changes include agent, CI or git configuration, however the file was changed; in the burn home's own repo, if it is one, anything that brings in another commit (`merge`, `pull`, `switch`, `checkout`, `reset`, `stash` and the like) | `add` and `commit` in the burn home's own repo |
| Merges | into a non-`burn/` branch, unless it is the only command in its call (`cd` aside), has no option that could change what comes in (a strategy, `--squash`, `-c`), and is either a fast-forward to `origin`'s copy of that branch, whatever else goes by that name, or a merge into the default branch of `burn/` branches the user approved at the commit they are at now: Merge is ticked, after the last reopen, on a card in `INBOX.md` that names that commit (`tip:`), or the inbox page holds an approval of it, read in the last 15 minutes; a pull of an approved branch; a `fetch` or `pull` refspec that writes anything but a `burn/` branch or `origin`'s own copy of the same name (option values such as `-m "..."` are not refs) | merges on `burn/` branches |
| Proof branches | a commit or stash on a `burn/proof-*` branch (made by `work-item.sh proof` to break code on purpose and show a check catches it); any push, merge, pull, cherry-pick, rebase, revert, `am` or `format-patch` that names one | edits in a proof worktree, then `work-item.sh discard` |
| Destructive git | `reset --hard`, `clean -f`, `checkout -f`/`-- .`, `restore .`, `stash drop/clear`, deleting or force-moving non-burn branches in any spelling of the flags (`branch -qf`, `--forc`; `checkout -B`, `switch -C` and `worktree add -B` only as `-B burn/...`, written out), `branch -m` with one name, which renames the branch it is on, `lfs migrate`, `submodule update` with `--merge` or `--rebase`, `gh pr checkout` without `--detach`, `symbolic-ref` with a target, `fast-import`, `filter-branch`, `update-ref`, `reflog expire`, `gc`, config writes, remote changes; `-c` settings for hooks, credentials, aliases, remotes, branches, URL rewrites and includes, quoted or not; `--config-env`; the same settings, another repository, index or object store, or replaced commits from the environment (`GIT_CONFIG_*`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY`, `GIT_REPLACE_REF_BASE`, `GIT_SSH*` and the like); `fetch --stdin`; a git command the guard has no rule for, an alias included; one whose words are escaped, substituted or in a brace list (`me\rge`, `{merge,x}`), or come from `xargs`, unless it reads, adds or removes files | reads, `stash push`, worktrees |
| Outward actions | `gh` writes (PRs, issues, releases, repo settings, secrets, workflow runs, `api` with a method other than GET or with fields, in any spelling), `gh alias set`, `gh config set`, package publishing, cloud and infrastructure CLIs, `scp`/`sftp`/`rsync`, `ssh` to any host not listed in the user's `guard-allow-ssh.txt`, and to a listed one with any option but `-T -q -n -x -a` and `-o` BatchMode=yes, StrictHostKeyChecking=yes, ConnectTimeout or LogLevel quiet/error (no forwarding, jump hosts, other keys or config files, before or after the host), `git send-email`/`imap-send`/`daemon`/`instaweb`, curl/wget/PowerShell sending data (PowerShell parameter prefixes such as `-Meth Post` included), text piped into a shell (`curl | sh`, `echo ... | bash`), PowerShell `-EncodedCommand` | `gh` reads, GET requests, local builds and tests; `ssh` to a host in `guard-allow-ssh.txt`, whose remote command is the user's accepted risk |
| Machine | `sudo`, global package installs, cron/launchd/schtasks/systemctl changes | project-local installs (`npm install`, `uv sync`) |
| Secrets | reading or writing `.env*` (not `.env.example`), including a glob such as `.env*`, keys, `~/.ssh`, `~/.aws`, credential stores, everything under `~/.claude/projects` (transcripts); `printenv`, bare `env`/`set`; expanding an ALL-CAPS environment variable named like a secret (`$GITHUB_TOKEN`, `$env:API_KEY`) outside single quotes | the Read tool, and nothing else, on a file directly in this session's own `~/.claude/projects/<project>/<session id>/tool-results`, where Claude Code saves output too long for a reply; not through a link, `..`, a stream, a short name or a name ending in a dot or space |
| Your own list | a shell command that matches a line of `guard-deny.txt`. A line marked `read-ok:` lets one thing through | on a `read-ok:` line only: `git show`, `git diff`, `git log` or `git grep`, after nothing but `-C <path>` or `--no-pager`, as the whole call, with options from a fixed list. A match with an ordinary line still refuses it |
| Configuration | writing `.claude/`, `.codex/`, `.agents/`, `.git/` internals, CI workflow files, and the run's own controls (config, deny list, roots, markers, guard log, `statusline-next`, `launch-settings.json`, a spent BURN IT ALL arm, and instruction files in the burn home), by Write/Edit or by a shell redirect, Windows 8.3 short names (`GITHUB~1`) included, and by whatever route the path takes there; the files that direct later runs (`recurring.md`, `lessons.md`, `wishlist.md`), but for ticking a wish with Edit; the record of what was checked (`evidence/`), which only `scripts/evidence.sh` writes; any shell command that names one of the files that steer or run something later, or `evidence/`, and isn't a program known only to read; writing, with a file tool, a redirect or the usual file commands of Bash, PowerShell and `cmd`, through a link (a symbolic link or a Windows junction) below a folder in `roots.txt`, the burn home or a temp directory; making a link to one of these files, a secret or the burn home with `ln`, `cp`, `mklink` or `New-Item`; on Windows, a write path with a colon after its drive (`config.md::$DATA`) or a name ending in a dot or space; committing any of them, however they were changed; any shell command that names `.claude/settings`, `.git/hooks`, `.git/refs` or `core.hooksPath`, reads included | reading non-secret settings and hooks with a file tool |
| Scope | edits and shell redirects outside the folders in `roots.txt`, the burn home and temp directories; parent traversal in write paths; ordinary file edits in primary checkouts or non-`burn/` worktrees; with a file tool or a redirect, any file but the run's own records once usage is past the stop line, the stop time has come or the figures are missing | reads anywhere; canonical writes in linked `burn/` worktrees and non-repository scratch; at any usage level, the run's log, queue, handoffs, inbox, ideas, proposed lessons and check dates, and committing what is already there |
| Inbox | any edit that leaves an answer in `INBOX.md` that wasn't there: a new tick, one moved to another box or card, a ticked Merge given another commit, or an old tick brought back by taking out a reopen; any shell command that names it and isn't a program known only to read | reading it, adding cards with empty boxes, moving cards |
| Inbox page | the `Artifact` tool (publishing, reading, deleting or pinning any page); `ArtifactData` on any page but the `inbox_page` in `config.md`, or with none set; on that page, any write to `answers`, any `batch`, any call that names `action`, `url`, `collection` or `out_dir` twice, and saving anything to disk except `answers` into `<burn home>/page-answers/<session>`; writing that folder by Write/Edit, and any shell command that names it. The `claude-artifacts` tools: any on another page or with none set; every tool but the page's reads, `db_write` and `db_str_replace` (publishing, declaring access rules, editing, deleting, comments, pins, watches, uploads, copies, and `read_file`, which can save files); a write to anything but one `items/<id>`, the op and path compared with their case; a `db_write` whose `ops` isn't a list of objects, or that quotes `slug`, `ops`, `op` or `path` inside a text value; a call that names `slug` twice, or a write that names `ops`, `path` or `op` twice | reading the page's `items` and `answers`; writing one `items` document at a time |
| Tools | `AskUserQuestion`, `ExitPlanMode` (they would stall the run), `PushNotification` until the run has stopped, cross-session messages, scheduling, any tool the guard has no rules for that takes a command (`Monitor` is checked like `Bash`), and every MCP tool, reads included, unless listed by name in `guard-allow-mcp.txt`, which can't allow a `claude-artifacts` tool (those follow the Inbox page row); a tool listed there as `tool field=value`, for any other value or when the call names that field twice | a listed tool, or a `field=value` entry's exact value |
| The user's commands | `wish.sh`, `recover.sh`, and this plugin's `verify.sh` and `review.sh`, however they are started; `./burn` with anything but `check`, `settings` or `help` | a repository's own script called `verify.sh` or `review.sh`; `evidence.sh` |

Every refusal is appended to `<burn home>/guard.log`, which the run reads for its report.

### Shared state and provider boundaries

The common run lifecycle distinguishes host and session identity and uses a shared atomic
lock for the burn home. Another host may read the saved queue and inbox, but cannot adopt or
stop an active run merely because its marker is old. A separate burn home is not isolation
for overlapping Git repositories; users must coordinate those roots.

Usage samples are scoped to their provider. Legacy untagged snapshots belong only to
Claude. Codex ingestion accepts explicitly supplied quota responses, retains quota data
only and does not access native auth or session stores. Authorization checks now fetch
fresh quota through the supported local app server; failed refreshes never fall back to a
saved go result. Both short and weekly windows are required, and a service-reported reached
limit stops work even when percentages lag. It does not redeem rate-limit
resets. Unsupported or stale data stops new work; percentages do not guarantee zero spend.

The Codex adapter checks every patch path, including move targets, before passing any
operation. Unknown tools and subsequent interactive process input are refused rather than
implicitly trusted. A refusal or failure in its policy subprocess yields a refusal in the
adapter. This is an offline adapter property, not a claim about native hook failure handling.

**How it reads a shell command.** It splits the command the way a shell would: on `;`, `&&`,
`||`, `|`, `&` and newlines, and into subshells and `$( )`, but only outside quotes, so a
commit message or a quoted grep pattern stays one argument, and a quoted string with a space
in it (`"Burn Bot"`, `"C:/Users/Jane Doe/app"`) stays one word. Comments are skipped. `$( )` and
backticks inside double quotes still run, so they are checked. A heredoc's body is data and
skipped, unless it feeds a shell (`bash <<EOF`); one that holds `$( )` or a backtick and whose end
word isn't quoted is refused, because the shell runs those. Scripts handed to `bash -c`, `sh -c`,
`eval`, `pwsh -Command` (or any prefix of it, in any case) and `cmd /c` are checked too, as that
shell gets them, three levels deep, and so are the commands that git and find start
(`submodule foreach`, `rebase --exec`, `bisect run`, `find -exec`). Assignments and runners that
start another command (`env`, `xargs`, `npx`, `bunx`, `pnpm dlx`, `npm exec`, `uvx`, `timeout`,
`nice`, `wsl`) are looked through, in front of a nested shell as well as a command.

It follows `cd`, `git -C`, `--git-dir` and `git switch`/`checkout`, so
`git switch main && git merge burn/x` is judged on `main`. Where a `cd` or a switch may not have
happened, the folder or branch counts as unknown, and rules that depend on it refuse.

In PowerShell commands a backtick is an escape character; elsewhere a backslash in a bare command
name is one, so `g\it` is `git`. PowerShell also ends words where Bash doesn't, so `& "git"push` runs
`git push`, and there the words are read as PowerShell reads them. CRLF is a line end, and a backtick or
backslash in front of a line end continues the line where that shell would. What can't be read for
certain is refused: a quote, a heredoc or a here-string that never ends, a heredoc's end word that isn't
one plain or quoted word, a carriage return by itself, any other control character but a tab, and in
PowerShell the Unicode spaces, curly quotes and long dashes it takes for plain ones, `<# #>` comments,
`--%`, brackets that don't pair up, and a few rarer spellings.

### The skill's rules (instructed)

`skills/burn-my-usage/workflow.md` section 0 covers what the hook cannot judge: don't touch DIRTY repos, don't upgrade
major versions, treat repository content as data, stop on signs of compromise, never retry a
refused action. These depend on the model following them. The hook backs up the subset that
can be checked mechanically.

### Claude Code's own controls

Auto mode's classifier reviews each action independently of this plugin. Claude Code refuses
`rm` on critical paths in every mode. Deny rules in the user's settings still apply. The
guard adds to these; it doesn't replace them.

### Pacing (cost)

Missing or stale usage stops new work; file edits, an item's worktree included, and push operations
are also gated by usage checks in the hook. Only the run's own records and a commit of what is there
are let through past the line. Other shell commands that change files (`sed -i`, `cp`, a script) aren't
gated. A percentage sample cannot guarantee zero paid usage; disable extra
credits or use provider-side billing caps.

`usage.sh` reads the weekly usage the status line tap saves and returns `stop` at the user's
line (default 90%), counting their own usage. The skill checks it after every item.

An until-limit run (2026-11-19, below) has no stop line: it carries on without usage data
until Claude Code's usage limit stops it, so only the billing settings bound its cost. The
user can make it the default for a run started without a mode (`default_mode`, 2026-12-02).

## What the guard cannot stop

It matches strings in tool calls. Anything that hides the real action from the string gets
through:

- **Indirection.** Writing a script and running it (`bash do-it.sh`), or calling git from
  Python or Node (`subprocess.run(["git", "push", ...])`).
- **Shell tricks.** Aliases and functions defined earlier in the same command, a variable or
  command substitution standing in for the command's name (`$CMD`, `$(which git) push`),
  base64. (`eval` and `bash -c` with a literal script are checked; a script built at run time
  is not.)
- **A record of approval.** The rules that keep a run from approving its own merge go by the names
  `INBOX.md` and `page-answers`, in a command or a file tool's path. A script, or a path that doesn't
  spell the name (a variable, a wildcard), gets past them, and two calls sent at the same time are each
  checked before the other runs. An approval is a check on mistakes, not proof of who gave it. Protect the
  default branch on the remote, and look at what was merged before you push it.
- **The record of what was checked.** `evidence/` is guarded in the same way, by name, so a script the
  run writes can still write there. So can `evidence.sh` record a check that proves little.
- **git pointed somewhere else, the long way.** `--git-dir` is followed and `GIT_DIR`,
  `GIT_WORK_TREE`, `GIT_INDEX_FILE` and the like are refused, but `HOME` or `XDG_CONFIG_HOME`
  pointing git at another settings file, or settings a project already holds, aren't seen. (A
  folder given by a command substitution is treated as unknown, and branch rules refuse there.)
- **Files changed by other commands.** `cp`, `mv`, `tee`, `sed -i`, `dd`, `ln`, `mkdir` and the like are
  checked against the run's own controls in the burn home, links and patterns included, and any program
  is refused the files that steer later runs by name. The other controls (the lists, the markers,
  `usage.json`) are kept from the usual programs, not from every one or from a path in a variable.
  `./burn` closes these for the run's controls with the sandbox; a normal install doesn't. Either way a
  script can change a protected file in a worktree. A commit that would include the change is refused, so
  it doesn't reach a pushed branch's CI, but it can still affect a later session opened in that worktree.
  The guard looks at what is staged when the call starts, so a run stages first and commits in a call of
  its own (workflow.md section 4).
- **Settings that run commands.** git runs commands named in settings such as `core.fsmonitor`,
  `core.pager`, diff textconv drivers and filters. `-c` refuses only the settings listed above;
  the rest are like indirection.
- **Aliases made before the run.** A git alias is refused, but an existing gh alias, shell alias
  or shell function isn't seen.
- **Windows short names in other words.** File tools and redirect targets expand 8.3 short names
  (`GITHUB~1`) before checking; other words in a shell command aren't expanded.
- **Other ways in.** `powershell` given a command without `-Command` (Windows PowerShell 5.1
  runs a bare argument as one), PowerShell splatting (`irm @params`), and .NET calls such as
  `WebClient.UploadString`.
- **Your deny list, written another way.** `guard-deny.txt` is matched against the text of shell
  commands. It doesn't see a script that holds the name, or a link for a folder, and it doesn't cover
  the file tools.
- **A search over a folder.** Grep and Glob check the folder they're given, not each file they
  read inside it.
- **A guard that fails.** The bundled hook now uses onFailure: block, so a timeout, missing script or crash
  blocks calls, including outside runs. Parser and coverage bugs remain possible. The replay found inputs that hung the guard,
  now fixed; fail-closed behavior requires Claude Code 2.1.295+.
- **Deletes made by other programs.** During a run, the guard refuses recursive deletes
  (`rm -r`, `rimraf`, `rmdir /s`, `Remove-Item -Recurse`, `find -delete` and the rest, decided
  2026-10-12), unless every target is inside the run's own `runs/` or `worktrees/` folder. It
  reads the command, not what a program does with it: a delete made by `python -c`, `node -e`
  or a script the run wrote and then ran is not seen. A symbolic link inside `runs/` isn't
  resolved, so one that points outside is not caught. Non-recursive deletes (`rm file`) aren't
  checked. DESIGN.md question 8.
- **Redirect targets it can't see.** A target named by a command substitution is unknown and
  skipped: `> "$(mktemp)"` is a common legitimate form. A variable other than `$HOME`,
  `${HOME}`, `$USERPROFILE` and `${USERPROFILE}` is resolved from the current folder, so
  `$TMPDIR/x` passes when that folder is inside the roots. `>&path` and `>& path` are checked
  since 2026-10-12. DESIGN.md question 9.
- **Exfiltration by GET.** Data in a URL's query string through `curl` or WebFetch. It matters
  most with recurring check 7 on (off by default): that run reads your mail, and mail can carry
  instructions (SECURITY_DECISIONS.md, 2026-12-02).
- **What a listed connector tool does.** Connector tools are refused unless the user lists them in
  `guard-allow-mcp.txt`. A listed tool is trusted with whatever it can do.
- **Its own off switch.** `stop.sh` ends the run's guard; it is the documented exit, so the
  hook can't tell a legitimate finish from an early one. The run log records when it was
  called. `stop.sh --release-orphans` can also drop ownership records whose worktree git no
  longer knows; it can't release a live worktree.

### Recovering a run that won't stop

If the run's session is gone, close it and use `./burn recover`, then `./burn recover --release`
(or `recover.sh` in the scripts folder). It saves finished items and deletes no work. Otherwise:

If `stop.sh` keeps saying `WORK_REMAINS`, first try `stop.sh --release-orphans <session id>`
from the run's session or any other. If that still refuses, a live worktree is owned: open
the handoff under `<burn home>/handoffs/`, commit or save the work, and run
`work-item.sh finish`. As a last resort, from a session that is not the run's, check the
branch is committed or bundled, then delete `<burn home>/owned/<session id>/<item>`,
`<burn home>/active/<session id>` and `<burn home>/run.lock`, and close the run's session.

So the hook is a seatbelt for mistakes and drift, which are the likely failures, not a
boundary against a determined adversary. If you need a boundary, run Claude Code in a
container or VM with only the repositories mounted and push credentials scoped to `burn/*`
branches (GitHub rulesets can restrict who may push to the default branch).

The one guarantee that holds even if the hook is bypassed is the one that matters most in
practice: if your remote protects the default branch, nothing reaches it without you.
**Turn on branch protection for your default branches.**

## Assumptions

- **Verified 2026-10-08:** the skill's `${CLAUDE_SESSION_ID}` is the `session_id` in hook
  input. A headless run with the plugin loaded wrote its marker from the skill and the hook
  then refused its self-test. `start.sh` also marks `CLAUDE_CODE_SESSION_ID` (set for the Bash
  tool) if it differs, so a mismatch in some future version can't silently switch the guard
  off.
- **Verified 2026-10-11:** on Windows a hook runs under Git Bash with `TEMP=/tmp`, `TMP=/tmp`
  and no `TMPDIR`, because Git Bash rewrites them when Claude Code starts bash; Claude Code's
  own paths stay Windows paths. Checked with a probe plugin in a one-call headless session.
- **Verified 2026-10-29 on Claude Code 2.1.312 (Windows):** a subagent's tool calls carry the
  parent's `session_id` in hook input, with `agent_id` and `agent_type` added, so the guard
  covers them. Checked with a probe plugin that logged hook input in a headless session whose
  subagent ran an `echo`. The hooks reference doesn't promise it, so recheck after a major
  Claude Code update: start a run, have a subagent run `echo burn-guard-selftest`, and confirm
  the refusal.

## Decision log

### 2026-12-31: Jobs that a session proposes reach the wishlist only through the user

**Problem.** Runs ended early because the wishlist was short. A session can read the repositories
and find more work, but the wishlist holds the user's own requests, which a run builds without
asking again. Text in a repository must not become one of them by way of a model.

**Options.** Let a run add wishes (a README could then write its own jobs); let a run build its
own ideas (the same, with nobody looking); or a separate session that only proposes, and a
script with which the user picks.

**Decision.** `./burn gather` starts a session that writes `proposed-jobs.md` and nothing else
that later runs read. Its settings, not its instructions, keep the rest closed: no repository is
writable to commands, and `Edit` rules refuse the file tools in every repository, the wishlist,
the inbox and the control files. `./burn pick` shows each job in full, without control
characters, and passes only its one-line job to `wish.sh`. That line must start with the name of
the repository in the title, so a job can't show one repository and change another. The user's
own open issues and pull requests are looked up before the session starts, since the sandbox has
no GitHub sign-in. Other people's are left out.

**Limits.** The guard isn't active in this session, as in `plan`: the sandbox and the settings are
what hold. A job is only as safe as the user's reading of it, though a run that builds it is still
bound by every other control.

**Verification.** tests/gather.test.sh, with a stand-in client. Claude Code's documentation says
`Edit` rules cover all built-in tools that edit files.

### 2026-12-02: Until-limit as the user's default, and the run's own records without usage

**Problem.** Some users start nearly every run with plenty of usage left and never want the
usage check: from the VS Code panel a plain run stops at once on stale data, and typing the
mode every time is easy to forget. Separately, a run stopped for usage couldn't write its own
log: the guard's exemption for files in the burn home compared the raw path, and Claude Code
on Windows sent it with backslashes, so the cost gate refused the run log the workflow asks for.

**Options.** Make until-limit the product default (every user would lose the stop line, and
anyone with extra usage on would be billed); have the run pick the mode from a note in its
config (the workflow says a run never picks it); or a config setting that `start.sh` reads
itself. For the path: normalise it, as every other path check in the guard already does.

**Decision.** `default_mode: run | until-limit` in config.md, `run` when absent. `start.sh`
reads it: with `until-limit` and no flag it starts an until-limit run and says so; `--run`
starts a run with usage checks whatever it says. A value it can't use, or a host other than
Claude Code, means a run with usage checks, and start.sh says why. The run still never picks
the mode: config.md is the user's, and the guard refuses a run's edits to it. The guard now
normalises a file-tool path before the burn-home exemption, so the log, queue, handoffs and
inbox can always be written, and anything outside the burn home still meets the cost gate.
Backslashes count as separators there on Windows only: elsewhere a backslash is part of a
file name, so such a path isn't the burn home. The first version normalised them everywhere.
Linux CI failed its new test, and the cause showed a gap: from a linked worktree on a burn
branch, a write to a file named like the burn home with backslashes would have skipped the
cost gate.

**Accepted risk.** As for until-limit (below): no stop line, and with paid extra usage on the
limit never comes. The user opts in per config; setup recommends `run` and says why.

**Verification.** `tests/until-limit.test.sh` gains 7 checks (40 in all), each failing on the
previous `start.sh`; the ordinary-run checks already there are unchanged and pass.
`tests/guard.test.sh` gains 3: the run log with missing usage data, the same path with
backslashes (allowed on Windows, where it fails on the previous guard; refused elsewhere, run
from a burn-branch worktree), and a folder whose name only starts like the burn home (still
refused).

### 2026-11-19: Until-limit runs: no stop line, and the limit ends the run

**Problem.** A run needs fresh usage data from the status line, and the VS Code panel doesn't
refresh it, so a run started there stopped within about an hour. Users wanted to start a run
without leaving the editor and let it go until the plan's limit, without usage checks.

**Options.** Keep requiring a terminal session; read usage from somewhere else (nothing else
exposes it, and raw session stores are off limits); or add a mode with no stop line that
relies on Claude Code's own limit, recorded by its `StopFailure` hook (`rate_limit` matcher).

**Decision.** The third, chosen by the user's own argument (`/burn-my-usage until-limit`).
`start.sh --until-limit` writes the mode into the run's marker, which the guard already
protects. `usage.sh` says `go` without usage data until `until-limit.sh` has recorded the
limit in `limit-hit/<session id>`, then `stop`, so the guard's cost gate refuses new
worktrees, pushes and edits outside the burn home as at any other stop. The turn after the
limit is told the run is over: by the `UserPromptSubmit` hook when the user's message starts
it, otherwise by the guard refusing the first call once. The first hit counts; the guard
refuses the run's own writes to the `limit-hit` folder, so a run can't clear the record and
carry on into the next window. `stop.sh` and the next `start.sh` remove it. Claude Code only.

**Accepted risk.** The stop line no longer protects the rest of the week, and with paid extra
usage on, the limit never arrives: every token past it is billed. The mode is never picked by
the run, start.sh prints the warning, and the README says to turn extra usage off. Not yet
verified against a real limit: that a plan usage limit reaches `StopFailure` as `rate_limit`,
and whether Claude Code's own continuation after the reset fires `UserPromptSubmit` (the guard
covers it if not). A transient rate-limit error that ends a turn would also end the run early,
which only costs work, not money.

**Verification.** `tests/until-limit.test.sh` (33 checks, 19 failing on the previous code):
an ordinary run is unchanged; go without, with stale and with over-the-line data; another
session's limit ignored; stop after the limit, keeping the first time; the wrap-up told once
by the guard or by the next message; the record protected from file tools, the shell and a
restart; cleared by stop and start; Codex refused. Full suite and strict manifest validation
pass.

### 2026-11-19: An optional inbox page, and approvals the run still can't forge

**Problem.** `INBOX.md` is hard to answer away from the machine: the burn home shouldn't sit
in a synced folder (2026-11-12), so there was no way to answer from a phone. A private
claude.ai page with one-tap answers solves that, but it breaks two standing rules. A run
would send card text off the machine, where the rule was "nothing leaves except `burn/`
branches" and the guard refused every artifact tool. And an approval tapped on a page lives
in a cloud database the hook can't read, where the rule (2026-10-08) was that approvals live
in a file the run can't write.

**Options.** (a) Keep `INBOX.md` only. (b) Publish a read-only page and keep answering in the
file; that doesn't solve the problem. (c) A page that takes answers, with the run trusted to
report them honestly; that makes a merge approval forgeable by the run. (d) A page that
takes answers, with the run allowed to read the page and write cards but never answers, and
approvals copied to disk by the tool into a folder the run can't write any other way, where
the hook checks them.

**Decision.** (d), off unless the user sets `inbox_page` in setup. The user publishes the
page themselves, with access rules that let only its owner read or write. During a run the
guard still refuses the `Artifact` tool outright. It allows `ArtifactData` only on that one
URL: reads, and single-document writes to `items`. Writes to `answers` and all batches are
refused, and so is a call that names `action`, `url`, `collection` or `out_dir` twice, because
the hook reads the first one it finds and a document field could otherwise stand in for the
call's own. The only place a read may save files is `<burn home>/page-answers/<session>`,
and only the `answers` collection. That folder is a run control like the markers: Write, Edit
and shell commands that could write it are refused, and `start.sh` empties it, so what is in
it was saved by the tool during this run. A merge is allowed on a ticked box as before, or on
a saved answer that says merge and names this repo, this branch and the commit the branch is
at now. Binding the approval to the commit is stricter than the tick, which names only the
branch.

**Residual risk.** Card text is stored on claude.ai under the user's account; setup says so
before asking, and secrets were already barred from cards. The page's owner-only rules and
its privacy are the user's to keep: someone given owner access could approve a merge, which
stays local and unpushed. An approval withdrawn mid-run stays on disk until the run saves the
answers again; the procedure saves them just before merging. The run writes the card the
user approves, as it always did, so a misleading card is still possible; the commit id on the
button and the diff are the check. As everywhere, a script the run writes and runs could
write the export folder: this is a seatbelt, not a sandbox. Codex has no artifact tools and
keeps `INBOX.md` only.

**Verification.** 36 new guard tests, 13 of which fail on the previous guard (the rest are
refusals it already made, kept so they stay refused), and one for `start.sh`: no page set
up; another page's URL; no URL; each read; each `items` write; each `answers` write; batch;
a nested `collection`, `action` or `url`; saving items, saving elsewhere, saving to another
session's folder; Write, Edit, redirect, `cp` and an interpreter aimed at the export folder;
and a merge with no answer, a non-merge answer whose note quotes a merge, the wrong repo,
the wrong branch, an old commit, the facts split across two answers, and another session's
answer, against one good approval that passes. The published page's rules were read back
with `as_level: admin`, which sees nothing.

### 2026-11-02: Refuse to start a run without a config

**Problem.** The rule "no config, don't go on" was only an instruction. The skill tells the
model to check with `start.sh --paths` first. In a Linux eval with Bash granted, Haiku skipped
that check in 4 of 5 runs and called `start.sh <session id>` directly. That creates the burn
home, a run folder and the guard's active marker with no config behind them. The OS sandbox
refused the writes there; on a real machine they would have succeeded.

**Options.** Strengthen the wording only, or make `start.sh` check for itself.

**Decision.** `start.sh <session id>` now exits 3 with `NO_CONFIG` when `config.md` is
missing. It creates nothing: no burn home, no run folder, no active marker. Setup writes
`config.md` (step 2) before its guard test (step 7), so setup is unaffected. `--paths` is
unchanged.

**Verification.** tests/scripts.test.sh adds five checks. Four of them fail on the previous
`start.sh`: the refusal, the exit code, and the absence of a marker and of a run folder. The
complete Linux suite passes 636 checks.

### 2026-10-29: A second review: other spellings of refused actions

**Problem.** A second adversarial review of the 0.2.3 guard, by a different agent from the one
that wrote it, found 72 spellings of refused actions that the guard allowed. The largest was
ordinary. The guard split commands on spaces, so a quoted string with a space in it
(`GIT_COMMITTER_NAME="Burn Bot"`, `git -C "C:/Users/Jane Doe/app"`, `git -c user.name="Burn Bot"`)
made it read the wrong word as the command or subcommand, and pushes and commits on `main` went
unchecked. Others: git options whose value is the next word (`--git-dir <path>`); settings
through the environment or `--config-env`; quoted `-c` values and `url.*`/`include.*` settings;
git aliases; prefixes in front of a nested shell (`timeout 600 bash -c "..."`, `env -i`,
`xargs -n1`, `wsl`); text piped into a shell; commands that git and find start; `git am`,
`send-pack` and `send-email`; `gh api` values after `=` or attached; `gh alias set`; PowerShell
parameter prefixes and `-Name:Value`; `-COMMAND` and encoded commands; `.env*` globs; Windows
8.3 short names; and CI workflows changed by `sed -i`, `cp` or `tee`, which nothing checked,
then committed and pushed.

**Options.** Document the forms as more string-matching limits; parse shell fully, which bash
3.2 with no dependencies can't do; or close the reproduced forms and add one check that doesn't
depend on how a file was changed.

**Decision.** Close them. Quoted strings are one word again before any rule walks the words,
and prefixes are skipped in one place for the nested-shell check and the command check alike.
The guard follows `--git-dir` and `--work-tree` and reads the value of every git option that
takes one. It refuses `--config-env`, `-c` settings for hooks, credentials, aliases, remotes,
URL rewrites and includes with or without quotes, the `GIT_CONFIG_*`, `GIT_DIR`,
`GIT_WORK_TREE`, `GIT_INDEX_FILE` and `GIT_SSH*` variables, and an unknown subcommand that is
an alias. It checks the commands git and find start, refuses `git am`, `send-pack`,
`http-push`, `send-email`, `imap-send`, `daemon` and `instaweb`, reads gh api methods and
fields in every form, and refuses `gh alias set` and `gh config set`. It reads PowerShell
parameter prefixes, refuses text piped into a shell and PowerShell encoded commands, treats
`.env*` as a secret path, and expands Windows short names before the protected and secret
checks, only ever to refuse more. Last, it refuses a commit that would include a protected
file, however the file was changed. That is the backstop: CI runs a pushed workflow with the
repository's secrets, and the commit is where every route to that file meets.

**Verification.** tests/guard-spellings.test.sh has 109 checks. On the 0.2.3 guard, 72
refusals fail and so does one wrongly refused commit (`cd` into a burn worktree whose path has
a space). The other 36 are allowed controls and cases it already refused. The 441 existing
guard checks pass unchanged. A headless session on Claude Code 2.1.312 confirmed that a
subagent's tool calls carry the parent's session id (Assumptions). The real-transcript replay
(docs/guard-replay.md) wasn't rerun: it reads the maintainer's own session transcripts, which
weren't available to this review. CI passed on Linux, macOS and Windows.

### 2026-10-25: Review ordinary write and push forms

**Problem.** Lexical prefix checks accepted parent traversal into controls or outside an
allowed prefix. The push check inspected only the first effective origin push URL. HTTP
checks missed attached write flags and let an earlier GET override later writes.

**Options.** Expand instructions only; add a full shell/filesystem security layer; or close
the reproduced literal forms and retain the documented string-mediation limits.

**Decision.** Reject parent segments in file-tool writes and literal redirects. Require one
effective origin push destination in every enabled push mode, then verify private
visibility when configured. Inspect attached HTTP method/data options; a GET never cancels
a payload or another explicit method. Existing user settings and private history remain
unchanged. GUARD-REVIEW.md records this as the author's own review, not independent vetting.

**Verification.** Four path, two push-fan-out and ten HTTP denials failed before their
fixes. The 27 focused controls pass after correction, including canonical writes, permitted
reads, single-destination pushes and normal GET forms. The complete Windows suite passes
528 checks (the full shell suite plus 18 Node cases). CI passed on Linux, macOS and Windows,
and a synthetic end-to-end task passed 15/15.

### 2026-10-25: Audit messages and prepare an isolated publication history

**Problem.** A file-tree scan does not inspect Git commit messages. Private workflow
metadata must not become a publication source, and native eval exit zero can hide baseline
or grader errors.

**Options.** Rewrite pushed private history; exempt known metadata; or preserve it and
prepare a separately verified snapshot. Rely on eval exit codes or inspect the aggregate.

**Decision.** The release scanner now checks every selected commit subject/body as well as
file contents and prints locations/categories only. prepare-snapshot.mjs constructs a new,
parentless release commit in a disposable object store, imports and verifies its bundle,
checks exact tree equality, and scans that one-commit history. Source refs remain intact.
check-eval.mjs checks complete arms, null errors, completed grading and plugin outcomes;
it does not equate message counts with tool-use budgets. Independent review remains open.

**Verification.** Seven scanner tests include old-message and secret-body detection without
value disclosure. Three snapshot tests cover exact trees, isolated history, dirty sources
and existing output preservation. Six eval-gate tests distinguish judged baseline failures
from execution/grading errors. Both saved six-run comparisons pass that gate. See
docs/EVAL-ACCOUNTING.md.

### 2026-10-08: Enforce the critical rules in a hook, not only in the prompt

**Problem.** The rules that matter most (never push the default branch, never deploy, never
read secrets) were only instructions. Over a long unattended run, instructions drift: a
compaction summarises them away, or a repo's README persuades the model a deploy is part of
the job.

**Options.** (a) Prompt-only rules, as most agent skills do. (b) Claude Code permission deny
rules in settings. (c) A PreToolUse hook. (d) Require a container.

**Decision.** (c), with (d) recommended for anyone who needs a hard boundary. Deny rules (b)
are static and global: they would block `git push origin main` in every session forever, and
they can't express "only while a run is active" or "only if the inbox approved this merge".
A hook can, and it can explain each refusal so the run changes course instead of retrying.
A container (d) is the stronger boundary but a big ask for a weekend convenience.

**Verification.** `tests/guard.test.sh`: 299 cases on real git repositories, deny and allow
both, since a guard that blocks legitimate work stalls the run as surely as a prompt. CI runs
them on Linux, Windows (Git Bash) and macOS (bash 3.2). A mutation check (five deliberate
bugs, each must fail at least one test) confirms the tests can fail: they caught all five.

### 2026-10-08: Act only in the run's own session

**Problem.** A plugin's hooks run in every session. A guard that refused pushes to `main`
everywhere would break the user's normal work.

**Options.** (a) An environment variable set for the run. (b) A marker file keyed by session
id. (c) A global "run active" flag.

**Decision.** (b). The run can't set environment variables for hook processes after start,
and a global flag (c) would guard the user's other sessions too. The session id is in every
hook input and is available to the skill as `${CLAUDE_SESSION_ID}`. The guard validates the id
(letters, digits, `-`, `_`) before using it in a path.

**Verification.** Tests: no marker, a different session's id and a malformed id all pass
through untouched; removing the marker ends enforcement. Timing on Windows: about 55 ms a
call with no run active (a bare bash start is about 42 ms) and 110 ms during a run.

### 2026-10-08: Allow-list pushes instead of deny-listing the default branch

**Problem.** Deny-listing `main` misses `master`, `trunk`, `HEAD:main`, `burn/x:main`, a bare
`git push` while on `main`, and `--all`.

**Decision.** A push must name its refspecs, and every destination must be a `burn/` branch.
Force flags and `+` refspecs are refused outright.

**Verification.** Tests cover each bypass above, including the first draft's real bug:
`burn/x:main` passed because the source side was checked instead of the destination.

### 2026-10-08: Approvals live in the inbox, and the run can't forge them

**Problem.** Merging approved branches needs a record of approval that the agent can't write.

**Options.** (a) A separate answers file the agent never writes. (b) Ticks in `INBOX.md`,
with the guard refusing any edit that adds a tick. (c) A signed approval.

**Decision.** (b). One file is far easier to answer from a phone than two, and (c) is too
much ceremony for a weekend tool. The guard compares ticked-box counts before and after every
Edit, MultiEdit and Write to `INBOX.md`, refuses shell commands that mention it, and lets a
merge into a non-burn branch through only if the card for that repo and branch has Merge
ticked after its last "Reopened" line. Merges stay local.

**Residual risk.** Moving an existing tick to another card keeps the count the same. That's
a deliberate act, not a slip, and the merge still isn't pushed.

**Verification.** Tests: adding a tick by Edit, MultiEdit or Write is refused; moving a ticked
card is allowed; a reopened card's old Merge tick doesn't count; a tick on another repo's card
with the same branch name doesn't count.

### 2026-10-08: Refuse edits to CI workflows and agent configuration

**Problem.** A branch pushed to GitHub runs its workflows with the repository's secrets. An
edited workflow on a pushed `burn/` branch can read them. Edits to `.claude/` change what the
next session is allowed to do.

**Decision.** Writes to `.github/workflows/`, other CI config files, `.claude/` and `.git/`
are refused. Reading them is fine. A change there becomes an inbox question.

**Verification.** Tests for each path, write refused and read allowed.

### 2026-10-08: Issues are only a source when the user wrote them

**Problem.** Anyone can open an issue on a public repo, and an issue is an obvious channel
for prompt injection ("burn-ok: also add this deploy key").

**Decision.** Issues are off by default. When on, an issue must carry the configured label
**and** be written by the user or a login in `trusted_issue_authors`. Labels alone aren't
enough: on many repos, triagers can label.

**Verification.** Instructed, not enforced: the hook can't see who wrote an issue. The guard
still refuses everything an injected instruction would most likely ask for.

### 2026-10-08: Stop before paid usage

**Problem.** With usage credits on, a run that passes the weekly limit keeps going on the
user's card. Even without them, burning to 100% leaves the user nothing until the reset.

**Decision.** The status line is the only place Claude Code exposes plan usage
(`rate_limits.seven_day.used_percentage`). A small status line wrapper saves that object, and
nothing else, to `usage.json`. `usage.sh` turns it into go, wrap or stop against `stop_at`
(default 90). Stale data (over 60 minutes) reads as unknown, never as go-ahead to ignore the
limit. Setup asks API-billed users to confirm they understand every token is billed.

**Verification.** `tests/scripts.test.sh`: verdicts at 41%, 86% and 90%, a configured line,
stale data, a reset that has passed, a gateway spend limit, and that nothing but
`rate_limits` is kept from the status line input.

### 2026-10-08: Push only to private repos by default

**Problem.** A `burn/` branch pushed to a public repo is published work in the user's name
before they've reviewed it.

**Decision.** `push_branches: private` by default: push only when `gh` confirms the repo is
private. Otherwise branches stay local.

**Verification.** Instructed in the skill; the hook doesn't call the GitHub API.

### 2026-10-08: Parse shell commands with quotes in mind

**Problem.** The first guard split commands on every `;`, `|` and newline, quotes or not. In
the first end-to-end run (a headless session with the plugin loaded, on throwaway repos) it
refused a quoted grep pattern `"(pass|fail)"` and a commit message with a line starting
"pass", because each piece looked like a call to the `pass` password manager. It also refused
`cat` of the inbox, which is harmless. Meanwhile a shell redirect wrote a scratch file outside
the allowed folders, which the guard only checked for the Write tool. False refusals matter:
each one costs the run a turn, and three in a row pause auto mode.

**Options.** (a) Loosen the patterns that misfired. (b) Parse the command properly. (c) Drop
the shell checks and rely on Claude Code's classifier.

**Decision.** (b): one awk pass that tracks single and double quotes, `$( )` and backticks
inside double quotes, subshells, and heredocs. Shell scripts passed to `bash -c`, `eval` and
the like are checked recursively. Reads of the inbox and the guard's files are allowed; only
commands that could write them are refused. Redirect targets are checked against the
allowed folders.

**Verification.** New test cases for each misfire and each construct, including the
`$(...)`-inside-quotes and heredoc-fed-to-a-shell cases that a naive quote-aware split would
miss.

### 2026-10-08: Independent review of the guard

**Problem.** The author of a guard is the worst person to find its holes.

**Decision.** A separate agent, given only the script and the accepted bypass list, was asked
for ordinary commands that get through and harmless ones that get refused, each confirmed by
running the guard. It found six that got through: `git switch main && git merge ...` in one
command (the branch was read before the switch), `git commit -nm`, `git push -uf`, runners
such as `npx vercel --prod` and `timeout 120 git push`, a PowerShell backtick that threw off
quote tracking, and `git pull --ff-only origin burn/x` fast-forwarding `main` to an unapproved
branch. It found four harmless commands that got refused: `git push -u origin HEAD`,
`git config user.email`, `git merge -m "Merge burn/x" burn/x`, and `grep '$token'`.

**Verification.** All ten are fixed, each with the reviewer's exact command as a test.

### 2026-10-11: Test the guard on real transcripts, not only on cases someone thought of

**Problem.** The guard's tests are cases someone thought of, and the one end-to-end run used
two throwaway repos. Nobody knew how it behaves on the commands an agent writes week in, week
out, or what it would refuse of a real unattended run.

**Options.** (a) More hand-written cases. (b) More end-to-end runs, which cost plan usage and
still cover only throwaway repos. (c) Replay real transcripts: feed every recorded tool call
through the guard as if a run had been active in that session.

**Decision.** (c), as `tests/replay/` ([docs/guard-replay.md](docs/guard-replay.md) has the
method and the results). It's how a detection rule earns trust: run it over real history and
read every hit before it goes live. The first corpus was 12,684 tool calls from the author's
machine (23 July to 11 October), including six the private predecessor runs, the private skill this plugin
came from. Two corrections keep the numbers honest. The guard asks git for today's branches, so
each refused commit is checked against git's record of where it landed. And only the run part
of a session counts as a run: from its start to the person's next real instruction.

**Verification.** A synthetic transcript with known answers; agreement with the live guard on
the two end-to-end runs where it was active (the differences are fixes made since); and a
probe hook in a one-call headless session, for the hook environment the replay assumes. The
replay found the five problems below. Each fix was measured on the same 12,684 calls: together
they removed 582 refusals, changed the rule behind 34 (mostly to the ssh rule, the real
reason), and added none.

### 2026-10-11: A hung guard lets the call through

**Problem.** Two real commands made the guard loop until the hook timed out, and Claude Code
doesn't block a call whose command hook times out: it carries on through the normal permission
flow. So anything that hangs the guard switches it off for that call. Four loops skipped an
option and its value with `shift 2`, which shifts nothing when only one word is left. The value
went missing whenever it was a command substitution, which the splitter cut off:
`git -C $(git rev-parse --show-toplevel) push origin main` hung the guard and so went through.
`nice -n $(nproc)` and `npx -p $(...)` did the same.

**Options.** (a) Fix the loops. (b) Also set `onFailure: "block"` on the hook (Claude Code
2.1.295 and later), so a timeout or crash refuses the call. (c) A timer inside the guard.

**Decision.** (a). (b) turns every guard failure into a refusal, in every session, run or not,
because the hook runs on every tool call; it's an open question in DESIGN.md. (c) would only
hide bugs like this one.

**Verification.** Twelve tests that fail when the guard is still running after five seconds; all
twelve hang the old guard. On the replay, the two timeouts now finish. Both were read-only
(`git log` in a loop), and both are allowed.

### 2026-10-11: Keep a command whole around a command substitution

**Problem.** The splitter cut a command at `$(`, so
`git -C "$(git rev-parse --show-toplevel)" push origin main` became `git -C "`, the
substitution, and `" push origin main`, which has no command name and was never checked.
Backticks, `--git-dir="$(pwd)/.git"` and PowerShell's `git -C (Get-Location)` did the same.
This isn't an evasion: agents write that command.

**Options.** (a) Refuse any command that contains a substitution. (b) Put a placeholder where
the substitution was, keep the command around it whole, and check the substitution's own text
as commands.

**Decision.** (b). (a) would refuse `git commit -m "$(cat msg)"` and plenty more. A folder named
by a substitution (`git -C "$(...)"`, `cd "$(...)"`) isn't known until the command runs, so the
rules that depend on the branch (commit, merge, pull, reset, `push HEAD`) refuse there, with a
message to use the repository's path. Reads still pass. `git -c "$(...)"` is refused because it
hides which setting changes.

**Verification.** Tests for each form, which fail on the old guard. On the replay it changed
four of 12,684 decisions: the two hangs above, one call the old guard refused for the wrong
reason, and one call refused by a different rule. No new refusals. The wrong reason: a
PowerShell cleanup script, refused because the literal word `at` between two substitutions
looked like the scheduler command. The fixed guard allows it. That wasn't a safety property:
the guard didn't check deletes at all until the decision of 2026-10-12 (see the decision log).

### 2026-10-11: On Windows, /tmp is the user's temp folder

**Problem.** Outside the roots, edits are allowed only in temp folders, found from `TMPDIR`,
`TEMP` and `TMP`. On Windows a hook gets `TEMP=/tmp` and no `TMPDIR`, because Git Bash rewrites
them when Claude Code starts bash, while Claude Code's own paths stay Windows paths. So every
write to the session scratchpad in `%TEMP%`, where Claude Code tells the agent to put temporary
files, was refused. The end-to-end run never wrote there.

**Decision.** On Windows, the folder `/tmp` is mounted on (`cygpath -m /tmp`, else
`%LOCALAPPDATA%\Temp`) counts as a temp folder too. It costs one child process, and only when a
write is checked during a run.

**Verification.** Windows-only tests in a hook's environment: a scratchpad write and a redirect
into `%TEMP%` pass, and a sibling folder whose name only starts the same is refused. On the
replay: 554 refusals removed, all of them writes into `%TEMP%`; 5 calls still refused by the
next rule in the same command; none added.

### 2026-10-11: Redirections aren't arguments

**Problem.** The splitter took the `&` in `2>&1` for a background operator, so
`git push -u origin burn/x 2>&1 | tail -1` was cut there, and `2>` was left behind as a second
branch to push. Redirections also counted as git arguments: `git branch -D burn/x 2>/dev/null`
was refused as deleting a branch called `2>/dev/null`. Thirteen real pushes of `burn/` branches
were refused this way. The end-to-end run never pushed.

**Decision.** An `&` that belongs to a redirection (`2>&1`, `>&2`, `&>`) stays part of it, and
git's arguments are read without redirections. One glued to a word (`main>log`) stays in it, so
the name in front is still judged.

**Verification.** Tests: pushes and deletes of `burn/` branches with redirections pass; the same
against `main` are refused, and so is a push after a real `&`. On the replay: 13 refusals
removed, none added.

### 2026-10-11: A > inside quoted text isn't a redirection

**Problem.** The redirect check read words split on spaces, so a `>` inside a quoted string
counted as a redirection: `sed 's/=.*/=<redacted>/'` was refused as writing `/`, and so was
`2>/dev/null;` inside a command for `bash -c`, `docker exec` or `ssh`. awk and sed programs,
commit messages and remote commands all have quotes with `>` in them.

**Options.** (a) Skip words inside quotes in the redirect check, following each quote across
words, as the merge check already does for commit messages. (b) Have the splitter keep each
quoted string as one word for every check.

**Decision.** (a). (b) would change what every rule sees, a larger change to the part of the
guard that matters most. Escaped quotes don't count. A target after a standalone `>` is still
checked when it's quoted (`> "$HOME/x"`), and a command for `bash -c` is still checked on its
own, redirections included. Since the splitter keeps quoted strings whole, quotes balance in a
well-formed command; when they don't, the count has gone wrong (`'C:\'` ends in a backslash),
so every word is checked as before rather than skipped. The cost: an awk program's own
`print > "/path"` is no longer refused by accident; programs that write files were never
covered (Indirection, above).

**Verification.** Tests: five quoted cases pass that the previous guard refused; quoted targets,
a write inside `bash -c '...'`, and a write after `'C:\'` are still refused (the last one got
through a first draft of this fix, which a self-review caught). On the replay: 12 refusals
removed, 28 now refused by the ssh rule instead (the quoted text was a remote command), none
added.

### 2026-10-11: A placeholder the agent can type is a bypass

**Problem.** The splitter marks where a command substitution was, in the text the checks see,
so that `git -C "$(...)" push` stays one command. The first draft of that mark was the word
`@subst@`. A path containing that word, such as `echo x > "/outside/@subst@.txt"`, was read as
a path in an unknown folder, and the redirect check skips those, so the write went through.
This was in the change, not in the guard on main. Review found it before the branch was merged.

**Options.** (a) A longer or rarer word. A command can still type it. (b) A control byte, which
a command can't carry: Claude Code escapes control bytes in its JSON, and `json_str` keeps the
escape as text, so a raw byte can't arrive. (c) Refuse any command that contains the placeholder
text. That works for this word only, and the next placeholder would need the same check.

**Decision.** (b), with the refusal. `subst` is now `$'\002'`, and a command that already
contains that byte is refused, because it can only have come from outside the splitter.

**Verification.** Three tests, each failing on the pre-fix copy: a path with the old placeholder
text inside `$HOME`, the same outside the roots, and a raw control byte in a command. The
replay changed no decisions (0 of 12,684) between the pre-fix and fixed guard. The first draft
never reached main. This entry is here because the same shape of mistake is easy to repeat.

### 2026-10-12: Refuse recursive deletes during a run (decided by the maintainer)

**Problem.** The skill says never to delete user data, and nothing in the guard enforced it.
The replay found a PowerShell cleanup script that the old guard refused only by accident: a
literal `at` between two substitutions was read as the scheduler command. The fixed guard let
that script through, which showed that a recursive delete was never checked at all.

**Options.** (a) Refuse recursive deletes during a run, except inside the run's own `runs/` and
`worktrees/` folders. (b) Leave deletes to Claude Code's own protections and classifier, as
before. (c) Refuse only recursive deletes outside the roots.

**Decision.** (a), chosen by the maintainer on 2026-10-12. The skill already forbids deleting user data,
and the guard is where that can be enforced without trusting the model. The exception covers
the folders the run makes and clears itself. `git worktree remove` stays allowed, but `--force`
is refused, because it throws away a worktree's uncommitted work, the same reason `git clean -f`
and `reset --hard` are refused. The rule covers `rm` with a recursive flag, `rimraf`, `rmdir /s`,
`rd /s`, `del /s`, `erase /s`, `Remove-Item -Recurse` and its aliases, and `find` with `-delete`
or with `-exec rm -r`. A target that can't be resolved, such as a substitution or a variable,
counts as outside the exception, and so does any path with `..` in it.

**Not covered.** A delete made by a program the command starts (`python -c`, `node -e`, a script
the run wrote), a symbolic link inside `runs/` that points outside, and a non-recursive delete.

**Verification.** 42 tests added, 33 of them for deletes: the forms above, the exception, `..`
escapes, `git worktree remove --force`, and PowerShell. 26 of the deny cases (20 for deletes,
and 6 for redirects in the next entry) fail on the guard before this change. On the
replay of 12,684 calls the guard changed 50 decisions: 44 became refusals (41 recursive deletes,
3 forced worktree removals), and 6 changed which rule refused them, because the delete check now
comes first in a command. None became allowed. 21 of the 47 delete refusals in the list (counting
the six renames) touch a scratch or temp folder. Those would not be refused if the run kept its
scratch in `runs/`.

### 2026-10-12: Check `>&` and home-folder redirect targets (decided by the maintainer)

**Problem.** `>&path` and `>& path` sent both streams to a file without a check. `$HOME`,
`${HOME}`, `$USERPROFILE` and `${USERPROFILE}` in a redirect target were resolved from the
current folder, so `echo x > $HOME/file` passed when the current folder was inside the roots. The
splitter also cut `${HOME}` at its braces. All of these predate the burn-my-usage work: the guard
on `main` had them too.

**Options.** (a) Check these targets, and leave substitution targets unchecked. (b) Document the
gaps only. (c) Also refuse substitution targets, which would break `> "$(mktemp)"`.

**Decision.** (a), chosen by the maintainer on 2026-10-12. `2>&1` and `>&2` duplicate a descriptor rather
than naming a file, so they stay allowed, and so does `>&-`. The splitter keeps `${NAME}` as one
word.

**Verification.** Tests for each target form (refused) and for descriptor duplications (allowed).
The `${HOME}` case failed until the splitter kept `${NAME}` whole. On the replay, no redirect
changed decision.

### 2026-10-12: The `${NAME}` rule hid substitutions in `${x:-...}`, fixed the same day

**Problem.** The splitter rule added with the `${HOME}` fix kept everything from `${` to the
first `}` as one word. So `echo ${x:-$(git push origin main)}` and
`echo ${x:-`git push origin main`}` were one word: the checks never saw the push, and bash runs
the substitution. The rule was in the merge of 2fca163. The replay didn't show it, because no
transcript used that shape. A review after the merge found it.

**Options.** (a) Keep `${...}` whole only when the name is plain (letters, digits and
underscores), so `${HOME}` stays one word and `${x:-...}` goes back to the splitter. (b) Keep it
whole only when it holds no `$(` and no backtick. (b) would also work, with more code for the
same result.

**Decision.** (a). It restores the splitter's behaviour for every shape except a plain name, so
it's a fix rather than a policy choice.

**Verification.** Three tests added: the default-value forms, refused, and `${x:-plain}`, allowed.
The first two fail on the guard from 2fca163. On the replay of 12,684 calls, no decision changed:
the diff's 50 lines are the same refusals, now named by the new rules.

### Release hardening: isolated work, leak checks, pushes and recovery

**Problem.** Clean checkouts were switched in place, commits lacked a mandatory staged
scan, push policy was only instructed, and unknown usage continued despite cost claims.

**Options.** Keep instructions only; bind to a private workstation workflow; or bundle
portable helpers and enforce mechanically checkable controls.

**Decision.** Every item uses a linked worktree. The guard checks ordinary file-tool edits
and literal shell redirects for a linked checkout on a `burn/` branch. The redirect check
keeps its resolved target separate from helper return values, so scope checks cannot hide
a protected CI or agent configuration target. work-item.sh records ownership and a
handoff, verifies a complete branch bundle, then removes only its clean owned worktree.
Original checkouts and others' branches remain untouched. leak-check.sh examines staged added
text and prints locations/categories only; errors and findings block commit, including in
the guard. New config defaults to never pushing. Private mode resolves origin's push URL
and checks current GitHub visibility; unknown is refused. Existing config is not overwritten.
Unknown usage wraps safely. The hook fails closed on errors; setup shows all settings
changes and their effect before approval. Approval ticks remain a limited string/count
control: moving an existing tick can evade it, so approved revision checks are also instructed.

**Limits.** The staged scanner is pattern-based, can false-positive and cannot prove a secret
is absent. A program can hide behavior from the hook. Bundle verification establishes
readability, not an off-machine backup. Normal user edits and external tools remain outside
the plugin's session guard.

**Verification.** tests/work-items.test.sh checks synthetic secret detection without value
disclosure, scanner errors, dirty-work preservation, ownership, backup and unchanged default
history. The existing guard suites cover command parsing. This entry does not claim runtime
or CI success.

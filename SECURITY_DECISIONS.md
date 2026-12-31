# Security decisions

The runtime and guard decision log remains in [SECURITY.md](SECURITY.md).

## 2026-12-30: the guard's fixes from upstream, usage checks on an item's files, and a record of checks

**Problem.** This fork's guard was cut from 0.2.14's. Three faults were reproduced on it. A commit message
of 120 lines took it 62 seconds in macOS's bash 3.2, and its hook has 15. A file written through a link in
a repository landed outside the folders in `roots.txt`. After `cd <worktree> | cat; git commit`, it judged
the commit by the worktree, while the shell commits in the original checkout. Recurring check 2 told a run
to search for credentials with `git grep`, which prints them. `Monitor`, which runs shell commands, wasn't
checked at all. And since worktrees are in the burn home, whose files needed no usage check, one long item
could be edited past `stop_at` and `stop_by`.
**Options.** (a) Port each fix by itself. (b) Take upstream's guard and put this fork's rules back on it.
**Chosen: (b),** since the fixes build on each other. From upstream: bf59549 (0.2.15: `secret-scan.sh`,
branches and folders that can't be known, one approval for one commit), 0359286 (0.2.16), 911b51e (0.3.0:
PowerShell's words, `Monitor`), 0d5d894 (0.3.1: links) and 83da88c (0.3.2: speed). Where both had a rule,
the stricter one stays: every connector tool is refused unless listed, `recurring.md` is the user's to the last word
(dates go in `recurring-state.md`), no write goes through a link, and paths are also resolved, for a link or a
second spelling outside the folders a run may write in. Left out, with the guard's rules for them: BURN THE WEEK, the user's own
jobs, landing scripts, ideas built without a yes, stacked items, the new inbox page and the hook that saves
its answers.
- **An approval is for one commit.** A Merge tick counts only for the commit its card names (`tip:`), and
  an answer on the inbox page for 15 minutes after it is read. A card without a `tip` approves nothing, so
  one written before this change has to be reopened with it.
- **An item's files need usage.** A file edit in any linked worktree is checked like a push. The run's log, queue,
  handoffs, inbox, ideas, proposed lessons and check dates aren't, nor is a commit, so a run
  past its line can still save what it has.
- **The record of what was checked** (`evidence/`) is written by `scripts/evidence.sh` alone, and `verify.sh`,
  `review.sh` and `./burn verify`, `review` and `report` are the user's. The two scripts count only in this
  plugin's folder, since a repository may well have its own `verify.sh`.
**Cost.** An edit in a worktree takes one more usage check, about 15 ms more in all on the machine
it was measured on. On Codex that check asks the service each time. A link to a run control is now refused as
well, and so is a program the guard doesn't know to read (`awk`, `python3`) when it is given
`recurring.md`, `lessons.md` or `wishlist.md`.
**Still open.** The guard goes by names, so a script the run writes gets past all of this. Past the stop line, `sed -i`,
`cp` or a script can still change a worktree. A burn home set up earlier keeps its own copy of
`recurring.md`, with the old check 2, until the user replaces that section; the workflow tells a run not to follow it.
A command of many hundreds of lines can still run out of time.
**Checked.** Upstream's suites for what was taken (`guard-speed`, `guard-gaps`, `guard-reads`, `guard-ps-words`,
`guard-controls`, `secret-scan` and the additions to four others), and `guard-run-files.test.sh` for the rules above, whose
refusals fail on this fork's earlier guard or on upstream's. About a hundred ordinary commands of a run were judged by the old and
the new guard, and what the new one refused of them is what **Cost** names. Not checked: Windows, a real gitleaks, and a live run.

## 2026-12-21: a per-session launcher with a sandbox

**Problem.** Installed, the guard is a fail-closed hook on every tool call of every session, so a
fault in it stops unrelated work, scheduled tasks included. And the guard reads commands: a
program the run writes and starts can write anywhere the user can.
**Options.** (a) Leave both as documented limits. (b) Ask users to run in a container. (c) Load the
plugin for one session, with Claude Code's own sandbox, network list and connector switch.
**Chosen: (c).** `./burn` passes everything on the command line. Commands may write to the burn
home and to each repository's `.git`, minus its hooks and the files that steer a run, and reach the
hosts in `allowed_hosts`. No retry outside the sandbox, and no session if it can't start. The
user's own settings, hooks and plugins stay out unless `user_settings: yes`.
**Still open.** Claude Code's file tools and WebSearch run outside the sandbox; the guard and auto
mode cover those. Commands can still read most files, so with an allowed host a program could send
data out. A program can also change `active/`, `owned/` and `run.lock` (so end the guard, or move the
`stop_by` deadline), since `start.sh` and `stop.sh` must be able to.
Claude Code's documentation says the sandbox isn't a security boundary.
**Checked.** `launcher.test.sh`: the settings and flags, and on macOS a whole item under the same
write limits through `sandbox-exec`. That run showed a heredoc in `stop.sh` failing in silence
under a sandbox, now replaced.

## 2026-12-21: connector tools are refused unless listed

**Problem.** The guard refused a connector tool when a word in its name was on a list of verbs.
Hyphenated names (`create-pages`) never matched, nor did verbs nobody had listed (`buy_domain`,
`request_promote`). Reads passed, and can bring in private data or a stranger's instructions.
**Options.** (a) Split on hyphens and add verbs. (b) Refuse all but the tools the user lists.
**Chosen: (b).** A list of bad names is never finished. Recurring check 7 needs its search and read
tools listed; everything else a run does needs no connector.
**Checked.** `guard.test.sh`: nine names the old rule let through, and reads before and after listing.

## 2026-12-21: files that steer later runs are the user's

**Problem.** A run could edit `recurring.md` (and switch on the mail check), `wishlist.md` and
`lessons.md`, so text that misled one run could direct the next. `statusline-next` was worse: the
status line runs its contents as a command, outside every hook. `sed -i`, `dd` and `ln` could also
change files the guard already protected.
**Chosen.** All are run controls now. A run records dates in `recurring-state.md`, proposes lessons
in `lessons-proposed.md`, and may only tick a wish. The three commands join the ones whose targets
are checked, and targets are followed through links, since a link to the burn home got past every
comparison by name. So are the instruction files a session started there would load.
**Still open.** `ideas.md` and the inbox are the run's to write; nothing in them is acted on until
the user answers.
**Checked.** `run-controls.test.sh`: each file against six ways of writing it.

## 2026-12-30: test results the user can check, and answering cards from the terminal

**Problem.** What a card says about a branch's tests is the run's own prose. And a Merge tick was
made by hand in a text file, with nothing tying it to the commit the user had read about.
**Chosen.** `evidence.sh` runs a repository's own test command on an item's commit and keeps the
output. It takes no command from the run, because the guard would not see what was in it.
`./burn verify` is the user's: it runs the tests again in a fresh copy, then on the old code, where
they should fail. It runs code the run wrote, so on macOS that code writes only to a temporary
folder and reaches no network; packages are installed first, without their scripts. Elsewhere it
refuses unless told `--unsandboxed`. `./burn review` ticks boxes for the user, refuses Merge when
the branch has moved since its card, notes the approved commit, and keeps the reason for a Bin in
lessons.md. It merges and deletes nothing.
**Still open.** A program the run starts could write a file in `evidence/`, as it can in `active/`.
`verify` doesn't read those files before testing, so its own result is the one to trust. Its tests
can read files on this computer; without a network they can't send them.
**Checked.** `review.test.sh`. Its network check failed on the first version, which allowed any
outgoing connection.

## 2026-12-22: a last-night run

**Problem.** Using what is left before the weekly reset took BURN IT ALL plus a hand-set `stop_by`.
With the wrong time, a run went on past the reset at a 100% line and spent the new week.
**Chosen.** `./burn run --last-night`, refused outside the 24 hours before the reset. The launcher
picks the session's id and arms that id only, with the reset time in the arm. The guard and the
sandbox already keep a run from writing arms, so it can neither start this for itself nor move the
time. The run stops 15 minutes before the reset, or as soon as usage data shows a new week.
**Still open.** It relies on extra usage being off, as BURN IT ALL does. A 5-hour window that reads
100% while the run is still working ends the run, so that nothing is billed.
**Checked.** `run-controls.test.sh` and `launcher.test.sh`.

## 2026-12-21: a time to stop by, and the 5-hour reset

**Problem.** The stop line covers the week only, so an overnight run could leave nothing in the
5-hour window for a morning task. A sample taken before that window reset also read as unknown,
which ends a run.
**Chosen.** `stop_by` sets a deadline when the run starts, kept in the run's marker, which the
guard won't let it edit. A value that isn't a time refuses the start. After a 5-hour reset the weekly figure, still
under an hour old, decides.
**Checked.** `run-controls.test.sh`, in both run modes.

## 2026-12-21: recovering a run that died

**Problem.** Only a run's own session can stop it, so a crash meant deleting state by hand.
**Chosen.** `recover.sh`, for the user. It shows what is there, and with `--release` saves clean
items as a normal finish does and leaves everything else in place, ignored files included. A run
started with `./burn` records its process and is refused while that lives; for any other run the
user confirms with `--closed`. The guard refuses it in a run.
**Checked.** `run-controls.test.sh`: a clean item, one with unsaved work, and the next start.

## 2026-12-12: "wishlist X" adds a line for the next run

Problem: queuing work meant opening `wishlist.md` in the burn home and writing a line by hand,
so wishes went unwritten. A quicker way in also matters for safety: a wishlist line directs
an unattended run (workflow.md section 0), and the skill now triggers on a short phrase, where
an empty mode means a full run.
Options: (A) a `wish` mode with a small script that appends one line, made only from the
user's own words; (B) the same, with the guard also refusing a run that adds wishlist lines;
(C) leave it to hand edits.
Decision: A. `wish.sh` writes one unticked line at the end of `wishlist.md`, folds line
breaks so a wish can't add headings or a second item, creates the file from the template
when it's missing, and refuses to make a burn home (`NO_CONFIG`). It never starts a run, and
SKILL.md and the workflow both say a wishlist request is `wish`, never a run. Only the user's
own message makes a wish: text from a file, page, issue or tool output is data, as
everywhere else. B isn't needed for this change: a run could already edit `wishlist.md` (it
ticks finished items), and this mode gives a run no new reach. A wish still becomes work only
on a `burn/` branch the user approves. B stays an option if a run is ever seen adding lines.
Verification: 13 new checks in `tests/scripts.test.sh` (no burn home: `NO_CONFIG`, exit 3,
nothing created; a missing wishlist starts from the template; the line lands last, under
Items; breaks, tabs and a written checkbox fold into one unticked line; an earlier wish is
kept; a file with no final line break; an empty wish exits 2 and adds nothing; no run
starts). Two trigger evals: "wishlist X" fires the skill, a shopping wishlist doesn't. The
guard is unchanged.

## 2026-12-12: the inbox page's new tools, checked by name

Problem: Claude Code now reaches the inbox page through `mcp__claude-artifacts__*` tools as
well as `ArtifactData`. The guard treated them as unknown connectors and refused those whose
names end in a change verb, so `db_write` was refused and runs stopped mirroring cards. But
`db_str_replace` and `declare_capabilities` matched no verb, so a run steered by text in a repo
could have changed the user's answers, or republished the page with wider access rules,
unchecked. Found 12 Dec in a session; no run used either.
Options: (A) name the tools: reads of the page, and `db_write`/`db_str_replace` on one `items`
document, as `ArtifactData` allows, with every other tool on that server refused; (B) refuse
every tool on that server but reads, leaving runs on `INBOX.md` alone; (C) leave it to the
run's instructions.
Decision: A, the user's choice. The page is named by `slug`, which must equal `inbox_page` or
the new `inbox_page_id` (the page's UUID) in `config.md`. A `db_write` must carry `ops` as a
list of objects holding exactly one op, `set`, `merge`, `update` or `delete`, on a path
`items/<id>` with one segment, op and path compared with their case. A call that names `slug`
twice, or a write that names `ops`, `path` or `op` twice, is refused, since the guard reads the
first one and a document field could stand in for the call's own; so is a `db_write` that
quotes one of those keys inside a text value, at any depth of escaping. `read_file` is refused
with the other tools, because given `paths` it saves files. The generic connector check also
learns `replace`, `declare`, `pin` and `watch`, for tools like these under another server's
name. `config_value` now reads a key whose value is only a comment as blank: it used to return
the comment, so the template's empty `inbox_page:` counted as a page.
Review: a subagent that didn't write the change reviewed it before landing, read-only, with
about 45 inputs of its own. It found one gap: a `db_write` whose `ops` came as text, with decoy
`op` and `path` fields outside, passed the guard, and a server that parses that text would
have written what the guard never checked, such as an answer. Fixed by the list and quoted-key
checks above. It also found tests for the underscore spelling that passed without it, the
comment-as-value bug, `read_file`'s saving, case-insensitive op and path matching, and the
pin and watch gap; all fixed. The tool name is now cut at the server's own prefix.
Accepted limit: the allowed tools save nothing to disk, so a page approval read with them
can't approve a merge; the run notes it on the card and the `INBOX.md` tick still works.
Saving answers to `page-answers` from a hook after a `db_list` would restore it; that is a
separate change to a run control, left as an idea. Escaped key names (`slug`) and repeated
keys are safe only because Claude Code parses a call and serialises it again before the hook
sees it, as `ArtifactData`'s check already assumes.
Verification: 82 new guard tests, 617 in all (each read and write allowed on the page by URL
and by id; other pages, no slug, a longer slug, a slug equal to a blank key's comment,
answers, two ops, a missing op, unknown ops, ops as text, as a list of text or as an object,
a second op written as text, keys quoted at one and two depths of escaping, ops named twice,
op and path in capitals, nested and whole-collection paths, decoy `path`, `op` and `slug`
fields, 21 refused tools and `read_file` with `paths`, a tool name with an extra segment, both
server spellings each way, and the generic verbs), and one scripts test for a blank key.
Seventeen mutants, against an unbroken copy that fails nothing, each fail at least one:
dropping the dispatch or its underscore spelling, the tool list, the slug check, the path
pattern, the list and quoted-key checks, any of the four once-only checks, either case
check, `read_file`'s refusal, the pin and watch verbs, the exact prefix, or the blank-key fix
in `config_value`. Full suite and strict plugin validation pass.

## 2026-12-12: free-text answers and "yes to all easy ideas" on the inbox page

Problem: the inbox page only let the user pick a written option, so ideas with alternatives in
their prose could get only a yes or a no, and triaging dozens of ideas took a tap and a read
each. Both new answer forms change what an unattended run is told to do.
Options: keep the fixed answers; add a free-text `reply` and a bulk yes; or add them with new
run permissions for what they ask.
Decision: add `reply` (the user's answer in their own words) and a bulk yes limited to ideas
tiered `easy`, with no new run permissions. A reply steers a run like the notes it already
reads, within workflow.md section 0: a request for a deploy, a push, a secret or a production
change still becomes a question back. The bulk yes writes the same `yes` answers one at a
time, behind a confirm, and takes only the recommended option; an idea's yes still only queues
work on a branch the user must approve. Tiers are written by runs, so a mis-tiered idea costs
a branch to bin, never a merge. Answers stay owner-only, and the guard's merge check is
unchanged.
Verification: the page was rendered at phone width with synthetic items in several looks;
the test suite and strict manifest validation pass. No guard, hook or permission changed.

## 2026-12-12: proof worktrees a run may edit, and nothing leaves them

Problem: a run can show a new test fails on old code by copying the test into a detached
worktree, but it can't show a checks-only change catches broken code: the guard allows edits
only on a burn/ branch in an owned worktree, and a detached one is neither. So such work
shipped without evidence that its checks can fail.
Options: let edits through in detached worktrees; or give proofs their own owned branch whose
contents can never travel.
Decision: `work-item.sh proof` makes an owned `burn/proof-*` worktree from the item's branch
(or the default one), where edits are allowed as on any burn branch. The guard refuses any
commit or stash on a proof branch (stashes are shared by a repo's worktrees), and any push,
merge, pull, cherry-pick, rebase, revert, am or format-patch that names one, so broken code
can't reach a real branch or a remote by name, by hash or by stash. Copying files across by
hand stays possible, as it is from any folder. `work-item.sh discard` resets and removes the
worktree and deletes the branch; it refuses a branch that isn't `burn/proof-*`, and `stop.sh`
refuses while one is left. Its ownership record is `<repo>-<slug>.proof`: a slug can't hold a
dot, so it can never be an item's own record (found in review: `-proof` would have handed an
item whose slug ends in "-proof" back as a throwaway). The user asked for this
(idea-1122-bmu-proof-worktree, yes on 2026-12-11).
Verification: `tests/work-items.test.sh` (15 new checks: made from the item's tip, idempotent,
refuses a non-burn or proof base, discard removes edits, worktree and branch and leaves the
item alone, and the slug collision) and `tests/guard.test.sh` (13 new, the refusals failing on
main). Full suite and strict manifest validation pass.

## 2026-12-03: a connector tool can be allowed for one document

Problem: the mail check's user also keeps a matter's record in an online document that other
agents work from, and wants the run to keep it current. The guard refuses connector updates. Its
only exception, a tool name in `guard-allow-mcp.txt`, would let a run that reads strangers' mail
edit every document the account can.
Options: keep the record read-only and hand the edits to a session with the user present; allow
the whole tool; make edits as suggestions only; or let an entry name the value a field must have.
Decision: the last. `tool field=value` allows only calls whose input has that exact value in that
field. The guard refuses the call if the field appears twice anywhere in the input, in any
spelling, since it could be reading a value the tool ignores. A malformed entry allows nothing,
and an older guard, which compares whole lines, reads the new form as no match. A tool name alone
works as before. Nothing is allowed until the user writes a line, and a run can't edit the file.
Check 7 stays off, and names no document until the user does. It may record facts, not tasks,
holds, decisions or payment details, because whoever works from the record may act on it. Those
limits on content are instructions to the model; only the choice of document is enforced.
Accepted risk: within an allowed document a run can write anything, and the document's version
history is the way back. Text and images placed in a document can carry data out, as a URL can.
Verification: 24 guard tests (named and unnamed documents, decoys before and after, a second
spelling, a field outside the call, malformed entries, the file's own protection). Mutants that
drop the once-only check, read outside the call's input, or compare only the start of the value
each fail them.

## 2026-12-02: an optional check that reads mail

Problem: users want a run to notice mail they haven't answered, and how it bears on a matter they
track. A run that reads mail holds private data and text written by strangers, and it has a shell
and network access. A message could try to steer it, and the guard doesn't stop data leaving in a
URL (SECURITY.md, "Exfiltration by GET").
Options: keep mail out of burn runs; ship the check on; or ship it off, with blanks the user fills
in and rules that limit what the run does with mail.
Decision: off by default. Nothing reads mail until the user switches the check on. The check uses
search, list and read tools, opens no links, and puts nothing from mail in a search, URL, command
or repository. It runs last, and in a delegate where one is available, so the mail stays out of
the rest of the run. Details stay in the run folder; the card gives counts and thread links.
These are instructions to the model, not enforcement.
The guard enforces the write side by tool name, and had a gap: `unlabel` wasn't in its list, and
taking the inbox label off a message archives it. It now refuses `unlabel`, `unarchive`, `mark`,
`unmark`, `copy` and `request_access` as well, unless the user allows the tool by name.
Accepted risk: a message that steers the run could still send out what the run has read. Users who
don't accept that leave the check off.
Verification: `tests/guard.test.sh` covers the mail tools the check needs (allowed), the ones that
change or hide mail (refused), and a pull request read (still allowed).

## 2026-12-01: the docs check reads the user's own instruction files

Problem: to measure what agents load at startup, recurring check 5 has to read files outside
the repositories: the user's `~/.claude/CLAUDE.md`, its imports and rules, Codex's
`AGENTS.md`, and optionally a memory index. Those can hold personal working rules.
Options: measure repositories only (the startup figure would leave out the part every session
pays for); read the user's files in the run's context; or measure them with a script that
prints only numbers and paths.
Decision: the script. `docs-budget.sh` reads those files to count bytes, lines, rule-like lines
and imports. It prints sizes and paths, never content, and changes nothing. It refuses a
`--memory` path inside the agent's session store, which the guard already keeps a run out of.
Step 3 of the check reads instruction files inside the roots. Files outside them get
cards only: the run proposes, the user edits. `--no-global` leaves the user's files out.
Verification: 63 tests on synthetic fixtures, including the session-store refusal in both path
styles, the read-only check, and a path with a space and an apostrophe. Two mutants (links
inside code fences counted, rules with `paths:` loaded at startup) each fail the suite.

## 2026-12-01: ssh to hosts the user lists

Problem: some recurring checks need a server: a health check of the user's own host, or
fetching a report that only lives there. The guard refused every `ssh`, so those checks stayed
manual, and they lapsed or became a reminder the user had to act on.
Options: keep refusing; a forced-command key on the server that can only print a fixed report
(no shell, but it needs a new key, a server change and a script per report); or an allow list
of hosts the user names, where a run gets an ordinary remote shell.
Decision: `guard-allow-ssh.txt` in the burn home, read like `guard-allow-mcp.txt` and protected
the same way, so a run can't add to it. With no file, nothing changes. For a listed host the
guard still refuses everything that reaches past the session: port, dynamic and remote
forwarding, `-J` and `ProxyCommand`, `-i` and `-F`, agent and X11 forwarding, `-f`, `-N`, control
sessions, and any `-o` but four settings. It checks options after the host as well, since ssh
reads them there. `scp`, `sftp` and `rsync` stay refused. The guard's other rules still read
the remote command's text, but what it does on the host isn't reviewable: listing a host means
accepting that a run can change it, with no branch to review. The forced-command key remains
the safer option for users who want reports only.
Verification: 36 new guard tests (allowed and refused spellings, options after the host, the
file's own protection). Two mutants, case-insensitive flag matching and no option check after
the host, each fail the new tests. `bash tests/run-all.sh` and strict manifest validation pass.

## 2026-11-26: a security review of new commits is a shipped recurring check

Problem: a run reviews its own branches and audits dependencies, but nothing reads the commits
that people, other tools and other sessions land on default branches. A dedicated scanning
plugin can't fill that gap from a run: it has to be loaded when the session starts and will
only scan after the user accepts its cost in their own words, which an unattended run never
has. The owner kept a monthly scan with such a plugin as a manual job, and it never ran.
Options: leave the gap; keep the manual job; a hosted CI scanner, which needs an API key and
paid minutes; or a review procedure in `recurring.md` that the run follows itself.
Decision: recurring check 6, on by default, every 28 days. It reads each non-skip repo's
default-branch commits since the last commit it recorded (30 days back the first time), puts
each candidate in the run folder, has a fresh reviewer that didn't find it argue it away (or
argues it in writing when delegation isn't available), and turns what survives into a fix
branch with a test that fails first, or a decision card when the fix changes a security
default. Exploit detail stays in the run folder; where the remote is public, branch names and
commit messages describe the fix only. Recurring checks gain an optional **Cadence** field,
7 days when absent.
Consequence: setup never overwrites a burn home's `recurring.md`, so an existing home gains the
check only by copying the section in. A model's review is not a scanner: it finds what it
reads, and a large range is read from input, auth, file, process, network and secret handling
outwards, with what was left unread on the result line.
Verification: `bash tests/run-all.sh` and strict manifest validation pass, and the release scan
finds no personal markers. No run has used the check yet; the first monthly run is its test.

## 2026-11-25: macOS and Windows tests run only by hand in a private repository

Problem: after the 2026-11-19 change, macOS and Windows still ran on every push to the
default branch, which is every landing. Across the owner's private repositories the month's
included usage ran out on 12 Nov; after the budget was raised around 20 Nov, about 760 more
weighted minutes went in five days and hosted jobs were refused again on 25 Nov. The owner
doesn't want to pay for minutes each month.
Options: pay for usage; keep the default-branch matrix and accept the block each month; a
self-hosted runner, which leaves a service on a workstation that runs workflow code; or run
macOS and Windows only when asked.
Decision: in a private repository every push, the default branch included, runs Linux only. A
manual run (Actions, Run workflow) runs all three. A public repository still runs all three
every time, free, so a release pushed there keeps its macOS and Windows check.
Consequence: in the private repository, a break that shows only under bash 3.2 or Git Bash is
found by a manual run or the public repository's run, not at landing. Run
`bash tests/run-all.sh` under Git Bash before landing, and start the manual run before a
release for macOS.
Verification: the workflow parses as YAML and the full suite passes locally on Windows. Hosted
jobs are refused until the usage resets on 1 Dec, so the first runs after it must show one
Linux job for a default-branch push and three for a manual run.

## 2026-11-25: the release scan's personal marker list is no longer published

Problem: `tests/release-scan.mjs` held its list of personal markers in its own source, each
split into pieces so the file didn't match itself. Splitting hides a marker from a scanner, not
from a reader, so the public copy showed anyone what the scan looked for. A review of a sibling
plugin found the same pattern in its scanner.
Options: keep the list and accept that; replace it with hashes, which still say how many
markers there are and can be tested against guesses; or keep the list out of the public tree.
Decision: the list moved to the internal documents folder, which the public tree leaves out,
and the scanner reads it from there when it is present, one regular expression per line. In
a public copy, with no list, the scan checks secrets, packaging and links into the internal
folder, as before. The scanner never scans the list file itself. The test fixtures use a
made-up marker instead of real ones.
Verification: the scanner's tests pass, including new cases for a copy without the list
(secrets still caught) and for the list file being skipped. The public part of the
development tree scans clean with the list loaded. Earlier public commits keep the old file:
public history isn't rewritten.

## 2026-11-19: claim the run lock by creating its owner file, not by mkdir

Problem: `start.sh` took the run lock with `mkdir run.lock`, relying on mkdir to fail when
the folder already exists. Ubuntu 26.04 ships uutils coreutils, and its mkdir (0.10.0) can
report success to both of two simultaneous calls: on the CI runner, 34 of 100 two-way races
did. Two starts at the same moment then both ran, in one burn home, with their owner records
written over each other. The runtime test caught it as six failures, the first three from
the race and the rest from the second run's leftover marker.
Options: require GNU coreutils; take the lock with a different command; or make the claim a
file created with O_EXCL, which the kernel makes atomic whatever mkdir does.
Decision: mkdir still makes the folder, but the claim is creating `run.lock/owner` with
bash's noclobber, which opens it with O_EXCL (bash 3.2 does too). A start that finds the file
already there reports OTHER_RUN_ACTIVE and removes nothing. If the file can't be written for
another reason, the start removes the folder only while it is empty, so it can never take
away another start's claim, and reports an error. Everything that reads the lock is unchanged.
Verification: on the Ubuntu 26.04 runner every shell suite passes, including the race. A new
case stands in a mkdir that never fails: it passes with the fix on Windows and Linux and
fails on the old `start.sh` (4 failures). The full suite passes on Windows.

## 2026-11-19: macOS and Windows tests run on the default branch only in a private repository

Problem: every push ran the suite on Linux, macOS and Windows. Hosted macOS and Windows
runners are charged at several times the Linux rate in a private repository, and there the
matrix used a month's included usage in twelve days. With a zero budget, no hosted job then
started until the next month, so nothing was tested in CI at all.
Options: pay for more usage; keep the matrix on every push and accept the block; a
self-hosted runner, which leaves a service on a workstation that runs workflow code; or run
macOS and Windows less often.
Decision: Linux runs on every push. macOS and Windows run on pushes to the default branch,
and on every run in a public repository, where hosted runners are free. A pull request from
a branch of the same repository no longer starts a second run; one from a fork still does.
Consequence: in a private repository, a break that shows only under bash 3.2 or Git Bash is
found after the branch reaches the default branch, not before. Some guard cases run on
Windows only, so run `bash tests/run-all.sh` under Git Bash before landing a guard change.
There is no local stand-in for the macOS job.
Verification: the workflow parses as YAML and the full suite passes locally on Windows. In a
private repository a branch push started one job, on Linux, and a default-branch push
started all three. Hosted jobs were blocked when this was written, so those runs show the
jobs being created, not passing: check the first runs after the usage reset.

## 2026-11-15: the public identity is the GitHub handle

Problem: the licence, the three manifests and the release scanner each carried the owner's
personal name. The scanner listed it as a marker to catch, split into pieces, and its tests
spelled it the same way, so the check that was meant to keep the name out of the repository
published it.
Options: keep the name as an allowed author credit; hash the marker; or carry no personal
name in the tree and take name terms only from the owner's private redaction list.
Decision: credit the handle `FantasticSalad` in the licence and manifests, remove the name
from the scanner's built-in markers, and use an existing workflow marker as the test fixture.
The scanner's exemption for copyright and author fields stays, so a credit is still not
scanned against built-in markers; private-list terms are still checked everywhere else.
Consequence: a scan without the private list no longer catches the owner's name. That check
now depends on the private list and on the publishing procedure, both kept outside this tree.
Verification: no personal name remains in any tracked file outside the internal release
record; the 11 scanner tests, all 41 Node tests and every shell suite pass; both Claude
manifests pass strict validation.

## 2026-11-13: supervise Windows guard startup outside Node

Problem: the Node-based bootstrap cannot emit a denial when Node itself fails to start.
Options: accept the native host's error behavior, change machine controls, or run a bounded
supervisor independently of Node and explicitly deny when the bridge cannot complete.
Decision: on Windows, register a complete literal PowerShell command that supervises Node.
It reads bounded input, waits at most 18 seconds internally, bounds child output, requires
one positive completion token, and emits a fixed valid denial after any other outcome.
The native timeout is 40 seconds. Keep the existing non-Windows command experimental.
PowerShell policy blocks script files here; the template is used at authoring time only.
The registered command contains the complete reviewed code; no runtime file evaluation,
script policy override, native trust bypass or settings change is used. Package preflight
requires the exact template-generated command. The installed candidate needs native review.
Verification: synthetic inline PowerShell tests cover normal allow/deny, missing runtime,
Node preload crash, empty/extra/nonzero output, excessive input/output and internal timeout.
Outer-shell startup, disabled/untrusted hooks, host-level timeout and detached process
containment remain separate native limits; this fix does not establish unattended support.
Integrated verification: 41 Node tests and all shell suites pass. Older path/recovery fixtures
now provide synthetic fresh quota and matching ownership instead of assuming cached quota
or markers suffice; the odd-path fixture cannot contact the real quota client. The installed
v8's 48 files match its inventory. After the initial rejection for exact-v7-only authority,
the owner explicitly approved the two v8 hooks and their exact hash. Native /hooks trusted only
those two definitions; fresh metadata confirms enabled/trusted with zero errors. Inactive
native use succeeds. The startup crash and missing-lock cases emit explicit denial and no
command item; the crash reports protectedFailureObserved=true and failedHook=false.
Denied-call input is still unverified. The observed Windows startup bug is closed for private
integration while broader native acceptance and public release gates remain open.

## 2026-11-12: retain the native acceptance block after an interpreter crash

Problem: native discovery and trusted explicit denials do not establish behavior when
the hook interpreter fails before the denial bootstrap runs.
Options: infer safety from happy-path denials, add another JavaScript catch, or test the
failure with a harmless native command and retain the independent enforcement gate.
Decision: preserve the installed definitions and native controls; inject a synthetic Node
startup crash only in a disposable read-only client. Keep unattended Codex unavailable
when the host proceeds after hook failure. A wrapper inside the failed interpreter cannot
enforce the missing boundary; native mandatory enforcement or an independent constrained
execution environment must be evaluated before further unattended acceptance.
Verification: both approved hooks are enabled/trusted; native context and inactive behavior
work, and four guard blocks are observed. Denied calls lack command execution metadata,
so exact intercepted-call coverage is unverified. The crash causes failed SessionStart/PreToolUse
events and the harmless command exits 0. The regression is an acceptance failure, not a
passing test. See docs/NATIVE-ACCEPTANCE.md and opt-in tests/native-runtime.mjs. No settings,
threshold, credit operation, public release or unrelated hook change was made.
The package allowlist includes the acceptance document so the installation guide's new
link resolves in future prepared payloads. The currently installed v7 payload stays intact.

## 2026-11-12: give git Windows paths, so items stay inside the burn home

Problem: Git Bash doesn't convert a `/c/Users/...` path containing an apostrophe when it
starts a native program, and git and Node then read it as `C:\c\Users\...` or, for `/tmp`,
`C:\tmp\...`. With the default burn home (`~/.burn-my-usage`) under a profile folder such as
`O'Brien Desktop`, `work-item.sh` created item worktrees under `C:\tmp\...`: outside the burn
home, where the guard's folder rules don't expect them. `repo-check.sh` failed on a root
like `~/code`, and `start.sh` couldn't read its commit. Found by the new CI step that runs
the suite from a folder with a space and an apostrophe, after the F1 change landed.

Options: tell users not to have apostrophes in their profile (they can't easily change it);
convert at each git call; normalise the inputs once.

Decision: `lib.sh` converts the burn home to `C:/...` form once (`cygpath -m`, Windows only),
which covers every script that sources it. `work-item.sh` converts a repository argument in
Git Bash form, `repo-check.sh` each root, and `start.sh` the plugin root it hands to git.
The guard and the status line script are unchanged: they compare paths and write files in
bash, which handles either form.

Verification: tests/odd-path.test.sh gains four checks (repo-check under a root with an
apostrophe; the item worktree created inside a default burn home under such a profile, and
git agreeing where it is; start.sh's commit from such a checkout). All four fail on the
previous code and pass now; the full suite passes from the normal path and from a folder
with a space and an apostrophe.

## 2026-11-12: BURN IT ALL raises one run's stop line, armed only by the user

Problem: users asked to let a run go past `stop_at` to 100% when they choose (new-user review
F11). The stop line is the product's cost control: the guard refuses writes once `usage.sh`
says stop, and `stop_at` is capped below 100 so headroom is the default. A run must never be
able to raise it for itself, and a raise must not become a standing default.

Options: (a) an inbox card that raises the line for the next run; (b) the run asks at the
line and waits; (c) the user types a phrase that a UserPromptSubmit hook sees, arming the
current run.

Decision: (c). (a) is a run late; (b) leaves an unattended run waiting, the stuck state the
question-tool block exists to prevent. A UserPromptSubmit hook only ever sees the user's own
message, so the run can't forge it by claiming consent. The message must be exactly `BURN IT
ALL` (capitals, optional ! or .), so mentioning it doesn't arm it. The hook writes
`<burn home>/burn-it-all/<session>`; `usage.sh` uses 100 (wrap at 99) only while that session
holds the run lock; `stop.sh` deletes it; `start.sh` drops an arm older than an hour, so
one typed between runs applies only to the next run in that session. The guard treats the
folder as a run control (no file-tool or shell writes) and refuses any shell command naming
`burn-it-all`, so the run can't feed the hook a made-up message. `config.md` is untouched.
The hook warns that extra usage must be off: sampled usage can overshoot 100%, and the hook
can't see billing settings.

Limits: like the other run controls, a script the run writes elsewhere and executes could
create the file; the guard is a seatbelt, not a sandbox. A run working on this repository
can't name `tests/burn-it-all.test.sh` in a command (run-all.sh still runs it). Every
message in every session now starts one bash for the hook (about 40 ms on Windows) and
exits after a substring check. Codex runs get their own mechanism, built separately; this
hook arms Claude Code runs only. Setup now opens with an explicit cost check (subscription,
not per-token billing; paid extra usage off or capped) and a no-liability disclaimer the
user must acknowledge, repeated in the README.

Verification: tests/burn-it-all.test.sh, 31 synthetic checks covering the exact phrase,
other sessions, the 100% line and wrap window, guard refusals (file tool, touch, redirect,
piping into the hook), removal at stop, the pending arm and its one-hour expiry, and
malformed input. The hook's JSON output has not yet been checked in a live Claude Code session.

## 2026-11-12: refuse to start a run without a usable roots.txt

Problem: a new-user review (new-user review F6) read `[ -s roots.txt ] || return 0` in the
guard as "allow everywhere when roots.txt is missing". Testing showed the opposite:
`outside_roots` returning 0 means "outside", so the guard refuses every write outside the
burn home and temp. It fails closed. But `start.sh` still started a run in that state, which
could then change nothing in any repository, and the comment above the function implied
the check only applied "when setup wrote roots.txt".

Options: leave it (safe but a wasted run); make the guard treat a missing file as an error
of its own; refuse at start.

Decision: `start.sh` refuses with `NO_ROOTS` and creates nothing (no marker, lock or run
folder) unless roots.txt has at least one absolute path, matching the existing `NO_CONFIG`
refusal. The guard is unchanged; its comment now says it fails closed.

Verification: scripts.test.sh adds six checks that fail on the previous `start.sh` and pass
now; guard-paths.test.sh pins the fail-closed behaviour for a missing and an empty roots.txt
(Write and redirect), against a listed root outside temp as the control.

## 2026-11-12: read quoted paths with spaces and apostrophes as the shell does

Problem: on the first real run, with the burn home under a Windows profile folder whose name
has a space and an apostrophe, the guard refused the run's own cleanup and a redirect into
the burn home (new-user review F15). Reproducing it found three defects, two of which
refused too little:

1. Every path was unquoted twice (`check_delete`, the file-mutator check, `--git-dir=` and
   redirect targets unquoted a word and then passed it to `resolve_dir`, which unquoted
   again). The second pass dropped an apostrophe that the first had correctly kept, so a
   path in the burn home no longer matched it. Over-refusal: `rm -rf` inside the run's own
   `worktrees/`. Under-refusal: `rm "<home>/config.md"` skipped the run-control check.
2. The old unquote dropped every quote character, including one inside the other kind of
   quote (`"O'Brien"`).
3. A redirect target was only its first space-separated word, so
   `> "C:/x/my dir/.github/workflows/ci.yml"` was checked as `C:/x/my`. Over-refusal for a
   good path under a spaced root; under-refusal for CI workflows, agent settings or other
   protected files below any folder with a space.

Options: (a) tell users not to put the burn home or roots under paths with spaces or
apostrophes; (b) fix the parsing.

Decision: (b), since (a) leaves the under-refusals for anyone whose repos sit under such a
path. `unquote` now keeps a quote that sits inside the other kind, with the previous
behaviour unchanged for words holding only one kind of quote and for backslashes.
`resolve_path` resolves an already-unquoted word, and the four callers that had unquoted use
it. The redirect scanner joins a quoted target across the words it spans before checking
it; if the quotes never close, it checks the first word as well, as before, so a malformed
command is judged at least as strictly as it was.

Verification: tests/guard-quoting.test.sh, 13 synthetic cases with a home and a root whose
names have spaces and apostrophes; 9 fail on the previous guard (four of them
under-refusals) and all pass now. The full suite and replayed trace cases pass.

## 2026-11-12: a failed worktree removal must not leave a run unable to stop

Problem: on a first real run with a OneDrive burn home, `git worktree remove` failed with
"Permission denied" after git had already deleted the worktree's admin folder. `work-item.sh
finish` exited under `set -e` before releasing the ownership record, `stop.sh` refused while
any record existed, and the guard (correctly) refused the run's own edits to `owned/`. No
documented command ended the run; its guard stayed on until the user deleted state by hand
(new-user review F18).

Options: (a) force-remove the worktree; (b) have `stop.sh` silently drop any record it can't
match; (c) release ownership as soon as the backup verifies, report a leftover folder, and
give `stop.sh` an explicit, narrow `--release-orphans`.

Decision: (c). Force removal could delete files the user's tools are holding, and silent
dropping would weaken the "save before stop" rule. `finish` now records "State: saved" and
releases the record once the bundle verifies, then tries the removal and prints
`LEFTOVER=<path>` for a user job if it fails. `--release-orphans` releases only records whose
path is no longer the top of a git worktree, checks every record before changing any, and
still refuses while a live owned worktree exists. It deletes no folders. Commits live in the
repository, not the worktree folder, so no saved work can be lost; uncommitted files in a
leftover folder stay on disk.

Verification: tests/recovery.test.sh uses a git shim that reproduces the OneDrive failure.
16 of its 23 checks fail on the previous code and all pass now; the full suite passes.

## 2026-11-11: select the compatibility manifest for native hook discovery

Problem: the installed skill was visible but native metadata omitted both hooks when the
portable manifest selected them through its inline OpenAI extension.
Options: copy hooks into shared user configuration, rely on the default hook filename, or
use the documented compatibility fallback and keep host definitions separate.
Decision: retain source portable identity unchanged, but prepare a compatibility-only Codex
payload selecting hooks/codex.json from .codex-plugin/plugin.json. Preserve the canonical
portable manifest at docs/portable-plugin.json in that payload, where native loading does
not select it. Enforce matching name, version and description during package checks.
Preserve Claude's manifest and hook file.
Verification: model-free native probes first compare six layouts on both clients, then
isolate the schema-bearing portable root selector using additional controlled variants.
It suppresses hooks even with compatibility/default-file declarations. The compatibility-only
payload exposes both hooks as untrusted in the normal profile. Temporary uniquely named
fixture registrations in the normal profile are removed by the probe. No trust bypass,
security-default change or authentication-store access is used. Discovery does not establish
trust, native enforcement or unattended acceptance.

## 2026-11-11: refresh Codex quota and preserve verified recovery ownership

Problem: reusing a saved quota sample can miss exhaustion, failed deletion can leave an
old go sample readable, and a marker alone does not establish ownership of an interrupted
run. Failed lock removal can also lose its owner after guard markers have been removed.

Options: shorten cache age and best-effort deletion, or require a fresh supported quota
response for every authorization check and verify recovery ownership independently.

Decision: call only initialization and the supported quota-read method through a bounded
native client subprocess. Use only its new validated result, require both five-hour and
weekly windows and honor service-reported reached limits. Do not redeem resets or retain
account identities or raw diagnostics. Snapshot inspection never authorizes work. Require
matching lock/provider/session for item operations, go for new work, and preserve owner
and marker backups until stop releases the lock. Existing owners may still save work at
stop or unknown. Keep native sandbox, approval and trust controls unchanged.

Verification: synthetic tests cover transport/protocol/output/timeout/termination failures,
missing windows, reached states, failed storage/invalidation, exhausted/unknown quota and
interrupted lock removal. A native quota read succeeded and returned stop. Installed native
skill discovery succeeded but package hook discovery failed on the tested clients; native
enforcement and unattended acceptance remain blocked. A read-only diagnostic makes that
boundary explicit. The private release record retains exact results and remaining gates.

## 2026-11-11: bind native Codex hooks without changing installed controls

Problem: the offline guard expects a normalized envelope and explicit provider identity,
while native Codex events use their own shell/patch fields and supply session identity.
An installer that silently edits existing controls or copies the development repository
could expose private history or create a false impression of native enforcement.

Options: rely on shell-expanded host variables and the Claude hook definition, or package
a separate native bridge and prepare a review copy with explicit runtime contents.

Decision: the portable manifest selects only the Codex hook definition. Startup returns
validated resource/recovery context without creating a run. The tool bridge validates native
session and ownership state, binds provider identity itself, preserves directory semantics
and refuses unsupported overrides. Invalid partial locks and orphaned matching markers
refuse calls. Child-process failures produce denial feedback, never permission grants.
An environment-reading Node bootstrap resolves package paths without shell interpolation.
Preparation creates a new allowlisted copy, local marketplace catalog and checksum inventory;
it never edits existing client settings, installs a plugin or trusts a hook.

Verification: synthetic native events, startup side effects, exact registered shell commands,
prepared-copy contents and refusal paths are tested locally. Package checksums are not an
authenticity signature. Native discovery/trust, host errors/timeouts and unhooked interactive
or hosted tool paths remain acceptance gates; the bridge cannot assert host fail-closed
behavior. Exact results are retained in the private development release record.

## 2026-11-11: separate the shared workflow from host enforcement

Problem: the task workflow is reusable, but its Claude variables, tool vocabulary, session
markers and usage feed cannot establish safe operation in another agent host. Reusing a
Claude quota sample for Codex or accepting only the first target of a multi-file patch
would silently weaken controls.

Options: copy the skill for each host, rename Claude references without changing runtime
contracts, or share the workflow and policy while translating host inputs explicitly.

Decision: keep one shared workflow and small host adapters. Preserve the Claude integration;
add experimental Codex event translation and explicit quota ingestion without installing a
native hook or collector. Scope identity and quota data to the provider and serialize runs
with one burn-home lock. Refuse malformed or unsupported adapter events, validate every patch
target and retain the existing sandbox and approval controls. Native integration acceptance
is deferred; no unattended Codex support claim follows from this implementation.

Verification: synthetic lifecycle, usage and guard tests exercise the shared contracts;
the exact results and remaining runtime gates are recorded in the development release
record. No native session stores or credentials are test inputs. Native discovery, installed
tasks, live quota refresh, continuation and host hook-failure behavior remain separate gates.

## 2026-11-05: review metadata in public deliverables

Problem: a history-free snapshot preserves file contents, and a snapshot helper
can still inherit dates from its source commit. Text scanners do not inspect
binary metadata or archive headers. Options: rely on source scans, or review
the final distributed files and their container metadata as a separate gate.
Decision: require the separate review, descriptive screenshot names, documented
constant archive dates and public-only source ancestry. Keep internal evidence
and development provenance out of public deliverables. Preserve actual Git
event dates and required source attribution. Internal preparation steps remain
in the private release records.
Verification: source review identified inherited dates in the legacy preparation
helper. Its outputs remain private pending a corrected date policy and review.
No packaging implementation or publication occurred in this documentation task.

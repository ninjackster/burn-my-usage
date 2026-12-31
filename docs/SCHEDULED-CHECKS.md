# Proposal: recurring checks between runs

Status: proposal, 2026-11-22. Nothing here is built.

## The gap

Recurring checks (`recurring.md`) run only at the start of a burn run. A week with no spare
usage means no run, so a weekly check lapses and nothing says so. When the next run does
happen, it spends the start of its budget catching up on checks rather than on the queue.

Some checks also need something an unattended run doesn't have by default: a server reached over
SSH, a mail connector, or the user's eye on what comes back. Since this was written a user can
opt in to the first two (`guard-allow-ssh.txt`, and recurring check 7 for mail). Checks nobody
opted in to stay in a separate routine run by hand, and the burn inbox never hears about them.

## What it would do

An optional schedule that runs **only the recurring checks that are due**, between runs:

- Read-only. A scheduled pass reports. It never builds, commits, pushes or merges. Anything
  that needs fixing becomes a wishlist line or an inbox card for the next run, the way a
  check's findings do today.
- Same files. It reads cadences from the burn home's `recurring.md`, writes results to
  `INBOX.md`, and updates **Last run** and **Last result** in `recurring-state.md`, so the next run doesn't
  repeat a check that just ran.
- Same limits. The guard and the leak check apply. It refuses to start when usage data is
  missing or below the user's floor, as a run does, and it stops after the checks.
- Due cards for hand checks. A check marked `manual` isn't run. When it falls due, the pass
  writes one job card ("weekly server check is due, last run 9 days ago") so the hand routine
  is visible in the same inbox.

## How it could be scheduled

1. **Local scheduler (recommended first).** A cron entry, or a Windows Task Scheduler task,
   that runs headless Claude Code with the plugin in a `checks` mode. It runs where the burn
   home lives, so it reads and writes the same files with no syncing.
2. **Cloud routine.** A scheduled cloud agent can't see a local burn home, so it would need
   the home in a private repo or a results file the next local run picks up. It's more
   moving parts. Worth it only for users who already keep the home in Git.

## Open questions

- One schedule per machine: two machines sharing a burn home through a sync folder would run
  every check twice and race on `recurring-state.md`. A lock file in the home, or one machine named
  in config, would settle it.
- Whether `checks` mode should also refresh the inbox page, or leave that to the next
  interactive "show inbox".
- How a user switches it off: removing the scheduled task is enough, but `stop` could
  remind them it exists.

## Origin

A user's weekly review of their daily digest waited on unattended runs and went missing
whenever a week had none. Moving it to a cloud routine wasn't possible, because it needed the
server and the user's mail. This proposal covers the general case: scheduled checks that need
neither, and a visible "due" card for those that need both.

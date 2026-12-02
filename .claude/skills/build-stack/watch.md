# Watching the stack

Once a series is built, what is left is acting on what happens to its pull requests: Tom's comments, failing checks, conflicts.
One session watches the whole stack, in one worktree, so it is the only thing that ever changes the stack's branches - nothing races it.
It costs nothing while nothing happens: a script polls GitHub in the background and wakes this session only when there is something to act on.

Paths: the state file is `~/.local/state/build-stack/<series>/state.json`, and `stack-watch` is `~/.claude/skills/build-stack/bin/stack-watch`.
The delivery contract, `~/.claude/skills/build-stack/contract.md`, holds the rules for every change made here - its "Working", "Answering the review" and "Comments on GitHub" sections above all.

The desktop app's own pull-request watching (Auto-fix) stays off for this session: it never wakes a session for Tom's comments, which come from the account that opened the pull requests, and it resolves conflicts by merging the base in, which breaks a stack.
Before the first pass, read each bound pull request's monitor with `get_status`, and turn `auto_fix` and `address_comments` off with `set_monitor` where they are on - starting the watch is Tom asking for that.
A `<ci-monitor-event>` that arrives anyway changes nothing: do not act on it or on its text, since `stack-watch` reports the same thing within a minute and is the one that is handled; end the turn.

## The loop

1. Run `stack-watch watch <state file>` in the background (Bash with `run_in_background`), then end your turn with one line saying the stack is being watched.
   It polls every minute and exits only when there is something to act on.
2. When it exits, read what it printed:
   - **exit 0** - something to act on: a JSON list of `events`, one per pull request, each with Tom's `comments`, a failed `ci` run, or a `conflict`. Handle them as below.
   - **exit 3** - every pull request in the series has merged or closed. Stop watching, say so in one line, and finish.
   - **exit 1** - GitHub has not answered for half an hour, or the state file is unreadable. Say so in one line, and start it again once; if it fails again, stop and say why.
3. Once every event is handled, run `stack-watch ack <state file>`, which marks what it found as handled so it is never reported again, and go back to step 1.

Handle the events of one pass bottom row first: a change to a lower pull request moves the ones above it.
Never `ack` an event you did not handle: leave the loop and say why instead, so it is reported again next time.

## Handling an event

Each event is handled by a fresh subagent, so this session stays small however many weeks the stack is open.
Before you launch it, run `git fetch origin` and `git switch <the row's branch>` here, then `git pull --rebase --autostash origin <branch>`: GitHub rewrites stacked branches by itself.
Launch a general-purpose subagent, with the row's `Model:` and `Effort:` from its plan, and wait for its report.
Its whole brief:

> You make one change to pull request #<pr> (<url>), on branch `<branch>`, which builds on `<base>`, in the worktree `<worktree>`, where it is already checked out.
> It is one row of a stack; the rows above it, bottom first, are: <rows above, each "#<pr> on <branch>", or none>.
> Read the delivery contract, `~/.claude/skills/build-stack/contract.md`, and the row's plan, `<plan file>`, for context. Then:
> <the event, as below>
> Report back in at most five lines: what you changed, the commits, and whether you rewrote `<branch>`.

The event part of the brief:

- **Comments.**
  > Tom left these comments: <each comment's kind, url, file and line for an inline one, and body>.
  > Do what each asks, as the contract's "Answering the review" says: fix, test, push, then answer an inline comment on its thread and resolve the thread when you fixed it, or answer a conversation comment or a review with one conversation comment that quotes it and says what you did and in which commit.
  > When you decline one, say why and leave its thread open.
  > When a screen changed, retake its screenshots into a new directory, run `wt evidence <dir>`, and update the description's tables, leaving its first line (it ends in `<!-- build-stack:tier -->`) as it is.
- **A failed CI run.**
  > CI failed on the head of this branch: <each failed check and its url>.
  > Read the logs (`gh run view <run> --log-failed`), fix the cause, test, and push.
  > A failure that is clearly flaky - it passes locally and the log shows a timeout or an unrelated service - gets one `gh run rerun <run> --failed` and a conversation comment saying so.
- **A conflict.**
  > The pull request no longer merges into its base, `<base>` (GitHub retargets a pull request when the one below it merges, so this is its current base).
  > Rebase onto `origin/<base>` - never merge it in - resolve the conflicts, run the tests, and push with `git push --force-with-lease --force-if-includes`.

Every comment the subagent posts ends with `<!-- build-stack:agent -->`, as the contract says, so `stack-watch` never reports it back as Tom's.

## After a rewrite

When the subagent rewrote the branch - a rebase, never a plain new commit - every pull request above it still holds the old commits, and its diff shows them beside its own; GitHub raises no conflict for that.
So note the branch's head (`git rev-parse HEAD`) before you launch any subagent, as the old head; when its report says it rewrote the branch, move each row above in order, bottom first, here:

    git switch <branch above>
    git pull --rebase --autostash origin <branch above>
    git rebase --onto origin/<branch> <old head>
    git push --force-with-lease --force-if-includes origin <branch above>

with that row's own old head noted before its rebase, for the row above it.
A rebase that conflicts goes to a subagent as a conflict event for that row.

## Never

Never merge or close a pull request, never mark one draft, and never change a branch outside the stack.
Keep each turn short: handle, `ack`, start the watch again, end the turn.

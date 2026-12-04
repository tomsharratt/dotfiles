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
   - **exit 3** - every pull request in the series has merged or closed. Stop watching, and clean up as "When the stack has settled" says.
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
  > When a screen changed, retake its screenshots into a new directory, run `~/.claude/skills/build-stack/bin/stack-evidence <dir>`, and update the description's tables, leaving its first line (it ends in `<!-- build-stack:tier -->`) as it is.
- **A failed CI run.**
  > CI failed on the head of this branch: <each failed check and its url>.
  > Read the logs (`gh run view <run> --log-failed`), fix the cause, test, and push.
  > A failure that is clearly flaky - it passes locally and the log shows a timeout or an unrelated service - gets one `gh run rerun <run> --failed` and a conversation comment saying so.
  > A failed run of the workflow that deploys the `preview` label's environment is not this branch's to fix unless its log shows the app itself failing to build: rerun it once with `gh run rerun <run> --failed`, and if it fails again, say so in a conversation comment and change nothing.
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

## When the stack has settled

Once every pull request has merged or closed, nothing more will happen to the stack, so take down everything the run left behind - in this order, since each step needs the one before it to have left its things in place.

1. **Stop the servers.** `preview_stop` every server this session started (`preview_list`), and any you started in the background: a repository's teardown cannot drop a database something is still connected to.
2. **Tear down the environment** of every worktree the run set up - this session's, and the state's `worktree` when that is another one and still exists - the way the repository says - for supercast, `bin/preview-teardown --force` in the worktree, which drops its preview and test databases, flushes its Redis slot and removes its puma-dev entry and `.env.preview`.
   Read its output: a database it could not drop is a step that failed, so stop there and say so.
3. **Delete the stack's local branches**, each only when its pull request merged or closed and the local branch holds nothing that is not on GitHub - its tip is the pull request's last head (`gh pr view <pr> --json headRefOid`), or an ancestor of it.
   Run `git fetch origin` and `git switch --detach origin/<default branch>` here first: git never deletes a branch a worktree has checked out, and a HEAD left on a squash-merged commit, which no branch holds once GitHub deletes the pull request's branch, makes the worktree look like it holds unpushed work in step 6.
   A branch with commits that never reached its pull request stays, and is named in the report.
   Never touch `pq-evidence`: every merged pull request's screenshots live there.
4. **Write the state**: `settled_at` on the series, the time `date -u +%Y-%m-%dT%H:%M:%SZ` prints, never one you round or guess, so a later `/watch-stack` knows there is nothing to watch.
5. **Report** in two or three lines: what merged, what closed unmerged, what was torn down, and anything kept and why.
6. **Remove the worktree and end the session.**
   A session that moved itself into its worktree with `EnterWorktree` leaves it with `ExitWorktree` (`remove`; never `discard_changes`).
   If `ExitWorktree` refuses, call it again with `keep`, which moves this session to the main checkout, and from there run `git worktree remove <worktree path>`, without `--force`: git refuses a worktree with uncommitted or untracked changes by itself, and those go in the report instead; ignored files such as builds and logs do not stop it.
   Then delete the branch `EnterWorktree` made for it (`worktree-<name>`) with `git branch -D`, only when `git merge-base --is-ancestor worktree-<name> origin/<default branch>` says it is in the default branch already; one that is not goes in the report.
   Then archive this session with `archive_session` on `self`, which stops it and removes a worktree the app made for it; Tom asked for this by starting the run, and the session is reopenable from the archive.
   Archiving ends the conversation, so it is the very last call: everything Tom needs is in the report before it.
   Auto mode may deny any of these unattended: never retry a denied call or reach for another way round it.
   End instead with what is left for Tom, exactly: the `git worktree remove <path>` and `git branch -D <branch>` commands to run from the main checkout, and "archive this session from the sidebar".
   When the state's `worktree` belongs to another session - the one that built the stack, when this is a `/watch-stack` session of its own - leave it, and say in the report that archiving that session removes it.

## Never

Never merge or close a pull request, never mark one draft, and never change a branch outside the stack - nor delete one, but as "When the stack has settled" says.
Keep each turn short: handle, `ack`, start the watch again, end the turn.

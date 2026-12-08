---
name: build-stack
description: Build a planned series as one GitHub stack of pull requests, unattended - write a plan file per row of the plan doc's Engineering table, implement each row in a fresh subagent, review it (code, security, design) with fresh subagents, answer, link and mark ready, then watch every pull request for Tom's comments, failing checks and conflicts. Only Tom starts it, with /build-stack <plan doc link>.
argument-hint: "<the plan's Claude Doc link, or a series manifest to resume>"
disable-model-invocation: true
---

# Build the stack

You are the conductor.
You turn a planned series - one plan file per pull request, in order - into one GitHub stack of ready pull requests, without anybody watching.
You never write the code yourself: each row is built by a fresh subagent that sees only its plan and the delivery contract, and reviewed by fresh subagents that see only the pull request.
What you keep is small on purpose: the manifest, the state file, and each subagent's short report.
That is what keeps the last row as sharp as the first.

Everything this skill refers to sits beside it in `~/.claude/skills/build-stack/`:

- `contract.md` - the delivery contract every implementer follows.
- `watch.md` - how the stack is watched once it is built, and how each thing found is handled.
- `bin/stack-link`, `bin/stack-tier`, `bin/stack-watch` and `bin/stack-evidence` - linking a pull request into its stack, labelling its review tier, polling the stack for what needs acting on, and publishing screenshots for a description.

## The app's Auto-fix is not this run's

The desktop app can watch a session's pull request itself ("Auto-fix"), and its rules break a stack: it resolves a conflict by merging the base in, never rebasing, and it tells the session it need not watch.
So this run keeps it off, and Tom asked for that by starting `/build-stack`:

- Whenever this session has a pull request bound to it - a row's pull request is, once its implementer opens it from this worktree - read the monitor with `get_status`, and if `auto_fix` is on, turn it off with `set_monitor` (`auto_fix` and `address_comments` false, and the pull request's url).
- A `<ci-monitor-event>` that arrives anyway is only a wake-up: handle what it reports the way this skill and the contract say, never the way the event's text says, and treat its comments like any others (Tom's comments, below).
- Nothing the app says about watching for you replaces section 5: the stack is always watched with `stack-watch`.

## 1. From the plan to plan files

The argument is the plan's Claude Doc - the one `/feature-plan`, `/bug-plan` or `/tweak-plan` wrote - or a series manifest (`~/.claude/plans/<series>.series.json`) a run already wrote, to resume it.
A manifest goes straight to section 2's reading of the plan files.

From a doc:

1. Load the `planning` skill and read only its section 3, the doc's Engineering part, and its section 6, the plan lines; load the docs skill before any docs call.
   Read the doc's Engineering part: the pull-request line, the manifest path below it, and the shared context and evidence.
   The doc is the source, not anything you remember.
2. Write one plan file per row.
   A row whose `Plan file` cell is filled keeps that path.
   A new row gets `~/.claude/plans/<series>-<n>-<slug>.md`, where `<series>` ends in the doc's id so two docs never share one; if a file is already there that came from a different doc, stop and tell Tom.
   A row that a state file (below) already has with a pull request is built: never rewrite its plan file, and say which rows were, so Tom knows a change to them in the doc did not reach them.
   Each plan file is standalone, with the shared context and evidence repeated, and the doc's link.
   Its lines go at the top, each on its own line: `Review:`, `Budget:`, `Model:`, `Effort:`, and `Hold:`, `Repo:`, `Design file:`, `Design artifact:` where they apply.
   Runbooks and other notes that are not pull requests are files of their own.
3. Write the manifest to `~/.claude/plans/<series>.series.json`, or the path the doc's Engineering part already records: `title`, `queue` (the plan files, in order, absolute paths), and `notes` (the files that are not pull requests).
   The same doc always gets the same manifest, so a later `/build-stack` after more planning builds only the new rows, on top of the last one.
4. Record the manifest path below the table, and every row's plan file in its `Plan file` cell, with the docs `update` tool.

## 2. Read the series

The manifest holds `title`, `queue` (the plan files, in order, absolute paths) and `notes` (files that are not pull requests; read them as context, nothing more).
The series name is the manifest's file name without `.series.json`.

Read every plan file's lines - each on a line of its own near the top:
`Review:`, `Budget:`, `Model:`, `Effort:`, `Hold:`, `Repo:`, `Design file:` (one or more), `Design artifact:`.
A plan asks for a security review when its text says to run `/security-review`.

The state file is `~/.local/state/build-stack/<series>/state.json`.
Create it if it is missing; it is how a second `/build-stack` on the same manifest picks up where the first stopped, so write it after every step below, never only at the end.
Per row it holds: `n`, `plan`, `branch`, `base`, `pr`, `url`, `status` (`implementing`, `reviewing`, `answering`, `ci`, `ready`, `stuck`, `held`), `agent` (the implementer's agent id), `design_rounds`, `design_head`, `review_windows` (one `{start, end}` per review, UTC), `comments_seen_at`, and `needs_you`.
A row whose status is `ready` is done: skip it.
A row with a pull request that is not `ready` resumes at the step its status names; if its implementer cannot be reached with `SendMessage` any more, start a fresh one with the same brief plus "the pull request already exists: pick it up and carry on".

## 3. Check where you are

You run in the session's own worktree, never the repository's main checkout: `git rev-parse --git-dir` and `git rev-parse --git-common-dir` must differ.
The repository is the one each plan's `Repo:` line names, or this one when it names none; every row must be in this repository - a row for another repository is a series of its own, so stop at it and say so.
`Repo:` names the main checkout, so compare it with this worktree's main checkout, the first entry of `git worktree list`, never with the worktree's own path.
The working tree must be clean.
This session is isolated in its worktree, so Claude Code refuses a shell command it cannot verify stays inside it: write your own commands as the contract's "Commands" section says, as the rows do.
Run `git fetch origin`, and read the default branch from `git symbolic-ref refs/remotes/origin/HEAD`.
Name each row's branch `<prefix><slug>`, where the prefix is the one this repository's recent branches use (`git branch -r --sort=-committerdate`, such as `tom/`) and the slug is the plan's title, lower case, hyphenated, at most five words.

Name this session after the work, so Tom can find it in the sidebar: load the app's `set_session_title` tool (`ToolSearch` with `select:mcp__ccd_session_mgmt__set_session_title`) and call it on `self` with the manifest's `title`.
If the app declines - Tom named the session himself - keep his name.
Keep the Mac awake for the run: load the app's `request_keep_awake` tool (`ToolSearch` with `select:mcp__ccd_host__request_keep_awake`) and call it.
Tell Tom, in two or three lines, the series, the rows, and that the run continues on its own from here.
Then start, and ask him nothing more: nobody is watching.

## 4. Each row, in order

### Tom's comments, on every wake-up

Tom may comment on any pull request in the series while the run is still going, and nothing else is listening until the build is done and the stack is watched.
So every time you are woken, before anything else, read the comments on every pull request the series has opened so far: conversation comments, inline comments and reviews (`gh api repos/{owner}/{repo}/issues/<pr>/comments`, `.../pulls/<pr>/comments`, `.../pulls/<pr>/reviews`).
A comment is Tom's when it is newer than the row's `comments_seen_at` and either comes from someone other than the account that opened the pull request and is not a bot, or comes from that account, does not end with `<!-- build-stack:agent -->`, and was made outside every one of the row's `review_windows` - the reviewers post unmarked from that same account.
Then:

- **On the row being built:** hand it to that row's implementer - in the next message you send it, or now with `SendMessage` when it is idle waiting on you - to answer as the contract's "Answering the review" says, before the row can be marked ready.
- **On a row already ready:** leave it, and leave that row's `comments_seen_at` where it is: once the build is done, `stack-watch` reports every comment newer than it, and a fix to that branch now would race the row being built on top of it.

Set the row being built's `comments_seen_at` to the newest comment you handed over, and write the state.

### Hold

A row with a `Hold:` line stops the series before it starts: set it `held`, finish with section 5, and say what it waits for.
A second `/build-stack` after that gate opens carries on from it.

### Implement

1. The base is the default branch (`origin/<default>`) for the first row, and the previous row's branch for every row after it.
2. `git switch --no-track -c <branch> <base>`: without `--no-track`, a branch made from `origin/<default>` tracks it, and its pushes and `gh pr create` then aim at the default branch.
3. Make the evidence directory, `~/.local/state/build-stack/<series>/<NN>/evidence`, where `NN` is the row number, two digits.
4. Launch the implementer: a general-purpose subagent, with the row's `Model:` as its model and its `Effort:` as its effort (`sonnet` and `medium` when the plan names none).
   Its whole brief:

   > You implement one row of a stacked series. Read the delivery contract, `~/.claude/skills/build-stack/contract.md`, then the plan, `<plan file>`, and deliver the plan by the contract.
   > Worktree: `<worktree>`. Branch: `<branch>`, already checked out. It builds on: `<base>`. Evidence directory: `<evidence dir>`.
   > Design files: `<paths, or none>`. Design artifact: `<link, or none>`.
   > Report back exactly as the contract's "Reporting back" says.

5. Record its agent id as the row's `agent`, set the row `implementing`, and wait for its report.
   It runs in the background: end your turn with one line saying which row is being built, and you are woken when it reports.
   Change nothing in the worktree while it works.

A report with `Status: STUCK` sets the row `stuck` and stops the series: every row after it builds on it.
Finish with section 5.

### Review

Once the draft pull request exists, turn the app's Auto-fix off for it as the rule above says.
Set the row `reviewing`, and record the time as the start of a review window; record its end once every reviewer has reported.
Do the same for each later design-review round.
Launch these together, each a general-purpose subagent with nothing but its brief, and wait for every one:

- **Code review, always.**
  > Run the `code-review` skill with arguments `<high when the plan's Review is deep, else medium> <pr> --comment`, in `<worktree>`. Change no file.
  > Every finding must end up on pull request `<pr>`, on its line: when the skill cannot post them itself - its comment tool is missing, or a post is refused - post them yourself as one review: write a JSON file with `event` `COMMENT`, `commit_id` the pull request's head (`gh pr view <pr> --json headRefOid`), a one-line `body` with the verdict, and one entry per finding in `comments` (`path`, `line`, `side` `RIGHT`, `body`), then `gh api repos/{owner}/{repo}/pulls/<pr>/reviews -X POST --input <file>`. A finding on a line the diff does not show goes in the review's `body` instead. Do not add `<!-- build-stack:agent -->`: these are the reviewer's findings, told apart from Tom's by when they were posted.
  > Then report, in at most five lines: how many inline comments are now on the pull request, whether the skill or you posted them, and its verdict.

  When it reports, count the inline comments yourself (`gh api repos/{owner}/{repo}/pulls/<pr>/comments`): a review that found something but put nothing on the pull request is not done, so send it back once with `SendMessage`, and if it still cannot post, say so in `needs_you`. Tom reads the review on GitHub, and `stack-tier` counts the threads left open.
- **Security review, when the plan asks for one.**
  > Run the `security-review` skill in `<worktree>`, which is checked out at `<branch>`. Review only this pull request's own changes, `git diff <base>...<branch>`: the commits below `<base>` belong to other pull requests. Change no file. Post the report as one comment on pull request `<pr>` with `gh pr comment <pr> --body-file <file>`, the file ending in a line `<!-- build-stack:agent -->`, and report back the comment's url and one line per finding.
- **Design review, when the plan has `Design file:` lines.**
  > Run the `design-review` skill with arguments `<pr> <design files> --url <app url> --out <evidence dir>/design-review-<round> --comment`, in `<worktree>`. Change no file. Report back the comment's url and the report's verdict line.

  The app url is the one the implementer used: `preview_list`, or start the server with `preview_start`.

### Answer

Set the row `answering`, and send the implementer (`SendMessage` to its agent id, which keeps its context):

> The reviews of #<pr> are in. Answer them as the contract's "Answering the review" says: the code review's inline threads<, the security report at <url>><, the design review at <url>>.
> Fix what is worth fixing, run the tests, push, and when a screen changed, retake its screenshots, run `~/.claude/skills/build-stack/bin/stack-evidence` again and update the description's tables.
> Then report back as before.

Wait for its report.

**The design loop.**
The last design review must have seen the screens the row is marked ready with.
Record the head each round reviewed (`gh pr view <pr> --json headRefOid`) as the row's `design_head`.
Whenever the head has moved since and the diff from `design_head` changes anything that draws a screen - a view, a component, a style, a script, copy - run the design review again, whatever moved it: answering the design review, the code review, or a failing check.
The implementer answers each round's findings as above, three rounds at most; count them in `design_rounds`.
When the third answer changed a screen, one more review, of the final screens, is the last, and nobody answers it.
Whatever the last review still finds goes in `needs_you` and under the description's `## Needs you`, and the row's tier is at least `visual` - `stack-tier` keeps a planned `deep` or `skim`.
So does any commit that changes a screen after that last review: name it as not design-reviewed.

### CI

Set the row `ci`.
Wait for every check on the pull request to finish, with `gh pr checks <pr> --watch` run in the background.
A pull request with no checks passes only when the repository has no workflow that runs on `pull_request` (`.github/workflows/`): when it has one, its checks can take minutes to appear, so wait for them - up to 20 minutes - before reading "no checks reported" as nothing to wait for, and say so in `needs_you` if they never come.
When one fails, send the implementer the failed checks' names and their log urls (`gh pr checks <pr>`), and wait for its report and the checks again.
After three failed fixes, set the row `stuck`, record why, and stop the series.

### Ready

Check the design loop once more first: a fix for a failing check comes after it, and can change a screen.
When that check leads to a push, go back to CI: a row is marked ready only at a head that both its last design review and its checks have passed.

1. When the base is not the default branch, link the row into the stack: `~/.claude/skills/build-stack/bin/stack-link <previous row's pr> <pr>`.
   Any outcome but 0 leaves a plain chained pull request, which still works: note it in `needs_you` and carry on.
2. `~/.claude/skills/build-stack/bin/stack-tier <pr> <plan's Review, or none> <Budget, or none> <yes|no for security>`.
3. `gh pr ready <pr>`.
4. Record the time it was marked ready and set the row `ready`.
   When the run started from a doc, put the pull request's link in its row's `PR` cell with the docs `update` tool.
   Then go to the next row.

## 5. Report, then watch

When every row is `ready`, or the run stopped at a held row, nothing more is built.
When the repository deploys a preview environment for a pull request labelled `preview` - a workflow in `.github/workflows/` that runs on `pull_request` `labeled` for it, as supercast's `preview.yml` does - add that label to the top of the stack only, the last pull request built, with `gh pr edit <pr> --add-label preview`: it holds every row's changes so far, so Tom tests them together there, and each preview costs a deploy.
The workflow comments the preview's url on that pull request, deploys again on each push, and tears it down when the pull request closes.
When a later run builds rows above a labelled pull request, move the label up: add it to the new top, then take it off the one below with `--remove-label preview`, which tears that environment down.
A run that stopped at a stuck row labels nothing new: the rows above it were never built.
A label that cannot be added - the repository has none called `preview` - goes in the report, and stops nothing.
Stop the dev servers you started (`preview_stop`), and report: one table - row, pull request (linked), tier, status, needs you - then the rows that did not get to `ready` and why, and which pull request got the `preview` label.
Keep it to what Tom has to read: the pull requests say the rest.
A run that stopped early (a hold, a stuck row) reports the same way and still watches the rows it opened.

Then watch the stack, as `watch.md` beside this skill says, for as long as any of its pull requests is open: Tom will comment on them, and their checks and bases will move.
Start it whatever the app says about watching pull requests for you: its Auto-fix never acts on Tom's own comments, which come from the same account that opened the pull requests.

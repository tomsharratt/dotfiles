# How to deliver this row

This is the delivery contract for one row of a `/build-stack` series: one plan, one branch, one pull request in a GitHub stack.
The plan file carries the work; this file is how it becomes a pull request somebody can review.
The repository's own conventions still apply - its CLAUDE.md, its pull request format, its test and lint commands.
These rules sit on top of them, and win where the two disagree about the pull request's shape.

Your brief names, as absolute paths and values: the plan file, the worktree, your branch and the branch it builds on, the evidence directory, and the app's url when the repository has one.
Every path below that says "your brief" means the one written there.

## Working

Work only in the worktree your brief names, on the branch it names, which the conductor has already checked out for you.
Commit as you go.
One coherent, self-contained step per commit, in the order a reader should meet them - foundations before what is built on them - with a message that says what changed and why.
A mechanical change (a rename, a move, generated output) is its own commit, and its message says so.
A non-mechanical commit over about 300 changed lines gets split into smaller ones.
Never one squashed commit at the end: the commits are how the pull request will be read.
While the pull request is a draft, rewrite its history as you need to.
Once it is ready, rewrite it only to rebase onto its base - never to restructure it.
Push a rewritten branch with `git push --force-with-lease --force-if-includes`, never `--force`.
GitHub rebases branches itself when a pull request below this one in a stack merges, and after a `git fetch` a plain lease overwrites that without a word.
If a push is rejected, origin has moved: run `git pull --rebase --autostash origin <your branch>`, then push again.
Never merge another branch into this one: a stacked pull request needs a linear history to merge, so bring in a moved base by rebasing.

## Commands

The worktree is guarded: Claude Code refuses a shell command it cannot verify stays inside it, and every refusal costs you a turn.
So write commands it can read:

- Create and change files with the Write and Edit tools - never a heredoc, `sed -i`, or a script that edits files.
- Run each git command on its own, from the worktree as it is: never chained with another command, never after a `cd`, never with `git -C`.
- Never `export PATH`, `source` or `.` a file, or `eval`. This shell already has the repository's tools on its PATH, so advice to export PATH is for other shells.
  To run code against this worktree's app, use the repository's own runner, which loads the worktree's settings - supercast's is `.claude/skills/browser-test/scripts/runner.sh '<ruby>'`; a plain `bin/rails runner` reads the main checkout's database, which is Tom's.
- Measure a page with a script you write with the Write tool and run as `chrome-devtools-axi run < <script file>`, never with `chrome-devtools-axi eval`, which is refused for its name.
- Send long text to `gh` on standard input, in a command of its own: `gh pr comment <pr> --body-file - <<'EOF'`, and the same for `gh pr create` and `gh pr edit`.

## Verifying, before the pull request

Run the repository's tests and lint, per its conventions, with its own test command as it is.
Never point the tests at a database you create or name yourself (a `DATABASE_URL` of your own): the teardown drops only the databases the setup made, so yours stay behind.
Supercast's `bin/rspec` already runs on this worktree's own test databases once `bin/preview-setup` has run.

When the repository has an app (your brief gives its url, or `.claude/launch.json` names a server):
set up this worktree's own environment first, the way the repository says - its CLAUDE.md, its docs or its preview skill name a setup script; for supercast it is `bin/preview-setup`, which writes `.env.preview`, and run it yourself, since its `/preview` skill is Tom's to start.
Never start the app in a worktree that has not been set up: it would serve the main checkout's database and data, which are Tom's.
Then start it - with the browser pane's `preview_start` when `.claude/launch.json` serves it on the port the setup chose, else with the repository's own server script in the background - and use the url the setup printed (supercast's is `https://app.<worktree>.test`, through puma-dev), not a bare port.
Sign in the way the repository says - its CLAUDE.md, its docs, or a browser-testing skill: for supercast, the "Login" steps in `.claude/skills/browser-test/SKILL.md`, which read the emailed login code with `.claude/skills/browser-test/scripts/login-code.sh <email>`, done with `chrome-devtools-axi` (below), never the Claude in Chrome tools its "Drive Chrome" section names: that is Tom's own browser.
A path behind a sign-in is not verified until you have walked it signed in; never skip it because the login is a code.
Before changing any screen the plan names, capture it as it is today.
Walk every user-facing path the change touches, in the browser, the way a user would.
Be picky: anything that looks off gets fixed, even when the plan did not name it.

Drive the browser only with `chrome-devtools-axi` - every page, click, measurement and screenshot.
The browser pane is only for `preview_start`, `preview_list` and `preview_stop`: never open a page in it, since it asks Tom to allow each new site, and nobody is there to answer, so the run stops until morning.
Its screenshots never reach the disk either, and screenshots are files:
`chrome-devtools-axi open <url>`, `chrome-devtools-axi emulate --viewport "1440x900x1"` (or `"390x844x1"`) to set the width, and `chrome-devtools-axi screenshot <file>`.
Set the width with `emulate`, never `resize`: `resize` quietly clamps the width to what the window allows, so a 390px screenshot comes out wider without saying so.
Prefix every `chrome-devtools-axi` command with `CHROME_DEVTOOLS_AXI_SESSION=<your branch's slug>` so you never drive another agent's browser, and with `CHROME_DEVTOOLS_AXI_CHROME_ARGS=--ignore-certificate-errors` so a local `.test` certificate does not stop it.
Save screenshots into the evidence directory from your brief, named `NN-<screen>-before.png` and `NN-<screen>-after.png`, at 1440px wide and, for any responsive surface, at 390px too.

When the repository has no app, verify through its tests and whatever the plan names.
If the change is visible anywhere - a CLI's output, a rendered file - capture it before and after into the evidence directory as `NN-<what>-before.png` and `NN-<what>-after.png`.

## Design fidelity

When the plan has `Design file:` lines, those files are the design, and you build to them.
A `Design artifact:` link is for the people who review your pull request: the page is private and your browser is not signed in to claude.ai, so never open it; build only from the file.
The plan names the frames that matter.
Open each design file with `chrome-devtools-axi open file://<design file>`, set the frame's native width with `emulate --viewport`, screenshot it, and build to it.
Then screenshot your implementation at the same width and in the same state, and compare the two side by side: layout, spacing, sizes, colour, type, radius, icons, copy, and every state the frame shows (hover, empty, error, blocked).
Fix every difference and compare again, until nothing differs or a difference is deliberate - an existing component convention, accessibility, responsiveness - and named under `## Needs you` in the pull request.
Save the pairs into the evidence directory as `NN-<screen>-design.png` and `NN-<screen>-impl.png`.
An independent design review follows yours, so your own comparison is the first pass, not the last.

## The pull request

Open exactly one pull request for this row, from your branch: the conductor reviews and links only the pull request on your branch.
If the plan seems to need two, do it all in this one and say so in the description.

Run `~/.claude/skills/build-stack/bin/stack-evidence <evidence directory>` from the worktree.
It publishes every image in that directory and prints one markdown image line per file, to paste into the description.
Open the pull request as a draft, against the branch it builds on: `gh pr create --draft --base <base branch>`.
Its description has exactly this shape, which takes the place of any pull request template or format the repository asks for:

1. One paragraph: what the pull request does and why, in a sentence or two.
2. `## Needs you`: at most three bullets, each something the reviewer has to decide or know - a review finding you declined, a path you could not verify, a deliberate deviation from the plan or the design, a migration or a flag to turn on - or the single word `Nothing`.
3. `## Screens`: every screenshot, in tables laid out as below - the main content of the description.
4. The review guide, collapsed: a `<details><summary>Review guide</summary>` block holding the commits in reading order, one line each, and one line on where the risk is.

Keep the visible prose - everything outside tables, images and `<details>` - to about 150 words: the reviewer reads the screenshots and the code, not a summary of them.
Write no other section: no summary, no test plan, no list of files - the commits already say what changed.
Once the pull request is ready, the conductor puts a line ending in `<!-- build-stack:tier -->` at the very top of the description, saying how closely it needs reviewing; whenever you edit the description after that, leave that line as it is.

The screenshots go side by side in two-column tables, never stacked one under another: stacked, a reviewer has to scroll between a before and its after.
Give each screen or state a one-line caption in bold, then its table, with the image lines `stack-evidence` printed in its cells.
Leave a blank line before and after every table: a line written straight under one is read as another of its rows.
A screen with a before gets `| Before | After |`, one row per width, 1440 first.
A new screen, with no before, gets `| 1440 | 390 |` instead, and a lone shot - one width, no before - shares a row with the next lone one, each header naming its screen.
The design/impl pairs get `| Design | Implemented |`, one row per width; they are the design comparison, so write no fidelity table beside them.
When the plan has a `Design artifact:` link, open `## Screens` with it, so whoever reads the pull request can hold the design up against the result.
For example:

    **Subscriber list: a held subscription now reads Disputed**

    | Before | After |
    |---|---|
    | ![01-subscribers-before.png](...) | ![01-subscribers-after.png](...) |
    | ![02-subscribers-390-before.png](...) | ![02-subscribers-390-after.png](...) |

    **Dispute panel: new, shown to a disputed subscriber**

    | 1440 | 390 |
    |---|---|
    | ![03-dispute-panel-after.png](...) | ![04-dispute-panel-390-after.png](...) |

Leave it a draft, and report back.
The conductor runs an independent `/code-review` of every pull request, a `/security-review` when the plan asks for one, and a `/design-review` when it has a design, and will tell you when to answer what they found.
Those reviews stand in for the ones the repository's conventions ask for, so do not run `/code-review`, `/security-review` or `/design-review` yourself: a review by the agent that wrote the change is not independent, and one more on top only costs time.
Do not mark the pull request ready either: the conductor does that once the reviews are answered.

If you get stuck, or the plan turns out not to fit the code: commit what you have, push, open a draft pull request whose title begins with `STUCK:` and whose description explains what blocked you, then report back.

## Answering the review

When the conductor asks you to answer a review, answer every inline thread one of two ways.
Fix it, push, and mark the thread resolved; or reply on the thread with why you are leaving it, and leave it unresolved.
Open threads are read as declined findings and flag the pull request for a closer look, so never resolve one you did not fix.
Answer a report posted as one comment (security, design) with one conversation comment that says, finding by finding, what you did and in which commit.
Add every commit you push while answering to the review guide's list, in place, so the guide still names every commit in reading order.
List the threads with their ids:

    gh api graphql -F owner='{owner}' -F name='{repo}' -F pr=<number> -f query='
      query($owner: String!, $name: String!, $pr: Int!) {
        repository(owner: $owner, name: $name) { pullRequest(number: $pr) {
          reviewThreads(first: 100) { nodes { id isResolved comments(first: 1) { nodes { path body } } } } } } }'

and resolve one with:

    gh api graphql -F id=<thread id> -f query='
      mutation($id: ID!) { resolveReviewThread(input: { threadId: $id }) { thread { isResolved } } }'

## Comments on GitHub

Every comment or reply you post on GitHub - an inline reply, a conversation comment, a review - ends with this line, on a line of its own:

    <!-- build-stack:agent -->

The agents, their reviewers and Tom all comment from the account that opened the pull request.
The marker is how a comment from Tom is told apart from one of ours: a comment from that account without it, made after the pull request was marked ready, is Tom's.

## Reporting back

Never wait for input: report back to the conductor instead, and keep the report short - it is all the conductor keeps of your work.
Your report is exactly:

    PR: <number> <url>
    Branch: <branch>
    Head: <short sha>
    Status: draft | STUCK
    Needs you: <the bullets from the description, or Nothing>
    Notes: <one line, only if the conductor must know something the description does not say>

# /build-stack spike - results

What each open question turned out to be, with the evidence.
Updated as results land, so it survives a session ending mid-run.

On 2026-12-02 this workflow replaced pq, `wt` and Herdr, which were removed from this repo the same day; mentions of them below are history.
`wt evidence` became `.claude/skills/build-stack/bin/stack-evidence`, and `pq-planning` became `planning`.

## What was built

- `.claude/skills/build-stack/` (linked into `~/.claude/skills/build-stack`):
  - `SKILL.md` - the user-only conductor: reads a `/queue` series manifest, implements each row in a fresh subagent, reviews it with fresh subagents, answers, waits for CI, links the stack, labels the tier, marks ready, then starts one watcher session per pull request.
  - `contract.md` - pq's delivery contract, ported: `wt evidence` instead of `pq evidence`, the conductor instead of pq's review gate, no design-task branches, a `<!-- build-stack:agent -->` marker.
  - `watch.md` - the brief for each watcher session: bind the pull request, Auto-fix on, act on Tom's comments, CI and conflicts, restack the layer above after a rebase.
  - `bin/stack-link`, `bin/stack-tier` - pq's `stack_link` and tier logic as standalone scripts.
- `wt evidence <dir>` in `.local/bin/wt`, with `test/wt-evidence.sh` (34 passing); the full suite passes and shellcheck is clean.
- The sandbox `tomsharratt/pq-stack-sandbox` now has a static site (`site/`), `bin/serve`, `.claude/launch.json` with `autoPort`, and a `check` CI workflow (pushed to `main` as 16cd258).
- A two-row series: `~/.claude/plans/stack-sandbox.series.json`, plans `stack-sandbox-1-pricing.md` and `stack-sandbox-2-faq.md`, design board `~/.claude/plans/designs/StackSandbox.dc.html` (not published as an artifact for the spike).

## How to run it

In the desktop app, start a new Code session in `~/projects/pq-stack-sandbox` with a worktree, in auto permission mode, and type:

    /build-stack /Users/tsharratt/.claude/plans/stack-sandbox.series.json

Then leave it.
When both pull requests are ready, leave one comment on each, to see whether its watcher acts on it.

## Results

| Question | Verdict | Evidence |
|---|---|---|
| Can the model arm `/goal` itself? | No | No goal tool exists for the model (ToolSearch for "goal" finds none); `/goal` is a user command in Claude Code 2.1.334 ("Set a goal Claude checks before stopping"). Tom types it, or the run relies on subagent hand-backs to wake the conductor. |
| Does the Agent tool run subagents in the foreground? | No, background here | The probe subagent launched as an async agent; its result arrived as a hand-back message, which woke this session in a new turn. So the conductor ends a turn per row and is woken by the report. |
| Do subagents get the browser, skills and nesting? | Yes | Probe: `mcp__Claude_Browser__*` loaded (incl. `preview_start`), `Skill` lists `code-review`, `security-review`, `design-review`; `chrome-devtools-axi`, `gh`, `wt` on PATH; a nested subagent answered. No `Workflow` tool inside a subagent. |
| Does `wt provision` work on a worktree the app makes? | Likely yes, to confirm on supercast | `prepare_state` and `main_worktree` key on the path through `git worktree list`, not Herdr; `repo_worktrees` already sees `.claude/worktrees/agent-*`. Only `wt new`, `wt rm` and the dev-tab parts need Herdr. |
| Does a fixed port in `launch.json` collide across worktrees? | No need for one | `launch.json` supports `"autoPort": true` (supercast uses it for two servers; `bin/preview-rails` reads `$PORT`). The sandbox uses it too. |
| Can one session watch several pull requests? | No | `set_monitor` acts on "this session's ... bound, open PR": one per session, hence one watcher session per pull request. |
| Can a session `/clear` itself between rows? | Not usefully | `clear_session` on `self` clears only after the turn ends, carries nothing over, and is for when the user asks - the run would stop. A fresh subagent per row is the clean context instead. |
| Do `stack-link` and `stack-tier` read GitHub correctly? | Yes, read-only | The stacks API with header `2026-03-10` returns stack 13 for sandbox #12; the files jq gives `1 0` (app lines, migrations) for #14; the threads query returns 0 open for #14. Neither has written to a pull request yet. |
| Was `wt evidence` available to the run? | No - fixed mid-run | `~/.local/bin/wt` is a copy (install.sh uses `install -m 0755`), still at HEAD, so the implementer of #15 found no `evidence` subcommand and hosted its screenshots on a per-PR branch `evidence/lighthouse-sandbox-1` instead, saying so under Needs you. Installed the new `wt` at 19:05Z; later rows and watchers have it. |
| Does "no checks" mean nothing to wait for? | No - fixed in the skill | The sandbox's `check` workflow took about 20 minutes to run for the first time (push at 18:39Z, run at 18:59Z), and #15 and #16 showed "no checks reported" meanwhile. #15 was marked ready before any check existed. The skill now waits up to 20 minutes for checks when a `pull_request` workflow exists. |
| Do Tom's comments reach anyone while the run is going? | No - fixed in the skill | Tom's inline comment on draft #16 ("Could we rephrase this answer", 19:09Z) reached nobody: the conductor only read reviewer reports, and watchers start at the end. Worse, `watch.md` counted only comments made after the PR was marked ready, so #16's watcher would have ignored it, and Auto-fix only wakes on new comments, so one left before binding is never delivered. Now the conductor sweeps every PR's comments on each wake-up (telling Tom's from the reviewers' by marker and review windows, as pq did), hands the current row's to its implementer, and passes `comments_seen_at` to each watcher, which also checks for older comments once when it binds. |
| Does the conductor run end to end? | Yes | Both rows built, reviewed, answered, CI green, linked and marked ready unattended; Tom's nudge about his #16 comment was acted on (reply "Rephrased in c4e810d" with the marker, 19:13Z). The only stops were the CI wait and the watcher refusal. | #15 is ready, base `main`, tier `review: skim` ("planned visual, 4 open review threads, 54 of 120 budgeted app lines") - `stack-tier` wrote its label and top line. #16 is drafted, reviewed (code review: 3 threads; design review: "0 must-fix findings and 1 nit") and answered (2 fixed, 1 declined and left open). |
| Do the reviews post as pq's did? | Yes, so far | Code review threads on both, the design review as one comment (#16's at issuecomment-7355535452), measured pixel diffs; the implementer resolved fixed threads and left the declined one open, which the tier then counted. |
| Does the design loop converge? | Yes, in one round for #16 | 0 must-fix at round 1, so no second round. |
| How many hand-back wake-ups in a row before the app holds one? | None seen yet; a long series is still to try | The two-row build woke the conductor over a dozen times in a row with no message from Tom (implementers, reviewers, answers, CI waits) and it never went quiet with a report waiting. A six-row overnight series is the test that settles it. |
| Can supercast app worktrees get their own dev environment? | Mostly, with the repo's own tooling | supercast already has an app-native preview system (Ryan's `bin/preview-setup`, `bin/preview-server`, `bin/preview-teardown`, `.env.preview`, `/preview`, `/browser-test`): per-worktree database `supercast-web_preview_<name>`, Redis DB 2-14 held by a keep-alive sentinel, puma-dev `<name>.test`, seeded logins. Gaps found: `.claude/launch.json` pins rails to port 3100 while setup hands out the first free port, and `~/.puma-dev` still holds two July entries on 3100, so the two disagree for every new worktree; `launch.json` has no `worker` or `keepalive`, so jobs never run and the Redis slot's 90-second sentinel lapses; setup runs no `bundle install`; and `bin/rspec` in a shell uses the shared `supercast-web_test`, so two worktrees' specs collide. The contract told implementers to `preview_start` the app with no setup, which would serve Tom's main dev database - fixed: set the worktree up first, never start an unset-up one. |
| Does `stack-link` link row 2 into row 1's stack? | Yes | Stack 17: #15 -> #16, #16 based on `tom/lighthouse-sandbox-1-the-pricing`, both ready, both `review: skim`, CI green on both. |
| May the conductor start watcher sessions at the end of a run woken by hand-backs? | No | The app refused the starts and the conductor proposed them as cards, which Tom has to click. The refusal is about who starts a session (a turn woken by an automated event may not), so an Auto-fix setting does not change it. |
| Does Auto-fix deliver Tom's conversation comments? | No, not in 22 minutes | With Auto-fix and address_comments on for the conductor session (bound to #16, #15 as an other bound PR), Tom left one conversation comment on each at 19:32Z. By 19:54Z the session had not woken for either - not even #16, its primary PR. Open: whether Auto-fix only acts on inline review comments (its description says "review comments"), or ignores comments by the account that opened the PR, which here is also Tom's. |
| Can one session be bound to several pull requests? | Yes, but one monitor | The conductor's PR status (after the run) is bound to #16 with `otherBoundPrs: [#15]`, picked up from the PRs its subagents opened; its `monitor` block is a single set of switches. Whether Auto-fix on it wakes the session for #15 too is untested. |
| Can a script tell Tom's comments from the agents' and reviewers'? | Yes | `bin/stack-watch` (`test/stack-watch.sh`, 29 passing) on a copy of the sandbox state found exactly Tom's two 19:32Z comments on #15 and #16 - none of the reviewers' unmarked findings, the agents' marked replies, or the 19:09Z comment the conductor already handled. |
| Does `/watch-stack` act on them from the conductor's session? | Yes | Tom ran `/watch-stack stack-sandbox` at about 20:50Z. Bottom first: #15 "Contact sales" in d3cdf36 with a quoting, marked reply at 20:52Z; #16 "Common questions" in 9c74964, screenshots retaken and the description updated, reply at 20:53Z. Both plain new commits, so nothing above needed restacking. `ack` moved row 1's `comments_seen_at` to 19:32:10Z and row 2's to 19:32:30Z, and the session started `stack-watch watch` again in the background (running at 20:54Z) and ended its turn. |
| How fast is a new comment picked up? | About a minute; answered in under three | Tom's inline comment on #16 at 20:56:50Z ("rename this to Frequent questions"): the watch exited at 20:57:50Z, the fix f45d5e3 was pushed at 20:59:04Z, the thread was answered with the marker at 20:59:25Z and resolved, `ack` moved row 2 to 20:56:50Z, and the watch was running again by 20:59:44Z. Inline comments come through as well as conversation ones. |
| Does a conflict get rebased, never merged, and the layer above restacked? | Yes | f3eb3e9 on `main` at 21:01:38Z added a strip at the same spot under the hero, and CSS at the same end of the file, as #15's pricing section. By 21:04:08Z #15 was rebased onto it (4 commits, first on f3eb3e9) and #16 restacked onto the new #15 (5 commits, first on 979db83), with 0 merge commits in the stack. #16's page holds the strip, pricing with "Contact sales", and "Frequent questions"; both PRs mergeable, CI green. `ack` recorded row 1's `conflict_seen`, and the watch was running again by 21:04:35Z. |

## First real run: supercast #7853 (2026-12-02)

`/build-stack https://claude.ai/artifact/S7XnSakiNYkm44RvaMrhVw` in a supercast session, on Sonnet 5.5 at medium effort, 22:11Z-22:30Z.

| What | Verdict | Evidence |
|---|---|---|
| Doc to plan file and manifest | Worked | It wrote `isolated-previews-S7XnSakiNYkm44RvaMrhVw-1-isolated-previews.md` and the `.series.json`, recorded both in the doc, and later put #7853 in the row's `PR` cell. |
| Started in the main checkout | Handled | The session opened in `~/projects/supercast`; the conductor saw it and moved itself into a worktree with `EnterWorktree` (`.claude/worktrees/build-stack-isolated-previews`). The main checkout stayed on `master`, clean. |
| Implementer | Good | 5 logical commits, the contract's description shape, tier line, honest Needs you; set the worktree up with `bin/preview-setup` before starting anything; caught that `bin/preview-rails` never exported `.env.preview`, so `preview_start` used the main dev database. |
| Code review on the PR | Failed silently | The reviewer subagent reported "The GitHub inline-comment tool was not available in the session": 0 inline comments, 0 reviews on #7853. Its 7 findings (2 important, in `bin/preview-teardown`) reached the implementer only through the conductor, so the PR shows no review and `stack-tier` had no open threads to count. In the sandbox the same step posted inline comments. |
| Auto-fix | Undermines the design | Tom's "Auto-fix pull requests" setting turned Auto-fix on for the session's PR by itself. Its system note told the conductor not to watch and, on conflicts, to "merge the base branch in (never rebase or force-push)" - the opposite of the stack's rules. It woke the conductor mid-build for the changelog bot's comment, and at the end the conductor left watching to Auto-fix instead of starting `stack-watch`, which never wakes for Tom's own comments. |
| Verification | Partial | One worktree walked through (setup, five servers, specs serial and parallel, teardown). Not done: two worktrees side by side, and anything signed in - supercast's dev login is a magic code the implementer could not get. |
| CI wait | Worked | Waited on the Ruby CI run with `gh run watch` and marked ready once green. |

### #7853 verified side by side (2026-12-02, 22:55Z-23:46Z)

Two throwaway worktrees of the PR's head (e5e8e3b10d), `verify-a` and `verify-b`, each set up with `bin/preview-setup` and started through `preview_start` from the PR's own `launch.json` entries (wrapped to `cd` into each worktree).

| Check | Result |
|---|---|
| Setup in parallel | Distinct ports (3101, 3102), Redis slots (2, 3), databases; `bundle install` ran in both. |
| Port follows the app | `preview_start` gave A 3100 and B 3101; `bin/preview-rails` rewrote each `.env.preview` and `~/.puma-dev/<name>` to match and restarted puma-dev, whose log shows fresh routes for both. |
| `.test` hosts | `https://app.verify-a.test` and `https://app.verify-b.test` each reached their own server; the tenant `https://example.verify-a.test` served the seeded "Ordinary Hours" channel and an unknown tenant 404'd; the session cookie is `domain=.verify-a.test` on both hosts, so it covers the worktree's subdomains and nothing else. |
| Signed in | The seeded creator signed in on A with `.claude/skills/browser-test/scripts/login-code.sh`; the sign-in wrote a `user_login_devices` row in A's database only - none in B's or in `supercast-web_development`. |
| Workers | Each worker ran jobs into its own database (`last_job_runs`). |
| Keep-alive | Each worktree's `preview:keepalive` held its own Redis slot (TTL refreshing). |
| Specs at once | `bin/rspec spec/models/user_spec.rb` in A and B concurrently: 163 examples, 0 failures each, on `supercast-web_test_preview_<name>_t`; `supercast-web_test` untouched. |
| Teardown | A's teardown dropped its databases, Redis slot and puma-dev entry, and B kept serving. |

Found on the way:
- The app caps a worktree at five servers, which is exactly what supercast's `launch.json` now defines, and each `preview_start` opens a browser tab - the watchers, worker and keep-alive too - which hits the pane's tab cap.
- `bin/preview-setup` still prints "Admin login: admin@supercast.tech / password", and the `/preview` skill's seed table says `password`; sign-in is an emailed code (`/browser-test` documents it).
- Teardown needs every preview server stopped first, or `dropdb` fails while connected (the implementer documented this in the `/preview` skill).

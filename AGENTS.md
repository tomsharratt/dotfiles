# Tom's agent instructions

These are common instructions for Tom's agents across all scenarios.

## General guidelines

- Never use em dash "—". Use plain dash "-" instead.
- When writing commit messages, NEVER auto-add your agent name as co-author.
- Never manually modify CHANGELOG.md files or any files that are marked as auto-generated.
- When writing or substantially editing long Markdown files, put each full sentence on its own line. 
Preserve normal Markdown structure, but avoid wrapping multiple sentences onto one physical line.
- When making technical decisions, do not give much weight to development cost.
Instead, prefer quality, simplicity, robustness, scalability, and long term maintainability.
- When doing bug fixes, always start with reproducting the bug in an E2E setting as closely aligned with how an end user would experience it as possible.
This makes sure you find the real problem so your fix will actually solve it. You can use Claude in Chrome if enabled to do this.
- Never call user-facing work done because the specs pass.
Walk every path the change touches in the running app, in a browser, the way a user would, and fix what you find.
Do that walkthrough by driving the browser yourself, not by writing end-to-end tests to run once and throw away - script it only when there is no other way to exercise the path.
Commit new end-to-end tests only for critical flows - sign-up, login, payments, access - so the suite stays lean.
- When end-to-end testing a product, be picky about the UI you see and be obsessed with pixel perfection.
If something clearly looks off, even if it is not directly related to what you are doing, try to get it fixed along the way.
- Apply that same high standard to engineering execellence: lint, test failures, and test flakiness.
If you see one, even if it is not caused by what you are working on right now, still get it fixed.
- When a plan has screens to build and no design exists for them, design them yourself during planning, as an Artifact - never ask Tom for a design file.
Ask the questions that shape the screens first, then start the design in a background fork and keep interviewing while it draws, so the design and the rest of the interview happen at the same time.
Have it ground the design in the app's real screens, components and classes, write it to `~/.claude/plans/designs/<Name>.dc.html`, and publish it privately from that path, so the file stays the artifact's source and every republish keeps the same link.
Show Tom the link as soon as it is published, so Tom can react to it while answering the rest.
Pass any later answer that changes a screen to the fork with SendMessage while it is still drawing, and once it has finished, edit the file and republish it yourself.
Writing that file and publishing it are allowed in plan mode; if the fork reports either was blocked, write and publish its draft yourself.
Do not present the plan for approval until the design is published and the plan cites both on their own lines, in every plan file of a series that touches those screens: `Design file: /Users/...` and `Design artifact: https://claude.ai/artifact/...`.
A plan that only describes a design in prose leaves the implementer with nothing to compare against; `pq` hands the file to the implementer and the link to whoever reviews the pull request.
A series with screens starts with a design pull request: its plan states `Kind: design` and `Review: visual` on their own lines, builds every screen and state the artifact shows as the app's real components with previews, and wires nothing - no routes, controllers, models, migrations or data changes.
Tom approves the design by merging it, and the later plans build their pages from those components and compare them against its previews.
The artifact is still drawn during the interview and cited in every plan of the series.
- When work needs several pull requests, plan them as a series in a single line: one plan file per pull request, each building only on the one before it.
Never plan a pull request that builds on two others, or two that build on the same one - GitHub stacked pull requests, which `pq` uses for a series, only form a single line, so independent pieces go one after another.
Each plan file is all its implementer sees, so repeat the shared context, evidence and decisions in every file of the series.
- Size each pull request to stay under about 300 app lines - lines added outside tests, generated files and lockfiles - and split the work into more plans when one would be bigger.
Every plan states, on their own lines, how much of a human its pull request needs and how big it is expected to be: `Review: deep`, `Review: skim` or `Review: visual`, and `Budget: <N> app lines`.
`deep` means read the code: migrations or data changes, money, access, authorization or tenancy, feed tokens, security.
`skim` means read the review guide and skim the diff: logic with a small blast radius, mechanical changes.
`visual` means the screenshots are the review: UI, copy and styling with no risky backend change.
`pq` labels the pull request from these and raises the tier when the diff turns out riskier, so choose the lowest one that is honest.
Every plan also states, on their own lines, the model and effort its planner suggests: `Model: sonnet`, `opus` or `fable`, and `Effort: low`, `medium`, `high`, `xhigh` or `max`.
Use `sonnet` and `medium` by default, `opus` and `medium` for a `Kind: design` plan, and `opus` and `high` only for a plan that touches a very sensitive area - credentials and sessions, moving money, tenant isolation - and sparingly.
A plan asking for `/security-review` is not by itself a reason for `high`.
`pq add` starts its questions on these, so Enter takes the suggestion.
A plan that must wait for something outside pq - a deploy, a bake check - also states `Hold: <reason>` on its own line, and Tom lets it go with `pq release <task>`.
Never use `Hold:` for ordering: a series already runs in order.

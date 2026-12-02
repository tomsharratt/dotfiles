---
name: pq-planning
description: What every planning skill shares - where the repo is, the Claude Doc, revising from comments, the plan lines, and never building. Loaded by /feature-plan, /bug-plan, /tweak-plan and /build-stack; not for direct use.
user-invocable: false
---

# Planning, shared

This is what every kind of planning shares.
Sections 1 to 5 are for the planning skills; `/build-stack` reads only section 6, the plan lines, and the doc's Engineering part from section 3.
The skill that loaded you shapes the doc; this says how to work and what each plan carries.

## 1. Where it is

Resolve the repo's main checkout and its default branch.
When the session runs in the main checkout, on the default branch, with no staged or unstaged changes to tracked files, run `git fetch origin` and `git merge --ff-only origin/<default>`.
Untracked files never stop it.
Otherwise plan against what is there.
Either way, say in one line which branch and commit you are reading.
Name any new files under `db/migrate/` the fast-forward brought, since the running app needs them before anything is reproduced in it.

## 2. Investigate and interview

Do it as Tom's global agent instructions (`~/.claude/CLAUDE.md`) say.
A design is drawn as an artifact in a background fork, written to `~/.claude/plans/designs/<Name>.dc.html` and published privately from that path.
Ask the questions that shape the work first, then keep interviewing while the fork draws.

## 3. The doc

Create one Claude Doc for the work, shaped by the calling skill.
It always ends in its Engineering part:

- the pull-request line as a table, with these columns: order, title, what it changes, `Review`, `Budget`, `Model`, `Effort`, `Hold`, `Repo`, `Design file`, `Design artifact`, `Plan file` and `PR` (both empty until `/build-stack` fills them);
- below the table, the manifest path once `/build-stack` has written it;
- then the shared context and evidence every plan file will repeat.

Open questions go in as comments on the words they are about.
Open the doc for Tom, then watch it for comments (`ArtifactComments` `watch` on its link) and check the watch listing says auto-replies are armed.
Armed: tell Tom to comment in the doc, sending each comment to Claude, or to answer in the session.
Not armed: say so, and tell him to answer in the session.

## 4. Revise from comments

Answer each comment sent to Claude with the Claude Docs `create` tool, as an utterance whose parent is the thread root, and make the change it asks for with `update` and `answering` set to that root.
Never reply through `ArtifactComments`: that reply lands in a relay thread that never reaches the doc.
Use `ArtifactComments` only to watch.
Keep the Engineering part and the rest of the doc in step.

## 5. Never build

Write no plan file and no manifest, and start no build here.
Building is `/build-stack`'s, and only Tom starts it: in a new Code session in the repository, with a worktree, as `/build-stack <this doc's link>`.
When Tom says something like "build it", "queue it" or "ship it", tell him exactly that, with the link.
Approval never means implementing: never change a tracked file (the fast-forward in section 1 excepted), commit or push.
Updating an untracked planning note the plan names (a roadmap, say) is fine.

## 6. The plan lines

Each row of the line carries these, and `/build-stack` writes them as lines in its plan file:

- `Review: deep|skim|visual` and `Budget: <N> app lines`, as Tom's global agent instructions define them.
- `Model:` and `Effort:`: `sonnet` and `medium` by default; `opus` and `high` only for a plan that touches a very sensitive area (credentials and sessions, moving money, tenant isolation), and sparingly.
  A plan asking for `/security-review` is not by itself a reason for `high`.
- `Hold: <reason>` only for a gate outside the build, such as a deploy or a bake check: `/build-stack` stops before that row, and Tom runs it again once the gate opens.
  Never for ordering: a series already runs in order.
- `Repo: <absolute path of its main checkout>` only for a plan in another repository.
- `Design file:` and `Design artifact:` on every plan that builds or changes those screens.
  There is no separate design pull request: a row that does design work builds its screens to the design itself and is responsible for their fidelity, and `/build-stack` holds it to that with a design review before the row is ready.

Size each pull request under about 300 app lines, in a single line of pull requests: each builds only on the one before it.

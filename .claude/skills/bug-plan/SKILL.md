---
name: bug-plan
description: Plan a bug fix as a Claude Doc - reproduce it first, find the root cause, then choose the fix - ready for /build-stack. Use when Tom starts it with /bug-plan.
argument-hint: "<the bug>"
---

# Plan a bug fix

Load the `pq-planning` skill first and follow it.

Reproduce the bug first, end to end and as close to how the user met it as possible: the browser, prod data and logs where the bug lives.
Find the root cause before any fix is discussed.

The doc has two tabs.
The Findings tab holds the reproduction (steps, expected, actual), the evidence with its ids and links, the root cause with `file:line`, and the fix options with the one chosen.
The Engineering tab holds the pull-request line, often a single pull request, and the shared context, as `pq-planning` says.

Containment or other manual steps go in a runbook note, and the plans they gate carry `Hold:`.

Never build: when the plan is agreed, tell Tom to run `/build-stack <this doc's link>` in a new Code session with a worktree.

---
name: feature-plan
description: Plan a significant product feature as a Claude Doc with design artifacts, ready for /build-stack. Use when Tom starts it with /feature-plan.
argument-hint: "<what the feature is>"
---

# Plan a feature

Load the `pq-planning` skill first and follow it.

Ask the product questions first, then the engineering ones.

The doc has two tabs.
The Plan tab holds the problem, who it is for, the decisions with who made them and when, the flows as diagrams, and the links to the design artifacts.
The Engineering tab holds the pull-request line and the shared context, as `pq-planning` says.

A feature with screens draws its design during the interview, and every row that builds or changes those screens cites it and builds to it itself: there is no separate design pull request, as Tom's global agent instructions (`~/.claude/CLAUDE.md`) say.

Never build: when the plan is agreed, tell Tom to run `/build-stack <this doc's link>` in a new Code session with a worktree.

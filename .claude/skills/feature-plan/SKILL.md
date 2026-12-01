---
name: feature-plan
description: Plan a significant product feature as a Claude Doc with design artifacts, ready for /queue. Use when Tom starts it with /feature-plan.
argument-hint: "<what the feature is>"
---

# Plan a feature

Load the `pq-planning` skill first and follow it.

Ask the product questions first, then the engineering ones.

The doc has two tabs.
The Plan tab holds the problem, who it is for, the decisions with who made them and when, the flows as diagrams, and the links to the design artifacts.
The Engineering tab holds the pull-request line and the shared context, as `pq-planning` says.

A feature with screens draws its design during the interview and starts its line with a design pull request: `Kind: design`, `Review: visual`, as Tom's global agent instructions (`~/.claude/CLAUDE.md`) say.

Never queue: when the plan is agreed, tell Tom to run `/queue`.

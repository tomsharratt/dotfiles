---
name: tweak-plan
description: Plan a small change as a short one-tab Claude Doc, ready for /queue. Use when Tom starts it with /tweak-plan.
argument-hint: "<the change>"
---

# Plan a tweak

Load the `pq-planning` skill first and follow it, and keep it short: one pull request unless it truly cannot be, and the fewest questions.

The doc is one tab: what changes and why, the files, how it is verified, and its Engineering row.

Draw an artifact only when the tweak changes how a screen looks, to agree the before and after.
Never plan a design pull request for a tweak.

Never queue: when the plan is agreed, tell Tom to run `/queue`.

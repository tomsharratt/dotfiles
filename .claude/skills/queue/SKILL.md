---
name: queue
description: Queue the planned series into pq - write its plan files and manifest from the doc and run pq submit. Only Tom starts it, with /queue.
disable-model-invocation: true
allowed-tools: Bash(pq submit:*)
---

# Queue the plan

This is the only way a plan reaches pq.
Load the `pq-planning` skill for the plan lines.

1. Read the doc's Engineering part.
   The doc is the source, not your memory, which may have been compacted.
2. Write one plan file per row to `~/.claude/plans/<series>-<n>-<slug>.md`.
   Each is standalone, with the shared context repeated.
   Its lines go at the top: `Review:`, `Budget:`, `Model:`, `Effort:`, and `Kind: design`, `Hold:`, `Repo:`, `Design file:`, `Design artifact:` where they apply.
   Include the doc's link.
   Runbooks and other notes that are not pull requests are files of their own.
3. Write the manifest to `~/.claude/plans/<series>.series.json`, with `title`, `queue` (the plan files, in order, absolute paths), `notes` (the non-PR files) and, only to build on another series, `after`.
   Use the same path every time `/queue` runs for this doc, so a later `/queue` after more planning queues only the new rows.
   To build on another series, set `after` to that task's source plan, which `pq ls --json` shows as `source`.
4. Run `pq submit <manifest>` and show Tom its output, the queue directory included.
   On errors, fix the plan files or the manifest and submit again.

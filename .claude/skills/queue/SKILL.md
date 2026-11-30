---
name: queue
description: Queue the planned series into pq - write its plan files and manifest from the doc and run pq submit. Only Tom starts it, with /queue.
disable-model-invocation: true
allowed-tools: Bash(pq submit:*), Bash(pq ls:*)
---

# Queue the plan

This is the only way a plan reaches pq.
Load the `pq-planning` skill and read only its section 3, the doc's Engineering part (where the `Plan file` column and the manifest path live), and section 6, the plan lines.
Its other sections are for planning and do not apply here: you write plan files and run `pq submit`, and you create no doc.

1. Read the doc's Engineering part.
   The doc is the source, not your memory, which may have been compacted.
2. Write one plan file per row.
   A row whose `Plan file` cell is filled keeps that path.
   A new row gets `~/.claude/plans/<series>-<n>-<slug>.md`, where `<series>` ends in the doc's id so two docs never share one; if a file is already there that came from a different doc, stop and tell Tom.
   A row is already queued when `pq ls --all --json` shows a task whose `source` is its plan file, never because its `Plan file` cell is filled.
   A row already queued is not rewritten: say which rows were queued before, and that changes to them do not reach their tasks.
   Each is standalone, with the shared context repeated.
   Its lines go at the top: `Review:`, `Budget:`, `Model:`, `Effort:`, and `Kind: design`, `Hold:`, `Repo:`, `Design file:`, `Design artifact:` where they apply.
   Include the doc's link.
   Runbooks and other notes that are not pull requests are files of their own.
3. Write the manifest to `~/.claude/plans/<series>.series.json`, or the path the doc's Engineering part already records, with `title`, `queue` (the plan files, in order, absolute paths), `notes` (the non-PR files) and, only to build on another series, `after`.
   Use the same path every time `/queue` runs for this doc, so a later `/queue` after more planning queues only the new rows.
   To build on another series, set `after` to that task's source plan, which `pq ls --json` shows as `source`.
4. Record the manifest path (below the table) and every row's plan file path (its `Plan file` cell) in the doc's Engineering part, so a later `/queue`, even in a new session, reuses them and never queues a row twice.
5. Run `pq submit <manifest>` and show Tom its output, the queue directory included.
   On errors, fix the plan files or the manifest and submit again.

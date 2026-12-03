---
name: watch-stack
description: Watch a /build-stack series' pull requests for Tom's comments, failing checks and conflicts, and act on each - from this session, until every pull request has merged or closed. Only Tom starts it, with /watch-stack <series>, to start watching again after the app or the Mac restarted.
argument-hint: "<series name, or the path to its state.json>"
disable-model-invocation: true
---

# Watch the stack

`/build-stack` watches the stack it builds as soon as it is built.
This starts that watch again: after the app quit or the Mac restarted, which stops the script it runs in the background, or from a session of its own.

1. The argument is a series name - the state file is then `~/.local/state/build-stack/<series>/state.json` - or a path to a state file.
   Read it: its `rows` are the stack, bottom first.
   A state with `settled_at` has nothing left to watch: say so and stop.
2. You change the stack's branches, so you need a worktree that is not the repository's main checkout (`git rev-parse --git-dir` and `git rev-parse --git-common-dir` differ), of the repository the rows' pull requests are in, with no uncommitted changes.
   The state's `worktree` is the one the series was built in; use this session's own worktree when it is that one or the other is gone.
   If this session is in the main checkout, stop and tell Tom to start one with a worktree.
3. Name this session after the series: `set_session_title` on `self` (load it with `ToolSearch`, `select:mcp__ccd_session_mgmt__set_session_title`) with the manifest's `title` (the state's `manifest`) and " - watching" after it; if the app declines, keep the name it has.
4. Then follow `~/.claude/skills/build-stack/watch.md`.
   Its first pass reports everything newer than each row's `comments_seen_at`, so comments left while nothing was watching are handled too.

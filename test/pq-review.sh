#!/usr/bin/env bash
# test/pq-review.sh - the review gate: one independent `/code-review` per pull
# request, run by pq in the background, then a follow-up prompt to the
# implementer to resolve the findings and mark the draft ready.
#
# Same shape as test/pq-slots.sh - a pinned clock, `set_panes` steering herdr's
# snapshot, `tick_body` for the end-to-end cases - plus a `claude` stub that
# records how it was called and behaves per a mode file (sleeps, succeeds, fails,
# is denied), and a `gh` stub serving the one probe and the one comment count the
# gate asks for.
#
# SC2034: the knobs and caches set here are read by the pq sourced below.
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# shellcheck disable=SC2034,SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"

PQ_HOME=$(mktemp -d)
export PQ_HOME

STUBBIN=$(mktemp -d)
PANES_JSON="$STUBBIN/.panes.json"
HERDR_LOG="$STUBBIN/.herdr-calls"
CLAUDE_LOG="$STUBBIN/.claude-calls"
MODE="$STUBBIN/.mode"
PRJSON="$STUBBIN/.pr.json"
COMMENTS="$STUBBIN/.comments"
printf '{"result":{"snapshot":{"panes":[]}}}' > "$PANES_JSON"
: > "$HERDR_LOG"; : > "$CLAUDE_LOG"; printf 'ok' > "$MODE"; printf '0' > "$COMMENTS"
# One line per call: the cwd, then argv, tab separated - and then whatever the
# mode says. `sleep` is the reviewer still running; the test kills it. The herdr
# identity it was handed goes to a log of its own, so the argv log keeps its shape.
CLAUDE_ENV="$STUBBIN/.claude-env"
cat > "$STUBBIN/claude" <<EOF
#!/bin/sh
{ printf '%s\t' "\$PWD"; for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$CLAUDE_LOG"
printf 'pane=%s tab=%s workspace=%s env=%s socket=%s\n' "\${HERDR_PANE_ID-unset}" "\${HERDR_TAB_ID-unset}" \
  "\${HERDR_WORKSPACE_ID-unset}" "\${HERDR_ENV-unset}" "\${HERDR_SOCKET_PATH-unset}" >> "$CLAUDE_ENV"
# A review that lands posts inline comments, as the real one does - two here -
# so the count pq reads at collection has moved; \`empty\` exits just as cleanly
# and posts nothing, printing its findings instead.
posted() { echo \$(( \$(cat "$COMMENTS") + 2 )) > "$COMMENTS"; }
case "\$(cat "$MODE")" in
  sleep)     sleep 30; exit 0 ;;
  ok)        posted; printf '{"is_error":false,"total_cost_usd":1.2,"duration_ms":5000,"session_id":"ok-%s","permission_denials":[]}\n' "\$\$"; exit 0 ;;
  empty)     printf '{"is_error":false,"total_cost_usd":0.8,"session_id":"empty-%s","result":"Found 2 issues, both outside the diff, so printed here: a and b.","permission_denials":[]}\n' "\$\$"; exit 0 ;;
  fail)      printf '{"is_error":true}\n'; exit 1 ;;
  malformed) printf 'not json at all\n'; exit 0 ;;
  denied)    printf '{"is_error":false,"permission_denials":[{"tool_name":"Bash","tool_input":{"command":"gh api repos/x/y/pulls/42/comments -f body=hi"}}]}\n'; exit 0 ;;
  otherdeny) posted; printf '{"is_error":false,"permission_denials":[{"tool_name":"Bash","tool_input":{"command":"bundle info activesupport"}}]}\n'; exit 0 ;;
esac
exit 1
EOF
# The comments endpoint answers one id per top-level comment, as pq's --jq asks;
# every call is logged, so the shape of that call can be checked too.
GH_LOG="$STUBBIN/.gh-calls"
cat > "$STUBBIN/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$GH_LOG"
case "\$*" in
  *"pr view"*)  [ -f "$PRJSON" ] && cat "$PRJSON" && exit 0; exit 1 ;;
  *"/comments"*) [ -f "$STUBBIN/.gh-down" ] && exit 1
                 awk -v n="\$(cat "$COMMENTS")" 'BEGIN { for (i = 1; i <= n; i++) print i }'; exit 0 ;;
esac
exit 1
EOF
cat > "$STUBBIN/herdr" <<EOF
#!/bin/sh
{ for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$HERDR_LOG"
case "\$1 \$2" in
  "api snapshot") cat "$PANES_JSON"; exit 0 ;;
  "agent prompt")
    if [ -f "$STUBBIN/.prompt-fail" ]; then
      printf '{"error":{"code":"%s","message":"stub"},"id":"cli:agent:prompt"}\n' "\$(cat "$STUBBIN/.prompt-fail")"; exit 0
    fi
    printf '{"id":"cli:agent:prompt","result":{"submitted":true}}\n'; exit 0 ;;
esac
exit 1
EOF
printf '#!/bin/sh\nexit 0\n' > "$STUBBIN/wt-stub"
chmod +x "$STUBBIN/claude" "$STUBBIN/gh" "$STUBBIN/herdr" "$STUBBIN/wt-stub"
export PATH="$STUBBIN:$PATH"
export PQ_WT="$STUBBIN/wt-stub"

# shellcheck source=/dev/null
source "$HERE/../.local/bin/pq"
sandbox_guard
# shellcheck source=test/lib.sh
source "$HERE/lib.sh"
gum_stub "$STUBBIN" "$PQ_HOME/.gum"
# pq rm asks through gum, at a terminal: the terminal is stood in for.
# shellcheck disable=SC2329  # called by pq rm, not here
at_terminal() { return 0; }

pr_load_all() { :; }

# A permission record, where the agent's PermissionRequest hook would write it.
perm_on()  { mkdir -p "$PQ_HOME/tasks"; task_link "$1"; printf '{"event":"permission","at":1}' > "$(task_home "$1")/agent.json"; }
perm_off() { rm -f "$(task_home "$1")/agent.json"; }
pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { [ "$1" = "$2" ] && ok || bad "$3 (got '$1', want '$2')"; }
has() { case "$1" in *"$2"*) ok ;; *) bad "$3 (got '$1')" ;; esac; }
hasnt() { case "$1" in *"$2"*) bad "$3 (got '$1')" ;; *) ok ;; esac; }

# Any reviewer still sleeping when this file ends must not outlive it.
cleanup() {
  local d
  for d in "$PQ_HOME"/done/*/; do [ -d "$d" ] && review_kill "${d%/}"; done
  sandbox_cleanup
}
trap cleanup EXIT

REPO=$(mktemp -d)
git init -q -b master "$REPO"
git -C "$REPO" -c user.email=test@test -c user.name=test commit -q --allow-empty -m init
mkdir -p "$REPO/.git/refs/remotes/origin"
git -C "$REPO" update-ref refs/remotes/origin/master refs/heads/master
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
TASK_WT=$(mktemp -d)                         # the task's worktree, where the reviewer must run

unset HERDR_ENV HERDR_SOCKET_PATH HERDR_WORKSPACE_ID
PQ_DONE_KEEP=99
PQ_WRAPUP_GRACE=300
PQ_REVIEW_TIMEOUT=1500
PQ_REVIEW_MAX_TRIES=2
PQ_REVIEW_RETRY=600
PQ_REVIEW_SPLIT_LINES=150
PQ_REVIEW_EFFORT=low                    # deliberately not the default (high), so the assertions below prove the knob is passed through

# The clock is pinned, as in test/pq-slots.sh: the gate's timeout, retry and
# grace comparisons all sit on boundaries, and `epoch` is what review_task reads.
FAKE_NOW=$(date -u '+%s')
epoch() { printf '%s' "$FAKE_NOW"; }
now()   { date -u -r "$FAKE_NOW" '+%Y-%m-%dT%H:%M:%SZ'; }
ago()   { date -u -r "$(( FAKE_NOW - $1 ))" '+%Y-%m-%dT%H:%M:%SZ'; }

reset_caches() { PR_CACHE="$PQ_HOME/.test.pr"; PR_ANS="$PQ_HOME/.test.ans"; : > "$PR_CACHE"; : > "$PR_ANS"; }
cache_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$PR_CACHE"; }   # repo branch num state draft base
reset_tasks() {
  local d
  for d in "$PQ_HOME"/done/*/; do [ -d "$d" ] && review_kill "${d%/}"; done
  rm -rf "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done" "$PQ_HOME/archive"
  mkdir -p "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done" "$PQ_HOME/archive"
}
reset_tasks
reset_logs() { : > "$HERDR_LOG"; : > "$CLAUDE_LOG"; : > "$CLAUDE_ENV"; rm -f "$STUBBIN/.prompt-fail"; }
mode() { printf '%s' "$1" > "$MODE"; }
pr_json() {                             # title state draft commits additions deletions
  jq -nc --arg t "$1" --arg s "$2" --argjson d "$3" --argjson c "$4" --argjson a "$5" --argjson r "$6" \
    '{title:$t, state:$s, isDraft:$d, commits:[range($c)|{oid:"x"}], additions:$a, deletions:$r}' > "$PRJSON"
}
pr_json "Do the thing" OPEN true 3 100 20

TICKOUT="$PQ_HOME/.tick.out"
tick() {                                # cap dry -> stdout+stderr in $OUT
  PQ_SUMMARY=""
  tick_body "$1" "$2" > "$TICKOUT" 2>&1
  OUT=$(cat "$TICKOUT")
}

mk_task() {                             # state prio slug branch pane -> task_dir
  local state=$1 prio=$2 slug=$3 branch=$4 pane=$5
  local dir
  dir="$PQ_HOME/$state/$(printf '%014d' $(( 20260101000000 + 10#$prio )))-$slug"
  mkdir -p "$dir"
  {
    printf -- '---\n'
    printf 'repo:     %s\n' "$REPO"
    printf 'branch:   %s\n' "$branch"
    printf 'review:   none\n'   # as pq add writes it for a plan that names no tier
    printf 'model:    sonnet\n'
    printf 'effort:   xhigh\n'
    printf 'intent:   test fixture\n'
    printf 'added:    2026-01-01T00:00:00Z\n'
    printf -- '---\n\nplan body\n'
  } > "$dir/plan.md"
  [ -n "$pane" ] && st_set "$dir" PQ_PANE "$pane"
  st_set "$dir" PQ_WORKTREE "$TASK_WT"
  printf '%s' "$dir"
}
# A done task with an open draft PR #42, its review gate pending.
mk_gated() {                            # prio slug pane -> task_dir
  local d; d=$(mk_task "done" "$1" "$2" "tom/$2" "$3")
  st_set "$d" PQ_LAUNCHED "$(now)"; st_set "$d" PQ_PR 42; st_set "$d" PQ_FINISHED "$(now)"
  st_set "$d" PQ_REVIEW pending
  cache_row "$REPO" "tom/$2" 42 OPEN draft master
  printf '%s' "$d"
}
set_panes() {                           # "pane<TAB>agent<TAB>status" lines
  PIDX=$1; PIDX_OK=1
  if [ -z "$1" ]; then printf '{"result":{"snapshot":{"panes":[]}}}' > "$PANES_JSON"; return; fi
  jq -Rs 'split("\n") | map(select(length > 0) | split("\t")
            | { pane_id: .[0],
                agent:        (if (.[1] // "") == "" then null else .[1] end),
                agent_status: (if (.[2] // "") == "" then null else .[2] end) })
          | { result: { snapshot: { panes: . } } }' <<<"$1" > "$PANES_JSON"
}
claude_calls() { grep -c . "$CLAUDE_LOG" 2>/dev/null || true; }
# The reviewer is launched in the background and review_task returns at once,
# so the stub's log line lands a moment later - poll for it rather than race it.
wait_calls() {                          # n
  local _; for _ in $(seq 1 50); do [ "$(claude_calls)" -ge "$1" ] && return 0; sleep 0.1; done
  return 1
}
prompt_text() { grep "^agent	prompt	" "$HERDR_LOG" | tail -1 | cut -f4; }
# Wait for the stub to have finished writing review.rc - it is a real background
# process, so a bounded poll rather than a fixed sleep.
wait_rc() {                             # task_dir
  local _; for _ in $(seq 1 50); do [ -f "$1/review.rc" ] && return 0; sleep 0.1; done
  return 1
}

echo "== reconcile stamps pending, once, and not under --dry-run ==" >&2
reset_tasks; reset_caches; reset_logs
R=$(mk_task running 001 fresh tom/fresh w1:p1)
st_set "$R" PQ_LAUNCHED "$(now)"
cache_row "$REPO" tom/fresh 42 OPEN draft master
set_panes "$(printf 'w1:p1\tclaude\tworking')"
tick 3 1
eq "$(st "$R" PQ_REVIEW)" "" "--dry-run stamps nothing"
[ -d "$R" ] && ok || bad "--dry-run moves nothing either"
reset_caches; cache_row "$REPO" tom/fresh 42 OPEN draft master
st_set "$R" PQ_STARTED "$(now)"; cost_record "$R" implementer sess-1 3.4
tick 3 0
has "$OUT" "finished fresh - #42 draft (\$3.40 so far)" "the log line says what the task has cost so far"
D=$(ls -d "$PQ_HOME"/done/*-fresh); D=${D%/}
[ -d "$D" ] && ok || bad "the task reaches done/"
eq "$(st "$D" PQ_REVIEW)" "pending" "and its gate is opened"
[ -n "$(st "$D" PQ_WATCH_MINE_SINCE)" ] && ok || bad "and Tom's comment watch is stamped from there"
eq "$(st "$D" PQ_PR)" "42" "alongside the PR number"
eq "$(readlink "$PQ_HOME/tasks/$(basename "$D")")" "$D" "the stable link now points into done/"
review_settled "$D" && bad "pending is not settled" || ok
review_inflight "$D" && ok || bad "pending is in flight"
eq "$(claude_calls)" "0" "the agent was still working, so nothing launched on that tick"

echo "== a task from before the gate is never touched ==" >&2
L=$(mk_task "done" 002 legacy tom/legacy w2:p1)
st_set "$L" PQ_LAUNCHED "$(now)"; st_set "$L" PQ_PR 7; st_set "$L" PQ_FINISHED "$(now)"
reset_caches; cache_row "$REPO" tom/legacy 7 OPEN draft master; cache_row "$REPO" tom/fresh 42 OPEN draft master
set_panes "$(printf 'w1:p1\tclaude\tworking\nw2:p1\tclaude\tidle')"
tick 3 0
eq "$(st "$L" PQ_REVIEW)" "" "an unset key stays unset"
review_settled "$L" && ok || bad "and reads as settled, exactly as it always did"
eq "$(agent_cell "$L" "done")" "wrapping up" "with the cell it always had"

echo "== pending defers while the agent is working, blocked, on a prompt, or herdr is silent ==" >&2
reset_tasks; reset_caches; reset_logs
G=$(mk_gated 010 gated w1:p1)
for s in working blocked; do
  set_panes "$(printf 'w1:p1\tclaude\t%s' "$s")"
  review_task "$G" 0
  eq "$(st "$G" PQ_REVIEW)" "pending" "a $s agent is left alone"
done
set_panes "$(printf 'w1:p1\tclaude\tidle')"
perm_on "$G"
review_task "$G" 0
eq "$(st "$G" PQ_REVIEW)" "pending" "a prompt herdr reads as idle - the agent's permission record holds it back"
perm_off "$G"
PIDX=""; PIDX_OK=0
review_task "$G" 0
eq "$(st "$G" PQ_REVIEW)" "pending" "herdr silent is no verdict"
eq "$(claude_calls)" "0" "and nothing was launched through any of that"

echo "== pending waits while a restack is due: the reviewer only sees a layer on its real base ==" >&2
set_panes "$(printf 'w1:p1\tclaude\tidle')"
st_set "$G" PQ_STACK_DUE 123
review_task "$G" 0
eq "$(st "$G" PQ_REVIEW)" "pending" "a restack due holds the gate"
saved_tries=$PQ_REVIEW_MAX_TRIES; PQ_REVIEW_MAX_TRIES=0
review_task "$G" 0
eq "$(st "$G" PQ_REVIEW)" "pending" "with no reviewer to launch too: the self-review reads the same diff"
PQ_REVIEW_MAX_TRIES=$saved_tries
eq "$(claude_calls)" "0" "nothing launched"
st_set "$G" PQ_STACK_DUE ""; st_set "$G" PQ_STACK_NEEDS closed
review_task "$G" 0
eq "$(st "$G" PQ_REVIEW)" "pending" "a parent closed and not decided about holds it too"
st_set "$G" PQ_STACK_NEEDS ""

echo "== --dry-run says what it would do and changes nothing ==" >&2
set_panes "$(printf 'w1:p1\tclaude\tidle')"
OUT=$(review_task "$G" 1 2>&1)
has "$OUT" "would probe #42 and launch a review of gated" "the would-line"
eq "$(st "$G" PQ_REVIEW)" "pending" "state untouched"
eq "$(claude_calls)" "0" "nothing launched"
eq "$(st "$G" PQ_REVIEW_TRIES)" "" "no try counted"

echo "== launch: idle agent, the reviewer runs in the worktree, and the tick returns at once ==" >&2
mode sleep; printf '3' > "$COMMENTS"
# Through a command substitution on purpose: a pipe stays open until its last
# writer exits, so a background reviewer that inherited the tick's stdout would
# make `out=$(pq tick)` wait for the whole review. This is how a monitor hung
# for twenty minutes the first time the gate ran.
#
# Launched from inside a herdr pane, as `pq run` always is: the reviewer must not
# inherit that pane's identity, or herdr's SessionStart hook hands the pane the
# reviewer's session as its own.
T0=$(date +%s)
launch_out=$(export HERDR_PANE_ID=w9:p9 HERDR_TAB_ID=w9:t9 HERDR_WORKSPACE_ID=w9 \
               HERDR_ENV=1 HERDR_SOCKET_PATH=/tmp/herdr-test.sock; review_task "$G" 0 2>&1)
T1=$(date +%s)
[ $(( T1 - T0 )) -lt 5 ] && ok || bad "review_task must not wait for the reviewer, even when its output is captured (took $(( T1 - T0 ))s)"
has "$launch_out" "reviewing #42 with opus in the background" "and says it launched"
eq "$(st "$G" PQ_REVIEW)" "running" "the gate is running"
eq "$(st "$G" PQ_REVIEW_TRIES)" "1" "one try"
eq "$(st "$G" PQ_REVIEW_COMMENTS)" "3" "the comment count at launch is recorded"
wait_calls 1
eq "$(claude_calls)" "1" "one reviewer"
line=$(head -1 "$CLAUDE_LOG")
eq "$(cut -f1 <<<"$line")" "$TASK_WT" "it runs in the task's worktree"
eq "$(head -1 "$CLAUDE_ENV")" "pane=unset tab=unset workspace=unset env=1 socket=/tmp/herdr-test.sock" \
  "without the launching pane's identity, but still able to reach herdr for wt"
# The namer handed its pane a session the same way, so every
# headless claude goes through headless_claude - a bare `claude -p` outside a
# comment is one more pane about to be handed a session.
bare=$(grep -nE '(^|[^_[:alnum:]])claude -p' "$HERE/../.local/bin/pq" | grep -vE '^[0-9]+:[[:space:]]*#')
eq "$bare" "" "no claude -p in pq bypasses headless_claude"
has "$line" "	-p	" "in print mode"
has "$line" "	--model	opus	" "with the reviewer model"
has "$line" "	--permission-mode	auto	" "in auto mode, like the implementer"
has "$line" "	--allowedTools	Bash(gh:*)	" "with gh allowed, or it cannot post - and git left to the classifier"
has "$line" "	--disallowedTools	Edit(/$HOME/**)	Bash(gh pr ready:*)	Bash(gh pr merge:*)	Bash(gh pr close:*)	" \
  "read-only under home, and the draft left for its author to mark ready"
has "$line" "	Bash(git checkout:*)	Bash(git switch:*)	Bash(git restore:*)	Bash(git reset:*)	Bash(git stash:*)	Bash(git clean:*)	Bash(git commit:*)	Bash(git push:*)	--append-system-prompt	" \
  "and none of the git verbs that discard the implementer's work or write over its branch"
has "$line" "	--append-system-prompt	You are reviewing pull request #42 " "briefed on this pull request"
has "$line" "Run any sub-agent you start in the foreground and wait for its result" "told never to leave a sub-agent running behind it"
has "$line" "through \`wt test <cmd>\`" "and told to run specs through wt test, not on the shared database"
# One line, or this stub's log - one call per line - would split it; quote-free
# by the convention dispatch_prompt keeps.
case "$(review_brief 42)" in *"'"*|*$'\n'*) bad "the brief must be one line and quote-free" ;; *) ok ;; esac
has "$line" "	--output-format	json	" "and JSON out"
has "$line" "	--add-dir	$PQ_HOME/tasks/$(basename "$G")	" "with the task's own directory opened to it, through the stable path"
# The level must come FIRST and the target last: the skill reads the first
# non-flag token as the level and everything after it as the target, so the
# other order loses both - see the comment above review_cmd.
has "$line" "	/code-review low --comment 42 --max-findings all	" "the skill, the level FIRST, --comment, then the PR as the target, and every finding"
PID=$(st "$G" PQ_REVIEW_PID)
[ -n "$PID" ] && review_alive "$PID" && ok || bad "the process group is recorded and alive"
[ -f "$G/review.rc" ] && bad "no exit code yet while it runs" || ok
eq "$(review_cell "$G")" "reviewing $(age_since "$(st "$G" PQ_REVIEW_AT)")" "the cell says reviewing, with an age"

echo "== once-only: a running gate launches nothing more ==" >&2
review_task "$G" 0 >/dev/null 2>&1
sleep 0.3
eq "$(claude_calls)" "1" "still one reviewer"
eq "$(st "$G" PQ_REVIEW)" "running" "still running"

echo "== slot_held and slot_state hold the slot with no clock while in flight ==" >&2
st_set "$G" PQ_WRAPUP_SINCE "$(ago 900)"
slot_held "$G" && ok || bad "an idle implementer under review still holds its slot"
eq "$(st "$G" PQ_WRAPUP_SINCE)" "" "and the wrap-up clock is cleared, not run"
eq "$(slot_state "$G")" "wrapping up" "slot_state agrees"
eq "$(active_slots)" "$(printf '0\t1')" "so the cap counts it"
eq "$(agent_cell "$G" "done")" "reviewing $(age_since "$(st "$G" PQ_REVIEW_AT)")" "and the listing says why"

echo "== timeout kills the process group and counts a failed try ==" >&2
FAKE_NOW=$(( FAKE_NOW + PQ_REVIEW_TIMEOUT + 1 ))
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
sleep 0.3
review_alive "$PID" && bad "the reviewer's process group must be dead" || ok
eq "$(st "$G" PQ_REVIEW)" "pending" "back to pending - one try left"
eq "$(st "$G" PQ_REVIEW_RESULT)" "timeout" "with the reason"
eq "$(st "$G" PQ_REVIEW_RETRY_AT)" "$(( FAKE_NOW + PQ_REVIEW_RETRY ))" "and a retry armed"
has "$(cat "$PQ_HOME/.out")" "ran past ${PQ_REVIEW_TIMEOUT}s" "said out loud"
eq "$(cat "$G/cost/review-try-1.json" 2>/dev/null)" '{"what":"review","usd":null}' "and the try is booked as unknown - a killed reviewer leaves no cost to read"

echo "== RETRY_AT is honoured, then the second try runs ==" >&2
reset_logs; mode ok
review_task "$G" 0 >/dev/null 2>&1
eq "$(claude_calls)" "0" "nothing before the retry is due"
FAKE_NOW=$(( FAKE_NOW + PQ_REVIEW_RETRY + 1 ))
review_task "$G" 0 >/dev/null 2>&1
wait_calls 1
eq "$(claude_calls)" "1" "the retry launches"
eq "$(st "$G" PQ_REVIEW_TRIES)" "2" "second try"

echo "== completion: posted, then the follow-up is delivered ==" >&2
wait_rc "$G" && ok || bad "the ok stub should have written review.rc"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "posted" "collected as posted"
eq "$(st "$G" PQ_REVIEW_RESULT)" "ok" "with an ok result"
has "$(cat "$PQ_HOME/.out")" "review of #42 posted - 2 inline comments (\$1.20, 0m5s)" "what landed, cost and duration are reported"
hasnt "$(cat "$PQ_HOME/.out")" "the follow-up waits" "with no security review asked for, nothing holds the follow-up"
eq "$(cut -f1,2,5 <<<"$(cost_sum "$G")")" $'1.2\ttrue\t1.2' "the try is booked beside the unknown one, so the total is a lower bound"
eq "$(cost_total "$G")" "\$1.20+" "and reads as one"
eq "$(st "$G" PQ_REVIEW_POSTED)" "2" "the two comments that landed are recorded"
eq "$(review_cell "$G")" "reviewed" "the cell says reviewed"
review_inflight "$G" && ok || bad "posted is still in flight - the follow-up has not gone"
st_set "$G" PQ_WRAPUP_SINCE "$(ago 100)"
reset_logs
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "prompted" "delivered"
[ -n "$(st "$G" PQ_REVIEW_PROMPTED)" ] && ok || bad "and stamped"
eq "$(st "$G" PQ_WRAPUP_SINCE)" "" "the wrap-up clock is cleared - this tick's snapshot predates the prompt"
P=$(prompt_text)
has "$P" "pull request #42" "the prompt names the PR"
has "$P" "posted its findings as 2 inline review comments" "and says how many inline comments landed"
has "$P" "gh api repos/{owner}/{repo}/pulls/42/comments" "and how to read them"
has "$P" "gh pr ready 42" "and how to mark it ready"
# The executive summary on top is gone: it repeated the body. What replaces it
# is one last pass over the body, in place.
hasnt "$P" "xecutive summary" "no executive summary is asked for"
has "$P" "make one last pass over the pull request description, editing it in place rather than adding to it" \
  "one final pass over the description before it is marked ready"
has "$P" "every finding you declined goes in Needs you with a link to its thread" "declined findings go in Needs you"
has "$P" "anything you could not verify end to end, in at most three bullets" "with what is unverified, within three bullets"
has "$P" "Retake any screenshot the fixes made stale, publish it again with pq evidence" "stale screenshots are retaken"
has "$P" "add no new section and no summary" "and nothing is added on top"
has "$P" "about 150 words" "within the prose cap"
has "$P" "leave it as it is" "and the tier line pq owns is left alone"
# Fixed threads resolved, declined ones left open: that is what the review tier
# counts as declined findings.
has "$P" "mark its thread resolved (gh api graphql with the resolveReviewThread mutation)" "a fixed finding's thread is resolved"
has "$P" "leave the thread unresolved - pq counts the threads left open as declined findings" "and a declined one left open, saying why"
has "$P" "gh pr edit 42 --body-file" "the body goes through a file rather than being retyped"
has "$P" "Keep every other image the description has" "and nothing the draft carried is dropped"
has "$P" "still stacked rather than side by side into tables" "but stacked screenshots go into tables"
[[ $P == *"one last pass"*"gh pr ready 42"* ]] && ok || bad "the final pass is asked for before the pull request is marked ready"
has "$P" "do neither - do not edit the description and do not mark it ready" "and a stuck pull request gets neither"
has "$P" "Never wait for input" "and that nobody is watching"
hasnt "$P" "'" "quote-free"
hasnt "$P" "single commit" "no restructure clause for a three-commit PR"
grep -q -- "--wait" "$HERDR_LOG" && bad "no herdr call may carry --wait inside a tick" || ok
eq "$(awk -F'\t' '$1 == "agent" && $2 == "prompt" { print $3 }' "$HERDR_LOG")" "w1:p1" "aimed at the task's pane"
eq "$(review_cell "$G")" "resolving" "the cell says resolving"
review_inflight "$G" && bad "prompted is not in flight - the agent owns its PR again" || ok
review_settled "$G" && bad "but not settled either" || ok

echo "== prompted -> ready once the draft is marked ready; closed and merged settle it ==" >&2
reset_caches; cache_row "$REPO" tom/gated 42 OPEN draft master
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "prompted" "still a draft, still prompted"
reset_caches; cache_row "$REPO" tom/gated 42 OPEN "" master
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "ready" "no longer a draft: ready"
has "$(cat "$PQ_HOME/.out")" "#42 marked ready - the review gate is done" "and said"
eq "$(review_cell "$G")" "" "the cell falls silent"
review_settled "$G" && ok || bad "ready is settled"
st_set "$G" PQ_REVIEW prompted
reset_caches; cache_row "$REPO" tom/gated 42 CLOSED "" master
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "skipped" "a closed PR ends the gate"
eq "$(st "$G" PQ_REVIEW_WHY)" "settled" "as settled"
st_set "$G" PQ_REVIEW prompted
reset_caches; cache_row "$REPO" tom/gated 42 MERGED "" master
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "ready" "a merged PR is as ready as it gets"

echo "== prompted lapses when the agent goes quiet with the draft still open ==" >&2
reset_caches; cache_row "$REPO" tom/gated 42 OPEN draft master
st_set "$G" PQ_REVIEW prompted; st_set "$G" PQ_REVIEW_WHY ""
set_panes "$(printf 'w1:p1\tclaude\tidle')"
st_set "$G" PQ_WRAPUP_SINCE "$(ago 100)"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "prompted" "idle inside the grace is still working on it"
st_set "$G" PQ_WRAPUP_SINCE "$(ago 301)"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "lapsed" "idle past the grace with a draft: lapsed"
eq "$(st "$G" PQ_REVIEW_WHY)" "idle" "for that reason"
has "$(cat "$PQ_HOME/.out")" "still a draft and the agent has gone quiet - look at it" "warned"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(cat "$PQ_HOME/.out")" "" "once"
eq "$(review_cell "$G")" "review lapsed" "the cell says so"
st_set "$G" PQ_REVIEW prompted
set_panes "$(printf 'w1:p1\t\t')"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "lapsed" "an agent that exited with the draft open: lapsed"
eq "$(st "$G" PQ_REVIEW_WHY)" "noagent" "for that reason"

echo "== pq ls: the cells, the needs-you tally, and --json ==" >&2
set_panes "$(printf 'w1:p1\tclaude\tidle')"
reset_caches; cache_row "$REPO" tom/gated 42 OPEN draft master
for pair in "pending:review due" "posted:reviewed" "prompted:resolving" "lapsed:review lapsed"; do
  st_set "$G" PQ_REVIEW "${pair%%:*}"; st_set "$G" PQ_REVIEW_RESULT ok
  eq "$(agent_cell "$G" "done")" "${pair#*:}" "cell for ${pair%%:*}"
done
st_set "$G" PQ_REVIEW posted; st_set "$G" PQ_REVIEW_RESULT failed
eq "$(agent_cell "$G" "done")" "review failed" "cell for a failed review"
st_set "$G" PQ_REVIEW running; st_set "$G" PQ_REVIEW_AT "$(( $(date -u +%s) - 420 ))"
eq "$(agent_cell "$G" "done")" "reviewing 7m" "cell for a running review"
perm_on "$G"
eq "$(agent_cell "$G" "done")" "permission" "a block word keeps precedence"
perm_off "$G"
st_set "$G" PQ_REVIEW lapsed
LS=$(PQ_WIDTH=200 main ls 2>&1)
has "$LS" "review lapsed" "pq ls shows the lapsed gate"
has "$LS" "(1 needs you)" "and counts it as needing you"
J=$(main ls --json 2>/dev/null)
eq "$(jq -r '.[] | select(.task == "gated") | .review' <<<"$J")" "lapsed" "--json carries review"
st_set "$G" PQ_REVIEW posted; st_set "$G" PQ_REVIEW_RESULT ok
J=$(main ls --json 2>/dev/null)
eq "$(jq -r '.[] | select(.task == "gated") | .review_result' <<<"$J")" "ok" "and review_result"

echo "== STUCK: skipped, never reviewed, and a dependent reads it as stalled ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
S=$(mk_gated 020 stuck w3:p1)
pr_json "STUCK: the model is not where the plan says" OPEN true 1 50 5
set_panes "$(printf 'w3:p1\tclaude\tidle')"
# During the gate, a draft is the gate working - not a stalled chain.
eq "$(blocker_state "$REPO" tom/stuck master)" "waiting" "a pending gate's draft is not stalled"
review_task "$S" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$S" PQ_REVIEW)" "skipped" "a STUCK title is skipped"
eq "$(st "$S" PQ_REVIEW_WHY)" "stuck" "for that reason"
eq "$(claude_calls)" "0" "no reviewer"
has "$(cat "$PQ_HOME/.out")" "STUCK pull request - not reviewing it" "said"
eq "$(blocker_state "$REPO" tom/stuck master)" "stalled" "once the gate is settled, the draft is a stalled chain"
eq "$(agent_cell "$S" "done")" "wrapping up" "skipped has no cell of its own"
pr_json "Do the thing" OPEN true 3 100 20

echo "== one big commit adds the restructure clause; several commits or few lines do not ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
B=$(mk_gated 030 big w4:p1)
pr_json "Big blob" OPEN true 1 900 300
set_panes "$(printf 'w4:p1\tclaude\tidle')"
review_task "$B" 0 >/dev/null 2>&1
eq "$(st "$B" PQ_REVIEW_SPLIT)" "1" "one commit over the line is flagged"
eq "$(st "$B" PQ_REVIEW_LINES)" "1200" "with its size"
wait_rc "$B"; review_task "$B" 0 >/dev/null 2>&1; review_task "$B" 0 >/dev/null 2>&1
P=$(prompt_text)
has "$P" "single commit of 1200 changed lines" "the prompt says so"
has "$P" "small logical commits" "and asks for a restructure"
has "$P" "push with --force-with-lease --force-if-includes" "with the push that allows it, and refuses a rewrite it never saw"
case "$P" in "First run git pull --rebase --autostash origin tom/big: GitHub rebases branches in a stack on its own"*) ok ;;
  *) bad "the follow-up opens by syncing the branch (got '$P')" ;; esac
for shape in "5 900 300" "1 15 5"; do
  reset_tasks; reset_caches; reset_logs
  # shellcheck disable=SC2086
  set -- $shape
  B2=$(mk_gated 031 small w4:p1)
  pr_json "Fine" OPEN true "$1" "$2" "$3"
  review_task "$B2" 0 >/dev/null 2>&1
  eq "$(st "$B2" PQ_REVIEW_SPLIT)" "" "$1 commit(s) of $(( $2 + $3 )) lines is not flagged"
  wait_rc "$B2"; review_task "$B2" 0 >/dev/null 2>&1; review_task "$B2" 0 >/dev/null 2>&1
  hasnt "$(prompt_text)" "single commit" "and its prompt has no restructure clause"
done
pr_json "Do the thing" OPEN true 3 100 20

echo "== a failing reviewer is retried, then falls back to self-review ==" >&2
reset_tasks; reset_caches; reset_logs; mode fail
F=$(mk_gated 040 flaky w5:p1)
set_panes "$(printf 'w5:p1\tclaude\tidle')"
review_task "$F" 0 >/dev/null 2>&1
wait_rc "$F"
review_task "$F" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$F" PQ_REVIEW)" "pending" "first failure: back to pending"
eq "$(st "$F" PQ_REVIEW_RESULT)" "failed" "as failed"
has "$(cat "$PQ_HOME/.out")" "review attempt 1 failed" "warned with the attempt number"
has "$(cat "$PQ_HOME/.out")" "retrying in 10m" "and the backoff"
review_task "$F" 0 >/dev/null 2>&1
eq "$(claude_calls)" "1" "RETRY_AT holds the second launch back"
FAKE_NOW=$(( FAKE_NOW + PQ_REVIEW_RETRY + 1 ))
review_task "$F" 0 >/dev/null 2>&1
wait_calls 2
eq "$(claude_calls)" "2" "then it launches again"
wait_rc "$F"
review_task "$F" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$F" PQ_REVIEW)" "posted" "second failure at MAX_TRIES=2: posted"
eq "$(st "$F" PQ_REVIEW_RESULT)" "failed" "as failed"
has "$(cat "$PQ_HOME/.out")" "review failed after 2 attempt(s)" "warned"
has "$(cat "$PQ_HOME/.out")" "asked to self-review instead" "with the fallback named"
eq "$(review_cell "$F")" "review failed" "the cell says review failed"
reset_logs
review_task "$F" 0 >/dev/null 2>&1
eq "$(st "$F" PQ_REVIEW)" "prompted" "the fallback prompt goes out"
P=$(prompt_text)
has "$P" "could not get an independent review of pull request #42" "it says the review did not happen"
has "$P" "the reviewer exited with an error" "and why"
has "$P" "git diff origin/master...HEAD" "and asks for a self-review against the base"
case "$P" in "First run git pull --rebase --autostash origin tom/flaky: "*) ok ;; *) bad "the fallback opens by syncing too (got '$P')" ;; esac
has "$P" "gh pr ready 42" "and still asks for the PR to be marked ready"
has "$P" "one last pass over the pull request description" "with the final pass over the description first"
hasnt "$P" "xecutive summary" "and no executive summary"
hasnt "$P" "inline review comments" "without pretending there are comments to read"
hasnt "$P" "resolveReviewThread" "nor threads to resolve"

echo "== a stacked task's self-review diffs against the branch its pull request is aimed at ==" >&2
reset_tasks; reset_caches; reset_logs
L=$(mk_task "done" 043 layered tom/layered w5:p1)
st_set "$L" PQ_PR 42; st_set "$L" PQ_REVIEW posted; st_set "$L" PQ_REVIEW_RESULT failed
st_set "$L" PQ_STACK_PARENT tom/lower
cache_row "$REPO" tom/layered 42 OPEN draft tom/lower
set_panes "$(printf 'w5:p1\tclaude\tidle')"
review_task "$L" 0 >/dev/null 2>&1
has "$(prompt_text)" "git diff origin/tom/lower...HEAD" "its own layer, not everything below it"
eq "$(live_base "$L")" "tom/lower" "live_base reads the pull request's base"
reset_caches
eq "$(live_base "$L")" "master" "and falls back to the default branch with no row"

echo "== a malformed reply is a failed try too ==" >&2
reset_tasks; reset_caches; reset_logs; mode malformed
M=$(mk_gated 041 garbled w5:p1)
review_task "$M" 0 >/dev/null 2>&1; wait_rc "$M"; review_task "$M" 0 >/dev/null 2>&1
eq "$(st "$M" PQ_REVIEW)" "pending" "garbage out is a failed try"
eq "$(st "$M" PQ_REVIEW_RESULT)" "failed" "recorded as failed"

echo "== a probe that fails counts as a try with backoff ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
rm -f "$PRJSON"
Q=$(mk_gated 042 unprobed w5:p1)
review_task "$Q" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$Q" PQ_REVIEW)" "pending" "no probe, no launch"
eq "$(st "$Q" PQ_REVIEW_TRIES)" "1" "but the try is counted"
has "$(cat "$PQ_HOME/.out")" "could not read #42 with gh" "and named"
eq "$(claude_calls)" "0" "nothing launched blind"
pr_json "Do the thing" OPEN true 3 100 20

echo "== denied: gh refused and nothing landed - no retry, straight to the fallback ==" >&2
reset_tasks; reset_caches; reset_logs; mode denied; printf '0' > "$COMMENTS"
N=$(mk_gated 050 refused w6:p1)
set_panes "$(printf 'w6:p1\tclaude\tidle')"
review_task "$N" 0 >/dev/null 2>&1; wait_rc "$N"
review_task "$N" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$N" PQ_REVIEW)" "posted" "denied is not retried - it cannot succeed"
eq "$(st "$N" PQ_REVIEW_RESULT)" "denied" "recorded as denied"
has "$(cat "$PQ_HOME/.out")" "denied permission to post through gh - check PQ_REVIEW_TOOLS" "loud, and it names the knob"
wait_calls 1
eq "$(claude_calls)" "1" "one launch only"
reset_logs
review_task "$N" 0 >/dev/null 2>&1
has "$(prompt_text)" "the reviewer was denied permission to post" "the fallback prompt says why"

echo "== a gh refusal with comments landing anyway is a review that posted ==" >&2
reset_tasks; reset_caches; reset_logs; mode denied; printf '0' > "$COMMENTS"
N2=$(mk_gated 051 landed w6:p1)
review_task "$N2" 0 >/dev/null 2>&1; wait_rc "$N2"
printf '11' > "$COMMENTS"                 # eleven comments appeared while it ran
review_task "$N2" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$N2" PQ_REVIEW_RESULT)" "ok" "the count went up, so it posted"
has "$(cat "$PQ_HOME/.out")" "reached for things it was denied" "the denial is still warned about"
printf '0' > "$COMMENTS"

echo "== denials off the posting path never change the verdict ==" >&2
reset_tasks; reset_caches; reset_logs; mode otherdeny
N3=$(mk_gated 052 curious w6:p1)
review_task "$N3" 0 >/dev/null 2>&1; wait_rc "$N3"
review_task "$N3" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$N3" PQ_REVIEW_RESULT)" "ok" "a bundle denial is not a posting failure"
has "$(cat "$PQ_HOME/.out")" "1 denials, 0 of them gh" "but is reported"
mode ok

echo "== a clean exit that posted nothing is a failed try, not a review ==" >&2
# The first reviewer to hit the usage limit exited 0 having posted nothing, and
# the implementer was told to resolve comments that did not exist. Any silent
# non-review has that shape, so what landed is what decides.
reset_tasks; reset_caches; reset_logs; mode empty; printf '4' > "$COMMENTS"
E=$(mk_gated 053 silent w6:p1)
set_panes "$(printf 'w6:p1\tclaude\tidle')"
review_task "$E" 0 >/dev/null 2>&1; wait_rc "$E"
review_task "$E" 1 >/dev/null 2>&1
eq "$(compgen -G "$E/cost/*" | wc -l | tr -d ' ')" 0 "--dry-run books nothing"
review_task "$E" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$E" PQ_REVIEW)" "pending" "nothing landed: back to pending for another try"
eq "$(cut -f5 <<<"$(cost_sum "$E")")" 0.8 "a try that posted nothing cost just as much, and is booked"
eq "$(st "$E" PQ_REVIEW_RESULT)" "empty" "recorded as empty"
has "$(cat "$PQ_HOME/.out")" "posted no inline comments on #42" "and said"
has "$(cat "$E/review.md")" "printed here" "its reply is kept, in case it printed what it could not post"
FAKE_NOW=$(( FAKE_NOW + PQ_REVIEW_RETRY + 1 ))
review_task "$E" 0 >/dev/null 2>&1; wait_calls 2; wait_rc "$E"
review_task "$E" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$E" PQ_REVIEW)" "posted" "the second empty try ends the ladder"
eq "$(st "$E" PQ_REVIEW_RESULT)" "empty" "still as empty"
eq "$(review_cell "$E")" "review failed" "and pq ls says the review did not happen"
eq "$(compgen -G "$E/cost/*.json" | wc -l | tr -d ' ')" 2 "each try is a session of its own in the ledger"
eq "$(cut -f1,2,5 <<<"$(cost_sum "$E")")" $'1.6\tfalse\t1.6' "summed"
reset_logs
review_task "$E" 0 >/dev/null 2>&1
P=$(prompt_text)
has "$P" "could not get an independent review of pull request #42" "the follow-up is the fallback"
has "$P" "the reviewer finished without posting anything on it" "with the reason"
has "$P" "$PQ_HOME/tasks/$(basename "$E")/review.md" "pointing at the reply, through the stable path"
hasnt "$P" "inline review comments" "and no talk of comments to read"
mode ok

echo "== gh unable to count at collection takes the review at its word ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok; printf '0' > "$COMMENTS"
U=$(mk_gated 054 uncounted w6:p1)
review_task "$U" 0 >/dev/null 2>&1; wait_rc "$U"
touch "$STUBBIN/.gh-down"
review_task "$U" 0 >"$PQ_HOME/.out" 2>&1
rm -f "$STUBBIN/.gh-down"
eq "$(st "$U" PQ_REVIEW_RESULT)" "ok" "gh failing is not the reviewer failing"
eq "$(st "$U" PQ_REVIEW_POSTED)" "" "and no count is invented"
reset_logs; review_task "$U" 0 >/dev/null 2>&1
has "$(prompt_text)" "posted its findings as inline review comments" "the follow-up names no number it does not have"

echo "== the count reads every page, and only the threads a review opens ==" >&2
grep -q -- '--paginate' "$GH_LOG" && ok || bad "the count must page past GitHub's 30 (log: $(cat "$GH_LOG"))"
grep -q 'in_reply_to_id == null' "$GH_LOG" && ok || bad "and count top-level comments, not the replies under them"

echo "== a stale pid is a failed try ==" >&2
reset_tasks; reset_caches; reset_logs; mode sleep
Z=$(mk_gated 060 vanished w7:p1)
set_panes "$(printf 'w7:p1\tclaude\tidle')"
review_task "$Z" 0 >/dev/null 2>&1
PID=$(st "$Z" PQ_REVIEW_PID)
kill -KILL -- "-$PID" 2>/dev/null; sleep 0.3
rm -f "$Z/review.rc"
# Launched long ago, and noticed only now: its window must still end at the timeout.
LAUNCH=$(( $(epoch) - 5 * PQ_REVIEW_TIMEOUT )); st_set "$Z" PQ_REVIEW_AT "$LAUNCH"
review_task "$Z" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$Z" PQ_REVIEW)" "pending" "a reviewer that died without an exit code is a failed try"
has "$(cat "$PQ_HOME/.out")" "gone without leaving an exit code" "said"
eq "$(review_windows "$Z")" " $LAUNCH-$((LAUNCH + PQ_REVIEW_TIMEOUT))" "a vanished try's window ends at the timeout, not when a tick noticed"
mode ok

echo "== agent_blocked: the follow-up waits, says so once, and lands later ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
A=$(mk_gated 070 dialog w8:p1)
st_set "$A" PQ_REVIEW posted; st_set "$A" PQ_REVIEW_RESULT ok
set_panes "$(printf 'w8:p1\tclaude\tidle')"
printf 'agent_blocked' > "$STUBBIN/.prompt-fail"
review_task "$A" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$A" PQ_REVIEW)" "posted" "still posted"
eq "$(st "$A" PQ_REVIEW_WAIT)" "blocked" "waiting on the dialog"
has "$(cat "$PQ_HOME/.out")" "the review follow-up waits for you to answer it" "said"
review_task "$A" 0 >"$PQ_HOME/.out" 2>&1
eq "$(cat "$PQ_HOME/.out")" "" "once"
rm -f "$STUBBIN/.prompt-fail"
review_task "$A" 0 >/dev/null 2>&1
eq "$(st "$A" PQ_REVIEW)" "prompted" "delivered on the first tick the dialog is gone"
eq "$(st "$A" PQ_REVIEW_WAIT)" "" "and the wait is cleared"

echo "== posted with no agent lapses, once ==" >&2
reset_tasks; reset_caches; reset_logs
X=$(mk_gated 080 exited w9:p1)
st_set "$X" PQ_REVIEW posted; st_set "$X" PQ_REVIEW_RESULT ok
set_panes "$(printf 'w9:p1\t\t')"
review_task "$X" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$X" PQ_REVIEW)" "lapsed" "no agent to prompt"
eq "$(st "$X" PQ_REVIEW_WHY)" "noagent" "for that reason"
has "$(cat "$PQ_HOME/.out")" "its agent is gone - resolve the comments yourself" "warned"
review_task "$X" 0 >"$PQ_HOME/.out" 2>&1
eq "$(cat "$PQ_HOME/.out")" "" "once"
grep -q "^agent	prompt" "$HERDR_LOG" && bad "nothing is prompted into an empty pane" || ok

echo "== a PR that settles mid-review kills the reviewer, and reap is not held ==" >&2
reset_tasks; reset_caches; reset_logs; mode sleep
V=$(mk_gated 090 settled wA:p1)
set_panes "$(printf 'wA:p1\tclaude\tidle')"
review_task "$V" 0 >/dev/null 2>&1
PID=$(st "$V" PQ_REVIEW_PID)
review_alive "$PID" && ok || bad "the reviewer is running"
reset_caches; cache_row "$REPO" tom/settled 42 MERGED "" master
review_task "$V" 0 >"$PQ_HOME/.out" 2>&1
sleep 0.3
review_alive "$PID" && bad "a settled PR must kill its reviewer" || ok
eq "$(jq -c . "$V/cost/review-try-1.json" 2>/dev/null)" '{"what":"review","usd":null}' "and the try it cut short is booked as unknown"
eq "$(cost_total "$V")" "\$0.00+" "so the total is a lower bound"
eq "$(st "$V" PQ_REVIEW)" "skipped" "and skip the gate"
eq "$(st "$V" PQ_REVIEW_WHY)" "settled" "as settled"
has "$(cat "$PQ_HOME/.out")" "review skipped - #42 has settled" "said"
review_inflight "$V" && bad "nothing holds the slot any more" || ok
st_set "$V" PQ_WRAPUP_SINCE "$(ago 301)"
slot_held "$V" && bad "an idle agent past its grace releases" || ok
mode ok

echo "== pq rm kills a running reviewer ==" >&2
reset_tasks; reset_caches; reset_logs; mode sleep
K=$(mk_gated 095 removed wB:p1)
set_panes "$(printf 'wB:p1\tclaude\tidle')"
review_task "$K" 0 >/dev/null 2>&1
PID=$(st "$K" PQ_REVIEW_PID)
review_alive "$PID" && ok || bad "the reviewer is running"
task_link "$K"
gum_reset; gum_answer ""
( main rm removed ) >/dev/null 2>&1
sleep 0.3
review_alive "$PID" && bad "pq rm must kill the reviewer before deleting its directory" || ok
[ -d "$K" ] && bad "and the task is gone" || ok
[ -L "$PQ_HOME/tasks/$(basename "$K")" ] && bad "and so is its stable link" || ok
mode ok

echo "== PQ_REVIEW_MAX_TRIES=0 is the honest degraded mode ==" >&2
reset_tasks; reset_caches; reset_logs
H=$(mk_gated 096 degraded wC:p1)
set_panes "$(printf 'wC:p1\tclaude\tidle')"
( PQ_REVIEW_MAX_TRIES=0 review_task "$H" 0 ) >/dev/null 2>&1
eq "$(st "$H" PQ_REVIEW)" "posted" "no reviewer, straight to posted"
eq "$(st "$H" PQ_REVIEW_RESULT)" "failed" "as a failure the fallback prompt explains"
eq "$(claude_calls)" "0" "nothing launched"

echo "== through tick_body: the whole gate, and the summary counts it ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
W=$(mk_gated 100 whole wD:p1)
set_panes "$(printf 'wD:p1\tclaude\tidle')"
tick 3 0
eq "$(st "$W" PQ_REVIEW)" "running" "tick 1 launches"
has "$PQ_SUMMARY" ", 1 reviewing" "and the summary counts it"
has "$PQ_SUMMARY" "0 running + 1 wrapping up (cap 3)" "while the slot stays spent"
wait_rc "$W"
reset_caches; cache_row "$REPO" tom/whole 42 OPEN draft master
tick 3 0
eq "$(st "$W" PQ_REVIEW)" "posted" "tick 2 collects"
reset_caches; cache_row "$REPO" tom/whole 42 OPEN draft master
tick 3 0
eq "$(st "$W" PQ_REVIEW)" "prompted" "tick 3 delivers"
hasnt "$PQ_SUMMARY" "reviewing" "prompted is no longer counted as reviewing"
reset_caches; cache_row "$REPO" tom/whole 42 OPEN "" master
tick 3 0
eq "$(st "$W" PQ_REVIEW)" "ready" "tick 4 sees the draft marked ready"
# The review tier runs on the same tick (test/pq-tier.sh covers what it does):
# this gh serves no files, so it is tried, said, and left for the next tick.
grep -q 'pulls/42/files' "$GH_LOG" && ok || bad "the same tick works out the review tier of the pull request now ready"
has "$OUT" "for its review tier - trying again next tick" "and a failure to read it is said"

echo "== through tick_body --dry-run: would-lines only ==" >&2
reset_tasks; reset_caches; reset_logs
Y=$(mk_gated 110 dry wE:p1)
set_panes "$(printf 'wE:p1\tclaude\tidle')"
tick 3 1
has "$OUT" "would probe #42 and launch a review of dry" "the would-line"
eq "$(st "$Y" PQ_REVIEW)" "pending" "nothing changed"
eq "$(claude_calls)" "0" "nothing launched"

echo "== the second review: answers that add app code are reviewed before the pull request is ready ==" >&2
# A worktree with history: the head the first review read, then the answers.
FIXWT=$(mktemp -d)
git -C "$FIXWT" init -q -b tom/fixed
gcommit() { git -C "$FIXWT" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "$1"; }
mkdir -p "$FIXWT/app" "$FIXWT/spec"
printf 'a\n' > "$FIXWT/app/a.rb"; git -C "$FIXWT" add -A; gcommit reviewed
REVIEWED=$(git -C "$FIXWT" rev-parse HEAD)
agent_rec() { mkdir -p "$PQ_HOME/tasks"; task_link "$1"; printf '{"event":"%s","at":%s}' "$2" "$3" > "$(task_home "$1")/agent.json"; }
pr_head() {                             # title state draft commits additions deletions head
  jq -nc --arg t "$1" --arg s "$2" --argjson d "$3" --argjson c "$4" --argjson a "$5" --argjson r "$6" --arg h "$7" \
    '{title:$t, state:$s, isDraft:$d, commits:[range($c)|{oid:"x"}], additions:$a, deletions:$r, headRefOid:$h}' > "$PRJSON"
}
reset_tasks; reset_caches; reset_logs; mode ok
pr_head "Do the thing" OPEN true 3 100 20 "$REVIEWED"
G=$(mk_gated 200 fixed wF:p1)
st_set "$G" PQ_WORKTREE "$FIXWT"
agent_rec "$G" idle $(( FAKE_NOW - 60 ))
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_HEAD)" "$REVIEWED" "the head the first review read is recorded"
wait_rc "$G"; review_task "$G" 0 >/dev/null 2>&1; review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "prompted" "the follow-up goes"
eq "$(st "$G" PQ_REVIEW_STAGED)" "1" "holding the pull request for a look over the fixes"
has "$(cat "$PQ_HOME/.out")" "its fixes are looked over before it is marked ready" "said"
P=$(prompt_text)
has "$P" "Leave no comment unanswered." "it still asks for every finding to be answered"
has "$P" "stop there and leave the pull request a draft: do not edit its description and do not mark it ready yet" "and then to stop"
hasnt "$P" "gh pr ready" "not to mark it ready"
hasnt "$P" "one last pass" "nor to do the description pass yet"
eq "$(review_cell "$G")" "resolving" "resolving, in pq ls"
# Still working: nothing moves.
FAKE_NOW=$(( FAKE_NOW + 120 ))
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_STAGED)" "1" "an agent whose last stop predates the follow-up has not answered yet"
# The answers: an app fix and a spec.
printf 'a\nb\nc\n' > "$FIXWT/app/a.rb"; printf 'x\ny\n' > "$FIXWT/spec/a_spec.rb"; git -C "$FIXWT" add -A; gcommit fixes
eq "$(fix_lines "$G" "$REVIEWED")" "2" "the answers add two app lines; the spec does not count"
agent_rec "$G" idle "$FAKE_NOW"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "pending" "answered: the gate goes round again"
eq "$(st "$G" PQ_REVIEW_ROUND)" "2" "for a second review"
eq "$(st "$G" PQ_REVIEW_FROM)" "$REVIEWED" "from the head the first one read"
eq "$(st "$G" PQ_REVIEW_FIRST)" "ok" "keeping what the first code review came to"
has "$(cat "$PQ_HOME/.out")" "the answers to the review of #42 added 2 app lines - a second review reads them next" "said"
eq "$(review_cell "$G")" "fixes review due" "and pq ls says so"
review_inflight "$G" && ok || bad "the slot stays held through it"
pr_head "Do the thing" OPEN true 4 130 20 "$(git -C "$FIXWT" rev-parse HEAD)"
: > "$CLAUDE_LOG"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
has "$(cat "$PQ_HOME/.out")" "reviewing the fixes to #42 since ${REVIEWED:0:9}" "the second review goes out"
eq "$(st "$G" PQ_REVIEW_HEAD)" "$REVIEWED" "and the first review's head stays put"
has "$(review_cell "$G")" "reviewing fixes" "pq ls says what it is reviewing"
wait_rc "$G"
line=$(head -1 "$CLAUDE_LOG")
# The skill hands the review to a sub-agent that sees its target and nothing of
# the session's system prompt, so the scope must ride in the target.
arg_after() { awk -F'\t' -v f="$2" '{for (i = 1; i < NF; i++) if ($i == f) { print $(i + 1); exit }}' <<<"$1"; }
skill=$(arg_after "$line" json); brief=$(arg_after "$line" --append-system-prompt)
has "$skill" "/code-review low --comment 42. This is a second review. Pull request #42 was reviewed at commit $REVIEWED. An independent code review posted its findings on it as inline review comments. Its author has answered every finding since" \
  "the scope rides in the target, after the pull request"
has "$skill" "git diff $REVIEWED HEAD" "scoped to the answers"
eq "${skill##* --max-findings}" " all" "and every finding, as the first review"
eq "$(grep -o ' -[^ ]*' <<<"$skill" | tr '\n' ' ')" " --comment  --max-findings " "with no word of the scope the skill could read as a flag"
hasnt "$skill" "report" "and told of no report it did not have"
hasnt "$brief" "second review" "and none of it in the brief, which never reaches the review"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "posted" "the second review posted"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "prompted" "its follow-up goes"
eq "$(st "$G" PQ_REVIEW_STAGED)" "" "and this one is the last"
P=$(prompt_text)
has "$P" "pq has reviewed the fixes you made to pull request #42 since its first reviews (git diff $REVIEWED HEAD) and posted 2 more inline review comments on them." "naming what it read and what it found"
has "$P" "one last pass" "then the description pass"
has "$P" "gh pr ready 42" "and marking it ready"
hasnt "$P" "'" "quote-free"
reset_caches; cache_row "$REPO" tom/fixed 42 OPEN "" master
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "ready" "and the gate closes on ready"

echo "== the second review that posts nothing is clean ==" >&2
reset_tasks; reset_caches; reset_logs; mode empty
G=$(mk_gated 201 clean wF:p1)
st_set "$G" PQ_WORKTREE "$FIXWT"
st_set "$G" PQ_REVIEW pending; st_set "$G" PQ_REVIEW_ROUND 2; st_set "$G" PQ_REVIEW_FROM "$REVIEWED"
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1
wait_rc "$G"; review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "posted" "nothing posted is not a failed try"
eq "$(st "$G" PQ_REVIEW_RESULT)" "ok" "it is clean"
eq "$(st "$G" PQ_REVIEW_TRIES)" "1" "and is not retried"
has "$(cat "$PQ_HOME/.out")" "the second review of #42 found nothing in the fixes" "said"
review_task "$G" 0 >/dev/null 2>&1
has "$(prompt_text)" "since its first reviews (git diff $REVIEWED HEAD) and found nothing more to raise." "the follow-up says so, and finishes"
has "$(prompt_text)" "gh pr ready 42" "with marking it ready"

echo "== answers that add no app code: the finishing prompt, no second review ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
HEADNOW=$(git -C "$FIXWT" rev-parse HEAD)
pr_head "Do the thing" OPEN true 3 100 20 "$HEADNOW"
G=$(mk_gated 202 testsonly wF:p1)
st_set "$G" PQ_WORKTREE "$FIXWT"
agent_rec "$G" idle $(( FAKE_NOW - 60 ))
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1; wait_rc "$G"; review_task "$G" 0 >/dev/null 2>&1; review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_STAGED)" "1" "held for a look"
printf 'z\n' >> "$FIXWT/spec/a_spec.rb"; git -C "$FIXWT" add -A; gcommit "spec only"
FAKE_NOW=$(( FAKE_NOW + 60 )); agent_rec "$G" idle "$FAKE_NOW"
: > "$CLAUDE_LOG"
review_task "$G" 0 >"$PQ_HOME/.out" 2>&1
eq "$(st "$G" PQ_REVIEW)" "prompted" "straight to the finish"
eq "$(st "$G" PQ_REVIEW_ROUND)" "" "with no second review"
eq "$(claude_calls)" "0" "and no reviewer launched"
has "$(cat "$PQ_HOME/.out")" "asked to finish #42 and mark it ready - its answers added no app code" "said"
has "$(prompt_text)" "they add no app code for a second review to read" "the finishing prompt says why"
has "$(prompt_text)" "gh pr ready 42" "and asks for ready"

echo "== a report that landed beside a code review that could not run opens the second round too ==" >&2
# The first round as it stood once every reviewer was done: the code reviewer
# out of tries, the security reviewer's report posted.
first_round() {                         # task_dir code_result security_result
  st_set "$1" PQ_WORKTREE "$FIXWT"
  st_set "$1" PQ_REVIEW posted; st_set "$1" PQ_REVIEW_RESULT "$2"; st_set "$1" PQ_REVIEW_HEAD "$REVIEWED"
  st_set "$1" PQ_SECURITY "done"; st_set "$1" PQ_SECURITY_RESULT "$3"; st_set "$1" PQ_SECURITY_POSTED 1
  agent_rec "$1" idle $(( FAKE_NOW - 60 ))
}
reset_tasks; reset_caches; reset_logs; mode ok
pr_head "Do the thing" OPEN true 3 100 20 "$REVIEWED"
G=$(mk_gated 204 selfreview wF:p1)
first_round "$G" timeout ok
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_STAGED)" "1" "held for a look over the fixes"
P=$(prompt_text)
has "$P" "pq could not get an independent review of pull request #42 - the reviewer ran out of time." "the self-review fallback, as before"
has "$P" "The security review the plan asked for has run as well" "with the security report beside it"
has "$P" "stop there and leave the pull request a draft" "and then a stop"
FAKE_NOW=$(( FAKE_NOW + 60 )); agent_rec "$G" idle "$FAKE_NOW"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_ROUND)" "2" "the answers get a second review"
eq "$(st "$G" PQ_REVIEW_FIRST)" "timeout" "which keeps what the first code review came to"
pr_head "Do the thing" OPEN true 4 130 20 "$(git -C "$FIXWT" rev-parse HEAD)"
: > "$CLAUDE_LOG"
review_task "$G" 0 >/dev/null 2>&1
wait_rc "$G"
line=$(head -1 "$CLAUDE_LOG")
has "$line" "This is a second review. Pull request #42 was reviewed at commit $REVIEWED. No independent code review of it could run, so its author reviewed its own diff instead." \
  "told there was no code review, and the author reviewed its own diff"
has "$line" "A security review wrote its findings in the report $(task_home "$G")/security.md." "and where the security findings are"
has "$line" "An answer to a finding of the security report is also wrong if it does not close the hole the report names, on every path the report says it is open." \
  "and what an answer to one must do"
hasnt "$line" "design" "and nothing of a design review it did not have"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW)" "posted" "the second review posted"
eq "$(st "$G" PQ_REVIEW_RESULT)" "ok" "and posted"
eq "$(review_cell "$G")" "review failed" "but pq ls still says the pull request had no independent review"
J=$(main ls --json 2>/dev/null)
eq "$(jq -r '.[] | select(.task == "selfreview") | .review_result' <<<"$J")" "timeout" "and so does --json, with the first review's result"

echo "== a code reviewer denied permission to post opens no second round ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
G=$(mk_gated 205 denied2 wF:p1)
first_round "$G" denied ok
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_STAGED)" "" "a second one would be denied too: no hold"
has "$(prompt_text)" "gh pr ready 42" "the one follow-up it always got"

echo "== nor does a first round in which no reviewer landed ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
G=$(mk_gated 206 nonelanded wF:p1)
first_round "$G" failed timeout
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_STAGED)" "" "nothing independent to answer: no hold, as before"
has "$(prompt_text)" "The security review the plan asked for did not happen" "both self-reviews asked for"
has "$(prompt_text)" "gh pr ready 42" "in the one follow-up it always got"

echo "== the second reviewer is told every report the answers responded to ==" >&2
reset_tasks
G=$(mk_gated 207 allthree wF:p1)
st_set "$G" PQ_REVIEW_FIRST ok
st_set "$G" PQ_SECURITY "done"; st_set "$G" PQ_SECURITY_RESULT ok
st_set "$G" PQ_VISUAL "done"; st_set "$G" PQ_VISUAL_RESULT ok
S=$(rereview_scope "$G" 42 "$REVIEWED")
has "$S" "An independent code review posted its findings on it as inline review comments. A security review wrote its findings in the report $(task_home "$G")/security.md. A design review compared its screens against the design, with screenshots and measurements of its own, and wrote its findings in the report $(task_home "$G")/visual.md. Its author has answered" \
  "the code review, then each report, in order"
has "$S" "An answer to a finding of the design report is also wrong if it does not change what the report measured to what the report asked for." \
  "and what an answer to a design finding must do"
has "$S" "Review only what the author changed since then, git diff $REVIEWED HEAD" "scoped to the answers"
case "$S" in *"'"*|*$'\n'*) bad "the scope must be one line and quote-free" ;; *) ok ;; esac
st_set "$G" PQ_VISUAL_RESULT timeout
S=$(rereview_scope "$G" 42 "$REVIEWED")
has "$S" "No design review of it could run, so its author compared its screens against the design itself." "a design review that could not run is said too"
hasnt "$S" "design report" "with no design report to hold answers to"
st_set "$G" PQ_REVIEW_FIRST ""
has "$(rereview_scope "$G" 42 "$REVIEWED")" "An independent code review posted its findings" "a second round from before the key had an ok code review"

echo "== a task with no agent record, or no reviewed head, gets the one follow-up it always got ==" >&2
reset_tasks; reset_caches; reset_logs; mode ok
pr_head "Do the thing" OPEN true 3 100 20 "$REVIEWED"
G=$(mk_gated 203 nohooks wF:p1)
set_panes "$(printf 'wF:p1\tclaude\tidle')"
review_task "$G" 0 >/dev/null 2>&1; wait_rc "$G"; review_task "$G" 0 >/dev/null 2>&1; review_task "$G" 0 >/dev/null 2>&1
eq "$(st "$G" PQ_REVIEW_STAGED)" "" "no hooks: nothing to say when it has stopped, so no hold"
has "$(prompt_text)" "gh pr ready 42" "and the follow-up asks for ready, as before"
pr_json "Do the thing" OPEN true 3 100 20
rm -rf "$FIXWT"

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

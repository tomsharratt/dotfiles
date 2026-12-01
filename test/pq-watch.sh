#!/usr/bin/env bash
# test/pq-watch.sh - a pull request marked ready is still watched: CI failing,
# a conflict with its base, and a person's review feedback each get its agent
# prompted, once, and anything its agent cannot deal with is handed to you.
#
# Same shape as test/pq-review.sh: `set_panes` steers herdr's snapshot, a
# recording `herdr` answers `agent prompt`, and `gh` serves the pull request
# view and the three comment endpoints from files.
#
# SC2034: the caches and pane index set here are read by the pq sourced below.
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
GH_LOG="$STUBBIN/.gh-calls"
VIEW="$STUBBIN/.view.json"
INLINE="$STUBBIN/.inline.json"; ISSUE="$STUBBIN/.issue.json"; REVIEWS="$STUBBIN/.reviews.json"
printf '{"result":{"snapshot":{"panes":[]}}}' > "$PANES_JSON"
: > "$HERDR_LOG"; : > "$GH_LOG"
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/claude"
cat > "$STUBBIN/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$GH_LOG"
[ -f "$STUBBIN/.gh-down" ] && exit 1
case "\$*" in
  *"pr view"*)          cat "$VIEW" ;;
  *"/pulls/"*"/comments"*) cat "$INLINE" ;;
  *"/issues/"*"/comments"*) cat "$ISSUE" ;;
  *"/reviews"*)         cat "$REVIEWS" ;;
  *) exit 1 ;;
esac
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

pr_load_all() { :; }

# A permission record, where the agent's PermissionRequest hook would write it.
perm_on()  { mkdir -p "$PQ_HOME/tasks"; task_link "$1"; printf '{"event":"permission","at":1}' > "$(task_home "$1")/agent.json"; }
perm_off() { rm -f "$(task_home "$1")/agent.json"; }
pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { if [ "$1" = "$2" ]; then ok; else bad "$3 (got '$1', want '$2')"; fi; }
has() { case "$1" in *"$2"*) ok ;; *) bad "$3 (got '$1')" ;; esac; }
hasnt() { case "$1" in *"$2"*) bad "$3 (got '$1')" ;; *) ok ;; esac; }

cleanup() { sandbox_cleanup; }
trap cleanup EXIT

REPO=$(mktemp -d)
git init -q -b master "$REPO"
git -C "$REPO" -c user.email=test@test -c user.name=test commit -q --allow-empty -m init
mkdir -p "$REPO/.git/refs/remotes/origin"
git -C "$REPO" update-ref refs/remotes/origin/master refs/heads/master
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master

unset HERDR_ENV HERDR_SOCKET_PATH HERDR_WORKSPACE_ID

reset_caches() { PR_CACHE="$PQ_HOME/.test.pr"; PR_ANS="$PQ_HOME/.test.ans"; : > "$PR_CACHE"; : > "$PR_ANS"; }
cache_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$PR_CACHE"; }   # repo branch num state draft base
reset_logs() { : > "$HERDR_LOG"; : > "$GH_LOG"; rm -f "$STUBBIN/.prompt-fail" "$STUBBIN/.gh-down"; }
set_panes() {                           # "pane<TAB>agent<TAB>status" lines
  PIDX=$1; PIDX_OK=1
  jq -Rs 'split("\n") | map(select(length > 0) | split("\t")
            | { pane_id: .[0],
                agent:        (if (.[1] // "") == "" then null else .[1] end),
                agent_status: (if (.[2] // "") == "" then null else .[2] end) })
          | { result: { snapshot: { panes: . } } }' <<<"$1" > "$PANES_JSON"
}
prompts() { grep -c "^agent	prompt	" "$HERDR_LOG" 2>/dev/null || true; }
prompt_text() { grep "^agent	prompt	" "$HERDR_LOG" | tail -1 | cut -f4; }

# The pull request as `gh pr view` would give it. Checks are "name:conclusion"
# or "name:" for one still running, each with its own run and job.
view() {                                # head base_oid mergeable merge_state check...
  local head=$1 boid=$2 mergeable=$3 mstate=$4 c name concl checks="[]" i=0; shift 4
  for c in "$@"; do
    i=$((i + 1)); name=${c%%:*}; concl=${c#*:}
    checks=$(jq -c --arg n "$name" --arg c "$concl" --arg u "https://github.com/o/r/actions/runs/$((900 + i))/job/$((700 + i))$JOBSALT" \
      '. + [ if $c == "" then {__typename:"CheckRun", name:$n, status:"IN_PROGRESS", conclusion:"", detailsUrl:$u}
             else {__typename:"CheckRun", name:$n, status:"COMPLETED", conclusion:$c, detailsUrl:$u} end ]' <<<"$checks")
  done
  jq -n --arg h "$head" --arg b "$boid" --arg m "$mergeable" --arg s "$mstate" --argjson c "$checks" \
    '{headRefOid:$h, baseRefName:"master", baseRefOid:$b, mergeable:$m, mergeStateStatus:$s,
      author:{login:"tom", is_bot:false}, statusCheckRollup:$c}' > "$VIEW"
}
JOBSALT=""
no_feedback() { echo '[]' > "$INLINE"; echo '[]' > "$ISSUE"; echo '[]' > "$REVIEWS"; }
no_feedback

mk_ready() {                            # prio slug pane -> task_dir, its gate over and its PR #42 open and ready
  local d
  d="$PQ_HOME/done/$(printf '%014d' $(( 20260101000000 + 10#$1 )))-$2"
  mkdir -p "$d"
  printf -- '---\nrepo:     %s\nbranch:   tom/%s\nmodel:    sonnet\neffort:   xhigh\nintent:   t\nadded:    2026-01-01T00:00:00Z\n---\n\nplan\n' \
    "$REPO" "$2" > "$d/plan.md"
  st_set "$d" PQ_PANE "$3"; st_set "$d" PQ_PR 42; st_set "$d" PQ_REVIEW ready
  cache_row "$REPO" "tom/$2" 42 OPEN "" master
  printf '%s' "$d"
}

echo "== CI failing on a ready pull request: its idle agent is told, with the runs ==" >&2
reset_caches; reset_logs
D=$(mk_ready 10 cifail w1:p1)
st_set "$D" PQ_WRAPUP_SINCE 2026-01-01T00:00:00Z
set_panes "$(printf 'w1:p1\tclaude\tidle')"
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE" "lint:SUCCESS" "Deploy Preview:SKIPPED"
out=$(watch_task "$D" 0 2>&1)
eq "$(prompts)" "1" "one prompt"
P=$(prompt_text)
has "$P" "CI failed on pull request #42: build (run 901)" "naming the failed check and its run"
has "$P" "gh run view <run> --log-failed" "how to read why"
has "$P" "gh run rerun <run> --failed" "and how to rerun a flake, rather than fix what is not broken"
hasnt "$P" "lint" "a passing check is not mentioned"
hasnt "$P" "'" "quote-free"
case "$P" in "First run git pull --rebase --autostash origin tom/cifail: GitHub rebases branches in a stack on its own"*) ok ;;
  *) bad "it opens by syncing the branch GitHub may have rewritten (got '$P')" ;; esac
eq "$(st "$D" PQ_WATCH_ASKED)" "ci" "the ask is recorded"
eq "$(st "$D" PQ_WATCH_FIXES)" "1" "and counted"
eq "$(st "$D" PQ_WRAPUP_SINCE)" "" "the wrap-up clock is cleared, as the review follow-up clears it"
has "$out" "CI is failing on it - asked its agent to deal with it" "said in the log"
eq "$(agent_cell "$D" "done")" "fixing ci" "pq ls says the agent is on it"

echo "== ...and not told again while it works on it ==" >&2
reset_logs
set_panes "$(printf 'w1:p1\tclaude\tworking')"
watch_task "$D" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "no second prompt while the agent is working"
eq "$(agent_cell "$D" "done")" "fixing ci" "and pq ls says what it is working on"

echo "== the same failure, the agent idle again with no new commit: handed to you ==" >&2
set_panes "$(printf 'w1:p1\tclaude\tidle')"
out=$(watch_task "$D" 0 2>&1)
eq "$(prompts)" "0" "the same failure is never asked about twice"
eq "$(st "$D" PQ_WATCH_NEEDS)" "ci" "it is yours now"
has "$out" "its agent looked and left it as it was - look at it" "said once"
eq "$(agent_cell "$D" "done")" "ci failed" "pq ls says so"
LS=$(PQ_WIDTH=200 main ls 2>&1)
has "$LS" "(1 needs you)" "and counts it as needing you"
reset_caches; cache_row "$REPO" tom/cifail 42 OPEN "" master   # pq ls removes the cache it read
out=$(watch_task "$D" 0 2>&1)
eq "$out" "" "once"

echo "== a push that fails again is a new failure, and a new prompt ==" >&2
view sha2 base1 MERGEABLE UNSTABLE "build:FAILURE"
watch_task "$D" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "a new head is a new failure"
eq "$(st "$D" PQ_WATCH_FIXES)" "2" "the second go"
eq "$(st "$D" PQ_WATCH_NEEDS)" "" "and it is the agent's again"

echo "== ...so is a rerun of the same job that fails again ==" >&2
reset_logs
JOBSALT=0; view sha2 base1 MERGEABLE UNSTABLE "build:FAILURE"; JOBSALT=""
watch_task "$D" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "the rerun's job failed too - a new prompt"
eq "$(st "$D" PQ_WATCH_FIXES)" "3" "the third go"

echo "== WATCH_FIXES goes and it is handed to you ==" >&2
reset_logs
view sha3 base1 MERGEABLE UNSTABLE "build:FAILURE"
out=$(watch_task "$D" 0 2>&1)
eq "$(prompts)" "0" "no fourth prompt"
has "$out" "its agent has had 3 goes at fixing it" "said why"
eq "$(agent_cell "$D" "done")" "ci failed" "and it is yours"

echo "== CI still running, or passing: nothing to say ==" >&2
reset_caches; reset_logs
R=$(mk_ready 11 cirun w2:p1)
set_panes "$(printf 'w2:p1\tclaude\tidle')"
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE" "rspec:"
watch_task "$R" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "one check still running holds the prompt until they have all finished"
view sha1 base1 MERGEABLE CLEAN "build:SUCCESS" "rspec:SUCCESS" "Deploy Preview:SKIPPED"
watch_task "$R" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "a green pull request wants nothing"
eq "$(agent_cell "$R" "done")" "wrapping up" "and reads as it always did"

echo "== a conflict outranks CI, and asks for a rebase, never a merge ==" >&2
reset_caches; reset_logs
C=$(mk_ready 12 conflicted w3:p1)
set_panes "$(printf 'w3:p1\tclaude\tidle')"
view sha1 base1 CONFLICTING DIRTY "build:FAILURE"
watch_task "$C" 0 >/dev/null 2>&1
P=$(prompt_text)
has "$P" "Pull request #42 has merge conflicts with master" "the conflict is what it is told about"
case "$P" in "First run git pull --rebase --autostash origin tom/conflicted: "*) ok ;; *) bad "after syncing first (got '$P')" ;; esac
has "$P" "git fetch origin master, then git rebase origin/master" "rebasing onto the base"
has "$P" "push with git push --force-with-lease --force-if-includes" "pushed so a rewrite it never saw is refused"
has "$P" "a merge commit would stop this pull request merging as part of a stack" "saying why not a merge"
has "$P" "This replaces any rule in your contract against rebasing or force-pushing a ready pull request." "overriding an older contract"
hasnt "$P" "git merge" "never a merge"
hasnt "$P" "'" "quote-free"
hasnt "$P" "CI failed" "one thing at a time"
eq "$(agent_cell "$C" "done")" "fixing conflict" "pq ls"
reset_logs
set_panes "$(printf 'w3:p1\tclaude\tworking')"
view sha1 base2 CONFLICTING DIRTY "build:FAILURE"
watch_task "$C" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "the agent still has the first ask while it works"
set_panes "$(printf 'w3:p1\tclaude\tidle')"
view sha1 base1 CONFLICTING DIRTY "build:FAILURE"
out=$(watch_task "$C" 0 2>&1)
eq "$(prompts)" "0" "idle again with the same conflict: no second prompt"
eq "$(agent_cell "$C" "done")" "conflict" "it is yours"

echo "== a restack due is the conflict's fix: no conflict prompt, but CI is still raised ==" >&2
reset_caches; reset_logs
Q=$(mk_ready 13 restackdue w3:p2)
st_set "$Q" PQ_STACK_PARENT tom/below; st_set "$Q" PQ_STACK_DUE 123
set_panes "$(printf 'w3:p2\tclaude\tidle')"
view sha1 base1 CONFLICTING DIRTY "build:FAILURE"
watch_task "$Q" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "one prompt"
P=$(prompt_text)
hasnt "$P" "merge conflicts" "not about the conflict"
has "$P" "CI failed on pull request #42: build (run 901)" "about CI"
reset_caches; reset_logs
Q=$(mk_ready 15 parentclosed w3:p2)
st_set "$Q" PQ_STACK_PARENT tom/below; st_set "$Q" PQ_STACK_NEEDS closed
view sha1 base1 CONFLICTING DIRTY "build:SUCCESS"
watch_task "$Q" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "a parent closed: no rebase onto abandoned work before you decide"
reset_caches; reset_logs
Q=$(mk_ready 14 restackasked w3:p2)
st_set "$Q" PQ_STACK_PARENT tom/below; st_set "$Q" PQ_STACK_ASKED 1
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE"
watch_task "$Q" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "the restack has the agent's turn: nothing on top of it"
eq "$(grep -c 'pr view' "$GH_LOG")" "0" "and gh is not asked"

echo "== a stacked task's conflict rebases only its own layer, from its fork point ==" >&2
# A real origin, so the fetch and the ancestry check run for real.
ORIGIN=$(mktemp -d); git init -q --bare "$ORIGIN"
git -C "$REPO" remote add origin "$ORIGIN" 2>/dev/null || git -C "$REPO" remote set-url origin "$ORIGIN"
gc() { git -C "$REPO" -c user.email=t@t -c user.name=t "$@"; }
gc checkout -q -b tom/below; gc commit -q --allow-empty -m below; FORK=$(gc rev-parse HEAD)
gc checkout -q -b tom/stackconf; gc commit -q --allow-empty -m "the layer's own"
gc push -q origin tom/stackconf 2>/dev/null; gc checkout -q master
reset_caches; reset_logs
K=$(mk_ready 21 stackconf w3:p3)
st_set "$K" PQ_STACK_PARENT tom/below; st_set "$K" PQ_STACK_FORK "$FORK"
set_panes "$(printf 'w3:p3\tclaude\tidle')"
view sha9 newbelowsha CONFLICTING DIRTY "build:SUCCESS"
watch_task "$K" 0 >/dev/null 2>&1
P=$(prompt_text)
has "$P" "rebase only your own commits, the ones after $FORK, onto the latest master" "it is told to move only its own layer"
has "$P" "git rebase --onto newbelowsha $FORK" "from its fork point onto the base's head as GitHub reports it"
hasnt "$P" "git rebase origin/master" "not a plain rebase that would bring the layer below's old commits back"
eq "$(st "$K" PQ_STACK_FORK)" "newbelowsha" "and that head is its fork point from now on"
# Once GitHub has rebased the branch itself, the old fork point is no longer below it.
reset_caches; reset_logs
K2=$(mk_ready 22 restacked w3:p4)
st_set "$K2" PQ_STACK_PARENT tom/below; st_set "$K2" PQ_STACK_FORK 0123456789abcdef0123456789abcdef01234567
gc push -q origin master:tom/restacked 2>/dev/null
set_panes "$(printf 'w3:p4\tclaude\tidle')"
view sha8 belowsha2 CONFLICTING DIRTY "build:SUCCESS"
watch_task "$K2" 0 >/dev/null 2>&1
P=$(prompt_text)
has "$P" "git fetch origin master, then git rebase origin/master" "a fork point no longer below the branch: a plain rebase"
eq "$(st "$K2" PQ_STACK_FORK)" "belowsha2" "and the fork point still moves to where the layer will sit"
git -C "$REPO" remote remove origin; rm -rf "$ORIGIN"

MARK='<!-- pq:agent -->'
iso() { date -u -r "$(( $(epoch_of "$1") + $2 ))" '+%Y-%m-%dT%H:%M:%SZ'; }

echo "== a person's review feedback, and only that: Tom's unmarked comments count, the agents' marked ones do not ==" >&2
reset_caches; reset_logs
F=$(mk_ready 13 feedback w4:p1)
set_panes "$(printf 'w4:p1\tclaude\tidle')"
view sha1 base1 MERGEABLE CLEAN "build:SUCCESS"
watch_task "$F" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "nothing yet"
S=$(st "$F" PQ_WATCH_SINCE)
[ -n "$S" ] && ok || bad "the watch records when it began"
eq "$(st "$F" PQ_WATCH_MINE_SINCE)" "$S" "and when it first saw the task"
after=$(iso "$S" 60); later=$(iso "$S" 120); before=2025-01-01T00:00:00Z
jq -n --arg a "$after" --arg l "$later" --arg b "$before" --arg m "$MARK" '[
  {id:1, user:{login:"tom", type:"User"}, in_reply_to_id:null, created_at:$b, body:"old"},
  {id:2, user:{login:"tom", type:"User"}, in_reply_to_id:1,    created_at:$a, body:("Leaving this: why\n" + $m)},
  {id:3, user:{login:"copilot[bot]", type:"Bot"}, in_reply_to_id:null, created_at:$a, body:"bot"},
  {id:4, user:{login:"alice", type:"User"}, in_reply_to_id:1, created_at:$l, body:"alice"}]' > "$INLINE"
jq -n --arg a "$after" --arg m "$MARK" '[
  {id:5, user:{login:"github-actions[bot]", type:"Bot"}, created_at:$a, body:"bot"},
  {id:6, user:{login:"tom", type:"User"}, created_at:$a, body:("Rebased\n" + $m)}]' > "$ISSUE"
jq -n --arg a "$after" '[
  {id:7, user:{login:"tom", type:"User"}, state:"COMMENTED", body:"", submitted_at:$a},
  {id:8, user:{login:"bob", type:"User"}, state:"CHANGES_REQUESTED", body:"", submitted_at:$a}]' > "$REVIEWS"
watch_task "$F" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "alice's reply and bob's requested changes are feedback"
P=$(prompt_text)
has "$P" "new review feedback on pull request #42, from alice, bob." "named by who left it - not the marked comments of the agent, a bot, or an empty review of the author"
has "$P" "Leave none unanswered" "and every point answered"
has "$P" "answer on its thread, resolving the thread when you fixed it, or reply with your reasoning and leave it unresolved" "an inline comment is answered on its thread"
has "$P" "one conversation comment that quotes it and says what you did and in which commit" "a conversation comment or a review gets one conversation comment"
has "$P" "End every comment or reply you post on GitHub with $MARK on a line of its own" "every answer is marked"
hasnt "$P" "'" "quote-free"
case "$P" in "First run git pull --rebase --autostash origin tom/feedback: "*) ok ;; *) bad "after syncing first (got '$P')" ;; esac
eq "$(st "$F" PQ_WATCH_SINCE)" "$later" "the watermark moves past what was handed over"
eq "$(agent_cell "$F" "done")" "answering review" "pq ls"
reset_logs
watch_task "$F" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "the same feedback is not handed over twice"
set_panes "$(printf 'w4:p1\tclaude\tidle')"
watch_task "$F" 0 >/dev/null 2>&1
eq "$(agent_cell "$F" "done")" "wrapping up" "its turn over, the ask is answered"

echo "== each kind of unmarked author comment is Tom's: thread, reply, conversation, review body ==" >&2
n=0
for kind in thread reply conversation review; do
  n=$((n + 1)); reset_caches; reset_logs; no_feedback
  K=$(mk_ready $((30 + n)) "kind$kind" "w4:p$((n + 1))")
  set_panes "$(printf 'w4:p%s\tclaude\tidle' "$((n + 1))")"
  view sha1 base1 MERGEABLE CLEAN "build:SUCCESS"
  watch_task "$K" 0 >/dev/null 2>&1
  at=$(iso "$(st "$K" PQ_WATCH_SINCE)" 30)
  case "$kind" in
    thread)       jq -n --arg a "$at" '[{id:1, user:{login:"tom",type:"User"}, in_reply_to_id:null, created_at:$a, body:"fix this"}]' > "$INLINE" ;;
    reply)        jq -n --arg a "$at" '[{id:1, user:{login:"tom",type:"User"}, in_reply_to_id:99, created_at:$a, body:"no, do it"}]' > "$INLINE" ;;
    conversation) jq -n --arg a "$at" '[{id:1, user:{login:"tom",type:"User"}, created_at:$a, body:"hm"}]' > "$ISSUE" ;;
    review)       jq -n --arg a "$at" '[{id:1, user:{login:"tom",type:"User"}, state:"COMMENTED", body:"overall", submitted_at:$a}]' > "$REVIEWS" ;;
  esac
  watch_task "$K" 0 >/dev/null 2>&1
  eq "$(prompts)" "1" "an unmarked $kind from the author reaches the agent"
  eq "$(st "$K" PQ_WATCH_SINCE)" "$at" "$kind: and the watermark moves"
  reset_logs; set_panes "$(printf 'w4:p%s\tclaude\tidle' "$((n + 1))")"
  watch_task "$K" 0 >/dev/null 2>&1
  watch_task "$K" 0 >/dev/null 2>&1
  eq "$(prompts)" "0" "$kind: once"
done
no_feedback

echo "== the code reviewer's own comments, posted unmarked inside its windows, are not Tom's ==" >&2
reset_caches; reset_logs
W=$(mk_ready 36 window w4:p6)
set_panes "$(printf 'w4:p6\tclaude\tidle')"
view sha1 base1 MERGEABLE CLEAN "build:SUCCESS"
watch_task "$W" 0 >/dev/null 2>&1
S=$(st "$W" PQ_WATCH_SINCE); s0=$(epoch_of "$S")
# Two tries: the first ran S+10..S+40, the second launched S+100 and is still running.
st_set "$W" PQ_REVIEW_WINDOWS "$((s0 + 10))-$((s0 + 40)),"; st_set "$W" PQ_REVIEW_AT "$((s0 + 100))"
jq -n --arg a "$(iso "$S" 20)" --arg b "$(iso "$S" 110)" '[
  {id:1, user:{login:"tom",type:"User"}, in_reply_to_id:null, created_at:$a, body:"reviewer try 1"},
  {id:2, user:{login:"tom",type:"User"}, in_reply_to_id:null, created_at:$b, body:"reviewer try 2"}]' > "$INLINE"
watch_task "$W" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "neither try's comments reach the agent"
# The second try ends; Tom comments after it.
printf 0 > "$W/review.rc"
TZ=UTC touch -t "$(date -u -r $((s0 + 150)) '+%Y%m%d%H%M.%S')" "$W/review.rc"
jq -n --arg a "$(iso "$S" 110)" --arg b "$(iso "$S" 200)" '[
  {id:2, user:{login:"tom",type:"User"}, in_reply_to_id:null, created_at:$a, body:"reviewer try 2"},
  {id:3, user:{login:"tom",type:"User"}, in_reply_to_id:null, created_at:$b, body:"tom"}]' > "$INLINE"
watch_task "$W" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "once the reviewer has ended, an unmarked comment is Tom's"
eq "$(st "$W" PQ_WATCH_SINCE)" "$(iso "$S" 200)" "and only that one"
# A reply and a conversation comment made inside a reviewer window are Tom's.
jq -n --arg a "$(iso "$S" 120)" '[{id:5, user:{login:"tom",type:"User"}, in_reply_to_id:3, created_at:$a, body:"reply"}]' > "$INLINE"
jq -n --arg a "$(iso "$S" 121)" '[{id:6, user:{login:"tom",type:"User"}, created_at:$a, body:"conversation"}]' > "$ISSUE"
st_set "$W" PQ_WATCH_SINCE "$(iso "$S" 100)"; reset_logs
st_set "$W" PQ_REVIEW_WINDOWS ""; st_set "$W" PQ_REVIEW_AT "$((s0 + 100))"; rm -f "$W/review.rc"
watch_task "$W" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "a reply under a thread inside a window still counts"
has "$(prompt_text)" "from tom" "and a conversation comment inside one, both handed over"
no_feedback
# A vanished try (no .rc, no end) is over by PQ_REVIEW_TIMEOUT, not open for good.
# A noticed-late end is capped at the timeout (the vanished path itself is driven in pq-review.sh).
rm -f "$W/review.rc"; st_set "$W" PQ_REVIEW_END "$((s0 + 100 + 5 * PQ_REVIEW_TIMEOUT))"
eq "$(review_windows "$W")" " $((s0 + 100))-$((s0 + 100 + PQ_REVIEW_TIMEOUT))" "an end noticed long after the timeout is capped at it"
st_set "$W" PQ_REVIEW_END ""
printf 0 > "$W/review.rc"; TZ=UTC touch -t "$(date -u -r $((s0 + 150)) '+%Y%m%d%H%M.%S')" "$W/review.rc"
# reviewer_launch files the finished try away.
st_set "$W" PQ_REVIEW_AT "$((s0 + 100))"
review_window_close "$W"
has "$(st "$W" PQ_REVIEW_WINDOWS)" "$((s0 + 100))-$((s0 + 150))" "a launch files the last try's window, ended when its .rc landed"
eq "$(st "$W" PQ_REVIEW_AT)" "" "and clears the open one"
rm -f "$W/review.rc"; no_feedback

echo "== comments from before the upgrade are not answered: the author's count only after the stamp ==" >&2
reset_caches; reset_logs
O=$(mk_ready 37 oldpr w4:p7)
set_panes "$(printf 'w4:p7\tclaude\tidle')"
view sha1 base1 MERGEABLE CLEAN "build:SUCCESS"
st_set "$O" PQ_WATCH_SINCE 2025-06-01T00:00:00Z          # a task already being watched, with no stamp
jq -n '[{id:1, user:{login:"tom",type:"User"}, created_at:"2025-07-01T00:00:00Z", body:"CI failed on every shard"}]' > "$ISSUE"
jq -n '[{id:2, user:{login:"tom",type:"User"}, in_reply_to_id:9, created_at:"2025-07-02T00:00:00Z", body:"Leaving this"}]' > "$INLINE"
watch_task "$O" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "the first tick asks about none of them"
M=$(st "$O" PQ_WATCH_MINE_SINCE)
[ -n "$M" ] && ok || bad "and stamps the task"
eq "$(st "$O" PQ_WATCH_SINCE)" "2025-06-01T00:00:00Z" "leaving what was handed over alone"
jq -n --arg a "$(iso "$M" 30)" '[{id:3, user:{login:"tom",type:"User"}, created_at:$a, body:"now do this"}]' > "$ISSUE"
watch_task "$O" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "a new unmarked one gets exactly one prompt"
no_feedback

echo "== a draft is watched for feedback from the moment it opens, but not for CI or conflicts ==" >&2
reset_caches; reset_logs
Z=$(mk_ready 38 draftpr w4:p8)
st_set "$Z" PQ_REVIEW ""
reset_caches; cache_row "$REPO" tom/draftpr 42 OPEN draft master
set_panes "$(printf 'w4:p8\tclaude\tidle')"
view sha1 base1 CONFLICTING DIRTY "build:FAILURE"
watch_task "$Z" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "a draft's failing CI and conflict are not raised"
jq -n --arg a "$(iso "$(st "$Z" PQ_WATCH_MINE_SINCE)" 30)" '[{id:1, user:{login:"tom",type:"User"}, created_at:$a, body:"while a draft"}]' > "$ISSUE"
watch_task "$Z" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "Tom's comment on a draft reaches its agent"
P=$(prompt_text)
hasnt "$P" "CI failed" "about the comment alone"
jq -n --arg a "$(iso "$(st "$Z" PQ_WATCH_MINE_SINCE)" 90)" '[{id:2, user:{login:"tom",type:"User"}, created_at:$a, body:"again"}]' > "$ISSUE"
set_panes "$(printf 'w4:p8\tclaude\tidle')"
eq "$(watch_task "$Z" 1 2>&1 | grep -c "would prompt")" "1" "a dry run says what it would do"
no_feedback

echo "== the review gate has the agent's turn: nothing is prompted, and what was said meanwhile is handed over after it ==" >&2
reset_caches; reset_logs
H=$(mk_ready 39 gated w4:p9)
set_panes "$(printf 'w4:p9\tclaude\tidle')"
view sha1 base1 MERGEABLE CLEAN "build:SUCCESS"
watch_task "$H" 0 >/dev/null 2>&1
st_set "$H" PQ_WATCH_MINE_SINCE 2025-01-01T00:00:00Z; st_set "$H" PQ_WATCH_SINCE 2025-01-01T00:00:00Z
jq -n '[{id:1, user:{login:"tom",type:"User"}, created_at:"2025-06-01T00:00:00Z", body:"hold on"}]' > "$ISSUE"
for gate in pending running posted prompted; do
  st_set "$H" PQ_REVIEW "$gate"
  watch_task "$H" 0 >/dev/null 2>&1
done
eq "$(prompts)" "0" "not while the gate is pending, running, posted or prompted"
st_set "$H" PQ_REVIEW posted
review_deliver "$H" "Read the comments. Never wait for input - there is nobody watching." "asked" "" >/dev/null 2>&1
P=$(prompt_text)
has "$P" "End every comment or reply you post on GitHub with $MARK on a line of its own; a comment without it from the pull request author account is Tom, and is answered like any reviewer comment. Never wait for input" "a gate prompt carries the marker sentence before its never-wait line"
eq "$(st "$H" PQ_WATCH_SINCE)" "2025-01-01T00:00:00Z" "and leaves the watermark, so what was said during the gate is handed over after it"
st_set "$H" PQ_REVIEW ready; reset_logs
watch_task "$H" 0 >/dev/null 2>&1
eq "$(prompts)" "1" "Tom's comment from during the gate reaches the agent once it is over"
[ -n "$(st "$H" PQ_WATCH_GATE_AT)" ] && ok || bad "the first gate prompt is stamped"
# An inline comment from before it was read by the gate prompt, so it is not asked twice.
st_set "$H" PQ_WATCH_SINCE 2025-01-01T00:00:00Z; st_set "$H" PQ_WATCH_GATE_AT 2025-07-01T00:00:00Z
jq -n '[{id:1, user:{login:"tom",type:"User"}, in_reply_to_id:null, created_at:"2025-06-01T00:00:00Z", body:"answered in the gate"}]' > "$INLINE"
echo '[]' > "$ISSUE"; reset_logs; set_panes "$(printf 'w4:p9\tclaude\tidle')"
watch_task "$H" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "an inline comment from before the gate prompt is not handed over again"
no_feedback

echo "== an agent that is gone: handed to you, once ==" >&2
reset_caches; reset_logs
G=$(mk_ready 14 gone w5:p1)
set_panes "$(printf 'w5:p1\t\t')"
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE"
out=$(watch_task "$G" 0 2>&1)
eq "$(prompts)" "0" "nothing is prompted into an empty pane"
has "$out" "CI is failing on it and its agent is gone" "said"
eq "$(agent_cell "$G" "done")" "ci failed" "and it is yours"
eq "$(watch_task "$G" 0 2>&1)" "" "once"

echo "== the agent busy, blocked, on a prompt or on a dialog: it waits ==" >&2
reset_caches; reset_logs
B=$(mk_ready 15 busy w6:p1)
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE"
for s in working blocked; do
  set_panes "$(printf 'w6:p1\tclaude\t%s' "$s")"
  watch_task "$B" 0 >/dev/null 2>&1
done
set_panes "$(printf 'w6:p1\tclaude\tidle')"
perm_on "$B"
watch_task "$B" 0 >/dev/null 2>&1
perm_off "$B"
eq "$(prompts)" "0" "not while it is working, blocked or on a prompt pq has recorded"
printf 'agent_blocked' > "$STUBBIN/.prompt-fail"
out=$(watch_task "$B" 0 2>&1)
has "$out" "waits for you to answer it" "a dialog is said once"
eq "$(st "$B" PQ_WATCH_ASKED)" "" "and nothing is recorded as asked"
rm -f "$STUBBIN/.prompt-fail"
watch_task "$B" 0 >/dev/null 2>&1
eq "$(st "$B" PQ_WATCH_ASKED)" "ci" "it goes on the first tick the dialog is gone"

echo "== not watched: a settled pull request, a gate not over, gh silent ==" >&2
reset_caches; reset_logs
N=$(mk_ready 16 notyet w7:p1)
set_panes "$(printf 'w7:p1\tclaude\tidle')"
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE"
reset_caches; cache_row "$REPO" tom/notyet 42 MERGED "" master
watch_task "$N" 0 >/dev/null 2>&1
reset_caches; cache_row "$REPO" tom/notyet 42 OPEN "" master
st_set "$N" PQ_REVIEW prompted
watch_task "$N" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "none of those is watched"
eq "$(grep -c 'pr view' "$GH_LOG")" "0" "and none of them costs a gh call"
st_set "$N" PQ_REVIEW ready
touch "$STUBBIN/.gh-down"
watch_task "$N" 0 >/dev/null 2>&1
eq "$(prompts)" "0" "gh silent is nothing to judge"
rm -f "$STUBBIN/.gh-down"

echo "== a pull request that settles ends the watch, and what it had asked goes with it ==" >&2
reset_caches; reset_logs
S=$(mk_ready 19 settles w7:p2)
st_set "$S" PQ_WATCH_ASKED conflict; st_set "$S" PQ_WATCH_NEEDS ci
reset_caches; cache_row "$REPO" tom/settles 42 MERGED "" master
watch_task "$S" 1 >/dev/null 2>&1
eq "$(st "$S" PQ_WATCH_ASKED)" "conflict" "a dry run clears nothing"
watch_task "$S" 0 >/dev/null 2>&1
eq "$(st "$S" PQ_WATCH_ASKED)$(st "$S" PQ_WATCH_NEEDS)" "" "merged: nothing asked or handed over any more"
st_set "$S" PQ_WATCH_ASKED conflict; st_set "$S" PQ_REAPED 2026-01-02T00:00:00Z
eq "$(agent_cell "$S" "done")" "-" "and a torn-down task reads - in pq ls, whatever was left behind"

echo "== --dry-run says what it would do and changes nothing ==" >&2
reset_caches; reset_logs
Y=$(mk_ready 17 dry w8:p1)
set_panes "$(printf 'w8:p1\tclaude\tidle')"
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE"
before=$(cat "$Y/state.env")
out=$(watch_task "$Y" 1 2>&1)
has "$out" "would prompt dry about #42 - CI is failing on it" "the would-line"
eq "$(cat "$Y/state.env")" "$before" "state untouched"
eq "$(prompts)" "0" "nothing prompted"

echo "== through tick_body ==" >&2
reset_caches; reset_logs
rm -rf "$PQ_HOME/done"; mkdir -p "$PQ_HOME/done"
T=$(mk_ready 18 ticked w9:p1)
set_panes "$(printf 'w9:p1\tclaude\tidle')"
view sha1 base1 MERGEABLE UNSTABLE "build:FAILURE"
tick_body 3 0 >/dev/null 2>&1
eq "$(st "$T" PQ_WATCH_ASKED)" "ci" "a tick prompts the agent"
grep -q -- "--wait" "$HERDR_LOG" && bad "no herdr call may carry --wait inside a tick" || ok

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

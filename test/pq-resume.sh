#!/usr/bin/env bash
# test/pq-resume.sh - a task whose agent is gone (herdr restarted, the machine
# rebooted, the workspace closed) gets its agent resumed with its conversation
# instead of being handed to you: a missing pane gets a new workspace, a pane
# left holding a shell is reused, and what cannot be revived is handed over as
# it always was.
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
VIEW="$STUBBIN/.view.json"
printf '{"result":{"snapshot":{"panes":[]}}}' > "$PANES_JSON"
: > "$HERDR_LOG"
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/claude"
cat > "$STUBBIN/gh" <<GH
#!/bin/sh
case "\$*" in
  *"pr view"*) cat "$VIEW" ;;
  *) echo '[]' ;;
esac
GH
cat > "$STUBBIN/herdr" <<STUB
#!/bin/sh
{ for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$HERDR_LOG"
case "\$1 \$2" in
  "api snapshot") cat "$PANES_JSON"; exit 0 ;;
  "workspace create")
    printf '{"id":"x","result":{"root_pane":{"pane_id":"w9:p1"},"workspace":{"workspace_id":"w9"}}}\n'; exit 0 ;;
  "agent start")
    if [ -f "$STUBBIN/.start-fail" ]; then printf '{"error":{"code":"agent_start_failed"}}\n'; exit 1; fi
    printf '{"id":"x","result":{"started":true}}\n'; exit 0 ;;
  "agent prompt")
    if [ -f "$STUBBIN/.prompt-fail" ]; then printf '{"error":{"code":"boom"}}\n'; exit 1; fi
    printf '{"id":"x","result":{"submitted":true}}\n'; exit 0 ;;
esac
exit 1
STUB
printf '#!/bin/sh\nexit 0\n' > "$STUBBIN/wt-stub"
chmod +x "$STUBBIN/claude" "$STUBBIN/gh" "$STUBBIN/herdr" "$STUBBIN/wt-stub"
export PATH="$STUBBIN:$PATH"
export PQ_WT="$STUBBIN/wt-stub"

# shellcheck source=/dev/null
source "$HERE/../.local/bin/pq"
sandbox_guard

pr_load_all() { :; }

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { if [ "$1" = "$2" ]; then ok; else bad "$3 (got '$1', want '$2')"; fi; }
has() { case "$1" in *"$2"*) ok ;; *) bad "$3 (got '$1')" ;; esac; }

cleanup() { sandbox_cleanup; }
trap cleanup EXIT

REPO=$(mktemp -d)
git init -q -b master "$REPO"
git -C "$REPO" -c user.email=test@test -c user.name=test commit -q --allow-empty -m init
unset HERDR_ENV HERDR_SOCKET_PATH HERDR_WORKSPACE_ID

reset_caches() { PR_CACHE="$PQ_HOME/.test.pr"; PR_ANS="$PQ_HOME/.test.ans"; : > "$PR_CACHE"; : > "$PR_ANS"; }
cache_row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$PR_CACHE"; }
reset_logs() { : > "$HERDR_LOG"; rm -f "$STUBBIN/.start-fail" "$STUBBIN/.prompt-fail"; }
set_panes() {
  PIDX=$1; PIDX_OK=1
  jq -Rs 'split("\n") | map(select(length > 0) | split("\t")
            | { pane_id: .[0],
                agent:        (if (.[1] // "") == "" then null else .[1] end),
                agent_status: (if (.[2] // "") == "" then null else .[2] end) })
          | { result: { snapshot: { panes: . } } }' <<<"$1" > "$PANES_JSON"
}
starts() { grep -c "^agent	start	" "$HERDR_LOG" 2>/dev/null || true; }
creates() { grep -c "^workspace	create	" "$HERDR_LOG" 2>/dev/null || true; }
start_line() { grep "^agent	start	" "$HERDR_LOG" | tail -1; }

# CI failing on it: a need the watch would prompt its agent about.
view() { jq -n '{headRefOid:"h1", baseRefName:"master", baseRefOid:"b1", mergeable:"MERGEABLE",
  mergeStateStatus:"UNSTABLE", author:{login:"tom", is_bot:false},
  statusCheckRollup:[{__typename:"CheckRun", name:"build", status:"COMPLETED", conclusion:"FAILURE",
    detailsUrl:"https://github.com/o/r/actions/runs/901/job/701"}]}' > "$VIEW"; }
view

WT=$(mktemp -d)
mk_task() {                             # slug pane -> task_dir: ready, PR #42 open, a worktree, a session on file
  local d
  d="$PQ_HOME/done/$(printf '%014d' $(( 20260101000000 + RANDOM )))-$1"
  mkdir -p "$d"
  printf -- '---\nrepo:     %s\nbranch:   tom/%s\nmodel:    sonnet\neffort:   medium\nintent:   t\nadded:    2026-01-01T00:00:00Z\n---\n\nplan\n' \
    "$REPO" "$1" > "$d/plan.md"
  mkdir -p "$d/cost"; printf '{}' > "$d/settings.json"
  st_set "$d" PQ_PANE "$2"; st_set "$d" PQ_PR 42; st_set "$d" PQ_REVIEW ready
  st_set "$d" PQ_WORKTREE "$WT"; st_set "$d" PQ_SESSION "sess-$1"
  cache_row "$REPO" "tom/$1" 42 OPEN "" master
  printf '%s' "$d"
}

echo "== a missing pane: a new workspace on the worktree, and the recorded session resumed ==" >&2
reset_caches; reset_logs
D=$(mk_task gone w1:p1)
set_panes ""
out=$(watch_task "$D" 0 2>&1)
eq "$(creates)" "1" "a workspace is opened"
has "$(grep '^workspace	create	' "$HERDR_LOG")" "--cwd	$WT	" "on the task's worktree"
has "$(start_line)" "--pane	w9:p1" "the agent starts in the new pane"
has "$(start_line)" "--resume	sess-gone" "resuming the recorded session"
has "$(start_line)" "--model	sonnet" "with the plan's model"
eq "$(st "$D" PQ_PANE)" "w9:p1" "the new pane is recorded"
eq "$(st "$D" PQ_WORKSPACE)" "w9" "and its workspace"
has "$out" "gone: resumed its agent (session sess-gone) in a new workspace" "said in the log"

echo "== a pane holding only a shell: reused ==" >&2
reset_caches; reset_logs
D=$(mk_task shell w2:p1)
set_panes "$(printf 'w2:p1\t\t')"
out=$(watch_task "$D" 0 2>&1)
eq "$(creates)" "0" "no new workspace"
has "$(start_line)" "--pane	w2:p1" "started in the same pane"
has "$out" "(session sess-shell) in its pane" "said in the log"

echo "== a task from before session ids: the newest implementer in cost/ ==" >&2
reset_caches; reset_logs
D=$(mk_task old w3:p1); st_set "$D" PQ_SESSION ""
printf '{"what":"name","usd":1}' > "$D/cost/namer.json"
printf '{"what":"implementer","usd":1}' > "$D/cost/older.json"
sleep 1
printf '{"what":"implementer","usd":2}' > "$D/cost/newer.json"
sleep 1
printf '{"what":"review","usd":3}' > "$D/cost/rev.json"
set_panes ""
watch_task "$D" 0 >/dev/null 2>&1
has "$(start_line)" "--resume	newer" "its newest implementer session"

echo "== not revived: no session, a gone worktree, a settled pull request, a reaped task ==" >&2
reset_caches; reset_logs
D=$(mk_task nosid w4:p1); st_set "$D" PQ_SESSION ""
set_panes ""
out=$(watch_task "$D" 0 2>&1)
eq "$(starts)" "0" "no session id, no start"
has "$out" "its agent is gone - look at it" "handed over as before"

D=$(mk_task nowt w5:p1); st_set "$D" PQ_WORKTREE "$WT/not-there"
watch_task "$D" 0 >/dev/null 2>&1
eq "$(starts)" "0" "a gone worktree is not revived"

reset_caches
D=$(mk_task settled w6:p1); reset_caches; cache_row "$REPO" tom/settled 42 MERGED "" master
agent_revivable "$D" && bad "a merged pull request is revivable" || ok

D=$(mk_task reaped w7:p1); st_set "$D" PQ_REAPED 2026-01-01T00:00:00Z
agent_revivable "$D" && bad "a reaped task is revivable" || ok

echo "== two failed revives, then handed over ==" >&2
reset_caches; reset_logs
D=$(mk_task flaky w8:p1)
set_panes ""
touch "$STUBBIN/.start-fail"
watch_task "$D" 0 >/dev/null 2>&1
eq "$(st "$D" PQ_REVIVES)" "1" "the first try is counted"
watch_task "$D" 0 >/dev/null 2>&1
eq "$(st "$D" PQ_REVIVES)" "2" "the second"
out=$(watch_task "$D" 0 2>&1)
eq "$(starts)" "2" "no third start"
has "$out" "its agent is gone - look at it" "handed over as before"

echo "== a landed prompt clears the count ==" >&2
st_set "$D" PQ_REVIVES 1
set_panes "$(printf 'w9:p1\tclaude\tidle')"
st_set "$D" PQ_PANE w9:p1
agent_prompt "$D" hello >/dev/null
eq "$(st "$D" PQ_REVIVES)" "" "cleared"

echo "== the review gate's lapse revives too ==" >&2
reset_caches; reset_logs
D=$(mk_task gate w10:p1); st_set "$D" PQ_REVIEW posted
set_panes ""
review_task "$D" 0 >/dev/null 2>&1
has "$(start_line)" "--resume	sess-gate" "a posted review resumes the agent"
eq "$(st "$D" PQ_REVIEW)" "posted" "and still owes its follow-up"

echo "== the same tick never revives twice, and the old hook record is cleared ==" >&2
reset_caches; reset_logs
D=$(mk_task twice w11:p1); set_panes ""
perm_dir=$(task_home "$D"); mkdir -p "$perm_dir"; printf '{"event":"permission","at":1}' > "$perm_dir/agent.json"
watch_task "$D" 0 >/dev/null 2>&1
watch_task "$D" 0 >/dev/null 2>&1
eq "$(starts)" "1" "the snapshot knows the agent is back"
eq "$(agent_event "$D" | cut -f1)" "idle" "the stale record is rewritten as idle"

echo "== a need its agent already had its goes at is handed over, not revived ==" >&2
reset_caches; reset_logs
D=$(mk_task spent w12:p1); st_set "$D" PQ_WATCH_FIXES 3; set_panes ""
out=$(watch_task "$D" 0 2>&1)
eq "$(starts)" "0" "no resume"
has "$out" "its agent has had 3 goes at fixing it" "handed over for the real reason"

echo "== a shell outside the worktree root is left to you; a failed start closes its new workspace ==" >&2
reset_caches; reset_logs
D=$(mk_task sub w13:p1)
PIDX=$(printf 'w13:p1\t\t\t%s/sub\t%s/sub' "$WT" "$WT"); PIDX_OK=1
watch_task "$D" 0 >/dev/null 2>&1
eq "$(starts)$(creates)" "00" "no resume from a subdirectory, and no second workspace beside the task's own"
reset_logs
D=$(mk_task closes w15:p1); set_panes ""; touch "$STUBBIN/.start-fail"
watch_task "$D" 0 >/dev/null 2>&1
has "$(cat "$HERDR_LOG")" "workspace	close	w9" "a workspace opened for a start that failed is closed"

echo "== a resume that took is proven by a later hook record; one that did not is bounded ==" >&2
reset_caches; reset_logs
D=$(mk_task loop w16:p1); set_panes "$(printf 'w16:p1\t\t')"
st_set "$D" PQ_REVIVES 2; st_set "$D" PQ_REVIVED_AT 100
agent_revivable "$D" && bad "two unproven revives are the limit" || ok
perm_dir=$(task_home "$D"); mkdir -p "$perm_dir"; printf '{"event":"idle","at":200}' > "$perm_dir/agent.json"
agent_revivable "$D" && ok || bad "a hook record after the resume proves it"
eq "$(st "$D" PQ_REVIVES)" "" "and the count starts over"

echo "== a resume rewrites a stale permission record as idle and clears an unsent nudge ==" >&2
reset_caches; reset_logs
D=$(mk_task fresh w17:p1); set_panes ""
perm_dir=$(task_home "$D"); mkdir -p "$perm_dir"; printf '{"event":"permission","at":1}' > "$perm_dir/agent.json"
st_set "$D" PQ_SENT_AT 5; st_set "$D" PQ_WRAPUP_SINCE 2026-01-01T00:00:00Z
agent_revive "$D" >/dev/null 2>&1
eq "$(agent_event "$D" | cut -f1)" "idle" "idle, so the quiet check sees the agent"
eq "$(st "$D" PQ_SENT_AT)$(st "$D" PQ_WRAPUP_SINCE)" "" "nothing left over from before the restart"

echo "== a gate already answered before the restart is not asked again ==" >&2
reset_caches; reset_logs
D=$(mk_task answered w18:p1); st_set "$D" PQ_REVIEW prompted; st_set "$D" PQ_REVIEW_STAGED 1
st_set "$D" PQ_REVIEW_PROMPTED 1970-01-01T00:01:40Z
printf 'x' > "$D/gate-prompt.txt"
cache_row "$REPO" tom/answered 42 OPEN true master
perm_dir=$(task_home "$D"); mkdir -p "$perm_dir"; printf '{"event":"idle","at":500}' > "$perm_dir/agent.json"
set_panes ""
review_task "$D" 0 >/dev/null 2>&1
eq "$(st "$D" PQ_REVIEW_RESEND)" "" "no resend"
eq "$(agent_event "$D" | cut -f1,2)" "$(printf 'idle\t500')" "and the record that says it answered is kept"

echo "== the review gate sends a resumed agent exactly the prompt it was last given ==" >&2
reset_caches; reset_logs
D=$(mk_task resend w14:p1); st_set "$D" PQ_REVIEW posted
cache_row "$REPO" tom/resend 42 OPEN true master
set_panes "$(printf 'w14:p1\tclaude\tidle')"
review_task "$D" 0 >/dev/null 2>&1
eq "$(st "$D" PQ_REVIEW)" "prompted" "the follow-up went"
FIRST=$(grep '^agent	prompt	' "$HERDR_LOG" | tail -1 | cut -f4)
[ -n "$FIRST" ] && ok || bad "a prompt was sent"
reset_logs
set_panes ""
reset_caches; cache_row "$REPO" tom/resend 42 OPEN true master
st_set "$D" PQ_WRAPUP_SINCE 2026-01-01T00:00:00Z
review_task "$D" 0 >/dev/null 2>&1
eq "$(st "$D" PQ_REVIEW_RESEND)" "1" "owing the prompt after the resume"
set_panes "$(printf 'w9:p1\tclaude\tidle')"
reset_caches; cache_row "$REPO" tom/resend 42 OPEN true master
st_set "$D" PQ_WRAPUP_SINCE 2026-01-01T00:00:00Z
review_task "$D" 0 >/dev/null 2>&1
eq "$(grep -c '^agent	prompt	' "$HERDR_LOG")" "1" "sent once it reads idle"
eq "$(grep '^agent	prompt	' "$HERDR_LOG" | tail -1 | cut -f4)" "$FIRST" "the same text, mark sentence and all"
eq "$(st "$D" PQ_REVIEW_RESEND)" "" "and no longer owed"
eq "$(st "$D" PQ_WRAPUP_SINCE)" "" "the wrap-up clock starts over"
reset_logs
st_set "$D" PQ_REVIEW_RESEND 1; touch "$STUBBIN/.prompt-fail"
reset_caches; cache_row "$REPO" tom/resend 42 OPEN true master
review_task "$D" 0 >/dev/null 2>&1
reset_caches; cache_row "$REPO" tom/resend 42 OPEN true master
out=$(review_task "$D" 0 2>&1)
eq "$(st "$D" PQ_REVIEW_WAIT)" "error" "a failed resend is said once, not silently retried"
eq "$out" "" "and not every tick"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

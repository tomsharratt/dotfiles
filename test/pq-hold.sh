#!/usr/bin/env bash
# test/pq-hold.sh - a plan's Model:, Effort: and Hold: lines: read by pattern,
# the wizard starting its questions on the first two, and a hold - written at
# add, skipped by fill, read by `pq ls` and let go by `pq release`.
#
# The forge is a hand-primed PR cache, and `wt` and `herdr` are the stubs
# test/pq-kind.sh uses.
#
# SC2034: the caches set here are read by the pq sourced below.
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# SC2016: the backticks in the sample plans are markdown, not a substitution.
# shellcheck disable=SC2034,SC2015,SC2016
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"

PQ_HOME=$(mktemp -d)
export PQ_HOME
# Held in a name pq never assigns, as test/pq-tier.sh does: cleanup only ever
# removes what this file made.
TEST_PLANS=$(mktemp -d)
export PQ_PLANS_DIR=$TEST_PLANS

STUBBIN=$(mktemp -d)
FILES="$STUBBIN/.files.json"; GH_LOG="$STUBBIN/.gh-calls"
HERDR_LOG="$STUBBIN/.herdr-calls"; WT_LOG="$STUBBIN/.wt-calls"
WT_PATH_DIR=$(mktemp -d)
: > "$GH_LOG"; : > "$HERDR_LOG"; : > "$WT_LOG"
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/claude"
cat > "$STUBBIN/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$GH_LOG"
case "\$*" in
  *"/pulls/"*"/files"*) [ -f "$FILES" ] || exit 1; cat "$FILES" ;;
  *) exit 1 ;;
esac
EOF
cat > "$STUBBIN/herdr" <<EOF
#!/bin/sh
{ for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$HERDR_LOG"
case "\$1 \$2" in
  "api snapshot") printf '{"result":{"snapshot":{"panes":[]}}}'; exit 0 ;;
  "agent start") printf '{"result":{"agent":{"pane_id":"%s","name":"%s"}}}\n' "\$5" "\$3"; exit 0 ;;
  "agent prompt") printf '{"result":{"submitted":true}}\n'; exit 0 ;;
esac
exit 1
EOF
cat > "$STUBBIN/wt-stub" <<EOF
#!/bin/sh
{ printf '%s\t' "\$PWD"; for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$WT_LOG"
printf '{"root_pane_id":"w1:p1","dev_pane_id":"w1:p2","path":"%s","workspace_id":"w1","url":"https://task.test","port":3101}\n' "$WT_PATH_DIR"
EOF
chmod +x "$STUBBIN/claude" "$STUBBIN/gh" "$STUBBIN/herdr" "$STUBBIN/wt-stub"
export PATH="$STUBBIN:$PATH"
export PQ_WT="$STUBBIN/wt-stub"

# shellcheck source=/dev/null
source "$HERE/../.local/bin/pq"
sandbox_guard
# shellcheck source=test/lib.sh
source "$HERE/lib.sh"
gum_stub "$STUBBIN" "$PQ_HOME/.gum"
[ "$PLANS_DIR" = "$TEST_PLANS" ] || { echo "pq-hold.sh: PLANS_DIR is not the test's own directory - refusing to run" >&2; exit 1; }

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { if [ "$1" = "$2" ]; then ok; else bad "$3 (got '$1', want '$2')"; fi; }
has() { case "$1" in *"$2"*) ok ;; *) bad "$3 (got '$1')" ;; esac; }
hasnt() { case "$1" in *"$2"*) bad "$3 (got '$1')" ;; *) ok ;; esac; }

cleanup() { sandbox_cleanup; }
trap cleanup EXIT

# Resolved, as pq add resolves the repo it is run in: /var is /private/var here.
REPO=$(cd "$(mktemp -d)" && pwd -P)
git init -q -b master "$REPO"
git -C "$REPO" -c user.email=test@test -c user.name=test commit -q --allow-empty -m init
mkdir -p "$REPO/.git/refs/remotes/origin"
git -C "$REPO" update-ref refs/remotes/origin/master refs/heads/master
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
git init -q -b master "$WT_PATH_DIR"
git -C "$WT_PATH_DIR" -c user.email=test@test -c user.name=test commit -q --allow-empty -m fork-point

unset HERDR_ENV HERDR_SOCKET_PATH HERDR_WORKSPACE_ID
PQ_DONE_KEEP=99

# The forge, as rows: `repo branch num state draft base` lines, which every
# pr_load_all - the tick's, `pq ls`'s, `pq after`'s - hands back as its cache.
ROWS=""
pr_load_all() {
  PR_CACHE="$PQ_HOME/.test.pr"; PR_ANS="$PQ_HOME/.test.ans"
  printf '%s' "$ROWS" > "$PR_CACHE"; : > "$PR_ANS"
}
row() { ROWS="$ROWS$1"$'\t'"$2"$'\t'"$3"$'\t'"$4"$'\t'"$5"$'\tmaster\t\n'; }   # repo branch num state draft
prime() { pr_load_all; }

reset_tasks() {
  rm -rf "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done" "$PQ_HOME/tasks"
  mkdir -p "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done"
  ROWS=""; : > "$WT_LOG"; : > "$HERDR_LOG"; : > "$GH_LOG"; rm -f "$FILES"
}

mk_task() {                             # state prio slug branch [kind [design]] -> task_dir
  local state=$1 prio=$2 slug=$3 branch=$4 kind=${5:-} design=${6:-} dir
  dir="$PQ_HOME/$state/$(printf '%014d' $(( 20260101000000 + 10#$prio )))-$slug"
  mkdir -p "$dir"
  {
    printf -- '---\n'
    printf 'repo:     %s\n' "$REPO"
    printf 'branch:   %s\n' "$branch"
    [ -n "$kind" ] && printf 'kind:     %s\n' "$kind"
    [ -n "$design" ] && printf 'design:   %s\n' "$design"
    printf 'review:   visual\n'
    printf 'model:    sonnet\n'
    printf 'effort:   low\n'
    printf 'intent:   Show the new screens.\n'
    printf 'added:    2026-01-01T00:00:00Z\n'
    printf -- '---\n\nplan body\n'
  } > "$dir/plan.md"
  printf '%s' "$dir"
}

plan() { printf '%b' "$2" > "$TEST_PLANS/$1"; printf '%s' "$TEST_PLANS/$1"; }
verdict_of() { after_state "$1" | cut -f1; }
detail_of() { after_state "$1" | cut -f2; }

echo "== plan_model and plan_effort ==" >&2
P=$(plan m1.md '# M1\n\nModel: opus\nEffort: high\n')
eq "$(plan_model "$P")" "opus" "a valid Model: line"
eq "$(plan_effort "$P")" "high" "a valid Effort: line"
P=$(plan m2.md '# M2\n\nModel: gpt\nModel: Fable\nEffort: turbo\nEffort: XHigh\n')
eq "$(plan_model "$P")" "fable" "a wrong value is skipped for the next valid one, case-insensitive"
eq "$(plan_effort "$P")" "xhigh" "likewise for effort"
P=$(plan m3.md '# M3\n\n```\nModel: opus\nEffort: max\n```\n\nModel of the thing.\n')
eq "$(plan_model "$P")" "" "a line inside a code fence or prose is no model"
eq "$(plan_effort "$P")" "" "nor an effort"
P=$(plan m4.md '# M4\n\n- **Model:** `opus` - for the money\n> **Effort:** medium\n')
eq "$(plan_model "$P")" "opus" "emphasis, a list marker and backticks are allowed"
eq "$(plan_effort "$P")" "medium" "and a quote"
P=$(plan m5.md '# M5\n\nJust do it.\n')
eq "$(plan_model "$P")$(plan_effort "$P")" "" "a plan that names none has none"

echo "== the wizard starts on the plan's choices ==" >&2
run_wizard() {                          # plan
  local plan=$1 model="" effort="" after_vals="" design_vals="" repo=$REPO
  pick_after() { :; }
  add_wizard
}
reset_tasks
P=$(plan w1.md '# W1\n\nModel: opus\nEffort: high\n')
gum_reset; gum_answer "opus"; gum_answer "high"
run_wizard "$P" >/dev/null 2>&1
has "$(gum_calls)" "which model? --selected opus" "the model question starts on the plan's"
has "$(gum_calls)" "what effort? --selected high" "and so does the effort"
P=$(plan w2.md '# W2\n\nNothing suggested.\n')
gum_reset; gum_answer "sonnet"; gum_answer "medium"
run_wizard "$P" >/dev/null 2>&1
has "$(gum_calls)" "which model? --selected $PQ_DEFAULT_MODEL" "with none, the model starts on the default"
has "$(gum_calls)" "what effort? --selected $PQ_DEFAULT_EFFORT" "and the effort too"

echo "== Hold: is written at add ==" >&2
reset_tasks
P=$(plan h1.md '# Hold me\n\nHold: until the runbook is done\n')
out=$(REPO=$REPO add_new "$P" 2>&1)
D=$(queue_ordered new | tail -1)
eq "$(cat "$D/hold")" "until the runbook is done" "the reason is the task's hold file"
has "$out" "hold:   until the runbook is done" "and the add says it waits"
grep -q '^hold' "$D/plan.md" && bad "hold is not a plan.md header" || ok
P=$(plan h2.md '# No hold\n\n```\nHold: nope\n```\n')
REPO=$REPO add_new "$P" >/dev/null 2>&1
D=$(queue_ordered new | tail -1)
[ -e "$D/hold" ] && bad "a fenced Hold: is no hold" || ok

echo "== a held task is not dispatched, and reads held ==" >&2
reset_tasks
P=$(plan h3.md '# Gate\n\nHold: until the deploy lands\n')
REPO=$REPO add_as "$P" tom/gate >/dev/null 2>&1
G=$(find_task gate 2>/dev/null)
eq "$(state_of "$G")" "queue" "named into the queue"
[ -f "$G/hold" ] && ok || bad "with its hold carried through naming"
PQ_SUMMARY=""
tick_body 1 0 >/dev/null 2>&1
eq "$(state_of "$G")" "queue" "a tick leaves it in queue/"
grep -q "tom/gate" "$WT_LOG" && bad "and makes no worktree" || ok
has "$PQ_SUMMARY" "1 waiting" "the summary counts it with the waiting"
out=$(PQ_WIDTH=200 main tick --dry-run 2>&1)
has "$out" "would skip gate - held: until the deploy lands" "a dry run says why"
out=$(PQ_WIDTH=200 main ls 2>&1)
has "$out" "held: until the depl.." "pq ls reads held: with the reason, truncated like a blocker label"
has "$out" "(1 needs you)" "and it needs you, the hold being all that stops it"
eq "$(main ls --json 2>/dev/null | jq -r '.[0].hold')" "until the deploy lands" "--json carries hold"
eq "$(main ls --json 2>/dev/null | jq -r '.[0].blocked')" "true" "and blocked"

echo "== a hold behind an unmet dependency waits quietly ==" >&2
reset_tasks
git -C "$REPO" update-ref refs/remotes/origin/tom/parent refs/heads/master
mk_task running 010 parent tom/parent >/dev/null
B=$(mk_task queue 020 child tom/child)
printf 'parent\t%s\ttom/parent\n' "$REPO" > "$B/after"
printf 'until the runbook is done\n' > "$B/hold"
row "$REPO" tom/parent 50 OPEN "draft"
out=$(PQ_WIDTH=200 main ls 2>&1)
hasnt "$out" "held:" "pq ls shows the dependency, not the hold"
hasnt "$out" "needs you" "and nothing needs you yet"

echo "== the hold reason is kept as written, and none is no hold ==" >&2
P=$(plan r1.md '# R1\n\n**Hold:** until `deploy_v2` lands on prod_eu\n')
eq "$(plan_hold "$P")" "until \`deploy_v2\` lands on prod_eu" "underscores and backticks in the reason survive"
for v in none None n/a N/A no - ; do
  P=$(plan r2.md "# R2\n\nHold: $v\n")
  eq "$(plan_hold "$P")" "" "Hold: $v is no hold"
done

P=$(plan r3.md '# R3\n\n**Hold**: until the deploy lands\n')
eq "$(plan_hold "$P")" "until the deploy lands" "bold on the key alone"
P=$(plan r4.md '# R4\n\n**Hold: until the deploy lands**\n')
eq "$(plan_hold "$P")" "until the deploy lands" "whole-line emphasis loses both halves"
P=$(plan r5.md '# R5\n\nHold: `deploy_v2` is on prod\n')
eq "$(plan_hold "$P")" "\`deploy_v2\` is on prod" "a backtick that belongs to the reason stays"
P=$(plan r6.md '# R6\n\nHold: none - nothing outside pq gates this\n')
eq "$(plan_hold "$P")" "" "none with an explanation is no hold"

echo "== pq release of a task stacked on a ready parent ==" >&2
reset_tasks
git -C "$REPO" update-ref refs/remotes/origin/tom/parent refs/heads/master
mk_task running 010 parent tom/parent >/dev/null
B=$(mk_task queue 020 child tom/child)
printf 'parent\t%s\ttom/parent\n' "$REPO" > "$B/after"
printf 'until the runbook is done\n' > "$B/hold"
row "$REPO" tom/parent 50 OPEN ""
out=$(main release child 2>&1)
hasnt "$out" "still waits" "a ready parent is nothing to wait for"
has "$out" "released child - the next tick starts it" "and the release says so"

echo "== pq release ==" >&2
reset_tasks
G=$(mk_task queue 010 gate tom/gate)
printf 'until the deploy lands\n' > "$G/hold"
out=$(main release gate 2>&1); rc=$?
eq "$rc" "0" "release succeeds"
[ -e "$G/hold" ] && bad "and drops the hold" || ok
has "$out" "released gate" "and says so"
out=$(main release gate 2>&1); rc=$?
[ "$rc" -ne 0 ] && has "$out" "not held" "an unheld task is refused" || bad "an unheld task is refused"
R=$(mk_task running 020 busy tom/busy)
printf 'whatever\n' > "$R/hold"
out=$(main release busy 2>&1); rc=$?
[ "$rc" -ne 0 ] && has "$out" "is running" "a running task is refused" || bad "a running task is refused"
[ -f "$R/hold" ] && ok || bad "and its hold is untouched"
out=$(main release 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok || bad "release with no task is refused"

echo "== the first tick after release dispatches it ==" >&2
reset_tasks
P=$(plan h4.md '# Gate two\n\nHold: until the deploy lands\n')
REPO=$REPO add_as "$P" tom/gate-two >/dev/null 2>&1
PQ_SUMMARY=""
tick_body 1 0 >/dev/null 2>&1
eq "$(state_of "$(find_task gate-two)")" "queue" "held across a tick"
main release gate-two >/dev/null 2>&1
PQ_SUMMARY=""
tick_body 1 0 >/dev/null 2>&1
eq "$(state_of "$(find_task gate-two)")" "running" "dispatched once released"

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

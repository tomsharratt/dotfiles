#!/usr/bin/env bash
# test/pq-submit.sh - `pq submit`: a planning session's manifest queued in order,
# validated up front, and never queued twice.
#
# The tick's naming is stood in for by a name_plan that hands back a branch made
# from the plan's title, as test/lib.sh's add_as does.
#
# SC2034: the variables set here are read by the pq sourced below.
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# shellcheck disable=SC2034,SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"

PQ_HOME=$(mktemp -d)
export PQ_HOME
TEST_PLANS=$(mktemp -d)
export PQ_PLANS_DIR=$TEST_PLANS

STUBBIN=$(mktemp -d)
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/claude"
chmod +x "$STUBBIN/claude"
export PATH="$STUBBIN:$PATH"

# shellcheck source=/dev/null
source "$HERE/../.local/bin/pq"
sandbox_guard
[ "$PLANS_DIR" = "$TEST_PLANS" ] || { echo "pq-submit.sh: PLANS_DIR is not the test's own directory - refusing to run" >&2; exit 1; }

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { if [ "$1" = "$2" ]; then ok; else bad "$3 (got '$1', want '$2')"; fi; }
has() { case "$1" in *"$2"*) ok ;; *) bad "$3 (got '$1')" ;; esac; }
hasnt() { case "$1" in *"$2"*) bad "$3 (got '$1')" ;; *) ok ;; esac; }
trap sandbox_cleanup EXIT

mkrepo() {                              # dir
  git init -q -b master "$1"
  git -C "$1" -c user.email=test@test -c user.name=test commit -q --allow-empty -m init
  mkdir -p "$1/.git/refs/remotes/origin"
  git -C "$1" update-ref refs/remotes/origin/master refs/heads/master
  git -C "$1" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
}
REPO=$(cd "$(mktemp -d)" && pwd -P); mkrepo "$REPO"
REPO2=$(cd "$(mktemp -d)" && pwd -P); mkrepo "$REPO2"

# A plan with every line submit needs; $2 appends more lines.
mkplan() {                              # name [extra lines]
  printf '# Plan %s\n\nReview: skim\nBudget: 50 app lines\nModel: sonnet\nEffort: medium\n%b' "$1" "${2:-}" > "$TEST_PLANS/$1.md"
  printf '%s' "$TEST_PLANS/$1.md"
}
# A manifest of the given plan paths, written to $TEST_PLANS/<name>.series.json.
mkmanifest() {                          # name [--after P] [--notes P] plans...
  local name=$1 after="" notes="" q
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --after) after=$2; shift 2 ;;
      --notes) notes=$2; shift 2 ;;
      *) break ;;
    esac
  done
  q=$(printf '%s\n' "$@" | jq -R . | jq -s .)
  jq -n --argjson q "$q" --arg a "$after" --arg n "$notes" \
    '{title: "t", queue: $q} + (if $a != "" then {after: $a} else {} end) + (if $n != "" then {notes: [$n]} else {} end)' \
    > "$TEST_PLANS/$name.series.json"
  printf '%s' "$TEST_PLANS/$name.series.json"
}
submit() { ( cd "${SUBMIT_IN:-$REPO}" && cmd_submit "$@" ) 2>&1; }
reset() { rm -rf "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done" "$PQ_HOME/archive" "$PQ_HOME/series" "$PQ_HOME/tasks"; mkdir -p "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done"; }
new_count() { find "$PQ_HOME/new" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; }
task_of() { local d; for d in "$PQ_HOME"/*/*/; do [ "$(hdr "${d}plan.md" source 2>/dev/null)" = "$1" ] && { printf '%s' "${d%/}"; return 0; }; done; return 1; }
# Name every task in new/, oldest first, as ticks would; the branch is the slug.
name_all() {
  local d
  # In a subshell, so the stand-in namer never outlives the call. The task
  # moves on disk, which is all the test reads.
  # shellcheck disable=SC2329  # called by name_task
  ( name_plan() { printf 'tom/%s-%s\t\t\n' "$(slug_of "$(basename "$(dirname "$1")")" | head -c 20)" "$RANDOM"; }
    for d in $(queue_ordered new); do name_task "$d" 0 </dev/null >/dev/null 2>&1; done )
}

echo "== three in one repo ==" >&2
reset
A=$(mkplan a); C=$(mkplan c)
B="$TEST_PLANS/b.md"; printf '# b\nReview: deep\nModel: opus\nEffort: high\n' > "$B"
M=$(mkmanifest m1 "$A" "$B" "$C")
out=$(submit "$M"); rc=$?
eq "$rc" 0 "a good manifest submits"
eq "$(new_count)" 3 "three tasks in new/"
has "$out" "the next tick names and dispatches them" "says what happens next"
has "$out" "$PQ_HOME/new" "names the queue directory"
da=$(task_of "$A"); db=$(task_of "$B"); dc=$(task_of "$C")
eq "$(hdr "$da/plan.md" review)/$(hdr "$db/plan.md" review)" "skim/deep" "review from the Review: line"
eq "$(hdr "$db/plan.md" model)/$(hdr "$db/plan.md" effort)" "opus/high" "model and effort from their lines"
eq "$(hdr "$da/plan.md" budget)" 50 "budget"
eq "$(cat "$db/after.new")" "$(stamp_of "$da")" "the second builds on the first"
eq "$(cat "$dc/after.new")" "$(stamp_of "$db")" "the third builds on the second"
[ ! -f "$da/after.new" ] && [ ! -f "$da/after" ] && ok || bad "the first builds on nothing"
eq "$(wc -l < "$PQ_HOME/series/$(series_id "$M")/queued" | tr -d ' ')" 3 "the ledger has three lines"
name_all
db2=$(task_of "$B"); dc2=$(task_of "$C")
eq "$(cut -f2,3 "$dc2/after")" "$(printf '%s\t%s' "$REPO" "$(hdr "$db2/plan.md" branch)")" "named: the third waits on the second's branch"
eq "$(submit "$M")" "nothing new to queue" "the same manifest again queues nothing"
eq "$(main ls --json 2>/dev/null | jq -r --arg s "$B" '.[] | select(.source == $s) | .task')" "$(slug_of "$db2")" "pq ls --json shows each task's source plan"

echo "== across repos and a design ==" >&2
reset
X=$(mkplan x); Y=$(mkplan y "\nRepo: $REPO2\n"); D=$(mkplan d '\nKind: design\n'); Z=$(mkplan z)
M=$(mkmanifest m2 "$X" "$Y" "$D" "$Z")
out=$(submit "$M"); rc=$?
eq "$rc" 0 "a cross-repo series submits"
has "$out" "$(basename "$REPO2")" "the other repo's entry says what it waits for"
name_all
dy=$(task_of "$Y"); dz=$(task_of "$Z"); dd=$(task_of "$D")
eq "$(hdr "$dy/plan.md" repo)" "$REPO2" "Repo: line sets the repo"
eq "$(cut -f2 "$dy/after")" "$REPO" "the cross-repo entry waits on its predecessor in its repo"
eq "$(hdr "$dd/plan.md" kind)" design "a design entry"
eq "$(cut -f4 "$dz/after")" design "what follows a design waits for its merge"

echo "== after an existing task ==" >&2
reset
P0=$(mkplan base); M0=$(mkmanifest m0 "$P0"); submit "$M0" >/dev/null; name_all
S1=$(mkplan s1); M=$(mkmanifest m3 --after "$P0" "$S1")
out=$(submit "$M"); rc=$?
eq "$rc" 0 "after an existing task"
d0=$(task_of "$P0"); d1=$(task_of "$S1")
eq "$(cut -f1 "$d1/after" | head -1)" "$(slug_of "$d0")" "the first entry builds on it"
S2=$(mkplan s2); M=$(mkmanifest m4 --after "$P0" "$S2")
out=$(submit "$M"); rc=$?
eq "$rc" 1 "one already built on is refused"
has "$out" "already has a task built on it" "says why"
eq "$(task_of "$S2" || true)" "" "nothing queued"

echo "== appending, and rm ==" >&2
reset
A=$(mkplan ap-a); B=$(mkplan ap-b); C=$(mkplan ap-c); D=$(mkplan ap-d)
M=$(mkmanifest m5 "$A" "$B"); submit "$M" >/dev/null
M=$(mkmanifest m5 "$A" "$B" "$C" "$D")
out=$(submit "$M"); rc=$?
eq "$rc" 0 "an appended manifest submits"
eq "$(new_count)" 4 "only the two new are queued"
eq "$(cat "$(task_of "$C")/after.new")" "$(stamp_of "$(task_of "$B")")" "the first appended builds on the last earlier"
eq "$(cat "$(task_of "$D")/after.new")" "$(stamp_of "$(task_of "$C")")" "and the next on it"
# rm the last, append another: not queued again, builds on the newest that exists.
rm -rf "$(task_of "$D")"
E=$(mkplan ap-e)
M=$(mkmanifest m5 "$A" "$B" "$C" "$D" "$E"); submit "$M" >/dev/null
eq "$(task_of "$D" || true)" "" "a removed entry is not queued again"
eq "$(cat "$(task_of "$E")/after.new")" "$(stamp_of "$(task_of "$C")")" "the next builds on the newest that still exists"

echo "== after settles, the first plan file is pruned ==" >&2
reset
P0=$(mkplan base2); M0=$(mkmanifest m6a "$P0"); submit "$M0" >/dev/null; name_all
F1=$(mkplan f1); F2=$(mkplan f2)
M=$(mkmanifest m6 --after "$P0" "$F1"); submit "$M" >/dev/null
mv "$(task_of "$P0")" "$PQ_HOME/archive/" 2>/dev/null || { mkdir -p "$PQ_HOME/archive"; mv "$(task_of "$P0")" "$PQ_HOME/archive/"; }
rm -f "$F1"
M=$(mkmanifest m6 --after "$P0" "$F1" "$F2")
out=$(submit "$M"); rc=$?
eq "$rc" 0 "no error about the settled after or the pruned file"
eq "$(cat "$(task_of "$F2")/after.new")" "$(stamp_of "$(task_of "$F1")")" "the new entry builds on the first"
hasnt "$out" "after:" "nothing said about after"

echo "== adopting a task made by pq add ==" >&2
reset
A=$(mkplan ad-a); B=$(mkplan ad-b)
task_stage "$B" "$REPO" sonnet medium "" "" >/dev/null
M=$(mkmanifest m7 "$A" "$B")
out=$(submit "$M"); rc=$?
eq "$rc" 0 "an adopted entry submits"
eq "$(new_count)" 2 "one task per plan, not three"
has "$out" "adopted" "says so"
eq "$(grep -c "$B" "$PQ_HOME/series/$(series_id "$M")/queued")" 1 "adopted into the ledger"

echo "== validation ==" >&2
reset
G=$(mkplan good)
NOREV="$TEST_PLANS/norev.md"; printf '# x\nModel: sonnet\nEffort: low\n' > "$NOREV"
NOMOD="$TEST_PLANS/nomod.md"; printf '# x\nReview: skim\nModel: gpt\nEffort: low\n' > "$NOMOD"
NOEFF="$TEST_PLANS/noeff.md"; printf '# x\nReview: skim\nModel: opus\nEffort: turbo\n' > "$NOEFF"
BADREPO=$(mkplan badrepo "\nRepo: $TEST_PLANS\n")
DES=$(mkplan des '\nBuilt from the design at https://claude.ai/artifact/abc123\n')
out=$(submit "$(mkmanifest v1 "$G" "$NOREV")"); rc=$?
eq "$rc" 1 "a missing Review: fails"; has "$out" "$NOREV" "names the file"; has "$out" "Review:" "and the line"
out=$(submit "$(mkmanifest v2 "$G" "$NOMOD")"); has "$out" "Model:" "a bad Model: fails"
out=$(submit "$(mkmanifest v3 "$G" "$NOEFF")"); has "$out" "Effort:" "a bad Effort: fails"
out=$(submit "$(mkmanifest v4 "$G" "$BADREPO")"); has "$out" "main checkout" "a Repo: that is no checkout fails"
out=$(submit "$(mkmanifest v5 "$G" "$DES")"); has "$out" "design file" "a design plan with no file fails"
out=$(submit "$(mkmanifest v6 "$G" "$TEST_PLANS/missing.md")"); has "$out" "no such file" "a missing file fails"
out=$(submit "$(mkmanifest v7 "$G" "$G")"); has "$out" "twice" "a plan twice fails"
out=$(submit "$(mkmanifest v8 --notes "$TEST_PLANS/nonotes.md" "$G")"); has "$out" "notes file" "a missing notes file fails"
out=$(submit "$(mkmanifest v9 --after "$TEST_PLANS/none.md" "$G")"); has "$out" "after:" "an unknown after fails"
printf 'not json' > "$TEST_PLANS/bad.series.json"
out=$(submit "$TEST_PLANS/bad.series.json"); rc=$?; eq "$rc" 1 "bad JSON fails"; has "$out" "not valid JSON" "says so"
printf '{"queue": ["relative.md"]}' > "$TEST_PLANS/rel.series.json"
out=$(submit "$TEST_PLANS/rel.series.json"); has "$out" "not an absolute path" "a relative path fails"
out=$(SUBMIT_IN=$TEST_PLANS submit "$(mkmanifest v10 "$G")"); has "$out" "not run inside a git repository" "no repo anywhere fails"
out=$(submit "$(mkmanifest v11 "$G" "$NOREV" "$NOMOD" "$NOEFF")"); rc=$?
eq "$rc" 1 "several errors fail"
eq "$(printf '%s\n' "$out" | grep -c 'Review:\|Model:\|Effort:')" 3 "every error is printed together"
eq "$(new_count)" 0 "no validation failure queued anything"

echo "== hold ==" >&2
reset
H1=$(mkplan h1); H2=$(mkplan h2 '\nHold: wait for the deploy\n'); H3=$(mkplan h3)
out=$(submit "$(mkmanifest m8 "$H1" "$H2" "$H3")")
has "$out" "held: wait for the deploy" "the output says held"
eq "$(cat "$(task_of "$H2")/hold")" "wait for the deploy" "a Hold: entry lands held"
eq "$(cat "$(task_of "$H3")/after.new")" "$(stamp_of "$(task_of "$H2")")" "what follows waits behind it"

echo "== the picker ==" >&2
reset
N=$(mkplan runbook); Q1=$(mkplan q1); Q2=$(mkplan q2); OTHER=$(mkplan other)
submit "$(mkmanifest m9 --notes "$N" "$Q1" "$NOREV")" >/dev/null
rows=$(printf '1\t%s\n2\t%s\n3\t%s\n4\t%s\n5\t%s\n' "$N" "$Q1" "$Q2" "$OTHER" "$NOREV" | unadded_plans | cut -f2)
hasnt "$rows" "$N" "a notes path is hidden"
hasnt "$rows" "$Q1" "a queue path is hidden"
hasnt "$rows" "$NOREV" "an entry that failed validation is hidden"
has "$rows" "$OTHER" "an unrelated plan stays"
has "$rows" "$Q2" "a plan in no manifest stays"
eq "$(added_plans | grep -c "$N")" 0 "added_plans stays on real tasks"

echo "== review findings ==" >&2
# A settled last ledger task: the appended entry starts from the default branch.
reset
A=$(mkplan r-a); B=$(mkplan r-b); C=$(mkplan r-c)
M=$(mkmanifest r1 "$A" "$B"); submit "$M" >/dev/null
mkdir -p "$PQ_HOME/archive"; mv "$(task_of "$B")" "$PQ_HOME/archive/"
M=$(mkmanifest r1 "$A" "$B" "$C"); out=$(submit "$M"); rc=$?
eq "$rc" 0 "appending after a settled task submits"
[ ! -f "$(task_of "$C")/after.new" ] && [ ! -f "$(task_of "$C")/after" ] && ok || bad "an entry after a settled task builds on nothing"
# A fork is refused: something already builds on the last ledger task.
reset
A=$(mkplan f-a); B=$(mkplan f-b); C=$(mkplan f-c); T=$(mkplan f-t)
M=$(mkmanifest r2 "$A" "$B"); submit "$M" >/dev/null
task_stage "$T" "$REPO" sonnet medium "" "$(stamp_of "$(task_of "$B")")" >/dev/null
M=$(mkmanifest r2 "$A" "$B" "$C"); out=$(submit "$M"); rc=$?
eq "$rc" 1 "a fork is refused"; has "$out" "already has a task built on it" "says why"
eq "$(task_of "$C" || true)" "" "nothing queued"
# An adopted entry joins the line, and its pruned plan file does not matter.
reset
A=$(mkplan j-a); B=$(mkplan j-b)
task_stage "$B" "$REPO" sonnet medium "" "" >/dev/null; rm -f "$B"
M=$(mkmanifest r3 "$A" "$B"); out=$(submit "$M"); rc=$?
eq "$rc" 0 "an adopted entry with a pruned file submits"
has "$out" "now builds on its predecessor" "says it chained it"
eq "$(cat "$(task_of "$B")/after.new")" "$(stamp_of "$(task_of "$A")")" "the adopted task builds on the entry before it"
# A new entry in the middle is refused.
reset
A=$(mkplan o-a); B=$(mkplan o-b); X=$(mkplan o-x)
M=$(mkmanifest r4 "$A" "$B"); submit "$M" >/dev/null
M=$(mkmanifest r4 "$A" "$X" "$B"); out=$(submit "$M"); rc=$?
eq "$rc" 1 "a new entry before a queued one is refused"; has "$out" "new entries go at the end" "says why"
# A failing notes path fails every time.
reset
G=$(mkplan n-g)
M=$(mkmanifest r5 --notes "$TEST_PLANS/n-missing.md" "$G")
submit "$M" >/dev/null; out=$(submit "$M"); rc=$?
eq "$rc" 1 "the same bad notes path fails the second time too"
# Repo: with a trailing slash is the same checkout.
reset
G=$(mkplan s-g "\nRepo: $REPO2/\n")
out=$(submit "$(mkmanifest r6 "$G")"); rc=$?
eq "$rc" 0 "a Repo: with a trailing slash submits"
eq "$(hdr "$(task_of "$G")/plan.md" repo)" "$REPO2" "and is queued against the normalised path"

# Round two of review findings.
reset
A=$(mkplan q-a); B=$(mkplan q-b)
M=$(mkmanifest t1 "$A"); submit "$M" >/dev/null; name_all
task_stage "$B" "$REPO" sonnet medium "" "" >/dev/null; name_all
mv "$(task_of "$A")" "$PQ_HOME/queue/" 2>/dev/null; mv "$(task_of "$B")" "$PQ_HOME/queue/" 2>/dev/null
M=$(mkmanifest t1 "$A" "$B"); out=$(submit "$M"); rc=$?
eq "$rc" 0 "an adopted task in queue/ submits"
[ -s "$(task_of "$B")/after" ] && ok || bad "an adopted task in queue/ gets its after line"
# An adopted task that already builds on the last entry is not a fork.
reset
A=$(mkplan u-a); B=$(mkplan u-b)
M=$(mkmanifest t2 "$A"); submit "$M" >/dev/null
task_stage "$B" "$REPO" sonnet medium "" "$(stamp_of "$(task_of "$A")")" >/dev/null
M=$(mkmanifest t2 "$A" "$B"); out=$(submit "$M"); rc=$?
eq "$rc" 0 "appending a task that already builds on the last entry is no fork"
# Adopting must not make a loop.
reset
X=$(mkplan v-x); Y=$(mkplan v-y)
task_stage "$Y" "$REPO" sonnet medium "" "" >/dev/null
task_stage "$X" "$REPO" sonnet medium "" "$(stamp_of "$(task_of "$Y")")" >/dev/null
M=$(mkmanifest t3 "$X" "$Y"); out=$(submit "$M")
has "$out" "not chained: its predecessor already waits on it" "a loop is refused with a message"
[ ! -f "$(task_of "$Y")/after.new" ] && ok || bad "no loop was written"
# A relative Repo: is an error.
reset
G=$(mkplan w-g "\nRepo: ../x\n")
out=$(submit "$(mkmanifest t4 "$G")"); rc=$?
eq "$rc" 1 "a relative Repo: fails"
# A series recorded before manifest.last still hides its paths.
reset
N=$(mkplan w-n); G=$(mkplan w-q)
M=$(mkmanifest t5 --notes "$N" "$G"); submit "$M" >/dev/null
mv "$PQ_HOME/series/$(series_id "$M")/manifest.last" "$PQ_HOME/series/$(series_id "$M")/manifest.json"
rows=$(printf '1\t%s\n' "$N" | unadded_plans)
eq "$rows" "" "an old record's notes stay hidden"

echo "== the tick lock ==" >&2
reset
L=$(mkplan lock1)
M=$(mkmanifest m10 "$L")
LOCK_WAIT=5
( take_lock; sleep 2; release_lock ) &
sleep 0.5
out=$(submit "$M"); rc=$?
wait
eq "$rc" 0 "submit waited for the lock and went on"
has "$out" "waiting for the tick in progress" "and said so"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

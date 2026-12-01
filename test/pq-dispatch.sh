#!/usr/bin/env bash
# test/pq-dispatch.sh - what dispatch does to a task: the dev server is no
# longer dropped, the contract is written once, and the agent is started and
# prompted through herdr's agent API rather than typed into the pane.
#
# Merges test/pq-merged.sh's JSON-returning `wt` stub with test/pq-pane.sh's
# recording `herdr` stub, plus `agent start` / `agent prompt` arms that answer
# the way herdr 0.9.3 really does: JSON on stdout and exit 0 on success, and an
# {"error":{"code":...}} body on STDERR with exit 1 on failure.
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
WT_LOG="$STUBBIN/.wt-calls"
WT_PATH_DIR=$(mktemp -d)
printf '{"result":{"snapshot":{"panes":[]}}}' > "$PANES_JSON"
: > "$HERDR_LOG"; : > "$WT_LOG"
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/claude"
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/gh"
# Every call is logged as one line of tab-separated argv. `agent start` fails
# with the code in .start-fail (once, when .start-fail-once), `agent prompt`
# with the code in .prompt-fail.
cat > "$STUBBIN/herdr" <<EOF
#!/bin/sh
{ for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$HERDR_LOG"
case "\$1 \$2" in
  "api snapshot") cat "$PANES_JSON"; exit 0 ;;
  "agent start")
    if [ -f "$STUBBIN/.start-fail-once" ]; then
      code=\$(cat "$STUBBIN/.start-fail-once"); rm -f "$STUBBIN/.start-fail-once"
      printf '{"error":{"code":"%s","message":"stub"},"id":"cli:agent:start"}\n' "\$code" >&2; exit 1
    fi
    if [ -f "$STUBBIN/.start-fail" ]; then
      printf '{"error":{"code":"%s","message":"stub"},"id":"cli:agent:start"}\n' "\$(cat "$STUBBIN/.start-fail")" >&2; exit 1
    fi
    printf '{"id":"cli:agent:start","result":{"agent":{"pane_id":"%s","name":"%s"}}}\n' "\$5" "\$3"; exit 0 ;;
  "agent prompt")
    if [ -f "$STUBBIN/.prompt-fail" ]; then
      printf '{"error":{"code":"%s","message":"stub"},"id":"cli:agent:prompt"}\n' "\$(cat "$STUBBIN/.prompt-fail")" >&2; exit 1
    fi
    printf '{"id":"cli:agent:prompt","result":{"submitted":true}}\n'; exit 0 ;;
esac
exit 1
EOF
# With .noroom it answers the way wt does once every redis index is held: the
# reason on stderr, nothing on stdout, exit 75 - after, with .gcline, one line
# of gc reclaiming an orphan on the way, once. Otherwise it says it is ready on
# stderr, as wt does, so a test can see whether that output reached the user.
cat > "$STUBBIN/wt-stub" <<EOF
#!/bin/sh
{ printf '%s\t' "\$PWD"; for a in "\$@"; do printf '%s\t' "\$a"; done; printf '\n'; } >> "$WT_LOG"
if [ -f "$STUBBIN/.noroom" ]; then
  [ -f "$STUBBIN/.gcline" ] && { rm -f "$STUBBIN/.gcline"; printf 'wt: dropped database gone_task\n' >&2; }
  printf 'wt: no free redis db (1-14) available - every one is held by a worktree; wt ls shows which, wt gc --settled reclaims the merged ones\n' >&2
  exit 75
fi
printf 'wt: ready: stub\n' >&2
dev=w1:p2; [ -f "$STUBBIN/.nodev" ] && dev=""
printf '{"root_pane_id":"w1:p1","dev_pane_id":"%s","path":"%s","workspace_id":"w1","url":"https://task.test","port":3101}\n' "\$dev" "$WT_PATH_DIR"
exit 0
EOF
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
eq() { [ "$1" = "$2" ] && ok || bad "$3 (got '$1', want '$2')"; }
# The first path a glob matched, or nothing: `ls -d glob | head -1` without parsing ls.
first_of() { [ ! -e "${1:-}" ] || printf '%s' "$1"; }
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
# The worktree `wt new` hands back is a real repo, so the commit a stacked task
# forked from can be read off its HEAD.
git init -q -b master "$WT_PATH_DIR"
git -C "$WT_PATH_DIR" -c user.email=test@test -c user.name=test commit -q --allow-empty -m fork-point

unset HERDR_ENV HERDR_SOCKET_PATH HERDR_WORKSPACE_ID
PQ_DONE_KEEP=99

reset_tasks() {
  rm -rf "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done"
  mkdir -p "$PQ_HOME/new" "$PQ_HOME/queue" "$PQ_HOME/running" "$PQ_HOME/done"
}
reset_tasks
reset_logs() { : > "$HERDR_LOG"; : > "$WT_LOG"; rm -f "$STUBBIN/.start-fail" "$STUBBIN/.start-fail-once" "$STUBBIN/.prompt-fail" "$STUBBIN/.noroom" "$STUBBIN/.gcline"; }

mk_task() {                             # state prio slug branch [design [artifact]] -> task_dir
  local state=$1 prio=$2 slug=$3 branch=$4 design=${5:-} artifact=${6:-}
  local dir
  dir="$PQ_HOME/$state/$(printf '%014d' $(( 20260101000000 + 10#$prio )))-$slug"
  mkdir -p "$dir"
  {
    printf -- '---\n'
    printf 'repo:     %s\n' "$REPO"
    printf 'branch:   %s\n' "$branch"
    [ -n "$design" ] && printf 'design:   %s\n' "$design"
    [ -n "$artifact" ] && printf 'artifact: %s\n' "$artifact"
    printf 'model:    sonnet\n'
    printf 'effort:   xhigh\n'
    printf 'intent:   Make the thing better.\n'
    printf 'added:    2026-01-01T00:00:00Z\n'
    printf -- '---\n\nplan body\n'
  } > "$dir/plan.md"
  printf '%s' "$dir"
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
herdr_calls() { cut -f1,2 "$HERDR_LOG" | tr '\t' ' ' | grep -v '^api snapshot' | tr '\n' ';'; }
start_line() { grep "^agent	start	" "$HERDR_LOG" | head -1 | tr '\t' ' ' | sed 's/ *$//'; }
prompt_text() { grep "^agent	prompt	" "$HERDR_LOG" | head -1 | cut -f4; }

echo "== a fresh dispatch: wt new keeps the dev server, and every fact is recorded ==" >&2
reset_tasks; reset_logs; set_panes ""
D=$(mk_task running 001 first tom/first)
dispatch_task "$D" >/dev/null 2>&1; rc=$?
eq "$rc" "0" "dispatch should succeed"
grep -q "	new	" "$WT_LOG" && ok || bad "wt new should have been called"
grep -q -- "--no-dev" "$WT_LOG" && bad "wt new must no longer be told --no-dev - the implementer needs a running app" || ok
grep -q -- "--no-agent" "$WT_LOG" && ok || bad "pq starts its own agent, so wt must not"
grep -q -- "--base" "$WT_LOG" && bad "wt new forks from the default branch, so it is never passed --base" || ok
eq "$(st "$D" PQ_PANE)" "w1:p1" "the root pane is recorded"
eq "$(st "$D" PQ_DEV_PANE)" "w1:p2" "the dev pane is recorded too"
eq "$(st "$D" PQ_URL)" "https://task.test" "and the url"
[ -n "$(st "$D" PQ_STARTED)" ] && ok || bad "a successful start is recorded"
[ -n "$(st "$D" PQ_LAUNCHED)" ] && ok || bad "a delivered prompt is recorded"
[ -n "$(st "$D" PQ_SENT_AT)" ] && ok || bad "and stamped, for check_sent to see it taken"

echo "== the agent is started and prompted through herdr's agent API ==" >&2
eq "$(herdr_calls)" "agent start;agent prompt;" "exactly one start, then one prompt, and nothing typed into the pane"
grep -q "^pane	send-text" "$HERDR_LOG" && bad "nothing may be typed into the pane any more" || ok
H="$PQ_HOME/tasks/$(basename "$D")"
SID=$(st "$D" PQ_SESSION)
[ -n "$SID" ] && ok || bad "the session id chosen at dispatch is recorded, for a later resume"
eq "$(start_line)" "agent start first --kind claude --pane w1:p1 --timeout 60000 -- --session-id $SID --model sonnet --effort xhigh --settings $H/settings.json" \
  "the start names the agent after the slug and passes the session, model, effort and the settings, through the stable path, after --"
[ -f "$D/settings.json" ] && ok || bad "settings.json should be written at dispatch"
eq "$(jq -r '.hooks | keys | join(",")' "$D/settings.json")" "PermissionRequest,PostToolUse,Stop,StopFailure,UserPromptSubmit" "with a hook for each lifecycle event"
has "$(cat "$D/settings.json")" "$H/agent.json" "each writing the agent's record through the stable path"
eq "$(jq -r '.statusLine.type' "$D/settings.json")" command "and a status line"
has "$(jq -r '.statusLine.command' "$D/settings.json")" "$H/cost" "recording the implementer's cost through the stable path too"
[ -d "$D/cost" ] && ok || bad "the ledger exists from dispatch"
eq "$(readlink "$H")" "$D" "the stable tasks/ link points at the task"
P=$(prompt_text)
has "$P" "Read $H/plan.md and carry it out." "the prompt points at the plan through the STABLE path - the real one moves"
has "$P" "$H/contract.md is how to deliver it" "and at the contract, the same way"
hasnt "$P" "$D/" "never the state directory, which is gone the moment reconcile moves the task"
has "$P" "Never wait for input - there is nobody watching." "and says nobody is watching"
hasnt "$P" "'" "quote-free by convention"
hasnt "$P" "--base" "no base clause: every task aims at its repo's default branch"
eq "$(grep -c "^agent	prompt	" "$HERDR_LOG")" "1" "one prompt"
eq "$(awk -F'\t' '$1 == "agent" && $2 == "prompt" { print $3 }' "$HERDR_LOG")" "w1:p1" "aimed at the task's pane"

echo "== settings.json is written once ==" >&2
echo sentinel > "$D/settings.json"
reset_logs; st_set "$D" PQ_STARTED ""; st_set "$D" PQ_LAUNCHED ""
set_panes "$(printf 'w1:p1\t\t')"
dispatch_task "$D" >/dev/null 2>&1
eq "$(cat "$D/settings.json")" "sentinel" "a re-entered dispatch never rewrites a running agent's settings"

echo "== the contract, written once, with what the header says ==" >&2
C="$D/contract.md"
[ -f "$C" ] && ok || bad "contract.md should be written at dispatch"
has "$(cat "$C")" "## Working" "it has the working rules"
has "$(cat "$C")" "## Verifying, before the pull request" "the verification rules"
has "$(cat "$C")" "## The pull request" "and the pull request rules"
has "$(cat "$C")" "pq evidence first" "it names the evidence command for this slug"
has "$(cat "$C")" "https://task.test" "it names the worktree's own url"
has "$(cat "$C")" "run \`wt restart\` to restart it in that tab" "and how to restart its server"
hasnt "$(cat "$C")" "\`wt dev " "never by running wt dev in its own shell"
has "$(cat "$C")" "\`wt open\`, run from this worktree" "wt open is run bare, from the worktree"
hasnt "$(cat "$C")" "\`wt open /" "and never handed a path, which it would read as a subdomain"
has "$(cat "$C")" "gh pr create --draft" "the pull request opens as a draft"
has "$(cat "$C")" "STUCK:" "and a stuck agent knows how to say so"
has "$(cat "$C")" "$H/evidence/" "screenshots go into the task's evidence/, through the stable path"
hasnt "$(cat "$C")" "$D/" "the contract never names the state directory either"
[ -d "$H/" ] && ok || bad "the stable path resolves to a real directory"
has "$(cat "$C")" "Make the thing better." "the intent line is carried in"
hasnt "$(cat "$C")" "## Design fidelity" "no design section without a design"
# The evidence goes side by side: stacked, a before and its after are a scroll
# apart, and most drafts stacked them until the contract said otherwise.
has "$(cat "$C")" "never stacked one under another" "the screenshots go in tables"
has "$(cat "$C")" "| Before | After |" "a before beside its after"
has "$(cat "$C")" "| 1440 | 390 |" "and a new screen's widths beside each other"
has "$(cat "$C")" "blank line before and after every table" "so a caption is never read as a row"
hasnt "$(cat "$C")" "| Design | Implemented |" "no design/impl table without a design"
hasnt "$(cat "$C")" "forked from" "no base clause"
hasnt "$(cat "$C")" "## Building on" "and no stack section for a task that builds on nothing"
# The git rules every task gets, since any ready pull request can become the
# bottom of a stack, and GitHub then rewrites branches on origin by itself.
has "$(cat "$C")" "While the pull request is a draft, rewrite its history as you need to." "a draft's history is the agent's"
has "$(cat "$C")" "rewrite it only to rebase onto its base, when pq asks you to or when it conflicts - never to restructure it" "a ready one is only rebased"
has "$(cat "$C")" "\`git push --force-with-lease --force-if-includes\`, never \`--force\`" "pushed so a rewrite it never saw is refused"
has "$(cat "$C")" "after a \`git fetch\` a plain lease overwrites that without a word" "and why"
has "$(cat "$C")" "run \`git pull --rebase --autostash origin tom/first\`, then push again" "a rejected push is synced, naming the branch"
has "$(cat "$C")" "Never merge another branch into this one" "a moved base is rebased, never merged in"
hasnt "$(cat "$C")" "only while the pull request is still a draft" "the old draft-only rule is gone"
has "$(cat "$C")" "(\`gh pr create --draft\`)" "the pull request is aimed at the default branch"
grep -q -- '—' "$C" && bad "no em dashes" || ok
# The width is set with emulate: resize quietly clamps it to what the window
# allows, and two sessions lost time to a 390px screenshot that was not.
has "$(cat "$C")" 'chrome-devtools-axi emulate --viewport "390x844x1"' "the narrow width is set with emulate"
has "$(cat "$C")" 'emulate --viewport "1440x900x1"' "and so is the wide one"
hasnt "$(cat "$C")" "chrome-devtools-axi resize" "never resize"
# pq's review is the one the pull request gets: supercast's CLAUDE.md asks for a
# /code-review before every pull request, and #6831 was reviewed three times.
has "$(cat "$C")" "do not run \`/code-review\` yourself" "the implementer runs no review of its own"
has "$(cat "$C")" "stands in for the one the repository's conventions ask for" "and is told why its conventions do not apply here"
has "$(cat "$C")" "Open exactly one pull request for this task" "one task, one pull request"
has "$(cat "$C")" "only the pull request on \`tom/first\`" "since only the one on its branch is reviewed"
has "$(cat "$C")" "in a collapsed \`<details><summary>pq</summary>\` block" "a pq defect is reported in the pull request, collapsed at the end"
has "$(cat "$C")" "never in your memory" "and not saved to memory, where it outlives the fix"
# The description's shape: short, with the screenshots as its main content.
has "$(cat "$C")" "Its description has exactly this shape, which takes the place of any pull request template" "one fixed shape"
has "$(cat "$C")" "\`## Needs you\`: at most three bullets" "Needs you, at most three bullets"
has "$(cat "$C")" "or the single word \`Nothing\`" "or Nothing"
has "$(cat "$C")" "\`## Screens\`: every screenshot" "Screens"
has "$(cat "$C")" "\`<details><summary>Review guide</summary>\`" "the review guide collapsed"
has "$(cat "$C")" "to about 150 words" "the prose cap"
has "$(cat "$C")" "no summary, no test plan, no list of files" "and nothing else"
hasnt "$(cat "$C")" "## Visual evidence" "the old evidence heading is gone"
hasnt "$(cat "$C")" "following the repository's pull request conventions" "and the repository's format no longer adds to it"
has "$(cat "$C")" "a line ending in \`<!-- pq:tier -->\`" "the tier line is pq's"
# Resolving fixed threads is what makes declined findings countable.
has "$(cat "$C")" "## Answering the review" "how to answer the review"
has "$(cat "$C")" "resolveReviewThread" "with the mutation that resolves a thread"
has "$(cat "$C")" "never resolve one you did not fix" "and never a declined one"
has "$(cat "$C")" "-F owner='{owner}'" "the commands keep their quotes in the file"
eq "$(tail -1 "$C")" "Never wait for input - there is nobody watching." "the contract still ends on never waiting"
# The dev server is stopped once the pull request is ready.
has "$(cat "$C")" "Once your pull request is marked ready, pq stops this worktree's dev server" "the stopped server is announced"
has "$(cat "$C")" "run \`wt restart\`, which starts it in the \`dev\` tab" "with how to get it back"
printf 'MARKER-KEEP\n' >> "$C"
st_set "$D" PQ_LAUNCHED ""
set_panes "$(printf 'w1:p1\tclaude\tidle')"
dispatch_task "$D" >/dev/null 2>&1
grep -q MARKER-KEEP "$C" && ok || bad "a re-entered dispatch must never rewrite a running agent's contract"

echo "== the contract carries the design section when the header does ==" >&2
reset_tasks; reset_logs; set_panes ""
DB=$(mk_task running 002 designed tom/designed "Onboarding Refresh.dc.html, shot.png")
dispatch_task "$DB" >/dev/null 2>&1
C="$DB/contract.md"
has "$(cat "$C")" "## Design fidelity" "a design task gets the design section"
has "$(cat "$C")" "Onboarding Refresh.dc.html, shot.png" "naming its files"
has "$(cat "$C")" "$PQ_HOME/tasks/$(basename "$DB")/design/" "and where they are, through the stable path"
has "$(cat "$C")" "NN-<screen>-design.png" "and how to name the comparison pairs"
hasnt "$(cat "$C")" "## Design fidelity\` table" "no fidelity table: the pairs show it"
has "$(cat "$C")" "write no fidelity table beside them" "and the implementer is told not to write one"
has "$(cat "$C")" "a deliberate deviation from the plan or the design" "deviations go in Needs you"
has "$(cat "$C")" "named under \`## Needs you\` in the pull request" "and the design section says so too"
has "$(cat "$C")" "| Design | Implemented |" "and lays the design/impl pairs side by side"
hasnt "$(cat "$C")" "claude.ai" "a design with no link names no link"

echo "== a design reviewed on claude.ai: the link is the reviewers', and the pull request carries it ==" >&2
reset_logs; set_panes ""
DA=$(mk_task running 003 drawn tom/drawn "Product Checkout.dc.html" "https://claude.ai/artifact/7Ex85ip9EC3gFbGbPgux8q")
dispatch_task "$DA" >/dev/null 2>&1
C="$DA/contract.md"
has "$(cat "$C")" "of the design as it was reviewed on claude.ai: https://claude.ai/artifact/7Ex85ip9EC3gFbGbPgux8q." "the copies are said to be of the reviewed design"
# The page is private and the implementer's browser is a fresh, logged-out
# Chrome: told only where the design lives, it would go and open it.
has "$(cat "$C")" "your browser is not signed in to claude.ai, so never open it" "the implementer is told the link is not for it"
has "$(cat "$C")" "build only from the copies in \`$PQ_HOME/tasks/$(basename "$DA")/design/\`" "and to build from the copies"
has "$(cat "$C")" "Open \`## Screens\` with a link to the design as it was reviewed, https://claude.ai/artifact/7Ex85ip9EC3gFbGbPgux8q," "the pull request links it"
grep -q -- '—' "$C" && bad "no em dashes" || ok

echo "== a repo with no dev server is told so, not handed a url nothing serves ==" >&2
reset_logs; set_panes ""
touch "$STUBBIN/.nodev"
DV=$(mk_task running 008 nodev tom/nodev)
dispatch_task "$DV" >/dev/null 2>&1
rm -f "$STUBBIN/.nodev"
C="$DV/contract.md"
has "$(cat "$C")" "This repository has no dev server profile, so there is no url to open" "no dev tab, no app"
hasnt "$(cat "$C")" "https://task.test" "and no url, though wt returned one"
hasnt "$(cat "$C")" "wt restart" "nor a server to restart"
reset_logs

echo "== re-entry with PQ_STARTED set logs no second start ==" >&2
reset_logs
st_set "$DB" PQ_LAUNCHED ""
set_panes "$(printf 'w1:p1\tclaude\tidle')"
dispatch_task "$DB" >/dev/null 2>&1; rc=$?
eq "$rc" "0" "the resumed dispatch succeeds"
eq "$(herdr_calls)" "agent prompt;" "only the prompt is repeated"
grep -q "	new	" "$WT_LOG" && bad "wt new must not run again while the pane is there" || ok

echo "== re-entry without PQ_STARTED but with an agent already in the pane skips the start ==" >&2
reset_logs
st_set "$DB" PQ_STARTED ""; st_set "$DB" PQ_LAUNCHED ""
set_panes "$(printf 'w1:p1\tclaude\tidle')"
dispatch_task "$DB" >/dev/null 2>"$PQ_HOME/.err"
eq "$(herdr_calls)" "agent prompt;" "an agent herdr already reports is not started over"
has "$(cat "$PQ_HOME/.err")" "already in w1:p1" "and says so"
[ -n "$(st "$DB" PQ_STARTED)" ] && ok || bad "the start is recorded as done"

echo "== re-entry without PQ_STARTED and an empty pane starts the agent ==" >&2
reset_logs
st_set "$DB" PQ_STARTED ""; st_set "$DB" PQ_LAUNCHED ""
set_panes "$(printf 'w1:p1\t\t')"
dispatch_task "$DB" >/dev/null 2>&1
eq "$(herdr_calls)" "agent start;agent prompt;" "a pane with only a shell in it gets the agent started"

echo "== a failing start leaves PQ_LAUNCHED (and PQ_STARTED) empty ==" >&2
reset_tasks; reset_logs; set_panes ""
printf 'agent_start_timeout' > "$STUBBIN/.start-fail"
DF=$(mk_task running 003 failing tom/failing)
dispatch_task "$DF" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "1" "dispatch reports failure"
eq "$(st "$DF" PQ_LAUNCHED)" "" "no launch recorded"
eq "$(st "$DF" PQ_STARTED)" "" "no start recorded"
eq "$(st "$DF" PQ_PANE)" "w1:p1" "but the worktree it did make is recorded, so the retry does not make another"
has "$(cat "$PQ_HOME/.err")" "could not start the agent in w1:p1 - agent_start_timeout" "the herdr code is named"
grep -q "^agent	prompt" "$HERDR_LOG" && bad "no prompt goes to an agent that did not start" || ok

echo "== a taken name is retried once with a suffix ==" >&2
reset_tasks; reset_logs; set_panes ""
printf 'agent_name_taken' > "$STUBBIN/.start-fail-once"
DN=$(mk_task running 004 taken tom/taken)
dispatch_task "$DN" >/dev/null 2>&1; rc=$?
eq "$rc" "0" "the retry succeeds"
eq "$(grep -c "^agent	start	" "$HERDR_LOG")" "2" "two starts"
first=$(awk -F'\t' '$1 == "agent" && $2 == "start" { print $3 }' "$HERDR_LOG" | sed -n 1p)
second=$(awk -F'\t' '$1 == "agent" && $2 == "start" { print $3 }' "$HERDR_LOG" | sed -n 2p)
eq "$first" "taken" "the first try uses the plain name"
case "$second" in taken-*) ok ;; *) bad "the second try must suffix the name (got '$second')" ;; esac

echo "== agent_not_ready still counts as started ==" >&2
reset_tasks; reset_logs; set_panes ""
printf 'agent_not_ready' > "$STUBBIN/.start-fail"
DR=$(mk_task running 005 notready tom/notready)
dispatch_task "$DR" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "0" "an agent that came up on a dialog is up"
[ -n "$(st "$DR" PQ_STARTED)" ] && ok || bad "and is recorded as started"
has "$(cat "$PQ_HOME/.err")" "not ready for input yet" "with a note"

echo "== a refused prompt leaves PQ_LAUNCHED empty, so the resume path retries ==" >&2
reset_tasks; reset_logs; set_panes ""
printf 'agent_blocked' > "$STUBBIN/.prompt-fail"
DP=$(mk_task running 006 blockedp tom/blockedp)
dispatch_task "$DP" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "2" "dispatch reports it is waiting on a dialog - not the task's failure (dispatch_try counts only 1)"
[ -n "$(st "$DP" PQ_STARTED)" ] && ok || bad "the start itself succeeded and is kept"
eq "$(st "$DP" PQ_LAUNCHED)" "" "no launch recorded"
has "$(cat "$PQ_HOME/.err")" "the agent in w1:p1 is on a dialog - its prompt goes once somebody answers it" "the wait is named"
dispatch_task "$DP" >/dev/null 2>"$PQ_HOME/.err"
hasnt "$(cat "$PQ_HOME/.err")" "on a dialog" "said once, not every tick"
# ...and the retry, once the dialog is gone, prompts without starting again.
reset_logs
set_panes "$(printf 'w1:p1\tclaude\tidle')"
dispatch_task "$DP" >/dev/null 2>&1; rc=$?
eq "$rc" "0" "the retry succeeds"
eq "$(herdr_calls)" "agent prompt;" "with only the prompt"
[ -n "$(st "$DP" PQ_LAUNCHED)" ] && ok || bad "and the launch is recorded"

echo "== wt with no room waits: never counted, said once, and dispatched once there is room ==" >&2
# What gave a stacked task up three ticks after its claim: every redis index
# was held by a worktree whose pull request was waiting to be merged, and each
# "wt new failed" counted towards DISPATCH_TRIES.
reset_tasks; reset_logs; set_panes ""
: > "$STUBBIN/.noroom"
DR=$(mk_task running 008 roomless tom/roomless)
st_set "$DR" PQ_CLAIMED 2026-01-01T00:00:00Z
dispatch_try "$DR" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "2" "the try waits - not the task's failure"
eq "$(st "$DR" PQ_DISPATCH_FAILS)" "" "and is not counted"
eq "$(st "$DR" PQ_DISPATCH_WAIT)" "room" "the wait is recorded"
has "$(cat "$PQ_HOME/.err")" "no free redis db" "wt's reason is shown the first time"
has "$(cat "$PQ_HOME/.err")" "roomless: no room for its worktree" "and the wait is named"
hasnt "$(cat "$PQ_HOME/.err")" "wt new failed" "not as a failure"
eq "$(agent_cell "$DR" running)" "no room" "pq ls says so"
eq "$(running_count)" "1" "it keeps its slot - what it waits for is the next thing to run"
: > "$STUBBIN/.gcline"
for i in 1 2 3 4; do dispatch_try "$DR" >/dev/null 2>"$PQ_HOME/.err.$i"; done
has "$(cat "$PQ_HOME/.err.1")" "wt: dropped database gone_task" "anything else wt says while pq waits still reaches the log"
eq "$(grep -c '	new	' "$WT_LOG")" "5" "wt is asked again every tick"
eq "$(st "$DR" PQ_DISPATCH_FAILS)" "" "five waits count for nothing"
dispatch_gaveup "$DR" && bad "and it is never given up on" || ok
retries=$(cat "$PQ_HOME/.err.1" "$PQ_HOME/.err.2" "$PQ_HOME/.err.3" "$PQ_HOME/.err.4")
hasnt "$retries" "no free redis db" "a retry keeps wt's same reason out of the log"
hasnt "$retries" "no room" "and pq's"
hasnt "$retries" "preparing worktree" "and the line it says before calling wt"
PR_CACHE="$PQ_HOME/.test.pr"; PR_ANS="$PQ_HOME/.test.ans"; : > "$PR_CACHE"; : > "$PR_ANS"
PQ_SUMMARY=""
tick_body 1 0 >"$PQ_HOME/.tick" 2>&1
hasnt "$(cat "$PQ_HOME/.tick")" "dispatch was interrupted" "the tick does not call a wait an interrupted dispatch"
hasnt "$(cat "$PQ_HOME/.tick")" "no free redis db" "and stays quiet about it"
PR_CACHE=""; PR_ANS=""
rm -f "$STUBBIN/.noroom"
dispatch_try "$DR" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "0" "once there is room it dispatches"
eq "$(st "$DR" PQ_DISPATCH_WAIT)" "" "the wait is cleared"
has "$(cat "$PQ_HOME/.err")" "roomless: preparing worktree for tom/roomless" "what pq says before calling wt is said after all"
has "$(cat "$PQ_HOME/.err")" "wt: ready: stub" "and wt's own output, kept aside, reaches the user"
[ -n "$(st "$DR" PQ_LAUNCHED)" ] && ok || bad "and the launch is recorded"
[ -e "$PQ_HOME/.wterr.$$" ] && bad "the kept-aside stderr is cleaned up" || ok

echo "== herdr answering nothing at all is a failure, not a success ==" >&2
# herdr exits 0 with a JSON body either way; an empty body with exit 0 is the
# one shape that must not read as success.
mkdir -p "$STUBBIN/quiet"
printf '#!/bin/sh\nexit 0\n' > "$STUBBIN/quiet/herdr"; chmod +x "$STUBBIN/quiet/herdr"
reset_tasks; set_panes ""
DQ=$(mk_task running 007 quiet tom/quiet)
( PATH="$STUBBIN/quiet:$PATH" dispatch_task "$DQ" ) >/dev/null 2>&1; rc=$?
eq "$rc" "1" "a silent herdr fails the dispatch"
eq "$(st "$DQ" PQ_STARTED)" "" "and records no start"

echo "== an error on stdout with exit 0, as herdr before 0.9.3 answered, still reads ==" >&2
mkdir -p "$STUBBIN/old"
printf '#!/bin/sh\nprintf %s\nexit 0\n' "'{\"error\":{\"code\":\"agent_blocked\"}}'" > "$STUBBIN/old/herdr"; chmod +x "$STUBBIN/old/herdr"
AP=$(mk_task running 008 prompted tom/prompted); st_set "$AP" PQ_PANE w1:p1
code=$(PATH="$STUBBIN/old:$PATH" agent_prompt "$AP" hello); rc=$?
eq "$rc" "2" "agent_blocked on stdout is still a dialog"
eq "$code" "agent_blocked" "with its code"

echo "== the helpers ==" >&2
eq "$(herdr_err '{"error":{"code":"agent_blocked"}}')" "agent_blocked" "herdr_err reads the code"
eq "$(herdr_err '{"result":{}}')" "" "and nothing on success"
eq "$(herdr_err '')" "" "or on an empty body"
eq "$(agent_name live-chat-mentions)" "live-chat-mentions" "a plain slug is its own name"
eq "$(agent_name 2fa-fix)" "t-2fa-fix" "a slug starting with a digit is prefixed"
longname=$(agent_name a-very-long-slug-that-runs-well-past-the-limit-herdr-sets)
eq "${#longname}" "24" "a long slug is cut to 24"
eq "$(agent_name fix 123)" "fix-123" "a suffix is appended"
eq "$(st "$AP" PQ_SENT_AT)" "" "a refused prompt is not stamped as sent"
st_set "$AP" PQ_ENTERS 2; st_set "$AP" PQ_ENTER_AT 1
code=$(agent_prompt "$AP" hello); rc=$?
eq "$rc" "0" "agent_prompt returns 0 on success"
eq "$code" "" "and prints nothing"
[ -n "$(st "$AP" PQ_SENT_AT)" ] && ok || bad "a sent prompt is stamped"
eq "$(st "$AP" PQ_ENTERS)$(st "$AP" PQ_ENTER_AT)" "" "and starts its own count of Enters"
grep "^agent	prompt	" "$HERDR_LOG" | tail -1 | cut -f3 | grep -qx 'w1:p1' && ok || bad "to the task's own pane"
printf 'agent_blocked' > "$STUBBIN/.prompt-fail"
code=$(agent_prompt "$AP" hello); rc=$?
eq "$rc" "2" "agent_blocked is 2"
eq "$code" "agent_blocked" "and the code is printed"
printf 'agent_not_found' > "$STUBBIN/.prompt-fail"
code=$(agent_prompt "$AP" hello); rc=$?
eq "$rc" "1" "any other error is 1"
reset_logs

echo "== dispatch_prompt ==" >&2
p=$(dispatch_prompt /tasks/x)
has "$p" "Read /tasks/x/plan.md" "the plan path"
has "$p" "/tasks/x/contract.md" "the contract path"
hasnt "$p" "--base" "no base clause"
hasnt "$p" "'" "quote-free"
p=$(dispatch_prompt /tasks/x tom/below 12)
has "$p" "builds on pull request #12 (tom/below)" "a stacked task's prompt names the pull request"
has "$p" "pass --base tom/below to gh pr create - and pq adds it to that stack." "and where to aim its own"
p=$(dispatch_prompt /tasks/x tom/below)
has "$p" "builds on pull request (tom/below)" "with no row on file, the number is left out"
hasnt "$p" "#" "and nothing stands in for it"

echo "== a stacked task forks from its parent's branch and records the commit ==" >&2
reset_tasks; reset_logs; set_panes ""
git -C "$REPO" update-ref refs/remotes/origin/tom/parent refs/heads/master
PR_CACHE="$PQ_HOME/.test.pr"; PR_ANS="$PQ_HOME/.test.ans"
printf '%s\ttom/parent\t77\tOPEN\t\tmaster\t\n' "$REPO" > "$PR_CACHE"; : > "$PR_ANS"
DS=$(mk_task running 020 stacked tom/stacked)
st_set "$DS" PQ_STACK_PARENT tom/parent
dispatch_task "$DS" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "0" "the stacked dispatch succeeds"
has "$(tr '\t' ' ' < "$WT_LOG")" "new --no-agent --no-focus --base origin/tom/parent --json tom/stacked" "wt new forks it from origin/<parent>"
eq "$(st "$DS" PQ_STACK_FORK)" "$(git -C "$WT_PATH_DIR" rev-parse HEAD)" "and the fork point is the new worktree's HEAD"
eq "$(st "$DS" PQ_STACK_PARENT)" "tom/parent" "the parent stays recorded"
P=$(prompt_text)
has "$P" "This task builds on pull request #77 (tom/parent), which is ready for review but not merged" "the prompt names the pull request it builds on"
has "$P" "pass --base tom/parent to gh pr create" "and where to aim its own"
hasnt "$P" "'" "still quote-free"
C=$(cat "$DS/contract.md")
F=$(st "$DS" PQ_STACK_FORK)
has "$C" "## Building on #77" "a stacked task's contract has the stack section"
has "$C" "This branch was forked from \`tom/parent\` at \`$F\`, the head of #77, which is ready for review but not merged." "naming the parent and the fork point"
has "$C" "\`gh pr create --draft --base tom/parent\`" "and where its pull request goes"
has "$C" "pq adds it to #77's stack on GitHub." "and that pq links it"
has "$C" "run \`git rebase --onto origin/master $F\` and open the pull request against \`master\` instead" "what to do when the parent merged first"
has "$C" "If \`git merge-base --is-ancestor $F origin/tom/parent\` fails, #77 was rebased: run \`git rebase --onto origin/tom/parent $F\` first." "and when it was rebased"
has "$C" "run \`git pull --rebase --autostash origin tom/stacked\` before you change anything" "and to sync once GitHub can rewrite it"
has "$C" "(\`gh pr create --draft --base tom/parent\`)" "the pull request section aims it at the parent too"
grep -q -- '—' "$DS/contract.md" && bad "no em dashes in the stack section" || ok
[ "$(grep -n '^## ' "$DS/contract.md" | sed -n 2p | cut -d: -f2-)" = "## Building on #77" ] && ok || bad "right after ## Working"

echo "== a resumed stacked dispatch neither forks again nor re-records the fork ==" >&2
fork=$(st "$DS" PQ_STACK_FORK)
git -C "$WT_PATH_DIR" -c user.email=test@test -c user.name=test commit -q --allow-empty -m "the agent's own work"
reset_logs; st_set "$DS" PQ_LAUNCHED ""
set_panes "$(printf 'w1:p1\tclaude\tidle')"
dispatch_task "$DS" >/dev/null 2>&1
grep -q "	new	" "$WT_LOG" && bad "wt new must not run on a resume" || ok
eq "$(st "$DS" PQ_STACK_FORK)" "$fork" "the fork point is kept as it was"
git -C "$WT_PATH_DIR" reset -q --hard HEAD~1

echo "== a parent that merged meanwhile is not built on ==" >&2
reset_tasks; reset_logs; set_panes ""
printf '%s\ttom/parent\t77\tMERGED\t\tmaster\t\n' "$REPO" > "$PR_CACHE"
DM=$(mk_task running 021 latecomer tom/latecomer)
st_set "$DM" PQ_STACK_PARENT tom/parent
dispatch_task "$DM" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "0" "it dispatches"
grep -q -- "--base" "$WT_LOG" && bad "from the default branch, with no --base" || ok
eq "$(st "$DM" PQ_STACK_PARENT)" "" "and it no longer builds on anything"
eq "$(st "$DM" PQ_STACK_FORK)" "" "so it has no fork point either"
has "$(cat "$PQ_HOME/.err")" "latecomer: tom/parent merged meanwhile - forking from master" "said once, as it happens"
hasnt "$(prompt_text)" "builds on" "and its prompt says nothing about a stack"

echo "== a parent whose pull request was closed since the claim is not built on ==" >&2
reset_tasks; reset_logs; set_panes ""
printf '%s\ttom/parent\t77\tCLOSED\t\tmaster\t\n' "$REPO" > "$PR_CACHE"
DC=$(mk_task running 023 abandoned tom/abandoned)
st_set "$DC" PQ_STACK_PARENT tom/parent
dispatch_task "$DC" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "1" "the dispatch fails"
grep -q "	new	" "$WT_LOG" && bad "with no worktree forked from abandoned work" || ok
has "$(cat "$PQ_HOME/.err")" "the pull request for tom/parent was closed since it was claimed" "saying why"

echo "== a contract with no default branch to name leaves the merged-first line out ==" >&2
# shellcheck disable=SC2329  # called by contract_write
C=$( repo_base() { return 1; }; reset_tasks >/dev/null; printf '%s\ttom/parent\t77\tOPEN\t\tmaster\t\n' "$REPO" > "$PR_CACHE"
     X=$(mk_task running 024 nobase tom/nobase); st_set "$X" PQ_STACK_PARENT tom/parent; st_set "$X" PQ_STACK_FORK abc123
     contract_write "$X"; cat "$X/contract.md" )
has "$C" "## Building on #77" "the stack section is there"
hasnt "$C" "the default branch" "with no prose where a branch name goes"
hasnt "$C" "origin/ " "and no half-written command"
has "$C" "If \`git merge-base --is-ancestor abc123 origin/tom/parent\` fails" "the rest of it intact"

echo "== a parent branch missing from origin fails the try ==" >&2
reset_tasks; reset_logs; set_panes ""
: > "$PR_CACHE"
DG=$(mk_task running 022 orphaned tom/orphaned)
st_set "$DG" PQ_STACK_PARENT tom/nowhere
dispatch_task "$DG" >/dev/null 2>"$PQ_HOME/.err"; rc=$?
eq "$rc" "1" "the dispatch fails, so the next tick retries"
grep -q "	new	" "$WT_LOG" && bad "and makes no worktree" || ok
has "$(cat "$PQ_HOME/.err")" "origin/tom/nowhere is not there to fork from" "saying why"
PR_CACHE=""; PR_ANS=""

echo "== a directory in running/ with no plan.md is a phantom, not a task ==" >&2
# What a stale path produces: an agent's `mkdir -p` into a task directory that
# reconcile has already moved. It must not be resumed as a dispatch, and must
# not spend a slot.
reset_tasks; reset_logs; set_panes ""
mkdir -p "$PQ_HOME/running/00020260101000099-phantom/evidence"
mk_task queue 011 real tom/real >/dev/null
PQ_SUMMARY=""
tick_body 1 0 >"$PQ_HOME/.tick" 2>&1
has "$(cat "$PQ_HOME/.tick")" "has no plan.md - not a task pq made" "the phantom is named for what it is"
has "$(cat "$PQ_HOME/.tick")" "rm -rf $PQ_HOME/running/00020260101000099-phantom" "with the fix"
hasnt "$(cat "$PQ_HOME/.tick")" "dispatch was interrupted" "and not mistaken for an interrupted dispatch"
[ -n "$(ls -d "$PQ_HOME"/running/*-real 2>/dev/null)" ] && ok || bad "the phantom must not spend the one slot - the real task dispatches"
PQ_SUMMARY=""
tick_body 1 0 >"$PQ_HOME/.tick2" 2>&1
hasnt "$(cat "$PQ_HOME/.tick2")" "has no plan.md" "warned once, not every tick"

echo "== through tick_body: a queued task is dispatched end to end ==" >&2
reset_tasks; reset_logs; set_panes ""
mk_task queue 010 viatick tom/viatick >/dev/null
PQ_SUMMARY=""
tick_body 1 0 >/dev/null 2>&1
T=$(first_of "$PQ_HOME/running"/*-viatick)
[ -n "$T" ] && ok || bad "the task should have been claimed into running/"
[ -n "$(st "$T" PQ_LAUNCHED)" ] && ok || bad "and launched"
[ -f "$T/contract.md" ] && ok || bad "with a contract"
eq "$(readlink "$PQ_HOME/tasks/$(basename "$T")")" "$T" "and the stable link followed it into running/"
eq "$(herdr_calls)" "agent start;agent prompt;" "start then prompt"
has "$PQ_SUMMARY" "1 started" "the summary counts it"

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

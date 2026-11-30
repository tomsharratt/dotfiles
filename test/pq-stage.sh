#!/usr/bin/env bash
# test/pq-stage.sh - task_stage, the add core with nobody to ask: what it builds
# from its arguments alone, what it leaves behind when it fails (nothing, and the
# caller lives), and the tick's sweep of per-process files whose process is gone.
#
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"

PQ_HOME=$(mktemp -d)
export PQ_HOME
STUBBIN=$(mktemp -d)
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/gh"
printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/claude"
chmod +x "$STUBBIN/gh" "$STUBBIN/claude"
export PATH="$STUBBIN:$PATH"

# shellcheck source=/dev/null
source "$HERE/../.local/bin/pq"
sandbox_guard

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { [ "$1" = "$2" ] && ok || bad "$3 (got '$1', want '$2')"; }
cleanup() { sandbox_cleanup; }
trap cleanup EXIT

REPO=$(mktemp -d)
git init -q -b master "$REPO"
git -C "$REPO" -c user.email=test@test -c user.name=test commit -q --allow-empty -m init
mkdir -p "$REPO/.git/refs/remotes/origin"
git -C "$REPO" update-ref refs/remotes/origin/master refs/heads/master
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master

DES=$(mktemp -d)
printf '<html>board</html>\n' > "$DES/Board.dc.html"
mkdir -p "$DES/other"; printf '<html>other</html>\n' > "$DES/other/Board.dc.html"
printf '<html>x</html>\n' > "$DES/a,b.html"

PLANS=$(mktemp -d)
mkplan() { printf '# Plan %s\n\nReview: skim\nBudget: 50 app lines\n' "$1" > "$PLANS/$1.md"; printf '%s' "$PLANS/$1.md"; }
new_count() { find "$PQ_HOME/new" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; }
staging_left() { find "$PQ_HOME" -maxdepth 1 -name '.add.*' | wc -l | tr -d ' '; }

echo "== a plain plan ==" >&2
P=$(mkplan plain)
dir=$(task_stage "$P" "$REPO" sonnet medium "" "") ; rc=$?
eq "$rc" 0 "a plain plan stages"
[ -f "$dir/plan.md" ] && ok || bad "plan.md written"
eq "$(hdr "$dir/plan.md" model)" sonnet "model header"
eq "$(hdr "$dir/plan.md" review)" skim "review header"
eq "$(hdr "$dir/plan.md" budget)" 50 "budget header"
eq "$(new_count)" 1 "one task in new/"
eq "$(staging_left)" 0 "no staging left"

echo "== design files ==" >&2
P=$(mkplan designed)
dir=$(task_stage "$P" "$REPO" opus high "$DES/Board.dc.html"$'\n' "")
eq "$(hdr "$dir/plan.md" design)" "Board.dc.html" "design header"
[ -f "$dir/design/Board.dc.html" ] && ok || bad "design copied"

echo "== after.new and after ==" >&2
P1=$(mkplan dep-new)
d1=$(task_stage "$P1" "$REPO" sonnet medium "" "")
s1=$(stamp_of "$d1")
P2=$(mkplan on-new)
d2=$(task_stage "$P2" "$REPO" sonnet medium "" "$s1"$'\n')
[ -f "$d2/after.new" ] && [ ! -e "$d2/after" ] && ok || bad "a dependency in new/ is held in after.new"
# a dependency in queue/ with a branch
mkdir -p "$PQ_HOME/queue"
mv "$d1" "$PQ_HOME/queue/"; d1="$PQ_HOME/queue/$(basename "$d1")"
sed -i.bak "s|^repo:.*|&\nbranch:   tom/dep-new|" "$d1/plan.md"; rm -f "$d1/plan.md.bak"
P3=$(mkplan on-queued)
d3=$(task_stage "$P3" "$REPO" sonnet medium "" "$s1"$'\n')
[ -f "$d3/after" ] && [ ! -e "$d3/after.new" ] && ok || bad "a dependency in queue/ is written to after"

echo "== failures leave nothing and do not exit the caller ==" >&2
before=$(new_count)
fails() {                               # label, then task_stage's arguments
  local label=$1; shift
  ( task_stage "$@" >/dev/null 2>&1; echo $? ) > "$PQ_HOME/.rc"
  [ "$(cat "$PQ_HOME/.rc")" != 0 ] && ok || bad "$label returns non-zero"
  eq "$(new_count)" "$before" "$label leaves new/ alone"
  eq "$(staging_left)" 0 "$label leaves no staging"
  # And in this shell: it must return, not exit.
  task_stage "$@" >/dev/null 2>&1 && bad "$label should fail" || ok
}
P=$(mkplan failing)
fails "a missing design file" "$P" "$REPO" sonnet medium "$DES/nope.html"$'\n' ""
fails "a comma in a design name" "$P" "$REPO" sonnet medium "$DES/a,b.html"$'\n' ""
fails "two design files sharing a name" "$P" "$REPO" sonnet medium "$DES/Board.dc.html"$'\n'"$DES/other/Board.dc.html"$'\n' ""
fails "a removed dependency" "$P" "$REPO" sonnet medium "" "99990101000000"$'\n'
fails "no such plan" "$PLANS/none.md" "$REPO" sonnet medium "" ""
echo "alive after failures" >&2

echo "== sweep_stray ==" >&2
dead=$(sh -c 'echo $$')                 # a pid that has just exited
touch "$PQ_HOME/.base.$dead" "$PQ_HOME/.basefetch.$dead" "$PQ_HOME/.prall.$dead" "$PQ_HOME/.prall.$dead.ans" "$PQ_HOME/.wterr.$dead"
mkdir "$PQ_HOME/.add.$dead"
touch "$PQ_HOME/.base.$$" "$PQ_HOME/.prall.$$"
sweep_stray
left=$(find "$PQ_HOME" -maxdepth 1 -name ".*.$dead*" | wc -l | tr -d ' ')
eq "$left" 0 "a dead pid's files go"
[ -e "$PQ_HOME/.base.$$" ] && [ -e "$PQ_HOME/.prall.$$" ] && ok || bad "a live pid's files stay"

echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]

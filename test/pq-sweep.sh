#!/usr/bin/env bash
# test/pq-sweep.sh - the tick's sweep of per-process files whose process is gone.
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

echo "== sweep_stray ==" >&2
dead=$(sh -c 'echo $$')                 # a pid that has just exited
touch "$PQ_HOME/.pr.$dead" "$PQ_HOME/.pr.$dead.ans" "$PQ_HOME/.out.$dead" "$PQ_HOME/.rc.$dead" "$PQ_HOME/.afterjson.$dead" "$PQ_HOME/.ls.$dead.tsv" "$PQ_HOME/.base.$dead" "$PQ_HOME/.basefetch.$dead" "$PQ_HOME/.prall.$dead" "$PQ_HOME/.prall.$dead.ans" "$PQ_HOME/.wterr.$dead"
mkdir "$PQ_HOME/.add.$dead"
touch "$PQ_HOME/.base.$$" "$PQ_HOME/.prall.$$"
sweep_stray
left=$(find "$PQ_HOME" -maxdepth 1 -name ".*.$dead*" | wc -l | tr -d ' ')
eq "$left" 0 "a dead pid's files go"
[ -e "$PQ_HOME/.base.$$" ] && [ -e "$PQ_HOME/.prall.$$" ] && ok || bad "a live pid's files stay"

echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]

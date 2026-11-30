#!/usr/bin/env bash
# test/pq-sweep.sh - the tick's sweep of per-process files whose process is gone:
# a dead pid's go, a live pid's stay, and a dry-run tick removes nothing.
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
cat > "$STUBBIN/herdr" <<'EOF'
#!/bin/sh
case "$*" in
  "api snapshot") echo '{"result":{"snapshot":{"panes":[]}}}'; exit 0 ;;
esac
exit 1
EOF
chmod +x "$STUBBIN/gh" "$STUBBIN/herdr"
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

dead=$(sh -c 'echo $$')                 # a pid that has just exited
stray_left() { find "$PQ_HOME" -maxdepth 1 -name ".*.$dead*" | wc -l | tr -d ' '; }
make_strays() {
  touch "$PQ_HOME/.pr.$dead" "$PQ_HOME/.pr.$dead.ans" "$PQ_HOME/.out.$dead" "$PQ_HOME/.rc.$dead" \
        "$PQ_HOME/.afterjson.$dead" "$PQ_HOME/.ls.$dead.tsv" "$PQ_HOME/.after.$dead" \
        "$PQ_HOME/.wtrm.$dead" "$PQ_HOME/.wtstop.$dead" "$PQ_HOME/.base.$dead" \
        "$PQ_HOME/.basefetch.$dead" "$PQ_HOME/.prall.$dead" "$PQ_HOME/.prall.$dead.ans" \
        "$PQ_HOME/.wterr.$dead"
  mkdir "$PQ_HOME/.add.$dead"
}

echo "== sweep_stray ==" >&2
make_strays
touch "$PQ_HOME/.base.$$" "$PQ_HOME/.prall.$$"
sweep_stray
eq "$(stray_left)" 0 "a dead pid's files go"
[ -e "$PQ_HOME/.base.$$" ] && [ -e "$PQ_HOME/.prall.$$" ] && ok || bad "a live pid's files stay"

echo "== a tick sweeps, a dry-run tick does not ==" >&2
make_strays
tick_body 0 1 >/dev/null 2>&1
[ "$(stray_left)" -gt 0 ] && ok || bad "a dry-run tick must remove nothing"
tick_body 0 0 >/dev/null 2>&1
eq "$(stray_left)" 0 "a real tick sweeps them"

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

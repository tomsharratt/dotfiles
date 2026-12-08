#!/usr/bin/env bash
# test/stack-watch.sh - the /build-stack skill's `stack-watch`: telling Tom's
# comments from the agents' and reviewers' (all on one account), reporting a
# failed CI run and a conflict once each, `ack` making a pass's findings stick,
# `watch` waiting until there is something, and settling once every pull request
# has merged or closed.
#
# `gh` is stubbed: each call is answered from a fixture file named for the pull
# request and the endpoint, so a test changes the forge by rewriting a file.
#
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"
sandbox_guard
SW="$HERE/../.claude/skills/build-stack/bin/stack-watch"

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { [ "$1" = "$2" ] && ok || bad "$3 (got '$1', want '$2')"; }

FX=$(mktemp -d)
STUBBIN=$(mktemp -d)
cat > "$STUBBIN/gh" <<EOF
#!/bin/sh
# gh pr view <n> -R <repo> --json ...   -> \$FX/<n>.view
# gh api --paginate repos/<repo>/issues/<n>/comments -> \$FX/<n>.issue (and .inline, .reviews)
[ -f "$FX/.down" ] && exit 1
case "\$1 \$2" in
  "pr view") cat "$FX/\$3.view"; exit ;;
esac
path=\$3
n=\$(echo "\$path" | sed -E 's#.*/(issues|pulls)/([0-9]+)/.*#\2#')
case "\$path" in
  */issues/*/comments) cat "$FX/\$n.issue" ;;
  */pulls/*/comments)  cat "$FX/\$n.inline" ;;
  */pulls/*/reviews)   cat "$FX/\$n.reviews" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$STUBBIN/gh"
export PATH="$STUBBIN:$PATH"

DIR=$(mktemp -d)
STATE="$DIR/state.json"
cat > "$STATE" <<'EOF'
{ "series": "s", "rows": [
  { "n": 1, "pr": 15, "url": "https://github.com/acme/app/pull/15", "branch": "tom/a", "base": "main",
    "ready_at": "2026-12-02T10:00:00Z",
    "review_windows": [["2026-12-02T09:00:00Z", "2026-12-02T09:30:00Z"]] },
  { "n": 2, "pr": 16, "url": "https://github.com/acme/app/pull/16", "branch": "tom/b", "base": "tom/a",
    "comments_seen_at": "2026-12-02T11:00:00Z",
    "review_windows": [{"start": "2026-12-02T11:40:00Z", "end": "2026-12-02T11:50:00Z"}] },
  { "n": 3, "plan": "not opened yet" }
] }
EOF
view() {                                # n state mergeable checks-json
  printf '{"state":"%s","author":{"login":"tom"},"headRefOid":"h%s","baseRefName":"main","baseRefOid":"b1","mergeable":"%s","statusCheckRollup":%s}\n' "$2" "$1" "$3" "$4" > "$FX/$1.view"
}
GREEN='[{"name":"check","status":"COMPLETED","conclusion":"SUCCESS","detailsUrl":"u"}]'
RED='[{"name":"check","status":"COMPLETED","conclusion":"FAILURE","detailsUrl":"https://ci/1"}]'
RUNNING='[{"name":"check","status":"IN_PROGRESS","conclusion":"","detailsUrl":"u"},{"name":"lint","status":"COMPLETED","conclusion":"FAILURE","detailsUrl":"u"}]'
for n in 15 16; do view "$n" OPEN MERGEABLE "$GREEN"; echo '[]' > "$FX/$n.issue"; echo '[]' > "$FX/$n.inline"; echo '[]' > "$FX/$n.reviews"; done

run() { "$SW" "$@" > "$DIR/out" 2> "$DIR/err"; }
ids() { jq -r '[.events[] | .comments[].id] | map(tostring) | join(" ")' "$DIR/out"; }

echo "== nothing new: check exits 10 ==" >&2
run check "$STATE"; eq "$?" "10" "a quiet stack has nothing to act on"

echo "== Tom's comments, told from the agents' and the reviewers' ==" >&2
cat > "$FX/15.issue" <<'EOF'
[
 {"id": 1, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T09:10:00Z", "html_url": "x", "body": "a reviewer's report, before ready"},
 {"id": 2, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T10:05:00Z", "html_url": "x", "body": "Change the button copy"},
 {"id": 3, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T10:06:00Z", "html_url": "x", "body": "Done in abc.\n\n<!-- build-stack:agent -->"},
 {"id": 4, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T10:07:00Z", "html_url": "x", "body": "old marker\n<!-- pq:agent -->"},
 {"id": 5, "user": {"login": "ci-bot[bot]", "type": "Bot"}, "created_at": "2026-12-02T10:08:00Z", "html_url": "x", "body": "deploy preview ready"},
 {"id": 6, "user": {"login": "sam", "type": "User"}, "created_at": "2026-12-02T10:09:00Z", "html_url": "x", "body": "a teammate: marker or not, it counts <!-- build-stack:agent -->"}
]
EOF
cat > "$FX/15.inline" <<'EOF'
[ {"id": 7, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T10:10:00Z", "html_url": "x", "body": "rename this", "path": "a.css", "line": 4, "in_reply_to_id": null} ]
EOF
cat > "$FX/15.reviews" <<'EOF'
[ {"id": 8, "user": {"login": "tom", "type": "User"}, "submitted_at": "2026-12-02T10:10:00Z", "html_url": "x", "body": "", "state": "COMMENTED"},
  {"id": 9, "user": {"login": "tom", "type": "User"}, "submitted_at": "2026-12-02T10:11:00Z", "html_url": "x", "body": "overall: tighten the copy", "state": "COMMENTED"} ]
EOF
cat > "$FX/16.issue" <<'EOF'
[ {"id": 10, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T10:30:00Z", "html_url": "x", "body": "handled by the conductor during the build"},
  {"id": 11, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T11:30:00Z", "html_url": "x", "body": "Make the title shorter"},
  {"id": 12, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T11:45:00Z", "html_url": "x", "body": "a re-review's finding, inside a {start, end} window"} ]
EOF
run check "$STATE"; eq "$?" "0" "something to act on exits 0"
eq "$(ids)" "2 6 7 9 11" "only Tom's and the teammate's: not a review window's (either shape), not marked, not a bot, not an empty review wrapper, not before since"
eq "$(jq -r '.events[0].comments[] | select(.id == 7) | "\(.kind) \(.path):\(.line)"' "$DIR/out")" "inline a.css:4" "an inline comment keeps its place"
[ -f "$DIR/watch-events.json" ] && ok || bad "the pass is kept beside the state, for ack"
eq "$(jq -r '.ack["1"].comments_seen_at' "$DIR/watch-events.json")" "2026-12-02T10:11:00Z" "the ack moves row 1 to its newest comment"

echo "== ack makes them stick ==" >&2
run ack "$STATE"; eq "$?" "0" "ack succeeds: $(cat "$DIR/err")"
eq "$(jq -r '.rows[0].comments_seen_at' "$STATE")" "2026-12-02T10:11:00Z" "row 1's mark is written"
eq "$(jq -r '.rows[1].comments_seen_at' "$STATE")" "2026-12-02T11:30:00Z" "row 2's too"
eq "$(jq -r '.rows[0].review_windows | length' "$STATE")" "1" "and nothing else in the row is lost"
[ -f "$DIR/watch-events.json" ] && bad "ack consumes the events file" || ok
run check "$STATE"; eq "$?" "10" "what was acknowledged is never reported again"
run ack "$STATE"; [ "$?" = 1 ] && ok || bad "ack with nothing to acknowledge fails"

echo "== a row it cannot judge stops it, never passes as quiet ==" >&2
cp "$STATE" "$DIR/good.json"
jq '.rows[0].review_windows = ["not a window"]' "$DIR/good.json" > "$STATE"
echo '[ {"id": 13, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T12:00:00Z", "html_url": "x", "body": "a comment that makes it judge the windows"} ]' > "$FX/15.issue"
run check "$STATE"; eq "$?" "1" "a jq failure exits 1, not 10"
grep -q "could not judge row 1 (#15)" "$DIR/err" && ok || bad "and names the row: $(cat "$DIR/err")"
cp "$DIR/good.json" "$STATE"
run check "$STATE"; eq "$?" "0" "with the state fixed, the comment is reported"
eq "$(ids)" "13" "only the new one"
run ack "$STATE"

echo "== CI: only once it has all finished, then once per failure ==" >&2
view 16 OPEN MERGEABLE "$RUNNING"
run check "$STATE"; eq "$?" "10" "a failure while another check still runs waits"
view 16 OPEN MERGEABLE "$RED"
run check "$STATE"; eq "$?" "0" "a finished, failed run is reported"
eq "$(jq -r '.events[0].ci.failed[0].url' "$DIR/out")" "https://ci/1" "with its link"
eq "$(jq -r '.events[0].comments | length' "$DIR/out")" "0" "and no comments with it"
run ack "$STATE"
run check "$STATE"; eq "$?" "10" "the same failure is not reported twice"
printf '{"state":"OPEN","author":{"login":"tom"},"headRefOid":"h16-new","baseRefName":"main","baseRefOid":"b1","mergeable":"MERGEABLE","statusCheckRollup":%s}\n' "$RED" > "$FX/16.view"
run check "$STATE"; eq "$?" "0" "a new head that fails again is a new failure"
run ack "$STATE"

echo "== a conflict, once per head and base ==" >&2
view 15 OPEN CONFLICTING "$GREEN"
run check "$STATE"; eq "$?" "0" "a conflict is reported"
eq "$(jq -r '.events[0].conflict.base' "$DIR/out")" "main" "with the base to rebase onto"
run ack "$STATE"
run check "$STATE"; eq "$?" "10" "and only once"
view 15 OPEN UNKNOWN "$GREEN"
run check "$STATE"; eq "$?" "10" "mergeability not yet known is not a conflict"

echo "== watch waits, and retries a forge that is down ==" >&2
touch "$FX/.down"
( sleep 1; rm -f "$FX/.down"
  echo '[{"id": 12, "user": {"login": "tom", "type": "User"}, "created_at": "2026-12-02T12:00:00Z", "html_url": "x", "body": "one more"}]' > "$FX/16.issue" ) &
STACK_WATCH_INTERVAL=0.2 run watch "$STATE"; rc=$?
wait
eq "$rc" "0" "watch exits 0 once there is something: $(cat "$DIR/err")"
eq "$(ids)" "12" "with just the new comment"
run ack "$STATE"
touch "$FX/.down"
STACK_WATCH_INTERVAL=0 STACK_WATCH_MAX_ERRORS=3 run watch "$STATE"; eq "$?" "1" "a forge that stays down is given up on"
rm -f "$FX/.down"

echo "== settled: every pull request merged or closed ==" >&2
view 15 MERGED MERGEABLE "$GREEN"; view 16 CLOSED MERGEABLE "$GREEN"
run check "$STATE"; eq "$?" "3" "nothing open is settled"
STACK_WATCH_INTERVAL=0.2 run watch "$STATE"; eq "$?" "3" "and watch stops"
view 16 OPEN MERGEABLE "$GREEN"
run check "$STATE"; eq "$?" "10" "one still open is not settled"

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

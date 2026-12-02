#!/usr/bin/env bash
# test/wt-evidence.sh - `wt evidence <dir>`: publishing a directory of screenshots
# to the one shared pq-evidence branch with plumbing, under the slug of the
# worktree's branch, and printing the markdown.
#
# A local bare repository stands in for origin, so every push here is real git
# against a real remote and nothing reaches the network. `gh` is stubbed to
# answer the one question asked of it (the repository's owner/name).
#
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"

REALGIT=$(command -v git)
STUBBIN=$(mktemp -d)
cat > "$STUBBIN/gh" <<'EOF'
#!/bin/sh
case "$*" in
  *"repo view"*) printf 'Acme/widgets\n'; exit 0 ;;
esac
exit 1
EOF
# A `git` wrapper for the concurrency case: when the flag file exists, the
# first `push` first advances the bare branch behind wt's back (a competitor
# publishing between wt's fetch and its push), then runs the real push, which
# the bare repo rejects as a non-fast-forward.
RACE_FLAG="$STUBBIN/.race"
cat > "$STUBBIN/git" <<EOF
#!/bin/sh
case " \$* " in
  *" push "*)
    if [ -f "$RACE_FLAG" ]; then
      rm -f "$RACE_FLAG"
      sh "$STUBBIN/compete.sh"
    fi ;;
esac
exec "$REALGIT" "\$@"
EOF
chmod +x "$STUBBIN/gh" "$STUBBIN/git"
export PATH="$STUBBIN:$PATH"

# shellcheck source=/dev/null
source "$HERE/../.local/bin/wt"
sandbox_guard

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { [ "$1" = "$2" ] && ok || bad "$3 (got '$1', want '$2')"; }
has() { case "$1" in *"$2"*) ok ;; *) bad "$3 (got '$1')" ;; esac; }

cleanup() { sandbox_cleanup; }
trap cleanup EXIT

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@test GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@test
# origin, and a clone of it that plays the worktree.
BARE=$(mktemp -d)
"$REALGIT" init -q --bare -b master "$BARE"
REPO=$(mktemp -d)
"$REALGIT" clone -q "$BARE" "$REPO" 2>/dev/null
"$REALGIT" -C "$REPO" commit -q --allow-empty -m init
"$REALGIT" -C "$REPO" push -q origin master 2>/dev/null
"$REALGIT" -C "$REPO" switch -q -c tom/alpha
ERR=$(mktemp)

# The competitor: adds one file under other/ on top of the bare's current
# pq-evidence tip, straight into the bare repo with plumbing.
cat > "$STUBBIN/compete.sh" <<EOF
set -e
tip=\$("$REALGIT" -C "$BARE" rev-parse --verify --quiet refs/heads/pq-evidence) || tip=""
idx="$STUBBIN/.compete.index"; rm -f "\$idx"
if [ -n "\$tip" ]; then GIT_INDEX_FILE=\$idx "$REALGIT" -C "$BARE" read-tree "\$tip"; else GIT_INDEX_FILE=\$idx "$REALGIT" -C "$BARE" read-tree --empty; fi
blob=\$(printf 'theirs\n' | "$REALGIT" -C "$BARE" hash-object -w --stdin)
GIT_INDEX_FILE=\$idx "$REALGIT" -C "$BARE" update-index --add --cacheinfo "100644,\$blob,other/theirs.png"
tree=\$(GIT_INDEX_FILE=\$idx "$REALGIT" -C "$BARE" write-tree)
if [ -n "\$tip" ]; then c=\$("$REALGIT" -C "$BARE" commit-tree "\$tree" -p "\$tip" -m "evidence: other"); else c=\$("$REALGIT" -C "$BARE" commit-tree "\$tree" -m "evidence: other"); fi
"$REALGIT" -C "$BARE" update-ref refs/heads/pq-evidence "\$c"
EOF

tree_of() { "$REALGIT" -C "$BARE" ls-tree -r --name-only refs/heads/pq-evidence 2>/dev/null | sort | tr '\n' ' '; }
# Every publish runs in a subshell, from the worktree: cmd_evidence sets its own
# EXIT trap for its temporary index and clears it afterwards, which would drop
# this file's cleanup trap if it ran in this shell.
publish() { ( cd "$REPO" && main evidence "$@" ); }

A=$(mktemp -d); B=$(mktemp -d)

echo "== the first publish creates the branch with <slug>/<file> ==" >&2
printf 'PNG-A\n' > "$A/01-home-before.png"
out=$(publish "$A" 2>"$ERR"); rc=$?
eq "$rc" "0" "publishing should succeed: $(cat "$ERR")"
eq "$out" "![01-home-before.png](https://github.com/Acme/widgets/raw/pq-evidence/tom-alpha/01-home-before.png)" \
  "stdout is exactly the markdown image line, under the branch's slug"
"$REALGIT" -C "$BARE" show-ref --verify --quiet refs/heads/pq-evidence && ok || bad "the branch should now exist on origin"
eq "$(tree_of)" "tom-alpha/01-home-before.png " "the tree holds the file under the slug"
eq "$("$REALGIT" -C "$BARE" log -1 --format=%s refs/heads/pq-evidence)" "evidence: tom-alpha" "the commit names the slug"
has "$(cat "$ERR")" "published 1 file(s) to pq-evidence/tom-alpha/" "the human line is on stderr"
eq "$("$REALGIT" -C "$REPO" status --porcelain | wc -l | tr -d ' ')" "0" "the worktree stays clean"
"$REALGIT" -C "$REPO" show-ref --verify --quiet refs/heads/pq-evidence && bad "no local branch is created" || ok
eq "$("$REALGIT" -C "$REPO" rev-parse --abbrev-ref HEAD)" "tom/alpha" "and HEAD is where it was"

echo "== another branch appends without disturbing the first ==" >&2
"$REALGIT" -C "$REPO" switch -q -c tom/beta
printf 'PNG-B\n' > "$B/01-settings-after.png"
printf 'notes\n' > "$B/notes.txt"           # not an image: never published
out=$(publish "$B" 2>/dev/null); rc=$?
eq "$rc" "0" "the second publish succeeds"
eq "$(tree_of)" "tom-alpha/01-home-before.png tom-beta/01-settings-after.png " "both slugs' files are in the tree, and the .txt is not"
eq "$("$REALGIT" -C "$BARE" rev-list --count refs/heads/pq-evidence)" "2" "one commit per publish"

echo "== re-publishing replaces the slug's own files and nothing else ==" >&2
"$REALGIT" -C "$REPO" switch -q tom/alpha
rm "$A/01-home-before.png"
printf 'PNG-A2\n' > "$A/01-home-after.png"
printf 'PNG-A3\n' > "$A/02-home responsive.png"
out=$(publish "$A" 2>/dev/null); rc=$?
eq "$rc" "0" "re-publishing succeeds"
eq "$(tree_of)" "tom-alpha/01-home-after.png tom-alpha/02-home responsive.png tom-beta/01-settings-after.png " \
  "alpha's old file is gone, its new ones are in, beta is untouched"
has "$out" "raw/pq-evidence/tom-alpha/02-home%20responsive.png" "a space in a filename is percent-encoded in the url"
has "$out" "![02-home responsive.png]" "but left alone in the alt text"
eq "$(wc -l <<<"$out" | tr -d ' ')" "2" "one line per file published"
eq "$(grep -vc '^!\[' <<<"$out")" "0" "every stdout line is an image line"

echo "== a concurrent publish is retried on top of the competitor ==" >&2
"$REALGIT" -C "$REPO" switch -q tom/beta
touch "$RACE_FLAG"
printf 'PNG-B2\n' > "$B/02-settings-before.png"
out=$(publish "$B" 2>"$ERR"); rc=$?
eq "$rc" "0" "a rejected push is retried, not fatal: $(cat "$ERR")"
[ -f "$RACE_FLAG" ] && bad "the race should have fired" || ok
has "$(cat "$ERR")" "was rejected (another publish got there first?) - rebuilding" "the retry is announced"
eq "$(tree_of)" "other/theirs.png tom-alpha/01-home-after.png tom-alpha/02-home responsive.png tom-beta/01-settings-after.png tom-beta/02-settings-before.png " \
  "the competitor's file survives and ours land beside it"
eq "$("$REALGIT" -C "$BARE" log -2 --format=%s refs/heads/pq-evidence | tail -1)" "evidence: other" "built on theirs"

echo "== refusals ==" >&2
( cd "$REPO" && main evidence ) >/dev/null 2>"$ERR" && bad "no directory must fail" || ok
has "$(cat "$ERR")" "usage: wt evidence <dir>" "and say how to call it"
EMPTY=$(mktemp -d)
( publish "$EMPTY" ) >/dev/null 2>"$ERR" && bad "nothing to publish must fail" || ok
has "$(cat "$ERR")" "nothing to publish" "and say so"
( cd / && main evidence "$A" ) >/dev/null 2>"$ERR" && bad "outside a worktree it must die" || ok
has "$(cat "$ERR")" "inside a git worktree" "and say where to run it"
"$REALGIT" -C "$REPO" switch -q --detach
( publish "$A" ) >/dev/null 2>"$ERR" && bad "a detached worktree has no slug, so it must die" || ok
has "$(cat "$ERR")" "on no branch" "and say so"
"$REALGIT" -C "$REPO" switch -q tom/alpha

echo "== a gh that cannot name the repo dies before pushing ==" >&2
mkdir -p "$STUBBIN/nogh"; printf '#!/bin/sh\nexit 1\n' > "$STUBBIN/nogh/gh"; chmod +x "$STUBBIN/nogh/gh"
n_before=$("$REALGIT" -C "$BARE" rev-list --count refs/heads/pq-evidence)
( PATH="$STUBBIN/nogh:$PATH" publish "$A" ) >/dev/null 2>"$ERR" && bad "no owner/name means no urls, so it must die" || ok
has "$(cat "$ERR")" "could not read the GitHub repository name" "and say why"
eq "$("$REALGIT" -C "$BARE" rev-list --count refs/heads/pq-evidence)" "$n_before" "with nothing pushed"

printf '\n%d passed, %d failed\n' "$pass" "$fail" >&2
[ "$fail" -eq 0 ]

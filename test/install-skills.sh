#!/usr/bin/env bash
# test/install-skills.sh - install.sh links every skill under .claude/skills into
# ~/.claude/skills, and only ever replaces or prunes a link.
#
# The bug this pins: install.sh had no skills step at all, so the planning skills
# (/feature-plan, /bug-plan, /tweak-plan and the shared planning skill) were never
# installed and existed only inside this repo, as project skills. Every other
# project went without them.
#
# Driven through a copy of the real install.sh in a fixture repo that holds only
# .claude/skills, so the .config, bin and font steps find nothing to do. The cases
# that could go quietly wrong: a rerun over a link to a directory (BSD ln without
# -n nests the new link inside the skill), a real directory in the way (must not
# be clobbered), and a skill gone from the repo (its link is pruned, while a
# dangling link to anywhere else is not ours to remove).
#
# SC2015: `ok` never fails, so `[ ... ] && ok || bad` is an if/else.
# shellcheck disable=SC2015
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=test/sandbox.sh
source "$HERE/sandbox.sh"
sandbox_guard

pass=0 fail=0
ok()  { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1" >&2; }
eq() { [ "$1" = "$2" ] && ok || bad "$3 (got '$1', want '$2')"; }

REPO="$TEST_ROOT/repo"
SRC="$REPO/.claude/skills"
DST="$CLAUDE_CONFIG_DIR/skills"
mkdir -p "$SRC"
cp "$HERE/../install.sh" "$REPO/install.sh"
skill() { mkdir -p "$SRC/$1"; printf -- '---\nname: %s\n---\n' "$1" > "$SRC/$1/SKILL.md"; }
install() { bash "$REPO/install.sh" > "$TEST_ROOT/out" 2> "$TEST_ROOT/err"; }

# A fresh install: every skill is linked, and a directory with no SKILL.md is not
# a skill.
skill alpha; skill beta; mkdir -p "$SRC/notes"
install; eq "$?" 0 "fresh install exits 0"
eq "$(readlink "$DST/alpha")" "$SRC/alpha" "alpha is linked to the repo"
eq "$(readlink "$DST/beta")" "$SRC/beta" "beta is linked to the repo"
[ ! -e "$DST/notes" ] && ok || bad "a directory without SKILL.md is linked"
grep -q "skill:  alpha  →  $DST/alpha" "$TEST_ROOT/out" && ok || bad "the install does not report alpha"

# A rerun over the links it made changes nothing, and nests nothing inside a skill.
install; eq "$?" 0 "rerun exits 0"
eq "$(readlink "$DST/alpha")" "$SRC/alpha" "alpha is still linked after a rerun"
[ ! -e "$SRC/alpha/alpha" ] && ok || bad "a rerun nested a link inside the alpha skill"

# A link to somewhere else (an old checkout) is repointed, and the directory it
# pointed at is left as it was.
OLD="$TEST_ROOT/old-checkout/beta"; mkdir -p "$OLD"
ln -sfn "$OLD" "$DST/beta"
install; eq "$?" 0 "repointing install exits 0"
eq "$(readlink "$DST/beta")" "$SRC/beta" "a link to an old checkout is repointed"
eq "$(ls -A "$OLD")" "" "repointing left something inside the old target"

# A real directory in the way is not ours: it is kept as it was, with a warning,
# and the other skills still install.
skill gamma; mkdir -p "$DST/gamma"; echo mine > "$DST/gamma/SKILL.md"
install; eq "$?" 0 "install with a directory in the way exits 0"
[ ! -L "$DST/gamma" ] && ok || bad "a real directory in the way was replaced by a link"
eq "$(cat "$DST/gamma/SKILL.md")" mine "a real directory in the way was changed"
grep -q "skill gamma - $DST/gamma is not a link" "$TEST_ROOT/err" && ok || bad "no warning for the directory in the way"
eq "$(readlink "$DST/alpha")" "$SRC/alpha" "alpha is still linked beside a directory in the way"

# A skill removed from the repo has its link pruned; a dangling link that points
# anywhere else is left for whoever made it.
rm -rf "$SRC/beta"
ln -s "$TEST_ROOT/elsewhere/delta" "$DST/delta"
install; eq "$?" 0 "pruning install exits 0"
[ ! -L "$DST/beta" ] && ok || bad "the link to a removed skill was not pruned"
grep -q "skill:  beta  pruned" "$TEST_ROOT/out" && ok || bad "the prune is not reported"
eq "$(readlink "$DST/delta")" "$TEST_ROOT/elsewhere/delta" "a dangling link outside the repo was removed"

printf 'install-skills: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

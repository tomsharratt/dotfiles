#!/usr/bin/env bash
# Sync configs from this repo into the current environment.
# Mirrors each .config/<name> dir into ~/.config/<name>, installs the
# executables under .local/bin, links the Claude Code skills under
# .claude/skills into ~/.claude/skills, and installs fonts from .local/share/fonts
# into the OS-appropriate font directory.

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "$(uname -s)" in
  Darwin) fonts_dst="$HOME/Library/Fonts" ;;
  *)      fonts_dst="$HOME/.local/share/fonts" ;;
esac

# Volatile per-tool runtime files kept alongside tracked config (herdr stores its
# sockets, logs, session state, session snapshots and a plugin lock in
# ~/.config/herdr). Never sync these, and keep --delete from removing them from the
# destination (rsync protects excluded files) - .plugins.lock is held by a RUNNING
# herdr, so deleting it on an install is not merely untidy, and session-snapshots/
# is what herdr restores its workspaces from.
config_excludes=(--exclude='*.sock' --exclude='*.log' --exclude='/session.json' --exclude='/release-notes.json' --exclude='/.plugins.lock' --exclude='/session-snapshots/')

for dir in "$repo"/.config/*/; do
  [ -d "$dir" ] || continue
  name="$(basename "$dir")"
  dst="$HOME/.config/$name"
  mkdir -p "$dst"
  rsync -a --delete "${config_excludes[@]}" "$dir" "$dst/"
  echo "config: $name  →  $dst"
done

# Executables under .local/bin: install each tracked file individually.
# Unlike .config, this dir is shared with unmanaged binaries, so never --delete;
# copy file-by-file and preserve the executable bit.
if [ -d "$repo/.local/bin" ]; then
  mkdir -p "$HOME/.local/bin"
  for f in "$repo"/.local/bin/*; do
    [ -f "$f" ] || continue
    name="$(basename "$f")"
    install -m 0755 "$f" "$HOME/.local/bin/$name"
    echo "bin:    $name  →  $HOME/.local/bin/$name"
  done
fi

# Claude Code skills under .claude/skills: link each into ~/.claude/skills, so this
# checkout stays their source and an edit here is live in every project without a
# reinstall. That dir also holds skills installed other ways (no-mistakes, Claude's
# own synced/), so link skill-by-skill and only ever replace or prune a link: a
# real directory in the way is left alone, with a warning.
skills_src="$repo/.claude/skills"
skills_dst="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills"
if [ -d "$skills_src" ]; then
  mkdir -p "$skills_dst"
  # A link into this repo whose skill is gone (renamed or removed) is pruned, as
  # --delete does for .config. A dangling link to anywhere else is not ours.
  for link in "$skills_dst"/*; do
    [ -L "$link" ] && [ ! -e "$link" ] || continue
    case "$(readlink "$link")" in
      "$skills_src"/*)
        rm "$link"
        echo "skill:  $(basename "$link")  pruned (gone from $skills_src)"
        ;;
    esac
  done
  for dir in "$skills_src"/*/; do
    src="${dir%/}"
    [ -f "$src/SKILL.md" ] || continue
    name="$(basename "$src")"
    dst="$skills_dst/$name"
    if [ -L "$dst" ] || [ ! -e "$dst" ]; then
      # -n replaces an existing link to a directory rather than following it and
      # nesting the new link inside the skill.
      [ "$(readlink "$dst" 2>/dev/null)" = "$src" ] || ln -sfn "$src" "$dst"
      echo "skill:  $name  →  $dst"
    else
      echo "skip:   skill $name - $dst is not a link; move it aside and rerun" >&2
    fi
  done
fi

if [ -d "$repo/.local/share/fonts" ]; then
  mkdir -p "$fonts_dst"
  rsync -a "$repo/.local/share/fonts/" "$fonts_dst/"
  echo "fonts:         →  $fonts_dst"
fi

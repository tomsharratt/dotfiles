#!/usr/bin/env bash
# Sync configs from this repo into the current environment.
# Mirrors each .config/<name> dir into ~/.config/<name>, links the Claude Code
# skills under .claude/skills into ~/.claude/skills, and installs fonts from
# .local/share/fonts into the OS-appropriate font directory.

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "$(uname -s)" in
  Darwin) fonts_dst="$HOME/Library/Fonts" ;;
  *)      fonts_dst="$HOME/.local/share/fonts" ;;
esac

# Volatile runtime files a tool may keep beside its tracked config (sockets,
# logs). Never sync them, and keep --delete from removing them from the
# destination (rsync protects excluded files).
config_excludes=(--exclude='*.sock' --exclude='*.log')

for dir in "$repo"/.config/*/; do
  [ -d "$dir" ] || continue
  name="$(basename "$dir")"
  dst="$HOME/.config/$name"
  mkdir -p "$dst"
  rsync -a --delete "${config_excludes[@]}" "$dir" "$dst/"
  echo "config: $name  →  $dst"
done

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

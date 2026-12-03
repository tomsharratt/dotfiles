# dotfiles

## About

Personal dotfiles for macOS. Manages:

- `~/.config/nvim` - Neovim config.
- `~/.config/ghostty` - Ghostty terminal config.
- `~/.config/tmux` - tmux config (Rose Pine theme; splits inherit the pane's directory).
- `~/.claude/settings.json` - Claude Code settings. Git-tracked for reference but applied manually - `install.sh` does not touch it, or anything else in `~/.claude` but the skills below.
- `~/.claude/skills/{planning,feature-plan,bug-plan,tweak-plan}` - the planning skills: `/feature-plan`, `/bug-plan` and `/tweak-plan` plan in the desktop app's Code tab as a Claude Doc; `planning` is shared and hidden from the slash menu.
- `~/.claude/skills/{build-stack,watch-stack}` - building a plan as one GitHub stack of pull requests from the desktop app, and watching it (see below).
- `~/.claude/skills/design-review` - the `/design-review` skill: an independent review of a built UI against its design board, run by `/build-stack` on every row with a design, and usable on its own.

Every skill under `.claude/skills` is linked into `~/.claude/skills` by `install.sh`.
- `AGENTS.md` - global agent instructions, read by Claude Code via the `~/.claude/CLAUDE.md` symlink (mirrors `~/AGENTS.md`). Git-tracked for reference but applied manually - the sync scripts don't touch it.
- Hack Nerd Font.

This repo keeps my personal configuration files - shell, editor, and tool configs - under version control, so the setup can be tracked over time and reused across machines.

## Planning and building

Work goes from a plan to a stack of reviewed pull requests in the Claude desktop app's Code tab, with nothing to run in a terminal.

1. **Plan** in a session in the repository's main checkout with `/feature-plan`, `/bug-plan` or `/tweak-plan`.
   Each investigates, interviews Tom, draws any screens as a design artifact, and writes the plan as a Claude Doc whose Engineering table is a single line of pull requests, each under about 300 app lines.
   Tom corrects it by commenting in the doc.
2. **Build** with `/build-stack <the doc's link>` in a new Code session in the repository, with a worktree - only Tom can start it.
   It writes a standalone plan file per row and a series manifest under `~/.claude/plans`, then, row by row:
   a fresh subagent implements it by the delivery contract (`.claude/skills/build-stack/contract.md`) as a draft pull request with screenshots;
   fresh subagents review it - `/code-review` always, `/security-review` when the plan asks, `/design-review` against its design board until nothing must change;
   the implementer answers the reviews; and once CI is green the row is linked into its GitHub stack, labelled with its review tier and marked ready.
   It runs unattended, and Tom's comments on any of its pull requests reach the row's implementer while it runs.
3. **Watch** - once the stack is built, the same session watches it: `stack-watch` polls GitHub in the background and wakes the session only for Tom's comments, a failed CI run or a conflict, each handled by a fresh subagent, rebasing and restacking the layers above where needed.
   `/watch-stack <series>` starts the watch again after the app or the Mac restarts.
   When every pull request has merged or closed, the session tears down the worktree's environment, deletes the stack's local branches, removes its worktree and archives itself.

The scripts behind it live in `.claude/skills/build-stack/bin`: `stack-link` (join a pull request to its stack with `gh stack`), `stack-tier` (the review-tier label), `stack-evidence` (publish screenshots to the `pq-evidence` branch for a description) and `stack-watch`.
A repository's own preview tooling gives each worktree its dev environment - supercast's `bin/preview-setup` and `.claude/launch.json`.
How the workflow was proved, and what is still open, is in `build-stack-spike.md`.

### Tests

```sh
test/run.sh
```

Every file under `test/` runs in a throwaway HOME (`test/sandbox.sh`), with stdin closed.

## Requirements

Neovim 0.12+, plus a few CLI tools the config shells out to. Install with Homebrew:

```sh
brew install neovim ghostty tree-sitter-cli ripgrep fd asdf gh jq
```

- `neovim` - editor.
- `ghostty` - terminal.
- `tree-sitter-cli` - required by `nvim-treesitter` (main branch) to build parsers. The plain `tree-sitter` formula is the library only.
- `ripgrep`, `fd` - used by Telescope for find/grep.
- `asdf` - manages Ruby and Node runtimes; Mason needs both to install LSP servers.
- `gh`, `jq` - the `/build-stack` scripts, with the `gh stack` extension (`gh extension install github/gh-stack`).

### asdf: set user-level defaults

Mason installs LSP servers via `gem` (Ruby) and `npm` (Node). If asdf has no active version, installs fail. Set user defaults once:

```sh
asdf install ruby 3.4.6
asdf install nodejs 22.17.0
asdf set -u ruby 3.4.6
asdf set -u nodejs 22.17.0
```

## Install

Sync this repo into `~/.config`, link the Claude Code skills, and install fonts:

```sh
./install.sh
```

`install.sh` rsyncs each `.config/<name>` into `~/.config/<name>`, copies fonts into `~/Library/Fonts` (macOS) or `~/.local/share/fonts` (Linux).
It links each skill under `.claude/skills` into `~/.claude/skills` (or `$CLAUDE_CONFIG_DIR/skills`), so the checkout it runs from stays the skill's source and an edit here is live in every project without a reinstall.
Run it from the main checkout, not a worktree, since the links point at wherever it runs from.
Only links are ever replaced: a real directory in the way is left alone with a warning, and a link into this repo whose skill is gone is pruned, while skills installed other ways are untouched.

## First-time Neovim setup

On first launch, lazy.nvim bootstraps itself and pulls plugins. After that:

1. `:Lazy sync` - install/update all plugins.
2. `:TSUpdate` - build Treesitter parsers.
3. `:Mason` - verify LSP servers installed (`lua_ls`, `ruby_lsp`, `stimulus_ls`, `herb_ls`, `tailwindcss`). Check `:MasonLog` if anything fails.

## Pulling local changes back into the repo

`import.sh` does the reverse of `install.sh` - pulls configs from `~/.config` and fonts back into the repo, but only for the files already tracked here (it never expands the managed set).
Skills need no import: they are links into this repo, so an edit made through `~/.claude/skills` already lands here.

```sh
./import.sh
```

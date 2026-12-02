# dotfiles

## About

Personal dotfiles for macOS. Manages:

- `~/.config/nvim` - Neovim config.
- `~/.config/ghostty` - Ghostty terminal config.
- `~/.config/tmux` - tmux config (Rose Pine theme; splits inherit the pane's directory).
- `~/.config/herdr` - Herdr config: the theme and the `prefix+t` worktree keybinding. Only `config.toml` is tracked; Herdr's sockets, logs, session state and session snapshots are excluded from sync.
- `~/.local/bin/wt` - worktree workflow backend: creates an isolated worktree (its own database, redis db, url and port) through Herdr, provisions it, and starts the dev server + Claude on it. Project-agnostic; the per-project steps live in profiles.
- `~/.config/wt/profiles/<repo>.sh` - per-project provisioning + dev-server steps for `wt` (e.g. `supercast.sh`, `supercast-ios.sh`, `supercast-android.sh`).
- `~/.local/bin/pq` - plan queue: holds Claude Code plans and runs them as unattended implementer sessions, one worktree each, via `wt`.
- `~/.claude/settings.json` - Claude Code settings. Agent status now comes from Herdr's built-in Claude integration (`herdr integration install claude`), which installs a `SessionStart` hook. Git-tracked for reference but applied manually - `install.sh` does not touch it, or anything else in `~/.claude` but the skills below.
- `~/.claude/skills/design-review` - the `/design-review` skill: an independent review of a built UI against its design, run by `pq` on every pull request built from a design that draws a screen, and usable on its own. Linked by `install.sh`, as every skill under `.claude/skills` is.
- `~/.claude/skills/{pq-planning,feature-plan,bug-plan,tweak-plan}` - the planning skills: `/feature-plan`, `/bug-plan` and `/tweak-plan` plan in the desktop app's Code tab as a Claude Doc; `pq-planning` is shared and hidden from the slash menu. Linked by `install.sh`.
- `~/.claude/skills/{build-stack,watch-stack}` - building a plan as one GitHub stack from the desktop app: `/build-stack <plan doc>` (only Tom can start it) writes the plan files and manifest from the doc, builds each row in a fresh subagent with independent code, security and design reviews, links and readies the stack, then watches it for Tom's comments, failed CI and conflicts; `/watch-stack <series>` starts that watch again after a restart. Results of the spike that proved it are in `build-stack-spike.md`. Linked by `install.sh`.
- `AGENTS.md` - global agent instructions, read by Claude Code via the `~/.claude/CLAUDE.md` symlink (mirrors `~/AGENTS.md`). Git-tracked for reference but applied manually - the sync scripts don't touch it.
- Hack Nerd Font.

This repo keeps my personal configuration files - shell, editor, and tool configs - under version control, so the setup can be tracked over time and reused across machines.

### Worktree workflow (Herdr)

Agent work runs inside [Herdr](https://herdr.dev), a terminal workspace manager for AI coding agents.
Herdr provides, as first-class features, the two things this repo previously hand-built in tmux:

**Claude session status.**
`herdr integration install claude` wires a `SessionStart` hook that reports each Claude session (and its transcript) to Herdr, which then tracks every agent as working / blocked / idle in its sidebar.
This replaces the old `claude-tmux-signal` + window-glyph machinery (now removed).
Because Herdr owns the pane-to-agent binding itself, rather than inferring the window from `$TMUX_PANE` and racing on tmux options, it does not suffer the flakiness the tmux version had.
The trade-off: status is shown only for agents running inside a Herdr pane.

**Worktrees with full isolation.**
`wt` (bound to `prefix+t` in `~/.config/herdr/config.toml`) creates a worktree through Herdr and runs it isolated, so several branches can be developed and tested at the same time.
`wt new <name>` forks a branch off the up-to-date default branch, opens it as a Herdr workspace, provisions it, then starts Claude in the workspace's main pane and the dev server in its own `dev` tab.

Isolation is per project, described by a *profile*.
`wt` itself is project-agnostic: it resolves the branch, allocates a free port and redis db indexes, and calls the profile's steps.
The redis pool is sized by redis itself: every index from 1 up to the last database the running server has (`CONFIG GET databases`), except db 0, the canonical dev db, and any index the profile reserves with `WT_REDIS_RESERVED`.
With `databases 64` (see Requirements) and supercast's two indexes per worktree, that is room for 31 supercast worktrees; with redis's default 16 it would be 7.
When one has run out, `wt new` stops before Herdr creates anything and exits 75, so a caller can tell a full pool from a failure.
`wt ls` shows what holds them, and `wt gc --settled` reclaims the worktrees whose pull requests have merged or closed.
A repo's profile is `~/.config/wt/profiles/<repo>.sh`, tracked here.
A profile declares which resources to allocate and defines `wt_provision`, `wt_dev`, `wt_open`, and `wt_teardown`.
A repo with no profile still gets a worktree + Claude - it just has no dev server.

For `supercast` (`~/.config/wt/profiles/supercast.sh`) each worktree gets:

- its own postgres database - a logical copy of `supercast-web_development`, so migrations and data changes never touch the shared dev db or the other worktrees;
- its own **test** database, so `wt test bundle exec rspec` never shares `supercast-web_test` with another worktree - see "Running tests in a worktree" below;
- its own redis db index, so Sidekiq queues don't collide;
- its own **test** redis db index, so a spec run never shares a redis database with another worktree's;
- its own puma-dev url `https://<name>.test` on its own port.

So `wt new premier-video` and `wt new spotify-reconcile` can run side by side, each serving its own url against its own database, with no handoff between them.
The app needs no changes for this: its `database.yml`, `sidekiq.rb`, and `development.rb`/`session_store.rb` already honor `DATABASE_URL` / `REDIS_URL` / `LOCAL_DOMAIN`, and `config.hosts.clear` allows any `*.test` host.
The profile injects the port by generating a per-worktree Procfile (the tracked `Procfile.dev` pins the web port to 3000), written outside the repo so the checkout stays clean.
Provisioning also restarts puma-dev whenever a slug's port actually moves, because puma-dev reads `~/.puma-dev/<slug>` only once per hostname and then caches that proxy for the life of the daemon - nothing short of a restart evicts it, so a moved port otherwise leaves the url 502ing against a dead port while the dev server runs happily on the new one.

The worktree's database keeps up with the branch's migrations.
Provisioning migrates the fresh copy once, and every dev boot - `wt dev`, which `wt restart` and `wt open`'s autostart both run - applies whatever has become pending since, before foreman starts.
Without that, a worktree whose branch was rebased onto a master that had gained a migration came back from a restart serving `ActiveRecord::PendingMigrationError` on every page, with its sidekiq jobs failing on `PG::UndefinedColumn`.
The check is one psql query against `schema_migrations` beside a listing of `db/migrate`, so a boot with nothing pending boots no Rails and stays fast.
When something is pending the boot says what it migrated in one line, and that migrate spends part of the 60 seconds (`WT_DEV_WAIT`) `wt restart` and `wt open` wait for the port.
A migration that fails does not keep the server down: the dev pane shows its error, loudly, and the server starts anyway, so the app shows the pending migration where you are already looking.
Fix the migration and `wt restart`, and the boot migrates again.

Every `db:migrate` re-dumps `db/schema.rb` in this machine's postgres dialect (see `WT_REGENERATED` under "Reclaiming resources"), so both of these migrates put the committed file back, byte for byte, when the re-dump can only be that noise.
That is when `schema.rb` was clean and every pending migration is, unchanged, one the default branch already has - so the committed `schema.rb` already describes it.
They skip the annotate gem's model re-annotation then too, for the same reason.
A `schema.rb` the branch had already changed, or a pending migration that is new on the branch, edited or not yet committed, keeps whatever its migrate dumped, since that may be the only record of the schema change.
A `wt run bin/rails db:migrate` by hand still leaves the re-dump, so letting the boot do it is the cleaner fix.

For the two mobile repos (`~/.config/wt/profiles/supercast-ios.sh`, `supercast-android.sh`) there is nothing to isolate per worktree, because both apps build a fixed bundle id/applicationId - a second install on the same device just replaces the first.
So instead of per-worktree isolation, each profile targets the one shared simulator or emulator, and the last `wt open` wins: it builds that worktree's branch, installs it, and launches it, so "look at this branch on a device" is a single command, and rerunning it is the reload.
There is no *device* lifecycle tied to a worktree, so neither profile ever creates or removes a simulator/emulator on `wt new`/`wt rm`.
supercast-android has nothing else to reclaim either, so it defines no `wt_teardown`/`wt_sweep` at all; supercast-ios still builds into a per-worktree DerivedData directory, so it keeps both, purely to free that disk space.
Since there's no bundler or watcher to keep running, the dev tab for a mobile worktree is instead a stream of that app's device logs, which keeps working across every later `wt open`.
Both apps are thin Hotwire native shells that point at the canonical `https://app.supercast.test`, not at a per-worktree backend, so the canonical Rails app needs to actually be running for either to show real content - `wt open` warns, but does not fail, when it isn't.

Commands:

```
wt new [name]        create/open an isolated worktree, provision, start dev + Claude
wt dev  <path>       run a worktree's dev server (this is the dev pane's command),
                     applying any pending migrations to its database first
wt restart [path]    restart the worktree's dev server in its dev tab, and wait for it -
                     after a new gem, an initializer, anything a running stack misses;
                     it also starts a server that was stopped, waits out a
                     provisioning still running there rather than kill it, and
                     refuses a worktree whose provisioning failed or was stopped
wt stop [path]       stop the worktree's dev server and close its dev tab, keeping
                     everything else - worktree, databases, port, redis indexes;
                     wt open or wt restart starts it again
wt run  [cmd...]     run a command with the worktree's isolated env loaded
wt test [cmd...]     the same, with RAILS_ENV=test, so the command gets the
                     worktree's own test database rather than its dev copy
wt open [subdomain]  open this worktree's dev url in the browser, starting the
                     dev server first if nothing is serving it yet, or hand the
                     command to the profile's own open action (build, install
                     and launch on a device) when it defines one instead of a url;
                     its arguments are the profile's: supercast takes a subdomain
                     to open its login on, with the seed admin pre-filled (the
                     example podcast by default, or app, or another podcast's
                     own), and the mobile profiles take
                     --launch-only/-l to skip the build and just relaunch;
                     run from anywhere but inside a worktree, it asks which
                     worktree (of any repo) with a gum filter, then carries on
wt provision [path]  re-run provisioning for a worktree (resets its databases);
                     the path is recorded absolute, so `wt provision .` is fine
wt rm  [-y] [name]   tear a worktree down (drop db, free port, remove worktree);
                     one holding work that is not pushed is refused under -y
wt ls                list worktrees with their port, age, agent, pull request and
                     url, fitted to the terminal (the url goes first, never cut)
wt gc                reclaim resources from worktrees removed outside wt rm
```

#### Running tests in a worktree

`wt test <cmd>` is `wt run` with `RAILS_ENV=test`, and it exists because that one variable decides which database a spec run destroys.

`supercast/config/database.yml`'s `test:` entry carries both `url:` (reading `DATABASE_URL`) and an explicit `database: supercast-web_test`, and ActiveRecord merges the url *on top of* the yaml - so `DATABASE_URL` wins in every environment, not just development.
That left two wrong answers and no right one.
`wt run bundle exec rspec` handed the suite the worktree's **dev** database, so it loaded schema over the data that worktree's own dev server was serving.
A bare `bundle exec rspec` set nothing at all and fell through to the single machine-wide `supercast-web_test` - which is where `PG::ObjectInUse`, `PendingMigrationError` re-appearing seconds after migrations applied cleanly, and truncation deadlocks in specs belonging to a completely different branch all came from.

So each worktree now provisions a second database, and `wt test` is what points `DATABASE_URL` at it.
Use `wt test` for anything running under `RAILS_ENV=test`, and plain `wt run` for everything else - `bin/rails console`, `runner`, `db:migrate` - which still wants the dev copy.

The test database keeps up with the branch's migrations by itself, so the dev boot leaves it alone.
`spec/rails_helper.rb` calls `ActiveRecord::Migration.maintain_test_schema!`, which reloads it from `db/schema.rb` whenever that file differs from the one it last loaded, under `wt test` and a bare `bundle exec rspec` alike.
A `schema.rb` the boot put back is the default branch's, which already describes the migration it applied.

`wt test` leaves the domain to the test suite.
The dev server needs `domain` and `LOCAL_DOMAIN` set to the worktree's own host, but the suite has its own (`application.yml`'s `test: domain: lvh.me`), and figaro will not override a key already in the environment - so exporting the worktree's under `wt test` scoped the test session cookie to `<slug>.test`, rack-test dropped it on every request to `x.lvh.me`, and seven specs failed there and nowhere else.
Agents re-proved those same seven in session after session; under `wt test` they now pass, and a `wt test` inherited from a shell that already has the two set unsets them.

A bare `bundle exec rspec` gets the same, without going through `wt` at all.
Of 160 spec runs in the implementer transcripts, 36 were bare and another 32 set `DATABASE_URL` by hand; the bare ones landed on the shared `supercast-web_test`.
Provisioning now writes a `.rspec` into the worktree, which supercast gitignores, and RSpec reads that file through ERB before it loads anything - so the ruby in it sets the same environment first.
A `DATABASE_URL` set on purpose is kept; an unset one, or the worktree's dev database inherited from a `wt run` shell, is replaced.
The file is rewritten on every dev boot, so a worktree made before it existed gets one on its next `wt restart`.
A `.rspec` without wt's marker line is someone else's and is left alone, and none is written where git would not ignore it, since a dirty worktree is one `wt rm` refuses.

The test **redis** database is the worktree's own as well.
supercast's `config/initializers/redis.rb` gives every spec process its own `Redis::Namespace` (`test:<pid>:<scope>`) with `deprecations: true`, so a command that would escape it, `flushdb` included, raises rather than running, and `spec/rails_helper.rb` clears only that namespace between examples.
That already keeps two concurrent runs out of each other's keys; what it shared was the database underneath, db 15, for every worktree and the canonical checkout alike.
supercast now reads that index from `REDIS_TEST_DB`, falling back to 15, and the profile allocates each worktree a second index (`WT_REDIS_TEST`) for it.
`wt test` exports it, and the `.rspec` sets it for a bare `bundle exec rspec` when nothing else has.
The canonical checkout sets nothing and keeps 15, which is why the profile reserves 15 (`WT_REDIS_RESERVED="15"`) and wt never hands it to a worktree.
A worktree made before this has no test index yet and falls back to 15 too, until its next dev boot (`wt restart`, or `wt open` starting a stopped server) or `wt provision` allocates it one.
`wt rm` flushes both indexes, so the next worktree handed either starts empty.

`wt new` layers things on top of "prepare a worktree", and two of them can be dropped so the command can be driven by a script rather than by `prefix+t`:

```
--no-agent   don't start Claude in the root pane
--no-focus   leave focus where it is
--base REF   fork a new branch off REF rather than the default branch
--json       print the worktree's facts (path, pane ids, port, url) to stdout
```

Human-facing output always goes to stderr, so `--json` leaves stdout clean for a caller to parse.

The dev server always comes with it, and `pq` dispatches with it on.
`pq` used to pass a `--no-dev` flag, because a batch running overnight would otherwise hold a foreman stack per task behind agents that never opened a browser - but batches no longer run overnight, most of the work is visual, and the delivery contract (see "Delivering a reviewable pull request" below) has every implementer verify each screen it touches in the browser and screenshot it.
An agent with no running app cannot do that, so the server is part of what dispatch provides.
It is also only needed until then: once the pull request is marked ready, `pq` stops it with `wt stop` (see "Stopping the dev server at ready" below), so a queue of pull requests waiting on review does not keep a foreman stack per worktree running.
`wt open`'s own autostart stays, for a server that has died or been stopped by the time you come to look: it starts the server itself when nothing is serving that port, waits for it to bind, and then opens the browser.

It declines in every case where starting one would be wrong: outside Herdr there is no pane to start it in, a profile with no `wt_dev` has no server, and a profile that allocates no port gives nothing to probe (which is what leaves the two mobile profiles alone).
The gate that matters most is an existing `dev` tab, because "nothing is listening" stays true for the whole time a foreman stack is binding.
Without it a second `wt open` inside the boot window would start a second stack: two `yarn build --watch` writing one output directory, and two sidekiq on one redis index.
That window is easy to land in, since `wt new` makes the tab and opens no browser of its own, so `wt open` is the natural next keystroke.
So an existing tab is waited for rather than warned about, on the same bounded budget: a tab still binding and a tab whose server died look identical from outside, and waiting is the only way to tell them apart.
Either way the browser opens at the end, and a server that never came up is named against the tab holding the error rather than allowed to fail the command.

### Plan queue (`pq`)

`pq` is a queue of Claude Code plans waiting to be run as implementer sessions, built on top of `wt` but separable from it.
The split it exists to make: one long-lived session, in plan mode, does the thinking and produces a plan that has already answered every question; `pq` then runs those plans later, unattended, several at a time, as cheap implementer sessions that only have to execute.

A task is a directory, and the directory it sits in is its state - `new/`, `queue/`, `running/`, `done/`, `archive/` under `~/.local/state/pq`.
Every transition is a `mv`, which is atomic within a filesystem, so two dispatchers cannot claim the same task.
Each task holds an immutable `plan.md` (a settings header prepended to whatever Claude Code wrote) and a `state.env` of runtime facts, so an agent can re-read its plan at any point and never see it change underneath it.

`pq add`, at a terminal, lists the plans in `~/.claude/plans` - newest first, searchable by typing - and lets you pick one rather than silently guessing.
It asks the few things that need you, puts the task in `new/`, and is done; see "Picking a plan" below.
The next tick then asks Haiku for a branch name and a one-line statement of intent (Claude Code auto-names plan files, so the filename is never a usable branch), and refuses a branch that is already spoken for - `wt new` checks out an existing branch rather than failing, so two tasks sharing a name would quietly land in the same worktree.
Spoken for means any task `pq` has ever run under that name, archived ones included, a branch git knows of, or a name that has ever had a pull request: the forge answers by branch *name*, so a task reusing one would inherit its predecessor's pull requests.
When the name Haiku chose is taken, it is asked once more with that name to avoid; see "Naming" below for what happens when that fails too.

Each task records its own project, so one queue serves all of them.
The project is wherever you were standing when you added the plan, resolved to the main checkout so adding from inside a worktree still queues against the repo the new worktree gets forked from.
Dispatch runs `wt new` in that repo, which picks up its profile, and everything downstream is per-task from there - `pq ls` grows a `PROJECT` column as soon as the queue holds more than one.
Branch *lookups* are keyed on the repo as well as the name, but a task's slug is a single global namespace, so two live tasks can never share a branch leaf even across two different projects - `tom/fix-timezone` cannot be queued in both at once.

```
pq add                   pick a plan not yet added and add it; asks model, effort, what to build on and, for a design plan, the design file;
                         reads the plan's Kind:, Review:, Budget:, Model:, Effort: and Hold: lines - the next tick names it
pq after <task>          what a task builds on or waits for, and where that stands
pq after <task> T        set it, for a task still in queue/ - replacing any it had
pq after <task> --clear  drop it
pq submit <manifest>     queue a planning session's whole series, in order, from its manifest (what `/queue` runs); asks nothing
pq release <task>        let a held task go - one whose plan says `Hold: <reason>` - and say what it still waits for
pq ls [--all] [--json]   every task, its state, what it is waiting on, and what it has cost
pq tick [--dry-run]      free finished slots, then fill them from the queue
pq run                   tick every two minutes until you stop it
pq cap [N]               how many may run at once; 0 pauses
pq rm <task>             drop a task (never touches a worktree or a branch)
pq evidence [task]       publish a task's screenshots to the pq-evidence branch; prints the markdown to paste
```

The fourteen-digit prefix on a task directory is a UTC timestamp and nothing else, and a task's directory is renamed as it moves between states, so commands take the task's slug, or any unique prefix of it.

#### Planning in the desktop app

Tom starts the skill that fits the work in the Code tab, on the repo: `/feature-plan` for a significant feature, `/bug-plan` for a bug fix, `/tweak-plan` for a small change.
Each investigates, interviews him, and writes the plan as a Claude Doc (with design artifacts as needed) he corrects by commenting.
None of them ever builds: `/build-stack <the doc's link>` does, in a new Code session with a worktree, and only he can start it.
It writes the series' plan files and a manifest from the doc, then builds them as one GitHub stack in that session, without `pq`.
`pq submit <manifest>` still queues the same manifest into `pq` instead: it asks nothing, needs no terminal, and prints what it queued, or every error it found.

```json
{
  "title": "Account takeover containment",
  "after": "/Users/tom/.claude/plans/an-earlier-plan.md",
  "queue": ["/Users/tom/.claude/plans/sec-1-first.md", "/Users/tom/.claude/plans/sec-2-second.md"],
  "notes": ["/Users/tom/.claude/plans/sec-runbook.md"]
}
```

`queue` is the line, in order, each entry building on the one before it exactly as the wizard's "build on which?" would decide: a stack in the same repo, a wait for merge across repos or after a design task.
`after` is optional: the source plan of an existing task whose pull request has not settled and that nothing builds on yet, which the first entry builds on.
It is read only while nothing from the series has been queued.
`notes` are runbooks and the like: never queued, and hidden from `pq add`'s picker, like every `queue` path.
A single-pull-request plan is a manifest of one.

Each entry's own lines say the rest: `Review:`, `Model:` and `Effort:` are required, `Budget:`, `Kind: design`, `Design file:` and `Hold:` as for `pq add`, and `Repo: <absolute path of its main checkout>` for a plan in another repository (otherwise the repo `pq submit` runs in).
Every problem is found before anything is queued, and any one queues nothing.

The series is identified by the manifest's path, and `$PQ_HOME/series/<id>/queued` remembers what was queued from it.
Submitting the same manifest with entries appended queues only the new ones, the first on the last earlier task still around; an entry already added by `pq add` is adopted, not queued twice; and one removed with `pq rm` is not queued again.
The tasks land in `new/` as `pq add` would leave them, and the next tick names and dispatches them.

#### Picking a plan

`pq add` takes no arguments: it asks.
Its questions are gum's (`brew install gum`), and `pq add` and `pq rm` are the only commands that need it - `ls`, `tick`, `run`, `cap` and `evidence` stay free of it, so scripts and agents never meet a prompt.

At a terminal it opens a fuzzy-searchable list of the plans in `~/.claude/plans`, newest first, each with its age and its title - the first `# H1` in the file, since Claude Code names the file itself from your opening prompt and that name is rarely what the plan is actually about.
"Newest" means whichever is newer, mtime or birth time, so a plan edited this morning outranks one merely created today, and a plan restored by `cp -p`, `rsync -a`, or a git checkout doesn't fall to the bottom on a stale mtime.
A plan a task was already added from is left out, so the same plan is never queued twice.
That holds whatever became of the task - queued, running, done or archived - and `pq rm` of the task is what makes its plan addable again.
When every plan has been added, `pq add` says so and asks nothing.
The list is read before the wizard and checked once more just before the task is written, so if a second `pq add` takes the same plan while you are still answering, whichever finishes last stops without adding anything.
Type a word from what the plan was about to narrow the list, then Enter.

The chosen plan opens in a pager to read (`q` or Esc closes it), and then it asks `use this plan?`.
Declining returns to the list rather than aborting the whole command, and Esc at the list quits - twice, since the first only leaves the search box.
Once you confirm, it asks the things that actually shape how a task runs:

- which model should run it - `sonnet`, `opus` or `fable`, starting on `sonnet`;
- what effort - `low`, `medium`, `high`, `xhigh` or `max`, starting on `medium`;
- when the plan was built from a design but names no file that exists, the design file, from a file picker that starts in `~/.claude/plans/designs` - Esc goes without it, loudly;
- which task it builds on - `build on which? Enter picks`, one pick.

That last question is a single choice, because a task has one dependency and plans come as a series in a single line (see "Building on another task" below).
Its first row is `nothing - start from <default branch>`, and the cursor starts there, so Enter never stacks a task by accident.
The candidates follow, newest first, so a chain's previous link is one row down.
A task in the same repo reads `stack on it`: the new task starts as soon as that pull request is marked ready for review, forked from its branch, and joins its stack.
A task in another repo reads `<repo>: wait for its merge`, since a stack cannot cross repos.
A design task in the same repo reads `design: wait for its merge`: merging it is how its design is approved, and the new task then starts from the default branch, which holds its components (see "The design pull request" below).
A task in the same repo that something else already builds on is not offered at all: a stack is a single line, and GitHub only ever adds a pull request to its top.

Anything whose work has not landed can be picked: a task in `new/`, `queue/` or `running/`, and one in `done/` whose pull request has neither merged nor closed, since that is where a task sits while it is reviewed.
Only the verdict `pq` has already recorded is read, so the list costs no round trip to the forge.
The add closes by saying what it set: `on: <task> - starts when its pull request is ready for review`, `after: <task> (<repo>) - starts once it merges`, or `after: <task> (design) - starts from <default branch> once its pull request merges`.

The repo is the one you are standing in.
Outside any repo it asks which of the repos pq already knows.
Esc or Ctrl-C at any question stops the add, and nothing is written.

The last answer is the end of `pq add`: the task is written to `new/` and the command exits, so the herdr popup it runs in (`prefix+t`) closes at once.
Each tick first removes the small per-process files (`.base`, `.basefetch`, `.prall`, `.pr`, `.out`, `.rc`, `.afterjson`, `.ls`, `.after`, `.wtrm`, `.wtstop`, `.wterr` and `.add`, each suffixed with the pid) that a `pq` process killed mid-run left in `$PQ_HOME`; a live process's are never touched, and a `--dry-run` tick removes nothing.
Naming takes a Haiku call and, when the name turns out to be taken, git and forge lookups and a second call - seconds of spinner for an answer none of the questions depends on - so it is the tick's job instead.

#### Naming

Every tick starts by naming what is in `new/`, oldest first, before it fills a slot - so a task is dispatched on the same tick it is named, no later than one added straight to the queue would have been.
Until then it goes by its plan's title (`step-1-pr-01a-schema-models-and-deletion`), which is what `pq ls` shows and `pq rm` takes, and `pq ls` reads `naming` for it.
Naming reads the task's own copy of the plan, never the file it was copied from, so a plan edited or pruned since it was added is named for what was queued.
It writes the branch, intent and security verdict into the header and moves the task to `queue/` under the slug its branch reduces to, keeping its timestamp, so the queue is still in the order things were added.
The run log says `queued <slug> - <branch>`.

A plan that lands as a chain of pull requests is added one link at a time, about a minute apart - faster than a tick - so the link before is usually still in `new/` when the next one picks it.
A task with no name yet has no branch to build on, so it is held by its timestamp until the task building on it is named; `new/` is named oldest first, so both land on the same tick.
A task still unnamed holds the one building on it back with it, which reads `after <task>`.
One removed before it was ever named holds its dependent for good, since nothing can now say which branch it meant: `pq rm` warns as it removes it, and `pq ls` reads `blocker gone`.
`pq after` takes neither side of an unnamed task - it is a tick away from having a name.

What naming cannot get through is said once in the run log, not every tick.
The usage limit is waited out, and the task is named on the first tick after it lifts.
Anything else - a reply with no usable branch, a second name that is taken too, a name that would close a cycle of blockers - is a failed try, and after three in a row `pq` stops spending Haiku on it: `pq ls` reads `naming failed`, and it counts as needing you.

There is no unattended add: with no terminal to ask at, `pq add` stops rather than guessing which plan you meant.

`pq rm <task>` asks `remove task ...?` the same way, and with no terminal to ask at the answer is no.

#### Delivering a reviewable pull request

Two things about a `pq` pull request used to cost the most time to review.
It arrived as one blob - a thousand changed lines in a single commit, with a description that summarised rather than guided - so GitHub's commit-by-commit view was useless against it.
And visual work drifted from the design it had been planned against, because the implementer had only ever seen the plan's prose about that design.

So every task now carries a *delivery contract*, `<task>/contract.md`, and the dispatch prompt is reduced to a pointer: read the plan, read the contract, follow it to the letter, and never wait for input.
The contract is `pq`'s own template, written per task at dispatch rather than at add - so an improvement to it reaches every task still queued, while a running agent never sees its own contract change - and parameterised with the task's paths, its dev url and its design files.
Every path it hands out is the task's *stable* one, `$PQ_HOME/tasks/<name>`: a task's real directory moves from `running/` to `done/` the moment its pull request is reconciled, while the agent is still saving screenshots into it, and the first task run this way recreated the old path as a phantom task that `pq` then tried to resume.
The link follows the task through every transition, and it is the only path anything outside `pq` is ever told.
The repository's own conventions still apply on top; the contract says so.

It asks for four things.
**Commits are the unit of review**: one coherent, self-contained step per commit, in the order a reader should meet them, each message saying what and why; a mechanical change is its own commit and says so; a non-mechanical commit over about 300 lines is split; never one squashed commit at the end.
A draft's history is the agent's to rewrite; once the pull request is ready it is only ever rebased onto its base, when `pq` asks or when it conflicts, never restructured.
A rewritten branch is pushed with `--force-with-lease --force-if-includes`, never `--force`: GitHub rebases branches in a stack on its own - after a pull request below merges, and on Rebase stack - and after a `git fetch` a plain lease overwrites such a rewrite without a word, where `--force-if-includes` refuses it.
A rejected push is synced with `git pull --rebase --autostash origin <branch>` and pushed again, and a moved base is always rebased in, never merged, because a stacked pull request needs a linear history to merge.
These hold for every task, stacked or not: any ready pull request can become the bottom of a stack the moment a task building on it opens its own.
For the same reason every prompt `pq` sends about a pull request - the review follow-up and each watch prompt - opens with that same `git pull --rebase --autostash`, which is a no-op on a branch nobody rewrote.
**Verification in the browser**: the app is served at the worktree's own url from its `dev` tab, and the implementer walks every path the change touches, captures each screen before and after with `chrome-devtools-axi`, and is told to fix anything that looks off even when the plan did not name it.
The width is set with `emulate --viewport "390x844x1"` (or `1440x900x1`), never `resize`, which quietly clamps the width to the window's and so produced "390px" screenshots that were not.
**Design fidelity**, when the task carries design files: open each in the browser, screenshot the target artboard at its native width, build to it, then screenshot the implementation at the same width and state and compare side by side - layout, spacing, sizes, colour, type, radius, icons, copy, and every state the artboard shows - until nothing differs or a difference is deliberate and recorded.
**A short draft pull request**: `pq evidence` publishes the screenshots, and the pull request opens as a draft in a fixed shape.
The intent line comes first, then `## Needs you` - at most three bullets: declined findings, paths not verified, deliberate design deviations, a migration or a flag to know about - or `Nothing`.
Then `## Screens`, the screenshots, which are the main content, opened by the design's claude.ai link for a task built from a design.
The review guide - the commits in reading order, one line each, and where the risk is - sits collapsed in a `<details>` block, since the commit messages already carry it and it is there for whoever wants it.
The visible prose is held to about 150 words.
Descriptions used to run to four to sixteen thousand characters, often more reading than the app code they described, while the screenshots were the part that got looked at.
The screenshots go side by side in two-column tables, never stacked in one long column: `| Before | After |` with a row per width, `| 1440 | 390 |` for a new screen, and `| Design | Implemented |` for the pairs of a task built from a design.
A design pull request pairs `| Design | Built |` instead, and a task built on one `| Preview | Implemented |` (see "The design pull request" below).
No task writes a design-fidelity table any more: the pairs in `## Screens` show it, and only the deliberate deviations are written down, in `## Needs you`.
Exactly one pull request, from the task's own branch, since that is the only one `pq` reviews and watches; and no `/code-review` of the implementer's own, since `pq`'s independent one stands in for whatever the repository's conventions ask for.
The top line of the description, which ends in `<!-- pq:tier -->`, is `pq`'s (see "The review tier" below), and the contract says to leave it alone.
Once the pull request is ready, `pq` stops the worktree's dev server, and the contract says `wt restart` brings it back for anything that needs the app again.

Anything about `pq` itself that got in the implementer's way goes in the pull request, in a collapsed `<details><summary>pq</summary>` block at the bottom, and never in its memory - a note saved there outlives the fix, and one telling agents to `rm -rf` a stray task directory outlived the fix that made it unnecessary by a week.

The pull request stays a draft until the review gate below has run and the implementer has answered it.
An agent that gets stuck, or finds the plan does not fit, commits what it has and opens a draft whose title begins with `STUCK:` - the gate leaves those alone, and `pq ls` reads the chain behind one as stalled.

#### Designs travel with the task

A plan written from a design describes the design in prose, and an implementer that only ever sees the prose builds to its memory of a picture it never saw - one pull request's own description admitted as much.
So the file travels with the task.

The design is drawn in the planning session itself, as an Artifact - Claude Design is part of Claude Code now, so there is no design file to go and fetch.
The rule in `AGENTS.md` has the session ask the questions that shape the screens first, then draw the design in a background fork while the rest of the interview goes on.
The fork writes the page to `~/.claude/plans/designs/<Name>.dc.html` and publishes it privately from that path, so the file stays the artifact's source and every republish keeps the link.
The plan cites both on their own lines - `Design file: /Users/...` and `Design artifact: https://claude.ai/artifact/...` - so `pq add` finds them.
Step 4 of one-time purchases was the first series whose design was drawn in planning, though after the interview rather than during it.

Every absolute or `~`-prefixed path to a `.dc.html`, `.html`, `.png`, `.jpg`, `.jpeg` or `.pdf` that the plan's text mentions is picked up on its own; a mention that does not exist on disk is warned about by name, and a `.html.erb` or a `claude.ai` url is never mistaken for one.
The files are copied into `<task>/design/` inside the same staging step that writes `plan.md`, so a task lands with its design or not at all, and the `design:` header lists them - absent when there are none.
A plan that reads as built from a design (it cites a `.dc.html` or a `claude.ai` artifact link) with no file found gets one question at the wizard - the file, or Esc to go without, loudly.

The page claude.ai serves is not quite the file it was published from: the host wraps it in a document of its own, a doctype and a small reset with a 14px system font, and the file carries none of that.
Opened raw from disk it renders in quirks mode at the browser's 16px default, so every line of text without a size of its own comes out bigger, and the whole board sits lower, than the page Tom reviewed.
So a design file with neither a doctype nor an `<html>` tag - exactly an artifact's source - is copied in wrapped in the host's own wrapper, and comes out byte for byte the page claude.ai serves; anything else is copied as it is.

Every `claude.ai` artifact link the plan mentions rides along in the `artifact:` header, written only beside `design:`, since a link with nothing in `design/` has nothing to stand beside.
The contract tells the implementer the link is not for it - the page is private, and its browser is a fresh Chrome that is not signed in to claude.ai - and to build only from the copies in `design/`, which it opens and compares against as below.
The link is for whoever reads the pull request: its `## Screens` section opens with it, so the result can be held up against the design as it was reviewed.

#### The design pull request

Pages built from an artifact copy always came out feeling under-designed.
The artifact is hand-drawn HTML, not the app's components, so every implementer translated it on its own, one page at a time, and none of them stopped to polish the components themselves.
So a series with screens now starts with a design pull request, and the design is approved as real components before any page is built from it.

The planning session writes that first plan with `Kind: design` and `Review: visual` on their own lines (`AGENTS.md` asks for both), and still draws the artifact during the interview and cites it in every plan of the series, as above.
`pq add` reads `Kind: design` by pattern, the way it reads `Review:`, into the header as `kind: design`, and asks nothing more; any other kind, or none, writes no `kind:` line at all.
A design plan that names no tier is `review: visual` rather than deep, and the add says where that came from.

A plan also says which model and effort its planner suggests, on lines of their own: `Model: sonnet | opus | fable` and `Effort: low | medium | high | xhigh | max`.
`pq add` reads them by pattern and starts each wizard question on them (then on `PQ_DEFAULT_MODEL` and `PQ_DEFAULT_EFFORT`), so Enter takes the suggestion; any other value is no suggestion.
A `Hold: <reason>` line says the plan must wait for something outside pq, such as a deploy.
`pq add` writes the reason to the task's `hold` file, fill skips the task, `pq ls` reads `held: <reason>` (counted into "needs you" once its dependency is met and the hold is all that stops it) and `--json` carries `hold`.
`pq release <task>` drops the hold, and says what the task still waits for, if anything.
It refuses a task that is not held or has already started.

Its contract replaces the design-fidelity section with one for building the design.
It asks for every artboard and every state the design shows - empty, loading, error, hover, each variant - built as the app's real components, reusing the ones it already has, each with a preview: in supercast a ViewComponent with its preview under `spec/components/previews`, browsed in Lookbook.
Nothing is wired: no routes, controllers, models, migrations, jobs or data changes, so there is no page with a before, and the agent verifies the previews instead of walking paths.
Every preview is screenshot at 1440 and 390 with `emulate --viewport` and goes in `## Screens` beside its artboard, `| Design | Built |`.
Then comes a polish pass before the pull request opens: every preview against its artboard again, and against two or three of the most polished screens the app already has near this feature, fixing spacing, type, colour, radius, states and copy until it reads as finished product rather than a wireframe.
Anything the design asked for that the existing component library could not do goes in `## Needs you`.

Tom approves the design by merging the pull request, and that merge is the only signal `pq` reads.
No label and no review approval triggers anything: Tom cannot approve his own pull requests, and he does not want labels as triggers; the review-tier labels stay display only.
The task built on a design waits for that merge and then forks from the default branch, which now holds the components (see "Building on another task" below), so the rest of the series stacks in a line from there as usual.

Its contract names the design pull request, which fill records at the claim (`PQ_DESIGN_PR`), and lists the previews it added, read from the pull request's files: anything under a `previews/` directory or named `*_preview.*`.
When the forge does not answer it names the pull request alone, with the command that lists its files.
The implementer opens those previews in its own dev server and compares each page against the preview of the same screen, at the same width and in the same state - the same CSS draws both, so they should match like for like - and pairs them `| Preview | Implemented |`.
The copy in `design/` is now the earlier draft the previews were built from, and where the two differ the previews win.
It uses the design's components as they are, and a page that truly needs one changed says why in `## Needs you`.

#### Evidence

Screenshots are what let a pull request be judged without checking it out, and a description can only show an image that has a url.
`pq evidence <task>` (or bare, from inside the task's worktree) publishes `<task>/evidence/*.{png,jpg,jpeg,gif,webp}` to one shared branch, `pq-evidence`, in the task's own repository under `<slug>/`, and prints one `![file](https://github.com/<owner>/<repo>/raw/pq-evidence/<slug>/<file>)` line per file on stdout - everything human goes to stderr, so the output pastes straight into the description.

It is all git plumbing against a temporary index in the worktree: nothing is checked out, the worktree's own index and tree are never touched, and the implementer's uncommitted work is not in the way.
Re-running replaces the slug's files rather than appending, so a second pass after a fix is idempotent, and a push rejected because another task published first is rebuilt on top of theirs, three times at most.

One branch for every task rather than one per task, so nothing accumulates in the branch list, and it is never deleted: a merged pull request's description keeps pointing at it, and a per-task branch reaped with its worktree would break the images in every merged pull request.
Neither the reap pass nor `wt rm` touches it.

#### Order

The queue is add-order, oldest first - a task's position is exactly when it was added, nothing more.
There is no number to slot between two tasks, and nothing to promote or demote one later, because plans are added in the order they should run - so there was never anything to insert between them, or any position to correct.
The fourteen-digit prefix is a fixed-width UTC timestamp, which is what makes bash's own glob order agree with numeric order - `pq ls` and the queue's actual dispatch order are the same order.

#### Building on another task

Some work is several pull requests where the second needs the first's code - a screen on top of the model it reads, say.
A dependency used to wait for a merge: the second task was not dispatched until the first's pull request had merged, so every link of a series waited on your review and merge before the next one even started, and you were the bottleneck of every series.
Now a task builds on another one in the same repo, on top of GitHub's native stacked pull requests: it starts as soon as that pull request is marked ready for review, forked from its branch, and joins its stack.

A task has at most one dependency, picked at the wizard or set later with `pq after B A` once both are queued, and its kind follows from where it lives and whether it is a design:

- **in the same repo, B builds on A** - B reads `on A` until A's pull request is marked ready (open, not a draft), and is then eligible; once A has merged, B is plainly met and starts from the default branch like any other task;
- **in another repo, B waits for A** - a stack cannot cross repos, so B is eligible once A's pull request has merged into A's repo's default branch, and reads `after A` until then;
- **A is a design task, B waits for A** - in the same repo too, because merging the design is how it is approved: B reads `design #N` in `pq ls` (`design A` before A has a pull request) until A merges, and is then met and starts from the default branch, which holds A's components (see "The design pull request" above).

The design wait is the cross-repo wait, not a mechanism of its own: the same predicate, the same `waiting` verdict, and nothing recorded at the claim but the design's pull request number for the contract.
A design task still takes exactly one dependent, like any task in a stack, because the series it opens is a single line.

A task B builds on is dispatched from A's branch: fill records the branch at the claim (`PQ_STACK_PARENT`), so a dispatch resumed on a later tick keeps it, and dispatch forks the worktree from `origin/<A's branch>` and records the exact commit it forked from (`PQ_STACK_FORK`).
B's own commits are the ones after that commit.
An A that merged between the claim and the fork is not built on: B forks from the default branch, which already holds it.
An A whose pull request was closed meanwhile is not built on either: the dispatch is refused, saying why, since forking from abandoned work helps nobody.
B's prompt and its contract tell it to open its pull request against A's branch (`gh pr create --draft --base <A's branch>`), what to do if A merged or was rebased before it got that far, and that GitHub may rewrite its branch on origin from then on.
Once B's pull request exists, the tick adds it to A's stack with the official extension, `gh stack link`, by pull request number only - a branch name would make it push the agent's unpushed work.
The first link of a series makes a stack of the pair (`gh stack link <A> <B>`); a later link goes through the stack's own number (`gh stack link <stack> <C>`), because the pair form refuses once the stack is longer than the pair.
Either form corrects a pull request opened against the wrong base.
Without the extension (`gh extension install github/gh-stack`), with stacks off for the repo, or after three failed tries, `pq` warns once and leaves a plain chained pull request: it still works, and only the stack map and GitHub's automatic restack are lost.
Both reviewers diff against the pull request's live base, so a stacked task is reviewed for its own layer only.

A stack is a single line - "Stacks can't include forks or branching structures" - so `pq` supports no fan-in and no fan-out: a task in the same repo that something already builds on is not offered at the wizard, and `pq after` refuses it ("<other> already builds on <A> - a stack is a single line, so build on <other> instead").
The planning rule in `AGENTS.md` keeps a series that way from the start: one plan file per pull request, each building only on the one before it.

A stacked pull request is merged from GitHub's merge box or with `gh stack merge <pr> --yes --squash`; `gh pr merge` refuses one ("must be merged using the asynchronous merge REST API").
Merging a layer lands every unmerged layer below it in one operation, and after a bottom layer merges GitHub retargets the next one to the trunk and force-pushes a rebased copy of every layer above, server-side.

The dependency lives in a third file, `after`, alongside `plan.md` and `state.env`: one line, `label<TAB>repo<TAB>branch`, with a fourth field, `design`, when A is a design task.
It is a resolved `(label, repo, branch)` triple, not a task reference - captured at the moment you pick it, so it survives `pq rm A`, survives A ageing out of `done/`, and survives a slug being reused.
The `design` field is captured the same way and for the same reason, from A's `kind:` header: at the wizard, at `pq after`, and, for a design still in `new/` when the next plan of its series picks it - the usual case, since a series is added a minute apart - when the task waiting on it is named.
That is also what makes a cross-repo wait work for free, and lets `pq after` name a branch that was never added to `pq` at all.

Merge state comes from the forge, never from git ancestry: a squash-merged branch's tip is not an ancestor of its default branch, so `git branch --merged` misses every real merge.
`pq` asks `gh` instead, and only trusts a `MERGED` pull request whose work is on its repo's default branch: merged into it, or merged into another branch with a merge commit that is on it.
That second arm is how a stack merged from its top lands: GitHub records each upper pull request as merged into the branch below it, not into the trunk, while its merge commit is plainly on the trunk - so exact matching would read it as unmerged and freeze the queue.
Merged into some other branch and nowhere near the default does not count.

`pq after <task>` answers "why has this not started": the state of the task that owns the branch and the state of its pull request, since either one can be the reason and the fix differs, and what that means for this kind - "waiting for #N to be marked ready", "ready - <task> builds on it", "merged - <task> starts from <default>", for a design "waiting for design #N to merge" and then "merged - <task> starts from <default>, which holds its components", or, for a wait across repos, the merge it is waiting on.
A dependency that has already merged is fine to set - `pq` says so rather than refusing.
Self-reference and cycles are rejected at the moment you try to create them.

Three situations short-circuit the ordinary wait and warn once, for either kind, because they read as healthy waiting until you look closer: a **dead** dependency (every pull request for it is closed), an **orphan** (nothing owns that branch, so nothing will ever open one), and a **stalled** chain (the owning task already reached `done` with only a draft PR open *and* its review gate settled - a stuck agent, not a chain in review; for a task that builds on it, the layer below is stuck in a draft).
That last qualification matters now that every pull request opens as a draft: a draft during the review gate is the gate working, and only a draft still open once the gate is over is a stalled chain.
None of the three auto-holds anything; fill already costs no slot on a blocked task, and `pq` does not re-order your work on its own judgement.

A stacked task forks from its parent's head, and the parent can then change in four ways, only two of which need anything from `pq`.
A parent that only gains commits - review fixes, CI fixes - needs nothing: the child's diff still shows only its own layer, and Rebase stack at merge time makes the stack linear.
A parent that is squash-merged with GitHub restacking the child needs nothing either: GitHub retargets the child to the default branch and force-pushes a rebased copy of it.
A parent that is rebased - a conflict fix, which about one ready pull request in five has needed so far - leaves the child's diff showing the parent's old commits, so `pq` asks the child's agent to move its own commits onto the parent's new head.
And a parent that merged while GitHub's restack failed or never ran leaves the child carrying the parent's old commits on top of the default branch: GitHub does not restack a child that is no longer linear on its parent, and cannot restack one that was never linked.
So `pq` asks the child's agent to move its own commits onto the default branch and aim its pull request there.

Which case it is comes from the heads as they are now - the child's, the parent's, the default branch's and the commit the child forked from - never from the parent's commit merely changing, since a Rebase stack press moves parent and child together and must not send a prompt up the stack.
A child that sits on its parent's head takes that head as its fork point from then on, which is what follows a Rebase stack press or a restack of its own.
A child whose parent has merged and whose own commits now sit on the default branch is the bottom of its stack, and from then on an ordinary pull request - once its pull request is aimed at the default branch.
GitHub retargets a child it linked within seconds; one it never linked, in a repo that keeps merged branches, would stay aimed at the merged parent's branch, where merging it lands nowhere, so after the same minute's wait `pq` aims it at the default branch itself (`gh pr edit --base`), and says so.
A parent closed without merging is handed to you at once - `parent closed` in `pq ls`, counted into "needs you", warned once - because whether the child still makes sense is a decision, not a rebase.
It clears if the parent reopens, or once you aim the child at the default branch yourself, which unstacks it.

The agent rebases its own layer with plain git, never `gh stack rebase` or `gh stack sync`, which rewrite every layer's branch, including the ones other agents are working in.
It is asked only once the same need has been seen on two ticks at least 60 seconds apart, because GitHub's own restack after a merge lands within seconds and `pq` must not race it.
It is asked the way the watch asks: only while idle, never on a dialog, and never while the watch or a reviewer has its turn.
An agent that is gone, one that comes back with the same need still there, or one that has had three tries at a need it has not resolved in between hands the restack to you instead: `pq ls` reads `restack`, counted into "needs you", and the tick warns once.
While the agent is on it, the row reads `restacking`.
Until the layer is back on its real base, or while its parent is closed and you have not decided, the review gate does not launch, so a reviewer only ever sees the layer's own commits, and the watch raises no conflict, since the restack is the fix - or, for a closed parent, a rebase onto abandoned work.
The head the agent was asked to move onto becomes the layer's fork point as soon as the layer sits on it, so a review fix the parent gains in the meantime reads as gained commits, not as another rebase.
Every open layer's branch, parent and default branch are fetched in one `git fetch` per repo each tick.
A restack cascades on its own: a child that moved is a rewritten parent for the layer above it, which a later tick sees and restacks in turn.

`pq tick` is one idempotent pass: reconcile, then fill.
Reconcile runs first so a task that shipped leaves the queue promptly - any pull request, in any state, means the work is out of `queue`'s hands.
Any pull request of the task's own, that is: only one opened after the task was claimed counts, for reconcile and for everything else that reads the task's pull request (the review gate, the teardown, the dependency predicate, `pq ls`).
A name reused from an old task used to read as "finished, #old merged" one tick after dispatch, and the teardown then removed a worktree whose agent was still working in it.
A dependency on a task still in the queue is judged the same way - nothing on the forge can be the work of a task nobody has claimed yet.
Leaving the queue and giving up the slot are separate things, though: see the cap below, which keeps counting a task whose agent is still working on its PR.
Fill claims a task by moving it to `running/` *before* calling `wt new`, because that call takes the better part of a minute and an unclaimed task is one a second tick would happily pick up too.
Each dispatch step records itself as it succeeds, so an interrupted tick is resumed rather than restarted - and resuming deliberately skips `wt new` when the pane is still there, since re-provisioning would drop the worktree's database.
A dispatch that fails is retried on the next tick, but only three times in a row: a repo that has moved or a branch `wt` cannot create never starts working on its own, so after the third the task is left for you - `failed` in `pq ls`, said once, no longer retried and no longer holding a slot - and `pq rm` drops it.
A prompt that waits on a dialog, a trust prompt say, is not a failure and is never counted.
Nor is a worktree `wt` has no room for: with every redis index held by a worktree, the task waits - `no room` in `pq ls`, said once, still holding its slot - and starts by itself once a worktree is freed, as one is when a pull request settles.
A lock keeps two ticks from both filling to cap: a symlink naming its owner's pid and that process's start time, created in one atomic step.
It used to be a directory with the pid written into it a moment later, so a tick arriving in that moment read the lock as stale and took it too; and a pid alone outlives its process, so a lock left behind across a reboot could name a pid someone else now had and block every tick.
`pq rm`, and the forms of `pq after` that change a task, take the lock too, and find the task again under it: an answer given about a queued task is not applied to one a tick has since claimed.

`pq tick --dry-run` shows what it would do and changes nothing.

`pq run` sits in a Herdr space and ticks on an interval, so it inherits the socket and you can watch it.
It prints a summary only when one differs from the last, so an idle night leaves a log of what changed rather than a line per interval.
The summary's `N waiting` counts the queued tasks that are not yet eligible - most of them now waiting for a pull request to be marked ready, not merged - and never one that builds on a pull request already ready.

The cap is **state, not an argument**: it lives in a file that is re-read at the top of every tick, so `pq cap 1` in the morning and `pq cap 4` at bedtime take effect on the next pass with no restart.
`pq cap 0` is the pause, which is why pausing needs no separate concept.
Caps are soft - lowering one never kills anything, it just starts nothing new until enough slots free up.
The default is 1, deliberately: a fresh machine should not start dispatching several unattended agents because nobody had said otherwise yet.

What the cap counts is **live agents, not directories**.
Those are the same number only while "has a pull request" means "has stopped working", and it does not: a Claude Code agent that opens a PR keeps going - answering review, fixing CI, pushing again - and never exits on its own.
So a task that reconcile has already moved to `done/` goes on spending its slot until its agent is actually finished, and `pq ls` marks it **wrapping up** while it does.
Counting only `running/` is what once ran six agents at a cap of 3, three fresh ones alongside three still wrapping up, and reported it as "3 running".

The release has to be a timer rather than an exit, because an agent that has genuinely finished sits idle indefinitely instead of exiting - so waiting for one to disappear would stall the queue outright rather than merely overshoot it.
Five minutes is that timer: once an agent has not been working for that long, its slot goes.
It governs the tasks whose PR is still open or in draft; a task whose PR has *settled* - merged or closed - gets torn down by the reap pass as soon as its agent stops, and a torn-down task releases its slot at once with no grace at all.
A settled task still holds its slot until then, exactly as an open one does: the teardown is waiting on that agent, so handing the slot away on the verdict alone would start a second agent beside one still running.
The grace applies to `idle` and to herdr's `done` alike, because both are per-turn rather than per-task: an agent that opens a PR and then goes back in to fix CI passes through them between every turn, and releasing on the first sighting would be the same bug in a subtler form.
A `blocked` agent - one on a permission prompt, say - holds its slot too, the same trade `running/` already makes, since it will resume rather than having finished.
That row reads as **permission** or **blocked** rather than "wrapping up", and counts into "needs you": it is holding a slot until you answer it.
An exited agent or a vanished workspace releases immediately, with no grace at all, and while herdr is unreachable the slot is held rather than guessed at.
A task whose review gate is in flight - waiting for the reviewer, or for the follow-up to be delivered - holds its slot with no clock at all, for the same reason a blocked one does: the implementer is idle because it is waiting, and it is about to be handed more work.
That hold is bounded by the gate's own bounds (see "The review gate" below), and ends the moment the follow-up is delivered, after which the ordinary grace applies.

Ctrl-C is a graceful shutdown: during the sleep it stops immediately, and during a tick it lets the work in flight finish first.
That needs a little care, because a terminal signals the whole foreground process group - so by default a `wt new` halfway through copying a database would die alongside the tick.
`pq` gives that child a process group of its own, which leaves the signal going only where it should: provisioning completes, the dispatch finishes, and then the loop exits.

A second Ctrl-C abandons the work in flight, killing that child too, so "force" does not leave a `wt new` running with nobody to record what it produced.
Either way nothing is lost - a task caught mid-dispatch keeps its claim without a launch record, which the next reconcile recognises and resumes.

#### Reading the agent's hooks

Every implementer is started with `--settings <task>/settings.json`, written once at dispatch, which carries its hooks and its status line (see "What a task costs" below), and each of those hooks overwrites `<task>/agent.json` with the agent's latest lifecycle event: `working` (a prompt was submitted, or a tool ran), `permission` (the dialog is up), `idle` (the turn ended) or `error` (the turn ended on an API error, with its type and first line).
Each tick reads that file for every dispatched agent, running and wrapping up alike, for the ways an unattended agent stops without exiting; `pq` never reads the screen.
`done/` is read as well as `running/` because that is where an unattended agent spends most of the night, answering review and fixing CI.
An agent with no `agent.json` - a task dispatched before this existed, or an agent you restarted by hand without `--settings` - gives `pq` no signal: no `permission`, no knocks, no nudges.
Herdr's own `blocked` and `idle` still show in `pq ls`.

A permission prompt is recorded as `permission` and deliberately left alone - that is the trade for running everything in auto mode - so `pq ls` separates the agents waiting on you from the ones that have simply stopped.
The hook that records it prints nothing, so it never answers the dialog.
`pq` never answers a dialog of any kind: the knocks below go through `herdr agent prompt`, which refuses a pane that is on one.

A pane id is only an id, and herdr handed workspace ids out again after a restart, so an id `pq` recorded can come to name a pane in somebody else's workspace.
A pane is only ever knocked on or prompted while Herdr places it inside the task's own worktree; otherwise it reads as missing, which is the truth about the task's own pane.
`wt` checks the same thing before it closes a workspace by a recorded id, since closing one is `worktree remove --force` on whatever it holds.

#### An agent that goes quiet

A prompt is not the only way an unattended agent stops.
One sat idle for 56 minutes and then 52 more with no pull request and nothing on screen asking for anything, until Tom asked "has this stalled?"; another sat 18 minutes on "Login expired · Please run /login" until he typed "continue", which was all it took.
Both are an idle agent, which the hooks record, so the same file covers them, for every agent that is not on a prompt.

A stretch is Herdr calling the pane idle **and** the agent's own record.
A turn that ended on an API error is knocked on with "Continue with what you were doing", then every five minutes, six times at most; a turn that ends in `idle` is the recovery, and resets the count.
The account's own limit (`rate_limit`, `billing_error`) is a hard stop that "Continue" cannot clear, so it is handed to you at once.
An agent in `running/` that stays idle for fifteen minutes with no pull request is nudged back to its contract instead: deliver it, or open a `STUCK:` draft saying what blocked it.
The fifteen minutes run from the later of the agent's latest record - whatever it was, since a turn interrupted with Esc never records a stop - and `pq`'s own last knock or nudge.
That happens three times at most, and the agent moving never buys it more - a nudged agent always moves a little and then stops again - since only its pull request ends the count.
An agent resting idle in `done/` is finished, not quiet, and is never nudged.
Past either bound it is handed to you: `pq ls` reads `error` or `quiet` while the pane is idle, counted into "needs you", and the tick warns once.

Both knocks go through `herdr agent prompt`, which refuses a pane that is on a dialog, so neither can answer one.
Neither holds up the queue: a regex over a terminal can be wrong, and a real account-wide failure - a login that will not refresh, the usage limit - shows itself at the next dispatch, which costs a worktree, and the cap bounds how many.

#### A prompt that was typed but never sent

`herdr agent prompt` pastes the text and then presses Enter, and it reports success once both are written, which does not prove the agent started a turn.
One task's whole dispatch prompt sat in Claude's input box with the Enter lost, the agent idle and four stacked tasks waiting behind it, for two and a half hours until Tom noticed.
Nothing could see it: the agent had never taken a turn, so no hook had written a record, and `pq ls` said `idle`, as it does for a healthy agent.

A prompt Claude did take always runs `UserPromptSubmit`, which stamps the agent's record.
So every prompt `pq` sends - the dispatch, knocks, nudges, review follow-ups, restacks, the watch - is stamped as it goes (`PQ_SENT_AT`), and a record stamped after it is the proof it was taken.
Until one shows up, a pane Herdr calls idle or done, whose record is not a permission prompt, gets Enter pressed on it a minute after the prompt, through `herdr agent send-keys`, and again a minute after each press, three times at most.
After that `pq ls` reads `unsent`, counted into "needs you", and the tick warns once.

Only Enter is pressed, never the text sent again, since a second copy would land behind the first in the same box.
Enter on an empty input box does nothing, so a wrong guess costs nothing; on a dialog it picks the default answer, so a pane that is blocked, working or unknown, or whose record is a permission prompt, is never pressed.
While a prompt is outstanding the knocks and nudges above hold off, since they would only land behind the text already waiting.

#### The usage limit

The account's limit is a monthly spend budget, and hitting it is a hard stop: there is no reset an hour or two out worth waiting for.
So `pq` does nothing clever about it.
It does not dismiss Claude Code's dialog, knock on the agent, read a reset time, or freeze the queue.
An agent that hits the limit stops like any other: on the dialog it reads as `blocked`, a running one left idle is nudged and then handed to you as `quiet`, and one wrapping up in `done/` simply sits.
It stays yours to set going again once the limit lifts.
The cap is what bounds the damage, since a task in `running/` holds its slot until it opens a pull request, so no more than the cap can be dispatched into the limit before fill stops on its own.

The headless sessions are the exception, because in `claude -p` the limit is not an error: the session exits 0 with the limit's one line as its whole reply.
A reply that is exactly one line and reads as the limit (`PQ_LIMIT_RE`) is caught before anything else is read off it.
Naming waits the limit out, saying so once, rather than reading that line as a reply that named nothing.
The reviewers are covered under "The review gate" below.

#### The review gate

Every pull request a task opens gets one independent review before the implementer may call it ready - run by `pq`, not asked of the agent.
The agent could run `/code-review` itself, and a repository's conventions often ask it to - supercast's CLAUDE.md wants one before every pull request, and one task was reviewed three times - but a review by the session that wrote the change is not independent.
So its contract says `pq`'s review stands in for the repository's and that it runs none of its own, and `pq` runs `claude -p "/code-review <level> --comment N"` itself, in the task's worktree, with the task's own directory opened to it so it can read the plan and the design files, and the skill posts its findings as inline review comments on the pull request.
`PQ_REVIEWER_MODEL` (default `opus`) is what it runs on, at `high`, passed both as the session's `--effort` and as the skill's own level argument.
It asks for every finding, `--max-findings all`, because the skill's default limit was the one that bound: 40 of 102 reviews posted exactly ten findings, and since reviews moved to `high` on 2026-10-02 only one has posted more, while the ones at ten led with access leaks and races and ran on into cleanups, so a correctness finding ranked eleventh was dropped.
The level sets the bar for a finding, and the skill may still apply a ceiling of its own (32 in some modes).
The skill remembers the choice, as it does the level, so an interactive `/code-review` reports every finding too until `--max-findings default` is typed there.
The order of that prompt is load-bearing, and was wrong for the gate's first few runs.
The skill reads the first non-flag token as the level and everything after it as the target, so sending the pull request first (`/code-review N <level> --comment`) meant the level was ignored - silently falling back to `codeReviewLastEffort` in `~/.claude.json`, the level last typed at an interactive prompt, which is what "Reusing xhigh effort (the level you typed last)" at the top of those transcripts was reporting - and the target became the string `N <level>` rather than the pull request number.
It read as harmless only because the level last typed on this machine happened to be `xhigh` as well, the level the gate ran at then.
Then `pq` prompts the implementer, through herdr's agent API, to read every comment and answer each - fix it, push, and mark its thread resolved, or reply on the thread with the reasoning for leaving it and leave it open - and to mark the draft ready with `gh pr ready`.
Resolving what was fixed and leaving open what was declined is what lets `pq` count the declined findings for the review tier; until this, no implementer resolved a thread at all.
Before marking it ready, the implementer makes one last pass over the description, editing it in place rather than adding to it: the intent, `## Needs you` and `## Screens` brought up to date with what the review changed, every declined finding linked from `## Needs you` with anything still unverified, screenshots the fixes made stale retaken, all within the same cap.
It used to put a `## Executive summary` on top instead, which repeated the body and made it longer; with the body this short, the final pass is all the summary it needs.
The body is edited through a file rather than retyped, so every section and image the draft opened with stays, and screenshots it left stacked are moved into tables.
Nobody reviews the review.
The point is that a second pair of eyes has been over the diff, and the first pair has had to answer them, before you read either.

It is a state ladder on the task, one step per tick, so a tick never blocks on it: `pending` once reconcile has seen the pull request, `running` while the reviewer is a background process of its own, `posted` when it has finished, `prompted` once the follow-up is with the implementer, and `ready` when the pull request stops being a draft.
The reviewer waits for the agent to go quiet first, and probes the pull request once before launching: a title beginning `STUCK:` is skipped outright (telling an agent that stopped for a reason to mark its work ready is the wrong instruction), and a single commit over 150 changed lines earns an extra clause in the follow-up asking for the branch to be restructured into small logical commits before it is marked ready.
`pq ls` reads `review due`, `reviewing 7m`, `reviewed`, `resolving`, then falls back to `wrapping up`, and the tick summary counts `N reviewing` - see "The security review" below for the words it adds.

The reviewer runs in the background rather than shielded, because a tick must never block for up to an hour: everything needed to collect it is on disk, so a `pq run` stopped with Ctrl-C leaves the reviewer alone and a later tick, from any `pq` process, finishes the job.
Liveness is the process group, not the pid, so a recycled pid is neither counted alive nor killed.
A pull request that settles mid-review has its reviewer killed before the reap pass closes the workspace it runs in, and `pq rm` kills one too.

Failure is loud, once, and falls back rather than blocking.
A reviewer that errors or runs past an hour is retried after ten minutes, up to `PQ_REVIEW_MAX_TRIES` launches (default 2), and then given up on; the implementer is then told the review did not happen and to review its own diff as a stranger would, fix, push, and mark the pull request ready anyway, and `pq ls` reads `review failed` until it does.
A reviewer that was refused `gh` and posted nothing is `denied` and never retried, since it cannot succeed until `PQ_REVIEW_TOOLS` changes - and it is reported the same way, on the first task it happens to.

A clean exit is not taken as a review, either: what decides is whether anything landed.
`pq` counts the pull request's top-level inline comments when the reviewer launches and again when it finishes, every page of them (the API pages at 30, which the count used to stop at), and a reviewer that exited cleanly with nothing new is `empty` - a failed try like any other.
When the review did land, the follow-up says how many comments to answer.
The one cost is a review that genuinely finds nothing, which posts nothing too: it is retried and then answered by the self-review fallback, where a clean pull request would have ended up anyway, and none of the reviews run so far was one.
The reviewer's reply is kept as `<task>/review.md` for that fallback to point at, since it may list findings GitHub refused inline - a file outside the diff, a line outside a hunk.
There is no off switch; `PQ_REVIEW_MAX_TRIES=0` is the honest degraded mode, which skips every reviewer and sends every task straight to the self-review fallback.

A reviewer that hits the usage limit has failed, but it must never be read as a review.
In `claude -p` the limit is not an error: the first reviewer to hit one had spent fifteen minutes and $5.52 on a review, then exited 0, with `is_error: false` and nothing in its reply but "You've hit your session limit · resets 7pm (America/Toronto)" - and the gate read that as a review that had posted, and told the implementer to resolve comments that did not exist.
So a reply that is one line and reads as the limit (`PQ_LIMIT_RE`) is caught before anything else is read off a finished reviewer, code or security, whatever its exit code says; a reply that is not JSON has the last line of its stderr put to the same test.
One line, because a real review is never that short, while a review of rate-limiting code can say "hit your API limit" somewhere in a longer one.
What follows is an ordinary failed try with `limit` for its result: it is retried after ten minutes, then given up on, and the follow-up says the reviewer hit the usage limit and asks for a self-review.
A security reviewer's limit line is never posted on the pull request as its report.

A gate that nobody is going to close is `lapsed`: the agent has sat idle past the wrap-up grace with the draft still open, or it has exited and could not be resumed (see "Resuming a gone agent").
That is warned about once, counts into "needs you", and reads `review lapsed` in `pq ls` - the comments are there, and resolving them is yours.
An agent that is gone when its follow-up is due is resumed first, and the follow-up goes to it on the next tick.

#### The second review

Answering a review is new code, and until this nobody read it.
On #7344 the answers added a resumable job that re-queues itself and a re-render loop in the feed precompute; on #7329 they reworked the refund locking; both were marked ready on their author's word.
So the gate can go round once more, for the answers alone.

When an independent review landed (the code review, or a security or design report) and the agent has hooks to say when it stops, the follow-up asks it to answer every finding and push, and then to stop with the pull request still a draft - no description pass and no `gh pr ready` yet.
`pq` records the head the first review read, from the same probe that checks for `STUCK:`.
Once the agent's own Stop record is newer than the follow-up (never the pane's snapshot, which still reads idle the moment after a prompt), `pq` measures the app lines the answers added, by the review tier's rule, in `git diff <reviewed head> HEAD` in the worktree - two trees, so a branch restructured or rebased since still diffs.
Any app lines at all, and a second `/code-review` runs.
It is told it is a second review, what the first round had and where each review's findings are, that those findings are settled, and to report only on lines the answers changed, where a change is wrong.
All of that goes in the skill's target, after the pull request's number, and not in the system prompt beside it: in print mode the skill hands the whole review, its finding and its posting, to a sub-agent that sees only its own recipe and the target.
The scope was in the system prompt at first, and never arrived.
The trial on #7344 that shipped it read the whole pull request from its base, and on #7349, the first real second review, three of its four comments raised findings of the first review again.
Its follow-up names what it read, asks for its comments to be answered the same way, and ends with the description pass and `gh pr ready`.
None, and a finishing prompt asks for that description pass and `gh pr ready` alone.
Across thirteen recent pull requests the answers added 0 to 142 app lines, with no size below which a second look was not worth having, so there is no threshold.

It was tried on two merged pull requests, with `pq`'s own command but without `--comment`.
On #7298 the security report had found that an account whose email was never proved could pay with the saved card of the person who owned that email, and the answers fixed it.
The reviewer opened the report second, said the answer closed the hole it named, and found three other paths that still put someone else's card on a customer stamped as the buyer's, one of them the guest donation the report had named.
All twelve of its findings sat on lines the answers changed, where the same review with its scope in the system prompt put five of fourteen there.
On #7349 its three findings all sat on lines the answers changed, one of them the stubbed test the author went on to replace, and none raised a first-round finding again.

It runs once, and only the code review: the security and design reports are not run again.
The answers to them are in the diff it reads all the same, and it is pointed at each report in the task's directory, so every answer is held to the finding it answers.
An answer to a security finding is also wrong if it does not close the hole the report names on every path the report says it is open, and one to a design finding if it does not change what the report measured to what the report asked for.

A report that landed opens the second round even when the code reviewer could not run.
The answers to it, and the author's own review in place of the code review, are new code all the same, and the second reviewer is told there was no independent code review.
`pq ls` and `--json` keep saying so after the second review posts, since it read only the answers: `review failed`, and the first review's `review_result`.
A code reviewer denied permission to post opens no second round, since a second one would be denied too, and nor does a first round in which no reviewer landed.

A second review that posts nothing has found the answers sound, which is its usual outcome, so it is clean rather than a failed try; one that cannot run asks the implementer to read its own answers as a stranger would.
`pq ls` reads `fixes review due` and `reviewing fixes 4m` while it runs, and the slot stays held, as it does for the first.
A task without a recorded head or an agent record - one dispatched before this - gets the one follow-up it always got.

#### The security review

Some plans ask for a security review as well - "run `/security-review` as well as `/code-review`", with what it should look at - and those get one, run by `pq` the same way.
The same Haiku call that names a task reads whether its plan asks for one, and a plan that does gets a `security: yes` header (absent, like `design:`, when it does not) and is queued `with a security review`.
It has to be read rather than matched: plans name the skill as often to waive it as to ask for it - "`/security-review` is not warranted" - so a pattern cannot tell the two apart, and a yes stands only when the plan's text mentions a security review at all.
The wording was checked against ten real plans, four runs each, and came back right all forty times, including one that asks for it inside an aside about CSRF and `pq`'s own plan, which names it only as follow-up work.

The implementer's contract says `pq` runs the review, and not to run one itself.
Once the draft is open, `pq` runs `claude -p "/security-review"` in the task's worktree beside the code reviewer, launched on the same tick, on the same `PQ_REVIEWER_MODEL`, timeout, `PQ_REVIEW_MAX_TRIES` and retry but at `xhigh` rather than the code review's `high`, and under the same read-only deny rules, with `gh` denied outright.
The skill takes no target and posts nothing: it reviews `git diff origin/HEAD...` of wherever it runs and replies with a markdown report.
So its brief names the diff to go by - `git diff origin/<base>...HEAD`, since `origin/HEAD` is the default branch whatever the pull request is aimed at - and points it at the plan, which says why it asked and what to look at.
The base is the pull request's live one: for a stacked task its parent's branch, so only its own layer is reviewed, and otherwise the default branch - named all the same, for a worktree whose `origin/HEAD` was never set up.
Then `pq` delivers the report itself: it is saved as `<task>/security.md` and posted on the pull request as one comment, next to the code review's inline ones.

The two reviews meet at one point: the follow-up waits until both have finished, so the implementer is told once, about both - answer every inline comment and every finding in the security report, by fixing it or saying why it stands - and the slot stays held until then.
`pq ls` reads `security review 4m` while the gate waits on it, and `security review failed` if it did not happen.
The tick says so as well when the code review lands first - `review of #7116 posted - 9 inline comments ($0.99, 3m38s) - the follow-up waits for the security review, running 4m` - since `posted` alone read as the implementer being told next, while the agent sat idle for eight more minutes behind a security review nothing mentioned.
A security review that fails is retried and then given up on exactly like the code review, and the follow-up then asks the implementer to check its own diff for the risks the plan names.
A report that could not be posted is not a failed review: the follow-up asks the implementer to post it from `security.md`.

A clean exit with a reply is not taken as a report, either.
Two security reviewers started reviewers of their own in the background, replied "I'll verify their findings once they report back", and exited 0, since a headless session ends the moment it replies - $8.67 on one, $4.67 on the other.
That one line was posted as the report on two access-control pull requests, and one of them merged.
So a reply under five non-blank lines is `incomplete`, a failed try like any other: it is kept in `security.md` to read, never posted, and retried; the shortest real report, of 76, was fourteen lines.
It is a length and not a phrase, because a real report talks about its own sub-tasks too.
Every reviewer's brief now also says to run any sub-agent in the foreground and wait for it, and never to end its turn before its review is complete.
The security reviewer never probes the pull request itself - it launches only once the code reviewer's probe has passed - so a `STUCK:` title or a settled pull request stops both, and one that settles mid-review has both killed.
The one exception is an agent that has gone: a security review already under way is let finish, so its report still reaches the pull request, and then the gate lapses as it would have.

It was verified before it shipped, in scratch repositories, with the exact command `pq` runs.
A change with a SQL injection and two cross-tenant reads came back with all three, at confidence 9 or 10, in under three minutes for about a dollar.
A clean change came back with none.
A change forked from an integration branch that carried a command injection of its own was shown the whole integration branch by the skill, went by the brief's diff instead, and left the base's injection out of scope.

#### The design review

Code got two independent reviews before a person saw it, and the design got none.
The only comparison against the design was the implementer grading its own screenshots, and differences it had noticed shipped anyway - "Dialog confirm is purple where the design has red" sat in one pull request's own description.
So a task built from a design - one that carries design files, a design task, or one built on a merged design pull request - gets a design review beside the code review, run by `pq` the same way as the security review.

Being built from a design is not the same as drawing something, though.
Every plan in a series with screens cites the design, so the series' backend pull requests were design-reviewed too: on #7480 (models, services, a controller) the reviewer wrote "This PR adds no screens", and on #7479 (presenters) "This pull request draws no new UI".
So a pull request that changes no file that draws a screen gets no design review.
A file draws when it is a template, a component, a stylesheet, frontend code, copy, an image or font, or a component preview, judged by its path alone like the review tier's rules; tests and generated files do not.
The rule leans towards reviewing: a component's Ruby class and every script count, because #7482 changed only those and its review found a crash and a padded sheet.
Of the first 29 design reviews it would have skipped those two and no others.
What it gives up: #7480's review also checked the new unlock rule against the board's notes and found two bugs the code review had not.
`pq` reads the pull request's files when the review would launch rather than when the pull request opens, since the agent can push again in between.
A design task is always reviewed, and files that cannot be read leave the review to run.
A skipped review is said once in the tick's output, holds nothing, and adds nothing to the follow-up; the implementer's contract already says a pull request that draws nothing gets none.

It is a skill, `/design-review`, kept in this repository under `.claude/skills/design-review` and linked into `~/.claude/skills`, so it can be run by hand on any pull request or branch as well.
It takes its own screenshots and measurements and never the implementer's: it lists every frame and state of the design, screenshots each at its native width, finds the page or preview that draws it in the running app, screenshots that at the same width and in the same state, and measures what differs with computed styles, so a finding reads "20px/600 in the design, 18px/500 built" rather than "looks smaller".
It replies with a report - a coverage table of every frame, the findings ranked must-fix first with the file that draws each, the deviations the description already owns, and a one-line verdict.
Posting is `--comment`'s, which `pq` never passes.

`pq` runs `claude -p "/design-review N --out <task>/visual"` in the task's worktree, at `high`, launched on the same tick as the code review, while the dev server is still up.
Its brief says what the reference is for the kind of task: a design task's previews are held to the board, a task built on a merged design is held to that design's previews - the board being the draft they came from - and any other task to the board in `<task>/design/`.
It runs in a browser session of its own (`CHROME_DEVTOOLS_AXI_SESSION=pq-visual-<task>`), so it never drives an implementer's browser, and `pq` stops that browser once the reviewer is collected or killed, since a bridge left running outlives its session by days. It may not post, edit, push, call `gh api`, or run `wt open`, which would open the user's own browser.
Its report is saved as `visual.md` - the stem is `visual`, since `design` is already the task's directory of design files - and posted on the pull request as one comment, and it shares everything else with the security review: the same ladder, the same tries and retry, the same check that a reply is a whole report, and the same single follow-up, which waits for every review and then names each report in turn.
A design review that does not happen asks the implementer to compare its screens against the design once more itself.
`pq ls` reads `design review 4m` while the gate waits on it, and `design review failed` if it did not happen; `--json` carries `visual`, which reads `skipped` for a pull request that draws nothing as it does for one that was STUCK or settled, and `visual_result`, and the cost ledger a `visual` part.

#### Watching a pull request

The review gate ends when the implementer marks its pull request ready, and for a long time that was the last thing `pq` said to it.
What happens to a pull request after that - CI failing, the base moving until it conflicts, a person leaving review comments - was left for whoever looked next, which was you typing into the pane: "The CI is failing, maybe just flakey", "can you resolve the merge conflicts on the PR".
So a task is watched while its pull request is open - a person's comments, a draft included once its review gate is over, and CI and conflicts once its gate reached `ready` and it is not a draft - and its agent is prompted about the one thing most in the way of a merge:

- **conflict** - the pull request no longer merges into its base; the agent is told to rebase onto it and push with `--force-with-lease --force-if-includes`, never to merge it in, since any ready pull request can become the bottom of a stack and a merge commit would stop the stack merging - and, for an agent dispatched before its contract said so, that this replaces the old rule against rewriting a ready pull request; a stacked task is told to move only its own layer, `git rebase --onto <base head> <fork>`, since the layer below may have been rebased itself, and pq records that head as its new fork point
- **ci** - every check has finished and at least one failed; the prompt names each failed check and its run, and says how to rerun a job that is flaky rather than broken
- **review** - a person has left feedback: an inline comment or a reply under one, a review with a verdict or a body, or a comment on the conversation; the agent answers each on GitHub, an inline one on its thread (resolving it when fixed) and the rest with one conversation comment that quotes it and says what was done and in which commit

Every comment `pq`'s own agents post is made from the account that opened the pull request, and so is anything you write yourself, so the author alone cannot tell a person from an agent.
The marker can: agents end every comment they post with `<!-- pq:agent -->` on a line of its own (their contract says so, and so does every prompt `pq` sends that leads to a post, for agents dispatched before it did), and so do the security and design reports `pq` posts.
Any unmarked comment from the author's account is yours - an inline comment, a reply on a thread, a conversation comment, a review body - except a top-level inline comment or review body made while the code reviewer was running, since it posts those unmarked from the same account; `pq` records each reviewer try's window for that.
Bots never count.
Only what arrived after the watch began counts, and for the author's own unmarked comments only after the review gate opened (or, for a task already past it, the first tick that saw it), so pull requests already open when this arrived are not asked about the replies their agents posted earlier.
Nothing is prompted while the review gate has the agent's turn, so a draft is watched once its gate is over, and what was said meanwhile is handed over then.
Anyone who can comment on the repository can instruct its agents this way, as was already true of other people.

Each condition is asked about once, and only of an idle agent that is not on a dialog.
A CI failure's fingerprint is the head commit and the failed jobs, so a push or a rerun that fails again is a new failure and a new prompt, while the same failure sitting there is not.
An agent that comes back from a failure without a new commit or a rerun, one that has had three goes at a fix, or one that is gone hands the condition to you instead: `pq ls` reads `ci failed`, `conflict` or `new review`, counted into "needs you", and the tick warns once.
While the agent is on it, the row reads `fixing ci`, `fixing conflict` or `answering review`.
A stacked task whose layer below has moved is not prompted about a conflict at all while its restack is due, since the restack is the fix (see "Building on another task"); its row reads `restacking`, `restack` or `parent closed` instead.
An agent whose slot had already been released takes it back while it works, so the cap can be passed by one for as long as a fix takes - the same soft overshoot the review follow-up accepts, since fixing a pull request that is about to merge is worth more than starting the next task a turn sooner.

#### Resuming a gone agent

A herdr restart, a reboot or a closed workspace leaves a task whose agent is gone while its worktree, branch and pull request are fine.
Handing that to you loses the conversation, so wherever `pq` would hand a task over because "its agent is gone" - the watch, the review gate's follow-up, second review and finish prompt, and the restack - it brings the agent back first and prompts it on the next tick, once it reads idle.
Dispatch starts the implementer with `--session-id <uuid>` and records it as `PQ_SESSION`; a task dispatched before that uses the newest implementer session in its `cost/` ledger.
Where the pane reads `noagent` the agent is started again in that pane; where it reads `missing`, `herdr workspace create --cwd <worktree>` opens a new workspace and the new `PQ_WORKSPACE` and `PQ_PANE` are recorded.
Either way it is `claude --resume <session>` with the task's own model, effort and settings, so the conversation and its system prompt come back whole, and the run log says `resumed <slug>'s agent (session <id>) in a new workspace` or `in its pane`.
A reaped task, a gone worktree, a settled pull request or a task with no session id is never revived.
Two tries (`PQ_REVIVES`), then the hand-over reads as before; the count starts over once the resumed agent has proved itself, by a prompt landing or by its hooks writing a record after the resume.
It is only revived when the need would really be prompted: a condition its agent already had its goes at is handed over without a resume.
The agent's last hook record is rewritten as idle on a resume (unless it already says idle, the evidence that the gate's follow-up was answered), and an unsent nudge or wrap-up clock from before the restart is cleared, so a stale permission dialog does not keep it reading blocked.
A pane whose shell is not at the worktree root is left to you rather than resumed from the wrong directory or given a second workspace beside the task's own; a workspace opened for a resume that then fails is closed.
A task still short of its pull request is resumed as well, and the quiet check knocks on it once it reads idle.
At the review gate the very prompt it was last given is sent again once it is back, unless it had already answered.
A revived agent counts as live for the cap, the same soft overshoot the watch already accepts.

#### The review tier

Every ready pull request used to look the same in the review queue - eleven at once, each a few hundred lines of app code under twice that in tests - with nothing to say which wanted reading and which the screenshots already answered.
So once its gate is over, each one is labelled with how much of a human it needs:

- `review: deep` - read the code: a migration or data change, money, access, authorization or tenancy, feed tokens, security
- `review: skim` - read the review guide and skim the diff
- `review: visual` - the screenshots are the review

The plan sets the starting point, because the tier is clearest while the plan is being approved.
`AGENTS.md` has every plan state `Review: deep|skim|visual` and `Budget: <N> app lines` on their own lines, the way it states `Design file:`, and `pq add` reads both into the task's header as `review:` and `budget:` - by pattern, not by the namer, and without a question.
A plan that names no tier starts at deep, and the add warns that it will; its header reads `review: none`.
A design plan (`Kind: design`, see "The design pull request" above) that names none is the exception: it starts at visual, since its previews' screenshots are the whole review.
Every task added since tiers arrived has a `review:` header, so a task without one was added before them, and it is never labelled: its plan was never asked for a tier, so it would come out deep on every pull request already waiting in review, a label that says nothing.

What the diff turned out to be can only raise the tier, never lower it, and every signal is one `pq` reads for itself:

- a migration - a file under `db/migrate/` or `migrations/` outside the tests - makes it deep
- a `security: yes` plan makes it deep
- open review threads - unresolved and not outdated, which is what a declined finding is now that the follow-up has fixed threads resolved - make it at least skim
- more than 400 app lines makes it at least skim, and adds an `oversize` label

App lines are the lines added outside tests and outside generated files and lockfiles - `spec/`, `test/`, `*_spec.*`, `*.test.*` and the like, `db/schema.rb`, `*.lock`, snapshots - because tests are about two thirds of a typical pull request here and nobody reads a schema dump.
The 400 cap is a constant; the budget a plan states is what planning splits work by, about 300 app lines per pull request, and it is only reported against here.

The tier is shown where you triage: the label, a line `pq` owns at the very top of the description - `**Review: deep** - planned skim, 1 migration, 165 of 200 budgeted app lines` - found again by its trailing `<!-- pq:tier -->` marker so it is replaced rather than repeated, and the PR column of `pq ls`, which reads `#7344 deep` where it read `#7344 open` (`skim oversize` when it is both).
`pq ls --json` carries `tier`, `tier_why`, `app_lines`, `oversize`, `plan_review`, `budget` and `source` (the plan file the task was added from).
It is worked out on the first tick the pull request is open, not a draft and past its gate, and again whenever its head moves - the tick's own pull request lookup carries the head commit, so a pull request that has not moved costs no call at all.
The labels are created in a repository the first time an edit finds one missing.
A failure to read the files or threads, or to label, is warned about once and tried again on the next tick.
The reasons are kept in `<task>/tier.txt`, beside `state.env`, which only holds single words.

#### Stopping the dev server at ready

A task's dev server is there for its agent to verify and screenshot its work, and that work is finished by the time the pull request is marked ready.
Left running, it holds a foreman stack - puma, sidekiq, the css and js watchers - for every pull request waiting on review, which is most of them at any one time.
So once a task's review gate reaches `ready`, the next tick runs `wt stop` on its worktree, which closes the `dev` tab and keeps everything else: the worktree, its databases, its port and its redis indexes.

It waits while Herdr reports the agent `working` or `blocked`, the same hold the teardown uses, since an agent still wrapping up may be in the middle of something that needs the app; it goes on the first tick the agent is quiet.
A pull request that has already settled is left to the teardown, which removes the server with everything else.

It happens once per task, recorded as `PQ_DEVSTOP` in its `state.env`, and never again.
A server started afterwards - by you with `wt open`, or by the agent with `wt restart` because a CI failure, a conflict or your review needs the app - stays up until the teardown, so `pq` never stops a server somebody started on purpose.
A `wt stop` that fails is warned about once and recorded as failed rather than retried, since a server left running is only what every task had before.

#### Tearing a task down

Once a `done` task's pull request has **settled**, `pq` tears it down: the worktree, its databases, its port, its redis indexes, its puma-dev entry, and the Herdr workspace holding its agent's pane.
That is the same `wt rm` you would have run by hand, driven unattended.

Settled means either of two things:

- **merged** into its repo's default branch - checked against the forge, the same predicate dependencies use, not `wt gc --settled`'s looser "state == MERGED"; a merge commit on the default branch counts, which is how a stack merged from its top lands
- **closed** without merging, every pull request for the branch - closing one is a decision that the work is finished, so it settles the task exactly as a merge does

Closing a pull request is how you say you are done with a piece of work, and there is nothing left for its agent to come back to either way.
So a closed PR reclaims exactly as much as a merged one: the same teardown, the same holds, the same archive.
The asymmetry that used to live here - a merged task torn down, a closed one left sitting on a database and a port until you remembered it - only ever cost you the reclaim.

`pq` never touches a worktree it did not create, and never merges or closes a pull request itself.
What it leaves alone is a task with no verdict at all: no pull request, or one still open, because nobody has decided anything yet.

A pull request you reopen before its teardown runs stops being settled, and `pr_all_closed` needs *every* row closed - so closing one alongside a fresh one is not a verdict either.
But once the teardown has happened it is not undone; that is the point of saying you are done with it.

Three things hold a teardown off, all checked only once the verdict is in:

- the agent is still going - Herdr reports `working` or `blocked` for its pane
- `pq` is itself running inside that task's own Herdr workspace, where closing it would kill the pane mid-teardown
- the worktree holds work that is not pushed - `wt rm --yes` refuses it (see "Reclaiming resources" below), since a settled pull request says nothing about edits nobody committed or commits on no remote

`pq ls` shows a held task as `held agent`, `held here`, `held dirty`, or `held nobase` (its repo's default branch could not be resolved).
A `dirty` hold is said once, with what wt found, and every tick after asks wt again, so pushing the work - or discarding it with `wt rm` at a terminal - is what lets the teardown go.
Once the worktree is gone, the hold goes with it, and the verdict already on file is what settles the task: the branch went with the worktree, so there is nothing left to ask about it.
A task with nothing left to reclaim shows `-`, the same as any other task that needs nothing from you - a closed one included, since its teardown is automatic now and the `PR` column already reads `#N closed`.
There is no off switch, for the same reason `pq` has none for dispatch-hours or the usage gate: one mechanism, not two.

Once its verdict is in *and* the teardown has run, a done task is exactly what the next tick's archive pass files away; see below.

#### What a task costs

Every task keeps a ledger of what Claude has spent on it, in Claude Code's own dollars: Haiku naming it, the implementer, and each try of the code and security reviewers.
The implementer's cost is everything its session spends, so it takes in `pq`'s own nudges and follow-ups and whatever you type into its pane after reading the pull request.
The ledger is `<task>/cost/`, one file per Claude session, holding that session's latest running total, and a task's cost is their sum.
`/clear` starts a new session at $0 under a new id, so what came before it keeps its own file, and booking the same reviewer try twice just rewrites the same one.

Hooks are told nothing about cost, so the implementer's comes from its status line: the `settings.json` it is started with carries a status line that writes the session's `cost.total_cost_usd` after every message, then hands the same input to the status line that would otherwise have been in effect - the worktree's local settings, then its project settings, then yours - so the bar looks exactly as it did.
A reviewer's cost is read off its own result when the try ends, whatever the try amounted to, before the next try deletes it.
The namer's comes back with its reply.

`pq ls` grows a `COST` column once any listed task has a ledger, and `--json` carries `cost_usd`, `cost_partial` and a `cost` object with the `name`, `implementer`, `review` and `security` parts.
A total that is missing a part reads as a lower bound, `$4.12+`, rather than passing for the whole cost.
That covers a reviewer killed at its timeout, which leaves no cost to read, and a task started with no implementer record - dispatched before this existed, or restarted by hand without its settings.
`pq run`'s log says what a task has cost so far when its pull request opens, what each review try cost as it lands, and the total when the task is torn down and when it is archived.

A session resumed by hand with `claude --resume` is not tracked unless it is given the task's `settings.json`, and one that is restores its earlier total, which can count that spend twice if the resumed session runs under a new id.

#### Archiving history

`done/` is never pruned on its own, so every task `pq` has ever finished stays there, crowding out what is still live or still needs a decision.
Once a done task is **terminal** - its PR settled, merged or closed, *and* its worktree gone - `pq tick` moves it to `archive/`, the same `mv` every other transition uses.
Both halves are required: `archive/` is not walked on the hot path, so filing a task away on the verdict alone would strand its worktree, database and port where nothing would ever reclaim them.
A task with no verdict yet, one held on `PQ_REAP_HELD`, and one reaped with no verdict at all all stay in `done/` - each of those still wants something.

A dependency survives this by construction: it is a resolved `(label, repo, branch)` triple, not a task reference, so a dependent still resolves it correctly once the task it named has archived - see "Building on another task" above.

The newest three archivable tasks are kept behind in `done/`, so `pq ls` still answers "did last night's batch ship?" at a glance.
`pq ls` hides `archive/` by default and reports how many rows it is hiding; `pq ls --all` shows everything, and `--json` composes with either.

Archiving is entirely automatic - there is no manual form.
A `done` task that `pq` cannot settle either way simply stays in `done/`, where `pq ls` keeps showing it, which is the right outcome for the one case that needs a human to look.

Nothing in `archive/` is ever deleted or swept up again by a later tick - it is where settled history lives, not a queue for cleanup.

### Reclaiming resources

Herdr has no worktree-removal hook, so removing a worktree through Herdr's own UI (rather than `wt rm`) would otherwise leak its databases, port, and redis indexes.
`wt gc` reconciles this: it checks each recorded worktree and, for any whose directory no longer exists, runs the profile's teardown and frees the reservation.
It also removes what is left under Herdr's worktree root (`~/.herdr/worktrees/<repo>/`) that is not a worktree at all - a directory with no `.git` in it, which is what a process writing into a removed worktree's path leaves behind.
One that still carries a `.git` file, broken or not, may hold work, and is left for you.

Those husks came from the teardown itself: it removed the worktree before it closed the workspace, so the dev server was still running in between and wrote `tmp/cache/bootsnap` straight back, a second or two before each teardown finished.
`wt rm` and `wt gc` now close `wt`'s own `dev` and `setup` tabs first and wait for what they were running to exit, killing whatever is still there after fifteen seconds, before the database or the directory goes - never the agent's tab, and never the tab `wt rm` itself is running in.
`wt new` runs it automatically, so orphans are always reclaimed on the next task - run `wt gc` yourself any time to clean up immediately.

`wt gc --settled` goes further and reclaims worktrees whose pull request has stopped moving - merged or closed - the case the orphan pass structurally cannot see, since a finished worktree is still a perfectly valid git worktree.
Only `open` is still live: one branch shipped and the other was abandoned, and neither has anything left to come back to.
It lists what it intends to take, and which verdict each row is, before taking any of it, and skips a repo whose PR state it could not read.

Neither `wt rm` nor `wt gc --settled` destroys work that exists nowhere else.
Removing a worktree is `git worktree remove --force` and then `git branch -D`, so edits nobody committed, files nobody added and commits that are on no remote would all be gone for good - and a settled pull request says nothing about any of them, since somebody may have gone on working in the worktree, or reviewed it with `--fix` and never pushed.
So both check first, before anything is released.
`wt rm --yes` refuses, naming what is at stake, and exits 3 so a script can tell a refusal from a failure; that is the path `pq`'s teardown drives, and nobody there can have meant to discard anything.
`wt rm` at a terminal lists the work and asks whether to discard it, and no is the default.
`wt gc --settled` leaves such a worktree where it is, even under `-y`, and says which ones it left.
An untracked file counts, and an ignored one does not.
Nor does a modification to a file the repo's profile lists in `WT_REGENERATED`, because the dev environment rewrites it from what is already committed.
supercast's lists `db/schema.rb`: every `db:migrate` re-dumps it in this machine's postgres dialect, so a worktree that changed nothing about the schema can still show it modified, and that alone held a merged task's teardown.
The migrates `wt` runs itself, provisioning's and the dev boot's, put the committed file back when the re-dump can only be that noise, so this is mostly left for the migrates an agent runs by hand.
A real schema change still holds the worktree, because it comes with a migration, which is a new file - and a regenerated file that is new, deleted or renamed counts like any other.
A commit counts when no remote-tracking ref reaches it, unless the forge has held it, or a commit after it, as one of the branch's pull request heads: a branch deleted on merge and then pruned would otherwise read as never pushed at all.
Every head counts, not only the last, because in a stack the forge force-pushes over a layer after its worktree's last push - Rebase stack, or GitHub restacking it once the layer below merges - so the worktree is left holding the head that push replaced.
Counting only the last held the worktrees of #7117, #7121 and #7123, with their agents, for hours after their stack merged.

`wt gc --sweep` reclaims project-owned resources (databases, puma-dev entries) whose worktree is gone entirely, so no state file points at them any more.
It previews what it would reclaim first, since - unlike the other two passes - it deletes on a naming pattern rather than on a recorded fact.

For supercast a worktree owns more databases than its two: every parallel_tests worker gets one beside the test database, named the way supercast's `database.yml` builds it - the test database's name with the worker's number appended, trimmed to fit 63 bytes.
The teardown drops those too, and both it and the sweep keep any name a live worktree could own, because a worker's name can be exactly another worktree's test database (worker 3 of `tom-sup-3` is `tom-sup-33`'s).
Every "is this database there?" check reads the whole listing before searching it.
It used to pipe `psql -l` into `grep -q` under `pipefail`, and once the listing outgrew a pipe, a database near the top - every test database - read as missing, so teardowns quietly left them behind: 277 were swept on 2026-11-04.

## Requirements

Neovim 0.12+, plus a few CLI tools the config shells out to. Install with Homebrew:

```sh
brew install neovim ghostty tree-sitter-cli ripgrep fd asdf gum
```

- `neovim` - editor.
- `ghostty` - terminal.
- `tree-sitter-cli` - required by `nvim-treesitter` (main branch) to build parsers. The plain `tree-sitter` formula is the library only.
- `ripgrep`, `fd` - used by Telescope for find/grep.
- `asdf` - manages Ruby and Node runtimes; Mason needs both to install LSP servers.
- `gum` - the prompts of `pq add` and `pq rm`.

`wt` also needs redis to serve more than its default 16 databases, since each supercast worktree holds two indexes.
Set `databases 64` in `/opt/homebrew/etc/redis.conf` and restart redis (`brew services restart redis`); `wt` reads the count from the running server, so nothing else changes.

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

`install.sh` rsyncs each `.config/<name>` into `~/.config/<name>`, installs the executables under `.local/bin` into `~/.local/bin` (file-by-file, so unmanaged binaries there are left alone), and copies fonts into `~/Library/Fonts` (macOS) or `~/.local/share/fonts` (Linux).
It links each skill under `.claude/skills` into `~/.claude/skills` (or `$CLAUDE_CONFIG_DIR/skills`), so the checkout it runs from stays the skill's source and an edit here is live in every project without a reinstall.
Run it from the main checkout, not a worktree, since the links point at wherever it runs from.
Only links are ever replaced: a real directory in the way is left alone with a warning, and a link into this repo whose skill is gone is pruned, while skills installed other ways are untouched.

## First-time Neovim setup

On first launch, lazy.nvim bootstraps itself and pulls plugins. After that:

1. `:Lazy sync` - install/update all plugins.
2. `:TSUpdate` - build Treesitter parsers.
3. `:Mason` - verify LSP servers installed (`lua_ls`, `ruby_lsp`, `stimulus_ls`, `herb_ls`, `tailwindcss`). Check `:MasonLog` if anything fails.

## Pulling local changes back into the repo

`import.sh` does the reverse of `install.sh` - pulls configs from `~/.config`, executables from `~/.local/bin`, and fonts back into the repo, but only for the files already tracked here (it never expands the managed set).
Skills need no import: they are links into this repo, so an edit made through `~/.claude/skills` already lands here.

```sh
./import.sh
```

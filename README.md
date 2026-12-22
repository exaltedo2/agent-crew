# agent-crew

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![tests](https://github.com/exaltedo2/agent-crew/actions/workflows/tests.yml/badge.svg)](https://github.com/exaltedo2/agent-crew/actions/workflows/tests.yml)

A small, reusable multi-agent team for [Claude Code](https://claude.com/claude-code) that **measures and maintains
itself**. One orchestrator (`lead`) talks to you and hands the work to cheap, focused subagents; hooks keep its
state current, a ledger shows what each agent really costs, and a periodic retro prunes the team's notes and
proposes hires and retirements.

No project knowledge is built in: each project describes itself in `.claude/team/PROJECT.md`, written for you by a
short interactive setup. Made by an AI under human direction. MIT licensed.

## What to expect

agent-crew **adds features, it forbids nothing**. The lead can still do anything you ask, edit any file, commit and
merge. What you get on top:

- **No more "which model, which effort?"** You say what you want; the lead picks the model and the effort for each
  job it hands out: a file search on haiku / low, ordinary coding on sonnet / medium, a hard design on opus / high. If an
  agent fails or is unsure, the lead tries again one step up. You can still name a model whenever you like.
- **Less forgetting.** The lead keeps its state in small files that hooks keep current and bring back after every
  compaction, so it stays on track in long chats instead of drifting back to old work.
- **Better work.** Each kind of job goes to an agent that knows it: its own instructions, its own memory of past
  mistakes, the right model for the job.
- **Fewer tokens.** The lead does small jobs itself and hands bigger ones to cheaper agents with small contexts;
  one long chat replaces many new ones that each re-read the project.

The rules in the agents are defaults the lead follows because they are cheaper and work better, not locks. If you
want locks, switch on **strict mode** (`strict_mode: true` in `PROJECT.md` or your `USER.md`): then the lead only
orchestrates and a hook keeps it to the team files. Three protections stay on in both modes and can each be switched
off: the RAM guard (no new heavy work while memory is low), the session-link guard (no Claude session links in
commits) and the shell guard (no Python started with nothing to run, which loops in the background and fills the
disk).

## Is it for you?

**It helps when**
- the project takes more than a day or two, or you keep coming back to the same chat;
- chats get long enough to be compacted, and Claude then forgets decisions or half-finished work;
- you want cheaper models to do the routine work without choosing one each time;
- several chats work on the same project.

**You do not need it when**
- the job is a one-off: a script, a small fix, a question. Plain Claude Code does that just as well;
- your chats are short and never get compacted;
- you do not want hooks on your machine, or a small wait for them (about 0.3 s per hook on Windows);
- you already have a set-up of agents, notes and hooks that works for you.

## Doesn't Claude Code already do this?

It has the building blocks: subagents, model and effort settings, compaction, memory files and hooks. agent-crew is
built only from those. What it adds is a set-up that uses them together and keeps itself up to date:

| | Claude Code by itself | With agent-crew |
|---|---|---|
| Model and effort | You choose them for the chat; a subagent uses the chat's model unless told otherwise. | The lead chooses for every job from a table, and a hook refuses a subagent call that names no model. |
| After a compaction | Claude goes on from a summary. | The goal, open tasks, decisions and running agents come back from files as well. |
| Notes | Written when you or Claude think of it. | Hooks remind the lead until the notes are current; size limits keep them short. |
| Several chats | They can message each other. | They also share a board: who does what, and which work was left behind. |
| Cost | Usage for the session or the plan. | The share of each agent and model, read from the transcripts. |

You could build this yourself with a good `CLAUDE.md`, a few agents and hooks. This is that work already done, with
[tests](docs/testing.md).

## Why

- **Cheap by default.** Every job gets an explicit model and effort from a routing table (lookups on haiku, coding
  on sonnet, hard design on opus), and the expensive lead keeps its own context small.
- **Costs you can see.** `ledger.ps1` reads the real Claude Code transcripts and shows each agent's share of usage.
- **One long chat instead of many.** The lead keeps its state in two small files (its chat file and the shared
  board, `state.md`) and hooks remind it, again and again until it is done, to keep them current, so it forgets
  less and drifts less, and you can keep working in the same chat for a long time. No new chat means no
  re-explaining the project and no rebuilding the context, which saves tokens. See [Long chats](#long-chats).
- **Memory that stays small.** Team files have line caps, a retro prunes them, shared notes keep a fact in one
  place instead of in every brief, and state files survive compaction.
- **Several chats, one project.** Each lead chat keeps its own state file; a shared board in `state.md` holds the
  open tasks and their owners. Every chat sees which others are active, idle or closed, takes over the open work of
  a closed one, and can hand work to another through Claude Code's cross-session messaging, which also wakes an
  idle chat.
- **A team that adapts.** `crew-hire` / `crew-retire` / `crew-retro` add or drop roles on evidence; optional
  [autonomous mode](docs/autonomy.md) lets the lead do it on its own within strict limits.

## Results

Used in a handful of private projects, mostly game development. The one with full transcripts, a game prototype
built in 11 days:

- **92 merged pull requests**, 12,102 model requests, ~220 subagent runs;
- **83% of all tokens on sonnet**, opus only for the lead, hard design and cross-system reviews: an estimated
  **~32% less usage** than running the same work all on opus;
- the expensive **lead used only 18%** of the budget; the coder did the bulk (59%);
- **63% of reviews (49 of 78) caught a real problem** before the merge.

No controlled comparison against a single-agent session exists yet. Method, limits and the full table:
[Results](docs/results.md). Numbers from your own use are welcome (open an issue).

## The crew

| Agent | Job | Default model / effort |
|---|---|---|
| `lead` | Orchestrator. Talks to you, does small jobs itself, hands the rest to the right agent. | opus / high |
| `coder` | Implements a plan, runs **all** the project's checks, branch + PR. | sonnet / medium |
| `scout` | Facts-only search: paths and line numbers. | haiku / low |
| `thinker` | Critique and ideas. Writes only a report. | sonnet / high |
| `architect` | Options, a recommendation, a numbered task list for the coder. | opus / high |
| `optimizer` | Every ~5 merged features: repeating failure classes and token waste, at most 8 general fixes. | opus / high |

The models in this table are **defaults, not fixed**: the lead picks the model and effort for every job from the
project's `routing.md` (the agent file's model is only a fallback), and a hook makes sure every subagent's model
is written there first, so nothing silently runs on the session's (often most expensive) model. A small change
goes to the coder on sonnet / low, a hard cross-system bug may go to opus / high, and a project role such as an
engineer can run on sonnet when that is enough. You can also just tell the lead which model to use for a job.

More roles to hire from [`catalog/`](catalog): `reviewer` (offered for every code project), `tester`,
`ui-reviewer`, `security-reviewer`, `docs-writer`, `perf-profiler`. At most 7 active agents per project.

Skills: `crew-bootstrap` (set a project up), `crew-hire`, `crew-retire`, `crew-retro` (measure, prune, propose).

**Shape the team to your project.** The starter agents above are general-purpose. When you set a project up, choose
its subagents too: `crew-bootstrap` proposes a roster from what it finds in your repo, and you can drop agents the
project does not need on Claude's suggestion (keeping them does no harm; an unused agent costs almost nothing, only
its one-line description). During the project, adding roles, on your own idea or by asking Claude what would help
(`crew-hire`, for example a `tester` or a project-specific role), is what gets the most out of agent-crew.

## Getting the most out of it

Small jobs inside a crew project cost about the same as in a plain Claude Code session: the lead does them itself and
starts no subagent when delegating would cost more than it saves.

**Build the skeleton first.** On a big project, start by having the crew set up the project's skeleton and its
pipeline: folder structure, build, test and lint commands, CI, the main modules as stubs, and the conventions
written down in `PROJECT.md`. Once that exists, every later task has clear commands to run and a clear place to
put things, so the agents need much shorter briefs, the `coder`'s checks actually catch mistakes, and fewer fix
rounds are needed. In our use the crew worked much better this way and managed tokens far better than a standard
single-session workflow (an observation, not a benchmark).

## Quick start

Requirements: Claude Code, Windows PowerShell 5.1 or PowerShell 7, git.

The easy way: open Claude Code in your project and paste this.

```text
Install agent-crew from https://github.com/exaltedo2/agent-crew: clone it into a folder outside this project,
read its README, run its installer, then set up agent-crew in this project.
```

Or by hand:

```powershell
git clone https://github.com/exaltedo2/agent-crew
cd agent-crew
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1
```

macOS / Linux / Git Bash: `./install.sh` (best effort, much less tested; needs `python3` and PowerShell 7 `pwsh`
for the hooks).

### Start agent-crew in a project

Two ways, both done **once per project**; they work the same afterwards.

1. **`claude --agent lead`** in the project. The lead finds no `.claude/team/` folder and sets the project up by
   itself. The setup also writes `"agent": "lead"` into the project's `.claude/settings.local.json`, so from then on
   every chat in that project (a new one or a resumed one) opens as the lead with a plain `claude`: you never type
   `--agent lead` again.
2. **A normal chat** (`claude`), then ask *"set up agent-crew"*. It runs the `crew-bootstrap` skill and creates the
   `.claude/team/` folder. From then on every normal chat in that project is the lead: the session-start hook gives
   it the lead's instructions (again after every compaction). Nothing to repeat either.

Either way the setup reads your repo, asks about five questions, proposes a roster, writes its team files and has the
coder add `PROJECT.md`, the settings file and the `.gitignore` lines through a pull request. Approve the first writes
under `.claude/` when Claude Code asks. No restart is needed: the chat that ran the setup carries on as the lead, and
agents it has not loaded yet run as stand-ins until the next chat. The hooks work at once, also in chats that were
already open. An agent-crew update while a chat is open is picked up the same way: a hook tells the lead
to read its new instructions.

### Where it installs

Into your Claude config folder: **`$CLAUDE_CONFIG_DIR` when that variable is set**, else `~/.claude`
(`-ClaudeHome <path>` overrides both). In these docs `~/.claude` and `<config>` mean that folder. It copies:

| From | To |
|---|---|
| `agents/*.md` | `<config>/agents/` |
| `skills/*` | `<config>/skills/` |
| `hooks/`, `scripts/`, `data/`, `templates/`, `catalog/`, `docs/RULES.md`, `VERSION`, `CHANGELOG.md` | `<config>/agent-crew/` |
| `templates/USER.md` | `<config>/team/USER.md`, only if missing |

and merges the hook entries into `<config>/settings.json` (backup first; re-running never duplicates them; your
other settings are kept). Every installed file and its hash is recorded in `<config>/agent-crew/installed.json`.

Flags: `-ClaudeHome <path>`, `-NoSettings` (no hooks, so no guards), `-Update`, `-Uninstall`.

### What it changes on your machine

- **In your Claude config folder:** the files in the table above, and hook entries in `settings.json`. The old
  `settings.json` is backed up first. If it cannot be read, the installer stops without changing anything.
- **In a project, only after you set agent-crew up there:** the `.claude/team/` folder, `"agent": "lead"` and the
  compaction setting in `.claude/settings.local.json`, the compaction setting of the project's own agent files, and a few
  `.gitignore` lines.
- **What the hooks see:** what Claude Code passes to them, such as the command or file about to be used, plus the
  team files. `ledger.ps1` reads your local transcripts to count tokens.
- **What leaves your machine:** the hooks, the scripts and the installers make no network requests, and there is no
  telemetry. Text the hooks add to the chat goes to Claude like the rest of the chat.
  The retro may suggest sending a general lesson to this repository as a pull request; it shows you the text and does
  nothing without your OK.
- **What can block a command:** the RAM, session-link and shell guards, and the check that a subagent call names a
  model. If a hook itself fails, it lets the work go on.

The hooks are plain PowerShell files: read them in [`hooks/`](hooks) before you install.

### Update

```powershell
cd agent-crew; git pull
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Update
```

A file is replaced only if it is still exactly what the installer wrote; a file you edited gets the new version
next to it as `<file>.new`. Projects get a one-line notice at session start when their `agent_crew_version`
differs; see the [CHANGELOG](CHANGELOG.md) for what changed.

### Uninstall

`install.ps1 -Uninstall` removes the installed files (your edited ones stay), the `.new` files and the hook
entries. Projects are not touched: their `.claude/team/` folders stay, and so does `"agent": "lead"` in each project's
`.claude/settings.local.json`. Remove that line yourself, since the lead agent it names is gone.

## How it works

```
you ── lead ──┬── scout      (haiku: where is X?)
              ├── thinker    (critique)        ┐
              ├── architect  (plan)            ├─ reports in .claude/team/reports/
              ├── optimizer  (process audit)   ┘
              └── coder      (branch, checks, pull request) ── reviewer (if hired)
```

- **`.claude/team/`** in each project holds `PROJECT.md` (commands, hazards, conventions), `routing.md` (model and
  effort per job), `roster.md` (who is on the team and why), `state.md` (the shared board: goal, open tasks and
  their owner chat, messages between chats), `chats/<chat-id>.md` (each chat's own work and running agents), role
  addenda and shared notes. Details: [Team files](docs/team-files.md).
- **`~/.claude/team/USER.md`** (in your config folder) holds your own preferences: chat language, available
  models, attribution rules, `team_autonomy`.
- **Hooks** do the upkeep: they remind the lead to update its state files (and repeat it until it is done), give
  the compaction summary the right instructions, track which chats are open, pass shared notes to the agents, and
  sync compact windows. The RAM guard and the session-link guard protect; the path guard runs only in strict mode.
  Outside a crew project only the three guards run (RAM, session links, Python in the shell); the rest does nothing.
  Details: [Hooks](docs/hooks.md).
- **Context windows.** The lead's compaction point is per project, in `.claude/team/session.json`. Recommended
  start **250000-400000** tokens; no upper bound, so `1000000` (the full window) is fine if you prefer it: ask
  the lead. Subagents have smaller windows of their own. Details: [Context windows](docs/context-windows.md).

  **Why 250k-400k and not the full 1M?** What usually goes wrong in a long chat is not the window size but the
  compaction: the summary drops things and Claude forgets. agent-crew handles that with the state files, which are
  kept current and brought back after every compaction, so nothing important depends on a huge context. A full
  1M window would mean every turn re-reads up to a million tokens, which is expensive and often less focused. With
  the state files a smaller window does the same job better and for fewer tokens.

## Long chats

What we saw in daily use (observations from several projects, not a benchmark):

- **Stay in the same chat.** With its state files kept up to date, the lead picks up where it left off, even
  after a compaction: the summary lists what happened since `state.md` was last written, and the lead merges both
  and rewrites its files at once. Hooks remind it on every prompt while something is out of date, every time a
  subagent returns, and after every 30 minutes of actual work (idle time is not counted) since it last wrote its
  state, also in long runs without your prompts; it may update them any time on its own. Opening a new chat
  costs more, because the project, the decisions and the open work have to be explained and read in again.
- **If the AI starts to forget things or talk nonsense,** ask it to update `state.md` (and the agents' state
  files) first. That usually puts it back on track.
- **If that does not help, start a new chat.** The new session reads `state.md` and continues from it. In our use
  this was rare, and only after very long conversations.
- **Several chats at once work too.** Each chat claims tasks on the board (`owner: <chat-id>`) and hands work to
  another with a direct message (`SendMessage`); an idle chat starts working on it at once. Needs Claude Code
  2.1.234 or later on native Windows (2.1.224 on macOS / Linux); a chat that bypasses permission prompts holds
  inbound messages for your approval.

## Tested with

- **Claude Pro plan only.** The crew was built and used on a Claude Pro subscription. It has not been tested on
  other plans (Max, Team, Enterprise) or with API billing, and recommended settings for them (routing, compact
  windows, how often the optimizer runs) are not worked out yet. Reports from those plans are welcome.
- **Fable was not used.** Fable is not available on Pro, so in our use it ran neither as the lead nor as a
  subagent. The routing table has two optional `fable` rows (hardest designs, bugs opus failed on); if your plan
  has it, add `fable` to "Available models" in `USER.md` to use it for good, or just ask the lead ("use fable
  for this"): a direct request wins over the list. Untested as the lead or a subagent.
  See [Models](docs/models-and-cost.md).
- Windows with PowerShell 5.1; macOS / Linux only through the less tested `install.sh`.

## Documentation

- [Team files, overrides and shared notes](docs/team-files.md)
- [Hooks](docs/hooks.md) and the [RAM guard](docs/ram-guard.md)
- [Context windows and compaction](docs/context-windows.md)
- [Models and the cost ledger](docs/models-and-cost.md)
- [Autonomous team (opt-in)](docs/autonomy.md)
- [Generic rules and the evidence behind them](docs/RULES.md)
- [Results from real use](docs/results.md)
- [Tests and what is not verified yet](docs/testing.md)
- [CHANGELOG](CHANGELOG.md)

## Contributing

Issues and pull requests are welcome: bugs, field reports, new catalog roles, macOS / Linux testing. Read
[CONTRIBUTING.md](CONTRIBUTING.md) first; every pull request is reviewed by the maintainer before it is merged.

Plugin install is not supported (`.claude-plugin/plugin.json` exists only for `claude plugin validate`); use the
installers.

## A note from the maintainer

agent-crew exists so that those of us who build with Claude every day can work together a little better: get
more done with the same limits, lose less work to forgotten context, and spend our tokens where they matter.
Here's hoping that one day we all have unlimited tokens; until then, let's make the most of the ones we have.

If the project helps you, a star on GitHub helps others find it, and issues, field reports and pull requests are
how it improves. Thank you, and here's to building better together.

## License

[MIT](LICENSE)

# Changelog

All notable changes to agent-crew. The version is in `VERSION`; a project's
`.claude/team/PROJECT.md` records the version it was written for (`agent_crew_version`), and
the session-start hook says when it differs from the installed one.

## Unreleased

- README: who agent-crew is for and who does not need it, what it adds to plain Claude Code, what the installer changes
  on your machine, and that the lead picks the model and effort of every job it hands out.

## 1.2.3 - 2026-12-22

Fixes from a review of the whole repository, and current model prices.

- **A chat's notes are kept in the archive.** A chat closed for more than two weeks was archived and deleted in the same
  session start. The 14 days now count from the day it is archived.
- **`shell-guard` no longer stops ordinary commands**: `python -V`, a line continued with `\`, a here-document or
  quoted text with a line that says only `python`, a pipe continued on the next line, a script with an empty input.
- **Comments in front matter work.** `for: [coder]  # who` and `strict_mode: true  # locks`, as the templates show them,
  were read as part of the value and silently ignored. A ` #` in an unquoted value now starts a comment; quote the
  value to keep it.
- **Two chats no longer overwrite each other's board** when the `updated:` line is set: the file is locked meanwhile.
  Hooks that run in parallel can no longer reset a chat's status file.
- **Non-English text stays intact** in the messages of `check-caps`, `pre-compact` and `ram-guard`.
- **A project's own main agent is respected**: `"agent"` in the project's `.claude/settings.json` or in the user
  settings is no longer overridden with `lead`.
- **Installers.** Only backups the installer made are pruned, never yours. An unusual hook entry no longer leaves half an
  install: everything is tried in memory first. `install.ps1` and `install.sh` recognise each other's hooks.
  Uninstall removes the hook entries first, and every `.new` file it wrote. `install.sh` skips the Windows Store
  `python3` stub. The CHANGELOG is installed too, and the lead's update notice names it.
- **`CLAUDE_CONFIG_DIR`**: when it is set, a leftover `~/.claude` is no longer searched for agents or settings.
- **PowerShell 7**: the 30-minute work clock and `ledger.ps1 -Since` compare dates correctly (checked by unit tests of
  the date handling, not on a PowerShell 7 machine).
- A `.gitignore` in another encoding keeps its bytes; shared notes too long for a hook message are listed by path; the
  update notice is never cut off; `state_upkeep_every: 0` stops only the reminders.
- Docs corrected where they did not match the code.

- **Current prices.** `data/prices.json` had prices from memory, marked as a guess, from before the 5.5 and
  5.6 models. It now holds the list prices checked on 2026-12-22: Opus 4 / 20, Sonnet 2 / 10, Haiku 5.5
  0.10 / 0.50 and Fable 8 / 40 (USD per million tokens), with Opus 4.5 to 4.8, Sonnet 4 and 3, Haiku 4.5 and
  Fable 5.1 as overrides at their own prices. `mythos` is priced with the `fable` family. Cost and share
  figures from older ledgers change with this.
- **Exact ids, cloud ids and prompt-length tiers in the ledger.** An override can list exact model ids
  (`ids`), so Claude Opus 5, Sonnet 5 and Fable 5 keep their own prices next to their newer versions.
  Bedrock (`us.anthropic.…-v1:0`) and Vertex (`…@date`) ids are normalized before matching; before, they
  missed their overrides (Vertex Opus 4 was priced at the family price). An entry's optional `long_prompt`
  prices long requests on their own; Haiku 5.5 uses it above 100K prompt tokens.
- If your `prices.local.json` sets a `fable` family, it no longer reaches Fable 5 and 5.1 ids, which now have
  shipped overrides; use an `overrides` entry for those.
- Tests price with a frozen copy of the old table (`tests/fixtures/prices-frozen.json`), so a price update no
  longer breaks them, and one test checks the shipped table.

## 1.2.2 - 2026-12-16

No more restarts, and a guard against a disk-filling loop (both from the same video production project).

- **No restart after an update.** Claude Code loads the lead's file when a session starts, so after an update a
  running chat kept the old rules until the user closed and reopened it. `session-start` now records which lead file
  the chat loaded (`lead_loaded`, `crew_version` in `chats/<id>.json`); `state-upkeep` and `agent-return` tell the
  lead once, when the file changed, to read it again. Chats started before 1.2.2 compare with their start time.
- **No restart after setup or a hire.** A running session keeps the agent list it started with (tested: an agent file
  added mid-session was "not found", despite file watching). The lead now runs such an agent as a stand-in:
  `general-purpose` with a description starting `[<name>]` and a prompt that first reads the agent file.
  `routing-check`, `agent-return` and the ledger count a stand-in as that agent. `crew-bootstrap` ends by having the
  chat read the lead file and carry on as the lead instead of asking for a restart; the restart lines in `lead.md`,
  `crew-hire`, `RULES.md`, `autonomy.md` and the README are gone.
- **New hook `shell-guard`** (PreToolUse Bash/PowerShell, only for commands that name Python): blocks a Python
  started with nothing to run (a bare `python` / `python -`, or an empty here-document). In the project such a line
  in a background command opened Python's interactive prompt, which printed the same error in a loop until Claude
  Code stopped the task at 5 GB of output; it happened twice and left 10 GB in the temp folder on the system disk.
  Opt out with `shell_guard: off` in `USER.md`. `state-upkeep` also names any background output file over 200 MB.
- README: a paste-this-to-Claude install line.

## 1.2.1 - 2026-12-15

From two more days of real use (the same video production project; transcripts measured, not guessed):

- **Fix: a normal session never got most of the lead's instructions.** `session-start` pasted the whole `lead.md`
  (21 KB) plus the board into its output, 30-40 KB in all. Claude Code keeps a hook output in the context only up to
  about 10,000 characters; a longer one is saved to a file and the model sees a ~2 KB preview. In the project's last
  chat this happened at every start and every compaction, and the lead never opened the file: it worked from hook
  reminders alone, which explains much of the waste below.
  - `session-start` now adds `"agent": "lead"` to the project's `.claude/settings.local.json`, so Claude Code starts
    the main session as the lead: `lead.md` becomes the system prompt, whole, cached and kept through compactions. An
    existing `agent` key is left alone; opt out with `"lead_as_main_agent": false` in `.claude/team/session.json`.
  - Until that applies (it needs a session restart) a normal session gets a one-line pointer: read the lead file now,
    and again after a compaction.
  - Everything `session-start` prints is one message under 9000 characters (`Write-CappedOutput`): a board, chat file
    or notes that would push it over are replaced by "read <file>" pointers. A test keeps it under the limit.
- `lead.md` has no `tools:` list any more. As the main session a list would also switch off MCP servers (a browser,
  an editor bridge) and the other built-in tools the lead used; "nothing is forbidden" now holds for tools too.
  Strict mode is still enforced by its hook.
- `lead.md` "Stay responsive" (replaces the duplicate "When NOT to delegate" section), from measured turns: the lead
  sat in foreground renders, uploads and audio generation for 5-10 minutes each (about 4.5 hours over two days) and
  answered a question only after a 7-minute upload; it re-rendered a whole video five times for small fixes, ran
  trial and error in its own context and scanned a whole disk for a model file. Now: commands that may take more
  than a minute or two run in the background or go to an agent; a question is answered first; trial and error goes
  to an agent with a success check; only the changed parts are rebuilt; no disk-wide scans.
- `lead.md` "Cheap reading": do not read again a file whose current content is already in the context (the chat file
  was read 38 times in one chat); edit it directly.
- After updating: re-run the installer, then restart Claude Code in each project once (the first start writes the
  setting, the next one runs as the lead).

## 1.2.0 - 2026-12-12

From a day of real use (a video production project, one long chat across an account switch):

- `check-caps` also runs after a `Bash` / `PowerShell` command that names a team state file (`if` filters, so other
  commands start nothing). When the command wrote one in place (`sed -i`, `perl -i`, `tee`, `>` / `>>`,
  `Set-Content`, `Add-Content`, `Out-File`), it runs the cap checks and reminds the lead to use Edit or Write. Most
  state edits had been line-number `sed` commands, which skip Claude Code's changed-since-read check and the caps.
  Nothing is blocked.
- `check-caps` sets the `updated:` line of `state.md` and of a chat file to the real time in UTC after every write.
  The lead had written guessed times, once a day ahead; reminders no longer ask it to refresh the line.
- Open tasks on the board owned by a closed chat are part of the repeated upkeep reminder until they are taken
  over, handed on or closed. Before, they were listed once at session start and stayed with a closed chat.
- The full upkeep reminder and `lead.md` ask to rewrite Working on in the chat file and delete finished Next items:
  the chat file had kept "rejected" and "finish the set" lines next to "uploaded".
- Re-run the installer and restart Claude Code for the new hook entries.

## 1.1.1 - 2026-12-11

- The rules review in every full upkeep reminder also checks each rule's audience: one agent's rule belongs in its
  role file, a shared note's `for:` list names only the agents that use it (a `for: [all]` note that only some need
  is narrowed), and nobody misses a rule they need. Text only: open sessions pick it up without a restart.

## 1.1.0 - 2026-12-11

- **Rules get the same care as `state.md`.** The lead's lasting rules start in `.claude/team/shared/lead-rules.md`
  (`for: [lead]`, new template; printed at every start and after each compaction); the lead may add more shared
  notes for itself when a topic deserves its own file. File names under `.claude/team/` are always English.
- **Every full upkeep reminder reviews the rules** (contradictions, outdated or senseless rules, duplicates, rules
  the user gave recently, rules that ended up in `state.md`) and adds the lead's **own checklist**,
  `.claude/team/upkeep-checks.md` (new template): the lead adds a check whenever something keeps slipping or the
  user asks for one.
- README and docs explain why a 250k-400k compact window is recommended instead of the full 1M: forgetting happens
  at compaction, which the state files handle, so a smaller window does the job better for fewer tokens.
- `crew-bootstrap` creates `shared/lead-rules.md` and `upkeep-checks.md`.

## 1.0.0 - 2026-12-11

agent-crew now **adds features and forbids nothing by default**, keeps the lead's state current and small, and lets
several lead chats work in one project.

- **Standard mode forbids nothing.** The lead may edit, commit, push and merge; its rules are defaults (small jobs
  itself, role work to the role agent, code through a pull request) that it follows because they are cheaper and
  better, and it says in one line when it deviates. `coder` merges when the task says so. Report-only agents still
  write only reports, as their job, not by a hook. **Strict mode** (`strict_mode: true` in `PROJECT.md` or
  `USER.md`, announced by `session-start`) restores the old behaviour: the lead only orchestrates and `guard-paths`
  keeps it to the team files. `guard-paths` does nothing outside strict mode. The RAM guard and the session-link
  guard stay on in both modes (each can be switched off).
- **Two ways to start, both once per project** (README): `claude --agent lead` (the setup then writes
  `"agent": "lead"` into the project's settings, so plain `claude` opens as the lead afterwards), or a normal chat
  and "set up agent-crew" (`crew-bootstrap` now leaves the `agent` key out in that case).
- **A normal session is the lead.** `session-start` gives a session that was not started with `--agent lead` the
  lead's instructions (the project's or the user's `agents/lead.md`, without front matter), at start and again after
  every compaction, so both ways of starting behave the same. In strict mode `guard-paths` treats the main session
  as the lead even without an agent identity.
- **No extra lock for state files: Claude Code already has one.** Its Write tool refuses to overwrite a file that
  changed since it was read, and Edit applies to the current content (checked live). The lead and the subagents
  are told to write state files only with Edit / Write, never through a shell command.
- **New hook `routing-check`** (PreToolUse `Agent|Task`, the lead only): a subagent call must pass `model`, and
  `routing.md` must have a row naming the agent with that model or `current`; otherwise it is refused with the row to
  add (one line, also for a one-off choice). An agent started without a model inherits the session's model: in one
  real project a role meant for sonnet ran on opus and used two thirds of the budget. `routing_check: off` in
  `PROJECT.md` switches it off.
- **Chats wake each other.** Each chat writes its cross-session messaging name into its chat file (`messaging:`,
  from `ListAgents`); others hand it work with `SendMessage`, which starts a new turn in an idle chat (Claude Code
  2.1.234+ on Windows). The board keeps the record. `lead.md` gets the `ListAgents` tool.
- **Several chats in one project.** Each lead chat has its own state file `.claude/team/chats/<chat-id>.md`
  (`templates/chat.md`; caps 40 lines, 4000 characters) and a hook-kept status file `chats/<chat-id>.json`.
  `state.md` becomes the shared board: goal, open tasks with `owner: <chat-id>`, messages (`@<chat-id>`).
  `session-start` lists the other chats as `active` / `idle` / `closed` with their goal, the messages for this chat
  and the open tasks of closed chats. **New hook `session-end`** marks a chat closed; a crashed or killed chat is
  caught through its recorded process id and start time. Closed chats move to `chats/_archive/` after 3 days,
  deleted after 14. `chats/` is gitignored.
- **A work clock for long runs.** Edits, agent starts and returns and prompts of the main session are ticks; gaps
  over 5 minutes are idle and not counted, the minutes add up across bursts, and writing the chat file restarts the
  clock (the lead may update any time). After 30 minutes of work (`state_upkeep_minutes`, 0 = off) the full upkeep
  reminder comes and repeats every 5 minutes of work until the file is written: the every-5th-prompt reminder never
  fired when the user sent no prompts.
- **Reminders repeat until done, and the lead does not ask.** `state-upkeep` now checks on every prompt and repeats
  a short reminder while a problem is open (a file over its caps, a message for this chat, an agent state that
  disagrees); the full tidy-up comes every 5th prompt. `agent-return` appends the same. The text says it is
  housekeeping: fix it in this reply without asking the user, then tell the user one short line.
- **The lead keeps the subagents' state files** consistent with its own (archives finished ones, lists working ones).
- **`routing.md` model `current`** = the model the session runs on; the lead picks a row once per kind of job and
  changes it only on evidence. `check-team` never warns about `current`.
- `check-team` says when Claude Code keeps transcripts under 90 days (`cleanupPeriodDays`, default 30): the ledger and
  the retro only see that much history.

- **After a compaction the newer work wins.** `pre-compact` now gives the lead's compaction summary instructions
  (Claude Code uses PreCompact stdout for that): keep the goal, open tasks, running agent ids and report paths, and
  end with a section "Since state.md was last written". `session-start` then prints `state.md` as the *base*: the
  summary's newer part wins and the lead rewrites `state.md` before anything else. Before, a stale `state.md` was
  declared authoritative over the summary and could pull the lead back to old work after a long unattended run.
- **New hook `agent-return`** (PostToolUse `Agent|Task`, the lead only): every time a subagent starts in the
  background or returns, a one-line reminder to update `state.md`. `state-upkeep` only fires on user prompts, so
  long runs without prompts got no reminder at all.
- **`state.md` size cap.** New cap of 5000 characters next to the 50 lines (a line cap was beaten in practice by
  400-character lines). `check-caps` and `state-upkeep` report the size and lines over 200 characters until it is
  pruned; in strict mode `guard-paths` also denies a lead edit that would leave it over a cap and make it bigger.
- **Rules stay out of `state.md`.** `lead.md`, the template, `state-upkeep` and RULES say where they go: a shared note
  `for: [lead]` (printed at every start and after each compaction), `routing.md` Learned rules, a role file or
  `PROJECT.md`.
- **`state.md` vs the subagents' state files.** `state-upkeep` flags an agent whose own file says `Next: done` but is
  still listed, and one working in the last day but missing from `state.md`; ids also match by their first 8
  characters. Its reminder may now be up to 1500 characters.
- `agent-state/_archive/` is pruned after 7 days like `agent-state/`. `post-compact` marks subagent compactions
  (`agent=<type>-<id>`) and cuts each summary at 8000 characters.
- `install.sh` now registers `subagent-start` (it was missing) and `agent-return`.
- `templates/compact-instructions.md` is gone: it relied on a CLAUDE.md mechanism that is not documented; the
  `pre-compact` hook does the job.
- README: the crew table's models are defaults; the lead picks model and effort per job from `routing.md`.
- Update: `install.ps1 -Update` (adds the `routing-check`, `agent-return` and `session-end` hook entries), then restart Claude Code.
  Existing `state.md` files keep working as the board; move each chat's running agents into its chat file.

## 0.9.0 - 2026-12-10

- **`CLAUDE_CONFIG_DIR` is honoured everywhere.** `install.ps1` / `install.sh`, `check-team.ps1` and `ledger.ps1`
  default to `$CLAUDE_CONFIG_DIR` when it is set, else `~/.claude`. Before, with the variable set, `check-team`
  reported every user-level agent as missing, the ledger found no transcripts (so the retro, the optimizer and the
  trial budget had no numbers) and the skills pointed at a folder that did not exist. Agents and skills now define
  `$CREW` from the variable. New tests run all three with only `CLAUDE_CONFIG_DIR` set.
- **No upper bound on compact windows.** `lead_compact_window` was clamped to 100000-400000 and
  `agent_compact_windows` to 100000-1000000; now only the minimum (100000) remains. Recommended lead start is
  250000-400000 (template 300000); `1000000` means the model's full window, chosen by the user ("use 1M").
  The docs now say plainly that the project value beats a top-level `autoCompactWindow` in the user's
  `settings.json`.
- **`check-team`:** a roster without a `## Active` heading fails (it used to pass as "0 active agents" and skip
  every roster check); its table is still read so the other checks run. An `Agent` header column is accepted like
  `Name`. The trial model/effort warning skips trials whose Evidence starts with `user-approved`.
- `lead.md`: the user's direct request for a model ("use fable for this") wins over USER.md "Available models";
  a model under "Never use" needs one confirmation.
- `crew-bootstrap` adds `.claude/team/agent-state/` to the `.gitignore` lines; the roster template marks the core
  agents `user-approved` (as the bootstrap says).
- **Docs:** the README is a short overview with real results and tips for long chats (keep one chat, ask for a
  `state.md` update when the AI drifts, start a new chat only if that does not help), when to use it (big or multi-day projects; build the skeleton and pipeline first), shaping the team to the project (pick subagents at setup, add roles as the project grows), and what it was tested with (Claude Pro only; other plans and `fable` untested); the details moved to `docs/` (team files, hooks, RAM guard, context
  windows, models and cost, autonomy, testing, results from real use). New `CONTRIBUTING.md`, issue and pull request templates, `.github/CODEOWNERS`.
- Update: `install.ps1 -Update`. In a crew project, raise or lower `lead_compact_window` in
  `.claude/team/session.json` if you want something other than your current value.

## 0.8.0 - 2026-12-08

- **New hook `state-upkeep`** (UserPromptSubmit, fires in the main session, so for the lead only). It counts the
  prompts of each session in `.claude/team/.state-upkeep.json` (gitignored, newest 20 sessions; `crew-bootstrap`
  adds the line to the project's `.gitignore`, and the hook adds it to a git project when it first writes the file)
  and every 5th prompt (`state_upkeep_every` in `.claude/team/session.json`, `0` = off) adds a reminder of under
  about 1200 characters. The lead is to tidy `state.md` by editing it, not appending (archive finished lines,
  refresh stale ones, merge duplicates, add new decisions and requests, refresh `updated:`); it is told the line
  count against the cap, the `updated:` value and the hours since the last edit, and gets only the flagged
  sub-agent items: `.claude/agent-memory/*/MEMORY.md` over 60 lines or 12 KB, with dated lines older than 14 days
  or machine-specific absolute paths, and `.claude/team/agent-state/*.md` files older than a day whose agent is not
  in `state.md` (to move to `agent-state/_archive/`). Then one short line to the user. Costs one `powershell.exe`
  start per prompt.
- `check-team` warns about agent memories over 60 lines or 12 KB.
- `docs/RULES.md` 17a; `lead.md` "Keeping state" mentions the reminder.
- Update: `install.ps1 -Update` (adds the hook entry to `settings.json`), then restart Claude Code.

## 0.7.0 - 2026-12-05

- **Shared notes.** Knowledge several agents need lives once in `.claude/team/shared/<topic>.md` (front matter
  `for: [all]` or `for: [coder, reviewer]`, one-line `description`) instead of in every brief and every agent's
  memory. `subagent-start` adds the notes for an agent's name or `all` to its context (read-only agents too);
  `session-start` prints the lead's (`lead` or `all`) at start and after a compaction. Caps: 150 body lines per
  agent (the rest listed by path), `for: [all]` 60 lines in total. `check-team` warns about caps, notes without
  `for:` / `description` and names that match no agent. `crew-bootstrap` writes `shared/README.md` (new
  `templates/shared-README.md`); `lead.md`: name a note in a brief, never paste it; `crew-retro` and `crew-hire`
  move facts repeated across memories, role files and briefs into notes.
- **New default agent `optimizer`** (opus / high, `autoCompactWindow` 150000, `maxTurns` 80, report-only): every
  ~5 merged features and at the retro it finds repeating failure classes and token or time waste in reports,
  agent memories, team files, `git log` and the ledger, and writes at most 8 prioritized general fixes (root
  mechanism, fix in the shared tool, automatic check), measuring whether its previous report's items worked.
- **`reviewer` moved from the default team to `catalog/`** (unchanged). Code projects hire it back with `crew-hire`;
  `crew-bootstrap` offers it when the deliverable is code. Without it the coder's run of all checks is the gate.
  Templates (roster, routing), `lead.md`, `crew-retire` (core agents) and the docs follow. Upgrade: `install.ps1
  -Update` keeps an installed `~/.claude/agents/<name>.md` whose agent moved to the catalog as your own untracked
  file, so projects whose roster lists `reviewer` keep working; `check-team` points to the catalog when a roster
  agent has no file. Copy `catalog/reviewer.md` into those projects' `.claude/agents/` before deleting it.
- Fix: hook output was written in the console code page (cp857, cp1252, ...), so non-ASCII text in `state.md`
  (session-start) or in shared notes reached the model mangled. `subagent-start` now escapes non-ASCII in its
  JSON and `session-start` writes UTF-8.
- `docs/RULES.md`: 15a (shared notes) and 18a (close repeating failures as a class, periodic audit); rule 10
  now says to hire the reviewer in code projects.
- lead: role work goes to the role agent (its memory/state hold the lessons), small jobs excepted.
- Docs: five field lessons in `docs/RULES.md` (reviewer "try to disprove" briefs,
  shared generated files across parallel coders, resume after a 429, fresh agent after 2+ review rounds,
  whole-system test with real components) and a README "Field report". Observed once, not benchmarked.

## 0.6.0 - 2026-11-18

- Each agent has its own, smaller context window: shipped `autoCompactWindow` in the front matter (scout 100000,
  thinker / architect / reviewer 150000, coder 200000; catalog: docs-writer 120000, security-reviewer /
  tester / ui-reviewer 150000, perf-profiler 200000). Subagents no longer inherit a 1M window; turns re-read
  less and compaction comes before quality drops. The lead's own window is unchanged (`session.json`).
- The lead changes them per project without a pull request: `agent_compact_windows` in `.claude/team/session.json`
  (`{"coder": 180000}`, 100000-1000000, clamped). The session-start hook writes ONLY the `autoCompactWindow:` line
  into the front matter of the project's `.claude/agents/<name>.md` (atomic, skipped when unchanged); an agent
  without a project file keeps the shipped default. Warns when `CLAUDE_CODE_AUTO_COMPACT_WINDOW` overrides it.
  `check-team` validates the map and reports drift.
- Lead-managed compaction: new `scripts/agent-context.ps1` shows each subagent's current context, window, percent
  and auto-compactions from its transcript, with the advice `resume` or `handoff`. `lead.md`: check before every
  resume; at 60% of the window, after an auto-compaction or at a phase boundary, ask the agent for a 40-line handoff
  in `.claude/team/reports/` and continue with a fresh agent. Auto-compaction stays as the safety net.
- Every subagent keeps its own working state, like the lead's `state.md`: new SubagentStart hook `subagent-start`
  gives each agent that can write files `.claude/team/agent-state/<type>-<agent_id>.md` (Goal, Done, Next, Decisions,
  Files; at most 25 lines), updated at each milestone and re-read after a compaction summary. `pre-compact` inside a
  subagent asks the summary to keep that file (whether PreCompact fires for subagents is not documented).
  `guard-paths` lets report-only agents write it; session-start prunes files older than 7 days; it is added to
  `.gitignore`. A lead handoff now reuses it: fresh agent, "continue from <path>". `agent-context` shows the file.
- `crew-hire`: every project agent it creates gets an `autoCompactWindow` chosen from its job (100000-250000),
  so project-specific agents are sized per project by the crew itself, never shipped in this repo.

## 0.5.0 - 2026-10-28

- Opt-in autonomous team: `team_autonomy: ask | auto` (default `ask`) in the front matter of
  `~/.claude/team/USER.md`. `auto` takes effect ONLY from the user-level file; a project's `PROJECT.md` can only
  restrict it with `ask` (`auto` there is ignored and `check-team` warns); a missing, empty or unknown value is
  `ask`. With `auto` the lead hires on evidence as `trial` without asking (same 300+ word paste in 3+ briefs, a
  failure class that keeps slipping through, or a roster "Candidates later" condition that became true) and tells
  the user one line. Guardrails: one trial agent at a time and the 7-agent cap; a trial agent gets only small or
  medium jobs (sonnet / medium at most, one bounded task), a big job for it needs a one-line user OK; its weighted
  share of all usage since its hire date (new roster column `Since`, ledger `-Since`) must stay at or under 10% or it
  is retired; a trial with fewer than 3 uses after 5 merged features or 14 days is judged on what exists. After 3
  trial uses the lead marks it `kept` or retires it and tells the user. The `crew-retire` criteria run without
  asking only for agents the lead hired itself (Evidence starting `auto:`); their 0-spawn count starts at the hire
  date; a name retired in `auto` is not hired again for 10 merged features without new evidence. Core, bootstrap and
  user-approved agents still ask. Retiring means moving the row to Retired and no longer routing to it; deleting
  an agent file still asks. The roster row of an auto-hired agent is added in the same change as its file;
  until that PR is merged the hire is recorded in `state.md` under "Pending hire" and counts as the one trial
  agent. An agent kept after a trial keeps its `Since` date.
  Every automatic change gets one line under `routing.md` Evidence.
  Changed: `lead.md`, skills `crew-hire`, `crew-retire`, `crew-retro`, `crew-bootstrap` (its roles now start as
  `kept`, not `trial`), templates (`USER.md`, `PROJECT.md`, `roster.md` with `Since` and a "Candidates later"
  section, `routing.md`), README "Autonomous team", RULES 18.
  Also in `ask` mode (not strictly unchanged): "Candidates later" is a new hire trigger, `crew-retire` defines
  retiring as the roster move, and `check-team` has new warnings (more than one `trial` agent, a Status other than
  `trial` / `kept`, a trial without a valid `Since` or older than 14 days, a trial agent file with a model above
  sonnet or an effort above medium, a bad `team_autonomy` value). The warnings never fail the check.
  Upgrading: nothing breaks; without the key the mode is `ask`. A roster without the `Since` column still works
  (add the column for trials). To opt in add `team_autonomy: auto` to `~/.claude/team/USER.md` (the installer never
  overwrites it).

## 0.4.2 - 2026-10-18

- The lead owns its compact window: `.claude/team/session.json` (`lead_compact_window` 100000-400000 with a
  reason; new template, gitignored), first value picked by `crew-bootstrap` (guess guideline 150000-250000),
  adjusted later by the lead from `crew-retro` evidence without a pull request. The `session-start` hook copies it
  into `autoCompactWindow` of the project `.claude/settings.local.json` (only that key, atomic, skipped when
  unchanged, invalid file leaves settings untouched with a warning) and does not fight a value the user set
  (env `CLAUDE_CODE_AUTO_COMPACT_WINDOW`, user `modelSettings`, user top-level key). `check-team` validates the
  file, prints the effective value and which source wins, and warns about overrides and `idleCompaction: false`.
  The settings template no longer carries `autoCompactWindow`. README "Long sessions". `lead.md`: read report
  summaries, not whole reports; send a review's concrete fixes to the coder in one message.
  Upgrading a project: nothing breaks; without `session.json` the hook does nothing and `check-team` prints an INFO
  saying the lead should create it (copy `templates/session.json` into `.claude/team/`). With one, the hook adds it
  to the project `.gitignore` once. The hook edits `settings.local.json` as text (comments make it skip the file),
  never fights managed settings, the env var (also in an `env` block) or `modelSettings`, and replaces an old local
  350000 from earlier templates.

## 0.4.1 - 2026-10-18

- New hook `no-session-links`: denies `git commit`, `git commit-tree`, `gh pr create/edit/comment` and `gh issue`
  commands (Bash and PowerShell, registered with `if` filters) whose text or message/body file contains a
  session link (a `Claude-Session:` trailer or a `claude.ai/code/session` URL), unless USER.md has
  `allow_session_links: true`. Fails open. The `coder` agent now follows USER.md attribution rules over any harness
  attribution text.

## 0.3.2 - 2026-10-17

- Small adoptions from a comparison with Claude Code's own features. `check-team` warns when
  `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`, `CLAUDE_CODE_EFFORT_LEVEL`, `CLAUDE_CODE_SUBAGENT_MODEL` or
  `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` is set (environment or `env` block of user/project settings): they override
  or change routing. README and `lead.md` warn about agent teams. `scout` gets `omitClaudeMd: true`; `scout` and
  `reviewer` get `maxTurns` 40 / 80 (guesses, runaway guard). README: `fable` is an official alias, compaction
  settings noted as documented.
- `guard-paths`: an error while checking a lead write now denies it (it used to allow) with the full list of what
  the lead may write; other agents still fail open. Credential spots (`.npmrc`, `.aws`, `.config/gh`,
  `.docker/config.json`, `.netrc`, `.git-credentials`) are never grantable through a user `lead_writable` glob.

## 0.3.1 - 2026-10-17

- The lead may do small personal edits itself: optional `lead_writable` list (absolute or `~`-relative globs) in
  the front matter of `~/.claude/team/USER.md`, honoured by `guard-paths` for files outside the project. Never
  allowed even if listed: settings*.json, hooks, agent files, PROJECT.md, anything inside a git repository (also bare),
  anything in `~/.claude` except `notes/**`, shell profiles, `.ssh`, Startup, `.gitconfig`. Relative, drive-root and
  home-folder globs are ignored. The lead may now write only `~/.claude/team/reports/**` in the user team folder (not
  USER.md or ram-guard.json). 8.3 short names are expanded; errors in the user-list check deny.
  `check-team` warns about such entries. `lead.md` "When NOT to delegate" says the lead does these itself.

## 0.3.0 - 2026-10-17

- New hook `ram-guard` (PreToolUse): blocks starting new work when free physical memory is below the
  threshold of that kind of job; never kills anything. Defaults in `data/ram-guard.json` (subagent spawn
  1500 MB, headless `claude` 2500 MB: guesses), overridden by `~/.claude/team/ram-guard.json` and
  `<project>/.claude/team/ram-guard.json` (shipped < user < project); `"enabled": false` switches it off.
  Fails open on a bad config or unreadable memory.
- Trust boundary: the project file can only make things stricter (add kinds, patterns and tools, raise a
  threshold up to the user's `project_max_mb`, default 8000); lowering, disabling and `project_max_mb` in it
  are ignored with a warning. Patterns have a 200 ms match timeout; a shell kind without a valid pattern is
  skipped. The `claude -p` default pattern matches only at the start of a command (not in quotes or
  arguments).
- Latency: the Agent|Task entry is unconditional, the Bash and PowerShell entries carry Claude Code's hook
  `if` filter (`Bash(claude *)`...) built by the installers from the `hook_if` globs in the shipped and the
  user `ram-guard.json` (re-run the installer after changing them; `scan_all_commands` or a user shell kind
  without `hook_if` gives one unfiltered entry). The installer now builds the hook plan dynamically.
- `lead.md` says what to do on a block; `check-team` validates the `ram-guard.json` files. See the README
  section "RAM guard".
- `crew-common.ps1`: `Find-TeamRoot` and `Get-UserClaudeDirs` use .NET file checks instead of
  `Test-Path` (the first `Test-Path` call costs about 50 ms in Windows PowerShell).

## 0.2.2 - 2026-10-17

- `tests/e2e-bootstrap.ps1`: opt-in end-to-end test of `crew-bootstrap` with a real headless
  Claude Code run (not part of `tests/run.ps1`, spends real usage).
- `crew-bootstrap`: a non-interactive path (answers given in the request, or no AskUserQuestion):
  use the given answers, default the rest and say which. Interactive stays the default.
- `crew-bootstrap` fallback when writes to `.claude/team/` are refused: drafts go to
  `<project>/crew-bootstrap-drafts/` (named on a `DRAFTS:` line), not the OS temp folder: headless
  runs refuse temp paths too, so this fixes the real fallback as well as the e2e test.

## 0.2.1 - 2026-10-17

Review fixes for 0.2.0.

- A malformed `prices.local.json`, or an invalid entry in it (missing or non-numeric price, empty
  `match`), is skipped with a warning; the ledger never crashes on it.
- `check-team` reads both the new USER.md layout ("Available models:") and the old one
  ("Models available to me:", models comma separated and/or one per indented line, "Never use:"
  sub-bullet), accepts `tools:` as a comma string, flow list or block list, names the agent file
  in the Skill message, and warns when no available-models list is found.
- README: which family wins when two match, and that a local file cannot delete a base entry.
- Tests no longer read the real `~/.claude` (local price file, USER.md).

## 0.2.0 - 2026-10-17

- Model families instead of exact ids: `data/prices.json` is keyed by family (`opus`, `sonnet`,
  `haiku`, `fable`) with optional `overrides` by exact id or prefix. New versions of a known family
  never warn. Families are data (no family name in `ledger.ps1`); an unknown family is priced with
  a `default` weight and warned about once. Users add families in
  `~/.claude/team/prices.local.json`, merged over the installed file.
- Ledger: `Share %` column in every table and `-Mode usage|cost` (default `usage`: no dollars).
  `crew-retro` reports shares by default.
- Optional models: `USER.md` "Available models" / "Never use"; the lead uses only available
  models; `routing.md` has a Fallback column and two optional, untested `fable` rows. `check-team`
  warns (never fails) about a routing row whose model is unavailable and has no fallback.
- Fix: the `lead` agent lacked `Skill` in `tools:` and could not run any crew skill.
  `check-team` now fails a `lead` whose tools list lacks it.
- `crew-bootstrap` is documented as interactive, falls back to drafts in a temp path when writes
  to `.claude/team` are refused, and detects the default branch instead of assuming `main`.
- Rule 21: new agents, allowlists and skills load at session start; restart after installing or
  hiring.
- README: license badge and a "Models" section.

## 0.1.0 - 2026-10-17

First version.

- Agents: `lead`, `thinker`, `architect`, `coder`, `reviewer`, `scout`.
- Skills: `crew-bootstrap`, `crew-retro`, `crew-hire`, `crew-retire`.
- Catalog roles to hire from: `tester`, `ui-reviewer`, `security-reviewer`, `docs-writer`,
  `perf-profiler`.
- Templates for `.claude/team/` (`PROJECT.md`, `routing.md`, `roster.md`, `state.md`),
  user-wide `USER.md`, `settings.local.json`, and compact instructions.
- Hooks (PowerShell): `guard-paths`, `check-caps`, `pre-compact`, `post-compact`,
  `session-start`.
- Scripts: `ledger.ps1` (token and cost per agent type, model, effort), `check-team.ps1`.
- Installers: `install.ps1` (tested) and `install.sh` (best effort), with `-Update` and
  `-Uninstall`; file hashes are recorded so edited files are never overwritten.
- `docs/RULES.md`: the generic rules and the evidence behind them.
- Prices in `data/prices.json` are a best-knowledge guess and must be verified.
- The guard (`guard-paths`) resolves junctions and symlinks, never lets the lead edit `PROJECT.md`,
  settings or hook scripts, ignores the user-wide `~/.claude` folder as a project, and is registered
  once, in settings.json. The installer validates `settings.json` before changing anything, matches
  only its own exact hook commands, and keeps at most 3 backups. The ledger flags models without an
  exact price, warns about lines it could not parse, and labels every cost as an estimate.

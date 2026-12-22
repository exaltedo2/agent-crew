# Hooks

Back to the [README](../README.md).

The installer registers these hooks once, in the user's `settings.json`; they run from the installed copy
(`<Claude config folder>/agent-crew/hooks/`). All of them are PowerShell scripts that:

- do nothing in a folder without `.claude/team/` (a normal chat pays only the process start), except the three
  guards `ram-guard`, `no-session-links` and `shell-guard`, which work, and can block a command, in every folder;
- **fail open**: a broken hook never blocks work;
- read the hook JSON from stdin (`cwd`, `session_id`, `tool_input.file_path`, `agent_type`, `source`, `trigger`,
  `compact_summary`).

## Overview

| Hook | Event | In one line |
|---|---|---|
| `guard-paths` | PreToolUse `Edit\|Write\|MultiEdit\|NotebookEdit` | **Strict mode only:** keeps the lead and the report-only agents out of project files. Does nothing by default. |
| `routing-check` | PreToolUse `Agent\|Task` (the lead only) | Refuses a subagent call without `model`, or with a model no `routing.md` row gives that agent, and names the row to add. |
| `ram-guard` | PreToolUse `Agent\|Task`, and `Bash` / `PowerShell` with an `if` filter | Blocks new heavy work while free memory is low. See [RAM guard](ram-guard.md). |
| `no-session-links` | PreToolUse `Bash` / `PowerShell` with `if` filters `*git *`, `*gh *` | Blocks commits and PR/issue text that contain a Claude session link. |
| `shell-guard` | PreToolUse `Bash` / `PowerShell` with `if` filters `*python*`, `*py *`, `*py` | Blocks a Python started with no script and no input (bare `python`, an empty here-document), which loops in a background shell and fills the disk. |
| `check-caps` | PostToolUse, same matcher as `guard-paths`, and `Bash` / `PowerShell` with `if` filters on team file names | Warns when `state.md`, `routing.md`, `roster.md` or a chat file is over its cap, and about `state.md` lines over 200 characters; sets the `updated:` line to the real time; reminds to use Edit/Write when a shell command wrote a team file. |
| `agent-return` | PostToolUse `Agent\|Task` (the lead only) | Each time a subagent starts in the background or returns, reminds the lead to update `state.md`. |
| `pre-compact` | PreCompact | Snapshots `state.md` (newest 5 kept) and tells the summary what to keep, including what happened since `state.md` was last written; in a subagent, keeps its state file. |
| `post-compact` | PostCompact | Appends the trigger, who was compacted (lead or subagent) and the summary to `compact_log.md` (newest 20 kept). |
| `session-start` | SessionStart | Makes the project's main session start as the lead (`"agent": "lead"` in `settings.local.json`) and, until that applies, points a normal session to the lead file (also after a compaction); records which lead file version the chat loaded; registers the chat and lists the other chats, messages and orphan tasks; after a compaction prints the board and the chat file as the base; nags for the retro, syncs compact windows, prints the lead's shared notes. |
| `session-end` | SessionEnd | Marks the chat closed so the other chats know at once. |
| `subagent-start` | SubagentStart | Gives each writing subagent its own state file and every subagent its shared notes. |
| `state-upkeep` | UserPromptSubmit | On every prompt while a state problem is open, a short reminder until it is fixed; every 5th prompt, the full tidy-up reminder. Also says once when the lead file changed while the chat was open (read it again, no restart), and while a background command's output file is over 200 MB. |

## guard-paths (strict mode only)

agent-crew forbids nothing by default: this hook exits at once unless strict mode is on (`strict_mode: true` in the
front matter of `.claude/team/PROJECT.md` or of your `USER.md`). In strict mode the `session-start` hook tells the
lead, and:

- **The lead** may write only `.claude/team/**` (except `PROJECT.md`), `<config>/team/reports/**` (never `USER.md`
  or `ram-guard.json` there), the project's `lead_writable` globs from `PROJECT.md` and, outside the project, the
  optional `lead_writable` list in `<config>/team/USER.md` (absolute or `~`-relative globs, e.g. `~/.claude/notes/**`).
- Never writable by the lead, whatever the lists say: `PROJECT.md`, `settings*.json`, hook scripts, agent files,
  anything inside a git repository (work tree or bare) from the USER.md list, anything in the Claude config folder
  except `notes/**`, shell profiles, `.ssh`, Startup folders, `.gitconfig` and credential files (`.npmrc`, `.aws`,
  `.config/gh`, `.docker/config.json`, `.netrc`, `.git-credentials`). Relative globs and globs that start at a drive
  root or the home folder are ignored.
- 8.3 short names are expanded and junctions / symlinks resolved first. An error while checking a lead write
  denies it, and the message lists what the lead may write.
- **`state.md` cannot grow past its caps** (in standard mode this is only a warning from `check-caps` and
  `state-upkeep`). A lead edit that would leave `state.md` over 50 lines or 5000
  characters and make it bigger is denied, with instructions to prune first (finished items to
  `state-archive.md`, lasting rules to `shared/lead-rules.md`, long lines split). Edits that make it smaller
  always pass. A line cap alone was beaten in practice by 400-character lines.
- **Report-only agents** (thinker, architect, optimizer, reviewer, ui-reviewer, security-reviewer, perf-profiler,
  plus `report_only_agents` in `PROJECT.md`) may write only `.claude/team/reports/**`.
- Other agents are not restricted. A block is exit 2 with a reason.

## routing-check

Every subagent the lead starts must have its model written down. The call must pass `model`, and `routing.md` must
have a row whose job cell names the agent (`` (`coder`) ``, `coder:`) with that model or `current` (the model the
session runs on). Otherwise the call is refused with the row to add, e.g. `` | one-off review (`coder`) | opus | high | - | ``:
one line, also for a one-off choice. Without this, an agent started without a model inherits the session's model:
in one real project a role meant for sonnet ran on opus and used two thirds of the budget. Calls made by subagents
are not checked; `routing_check: off` in `PROJECT.md` switches it off; no `routing.md`, no check.

## no-session-links

Denies a `git commit` / `commit-tree` / `notes` / `tag` or `gh pr|issue create|edit|comment` whose text, or whose
`-F` / `--file` / `--body-file` file, contains a session link (a `Claude-Session:` trailer or a
`claude.ai/code/session` URL) that Claude Code's own attribution text can add. It finds the command anywhere in
the line (`git -C x commit`, `cd x && git commit`, `gh -R o/r pr create`). Allowed when
`allow_session_links: true` is in the front matter of `USER.md`. It does not see stdin (`-F -`).

## shell-guard

Denies a command that starts Python with nothing to run: a bare `python` / `python3` / `py` / `python -` that no pipe
or file feeds, or `python - <<'E'` whose here-document closes on the next line. Such a Python opens its interactive
prompt; in a background shell it cannot read the console size and prints the same error in a loop, and Claude Code
stops the task only when its output file reaches about 5 GB, which stays in the temp folder on the system disk (seen
twice in one project, 10 GB in all). `python -` fed by a pipe or `<`, `-c`, `-m`, a script and a non-empty
here-document are allowed. Opt out with `shell_guard: off` in the front matter of `USER.md`. `state-upkeep` also
names any background output file over 200 MB, so a loop that started some other way is found and cleaned up.

## No restart after setup, hire or update

Claude Code reads the agent list and the main agent's file when a session starts. `session-start` records in
`chats/<id>.json` which lead file the chat loaded (`lead_loaded`, `crew_version`); `state-upkeep` and `agent-return`
compare it with the file on disk and, when it changed (an update or an edit), tell the lead once to read it again.
An agent added after the chat started is run as a stand-in (`general-purpose`, description `[<name>] ...`);
`routing-check`, `agent-return` and the ledger count a stand-in as that agent.

## agent-return, pre-compact, post-compact, session-start, session-end

These keep the lead's state files current, which is what lets one chat run for a long time, and let several chats
work in one project:

- each chat has a status file `chats/<chat-id>.json` kept by the hooks (Claude Code process id and start time, last
  seen, ended) and its own state file `chats/<chat-id>.md` written by the lead; `state.md` is the shared board;
- a chat is `closed` when `session-end` marked it or its process is gone (a crash or a killed window is caught
  this way), `active` when seen in the last 10 minutes, else `idle`; closed chats not seen for 3 days move to
  `chats/_archive/`, deleted after 14 days;
- each chat writes its cross-session messaging name (`messaging: <name>`, from `ListAgents`) into its chat file;
  the others send it work directly with `SendMessage`, which starts a new turn in an idle chat;
- a line on the board containing `@<chat-id>` is the record of a message for that chat; a task with `owner: <chat-id>` whose chat
  is closed is shown to the others as an orphan to take over.


- **`check-caps` and shell writes.** After a write to `state.md` or a chat file, the hook sets its `updated:` line
  to the real time in UTC (in a real project the lead wrote guessed times, once a day ahead, and the compaction
  decides by them what is newer). It also runs after a `Bash` / `PowerShell` command whose text names a team state
  file (`if` filters `*state.md*`, `*chats/*`, `*routing.md*`, `*roster.md*`, `*lead-rules.md*`); when the command
  wrote one in place (`sed -i`, `perl -i`, `tee`, `>` / `>>`, `Set-Content`, `Add-Content`, `Out-File`) it runs the
  same checks and reminds the lead to use Edit or Write. In that project most state edits were line-number `sed`
  commands: they skip Claude Code's changed-since-read check, which keeps two chats from overwriting each other,
  and the cap checks. Nothing is blocked.
- **Work clock.** Every main-session edit (`check-caps`), agent start or return (`agent-return`) and prompt
  (`state-upkeep`) is a tick. Time between two ticks counts as work when the gap is at most 5 minutes; longer gaps
  are idle and not counted; the total adds up across bursts and starts again from 0 whenever the lead writes its
  chat file. After 30 minutes of work (`state_upkeep_minutes` in `session.json`; 0 = off) the full upkeep
  reminder comes, repeated every 5 minutes of further work until the file is written. This covers long runs in
  which you send no prompt. A run that only reads and runs shell commands, with no edit or agent, gives no ticks.
- `agent-return` fires when the lead's Agent call comes back (a foreground result, or a background launch). It
  adds one line: add the agent to Running agents, or remove it and note the outcome, with `state.md`'s line count
  and age. Calls made inside a subagent are ignored. This covers long runs in which you send no prompt, where
  `state-upkeep` never fires.
- `pre-compact` copies `state.md` to `snapshots/` and prints instructions for the compaction summary (Claude Code
  uses PreCompact stdout for that): keep the goal, open tasks, running agent ids and report paths, and end with a
  section "Since state.md was last written". Inside a subagent it asks the summary to keep that agent's state file.
- `post-compact` logs each compaction (trigger, `lead` or `agent=<type>-<id>`, summary cut at 8000 characters) to
  `compact_log.md`.
- `session-start`:
  - after a compaction, prints `state.md` as the base, tells the lead that the summary's newer part wins and to
    rewrite `state.md` before anything else;
  - on start / resume, asks for the retro when `.last-retro` is missing or over 7 days old or a team file is over
    its cap, and notes a version mismatch with `PROJECT.md` `agent_crew_version`;
  - copies the compact windows from `session.json` into the project settings (see
    [Context windows](context-windows.md));
  - prints the shared notes for the lead;
  - adds `"agent": "lead"` to the project's `.claude/settings.local.json` (an existing `agent` key there, in the project's
    `.claude/settings.json` or in your user settings is left alone;
    opt out with `"lead_as_main_agent": false` in `.claude/team/session.json`), so Claude Code loads the lead file
    as the system prompt from the next session start. Until then a normal session is told to read the lead file.
  - Everything it prints is one message under 9000 characters: Claude Code keeps a hook output in the context only
    up to about 10,000 characters and shows a short preview of a longer one. When the board, the chat file or the
    notes would push it over, they are replaced by "read <file>" pointers.

## subagent-start

Gives each subagent that can write files its own `.claude/team/agent-state/<type>-<id>.md` (Goal, Done, Next,
Decisions, Files; at most 25 lines), to re-read after a compaction, and gives every subagent the
[shared notes](team-files.md#shared-notes) meant for it. The whole message stays under 9000 characters (Claude Code
hides a longer hook output); notes that do not fit are listed by path.

## state-upkeep

Runs in the main session only (so for the lead). On **every** prompt it checks the state files; while something is
wrong (the board or the chat file over its caps, a message for this chat, an open task owned by a closed chat, an
agent state that disagrees with the state files) it adds a short reminder, repeated until the problem is gone, and the lead fixes it itself without
asking the user and tells the user one short line. It also counts the prompts of each session in
`.claude/team/.state-upkeep.json` (gitignored, newest 20 sessions), and every 5th prompt (`state_upkeep_every` in
`session.json`; `0` = off, which also stops the short reminders but not the work clock, the update notice or the
large-output warning) it adds the full reminder (under 2000 characters):

- with the Edit tool, edit `state.md` instead of appending (archive finished lines, refresh stale ones, merge
  duplicates, add new decisions) and the chat file (rewrite Working on, delete finished Next items), with the
  board's line count, its `updated:` value and the hours since the last edit;
- check the subagents: it lists only `.claude/agent-memory/*/MEMORY.md` files over 60 lines or 12 KB, with lines
  dated over 14 days ago or machine-specific absolute paths, and `agent-state/*.md` files older than a day whose
  agent id is not in `state.md` (to move to `agent-state/_archive/`);
- compare `state.md` with the subagents' state files: an agent whose own file says `Next: done` but is still
  listed in `state.md`, and one that wrote its file in the last day, is not done, and is missing from `state.md`;
- review the lead's rules (`shared/lead-rules.md` and its other shared notes): contradictions, outdated or
  senseless rules, duplicates, rules the user gave recently; and the audience of every rule: one agent's rule in
  its role file, a `for:` list no wider than the agents that use it;
- the lead's own checks: every line of `.claude/team/upkeep-checks.md` (at most 12 lines, 700 characters), a
  checklist the lead extends itself when something keeps slipping;
- keep rules out of `state.md`: a lasting rule or must-not-forget fact goes to `shared/lead-rules.md`
  (printed at every start and after every compaction) or `routing.md` Learned rules.

## Limits

- `guard-paths` sees only the **file-edit tools**. The lead, optimizer, reviewer, security-reviewer and
  perf-profiler also have Bash or PowerShell, and a file written through those is not seen. For the lead it is
  forbidden by its prompt, not by the hook: a guard rail against mistakes, not a sandbox.
- The lead can never edit `PROJECT.md`, `.claude/settings*.json` or hook scripts with the edit tools, so it cannot
  widen its own rights or switch the guard off; those changes go through the coder.
- The identity check relies on the hook input field `agent_type`; without it the guard allows.
- `install.ps1 -NoSettings` means no hooks at all, so no guard.
- Waking an `idle` chat uses Claude Code's cross-session messaging (`SendMessage` to the chat's `messaging:` name):
  Claude Code 2.1.234+ on native Windows, 2.1.224+ elsewhere; a chat that bypasses permission prompts holds inbound
  messages for the user's approval; a WSL session and a native Windows session cannot reach each other. The board
  line stays the record.
- **Cost:** every hook is a fresh `powershell.exe` start, about 300-350 ms even when it does nothing (measured on
  one Windows machine). An Edit or Write pays for two (guard before, caps after), about 0.7 s. `state-upkeep` adds
  one start to every prompt, `agent-return` one to every subagent the lead starts. `ram-guard` costs about 0.5 s, which is why its shell entries have an `if` filter.

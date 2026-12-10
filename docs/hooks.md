# Hooks

Back to the [README](../README.md).

The installer registers these hooks once, in the user's `settings.json`; they run from the installed copy
(`<Claude config folder>/agent-crew/hooks/`). All of them are PowerShell scripts that:

- do nothing in a folder without `.claude/team/` (a normal chat pays only the process start);
- **fail open**: a broken hook never blocks work;
- read the hook JSON from stdin (`cwd`, `session_id`, `tool_input.file_path`, `agent_type`, `source`, `trigger`,
  `compact_summary`).

## Overview

| Hook | Event | In one line |
|---|---|---|
| `guard-paths` | PreToolUse `Edit\|Write\|MultiEdit\|NotebookEdit` | Keeps the lead and the report-only agents out of project files. |
| `ram-guard` | PreToolUse `Agent\|Task`, and `Bash` / `PowerShell` with an `if` filter | Blocks new heavy work while free memory is low. See [RAM guard](ram-guard.md). |
| `no-session-links` | PreToolUse `Bash` / `PowerShell` with `if` filters `*git *`, `*gh *` | Blocks commits and PR/issue text that contain a Claude session link. |
| `check-caps` | PostToolUse, same matcher as `guard-paths` | Warns when `state.md`, `routing.md` or `roster.md` is over its line cap. |
| `pre-compact` | PreCompact | Snapshots `state.md` (newest 5 kept); in a subagent, keeps its state file in the summary. |
| `post-compact` | PostCompact | Appends the trigger and summary to `compact_log.md` (newest 20 kept). |
| `session-start` | SessionStart | Re-prints `state.md` after a compaction, nags for the retro, syncs compact windows, prints the lead's shared notes. |
| `subagent-start` | SubagentStart | Gives each writing subagent its own state file and every subagent its shared notes. |
| `state-upkeep` | UserPromptSubmit | Every 5th prompt, reminds the lead to tidy `state.md` and the subagents' memories. |

## guard-paths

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
- **Report-only agents** (thinker, architect, optimizer, reviewer, ui-reviewer, security-reviewer, perf-profiler,
  plus `report_only_agents` in `PROJECT.md`) may write only `.claude/team/reports/**`.
- Other agents are not restricted. A block is exit 2 with a reason.

## no-session-links

Denies a `git commit` / `commit-tree` / `notes` / `tag` or `gh pr|issue create|edit|comment` whose text, or whose
`-F` / `--file` / `--body-file` file, contains a session link (a `Claude-Session:` trailer or a
`claude.ai/code/session` URL) that Claude Code's own attribution text can add. It finds the command anywhere in
the line (`git -C x commit`, `cd x && git commit`, `gh -R o/r pr create`). Allowed when
`allow_session_links: true` is in the front matter of `USER.md`. It does not see stdin (`-F -`).

## pre-compact, post-compact, session-start

- `pre-compact` copies `state.md` to `snapshots/`. Inside a subagent it asks the summary to keep that agent's
  state file path and content.
- `post-compact` logs each compaction (trigger and summary) to `compact_log.md`.
- `session-start`:
  - after a compaction, prints `state.md` and says it is authoritative over the summary;
  - on start / resume, asks for the retro when `.last-retro` is missing or over 7 days old or a team file is over
    its cap, and notes a version mismatch with `PROJECT.md` `agent_crew_version`;
  - copies the compact windows from `session.json` into the project settings (see
    [Context windows](context-windows.md));
  - prints the shared notes for the lead.

## subagent-start

Gives each subagent that can write files its own `.claude/team/agent-state/<type>-<id>.md` (Goal, Done, Next,
Decisions, Files; at most 25 lines), to re-read after a compaction, and gives every subagent the
[shared notes](team-files.md#shared-notes) meant for it.

## state-upkeep

Runs in the main session only (so for the lead). It counts the prompts of each session in
`.claude/team/.state-upkeep.json` (gitignored, newest 20 sessions). Every 5th prompt (`state_upkeep_every` in
`session.json`; `0` = off) it adds a reminder of under about 1200 characters:

- edit `state.md` instead of appending (archive finished lines, refresh stale ones, merge duplicates, add new
  decisions, refresh `updated:`), with its line count, its `updated:` value and the hours since the last edit;
- check the subagents: it lists only `.claude/agent-memory/*/MEMORY.md` files over 60 lines or 12 KB, with lines
  dated over 14 days ago or machine-specific absolute paths, and `agent-state/*.md` files older than a day whose
  agent id is not in `state.md` (to move to `agent-state/_archive/`).

## Limits

- `guard-paths` sees only the **file-edit tools**. The lead, optimizer, reviewer, security-reviewer and
  perf-profiler also have Bash or PowerShell, and a file written through those is not seen. For the lead it is
  forbidden by its prompt, not by the hook: a guard rail against mistakes, not a sandbox.
- The lead can never edit `PROJECT.md`, `.claude/settings*.json` or hook scripts with the edit tools, so it cannot
  widen its own rights or switch the guard off; those changes go through the coder.
- The identity check relies on the hook input field `agent_type`; without it the guard allows.
- `install.ps1 -NoSettings` means no hooks at all, so no guard.
- **Cost:** every hook is a fresh `powershell.exe` start, about 300-350 ms even when it does nothing (measured on
  one Windows machine). An Edit or Write pays for two (guard before, caps after), about 0.7 s. `state-upkeep` adds
  one start to every prompt. `ram-guard` costs about 0.5 s, which is why its shell entries have an `if` filter.

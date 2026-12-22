# Project team files, overrides and shared notes

Back to the [README](../README.md).

## What lives in a project: `.claude/team/`

| File | Purpose | Cap |
|---|---|---|
| `PROJECT.md` | written by the coder, never by the lead. Front matter (`agent_crew_version`, `lead_writable` (default empty), `direct_to_main`, `report_only_agents`, optional `team_autonomy: ask`) + Context, Commands, Hazards, Conventions, Decision policy, Lead may run | |
| `routing.md` | model and effort per job, Evidence, Learned rules | 150 lines |
| `roster.md` | active agents (why, evidence, trial/kept, uses, hire date for trials, retire criterion), retired | 80 lines |
| `state.md` | the shared board of all lead chats: goal, open tasks with `owner: <chat-id>`, messages between chats (`@<chat-id>`), pending decisions, index. Not a log. | 50 lines, 5000 characters |
| `chats/<chat-id>.md` | one lead chat's own state: goal, current work, running agents, next steps (template `templates/chat.md`); `chats/<chat-id>.json` next to it is kept by the hooks (gitignored) | 40 lines, 4000 characters |
| `shared/lead-rules.md` | the lead's lasting rules and must-not-forget facts (`for: [lead]`, printed at every start and after each compaction); reviewed at every full upkeep | shared-note caps |
| `upkeep-checks.md` | the lead's own checklist: each line is added to every full upkeep reminder; the lead extends it | 12 lines, 700 characters used |
| `roles/<agent>.md` | optional rule addendum for one agent | |
| `shared/<topic>.md` | knowledge several agents need, kept once (see [Shared notes](#shared-notes)); `shared/README.md` explains the format | `for: [all]` 60 lines in total, 150 per agent |
| `session.json` | the lead's compact window and per-agent windows (gitignored), see [Context windows](context-windows.md) | |
| `agent-state/` | one working-state file per writing subagent (gitignored) | 25 lines each |
| `reports/` | long agent output (gitignored); agents return the path | |
| `snapshots/`, `compact_log.md`, `.last-retro`, `.state-upkeep.json` | hook output (gitignored) | |

`scripts/check-team.ps1 -Project .` validates caps, that active roster agents have agent
files, at most 7 active agents, and one-line agent descriptions; it warns when more than one agent is
`trial`, about a trial that is too old or sets a high model/effort, about a bad `team_autonomy` value, and
about shared notes over their caps, without front matter, or naming an agent that does not exist. A roster
without a `## Active` heading fails. The trial model/effort warning skips trials whose Evidence starts with
`user-approved`.

## Precedence and project overrides

Claude Code resolves an agent or skill of the same name in this order:
**project `.claude/agents/` > user `~/.claude/agents/` > plugin**. So:

- To change an agent for one project only, put a file with the same name in the project's
  `.claude/agents/` (it replaces the user-level one completely), or, usually better, add a
  small **role addendum** `.claude/team/roles/<agent>.md`: every crew agent reads its own
  addendum, so you only write what differs.
- Project facts (commands, hazards, branching, who merges) go in `.claude/team/PROJECT.md`.
- Chat language and personal preferences go in `~/.claude/team/USER.md`. On the language of
  the chat USER.md wins; on repository content PROJECT.md wins.
- `team_autonomy` (`ask` | `auto`, see "Autonomous team") is enabled only in USER.md; PROJECT.md can
  only restrict it to `ask`.

Plugin install is **not supported**: `.claude-plugin/plugin.json` only exists so
`claude plugin validate` can check the folder. The hooks are registered in the user's
settings.json by the installer and run from the installed copy. Use the installers.

## Shared notes

Knowledge that several agents need (a hazard, a lock file, a commit rule) should not be pasted into every
brief or copied into each agent's memory: that costs tokens at every start, and the copies drift apart.
It lives once, in `.claude/team/shared/<topic>.md`:

```
---
for: [coder, tester]       # agent names, or [all] = every agent and the lead
description: one line
---
- the facts, short
```

The `subagent-start` hook adds the notes whose `for:` names the agent (or `all`) to each subagent's context
(read-only agents too); the `session-start` hook prints the lead's (`lead` or `all`) at start and after a
compaction. `README.md` in that folder is the format description and is never passed on. Caps: the notes
one agent receives are cut at 150 body lines or about 9000 characters (the rest are listed by path for the agent to read when it
needs them) and the `for: [all]` notes should stay under 60 lines in total; `check-team` warns about both,
about notes without `for:` or `description`, and about names that are no active agent, agent file or
built-in type. The lead writes the notes, names them in briefs instead of pasting them, and `crew-retro`
and the `optimizer` look for facts copied between agents' memories and role files to move here. A rule
that already has a home in the project's docs stays there; the note points to it.

## Settings template

`templates/settings.local.json` (written by the bootstrap into a project's
`.claude/settings.local.json`) contains `"agent": "lead"` and `"idleCompaction": true`
(a documented setting; compacts an idle session before the prompt cache expires). The compact
window is not in it: see [Context windows](context-windows.md).

## Bootstrap is interactive

`crew-bootstrap` writes under `.claude/team/`, which Claude Code treats as sensitive: you approve
the first writes. A headless run (`-p` with `acceptEdits`) refuses them; the skill then writes its
drafts to a temp path and tells you which files to approve or copy (or hands them to the `coder`).
It detects the repo's default branch (`origin/HEAD`, else the current branch) instead of
assuming `main`.

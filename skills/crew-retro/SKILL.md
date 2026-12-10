---
name: crew-retro
description: Periodic retrospective of the agent team. Measures real token cost with the ledger, updates routing Evidence and roster uses, prunes the team files under their line caps, proposes hires and retirements (or makes them itself when team_autonomy is auto), and offers generic lessons upstream. Use when the session-start hook says the retro is due.
---

# crew-retro

Run by the lead. `$CREW` is the `agent-crew` folder of the Claude config folder: `$CLAUDE_CONFIG_DIR/agent-crew` when that
variable is set, else `~/.claude/agent-crew`. In PowerShell:
`$CREW = if ($env:CLAUDE_CONFIG_DIR) { "$env:CLAUDE_CONFIG_DIR\agent-crew" } else { "$HOME\.claude\agent-crew" }`.
`~/.claude` below means that same config folder.
Edit only `.claude/team/` files other than `PROJECT.md` yourself; a change to `PROJECT.md` (or any
project file) is a `coder` job. Be short: this is housekeeping, not a report.

## 1. Measure

Run the ledger for the period since the last retro (read `last_retro` in `roster.md`; if
it says `never`, use the whole history):

```
powershell -NoProfile -File "$CREW\scripts\ledger.ps1" -Project . -Since <date> -Format md
```

Add `-Alias old=new` for agents that were renamed. The ledger gives, per agent type, model
and effort, the spawn counts and the **share of usage** (each row's cost weighted by model
price, divided by the total; this is what matters under subscription limits). Report shares
by default. Add `-Mode cost` and report dollars only if PROJECT.md or USER.md says the user
pays per token. A warning "unknown model family" means a model the price file does not know:
tell the user to add its family to `~/.claude/team/prices.local.json` (docs/models-and-cost.md). Remember: `subagent_tokens` in notifications is a
context size, not spend; only the ledger is spend.

Also read the lead's own rows (main session, not subagents) in the ledger output or the session
transcript usage: the typical context size per turn and how often it was compacted. Report both in
one line. If the evidence says the window is wrong (contexts stay far below it and never compact:
lower it; compacted several times in a short span and lost state: raise it; at least 100000, no upper
bound; keep a value the user asked for unless they agree to change it), edit `.claude/team/session.json` yourself (`lead_compact_window`, `reason`, `updated`)
and tell the user in one line. No pull request and no approval: the session-start hook copies the
value into `.claude/settings.local.json` at the next session start. That project value beats a top-level
`autoCompactWindow` in the user's own `settings.json`; only an env var, `/autocompact` (`modelSettings`) or
managed settings beat it, and then the hook leaves settings alone. `check-team` says which value wins.

Subagents too: run `$CREW/scripts/agent-context.ps1 -Last 30` and report agents that auto-compacted mid-task
(raise that agent's window) or always finished far below it (lower it). Change project agents through
`agent_compact_windows` in `session.json` (same rules: at least 100000, no upper bound); for a shipped agent propose a pull request.

Process audit: if `optimizer` is on the roster and its newest report
(`.claude/team/reports/*-optimizer.md`) is older than this retro period or ~5 merged features, run it now
(routing row, usually opus/high) and use its task list in steps 3-5. Read only its summary and list.

## 2. Update the evidence

- `routing.md` "Evidence": add one line per useful measurement or finding (what was tried,
  cost, result). Change a routing row only if the evidence supports it, and tell the user
  in one line.
- `roster.md`: set each agent's `Uses` from the ledger spawn counts; set `trial` agents with
  3 or more uses to `kept` or propose their retirement (with `team_autonomy: auto`, decide it
  now: step 4). Keep the roster `Since` column true: the hire date for each `trial` and for each agent kept after an automatic trial (never reset it), `-` for the others.

## 3. Prune under the caps

Caps: `state.md` 50 lines, `routing.md` 150, `roster.md` 80. For each file over its cap, or
holding old items: move knowledge to its cold home instead of deleting it.
- finished work: delete from `state.md`;
- hazards and conventions that are stable: `PROJECT.md` (a coder job);
- how the project works: the project's own docs (a coder job);
- agent-specific rules: `.claude/team/roles/<agent>.md`;
- old evidence lines: merge several into one rule under "Learned rules", drop the rest.

Shared notes (`.claude/team/shared/`, format in its `README.md`): look for the same fact in two or more of
the agent memories (`.claude/agent-memory/*/MEMORY.md`), role addenda (`.claude/team/roles/*.md`) and your
recent briefs, plus the optimizer's shared-note candidates. Move each such fact into one note with the
right `for:` list and replace the copies with a one-line pointer (`see .claude/team/shared/<topic>.md`):
role addenda yourself, agent memories through that agent or a `coder` job. A rule whose home is a
project doc stays there; the note points to it. Keep `for: [all]` under 60 lines in total and each
agent's notes under 150 (`check-team` warns); delete notes that are no longer true.

## 4. Team changes

Look at the roster against the ledger. First read `team_autonomy`: `auto` only if USER.md says so and
PROJECT.md does not say `ask`; otherwise `ask`.

`ask`: propose, do not do:
- hire: via the `crew-hire` skill (same 300+ word paste in 3+ briefs, a failure class that keeps
  slipping through, or a roster "Candidates later" condition that became true);
- retire: via the `crew-retire` skill (0 spawns in 5 merged features or redundant).
Ask the user for a one-line OK for each.

`auto`: do it for agents you hired automatically, and tell the user one line per change; do not ask:
- hire on those triggers as `trial` (one trial at a time, 7-agent cap, no re-hire of a name retired in
  `auto` within 10 merged features without new evidence), by the rules in `crew-hire`;
- a `trial` agent with 3 or more uses: compare its results with the trigger (did it catch the failure
  class, did it remove the repeated paste, is it cheaper than the baseline) and its weighted share of all
  usage since its `Since` date (ledger `-Since`; over 10%: retire). Then set `kept` or retire it via
  `crew-retire`. A trial with fewer than 3 uses after 5 merged features or 14 days is judged on what
  exists; unused means retire;
- retire an automatically hired agent by the `crew-retire` criteria (0 spawns in the 5+ features merged
  since its hire, or redundant).
Core, bootstrap and user-approved agents are still only proposed. Add one line under `routing.md` Evidence
for each change (what, why, cost). Deleting an agent file still asks the user.

## 5. Generic lessons

List lessons that are not about this project (rules about delegation, cost, briefs, hooks,
models). Compare with `$CREW/docs/RULES.md` and skip ones already there. If there are any, propose an upstream pull request to
`exaltedo2/agent-crew`: show the user the lessons stripped of costs, names, paths and any
project content (one line each). After a one-line OK, hand it to the `coder` with that text
as the task (a branch in a clone of agent-crew, never `main`). If the user says no, drop it.

## 6. Finish

Write the current ISO timestamp into `.claude/team/.last-retro` and into `roster.md`
`last_retro:`. Run `check-team.ps1 -Project .` and fix violations. Tell the user in at most
8 lines: cost headline (top agent types), what you pruned, what you propose (`auto`: what you changed).

# Context windows and compaction

Back to the [README](../README.md).

Every turn re-reads the whole context, so a session that never compacts gets expensive. agent-crew gives the
lead and each subagent its own compaction point (`autoCompactWindow`, in tokens) and keeps working state in files
that survive a compaction.

## The lead's window

| | |
|---|---|
| Where | `.claude/team/session.json`: `{"lead_compact_window": 300000, "reason": "...", "updated": "..."}` (gitignored) |
| Recommended start | **250000-400000** (smaller repo and short tasks 250000, typical 300000, large repo with long design talks 400000) |
| Full window | `1000000` (or any value at or above the model's window): compact only when the context is full. Costs more per turn. |
| Minimum | 100000 (a lower value is raised to it, with a warning) |
| Upper bound | none |

- `crew-bootstrap` writes the first value and tells you; ask the lead for another one at any time ("use 1M").
- `crew-retro` compares it with the lead's real context per turn and its compactions, and the lead adjusts it,
  telling you in one line (it keeps a value you asked for unless you agree). No pull request.
- The `autoCompactWindow` in an agent's front matter does **not** apply when that agent is the main session
  (`claude --agent lead`); that is why the lead's window lives in settings.

### How it reaches Claude Code

The `session-start` hook copies the value into `autoCompactWindow` of the project's `.claude/settings.local.json`.
It touches no other key: the file is edited as text (only the number is replaced, or the key is inserted after
the opening brace), a file with comments is left alone with a warning, and the write is atomic. It also adds
`.claude/team/session.json` to the project `.gitignore` once. The value takes effect from the next session start.

### What wins

Claude Code's order, highest first:

1. managed (policy) settings;
2. the env var `CLAUDE_CODE_AUTO_COMPACT_WINDOW` (process environment or the `env` block of a settings file);
3. the `--autocompact` flag;
4. `modelSettings.<model>.autoCompactWindow` (written by `/autocompact`);
5. top-level `autoCompactWindow`: project local > project > **user**.

So in a crew project, the project value beats a top-level `autoCompactWindow` in your own `settings.json`. To use
the full window there, set `lead_compact_window` to `1000000` (or ask the lead to). If the hook finds 1-4 it does
not fight them: it leaves settings alone and says which value wins. The `--autocompact` flag cannot be seen by
scripts. `check-team` prints the effective value and its source.

### Why 250k-400k is recommended

In practice a long chat goes wrong at compaction, not because the window is too small: the summary drops details
and Claude forgets what it was doing. agent-crew prevents that with the state files (the chat file and the board),
which the hooks keep current and print again after every compaction, with the summary told to list everything newer
than them. So nothing important depends on keeping the whole conversation in context. A full 1M window makes every
turn re-read up to a million tokens, which costs more and is often less focused; with the state files a
250k-400k window does the same job better for fewer tokens. If you still prefer the full window, ask the lead
("use 1M").

## Subagent windows

Every crew agent ships an `autoCompactWindow` in its front matter: scout 100000, thinker / architect / optimizer
150000, coder 200000, catalog reviewer 150000. A subagent's task rarely needs more, and a smaller context is
cheaper on every turn. The field can only lower the model's window; `CLAUDE_CODE_AUTO_COMPACT_WINDOW` replaces it.

The lead overrides it per project with `agent_compact_windows` in `session.json` (`{"coder": 180000}`; at least
100000, no upper bound). The `session-start` hook writes only that line into the project's
`.claude/agents/<name>.md`; an agent with only a user-level file keeps the shipped default.

## Lead-managed compaction

- Each writing subagent keeps `.claude/team/agent-state/<type>-<id>.md` (Goal, Done, Next, Decisions, Files), so
  an auto-compaction loses nothing.
- Before resuming an agent the lead runs `scripts/agent-context.ps1` (current context, window, percent and
  auto-compactions per subagent transcript). At 60% of the window, after an auto-compaction or at a phase boundary
  it asks the agent to update its state file and continues with a fresh agent. Claude Code's own auto-compaction
  stays as the safety net.
- Before the lead's own compaction, `pre-compact` asks the summary to keep the goal, open tasks, running agent ids
  and report paths, and to list everything that happened after `state.md` was last written. After it,
  `session-start` prints `state.md` as the base; the summary's newer part wins and the lead rewrites `state.md`
  at once.
- During long runs without user prompts, `agent-return` reminds the lead to update `state.md` every time a
  subagent starts in the background or returns.

## Idle compaction

`idleCompaction` (in the settings template, default true) compacts a session idle for about 54 minutes (the 1 h
cache lifetime) instead of re-reading the whole context cold. `check-team` warns when it is `false`.

## Long chats in practice

Observations from daily use in several projects (not measured):

- Keeping one chat going works well as long as `state.md` is current: the `state-upkeep` hook reminds the lead
  every 5th prompt, and after a compaction the `session-start` hook prints `state.md` as the source of truth. A new
  chat costs more tokens, because the project and the open work have to be read in again.
- When the AI starts to forget or to make things up, ask it to update `state.md` and the agents' state files.
  That usually fixes it.
- When it does not, start a new chat: it continues from `state.md`. This was rare, and only after very long
  conversations.

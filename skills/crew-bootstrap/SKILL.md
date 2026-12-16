---
name: crew-bootstrap
description: Sets up the agent team in a project that has no .claude/team folder yet. Reads the project, asks about five questions, proposes a minimal roster, and writes .claude/team/ from the agent-crew templates. Use when the lead finds .claude/team missing.
---

# crew-bootstrap

Run by the lead, once per project. `$CREW` is the `agent-crew` folder of the Claude config folder: `$CLAUDE_CONFIG_DIR/agent-crew` when that
variable is set, else `~/.claude/agent-crew`. In PowerShell:
`$CREW = if ($env:CLAUDE_CONFIG_DIR) { "$env:CLAUDE_CONFIG_DIR\agent-crew" } else { "$HOME\.claude\agent-crew" }`.
`~/.claude` below means that same config folder.
It holds `templates/`, `catalog/`, `scripts/`, `VERSION`. If `$CREW` does not exist, tell the user to run the agent-crew installer and stop.

Bootstrap is **interactive**: Claude Code treats writes under `.claude/` as sensitive, so
the user must approve the first writes to `.claude/team/` (a headless run with `-p` and
`acceptEdits` refuses them). Say this up front.

If `.claude/team/` already exists, do not overwrite anything: say so and stop (the user
may ask for a repair; then work file by file and ask before each change).

## 1. Read the project (no questions yet)

Read what exists: `README*`, `CLAUDE.md`, `AGENTS.md`, `CONTRIBUTING.md`, CI workflows
(`.github/workflows`), build files (`package.json`, `Makefile`, `pyproject.toml`,
`*.csproj`, `Cargo.toml`, `go.mod`, `tools/`, `scripts/`...). Find:
- the **verify commands**: tests, lint, format check, build, smoke/e2e. Prefer the ones CI runs;
- hazards: anything the docs warn about (ports, processes, generated files, slow steps);
- branching, commit and pull request rules; the main languages;
- the **default branch**: `git symbolic-ref --short refs/remotes/origin/HEAD` (strip the
  `origin/`); with no remote or no such ref use the current branch (`git branch --show-current`).
  Never assume it is called `main`; write the real name into PROJECT.md Conventions and into
  every "straight to the default branch" rule.

Do not run the checks now. Do not edit project files.

## 2. Ask the user (AskUserQuestion, at most 5 questions, offer found answers as options)

1. What is the deliverable (what does "done" look like for a typical task)?
2. How is correctness checked (which of the found commands, anything checked by hand)?
3. Which areas are risky or must never be touched without asking?
4. Which languages: chat with you, repository content (code, comments, commits, docs)?
5. Who approves and merges changes (by default the user merges), and may anything go straight to
   the default branch (for example a roadmap file)?

Keep `~/.claude/team/USER.md` in mind: it already answers the chat language and attribution.

**Non-interactive path (opt-in, not the default).** If the request already contains the answers
to these questions, or AskUserQuestion is not available (for example a headless `claude -p`
run, as in `tests/e2e-bootstrap.ps1`), do not ask. Use the answers given; for each question
without one, use a default: deliverable = "a change on a branch with a pull request, checks
passing"; correctness = the commands found in step 1 (none found: say so in PROJECT.md);
risky areas = none known; languages = English for chat and repository; approval = the user
merges, nothing goes straight to the default branch (`direct_to_main: []`). Skip step 3's
question and take the minimal core roster (plus any role the request names). Say in the final
report which answers were given and which were defaulted. When interactive, always ask.

## 3. Propose the roster (one message, the user answers in one line)

Minimal core: `lead`, `coder`, `optimizer`, `scout`. Add `thinker` and `architect` only if
the work is design-heavy. Offer catalog roles only with a reason tied to an answer:
`reviewer` (the deliverable is code: an adversarial review of each diff finds bugs the tests miss),
`tester` (checks are long and noisy), `ui-reviewer` (there is a visual UI),
`security-reviewer` (auth, secrets, untrusted input), `docs-writer` (docs drift often),
`perf-profiler` (performance matters). At most 7 active agents. The user approves this roster, so
every role in it starts as `kept` (the `trial` status is for later hires by `crew-hire`).

## 4. Write `.claude/team/`

The lead writes its own team files itself:
- `session.json` from `$CREW/templates/session.json`: the lead's own compact window. Pick `lead_compact_window`
  (tokens) from the project and give a one-line `reason`. Recommended start: 250000-400000 (smaller repo and
  short tasks 250000, typical 300000, large repo with long design discussions 400000). There is no upper bound:
  if the user wants the model's full window, write 1000000 (compaction only when the context is full; every turn
  re-reads the whole context, so it costs more). Minimum 100000. The lead changes it later itself (`crew-retro`)
  or when the user asks. In the final report name the value and say the user can ask for another (e.g. 1M).
- `routing.md` from `$CREW/templates/routing.md`; delete table rows for agents that are not in the roster.
- `roster.md` from the template: only the agents of the roster, all with status `kept`, `Since` `-` and Evidence `user-approved`.
- `state.md` from the template (the shared board of all lead chats), with the Goal filled and `updated:` set to the
  current time. Your own chat file `chats/<chat-id>.md` comes from `templates/chat.md` (the session-start hook
  tells you your chat id).
- `.last-retro` containing the current ISO timestamp (so the retro is not due at once).
- `shared/README.md` from `$CREW/templates/shared-README.md` (the format of shared notes) and
  `shared/lead-rules.md` from `$CREW/templates/lead-rules.md` (where the lead's lasting rules start; empty), and
  `upkeep-checks.md` from `$CREW/templates/upkeep-checks.md` (the lead's own checklist for every full upkeep).
  Facts several agents will need (for example a hazard every agent must respect) go into
  `shared/<topic>.md` with a `for:` list instead of into every brief.
- no `reports/` or `snapshots/` folder: agents and hooks create them when first needed.

If a write to `.claude/team/` is refused (not approved, or a headless run), do not retry in a
loop: write every draft to ONE new folder `crew-bootstrap-drafts/` in the project root (inside
the project but outside `.claude/`; headless runs refuse writes outside the project, temp
folders included),
each file under its target name relative to `.claude/team/` (`PROJECT.md`, `routing.md`,
`roster.md`, `state.md`), including `PROJECT.md` under exactly that name, not `bootstrap-PROJECT.md` (that name is for the
`reports/` drafts below, not for this folder; no `coder` is needed just to park a draft).
End the reply with a line `DRAFTS: <absolute folder path>` and tell the user to move the files
into `.claude/team/`, delete the folder, and in so many words to add `crew-bootstrap-drafts/` to
`.gitignore` (the lead does not write `.gitignore` itself) or delete the folder before any commit; or hand the placement to the `coder` with the absolute draft paths, as for
the files below.

`PROJECT.md`, `.claude/settings.local.json` and `.gitignore` are repository files, so by default they go
through a pull request (the user sees and approves them). The lead
drafts them into `.claude/team/reports/bootstrap-PROJECT.md`, `bootstrap-settings.local.json`
and `bootstrap-gitignore.txt`, then gives one `coder` job (sonnet/low) with the absolute draft
paths to put them in place on a branch with a pull request (`PROJECT.md` is committed; the
`.gitignore` lines too):
- `PROJECT.md` from `$CREW/templates/PROJECT.md`: fill Context, Commands (exact commands from
  step 1, with notes), Hazards, Conventions, Decision policy, Lead may run; set
  `agent_crew_version` to the content of `$CREW/VERSION`; set `direct_to_main` only to what the
  user named in question 5; leave `lead_writable: []` unless the user names a safe extra glob.
- `.claude/settings.local.json` from `$CREW/templates/settings.local.json` (no compact window in it: the
  session-start hook writes `autoCompactWindow` there from `session.json`): if the file exists,
  add only the missing keys. Keep `"agent": "lead"` only when this session was started with `claude --agent lead`
  (then every later session in the project starts that way); in a normal session leave that key out (the hooks
  make a normal session the lead anyway). The values are guesses; tell the user they can change them.
- `.gitignore`: add these lines if missing (create the file if needed):

```
.claude/settings.local.json
.claude/team/reports/
.claude/team/snapshots/
.claude/team/state.md
.claude/team/compact_log.md
.claude/team/session.json
.claude/team/.last-retro
.claude/team/.state-upkeep.json
.claude/team/agent-state/
.claude/team/chats/
```

Copy each chosen catalog agent unchanged from `$CREW/catalog/<name>.md` to the project's
`.claude/agents/<name>.md` as part of that same coder job (give it the catalog path).

## 5. Check and report

After the coder job is done, run `powershell -NoProfile -File "$CREW\scripts\check-team.ps1" -Project .`
(on a machine without PowerShell skip it and say so). Fix what it reports.

No restart is needed. If this chat is not already the lead (it was not started with
`--agent lead`), Read the whole lead file now (`.claude/agents/lead.md`, else
`<config>/agents/lead.md`) and work as the lead from here on. Agents created in this setup are not
loaded in this chat yet: run them as stand-ins (lead file, "No restart needed"). The next session
loads everything by itself.

Tell the user in at most 8 lines: what was created, the roster, the commands you put into
PROJECT.md, what you guessed (including the compact window, which the user may change), and that the
hooks keep `state.md` current: if the lead starts to forget things, ask it to update `state.md`.

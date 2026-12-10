# RAM guard

Back to the [README](../README.md).

## What it does

Agents run heavy things (subagents, test suites, game engines, headless `claude`) while you work on
the same PC. The `ram-guard` hook stops **new** work when free physical memory is low, so the machine
does not freeze at 100% RAM. It blocks with exit 2 and tells the model: `free RAM 900 MB < needed
1500 MB for 'agent-spawn'`, wait for running work to finish, do not retry in a loop, tell the user.
It **never kills** anything and never touches work that is already running. `lead.md` carries the
matching one-line instruction.

**Kinds of jobs.** A kind has a name, `min_free_mb`, and what it matches:

- `tools: ["Agent", "Task"]` matches **every** subagent spawn (patterns do not apply to spawns, so a
  `patterns`-only override of such a kind does not turn it off).
- `patterns` (regular expressions, case-insensitive, **200 ms match timeout**: a pattern that times out or
  does not compile is skipped with a warning) are matched against the Bash/PowerShell command. With
  patterns and no `tools`, the tools default to Bash and PowerShell. A kind for shell commands with no
  valid pattern is skipped with a warning; it never matches every command.
- When several kinds match one call, the highest `min_free_mb` decides.

Shipped defaults (`data/ram-guard.json`, **all numbers are guesses**, tune them):

| Kind | Matches | Needs free |
|---|---|---|
| `agent-spawn` | every Agent / Task call | 1500 MB |
| `claude-headless` | `claude -p` / `claude --print` **at the start of a command** (also after `;` `&&` `\|\|` `\|` `$(` or a newline, after `VAR=x`, with a path or `.exe`); not inside quotes (`git commit -m "document claude -p"`) and not as an argument (`echo claude -p`, `grep 'claude -p'`) | 2500 MB |

A heavy job started inside a quoted string (`bash -c "claude -p ..."`) or by a script that starts it is not
seen: the guard looks only at the tool name and the command text. No project-specific commands are shipped.

**Override files**, merged in this order: shipped `data/ram-guard.json` < `~/.claude/team/ram-guard.json`
(the user, or `$CLAUDE_CONFIG_DIR/team/`) < `<project>/.claude/team/ram-guard.json` (commit it with the
project).

**Trust boundary.** The user file may change anything: replace a kind of the same name field by field,
lower a threshold, `"enabled": false` for the whole guard or one kind, `"project_max_mb"` (below),
`"scan_all_commands"` (below). The **project** file is in the repository, where an agent can edit it, so it
may only make things **stricter**: add kinds, add patterns and tools to a kind (never remove the inherited
ones), raise `min_free_mb`, but never above the user's `project_max_mb` (default **8000**, a guess; a higher
request is lowered to it). It cannot lower a threshold, switch the guard or a kind off, or set
`project_max_mb`: such entries are ignored with a warning. Example project file for a heavy engine:

```json
{
  "kinds": {
    "my-engine": {
      "description": "headless run of my-engine",
      "patterns": ["(^|[;&|\\n(])\\s*my-engine\\s+--headless", "\\bmy-tests\\b"],
      "hook_if": ["my-engine *"],
      "min_free_mb": 4000
    },
    "agent-spawn": { "min_free_mb": 2000 }
  }
}
```

JSON has no comments, so: the backslash is written twice inside the strings, and `my-engine` and the numbers
are placeholders.

**Fails open.** An unparseable file, a non-object, a wrong type, a bad regular expression or an incomplete
kind is skipped with a warning (the lower files still apply; `scripts/check-team.ps1` reports them: a bad
project file is a problem, a bad user file a warning). If free memory cannot be read, the call is allowed
with a warning. Warnings reach the model once per 12 hours per text (marker files in the temp folder).

**Free memory** is the OS's "available" memory (free plus cache that can be dropped): Windows via
`Microsoft.VisualBasic.Devices.ComputerInfo` (fallback CIM), Linux `MemAvailable` in `/proc/meminfo`,
macOS `vm_stat` (free + inactive + speculative pages). Only the Windows reader has been run.

**Cost, and why the shell entries have an `if`.** Every hook run is a fresh `powershell.exe`. Measured by
hand on one Windows machine (Windows PowerShell 5.1): the ram-guard process takes about 510-540 ms in total,
of which about 275 ms is the bare process start (the `guard-paths` no-op takes that long); so the
script's own work is about 240-260 ms, mostly cold PowerShell and loading the JSON reader. That is too slow
to pay on every Bash call, so the installer registers `Agent|Task` unconditionally, but the Bash and
PowerShell entries with Claude Code's hook `if` filter
([permission rule syntax](https://code.claude.com/docs/en/hooks)), e.g. `Bash(claude *)`, built from the
`hook_if` command globs of the kinds in the shipped file and **your user file**. An ordinary command then
does not start the hook at all (documented behaviour; not observed in a live session). Consequences:

- After you change `hook_if` or add a shell kind to your own `ram-guard.json`, **re-run `install.ps1`** so
  the filters are rebuilt (`-Update` is not needed for this, the hook entries are always refreshed).
- A user kind with `patterns` but no `hook_if`, or `"scan_all_commands": true` in the user file, makes the
  installer register one unfiltered `Bash|PowerShell` entry instead: every shell command pays about half a
  second.
- A **project** kind's patterns are only reached if its commands also pass a `hook_if` filter that is
  installed, which the user-wide installer cannot know. Either add the project's commands to your user file
  (`hook_if`), set `scan_all_commands`, or add a hook entry to the project's `.claude/settings.json`
  that runs the installed `~/.claude/agent-crew/hooks/ram-guard.ps1` with an `if` rule for that command.
  The `hook_if` in a project file is documentation for this; the installer does not read it.
- A Claude Code version without the `if` field would run the entries unfiltered (slow, still correct).

Tests fake the free memory with the environment variable `AGENT_CREW_FREE_MB` (a number, or
`unreadable`) and the user folder with `AGENT_CREW_USER_DIR`; they are not meant for normal use.

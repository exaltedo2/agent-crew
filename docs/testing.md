# Tests and what is not verified

Back to the [README](../README.md).

## Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\run.ps1
```

Plain PowerShell, no Pester. Runs the ledger and `check-team` on fixtures, every hook with sample
stdin (the RAM guard with a faked free-memory value), and the installer against a temp folder (install twice, `-Update` with an edited file,
`-Uninstall`).

Opt-in end-to-end test of `crew-bootstrap` (NOT part of `run.ps1`, it spends real usage, capped
by `-MaxBudgetUsd`, default 3):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\e2e-bootstrap.ps1 [-Keep] [-Model sonnet]
```

It makes a temp git project on a branch called `trunk`, runs `claude -p --agent lead` in it with
the bootstrap answers given up front (the skill's non-interactive path), and checks the four team
files, the default branch and `agent_crew_version` in `PROJECT.md`, and `check-team`. It uses
your real installed config folder (`$CLAUDE_CONFIG_DIR` or `~/.claude`) (agent-crew must be installed) and does not modify it; the skill
under test is the one in this checkout.

## Not verified yet

- Plans other than Claude Pro (Max, Team, Enterprise, API billing): never used; recommended settings for them are
  not worked out.
- `fable` as the lead or a subagent: not available on Pro, so never run (the optional routing rows are untested).
- That the settings.json PreToolUse hook really blocks the lead's edit in a live session (the script
  is tested by feeding it JSON; no live Claude Code session was used).
- That `agent_type` is present in the hook input of the lead when it runs as the main session
  through the `agent` setting. The Claude Code binary documents it for `--agent` sessions and
  subagents; the guard does nothing if it is missing.
- `install.sh` on a real macOS / Linux machine, and the Linux / macOS free-memory readers of the RAM guard.
- That the RAM guard hook really blocks an Agent / Bash call in a live Claude Code session (the script is
  tested by feeding it JSON), and whether the Agent tool is called `Agent` or `Task` in the hook input
  (both are matched).
- The RAM guard thresholds (1500 / 2500 MB): guesses.
- That Claude Code really skips the Bash / PowerShell ram-guard entries for commands that do not match their
  `if` filter (documented at code.claude.com/docs/en/hooks, not observed in a live session).
- The prices in `data/prices.json` (list prices checked 2026-12-22; cache writes assumed) and the recommended compact windows (from experience,
  not measured).

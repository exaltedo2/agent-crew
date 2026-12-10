# Contributing to agent-crew

Thanks for helping. Bug reports, field reports, new catalog roles and macOS / Linux testing are all welcome.

## Issues

- **Bug:** use the bug template. Say which hook, script or skill, your OS and PowerShell version, the Claude Code
  version, and paste the relevant output (`check-team.ps1 -Project .` output helps a lot).
- **Idea or new role:** use the feature template. Say what problem it solves and what evidence you have.
- **Field report:** numbers from real use (ledger shares, how often reviews caught bugs, what you changed in
  `routing.md`) are the most useful thing you can send.

**Do not paste private project content** into an issue: code, file paths, project names, prompts or transcripts
from work you cannot share. Describe it generically ("a game project", "a web backend") instead.

## Pull requests

1. Fork, then branch from `main` (`fix/...`, `feature/...`, `docs/...`).
2. Keep the change focused: one fix or one feature per pull request.
3. Run the tests (Windows PowerShell 5.1 or PowerShell 7):

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run.ps1
   ```

   All must pass. Add a test for a new behaviour or a fixed bug in `tests/run.ps1` (plain PowerShell, no Pester).
4. Update the docs your change makes untrue (README, `docs/`, agent or skill text) and add a line to
   `CHANGELOG.md` under an "Unreleased" heading.
5. Open the pull request with the template filled in. Every pull request needs passing tests and an approving
   review from a code owner (`.github/CODEOWNERS`) before it can be merged.

## Ground rules for the code and text

- **Domain-free.** No project-specific commands, names or knowledge in agents, skills, templates or hooks: those
  belong in a project's own `.claude/team/PROJECT.md`.
- **Hooks fail open.** A hook error must never block work: catch, exit 0. A hook does nothing in a folder without
  `.claude/team/`.
- **Respect the user's config folder.** Paths to the Claude folder come from `$CLAUDE_CONFIG_DIR` when it is set,
  else `~/.claude`. Never hard-code `~/.claude` in a script.
- **PowerShell 5.1 compatible.** No `??`, `?.`, ternaries or `-AsHashtable`; files are UTF-8 with LF line endings.
- **Plain English** in docs and agent text: short sentences, no marketing words. Numbers that are guesses are
  marked as guesses.
- **No AI session links** in commits or pull requests (the `no-session-links` hook blocks them anyway).

## Releasing (maintainer)

Bump `VERSION`, move "Unreleased" in `CHANGELOG.md` under the new version with the date, merge, then tag
`v<version>`.

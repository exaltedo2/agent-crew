<#
.SYNOPSIS
  PreToolUse hook for Bash|PowerShell (registered with the `if` filters `*python*` and `*py *`). Denies a command
  that starts Python with no script and no input: a bare `python` / `python -` (not fed by a pipe or a file), or
  `python - <<'E'` whose here-document is empty. Block = exit code 2 with the reason on stderr.

  Why: such a Python starts its interactive prompt. In a background shell it cannot read the console size and
  prints the same error in a loop; Claude Code stops the task only when its output file reaches about 5 GB, and the
  file stays on the system disk (seen twice in one project).
  Opt-out: `shell_guard: off` in the front matter of ~/.claude/team/USER.md (or $CLAUDE_CONFIG_DIR/team/).

  A hygiene guard, not security: fails open. Self-contained (no crew-common) so it stays cheap.
  Test hook: AGENT_CREW_USER_DIR uses this folder as the user's Claude folder.
#>
$ErrorActionPreference = 'Stop'
try {
  $stream = [Console]::OpenStandardInput()
  $reader = New-Object System.IO.StreamReader($stream, (New-Object System.Text.UTF8Encoding($false)))
  $rawInput = $reader.ReadToEnd()
  if ([string]::IsNullOrWhiteSpace($rawInput)) { exit 0 }
  $data = $rawInput | ConvertFrom-Json
  $command = [string]$data.tool_input.command
  if ([string]::IsNullOrEmpty($command)) { exit 0 }

  # A Python launcher word: python, python3, python3.14, py, with an optional path and .exe.
  $py = '(?:[^\s;&|()''"]*[\\/])?(?:python(?:\d+(?:\.\d+)*)?|py)(?:\.exe)?'
  # Flags that do not give Python anything to run.
  $flags = '(?:\s+-[uIBqsSEOdvW]+)*'
  $why = $null

  # 1. An empty here-document: python - <<'E' followed at once by the closing E.
  $heredoc = '(?im)(?:^|[\s;&|(])' + $py + '\b[^\r\n]*?<<-?\s*([''"]?)([A-Za-z_]\w*)\1[^\r\n]*\r?\n[ \t]*\2[ \t]*(?:\r?\n|$)'
  if ($command -match $heredoc) { $why = 'its here-document is empty' }

  # 2. A bare python / python - at the start of a command (not after a single pipe), with nothing after it.
  if (-not $why) {
    $bare = '(?im)(?:^|;|&&|\|\||\bthen\b|\bdo\b|\belse\b|\()[ \t]*(?:&[ \t]*)?(?:"[^"]*[\\/](?:python[\d.]*|py)(?:\.exe)?"|' + $py + ')' + $flags + '(?:[ \t]+-)?[ \t]*(?=$|;|&&|\|\||\)|\r?\n)'
    if ($command -match $bare) { $why = 'it has no script, no -c and no input' }
  }
  if (-not $why) { exit 0 }

  $userDir = $env:AGENT_CREW_USER_DIR
  if (-not $userDir) { $userDir = $env:CLAUDE_CONFIG_DIR }
  if (-not $userDir -and $HOME) { $userDir = Join-Path $HOME '.claude' }
  if ($userDir) {
    $userMd = Join-Path $userDir 'team/USER.md'
    if ([System.IO.File]::Exists($userMd)) {
      $text = [System.IO.File]::ReadAllText($userMd)
      if ($text -match '(?s)\A---\r?\n(.*?)\r?\n---' -and $Matches[1] -match '(?mi)^shell_guard:\s*(off|false|no)\s*$') { exit 0 }
    }
  }
  [Console]::Error.WriteLine("agent-crew shell guard: this command starts Python but $why, so Python would open its interactive prompt. In a background shell that prints the same error in a loop until Claude Code stops it at about 5 GB of output on the system disk. Remove that line, or give Python a script, -c code or a non-empty here-document, then run the command again. (Opt-out: 'shell_guard: off' in the front matter of ~/.claude/team/USER.md.)")
  exit 2
} catch { exit 0 }

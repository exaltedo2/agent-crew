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

  $isPs = ([string]$data.tool_name -eq 'PowerShell')

  # A Python launcher word: python, python3, python3.14, py, with an optional path and .exe.
  $py = '(?:"[^"\n]*[\\/](?i:python[\d.]*|py)(?i:\.exe)?"|(?:[^\s;&|()''"]*[\\/])?(?i:python(?:\d+(?:\.\d+)*)?|py)(?i:\.exe)?)'
  # Flags that do not give Python anything to run (case matters: -V prints the version and ends, -v does not).
  $flags = '(?:[ \t]+-[uIBqsSEOdvW]+)*(?:[ \t]+-)?'
  $start = '(?:^|;|&&|\|\||\bthen\b|\bdo\b|\belse\b|\()[ \t]*(?:&[ \t]*)?'
  $why = $null

  # Reduce the command to its own lines: a line continued with \ (PowerShell: `) or ending in a pipe is joined with
  # the next one; the bodies of here-documents, here-strings and quoted strings over several lines are data, not commands.
  $text = $command -replace "`r`n", "`n"
  if ($isPs) {
    $text = [regex]::Replace($text, '(?s)@([''"])[ \t]*\n.*?\n\1@', "''")
    $text = $text -replace '`\n', ' '
  } else {
    $lines = $text -split "`n"
    $kept = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $lines.Length) {
      $line = $lines[$i]; $i++
      while ($line -match '(?<!\\)\\$' -and $i -lt $lines.Length) { $line = $line.Substring(0, $line.Length - 1) + ' ' + $lines[$i]; $i++ }
      $kept.Add($line)
      foreach ($m in [regex]::Matches($line, '(?<!<)<<(?!<)(-?)[ \t]*([''"]?)\\?([A-Za-z_]\w*)\2')) {
        $end = -1
        for ($k = $i; $k -lt $lines.Length; $k++) {
          $l = if ($m.Groups[1].Value) { $lines[$k].TrimStart("`t") } else { $lines[$k] }
          if ($l.TrimEnd() -ceq $m.Groups[3].Value) { $end = $k; break }
        }
        if ($end -lt 0) { break }  # not a here-document after all (for example << inside a string)
        # 1. An empty here-document into a Python without a script: python - <<'E' followed at once by the closing E.
        if ($end -eq $i -and $line.Substring(0, $m.Index) -cmatch ('(?:^|[\s;&|(])' + $py + $flags + '[ \t]*$')) { $why = 'its here-document is empty' }
        $i = $end + 1
      }
    }
    $text = $kept -join "`n"
  }
  $text = [regex]::Replace($text, '''[^'']*''|"(?:[^"\\]|\\.)*"', { param($q) if ($q.Value.Contains("`n")) { "''" } else { $q.Value } }, [System.Text.RegularExpressions.RegexOptions]::Singleline)
  $text = $text -replace '\|[ \t]*\n\s*', '| '

  # 2. A bare python / python - at the start of a command (not after a single pipe), with nothing after it.
  if (-not $why -and $text -cmatch ('(?m)' + $start + $py + $flags + '[ \t]*(?=$|;|&&|\|\||\))')) { $why = 'it has no script, no -c and no input' }
  if (-not $why) { exit 0 }

  $userDir = $env:AGENT_CREW_USER_DIR
  if (-not $userDir) { $userDir = $env:CLAUDE_CONFIG_DIR }
  if (-not $userDir -and $HOME) { $userDir = Join-Path $HOME '.claude' }
  if ($userDir) {
    $userMd = Join-Path $userDir 'team/USER.md'
    if ([System.IO.File]::Exists($userMd)) {
      $um = [System.IO.File]::ReadAllText($userMd)
      if ($um -match '(?s)\A---\r?\n(.*?)\r?\n---' -and $Matches[1] -match '(?mi)^shell_guard:\s*(off|false|no)\s*(?:\s#.*)?$') { exit 0 }
    }
  }
  [Console]::Error.WriteLine("agent-crew shell guard: this command starts Python but $why, so Python would open its interactive prompt. In a background shell that prints the same error in a loop until Claude Code stops it at about 5 GB of output on the system disk. Remove that line, or give Python a script, -c code or a non-empty here-document, then run the command again. (Opt-out: 'shell_guard: off' in the front matter of ~/.claude/team/USER.md.)")
  exit 2
} catch { exit 0 }

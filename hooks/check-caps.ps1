<#
.SYNOPSIS
  PostToolUse hook for Edit|Write|MultiEdit|NotebookEdit. After a write to
  .claude/team/{state,routing,roster}.md it warns (never blocks) when the file is over its
  line cap: state 50, routing 150, roster 80. The warning goes to Claude as additionalContext.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')

try {
  $in = Read-HookInput
  if ($null -eq $in) { exit 0 }
  $cwd = [string]$in.cwd
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }

  $file = $null
  if ($in.tool_input) {
    if ($in.tool_input.file_path) { $file = [string]$in.tool_input.file_path }
    elseif ($in.tool_input.notebook_path) { $file = [string]$in.tool_input.notebook_path }
  }
  if (-not $file) { exit 0 }
  $rel = Get-RelativeToRoot -Root $root -File $file -Cwd $cwd
  if (-not $rel) { exit 0 }
  if ($rel -match '(?i)^\.claude/team/chats/([^/]+)\.md$') {
    $cpath = Join-Path $root $rel
    if (-not (Test-Path -LiteralPath $cpath -PathType Leaf)) { exit 0 }
    $cl = Get-LineCount $cpath; $cc = ([System.IO.File]::ReadAllText($cpath)).Length
    if ($cl -le $script:ChatMaxLines -and $cc -le $script:ChatMaxChars) { exit 0 }
    $cmsg = "agent-crew: .claude/team/chats/$($Matches[1]).md has $cl lines and $cc characters (caps $($script:ChatMaxLines), $($script:ChatMaxChars)). Prune it now yourself: drop finished steps and agents, keep Goal, Working on, Running agents, Next."
    Write-Output (@{ hookSpecificOutput = @{ hookEventName = 'PostToolUse'; additionalContext = $cmsg } } | ConvertTo-Json -Compress -Depth 5)
    exit 0
  }
  if ($rel -notmatch '(?i)^\.claude/team/(state|routing|roster)\.md$') { exit 0 }

  $name = ($rel -split '/')[-1].ToLowerInvariant()
  $path = Join-Path $root $rel
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { exit 0 }
  $over = @(Get-CapViolations (Split-Path -Parent $path) | Where-Object { $_.StartsWith($name + ' ') })
  $long = 0
  if ($name -eq 'state.md') { $long = Get-StateLongLines $path }
  if ($over.Count -eq 0 -and $long -eq 0) { exit 0 }
  if ($over.Count -gt 0) {
    $msg = "agent-crew: .claude/team/$($over -join '; '). Prune it now: delete finished items and move lasting knowledge to its proper file (see the crew-retro skill)."
  } else {
    $msg = "agent-crew: .claude/team/state.md has $long line(s) over $($script:StateMaxLineChars) characters: one line, one item; move details to the file they belong in."
  }
  $payload = @{ hookSpecificOutput = @{ hookEventName = 'PostToolUse'; additionalContext = $msg } }
  Write-Output ($payload | ConvertTo-Json -Compress -Depth 5)
  exit 0
} catch {
  exit 0
}

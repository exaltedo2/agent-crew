<#
.SYNOPSIS
  PostToolUse hook for Edit|Write|MultiEdit|NotebookEdit. Two jobs, both warnings (it never blocks), sent to Claude
  as additionalContext:
  - after a write to .claude/team/{state,routing,roster}.md or chats/<chat-id>.md, the file's caps: state 50 lines
    and 5000 characters (and lines over 200 characters), routing 150, roster 80, a chat file 40 lines and 4000
    characters;
  - every edit in the main session is a tick of the chat's work clock (see Update-ChatActivity): after 30 minutes
    of work since the lead last wrote its chat file, the full state upkeep reminder.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')

function Send-Context([string[]]$Parts) {
  $t = (@($Parts | Where-Object { $_ }) -join "`n")
  if (-not $t) { return }
  Write-Output (@{ hookSpecificOutput = @{ hookEventName = 'PostToolUse'; additionalContext = $t } } | ConvertTo-Json -Compress -Depth 5)
}

try {
  $in = Read-HookInput
  if ($null -eq $in) { exit 0 }
  $cwd = [string]$in.cwd
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  $team = Join-Path $root '.claude/team'

  $file = $null
  if ($in.tool_input) {
    if ($in.tool_input.file_path) { $file = [string]$in.tool_input.file_path }
    elseif ($in.tool_input.notebook_path) { $file = [string]$in.tool_input.notebook_path }
  }

  # Work clock: main-session edits only (a subagent's edits are its own work).
  $active = ''
  $isSub = ($in.PSObject.Properties['agent_id'] -and $in.agent_id)
  if (-not $isSub -and $in.PSObject.Properties['session_id'] -and $in.session_id) {
    try {
      $act = Update-ChatActivity $team ([string]$in.session_id)
      if ($act.Due) { $active = Get-ActiveUpkeepText $root $team (Get-ChatId ([string]$in.session_id)) $act.Minutes }
    } catch { }
  }

  $msg = ''
  $rel = $null
  if ($file) { $rel = Get-RelativeToRoot -Root $root -File $file -Cwd $cwd }
  if ($rel -and $rel -match '(?i)^\.claude/team/chats/([^/]+)\.md$') {
    $chatName = $Matches[1]
    $cpath = Join-Path $root $rel
    if (Test-Path -LiteralPath $cpath -PathType Leaf) {
      $cl = Get-LineCount $cpath; $cc = ([System.IO.File]::ReadAllText($cpath)).Length
      if ($cl -gt $script:ChatMaxLines -or $cc -gt $script:ChatMaxChars) {
        $msg = "agent-crew: .claude/team/chats/$chatName.md has $cl lines and $cc characters (caps $($script:ChatMaxLines), $($script:ChatMaxChars)). Prune it now yourself: drop finished steps and agents, keep Goal, Working on, Running agents, Next."
      }
    }
  } elseif ($rel -and $rel -match '(?i)^\.claude/team/(state|routing|roster)\.md$') {
    $name = ($rel -split '/')[-1].ToLowerInvariant()
    $path = Join-Path $root $rel
    if (Test-Path -LiteralPath $path -PathType Leaf) {
      $over = @(Get-CapViolations (Split-Path -Parent $path) | Where-Object { $_.StartsWith($name + ' ') })
      $long = 0
      if ($name -eq 'state.md') { $long = Get-StateLongLines $path }
      if ($over.Count -gt 0) {
        $msg = "agent-crew: .claude/team/$($over -join '; '). Prune it now: delete finished items and move lasting knowledge to its proper file (see the crew-retro skill)."
      } elseif ($long -gt 0) {
        $msg = "agent-crew: .claude/team/state.md has $long line(s) over $($script:StateMaxLineChars) characters: one line, one item; move details to the file they belong in."
      }
    }
  }
  Send-Context @($msg, $active)
  exit 0
} catch {
  exit 0
}

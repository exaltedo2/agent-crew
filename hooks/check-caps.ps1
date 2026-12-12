<#
.SYNOPSIS
  PostToolUse hook for Edit|Write|MultiEdit|NotebookEdit, and for Bash|PowerShell commands that name a team state
  file (install.ps1 limits those with `if` rules). Warnings only (it never blocks), sent to Claude as
  additionalContext:
  - after a write to .claude/team/{state,routing,roster}.md or chats/<chat-id>.md, the file's caps: state 50 lines
    and 5000 characters (and lines over 200 characters), routing 150, roster 80, a chat file 40 lines and 4000
    characters;
  - state.md and chats/<chat-id>.md get their `updated:` line set to the real time (the lead used to guess it);
  - a shell command that wrote one of those files in place (sed -i, echo >>, Set-Content...) gets a reminder to use
    Edit/Write: those keep Claude Code's changed-since-read check, and a sed by line number can hit the wrong line;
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

function Get-FileCapMessage([string]$Root, [string]$Rel) {
  if ($Rel -match '(?i)^\.claude/team/chats/([^/]+)\.md$') {
    $chatName = $Matches[1]
    $cpath = Join-Path $Root $Rel
    if (Test-Path -LiteralPath $cpath -PathType Leaf) {
      $cl = Get-LineCount $cpath; $cc = ([System.IO.File]::ReadAllText($cpath)).Length
      if ($cl -gt $script:ChatMaxLines -or $cc -gt $script:ChatMaxChars) {
        return "agent-crew: .claude/team/chats/$chatName.md has $cl lines and $cc characters (caps $($script:ChatMaxLines), $($script:ChatMaxChars)). Prune it now yourself: drop finished steps and agents, keep Goal, Working on, Running agents, Next."
      }
    }
  } elseif ($Rel -match '(?i)^\.claude/team/(state|routing|roster)\.md$') {
    $name = ($Rel -split '/')[-1].ToLowerInvariant()
    $path = Join-Path $Root $Rel
    if (Test-Path -LiteralPath $path -PathType Leaf) {
      $over = @(Get-CapViolations (Split-Path -Parent $path) | Where-Object { $_.StartsWith($name + ' ') })
      $long = 0
      if ($name -eq 'state.md') { $long = Get-StateLongLines $path }
      if ($over.Count -gt 0) {
        return "agent-crew: .claude/team/$($over -join '; '). Prune it now: delete finished items and move lasting knowledge to its proper file (see the crew-retro skill)."
      } elseif ($long -gt 0) {
        return "agent-crew: .claude/team/state.md has $long line(s) over $($script:StateMaxLineChars) characters: one line, one item; move details to the file they belong in."
      }
    }
  }
  return ''
}

try {
  $in = Read-HookInput
  if ($null -eq $in) { exit 0 }
  $cwd = [string]$in.cwd
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  $team = Join-Path $root '.claude/team'
  $tool = if ($in.PSObject.Properties['tool_name']) { [string]$in.tool_name } else { '' }

  # Which team files this call wrote, relative to the project root.
  $rels = @()
  $shell = $false
  if ($tool -eq 'Bash' -or $tool -eq 'PowerShell') {
    $cmd = if ($in.tool_input -and $in.tool_input.command) { [string]$in.tool_input.command } else { '' }
    $rels = @(Get-ShellTeamWrites $cmd)
    if ($rels.Count -eq 0) { exit 0 }
    $shell = $true
  } else {
    $file = $null
    if ($in.tool_input) {
      if ($in.tool_input.file_path) { $file = [string]$in.tool_input.file_path }
      elseif ($in.tool_input.notebook_path) { $file = [string]$in.tool_input.notebook_path }
    }
    if ($file) { $r = Get-RelativeToRoot -Root $root -File $file -Cwd $cwd; if ($r) { $rels = @($r) } }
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

  $msgs = @()
  foreach ($rel in $rels) {
    if ($rel -match '(?i)^\.claude/team/(state\.md|chats/[^/]+\.md)$') {
      try { [void](Set-UpdatedStamp (Join-Path $root $rel)) } catch { }
    }
    $m = Get-FileCapMessage $root $rel
    if ($m) { $msgs += $m }
  }
  if ($shell) {
    $msgs = @("agent-crew: that command wrote $($rels -join ', ') through the shell. Use the Edit or Write tool for team files: they keep Claude Code's changed-since-read check (another chat or agent may have written the file meanwhile), and a sed by line number can overwrite the wrong line.") + $msgs
  }
  Send-Context (@($msgs) + @($active))
  exit 0
} catch {
  exit 0
}

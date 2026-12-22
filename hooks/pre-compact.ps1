<#
.SYNOPSIS
  PreCompact hook. Claude Code uses its stdout as instructions for the compaction summary (documented).
  - Main session (the lead): copies .claude/team/state.md to .claude/team/snapshots/state-<timestamp>.md (newest
    5 kept) and asks the summary to keep the goal, open tasks, running agent ids and report paths, and to list
    separately everything that happened after state.md was last written, so a stale state.md cannot hide newer work.
  - Inside a subagent (agent_id in the input): asks the summary to keep the agent's state file path and content.
    Whether Claude Code runs PreCompact for a subagent's auto-compaction is not documented; the SubagentStart
    context (which names the state file) is re-injected after a subagent's auto-compaction anyway.
  No-op without .claude/team.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')
Set-HookOutputUtf8
$keep = 5

try {
  $in = Read-HookInput
  $cwd = if ($in -and $in.cwd) { [string]$in.cwd } else { (Get-Location).Path }
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  if ($in -and $in.agent_id -and $in.agent_type -and [string]$in.agent_type -ne 'lead') {
    $sp = Get-AgentStatePath $root ([string]$in.agent_type) ([string]$in.agent_id)
    if ($sp -and (Test-Path -LiteralPath $sp -PathType Leaf)) {
      $rel = '.claude/team/agent-state/' + (Split-Path -Leaf $sp)
      $body = @([System.IO.File]::ReadAllLines($sp) | Select-Object -First 40) -join "`n"
      Write-Output "Keep in the summary, verbatim: 'Your working-state file is $rel; re-read it before doing anything else.' and this state as it was at compaction:"
      Write-Output $body
    }
    exit 0
  }
  $team = Join-Path $root '.claude/team'
  $state = Join-Path $team 'state.md'
  $fresh = ''
  try { $fresh = Get-StateFreshness $team } catch { }
  $chat = ''
  if ($in -and $in.PSObject.Properties['session_id'] -and $in.session_id) { $chat = Get-ChatId ([string]$in.session_id) }
  $chatPath = if ($chat) { " and this chat's file .claude/team/chats/$chat.md (this chat is $chat)" } else { '' }
  Write-Output "agent-crew summary instructions. Keep: the user's current goal; every open task and its status; the ids of running agents and the absolute paths of their reports; pending decisions and the decisions made; the path .claude/team/state.md (the shared board)$chatPath. Drop tool output and file contents."
  if ($chat) {
    $cf = Get-ChatStatePath $team $chat
    if (Test-Path -LiteralPath $cf -PathType Leaf) {
      $snapDir = Join-Path $team 'snapshots'
      if (-not (Test-Path -LiteralPath $snapDir)) { New-Item -ItemType Directory -Path $snapDir | Out-Null }
      Copy-Item -LiteralPath $cf -Destination (Join-Path $snapDir ("chat-$chat-" + (Get-Date).ToString('yyyyMMdd-HHmmss-fff') + '.md'))
      $oldChat = @(Get-ChildItem -LiteralPath $snapDir -Filter "chat-$chat-*.md" -File | Sort-Object Name -Descending | Select-Object -Skip $keep)
      foreach ($f in $oldChat) { Remove-Item -LiteralPath $f.FullName -Force }
    }
  }
  if ($fresh) {
    Write-Output "$fresh End the summary with a section 'Since state.md was last written:' listing every task finished or started, agent started or returned, decision made and user request after that time (or 'nothing'). The lead uses it to bring state.md up to date."
  } else {
    Write-Output "There is no .claude/team/state.md: end the summary with a section 'For state.md:' listing the open tasks, running agents and pending decisions, so the lead can create it."
  }
  if (-not (Test-Path -LiteralPath $state -PathType Leaf)) { exit 0 }

  $dir = Join-Path $root '.claude/team/snapshots'
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
  Copy-Item -LiteralPath $state -Destination (Join-Path $dir "state-$stamp.md")

  $old = @(Get-ChildItem -LiteralPath $dir -Filter 'state-*.md' -File | Sort-Object Name -Descending | Select-Object -Skip $keep)
  foreach ($f in $old) { Remove-Item -LiteralPath $f.FullName -Force }
  exit 0
} catch {
  exit 0
}

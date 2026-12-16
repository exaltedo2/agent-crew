<#
.SYNOPSIS
  PostToolUse hook for Agent|Task in the main session (the lead). When the lead starts or gets back a subagent it
  adds a short reminder to Claude's context: bring .claude/team/state.md up to date (add the agent to Running agents
  with its id and report path, or remove it and note the outcome). This keeps state.md current during long runs in
  which the user sends no prompts (the state-upkeep hook only fires on prompts), so a compaction finds it fresh.
  Calls made by a subagent (agent_id in the input) are ignored. No-op without .claude/team. Fails open.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')

try {
  $in = Read-HookInput
  if ($null -eq $in) { exit 0 }
  if ($in.PSObject.Properties['agent_id'] -and $in.agent_id) { exit 0 }
  $cwd = if ($in.cwd) { [string]$in.cwd } else { (Get-Location).Path }
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  $team = Join-Path $root '.claude/team'
  $sid = if ($in.PSObject.Properties['session_id'] -and $in.session_id) { [string]$in.session_id } else { '' }
  $chat = ''
  try { $chat = Update-ChatSeen $team $sid } catch { }
  $where = if ($chat) { ".claude/team/chats/$chat.md (your chat file)" } else { '.claude/team/state.md' }

  $type = 'agent'; $desc = ''
  if ($in.tool_input) {
    if ($in.tool_input.subagent_type) { $type = [string]$in.tool_input.subagent_type }
    if ($in.tool_input.description) { $desc = [string]$in.tool_input.description }
  }
  $standIn = Get-StandInName $type $desc
  if ($standIn) { $type = $standIn }
  $type = $type -replace '[^\w.:-]', ''
  $desc = ($desc -replace '[\r\n]+', ' ').Trim()
  if ($desc.Length -gt 80) { $desc = $desc.Substring(0, 80) }
  $label = if ($desc) { "$type ('$desc')" } else { $type }

  # A background launch returns at once with status async_launched; a foreground call returns the result.
  $resp = ''
  if ($in.PSObject.Properties['tool_response'] -and $null -ne $in.tool_response) {
    $resp = if ($in.tool_response -is [string]) { $in.tool_response } else { ($in.tool_response | ConvertTo-Json -Depth 6 -Compress) }
  }
  $fresh = ''
  try { $fresh = Get-StateFreshness $team } catch { }
  if ($resp -match 'async_launched') {
    $msg = "agent-crew: $label started in the background. Add it to Running agents in $where (agent id, task, report path) in this reply."
  } else {
    $msg = "agent-crew: $label returned. In this reply, yourself: remove it from Running agents in $where, note the outcome in one line (close the task on the board if it is done)."
  }
  if ($fresh) { $msg += " $fresh" } else { $msg += ' state.md is missing: create it from templates/state.md of agent-crew.' }
  try { $nag = Get-UpkeepNag @(Get-UpkeepProblems $root $team $chat); if ($nag) { $msg += ' ' + $nag } } catch { }
  try { $n = Get-LeadChangeNotice $team $chat $root; if ($n) { $msg += "`n" + $n } } catch { }
  try { $act = Update-ChatActivity $team $sid; if ($act.Due) { $msg += "`n" + (Get-ActiveUpkeepText $root $team $chat $act.Minutes) } } catch { }
  $payload = @{ hookSpecificOutput = [ordered]@{ hookEventName = 'PostToolUse'; additionalContext = $msg } }
  [Console]::Out.Write((ConvertTo-AsciiJson $payload 4))
  exit 0
} catch {
  exit 0
}

<#
.SYNOPSIS
  SessionEnd hook. Marks this chat closed in .claude/team/chats/<chat-id>.json (ended, end_reason), so the other
  lead chats of the project know at once that it is gone and can take over its open work. A chat that ends without
  this hook (a crash, a killed window) is still seen as closed through its process id. No-op without .claude/team.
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
  $sid = if ($in.PSObject.Properties['session_id'] -and $in.session_id) { [string]$in.session_id } else { '' }
  $reason = if ($in.PSObject.Properties['reason'] -and $in.reason) { [string]$in.reason } else { 'other' }
  Close-Chat (Join-Path $root '.claude/team') $sid $reason
  exit 0
} catch {
  exit 0
}

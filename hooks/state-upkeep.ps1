<#
.SYNOPSIS
  UserPromptSubmit hook (fires in the main session, so for the lead only). Counts the prompts of each session and
  every N-th one (default 5; .claude/team/session.json `state_upkeep_every`, 0 = off) adds a reminder to Claude's context:
  tidy .claude/team/state.md by editing it (archive finished lines, refresh stale ones, merge duplicates, add new
  decisions and requests) and check the sub-agents' state: .claude/agent-memory/*/MEMORY.md over 60 lines or 12 KB,
  dated lines older than 14 days, machine-specific absolute paths, and .claude/team/agent-state/*.md files older than
  a day whose agent is not listed in state.md. The text names only what is flagged and stays under about 1200 characters.
  The counter lives in .claude/team/.state-upkeep.json (added to the project's .gitignore; the newest 20 sessions).
  No-op without .claude/team. Fails open: any error prints nothing and exits 0.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')

try {
  $in = Read-HookInput
  $cwd = if ($in -and $in.cwd) { [string]$in.cwd } else { (Get-Location).Path }
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  $team = Join-Path $root '.claude/team'
  $every = Get-StateUpkeepEvery $team
  if ($every -le 0) { exit 0 }
  $sid = ''
  if ($in -and $in.PSObject.Properties['session_id'] -and $in.session_id) { $sid = [string]$in.session_id }
  $count = Update-StateUpkeepCounter $root $sid
  if ($count -lt 1 -or ($count % $every) -ne 0) { exit 0 }
  $text = Get-StateUpkeepText $root $team $count $every
  $payload = @{ hookSpecificOutput = [ordered]@{ hookEventName = 'UserPromptSubmit'; additionalContext = $text } }
  Write-Output (ConvertTo-AsciiJson $payload 5)
  exit 0
} catch {
  exit 0
}

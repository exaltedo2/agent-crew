<#
.SYNOPSIS
  SubagentStart hook. Through additionalContext it gives a subagent:
  - its own working-state file, .claude/team/agent-state/<type>-<agent_id>.md (like the lead's state.md), when
    it can write files (not scout, Explore, Plan, ...) and has an agent_id;
  - the shared notes meant for it: .claude/team/shared/*.md whose front matter `for:` names it or `all`
    (up to the per-agent line cap and the hook output limit; the rest listed by path).
  No-op without .claude/team or agent_type, and for the lead (its notes come from the session-start hook).
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')

try {
  $in = Read-HookInput
  if ($null -eq $in -or -not $in.agent_type) { exit 0 }
  $cwd = if ($in.cwd) { [string]$in.cwd } else { (Get-Location).Path }
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  $type = [string]$in.agent_type
  if ((Get-AgentName $type) -eq 'lead') { exit 0 }
  $parts = @()
  try {
    if ($in.agent_id -and (Test-AgentCanWrite $root $type)) {
      $path = Get-AgentStatePath $root $type ([string]$in.agent_id)
      if ($path) {
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        try { Add-SessionJsonToGitignore $root '.claude/team/agent-state/' } catch { }
        $parts += (Get-AgentStateBrief ('.claude/team/agent-state/' + (Split-Path -Leaf $path)))
      }
    }
  } catch { }
  try {
    $budget = $script:HookOutputCap - (($parts -join '').Length) - 10
    $shared = Get-SharedBrief (Join-Path $root '.claude/team') (Get-AgentName $type) $budget
    if ($shared) { $parts += $shared }
  } catch { }
  if ($parts.Count -eq 0) { exit 0 }
  $out = @{ hookSpecificOutput = @{ hookEventName = 'SubagentStart'; additionalContext = ($parts -join "`n`n") } }
  [Console]::Out.Write((ConvertTo-AsciiJson $out 4))
  exit 0
} catch {
  exit 0
}

<#
.SYNOPSIS
  PreToolUse hook for Agent|Task in the main session (the lead). Every subagent the lead starts must have its model
  written down: the call must pass `model`, and .claude/team/routing.md must have a row that names the agent and that
  model (or `current`, the model the session runs on). Otherwise the call is refused (exit 2) with the exact row to
  add, so a subagent never silently runs on another model than the one written down (an agent started without a
  model inherits the session's model, often the most expensive one). A one-off choice is one more line in
  routing.md. Calls made by a subagent are not checked. No-op without .claude/team or without routing.md, and when
  PROJECT.md says `routing_check: off`. Fails open on errors.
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
  $routing = Join-Path $team 'routing.md'
  if (-not (Test-Path -LiteralPath $routing -PathType Leaf)) { exit 0 }
  $project = Get-FrontMatter (Join-Path $team 'PROJECT.md')
  if (([string]$project['routing_check']).Trim().ToLowerInvariant() -in @('off', 'false', 'no', '0')) { exit 0 }

  $ti = $in.tool_input
  $agent = 'general-purpose'
  if ($ti -and $ti.PSObject.Properties['subagent_type'] -and $ti.subagent_type) { $agent = Get-AgentName $ti.subagent_type }
  # A stand-in ("[<name>] ..." on general-purpose, for an agent this chat has not loaded) is routed as that agent.
  $d = if ($ti -and $ti.PSObject.Properties['description']) { [string]$ti.description } else { '' }
  $standIn = Get-StandInName $agent $d
  if ($standIn) { $agent = $standIn }
  $model = ''
  if ($ti -and $ti.PSObject.Properties['model'] -and $ti.model) { $model = ([string]$ti.model).Trim().ToLowerInvariant() }

  $rows = @(Get-RoutingRows $routing)
  $forAgent = @($rows | Where-Object { Test-RowNamesAgent $_ $agent })
  $example = "| <job> (``$agent``) | <model or current> | <effort> | - |"
  if (-not $model) {
    $listed = if ($forAgent.Count -gt 0) { ' routing.md says: ' + (($forAgent | ForEach-Object { "$($_.Model) for '$($_.Job)'" }) -join '; ') + '.' } else { '' }
    [Console]::Error.WriteLine("agent-crew routing check: pass ``model`` for every subagent, from .claude/team/routing.md (without it '$agent' runs on the session's model).$listed If no row fits this job, add one line first, e.g. $example, then call again with that model.")
    exit 2
  }
  foreach ($r in $forAgent) { if (Test-RowModelMatches $r.Model $model) { exit 0 } }
  [Console]::Error.WriteLine("agent-crew routing check: routing.md has no row for '$agent' with model '$model'. Write the choice down first (one line in .claude/team/routing.md, also for a one-off job), e.g. $($example.Replace('<model or current>', $model)), then call again; or use a model a row already gives this agent.")
  exit 2
} catch {
  exit 0
}

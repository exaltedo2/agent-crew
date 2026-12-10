<#
.SYNOPSIS
  PostCompact hook. Appends the trigger (manual/auto), who was compacted (the lead, or agent=<type>-<id> for a
  subagent) and the compact_summary (cut at 8000 characters) to .claude/team/compact_log.md and keeps the newest 20
  entries. No-op without .claude/team.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')
$keep = 20
$marker = '=== compact '

try {
  $in = Read-HookInput
  if ($null -eq $in) { exit 0 }
  $root = Find-TeamRoot ([string]$in.cwd)
  if (-not $root) { exit 0 }

  $log = Join-Path $root '.claude/team/compact_log.md'
  $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  $summary = [string]$in.compact_summary
  if ($summary.Length -gt 8000) { $summary = $summary.Substring(0, 8000) + "`n[... cut at 8000 characters]" }
  $who = 'lead'
  if ($in.PSObject.Properties['agent_id'] -and $in.agent_id) { $who = "agent=$([string]$in.agent_type)-$([string]$in.agent_id)" }
  $entry = "$marker$stamp trigger=$($in.trigger) $who ===`n$summary`n"

  $entries = @()
  if (Test-Path -LiteralPath $log -PathType Leaf) {
    $text = [System.IO.File]::ReadAllText($log)
    $entries = @([regex]::Split($text, "(?m)^(?==== compact )") | Where-Object { $_.Trim() -ne '' })
  }
  $entries = @($entries) + @($entry)
  if ($entries.Count -gt $keep) { $entries = $entries[($entries.Count - $keep)..($entries.Count - 1)] }

  $out = ($entries | ForEach-Object { $_.TrimEnd("`r", "`n") + "`n" }) -join ''
  [System.IO.File]::WriteAllText($log, $out, (New-Object System.Text.UTF8Encoding($false)))
  exit 0
} catch {
  exit 0
}

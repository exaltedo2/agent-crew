<#
.SYNOPSIS
  SessionStart hook. Whatever it prints on stdout is added to Claude's context.
  - source "compact": prints state.md and tells the lead to merge it with the summary's newer part
    ("Since state.md was last written", asked for by the pre-compact hook) and to rewrite state.md at once.
  - source startup/resume/clear: says "run the crew-retro skill now" when .last-retro is
    missing or older than 7 days or a capped team file is over its cap; says so when
    PROJECT.md agent_crew_version differs from the installed VERSION.
  Both paths also print the shared notes meant for the lead (.claude/team/shared/*.md with `for:` naming
  `lead` or `all`), since the lead is the main session and gets no SubagentStart.
  A normal session (not --agent lead) is pointed to the lead file, and "agent": "lead" is added to the project's
  settings.local.json so later sessions load it as the system prompt. All output is one message under the hook
  output limit (Write-CappedOutput): longer parts are replaced by "read <file>" pointers.
  Also copies .claude/team/session.json lead_compact_window into the project settings.local.json autoCompactWindow,
  and agent_compact_windows into the front matter of the project's own .claude/agents/<name>.md files.
  No-op without .claude/team.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'crew-common.ps1')
Set-HookOutputUtf8
$retroDays = 7

try {
  $in = Read-HookInput
  $cwd = if ($in -and $in.cwd) { [string]$in.cwd } else { (Get-Location).Path }
  $root = Find-TeamRoot $cwd
  if (-not $root) { exit 0 }
  $team = Join-Path $root '.claude/team'
  $source = if ($in -and $in.source) { [string]$in.source } else { 'startup' }
  $sid = if ($in -and $in.PSObject.Properties['session_id'] -and $in.session_id) { [string]$in.session_id } else { '' }
  # This chat: register it (process id, last seen); closed chats not seen for days go to chats/_archive/.
  $chat = ''
  try { $chat = Register-Chat $team $sid } catch { }
  if ($source -ne 'compact') { try { Move-OldChats $team } catch { } }
  $chatBrief = ''
  try { $chatBrief = Get-ChatBrief $team $chat } catch { }

  # Everything goes out as ONE message under Claude Code's hook output limit (see Write-CappedOutput): a longer
  # one is hidden behind a short preview, and the lead would silently miss most of it.
  $parts = New-Object System.Collections.ArrayList
  $shared = ''
  try { $shared = Get-SharedBrief $team 'lead' } catch { }

  # A normal session (not `claude --agent lead`) is the lead too. The lasting fix is "agent": "lead" in the project's
  # settings.local.json (Claude Code then loads lead.md as the system prompt); until that applies, point this chat to
  # the file: pasting it here would exceed the hook output limit.
  $isSubagent = ($in -and $in.PSObject.Properties['agent_id'] -and $in.agent_id)
  if (-not $isSubagent -and $source -ne 'compact') {
    foreach ($line in @(Invoke-LeadAgentSync $team $root)) { [void]$parts.Add($line) }
  }
  if (-not $isSubagent -and (Get-AgentName $(if ($in) { $in.agent_type } else { $null })) -ne 'lead') {
    $lf = ''
    try { $lf = Get-LeadFile $root } catch { }
    if ($lf) {
      $again = if ($source -eq 'compact') { ' The compaction dropped them, so read the file again.' } else { '' }
      [void]$parts.Add("agent-crew: this chat is the lead of the project's agent team (a normal session works exactly like ``claude --agent lead``). Your instructions are in $lf (too long for a hook message): Read that whole file now, before anything else, and follow it.$again")
    }
  }
  # Which lead file version this chat now has (Claude Code loads the agent file at the start; a pointed chat reads it
  # now, also after a compaction): a later update or edit is announced once by state-upkeep and agent-return.
  $isLeadAgent = (Get-AgentName $(if ($in) { $in.agent_type } else { $null })) -eq 'lead'
  if (-not $isSubagent -and ($source -ne 'compact' -or -not $isLeadAgent)) { try { Set-ChatLeadLoaded $team $chat $root } catch { } }

  if ($source -eq 'compact') {
    $state = Join-Path $team 'state.md'
    $fresh = ''
    try { $fresh = Get-StateFreshness $team } catch { }
    [void]$parts.Add('agent-crew: this session was just compacted. Rebuild your picture from the files below plus the summary: state.md is the base, together with this chat''s file, for open tasks, running agents and decisions; what the summary says happened after state.md was last written (its "Since state.md was last written" section) is newer and wins. Before anything else, in this reply, edit state.md so it is current again, and your chat file (do not append; rewrite Working on). ' + $fresh)
    if (Test-Path -LiteralPath $state -PathType Leaf) {
      [void]$parts.Add(@{ Text = "----- .claude/team/state.md (shared board) -----`n" + [System.IO.File]::ReadAllText($state).TrimEnd() + "`n----- end of state.md -----"; Short = 'agent-crew: read .claude/team/state.md now (too long to print here).' })
    }
    if ($chat) {
      $cf = Get-ChatStatePath $team $chat
      if (Test-Path -LiteralPath $cf -PathType Leaf) {
        [void]$parts.Add(@{ Text = "----- .claude/team/chats/$chat.md (this chat) -----`n" + [System.IO.File]::ReadAllText($cf).TrimEnd() + "`n----- end of chat file -----"; Short = "agent-crew: read .claude/team/chats/$chat.md now (too long to print here)." })
      }
    }
    if ($chatBrief) { [void]$parts.Add(@{ Text = $chatBrief; Short = 'agent-crew: the other chats and messages did not fit here: read the board and .claude/team/chats/.' }) }
    if ($shared) { [void]$parts.Add(@{ Text = $shared; Short = 'agent-crew: your shared notes did not fit here: read .claude/team/shared/*.md for: [lead] or [all] now.' }) }
    Write-CappedOutput $parts.ToArray()
    exit 0
  }

  # The lead owns its compact window (.claude/team/session.json): copy it into the project settings.
  foreach ($line in @(Invoke-CompactWindowSync $team $root (Get-UserClaudeHomes))) { [void]$parts.Add($line) }
  # ... and its per-project subagent windows (agent_compact_windows) into the project's own agent files.
  foreach ($line in @(Invoke-AgentCompactSync $team $root)) { [void]$parts.Add($line) }
  # Subagent working-state files older than a week belong to finished work.
  try { Remove-OldAgentState $team } catch { }

  $reasons = @()
  $marker = Join-Path $team '.last-retro'
  if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) {
    $reasons += 'the retro never ran'
  } else {
    $age = (Get-Date) - (Get-Item -LiteralPath $marker).LastWriteTime
    if ($age.TotalDays -gt $retroDays) { $reasons += ("the last retro was {0} days ago" -f [int]$age.TotalDays) }
  }
  foreach ($v in @(Get-CapViolations $team)) { $reasons += $v }
  if ($reasons.Count -gt 0) {
    [void]$parts.Add('agent-crew: run the crew-retro skill now (' + ($reasons -join '; ') + ').')
  }

  if ($chatBrief) { [void]$parts.Add(@{ Text = $chatBrief; Short = 'agent-crew: the other chats and messages did not fit here: read the board and .claude/team/chats/.' }) }
  try { if (Test-StrictMode $root -FilesOnly) { [void]$parts.Add('agent-crew: strict mode is on: you only orchestrate. Edit nothing but the .claude/team files (a hook enforces it), delegate every change, and commit or merge only what PROJECT.md direct_to_main allows.') } } catch { }
  $project = Get-FrontMatter (Join-Path $team 'PROJECT.md')
  $installed = Get-CrewVersion
  $declared = $project['agent_crew_version']
  if ($installed -and $declared -and ([string]$declared -ne $installed)) {
    [void]$parts.Add("agent-crew: PROJECT.md was written for agent-crew $declared but $installed is installed; check the CHANGELOG for template changes.")
  }
  if ($shared) { [void]$parts.Add(@{ Text = $shared; Short = 'agent-crew: your shared notes did not fit here: read .claude/team/shared/*.md for: [lead] or [all] now.' }) }
  Write-CappedOutput $parts.ToArray()
  exit 0
} catch {
  exit 0
}

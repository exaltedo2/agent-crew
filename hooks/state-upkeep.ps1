<#
.SYNOPSIS
  UserPromptSubmit hook (fires in the main session, so for the lead only). Counts the prompts of each session and
  refreshes this chat's last_seen (chats/<chat-id>.json). On EVERY prompt, while something is wrong (board or chat file
  over its cap, a message for this chat on the board, a subagent state file that disagrees with the state files) it
  adds a short reminder until it is fixed. Every N-th prompt (default 5; .claude/team/session.json
  `state_upkeep_every`, 0 = off, also for the short reminders) it adds the full reminder to Claude's context:
  tidy .claude/team/state.md by editing it (archive finished lines, refresh stale ones, merge duplicates, add new
  decisions and requests) and check the sub-agents' state: .claude/agent-memory/*/MEMORY.md over 60 lines or 12 KB,
  dated lines older than 14 days, machine-specific absolute paths, and .claude/team/agent-state/*.md files older than
  a day whose agent is not listed in state.md. The text names only what is flagged and stays under about 1500 characters.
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
  $sid = ''
  if ($in -and $in.PSObject.Properties['session_id'] -and $in.session_id) { $sid = [string]$in.session_id }
  $chat = ''
  try { $chat = Update-ChatSeen $team $sid } catch { }
  $act = @{ Due = $false; Minutes = 0 }
  try { $act = Update-ChatActivity $team $sid } catch { }
  # state_upkeep_every 0 turns off the counted reminder and the short ones; the rest of this hook still runs.
  $count = 0
  if ($every -gt 0) { $count = Update-StateUpkeepCounter $root $sid }
  $counted = ($count -ge 1 -and ($count % $every) -eq 0)
  $full = $counted -or $act.Due
  $nag = ''
  if ($every -gt 0) { try { $nag = Get-UpkeepNag @(Get-UpkeepProblems $root $team $chat -SkipCovered:$full) } catch { } }
  # An agent-crew update (or an edit of the lead file) while this chat was open; a runaway background command.
  $extra = @()
  try { $n = Get-LeadChangeNotice $team $chat $root; if ($n) { $extra += $n } } catch { }
  try { $n = Get-BigTaskOutputNotice; if ($n) { $extra += $n } } catch { }
  $text = ''
  if ($full) {
    $text = if ($counted) { Get-StateUpkeepText $root $team $count $every $chat } else { Get-ActiveUpkeepText $root $team $chat $act.Minutes }
    if ($counted) { try { $text = $text + (Get-UpkeepExtras $team) } catch { } }
  }
  # The one-time notices come first: they are recorded as shown, so the length limit must never cut them.
  $text = @(@($extra) + @($text, $nag) | Where-Object { $_ }) -join "`n"
  if (-not $text) { exit 0 }
  if ($text.Length -gt 3500) { $text = $text.Substring(0, 3497) + '...' }
  $payload = @{ hookSpecificOutput = [ordered]@{ hookEventName = 'UserPromptSubmit'; additionalContext = $text } }
  Write-Output (ConvertTo-AsciiJson $payload 5)
  exit 0
} catch {
  exit 0
}

<#
.SYNOPSIS
  Validates a project's .claude/team folder. Exit code 0 = fine, 1 = at least one violation.

.DESCRIPTION
  Checks: the four team files exist; state.md <= 50, routing.md <= 150, roster.md <= 80 lines;
  every agent in the roster's Active table has an agent file (project .claude/agents or
  <ClaudeHome>/agents); at most 7 active agents; every such agent file has a one-line
  `description:` in its front matter; the `lead` agent, if it has a `tools:` list, includes
  `Skill` (without it the lead cannot run crew-bootstrap, crew-retro, crew-hire, crew-retire).
  Validates ram-guard.json in the project's .claude/team (a problem) and in <ClaudeHome>/team (a warning)
  when they exist. Warns (never fails) when a routing.md row names a model that is missing from the "Available
  models" list of <ClaudeHome>\team\USER.md and has no Fallback. Model names are free-form:
  unknown names are never rejected.
  Warns when CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1, CLAUDE_CODE_EFFORT_LEVEL, CLAUDE_CODE_SUBAGENT_MODEL or
  CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1 is set in the environment or the "env" block of the user/project settings.
  Validates .claude/team/session.json (the lead's compact window), prints INFO with the effective value and the
  source that wins, and warns when the settings differ from it, when CLAUDE_CODE_AUTO_COMPACT_WINDOW or a user
  setting overrides it, or when `idleCompaction` is false.
  Reads the Status and Since columns of the roster's Active table: warns (never fails) when more than one agent is
  `trial`, when a status is neither `trial` nor `kept`, when a trial has no valid `Since` date (YYYY-MM-DD) or is
  older than 14 days, and when a trial agent's own file sets a model other than sonnet/haiku or an effort of
  high, xhigh or max. `team_autonomy: ask|auto`: `auto` counts only when the front matter of
  <ClaudeHome>\team\USER.md says so; the one in .claude/team/PROJECT.md can only restrict (`ask`): `auto` there
  is ignored with a warning, any other value warns and counts as `ask`. Prints INFO when `auto` is in effect.
  Shared notes (.claude/team/shared/*.md, README.md excepted): warns when a note has no front matter, no `for:` list
  or no description, when `for:` names an agent that is neither `all`, `lead`, a built-in agent type, an active
  roster agent nor an agent file, when the `for: [all]` notes exceed 60 lines in total, and when the notes one
  agent receives exceed 150 lines. A roster agent without a file gets a hint when it is in the agent-crew catalog.
  Agent memories (.claude/agent-memory/*/MEMORY.md): warns when one has over 60 lines or 12 KB.

.PARAMETER Project     Project folder (default: current folder).
.PARAMETER ClaudeHome  User-level Claude folder (default: $env:CLAUDE_CONFIG_DIR when set, else $HOME\.claude).
#>
[CmdletBinding()]
param(
  [string]$Project = (Get-Location).Path,
  [string]$ClaudeHome = $(if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' })
)
$ErrorActionPreference = 'Stop'
. (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'hooks') 'crew-common.ps1')

$problems = New-Object System.Collections.Generic.List[string]
$team = Join-Path $Project '.claude/team'
if (-not (Test-Path -LiteralPath $team -PathType Container)) {
  Write-Output "FAIL: $team does not exist (run the crew-bootstrap skill)."
  exit 1
}

foreach ($name in 'PROJECT.md', 'routing.md', 'roster.md', 'state.md') {
  if (-not (Test-Path -LiteralPath (Join-Path $team $name) -PathType Leaf)) { $problems.Add("missing file .claude/team/$name") }
}
foreach ($v in @(Get-CapViolations $team)) { $problems.Add("over cap: $v") }

# Active agents from the roster table.
$active = New-Object System.Collections.Generic.List[string]
$trialAgents = New-Object System.Collections.Generic.List[string]
$trialSince = @{}
$trialUserApproved = New-Object System.Collections.Generic.List[string]
$trialFileWarn = New-Object System.Collections.Generic.List[string]
$badStatus = New-Object System.Collections.Generic.List[string]
$statusCol = -1
$sinceCol = -1
$evidenceCol = -1
$rosterPath = Join-Path $team 'roster.md'
$rosterNoActive = $false
if (Test-Path -LiteralPath $rosterPath -PathType Leaf) {
  $rosterLines = [System.IO.File]::ReadAllLines($rosterPath)
  # The agents are the table under "## Active". A roster without that heading (hand-edited) is a problem, but its
  # table before the first "##" heading is still read, so the other checks keep working instead of seeing 0 agents.
  $rosterNoActive = -not (@($rosterLines | Where-Object { $_ -match '^##\s+Active\s*$' }).Count -gt 0)
  $inActive = $rosterNoActive
  foreach ($line in $rosterLines) {
    if ($line -match '^##\s+(.+?)\s*$') { $inActive = ($Matches[1] -ieq 'Active'); continue }
    if (-not $inActive) { continue }
    if ($line -notmatch '^\s*\|') { continue }
    $cells = @($line.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
    if ($cells.Count -eq 0) { continue }
    $first = $cells[0].Trim('`')
    if ($first -ieq 'Name' -or $first -ieq 'Agent') {
      $statusCol = -1; $sinceCol = -1; $evidenceCol = -1
      for ($c = 0; $c -lt $cells.Count; $c++) {
        if ($cells[$c] -ieq 'Status') { $statusCol = $c }
        if ($cells[$c] -ieq 'Since') { $sinceCol = $c }
        if ($cells[$c] -ieq 'Evidence') { $evidenceCol = $c }
      }
      continue
    }
    if ($first -match '^[-: ]*$' -or $first.StartsWith('<')) { continue }
    $active.Add($first)
    if ($statusCol -ge 0 -and $cells.Count -gt $statusCol) {
      $st = $cells[$statusCol].Trim('`').ToLowerInvariant()
      if ($st -eq 'trial') {
        $trialAgents.Add($first)
        $trialSince[$first] = if ($sinceCol -ge 0 -and $cells.Count -gt $sinceCol) { $cells[$sinceCol].Trim('`') } else { '' }
        # The model/effort guardrail is for hires the lead made itself; a trial the user approved may use what they chose.
        if ($evidenceCol -ge 0 -and $cells.Count -gt $evidenceCol -and $cells[$evidenceCol].Trim('`') -match '(?i)^user-approved') { $trialUserApproved.Add($first) }
      }
      elseif ($st -ne 'kept') { $badStatus.Add("$first ($($cells[$statusCol]))") }
    }
  }
}
if ($rosterNoActive) {
  $problems.Add("roster.md has no '## Active' heading: put the table of active agents under it (read the table before the first '##' heading for now: $($active.Count) agents).")
} elseif ((Test-Path -LiteralPath $rosterPath -PathType Leaf) -and $active.Count -eq 0) {
  $problems.Add("roster.md '## Active' has no agent rows: at least the lead belongs there.")
}
if ($active.Count -gt $script:CrewMaxActiveAgents) {
  $problems.Add("$($active.Count) active agents in roster.md (maximum $($script:CrewMaxActiveAgents))")
}

foreach ($agent in $active) {
  $candidates = @(
    (Join-Path $Project ".claude/agents/$agent.md"),
    (Join-Path $ClaudeHome "agents/$agent.md")
  )
  $found = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
  if (-not $found) {
    $hint = ''
    if (Test-Path -LiteralPath (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'catalog') "$agent.md") -PathType Leaf) { $hint = "; it is in the agent-crew catalog: copy catalog/$agent.md to the project's .claude/agents/ (crew-hire)" }
    $problems.Add("roster lists '$agent' as active but no agent file exists (looked in .claude/agents and $ClaudeHome\agents)$hint"); continue
  }

  $lines = [System.IO.File]::ReadAllLines($found)
  if ($lines.Length -eq 0 -or $lines[0].Trim() -ne '---') { $problems.Add("agent '$agent': $found has no front matter"); continue }
  $descIndex = -1; $end = -1
  for ($i = 1; $i -lt $lines.Length; $i++) {
    if ($lines[$i].Trim() -eq '---') { $end = $i; break }
    if ($descIndex -lt 0 -and $lines[$i] -match '^description:') { $descIndex = $i }
  }
  if ($end -lt 0) { $problems.Add("agent '$agent': front matter is not closed"); continue }
  if ($descIndex -lt 0) { $problems.Add("agent '$agent': no description in front matter"); continue }
  $value = ($lines[$descIndex] -replace '^description:\s*', '').Trim()
  if ($value -eq '' -or $value -match '^[|>][+-]?$') { $problems.Add("agent '$agent': description must be one line of text"); continue }
  if ($descIndex + 1 -lt $end -and $lines[$descIndex + 1] -match '^\s+\S') { $problems.Add("agent '$agent': description spans several lines") }
  if (($trialAgents -contains $agent) -and -not ($trialUserApproved -contains $agent)) {
    for ($i = 1; $i -lt $end; $i++) {
      if ($lines[$i] -match '^model:\s*(.*?)\s*$') {
        $mv = $Matches[1].Trim('"', "'").Trim()
        if ($mv -ne '' -and $mv -notmatch '(?i)sonnet|haiku') { $trialFileWarn.Add("trial agent '$agent' ($found) sets model '$mv': a trial agent may use sonnet at most (a bigger model needs the user's OK per job).") }
      }
      if ($lines[$i] -match '^effort:\s*(.*?)\s*$') {
        $ev = $Matches[1].Trim('"', "'").Trim()
        if ($ev -match '(?i)^(high|xhigh|max)$') { $trialFileWarn.Add("trial agent '$agent' ($found) sets effort '$ev': a trial agent may use medium at most.") }
      }
    }
  }
  if ($agent -eq 'lead') {
    for ($i = 1; $i -lt $end; $i++) {
      if ($lines[$i] -match '^tools:\s*(.*)$') {
        # Accepts "A, B", "[A, B]", quoted items and a YAML block list ("- A" lines).
        $raw = $Matches[1].Trim()
        $items = @()
        if ($raw -eq '') {
          for ($j = $i + 1; $j -lt $end -and $lines[$j] -match '^\s*-\s*(.+?)\s*$'; $j++) { $items += $Matches[1] }
        } else {
          $items = @($raw.Trim('[', ']') -split ',')
        }
        $tools = @($items | ForEach-Object { $_.Trim().Trim('"', "'").Trim() } | Where-Object { $_ })
        if ($tools -notcontains 'Skill') { $problems.Add("agent 'lead' ($found): tools list lacks Skill, so the lead cannot run the crew skills") }
        break
      }
    }
  }
}

# Routing rows vs the user's available models: a warning only, names are free-form aliases.
$warnings = New-Object System.Collections.Generic.List[string]
if ($trialAgents.Count -gt 1) {
  $warnings.Add("$($trialAgents.Count) agents are 'trial' in roster.md ($($trialAgents -join ', ')): at most one trial agent at a time (judge or retire one first).")
}
foreach ($w in $trialFileWarn) { $warnings.Add($w) }
foreach ($t in $trialAgents) {
  $sv = [string]$trialSince[$t]
  $sd = [datetime]::MinValue
  if (-not [datetime]::TryParseExact($sv, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$sd)) {
    $warnings.Add("trial agent '$t' has no valid Since date (YYYY-MM-DD) in roster.md: its age and its usage cap cannot be checked.")
  } elseif (([datetime]::Today - $sd).TotalDays -gt 14) {
    $warnings.Add("trial agent '$t' was hired on $sv, more than 14 days ago: judge it on what exists (kept or retire it).")
  }
}
if ($badStatus.Count -gt 0) {
  $warnings.Add("roster.md Status must be 'trial' or 'kept': $($badStatus -join ', ').")
}
# team_autonomy (ask | auto): `auto` counts only when USER.md says so; PROJECT.md can only restrict (ask).
# Missing, empty or unknown values mean ask.
$autonomyInfo = $null
$userAuto = $false; $projectRestricts = $false
$fmUserAuto = Get-FrontMatter (Join-Path (Join-Path $ClaudeHome 'team') 'USER.md')
if ($fmUserAuto.Contains('team_autonomy')) {
  $rawU = (@($fmUserAuto['team_autonomy']) -join ' ').Trim().Trim('"', "'").ToLowerInvariant()
  if ($rawU -eq 'auto') { $userAuto = $true }
  elseif ($rawU -ne 'ask') { $warnings.Add("USER.md team_autonomy '$rawU' is not 'ask' or 'auto': it counts as 'ask'.") }
}
$fmProjAuto = Get-FrontMatter (Join-Path $team 'PROJECT.md')
if ($fmProjAuto.Contains('team_autonomy')) {
  $rawP = (@($fmProjAuto['team_autonomy']) -join ' ').Trim().Trim('"', "'").ToLowerInvariant()
  if ($rawP -eq 'auto') { $warnings.Add("PROJECT.md team_autonomy 'auto' is ignored: only ~/.claude/team/USER.md can enable it (PROJECT.md may only set 'ask').") }
  elseif ($rawP -ne 'ask') { $projectRestricts = $true; $warnings.Add("PROJECT.md team_autonomy '$rawP' is not 'ask' or 'auto': it counts as 'ask'.") }
  else { $projectRestricts = $true }
}
$autonomy = if ($userAuto -and -not $projectRestricts) { 'auto' } else { 'ask' }
if ($autonomy -eq 'auto') { $autonomyInfo = "team_autonomy: auto (from USER.md): the lead hires, keeps and retires the agents it hired itself without asking" }
$userPath = Join-Path $ClaudeHome 'team/USER.md'
$routingPath = Join-Path $team 'routing.md'
if ((Test-Path -LiteralPath $userPath -PathType Leaf) -and (Test-Path -LiteralPath $routingPath -PathType Leaf)) {
  # Accepts "- Available models: a, b" and the old "- Models available to me: a, b", with models
  # comma separated and/or one per indented line; "Never use" works the same (also as a sub-bullet).
  $available = @(); $never = @(); $mode = $null
  function Add-Names([string]$Text, [string]$Into) {
    $t = ($Text -replace '<!--.*?-->', '').Trim()
    foreach ($x in ($t -split '[,;]')) {
      $x = $x.Trim().Trim('`', '"', "'").Trim().ToLowerInvariant()
      if ($x -and -not $x.StartsWith('<')) {
        if ($Into -eq 'avail') { $script:available += $x } else { $script:never += $x }
      }
    }
  }
  foreach ($l in [System.IO.File]::ReadAllLines($userPath)) {
    if ($l -match '^\s*-?\s*(Available models|Models available to me)[^:]*:\s*(.*)$') { $mode = 'avail'; Add-Names $Matches[2] 'avail' }
    elseif ($l -match '^\s*-?\s*Never use[^:]*:\s*(.*)$') { $mode = 'never'; Add-Names $Matches[1] 'never' }
    elseif ($mode -and $l -match '^\s+-?\s*(\S.*)$') { Add-Names $Matches[1] $mode }
    else { $mode = $null }
  }
  $available = @($available | Where-Object { $never -notcontains $_ })
  if ($available.Count -eq 0) {
    $warnings.Add("no 'Available models' list found in $userPath, so the model names in routing.md were not checked")
  }
  if ($available.Count -gt 0) {
    $modelCol = -1; $fallbackCol = -1
    foreach ($l in [System.IO.File]::ReadAllLines($routingPath)) {
      if ($l -notmatch '^\s*\|') { continue }
      $cells = @($l.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
      if ($cells.Count -gt 1 -and $cells[1] -ieq 'Model') {
        $modelCol = 1; $fallbackCol = -1
        for ($c = 0; $c -lt $cells.Count; $c++) { if ($cells[$c] -ieq 'Fallback') { $fallbackCol = $c } }
        continue
      }
      if ($modelCol -lt 0 -or $cells.Count -le $modelCol -or $cells[$modelCol] -match '^[-: ]*$') { continue }
      $m = $cells[$modelCol].ToLowerInvariant().Trim('`')
      if ($m -eq 'current') { continue }
      $fb = ''
      if ($fallbackCol -ge 0 -and $cells.Count -gt $fallbackCol) { $fb = $cells[$fallbackCol] }
      if (($available -notcontains $m -or $never -contains $m) -and ($fb -match '^[-: ]*$')) {
        $warnings.Add("routing.md row '$($cells[0])' names model '$($cells[$modelCol])', which is not in USER.md Available models, and has no Fallback")
      }
    }
  }
}

# RAM guard config files (hooks/ram-guard.ps1 fails open on a bad file, so a mistake would go unnoticed).
# A bad project file is a problem (it is committed with the project); a bad user or shipped file is a warning.
$ramConfig = New-RamConfig
$ramShipped = New-Object System.Collections.Generic.List[string]
$ramUser = New-Object System.Collections.Generic.List[string]
$ramProject = New-Object System.Collections.Generic.List[string]
Read-RamLayer $ramConfig (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'data') 'ram-guard.json') 'shipped' $ramShipped
$ramUserFile = Join-Path (Join-Path $ClaudeHome 'team') 'ram-guard.json'
$ramProjectFile = Join-Path $team 'ram-guard.json'
Read-RamLayer $ramConfig $ramUserFile 'user' $ramUser
Read-RamLayer $ramConfig $ramProjectFile 'project' $ramProject
if ((Test-Path -LiteralPath $ramUserFile -PathType Leaf) -or (Test-Path -LiteralPath $ramProjectFile -PathType Leaf)) {
  foreach ($name in $ramConfig.kinds.Keys) {
    $why = Get-RamKindProblem $ramConfig.kinds[$name]
    if ($why) { $ramUser.Add("ram-guard: kind '$name' is skipped by the hook: $why.") }
  }
}
foreach ($w in $ramShipped) { $warnings.Add($w) }
foreach ($w in $ramUser) { $warnings.Add($w) }
foreach ($w in $ramProject) { $problems.Add($w) }

# USER.md `lead_writable` (optional): warn on entries the guard will never honour.
$userFm = Get-FrontMatter (Join-Path (Join-Path $ClaudeHome 'team') 'USER.md')
foreach ($g in @($userFm['lead_writable'])) {
  if ([string]::IsNullOrWhiteSpace($g)) { continue }
  $why = Get-UserLeadGlobProblem $g
  if ($why) { $warnings.Add("USER.md lead_writable '$g' is ignored by the guard: $why"); continue }
  $d = ($g.Trim() -split '[*?]')[0]
  if ($d.StartsWith('~')) { $d = (ConvertTo-SlashPath $HOME).TrimEnd('/') + $d.Substring(1) }
  while ($d) {
    if ([System.IO.Directory]::Exists((Join-Path $d '.git')) -or [System.IO.File]::Exists((Join-Path $d '.git'))) {
      $warnings.Add("USER.md lead_writable '$g' is inside a git repository: the guard never allows it (code changes go through a PR)"); break
    }
    $parent = Split-Path -Parent $d
    if ([string]::IsNullOrEmpty($parent) -or $parent -eq $d) { break }
    $d = $parent
  }
}

# Settings that silently override the routing (model / effort per Agent call) or change how subagent calls run.
# Looked up in the process environment and in the "env" block of the user and project settings files. Read only.
$overrides = [ordered]@{
  'CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS' = @{ Bad = { param($v) $v -eq '1' }; Why = 'named subagent calls may launch as teammates (other cost, no resume, plans auto-approved); agent-crew expects it off' }
  'CLAUDE_CODE_EFFORT_LEVEL'             = @{ Bad = { param($v) $v -ne '' }; Why = 'it overrides the effort of every agent and every routing row' }
  'CLAUDE_CODE_SUBAGENT_MODEL'           = @{ Bad = { param($v) $v -ne '' }; Why = 'it replaces the model of subagents that have none set (routing rows pass one, so this mainly changes agent-file defaults)' }
  'CLAUDE_CODE_SUBAGENT_MODEL_FORCE'     = @{ Bad = { param($v) $v -eq '1' }; Why = 'it overrides the model of every subagent, including every routing row' }
}
$settingsFiles = @(
  (Join-Path $ClaudeHome 'settings.json'),
  (Join-Path $Project '.claude/settings.json'),
  (Join-Path $Project '.claude/settings.local.json')
)
foreach ($name in $overrides.Keys) {
  $sources = New-Object System.Collections.Generic.List[string]
  $envValue = [Environment]::GetEnvironmentVariable($name)
  if ($null -ne $envValue -and (& $overrides[$name].Bad ([string]$envValue).Trim())) { $sources.Add('the environment') }
  foreach ($f in $settingsFiles) {
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
    try {
      $json = Get-Content -LiteralPath $f -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
      $prop = if ($json -and $json.env) { $json.env.PSObject.Properties[$name] } else { $null }
      if ($prop -and $null -ne $prop.Value -and (& $overrides[$name].Bad ([string]$prop.Value).Trim())) { $sources.Add($f) }
    } catch { }
  }
  if ($sources.Count -gt 0) { $warnings.Add("$name is set (in $($sources -join ', ')): $($overrides[$name].Why).") }
}

# Lead compact window: .claude/team/session.json (owned by the lead) is copied by the SessionStart hook into the project
# .claude/settings.local.json. Documented precedence: env CLAUDE_CODE_AUTO_COMPACT_WINDOW > --autocompact flag (not
# visible from here) > modelSettings.<model>.autoCompactWindow > top-level autoCompactWindow (local > project > user; managed settings above all). Read only.
$cwInfo = $null
$cwSession = Get-CompactSession $team
if ($cwSession.Exists) {
  if ($cwSession.Problem) {
    $warnings.Add("session.json is unusable ($($cwSession.Problem)): the hook leaves autoCompactWindow untouched. Expected {`"lead_compact_window`": 200000, `"reason`": `"...`", `"updated`": `"...`"} with a whole number of tokens.")
  } else {
    if ($cwSession.Clamped) { $warnings.Add("session.json lead_compact_window $($cwSession.Requested) is below the minimum $($script:CompactMin); the hook uses $($cwSession.Value).") }
    $cwLocalFile = Join-Path $Project '.claude/settings.local.json'
    $cwProjFile = Join-Path $Project '.claude/settings.json'
    $cwLocal = Read-JsonFile $cwLocalFile
    $cwProj = Read-JsonFile $cwProjFile
    $localVal = if ($cwLocal -and $cwLocal.PSObject.Properties['autoCompactWindow']) { [string]$cwLocal.autoCompactWindow } else { '' }
    $projVal = if ($cwProj -and $cwProj.PSObject.Properties['autoCompactWindow']) { [string]$cwProj.autoCompactWindow } else { '' }
    $overrides2 = @(Get-CompactUserOverrides @($ClaudeHome) $Project)
    $winner = $null; $winnerVal = $null
    if ($overrides2.Count -gt 0) {
      $winner = $overrides2[0]
      $warnings.Add("a higher-priority setting wins over session.json ($($cwSession.Value)): $($overrides2 -join '; '). The hook leaves settings.local.json untouched. (The --autocompact flag cannot be seen from here.)")
    } elseif ($localVal -ne '') { $winner = "$cwLocalFile"; $winnerVal = $localVal }
    elseif ($projVal -ne '') { $winner = "$cwProjFile"; $winnerVal = $projVal }
    else {
      $cwUserFile = Join-Path $ClaudeHome 'settings.json'
      $cwUser = Read-JsonFile $cwUserFile
      if ($cwUser -and $cwUser.PSObject.Properties['autoCompactWindow'] -and $null -ne $cwUser.autoCompactWindow) { $winner = $cwUserFile; $winnerVal = [string]$cwUser.autoCompactWindow }
    }
    if ($overrides2.Count -eq 0) {
      if ($localVal -ne '' -and $localVal -ne [string]$cwSession.Value) {
        $warnings.Add("session.json says $($cwSession.Value) but autoCompactWindow in $cwLocalFile is $localVal; the hook syncs it at the next session start.")
      }
      if ($localVal -eq '' -and $projVal -ne '' -and $projVal -ne [string]$cwSession.Value) {
        $warnings.Add("session.json says $($cwSession.Value) but autoCompactWindow in $cwProjFile is $projVal; the hook will write $($cwSession.Value) to settings.local.json, which wins over it.")
      }
      if ($localVal -ne '' -and $projVal -ne '' -and $projVal -ne $localVal) {
        $warnings.Add("autoCompactWindow differs between $cwProjFile ($projVal) and $cwLocalFile ($localVal): the local file wins.")
      }
    }
    if ($winner -and $null -ne $winnerVal) { $cwInfo = "lead compact window: $winnerVal in effect from $winner (session.json: $($cwSession.Value))" }
    elseif ($winner) { $cwInfo = "lead compact window: set by $winner (session.json: $($cwSession.Value))" }
    else { $cwInfo = "lead compact window: session.json says $($cwSession.Value), not yet in settings.local.json (the hook writes it at the next session start)" }
  }
}
if (-not $cwSession.Exists) { $cwInfo = 'no session.json: the lead should create it (templates/session.json in agent-crew) so its compact window is managed' }
# The ledger and agent-context read Claude Code's transcripts, which Claude Code deletes after cleanupPeriodDays
# (30 by default): with a short period the retro and the optimizer measure only the last weeks.
$retention = $null
$userSettings = Read-JsonFile (Join-Path $ClaudeHome 'settings.json')
if ($userSettings -and $userSettings.PSObject.Properties['cleanupPeriodDays']) { try { $retention = [int]$userSettings.cleanupPeriodDays } catch { } }
$retentionInfo = ''
if ($null -eq $retention -or $retention -lt 90) {
  $shown = if ($null -eq $retention) { '30 (the default)' } else { [string]$retention }
  $retentionInfo = "transcripts are kept $shown days, so the ledger and the retro see only that much history; ""cleanupPeriodDays"": 90 or more in your settings.json keeps enough to compare months."
}
foreach ($f in @((Join-Path $ClaudeHome 'settings.json'), (Join-Path $Project '.claude/settings.json'), (Join-Path $Project '.claude/settings.local.json'))) {
  $j = Read-JsonFile $f
  if ($j -and $j.PSObject.Properties['idleCompaction'] -and $j.idleCompaction -eq $false) {
    $warnings.Add("idleCompaction is false in ${f}: an idle session is not compacted before the prompt cache expires.")
  }
}

# Subagent compact windows (session.json agent_compact_windows): validated here, written by the SessionStart hook.
$acw = Get-AgentCompactWindows $team
foreach ($p in $acw.Problems) { $warnings.Add("session.json: $p; the hook ignores that entry.") }
foreach ($e in $acw.Entries) {
  if ($e.Clamped) { $warnings.Add("session.json agent_compact_windows.$($e.Name) $($e.Requested) is below the minimum $($script:AgentCompactMin); the hook uses $($e.Value).") }
  $af = Join-Path $Project ".claude/agents/$($e.Name).md"
  if (-not (Test-Path -LiteralPath $af -PathType Leaf)) {
    $warnings.Add("session.json agent_compact_windows names '$($e.Name)' but the project has no .claude/agents/$($e.Name).md; the shipped default stays.")
  } else {
    $cur = Get-FrontMatterNumber $af 'autoCompactWindow'
    $curText = if ($null -eq $cur) { 'none' } else { [string]$cur }
    if ($cur -ne $e.Value) { $warnings.Add("session.json says $($e.Name) $($e.Value) but .claude/agents/$($e.Name).md has $curText; the hook syncs it at the next session start.") }
  }
}

# Shared notes (.claude/team/shared/*.md): every note must reach someone, and stay under the caps the hooks use.
$sharedNotes = @(Get-SharedNotes $team)
if ($sharedNotes.Count -gt 0) {
  $known = @{ 'all' = $true; 'lead' = $true }
  foreach ($b in $script:BuiltinAgentTypes) { $known[$b] = $true }
  foreach ($a in $active) { $known[$a.ToLowerInvariant()] = $true }
  foreach ($d in @((Join-Path $Project '.claude/agents'), (Join-Path $ClaudeHome 'agents'))) {
    if (Test-Path -LiteralPath $d -PathType Container) {
      foreach ($f in @(Get-ChildItem -LiteralPath $d -Filter '*.md' -File)) { $known[$f.BaseName.ToLowerInvariant()] = $true }
    }
  }
  $allLines = 0
  foreach ($n in $sharedNotes) {
    if ($n.Problem) { $warnings.Add("shared note $($n.Rel): $($n.Problem); no agent receives it."); continue }
    foreach ($name in $n.For) {
      if (-not $known.ContainsKey($name)) { $warnings.Add("shared note $($n.Rel) is for '$name', which is neither 'all', 'lead', an active roster agent nor an agent file: nobody of that name receives it.") }
    }
    if ($n.For -contains 'all') { $allLines += $n.Lines }
  }
  if ($allLines -gt $script:SharedMaxLinesAll) {
    $warnings.Add("shared notes for 'all' have $allLines lines in total (cap $($script:SharedMaxLinesAll)): every agent and the lead read them at each start; move agent-specific lines to notes with a narrower for: list.")
  }
  $targets = @('lead') + @($active | ForEach-Object { $_.ToLowerInvariant() }) + @($sharedNotes | ForEach-Object { $_.For } | Where-Object { $_ -ne 'all' })
  foreach ($t in @($targets | Select-Object -Unique)) {
    $sum = 0
    foreach ($n in @(Get-SharedNotesFor $sharedNotes $t)) { $sum += $n.Lines }
    if ($sum -gt $script:SharedMaxLinesPerAgent) {
      $warnings.Add("shared notes for '$t' have $sum lines (cap $($script:SharedMaxLinesPerAgent)): the hook passes only the notes that fit and lists the rest by path; shorten or split them.")
    }
  }
}

# Agent memories (.claude/agent-memory/*/MEMORY.md): loaded into that agent's context when it starts, so keep them small.
foreach ($m in @(Get-AgentMemoryReport $Project | Where-Object { $_.OverCap })) {
  $warnings.Add("agent memory $($m.Name): $($m.Lines) lines, $([Math]::Round($m.Bytes / 1024.0, 1)) KB (caps $($script:AgentMemoryMaxLines) lines, $([Math]::Round($script:AgentMemoryMaxBytes / 1024.0, 0)) KB): keep reusable general rules, move per-task logs to an archive file in the same folder. The state-upkeep hook reminds the lead.")
}

foreach ($w in $warnings) { Write-Output "WARN: $w" }
if ($cwInfo) { Write-Output "INFO: $cwInfo" }
if ($retentionInfo) { Write-Output "INFO: $retentionInfo" }
if ($autonomyInfo) { Write-Output "INFO: $autonomyInfo" }
if ($problems.Count -eq 0) {
  Write-Output "OK: .claude/team passes ($($active.Count) active agents)."
  exit 0
}
foreach ($p in $problems) { Write-Output "FAIL: $p" }
exit 1

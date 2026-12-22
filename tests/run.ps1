<#
.SYNOPSIS
  Test runner for agent-crew. Plain PowerShell, no Pester. Exit code 0 = all passed.
  Runs: ledger.ps1 on the fixtures, check-team.ps1 on the fixtures, every hook with sample
  stdin JSON, and the installer against a temporary Claude folder.
  Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests\run.ps1 [-Part 1..5]
  -Part runs one of five independent parts (they can run at the same time); without it everything runs:
  1 ledger, check-team; 2 path guard, caps, agent state, session start; 3 state upkeep, chats, routing;
  4 shell-guard, session links, RAM guard; 5 the 1.2.3 review fixes, agent-context, installers.
#>
param([ValidateRange(0, 5)][int]$Part = 0)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Fixtures = Join-Path $PSScriptRoot 'fixtures'
$Work = Join-Path $PSScriptRoot ('.tmp\' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Work -Force | Out-Null
# Background task outputs are looked for here instead of the real temp folder (state-upkeep's big-output check).
$env:AGENT_CREW_TASK_DIR = Join-Path $Work 'tasks'
New-Item -ItemType Directory -Path $env:AGENT_CREW_TASK_DIR -Force | Out-Null
$PS =(Get-Command powershell.exe -ErrorAction SilentlyContinue)
if (-not $PS) { $PS = Get-Command pwsh -ErrorAction Stop }
$PsExe = $PS.Source

$script:Passed = 0
$script:Failed = 0

function Check([string]$Name, [bool]$Condition, [string]$Detail = '') {
  if ($Condition) { $script:Passed++; Write-Host "  ok   $Name" }
  else { $script:Failed++; Write-Host "  FAIL $Name $Detail" -ForegroundColor Red }
}
function Test-Part([int]$N) { return ($Part -eq 0 -or $Part -eq $N) }
function Section([string]$Title) { Write-Host ""; Write-Host "== $Title" }

function Invoke-Script([string]$Script, [string[]]$Arguments = @(), [string]$StdIn = $null, [string]$WorkingDirectory = $Root, [switch]$Utf8) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $PsExe
  $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $Script + '"'
  foreach ($a in $Arguments) { $argLine += ' "' + $a + '"' }
  $psi.Arguments = $argLine
  $psi.UseShellExecute = $false
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.WorkingDirectory = $WorkingDirectory
  if ($Utf8) { $psi.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false) }
  $p = [System.Diagnostics.Process]::Start($psi)
  if ($null -ne $StdIn) {
    $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($StdIn)
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
  }
  $p.StandardInput.Close()
  $out = $p.StandardOutput.ReadToEnd()
  $err = $p.StandardError.ReadToEnd()
  $p.WaitForExit()
  return [pscustomobject]@{ Exit = $p.ExitCode; Out = $out; Err = $err }
}

# Hermetic wrappers: never read the real ~/.claude (a local price file, a USER.md) during tests.
function Invoke-Ledger([string[]]$Arguments) {
  if ($Arguments -notcontains '-LocalPrices') { $Arguments += @('-LocalPrices', (Join-Path $Work 'no-such-prices.local.json')) }
  # A frozen price table keeps the expected costs stable when data/prices.json follows new list prices.
  if ($Arguments -notcontains '-Prices') { $Arguments += @('-Prices', (Join-Path $Fixtures 'prices-frozen.json')) }
  return Invoke-Script (Join-Path $Root 'scripts\ledger.ps1') $Arguments
}
function Invoke-Check([string[]]$Arguments) {
  if ($Arguments -notcontains '-ClaudeHome') { $Arguments += @('-ClaudeHome', (Join-Path $Fixtures 'team-ok\claude-home')) }
  return Invoke-Script (Join-Path $Root 'scripts\check-team.ps1') $Arguments
}

function ConvertTo-Slash([string]$p) { return $p.Replace('\', '/') }

# Hermetic: the developer's own settings must not leak into check-team's output.
$envNames = 'CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS', 'CLAUDE_CODE_EFFORT_LEVEL', 'CLAUDE_CODE_SUBAGENT_MODEL', 'CLAUDE_CODE_SUBAGENT_MODEL_FORCE', 'CLAUDE_CODE_AUTO_COMPACT_WINDOW', 'CLAUDE_CONFIG_DIR', 'AGENT_CREW_STRICT_MODE'
$savedEnv = @{}; foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
# Chats: never look up the real Claude Code process from the tests (CI has none, a developer has one).
$env:AGENT_CREW_CHAT_PROCESS = 'none'
try {
  # ------------------------------------------------------------------ set-up every part uses
  $ok = Join-Path $Fixtures 'team-ok'
  $exp = Get-Content -Raw (Join-Path $PSScriptRoot 'expected\ledger.json') | ConvertFrom-Json
  $projects = Join-Path $Fixtures 'projects'
  $hooks = Join-Path $Root 'hooks'
  $proj = Join-Path $Work 'proj'
  Copy-Item -Recurse -LiteralPath $ok -Destination $proj
  New-Item -ItemType Directory -Path (Join-Path $proj 'src') | Out-Null
  $pj = ConvertTo-Slash $proj
  function Guard($agent, $file, $cwd = $proj, $extra = '') {
    $agentJson = if ($agent) { '"agent_type":"' + $agent + '",' } else { '' }
    $json = '{"cwd":"' + (ConvertTo-Slash $cwd) + '","hook_event_name":"PreToolUse","tool_name":"Write",' + $agentJson + '"tool_input":{"file_path":"' + ($file.Replace('\', '/')) + '"}}'
    return Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() $json
  }
  function Start-Hook($source, $cwd = $pj) {
    return Invoke-Script (Join-Path $hooks 'session-start.ps1') @() ('{"cwd":"' + $cwd + '","hook_event_name":"SessionStart","source":"' + $source + '","agent_type":"lead"}')
  }

  if (Test-Part 1) {
  # ------------------------------------------------------------------ ledger
  Section 'ledger.ps1'
  $ledger = Join-Path $Root 'scripts\ledger.ps1'
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-Alias', 'bug-hunter=reviewer', '-Format', 'json')
  Check 'ledger exits 0' ($r.Exit -eq 0) $r.Err
  $got = $r.Out | ConvertFrom-Json
  Check 'request count (dedupe, synthetic and user lines ignored)' ($got.requests -eq $exp.requests) "got $($got.requests)"
  Check 'total cost' ([Math]::Abs($got.totalCostUsd - $exp.totalCostUsd) -lt 1e-6) "got $($got.totalCostUsd)"
  foreach ($prop in $exp.byAgent.PSObject.Properties) {
    $e = $prop.Value
    $g = @($got.byAgent | Where-Object { $_.Agent -eq $prop.Name })
    Check "agent '$($prop.Name)' present" ($g.Count -eq 1)
    if ($g.Count -eq 1) {
      $g = $g[0]
      Check "agent '$($prop.Name)' tokens" (($g.Spawns -eq $e.spawns) -and ($g.Input -eq $e.input) -and ($g.CacheWrite -eq $e.cacheWrite) -and ($g.CacheRead -eq $e.cacheRead) -and ($g.Output -eq $e.output)) ($g | ConvertTo-Json -Compress)
      Check "agent '$($prop.Name)' cost" ([Math]::Abs($g.Cost - $e.cost) -lt 1e-6) "got $($g.Cost)"
    }
  }
  $rowsOk = ($got.rows.Count -eq $exp.rows.Count)
  for ($i = 0; $rowsOk -and $i -lt $exp.rows.Count; $i++) {
    $a = $got.rows[$i]; $b = $exp.rows[$i]
    if (-not (($a.Agent -eq $b.agent) -and ($a.Model -eq $b.model) -and ($a.Effort -eq $b.effort) -and ($a.Output -eq $b.output))) { $rowsOk = $false }
  }
  Check 'detail rows (sorted by cost; meta model/effort, fallback to message model and "default")' $rowsOk ($got.rows | ConvertTo-Json -Compress)

  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-Format', 'json')
  $g = $r.Out | ConvertFrom-Json
  Check 'without -Alias the agent keeps its own name' (@($g.byAgent | Where-Object { $_.Agent -eq 'bug-hunter' }).Count -eq 1)
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-Since', '2026-01-15', '-Format', 'json', '-MainAgent', 'lead')
  $g = $r.Out | ConvertFrom-Json
  Check '-Since filters old requests' ($g.requests -eq 1 -and [Math]::Abs($g.totalCostUsd - 6.0) -lt 1e-6) $r.Out
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-Session', 'nope', '-Format', 'json')
  $g = $r.Out | ConvertFrom-Json
  Check '-Session filters sessions' ($g.requests -eq 0)
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-MainAgent', 'lead', '-Format', 'md')
  Check 'markdown output has a table and the main agent name' (($r.Out -match '\| lead \|') -and ($r.Out -match 'Share of usage'))
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects)
  Check 'table output runs' (($r.Exit -eq 0) -and ($r.Out -match 'By agent type'))
  $r = Invoke-Ledger @('-Project', 'C:\nowhere', '-ProjectsRoot', $projects)
  Check 'unknown project exits 1' ($r.Exit -eq 1)

  # Warnings and prices: ids without an exact price are flagged, legacy opus is priced at its own
  # rate, unparseable lines are reported, everything is labelled as an estimate.
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-Format', 'json')
  $g = $r.Out | ConvertFrom-Json
  Check 'json output is labelled estimated' ($g.estimated -eq $true)
  Check 'a new version of a known family (claude-opus-5-5) gives no warning' ((@($g.unknownModels).Count -eq 0) -and (@($g.warnings | Where-Object { $_ -match 'unknown model family' }).Count -eq 0))
  Check 'a request in a main file and a subagent file is counted once (subagent wins, any read order)' (($g.requests -eq 4) -and (@($g.byAgent | Where-Object { $_.Agent -eq 'bug-hunter' }).Count -eq 1))
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects)
  Check 'text output (usage mode) says estimated and has no dollars' (($r.Out -match 'ESTIMATES') -and ($r.Out -notmatch '\$') -and ($r.Out -match 'Share %') -and ($r.Out -match 'share of usage'))
  $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-ProjectsRoot', $projects, '-Mode', 'cost')
  Check 'cost mode shows dollars and the estimated total' (($r.Out -match 'Total \(estimated\): \$') -and ($r.Out -match 'Est\. cost USD') -and ($r.Out -match 'Share %'))
  $r = Invoke-Ledger @('-Project', 'C:\fixture\legacy', '-ProjectsRoot', $projects, '-Format', 'json')
  $g = $r.Out | ConvertFrom-Json
  Check 'opus 4.1 at 15/MTok plus opus 4.5 at 5/MTok = 20' ([Math]::Abs($g.totalCostUsd - 20.0) -lt 1e-6) "got $($g.totalCostUsd)"
  Check 'override-priced ids give no warning' (@($g.unknownModels).Count -eq 0)
  Check 'an unparseable line is counted and warned about' (($g.unparsedLines -eq 1) -and (@($g.warnings | Where-Object { $_ -match 'could not be parsed' }).Count -eq 1))

  # Model families: priced by a whole-word match, new versions never warn, unknown families warn once.
  $nolocal = Join-Path $Work 'no-such-prices.local.json'
  $r = Invoke-Ledger @('-Project', 'C:\fixture\models', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $nolocal)
  $g = $r.Out | ConvertFrom-Json
  # opus-5-6 5 + opus alias 5 + sonnet 3.5 style 3 + fable 10 + opus-4-1 override 15 + upper-case haiku 1
  Check 'families: opus ids and alias, sonnet 3.5 id, fable, override, case-insensitive haiku priced right' ([Math]::Abs($g.totalCostUsd - 39.0) -lt 1e-6) "got $($g.totalCostUsd)"
  Check 'families: no model warning for known families' ((@($g.unknownModels).Count -eq 0) -and (@($g.warnings | Where-Object { $_ -match 'unknown model family' }).Count -eq 0))
  Check 'override beats family (opus 4.1 at 15, not 5)' (@($g.rows | Where-Object { $_.Model -eq 'claude-opus-4-1-20250805' })[0].Cost -eq 15)
  Check 'fable is priced with the fable family' (@($g.rows | Where-Object { $_.Model -eq 'claude-fable-1' })[0].Cost -eq 10)
  # The shipped table: current list prices, and older versions at their own price.
  $r = Invoke-Ledger @('-Project', 'C:\fixture\models', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $nolocal, '-Prices', (Join-Path $Root 'data\prices.json'))
  $g = $r.Out | ConvertFrom-Json
  $cost = { param($m) @($g.rows | Where-Object { $_.Model -eq $m })[0].Cost }
  Check 'shipped prices: opus 5.6 at 4, fable at 8, opus 4.1 at 15, sonnet 3.5 at 3, no warning' (((& $cost 'claude-opus-5-6') -eq 4) -and ((& $cost 'claude-fable-1') -eq 8) -and ((& $cost 'claude-opus-4-1-20250805') -eq 15) -and ((& $cost 'claude-3-5-sonnet-20241022') -eq 3) -and (@($g.unknownModels).Count -eq 0)) (($g.rows | ForEach-Object { "$($_.Model)=$($_.Cost)" }) -join ' ')
  $r = Invoke-Ledger @('-Project', 'C:\fixture\cloudids', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $nolocal, '-Prices', (Join-Path $Root 'data\prices.json'))
  $g = $r.Out | ConvertFrom-Json
  $cost = { param($m) @($g.rows | Where-Object { $_.Model -eq $m })[0].Cost }
  $near = { param($a, $b) [Math]::Abs([double]$a - [double]$b) -lt 1e-9 }
  Check 'shipped prices: Bedrock and Vertex ids are normalized (haiku 4.5 at 1, opus 4 at 15)' ((& $near (& $cost 'us.anthropic.claude-haiku-4-5-20251001-v1:0') 1) -and (& $near (& $cost 'claude-opus-4@20250514') 15)) (($g.rows | ForEach-Object { "$($_.Model)=$($_.Cost)" }) -join ' ')
  Check 'shipped prices: exact ids keep older versions apart (opus 5 at 5, opus 5.6 at 4, sonnet 5 cache read 0.2, fable 5.1 cache read 0.25)' ((& $near (& $cost 'claude-opus-5') 5) -and (& $near (& $cost 'claude-opus-5-6') 4) -and (& $near (& $cost 'claude-sonnet-5') 0.2) -and (& $near (& $cost 'claude-fable-5-1') 0.25)) (($g.rows | ForEach-Object { "$($_.Model)=$($_.Cost)" }) -join ' ')
  Check 'shipped prices: Haiku 5.5 prompt-length tier per request (200K at 0.5, 50K at 0.1)' (& $near (& $cost 'claude-haiku-5-5') 0.105) "got $(& $cost 'claude-haiku-5-5')"
  Check 'shipped prices: no unknown-model warning' (@($g.unknownModels).Count -eq 0)
  $sum = 0.0; foreach ($x in $g.byAgent) { $sum += $x.Share }
  Check 'shares of the agent table sum to about 100' ([Math]::Abs($sum - 100.0) -lt 0.1) "got $sum"
  $sum = 0.0; foreach ($x in $g.rows) { $sum += $x.Share }
  Check 'shares of the detail table sum to about 100' ([Math]::Abs($sum - 100.0) -lt 0.1) "got $sum"

  $r = Invoke-Ledger @('-Project', 'C:\fixture\zephyr', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $nolocal)
  $g = $r.Out | ConvertFrom-Json
  Check 'unknown family: default price (3+3+5), never fails' (($r.Exit -eq 0) -and ([Math]::Abs($g.totalCostUsd - 11.0) -lt 1e-6)) "got $($g.totalCostUsd)"
  Check 'unknown family: exactly ONE warning naming the models and how to add the family' ((@($g.warnings | Where-Object { $_ -match 'unknown model family' }).Count -eq 1) -and (@($g.unknownModels).Count -eq 2) -and ($g.warnings[0] -match 'zephyr-1') -and ($g.warnings[0] -match 'prices\.local\.json'))
  $local = Join-Path $Work 'prices.local.json'
  [System.IO.File]::WriteAllText($local, '{ "families": { "zephyr": { "match": ["zephyr"], "input": 1.0, "output": 2.0, "cache_write_5m": 1.0, "cache_write_1h": 1.0, "cache_read": 0.1 } } }')
  $r = Invoke-Ledger @('-Project', 'C:\fixture\zephyr', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $local)
  $g = $r.Out | ConvertFrom-Json
  Check 'local family file: no warning and its price is used (1+1+5)' ((@($g.unknownModels).Count -eq 0) -and ([Math]::Abs($g.totalCostUsd - 7.0) -lt 1e-6)) "got $($g.totalCostUsd) $($g.warnings -join '|')"
  $r = Invoke-Ledger @('-Project', 'C:\fixture\models', '-ProjectsRoot', $projects, '-LocalPrices', $local)
  Check 'usage mode table: Share % column, no dollar sign' (($r.Out -match 'Share %') -and ($r.Out -notmatch '\$'))

  # ------------------------------------------------------------------ check-team
  Section 'check-team.ps1'
  $check = Join-Path $Root 'scripts\check-team.ps1'
  $r = Invoke-Check @('-Project', $ok, '-ClaudeHome', (Join-Path $ok 'claude-home'))
  Check 'valid team passes' ($r.Exit -eq 0) $r.Out
  $bad = Join-Path $Fixtures 'team-bad'
  $r = Invoke-Check @('-Project', $bad, '-ClaudeHome', (Join-Path $bad 'claude-home'))
  Check 'cap-violation fixture fails' ($r.Exit -eq 1) $r.Out
  Check '... reports the state.md cap' ($r.Out -match 'state\.md has \d+ lines \(cap 50\)')
  Check '... reports too many active agents' ($r.Out -match '8 active agents')
  Check '... reports the missing agent file' ($r.Out -match "'ghost'")
  Check '... reports the multi-line description' ($r.Out -match "'tester': description")
  $r = Invoke-Check @('-Project', (Join-Path $Work 'empty'))
  Check 'no .claude/team fails' ($r.Exit -eq 1)
  # A hand-edited roster without the "## Active" heading must not pass as "0 active agents".
  $noAct = Join-Path $Work 'noactive'
  Copy-Item -Recurse $ok $noAct
  [System.IO.File]::WriteAllText((Join-Path $noAct '.claude\team\roster.md'), "# roster`n`nlast_retro: never`n`n| Agent | Status | Since | Uses |`n|---|---|---|---|`n| lead | kept | - | - |`n| coder | trial | 2026-01-01 | 0 |`n| scout | trial | 01-02 | 0 |`n`n## Retired`n- old-agent`n")
  $r = Invoke-Check @('-Project', $noAct, '-ClaudeHome', (Join-Path $noAct 'claude-home'))
  Check 'a roster without ## Active fails and still reads its table' (($r.Exit -eq 1) -and ($r.Out -match "no '## Active' heading") -and ($r.Out -match '3 agents') -and ($r.Out -match "2 agents are 'trial'") -and ($r.Out -match "'scout' has no valid Since")) $r.Out
  # routing `current` is always available; transcript retention is reported as INFO.
  $cur = Join-Path $Work 'currentmodel'
  Copy-Item -Recurse $ok $cur
  New-Item -ItemType Directory -Force -Path (Join-Path $cur 'claude-home\team') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $cur 'claude-home\team\USER.md'), "- Available models: sonnet`n")
  [System.IO.File]::WriteAllText((Join-Path $cur '.claude\team\routing.md'), "# r`n`n| Job | Model | Effort | Fallback |`n|---|---|---|---|`n| quick fix | current | low | - |`n| design | opus | high | - |`n")
  $r = Invoke-Check @('-Project', $cur, '-ClaudeHome', (Join-Path $cur 'claude-home'))
  Check 'check-team: a routing row with model current never warns, other unavailable models still do' (($r.Out -notmatch "row 'quick fix'") -and ($r.Out -match "row 'design'")) $r.Out
  Check 'check-team: short transcript retention is reported as INFO' ($r.Out -match 'INFO: transcripts are kept 30 \(the default\) days') $r.Out
  [System.IO.File]::WriteAllText((Join-Path $cur 'claude-home\settings.json'), '{ "cleanupPeriodDays": 180 }')
  $r = Invoke-Check @('-Project', $cur, '-ClaudeHome', (Join-Path $cur 'claude-home'))
  Check 'check-team: 90+ days of retention gives no INFO' ($r.Out -notmatch 'transcripts are kept') $r.Out
  # The shipped lead.md has no tools list: as the main session it keeps every tool, MCP servers included
  # (a list would drop them). A lead file that does have a list must include Skill.
  $leadTools = (Get-Content (Join-Path $Root 'agents\lead.md') | Where-Object { $_ -match '^tools:' } | Select-Object -First 1)
  Check 'shipped lead.md has no tools list (keeps every tool, MCP included)' (-not $leadTools)
  $noSkill = Join-Path $Work 'noskill'
  Copy-Item -Recurse $ok $noSkill
  [System.IO.File]::WriteAllText((Join-Path $noSkill 'claude-home\agents\lead.md'), "---`nname: lead`ndescription: Fixture agent lead.`ntools: Read`n---`nBody.`n")
  $r = Invoke-Check @('-Project', $noSkill, '-ClaudeHome', (Join-Path $noSkill 'claude-home'))
  Check 'a lead without Skill in tools fails' (($r.Exit -eq 1) -and ($r.Out -match 'lacks Skill'))
  # Model names are free-form: an unavailable model with no fallback only warns, never fails.
  $mdl = Join-Path $Work 'models'
  Copy-Item -Recurse $ok $mdl
  New-Item -ItemType Directory -Force (Join-Path $mdl 'claude-home\team') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $mdl 'claude-home\team\USER.md'), "- Available models: opus, sonnet`n- Never use:`n")
  [System.IO.File]::WriteAllText((Join-Path $mdl '.claude\team\routing.md'), "| Job | Model | Effort | Fallback |`n|---|---|---|---|`n| easy | sonnet | low | - |`n| hard | fable | high | opus |`n| odd | zephyr-x | high | - |`n")
  $r = Invoke-Check @('-Project', $mdl, '-ClaudeHome', (Join-Path $mdl 'claude-home'))
  Check 'unknown model without fallback only warns' (($r.Exit -eq 0) -and ($r.Out -match "WARN: routing.md row 'odd'") -and ($r.Out -notmatch "row 'hard'") -and ($r.Out -notmatch "row 'easy'")) $r.Out
  # Shared notes: caps, broken notes and unknown names warn; exit stays 0.
  $shc = Join-Path $Work 'sharedcheck'
  Copy-Item -Recurse $ok $shc
  $shcDir = Join-Path $shc '.claude\team\shared'
  New-Item -ItemType Directory -Force -Path $shcDir | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'README.md'), "# no front matter here, and that is fine`n")
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'good.md'), "---`nfor: [coder, lead, general-purpose]`ndescription: fine`n---`nok`n")
  $r = Invoke-Check @('-Project', $shc, '-ClaudeHome', (Join-Path $shc 'claude-home'))
  Check 'check-team: valid shared notes and README.md give no warning' (($r.Exit -eq 0) -and ($r.Out -notmatch 'shared note')) $r.Out
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'typo.md'), "---`nfor: [revewer]`ndescription: typo`n---`nx`n")
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'nofor.md'), "---`ndescription: nobody`n---`nx`n")
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'nofm.md'), "just text`n")
  $allBody = (1..61 | ForEach-Object { "all $_" }) -join "`n"
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'wide.md'), "---`nfor: [all]`ndescription: too wide`n---`n$allBody`n")
  $cBody = (1..100 | ForEach-Object { "c $_" }) -join "`n"
  [System.IO.File]::WriteAllText((Join-Path $shcDir 'coderbig.md'), "---`nfor: [coder]`ndescription: long`n---`n$cBody`n")
  $r = Invoke-Check @('-Project', $shc, '-ClaudeHome', (Join-Path $shc 'claude-home'))
  Check 'check-team: a shared note for an unknown agent warns' (($r.Exit -eq 0) -and ($r.Out -match "WARN: shared note \.claude/team/shared/typo\.md is for 'revewer'")) $r.Out
  Check 'check-team: shared notes without for: or front matter warn' (($r.Out -match 'nofor\.md: no for: list') -and ($r.Out -match 'nofm\.md: no front matter') -and ($r.Out -notmatch 'README')) $r.Out
  Check 'check-team: the all notes over 60 lines warn' ($r.Out -match "shared notes for 'all' have 61 lines in total \(cap 60\)") $r.Out
  Check 'check-team: one agent over 150 lines warns, others do not' (($r.Out -match "shared notes for 'coder' have 162 lines \(cap 150\)") -and ($r.Out -notmatch "shared notes for 'scout'")) $r.Out
  # A roster agent without a file that is in the agent-crew catalog: the failure says where to get it.
  $cat = Join-Path $Work 'cataloghint'
  Copy-Item -Recurse $ok $cat
  Remove-Item -LiteralPath (Join-Path $cat 'claude-home\agents\reviewer.md') -Force
  $r = Invoke-Check @('-Project', $cat, '-ClaudeHome', (Join-Path $cat 'claude-home'))
  Check 'check-team: a roster agent missing its file but in the catalog gets a hint' (($r.Exit -eq 1) -and ($r.Out -match "'reviewer' as active but no agent file") -and ($r.Out -match 'agent-crew catalog: copy catalog/reviewer\.md')) $r.Out


  # Review fixes: malformed local price files never crash; tools list formats; old USER.md layout.
  $bad1 = Join-Path $Work 'bad1.json'
  [System.IO.File]::WriteAllText($bad1, '{ this is not json')
  $r = Invoke-Ledger @('-Project', 'C:\fixture\zephyr', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $bad1)
  $g = $r.Out | ConvertFrom-Json
  Check 'malformed local price file: no crash, one warning, base prices kept' (($r.Exit -eq 0) -and (@($g.warnings | Where-Object { $_ -match 'not valid JSON' }).Count -eq 1) -and ([Math]::Abs($g.totalCostUsd - 11.0) -lt 1e-6)) $r.Err
  $bad2 = Join-Path $Work 'bad2.json'
  [System.IO.File]::WriteAllText($bad2, '{ "families": { "zephyr": { "match": ["zephyr"], "input": 1.0 }, "noMatch": { "match": [], "input": 1, "output": 1, "cache_write_5m": 1, "cache_write_1h": 1, "cache_read": 1 }, "str": { "match": ["x"], "input": "1", "output": 1, "cache_write_5m": 1, "cache_write_1h": 1, "cache_read": 1 } } }')
  $r = Invoke-Ledger @('-Project', 'C:\fixture\zephyr', '-ProjectsRoot', $projects, '-Format', 'json', '-LocalPrices', $bad2)
  $g = $r.Out | ConvertFrom-Json
  Check 'invalid local entries are skipped with a warning each, never priced at 0' (($r.Exit -eq 0) -and (@($g.warnings | Where-Object { $_ -match 'skipped' }).Count -eq 3) -and (@($g.unknownModels).Count -eq 2) -and ([Math]::Abs($g.totalCostUsd - 11.0) -lt 1e-6)) ($g.warnings -join '|')

  $tl = Join-Path $Work 'toolsfmt'
  New-Item -ItemType Directory -Force (Join-Path $tl 'claude-home\agents') | Out-Null
  Copy-Item -Recurse (Join-Path $ok '.claude') (Join-Path $tl '.claude')
  $okFormats = @{
    'flow' = "tools: [Read, `"Skill`"]"
    'quoted' = "tools: 'Read', 'Skill'"
    'block' = "tools:`n  - Read`n  - Skill"
  }
  foreach ($k in $okFormats.Keys) {
    [System.IO.File]::WriteAllText((Join-Path $tl 'claude-home\agents\lead.md'), "---`nname: lead`ndescription: Fixture agent lead.`n$($okFormats[$k])`n---`nBody.`n")
    Copy-Item (Join-Path $ok 'claude-home\agents\*') (Join-Path $tl 'claude-home\agents') -Exclude lead.md -Force
    $r = Invoke-Check @('-Project', $tl, '-ClaudeHome', (Join-Path $tl 'claude-home'))
    Check "lead tools in $k format with Skill passes" ($r.Exit -eq 0) $r.Out
  }
  [System.IO.File]::WriteAllText((Join-Path $tl 'claude-home\agents\lead.md'), "---`nname: lead`ndescription: Fixture agent lead.`ntools:`n  - Read`n  - Edit`n---`nBody.`n")
  $r = Invoke-Check @('-Project', $tl, '-ClaudeHome', (Join-Path $tl 'claude-home'))
  Check 'lead block-list tools without Skill fails and names the agent file' (($r.Exit -eq 1) -and ($r.Out -match 'lead\.md\): tools list lacks Skill'))

  $old = Join-Path $Work 'olduser'
  Copy-Item -Recurse $ok $old
  New-Item -ItemType Directory -Force (Join-Path $old 'claude-home\team') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $old '.claude\team\routing.md'), "| Job | Model | Effort | Fallback |`n|---|---|---|---|`n| a | sonnet | low | - |`n| b | haiku | low | - |`n| c | fable | low | - |`n")
  [System.IO.File]::WriteAllText((Join-Path $old 'claude-home\team\USER.md'), "- Models available to me: opus, sonnet`n  - haiku`n  - Never use: <none>`n- Other: x`n")
  $r = Invoke-Check @('-Project', $old, '-ClaudeHome', (Join-Path $old 'claude-home'))
  Check 'old USER.md layout is understood (haiku listed one per line; fable flagged)' (($r.Exit -eq 0) -and ($r.Out -match "row 'c'") -and ($r.Out -notmatch "row 'a'") -and ($r.Out -notmatch "row 'b'")) $r.Out
  [System.IO.File]::WriteAllText((Join-Path $old 'claude-home\team\USER.md'), "- Chat language: English`n")
  $r = Invoke-Check @('-Project', $old, '-ClaudeHome', (Join-Path $old 'claude-home'))
  Check 'USER.md without an available-models list warns instead of skipping silently' (($r.Exit -eq 0) -and ($r.Out -match "WARN: no 'Available models' list"))

  # Env overrides: warn only, from the environment or the env block of a settings file.
  Check 'check-team: no override variables, no override warning' ($r.Out -notmatch 'CLAUDE_CODE_')
  $r0 = Invoke-Check @('-Project', $ok, '-ClaudeHome', (Join-Path $ok 'claude-home'))
  Check 'check-team: clean environment warns about nothing' (($r0.Exit -eq 0) -and ($r0.Out -notmatch 'CLAUDE_CODE_')) $r0.Out
  $env:CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS = '1'; $env:CLAUDE_CODE_EFFORT_LEVEL = 'low'; $env:CLAUDE_CODE_SUBAGENT_MODEL = 'haiku'; $env:CLAUDE_CODE_SUBAGENT_MODEL_FORCE = '1'
  $r1 = Invoke-Check @('-Project', $ok, '-ClaudeHome', (Join-Path $ok 'claude-home'))
  Check 'check-team: the four variables in the environment each warn, exit stays 0' (($r1.Exit -eq 0) -and ($r1.Out -match 'WARN: CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS is set') -and ($r1.Out -match 'WARN: CLAUDE_CODE_EFFORT_LEVEL is set') -and ($r1.Out -match 'WARN: CLAUDE_CODE_SUBAGENT_MODEL is set') -and ($r1.Out -match 'WARN: CLAUDE_CODE_SUBAGENT_MODEL_FORCE is set')) $r1.Out
  $env:CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS = '0'; $env:CLAUDE_CODE_SUBAGENT_MODEL_FORCE = '0'; $env:CLAUDE_CODE_EFFORT_LEVEL = ''; $env:CLAUDE_CODE_SUBAGENT_MODEL = ''
  $r1 = Invoke-Check @('-Project', $ok, '-ClaudeHome', (Join-Path $ok 'claude-home'))
  Check 'check-team: teams=0, force=0 and empty values do not warn' ($r1.Out -notmatch 'CLAUDE_CODE_') $r1.Out
  foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $null) }
  $envHome = Join-Path $Work 'envhome'
  $envProj = Join-Path $Work 'envproj'
  Copy-Item -Recurse -LiteralPath $ok -Destination $envProj
  New-Item -ItemType Directory -Force -Path (Join-Path $envHome 'team') | Out-Null
  Copy-Item (Join-Path $ok 'claude-home\agents') (Join-Path $envHome 'agents') -Recurse
  [System.IO.File]::WriteAllText((Join-Path $envHome 'settings.json'), '{ "env": { "CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS": "1" } }')
  [System.IO.File]::WriteAllText((Join-Path $envProj '.claude\settings.local.json'), '{ "env": { "CLAUDE_CODE_EFFORT_LEVEL": "max", "CLAUDE_CODE_SUBAGENT_MODEL_FORCE": "0" } }')
  $r1 = Invoke-Check @('-Project', $envProj, '-ClaudeHome', $envHome)
  Check 'check-team: the env block of user and project settings is read' (($r1.Exit -eq 0) -and ($r1.Out -match 'WARN: CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS is set \(in .*settings\.json') -and ($r1.Out -match 'WARN: CLAUDE_CODE_EFFORT_LEVEL is set \(in .*settings\.local\.json') -and ($r1.Out -notmatch 'SUBAGENT_MODEL')) $r1.Out
  [System.IO.File]::WriteAllText((Join-Path $envHome 'settings.json'), '{ not json')
  $r1 = Invoke-Check @('-Project', $envProj, '-ClaudeHome', $envHome)
  Check 'check-team: an unreadable settings file is ignored without failing' (($r1.Exit -eq 0) -and ($r1.Out -notmatch 'AGENT_TEAMS')) $r1.Out

  # Lead compact window (check-team): session.json vs settings, overrides, idle compaction.
  $cw = Join-Path $Work 'cwproj'
  $cwHome = Join-Path $Work 'cwhome'
  Copy-Item -Recurse -LiteralPath $ok -Destination $cw
  New-Item -ItemType Directory -Force -Path (Join-Path $cwHome 'team') | Out-Null
  Copy-Item (Join-Path $ok 'claude-home\agents') (Join-Path $cwHome 'agents') -Recurse
  $sj = Join-Path $cw '.claude\team\session.json'
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: no session.json: INFO says the lead should create it, no warning' (($r1.Exit -eq 0) -and ($r1.Out -match 'INFO: no session\.json: the lead should create it') -and ($r1.Out -notmatch 'WARN')) $r1.Out
  [System.IO.File]::WriteAllText($sj, '{ "lead_compact_window": 200000, "reason": "t" }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: session.json not yet applied is reported as INFO' (($r1.Exit -eq 0) -and ($r1.Out -match 'INFO: lead compact window: session\.json says 200000') -and ($r1.Out -notmatch 'WARN')) $r1.Out
  [System.IO.File]::WriteAllText((Join-Path $cw '.claude\settings.local.json'), '{ "autoCompactWindow": 200000 }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: equal local setting: INFO names the winning file, no warning' (($r1.Exit -eq 0) -and ($r1.Out -match 'INFO: lead compact window: 200000 in effect from .*settings\.local\.json') -and ($r1.Out -notmatch 'WARN')) $r1.Out
  [System.IO.File]::WriteAllText((Join-Path $cw '.claude\settings.local.json'), '{ "autoCompactWindow": 350000 }')
  [System.IO.File]::WriteAllText((Join-Path $cw '.claude\settings.json'), '{ "autoCompactWindow": 250000 }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: differing local setting and project setting are named, local wins' (($r1.Exit -eq 0) -and ($r1.Out -match 'session\.json says 200000 but autoCompactWindow in .*settings\.local\.json is 350000') -and ($r1.Out -match 'the local file wins') -and ($r1.Out -match 'INFO: lead compact window: 350000 in effect from .*settings\.local\.json')) $r1.Out
  Remove-Item (Join-Path $cw '.claude\settings.local.json')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: project settings.json value differing from session.json warns' (($r1.Exit -eq 0) -and ($r1.Out -match 'autoCompactWindow in .*settings\.json is 250000') -and ($r1.Out -match 'INFO: lead compact window: 250000 in effect from .*settings\.json')) $r1.Out
  [System.IO.File]::WriteAllText((Join-Path $cwHome 'settings.json'), '{ "modelSettings": { "opus": { "autoCompactWindow": 300000 } }, "idleCompaction": false }')
  $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW = '150000'
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Remove-Item Env:\CLAUDE_CODE_AUTO_COMPACT_WINDOW
  Check 'check-team: env var, modelSettings and idleCompaction=false each warn and win' (($r1.Exit -eq 0) -and ($r1.Out -match "higher-priority setting wins") -and ($r1.Out -match 'CLAUDE_CODE_AUTO_COMPACT_WINDOW \(150000\)') -and ($r1.Out -match 'modelSettings\.opus\.autoCompactWindow \(300000\)') -and ($r1.Out -match 'idleCompaction is false')) $r1.Out
  Remove-Item Env:\AGENT_CREW_MANAGED_SETTINGS -ErrorAction SilentlyContinue
  $mg = Join-Path $Work 'managed-settings.json'
  [System.IO.File]::WriteAllText($mg, '{ "autoCompactWindow": 123000 }')
  $env:AGENT_CREW_MANAGED_SETTINGS = $mg
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', (Join-Path $Work 'no-such-home'))
  Remove-Item Env:\AGENT_CREW_MANAGED_SETTINGS
  Check 'check-team: managed settings are named as the winner' (($r1.Out -match 'higher-priority setting wins') -and ($r1.Out -match 'managed settings .*managed-settings\.json')) $r1.Out
  [System.IO.File]::WriteAllText((Join-Path $cwHome 'settings.json'), '{ "autoCompactWindow": 111000 }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: a user top-level key is not an override and does not beat the project value' (($r1.Out -notmatch 'higher-priority') -and ($r1.Out -match 'INFO: lead compact window: 250000 in effect from .*settings\.json')) $r1.Out
  [System.IO.File]::WriteAllText($sj, '{ "lead_compact_window": "big" }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', $cwHome)
  Check 'check-team: an invalid session.json warns' (($r1.Exit -eq 0) -and ($r1.Out -match 'WARN: session\.json is unusable')) $r1.Out
  [System.IO.File]::WriteAllText($sj, '{ "lead_compact_window": 1000000 }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', (Join-Path $Work 'no-such-home'))
  Check 'check-team: a 1M lead window is accepted (no upper bound)' (($r1.Out -notmatch 'below the minimum') -and ($r1.Out -match '1000000')) $r1.Out
  [System.IO.File]::WriteAllText($sj, '{ "lead_compact_window": 50000 }')
  $r1 = Invoke-Check @('-Project', $cw, '-ClaudeHome', (Join-Path $Work 'no-such-home'))
  Check 'check-team: a lead window below the minimum is reported' (($r1.Out -match 'below the minimum 100000; the hook uses 100000')) $r1.Out

  # ram-guard.json is validated when present: a bad project file fails, a bad user file only warns.
  $rg = Join-Path $Work 'ramcfg'
  Copy-Item -Recurse $ok $rg
  New-Item -ItemType Directory -Force (Join-Path $rg 'claude-home\team') | Out-Null
  $rgArgs = @('-Project', $rg, '-ClaudeHome', (Join-Path $rg 'claude-home'))
  $r = Invoke-Check $rgArgs
  Check 'check-team: no ram-guard.json anywhere is fine' (($r.Exit -eq 0) -and ($r.Out -notmatch 'ram-guard'))
  [System.IO.File]::WriteAllText((Join-Path $rg '.claude\team\ram-guard.json'), '{ "kinds": { "my-engine": { "patterns": ["my-engine"], "min_free_mb": 4000 } } }')
  $r = Invoke-Check $rgArgs
  Check 'check-team: a valid project ram-guard.json passes' (($r.Exit -eq 0) -and ($r.Out -notmatch 'ram-guard')) $r.Out
  [System.IO.File]::WriteAllText((Join-Path $rg '.claude\team\ram-guard.json'), '{ not json')
  $r = Invoke-Check $rgArgs
  Check 'check-team: a malformed project ram-guard.json fails' (($r.Exit -eq 1) -and ($r.Out -match 'FAIL: ram-guard: project config is not valid JSON')) $r.Out
  [System.IO.File]::WriteAllText((Join-Path $rg '.claude\team\ram-guard.json'), '{ "kinds": { "x": { "patterns": ["a"], "min_free_mb": "lots" } } }')
  $r = Invoke-Check $rgArgs
  Check 'check-team: a bad min_free_mb in the project file fails and the incomplete kind is named' (($r.Exit -eq 1) -and ($r.Out -match "min_free_mb' must be a number") -and ($r.Out -match "WARN: ram-guard: kind 'x' is skipped by the hook: it needs min_free_mb")) $r.Out
  Remove-Item (Join-Path $rg '.claude\team\ram-guard.json')
  [System.IO.File]::WriteAllText((Join-Path $rg 'claude-home\team\ram-guard.json'), '{ "kinds": { "agent-spawn": { "min_free_mb": -5 } }, "enabled": "yes" }')
  $r = Invoke-Check $rgArgs
  Check 'check-team: a bad user ram-guard.json only warns' (($r.Exit -eq 0) -and ($r.Out -match "WARN: ram-guard: kind 'agent-spawn': 'min_free_mb'") -and ($r.Out -match "WARN: ram-guard: 'enabled'")) $r.Out

  # Autonomous team: roster trial status, Since date, trial agent file, team_autonomy (warnings only, INFO when auto).
  $au = Join-Path $Work 'autonomy'
  Copy-Item -Recurse -LiteralPath $ok -Destination $au
  New-Item -ItemType Directory -Force -Path (Join-Path $au 'claude-home\team') | Out-Null
  $auArgs = @('-Project', $au, '-ClaudeHome', (Join-Path $au 'claude-home'))
  $auUser = Join-Path $au 'claude-home\team\USER.md'
  $auProj = Join-Path $au '.claude\team\PROJECT.md'
  $auRoster = Join-Path $au '.claude\team\roster.md'
  $auScout = Join-Path $au 'claude-home\agents\scout.md'
  $auRosterOrig = [System.IO.File]::ReadAllText($auRoster)
  $auProjOrig = [System.IO.File]::ReadAllText($auProj)
  $auScoutOrig = [System.IO.File]::ReadAllText($auScout)
  $today = (Get-Date).ToString('yyyy-MM-dd')
  $old20 = (Get-Date).AddDays(-20).ToString('yyyy-MM-dd')
  function Set-Trial([string[]]$Names, [string]$Since) {
    $t = $auRosterOrig
    foreach ($n in $Names) { $t = $t -replace ('(?m)^\| ' + $n + ' \| ([^|]*)\| core \| kept \| (\S+) \| - \|'), ('| ' + $n + ' | $1| auto: fixture | trial | $2 | ' + $Since + ' |') }
    [System.IO.File]::WriteAllText($auRoster, $t)
  }
  $r = Invoke-Check $auArgs
  Check 'check-team: no team_autonomy anywhere: no autonomy output, no trial warning' (($r.Exit -eq 0) -and ($r.Out -notmatch 'team_autonomy|trial')) $r.Out
  Set-Trial @('scout') $today
  $r = Invoke-Check $auArgs
  Check 'check-team: one fresh trial agent with a Since date is fine' (($r.Exit -eq 0) -and ($r.Out -notmatch 'trial')) $r.Out
  Set-Trial @('scout', 'reviewer') $today
  $r = Invoke-Check $auArgs
  Check 'check-team: two trial agents warn, exit stays 0' (($r.Exit -eq 0) -and ($r.Out -match "WARN: 2 agents are 'trial' in roster\.md \(reviewer, scout\)")) $r.Out
  Set-Trial @('scout') $old20
  $r = Invoke-Check $auArgs
  Check 'check-team: a trial older than 14 days warns' (($r.Exit -eq 0) -and ($r.Out -match "WARN: trial agent 'scout' was hired on $old20, more than 14 days ago")) $r.Out
  Set-Trial @('scout') '-'
  $r = Invoke-Check $auArgs
  Check 'check-team: a trial without a valid Since date warns' (($r.Exit -eq 0) -and ($r.Out -match "WARN: trial agent 'scout' has no valid Since date")) $r.Out
  Set-Trial @('scout') $today
  [System.IO.File]::WriteAllText($auScout, ($auScoutOrig -replace 'model: sonnet', "model: opus`neffort: high"))
  $r = Invoke-Check $auArgs
  Check 'check-team: a trial agent file with model opus and effort high warns twice' (($r.Exit -eq 0) -and ($r.Out -match "WARN: trial agent 'scout' .*sets model 'opus'") -and ($r.Out -match "WARN: trial agent 'scout' .*sets effort 'high'")) $r.Out
  $trialRoster = [System.IO.File]::ReadAllText($auRoster)
  [System.IO.File]::WriteAllText($auRoster, ($trialRoster -replace '(?m)^(\| scout \|[^|]*\|)[^|]*\|', '$1 user-approved (asked for opus) |'))
  $r = Invoke-Check $auArgs
  Check 'check-team: a user-approved trial agent may set opus / high' (($r.Exit -eq 0) -and ($r.Out -notmatch 'sets model|sets effort')) $r.Out
  [System.IO.File]::WriteAllText($auRoster, $trialRoster)
  [System.IO.File]::WriteAllText($auScout, ($auScoutOrig -replace 'model: sonnet', "model: sonnet`neffort: medium"))
  $r = Invoke-Check $auArgs
  Check 'check-team: a trial agent file with sonnet / medium does not warn' (($r.Exit -eq 0) -and ($r.Out -notmatch 'sets model|sets effort')) $r.Out
  [System.IO.File]::WriteAllText($auRoster, $auRosterOrig)
  [System.IO.File]::WriteAllText($auScout, ($auScoutOrig -replace 'model: sonnet', "model: opus`neffort: xhigh"))
  $r = Invoke-Check $auArgs
  Check 'check-team: a kept agent file is not checked for model and effort' (($r.Exit -eq 0) -and ($r.Out -notmatch 'sets model|sets effort')) $r.Out
  [System.IO.File]::WriteAllText($auScout, $auScoutOrig)
  [System.IO.File]::WriteAllText($auRoster, ($auRosterOrig -replace '\| scout \| cheap fact search \| core \| kept', '| scout | cheap fact search | core | probation'))
  $r = Invoke-Check $auArgs
  Check 'check-team: an unknown roster status warns, exit stays 0' (($r.Exit -eq 0) -and ($r.Out -match "WARN: roster\.md Status must be 'trial' or 'kept': scout \(probation\)")) $r.Out
  [System.IO.File]::WriteAllText($auRoster, $auRosterOrig)
  [System.IO.File]::WriteAllText($auUser, "---`nteam_autonomy: auto`n---`n- Available models: opus, sonnet, haiku`n")
  $r = Invoke-Check $auArgs
  Check 'check-team: team_autonomy auto in USER.md is accepted and reported as INFO' (($r.Exit -eq 0) -and ($r.Out -match 'INFO: team_autonomy: auto \(from USER\.md\)') -and ($r.Out -notmatch 'WARN')) $r.Out
  [System.IO.File]::WriteAllText($auProj, ($auProjOrig -replace '(?m)^report_only_agents:.*$', "`$0`nteam_autonomy: ask"))
  $r = Invoke-Check $auArgs
  Check 'check-team: PROJECT.md team_autonomy ask restricts USER.md auto (no INFO, no warning)' (($r.Exit -eq 0) -and ($r.Out -notmatch 'team_autonomy') -and ($r.Out -notmatch 'WARN')) $r.Out
  [System.IO.File]::WriteAllText($auUser, "---`nteam_autonomy: ask`n---`n- Available models: opus, sonnet, haiku`n")
  [System.IO.File]::WriteAllText($auProj, ($auProjOrig -replace '(?m)^report_only_agents:.*$', "`$0`nteam_autonomy: auto"))
  $r = Invoke-Check $auArgs
  Check 'check-team: PROJECT.md auto cannot enable it: warns, no INFO' (($r.Exit -eq 0) -and ($r.Out -match "WARN: PROJECT\.md team_autonomy 'auto' is ignored") -and ($r.Out -notmatch 'INFO: team_autonomy')) $r.Out
  [System.IO.File]::Delete($auUser)
  $r = Invoke-Check $auArgs
  Check 'check-team: PROJECT.md auto without any USER.md is ignored too' (($r.Exit -eq 0) -and ($r.Out -match "is ignored") -and ($r.Out -notmatch 'INFO: team_autonomy')) $r.Out
  [System.IO.File]::WriteAllText($auUser, "---`nteam_autonomy: auto`n---`n- Available models: opus, sonnet, haiku`n")
  [System.IO.File]::WriteAllText($auProj, ($auProjOrig -replace '(?m)^report_only_agents:.*$', "`$0`nteam_autonomy:"))
  $r = Invoke-Check $auArgs
  Check 'check-team: an empty PROJECT.md team_autonomy counts as ask: warns, no INFO' (($r.Exit -eq 0) -and ($r.Out -match "WARN: PROJECT\.md team_autonomy '' is not") -and ($r.Out -notmatch 'INFO: team_autonomy')) $r.Out
  [System.IO.File]::WriteAllText($auProj, ($auProjOrig -replace '(?m)^report_only_agents:.*$', "`$0`nteam_autonomy: sometimes"))
  $r = Invoke-Check $auArgs
  Check 'check-team: an unknown PROJECT.md value warns and counts as ask' (($r.Exit -eq 0) -and ($r.Out -match "WARN: PROJECT\.md team_autonomy 'sometimes' is not 'ask' or 'auto'") -and ($r.Out -notmatch 'INFO: team_autonomy')) $r.Out
  [System.IO.File]::WriteAllText($auProj, $auProjOrig)
  [System.IO.File]::WriteAllText($auUser, "---`nteam_autonomy: sometimes`n---`n- Available models: opus, sonnet, haiku`n")
  $r = Invoke-Check $auArgs
  Check 'check-team: an unknown USER.md value warns and counts as ask' (($r.Exit -eq 0) -and ($r.Out -match "WARN: USER\.md team_autonomy 'sometimes'") -and ($r.Out -notmatch 'INFO: team_autonomy')) $r.Out
  # The shipped templates: USER.md carries the key; PROJECT.md only documents the restricting value; roster has Since.
  $lr = Get-Content -Raw (Join-Path $Root 'templates\lead-rules.md')
  Check 'templates: lead-rules.md is a shared note for the lead' (($lr -match '(?m)^for: \[lead\]') -and ($lr -match '(?m)^description: '))
  Check 'templates: upkeep-checks.md exists' (Test-Path (Join-Path $Root 'templates\upkeep-checks.md'))
  Check 'templates: USER.md has team_autonomy ask, PROJECT.md documents only the restriction, roster has Since' (((Get-Content -Raw (Join-Path $Root 'templates\USER.md')) -match '(?m)^team_autonomy: ask$') -and ((Get-Content -Raw (Join-Path $Root 'templates\PROJECT.md')) -match '(?m)^# team_autonomy: ask$') -and ((Get-Content -Raw (Join-Path $Root 'templates\roster.md')) -match '\| Status \| Uses \| Since \|'))

  }
  if (Test-Part 2) {
  # ------------------------------------------------------------------ hooks
  Section 'hooks'
  # The path guard is optional (off by default): the guard tests below run with it switched on.
  $env:AGENT_CREW_STRICT_MODE = $null
  $jsonOff = '{"cwd":"' + $pj + '","hook_event_name":"PreToolUse","tool_name":"Write","agent_type":"lead","tool_input":{"file_path":"' + $pj + '/src/a.txt"}}'
  $r = Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() $jsonOff
  Check 'guard: off by default, the lead may edit project files' ($r.Exit -eq 0) $r.Err
  $pmd = Join-Path $proj '.claude\team\PROJECT.md'
  $pmdOrig = [System.IO.File]::ReadAllText($pmd)
  [System.IO.File]::WriteAllText($pmd, ("---`nstrict_mode: true`n" + $pmdOrig.Substring($pmdOrig.IndexOf("`n") + 1)))
  $r = Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() $jsonOff
  Check 'guard: strict_mode: true in PROJECT.md switches it on' ($r.Exit -eq 2) ([System.IO.File]::ReadAllText($pmd).Substring(0, 120))
  [System.IO.File]::WriteAllText($pmd, $pmdOrig)
  $env:AGENT_CREW_STRICT_MODE = '1'

  $r = Guard 'lead' "$pj/src/a.txt"
  Check 'guard: lead blocked outside .claude/team (exit 2 + reason)' (($r.Exit -eq 2) -and ($r.Err -match 'lead'))
  Check 'guard: lead may write .claude/team/state.md' ((Guard 'lead' "$pj/.claude/team/state.md").Exit -eq 0)
  Check 'guard: lead blocked on alternate data streams' (((Guard 'lead' "$pj/.claude/team/PROJECT.md::`$DATA").Exit -eq 2) -and ((Guard 'lead' "$pj/.claude/team/state.md:stream").Exit -eq 2))
  Check 'guard: lead may write a lead_writable glob' ((Guard 'lead' "$pj/docs/ROADMAP.md").Exit -eq 0)
  Check 'guard: lead can never write settings, even if lead_writable lists it' (((Guard 'lead' "$pj/.claude/settings.local.json").Exit -eq 2) -and ((Guard 'lead' "$pj/.claude/settings.json").Exit -eq 2))
  Check 'guard: lead can never write PROJECT.md' (((Guard 'lead' "$pj/.claude/team/PROJECT.md").Exit -eq 2) -and ((Guard 'lead' "$pj/.claude/team/project.md").Exit -eq 2))
  Check 'guard: lead can never write hook scripts' (((Guard 'lead' "$pj/.claude/hooks/x.ps1").Exit -eq 2) -and ((Guard 'lead' "$pj/tools/agent-crew/hooks/x.ps1").Exit -eq 2))

  # A wide lead_writable glob widens the lead, but never to the protected files.
  $wide = Join-Path $Work 'wide'
  Copy-Item -Recurse -LiteralPath $ok -Destination $wide
  $widePj = ConvertTo-Slash $wide
  Set-Content -LiteralPath (Join-Path $wide '.claude/team/PROJECT.md') -Value "---`nlead_writable:`n  - '**'`n---`n"
  Check 'guard: a wide lead_writable allows ordinary files' ((Guard 'lead' "$widePj/src/a.txt" $wide).Exit -eq 0)
  Check 'guard: ... but not PROJECT.md, settings or hooks' (((Guard 'lead' "$widePj/.claude/team/PROJECT.md" $wide).Exit -eq 2) -and ((Guard 'lead' "$widePj/.claude/settings.local.json" $wide).Exit -eq 2) -and ((Guard 'lead' "$widePj/.claude/hooks/a.ps1" $wide).Exit -eq 2))

  # USER.md lead_writable: personal files outside the project, hermetic fake home (never the real ~/.claude).
  # Outside $Work: that lives inside this git repository, where the lead is never allowed.
  $guardTmp = Join-Path ([System.IO.Path]::GetTempPath()) ('crew-guard-' + [guid]::NewGuid().ToString('N'))
  $fakeHome = Join-Path $guardTmp 'fakehome'
  New-Item -ItemType Directory -Force -Path (Join-Path $fakeHome '.claude\team'), (Join-Path $fakeHome '.claude\notes'), (Join-Path $fakeHome '.claude\agents'), (Join-Path $guardTmp 'gitrepo\.git'), (Join-Path $guardTmp 'plain') | Out-Null
  $gitLn = (ConvertTo-Slash (Join-Path $guardTmp 'gitrepo'))
  $plainLn = (ConvertTo-Slash (Join-Path $guardTmp 'plain'))
  Set-Content -LiteralPath (Join-Path $fakeHome '.claude\team\USER.md') -Value "---`nlead_writable:`n  - '~/.claude/notes/**'`n  - '~/.claude/agents/**'`n  - '~/.claude/settings*.json'`n  - '$gitLn/**'`n  - '$plainLn/**'`n---`n"
  $saved = @{ H = $env:HOME; U = $env:USERPROFILE; C = $env:CLAUDE_CONFIG_DIR }
  $env:HOME = $fakeHome; $env:USERPROFILE = $fakeHome; $env:CLAUDE_CONFIG_DIR = $null
  $fh = ConvertTo-Slash $fakeHome
  try {
    Check 'guard: lead may write a ~-relative USER.md lead_writable file' ((Guard 'lead' "$fh/.claude/notes/me.md").Exit -eq 0)
    Check 'guard: ... also with other case and backslashes' ((Guard 'lead' ($fakeHome.ToUpper() + '\.CLAUDE\Notes\x.md')).Exit -eq 0)
    Check 'guard: ... an absolute listed folder works' ((Guard 'lead' "$plainLn/a.txt").Exit -eq 0)
    Check 'guard: ... unlisted files outside stay blocked' ((Guard 'lead' "$fh/.claude/other.md").Exit -eq 2)
    Check 'guard: USER.md list never allows agent files or settings' (((Guard 'lead' "$fh/.claude/agents/x.md").Exit -eq 2) -and ((Guard 'lead' "$fh/.claude/settings.json").Exit -eq 2))
    Check 'guard: USER.md list never allows a git repository' ((Guard 'lead' "$gitLn/a.txt").Exit -eq 2)
    Check 'guard: USER.md list does not widen a report-only agent' ((Guard 'thinker' "$fh/.claude/notes/me.md").Exit -eq 2)
    Check 'guard: USER.md list does not apply inside the project' ((Guard 'lead' "$pj/src/a.txt").Exit -eq 2)

    # --- review fixes: each attack on the user list ---
    $userMd = Join-Path $fakeHome '.claude\team\USER.md'
    function SetUserList([string[]]$items) {
      $body = "---`nlead_writable:`n" + (($items | ForEach-Object { "  - '$_'" }) -join "`n") + "`n---`n"
      [System.IO.File]::WriteAllText($userMd, $body)
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $fakeHome '.claude\team\reports'), (Join-Path $fakeHome '.claude\skills'), (Join-Path $fakeHome 'Documents\WindowsPowerShell'), (Join-Path $guardTmp 'plain\Startup'), (Join-Path $guardTmp 'plain\longrepositoryname\.git'), (Join-Path $guardTmp 'bare\objects'), (Join-Path $guardTmp 'bare\refs') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $fakeHome '.claude\team\ram-guard.json'), '{}')
    [System.IO.File]::WriteAllText((Join-Path $fakeHome '.claude\CLAUDE.md'), 'x')
    [System.IO.File]::WriteAllText((Join-Path $guardTmp 'bare\HEAD'), 'ref: refs/heads/main')
    $bareLn = ConvertTo-Slash (Join-Path $guardTmp 'bare')

    # A: the user team folder is reports/** only, even with a list that covers it
    SetUserList @('~/.claude/notes/**', "$fh/.claude/team/**")
    Check 'guard A: lead cannot write USER.md' ((Guard 'lead' "$fh/.claude/team/USER.md").Exit -eq 2)
    Check 'guard A: lead cannot write the user ram-guard.json' ((Guard 'lead' "$fh/.claude/team/ram-guard.json").Exit -eq 2)
    Check 'guard A: lead cannot write other user team files' ((Guard 'lead' "$fh/.claude/team/state.md").Exit -eq 2)
    Check 'guard A: lead may write ~/.claude/team/reports/**' ((Guard 'lead' "$fh/.claude/team/reports/r.md").Exit -eq 0)

    # B: inside ~/.claude only notes/** can be granted
    SetUserList @('~/.claude/notes/**', '~/.claude/**', "$fh/**")
    Check 'guard B: notes still work' ((Guard 'lead' "$fh/.claude/notes/me.md").Exit -eq 0)
    $bad = @('.claude/CLAUDE.md', '.claude/skills/s.md', '.claude/commands/c.md', '.claude/plugins/p.json', '.claude/agents/a.md', '.claude/hooks/h.ps1', '.claude/agent-crew/hooks/x.ps1', '.claude/keybindings.json', '.claude/settings.json', '.claude/settings.local.json', '.claude.json')
    $allDenied = $true
    foreach ($b in $bad) { if ((Guard 'lead' "$fh/$b").Exit -ne 2) { $allDenied = $false; Write-Host "    not denied: $b" } }
    Check 'guard B: CLAUDE.md, skills, commands, plugins, agents, hooks, agent-crew, keybindings, settings*, .claude.json are denied' $allDenied

    # C: refused globs and code-execution spots
    SetUserList @('relative/**', '/**', 'C:/**', '~/**', '~', "$plainLn/**")
    Check 'guard C: relative, root, drive-root and home globs grant nothing' (((Guard 'lead' "$fh/x.txt").Exit -eq 2) -and ((Guard 'lead' "$fh/Documents/d.txt").Exit -eq 2) -and ((Guard 'lead' "C:/Windows/Temp/x.txt").Exit -eq 2))
    Check 'guard C: a valid glob still works' ((Guard 'lead' "$plainLn/a.txt").Exit -eq 0)
    SetUserList @("$plainLn/**", '~/.bashrc', '~/.ssh/**', "$fh/**", '~/Documents/**')
    $spots = @("$plainLn/.bashrc", "$plainLn/.zshrc", "$plainLn/.profile", "$plainLn/.gitconfig", "$plainLn/.ssh/authorized_keys", "$plainLn/Startup/x.cmd", "$plainLn/Microsoft.PowerShell_profile.ps1", "$plainLn/WindowsPowerShell/profile.ps1", "$fh/Documents/WindowsPowerShell/profile.ps1", "$fh/.bashrc", "$fh/.ssh/id_rsa")
    $allDenied = $true
    foreach ($b in $spots) { if ((Guard 'lead' $b).Exit -ne 2) { $allDenied = $false; Write-Host "    not denied: $b" } }
    Check 'guard C: shell profiles, .ssh, Startup, .gitconfig, PowerShell profile folders are denied under a valid glob' $allDenied
    # credential spots are denied even under a valid glob
    SetUserList @("$plainLn/**", "$fh/**")
    $creds = @("$plainLn/.npmrc", "$plainLn/.aws/credentials", "$plainLn/.config/gh/hosts.yml", "$plainLn/.docker/config.json", "$plainLn/.netrc", "$plainLn/.git-credentials", "$fh/.npmrc", "$fh/.aws/config")
    $allDenied = $true
    foreach ($b in $creds) { if ((Guard 'lead' $b).Exit -ne 2) { $allDenied = $false; Write-Host "    not denied: $b" } }
    Check 'guard C: credential spots (.npmrc, .aws, .config/gh, .docker/config.json, .netrc, .git-credentials) are denied under a valid glob' $allDenied
    $r = Guard 'lead' "$plainLn/.npmrc"
    Check 'guard C: ... and an ordinary file next to them still works' ((Guard 'lead' "$plainLn/notes.txt").Exit -eq 0)
    $r = Guard 'lead' "$pj/src/a.txt"
    Check 'guard: the deny message lists what the lead may write' (($r.Err -match 'lead_writable') -and ($r.Err -match 'reports') -and ($r.Err -match 'USER\.md and ram-guard\.json are never writable')) $r.Err


    # D: 8.3 short names
    SetUserList @("$plainLn/**", "$guardTmp/**".Replace('\', '/'))
    $shortFile = (& cmd /c "for %I in (`"$fakeHome\.claude\CLAUDE.md`") do @echo %~sI").Trim()
    if ($shortFile -match '~') {
      Check 'guard D: a short-name alias of a denied ~/.claude file is denied' ((Guard 'lead' (ConvertTo-Slash $shortFile)).Exit -eq 2)
      $shortRepo = (& cmd /c "for %I in (`"$guardTmp\plain\longrepositoryname`") do @echo %~sI").Trim()
      Check 'guard D: a short-name alias of a git repository is denied (also for a new file)' ((Guard 'lead' ((ConvertTo-Slash $shortRepo) + '/new.txt')).Exit -eq 2)
    } else {
      Write-Host '  skip guard D: this volume makes no 8.3 short names'
    }

    # G: the project branch fails closed for the lead too (PROJECT.md locked so reading it throws), not for others
    $lockProj = Join-Path $guardTmp 'lockproj'
    Copy-Item -Recurse -LiteralPath $ok -Destination $lockProj
    $lp = ConvertTo-Slash $lockProj
    $lockFile = [System.IO.File]::Open((Join-Path $lockProj '.claude\team\PROJECT.md'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
      $r = Guard 'lead' "$lp/.claude/team/state.md" $lockProj
      $rc = Guard 'coder' "$lp/src/a.txt" $lockProj
      Check 'guard G: an error while checking a lead write in the project denies with a reason' (($r.Exit -eq 2) -and ($r.Err -match 'check failed') -and ($r.Err -match 'may write')) ($r.Exit.ToString() + ' ' + $r.Err)
      Check 'guard G: ... but a non-lead agent still fails open' ($rc.Exit -eq 0)
    } finally { $lockFile.Close() }

    # F: bare repositories
    SetUserList @("$plainLn/**", "$bareLn/**")
    Check 'guard F: a bare repository (HEAD + objects + refs) is denied' ((Guard 'lead' "$bareLn/config").Exit -eq 2)
    Check 'guard F: a .git work-tree repository is denied' ((Guard 'lead' "$plainLn/longrepositoryname/a.txt").Exit -eq 2)

    # E: fail closed when the list cannot be read
    SetUserList @('~/.claude/notes/**')
    Check 'guard E: before the lock the note is allowed' ((Guard 'lead' "$fh/.claude/notes/me.md").Exit -eq 0)
    $lock = [System.IO.File]::Open($userMd, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
      $r = Guard 'lead' "$fh/.claude/notes/me.md"
      Check 'guard E: an unreadable USER.md denies (fail closed) with a reason' (($r.Exit -eq 2) -and ($r.Err -match 'failed'))
    } finally { $lock.Close() }

    # check-team warns about every refused entry
    $uh2 = Join-Path $guardTmp 'userbad'
    New-Item -ItemType Directory -Force -Path (Join-Path $uh2 'team') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $uh2 'team\USER.md'), "---`nlead_writable:`n  - 'relative/x'`n  - '/**'`n  - 'C:/**'`n  - '~/**'`n  - '~/.claude/**'`n  - '~/.ssh/**'`n  - '~/.claude/notes/**'`n---`n")
    $r = Invoke-Check @('-Project', $ok, '-ClaudeHome', $uh2)
    $warned = @('relative/x', '/**', 'C:/**', '~/**', '~/.claude/**', '~/.ssh/**') | Where-Object { $r.Out -notmatch ("WARN: USER.md lead_writable '" + [regex]::Escape($_) + "' is ignored") }
    Check 'check-team: warns about relative, root, drive, home, ~/.claude/** and .ssh entries but not notes/**' ((@($warned).Count -eq 0) -and ($r.Out -notmatch "lead_writable '~/.claude/notes/\*\*'")) $r.Out
  } finally {
    $env:HOME = $saved.H; $env:USERPROFILE = $saved.U; $env:CLAUDE_CONFIG_DIR = $saved.C
  }
  $uh = Join-Path $guardTmp 'uservalid'
  New-Item -ItemType Directory -Force -Path (Join-Path $uh 'team') | Out-Null
  $uu = ''
  Set-Content -LiteralPath (Join-Path $uh 'team\USER.md') -Value ("---`nlead_writable:`n  - '~/.claude/notes/**'`n  - '~/.claude/settings.json'`n  - '$gitLn/**'`n  - 'relative/x'`n---`n" + $uu)
  $r = Invoke-Check @('-Project', $ok, '-ClaudeHome', $uh)
  Check 'check-team: warns about forbidden USER.md lead_writable entries' (($r.Out -match "WARN: USER.md lead_writable '~/.claude/settings.json'") -and ($r.Out -match "WARN: USER.md lead_writable '.*gitrepo/\*\*' is inside a git") -and ($r.Out -match "WARN: USER.md lead_writable 'relative/x'") -and ($r.Out -notmatch "WARN: USER.md lead_writable '~/.claude/notes")) $r.Out
  Remove-Item -Recurse -Force -LiteralPath $guardTmp -ErrorAction SilentlyContinue

  # Junctions: a link inside an allowed folder must not lead outside it.
  $outside = Join-Path $Work 'outside'
  New-Item -ItemType Directory -Path $outside | Out-Null
  New-Item -ItemType Directory -Path (Join-Path $proj '.claude/team/reports') -Force | Out-Null
  & cmd.exe /c mklink /J (Join-Path $proj '.claude\team\lnk') $outside | Out-Null
  & cmd.exe /c mklink /J (Join-Path $proj '.claude\team\reports\lnk2') $outside | Out-Null
  $junctionsMade = (Test-Path (Join-Path $proj '.claude\team\lnk')) -and (Test-Path (Join-Path $proj '.claude\team\reports\lnk2'))
  Check 'guard: test junctions were created' $junctionsMade
  Check 'guard: lead cannot write through a junction in .claude/team' ((Guard 'lead' "$pj/.claude/team/lnk/pwn.txt").Exit -eq 2)
  Check 'guard: thinker cannot write through a junction in reports/' ((Guard 'thinker' "$pj/.claude/team/reports/lnk2/pwn.txt").Exit -eq 2)
  Check 'guard: ... and a normal report still works' ((Guard 'thinker' "$pj/.claude/team/reports/ok.md").Exit -eq 0)
  Check 'guard: lead relative path resolved against cwd' ((Guard 'lead' 'src/a.txt').Exit -eq 2)
  Check 'guard: lead cannot escape with ..' ((Guard 'lead' "$pj/.claude/team/../../src/a.txt").Exit -eq 2)
  Check 'guard: lead blocked outside the project' ((Guard 'lead' "$(ConvertTo-Slash $Work)/other.txt").Exit -eq 2)
  Check 'guard: plugin-prefixed agent name is recognised' ((Guard 'agent-crew:lead' "$pj/src/a.txt").Exit -eq 2)
  Check 'guard: lead found from a subfolder cwd' ((Guard 'lead' "$pj/src/a.txt" (Join-Path $proj 'src')).Exit -eq 2)
  Check 'guard: thinker may write a report' ((Guard 'thinker' "$pj/.claude/team/reports/2026-x.md").Exit -eq 0)
  Check 'guard: thinker blocked elsewhere' ((Guard 'thinker' "$pj/src/a.txt").Exit -eq 2)
  Check 'guard: thinker blocked on state.md' ((Guard 'thinker' "$pj/.claude/team/state.md").Exit -eq 2)
  Check 'guard: reviewer and architect are report-only too' (((Guard 'reviewer' "$pj/src/a.txt").Exit -eq 2) -and ((Guard 'architect' "$pj/src/a.txt").Exit -eq 2))
  Check 'guard: report_only_agents from PROJECT.md' ((Guard 'ui-tester' "$pj/src/a.txt").Exit -eq 2)
  Check 'guard: coder allowed' ((Guard 'coder' "$pj/src/a.txt").Exit -eq 0)
  Check 'guard: the main session without an identity is the lead in strict mode' ((Guard $null "$pj/src/a.txt").Exit -eq 2)
  $r = Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() ('{"cwd":"' + $pj + '","hook_event_name":"PreToolUse","tool_name":"Write","agent_id":"x1","tool_input":{"file_path":"' + $pj + '/src/a.txt"}}')
  Check 'guard: a subagent without a type is not checked' ($r.Exit -eq 0) $r.Err
  Check 'guard: no .claude/team above cwd is a no-op' ((Guard 'lead' "$(ConvertTo-Slash $Work)/x.txt" $Work).Exit -eq 0)
  $r = Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() 'not json'
  Check 'guard: invalid stdin does not block' ($r.Exit -eq 0)
  $r = Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() ''
  Check 'guard: empty stdin does not block' ($r.Exit -eq 0)

  # check-caps
  function Caps($file) {
    $json = '{"cwd":"' + $pj + '","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"' + $file + '"}}'
    return Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() $json
  }
  $state = Join-Path $proj '.claude/team/state.md'
  $r = Caps "$pj/.claude/team/state.md"
  Check 'caps: under the cap is silent' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq ''))
  Add-Content -LiteralPath $state -Value (1..60 | ForEach-Object { "line $_" })
  $r = Caps "$pj/.claude/team/state.md"
  Check 'caps: over the cap warns with additionalContext and does not block' (($r.Exit -eq 0) -and ($r.Out -match 'additionalContext') -and ($r.Out -match 'lines \(cap 50\)'))
  $r = Caps "$pj/src/a.txt"
  Check 'caps: other files are silent' ($r.Out.Trim() -eq '')
  $r = Caps "$pj/.claude/team/reports/a.md"
  Check 'caps: reports are silent' ($r.Out.Trim() -eq '')

  # state.md may not grow past its caps (lead writes only); shrinking is always allowed.
  function Guard-State([string]$agent, [string]$toolInputJson) {
    $json = '{"cwd":"' + $pj + '","hook_event_name":"PreToolUse","agent_type":"' + $agent + '","tool_name":"Edit","tool_input":' + $toolInputJson + '}'
    return Invoke-Script (Join-Path $hooks 'guard-paths.ps1') @() $json
  }
  $stFile = "$pj/.claude/team/state.md"
  $overText = [System.IO.File]::ReadAllText($state)
  $lineCount = $overText.TrimEnd("`r", "`n").Split("`n").Count
  $r = Guard-State 'lead' ('{"file_path":"' + $stFile + '","old_string":"line 60","new_string":"line 60\nline 61"}')
  Check 'state growth: the lead cannot grow an over-cap state.md, and is told how to prune' (($r.Exit -eq 2) -and ($r.Err -match 'Prune it first') -and ($r.Err -match 'lead-rules\.md') -and ($r.Err -match 'state-archive\.md')) "lines $lineCount; $($r.Err)"
  $r = Guard-State 'lead' ('{"file_path":"' + $stFile + '","old_string":"line 60\n","new_string":"","replace_all":false}')
  Check 'state growth: a shrinking edit of an over-cap state.md is allowed' ($r.Exit -eq 0) $r.Err
  $r = Guard-State 'lead' ('{"file_path":"' + $stFile + '","content":"# Session state\nshort\n"}')
  Check 'state growth: a Write that brings it under the caps is allowed' ($r.Exit -eq 0) $r.Err
  $big = 'x' * 5200
  $r = Guard-State 'lead' ('{"file_path":"' + $stFile + '","content":"# Session state\n' + $big + '\n"}')
  Check 'state growth: the character cap counts too (few lines, too long)' (($r.Exit -eq 2) -and ($r.Err -match '5000 characters')) $r.Err
  $r = Guard-State 'lead' ('{"file_path":"' + $stFile + '","old_string":"no such text","new_string":"' + $big + '"}')
  Check 'state growth: an edit whose old_string is not found is left to the tool (allowed)' ($r.Exit -eq 0) $r.Err
  $r = Guard-State 'coder' ('{"file_path":"' + $stFile + '","content":"' + $big + '"}')
  Check 'state growth: only the lead is held to it' ($r.Exit -eq 0) $r.Err
  $stBackup = [System.IO.File]::ReadAllText($state)
  [System.IO.File]::WriteAllText($state, "# Session state`n- " + ('y' * 250) + "`n")
  $r = Caps "$pj/.claude/team/state.md"
  Check 'caps: a state.md line over 200 characters warns' (($r.Exit -eq 0) -and ($r.Out -match 'over 200 characters')) $r.Out
  [System.IO.File]::WriteAllText($state, $stBackup)

  # pre-compact / post-compact
  $snap = Join-Path $proj '.claude/team/snapshots'
  1..7 | ForEach-Object {
    [void](Invoke-Script (Join-Path $hooks 'pre-compact.ps1') @() ('{"cwd":"' + $pj + '","hook_event_name":"PreCompact","trigger":"auto"}'))
  }
  $snaps = @(Get-ChildItem -LiteralPath $snap -Filter 'state-*.md')
  Check 'pre-compact: keeps the newest 5 snapshots' ($snaps.Count -eq 5) "found $($snaps.Count)"
  Check 'pre-compact: snapshot is a copy of state.md' ((Get-Content -Raw $snaps[0].FullName) -eq (Get-Content -Raw $state))
  $log = Join-Path $proj '.claude/team/compact_log.md'
  1..22 | ForEach-Object {
    $j = '{"cwd":"' + $pj + '","hook_event_name":"PostCompact","trigger":"manual","compact_summary":"summary number ' + $_ + '\nsecond line"}'
    [void](Invoke-Script (Join-Path $hooks 'post-compact.ps1') @() $j)
  }
  $logText = Get-Content -Raw $log
  $entries = @([regex]::Matches($logText, '(?m)^=== compact ')).Count
  Check 'post-compact: keeps the newest 20 entries' ($entries -eq 20) "found $entries"
  Check 'post-compact: newest kept, oldest dropped' (($logText -match 'summary number 22') -and ($logText -notmatch 'summary number 2\r?\n') -and ($logText -match 'trigger=manual'))
  $r = Invoke-Script (Join-Path $hooks 'pre-compact.ps1') @() ('{"cwd":"' + $pj + '","hook_event_name":"PreCompact","trigger":"auto"}')
  Check 'pre-compact (lead): gives summary instructions with the state.md age and a since-state.md section' (($r.Exit -eq 0) -and ($r.Out -match 'summary instructions') -and ($r.Out -match 'running agents') -and ($r.Out -match 'state\.md: \d+ lines \(cap 50\)') -and ($r.Out -match "Since state\.md was last written")) $r.Out
  $j = '{"cwd":"' + $pj + '","hook_event_name":"PostCompact","trigger":"auto","agent_type":"coder","agent_id":"zz9","compact_summary":"' + ('x' * 9000) + '"}'
  [void](Invoke-Script (Join-Path $hooks 'post-compact.ps1') @() $j)
  $logText = Get-Content -Raw $log
  Check 'post-compact: marks a subagent compaction and cuts a long summary' (($logText -match 'trigger=auto agent=coder-zz9 ===') -and ($logText -match 'cut at 8000 characters') -and ($logText -notmatch ('x' * 8001)) -and ($logText -match 'trigger=manual lead ===')) ''
  $r = Invoke-Script (Join-Path $hooks 'pre-compact.ps1') @() ('{"cwd":"' + (ConvertTo-Slash $Work) + '"}')
  Check 'pre/post-compact without .claude/team are no-ops' (($r.Exit -eq 0) -and -not (Test-Path (Join-Path $Work 'snapshots')))

  # subagent working state: subagent-start, pre-compact inside a subagent, guard-paths, pruning
  function Sub-Start($type, $id, $cwd = $pj) {
    return Invoke-Script (Join-Path $hooks 'subagent-start.ps1') @() ('{"cwd":"' + $cwd + '","hook_event_name":"SubagentStart","agent_type":"' + $type + '","agent_id":"' + $id + '"}')
  }
  # the fixture's own coder file, so the test does not depend on the runner's ~/.claude/agents
  $projAgents = Join-Path $proj '.claude\agents'
  if (-not (Test-Path -LiteralPath (Join-Path $projAgents 'coder.md'))) {
    New-Item -ItemType Directory -Force -Path $projAgents | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $projAgents 'coder.md'), "---`nname: coder`ntools: Read, Edit, Write, Bash`n---`nBody.`n")
  }
  $r = Sub-Start 'coder' 'a1b2c3'
  $sj = $null; try { $sj = $r.Out | ConvertFrom-Json } catch { }
  Check 'agent state: subagent-start gives a writer its own state file via additionalContext' (($sj -and $sj.hookSpecificOutput.hookEventName -eq 'SubagentStart') -and ($sj.hookSpecificOutput.additionalContext -match '\.claude/team/agent-state/coder-a1b2c3\.md') -and ($sj.hookSpecificOutput.additionalContext -match 'Goal, Done, Next')) $r.Out
  Check 'agent state: the agent-state folder is created' (Test-Path -LiteralPath (Join-Path $proj '.claude/team/agent-state'))
  Check 'agent state: read-only agents and the lead get nothing' ((((Sub-Start 'scout' 'x1').Out.Trim()) -eq '') -and (((Sub-Start 'Explore' 'x2').Out.Trim()) -eq '') -and (((Sub-Start 'lead' 'x3').Out.Trim()) -eq ''))
  Check 'agent state: built-in general-purpose gets one, an unknown agent without a file does not' (((Sub-Start 'general-purpose' 'g1').Out -match 'general-purpose-g1\.md') -and (((Sub-Start 'mystery' 'm1').Out.Trim()) -eq ''))
  $r = Invoke-Script (Join-Path $hooks 'subagent-start.ps1') @() ('{"cwd":"' + (ConvertTo-Slash $Work) + '","agent_type":"coder","agent_id":"z9"}')
  Check 'agent state: no-op without .claude/team' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq ''))
  $stf = Join-Path $proj '.claude/team/agent-state/coder-a1b2c3.md'
  [System.IO.File]::WriteAllText($stf, "Goal: fix X`nDone: step 1`nNext: step 2`n")
  $snapCount = @(Get-ChildItem -LiteralPath $snap -Filter 'state-*.md').Count
  $r = Invoke-Script (Join-Path $hooks 'pre-compact.ps1') @() ('{"cwd":"' + $pj + '","hook_event_name":"PreCompact","trigger":"auto","agent_type":"coder","agent_id":"a1b2c3"}')
  Check 'agent state: pre-compact in a subagent asks the summary to keep its state file and content' (($r.Out -match 'coder-a1b2c3\.md') -and ($r.Out -match 'Next: step 2')) $r.Out
  Check 'agent state: pre-compact in a subagent does not snapshot the lead state.md' (@(Get-ChildItem -LiteralPath $snap -Filter 'state-*.md').Count -eq $snapCount)
  Check 'agent state: a report-only agent may write its state file, still nothing else' (((Guard 'reviewer' "$pj/.claude/team/agent-state/reviewer-r1.md").Exit -eq 0) -and ((Guard 'reviewer' "$pj/.claude/team/agent-state/sub/x.md").Exit -eq 2) -and ((Guard 'reviewer' "$pj/.claude/team/state.md").Exit -eq 2))
  $oldf = Join-Path $proj '.claude/team/agent-state/coder-old.md'
  [System.IO.File]::WriteAllText($oldf, 'old')
  (Get-Item -LiteralPath $oldf).LastWriteTime = (Get-Date).AddDays(-8)
  $archDir = Join-Path $proj '.claude/team/agent-state/_archive'
  New-Item -ItemType Directory -Force -Path $archDir | Out-Null
  $archOld = Join-Path $archDir 'coder-arch-old.md'; $archNew = Join-Path $archDir 'coder-arch-new.md'
  [System.IO.File]::WriteAllText($archOld, 'old'); [System.IO.File]::WriteAllText($archNew, 'new')
  (Get-Item -LiteralPath $archOld).LastWriteTime = (Get-Date).AddDays(-8)

  # session-start
  $r = Start-Hook 'compact'
  Check 'session-start compact: prints state.md as the base, the newer summary part wins, rewrite it now' (($r.Out -match 'state\.md is the base') -and ($r.Out -match 'newer and wins') -and ($r.Out -match 'edit state\.md so it is current') -and ($r.Out -match 'last written') -and ($r.Out -match 'Session state')) $r.Out
  # state.md is over its cap here (the caps test added 60 lines): startup must ask for the retro.
  $marker = Join-Path $proj '.claude/team/.last-retro'
  $r = Start-Hook 'startup'
  Check 'session-start startup: retro never ran' ($r.Out -match 'crew-retro' -and $r.Out -match 'never ran')
  Check 'agent state: session-start prunes state files older than 7 days, keeps fresh ones' ((-not (Test-Path -LiteralPath $oldf)) -and (Test-Path -LiteralPath $stf))
  Check 'agent state: session-start also prunes agent-state/_archive' ((-not (Test-Path -LiteralPath $archOld)) -and (Test-Path -LiteralPath $archNew))
  Set-Content -LiteralPath $marker -Value (Get-Date).ToString('o')
  $r = Start-Hook 'startup'
  Check 'session-start startup: over-cap file asks for the retro' ($r.Out -match 'crew-retro' -and $r.Out -match 'state\.md has')
  # restore state.md from the template
  Copy-Item -LiteralPath (Join-Path $Root 'templates\state.md') -Destination $state -Force
  $r = Start-Hook 'startup'
  Check 'session-start startup: fresh marker and no cap violation is silent' ($r.Out.Trim() -eq '') $r.Out
  (Get-Item -LiteralPath $marker).LastWriteTime = (Get-Date).AddDays(-10)
  $r = Start-Hook 'resume'
  Check 'session-start resume: old marker asks for the retro' ($r.Out -match 'crew-retro' -and $r.Out -match '10 days')
  Set-Content -LiteralPath $marker -Value (Get-Date).ToString('o')
  $proj2 = Join-Path $proj '.claude/team/PROJECT.md'
  (Get-Content -Raw $proj2) -replace 'agent_crew_version: \S+', 'agent_crew_version: 0.0.1' | Set-Content -LiteralPath $proj2 -NoNewline
  $r = Start-Hook 'startup'
  Check 'session-start: version mismatch is reported' ($r.Out -match '0\.0\.1' -and $r.Out -match [regex]::Escape((Get-Content -Raw (Join-Path $Root 'VERSION')).Trim()))
  $r = Start-Hook 'startup' (ConvertTo-Slash $Work)
  Check 'session-start without .claude/team is silent' ($r.Out.Trim() -eq '')

  # shared notes: subagent-start passes each agent the notes for its name or `all`, session-start the lead's
  $sh = Join-Path $Work 'sharedproj'
  $shDir = Join-Path $sh '.claude/team/shared'
  New-Item -ItemType Directory -Force -Path $shDir | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $sh '.claude/team/.last-retro'), (Get-Date).ToString('o'))
  [System.IO.File]::WriteAllText((Join-Path $shDir 'README.md'), "# Shared notes`nREADME-BODY-NEVER-SENT`n")
  $nonAscii = 'kar' + [char]0x131 + [char]0x15F + 'maz ' + [char]0x2192 + ' ' + [char]0x00C7
  [System.IO.File]::WriteAllText((Join-Path $shDir 'a-all.md'), "---`nfor: [all]`ndescription: rules for everyone`n---`n`nALL-RULE-1`nALL-RULE-2 $nonAscii`n", (New-Object System.Text.UTF8Encoding($false)))
  [System.IO.File]::WriteAllText((Join-Path $shDir 'b-coder.md'), "---`nfor: [coder, tester]`ndescription: build lock`n---`nCODER-ONLY-LOCK`n")
  [System.IO.File]::WriteAllText((Join-Path $shDir 'c-bad.md'), "no front matter BAD-NOTE-BODY`n")
  [System.IO.File]::WriteAllText((Join-Path $shDir 'd-lead.md'), "---`nfor:`n  - lead`ndescription: lead only`n---`nLEAD-ONLY-NOTE`n")
  $bigBody = (1..160 | ForEach-Object { "scout line $_" }) -join "`n"
  [System.IO.File]::WriteAllText((Join-Path $shDir 'e-big.md'), "---`nfor: [scout]`ndescription: huge scout note`n---`n$bigBody`n")
  $shj = ConvertTo-Slash $sh
  $ctx = { param($res) $j = $null; try { $j = $res.Out | ConvertFrom-Json } catch { }; if ($j) { [string]$j.hookSpecificOutput.additionalContext } else { '' } }
  $c = & $ctx (Sub-Start 'scout' 's1' $shj)
  Check 'shared notes: a read-only agent gets the all notes, not README, other agents'' or broken notes' (($c -match 'ALL-RULE-1') -and ($c -match 'ALL-RULE-2') -and ($c -match 'rules for everyone') -and ($c -notmatch 'README-BODY') -and ($c -notmatch 'CODER-ONLY') -and ($c -notmatch 'BAD-NOTE') -and ($c -notmatch 'LEAD-ONLY')) $c
  Check 'shared notes: non-ASCII text survives the hook output (escaped JSON)' ($c -match [regex]::Escape($nonAscii)) $c
  Check 'shared notes: subagent-start JSON is pure ASCII' (((Sub-Start 'scout' 's1' $shj).Out -cnotmatch '[^\x00-\x7F]'))
  Check 'shared notes: a note over the 150-line cap is listed by path, not pasted' (($c -match 'not included') -and ($c -match 'shared/e-big\.md') -and ($c -notmatch 'scout line 1\b')) $c
  $c = & $ctx (Sub-Start 'coder' 'c1' $shj)
  Check 'shared notes: an agent gets the notes naming it plus the all notes' (($c -match 'CODER-ONLY-LOCK') -and ($c -match 'ALL-RULE-1') -and ($c -notmatch 'scout line') -and ($c -notmatch 'not included')) $c
  $c = & $ctx (Sub-Start 'my-plugin:Tester' 't1' $shj)
  Check 'shared notes: names match case-insensitively and without a plugin prefix' ($c -match 'CODER-ONLY-LOCK') $c
  Check 'shared notes: the lead as a subagent gets nothing from subagent-start' (((Sub-Start 'lead' 'l1' $shj).Out.Trim()) -eq '')
  $r = Start-Hook 'startup' $shj
  Check 'shared notes: session-start prints the lead and all notes only' (($r.Out -match 'LEAD-ONLY-NOTE') -and ($r.Out -match 'ALL-RULE-1') -and ($r.Out -notmatch 'CODER-ONLY') -and ($r.Out -notmatch 'scout line')) $r.Out
  $r = Invoke-Script (Join-Path $hooks 'session-start.ps1') @() ('{"cwd":"' + $shj + '","hook_event_name":"SessionStart","source":"startup"}') -Utf8
  Check 'shared notes: session-start writes UTF-8, non-ASCII text intact' ($r.Out -match [regex]::Escape($nonAscii)) $r.Out
  $r = Start-Hook 'compact' $shj
  Check 'shared notes: ... also after a compaction' (($r.Out -match 'LEAD-ONLY-NOTE') -and ($r.Out -match 'state\.md is the base')) $r.Out

  }
  if (Test-Part 3) {
  $env:AGENT_CREW_STRICT_MODE = $null
  # state-upkeep (UserPromptSubmit): a reminder every N-th prompt of a session, with the flagged memories and state files.
  $su = Join-Path $Work 'upkeepproj'
  $suT = Join-Path $su '.claude/team'
  New-Item -ItemType Directory -Force -Path (Join-Path $suT 'agent-state'), (Join-Path $su '.claude/agent-memory/big'), (Join-Path $su '.claude/agent-memory/small'), (Join-Path $su '.git') | Out-Null
  $suState = Join-Path $suT 'state.md'
  [System.IO.File]::WriteAllText($suState, "# Session state`n## Running agents`n- coder run999 doing x`nupdated: 2026-12-01`n")
  (Get-Item -LiteralPath $suState).LastWriteTime = (Get-Date).AddHours(-30)
  $suOld = (Get-Date).AddDays(-20).ToString('yyyy-MM-dd')
  $bigLines = (1..70 | ForEach-Object { if ($_ -le 9) { "- note $_ from $suOld see C:\work\proj\file$_.txt" } else { "- general rule $_" } })
  [System.IO.File]::WriteAllText((Join-Path $su '.claude/agent-memory/big/MEMORY.md'), (($bigLines -join "`n") + "`n"))
  [System.IO.File]::WriteAllText((Join-Path $su '.claude/agent-memory/small/MEMORY.md'), "- one general rule, see https://example.com/a/b`n")
  foreach ($n in 'coder-old111.md', 'coder-run999.md', 'coder-new222.md') { [System.IO.File]::WriteAllText((Join-Path $suT "agent-state/$n"), 'x') }
  [System.IO.File]::WriteAllText((Join-Path $suT 'agent-state/coder-run999.md'), "Goal: x`nNext: done`n")
  foreach ($n in 'coder-old111.md', 'coder-run999.md') { (Get-Item -LiteralPath (Join-Path $suT "agent-state/$n")).LastWriteTime = (Get-Date).AddDays(-3) }
  $suj = ConvertTo-Slash $su
  function Up-Hook([string]$sid, [string]$cwd = $suj) {
    return Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() ('{"cwd":"' + $cwd + '","hook_event_name":"UserPromptSubmit","session_id":"' + $sid + '","prompt":"hi"}')
  }
  # The fixture has open problems (an agent done but listed, one working but unlisted): plain prompts carry only the
  # short nag, the full reminder comes every 5th prompt.
  function Is-Full($r) { return ($r.Out -match 'state upkeep \(prompt') }
  $quiet = $true; $nagged = $true
  foreach ($i in 1..4) { $r = Up-Hook 's1'; if (($r.Exit -ne 0) -or (Is-Full $r)) { $quiet = $false }; if ($r.Out -notmatch 'still open') { $nagged = $false } }
  Check 'state-upkeep: prompts 1-4 give no full reminder, only the short nag about open problems' ($quiet -and $nagged)
  $r = Up-Hook 's1'
  $uj = $null; try { $uj = $r.Out | ConvertFrom-Json } catch { }
  $uc = if ($uj) { [string]$uj.hookSpecificOutput.additionalContext } else { '' }
  Check 'state-upkeep: prompt 5 prints valid UserPromptSubmit JSON' (($r.Exit -eq 0) -and $uj -and ($uj.hookSpecificOutput.hookEventName -eq 'UserPromptSubmit') -and ($uc.Length -gt 100)) $r.Out
  Check 'state-upkeep: text stays under 3000 characters and is pure ASCII JSON' (($uc.Length -le 3000) -and ($r.Out -cnotmatch '[^\x00-\x7F]')) "$($uc.Length)"
  Check 'state-upkeep: names state.md, its line count against the cap, updated value and hours since the edit' (($uc -match 'EDIT \.claude/team/state\.md') -and ($uc -match 'Now: 4 lines \(cap 50\), \d+ chars \(cap 5000\), updated: 2026-12-01, last edit 30 h ago')) $uc
  Check 'state-upkeep: flags the oversize memory with old dates and absolute paths, not the small one' (($uc -match 'big: 70 lines, 9 dated >14d, 9 abs paths') -and ($uc -notmatch 'small')) $uc
  Check 'state-upkeep: lists the idle agent-state file, not the running or the fresh one' (($uc -match 'agent-state files: 3') -and ($uc -match 'not running: coder-old111\.md') -and ($uc -notmatch 'not running: [^.]*(coder-run999|coder-new222)')) $uc
  Check 'state-upkeep: flags a state file whose Next is done but is still in state.md' ($uc -match 'Done but still in state\.md: coder-run999\.md') $uc
  Check 'state-upkeep: flags a fresh working state file missing from state.md' ($uc -match 'Working but missing from state\.md: coder-new222\.md') $uc
  Check 'state-upkeep: says rules and must-not-forget facts do not belong in state.md' (($uc -match 'holds only the current situation') -and ($uc -match 'lead-rules\.md')) $uc
  Check 'state-upkeep: asks for one short line to the user' ($uc -match 'ONE short line') $uc
  Check 'state-upkeep: the full reminder has the lead review its rules' (($uc -match '\(3\) Rules: review your rules') -and ($uc -match 'contradict') -and ($uc -match 'lead-rules\.md') -and ($uc -match 'reaches only who needs it') -and ($uc -match 'narrow a for: \[all\] note')) $uc
  [System.IO.File]::WriteAllText((Join-Path $suT 'upkeep-checks.md'), "<!-- comment`nline two -->`n- Check the open PRs`n- Are uploads waiting?`n")
  foreach ($i in 1..5) { $r = Up-Hook 'cl' }
  $cj = $null; try { $cj = $r.Out | ConvertFrom-Json } catch { }
  $cc = if ($cj) { [string]$cj.hookSpecificOutput.additionalContext } else { '' }
  Check 'state-upkeep: the lead''s own checks from upkeep-checks.md are added, comments skipped' (($cc -match '\(4\) Your own checks \(\.claude/team/upkeep-checks\.md\): Check the open PRs; Are uploads waiting\?') -and ($cc -notmatch 'line two')) $cc
  Remove-Item -LiteralPath (Join-Path $suT 'upkeep-checks.md')
  # A state.md that mentions only the first 8 characters of a long agent id still counts as running.
  $longId = Join-Path $suT 'agent-state/coder-abcdef1234567890.md'
  [System.IO.File]::WriteAllText($longId, 'x'); (Get-Item -LiteralPath $longId).LastWriteTime = (Get-Date).AddDays(-3)
  [System.IO.File]::AppendAllText($suState, "- coder abcdef12 still working`n")
  $idleScript = Join-Path $Work 'idle-probe.ps1'
  [System.IO.File]::WriteAllText($idleScript, ". '" + (Join-Path $hooks 'crew-common.ps1') + "'`n(Get-IdleAgentStateFiles '" + $suT + "').Idle -join ','`n")
  $r = Invoke-Script $idleScript
  Check 'state-upkeep: a shortened agent id in state.md counts as running' (($r.Out -notmatch 'abcdef1234567890') -and ($r.Out -match 'coder-old111')) $r.Out
  Remove-Item -LiteralPath $longId -Force

  # agent-return (PostToolUse Agent|Task, the lead only)
  function Ret-Hook([string]$json) { return Invoke-Script (Join-Path $hooks 'agent-return.ps1') @() $json }
  $r = Ret-Hook ('{"cwd":"' + $suj + '","hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"subagent_type":"coder","description":"fix the parser"},"tool_response":{"content":[{"type":"text","text":"done"}]}}')
  $rj = $null; try { $rj = $r.Out | ConvertFrom-Json } catch { }
  $rc = if ($rj) { [string]$rj.hookSpecificOutput.additionalContext } else { '' }
  Check 'agent-return: a returned subagent reminds the lead to update state.md, with its age' (($r.Exit -eq 0) -and ($rj.hookSpecificOutput.hookEventName -eq 'PostToolUse') -and ($rc -match "coder \('fix the parser'\) returned") -and ($rc -match 'remove it from Running agents') -and ($rc -match 'state\.md: \d+ lines \(cap 50\)')) $r.Out
  $r = Ret-Hook ('{"cwd":"' + $suj + '","hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"subagent_type":"scout"},"tool_response":{"status":"async_launched","agentId":"q1"}}')
  Check 'agent-return: a background launch asks to add it to Running agents' (($r.Out -match 'started in the background') -and ($r.Out -match 'Add it to Running agents')) $r.Out
  $r = Ret-Hook ('{"cwd":"' + $suj + '","hook_event_name":"PostToolUse","tool_name":"Agent","agent_id":"sub1","agent_type":"coder","tool_input":{"subagent_type":"scout"},"tool_response":"x"}')
  Check 'agent-return: an Agent call made inside a subagent is ignored' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq '')) $r.Out
  $r = Ret-Hook ('{"cwd":"' + (ConvertTo-Slash $Work) + '","hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"subagent_type":"coder"},"tool_response":"x"}')
  Check 'agent-return: no-op without .claude/team' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq '')) $r.Out
  $r = Ret-Hook 'not json'
  Check 'agent-return: invalid stdin fails open' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq '')) $r.Out

  # chats: several lead sessions in one project (chat files, status, board messages, orphan tasks, session-end)
  $ch = Join-Path $Work 'chatproj'
  $chT = Join-Path $ch '.claude/team'
  New-Item -ItemType Directory -Force -Path $chT, (Join-Path $ch '.git') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $chT 'state.md'), "# Session state (shared board)`n## Open tasks`n- [ ] write the parser, owner: bbbb2222`n- [ ] docs, owner: cccc3333`n## Messages`n- @aaaa1111 from cccc3333: please run the tests`nupdated: now`n")
  $chj = ConvertTo-Slash $ch
  function Chat-Start([string]$sid, [string]$source = 'startup') {
    return Invoke-Script (Join-Path $hooks 'session-start.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"SessionStart","source":"' + $source + '","session_id":"' + $sid + '"}')
  }
  [void](Chat-Start 'bbbb2222-0000-0000')
  [void](Chat-Start 'cccc3333-0000-0000')
  [System.IO.File]::WriteAllText((Join-Path $chT 'chats/cccc3333.md'), "# Chat cccc3333`n## Goal`nwriting the user docs`n")
  # bbbb2222 ended (SessionEnd); cccc3333 was last seen an hour ago (idle)
  $r = Invoke-Script (Join-Path $hooks 'session-end.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"SessionEnd","session_id":"bbbb2222-0000-0000","reason":"logout"}')
  $bInfo = Get-Content -Raw (Join-Path $chT 'chats/bbbb2222.json') | ConvertFrom-Json
  Check 'chats: session-end marks the chat closed with its reason' (($r.Exit -eq 0) -and $bInfo.ended -and ($bInfo.end_reason -eq 'logout')) ($bInfo | ConvertTo-Json -Compress)
  $cInfoPath = Join-Path $chT 'chats/cccc3333.json'
  $cInfo = Get-Content -Raw $cInfoPath | ConvertFrom-Json
  $cInfo.last_seen = (Get-Date).ToUniversalTime().AddHours(-1).ToString('yyyy-MM-ddTHH:mm:ssZ')
  [System.IO.File]::WriteAllText($cInfoPath, ($cInfo | ConvertTo-Json))
  $r = Chat-Start 'aaaa1111-0000-0000'
  Check 'chats: a new chat learns its id and that it must create its chat file' (($r.Out -match 'this chat is aaaa1111') -and ($r.Out -match 'chats/aaaa1111\.md') -and ($r.Out -match 'create it now from templates/chat\.md')) $r.Out
  Check 'chats: the other chats are listed with status and goal' (($r.Out -match 'bbbb2222 closed') -and ($r.Out -match 'cccc3333 idle') -and ($r.Out -match 'writing the user docs')) $r.Out
  Check 'chats: messages for this chat and tasks of closed chats are shown' (($r.Out -match 'Messages for you') -and ($r.Out -match 'please run the tests') -and ($r.Out -match 'owned by a closed chat') -and ($r.Out -match 'write the parser') -and ($r.Out -notmatch '- \[ \] docs')) $r.Out
  Check 'chats: the chats folder is gitignored' ((Get-Content -Raw (Join-Path $ch '.gitignore')) -match '\.claude/team/chats/') ''
  # every prompt nags while something is wrong (here: a message and a missing chat file), the user is not asked
  $r = Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"UserPromptSubmit","session_id":"aaaa1111-0000-0000","prompt":"hi"}')
  Check 'chats: state-upkeep nags on a plain prompt while a problem is open' (($r.Out -match 'still open') -and ($r.Out -match 'message\(s\) for you') -and ($r.Out -match 'chats/aaaa1111\.md is missing') -and ($r.Out -match 'do not ask the user')) $r.Out
  Check 'chats: the nag repeats open tasks of a closed chat until taken over' (($r.Out -match '1 open task\(s\) on the board owned by a closed chat') -and ($r.Out -match 'owner: aaaa1111') -and ($r.Out -match 'write the parser')) $r.Out
  [System.IO.File]::WriteAllText((Join-Path $chT 'chats/aaaa1111.md'), "# Chat aaaa1111`n## Goal`ntests`n")
  [System.IO.File]::WriteAllText((Join-Path $chT 'state.md'), "# Session state (shared board)`n## Open tasks`n- [ ] docs, owner: cccc3333`nupdated: now`n")
  New-Item -ItemType Directory -Force -Path (Join-Path $chT 'shared') | Out-Null
  Copy-Item -LiteralPath (Join-Path $Root 'templates\lead-rules.md') -Destination (Join-Path $chT 'shared\lead-rules.md')
  $r = Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"UserPromptSubmit","session_id":"aaaa1111-0000-0000","prompt":"hi"}')
  Check 'chats: once fixed, a plain prompt is quiet again' ($r.Out.Trim() -eq '') $r.Out
  $r = Ret-Hook ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","session_id":"aaaa1111-0000-0000","tool_name":"Agent","tool_input":{"subagent_type":"coder"},"tool_response":"done"}')
  Check 'chats: agent-return points at this chat file' ($r.Out -match 'chats/aaaa1111\.md \(your chat file\)') $r.Out
  $aInfo = Get-Content -Raw (Join-Path $chT 'chats/aaaa1111.json') | ConvertFrom-Json
  Check 'chats: prompts and agent returns refresh last_seen' (((Get-Date).ToUniversalTime() - [datetime]::Parse([string]$aInfo.last_seen, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AdjustToUniversal)).TotalMinutes -lt 5) ($aInfo | ConvertTo-Json -Compress)
  $cf = Join-Path $chT 'chats/aaaa1111.md'
  [System.IO.File]::WriteAllText($cf, (((1..45) | ForEach-Object { "- step $_" }) -join "`n"))
  $r = Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"' + $chj + '/.claude/team/chats/aaaa1111.md"}}')
  Check 'chats: check-caps warns about a chat file over its caps' ($r.Out -match 'chats/aaaa1111\.md has 45 lines') $r.Out
  # check-caps sets the updated: line to the real time (the lead guessed it, once a day ahead)
  $cfBefore = [System.IO.File]::ReadAllText($cf)
  [System.IO.File]::WriteAllText($cf, "# Chat aaaa1111`n## Goal`ntests`nupdated: 2099-01-01 10:00Z`n")
  $r = Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"' + $chj + '/.claude/team/chats/aaaa1111.md"}}')
  $nowStamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
  $cfText = [System.IO.File]::ReadAllText($cf)
  Check 'check-caps: an edit of a chat file sets its updated: line to the real UTC time' (($cfText -match "updated: $nowStamp \d\d:\d\dZ") -and ($cfText -notmatch '2099') -and ($cfText -match '## Goal\ntests\n')) $cfText
  $sp = Join-Path $chT 'state.md'
  $spBefore = [System.IO.File]::ReadAllText($sp)
  # a shell command that writes a team file in place: same checks, a stamp, and a reminder to use Edit/Write
  $r = Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"cd /x && sed -i ''9s/.*/- [ ] done/'' .claude/team/state.md"}}')
  Check 'check-caps: a sed -i on state.md reminds to use Edit or Write' (($r.Out -match 'wrote \.claude/team/state\.md through the shell') -and ($r.Out -match 'Edit or Write tool') -and ($r.Out -match 'wrong line')) $r.Out
  Check 'check-caps: the shell write also gets the real updated: time' (([System.IO.File]::ReadAllText($sp)) -match "updated: $nowStamp \d\d:\d\dZ") ([System.IO.File]::ReadAllText($sp))
  $r = Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"grep -n owner .claude/team/state.md > /tmp/out.txt; cat .claude/team/chats/aaaa1111.md"}}')
  Check 'check-caps: a shell command that only reads team files stays quiet' ($r.Out.Trim() -eq '') $r.Out
  $r = Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","tool_name":"PowerShell","tool_input":{"command":"Add-Content .claude\\team\\chats\\aaaa1111.md ''- x''; echo y >> .claude/team/shared/lead-rules.md"}}')
  Check 'check-caps: Add-Content and >> on team files are caught, with each file named once' (($r.Out -match 'chats/aaaa1111\.md') -and ($r.Out -match 'shared/lead-rules\.md') -and (([regex]::Matches($r.Out, 'aaaa1111\.md')).Count -eq 1)) $r.Out
  $swScript = Join-Path $Work 'shell-writes.ps1'
  [System.IO.File]::WriteAllText($swScript, ". '" + (Join-Path $hooks 'crew-common.ps1') + "'`n@(Get-ShellTeamWrites 'mv .claude/team/agent-state/x.md .claude/team/agent-state/_archive/').Count`n@(Get-ShellTeamWrites 'sed -n 1,20p .claude/team/state.md').Count`n@(Get-ShellTeamWrites 'awk ''length>200'' .claude/team/state.md').Count`n@(Get-ShellTeamWrites 'perl -pi -e ''s/a/b/'' .claude/team/routing.md') -join ','`n")
  $sw = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $swScript)
  Check 'Get-ShellTeamWrites: mv to the archive and plain reads are no writes; perl -pi is one' (($sw.Count -eq 4) -and ($sw[0] -eq '0') -and ($sw[1] -eq '0') -and ($sw[2] -eq '0') -and ($sw[3] -eq '.claude/team/routing.md')) ($sw -join ' | ')
  [System.IO.File]::WriteAllText($sp, $spBefore)
  [System.IO.File]::WriteAllText($cf, $cfBefore)
  # a closed chat not seen for 4 days is archived at the next start
  $bInfo.last_seen = (Get-Date).ToUniversalTime().AddDays(-4).ToString('yyyy-MM-ddTHH:mm:ssZ')
  [System.IO.File]::WriteAllText((Join-Path $chT 'chats/bbbb2222.json'), ($bInfo | ConvertTo-Json))
  [void](Chat-Start 'aaaa1111-0000-0000' 'resume')
  Check 'chats: an old closed chat moves to chats/_archive' ((Test-Path (Join-Path $chT 'chats/_archive/bbbb2222.json')) -and -not (Test-Path (Join-Path $chT 'chats/bbbb2222.json')) -and (Test-Path (Join-Path $chT 'chats/cccc3333.json'))) ''
  $r = Chat-Start 'aaaa1111-0000-0000' 'compact'
  Check 'chats: after a compaction the chat file is printed with the board' (($r.Out -match 'chats/aaaa1111\.md \(this chat\)') -and ($r.Out -match 'step 45') -and ($r.Out -match 'shared board')) $r.Out
  $r = Invoke-Script (Join-Path $hooks 'pre-compact.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PreCompact","trigger":"auto","session_id":"aaaa1111-0000-0000"}')
  Check 'chats: pre-compact names the chat file and snapshots it' (($r.Out -match "this chat's file \.claude/team/chats/aaaa1111\.md") -and (@(Get-ChildItem (Join-Path $chT 'snapshots') -Filter 'chat-aaaa1111-*.md').Count -eq 1)) $r.Out
  # chats name their cross-session messaging name; others see it and are told how to wake an idle chat
  [System.IO.File]::WriteAllText((Join-Path $chT 'chats/cccc3333.md'), "# Chat cccc3333`n`nmessaging: docs-writer [c3c3c3]`n`n## Goal`nwriting the user docs`n")
  $r = Chat-Start 'aaaa1111-0000-0000' 'resume'
  Check 'chats: another chat is listed with its messaging name, and SendMessage wakes an idle one' (($r.Out -match 'cccc3333 idle, last seen [^,]+, messaging: docs-writer \[c3c3c3\]') -and ($r.Out -match 'SendMessage to its messaging name')) $r.Out
  Check 'chats: a chat file without a messaging name is told to run ListAgents once' ($r.Out -match "Run ListAgents once") $r.Out

  # routing-check: every subagent the lead starts has its model written down in routing.md
  [System.IO.File]::WriteAllText((Join-Path $chT 'routing.md'), "# r`n`n| Job | Model | Effort | Fallback |`n|---|---|---|---|`n| Small change (``coder``) | sonnet | low | - |`n| Lookups (``scout``) | current | low | - |`n")
  function Route([string]$ti, [string]$extra = '') { return Invoke-Script (Join-Path $hooks 'routing-check.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PreToolUse","tool_name":"Agent"' + $extra + ',"tool_input":' + $ti + '}') }
  $r = Route '{"subagent_type":"coder","prompt":"x"}'
  Check 'routing-check: an Agent call without model is refused and the routing row is named' (($r.Exit -eq 2) -and ($r.Err -match 'pass `model`') -and ($r.Err -match "sonnet for 'Small change")) $r.Err
  $r = Route '{"subagent_type":"coder","model":"sonnet","prompt":"x"}'
  Check 'routing-check: the model of a matching row passes' ($r.Exit -eq 0) $r.Err
  $r = Route '{"subagent_type":"coder","model":"opus","prompt":"x"}'
  Check 'routing-check: a model no row gives the agent is refused with the row to add' (($r.Exit -eq 2) -and ($r.Err -match "no row for 'coder' with model 'opus'") -and ($r.Err -match '\| <job> \(`coder`\) \| opus \|')) $r.Err
  $r = Route '{"subagent_type":"scout","model":"opus","prompt":"x"}'
  Check 'routing-check: a current row accepts the session model' ($r.Exit -eq 0) $r.Err
  $r = Route '{"subagent_type":"tester","model":"sonnet","prompt":"x"}'
  Check 'routing-check: an agent without any row is refused' ($r.Exit -eq 2) $r.Err
  $r = Route '{"subagent_type":"coder","prompt":"x"}' ',"agent_id":"sub9","agent_type":"coder"'
  Check 'routing-check: calls made by a subagent are not checked' ($r.Exit -eq 0) $r.Err
  [System.IO.File]::WriteAllText((Join-Path $chT 'PROJECT.md'), "---`nrouting_check: off`n---`n# P`n")
  $r = Route '{"subagent_type":"coder","prompt":"x"}'
  Check 'routing-check: routing_check: off in PROJECT.md switches it off' ($r.Exit -eq 0) $r.Err
  Remove-Item -LiteralPath (Join-Path $chT 'PROJECT.md')
  $r = Invoke-Script (Join-Path $hooks 'routing-check.ps1') @() ('{"cwd":"' + (ConvertTo-Slash $Work) + '","tool_name":"Agent","tool_input":{"subagent_type":"coder"}}')
  Check 'routing-check: no-op without .claude/team' ($r.Exit -eq 0) $r.Err

  # a normal session gets the lead's instructions (at start and after a compaction); an --agent lead session does not
  New-Item -ItemType Directory -Force -Path (Join-Path $ch '.claude/agents') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $ch '.claude/agents/lead.md'), "---`nname: lead`ndescription: x`n---`nLEAD-BODY-MARKER`n")
  $chSet = Join-Path $ch '.claude/settings.local.json'
  $chSetBefore = if (Test-Path -LiteralPath $chSet) { [System.IO.File]::ReadAllText($chSet) } else { $null }
  if ($chSetBefore -ne $null) { Remove-Item -LiteralPath $chSet }
  $r = Chat-Start 'aaaa1111-0000-0000' 'startup'
  Check 'normal session: session-start points it to the lead file instead of pasting it' (($r.Out -match 'works exactly like `claude --agent lead`') -and ($r.Out -match 'agents[\\/]lead\.md') -and ($r.Out -match 'Read that whole file now') -and ($r.Out -notmatch 'LEAD-BODY-MARKER')) $r.Out
  $sv = Get-Content -Raw -LiteralPath $chSet | ConvertFrom-Json
  Check 'normal session: session-start adds "agent": "lead" to settings.local.json and says so' (($sv.agent -eq 'lead') -and ($r.Out -match 'next session start')) $r.Out
  [System.IO.File]::WriteAllText($chSet, '{ "agent": "other", "x": 1 }')
  $r = Chat-Start 'aaaa1111-0000-0000' 'startup'
  Check 'normal session: an existing "agent" setting is the user''s and stays' (((Get-Content -Raw -LiteralPath $chSet).Trim() -eq '{ "agent": "other", "x": 1 }') -and ($r.Out -notmatch 'set "agent"')) $r.Out
  [System.IO.File]::WriteAllText($chSet, '{ "x": 1 }')
  [System.IO.File]::WriteAllText((Join-Path $chT 'session.json'), '{ "lead_as_main_agent": false }')
  $r = Chat-Start 'aaaa1111-0000-0000' 'startup'
  Check 'normal session: lead_as_main_agent false in session.json opts out' ((Get-Content -Raw -LiteralPath $chSet).Trim() -eq '{ "x": 1 }') $r.Out
  Remove-Item -LiteralPath (Join-Path $chT 'session.json')
  [System.IO.File]::WriteAllText($chSet, "{`n  `"x`": 1`n}")
  $r = Chat-Start 'aaaa1111-0000-0000' 'resume'
  $sv = Get-Content -Raw -LiteralPath $chSet | ConvertFrom-Json
  Check 'normal session: the agent key is inserted and every other key kept' (($sv.agent -eq 'lead') -and ($sv.x -eq 1)) (Get-Content -Raw -LiteralPath $chSet)
  $r = Chat-Start 'aaaa1111-0000-0000' 'compact'
  Check 'normal session: after a compaction it is told to read the lead file again' (($r.Out -match 'read the file again') -and ($r.Out -notmatch 'LEAD-BODY-MARKER')) $r.Out
  $r = Invoke-Script (Join-Path $hooks 'session-start.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"SessionStart","source":"startup","session_id":"aaaa1111-0000-0000","agent_type":"lead"}')
  Check 'normal session: an --agent lead session is not pointed to the file' ($r.Out -notmatch 'Read that whole file') $r.Out
  # no restart after an update: the chat records which lead file it loaded and is told once when it changed
  $lcInfo = Join-Path $chT 'chats/aaaa1111.json'
  $lcj = Get-Content -Raw -LiteralPath $lcInfo | ConvertFrom-Json
  Check 'lead change: session-start records lead_loaded and crew_version' (((Get-Content -Raw -LiteralPath $lcInfo) -match '"lead_loaded":\s*"\d{4}-\d\d-\d\dT') -and ($lcj.crew_version -eq ([System.IO.File]::ReadAllText((Join-Path $Root 'VERSION'))).Trim())) (Get-Content -Raw -LiteralPath $lcInfo)
  function Lc-Hook { return Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"UserPromptSubmit","session_id":"aaaa1111-0000-0000","prompt":"hi"}') }
  $r = Lc-Hook
  Check 'lead change: no notice while the lead file is unchanged' ($r.Out -notmatch 'instructions changed') $r.Out
  $lcFile = Join-Path $ch '.claude/agents/lead.md'
  (Get-Item -LiteralPath $lcFile).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddMinutes(5)
  $r = Lc-Hook
  Check 'lead change: an updated lead file is announced: read it again, no restart' (($r.Out -match 'instructions changed while this chat was open') -and ($r.Out -match 'lead\.md') -and ($r.Out -match 'No restart')) $r.Out
  $r = Lc-Hook
  Check 'lead change: the notice comes once' ($r.Out -notmatch 'instructions changed') $r.Out
  (Get-Item -LiteralPath $lcFile).LastWriteTimeUtc = (Get-Date).ToUniversalTime().AddMinutes(10)
  $r = Ret-Hook ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","tool_name":"Agent","session_id":"aaaa1111-0000-0000","tool_input":{"subagent_type":"general-purpose","description":"[coder] add button"},"tool_response":"done"}')
  Check 'lead change: agent-return announces it too' ($r.Out -match 'instructions changed') $r.Out
  Check 'stand-in: agent-return names a [coder] general-purpose call as coder' ($r.Out -match 'coder \(.{1,8}\[coder\] add button.{1,8}\) returned') $r.Out
  $lcj = Get-Content -Raw -LiteralPath $lcInfo | ConvertFrom-Json
  $h = [ordered]@{}; foreach ($pp in $lcj.PSObject.Properties) { if ($pp.Name -notin 'lead_loaded', 'crew_version') { $h[$pp.Name] = $pp.Value } }
  $h['started'] = (Get-Date).ToUniversalTime().AddMinutes(-60).ToString('yyyy-MM-ddTHH:mm:ssZ')
  [System.IO.File]::WriteAllText($lcInfo, ($h | ConvertTo-Json))
  $r = Lc-Hook
  Check 'lead change: a chat from before 1.2.2 (no lead_loaded) compares with its start time' ($r.Out -match 'instructions changed') $r.Out
  # stand-in routing: "[<name>] ..." on general-purpose is checked against that agent's rows
  $r = Route '{"subagent_type":"general-purpose","model":"sonnet","description":"[coder] add button","prompt":"x"}'
  Check 'stand-in: routing-check accepts the stand-in agent''s row' ($r.Exit -eq 0) $r.Err
  $r = Route '{"subagent_type":"general-purpose","model":"opus","description":"[coder] add button","prompt":"x"}'
  Check 'stand-in: routing-check refuses a model the stand-in agent has no row for' (($r.Exit -eq 2) -and ($r.Err -match "no row for 'coder'")) $r.Err
  # a runaway background command: its output file over 200 MB is named
  $tdBig = Join-Path $env:AGENT_CREW_TASK_DIR 'h1/s1/tasks'
  New-Item -ItemType Directory -Force -Path $tdBig | Out-Null
  $fsBig = [System.IO.File]::Create((Join-Path $tdBig 'loop.output')); $fsBig.SetLength(201MB); $fsBig.Close()
  $r = Lc-Hook
  Check 'big output: state-upkeep names a background output file over 200 MB' (($r.Out -match 'loop\.output \(201 MB\)') -and ($r.Out -match 'TaskStop')) $r.Out
  Remove-Item -LiteralPath (Join-Path $tdBig 'loop.output')
  $r = Lc-Hook
  Check 'big output: quiet once the file is gone' ($r.Out -notmatch 'over 200 MB') $r.Out
  if ($chSetBefore -ne $null) { [System.IO.File]::WriteAllText($chSet, $chSetBefore) } else { Remove-Item -LiteralPath $chSet -ErrorAction SilentlyContinue }
  # the whole session-start message stays under Claude Code's hook output limit, even with a big board and notes
  $spBig = Join-Path $chT 'state.md'; $spBigBefore = [System.IO.File]::ReadAllText($spBig)
  [System.IO.File]::WriteAllText($spBig, ("# State`n" + (('- [ ] ' + ('x' * 190) + "`n") * 60)))
  $r = Chat-Start 'aaaa1111-0000-0000' 'compact'
  Check 'output cap: a compaction message with a huge board stays under 9000 characters and points to the file' (($r.Out.Length -le 9100) -and ($r.Out -match 'read \.claude/team/state\.md now')) ("len " + $r.Out.Length)
  [System.IO.File]::WriteAllText($spBig, $spBigBefore)
  $capOut = & { . (Join-Path $hooks 'crew-common.ps1'); Write-CappedOutput @(('a' * 6000), @{ Text = ('b' * 6000); Short = 'SHORT-B' }, ('c' * 5000)) }
  Check 'output cap: Write-CappedOutput swaps in the pointer, then cuts what still does not fit, with a note' ((($capOut -join "`n").Length -le 9000) -and (($capOut -join "`n") -match 'SHORT-B') -and (($capOut -join "`n") -match 'message cut at 9000')) ("len " + ($capOut -join "`n").Length)
  # strict mode is announced to the lead at start
  [System.IO.File]::WriteAllText((Join-Path $chT 'PROJECT.md'), "---`nstrict_mode: true`n---`n# P`n")
  $r = Chat-Start 'aaaa1111-0000-0000' 'resume'
  Check 'strict mode: session-start tells the lead it only orchestrates' ($r.Out -match 'strict mode is on') $r.Out

  # work clock: 30 minutes of work (gaps over 5 minutes do not count) since the chat file was written -> full reminder
  $wInfoPath = Join-Path $chT 'chats/aaaa1111.json'
  $wChat = Join-Path $chT 'chats/aaaa1111.md'
  function Set-Clock([double]$activeMin, [double]$tickAgoMin, $naggedMin = $null) {
    $j = Get-Content -Raw $wInfoPath | ConvertFrom-Json
    $h = [ordered]@{}; foreach ($pp in $j.PSObject.Properties) { $h[$pp.Name] = $pp.Value }
    $h.active_seconds = [int]($activeMin * 60)
    $h.last_tick = (Get-Date).ToUniversalTime().AddMinutes(-$tickAgoMin).ToString('yyyy-MM-ddTHH:mm:ssZ')
    $h.state_mtime = (Get-Item -LiteralPath $wChat).LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $h.nagged_at = if ($null -ne $naggedMin) { [int]($naggedMin * 60) } else { $null }
    [System.IO.File]::WriteAllText($wInfoPath, ($h | ConvertTo-Json))
  }
  function Edit-Tick() { return Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"PostToolUse","session_id":"aaaa1111-0000-0000","tool_name":"Edit","tool_input":{"file_path":"' + $chj + '/src/x.txt"}}') }
  Set-Clock 28 3
  $r = Edit-Tick
  Check 'work clock: 28 + 3 minutes of work give the full upkeep reminder on an edit' (($r.Out -match 'about 31 minutes of work since your state file was last written') -and ($r.Out -match 'without asking the user')) $r.Out
  $r = Edit-Tick
  Check 'work clock: right after a reminder it does not repeat at once' ($r.Out -notmatch 'minutes of work') $r.Out
  Set-Clock 37 2 31
  $r = Edit-Tick
  Check 'work clock: it repeats after 5 more minutes of work while the file is not written' ($r.Out -match 'about 39 minutes of work') $r.Out
  Set-Clock 28 20
  $r = Edit-Tick
  Check 'work clock: a gap over 5 minutes is idle time and is not counted' ($r.Out -notmatch 'minutes of work') $r.Out
  $after = Get-Content -Raw $wInfoPath | ConvertFrom-Json
  Check 'work clock: ... and the total is kept, not reset' ([int]$after.active_seconds -eq 1680) ($after | ConvertTo-Json -Compress)
  Set-Clock 40 2
  [System.IO.File]::WriteAllText($wChat, "# Chat aaaa1111`n## Goal`ntests`nupdated: now`n")
  $r = Edit-Tick
  $after = Get-Content -Raw $wInfoPath | ConvertFrom-Json
  Check 'work clock: writing the chat file starts the clock again (the lead may update any time)' (($r.Out -notmatch 'minutes of work') -and ([int]$after.active_seconds -eq 0)) $r.Out
  Set-Clock 29 3
  $r = Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() ('{"cwd":"' + $chj + '","hook_event_name":"UserPromptSubmit","session_id":"aaaa1111-0000-0000","prompt":"hi"}')
  Check 'work clock: a prompt is a tick too and keeps the clock fields' ($r.Out -match 'about 32 minutes of work') $r.Out
  [System.IO.File]::WriteAllText((Join-Path $chT 'session.json'), '{ "state_upkeep_minutes": 0 }')
  Set-Clock 50 2
  $r = Edit-Tick
  Check 'work clock: state_upkeep_minutes 0 switches it off' ($r.Out -notmatch 'minutes of work') $r.Out
  Remove-Item -LiteralPath (Join-Path $chT 'session.json')
  Check 'state-upkeep: counter file written and gitignored' ((Test-Path -LiteralPath (Join-Path $suT '.state-upkeep.json')) -and ((Get-Content -Raw (Join-Path $su '.gitignore')) -match '(?m)^\.claude/team/\.state-upkeep\.json\r?$'))
  $quiet = $true
  foreach ($i in 6..9) { $r = Up-Hook 's1'; if (Is-Full $r) { $quiet = $false } }
  $r = Up-Hook 's1'
  Check 'state-upkeep: silent on prompts 6-9, again on prompt 10' ($quiet -and ($r.Out -match 'UserPromptSubmit'))
  $r = Up-Hook 's2'
  Check 'state-upkeep: another session has its own counter' (-not (Is-Full $r))
  # at most 20 sessions are kept (the newest)
  $many = [ordered]@{}
  foreach ($i in 1..25) { $many["old$i"] = [ordered]@{ n = 1; t = ('2026-01-{0:00}T00:00:00Z' -f $i) } }
  [System.IO.File]::WriteAllText((Join-Path $suT '.state-upkeep.json'), ([ordered]@{ sessions = $many } | ConvertTo-Json -Depth 4))
  $r = Up-Hook 'fresh'
  $kept = @((Get-Content -Raw (Join-Path $suT '.state-upkeep.json') | ConvertFrom-Json).sessions.PSObject.Properties)
  Check 'state-upkeep: keeps at most 20 sessions, the newest, including the current one' (($kept.Count -eq 20) -and (@($kept | Where-Object { $_.Name -eq 'fresh' }).Count -eq 1) -and (@($kept | Where-Object { $_.Name -eq 'old1' }).Count -eq 0) -and (@($kept | Where-Object { $_.Name -eq 'old25' }).Count -eq 1))
  # session.json state_upkeep_every: 2 = every second prompt, 0 = off, junk = default 5
  [System.IO.File]::WriteAllText((Join-Path $suT 'session.json'), '{ "state_upkeep_every": 2 }')
  $r1 = Up-Hook 'e2'; $r2 = Up-Hook 'e2'
  Check 'state-upkeep: state_upkeep_every 2 reminds on the second prompt' ((-not (Is-Full $r1)) -and ($r2.Out -match 'every 2'))
  [System.IO.File]::WriteAllText((Join-Path $suT 'session.json'), '{ "state_upkeep_every": 0 }')
  $r = Up-Hook 'e0'; $r = Up-Hook 'e0'
  Check 'state-upkeep: state_upkeep_every 0 switches it off' ($r.Out.Trim() -eq '')
  [System.IO.File]::WriteAllText((Join-Path $suT 'session.json'), '{ "state_upkeep_every": "often" }')
  $r1 = Up-Hook 'ej'; $r2 = Up-Hook 'ej'
  Check 'state-upkeep: an unusable state_upkeep_every falls back to 5' ((-not (Is-Full $r1)) -and (-not (Is-Full $r2)))
  Remove-Item -LiteralPath (Join-Path $suT 'session.json')
  $r = Up-Hook 'x' (ConvertTo-Slash $Work)
  Check 'state-upkeep without .claude/team is silent' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq ''))
  $r = Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() 'not json'
  Check 'state-upkeep: garbage on stdin fails open' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq ''))
  # many flagged items: the text still fits
  foreach ($i in 1..30) { $d = Join-Path $su ".claude/agent-memory/agent-with-a-long-name-$i"; New-Item -ItemType Directory -Force -Path $d | Out-Null; [System.IO.File]::WriteAllText((Join-Path $d 'MEMORY.md'), (($bigLines -join "`n") + "`n")) }
  foreach ($i in 1..30) { $f = Join-Path $suT "agent-state/coder-idle-agent-$i.md"; [System.IO.File]::WriteAllText($f, 'x'); (Get-Item -LiteralPath $f).LastWriteTime = (Get-Date).AddDays(-3) }
  $r1 = Up-Hook 'many'; $r2 = Up-Hook 'many'; $r3 = Up-Hook 'many'; $r4 = Up-Hook 'many'; $r5 = Up-Hook 'many'
  $uj = $null; try { $uj = $r5.Out | ConvertFrom-Json } catch { }
  $uc = if ($uj) { [string]$uj.hookSpecificOutput.additionalContext } else { '' }
  Check 'state-upkeep: dozens of flagged items are cut to "+N more" and the text stays under 3000 characters' (($uc.Length -gt 0) -and ($uc.Length -le 3000) -and ($uc -match '\+\d+ more') -and ($uc -match 'ONE short line')) "$($uc.Length)"
  [System.IO.File]::WriteAllText((Join-Path $suT 'state-history.md'), "old lines`n")
  $r1 = Up-Hook 'arch'; $r2 = Up-Hook 'arch'; $r3 = Up-Hook 'arch'; $r4 = Up-Hook 'arch'; $r5 = Up-Hook 'arch'
  Check 'state-upkeep: an existing state-*.md next to state.md is named as the archive' ($r5.Out -match '\(state-history\.md\)') $r5.Out
  # check-team warns about memories over the caps
  $ctm = Join-Path $Work 'ctmem'
  Copy-Item -LiteralPath (Join-Path $Fixtures 'team-ok') -Destination $ctm -Recurse
  New-Item -ItemType Directory -Force -Path (Join-Path $ctm '.claude/agent-memory/big'), (Join-Path $ctm '.claude/agent-memory/small') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $ctm '.claude/agent-memory/big/MEMORY.md'), (($bigLines -join "`n") + "`n"))
  [System.IO.File]::WriteAllText((Join-Path $ctm '.claude/agent-memory/small/MEMORY.md'), "- rule`n")
  $r = Invoke-Check @('-Project', $ctm)
  Check 'check-team: warns about an agent memory over 60 lines, not about a small one' (($r.Exit -eq 0) -and ($r.Out -match 'WARN: agent memory big: 70 lines') -and ($r.Out -notmatch 'agent memory small')) $r.Out

  # session-start applies .claude/team/session.json to the project settings.local.json (user dirs are faked).
  $cwp = Join-Path $Work 'cwhook'
  $cwFake = Join-Path $Work 'cwhookhome'
  Copy-Item -Recurse -LiteralPath $ok -Destination $cwp
  New-Item -ItemType Directory -Force -Path (Join-Path $cwFake '.claude') | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $cwp '.claude\team\.last-retro'), (Get-Date).ToString('o'))
  $cwSj = Join-Path $cwp '.claude\team\session.json'
  $cwSet = Join-Path $cwp '.claude\settings.local.json'
  $cwSaved = @{ H = $env:HOME; U = $env:USERPROFILE; C = $env:CLAUDE_CONFIG_DIR }
  $env:HOME = $cwFake; $env:USERPROFILE = $cwFake; $env:CLAUDE_CONFIG_DIR = $null
  try {
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: no session.json, nothing printed and no settings file' (($r.Out.Trim() -eq '') -and -not (Test-Path -LiteralPath $cwSet)) $r.Out
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 220000, "reason": "long design talks" }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $v = (Get-Content -Raw -LiteralPath $cwSet | ConvertFrom-Json)
    Check 'compact window: creates settings.local.json with only the key and says so' (($v.autoCompactWindow -eq 220000) -and (@($v.PSObject.Properties).Count -eq 1) -and ($r.Out -match 'set to 220000') -and ($r.Out -match 'long design talks') -and ($r.Out -match 'next session')) $r.Out
    $stamp = (Get-Item -LiteralPath $cwSet).LastWriteTimeUtc
    Start-Sleep -Milliseconds 1100
    $r = Start-Hook 'resume' (ConvertTo-Slash $cwp)
    Check 'compact window: unchanged value prints nothing and does not rewrite the file' (($r.Out.Trim() -eq '') -and ((Get-Item -LiteralPath $cwSet).LastWriteTimeUtc -eq $stamp)) $r.Out
    [System.IO.File]::WriteAllText($cwSet, '{ "agent": "lead", "idleCompaction": true, "permissions": { "allow": ["Bash(ls)"] }, "autoCompactWindow": 350000 }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $v = (Get-Content -Raw -LiteralPath $cwSet | ConvertFrom-Json)
    Check 'compact window: changes only its key and keeps every other one' (($v.autoCompactWindow -eq 220000) -and ($v.agent -eq 'lead') -and ($v.idleCompaction -eq $true) -and ($v.permissions.allow[0] -eq 'Bash(ls)') -and ($r.Out -match 'set to 220000')) $r.Out
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 50000 }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $v = (Get-Content -Raw -LiteralPath $cwSet | ConvertFrom-Json)
    Check 'compact window: clamps to the minimum and says so' (($v.autoCompactWindow -eq 100000) -and ($r.Out -match 'raised to the minimum')) $r.Out
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 1000000 }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $v = (Get-Content -Raw -LiteralPath $cwSet | ConvertFrom-Json)
    Check 'compact window: 1000000 is written as is (no upper bound)' (($v.autoCompactWindow -eq 1000000) -and ($r.Out -notmatch 'minimum')) $r.Out
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 220000 }')
    [System.IO.File]::WriteAllText($cwSet, '{ not json')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: an unreadable settings.local.json is left untouched with a warning' (($r.Out -match 'not plain valid JSON') -and ((Get-Content -Raw -LiteralPath $cwSet).Trim() -eq '{ not json')) $r.Out
    [System.IO.File]::WriteAllText($cwSet, '{ "agent": "lead" }')
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": "big" }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: invalid session.json leaves settings untouched and warns' (($r.Out -match 'session\.json is unusable') -and ((Get-Content -Raw -LiteralPath $cwSet).Trim() -eq '{ "agent": "lead" }')) $r.Out
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 220000 }')
    [System.IO.File]::WriteAllText((Join-Path $cwFake '.claude\settings.json'), '{ "modelSettings": { "opus": { "autoCompactWindow": 300000 } } }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: a user modelSettings value wins, settings untouched, warned' (($r.Out -match 'That value wins') -and ($r.Out -match 'modelSettings\.opus') -and ((Get-Content -Raw -LiteralPath $cwSet).Trim() -eq '{ "agent": "lead" }')) $r.Out
    Remove-Item -LiteralPath (Join-Path $cwFake '.claude\settings.json')
    $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW = '120000'
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Remove-Item Env:\CLAUDE_CODE_AUTO_COMPACT_WINDOW
    Check 'compact window: the environment variable wins, settings untouched, warned' (($r.Out -match 'That value wins') -and ($r.Out -match 'CLAUDE_CODE_AUTO_COMPACT_WINDOW') -and ((Get-Content -Raw -LiteralPath $cwSet).Trim() -eq '{ "agent": "lead" }')) $r.Out
    # --- formatting is preserved, byte for byte except the value ---
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $odd = "{`n  `"agent`": `"lead`",`n  `"note`": `"a < b > c & d 'e' é 2026-10-18T10:00:00Z /* not a comment */`",`n  `"when`": `"2026-10-18`",`n  `"autoCompactWindow`": 350000`n}`n"
    [System.IO.File]::WriteAllText($cwSet, $odd, $utf8)
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $after = [System.IO.File]::ReadAllText($cwSet, $utf8)
    Check 'compact window: replacing a value leaves every other byte alone (< > & quote, escapes, dates)' (($after -ceq $odd.Replace('350000', '220000')) -and ($r.Out -match 'set to 220000')) $after
    $odd2 = "{ `"permissions`": { `"allow`": [`"Bash(ls)`"] }, `"note`": `"x < y & 'z'`", `"nested`": { `"autoCompactWindow`": 1 } }"
    [System.IO.File]::WriteAllText($cwSet, $odd2, $utf8)
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $after = [System.IO.File]::ReadAllText($cwSet, $utf8)
    Check 'compact window: a missing key is inserted after the brace, a nested key of the same name is ignored' (($after -ceq $odd2.Replace('{ "permissions"', '{ "autoCompactWindow": 220000, "permissions"')) -and (($after | ConvertFrom-Json).nested.autoCompactWindow -eq 1)) $after
    $com = "{`n  // keep me`n  `"agent`": `"lead`" /* x */`n}`n"
    [System.IO.File]::WriteAllText($cwSet, $com, $utf8)
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: a settings file with comments is untouched, with a warning' (([System.IO.File]::ReadAllText($cwSet, $utf8) -ceq $com) -and ($r.Out -match 'not plain valid JSON')) $r.Out
    Check 'compact window: no .tmp or .bak files are left behind' (@(Get-ChildItem -LiteralPath (Join-Path $cwp '.claude') | Where-Object { $_.Name -match '.(tmp|bak)$' }).Count -eq 0)
    # --- two processes writing at once ---
    [System.IO.File]::WriteAllText($cwSet, "{`n  `"agent`": `"lead`"`n}`n", $utf8)
    $procs = @()
    foreach ($n in 1..2) {
      $psi = New-Object System.Diagnostics.ProcessStartInfo
      $psi.FileName = $PsExe
      $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $hooks 'session-start.ps1') + '"'
      $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true
      $p = [System.Diagnostics.Process]::Start($psi)
      $p.StandardInput.Write('{"cwd":"' + (ConvertTo-Slash $cwp) + '","source":"startup"}'); $p.StandardInput.Close()
      $procs += $p
    }
    foreach ($p in $procs) { $null = $p.StandardOutput.ReadToEnd(); $p.WaitForExit() }
    $v = $null; try { $v = ([System.IO.File]::ReadAllText($cwSet, $utf8) | ConvertFrom-Json) } catch { }
    Check 'compact window: two session starts at once leave valid JSON with the value and no temp files' (($v -and ($v.autoCompactWindow -eq 220000) -and ($v.agent -eq 'lead')) -and (@(Get-ChildItem -LiteralPath (Join-Path $cwp '.claude') | Where-Object { $_.Name -match '.(tmp|bak)$' }).Count -eq 0)) ([System.IO.File]::ReadAllText($cwSet, $utf8))
    # --- overrides in env blocks and managed settings ---
    $same = [System.IO.File]::ReadAllText($cwSet, $utf8)
    [System.IO.File]::WriteAllText((Join-Path $cwFake '.claude\settings.json'), '{ "env": { "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "130000" } }')
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 180000 }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: CLAUDE_CODE_AUTO_COMPACT_WINDOW in an env block wins and is named' (($r.Out -match 'That value wins') -and ($r.Out -match 'env block of') -and ([System.IO.File]::ReadAllText($cwSet, $utf8) -ceq $same)) $r.Out
    [System.IO.File]::WriteAllText((Join-Path $cwFake '.claude\settings.json'), '{ "autoCompactWindow": 111000 }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Check 'compact window: a user top-level key does not win over the project local value' (($r.Out -match 'set to 180000') -and ((Get-Content -Raw -LiteralPath $cwSet | ConvertFrom-Json).autoCompactWindow -eq 180000)) $r.Out
    Remove-Item -LiteralPath (Join-Path $cwFake '.claude\settings.json')
    $mgd = Join-Path $Work 'managed-hook.json'
    [System.IO.File]::WriteAllText($mgd, '{ "autoCompactWindow": 123000 }')
    $env:AGENT_CREW_MANAGED_SETTINGS = $mgd
    [System.IO.File]::WriteAllText($cwSj, '{ "lead_compact_window": 190000 }')
    $same = [System.IO.File]::ReadAllText($cwSet, $utf8)
    $r = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    Remove-Item Env:\AGENT_CREW_MANAGED_SETTINGS
    Check 'compact window: managed settings win and are named' (($r.Out -match 'That value wins') -and ($r.Out -match 'managed settings') -and ([System.IO.File]::ReadAllText($cwSet, $utf8) -ceq $same)) $r.Out
    # --- .gitignore ---
    Check 'compact window: no .gitignore is created outside a git work tree' (-not (Test-Path -LiteralPath (Join-Path $cwp '.gitignore')))
    New-Item -ItemType Directory -Force -Path (Join-Path $cwp '.git') | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $cwp '.gitignore'), "node_modules/")
    $null = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $null = Start-Hook 'startup' (ConvertTo-Slash $cwp)
    $gi = [System.IO.File]::ReadAllText((Join-Path $cwp '.gitignore'))
    Check 'compact window: session.json is added to .gitignore once' (($gi -ceq "node_modules/`n.claude/team/session.json`n")) $gi
    $r = Start-Hook 'compact' (ConvertTo-Slash $cwp)
    Check 'compact window: not applied on the compact source' (-not ($r.Out -match 'compact window')) $r.Out
    # --- subagent windows: session.json agent_compact_windows -> project agent front matter ---
    $acp = Join-Path $Work 'acwhook'
    Copy-Item -Recurse -LiteralPath $ok -Destination $acp
    [System.IO.File]::WriteAllText((Join-Path $acp '.claude\team\.last-retro'), (Get-Date).ToString('o'))
    New-Item -ItemType Directory -Force -Path (Join-Path $acp '.claude\agents') | Out-Null
    $acA = Join-Path $acp '.claude\agents\worker.md'
    $acB = Join-Path $acp '.claude\agents\helper.md'
    $acOrigA = "---`r`nname: worker`r`ndescription: x < y & 'z'`r`nmodel: sonnet`r`n---`r`n`r`nBody line.`r`nautoCompactWindow: 5 in the body stays`r`n"
    $acOrigB = "---`nname: helper`nautoCompactWindow: 300000`nmodel: haiku`n---`nBody.`n"
    [System.IO.File]::WriteAllText($acA, $acOrigA, $utf8)
    [System.IO.File]::WriteAllText($acB, $acOrigB, $utf8)
    $acSj = Join-Path $acp '.claude\team\session.json'
    [System.IO.File]::WriteAllText($acSj, '{ "lead_compact_window": 200000, "agent_compact_windows": { "worker": 180000, "helper": 120000, "ghost": 150000 } }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $acp)
    $a1 = [System.IO.File]::ReadAllText($acA, $utf8); $b1 = [System.IO.File]::ReadAllText($acB, $utf8)
    Check 'agent windows: inserted before the closing --- with the file''s line ending, body untouched' ($a1 -ceq $acOrigA.Replace("model: sonnet`r`n---", "model: sonnet`r`nautoCompactWindow: 180000`r`n---")) $a1
    Check 'agent windows: an existing line is replaced in place' ($b1 -ceq $acOrigB.Replace('autoCompactWindow: 300000', 'autoCompactWindow: 120000')) $b1
    Check 'agent windows: says what it set and names agents without a project file' (($r.Out -match 'worker 180000') -and ($r.Out -match 'helper 120000') -and ($r.Out -match 'without a project file \(ghost\)')) $r.Out
    $stampA = (Get-Item -LiteralPath $acA).LastWriteTimeUtc
    Start-Sleep -Milliseconds 1100
    $r = Start-Hook 'resume' (ConvertTo-Slash $acp)
    Check 'agent windows: unchanged values are not rewritten or reported again' ((-not ($r.Out -match 'subagent compact windows set')) -and ((Get-Item -LiteralPath $acA).LastWriteTimeUtc -eq $stampA)) $r.Out
    [System.IO.File]::WriteAllText($acSj, '{ "lead_compact_window": 200000, "agent_compact_windows": { "worker": 50000, "helper": "big", "../x": 150000 } }')
    $r = Start-Hook 'startup' (ConvertTo-Slash $acp)
    Check 'agent windows: raises to the minimum, rejects non-numbers and bad names' (([System.IO.File]::ReadAllText($acA, $utf8) -match 'autoCompactWindow: 100000') -and ($r.Out -match 'raised to the minimum') -and ($r.Out -match 'helper must be a number') -and ($r.Out -match 'not valid') -and ([System.IO.File]::ReadAllText($acB, $utf8) -match 'autoCompactWindow: 120000')) $r.Out
    [System.IO.File]::WriteAllText($acSj, '{ "lead_compact_window": 200000, "agent_compact_windows": { "worker": 160000 } }')
    $c = Invoke-Check @('-Project', $acp)
    Check 'agent windows: check-team reports a project file that is not yet synced' ($c.Out -match 'worker 160000 but \.claude/agents/worker\.md has 100000') $c.Out
    $env:CLAUDE_CODE_AUTO_COMPACT_WINDOW = '150000'
    $r = Start-Hook 'startup' (ConvertTo-Slash $acp)
    Remove-Item Env:\CLAUDE_CODE_AUTO_COMPACT_WINDOW
    Check 'agent windows: still written, and the env override is named' (($r.Out -match 'agent_compact_windows has no effect') -and ([System.IO.File]::ReadAllText($acA, $utf8) -match 'autoCompactWindow: 160000')) $r.Out
    $c = Invoke-Check @('-Project', $acp)
    Check 'agent windows: check-team is quiet once synced' (-not ($c.Out -match 'agent_compact_windows|agents/worker')) $c.Out
    Check 'agent windows: no .tmp or .bak files are left behind' (@(Get-ChildItem -LiteralPath (Join-Path $acp '.claude\agents') | Where-Object { $_.Name -match '.(tmp|bak)$' }).Count -eq 0)
  } finally {
    $env:HOME = $cwSaved.H; $env:USERPROFILE = $cwSaved.U; $env:CLAUDE_CONFIG_DIR = $cwSaved.C
  }

  }
  if (Test-Part 4) {
  # shell-guard: a Python with nothing to run is denied (it loops in a background shell and fills the disk)
  $sgHook = Join-Path $hooks 'shell-guard.ps1'
  $sgUser = Join-Path $Work 'sg-user'
  New-Item -ItemType Directory -Force -Path (Join-Path $sgUser 'team') | Out-Null
  $sgSaved = $env:AGENT_CREW_USER_DIR; $env:AGENT_CREW_USER_DIR = $sgUser
  function Sg([string]$cmd) { return Invoke-Script $sgHook @() (@{ tool_name = 'Bash'; cwd = 'C:/x'; tool_input = @{ command = $cmd } } | ConvertTo-Json -Compress) }
  $r = Sg "cd /z/p; python - <<'E'`nE`ngrep -n x f"
  Check 'shell-guard: an empty here-document into python is denied with the reason' (($r.Exit -eq 2) -and ($r.Err -match 'here-document is empty') -and ($r.Err -match 'shell_guard: off')) $r.Err
  Check 'shell-guard: a bare python, python -, python3 -u and py are denied' (((Sg 'python').Exit -eq 2) -and ((Sg 'cd x && python -').Exit -eq 2) -and ((Sg 'python3 -u').Exit -eq 2) -and ((Sg 'py').Exit -eq 2) -and ((Sg "ls`npython`nls").Exit -eq 2))
  Check 'shell-guard: python with a script, -c, -m, a pipe, a file or a here-document body is allowed' (((Sg "python - <<'E'`nprint(1)`nE").Exit -eq 0) -and ((Sg 'cat a.py | python -').Exit -eq 0) -and ((Sg 'python - < a.py').Exit -eq 0) -and ((Sg 'python x.py').Exit -eq 0) -and ((Sg 'python -c "print(1)"').Exit -eq 0) -and ((Sg 'python -m pip list').Exit -eq 0) -and ((Sg 'python --version').Exit -eq 0) -and ((Sg 'echo python is fine').Exit -eq 0) -and ((Sg 'pytest -q').Exit -eq 0))
  $sgOk = @('python -V', "apt-get install -y \`n  python3", "cat > notes.txt <<'EOF'`npython`nEOF", "cat a.py |`npython3 -", "python run.py <<EOF`nEOF", "git commit -m 'about`npython`nhere'", "echo 'a << b'; ls")
  $sgBad = @($sgOk | Where-Object { (Sg $_).Exit -ne 0 })
  Check 'shell-guard: -V, a continued line, data that says python, a pipe over two lines and a script with empty input are allowed' ($sgBad.Count -eq 0) ($sgBad -join ' /// ')
  $sgMiss = @("cat > n.txt <<'EOF'`nhello`nEOF`npython", "timeout 60 python - <<'E'`nE", "python -u - <<-E`n`tE", '"C:/Python/python.exe" -', "echo 'a'`npython`necho 'b'" | Where-Object { (Sg $_).Exit -ne 2 })
  Check 'shell-guard: a bare python after a here-document, behind timeout, with <<-, by quoted path or between quoted words is denied' ($sgMiss.Count -eq 0) ($sgMiss -join ' /// ')
  $r = Invoke-Script $sgHook @() (@{ tool_name = 'PowerShell'; tool_input = @{ command = "`$t = @'`npython`n'@`nls" } } | ConvertTo-Json -Compress)
  Check 'shell-guard: a PowerShell here-string that says python is allowed' ($r.Exit -eq 0) $r.Err
  Check 'shell-guard: invalid or empty stdin fails open' (((Invoke-Script $sgHook @() 'not json').Exit -eq 0) -and ((Invoke-Script $sgHook @() '').Exit -eq 0))
  [System.IO.File]::WriteAllText((Join-Path $sgUser 'team/USER.md'), "---`nshell_guard: off`n---`n")
  Check 'shell-guard: shell_guard: off in USER.md allows it' ((Sg 'python').Exit -eq 0)
  $env:AGENT_CREW_USER_DIR = $sgSaved

  # no-session-links: hermetic (user folder faked, message files in the work folder)
  $nslHook = Join-Path $hooks 'no-session-links.ps1'
  $nslUser = Join-Path $Work 'nsl-user'
  New-Item -ItemType Directory -Path "$nslUser\team" -Force | Out-Null
  $nslDir = Join-Path $Work 'nsl-files'
  New-Item -ItemType Directory -Path $nslDir -Force | Out-Null
  $trailer = 'Claude-' + 'Session: https://claude.ai/code/' + 'session_abc'
  [System.IO.File]::WriteAllText("$nslDir\bad.txt", "Fix`n`n$trailer`n")
  [System.IO.File]::WriteAllText("$nslDir\good.txt", "Fix`n`nCo-Authored-By: someone`n")
  function Nsl([string]$Command, [string]$Tool = 'Bash') {
    $env:AGENT_CREW_USER_DIR = $nslUser
    $json = @{ cwd = (ConvertTo-Slash $nslDir); hook_event_name = 'PreToolUse'; tool_name = $Tool; tool_input = @{ command = $Command } } | ConvertTo-Json -Compress
    $r = Invoke-Script $nslHook @() $json
    Remove-Item Env:\AGENT_CREW_USER_DIR -ErrorAction SilentlyContinue
    return $r
  }
  $r = Nsl "git commit -m 'Fix`n`n$trailer'"
  Check 'no-session-links: a trailer in -m is denied with a message' (($r.Exit -eq 2) -and ($r.Err -match 'session link') -and ($r.Err -match 'allow_session_links')) $r.Err
  Check 'no-session-links: a session URL in a PR body is denied (PowerShell too)' ((Nsl 'gh pr create --body "see https://claude.ai/code/session_x"' 'PowerShell').Exit -eq 2)
  Check 'no-session-links: a clean commit is allowed' ((Nsl "git commit -m 'Fix thing'").Exit -eq 0)
  Check 'no-session-links: the claude.com/claude-code footer is allowed' ((Nsl 'gh pr create --body "Generated with [Claude Code](https://claude.com/claude-code)"').Exit -eq 0)
  $r = Nsl 'git commit -F bad.txt'
  Check 'no-session-links: a trailer in a -F file (relative to cwd) is denied' (($r.Exit -eq 2) -and ($r.Err -match 'bad\.txt')) $r.Err
  Check 'no-session-links: other forms are denied: git -C, cd && git, git -c, gh -R, tag, notes, commit-tree' (((Nsl "git -C ../x commit -m '$trailer'").Exit -eq 2) -and ((Nsl "cd x && git commit -m '$trailer'").Exit -eq 2) -and ((Nsl "git -c user.name=a commit -m '$trailer'").Exit -eq 2) -and ((Nsl "gh -R o/r pr create --body '$trailer'").Exit -eq 2) -and ((Nsl "ls; gh issue comment 4 -b '$trailer'").Exit -eq 2) -and ((Nsl "git tag -a v1 -m '$trailer'").Exit -eq 2) -and ((Nsl "git notes add -m '$trailer'").Exit -eq 2) -and ((Nsl "git commit-tree HEAD^{tree} -m '$trailer'").Exit -eq 2))
  Check 'no-session-links: a non-message command that merely contains the text is ignored' (((Nsl "echo '$trailer'").Exit -eq 0) -and ((Nsl "git log --grep='$trailer'").Exit -eq 0))
  Check 'no-session-links: --body-file and --file with a bad file are denied' (((Nsl 'gh pr edit 3 --body-file bad.txt').Exit -eq 2) -and ((Nsl 'git commit --file=bad.txt').Exit -eq 2))
  Check 'no-session-links: a clean file, a missing file and stdin (-F -) are allowed' (((Nsl 'git commit -F good.txt').Exit -eq 0) -and ((Nsl 'git commit -F nope.txt').Exit -eq 0) -and ((Nsl 'git commit -F -').Exit -eq 0))
  Check 'no-session-links: invalid or empty stdin fails open' (((Invoke-Script $nslHook @() 'not json').Exit -eq 0) -and ((Invoke-Script $nslHook @() '').Exit -eq 0))
  [System.IO.File]::WriteAllText("$nslUser\team\USER.md", "---`nallow_session_links: true`n---`nbody`n")
  Check 'no-session-links: allow_session_links: true in USER.md allows it' ((Nsl 'git commit -F bad.txt').Exit -eq 0)
  [System.IO.File]::WriteAllText("$nslUser\team\USER.md", "---`nallow_session_links: false`n---`n")
  Check 'no-session-links: allow_session_links: false still denies' ((Nsl 'git commit -F bad.txt').Exit -eq 2)

  # ram-guard: free memory is faked with AGENT_CREW_FREE_MB, the user's Claude folder with AGENT_CREW_USER_DIR
  # and the temp folder (warn-once markers) is redirected, so nothing here reads the real ~/.claude.
  $ramUser = Join-Path $Work 'ram-user'
  $ramTemp = Join-Path $Work 'ram-temp'
  New-Item -ItemType Directory -Force -Path (Join-Path $ramUser 'team'), $ramTemp | Out-Null
  $ramUserFile = Join-Path $ramUser 'team\ram-guard.json'
  $ramProjFile = Join-Path $proj '.claude\team\ram-guard.json'
  $ramHook = Join-Path $hooks 'ram-guard.ps1'
  $savedEnv = @{}
  foreach ($n in 'AGENT_CREW_FREE_MB', 'AGENT_CREW_USER_DIR', 'TEMP', 'TMP') { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }
  function Ram($tool, $command, $free, $cwd = $Work) {
    [Environment]::SetEnvironmentVariable('AGENT_CREW_FREE_MB', $free)
    [Environment]::SetEnvironmentVariable('AGENT_CREW_USER_DIR', $ramUser)
    [Environment]::SetEnvironmentVariable('TEMP', $ramTemp)
    [Environment]::SetEnvironmentVariable('TMP', $ramTemp)
    $json = @{ cwd = (ConvertTo-Slash $cwd); hook_event_name = 'PreToolUse'; tool_name = $tool; tool_input = @{ command = $command; prompt = 'do it' } } | ConvertTo-Json -Compress
    return Invoke-Script $ramHook @() $json
  }
  function Clear-RamState {
    Remove-Item -LiteralPath $ramUserFile, $ramProjFile -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $ramTemp -Force | Remove-Item -Force
  }
  try {
    $r = Ram 'Agent' '' '100'
    Check 'ram-guard: Agent spawn with 100 MB free is blocked (exit 2)' ($r.Exit -eq 2) "$($r.Exit) $($r.Err)"
    Check '... message names free MB, needed MB and the kind' ($r.Err -match "free RAM 100 MB < needed 1500 MB for 'agent-spawn'") $r.Err
    Check '... message says wait, no retry loop, tell the user' (($r.Err -match 'wait') -and ($r.Err -match 'not retry in a loop') -and ($r.Err -match 'tell the user')) $r.Err
    Check '... and says it never kills anything' ($r.Err -match 'never kills') $r.Err
    Check 'ram-guard: a Task spawn is guarded too' ((Ram 'Task' '' '100').Exit -eq 2)
    $r = Ram 'Agent' '' '5000'
    Check 'ram-guard: Agent spawn with 5000 MB free is allowed and silent' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq '') -and ($r.Err.Trim() -eq '')) "$($r.Out) $($r.Err)"
    Check 'ram-guard: free memory exactly at the threshold is allowed' ((Ram 'Agent' '' '1500').Exit -eq 0)
    Check 'ram-guard: free memory just below the threshold is blocked' ((Ram 'Agent' '' '1499.9').Exit -eq 2)
    Check 'ram-guard: an ordinary command is never blocked, even with 1 MB free' ((Ram 'Bash' 'ls -la' '1').Exit -eq 0)
    Check 'ram-guard: other tools are never blocked' ((Ram 'Read' '' '1').Exit -eq 0)
    $r = Ram 'Bash' 'claude -p "summarise this"' '2000'
    Check 'ram-guard: headless claude (Bash) needs 2500 MB and is blocked at 2000' (($r.Exit -eq 2) -and ($r.Err -match "needed 2500 MB for 'claude-headless'")) $r.Err
    Check '... and is allowed at 3000' ((Ram 'Bash' 'claude -p "summarise this"' '3000').Exit -eq 0)
    Check 'ram-guard: headless claude through PowerShell and with --print is blocked' ((Ram 'PowerShell' 'cd x; claude.exe --model sonnet --print hi' '2000').Exit -eq 2)
    foreach ($cmd in 'claude -p "x"', 'cd a && claude --print', 'FOO=1 claude -p x', 'echo hi | claude -p', 'x=$(claude -p y)', "cd a`nclaude -p z", '/usr/local/bin/claude -p q', 'ls; claude --model sonnet -p hi', 'claude.exe -p hi') {
      Check "ram-guard: true positive blocked: $($cmd -replace "`n", '\n')" ((Ram 'Bash' $cmd '2000').Exit -eq 2)
    }
    foreach ($cmd in 'git commit -m "document claude -p"', 'echo claude -p', "grep -r 'claude -p' docs", 'bash -c "claude -p hi"', 'claude doctor; echo -p', 'cat claude -p.txt', 'echo hi > claude -p', 'my-claude -p x', 'ls claude.md --print') {
      Check "ram-guard: false positive not blocked: $cmd" ((Ram 'Bash' $cmd '1').Exit -eq 0)
    }
    Check 'ram-guard: interactive claude and other claude subcommands are not matched' (((Ram 'Bash' 'claude' '1').Exit -eq 0) -and ((Ram 'Bash' 'claude doctor' '1').Exit -eq 0) -and ((Ram 'Bash' 'echo not-claude -p' '1').Exit -eq 0))
    Check 'ram-guard: invalid or empty stdin never blocks' (((Invoke-Script $ramHook @() 'not json').Exit -eq 0) -and ((Invoke-Script $ramHook @() '').Exit -eq 0))

    # memory that cannot be read: allow, warn once
    Clear-RamState
    $r = Ram 'Agent' '' 'unreadable'
    Check 'ram-guard: unreadable memory allows the call and warns via additionalContext' (($r.Exit -eq 0) -and ($r.Out -match 'additionalContext') -and ($r.Out -match 'could not be read')) $r.Out
    $r = Ram 'Agent' '' 'unreadable'
    Check '... and warns only once' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq '')) $r.Out
    Check '... a command that matches nothing never needs the memory (no warning)' ((Ram 'Bash' 'ls' 'unreadable').Out.Trim() -eq '')

    # the real memory reading of this platform (no fake value): a tiny and an absurd threshold
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "agent-spawn": { "min_free_mb": 1 } } }')
    $r = Ram 'Agent' '' ''
    Check 'ram-guard: real free memory is read (needing 1 MB passes, no warning)' (($r.Exit -eq 0) -and ($r.Out.Trim() -eq '')) "$($r.Out) $($r.Err)"
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "agent-spawn": { "min_free_mb": 99999999 } } }')
    $r = Ram 'Agent' '' ''
    Check '... and needing 99999999 MB blocks, naming a plausible free amount' (($r.Exit -eq 2) -and ($r.Err -match 'free RAM [1-9]\d* MB < needed 99999999 MB')) $r.Err

    # user override
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "agent-spawn": { "min_free_mb": 200 } } }')
    Check 'ram-guard: user override lowers the Agent threshold (300 MB passes)' ((Ram 'Agent' '' '300').Exit -eq 0)
    $r = Ram 'Agent' '' '100'
    Check '... and 100 MB is blocked with the user number' (($r.Exit -eq 2) -and ($r.Err -match 'needed 200 MB')) $r.Err
    Check '... kinds the user file does not mention keep their shipped values' ((Ram 'Bash' 'claude -p x' '2000').Exit -eq 2)

    # project override: it may add kinds and RAISE thresholds, nothing else
    [System.IO.File]::WriteAllText($ramProjFile, '{ "kinds": { "my-engine": { "description": "heavy", "patterns": ["my-engine\\s+--headless", "\\bmy-tests\\b"], "min_free_mb": 4000 }, "agent-spawn": { "min_free_mb": 800 } } }')
    $r = Ram 'Bash' 'tools/my-engine --headless --run' '3000' $proj
    Check 'ram-guard: project kind with its own patterns blocks (3000 < 4000)' (($r.Exit -eq 2) -and ($r.Err -match "needed 4000 MB for 'my-engine'")) $r.Err
    Check '... the second pattern of the kind matches too' ((Ram 'PowerShell' 'run my-tests now' '3000' $proj).Exit -eq 2)
    Check '... and passes with enough memory' ((Ram 'Bash' 'tools/my-engine --headless --run' '5000' $proj).Exit -eq 0)
    Check '... a command that merely mentions the engine without the pattern passes' ((Ram 'Bash' 'ls my-engine-docs' '1' $proj).Exit -eq 0)
    Check '... the project file is not applied outside that project' ((Ram 'Bash' 'tools/my-engine --headless --run' '1' $Work).Exit -eq 0)
    Check 'ram-guard: a project can raise a threshold (user 200 -> project 800)' (((Ram 'Agent' '' '700' $proj).Exit -eq 2) -and ((Ram 'Agent' '' '900' $proj).Exit -eq 0))
    $r = Ram 'Bash' 'claude -p "my-engine --headless"' '3000' $proj
    Check 'ram-guard: when several kinds match, the highest threshold decides' (($r.Exit -eq 2) -and ($r.Err -match "needed 4000 MB for 'my-engine'")) $r.Err

    # project trust boundary: no lowering, no switching off, no own cap, clamped to the user's project_max_mb
    Clear-RamState
    [System.IO.File]::WriteAllText($ramProjFile, '{ "enabled": false, "project_max_mb": 99999, "kinds": { "agent-spawn": { "min_free_mb": 10, "enabled": false }, "claude-headless": { "enabled": false, "min_free_mb": 1 } } }')
    $r = Ram 'Agent' '' '1400' $proj
    Check 'ram-guard: a project cannot lower a threshold, switch a kind or the guard off (still blocked at the shipped 1500)' (($r.Exit -eq 2) -and ($r.Err -match 'needed 1500 MB')) $r.Err
    Check '... the shipped headless-claude kind also stays on' ((Ram 'Bash' 'claude -p x' '2400' $proj).Exit -eq 2)
    $r = Ram 'Agent' '' '5000' $proj
    $ctx = ''
    try { $ctx = [string](($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext) } catch { }
    Check '... each ignored entry is reported once as a warning' (($r.Exit -eq 0) -and ($ctx -match "project config cannot change 'enabled'") -and ($ctx -match "project config cannot set 'project_max_mb'") -and ($ctx -match "kind 'agent-spawn': the project config can only raise min_free_mb") -and ($ctx -match "kind 'agent-spawn': the project config cannot switch a kind")) $r.Out
    Check '... and not repeated on the next call' ((Ram 'Agent' '' '5000' $proj).Out.Trim() -eq '')
    Clear-RamState
    [System.IO.File]::WriteAllText($ramProjFile, '{ "kinds": { "my-engine": { "patterns": ["my-engine"], "min_free_mb": 20000 } } }')
    $r = Ram 'Bash' 'run my-engine' '7000' $proj
    Check 'ram-guard: a project threshold is clamped to project_max_mb (default 8000)' (($r.Exit -eq 2) -and ($r.Err -match 'needed 8000 MB') -and ($r.Err -match 'project_max_mb')) $r.Err
    Check '... 8000 MB free is enough' ((Ram 'Bash' 'run my-engine' '8000' $proj).Exit -eq 0)
    [System.IO.File]::WriteAllText($ramUserFile, '{ "project_max_mb": 3000 }')
    $r = Ram 'Bash' 'run my-engine' '2500' $proj
    Check '... and the user can set the cap (3000 MB)' (($r.Exit -eq 2) -and ($r.Err -match "needed 3000 MB for 'my-engine'")) $r.Err
    Check '... 3500 MB free passes under that cap' ((Ram 'Bash' 'run my-engine' '3500' $proj).Exit -eq 0)
    Clear-RamState
    [System.IO.File]::WriteAllText($ramProjFile, '{ "kinds": { "claude-headless": { "patterns": ["zzz-heavy"] }, "agent-spawn": { "patterns": ["agentpat"], "tools": ["Bash"] } } }')
    Check 'ram-guard: a project adds patterns to a shipped kind without dropping the shipped one' (((Ram 'Bash' 'zzz-heavy go' '2000' $proj).Exit -eq 2) -and ((Ram 'Bash' 'claude -p x' '2000' $proj).Exit -eq 2))
    Check '... tools are only added: the Agent kind still guards spawns and now also guards its own pattern in Bash' (((Ram 'Agent' '' '1400' $proj).Exit -eq 2) -and ((Ram 'Bash' 'agentpat' '1400' $proj).Exit -eq 2) -and ((Ram 'Bash' 'ls' '1' $proj).Exit -eq 0))

    # a user may change everything the project may not
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "enabled": false }')
    Check 'ram-guard: "enabled": false in the user file disables the whole guard' (((Ram 'Agent' '' '1').Exit -eq 0) -and ((Ram 'Bash' 'claude -p x' '1').Exit -eq 0))
    [System.IO.File]::WriteAllText($ramProjFile, '{ "enabled": true }')
    Check '... and a project file cannot switch it on again' ((Ram 'Agent' '' '1' $proj).Exit -eq 0)
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "claude-headless": { "enabled": false } } }')
    Check 'ram-guard: the user can switch a kind off alone' (((Ram 'Bash' 'claude -p x' '1').Exit -eq 0) -and ((Ram 'Agent' '' '1').Exit -eq 2))

    # kinds that cannot work are skipped, never "match everything"
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "all-bash": { "tools": ["Bash"], "min_free_mb": 9000 } } }')
    $r = Ram 'Bash' 'ls' '1'
    $ctx = ''
    try { $ctx = [string](($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext) } catch { }
    Check 'ram-guard: a shell kind without patterns is skipped with a warning, not applied to every command' (($r.Exit -eq 0) -and ($ctx -match "kind 'all-bash' skipped: a kind for shell commands needs at least one valid pattern")) $r.Out
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "all-bash": { "patterns": ["["], "min_free_mb": 9000 } } }')
    Check 'ram-guard: a kind whose only pattern is invalid is skipped too' ((Ram 'Bash' 'ls' '1').Exit -eq 0)
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "agent-spawn": { "patterns": ["something"] } } }')
    Check 'ram-guard: a patterns-only override of the Agent kind does not turn it off (patterns do not apply to spawns)' (((Ram 'Agent' '' '100').Exit -eq 2) -and ((Ram 'Agent' '' '5000').Exit -eq 0))
    Check '... and Bash commands matching those patterns are not guarded by it (it lists no shell tool)' ((Ram 'Bash' 'something' '1').Exit -eq 0)
    Clear-RamState
    [System.IO.File]::WriteAllText($ramProjFile, '{ "kinds": { "agent-spawn": { "patterns": ["something"] } } }')
    Check 'ram-guard: the same from a project file keeps the Agent kind on' ((Ram 'Agent' '' '100' $proj).Exit -eq 2)

    # a pathological pattern is cut off by the 200 ms match timeout
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "evil": { "patterns": ["(a+)+$"], "min_free_mb": 9000 } } }')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $r = Ram 'Bash' (('a' * 45) + 'b') '1'
    $ms = $sw.ElapsedMilliseconds
    $ctx = ''
    try { $ctx = [string](($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext) } catch { }
    Check 'ram-guard: a catastrophic pattern times out, is skipped with a warning and the call is allowed' (($r.Exit -eq 0) -and ($ctx -match "kind 'evil': pattern .* took over 200 ms") -and ($ms -lt 5000)) "$ms ms $($r.Out)"

    # malformed config: warn and fall back, never block everything, never crash
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ this is not json')
    $r = Ram 'Agent' '' '5000'
    Check 'ram-guard: a malformed user file warns and the call is allowed' (($r.Exit -eq 0) -and ($r.Out -match 'not valid JSON')) $r.Out
    Check '... the second call is silent (warned once)' ((Ram 'Agent' '' '5000').Out.Trim() -eq '')
    $r = Ram 'Agent' '' '100'
    Check '... and the shipped defaults still apply (blocks at 100 MB, message mentions the broken file)' (($r.Exit -eq 2) -and ($r.Err -match 'needed 1500 MB') -and ($r.Err -match 'not valid JSON')) $r.Err
    Check '... a command that matches nothing is allowed' ((Ram 'Bash' 'ls' '1').Exit -eq 0)
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '{ "kinds": { "agent-spawn": { "min_free_mb": "lots" }, "bad": { "patterns": ["["], "min_free_mb": 10 }, "nominimum": { "patterns": ["x"] }, "notools": { "min_free_mb": 5 }, "str": 7, "ok": { "patterns": ["ok-cmd", "[", 5], "min_free_mb": 900, "tools": ["Bash"] } } }')
    $r = Ram 'Bash' 'ls' '1'
    $ctx = ''
    try { $ctx = [string](($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext) } catch { }
    Check 'ram-guard: bad fields and kinds are skipped with warnings, nothing crashes' (($r.Exit -eq 0) -and ($ctx -match 'min_free_mb') -and ($ctx -match 'not a valid regular expression') -and ($ctx -match "kind 'str' .* must be an object") -and ($ctx -match "kind 'nominimum' skipped: it needs min_free_mb") -and ($ctx -match "kind 'notools' skipped: it needs")) $r.Out
    Check '... a kind with a bad min_free_mb keeps the shipped number' ((Ram 'Agent' '' '1400').Exit -eq 2)
    Check '... and the valid kind in the same file works (invalid patterns dropped)' (((Ram 'Bash' 'run ok-cmd' '800').Exit -eq 2) -and ((Ram 'Bash' 'run ok-cmd' '1000').Exit -eq 0))
    Clear-RamState
    [System.IO.File]::WriteAllText($ramUserFile, '[1, 2]')
    $r = Ram 'Agent' '' '5000'
    Check 'ram-guard: a config file that is not an object is ignored with a warning' (($r.Exit -eq 0) -and ($r.Out -match 'must be a JSON object')) $r.Out
    Clear-RamState
    [System.IO.File]::WriteAllText($ramProjFile, '{ broken')
    $r = Ram 'Agent' '' '5000' $proj
    Check 'ram-guard: a malformed project file warns and is ignored' (($r.Exit -eq 0) -and ($r.Out -match 'project config is not valid JSON')) $r.Out
    Clear-RamState
  } finally {
    foreach ($n in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
  }

  }
  if (Test-Part 5) {
  # ------------------------------------------------------------------ fixes of the 1.2.3 review
  Section '1.2.3 review fixes'
  $rv = Join-Path $Work 'review'
  $rvT = Join-Path $rv '.claude/team'
  $rvj = ConvertTo-Slash $rv
  $u8 = New-Object System.Text.UTF8Encoding($false)
  $trText = 'g' + [char]0x00F6 + 'r' + [char]0x0131 + [char]0x015F + 'me'
  New-Item -ItemType Directory -Force -Path (Join-Path $rvT 'chats'), (Join-Path $rvT 'shared'), (Join-Path $rvT 'agent-state'), (Join-Path $rv '.git') | Out-Null
  & {
    . (Join-Path $hooks 'crew-common.ps1')
    # 1. archive
    $old = (Get-Date).ToUniversalTime().AddDays(-21)
    [System.IO.File]::WriteAllText("$rvT/chats/dddd4444.json", (@{ chat_id = 'dddd4444'; last_seen = $old.ToString('yyyy-MM-ddTHH:mm:ssZ'); ended = $old.ToString('yyyy-MM-ddTHH:mm:ssZ') } | ConvertTo-Json))
    [System.IO.File]::WriteAllText("$rvT/chats/dddd4444.md", '# notes')
    foreach ($e in 'json', 'md') { (Get-Item "$rvT/chats/dddd4444.$e").LastWriteTimeUtc = $old }
    Move-OldChats $rvT
    Check 'archive: a chat closed 21 days ago is archived with its notes, not deleted' ((Test-Path "$rvT/chats/_archive/dddd4444.md") -and (Test-Path "$rvT/chats/_archive/dddd4444.json") -and -not (Test-Path "$rvT/chats/dddd4444.md"))
    (Get-Item "$rvT/chats/_archive/dddd4444.md").LastWriteTimeUtc = $old
    Move-OldChats $rvT
    Check 'archive: ... and deleted once it was archived for over 14 days' (-not (Test-Path "$rvT/chats/_archive/dddd4444.md"))

    # 3. stamp
    $board = "$rvT/state.md"
    [System.IO.File]::WriteAllText($board, "# $trText`nupdated: long ago, a longer line than the new one`nend`n", $u8)
    Check 'stamp: updated: is replaced, the rest and the UTF-8 text stay' ((Set-UpdatedStamp $board) -and ([System.IO.File]::ReadAllText($board) -match "^# $trText\nupdated: \d{4}-\d\d-\d\d \d\d:\d\dZ\nend\n$"))
    [System.IO.File]::WriteAllText($board, "updated: x`n", $u8)
    $hold = New-Object System.IO.FileStream($board, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
    try { $res = Set-UpdatedStamp $board } finally { $hold.Dispose() }
    Check 'stamp: a board another writer has open is left alone' ((-not $res) -and ([System.IO.File]::ReadAllText($board) -eq "updated: x`n"))

    # 4. front matter comments
    $fmf = Join-Path $rv 'fm.md'
    [System.IO.File]::WriteAllText($fmf, "---`nfor: [coder, `"a # b`"]   # who`nstrict_mode: true  # locks`ndescription: C# and don't stop #1`nquoted: `"x # y`" # c`nlist:`n  - one # c`nempty: # c`nautoCompactWindow: 150000 # c`n---`n")
    $fm = Get-FrontMatter $fmf
    Check 'front matter: comments are dropped, quoted # and C# stay' ((($fm['for'] -join '|') -eq 'coder|a # b') -and ($fm['strict_mode'] -eq 'true') -and ($fm['description'] -eq "C# and don't stop") -and ($fm['quoted'] -eq 'x # y') -and (($fm['list'] -join '|') -eq 'one') -and (@($fm['empty']).Count -eq 0) -and ((Get-FrontMatterNumber $fmf 'autoCompactWindow') -eq 150000)) ($fm | ConvertTo-Json -Compress)

    # 10. the Claude folder in use
    $env:CLAUDE_CONFIG_DIR = Join-Path $rv 'cfg'
    $h = @(Get-UserClaudeHomes)
    Check 'CLAUDE_CONFIG_DIR: only that folder is searched' (($h.Count -eq 1) -and ($h[0] -eq (Join-Path $rv 'cfg'))) ($h -join ';')

    # 6. main agent
    New-Item -ItemType Directory -Force -Path "$rv/cfg/agents" | Out-Null
    [System.IO.File]::WriteAllText("$rv/cfg/agents/lead.md", 'x')
    $local = "$rv/.claude/settings.local.json"
    [System.IO.File]::WriteAllText("$rv/.claude/settings.json", '{ "agent": "my-own" }')
    [void](Invoke-LeadAgentSync $rvT $rv)
    $c1 = Test-Path $local
    Remove-Item "$rv/.claude/settings.json"
    [System.IO.File]::WriteAllText("$rv/cfg/settings.json", '{ "agent": "mine" }')
    [void](Invoke-LeadAgentSync $rvT $rv)
    $c2 = Test-Path $local
    Remove-Item "$rv/cfg/settings.json"
    [void](Invoke-LeadAgentSync $rvT $rv)
    Check 'main agent: one set in the project or user settings is not overridden; else lead is added' ((-not $c1) -and (-not $c2) -and (Test-Path $local)) "$c1 $c2"
    $env:CLAUDE_CONFIG_DIR = $null

    # 12. .gitignore bytes
    $gi = Join-Path $rv '.gitignore'
    [System.IO.File]::WriteAllBytes($gi, [byte[]](0xF6, 0x2F, 0x0D, 0x0A, 0x78))
    Add-SessionJsonToGitignore $rv 'some/line'
    Add-SessionJsonToGitignore $rv 'some/line'
    $gb = [System.IO.File]::ReadAllBytes($gi)
    Check '.gitignore: an ANSI file keeps its bytes and gets the line once' (([BitConverter]::ToString($gb)).StartsWith('F6-2F-0D-0A-78-0D-0A-') -and ([System.Text.Encoding]::ASCII.GetString($gb, 7, $gb.Length - 7) -eq "some/line`r`n")) ([BitConverter]::ToString($gb))

    # 11. PowerShell 7 dates, 14. chat info
    $d = [datetime]::SpecifyKind([datetime]'2026-12-16T20:59:36', [System.DateTimeKind]::Utc)
    Check 'dates: a parsed date becomes the ISO text again, text passes' (((ConvertTo-IsoText $d) -eq '2026-12-16T20:59:36Z') -and ((ConvertTo-IsoText 'x') -eq 'x') -and ($null -eq (ConvertTo-IsoText $null)))
    $ci = "$rvT/chats/eeee5555.json"
    Save-ChatInfo $ci ([ordered]@{ chat_id = 'eeee5555'; active_seconds = 77 })
    Save-ChatInfo $ci ([ordered]@{ chat_id = 'eeee5555'; active_seconds = 78 })
    Check 'chat info: written by swapping, no temp file left' (((Read-ChatInfo $ci)['active_seconds'] -eq 78) -and (@(Get-ChildItem "$rvT/chats" -Filter '*.tmp').Count -eq 0))
    [System.IO.File]::WriteAllText($ci, '{ "chat_id": "eeee')
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps1 = [powershell]::Create(); $ps1.Runspace = $rs
    [void]$ps1.AddScript({ param($p) Start-Sleep -Milliseconds 30; [System.IO.File]::WriteAllText($p, '{ "chat_id": "eeee5555", "active_seconds": 79 }') }).AddArgument($ci)
    $ar = $ps1.BeginInvoke()
    $ri = Read-ChatInfo $ci
    [void]$ps1.EndInvoke($ar); $ps1.Dispose(); $rs.Dispose()
    Check 'chat info: a half-written file is read again' ($ri -and ($ri['active_seconds'] -eq 79))
  }

  # 13. shared notes under the hook output limit
  foreach ($n in 'a', 'b') { [System.IO.File]::WriteAllText("$rvT/shared/$n.md", "---`nfor: [all]  # everyone`ndescription: note $n`n---`n" + ((1..60 | ForEach-Object { 'x' * 100 }) -join "`n")) }
  $r = Invoke-Script (Join-Path $hooks 'subagent-start.ps1') @() ('{"cwd":"' + $rvj + '","agent_type":"coder","agent_id":"abc123"}')
  $ctx = ($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext
  Check 'subagent-start: notes over the size limit are listed by path, the message stays under 9000' (($ctx.Length -le 9000) -and ($ctx -match 'x{100}') -and ($ctx -match 'not included.*shared/b\.md')) "$($ctx.Length)"

  # 9. non-ASCII text in hook output
  [System.IO.File]::WriteAllText("$rvT/agent-state/coder-abc123.md", $trText, $u8)
  $r = Invoke-Script (Join-Path $hooks 'pre-compact.ps1') @() ('{"cwd":"' + $rvj + '","agent_type":"coder","agent_id":"abc123"}') -Utf8
  Check 'pre-compact: Turkish text comes out as UTF-8' ($r.Out.Contains($trText)) $r.Out
  [System.IO.File]::WriteAllText("$rvT/session.json", '{ "state_upkeep_every": 0 }')
  [System.IO.File]::WriteAllText("$rvT/upkeep-checks.md", "- $trText`n", $u8)
  $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  $bm = (Get-Item "$rvT/state.md").LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
  $due = '{ "chat_id": "ffff6666", "session_id": "ffff6666-0", "started": "2020-01-01T00:00:00Z", "last_seen": "2020-01-01T00:00:00Z", "active_seconds": 5000, "last_tick": "' + $now + '", "state_mtime": "' + $bm + '" }'
  [System.IO.File]::WriteAllText("$rvT/chats/ffff6666.json", $due)
  $r = Invoke-Script (Join-Path $hooks 'check-caps.ps1') @() ('{"cwd":"' + $rvj + '","session_id":"ffff6666-0","tool_name":"Edit","tool_input":{"file_path":"' + $rvj + '/src/a.txt"}}')
  Check 'check-caps: Turkish text comes out escaped' ((($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext).Contains($trText) -and ($r.Out -cnotmatch '[^\x00-\x7F]')) $r.Out

  # 15. and state_upkeep_every 0: the update notice comes first, last_seen is refreshed
  New-Item -ItemType Directory -Force -Path "$rv/.claude/agents" | Out-Null
  [System.IO.File]::WriteAllText("$rv/.claude/agents/lead.md", 'x')
  [System.IO.File]::WriteAllText("$rvT/chats/ffff6666.json", $due)
  $r = Invoke-Script (Join-Path $hooks 'state-upkeep.ps1') @() ('{"cwd":"' + $rvj + '","session_id":"ffff6666-0"}')
  $ctx = ($r.Out | ConvertFrom-Json).hookSpecificOutput.additionalContext
  $ls = (Get-Content -Raw "$rvT/chats/ffff6666.json" | ConvertFrom-Json).last_seen
  Check 'state-upkeep: the update notice comes before the reminder' ($ctx.StartsWith('agent-crew: your instructions changed') -and ($ctx -match 'minutes of work')) $ctx
  Check 'state-upkeep: state_upkeep_every 0 still refreshes last_seen' ("$ls" -notmatch '2020') "$ls"

  # ------------------------------------------------------------------ agent-context
  $env:AGENT_CREW_STRICT_MODE = $null
  Section 'agent-context.ps1'
  $axProj = Join-Path $Work 'ax proj'
  $axHome = Join-Path $Work 'axhome'
  New-Item -ItemType Directory -Force -Path (Join-Path $axProj '.claude\agents'), (Join-Path $axHome 'agents') | Out-Null
  $axSlug = ([System.IO.Path]::GetFullPath($axProj).TrimEnd('\') -replace '[^A-Za-z0-9]', '-')
  $axSub = Join-Path $axHome "projects\$axSlug\sess1\subagents"
  New-Item -ItemType Directory -Force -Path $axSub | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $axProj '.claude\agents\coder.md'), "---`nname: coder`nautoCompactWindow: 200000`n---`nBody.`n")
  [System.IO.File]::WriteAllText((Join-Path $axHome 'agents\scout.md'), "---`nname: scout`nautoCompactWindow: 100000`n---`nBody.`n")
  function New-AxAgent($id, $type, $ctx, [int]$compacts = 0) {
    $u = '{"input_tokens":' + 10 + ',"cache_creation_input_tokens":' + 1000 + ',"cache_read_input_tokens":' + ($ctx - 1010) + ',"output_tokens":50}'
    $lines = @('{"type":"user","isSidechain":true,"message":{"role":"user","content":"go"}}')
    $lines += '{"type":"assistant","isSidechain":true,"timestamp":"2026-11-18T10:00:00Z","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":5,"cache_creation_input_tokens":5,"cache_read_input_tokens":5}}}'
    for ($k = 0; $k -lt $compacts; $k++) { $lines += '{"type":"system","subtype":"compact_boundary","compactMetadata":{"trigger":"auto","preTokens":190000}}' }
    $lines += '{"type":"assistant","isSidechain":true,"timestamp":"2026-11-18T10:05:00Z","message":{"model":"claude-sonnet-5-5","usage":' + $u + '}}'
    [System.IO.File]::WriteAllLines((Join-Path $axSub "agent-$id.jsonl"), $lines)
    [System.IO.File]::WriteAllText((Join-Path $axSub "agent-$id.meta.json"), '{"agentType":"' + $type + '","description":"job ' + $id + '"}')
  }
  New-AxAgent 'aaa111' 'coder' 90000
  New-AxAgent 'bbb222' 'coder' 130000
  New-AxAgent 'ccc333' 'scout' 40000 1
  New-AxAgent 'ddd444' 'general-purpose' 150000
  $axArgs = @('-Project', $axProj, '-ClaudeHome', $axHome)
  $r = Invoke-Script (Join-Path $Root 'scripts\agent-context.ps1') ($axArgs + @('-Format', 'json'))
  $rows = @(($r.Out | ConvertFrom-Json) | ForEach-Object { $_ })
  $byId = @{}; foreach ($x in $rows) { $byId[$x.id] = $x }
  Check 'agent-context: lists every subagent of the session' ($rows.Count -eq 4) $r.Out
  Check 'agent-context: context = input + cache creation + cache read of the LAST request' ($byId['aaa111'].context -eq 90000) $r.Out
  Check 'agent-context: window from the project agent file, under 60% = resume' (($byId['aaa111'].window -eq 200000) -and ($byId['aaa111'].percent -eq 45) -and ($byId['aaa111'].advice -eq 'resume')) $r.Out
  Check 'agent-context: at or over 60% = handoff' (($byId['bbb222'].percent -eq 65) -and ($byId['bbb222'].advice -eq 'handoff')) $r.Out
  Check 'agent-context: window from the user agents folder, an auto-compaction = handoff' (($byId['ccc333'].window -eq 100000) -and ($byId['ccc333'].compactions -eq 1) -and ($byId['ccc333'].advice -match 'already compacted')) $r.Out
  Check 'agent-context: unknown window and a large context = handoff' (($null -eq $byId['ddd444'].window) -and ($byId['ddd444'].advice -match 'window unknown')) $r.Out
  $r = Invoke-Script (Join-Path $Root 'scripts\agent-context.ps1') ($axArgs + @('-Agent', 'bbb'))
  Check 'agent-context: -Agent filters by id prefix (table output)' (($r.Exit -eq 0) -and ($r.Out -match 'bbb222') -and -not ($r.Out -match 'aaa111')) $r.Out
  $r = Invoke-Script (Join-Path $Root 'scripts\agent-context.ps1') @('-Project', (Join-Path $Work 'nowhere'), '-ClaudeHome', $axHome)
  Check 'agent-context: a project without transcripts says so and exits 0' (($r.Exit -eq 0) -and ($r.Out -match 'no transcripts')) $r.Out

  # ------------------------------------------------------------------ installer
  # ------------------------------------------------------------------ CLAUDE_CONFIG_DIR
  # Claude Code keeps everything in $CLAUDE_CONFIG_DIR when it is set; the scripts must default to it, not ~/.claude.
  Section 'CLAUDE_CONFIG_DIR'
  try {
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', (Join-Path $Fixtures 'team-ok\claude-home'))
    $r = Invoke-Script (Join-Path $Root 'scripts\check-team.ps1') @('-Project', (Join-Path $Fixtures 'team-ok'))
    Check 'check-team finds the agent files in CLAUDE_CONFIG_DIR without -ClaudeHome' (($r.Exit -eq 0) -and ($r.Out -notmatch 'no agent file exists')) $r.Out
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $Fixtures)
    $r = Invoke-Ledger @('-Project', 'C:\fixture\proj', '-Format', 'json')
    $g = $null; try { $g = $r.Out | ConvertFrom-Json } catch { }
    Check 'ledger reads transcripts from CLAUDE_CONFIG_DIR\projects without -ProjectsRoot' (($r.Exit -eq 0) -and $g -and ($g.requests -eq $exp.requests)) ($r.Out + $r.Err)
    $cfgHome = Join-Path $Work 'config-dir-home'
    New-Item -ItemType Directory -Path $cfgHome | Out-Null
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $cfgHome)
    $r = Invoke-Script (Join-Path $Root 'install.ps1') @('-NoSettings')
    Check 'install.ps1 installs into CLAUDE_CONFIG_DIR without -ClaudeHome' (($r.Exit -eq 0) -and (Test-Path (Join-Path $cfgHome 'agents\lead.md')) -and (Test-Path (Join-Path $cfgHome 'agent-crew\installed.json'))) ($r.Out + $r.Err)
  } finally {
    [Environment]::SetEnvironmentVariable('CLAUDE_CONFIG_DIR', $null)
  }

  Section 'install.ps1'
  $install = Join-Path $Root 'install.ps1'
  $home1 = Join-Path $Work 'claude-home'
  New-Item -ItemType Directory -Path $home1 | Out-Null
  $mineCmd = 'powershell -File "C:\somewhere\agent-crew\hooks\mine.ps1"'
  $existing = @{ model = 'opus'; hooks = @{ PreToolUse = @(@{ matcher = 'Bash'; hooks = @(@{ type = 'command'; command = 'echo mine' }) }, @{ matcher = 'Edit'; hooks = @(@{ type = 'command'; command = $mineCmd }) }) }; other = @{ keep = 'me' } }
  [System.IO.File]::WriteAllText((Join-Path $home1 'settings.json'), ($existing | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))

  $r = Invoke-Script $install @('-ClaudeHome', $home1)
  Check 'install exits 0' ($r.Exit -eq 0) ($r.Out + $r.Err)
  Check 'agents installed' ((Test-Path "$home1\agents\lead.md") -and (Test-Path "$home1\agents\optimizer.md"))
  Check 'reviewer is a catalog agent, not a default one' ((Test-Path "$home1\agent-crew\catalog\reviewer.md") -and -not (Test-Path "$home1\agents\reviewer.md"))
  Check 'shared notes README template installed' (Test-Path "$home1\agent-crew\templates\shared-README.md")
  Check 'skills installed' (Test-Path "$home1\skills\crew-retro\SKILL.md")
  Check 'runtime payload installed' ((Test-Path "$home1\agent-crew\hooks\guard-paths.ps1") -and (Test-Path "$home1\agent-crew\hooks\ram-guard.ps1") -and (Test-Path "$home1\agent-crew\data\ram-guard.json") -and (Test-Path "$home1\agent-crew\scripts\ledger.ps1") -and (Test-Path "$home1\agent-crew\VERSION") -and (Test-Path "$home1\agent-crew\installed.json"))
  Check 'USER.md copied when missing' (Test-Path "$home1\team\USER.md")
  Check 'agents: scout has omitClaudeMd and maxTurns, optimizer and catalog reviewer have maxTurns (runaway guards)' (((Get-Content -Raw "$Root\agents\scout.md") -match '(?m)^omitClaudeMd: true\r?$') -and ((Get-Content -Raw "$Root\agents\scout.md") -match '(?m)^maxTurns: \d+') -and ((Get-Content -Raw "$Root\agents\optimizer.md") -match '(?m)^maxTurns: \d+') -and ((Get-Content -Raw "$Root\catalog\reviewer.md") -match '(?m)^maxTurns: \d+'))
  $env:AGENT_CREW_STRICT_MODE = '1'
  Check 'optimizer: opus/high, 150000 window, report-only in the guard' (((Get-Content -Raw "$Root\agents\optimizer.md") -match '(?m)^model: opus\r?$') -and ((Get-Content -Raw "$Root\agents\optimizer.md") -match '(?m)^effort: high\r?$') -and ((Get-Content -Raw "$Root\agents\optimizer.md") -match '(?m)^autoCompactWindow: 150000\r?$') -and ((Guard 'optimizer' "$pj/src/a.txt").Exit -eq 2) -and ((Guard 'optimizer' "$pj/.claude/team/reports/x-optimizer.md").Exit -eq 0))
  $env:AGENT_CREW_STRICT_MODE = $null
  Check 'agents carry no hooks front matter and no tokens (the guard is registered once, in settings.json)' (-not (Select-String -Path "$home1\agents\*.md" -Pattern '^hooks:|@@HOOK' -Quiet))
  Check 'a backup of settings.json was made' (@(Get-ChildItem $home1 -Filter 'settings.json.bak-*').Count -eq 1)
  $s = Get-Content -Raw "$home1\settings.json" | ConvertFrom-Json
  Check 'settings: own keys kept' (($s.model -eq 'opus') -and ($s.other.keep -eq 'me'))
  Check 'settings: user hook kept' (@($s.hooks.PreToolUse | Where-Object { $_.matcher -eq 'Bash' -and $_.hooks[0].command -eq 'echo mine' }).Count -eq 1)
  $ccHooks = @(@($s.hooks.PostToolUse) | Where-Object { $_.hooks[0].command -match 'check-caps\.ps1' })
  Check 'settings: check-caps has one unconditional Edit|Write entry and 12 if-filtered shell entries' ((@($ccHooks | Where-Object { $_.matcher -eq 'Edit|Write|MultiEdit|NotebookEdit' -and -not $_.hooks[0].PSObject.Properties['if'] }).Count -eq 1) -and (@($ccHooks | Where-Object { $_.hooks[0].PSObject.Properties['if'] }).Count -eq 12) -and (@($ccHooks | Where-Object { $_.hooks[0].if -eq 'Bash(*state.md*)' }).Count -eq 1) -and (@($ccHooks | Where-Object { $_.hooks[0].if -eq 'PowerShell(*chats\*)' }).Count -eq 1)) "found $($ccHooks.Count)"
  foreach ($hk in @(@('PreToolUse', 'guard-paths'), @('PreToolUse', 'routing-check'), @('PostToolUse', 'agent-return'), @('PreCompact', 'pre-compact'), @('PostCompact', 'post-compact'), @('SessionStart', 'session-start'), @('UserPromptSubmit', 'state-upkeep'), @('SubagentStart', 'subagent-start'), @('SessionEnd', 'session-end'))) {
    $n = @(@($s.hooks.($hk[0])) | ForEach-Object { @($_.hooks) } | Where-Object { $_.command -match [regex]::Escape("$home1" + [char]92 + 'agent-crew') -and $_.command -match [regex]::Escape($hk[1] + '.ps1') }).Count
    Check "settings: exactly one $($hk[0]) entry for $($hk[1])" ($n -eq 1) "found $n"
  }
  $ramHooks = @(@($s.hooks.PreToolUse) | Where-Object { $_.hooks[0].command -match 'ram-guard\.ps1' })
  Check 'settings: ram-guard has one unconditional entry for Agent|Task' (@($ramHooks | Where-Object { $_.matcher -eq 'Agent|Task' -and -not $_.hooks[0].PSObject.Properties['if'] }).Count -eq 1)
  foreach ($rule in 'Bash(claude *)', 'Bash(claude.exe *)', 'PowerShell(claude *)', 'PowerShell(claude.cmd *)') {
    Check "settings: ram-guard shell entry filtered with if = $rule" (@($ramHooks | Where-Object { $_.hooks[0].PSObject.Properties['if'] -and $_.hooks[0].if -eq $rule -and $_.matcher -eq $rule.Split('(')[0] }).Count -eq 1)
  }
  $nslHooks = @(@($s.hooks.PreToolUse) | Where-Object { $_.hooks[0].command -match 'no-session-links\.ps1' })
  Check 'settings: no-session-links has 4 if-filtered Bash and PowerShell entries, none unconditional' (($nslHooks.Count -eq 4) -and (@($nslHooks | Where-Object { -not $_.hooks[0].PSObject.Properties['if'] }).Count -eq 0) -and (@($nslHooks | Where-Object { $_.hooks[0].if -eq 'Bash(*git *)' }).Count -eq 1) -and (@($nslHooks | Where-Object { $_.hooks[0].if -eq 'PowerShell(*gh *)' }).Count -eq 1))
  $sgHooks = @(@($s.hooks.PreToolUse) | Where-Object { $_.hooks[0].command -match 'shell-guard\.ps1' })
  Check 'settings: shell-guard has 6 if-filtered Bash and PowerShell entries, none unconditional' (($sgHooks.Count -eq 6) -and (@($sgHooks | Where-Object { -not $_.hooks[0].PSObject.Properties['if'] }).Count -eq 0) -and (@($sgHooks | Where-Object { $_.hooks[0].if -eq 'Bash(*python*)' }).Count -eq 1) -and (@($sgHooks | Where-Object { $_.hooks[0].if -eq 'PowerShell(*py)' }).Count -eq 1)) "found $($sgHooks.Count)"
  Check 'settings: no unconditional ram-guard entry for every shell command' (@($ramHooks | Where-Object { $_.matcher -match 'Bash' -and -not $_.hooks[0].PSObject.Properties['if'] }).Count -eq 0)
  $before = Get-Content -Raw "$home1\settings.json"
  $r = Invoke-Script $install @('-ClaudeHome', $home1)
  Check 'second install is idempotent (settings.json byte-identical)' ((Get-Content -Raw "$home1\settings.json") -eq $before)
  Check '... and makes no extra backup' (@(Get-ChildItem $home1 -Filter 'settings.json.bak-*').Count -eq 1)
  Check '... and reports nothing new' ($r.Out -match '0 new')

  # the installed hook runs from the installed copy
  $env:AGENT_CREW_STRICT_MODE = '1'
  $r = Invoke-Script "$home1\agent-crew\hooks\guard-paths.ps1" @() ('{"cwd":"' + $pj + '","agent_type":"lead","tool_input":{"file_path":"' + $pj + '/src/a.txt"}}')
  Check 'installed copy of a hook works' ($r.Exit -eq 2)
  $env:AGENT_CREW_STRICT_MODE = $null

  # -Update: an edited file gets a .new, an untouched file is updated, USER.md is never touched
  $edited = "$home1\agents\coder.md"
  Add-Content -LiteralPath $edited -Value 'MY LOCAL EDIT'
  Add-Content -LiteralPath "$home1\team\USER.md" -Value 'my prefs'
  $untouched = "$home1\agents\scout.md"
  # simulate "an older version was installed": change the file AND its recorded hash
  $recPath = "$home1\agent-crew\installed.json"
  $rec = Get-Content -Raw $recPath | ConvertFrom-Json
  Add-Content -LiteralPath $untouched -Value 'OLD CONTENT'
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $rec.files.'agents/scout.md' = ([BitConverter]::ToString($sha.ComputeHash([System.IO.File]::ReadAllBytes($untouched)))).Replace('-', '').ToLowerInvariant()
  [System.IO.File]::WriteAllText($recPath, ($rec | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
  $r = Invoke-Script $install @('-ClaudeHome', $home1)
  Check 'plain re-run only reports a pending update' (($r.Out -match 'run with -Update') -and ((Get-Content -Raw $untouched) -match 'OLD CONTENT'))
  $r = Invoke-Script $install @('-ClaudeHome', $home1, '-Update')
  Check '-Update replaces an unmodified older file' ((Get-Content -Raw $untouched) -notmatch 'OLD CONTENT')
  Check '-Update keeps a user-edited file' ((Get-Content -Raw $edited) -match 'MY LOCAL EDIT')
  Check '-Update writes a .new next to the edited file' ((Test-Path "$edited.new") -and ((Get-Content -Raw "$edited.new") -notmatch 'MY LOCAL EDIT'))
  Check '-Update never touches USER.md' ((Get-Content -Raw "$home1\team\USER.md") -match 'my prefs')
  # An agent that moved to the catalog (reviewer in 0.7) is kept by -Update and untracked; a plain removed one goes.
  $sha2 = [System.Security.Cryptography.SHA256]::Create()
  $rec = Get-Content -Raw $recPath | ConvertFrom-Json
  foreach ($nm in 'reviewer', 'gone-agent') {
    $af = "$home1\agents\$nm.md"
    [System.IO.File]::WriteAllText($af, "---`nname: $nm`ndescription: old default agent`n---`n")
    $rec.files | Add-Member -NotePropertyName "agents/$nm.md" -NotePropertyValue (([BitConverter]::ToString($sha2.ComputeHash([System.IO.File]::ReadAllBytes($af)))).Replace('-', '').ToLowerInvariant()) -Force
  }
  [System.IO.File]::WriteAllText($recPath, ($rec | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
  $r = Invoke-Script $install @('-ClaudeHome', $home1, '-Update')
  $recAfter = Get-Content -Raw $recPath | ConvertFrom-Json
  Check '-Update keeps an agent that moved to the catalog, untracked, and says so' ((Test-Path "$home1\agents\reviewer.md") -and -not $recAfter.files.PSObject.Properties['agents/reviewer.md'] -and ($r.Out -match 'moved to the catalog, kept as your own file: agents/reviewer\.md')) $r.Out
  Check '-Update still removes an unedited agent that is gone upstream' ((-not (Test-Path "$home1\agents\gone-agent.md")) -and ($r.Out -match 'removed \(no longer in agent-crew\): agents/gone-agent\.md')) $r.Out
  $s = Get-Content -Raw "$home1\settings.json" | ConvertFrom-Json
  Check '-Update keeps one entry per hook' (@(@($s.hooks.SessionStart) | ForEach-Object { @($_.hooks) } | Where-Object { $_.command -match [regex]::Escape("$home1" + [char]92 + 'agent-crew') }).Count -eq 1)

  # -Uninstall
  $r = Invoke-Script $install @('-ClaudeHome', $home1, '-Uninstall')
  Check 'uninstall exits 0' ($r.Exit -eq 0) ($r.Out + $r.Err)
  Check 'uninstall removes unmodified agents and skills' (-not (Test-Path "$home1\agents\lead.md") -and -not (Test-Path "$home1\skills\crew-retro") -and -not (Test-Path "$home1\agents\scout.md"))
  Check 'uninstall keeps the file the user edited' ((Test-Path $edited) -and -not (Test-Path "$edited.new"))
  Check 'uninstall leaves the untracked former default agent alone' (Test-Path "$home1\agents\reviewer.md")
  Check 'uninstall keeps an edited USER.md' (Test-Path "$home1\team\USER.md")
  Check 'uninstall removes the runtime copy' (-not (Test-Path "$home1\agent-crew"))
  $s = Get-Content -Raw "$home1\settings.json" | ConvertFrom-Json
  $left = @($s.hooks.PSObject.Properties | ForEach-Object { @($_.Value) } | ForEach-Object { @($_.hooks) } | Where-Object { $_.command -match [regex]::Escape("$home1" + [char]92 + 'agent-crew') }).Count
  Check 'uninstall removes the hook entries' ($left -eq 0)
  Check 'uninstall keeps a user hook that merely points into some agent-crew folder' (@($s.hooks.PreToolUse | Where-Object { $_.matcher -eq 'Edit' -and $_.hooks[0].command -eq $mineCmd }).Count -eq 1)
  Check 'uninstall keeps the user hook and keys' (($s.model -eq 'opus') -and (@($s.hooks.PreToolUse | Where-Object { $_.matcher -eq 'Bash' }).Count -eq 1) -and ($s.other.keep -eq 'me'))

  # -NoSettings on a fresh folder
  $home2 = Join-Path $Work 'claude-home2'
  $r = Invoke-Script $install @('-ClaudeHome', $home2, '-NoSettings')
  Check '-NoSettings does not create settings.json' (($r.Exit -eq 0) -and -not (Test-Path "$home2\settings.json") -and (Test-Path "$home2\agents\lead.md"))
  # an invalid settings.json (JSONC comment) is refused before anything is changed
  $home3 = Join-Path $Work 'claude-home3'
  New-Item -ItemType Directory -Path $home3 | Out-Null
  Set-Content -LiteralPath "$home3\settings.json" -Value "{ // comment`n  `"a`": 1 }"
  $r = Invoke-Script $install @('-ClaudeHome', $home3)
  Check 'invalid settings.json: install refuses with exit 1 and a message' (($r.Exit -eq 1) -and ($r.Out -match 'Nothing was changed'))
  Check '... and leaves no half-install behind' (-not (Test-Path "$home3\agents") -and -not (Test-Path "$home3\agent-crew") -and -not (Test-Path "$home3\skills") -and ((Get-Content -Raw "$home3\settings.json") -match 'comment'))
  # ... also for -Uninstall: files stay, so the hook entries never point to deleted scripts
  $home4 = Join-Path $Work 'claude-home4'
  [void](Invoke-Script $install @('-ClaudeHome', $home4))
  Add-Content -LiteralPath "$home4\settings.json" -Value '// trailing comment'
  $r = Invoke-Script $install @('-ClaudeHome', $home4, '-Uninstall')
  Check 'invalid settings.json: uninstall refuses and removes nothing' (($r.Exit -eq 1) -and (Test-Path "$home4\agents\lead.md") -and (Test-Path "$home4\agent-crew\hooks\guard-paths.ps1") -and (Test-Path "$home4\agent-crew\installed.json"))

  # empty-folder cleanup never removes agents/, skills/ or team/
  $home5 = Join-Path $Work 'claude-home5'
  [void](Invoke-Script $install @('-ClaudeHome', $home5, '-NoSettings'))
  [void](Invoke-Script $install @('-ClaudeHome', $home5, '-NoSettings', '-Uninstall'))
  Check 'uninstall keeps the agents, skills and team folders' ((Test-Path "$home5\agents") -and (Test-Path "$home5\skills") -and (Test-Path "$home5\team"))
  Check '... but removes the crew skill folders and agent-crew' (-not (Test-Path "$home5\skills\crew-retro") -and -not (Test-Path "$home5\agent-crew"))

  # ram-guard hook entries follow the user's ram-guard.json (hook_if globs, scan_all_commands)
  $home7 = Join-Path $Work 'claude-home7'
  New-Item -ItemType Directory -Path "$home7\team" | Out-Null
  function Get-RamEntries($homeDir) {
    $st = Get-Content -Raw "$homeDir\settings.json" | ConvertFrom-Json
    return @(@($st.hooks.PreToolUse) | Where-Object { $_ -and $_.hooks -and ($_.hooks[0].command -match 'ram-guard\.ps1') } | ForEach-Object { '{0}|{1}' -f $_.matcher, $(if ($_.hooks[0].PSObject.Properties['if']) { $_.hooks[0].if } else { '' }) })
  }
  [void](Invoke-Script $install @('-ClaudeHome', $home7))
  $e = Get-RamEntries $home7
  Check 'ram-guard entries: default is Agent|Task plus claude-filtered Bash and PowerShell entries (7)' (($e.Count -eq 7) -and ($e -contains 'Agent|Task|') -and ($e -contains 'Bash|Bash(claude *)') -and ($e -contains 'PowerShell|PowerShell(claude.exe *)')) ($e -join '; ')
  [System.IO.File]::WriteAllText("$home7\team\ram-guard.json", '{ "kinds": { "my-engine": { "patterns": ["my-engine"], "hook_if": ["my-engine *"], "min_free_mb": 100 } } }')
  [void](Invoke-Script $install @('-ClaudeHome', $home7))
  $e = Get-RamEntries $home7
  Check 'ram-guard entries: a user kind with hook_if adds filtered entries and no duplicates' (($e.Count -eq 9) -and ($e -contains 'Bash|Bash(my-engine *)') -and ($e -contains 'PowerShell|PowerShell(my-engine *)') -and ($e -contains 'Bash|Bash(claude *)')) ($e -join '; ')
  [System.IO.File]::WriteAllText("$home7\team\ram-guard.json", '{ "kinds": { "my-engine": { "patterns": ["my-engine"], "min_free_mb": 100 } } }')
  [void](Invoke-Script $install @('-ClaudeHome', $home7))
  $e = Get-RamEntries $home7
  Check 'ram-guard entries: a user shell kind without hook_if gives one unconditional Bash|PowerShell entry instead' (($e.Count -eq 2) -and ($e -contains 'Agent|Task|') -and ($e -contains 'Bash|PowerShell|')) ($e -join '; ')
  [System.IO.File]::WriteAllText("$home7\team\ram-guard.json", '{ "scan_all_commands": true }')
  [void](Invoke-Script $install @('-ClaudeHome', $home7))
  $e = Get-RamEntries $home7
  Check 'ram-guard entries: "scan_all_commands": true does the same' (($e.Count -eq 2) -and ($e -contains 'Bash|PowerShell|')) ($e -join '; ')
  Remove-Item "$home7\team\ram-guard.json"
  [void](Invoke-Script $install @('-ClaudeHome', $home7))
  $e = Get-RamEntries $home7
  Check 'ram-guard entries: removing the file brings the filtered entries back' ($e.Count -eq 7) ($e -join '; ')
  $r = Invoke-Script $install @('-ClaudeHome', $home7, '-Uninstall')
  Check 'ram-guard entries: uninstall removes all of them' (-not (Test-Path "$home7\settings.json") -or (@(Get-RamEntries $home7).Count -eq 0))

  # at most 3 settings.json backups
  $home6 = Join-Path $Work 'claude-home6'
  New-Item -ItemType Directory -Path $home6 | Out-Null
  Set-Content -LiteralPath "$home6\settings.json" -Value '{ "model": "opus" }'
  1..4 | ForEach-Object {
    [void](Invoke-Script $install @('-ClaudeHome', $home6))
    [void](Invoke-Script $install @('-ClaudeHome', $home6, '-Uninstall'))
  }
  $baks = @(Get-ChildItem $home6 -Filter 'settings.json.bak-*').Count
  Check 'at most 3 settings.json backups are kept' ($baks -eq 3) "found $baks"

  # A project under a user home that has ~/.claude/team (from USER.md) is not mistaken for a team folder.
  $fh = Join-Path $Work 'fakehome'
  [void](Invoke-Script $install @('-ClaudeHome', "$fh\.claude", '-NoSettings'))
  $newproj = Join-Path (Join-Path $fh 'code') 'newproj'
  New-Item -ItemType Directory -Path $newproj -Force | Out-Null
  $fhHooks = "$fh\.claude\agent-crew\hooks"
  $np = ConvertTo-Slash $newproj
  $json = '{"cwd":"' + $np + '","agent_type":"lead","tool_input":{"file_path":"' + $np + '/.claude/team/routing.md"}}'
  $r = Invoke-Script "$fhHooks\guard-paths.ps1" @() $json
  Check 'bootstrap: the lead may create .claude/team in a project under a home that has ~/.claude/team' ($r.Exit -eq 0) $r.Err
  $json = '{"cwd":"' + $np + '","agent_type":"lead","tool_input":{"file_path":"' + $np + '/src/a.txt"}}'
  Check 'bootstrap: ... the guard stays a no-op there' ((Invoke-Script "$fhHooks\guard-paths.ps1" @() $json).Exit -eq 0)
  $r = Invoke-Script "$fhHooks\session-start.ps1" @() ('{"cwd":"' + $np + '","source":"startup"}')
  Check 'session-start: no retro nag in a project without its own .claude/team' ($r.Out.Trim() -eq '') $r.Out
  # ... while a real project team folder below that home still works
  New-Item -ItemType Directory -Path "$newproj\.claude\team" -Force | Out-Null
  $json = '{"cwd":"' + $np + '","agent_type":"lead","tool_input":{"file_path":"' + $np + '/src/a.txt"}}'
  $env:AGENT_CREW_STRICT_MODE = '1'
  Check 'a real .claude/team in the project is found again' ((Invoke-Script "$fhHooks\guard-paths.ps1" @() $json).Exit -eq 2)
  $env:AGENT_CREW_STRICT_MODE = $null

  Section 'installers: 1.2.3 fixes'
  $h8 = Join-Path $Work 'home8'
  New-Item -ItemType Directory -Path "$h8\agents" -Force | Out-Null
  [System.IO.File]::WriteAllText("$h8\agents\lead.md", 'my own lead')
  [System.IO.File]::WriteAllText("$h8\settings.json", '{ "hooks": { "Stop": [ { "matcher": "x" } ], "PreToolUse": [ { "matcher": "Bash", "hooks": [ { "type": "command", "command": "echo mine" } ] } ] } }')
  foreach ($n in '1first', 'before-update', 'zz', '20200101') { [System.IO.File]::WriteAllText("$h8\settings.json.bak-$n", '{}') }
  $r = Invoke-Script $install @('-ClaudeHome', $h8)
  $s8 = Get-Content -Raw "$h8\settings.json" | ConvertFrom-Json
  Check 'install: a hook group without hooks is kept and the install completes' (($r.Exit -eq 0) -and ($s8.hooks.Stop[0].matcher -eq 'x') -and $s8.hooks.SessionStart) ($r.Out + $r.Err)
  $b8 = @(Get-ChildItem $h8 -Filter 'settings.json.bak-*' | ForEach-Object { $_.Name })
  Check 'install: the user''s own backups and the new one are kept' ($b8.Count -eq 5) ($b8 -join ' ')
  Check 'install: the CHANGELOG is installed' (Test-Path "$h8\agent-crew\CHANGELOG.md")
  Check 'install: no restart advice' ($r.Out -match 'No restart needed')
  $h9 = Join-Path $Work 'home9'
  New-Item -ItemType Directory -Path $h9 | Out-Null
  [System.IO.File]::WriteAllText("$h9\settings.json", '{ "hooks": [1, 2] }')
  $r = Invoke-Script $install @('-ClaudeHome', $h9)
  Check 'install: hooks that are not an object stop it before anything is copied' (($r.Exit -eq 1) -and -not (Test-Path "$h9\agent-crew") -and -not (Test-Path "$h9\agents")) $r.Out

  # install.sh over install.ps1 and back (needs Git Bash and a real Python 3; a fake pwsh, since only its presence counts)
  $gitExe = Get-Command git.exe -ErrorAction SilentlyContinue
  $bash = $null
  if ($gitExe) { foreach ($up in '..\..\bin\bash.exe', '..\bin\bash.exe', '..\..\..\bin\bash.exe') { $t = Join-Path (Split-Path -Parent $gitExe.Source) $up; if (-not $bash -and (Test-Path $t)) { $bash = [System.IO.Path]::GetFullPath($t) } } }
  $hasPy = $false
  $shFile = Join-Path $Work 'run.sh'
  function Bash([string]$Code) {
    [System.IO.File]::WriteAllText($shFile, $Code.Replace("`r`n", "`n") + "`n")
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $o = & $bash $shFile 2>&1; $x = $LASTEXITCODE } finally { $ErrorActionPreference = $eap }
    return [pscustomobject]@{ Exit = $x; Out = ($o -join "`n") }
  }
  $pyTest = 'do "$c" -c "import sys; sys.exit(sys.version_info[0] != 3)" >/dev/null 2>&1 && exit 0; done; exit 1'
  if ($bash) { $hasPy = ((Bash "for c in python3 python py; $pyTest").Exit -eq 0) }
  if ($bash -and $hasPy) {
    $fake = Join-Path $Work 'fakebin'
    New-Item -ItemType Directory -Path $fake | Out-Null
    foreach ($n in 'pwsh', 'python3') { [System.IO.File]::WriteAllText("$fake\$n", "#!/bin/sh`nexit $(if ($n -eq 'pwsh') { 0 } else { 49 })`n") }
    # The fake python3 fails like the Windows Store stub; `python` or `py` must be used instead.
    if ((Bash "for c in python py; $pyTest").Exit -ne 0) { Remove-Item "$fake\python3" }
    function Sh([string]$more) { return Bash ('PATH="$(cygpath -u ' + "'$fake'" + '):$PATH"; export PATH; sh "$(cygpath -u ' + "'$Root\install.sh'" + ')" --claude-home "$(cygpath -u ' + "'$h8'" + ')" ' + $more + ' 2>&1') }
    function Ours8 { $j = Get-Content -Raw "$h8\settings.json" | ConvertFrom-Json; $l = @(); if ($j.PSObject.Properties['hooks']) { foreach ($p in $j.hooks.PSObject.Properties) { foreach ($g in @($p.Value)) { foreach ($k in @($g.hooks)) { if ($k.command -match 'agent-crew') { $l += [string]$k.command } } } } }; return , $l }
    $n1 = (Ours8).Count
    $r = Sh ''
    $o2 = Ours8
    Check 'install.sh after install.ps1 replaces its hooks instead of doubling them (broken python3 skipped)' (($r.Exit -eq 0) -and ($o2.Count -eq $n1) -and (@($o2 | Where-Object { $_ -notmatch '^pwsh ' }).Count -eq 0)) "$n1 -> $($o2.Count) $($r.Out)"
    $rec8 = Get-Content -Raw "$h8\agent-crew\installed.json" | ConvertFrom-Json
    Check 'install.sh records its hook commands and the .new files' ((@($rec8.hookCommands).Count -gt 5) -and (@($rec8.newFiles) -contains 'agents/lead.md') -and (Test-Path "$h8\agents\lead.md.new")) ($rec8.newFiles -join ' ')
    $r = Invoke-Script $install @('-ClaudeHome', $h8)
    $o3 = Ours8
    Check 'install.ps1 after install.sh does the same' (($r.Exit -eq 0) -and ($o3.Count -eq $n1) -and (@($o3 | Where-Object { $_ -notmatch '^powershell ' }).Count -eq 0)) "$($o3.Count) $($r.Out)"
    $r = Sh '--uninstall'
    $s8 = Get-Content -Raw "$h8\settings.json" | ConvertFrom-Json
    Check 'install.sh --uninstall removes the hooks of install.ps1 and the .new files, keeps the user''s' (($r.Exit -eq 0) -and ((Ours8).Count -eq 0) -and ($s8.hooks.Stop[0].matcher -eq 'x') -and ($s8.hooks.PreToolUse[0].hooks[0].command -eq 'echo mine') -and -not (Test-Path "$h8\agents\lead.md.new") -and (Test-Path "$h8\agents\lead.md") -and -not (Test-Path "$h8\agent-crew")) $r.Out
  } else { Write-Host '  skip install.sh tests: no Git Bash or Python 3' }
  $r = Invoke-Script $install @('-ClaudeHome', $h8)
  $r = Invoke-Script $install @('-ClaudeHome', $h8, '-Uninstall')
  Check 'uninstall: the .new file next to the user''s own lead.md is removed, lead.md stays' (($r.Exit -eq 0) -and -not (Test-Path "$h8\agents\lead.md.new") -and (Test-Path "$h8\agents\lead.md")) $r.Out
  }
}
finally {
  # Junctions first, so recursive removal never follows them.
  foreach ($j in @(Get-ChildItem -LiteralPath $Work -Recurse -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue)) { & cmd.exe /c rmdir "$($j.FullName)" | Out-Null }
  Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
Write-Host ""
Write-Host ("{0} passed, {1} failed" -f $script:Passed, $script:Failed)
if ($script:Failed -gt 0) { exit 1 }
exit 0

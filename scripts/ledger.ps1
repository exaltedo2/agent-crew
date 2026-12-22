<#
.SYNOPSIS
  Token and cost ledger for a project's Claude Code transcripts, per agent type, model and effort.

.DESCRIPTION
  Reads <ProjectsRoot>\<slug>\*.jsonl (the main sessions) and
  <ProjectsRoot>\<slug>\<session>\subagents\agent-*.jsonl (+ sibling .meta.json with agentType,
  model, effort). Only assistant lines with a "usage" object are parsed. Streaming duplicates
  are removed per requestId (fallback message.id), keeping the record with the most output
  tokens. Cost = tokens x data\prices.json (override prefix, else family word, else default).

  The `subagent_tokens` figure in notifications is a context size, not spend. This is spend.

.PARAMETER Project       Project folder (default: current folder).
.PARAMETER ProjectsRoot  Where Claude Code keeps transcripts (default: $env:CLAUDE_CONFIG_DIR\projects when set, else $HOME\.claude\projects).
.PARAMETER Since         Only requests at or after this date/time (any format [datetime] reads).
.PARAMETER Session       Only this session id (the jsonl file name without extension).
.PARAMETER Alias         Rename agent types, "old=new" (for example bug-hunter=reviewer). Several allowed: -Alias a=b,c=d.
.PARAMETER Format        table (default), json or md.
.PARAMETER MainAgent     Name for the main thread. Default: the "agent" value of .claude\settings*.json, else "main".
.PARAMETER Prices        Path to a prices.json (default: ..\data\prices.json next to this script).
.PARAMETER LocalPrices   Optional user file merged over prices.json (default: <Claude config folder>\team\prices.local.json).
                         Its "families" entries add or replace families by name, its "overrides" are added, its "default" replaces the default.
.PARAMETER Mode          usage (default): each row's share of the total, weighted by model price (what matters under
                         subscription limits), no dollars. cost: also show estimated dollars.
#>
[CmdletBinding()]
param(
  [string]$Project = (Get-Location).Path,
  [string]$ProjectsRoot = (Join-Path $(if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }) 'projects'),
  [string]$Since,
  [string]$Session,
  [string[]]$Alias = @(),
  [ValidateSet('table', 'json', 'md')]
  [string]$Format = 'table',
  [string]$MainAgent,
  [string]$Prices,
  [string]$LocalPrices = (Join-Path $(if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }) 'team\prices.local.json'),
  [ValidateSet('usage', 'cost')]
  [string]$Mode = 'usage'
)

$ErrorActionPreference = 'Stop'

# ---------- helpers ----------

function Get-ProjectSlug([string]$Path) {
  # Claude Code names the transcript folder after the project path, every non-alphanumeric
  # character replaced by '-' (C:\work\app -> C--work-app). Known limit: Claude Code shortens and hashes
  # very long paths (over about 200 characters); such a project is not found here.
  $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
  return ($full -replace '[^A-Za-z0-9]', '-')
}

function Find-TranscriptFolder([string]$Root, [string]$ProjectPath) {
  $slug = Get-ProjectSlug $ProjectPath
  $direct = Join-Path $Root $slug
  if (Test-Path -LiteralPath $direct -PathType Container) { return $direct }
  if (Test-Path -LiteralPath $Root -PathType Container) {
    $hit = Get-ChildItem -LiteralPath $Root -Directory | Where-Object { $_.Name -ieq $slug } | Select-Object -First 1
    if ($hit) { return $hit.FullName }
  }
  return $null
}

function Get-MainAgentName([string]$ProjectPath) {
  foreach ($name in 'settings.local.json', 'settings.json') {
    $p = Join-Path $ProjectPath ".claude\$name"
    if (Test-Path -LiteralPath $p -PathType Leaf) {
      try {
        $j = [System.IO.File]::ReadAllText($p) | ConvertFrom-Json
        if ($j.agent) { return [string]$j.agent }
      } catch { }
    }
  }
  return 'main'
}

function Read-Meta([string]$JsonlPath) {
  $metaPath = [System.IO.Path]::ChangeExtension($JsonlPath, '.meta.json')
  if (Test-Path -LiteralPath $metaPath -PathType Leaf) {
    try { return ([System.IO.File]::ReadAllText($metaPath) | ConvertFrom-Json) } catch { }
  }
  return $null
}

function Get-PriceFor([string]$ModelId, $PriceTable) {
  # Returns @{ Price; Known }. Order: an override listing the exact id in "ids", then the longest
  # matching override prefix, then the first family whose match word is a whole word of the model id,
  # then the default (Known = false). No family names live in this script: they are all data.
  # Cloud ids are normalized first: "us.anthropic.claude-haiku-4-5-20251001-v1:0" (Bedrock) and
  # "claude-opus-4@20250514" (Vertex) are priced like "claude-haiku-4-5-20251001" and "claude-opus-4-20250514".
  $id = ([string]$ModelId).ToLowerInvariant().Trim()
  $id = $id -replace '^([a-z]{2,6}\.)?anthropic\.', '' -replace '-v\d+(:\d+)?$', '' -replace '\[[^\]]*\]$', '' -replace '@', '-'
  foreach ($entry in @($PriceTable.overrides)) {
    foreach ($x in @($entry.ids)) { if ($x -is [string] -and $id -eq $x.ToLowerInvariant()) { return @{ Price = $entry; Known = $true } } }
  }
  $best = $null; $bestLen = -1
  foreach ($entry in @($PriceTable.overrides)) {
    foreach ($prefix in @($entry.prefixes | Where-Object { $_ -is [string] -and $_.Trim() })) {
      $pl = ([string]$prefix).ToLowerInvariant()
      if ($id.StartsWith($pl) -and $pl.Length -gt $bestLen) { $best = $entry; $bestLen = $pl.Length }
    }
  }
  if ($best) { return @{ Price = $best; Known = $true } }
  $words = @($id -split '[^a-z0-9]+' | Where-Object { $_ })
  foreach ($fam in $PriceTable.families.PSObject.Properties) {
    foreach ($m in @($fam.Value.match)) {
      if ($words -contains ([string]$m).ToLowerInvariant()) { return @{ Price = $fam.Value; Known = $true } }
    }
  }
  return @{ Price = $PriceTable.default; Known = $false }
}

function Test-PriceEntry($Entry, [string]$Kind) {
  # An entry must carry the five prices as real numbers (a missing one would silently price at 0);
  # a family needs a non-empty "match" list, an override a non-empty "prefixes" list.
  if ($null -eq $Entry -or $Entry -isnot [pscustomobject]) { return "$Kind is not an object" }
  foreach ($f in 'input', 'output', 'cache_write_5m', 'cache_write_1h', 'cache_read') {
    $v = $Entry.$f
    if ($null -eq $v -or ($v -isnot [double] -and $v -isnot [int] -and $v -isnot [long] -and $v -isnot [decimal])) { return "$Kind has no numeric '$f'" }
  }
  if ($Kind -like 'family*') {
    $m = @($Entry.match | Where-Object { $_ -is [string] -and $_.Trim() })
    if ($m.Count -eq 0) { return "$Kind has no non-empty 'match' list" }
  }
  if ($Kind -like 'override*') {
    $m = @(@($Entry.prefixes) + @($Entry.ids) | Where-Object { $_ -is [string] -and $_.Trim() })
    if ($m.Count -eq 0) { return "$Kind has no non-empty 'prefixes' or 'ids' list" }
  }
  if ($null -ne $Entry.long_prompt) {
    $lp = $Entry.long_prompt
    if ($lp -isnot [pscustomobject]) { return "$Kind has a 'long_prompt' that is not an object" }
    foreach ($f in 'over_tokens', 'input', 'output', 'cache_write_5m', 'cache_write_1h', 'cache_read') {
      $v = $lp.$f
      if ($null -eq $v -or ($v -isnot [double] -and $v -isnot [int] -and $v -isnot [long] -and $v -isnot [decimal])) { return "$Kind has no numeric 'long_prompt.$f'" }
    }
  }
  return $null
}

function Merge-LocalPrices($Base, [string]$LocalPath, $Warn) {
  # Never throws: a broken local file is reported and the base prices stay as they are. A local
  # file can add or replace entries; it cannot delete a base entry.
  if (-not $LocalPath -or -not (Test-Path -LiteralPath $LocalPath -PathType Leaf)) { return }
  try {
    $loc = [System.IO.File]::ReadAllText($LocalPath) | ConvertFrom-Json
  } catch {
    $Warn.Add("WARNING: $LocalPath is not valid JSON ($($_.Exception.Message)); ignored, base prices only.")
    return
  }
  if ($loc -isnot [pscustomobject]) { $Warn.Add("WARNING: $LocalPath must hold a JSON object; ignored, base prices only."); return }
  if ($loc.default) {
    $why = Test-PriceEntry $loc.default 'default'
    if ($why) { $Warn.Add("WARNING: ${LocalPath}: $why; skipped.") } else { $Base.default = $loc.default }
  }
  if ($loc.families) {
    if ($loc.families -isnot [pscustomobject]) { $Warn.Add("WARNING: ${LocalPath}: 'families' must be an object; skipped.") }
    else {
      foreach ($f in $loc.families.PSObject.Properties) {
        $why = Test-PriceEntry $f.Value "family '$($f.Name)'"
        if ($why) { $Warn.Add("WARNING: ${LocalPath}: $why; skipped."); continue }
        $Base.families | Add-Member -NotePropertyName $f.Name -NotePropertyValue $f.Value -Force
      }
    }
  }
  if ($loc.overrides) {
    $good = @()
    $n = 0
    foreach ($o in @($loc.overrides)) {
      $n++
      $why = Test-PriceEntry $o "override #$n"
      if ($why) { $Warn.Add("WARNING: ${LocalPath}: $why; skipped.") } else { $good += $o }
    }
    $Base.overrides = @($good + @($Base.overrides))
  }
}

function Add-Request($Table, $Req) {
  # One record per request id. A copy in a subagent file wins over a copy in a main file (so the
  # result does not depend on read order); otherwise the record with the most output tokens wins
  # (streaming writes several), and the first one read wins a tie.
  if (-not $Table.ContainsKey($Req.Key)) { $Table[$Req.Key] = $Req; return }
  $old = $Table[$Req.Key]
  if ($Req.IsSub -ne $old.IsSub) {
    if ($Req.IsSub) { $Table[$Req.Key] = $Req }
    return
  }
  if ($Req.Out -gt $old.Out) { $Table[$Req.Key] = $Req }
}

function Read-Transcript {
  param([string]$Path, [string]$AgentType, [string]$MetaModel, [string]$MetaEffort,
        [string]$SessionId, [string]$AgentFile, [bool]$IsSub, $Table, [string]$SinceIso)
  $reader = New-Object System.IO.StreamReader($Path, (New-Object System.Text.UTF8Encoding($false)), $true, 1048576)
  $bad = 0
  try {
    while ($null -ne ($line = $reader.ReadLine())) {
      if (-not $line.Contains('"usage"')) { continue }
      if (-not $line.Contains('"assistant"')) { continue }
      try { $o = $line | ConvertFrom-Json } catch { $bad++; continue }
      if ($o.type -ne 'assistant' -or -not $o.message -or -not $o.message.usage) { continue }
      $model = [string]$o.message.model
      if ($model -eq '<synthetic>') { continue }
      if ($SinceIso) {
        # PowerShell 7 parses the timestamp into a date; compare the same ISO text in both versions.
        $ts = $o.timestamp
        if ($ts -is [datetime]) { $ts = $ts.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [System.Globalization.CultureInfo]::InvariantCulture) }
        if ([string]::CompareOrdinal([string]$ts, $SinceIso) -lt 0) { continue }
      }
      $u = $o.message.usage
      $key = [string]$o.requestId
      if (-not $key) { $key = [string]$o.message.id }
      if (-not $key) { $key = "$Path#$($o.uuid)" }

      $c5 = 0L; $c1 = 0L
      if ($u.cache_creation) {
        $c5 = [long]$u.cache_creation.ephemeral_5m_input_tokens
        $c1 = [long]$u.cache_creation.ephemeral_1h_input_tokens
      } else {
        $c5 = [long]$u.cache_creation_input_tokens
      }
      $effort = $MetaEffort
      if (-not $effort) { $effort = [string]$o.effort }
      if (-not $effort) { $effort = [string]$o.perTurnEffort }
      if (-not $effort) { $effort = 'default' }
      $groupModel = $MetaModel
      if (-not $groupModel) { $groupModel = $model }

      Add-Request $Table ([pscustomobject]@{
          Key = $key; Agent = $AgentType; Model = $groupModel; PriceModel = $model; Effort = $effort
          Session = $SessionId; AgentFile = $AgentFile; IsSub = $IsSub
          In = [long]$u.input_tokens; Out = [long]$u.output_tokens
          C5 = $c5; C1 = $c1; CR = [long]$u.cache_read_input_tokens
        })
    }
  } finally {
    $reader.Dispose()
  }
  return $bad
}

function Format-Money([double]$v) { return [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:N2}', $v) }
function Format-Num([long]$v) { return [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:N0}', $v) }

function Join-Cells([object[]]$Cells, [int[]]$Widths, [bool[]]$Right) {
  $parts = for ($i = 0; $i -lt $Cells.Count; $i++) {
    $s = [string]$Cells[$i]
    if ($Right[$i]) { $s.PadLeft($Widths[$i]) } else { $s.PadRight($Widths[$i]) }
  }
  return ($parts -join '  ')
}

function Format-TextTable([string[]]$Headers, [object[][]]$Rows, [bool[]]$Right) {
  $w = @(0) * $Headers.Count
  for ($i = 0; $i -lt $Headers.Count; $i++) { $w[$i] = $Headers[$i].Length }
  foreach ($r in $Rows) { for ($i = 0; $i -lt $r.Count; $i++) { $w[$i] = [Math]::Max($w[$i], ([string]$r[$i]).Length) } }
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add((Join-Cells $Headers $w $Right))
  $out.Add((($w | ForEach-Object { '-' * $_ }) -join '  '))
  foreach ($r in $Rows) { $out.Add((Join-Cells $r $w $Right)) }
  return $out
}

function Format-MdTable([string[]]$Headers, [object[][]]$Rows, [bool[]]$Right) {
  $out = New-Object System.Collections.Generic.List[string]
  $out.Add('| ' + ($Headers -join ' | ') + ' |')
  $out.Add('|' + ((0..($Headers.Count - 1) | ForEach-Object { if ($Right[$_]) { '---:' } else { '---' } }) -join '|') + '|')
  foreach ($r in $Rows) { $out.Add('| ' + (($r | ForEach-Object { [string]$_ }) -join ' | ') + ' |') }
  return $out
}

# ---------- locate ----------

$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $Prices) { $Prices = Join-Path (Split-Path -Parent $scriptRoot) 'data\prices.json' }
$priceTable = [System.IO.File]::ReadAllText($Prices) | ConvertFrom-Json
$localWarnings = New-Object System.Collections.Generic.List[string]
Merge-LocalPrices $priceTable $LocalPrices $localWarnings

if (-not $MainAgent) { $MainAgent = Get-MainAgentName $Project }

$aliasMap = @{}
foreach ($a in $Alias) {
  foreach ($pair in ($a -split ',')) {
    if ($pair -match '^\s*([^=]+)=(.+?)\s*$') { $aliasMap[$Matches[1].Trim()] = $Matches[2].Trim() }
  }
}

$sinceIso = $null
if ($Since) { $sinceIso = ([datetime]::Parse($Since)).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ') }

$folder = Find-TranscriptFolder $ProjectsRoot $Project
if (-not $folder) {
  [Console]::Error.WriteLine("ledger: no transcript folder for '$Project' under '$ProjectsRoot' (expected '$(Get-ProjectSlug $Project)').")
  exit 1
}

# ---------- read ----------

$requests = @{}
$bad = 0
$spawnFiles = New-Object System.Collections.Generic.HashSet[string]

foreach ($main in (Get-ChildItem -LiteralPath $folder -Filter '*.jsonl' -File | Sort-Object Name)) {
  $sid = [System.IO.Path]::GetFileNameWithoutExtension($main.Name)
  if ($Session -and $sid -ne $Session) { continue }
  $bad += Read-Transcript -Path $main.FullName -AgentType $MainAgent -MetaModel $null -MetaEffort $null `
    -SessionId $sid -AgentFile $main.Name -IsSub $false -Table $requests -SinceIso $sinceIso

  $subDir = Join-Path $folder (Join-Path $sid 'subagents')
  if (Test-Path -LiteralPath $subDir -PathType Container) {
    foreach ($sub in (Get-ChildItem -LiteralPath $subDir -Filter 'agent-*.jsonl' -File | Sort-Object Name)) {
      $meta = Read-Meta $sub.FullName
      $type = if ($meta -and $meta.agentType) { [string]$meta.agentType } else { 'unknown' }
      # A stand-in: the lead ran an agent this chat had not loaded as general-purpose, description "[<name>] ...".
      if ($type -in @('general-purpose', 'claude') -and $meta -and $meta.description -and ([string]$meta.description) -match '^\s*\[([A-Za-z0-9][\w.-]*)\]') {
        $type = $Matches[1].ToLowerInvariant()
      }
      $mm = if ($meta -and $meta.model) { [string]$meta.model } else { $null }
      $me = if ($meta -and $meta.effort) { [string]$meta.effort } else { $null }
      $bad += Read-Transcript -Path $sub.FullName -AgentType $type -MetaModel $mm -MetaEffort $me `
        -SessionId $sid -AgentFile $sub.Name -IsSub $true -Table $requests -SinceIso $sinceIso
    }
  }
}

# ---------- aggregate ----------

$unknownModels = New-Object System.Collections.Generic.HashSet[string]
$rows = @{}      # agent|model|effort -> row
$spawns = @{}    # agent -> set of agent files
foreach ($r in $requests.Values) {
  $agent = $r.Agent
  if ($aliasMap.ContainsKey($agent)) { $agent = $aliasMap[$agent] }
  $k = "$agent|$($r.Model)|$($r.Effort)"
  if (-not $rows.ContainsKey($k)) {
    $rows[$k] = [pscustomobject]@{ Agent = $agent; Model = $r.Model; Effort = $r.Effort; Spawns = 0
      Input = 0L; CacheWrite5m = 0L; CacheWrite1h = 0L; CacheRead = 0L; Output = 0L; Cost = 0.0; _files = (New-Object System.Collections.Generic.HashSet[string]) }
  }
  $row = $rows[$k]
  $row.Input += $r.In; $row.CacheWrite5m += $r.C5; $row.CacheWrite1h += $r.C1
  $row.CacheRead += $r.CR; $row.Output += $r.Out
  [void]$row._files.Add("$($r.Session)/$($r.AgentFile)")
  if (-not $spawns.ContainsKey($agent)) { $spawns[$agent] = New-Object System.Collections.Generic.HashSet[string] }
  [void]$spawns[$agent].Add("$($r.Session)/$($r.AgentFile)")

  # The model of the message is what ran; the meta model (an alias such as "sonnet") is the fallback.
  $hit = Get-PriceFor $r.PriceModel $priceTable
  if (-not $hit.Known -and $r.Model -ne $r.PriceModel) {
    $alt = Get-PriceFor $r.Model $priceTable
    if ($alt.Known) { $hit = $alt }
  }
  $p = $hit.Price
  # Prompt-length tiers (Haiku 5.5): a request whose whole prompt, cache reads and writes included, is
  # over the threshold pays the long_prompt prices. Each request is priced on its own.
  if ($p.long_prompt -and ($r.In + $r.C5 + $r.C1 + $r.CR) -gt [double]$p.long_prompt.over_tokens) { $p = $p.long_prompt }
  if (-not $hit.Known) { [void]$unknownModels.Add($(if ($r.PriceModel) { [string]$r.PriceModel } else { '(none)' })) }
  $row.Cost += ($r.In * $p.input + $r.Out * $p.output + $r.C5 * $p.cache_write_5m + $r.C1 * $p.cache_write_1h + $r.CR * $p.cache_read) / 1e6
}
foreach ($row in $rows.Values) { $row.Spawns = $row._files.Count }

$detail = @($rows.Values | Sort-Object Cost -Descending | ForEach-Object {
    [pscustomobject]@{ Agent = $_.Agent; Model = $_.Model; Effort = $_.Effort; Spawns = $_.Spawns
      Input = $_.Input; CacheWrite5m = $_.CacheWrite5m; CacheWrite1h = $_.CacheWrite1h; CacheRead = $_.CacheRead
      Output = $_.Output; Cost = [Math]::Round($_.Cost, 6) } })

$byAgent = @($detail | Group-Object Agent | ForEach-Object {
    $g = $_.Group
    [pscustomobject]@{
      Agent = $_.Name; Spawns = $spawns[$_.Name].Count
      Input = ($g | Measure-Object Input -Sum).Sum
      CacheWrite = ($g | Measure-Object CacheWrite5m -Sum).Sum + ($g | Measure-Object CacheWrite1h -Sum).Sum
      CacheRead = ($g | Measure-Object CacheRead -Sum).Sum
      Output = ($g | Measure-Object Output -Sum).Sum
      Cost = [Math]::Round(($g | Measure-Object Cost -Sum).Sum, 6)
    } } | Sort-Object Cost -Descending)

$total = [Math]::Round((@($detail) | Measure-Object Cost -Sum).Sum, 6)
# Share = weighted cost of the row / total. Weighted by model price, so it tracks subscription usage.
foreach ($d in @($detail) + @($byAgent)) {
  $share = 0.0
  if ($total -gt 0) { $share = [Math]::Round(100.0 * $d.Cost / $total, 2) }
  $d | Add-Member -NotePropertyName Share -NotePropertyValue $share
}

# ---------- output ----------

# Warnings come first so nobody reads the totals without them.
$warnings = New-Object System.Collections.Generic.List[string]
foreach ($lw in $localWarnings) { $warnings.Add($lw) }
if ($bad -gt 0) { $warnings.Add("WARNING: $bad line(s) could not be parsed (for example lines over 2 MB) and are NOT counted: the totals are too low.") }
if ($unknownModels.Count -gt 0) { $warnings.Add('WARNING: unknown model family in ' + (($unknownModels | Sort-Object) -join ', ') + ': priced with the rough default weight. To price it, add a family (a "match" word from the model id plus prices) to team/prices.local.json in the Claude config folder (see docs/models-and-cost.md).') }
if ($Mode -eq 'cost') {
  $warnings.Add("Costs are ESTIMATES from the agent-crew data folder prices.json (as of $($priceTable.as_of), status: $($priceTable.status)). Token counts are exact.")
} else {
  $warnings.Add("Shares are ESTIMATES weighted by model prices from prices.json (as of $($priceTable.as_of), status: $($priceTable.status)). Token counts are exact.")
}

if ($Format -eq 'json') {
  [pscustomobject]@{
    project = $Project; transcriptFolder = $folder; requests = $requests.Count
    estimated = $true
    totalCostUsd = $total; pricesAsOf = $priceTable.as_of; pricesStatus = $priceTable.status
    mode = $Mode; unknownModels = @($unknownModels); unparsedLines = $bad
    warnings = @($warnings)
    byAgent = $byAgent; rows = $detail
  } | ConvertTo-Json -Depth 6
  exit 0
}

$cost = ($Mode -eq 'cost')
$hAgent = @('Agent', 'Spawns', 'Input', 'CacheWrite', 'CacheRead', 'Output'); $rAgent = @($false, $true, $true, $true, $true, $true)
$hDetail = @('Agent', 'Model', 'Effort', 'Spawns', 'Input', 'CacheW 5m', 'CacheW 1h', 'CacheRead', 'Output'); $rDetail = @($false, $false, $false, $true, $true, $true, $true, $true, $true)
if ($cost) { $hAgent += 'Est. cost USD'; $rAgent += $true; $hDetail += 'Est. cost USD'; $rDetail += $true }
$hAgent += 'Share %'; $rAgent += $true; $hDetail += 'Share %'; $rDetail += $true
function Format-Share([double]$v) { return [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:N1}', $v) }
$dataAgent = @($byAgent | ForEach-Object {
    $c = @($_.Agent, $_.Spawns, (Format-Num $_.Input), (Format-Num $_.CacheWrite), (Format-Num $_.CacheRead), (Format-Num $_.Output))
    if ($cost) { $c += (Format-Money $_.Cost) }
    $c += (Format-Share $_.Share); , $c })
$dataDetail = @($detail | ForEach-Object {
    $c = @($_.Agent, $_.Model, $_.Effort, $_.Spawns, (Format-Num $_.Input), (Format-Num $_.CacheWrite5m), (Format-Num $_.CacheWrite1h), (Format-Num $_.CacheRead), (Format-Num $_.Output))
    if ($cost) { $c += (Format-Money $_.Cost) }
    $c += (Format-Share $_.Share); , $c })
$title = 'Estimated cost'
if (-not $cost) { $title = 'Share of usage (weighted by model price; subscription limits)' }

$lines = New-Object System.Collections.Generic.List[string]
if ($Format -eq 'md') {
  foreach ($w in $warnings) { $lines.Add("> $w"); $lines.Add('') }
  if ($cost) { $lines.Add("**Total (estimated): `$$(Format-Money $total)** over $($requests.Count) requests") } else { $lines.Add("**$title**, $($requests.Count) requests") }
  $lines.Add('')
  $lines.Add('By agent type')
  $lines.Add('')
  $lines.AddRange([string[]](Format-MdTable $hAgent $dataAgent $rAgent))
  $lines.Add('')
  $lines.Add('By agent type, model and effort')
  $lines.Add('')
  $lines.AddRange([string[]](Format-MdTable $hDetail $dataDetail $rDetail))
} else {
  foreach ($w in $warnings) { $lines.Add($w) }
  $lines.Add('')
  $lines.Add("Project:  $Project")
  if ($cost) { $lines.Add("Requests: $($requests.Count)   Total (estimated): `$$(Format-Money $total)") } else { $lines.Add("Requests: $($requests.Count)"); $lines.Add($title) }
  $lines.Add('')
  $lines.Add('By agent type')
  $lines.AddRange([string[]](Format-TextTable $hAgent $dataAgent $rAgent))
  $lines.Add('')
  $lines.Add('By agent type, model and effort')
  $lines.AddRange([string[]](Format-TextTable $hDetail $dataDetail $rDetail))
}
$lines | ForEach-Object { Write-Output $_ }

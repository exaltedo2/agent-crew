<#
.SYNOPSIS
  Shared helpers for the agent-crew hooks and scripts (dot-source this file).
  Windows PowerShell 5.1 and PowerShell 7 compatible. No output when dot-sourced.
#>

# Line caps of the team files. The retro prunes files back under these.
$script:CrewCaps = [ordered]@{ 'state.md' = 50; 'routing.md' = 150; 'roster.md' = 80 }
# state.md is re-read after every compaction: besides its line cap it has a size cap (a line cap alone is beaten by
# very long lines) and a per-line soft limit.
$script:StateMaxChars = 5000
$script:StateMaxLineChars = 200
$script:CrewMaxActiveAgents = 7
# Agents that may write only into .claude/team/reports/ (PROJECT.md report_only_agents adds to it).
$script:CrewReportOnlyAgents = @('thinker', 'architect', 'optimizer', 'reviewer', 'ui-reviewer', 'security-reviewer', 'perf-profiler')
# Shared notes (.claude/team/shared/<topic>.md): body lines one agent receives at most, and the total of the
# notes meant for every agent (`for: [all]`). Over a cap the hook lists the rest by path; check-team warns.
$script:SharedMaxLinesPerAgent = 150
$script:SharedMaxLinesAll = 60
# Claude Code's built-in subagent types: valid names in a shared note's `for:` list.
$script:BuiltinAgentTypes = @('general-purpose', 'explore', 'plan', 'statusline-setup', 'claude-code-guide')

function Read-StdinText {
  # Reads all of stdin as UTF-8. Returns '' when there is none.
  try {
    $stream = [Console]::OpenStandardInput()
    $reader = New-Object System.IO.StreamReader($stream, (New-Object System.Text.UTF8Encoding($false)))
    return $reader.ReadToEnd()
  } catch {
    return ''
  }
}

function ConvertFrom-HookText {
  param([string]$Text)
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  try { return ($Text | ConvertFrom-Json) } catch { return $null }
}

function ConvertTo-AsciiJson {
  # Compressed JSON with every non-ASCII character escaped as \uXXXX: hook stdout is written in the console
  # code page (cp857, cp1252, ...), which would mangle Turkish or other non-ASCII text in additionalContext.
  param([object]$Value, [int]$Depth = 4)
  $j = $Value | ConvertTo-Json -Compress -Depth $Depth
  $sb = New-Object System.Text.StringBuilder
  foreach ($ch in $j.ToCharArray()) {
    if ([int]$ch -gt 127) { [void]$sb.Append('\u').Append(([int]$ch).ToString('x4')) } else { [void]$sb.Append($ch) }
  }
  return $sb.ToString()
}

function Set-HookOutputUtf8 {
  # Plain-text hook output (SessionStart) in UTF-8 instead of the console code page; fails open.
  try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
}

function Read-HookInput {
  # Reads the hook JSON from stdin as UTF-8. Returns $null when there is none or it is invalid.
  return (ConvertFrom-HookText (Read-StdinText))
}

function Get-UserClaudeDirs {
  # The user-wide Claude folders (they hold team/USER.md; they are never a project's team folder).
  $dirs = New-Object System.Collections.Generic.List[string]
  try {
    if ($HOME) { $dirs.Add([System.IO.Path]::GetFullPath((Join-Path $HOME '.claude'))) }
    if ($env:CLAUDE_CONFIG_DIR) { $dirs.Add([System.IO.Path]::GetFullPath($env:CLAUDE_CONFIG_DIR)) }
    # This script lives in the agent-crew folder inside the Claude home when installed.
    $crew = Split-Path -Parent $PSScriptRoot
    if ((Split-Path -Leaf $crew) -eq 'agent-crew' -and [System.IO.File]::Exists((Join-Path $crew 'installed.json'))) { $dirs.Add([System.IO.Path]::GetFullPath((Split-Path -Parent $crew))) }
  } catch { }
  return @($dirs | ForEach-Object { $_.TrimEnd([char]92, [char]47).ToLowerInvariant() })
}

function Get-LongPath {
  # Expands 8.3 short names (PROGRA~1) so a short alias cannot dodge a path comparison. For a file that
  # does not exist yet the existing parent is expanded. Short names always contain '~', so paths without
  # one are returned at once (no cost). With -Strict a failure throws instead of returning the input.
  param([string]$Path, [switch]$Strict)
  if ($Path.IndexOf('~') -lt 0) { return $Path }
  try {
    if (-not ('Crew.Native' -as [type])) {
      Add-Type -Namespace Crew -Name Native -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern uint GetLongPathName(string s, System.Text.StringBuilder b, uint n);'
    }
    $full = [System.IO.Path]::GetFullPath($Path)
    $existing = $full
    $rest = @()
    while ($existing -and -not (Test-Path -LiteralPath $existing)) {
      $rest = @(Split-Path -Leaf $existing) + $rest
      $existing = Split-Path -Parent $existing
    }
    if (-not $existing) { return $full }
    $sb = New-Object System.Text.StringBuilder 32768
    if ([Crew.Native]::GetLongPathName($existing, $sb, 32768) -gt 0) { $existing = $sb.ToString() }
    elseif ($Strict) { throw "GetLongPathName failed for $existing" }
    foreach ($r in $rest) { $existing = Join-Path $existing $r }
    return $existing
  } catch {
    if ($Strict) { throw }
    return $Path
  }
}

function Get-UserClaudeSlashDirs {
  # Every user-wide Claude folder as a slash path (long names, symlinks resolved).
  $out = New-Object System.Collections.Generic.List[string]
  $all = @(Get-UserClaudeDirs)
  if ($HOME) { $all += (Join-Path $HOME '.claude') }
  foreach ($d in $all) {
    $x = (ConvertTo-SlashPath (Resolve-RealPath (Get-LongPath $d))).TrimEnd('/')
    if (-not $out.Contains($x)) { $out.Add($x) }
  }
  return @($out)
}

function Test-UserLeadDeniedPath {
  # String-only part of the rules for what a user lead_writable glob can never grant (slash path, no
  # filesystem access): settings, hooks, agents, PROJECT.md, ~/.claude beyond notes/, code-execution spots.
  param([string]$Path)
  $p = (ConvertTo-SlashPath $Path).TrimEnd('/')
  if ($p -match '(?i)(^|/)settings[^/]*\.json$') { return $true }
  if ($p -match '(?i)(^|/)(hooks|agents)(/|$)') { return $true }
  if ($p -match '(?i)(^|/)PROJECT\.md$') { return $true }
  if ($p -match '(?i)(^|/)\.claude\.json$') { return $true }
  # Shell profiles, ssh, startup folders, git config: files that run code or hold keys.
  if ($p -match '(?i)(^|/)(\.ssh|WindowsPowerShell|PowerShell|startup)(/|$)') { return $true }
  if ($p -match '(?i)(^|/)\.config/(powershell|git|gh)(/|$)') { return $true }
  # Credential stores: tokens and passwords, never a place for the lead's personal edits.
  if ($p -match '(?i)(^|/)(\.aws|\.netrc|\.npmrc|\.git-credentials)(/|$)') { return $true }
  if ($p -match '(?i)(^|/)\.docker/config\.json$') { return $true }
  if ($p -match '(?i)(^|/)\.(bashrc|bash_profile|bash_login|bash_logout|zshrc|zshenv|zprofile|zlogin|profile|gitconfig|inputrc)$') { return $true }
  if ($p -match '(?i)(^|/)[^/]*profile\.ps1$') { return $true }
  foreach ($d in (Get-UserClaudeSlashDirs)) {
    $inside = $p.Equals($d, [System.StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($d + '/', [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $inside) { continue }
    $notes = $d + '/notes'
    if ($p.Equals($notes, [System.StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($notes + '/', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
    return $true
  }
  return $false
}

function Expand-UserGlob([string]$Glob) {
  $t = (ConvertTo-SlashPath $Glob.Trim())
  if ($t -eq '~' -or $t.StartsWith('~/')) { $t = (ConvertTo-SlashPath $HOME).TrimEnd('/') + $t.Substring(1) }
  return $t
}

function Get-UserLeadGlobProblem {
  # Why a USER.md lead_writable entry is refused (the guard ignores it), or $null when it is usable.
  param([string]$Glob)
  $raw = $Glob.Trim()
  $t = ConvertTo-SlashPath $raw
  if ($t -notmatch '^(~(/|$)|/|[A-Za-z]:/)') { return 'it is not absolute or ~-relative' }
  $t = Expand-UserGlob $raw
  $wild = $t.IndexOfAny([char[]]@('*', '?'))
  $prefix = if ($wild -lt 0) { $t } else { $t.Substring(0, $wild) }
  if ($wild -ge 0 -and -not $prefix.EndsWith('/')) { $prefix = $prefix.Substring(0, [Math]::Max(0, $prefix.LastIndexOf('/') + 1)) }
  $prefix = $prefix.TrimEnd('/')
  $home1 = (ConvertTo-SlashPath $HOME).TrimEnd('/')
  if ($prefix -eq '' -or $prefix -match '^[A-Za-z]:$') { return 'its fixed start is empty or a drive root' }
  if ($prefix.Equals($home1, [System.StringComparison]::OrdinalIgnoreCase) -or $home1.StartsWith($prefix + '/', [System.StringComparison]::OrdinalIgnoreCase)) {
    return 'its fixed start is the home folder or a folder above it'
  }
  if (Test-UserLeadDeniedPath $prefix) { return 'it names settings, hooks, agent files, PROJECT.md, other ~/.claude content (only ~/.claude/notes/** is possible) or a code-execution spot' }
  return $null
}

function Test-StrictMode {
  # $true in strict mode: `strict_mode: true` in the front matter of the project's .claude/team/PROJECT.md or of the
  # user's team/USER.md, or AGENT_CREW_STRICT_MODE=1. Then the lead only orchestrates (guard-paths keeps it to the
  # team files) and the report-only agents write only reports. Off by default: the standard mode guides, it does not
  # forbid.
  param([string]$Root, [switch]$FilesOnly)
  if (-not $FilesOnly -and [Environment]::GetEnvironmentVariable('AGENT_CREW_STRICT_MODE') -eq '1') { return $true }
  $isTrue = { param($v) ([string]$v).Trim().ToLowerInvariant() -in @('true', 'yes', '1', 'on') }
  if ($Root) {
    $p = Get-FrontMatter (Join-Path $Root '.claude/team/PROJECT.md')
    if (& $isTrue $p['strict_mode']) { return $true }
  }
  foreach ($userDir in (Get-UserClaudeDirs)) {
    $u = Get-FrontMatter (Join-Path $userDir 'team/USER.md')
    if (& $isTrue $u['strict_mode']) { return $true }
  }
  return $false
}

function Get-UserLeadWritable {
  # The optional `lead_writable` list in the front matter of <user .claude>/team/USER.md, as slash globs
  # with `~` expanded to the home folder. Refused entries (see Get-UserLeadGlobProblem) are dropped.
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($userDir in (Get-UserClaudeDirs)) {
    $user = Get-FrontMatter (Join-Path $userDir 'team/USER.md')
    foreach ($g in @($user['lead_writable'])) {
      if ([string]::IsNullOrWhiteSpace($g)) { continue }
      if (Get-UserLeadGlobProblem $g) { continue }
      $out.Add((Expand-UserGlob $g))
    }
  }
  return @($out)
}

function Test-UserLeadForbidden {
  # True for a path (long, real) the lead may never write through a user lead_writable glob: the string
  # rules above plus anything inside a git repository (work tree or bare).
  param([string]$FullPath)
  if (Test-UserLeadDeniedPath $FullPath) { return $true }
  $dir = Split-Path -Parent $FullPath
  while ($dir) {
    if ([System.IO.Directory]::Exists((Join-Path $dir '.git')) -or [System.IO.File]::Exists((Join-Path $dir '.git'))) { return $true }
    if ([System.IO.File]::Exists((Join-Path $dir 'HEAD')) -and [System.IO.Directory]::Exists((Join-Path $dir 'objects')) -and [System.IO.Directory]::Exists((Join-Path $dir 'refs'))) { return $true }
    $parent = Split-Path -Parent $dir
    if ([string]::IsNullOrEmpty($parent) -or $parent -eq $dir) { break }
    $dir = $parent
  }
  return $false
}

function Test-UserLeadWritable {
  # Throws on any internal problem: the caller must treat that as "denied".
  param([string]$FullPath)
  $globs = @(Get-UserLeadWritable)
  if ($globs.Count -eq 0) { return $false }
  $real = Resolve-RealPath (Get-LongPath $FullPath -Strict)
  if (Test-UserLeadForbidden $real) { return $false }
  return (Test-GlobMatch -RelPath ((ConvertTo-SlashPath $real).TrimStart('/')) -Globs $globs)
}

function Resolve-RealPath {
  # Absolute path with junctions / symlinks resolved in every component (also parent folders), so a
  # link inside an allowed folder cannot lead outside it. Components that do not exist are kept as they are.
  param([string]$Path, [int]$Depth = 0)
  $full = [System.IO.Path]::GetFullPath($Path)
  if ($Depth -gt 16) { return $full }
  $root = [System.IO.Path]::GetPathRoot($full)
  $parts = @($full.Substring($root.Length).Split([char[]]@([char]92, [char]47), [System.StringSplitOptions]::RemoveEmptyEntries))
  $cur = $root
  for ($i = 0; $i -lt $parts.Length; $i++) {
    $next = [System.IO.Path]::Combine($cur, $parts[$i])
    $isLink = $false
    try { $isLink = (([System.IO.File]::GetAttributes($next) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) } catch { }
    if ($isLink) {
      $target = $null
      try { $target = @((Get-Item -LiteralPath $next -Force).Target)[0] } catch { }
      if ($target) {
        $target = [string]$target
        if ($target.Length -gt 4 -and $target[0] -eq [char]92 -and $target[1] -eq [char]63 -and $target[2] -eq [char]63 -and $target[3] -eq [char]92) { $target = $target.Substring(4) }
        if (-not [System.IO.Path]::IsPathRooted($target)) { $target = [System.IO.Path]::Combine($cur, $target) }
        if ($i + 1 -lt $parts.Length) { $target = [System.IO.Path]::Combine($target, ($parts[($i + 1)..($parts.Length - 1)] -join [string][char]92)) }
        return (Resolve-RealPath -Path $target -Depth ($Depth + 1))
      }
    }
    $cur = $next
  }
  return $cur
}

function Find-TeamRoot {
  # Walks up from $Start to the first folder that contains .claude/team, skipping the user-wide
  # ~/.claude folder (it holds team/USER.md but is not a project). Returns $null if none.
  param([string]$Start)
  if ([string]::IsNullOrWhiteSpace($Start)) { return $null }
  try { $dir = [System.IO.Path]::GetFullPath($Start) } catch { return $null }
  $userDirs = Get-UserClaudeDirs
  while ($dir) {
    $claude = (Join-Path $dir '.claude')
    if ([System.IO.Directory]::Exists((Join-Path $claude 'team')) -and
        ($userDirs -notcontains $claude.TrimEnd([char]92, [char]47).ToLowerInvariant())) { return $dir }
    $parent = Split-Path -Parent $dir
    if ([string]::IsNullOrEmpty($parent) -or $parent -eq $dir) { break }
    $dir = $parent
  }
  return $null
}

function ConvertTo-SlashPath {
  param([string]$Path)
  return ($Path -replace '\\', '/')
}

function Get-RelativeToRoot {
  # Returns the path of $File relative to $Root with forward slashes, or $null if it is outside.
  param([string]$Root, [string]$File, [string]$Cwd)
  if ([string]::IsNullOrWhiteSpace($File)) { return $null }
  try {
    if (-not [System.IO.Path]::IsPathRooted($File)) { $File = Join-Path $Cwd $File }
    $full = ConvertTo-SlashPath ([System.IO.Path]::GetFullPath($File))
    $rootFull = (ConvertTo-SlashPath ([System.IO.Path]::GetFullPath($Root))).TrimEnd('/') + '/'
  } catch { return $null }
  if ($full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    return $full.Substring($rootFull.Length)
  }
  return $null
}

function Remove-YamlComment {
  # The value without a trailing YAML comment: a `#` at the start or after white space, outside quotes.
  param([string]$Value)
  $quote = [char]0; $prev = ' '
  for ($i = 0; $i -lt $Value.Length; $i++) {
    $ch = $Value[$i]
    if ($quote -ne [char]0) { if ($ch -eq $quote) { $quote = [char]0 } }
    elseif (($ch -eq '"' -or $ch -eq "'") -and ([char]::IsWhiteSpace($prev) -or $prev -eq '[' -or $prev -eq ',')) { $quote = $ch }
    elseif ($ch -eq '#' -and [char]::IsWhiteSpace($prev)) { return $Value.Substring(0, $i).TrimEnd() }
    $prev = $ch
  }
  return $Value
}

function Get-FrontMatter {
  # Minimal YAML front matter reader: `key: value`, `key: [a, b]`, and block lists (`- item`).
  # Returns an ordered hashtable; list values are string arrays. Empty/missing file -> empty table.
  param([string]$Path)
  $result = [ordered]@{}
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }
  $lines = [System.IO.File]::ReadAllLines($Path)
  if ($lines.Length -eq 0 -or $lines[0].Trim() -ne '---') { return $result }
  $currentKey = $null
  for ($i = 1; $i -lt $lines.Length; $i++) {
    $line = $lines[$i]
    if ($line.Trim() -eq '---') { break }
    if ($line -match '^\s*#' -or [string]::IsNullOrWhiteSpace($line)) { continue }
    if ($line -match '^\s+-\s*(.*)$' -and $currentKey) {
      $item = (Remove-YamlComment $Matches[1]).Trim().Trim('"').Trim("'")
      $result[$currentKey] = @($result[$currentKey]) + @($item)
      continue
    }
    if ($line -match '^([A-Za-z0-9_\-]+):\s*(.*)$') {
      $currentKey = $Matches[1]
      $value = (Remove-YamlComment $Matches[2]).Trim()
      if ($value -eq '') {
        $result[$currentKey] = @()
      } elseif ($value -match '^\[(.*)\]$') {
        $inner = $Matches[1].Trim()
        if ($inner -eq '') { $result[$currentKey] = @() }
        else { $result[$currentKey] = @($inner -split ',' | ForEach-Object { $_.Trim().Trim('"').Trim("'") }) }
      } else {
        $result[$currentKey] = $value.Trim('"').Trim("'")
      }
    }
  }
  return $result
}

function ConvertTo-GlobRegex {
  # `**` matches anything, `*` matches within one folder, `?` one character. Case-insensitive use.
  param([string]$Glob)
  $g = (ConvertTo-SlashPath $Glob).TrimStart('/')
  if ($g.StartsWith('./')) { $g = $g.Substring(2) }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('^')
  for ($i = 0; $i -lt $g.Length; $i++) {
    $c = $g[$i]
    if ($c -eq '*') {
      if ($i + 1 -lt $g.Length -and $g[$i + 1] -eq '*') {
        $i++
        if ($i + 1 -lt $g.Length -and $g[$i + 1] -eq '/') { $i++; [void]$sb.Append('(?:.*/)?') }
        else { [void]$sb.Append('.*') }
      } else { [void]$sb.Append('[^/]*') }
    } elseif ($c -eq '?') {
      [void]$sb.Append('[^/]')
    } else {
      [void]$sb.Append([regex]::Escape([string]$c))
    }
  }
  [void]$sb.Append('$')
  return $sb.ToString()
}

function Test-GlobMatch {
  param([string]$RelPath, [string[]]$Globs)
  foreach ($glob in @($Globs)) {
    if ([string]::IsNullOrWhiteSpace($glob)) { continue }
    if ($RelPath -match ('(?i)' + (ConvertTo-GlobRegex $glob))) { return $true }
  }
  return $false
}

function Get-LineCount {
  param([string]$Path)
  return [System.IO.File]::ReadAllLines($Path).Length
}

function Get-CapViolations {
  # Returns strings like "state.md has 61 lines (cap 50)" for each capped file over its cap.
  param([string]$TeamDir)
  $out = @()
  foreach ($name in $script:CrewCaps.Keys) {
    $path = Join-Path $TeamDir $name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
      $count = Get-LineCount $path
      if ($count -gt $script:CrewCaps[$name]) {
        $out += ("{0} has {1} lines (cap {2})" -f $name, $count, $script:CrewCaps[$name])
      }
      if ($name -eq 'state.md') {
        $chars = ([System.IO.File]::ReadAllText($path)).Length
        if ($chars -gt $script:StateMaxChars) { $out += ("state.md has {0} characters (cap {1})" -f $chars, $script:StateMaxChars) }
      }
    }
  }
  return $out
}

function Get-StateLongLines {
  # Number of state.md lines longer than StateMaxLineChars (a paragraph squeezed into one line).
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 0 }
  return @([System.IO.File]::ReadAllLines($Path) | Where-Object { $_.Length -gt $script:StateMaxLineChars }).Count
}

function Get-StateGrowthBlock {
  # For a lead write to .claude/team/state.md: the reason to deny it, or '' to allow. Denied only when the file
  # would end over its line or size cap AND grow (more lines or more characters than now), so pruning is always
  # allowed. The new content is computed from the tool input (Write content, Edit / MultiEdit replacements); when
  # it cannot be computed (an old_string not found, an unknown tool) the write is allowed.
  param([string]$Path, $ToolInput)
  if ($null -eq $ToolInput) { return '' }
  $old = ''
  if (Test-Path -LiteralPath $Path -PathType Leaf) { $old = [System.IO.File]::ReadAllText($Path) }
  $new = $null
  if ($ToolInput.PSObject.Properties['content'] -and $null -ne $ToolInput.content) {
    $new = [string]$ToolInput.content
  } else {
    $edits = @()
    if ($ToolInput.PSObject.Properties['edits'] -and $ToolInput.edits) { $edits = @($ToolInput.edits) }
    elseif ($ToolInput.PSObject.Properties['old_string']) { $edits = @($ToolInput) }
    if ($edits.Count -eq 0) { return '' }
    $new = $old
    foreach ($e in $edits) {
      $o = [string]$e.old_string; $n = [string]$e.new_string
      if ($o -eq '' -or $new.IndexOf($o, [System.StringComparison]::Ordinal) -lt 0) { return '' }
      if ($e.PSObject.Properties['replace_all'] -and $e.replace_all) { $new = $new.Replace($o, $n) }
      else { $i = $new.IndexOf($o, [System.StringComparison]::Ordinal); $new = $new.Substring(0, $i) + $n + $new.Substring($i + $o.Length) }
    }
  }
  $countLines = { param($t) if ($t -eq '') { 0 } else { @($t.TrimEnd("`r", "`n") -split "`r?`n").Count } }
  $oldLines = & $countLines $old; $newLines = & $countLines $new
  $cap = $script:CrewCaps['state.md']
  $over = ($newLines -gt $cap) -or ($new.Length -gt $script:StateMaxChars)
  $grows = ($newLines -gt $oldLines) -or ($new.Length -gt $old.Length)
  if (-not ($over -and $grows)) { return '' }
  return "agent-crew: state.md would have $newLines lines and $($new.Length) characters (caps $cap lines, $($script:StateMaxChars) characters) and this edit makes it bigger. Prune it first, in one edit that makes it smaller: move finished or outdated items to .claude/team/state-archive.md (or delete them), move lasting rules, decisions and must-not-forget facts to .claude/team/shared/lead-rules.md (printed at every start and after each compaction) or to routing.md Learned rules, and shorten long lines (one line, one item, under $($script:StateMaxLineChars) characters). Then make your change."
}

function Get-CrewVersion {
  # Version of the installed agent-crew payload (the VERSION file next to hooks/ and scripts/).
  $path = Join-Path (Split-Path -Parent $PSScriptRoot) 'VERSION'
  if (Test-Path -LiteralPath $path) { return ([System.IO.File]::ReadAllText($path)).Trim() }
  return $null
}

function Get-AgentName {
  # Normalises an agent_type: drops a plugin prefix ("plugin:name") and lower-cases.
  param($AgentType)
  if ($null -eq $AgentType) { return '' }
  $name = [string]$AgentType
  $idx = $name.LastIndexOf(':')
  if ($idx -ge 0) { $name = $name.Substring($idx + 1) }
  return $name.Trim().ToLowerInvariant()
}

# ---- RAM guard config (used by hooks/ram-guard.ps1, scripts/check-team.ps1 and the installers) ----
# Trust boundary: the shipped file and the user's file may do anything; the PROJECT file (which an agent can
# edit) may only make things stricter: raise a threshold (up to the user's project_max_mb), add kinds, add
# patterns and tools to a kind. Anything else in it is ignored with a warning.

$script:RamRegexTimeoutMs = 200
$script:RamCommandTools = @('Bash', 'PowerShell')
$script:RamAgentTools = @('Agent', 'Task')

function Get-RamGuardUserDir {
  # The user's Claude folder for ram-guard.json. AGENT_CREW_USER_DIR is a test hook.
  if ($env:AGENT_CREW_USER_DIR) { return $env:AGENT_CREW_USER_DIR }
  if ($env:CLAUDE_CONFIG_DIR) { return $env:CLAUDE_CONFIG_DIR }
  if ($HOME) { return (Join-Path $HOME '.claude') }
  return $null
}

function Test-IsNumber($Value) {
  return (($Value -is [int]) -or ($Value -is [long]) -or ($Value -is [double]) -or ($Value -is [decimal]))
}

function New-RamRegex([string]$Pattern) {
  # Case-insensitive regex with a match timeout, so a pathological pattern cannot hang the hook.
  return (New-Object System.Text.RegularExpressions.Regex($Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase, [TimeSpan]::FromMilliseconds($script:RamRegexTimeoutMs)))
}

function New-RamConfig {
  # project_max_mb: the most a project file may demand of one kind (a guess; the user file can change it).
  return @{ enabled = $true; project_max_mb = 8000.0; kinds = [ordered]@{} }
}

function Get-RamKindTools {
  # The tools a kind applies to. With patterns and no tools: the shell tools.
  param($Kind)
  $tools = @($Kind.tools)
  if ($tools.Count -eq 0 -and @($Kind.patterns).Count -gt 0) { return @($script:RamCommandTools) }
  return $tools
}

function Get-RamKindProblem {
  # Why a merged kind cannot work (so the hook skips it), or $null when it is fine.
  # Agent/Task: the kind matches every spawn (patterns do not apply to them). Bash/PowerShell: at least one
  # valid pattern is needed, a shell kind without patterns never matches everything.
  param($Kind)
  if ($null -eq $Kind.min_free_mb) { return 'it needs min_free_mb' }
  $tools = @(Get-RamKindTools $Kind)
  if ($tools.Count -eq 0) { return 'it needs tools or patterns' }
  $hasAgent = $false
  $hasShell = $false
  foreach ($t in $tools) {
    if (@($script:RamAgentTools | Where-Object { $_ -ieq $t }).Count -gt 0) { $hasAgent = $true }
    else { $hasShell = $true }
  }
  if ($hasShell -and -not $hasAgent -and @($Kind.patterns).Count -eq 0) { return 'a kind for shell commands needs at least one valid pattern' }
  return $null
}

function Read-RamLayer {
  # Reads one config file and merges it into $Config. Label: shipped | user | project. Problems become
  # warnings; this never throws.
  param([hashtable]$Config, [string]$Path, [string]$Label, $Warnings)
  if (-not [System.IO.File]::Exists($Path)) { return }
  $isProject = ($Label -eq 'project')
  $root = $null
  try { $root = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json }
  catch { $Warnings.Add("ram-guard: $Label config is not valid JSON, ignored ($Path)."); return }
  if ($root -isnot [System.Management.Automation.PSCustomObject]) { $Warnings.Add("ram-guard: $Label config must be a JSON object, ignored ($Path)."); return }

  if ($root.PSObject.Properties['enabled']) {
    if ($isProject) { $Warnings.Add("ram-guard: the project config cannot change 'enabled' (only the user config can switch the guard off), ignored ($Path).") }
    elseif ($root.enabled -is [bool]) { $Config.enabled = $root.enabled }
    else { $Warnings.Add("ram-guard: 'enabled' in the $Label config must be true or false, ignored ($Path).") }
  }
  if ($root.PSObject.Properties['project_max_mb']) {
    if ($isProject) { $Warnings.Add("ram-guard: the project config cannot set 'project_max_mb' (only the user config can), ignored ($Path).") }
    elseif ((Test-IsNumber $root.project_max_mb) -and ([double]$root.project_max_mb -gt 0)) { $Config.project_max_mb = [double]$root.project_max_mb }
    else { $Warnings.Add("ram-guard: 'project_max_mb' in the $Label config must be a number above 0, ignored ($Path).") }
  }
  if (-not $root.PSObject.Properties['kinds'] -or $null -eq $root.kinds) { return }
  if ($root.kinds -isnot [System.Management.Automation.PSCustomObject]) { $Warnings.Add("ram-guard: 'kinds' in the $Label config must be an object, ignored ($Path)."); return }

  foreach ($prop in $root.kinds.PSObject.Properties) {
    $name = $prop.Name
    $entry = $prop.Value
    if ($entry -isnot [System.Management.Automation.PSCustomObject]) { $Warnings.Add("ram-guard: kind '$name' in the $Label config must be an object, skipped ($Path)."); continue }
    $exists = $Config.kinds.Contains($name)
    if ($exists) { $kind = $Config.kinds[$name] }
    else { $kind = @{ enabled = $true; min_free_mb = $null; tools = @(); patterns = @() } }

    if ($entry.PSObject.Properties['enabled']) {
      if ($isProject) { $Warnings.Add("ram-guard: kind '$name': the project config cannot switch a kind on or off, ignored.") }
      elseif ($entry.enabled -is [bool]) { $kind.enabled = $entry.enabled }
      else { $Warnings.Add("ram-guard: kind '$name': 'enabled' must be true or false, ignored ($Label config).") }
    }
    if ($entry.PSObject.Properties['min_free_mb']) {
      if (-not ((Test-IsNumber $entry.min_free_mb) -and ([double]$entry.min_free_mb -gt 0))) {
        $Warnings.Add("ram-guard: kind '$name': 'min_free_mb' must be a number above 0, ignored ($Label config).")
      } else {
        $mb = [double]$entry.min_free_mb
        if ($isProject) {
          if ($mb -gt $Config.project_max_mb) {
            $Warnings.Add("ram-guard: kind '$name': the project asked for $([int]$mb) MB, lowered to the user's project_max_mb of $([int]$Config.project_max_mb) MB.")
            $mb = $Config.project_max_mb
          }
          if ($null -ne $kind.min_free_mb -and $mb -lt $kind.min_free_mb) {
            $Warnings.Add("ram-guard: kind '$name': the project config can only raise min_free_mb (now $([int]$kind.min_free_mb) MB), $([int]$mb) MB ignored.")
            $mb = $kind.min_free_mb
          }
        }
        $kind.min_free_mb = $mb
      }
    }
    if ($entry.PSObject.Properties['tools']) {
      $list = @($entry.tools)
      $names = @()
      $badTools = ($list.Count -eq 0)
      foreach ($t in $list) {
        if (($t -isnot [string]) -or [string]::IsNullOrWhiteSpace($t)) { $badTools = $true; break }
        $names += $t.Trim()
      }
      if ($badTools) { $Warnings.Add("ram-guard: kind '$name': 'tools' must be a list of tool names, ignored ($Label config).") }
      elseif ($isProject) {
        # A project may widen a kind, never narrow it.
        $merged = @(Get-RamKindTools $kind)
        foreach ($t in $names) { if (@($merged | Where-Object { $_ -ieq $t }).Count -eq 0) { $merged += $t } }
        $kind.tools = $merged
      } else { $kind.tools = $names }
    }
    if ($entry.PSObject.Properties['patterns']) {
      $good = @()
      foreach ($pat in @($entry.patterns)) {
        if (($pat -isnot [string]) -or [string]::IsNullOrWhiteSpace($pat)) { $Warnings.Add("ram-guard: kind '$name': a pattern must be a non-empty string, skipped ($Label config)."); continue }
        try { [void](New-RamRegex $pat); $good += $pat }
        catch { $Warnings.Add("ram-guard: kind '$name': pattern '$pat' is not a valid regular expression, skipped ($Label config).") }
      }
      if ($isProject) {
        # A project adds patterns to a kind; it never replaces the ones it inherited.
        $merged = @($kind.patterns)
        foreach ($pat in $good) { if ($merged -notcontains $pat) { $merged += $pat } }
        $kind.patterns = $merged
      } else { $kind.patterns = $good }
    }
    $Config.kinds[$name] = $kind
  }
}

function Get-RamHookIfRules {
  # Permission-rule filters for the Bash and PowerShell hook entries, from the `hook_if` command globs of the
  # kinds in the shipped and the user file (e.g. "claude *" -> "Bash(claude *)"). Returns an object with
  # All = $true when the entries must be unconditional (the user file sets "scan_all_commands": true, or a
  # shell kind has patterns but no hook_if), else Globs = the command globs.
  param([string[]]$Files)
  $globs = New-Object System.Collections.Generic.List[string]
  foreach ($file in $Files) {
    if (-not [System.IO.File]::Exists($file)) { continue }
    try { $root = [System.IO.File]::ReadAllText($file) | ConvertFrom-Json } catch { continue }
    if ($root -isnot [System.Management.Automation.PSCustomObject]) { continue }
    if ($root.PSObject.Properties['scan_all_commands'] -and $root.scan_all_commands -eq $true) { return [pscustomobject]@{ All = $true; Globs = @() } }
    if (-not $root.PSObject.Properties['kinds'] -or $root.kinds -isnot [System.Management.Automation.PSCustomObject]) { continue }
    foreach ($prop in $root.kinds.PSObject.Properties) {
      $e = $prop.Value
      if ($e -isnot [System.Management.Automation.PSCustomObject]) { continue }
      if ($e.PSObject.Properties['enabled'] -and $e.enabled -eq $false) { continue }
      $hasPatterns = ($e.PSObject.Properties['patterns'] -and @($e.patterns).Count -gt 0)
      if (-not $hasPatterns) { continue }
      $hasIf = ($e.PSObject.Properties['hook_if'] -and @($e.hook_if).Count -gt 0)
      if (-not $hasIf) { return [pscustomobject]@{ All = $true; Globs = @() } }
      foreach ($g in @($e.hook_if)) { if (($g -is [string]) -and $g.Trim() -and -not $globs.Contains($g.Trim())) { $globs.Add($g.Trim()) } }
    }
  }
  return [pscustomobject]@{ All = $false; Globs = @($globs) }
}

# ---------- lead compact window ----------
# The lead owns .claude/team/session.json {"lead_compact_window": N, "reason": "...", "updated": "..."}.
# The SessionStart hook copies N (clamped) into the project's .claude/settings.local.json `autoCompactWindow`, the only
# key it ever touches, unless the user set their own value (environment, user settings).
# Only a lower bound: below it the lead compacts too often to work. No upper bound: Claude Code never uses more than
# the model's window, so a value at or over it (for example 1000000) simply means "compact only when the window is full".
$script:CompactMin = 100000

function Read-JsonFile {
  # Parsed JSON object, or $null when the file is missing or not valid JSON.
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  try { return (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

function Get-UserClaudeHomes {
  # The Claude config folder in use, as it exists on disk (not lower-cased, unlike Get-UserClaudeDirs):
  # $CLAUDE_CONFIG_DIR when set, else ~/.claude. Claude Code reads only that one, so a leftover ~/.claude is ignored.
  if ($env:CLAUDE_CONFIG_DIR) { return @($env:CLAUDE_CONFIG_DIR) }
  if ($HOME) { return @(Join-Path $HOME '.claude') }
  return @()
}

function Get-CompactSession {
  # Reads <team>/session.json. Exists=$false when there is no file (feature unused). Problem is set when the file or
  # its value is unusable; otherwise Value is the requested window, raised to CompactMin when below it.
  param([string]$Team)
  $path = Join-Path $Team 'session.json'
  $r = @{ Path = $path; Exists = $false; Value = $null; Requested = $null; Clamped = $false; Reason = ''; Problem = '' }
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $r }
  $r.Exists = $true
  $j = Read-JsonFile $path
  if ($null -eq $j) { $r.Problem = 'not valid JSON'; return $r }
  $prop = $j.PSObject.Properties['lead_compact_window']
  if (-not $prop -or $null -eq $prop.Value) { $r.Problem = 'no lead_compact_window'; return $r }
  $v = $prop.Value
  if ($v -is [string] -or $v -is [bool] -or -not ($v -is [ValueType])) { $r.Problem = 'lead_compact_window must be a number'; return $r }
  $d = [double]$v
  if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -ne [Math]::Floor($d)) { $r.Problem = 'lead_compact_window must be a whole number of tokens'; return $r }
  $r.Requested = [long]$d
  $clamped = [Math]::Max($r.Requested, $script:CompactMin)
  $r.Clamped = ($clamped -ne $r.Requested)
  $r.Value = [long]$clamped
  if ($j.PSObject.Properties['reason'] -and $j.reason) { $r.Reason = ([string]$j.reason).Trim() }
  return $r
}

function Get-ManagedSettingsPaths {
  # Managed (policy) settings files, the top of the precedence order. AGENT_CREW_MANAGED_SETTINGS overrides the list
  # (tests; also handy for an unusual install). Default paths are the documented ones, written from memory: unverified.
  $o = [Environment]::GetEnvironmentVariable('AGENT_CREW_MANAGED_SETTINGS')
  if (-not [string]::IsNullOrWhiteSpace($o)) { return @($o) }
  return @(
    'C:\Program Files\ClaudeCode\managed-settings.json',
    'C:\ProgramData\ClaudeCode\managed-settings.json',
    '/Library/Application Support/ClaudeCode/managed-settings.json',
    '/etc/claude-code/managed-settings.json'
  )
}

function Get-CompactUserOverrides {
  # Settings the hook must not fight (one string per source). What really beats a project settings.local.json
  # top-level autoCompactWindow, by the documented order: managed settings, the env var CLAUDE_CODE_AUTO_COMPACT_WINDOW
  # (process environment or the `env` block of any settings file), the --autocompact flag (invisible to scripts, so NOT
  # detected), and modelSettings.<model>.autoCompactWindow. A user's top-level key does NOT win: local beats user.
  param([string[]]$ClaudeHomes, [string]$Project = '')
  $out = New-Object System.Collections.Generic.List[string]
  $e = [Environment]::GetEnvironmentVariable('CLAUDE_CODE_AUTO_COMPACT_WINDOW')
  if (-not [string]::IsNullOrWhiteSpace($e)) { $out.Add("the environment variable CLAUDE_CODE_AUTO_COMPACT_WINDOW ($($e.Trim()))") }
  $files = New-Object System.Collections.Generic.List[object]
  foreach ($m in Get-ManagedSettingsPaths) { $files.Add(@{ Path = $m; Managed = $true }) }
  foreach ($h in @($ClaudeHomes | Where-Object { $_ } | Select-Object -Unique)) { $files.Add(@{ Path = (Join-Path $h 'settings.json'); Managed = $false }) }
  if ($Project) {
    $files.Add(@{ Path = (Join-Path $Project '.claude/settings.json'); Managed = $false })
    $files.Add(@{ Path = (Join-Path $Project '.claude/settings.local.json'); Managed = $false })
  }
  foreach ($fe in $files) {
    $f = $fe.Path
    $j = Read-JsonFile $f
    if (-not $j) { continue }
    if ($j.PSObject.Properties['env'] -and $j.env -and $j.env.PSObject.Properties['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] -and -not [string]::IsNullOrWhiteSpace([string]$j.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW)) {
      $out.Add("CLAUDE_CODE_AUTO_COMPACT_WINDOW ($($j.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW)) in the env block of $f")
    }
    if ($j.PSObject.Properties['modelSettings'] -and $j.modelSettings) {
      foreach ($m in $j.modelSettings.PSObject.Properties) {
        if ($m.Value -and $m.Value.PSObject.Properties['autoCompactWindow'] -and $null -ne $m.Value.autoCompactWindow) {
          $out.Add("modelSettings.$($m.Name).autoCompactWindow ($($m.Value.autoCompactWindow)) in $f")
        }
      }
    }
    if ($fe.Managed -and $j.PSObject.Properties['autoCompactWindow'] -and $null -ne $j.autoCompactWindow) {
      $out.Add("autoCompactWindow ($($j.autoCompactWindow)) in the managed settings $f")
    }
  }
  return @($out)
}

function Find-TopLevelNumber {
  # Textual scan of a JSON object: finds the top-level key and its value token. Returns @{ Start; Length; IsNumber }
  # for an existing key, @{ Missing = $true; Open = <index of the opening brace> } otherwise, $null if no object.
  param([string]$Text, [string]$Key)
  $n = $Text.Length
  $open = $Text.IndexOf('{')
  if ($open -lt 0) { return $null }
  $depth = 0; $i = $open
  while ($i -lt $n) {
    $c = $Text[$i]
    if ($c -eq '"') {
      $start = $i; $i++
      while ($i -lt $n -and $Text[$i] -ne '"') { if ($Text[$i] -eq '\') { $i++ }; $i++ }
      $str = $Text.Substring($start + 1, [Math]::Max(0, $i - $start - 1))
      $i++
      if ($depth -eq 1 -and $str -ceq $Key) {
        $k = $i
        while ($k -lt $n -and [char]::IsWhiteSpace($Text[$k])) { $k++ }
        if ($k -lt $n -and $Text[$k] -eq ':') {
          $k++
          while ($k -lt $n -and [char]::IsWhiteSpace($Text[$k])) { $k++ }
          $vs = $k
          while ($k -lt $n -and $Text[$k] -notin ',', '}', ']', ' ', "`t", "`r", "`n") { $k++ }
          $tok = $Text.Substring($vs, $k - $vs)
          return @{ Start = $vs; Length = $k - $vs; IsNumber = ($tok -match '^-?\d+$') }
        }
      }
      continue
    }
    if ($c -eq '/' -and $i + 1 -lt $n -and ($Text[$i + 1] -eq '/' -or $Text[$i + 1] -eq '*')) { return $null }
    if ($c -eq '{' -or $c -eq '[') { $depth++ } elseif ($c -eq '}' -or $c -eq ']') { $depth-- }
    $i++
  }
  return @{ Missing = $true; Open = $open }
}

function Set-ProjectCompactWindow {
  # Writes ONLY the autoCompactWindow key of <project>/.claude/settings.local.json. The file is edited as text: an
  # existing numeric value is replaced in place, a missing key is inserted right after the opening brace, everything
  # else stays byte for byte (no reformatting, no escaping). A missing file is created. The write goes through a unique
  # temp file and File.Replace (retried a few times; a short-lived .bak is removed afterwards). Returns 'unchanged',
  # 'created', 'changed', 'unreadable' (not plain valid JSON, e.g. comments: untouched) or 'failed' (file busy).
  param([string]$Project, [long]$Value)
  $path = Join-Path $Project '.claude/settings.local.json'
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $uniq = "$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
  $tmp = "$path.$uniq.tmp"
  $bak = "$path.$uniq.bak"
  $existed = Test-Path -LiteralPath $path -PathType Leaf
  try {
    if ($existed) {
      $text = $utf8.GetString([System.IO.File]::ReadAllBytes($path))
      $j = $null
      try { $j = $text.TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop } catch { return 'unreadable' }
      if ($null -eq $j -or $j -is [array] -or $j -is [string] -or $j -is [ValueType]) { return 'unreadable' }
      $hit = Find-TopLevelNumber $text 'autoCompactWindow'
      if ($null -eq $hit) { return 'unreadable' }
      if ($hit.Missing) {
        $ws = ''
        $k = $hit.Open + 1
        while ($k -lt $text.Length -and [char]::IsWhiteSpace($text[$k])) { $ws += $text[$k]; $k++ }
        $empty = ($k -lt $text.Length -and $text[$k] -eq '}')
        $ins = if ($empty) { "$ws`"autoCompactWindow`": $Value$ws" } else { "$ws`"autoCompactWindow`": $Value,$ws" }
        $new = $text.Substring(0, $hit.Open + 1) + $ins + $text.Substring($k)
      } else {
        if (-not $hit.IsNumber) { return 'unreadable' }
        if ($text.Substring($hit.Start, $hit.Length) -eq "$Value") { return 'unchanged' }
        $new = $text.Substring(0, $hit.Start) + "$Value" + $text.Substring($hit.Start + $hit.Length)
      }
    } else {
      $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path)
      $new = "{`n  `"autoCompactWindow`": $Value`n}`n"
    }
    [System.IO.File]::WriteAllBytes($tmp, $utf8.GetBytes($new))
    for ($try = 1; $try -le 5; $try++) {
      try {
        if ($existed) { [System.IO.File]::Replace($tmp, $path, $bak) } else { [System.IO.File]::Move($tmp, $path) }
        if ($existed) { return 'changed' } else { return 'created' }
      } catch {
        if ($try -eq 5) { return 'failed' }
        Start-Sleep -Milliseconds (50 * $try)
      }
    }
    return 'failed'
  } catch {
    return 'failed'
  } finally {
    Remove-Item -LiteralPath $tmp, $bak -Force -ErrorAction SilentlyContinue
  }
}

function Add-SessionJsonToGitignore {
  # Once per project: keeps .claude/team/session.json out of git (the lead changes it without a pull request).
  # Appends the line to the project's .gitignore when the project is a git work tree and the line is missing.
  param([string]$Project, [string]$Line = '.claude/team/session.json')
  $gi = Join-Path $Project '.gitignore'
  if (-not (Test-Path -LiteralPath (Join-Path $Project '.git'))) { return }
  $line = $Line
  $text = ''
  if (Test-Path -LiteralPath $gi -PathType Leaf) {
    $bytes = [System.IO.File]::ReadAllBytes($gi)
    # UTF-16 (git cannot read it either): leave it alone.
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return }
    # Latin-1 maps every byte to one character: enough to compare ASCII lines in a file of any encoding.
    $text = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes)
    foreach ($l in ($text -split "`r?`n")) { if ($l.Trim() -ceq $line -or $l.Trim() -ceq "/$line") { return } }
  }
  $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
  $add = $line + $nl
  if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $add = $nl + $add }
  # Append only: the existing bytes (an ANSI file, for example) stay as they are.
  $ab = [System.Text.Encoding]::ASCII.GetBytes($add)
  $fs = New-Object System.IO.FileStream($gi, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write)
  try { $fs.Write($ab, 0, $ab.Length) } finally { $fs.Dispose() }
}

function Invoke-CompactWindowSync {
  # SessionStart: applies session.json to the project settings. Returns the lines to print (possibly none).
  param([string]$Team, [string]$Project, [string[]]$ClaudeHomes)
  $s = Get-CompactSession $Team
  if (-not $s.Exists) { return @() }
  try { Add-SessionJsonToGitignore $Project } catch { }
  if ($s.Problem) { return @("agent-crew: .claude/team/session.json is unusable ($($s.Problem)); autoCompactWindow in .claude/settings.local.json is left untouched. Fix the file.") }
  $over = @(Get-CompactUserOverrides $ClaudeHomes $Project)
  if ($over.Count -gt 0) {
    return @("agent-crew: session.json asks for a lead compact window of $($s.Value) but a higher-priority setting is in force ($($over -join '; ')). That value wins; settings.local.json is left untouched.")
  }
  $res = Set-ProjectCompactWindow $Project $s.Value
  if ($res -eq 'unreadable') { return @('agent-crew: .claude/settings.local.json is not plain valid JSON (comments?) or its autoCompactWindow is not a number; autoCompactWindow was not updated.') }
  if ($res -eq 'failed') { return @('agent-crew: could not write .claude/settings.local.json (file busy?); autoCompactWindow was not updated. It is retried at the next session start.') }
  if ($res -eq 'unchanged') { return @() }
  $why = ''; if ($s.Reason) { $why = " Reason: $($s.Reason)." }
  $clamp = ''; if ($s.Clamped) { $clamp = " (requested $($s.Requested), raised to the minimum $($script:CompactMin))" }
  return @("agent-crew: lead compact window set to $($s.Value)$clamp in .claude/settings.local.json from .claude/team/session.json.$why It takes effect from the next session start (whether Claude Code picks up a settings change inside a running session is not verified).")
}

# ---------- subagent compact windows ----------
# Each crew agent ships a default `autoCompactWindow` in its front matter (a subagent context smaller than the model's
# full window: cheaper turns, earlier compaction). The lead may override it per project in .claude/team/session.json
# {"agent_compact_windows": {"coder": 180000, ...}}. The SessionStart hook writes the value into the front matter of the
# project's own agent file (<project>/.claude/agents/<name>.md); an agent without a project file keeps the shipped
# default (changing that is a pull request to agent-crew). Claude Code only LOWERS a subagent's window with this field,
# and CLAUDE_CODE_AUTO_COMPACT_WINDOW, when set, replaces it.
$script:AgentCompactMin = 100000

function Get-AgentCompactWindows {
  # Returns @{ Entries = @(@{ Name; Value; Requested; Clamped }); Problems = @(...) }. No file or no key: no entries.
  param([string]$Team)
  $r = @{ Entries = @(); Problems = @() }
  $j = Read-JsonFile (Join-Path $Team 'session.json')
  if ($null -eq $j) { return $r }
  $prop = $j.PSObject.Properties['agent_compact_windows']
  if (-not $prop -or $null -eq $prop.Value) { return $r }
  if (-not ($prop.Value -is [System.Management.Automation.PSCustomObject])) { $r.Problems += 'agent_compact_windows must be an object {"agent": tokens}'; return $r }
  $list = @()
  foreach ($p in $prop.Value.PSObject.Properties) {
    $name = [string]$p.Name
    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$') { $r.Problems += "agent name '$name' is not valid"; continue }
    $v = $p.Value
    if ($null -eq $v -or $v -is [string] -or $v -is [bool] -or -not ($v -is [ValueType])) { $r.Problems += "agent_compact_windows.$name must be a number"; continue }
    $d = [double]$v
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -ne [Math]::Floor($d)) { $r.Problems += "agent_compact_windows.$name must be a whole number of tokens"; continue }
    $req = [long]$d
    $val = [long][Math]::Max($req, $script:AgentCompactMin)
    $list += @{ Name = $name; Value = $val; Requested = $req; Clamped = ($val -ne $req) }
  }
  $r.Entries = $list
  return $r
}

function Get-FrontMatterNumber {
  # The integer value of a top-level `Key: N` line in a markdown file's front matter, or $null.
  param([string]$Path, [string]$Key)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  $lines = [System.IO.File]::ReadAllLines($Path)
  if ($lines.Count -lt 2 -or $lines[0].Trim([char]0xFEFF).Trim() -ne '---') { return $null }
  for ($i = 1; $i -lt $lines.Count; $i++) {
    if ($lines[$i].Trim() -eq '---') { break }
    if ($lines[$i] -match ('^' + [regex]::Escape($Key) + ':\s*(\d+)\s*(?:\s#.*)?$')) { return [long]$Matches[1] }
  }
  return $null
}

function Set-AgentFileCompactWindow {
  # Sets ONLY the `autoCompactWindow:` line in the front matter of an agent file (replaced in place, or appended just
  # before the closing ---). Everything else stays byte for byte. Returns 'unchanged', 'changed', 'unreadable' (no
  # front matter) or 'failed'.
  param([string]$Path, [long]$Value)
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $uniq = "$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
  $tmp = "$Path.$uniq.tmp"; $bak = "$Path.$uniq.bak"
  try {
    $text = $utf8.GetString([System.IO.File]::ReadAllBytes($Path))
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $m = [regex]::Match($text, '^\uFEFF?---[ \t]*\r?\n')
    if (-not $m.Success) { return 'unreadable' }
    $close = [regex]::Match($text.Substring($m.Length), '(?m)^---[ \t]*\r?$')
    if (-not $close.Success) { return 'unreadable' }
    $fmStart = $m.Length; $fmEnd = $m.Length + $close.Index
    $fm = $text.Substring($fmStart, $fmEnd - $fmStart)
    $line = [regex]::Match($fm, '(?m)^autoCompactWindow:[^\r\n]*')
    if ($line.Success) {
      if ($line.Value.Trim() -eq "autoCompactWindow: $Value") { return 'unchanged' }
      $newFm = $fm.Substring(0, $line.Index) + "autoCompactWindow: $Value" + $fm.Substring($line.Index + $line.Length)
    } else {
      $sep = if ($fm.Length -eq 0 -or $fm.EndsWith("`n")) { '' } else { $nl }
      $newFm = $fm + $sep + "autoCompactWindow: $Value" + $nl
    }
    $new = $text.Substring(0, $fmStart) + $newFm + $text.Substring($fmEnd)
    [System.IO.File]::WriteAllBytes($tmp, $utf8.GetBytes($new))
    for ($try = 1; $try -le 5; $try++) {
      try { [System.IO.File]::Replace($tmp, $Path, $bak); return 'changed' }
      catch { if ($try -eq 5) { return 'failed' }; Start-Sleep -Milliseconds (50 * $try) }
    }
    return 'failed'
  } catch {
    return 'failed'
  } finally {
    Remove-Item -LiteralPath $tmp, $bak -Force -ErrorAction SilentlyContinue
  }
}

function Invoke-AgentCompactSync {
  # SessionStart: applies session.json agent_compact_windows to the project's agent files. Returns lines to print.
  param([string]$Team, [string]$Project)
  $w = Get-AgentCompactWindows $Team
  $out = @()
  foreach ($p in $w.Problems) { $out += "agent-crew: session.json: $p; that entry is ignored." }
  if ($w.Entries.Count -eq 0) { return $out }
  $ev = [Environment]::GetEnvironmentVariable('CLAUDE_CODE_AUTO_COMPACT_WINDOW')
  if (-not [string]::IsNullOrWhiteSpace($ev)) {
    $out += "agent-crew: CLAUDE_CODE_AUTO_COMPACT_WINDOW ($($ev.Trim())) is set; subagents use it instead of their autoCompactWindow, so agent_compact_windows has no effect."
  }
  $changed = @(); $missing = @()
  foreach ($e in $w.Entries) {
    $file = Join-Path $Project ".claude/agents/$($e.Name).md"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { $missing += $e.Name; continue }
    $res = Set-AgentFileCompactWindow $file $e.Value
    $clamp = ''; if ($e.Clamped) { $clamp = " (requested $($e.Requested), raised to the minimum $($script:AgentCompactMin))" }
    if ($res -eq 'changed') { $changed += "$($e.Name) $($e.Value)$clamp" }
    elseif ($res -eq 'unreadable') { $out += "agent-crew: .claude/agents/$($e.Name).md has no front matter; its autoCompactWindow was not set." }
    elseif ($res -eq 'failed') { $out += "agent-crew: could not write .claude/agents/$($e.Name).md (busy?); retried at the next session start." }
  }
  if ($changed.Count -gt 0) { $out += "agent-crew: subagent compact windows set from session.json: $($changed -join ', '). New agents of these types use them." }
  if ($missing.Count -gt 0) { $out += "agent-crew: agent_compact_windows names agents without a project file ($($missing -join ', ')); they keep their shipped default (change it with a pull request to agent-crew)." }
  return $out
}

# ---------- subagent working state ----------
# Like the lead's state.md, each subagent keeps its own short state file, so an auto-compaction (or a handoff to a
# fresh agent) loses nothing: .claude/team/agent-state/<type>-<agent_id>.md. The SubagentStart hook tells the agent
# the path; the PreCompact hook asks the compaction summary to keep it; session-start prunes old files.
$script:AgentStateMaxLines = 25
$script:AgentStateKeepDays = 7
# Agents that cannot write files get no state file.
$script:AgentStateSkip = @('scout', 'explore', 'plan', 'claude-code-guide', 'statusline-setup')

function Get-AgentStatePath {
  param([string]$Project, [string]$AgentType, [string]$AgentId)
  $t = ($AgentType -replace '[^A-Za-z0-9_.-]', '-').ToLowerInvariant()
  $i = ($AgentId -replace '[^A-Za-z0-9_-]', '')
  if (-not $i) { return $null }
  return (Join-Path $Project ".claude/team/agent-state/$t-$i.md")
}

function Test-AgentCanWrite {
  # $true when the agent may keep a state file: a known writer, or an agent file whose tools allow Write or Edit.
  param([string]$Project, [string]$AgentType)
  $t = $AgentType.ToLowerInvariant()
  if ($script:AgentStateSkip -contains $t) { return $false }
  $dirs = @((Join-Path $Project '.claude/agents')) + @(Get-UserClaudeHomes | ForEach-Object { Join-Path $_ 'agents' })
  foreach ($dir in $dirs) {
    $f = Join-Path $dir "$AgentType.md"
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
    $lines = [System.IO.File]::ReadAllLines($f)
    $inFm = $false; $inTools = $false; $tools = ''; $hasTools = $false
    for ($k = 0; $k -lt $lines.Count; $k++) {
      $l = $lines[$k]
      if ($l.Trim() -eq '---') { if ($inFm) { break } else { $inFm = $true; continue } }
      if (-not $inFm) { break }
      if ($l -match '^tools:\s*(.*)$') { $hasTools = $true; $tools = $Matches[1]; $inTools = $true; continue }
      if ($inTools -and $l -match '^\s+-\s*(.+)$') { $tools += ' ' + $Matches[1]; continue }
      $inTools = $false
    }
    if (-not $hasTools) { return $true }
    return ($tools -match '\b(Write|Edit|MultiEdit)\b' -or $tools -match '\*')
  }
  return ($t -eq 'general-purpose')
}

function Get-AgentStateBrief {
  param([string]$RelPath)
  return "agent-crew: your working-state file is $RelPath (create it now). Keep it at most $($script:AgentStateMaxLines) lines with these headings: Goal, Done, Next, Decisions, Files. Update it after every milestone (a step finished, a decision made, before a long command) - it is your memory if your context is compacted. If you see a compaction summary, re-read this file before doing anything else. Delete nothing from the project to make room; just overwrite the file. Write it only with the Edit or Write tool, never through a shell command (Claude Code then protects it from concurrent overwrites). When you finish, set Next to 'done' and return your normal result."
}

function Remove-OldAgentState {
  # Deletes agent-state files (and those moved to agent-state/_archive/) not written for AgentStateKeepDays.
  param([string]$Team)
  $cut = (Get-Date).AddDays(-$script:AgentStateKeepDays)
  foreach ($dir in @((Join-Path $Team 'agent-state'), (Join-Path $Team 'agent-state/_archive'))) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.md' -File | Where-Object { $_.LastWriteTime -lt $cut })) {
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
  }
}

function Get-StateFreshness {
  # One line about .claude/team/state.md for the compaction and agent-return messages: its line count, its
  # `updated:` value and how long ago the file was last written. Empty string when there is no state.md.
  param([string]$Team)
  $sp = Join-Path $Team 'state.md'
  if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { return '' }
  $inv = [System.Globalization.CultureInfo]::InvariantCulture
  $lines = [System.IO.File]::ReadAllLines($sp)
  $upd = 'none'
  foreach ($l in $lines) { if ($l -match '^\s*updated:\s*(.+?)\s*$') { $upd = $Matches[1] } }
  if ($upd.Length -gt 40) { $upd = $upd.Substring(0, 40) }
  $mins = ((Get-Date) - (Get-Item -LiteralPath $sp).LastWriteTime).TotalMinutes
  $ago = if ($mins -lt 90) { ([int]$mins).ToString($inv) + ' min' } else { ($mins / 60).ToString('0.#', $inv) + ' h' }
  $chars = ([System.IO.File]::ReadAllText($sp)).Length
  return "state.md: $($lines.Length) lines (cap $($script:CrewCaps['state.md'])), $chars characters (cap $($script:StateMaxChars)), updated: $upd, last written $ago ago."
}

# ---------- shared notes ----------
# Knowledge several agents need lives once, in .claude/team/shared/<topic>.md, with front matter
# `for: [all]` or `for: [coder, reviewer]` and a one-line `description`. The SubagentStart hook gives each
# subagent the notes meant for it (its name or `all`), the SessionStart hook gives the lead its notes.
# README.md in that folder explains the format and is never injected.

function Get-SharedNotes {
  # Every note in .claude/team/shared (name order): File, Rel, For (lower-case names), Description, Body,
  # Lines (body lines), Problem (why it can never be delivered, or $null).
  param([string]$Team)
  $dir = Join-Path $Team 'shared'
  $out = @()
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $out }
  foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.md' -File | Sort-Object Name)) {
    if ($f.Name -ieq 'README.md') { continue }
    $lines = @([System.IO.File]::ReadAllLines($f.FullName))
    $problem = $null; $for = @(); $desc = ''; $bodyStart = 0
    if ($lines.Count -eq 0 -or $lines[0].Trim() -ne '---') { $problem = 'no front matter (--- for: [...] / description: ... ---)' }
    else {
      $end = -1
      for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i].Trim() -eq '---') { $end = $i; break } }
      if ($end -lt 0) { $problem = 'front matter is not closed' }
      else {
        $bodyStart = $end + 1
        $fm = Get-FrontMatter $f.FullName
        $for = @(@($fm['for']) | ForEach-Object { ([string]$_).Trim().Trim('`').ToLowerInvariant() } | Where-Object { $_ })
        $desc = (@($fm['description']) -join ' ').Trim()
        if ($for.Count -eq 0) { $problem = 'no for: list (for: [all] or for: [coder, reviewer])' }
        elseif ($desc -eq '') { $problem = 'no description' }
      }
    }
    $body = @()
    if (-not $problem) { $body = @($lines | Select-Object -Skip $bodyStart) }
    while ($body.Count -gt 0 -and [string]::IsNullOrWhiteSpace($body[0])) { $body = @($body | Select-Object -Skip 1) }
    while ($body.Count -gt 0 -and [string]::IsNullOrWhiteSpace($body[$body.Count - 1])) { $body = @($body | Select-Object -First ($body.Count - 1)) }
    $out += [pscustomobject]@{
      File = $f.Name; Rel = ".claude/team/shared/$($f.Name)"; For = $for; Description = $desc
      Body = ($body -join "`n"); Lines = $body.Count; Problem = $problem
    }
  }
  return $out
}

function Get-SharedNotesFor {
  # The deliverable notes for one agent: `all` notes first, then the ones naming it.
  param([object[]]$Notes, [string]$Agent)
  $a = $Agent.ToLowerInvariant()
  $ok = @($Notes | Where-Object { -not $_.Problem })
  return @(@($ok | Where-Object { $_.For -contains 'all' }) + @($ok | Where-Object { ($_.For -notcontains 'all') -and ($_.For -contains $a) }))
}

function Get-SharedBrief {
  # Text for an agent's context: its notes up to the per-agent line cap (and MaxChars characters when given, since
  # Claude Code hides a longer hook output), the rest listed by path. $null if none.
  param([string]$Team, [string]$Agent, [int]$MaxChars = 0)
  $mine = @(Get-SharedNotesFor @(Get-SharedNotes $Team) $Agent)
  if ($mine.Count -eq 0) { return $null }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append("agent-crew: shared notes for '$Agent' (.claude/team/shared/, the team's single copy). Follow them; do not copy them into your memory, role file or replies (point to the file instead). If one is wrong or outdated, say so in your reply.")
  $used = 0; $left = @()
  # Room kept for the list of the notes that do not fit, and the end line.
  $room = if ($MaxChars -gt 0) { $MaxChars - [Math]::Min(1500, 200 + 150 * $mine.Count) } else { [int]::MaxValue }
  foreach ($n in $mine) {
    $piece = "`n----- $($n.Rel): $($n.Description) -----`n$($n.Body)"
    if ($used + $n.Lines -gt $script:SharedMaxLinesPerAgent -or $sb.Length + $piece.Length -gt $room) { $left += $n; continue }
    $used += $n.Lines
    [void]$sb.Append($piece)
  }
  if ($left.Count -gt 0) {
    $list = ($left | ForEach-Object { "$($_.Rel) ($($_.Description))" }) -join '; '
    $more = "`n----- not included (over the $($script:SharedMaxLinesPerAgent)-line or the size cap; read them yourself if your task needs them): $list"
    $end = "`n----- end of shared notes -----"
    if ($MaxChars -gt 0 -and $sb.Length + $more.Length + $end.Length -gt $MaxChars) {
      $more = $more.Substring(0, [Math]::Max(0, $MaxChars - $sb.Length - $end.Length - 45)) + '... (see .claude/team/shared/ for the rest)'
    }
    [void]$sb.Append($more)
  }
  [void]$sb.Append("`n----- end of shared notes -----")
  return $sb.ToString()
}

# ---------- state upkeep ----------
# The state-upkeep hook (UserPromptSubmit, the lead only) reminds the lead every N-th prompt to tidy state.md
# and to check the sub-agents' memories and state files. check-team uses the same memory caps.

$script:StateUpkeepDefaultEvery = 5
$script:StateUpkeepKeepSessions = 20
$script:StateUpkeepMaxChars = 1500
$script:AgentMemoryMaxLines = 60
$script:AgentMemoryMaxBytes = 12288
$script:AgentMemoryStaleDays = 14
$script:AgentStateIdleDays = 1

function Get-StateUpkeepEvery {
  # Prompts between two reminders: session.json `state_upkeep_every` (whole number >= 1; 0 = off), default 5.
  param([string]$Team)
  $j = Read-JsonFile (Join-Path $Team 'session.json')
  if ($null -eq $j) { return $script:StateUpkeepDefaultEvery }
  $p = $j.PSObject.Properties['state_upkeep_every']
  if (-not $p -or $null -eq $p.Value) { return $script:StateUpkeepDefaultEvery }
  $v = $p.Value
  if ($v -is [string] -or $v -is [bool] -or -not ($v -is [ValueType])) { return $script:StateUpkeepDefaultEvery }
  $d = [double]$v
  if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -ne [Math]::Floor($d) -or $d -lt 0 -or $d -gt 1000000) { return $script:StateUpkeepDefaultEvery }
  return [int]$d
}

function Update-StateUpkeepCounter {
  # Adds one prompt to this session's counter in <project>/.claude/team/.state-upkeep.json (kept out of git) and
  # returns the new count, or 0 when it could not be saved. At most StateUpkeepKeepSessions sessions are kept (newest).
  param([string]$Project, [string]$SessionId)
  if ([string]::IsNullOrWhiteSpace($SessionId)) { $SessionId = 'default' }
  $path = Join-Path $Project '.claude/team/.state-upkeep.json'
  $existed = Test-Path -LiteralPath $path -PathType Leaf
  $sessions = @{}
  $j = Read-JsonFile $path
  if ($j -and $j.PSObject.Properties['sessions'] -and $j.sessions) {
    foreach ($p in $j.sessions.PSObject.Properties) {
      $n = 0
      try { $n = [int]$p.Value.n } catch { }
      $sessions[[string]$p.Name] = @{ n = $n; t = [string]$p.Value.t }
    }
  }
  $count = 1
  if ($sessions.ContainsKey($SessionId)) { $count = [int]$sessions[$SessionId].n + 1 }
  $sessions[$SessionId] = @{ n = $count; t = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
  $keep = @($sessions.Keys | Sort-Object { $sessions[$_].t } -Descending | Select-Object -First $script:StateUpkeepKeepSessions)
  $out = [ordered]@{}
  foreach ($k in ($keep | Sort-Object)) { $out[$k] = [ordered]@{ n = $sessions[$k].n; t = $sessions[$k].t } }
  try {
    [System.IO.File]::WriteAllText($path, ([ordered]@{ sessions = $out } | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
  } catch { return 0 }
  if (-not $existed) { try { Add-SessionJsonToGitignore $Project '.claude/team/.state-upkeep.json' } catch { } }
  return $count
}

function Get-AgentMemoryReport {
  # One entry per .claude/agent-memory/<agent>/MEMORY.md: Name, Lines, Bytes, Stale (lines whose newest ISO date is
  # older than AgentMemoryStaleDays), AbsPaths (lines with a drive-letter or /home, /Users path: memories are shared
  # across machines), OverCap ($true over the line or byte cap).
  param([string]$Project)
  $out = @()
  $root = Join-Path $Project '.claude/agent-memory'
  if (-not (Test-Path -LiteralPath $root -PathType Container)) { return $out }
  $cut = (Get-Date).Date.AddDays(-$script:AgentMemoryStaleDays)
  $pathRe = '(?<![A-Za-z])[A-Za-z]:[\\/]|(?<![\w.:/])/(?:home|Users)/[\w.-]+'
  foreach ($dir in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
    $f = Join-Path $dir.FullName 'MEMORY.md'
    if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { continue }
    try {
      $lines = [System.IO.File]::ReadAllLines($f)
      $bytes = (Get-Item -LiteralPath $f).Length
      $stale = 0; $abs = 0
      foreach ($l in $lines) {
        if ($l -match $pathRe) { $abs++ }
        $newest = $null
        foreach ($m in [regex]::Matches($l, '\b\d{4}-\d{2}-\d{2}\b')) {
          $d = [datetime]::MinValue
          if ([datetime]::TryParseExact($m.Value, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$d)) {
            if ($null -eq $newest -or $d -gt $newest) { $newest = $d }
          }
        }
        if ($null -ne $newest -and $newest -lt $cut) { $stale++ }
      }
      $out += [pscustomobject]@{
        Name = $dir.Name; Lines = $lines.Length; Bytes = $bytes; Stale = $stale; AbsPaths = $abs
        OverCap = ($lines.Length -gt $script:AgentMemoryMaxLines -or $bytes -gt $script:AgentMemoryMaxBytes)
      }
    } catch { }
  }
  return $out
}

function Get-IdleAgentStateFiles {
  # Names of .claude/team/agent-state/*.md older than AgentStateIdleDays whose agent id (the part of the name after
  # the last '-') is not mentioned in state.md, i.e. the agent is not listed as running. Count = all state files.
  param([string]$Team)
  $r = @{ Count = 0; Idle = @() }
  $dir = Join-Path $Team 'agent-state'
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $r }
  $stateText = Get-AllStateText $Team
  $cut = (Get-Date).AddDays(-$script:AgentStateIdleDays)
  $files = @(Get-ChildItem -LiteralPath $dir -Filter '*.md' -File -ErrorAction SilentlyContinue)
  $r.Count = $files.Count
  foreach ($f in ($files | Sort-Object LastWriteTime)) {
    if ($f.LastWriteTime -ge $cut) { continue }
    $id = $f.BaseName
    $i = $id.LastIndexOf('-')
    if ($i -ge 0 -and $i -lt $id.Length - 1) { $id = $id.Substring($i + 1) }
    if ($stateText.IndexOf($id, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { continue }
    # The lead often writes a shortened id: its first 8 characters count as a mention too.
    if ($id.Length -gt 8 -and $stateText.IndexOf($id.Substring(0, 8), [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { continue }
    $r.Idle += $f.Name
  }
  return $r
}

function Get-AllStateText {
  # state.md plus every chat file (chats/*.md): where the lead chats list their running agents.
  param([string]$Team)
  $sb = New-Object System.Text.StringBuilder
  $sp = Join-Path $Team 'state.md'
  if (Test-Path -LiteralPath $sp -PathType Leaf) { try { [void]$sb.AppendLine([System.IO.File]::ReadAllText($sp)) } catch { } }
  $cd = Join-Path $Team 'chats'
  if (Test-Path -LiteralPath $cd -PathType Container) {
    foreach ($f in @(Get-ChildItem -LiteralPath $cd -Filter '*.md' -File -ErrorAction SilentlyContinue)) { try { [void]$sb.AppendLine([System.IO.File]::ReadAllText($f.FullName)) } catch { } }
  }
  return $sb.ToString()
}

function Get-AgentStateMismatch {
  # Compares the subagents' own state files with the lead's state.md. Finished: the file's Next says done but its
  # agent id is still in state.md (listed as running). Unlisted: the file was written in the last day, its Next is
  # not done, and state.md does not mention the id (a running agent the lead forgot). Ids match in full or by their
  # first 8 characters.
  param([string]$Team)
  $r = @{ Finished = @(); Unlisted = @() }
  $dir = Join-Path $Team 'agent-state'
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $r }
  $stateText = Get-AllStateText $Team
  $cut = (Get-Date).AddDays(-$script:AgentStateIdleDays)
  foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.md' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
    $id = $f.BaseName
    $i = $id.LastIndexOf('-')
    if ($i -ge 0 -and $i -lt $id.Length - 1) { $id = $id.Substring($i + 1) }
    $listed = ($stateText.IndexOf($id, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
      ($id.Length -gt 8 -and $stateText.IndexOf($id.Substring(0, 8), [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
    $next = ''
    try {
      $lines = [System.IO.File]::ReadAllLines($f.FullName)
      for ($k = 0; $k -lt $lines.Count; $k++) {
        if ($lines[$k] -match '^\W*next\b\W*(.*)$') {
          $next = $Matches[1].Trim()
          if (-not $next) { for ($m = $k + 1; $m -lt $lines.Count; $m++) { if ($lines[$m].Trim()) { $next = $lines[$m].Trim(); break } } }
          break
        }
      }
    } catch { continue }
    $done = ($next -match '(?i)\bdone\b')
    if ($done -and $listed) { $r.Finished += $f.Name }
    elseif (-not $done -and -not $listed -and $f.LastWriteTime -ge $cut) { $r.Unlisted += $f.Name }
  }
  return $r
}

function Get-StateUpkeepText {
  # The additionalContext of the state-upkeep hook (about StateUpkeepMaxChars characters at most).
  param([string]$Project, [string]$Team, [int]$Count, [int]$Every, [string]$ChatId = '')
  $inv = [System.Globalization.CultureInfo]::InvariantCulture
  $statePath = Join-Path $Team 'state.md'
  $now = Get-Date
  if (Test-Path -LiteralPath $statePath -PathType Leaf) {
    $lines = [System.IO.File]::ReadAllLines($statePath)
    $upd = 'none'
    foreach ($l in $lines) { if ($l -match '^\s*updated:\s*(.+?)\s*$') { $upd = $Matches[1] } }
    if ($upd.Length -gt 40) { $upd = $upd.Substring(0, 40) }
    $hours = ($now - (Get-Item -LiteralPath $statePath).LastWriteTime).TotalHours.ToString('0.#', $inv)
    $chars = ([System.IO.File]::ReadAllText($statePath)).Length
    $longN = @($lines | Where-Object { $_.Length -gt $script:StateMaxLineChars }).Count
    $longTxt = ''; if ($longN -gt 0) { $longTxt = " $longN line(s) over $($script:StateMaxLineChars) chars: split or move them." }
    $stateInfo = "Now: $($lines.Length) lines (cap $($script:CrewCaps['state.md'])), $chars chars (cap $($script:StateMaxChars)), updated: $upd, last edit $hours h ago.$longTxt"
  } else {
    $stateInfo = 'state.md is missing: create it from templates/state.md of agent-crew.'
  }
  $arch = 'state-archive.md'
  $existing = @(Get-ChildItem -LiteralPath $Team -Filter 'state-*.md' -File -ErrorAction SilentlyContinue | Sort-Object Name)
  if ($existing.Count -gt 0) { $arch = $existing[0].Name }
  $chatPart = ''
  if ($ChatId) { $chatPart = "your chat file .claude/team/chats/$ChatId.md (rewrite Working on to what is true now, delete finished Next items and agents) and " }
  $head = "agent-crew state upkeep (prompt $Count, every $Every). In THIS reply, yourself, without asking the user, with the Edit tool (not sed or echo): (1) EDIT $($chatPart).claude/team/state.md (the shared board), do not append: move finished or invalid lines to the archive file next to it ($arch), refresh stale lines (dates, status, pending approvals, running agents), merge duplicates, add new decisions, pending work and user requests from the recent messages; the updated: line is set by the hook. state.md holds only the current situation: move any lasting rule or must-not-forget fact out of it, to .claude/team/shared/lead-rules.md (printed at every start and after each compaction) or routing.md Learned rules. $stateInfo (2) Sub-agents:"
  $tail = " Prune flagged memories (keep reusable general rules, move per-task logs to an archive file in the same folder, fix stale or wrong facts and machine-specific absolute paths) yourself where you may write, else delegate; move idle agent-state files to agent-state/_archive/. Then tell the user ONE short line only, e.g. 'state updated'."
  $flags = @()
  foreach ($m in @(Get-AgentMemoryReport $Project)) {
    $parts = @()
    if ($m.Lines -gt $script:AgentMemoryMaxLines) { $parts += "$($m.Lines) lines" }
    if ($m.Bytes -gt $script:AgentMemoryMaxBytes) { $parts += ('{0} KB' -f [Math]::Round($m.Bytes / 1024.0, 0)) }
    if ($m.Stale -gt 0) { $parts += "$($m.Stale) dated >$($script:AgentMemoryStaleDays)d" }
    if ($m.AbsPaths -gt 0) { $parts += "$($m.AbsPaths) abs paths" }
    if ($parts.Count -gt 0) { $flags += ($m.Name + ': ' + ($parts -join ', ')) }
  }
  $idle = Get-IdleAgentStateFiles $Team
  $budget = $script:StateUpkeepMaxChars - $head.Length - $tail.Length - 60
  $mem = ''
  if ($flags.Count -gt 0) {
    $shown = @(); $used = 0
    foreach ($f in $flags) {
      if ($used + $f.Length + 2 -gt [int]($budget * 0.65) -and $shown.Count -gt 0) { break }
      $shown += $f; $used += $f.Length + 2
    }
    $more = ''
    if ($shown.Count -lt $flags.Count) { $more = " (+$($flags.Count - $shown.Count) more)" }
    $mem = ' memories flagged: ' + ($shown -join '; ') + $more + '.'
  } else {
    $mem = ' no memory flagged.'
  }
  $st = " agent-state files: $($idle.Count)"
  if ($idle.Idle.Count -gt 0) {
    $names = @(); $used = 0; $left = $budget - $mem.Length
    foreach ($n in $idle.Idle) {
      if ($used + $n.Length + 2 -gt $left -and $names.Count -gt 0) { break }
      $names += $n; $used += $n.Length + 2
    }
    $more = ''
    if ($names.Count -lt $idle.Idle.Count) { $more = " (+$($idle.Idle.Count - $names.Count) more)" }
    $st += ', idle over ' + $script:AgentStateIdleDays + ' d and not running: ' + ($names -join ', ') + $more
  }
  $st += '.'
  $mm = Get-AgentStateMismatch $Team
  if ($mm.Finished.Count -gt 0) { $st += ' Done but still in state.md: ' + (($mm.Finished | Select-Object -First 4) -join ', ') + '.' }
  if ($mm.Unlisted.Count -gt 0) { $st += ' Working but missing from state.md: ' + (($mm.Unlisted | Select-Object -First 4) -join ', ') + '.' }
  $text = $head + $mem + $st + $tail
  if ($text.Length -gt $script:StateUpkeepMaxChars) { $text = $text.Substring(0, $script:StateUpkeepMaxChars - 3) + '...' }
  return $text
}

# ---------- chats (several lead sessions in one project) ----------
# Every lead chat keeps its own state file, .claude/team/chats/<chat-id>.md (what it works on, its running agents);
# .claude/team/state.md is the shared board (goal, open tasks with their owner chat, messages between chats). The
# hooks keep a small status file per chat, chats/<chat-id>.json: the Claude Code process id and start time (to see
# whether the chat is still open), when it was last seen (prompt, agent return, start) and when it ended
# (SessionEnd). A chat is `closed` when it ended or its process is gone, `active` when seen in the last
# ChatActiveMinutes, else `idle` (open, but nobody is typing in it: it reads messages only at its next prompt).
$script:ChatActiveMinutes = 10
$script:ChatArchiveDays = 3
$script:ChatArchiveKeepDays = 14
$script:ChatMaxLines = 40
$script:ChatMaxChars = 4000

function Get-ChatId {
  # The first 8 letters and digits of Claude Code's session_id, lower-case; '' without one.
  param([string]$SessionId)
  $s = ([string]$SessionId -replace '[^A-Za-z0-9]', '').ToLowerInvariant()
  if ($s.Length -lt 4) { return '' }
  return $s.Substring(0, [Math]::Min(8, $s.Length))
}

function Get-ClaudeProcess {
  # The Claude Code process that started this hook: the nearest ancestor named claude or node. @{ Pid; Start } or $null.
  # AGENT_CREW_CHAT_PROCESS=none skips the lookup (tests).
  if ([Environment]::GetEnvironmentVariable('AGENT_CREW_CHAT_PROCESS') -eq 'none') { return $null }
  try {
    $cur = $PID
    for ($n = 0; $n -lt 8; $n++) {
      $p = $null
      try { $p = Get-CimInstance Win32_Process -Filter "ProcessId=$cur" -ErrorAction Stop } catch { $p = $null }
      if ($null -eq $p) {
        $gp = Get-Process -Id $cur -ErrorAction Stop
        if (-not $gp.PSObject.Properties['Parent'] -or $null -eq $gp.Parent) { return $null }
        $par = $gp.Parent
        if ($par.ProcessName -match '^(claude|node)$') { return @{ Pid = $par.Id; Start = $par.StartTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') } }
        $cur = $par.Id; continue
      }
      $parentId = [int]$p.ParentProcessId
      if ($parentId -le 0) { return $null }
      $pp = Get-CimInstance Win32_Process -Filter "ProcessId=$parentId" -ErrorAction Stop
      if ($null -eq $pp) { return $null }
      if ($pp.Name -match '^(claude|node)(\.exe)?$') {
        return @{ Pid = $parentId; Start = ([datetime]$pp.CreationDate).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
      }
      $cur = $parentId
    }
  } catch { }
  return $null
}

function Get-ChatInfoPath { param([string]$Team, [string]$ChatId) return (Join-Path $Team "chats/$ChatId.json") }
function Get-ChatStatePath { param([string]$Team, [string]$ChatId) return (Join-Path $Team "chats/$ChatId.md") }

function Save-ChatInfo {
  param([string]$Path, $Info)
  $dir = Split-Path -Parent $Path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  # Written next to it and swapped in, so a hook of the same chat running in parallel never reads half a file.
  $tmp = "$Path.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
  [System.IO.File]::WriteAllText($tmp, ($Info | ConvertTo-Json -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
  for ($try = 1; $try -le 5; $try++) {
    try {
      if (Test-Path -LiteralPath $Path -PathType Leaf) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [System.IO.File]::Move($tmp, $Path) }
      return
    } catch {
      if ($try -eq 5) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; throw }
      Start-Sleep -Milliseconds (20 * $try)
    }
  }
}

function ConvertTo-IsoText {
  # PowerShell 7 turns ISO dates in JSON into [datetime]; this gives the original UTC text back. Other values pass.
  param($Value)
  if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture) }
  return $Value
}

function Read-ChatInfo {
  param([string]$Path)
  $j = Read-JsonFile $Path
  # The file exists but could not be read: another hook is writing it. Try again before calling it missing.
  for ($try = 1; $try -le 4 -and $null -eq $j -and (Test-Path -LiteralPath $Path -PathType Leaf); $try++) {
    Start-Sleep -Milliseconds (20 * $try)
    $j = Read-JsonFile $Path
  }
  if ($null -eq $j) { return $null }
  # Every field is kept (the work clock adds its own), the known ones always exist.
  $h = [ordered]@{}
  foreach ($k in 'chat_id', 'session_id', 'pid', 'pid_start', 'started', 'last_seen', 'ended', 'end_reason') {
    $h[$k] = if ($j.PSObject.Properties[$k]) { ConvertTo-IsoText $j.$k } else { $null }
  }
  foreach ($p in $j.PSObject.Properties) { if (-not $h.Contains($p.Name)) { $h[$p.Name] = ConvertTo-IsoText $p.Value } }
  return $h
}

function Register-Chat {
  # SessionStart: creates or refreshes chats/<id>.json with the current Claude Code process. Returns the chat id.
  param([string]$Team, [string]$SessionId, [switch]$NoProcess)
  $id = Get-ChatId $SessionId
  if (-not $id) { return '' }
  $path = Get-ChatInfoPath $Team $id
  $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  $info = Read-ChatInfo $path
  if ($null -eq $info) { $info = [ordered]@{ chat_id = $id; session_id = $SessionId; pid = $null; pid_start = $null; started = $now; last_seen = $now; ended = $null; end_reason = $null } }
  if (-not $NoProcess) {
    $proc = Get-ClaudeProcess
    if ($proc) { $info.pid = $proc.Pid; $info.pid_start = $proc.Start }
  }
  $info.last_seen = $now; $info.ended = $null; $info.end_reason = $null
  Save-ChatInfo $path $info
  try { Add-SessionJsonToGitignore (Split-Path -Parent (Split-Path -Parent $Team)) '.claude/team/chats/' } catch { }
  return $id
}

function Update-ChatSeen {
  # A prompt or an agent return: refresh last_seen (creating the file when the chat started before this version).
  param([string]$Team, [string]$SessionId)
  $id = Get-ChatId $SessionId
  if (-not $id) { return '' }
  $path = Get-ChatInfoPath $Team $id
  $info = Read-ChatInfo $path
  if ($null -eq $info) { return (Register-Chat $Team $SessionId) }
  $info.last_seen = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
  if ($info.ended) { $info.ended = $null; $info.end_reason = $null }
  Save-ChatInfo $path $info
  return $id
}

function Close-Chat {
  param([string]$Team, [string]$SessionId, [string]$Reason)
  $id = Get-ChatId $SessionId
  if (-not $id) { return }
  $path = Get-ChatInfoPath $Team $id
  $info = Read-ChatInfo $path
  if ($null -eq $info) { return }
  $info.ended = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'); $info.end_reason = $Reason
  Save-ChatInfo $path $info
}

function ConvertFrom-IsoTime {
  param($Value)
  $d = [datetime]::MinValue
  if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
  if ([datetime]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$d)) { return $d }
  return $null
}

function Get-ChatStatus {
  # closed | active | idle for a chat info (see the section comment).
  param($Info)
  if ($null -eq $Info) { return 'closed' }
  if ($Info.ended) { return 'closed' }
  if ($Info.pid) {
    $alive = $false
    try {
      $p = Get-Process -Id ([int]$Info.pid) -ErrorAction Stop
      $alive = $true
      if ($Info.pid_start) {
        $want = ConvertFrom-IsoTime $Info.pid_start
        if ($want -and [Math]::Abs(($p.StartTime.ToUniversalTime() - $want).TotalSeconds) -gt 5) { $alive = $false }
      }
    } catch { $alive = $false }
    if (-not $alive) { return 'closed' }
  }
  $seen = ConvertFrom-IsoTime $Info.last_seen
  if ($seen -and ((Get-Date).ToUniversalTime() - $seen).TotalMinutes -le $script:ChatActiveMinutes) { return 'active' }
  if (-not $Info.pid -and $seen -and ((Get-Date).ToUniversalTime() - $seen).TotalDays -gt $script:ChatArchiveDays) { return 'closed' }
  return 'idle'
}

function Get-ChatGoal {
  # The first non-empty, non-comment line under "## Goal" in chats/<id>.md (cut at 80 characters), or ''.
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
  $in = $false
  foreach ($l in [System.IO.File]::ReadAllLines($Path)) {
    if ($l -match '^##\s+(.+?)\s*$') { $in = ($Matches[1] -match '(?i)^goal'); continue }
    if ($in -and $l.Trim() -and $l.Trim() -notmatch '^<!--') { $t = $l.Trim().TrimStart('-', ' '); if ($t.Length -gt 80) { $t = $t.Substring(0, 80) }; return $t }
  }
  return ''
}

function Get-ChatMessagingName {
  # The chat's name for Claude Code's cross-session messaging, from a `messaging: <name>` line in chats/<id>.md
  # (the lead writes it after running ListAgents once), or ''.
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
  foreach ($l in [System.IO.File]::ReadAllLines($Path)) {
    if ($l -match '^\s*messaging:\s*(.+?)\s*$') { $n = $Matches[1]; if ($n -notmatch '^<') { if ($n.Length -gt 80) { $n = $n.Substring(0, 80) }; return $n } }
  }
  return ''
}

function Get-Chats {
  # Every chat in chats/*.json (not the archive): Id, Status, LastSeen (text), Goal, Messaging.
  param([string]$Team)
  $out = @()
  $dir = Join-Path $Team 'chats'
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $out }
  foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
    $info = Read-ChatInfo $f.FullName
    if ($null -eq $info) { continue }
    $id = [string]$info.chat_id; if (-not $id) { $id = $f.BaseName }
    $sp = Get-ChatStatePath $Team $id
    $out += [pscustomobject]@{ Id = $id; Status = (Get-ChatStatus $info); LastSeen = [string]$info.last_seen; Goal = (Get-ChatGoal $sp); Messaging = (Get-ChatMessagingName $sp); Info = $info }
  }
  return $out
}

function Move-OldChats {
  # Closed chats not seen for ChatArchiveDays move to chats/_archive/; archived files older than ChatArchiveKeepDays go.
  param([string]$Team)
  $dir = Join-Path $Team 'chats'
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return }
  $arch = Join-Path $dir '_archive'
  $now = (Get-Date).ToUniversalTime()
  foreach ($c in @(Get-Chats $Team)) {
    if ($c.Status -ne 'closed') { continue }
    $seen = ConvertFrom-IsoTime $c.Info.last_seen
    if ($seen -and ($now - $seen).TotalDays -le $script:ChatArchiveDays) { continue }
    if (-not (Test-Path -LiteralPath $arch)) { New-Item -ItemType Directory -Force -Path $arch | Out-Null }
    foreach ($ext in 'json', 'md') {
      $src = Join-Path $dir "$($c.Id).$ext"
      if (Test-Path -LiteralPath $src -PathType Leaf) {
        $dst = Join-Path $arch "$($c.Id).$ext"
        Move-Item -LiteralPath $src -Destination $dst -Force
        # A move keeps the old write time: without this the cleanup below would delete a long-closed chat at once.
        (Get-Item -LiteralPath $dst).LastWriteTimeUtc = $now
      }
    }
  }
  if (Test-Path -LiteralPath $arch -PathType Container) {
    $cut = (Get-Date).AddDays(-$script:ChatArchiveKeepDays)
    foreach ($f in @(Get-ChildItem -LiteralPath $arch -File | Where-Object { $_.LastWriteTime -lt $cut })) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
  }
}

function Get-BoardMessages {
  # Lines of the board (state.md) addressed to this chat: they contain @<chat-id>. At most 5, each cut at 200 chars.
  param([string]$Team, [string]$ChatId)
  $out = @()
  if (-not $ChatId) { return $out }
  $sp = Join-Path $Team 'state.md'
  if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { return $out }
  foreach ($l in [System.IO.File]::ReadAllLines($sp)) {
    if ($l.IndexOf('@' + $ChatId, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
      $t = $l.Trim(); if ($t.Length -gt 200) { $t = $t.Substring(0, 200) }
      $out += $t
      if ($out.Count -ge 5) { break }
    }
  }
  return $out
}

function Get-OrphanTasks {
  # Board lines with `owner: <chat-id>` whose chat is closed (or unknown): work nobody is doing any more. At most 5.
  param([string]$Team, $Chats)
  $out = @()
  $sp = Join-Path $Team 'state.md'
  if (-not (Test-Path -LiteralPath $sp -PathType Leaf)) { return $out }
  $status = @{}
  foreach ($c in @($Chats)) { $status[$c.Id] = $c.Status }
  foreach ($l in [System.IO.File]::ReadAllLines($sp)) {
    if ($l -match '(?i)owner:\s*([0-9a-z]{4,8})\b') {
      $o = $Matches[1].ToLowerInvariant()
      if (-not $status.ContainsKey($o) -or $status[$o] -eq 'closed') {
        $t = $l.Trim(); if ($t.Length -gt 160) { $t = $t.Substring(0, 160) }
        $out += $t
        if ($out.Count -ge 5) { break }
      }
    }
  }
  return $out
}

function Get-ChatBrief {
  # The chat part of the session-start text: who this chat is, its state file, the other chats, messages, orphan tasks.
  param([string]$Team, [string]$ChatId)
  if (-not $ChatId) { return '' }
  $chats = @(Get-Chats $Team)
  $mine = Get-ChatStatePath $Team $ChatId
  $has = Test-Path -LiteralPath $mine -PathType Leaf
  $lines = @()
  $lines += "agent-crew: this chat is $ChatId. Its own state file is .claude/team/chats/$ChatId.md (what this chat works on, its running agents; caps $($script:ChatMaxLines) lines, $($script:ChatMaxChars) characters)" + $(if ($has) { '.' } else { ': create it now from templates/chat.md of agent-crew, starting from the board and the other chats below.' })
  $lines += "The shared board is .claude/team/state.md: project goal, open tasks with owner: <chat-id>, a record of messages between chats (@<chat-id>: text; delete it once handled)."
  if ($has -and -not (Get-ChatMessagingName $mine)) { $lines += "Run ListAgents once and write its first line's session name into your chat file as 'messaging: <name>', so other chats can message you directly." }
  $others = @($chats | Where-Object { $_.Id -ne $ChatId })
  if ($others.Count -gt 0) {
    $lines += 'Other chats in this project:'
    foreach ($c in ($others | Select-Object -First 8)) {
      $g = if ($c.Goal) { " - $($c.Goal)" } else { '' }
      $m = if ($c.Messaging) { ", messaging: $($c.Messaging)" } else { '' }
      $lines += "- $($c.Id) $($c.Status), last seen $($c.LastSeen)$m$g"
    }
    $lines += "active = working now; idle = open, nobody typing; closed = gone (take over its open work from its chats/<id>.md). To hand work to an open chat, note it on the board and send it a SendMessage to its messaging name: an idle chat starts working on the message at once."
  }
  $msgs = @(Get-BoardMessages $Team $ChatId)
  if ($msgs.Count -gt 0) { $lines += 'Messages for you on the board:'; $lines += @($msgs | ForEach-Object { "- $_" }) }
  $orph = @(Get-OrphanTasks $Team $chats)
  if ($orph.Count -gt 0) { $lines += 'Open tasks owned by a closed chat (take them over or reassign):'; $lines += @($orph | ForEach-Object { "- $_" }) }
  return ($lines -join "`n")
}

function Get-UpkeepProblems {
  # Short descriptions of what is wrong with the state files right now; empty when all is well. Used by state-upkeep
  # (every prompt) and agent-return, so a problem is repeated until it is fixed instead of being mentioned once.
  param([string]$Root, [string]$Team, [string]$ChatId, [switch]$SkipCovered)
  # -SkipCovered: only what the full state-upkeep text does not already report (chat file, messages).
  $p = @()
  if (-not $SkipCovered) {
    foreach ($v in @(Get-CapViolations $Team | Where-Object { $_ -like 'state.md *' })) { $p += "board $v" }
    $sp = Join-Path $Team 'state.md'
    $long = Get-StateLongLines $sp
    if ($long -gt 0) { $p += "state.md has $long line(s) over $($script:StateMaxLineChars) characters" }
  }
  if ($ChatId) {
    $cp = Get-ChatStatePath $Team $ChatId
    if (-not (Test-Path -LiteralPath $cp -PathType Leaf)) { $p += "your chat file .claude/team/chats/$ChatId.md is missing" }
    else {
      $cl = Get-LineCount $cp; $cc = ([System.IO.File]::ReadAllText($cp)).Length
      if ($cl -gt $script:ChatMaxLines -or $cc -gt $script:ChatMaxChars) { $p += "chats/$ChatId.md has $cl lines and $cc characters (caps $($script:ChatMaxLines), $($script:ChatMaxChars))" }
    }
    $msgs = @(Get-BoardMessages $Team $ChatId)
    if ($msgs.Count -gt 0) { $p += ("message(s) for you on the board: " + (($msgs | Select-Object -First 2) -join ' | ')) }
    # Tasks of a closed chat: said once at session start used to be forgotten, so it repeats until taken over.
    $orph = @(Get-OrphanTasks $Team @(Get-Chats $Team))
    if ($orph.Count -gt 0) {
      $show = @($orph | Select-Object -First 2 | ForEach-Object { if ($_.Length -gt 90) { $_.Substring(0, 90) + '...' } else { $_ } })
      $p += ("$($orph.Count) open task(s) on the board owned by a closed chat: take them over (owner: $ChatId), hand them to another chat or close them: " + ($show -join ' | '))
    }
  }
  if ($SkipCovered) { return $p }
  $mm = Get-AgentStateMismatch $Team
  if ($mm.Finished.Count -gt 0) { $p += ('agent done but still listed as running: ' + (($mm.Finished | Select-Object -First 3) -join ', ')) }
  if ($mm.Unlisted.Count -gt 0) { $p += ('agent working but not listed in any state file: ' + (($mm.Unlisted | Select-Object -First 3) -join ', ')) }
  return $p
}

function Get-UpkeepNag {
  # One short reminder from Get-UpkeepProblems, or '' when there is nothing to fix.
  param([string[]]$Problems)
  if (@($Problems).Count -eq 0) { return '' }
  $t = 'agent-crew upkeep, still open: ' + (($Problems | Select-Object -First 5) -join '; ') + '. Fix it yourself in this reply (housekeeping: do not ask the user whether to do it), then tell the user one short line of what you changed.'
  if ($t.Length -gt 900) { $t = $t.Substring(0, 897) + '...' }
  return $t
}

function Get-ShellTeamWrites {
  # Team files a Bash or PowerShell command writes in place (sed -i, perl -i, tee, a > or >> redirect, Set-Content,
  # Add-Content, Out-File), as paths relative to the project root. Empty when it only reads them.
  param([string]$Command)
  $out = @()
  if (-not $Command) { return $out }
  $file = '(?:state\.md|chats[\\/][0-9A-Za-z_-]+\.md|routing\.md|roster\.md|lead-rules\.md)'
  $inPlace = $Command -match '(?i)\bsed\b[^|;&]*\s-[a-z]*i|\bperl\b[^|;&]*\s-[a-z]*i|\bawk\b[^|;&]*-i\s*inplace|\btee\b|Set-Content|Add-Content|Out-File'
  $names = @()
  if ($inPlace) {
    foreach ($m in [regex]::Matches($Command, $file)) { $names += $m.Value }
  }
  foreach ($m in [regex]::Matches($Command, ">{1,2}\s*['`"]?[^\s;|&'`"]*?($file)")) { $names += $m.Groups[1].Value }
  foreach ($n in $names) {
    $n = $n -replace '\\', '/'
    $rel = if ($n -like 'lead-rules.md') { '.claude/team/shared/lead-rules.md' } else { ".claude/team/$n" }
    if ($out -notcontains $rel) { $out += $rel }
  }
  return $out
}

function Set-UpdatedStamp {
  # Sets the `updated:` line of a state file (state.md, chats/<id>.md) to the real time in UTC, so a stale or guessed
  # date cannot mislead a later reader or the compaction. Only an existing line (the templates have one) is changed;
  # a file without it is left alone. True when changed.
  # The file stays open against other writers from the read to the write, so an edit another chat saves meanwhile
  # is never overwritten with older text. A busy file, or one that is not valid UTF-8, is left as it is.
  param([string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
  $fs = $null
  for ($try = 1; $try -le 4 -and $null -eq $fs; $try++) {
    try { $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::Read) }
    catch { if ($try -eq 4) { return $false }; Start-Sleep -Milliseconds (25 * $try) }
  }
  try {
    $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
    $bytes = New-Object byte[] $fs.Length
    $got = 0
    while ($got -lt $bytes.Length) { $n = $fs.Read($bytes, $got, $bytes.Length - $got); if ($n -le 0) { break }; $got += $n }
    if ($got -ne $bytes.Length) { return $false }
    try { $text = $utf8.GetString($bytes) } catch { return $false }
    $stamp = 'updated: ' + (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm', [System.Globalization.CultureInfo]::InvariantCulture) + 'Z'
    $ms = ([regex]'(?m)^updated:[^\r\n]*').Matches($text)
    if ($ms.Count -eq 0) { return $false }
    $last = $ms[$ms.Count - 1]
    if ($last.Value.Trim() -eq $stamp) { return $false }
    $new = $text.Substring(0, $last.Index) + $stamp + $text.Substring($last.Index + $last.Length)
    $nb = $utf8.GetBytes($new)
    $fs.Position = 0
    $fs.Write($nb, 0, $nb.Length)
    $fs.SetLength($nb.Length)
    return $true
  } finally { $fs.Dispose() }
}

function Get-LeadFile {
  # The lead's agent file: the project's .claude/agents/lead.md if it has one, else the user's
  # <config>/agents/lead.md. '' when none is found.
  param([string]$Root)
  $cands = @((Join-Path $Root '.claude/agents/lead.md')) + @(Get-UserClaudeHomes | ForEach-Object { Join-Path $_ 'agents/lead.md' })
  foreach ($f in $cands) { if (Test-Path -LiteralPath $f -PathType Leaf) { return $f } }
  return ''
}

function Get-LeadFileStamp {
  # Last write time (UTC, ISO) of the lead file, '' when there is none.
  param([string]$File)
  if (-not $File -or -not (Test-Path -LiteralPath $File -PathType Leaf)) { return '' }
  return (Get-Item -LiteralPath $File).LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Set-ChatLeadLoaded {
  # SessionStart: records which lead file version this chat loaded (chats/<id>.json lead_loaded, crew_version).
  param([string]$Team, [string]$ChatId, [string]$Root)
  if (-not $ChatId) { return }
  $path = Get-ChatInfoPath $Team $ChatId
  $info = Read-ChatInfo $path
  if ($null -eq $info) { return }
  $info['lead_loaded'] = Get-LeadFileStamp (Get-LeadFile $Root)
  $info['crew_version'] = Get-CrewVersion
  Save-ChatInfo $path $info
}

function Get-LeadChangeNotice {
  # A prompt or an agent return in the main session: when the lead file was changed (an agent-crew update, or an
  # edit) after this chat loaded it, says once to read it again, and records the new version. Claude Code loads the
  # lead's instructions when the session starts, so without this a running chat would keep the old rules until a
  # restart. A chat without lead_loaded (started before 1.2.2) compares with its start time.
  param([string]$Team, [string]$ChatId, [string]$Root)
  if (-not $ChatId) { return '' }
  $path = Get-ChatInfoPath $Team $ChatId
  $info = Read-ChatInfo $path
  if ($null -eq $info) { return '' }
  $lf = Get-LeadFile $Root
  $now = Get-LeadFileStamp $lf
  if (-not $now) { return '' }
  $seen = if ($info.Contains('lead_loaded') -and $info['lead_loaded']) { [string]$info['lead_loaded'] } else { [string]$info.started }
  $a = ConvertFrom-IsoTime $now
  $b = ConvertFrom-IsoTime $seen
  if ($null -eq $a -or $null -eq $b -or $a -le $b.AddSeconds(1)) { return '' }
  $old = if ($info.Contains('crew_version') -and $info['crew_version']) { [string]$info['crew_version'] } else { '' }
  $new = Get-CrewVersion
  $info['lead_loaded'] = $now
  $info['crew_version'] = $new
  Save-ChatInfo $path $info
  $ver = if ($old -and $new -and $old -ne $new) { " (agent-crew $old -> $new)" } elseif ($new) { " (agent-crew $new)" } else { '' }
  $log = Join-Path (Split-Path -Parent $PSScriptRoot) 'CHANGELOG.md'
  $what = if ($old -ne $new -and (Test-Path -LiteralPath $log -PathType Leaf)) { " What changed (only if the user asks): $log." } else { '' }
  return "agent-crew: your instructions changed while this chat was open$ver. Read the whole of $lf now and follow that version from here on; it replaces the one this chat started with. No restart is needed.$what"
}

function Get-BigTaskOutputs {
  # Background task output files of Claude Code (<temp>/claude/<hash>/<session>/tasks/*.output) over $MinMB.
  # A command stuck in a loop (seen: an interactive Python printing the same error) writes one of these until
  # Claude Code stops it at about 5 GB, and the file stays on the system disk.
  param([int]$MinMB = 200)
  $base = Join-Path ([System.IO.Path]::GetTempPath()) 'claude'
  if ($env:AGENT_CREW_TASK_DIR) { $base = $env:AGENT_CREW_TASK_DIR }
  if (-not (Test-Path -LiteralPath $base -PathType Container)) { return @() }
  $out = @()
  foreach ($h in @(Get-ChildItem -LiteralPath $base -Directory -ErrorAction SilentlyContinue)) {
    foreach ($s in @(Get-ChildItem -LiteralPath $h.FullName -Directory -ErrorAction SilentlyContinue)) {
      $t = Join-Path $s.FullName 'tasks'
      if (-not (Test-Path -LiteralPath $t -PathType Container)) { continue }
      foreach ($f in @(Get-ChildItem -LiteralPath $t -Filter '*.output' -File -ErrorAction SilentlyContinue)) {
        if ($f.Length -ge ([long]$MinMB * 1MB)) { $out += [pscustomobject]@{ Path = $f.FullName; MB = [math]::Round($f.Length / 1MB) } }
      }
    }
  }
  return $out
}

function Get-BigTaskOutputNotice {
  param([int]$MinMB = 200)
  $big = @(Get-BigTaskOutputs $MinMB)
  if ($big.Count -eq 0) { return '' }
  $list = ($big | Select-Object -First 3 | ForEach-Object { "$($_.Path) ($($_.MB) MB)" }) -join '; '
  return "agent-crew: background command output over $MinMB MB on the system disk: $list. A command is probably stuck in a loop: if it is one of yours, stop it (TaskStop) and fix the command; then delete the file (a finished or stopped task's output is not needed). Tell the user one line."
}

function Get-StandInName {
  # The agent a general-purpose call stands in for: the lead runs an agent that this chat has not loaded yet (added
  # after the chat started) as general-purpose with a description that starts with "[<name>]". '' otherwise.
  param([string]$Type, [string]$Description)
  $t = Get-AgentName $Type
  if ($t -and $t -notin @('general-purpose', 'claude')) { return '' }
  if ($Description -match '^\s*\[([A-Za-z0-9][\w.-]*)\]') { return $Matches[1].ToLowerInvariant() }
  return ''
}

function Get-LeadInstructions {
  # The body of the lead's agent file (front matter removed). '' when none is found.
  param([string]$Root)
  $f = Get-LeadFile $Root
  if (-not $f) { return '' }
  $t = [System.IO.File]::ReadAllText($f)
  if ($t -match '^\s*---\r?\n[\s\S]*?\r?\n---\r?\n') { $t = $t.Substring($Matches[0].Length) }
  return $t.Trim()
}

# ---------- hook output size ----------
# Claude Code keeps a hook's stdout in the context only up to about 10,000 characters; a longer output is saved to a
# file and the model sees a ~2 KB preview of it (measured: 9,534 characters came through, 11.9 KB did not). So a
# SessionStart message that pastes the lead's instructions or whole team files silently loses most of them.
$script:HookOutputCap = 9000

function Write-CappedOutput {
  # Prints the parts (in order) as one message under $script:HookOutputCap characters. Each part is a string or
  # @{ Text = '...'; Short = '...' }: when the whole is too long, the biggest parts that have a Short are replaced by
  # it (a pointer such as "read <file>") until it fits; what still does not fit is cut with a note.
  param([object[]]$Parts, [int]$Cap = $script:HookOutputCap)
  $items = @()
  foreach ($p in $Parts) {
    if ($null -eq $p) { continue }
    if ($p -is [hashtable]) { if ($p.Text) { $items += @{ Text = [string]$p.Text; Short = $p.Short } } }
    elseif ([string]$p) { $items += @{ Text = [string]$p; Short = $null } }
  }
  $len = { param($xs) ($xs | ForEach-Object { $_.Text.Length + 1 } | Measure-Object -Sum).Sum }
  while ((& $len $items) -gt $Cap) {
    $big = $items | Where-Object { $_.Short -and $_.Text -ne $_.Short } | Sort-Object { $_.Text.Length } -Descending | Select-Object -First 1
    if (-not $big) { break }
    $big.Text = [string]$big.Short
  }
  $text = ($items | ForEach-Object { $_.Text }) -join "`n"
  if ($text.Length -gt $Cap) {
    $note = "`n[agent-crew: message cut at $Cap characters; Claude Code would hide a longer hook output]"
    $text = $text.Substring(0, $Cap - $note.Length) + $note
  }
  if ($text) { Write-Output $text }
}

# ---------- the main session runs as the lead ----------
function Set-ProjectAgentSetting {
  # Adds "agent": "<Name>" to <project>/.claude/settings.local.json so Claude Code starts the main session as that
  # agent (its file becomes the system prompt: complete, cached, and kept through compactions). An existing "agent"
  # key is the user's choice and is never changed. The file is edited as text: the key is inserted right after the
  # opening brace, everything else stays byte for byte. Returns 'created', 'changed', 'kept' (a key exists),
  # 'unreadable' (not plain valid JSON) or 'failed'.
  param([string]$Project, [string]$Name = 'lead')
  $path = Join-Path $Project '.claude/settings.local.json'
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  $existed = Test-Path -LiteralPath $path -PathType Leaf
  try {
    if ($existed) {
      $text = $utf8.GetString([System.IO.File]::ReadAllBytes($path))
      $j = $null
      try { $j = $text.TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop } catch { return 'unreadable' }
      if ($null -eq $j -or $j -is [array] -or $j -is [string] -or $j -is [ValueType]) { return 'unreadable' }
      if ($j.PSObject.Properties['agent']) { return 'kept' }
      $open = $text.IndexOf('{')
      if ($open -lt 0) { return 'unreadable' }
      $k = $open + 1; $ws = ''
      while ($k -lt $text.Length -and [char]::IsWhiteSpace($text[$k])) { $ws += $text[$k]; $k++ }
      if (-not $ws) { $ws = ' ' }
      $empty = ($k -lt $text.Length -and $text[$k] -eq '}')
      $ins = if ($empty) { "$ws`"agent`": `"$Name`"$ws" } else { "$ws`"agent`": `"$Name`",$ws" }
      $new = $text.Substring(0, $open + 1) + $ins + $text.Substring($k)
    } else {
      $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path)
      $new = "{`n  `"agent`": `"$Name`"`n}`n"
    }
    $tmp = "$path.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8)).tmp"
    [System.IO.File]::WriteAllBytes($tmp, $utf8.GetBytes($new))
    for ($try = 1; $try -le 5; $try++) {
      try {
        if ($existed) { [System.IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [System.IO.File]::Move($tmp, $path) }
        if ($existed) { return 'changed' } else { return 'created' }
      } catch {
        if ($try -eq 5) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue; return 'failed' }
        Start-Sleep -Milliseconds (50 * $try)
      }
    }
  } catch { return 'failed' }
  return 'failed'
}

function Invoke-LeadAgentSync {
  # SessionStart: makes the project's main session start as the lead (settings.local.json "agent": "lead") unless
  # .claude/team/session.json says "lead_as_main_agent": false. Returns the lines to print (possibly none).
  param([string]$Team, [string]$Project)
  $j = Read-JsonFile (Join-Path $Team 'session.json')
  if ($j -and $j.PSObject.Properties['lead_as_main_agent'] -and $j.lead_as_main_agent -eq $false) { return @() }
  if (-not (Get-LeadFile $Project)) { return @() }
  # A main agent chosen in the project's shared settings or in the user's own settings is a choice too: the local file
  # would override it.
  foreach ($f in @((Join-Path $Project '.claude/settings.json')) + @(Get-UserClaudeHomes | ForEach-Object { Join-Path $_ 'settings.json' })) {
    $s = Read-JsonFile $f
    if ($s -and $s.PSObject.Properties['agent'] -and $s.agent) { return @() }
  }
  $res = Set-ProjectAgentSetting $Project 'lead'
  if ($res -eq 'created' -or $res -eq 'changed') {
    return @('agent-crew: set "agent": "lead" in .claude/settings.local.json: from the next session start Claude Code loads the lead instructions as the system prompt (whole, and kept through compactions). Opt out with "lead_as_main_agent": false in .claude/team/session.json and remove the key.')
  }
  if ($res -eq 'unreadable') { return @('agent-crew: .claude/settings.local.json is not plain valid JSON (comments?); "agent": "lead" was not added, so this chat gets the lead instructions only by reading the lead file.') }
  return @()
}

# ---------- routing rows (routing-check hook) ----------
function Get-RoutingRows {
  # Rows of every table in routing.md that has a Model column: @{ Job (first cell); Model (lower case, no backticks);
  # Text (the whole row) }.
  param([string]$Path)
  $out = @()
  $modelCol = -1
  foreach ($l in [System.IO.File]::ReadAllLines($Path)) {
    if ($l -notmatch '^\s*\|') { $modelCol = -1; continue }
    $cells = @($l.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
    $hdr = -1
    for ($c = 0; $c -lt $cells.Count; $c++) { if ($cells[$c] -ieq 'Model') { $hdr = $c } }
    if ($hdr -ge 0) { $modelCol = $hdr; continue }
    if ($modelCol -lt 0 -or $cells.Count -le $modelCol) { continue }
    if ($cells[0] -match '^[-: ]*$') { continue }
    $m = $cells[$modelCol].Trim('`', ' ').ToLowerInvariant()
    if (-not $m -or $m -match '^[-: ]*$') { continue }
    $out += [pscustomobject]@{ Job = $cells[0]; Model = $m; Text = $l }
  }
  return $out
}

function Test-RowNamesAgent {
  # $true when the row's job cell names the agent as a word (`coder`, (coder), coder: ...).
  param($Row, [string]$Agent)
  if (-not $Agent) { return $false }
  return ($Row.Job -match ('(?i)(^|[^\w-])' + [regex]::Escape($Agent) + '([^\w-]|$)'))
}

function Test-RowModelMatches {
  # A row's model fits a requested model: the same alias, one contains the other (sonnet / claude-sonnet-5-5), or the
  # row says `current` (the session's own model, whatever alias the lead passes for it).
  param([string]$RowModel, [string]$Model)
  if ($RowModel -eq 'current') { return $true }
  if ($RowModel -eq $Model) { return $true }
  return ($Model.Contains($RowModel) -or $RowModel.Contains($Model))
}

# ---------- active-time upkeep (state files during long runs without prompts) ----------
# Every main-session event the hooks already see (a file edit, an agent start or return, a prompt) is a tick. Time
# between two ticks counts as work when the gap is at most UpkeepIdleGapMinutes (a longer gap is idle time and is not
# counted); the total accumulates across bursts. When the lead writes its chat file (or the board, if it has no chat
# file) the total starts again from 0, so a lead that keeps its files current never sees the reminder. After
# `state_upkeep_minutes` (session.json, default 30; 0 = off) of work the full upkeep reminder is due, and it repeats
# every UpkeepRenagMinutes of further work until the lead writes the file.
$script:UpkeepActiveDefaultMinutes = 30
$script:UpkeepIdleGapMinutes = 5
$script:UpkeepRenagMinutes = 5

function Get-UpkeepActiveMinutes {
  param([string]$Team)
  $j = Read-JsonFile (Join-Path $Team 'session.json')
  if ($null -eq $j -or -not $j.PSObject.Properties['state_upkeep_minutes'] -or $null -eq $j.state_upkeep_minutes) { return $script:UpkeepActiveDefaultMinutes }
  $v = $j.state_upkeep_minutes
  if ($v -is [string] -or $v -is [bool] -or -not ($v -is [ValueType])) { return $script:UpkeepActiveDefaultMinutes }
  $d = [double]$v
  if ([double]::IsNaN($d) -or $d -lt 0 -or $d -gt 100000) { return $script:UpkeepActiveDefaultMinutes }
  return [int]$d
}

function Update-ChatActivity {
  # One tick of this chat's work clock (chats/<chat-id>.json: active_seconds, last_tick, state_mtime, nagged_at).
  # Returns @{ Due = $true/$false; Minutes = worked minutes since the state file was last written }.
  param([string]$Team, [string]$SessionId)
  $r = @{ Due = $false; Minutes = 0 }
  $limit = Get-UpkeepActiveMinutes $Team
  if ($limit -le 0) { return $r }
  $id = Get-ChatId $SessionId
  if (-not $id) { return $r }
  $path = Get-ChatInfoPath $Team $id
  $info = Read-ChatInfo $path
  if ($null -eq $info) { [void](Register-Chat $Team $SessionId); $info = Read-ChatInfo $path; if ($null -eq $info) { return $r } }
  $now = (Get-Date).ToUniversalTime()
  $active = 0.0; if ($info.Contains('active_seconds') -and $null -ne $info.active_seconds) { try { $active = [double]$info.active_seconds } catch { } }
  $nagged = -1.0; if ($info.Contains('nagged_at') -and $null -ne $info.nagged_at) { try { $nagged = [double]$info.nagged_at } catch { } }
  $last = $null; if ($info.Contains('last_tick')) { $last = ConvertFrom-IsoTime $info.last_tick }
  if ($last) {
    $gap = ($now - $last).TotalSeconds
    if ($gap -gt 0 -and $gap -le $script:UpkeepIdleGapMinutes * 60) { $active += $gap }
  }
  # The lead wrote its state file since the last tick: the clock starts again.
  $sf = Get-ChatStatePath $Team $id
  if (-not (Test-Path -LiteralPath $sf -PathType Leaf)) { $sf = Join-Path $Team 'state.md' }
  if (Test-Path -LiteralPath $sf -PathType Leaf) {
    $m = (Get-Item -LiteralPath $sf).LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
    if (-not $info.Contains('state_mtime') -or [string]$info.state_mtime -ne $m) {
      if ($info.Contains('state_mtime') -and $info.state_mtime) { $active = 0.0; $nagged = -1.0 }
      $info.state_mtime = $m
    }
  }
  $mins = $active / 60.0
  if ($mins -ge $limit -and ($nagged -lt 0 -or ($active - $nagged) -ge $script:UpkeepRenagMinutes * 60)) {
    $r.Due = $true; $nagged = $active
  }
  $info.active_seconds = [Math]::Round($active, 0)
  $info.nagged_at = if ($nagged -ge 0) { [Math]::Round($nagged, 0) } else { $null }
  $info.last_tick = $now.ToString('yyyy-MM-ddTHH:mm:ssZ')
  $info.last_seen = $info.last_tick
  Save-ChatInfo $path $info
  $r.Minutes = [int][Math]::Floor($mins)
  return $r
}

function Get-ActiveUpkeepText {
  # The reminder when the work clock is due: the full upkeep text, headed by the time worked.
  param([string]$Project, [string]$Team, [string]$ChatId, [int]$Minutes)
  $full = Get-StateUpkeepText $Project $Team 0 0 $ChatId
  $full = $full -replace '^agent-crew state upkeep \(prompt 0, every 0\)\.', "agent-crew state upkeep: about $Minutes minutes of work since your state file was last written."
  try { $full = $full + (Get-UpkeepExtras $Team) } catch { }
  return $full
}

function Get-UpkeepExtras {
  # The part of the full upkeep reminder about the lead's rules and its own extra checks:
  # (3) review the rules (shared notes for the lead); (4) the lines of .claude/team/upkeep-checks.md, the checklist the
  # lead keeps itself (at most 12 lines, 700 characters; comment lines and blank lines are skipped).
  param([string]$Team)
  $t = ' (3) Rules: review your rules (.claude/team/shared/lead-rules.md and the other shared notes for you): fix rules that contradict each other or the code, are outdated or no longer make sense, merge duplicates, add rules the user gave in recent messages, and move any rule you find in state.md or a chat file there. Check that every rule reaches only who needs it: a rule for one agent belongs in its role file .claude/team/roles/<agent>.md, a shared note''s for: list names only the agents that use it (narrow a for: [all] note that only some need), and nobody is missing a rule they need.'
  $f = Join-Path $Team 'upkeep-checks.md'
  if (Test-Path -LiteralPath $f -PathType Leaf) {
    $items = @(); $used = 0; $inComment = $false
    foreach ($l in [System.IO.File]::ReadAllLines($f)) {
      $x = $l.Trim()
      if ($inComment) { if ($x -match '-->') { $inComment = $false }; continue }
      if ($x -match '^<!--') { if ($x -notmatch '-->') { $inComment = $true }; continue }
      if (-not $x -or $x -match '^#' -or $x -match '^---') { continue }
      $x = $x.TrimStart('-', '*', ' ')
      if ($x.Length -gt 160) { $x = $x.Substring(0, 160) }
      if ($items.Count -ge 12 -or ($used + $x.Length) -gt 700) { break }
      $items += $x; $used += $x.Length + 2
    }
    if ($items.Count -gt 0) { $t += ' (4) Your own checks (.claude/team/upkeep-checks.md): ' + ($items -join '; ') + '.' }
  }
  $t += ' Add a check to upkeep-checks.md yourself whenever something keeps slipping.'
  return $t
}

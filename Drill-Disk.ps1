#requires -Version 5.1
<#
.SYNOPSIS
    Drill into one folder and rank its children by size (read-only).

.DESCRIPTION
    Stage 2b of the C: cleanup procedure. The whole-drive scan tells you WHICH
    top-level folder is fat; this tells you which subfolder inside it is fat.
    Repeat on the biggest child until you reach the actual culprit.

.PARAMETER Path
    Folder to break down.

.PARAMETER Top
    How many children to show.

.PARAMETER Depth
    How many levels to descend in the printed tree (1 = direct children only).

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Drill-Disk.ps1 -Path C:\Users -Top 15
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Drill-Disk.ps1 -Path "$env:LOCALAPPDATA" -Depth 2
#>
[CmdletBinding()]
param(
    [string]$Path = 'C:\Users',
    [int]$Top = 15,
    [int]$Depth = 1
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

function Get-TreeStats {
    param([string]$Root)
    $bytes = [int64]0
    $files = [int64]0
    if ([string]::IsNullOrEmpty($Root)) { return @{ Bytes = 0; Files = 0; Denied = 0 } }
    if (-not [System.IO.Directory]::Exists($Root)) { return @{ Bytes = 0; Files = 0; Denied = 0 } }
    $denied = 0
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $di = $null
        try { $di = New-Object System.IO.DirectoryInfo $dir } catch { $denied++; continue }
        try {
            foreach ($fi in $di.EnumerateFiles()) {
                try { $bytes += $fi.Length; $files++ } catch { $denied++ }
            }
        } catch { $denied++ }
        try {
            foreach ($sub in $di.EnumerateDirectories()) {
                try {
                    if (($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $stack.Push($sub.FullName)
                } catch { continue }
            }
        } catch { $denied++ }
    }
    return @{ Bytes = $bytes; Files = $files; Denied = $denied }
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function Show-Node {
    param([string]$Dir, [int]$Level, [int]$MaxDepth, [int]$TopN, [double]$ParentBytes)
    if ($Level -gt $MaxDepth) { return }
    if (-not [System.IO.Directory]::Exists($Dir)) { return }

    $rows = New-Object System.Collections.ArrayList
    try {
        foreach ($sub in (New-Object System.IO.DirectoryInfo $Dir).EnumerateDirectories()) {
            if (($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $s = Get-TreeStats -Root $sub.FullName
            [void]$rows.Add([pscustomobject]@{ Path = $sub.FullName; Bytes = $s.Bytes; Files = $s.Files; Denied = $s.Denied })
        }
    } catch {}
    # loose files sitting directly in this folder
    $looseBytes = [int64]0
    $looseCount = 0
    try {
        foreach ($f in (New-Object System.IO.DirectoryInfo $Dir).EnumerateFiles()) {
            try { $looseBytes += $f.Length; $looseCount++ } catch {}
        }
    } catch {}
    if ($looseBytes -gt 0) {
        [void]$rows.Add([pscustomobject]@{ Path = (Join-Path $Dir '(<loose files>)'); Bytes = $looseBytes; Files = $looseCount; Denied = 0 })
    }

    $sorted = @($rows | Sort-Object -Property Bytes -Descending | Select-Object -First $TopN)
    $indent = ('  ' * ($Level - 1))
    foreach ($r in $sorted) {
        $pct = if ($ParentBytes -gt 0) { 100 * $r.Bytes / $ParentBytes } else { 0 }
        Write-Host ('{0}{1,-11} {2,5:N1}%  {3}' -f $indent, (Format-Size $r.Bytes), $pct, $r.Path)
        if ($Level -lt $MaxDepth -and $r.Path -notlike '*(<loose files>)*') {
            Show-Node -Dir $r.Path -Level ($Level + 1) -MaxDepth $MaxDepth -TopN $TopN -ParentBytes $r.Bytes
        }
    }
    if ($rows.Count -gt $TopN) {
        Write-Host ('{0}  ... {1} more children not shown' -f $indent, ($rows.Count - $TopN)) -ForegroundColor DarkGray
    }
}

$resolved = (Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
if (-not $resolved) { Write-Host ('Path not found: {0}' -f $Path) -ForegroundColor Red; return }
$total = Get-TreeStats -Root $resolved.FullName

Write-Host ''
Write-Host ('=== DRILL {0}  total {1} / {2:N0} files ===' -f $resolved.FullName, (Format-Size $total.Bytes), $total.Files) -ForegroundColor Cyan
if ($total.Denied -gt 0) { Write-Host ('({0} folders could not be read - run as admin for full coverage)' -f $total.Denied) -ForegroundColor Yellow }
Write-Host ''
Show-Node -Dir $resolved.FullName -Level 1 -MaxDepth $Depth -TopN $Top -ParentBytes $total.Bytes
Write-Host ''
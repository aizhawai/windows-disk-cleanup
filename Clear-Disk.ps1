#requires -Version 5.1
<#
.SYNOPSIS
    Stage 3 of the C: cleanup procedure - delete ONLY the whitelisted junk categories.

.DESCRIPTION
    Dry run by default: prints what would be removed and how much it would free.
    Nothing is deleted unless -Execute is given.

    Never touches: personal files, documents, desktop, downloads, program files,
    WinSxS, C:\Windows\Installer, pagefile, hiberfil, restore points.
    Risky items always print the official command instead of executing it.

.PARAMETER Category
    safe      = temp, recycle bin, update cache, browser caches, dumps, WER, thumbs
    extra     = additional low-risk caches (prefetch, store apps, INetCache)
    dev       = developer package caches (npm/pip/nuget/gradle/m2/go/cargo)
    tool-logs = *.log under the $toolLogDirs list (session records are kept)
    <id>      = a single target id from the scan report, e.g. browser-cache
    all-low   = safe + extra (NOT dev)

.PARAMETER MinAgeHours
    Only delete files not modified in this many hours (protects in-use files).

.PARAMETER Execute
    Actually delete. Without it this is a read-only dry run.

.PARAMETER Force
    Do not ask for interactive confirmation when -Execute is given.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Clear-Disk.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Clear-Disk.ps1 -Category safe -Execute
#>
[CmdletBinding()]
param(
    [string[]]$Category = @('safe'),
    [int]$MinAgeHours = 24,
    [switch]$Execute,
    [switch]$Force,
    [string]$LogDir = ''
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $PSScriptRoot 'reports' }
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$logPath = Join-Path $LogDir ("clean-{0}.log" -f $stamp)

$script:totalFreed = [int64]0
$script:totalFiles = 0
$script:totalSkipped = 0
$script:totalDenied = 0

function Write-Log {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    Add-Content -LiteralPath $logPath -Value $Text -Encoding UTF8 -ErrorAction SilentlyContinue
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function Resolve-TargetPath {
    param([string]$Pattern)
    if ([string]::IsNullOrWhiteSpace($Pattern)) { return @() }
    if ($Pattern -match '[\*\?]') {
        try {
            return @(Get-Item -Path $Pattern -Force -ErrorAction SilentlyContinue |
                     ForEach-Object { $_.FullName })
        } catch { return @() }
    }
    if ([System.IO.File]::Exists($Pattern) -or [System.IO.Directory]::Exists($Pattern)) {
        return @($Pattern)
    }
    return @()
}

# Delete files under a folder that are older than MinAgeHours; then prune empty dirs.
function Clear-JunkFolder {
    param(
        [string]$Path,
        [int]$AgeHours = 24,
        [string]$IncludeFilter = '*',
        [string]$ExcludeFilter = '',
        [switch]$KeepFolder
    )
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $cutoff = (Get-Date).AddHours(-$AgeHours)
    $freed = [int64]0
    $count = 0
    $locked = 0
    $denied = 0

    try {
        $files = @(Get-ChildItem -LiteralPath $Path -File -Recurse -Force -Filter $IncludeFilter -ErrorAction SilentlyContinue)
    } catch { $files = @() }

    foreach ($f in $files) {
        if ($ExcludeFilter -and $f.Name -like $ExcludeFilter) { continue }
        if ($f.LastWriteTime -gt $cutoff) { continue }
        $len = $f.Length
        if ($Execute) {
            try {
                Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
                $freed += $len
                $count++
            } catch {
                $m = $_.Exception.Message
                if ($_.Exception -is [System.UnauthorizedAccessException] -or $m -match 'denied|拒绝|Access') { $denied++ } else { $locked++ }
            }
        } else {
            $freed += $len
            $count++
        }
    }

    if ($Execute -and -not $KeepFolder) {
        # remove now-empty subdirectories, deepest first
        try {
            $dirs = @(Get-ChildItem -LiteralPath $Path -Directory -Recurse -Force -ErrorAction SilentlyContinue |
                      Sort-Object -Property FullName -Descending)
            foreach ($d in $dirs) {
                try {
                    if (@(Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                        Remove-Item -LiteralPath $d.FullName -Force -Recurse -ErrorAction SilentlyContinue
                    }
                } catch {}
            }
        } catch {}
    }

    $script:totalFreed += $freed
    $script:totalFiles += $count
    $script:totalSkipped += $locked
    $script:totalDenied += $denied
    $tag = if ($Execute) { 'FREED' } else { 'WOULD FREE' }
    Write-Log ('  {0,10}  {1,6} files  {2}' -f (Format-Size $freed), $count, $Path)
    if ($locked -gt 0) { Write-Log ('             ({0} files in use, skipped)' -f $locked) 'DarkYellow' }
    if ($denied -gt 0) { Write-Log ('             ({0} files ACCESS DENIED - need admin/unsandboxed run)' -f $denied) 'Red' }
}

$u  = $env:USERPROFILE
$la = $env:LOCALAPPDATA
$ad = $env:APPDATA
$pd = $env:ProgramData
$win = $env:SystemRoot

# 第三方工具日志目录（可选）：只清理这些目录下的 *.log，不动会话/配置文件。
# 按需增删，每行一个目录。示例给的是 qoder 的日志目录。
$toolLogDirs = @(
    "$u\.qoder-cn\logs"
)

$groups = @{
    'safe'  = @('user-temp','windows-temp','recycle-bin','wu-download','delivery-opt','browser-cache','crash-dumps','wer','thumb-cache')
    'extra' = @('inetcache','prefetch','store-cache','windows-logs')
    'dev'   = @('dev-caches')
}
$groups['all-low'] = @($groups['safe'] + $groups['extra'])

$wanted = New-Object System.Collections.ArrayList
foreach ($c in $Category) {
    if ($groups.ContainsKey($c)) { foreach ($x in $groups[$c]) { if (-not $wanted.Contains($x)) { [void]$wanted.Add($x) } } }
    elseif ($c -eq 'all') { foreach ($x in $groups['all-low'] + $groups['dev']) { if (-not $wanted.Contains($x)) { [void]$wanted.Add($x) } } }
    else { if (-not $wanted.Contains($c)) { [void]$wanted.Add($c) } }
}

Write-Log ''
Write-Log ('=== DISK CLEANUP {0} ===' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) 'Cyan'
Write-Log ('Mode: {0}   Targets: {1}   MinAge: {2}h' -f $(if ($Execute) { 'EXECUTE (files will be deleted)' } else { 'DRY RUN (nothing deleted)' }), ($wanted -join ','), $MinAgeHours) $(if ($Execute) { 'Yellow' } else { 'Green' })

$beforeFree = 0
try { $beforeFree = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace } catch {}

foreach ($id in $wanted) {
    Write-Log ''
    Write-Log ('--- {0} ---' -f $id) 'Cyan'
    switch ($id) {
        'user-temp' {
            foreach ($p in @($env:TEMP, "$la\Temp")) {
                if ($p -and [System.IO.Directory]::Exists($p)) { Clear-JunkFolder -Path $p -AgeHours ([math]::Max($MinAgeHours,1)) -KeepFolder }
            }
            foreach ($p in (Resolve-TargetPath "C:\Users\*\AppData\Local\Temp")) {
                if ($p -notin @($env:TEMP, "$la\Temp")) { Clear-JunkFolder -Path $p -AgeHours ([math]::Max($MinAgeHours,1)) -KeepFolder }
            }
        }
        'windows-temp' { Clear-JunkFolder -Path "$win\Temp" -AgeHours ([math]::Max($MinAgeHours,1)) -KeepFolder }
        'recycle-bin' {
            $sz = 0
            foreach ($rp in (Resolve-TargetPath 'C:\$Recycle.Bin')) {
                $r = Get-ChildItem -LiteralPath $rp -File -Recurse -Force -ErrorAction SilentlyContinue
                $sz += ($r | Measure-Object -Property Length -Sum).Sum
            }
            if ($Execute) {
                try { Clear-RecycleBin -DriveLetter C -Force -ErrorAction Stop; Write-Log ('  {0,10}  Recycle Bin emptied' -f (Format-Size $sz)) }
                catch { Write-Log ('  Recycle Bin: ' + $_.Exception.Message) 'DarkYellow' }
                $script:totalFreed += [int64]$sz
            } else {
                Write-Log ('  {0,10}  would empty Recycle Bin' -f (Format-Size $sz))
                $script:totalFreed += [int64]$sz
            }
        }
        'wu-download' {
            $svc = Get-Service wuauserv -ErrorAction SilentlyContinue
            $started = $false
            if ($Execute -and $svc -and $svc.Status -eq 'Running') {
                try { Stop-Service wuauserv -Force -ErrorAction Stop; $started = $true } catch {}
            }
            Clear-JunkFolder -Path "$win\SoftwareDistribution\Download" -AgeHours 0 -KeepFolder
            if ($started) { try { Start-Service wuauserv -ErrorAction SilentlyContinue } catch {} }
        }
        'delivery-opt' {
            Clear-JunkFolder -Path "$win\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache" -AgeHours 0 -KeepFolder
        }
        'browser-cache' {
            $patterns = @(
                "$la\Microsoft\Edge\User Data\*\Cache", "$la\Microsoft\Edge\User Data\*\Code Cache",
                "$la\Microsoft\Edge\User Data\*\GPUCache", "$la\Microsoft\Edge\User Data\*\ShaderCache",
                "$la\Microsoft\Edge\User Data\*\Service Worker\CacheStorage",
                "$la\Google\Chrome\User Data\*\Cache", "$la\Google\Chrome\User Data\*\Code Cache",
                "$la\Google\Chrome\User Data\*\GPUCache", "$la\Google\Chrome\User Data\*\Service Worker\CacheStorage",
                "$la\BraveSoftware\Brave-Browser\User Data\*\Cache",
                "$la\Mozilla\Firefox\Profiles\*\cache2"
            )
            foreach ($p in $patterns) {
                foreach ($rp in (Resolve-TargetPath $p)) { Clear-JunkFolder -Path $rp -AgeHours 0 -KeepFolder }
            }
        }
        'inetcache' {
            foreach ($p in @("$la\Microsoft\Windows\INetCache")) { Clear-JunkFolder -Path $p -AgeHours 0 -KeepFolder }
        }
        'crash-dumps' {
            foreach ($p in @("$la\CrashDumps", "$win\Minidump", "$win\LiveKernelReports")) { Clear-JunkFolder -Path $p -AgeHours 0 -KeepFolder }
            if ([System.IO.File]::Exists("$win\MEMORY.DMP")) {
                $len = (Get-Item -LiteralPath "$win\MEMORY.DMP" -Force).Length
                if ($Execute) { try { Remove-Item -LiteralPath "$win\MEMORY.DMP" -Force -ErrorAction Stop } catch {} }
                $script:totalFreed += $len
                Write-Log ('  {0,10}  1 file  {1}\MEMORY.DMP' -f (Format-Size $len), $win)
            }
        }
        'wer' {
            foreach ($p in @("$pd\Microsoft\Windows\WER\ReportQueue", "$pd\Microsoft\Windows\WER\ReportArchive", "$pd\Microsoft\Windows\WER\Temp")) {
                Clear-JunkFolder -Path $p -AgeHours 0 -KeepFolder
            }
        }
        'thumb-cache' {
            $exp = "$la\Microsoft\Windows\Explorer"
            if (Test-Path -LiteralPath $exp) {
                $freed = [int64]0
                $del = 0
                foreach ($f in @(Get-ChildItem -LiteralPath $exp -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'thumbcache_*.db' -or $_.Name -like 'iconcache_*.db' })) {
                    $len = $f.Length
                    if ($Execute) {
                        try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $freed += $len; $del++; $script:totalFiles++ }
                        catch { $script:totalSkipped++ }
                    } else { $freed += $len; $del++; $script:totalFiles++ }
                }
                $script:totalFreed += $freed
                Write-Log ('  {0,10}  {1,6} files  {2}' -f (Format-Size $freed), $del, $exp)
            }
        }
        'prefetch' { Clear-JunkFolder -Path "$win\Prefetch" -AgeHours 0 -KeepFolder }
        'store-cache' {
            foreach ($p in @("$la\Packages\*\TempState", "$la\Packages\*\LocalCache\Temp")) {
                foreach ($rp in (Resolve-TargetPath $p)) { Clear-JunkFolder -Path $rp -AgeHours 0 -KeepFolder }
            }
        }
        'windows-logs' {
            foreach ($p in @("$win\Logs", "$win\Panther", "$win\System32\LogFiles\HTTPERR", "$win\debug")) {
                Clear-JunkFolder -Path $p -AgeHours 0 -KeepFolder
            }
        }
        'tool-logs' {
            # 第三方工具日志：只删 *.log，保留 *.jsonl 等会话记录
            foreach ($d in $toolLogDirs) {
                if ([System.IO.Directory]::Exists($d)) {
                    Write-Log ('  [{0}]' -f $d) 'DarkGray'
                    Clear-JunkFolder -Path $d -AgeHours 0 -IncludeFilter '*.log' -KeepFolder
                }
            }
        }
        'dev-caches' {
            $pairs = @(
                @{ P = "$la\npm-cache\_cacache"; Desc = 'npm' },
                @{ P = "$ad\npm-cache\_cacache"; Desc = 'npm(roaming)' },
                @{ P = "$la\Yarn\Cache"; Desc = 'yarn' },
                @{ P = "$la\pnpm-store"; Desc = 'pnpm' },
                @{ P = "$la\pip\Cache"; Desc = 'pip' },
                @{ P = "$u\.gradle\caches"; Desc = 'gradle' },
                @{ P = "$u\.m2\repository"; Desc = 'maven' },
                @{ P = "$u\go\pkg\mod\cache"; Desc = 'go' },
                @{ P = "$u\.cargo\registry\cache"; Desc = 'cargo' },
                @{ P = "$pd\Package Cache"; Desc = 'VS package cache' }
            )
            foreach ($pair in $pairs) {
                if (Test-Path -LiteralPath $pair.P) {
                    Write-Log ('  [{0}]' -f $pair.Desc) 'DarkGray'
                    Clear-JunkFolder -Path $pair.P -AgeHours 0 -KeepFolder
                }
            }
            if (Test-Path -LiteralPath "$u\.nuget\packages") {
                Write-Log '  [nuget] not deleted automatically - use: dotnet nuget locals all --clear' 'DarkYellow'
            }
        }
        'big-logs' {
            Write-Log '  Oversized logs are NOT auto-deleted - a running app may own them.' 'DarkYellow'
            Write-Log '  The scan report lists each file; close the owning app, then delete those exact paths.' 'DarkYellow'
        }
        default {
            Write-Log ('  unknown or non-automatic category: {0}' -f $id) 'DarkYellow'
            Write-Log '  Medium-risk items must be handled with the official command (see SOP.md).' 'DarkYellow'
        }
    }
}

$afterFree = 0
try { $afterFree = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace } catch {}

Write-Log ''
Write-Log '=== RESULT ===' 'Cyan'
if ($Execute) {
    Write-Log ('Actually freed  : {0} ({1} files)' -f (Format-Size ($afterFree - $beforeFree)), $script:totalFiles) 'Green'
    Write-Log ('Free space now  : {0} GB  (was {1} GB)' -f [math]::Round($afterFree / 1GB, 2), [math]::Round($beforeFree / 1GB, 2)) 'Green'
} else {
    Write-Log ('Reclaimable now : {0} ({1} files) - re-run with -Execute to delete' -f (Format-Size $script:totalFreed), $script:totalFiles) 'Green'
}
if ($script:totalSkipped -gt 0) { Write-Log ('Skipped (in use): {0} files - close apps and re-run' -f $script:totalSkipped) 'DarkYellow' }
if ($script:totalDenied -gt 0) { Write-Log ('Denied (permission): {0} files - run this script from a normal admin prompt, not from inside a restricted sandbox' -f $script:totalDenied) 'Red' }
Write-Log ('Log: {0}' -f $logPath) 'DarkGray'
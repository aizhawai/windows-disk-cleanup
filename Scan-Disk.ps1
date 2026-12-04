#requires -Version 5.1
<#
.SYNOPSIS
    Read-only disk space auditor for Windows. NEVER deletes anything.

.DESCRIPTION
    Stage 2 of the standard C: cleanup procedure.
      * measures every top-level folder of the target drive
      * measures every known cleanable location separately, with a risk grade
      * lists the largest individual files
      * estimates how much can be reclaimed per risk tier
    Writes machine-readable JSON/CSV plus a Markdown report.
    Pure PowerShell - no Add-Type, so it also runs on locked-down machines.

.PARAMETER Drive
    Drive letter to audit, e.g. C:

.PARAMETER OldFileHours
    Age threshold (hours) used to decide whether a temp/cache file is 'cold'.

.PARAMETER LargeFileMB
    Only files >= this size are collected into the large-file list.

.PARAMETER TopLargeFiles
    How many large files to keep in the report.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Scan-Disk.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Scan-Disk.ps1 -Drive D: -LargeFileMB 200
#>
[CmdletBinding()]
param(
    [string]$Drive = 'C:',
    [int]$OldFileHours = 24,
    [int]$LargeFileMB = 200,
    [int]$TopLargeFiles = 40,
    [string]$OutDir = '',
    [int]$TimeBudgetMinutes = 25
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$scriptStart = Get-Date

# ----------------------------------------------------------------------------
# walker: one pass per root, returns totals + optional large-file collection
# ----------------------------------------------------------------------------
function Get-TreeStats {
    param(
        [string]$Root,
        [int]$AgeHours = 24,
        [int64]$LargeThreshold = 0,
        [switch]$CollectLarge
    )
    $r = [pscustomobject]@{
        Bytes = [int64]0; Files = [int64]0
        OldBytes = [int64]0; OldFiles = [int64]0
        Denied = 0; Large = (New-Object System.Collections.ArrayList)
    }
    if ([string]::IsNullOrEmpty($Root)) { return $r }
    if (-not [System.IO.Directory]::Exists($Root)) { return $r }

    $cutoff = (Get-Date).AddHours(-$AgeHours)
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Root)

    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $di = $null
        try { $di = New-Object System.IO.DirectoryInfo $dir } catch { $r.Denied++; continue }

        try {
            foreach ($fi in $di.EnumerateFiles()) {
                try {
                    $len = $fi.Length
                    $r.Bytes += $len
                    $r.Files++
                    if ($fi.LastWriteTime -lt $cutoff) { $r.OldBytes += $len; $r.OldFiles++ }
                    if ($CollectLarge -and $len -ge $LargeThreshold) {
                        [void]$r.Large.Add([pscustomobject]@{
                            Path = $fi.FullName; Bytes = $len
                            Modified = $fi.LastWriteTime.ToString('yyyy-MM-dd')
                        })
                    }
                } catch { $r.Denied++ }
            }
        } catch { $r.Denied++ }

        try {
            foreach ($sub in $di.EnumerateDirectories()) {
                try {
                    if (($sub.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $stack.Push($sub.FullName)
                } catch { continue }
            }
        } catch { $r.Denied++ }
    }
    return $r
}

function Format-Size {
    param([double]$Bytes)
    if ($null -eq $Bytes) { return 'n/a' }
    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

$script:rootCache = $null
function Get-RootFileLen {
    param([string]$Path)
    try { return [int64](New-Object System.IO.FileInfo $Path).Length } catch {}
    # fallback: Test-Path/Get-Item fail on hidden+system root files, enumerate the parent instead
    if ($null -eq $script:rootCache) {
        $script:rootCache = @{}
        try { foreach ($f in (Get-ChildItem -LiteralPath 'C:\' -File -Force -ErrorAction SilentlyContinue)) { $script:rootCache[$f.Name] = $f.Length } } catch {}
    }
    $leaf = Split-Path -Path $Path -Leaf
    if ($script:rootCache.ContainsKey($leaf)) { return [int64]$script:rootCache[$leaf] }
    return [int64]0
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

$driveLetter = $Drive.TrimEnd('\').TrimEnd(':')
$rootPath = $driveLetter + ':\'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path $PSScriptRoot 'reports' }
if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

$deadline = (Get-Date).AddMinutes($TimeBudgetMinutes)
function Test-Budget { return ((Get-Date) -lt $deadline) }

Write-Host ''
Write-Host ('=== DISK AUDIT {0}  ({1}) ===' -f $rootPath, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -ForegroundColor Cyan
Write-Host 'Read-only. Nothing is deleted by this script.' -ForegroundColor DarkGray

# ----------------------------------------------------------------------------
# 0. volume info
# ----------------------------------------------------------------------------
$vol = $null
try { $vol = Get-CimInstance Win32_LogicalDisk -Filter ("DeviceID='{0}:'" -f $driveLetter) -ErrorAction Stop } catch {}
$volInfo = [pscustomobject]@{
    Drive      = ($driveLetter + ':')
    TotalGB    = if ($vol) { [math]::Round($vol.Size / 1GB, 2) } else { 0 }
    FreeGB     = if ($vol) { [math]::Round($vol.FreeSpace / 1GB, 2) } else { 0 }
    UsedGB     = if ($vol) { [math]::Round(($vol.Size - $vol.FreeSpace) / 1GB, 2) } else { 0 }
    FreePct    = if ($vol -and $vol.Size -gt 0) { [math]::Round(100 * $vol.FreeSpace / $vol.Size, 1) } else { 0 }
    FileSystem = if ($vol) { $vol.FileSystem } else { '' }
}
if ($volInfo.FreePct -lt 10) {
    Write-Host ('WARNING: only {0} GB free ({1}%) - below the 10% health line.' -f $volInfo.FreeGB, $volInfo.FreePct) -ForegroundColor Yellow
}

# ----------------------------------------------------------------------------
# 1. top-level folder sizes
# ----------------------------------------------------------------------------
Write-Host ''
Write-Host '[1/5] Measuring top-level folders ...' -ForegroundColor Cyan

$largeThreshold = [int64]$LargeFileMB * 1MB
$topRows = New-Object System.Collections.ArrayList
$allLarge = New-Object System.Collections.ArrayList

$topDirs = @()
try {
    $topDirs = @(Get-ChildItem -LiteralPath $rootPath -Directory -Force -ErrorAction SilentlyContinue |
                 Where-Object { -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) })
} catch {}

foreach ($d in $topDirs) {
    if (-not (Test-Budget)) { Write-Host '  time budget reached - stopping top-level scan' -ForegroundColor Yellow; break }
    Write-Host ('      {0}' -f $d.FullName) -ForegroundColor DarkGray
    $res = Get-TreeStats -Root $d.FullName -AgeHours $OldFileHours -LargeThreshold $largeThreshold -CollectLarge
    [void]$topRows.Add([pscustomobject]@{
        Path       = $d.FullName
        Bytes      = $res.Bytes
        GB         = [math]::Round($res.Bytes / 1GB, 2)
        Files      = $res.Files
        ColdBytes  = $res.OldBytes
        DeniedDirs = $res.Denied
    })
    if ($res.Large.Count -gt 0) { foreach ($lf in $res.Large) { [void]$allLarge.Add($lf) } }
}

# root-level loose files (pagefile / hiberfil / swapfile / dumps)
foreach ($f in @(Get-ChildItem -LiteralPath $rootPath -File -Force -ErrorAction SilentlyContinue)) {
    if ($f.Length -ge $largeThreshold) {
        [void]$allLarge.Add([pscustomobject]@{ Path = $f.FullName; Bytes = $f.Length; Modified = $f.LastWriteTime.ToString('yyyy-MM-dd') })
    }
}

$topRows = @($topRows | Sort-Object -Property Bytes -Descending)

# ----------------------------------------------------------------------------
# 2. known cleanable locations, with risk grading
# ----------------------------------------------------------------------------
Write-Host '[2/5] Measuring known cleanable locations ...' -ForegroundColor Cyan

$u   = $env:USERPROFILE
$la  = $env:LOCALAPPDATA
$ad  = $env:APPDATA
$pd  = $env:ProgramData
$win = $env:SystemRoot

$specs = @(
    @{ Id='user-temp'; Name='User temp files'; Risk='Low'; MinAge=24
       Paths=@($env:TEMP, "$la\Temp", "C:\Users\*\AppData\Local\Temp")
       Note='%TEMP%. Purge files older than 1 day.' }
    @{ Id='windows-temp'; Name='Windows system temp'; Risk='Low'; MinAge=24
       Paths=@("$win\Temp")
       Note='C:\Windows\Temp. Purge files older than 1 day.' }
    @{ Id='recycle-bin'; Name='Recycle Bin'; Risk='Low'; MinAge=0
       Paths=@("$rootPath" + '$Recycle.Bin')
       Note='Emptied via Clear-RecycleBin. Check contents first.' }
    @{ Id='wu-download'; Name='Windows Update download cache'; Risk='Low'; MinAge=0
       Paths=@("$win\SoftwareDistribution\Download")
       Note='Payloads of already-installed updates. Stop wuauserv first.' }
    @{ Id='delivery-opt'; Name='Delivery Optimization cache'; Risk='Low'; MinAge=0
       Paths=@("$win\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache")
       Note='Peer update cache. Regenerated automatically.' }
    @{ Id='browser-cache'; Name='Browser HTTP/GPU/Code caches'; Risk='Low'; MinAge=0
       Paths=@(
         "$la\Microsoft\Edge\User Data\*\Cache","$la\Microsoft\Edge\User Data\*\Code Cache","$la\Microsoft\Edge\User Data\*\GPUCache","$la\Microsoft\Edge\User Data\*\ShaderCache","$la\Microsoft\Edge\User Data\*\Service Worker\CacheStorage",
         "$la\Google\Chrome\User Data\*\Cache","$la\Google\Chrome\User Data\*\Code Cache","$la\Google\Chrome\User Data\*\GPUCache","$la\Google\Chrome\User Data\*\Service Worker\CacheStorage",
         "$la\BraveSoftware\Brave-Browser\User Data\*\Cache",
         "$la\Mozilla\Firefox\Profiles\*\cache2"
       )
       Note='Close browsers first or locked files stay. No cookies/passwords touched.' }
    @{ Id='inetcache'; Name='WinINet / legacy IE cache'; Risk='Low'; MinAge=0
       Paths=@("$la\Microsoft\Windows\INetCache")
       Note='Legacy cache. Harmless.' }
    @{ Id='crash-dumps'; Name='Crash dumps & minidumps'; Risk='Low'; MinAge=0
       Paths=@("$la\CrashDumps","$win\Minidump","$win\MEMORY.DMP","$win\LiveKernelReports")
       Note='Diagnostics only. Keep only while debugging a bugcheck.' }
    @{ Id='wer'; Name='Windows Error Reporting queue'; Risk='Low'; MinAge=0
       Paths=@("$pd\Microsoft\Windows\WER\ReportQueue","$pd\Microsoft\Windows\WER\ReportArchive","$pd\Microsoft\Windows\WER\Temp")
       Note='Crash upload queue.' }
    @{ Id='thumb-cache'; Name='Explorer thumbnail / icon cache'; Risk='Low'; MinAge=0
       Paths=@("$la\Microsoft\Windows\Explorer")
       Note='Only thumbcache_*/iconcache_* files. Explorer rebuilds them.' }
    @{ Id='prefetch'; Name='Prefetch data'; Risk='Low'; MinAge=0
       Paths=@("$win\Prefetch")
       Note='Tiny. Rebuilds itself; skipping is fine too.' }
    @{ Id='store-cache'; Name='Store app temp / local cache'; Risk='Low'; MinAge=0
       Paths=@("$la\Packages\*\TempState","$la\Packages\*\LocalCache\Temp")
       Note='Per-app temp state for UWP apps.' }
    @{ Id='dev-caches'; Name='Developer tool caches'; Risk='Low'; MinAge=0
       Paths=@(
         "$la\npm-cache","$ad\npm-cache","$la\Yarn\Cache","$la\pnpm-store","$la\pip\Cache",
         "$u\.gradle\caches","$u\.m2\repository","$u\go\pkg\mod\cache",
         "$u\.cargo\registry\cache","$la\Microsoft\VisualStudio\Packages","$pd\Package Cache"
       )
       Note='Re-downloadable. Cost: slower next build/install.' }

    @{ Id='windows-old'; Name='Previous Windows installation (Windows.old)'; Risk='Medium'; MinAge=0
       Paths=@("$rootPath" + 'Windows.old', "$rootPath" + '$Windows.~BT', "$rootPath" + '$Windows.~WS', "$rootPath" + '$WinREAgent', "$rootPath" + '$SysReset')
       Note='In-place upgrade leftovers. Remove via Settings > Storage > Temporary files.' }
    @{ Id='winsxs'; Name='Component store (WinSxS)'; Risk='Medium'; MinAge=0
       Paths=@("$win\WinSxS")
       Note='NEVER delete by hand. DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase' }
    @{ Id='windows-logs'; Name='Windows logs / setup logs'; Risk='Medium'; MinAge=0
       Paths=@("$win\Logs","$win\Panther","$win\System32\LogFiles\WMI","$win\System32\LogFiles\HTTPERR")
       Note='Diagnostic logs. Safe but loses troubleshooting history.' }
    @{ Id='restore-points'; Name='System Restore shadow copies'; Risk='Medium'; MinAge=0
       Paths=@()
       Note='Managed only via vssadmin list shadowstorage / delete shadows /for=C: /oldest' }
    @{ Id='hiberfil'; Name='Hibernation file (hiberfil.sys)'; Risk='Medium'; MinAge=0
       Paths=@("$rootPath" + 'hiberfil.sys')
       Note='About 40-100% of RAM. Disable with powercfg /h off (loses fast startup).' }
    @{ Id='pagefile'; Name='Paging file (pagefile.sys + swapfile.sys)'; Risk='Medium'; MinAge=0
       Paths=@("$rootPath" + 'pagefile.sys', "$rootPath" + 'swapfile.sys')
       Note='Move to another SSD or cap the size in System Properties > Advanced > Performance.' }
    @{ Id='vhd-disks'; Name='WSL / Docker / VM virtual disks'; Risk='Medium'; MinAge=0
       Paths=@("$la\Packages\*\LocalState\ext4.vhdx","$la\Docker\wsl\*\data\ext4.vhdx","$la\Docker\wsl\disk\docker_data.vhdx")
       Note='vhdx only grows. Shrink: Optimize-VHD -Mode Full, or wsl --manage <distro> --set-sparse true' }

    @{ Id='downloads'; Name='User Downloads folder'; Risk='Info'; MinAge=0
       Paths=@("$u\Downloads")
       Note='Personal data. Review manually - never auto-clean.' }
    @{ Id='installer-cache'; Name='Windows Installer patch cache'; Risk='Info'; MinAge=0
       Paths=@("$win\Installer")
       Note='Needed for repair/uninstall. Do NOT delete by hand.' }
    @{ Id='user-profile-total'; Name='Entire user profile (context)'; Risk='Info'; MinAge=0
       Paths=@("$u")
       Note='Context only - how much of the drive is personal data.' }
)

$targetRows = New-Object System.Collections.ArrayList
foreach ($s in $specs) {
    if (-not (Test-Budget)) { Write-Host '  time budget reached - stopping target scan' -ForegroundColor Yellow; break }
    $bytes = [int64]0
    $files = [int64]0
    $cold = [int64]0
    $resolved = New-Object System.Collections.ArrayList

    foreach ($p in $s.Paths) {
        foreach ($rp in (Resolve-TargetPath -Pattern $p)) {
            if ($resolved -contains $rp) { continue }
            [void]$resolved.Add($rp)
            if (-not [System.IO.Directory]::Exists($rp)) {
                try {
                    $len = Get-RootFileLen -Path $rp
                    $bytes += $len
                    $files++
                    if ($len -gt 0) { $cold += $len }
                } catch {}
            } else {
                $r2 = Get-TreeStats -Root $rp -AgeHours ([math]::Max($s.MinAge, 1))
                $bytes += $r2.Bytes
                $files += $r2.Files
                $cold  += $r2.OldBytes
            }
        }
    }

    [void]$targetRows.Add([pscustomobject]@{
        Id        = $s.Id
        Name      = $s.Name
        Risk      = $s.Risk
        Bytes     = $bytes
        GB        = [math]::Round($bytes / 1GB, 2)
        SizeText  = (Format-Size $bytes)
        Files     = $files
        ColdBytes = $cold
        Locations = $resolved.Count
        Note      = $s.Note
    })
}

# shadow storage (restore points) - admin only, cheap
try {
    $vss = & vssadmin list shadowstorage 2>$null | Out-String
    if ($vss) {
        $mm = [regex]::Match($vss, 'Used\s+Shadow\s+Storage\s+Space\s*:\s*([\d\.,]+)\s*(\w+)')
        $row = $targetRows | Where-Object { $_.Id -eq 'restore-points' }
        if ($row -and $mm.Success) {
            $row.Note = $row.Note + (' | used now: {0} {1}' -f $mm.Groups[1].Value, $mm.Groups[2].Value)
        }
    }
} catch {}

# ----------------------------------------------------------------------------
# 3. large files
# ----------------------------------------------------------------------------
Write-Host '[3/5] Picking largest files ...' -ForegroundColor Cyan
$largeFiles = @()
if ($allLarge.Count -gt 0) {
    $largeFiles = @($allLarge | Sort-Object -Property Bytes -Descending | Select-Object -First $TopLargeFiles)
}

# oversized log / dump / temp files are a very common hidden hog - surface them as a group
$logExts = @('.log','.dmp','.etl','.tmp')
$bigLogItems = @($allLarge | Where-Object { $logExts -contains ([System.IO.Path]::GetExtension($_.Path)).ToLower() })
if ($bigLogItems.Count -gt 0) {
    $blBytes = [int64]0
    foreach ($b in $bigLogItems) { $blBytes += $b.Bytes }
    [void]$targetRows.Add([pscustomobject]@{
        Id        = 'big-logs'
        Name      = 'Oversized log / dump / temp files'
        Risk      = 'Info'
        Bytes     = $blBytes
        GB        = [math]::Round($blBytes / 1GB, 2)
        SizeText  = (Format-Size $blBytes)
        Files     = $bigLogItems.Count
        ColdBytes = 0
        Locations = $bigLogItems.Count
        Note      = 'Individual files listed below. Logs of crashed/looping apps grow without limit - delete deliberately, then cap the app log size.'
    })
}

# ----------------------------------------------------------------------------
# 4. reclaim estimate
# ----------------------------------------------------------------------------
Write-Host '[4/5] Estimating reclaimable space ...' -ForegroundColor Cyan
$lowIds = @('user-temp','windows-temp','recycle-bin','wu-download','delivery-opt','browser-cache','inetcache','crash-dumps','wer','thumb-cache','prefetch','store-cache','dev-caches')
$sumLow = [int64]0
foreach ($r in $targetRows) { if ($lowIds -contains $r.Id) { $sumLow += $r.Bytes } }

$pick = { param($id) $v = ($targetRows | Where-Object { $_.Id -eq $id } | Select-Object -First 1); if ($v) { [int64]$v.Bytes } else { [int64]0 } }
$hiberBytes  = & $pick 'hiberfil'
$oldBytes    = & $pick 'windows-old'
$winsxsBytes = & $pick 'winsxs'
$pageBytes   = & $pick 'pagefile'
$vhdBytes    = & $pick 'vhd-disks'
$logBytes    = & $pick 'windows-logs'

$projection = [pscustomobject]@{
    LowRiskBytes        = [int64]$sumLow
    MediumRiskBytes     = [int64]($hiberBytes + $oldBytes + $vhdBytes + $logBytes)
    WinsxsBytes         = [int64]$winsxsBytes
    PagefileBytes       = [int64]$pageBytes
    TotalRealisticBytes = [int64]($sumLow + $hiberBytes + $oldBytes + $vhdBytes + $logBytes)
}

# ----------------------------------------------------------------------------
# 5. report
# ----------------------------------------------------------------------------
Write-Host '[5/5] Writing reports ...' -ForegroundColor Cyan

$elapsed = [math]::Round(((Get-Date) - $scriptStart).TotalSeconds, 1)
$data = [pscustomobject]@{
    Generated  = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    Computer   = $env:COMPUTERNAME
    User       = $env:USERNAME
    Volume     = $volInfo
    TopFolders = @($topRows)
    Targets    = @($targetRows | Sort-Object -Property Bytes -Descending)
    LargeFiles = @($largeFiles)
    Projection = $projection
    ElapsedSec = $elapsed
}

$jsonPath = Join-Path $OutDir ("scan-{0}-{1}.json" -f $driveLetter, $stamp)
$csvPath  = Join-Path $OutDir ("scan-{0}-{1}.csv"  -f $driveLetter, $stamp)
$mdPath   = Join-Path $OutDir ("scan-{0}-{1}.md"   -f $driveLetter, $stamp)

$data | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
$topRows | Select-Object Path, GB, Bytes, Files, ColdBytes, DeniedDirs |
    Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8

$md = New-Object System.Text.StringBuilder
function Add-Line { param([string]$s) [void]$md.AppendLine($s) }

Add-Line ('# Disk audit report - {0}' -f $volInfo.Drive)
Add-Line ''
Add-Line ('Generated: {0} | Host: {1} | User: {2} | Scan time: {3}s' -f $data.Generated, $data.Computer, $data.User, $elapsed)
Add-Line ''
Add-Line '## Volume'
Add-Line ''
Add-Line '| Drive | Total | Used | Free | Free % |'
Add-Line '|---|---|---|---|---|'
Add-Line ('| {0} | {1} GB | {2} GB | {3} GB | {4}% |' -f $volInfo.Drive, $volInfo.TotalGB, $volInfo.UsedGB, $volInfo.FreeGB, $volInfo.FreePct)
Add-Line ''
Add-Line '## Top-level folders'
Add-Line ''
Add-Line '| Folder | Size | Files | Cold (>24h untouched) |'
Add-Line '|---|---|---|---|'
foreach ($r in $topRows) {
    Add-Line ('| {0} | {1} | {2:N0} | {3} |' -f $r.Path, (Format-Size $r.Bytes), $r.Files, (Format-Size $r.ColdBytes))
}
Add-Line ''
Add-Line '## Cleanable targets'
Add-Line ''
Add-Line '| Risk | Target | Size | Files | What to do |'
Add-Line '|---|---|---|---|---|'
foreach ($r in ($targetRows | Sort-Object -Property Bytes -Descending)) {
    Add-Line ('| {0} | {1} | {2} | {3:N0} | {4} |' -f $r.Risk, $r.Name, $r.SizeText, $r.Files, ($r.Note -replace '\|','/'))
}
Add-Line ''
Add-Line '## Largest files'
Add-Line ''
Add-Line '| Size | Modified | Path |'
Add-Line '|---|---|---|'
foreach ($f in $largeFiles) { Add-Line ('| {0} | {1} | {2} |' -f (Format-Size $f.Bytes), $f.Modified, $f.Path) }
Add-Line ''
Add-Line '## Reclaim projection'
Add-Line ''
Add-Line ('- Low risk (safe automatic cleanup): **{0}**' -f (Format-Size $projection.LowRiskBytes))
Add-Line ('- Medium risk (decision needed): **{0}** (hibernation + Windows.old + virtual disks + logs)' -f (Format-Size $projection.MediumRiskBytes))
Add-Line ('- Component store cleanup (DISM): up to **{0}**' -f (Format-Size $projection.WinsxsBytes))
Add-Line ('- Realistic total without touching personal files: **{0}**' -f (Format-Size $projection.TotalRealisticBytes))

Set-Content -LiteralPath $mdPath -Value $md.ToString() -Encoding UTF8

# ----------------------------------------------------------------------------
# console summary
# ----------------------------------------------------------------------------
Write-Host ''
Write-Host '--- Top-level folders -----------------------------------------' -ForegroundColor Cyan
$topRows | Select-Object @{n='Folder';e={$_.Path}}, @{n='Size';e={Format-Size $_.Bytes}}, @{n='Files';e={$_.Files}}, @{n='Cold';e={Format-Size $_.ColdBytes}} |
    Format-Table -AutoSize | Out-String -Width 200 | Write-Host

Write-Host '--- Cleanable targets (sorted by size) ------------------------' -ForegroundColor Cyan
$targetRows | Sort-Object -Property Bytes -Descending |
    Select-Object Risk, @{n='Size';e={$_.SizeText}}, @{n='Files';e={$_.Files}}, @{n='Target';e={$_.Name}}, @{n='Id';e={$_.Id}} |
    Format-Table -AutoSize | Out-String -Width 200 | Write-Host

if ($largeFiles.Count -gt 0) {
    Write-Host ('--- Largest files (top {0}) -----------------------------------' -f $largeFiles.Count) -ForegroundColor Cyan
    $largeFiles | Select-Object @{n='Size';e={Format-Size $_.Bytes}}, Modified, Path |
        Format-Table -AutoSize | Out-String -Width 220 | Write-Host
}

Write-Host '--- Reclaim projection ----------------------------------------' -ForegroundColor Cyan
Write-Host ('  Low risk, safe to clean now .......... {0}' -f (Format-Size $projection.LowRiskBytes)) -ForegroundColor Green
Write-Host ('  Medium risk, needs a decision ........ {0}' -f (Format-Size $projection.MediumRiskBytes)) -ForegroundColor Yellow
Write-Host ('  Component store (DISM) up to ......... {0}' -f (Format-Size $projection.WinsxsBytes)) -ForegroundColor Yellow
Write-Host ('  Realistic total (no personal files) .. {0}' -f (Format-Size $projection.TotalRealisticBytes)) -ForegroundColor Cyan
Write-Host ''
Write-Host ('Report: {0}' -f $mdPath) -ForegroundColor DarkGray
Write-Host ('JSON  : {0}' -f $jsonPath) -ForegroundColor DarkGray
Write-Host ('CSV   : {0}' -f $csvPath) -ForegroundColor DarkGray
Write-Host ('Done in {0}s.' -f $elapsed) -ForegroundColor DarkGray
Write-Host ''
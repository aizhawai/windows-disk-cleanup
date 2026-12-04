#requires -Version 5.1
<#
.SYNOPSIS
    Interactive cleaner: L1 junk can be ticked and deleted, L2 risk items are listed with their official commands.

.DESCRIPTION
    L1 (low risk, re-generable): tick what you want, confirm, clean.
    L2 (medium risk): never auto-executed. Ticking them only feeds the
        "L2 official commands" panel, so a human decides each one.

.PARAMETER Dry
    No window: measure every category and print the table to the console.

.EXAMPLE
    powershell -STA -NoProfile -ExecutionPolicy Bypass -File .\Clean-GUI.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Clean-GUI.ps1 -Dry
#>
[CmdletBinding()]
param(
    [switch]$Dry,
    [string]$LogDir = ''
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

if ([string]::IsNullOrWhiteSpace($LogDir)) { $LogDir = Join-Path $PSScriptRoot 'reports' }
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$script:logPath = Join-Path $LogDir ('gui-clean-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$script:busy = $false
$script:rootCache = $null

$u   = $env:USERPROFILE
$la  = $env:LOCALAPPDATA
$ad  = $env:APPDATA
$pd  = $env:ProgramData
$win = $env:SystemRoot

# 第三方工具日志目录（可选）：只清理这些目录下的 *.log，不动会话/配置文件。
# 按需增删，每行一个目录。示例给的是 qoder 的日志目录。
$toolLogDirs = @(
    "$u\.qoder-cn\logs"
)

# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return ('{0:N2} TB' -f ($Bytes / 1TB)) }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function Write-Log {
    param([string]$Text)
    try { Add-Content -LiteralPath $script:logPath -Value $Text -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
}

function Test-Dir  { param([string]$P) return [System.IO.Directory]::Exists($P) }
function Test-File { param([string]$P) return [System.IO.File]::Exists($P) }

function Resolve-Patterns {
    param([string[]]$Patterns)
    $seen = New-Object System.Collections.ArrayList
    foreach ($p in $Patterns) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        $hits = @()
        if ($p -match '[\*\?]') {
            try { $hits = @(Get-Item -Path $p -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) } catch {}
        } elseif ((Test-Dir $p) -or (Test-File $p)) {
            $hits = @($p)
        }
        foreach ($h in $hits) { if (-not ($seen -contains $h)) { [void]$seen.Add($h) } }
    }
    return $seen
}

# NOTE: Test-Path returns False for hidden+system root files (hiberfil/pagefile),
# and Get-Item fails on them in restricted contexts - enumerate the parent instead.
function Get-RootFileSize {
    param([string[]]$FullPaths)
    if ($null -eq $script:rootCache) {
        $script:rootCache = @{}
        try {
            foreach ($f in (Get-ChildItem -LiteralPath 'C:\' -File -Force -ErrorAction SilentlyContinue)) {
                $script:rootCache[$f.Name] = $f.Length
            }
        } catch {}
    }
    $sum = [int64]0
    $n = 0
    foreach ($p in $FullPaths) {
        $leaf = Split-Path -Path $p -Leaf
        if ($script:rootCache.ContainsKey($leaf)) { $sum += [int64]$script:rootCache[$leaf]; $n++ }
    }
    return @{ Bytes = $sum; Files = $n }
}

# sum a tree without keeping every FileInfo (used for WinSxS)
function Measure-Tree {
    param([string]$Path, [string]$Label = '')
    $bytes = [int64]0
    $count = 0
    $i = 0
    if (-not (Test-Dir $Path)) { return @{ Bytes = 0; Files = 0 } }
    try {
        $stack = New-Object System.Collections.Generic.Stack[string]
        $stack.Push($Path)
        while ($stack.Count -gt 0) {
            $dir = $stack.Pop()
            $di = $null
            try { $di = New-Object System.IO.DirectoryInfo $dir } catch { continue }
            try {
                foreach ($f in $di.EnumerateFiles()) {
                    try { $bytes += $f.Length; $count++ } catch {}
                    $i++
                    if (($i % 2000) -eq 0) {
                        if ($script:uiStatus) { $script:uiStatus.Text = ('正在统计 {0}: {1:N2} GB / {2:N0} 个文件' -f $Label, ($bytes / 1GB), $count) }
                        [System.Windows.Forms.Application]::DoEvents()
                    }
                }
            } catch {}
            try {
                foreach ($s in $di.EnumerateDirectories()) {
                    try {
                        if (($s.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { $stack.Push($s.FullName) }
                    } catch {}
                }
            } catch {}
        }
    } catch {}
    return @{ Bytes = $bytes; Files = $count }
}

function Get-TargetFiles {
    param($Def)
    $out = New-Object System.Collections.ArrayList
    $minAge = [int]$Def.MinAge
    $cutoff = (Get-Date).AddHours(-[math]::Max($minAge, 0))

    foreach ($root in (Resolve-Patterns -Patterns $Def.Paths)) {
        if (Test-Dir $root) {
            $files = @()
            try { $files = @(Get-ChildItem -LiteralPath $root -File -Recurse -Force -ErrorAction SilentlyContinue) } catch {}
            foreach ($f in $files) {
                if ($Def.NameFilter) {
                    $hit = $false
                    foreach ($pat in $Def.NameFilter) { if ($f.Name -like $pat) { $hit = $true; break } }
                    if (-not $hit) { continue }
                }
                if ($minAge -gt 0 -and $f.LastWriteTime -gt $cutoff) { continue }
                [void]$out.Add($f)
            }
        } elseif (Test-File $root) {
            try { [void]$out.Add((Get-Item -LiteralPath $root -Force -ErrorAction Stop)) } catch {}
        }
    }
    return $out
}

function Get-RecycleStats {
    $bytes = [int64]0
    $count = 0
    foreach ($rp in (Resolve-Patterns -Patterns @('C:\$Recycle.Bin'))) {
        $files = @()
        try { $files = @(Get-ChildItem -LiteralPath $rp -File -Recurse -Force -ErrorAction SilentlyContinue) } catch {}
        foreach ($f in $files) { try { $bytes += $f.Length; $count++ } catch {} }
    }
    return @{ Bytes = $bytes; Files = $count }
}

function Measure-Item {
    param($Def)
    switch ($Def.Id) {
        'recycle-bin'    { $r = Get-RecycleStats; return @{ Bytes = [int64]$r.Bytes; Files = [int]$r.Files } }
        'hiberfil'       { return (Get-RootFileSize -FullPaths @('C:\hiberfil.sys')) }
        'pagefile'       { return (Get-RootFileSize -FullPaths @('C:\pagefile.sys', 'C:\swapfile.sys')) }
        'winsxs'         { return (Measure-Tree -Path "$win\WinSxS" -Label '组件存储') }
        'restore-points' {
            try {
                $ss = Get-CimInstance Win32_ShadowStorage -ErrorAction Stop
                $sum = [int64]0
                foreach ($s in $ss) { $sum += [int64]$s.UsedSpace }
                return @{ Bytes = $sum; Files = 0 }
            } catch { return @{ Bytes = 0; Files = 0 } }
        }
        default {
            $files = Get-TargetFiles -Def $Def
            $bytes = [int64]0
            foreach ($f in $files) { try { $bytes += $f.Length } catch {} }
            return @{ Bytes = $bytes; Files = $files.Count }
        }
    }
}

function Clear-Item {
    param($Def)
    $res = @{ Freed = [int64]0; Deleted = 0; Skipped = 0; Denied = 0 }

    if ($Def.Id -eq 'recycle-bin') {
        $before = (Get-RecycleStats).Bytes
        try {
            Clear-RecycleBin -DriveLetter C -Force -ErrorAction Stop
            $res.Freed = [int64]$before
            Write-Log ('[recycle-bin] cleared about {0}' -f (Format-Size $before))
        } catch {
            $res.Denied++
            Write-Log ('[recycle-bin] FAILED: {0}' -f $_.Exception.Message)
        }
        return $res
    }

    $files = Get-TargetFiles -Def $Def
    Write-Log ('[{0}] candidate files: {1}' -f $Def.Id, $files.Count)
    $n = 0
    foreach ($f in $files) {
        $len = 0
        try { $len = $f.Length } catch {}
        try {
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
            $res.Freed += $len
            $res.Deleted++
        } catch {
            $m = $_.Exception.Message
            if ($_.Exception -is [System.UnauthorizedAccessException] -or $m -match 'denied|拒绝|Access') { $res.Denied++ }
            else { $res.Skipped++ }
        }
        $n++
        if (($n % 300) -eq 0 -and $script:uiStatus) {
            $script:uiStatus.Text = ('{0}: {1} / {2} 个文件' -f $Def.Name, $n, $files.Count)
            [System.Windows.Forms.Application]::DoEvents()
        }
    }

    foreach ($root in (Resolve-Patterns -Patterns $Def.Paths)) {
        if (-not (Test-Dir $root)) { continue }
        $dirs = @()
        try { $dirs = @(Get-ChildItem -LiteralPath $root -Directory -Recurse -Force -ErrorAction SilentlyContinue | Sort-Object { $_.FullName.Length } -Descending) } catch {}
        foreach ($d in $dirs) {
            try { if (@(Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue).Count -eq 0) { Remove-Item -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue } } catch {}
        }
    }

    Write-Log ('[{0}] freed {1}, deleted {2}, skipped {3}, denied {4}' -f $Def.Id, (Format-Size $res.Freed), $res.Deleted, $res.Skipped, $res.Denied)
    return $res
}

# ---------------------------------------------------------------------------
# categories
#   L1 = auto-cleanable, re-generable, no decision needed
#   L2 = medium risk, needs a human decision -> only prints official commands
# ---------------------------------------------------------------------------
$script:defs = @(
    # ----------------------------- L1 --------------------------------------
    [pscustomobject]@{ Id='user-temp'; Level='L1'; Name='用户临时文件 %TEMP%'; Detail='仅清理 24 小时前的文件'; MinAge=24; Default=$true
        Paths=@($env:TEMP, "$la\Temp", 'C:\Users\*\AppData\Local\Temp') }
    [pscustomobject]@{ Id='windows-temp'; Level='L1'; Name='Windows 系统临时文件'; Detail='C:\Windows\Temp，仅 24 小时前'; MinAge=24; Default=$true
        Paths=@("$win\Temp") }
    [pscustomobject]@{ Id='recycle-bin'; Level='L1'; Name='回收站'; Detail='清空后无法恢复，请先确认'; MinAge=0; Default=$true
        Paths=@('C:\$Recycle.Bin') }
    [pscustomobject]@{ Id='wu-download'; Level='L1'; Name='Windows 更新下载缓存'; Detail='已安装补丁的安装包'; MinAge=0; Default=$true
        Paths=@("$win\SoftwareDistribution\Download") }
    [pscustomobject]@{ Id='delivery-opt'; Level='L1'; Name='传递优化缓存'; Detail='更新的 P2P 分片，自动重建'; MinAge=0; Default=$true
        Paths=@("$win\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache") }
    [pscustomobject]@{ Id='browser-cache'; Level='L1'; Name='浏览器缓存（Edge / Chrome / Firefox）'; Detail='不含 Cookie、密码、书签；建议先关浏览器'; MinAge=0; Default=$true
        Paths=@(
            "$la\Microsoft\Edge\User Data\*\Cache", "$la\Microsoft\Edge\User Data\*\Code Cache",
            "$la\Microsoft\Edge\User Data\*\GPUCache", "$la\Microsoft\Edge\User Data\*\ShaderCache",
            "$la\Microsoft\Edge\User Data\*\Service Worker\CacheStorage",
            "$la\Google\Chrome\User Data\*\Cache", "$la\Google\Chrome\User Data\*\Code Cache",
            "$la\Google\Chrome\User Data\*\GPUCache", "$la\Google\Chrome\User Data\*\Service Worker\CacheStorage",
            "$la\BraveSoftware\Brave-Browser\User Data\*\Cache",
            "$la\Mozilla\Firefox\Profiles\*\cache2") }
    [pscustomobject]@{ Id='crash-dumps'; Level='L1'; Name='崩溃转储 / Minidump'; Detail='蓝屏诊断文件，非排障可删'; MinAge=0; Default=$true
        Paths=@("$la\CrashDumps", "$win\Minidump", "$win\MEMORY.DMP", "$win\LiveKernelReports") }
    [pscustomobject]@{ Id='wer'; Level='L1'; Name='Windows 错误报告队列'; Detail='崩溃上报缓存'; MinAge=0; Default=$true
        Paths=@("$pd\Microsoft\Windows\WER\ReportQueue", "$pd\Microsoft\Windows\WER\ReportArchive", "$pd\Microsoft\Windows\WER\Temp") }
    [pscustomobject]@{ Id='thumb-cache'; Level='L1'; Name='缩略图与图标缓存'; Detail='只删 thumbcache/iconcache 库文件'; MinAge=0; Default=$true
        Paths=@("$la\Microsoft\Windows\Explorer"); NameFilter=@('thumbcache_*.db','iconcache_*.db') }
    [pscustomobject]@{ Id='inetcache'; Level='L1'; Name='IE / WinINet 旧缓存'; Detail='老旧组件缓存'; MinAge=0; Default=$true
        Paths=@("$la\Microsoft\Windows\INetCache") }
    [pscustomobject]@{ Id='prefetch'; Level='L1'; Name='Prefetch 预读取'; Detail='体积很小，会自我重建'; MinAge=0; Default=$true
        Paths=@("$win\Prefetch") }
    [pscustomobject]@{ Id='store-cache'; Level='L1'; Name='商店应用临时状态'; Detail='UWP 应用的 TempState'; MinAge=0; Default=$true
        Paths=@("$la\Packages\*\TempState", "$la\Packages\*\LocalCache\Temp") }
    [pscustomobject]@{ Id='tool-logs'; Level='L1'; Name='第三方工具日志（*.log）'; Detail='只删 *.log，保留 .jsonl 等会话记录；目录见脚本顶部'; MinAge=0; Default=$true
        Paths=$toolLogDirs; NameFilter=@('*.log') }
    [pscustomobject]@{ Id='dev-caches'; Level='L1'; Name='开发工具缓存（npm/pip/gradle/maven/go/cargo）'; Detail='可重新下载，下次构建/装包会变慢'; MinAge=0; Default=$false
        Paths=@("$la\npm-cache", "$ad\npm-cache", "$la\Yarn\Cache", "$la\pnpm-store", "$la\pip\Cache",
                "$u\.gradle\caches", "$u\.m2\repository", "$u\go\pkg\mod\cache",
                "$u\.cargo\registry\cache", "$la\Microsoft\VisualStudio\Packages", "$pd\Package Cache") }

    # ----------------------------- L2 --------------------------------------
    [pscustomobject]@{ Id='windows-old'; Level='L2'; Name='Windows.old / 升级残留'; Detail='旧系统备份，约 10~30GB'; MinAge=0; Default=$false
        Risk='删除后无法回滚到旧版本系统'
        Command='cleanmgr /sageset:1   （勾选"以前的 Windows 安装"，保存）`r`n      cleanmgr /sagerun:1'
        Paths=@('C:\Windows.old', 'C:\$Windows.~BT', 'C:\$Windows.~WS', 'C:\$WinREAgent') }
    [pscustomobject]@{ Id='winsxs'; Level='L2'; Name='组件存储 WinSxS'; Detail='系统组件仓库，只能走 DISM'; MinAge=0; Default=$false
        Risk='/ResetBase 后，已安装的 Windows 更新将无法卸载（不可逆）'
        Command='DISM /Online /Cleanup-Image /AnalyzeComponentStore`r`n      DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase'
        Paths=@("$win\WinSxS") }
    [pscustomobject]@{ Id='hiberfil'; Level='L2'; Name='休眠文件 hiberfil.sys'; Detail='约等于内存的 40%~100%'; MinAge=0; Default=$false
        Risk='关闭后失去休眠和快速启动（开机略慢）'
        Command='powercfg /h off          （彻底关闭）`r`n      powercfg /h /size 40     （保留休眠，缩到内存的 40%）'
        Paths=@('C:\hiberfil.sys') }
    [pscustomobject]@{ Id='pagefile'; Level='L2'; Name='页面文件 pagefile.sys'; Detail='物理内存的 1~2 倍'; MinAge=0; Default=$false
        Risk='改动需重启；设得太小会导致内存不足时卡顿甚至崩溃'
        Command='SystemPropertiesAdvanced   → 性能 设置 → 高级 → 虚拟内存 更改`r`n      或先关闭自动管理：wmic computersystem set AutomaticManagedPagefile=False'
        Paths=@('C:\pagefile.sys', 'C:\swapfile.sys') }
    [pscustomobject]@{ Id='restore-points'; Level='L2'; Name='系统还原点 / 卷影副本'; Detail='受保护卷上的历史快照'; MinAge=0; Default=$false
        Risk='删除后无法用系统还原回退到旧状态'
        Command='vssadmin list shadowstorage`r`n      vssadmin delete shadows /for=C: /oldest       （删最旧的）`r`n      vssadmin resize shadowstorage /for=C: /on=C: /maxsize=5%'
        Paths=@() }
    [pscustomobject]@{ Id='windows-logs'; Level='L2'; Name='Windows 日志 / 安装日志'; Detail='Logs、Panther、WMI 跟踪'; MinAge=0; Default=$false
        Risk='失去排障线索，出问题后不好定位'
        Command='手动清理 C:\Windows\Logs、C:\Windows\Panther、C:\Windows\System32\LogFiles`r`n      事件日志另清：wevtutil el 配合 wevtutil cl <日志名>'
        Paths=@("$win\Logs", "$win\Panther", "$win\System32\LogFiles\WMI", "$win\System32\LogFiles\HTTPERR") }
    [pscustomobject]@{ Id='vhd-disks'; Level='L2'; Name='WSL / Docker 虚拟磁盘'; Detail='vhdx 只增不减，需主动压缩'; MinAge=0; Default=$false
        Risk='压缩前需停止 WSL/Docker；prune 会删除容器与镜像'
        Command='wsl --manage <发行版名> --set-sparse true`r`n      Optimize-VHD -Path <vhdx路径> -Mode Full`r`n      docker system prune -a --volumes'
        Paths=@("$la\Packages\*\LocalState\ext4.vhdx", "$la\Docker\wsl\*\data\ext4.vhdx", "$la\Docker\wsl\disk\docker_data.vhdx") }
)

# ---------------------------------------------------------------------------
# console mode
# ---------------------------------------------------------------------------
if ($Dry) {
    Write-Host ''
    Write-Host '=== L1 categories (auto-cleanable) ===' -ForegroundColor Green
    $totalL1 = [int64]0
    foreach ($d in ($script:defs | Where-Object { $_.Level -eq 'L1' })) {
        $st = Measure-Item -Def $d
        $totalL1 += $st.Bytes
        Write-Host ('{0,10}  {1,8:N0} files  {2}{3}' -f (Format-Size $st.Bytes), $st.Files, $d.Name, $(if ($d.Default) { '' } else { '   [默认不勾选]' }))
    }
    Write-Host ''
    Write-Host '=== L2 categories (never auto-executed) ===' -ForegroundColor Yellow
    $totalL2 = [int64]0
    foreach ($d in ($script:defs | Where-Object { $_.Level -eq 'L2' })) {
        $st = Measure-Item -Def $d
        $totalL2 += $st.Bytes
        Write-Host ('{0,10}  {1}  {2}' -f (Format-Size $st.Bytes), $d.Name, $(if ($st.Bytes -eq 0) { '(未启用/不可用)' } else { '' }))
    }
    Write-Host ''
    Write-Host ('L1 total: {0}   |   L2 total: {1}' -f (Format-Size $totalL1), (Format-Size $totalL2)) -ForegroundColor Cyan
    Write-Host ('Log: {0}' -f $script:logPath) -ForegroundColor DarkGray
    return
}

# ---------------------------------------------------------------------------
# GUI
# ---------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:map = @()
$script:stats = @{}
$script:uiStatus = $null

$form = New-Object System.Windows.Forms.Form
$form.Text = 'C 盘垃圾清理 · L1 勾选 / L2 决策'
$form.ClientSize = New-Object System.Drawing.Size(900, 580)
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$form.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 252)

$title = New-Object System.Windows.Forms.Label
$title.Text = '[L1] 可勾选清理    [L2] 仅列出风险与官方命令，不会自动执行'
$title.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 11, [System.Drawing.FontStyle]::Bold)
$title.Location = New-Object System.Drawing.Point(14, 10)
$title.Size = New-Object System.Drawing.Size(860, 24)
$form.Controls.Add($title)

$hint = New-Object System.Windows.Forms.Label
$hint.Text = '个人文件（桌面 / 文档 / 下载 / 图片）不在列表中，本程序不会触碰。删除前会再次确认。'
$hint.ForeColor = [System.Drawing.Color]::FromArgb(110, 110, 120)
$hint.Location = New-Object System.Drawing.Point(14, 34)
$hint.Size = New-Object System.Drawing.Size(860, 20)
$form.Controls.Add($hint)

$list = New-Object System.Windows.Forms.CheckedListBox
$list.Location = New-Object System.Drawing.Point(14, 58)
$list.Size = New-Object System.Drawing.Size(872, 398)
$list.CheckOnClick = $true
$list.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
$list.IntegralHeight = $false
$list.HorizontalScrollbar = $true
$form.Controls.Add($list)

$status = New-Object System.Windows.Forms.Label
$status.Text = '正在统计各项体积，请稍候……'
$status.Location = New-Object System.Drawing.Point(14, 462)
$status.Size = New-Object System.Drawing.Size(700, 20)
$status.ForeColor = [System.Drawing.Color]::FromArgb(60, 60, 70)
$script:uiStatus = $status
$form.Controls.Add($status)

$prog = New-Object System.Windows.Forms.ProgressBar
$prog.Location = New-Object System.Drawing.Point(14, 486)
$prog.Size = New-Object System.Drawing.Size(872, 12)
$prog.Style = [System.Windows.Forms.ProgressBarStyle]::Continuous
$form.Controls.Add($prog)

function New-Button {
    param([string]$Text, [int]$X, [int]$Y, [int]$W = 90)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, 36)
    $b.FlatStyle = [System.Windows.Forms.FlatStyle]::System
    return $b
}

$btnRescan = New-Button '重新统计' 14 510 88
$btnAll    = New-Button '全选'     110 510 70
$btnNone   = New-Button '全不选'   188 510 70
$btnRec    = New-Button '仅推荐'   266 510 74
$btnL2     = New-Button 'L2 处置命令' 348 510 104
$btnFolder = New-Button '日志目录' 460 510 80
$btnClose  = New-Button '关闭'     548 510 60

$btnGo = New-Button '开始清理（仅 L1）' 620 510 266
$btnGo.BackColor = [System.Drawing.Color]::FromArgb(220, 60, 60)
$btnGo.ForeColor = [System.Drawing.Color]::White
$btnGo.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)

$btnL2.BackColor = [System.Drawing.Color]::FromArgb(255, 244, 214)

foreach ($b in @($btnRescan, $btnAll, $btnNone, $btnRec, $btnL2, $btnFolder, $btnClose, $btnGo)) { $form.Controls.Add($b) }

$script:buttons = @($btnRescan, $btnAll, $btnNone, $btnRec, $btnL2, $btnGo, $btnClose, $btnFolder)

function Set-Busy {
    param([bool]$Busy)
    $script:busy = $Busy
    foreach ($b in $script:buttons) { $b.Enabled = -not $Busy }
    $prog.Value = 0
    if ($Busy) { $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor } else { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
    [System.Windows.Forms.Application]::DoEvents()
}

function Refresh-List {
    $keep = @{}
    for ($i = 0; $i -lt $list.Items.Count; $i++) {
        if ($list.GetItemChecked($i) -and $i -lt $script:map.Count) { $keep[$script:map[$i].Id] = $true }
    }
    $hadState = $keep.Count -gt 0

    $list.Items.Clear()
    $script:map = @()
    $script:stats = @{}
    $idx = 0
    foreach ($d in $script:defs) {
        $status.Text = ('正在统计：{0} …' -f $d.Name)
        [System.Windows.Forms.Application]::DoEvents()

        $st = Measure-Item -Def $d
        $script:stats[$d.Id] = $st

        if ($d.Level -eq 'L2' -and $st.Bytes -eq 0) { $sizeText = '     —    ' }
        else { $sizeText = Format-Size $st.Bytes }

        $line = ('[{0}] {1,10}   {2,7} 个文件   {3}    —  {4}' -f $d.Level, $sizeText, $st.Files, $d.Name, $d.Detail)
        [void]$list.Items.Add($line)
        $script:map += $d

        $checked = if ($hadState) { [bool]$keep[$d.Id] } else { [bool]$d.Default }
        $list.SetItemChecked($idx, $checked)
        $idx++
        $prog.Value = [int](100 * $idx / $script:defs.Count)
        [System.Windows.Forms.Application]::DoEvents()
    }
    $prog.Value = 0
    $status.Text = '统计完成：L1 已按推荐勾选；L2 默认不勾，勾上后点「L2 处置命令」查看做法。'
}

function Show-L2Dialog {
    param($Items)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('L2 属于中风险项目，本程序不会自动删除。请按下面的官方命令，逐项自行决定。')
    [void]$sb.AppendLine('')
    $n = 0
    foreach ($d in $Items) {
        $n++
        $st = $script:stats[$d.Id]
        $sizeText = if ($st.Bytes -gt 0) { Format-Size $st.Bytes } else { '未启用 / 无法测量' }
        [void]$sb.AppendLine(('【{0}】{1}' -f $n, $d.Name))
        [void]$sb.AppendLine(('    当前体积：{0}   （{1}）' -f $sizeText, $d.Detail))
        [void]$sb.AppendLine(('    风险    ：{0}' -f $d.Risk))
        [void]$sb.AppendLine('    命令    ：')
        # Command strings keep a literal backtick-r backtick-n placeholder (single-quoted);
        # turn it into real line breaks for display.
        $cmdText = ($d.Command -replace '`r`n', [Environment]::NewLine)
        [void]$sb.AppendLine(('      {0}' -f $cmdText))
        [void]$sb.AppendLine('')
    }
    if ($n -eq 0) {
        [void][System.Windows.Forms.MessageBox]::Show('没有勾选任何 L2 项目。先在上面勾选想看的那几项。', '提示', 'OK', 'Information')
        return
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = ('L2 中风险项目 · 官方处置命令（{0} 项）' -f $n)
    $dlg.ClientSize = New-Object System.Drawing.Size(960, 620)
    $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $dlg.MinimizeBox = $false

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Multiline = $true
    $tb.ReadOnly = $true
    $tb.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
    $tb.WordWrap = $false
    $tb.Font = New-Object System.Drawing.Font('Consolas', 10)
    $tb.Location = New-Object System.Drawing.Point(12, 12)
    $tb.Size = New-Object System.Drawing.Size(936, 548)
    $tb.Text = $sb.ToString()
    $tb.BackColor = [System.Drawing.Color]::White
    $dlg.Controls.Add($tb)

    $bCopy = New-Object System.Windows.Forms.Button
    $bCopy.Text = '复制全部'
    $bCopy.Location = New-Object System.Drawing.Point(762, 572)
    $bCopy.Size = New-Object System.Drawing.Size(90, 34)
    $bCopy.Add_Click({ $tb.SelectAll(); $tb.Copy(); $tb.Select(0, 0) })
    $dlg.Controls.Add($bCopy)

    $bOk = New-Object System.Windows.Forms.Button
    $bOk.Text = '关闭'
    $bOk.Location = New-Object System.Drawing.Point(858, 572)
    $bOk.Size = New-Object System.Drawing.Size(90, 34)
    $bOk.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($bOk)

    [void]$dlg.ShowDialog($form)
}

$btnAll.Add_Click({ for ($i = 0; $i -lt $list.Items.Count; $i++) { $list.SetItemChecked($i, $true) } })
$btnNone.Add_Click({ for ($i = 0; $i -lt $list.Items.Count; $i++) { $list.SetItemChecked($i, $false) } })
$btnRec.Add_Click({
    for ($i = 0; $i -lt $script:map.Count; $i++) { $list.SetItemChecked($i, [bool]$script:map[$i].Default) }
})
$btnFolder.Add_Click({ try { Start-Process explorer.exe $LogDir } catch {} })
$btnClose.Add_Click({ $form.Close() })
$btnRescan.Add_Click({
    if ($script:busy) { return }
    Set-Busy $true
    Refresh-List
    Set-Busy $false
})

$btnL2.Add_Click({
    if ($script:busy) { return }
    $picked = @()
    for ($i = 0; $i -lt $list.Items.Count; $i++) {
        if ($list.GetItemChecked($i) -and $script:map[$i].Level -eq 'L2') { $picked += $script:map[$i] }
    }
    if ($picked.Count -eq 0) {
        # nothing ticked -> show every L2 item
        $picked = @($script:defs | Where-Object { $_.Level -eq 'L2' })
    }
    Show-L2Dialog -Items $picked
})

$btnGo.Add_Click({
    if ($script:busy) { return }
    $selected = @()
    $l2Picked = 0
    for ($i = 0; $i -lt $list.Items.Count; $i++) {
        if ($list.GetItemChecked($i)) {
            if ($script:map[$i].Level -eq 'L1') { $selected += $script:map[$i] } else { $l2Picked++ }
        }
    }
    if ($selected.Count -eq 0) {
        if ($l2Picked -gt 0) {
            [void][System.Windows.Forms.MessageBox]::Show('你勾选的只有 L2 项目。L2 不会自动执行，请点「L2 处置命令」按官方步骤处理。', '提示', 'OK', 'Information')
        } else {
            [void][System.Windows.Forms.MessageBox]::Show('请至少勾选一项 L1 项目。', '提示', 'OK', 'Information')
        }
        return
    }
    $total = [int64]0
    foreach ($d in $selected) { $total += $script:stats[$d.Id].Bytes }
    $lines = ($selected | ForEach-Object { '  · ' + $_.Name }) -join "`r`n"
    $msg = "即将删除以下 $($selected.Count) 项 L1 垃圾，合计约 $(Format-Size $total)：`r`n`r`n$lines`r`n`r`n个人文件不会被触碰。确定执行吗？"
    if ($l2Picked -gt 0) { $msg += "`r`n（另有 $l2Picked 个 L2 项目被勾选，本次不会执行）" }
    $ans = [System.Windows.Forms.MessageBox]::Show($msg, '确认清理', 'YesNo', 'Warning', 'Button2')
    if ($ans -ne 'Yes') { return }

    Set-Busy $true
    $freeBefore = 0
    try { $freeBefore = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace } catch {}

    Write-Log ''
    Write-Log ('=== GUI CLEANUP {0} ===' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    Write-Log ('selected L1: {0}' -f (($selected | ForEach-Object { $_.Id }) -join ','))

    $sumFreed = [int64]0
    $sumDel = 0
    $sumSkip = 0
    $sumDenied = 0
    $i = 0
    foreach ($d in $selected) {
        $i++
        $status.Text = ('[{0}/{1}] 正在清理：{2}' -f $i, $selected.Count, $d.Name)
        $prog.Value = [int](100 * ($i - 1) / $selected.Count)
        [System.Windows.Forms.Application]::DoEvents()
        $r = Clear-Item -Def $d
        $sumFreed += $r.Freed
        $sumDel += $r.Deleted
        $sumSkip += $r.Skipped
        $sumDenied += $r.Denied
        Write-Log ('  -> {0}: {1}' -f $d.Name, (Format-Size $r.Freed))
    }
    $prog.Value = 100

    $freeAfter = 0
    try { $freeAfter = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace } catch {}
    $status.Text = ('完成：释放 {0}' -f (Format-Size $sumFreed))

    $report = "清理完成。`r`n`r`n释放空间：$(Format-Size $sumFreed)`r`n删除文件：$sumDel 个"
    if ($sumSkip -gt 0) { $report += "`r`n被占用跳过：$sumSkip 个（关闭相关程序后可再清一次）" }
    if ($sumDenied -gt 0) { $report += "`r`n无权限跳过：$sumDenied 个（系统或其它账户的文件）" }
    $report += "`r`n`r`nC 盘剩余：$([math]::Round($freeAfter / 1GB, 2)) GB（清理前 $([math]::Round($freeBefore / 1GB, 2)) GB）"
    $report += "`r`n`r`n日志：$($script:logPath)"
    Write-Log $report
    [void][System.Windows.Forms.MessageBox]::Show($report, '清理结果', 'OK', 'Information')

    Set-Busy $false
    Refresh-List
})

$form.Add_Shown({
    [void]$form.Activate()
    $form.BringToFront()
    [void]$form.Focus()
    Set-Busy $true
    Refresh-List
    Set-Busy $false
})

[void]$form.Show()
[System.Windows.Forms.Application]::DoEvents()
[System.Windows.Forms.Application]::Run($form)
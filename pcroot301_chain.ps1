# ============================================================================
#  PMX110 PC 端临时 Root 注入 —— KozRoot301 (17.0.2.301 新内核 g5489049a8442/ab16881216)
#  作者：Kgb玉米 / Kozmiztar
#  依据：KozRoot301-v0.1.5d78.apk 静态分析（assets/cve99491/kozchain + dex 调用）
#  说明：301 链路为单文件 kozchain（CVE-99491），本脚本按 App 的调用方式在 PC 上复刻。
#  ✅ 已在 PMX110 / 17.0.2.301（g5489049a8442-ab16881216）真机实测成功（2026-12-08）：
#     默认只做“准备/静态”流程，真正执行需显式加 -RunChain 或 -MaxStage all。
#  免责：仅供个人设备学习/研究；作者不对任何损失负责；风险自负。
# ============================================================================
<#
.SYNOPSIS
    KozRoot301（17.0.2.301 新内核）PC 端临时 root 注入脚本。
.DESCRIPTION
    步骤（按 KozRoot301 App 的调用复刻）：
      1) 校验设备/内核：必须是 g5489049a8442 / ab16881216（301 新内核）
      2) 从 KozRoot301 APK 解出 assets/cve99491/kozchain
      3) 清理并推送 /data/local/tmp/cve99491/kozchain + manager-install.apk
      4) 设备端 pm install 管理器（ColorOS 17 会卡 adb install 新包）
      5) 写 exp.bootid / auto_armed / manager_active 标记
      6) 执行 ./kozchain chain <manager> --allow-shell [--kmi] [--package-name]
      7) 轮询 last_exp.log / root / kernelsu 模块 / 管理器
.PARAMETER MaxStage
    payload：只解包/推送/装管理器（默认，安全）
    chain  ：额外执行 kozchain chain
    all    ：同 chain
.PARAMETER Manager
    ksu|ksunext|sukisu|fina|yuki|baka（默认 ksu 原版 KernelSU）
#>
[CmdletBinding()]
param(
    [string]$Adb = "adb",
    [string]$Serial = "",
    [string]$ApkPath = "",
    [ValidateSet("ksu","ksunext","sukisu","fina","yuki","baka")]
    [string]$Manager = "ksu",
    [ValidateSet("payload","chain","all")]
    [string]$MaxStage = "payload",
    [string]$Kmi = "",
    [string]$PackageName = "",
    [switch]$SkipManagerInstall,
    [int]$ChainTimeoutSec = 600
)

$ErrorActionPreference = "Stop"

# ---------- 路径 ----------
$ScriptDir = $PSScriptRoot
if (-not $ScriptDir) { $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$RepoRoot = Split-Path $ScriptDir -Parent
$WorkDir = Join-Path $ScriptDir "dumps\pcroot301_work"
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null }

if ($Adb -eq "adb") {
    foreach ($cand in @((Join-Path $ScriptDir "platform-tools\adb.exe"), (Join-Path $ScriptDir "tools\platform-tools\adb.exe"))) {
        if (Test-Path $cand) { $Adb = $cand; break }
    }
}
$script:AdbPrefix = @()
if ($Serial -ne "") { $script:AdbPrefix = @("-s", $Serial) }

# ---------- 输出 ----------
function Log($m)  { Write-Host ("[pcroot301] " + $m) -ForegroundColor Cyan }
function Ok($m)   { Write-Host ("[ok] " + $m) -ForegroundColor Green }
function Warn($m) { Write-Host ("[warn] " + $m) -ForegroundColor Yellow }
function Fail($m) { Write-Host ("[fail] " + $m) -ForegroundColor Red; throw $m }

# ---------- adb 封装 ----------
function Quote-Arg([string]$a) {
    if ($null -eq $a) { $a = "" }
    if ($a -match '[\s"]' -or $a -eq "") { return ('"' + ($a -replace '"', '\"') + '"') }
    return $a
}
function Invoke-Adb([string[]]$argsArr) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Adb
    $psi.Arguments = (((@($script:AdbPrefix) + $argsArr) | ForEach-Object { Quote-Arg $_ }) -join " ")
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    $null = $p.Start()
    $out = $p.StandardOutput.ReadToEnd()
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    $txt = $out.Trim(); $errTxt = $err.Trim()
    if ($errTxt -ne "") { $txt = $txt + " | " + $errTxt }
    return @{ ok = ($p.ExitCode -eq 0); out = $out.Trim(); err = $errTxt; text = $txt }
}
function Sh([string]$cmd) {
    $r = Invoke-Adb @("shell", $cmd)
    if ($r.out -ne "") { return $r.out }
    return $r.err
}
function Wait-Device([int]$sec = 60) {
    $deadline = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $deadline) {
        $r = Invoke-Adb @("devices")
        if ($r.out -match "(?m)^[0-9A-Za-z]+\s+device\s*$") {
            if ($Serial -eq "" -and ([regex]::Matches($r.out, "(?m)^[0-9A-Za-z]+\s+device\s*$")).Count -gt 1) {
                Fail "检测到多台设备，请用 -Serial <序列号> 指定目标（序列号可用 adb devices 查看）"
            }
            return $true
        }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Push([string]$local, [string]$remote) {
    if (-not (Test-Path $local)) { Fail ("本地文件不存在: " + $local) }
    $localSize = (Get-Item $local).Length
    $dir = ($remote -replace "/[^/]+$", "")
    for ($try = 1; $try -le 3; $try++) {
        $null = Sh ("mkdir -p " + $dir)
        $r = Invoke-Adb @("push", $local, $remote)
        Start-Sleep -Milliseconds 200
        $remoteSize = (Sh ("stat -c %s " + $remote + " 2>/dev/null")).Trim()
        if ($remoteSize -eq "$localSize") { Log ("推送 OK: " + $remote + " (" + $localSize + "B)"); return }
        Warn ("推送校验失败(" + $try + "/3): " + $remote + " remote=" + $remoteSize + " local=" + $localSize + " :: " + $r.text)
        Start-Sleep -Seconds 1
    }
    Fail ("adb push 反复失败: " + $local + " -> " + $remote)
}

function Sha256([string]$path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $fs = [System.IO.File]::OpenRead($path); $h = $sha.ComputeHash($fs) } finally { if ($fs) { $fs.Dispose() }; $sha.Dispose() }
    return ((($h | ForEach-Object { $_.ToString("x2") }) -join ""))
}
function Wait-BootReady([int]$sec = 300) {
    # 轻量等待：boot_completed=1 + bootanim stopped，仅再等 3s（负载等待放到执行漏洞前）
    $deadline = (Get-Date).AddSeconds($sec)
    while ((Get-Date) -lt $deadline) {
        if (-not (Wait-Device 10)) { continue }
        $bc = (Sh "getprop sys.boot_completed").Trim()
        $anim = (Sh "getprop init.svc.bootanim").Trim()
        if ($bc -eq "1" -and ($anim -eq "stopped" -or $anim -eq "")) { Start-Sleep -Seconds 3; return $true }
        Start-Sleep -Seconds 5
    }
    return $false
}
function Wait-SystemSettle([int]$maxLoadWaitSec = 20) {
    # 执行漏洞前的稳定等待：固定 10s + 等 1 分钟负载 < 12（最多再等 20s）+ 2s
    Start-Sleep -Seconds 10
    $deadline = (Get-Date).AddSeconds($maxLoadWaitSec)
    while ((Get-Date) -lt $deadline) {
        $load = ""
        try { $load = (Sh "cat /proc/loadavg 2>/dev/null").Trim() } catch { }
        $v = 0.0
        if ($load -match "^([0-9.]+)") { $v = [double]$Matches[1] }
        if ($load -ne "" -and $v -lt 12.0) { break }
        Start-Sleep -Seconds 5
    }
    Start-Sleep -Seconds 2
}

# ---------- 管理器映射 ----------
$MGRS = @{
    ksu     = @{ Apk="manager-ksu.apk";          Pkgs=@("me.weishu.kernelsu") }
    ksunext = @{ Apk="manager-ksunext.apk";      Pkgs=@("com.rifsxd.ksunext") }
    sukisu  = @{ Apk="manager-sukisu-nova.apk";  Pkgs=@("com.sukisu.nova","com.sukisu.ultra") }
    fina    = @{ Apk="manager-fina.apk";         Pkgs=@("me.yuki.fina") }
    yuki    = @{ Apk="manager-yuki.apk";         Pkgs=@("me.yuki.fina","me.yuki.yuki") }
    baka    = @{ Apk="manager-baka.apk";         Pkgs=@("com.resukisu.resukisu") }
}
$mgr = $MGRS[$Manager]
$T = "/data/local/tmp"
$D = "/data/local/tmp/cve99491"

# ---------- 1. 设备 / 内核 ----------
Log "检查设备 / adb / 内核 ..."
if (-not (Wait-Device 60)) { Fail "adb 找不到设备（请开启 USB 调试并允许调试授权）" }
Log ("adb: " + $Adb)
$model  = (Sh "getprop ro.product.model").Trim()
$device = (Sh "getprop ro.product.device").Trim()
$kernel = (Sh "uname -r").Trim()
$build  = (Sh "getprop ro.build.display.id").Trim()
Log ("设备: " + $model + " / " + $device + "  固件: " + $build)
Log ("内核: " + $kernel)
if (-not (($model -match "PMX110") -or ($device -match "OP659FL1"))) { Fail ("机型不匹配（当前 " + $model + "/" + $device + "）") }
if ($kernel -notmatch "g5489049a8442|ab16881216") {
    Fail ("当前内核不是 301 新内核（" + $kernel + "）。请用 pcroot_chain.ps1（支持 ab16353812/ab15926176）或先升级到 17.0.2.301。")
}
Ok "内核匹配 301 新内核"
Log "等待系统开机就绪（boot_completed + bootanim stopped，轻量等待）..."
if (-not (Wait-BootReady 300)) { Fail "等待开机就绪超时（请确认手机已停在桌面/无优化）" }
Ok "系统已就绪"

# ---------- 2. 载荷来源（payload 优先；缺失时回退 APK） ----------
$want = @{ "cve99491/kozchain" = $true; ("managers/" + $mgr.Apk) = $true }
$extract = Join-Path $WorkDir "assets"
if (Test-Path $extract) { Remove-Item $extract -Recurse -Force }
New-Item -ItemType Directory -Force -Path $extract | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem

$payloadDir = Join-Path $ScriptDir "payload"
if (Test-Path $payloadDir) {
    $sumFile = Join-Path $payloadDir "SHA256SUMS.txt"
    if (Test-Path $sumFile) {
        foreach ($line in (Get-Content $sumFile -Encoding UTF8)) {
            if ($line -match "^\s*([0-9a-fA-F]{64})\s+\*?(.+?)\s*$") {
                $exp = $Matches[1].ToLower(); $rel = $Matches[2].Trim()
                $fp = Join-Path $payloadDir ($rel -replace "/", "\")
                if (-not (Test-Path $fp)) { Fail ("payload 清单文件缺失: " + $rel + "（请重新解压工具包）") }
                $h = Sha256 $fp
                if ($h -ne $exp) { Fail ("payload 校验失败: " + $rel + "（文件损坏，请重新解压工具包）") }
            }
        }
        Ok "payload 清单校验通过"
    }
    foreach ($a in @($want.Keys)) {
        $cands = @(
            (Join-Path $payloadDir ($a -replace "/", "\")),
            (Join-Path $payloadDir (Split-Path $a -Leaf))
        )
        foreach ($cand in $cands) {
            if (Test-Path $cand) {
                $outPath = Join-Path $extract ($a -replace "/", "\")
                $parent = Split-Path $outPath -Parent
                if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
                Copy-Item $cand $outPath -Force
                $want.Remove($a)
                break
            }
        }
    }
    if ($want.Count -gt 0) { Log ("payload 未包含: " + (@($want.Keys) -join ", ") + "，尝试从 KozRoot301 APK 解包 ...") }
}

# 3b) 回退：从 KozRoot301 APK 解包剩余资产（例如 payload 未带的其它管理器）
if ($want.Count -gt 0) {
    if ($ApkPath -eq "") {
        foreach ($dir in @((Join-Path $ScriptDir "apk"), $ScriptDir, (Join-Path $env:USERPROFILE "Downloads"))) {
            if (-not (Test-Path $dir)) { continue }
            $c = @(Get-ChildItem -Path $dir -Filter "KozRoot301-*.apk" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
            if ($c.Count -gt 0) { $ApkPath = $c[0].FullName; break }
        }
    }
    if (-not $ApkPath -or -not (Test-Path $ApkPath)) {
        Fail ("缺少载荷: " + (@($want.Keys) -join ", ") + "；精简包只带官方 KernelSU 管理器，如需其他管理器请用 -ApkPath 指定 KozRoot301 APK")
    }
    Log ("使用 APK 解包: " + $ApkPath)
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ApkPath)
    try {
        foreach ($entry in $zip.Entries) {
            $key = $entry.FullName
            if ($key.StartsWith("assets/")) { $key = $key.Substring(7) }
            if (-not $want.ContainsKey($key)) { continue }
            $outPath = Join-Path $extract ($key -replace "/", "\")
            $parent = Split-Path $outPath -Parent
            if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $outPath, $true)
            $want.Remove($key)
        }
    } finally { $zip.Dispose() }
}
foreach ($miss in @($want.Keys)) { Fail ("缺少资产: " + $miss) }
$kozchain = Join-Path $extract "cve99491\kozchain"
$mgrApk   = Join-Path $extract ("managers\" + $mgr.Apk)
$kozSize = (Get-Item $kozchain).Length
Log ("kozchain 大小: " + $kozSize + "B（预期 2240304）")
if ($kozSize -ne 2240304) { Warn "kozchain 大小与已知版本不一致（可能 APK 版本不同），继续但请留意" }
Ok ("管理器 APK: " + $mgr.Apk + " (" + (Get-Item $mgrApk).Length + "B)")

# ---------- 4. 清理 + 推送 ----------
Log "清理 /data/local/tmp/cve99491 ..."
$clean = "rm -rf " + $D + " 2>/dev/null; mkdir -p " + $D
$null = Sh $clean
Push $kozchain ($D + "/kozchain")
$null = Sh ("chmod 755 " + $D + "/kozchain")
Push $mgrApk ($D + "/manager-install.apk")
$null = Sh ("chmod 644 " + $D + "/manager-install.apk")
$null = Sh ("rm -f " + $D + "/last_exp.log " + $D + "/exp.bootid " + $D + "/auto_armed 2>/dev/null")
$null = Sh ("cat /proc/sys/kernel/random/boot_id > " + $D + "/exp.bootid 2>/dev/null; true")
$null = Sh ("touch " + $D + "/auto_armed 2>/dev/null; true")
Ok "载荷与标记已就绪"

if ($MaxStage -eq "payload") {
    Warn "MaxStage=payload：只做了载荷准备，未执行 kozchain chain。确认要执行请加 -MaxStage chain"
    return
}

# ---------- 5. 安装管理器 ----------
if (-not $SkipManagerInstall) {
    Log ("安装管理器: " + $mgr.Apk + "（设备端 pm install）")
    $pmOut = ""
    for ($i = 1; $i -le 3; $i++) {
        $null = Sh "input keyevent KEYCODE_WAKEUP; wm dismiss-keyguard 2>/dev/null"
        Start-Sleep -Seconds 1
        $pmOut = Sh ("timeout 240 pm install -r -g " + $D + "/manager-install.apk; echo RC=`$?")
        if ($pmOut -match "Success") { break }
        Warn ("管理器安装失败(第 " + $i + "/3 次): " + ($pmOut -replace "`n", " ; "))
        Warn "请把手机解锁并保持亮屏；若屏幕有『允许安装』/『USB 安装』提示请点允许。5 秒后重试 ..."
        Start-Sleep -Seconds 5
    }
    if ($pmOut -match "Success") { Ok "管理器安装完成" } else { Fail "管理器安装失败：请解锁手机屏幕并保持亮屏后重跑本脚本（ColorOS 锁屏时会拒绝安装新 App）" }
}
$installedPkg = ""
foreach ($p in $mgr.Pkgs) {
    if ((Sh ("pm path " + $p)).Trim() -match "package:") { $installedPkg = $p; break }
}
if ($installedPkg -ne "") { Ok ("管理器已安装: " + $installedPkg) } else { Warn "未检测到管理器包（继续，kozchain 会自行探测）" }
$null = Sh ("printf '%s' '" + ($(if ($installedPkg) { $installedPkg } else { $mgr.Pkgs[0] })) + "' > " + $D + "/manager_active 2>/dev/null; true")

Log "执行 kozchain 前等待系统稳定（固定 10s + 负载 < 12，最多 20s）..."
Wait-SystemSettle 20
Ok "系统已稳定"

# ---------- 6. 执行 kozchain chain ----------
$mgrArg = $Manager
if ($installedPkg -ne "") { $mgrArg = $installedPkg }
$cmd = "./kozchain chain " + $mgrArg + " --allow-shell"
if ($Kmi -ne "") { $cmd += " --kmi " + $Kmi }
if ($PackageName -ne "") { $cmd += " --package-name " + $PackageName }
elseif ($installedPkg -ne "") { $cmd += " --package-name " + $installedPkg }

Log ("执行: " + $cmd)
$launch = "cd " + $D + " && { trap '' HUP INT QUIT TERM PIPE ALRM USR1 USR2 TSTP TTIN TTOU; " +
          "exec setsid sh -c '" + ($cmd -replace "'", "'\''") + " > last_exp.log 2>&1; echo __EXIT:`$? >> last_exp.log'; } </dev/null & echo STARTED"
$out = Sh $launch
Log ("启动输出: " + $out)

$deadline = (Get-Date).AddSeconds($ChainTimeoutSec)
$done = $false; $lastLine = ""
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 10
    $log = Sh ("tail -3 " + $D + "/last_exp.log 2>/dev/null")
    if ($log -match "no devices|device offline") { Warn "设备掉线（可能重启中），等待重连 ..."; $null = Wait-Device 300; continue }
    if ($log -ne "" -and $log -ne $lastLine) { $lastLine = $log; Log ("chain: " + (($log -split "`n") | Select-Object -Last 1)) }
    if ($log -match "__EXIT:") { $done = $true; break }
    if ((Sh "id").Trim() -match "uid=0") { $done = $true; break }
}

# ---------- 7. 校验 ----------
$logTail = Sh ("tail -40 " + $D + "/last_exp.log 2>/dev/null")
Write-Host ""
Write-Host "===== last_exp.log 末尾 ====="
Write-Host $logTail
Write-Host "===== 当前 shell ====="
$idOut = (Sh "id").Trim(); Write-Host $idOut
$mod = Sh "if [ -d /sys/module/kernelsu ] || grep -q '^kernelsu ' /proc/modules 2>/dev/null; then echo MOD_OK; else echo MOD_NO; fi"
Write-Host ("===== kernelsu 模块 ===== " + $mod)
$suOut = Sh "timeout 8 su -c id 2>&1"
Write-Host "===== su -c id ====="; Write-Host $suOut

if (($idOut -match "uid=0") -or ($suOut -match "uid=0")) {
    Ok "临时 Root 成功"
    if (-not $done) { Warn "chain 未打印 __EXIT，但已获得 root，请检查日志" }
    exit 0
}
Warn "未确认 root。请确认手机已完全开机（非开机优化阶段）后重试，或先用 KozRoot301 App 验证。"
Warn ("日志: " + $D + "/last_exp.log")
exit 1

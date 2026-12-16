# ============================================================================
#  PMX110 Bootloader 解锁链（不刷引导链 / 不刷镜像）
#  作者：Kgb玉米 / Kozmiztar
#  致谢：RPMB key 提取基于开源项目 mtk-rpmb-extractor
#        https://github.com/x-spy/mtk-rpmb-extractor
#  ----------------------------------------------------------------------------
#  【免责声明】
#   1. 本工具仅供个人设备学习/研究使用，禁止用于商业用途、倒卖或非法用途。
#   2. 解锁会清空手机全部数据（需格式化 data），操作前请自行备份；作者不对
#      数据丢失、设备损坏、变砖、失去保修或任何直接/间接损失承担责任。
#   3. 本工具仅解锁 bootloader 状态，不刷写任何镜像；root 管理器（KernelSU 等）
#      需用户自行配置，与本工具无关。
#   4. 使用本工具即表示你已阅读并同意上述条款，风险自负。
# ============================================================================
<#
.SYNOPSIS
    PMX110 (OPPO Find X10 Pro Max / MT6995 / ColorOS 17) 不刷 lk 解锁链 —— 可执行版本 (Windows PowerShell 5.1+)
.DESCRIPTION
    自动执行已验证成功的"纯状态解锁"流程：
      Phase A  prep    : 推送工具、自动安装 KozRoot、提取 RPMB region1 key、生成新 key 版内核模块
      Phase B  backup  : 备份 region1 / seccfg / misc / boot-info
      Phase C  oracle  : 诱饵 seccfg 重启 → 从 /proc/pl_lk 提取合法 SEJ hash（每台设备自动重取）
      Phase D  write   : region1 自定义记录(lock=3) + KeyMint boot-info(lock=0) + seccfg(lock=3)
      Phase E  verify  : 重启 → 等 Orange → 校验 flash.locked=0 / orange / unlocked
    说明：
      * 会先要求输入中文「确认解锁」；解锁会格式化 data，所有数据丢失，请先备份。
      * 每个需要 root 的阶段，脚本会提示：KozRoot 临时 Root + KernelSU 切换 ADB Root。
      * 换设备时按序列号自动清理旧缓存，无需手动删 unlock_work。
.PARAMETER Phase
    all|prep|backup|oracle|write|verify（默认 all）
.PARAMETER RpmbKey
    可选：直接提供已提取的 RPMB region1 key（64 hex），跳过提取。
.PARAMETER ApkPath
    可选：指定 KozRoot APK 路径（默认自动在 Downloads 下找 *KozRoot*.apk）。
.PARAMETER SkipModulePatch
    用预置的 ufs_swp3_newkey.ko / ufs_rec3_newkey.ko，跳过自动替换 key。
.PARAMETER SkipApkInstall
    跳过自动安装 KozRoot（自行保证已安装）。
.PARAMETER ForceNewDevice
    强制清理当前 unlock_work 缓存（用于同一台机器重新完整跑一遍）。
.EXAMPLE
    .\unlock_chain.bat
    .\unlock_chain.bat -Phase verify
#>
[CmdletBinding()]
param(
    [string]$Adb = "adb",
    [string]$Serial = "",
    [ValidateSet("all","prep","backup","oracle","write","verify")]
    [string]$Phase = "all",
    [string]$RpmbKey = "",
    [string]$ApkPath = "",
    [string]$KernelOverride = "",
    [switch]$SkipModulePatch,
    [switch]$SkipApkInstall,
    [switch]$InstallKozRootApp,
    [switch]$NoAutoRoot,
    [switch]$ForceNewDevice,
    [int]$WaitBootSec = 900,
    [int]$WaitRootSec = 1800
)

$ErrorActionPreference = "Stop"

# ---------- 路径 ----------
$ScriptDir = $PSScriptRoot
if (-not $ScriptDir) { $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$RepoRoot  = Split-Path $ScriptDir -Parent
# 工具目录自动定位：打包布局（脚本同级 build/tools）或仓库布局（上一级 build）
$BuildDir = ""
foreach ($cand in @((Join-Path $ScriptDir "build"), (Join-Path $ScriptDir "tools"), (Join-Path $RepoRoot "build"))) {
    if ((Test-Path $cand) -and (Test-Path (Join-Path $cand "rpmb_test.exe"))) { $BuildDir = $cand; break }
}
if (-not $BuildDir) { $BuildDir = Join-Path $RepoRoot "build" }
$WorkDir   = Join-Path $ScriptDir "dumps\unlock_work"
$StateFile = Join-Path $WorkDir "unlock_state.txt"
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null }
$script:AdbPrefix = @()
if ($Serial -ne "") { $script:AdbPrefix = @("-s", $Serial) }

# adb 路径解析：优先使用工具箱内置 platform-tools/adb.exe
if ($Adb -eq "adb") {
    foreach ($cand in @((Join-Path $ScriptDir "platform-tools\adb.exe"), (Join-Path $ScriptDir "tools\platform-tools\adb.exe"))) {
        if (Test-Path $cand) { $Adb = $cand; break }
    }
}


# 旧模块里硬编码的 RPMB key（用于替换成本机 key）
$ModuleOldKeyHex = "42f0638aac826b5ab53406fd48dd613cf8c2629145ac9052906c23a359cc64b6"

# 作者 / 致谢 / 确认词
$script:Author      = "Kgb玉米 / Kozmiztar"
$script:Credits     = "RPMB key 提取基于开源项目 mtk-rpmb-extractor (https://github.com/x-spy/mtk-rpmb-extractor)"
$script:ConfirmWord = "我已知解锁过程中需自行于自动弹出的恢复模式中格式化手机，并已知此程序不包含对管理器的写入。同意免责，自愿解锁。"
# 新内核判定阈值：kernel 的 -ab<构建号>- 中，>= 该值视为新内核（17.0.2.301 系列），使用 KozRoot301
$script:NewKernelMinAb = 16881216

# ---------- 状态读写（纯文本，PS5.1 兼容） ----------
$script:State = @{}
function Load-State {
    $script:State = @{}
    if (Test-Path $StateFile) {
        foreach ($line in (Get-Content $StateFile)) {
            $i = $line.IndexOf("=")
            if ($i -gt 0) { $script:State[$line.Substring(0,$i)] = $line.Substring($i+1) }
        }
    }
}
function Save-State {
    $lines = @()
    foreach ($k in ($script:State.Keys | Sort-Object)) { $lines += ($k + "=" + $script:State[$k]) }
    [System.IO.File]::WriteAllText($StateFile, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
}
function Get-StateVal([string]$k, $default = "") {
    if ($script:State.ContainsKey($k) -and $script:State[$k] -ne "") { return $script:State[$k] }
    return $default
}
Load-State

# ---------- 输出 ----------
function Log($m)  { Write-Host ("[unlock] " + $m) -ForegroundColor Cyan }
function Ok($m)   { Write-Host ("[ok] " + $m) -ForegroundColor Green }
function Warn($m) { Write-Host ("[warn] " + $m) -ForegroundColor Yellow }
function Fail($m) { Write-Host ("[fail] " + $m) -ForegroundColor Red; throw $m }
function Write-Highlight([string]$text) { Write-Host $text -NoNewline -ForegroundColor Black -BackgroundColor Yellow }


# ---------- adb 封装（注意：本环境 adb 往 stderr 输出会抛异常，全部 try/catch） ----------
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
function AdbShell([string]$cmd) {
    $r = Invoke-Adb @("shell", $cmd)
    if ($r.out -ne "") { return $r.out }
    return $r.err
}
function Adb-Exec([string[]]$adbArgs) {
    $r = Invoke-Adb $adbArgs
    return @{ ok = $r.ok; text = $r.text }
}
function Wait-AdbDevice([int]$timeoutSec = 180) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        $r = Adb-Exec @("devices")
        if ($r.ok -and ($r.text -match "(?m)^[0-9A-Za-z]+\s+device\s*$")) { if ($Serial -eq "" -and ([regex]::Matches($r.text, "(?m)^[0-9A-Za-z]+\s+device\s*$")).Count -gt 1) { Fail "检测到多台设备，请用 -Serial <序列号> 指定目标（序列号可用 adb devices 查看）" }; return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}
function Wait-BootCompleted([int]$timeoutSec = 900) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (Wait-AdbDevice 8) { if ((AdbShell "getprop sys.boot_completed") -eq "1") { return $true } }
        Start-Sleep -Seconds 3
    }
    return $false
}
function Check-Root { return ((AdbShell "su -c id") -match "uid=0") }
function Assert-Root([int]$timeoutSec = 1800) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $hinted = $false
    while ((Get-Date) -lt $deadline) {
        if (Check-Root) { return $true }
        if (-not $hinted) { Warn "当前没有 root，正在等待（见上方步骤）..."; $hinted = $true }
        Start-Sleep -Seconds 3
    }
    return $false
}
function Push-File([string]$local, [string]$remote) {
    $r = Adb-Exec @("push", $local, $remote)
    if (-not $r.ok) { Fail ("adb push 失败: " + $local + " :: " + $r.text) }
}
function Pull-File([string]$remote, [string]$local) {
    $r = Adb-Exec @("pull", $remote, $local)
    return $r.ok
}
function Reboot-Device { $null = Adb-Exec @("reboot") }
function Ensure-Pushed([string]$local, [string]$remote) {
    for ($try = 1; $try -le 6; $try++) {
        try { Push-File $local $remote } catch { }
        $ls = AdbShell ("ls -l " + $remote)
        if ($ls -match "^-") { return $true }
        Start-Sleep -Seconds 3
    }
    Fail ("文件推送后设备上不存在: " + $remote)
}
function Push-ShScript([string]$localName, [string]$content) {
    $path = Join-Path $WorkDir $localName
    [System.IO.File]::WriteAllText($path, ($content -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
    $remote = "/data/local/tmp/" + $localName
    Push-File $path $remote
    $null = AdbShell ("chmod 755 " + $remote)
    return $remote
}
function Su-Sh([string]$remote) { return (AdbShell ("su -c 'sh " + $remote + "'")) }
function Get-Prop([string]$name) { return (AdbShell ("getprop " + $name)).Trim() }

# ---------- 交互 / 提示 ----------
function Show-Banner {
    Write-Host ""
    Write-Host "==============================================================" -ForegroundColor Magenta
    Write-Host "   PMX110 (OPPO Find X10 Pro Max) Bootloader 解锁链" -ForegroundColor Magenta
    Write-Host ("   作者: " + $script:Author) -ForegroundColor Magenta
    Write-Host ("   致谢: " + $script:Credits) -ForegroundColor DarkYellow
    Write-Host "==============================================================" -ForegroundColor Magenta
    Write-Host ""
    Write-Host "【重要警告】" -ForegroundColor Red
    Write-Host " 1) 本流程仅解锁 bootloader，不会刷写任何镜像。"
    Write-Host " 2) 解锁后" -NoNewline
    Write-Highlight "需要格式化 data（恢复出厂设置）"
    Write-Host "，手机内" -NoNewline
    Write-Highlight "所有数据/资料将全部丢失"
    Write-Host "，且无法恢复。请先自行备份全部资料，三思而后行！"
    Write-Host " 3) root 管理器（KernelSU 等）需要你自行配置，与本工具无关。"
    Write-Host " 4) 免责声明：仅供个人设备学习/研究使用；作者不对数据丢失、设备损坏、变砖、"
    Write-Host "    失去保修或任何其他损失承担责任；使用风险自负。"
    Write-Host " 5) 本程序专为 " -NoNewline
    Write-Highlight "ColorOS 17 / 17.0.1.204"
    Write-Host " 系统版本（OPPO Find X10 Pro Max / PMX110）设计；"
    Write-Host "    在其他系统版本或机型上执行，一切风险自行承担。"
    Write-Host " 6) 使用前请在手机「开发者选项」中开启 " -NoNewline
    Write-Highlight "USB 调试"
    Write-Host "，连接电脑时在手机上点「允许」调试授权；"
    Write-Host "    否则脚本无法连接手机。"
    Write-Host ""
}
function Confirm-Unlock {
    Write-Host "如确认继续，请完整输入以下中文语句后回车；输入不一致将退出。" -ForegroundColor Yellow
    Write-Host ("  " + $script:ConfirmWord) -ForegroundColor Cyan
    $ans = Read-Host "请输入"
    if ((($ans -replace "\s+$", "")) -ne $script:ConfirmWord) { Fail "已取消：确认语句不一致，未执行任何操作" }
    Ok "已确认，开始执行"
}
function Show-RootHelp {
    $k = ""
    try { $k = Get-KernelString } catch { }
    $pcScript = "pcroot_chain.bat"
    if ($k -match "g5489049a8442|ab16881216") { $pcScript = "pcroot301_chain.bat" }
    Write-Host ""
    Write-Host "【需要临时 Root】本工具不使用 KozRoot App，请用 PC 脚本注入（无需安装任何 App/无线配对）：" -ForegroundColor Yellow
    $pcArg = if ($pcScript -eq "pcroot301_chain.bat") { "-MaxStage chain" } else { "-MaxStage all" }
    Write-Host ("    " + $pcScript + " -Serial <你的序列号> " + $pcArg) -ForegroundColor Cyan
    Write-Host "   - 17.0.1.x 内核用 pcroot_chain.bat；17.0.2.301 内核用 pcroot301_chain.bat"
    Write-Host "   - 脚本会自动等系统完全开机再执行（约 1-2 分钟）"
    Write-Host "   - 跑完后若 shell 仍无 root：打开 KernelSU 管理器，把 ADB Root 开关「先关、再打开」一次"
    Write-Host "   - 完成后无需回车，本脚本会自动检测到 root 并继续"
    Write-Host ""
}
function Ensure-RootAuto([string]$kernel) {
    $ok = $false
    try { $idNow = AdbShell "su -c id 2>/dev/null"; if ($idNow -match "uid=0") { $ok = $true } } catch { }
    if ($ok) { return $true }
    if ($NoAutoRoot) { return $false }
    $pcName = "pcroot_chain.ps1"
    $k = $kernel
    if (-not $k) {
        for ($i = 0; $i -lt 5 -and -not $k; $i++) { try { $k = (AdbShell "uname -r").Trim() } catch { }; if (-not $k) { Start-Sleep -Seconds 2 } }
    }
    $b = ""
    try { $b = (AdbShell "getprop ro.build.display.id").Trim() } catch { }
    if (($k -match "g5489049a8442|ab16881216") -or ($b -match "17\.0\.2\.301")) { $pcName = "pcroot301_chain.ps1" }
    Log ("内核识别: " + $k + " / 固件: " + $b + " → " + $pcName)
    $pcPath = Join-Path $ScriptDir $pcName
    if (-not (Test-Path $pcPath)) { Warn ("未找到 " + $pcName + "，无法自动注入 root"); return $false }
    Log ("未检测到 root，自动调用 PC 注入脚本: " + $pcName + "（不需要 KozRoot App）")
    $childArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $pcPath)
    if ($pcName -eq "pcroot301_chain.ps1") { $childArgs += @("-MaxStage", "chain") }
    else { $childArgs += @("-MaxStage", "all") }
    if ($Serial -ne "") { $childArgs += @("-Serial", $Serial) }
    if ($Adb -ne "adb") { $childArgs += @("-Adb", $Adb) }
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        if ($attempt -gt 1) {
            Warn "PC 注入未成功（可能发生 panic 重启）；等待设备重连并稳定后自动重试一次 ..."
            $null = Wait-AdbDevice 240
            Start-Sleep -Seconds 25
        }
        & powershell @childArgs 2>&1 | ForEach-Object { Write-Host ("    " + $_) }
        try { $idNow = AdbShell "su -c id 2>/dev/null"; if ($idNow -match "uid=0") { $ok = $true } } catch { }
        if ($ok) { return $true }
    }
    return $false
}
function Get-DeviceSerial {
    $r = Adb-Exec @("get-serialno")
    $s2 = (($r.text) -replace "\s+", " ").Trim()
    if ($s2 -and $s2 -notmatch "adb:|error") { return $s2 }
    return ((AdbShell "getprop ro.serialno").Trim())
}
function Reset-WorkdirCache([string]$reason) {
    $old = $WorkDir + ".old." + (Get-Date -Format "yyyyMMddHHmmss")
    if (Test-Path $WorkDir) { Move-Item -Path $WorkDir -Destination $old -Force }
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    $script:State = @{}
    $serial = Get-DeviceSerial
    if ($serial) { $script:State["DeviceSerial"] = $serial }
    Save-State
    Warn ("已自动清理旧缓存（" + $reason + "）→ " + $old)
}
function Ensure-DeviceCache {
    $serial = Get-DeviceSerial
    if (-not $serial) { Warn "无法读取设备序列号，跳过缓存校验"; return }
    $cached = Get-StateVal "DeviceSerial" ""
    if ($ForceNewDevice) {
        Reset-WorkdirCache "ForceNewDevice"
    } elseif ($cached -ne "" -and $cached -ne $serial) {
        Reset-WorkdirCache ("设备序列号变化: " + $cached + " -> " + $serial)
    } else {
        $script:State["DeviceSerial"] = $serial
        Save-State
    }
}
function Get-KernelString {
    if ($KernelOverride -ne "") { return $KernelOverride.Trim() }
    $k = (AdbShell "uname -r").Trim()
    if ($k -eq "") { $k = (Get-Prop "ro.kernel.version") }
    return $k
}
function Find-Apk([string]$pattern, [string]$exclude = "") {
    $cands = @()
    foreach ($dir in @((Join-Path $ScriptDir "apk"), $ScriptDir, (Join-Path $env:USERPROFILE "Downloads"))) {
        if (Test-Path $dir) { $cands += @(Get-ChildItem -Path $dir -Filter $pattern -File -ErrorAction SilentlyContinue) }
    }
    if ($exclude -ne "") { $cands = @($cands | Where-Object { $_.Name -notmatch ([regex]::Escape($exclude)) }) }
    $cands = @($cands | Sort-Object LastWriteTime -Descending)
    if ($cands.Count -gt 0) { return $cands[0].FullName }
    return ""
}
function Resolve-RootTool([string]$kernel) {
    # 内核判断：-ab<数字>-4k 构建号 >= 阈值视为新内核（17.0.2.301 系列）→ KozRoot301；否则旧内核版 KozRoot
    $ab = 0
    $m = [regex]::Match($kernel, "-ab(\d+)-")
    if ($m.Success) { $ab = [int64]$m.Groups[1].Value }
    $newKernel = ($ab -ge [int64]$script:NewKernelMinAb)
    if ($newKernel) {
        $apk = Find-Apk "*KozRoot301-v0.1.5d78.apk"
        if ($apk -eq "") { $apk = Find-Apk "*KozRoot301*.apk" }
        return @{ Name = "KozRoot301"; Package = "com.koz301"; Apk = $apk; NewKernel = $true; Ab = $ab }
    }
    $apk = Find-Apk "*KozRoot-v1.99.6.5*.apk" "301"
    if ($apk -eq "") { $apk = Find-Apk "*KozRoot-v*.apk" "301" }
    return @{ Name = "KozRoot(旧内核)"; Package = "com.KozOnekey"; Apk = $apk; NewKernel = $false; Ab = $ab }
}
function Ensure-KozRoot {
    $kernel = Get-KernelString
    $tool = Resolve-RootTool $kernel
    Log ("内核判定: " + $kernel + "  (ab构建号=" + $tool.Ab + ", 新内核=" + $tool.NewKernel + ")")
    Log ("选用 Root 工具: " + $tool.Name + " (包名 " + $tool.Package + ")")
    if ($SkipApkInstall) { Ok "已按 -SkipApkInstall 跳过自动安装"; return }
    if (-not $InstallKozRootApp) {
        Ok "默认不自动安装 KozRoot App（纯 PC root 流程）"
        Log "  如想用 App 方式：加 -InstallKozRootApp 自动安装，或手动安装 apk\ 目录下的 APK"
        return
    }
    if ((AdbShell ("pm list packages " + $tool.Package)) -match [regex]::Escape($tool.Package)) {
        Ok ($tool.Name + " 已安装"); return
    }
    $apk = $ApkPath
    if ($apk -eq "") { $apk = $tool.Apk }
    if (-not $apk -or -not (Test-Path $apk)) { Warn ("未找到 " + $tool.Name + " APK（可用 -ApkPath 指定），请手动安装后继续"); return }
    Log ("安装 " + $tool.Name + ": " + $apk)
    $r = Adb-Exec @("install", "-r", "-d", "-g", $apk)
    if (-not ($r.ok -or ($r.text -match "Success"))) {
        $null = Adb-Exec @("shell", ("pm uninstall " + $tool.Package))
        $r = Adb-Exec @("install", "-r", "-d", "-g", $apk)
    }
    if ($r.ok -or ($r.text -match "Success")) { Ok ($tool.Name + " 安装成功") } else {
        Warn ($tool.Name + " 安装可能失败: " + $r.text)
        Warn "如果手机屏幕上弹出了「允许通过 USB 安装」/安装确认界面，请点允许后重试（或手动安装 apk 目录下的 APK）"
    }
}

# ---------- 杂项工具 ----------
function Get-Sha256Hex([byte[]]$bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $h = $sha.ComputeHash($bytes) } finally { $sha.Dispose() }
    return ((($h | ForEach-Object { $_.ToString("x2") }) -join ""))
}
function HexToBytes([string]$hex) {
    $hex = ($hex -replace "[^0-9a-fA-F]", "")
    if ($hex.Length % 2 -ne 0) { Fail "hex 长度不是偶数" }
    $b = New-Object byte[] ($hex.Length / 2)
    for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($hex.Substring($i*2, 2), 16) }
    return ,$b
}
function BytesToHex([byte[]]$bytes) { return (((($bytes | ForEach-Object { $_.ToString("x2") }) -join "")).ToLower()) }

# ---------- 设备端动作 ----------
function Dump-Region1([string]$key) {
    $sh = @"
#!/system/bin/sh
KEY=$key
OUT=/data/local/tmp/r1_full.bin
TMP=/data/local/tmp/_pb.bin
rm -f `$OUT
i=0
while [ `$i -lt 512 ]; do
  rm -f `$TMP
  /data/local/tmp/rpmb_test 4 `$KEY `$i 256 `$TMP >/dev/null 2>&1
  if [ -s `$TMP ]; then cat `$TMP >> `$OUT; fi
  i=`$((i+1))
done
sha256sum `$OUT
"@
    return (Su-Sh (Push-ShScript "dump_region1.sh" $sh))
}
function Read-BootInfo([string]$key) {
    $sh = @"
#!/system/bin/sh
KEY=$key
OUT=/data/local/tmp/_bi_read.bin
rm -f `$OUT
for i in 476 477 478 479; do
  rm -f /data/local/tmp/_pb.bin
  /data/local/tmp/rpmb_test 4 `$KEY `$i 256 /data/local/tmp/_pb.bin >/dev/null 2>&1
  cat /data/local/tmp/_pb.bin >> `$OUT
done
sha256sum `$OUT
"@
    return (Su-Sh (Push-ShScript "read_bi.sh" $sh))
}
function Write-BootInfo([string]$key, [byte[]]$record) {
    $lines = @("#!/system/bin/sh", ("KEY=" + $key))
    for ($i = 0; $i -lt 4; $i++) {
        $blk = New-Object byte[] 256
        [Array]::Copy($record, $i*256, $blk, 0, 256)
        $addr = 476 + $i
        $lines += ("/data/local/tmp/rpmb_test 3 `$KEY " + $addr + " 256 " + (BytesToHex $blk) + " >/dev/null 2>&1; echo w" + $addr + "_rc=`$?")
    }
    $lines += "sync"
    return (Su-Sh (Push-ShScript "write_bi.sh" ($lines -join "`n")))
}
function Load-Module([string]$remoteModule, [string]$grepTag) {
    $sh = @"
#!/system/bin/sh
insmod $remoteModule 2>/dev/null
sleep 1
dmesg | grep -a "$grepTag" | tail -10
"@
    return (Su-Sh (Push-ShScript "load_module.sh" $sh))
}
function Write-Seccfg([byte[]]$header) {
    $path = Join-Path $WorkDir "seccfg_unlock.bin"
    [System.IO.File]::WriteAllBytes($path, $header)
    Push-File $path "/data/local/tmp/seccfg_unlock.bin"
    $sh = @"
#!/system/bin/sh
dd if=/data/local/tmp/seccfg_unlock.bin of=/dev/block/by-name/seccfg bs=512 count=1 conv=fsync 2>&1
echo dd_rc=`$?
sync
dd if=/dev/block/by-name/seccfg of=/data/local/tmp/_sec_v.bin bs=512 count=1 2>/dev/null
sha256sum /data/local/tmp/_sec_v.bin /data/local/tmp/seccfg_unlock.bin
"@
    return (Su-Sh (Push-ShScript "write_seccfg.sh" $sh))
}

# ---------- 从 pl_lk 日志提取 32 字节 hash ----------
function Extract-HashBlock([string[]]$lines, [string]$marker) {
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $marker) {
            $tokens = @()
            for ($j = $i + 1; $j -lt [Math]::Min($i + 8, $lines.Count); $j++) {
                $l = $lines[$j].Trim()
                if ($l -eq "") { if ($tokens.Count -gt 0) { break } else { continue } }
                if ($l -match "^([0-9a-fA-F]{1,2}\s+)*[0-9a-fA-F]{1,2}\s*$") {
                    foreach ($tok in ($l -split "\s+")) { if ($tok -ne "") { $tokens += $tok } }
                } else {
                    if ($tokens.Count -gt 0) { break }
                }
            }
            if ($tokens.Count -ge 32) { $padded = $tokens[0..31] | ForEach-Object { $_.PadLeft(2, "0") }; return (($padded -join "").ToLower()) }
        }
    }
    return ""
}

# ---------- Phase A ----------
function Phase-Prep {
    Log "Phase A: 检查设备 / Root 工具 / 提取 RPMB key"
    if (-not (Wait-AdbDevice 60)) { Fail "adb 找不到设备，请连接 USB 并开启 USB 调试" }
    $model  = Get-Prop "ro.product.model"
    $device = Get-Prop "ro.product.device"
    $prop   = Get-Prop "ro.build.display.id"
    $slot   = Get-Prop "ro.boot.slot_suffix"
    $kernel = Get-KernelString
    Log ("设备: " + $model + " / " + $device + "  固件: " + $prop + " (slot " + $slot + ")")
    Log ("内核: " + $kernel)
    if (-not (($model -match "PMX110") -or ($device -match "OP659FL1"))) {
        Fail ("机型不匹配：本程序仅支持 PMX110（OP659FL1）；当前: " + $model + " / " + $device)
    }
    if ($prop -notmatch "17\.0\.(1\.204|2\.301)") {
        Warn ("系统版本不是 17.0.1.204 / 17.0.2.301（当前: " + $prop + "）：本程序未在该版本验证，继续执行风险自行承担（见警告第 5 条）")
    }
    Ensure-DeviceCache
    if (Ensure-RootAuto $kernel) {
        Ok "已获得临时 root"
    } else {
        Show-RootHelp
        if (-not (Assert-Root $WaitRootSec)) { Fail "缺少 root：请运行 pcroot_chain.bat / pcroot301_chain.bat -Serial <序列号> 注入后重试" }
    }

    foreach ($t in @(
        @{ local = (Join-Path $BuildDir "rpmb_test.exe"); remote = "/data/local/tmp/rpmb_test" },
        @{ local = (Join-Path $BuildDir "ffa_nover.ko");   remote = "/data/local/tmp/ffa3.ko" }
    )) {
        if (-not (Test-Path $t.local)) { Fail ("缺少工具: " + $t.local) }
        $null = Ensure-Pushed $t.local $t.remote
    }
    $null = AdbShell "chmod 755 /data/local/tmp/rpmb_test"

    $keyHex = $RpmbKey
    if (-not $keyHex) { $keyHex = Get-StateVal "RpmbKey" "" }
    if (-not $keyHex) {
        Log "加载 FFA 模块提取 RPMB key ..."
        $sh = @"
#!/system/bin/sh
insmod /data/local/tmp/ffa3.ko 2>/dev/null
sleep 1
dmesg | grep -F "ffa_frag_poc:" | tail -20
rmmod ffa_v10_frag_oob 2>/dev/null
"@
        $out = Su-Sh (Push-ShScript "get_rpmb_key.sh" $sh)
        $m = [regex]::Match($out, "recovered_rpmb_key=([0-9a-fA-F]{64})")
        if (-not $m.Success) { Fail ("未能从 dmesg 提取 RPMB key，输出: " + $out) }
        $keyHex = $m.Groups[1].Value.ToLower()
        Ok ("RPMB key = " + $keyHex)
    } else {
        Ok ("使用缓存/提供的 RPMB key = " + $keyHex)
    }
    $script:State["RpmbKey"] = $keyHex
    Save-State

    $sh = "#!/system/bin/sh`n/data/local/tmp/rpmb_test 4 " + $keyHex + " 0 256 /data/local/tmp/_k.bin; ls -l /data/local/tmp/_k.bin"
    $out = Su-Sh (Push-ShScript "verify_key.sh" $sh)
    if ($out -match "_k\.bin") { Ok "key 验证读取 OK" } else { Warn ("key 读 region1 返回异常: " + $out) }

    if (-not $SkipModulePatch) {
        foreach ($mod in @("ufs_swp3_nover.ko","ufs_rec3_nover.ko")) {
            $src = Join-Path $BuildDir $mod
            if (-not (Test-Path $src)) { Fail ("缺少模块: " + $src) }
            $bytes = [System.IO.File]::ReadAllBytes($src)
            $old = HexToBytes $ModuleOldKeyHex
            $new = HexToBytes $keyHex
            $idx = -1
            for ($i = 0; $i -le $bytes.Length - $old.Length; $i++) {
                $found = $true
                for ($j = 0; $j -lt $old.Length; $j++) {
                    if ($bytes[$i+$j] -ne $old[$j]) { $found = $false; break }
                }
                if ($found) { $idx = $i; break }
            }
            if ($idx -lt 0) { Fail ("模块 " + $mod + " 中未找到旧 RPMB key") }
            [Array]::Copy($new, 0, $bytes, $idx, $new.Length)
            $dst = Join-Path $WorkDir $mod
            [System.IO.File]::WriteAllBytes($dst, $bytes)
            $null = Ensure-Pushed $dst ("/data/local/tmp/" + $mod)
            Ok ("已生成本机 key 版模块: " + $mod)
        }
    } else {
        foreach ($mod in @(
            @{ src = "ufs_swp3_newkey.ko"; dst = "ufs_swp3_nover.ko" },
            @{ src = "ufs_rec3_newkey.ko"; dst = "ufs_rec3_nover.ko" }
        )) {
            $src = Join-Path $BuildDir $mod.src
            if (Test-Path $src) { $null = Ensure-Pushed $src ("/data/local/tmp/" + $mod.dst); Ok ("已推送预置模块: " + $mod.dst) }
            else { Warn ("缺少预置模块: " + $src) }
        }
    }
    Save-State
    Ok "Phase A 完成"
}

# ---------- Phase B ----------
function Phase-Backup {
    Log "Phase B: 备份 region1 / seccfg / misc / boot-info"
    Show-RootHelp
    if (-not (Ensure-RootAuto (Get-KernelString)) -and -not (Assert-Root $WaitRootSec)) { Fail "备份需要 root" }
    $key = Get-StateVal "RpmbKey" ""
    if (-not $key) { Fail "缺少 RPMB key，请先跑 Phase A" }

    $dump1 = Join-Path $WorkDir "rpmb_region1_backup.bin"
    if (-not (Test-Path $dump1)) {
        Log "读取 RPMB region1 全量（512 块）..."
        $null = Dump-Region1 $key
        $null = Pull-File "/data/local/tmp/r1_full.bin" $dump1
        if (-not (Test-Path $dump1)) { Fail "region1 备份拉取失败" }
        Ok ("region1 备份: " + $dump1)
    }

    foreach ($item in @(
        @{ remote = "/dev/block/by-name/seccfg"; local = "seccfg_full.bin"; bs = "1M"; count = "8" },
        @{ remote = "/dev/block/by-name/misc";   local = "misc_8k.bin";    bs = "4096"; count = "2" }
    )) {
        $dst = Join-Path $WorkDir $item.local
        if (-not (Test-Path $dst)) {
            $sh = "#!/system/bin/sh`ndd if=" + $item.remote + " of=/data/local/tmp/_bk.bin bs=" + $item.bs + " count=" + $item.count + " 2>/dev/null; ls -l /data/local/tmp/_bk.bin"
            $null = Su-Sh (Push-ShScript "backup_part.sh" $sh)
            $null = Pull-File "/data/local/tmp/_bk.bin" $dst
            if (-not (Test-Path $dst)) { Fail ("备份失败: " + $item.local) }
            Ok ("备份: " + $dst)
        }
    }

    $bi = Join-Path $WorkDir "bootinfo_backup.bin"
    if (-not (Test-Path $bi)) {
        $null = Read-BootInfo $key
        $null = Pull-File "/data/local/tmp/_bi_read.bin" $bi
        if (-not (Test-Path $bi)) { Fail "boot-info 备份失败" }
        Ok ("boot-info 备份: " + $bi)
    }
    Save-State
    Ok "Phase B 完成"
}

# ---------- Phase C ----------
function Phase-Oracle {
    Log "Phase C: 诱饵 seccfg 获取合法 SEJ hash（每台设备自动重取）"
    $unlock = Join-Path $WorkDir "seccfg_unlock.bin"
    if ((Get-StateVal "SejCipher" "") -ne "" -and (Test-Path $unlock)) { Ok "已有 SEJ hash 缓存，跳过 Phase C"; return }
    Show-RootHelp
    if (-not (Ensure-RootAuto (Get-KernelString)) -and -not (Assert-Root $WaitRootSec)) { Fail "写诱饵 seccfg 需要 root" }
    $key = Get-StateVal "RpmbKey" ""
    if (-not $key) { Fail "缺少 RPMB key" }

    $hdr = New-Object byte[] 512
    [BitConverter]::GetBytes([uint32]0x4D4D4D4D).CopyTo($hdr, 0)
    [BitConverter]::GetBytes([uint32]4).CopyTo($hdr, 4)
    [BitConverter]::GetBytes([uint32]0x3C).CopyTo($hdr, 8)
    [BitConverter]::GetBytes([uint32]3).CopyTo($hdr, 0x0C)
    [BitConverter]::GetBytes([uint32]0).CopyTo($hdr, 0x10)
    [BitConverter]::GetBytes([uint32]0).CopyTo($hdr, 0x14)
    [BitConverter]::GetBytes([uint32]0x45454545).CopyTo($hdr, 0x18)
    $decoyPath = Join-Path $WorkDir "decoy_seccfg.bin"
    [System.IO.File]::WriteAllBytes($decoyPath, $hdr)
    Push-File $decoyPath "/data/local/tmp/decoy_seccfg.bin"

    Log "清 SWP 并写入诱饵 seccfg ..."
    $null = Load-Module "/data/local/tmp/ufs_swp3_nover.ko" "p3:"
    $mods = AdbShell "cat /proc/modules | grep ufs_swp3"
    if ($mods -notmatch "ufs_swp3") { Warn ("SWP 模块未确认加载: " + $mods + "，仍尝试写入") }
    $sh = @"
#!/system/bin/sh
dd if=/data/local/tmp/decoy_seccfg.bin of=/dev/block/by-name/seccfg bs=512 count=1 conv=fsync 2>&1
echo dd_rc=`$?
sync
"@
    $out = ""
    for ($try = 1; $try -le 3; $try++) {
        $out = Su-Sh (Push-ShScript "write_decoy.sh" $sh)
        if ($out -match "dd_rc=0") { break }
        Warn ("诱饵写入失败(第 " + $try + "/3 次): " + ($out -replace "`n", " ; "))
        $null = Load-Module "/data/local/tmp/ufs_swp3_nover.ko" "p3:"
        Start-Sleep -Seconds 2
    }
    if ($out -notmatch "dd_rc=0") { Fail "写入诱饵 seccfg 失败（写保护未清/fsync I/O error）：请重启手机后重跑 -Phase oracle" }
    $hdrChk = AdbShell "su -c 'dd if=/dev/block/by-name/seccfg bs=512 count=1 2>/dev/null | od -A n -t x1 -N 16'"
    if ($hdrChk -notmatch "4d 4d 4d 4d 04 00 00 00 3c 00 00 00 03 00 00 00") {
        Warn ("诱饵回读异常（期望 lock=3）: " + $hdrChk)
    } else { Ok "诱饵已写入并回读确认（lock=3）" }

    Log "重启进入诱饵启动（约 2-3 分钟）..."
    Reboot-Device
    Start-Sleep -Seconds 10
    if (-not (Wait-BootCompleted $WaitBootSec)) { Fail ("诱饵重启后未能 boot_completed=1（" + $WaitBootSec + "s）") }
    Start-Sleep -Seconds 5

    Log "诱饵启动完成：自动注入 root 以读取 /proc/pl_lk ..."
    $null = Ensure-RootAuto (Get-KernelString)
    $logRemote = "/data/local/tmp/_pl_lk_oracle.log"
    $dumpSh = "#!/system/bin/sh`ncat /proc/pl_lk > /data/local/tmp/_pl_lk_oracle.log 2>/dev/null`nchmod 644 /data/local/tmp/_pl_lk_oracle.log 2>/dev/null`ntrue"
    $dumpOut = Su-Sh (Push-ShScript "dump_pl_lk.sh" $dumpSh)
    if ($dumpOut -match "denied|inaccessible|not found") { Warn ("用 su 读取 pl_lk 失败: " + $dumpOut) }
    if ((AdbShell ("ls -l " + $logRemote)) -notmatch "pl_lk_oracle") { $null = AdbShell ("cat /proc/pl_lk > " + $logRemote + " 2>/dev/null") }
    $logLocal = Join-Path $WorkDir "pl_lk_oracle.log"
    $null = Pull-File $logRemote $logLocal
    if (-not (Test-Path $logLocal)) { Fail "拉取 /proc/pl_lk 失败" }
    $lines = @(Get-Content $logLocal)

    $hwHash = Extract-HashBlock $lines "seccfg hw hash"
    $sejCipher = Extract-HashBlock $lines "seccfg sej cipher"
    if ($hwHash -eq "" -or $sejCipher -eq "") { Fail ("未能解析 hw hash / sej cipher；日志: " + $logLocal) }
    $calc = Get-Sha256Hex ([byte[]]$hdr[0..0x1B])
    if ($calc -ne $hwHash) {
        Warn ("hw hash 与本地 SHA256 不一致: 本地=" + $calc + " 设备=" + $hwHash + "（以设备 sej cipher 为准）")
    } else {
        Ok ("hw hash 校验一致: " + $hwHash)
    }
    Ok ("SEJ cipher: " + $sejCipher)

    [Array]::Copy((HexToBytes $sejCipher), 0, $hdr, 0x1C, 32)
    [System.IO.File]::WriteAllBytes($unlock, $hdr)
    $script:State["SejCipher"] = $sejCipher
    $script:State["SeccfgUnlockSha"] = Get-Sha256Hex $hdr
    Save-State
    Ok ("Phase C 完成，解锁 seccfg: " + $unlock)
}

# ---------- Phase D ----------
function Phase-Write {
    Log "Phase D: 写入三条持久状态（同一次开机内完成 → 重启）"
    $key = Get-StateVal "RpmbKey" ""
    if (-not $key) { Fail "缺少 RPMB key" }
    $unlock = Join-Path $WorkDir "seccfg_unlock.bin"
    if (-not (Test-Path $unlock)) { Fail "缺少 seccfg_unlock.bin，请先跑 Phase C" }
    $hdr = [System.IO.File]::ReadAllBytes($unlock)
    $hdrSha = Get-Sha256Hex $hdr
    if ((Get-StateVal "SeccfgUnlockSha" "") -ne "" -and (Get-StateVal "SeccfgUnlockSha" "") -ne $hdrSha) {
        Warn "seccfg_unlock.bin 哈希与缓存不一致"
    }
    Show-RootHelp
    if (-not (Ensure-RootAuto (Get-KernelString)) -and -not (Assert-Root $WaitRootSec)) { Fail "写状态需要 root（请用 KozRoot 注入并在 KernelSU 切换 ADB Root）" }

    Log "D1: 清 UFS SWP"
    $out = Load-Module "/data/local/tmp/ufs_swp3_nover.ko" "p3:"
    if ($out -notmatch "p3:") { Warn ("SWP 模块输出异常: " + $out) }

    Log "D2: 写 RPMB region1 block0 自定义锁状态记录（lock=3）"
    $out = Load-Module "/data/local/tmp/ufs_rec3_nover.ko" "rec3:"
    if ($out -notmatch "rec3: start") { Warn ("rec3 输出异常: " + $out) }
    Ok "SECR 记录写入已执行"

    Log "D3: 读 KeyMint boot-info 并写入 lock=0"
    $null = Read-BootInfo $key
    $biLocal = Join-Path $WorkDir "bootinfo_before_write.bin"
    $null = Pull-File "/data/local/tmp/_bi_read.bin" $biLocal
    if (-not (Test-Path $biLocal)) { Fail "读取 boot-info 失败" }
    $bi = [System.IO.File]::ReadAllBytes($biLocal)
    if ($bi.Length -ne 0x400) { Fail ("boot-info 长度不是 0x400: " + $bi.Length) }
    [BitConverter]::GetBytes([uint32]0).CopyTo($bi, 0x0C)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([byte[]]$bi[0..0x3DF]) } finally { $sha.Dispose() }
    [Array]::Copy($hash, 0, $bi, 0x3E0, 32)
    $newBi = Join-Path $WorkDir "bootinfo_lock0.bin"
    [System.IO.File]::WriteAllBytes($newBi, $bi)
    $null = Write-BootInfo $key $bi
    $null = Read-BootInfo $key
    $chk = Join-Path $WorkDir "bootinfo_verify.bin"
    $null = Pull-File "/data/local/tmp/_bi_read.bin" $chk
    $chkBytes = [System.IO.File]::ReadAllBytes($chk)
    if ((Get-Sha256Hex $chkBytes) -ne (Get-Sha256Hex $bi)) { Fail "boot-info 回读校验失败" }
    Ok "boot-info lock=0 写入并校验通过"

    Log "D4: 写 seccfg（lock=3 + 合法 SEJ hash）"
    $out = Write-Seccfg $hdr
    if ($out -match $hdrSha) { Ok "seccfg 写入并校验通过" } else { Warn ("seccfg 回读哈希未匹配: " + $out) }

    Save-State
    Write-Host ""
    Write-Host "【即将发生的步骤（请仔细阅读）】" -ForegroundColor Red
    Write-Host " 1) 手机会先自动重启，出现 Orange State（bootloader 已解锁提示）。"
    Write-Host " 2) 随后手机会自动重启两次，最后进入恢复模式（数据无法解密属正常）。"
    Write-Host " 3) 请在恢复模式中手动选择" -NoNewline
    Write-Highlight "「格式化数据分区 / 清除数据」"
    Write-Host "！"
    Write-Host " 4) " -NoNewline
    Write-Highlight "格式化会清空手机内全部数据/资料"
    Write-Host "（不可恢复），完成后重启即可进入系统。"
    Write-Host ""
    Log "Phase D 完成，10 秒后自动重启..."
    Start-Sleep -Seconds 10
    Reboot-Device
    Ok "已发送重启；等待 Orange State ..."
}

# ---------- Phase E ----------
function Phase-Verify {
    Log "Phase E: 等待解锁状态并校验"
    if (-not (Wait-AdbDevice 240)) {
        Warn "4 分钟内未见 adb。若屏幕是 recovery/提示格式化数据，请手动选择「格式化数据分区」；"
        Warn "格式化后 USB 调试会被重置关闭，开机后请到 设置→关于本机 连点「版本号」7 次开启开发者选项，"
        Warn "再打开 USB 调试并在手机上允许电脑授权，脚本会继续等待。"
        Start-Sleep -Seconds 30
    }
    if (-not (Wait-BootCompleted $WaitBootSec)) {
        Warn "系统未 boot_completed=1。若在恢复模式请手动格式化 data；开机后请重新开启 开发者选项→USB调试 并允许电脑授权，然后执行: unlock_chain.bat -Phase verify"
        return $false
    }
    $locked = Get-Prop "ro.boot.flash.locked"
    $vbs = Get-Prop "ro.boot.verifiedbootstate"
    $vbmeta = Get-Prop "ro.boot.vbmeta.device_state"
    Log ("flash.locked=" + $locked + "  verifiedbootstate=" + $vbs + "  vbmeta.device_state=" + $vbmeta)
    if ($locked -eq "0" -and $vbs -eq "orange" -and $vbmeta -eq "unlocked") {
        Ok "解锁成功！"
        $script:State["Verified"] = "1"
        Save-State
        Log "再重启一次确认状态保持（约 1-3 分钟）..."
        Reboot-Device
        if (-not (Wait-BootCompleted $WaitBootSec)) { Warn "第二次重启后未完成开机"; return $false }
        $locked2 = Get-Prop "ro.boot.flash.locked"
        $vbs2 = Get-Prop "ro.boot.verifiedbootstate"
        Log ("第二次校验: flash.locked=" + $locked2 + " verifiedbootstate=" + $vbs2)
        if ($locked2 -eq "0" -and $vbs2 -eq "orange") { Ok "解锁状态稳定保持" } else { Warn "第二次重启后状态异常" }
        return $true
    }
    Warn "未达到解锁状态。请检查 Phase D 输出；可重跑 -Phase write 再试。"
    return $false
}

# ---------- main ----------
Show-Banner

if ((-not (Test-Path $Adb)) -and (-not (Get-Command $Adb -ErrorAction SilentlyContinue))) {
    Write-Host "[fail] 未找到 adb：请使用工具箱内置 platform-tools，或安装 Android platform-tools 并加入 PATH" -ForegroundColor Red
    exit 1
}
Log ("adb: " + $Adb)
if ((@("all","oracle","write") -contains $Phase)) { Confirm-Unlock }
if (Wait-AdbDevice 20) { Ensure-DeviceCache }
Log ("工作目录: " + $WorkDir)
Log ("阶段: " + $Phase)
try {
    switch ($Phase) {
        "prep"   { Phase-Prep }
        "backup" { Phase-Backup }
        "oracle" { Phase-Oracle }
        "write"  { Phase-Write }
        "verify" { $null = Phase-Verify }
        "all" {
            Phase-Prep
            Phase-Backup
            Phase-Oracle
            Show-RootHelp
            if (-not (Ensure-RootAuto (Get-KernelString)) -and -not (Assert-Root $WaitRootSec)) { Fail "写状态需要 root（请重新用 KozRoot 注入，并在 KernelSU 切换 ADB Root）" }
            Phase-Write
            $null = Phase-Verify
        }
    }
} catch {
    Fail $_.Exception.Message
}

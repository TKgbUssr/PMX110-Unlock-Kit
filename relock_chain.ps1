<#
.SYNOPSIS
    PMX110 (OPPO Find X10 Pro Max / MT6995 / ColorOS 17) 回锁链 —— 可执行版本 (Windows PowerShell 5.1+)
.DESCRIPTION
    把"纯状态解锁"的设备恢复到官方锁定 stock 状态（相当于官方 re-lock）：
      Phase A prep   : 检查设备/root，推送工具，生成本机 key 版模块
      Phase B backup : 备份当前 seccfg / region1 / boot-info（回锁后仍可再解锁）
      Phase C relock : 清 SWP → 写回原始锁定 seccfg(lock=1) →（有备份则）写回锁定 boot-info(lock=1)
      Phase D verify : 重启 → 等 green/locked → 校验 flash.locked=1 / verifiedbootstate=green / vbmeta.device_state=locked
    原理：
      * seccfg 恢复 lock=1（原厂合法 SEJ hash）；
      * KeyMint boot-info 恢复 lock=1（有备份时直接写回，否则 LK 在 L!=3 时会自动写 lock=1）；
      * preloader 自定义状态与 seccfg 不一致 → 走默认锁定策略（=原厂状态），
        LK 随即把 boot-info 写回 lock=1 → green + locked。
    注意：
      * 回锁后 data 可能无法解密，需要恢复模式格式化 data（脚本会提示）；
      * 回锁后如需再解锁，用 unlock_chain.bat（备份材料会保留在 unlock_work/relock_work）。
.PARAMETER Phase
    all|prep|backup|relock|verify（默认 all）
.PARAMETER SourceHeader
    指定原始锁定 seccfg 头文件（512B）。默认自动在 dumps/ 下查找 newboard_seccfg_hdr.bin。
    找不到时会写入"坏 hash 的 lock=1 诱饵头"，由设备自己重新初始化出合法锁定 seccfg。
.PARAMETER SkipModulePatch
    用预置的 ufs_swp3_newkey.ko，跳过自动替换 key。
.EXAMPLE
    .\relock_chain.bat
    .\relock_chain.bat -Phase verify
#>
[CmdletBinding()]
param(
    [string]$Adb = "adb",
    [string]$Serial = "",
    [ValidateSet("all","prep","backup","relock","verify")]
    [string]$Phase = "all",
    [string]$SourceHeader = "",
    [string]$RpmbKey = "",
    [switch]$SkipModulePatch,
    [switch]$NoAutoExtractKey,
    [switch]$Yes,
    [switch]$NoAutoRoot,
    [int]$WaitBootSec = 900,
    [int]$WaitRootSec = 600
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
$DumpsDir  = Join-Path $ScriptDir "dumps"
$WorkDir   = Join-Path $DumpsDir "relock_work"
$StateFile = Join-Path $WorkDir "relock_state.txt"
if (-not (Test-Path $WorkDir)) { New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null }
$script:AdbPrefix = @()
if ($Serial -ne "") { $script:AdbPrefix = @("-s", $Serial) }

# adb 路径解析：优先使用工具箱内置 platform-tools/adb.exe
if ($Adb -eq "adb") {
    foreach ($cand in @((Join-Path $ScriptDir "platform-tools\adb.exe"), (Join-Path $ScriptDir "tools\platform-tools\adb.exe"))) {
        if (Test-Path $cand) { $Adb = $cand; break }
    }
}


$ModuleOldKeyHex = "42f0638aac826b5ab53406fd48dd613cf8c2629145ac9052906c23a359cc64b6"

# ---------- 状态 ----------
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
function Log($m)  { Write-Host ("[relock] " + $m) -ForegroundColor Cyan }
function Ok($m)   { Write-Host ("[ok] " + $m) -ForegroundColor Green }
function Warn($m) { Write-Host ("[warn] " + $m) -ForegroundColor Yellow }
function Fail($m) { Write-Host ("[fail] " + $m) -ForegroundColor Red; throw $m }

# ---------- adb ----------
# 注意：本环境下原生 adb 命令向 stderr 输出会抛 RemoteException，所有调用必须 try/catch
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
function Check-Root {
    return ((AdbShell "su -c id") -match "uid=0")
}
function Assert-Root([int]$timeoutSec = 1800) {
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    $hinted = $false
    while ((Get-Date) -lt $deadline) {
        if (Check-Root) { return $true }
        if (-not $hinted) { Warn "当前仍没有 root。请运行 pcroot_chain.bat / pcroot301_chain.bat 注入（脚本会继续等待）..."; $hinted = $true }
        Start-Sleep -Seconds 3
    }
    return $false
}
function Push-File([string]$local, [string]$remote) {
    $r = Adb-Exec @("push", $local, $remote)
    if (-not $r.ok) { Fail ("adb push 失败: " + $local + " :: " + $r.text) }
}
function Ensure-Pushed([string]$local, [string]$remote) {
    for ($try = 1; $try -le 6; $try++) {
        try { Push-File $local $remote } catch { }
        $ls = AdbShell ("ls -l " + $remote)
        if ($ls -match "^-") { return $true }
        Start-Sleep -Seconds 3
    }
    Fail ("文件推送后设备上不存在: " + $remote)
}
function Pull-File([string]$remote, [string]$local) {
    $r = Adb-Exec @("pull", $remote, $local)
    return $r.ok
}
function Reboot-Device {
    $null = Adb-Exec @("reboot")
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

# ---------- 杂项 ----------
function Ensure-RootAuto {
    if (Check-Root) { return $true }
    if ($NoAutoRoot) { return $false }
    $k = ""
    try { $k = (AdbShell "uname -r").Trim() } catch { }
    $pcName = "pcroot_chain.ps1"
    if (-not $k) { for ($i = 0; $i -lt 5 -and -not $k; $i++) { try { $k = (AdbShell "uname -r").Trim() } catch { }; if (-not $k) { Start-Sleep -Seconds 2 } } }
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
        if (Check-Root) { return $true }
    }
    return $false
}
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
function Dump-Seccfg([string]$destLocal) {
    $sh = "#!/system/bin/sh`ndd if=/dev/block/by-name/seccfg of=/data/local/tmp/_sec.bin bs=1M count=8 2>/dev/null; ls -l /data/local/tmp/_sec.bin"
    $null = Su-Sh (Push-ShScript "dump_seccfg.sh" $sh)
    $null = Pull-File "/data/local/tmp/_sec.bin" $destLocal
    if (-not (Test-Path $destLocal)) { Fail "seccfg 备份失败" }
}
function Dump-Region1([string]$key, [string]$destLocal) {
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
    $null = Su-Sh (Push-ShScript "dump_region1.sh" $sh)
    $null = Pull-File "/data/local/tmp/r1_full.bin" $destLocal
    if (-not (Test-Path $destLocal)) { Fail "region1 备份失败" }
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
function Write-SeccfgHeader([byte[]]$header) {
    $path = Join-Path $WorkDir "seccfg_relock.bin"
    [System.IO.File]::WriteAllBytes($path, $header)
    Push-File $path "/data/local/tmp/seccfg_relock.bin"
    $sh = @"
#!/system/bin/sh
dd if=/data/local/tmp/seccfg_relock.bin of=/dev/block/by-name/seccfg bs=512 count=1 conv=fsync 2>&1
echo dd_rc=`$?
sync
dd if=/dev/block/by-name/seccfg of=/data/local/tmp/_sec_v.bin bs=512 count=1 2>/dev/null
sha256sum /data/local/tmp/_sec_v.bin /data/local/tmp/seccfg_relock.bin
"@
    return (Su-Sh (Push-ShScript "write_seccfg.sh" $sh))
}

# ---------- Phase A ----------
function Phase-Prep {
    Log "Phase A: 检查设备 / root / 工具 / 模块"
    if (-not (Wait-AdbDevice 30)) { Fail "adb 找不到设备" }
    $prop = Get-Prop "ro.build.display.id"
    Log ("设备: " + $prop + "  flash.locked=" + (Get-Prop "ro.boot.flash.locked") + "  verifiedbootstate=" + (Get-Prop "ro.boot.verifiedbootstate"))
    if ($prop -notmatch "17\.0\.(1\.204|2\.301)") { Warn ("固件不是 17.0.1.204 / 17.0.2.301（当前: " + $prop + "），模块/偏移可能不匹配，请确认") }
    if (-not (Ensure-RootAuto) -and -not (Assert-Root $WaitRootSec)) { Fail "回锁需要 root：请先运行 pcroot_chain.bat / pcroot301_chain.bat -Serial <序列号> 注入临时 root，再重新运行本脚本" }

    $null = Ensure-Pushed (Join-Path $BuildDir "rpmb_test.exe") "/data/local/tmp/rpmb_test"
    $null = AdbShell "chmod 755 /data/local/tmp/rpmb_test"

        $keyHex = $RpmbKey
    if (-not $keyHex) { $keyHex = Get-StateVal "RpmbKey" "" }
    if (-not $keyHex) {
        # 尝试从 unlock_work 继承 key
        $uk = Join-Path $DumpsDir "unlock_work\unlock_state.txt"
        if (Test-Path $uk) {
            foreach ($line in (Get-Content $uk)) {
                if ($line -match "^RpmbKey=(.+)$") { $keyHex = $Matches[1] }
            }
        }
    }
    if (-not $keyHex -and -not $NoAutoExtractKey) {
        Log "未找到缓存 RPMB key，自动加载 FFA 模块提取 ..."
        $ffa = Join-Path $BuildDir "ffa_nover.ko"
        if (-not (Test-Path $ffa)) { Fail ("缺少 key 提取模块: " + $ffa) }
        $null = Ensure-Pushed $ffa "/data/local/tmp/ffa3.ko"
        $sh = @"
#!/system/bin/sh
insmod /data/local/tmp/ffa3.ko 2>/dev/null
sleep 1
dmesg | grep -F "ffa_frag_poc:" | tail -20
rmmod ffa_v10_frag_oob 2>/dev/null
"@
        $out = Su-Sh (Push-ShScript "get_rpmb_key.sh" $sh)
        $m = [regex]::Match($out, "recovered_rpmb_key=([0-9a-fA-F]{64})")
        if (-not $m.Success) { Fail ("自动提取 RPMB key 失败，输出: " + $out) }
        $keyHex = $m.Groups[1].Value.ToLower()
        Ok ("自动提取 RPMB key = " + $keyHex)
    }
    if (-not $keyHex) { Fail "缺少 RPMB key：自动提取失败或被 -NoAutoExtractKey 关闭，可用 -RpmbKey 传入" }
    $script:State["RpmbKey"] = $keyHex
    Save-State
    Ok ("RPMB key: " + $keyHex)

    if (-not $SkipModulePatch) {
        $src = Join-Path $BuildDir "ufs_swp3_nover.ko"
        if (-not (Test-Path $src)) { Fail "缺少模块: $src" }
        $bytes = [System.IO.File]::ReadAllBytes($src)
        $old = HexToBytes $ModuleOldKeyHex
        $new = HexToBytes $keyHex
        $idx = -1
        for ($i = 0; $i -le $bytes.Length - $old.Length; $i++) {
            $found = $true
            for ($j = 0; $j -lt $old.Length; $j++) { if ($bytes[$i+$j] -ne $old[$j]) { $found = $false; break } }
            if ($found) { $idx = $i; break }
        }
        if ($idx -lt 0) { Fail "模块中未找到旧 RPMB key" }
        [Array]::Copy($new, 0, $bytes, $idx, $new.Length)
        $dst = Join-Path $WorkDir "ufs_swp3_nover.ko"
        [System.IO.File]::WriteAllBytes($dst, $bytes)
        $null = Ensure-Pushed $dst "/data/local/tmp/ufs_swp3_nover.ko"
        Ok "已生成本机 key 版 ufs_swp3_nover.ko"
    } else {
        $src = Join-Path $BuildDir "ufs_swp3_newkey.ko"
        if (Test-Path $src) { $null = Ensure-Pushed $src "/data/local/tmp/ufs_swp3_nover.ko"; Ok "已推送预置 SWP 模块" }
        else { Warn "缺少预置模块 ufs_swp3_newkey.ko" }
    }
    Save-State
    Ok "Phase A 完成"
}

# ---------- Phase B ----------
function Phase-Backup {
    Log "Phase B: 备份当前（解锁态）seccfg / region1 / boot-info"
    if (-not (Ensure-RootAuto) -and -not (Assert-Root $WaitRootSec)) { Fail "备份需要 root：请先运行 pcroot_chain.bat / pcroot301_chain.bat -Serial <序列号> 注入临时 root" }
    $key = Get-StateVal "RpmbKey" ""
    if (-not $key) { Fail "缺少 RPMB key" }

    $secCur = Join-Path $WorkDir "seccfg_unlocked_current.bin"
    if (-not (Test-Path $secCur)) { Log "备份当前 seccfg ..."; Dump-Seccfg $secCur; Ok ("备份: " + $secCur) }
    $r1 = Join-Path $WorkDir "region1_unlocked_current.bin"
    if (-not (Test-Path $r1)) { Log "备份当前 region1 ..."; Dump-Region1 $key $r1; Ok ("备份: " + $r1) }
    $bi = Join-Path $WorkDir "bootinfo_unlocked_current.bin"
    if (-not (Test-Path $bi)) {
        $null = Read-BootInfo $key
        $null = Pull-File "/data/local/tmp/_bi_read.bin" $bi
        if (Test-Path $bi) { Ok ("备份: " + $bi) }
    }
    Save-State
    Ok "Phase B 完成"
}

# ---------- Phase C ----------
function Phase-Relock {
    Log "Phase C: 写回锁定 seccfg → 重启（LK 会自动写 boot-info lock=1）"
    if (-not (Ensure-RootAuto) -and -not (Assert-Root $WaitRootSec)) { Fail "回锁需要 root：请先运行 pcroot_chain.bat / pcroot301_chain.bat -Serial <序列号> -MaxStage chain 注入临时 root，再重新运行本脚本" }

    # 若已经锁定则跳过
    if ((Get-Prop "ro.boot.flash.locked") -eq "1" -and (Get-Prop "ro.boot.verifiedbootstate") -eq "green") {
        Ok "设备已经是锁定状态（locked/green），无需回锁"
        return
    }

    # 选择锁定 seccfg 头（支持从解锁前备份 seccfg_full.bin 自动取头）
    $hdrPath = $SourceHeader
    if (-not $hdrPath) {
        foreach ($cand in @(
            (Join-Path $DumpsDir "newboard_seccfg_hdr.bin"),
            (Join-Path $DumpsDir "unlock_work\seccfg_locked_original.bin"),
            (Join-Path $DumpsDir "unlock_work\seccfg_full.bin"),
            (Join-Path $DumpsDir "newboard_seccfg_full.bin"),
            (Join-Path $DumpsDir "seccfg_full.bin")
        )) {
            if (Test-Path $cand) { $hdrPath = $cand; break }
        }
    }
    if ($hdrPath -and (Test-Path $hdrPath)) {
        $raw = [System.IO.File]::ReadAllBytes($hdrPath)
        if ($raw.Length -lt 512) { Fail ("seccfg 头文件长度异常: " + $raw.Length) }
        $hdr = New-Object byte[] 512
        [Array]::Copy($raw, 0, $hdr, 0, 512)
        $magic = [BitConverter]::ToUInt32($hdr, 0)
        $lock = [BitConverter]::ToUInt32($hdr, 0x0C)
        if ($magic -ne 0x4D4D4D4D) {
            Warn ("备份文件 " + $hdrPath + " seccfg magic 不正确，改用诱饵头")
            $hdr = $null
        } elseif ($lock -ne 1) {
            Warn ("备份 seccfg 头 lock_state=" + $lock + "（不是 1），继续按原样写回")
        }
        if ($hdr) {
            if ($raw.Length -gt 512) { Ok ("从备份自动取锁定 seccfg 头: " + $hdrPath + "（前 512B）") }
            else { Ok ("使用备份的锁定 seccfg 头: " + $hdrPath) }
        }
    } else { $hdr = $null }
    if (-not $hdr) {
        Warn "未找到原始锁定 seccfg 头，使用『坏 hash 的 lock=1 诱饵头』，由设备启动时自动初始化为合法锁定 seccfg"
        $hdr = New-Object byte[] 512
        [BitConverter]::GetBytes([uint32]0x4D4D4D4D).CopyTo($hdr, 0)
        [BitConverter]::GetBytes([uint32]4).CopyTo($hdr, 4)
        [BitConverter]::GetBytes([uint32]0x3C).CopyTo($hdr, 8)
        [BitConverter]::GetBytes([uint32]1).CopyTo($hdr, 0x0C)   # lock_state=1
        [BitConverter]::GetBytes([uint32]0x45454545).CopyTo($hdr, 0x18)
        # 0x1C..0x3B 保持 0 → 校验失败 → 设备自动初始化
    }

    # 1) 清 SWP
    Log "C1: 清 UFS SWP"
    $out = Load-Module "/data/local/tmp/ufs_swp3_nover.ko" "p3:"
    if ($out -notmatch "p3:") { Warn ("SWP 模块输出异常: " + $out) }

    # 2)（可选）写回锁定 boot-info 记录——有原始备份时更稳
    $key = Get-StateVal "RpmbKey" ""
    $biBackup = Join-Path $DumpsDir "newboard_rpmb_region1_backup_20261207_230757.bin"
    if ($key -and (Test-Path $biBackup)) {
        $raw = [System.IO.File]::ReadAllBytes($biBackup)
        if ($raw.Length -ge 0x1E000) {
            $rec = New-Object byte[] 1024
            [Array]::Copy($raw, 0x1DC00, $rec, 0, 1024)
            # 校验记录（SHA256 前 0x3E0）
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $h = $sha.ComputeHash([byte[]]($rec[0..0x3DF])) } finally { $sha.Dispose() }
            $stored = New-Object byte[] 32
            [Array]::Copy($rec, 0x3E0, $stored, 0, 32)
            if ((Get-Sha256Hex $h) -eq (Get-Sha256Hex $stored) -and ([BitConverter]::ToUInt32($rec, 0x0C) -eq 1)) {
                $null = Write-BootInfo $key $rec
                Ok "C2: 已写回原始锁定 boot-info 记录（lock=1）"
            } else {
                Warn "C2: 备份的 boot-info 记录校验不通过，跳过（LK 会在启动时自动写 lock=1）"
            }
        }
    } else {
        Log "C2: 无 boot-info 备份，跳过（LK 启动时会自动写 lock=1）"
    }

    # 3) 写锁定 seccfg
    Log "C3: 写锁定 seccfg"
    $out = Write-SeccfgHeader $hdr
    if ($out -notmatch (Get-Sha256Hex $hdr)) { Warn ("seccfg 回读哈希未匹配: " + $out) } else { Ok "seccfg 写入并校验通过" }

    $script:State["RelockSeccfgSha"] = Get-Sha256Hex $hdr
    Save-State
    Write-Host ""
    Write-Host "【即将发生的步骤】" -ForegroundColor Red
    Write-Host " 1) 手机会自动重启（数据无法解密属正常），随后进入恢复模式。"
    Write-Host " 2) 请在恢复模式中手动选择「格式化数据分区 / 清除数据」（全部数据将丢失）。"
    Write-Host ""
    Log "Phase C 完成，10 秒后自动重启..."
    Start-Sleep -Seconds 10
    Reboot-Device
    Ok "已发送重启；等待锁定启动 ..."
}

# ---------- Phase D ----------
function Phase-Verify {
    Log "Phase D: 校验回锁状态"
    if (-not (Wait-AdbDevice 120)) {
        Warn "2 分钟内未见 adb。常见原因："
        Warn "  1) 手机停在恢复模式/数据无法解密 → 请在手机上选择『格式化数据分区』；"
        Warn "  2) 已格式化并开机，但 USB 调试被重置关闭 → 请到 设置→关于本机 连点「版本号」7 次开启"
        Warn "     开发者选项 → 打开 USB 调试，并在手机上允许电脑调试授权；"
        Warn "  3) USB 线/驱动问题 → 换线或重插。脚本会继续等待，操作完无需重跑。"
    }
    Log "等待系统开机完成（恢复模式请先格式化 data）..."
    $deadline = (Get-Date).AddSeconds($WaitBootSec)
    $lastNote = (Get-Date).AddSeconds(-30)
    while ((Get-Date) -lt $deadline) {
        if ((Get-Prop "sys.boot_completed") -eq "1") { break }
        if (((Get-Date) - $lastNote).TotalSeconds -ge 20) {
            $lastNote = Get-Date
            $devs = @(& $Adb @($script:AdbPrefix + @("devices")) 2>$null | Where-Object { $_ -match "\tdevice" }).Count
            if ($devs -eq 0) { Log "等待中: 未检测到 adb 设备（若已格式化并开机，请重新开启 开发者选项→USB调试 并允许电脑授权；若在恢复模式请格式化 data）" }
            else { Log ("等待中: 已检测到 " + $devs + " 台 adb 设备，等待 boot_completed=1 ...") }
        }
        Start-Sleep -Seconds 5
    }
    if ((Get-Prop "sys.boot_completed") -ne "1") {
        Warn "系统未 boot_completed=1。若在恢复模式请先格式化 data；开机后请重新开启 开发者选项→USB调试 并允许电脑授权，再执行: relock_chain.bat -Phase verify"
        return $false
    }
    $locked = Get-Prop "ro.boot.flash.locked"
    $vbs = Get-Prop "ro.boot.verifiedbootstate"
    $vbmeta = Get-Prop "ro.boot.vbmeta.device_state"
    Log ("flash.locked=" + $locked + "  verifiedbootstate=" + $vbs + "  vbmeta.device_state=" + $vbmeta)
    if ($locked -eq "1" -and $vbs -eq "green" -and $vbmeta -eq "locked") {
        Ok "回锁成功！设备已回到官方锁定状态"
        $script:State["Verified"] = "1"
        Save-State
        Log "再重启一次确认状态保持（约 1-3 分钟）..."
        Reboot-Device
        if (-not (Wait-BootCompleted $WaitBootSec)) { Warn "第二次重启后未完成开机"; return $false }
        $locked2 = Get-Prop "ro.boot.flash.locked"
        $vbs2 = Get-Prop "ro.boot.verifiedbootstate"
        Log ("第二次校验: flash.locked=" + $locked2 + " verifiedbootstate=" + $vbs2)
        if ($locked2 -eq "1" -and $vbs2 -eq "green") { Ok "锁定状态稳定保持" } else { Warn "第二次重启后状态异常" }
        return $true
    }
    Warn "未达到锁定状态。请检查 Phase C 输出；可重跑 -Phase relock 再试。"
    return $false
}

# ---------- main ----------
Log ("工作目录: " + $WorkDir)
Log ("阶段: " + $Phase)
if (($Phase -eq "all" -or $Phase -eq "relock") -and -not $Yes) {
    $sentence = "我已知回锁前需自行恢复原版镜像并还原修补状态（如有），回锁需格式化 data 且数据全部丢失。同意免责，自愿回锁。"
    Write-Host ""
    Write-Host "【重要】如曾刷入永久 root 或修改过 vbmeta/镜像，请先自行刷回原版并还原修补状态；本工具不做镜像校验。" -ForegroundColor Yellow
    Write-Host "如确认继续，请完整输入以下中文语句后回车；输入不一致将退出。" -ForegroundColor Yellow
    Write-Host ("  " + $sentence) -ForegroundColor Cyan
    Write-Host "请输入: " -NoNewline
    $ans = Read-Host
    if ($ans.Trim() -ne $sentence) { Warn "输入不一致，已取消回锁"; exit 1 }
    Ok "已确认，开始回锁"
}
try {
    switch ($Phase) {
        "prep"   { Phase-Prep }
        "backup" { Phase-Backup }
        "relock" { Phase-Relock }
        "verify" { $null = Phase-Verify }
        "all" {
            Phase-Prep
            Phase-Backup
            Phase-Relock
            $null = Phase-Verify
        }
    }
} catch {
    Fail $_.Exception.Message
}

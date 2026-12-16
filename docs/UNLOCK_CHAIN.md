# PMX110 不刷 lk 解锁链（已验证成功，2026-12-07）

> 本文件把"纯状态解锁"的完整链路写成可执行顺序。**已在 OPPO Find X10 Pro Max（PMX110 / MT6995 / ColorOS 17 17.0.1.204）上实测成功**：
> Orange State、`ro.boot.flash.locked=0`、`ro.boot.verifiedbootstate=orange`、重启后保持。
> 全程不改 lk / super / misc / boot 链分区。

---

## 链总览

```
[0] 前置：设备 locked stock、root（KSU LKM）、工具与备份就绪
        │
[1] 提取 RPMB key（FFA 漏洞模块）
        │
[2] 取 seccfg 解锁态 SEJ hash（诱饵 seccfg → 启动日志预言机）
        │   ├─ 2a 清 UFS SWP
        │   └─ 2b 写诱饵 → 重启 → 读 /proc/pl_lk → 提取 cipher
        │
[3] 写三条持久状态
        │   ├─ 3a RPMB region1 block0 自定义锁状态记录（SECR, lock=3）
        │   ├─ 3b RPMB KeyMint boot-info（block 0x1DC, lock=0 + SHA256）
        │   └─ 3c seccfg（lock=3 + 合法 SEJ hash）   ← 与 3a/3b 同一次开机内完成
        │
[4] 重启 → Orange State（解锁成立）
        │
[5] 恢复模式 → 格式化 data → 重启 → 进入系统
        │
[6] 校验：flash.locked=0 / verifiedbootstate=orange / vbmeta.device_state=unlocked
        └─ 再重启一次确认保持
```

---

## 0. 前置条件

| 项 | 要求 | 检查命令 |
|---|---|---|
| 设备 | PMX110，ColorOS 17 `17.0.1.204`，locked stock | `adb shell getprop ro.boot.flash.locked`（=1） |
| root | KSU LKM 已注入（每次重启后需重新注入） | `adb shell su -c id`（uid=0, u:r:ksu:s0） |
| 内核 | `6.18.21-android17-5-g7fcbffcad3e1-...`（模块按此编译） | `adb shell uname -r` |
| 工具文件（推送到 `/data/local/tmp/`） | `rpmb_test`（/dev/rpmb0 读写工具）、`ffa_nover.ko`（提 key）、`ufs_swp3_newkey.ko`（清 SWP）、`ufs_rec3_newkey.ko`（raw SCSI 写 region1）、脚本 `read_bi*.sh` 等 | 见 §工具 |
| 备份（PC：`bl_route/dumps/`） | `newboard_seccfg_full.bin`、`newboard_rpmb_region1_backup_*.bin`、`newboard_seccfg_hdr.bin` | 见 §产物哈希 |

> **注意**：本链所有"写"操作都在 root 下执行；任何一次重启后 root 会掉，需重新注入。

---

## 1. 提取 RPMB region1 key

```sh
adb push build/ffa_nover.ko /data/local/tmp/ffa3.ko
adb shell "su -c 'insmod /data/local/tmp/ffa3.ko'"
adb shell "su -c 'dmesg | grep -F ffa_frag_poc:'" | tail
# 提取其中：recovered_rpmb_key=xxxxxxxx...
adb shell "su -c 'rmmod ffa_v10_frag_oob 2>/dev/null; true'"
```

**期望**：dmesg 出现 `recovered_rpmb_key=<64 hex>`；用该 key 读 RPMB region1 block0（`rpmb_test 4 <key> 0 256 out.bin`）→ `rc=0` 即 key 正确。
> 本机实测 key：`c8d5d52de7327238ed4a0c3e40ad3ed85730347bf32f3ac3545caf31265f4d07`

---

## 2. 取 seccfg 解锁态（lock=3）的合法 SEJ hash

### 2a. 清 UFS SWP 写保护（写 seccfg 前必须）
```sh
# 把 build/ufs_swp3_newkey.ko 里的旧 RPMB key 替换为本机 key 后推送
adb push build/ufs_swp3_newkey.ko /data/local/tmp/
adb shell "su -c 'insmod /data/local/tmp/ufs_swp3_newkey.ko'"
adb shell "su -c 'dmesg | grep -a p3:' | tail"
# 验证 seccfg 可写：同内容回写应无 fsync error
adb shell "su -c 'dd if=/data/local/tmp/seccfg_hdr.bin of=/dev/block/by-name/seccfg bs=512 count=1 conv=fsync'"
```

### 2b. 写诱饵 seccfg 并重启，拿 SEJ cipher
诱饵内容（512B 头）：
```
offset 0x00: 4D 4D 4D 4D   magic "MMMM"
0x04: 04 00 00 00           ver=4
0x08: 3C 00 00 00           size=0x3C
0x0C: 03 00 00 00           lock_state=3
0x10: 0                      dm_verity_state
0x14: 0                      sboot_runtime
0x18: 45 45 45 45            endflag
0x1C..0x3B: 00（无效 hash）
0x3C 起: 0
```
```sh
adb push decoy_seccfg_lock3.bin /data/local/tmp/
adb shell "su -c 'dd if=/data/local/tmp/decoy_seccfg_lock3.bin of=/dev/block/by-name/seccfg bs=512 count=1 conv=fsync'"
adb reboot
# 等设备启动（约 1-3 分钟）
adb shell "cat /proc/pl_lk > /data/local/tmp/pl_lk_decoy.log"   # shell 可读
adb pull /data/local/tmp/pl_lk_decoy.log
```
在日志中找到：
```
[SEC_CFG] seccfg hw hash.
 <32 字节 hex>            ← 应等于 SHA256(诱饵头前 0x1C 字节)
[SEC_CFG] seccfg sej cipher
 <32 字节 hex>            ← 这就是该 header 的合法 SEJ hash（cipher）
```
**期望**：`hw hash` 与本地计算的 `SHA256(header[0:0x1C])` 一致；`sej cipher` 即合法 hash。

> 本机实测：hw hash = `47f70ff4018e93cf825cd099f474b7913352f8630c6247ee7ca7a61670454929` == SHA256(诱饵头)；
> sej cipher = `f5264bc621376d772a75ee22b06546e3de6f093f02f8ba4864c071f6600a2d61`。

### 2c. 组装解锁 seccfg
同诱饵头，但把 `0x1C..0x3B` 换成上一步的 `sej cipher`，得到 `newboard_seccfg_unlock.bin`
（sha256 `153a268ddc419fc79dd38fc346ef1adfd6b24865e5819c41bbbc3e3064d21662`）。

---

## 3. 写三条持久状态（**必须在同一次开机内全部完成，然后立即重启**）

### 3a. RPMB region1 block0：自定义锁状态记录（SECR, lock=3）
用打上新 key 的 `ufs_rec3_newkey.ko`（它内部通过 raw SCSI spec=0x0101 写 region1 block0）：
```sh
adb push build/ufs_rec3_newkey.ko /data/local/tmp/
adb shell "su -c 'insmod /data/local/tmp/ufs_rec3_newkey.ko'"
adb shell "su -c 'dmesg | grep -a rec3:' | tail"
```
记录格式（256B）：
```
+0x00: u32 0x52534543 (magic "SECR", LE)
+0x04: u8  0
+0x08: u32 3            (lock_state)
+0xFC: u32 0x43455352   (end magic "RSEC", LE)
其余 0
```
（本机产物 `newboard_rpmb_custom_lock3.bin`，sha256 `d90141ce2dd5479bc9ac15aed7618343f6972efcea64bb503f8695b5329c9805`）

### 3b. RPMB KeyMint boot-info：lock=0 + SHA256
先读当前 4 个块（476 = 0x1DC）：
```sh
# read_bi4.sh: for i in 476..479: rpmb_test 4 <key> $i 256 p.bin; cat >> out
adb shell "su -c 'sh /data/local/tmp/read_bi4.sh'"
adb pull /data/local/tmp/bi_now.bin
```
本地改：`+0x0C = 0`，并重算 `SHA256(前 0x3E0)` 写入 `+0x3E0`；
再用 `rpmb_test 3 <key> <block> 256 <hex>` 写回 4 个块，读回校验。
（本机产物 `newboard_bi_lock0_v2.bin`，sha256 `bdbaf91de36a4271e3a0974c7de233e43e9e8c97c97d6fae2697a0181090e13a`）

### 3c. seccfg：写入解锁头（lock=3 + 合法 hash）
```sh
# 若 2a 之后重启过，SWP 会被 preloader 重新加上 → 先重新 insmod ufs_swp3_newkey.ko
adb shell "su -c 'insmod /data/local/tmp/ufs_swp3_newkey.ko'"
adb shell "su -c 'dd if=/data/local/tmp/newboard_seccfg_unlock.bin of=/dev/block/by-name/seccfg bs=512 count=1 conv=fsync'"
adb shell "su -c 'dd if=/dev/block/by-name/seccfg of=/data/local/tmp/sec_v.bin bs=512 count=1; sha256sum /data/local/tmp/sec_v.bin'"
# 应与 newboard_seccfg_unlock.bin 的 sha256 一致
```

**顺序要求**：3a → 3b → 3c → 立即重启（中间不要重启，否则 LK 会把 boot-info 改回 lock=1）。

---

## 4. 重启 → 解锁成立

```sh
adb reboot
```
**期望**：屏幕出现 Orange State：
```
Your device has been unlocked and can't be trusted
Your device will boot in 5 seconds
```
此时 bootloader 已解锁（但在未格式化 data 前，可能进不了系统 / 进 fastbootd / 恢复模式——属正常）。

---

## 5. 恢复模式格式化 data → 进系统
在恢复模式里选 **格式化数据分区 / 清除数据** → 完成后 **重启**。
首次开机等 5–10 分钟；出现 Orange State 5 秒后进入系统。

---

## 6. 校验与保持

```sh
adb shell getprop ro.boot.flash.locked         # 期望 0
adb shell getprop ro.boot.verifiedbootstate    # 期望 orange
adb shell getprop ro.boot.vbmeta.device_state  # 期望 unlocked
```
再 `adb reboot` 一次重复校验 → 状态应稳定保持。

**保持条件（重要）**：
- 不要恢复/改写 seccfg 为锁定值；
- 不要恢复 RPMB 两处记录为锁定值；
- OTA 升级有再次锁定/改状态风险，建议先关自动更新；
- 每次重启后 root 需重新注入（KSU）。

---

## 回滚链（恢复锁定 stock 状态，若需要）

1. root 后清 SWP → 写回 `newboard_seccfg_hdr.bin`（原锁定头，合法 hash）到 seccfg；
2. 写 RPMB boot-info lock=1 记录（原始备份中 block 0x1DC 记录）；
3. region1 block0 恢复原始空记录（或写 SECR lock=1）；
4. 重启 → 设备回到 locked/green（data 可能需再格式化一次）；
5. 之后如需再解锁，重新走本链。

---

## 产物与哈希（PC `bl_route/dumps/`）

| 文件 | 大小 | sha256 |
|---|---|---|
| `newboard_rpmb_region1_backup_20261207_230757.bin` | 131072 | `be09cf6041da65d6a101c89fbcdf59693d989d3495136d4bf34ccedfb45bcbcb` |
| `newboard_seccfg_full.bin` | 8388608 | `3c5cb5d94c462d9d6b231cc83560c8ac5ad801f416a260ca109bae7cacf59e04` |
| `newboard_seccfg_hdr.bin` | 512 | `ffe8b93bbf980f65930a8083f47566a677bc3f99eb04148c04c5bb08a0e86b7a` |
| `newboard_seccfg_unlock.bin` | 512 | `153a268ddc419fc79dd38fc346ef1adfd6b24865e5819c41bbbc3e3064d21662` |
| `newboard_rpmb_custom_lock3.bin` | 256 | `d90141ce2dd5479bc9ac15aed7618343f6972efcea64bb503f8695b5329c9805` |
| `newboard_bi_lock0_v2.bin` | 1024 | `bdbaf91de36a4271e3a0974c7de233e43e9e8c97c97d6fae2697a0181090e13a` |
| `decoy_seccfg_lock3.bin` | 512 | `1f37a4c7bb05c84e67a3826c9c9e2868f97229b96191bea8665c8787b6f87510` |

工具：
- `build/ffa_nover.ko`（提 RPMB key）
- `build/ufs_swp3_newkey.ko`（清 SWP；旧 key 已替换为本机 key）
- `build/ufs_rec3_newkey.ko`（raw SCSI 写 region1 block0 SECR 记录；旧 key 已替换）
- `build/rpmb_test.exe`（设备端 `/dev/rpmb0` 读写工具，push 为 `rpmb_test`）

RPMB region1 key（本机固定）：`c8d5d52de7327238ed4a0c3e40ad3ed85730347bf32f3ac3545caf31265f4d07`

---

## 踩坑记录（避免重蹈覆辙）

1. **RPMB 有两个不同区域**：
   - `/dev/rpmb0` 工具访问的区域里有 **KeyMint boot-info（block 0x1DC）**；
   - preloader 的"自定义锁状态"读的是 **另一个 region1 block0**，必须用 **raw SCSI**（`ufs_rec3`，spec=0x0101）写入，用 `/dev/rpmb0` 工具写是无效的。
2. seccfg 每次重启后 SWP 写保护会被 preloader 重新加上 → **写 seccfg 前必须重新清 SWP**。
3. 诱饵 seccfg 会导致设备自动把 seccfg 初始化回 lock=1（属正常自修复），并打印我们需要的 `hw hash`/`sej cipher`。
4. 写入顺序必须是 3a→3b→3c 后立刻重启，否则 LK 会把 boot-info 改回 lock=1。

---

## 可执行版本（推荐）

本链已写成 **Windows PowerShell 5.1+ 可执行脚本**：

- l_route\unlock_chain.ps1 —— 主程序
- l_route\unlock_chain.bat —— 双击/命令行启动器（自动选择 pwsh 或 Windows PowerShell）

### 用法

``bat
cd /d "C:\Users\ROG\Downloads\OPPO root\bl_route"
unlock_chain.bat                  :: 完整链（prep→backup→oracle→write→verify）
unlock_chain.bat -Phase verify    :: 只校验
unlock_chain.bat -Phase prep      :: 只准备（推工具/提 key/生成模块）
unlock_chain.bat -RpmbKey c8d5... :: 直接提供 RPMB key，跳过提取
unlock_chain.bat -SkipModulePatch :: 用预置的 *_newkey.ko 模块
``

### 特性

- **分阶段 + 断点续跑**：SEJ cipher、RPMB key 等结果缓存在 l_route\dumps\unlock_work\unlock_state.txt，重跑不会重复做已完成阶段；
- **自动等待 root**：每个重启阶段后会等待你重新注入 KSU（最多 10 分钟）；
- **先备份后写入**：backup 阶段失败会直接停止，不往下写；
- **自动解析 SEJ 预言机**：从 /proc/pl_lk 抓 seccfg hw hash / seccfg sej cipher，并校验 SHA256；
- 写入后自动回读校验 boot-info / seccfg 哈希；
- 解锁后若进不了系统，脚本会提示你在恢复模式手动格式化 data，之后用 -Phase verify 续跑。

### 实测记录

- -Phase verify 已在真机（已解锁状态）跑通：两次重启 + 属性校验全部通过；
- 其余阶段（prep/backup/oracle/write）为按已验证的手工流程封装，建议先在已解锁状态跑 -Phase prep 和 -Phase backup 验证（无风险，只读+推工具），再在需要恢复锁定/重刷后执行完整链。

---

## 作者 / 致谢 / 免责声明

- **作者**：Kgb玉米 / Kozmiztar
- **致谢**：RPMB key 提取基于开源项目 **mtk-rpmb-extractor**
  （https://github.com/x-spy/mtk-rpmb-extractor ，酷安 @fl_starry）

> **免责声明**
> 1. 本工具仅供个人设备学习/研究使用，禁止用于商业用途、倒卖或非法用途。
> 2. 解锁会清空手机全部数据（需格式化 data），操作前请自行备份；作者不对数据丢失、
>    设备损坏、变砖、失去保修或任何直接/间接损失承担责任。
> 3. 本工具仅解锁 bootloader 状态，不刷写任何镜像；root 管理器（KernelSU 等）
>    需用户自行配置，与本工具无关。
> 4. 使用本工具即表示你已阅读并同意上述条款，风险自负。

## 脚本内置的自动化/提示（2026-12-16 更新，v1.3）

1. **开头横幅**：作者、致谢、数据丢失警告、免责声明；
2. **强制确认**：必须完整输入中文确认语句才会继续（解锁 all/oracle/write、回锁 all/relock）；
3. **自动注入临时 Root**：需要 root 的阶段自动调用 pcroot_chain（17.0.1.x）或 pcroot301_chain（17.0.2.301）；
   不安装 KozRoot App、不需要无线调试配对；如需手动准备 root 可用 -NoAutoRoot 关闭自动注入；
4. **换设备缓存自动清理**：按设备序列号绑定缓存，换机器自动把旧 unlock_work 移到
   .old.<时间戳> 并重新开始（也可 -ForceNewDevice 强制清空重跑）；
5. **重启前强提示**：手机会连续重启两次并进入恢复模式，必须手动格式化 data，
   全部数据将丢失（不可恢复）；
6. **载荷校验 + 回锁声明**：payload\SHA256SUMS.txt 每次运行自动校验；回锁需输入完整中文声明句
   （自行恢复原版镜像/还原修补状态），工具不做镜像校验。

新增参数：-NoAutoRoot、-ForceNewDevice、-WaitRootSec <秒>、-Serial <序列号>；回锁另有 -Yes。

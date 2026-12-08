# ✅ 不刷 lk 解锁成功记录（2026-12-07，新主板 / 售后返回机）

## 结果
设备重启后出现 **Orange State**：
```
Orange State
Your device has been unlocked and can't be trusted
Your device will boot in 5 seconds
```
（= `verifiedbootstate=orange`，bootloader 已解锁）
随后设备重启两次并进入 fastbootd（正常流程中的一次状态写入/重启）。

**全程没有修改 `lk` 分区、没有改 `super`/`misc`/boot 链。**

## 技术原理（与之前分析完全对上）
LK 的 `mt_boot_init` 逻辑：
- seclib 自定义锁状态 L==3 时，读 KeyMint boot-info（RPMB 里的 0x400 记录）：
  - 记录 lock_state==1 → 回锁并重启；
  - 记录 lock_state==0 → 不回锁，并自己写入 lock=0 → 稳定解锁。
- L!=3 时会把 boot-info 写回 lock=1。

因此只需在**一次启动前**同时满足：
1. seccfg 的 lock_state=3（带合法 SEJ hash）；
2. RPMB region1 block0 的"自定义锁状态记录"=3（magic `52534543`、version 0、lock_state=3、end magic `43455352`）；
3. KeyMint boot-info 记录（0x400，`+0x0C`=lock_state）改为 0 并重算 `SHA256(前0x3E0)`。

## 本次实际写入（新主板）
| 项 | 位置 | 值 | 工具 |
|---|---|---|---|
| seccfg | 分区前 512B | lock_state=3 + SEJ hash `f5264bc6…2d61`（由设备日志预言机取得） | dd（先清 UFS SWP） |
| 自定义锁状态记录 | **RPMB region1 block0** | SECR 记录，lock=3 | 打上新 key 的 `ufs_rec3_newkey.ko`（raw SCSI，spec 0x0101） |
| KeyMint boot-info | 另一 RPMB 存储区的 block 0x1DC（0x400B） | `+0x0C`=0 + SHA256 重算 | `/dev/rpmb0` ioctl 工具 `rpmb_test`（cmd 3/4，带新 key） |

### 关键踩坑（已解决）
- 一开始把两者当成同一个 RPMB 区域：`rpmb_test`（/dev/rpmb0 ioctl）访问的区域里既有 KeyMint boot-info（block 0x1DC），写 block0 后在工具里能读回；
  但 **preloader 的"自定义锁状态"读取的是另一个 region（region1 block0）**，所以第一次只改工具区域 → preloader 仍报 `Get wrong info from rpmb`。
- 用打上新 key 的 `ufs_rec3_newkey.ko`（原生 SCSI 帧）写 region1 block0 后，preloader 才认可；
- SEJ hash 通过"诱饵 seccfg + 启动日志"预言机取得：
  `[SEC_CFG] seccfg hw hash` / `[SEC_CFG] seccfg sej cipher` 直接打印出来。

## 当前状态与后续
- **已确认最终状态（重启后保持）**：
  ```
  ro.boot.flash.locked      = 0
  ro.boot.verifiedbootstate = orange
  ro.boot.vbmeta.device_state = unlocked
  ```
  重启一次后再次确认，状态稳定保持。
- 解锁状态应可长期保持：seccfg=3 + RPMB 两处记录（region1 自定义记录=3、KeyMint boot-info lock=0），
  LK 每次启动写 lock=0，不再回锁；
- **不要**把 seccfg/RPMB 恢复成锁定值（会触发回锁）；
- 每次重启后 root（KSU LKM）需要重新注入；
- 设备当前在 Android 系统内；fastbootd 可通过 `adb reboot fastboot` 进入（fastbootd 支持逻辑分区刷写）。

## 关键产物与哈希（备份）
| 文件 | 大小 | sha256 | 用途 |
|---|---|---|---|
| `newboard_rpmb_region1_backup_20261207_230757.bin` | 131072 | `be09cf6041da65d6a101c89fbcdf59693d989d3495136d4bf34ccedfb45bcbcb` | region1 原始全量备份 |
| `newboard_seccfg_full.bin` | 8388608 | `3c5cb5d94c462d9d6b231cc83560c8ac5ad801f416a260ca109bae7cacf59e04` | seccfg 原始全量备份 |
| `newboard_seccfg_hdr.bin` | 512 | `ffe8b93bbf980f65930a8083f47566a677bc3f99eb04148c04c5bb08a0e86b7a` | 原锁定态 seccfg 头 |
| `newboard_seccfg_unlock.bin` | 512 | `153a268ddc419fc79dd38fc346ef1adfd6b24865e5819c41bbbc3e3064d21662` | 写入的解锁 seccfg（lock=3 + 合法 SEJ hash） |
| `newboard_rpmb_custom_lock3.bin` | 256 | `d90141ce2dd5479bc9ac15aed7618343f6972efcea64bb503f8695b5329c9805` | region1 block0 自定义锁状态记录（SECR, lock=3） |
| `newboard_bi_lock0_v2.bin` | 1024 | `bdbaf91de36a4271e3a0974c7de233e43e9e8c97c97d6fae2697a0181090e13a` | KeyMint boot-info 记录（lock=0，有效 hash） |
| `decoy_seccfg_lock3.bin` | 512 | `1f37a4c7bb05c84e67a3826c9c9e2868f97229b96191bea8665c8787b6f87510` | SEJ hash 预言机诱饵 seccfg |

RPMB region1 key（本机）：`c8d5d52de7327238ed4a0c3e40ad3ed85730347bf32f3ac3545caf31265f4d07`

## 若未来被重新锁定/售后刷机后如何恢复解锁
1. 重新获取 seccfg 合法 SEJ hash（同主板同一 HACC 密钥，`newboard_seccfg_unlock.bin` 可直接复用；换主板则需重做诱饵预言机）；
2. 清 UFS SWP 写保护（打新 key 的 `ufs_swp3_newkey.ko`）→ 写 seccfg 解锁头；
3. 用打新 key 的 `ufs_rec3_newkey.ko`（raw SCSI）写 region1 block0 的 SECR 记录（lock=3）；
4. 用 `/dev/rpmb0` 工具（`rpmb_test` 带 key）写 KeyMint boot-info 4 个块（lock=0 + SHA256）；
5. 重启 → Orange State → 恢复模式格式化 data → 进系统。
（注意：这些模块/工具是旧 kernal 6.18.21 编译的，若系统升级需重新匹配模块。）


## 备份
- `dumps/newboard_rpmb_region1_backup_20261207_230757.bin`（region1 原始全量）
- `dumps/newboard_seccfg_full.bin`（seccfg 8MB 原始）
- `dumps/newboard_seccfg_hdr.bin`（原锁定时 512B 头）
- `dumps/newboard_seccfg_unlock.bin`（合法 lock=3 头）
- `dumps/newboard_bi_lock0_v2.bin`（写入的 boot-info 记录）

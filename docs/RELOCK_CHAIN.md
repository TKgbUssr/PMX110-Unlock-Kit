# PMX110 回锁链（恢复官方锁定 stock 状态）

> 与 `unlock_chain` 配套：把"纯状态解锁"的设备恢复到 **locked / green**（相当于官方 re-lock）。
> 回锁后仍可用 `unlock_chain.ps1` 再次解锁（前提：`bl_route\dumps\` 下的备份材料还在）。

## 原理（不刷任何分区）

LK 在自定义锁状态 **L==3** 时走"解锁/回锁判定"；**L!=3** 时直接写 KeyMint boot-info lock=1。
所以回锁只需要：

1. **seccfg 恢复 lock=1**（写回原始锁定头；原头带设备合法 SEJ hash，可直接用）；
2. RPMB region1 block0 的自定义记录不动（它现在是 lock=3）→ preloader 比较
   `seccfg(1) vs rpmb(3)` 不一致 → `Custom_error_process` → **默认锁定策略 L=4**（=原厂状态）；
3. preloader 打开验签（img_auth_required=1，stock 镜像都能过）；
4. LK 看到 L=4 → **自动把 KeyMint boot-info 写回 lock=1** → `green` + `locked`。
5. （可选）若 `dumps\newboard_rpmb_region1_backup_20261207_230757.bin` 存在，
   脚本会把其中原始的 boot-info(lock=1) 记录直接写回，更稳。

因此回锁**不需要** raw SCSI 写 region1，也不需要 lk/super/misc。

## 可执行版本

- `bl_route\relock_chain.ps1` —— 主程序（Windows PowerShell 5.1+）
- `bl_route\relock_chain.bat` —— 启动器

```bat
cd /d "C:\Users\ROG\Downloads\OPPO root\bl_route"
relock_chain.bat                   :: 完整回锁：prep→backup→relock→verify
relock_chain.bat -Phase verify     :: 只校验是否已回锁
relock_chain.bat -Phase relock     :: 只执行回锁写入（会自动重启）
relock_chain.bat -SourceHeader <路径> :: 指定原始锁定 seccfg 头（默认自动找 dumps\newboard_seccfg_hdr.bin）
relock_chain.bat -SkipModulePatch  :: 用预置 ufs_swp3_newkey.ko
```

## 阶段说明

| 阶段 | 作用 | 风险 |
|---|---|---|
| prep | 检查设备/root、推工具、生成新 key 版 SWP 模块、继承 unlock_work 里的 RPMB key | 无 |
| backup | 备份**当前解锁态**的 seccfg / region1 / boot-info 到 `dumps\relock_work\` | 无 |
| relock | 清 SWP → 写回锁定 seccfg(lock=1) →（有备份则）写回锁定 boot-info → 重启 | 低（写回的都是原始状态） |
| verify | 等启动 → 校验 `flash.locked=1`、`verifiedbootstate=green`、`vbmeta.device_state=locked` → 再重启确认保持 | 无 |

## 注意

- **回锁后 data 可能解不开**（KeyMint 状态从 unlocked 变 locked），需要恢复模式**格式化 data**；
  脚本会在等不到 `boot_completed` 时提示你手动操作，然后可续跑 `-Phase verify`。
- 回锁不保证 Widevine L1 一定恢复（取决于 keybox 是否仍在、是否被吊销）。
- 回锁后若要再次解锁：重新走 `unlock_chain`（seccfg 需重写 lock=3 + region1 记录 + boot-info lock=0；
  SEJ hash 可用 `dumps\newboard_seccfg_unlock.bin` 里现成的，换主板才需重做预言机）。

## 产物（回锁后保留）

- `dumps\relock_work\seccfg_unlocked_current.bin` —— 回锁前解锁态 seccfg 全量
- `dumps\relock_work\region1_unlocked_current.bin` —— 回锁前 region1
- `dumps\relock_work\bootinfo_unlocked_current.bin` —— 回锁前 boot-info
- `dumps\relock_work\seccfg_relock.bin` —— 本次写入的锁定 seccfg 头
- `dumps\relock_work\relock_state.txt` —— 阶段状态（断点续跑用）

## 实测记录（2026-12-08）

本机完整跑通 
elock_chain.ps1：

1. prep/backup 完成（备份了解锁态 seccfg / region1 / boot-info）；
2. relock：清 SWP → 写回原始锁定 seccfg 头 → 写回原始锁定 boot-info(lock=1) → 重启；
3. 重启后进入恢复模式提示数据损坏 → **手动格式化 data** → 重启；
4. 自动化校验通过：
   lash.locked=1  verifiedbootstate=green  vbmeta.device_state=locked
5. 脚本自动第二次重启复核，状态稳定保持：
   lash.locked=1  verifiedbootstate=green ✅

> 注意：格式化 data 会清掉用户 App（包括当时安装在 /data 的 KozRoot APK），需要 root 时重新安装并注入。

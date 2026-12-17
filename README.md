# PMX110-Unlock-Kit

OPPO Find X10 Pro Max（PMX110 / OP659FL1 / MT6995）bootloader 解锁与回锁工具。

不刷写任何镜像，只修改 bootloader 锁定状态；纯 PC 流程，无需安装 KozRoot App、无需无线调试配对。

支持 Windows 10/11，脚本兼容 PowerShell 5.1。完整包（含内置 adb 与载荷 APK）在 [Releases](../../releases/latest) 页面下载。

## 支持范围

| 项目 | 说明 |
|---|---|
| 机型 | PMX110（OPPO Find X10 Pro Max / OP659FL1） |
| 系统 | ColorOS 17.0.1.204、ColorOS 17.0.2.301 |
| 内核 | 17.0.1.x：`ab16353812` / `ab15926176`；17.0.2.301：`ab16881216` |
| 运行环境 | Windows + PowerShell 5.1；完整包含内置 adb |

## 原理

锁定状态由三处数据共同决定，三者一致才会被 preloader / LK 认可：

- seccfg 头部 `lock_state`：解锁写 3，并带合法 SEJ hash；
- RPMB region1 block0 自定义记录：lock=3；
- KeyMint boot-info（RPMB region1 block 0x1DC）：lock=0，并重算 SHA256。

解锁即写入以上三处；回锁把 seccfg 与 boot-info 写回 lock=1，让状态重新对齐到 locked/green。boot、vbmeta、system 等镜像分区不做任何修改。

写状态需要临时 root：PC 通过 USB adb 注入，重启后失效。17.0.1.x 使用 98260 链路，17.0.2.301 使用 kozchain 链路。

## 仓库内容

```
unlock_chain.ps1 / .bat        解锁主程序（自动注入 root → 备份 → SEJ 预言机 → 写状态 → 校验）
relock_chain.ps1 / .bat        回锁程序（输入 yes 确认 → 自动注入 root → 写回锁定状态）
pcroot_chain.ps1 / .bat        17.0.1.x 内核的 PC 端临时 root 注入
pcroot301_chain.ps1 / .bat     17.0.2.301 内核的 PC 端临时 root 注入
build/                         rpmb_test、FFA key 提取模块、SWP/SECR 写入模块
docs/                          原理、流程与记录文档
```

> v1.3 精简版：完整包（Release 附件）只带从 KozRoot APK 解出的 `payload/` 载荷（约 39MB），不再附带整包 APK。`payload/SHA256SUMS.txt` 会在运行时自动校验；精简包默认只带官方 KernelSU 管理器，如需其它管理器可用 `-ApkPath` 指向 KozRoot APK 回退解包。

## 快速开始

1. 到 [Releases](../../releases/latest) 下载 `PMX110-Unlock-Kit.zip` 并解压到空文件夹；
2. 手机开启「开发者选项 → USB 调试」，连接电脑并允许调试授权；
3. 双击 `unlock_chain.bat`（或命令行运行），按提示完整输入确认语句；
4. 脚本自动完成：注入临时 root → 提取 RPMB key → 备份 → SEJ 预言机 → 写入三处状态；
5. 手机会显示 Orange State 并进入恢复模式，手动选择「格式化数据分区」；
6. 进系统后执行 `unlock_chain.bat -Phase verify` 校验。

回锁：`relock_chain.bat -Serial <序列号>`，输入 `yes`，按提示格式化 data 后校验 locked/green。

多设备同时连接时必须用 `-Serial` 指定目标；脚本会拒绝在未指定时执行。

## 主要参数

| 参数 | 说明 |
|---|---|
| `-Serial <序列号>` | 指定设备（多设备时必须） |
| `-Phase prep/backup/oracle/write/verify` | 解锁分阶段执行 |
| `-RpmbKey <64hex>` | 直接传入 RPMB key |
| `-SkipModulePatch` | 使用预置 key 的模块 |
| `-NoAutoRoot` | 不自动注入 root（解锁/回锁） |
| `-MaxStage payload/slide/chain` | pcroot 脚本的执行范围；payload 只准备不跑漏洞 |

'## 更新记录

- **v1.4**：开机等待拆分两级——启动仅轻量等待（约 3s），执行漏洞前才做稳定等待（固定 10s + 负载 < 12 最多 20s + 2s）；payload/slide 阶段实测约 6s 就绪，漏洞前仍保留高负载保护。
- **v1.3**：载荷精简（移除整包 APK，包体约 30MB）；`payload/SHA256SUMS.txt` 自动校验；`-ApkPath` 回退支持其它管理器；修复 pcroot301 缺少 `Sha256` 导致 payload 阶段报错（真机复测 payload 通过）；旧内核链同样等待开机稳定；回锁确认改为完整中文声明句（自行恢复原版镜像/还原修补状态）。
- **v1.2.1**：修复旧内核自动注入 root 时向 `pcroot_chain` 误传 `-MaxStage chain` 导致参数校验失败；旧内核自动传 `-MaxStage all`，301 传 `-MaxStage chain`；`pcroot_chain` 兼容 `chain`（等价 `all`）；自动识别内核失败时用固件版本兜底；注入前等待系统稳定（含旧内核链），注入失败/panic 重启后自动等待重连并重试一次；回锁确认改为完整中文声明句（自行恢复原版镜像/还原修补状态），不做镜像校验；清理旧 App 流程残留代码与参数。
- **v1.2**：17.0.2.301 完整解锁/回锁实测通过；去掉 KozRoot App 依赖；oracle 自动注入 root；修复 SEJ 日志前导 0 解析；adb 封装改为 ProcessStartInfo。

## 验证情况'

- ColorOS 17.0.1.204：完整解锁 + 回锁，真机实测通过；
- ColorOS 17.0.2.301：完整解锁 + 回锁，真机实测通过；
- 301 内核下单独验证：RPMB key 提取、region1 读写、boot-info 读写、seccfg 读写、UFS 模块加载/卸载；
- 旧内核链的自动注入与 301 共用逻辑，目前没有 204 设备做回归验证，保留手动注入方式。

## 风险与免责

- 解锁与回锁都会要求格式化 data，手机内全部数据丢失；
- 解锁后 Widevine 为 L3、Play Integrity 不通过；回锁可恢复 L1；
- 不修改镜像分区，没有刷写变砖路径，但安全状态变更需要保证电量与连接稳定；
- 本机 MTK BROM 为 SBC + DAA 锁定，SP Flash Tool 无法救援，不要尝试第三方降级包；
- 仅支持 PMX110 上述两个系统版本，其他机型/版本不要尝试；
- 本项目仅供个人研究使用，禁止倒卖、收费代刷或用于非本人设备；使用风险自负。

## 作者与致谢

作者：Kgb玉米 / Kozmiztar

RPMB key 提取思路来自开源项目 [mtk-rpmb-extractor](https://github.com/x-spy/mtk-rpmb-extractor)。

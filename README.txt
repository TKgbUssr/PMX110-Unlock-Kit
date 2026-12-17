========================================================================
  PMX110 Bootloader 解锁工具箱（PMX110-Unlock-Kit）
  支持机型：OPPO Find X10 Pro Max / PMX110 / MT6995 / ColorOS 17
  工具箱版本：v1.4（2026-12-18）
  支持系统版本（均已在 PMX110 真机实测通过）：
    * 完整解锁 + 回锁：ColorOS 17.0.1.204、ColorOS 17.0.2.301
    * PC 临时 Root：17.0.1.x（ab16353812 / ab15926176）、17.0.2.301（ab16881216）
    * 纯 PC 流程：无需安装 KozRoot App、无需无线调试配对
  作者：Kgb玉米 / Kozmiztar
  致谢：RPMB key 提取基于开源项目 mtk-rpmb-extractor
        https://github.com/x-spy/mtk-rpmb-extractor
========================================================================

【使用前提】
 - 请先在手机「开发者选项」中开启 USB 调试，并允许电脑调试授权，否则脚本无法连接手机。
 - 电脑同时连接多台设备时，请用 -Serial <序列号> 指定目标手机（脚本检测到多台设备会拒绝执行）。

【免责声明】
 1. 本工具箱仅供个人设备学习/研究使用，禁止用于商业用途、倒卖或非法用途。
 2. 解锁会清空手机全部数据（需格式化 data），操作前请自行备份；作者不对数据
    丢失、设备损坏、变砖、失去保修或任何直接/间接损失承担责任。
 3. 本工具仅解锁 bootloader 状态，不刷写任何镜像；root 管理器（KernelSU 等）
    需用户自行配置，与本工具无关。
 4. 使用本工具即表示你已阅读并同意上述条款，风险自负。
 5. 本程序专为 ColorOS 17（OPPO Find X10 Pro Max / PMX110）设计；
    在其他系统版本或机型上执行，一切风险自行承担。

【目录结构】
  unlock_chain.bat / unlock_chain.ps1        解锁主程序
  relock_chain.bat / relock_chain.ps1        回锁程序（恢复官方锁定 locked/green）
  pcroot_chain.bat / pcroot_chain.ps1        PC 端临时 Root 注入（17.0.1.x 内核，无需 App）★新
  pcroot301_chain.bat / pcroot301_chain.ps1  PC 端临时 Root 注入（17.0.2.301 内核，无需 App）★新
  build\                                     解锁所需工具/内核模块
    rpmb_test.exe                            /dev/rpmb0 读写工具（设备端运行）
    ffa_nover.ko                             RPMB key 提取模块（开源项目编译产物）
    ufs_swp3_nover.ko                        UFS 写保护(SWP)配置模块
    ufs_rec3_nover.ko                        RPMB region1 自定义记录写入模块
    ufs_*_newkey.ko                          预置 key 版模块（-SkipModulePatch 时用）
  payload\                                   PC Root 载荷（从 KozRoot APK 解出，不再附带整包 APK）★v1.3
    98\                                      98260 链路资产：veil / pc98260(-new) / exec_helper /
                                             root_stage_m6.sh / repair_worker.sh / koz_loader /
                                             exploit_direct(-new)
    cve99491\kozchain                        301 kozchain 链路载荷
    ksu-base-ksu(-new).ko / ksud-ksu / ksuinit-ksu / root_stage_ksu.sh
                                             官方 KernelSU 的 98260 管理器套件
    managers\manager-ksu.apk                 官方 KernelSU 管理器 APK
    SHA256SUMS.txt                           载荷 SHA256 清单（每次运行自动校验）
  docs\                                      原理/流程/成功记录/分析文档
  logs\                                      运行日志目录（自动创建）
  dumps\                                     运行缓存/备份目录（自动创建）

【快速开始（完整解锁）】
 1. 手机进入「开发者选项」开启 USB 调试，连接电脑并在手机上点「允许」调试授权，确认 `adb devices` 能看到设备；
 2. 双击 unlock_chain.bat（或在命令行运行）；
 3. 阅读警告，按脚本提示完整输入中文确认语句后回车：
    我已知解锁过程中需自行于自动弹出的恢复模式中格式化手机，并已知此程序不包含对管理器的写入。同意免责，自愿解锁。
 4. 脚本检测到没有 root 时，会**自动调用 PC 注入脚本**（按内核选 pcroot_chain / pcroot301_chain，
    无需安装任何 App、无需无线调试配对）注入临时 root 后继续；
    若 shell 仍无 root，按提示打开 KernelSU 管理器把 ADB Root 开关「先关、再打开」一次即可（脚本自动等待）；
 5. 脚本自动：提取 RPMB key → 备份 → SEJ 预言机（自动重启，并自动重新注入 root 读取日志）
    → 写入三条持久状态 → 自动重启；
 6. 手机会先显示 Orange State，然后重启两次，自动进入恢复模式；
    **必须在恢复模式手动选择「格式化数据分区」**（全部数据将丢失）；
 7. 格式化后重启进入系统。若需校验：重新开启 USB 调试（格式化会重置）后执行
    unlock_chain.bat -Phase verify。

【换设备使用（另一台 PMX110）】
 - 直接运行即可：脚本按设备序列号自动清理旧缓存、重新提取 RPMB key、
   重新做 SEJ hash（每台设备的 key/hash 都不同）。
 - 若想同一台机器从头重跑：unlock_chain.bat -ForceNewDevice
 - 同时连接多台设备时务必加 -Serial <序列号>（序列号可用 adb devices 查看）。

【回锁（恢复官方锁定）】
 - 直接运行即可：脚本会自动调用 pcroot_chain/pcroot301_chain 注入 root（无需 KozRoot App）；也可以先手动注入。
     relock_chain.bat -Serial <序列号>
 - 回锁前会要求完整输入一行中文确认语句（声明已自行恢复原版镜像/还原修补状态、格式化 data）；
   本工具不做镜像校验，是否刷回原版由用户自行负责；-Yes 可跳过确认。
 - 无缓存也能跑：检测不到 RPMB key 时会自动加载 FFA 模块提取；
   找不到原始锁定 seccfg 头时会自动使用诱饵头，由设备启动时自行初始化合法锁定状态；
 - 可选参数：-RpmbKey <64hex> / -SourceHeader <512B锁定seccfg头> / -NoAutoExtractKey
 - 回锁后 data 需再次格式化（全部数据丢失）；回锁可恢复 Widevine L1（解锁期间为 L3）。

【常用参数】
  unlock_chain.bat -Serial <序列号>     指定目标设备（多设备时必须）
  unlock_chain.bat -Phase verify        只校验解锁状态
  unlock_chain.bat -Phase prep          只做准备工作（推工具/提 key）
  unlock_chain.bat -Phase backup        只做备份（region1/seccfg/misc/boot-info）
  unlock_chain.bat -Phase oracle        只做 SEJ 预言机
  unlock_chain.bat -Phase write         只写入三条解锁状态
  unlock_chain.bat -NoAutoRoot          不自动注入 root（自行准备 root）
  pcroot_*.bat -ApkPath <APK>           从 KozRoot APK 解包 payload 未包含的其它管理器
  unlock_chain.bat -RpmbKey <64hex>     直接提供 RPMB key
  unlock_chain.bat -SkipModulePatch     使用预置 *_newkey.ko 模块
  unlock_chain.bat -WaitRootSec <秒>    等待 root 超时时间（默认 1800）
  pcroot_chain.bat -MaxStage payload|slide|all     分阶段执行（payload/slide 安全）
  pcroot301_chain.bat -MaxStage payload|chain|all  分阶段执行（payload 安全）
  pcroot301_chain.bat -Kmi <KMI>                   可选，覆盖 kozchain 的 kmi 参数
  relock_chain.bat -Serial <序列号>     指定目标设备

【内核检测 / Root 工具选择】
 - 脚本读取 uname -r 解析 -ab<构建号>-4k，并自动选择 PC root 链：
   * ab15926176 / ab16353812（17.0.1.x）→ pcroot_chain（复刻 KozRoot 98260 链路）
   * ab16881216（17.0.2.301）→ pcroot301_chain（复刻 kozchain 链路）
   * 内核不在以上范围：自动注入会失败并提示，不会误写状态。
 - payload\ 是 PC 脚本的载荷来源（veil/pc98260/kozchain/ksu 模块/ksud/管理器），不是用来安装的 App。
 - 精简包默认只带官方 KernelSU 管理器；如需 ksunext / sukisu / fina / yuki / baka，
   请用 -ApkPath 指向对应 KozRoot APK（脚本会回退从 APK 解包缺失的载荷）。
 - 可用 -KernelOverride <内核字符串> 强制指定内核判定（调试用）。

【前提与限制】
 - 解锁与回锁主流程在 17.0.1.204、17.0.2.301 上均完整实测通过。
 - root 由脚本自动注入（纯 PC 流程，无需 KozRoot App）；KernelSU 管理器仅用于 root 配置。
 - 解锁后 Widevine 会降为 L3、Play Integrity 不通过；回锁可恢复。
 - 每次重启后 root 需重新注入。
 - 不要用第三方镜像刷写/降级：本机 MTK BROM 为 SBC+DAA 锁定，变砖无法本地救援。

【故障排查】
 - adb 找不到设备：检查驱动/USB 调试/换数据线；
 - adb 提示 more than one device：电脑接了多台设备，加 -Serial <序列号>；
 - 一直提示没有 root：确认 root 注入成功、KernelSU 里把 ADB Root 关→开一次；
 - 管理器安装报 Failure [-99]：ColorOS 在锁屏时拒绝安装新 App，解锁屏幕保持亮屏后重试；
 - oracle 阶段写 seccfg 报 fsync I/O error：SWP 未清干净，脚本会自动重试，仍失败则重启后重跑；
 - SEJ 解析失败：设备日志前导 0 问题已在新版脚本修复，请确认使用 v1.2 及以上版本；
 - PC root 脚本首次在 301 上 panic 重启：说明执行时系统还在开机优化，等完全开机后再跑；
 - 解锁/回锁后格式化 data，电脑就看不到手机了：格式化会重置 USB 调试。请到
   设置→关于本机 连点「版本号」7 次开启开发者选项 → 打开 USB 调试 → 手机上允许电脑授权，
   然后执行 -Phase verify 校验（无需重跑整个流程）；
 - 解锁后进恢复模式：正常现象，手动格式化 data 即可；
 - 其他问题：保留 logs\ 和屏幕提示信息，联系作者。

【关于 adb（已内置）】
 - 本工具箱已自带 Android platform-tools（adb 37.0.1），位于 platform-tools\ 目录，
   脚本启动时会自动优先使用它，无需电脑预装 adb；
 - 首次使用若电脑无法识别手机，请安装 OPPO/Google USB 驱动（Windows 更新一般会自动安装）；
 - 如果你想改用系统里的 adb：删除或改名 platform-tools 目录，或用参数 -Adb 指定 adb 路径。

【更新记录】
 v1.4（2026-12-18）
  - 开机等待拆分为两级：启动轻量等待（boot_completed + bootanim stopped + 3s）；
    执行漏洞前再做稳定等待（固定 10s + 1 分钟负载 < 12 最多再等 20s + 2s）；
  - payload/slide 阶段不再等负载（实测约 6s 就绪），漏洞前仍保留高负载保护（最长约 32s）。
 v1.3（2026-12-16）
  - 载荷精简：移除整包 KozRoot APK（246.8MB → 约 54MB），只带实际用到的 payload 载荷；
  - 新增 payload\SHA256SUMS.txt，每次运行自动校验载荷完整性，损坏会明确报错；
  - 仍支持 -ApkPath：如需 payload 未带的其它管理器，可从 KozRoot APK 回退解包；
  - 旧内核链（pcroot_chain）同样加入"等开机稳定"（boot_completed + 负载下降）后执行；
  - 回锁前要求输入完整中文声明句（自行恢复原版镜像/还原修补状态），不做镜像校验；
  - 清理旧 App 流程残留函数/参数；
  - 修复 pcroot301 缺少 Sha256 函数导致 payload 阶段报错（已真机复测 payload 通过）。
 v1.2.1（2026-12-11）
  - 修复：旧内核自动注入 root 时向 pcroot_chain 误传 -MaxStage chain 导致参数校验报错；
    现在旧内核自动传 -MaxStage all，301 传 chain；pcroot_chain 也兼容 chain（等价 all）；
  - 修复后旧内核（17.0.1.x）的解锁/回锁自动注入可正常执行；
  - 301 自动注入前等待系统负载下降（降低 kozchain 竞态 panic）；注入失败/设备 panic 重启后自动等待重连并重试一次；
  - 回锁确认由 yes 改为完整中文声明句（自行恢复原版镜像/还原修补状态），不做镜像校验、不拦未知版本。
 v1.2（2026-12-08）
  - 完整解锁 + 回锁在 ColorOS 17.0.2.301 上真机实测通过（PMX110）；
  - 去掉 KozRoot App 依赖：解锁脚本自动调用 pcroot_chain/pcroot301_chain 注入 root；
  - oracle 阶段重启后自动注入 root 读取 pl_lk；修复前导 0 导致 SEJ hash 解析失败；
  - 解锁/回锁脚本 adb 调用改为 ProcessStartInfo 直调（修复 push 假成功/文件不落地）；
  - 管理器安装支持亮屏唤醒 + 重试；文档全面更新为纯 PC 流程。
 v1.1（2026-12-08）
  - 新增 PC 端临时 Root 注入：pcroot_chain（17.0.1.x，复刻 KozRoot 98260 链路）、
    pcroot301_chain（17.0.2.301，复刻 KozRoot301 kozchain 链路，真机实测通过）；
  - 301 内核（ab16881216）底层解锁组件全部验证可用；
  - 所有脚本新增 -Serial 序列号锁定与多设备保护；
  - README 增加 PC Root 章节、支持版本矩阵、故障排查；
  - relock_chain 支持在无缓存时自动提取 RPMB key、自动回退锁定 seccfg 头；
  - relock_chain 增加 yes 确认；固件版本识别支持 17.0.1.204 / 17.0.2.301；
  - Phase D 增加等待进度提示（恢复模式格式化 data 后自动继续）。
 v1.0
  - 初始发布：unlock_chain（解锁）/ relock_chain（回锁）。

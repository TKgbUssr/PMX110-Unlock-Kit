# LK Fastboot 触发链分析（2026-12-08）

目标：搞清楚"能不能/需要做什么"才能改出 LK fastboot（不是 fastbootd）。
对象：`lk_0.bin`（LK payload，1,747,640 B，VA 基址 0xffff00008d800000；lk 分区镜像内偏移 = payload 偏移 + 0x200）。

## 1. 结论先说

**LK 里 fastboot 代码是完整的**（`fastboot_init`、命令循环、USB 处理、下载、idle 超时重启都在），只是被**条件门控**挡住。
触发链：`mt_boot_init` → `bootmode_set`（决定 boot mode）→ boot mode == **0x63 (99)** → `notify_enter_fastboot` → fastboot UI。

## 2. 关键地址/函数

| 地址(payload) | 内容 |
|---|---|
| 0x139B0 | `mt_boot_init` |
| 0xF798 | `bootmode_set`（决定 boot mode） |
| 0xF670 | `get_boot_mode` = 读全局字节 `[0x1AFA90]` |
| 0x80B66C | `notify_enter_fastboot` 包装：打印 "Notify enter fastboot." 后调 stage 通知 |
| 0xB6A8 | `fastboot_enter`（打印 Wait/Ready to enter fastboot，进 fastboot 流程） |
| 0xB244 | fastboot 命令循环（download/erase/flash/oem 等） |
| 0xBD2E0 | `gpio_get(gpio_num)`（读 GPIO 寄存器） |
| 0x81007C | 工程/机型白名单判定（大 switch，按 HW ID） |
| 0x8CCAD0 | get custom lock state（出参） |

## 3. mt_boot_init 的 fastboot 分支（已确认）

```
+13BF0: bl get_boot_mode
+13BF4: cmp w8, #0x63
+13BF8: b.ne normal_boot
+13BFC: bl 0x80B66C        ; notify_enter_fastboot
+13C00: b  ...
```

## 4. bootmode_set 置 0x63 的条件

路径（payload 0xF93C 起）：

```
F93C: bl 0x81007C          ; 白名单/机型判定
F940: tbz w0,#0, F988      ; bit0==0 → 走普通路径
F944: [sp+4]=1
F950: bl 0x8CCAD0 (get_lock_state 出参到 sp+4)
F954: cmp [sp+4],#3
F95C: b.ne F988            ; 未解锁 → 普通路径
F960: w0=0xC; bl 0xBD2E0   ; gpio_get(12)
F968: w3=w0
F96C: 打印 "fastboot_check gpio condition is %d"
F984: b F85C
F85C: w8=0x63
F8D0: strb w8,[x22,#0xA90] ; boot mode = 0x63
```

即需要：
1. `0x81007C()` bit0 == 1 —— **export/工程白名单机型**（字符串 `ALLOW fastboot when export prj whitelist!`）；
2. 锁状态 == 3（已解锁）；
3. GPIO 12 条件（值只打印，实际后续还有 olock 判定）。

另有 olock 门（字符串：`if in olock secure lock state, Not Allow to fastboot or recovery`）在 0xFBA8 分支。

⇒ 消费版（CN）白名单=0，所以**任何按键都进不了 LK fastboot**；这不是按键问题。

## 5. 改出 fastboot 的两条路线

### 路线 A：零补丁尝试（先做，2 分钟）
解锁状态下开机时按住音量键（GPIO12 可能是 Vol+/Vol-），看 USB 是否出现 fastboot 设备/屏幕是否 FASTBOOT。
- 只有该机型白名单 bit0=1 才可能成功（CN 版大概率不行，但值得一试）。

### 路线 B：打 LK 补丁（需要刷 lk 分区，风险高）
补丁点（payload 偏移，镜像内 +0x200）：

1. `0xF93C`: `tbz w0,#0,0xF988`（0x360000A0 类编码）→ `nop`（0xD503201F）—— 绕过白名单 flag；
2. `0xF968`: `mov w3,w0`（0x2A0003E3）→ `cbz w0, 0xF988`（0x34000100）—— 只有在 GPIO12 按下时才把 boot mode 设 0x63，不按则正常启动；
   - 若实测按键按下时 gpio 读 0（低有效），改用 `cbnz w0, 0xF988`。

前置条件/配套：
- 必须处于**解锁态**（自定义锁状态=3，preloader 验签关闭）；
- LK payload 可能被 **bl2_ext** 验签 → 需要同时打 **bl2_ext policy 补丁**（23 个 entry 的字节 0x01→0x02，即 Plan C 那套）；
- 组好 40MB lk 分区镜像 → Android root 下清 UFS SWP 后 dd 刷入 lk_a（保留 lk_b stock 作回退）；
- 失败 = 早期链断，可能只能送修（BROM 仍要认证）。

### 路线 C：找可写状态直接让 boot mode=0x63
目前分析显示 0x63 只由白名单+解锁+GPIO 路径设置，没有发现 misc/RPMB 可写状态能直接注入 0x63；
若后续在 `0x81DC14`（boot mode 缓存）来源里发现可写存储，可变成零补丁方案（待查）。

## 6. 风险与回退

- 路线 B 属"改早期引导链"：砖风险高；
- 回退：保留 stock lk 镜像 + 另一槽 stock；只刷一个槽；
- 务必先做全分区备份（解锁态）再动 lk。

## 7. 待办
- [ ] 路线 A：解锁态按键实测（Vol+/Vol-/双键），观察 fastboot；
- [ ] 若失败：确认新机 lk 分区布局（lk_a/lk_b 或单个 lk）与 bl2_ext 在镜像中的偏移；
- [ ] 生成 patched lk + bl2_ext 镜像并校验；
- [ ] 备份后刷写测试。

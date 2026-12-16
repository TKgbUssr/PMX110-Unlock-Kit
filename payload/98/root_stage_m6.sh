#!/system/bin/sh
# root_stage_m6.sh -- generic, manager-aware safe finish stage.
#
# Steps that are known to be safe on this kernel are always executed.
# Companion LKMs and ksud late-load are OPT-IN (flag files written by the App)
# because on some manager/kernel combinations they destabilise the system.
L=/data/local/tmp/koznroot_stage.log
mark() { echo "$1" >> "$L" 2>/dev/null; echo "$1"; }
rm -f "$L" 2>/dev/null
mark "STAGE start"
id
getenforce
D=/data/local/tmp/onekey
KS=$D/ksud342
MGR=$(cat "$D/manager_pkg.txt" 2>/dev/null | head -1)
[ -n "$MGR" ] || MGR=com.rifsxd.ksunext
MT=$(cat "$D/manager_type" 2>/dev/null | head -1)
IS_SUKISU=0
if [ "$MT" = "2" ] || [ "$MGR" = "com.sukisu.ultra" ] || [ "$MGR" = "com.sukisu.nova" ] || [ "$MGR" = "pewhkk.neduyw.pgwdfo" ]; then
    IS_SUKISU=1
fi
IS_FINA=0
if [ "$MT" = "3" ] || [ "$MGR" = "me.yuki.fina" ]; then
    IS_FINA=1
fi
IS_BAKA=0
if [ "$MT" = "4" ] || [ "$MGR" = "com.resukisu.resukisu" ]; then
    IS_BAKA=1
fi
# FinaSU / BakaSU 的 ksud 在 susfs_guard_lkm v2.3.0 下查询 SUSFS 会 SIGSEGV；
# 软重启时会在 stop 服务后崩溃，留下黑屏。两者都跳过 guard，只保留 NoMount。
SKIP_GUARD=0
if [ "$IS_FINA" = "1" ] || [ "$IS_BAKA" = "1" ]; then
    SKIP_GUARD=1
fi
# 必须在 ksud install/注册之前卸载：native helper 可能已经预加载 guard，
# BakaSU 的 ksud install 在 guard 存在时会直接 SIGSEGV。
if [ "$SKIP_GUARD" = "1" ]; then
    if grep -q '^susfs_guard_lkm ' /proc/modules 2>/dev/null; then
        rmmod susfs_guard_lkm 2>/dev/null
        mark "SUSFS guard unloaded rc=$? (manager ksud incompatible)"
    fi
    rm -f "$D/susfs_guard_lkm.ko" 2>/dev/null
fi
mark "manager=$MGR type=$MT"
grep -i kernelsu /proc/modules 2>&1

# 原生 M5/M6 助手会往 /sdcard 根目录写 m5prog2.log、m6h-<pid>.log；
# 主日志已在 /data/local/tmp，/sdcard 只是 fallback。root 收尾一开始就清掉，
# 不在用户内部存储根目录留下调试文件。
mark "STEP native log cleanup"
rm -f /sdcard/m5prog2.log /sdcard/m6h-*.log /sdcard/koznroot_m4.log /sdcard/koznroot_m6.log /sdcard/koznroot_stage.log 2>/dev/null
mark "STEP native log cleanup done"

# 预装 ksud 用户态组件：创建 /system/bin/su 等入口，应用内「软重启」按钮
# 通过 Runtime.exec("su") / Shell 通道调用 su，缺少这一步会一直提示无 root 通道。
mark "PRE STEP ksud install"
if [ -x "$KS" ]; then
    if [ -f "$D/libadbroot.so" ]; then
        "$KS" install --libadbroot "$D/libadbroot.so" 2>&1
        IRC=$?
        if [ $IRC -ne 0 ]; then
            "$KS" install 2>&1
            IRC=$?
        fi
    else
        "$KS" install 2>&1
        IRC=$?
    fi
    mark "ksud install rc=$IRC"
fi

# 新内核（17.0.1.202+）与伴生模块组合下，收尾期 rmmod OPPO 守卫会触发
# 框架软重启；先记录内核/伴生状态，后面的 oplus guard 步骤据此跳过。
KREL=$(cat /proc/sys/kernel/osrelease 2>/dev/null)
NEWKERNEL=0
case "$KREL" in
    *g7fcbffcad3e1*) NEWKERNEL=1 ;;
esac
SUSFS_LOADED=0
for _m in /sys/module/*susfs*; do
    [ -d "$_m" ] && SUSFS_LOADED=1
done
if [ "$SUSFS_LOADED" = "0" ] && grep -qE '^(susfs_guard(_sukisu)?_lkm|susfs)[[:space:]]' /proc/modules 2>/dev/null; then
    SUSFS_LOADED=1
fi
COMPANION_ON=0
[ -f "$D/companion_on" ] && COMPANION_ON=1
mark "flags: newkernel=$NEWKERNEL susfs_loaded=$SUSFS_LOADED companion_on=$COMPANION_ON"

mark "STEP layout"
mkdir -p /data/adb/ksu/bin /data/adb/modules
cp -f "$KS" /data/adb/ksud
chmod 755 /data/adb/ksud
ln -sf /data/adb/ksud /data/adb/ksu/bin/su
ln -sf /data/adb/ksud /data/adb/ksu/bin/ksud
chown -h root:root /data/adb/ksu/bin/su /data/adb/ksu/bin/ksud 2>/dev/null
chmod 700 /data/adb 2>/dev/null
chmod 755 /data/adb/ksud /data/adb/ksu/bin/su /data/adb/ksu/bin/ksud 2>/dev/null
mark "STEP layout done"

# 修复应用数据目录 owner：keep-data 卸载/重装后 UID 可能变化，导致 App 无法写设置
mark "STEP data-fix"
AU=$(cat "$D/app_uid.txt" 2>/dev/null | head -1)
if [ -n "$AU" ]; then
    PKG=$(cat "$D/app_pkg.txt" 2>/dev/null | head -1)
    [ -n "$PKG" ] || PKG=com.KozOnekey
    CUR=$(stat -c %u "/data/data/$PKG" 2>/dev/null | head -1)
    if [ "$CUR" != "$AU" ]; then
        chown -R "$AU:$AU" "/data/data/$PKG" 2>&1
        chmod -R u+rwX "/data/data/$PKG" 2>&1
        mark "data_owner=$AU (fixed from ${CUR:-unknown})"
    else
        mark "data_owner=$AU (already correct)"
    fi
    # 授权 KozRoot 自身 UID（不是管理器 UID）：应用内 su / 软重启按钮依赖它。
    "$KS" dynamic grant "$AU" >/dev/null 2>&1
    mark "app dynamic grant rc=$?"
fi
mark "STEP data-fix done"

mark "STEP features"
if "$KS" feature list >/dev/null 2>&1; then
    "$KS" feature set su_compat 1 2>&1
    # adb_root 会重启 adbd，杀掉当前 shell/链路并增加数秒等待；临时 root 用 su 即可，
    # 需要时在管理器里手动开。
    echo "adb_root skipped (keeps adb/shell channel alive)"
else
    echo "feature CLI not supported, skip"
fi
mark "STEP features done"

if [ -f "$D/companion_on" ]; then
    mark "STEP companion"
    for f in "$D"/*.ko; do
        [ -f "$f" ] || continue
        case "$f" in
            */ksu-base.ko|*/comp-*.ko|*/ksu-patch-*.ko|*/ksu-op3.ko) continue ;;
        esac
        m=$(basename "$f" .ko)
        if [ "$SKIP_GUARD" = "1" ] && [ "$m" = "susfs_guard_lkm" ]; then
            mark "companion skip (manager ksud incompatible): $m"
            continue
        fi
        if grep -q "^$m " /proc/modules 2>/dev/null; then
            mark "companion skipped (already loaded): $m"
            continue
        fi
        mark "companion load: $f"
        "$KS" insmod "$f" 2>&1
        mark "companion rc=$?"
    done
    mark "STEP companion done"
else
    mark "STEP companion skipped (flag off)"
fi

if [ -f "$D/lateload_on" ]; then
    mark "STEP late-load"
    if "$KS" late-load --help >/dev/null 2>&1; then
        "$KS" late-load --package-name "$MGR" 2>&1
        mark "late_load_rc=$?"
    else
        mark "late-load not supported, skip"
    fi
    mark "STEP late-load done"
else
    mark "STEP late-load skipped (flag off)"
fi

mark "STEP manager register"
    APK=$(pm path "$MGR" 2>/dev/null | head -1 | cut -d: -f2)
    mark "apk=$APK"
    if [ -n "$APK" ] && [ -f "$APK" ]; then
        CERT=$(cat "$D/manager_cert" 2>/dev/null | head -1)
        CSIZE=$(echo "$CERT" | cut -d' ' -f1)
        CHASH=$(echo "$CERT" | cut -d' ' -f2)
        if [ -n "$CSIZE" ] && [ -n "$CHASH" ]; then
            SIZE=$CSIZE
            HASH=$CHASH
            mark "cert from app: size=$SIZE hash=$HASH"
        else
            SIG=$("$KS" debug get-sign "$APK" 2>&1)
            mark "sign=$SIG"
            SIZE=$(echo "$SIG" | sed -n 's/.*size: \([0-9a-fA-Fx]*\),.*/\1/p')
            HASH=$(echo "$SIG" | sed -n 's/.*hash: \([0-9a-fA-F]*\)$/\1/p')
            if [ -n "$SIZE" ]; then
                SIZE=$((SIZE)) 2>/dev/null
                [ -z "$SIZE" ] && SIZE=""
            fi
        fi
        if [ -n "$SIZE" ] && [ -n "$HASH" ]; then
            ROK=0
            "$KS" manager add "$MGR" "$SIZE" "$HASH" >/dev/null 2>&1; RC=$?
            mark "manager add rc=$RC"
            if [ $RC -eq 0 ]; then
                "$KS" manager set-enabled true >/dev/null 2>&1
                ROK=1
            fi
            if [ $ROK -eq 0 ]; then
                "$KS" dynamic set-hash "$SIZE" "$HASH" >/dev/null 2>&1; RC=$?
                mark "dynamic set-hash rc=$RC"
                if [ $RC -eq 0 ]; then
                    PKGUID=$(pm list packages -U --user 0 2>/dev/null | grep "package:$MGR " | head -1 | sed -n 's/.*uid:\([0-9]*\).*/\1/p')
                    [ -z "$PKGUID" ] && PKGUID=$(stat -c %u /data/data/"$MGR" 2>/dev/null)
                    APPID=""
                    [ -n "$PKGUID" ] && APPID=$((PKGUID % 100000))
                    mark "uid=$PKGUID appid=$APPID"
                    if [ -n "$APPID" ]; then
                        "$KS" dynamic grant "$APPID" >/dev/null 2>&1; RCG=$?
                        mark "dynamic grant rc=$RCG"
                        [ $RCG -eq 0 ] && ROK=1
                    else
                        ROK=1
                    fi
                fi
            fi
            if [ $ROK -eq 0 ]; then
                "$KS" dynamic set-apk "$APK" >/dev/null 2>&1; RC=$?
                mark "dynamic set-apk rc=$RC"
                [ $RC -eq 0 ] && ROK=1
            fi
            if [ $ROK -eq 0 ]; then
                "$KS" kernel dynamic-manager set "$SIZE" "$HASH" >/dev/null 2>&1; RC=$?
                mark "kernel dynamic-manager set rc=$RC"
                [ $RC -eq 0 ] && ROK=1
            fi
            if [ $ROK -eq 0 ]; then
                "$KS" kernel dynamic-manager set-apk "$APK" >/dev/null 2>&1; RC=$?
                mark "kernel dynamic-manager set-apk rc=$RC"
                [ $RC -eq 0 ] && ROK=1
            fi
            if [ $ROK -eq 0 ]; then
                "$KS" debug set-manager "$SIZE" "$HASH" >/dev/null 2>&1; RC=$?
                mark "debug set-manager rc=$RC"
                [ $RC -eq 0 ] && ROK=1
            fi
            mark "manager registered=$ROK"
        else
            mark "sign parse failed"
        fi
    fi
mark "STEP manager done"

mark "PRE STEP manager lib fix"
if [ "$IS_SUKISU" = "1" ]; then
    cp -f "$KS" /data/adb/ksud 2>/dev/null
    chmod 755 /data/adb/ksud 2>/dev/null
    chown root:root /data/adb/ksud 2>/dev/null
    ln -sf /data/adb/ksud /data/adb/ksu/bin/ksud 2>/dev/null
    mark "ksud restored: $(sha256sum /data/adb/ksud 2>/dev/null | cut -c1-16)"
    # 管理器自带的 ksud 库未打 get_susfs_status 补丁，查扩展状态会 SIGSEGV，
    # 导致管理器「拓展功能」页把全部项显示为不支持。这里把该函数改成
    # mov w0,#1 ; ret（8 字节），和随包 ksud 的处理一致。
    # /data/app 下的 lib 开了 fs-verity/受保护，不能原地写，只能复制到 tmp 打补丁后 mv 覆盖。
    SEL0=$(getenforce 2>/dev/null)
    [ "$SEL0" = "Enforcing" ] && setenforce 0 2>/dev/null
    MGR_KS_SRC=""
    for LIB in /data/app/*/$MGR*/lib/arm64/liblaapkjdiji.so /data/app/*/$MGR*/lib/arm64/librczajmyvun.so; do
        [ -f "$LIB" ] || continue
        case "$LIB" in
            *liblaapkjdiji.so) OFF=5158140 ;;
            *librczajmyvun.so) OFF=4431956 ;;
            *) continue ;;
        esac
        CUR=$(dd if="$LIB" bs=1 skip=$OFF count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
        if [ "$CUR" = "20008052" ]; then
            MGR_KS_SRC="$LIB"
            mark "manager lib already patched: $LIB"
            continue
        fi
        if [ "$CUR" != "ff0301d1" ]; then
            mark "manager lib layout unknown, skip: $LIB ($CUR)"
            continue
        fi
        TMP=/data/local/tmp/koz_mgrlib_patch.so
        if cp -f "$LIB" "$TMP" 2>/dev/null && printf '\040\000\200\122\300\003\137\326' | dd of="$TMP" bs=1 seek=$OFF conv=notrunc 2>/dev/null; then
            chmod 755 "$TMP" 2>/dev/null
            chown system:system "$TMP" 2>/dev/null
            if mv -f "$TMP" "$LIB" 2>/dev/null; then
                restorecon "$LIB" 2>/dev/null
                MGR_KS_SRC="$LIB"
                mark "manager lib patched: $LIB"
            else
                mark "manager lib mv failed: $LIB"
            fi
        else
            mark "manager lib copy/patch failed: $LIB"
        fi
    done
    [ "$SEL0" = "Enforcing" ] && setenforce 1 2>/dev/null
    # 管理器软重启/模块脚本会调用 /data/adb/ksud；随包 ksud 与管理器版本可能不匹配。
    # 管理器自带 ksud 库带 PT_INTERP=/system/bin/linker64，可直接作为 /data/adb/ksud。
    if [ -n "$MGR_KS_SRC" ] && [ -f "$MGR_KS_SRC" ]; then
        KD_TMP="$D/ksud-mgr-check"
        if cp -f "$MGR_KS_SRC" "$KD_TMP" 2>/dev/null && chmod 755 "$KD_TMP" 2>/dev/null \
                && "$KD_TMP" --version >/dev/null 2>&1; then
            cp -f "$KD_TMP" /data/adb/ksud 2>/dev/null
            chmod 755 /data/adb/ksud 2>/dev/null
            chown root:root /data/adb/ksud 2>/dev/null
            ln -sf /data/adb/ksud /data/adb/ksu/bin/ksud 2>/dev/null
            restorecon /data/adb/ksud 2>/dev/null
            mark "ksud switched to manager lib: $(basename "$MGR_KS_SRC") ($("$KD_TMP" --version 2>/dev/null | head -1))"
        else
            mark "manager lib ksud check failed, keep bundled ksud"
        fi
        rm -f "$KD_TMP" 2>/dev/null
    fi
    am force-stop "$MGR" 2>/dev/null
fi



# 卸载 OPPO 反 root 守卫（只动这两个，不碰 oplusboot：它被多个模块依赖）
# 与 MultiManager 收尾脚本一致：新内核 + 伴生模块（SUSFS/NoMount）时，
# rmmod 这两个守卫会通知 ColorOS 安全服务，触发收尾期框架软重启。
# root 已经拿到，rmmod 只是反检测硬化，该组合下跳过更稳。
mark "PRE STEP oplus guard"
if [ "$NEWKERNEL" = "1" ] && { [ "$SUSFS_LOADED" = "1" ] || [ "$COMPANION_ON" = "1" ]; }; then
    mark "guard_skip: newkernel=$NEWKERNEL susfs_loaded=$SUSFS_LOADED companion_on=$COMPANION_ON（避免收尾期框架重启）"
else
    rmmod oplus_secure_guard_new 2>&1; echo "rm_guard=$?"
    rmmod oplus_secure_common 2>&1; echo "rm_common=$?"
fi
mark "guard_left=$(grep -icE 'oplus_secure_guard_new|oplus_secure_common' /proc/modules 2>/dev/null)"
mark "STEP oplus guard done"

mark "PRE STEP su test"
SU_TEST_OUT=$(timeout 10 /data/adb/ksu/bin/su -c 'id -u' 2>&1)
SU_TEST_RC=$?
mark "su test done rc=$SU_TEST_RC out=$SU_TEST_OUT"
if [ "$SU_TEST_RC" -ne 0 ] && [ "$IS_SUKISU" = "1" ]; then
    cp -f "$KS" /data/adb/ksud 2>/dev/null
    chmod 755 /data/adb/ksud 2>/dev/null
    chown root:root /data/adb/ksud 2>/dev/null
    ln -sf /data/adb/ksud /data/adb/ksu/bin/ksud 2>/dev/null
    mark "su test failed -> reverted /data/adb/ksud to bundled ksud"
    SU_TEST_OUT=$(timeout 10 /data/adb/ksu/bin/su -c 'id -u' 2>&1)
    mark "su test retry rc=$? out=$SU_TEST_OUT"
fi

# 修复 Termux su wrapper 探测
TS=/data/data/com.termux/files/usr/bin/su
if [ -f "$TS" ]; then
    if ! grep -q '/data/adb/ksu/bin/su' "$TS" 2>/dev/null; then
        sed -i 's|/debug_ramdisk/su|/data/adb/ksu/bin/su /debug_ramdisk/su|g' "$TS" 2>/dev/null
        mark "termux su wrapper patched"
    fi
fi

# ---------------------------------------------------------------- repair pipe --
# 动态管理器修复通道：App（shell 权限）预先创建唯一目录/FIFO/结果文件/worker 脚本，
# root 收尾只负责启动 worker（read 阻塞，不轮询、不耗电）。App 在管理器换签名后
# 往 FIFO 写请求，worker 以 root 重新登记当前管理器签名。

# ---------------------------------------------------------------- repair pipe --
# 动态管理器修复通道：App（shell 权限）预先创建唯一目录/FIFO/结果文件/worker 脚本，
# root 收尾只负责启动 worker（read 阻塞，不轮询、不耗电）。App 在管理器换签名后
# 往 FIFO 写请求，worker 以 root 重新登记当前管理器签名。
mark "STEP repair pipe"
RD=$(cat "$D/repair_dir" 2>/dev/null | head -1)
case "$RD" in
    /data/local/tmp/koznroot_repair_*) ;;
    *) RD="" ;;
esac
if [ -n "$RD" ] && [ -f "$RD/repair_worker.sh" ]; then
    chmod 666 "$RD/repair.result" "$RD/repair.log" 2>/dev/null
    nohup /system/bin/sh "$RD/repair_worker.sh" "$RD" >/dev/null 2>&1 &
    mark "STEP repair pipe done ($RD)"
else
    mark "STEP repair pipe missing (RD=$RD)"
fi

# 收尾恢复 Enforcing：permissive 会暴露 root、也更容易被安全模块/检测识别；
# 所有 root 操作（模块加载、管理器注册、守卫卸载、修复通道）完成后恢复到强制模式。
# 注意：M4 已修复为只写 selinux_state-7，不会再破坏 initialized/policycap，
# 因此恢复 Enforcing 不会再导致“新 App 全部起不来”的问题。
# ---- parked-zombie defuse -------------------------------------------------
# The M4/M6 stages park killed victims as zombies whose posix_cputimers still
# reference freed k_itimer pages.  A keeper death (reboot / adb-root switch)
# makes init reap them and the kernel panics in release_task() -> rb_next().
# koz_loader patches the staged manager LKM into a one-shot module that clears
# those cached rb_leftmost pointers before Enforcing is restored.
mark "PRE STEP zombie defuse"
if [ ! -s "$D/parked.txt" ]; then
    mark "defuse skipped (no parked zombies)"
elif [ -x "$D/koz_loader" ]; then
    DEF_OUT=$("$D/koz_loader" 2>&1)
    DRC=$?
    mark "defuse rc=$DRC"
    printf '%s\n' "$DEF_OUT" >> "$L" 2>/dev/null
    printf '%s\n' "$DEF_OUT" | while IFS= read -r ln; do
        [ -n "$ln" ] && mark "defuse $ln"
    done
    case "$DEF_OUT" in
        *"unsupported ksu-base.ko"*) mark "defuse WARN: loader 不支持当前 ksu-base 变体（模板未匹配）";;
    esac
    if grep -q "^kozdfus0 " /proc/modules 2>/dev/null; then
        mark "defuse module present=1"
    else
        mark "defuse module present=0"
        mark "defuse WARN: 僵尸 defuse 未生效（parked 僵尸未化解，keeper 死亡/重启可能 panic），请上报此日志"
        mark "defuse dmesg: $(dmesg 2>/dev/null | grep -i -E 'kozdfus|duplicate symbol|Modules:' | tail -6 | tr '\n' '|')"
    fi
else
    mark "defuse loader missing"
fi
mark "STEP zombie defuse done"

mark "STEP selinux enforce"
setenforce 1 2>&1
echo "setenforce_rc=$?"
if [ "$(getenforce 2>/dev/null)" != "Enforcing" ]; then
    echo 1 > /sys/fs/selinux/enforce 2>&1
    echo "enforce_write_rc=$?"
fi
mark "enforce_after=$(getenforce 2>/dev/null)"
mark "STEP selinux done"

# ---- native log cleanup already done at stage start ----

# 最后再补一次 KozRoot UID 授权：管理器注册/动态管理器 set-hash 可能清空
# 早先的 authorized appid，应用内 su / 软重启会因此失效。
if [ -n "$AU" ]; then
    "$KS" dynamic grant "$AU" >/dev/null 2>&1
    mark "final app dynamic grant rc=$?"
fi

# ---- boot-scoped manager marker (App reads this; KSU may hide /proc/modules) ----
# boot_id survives a framework soft reboot, so the App can tell "root still alive
# in this kernel boot" and must not start auto-root / Fluid Cloud again.
BOOTID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n')
MVER=$(cat "$D/manager_ver.txt" 2>/dev/null | head -1)
if [ -n "$BOOTID" ]; then
    mkdir -p /data/local/tmp/koznroot 2>/dev/null
    chmod 777 /data/local/tmp/koznroot 2>/dev/null
    printf '%s\n%s\n%s\n%s\n' "$BOOTID" "$MT" "$MGR" "$MVER" > /data/local/tmp/koznroot/manager_active 2>/dev/null
    chmod 644 /data/local/tmp/koznroot/manager_active 2>/dev/null
    mark "manager marker: boot=$BOOTID type=$MT pkg=$MGR"
fi

# ---- fixed-path soft-reboot watcher (inotifyd, zero polling) ---------------
# FIFO 在本机被 SELinux 拒绝（root 创建后 shell 无法写，shell 也无法 mkfifo），
# 所以改用普通请求文件 + inotifyd 的 close-write 事件：完全阻塞等待，
# 没有 sleep 轮询、没有定时唤醒。
mark "STEP softreboot watcher"
W=/data/local/tmp/koznroot/softreboot_watch.sh
H2=/data/local/tmp/koznroot/softreboot_handler.sh
R=/data/local/tmp/koznroot/softreboot.req
P=/data/local/tmp/koznroot/softreboot_watch.pid
H=/data/adb/post-fs-data.d/koz_softreboot.sh
mkdir -p /data/local/tmp/koznroot /data/adb/post-fs-data.d 2>/dev/null
chmod 777 /data/local/tmp/koznroot 2>/dev/null
# 先清掉旧 watcher/inotifyd，避免下面清空/重建请求文件时触发旧 handler 循环
pkill -9 -f /data/local/tmp/koznroot/softreboot_watch.sh 2>/dev/null
pkill -9 -f /data/local/tmp/koznroot/softreboot_handler.sh 2>/dev/null
rm -f "$R" 2>/dev/null
: > "$R" 2>/dev/null
chmod 666 "$R" 2>/dev/null
cat > "$W" <<'WEOF'
#!/system/bin/sh
R=/data/local/tmp/koznroot/softreboot.req
H2=/data/local/tmp/koznroot/softreboot_handler.sh
while true; do
    # inotifyd 阻塞等 close-write 事件；没有请求时零 CPU、零定时唤醒
    inotifyd "$H2" "$R:w" 2>/dev/null
    RC=$?
    [ $RC -ne 0 ] && sleep 1
done
WEOF
cat > "$H2" <<'HEOF'
#!/system/bin/sh
R=/data/local/tmp/koznroot/softreboot.req
P=/data/local/tmp/koznroot/softreboot_watch.pid
L=/data/local/tmp/koz_soft_reboot.log
rm -f "$P"
# 不能在这里 truncate $R：inotifyd 监听 close-write，清零会再次触发自己，
# 导致无限软重启循环/黑屏。请求文件只追加，软重启后由 post-fs-data 钩子清空。
echo "watch-request uptime=$(cut -d' ' -f1 /proc/uptime)" >> "$L"
/data/adb/ksud soft-reboot >> "$L" 2>&1
HEOF
chmod 755 "$W" "$H2" 2>/dev/null
# 软重启后 ksud 会执行 post-fs-data.d；boot_id 必须与当前临时 root marker
# 一致才重启 watcher，避免真重启后残留脚本误触发。
cat > "$H" <<'HEOF'
#!/system/bin/sh
B=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r\n')
M=$(head -n1 /data/local/tmp/koznroot/manager_active 2>/dev/null)
[ -n "$B" ] && [ "$B" = "$M" ] || exit 0
W=/data/local/tmp/koznroot/softreboot_watch.sh
[ -x "$W" ] || exit 0
# 多个 post-fs-data 并发执行时只允许一个 hook 进入，避免拉起多个 watcher。
exec 9>/data/local/tmp/koznroot/watcher.lock
flock -n 9 || exit 0
# 必须先杀旧 watcher/inotifyd，再清空请求文件；否则清空会触发旧 handler
# 再次执行 ksud soft-reboot，形成软重启循环/黑屏。
pkill -9 -f /data/local/tmp/koznroot/softreboot_watch.sh 2>/dev/null
pkill -9 -f /data/local/tmp/koznroot/softreboot_handler.sh 2>/dev/null
R=/data/local/tmp/koznroot/softreboot.req
rm -f "$R" 2>/dev/null
: > "$R" 2>/dev/null
chmod 666 "$R" 2>/dev/null
P=/data/local/tmp/koznroot/softreboot_watch.pid
rm -f "$P" 2>/dev/null
setsid /system/bin/sh "$W" >/dev/null 2>&1 < /dev/null &
echo $! > "$P"
HEOF
chmod 755 "$H" 2>/dev/null
chown root:root "$H" 2>/dev/null
# 防止上一次 root 会话遗留的 watcher/inotifyd 同时响应
pkill -9 -f /data/local/tmp/koznroot/softreboot_watch.sh 2>/dev/null
pkill -9 -f /data/local/tmp/koznroot/softreboot_handler.sh 2>/dev/null
rm -f "$P" 2>/dev/null
setsid /system/bin/sh "$W" >/dev/null 2>&1 < /dev/null &
echo $! > "$P" 2>/dev/null
mark "softreboot watcher pid=$(cat "$P" 2>/dev/null)"
mark "softreboot hook=$H"
mark "STEP softreboot watcher done"

echo ROOT_STAGE_OK > "$D/root_stage.ok"
chmod 644 "$D/root_stage.ok"
mark "STAGE done"

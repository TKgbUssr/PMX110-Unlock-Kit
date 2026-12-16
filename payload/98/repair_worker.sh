#!/system/bin/sh
# Root repair worker (file-polling). Re-registers the current manager APK signature
# with whatever dynamic-manager command the loaded ksud supports.
# Request:  echo "pkg apkpath [size] [hash]" > $RD/repair.req
# Result:   $RD/repair.result  ("OK ..." / "FAIL ..." )
RD=${1:-/data/local/tmp/koznroot_repair}
REQ=$RD/repair.req
RES=$RD/repair.result
LOG=$RD/repair.log
KS=/data/adb/ksud

while true; do
    if [ -f "$REQ" ]; then
        LINE=$(cat "$REQ" 2>/dev/null | head -1)
        rm -f "$REQ" 2>/dev/null
        MPKG=$(echo "$LINE" | cut -d' ' -f1)
        MAPK=$(echo "$LINE" | cut -d' ' -f2)
        MSIZE=$(echo "$LINE" | cut -d' ' -f3)
        MHASH=$(echo "$LINE" | cut -d' ' -f4)

        if [ "$LINE" = "SOFT_REBOOT" ] || [ "$MPKG" = "SOFT_REBOOT" ]; then
            echo "BEGIN SOFT_REBOOT" >> "$LOG" 2>/dev/null
            printf '%s\n' "OK SOFT_REBOOT" > "$RES" 2>/dev/null
            (
                sleep 0.3
                SR_LOG=/data/local/tmp/koz_soft_reboot.log
                rm -f "$SR_LOG" 2>/dev/null
                chmod 755 "$KS" 2>/dev/null
                USED_KSUD=0
                if [ -x /data/adb/ksud ]; then
                    timeout 45 /data/adb/ksud soft-reboot >"$SR_LOG" 2>&1
                    RC=$?
                    echo "ksud soft-reboot rc=$RC out=$(cat "$SR_LOG" 2>/dev/null | tr '\n' '|')" >> "$LOG" 2>/dev/null
                    if [ $RC -eq 0 ] && ! grep -q "skip soft_reboot" "$SR_LOG" 2>/dev/null; then
                        USED_KSUD=1
                    fi
                fi
                if [ "$USED_KSUD" = "0" ]; then
                    echo "fallback: full reboot (zygote-only restart causes half-boot on ColorOS 17)" >> "$LOG" 2>/dev/null
                    sleep 10
                    /system/bin/reboot 2>/dev/null
                fi
                echo "END SOFT_REBOOT used_ksud=$USED_KSUD" >> "$LOG" 2>/dev/null
            ) >/dev/null 2>&1 &
            continue
        fi

        if [ "$MPKG" = "EXEC" ]; then
            CMD=$(echo "$LINE" | cut -d' ' -f2-)
            echo "EXEC: $CMD" >> "$LOG" 2>/dev/null
            eval "$CMD" >> "$LOG" 2>&1
            RC=$?
            printf 'OK rc=%s\n' "$RC" > "$RES" 2>/dev/null
            continue
        fi

        if [ -n "$MPKG" ]; then
            echo "BEGIN pkg=$MPKG apk=$MAPK size=$MSIZE hash=$MHASH" >> "$LOG" 2>/dev/null
            if [ -z "$MAPK" ]; then
                MAPK=$(timeout 3 pm path "$MPKG" 2>/dev/null | head -1 | cut -d: -f2)
            fi
            if [ -n "$MSIZE" ] && [ -n "$MHASH" ]; then
                SIZE=$((MSIZE)) 2>/dev/null
                HASH=$MHASH
                echo "CERT from app: size=$SIZE hash=$HASH" >> "$LOG" 2>/dev/null
            else
                SIG=$(timeout 8 "$KS" debug get-sign "$MAPK" 2>&1)
                echo "SIG=$SIG" >> "$LOG" 2>/dev/null
                SIZE=$(echo "$SIG" | sed -n 's/.*size: \([0-9a-fA-Fx]*\),.*/\1/p')
                HASH=$(echo "$SIG" | sed -n 's/.*hash: \([0-9a-fA-F]*\)$/\1/p')
                if [ -n "$SIZE" ]; then
                    SIZE=$((SIZE)) 2>/dev/null
                    [ -z "$SIZE" ] && SIZE=""
                fi
            fi
            if [ -z "$SIZE" ] || [ -z "$HASH" ]; then
                OUT_MSG="FAIL get-sign pkg=$MPKG apk=$MAPK"
            else
                TRY=""
                OK=0
                # SukiSU style
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" manager add "$MPKG" "$SIZE" "$HASH" 2>&1); RC=$?
                    TRY="$TRY | manager add rc=$RC"
                    if [ $RC -eq 0 ]; then
                        timeout 8 "$KS" manager set-enabled true >/dev/null 2>&1
                        OK=1
                    fi
                fi
                # FinaSU style: set-hash -> dynamic grant <appid>
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" dynamic set-hash "$SIZE" "$HASH" 2>&1); RC=$?
                    TRY="$TRY | dynamic set-hash rc=$RC: $OUT"
                    if [ $RC -eq 0 ]; then
                        PKGUID=$(pm list packages -U --user 0 2>/dev/null | grep "package:$MPKG " | head -1 | sed -n 's/.*uid:\([0-9]*\).*/\1/p')
                        [ -z "$PKGUID" ] && PKGUID=$(stat -c %u /data/data/"$MPKG" 2>/dev/null)
                        APPID=""
                        [ -n "$PKGUID" ] && APPID=$((PKGUID % 100000))
                        TRY="$TRY | uid=$PKGUID appid=$APPID"
                        if [ -n "$APPID" ]; then
                            OUT2=$(timeout 8 "$KS" dynamic grant "$APPID" 2>&1); RC2=$?
                            TRY="$TRY | dynamic grant rc=$RC2: $OUT2"
                            [ $RC2 -eq 0 ] && OK=1
                        else
                            OK=1
                        fi
                    fi
                fi
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" dynamic set-apk "$MAPK" 2>&1); RC=$?
                    TRY="$TRY | dynamic set-apk rc=$RC: $OUT"
                    [ $RC -eq 0 ] && OK=1
                fi
                # BakaSU style
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" kernel dynamic-manager set "$SIZE" "$HASH" 2>&1); RC=$?
                    TRY="$TRY | kernel dynamic-manager set rc=$RC: $OUT"
                    [ $RC -eq 0 ] && OK=1
                fi
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" kernel dynamic-manager set-apk "$MAPK" 2>&1); RC=$?
                    TRY="$TRY | kernel dynamic-manager set-apk rc=$RC: $OUT"
                    [ $RC -eq 0 ] && OK=1
                fi
                # debug fallback (needs CONFIG_KSU_DEBUG kernel)
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" debug set-manager "$SIZE" "$HASH" 2>&1); RC=$?
                    TRY="$TRY | debug set-manager rc=$RC: $OUT"
                    [ $RC -eq 0 ] && OK=1
                fi
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" debug set-manager-apk "$MAPK" 2>&1); RC=$?
                    TRY="$TRY | debug set-manager-apk rc=$RC: $OUT"
                    [ $RC -eq 0 ] && OK=1
                fi
                if [ $OK -eq 0 ]; then
                    OUT=$(timeout 8 "$KS" late-load --package-name "$MPKG" 2>&1); RC=$?
                    TRY="$TRY | late-load rc=$RC: $OUT"
                    [ $RC -eq 0 ] && OK=1
                fi
                echo "TRYS:$TRY" >> "$LOG" 2>/dev/null
                if [ $OK -eq 1 ]; then
                    OUT_MSG="OK pkg=$MPKG size=$SIZE"
                else
                    OUT_MSG="FAIL no supported manager command$TRY"
                fi
            fi
            touch "$RES" 2>/dev/null
            chmod 666 "$RES" "$LOG" 2>/dev/null
            printf '%s\n' "$OUT_MSG" > "$RES" 2>/dev/null
            chmod 666 "$RES" "$LOG" 2>/dev/null
            echo "END pkg=$MPKG" >> "$LOG" 2>/dev/null
        fi
    fi
    sleep 2
done

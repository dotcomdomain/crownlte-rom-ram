#!/system/bin/sh
# crownlte TEE T3 stage runner (tee-t3-design.md). Output goes to
# /dev/crownlte/probe.txt = "P;" lines on serial. RAM only, bounded.
# Every line this stage prints starts with "T3 ".
exec >>/dev/crownlte/probe.txt 2>&1
R=/dev/crownlte/tee-t3-run
STAGE=$(cat /dev/crownlte/tee_t3)
echo "T3 stage $STAGE start; software keymaster/HAL masks retained container-wide"

t3_fail() {
    echo "T3 FAIL $*"
    echo "T3 RESULT stage=$STAGE FAIL"
    exit 125
}

# 1. Storage nodes must be invisible (as T2), plus no SCSI pass-through nodes.
if ! ls -1R /dev/block > /dev/crownlte/t3-devblock.txt 2>&1; then
    head -20 /dev/crownlte/t3-devblock.txt
    t3_fail 'cannot list container /dev/block; daemon NOT started'
fi
sd=$(grep -c '^sd' /dev/crownlte/t3-devblock.txt)
byname=$(grep -c '^by-name' /dev/crownlte/t3-devblock.txt)
bsg=$(ls -A /dev/bsg 2>/dev/null | wc -l)
sg=$(ls -d /dev/sg* /dev/bsg?* 2>/dev/null | wc -l)
echo "T3 container /dev/block: sd* nodes=$sd by-name dirs=$byname; /dev/bsg entries=$bsg; /dev/sg* nodes=$sg"
if [ "$sd" != 0 ] || [ "$byname" != 0 ] || [ "$bsg" != 0 ] || [ "$sg" != 0 ]; then
    ls -lR /dev/block /dev/bsg 2>&1 | head -60
    t3_fail 'storage or SCSI pass-through nodes visible in container; daemon NOT started'
fi

# 1b. TEE R1 stages: the read-only RPMB relay must have registered its WSM
# with the secure world before the daemon loads anything (Documentation/
# crownlte/tee-r1.md in the kernel). Other stages run without a relay.
case "$STAGE" in
    r1*) R1=1 ;;
    *) R1=0 ;;
esac
rpmb_kmsg() {
    # relay lines (every request and refusal) and the SWd's own log lines
    dmesg 2>/dev/null | grep -E 'ufs-srpmb|srpmb-ro' | tail -80 | sed 's/^/T3 kmsg-rpmb /'
    dmesg 2>/dev/null | grep -E '(mtk|[0-9a-f]{3})\|' | tail -120 | sed 's/^/T3 kmsg-swd /'
}
# --- r1 gate begin ---
# R1 STOP rule (Sol R1-S3, R2-S3). These kernel/SWd lines end the stage
# before anything else starts: the SWd RPMB/rollback lines the kernel latch
# also watches (r1_stop.h), MCP 32, a UFS guard refusal of SECURITY
# PROTOCOL, and the kernel latch's own lines (not its "armed" line). The
# same list is R1_FATAL in tee-t3-run.c.
R1_FATAL='check magic fail|Initialized magic number|partition ctx loading fail|RPMB work is out of retry_cnt|read data error in LDFW|write error in LDFW|error in CryptoManager F/W|exceed maximum SMC retry count|open session: res 32/|diagnostic rejects SCSI opcode (a2|b5)|tee r1-stop: (LATCHED|refused|trigger)'
r1_fatal() {
    dmesg 2>/dev/null | grep -cE "$R1_FATAL"
}
r1_gate() {
    # $1: what is about to start. A quick kmsg scan here, then the runner's
    # R1 STOP gate (sticky STOP, kernel latch armed and clear, relay clean,
    # its own kmsg scan). The runner repeats that gate inside every client
    # launch after the namespace setup, and the kernel latch refuses any
    # open that slips past both (Sol review R2-S3).
    fatal=$(r1_fatal)
    echo "T3 R1 gate before $1: fatal kmsg lines=$fatal"
    if [ "$fatal" != 0 ]; then
        dmesg 2>/dev/null | grep -E "$R1_FATAL" | tail -20 | sed 's/^/T3 kmsg-fatal /'
        echo "T3 STOP: fatal kernel/SWd line before $1"
        return 1
    fi
    if ! $R rpmb-gate; then
        echo "T3 STOP: R1 STOP gate refused before $1"
        return 1
    fi
    return 0
}
# --- r1 gate end ---
if [ "$R1" = 1 ]; then
    $R rpmb-wait 60 || { rpmb_kmsg; t3_fail 'RPMB relay not ready; daemon NOT started'; }
fi

# 2. Pre-flight in C: stage, kernel guard + exact DT pins, blob/daemon/client hashes, masks,
# and the relay (R1: ready, no refusal so far; other stages: absent).
$R check || t3_fail 'pre-flight refused; daemon NOT started'

for d in /data/vendor/mcRegistry /data/misc/mcRegistry /data/local/tmp/debugsession; do
    mkdir -p "$d" || t3_fail "mkdir $d"
    chown system:system "$d"
    chmod 0770 "$d"
done
# Passive debugfs files only (never crashdump): private mount as T2.
mkdir -p /dev/crownlte/t3-debug
mount -t debugfs -o ro,nosuid,nodev,noexec debugfs /dev/crownlte/t3-debug
snapshot() {
    echo "T3 registry $1"
    for d in /efs/TEE /efs/prov /data/vendor/mcRegistry /data/misc/mcRegistry; do
        ls -lanR "$d" 2>&1 | head -60
    done
    for f in structs_counters sessions; do
        p=/dev/crownlte/t3-debug/trustonic_tee/$f
        if [ -r "$p" ]; then echo "T3 passive tee $f"; head -c 4096 "$p"; else echo "T3 passive tee $f unavailable"; fi
    done
}
kmsg_guard() {
    # Every kernel guard decision since boot, re-printed on P; with the T3 prefix.
    dmesg 2>/dev/null | grep 'tee session-guard' | sed 's/^/T3 kmsg /' | tail -40
}
snapshot before
kmsg_guard

# 3. Daemon (T2 v5 + this stage's pinned -r preloads only), bounded and traced.
$R supervise daemon 420 /dev/crownlte/tee-t3-daemon.strace daemon &
dsup=$!
ready=0
for n in $(seq 1 60); do
    sleep 1
    kill -0 "$dsup" 2>/dev/null || break
    if logcat -b all -d -v brief 2>/dev/null | grep -q 'TEE is ready'; then ready=1; break; fi
done
case "$STAGE" in a2|r1a|r1b) want_loads=3 ;; b1) want_loads=1 ;; *) want_loads=0 ;; esac
# Blob-path refusals (open-trustlet / admin-load-* / (gp-)open-session-registry,
# i.e. a blob the kernel was asked to map) are fatal; UUID-path (open-session /
# gp-open-session) refusals are the T2 guard working and are reported, as in T2.
blob_refusals() {
    dmesg 2>/dev/null | grep 'tee session-guard' | grep REFUSED | grep -cE 'open-trustlet|admin-load|open-session-registry'
}
session_refusals() {
    dmesg 2>/dev/null | grep 'tee session-guard' | grep REFUSED | grep -cE ' (gp-)?open-session '
}
for n in $(seq 1 10); do
    sleep 1
    loads=$(dmesg 2>/dev/null | grep 'tee session-guard: admin-load-driver' | grep -c ': allowed')
    [ "$loads" -ge "$want_loads" ] && break
done
sleep 2
logcat -b all -d -v brief 2>&1 | grep -E 'McDaemon|MobiCore|mcDriver|TEE is ready' | tail -40 | sed 's/^/T3 logcat /'
kmsg_guard
loads=$(dmesg 2>/dev/null | grep 'tee session-guard: admin-load-driver' | grep -c ': allowed')
refused=$(blob_refusals)
echo "T3 daemon ready=$ready driver_loads_allowed=$loads (want $want_loads) blob_refusals=$refused session_refusals=$(session_refusals)"
[ "$R1" = 1 ] && $R rpmb-stats after-driver-loads
stop_daemon() {
    kill -TERM "$dsup" 2>/dev/null
    wait "$dsup"
    echo "T3 daemon supervisor status=$?"
}
rpmb_end() {
    # The R1 counters at the end, also into the kernel log (kmsg survives in
    # pmsg/serial): refusals by type, guard refusals, OUT == served reads.
    $R rpmb-stats end > /dev/crownlte/t3-rpmb-end.txt 2>&1
    rpmb_rc=$?
    cat /dev/crownlte/t3-rpmb-end.txt
    while IFS= read -r l; do
        echo "<6>crownlte-romram: $l" > /dev/kmsg
    done < /dev/crownlte/t3-rpmb-end.txt
    return $rpmb_rc
}
if [ "$ready" != 1 ] || [ "$loads" != "$want_loads" ] || [ "$refused" != 0 ]; then
    stop_daemon
    snapshot after
    if [ "$R1" = 1 ]; then rpmb_kmsg; rpmb_end; fi
    t3_fail "daemon not ready or unexpected driver loads/refusals; client NOT started"
fi

# 4. The keymaster helper waits (7.5 s) for this property; set it if the daemon did not.
prop=$(getprop vendor.sys.mobicoredaemon.enable)
echo "T3 vendor.sys.mobicoredaemon.enable=$prop (set by daemon)"
if [ "$prop" != true ]; then
    setprop vendor.sys.mobicoredaemon.enable true
    echo "T3 vendor.sys.mobicoredaemon.enable=$(getprop vendor.sys.mobicoredaemon.enable) (set by runner)"
fi

# 5. The client: private namespace, uid 1000, exact seccomp, bounded and traced.
[ "$STAGE" = b1 ] && echo 'T3 STAGE b1: the client sends ONE gatekeeper VERIFY command (fake uid 0x7ffffff0)'
if [ "$R1" = 1 ] && ! r1_gate 'the keymaster client'; then
    echo 'T3 STOP: keymaster client NOT started; collecting evidence'
    cstatus=126
else
    $R supervise client 90 /dev/crownlte/tee-t3-client.strace client
    cstatus=$?
fi
if [ "$STAGE" = r1b ]; then
    # R1-b: the gatekeeper client only after a clean keymaster client
    # (status 0 and its PASS line) and a clean R1 gate (Sol R1-S3).
    sleep 2
    kmpass=$(grep -cE '^T3 PASS km stage=a0' /dev/crownlte/probe.txt)
    if [ "$cstatus" = 0 ] && [ "$kmpass" -ge 1 ] && r1_gate 'the gatekeeper client'; then
        $R supervise client2 90 /dev/crownlte/tee-t3-client2.strace client 1
        c2=$?
        echo "T3 client2 status=$c2"
        [ "$c2" = 0 ] || cstatus=$c2
    else
        echo "T3 STOP: gatekeeper client NOT started (keymaster client status=$cstatus pass=$kmpass); collecting evidence"
        [ "$cstatus" = 0 ] && cstatus=126
    fi
fi
sleep 3
logcat -b all -d -v brief 2>&1 | grep -E 'keymaster|Keymaster|keystore|MDFPP|McDaemon|McClient|MobiCore|TEE Gatekeeper|gatekeeper' |
    tail -60 | sed 's/^/T3 logcat /'
kmsg_guard

# 6. Whole-trace totals (never truncated): write-type syscalls / write opens.
trace_totals() {
    t=$1
    [ -r "$t" ] || { echo "T3 trace $2 missing"; return; }
    echo "T3 trace $2 lines=$(wc -l < "$t")"
    echo "T3 trace $2 writes to /efs or registry: $(grep -E '^[0-9]+ +(write|pwrite64|writev|fsync)\([0-9]+<[^>]*(/efs|mcRegistry|TbStorage)' "$t" | wc -l)"
    echo "T3 trace $2 successful write-opens: $(grep -E '^[0-9]+ +openat\(.*O_(WRONLY|RDWR|CREAT)' "$t" | grep -vE '= -1 ' | wc -l)"
    grep -E '^[0-9]+ +openat\(.*O_(WRONLY|RDWR|CREAT)' "$t" | grep -vE '= -1 ' | head -20 | sed "s/^/T3 trace $2 wopen /"
    echo "T3 trace $2 EROFS=$(grep -c EROFS "$t") EACCES=$(grep -c EACCES "$t") EPERM=$(grep -c EPERM "$t")"
    echo "T3 trace $2 property_service connects: $(grep -c 'property_service' "$t")"
    grep -E 'mobicore' "$t" | grep -E 'ioctl' | head -60 | sed "s/^/T3 trace $2 /"
}
trace_totals /dev/crownlte/tee-t3-client.strace client
[ "$STAGE" = r1b ] && trace_totals /dev/crownlte/tee-t3-client2.strace client2

# 7. Stop the daemon, totals, after-snapshot, verdict.
sleep 2
stop_daemon
trace_totals /dev/crownlte/tee-t3-daemon.strace daemon
snapshot after
refused=$(blob_refusals)
km=ffffffff00000000000000000000003e
gk=08130000000000000000000000000000
topens() {
    dmesg 2>/dev/null | grep "tee session-guard: open-trustlet uuid=$1 type=3 " | grep -c ': allowed'
}
case "$STAGE" in
    a*) opens=$(topens $km); cpass=$(grep -cE "^T3 PASS km stage=$STAGE" /dev/crownlte/probe.txt) ;;
    b*) opens=$(topens $gk); cpass=$(grep -cE "^T3 PASS gk stage=$STAGE" /dev/crownlte/probe.txt) ;;
    r1a) opens=$(topens $km); cpass=$(grep -cE '^T3 PASS km stage=a0' /dev/crownlte/probe.txt) ;;
    r1b)
        o1=$(topens $km); o2=$(topens $gk)
        opens=$([ "$o1" -ge 1 ] && [ "$o2" -ge 1 ] && echo $((o1 + o2)) || echo 0)
        p1=$(grep -cE '^T3 PASS km stage=a0' /dev/crownlte/probe.txt)
        p2=$(grep -cE '^T3 PASS gk stage=b0' /dev/crownlte/probe.txt)
        cpass=$([ "$p1" -ge 1 ] && [ "$p2" -ge 1 ] && echo $((p1 + p2)) || echo 0)
        ;;
esac
efsw=$(grep -E '^[0-9]+ +(write|pwrite64|writev|fsync)\([0-9]+<[^>]*/efs' /dev/crownlte/tee-t3-client.strace /dev/crownlte/tee-t3-client2.strace /dev/crownlte/tee-t3-daemon.strace 2>/dev/null | wc -l)
echo "T3 summary stage=$STAGE client_status=$cstatus client_pass=$cpass trustlet_opens_allowed=$opens blob_refusals=$refused session_refusals=$(session_refusals) efs_writes=$efsw"
rpmb_ok=0
if [ "$R1" = 1 ]; then
    rpmb_kmsg
    fatal=$(r1_fatal)
    echo "T3 R1 fatal kmsg lines=$fatal"
    echo "T3 r1-stop kernel (end): $(cat /sys/module/mcDrvModule/parameters/r1_stop 2>&1)"
    dmesg 2>/dev/null | grep -E "$R1_FATAL" | tail -20 | sed 's/^/T3 kmsg-fatal /'
    rpmb_end && [ "$fatal" = 0 ] && rpmb_ok=1
else
    rpmb_ok=1
fi
if [ "$cstatus" = 0 ] && [ "$cpass" -ge 1 ] && [ "$opens" -ge 1 ] && [ "$refused" = 0 ] && [ "$efsw" = 0 ] && [ "$rpmb_ok" = 1 ]; then
    echo "T3 RESULT stage=$STAGE PASS"
    [ "$R1" = 1 ] && echo "<6>crownlte-romram: T3 RESULT stage=$STAGE PASS" > /dev/kmsg
else
    echo "T3 RESULT stage=$STAGE FAIL"
    [ "$R1" = 1 ] && echo "<6>crownlte-romram: T3 RESULT stage=$STAGE FAIL" > /dev/kmsg
fi

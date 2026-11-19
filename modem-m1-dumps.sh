#!/bin/bash
# crownlte modem M1: kmsg dumps and modem samples over the trial's own adb
# link (RUN-SHEET "M1: how to run" step 4; Sol 6.2 R5 S33, S34).
#
# usage (PC, Git Bash, a second window; start it as soon as modem-m1-run.sh
# prints "running run-trial.sh on <run dir>"):
#   bash modem-m1-dumps.sh <run dir>
#
# 1. Transport (S34): connects only through the NCM helper romram-adb.ps1
#    (it waits for the trial's adbd at [fe80::1%<if>]:5555 or
#    169.254.42.1:5555, connects and runs `adb root`) and then addresses
#    every command with `adb -s <that endpoint>`. ANDROID_SERIAL is ignored
#    (unset, and -s overrides it). The endpoint must be one of those two
#    NCM forms; the 4.9 phone's USB serial PHONE_SERIAL is refused.
# 2. Before the first dump: `uname -r` must be 6.12.* and `id -u` 0 on that
#    endpoint. Every later command repeats the check in its own output
#    (first line "@m1d uname=... uid=..."), so a dump can only come from the
#    trial kernel as root.
# 3. Loop: a sample (uptime, modem_state, the mcu_ipc/cp_fail/cp_wdt
#    interrupt lines) and a dump (`timeout 3 cat /dev/kmsg`: the whole
#    kernel ring, no CP or user text) every 15-50 s: half the span the
#    previous dump held, so consecutive dumps overlap. Each dump's kmsg
#    sequence range and the last `alive` heartbeat's cache_dropped and
#    kmsg_lost are logged; an increase of cache_dropped (the serial capture
#    lost bytes) and a sequence range the dumps do not join (a coverage gap)
#    are logged as WARN lines.
# 4. Stops when the trial disconnects (get-state not "device", or the
#    kernel is no longer 6.12), after 3 failed iterations in a row, or after
#    CROWNLTE_M1D_MAXRUN seconds (900). Then `adb disconnect <endpoint>`.
# 5. Output, all in <run dir>/m1-adb/: connect.log
#    (the helper's output), kmsg-NN.txt and sample-NN.txt (stdout of each
#    command; stderr in .err), dumps.log (every command with its status and
#    the parsed values), summary.txt. Started again for the same run, it
#    writes m1-adb-2/ ... m1-adb-9/ (never into an existing one). Nothing of
#    the kmsg text is printed on the terminal.
# Exit: 0 at least one valid dump; 1 refused before any dump (no trial adb,
# wrong endpoint, wrong kernel, not root, bad run dir); 2 connected but no
# valid dump.
# CROWNLTE_M1D_ADB, _PS, _HELPER, _WAIT, _MAXRUN, _SLEEPMAX and _SLEEPMIN
# exist for the host test (modem-m1-dumps-test.sh); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
unset ANDROID_SERIAL
A=${CROWNLTE_M1D_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
PS=${CROWNLTE_M1D_PS:-powershell.exe}
HELPER=${CROWNLTE_M1D_HELPER:-/c/Users/Patrick/tools/trial-romram-20261104/romram-adb.ps1}
WAIT=${CROWNLTE_M1D_WAIT:-600}
MAXRUN=${CROWNLTE_M1D_MAXRUN:-900}
SLEEPMAX=${CROWNLTE_M1D_SLEEPMAX:-50}
SLEEPMIN=${CROWNLTE_M1D_SLEEPMIN:-15}
USB49=PHONE_SERIAL
log() { echo "[$(date +%H:%M:%S)] modem-m1-dumps: $*"; }

RUN=${1:-}
[ -n "$RUN" ] && [ -d "$RUN" ] || { log "refused: usage: modem-m1-dumps.sh <run dir of modem-m1-run.sh>"; exit 1; }
case "$(basename "$RUN")" in run-*) ;; *) log "refused: $RUN is not a modem-m1-run.sh run-<time> directory"; exit 1 ;; esac
O=
for s in "" -2 -3 -4 -5 -6 -7 -8 -9; do	# a series started again for the same run: m1-adb-2 ...
	[ -e "$RUN/m1-adb$s" ] && continue
	mkdir "$RUN/m1-adb$s" 2>/dev/null && O=$RUN/m1-adb$s
	break
done
[ -n "$O" ] || { log "refused: cannot create a new m1-adb directory in $RUN"; exit 1; }
L=$O/dumps.log
note() { log "$*"; echo "[$(date +%H:%M:%S)] $*" >> "$L"; }
[ -x "$A" ] || [ -f "$A" ] || { note "refused: adb $A missing"; exit 1; }
[ -f "$HELPER" ] || { note "refused: NCM helper $HELPER missing"; exit 1; }

# ---- 1. connect through the NCM helper --------------------------------------
HW=$HELPER
command -v cygpath >/dev/null 2>&1 && HW=$(cygpath -w "$HELPER")
note "waiting up to ${WAIT}s for the trial's adb over NCM (romram-adb.ps1 -Root)"
"$PS" -NoProfile -ExecutionPolicy Bypass -File "$HW" -TimeoutSec "$WAIT" -Root > "$O/connect.log" 2>&1
hrc=$?
E=$(tr -d '\r' < "$O/connect.log" | sed -n 's/.*PASS adb device \(.*\)$/\1/p' | tail -1)
note "helper rc=$hrc endpoint='$E'"
[ "$hrc" = 0 ] || { note "refused: no trial adb over NCM (helper rc=$hrc; see connect.log)"; exit 1; }
if [ "$E" = "$USB49" ] || ! [[ $E =~ ^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$ ]]; then
	note "refused: endpoint '$E' is not the trial's NCM adbd"
	exit 1
fi
a() { timeout 40 "$A" -s "$E" "$@"; }
HDR='read u r < /proc/uptime; echo "@m1d uname=$(uname -r) uid=$(id -u) up=$u"'
hdr_ok() { # file: the first line proves the trial kernel and root
	head -1 "$1" | tr -d '\r' | grep -Eq '^@m1d uname=6\.12\.[^ ]+ uid=0 up=[0-9.]+$'
}

# ---- 2. trial kernel and root ----------------------------------------------
check_id() {
	a shell "$HDR" > "$O/id.txt" 2> "$O/id.err"
	local rc=$?
	echo "[$(date +%H:%M:%S)] cmd id rc=$rc: $(head -1 "$O/id.txt" | tr -d '\r')" >> "$L"
	hdr_ok "$O/id.txt"
}
if ! check_id; then
	if head -1 "$O/id.txt" | tr -d '\r' | grep -Eq '^@m1d uname=6\.12\.[^ ]+ uid=[1-9]'; then
		note "not root yet: adb root on $E"
		a root >> "$L" 2>&1
		sleep 4
		timeout 20 "$A" connect "$E" >> "$L" 2>&1
		sleep 2
	fi
	check_id || { note "refused: $E is not the 6.12 trial kernel with a root shell ($(head -1 "$O/id.txt" | tr -d '\r'))"; timeout 20 "$A" disconnect "$E" >/dev/null 2>&1; exit 1; }
fi
note "endpoint $E: $(head -1 "$O/id.txt" | tr -d '\r' | sed 's/^@m1d //')"

# ---- 3. dumps and samples ----------------------------------------------------
SAMPLE="$HDR"'; echo "modem_state=$(cat /sys/devices/platform/10000.mif_pdata/modem_state 2>&1)"; grep -E "mcu_ipc|cp_fail|cp_wdt" /proc/interrupts; echo "@m1d end"'
DUMP="$HDR"'; timeout 3 cat /dev/kmsg; echo "@m1d cat_rc=$?"'
START=$(date +%s)
i=0; good=0; bad=0; reason=; prev_last=; prev_drop=; five=; five_desc=
gaps=0; drops=0
while :; do
	if [ $(( $(date +%s) - START )) -ge "$MAXRUN" ]; then reason="time limit ${MAXRUN}s"; break; fi
	i=$((i + 1)); n=$(printf %02d "$i")
	S=$O/sample-$n.txt; K=$O/kmsg-$n.txt
	a shell "$SAMPLE" > "$S" 2> "$S.err"; src=$?
	a shell "$DUMP" > "$K" 2> "$K.err"; krc=$?
	sok=0; kok=0
	hdr_ok "$S" && tr -d '\r' < "$S" | grep -q '^@m1d end$' && sok=1
	crc=$(tr -d '\r' < "$K" | sed -n 's/^@m1d cat_rc=\([0-9]*\)$/\1/p' | tail -1)
	nrec=$(tr -d '\r' < "$K" | grep -Ec '^[0-9]+,[0-9]+,[0-9]+,')
	hdr_ok "$K" && { [ "$crc" = 124 ] || [ "$crc" = 0 ]; } && [ "$nrec" -gt 0 ] && kok=1
	up=$(head -1 "$S" | tr -d '\r' | sed -n 's/.* up=\([0-9.]*\)$/\1/p')
	ms=$(tr -d '\r' < "$S" | sed -n 's/^modem_state=//p' | head -1)
	echo "[$(date +%H:%M:%S)] cmd sample-$n rc=$src valid=$sok up=$up modem_state=$ms" >> "$L"
	if [ "$sok" = 1 ] && [ -z "$five" ] && awk -v u="$up" 'BEGIN { exit !(u >= 300) }'; then
		five=$n
		five_desc="sample-$n, uptime ${up} s, modem_state=$ms"
		note "five-minute sample: sample-$n at uptime ${up}s: modem_state=$ms"
	fi
	if [ "$kok" = 1 ]; then
		good=$((good + 1)); bad=0
		read -r first last fup lup <<< "$(tr -d '\r' < "$K" | awk -F, '/^[0-9]+,[0-9]+,[0-9]+,/ { if (f == "") { f = $2; fu = $3 } l = $2; lu = $3 } END { print f, l, fu, lu }')"
		hb=$(tr -d '\r' < "$K" | grep -o 'crownlte-diag: alive .*cache_dropped=[0-9]* kmsg_lost=[0-9]*' | tail -1)
		drop=$(echo "$hb" | sed -n 's/.*cache_dropped=\([0-9]*\).*/\1/p')
		lost=$(echo "$hb" | sed -n 's/.*kmsg_lost=\([0-9]*\).*/\1/p')
		span=$(awk -v a="$fup" -v b="$lup" 'BEGIN { printf "%.1f", (b - a) / 1e6 }')
		echo "[$(date +%H:%M:%S)] cmd kmsg-$n rc=$krc cat_rc=$crc records=$nrec seq=$first-$last span=${span}s cache_dropped=${drop:-?} kmsg_lost=${lost:-?}" >> "$L"
		log "dump $n: $nrec records, seq $first-$last (${span}s), cache_dropped=${drop:-?} kmsg_lost=${lost:-?}"
		if [ -n "$prev_last" ] && [ "$first" -gt $((prev_last + 1)) ]; then
			gaps=$((gaps + 1))
			note "WARN dump coverage gap: kmsg seq $((prev_last + 1))-$((first - 1)) is in no dump"
		fi
		if [ -n "$drop" ] && [ -n "$prev_drop" ] && [ "$drop" -gt "$prev_drop" ]; then
			drops=$((drops + 1))
			note "WARN cache_dropped $prev_drop -> $drop: the serial capture lost bytes since dump $(printf %02d $((i - 1))) (kernel records: covered where these dumps join; logcat L; frames: not covered)"
		elif [ -n "$drop" ] && [ -z "$prev_drop" ] && [ "$drop" -gt 0 ]; then
			drops=$((drops + 1))
			note "WARN cache_dropped already $drop at the first dump: the serial capture lost bytes before it"
		fi
		[ -n "$drop" ] && prev_drop=$drop
		prev_last=$last
		wait_s=$(awk -v s="$span" -v lo="$SLEEPMIN" -v hi="$SLEEPMAX" 'BEGIN { w = int(s / 2) - 3; if (w > hi) w = hi; if (w < lo) w = lo; print w }')
	else
		bad=$((bad + 1))
		echo "[$(date +%H:%M:%S)] cmd kmsg-$n rc=$krc cat_rc=${crc:-none} records=$nrec INVALID" >> "$L"
		st=$(timeout 20 "$A" -s "$E" get-state 2>/dev/null | tr -d '\r')
		if [ "$st" != device ]; then reason="trial disconnected (get-state '${st:-none}')"; break; fi
		if head -1 "$K" | tr -d '\r' | grep -q '^@m1d uname=' && ! hdr_ok "$K"; then
			reason="the endpoint no longer runs the trial kernel as root ($(head -1 "$K" | tr -d '\r'))"; break
		fi
		[ "$bad" -ge 3 ] && { reason="3 failed iterations in a row"; break; }
		note "WARN dump $n invalid (rc=$krc cat_rc=${crc:-none} records=$nrec); retrying"
		wait_s=$SLEEPMIN
	fi
	sleep "$wait_s"
done
timeout 20 "$A" disconnect "$E" >/dev/null 2>&1

# ---- 4. summary -----------------------------------------------------------------
{
	echo "endpoint: $E"
	echo "kernel/root: $(head -1 "$O/id.txt" | tr -d '\r' | sed 's/^@m1d //')"
	echo "iterations: $i; valid dumps: $good; stop: $reason"
	echo "five-minute sample: ${five_desc:-none (no valid sample at uptime >= 300 s)}"
	echo "dump coverage gaps (WARN): $gaps; cache_dropped increases (WARN): $drops"
	grep 'cmd kmsg-' "$L" | sed 's/^\[[0-9:]*\] cmd //'
} > "$O/summary.txt"
note "stopped: $reason; $good valid dumps, $gaps coverage gaps, $drops cache_dropped increases (summary: $O/summary.txt)"
[ "$good" -gt 0 ] && exit 0
exit 2

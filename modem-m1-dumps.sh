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
# Few processes per iteration (Git Bash pays about 0.1 s per process start):
# timestamps, header checks and arithmetic are bash builtins, and each
# command's output is parsed by one awk.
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
log() { printf '[%(%H:%M:%S)T] modem-m1-dumps: %s\n' -1 "$*"; }

RUN=${1:-}
[ -n "$RUN" ] && [ -d "$RUN" ] || { log "refused: usage: modem-m1-dumps.sh <run dir of modem-m1-run.sh>"; exit 1; }
b=${RUN%/}; b=${b##*/}
case "$b" in run-*) ;; *) log "refused: $RUN is not a modem-m1-run.sh run-<time> directory"; exit 1 ;; esac
O=
for s in "" -2 -3 -4 -5 -6 -7 -8 -9; do	# a series started again for the same run: m1-adb-2 ...
	[ -e "$RUN/m1-adb$s" ] && continue
	mkdir "$RUN/m1-adb$s" 2>/dev/null && O=$RUN/m1-adb$s
	break
done
[ -n "$O" ] || { log "refused: cannot create a new m1-adb directory in $RUN"; exit 1; }
L=$O/dumps.log
stamp() { printf '[%(%H:%M:%S)T] %s\n' -1 "$*" >> "$L"; }
note() { log "$*"; stamp "$*"; }
[ -x "$A" ] || [ -f "$A" ] || { note "refused: adb $A missing"; exit 1; }
[ -f "$HELPER" ] || { note "refused: NCM helper $HELPER missing"; exit 1; }

# ---- 1. connect through the NCM helper --------------------------------------
HW=$HELPER
command -v cygpath >/dev/null 2>&1 && HW=$(cygpath -w "$HELPER")
note "waiting up to ${WAIT}s for the trial's adb over NCM (romram-adb.ps1 -Root)"
"$PS" -NoProfile -ExecutionPolicy Bypass -File "$HW" -TimeoutSec "$WAIT" -Root > "$O/connect.log" 2>&1
hrc=$?
E=
while IFS= read -r l || [ -n "$l" ]; do
	l=${l%$'\r'}
	[[ $l == *"PASS adb device "* ]] && E=${l##*PASS adb device }
done < "$O/connect.log"
note "helper rc=$hrc endpoint='$E'"
[ "$hrc" = 0 ] || { note "refused: no trial adb over NCM (helper rc=$hrc; see connect.log)"; exit 1; }
if [ "$E" = "$USB49" ] || ! [[ $E =~ ^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$ ]]; then
	note "refused: endpoint '$E' is not the trial's NCM adbd"
	exit 1
fi
a() { timeout 40 "$A" -s "$E" "$@"; }
HDR='read u r < /proc/uptime; echo "@m1d uname=$(uname -r) uid=$(id -u) up=$u"'
HDR_RE='^@m1d uname=6\.12\.[^ ]+ uid=0 up=[0-9.]+$'	# the trial kernel, root
ROOTLESS_RE='^@m1d uname=6\.12\.[^ ]+ uid=[1-9]'	# the trial kernel, not root yet
line1() { L1=; IFS= read -r L1 < "$1" 2>/dev/null; L1=${L1%$'\r'}; }	# L1 = the file's first line
hdr_ok() { line1 "$1"; [[ $L1 =~ $HDR_RE ]]; }	# the first line proves the trial kernel and root

# ---- 2. trial kernel and root ----------------------------------------------
check_id() {
	a shell "$HDR" > "$O/id.txt" 2> "$O/id.err"
	local rc=$?
	line1 "$O/id.txt"
	stamp "cmd id rc=$rc: $L1"
	hdr_ok "$O/id.txt"
}
if ! check_id; then
	if [[ $L1 =~ $ROOTLESS_RE ]]; then
		note "not root yet: adb root on $E"
		a root >> "$L" 2>&1
		sleep 4
		timeout 20 "$A" connect "$E" >> "$L" 2>&1
		sleep 2
	fi
	check_id || { note "refused: $E is not the 6.12 trial kernel with a root shell ($L1)"; timeout 20 "$A" disconnect "$E" >/dev/null 2>&1; exit 1; }
fi
ID=${L1#@m1d }
note "endpoint $E: $ID"

# ---- 3. dumps and samples ----------------------------------------------------
SAMPLE="$HDR"'; echo "modem_state=$(cat /sys/devices/platform/10000.mif_pdata/modem_state 2>&1)"; grep -E "mcu_ipc|cp_fail|cp_wdt" /proc/interrupts; echo "@m1d end"'
DUMP="$HDR"'; timeout 3 cat /dev/kmsg; echo "@m1d cat_rc=$?"'
# sample: "<end marker 0|1> <uptime> <modem_state...>"
SAWK='{ sub(/\r$/, "") }
NR == 1 && match($0, / up=[0-9.]+$/) { u = substr($0, RSTART + 4) }
/^modem_state=/ && !m { m = 1; ms = substr($0, 13) }
$0 == "@m1d end" { e = 1 }
END { print e + 0, (u == "" ? "-" : u), (m ? ms : "-") }'
# dump: "<cat_rc> <records> <first seq> <last seq> <first us> <last us> <cache_dropped> <kmsg_lost>"
KAWK='{ sub(/\r$/, "") }
/^[0-9]+,[0-9]+,[0-9]+,/ { split($0, r, ","); if (!n) { f = r[2]; fu = r[3] } l = r[2]; lu = r[3]; n++ }
/crownlte-diag: alive .*cache_dropped=[0-9]+ kmsg_lost=[0-9]+/ {
	d = $0; sub(/.*cache_dropped=/, "", d); sub(/[^0-9].*/, "", d)
	k = $0; sub(/.*kmsg_lost=/, "", k); sub(/[^0-9].*/, "", k) }
/^@m1d cat_rc=[0-9]+$/ { c = substr($0, 13) }
END { print (c == "" ? "none" : c), n + 0, (n ? f : "-"), (n ? l : "-"), (n ? fu : "-"), (n ? lu : "-"), (d == "" ? "-" : d), (k == "" ? "-" : k) }'
START=$SECONDS
i=0; good=0; bad=0; reason=; prev_last=; prev_drop=; five=; five_desc=
gaps=0; drops=0
while :; do
	if [ $((SECONDS - START)) -ge "$MAXRUN" ]; then reason="time limit ${MAXRUN}s"; break; fi
	i=$((i + 1)); printf -v n %02d "$i"
	S=$O/sample-$n.txt; K=$O/kmsg-$n.txt
	a shell "$SAMPLE" > "$S" 2> "$S.err"; src=$?
	a shell "$DUMP" > "$K" 2> "$K.err"; krc=$?
	sok=0; kok=0
	read -r send up ms <<< "$(awk "$SAWK" "$S")"
	read -r crc nrec first last fup lup drop lost <<< "$(awk "$KAWK" "$K")"
	[ "$drop" = - ] && drop=
	[ "$lost" = - ] && lost=
	hdr_ok "$S" && [ "$send" = 1 ] && sok=1
	hdr_ok "$K" && { [ "$crc" = 124 ] || [ "$crc" = 0 ]; } && [ "$nrec" -gt 0 ] && kok=1
	stamp "cmd sample-$n rc=$src valid=$sok up=$up modem_state=$ms"
	if [ "$sok" = 1 ] && [ -z "$five" ] && [[ ${up%%.*} =~ ^[0-9]+$ ]] && [ "${up%%.*}" -ge 300 ]; then
		five=$n
		five_desc="sample-$n, uptime ${up} s, modem_state=$ms"
		note "five-minute sample: sample-$n at uptime ${up}s: modem_state=$ms"
	fi
	if [ "$kok" = 1 ]; then
		good=$((good + 1)); bad=0
		ds=$(( (lup - fup) / 100000 )); span=$((ds / 10)).$((ds % 10))
		stamp "cmd kmsg-$n rc=$krc cat_rc=$crc records=$nrec seq=$first-$last span=${span}s cache_dropped=${drop:-?} kmsg_lost=${lost:-?}"
		log "dump $n: $nrec records, seq $first-$last (${span}s), cache_dropped=${drop:-?} kmsg_lost=${lost:-?}"
		if [ -n "$prev_last" ] && [ "$first" -gt $((prev_last + 1)) ]; then
			gaps=$((gaps + 1))
			note "WARN dump coverage gap: kmsg seq $((prev_last + 1))-$((first - 1)) is in no dump"
		fi
		if [ -n "$drop" ] && [ -n "$prev_drop" ] && [ "$drop" -gt "$prev_drop" ]; then
			drops=$((drops + 1))
			printf -v pn %02d $((i - 1))
			note "WARN cache_dropped $prev_drop -> $drop: the serial capture lost bytes since dump $pn (kernel records: covered where these dumps join; logcat L; frames: not covered)"
		elif [ -n "$drop" ] && [ -z "$prev_drop" ] && [ "$drop" -gt 0 ]; then
			drops=$((drops + 1))
			note "WARN cache_dropped already $drop at the first dump: the serial capture lost bytes before it"
		fi
		[ -n "$drop" ] && prev_drop=$drop
		prev_last=$last
		wait_s=$(( (lup - fup) / 2000000 - 3 ))	# half the span the dump held, less the dump time
		[ "$wait_s" -gt "$SLEEPMAX" ] && wait_s=$SLEEPMAX
		[ "$wait_s" -lt "$SLEEPMIN" ] && wait_s=$SLEEPMIN
	else
		bad=$((bad + 1))
		stamp "cmd kmsg-$n rc=$krc cat_rc=$crc records=$nrec INVALID"
		st=$(timeout 20 "$A" -s "$E" get-state 2>/dev/null); st=${st%$'\r'}
		if [ "$st" != device ]; then reason="trial disconnected (get-state '${st:-none}')"; break; fi
		line1 "$K"
		if [[ $L1 == "@m1d uname="* ]] && ! hdr_ok "$K"; then
			reason="the endpoint no longer runs the trial kernel as root ($L1)"; break
		fi
		[ "$bad" -ge 3 ] && { reason="3 failed iterations in a row"; break; }
		note "WARN dump $n invalid (rc=$krc cat_rc=$crc records=$nrec); retrying"
		wait_s=$SLEEPMIN
	fi
	[ "$wait_s" -gt 0 ] && sleep "$wait_s"
done
timeout 20 "$A" disconnect "$E" >/dev/null 2>&1

# ---- 4. summary -----------------------------------------------------------------
{
	echo "endpoint: $E"
	echo "kernel/root: $ID"
	echo "iterations: $i; valid dumps: $good; stop: $reason"
	echo "five-minute sample: ${five_desc:-none (no valid sample at uptime >= 300 s)}"
	echo "dump coverage gaps (WARN): $gaps; cache_dropped increases (WARN): $drops"
	while IFS= read -r l; do
		[[ $l == *"] cmd kmsg-"* ]] && echo "${l#*] cmd }"
	done < "$L"
} > "$O/summary.txt"
note "stopped: $reason; $good valid dumps, $gaps coverage gaps, $drops cache_dropped increases (summary: $O/summary.txt)"
[ "$good" -gt 0 ] && exit 0
exit 2

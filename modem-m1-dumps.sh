#!/bin/bash
# crownlte modem M1: kmsg dumps and modem samples over the trial's own adb
# link (RUN-SHEET "M1: how to run" step 4; Sol 6.2 R5 S33, S34; R6 S42, S43).
#
# usage (PC, Git Bash; the agent starts it when run-trial.sh, under
# modem-m1-run.sh, prints "capture <n>s + reboot recovery" (R12 S50), with
# the run dir from the wrapper's "running run-trial.sh on <run dir>" line):
#   bash modem-m1-dumps.sh <run dir>
#
# 1. Transport (S34): connects only through the NCM helper romram-adb.ps1,
#    WITHOUT its -Root (it waits for the trial's adbd at [fe80::1%<if>]:5555
#    or 169.254.42.1:5555 and connects), then addresses every command with
#    `adb -s <that endpoint>`. ANDROID_SERIAL is unset and -s overrides it.
#    The endpoint must be one of those two NCM forms; the 4.9 phone's USB
#    serial PHONE_SERIAL is refused.
# 2. Identity before root (S42): on that endpoint, as the unprivileged adb
#    shell, the device tree /model must be the M1 trial DTB's (DTB 716976f5)
#    and `uname -r` 6.12.*; the boot id (/proc/sys/kernel/random/boot_id) is
#    recorded. Only then, if the shell is not root yet, `adb root`; after it
#    the same model, the same boot id, 6.12 and uid 0 are required. If adbd
#    already runs as root (an earlier series), no `adb root` is sent.
# 3. Every later command checks model, boot id, kernel and uid on the phone
#    before it reads anything (no unconditional /dev/kmsg read): its first
#    line is "@m1d model_ok=.. boot=.. uname=.. uid=.. up=..", then either
#    the payload or "@m1d skipped".
# 4. Loop: a sample (uptime, modem_state, the mcu_ipc/cp_fail/cp_wdt lines
#    of /proc/interrupts) and a dump (`timeout 3 cat /dev/kmsg`: the whole
#    kernel ring, no CP or user text) every 15-50 s: half the span the
#    previous dump held, so consecutive dumps overlap. A sample is usable
#    only with modem_state read (an upper-case state, not an error) and at
#    least one mcu_ipc row (R12 S48). The mcu_ipc rate is logged for every
#    interval between consecutive usable samples that are both ONLINE (same
#    boot by the identity check); a pair whose uptime or count does not
#    increase is logged as invalid; WARN at 1000/s or more. Each dump's kmsg
#    sequence range and the `alive` heartbeat's cache_dropped and kmsg_lost
#    are logged; WARN lines for a cache_dropped increase (only a lead:
#    build-71 also counts evicted bytes already sent) and for a coverage gap.
# 5. Budgets (S43): discovery = the helper's wait (CROWNLTE_M1D_WAIT, 600 s);
#    collection = CROWNLTE_M1D_MAXRUN (900 s) from the first sample. Sleeps
#    are capped to the remaining collection time; one iteration can run past
#    the budget by at most its own adb calls (2 x 40 s, plus 20 s for a
#    get-state). Stops when the trial disconnects (get-state not "device"),
#    when the endpoint no longer passes the identity check (the reads are
#    skipped on the phone), after 3 failed iterations in a row, or when the
#    collection budget is spent. Then `adb disconnect <endpoint>`.
# 6. Output, all in <run dir>/m1-adb/: connect.log (the helper's output),
#    id.txt, kmsg-NN.txt and sample-NN.txt (stdout of each command; stderr
#    in .err), dumps.log (every command with its status and the parsed
#    values), summary.txt. Started again for the same run, it writes
#    m1-adb-2/ ... m1-adb-9/ (never into an existing one). Nothing of the
#    kmsg text is printed on the terminal.
# 7. (R12 S50) The helper is bounded as a whole (its wait + 120 s) and runs
#    with -CallTimeoutSec 30 (each of its adb calls bounded); every adb call
#    here is bounded too. On INT/TERM the running command is stopped, only
#    this script's own NCM endpoint is disconnected (taken from the helper's
#    output if discovery was interrupted), the partial summary is written,
#    and it exits 130/143.
# Exit: 0 at least one valid dump; 1 refused before any dump (no trial adb,
# wrong endpoint, not the M1 trial, wrong kernel, not root, bad run dir);
# 2 connected but no valid dump; 130/143 interrupted.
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
WAIT=${CROWNLTE_M1D_WAIT:-600}		# discovery budget
MAXRUN=${CROWNLTE_M1D_MAXRUN:-900}	# collection budget, from the first sample
SLEEPMAX=${CROWNLTE_M1D_SLEEPMAX:-50}
SLEEPMIN=${CROWNLTE_M1D_SLEEPMIN:-15}
USB49=PHONE_SERIAL
# /model of the M1 trial DTB (exynos9810-crownlte-romram-v23a-modem-m1, 716976f5); the M0 DTB differs
MODEL='Samsung Note9 ROM-in-RAM v23a modem m1 (int14 r6 trial + modem_v1 port; OWNER GATE G-CP (modem M1) OPEN FOR TESTING, do not run until M0 passed and Sol approved M1; G-CHG-RESTART open, other owner gates closed; PMIC RTC off)'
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

# state for the summary, also written on INT/TERM (R12 S50)
E=; ID="not identified"; i=0; good=0; bad=0; reason=; five=; five_desc=
gaps=0; drops=0; usable=0; pairs=0; badpairs=0; maxrate=-; storms=0
NCM_RE='^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$'
CHILD=
# Every long command runs in the background and is waited for, so INT/TERM act at
# once (a trap does not run while bash waits for a foreground child).
bg() { "$@" & CHILD=$!; wait "$CHILD"; local rc=$?; CHILD=; return "$rc"; }
write_summary() {
	{
		echo "endpoint: ${E:-none}"
		echo "identity: $ID"
		echo "iterations: $i; valid dumps: $good; stop: $reason"
		echo "five-minute sample: ${five_desc:-none (no usable sample at uptime >= 300 s)}"
		echo "usable samples: $usable; ONLINE intervals with a valid mcu_ipc rate: $pairs; invalid pairs (uptime or counter not increasing): $badpairs; highest mcu_ipc rate: $maxrate/s; intervals at 1000/s or more (WARN): $storms"
		echo "dump coverage gaps (WARN): $gaps; cache_dropped increases (WARN, leads only): $drops"
		while IFS= read -r l; do
			[[ $l == *"] cmd kmsg-"* ]] && echo "${l#*] cmd }"
		done < "$L"
	} > "$O/summary.txt"
}
on_signal() { # $1 name, $2 exit status: stop the running command, disconnect only this
	trap - INT TERM	# script's own endpoint, write the partial summary
	[ -n "$CHILD" ] && kill "$CHILD" 2>/dev/null
	if [ -z "$E" ] && [ -e "$O/connect.log" ]; then	# interrupted during discovery: the helper may have connected
		while IFS= read -r l || [ -n "$l" ]; do
			l=${l%$'\r'}
			[[ $l == *"PASS tcp "*" answers"* ]] && { l=${l##*PASS tcp }; l=${l%% answers*}; [[ $l =~ $NCM_RE ]] && E=$l; }
		done < "$O/connect.log"
	fi
	[ -n "$E" ] && [[ $E =~ $NCM_RE ]] && timeout 20 "$A" disconnect "$E" >/dev/null 2>&1
	reason="interrupted ($1)"
	write_summary
	note "stopped: $reason; endpoint ${E:-none} disconnected; partial summary: $O/summary.txt"
	exit "$2"
}
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM

# ---- 1. connect through the NCM helper (no root) ----------------------------
HW=$HELPER
command -v cygpath >/dev/null 2>&1 && HW=$(cygpath -w "$HELPER")
note "discovery: waiting up to ${WAIT}s for the trial's adb over NCM (romram-adb.ps1, no root)"
# the helper bounds its own adb calls (-CallTimeoutSec); this bounds the helper as a whole
bg timeout $((WAIT + 120)) "$PS" -NoProfile -ExecutionPolicy Bypass -File "$HW" -TimeoutSec "$WAIT" -CallTimeoutSec 30 > "$O/connect.log" 2>&1
hrc=$?
while IFS= read -r l || [ -n "$l" ]; do
	l=${l%$'\r'}
	[[ $l == *"PASS adb device "* ]] && E=${l##*PASS adb device }
done < "$O/connect.log"
note "helper rc=$hrc endpoint='$E'"
[ "$hrc" = 0 ] || { reason="refused: no trial adb over NCM"; note "refused: no trial adb over NCM (helper rc=$hrc; see connect.log)"; write_summary; exit 1; }
if [ "$E" = "$USB49" ] || ! [[ $E =~ ^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$ ]]; then
	note "refused: endpoint '$E' is not the trial's NCM adbd"
	E=; reason="refused: not the trial's NCM endpoint"; write_summary
	exit 1
fi
a() { bg timeout 40 "$A" -s "$E" "$@"; }
quit() { reason="refused"; write_summary; timeout 20 "$A" disconnect "$E" >/dev/null 2>&1; exit "$1"; }

# ---- remote commands: identity first, payload only if it matches ------------
HEAD='read u r < /proc/uptime; m=$(cat /proc/device-tree/model 2>/dev/null); b=$(cat /proc/sys/kernel/random/boot_id); k=$(uname -r); i=$(id -u); mm=0; [ "$m" = "$want_m" ] && mm=1; echo "@m1d model_ok=$mm boot=$b uname=$k uid=$i up=$u"'
GUARD='if [ "$mm" = 1 ] && [ "$b" = "$want_b" ] && [ "$i" = 0 ] && case "$k" in 6.12.*) true ;; *) false ;; esac; then'
pre() { printf "want_m='%s'; want_b='%s'; " "$MODEL" "$1"; }
ID_RE='^@m1d model_ok=([01]) boot=([0-9a-f-]{36}) uname=([^ ]+) uid=([0-9]+) up=[0-9.]+$'
line1() { L1=; IFS= read -r L1 < "$1" 2>/dev/null; L1=${L1%$'\r'}; }	# L1 = the file's first line
ident() { # -> IDM IDB IDK IDU from id.txt; 1 if unparsable
	a shell "$(pre '')$HEAD" > "$O/id.txt" 2> "$O/id.err"
	local rc=$?
	line1 "$O/id.txt"
	stamp "cmd id rc=$rc: $L1"
	[[ $L1 =~ $ID_RE ]] || return 1
	IDM=${BASH_REMATCH[1]}; IDB=${BASH_REMATCH[2]}; IDK=${BASH_REMATCH[3]}; IDU=${BASH_REMATCH[4]}
}

# ---- 2. identity before root, then root ---------------------------------------
ident || { note "refused: no identity line from $E ($L1)"; quit 1; }
[ "$IDM" = 1 ] || { note "refused: $E does not run the M1 trial DTB (device tree model differs)"; quit 1; }
[[ $IDK == 6.12.* ]] || { note "refused: $E runs kernel $IDK, not the 6.12 trial"; quit 1; }
B=$IDB
if [ "$IDU" = 0 ]; then
	note "identified: M1 trial DTB, kernel $IDK, boot $B; adbd already runs as root (no adb root sent)"
else
	note "identified: M1 trial DTB, kernel $IDK, boot $B, uid $IDU: adb root on $E"
	# (R12 S52) `adb root` is addressed to this endpoint (-s); adbd restarts, so the
	# transport changes anyway. The binding is the identity check right after it: the
	# same model, the same boot id, 6.12 and uid 0, or the script refuses.
	a root >> "$L" 2>&1
	sleep 4
	timeout 20 "$A" connect "$E" >> "$L" 2>&1
	sleep 2
	ident || { note "refused: no identity line from $E after adb root ($L1)"; quit 1; }
	[ "$IDM" = 1 ] && [ "$IDB" = "$B" ] && [[ $IDK == 6.12.* ]] && [ "$IDU" = 0 ] ||
		{ note "refused: after adb root $E is not the same M1 trial boot with a root shell ($L1)"; quit 1; }
fi
HDR_RE="^@m1d model_ok=1 boot=$B uname=6\.12\.[^ ]+ uid=0 up=[0-9.]+\$"	# the identified trial, root
hdr_ok() { line1 "$1"; [[ $L1 =~ $HDR_RE ]]; }	# the first line proves the identified trial and root
ID="model_ok=1 boot=$B uname=$IDK uid=0"
note "endpoint $E: $ID"

# ---- 3. dumps and samples ----------------------------------------------------
SAMPLE="$(pre "$B")$HEAD; $GUARD"' echo "modem_state=$(cat /sys/devices/platform/10000.mif_pdata/modem_state 2>&1)"; grep -E "mcu_ipc|cp_fail|cp_wdt" /proc/interrupts; echo "@m1d end"; else echo "@m1d skipped"; fi'
DUMP="$(pre "$B")$HEAD; $GUARD"' timeout 3 cat /dev/kmsg; echo "@m1d cat_rc=$?"; else echo "@m1d skipped"; fi'
# sample: "<end marker 0|1> <skipped 0|1> <irq rows> <mcu_ipc rows> <mcu_ipc total> <uptime> <modem_state...>"
SAWK='{ sub(/\r$/, "") }
NR == 1 && match($0, / up=[0-9.]+$/) { u = substr($0, RSTART + 4) }
/^modem_state=/ && !m { m = 1; ms = substr($0, 13) }
/^ *[0-9]+:/ && /mcu_ipc|cp_fail|cp_wdt/ { rows++
	if (/mcu_ipc/) { mr++; for (f = 2; f <= NF && $f ~ /^[0-9]+$/; f++) t += $f } }
$0 == "@m1d end" { e = 1 }
$0 == "@m1d skipped" { sk = 1 }
END { print e + 0, sk + 0, rows + 0, mr + 0, t + 0, (u == "" ? "-" : u), (m ? ms : "-") }'
# dump: "<cat_rc> <records> <first seq> <last seq> <first us> <last us> <cache_dropped> <kmsg_lost>"
KAWK='{ sub(/\r$/, "") }
/^[0-9]+,[0-9]+,[0-9]+,/ { split($0, r, ","); if (!n) { f = r[2]; fu = r[3] } l = r[2]; lu = r[3]; n++ }
/crownlte-diag: alive .*cache_dropped=[0-9]+ kmsg_lost=[0-9]+/ {
	d = $0; sub(/.*cache_dropped=/, "", d); sub(/[^0-9].*/, "", d)
	k = $0; sub(/.*kmsg_lost=/, "", k); sub(/[^0-9].*/, "", k) }
/^@m1d cat_rc=[0-9]+$/ { c = substr($0, 13) }
$0 == "@m1d skipped" { c = "skipped" }
END { print (c == "" ? "none" : c), n + 0, (n ? f : "-"), (n ? l : "-"), (n ? fu : "-"), (n ? lu : "-"), (d == "" ? "-" : d), (k == "" ? "-" : k) }'
START=$SECONDS
prev_last=; prev_drop=; pu=; pt=; pms=
while :; do
	left=$((MAXRUN - (SECONDS - START)))
	if [ "$left" -le 0 ]; then reason="collection budget ${MAXRUN}s spent"; break; fi
	i=$((i + 1)); printf -v n %02d "$i"
	S=$O/sample-$n.txt; K=$O/kmsg-$n.txt
	a shell "$SAMPLE" > "$S" 2> "$S.err"; src=$?
	a shell "$DUMP" > "$K" 2> "$K.err"; krc=$?
	sok=0; kok=0
	read -r send sskip rows mrows tot up ms <<< "$(awk "$SAWK" "$S")"
	read -r crc nrec first last fup lup drop lost <<< "$(awk "$KAWK" "$K")"
	[ "$drop" = - ] && drop=
	[ "$lost" = - ] && lost=
	hdr_ok "$S" && [ "$send" = 1 ] && [[ $ms =~ ^[A-Z][A-Z_]*$ ]] && [ "$mrows" -gt 0 ] && sok=1
	hdr_ok "$K" && { [ "$crc" = 124 ] || [ "$crc" = 0 ]; } && [ "$nrec" -gt 0 ] && kok=1
	stamp "cmd sample-$n rc=$src usable=$sok up=$up modem_state=$ms irq_rows=$rows mcu_ipc_rows=$mrows mcu_ipc=$tot"
	if [ "$sok" = 1 ]; then
		usable=$((usable + 1))
		# (R12 S48) the mcu_ipc rate of each interval between consecutive usable samples, both
		# ONLINE (same boot: HDR_RE); valid only with increasing uptime and a nondecreasing count
		if [ -n "$pu" ] && [ "$pms" = ONLINE ] && [ "$ms" = ONLINE ]; then
			read -r dt rate <<< "$(awk -v a="$pu" -v b="$up" -v c="$pt" -v d="$tot" 'BEGIN { s = b - a
				if (s <= 0 || d < c) printf "%.1f invalid\n", s; else printf "%.1f %d\n", s, (d - c) / s }')"
			if [ "$rate" = invalid ]; then
				badpairs=$((badpairs + 1))
				note "WARN mcu_ipc pair invalid (uptime or count not increasing) over ${dt}s (sample-$n)"
			else
				pairs=$((pairs + 1))
				stamp "irq mcu_ipc rate ${rate}/s over ${dt}s (sample-$n)"
				{ [ "$maxrate" = - ] || [ "$rate" -gt "$maxrate" ]; } && maxrate=$rate
				[ "$rate" -ge 1000 ] && { storms=$((storms + 1)); note "WARN mcu_ipc interrupts at ${rate}/s over ${dt}s (sample-$n)"; }
			fi
		fi
		pu=$up; pt=$tot; pms=$ms
		if [ -z "$five" ] && [[ ${up%%.*} =~ ^[0-9]+$ ]] && [ "${up%%.*}" -ge 300 ]; then
			five=$n
			five_desc="sample-$n, uptime ${up} s, modem_state=$ms"
			note "five-minute sample: sample-$n at uptime ${up}s: modem_state=$ms"
		fi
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
			note "WARN cache_dropped $prev_drop -> $drop since dump $pn: a lead only (evicted bytes, sent or not); look for cuts in the serial capture"
		elif [ -n "$drop" ] && [ -z "$prev_drop" ] && [ "$drop" -gt 0 ]; then
			drops=$((drops + 1))
			note "WARN cache_dropped already $drop at the first dump: a lead only; look for cuts in the serial capture"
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
		if [[ $L1 == "@m1d model_ok="* ]] && ! hdr_ok "$K"; then
			reason="the endpoint no longer passes the identity check, reads skipped on the phone ($L1)"; break
		fi
		[ "$bad" -ge 3 ] && { reason="3 failed iterations in a row"; break; }
		note "WARN dump $n invalid (rc=$krc cat_rc=$crc records=$nrec); retrying"
		wait_s=$SLEEPMIN
	fi
	left=$((MAXRUN - (SECONDS - START)))
	[ "$wait_s" -gt "$left" ] && wait_s=$left
	[ "$wait_s" -gt 0 ] && bg sleep "$wait_s"
done
timeout 20 "$A" disconnect "$E" >/dev/null 2>&1

# ---- 4. summary -----------------------------------------------------------------
write_summary
note "stopped: $reason; $good valid dumps, $usable usable samples, $gaps coverage gaps, $drops cache_dropped increases (summary: $O/summary.txt)"
[ "$good" -gt 0 ] && exit 0
exit 2

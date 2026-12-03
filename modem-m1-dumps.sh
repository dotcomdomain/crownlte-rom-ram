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
#    the budget by at most its own adb calls (2 x 45 s, plus 25 s for a
#    get-state: each bound with its KILL 5 s later). Stops when the trial
#    disconnects (get-state not "device"), when the endpoint no longer passes
#    the identity check (the reads are skipped on the phone), after 3 failed
#    iterations in a row, or when the collection budget is spent. Then
#    `adb disconnect <endpoint>`.
# 6. Output, all in <run dir>/m1-adb/: connect.log (the helper's output),
#    id.txt, kmsg-NN.txt and sample-NN.txt (stdout of each command; stderr
#    in .err), dumps.log (every command with its status and the parsed
#    values), summary.txt, adb-devices.txt / adb-get-state.txt /
#    adb-disconnect.txt (the last such call's output). Started again for the
#    same run, it writes m1-adb-2/ ... m1-adb-9/ (never into an existing
#    one). Nothing of the kmsg text is printed on the terminal.
# 7. (R12 S50) The helper is bounded as a whole (its wait + 120 s) and runs
#    with -CallTimeoutSec 30 (each of its adb calls bounded); every adb call
#    here is bounded too. On INT/TERM the running command is stopped, only
#    this script's own NCM endpoint is disconnected (taken from the helper's
#    output if discovery was interrupted), the partial summary is written,
#    and it exits 130/143.
# 8. (R17 S80) Every bound is hard: `timeout -k 5` sends KILL 5 s after its
#    TERM, so a helper or adb that ignores TERM cannot outlive its bound, and
#    no adb output is read through a pipe a leftover grandchild could hold
#    open (files instead). On INT/TERM the running child's whole process tree
#    is stopped: the tree is taken from /proc first (bash builtins only),
#    then taskkill /T /F on the Windows pids of its live members (Git Bash:
#    only pids read from /proc/<pid>/winpid, never a Cygwin pid), TERM to
#    every member, at most 5 s grace (children born meanwhile join the tree),
#    KILL to every member still alive (the same process: pid and start time).
#    An in-flight adb connect is waited for at most its bound + 7 s before that.
# Exit: 0 at least one valid dump; 1 refused before any dump (no trial adb,
# wrong endpoint, not the M1 trial, wrong kernel, not root, bad run dir);
# 2 connected but no valid dump; 130/143 interrupted.
# CROWNLTE_M1D_ADB, _PS, _HELPER, _WAIT, _MAXRUN, _SLEEPMAX, _SLEEPMIN, _CALLT
# (every adb call's bound), _SLACK (the helper's bound beyond its wait) and
# _TASKKILL exist for the host test (modem-m1-dumps-test.sh); leave them unset.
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
CT=${CROWNLTE_M1D_CALLT:-40}	# one adb command (shell, root)
QT=${CROWNLTE_M1D_CALLT:-20}	# a short adb call (devices, get-state, connect, disconnect)
SLACK=${CROWNLTE_M1D_SLACK:-120}	# the helper's bound beyond its own wait
TASKKILL=${CROWNLTE_M1D_TASKKILL:-taskkill.exe}
KA=5	# (R17 S80) every bound is hard: KILL this many seconds after the TERM
GRACE=5	# stop_tree: at most this many seconds from the TERM to the KILL
USB49=PHONE_SERIAL
# /model of the M1 trial DTB (exynos9810-crownlte-romram-v23a-modem-m1, 716976f5); the M0 DTB differs
MODEL='Samsung Note9 ROM-in-RAM v23a modem m1 (int14 r6 trial + modem_v1 port; OWNER GATE G-CP (modem M1) OPEN FOR TESTING, do not run until M0 passed and Sol approved M1; G-CHG-RESTART open, other owner gates closed; PMIC RTC off)'
exec 3>&1	# the terminal: log() writes here even while a command's output is redirected (a trap)
log() { printf '[%(%H:%M:%S)T] modem-m1-dumps: %s\n' -1 "$*" >&3; }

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
E=; TID=; CONNECTING=0; ID="not identified"; i=0; good=0; bad=0; reason=; five=; five_desc=
gaps=0; drops=0; usable=0; pairs=0; badpairs=0; maxrate=-; storms=0
NCM_RE='^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$'
CHILD=; TREE=()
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
# (R17 S80) The process tree under a child, from /proc with builtins only (no process per entry).
# pstat <pid> -> PS_STATE, PS_PPID, PS_START (start time: with the pid, the process's identity);
# 1 if it is gone. Linux and Cygwin (Git Bash) both have /proc/<pid>/stat; Cygwin also has
# /proc/<pid>/ppid, preferred there.
pstat() {
	local st f
	{ read -r st < "/proc/$1/stat"; } 2>/dev/null || return 1
	st=${st##*) }	# what follows the command name (which may hold spaces and parentheses)
	read -r -a f <<< "$st"
	PS_STATE=${f[0]:-}; PS_PPID=${f[1]:-}; PS_START=${f[19]:-}
	[ -e "/proc/$1/ppid" ] && { { read -r PS_PPID < "/proc/$1/ppid"; } 2>/dev/null || return 1; }
	[ -n "$PS_STATE" ]
}
# tree_of <pid>...: adds to TREE "<pid>:<start>" of these processes and of every descendant
# not in it yet (one pass over /proc)
tree_of() {
	local d p q m n=0
	local -A kids=() start=() have=() seen=()
	local -a todo=("$@")
	for m in "${TREE[@]}"; do have[$m]=1; done
	for d in /proc/[0-9]*; do
		p=${d#/proc/}
		pstat "$p" || continue
		kids[$PS_PPID]+=" $p"; start[$p]=$PS_START
	done
	while [ "$n" -lt "${#todo[@]}" ]; do
		p=${todo[n]}; n=$((n + 1))
		[ -n "${seen[$p]:-}" ] || [ -z "${start[$p]:-}" ] && continue
		seen[$p]=1
		[ -n "${have[$p:${start[$p]}]:-}" ] || TREE+=("$p:${start[$p]}")
		for q in ${kids[$p]:-}; do todo+=("$q"); done
	done
}
# grow: adds to TREE the children born since (of members still alive)
grow() {
	local m
	local -a l=()
	for m in "${TREE[@]}"; do member_alive "$m" && l+=("${m%%:*}"); done
	[ "${#l[@]}" -eq 0 ] || tree_of "${l[@]}"
}
# member_alive <pid:start>: still the same process and not a zombie
member_alive() { pstat "${1%%:*}" && [ "$PS_START" = "${1#*:}" ] && [ "$PS_STATE" != Z ]; }
# settle <s>: wait at most <s> seconds for TREE's root to end; 1 if it still runs
settle() {
	local t=$((SECONDS + $1))
	while [ "${#TREE[@]}" -gt 0 ] && member_alive "${TREE[0]}"; do
		[ "$SECONDS" -ge "$t" ] && return 1
		sleep 0.2
	done
}
# stop_tree: stop every live member of TREE (from tree_of), bounded: taskkill /T /F on their
# Windows pids (Git Bash), TERM, at most GRACE s, then KILL to the same processes still alive.
# Children born meanwhile (a TERM handler, a call started late) join the tree and get the same.
stop_tree() {
	local m w t left k n=0 tk=none
	local -a wp=()
	grow
	for m in "${TREE[@]}"; do
		member_alive "$m" || continue
		w=; { read -r w < "/proc/${m%%:*}/winpid"; } 2>/dev/null
		[[ $w =~ ^[1-9][0-9]*$ ]] && wp+=(/PID "$w")	# a Windows pid, never a Cygwin one
	done
	if [ "${#wp[@]}" -gt 0 ]; then
		timeout -k "$KA" 10 "$TASKKILL" "${wp[@]}" /T /F > /dev/null 2>&1; tk="rc=$?"
	fi
	for m in "${TREE[@]}"; do member_alive "$m" && kill -TERM "${m%%:*}" 2>/dev/null; done
	t=$((SECONDS + GRACE))
	while :; do
		k=${#TREE[@]}
		grow
		for m in "${TREE[@]:k}"; do member_alive "$m" && kill -TERM "${m%%:*}" 2>/dev/null; done
		left=
		for m in "${TREE[@]}"; do member_alive "$m" && { left=1; break; }; done
		[ -z "$left" ] && break
		[ "$SECONDS" -ge "$t" ] && break
		sleep 0.2
	done
	grow
	for m in "${TREE[@]}"; do member_alive "$m" && { kill -KILL "${m%%:*}" 2>/dev/null; n=$((n + 1)); }; done
	stamp "stopped the running command: ${#TREE[@]} processes in its tree, taskkill $tk, $n killed after the ${GRACE}s grace"
}
# slurp <file> -> SL: its non-empty lines, CR removed, joined by spaces
slurp() {
	local l
	SL=
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l//$'\r'/}
		[ -n "$l" ] && SL+=${SL:+ }$l
	done < "$1"
}
# (R13 S61) One cleanup for every exit after discovery started: disconnect only this script's
# own NCM endpoint (from the helper's "PASS tcp <endpoint> answers" line when discovery did not
# finish or failed after connecting), never the 4.9 serial, and log whether it worked.
DROPPED=
drop_endpoint() {
	local l out rc
	[ -n "$DROPPED" ] && return
	DROPPED=1
	if [ -z "$E" ] && [ -e "$O/connect.log" ]; then
		while IFS= read -r l || [ -n "$l" ]; do
			l=${l%$'\r'}
			[[ $l == *"PASS tcp "*" answers"* ]] && { l=${l##*PASS tcp }; l=${l%% answers*}; [[ $l =~ $NCM_RE ]] && E=$l; }
		done < "$O/connect.log"
	fi
	if [ -n "$E" ] && [[ $E =~ $NCM_RE ]]; then
		# in the foreground: a signal waits for it, so the disconnect is never cut off (R17 S80:
		# hard bound, output in a file)
		timeout -k "$KA" "$QT" "$A" disconnect "$E" > "$O/adb-disconnect.txt" 2>&1; rc=$?
		slurp "$O/adb-disconnect.txt"; out=$SL
		stamp "disconnect $E: rc=$rc ($out)"
	else
		stamp "disconnect: no NCM endpoint of this script to disconnect"
	fi
}
on_signal() { # $1 name, $2 exit status: stop the running command, disconnect only this
	trap - INT TERM	# script's own endpoint, write the partial summary
	if [ -n "$CHILD" ]; then
		TREE=(); tree_of "$CHILD"	# (R17 S80) first: descendants that outlive their parent stay known
		if [ "$CONNECTING" = 1 ]; then
			# (R14 S71) an in-flight `adb connect` (timeout -k $KA $QT) settles first, so the
			# disconnect below cannot be overtaken by it; (R17 S80) the wait is bounded too
			note "waiting for the in-flight adb connect to settle before disconnecting"
			settle $((QT + KA + 2)) || note "WARN the adb connect did not settle within $((QT + KA + 2))s; stopping it"
		fi
		stop_tree	# the helper or a bounded call, with its whole process tree: bounded
	fi
	drop_endpoint
	reason="interrupted ($1)"
	write_summary
	note "stopped: $reason; endpoint ${E:-none} disconnect logged in dumps.log; partial summary: $O/summary.txt"
	exit "$2"
}
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM

# ---- 1. connect through the NCM helper (no root) ----------------------------
HW=$HELPER
command -v cygpath >/dev/null 2>&1 && HW=$(cygpath -w "$HELPER")
note "discovery: waiting up to ${WAIT}s for the trial's adb over NCM (romram-adb.ps1, no root)"
# the helper bounds its own adb calls (-CallTimeoutSec); this bounds the helper as a whole
bg timeout -k "$KA" $((WAIT + SLACK)) "$PS" -NoProfile -ExecutionPolicy Bypass -File "$HW" -TimeoutSec "$WAIT" -CallTimeoutSec 30 > "$O/connect.log" 2>&1
hrc=$?
while IFS= read -r l || [ -n "$l" ]; do
	l=${l%$'\r'}
	[[ $l == *"PASS adb device "* ]] && E=${l##*PASS adb device }
done < "$O/connect.log"
note "helper rc=$hrc endpoint='$E'"
[ "$hrc" = 0 ] || { reason="refused: no trial adb over NCM"; note "refused: no trial adb over NCM (helper rc=$hrc; see connect.log)"; E=; drop_endpoint; write_summary; exit 1; }
if [ "$E" = "$USB49" ] || ! [[ $E =~ ^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$ ]]; then
	note "refused: endpoint '$E' is not the trial's NCM adbd"
	E=; reason="refused: not the trial's NCM endpoint"; drop_endpoint; write_summary
	exit 1
fi
a() { bg timeout -k "$KA" "$CT" "$A" -s "$E" "$@"; }
at() { bg timeout -k "$KA" "$CT" "$A" -t "$TID" "$@"; }	# the transport that passed the identity check (S62)
quit() { reason="refused"; write_summary; drop_endpoint; exit "$1"; }
# (R13 S62) the transport id adb gives this endpoint now (`adb devices -l`), or nothing
tid_of() {
	local l
	TID=
	bg timeout -k "$KA" "$QT" "$A" devices -l > "$O/adb-devices.txt" 2>/dev/null
	while IFS= read -r l; do
		l=${l%$'\r'}
		{ [[ $l == "$E "* ]] || [[ $l == "$E"$'\t'* ]]; } && [[ $l =~ [[:space:]]transport_id:([0-9]+) ]] && TID=${BASH_REMATCH[1]}
	done < "$O/adb-devices.txt"
	[ -n "$TID" ]
}

# ---- remote commands: identity first, payload only if it matches ------------
HEAD='read u r < /proc/uptime; m=$(cat /proc/device-tree/model 2>/dev/null); b=$(cat /proc/sys/kernel/random/boot_id); k=$(uname -r); i=$(id -u); mm=0; [ "$m" = "$want_m" ] && mm=1; echo "@m1d model_ok=$mm boot=$b uname=$k uid=$i up=$u"'
GUARD='if [ "$mm" = 1 ] && [ "$b" = "$want_b" ] && [ "$i" = 0 ] && case "$k" in 6.12.*) true ;; *) false ;; esac; then'
pre() { printf "want_m='%s'; want_b='%s'; " "$MODEL" "$1"; }
ID_RE='^@m1d model_ok=([01]) boot=([0-9a-f-]{36}) uname=([^ ]+) uid=([0-9]+) up=[0-9.]+$'
line1() { L1=; IFS= read -r L1 < "$1" 2>/dev/null; L1=${L1%$'\r'}; }	# L1 = the file's first line
tocs() { CS=; [[ $1 =~ ^([0-9]+)\.([0-9]{2})$ ]] && CS=$((10#${BASH_REMATCH[1]} * 100 + 10#${BASH_REMATCH[2]})); }	# uptime -> centiseconds
ident() { # -> IDM IDB IDK IDU from id.txt; 1 if unparsable. Over the transport $TID.
	at shell "$(pre '')$HEAD" > "$O/id.txt" 2> "$O/id.err"
	local rc=$?
	line1 "$O/id.txt"
	stamp "cmd id rc=$rc: $L1"
	[[ $L1 =~ $ID_RE ]] || return 1
	IDM=${BASH_REMATCH[1]}; IDB=${BASH_REMATCH[2]}; IDK=${BASH_REMATCH[3]}; IDU=${BASH_REMATCH[4]}
}

# ---- 2. identity before root, then root ---------------------------------------
tid_of || { note "refused: adb lists no transport id for $E"; quit 1; }
stamp "transport $E: transport_id $TID"
ident || { note "refused: no identity line from $E ($L1)"; quit 1; }
[ "$IDM" = 1 ] || { note "refused: $E does not run the M1 trial DTB (device tree model differs)"; quit 1; }
[[ $IDK == 6.12.* ]] || { note "refused: $E runs kernel $IDK, not the 6.12 trial"; quit 1; }
B=$IDB
if [ "$IDU" = 0 ]; then
	note "identified: M1 trial DTB, kernel $IDK, boot $B; adbd already runs as root (no adb root sent)"
else
	note "identified: M1 trial DTB, kernel $IDK, boot $B, uid $IDU: adb root on $E"
	# (R13 S62) `adb root` goes to the same transport (-t) that passed the identity check.
	# adbd restarts, so the transport is reacquired from `adb devices -l` and the identity
	# check is repeated on the new one: the same model, the same boot id, 6.12 and uid 0.
	at root >> "$L" 2>&1
	bg sleep 4
	CONNECTING=1
	bg timeout -k "$KA" "$QT" "$A" connect "$E" >> "$L" 2>&1	# tracked like every other call (S61)
	CONNECTING=0
	bg sleep 2
	tid_of || { note "refused: adb lists no transport id for $E after adb root"; quit 1; }
	stamp "transport $E after adb root: transport_id $TID"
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
		# (R13 S60) integer arithmetic: uptimes in centiseconds (/proc/uptime has two
		# decimals), the threshold as count * 100 >= 1000 * centiseconds: no rounding at 999/s
		if [ -n "$pu" ] && [ "$pms" = ONLINE ] && [ "$ms" = ONLINE ]; then
			tocs "$pu"; c1=$CS; tocs "$up"; c2=$CS
			dn=$((tot - pt)); dcs=0; [ -n "$c1" ] && [ -n "$c2" ] && dcs=$((c2 - c1))
			if [ "$dcs" -le 0 ] || [ "$dn" -lt 0 ]; then
				badpairs=$((badpairs + 1))
				note "WARN mcu_ipc pair invalid (uptime or count not increasing; ${dcs} cs, ${dn} interrupts) (sample-$n)"
			else
				pairs=$((pairs + 1))
				rate=$((dn * 100 / dcs)); printf -v dt '%d.%02d' $((dcs / 100)) $((dcs % 100))
				stamp "irq mcu_ipc rate ${rate}/s (${dn} in ${dt}s) (sample-$n)"
				{ [ "$maxrate" = - ] || [ "$rate" -gt "$maxrate" ]; } && maxrate=$rate
				[ $((dn * 100)) -ge $((1000 * dcs)) ] && { storms=$((storms + 1)); note "WARN mcu_ipc interrupts at 1000/s or more: ${dn} in ${dt}s (sample-$n)"; }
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
		bg timeout -k "$KA" "$QT" "$A" -s "$E" get-state > "$O/adb-get-state.txt" 2>/dev/null
		slurp "$O/adb-get-state.txt"; st=$SL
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
drop_endpoint

# ---- 4. summary -----------------------------------------------------------------
write_summary
note "stopped: $reason; $good valid dumps, $usable usable samples, $gaps coverage gaps, $drops cache_dropped increases (summary: $O/summary.txt)"
[ "$good" -gt 0 ] && exit 0
exit 2

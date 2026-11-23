#!/bin/bash
# crownlte modem M1 trial (kernel Documentation/crownlte/modem-1.md 10.1,
# Sol R2 S6, R3 S10): the NV reference, the usual run-trial.sh, then an
# independent check that RECOVERY is the normal image again.
#
# usage (PC, Git Bash; the phone runs 4.9 Lineage with root adb):
#   M1_GO=1 modem-m1-run.sh <modem-m1 pack dir> [capture-seconds (720)]
#   (R18 S108) the record writer for tests is modem-m1-make-record.sh, not an option of this tool
#
# 1. Refuses unless M1_GO=1 (owner D1: M0 passed with the NV guard, Sol
#    approved the M1 code), the pack matches its SHA256SUMS and run-trial.sh
#    restores the same RECOVERY image this script checks for.
# 2. On the running 4.9 phone: size and sha256 of nv_data.bin, twice, 10 s
#    apart; they must agree. Only these two values leave the phone (owner
#    D7); they are not printed.
# 3. Writes the CROWNLTE-NVREF-1 record (romram-nvref.h) into the last 4 KiB
#    of a private copy of recovery.img (zero padding in every pack; checked)
#    in a new run directory and runs run-trial.sh on it: flash, readback,
#    capture, return to 4.9, restore RECOVERY in full (erasing the record).
# 4. (R18 A) ONE OWNER. Before anything touches the phone, this script takes
#    the PC-side owner lock of the phone (rt-journal.sh rtj_own) and holds it
#    until its final verdict is printed; run-trial.sh inherits the ownership
#    (RT_OWNER_TOKEN and the open lock); any other tool (another wrapper,
#    run-trial.sh, restore-after-hang.sh) refuses meanwhile.
# 5. (R18 C) ONE FINAL VERDICT. Every exit after the owner lock ends, after
#    every cleanup (run-trial.sh ended, the patched copy deleted, the restore
#    step through the phone journal if RECOVERY may be armed, the staged copy
#    removed), with ONE fenced verification of RECOVERY on the current boot
#    (rt-journal.sh rtj_verdict: under the phone's lock, nothing dispatched or
#    open, this script's own read-back between two checks). A preflight
#    verification is never reused (S101). The last two lines are:
#      RESULT: rc=<n>; RECOVERY not armed (verified by the final verdict below)
#      ... RECOVERY restored (verified 8763860c...)
#    or
#      RESULT: rc=3; RECOVERY MAY BE ARMED (see the final verdict below)
#      ... RECOVERY MAY BE ARMED: <why> (not verified; run sheet ...)
#    The exit status is 3 whenever the verdict does not verify RECOVERY; with a
#    verified RECOVERY it is the run's own: 0 the trial ran, 1 refused or failed
#    before the trial, 4 the trial did not run (run-trial.sh refused the reboot
#    definitely), 5 the capture failed or shows no launch evidence, 130/143
#    INT/TERM, 3 run-trial.sh itself ended unverified. The run's own reason
#    is printed separately (M1 FAILED / M1 DID NOT RUN ...) and never
#    overrides that rule. Refusals before the owner lock (M1_GO, pack, capture,
#    arguments, run-trial.sh checks, the journal library, another owner) touch
#    nothing on the phone and print only a refusal RESULT, with no slot verdict.
#    (R18b P9) 3 only when the final verdict does not verify RECOVERY: a run-trial.sh that ended
#    unverified (its 3) whose RECOVERY this script then restored and verified is 1. (R18b P8)
#    run-trial.sh, run by this script, prints no verdict of its own (only "check before handing
#    back: ..."): the wrapper's is the one verdict of the invocation. (R18b P2) The preflight
#    refuses while Lineage's recovery updater is enabled; the verdict holds "as of the fence".
#    (R18c PB2) Signals while the owner lock is being taken are
#    held and handled right after it (an exit that holds the lock prints the verdict), and once the
#    verdict is decided no signal prints another or changes the exit status. (R18c PS4) Signals
#    held while run-trial.sh is started (or the owner lock taken) are counted: a second one
#    escalates as soon as they are handled. Known and accepted: an INT sent to this script's pid
#    alone while it runs a foreground command (grep, sha256sum, ...) is delayed or dropped by bash
#    itself (it waits for the command; a child that did not die of INT makes bash ignore it). A
#    Ctrl-C reaches the whole terminal group, and TERM is not affected.
# 6. (R11) Every adb command of this script and of run-trial.sh goes to the
#    4.9 phone by its USB serial (ANDROID_SERIAL=PHONE_SERIAL, exported
#    unconditionally): the trial's NCM adb that modem-m1-dumps.sh connects
#    must never receive them or make them fail with "more than one device".
# 7. (R11 S37, R12 S49) The capture must send READY, PROBE and START (the
#    ROM-RAM PID1 starts the container only after all three). It is fixed:
#    trial-romram-20261104/romram-capture.ps1 with the sha256 of the copy
#    M0 r8 ran with (ca9eeb86); any other file or content is refused, and so
#    is a third argument (a frame-name check would accept the names in a
#    comment). capture-seconds: 720 by default,
#    700-900 accepted (M0 r8 reached its return at 635 s; a shorter capture
#    cuts the teardown and CP stop evidence). romram-capture.ps1 writes and
#    reads done.flag next to its -Out file, i.e. in this run's new
#    run-<time>-<pid> directory; the script refuses if one is there.
# 8. (R12, R18) run-trial.sh exit 4 (the reboot request was refused
#    definitely: the trial did not run) and 5 (the capture failed or shows no
#    launch evidence) are reported as M1 DID NOT RUN / M1 FAILED; after rc 0
#    the capture must show "PROBE + ROMRAM-START sent" (else rc 5). (R18 S109)
#    run-trial.sh no longer exits 2 or 6: a return timeout and an unreadable
#    boot id are its rc 3 with "RECOVERY MAY BE ARMED".
# 9. (R13, R14) The phone journal (rt-journal.sh, rt-op.sh), not
#    trial-progress.log, decides whether a write is in flight: the restore
#    step waits (bounded) for a running write, never writes beside an
#    unfinished one or under a pending reboot, and the verdict is fenced.
# 10. (R18 D) Signals. INT/TERM: run-trial.sh gets the TERM and is waited
#    for (it finishes what it has in flight, restores and verifies), within
#    ONE absolute deadline (CHILDWAIT from the first signal) that also bounds
#    this script's own restore step; then the final verdict. A SECOND signal
#    is forwarded to run-trial.sh (which stops at once with its handoff) and
#    (R18b P4: every forwarded signal is a TERM, since run-trial.sh runs in the
#    background, where INT is ignored; the adb call in flight is ended too)
#    ends this script at once: no restore, no verification, rc 3 and the
#    "RECOVERY MAY BE ARMED" line. A signal between starting run-trial.sh and
#    recording its pid is deferred to right after it. Every wait (adb calls,
#    run-trial.sh, the NV sampling pause) is interruptible. run-trial.sh as a
#    whole is bounded too (CROWNLTE_M1_TRIAL_MAX, 2 h): then it is stopped as
#    on a TERM.
# CROWNLTE_M1_ADB, CROWNLTE_M1_RUN_TRIAL, CROWNLTE_M1_SAMPLE_SECS,
# CROWNLTE_M1_CAPTURE, CROWNLTE_M1_CAPTURE_SHA256, CROWNLTE_M1_TOOLS,
# CROWNLTE_M1_CYGPATH, CROWNLTE_M1_CHILD_WAIT, CROWNLTE_M1_TRIAL_MAX, RTJ_OWNER_LOCK, RTJ_OPWAIT
# and RTJ_POLL exist for the host test (modem-m1-run-test.sh, mocked phone); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
export ANDROID_SERIAL=PHONE_SERIAL	# the 4.9 phone, never a trial's NCM adb (R11)
A=${CROWNLTE_M1_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
RT=${CROWNLTE_M1_RUN_TRIAL:-/c/Users/Patrick/tools/run-trial.sh}
SAMPLE=${CROWNLTE_M1_SAMPLE_SECS:-10}
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BRIGHT=/data/local/tmp/bright-recovery.img
# (R18) log() writes to fd 5, this script's own stdout saved at its start: a message from a signal
# handler that runs while a function's output is redirected (an adb answer into a temp file) still
# reaches the terminal (LOGF: a file instead, for the verdict printed last), and never lands in the answer being parsed
exec 5>&1
log() { if [ -n "${LOGF:-}" ]; then echo "[$(date +%H:%M:%S)] modem-m1-run: $*" >> "$LOGF"; else echo "[$(date +%H:%M:%S)] modem-m1-run: $*" >&5; fi; }
TOOLS=${CROWNLTE_M1_TOOLS:-/c/Users/Patrick/tools}
# (R17 S80, R18 S104) after a signal: one absolute deadline (this long from the first signal) for
# run-trial.sh to finish its return and boot-completed waits and restore, and for this script's
# own restore step (2400 s with the supported capture lengths and default return budget).
CHILDWAIT=${CROWNLTE_M1_CHILD_WAIT:-2400}
TRIALMAX=${CROWNLTE_M1_TRIAL_MAX:-7200}
CYG=${CROWNLTE_M1_CYGPATH:-cygpath}
RTLIB=0
if [ -f "$TOOLS/rt-journal.sh" ] && [ -f "$TOOLS/rt-op.sh" ]; then . "$TOOLS/rt-journal.sh"; RTLIB=1; fi

make_record() { # sha size out
	[[ $1 =~ ^[0-9a-f]{64}$ ]] || { echo "bad sha256" >&2; return 1; }
	[[ $2 =~ ^[1-9][0-9]{0,11}$ ]] || { echo "bad size" >&2; return 1; }
	[ ! -e "$3" ] || { echo "$3 exists" >&2; return 1; }
	printf 'CROWNLTE-NVREF-1\nnv_sha256=%s\nnv_size=%s\n' "$1" "$2" > "$3.body" || return 1
	local rs n
	rs=$(sha256sum < "$3.body" | cut -c1-64)
	{ cat "$3.body"; printf 'record_sha256=%s\n' "$rs"; } > "$3"
	rm -f "$3.body"
	n=$(stat -c %s "$3")
	head -c $((4096 - n)) /dev/zero >> "$3"
	[ "$(stat -c %s "$3")" = 4096 ]
}

# ---- state ------------------------------------------------------------------
ARMED=0		# 1: this invocation started a trial (RECOVERY may hold its image)
PATCHED=	# the patched image copy on the PC (holds the reference)
CHILD=		# run-trial.sh while it runs
CHILDLEFT=0	# 1: run-trial.sh was still running when this invocation stopped waiting for it
RUN=		# this invocation's run directory
VERDICT=0	# 1: this invocation owns the phone: every exit ends with the final verdict
STOPSIG=	# the first INT/TERM
ESC=0		# 1: a second signal: stop at once
LAUNCHING=0; PENDSIG=; PENDN=0	# signals while run-trial.sh is started (pid not yet recorded) or the owner lock is taken
EXDL=		# the absolute deadline of the exit's waits
# a RECOVERY write or the reboot may still be in flight (R13 S53): run-trial.sh's last step
in_flight() { [ -n "$RUN" ] && [ -s "$RUN/trial-progress.log" ] && tail -1 "$RUN/trial-progress.log" | grep -Eq -- '-(start|uncertain)$'; }
on_49() { # the phone answers adb and runs the 4.9 kernel (interruptible calls)
	rtj_q 20 get-state && [ "$RTJ_Q" = device ] || return 1
	rtj_q 20 shell uname -r || return 1
	case "$RTJ_Q" in 4.9.*) return 0 ;; *) return 1 ;; esac
}
nap() { sleep "$1" & rtj_wait $!; }	# an interruptible sleep
# The restore step (R14): RECOVERY back to the normal image through the phone journal, if it is
# not already; bounded by RTJ_DEADLINE. It claims nothing: the final verdict decides.
restore_step() {
	local cb
	on_49 || { log "restore step: the phone is not reachable on 4.9 Lineage; nothing restored from here"; return 3; }
	rtj_bootv; cb=$RTJ_BOOT
	[ -n "$cb" ] || { log "restore step: the boot id is unreadable (a pending reboot cannot be ruled out); nothing written"; return 3; }
	rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || log "rt-op.sh could not be placed on the phone (a needed write would fail)"
	rtj_restore m1w "$cb" || { log "restore step: ${RTJ_WHY:-not restored}"; return 3; }
	[ "$RTJ_WHY" = "RECOVERY is the normal image" ] || log "restore step: RECOVERY restored through the phone journal"
	rtj_q 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'"
	return 0
}
# wait_child <deadline>: wait (interruptibly) for run-trial.sh until the deadline; 0 when it ended
wait_child() {
	while [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null && [ "$SECONDS" -lt "$1" ]; do nap 1; done
	[ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null && return 1
	return 0
}
on_sig() {
	local LOGF=	# its messages go to the terminal, also during the verdict
	if [ "$LAUNCHING" = 1 ]; then PENDSIG=${PENDSIG:-$1}; PENDN=$((PENDN + 1)); return; fi	# handled right after (R18c PS4: counted)
	if [ -n "$STOPSIG" ]; then
		# (R18 S103) the second signal: forwarded, and this script stops at once
		trap '' HUP INT TERM
		ESC=1
		rtj_kill_adb	# (R18b P5) no adb client acts after this exit
		log "interrupted again ($1): forwarded to run-trial.sh; stopping now (no restore, no verification)"
		if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then
			kill -TERM "$CHILD" 2>/dev/null	# (R18b P4) TERM: a background job ignores INT
			# run-trial.sh stops at once on its second signal and prints its handoff (bounded)
			local dl=$((SECONDS + 10)); while kill -0 "$CHILD" 2>/dev/null && [ "$SECONDS" -lt "$dl" ]; do sleep 0.2; done
		fi
		log "RESULT: rc=3; RECOVERY MAY BE ARMED (stopped by a second signal: not verified)"
		log "RECOVERY MAY BE ARMED: stopped by a second signal (not verified; run sheet \"M1: restore RECOVERY by hand\": follow run-trial.sh's handoff above if it printed one, else restore-after-hang.sh once this tool has exited)"
		[ -n "$PATCHED" ] && rm -f "$PATCHED"; rtj_cleanup
		exit 3
	fi
	STOPSIG=$1
	[ -n "$EXDL" ] || EXDL=$((SECONDS + CHILDWAIT))	# one absolute deadline, from the first signal
	case $1 in INT) log "interrupted (INT)" ;; *) log "terminated ($1)" ;; esac
	[ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null && { kill -TERM "$CHILD" 2>/dev/null; log "run-trial.sh (pid $CHILD) told to stop: it finishes what it has in flight and restores (a second signal stops at once)"; }
	[ "${ONEXIT:-0}" = 1 ] && return	# the exit's own work goes on, within the deadline
	exit "$(sigrc)"
}
sigrc() { case $STOPSIG in INT) echo 130 ;; HUP) echo 129 ;; *) echo 143 ;; esac; }
# (R18c PS4) pending: the signals held while LAUNCHING: the first is handled as a first signal, a
# second one escalates (run-trial.sh, if it runs, gets both TERMs)
pending() {
	[ -n "$PENDSIG" ] || return 0
	local sig=$PENDSIG n=$PENDN; PENDSIG=; PENDN=0
	if [ "$n" -ge 2 ]; then
		STOPSIG=$sig; [ -n "$EXDL" ] || EXDL=$((SECONDS + CHILDWAIT))
		case $sig in INT) log "interrupted (INT)" ;; *) log "terminated ($sig)" ;; esac
		[ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null && kill -TERM "$CHILD" 2>/dev/null
	fi
	on_sig "$sig"	# a first signal, or (with STOPSIG set) the escalation
}
on_exit() {
	local rc=$? vr vf
	[ "$ESC" = 1 ] && exit 3
	ONEXIT=1
	rtj_kill_adb
	[ -n "$EXDL" ] || EXDL=$((SECONDS + CHILDWAIT))
	if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then
		# (R17 S80, R18) bounded: run-trial.sh first finishes what it has in flight
		if wait_child "$EXDL"; then wait "$CHILD" 2>/dev/null
		else
			log "run-trial.sh (pid $CHILD) still running ${CHILDWAIT}s after the stop request: left alone; RECOVERY is not verified while it may still act"
			CHILDLEFT=1
		fi
	fi
	[ -n "$PATCHED" ] && rm -f "$PATCHED"
	if [ "$VERDICT" != 1 ]; then
		trap '' HUP INT TERM	# the refusal result and exit status are decided
		log "RESULT: rc=$rc; refused before touching the phone; RECOVERY not checked by this run"
		[ "$RTLIB" = 1 ] && rtj_cleanup
		exit "$rc"
	fi
	if [ "$CHILDLEFT" = 1 ]; then	# never verified beside a run-trial.sh that may still write
		trap '' HUP INT TERM	# the final verdict and exit status are decided
		log "RESULT: rc=3; RECOVERY MAY BE ARMED (see the final verdict below)"
		log "RECOVERY MAY BE ARMED: run-trial.sh (pid $CHILD) is still running (not verified; run sheet \"M1: restore RECOVERY by hand\": restore-after-hang.sh once it has exited)"
		rtj_cleanup; exit 3
	fi
	# the cleanup and the restore step BEFORE the final verdict (R18 A), within the deadline
	if [ "$ARMED" = 1 ]; then
		in_flight && log "run-trial.sh stopped with '$(tail -1 "$RUN/trial-progress.log" | cut -d' ' -f2-)' last: the phone journal decides"
		RTJ_DEADLINE=$EXDL restore_step
	fi
	_rtj_tmp; vf=$RTJ_TMPD/verdict
	LOGF=$vf rtj_verdict; vr=$?
	if [ "$vr" != 0 ]; then
		[ "$rc" = 3 ] || log "exit status 3: RECOVERY is not verified (this run had ended with $rc)"
		rc=3
		log "RESULT: rc=3; RECOVERY MAY BE ARMED (see the final verdict below)"
	else
		if [ -n "$STOPSIG" ]; then rc=$(sigrc)
		elif [ "$rc" = 3 ]; then log "exit status 1: the run ended unverified, but the final verdict verified RECOVERY"; rc=1; fi	# (R18b P9)
		log "RESULT: rc=$rc; RECOVERY not armed (verified by the final verdict below)"
	fi
	cat "$vf" >&5	# the last line: the final verdict
	rtj_cleanup
	exit "$rc"
}
trap on_exit EXIT
trap 'on_sig INT' INT
trap 'on_sig TERM' TERM
trap 'on_sig HUP' HUP

# ---- preconditions (nothing touches the phone) ------------------------------
D=${1:?usage: M1_GO=1 modem-m1-run.sh <modem-m1 dir> [capture-seconds]}
[ "$D" != --make-record ] || { log "refused: --make-record is not an option of this tool (R18): modem-m1-make-record.sh"; exit 1; }
SECS=${2:-720}
[ $# -le 2 ] || { log "refused: the capture is fixed (romram-capture.ps1); no third argument"; exit 1; }
CAP=${CROWNLTE_M1_CAPTURE:-/c/Users/Patrick/tools/trial-romram-20261104/romram-capture.ps1}
CAPSHA=${CROWNLTE_M1_CAPTURE_SHA256:-ca9eeb8660c709d3aa38c59f5dd441f3c10f71d07a8919ae4cf2d7d39068ff3a}
[ "${M1_GO:-}" = 1 ] || { log "refused: set M1_GO=1 only after M0 PASSED (NV guard passes) and Sol approved M1"; exit 1; }
(cd "$D" && sha256sum -c --quiet SHA256SUMS) || { log "pack does not match SHA256SUMS"; exit 1; }
SZ=$(stat -c %s "$D/recovery.img")
[ $((SZ % 4096)) = 0 ] || { log "image size not 4 KiB aligned"; exit 1; }
[ "$(tail -c 4096 "$D/recovery.img" | tr -d '\000' | wc -c)" = 0 ] || { log "image tail is not zero padding"; exit 1; }
[ -f "$CAP" ] || { log "capture script $CAP missing"; exit 1; }
[ "$RTLIB" = 1 ] || { log "refused: $TOOLS/rt-journal.sh or rt-op.sh missing (the RECOVERY journal, R14)"; exit 1; }
[ "$(sha256sum < "$CAP" | cut -c1-64)" = "$CAPSHA" ] ||
	{ log "capture script $CAP is not the M0-tested romram-capture.ps1 (sha256 ${CAPSHA:0:8}): refusing"; exit 1; }
[[ $SECS =~ ^[0-9]+$ ]] && [ "$SECS" -ge 700 ] && [ "$SECS" -le 900 ] ||
	{ log "capture-seconds '$SECS': use 700-900 (720; M0 r8 reached its return at 635 s)"; exit 1; }
grep -q "^RESTORE=$RESTORE\$" "$RT" || { log "$RT does not restore ${RESTORE:0:8}: refusing"; exit 1; }
grep -q "RECOVERY MAY BE ARMED" "$RT" || { log "$RT has no final verdict (R18): refusing"; exit 1; }
# (R18 A) the owner of the phone on this PC, until the final verdict. (R18c PB2) Signals during
# the owner step are held and handled right after it (VERDICT is set by then)
LAUNCHING=1
rtj_own modem-m1-run || { LAUNCHING=0; PENDSIG=; PENDN=0; log "refused: another tool owns the phone on this PC (owner lock $RTJ_OWNER_LOCK): nothing touched; its final verdict is the RECOVERY state"; exit 1; }
VERDICT=1	# from here every exit ends with the final verdict
LAUNCHING=0; pending

# ---- preflight on the phone -----------------------------------------------------
on_49 || { log "phone not reachable on 4.9 Lineage"; exit 1; }
rtj_no_updater || { log "refused: $RTJ_WHY"; exit 1; }	# (R18b P2) nothing else rewrites RECOVERY
rtj_bootv; PCB=$RTJ_BOOT
[ -n "$PCB" ] || { log "the 4.9 boot id is unreadable: refusing"; exit 1; }
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "rt-op.sh could not be placed on the phone: refusing"; exit 1; }
# (R17b) fenced: the journal made ready (a dead op closed, an earlier boot's reboot confirmed),
# then RECOVERY verified under the phone's lock with nothing dispatched or open. (R18 S101) A
# precondition only: never reused as the final verdict.
rtj_ready "$PCB" && rtj_final "$PCB" ||
	{ log "RECOVERY is not the normal image before the trial: refusing (not verified: ${RTJ_WHY:-?}; nothing written; restore it by hand)"; exit 1; }
nvref() { # NVR = "<size> <sha256>" of the 4.9 nv_data.bin, or empty (interruptible; never printed)
	rtj_q 60 shell "su -c 'for f in /mnt/vendor/efs/nv_data.bin /efs/nv_data.bin; do if [ -f \$f ]; then echo \$(stat -c %s \$f) \$(sha256sum \$f | cut -c1-64); break; fi; done'"
	NVR=$RTJ_Q
}
nvref; R1=$NVR
nap "$SAMPLE"
nvref; R2=$NVR
[[ $R1 =~ ^[1-9][0-9]{0,11}\ [0-9a-f]{64}$ ]] || { log "could not read the 4.9 NV reference"; exit 1; }
[ "$R1" = "$R2" ] || { log "nv_data.bin changed within ${SAMPLE} s on 4.9: retry (airplane mode first)"; exit 1; }
NVSIZE=${R1%% *}; NVSHA=${R1##* }
R1=; R2=; NVR=
log "4.9 NV reference taken (size $NVSIZE bytes; sha256 kept out of logs)"

# ---- the armed image -------------------------------------------------------
RUN="$D/run-$(date +%Y%m%d-%H%M%S)-$$"
mkdir "$RUN" || exit 1
PATCHED="$RUN/recovery.img"
make_record "$NVSHA" "$NVSIZE" "$RUN/nvref.rec" || { log "record failed"; exit 1; }
cp "$D/recovery.img" "$PATCHED"
dd if="$RUN/nvref.rec" of="$PATCHED" bs=4096 seek=$((SZ / 4096 - 1)) conv=notrunc status=none
rm -f "$RUN/nvref.rec"
[ "$(stat -c %s "$PATCHED")" = "$SZ" ] && cmp -s -n $((SZ - 4096)) "$D/recovery.img" "$PATCHED" ||
	{ log "patched image check failed"; exit 1; }

# romram-capture.ps1 ends the capture early on <dir of its -Out>/done.flag = $RUN/done.flag
[ ! -e "$RUN/done.flag" ] || { log "$RUN/done.flag exists: refusing (it would end the capture early)"; exit 1; }
[ -z "$STOPSIG" ] || exit "$(sigrc)"
log "running run-trial.sh on $RUN (image = pack + NV reference record); RECOVERY armed until verified"
ARMED=1
# (R17 S79) run-trial.sh gets the completed image's digest and the pinned capture's digest: it
# refuses anything else, flashes the bytes it verified, and executes its own copy of the capture
IMGSHA=$(sha256sum < "$PATCHED" | cut -c1-64)
log "image digest $IMGSHA; capture digest ${CAPSHA:0:8} (both passed to run-trial.sh)"
# (R18 S104) a signal between the start and recording the pid is handled right after it
LAUNCHING=1
EXPECT_CAP_SHA256=$CAPSHA "$RT" "$RUN" "$SECS" "$CAP" "$IMGSHA" &
CHILD=$!
LAUNCHING=0; pending
TDL=$((SECONDS + TRIALMAX))
wait_child "$TDL" || { log "run-trial.sh still running after ${TRIALMAX}s: stopping it"; on_sig TERM; }
wait "$CHILD"
rc=$?
log "run-trial.sh rc=$rc"
CHILD=
rm -f "$PATCHED"
PATCHED=
if [ "$rc" = 0 ] && ! grep -q "PROBE + ROMRAM-START sent" "$RUN/capture.log" 2>/dev/null; then
	log "M1 FAILED: the capture shows no 'PROBE + ROMRAM-START sent' line (the container was not started)"
	rc=5
fi
case $rc in
0) ;;
4) log "M1 DID NOT RUN: run-trial.sh rc=4 (the reboot request was refused definitely: no reboot into the trial)" ;;
5) log "M1 FAILED: run-trial.sh rc=5 (the capture failed or shows no launch evidence)" ;;
*) log "M1 run FAILED: run-trial.sh rc=$rc; RECOVERY may still be armed until verified" ;;
esac
exit "$rc"	# on_exit: the restore step if needed, then the final verdict

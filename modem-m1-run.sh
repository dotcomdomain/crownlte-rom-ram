#!/bin/bash
# crownlte modem M1 trial (kernel Documentation/crownlte/modem-1.md 10.1,
# Sol R2 S6, R3 S10): the NV reference, the usual run-trial.sh, then an
# independent check that RECOVERY is the normal image again.
#
# usage (PC, Git Bash; the phone runs 4.9 Lineage with root adb):
#   M1_GO=1 modem-m1-run.sh <modem-m1 pack dir> [capture-seconds (720)]
#   modem-m1-run.sh --make-record <nv-sha256> <nv-size> <out-file>   (tests)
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
# 4. RECOVERY counts as ARMED (it may hold the M1 image with a reference a
#    later recovery boot could reuse) from the moment run-trial.sh starts
#    until this script itself has read RECOVERY's sha256 on the 4.9 phone
#    and found the normal image (RESTORE). If it is not, and the phone is
#    on 4.9, the script restores it (dd of the phone's bright-recovery.img,
#    after checking that file's sha256) and verifies again, up to 3 times.
# 5. Every exit path, including Ctrl-C and SIGTERM (forwarded to
#    run-trial.sh, whose own EXIT trap restores too), deletes the patched
#    copy and runs step 4 if RECOVERY may be armed. The exit status is
#    run-trial.sh's when it failed (any non-zero status: the M1 run failed),
#    3 when RECOVERY could not be verified, 130/143 on INT/TERM, else 0.
#    The last line is always "RESULT: ..." with the RECOVERY state:
#    "RECOVERY not armed" only if this invocation read RECOVERY's sha256
#    and found the normal image, after its own trial if it started one
#    (R4 S11); otherwise "RECOVERY MAY STILL BE ARMED", including every
#    refusal before that check (an earlier, interrupted M1 may have left its
#    image). A preflight refusal never writes anything.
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
# 8. (R12) run-trial.sh exit 4 (no reboot into the trial: the reboot request
#    failed or the 4.9 boot id did not change) and 5 (the capture script
#    failed) mean the trial did not run or was not captured, although
#    run-trial.sh restored and verified RECOVERY: reported as such, and the
#    RESULT line carries that status (never rc=0); RECOVERY is verified here
#    as on every exit.
# 9. (R13, Sol R8 S53, S55) run-trial.sh defers INT/TERM while its flash
#    write, the reboot request or a restore write is in flight and appends
#    each step to <run dir>/trial-progress.log. If that log ends with a step
#    still in flight ("-start") or one whose completion is unknown
#    ("-uncertain"), a write may still land: this script then does not read
#    RECOVERY (a read now could show the old image) and reports RECOVERY
#    MAY STILL BE ARMED; verify it once the phone is back. rc 6 (the 4.9
#    boot id after the return unreadable) is reported as M1 INDETERMINATE.
#    After rc 0 the capture must show "PROBE + ROMRAM-START sent" (else
#    rc 5: the container was not started).
# 10. (R14, the owner's design) RECOVERY is verified and, if needed, restored
#    only through the phone journal (C:\Users\Patrick\tools\rt-journal.sh
#    and rt-op.sh, shared with run-trial.sh and restore-after-hang.sh): the
#    write is one journaled phone-side operation, never trusted from an adb
#    exit status; nothing is read as final or written while the journal shows
#    a write in flight (it waits, bounded), an unfinished write from another
#    boot, or a reboot pending on the current boot (then RECOVERY MAY STILL
#    BE ARMED). The journal, not trial-progress.log, decides. Every adb call
#    is bounded (timeout -k, S69). Missing library files refuse.
# 11. (R17b) Every RECOVERY verification here is the fenced one (rt-journal.sh
#    rtj_verify, rtj_final): rt-op.sh verify under the phone's lock, refused
#    while anything is dispatched or open, with this script's own read-back
#    between two such checks of the same journal generation.
# CROWNLTE_M1_ADB, CROWNLTE_M1_RUN_TRIAL, CROWNLTE_M1_SAMPLE_SECS,
# CROWNLTE_M1_CAPTURE, CROWNLTE_M1_CAPTURE_SHA256, CROWNLTE_M1_TOOLS,
# CROWNLTE_M1_CYGPATH, CROWNLTE_M1_CHILD_WAIT, RTJ_OPWAIT and RTJ_POLL exist for the host test
# (modem-m1-run-test.sh, mocked phone); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
export ANDROID_SERIAL=PHONE_SERIAL	# the 4.9 phone, never a trial's NCM adb (R11)
A=${CROWNLTE_M1_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
RT=${CROWNLTE_M1_RUN_TRIAL:-/c/Users/Patrick/tools/run-trial.sh}
SAMPLE=${CROWNLTE_M1_SAMPLE_SECS:-10}
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BRIGHT=/data/local/tmp/bright-recovery.img
log() { echo "[$(date +%H:%M:%S)] modem-m1-run: $*"; }
ba() { local t=$1; shift; timeout -k 5 "$t" "$A" "$@"; }	# one bounded adb call (R14 S69)
TOOLS=${CROWNLTE_M1_TOOLS:-/c/Users/Patrick/tools}
# (R17 S80) after a signal, wait at most this long for run-trial.sh to finish what it has in
# flight (a write, the reboot request, its own restore); then RECOVERY is not verified here
CHILDWAIT=${CROWNLTE_M1_CHILD_WAIT:-900}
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

if [ "${1:-}" = --make-record ]; then
	make_record "$2" "$3" "$4"
	exit $?
fi

# ---- RECOVERY state -------------------------------------------------------
ARMED=0		# 1: this invocation started a trial and has not verified RECOVERY since
VERIFIED=0	# 1: this invocation read RECOVERY = RESTORE (and flashed nothing since)
PATCHED=	# the patched image copy on the PC (holds the reference)
CHILD=		# run-trial.sh while it runs
CHILDLEFT=0	# 1: run-trial.sh was still running when this invocation stopped waiting for it
TRIAL=0		# 1: this invocation started run-trial.sh
RUN=		# this invocation's run directory
# a RECOVERY write or the reboot may still be in flight (R13 S53): run-trial.sh's last step
in_flight() { [ -n "$RUN" ] && [ -s "$RUN/trial-progress.log" ] && tail -1 "$RUN/trial-progress.log" | grep -Eq -- '-(start|uncertain)$'; }
on_49() { # the phone answers adb and runs the 4.9 kernel
	ba 20 get-state 2>/dev/null | grep -q device || return 1
	case "$(ba 20 shell uname -r 2>/dev/null | tr -d '\r')" in 4.9.*) return 0 ;; *) return 1 ;; esac
}
# (R17 S75) a hash only from a successful call and an exact answer (rt-journal.sh)
recovery_sha() { [ "$RTLIB" = 1 ] && rtj_recovery_sha; }
# 0: RECOVERY verified to be the normal image (restoring it if needed), through the phone journal
# (R14). 3 otherwise; VFENCE=1 when the journal fences it (a write in flight or unfinished, a reboot
# pending, or a write whose end is unknown): then nothing was read as final and nothing written.
verify_recovery() {
	local cb rh rc
	VFENCE=0
	if ! on_49; then
		log "RECOVERY STILL ARMED: the phone is not reachable on 4.9 Lineage, cannot verify (restore by hand: RUN-SHEET)"
		return 3
	fi
	[ "$RTLIB" = 1 ] || { log "RECOVERY STILL ARMED: rt-journal.sh / rt-op.sh missing in $TOOLS: cannot verify through the journal"; return 3; }
	cb=$(rtj_boot)
	[[ $cb =~ $RTJ_BOOTID_RE ]] || { VFENCE=1; log "RECOVERY STILL ARMED: the boot id is unreadable (a pending reboot cannot be ruled out)"; return 3; }
	rh=$(recovery_sha)
	[ "$rh" = "$RESTORE" ] || log "RECOVERY is not the normal image: restoring (through the phone journal)"
	rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || log "rt-op.sh could not be placed on the phone (a needed write would fail)"
	rtj_restore m1w "$cb"; rc=$?
	# (R17b) rtj_restore's 0 is the fenced verification (rtj_final), with this script's own read
	if [ "$rc" = 0 ] && [ "$RTJ_HASH" = "$RESTORE" ]; then
		ba 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'" >/dev/null 2>&1
		ARMED=0
		VERIFIED=1
		log "RECOVERY verified: the normal image (${RESTORE:0:8}); not armed"
		return 0
	fi
	{ [ "${RTJ_FENCED:-0}" = 1 ] || [ "${RTJ_UNCERTAIN:-0}" = 1 ]; } && VFENCE=1
	log "RECOVERY STILL ARMED: ${RTJ_WHY:-not verified} (restore by hand: RUN-SHEET)"
	return 3
}
on_exit() {
	local rc=$?
	trap - EXIT INT TERM
	if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then
		kill -TERM "$CHILD" 2>/dev/null
		# (R17 S80) bounded: run-trial.sh first finishes what it has in flight
		local dl=$((SECONDS + CHILDWAIT))
		while kill -0 "$CHILD" 2>/dev/null && [ "$SECONDS" -lt "$dl" ]; do sleep 1; done
		if kill -0 "$CHILD" 2>/dev/null; then
			log "run-trial.sh (pid $CHILD) still running ${CHILDWAIT}s after TERM: left alone; RECOVERY is not verified while it may still act"
			CHILDLEFT=1
		else
			wait "$CHILD" 2>/dev/null
		fi
	fi
	[ -n "$PATCHED" ] && rm -f "$PATCHED"
	INFLIGHT=0; VFENCE=0
	if [ "$ARMED" = 1 ]; then
		in_flight && log "run-trial.sh stopped with '$(tail -1 "$RUN/trial-progress.log" | cut -d' ' -f2-)' last: the phone journal decides"
		if [ "$CHILDLEFT" = 1 ]; then VFENCE=1	# never verify beside a run-trial.sh that may still write
		else verify_recovery || { [ "$rc" = 0 ] && rc=3; }; fi
		[ "$ARMED" = 1 ] && [ "$VFENCE" = 1 ] && INFLIGHT=1
	fi
	# (R17 S78) after a trial, the exit status follows the final verification: anything but
	# "verified normal in this run" is 3 (run-trial.sh's own status is logged separately)
	if [ "$TRIAL" = 1 ] && ! { [ "$VERIFIED" = 1 ] && [ "$ARMED" = 0 ]; } && [ "$rc" != 3 ]; then
		log "exit status 3: RECOVERY is not verified (this run had ended with $rc)"
		rc=3
	fi
	# "not armed" only on a hash verification in this invocation (R4 S11)
	if [ "$INFLIGHT" = 1 ]; then
		log "RESULT: rc=$rc; RECOVERY MAY STILL BE ARMED (the phone journal shows a write in flight or unfinished, or a reboot pending); verify it once the phone is back (RUN-SHEET)"
	elif [ "$VERIFIED" = 1 ] && [ "$ARMED" = 0 ]; then
		log "RESULT: rc=$rc; RECOVERY not armed (verified normal in this run)"
	elif [ "$ARMED" = 1 ]; then
		log "RESULT: rc=$rc; RECOVERY MAY STILL BE ARMED (M1 image + NV reference); restore it by hand (RUN-SHEET)"
	else
		log "RESULT: rc=$rc; RECOVERY MAY STILL BE ARMED (not verified in this run: an earlier M1 may have left its image); check it (RUN-SHEET)"
	fi
	exit "$rc"
}
trap on_exit EXIT
trap 'log "interrupted (INT)"; exit 130' INT
trap 'log "terminated (TERM)"; exit 143' TERM

# ---- preconditions --------------------------------------------------------
D=${1:?usage: M1_GO=1 modem-m1-run.sh <modem-m1 dir> [capture-seconds]}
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
grep -q "RECOVERY STILL ARMED" "$RT" || { log "$RT has no verified restore (EXIT trap): refusing"; exit 1; }

on_49 || { log "phone not reachable on 4.9 Lineage"; exit 1; }
PCB=$(rtj_boot)
[[ $PCB =~ $RTJ_BOOTID_RE ]] || { log "the 4.9 boot id is unreadable: refusing"; exit 1; }
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "rt-op.sh could not be placed on the phone: refusing"; exit 1; }
# (R17b) fenced: the journal made ready (a dead op closed, an earlier boot's reboot confirmed),
# then RECOVERY verified under the phone's lock with nothing dispatched or open
if rtj_ready "$PCB" && rtj_final "$PCB"; then
	VERIFIED=1
else	# refused without any RECOVERY write; possibly an earlier M1's image (RUN-SHEET: restore by hand)
	log "RECOVERY is not the normal image before the trial: refusing (not verified: ${RTJ_WHY:-?}; nothing written; restore it by hand)"
	exit 1
fi
nvref() { # prints "<size> <sha256>" of the 4.9 nv_data.bin, or nothing
	ba 60 shell "su -c 'for f in /mnt/vendor/efs/nv_data.bin /efs/nv_data.bin; do if [ -f \$f ]; then echo \$(stat -c %s \$f) \$(sha256sum \$f | cut -c1-64); break; fi; done'" | tr -d '\r'
}
R1=$(nvref)
sleep "$SAMPLE" &	# waited for, so INT/TERM act at once
wait $!
R2=$(nvref)
[[ $R1 =~ ^[1-9][0-9]{0,11}\ [0-9a-f]{64}$ ]] || { log "could not read the 4.9 NV reference"; exit 1; }
[ "$R1" = "$R2" ] || { log "nv_data.bin changed within ${SAMPLE} s on 4.9: retry (airplane mode first)"; exit 1; }
NVSIZE=${R1%% *}; NVSHA=${R1##* }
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
log "running run-trial.sh on $RUN (image = pack + NV reference record); RECOVERY armed until verified"
VERIFIED=0	# from here RECOVERY may change: only a new verification counts
ARMED=1; TRIAL=1
# (R17 S79) run-trial.sh gets the completed image's digest and the pinned capture's digest: it
# refuses anything else, flashes the bytes it verified, and executes its own copy of the capture
IMGSHA=$(sha256sum < "$PATCHED" | cut -c1-64)
log "image digest $IMGSHA; capture digest ${CAPSHA:0:8} (both passed to run-trial.sh)"
EXPECT_CAP_SHA256=$CAPSHA "$RT" "$RUN" "$SECS" "$CAP" "$IMGSHA" &
CHILD=$!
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
4) log "M1 DID NOT RUN: run-trial.sh rc=4 (no reboot into the trial: the reboot request failed or the 4.9 boot id did not change); verifying RECOVERY" ;;
5) log "M1 FAILED: run-trial.sh rc=5 (the capture failed or shows no launch evidence); verifying RECOVERY" ;;
6) log "M1 INDETERMINATE: run-trial.sh rc=6 (the 4.9 boot id after the return was unreadable: whether the trial ran is unknown; RECOVERY was not restored); verifying RECOVERY through the journal" ;;
*) log "M1 run FAILED: run-trial.sh rc=$rc; RECOVERY may still be armed until verified" ;;
esac
exit "$rc"	# on_exit verifies RECOVERY (ARMED=1) and prints the RESULT line

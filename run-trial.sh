#!/bin/bash
# One RECOVERY diagnostic trial, end to end.
# usage: run-trial.sh <trial-dir> [capture-seconds] [capture-script]
#   trial-dir: Windows-side dir holding recovery.img (+ manifest.json)
#   capture-script: defaults to <trial-dir>/ready-capture.ps1 (READY frame only)
#   RETURN_SECS (env): how long to wait for the phone after the capture (default 420)
#
# Exit status (the run sheets and modem-m1-run.sh rely on these):
#   0  the trial ran: rebooted into the trial and back (two valid 4.9 boot ids that differ), the
#      capture shows launch evidence, RECOVERY restored and verified
#   1  refused or failed before the reboot (preflight, push, flash readback); RECOVERY restored
#      if it had been flashed
#   2  the phone did not return to adb in RETURN_SECS (RECOVERY STILL ARMED)
#   3  RECOVERY could not be restored and verified (RECOVERY STILL ARMED)
#   4  the trial did not run: the reboot request failed or did nothing (the same 4.9 boot was
#      still there after the grace period), or the 4.9 boot id did not change; RECOVERY restored
#      and verified
#   5  the capture failed or shows no launch evidence (non-zero exit, no `done bytes=` line,
#      `done bytes=0`, or `probeSent=False`); RECOVERY restored and verified
#   6  (R13) indeterminate: the 4.9 boot id after the return was unreadable; RECOVERY restored
#      and verified
#   130/143  interrupted by INT/TERM (a flash write, the reboot request or a restore write in
#      progress is finished first; then RECOVERY is restored when that is certain)
#
# Sol modem R8 (R13): INT/TERM during the flash write, the reboot request or a restore write
# are deferred until that adb call has finished (bash runs it in the background and waits for
# it). Each step is appended to trial-progress.log; a write whose completion is unknown (its
# adb call timed out) is logged as `<step>-uncertain`, and then nothing is written over it:
# RECOVERY STILL ARMED until a restorer verifies it once the phone is back. After `adb reboot
# recovery`, the 4.9 adb transport must go away within RUN_TRIAL_REBOOT_GRACE (60 s); if the
# same 4.9 boot is still there, the capture is stopped, RECOVERY restored and verified, rc 4.
# Every adb call is bounded (timeout), the waits are elapsed-time deadlines.
# RUN_TRIAL_ADB, RUN_TRIAL_PS, RUN_TRIAL_CYGPATH, RUN_TRIAL_REBOOT_GRACE and RUN_TRIAL_WRITE_TIMEOUT exist for the host
# test (run-trial-test.sh, mocked phone); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
A=${RUN_TRIAL_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
PSH=${RUN_TRIAL_PS:-powershell.exe}
CYG=${RUN_TRIAL_CYGPATH:-cygpath}
GRACE=${RUN_TRIAL_REBOOT_GRACE:-60}
WT=${RUN_TRIAL_WRITE_TIMEOUT:-120}	# a flash or restore write
# The phone by its USB serial: another adb device (an emulator, the NCM link of a trial) must never
# receive these commands or make them fail with "more than one device".
export ANDROID_SERIAL=${ANDROID_SERIAL:-PHONE_SERIAL}
D=$1; SECS=${2:-180}; CAP=${3:-$D/ready-capture.ps1}
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BOOTID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
log() { echo "[$(date +%H:%M:%S)] $*"; }
ab() { local t=$1; shift; timeout "$t" "$A" "$@"; }	# one adb call, at most $1 seconds
WD=$($CYG -w "$D")
H=$(sha256sum "$D/recovery.img" | cut -c1-64)
log "trial $D image $H"

# Each attempt is judged only on its own artifacts: the capture appends to serial-ready.bin, a
# stale done.flag would end a new capture early, and a return timeout leaves the old pmsg and
# reset-reason in place. Move any earlier attempt's files into attempt-<time>/ (never deleted).
OLD=""
for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log; do
  [ -e "$D/$f" ] && OLD="$OLD $f"
done
if [ -n "$OLD" ]; then
  ARCH="$D/attempt-$(date +%Y%m%d-%H%M%S)"
  mkdir "$ARCH" || { log "cannot create $ARCH"; exit 1; }
  for f in $OLD; do mv "$D/$f" "$ARCH/" || { log "cannot move $f to $ARCH"; exit 1; }; done
  log "earlier attempt's files moved to $ARCH:$OLD"
fi
P=$D/trial-progress.log
progress() { echo "$(date +%H:%M:%S) $*" >> "$P"; }

# ---- INT/TERM: deferred while a write or the reboot request is in flight -----------------
CRIT=; STOPSIG=; CP=
on_sig() {
  if [ -n "$CRIT" ]; then
    [ -z "$STOPSIG" ] && log "interrupted ($1) during $CRIT: finishing it first"
    STOPSIG=$1; return
  fi
  log "interrupted ($1)"
  [ "$1" = INT ] && exit 130
  exit 143
}
trap 'on_sig INT' INT
trap 'on_sig TERM' TERM
stop_if_asked() { [ -n "$STOPSIG" ] || return 0; [ "$STOPSIG" = INT ] && exit 130; exit 143; }
# settle <step> <seconds> <adb args...>: one adb call that INT/TERM do not cut short. Returns its
# status; 124 means it timed out and its effect is unknown (logged as <step>-uncertain).
settle() {
  local step=$1 t=$2 p rc
  shift 2
  CRIT=$step; progress "$step-start"
  ab "$t" "$@" & p=$!
  while :; do wait "$p"; rc=$?; kill -0 "$p" 2>/dev/null || break; done
  if [ "$rc" = 124 ]; then progress "$step-uncertain"; else progress "$step-done rc=$rc"; fi
  CRIT=
  return "$rc"
}

BRIGHT=/data/local/tmp/bright-recovery.img
# Restore source on the phone: its hash must be the normal RECOVERY's (the image is exactly the
# partition). Checked here, before arming, and again before every restore write (Sol modem R6 S39).
bright_ok() { [ "$(ab 60 shell "su -c 'sha256sum $BRIGHT'" 2>/dev/null | tr -d '\r' | cut -c1-64)" = "$RESTORE" ]; }
recovery_sha() { ab 60 shell "su -c 'sha256sum /dev/block/by-name/RECOVERY'" 2>/dev/null | tr -d '\r' | cut -c1-64; }
boot_id() { ab 20 shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r'; }
log "preflight: 4.9 phone, normal RECOVERY, verified restore source"
case "$(ab 20 shell uname -r 2>/dev/null | tr -d '\r')" in
  4.9.*) ;;
  *) log "refused: the phone is not on its normal 4.9 system (or not reachable)"; exit 1 ;;
esac
RH0=$(recovery_sha)
[ "$RH0" = "$RESTORE" ] || { log "refused: RECOVERY is not the normal image before the trial ($RH0); restore it first"; exit 1; }
bright_ok || { log "refused: $BRIGHT on the phone is missing or not the normal image; re-stage it first"; exit 1; }
# Boot id of the 4.9 boot: after the return it must be valid and differ, or the trial did not run
# (Sol modem R7 S49, R8 S55). Read before arming: an unreadable one refuses here.
BOOT0=$(boot_id)
[[ $BOOT0 =~ $BOOTID_RE ]] || { log "refused: the 4.9 boot id is unreadable ('$BOOT0')"; exit 1; }

log "push"
ab 300 push "$WD\\recovery.img" /data/local/tmp/trial-recovery.img >/dev/null || { log "push failed"; exit 1; }
PH=$(ab 60 shell "su -c 'sha256sum /data/local/tmp/trial-recovery.img'" | cut -c1-64)
[ "$PH" = "$H" ] || { log "staged hash mismatch $PH"; exit 1; }

log "wait AshLooper boot=booted"
s=
DL=$((SECONDS + 600))
while [ "$SECONDS" -lt "$DL" ]; do
  s=$(ab 20 shell "su -c 'grep ^boot= /data/adb/modules/AshLooper/settings.prop'" | tr -d '\r')
  [ "$s" = boot=booted ] && break; sleep 10
done
[ "$s" = boot=booted ] || { log "not booted ($s)"; exit 1; }

# Restore the normal RECOVERY (8763860c) and verify it independently. Used on the normal path
# and, through the EXIT trap, on every exit after the trial image was flashed. It only acts when
# the phone is reachable over adb on its normal 4.9 Lineage (never while the trial runs), and
# never over a write whose completion is unknown.
ARMED=0; UNCERTAIN=0
restore_recovery() {
  [ "$UNCERTAIN" = 1 ] && { log "RECOVERY STILL ARMED: an earlier write did not finish in time and may still land; not writing over it (verify once the phone is back: run sheet)"; return 3; }
  ab 20 get-state 2>/dev/null | grep -q device || { log "RECOVERY STILL ARMED: phone not reachable over adb; restore it by hand (see run sheet)"; return 3; }
  case "$(ab 20 shell uname -r 2>/dev/null | tr -d '\r')" in
    4.9.*) ;;
    *) log "RECOVERY STILL ARMED: phone not on the 4.9 kernel; not restoring from here"; return 3 ;;
  esac
  local try rc
  for try in 1 2 3; do
    bright_ok || { log "RECOVERY STILL ARMED: $BRIGHT is missing or not the normal image; not writing it (restore by hand: Odin bright-recovery.tar)"; return 3; }
    settle restore "$WT" shell "su -c 'dd if=$BRIGHT of=/dev/block/by-name/RECOVERY bs=4194304 conv=fsync 2>&1 | tail -1; sync'"
    rc=$?
    if [ "$rc" = 124 ]; then
      UNCERTAIN=1
      log "RECOVERY STILL ARMED: the restore write did not finish within $WT s and may still land; not writing again (verify once the phone is back: run sheet)"
      return 3
    fi
    RH=$(recovery_sha)
    if [ "$RH" = "$RESTORE" ]; then
      ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'"
      ARMED=0; log "RECOVERY restored"; return 0
    fi
    log "RECOVERY restore attempt $try mismatch $RH"
  done
  log "RECOVERY STILL ARMED: restore failed 3 times (RECOVERY=$RH)"; return 3
}
on_exit() {
  rc=$?
  trap - INT TERM
  if [ -n "$CP" ] && kill -0 "$CP" 2>/dev/null; then kill "$CP" 2>/dev/null; wait "$CP" 2>/dev/null; fi
  if [ "$ARMED" = 1 ]; then
    log "exit with the trial RECOVERY still flashed: trying to restore"
    # rc 2 (the phone did not return) already means RECOVERY STILL ARMED: keep it
    restore_recovery || { [ "$rc" = 2 ] || rc=3; }
  fi
  exit $rc
}
trap on_exit EXIT

log "flash RECOVERY"
ARMED=1
settle flash "$WT" shell "su -c 'dd if=/data/local/tmp/trial-recovery.img of=/dev/block/by-name/RECOVERY bs=4194304 conv=fsync 2>&1 | tail -1; sync'"
if [ $? = 124 ]; then
  UNCERTAIN=1
  log "RECOVERY STILL ARMED: the flash write did not finish within $WT s and may still land; not writing over it (verify once the phone is back: run sheet)"
  exit 3
fi
stop_if_asked
RH=$(recovery_sha)
BH=$(ab 60 shell "su -c 'sha256sum /dev/block/by-name/BOOT'" | cut -c1-64)
[ "$RH" = "$H" ] || { log "RECOVERY readback mismatch $RH"; exit 1; }
log "RECOVERY=$RH BOOT=$BH"

TRIAL_RC=0
log "capture ${SECS}s + reboot recovery"
"$PSH" -NoProfile -ExecutionPolicy Bypass -File "$($CYG -w "$CAP")" -Seconds "$SECS" -Out "$WD\\serial-ready.bin" > "$D/capture.log" 2>&1 &
CP=$!
sleep 2
settle reboot 30 reboot recovery
RBC=$?
[ "$RBC" = 0 ] || log "reboot request returned rc $RBC"
stop_if_asked
# (R13 S56) The reboot must take the 4.9 adb transport away within the grace period. If the
# same 4.9 boot is still there after it, the reboot failed or did nothing: stop the capture,
# restore RECOVERY now (not after the whole capture), rc 4. A transport that is present but
# shows another or no boot id is ambiguous: the capture goes on (the boot-id check decides).
gone=0
DL=$((SECONDS + GRACE))
while [ "$SECONDS" -lt "$DL" ]; do
  ab 10 get-state 2>/dev/null | grep -q device || { gone=1; break; }
  sleep 2
done
if [ "$gone" = 0 ] && [ "$(boot_id)" = "$BOOT0" ]; then
  [ "$RBC" = 0 ] && log "TRIAL FAILED: the reboot did nothing (the same 4.9 boot after ${GRACE}s)" ||
    log "TRIAL FAILED: reboot request refused (rc $RBC)"
  kill "$CP" 2>/dev/null; wait "$CP" 2>/dev/null; CP=
  log "capture stopped; restoring RECOVERY now"
  restore_recovery || exit 3
  exit 4
fi
[ "$gone" = 1 ] || log "reboot ambiguous: adb still answers after ${GRACE}s with another or no boot id; the capture goes on"
[ "$RBC" = 0 ] || { [ "$gone" = 1 ] && log "the reboot request returned rc $RBC, but the 4.9 transport went away: the reboot happened"; }
wait $CP; CRC=$?; CP=
stop_if_asked
CLINE=$(grep -a "done bytes=" "$D/capture.log" | tail -1 | tr -d '\r')
log "capture done (rc $CRC): $(tail -1 "$D/capture.log" | tr -d '\r')"
CAPFAIL=
[ "$CRC" = 0 ] || CAPFAIL="capture script exited $CRC"
if [ -z "$CAPFAIL" ]; then
  # (R13 S55) positive launch evidence from this attempt's capture: bytes received, and for a
  # capture that reports it (romram-capture.ps1), PROBE and START sent (probeSent=True)
  if ! [[ $CLINE =~ done\ bytes=([0-9]+) ]]; then
    CAPFAIL="no 'done bytes=' line in capture.log"
  elif [ "${BASH_REMATCH[1]}" = 0 ]; then
    CAPFAIL="the capture received 0 bytes"
  elif [[ $CLINE == *"probeSent="* ]] && [[ $CLINE != *"probeSent=True"* ]]; then
    CAPFAIL="the capture never sent PROBE/START (probeSent not True): the container did not start"
  fi
fi
[ -n "$CAPFAIL" ] && log "TRIAL FAILED: $CAPFAIL"

log "wait for Lineage"
DL=$((SECONDS + ${RETURN_SECS:-420}))
back=0
while :; do
  rem=$((DL - SECONDS)); [ "$rem" -le 0 ] && break
  [ "$rem" -gt 10 ] && rem=10
  ab "$rem" get-state 2>/dev/null | grep -q device && { back=1; break; }
  sleep 1
done
[ "$back" = 1 ] || { log "PHONE DID NOT RETURN (hang?)"; exit 2; }
DL=$((SECONDS + 600))
while [ "$SECONDS" -lt "$DL" ]; do
  [ "$(ab 20 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 5
done
log "kernel $(ab 20 shell uname -r | tr -d '\r')"

ab 60 shell "su -c 'cat /sys/fs/pstore/pmsg-ramoops-0 2>/dev/null'" > "$D/first-return-pmsg.bin"
ab 30 shell "su -c 'cat /proc/reset_reason 2>/dev/null; tr \" \" \"\\n\" < /proc/cmdline | grep -i rst_stat'" > "$D/reset-reason.txt"
BOOT1=
for try in 1 2 3; do BOOT1=$(boot_id); [[ $BOOT1 =~ $BOOTID_RE ]] && break; sleep 5; done
if ! [[ $BOOT1 =~ $BOOTID_RE ]]; then
  log "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable ('$BOOT1'): whether the trial ran is unknown"
  BIDRC=6
elif [ "$BOOT0" = "$BOOT1" ]; then
  log "TRIAL FAILED: the 4.9 boot id did not change (before $BOOT0, after $BOOT1): the trial did not run"
  BIDRC=4
else
  BIDRC=0
fi
# one status: the trial did not run (4) before no launch evidence (5) before indeterminate (6)
if [ "$BIDRC" = 4 ]; then TRIAL_RC=4
elif [ -n "$CAPFAIL" ]; then TRIAL_RC=5
elif [ "$BIDRC" = 6 ]; then TRIAL_RC=6
fi
restore_recovery || exit 3
log "serial bytes $(stat -c %s "$D/serial-ready.bin" 2>/dev/null)"
[ "$TRIAL_RC" = 0 ] || { log "RECOVERY restored, but the trial itself FAILED (rc $TRIAL_RC)"; exit $TRIAL_RC; }

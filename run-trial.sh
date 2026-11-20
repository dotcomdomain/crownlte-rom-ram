#!/bin/bash
# One RECOVERY diagnostic trial, end to end.
# usage: run-trial.sh <trial-dir> [capture-seconds] [capture-script] [expected recovery.img sha256]
#   trial-dir: Windows-side dir holding recovery.img (+ manifest.json)
#   capture-script: defaults to <trial-dir>/ready-capture.ps1 (READY frame only)
#   RETURN_SECS (env): how long to wait for the phone after the capture (default 420)
#   (R16, capture-loss S34 follow-up) the expected sha256 of <trial-dir>/recovery.img, as the 4th
#   argument or EXPECT_IMG_SHA256 (env; both: they must agree): refused before anything touches
#   the phone unless this script's own hash of the image is that digest. The image is hashed once;
#   the copy staged on the phone must have that same digest, and that copy is what is flashed.
#   EXPECT_CAP_SHA256 (env, optional): the capture script's expected sha256, checked before
#   anything touches the phone and again right before the flash.
#
# Exit status (the run sheets and modem-m1-run.sh rely on these):
#   0  the trial ran: a confirmed new 4.9 boot after the reboot, launch evidence in this
#      attempt's capture, RECOVERY restored and verified (the journal shows nothing open)
#   1  refused or failed before the reboot (preflight, push, flash); RECOVERY verified normal
#      again if a flash was dispatched (else rc 3). (R15) This includes a flash that did not start
#      within the wait: the restore cancels its dispatch on the phone
#   2  the phone did not return to adb in RETURN_SECS (RECOVERY STILL ARMED)
#   3  RECOVERY could not be restored and verified (RECOVERY STILL ARMED), including a journal
#      that cannot be read or written. (R14) This includes TRIAL INDETERMINATE: the reboot
#      request may have been accepted but the old 4.9 boot was still there (after the grace
#      period, or after the return), so nothing is restored under a reboot that may still
#      happen; (R15) only a new boot ends it (restore-after-hang.sh --reboot-first <id>)
#   4  the trial did not run: the reboot request was refused before it was sent; RECOVERY
#      restored and verified
#   5  the capture failed or shows no launch evidence; RECOVERY restored and verified
#   6  indeterminate: the 4.9 boot id after the return was unreadable, so the new boot cannot be
#      confirmed; (R14) RECOVERY is then NOT restored (RECOVERY STILL ARMED). Precedence: 4, then
#      6, then 5 (an unknown return identity outranks a failed capture)
#   129/130/143  interrupted by HUP/INT/TERM (deferred while a write or the reboot is in flight)
#
# (R14, the owner's design) Every RECOVERY write is ONE phone-side journaled operation: rt-op.sh,
# started detached, appends start/done/failed lines to /data/local/tmp/trial-journal (fsync'd).
# This script never trusts an adb client's exit status for a write; it waits for the journal line
# (rt-journal.sh). (R15, Sol R10 B1) The intent is journaled first ("dispatched", read back), and
# rt-op.sh runs only under a phone-side lock while its dispatch is still open; a restore cancels
# earlier open dispatches. No write is dispatched while the journal shows a write in flight, an
# open dispatch, an unfinished write from another boot, or a reboot pending on the current boot;
# every journal append is synced and read back. The reboot request is
# journaled as pending before it is sent; RECOVERY is restored only after a confirmed NEW 4.9
# boot, or after a refusal that is definite before dispatch. A missing or unwritable journal
# refuses before arming. HUP/INT/TERM are deferred for the whole dispatch and confirmation of a
# write and for the reboot request; the EXIT cleanup consults the journal. Every adb call is
# bounded (timeout -k), every wait has an elapsed-time deadline. Steps are also appended to
# <trial-dir>/trial-progress.log on the PC.
# (R16, capture-loss 16.2) The capture is supervised: this script never waits for it past a fixed
# deadline, capture-seconds + 15 s from its start. At the deadline it records the timeout,
# requests termination of the capture's process tree (taskkill /T /F, and TERM), waits at most 5 s
# more, and then stops waiting whether or not the capture has exited (a process left running is
# recorded and left alone: TerminateProcess can be delayed by pending serial I/O). A timed-out
# capture is a capture failure (rc 5). The journal, the reboot request, the return wait and the
# RECOVERY restore run after it exactly as after a normal capture.
# RUN_TRIAL_ADB, RUN_TRIAL_PS, RUN_TRIAL_CYGPATH, RUN_TRIAL_REBOOT_GRACE, RUN_TRIAL_TOOLS,
# RUN_TRIAL_TASKKILL, RTJ_OPWAIT and RTJ_POLL exist for the host test (run-trial-test.sh); leave
# them unset.
set -u
export MSYS_NO_PATHCONV=1
A=${RUN_TRIAL_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
PSH=${RUN_TRIAL_PS:-powershell.exe}
CYG=${RUN_TRIAL_CYGPATH:-cygpath}
GRACE=${RUN_TRIAL_REBOOT_GRACE:-60}
TOOLS=${RUN_TRIAL_TOOLS:-$(cd "$(dirname "$0")" && pwd)}
TK=${RUN_TRIAL_TASKKILL:-taskkill.exe}
CAP_MARGIN=15	# the capture deadline: capture-seconds + this, from the capture's start
CAP_GRACE=5	# after the termination request, wait at most this long for the capture to exit
# The phone by its USB serial: another adb device (an emulator, the NCM link of a trial) must never
# receive these commands or make them fail with "more than one device".
export ANDROID_SERIAL=${ANDROID_SERIAL:-PHONE_SERIAL}
D=$1; SECS=${2:-180}; CAP=${3:-$D/ready-capture.ps1}
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
log() { echo "[$(date +%H:%M:%S)] $*"; }
[ -f "$TOOLS/rt-journal.sh" ] && [ -f "$TOOLS/rt-op.sh" ] || { log "refused: rt-journal.sh / rt-op.sh missing in $TOOLS"; exit 1; }
. "$TOOLS/rt-journal.sh"
ab() { rtj_adb "$@"; }	# one bounded adb call
BOOTID_RE=$RTJ_BOOTID_RE
WD=$($CYG -w "$D")
[[ $SECS =~ ^[0-9]+$ ]] || { log "refused: capture-seconds '$SECS' is not a number"; exit 1; }
H=$(sha256sum "$D/recovery.img" | cut -c1-64)
log "trial $D image $H"
# (R16, S34 follow-up) the expected digests, checked before anything touches the phone
EI=${4:-}; EI=${EI,,}; EE=${EXPECT_IMG_SHA256:-}; EE=${EE,,}
[ -n "$EI" ] && [ -n "$EE" ] && [ "$EI" != "$EE" ] && { log "refused: the expected recovery.img sha256 differs between the 4th argument ($EI) and EXPECT_IMG_SHA256 ($EE)"; exit 1; }
EXPH=${EI:-$EE}
if [ -n "$EXPH" ]; then
  [[ $EXPH =~ ^[0-9a-f]{64}$ ]] || { log "refused: the expected recovery.img sha256 '$EXPH' is not 64 hex digits"; exit 1; }
  [ "$H" = "$EXPH" ] || { log "refused: recovery.img has sha256 '$H', not the expected $EXPH"; exit 1; }
  log "recovery.img is the expected image ($EXPH)"
fi
EXPC=${EXPECT_CAP_SHA256:-}; EXPC=${EXPC,,}
cap_ok() { [ "$(sha256sum < "$CAP" 2>/dev/null | cut -c1-64)" = "$EXPC" ]; }
if [ -n "$EXPC" ]; then
  [[ $EXPC =~ ^[0-9a-f]{64}$ ]] || { log "refused: EXPECT_CAP_SHA256 '$EXPC' is not 64 hex digits"; exit 1; }
  cap_ok || { log "refused: the capture script $CAP is not the expected one ($EXPC)"; exit 1; }
  log "capture script is the expected one ($EXPC)"
fi
RID=rt-$(date +%Y%m%d%H%M%S)-$$

# Each attempt is judged only on its own artifacts: the capture appends to serial-ready.bin, a
# stale done.flag would end a new capture early, and a return timeout leaves the old pmsg and
# reset-reason in place. Move any earlier attempt's files into attempt-<time>/ (never deleted).
OLD=""
for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log journal-tail.txt; do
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

# ---- HUP/INT/TERM: deferred while a write or the reboot request is in flight --------------
CRIT=; STOPSIG=; CP=; CAPT0=; CAPSTOP=
on_sig() {
  if [ -n "$CRIT" ]; then
    [ -z "$STOPSIG" ] && log "interrupted ($1) during $CRIT: finishing it first"
    STOPSIG=$1; return
  fi
  log "interrupted ($1)"
  case $1 in HUP) exit 129 ;; INT) exit 130 ;; *) exit 143 ;; esac
}
trap 'on_sig HUP' HUP
trap 'on_sig INT' INT
trap 'on_sig TERM' TERM
stop_if_asked() { [ -n "$STOPSIG" ] || return 0; case $STOPSIG in HUP) exit 129 ;; INT) exit 130 ;; *) exit 143 ;; esac; }

BRIGHT=/data/local/tmp/bright-recovery.img
bright_ok() { [ "$(rtj_bright_sha)" = "$RESTORE" ]; }
boot_id() { rtj_boot; }
log "preflight: 4.9 phone, normal RECOVERY, verified restore source"
case "$(ab 20 shell uname -r 2>/dev/null | tr -d '\r')" in
  4.9.*) ;;
  *) log "refused: the phone is not on its normal 4.9 system (or not reachable)"; exit 1 ;;
esac
# Boot id of the 4.9 boot: after the return a valid one that differs is required (Sol modem R7
# S49, R8 S55). Read before arming: an unreadable one refuses here.
BOOT0=$(boot_id)
[[ $BOOT0 =~ $BOOTID_RE ]] || { log "refused: the 4.9 boot id is unreadable ('$BOOT0')"; exit 1; }
# (R14) the journal: writable, and nothing open on it (a running write, an open dispatch, an
# unfinished one from another boot, a reboot pending on this boot). (R15) Checked before RECOVERY
# is read, so a write that was still in flight cannot change it after the check.
rtj_append "$RID preflight $BOOT0" || { log "refused: the phone journal $RTJ_J is missing or unwritable"; exit 1; }
rtj_ready "$BOOT0" || { log "refused: $RTJ_WHY (resolve it first: run sheet, restore-after-hang.sh)"; exit 1; }
RH0=$(rtj_recovery_sha)
[ "$RH0" = "$RESTORE" ] || { log "refused: RECOVERY is not the normal image before the trial ($RH0); restore it first"; exit 1; }
bright_ok || { log "refused: $BRIGHT on the phone is missing or not the normal image; re-stage it first"; exit 1; }
# the op script on the phone, by hash
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "refused: rt-op.sh could not be placed on the phone"; exit 1; }

log "push"
ab 300 push "$WD\\recovery.img" /data/local/tmp/trial-recovery.img >/dev/null || { log "push failed"; exit 1; }
PH=$(ab 60 shell "su -c 'sha256sum /data/local/tmp/trial-recovery.img'" | tr -d '\r' | cut -c1-64)
[ "$PH" = "$H" ] || { log "staged hash mismatch $PH"; exit 1; }

log "wait AshLooper boot=booted"
s=
DL=$((SECONDS + 600))
while [ "$SECONDS" -lt "$DL" ]; do
  s=$(ab 20 shell "su -c 'grep ^boot= /data/adb/modules/AshLooper/settings.prop'" | tr -d '\r')
  [ "$s" = boot=booted ] && break; sleep 10
done
[ "$s" = boot=booted ] || { log "not booted ($s)"; exit 1; }

# Restore the normal RECOVERY (8763860c) and verify it independently, through the journal. Used on
# the normal path and, through the EXIT trap, on every exit after the trial image was flashed. It
# only acts on the normal 4.9 Lineage, never over a write in flight or an unfinished one, and never
# under a reboot that may still happen (the journal's pending entry for this boot).
ARMED=0; UNCERTAIN=0
restore_recovery() {
  [ "$UNCERTAIN" = 1 ] && { log "RECOVERY STILL ARMED: a write may still land or a reboot may still happen; not writing (verify once the phone is back: run sheet)"; return 3; }
  ab 20 get-state 2>/dev/null | grep -q device || { log "RECOVERY STILL ARMED: phone not reachable over adb; restore it by hand (see run sheet)"; return 3; }
  case "$(ab 20 shell uname -r 2>/dev/null | tr -d '\r')" in
    4.9.*) ;;
    *) log "RECOVERY STILL ARMED: phone not on the 4.9 kernel; not restoring from here"; return 3 ;;
  esac
  local cb rc
  cb=$(boot_id)
  [[ $cb =~ $BOOTID_RE ]] || { log "RECOVERY STILL ARMED: the boot id is unreadable; not restoring (a pending reboot cannot be ruled out)"; return 3; }
  CRIT=restore; progress "restore-start"
  rtj_restore "$RID-r" "$cb"; rc=$?
  [ "$RTJ_UNCERTAIN" = 1 ] && UNCERTAIN=1
  if [ "$rc" = 0 ]; then progress "restore-done rc=0"; else progress "restore-$([ "$UNCERTAIN" = 1 ] && echo uncertain || echo done) rc=$rc"; fi
  CRIT=
  if [ "$rc" = 0 ]; then
    ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'"
    ARMED=0; log "RECOVERY restored"; return 0
  fi
  log "RECOVERY STILL ARMED: $RTJ_WHY"; return 3
}
keep_journal() { rtj_read && printf '%s' "$RTJ_LINES" > "$D/journal-tail.txt"; }
# ---- (R16) the capture supervisor ------------------------------------------------------------
# cap_tree <pid>: CAPTREE = that process and its descendants as this shell sees them, from
# /proc/<pid>/ppid (Cygwin/MSYS) or /proc/<pid>/stat (Linux); builtins only (no fork per process)
cap_tree() {
  local all=" $1 " d p q st more=1
  while [ "$more" = 1 ]; do
    more=0
    for d in /proc/[0-9]*; do
      p=${d#/proc/}
      [[ $all == *" $p "* ]] && continue
      q=
      if [ -r "$d/ppid" ]; then read -r q 2>/dev/null < "$d/ppid"
      elif read -r st 2>/dev/null < "$d/stat"; then st=${st##*) }; q=${st#* }; q=${q%% *}; fi
      [ -n "$q" ] && [[ $all == *" $q "* ]] && { all+="$p "; more=1; }
    done
  done
  CAPTREE=$all
}
# cap_stop: request the termination of the capture's process tree (taskkill /T /F on its Windows
# pid, TERM to every process of the tree), wait for it to exit at most CAP_GRACE seconds from the
# request, then stop waiting either way. CAPSTOP says which; CP is cleared (never waited on
# again: a process stuck in kernel I/O is left alone).
cap_stop() {
  local w dl
  CAPSTOP=
  [ -n "$CP" ] || return 0
  if ! kill -0 "$CP" 2>/dev/null; then wait "$CP" 2>/dev/null; CP=; CAPSTOP="had already exited"; return 0; fi
  dl=$((SECONDS + CAP_GRACE))
  cap_tree "$CP"
  w=; read -r w 2>/dev/null < "/proc/$CP/winpid"; [ -n "$w" ] || w=$CP
  timeout -k 1 3 "$TK" /PID "$w" /T /F > /dev/null 2>&1
  kill -TERM $CAPTREE 2>/dev/null
  while kill -0 "$CP" 2>/dev/null && [ "$SECONDS" -lt "$dl" ]; do sleep 0.5; done
  if kill -0 "$CP" 2>/dev/null; then
    CAPSTOP="still running ${CAP_GRACE}s after the termination request (pid $CP): left alone"
  else
    wait "$CP" 2>/dev/null; CAPSTOP="exited after the termination request"
  fi
  CP=
}
# cap_wait: wait for the capture until its deadline; 0 with CRC when it exited, 1 at the deadline
cap_wait() {
  local dl=$((CAPT0 + SECS + CAP_MARGIN))
  while kill -0 "$CP" 2>/dev/null; do
    [ "$SECONDS" -ge "$dl" ] && return 1
    sleep 0.5
  done
  wait "$CP"; CRC=$?; CP=
  return 0
}
on_exit() {
  rc=$?
  trap '' HUP INT TERM	# the cleanup itself is not interrupted
  if [ -n "$CP" ]; then cap_stop; [ -n "$CAPSTOP" ] && log "capture stopped on exit: $CAPSTOP"; fi
  if [ "$ARMED" = 1 ]; then
    log "exit with the trial RECOVERY still flashed: trying to restore"
    # rc 2 (the phone did not return) and 6 (identity unknown) already mean RECOVERY STILL ARMED
    restore_recovery || { [ "$rc" = 2 ] || [ "$rc" = 6 ] || rc=3; }
  fi
  ab 20 get-state 2>/dev/null | grep -q device && keep_journal
  exit $rc
}
trap on_exit EXIT

# (R16) the capture script once more, right before arming
[ -z "$EXPC" ] || cap_ok || { log "refused: the capture script $CAP changed before the flash (not $EXPC)"; exit 1; }
log "flash RECOVERY"
ARMED=1
CRIT=flash; progress "flash-start"
rtj_dispatch flash "$RID-f" /data/local/tmp/trial-recovery.img "$H" "$BOOT0" write; FRC=$?
case $FRC in
0) progress "flash-done rc=0" ;;
1) progress "flash-done rc=1 ($RTJ_FAIL)" ;;
2) progress "flash-done rc=2 (not launched)" ;;	# nothing launched; the exit restore still verifies RECOVERY
*) if [ "$RTJ_STARTED" = 1 ]; then UNCERTAIN=1; progress "flash-uncertain"; else progress "flash-not-started"; fi ;;
esac
CRIT=
if [ "$FRC" = 3 ] && [ "$UNCERTAIN" = 1 ]; then
  log "RECOVERY STILL ARMED: $RTJ_WHY; not writing over it (verify once the phone is back: run sheet)"
  exit 3
fi
# (R15) a flash that has not started: the restore on exit cancels its open dispatch on the phone
[ "$FRC" = 3 ] && { log "flash failed: $RTJ_WHY; the restore cancels it"; exit 1; }
[ "$FRC" = 2 ] && { log "flash refused: $RTJ_WHY"; exit 1; }
[ "$FRC" = 1 ] && { log "flash failed on the phone: $RTJ_FAIL"; exit 1; }
stop_if_asked
RH=$RTJ_SHA
BH=$(ab 60 shell "su -c 'sha256sum /dev/block/by-name/BOOT'" | tr -d '\r' | cut -c1-64)
[ "$RH" = "$H" ] || { log "RECOVERY readback mismatch $RH"; exit 1; }
log "RECOVERY=$RH BOOT=$BH"

# exact transport state of the pinned phone: device | offline | unauthorized | none | unknown
tstate() {
  local out
  out=$(ab "$1" get-state 2>&1 | tr -d '\r')
  case "$out" in
    device) echo device ;;
    *offline*) echo offline ;;
    *unauthorized*) echo unauthorized ;;
    *"no devices"*|*"not found"*) echo none ;;
    *) echo unknown ;;
  esac
}

TRIAL_RC=0
log "capture ${SECS}s + reboot recovery"
"$PSH" -NoProfile -ExecutionPolicy Bypass -File "$($CYG -w "$CAP")" -Seconds "$SECS" -Out "$WD\\serial-ready.bin" > "$D/capture.log" 2>&1 &
CP=$!; CAPT0=$SECONDS
sleep 2
# (R14) the request is journaled as pending first: until a NEW 4.9 boot is confirmed (or the
# request was refused before it was sent), nothing restores RECOVERY under it
CRIT=reboot; progress "reboot-start"
if ! rtj_append "$RID reboot pending $BOOT0"; then
  rtj_append "$RID reboot refused" >/dev/null 2>&1
  progress "reboot-done rc=journal"; CRIT=
  log "TRIAL FAILED: the reboot request could not be journaled; not sent"
  cap_stop
  restore_recovery || exit 3
  exit 4
fi
RBOUT=$(ab 30 reboot recovery 2>&1); RBC=$?	# adb's own status (not a pipe's)
RBOUT=${RBOUT//$'\r'/}
progress "reboot-done rc=$RBC"
CRIT=
stop_if_asked
# a refusal is definite only when adb itself refused before sending anything
if [ "$RBC" != 0 ] && [[ $RBOUT =~ ^error:\ (no\ devices|device\ offline|device\ unauthorized|device\ .*\ not\ found|more\ than\ one) ]]; then
  log "TRIAL FAILED: reboot request refused (rc $RBC: $RBOUT)"
  rtj_append "$RID reboot refused" || log "the refusal could not be journaled"
  cap_stop
  log "capture stopped; restoring RECOVERY now"
  restore_recovery || exit 3
  exit 4
fi
[ "$RBC" = 0 ] || log "reboot request returned rc $RBC ($RBOUT): it may have been accepted"
# (R13 S56, R14) the 4.9 transport must be gone (none, three polls in a row) within the grace
# period; offline/unauthorized/unknown do not count. Polls are capped to the grace left.
gone=0; nones=0
DL=$((SECONDS + GRACE))
while :; do
  rem=$((DL - SECONDS)); [ "$rem" -le 0 ] && break
  [ "$rem" -gt 10 ] && rem=10
  st=$(tstate "$rem")
  if [ "$st" = none ]; then nones=$((nones + 1)); else nones=0; fi
  [ "$nones" -ge 3 ] && { gone=1; break; }
  rem=$((DL - SECONDS)); [ "$rem" -gt 2 ] && rem=2
  [ "$rem" -gt 0 ] && sleep "$rem"
done
if [ "$gone" = 0 ]; then
  B=$(boot_id)
  if [ "$B" = "$BOOT0" ]; then
    log "TRIAL INDETERMINATE: the reboot request may have been accepted, but the 4.9 boot $BOOT0 is still there after ${GRACE}s"
    rtj_append "$RID reboot indeterminate $BOOT0" || log "the indeterminate reboot could not be journaled (the pending entry stays)"
    cap_stop
    UNCERTAIN=1
    log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $RID (run sheet)"
    exit 3
  fi
  log "reboot ambiguous: after ${GRACE}s the transport is '$st' and the boot id '${B:-unreadable}'; the capture goes on"
fi
CAPFAIL=
if cap_wait; then
  CRCT=$CRC
else
  # (R16) the deadline: record it, request termination, a short grace, then go on regardless
  CTO=$((SECONDS - CAPT0)); CRCT=timeout
  log "capture timed out after ${CTO}s (deadline: ${SECS}s + ${CAP_MARGIN}s): requesting termination of its process tree"
  progress "capture-timeout ${CTO}s"
  cap_stop
  log "capture $CAPSTOP"
  progress "capture-stop $CAPSTOP"
  CAPFAIL="capture timed out after ${CTO}s ($CAPSTOP)"
fi
stop_if_asked
CLINE=$(grep -a "done bytes=" "$D/capture.log" | tail -1 | tr -d '\r')
log "capture done (rc $CRCT): $(tail -1 "$D/capture.log" | tr -d '\r')"
[ -n "$CAPFAIL" ] || [ "$CRC" = 0 ] || CAPFAIL="capture script exited $CRC"
if [ -z "$CAPFAIL" ]; then
  # (R13 S55, R14 S68) positive launch evidence from this attempt's capture: bytes received; for a
  # ROM-RAM capture (it reports probeSent), PROBE and START sent AND the device's own record that
  # the container started, in this attempt's serial file
  if ! [[ $CLINE =~ done\ bytes=([0-9]+) ]]; then
    CAPFAIL="no 'done bytes=' line in capture.log"
  elif [ "${BASH_REMATCH[1]}" = 0 ]; then
    CAPFAIL="the capture received 0 bytes"
  elif [[ $CLINE == *"probeSent="* ]]; then
    if [[ $CLINE != *"probeSent=True"* ]]; then
      CAPFAIL="the capture never sent PROBE/START (probeSent not True): the container did not start"
    elif ! grep -aqE "crownlte-diag: ROMRAM container outer_pid=[0-9]+ started" "$D/serial-ready.bin" 2>/dev/null; then
      CAPFAIL="no 'ROMRAM container outer_pid=... started' record in this attempt's serial capture: the container did not start"
    fi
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
K1=$(ab 20 shell uname -r | tr -d '\r')
log "kernel $K1"

ab 60 shell "su -c 'cat /sys/fs/pstore/pmsg-ramoops-0 2>/dev/null'" > "$D/first-return-pmsg.bin"
ab 30 shell "su -c 'cat /proc/reset_reason 2>/dev/null; tr \" \" \"\\n\" < /proc/cmdline | grep -i rst_stat'" > "$D/reset-reason.txt"
BOOT1=
for try in 1 2 3; do BOOT1=$(boot_id); [[ $BOOT1 =~ $BOOTID_RE ]] && break; sleep 5; done
if ! [[ $BOOT1 =~ $BOOTID_RE ]]; then
  log "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable ('$BOOT1'): whether the trial ran is unknown"
  log "RECOVERY STILL ARMED: a new boot cannot be confirmed, so RECOVERY is not restored from here (run sheet)"
  UNCERTAIN=1
  exit 6
elif [ "$BOOT0" = "$BOOT1" ]; then
  log "TRIAL INDETERMINATE: the 4.9 boot id did not change (before $BOOT0, after $BOOT1): the trial did not run, and the reboot request may still be pending"
  rtj_append "$RID reboot indeterminate $BOOT0" || true
  UNCERTAIN=1
  log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $RID (run sheet)"
  exit 3
fi
case "$K1" in 4.9.*) ;; *) log "RECOVERY STILL ARMED: back on '$K1', not on 4.9"; UNCERTAIN=1; exit 3 ;; esac
rtj_append "$RID reboot confirmed $BOOT1" || log "the confirmed reboot could not be journaled (restore checks it again)"
[ -n "$CAPFAIL" ] && TRIAL_RC=5
restore_recovery || exit 3
log "serial bytes $(stat -c %s "$D/serial-ready.bin" 2>/dev/null)"
[ "$TRIAL_RC" = 0 ] || { log "RECOVERY restored, but the trial itself FAILED (rc $TRIAL_RC)"; exit $TRIAL_RC; }

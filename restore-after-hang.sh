#!/bin/bash
# Wait for the phone to come back on Lineage (after a manual force restart),
# then restore the stock RECOVERY exactly like run-trial.sh does.
# Pinned to the phone's USB serial (never an emulator or a trial's NCM adb); it writes RECOVERY
# only on the normal 4.9 system and only from a restore source whose hash is the normal image's
# (Sol modem R6 S39).
# (Sol modem R8 S57) Elapsed-time deadlines: 15 min for adb to come back (then the Odin
# fallback), 10 min for boot_completed; every adb call is bounded by `timeout`, the waits by
# the time left. A restore write that does not finish within 120 s may still land: then it says
# RECOVERY STILL ARMED and does not write again (verify once more later, or Odin).
# Exit: 0 RECOVERY verified normal (already, or restored); 3 RECOVERY STILL ARMED.
# RAH_ADB and RAH_ADB_WAIT exist for the host test (run-trial-test.sh); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
ADB=${RAH_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
# Always the phone itself, never an inherited override (Sol modem R7 S52).
export ANDROID_SERIAL=PHONE_SERIAL
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BRIGHT=/data/local/tmp/bright-recovery.img
log() { echo "[$(date +%H:%M:%S)] $*"; }
# ab <seconds> <adb args>: one adb call to the phone, at most $1 seconds
ab() { local t=$1; shift; [ "$t" -lt 1 ] && return 124; timeout "$t" "$ADB" -s PHONE_SERIAL "$@"; }
# left <deadline> <cap>: the seconds a call may take before the deadline, at most <cap>
left() { local r=$(($1 - SECONDS)); [ "$r" -gt "$2" ] && r=$2; echo "$r"; }
# Bounded wait (Sol modem R7 S44): 15 min, then the owner falls back to Odin (see the run sheet).
DL=$((SECONDS + ${RAH_ADB_WAIT:-900}))
up=0
while [ "$SECONDS" -lt "$DL" ]; do
  ab "$(left $DL 10)" get-state 2>/dev/null | grep -q device && { up=1; break; }
  sleep 10
done
[ "$up" = 1 ] || { log "RECOVERY STILL ARMED: the phone did not come back on adb within 15 min; use the Odin fallback (rollback/bright-recovery.tar)"; exit 3; }
log "phone back: waiting for boot_completed"
DL=$((SECONDS + 600))
while [ "$SECONDS" -lt "$DL" ]; do
  [ "$(ab "$(left $DL 20)" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 5
done
K=$(ab 20 shell uname -r | tr -d '\r')
log "kernel $K"
case "$K" in
  4.9.*) ;;
  *) log "RECOVERY STILL ARMED: not the normal 4.9 system; not restoring from here"; exit 3 ;;
esac
ab 20 shell "su -c 'cat /proc/reset_reason 2>/dev/null'" | tr -d '\r'
RH=$(ab 60 shell "su -c 'sha256sum /dev/block/by-name/RECOVERY'" | tr -d '\r' | cut -c1-64)
if [ "$RH" = "$RESTORE" ]; then
  log "RECOVERY already the normal image ($RH)"
else
  BH=$(ab 60 shell "su -c 'sha256sum $BRIGHT'" | tr -d '\r' | cut -c1-64)
  [ "$BH" = "$RESTORE" ] || { log "RECOVERY STILL ARMED: $BRIGHT is missing or not the normal image ($BH); not writing it (Odin bright-recovery.tar)"; exit 3; }
  ab 120 shell "su -c 'dd if=$BRIGHT of=/dev/block/by-name/RECOVERY bs=4194304 conv=fsync 2>&1 | tail -1; sync; rm -f /data/local/tmp/trial-recovery.img'"
  [ $? = 124 ] && { log "RECOVERY STILL ARMED: the restore write did not finish within 120 s and may still land; not writing again (check RECOVERY's hash later, or Odin)"; exit 3; }
  RH=$(ab 60 shell "su -c 'sha256sum /dev/block/by-name/RECOVERY'" | tr -d '\r' | cut -c1-64)
  [ "$RH" = "$RESTORE" ] && log "RECOVERY restored ($RH)" || { log "RECOVERY RESTORE MISMATCH $RH"; exit 3; }
fi
BH=$(ab 60 shell "su -c 'sha256sum /dev/block/by-name/BOOT'" | tr -d '\r' | cut -c1-64)
log "BOOT $BH"

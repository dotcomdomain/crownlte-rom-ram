#!/bin/bash
# Wait for the phone to come back on Lineage (after a manual force restart),
# then restore the stock RECOVERY exactly like run-trial.sh does.
# usage: restore-after-hang.sh [--accept-unfinished <journal id>]
# Pinned to the phone's USB serial (never an emulator or a trial's NCM adb); it writes RECOVERY
# only on the normal 4.9 system and only from a restore source whose hash is the normal image's
# (Sol modem R6 S39).
# (Sol modem R8 S57) Elapsed-time deadlines: 15 min for adb to come back (then the Odin
# fallback), 10 min for boot_completed; every adb call is bounded by `timeout -k`.
# (R14) The write is a journaled phone-side operation (rt-op.sh through rt-journal.sh, as in
# run-trial.sh). It refuses:
# - while a run-trial.sh or modem-m1-run.sh runs on this PC (S51, S66);
# - while the phone journal shows a write still running (it waits, bounded) or a reboot pending
#   on the current boot;
# - while the journal shows a write started on another boot without an end.
# A write whose writer died on this boot is closed as abandoned (nothing is in flight any more).
# After review (run sheet), --accept-unfinished <id> closes that one open journal entry
# (abandoned / resolved) and goes on.
# Exit: 0 RECOVERY verified normal (already, or restored); 3 RECOVERY STILL ARMED.
# RAH_ADB, RAH_ADB_WAIT, RAH_TOOLS, RAH_CYGPATH, RAH_PROC_RE, RTJ_OPWAIT and RTJ_POLL exist for the host test
# (run-trial-test.sh); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
A=${RAH_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
TOOLS=${RAH_TOOLS:-$(cd "$(dirname "$0")" && pwd)}
CYG=${RAH_CYGPATH:-cygpath}
# Always the phone itself, never an inherited override (Sol modem R7 S52), and -s on every call.
export ANDROID_SERIAL=PHONE_SERIAL
RTJ_S=PHONE_SERIAL
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BRIGHT=/data/local/tmp/bright-recovery.img
log() { echo "[$(date +%H:%M:%S)] $*"; }
ACCEPT=
if [ "${1:-}" = --accept-unfinished ]; then ACCEPT=${2:-}; [ -n "$ACCEPT" ] || { log "usage: restore-after-hang.sh [--accept-unfinished <journal id>]"; exit 3; }; fi
[ -f "$TOOLS/rt-journal.sh" ] && [ -f "$TOOLS/rt-op.sh" ] || { log "RECOVERY STILL ARMED: rt-journal.sh / rt-op.sh missing in $TOOLS"; exit 3; }
. "$TOOLS/rt-journal.sh"
ab() { rtj_adb "$@"; }
# left <deadline> <cap>: the seconds a call may take before the deadline, at most <cap>
left() { local r=$(($1 - SECONDS)); [ "$r" -gt "$2" ] && r=$2; echo "$r"; }

# (R14 S66) never while a trial or the M1 wrapper runs on this PC: they restore themselves
PROC_RE=${RAH_PROC_RE:-'(^|/|[[:space:]])(run-trial|modem-m1-run)\.sh([[:space:]]|$)'}
for c in /proc/[0-9]*/cmdline; do
  l=$(tr '\0' ' ' < "$c" 2>/dev/null) || continue
  if [[ $l =~ $PROC_RE ]]; then
    log "RECOVERY STILL ARMED: a run-trial.sh / modem-m1-run.sh is still running (${c%/cmdline}): let it finish first (run sheet)"; exit 3
  fi
done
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
CB=$(rtj_boot)
[[ $CB =~ $RTJ_BOOTID_RE ]] || { log "RECOVERY STILL ARMED: the boot id is unreadable; not restoring (a pending reboot cannot be ruled out)"; exit 3; }
rtj_state "$CB" || { log "RECOVERY STILL ARMED: the phone journal $RTJ_J could not be read"; exit 3; }
log "journal: $RTJ_STATE${RTJ_WID:+ (write $RTJ_WID $RTJ_WOP, boot $RTJ_WBOOT)}${RTJ_RID:+ (reboot $RTJ_RID, boot $RTJ_RBOOT)}"
if [ -n "$ACCEPT" ]; then
  case $RTJ_STATE in
  unfinished) [ "$RTJ_WID" = "$ACCEPT" ] || { log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT does not name the open entry ($RTJ_WID)"; exit 3; }
    rtj_append "$RTJ_WID $RTJ_WOP abandoned $(rtj_recovery_sha) $CB" || { log "RECOVERY STILL ARMED: the journal could not be written"; exit 3; }
    log "journal: $RTJ_WID $RTJ_WOP closed as abandoned (reviewed)" ;;
  reboot-pending) [ "$RTJ_RID" = "$ACCEPT" ] || { log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT does not name the open entry ($RTJ_RID)"; exit 3; }
    rtj_append "$RTJ_RID reboot resolved $CB" || { log "RECOVERY STILL ARMED: the journal could not be written"; exit 3; }
    log "journal: reboot $RTJ_RID closed as resolved (reviewed)" ;;
  *) log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT given, but the journal shows nothing unfinished ($RTJ_STATE); run without it"; exit 3 ;;
  esac
fi
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "RECOVERY STILL ARMED: rt-op.sh could not be placed on the phone"; exit 3; }
rtj_restore "rah-$(date +%Y%m%d%H%M%S)-$$" "$CB"; rc=$?
if [ "$rc" = 0 ]; then
  RH=$(rtj_recovery_sha)
  if [ "$RTJ_WHY" = "RECOVERY is the normal image" ]; then log "RECOVERY already the normal image ($RH)"; else log "RECOVERY restored ($RH)"; fi
  ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'"
else
  case "$RTJ_WHY" in
  *"$BRIGHT is missing"*) log "RECOVERY STILL ARMED: $RTJ_WHY" ;;
  *) log "RECOVERY STILL ARMED: $RTJ_WHY${RTJ_UNCERTAIN:+ }$([ "${RTJ_UNCERTAIN:-0}" = 1 ] && echo '(a write may still land: check RECOVERY'"'"'s hash later, or Odin)')" ;;
  esac
  exit 3
fi
BH=$(ab 60 shell "su -c 'sha256sum /dev/block/by-name/BOOT'" | tr -d '\r' | cut -c1-64)
log "BOOT $BH"

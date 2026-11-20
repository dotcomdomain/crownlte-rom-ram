#!/bin/bash
# Wait for the phone to come back on Lineage (after a manual force restart),
# then restore the stock RECOVERY exactly like run-trial.sh does.
# usage: restore-after-hang.sh [--accept-unfinished <journal id> | --reboot-first <journal id> | --status]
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
# After review (run sheet), --accept-unfinished <id> closes that one unfinished write from another
# boot (abandoned) and goes on.
# (R15, Sol R10 B1) A dispatch on this boot without a start or an end may still start: it is never
# taken as "nothing to do". A restore is written even over a normal RECOVERY, and rt-op.sh cancels
# the dispatch under its phone-side lock; a delayed launch of it then refuses.
# (R15, Sol R10 B2) A reboot pending on THIS boot has no override any more: only a new boot ends
# it. --reboot-first <id> (<id> = the pending reboot's) asks for a normal reboot to the system
# (adb reboot: it boots BOOT, not RECOVERY, so a trial image still in RECOVERY is not started by
# it), journaled as pending too, waits (15 min) for a NEW 4.9 boot id, and then restores. A late
# trial reboot may come first and start the trial image; if the phone then hangs, force-restart it
# and run this script again (run sheet).
# --status (R15) only reads: it prints the journal state and RECOVERY's hash, and exits 0 when the
# journal shows nothing open and RECOVERY is the normal image (3 otherwise). It writes nothing.
# Exit: 0 RECOVERY verified normal (already, or restored) and the journal shows nothing open;
# 3 RECOVERY STILL ARMED.
# RAH_ADB, RAH_ADB_WAIT, RAH_POLL, RAH_TOOLS, RAH_CYGPATH, RAH_PROC_RE, RTJ_OPWAIT and RTJ_POLL exist for the host test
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
ACCEPT=; REBOOT=; STATUS=
USAGE="usage: restore-after-hang.sh [--accept-unfinished <journal id> | --reboot-first <journal id> | --status]"
case "${1:-}" in
'') ;;
--status) STATUS=1; [ $# = 1 ] || { log "$USAGE"; exit 3; } ;;
--accept-unfinished) ACCEPT=${2:-}; [ -n "$ACCEPT" ] && [ $# = 2 ] || { log "$USAGE"; exit 3; } ;;
--reboot-first) REBOOT=${2:-}; [ -n "$REBOOT" ] && [ $# = 2 ] || { log "$USAGE"; exit 3; } ;;
*) log "$USAGE"; exit 3 ;;
esac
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
# back_on_49 <adb wait s>: the phone on adb, boot completed, on 4.9; CB = its (readable) boot id
back_on_49() {
  local dl up=0 k
  dl=$((SECONDS + $1))
  while [ "$SECONDS" -lt "$dl" ]; do
    ab "$(left $dl 10)" get-state 2>/dev/null | grep -q device && { up=1; break; }
    sleep 10
  done
  [ "$up" = 1 ] || { log "RECOVERY STILL ARMED: the phone did not come back on adb within 15 min; use the Odin fallback (rollback/bright-recovery.tar)"; return 3; }
  log "phone back: waiting for boot_completed"
  dl=$((SECONDS + 600))
  while [ "$SECONDS" -lt "$dl" ]; do
    [ "$(ab "$(left $dl 20)" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 5
  done
  k=$(ab 20 shell uname -r | tr -d '\r')
  log "kernel $k"
  case "$k" in
    4.9.*) ;;
    *) log "RECOVERY STILL ARMED: not the normal 4.9 system; not restoring from here"; return 3 ;;
  esac
  ab 20 shell "su -c 'cat /proc/reset_reason 2>/dev/null'" | tr -d '\r'
  CB=$(rtj_boot)
  [[ $CB =~ $RTJ_BOOTID_RE ]] || { log "RECOVERY STILL ARMED: the boot id is unreadable; not restoring (a pending reboot cannot be ruled out)"; return 3; }
}
jstate() {
  rtj_state "$CB" || { log "RECOVERY STILL ARMED: the phone journal $RTJ_J could not be read$([ "$RTJ_MISSING" = 1 ] && echo " (it is missing)")"; exit 3; }
  log "journal: $RTJ_STATE${RTJ_WID:+ (write $RTJ_WID $RTJ_WOP, boot $RTJ_WBOOT)}${RTJ_RID:+ (reboot $RTJ_RID, boot $RTJ_RBOOT)}"
}
# Bounded wait (Sol modem R7 S44): 15 min, then the owner falls back to Odin (see the run sheet).
back_on_49 "${RAH_ADB_WAIT:-900}" || exit 3
jstate
if [ -n "$STATUS" ]; then
  RH=$(rtj_recovery_sha)
  log "RECOVERY ${RH:-unreadable}"
  [ "$RTJ_STATE" = clear ] && [ "$RH" = "$RESTORE" ] && { log "status: nothing open, RECOVERY the normal image"; exit 0; }
  log "status: NOT clear (journal $RTJ_STATE${RTJ_DISP:+; open dispatches: $(tr '\n' ' ' <<< "${RTJ_DISP%$'\n'}")}${RTJ_RPEND:+; reboots pending on this boot: $RTJ_RPEND})"
  exit 3
fi
if [ -n "$ACCEPT" ]; then
  case $RTJ_STATE in
  unfinished) [ "$RTJ_WID" = "$ACCEPT" ] || { log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT does not name the open entry ($RTJ_WID)"; exit 3; }
    rtj_append "$RTJ_WID $RTJ_WOP abandoned $(rtj_recovery_sha) $CB" || { log "RECOVERY STILL ARMED: the journal could not be written"; exit 3; }
    log "journal: $RTJ_WID $RTJ_WOP closed as abandoned (reviewed)" ;;
  reboot-pending) log "RECOVERY STILL ARMED: reboot $RTJ_RID is pending on this boot: it cannot be accepted, only a new boot ends it: restore-after-hang.sh --reboot-first $RTJ_RID (run sheet)"; exit 3 ;;
  *) log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT given, but the journal shows nothing unfinished ($RTJ_STATE); run without it"; exit 3 ;;
  esac
fi
if [ -n "$REBOOT" ]; then
  # (R15 B2) a normal reboot to the system ends a reboot pending on this boot: nothing is
  # written before a NEW 4.9 boot id is confirmed
  [ "$RTJ_STATE" = reboot-pending ] || { log "RECOVERY STILL ARMED: --reboot-first $REBOOT given, but the journal shows no reboot pending on this boot ($RTJ_STATE); run without it"; exit 3; }
  [[ " $RTJ_RPEND" == *" $REBOOT "* ]] || { log "RECOVERY STILL ARMED: --reboot-first $REBOOT does not name a reboot pending on this boot ($RTJ_RPEND)"; exit 3; }
  OLD=$CB; NR=rah-$(date +%Y%m%d%H%M%S)-$$-reboot
  rtj_append "$NR reboot pending $OLD" || { log "RECOVERY STILL ARMED: the normal reboot could not be journaled; not sent"; exit 3; }
  log "normal reboot to the system (adb reboot), for pending reboot $REBOOT"
  ab 30 reboot >/dev/null 2>&1
  DL=$((SECONDS + ${RAH_ADB_WAIT:-900}))
  new=0
  while [ "$SECONDS" -lt "$DL" ]; do
    b=$(ab "$(left $DL 20)" shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r')
    [[ $b =~ $RTJ_BOOTID_RE ]] && [ "$b" != "$OLD" ] && { new=1; break; }
    sleep "${RAH_POLL:-10}"
  done
  [ "$new" = 1 ] || { log "RECOVERY STILL ARMED: no new boot within 15 min after the normal reboot (boot $OLD still there, or no adb); the pending entries stay open (run sheet)"; exit 3; }
  back_on_49 600 || exit 3
  [ "$CB" != "$OLD" ] || { log "RECOVERY STILL ARMED: the boot id is $OLD again"; exit 3; }
  log "new boot $CB (was $OLD)"
  jstate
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

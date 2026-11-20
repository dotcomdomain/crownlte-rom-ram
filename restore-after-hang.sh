#!/bin/bash
# Wait for the phone to come back on Lineage (after a manual force restart),
# then restore the stock RECOVERY exactly like run-trial.sh does.
# usage: restore-after-hang.sh [--status | --init-journal | --accept-unfinished <id> |
#                               --reboot-first <id>]
# Pinned to the phone's USB serial (never an emulator or a trial's NCM adb); it writes RECOVERY
# only on the normal 4.9 system and only from a restore source whose hash is the normal image's
# (Sol modem R6 S39). Elapsed-time deadlines: 15 min for adb to come back (then the Odin
# fallback), 10 min for boot_completed; every adb call is bounded by `timeout -k` (R8 S57).
# (R14-R17) Every write and every reboot request is the phone's rt-op.sh op, through
# rt-journal.sh, as in run-trial.sh; the journal's state comes from rt-op.sh's own validator.
# It refuses:
# - while a run-trial.sh or modem-m1-run.sh runs on this PC (S51, S66);
# - while the journal is damaged (manual recovery, run sheet) or not initialized;
# - while it shows a reboot requested on the current boot, or a write started on an earlier boot
#   without an end.
# It waits (bounded) for a write that is still running, closes one whose writer is gone on this
# boot (abandoned), confirms a reboot of an earlier boot, and writes a restore over an open
# dispatch (rt-op.sh cancels the dispatch under its lock: a late launch of it refuses).
# Options:
# --status            only reads: the journal state and RECOVERY's hash; exit 0 when nothing is
#                     open and RECOVERY is the normal image (3 otherwise). It writes nothing;
#                     (R17b) its check is the fenced one (rt-op.sh verify takes the phone's lock).
# (R17b) Every verification is fenced (rt-journal.sh rtj_verify: under the phone's lock, nothing
# dispatched or open, this side's own read-back between two checks of the same journal). The
# one exception is --init-journal: before the journal exists no op can be admitted at all.
# --init-journal      the explicit first step on a phone: creates the journal (rt-op.sh init).
#                     Refused when the journal or its init marker exists, or RECOVERY is not the
#                     normal image. Run it only right after a normal reboot (run sheet).
# --accept-unfinished <id>  after review: closes that one write started on an earlier boot
#                     (abandoned, reviewed), then restores.
# --reboot-first <id> (<id>: a reboot requested on this boot) the phone's own reboot-system op (it
#                     boots BOOT, not RECOVERY), admitted while that request is open; then waits
#                     (15 min) for a NEW 4.9 boot id, and restores. A late trial reboot may come
#                     first and start the trial image; if the phone hangs, force-restart it and
#                     run this script again (run sheet).
# Exit: 0 RECOVERY verified normal (already, or restored) and the journal shows nothing open;
# 3 RECOVERY STILL ARMED (or not verified).
# RAH_ADB, RAH_ADB_WAIT, RAH_POLL, RAH_TOOLS, RAH_CYGPATH, RAH_PROC_RE, RTJ_OPWAIT and RTJ_POLL
# exist for the host test (run-trial-test.sh); leave them unset.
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
ACCEPT=; REBOOT=; STATUS=; INIT=
USAGE="usage: restore-after-hang.sh [--status | --init-journal | --accept-unfinished <journal id> | --reboot-first <journal id>]"
case "${1:-}" in
'') ;;
--status) STATUS=1; [ $# = 1 ] || { log "$USAGE"; exit 3; } ;;
--init-journal) INIT=1; [ $# = 1 ] || { log "$USAGE"; exit 3; } ;;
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
  rtj_state "$CB" || { log "RECOVERY STILL ARMED: the phone journal could not be read (no complete answer from rt-op.sh)"; exit 3; }
  log "journal: $RTJ_STATE${RTJ_ERR:+ ($RTJ_ERR)}"
  [ -n "$RTJ_ITEMS" ] && while read -r i; do [ -n "$i" ] && log "journal: open: $i"; done <<< "$RTJ_ITEMS"
  return 0
}
# Bounded wait (Sol modem R7 S44): 15 min, then the owner falls back to Odin (see the run sheet).
back_on_49 "${RAH_ADB_WAIT:-900}" || exit 3
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "RECOVERY STILL ARMED: rt-op.sh could not be placed on the phone"; exit 3; }
if [ -n "$INIT" ]; then
  RH=$(rtj_recovery_sha)
  [ "$RH" = "$RESTORE" ] || { log "refused: RECOVERY is not the normal image (${RH:-unreadable}): the journal is initialized only over a verified normal RECOVERY"; exit 3; }
  rtj_admin init "$(rtj_nonce init)" || { log "refused: rt-op.sh init: $(tr '\n' ' ' <<< "$RTJ_OUT")"; exit 3; }
  jstate
  [ "$RTJ_STATE" = clear ] || { log "the new journal is not clear ($RTJ_STATE)"; exit 3; }
  log "journal initialized on boot $CB; RECOVERY verified $RH"
  exit 0
fi
jstate
if [ -n "$STATUS" ]; then
  RTJ_WHY=
  if [ "$RTJ_STATE" = clear ] && rtj_verify "$CB" "$RESTORE"; then
    log "RECOVERY $RTJ_HASH (verified under the phone's lock)"
    log "status: nothing open, RECOVERY the normal image"; exit 0
  fi
  RH=$(rtj_recovery_sha)
  log "RECOVERY ${RH:-unreadable (no checked answer)} (not verified${RTJ_WHY:+: $RTJ_WHY})"
  log "status: NOT clear (journal $RTJ_STATE${RTJ_ERR:+: $RTJ_ERR})"
  exit 3
fi
case $RTJ_STATE in
damaged) log "RECOVERY STILL ARMED: the phone journal is damaged ($RTJ_ERR): manual recovery (run sheet)"; exit 3 ;;
uninitialized) log "RECOVERY STILL ARMED: the phone journal is not initialized: restore-after-hang.sh --init-journal (run sheet)"; exit 3 ;;
boot-changed) log "RECOVERY STILL ARMED: $RTJ_ERR"; exit 3 ;;
esac
if [ -n "$ACCEPT" ]; then
  case $RTJ_STATE in
  unfinished)
    grep -q "^$ACCEPT [a-z-]* unfinished " <<< "$RTJ_ITEMS" || { log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT does not name an unfinished write ($(tr '\n' ' ' <<< "$RTJ_ITEMS"))"; exit 3; }
    rtj_admin abandon "$ACCEPT" "$CB" reviewed || { log "RECOVERY STILL ARMED: $ACCEPT could not be closed ($(tr '\n' ' ' <<< "$RTJ_OUT"))"; exit 3; }
    log "journal: $ACCEPT closed as abandoned (reviewed)" ;;
  reboot-pending) log "RECOVERY STILL ARMED: reboot $RTJ_WID is requested on this boot: it cannot be accepted, only a new boot ends it: restore-after-hang.sh --reboot-first $RTJ_WID (run sheet)"; exit 3 ;;
  *) log "RECOVERY STILL ARMED: --accept-unfinished $ACCEPT given, but the journal shows nothing unfinished ($RTJ_STATE); run without it"; exit 3 ;;
  esac
fi
if [ -n "$REBOOT" ]; then
  # (R15 B2, R17 S73) the phone's own reboot-system op ends a reboot requested on this boot;
  # nothing is written before a NEW 4.9 boot id is confirmed
  [ "$RTJ_STATE" = reboot-pending ] || { log "RECOVERY STILL ARMED: --reboot-first $REBOOT given, but the journal shows no reboot requested on this boot ($RTJ_STATE); run without it"; exit 3; }
  grep -q "^$REBOOT [a-z-]* reboot-pending " <<< "$RTJ_ITEMS" || { log "RECOVERY STILL ARMED: --reboot-first $REBOOT does not name a reboot requested on this boot"; exit 3; }
  OLD=$CB; NB=$(rtj_nonce rahb)
  log "normal reboot to the system (rt-op.sh reboot-system $NB), for the requested reboot $REBOOT"
  rtj_reboot reboot-system "$NB" "$OLD" reboot-system; rc=$?
  case $rc in
  0) ;;
  1) log "RECOVERY STILL ARMED: the normal reboot was refused on the phone ($RTJ_FAIL)"; exit 3 ;;
  *) log "RECOVERY STILL ARMED: the normal reboot was not issued: $RTJ_WHY"; exit 3 ;;
  esac
  DL=$((SECONDS + ${RAH_ADB_WAIT:-900}))
  new=0
  while [ "$SECONDS" -lt "$DL" ]; do
    b=$(rtj_boot)
    [ -n "$b" ] && [ "$b" != "$OLD" ] && { new=1; break; }
    sleep "${RAH_POLL:-10}"
  done
  [ "$new" = 1 ] || { log "RECOVERY STILL ARMED: no new boot within 15 min after the normal reboot (boot $OLD still there, or no adb); the requests stay open (run sheet)"; exit 3; }
  back_on_49 600 || exit 3
  [ "$CB" != "$OLD" ] || { log "RECOVERY STILL ARMED: the boot id is $OLD again"; exit 3; }
  log "new boot $CB (was $OLD)"
  jstate
fi
rtj_restore rah "$CB"; rc=$?
if [ "$rc" = 0 ]; then
  if [ "$RTJ_WHY" = "RECOVERY is the normal image" ]; then log "RECOVERY already the normal image ($RTJ_HASH)"; else log "RECOVERY restored ($RTJ_HASH)"; fi
  ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'"
  exit 0
fi
case "$RTJ_WHY" in
*"$BRIGHT is missing"*) log "RECOVERY STILL ARMED: $RTJ_WHY" ;;
*) log "RECOVERY STILL ARMED: $RTJ_WHY$([ "${RTJ_UNCERTAIN:-0}" = 1 ] && echo ' (a write may still land: check RECOVERY'"'"'s hash later, or Odin)')" ;;
esac
exit 3

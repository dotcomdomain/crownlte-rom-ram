#!/bin/bash
# Wait for the phone to come back on Lineage (after a manual force restart),
# then restore the stock RECOVERY exactly like run-trial.sh does.
# usage: restore-after-hang.sh [--status | --init-journal | --accept-unfinished <id> |
#                               --reboot-first <id>]
# Pinned to the phone's USB serial (never an emulator or a trial's NCM adb); it writes RECOVERY
# only on the normal 4.9 system and only from a restore source whose hash is the normal image's
# (Sol modem R6 S39). Elapsed-time deadlines: 15 min for adb to come back (then the Odin
# fallback), 10 min for boot_completed; every adb call is bounded by `timeout -k` (R8 S57) and
# (R18) waited for interruptibly.
# (R14-R17) Every write and every reboot request is the phone's rt-op.sh op, through
# rt-journal.sh, as in run-trial.sh; the journal's state comes from rt-op.sh's own validator.
# (R18 A) It first takes the PC-side owner lock of the phone (rt-journal.sh rtj_own): it refuses
# while another tool (run-trial.sh, modem-m1-run.sh, another restore-after-hang.sh) owns it, and
# no other tool can start until it has printed its final verdict.
# It refuses:
# - while the journal is damaged (manual recovery, run sheet) or not initialized;
# - while it shows a reboot requested on the current boot, or a write started on an earlier boot
#   without an end.
# It waits (bounded) for a write that is still running, closes one whose writer is gone on this
# boot (abandoned), confirms a reboot of an earlier boot, and writes a restore over an open
# dispatch (rt-op.sh cancels the dispatch under its lock: a late launch of it refuses).
# (R18b P2) It refuses while Lineage's recovery updater is enabled (persist.vendor.recovery_update:
# vendor_flash_recovery rewrites RECOVERY outside every lock). (R18c PS5) That read-only check comes
# first, before anything is pushed or written, in every mode; --status reports it (exit 3) without
# pushing anything. An updater preflight refusal skips the final verifier, which can write the
# journal. The final verdict holds "as of the fence": a writer outside every lock is out
# of scope by design.
# --status and updater preflight refusals leave the slot and journal untouched and print no slot
# verdict. (R18 C) Other runs that acquire the owner lock end with the
# fenced verification of RECOVERY on the current boot (rt-journal.sh rtj_verdict), printed last,
# after every cleanup: "RECOVERY restored (verified <sha256>)" or "RECOVERY MAY BE ARMED: <why>".
# Options:
# --status            only reads: the journal state and RECOVERY's hash; exit 0 when nothing is
#                     open and RECOVERY is the normal image (3 otherwise; (R18) also on an
#                     unresolved slot, which only a run without options resolves). It writes nothing;
#                     (R17b) its check is the fenced one (rt-op.sh verify takes the phone's lock).
# (R17b) Every verification is fenced (rt-journal.sh rtj_verify: under the phone's lock, nothing
# dispatched or open, this side's own read-back between two checks of the same journal).
# --init-journal      the explicit first step on a phone: creates the journal (rt-op.sh init, under
#                     the phone's lock). Refused when the journal or its init marker exists, or
#                     RECOVERY is not the normal image; (R18 S108) it too ends with the final
#                     verdict. Run it only right after a normal reboot (run sheet).
# --accept-unfinished <id>  after review: closes that one write started on an earlier boot
#                     (abandoned, reviewed), then restores.
# --reboot-first <id> (<id>: a reboot requested on this boot) the phone's own reboot-system op (it
#                     boots BOOT, not RECOVERY), admitted while that request is open; then waits
#                     (15 min) for a NEW 4.9 boot id, and restores. A late trial reboot may come
#                     first and start the trial image; if the phone hangs, force-restart it and
#                     run this script again (run sheet).
# Signals (R18 S104): HUP/INT/TERM are deferred while a restore write or the normal reboot is in
# flight (then it finishes, and the final verdict follows); otherwise the run stops and the final
# verdict follows. A second signal stops at once: no more waiting, no verdict, exit 3 with the
# "RECOVERY MAY BE ARMED" line naming what to run next.
# (R18c PB2) The traps are in place before the owner lock: a signal while it is being taken is
# handled right after it, so every exit that holds the lock prints the final verdict; once the
# verdict is decided, no signal prints another. (R18c PS1) Every exit first ends and reaps the adb
# call in flight (TERM, a 2 s grace, KILL), so no client acts after this tool has exited.
# Exit: 0 RECOVERY verified normal by the final verdict and the requested action done; 3 otherwise
# ("RECOVERY MAY BE ARMED", a refusal, or a usage error). (R18c, the R18b P9 note) Unlike
# run-trial.sh and modem-m1-run.sh, an interrupted run exits 3 even when the final verdict verified
# RECOVERY: the action it was asked for (the restore, the reboot first, the init) was not completed,
# and the run sheet runs it again.
# RAH_ADB, RAH_ADB_WAIT, RAH_POLL, RAH_TOOLS, RAH_CYGPATH, RTJ_OWNER_LOCK, RTJ_OPWAIT and RTJ_POLL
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
# (R18) log() writes to fd 5, this script's own stdout saved at its start: a message from a signal
# handler that runs while a function's output is redirected (an adb answer into a temp file) still
# reaches the terminal, and never lands in the answer being parsed
exec 5>&1
log() { echo "[$(date +%H:%M:%S)] $*" >&5; }
ACCEPT=; REBOOT=; STATUS=; INIT=; PDIR=
USAGE="usage: restore-after-hang.sh [--status [--panic <trial dir>] | --init-journal | --accept-unfinished <journal id> | --reboot-first <journal id>]"
case "${1:-}" in
'') ;;
# (panic fix1, finding 3) --status --panic <trial dir>: the fenced closure of a panic-series run
# (A10.3 row 1a): besides RECOVERY, BOOT must be the run's daily_boot_sha256 (rt-op.sh bootsha,
# in its own call); then /proc/last_kmsg and the pmsg are saved whole (sha256 on both sides) as
# panic/last_kmsg-handoff.bin and panic/pmsg-handoff.bin (once; never overwritten), the E7 window
# goes to panic/e7-handoff.txt, and panic/closure.txt records the closure for panic-score.pl.
# (fix6) Once per run: refused when a closure is recorded or its evidence exists ((fix7) checked under
# the PC owner lock); each evidence read
# is bound to the closure's boot (closure_boot; lk_boot, pmsg_boot: the boot id before and after it).
# Reads only on the phone, like --status; it writes only into <trial dir>/panic on the PC.
--status) STATUS=1
	if [ $# = 3 ] && [ "$2" = --panic ]; then PDIR=$3; elif [ $# != 1 ]; then log "$USAGE"; exit 3; fi ;;
--init-journal) INIT=1; [ $# = 1 ] || { log "$USAGE"; exit 3; } ;;
--accept-unfinished) ACCEPT=${2:-}; [ -n "$ACCEPT" ] && [ $# = 2 ] || { log "$USAGE"; exit 3; } ;;
--reboot-first) REBOOT=${2:-}; [ -n "$REBOOT" ] && [ $# = 2 ] || { log "$USAGE"; exit 3; } ;;
*) log "$USAGE"; exit 3 ;;
esac
[ -f "$TOOLS/rt-journal.sh" ] && [ -f "$TOOLS/rt-op.sh" ] || { log "RECOVERY MAY BE ARMED: rt-journal.sh / rt-op.sh missing in $TOOLS: nothing checked"; exit 3; }
. "$TOOLS/rt-journal.sh"
if [ -n "$PDIR" ]; then
  # (panic fix1) the run's record: its daily BOOT digest, its reboot id and E7 baseline
  [ -f "$TOOLS/panic-lib.sh" ] && [ -f "$TOOLS/panic-e7.pl" ] || { log "status: refused: panic-lib.sh / panic-e7.pl missing in $TOOLS"; exit 3; }
  PT_TOOLS=$TOOLS; . "$TOOLS/panic-lib.sh"
  PF=$PDIR/panic/closure.txt
  PT_DAILY=$(sed -n 's/^daily=\([0-9a-f]\{64\}\)\r\{0,1\}$/\1/p' "$PDIR/panic/run.txt" 2>/dev/null | tail -1)
  PRID=$(sed -n 's/^reboot_id=\([A-Za-z0-9_]\{1,64\}\)\r\{0,1\}$/\1/p' "$PDIR/panic/facts.txt" 2>/dev/null | tail -1)
  PC0=$(sed -n 's/^c0=\([0-9]\{1,\}\)\r\{0,1\}$/\1/p' "$PDIR/panic/facts.txt" 2>/dev/null | tail -1)
  [ -n "$PT_DAILY" ] && [ -n "$PRID" ] && [ -d "$PDIR/panic" ] || { log "status: refused: $PDIR/panic has no run record (daily, reboot_id)"; exit 3; }
fi
# (fix6, item 3) rah_closure_once: a closure is recorded once: a run that recorded "closure ok", or left
# any closure evidence file, is never closed again (no new stamp over retained evidence). A closure
# that ended "not-clear" (nothing collected) may be run again. (fix7, item 4) Checked only under the PC
# owner lock (right after rtj_own, before anything touches the phone): two closures cannot both pass
# it, since the first one holds the lock until it has written its record and exited
rah_closure_once() {
  local f
  for f in last_kmsg-handoff.bin pmsg-handoff.bin e7-handoff.txt; do
    [ -e "$PDIR/panic/$f" ] && { log "status: refused: $PDIR/panic/$f exists: this run's closure evidence is recorded already and is never restamped (to close again, move panic/closure.txt and the *-handoff files aside by hand first)"; exit 3; }
  done
  if grep -qx 'closure=ok' "$PF" 2>/dev/null; then log "status: refused: $PF records a closure already: never restamped (to close again, move it and the *-handoff files aside by hand first)"; exit 3; fi
  return 0
}
# (fix6, item 3) rah_cbind <lk|pmsg> <boot id before the read> <boot id after it>: <key>_boot = CB (the
# boot the closure verified RECOVERY and BOOT on) when both reads are CB, else "mismatch"
rah_cbind() {
  if [[ $2 =~ $RTJ_BOOTID_RE ]] && [ "$2" = "$CB" ] && [ "$3" = "$CB" ]; then pt_fact "$PF" "$1_boot" "$CB"
  else pt_fact "$PF" "$1_boot" mismatch; log "panic: the boot id was '${2:-unreadable}' before and '${3:-unreadable}' after the $1 read, not the closure's boot $CB: not closure evidence"; fi
}
ab() { rtj_adb "$@"; }
# left <deadline> <cap>: the seconds a call may take before the deadline, at most <cap>
left() { local r=$(($1 - SECONDS)); [ "$r" -gt "$2" ] && r=$2; echo "$r"; }
nap() { sleep "$1" & rtj_wait $!; }	# an interruptible sleep

# ---- signals and the final verdict ------------------------------------------------------------
CRIT=; STOPSIG=; ESC=0; ONEXIT=0; VERDICT=0; OK=0; HANDOFF=; PREFLIGHT=
on_sig() {
  if [ -n "$STOPSIG" ]; then	# the second signal: stop at once
    trap '' HUP INT TERM
    ESC=1
    rtj_kill_adb	# (R18b P5) no adb client acts after this exit
    log "interrupted again ($1): stopping now (nothing more is waited for or written)"
    if [ "$RTJ_OWNED" != 1 ]; then
      log "not started: another owner holds the PC lock (owner lock $RTJ_OWNER_LOCK)"
    elif [ -z "$STATUS" ]; then
      log "RECOVERY MAY BE ARMED: stopped by a second signal (not verified); ${HANDOFF:-run sheet \"M1: restore RECOVERY by hand\": restore-after-hang.sh again once this one has exited}"
    fi
    rtj_cleanup
    exit 3
  fi
  STOPSIG=$1
  if [ -n "$CRIT" ] || [ "$ONEXIT" = 1 ]; then
    log "interrupted ($1) during ${CRIT:-the final verdict}: finishing it first (a second signal stops at once)"; return
  fi
  log "interrupted ($1): stopping; the final verdict follows (a second signal stops at once)"
  exit 3
}
trap 'on_sig HUP' HUP
trap 'on_sig INT' INT
trap 'on_sig TERM' TERM
on_exit() {
  local rc=$? vr
  [ "$ESC" = 1 ] && exit 3
  ONEXIT=1
  rtj_kill_adb	# (R18c PS1) the call in flight is ended and reaped first
  if [ "$VERDICT" = 1 ]; then
    # Early exits still need the updater check before a verifier can append a journal record.
    if [ -z "$PREFLIGHT" ]; then
      if rtj_no_updater; then PREFLIGHT=passed; else log "refused: $RTJ_WHY"; fi
    fi
    if [ "$PREFLIGHT" != passed ]; then rtj_cleanup; exit 3; fi
    rtj_verdict "${HANDOFF:-}"; vr=$?
    rtj_cleanup
    { [ "$vr" = 0 ] && [ "$OK" = 1 ] && [ -z "$STOPSIG" ]; } && exit 0
    exit 3
  fi
  rtj_cleanup
  exit "$rc"
}
trap on_exit EXIT
stop_if_asked() { [ -z "$STOPSIG" ] || exit 3; }

# (R18 A, replacing the R14 S66 process scan) the owner of the phone on this PC. (R18c PB2) A
# signal while it is being taken is deferred; from the lock on, every exit (not --status) ends with
# the final verdict
CRIT="the owner step"
rtj_own restore-after-hang || { CRIT=; log "refused: another tool owns the phone on this PC (owner lock $RTJ_OWNER_LOCK): nothing touched; let it finish (its final verdict is the RECOVERY state)"; exit 3; }
[ -z "$STATUS" ] && VERDICT=1	# from here every exit ends with the final verdict (not --status)
CRIT=
stop_if_asked
[ -z "$PDIR" ] || rah_closure_once	# (fix7, item 4) under the owner lock

# back_on_49 <adb wait s>: the phone on adb, boot completed, on 4.9; CB = its (readable) boot id
back_on_49() {
  local dl up=0 k
  dl=$((SECONDS + $1))
  while [ "$SECONDS" -lt "$dl" ]; do
    rtj_q "$(left $dl 10)" get-state && [ "$RTJ_Q" = device ] && { up=1; break; }
    nap 10
  done
  [ "$up" = 1 ] || { log "RECOVERY STILL ARMED: the phone did not come back on adb within 15 min; use the Odin fallback (rollback/bright-recovery.tar)"; return 3; }
  log "phone back: waiting for boot_completed"
  dl=$((SECONDS + 600))
  while [ "$SECONDS" -lt "$dl" ]; do
    rtj_q "$(left $dl 20)" shell getprop sys.boot_completed; [ "$RTJ_Q" = 1 ] && break; nap 5
  done
  rtj_q 20 shell uname -r; k=$RTJ_Q
  log "kernel $k"
  case "$k" in
    4.9.*) ;;
    *) log "RECOVERY STILL ARMED: not the normal 4.9 system; not restoring from here"; return 3 ;;
  esac
  rtj_q 20 shell "su -c 'cat /proc/reset_reason 2>/dev/null'" && [ -n "$RTJ_Q" ] && echo "$RTJ_Q"
  rtj_bootv; CB=$RTJ_BOOT
  [[ $CB =~ $RTJ_BOOTID_RE ]] || { log "RECOVERY STILL ARMED: the boot id is unreadable; not restoring (a pending reboot cannot be ruled out)"; return 3; }
}
jstate() {
  rtj_state "$CB" || { log "RECOVERY STILL ARMED: the phone journal could not be read (no complete answer from rt-op.sh)"; exit 3; }
  log "journal: $RTJ_STATE${RTJ_ERR:+ ($RTJ_ERR)}"
  # (R18) a write that ended without proof: RECOVERY's content is unknown until a restore is done
  # or a fenced verification reads the original
  [ "${RTJ_UNRES:-0}" = 1 ] && log "journal: the slot is unresolved (a write ended without proof): a restore, or a verification that reads the original, resolves it"
  [ -n "$RTJ_ITEMS" ] && while read -r i; do [ -n "$i" ] && log "journal: open: $i"; done <<< "$RTJ_ITEMS"
  return 0
}
# Bounded wait (Sol modem R7 S44): 15 min, then the owner falls back to Odin (see the run sheet).
back_on_49 "${RAH_ADB_WAIT:-900}" || exit 3
# (R18b P2, R18c PS5) nothing else on the phone rewrites RECOVERY: Lineage's recovery updater is off.
# Read only, and first: nothing is pushed or written before it, in any mode
PREFLIGHT=checking
if ! rtj_no_updater; then
  if [ -n "$STATUS" ]; then log "status: NOT clear ($RTJ_WHY); nothing pushed or checked further"; else log "refused: $RTJ_WHY"; fi
  exit 3
fi
PREFLIGHT=passed
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "RECOVERY STILL ARMED: rt-op.sh could not be placed on the phone"; exit 3; }
stop_if_asked
if [ -n "$INIT" ]; then
  rtj_hashv "$RTJ_SLOT"; RH=$RTJ_HV
  [ "$RH" = "$RESTORE" ] || { log "refused: RECOVERY is not the normal image (${RH:-unreadable}): the journal is initialized only over a verified normal RECOVERY"; exit 3; }
  rtj_admin init "$(rtj_nonce init)" || { log "refused: rt-op.sh init: $(tr '\n' ' ' <<< "$RTJ_OUT")"; exit 3; }
  jstate
  [ "$RTJ_STATE" = clear ] || { log "the new journal is not clear ($RTJ_STATE)"; exit 3; }
  log "journal initialized on boot $CB"
  OK=1; exit 0	# the final verdict (fenced) follows
fi
jstate
if [ -n "$STATUS" ]; then
  RTJ_WHY=
  if [ "$RTJ_STATE" = clear ] && rtj_verify "$CB" "$RESTORE"; then
    log "RECOVERY $RTJ_HASH (verified under the phone's lock)"
    [ -n "$PDIR" ] || { log "status: nothing open, RECOVERY the normal image"; exit 0; }
    # (panic fix1, finding 3) BOOT pinned too, then the closure's evidence
    if ! pt_bootpin "$CB"; then
      pt_fact "$PF" boot "$PT_BOOTV"; pt_fact "$PF" closure not-clear
      log "status: NOT clear: BOOT is not verified as the daily image ($PT_WHY): Download Mode and Odin daily-boot.tar (A10.4)"; exit 3
    fi
    log "BOOT $PT_BOOTV (the daily image, rt-op.sh bootsha)"
    # (fix6, item 3) one closure per run, never restamped (rah_closure_once, under the owner lock); each
    # evidence read is bound to the boot the closure verified: the boot id right before and right after
    # it must both be CB (lk_boot / pmsg_boot = CB, else "mismatch"; panic-score.pl takes only CB)
    pt_fact "$PF" t_closure "$(date -u +%s)"; pt_fact "$PF" closure_boot "$CB"; pt_fact "$PF" boot "$PT_BOOTV"
    rtj_bootv; cb0=$RTJ_BOOT
    if ab 120 shell "su -c 'cat /proc/last_kmsg'" > "$PDIR/panic/last_kmsg-handoff.bin" 2>/dev/null && pt_xcheck /proc/last_kmsg "$PDIR/panic/last_kmsg-handoff.bin"; then
      pt_fact "$PF" lk_xfer ok
      perl "$TOOLS/panic-e7.pl" window "$PDIR/panic/last_kmsg-handoff.bin" "$PRID" "${PC0:--}" > "$PDIR/panic/e7-handoff.txt" 2>/dev/null
      log "E7 (closure window): $(grep -E '^(w[1-5]|passes|pattern|entry|handoff_only)=' "$PDIR/panic/e7-handoff.txt" | tr '\n' ' ')"
    else pt_fact "$PF" lk_xfer fail; rm -f "$PDIR/panic/last_kmsg-handoff.bin"; log "panic: /proc/last_kmsg was not saved whole (removed; not evidence)"; fi
    rtj_bootv; cb1=$RTJ_BOOT; rah_cbind lk "$cb0" "$cb1"
    if ab 60 shell "su -c 'cat /sys/fs/pstore/pmsg-ramoops-0 2>/dev/null'" > "$PDIR/panic/pmsg-handoff.bin" && pt_xcheck /sys/fs/pstore/pmsg-ramoops-0 "$PDIR/panic/pmsg-handoff.bin"; then pt_fact "$PF" pmsg_xfer ok
    else pt_fact "$PF" pmsg_xfer fail; rm -f "$PDIR/panic/pmsg-handoff.bin"; log "panic: the pmsg was not saved whole (removed; not evidence)"; fi
    rtj_bootv; rah_cbind pmsg "$cb1" "$RTJ_BOOT"
    pt_fact "$PF" closure ok
    log "status: nothing open, RECOVERY the normal image, BOOT the daily image (panic closure recorded: perl panic-score.pl $PDIR)"; exit 0
  fi
  [ -n "$PDIR" ] && pt_fact "$PF" closure not-clear
  rtj_hashv "$RTJ_SLOT"; RH=$RTJ_HV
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
  # (R18 S104) from the dispatch on, an interruption leaves a reboot that may come: the handoff
  HANDOFF="the normal reboot $NB was requested on boot $OLD for $REBOOT: after this tool has exited, restore-after-hang.sh once the phone is back on 4.9 with a NEW boot id (if boot $OLD is still up: restore-after-hang.sh --reboot-first $REBOOT)"
  CRIT="the normal reboot"
  rtj_reboot reboot-system "$NB" "$OLD" reboot-system; rc=$?
  case $rc in
  0|4) ;;
  1) CRIT=; log "RECOVERY STILL ARMED: the normal reboot was refused on the phone ($RTJ_FAIL)"; exit 3 ;;
  *) CRIT=; log "RECOVERY STILL ARMED: the normal reboot could not be confirmed: $RTJ_WHY"; exit 3 ;;
  esac
  DL=$((SECONDS + ${RAH_ADB_WAIT:-900}))
  new=0
  while [ "$SECONDS" -lt "$DL" ]; do
    rtj_bootv; b=$RTJ_BOOT
    [ -n "$b" ] && [ "$b" != "$OLD" ] && { new=1; break; }
    nap "${RAH_POLL:-10}"
  done
  [ "$new" = 1 ] || { log "RECOVERY STILL ARMED: no new boot within 15 min after the normal reboot (boot $OLD still there, or no adb); the requests stay open (run sheet)"; exit 3; }
  back_on_49 600 || exit 3
  [ "$CB" != "$OLD" ] || { log "RECOVERY STILL ARMED: the boot id is $OLD again"; exit 3; }
  log "new boot $CB (was $OLD)"
  CRIT=; HANDOFF=
  stop_if_asked
  jstate
fi
stop_if_asked
CRIT="the restore"
rtj_restore rah "$CB"; rc=$?
CRIT=
if [ "$rc" = 0 ]; then
  if [ "$RTJ_WHY" = "RECOVERY is the normal image" ]; then log "RECOVERY already the normal image ($RTJ_HASH)"; else log "RECOVERY restored ($RTJ_HASH)"; fi
  # cleanup before the final verdict (R18 A)
  ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'" > /dev/null 2>&1
  OK=1; exit 0	# the final verdict (fenced) follows
fi
case "$RTJ_WHY" in
*"$BRIGHT is missing"*) log "RECOVERY STILL ARMED: $RTJ_WHY" ;;
*) log "RECOVERY STILL ARMED: $RTJ_WHY$([ "${RTJ_UNCERTAIN:-0}" = 1 ] && echo ' (a write may still land: check RECOVERY'"'"'s hash later, or Odin)')" ;;
esac
exit 3

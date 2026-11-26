#!/bin/bash
# One RECOVERY diagnostic trial, end to end.
# usage: run-trial.sh <trial-dir> [capture-seconds] [capture-script] [expected recovery.img sha256]
#   trial-dir: Windows-side dir holding recovery.img (+ manifest.json)
#   capture-script: defaults to <trial-dir>/ready-capture.ps1 (READY frame only)
#   RETURN_SECS (env): the base return wait (default 420 s). The deadline is the later of
#   RETURN_SECS after the capture ends and capture-seconds + CAP_MARGIN + RETURN_SECS
#   from the start of the host's reboot request attempt.
#   (R16, capture-loss S34 follow-up) the expected sha256 of <trial-dir>/recovery.img, as the 4th
#   argument or EXPECT_IMG_SHA256 (env; both: they must agree): refused before anything touches
#   the phone unless this script's own hash of the image is that digest. The image is hashed once;
#   the copy staged on the phone must have that digest, and (R17) rt-op.sh copies it into a
#   root-only directory, hashes THAT copy and writes from it.
#   EXPECT_CAP_SHA256 (env, optional): the capture script's expected sha256. (R17) The script is
#   copied into a private, read-only temp directory and that copy is hashed and executed.
#
# (R18) ONE OWNER, ONE VERDICT. Before anything touches the phone, this script takes the PC-side
# owner lock of the phone (rt-journal.sh rtj_own; inherited from modem-m1-run.sh when it runs us):
# any other tool refuses while we run. An owner acquisition refusal touches nothing on the phone
# and prints no slot verdict. An exit that holds the lock ends with ONE final verdict,
# printed last, after every cleanup: the fenced verification of RECOVERY on the current boot
# (rt-journal.sh rtj_verdict): "RECOVERY restored (verified <sha256>)", or "RECOVERY MAY BE ARMED:
# <why> ..." with the run sheet step. The trial's own failure is reported separately before it.
# (R18b P8) Exactly one verdict per invocation: run by its owner (modem-m1-run.sh) this script
# reports "check before handing back: RECOVERY verified|not verified" instead, and the owner's
# final verdict is the one; the EXIT trap is in place before the owner lock is taken.
# (R18c PB2) A signal while the owner lock is being taken is
# deferred (it takes at most 4 s) and handled right after it, so an exit that holds the lock always
# prints the verdict; and once the verdict is decided (rt-journal.sh rtj_verdict) no signal prints
# another or changes the exit status.
# (R18b P2) THE VERDICT IS "AS OF THE FENCE". It certifies RECOVERY at the moment of the final fenced
# verification, against every writer that goes through rt-op.sh (the only writer this harness has).
# A writer outside every lock is out of scope by design; the one such writer on this phone,
# Lineage's recovery updater (vendor_flash_recovery: install-recovery.sh on
# persist.vendor.recovery_update=true), is checked off in the preflight (read only), and the run
# refuses while it is enabled.
#
# PANIC MODE (design r8, panic-restart series): run-trial.sh --panic-step <S> <trial-dir> <secs>
# <capture> <expected recovery.img sha256>, S one of P0a P0x P0b P8 N1 N2 P1 P4 (panic-lib.sh holds
# the series' rules). Everything above still holds; in addition, before anything touches the phone:
# the expected digest is required and must be the manifest's recovery_sha256; the manifest must be
# step S's (shape, nonce) and carry daily_boot_sha256 (A6 S4); ODIN-ALLOWLIST.txt (pinned) and both
# tars must be present and match it, with the boot.img -> BOOT mapping established (A10
# preflight); PANIC_CONFIRM must name A0-accepted, owner-present and nothing-attached (the operator
# asked the owner: A0, A9.3); the ledger directory must exist; (fix1) the series gate: every step
# before S in the A10.2 order has RETURNED PASS as its latest verdict record in the ledger
# (panic-lib.sh pt_gate; no override). After the owner lock: check-panic-pack.sh runs on gekko on
# this very pack with --step S (pinned commit and digest) and must pass. (fix1) BOOT is pinned to
# daily_boot_sha256 by rt-op.sh bootsha (O_DIRECT, no lock), in a call of its own with its own
# time budget, apart from every RECOVERY verification (those are exactly 18f's): in the preflight
# (a refusal), after the flash (no trial boot: the normal restore runs, the series stops), after
# the return (A9.3) and after the final verdict (exit 7 when RECOVERY verified but BOOT did not).
# The nonce is reserved (panic-ledger.ps1, CreateNew) before the push; right before the reboot
# request the A9.3 checks run on 4.9 (partitions, usb-storage/uas, PARAM env[0,2,4,0x1c] from the
# live raw env block at PARAM 0x700000 (fix3; refused without its 0xcafe0003 magic), E7
# baseline C0 from /proc/last_kmsg); T_disp is taken; rt-op.sh exec reboot-recovery carries both
# digests (the slot check and the E7 boundary under its lock). The in-trial half (binding, arm,
# writes) is panic-trial.sh, started by the operator at "capture ... + reboot recovery". (fix1)
# During the capture and after it, the 4.9 return is polled (a new boot id, sys.boot_completed 1,
# kernel 4.9): its first sighting is T_back, the A10.3 deadlines apply to it, and a deadline that
# passes without it prints the A10.4 recovery step at once. The return wait covers the run's
# deadline (T_disp + 6 min, T_write + 3 min, T_press + 15 min) + 60 s. After the return: last_kmsg
# (E7) and the pmsg (E2) are saved and checked whole (sha256 on both sides), then the A9.3
# after-checks (battery, the RTC alarm state, RTC alarm lines in dmesg, PARAM env[0] = E6, BOOT);
# panic-e7.pl evaluates the window and panic-score.pl prints RETURNED and CAUSE before the final
# verdict (still last); (fix1) the verdict is recorded once in the ledger (<nonce>.verdict). A
# reboot request that stays on boot BOOT0 is followed until T_disp + 6 min (A10.3 row 1a) before
# the usual exit 3; the fenced closure is restore-after-hang.sh --status --panic <trial-dir>.
# (fix2) The deadline decision is made from the first-seen return time against the deadline, after a
# fresh poll, never from the order of the polls; 4.9 still on BOOT0 at the deadline is A10.3 row 1a
# (no force restart: the capture is stopped, the fenced handoff follows). (fix6) Row 1a is decided by
# one function only (pt_row1a): one fresh poll that starts at or after T_disp + 6 min, its outcome
# recorded once; an earlier BOOT0 sighting never decides it, and no answer at that poll (transport
# lost, or no boot id read) is not row 1a (the A10.4 force-restart step). T_back only from a poll
# that saw the new boot id, sys.boot_completed 1 and 4.9. The final RECOVERY verification and BOOT
# pin are one pair bound to one boot id (pt_final_pair), and the PASS needs the return evidence
# from that same boot. P1/P4 take the A9.3 baseline only from the verdict record of the P0a PASS
# that opened the gate (its dir and sha256; copied as panic/p0a-after-checks.txt; no override).
# Facts: <trial-dir>/panic/facts.txt. Without --panic-step a run is harness 18f's, unchanged.
#
# Exit status (the run sheets and modem-m1-run.sh rely on these):
#   0  the trial ran (a confirmed new 4.9 boot after the reboot, launch evidence in this attempt's
#      capture) AND the final verdict verified RECOVERY
#   1  refused or failed (arguments, digests, owner, preflight, push, flash; (R18b P9) also a run
#      that ended unverified after the reboot, e.g. a restore that failed once, when the final
#      verdict then verified RECOVERY), and the final verdict verified RECOVERY (argument, digest
#      and owner refusals: nothing was touched and no verdict is printed)
#   3  ONLY when the final verdict could not verify RECOVERY ("RECOVERY MAY BE ARMED"), whatever
#      happened before: (R18 S109) a phone that did not return by the deadline, an unreadable boot
#      id after the return (formerly rc 2 and 6), TRIAL INDETERMINATE (a reboot that may still
#      come), a journal that cannot be read, is damaged or uninitialized, and a second signal
#   4  the trial did not run: the reboot request was refused DEFINITELY before the reboot command
#      started (rt-op.sh refused it, or it was withdrawn under the phone's lock: (R18 S102) a reboot
#      op that merely did not start within the wait is withdrawn first, else it is INDETERMINATE);
#      the final verdict verified RECOVERY
#   5  the capture failed, timed out or shows no launch evidence; the final verdict verified
#      RECOVERY
#   7  (panic mode only, fix1) the final verdict verified RECOVERY, but BOOT is not verified as
#      daily_boot_sha256 (mismatch or unreadable): the series stops; Download Mode and Odin
#      daily-boot.tar (A10.4)
#   129/130/143  interrupted by HUP/INT/TERM, and the final verdict verified RECOVERY. A signal is
#      deferred while a write or the reboot request is in flight and consumed after the restore.
#      Once the reboot op was launched, a signal does not end the run: the capture is stopped,
#      the phone is followed through its reboot and return, and RECOVERY is restored and verified.
#      (R18 S103, R18b P4) A SECOND signal always stops at once: the capture is told to stop (not
#      waited for), the adb call in flight is ended, nothing more is restored or waited for, and
#      the exit status is 3 with a "RECOVERY MAY BE ARMED" line naming the next step (after the
#      reboot handoff: the run sheet step and the reboot's journal id)
#
# (R14-R18) The phone's rt-op.sh is the one authority over RECOVERY writes AND reboot requests
# (rt-journal.sh is its PC side): each op is dispatched with a fresh nonce, journaled before its
# launch, admitted on the phone under its kernel lock against the current boot, and its result
# comes only from the phone's journal and validator; a write counts only when this script's own
# RECOVERY read-back matches inside a fenced verification. Every adb call is bounded (timeout -k)
# and waited for interruptibly; every wait has an elapsed-time deadline. Steps are also appended
# to <trial-dir>/trial-progress.log on the PC.
# (R18, Sol R12-P B) THE CAPTURE runs inside a Windows job object: the pinned launcher
# capture-launcher.ps1 (its own digest, LAUNCHER_SHA; a private read-only copy is executed) puts
# itself into a kill-on-close job before it runs the pinned capture script in-process, so every
# process the capture starts dies with the launcher. A background supervisor owns it: a monotonic
# deadline (capture-seconds + 15 s from the launch, never waiting on a query); the capture has
# ended when the launcher has exited (with its job in place, as it reported); to stop it, the
# supervisor creates the launcher's stop file (it kills itself), and only while the launcher is
# provably alive, taskkill /F on the Windows pid the launcher reported about itself. (R18c PS3) The
# supervisor reads the launcher's Windows pid as Cygwin shows it for the process it spawned (once
# it has run a second, after its exec): a launcher that never reported is stopped through that
# pid; a reported pid that differs from it, or a Windows pid that is no longer readable, gets no
# taskkill (the launcher is left alone and reported). (R18c PS2) Helpers that must not own the
# phone (the launcher, attrib, the adb client) run without the owner's keeper pipe (fd 7). A capture
# still running at its deadline, one that exited after it, or one whose launcher reported no job
# is a capture failure (rc 5); a launcher that survives its stop leaves its output judged from the
# snapshot taken at the stop (*.at-stop.*).
# RUN_TRIAL_ADB, RUN_TRIAL_PS, RUN_TRIAL_CYGPATH, RUN_TRIAL_REBOOT_GRACE, RUN_TRIAL_TOOLS,
# RUN_TRIAL_TASKKILL, RTJ_OWNER_LOCK, RTJ_OPWAIT and RTJ_POLL exist for the host test
# (run-trial-test.sh); leave them unset.
set -u
export MSYS_NO_PATHCONV=1
A=${RUN_TRIAL_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
PSH=${RUN_TRIAL_PS:-powershell.exe}
CYG=${RUN_TRIAL_CYGPATH:-cygpath}
GRACE=${RUN_TRIAL_REBOOT_GRACE:-60}
TOOLS=${RUN_TRIAL_TOOLS:-$(cd "$(dirname "$0")" && pwd)}
TK=${RUN_TRIAL_TASKKILL:-taskkill.exe}
CAP_MARGIN=15	# the capture deadline: capture-seconds + this, from the capture's start
CAP_GRACE=5	# after the stop request, wait at most this long for the launcher to exit
LAUNCHER_SHA=5b9b0ca8ce499e08f2493125bb3b43b46d5f03d581f742919b26071468d2d638	# capture-launcher.ps1, pinned
# The phone by its USB serial: another adb device (an emulator, the NCM link of a trial) must never
# receive these commands or make them fail with "more than one device".
export ANDROID_SERIAL=${ANDROID_SERIAL:-PHONE_SERIAL}
# (panic r8) --panic-step <S>: one run of the panic-restart series (A10.2 step S); see PANIC MODE
PSTEP=
if [ "${1:-}" = --panic-step ]; then
  [ "$#" -ge 3 ] || { echo "refused: --panic-step <step> <trial-dir> ..."; exit 1; }
  PSTEP=$2; shift 2
fi
D=$1; SECS=${2:-180}; CAP=${3:-$D/ready-capture.ps1}
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
# (R18) log() writes to fd 5, this script's own stdout saved at its start: a message from a signal
# handler that runs while a function's output is redirected (an adb answer into a temp file) still
# reaches the terminal, and never lands in the answer being parsed
exec 5>&1
log() { if [ -n "${LOGF:-}" ]; then echo "[$(date +%H:%M:%S)] $*" >> "$LOGF"; else echo "[$(date +%H:%M:%S)] $*" >&5; fi; }	# LOGF: the verdict, printed last
[ -f "$TOOLS/rt-journal.sh" ] && [ -f "$TOOLS/rt-op.sh" ] && [ -f "$TOOLS/capture-launcher.ps1" ] || { log "refused: rt-journal.sh / rt-op.sh / capture-launcher.ps1 missing in $TOOLS"; exit 1; }
. "$TOOLS/rt-journal.sh"
ab() { rtj_adb "$@"; }	# one bounded adb call
# (R18 S104) every adb call whose answer is read goes through a temp file (rtj_q): no $(...) or
# pipeline around an adb call, so a signal is handled at once
online() { rtj_q "${1:-20}" get-state && [ "$RTJ_Q" = device ]; }
kernel() { rtj_q 20 shell uname -r; KERNEL=$RTJ_Q; }
BOOTID_RE=$RTJ_BOOTID_RE
WD=$($CYG -w "$D")
# (R17 S76) a decimal number of seconds (10#: "09" is nine, not an octal error)
[[ $SECS =~ ^[0-9]{1,5}$ ]] && SECS=$((10#$SECS)) && [ "$SECS" -ge 1 ] && [ "$SECS" -le 86400 ] ||
  { log "refused: capture-seconds '$SECS' is not a number of seconds (1-86400)"; exit 1; }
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
# (panic r8) PANIC MODE preflight on the PC, before anything touches the phone
PT_RESERVED=0; PF=; T_DISP=; PT_REQ=
if [ -n "$PSTEP" ]; then
  [ -f "$TOOLS/panic-lib.sh" ] && [ -f "$TOOLS/panic-e7.pl" ] && [ -f "$TOOLS/panic-score.pl" ] && [ -f "$TOOLS/panic-ledger.ps1" ] ||
    { log "refused: panic-lib.sh / panic-e7.pl / panic-score.pl / panic-ledger.ps1 missing in $TOOLS"; exit 1; }
  PT_PSH=$PSH; PT_CYG=$CYG; PT_TOOLS=$TOOLS
  . "$TOOLS/panic-lib.sh"
  [ -n "$EXPH" ] || { log "refused: panic mode needs the expected recovery.img sha256 (4th argument or EXPECT_IMG_SHA256): the manifest's recovery_sha256 (A6 S4)"; exit 1; }
  pt_check_manifest "$D/manifest.json" "$PSTEP" "$EXPH" || { log "refused: $PT_WHY"; exit 1; }
  # (fix2, finding 4) the trial dir goes into the verdict record (P0a's is P1/P4's A9.3 baseline)
  PT_DIRABS=$(cd "$D" 2>/dev/null && pwd -P) && [[ $PT_DIRABS =~ ^/[A-Za-z0-9._/+@-]+$ ]] ||
    { log "refused: the trial dir '$D' has no absolute path of letters, digits and ._/+@- (it is recorded in the ledger)"; exit 1; }
  log "panic step $PSTEP: pack nonce $PT_NONCE, $PT_VARIANT, panic_reset $PT_RESET, daily BOOT $PT_DAILY"
  for c in A0-accepted owner-present nothing-attached; do
    [[ ",${PANIC_CONFIRM:-}," == *",$c,"* ]] || { log "refused: PANIC_CONFIRM does not name $c (ask the owner: A0 statement accepted, present, no USB stick or card attached)"; exit 1; }
  done
  pt_check_artifacts "$PT_DAILY" || { log "refused: $PT_WHY"; exit 1; }
  log "panic preflight: ODIN-ALLOWLIST.txt pinned, bright-recovery.tar and daily-boot.tar match it, boot.img -> BOOT mapping established"
  [ -d "$PT_LEDGER" ] || { log "refused: the ledger directory $PT_LEDGER does not exist (created once by hand: INSTALL.md)"; exit 1; }
  [ -e "$PT_LEDGER/$PT_NONCE" ] && { log "refused: nonce $PT_NONCE is already reserved: a new attempt needs a new pack"; exit 1; }
  # (fix1, finding 1) the series gate, from the ledger's verdict records (no override)
  pt_gate "$PSTEP" || { log "refused (series gate): $PT_WHY"; exit 1; }
  log "panic preflight: series gate open for $PSTEP (latest results PASS:${PT_GATE:- none needed})"
fi
EXPC=${EXPECT_CAP_SHA256:-}; EXPC=${EXPC,,}
[ -z "$EXPC" ] || [[ $EXPC =~ ^[0-9a-f]{64}$ ]] || { log "refused: EXPECT_CAP_SHA256 '$EXPC' is not 64 hex digits"; exit 1; }
# (R17 S79, R18) the capture script and its launcher: private, read-only copies, hashed and executed
CAPDIR=$(mktemp -d "${TMPDIR:-/tmp}/rt-cap.XXXXXXXX") || { log "refused: no private temp directory"; exit 1; }
CTLDIR=$(mktemp -d "${TMPDIR:-/tmp}/rt-ctl.XXXXXXXX") || { rmdir "$CAPDIR"; log "refused: no private temp directory"; exit 1; }
CAPX=$CAPDIR/capture-script.ps1; LAUNCHX=$CAPDIR/capture-launcher.ps1
CAPPIDF=$CTLDIR/launcher.pid; CAPSTOPF=$CTLDIR/launcher.stop
rm_capdirs() {
  [ -n "$CAPDIR" ] && [ -d "$CAPDIR" ] && { attrib -R "$($CYG -w "$CAPX")" >/dev/null 2>&1 7>&-; attrib -R "$($CYG -w "$LAUNCHX")" >/dev/null 2>&1 7>&-; chmod -R u+w "$CAPDIR" 2>/dev/null; rm -rf "$CAPDIR"; }
  [ -n "$CTLDIR" ] && [ -d "$CTLDIR" ] && rm -rf "$CTLDIR"
  return 0
}
cleanup_cap() { rm_capdirs; rtj_cleanup; return 0; }
cp "$CAP" "$CAPX" 2>/dev/null && cp "$TOOLS/capture-launcher.ps1" "$LAUNCHX" 2>/dev/null && chmod a-w "$CAPX" "$LAUNCHX" && chmod 500 "$CAPDIR" ||
  { log "refused: the capture script $CAP or its launcher could not be copied"; cleanup_cap; exit 1; }
attrib +R "$($CYG -w "$CAPX")" >/dev/null 2>&1 7>&-; attrib +R "$($CYG -w "$LAUNCHX")" >/dev/null 2>&1 7>&-	# (R18c PS2) not owners
CAPH=$(sha256sum < "$CAPX" | cut -c1-64)
if [ -n "$EXPC" ]; then
  [ "$CAPH" = "$EXPC" ] || { log "refused: the capture script $CAP is not the expected one ($EXPC)"; cleanup_cap; exit 1; }
  log "capture script is the expected one ($EXPC)"
fi
[ "$(sha256sum < "$LAUNCHX" | cut -c1-64)" = "$LAUNCHER_SHA" ] || { log "refused: $TOOLS/capture-launcher.ps1 is not the pinned launcher ($LAUNCHER_SHA)"; cleanup_cap; exit 1; }
log "capture script $CAP: private copy $CAPX (sha256 $CAPH); launcher pinned (${LAUNCHER_SHA:0:8})"
RID=rt$(date +%Y%m%d%H%M%S)p$$
P=$D/trial-progress.log
progress() { echo "$(date +%H:%M:%S) $*" >> "$P"; }

# ---- HUP/INT/TERM -------------------------------------------------------------------------
# Deferred while a write or the reboot request is in flight (CRIT), and through the return once
# the reboot op was launched. (R18 S103) From the reboot handoff (REQ=1) through the restore and
# the exit's own work, a SECOND signal escalates: the capture is told to stop (not waited for),
# the handoff is printed and the exit status is 3; nothing is restored or waited for.
CRIT=; STOPSIG=; SUP=; REQ=0; NR=; ESC=0; ONEXIT=0; VERDICT=0; BOOT0=; PUSHED=0
sigrc() { case $STOPSIG in HUP) echo 129 ;; INT) echo 130 ;; *) echo 143 ;; esac; }
handoff() { echo "the trial reboot $NR was launched on boot $BOOT0: run sheet, 'Interrupted after the reboot request': after this tool has exited, restore-after-hang.sh once the phone is back on 4.9 with a NEW boot id; while boot $BOOT0 is still up with the request pending, restore-after-hang.sh --reboot-first $NR"; }
escalate() {
  local LOGF=	# to the terminal, also during the verdict
  local why
  ESC=1; STOPSIG=$1
  rtj_kill_adb	# (R18b P5) no adb client acts after this exit
  if [ "$REQ" = 1 ]; then log "interrupted again ($1) during the reboot step or its restore: stopping now (nothing more is restored or waited for)"
  else log "interrupted again ($1): stopping now (nothing more is restored or waited for)"; fi
  # the capture is told to stop, not waited for; its supervisor removes the private copies when it
  # ends (no supervisor running: removed now)
  : > "$CTLDIR/orphan" 2>/dev/null
  if [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null; then : > "$CAPSTOPF" 2>/dev/null; kill -TERM "$SUP" 2>/dev/null
  else rm_capdirs; fi
  rtj_cleanup
  if [ "$REQ" = 1 ]; then why=$(handoff)
  elif [ "${ARMED:-0}" = 1 ]; then why="RECOVERY may hold the trial image (a write may still land): after this tool has exited, restore-after-hang.sh (run sheet)"
  else why="nothing was written by this run: check with restore-after-hang.sh --status after this tool has exited"; fi
  # (R18b P8) one verdict per invocation: under its owner (the wrapper) this is a handoff, not one
  if [ "${RTJ_INHERITED:-0}" = 1 ]; then log "handoff (stopped by a second signal): $why"
  else log "RECOVERY MAY BE ARMED: stopped by a second signal (not verified); $why"; fi
  exit 3
}
on_sig() {
  local LOGF=	# to the terminal, also during the verdict
  # (R18 S103, R18b P4) a second signal always stops at once (the first one was deferred, or the
  # exit's own work is running): sticky from the first signal to the exit
  [ -n "$STOPSIG" ] && escalate "$1"
  if [ -n "$CRIT" ] || [ "$ONEXIT" = 1 ]; then
    if [ -z "$STOPSIG" ]; then
      case $CRIT in
      return) log "interrupted ($1) after the reboot request: following the phone through its reboot and return to restore RECOVERY first (the capture is stopped; a second signal stops at once, RECOVERY MAY BE ARMED)" ;;
      '') log "interrupted ($1) while finishing: finishing first" ;;
      *) log "interrupted ($1) during $CRIT: finishing it first" ;;
      esac
    fi
    STOPSIG=$1; return
  fi
  STOPSIG=$1
  log "interrupted ($1)"
  exit "$(sigrc)"
}
trap 'on_sig HUP' HUP
trap 'on_sig INT' INT
trap 'on_sig TERM' TERM
stop_if_asked() { [ -n "$STOPSIG" ] || return 0; exit "$(sigrc)"; }

BRIGHT=/data/local/tmp/bright-recovery.img
bright_ok() { rtj_hashv "$BRIGHT" && [ "$RTJ_HV" = "$RESTORE" ]; }
ARMED=0; UNCERTAIN=0
# Restore the normal RECOVERY (8763860c) through the journal. Used on the normal path and, through
# the EXIT trap, on every exit after the trial image was dispatched. It only acts on the normal 4.9
# Lineage, never over a write in flight or an unfinished one, and never under a reboot that may
# still happen (a requested reboot of this boot). It reports why it could not; the final verdict
# (on_exit) alone says whether RECOVERY is verified.
restore_recovery() {
  [ "$UNCERTAIN" = 1 ] && { log "RECOVERY STILL ARMED: a write or a reboot may still act; not writing (verify once the phone is back: run sheet)"; return 3; }
  online || { log "RECOVERY STILL ARMED: phone not reachable over adb; restore it by hand (see run sheet)"; return 3; }
  kernel
  case "$KERNEL" in
    4.9.*) ;;
    *) log "RECOVERY STILL ARMED: phone not on the 4.9 kernel; not restoring from here"; return 3 ;;
  esac
  local cb rc
  rtj_bootv; cb=$RTJ_BOOT
  [[ $cb =~ $BOOTID_RE ]] || { log "RECOVERY STILL ARMED: the boot id is unreadable; not restoring (a pending reboot cannot be ruled out)"; return 3; }
  CRIT=restore; progress "restore-start"
  rtj_restore "${RID}r" "$cb"; rc=$?
  [ "$RTJ_UNCERTAIN" = 1 ] && UNCERTAIN=1
  if [ "$rc" = 0 ]; then progress "restore-done rc=0"; else progress "restore-$([ "$UNCERTAIN" = 1 ] && echo uncertain || echo done) rc=$rc"; fi
  CRIT=
  [ "$rc" = 0 ] && { ARMED=0; return 0; }
  log "RECOVERY STILL ARMED: $RTJ_WHY"; return 3
}
keep_journal() { rtj_q 60 shell "su -c 'cat /data/local/tmp/rt-journal2'" && printf '%s\n' "$RTJ_Q" > "$D/journal-tail.txt"; }

# ---- (R18) the capture supervisor --------------------------------------------------------------
SUPF=$D/supervisor.log
# The supervisor (a background subshell) launches the capture through its launcher, owns it, and
# writes to SUPF:
#   launch <pid>                       the launcher started (this shell's pid of it)
#   launcher <windows pid> <job|->     the launcher's own report: its Windows pid, its job in place
#   exit <rc> <seconds>                it exited by itself
#   tree job-closed | tree unknown     after an exit: its job closed with it (every child killed),
#                                      or no job was reported
#   timeout <seconds> | stop           the deadline passed with it running | the runner asked
#   taskkill <windows pid>             the stop file did not end it within the grace: taskkill /F
#   stopped | survivor <windows pid|unknown>   after the stop
cap_start() {
  (
    # after an escalation (CTLDIR/orphan) the supervisor removes the private copies itself at its end
    trap '[ -e "$CTLDIR/orphan" ] && rm_capdirs' EXIT; trap '' HUP INT; stop=0; trap 'stop=1' TERM
    exec 7>&- 8>&- 2>/dev/null	# not an owner of the phone (no keeper pipe): a capture being torn down never blocks the next tool
    rm -f "$CAPPIDF" "$CAPSTOPF"
    "$PSH" -NoProfile -ExecutionPolicy Bypass -File "$($CYG -w "$LAUNCHX")" -Script "$($CYG -w "$CAPX")" -Seconds "$SECS" \
      -Out "$WD\\serial-ready.bin" -PidFile "$($CYG -w "$CAPPIDF")" -StopFile "$($CYG -w "$CAPSTOPF")" > "$D/capture.log" 2>&1 &
    cp=$!; t0=$SECONDS; dl=$((t0 + SECS + CAP_MARGIN)); lp=; job=; swp=; n=0
    echo "launch $cp" >> "$SUPF"
    # readpid: the launcher's latest report ("<windows pid> nojob", then "<windows pid> job")
    readpid() { local a b; [ -s "$CAPPIDF" ] || return 0; read -r a b < "$CAPPIDF"; [ -n "$a" ] || return 0; if [ "$a $b" != "$lp $job" ]; then lp=$a; job=$b; echo "launcher $lp ${job:--}" >> "$SUPF"; fi; }
    # (R18c PS3) the launcher's Windows pid as Cygwin shows it for this shell's process of it (PR:
    # /proc, or the test's stand-in on a host without Windows pids), read once it has run about a
    # second (after its exec), and again at the stop
    PR=${RUN_TRIAL_PROCROOT:-/proc}; onwin=0; { [ -n "${RUN_TRIAL_PROCROOT:-}" ] || [ -r "/proc/$BASHPID/winpid" ]; } && onwin=1
    spawnwin() { n=$((n + 1)); [ "$onwin" = 1 ] && [ -z "$swp" ] && [ "$n" -ge 5 ] || return 0; swp=$(cat "$PR/$cp/winpid" 2>/dev/null); [ -n "$swp" ] && echo "winpid $swp" >> "$SUPF"; return 0; }
    # a monotonic deadline: nothing in this loop waits on anything but a 0.2 s sleep
    while kill -0 "$cp" 2>/dev/null && [ "$SECONDS" -lt "$dl" ] && [ "$stop" = 0 ]; do readpid; spawnwin; sleep 0.2; done
    readpid
    if ! kill -0 "$cp" 2>/dev/null; then
      wait "$cp"; rc=$?
      echo "exit $rc $((SECONDS - t0))" >> "$SUPF"
      if [ "$job" = job ]; then echo "tree job-closed" >> "$SUPF"; else echo "tree unknown" >> "$SUPF"; fi
      exit 0
    fi
    if [ "$stop" = 1 ]; then echo "stop" >> "$SUPF"; else echo "timeout $((SECONDS - t0))" >> "$SUPF"; fi
    # the stop: the launcher's stop file (it kills itself; its job kills every child)
    : > "$CAPSTOPF"
    # (R18b P7) a pid report that arrives during the grace is still taken
    g=$((SECONDS + CAP_GRACE)); while kill -0 "$cp" 2>/dev/null && [ "$SECONDS" -lt "$g" ]; do readpid; sleep 0.2; done
    readpid
    # still running: taskkill /F, only while this shell's process of it is alive and not yet reaped
    # (this shell holds a handle to it until it waits for it, and Windows never reuses the pid of a
    # process somebody holds a handle to). (R18c PS3) Where Cygwin shows Windows pids, the target is
    # that process's Windows pid: readable now, the one read before stopping, and the reported one if
    # it reported. Without the start-time sample, the stop file and launcher job handle the stop.
    tgt=
    if [ "$onwin" = 1 ]; then
      cur=$(cat "$PR/$cp/winpid" 2>/dev/null)
      [ -n "$cur" ] && [ "$cur" = "$swp" ] && { [ -z "$lp" ] || [ "$lp" = "$cur" ]; } && tgt=$cur
    fi
    if kill -0 "$cp" 2>/dev/null && [ -n "$tgt" ]; then
      echo "taskkill $tgt" >> "$SUPF"
      timeout -k 1 3 "$TK" /PID "$tgt" /F > /dev/null 2>&1
      g=$((SECONDS + CAP_GRACE)); while kill -0 "$cp" 2>/dev/null && [ "$SECONDS" -lt "$g" ]; do sleep 0.2; done
    fi
    if kill -0 "$cp" 2>/dev/null; then echo "survivor ${lp:-${swp:-unknown}}" >> "$SUPF"
    else wait "$cp" 2>/dev/null; if [ "$job" = job ]; then echo "stopped" >> "$SUPF"; else echo "stopped tree unknown" >> "$SUPF"; fi; fi
    exit 0
  ) &
  SUP=$!; CAPT0=$SECONDS
}
# sup_result <deadline>: wait for the supervisor (bounded, interruptibly) and read its record:
# CAPEXIT/CAPEXT (rc and seconds, or empty), CAPTO, CAPSTOP, CAPTREE (job-closed), CAPEND, CAPSURV
sup_result() {
  local dl=$1 l
  while [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null && [ "$SECONDS" -lt "$dl" ]; do sleep 0.2 & wait $!; done
  if [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null; then log "capture supervisor did not finish in time (left alone)"; else [ -n "$SUP" ] && wait "$SUP" 2>/dev/null; fi
  SUP=
  CAPEXIT=; CAPEXT=; CAPTO=; CAPEND=; CAPSURV=; CAPWIN=; CAPSTOP=; CAPTREE=; CAPJOB=
  while IFS= read -r l; do
    case "$l" in
    "launcher "*) l=${l#launcher }; CAPWIN=${l%% *}; CAPJOB=${l#* } ;;
    "exit "*) l=${l#exit }; CAPEXIT=${l%% *}; CAPEXT=${l##* } ;;
    "timeout "*) CAPTO=${l#timeout } ;;
    stop) CAPSTOP=1 ;;
    "tree job-closed") CAPTREE=job-closed ;;
    stopped) CAPEND="exited after the termination request (its job closed with it)" ;;
    "stopped tree unknown") CAPEND="exited after the termination request, but its launcher reported no job: its children are not known to have ended" ;;
    "survivor "*) CAPSURV=${l#survivor }; CAPEND="still running ${CAP_GRACE}s after the termination request (Windows pid ${CAPWIN:-unknown}; survivors: the launcher ${CAPSURV}): left alone" ;;
    esac
  done < "$SUPF" 2>/dev/null
}
# cap_stop: ask the supervisor to stop the capture now (bounded), then read its record
cap_stop() {
  [ -n "$SUP" ] || return 0
  kill -TERM "$SUP" 2>/dev/null
  sup_result $((SECONDS + 2 * CAP_GRACE + 8))
  [ -n "$CAPEND" ] && log "capture $CAPEND"
  isolate
}
# a capture left running keeps writing to serial-ready.bin and capture.log: judge a snapshot
isolate() {
  [ -n "$CAPSURV" ] || return 0
  cp "$D/serial-ready.bin" "$D/serial-ready.at-stop.bin" 2>/dev/null
  cp "$D/capture.log" "$D/capture.at-stop.log" 2>/dev/null
  log "the capture's live serial-ready.bin and capture.log are not judged: the snapshot at the stop is serial-ready.at-stop.bin / capture.at-stop.log"
  CAPLOG=$D/capture.at-stop.log; CAPBIN=$D/serial-ready.at-stop.bin
}
CAPLOG=$D/capture.log; CAPBIN=$D/serial-ready.bin

# ---- the exit: cleanup first, then the ONE final verdict, printed last ---------------------------
on_exit() {
  rc=$?
  [ "$ESC" = 1 ] && exit 3	# escalated: the handoff is printed, nothing more is done
  ONEXIT=1
  rtj_kill_adb
  [ -n "$SUP" ] && cap_stop
  if [ "$ARMED" = 1 ]; then
    log "exit with the trial RECOVERY possibly flashed: trying to restore"
    restore_recovery
  fi
  if [ "$VERDICT" = 1 ] && online; then
    keep_journal
    [ "$PUSHED" = 1 ] && [ "$ARMED" = 0 ] && ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'" > /dev/null 2>&1
  fi
  cleanup_cap
  if [ "$VERDICT" = 1 ]; then
    # the verdict is taken now and printed LAST, after the notes on the exit status
    _rtj_tmp; vf=$RTJ_TMPD/verdict; : > "$vf"
    if [ "$REQ" = 1 ]; then LOGF=$vf rtj_verdict "$(handoff)"; else LOGF=$vf rtj_verdict; fi
    vr=$?
    pbad=0
    if [ -n "$PSTEP" ] && [ "$PT_RESERVED" = 1 ]; then
      # (panic r8 A10.2, A10.3) RETURNED and CAUSE, before the final verdict (which stays last)
      # (fix2, finding 5) the scorer's final RECOVERY verification and BOOT pin: one fenced pair bound
      # to one boot id (read before and after both; a change or an unreadable id: read once more,
      # then unbound = not verified); the 18f verdict above stays the exit's verdict on RECOVERY.
      # (fix1) BOOT in its own call and time budget (rt-op.sh bootsha)
      pt_final_pair; pv=$PT_PAIR_BOOTV
      pt_fact "$PF" final_pair "$PT_PAIR"; pt_fact "$PF" final_boot "${PT_PAIR_BOOT:--}"
      pt_fact "$PF" recovery_verified "$PT_PAIR_REC"; pt_fact "$PF" boot_final "$pv"
      if [ "$pv" = ok ]; then log "panic: BOOT is the daily image $PT_DAILY (final, rt-op.sh bootsha)"
      else pbad=1; log "BOOT IS NOT VERIFIED AS THE DAILY IMAGE ($pv: $PT_WHY): SERIES STOP; Download Mode and Odin daily-boot.tar (A10.4), after RECOVERY by the verdict below"; fi
      perl "$TOOLS/panic-score.pl" "$D" > "$RTJ_TMPD/score" 2>&1
      while IFS= read -r l; do log "$l"; done < "$RTJ_TMPD/score"
      # (fix1, finding 1) the scored verdict, recorded once beside the reservation (the series gate)
      prt=$(sed -n 's/^RETURNED \(PASS\|FAIL\|INCONCLUSIVE\) .*/\1/p' "$RTJ_TMPD/score" | head -1); prc=$(sed -n 's/^CAUSE \(FAIL\|INCONCLUSIVE\):.*/\1/p' "$RTJ_TMPD/score" | head -1)
      [ -n "$prt" ] && [ -n "$prc" ] || { prt=INCONCLUSIVE; prc=INCONCLUSIVE; log "the scorer gave no verdict: recorded as INCONCLUSIVE"; }
      # (fix2, finding 4) with the trial dir and the sha256 of its A9.3 after-checks (P0a's: the baseline)
      pah=-; [ -f "$D/panic/after-checks.txt" ] && pah=$(sha256sum < "$D/panic/after-checks.txt" | cut -c1-64)
      if pt_record "$PT_NONCE" "$PSTEP" "$EXPH" "$prt" "$prc" "$pah" "$PT_DIRABS"; then log "panic: verdict recorded in $PT_LEDGER/$PT_NONCE.verdict (RETURNED $prt)"
      else log "panic: the verdict could not be recorded ($PT_WHY): the series gate counts this run as INCONCLUSIVE"; fi
    fi
    if [ "$vr" != 0 ]; then
      [ "$rc" = 3 ] || log "exit status 3: RECOVERY is not verified (the run itself would have ended with $rc)"
      rc=3
    elif [ -n "$STOPSIG" ]; then
      [ "$rc" = "$(sigrc)" ] || log "interrupted ($STOPSIG) earlier: exit $(sigrc) (the run itself would have ended with $rc)"
      rc=$(sigrc)
    elif [ "$rc" = 3 ]; then
      # (R18b P9) 3 means "not verified" only: a run that ended unverified but whose final verdict
      # verified RECOVERY failed (1)
      log "exit status 1: the run ended unverified, but the final verdict verified RECOVERY"
      rc=1
    fi
    [ "$vr" = 0 ] && [ "$pbad" = 1 ] && { log "exit status 7: RECOVERY is verified, BOOT is not the verified daily image (the run itself would have ended with $rc)"; rc=7; }
    cat "$vf" >&5
    rtj_cleanup
  fi
  exit $rc
}
trap on_exit EXIT
# (R18 A, R18b P8) the owner of the phone on this PC, before anything touches it; the EXIT trap is
# already in place, so from the owner lock on every exit ends with the final verdict. (R18c PB2) A
# signal during the owner step is deferred and handled right after it (VERDICT is set by then)
CRIT="the owner step"
rtj_own run-trial || { CRIT=; log "refused: another tool owns the phone on this PC (owner lock $RTJ_OWNER_LOCK): nothing touched; RECOVERY is that tool's to report"; exit 1; }
VERDICT=1	# from here on, every exit ends with the final verdict
CRIT=
stop_if_asked

# Each attempt is judged only on its own artifacts: the capture appends to serial-ready.bin, a
# stale done.flag would end a new capture early, and a return timeout leaves the old pmsg and
# reset-reason in place. Move any earlier attempt's files into attempt-<time>/ (never deleted).
OLD=""
for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log journal-tail.txt serial-ready.at-stop.bin capture.at-stop.log supervisor.log ${PSTEP:+panic press.flag}; do
  [ -e "$D/$f" ] && OLD="$OLD $f"
done
if [ -n "$OLD" ]; then
  ARCH="$D/attempt-$(date +%Y%m%d-%H%M%S)"
  mkdir "$ARCH" || { log "cannot create $ARCH"; exit 1; }
  for f in $OLD; do mv "$D/$f" "$ARCH/" || { log "cannot move $f to $ARCH (a capture still running holds it?)"; exit 1; }; done
  log "earlier attempt's files moved to $ARCH:$OLD"
fi
if [ -n "$PSTEP" ]; then
  # (panic r8) the run's own record, and the pack check on gekko with --step (A6)
  mkdir "$D/panic" || { log "refused: cannot create $D/panic"; exit 1; }
  PF=$D/panic/facts.txt
  { echo "step=$PSTEP"; echo "nonce=$PT_NONCE"; echo "reset=$PT_RESET"; echo "recovery=$EXPH"; echo "daily=$PT_DAILY"
    echo "banner=$PT_BANNER"; echo "release=$PT_RELEASE"; echo "ledger=$PT_LEDGER"; } > "$D/panic/run.txt"
  pt_fact "$PF" step "$PSTEP"; pt_fact "$PF" nonce "$PT_NONCE"; pt_fact "$PF" reset "$PT_RESET"
  # (fix2, finding 4) P1/P4: the A9.3 baseline of the P0a PASS that opened the gate (pt_gate), kept
  # with this run and pinned by its sha256; no other source
  case "$PSTEP" in P1|P4)
    cp "$PT_P0A_DIR/panic/after-checks.txt" "$D/panic/p0a-after-checks.txt" 2>/dev/null && pt_baseline_ok "$D/panic/p0a-after-checks.txt" "$PT_P0A_AFTER" ||
      { log "refused: the A9.3 baseline of the P0a PASS $PT_P0A_NONCE could not be kept with this run (${PT_WHY:-copy failed})"; exit 1; }
    P0A_KEPT=$PT_P0A_AFTER; pt_fact "$PF" p0a_after "$PT_P0A_AFTER"; pt_fact "$PF" p0a_nonce "$PT_P0A_NONCE"
    log "panic preflight: the A9.3 baseline of the P0a PASS $PT_P0A_NONCE (sha256 ${PT_P0A_AFTER:0:8}) kept as panic/p0a-after-checks.txt" ;;
  esac
  log "panic preflight: check-panic-pack.sh --step $PSTEP on gekko (pinned ${PT_CHECKER_COMMIT:0:9}, this pack's bytes)"
  pt_check_pack "$D" "$PSTEP" "$EXPH" "$D/panic/check-pack.log"; ckrc=$?
  [ "$ckrc" = 0 ] || { log "refused: $PT_WHY"; exit 1; }
  log "panic preflight: check-panic-pack.sh PASS"
  stop_if_asked
fi
log "preflight: 4.9 phone, normal RECOVERY, verified restore source"
kernel
case "$KERNEL" in
  4.9.*) ;;
  *) log "refused: the phone is not on its normal 4.9 system (or not reachable)"; exit 1 ;;
esac
# Boot id of the 4.9 boot: after the return a valid one that differs is required (Sol modem R7
# S49, R8 S55). Read before arming: an unreadable one refuses here.
rtj_bootv; BOOT0=$RTJ_BOOT
[[ $BOOT0 =~ $BOOTID_RE ]] || { log "refused: the 4.9 boot id is unreadable ('$BOOT0')"; exit 1; }
# (R18b P2) nothing else on the phone rewrites RECOVERY: Lineage's recovery updater is off
rtj_no_updater || { log "refused: $RTJ_WHY"; exit 1; }
# the op script on the phone, by hash: the journal's validator is in it
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "refused: rt-op.sh could not be placed on the phone"; exit 1; }
# the journal: valid, initialized, and nothing open (checked before RECOVERY is read)
rtj_ready "$BOOT0" || { log "refused: $RTJ_WHY (resolve it first: run sheet, restore-after-hang.sh)"; exit 1; }
# (R17b) fenced: under the phone's lock, nothing dispatched or open, own read-back in between
rtj_verify "$BOOT0" "$RESTORE" "${RID}v" || { log "refused: RECOVERY is not the normal image before the trial (not verified: $RTJ_WHY); restore it first"; exit 1; }
bright_ok || { log "refused: $BRIGHT on the phone is missing or not the normal image; re-stage it first"; exit 1; }
stop_if_asked
if [ -n "$PSTEP" ]; then
  # (panic r8 A6 S4, fix1 finding 5) BOOT pinned in its own call under the phone's lock; (A8.4) the
  # reservation, before any write for the pack, after the gate once more
  pt_bootpin "$BOOT0" || { log "refused: BOOT is not verified as the daily image before the trial ($PT_WHY): no write; if BOOT is wrong, Download Mode and Odin daily-boot.tar (A10.4)"; exit 1; }
  log "panic preflight: BOOT is the daily image $PT_DAILY (rt-op.sh bootsha)"
  pt_gate "$PSTEP" || { log "refused (series gate): $PT_WHY"; exit 1; }
  case "$PSTEP" in P1|P4) [ "$PT_P0A_AFTER" = "$P0A_KEPT" ] || { log "refused (series gate): the P0a PASS that opens the gate changed since the preflight"; exit 1; } ;; esac
  pt_reserve "$PT_NONCE" "$EXPH" "$PSTEP" || { log "refused: the reservation failed: $PT_WHY"; exit 1; }
  PT_RESERVED=1
  log "panic: nonce $PT_NONCE reserved in $PT_LEDGER ($(pt_planned "$PSTEP"))"
fi

log "push"
PUSHED=1
ab 300 push "$WD\\recovery.img" /data/local/tmp/trial-recovery.img >/dev/null || { log "push failed"; exit 1; }
rtj_hashv /data/local/tmp/trial-recovery.img; PH=$RTJ_HV
[ "$PH" = "$H" ] || { log "staged hash mismatch ${PH:-unreadable}"; exit 1; }

log "wait AshLooper boot=booted"
s=
DL=$((SECONDS + 600))
while [ "$SECONDS" -lt "$DL" ]; do
  rtj_q 20 shell "su -c 'grep ^boot= /data/adb/modules/AshLooper/settings.prop'"; s=$RTJ_Q
  [ "$s" = boot=booted ] && break; sleep 10 & wait $!
done
[ "$s" = boot=booted ] || { log "not booted ($s)"; exit 1; }
stop_if_asked

log "flash RECOVERY"
ARMED=1
CRIT=flash; progress "flash-start"
NF=$(rtj_nonce "${RID}f")
rtj_dispatch flash "$NF" "$BOOT0" write /data/local/tmp/trial-recovery.img "$H"; FRC=$?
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
[ "$FRC" = 1 ] && { log "flash failed on the phone: $RTJ_FAIL${RTJ_WHY:+ ($RTJ_WHY)}"; exit 1; }
stop_if_asked
RH=$RTJ_SHA	# the journal's hash, verified fenced with this script's own read-back (rtj_dispatch)
rtj_hashv /dev/block/by-name/BOOT; BH=$RTJ_HV
[ "$RH" = "$H" ] || { log "RECOVERY readback mismatch $RH"; exit 1; }
log "RECOVERY=$RH BOOT=${BH:-unreadable}"
# (panic r8 A3.4 item 3, fix1 finding 5) BOOT pinned after the flash, in its own call and time
# budget: the flash above is verified and done whatever this read gives. A mismatch or an
# unreadable BOOT is its own outcome: no trial boot, the series stops, and the normal restore runs
# (the exit restores RECOVERY: ARMED); then Download Mode and Odin daily-boot.tar (A10.4)
if [ -n "$PSTEP" ] && ! pt_bootpin "$BOOT0"; then
  pt_fact "$PF" boot_flash "$([ "$PT_BOOTV" = unreadable ] && echo unreadable || echo bad)"
  log "SERIES STOP: BOOT is not verified as the daily image after the flash ($PT_WHY): no trial boot; RECOVERY is restored now; then Download Mode and Odin daily-boot.tar (A10.4)"
  exit 1
fi

# exact transport state of the pinned phone: device | offline | unauthorized | none | unknown
tstate() {
  local out
  rtj_q "$1" get-state; out="$RTJ_Q $RTJ_QE"
  case "${out% }" in
    device) echo device ;;
    *offline*) echo offline ;;
    *unauthorized*) echo unauthorized ;;
    *"no devices"*|*"not found"*) echo none ;;
    *) echo unknown ;;
  esac
}

TRIAL_RC=0
# (panic r8 A9.3) before every trial boot, on 4.9, right before the reboot request: only the UFS
# LUNs, no usb-storage/uas interface, PARAM env[0] 0, env[2] 0x4f4c, env[4] 0, env[0x1c] 0, and the
# E7 baseline C0 (the last sboot pass's check_rcnt CURRENT in this session's /proc/last_kmsg); only
# those values are printed. Any failure: no trial boot.
pt_a93_pre() {
  local pf=$D/panic/pre-partitions.txt uf=$D/panic/pre-usb.txt c0
  rtj_q 30 shell "su -c 'cat /proc/partitions'" && [ -n "$RTJ_Q" ] || { PT_WHY="/proc/partitions could not be read"; return 1; }
  printf '%s\n' "$RTJ_Q" > "$pf"; pt_partitions_ok "$pf" || return 1
  # (fix1, finding 7) an enumeration that fails or does not finish refuses (pt_usb_ok)
  rtj_q 30 shell "su -c '$(pt_usb_sh)'" || { PT_WHY="the usb-storage/uas drivers could not be listed"; return 1; }
  printf '%s\n' "$RTJ_Q" > "$uf"; pt_usb_ok "$uf" || return 1
  # (fix3, item 1) the LIVE raw env block at PARAM 0x700000 (A1.4 corrected); no magic: refused
  rtj_q 30 shell "su -c '$PT_PARAM_CMD'" || { PT_WHY="PARAM's raw env block could not be read"; return 1; }
  pt_param_parse "$RTJ_Q" || return 1
  log "A9.3: PARAM env[0]=$((16#$PT_E0)) env[2]=$(printf '%#x' $((16#$PT_E2))) env[4]=$((16#$PT_E4)) env[0x1c]=$((16#$PT_E28))"
  [ "$((16#$PT_E0))" = 0 ] && [ "$((16#$PT_E2))" = $((0x4f4c)) ] && [ "$((16#$PT_E4))" = 0 ] && [ "$((16#$PT_E28))" = 0 ] ||
    { PT_WHY="PARAM env[0,2,4,0x1c] is not 0, 0x4f4c, 0, 0 (A1.4)"; return 1; }
  ab 120 shell "su -c 'cat /proc/last_kmsg'" > "$D/panic/last_kmsg-before.bin" 2>/dev/null && pt_xcheck /proc/last_kmsg "$D/panic/last_kmsg-before.bin" ||
    { PT_WHY="/proc/last_kmsg could not be saved whole"; return 1; }
  c0=$(perl "$TOOLS/panic-e7.pl" baseline "$D/panic/last_kmsg-before.bin") && [[ $c0 =~ ^c0=([0-9]+)$ ]] ||
    { PT_WHY="the E7 baseline C0 is not readable from /proc/last_kmsg"; return 1; }
  C0=${BASH_REMATCH[1]}
  log "A9.3: E7 baseline C0=$C0"
  pt_fact "$PF" c0 "$C0"
}
# (panic r8 A10.3 row 1a) a request that may still be pending: is 4.9 still on BOOT0 at T_disp + 6 min?
# (fix5, item 3) The whole window is polled (pt_seen_back at least once, then every 2 s until
# T_disp + 6 min): a return to Lineage on a new boot (new boot id, sys.boot_completed 1, 4.9) ends the
# follow, and the caller goes on to the return checks and the normal restore (pt_follow_back) instead
# of leaving RECOVERY armed. (fix6) At the deadline the row 1a decision is pt_row1a's (its one fresh
# poll, or the outcome it recorded already); not row 1a: the run is unresolved (back unknown) and the
# A10.4 step is printed once (pt_dl_note), as on the other paths.
# (fix7, item 1) Whether the return was seen is the return record's (T_BACK, written by pt_poll
# itself), never this loop's: pt_row1a's own poll or pt_dl_note's may be the one that sees it after
# the loop, and the follow then ends as a return all the same (the caller tests T_BACK).
pt_follow_6min() {
  local dl=$((T_DISP + PT_T6))
  log "panic: following boot $BOOT0 until T_disp + 6 min (row 1a of A10.3 is decided by the first poll at or after that deadline; a return to Lineage on a new boot ends the follow)"
  while [ -z "$T_BACK" ]; do
    pt_seen_back
    [ -z "$T_BACK" ] && [ "$(date -u +%s)" -le "$dl" ] && [ -z "$STOPSIG" ] || break	# (fix6) on past the deadline second: pt_dl_note decides "after" it
    sleep 2 & wait $!
  done
  if [ -z "$T_BACK" ] && [ -z "$STOPSIG" ]; then
    # (fix8) pt_row1a is 0 only on a BOOT0 answer, and a BOOT0 poll never writes the return record: the
    # test of T_BACK above still holds for the row 1a line
    if pt_row1a; then
      log "panic: A10.3 row 1a: no trial boot so far; unresolved until the fenced closure and its E7 window: after the handoff, restore-after-hang.sh --status --panic $D, then perl panic-score.pl $D"
      return 0
    fi
    log "panic: not row 1a (the poll at T_disp + 6 min: $PT_R1A)"
    PT_DLTAIL="then, once the phone is back on 4.9 with a new boot id, restore-after-hang.sh unless this tool's final verdict below verified RECOVERY (Download Mode per the run sheet)"
    pt_dl_note	# (fix7) its poll may be the one that sees the return: then the return below
  fi
  if [ -n "$T_BACK" ]; then
    pt_fact "$PF" follow_back "$T_BACK_BOOT"
    log "panic: back on Lineage on the new boot $T_BACK_BOOT during the follow (the reboot came late): the return checks and the normal restore follow"
    return 0
  fi
  pt_fact "$PF" back unknown
  [ -n "$STOPSIG" ] || log "panic: no return seen in the follow: the run is unresolved (collect the return evidence: run sheet)"
}
# (fix6, items 1, 2) THE A10.3 row 1a decision (design r8 A10.3 row 1a), in one place: pt_r1a_take is
# its only writer and takes the FIRST poll (pt_poll) made at or after T_disp + 6 min, whichever loop
# made it (the capture, the follow window, the return wait, the return checks' boot id reads); a poll
# made earlier never decides it, and the outcome is recorded once (later polls change nothing).
# pt_poll: the transport (get-state), then the boot id (rt-journal.sh rtj_bootv); its moment PT_PT is
# the transport's answer (or failure), so the boot id read follows it, except for a BOOT0 answer:
# (fix7, item 3) a positive BOOT0 answer is timed by its boot id reply (the moment 4.9 answered WITH
# BOOT0), so a transport reply just before the deadline whose boot id comes after it is a BOOT0 answer
# at the deadline; PT_PC, its class:
#   boot0  the transport answered and the boot id read is BOOT0: row 1a (still_boot0=1, t_still = the
#          poll's moment; PT_ROW1A=1: the capture stops, no force restart, the fenced handoff follows)
#   other  another readable boot id: the phone left boot BOOT0, not row 1a; (fix7) pt_back_take then
#          writes the return record if that boot has completed on 4.9
#   noid   the transport answered but no boot id came back (the read failed, timed out or was not a
#          boot id): not a BOOT0 answer, so not row 1a. Row 1a needs 4.9 to answer WITH the boot id
#          recorded before dispatch: only that id shows the phone never left Lineage (a trial or a new
#          4.9 boot can answer the transport too), so an answer without it counts as no answer
#   none   no transport: not answered, not row 1a (the A10.4 force-restart step, pt_dl_note)
# Recorded: r1a_poll, t_r1a, still_boot0 (1 or 0), t_still (row 1a). pt_row1a: the decision, polling
# once itself if the deadline passed and no poll since has decided it: 0 row 1a, 1 not row 1a, 2 the
# deadline still ahead (nothing decided).
PT_R1A=; PT_R1AT=; PT_PC=; PT_PT=
pt_poll() {
  local up=0
  RTJ_BOOT=; online 5 || up=1
  PT_PT=$(date -u +%s)	# the poll's moment: the transport's answer (or its failure)
  if [ "$up" = 1 ]; then PT_PC=none
  elif ! rtj_bootv; then PT_PC=noid
  elif [ "$RTJ_BOOT" = "$BOOT0" ]; then PT_PC=boot0; PT_PT=$(date -u +%s)	# (fix7, item 3) timed by the boot id reply
  else PT_PC=other; fi
  pt_r1a_take
  [ "$PT_PC" != other ] || pt_back_take
}
# (fix7) THE return record (lead direction): the first poll (pt_poll, whichever loop made it: the
# capture, the follow, pt_row1a's or pt_dl_note's own poll, the return wait, the return checks' boot id
# reads) that saw a new 4.9 boot: a readable boot id other than BOOT0, sys.boot_completed 1 and kernel
# 4.9.*. T_BACK = the PC UTC when all of them were seen, T_BACK_BOOT that boot id; recorded once
# (t_back_seen, boot_seen). It is the only source of "the return was seen": every exit path that finds
# it goes to the restore of RECOVERY, never to UNCERTAIN (the request of BOOT0 can no longer act on that
# boot; rt-op.sh refuses a restore anyway while a reboot is requested on the boot it runs on).
# PT_NEWBOOT=1 once a new boot id answered at all. RTJ_BOOT is left as the poll read it.
pt_back_take() {
  [ -z "$T_BACK" ] || return 0
  local b=$RTJ_BOOT
  PT_NEWBOOT=1
  rtj_q 10 shell getprop sys.boot_completed && [ "$RTJ_Q" = 1 ] || return 0
  rtj_q 10 shell uname -r && [[ $RTJ_Q == 4.9.* ]] || return 0
  T_BACK=$(date -u +%s); T_BACK_BOOT=$b
  pt_fact "$PF" t_back_seen "$T_BACK"; pt_fact "$PF" boot_seen "$b"
  log "panic: back on Lineage (new boot $b, boot completed): T_back $(date -u -d "@$T_BACK" +%H:%M:%SZ) (A10.3 return time)"
}
pt_r1a_take() {
  [ -z "$PT_R1A" ] && [ "$PT_PT" -ge $((T_DISP + PT_T6)) ] || return 0
  PT_R1A=$PT_PC; PT_R1AT=$PT_PT
  pt_fact "$PF" r1a_poll "$PT_R1A"; pt_fact "$PF" t_r1a "$PT_R1AT"
  local at="the poll of $(date -u -d "@$PT_R1AT" +%H:%M:%SZ) (the first at or after T_disp + 6 min)" b=$RTJ_BOOT
  if [ "$PT_R1A" = boot0 ]; then
    PT_ROW1A=1; pt_fact "$PF" still_boot0 1; pt_fact "$PF" t_still "$PT_R1AT"
    rtj_state "$BOOT0" "$NR" && pt_fact "$PF" req_state "${RTJ_ID:-none}"
    RTJ_BOOT=$b
    # (fix8) the handoff line only while no return is recorded: after one (BOOT0 read again after a new
    # 4.9 boot was confirmed, an anomaly) the return record decides the restore (the callers test it)
    if [ -n "$T_BACK" ]; then log "A10.3: 4.9 answers with boot $BOOT0 (the boot before the request) at $at, after the return was recorded on the new boot $T_BACK_BOOT (an anomaly): recorded as the row 1a poll; no handoff from here: the return record decides the restore"; return 0; fi
    log "A10.3 row 1a: 4.9 answers with boot $BOOT0 (the boot before the request) at $at: NO force restart; the capture is stopped and the run goes to the fenced handoff (restore-after-hang.sh --reboot-first $NR, then --status --panic $D)"
    return 0
  fi
  pt_fact "$PF" still_boot0 0
  case "$PT_R1A" in
  none) log "A10.3: no transport at $at: not row 1a (an earlier answer with boot $BOOT0 does not count)" ;;
  noid) log "A10.3: the transport answered at $at but no boot id could be read: not a BOOT0 answer, not row 1a" ;;
  *) log "A10.3: 4.9 answers with boot $b, not $BOOT0, at $at: not row 1a" ;;
  esac
}
pt_row1a() {
  [ -z "$PT_R1A" ] && [ "$(date -u +%s)" -ge $((T_DISP + PT_T6)) ] && pt_poll
  case "$PT_R1A" in boot0) return 0 ;; '') return 2 ;; *) return 1 ;; esac
}
# pt_bootid: a boot id read of the return checks (RTJ_BOOT); in panic mode it is a pt_poll, so that it
# too can be the first poll at or after the deadline; without --panic-step 18f's rtj_bootv
pt_bootid() { if [ -n "$PSTEP" ]; then pt_poll; [ -n "$RTJ_BOOT" ]; else rtj_bootv; fi; }
# (fix1, finding 4) pt_seen_back: the 4.9 return, first sighting: 0 once the return record (T_BACK,
# pt_back_take) is set, else one poll; (fix2) PT_SAME=1 when the LATEST poll saw BOOT0 answering (the
# transport only dropped: the 18f checks below decide).
# (fix2, finding 3) T_BACK comes only from a poll that saw all of them; (fix7) from pt_poll itself.
# (fix6) A BOOT0 sighting here steers the flow (PT_SAME); for row 1a it counts only through
# pt_r1a_take (the first poll at or after the deadline; the fix5 PT_B0T, an earlier sighting kept for
# the deadline, is gone). (fix7) The fix5 PT_FBACK (the follow saw the return) is gone: every path
# tests the return record. PT_DLTAIL: the end of pt_dl_note's A10.4 line on a path that exits.
T_BACK=; T_BACK_BOOT=; PT_NEWBOOT=0; PT_SAME=0; PT_NOTED=; PT_ROW1A=0
PT_DLTAIL="this tool keeps waiting for the return and restores RECOVERY after it (else restore-after-hang.sh; Download Mode per the run sheet)"
pt_seen_back() {
  [ -z "$T_BACK" ] || return 0
  PT_SAME=0
  pt_poll	# (fix6) the first poll at or after T_disp + 6 min also decides row 1a (pt_r1a_take)
  [ "$PT_PC" != boot0 ] || PT_SAME=1
  [ -n "$T_BACK" ]
}
# (fix5, item 4) pt_evboot <e2|e7> <boot id before the pull> <boot id after it>: the evidence's boot
# fact (<e2|e7>_boot): the id when both reads agree, else "mismatch" (unreadable included); the scorer
# takes E2/E7 only when it is boot1, the return's boot
pt_evboot() {
  if [[ $2 =~ $BOOTID_RE ]] && [ "$2" = "$3" ]; then pt_fact "$PF" "$1_boot" "$2"
  else pt_fact "$PF" "$1_boot" mismatch; log "panic: the boot id changed or was unreadable around the $1 pull ('${2:-unreadable}' before, '${3:-unreadable}' after): not evidence of the return's boot"; fi
}
# (fix1, finding 4) pt_a103_dl: the run's A10.3 deadline (UTC seconds) as known now, and PT_DLWHAT:
# a fire write sent (its T_write from panic-trial.sh's facts): T_write + 3 min (row 5), but a p4
# store that returned -125/-16/-11 keeps T_disp + 6 min (row 4); P0x with a press: T_press + 15 min;
# otherwise T_disp + 6 min (rows 6, 7)
pt_a103_dl() {
  local tf=$D/panic/trial-facts.txt k v tw= tp= cancel=0
  if [ -f "$tf" ]; then
    while IFS='=' read -r k v; do v=${v%$'\r'}
      case "$k" in
      t_write[1-3]) [[ $v =~ ^[0-9]+$ ]] && tw=$v ;;
      t_press) [[ $v =~ ^[0-9]+$ ]] && tp=$v ;;
      fire[1-3]_errno) case "$v" in 125|16|11) cancel=1 ;; esac ;;
      esac
    done < "$tf"
  fi
  PT_DL=$((T_DISP + PT_T6)); PT_DLWHAT="T_disp + 6 min"
  if [ -n "$tw" ] && [ "$cancel" = 0 ]; then PT_DL=$((tw + PT_T3)); PT_DLWHAT="T_write + 3 min"
  elif [ "$PSTEP" = P0x ] && [ -n "$tp" ]; then PT_DL=$((tp + PT_T15)); PT_DLWHAT="T_press + 15 min"; fi
}
# pt_dl_note: (fix2, findings 2, 3) the deadline decision, made once the run's deadline has passed,
# from a fresh poll and the first-seen return time against the deadline (never from the order of
# the polls): back by then (T_back <= deadline): nothing; first seen after it: the late return, at
# once; (fix6) A10.3 row 1a decided by pt_row1a (its one poll at or after T_disp + 6 min, called here
# too): NO force restart (PT_ROW1A=1: the capture is stopped and the run goes to the fenced handoff);
# otherwise (not row 1a, or the row 1a deadline still ahead) the A10.4 force-restart step. Said once.
# (fix8) The return record is read right before the line is chosen, after pt_row1a: pt_row1a's own poll
# (made when pt_seen_back's poll here ended before T_disp + 6 min without a decision, e.g. an unreadable
# boot id) may be the one that writes it; then the phone is back: the late note, never the A10.4 step.
pt_dl_note() {
  [ -z "$PT_NOTED" ] || return 0
  pt_a103_dl
  [ "$(date -u +%s)" -gt "$PT_DL" ] || return 0
  pt_seen_back
  [ -n "$T_BACK" ] && [ "$T_BACK" -le "$PT_DL" ] && return 0
  PT_NOTED=1
  if [ -z "$T_BACK" ]; then pt_row1a && return 0; fi
  if [ -n "$T_BACK" ]; then
    log "A10.3: NOT BACK on Lineage by $PT_DLWHAT ($(date -u -d "@$PT_DL" +%H:%M:%SZ)): first seen back at $(date -u -d "@$T_BACK" +%H:%M:%SZ), after it (scored as not back by the deadline). No force restart: the phone is back; this tool restores RECOVERY"
    return 0
  fi
  log "A10.3: NOT BACK on Lineage by $PT_DLWHAT ($(date -u -d "@$PT_DL" +%H:%M:%SZ)). A10.4: the owner force-restarts after my go: \"hold Power + Volume Down; release as soon as the screen goes black\" (fix3: A0 run-sheet rule); $PT_DLTAIL"
}
# (panic r8 A9.3) after every return to 4.9 (last_kmsg and pmsg are already saved): battery status,
# the RTC alarm state (/proc/driver/rtc alarm_IRQ, alrm_pending; (fix2) the alarm's time and date),
# RTC alarm lines in 4.9's dmesg,
# PARAM env[0] (E6), BOOT; recorded in panic/after-checks.txt (compared with P0a's by
# panic-score.pl). (fix1, finding 10) A value is recorded only from a complete read; anything else
# is "unreadable", which the scorer never counts as equal.
pt_after() {
  local af=$D/panic/after-checks.txt v n a= p= t= dt=
  : > "$af"
  v=unreadable; rtj_q 20 shell "su -c 'cat /sys/class/power_supply/battery/status'" && [[ $RTJ_Q =~ ^[A-Za-z][A-Za-z\ ]*$ ]] && v=$RTJ_Q
  pt_fact "$af" battery "$v"
  if rtj_q 20 shell "su -c 'cat /proc/driver/rtc'"; then
    while IFS= read -r n; do n=${n%$'\r'}
      [[ $n =~ ^alarm_IRQ[[:space:]]*:[[:space:]]*(yes|no)$ ]] && a=${BASH_REMATCH[1]}
      [[ $n =~ ^alrm_pending[[:space:]]*:[[:space:]]*(yes|no)$ ]] && p=${BASH_REMATCH[1]}
      [[ $n =~ ^alrm_time[[:space:]]*:[[:space:]]*([0-9*]{2}:[0-9*]{2}:[0-9*]{2})$ ]] && t=${BASH_REMATCH[1]}
      [[ $n =~ ^alrm_date[[:space:]]*:[[:space:]]*([0-9*]{4}-[0-9*]{2}-[0-9*]{2})$ ]] && dt=${BASH_REMATCH[1]}
    done <<< "$RTJ_Q"
  fi
  pt_fact "$af" rtc_alarm_irq "${a:-unreadable}"; pt_fact "$af" rtc_alrm_pending "${p:-unreadable}"; pt_fact "$af" rtc_alrm_time "${t:-unreadable}"; pt_fact "$af" rtc_alrm_date "${dt:-unreadable}"
  v=unreadable
  if rtj_q 30 shell "su -c 'd=\$(dmesg) || exit 1; printf \"%s\\n\" \"\$d\" | grep -i rtc | grep -ci alarm; echo @end'"; then
    [[ ${RTJ_Q//$'\r'/} =~ ^([0-9]+)$'\n'@end$ ]] && v=${BASH_REMATCH[1]}
  fi
  pt_fact "$af" rtc_dmesg "$v"
  # (fix3, item 1) E6 from the LIVE raw env block; a block read whole without the 0xcafe0003 magic is
  # "nomagic" (sboot's next boot would fall back to the factory copy: a series stop in panic-score.pl)
  PT_PARAM_BAD=short
  if rtj_q 30 shell "su -c '$PT_PARAM_CMD'" && pt_param_parse "$RTJ_Q"; then v=$((16#$PT_E0))
  elif [ "${PT_PARAM_BAD:-}" = magic ]; then v=nomagic; log "SERIES STOP: E6: $PT_WHY"; else v=unreadable; fi
  pt_fact "$af" e6 "$v"; pt_fact "$PF" e6 "$v"
  # (fix1, finding 5) BOOT in its own call (rt-op.sh bootsha)
  if pt_bootpin "$BOOT1"; then pt_fact "$PF" boot_after ok
  else pt_fact "$PF" boot_after "$([ "$PT_BOOTV" = unreadable ] && echo unreadable || echo bad)"; log "SERIES STOP: BOOT after the return: $PT_WHY"; fi
  log "A9.3 after the return: battery '$(grep '^battery=' "$af" | cut -d= -f2-)', alarm_IRQ ${a:-unreadable}, alrm_pending ${p:-unreadable}, alarm ${dt:-unreadable} ${t:-unreadable}, RTC alarm lines in dmesg $(grep '^rtc_dmesg=' "$af" | cut -d= -f2), E6 env[0]=$v, BOOT $(grep '^boot_after=' "$PF" | tail -1 | cut -d= -f2)"
}
C0=
if [ -n "$PSTEP" ]; then
  pt_a93_pre || { log "refused (A9.3, no trial boot): $PT_WHY"; exit 1; }
  pt_fact "$PF" a93_pre ok
fi
log "capture ${SECS}s + reboot recovery"
: > "$SUPF"
cap_start
progress "capture-start"
sleep 2
# (R17 S73) the reboot is the phone's own op, admitted under its lock on the boot the trial was
# armed on, and journaled as requested before the helper is launched. Until a NEW 4.9 boot is confirmed
# (or the request was refused definitely), nothing restores RECOVERY under it.
CRIT=reboot; progress "reboot-start"
NR=$(rtj_nonce "${RID}b")
REQ=1	# from here the reboot op may be launched (a second signal escalates)
REQ_T0=$SECONDS
if [ -n "$PSTEP" ]; then
  # (A10.3) T_disp: the run's clock, taken immediately before the dispatch
  T_DISP=$(date -u +%s)
  echo "t_disp=$T_DISP" >> "$D/panic/run.txt"; pt_fact "$PF" t_disp "$T_DISP"; pt_fact "$PF" boot0 "$BOOT0"; pt_fact "$PF" reboot_id "$NR"
fi
rtj_reboot reboot-recovery "$NR" "$BOOT0" write ${PSTEP:+"$H" "$PT_DAILY"}; RRC=$?
if [ -n "$PSTEP" ]; then
  # (A10.3) a definite refusal: rt-op.sh journaled "<id> failed <reason>" for this dispatch id, read
  # on the same boot (rtj_reboot's rtj_state); anything else counts as a request at T_disp
  case "$RRC:$RTJ_FAIL" in
  1:cancelled|1:withdrawn|1:rejected-*) PT_REQ=request; pt_fact "$PF" rtj_fail "$RTJ_FAIL" ;;
  1:*) PT_REQ=refused; pt_fact "$PF" rtj_fail "$RTJ_FAIL" ;;
  2:*) PT_REQ=not-launched ;;
  *) PT_REQ=request ;;
  esac
  pt_fact "$PF" request "$PT_REQ"
fi
[ "$RTJ_LAUNCHED" = 1 ] || [ "$RRC" = 0 ] || REQ=0	# never launched: no reboot can come from it
case $RRC in 1|2) REQ=0 ;; esac	# refused definitely: no reboot can come from it
progress "reboot-done rc=$RRC${RTJ_REQ:+ ($RTJ_REQ)}"
# (R17b) after the request a signal is deferred through the return and the restore
case $RRC in
0|4) CRIT=return
     [ -z "$STOPSIG" ] || log "interrupted ($STOPSIG) during the reboot request: waiting for a new boot and return before restoring RECOVERY (the capture is stopped; a second signal stops at once, RECOVERY MAY BE ARMED)" ;;
esac
# (fix5, item 3) pt_follow_back <UNCERTAIN before>: (fix7) the return record shows a confirmed new 4.9 boot after
# the request (a reboot that came late): the request of BOOT0 can no longer act on this boot, so the
# run goes on with the return (CRIT return, the reboot handed off) and the normal restore, which
# confirms the request through rt-op.sh first; UNCERTAIN is what it was before this path set it
pt_follow_back() {
  UNCERTAIN=$1; CRIT=return; REQ=1
  log "panic: the reboot came after the request was judged uncertain; following the return now (the 18f return checks, the A9.3 after-checks, then the normal restore)"
}
refused_reboot() { # $1 why: definite, nothing was or will be issued
  log "TRIAL FAILED: reboot request refused ($1)"
  # (fix2, finding 1) the slot check reads BOOT bounded and without the lock: a hung BOOT read ends here
  [ -n "$PSTEP" ] && [ "$RRC:$RTJ_FAIL" = 1:slot-check ] && log "panic: BOOT UNVERIFIED (or not the daily image) or RECOVERY not this pack in rt-op.sh's slot check: do not start the trial; RECOVERY is restored now, BOOT is pinned again at the end"
  # (panic r8 A10.3) not a definite refusal by A10.3's rule (no "failed <reason>"): row 1a
  [ -n "$PSTEP" ] && [ "$PT_REQ" = request ] && pt_follow_6min
  # (fix5, item 3) a return seen in the follow of a refusal that 18f calls definite: no evidence is
  # taken (the op can never run), the restore below runs on the new boot; scored unresolved
  [ -n "$T_BACK" ] && { pt_fact "$PF" back unknown; log "panic: a new boot after a reboot op that rt-op.sh refused or withdrew: not scored as a return (unresolved); RECOVERY is restored now"; }
  cap_stop
  log "capture stopped; restoring RECOVERY now"
  restore_recovery || exit 3
  CRIT=; exit 4
}
case $RRC in
0|4) ;;
1) # (R18 S102, R18b D5) refused by rt-op.sh, or not started within the wait and withdrawn under the
   # phone's lock by rt-journal.sh (it can never run)
   if [ "$RTJ_FAIL" = withdrawn ]; then refused_reboot "$RTJ_WHY"; else refused_reboot "rt-op.sh: $RTJ_FAIL"; fi ;;
2) refused_reboot "$RTJ_WHY" ;;
*) # request unresolved, or the pending dispatch could not be withdrawn
   PT_U0=$UNCERTAIN; UNCERTAIN=1
   log "TRIAL INDETERMINATE: $RTJ_WHY"
   cap_stop
   [ -n "$PSTEP" ] && pt_follow_6min
   [ -n "$T_BACK" ] || { log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $NR (run sheet)"; exit 3; }
   pt_follow_back "$PT_U0" ;;
esac
# (R13 S56, R14) the 4.9 transport must be gone (none, three polls in a row) within the grace
# period; offline/unauthorized/unknown do not count. Polls are capped to the grace left.
gone=0; nones=0
DL=$((SECONDS + GRACE))
# (fix5, item 3) the row 1a follow already saw the new boot (fix7: the return record): no grace wait
[ -n "$T_BACK" ] && { gone=1; DL=$SECONDS; }
while :; do
  rem=$((DL - SECONDS)); [ "$rem" -le 0 ] && break
  [ "$rem" -gt 10 ] && rem=10
  tstate "$rem" > "$CTLDIR/tstate"; read -r st < "$CTLDIR/tstate"
  if [ "$st" = none ]; then nones=$((nones + 1)); else nones=0; fi
  [ "$nones" -ge 3 ] && { gone=1; break; }
  rem=$((DL - SECONDS)); [ "$rem" -gt 2 ] && rem=2
  [ "$rem" -gt 0 ] && { sleep "$rem" & wait $!; }
done
if [ "$gone" = 0 ]; then
  rtj_bootv; B=$RTJ_BOOT
  # (R17b e) a reboot command that failed after "requested" is NOT definite: it may have queued
  # the reboot; the request stays open until a new boot
  if [ "$B" = "$BOOT0" ]; then
    rtj_state "$BOOT0" "$NR" && [[ $RTJ_ID == *"last=reboot-cmd"* ]] && log "the phone's reboot command exited non-zero or was killed after the request ($RTJ_ID): the reboot may still happen"
    PT_U0=$UNCERTAIN; UNCERTAIN=1
    log "TRIAL INDETERMINATE: the reboot request may have been accepted, but the 4.9 boot $BOOT0 is still there after ${GRACE}s"
    cap_stop
    [ -n "$PSTEP" ] && pt_follow_6min
    [ -n "$T_BACK" ] || { log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $NR (run sheet)"; exit 3; }
    pt_follow_back "$PT_U0"
  else
  log "reboot ambiguous: after ${GRACE}s the transport is '$st' and the boot id '${B:-unreadable}'; the capture goes on"
  fi
fi
CAPFAIL=
# (R17b) a deferred signal stops the capture now; the phone's return and the restore follow
SDL=$((CAPT0 + SECS + CAP_MARGIN + 2 * CAP_GRACE + 15))
if [ -n "$PSTEP" ]; then
  # (fix1, finding 4) the return is polled during the capture too (every 10 s): its first sighting
  # is T_back, and a deadline that passes without it prints the A10.4 step at once
  # (fix6) and once more as soon as the row 1a deadline (T_disp + 6 min) has come, not up to 10 s later
  PNEXT=0; R1A_S=$((SECONDS + T_DISP + PT_T6 - $(date -u +%s)))
  while [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null && [ "$SECONDS" -lt "$SDL" ] && [ -z "$STOPSIG" ]; do
    if [ "$SECONDS" -ge "$PNEXT" ] || { [ -z "$PT_R1A" ] && [ "$SECONDS" -ge "$R1A_S" ]; }; then PNEXT=$((SECONDS + 10)); pt_seen_back; pt_row1a; pt_dl_note; fi
    [ "$PT_ROW1A" = 1 ] && break
    sleep 0.2 & wait $!
  done
  # (fix2, finding 2) A10.3 row 1a at the deadline: the capture ends now, the fenced handoff follows
  if [ "$PT_ROW1A" = 1 ] && [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null; then
    log "panic: stopping the capture now (A10.3 row 1a: 4.9 still on boot $BOOT0)"; progress "capture-stop row-1a"; cap_stop
  fi
fi
while [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null && [ "$SECONDS" -lt "$SDL" ] && [ -z "$STOPSIG" ]; do sleep 0.2 & wait $!; done
if [ -n "$STOPSIG" ] && [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null; then
  log "interrupted ($STOPSIG): stopping the capture now; RECOVERY is restored after the phone's return"
  progress "capture-stop signal"
  cap_stop
  CRCT=stopped; CAPFAIL="the capture was stopped by the signal ($STOPSIG)"
else
sup_result "$SDL"
if [ -n "$CAPEXIT" ]; then
  CRCT=$CAPEXIT
  if [ "${CAPEXT:-0}" -gt $((SECS + CAP_MARGIN)) ]; then
    CAPFAIL="the capture exited after its deadline (${CAPEXT}s; deadline ${SECS}s + ${CAP_MARGIN}s)"
  else
    log "capture exited after ${CAPEXT}s, before its deadline (${SECS}s + ${CAP_MARGIN}s)"
  fi
  if [ "$CAPEXIT" = 97 ]; then CAPFAIL="the capture launcher could not set up its job object: nothing was captured"
  elif [ "$CAPEXIT" != 0 ]; then CAPFAIL="${CAPFAIL:+$CAPFAIL; }capture script exited $CAPEXIT"; fi
  # (R18) the capture has ended only with its job: its launcher must have reported it
  [ "$CAPTREE" = job-closed ] || CAPFAIL="${CAPFAIL:+$CAPFAIL; }its launcher reported no job object: its children are not known to have ended"
elif [ -n "$CAPSTOP" ]; then
  # (R17b) the supervisor itself was asked to stop (a TERM that reached it, not its deadline)
  CRCT=stopped
  log "capture stopped by a termination request to its supervisor (not its deadline): ${CAPEND:-supervisor record incomplete}"
  progress "capture-stop request ${CAPEND:-unknown}"
  CAPFAIL="the capture was stopped by a termination request (${CAPEND:-supervisor record incomplete})"
  isolate
elif [ -n "$CAPTO" ]; then
  CRCT=timeout
  log "capture timed out after ${CAPTO}s (deadline: ${SECS}s + ${CAP_MARGIN}s): asked its launcher to stop"
  progress "capture-timeout ${CAPTO}s"
  log "capture ${CAPEND:-supervisor record incomplete}"
  progress "capture-stop ${CAPEND:-unknown}"
  CAPFAIL="capture timed out after ${CAPTO}s (${CAPEND:-supervisor record incomplete})"
  isolate
else
  CRCT=unknown
  CAPFAIL="the capture supervisor's record is incomplete (no exit, no timeout)"
fi
fi
CLINE=$(grep -a "done bytes=" "$CAPLOG" | tail -1 | tr -d '\r')
log "capture done (rc $CRCT): $(tail -1 "$CAPLOG" | tr -d '\r')"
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
    elif ! grep -aqE "crownlte-diag: ROMRAM container outer_pid=[0-9]+ started" "$CAPBIN" 2>/dev/null; then
      CAPFAIL="no 'ROMRAM container outer_pid=... started' record in this attempt's serial capture: the container did not start"
    fi
  fi
fi
[ -n "$CAPFAIL" ] && log "TRIAL FAILED: $CAPFAIL"

log "wait for Lineage"
DL=$((SECONDS + ${RETURN_SECS:-420}))
# (R18f) The capture can end while the trial image is still running.
RDL=$((REQ_T0 + SECS + CAP_MARGIN + ${RETURN_SECS:-420}))
[ "$RDL" -le "$DL" ] || DL=$RDL
back=0
if [ -n "$PSTEP" ]; then
  # (fix1, finding 4) the wait covers the run's A10.3 deadline (as known now: T_disp + 6 min,
  # T_write + 3 min, T_press + 15 min) + 60 s; back = the first sighting of a new, booted 4.9
  # (pt_seen_back). At the end, a new 4.9 boot id (not yet booted) or BOOT0 answering again goes on
  # to the 18f checks below, which wait for the boot and restore RECOVERY
  while :; do
    pt_a103_dl; PDL=$((SECONDS + PT_DL + 60 - $(date -u +%s))); [ "$PDL" -le "$DL" ] || DL=$PDL
    [ "$SECONDS" -lt "$DL" ] || break
    pt_seen_back; pt_row1a; pt_dl_note	# (fix2) the deadline decision from the first-seen time, whichever came first; (fix6) row 1a: pt_row1a
    [ -n "$T_BACK" ] && { back=1; break; }
    [ "$PT_SAME" = 1 ] && { back=1; break; }
    sleep 1 & wait $!
  done
  [ "$back" = 1 ] || [ "$PT_NEWBOOT" = 0 ] || back=1
  [ "$back" = 1 ] || online 10 && back=1
else
while :; do
  rem=$((DL - SECONDS)); [ "$rem" -le 0 ] && break
  [ "$rem" -gt 10 ] && rem=10
  online "$rem" && { back=1; break; }
  sleep 1 & wait $!
done
fi
# (fix5, item 2) after a row 1a decision the run stays row 1a: the fenced handoff decides, it is not
# scored "not back"; (fix6) the decision is pt_row1a's (recorded at T_disp + 6 min, or made now if the
# deadline passed after the last poll), never an earlier sighting. (fix7) pt_row1a's own poll may be
# the one that writes the return record: then the phone is back
PT_R1RC=2
if [ "$back" != 1 ] && [ -n "$PSTEP" ]; then pt_row1a; PT_R1RC=$?; [ -z "$T_BACK" ] || back=1; fi
[ "$back" = 1 ] || { [ -n "$PSTEP" ] && { if [ "$PT_R1RC" = 0 ]; then log "panic: A10.3 row 1a (4.9 answered with boot $BOOT0 at the poll of $(date -u -d "@$PT_R1AT" +%H:%M:%SZ)): not scored as not back; the fenced handoff decides (restore-after-hang.sh --reboot-first $NR, then --status --panic $D)"
  else pt_fact "$PF" back 0; pt_fact "$PF" t_unseen "$(date -u +%s)"; fi; }; log "PHONE DID NOT RETURN (hang?)"; exit 3; }
# (fix5, item 3) the return checks run once more (panic mode) when the row 1a follow after BOOT0
# answering again saw the late reboot's return; (fix7, item 2) only once: the follow is entered only
# while no return is recorded, and a second pass starts only with one recorded (pt_back_exit then
# ends it before any follow). RPASS keeps that bound on its own as well (never reached otherwise)
RPASS=0
while :; do
RPASS=$((RPASS + 1))
DL=$((SECONDS + 600))
[ -n "$PSTEP" ] && DL=$((SECONDS + PT_BOOTC))	# (fix2) 600 s; the host test shortens it (PANIC_BOOTC_SECS)
while [ "$SECONDS" -lt "$DL" ]; do
  rtj_q 20 shell getprop sys.boot_completed; [ "$RTJ_Q" = 1 ] && break; sleep 5 & wait $!
done
kernel; K1=$KERNEL
log "kernel $K1"

# (fix5, item 4) panic mode: the boot id right before and right after each evidence pull (E2, E7)
[ -n "$PSTEP" ] && { pt_bootid; PT_EB0=$RTJ_BOOT; }
ab 60 shell "su -c 'cat /sys/fs/pstore/pmsg-ramoops-0 2>/dev/null'" > "$D/first-return-pmsg.bin"; E2RC=$?
# (panic r8 A9.3, A10.1) E7 next to E2, before anything else that could reboot; (fix1, finding 10)
# each checked whole against the phone's own sha256 (a failed or partial transfer: not evidence)
if [ -n "$PSTEP" ]; then
  # (fix2, finding 8) a transfer command that failed disqualifies its output, whatever its hash
  if [ "$E2RC" = 0 ] && pt_xcheck /sys/fs/pstore/pmsg-ramoops-0 "$D/first-return-pmsg.bin"; then pt_fact "$PF" e2_xfer ok; else pt_fact "$PF" e2_xfer fail; log "E2: the pmsg transfer is not whole (INCONCLUSIVE evidence)"; fi
  pt_bootid; PT_EB1=$RTJ_BOOT; pt_evboot e2 "$PT_EB0" "$PT_EB1"
  if ab 120 shell "su -c 'cat /proc/last_kmsg'" > "$D/panic/last_kmsg-after.bin" 2>/dev/null && pt_xcheck /proc/last_kmsg "$D/panic/last_kmsg-after.bin"; then pt_fact "$PF" e7_xfer ok
  else pt_fact "$PF" e7_xfer fail; log "E7: the last_kmsg transfer is not whole (INCONCLUSIVE evidence)"; fi
  pt_bootid; pt_evboot e7 "$PT_EB1" "$RTJ_BOOT"
fi
ab 30 shell "su -c 'cat /proc/reset_reason 2>/dev/null; tr \" \" \"\\n\" < /proc/cmdline | grep -i rst_stat'" > "$D/reset-reason.txt"
BOOT1=
for try in 1 2 3; do pt_bootid; BOOT1=$RTJ_BOOT; [[ $BOOT1 =~ $BOOTID_RE ]] && break; sleep 5 & wait $!; done
# (fix7, item 2) a return confirmed by the return record (T_BACK) is final for the restore decision: a
# transport lost after it (the kernel or the boot id unreadable here) is waited out with its own bound
# (PT_BOOTC), reading them again; never the follow, never UNCERTAIN
if [ -n "$PSTEP" ] && [ -n "$T_BACK" ] && { [ -z "$K1" ] || ! [[ $BOOT1 =~ $BOOTID_RE ]]; }; then
  log "panic: the kernel ('$K1') or the boot id ('$BOOT1') is unreadable after the return confirmed on boot $T_BACK_BOOT: reading them again for up to ${PT_BOOTC}s; RECOVERY is restored after it"
  DL=$((SECONDS + PT_BOOTC))
  while [ "$SECONDS" -lt "$DL" ]; do
    sleep 5 & wait $!
    [ -n "$K1" ] || { kernel; K1=$KERNEL; }
    [[ $BOOT1 =~ $BOOTID_RE ]] || { pt_bootid; BOOT1=$RTJ_BOOT; }
    [ -n "$K1" ] && [[ $BOOT1 =~ $BOOTID_RE ]] && break
  done
  log "kernel '$K1', boot id '$BOOT1' (read again)"
fi
[ -n "$PSTEP" ] && pt_fact "$PF" back unknown	# until a new 4.9 boot is confirmed below
# (fix7, item 2) pt_back_exit: the return is recorded, but this pass cannot bind it to a readable new
# boot id: no follow, UNCERTAIN left as it was, so the exit's restore (on_exit, restore_recovery)
# restores RECOVERY once 4.9 answers with a boot id (rt-op.sh refuses it while a reboot is requested
# on that boot); unresolved
pt_back_exit() {
  log "panic: the return was confirmed on the new boot $T_BACK_BOOT (T_back): RECOVERY is restored on exit as soon as 4.9 answers with its boot id (no follow; the run is unresolved)"
  exit 3
}
# (fix8) After each follow below, the return record alone decides whether "RECOVERY STILL ARMED" is
# printed: with one, the return checks run once more (first pass), or (a later pass, never reached:
# pt_back_exit ends that pass before any follow) the run exits as pt_back_exit, UNCERTAIN as it was
if ! [[ $BOOT1 =~ $BOOTID_RE ]]; then
  log "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable ('$BOOT1'): whether the trial ran is unknown"
  [ -z "$T_BACK" ] || pt_back_exit
  PT_U0=$UNCERTAIN; UNCERTAIN=1
  # (fix6, item 2) panic mode: an answer without a boot id is no BOOT0 answer; the row 1a decision is
  # still pt_row1a's, at T_disp + 6 min (the follow), and a late return seen in the follow is checked
  [ -n "$PSTEP" ] && pt_follow_6min
  if [ -n "$T_BACK" ]; then [ "$RPASS" = 1 ] || { UNCERTAIN=$PT_U0; pt_back_exit; }; pt_follow_back "$PT_U0"; continue; fi
  log "RECOVERY STILL ARMED: a new boot cannot be confirmed, so RECOVERY is not restored from here (run sheet)"
  exit 3
elif [ "$BOOT0" = "$BOOT1" ]; then
  # (fix7) BOOT0 read after a recorded return on another boot: rt-op.sh decides on exit; (R7 low)
  # without the "did not run" line, which the recorded return contradicts
  [ -z "$T_BACK" ] || { log "panic: a later read answered with the old boot id $BOOT1, but the return was already confirmed on the new boot $T_BACK_BOOT (T_back): that read does not undo it"; pt_back_exit; }
  log "TRIAL INDETERMINATE: the 4.9 boot id did not change (before $BOOT0, after $BOOT1): the trial did not run, and the reboot request may still be pending"
  PT_U0=$UNCERTAIN; UNCERTAIN=1
  [ -n "$PSTEP" ] && pt_follow_6min	# (fix1) A10.3 row 1a, as on the other paths that stay on BOOT0
  # (fix5, item 3) the follow saw the late reboot's return: the return checks once more, on that boot
  if [ -n "$T_BACK" ]; then [ "$RPASS" = 1 ] || { UNCERTAIN=$PT_U0; pt_back_exit; }; pt_follow_back "$PT_U0"; continue; fi
  log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $NR (run sheet)"
  exit 3
fi
break
done
# (fix7, item 2) after a recorded return UNCERTAIN stays as it was: restore_recovery itself refuses
# anything but 4.9
case "$K1" in 4.9.*) ;; *) log "RECOVERY STILL ARMED: back on '$K1', not on 4.9"; [ -n "$T_BACK" ] || UNCERTAIN=1; exit 3 ;; esac
[ -n "$CAPFAIL" ] && TRIAL_RC=5
if [ -n "$PSTEP" ]; then
  # (panic r8) back on Lineage: a new 4.9 boot; then the A9.3 after-checks and the E7 window.
  # (fix1, finding 4) T_back is the first sighting of the booted new 4.9 (pt_seen_back, during or
  # after the capture); a boot that completed only after the polling ended is seen now (late); a
  # sighting of another boot than this one leaves the return time unresolved
  # (fix2, finding 3) T_back only from a poll that saw the new boot id, sys.boot_completed 1 and 4.9:
  # a fresh one now if none did (never the time of this line); none at all: not back on Lineage
  if [ -z "$T_BACK" ]; then pt_seen_back; pt_row1a; pt_dl_note; fi
  if [ -z "$T_BACK" ]; then
    pt_fact "$PF" back 0; pt_fact "$PF" t_unseen "$(date -u +%s)"
    log "panic: boot $BOOT1 was never seen with sys.boot_completed 1 on 4.9: not back on Lineage (A10.3: no return time)"
  elif [ "$T_BACK_BOOT" = "$BOOT1" ]; then pt_fact "$PF" back 1; pt_fact "$PF" t_back "$T_BACK"
  else log "panic: T_back was seen on boot $T_BACK_BOOT, not $BOOT1: the return time is unresolved"; fi
  pt_fact "$PF" boot1 "$BOOT1"
  pt_after
  # (fix2, finding 5) the return evidence ends on this boot id (the final pair must be on it too)
  if rtj_bootv; then pt_fact "$PF" boot_evid_end "$RTJ_BOOT"; else pt_fact "$PF" boot_evid_end unreadable; fi
  perl "$TOOLS/panic-e7.pl" window "$D/panic/last_kmsg-after.bin" "$NR" "${C0:--}" > "$D/panic/e7.txt" 2>/dev/null
  log "E7: $(grep -E '^(w[1-5]|passes|pattern)=' "$D/panic/e7.txt" | tr '\n' ' ')"
fi
# the restore confirms the reboot (a request of an earlier boot) through rt-op.sh first
restore_recovery || exit 3
log "serial bytes $(stat -c %s "$CAPBIN" 2>/dev/null)"
[ "$TRIAL_RC" = 0 ] || { log "the trial itself FAILED (rc $TRIAL_RC); RECOVERY: the final verdict follows"; exit $TRIAL_RC; }
exit 0

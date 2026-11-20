#!/bin/bash
# One RECOVERY diagnostic trial, end to end.
# usage: run-trial.sh <trial-dir> [capture-seconds] [capture-script] [expected recovery.img sha256]
#   trial-dir: Windows-side dir holding recovery.img (+ manifest.json)
#   capture-script: defaults to <trial-dir>/ready-capture.ps1 (READY frame only)
#   RETURN_SECS (env): how long to wait for the phone after the capture (default 420)
#   (R16, capture-loss S34 follow-up) the expected sha256 of <trial-dir>/recovery.img, as the 4th
#   argument or EXPECT_IMG_SHA256 (env; both: they must agree): refused before anything touches
#   the phone unless this script's own hash of the image is that digest. The image is hashed once;
#   the copy staged on the phone must have that digest, and (R17) rt-op.sh copies it into a
#   root-only directory, hashes THAT copy and writes from it.
#   EXPECT_CAP_SHA256 (env, optional): the capture script's expected sha256. (R17) The script is
#   copied into a private, read-only temp directory and that copy is hashed and executed.
#
# Exit status (the run sheets and modem-m1-run.sh rely on these):
#   0  the trial ran: a confirmed new 4.9 boot after the reboot, launch evidence in this
#      attempt's capture, RECOVERY restored and verified (the journal shows nothing open)
#   1  refused or failed before the reboot (arguments, digests, preflight, push, flash). Before
#      the preflight's RECOVERY check (argument, digest and journal refusals) nothing was
#      verified about RECOVERY in this run; after a dispatched flash, RECOVERY was restored and
#      verified (else rc 3). (R15) This includes a flash that did not start within the wait: the
#      restore cancels its dispatch on the phone
#   2  the phone did not return to adb in RETURN_SECS (RECOVERY STILL ARMED)
#   3  RECOVERY could not be restored and verified (RECOVERY STILL ARMED), including a journal
#      that cannot be read, is damaged or uninitialized. This includes TRIAL INDETERMINATE: the
#      reboot request was journaled as requested but the old 4.9 boot was still there (after the
#      grace period), or the 4.9 boot id did not change after the return: nothing is restored
#      under a reboot that may still happen; only a new boot ends it
#      (restore-after-hang.sh --reboot-first <id>)
#   4  the trial did not run: the reboot request was refused definitely before the reboot
#      command was started (rt-op.sh refused it, or it never started and the restore cancelled
#      it); RECOVERY restored and verified. (R17b e) A reboot command that started and then
#      failed or was killed may have queued the reboot: that is rc 3 (TRIAL INDETERMINATE)
#   5  the capture failed, timed out or shows no launch evidence; RECOVERY restored and verified
#   6  indeterminate: the 4.9 boot id after the return was unreadable, so the new boot cannot be
#      confirmed; RECOVERY is then NOT restored (RECOVERY STILL ARMED). Precedence: 4, then 6,
#      then 5 (an unknown return identity outranks a failed capture)
#   129/130/143  interrupted by HUP/INT/TERM. A signal is deferred while a write or the reboot
#      request is in flight and consumed after the restore: then the signal's status, unless
#      RECOVERY is not verified (2, 3 and 6 stay). (R17b) Once the reboot op was launched, a
#      signal does not end the run: the capture is stopped, the phone is followed through its
#      reboot and return, and RECOVERY is restored and verified as usual (or 2, 3, 6 as usual).
#      A SECOND signal (during the reboot step or after it) stops at once: the exit restore runs
#      only where the journal allows it, and if RECOVERY is not verified the exit status is 3
#      with a "RECOVERY MAY BE ARMED" line naming the run sheet step and the reboot's journal id
#
# (R14-R17) The phone's rt-op.sh is the one authority over RECOVERY writes AND reboot requests
# (rt-journal.sh is its PC side): each op is dispatched with a fresh nonce, journaled before its
# launch, admitted on the phone under a lock against the current boot, and its result comes only
# from the phone's journal and validator; a write counts only when this script's own RECOVERY
# read-back matches, (R17b) inside a fenced verification (rt-journal.sh rtj_verify: under the
# phone's lock, nothing dispatched or open, the journal unchanged around the read-back). The reboot is the rt-op.sh op reboot-recovery, bound to the boot the trial
# was armed on. Every adb call is bounded (timeout -k), every wait has an elapsed-time deadline.
# Steps are also appended to <trial-dir>/trial-progress.log on the PC.
# (R16-R17, capture-loss 16.2) The capture is launched and supervised by a background supervisor
# from its start: at capture-seconds + 15 s it records the timeout, requests termination of the
# capture's process tree (taskkill /T /F on its Windows pid, TERM to every process of the tree),
# waits at most 5 s, checks every process of the tree, and records the survivors by their Windows
# pids. A capture that is still running at its deadline is a capture failure (rc 5), whatever
# happens later; a surviving capture's files are snapshotted (*.at-stop.*) and only the snapshot
# is judged. The journal, the reboot request, the return wait and the RECOVERY restore are
# unchanged by it.
# (R17b, Sol R11c f) A capture counts as ended only when its whole Windows process tree has
# exited: the supervisor follows the tree by Windows pid (Win32_Process ParentProcessId, each child
# no older than its parent), snapshotted while the capture runs and again at its end. A member
# still running when the capture exits (a native child MSYS does not see) is terminated by its
# Windows pid and reported, and the capture is a failure (rc 5); so is a tree that cannot be
# checked (no Windows pid, or the process query failed).
# RUN_TRIAL_ADB, RUN_TRIAL_PS, RUN_TRIAL_CYGPATH, RUN_TRIAL_REBOOT_GRACE, RUN_TRIAL_TOOLS,
# RUN_TRIAL_TASKKILL, RUN_TRIAL_WINPROC, RUN_TRIAL_WINPS, RTJ_OPWAIT and RTJ_POLL exist for the host test
# (run-trial-test.sh); leave
# them unset.
set -u
export MSYS_NO_PATHCONV=1
A=${RUN_TRIAL_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
PSH=${RUN_TRIAL_PS:-powershell.exe}
CYG=${RUN_TRIAL_CYGPATH:-cygpath}
GRACE=${RUN_TRIAL_REBOOT_GRACE:-60}
TOOLS=${RUN_TRIAL_TOOLS:-$(cd "$(dirname "$0")" && pwd)}
TK=${RUN_TRIAL_TASKKILL:-taskkill.exe}
WINPROC=${RUN_TRIAL_WINPROC:-/proc}	# where <pid>/winpid gives a process's Windows pid
CAP_MARGIN=15	# the capture deadline: capture-seconds + this, from the capture's start
CAP_GRACE=5	# after the termination request, wait at most this long for the capture to exit
CAP_SNAP=10	# (R17b f) while the capture runs, its Windows process tree is snapshotted this often
WINPS=${RUN_TRIAL_WINPS:-}	# the test's process query; else PowerShell CIM (Win32_Process)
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
EXPC=${EXPECT_CAP_SHA256:-}; EXPC=${EXPC,,}
[ -z "$EXPC" ] || [[ $EXPC =~ ^[0-9a-f]{64}$ ]] || { log "refused: EXPECT_CAP_SHA256 '$EXPC' is not 64 hex digits"; exit 1; }
# (R17 S79) the capture script: a private, read-only copy, hashed and executed
CAPDIR=$(mktemp -d "${TMPDIR:-/tmp}/rt-cap.XXXXXXXX") || { log "refused: no private temp directory"; exit 1; }
CAPX=$CAPDIR/capture-script.ps1
cleanup_cap() { [ -n "$CAPDIR" ] && [ -d "$CAPDIR" ] || return 0; attrib -R "$($CYG -w "$CAPX")" >/dev/null 2>&1; chmod -R u+w "$CAPDIR" 2>/dev/null; rm -rf "$CAPDIR"; }
cp "$CAP" "$CAPX" 2>/dev/null && chmod a-w "$CAPX" && chmod 500 "$CAPDIR" || { log "refused: the capture script $CAP could not be copied"; cleanup_cap; exit 1; }
attrib +R "$($CYG -w "$CAPX")" >/dev/null 2>&1
CAPH=$(sha256sum < "$CAPX" | cut -c1-64)
if [ -n "$EXPC" ]; then
  [ "$CAPH" = "$EXPC" ] || { log "refused: the capture script $CAP is not the expected one ($EXPC)"; cleanup_cap; exit 1; }
  log "capture script is the expected one ($EXPC)"
fi
log "capture script $CAP: private copy $CAPX (sha256 $CAPH)"
RID=rt$(date +%Y%m%d%H%M%S)p$$

# Each attempt is judged only on its own artifacts: the capture appends to serial-ready.bin, a
# stale done.flag would end a new capture early, and a return timeout leaves the old pmsg and
# reset-reason in place. Move any earlier attempt's files into attempt-<time>/ (never deleted).
OLD=""
for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log journal-tail.txt serial-ready.at-stop.bin capture.at-stop.log supervisor.log; do
  [ -e "$D/$f" ] && OLD="$OLD $f"
done
if [ -n "$OLD" ]; then
  ARCH="$D/attempt-$(date +%Y%m%d-%H%M%S)"
  mkdir "$ARCH" || { log "cannot create $ARCH"; cleanup_cap; exit 1; }
  for f in $OLD; do mv "$D/$f" "$ARCH/" || { log "cannot move $f to $ARCH (a capture still running holds it?)"; cleanup_cap; exit 1; }; done
  log "earlier attempt's files moved to $ARCH:$OLD"
fi
P=$D/trial-progress.log
progress() { echo "$(date +%H:%M:%S) $*" >> "$P"; }

# ---- HUP/INT/TERM: deferred while a write or the reboot request is in flight --------------
CRIT=; STOPSIG=; SUP=; REQ=0; NR=
sigrc() { case $STOPSIG in HUP) echo 129 ;; INT) echo 130 ;; *) echo 143 ;; esac; }
on_sig() {
  if [ -n "$CRIT" ]; then
    # (R17b) after the reboot request, a second signal stops at once (on_exit: RECOVERY MAY BE
    # ARMED unless its restore verifies); the first one is deferred through the return
    if { [ "$CRIT" = return ] || [ "$CRIT" = reboot ]; } && [ -n "$STOPSIG" ]; then
      STOPSIG=$1
      log "interrupted again ($1) during the reboot step: stopping now, without following the phone's return"
      exit "$(sigrc)"
    fi
    if [ -z "$STOPSIG" ]; then
      case $CRIT in
      return) log "interrupted ($1) after the reboot request: following the phone through its reboot and return to restore RECOVERY first (the capture is stopped; a second signal stops at once, RECOVERY MAY BE ARMED)" ;;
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
bright_ok() { [ "$(rtj_bright_sha)" = "$RESTORE" ]; }
boot_id() { rtj_boot; }
ARMED=0; UNCERTAIN=0
on_exit_early() { local rc=$?; cleanup_cap; exit $rc; }
trap on_exit_early EXIT
log "preflight: 4.9 phone, normal RECOVERY, verified restore source"
case "$(ab 20 shell uname -r 2>/dev/null | tr -d '\r')" in
  4.9.*) ;;
  *) log "refused: the phone is not on its normal 4.9 system (or not reachable)"; exit 1 ;;
esac
# Boot id of the 4.9 boot: after the return a valid one that differs is required (Sol modem R7
# S49, R8 S55). Read before arming: an unreadable one refuses here.
BOOT0=$(boot_id)
[[ $BOOT0 =~ $BOOTID_RE ]] || { log "refused: the 4.9 boot id is unreadable ('$BOOT0')"; exit 1; }
# the op script on the phone, by hash: the journal's validator is in it
rtj_ensure_op "$TOOLS/rt-op.sh" "$($CYG -w "$TOOLS/rt-op.sh")" || { log "refused: rt-op.sh could not be placed on the phone"; exit 1; }
# the journal: valid, initialized, and nothing open (checked before RECOVERY is read)
rtj_ready "$BOOT0" || { log "refused: $RTJ_WHY (resolve it first: run sheet, restore-after-hang.sh)"; exit 1; }
# (R17b) fenced: under the phone's lock, nothing dispatched or open, own read-back in between
rtj_verify "$BOOT0" "$RESTORE" || { log "refused: RECOVERY is not the normal image before the trial (not verified: $RTJ_WHY); restore it first"; exit 1; }
bright_ok || { log "refused: $BRIGHT on the phone is missing or not the normal image; re-stage it first"; exit 1; }

log "push"
ab 300 push "$WD\\recovery.img" /data/local/tmp/trial-recovery.img >/dev/null || { log "push failed"; exit 1; }
PH=$(rtj_hash /data/local/tmp/trial-recovery.img)
[ "$PH" = "$H" ] || { log "staged hash mismatch ${PH:-unreadable}"; exit 1; }

log "wait AshLooper boot=booted"
s=
DL=$((SECONDS + 600))
while [ "$SECONDS" -lt "$DL" ]; do
  s=$(ab 20 shell "su -c 'grep ^boot= /data/adb/modules/AshLooper/settings.prop'" | tr -d '\r')
  [ "$s" = boot=booted ] && break; sleep 10
done
[ "$s" = boot=booted ] || { log "not booted ($s)"; exit 1; }

# Restore the normal RECOVERY (8763860c) and verify it independently, through the journal. Used on
# the normal path and, through the EXIT trap, on every exit after the trial image was dispatched.
# It only acts on the normal 4.9 Lineage, never over a write in flight or an unfinished one, and
# never under a reboot that may still happen (a requested reboot of this boot).
restore_recovery() {
  [ "$UNCERTAIN" = 1 ] && { log "RECOVERY STILL ARMED: a write or a reboot may still act; not writing (verify once the phone is back: run sheet)"; return 3; }
  ab 20 get-state 2>/dev/null | grep -q device || { log "RECOVERY STILL ARMED: phone not reachable over adb; restore it by hand (see run sheet)"; return 3; }
  case "$(ab 20 shell uname -r 2>/dev/null | tr -d '\r')" in
    4.9.*) ;;
    *) log "RECOVERY STILL ARMED: phone not on the 4.9 kernel; not restoring from here"; return 3 ;;
  esac
  local cb rc
  cb=$(boot_id)
  [[ $cb =~ $BOOTID_RE ]] || { log "RECOVERY STILL ARMED: the boot id is unreadable; not restoring (a pending reboot cannot be ruled out)"; return 3; }
  CRIT=restore; progress "restore-start"
  rtj_restore "${RID}r" "$cb"; rc=$?
  [ "$RTJ_UNCERTAIN" = 1 ] && UNCERTAIN=1
  if [ "$rc" = 0 ]; then progress "restore-done rc=0"; else progress "restore-$([ "$UNCERTAIN" = 1 ] && echo uncertain || echo done) rc=$rc"; fi
  CRIT=
  if [ "$rc" = 0 ]; then
    ab 30 shell "su -c 'rm -f /data/local/tmp/trial-recovery.img'"
    ARMED=0; log "RECOVERY restored (verified $RTJ_HASH)"; return 0
  fi
  log "RECOVERY STILL ARMED: $RTJ_WHY"; return 3
}
keep_journal() { local o; o=$(ab 60 shell "su -c 'cat /data/local/tmp/rt-journal2'" 2>/dev/null) && printf '%s\n' "${o//$'\r'/}" > "$D/journal-tail.txt"; }

# ---- (R16-R17) the capture supervisor ----------------------------------------------------------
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
winpid() { local w=; read -r w 2>/dev/null < "$WINPROC/$1/winpid"; echo "$w"; }
# (R17b f) the Windows process table: "<pid> <parent pid> <creation (FILETIME)>" lines; 1: no answer
winps() {
  local o
  if [ -n "$WINPS" ]; then o=$(timeout -k 2 20 "$WINPS" 2>/dev/null) || return 1
  else o=$(timeout -k 2 30 "$PSH" -NoProfile -NonInteractive -Command 'Get-CimInstance Win32_Process | ForEach-Object { "{0} {1} {2}" -f $_.ProcessId, $_.ParentProcessId, $_.CreationDate.ToFileTimeUtc() }' 2>/dev/null) || return 1
    [ -n "$o" ] || return 1; fi	# a real Windows table is never empty
  printf '%s\n' "${o//$'\r'/}"
}
wsnap() { WSNAP=$(winps); }	# the query's own status (an empty table is an answer)
# wtree: WTREE = from WSNAP, every process ("<pid>:<creation>") descending from the capture's
# Windows pid w (creation wc) or from a member already seen; a child no older than its parent (a
# reused pid is not followed). The capture's own entry is not a member.
wtree() {
  local nodes=" $w:${wc:-0} $seen " found= more=1 pid pp cr x
  while [ "$more" = 1 ]; do
    more=0
    while read -r pid pp cr; do
      [[ $pid =~ ^[0-9]+$ && $pp =~ ^[0-9]+$ && $cr =~ ^[0-9]+$ ]] || continue
      [[ $nodes == *" $pid:$cr "* ]] && continue
      for x in $nodes; do
        if [ "$pp" = "${x%%:*}" ] && [ "$cr" -ge "${x#*:}" ]; then nodes+="$pid:$cr "; found+=" $pid:$cr"; more=1; break; fi
      done
    done <<< "$WSNAP"
  done
  WTREE=$found
}
# wtrack: wc (from the first snapshot that has w) and seen (every member found so far)
wtrack() {
  local l x
  if [ -z "$wc" ]; then while read -r l; do set -f; set -- $l; set +f; [ "${1:-}" = "$w" ] && { wc=${3:-}; break; }; done <<< "$WSNAP"; fi
  wtree; for x in $WTREE; do [[ " $seen " == *" $x "* ]] || seen+=" $x"; done
}
# walive: WALIVE = the Windows pids of the members (seen, or found now) still in WSNAP
walive() {
  local x; WALIVE=
  wtrack
  for x in $seen; do
    grep -qx -- "${x%%:*} [0-9]* ${x#*:}" <<< "$WSNAP" && [[ " $WALIVE " != *" ${x%%:*} "* ]] && WALIVE+=" ${x%%:*}"
  done
  WALIVE=${WALIVE# }
}
SUPF=$D/supervisor.log
# The supervisor (a background subshell) launches the capture, owns it, and writes to SUPF:
#   launch <pid> <windows pid|->       the capture started
#   exit <rc> <seconds>                it exited before its deadline
#   timeout <seconds> | stop           the deadline passed with it running | the runner asked
#   winpid <windows pid|->             the capture's Windows pid (taskkill gets only this)
#   tree clear | tree <windows pids> | tree unknown   (R17b f) its Windows process tree after it
#                                      exited or was stopped: nothing left, members still running
#                                      (each then terminated by its Windows pid), or not checkable
#   stopped | survivor <pids|-> windows <windows pids|unknown>   after the termination request
cap_start() {
  (
    trap - EXIT; trap '' HUP INT; stop=0; trap 'stop=1' TERM
    "$PSH" -NoProfile -ExecutionPolicy Bypass -File "$($CYG -w "$CAPX")" -Seconds "$SECS" -Out "$WD\\serial-ready.bin" > "$D/capture.log" 2>&1 &
    cp=$!; t0=$SECONDS; dl=$((t0 + SECS + CAP_MARGIN)); w=$(winpid "$cp"); wc=; seen=; ns=$((SECONDS + 1))
    echo "launch $cp ${w:--}" >> "$SUPF"
    while kill -0 "$cp" 2>/dev/null && [ "$SECONDS" -lt "$dl" ] && [ "$stop" = 0 ]; do
      # (R17b f) the Windows tree while it runs: a child that ends before the end keeps its children linked
      if [ "$SECONDS" -ge "$ns" ]; then ns=$((SECONDS + CAP_SNAP)); [ -n "$w" ] || w=$(winpid "$cp"); [ -n "$w" ] && wsnap && wtrack; fi
      sleep 0.2
    done
    if ! kill -0 "$cp" 2>/dev/null; then
      wait "$cp"; echo "exit $? $((SECONDS - t0))" >> "$SUPF"
      # (R17b f) it ended only when its whole Windows process tree has exited
      [ -n "$w" ] || w=$(winpid "$cp")
      if [ -z "$w" ] || ! wsnap; then echo "tree unknown" >> "$SUPF"; exit 0; fi
      walive
      [ -z "$WALIVE" ] && { echo "tree clear" >> "$SUPF"; exit 0; }
      echo "tree $WALIVE" >> "$SUPF"
      for x in $WALIVE; do timeout -k 1 3 "$TK" /PID "$x" /T /F > /dev/null 2>&1; done
      g=$((SECONDS + CAP_GRACE))
      while :; do
        sleep 0.5
        if wsnap; then walive; else WALIVE=unknown; fi
        { [ -z "$WALIVE" ] || [ "$SECONDS" -ge "$g" ]; } && break
      done
      if [ -z "$WALIVE" ]; then echo "stopped" >> "$SUPF"; else echo "survivor - windows $WALIVE" >> "$SUPF"; fi
      exit 0
    fi
    if [ "$stop" = 1 ]; then echo "stop" >> "$SUPF"; else echo "timeout $((SECONDS - t0))" >> "$SUPF"; fi
    g=$((SECONDS + CAP_GRACE))
    cap_tree "$cp"; tree=$CAPTREE
    # the native tree by the capture's Windows pid; never a Cygwin pid given to taskkill
    [ -n "$w" ] || w=$(winpid "$cp")	# known by now if it was not at the launch
    echo "winpid ${w:--}" >> "$SUPF"
    [ -n "$w" ] && timeout -k 1 3 "$TK" /PID "$w" /T /F > /dev/null 2>&1
    kill -TERM $tree 2>/dev/null
    # (R17b f) native members of its Windows tree that taskkill /T cannot reach any more (their
    # parent gone): each by its own Windows pid
    nat=unknown
    if [ -n "$w" ] && wsnap; then
      walive; nat=$WALIVE
      for x in $nat; do timeout -k 1 3 "$TK" /PID "$x" /T /F > /dev/null 2>&1; done
    fi
    while [ "$SECONDS" -lt "$g" ]; do
      left=; for p in $tree; do kill -0 "$p" 2>/dev/null && left+=" $p"; done
      if [ -n "$nat" ] && [ "$nat" != unknown ]; then if wsnap; then walive; nat=$WALIVE; else nat=unknown; fi; fi
      [ -z "$left" ] && { [ -z "$nat" ] || [ "$nat" = unknown ]; } && break
      sleep 0.2
    done
    left=; wl=; for p in $tree; do kill -0 "$p" 2>/dev/null && { left+=" $p"; x=$(winpid "$p"); [ -n "$x" ] && wl+=" $x"; }; done
    if [ "$nat" = unknown ]; then echo "tree unknown" >> "$SUPF"
    elif [ -n "$nat" ]; then echo "tree $nat" >> "$SUPF"; for x in $nat; do [[ " $wl " == *" $x "* ]] || wl+=" $x"; done
    else echo "tree clear" >> "$SUPF"; fi
    if [ -z "$left" ] && [ -z "${nat#unknown}" ]; then wait "$cp" 2>/dev/null; echo "stopped" >> "$SUPF"; else echo "survivor${left:- -} windows${wl:- unknown}" >> "$SUPF"; fi
    exit 0
  ) &
  SUP=$!; CAPT0=$SECONDS
}
# sup_result: wait for the supervisor (bounded) and read its record: CAPEXIT (rc or empty),
# CAPTO (seconds or empty), CAPEND (stopped / survivor ... / ""), CAPSURV
sup_result() {
  local dl=$1 l
  while [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null && [ "$SECONDS" -lt "$dl" ]; do sleep 0.2; done
  if [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null; then log "capture supervisor did not finish in time (left alone)"; else [ -n "$SUP" ] && wait "$SUP" 2>/dev/null; fi
  SUP=
  CAPEXIT=; CAPTO=; CAPEND=; CAPSURV=; CAPWIN=; CAPSTOP=; CAPTREEUNK=; CAPNATIVE=
  while IFS= read -r l; do
    case "$l" in
    "launch "*|"winpid "*) CAPWIN=${l##* } ;;
    "exit "*) l=${l#exit }; CAPEXIT=${l%% *}; CAPEXT=${l##* } ;;
    "timeout "*) CAPTO=${l#timeout } ;;
    stop) CAPSTOP=1 ;;
    "tree unknown") CAPTREEUNK=1 ;;
    "tree clear") ;;
    "tree "*) CAPNATIVE=${l#tree } ;;
    stopped) CAPEND="exited after the termination request${CAPTREEUNK:+ (its Windows process tree could not be checked)}" ;;
    "survivor "*) CAPSURV=${l#survivor }; CAPEND="still running ${CAP_GRACE}s after the termination request (Windows pid ${CAPWIN}; survivors: ${CAPSURV}): left alone" ;;
    esac
  done < "$SUPF" 2>/dev/null
}
# cap_stop: ask the supervisor to stop the capture now (bounded), then read its record
cap_stop() {
  [ -n "$SUP" ] || return 0
  kill -TERM "$SUP" 2>/dev/null
  sup_result $((SECONDS + CAP_GRACE + 25))	# (R17b f) room for its Windows process queries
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
on_exit() {
  rc=$?
  trap '' HUP INT TERM	# the cleanup itself is not interrupted
  [ -n "$SUP" ] && cap_stop
  if [ "$ARMED" = 1 ]; then
    log "exit with the trial RECOVERY possibly flashed: trying to restore"
    # rc 2 (the phone did not return) and 6 (identity unknown) already mean RECOVERY STILL ARMED
    restore_recovery || { [ "$rc" = 2 ] || [ "$rc" = 6 ] || rc=3; }
    # (R17b) interrupted after the reboot op was launched, and RECOVERY not verified here
    if [ "$ARMED" = 1 ] && [ "$REQ" = 1 ] && [ -n "$STOPSIG" ] && [ "$rc" = 3 ]; then
      log "RECOVERY MAY BE ARMED: this run was interrupted after the trial reboot $NR was launched on boot $BOOT0 and did not restore RECOVERY (exit 3). Run sheet, 'Interrupted after the reboot request': after window 1 has exited, run restore-after-hang.sh once the phone is back on 4.9 with a NEW boot id; while boot $BOOT0 is still up with the request pending, restore-after-hang.sh --reboot-first $NR"
    fi
  fi
  # (R17 S78) a deferred signal is consumed here, after the restore and its verification
  if [ -n "$STOPSIG" ] && [ "$rc" != 2 ] && [ "$rc" != 3 ] && [ "$rc" != 6 ]; then
    [ "$rc" = "$(sigrc)" ] || log "interrupted ($STOPSIG) earlier: exit $(sigrc) (the run itself would have ended with $rc)"
    rc=$(sigrc)
  fi
  ab 20 get-state 2>/dev/null | grep -q device && keep_journal
  cleanup_cap
  exit $rc
}
trap on_exit EXIT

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
BH=$(rtj_hash /dev/block/by-name/BOOT)
[ "$RH" = "$H" ] || { log "RECOVERY readback mismatch $RH"; exit 1; }
log "RECOVERY=$RH BOOT=${BH:-unreadable}"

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
: > "$SUPF"
cap_start
progress "capture-start"
sleep 2
# (R17 S73) the reboot is the phone's own op, admitted under its lock on the boot the trial was
# armed on, and journaled as requested before it is issued. Until a NEW 4.9 boot is confirmed
# (or the request was refused definitely), nothing restores RECOVERY under it.
CRIT=reboot; progress "reboot-start"
NR=$(rtj_nonce "${RID}b")
REQ=1	# from here the reboot op may be launched (a second signal may stop inside rtj_reboot)
rtj_reboot reboot-recovery "$NR" "$BOOT0" write; RRC=$?
[ "$RTJ_LAUNCHED" = 1 ] || REQ=0	# never launched: no reboot can come from it
progress "reboot-done rc=$RRC${RTJ_REQ:+ ($RTJ_REQ)}"
# (R17b) after the request a signal is deferred through the return and the restore
if [ "$RRC" = 0 ]; then CRIT=return; else CRIT=; fi
[ "$RRC" = 0 ] && [ -n "$STOPSIG" ] && log "interrupted ($STOPSIG) during the reboot request, which was issued: following the phone through its reboot and return to restore RECOVERY first (the capture is stopped; a second signal stops at once, RECOVERY MAY BE ARMED)"
refused_reboot() { # $1 why: definite, nothing was or will be issued
  log "TRIAL FAILED: reboot request refused ($1)"
  cap_stop
  log "capture stopped; restoring RECOVERY now"
  restore_recovery || exit 3
  exit 4
}
case $RRC in
0) ;;
1) refused_reboot "rt-op.sh: $RTJ_FAIL" ;;
2) refused_reboot "$RTJ_WHY" ;;
*) if [ "$RTJ_STARTED" = 0 ]; then refused_reboot "not issued: $RTJ_WHY; the restore cancels it (if it starts meanwhile, the restore is fenced: rc 3)"
   else
     log "TRIAL INDETERMINATE: $RTJ_WHY"
     cap_stop
     UNCERTAIN=1
     log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $NR (run sheet)"
     exit 3
   fi ;;
esac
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
  # (R17b e) a reboot command that failed after "requested" is NOT definite: it may have queued
  # the reboot; the request stays open until a new boot
  if [ "$B" = "$BOOT0" ]; then
    rtj_state "$BOOT0" "$NR" && [[ $RTJ_ID == *"last=reboot-cmd"* ]] && log "the phone's reboot command exited non-zero or was killed after the request ($RTJ_ID): the reboot may still happen"
    log "TRIAL INDETERMINATE: the reboot request may have been accepted, but the 4.9 boot $BOOT0 is still there after ${GRACE}s"
    cap_stop
    UNCERTAIN=1
    log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $NR (run sheet)"
    exit 3
  fi
  log "reboot ambiguous: after ${GRACE}s the transport is '$st' and the boot id '${B:-unreadable}'; the capture goes on"
fi
CAPFAIL=
# (R17b) a deferred signal stops the capture now; the phone's return and the restore follow
SDL=$((CAPT0 + SECS + CAP_MARGIN + CAP_GRACE + 40))	# (R17b f) room for its Windows process queries
while [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null && [ "$SECONDS" -lt "$SDL" ] && [ -z "$STOPSIG" ]; do sleep 0.2; done
if [ -n "$STOPSIG" ] && [ -n "$SUP" ] && kill -0 "$SUP" 2>/dev/null; then
  log "interrupted ($STOPSIG): stopping the capture now; RECOVERY is restored after the phone's return"
  progress "capture-stop signal"
  cap_stop
  CRCT=stopped; CAPFAIL="the capture was stopped by the signal ($STOPSIG)"
else
sup_result "$SDL"
if [ -n "$CAPEXIT" ]; then
  CRCT=$CAPEXIT
  log "capture exited after ${CAPEXT}s, before its deadline (${SECS}s + ${CAP_MARGIN}s)"
  [ "$CAPEXIT" = 0 ] || CAPFAIL="capture script exited $CAPEXIT"
  # (R17b f) and its whole Windows process tree must have exited with it
  if [ -n "$CAPTREEUNK" ]; then
    CAPFAIL="${CAPFAIL:+$CAPFAIL; }its Windows process tree could not be checked (no Windows pid, or the process query failed)"
  elif [ -n "$CAPNATIVE" ]; then
    log "capture: native child processes (Windows pids $CAPNATIVE) still running after it exited: terminated by Windows pid; ${CAPEND:-supervisor record incomplete}"
    progress "capture-native $CAPNATIVE"
    CAPFAIL="${CAPFAIL:+$CAPFAIL; }the capture exited with native child processes still running (Windows pids $CAPNATIVE; ${CAPEND:-supervisor record incomplete})"
    isolate
  fi
elif [ -n "$CAPSTOP" ]; then
  # (R17b) the supervisor itself was asked to stop (a TERM that reached it, not its deadline)
  CRCT=stopped
  log "capture stopped by a termination request to its supervisor (not its deadline): ${CAPEND:-supervisor record incomplete}"
  progress "capture-stop request ${CAPEND:-unknown}"
  CAPFAIL="the capture was stopped by a termination request (${CAPEND:-supervisor record incomplete})"
  isolate
else
  CRCT=timeout
  log "capture timed out after ${CAPTO:-?}s (deadline: ${SECS}s + ${CAP_MARGIN}s): requested termination of its process tree"
  progress "capture-timeout ${CAPTO:-?}s"
  log "capture ${CAPEND:-supervisor record incomplete}"
  progress "capture-stop ${CAPEND:-unknown}"
  CAPFAIL="capture timed out after ${CAPTO:-?}s (${CAPEND:-supervisor record incomplete})"
  isolate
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
  UNCERTAIN=1
  log "RECOVERY STILL ARMED: not restored under a reboot that may still happen; only a new boot ends it: restore-after-hang.sh --reboot-first $NR (run sheet)"
  exit 3
fi
case "$K1" in 4.9.*) ;; *) log "RECOVERY STILL ARMED: back on '$K1', not on 4.9"; UNCERTAIN=1; exit 3 ;; esac
[ -n "$CAPFAIL" ] && TRIAL_RC=5
# the restore confirms the reboot (a request of an earlier boot) through rt-op.sh first
restore_recovery || exit 3
log "serial bytes $(stat -c %s "$CAPBIN" 2>/dev/null)"
[ "$TRIAL_RC" = 0 ] || { log "RECOVERY restored, but the trial itself FAILED (rc $TRIAL_RC)"; exit $TRIAL_RC; }

#!/bin/bash
# Mutation check of run-trial-test.sh (round 17, 17b, 18, 18b, 18c): each mutant of run-trial.sh, restore-after-hang.sh,
# rt-journal.sh or rt-op.sh (a safety-relevant line removed or weakened) must make the test fail.
# The unmutated test must pass first. Mutants run JOBS at a time (default 6); (R17b) each stops at
# its first failing check (RT_STOP_AT_FAIL).
# (R18 S110) Each mutant's result is classified: KILLED-ASSERT (a check of the test failed: a
# "FAIL [" line), KILLED-WATCHDOG (the test, run under `timeout MUT_WATCHDOG`, exited 124 or 137;
# timeout sends TERM after MUT_WATCHDOG seconds, default 2400), SURVIVED (the test passed), HARNESS
# (the test ended non-zero without a failed check: an ABORT, a crash, a syntax error). The summary
# counts the first two as killed, but the run passes (exit 0) only if every mutant is KILLED-ASSERT.
# A mutant that does not change its file, or does not parse, is BROKEN (and fails the run as well).
# usage: run-trial-mutants.sh <dir with the scripts and the test> <empty workdir>
#   (MUT_ONLY="<name> ...": prepare and run only those mutants, for a re-check)
#   (MUT_WATCHDOG=<seconds>, 1-86400: the time limit of each mutant's test; the baseline run has none)
# Prints "run-trial-mutants: <killed>/<total> killed"; exit 1 unless all are KILLED-ASSERT.
set -u
MUT_WATCHDOG=${MUT_WATCHDOG-2400}
# whole seconds, 1 to 86400 (leading zeros dropped), checked before any work
if [[ $MUT_WATCHDOG =~ ^0*([0-9]{1,9})$ ]]; then MUT_WATCHDOG=$((10#${BASH_REMATCH[1]})); else MUT_WATCHDOG=0; fi
if [ "$MUT_WATCHDOG" -lt 1 ] || [ "$MUT_WATCHDOG" -gt 86400 ]; then
	echo "MUT_WATCHDOG must be a whole number of seconds from 1 to 86400" >&2
	exit 1
fi
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
JOBS=${JOBS:-6}
FILES="run-trial.sh restore-after-hang.sh rt-journal.sh rt-op.sh run-trial-test.sh capture-launcher.ps1 panic-lib.sh panic-e7.pl panic-score.pl panic-ledger.ps1 odin-ui.ps1"
# (panic r8) MUT_TEST_ENV: extra environment for the baseline and every mutant's test, e.g.
# MUT_TEST_ENV=RT_PANIC_ONLY=1 with MUT_ONLY="<the panic mutants>" (the panic-mode cases only)
MUT_TEST_ENV=${MUT_TEST_ENV:-}
[[ $MUT_TEST_ENV =~ ^([A-Z_]+=[A-Za-z0-9_]*( |$))*$ ]] || { echo "MUT_TEST_ENV must be NAME=value words" >&2; exit 1; }
mkdir -p "$W/baseline"; for f in $FILES; do cp "$SRC/$f" "$W/baseline/"; done
env $MUT_TEST_ENV bash "$W/baseline/run-trial-test.sh" "$W/baseline" "$W/baseline/tw" > "$W/baseline.log" 2>&1 ||
	{ echo "baseline FAILS: $(tail -3 "$W/baseline.log" | tr '\n' ' ')"; exit 1; }
echo "baseline: $(tail -1 "$W/baseline.log")"
: > "$W/list"
mut() { # name file sed-expression: prepared now, run in parallel below
	local name=$1 f=$2 expr=$3 d=$W/$1 g
	[ -n "${MUT_ONLY:-}" ] && ! [[ " $MUT_ONLY " == *" $name "* ]] && return	# MUT_ONLY="<names>": only those
	mkdir -p "$d"
	for g in $FILES; do cp "$SRC/$g" "$d/"; done
	sed "$expr" "$SRC/$f" > "$d/$f"
	if cmp -s "$SRC/$f" "$d/$f"; then echo "BROKEN mutant $name: no change"; echo "$name broken" >> "$W/list"; return; fi
	if ! bash -n "$d/$f" 2>/dev/null; then echo "BROKEN mutant $name: does not parse"; echo "$name broken" >> "$W/list"; return; fi
	echo "$name" >> "$W/list"
}
R=run-trial.sh; H=restore-after-hang.sh; L=rt-journal.sh; O=rt-op.sh; P=panic-lib.sh
# ---- (R18) rt-op.sh: the kernel lock (S83, S86, S89) ----
mut op-no-lock $O 's#^\twhile ! flock -x -n 9 2>/dev/null; do lk_=#\twhile false; do lk_=#'
mut op-lock-no-retry $O 's#\[ "\$lk_" -gt "\${1:-\$TAKEWAIT}" \] && return 1#return 1#'
mut op-lockfile-unchecked $O 's#^lockfile_ok() { .*$#lockfile_ok() { :; }#'
mut op-state-ignores-lock $O 's#^\tif lock 2; then LOCKED=1; else LOCKED=0; fi$#\tLOCKED=1#'
mut op-admin-unlocked $O '/^admin_start() {$/,/^}$/s#^\tlock || .*$#\t:#'
mut op-init-unlocked $O '/^c_init() {$/,/^}$/s#^\tlock || .*$#\t:#'
mut op-boot-before-lock $O 's#^\tlock || { diag "\$NONCE rejected \$OP \$\$ busy"; exit 3; }$#\tcurboot; lock || { diag "$NONCE rejected $OP $$ busy"; exit 3; }#;s#^\tcurboot || { diag "\$NONCE rejected \$OP \$\$ boot-unreadable"; exit 3; }$#\t:#'
# ---- (R18) rt-op.sh: one journal writer (S84) ----
mut op-diag-into-journal $O 's#^diag() { printf .%s\\n. "\$\*" >> "\$DIAG" 2>/dev/null; return 0; }$#diag() { printf "%s\\n" "$*" >> "$J" 2>/dev/null; return 0; }#'
mut op-jput-no-sync $O '/^jput() {$/,/^}$/s#^\tsync || return 1$#\t:#'
mut op-jput-no-readback $O '/^jput() {$/,/^}$/s#^\tcmp -s "\$JREC" "\$JREC.b"$#\ttrue#'
# ---- (R18) rt-op.sh: admission ----
mut op-not-dispatched-ok $O 's#^\t\[ "\$st" = D \] && \[ "\$o0" = "\$OP" \] && \[ "\$b0" = "\$ab" \] || { diag#\ttrue || { diag#'
mut op-admit-ignored $O 's#^\t\[ -z "\$AREASON" \] || fail "\$AREASON"$#\t:#'
mut op-open-op-ok $O 's#^\t\tS) AREASON=open-op; return 0 ;;$#\t\tS) ;;#'
mut op-unconfirmed-ok $O 's#\[ "\$xb" = "\$a_b" \] || { AREASON=unconfirmed-reboot; return 0; }#:#'
mut op-pending-admits-all $O 's#\[ "\$a_op" = reboot-system \] || { AREASON=reboot-pending; return 0; } ;;#: ;;#'
mut op-not-superseded $O 's#\[ "\$aseen" = 1 \] && { AREASON=superseded; return 0; }#:#'
mut op-no-conflict $O 's#\*) AREASON=conflict; return 0 ;; esac; fi#*) ;; esac; fi#'
mut op-unresolved-admits-flash $O 's#^\t\[ "\$UNRES" = 1 \] && case "\$a_op" in flash|reboot-recovery) AREASON=unresolved ;; esac$#\t:#'
# ---- (R18) rt-op.sh: the bytes written (S82, S88, S90) ----
mut op-restore-any-source $O 's#\[ "\$OP" = flash \] || \[ "\$want" = "\$ORIG" \] || fail not-original#:#'
mut op-no-source-check $O 's#hashof "\$PD/img" && \[ "\$HO" = "\$want" \] || pfail source-sha#:#'
mut op-dd-from-source $O 's#dd if="\$PD/img" of=#dd if="$src" of=#'
mut op-start-unchecked $O 's#jput "\$NONCE start \$OP \$\$ \$CB \$want \$cancels" || { rm -rf "\$PD"; exit 4; }#jput "$NONCE start $OP $$ $CB $want $cancels"#'
mut op-failed-dd-resolved $O 's#conv=fsync 2>/dev/null || unres dd#conv=fsync 2>/dev/null || fail dd#'
mut op-sync-ignored $O 's#^\t\tsync || unres sync$#\t\tsync#'
mut op-readback-status-ignored $O 's#^\t\tslothash || unres readback-unreadable$#\t\tslothash#'
mut op-no-request-line $O 's#^\t\tjput "\$NONCE requested \$OP \$CB" || exit 4#\t\t:#'
mut op-reboot-cmd-fail-closes $O 's#\[ "\$rc" = 0 \] || diag "\$NONCE rejected \$OP \$\$ reboot-cmd"#[ "$rc" = 0 ] || fail reboot-cmd#'
mut op-withdraw-started $O 's#\[ "\$st" = D \] && \[ "\$b" = "\$CB" \] || { echo "refused: \$NONCE is not a dispatch#true || { echo "refused: $NONCE is not a dispatch#'
mut op-stale-boot-ok $O 's#^\t\[ "\$ab" = "\$CB" \] || fail stale-boot$#\t:#'
# ---- (R18) rt-op.sh: the byte-exact validator (S85, S87) ----
mut v-nul-ok $O 's#^\tcmp -s "\$SNAP.z" "\$SNAP" || {#\ttrue || {#'
mut v-lastbyte-ok $O 's#^\tcmp -s "\$SNAP.l" "\$SNAP.n" || {#\ttrue || {#'
mut v-marker-unchecked $O 's#\[ -e "\$M" \] || { JERR="the journal has no init marker"; return 1; }#:#'
mut v-pid0-ok $O 's#^is_pid() { case "\$1" in .*0\*|#is_pid() { case "$1" in "")  return 1 ;; X|#'
mut v-initreuse-ok $O 's#eval "S_\$id=I"; ALLIDS=" \$id"#ALLIDS=" $id"#'
mut v-done-any-boot $O 's# && \[ "\$4" = "\$h0" \] && \[ "\$b0" = "\$LB" \] || { bad="line \$n: bad done"# \&\& [ "$4" = "$h0" ] || { bad="line $n: bad done"#'
mut v-cancels-unchecked $O 's#\[ "\$7" = "\$wcx" \] || {#true || {#'
mut v-start-unadmitted $O 's#\[ -z "\$AREASON" \] || { bad=#true || { bad=#'
mut v-failed-after-start-ok $O 's#failed) \[ "\$\#" = 4 \] && \[ "\$st" = D \]#failed) [ "$\#" = 4 ] \&\& [ -n "$st" ]#'
mut v-verified-anytime $O 's#^\t\t\t\[ "\$UNRES" = 1 \] || { bad="line \$n: verified while the slot was not unresolved"; break; }$#\t\t\t:#'
mut v-unresolved-forgotten $O 's#eval "S_\$id=U; V_\$id=unresolved; X_\$id=\$4"; UNRES=1; UNRESBY=\$id#eval "S_$id=X; V_$id=unresolved; X_$id=$4"#'
mut v-abandoned-resolves $O 's#flash|restore) eval "S_\$id=U; V_\$id=abandoned; X_\$id=\$4"; UNRES=1; UNRESBY=\$id ;;#flash|restore) eval "S_$id=X; V_$id=abandoned; X_$id=$4" ;;#'
mut v-unknown-verb-ok $O 's#\*) bad="line \$n: unknown verb"; break ;;#*) ;;#'
mut v-sameboot-confirm-ok $O 's# && \[ "\$4" != "\$b0" \] || { bad="line \$n: bad confirm"# || { bad="line $n: bad confirm"#'
mut v-boot-back-ok $O 's#\*" \$1 "\*) return 1 ;;#*" $1 "*) return 0 ;;#'
mut v-missing-is-uninitialized $O 's#if \[ -e "\$M" \]; then JERR="the journal is missing#if false; then JERR="the journal is missing#'
mut v-id-reuse-ok $O 's# && is_boot "\$4" && \[ -z "\$st" \] || { bad="line \$n: bad dispatch"# \&\& is_boot "$4" || { bad="line $n: bad dispatch"#'
mut v-start-without-dispatch $O 's#start) \[ "\$\#" = 7 \] && \[ "\$st" = D \] && #start) [ "$\#" = 7 ] \&\& #'
mut v-current-boot-earlier-ok $O 's#\[ "\$cb" = "\$LB" \] || { JERR="the current boot appears before a later boot"; return 1; }#:#'
mut v-dispatch-not-open $O 's#D) \[ "\$b" = "\$cb" \] && { jq=1;#D) false \&\& { jq=1;#'
mut v-scan-state-kept $O 's#^\tfor id in \$ALLIDS; do unset .*$#\t:#'
# ---- (R18) rt-op.sh: verify ----
mut op-verify-not-clear-ok $O 's#case "\$JSTATE" in clear|unresolved) ;; \*)#case "$JSTATE" in *) ;; clear)#'
mut op-verify-no-compare $O 's#^\tif \[ "\$JSTATE" = clear \] && \[ "\$got" = "\$want" \]; then echo ok; end 0; fi$#\techo ok; end 0#'
mut op-verify-gen-constant $O 's#JOK=1; JGEN="\$n \$jl"#JOK=1; JGEN=1#'
mut op-verify-read-unlocked $O 's#^\tslothash || { echo "refused: RECOVERY could not be read"; end 3; }$#\tflock -u 9; slothash || { echo "refused: RECOVERY could not be read"; end 3; }#'
mut op-verify-resolves-without-id $O 's#\[ "\$want" = "\$ORIG" \] && \[ -n "\$NONCE" \] || { echo "refused: the slot is unresolved#true || { echo "refused: the slot is unresolved#'
# ---- rt-journal.sh ----
mut hash-rc-ignored $L '/^\trtj_adb 60 shell "su -c .sha256sum/s# || return 1$##'
mut own-readback-skipped $L 's#^\t\t\t\trtj_verify "\$cb" "\$RTJ_SHA"; vr=\$?$#\t\t\t\tvr=0#'
mut dispatch-failure-ignored $L '/rtj_admin dispatch "\$id" "\$op" "\$cb" ||/s#|| {.*$#|| true#'
mut write-mode-allows-dispatch $L 's#^\t\t\t\[ "\$mode" = restore \] || \[ "\$mode" = reboot-system \] && return 0$#\t\t\treturn 0#'
mut pending-allows-all $L 's#^\t\t\t\[ "\$mode" = reboot-system \] && return 0$#\t\t\treturn 0#'
mut final-not-clear $L 's#^rtj_final() { rtj_verify "\$1" "\$RTJ_RESTORE" fin; }$#rtj_final() { RTJ_HASH=$(rtj_recovery_sha); [ "$RTJ_HASH" = "$RTJ_RESTORE" ]; }#'
mut lib-final-unfenced $L 's#^rtj_final() { rtj_verify "\$1" "\$RTJ_RESTORE" fin; }$#rtj_final() { RTJ_HASH=; rtj_state "$1" \&\& [ "$RTJ_STATE" = clear ] \&\& RTJ_HASH=$(rtj_recovery_sha) \&\& [ "$RTJ_HASH" = "$RTJ_RESTORE" ]; }#'
mut lib-final-no-resolve $L 's#^rtj_final() { rtj_verify "\$1" "\$RTJ_RESTORE" fin; }$#rtj_final() { rtj_verify "$1" "$RTJ_RESTORE"; }#'
mut lib-no-gen-compare $L 's#^\t\tif \[ "\$g1" != "\$RTJ_VGEN" \]; then#\t\tif false; then#'
mut lib-no-second-check $L '/^\t\trtj_hashv "\$RTJ_SLOT"; rh=\$RTJ_HV$/{n;d}'
mut lib-no-own-read $L 's#^\t\t\[ "\$rh" = "\$want" \] || {.*$#\t\t:#'
mut lib-unverified-uncertain $L 's#^\t\t\t\t\[ "\$vr" = 1 \] && { RTJ_FAIL=unverified; return 1; }$#\t\t\t\t:#'
mut lib-ignores-rejected-dispatch $L 's#^\t\t\tdispatched) _rtj_refused "\$op" "\$id" "\$cb" "\$src \$sha" "\$rest" && return 1 ;;$#\t\t\tdispatched) ;;#'
mut lib-ignores-rejected-reboot $L 's#^\t\t\tdispatched) _rtj_refused "\$op" "\$id" "\$cb" "\$xa" "\$rest" && return 1 ;;$#\t\t\tdispatched) ;;#'
mut lib-no-relaunch $L 's#if \[ "\${_RTJ_RL:-0}" -lt "\$RTJ_RELAUNCH" \]; then#if false; then#'
mut lib-no-withdraw $L 's#^\trtj_admin withdraw "\$id" "\$cb" || return 1$#\ttrue || return 1#'
mut lib-admin-short $L 's#^RTJ_ADMINWAIT=\${RTJ_ADMINWAIT:-200}$#RTJ_ADMINWAIT=${RTJ_ADMINWAIT:-5}#'
# (R18 S104) the readiness deadline in every state; a signal after the dispatch launches nothing;
# adb calls waited for interruptibly
mut lib-ready-deadline-running-only $L 's#^\t\t\[ "\$it" -gt 0 \] && \[ "\$SECONDS" -ge "\$dl" \] && {#\t\tfalse \&\& {#'
mut lib-launch-after-signal $L 's#^\t_rtj_stopped "after the dispatch of \$id \$op, before its launch (the dispatch stays open: a restore cancels it)" && return 2$#\t:#'
mut lib-adb-foreground $L 's#^\ttimeout -k "\$k" "\$t" "\$A" \${RTJ_S:+-s "\$RTJ_S"} "\$@" 7>&- & p=\$!$#\ttimeout -k "$k" "$t" "$A" ${RTJ_S:+-s "$RTJ_S"} "$@" 7>\&-; return $?#'
# (R18 A) the owner lock: an inherited ownership needs the owner's token AND its held lock
mut own-inherited-token-unchecked $L 's#^\t\t_rtj_token_ok || return 1$#\t\t:#'
mut own-lock-unchecked $L 's#^\t\t_rtj_lockprobe 2>/dev/null; \[ "\$?" = 1 \] || return 1\t.*$#\t\t:#'
mut own-keeper-no-lock $L 's#^flock(\$f, LOCK_EX | LOCK_NB) or exit 1;$#1;#'
mut own-no-retry $L 's#^\t_rtj_tmp; dl=\$((SECONDS + 4))$#\t_rtj_tmp; dl=$SECONDS#'
# (R18 C) the final verdict is the fenced verification
mut verdict-unfenced $L 's#^\tif \[ -z "\$why" \] && rtj_final "\$cb"; then#\tif [ -z "$why" ] \&\& rtj_hashv "$RTJ_SLOT" \&\& [ "$RTJ_HV" = "$RTJ_RESTORE" ]; then RTJ_HASH=$RTJ_HV;#'
mut rt-preflight-unfenced $R 's#^rtj_verify "\$BOOT0" "\$RESTORE" "\${RID}v" || {#[ "$(rtj_recovery_sha)" = "$RESTORE" ] || {#'
mut rah-status-unfenced $H 's#^  if \[ "\$RTJ_STATE" = clear \] && rtj_verify "\$CB" "\$RESTORE"; then$#  if [ "$RTJ_STATE" = clear ] \&\& [ "$(rtj_recovery_sha)" = "$RESTORE" ]; then#'
mut rah-status-trusts-journal $H 's#^  if \[ "\$RTJ_STATE" = clear \] && rtj_verify "\$CB" "\$RESTORE"; then$#  if [ "$RTJ_STATE" = clear ]; then#'
# ---- run-trial.sh: signals ----
mut no-deferral $R 's#^  if \[ -n "\$CRIT" \] || \[ "\$ONEXIT" = 1 \]; then$#  if false; then#'
mut hup-not-trapped $R "s#^trap 'on_sig HUP' HUP\$#:#"
mut no-stop-after-flash $R '/^\[ "\$FRC" = 1 \] && {/,/^stop_if_asked$/s/^stop_if_asked$/:/'
# (R17b, R18 S103) after the reboot handoff: the return path; a second signal stops at once (sticky
# through the restore and the exit), no restore and no waiting after it
mut sig-no-return-deferral $R 's#^0|4) CRIT=return$#0|4) CRIT=#'
mut sig-capture-not-stopped $R 's#^if \[ -n "\$STOPSIG" \] && \[ -n "\$SUP" \] && kill -0 "\$SUP" 2>/dev/null; then$#if false; then#'
mut sig-req-not-recorded $R 's#^REQ=1\t#REQ=0\t#'
mut sig-not-sticky $R 's#^  \[ -n "\$STOPSIG" \] && escalate "\$1"$#  [ -n "$STOPSIG" ] \&\& [ "$CRIT" = return ] \&\& escalate "$1"#'
mut sig-escalate-goes-on $R '/^escalate() {$/,/^}$/s#^  exit 3$#  return#'
mut sig-exit-trap-restores $R 's#^  \[ "\$ESC" = 1 \] && exit 3\t.*$#  :#'
mut sig-not-consumed $R 's#^    elif \[ -n "\$STOPSIG" \]; then$#    elif false; then#'
# (R18) a message of a signal handler during a redirected adb call reaches the terminal
mut log-not-saved-stdout $R 's#else echo "\[\$(date +%H:%M:%S)\] \$\*" >&5; fi; }#else echo "[$(date +%H:%M:%S)] $*"; fi; }#'
# ---- run-trial.sh: (R18 A, C) the owner, the final verdict after every cleanup ----
mut rt-no-owner $R 's#^rtj_own run-trial || {#true || {#'
mut rt-no-verdict $R 's#^  if \[ "\$VERDICT" = 1 \]; then$#  if false; then#'
mut rt-verdict-rc-ignored $R 's#^    if \[ "\$vr" != 0 \]; then$#    if false; then#'
mut rt-verdict-printed-early $R 's#LOGF=\$vf rtj_verdict#rtj_verdict#g'
mut rt-cleanup-after-verdict $R 's#^    \[ "\$PUSHED" = 1 \] && \[ "\$ARMED" = 0 \] && ab 30 shell .*$#    :#;s#^    cat "\$vf" >&5$#    ab 30 shell "su -c '"'"'rm -f /data/local/tmp/trial-recovery.img'"'"'" > /dev/null 2>\&1; cat "$vf" >\&5#'
# ---- run-trial.sh: the reboot, the return, launch evidence ----
mut gone-on-first-none $R 's#\[ "\$nones" -ge 3 \] && { gone=1; break; }#[ "$nones" -ge 1 ] \&\& { gone=1; break; }#'
mut offline-is-none $R 's#^    \*offline\*) echo offline ;;$#    *offline*) echo none ;;#'
mut flash-not-started-uncertain $R 's#^\*) if \[ "\$RTJ_STARTED" = 1 \]; then UNCERTAIN=1;#*) if true; then UNCERTAIN=1;#'
mut boot0-unchecked $R 's#^\[\[ \$BOOT0 =~ \$BOOTID_RE \]\] || {#true || {#'
mut bytes0-ok $R 's#^  elif \[ "\${BASH_REMATCH\[1\]}" = 0 \]; then$#  elif false; then#'
mut probe-unchecked $R 's#^    if \[\[ \$CLINE != \*"probeSent=True"\* \]\]; then$#    if false; then#'
mut container-record-unchecked $R 's#^    elif ! grep -aqE "crownlte-diag: ROMRAM container outer_pid=\[0-9\]+ started" "\$CAPBIN" 2>/dev/null; then$#    elif false; then#'
mut capture-rc-ignored $R 's#^  elif \[ "\$CAPEXIT" != 0 \]; then CAPFAIL=#  elif false; then CAPFAIL=#'
mut journal-not-checked $R 's#^rtj_ready "\$BOOT0" || {#true || {#'
mut no-archive $R 's#^  \[ -e "\$D/\$f" \] && OLD="\$OLD \$f"$#  :#'
mut serial-not-pinned $R 's#^export ANDROID_SERIAL=\${ANDROID_SERIAL:-PHONE_SERIAL}$#:#'
# (R18 S102) a reboot op not started within the wait: withdrawn under the phone's lock before rc 4
mut reboot-never-refused $R 's#^   if \[ "\$RTJ_FAIL" = withdrawn \]; then refused_reboot "\$RTJ_WHY"; else refused_reboot "rt-op.sh: \$RTJ_FAIL"; fi ;;$#   exit 3 ;;#'
# ---- run-trial.sh: the capture supervisor (S76, R18 S105, S106: the job launcher) ----
mut sup-no-deadline $R 's#^    while kill -0 "\$cp" 2>/dev/null && \[ "\$SECONDS" -lt "\$dl" \] && \[ "\$stop" = 0 \]; do readpid; spawnwin; sleep 0.2; done$#    while kill -0 "$cp" 2>/dev/null \&\& [ "$stop" = 0 ]; do readpid; spawnwin; sleep 0.2; done#'
mut sup-deadline-wrong $R 's#dl=\$((t0 + SECS + CAP_MARGIN))#dl=$((t0 + 2 * SECS + CAP_MARGIN))#'
mut sup-margin-60 $R 's#^CAP_MARGIN=15\t#CAP_MARGIN=60\t#'
mut sup-grace-30 $R 's#^CAP_GRACE=5\t#CAP_GRACE=30\t#'
mut sup-no-stopfile $R 's#^    : > "\$CAPSTOPF"$#    :#'
mut sup-no-taskkill $R 's#^      timeout -k 1 3 "\$TK" /PID "\$tgt" /F > /dev/null 2>&1$#      :#'
mut sup-taskkill-tree $R 's#"\$TK" /PID "\$tgt" /F#"$TK" /PID "$tgt" /T /F#'
mut sup-taskkill-unguarded $R 's#^      \[ -n "\$cur" \] && \[ "\$cur" = "\$swp" \] && { \[ -z "\$lp" \] || \[ "\$lp" = "\$cur" \]; } && tgt=\$cur$#      tgt=${lp:-$cur}#'
mut sup-taskkill-dead $R 's#^    if kill -0 "\$cp" 2>/dev/null && \[ -n "\$tgt" \]; then$#    if [ -n "$tgt" ]; then#'
mut sup-taskkill-needs-report $R 's#&& { \[ -z "\$lp" \] || \[ "\$lp" = "\$cur" \]; } && tgt=\$cur$#\&\& [ "$lp" = "$cur" ] \&\& tgt=$cur#'
mut sup-launcher-pid-ignored $R 's#then lp=\$a; job=\$b; echo "launcher#then lp=; job=$b; echo "launcher#'
mut sup-tree-unchecked $R 's#^  \[ "\$CAPTREE" = job-closed \] || CAPFAIL=#  true || CAPFAIL=#'
mut sup-nojob-ok $R 's#^  if \[ "\$CAPEXIT" = 97 \]; then CAPFAIL=#  if false; then CAPFAIL=#'
mut sup-no-isolation $R 's#^  \[ -n "\$CAPSURV" \] || return 0$#  return 0#'
mut octal $R 's|SECS=\$((10#\$SECS))|SECS=$(($SECS))|'
# (R18 B) the launcher: pinned, a private copy executed
mut launcher-unpinned $R 's#^\[ "\$(sha256sum < "\$LAUNCHX" | cut -c1-64)" = "\$LAUNCHER_SHA" \] || {#true || {#'
mut launcher-not-private $R 's#-File "\$(\$CYG -w "\$LAUNCHX")"#-File "$($CYG -w "$TOOLS/capture-launcher.ps1")"#'
# ---- run-trial.sh: the digests (S79) ----
mut cap-not-private $R 's#-Script "\$(\$CYG -w "\$CAPX")"#-Script "$($CYG -w "$CAP")"#'
mut cap-digest-unchecked $R 's#^  \[ "\$CAPH" = "\$EXPC" \] || {#  true || {#'
mut exp-img-unchecked $R 's#^  \[ "\$H" = "\$EXPH" \] || {#  true || {#'
mut exp-conflict-ignored $R 's#^\[ -n "\$EI" \] && \[ -n "\$EE" \] && \[ "\$EI" != "\$EE" \] && {.*$#:#'
mut exp-format-unchecked $R 's#^  \[\[ \$EXPH =~ \^\[0-9a-f\]{64}\$ \]\] || {#  true || {#'
mut exp-not-lowercased $R 's#^EI=\${4:-}; EI=\${EI,,}; #EI=${4:-}; #'
mut staged-unchecked $R 's#^\[ "\$PH" = "\$H" \] || {#true || {#'
# ---- (R18b, Sol R13-D) the device side ----
mut op-jput-no-fsync $O '/^jput() {$/,/^}$/s#^\tfsync "\$J" || return 1$#\t:#'
mut op-jput-line-compare $O '/^jput() {$/,/^}$/s#^\tcmp -s "\$JREC" "\$JREC.b"$#\tjl=$(tail -n 1 "$J"); [ "$jl" = "$1" ]#'
mut v-fwd-no-unresolve $O 's#^fwd() { \(.*\); bootmoved "\$1"; }$#fwd() { \1; }#'
mut v-cb-no-unresolve $O 's#;; \*) bootmoved "\$cb" ;; esac$#;; esac#'
mut op-no-flushbufs $O 's#^\t\tblockdev --flushbufs "\$T" 2>/dev/null || unres flushbufs\t.*$#\t\t:#'
mut op-verify-no-flushbufs $O 's#^\tblockdev --flushbufs "\$T" 2>/dev/null || { echo "refused: RECOVERY.s cache could not be dropped"; end 3; }$#\t:#'
mut op-no-launched $O 's#^\t\t\tdiag "\$NONCE launched \$OP \$\$"\t.*$#\t\t\t:#'
mut op-no-launched-quick $O 's#^\t\t\t\*) diag "\$NONCE launched \$OP \$\$"; #\t\t\t*) #'
mut op-lockid-unchecked $O 's#^\tlockid_ok || { LKWHY=lock-replaced; return 1; }$#\t:#'
mut v-marker-content-unchecked $O 's#^\tmarker_id || { JERR=#\ttrue || { JERR=#'
mut v-marker-type-unchecked $O 's#^\t\[ -f "\$M" \] && \[ ! -L "\$M" \] || { JERR="the init marker is not a regular file"; return 1; }$#\t:#'
mut v-failed-newboot-ok $O 's#^\t\t\t\[ "\$b0" = "\$LB" \] || \[ "\$4" = stale-boot \] || { bad=#\t\t\ttrue || { bad=#'
mut op-fail-status-ignored $O 's#^\tfail() { jput "\$NONCE failed \$OP \$1" || { diag "\$NONCE rejected \$OP \$\$ journal-failed"; exit 4; }; exit 3; }#\tfail() { jput "$NONCE failed $OP $1"; exit 3; }#'
mut lib-requested-without-launch $L 's#^\t\t\t\t\[\[ " \$rest " == \*" launched "\* \]\] && { RTJ_REQ=launched; return 4; } ;;$#\t\t\t\tRTJ_REQ=launched; return 4 ;;#'
mut lib-boot-unreadable-changed $L 's#^\t\[\[ \$b =~ \$RTJ_BOOTID_RE \]\] || { RTJ_ERR="the phone.s boot id is unreadable"; return 1; }\t.*$#\t:#'
mut lib-no-late-withdraw $L 's#^\t_rtj_withdraw_late "\$op" "\$id" "\$cb"$#\treturn 3#'
mut lib-seen-early $L 's#^\trtj_admin withdraw "\$id" "\$cb" || return 1$#\t_RTJ_SEEN=$n; rtj_admin withdraw "$id" "$cb" || return 1#'
mut lib-unresolved-ignored $L 's#^\(\t\t\t\tRTJ_WHY="\$id \$op ended without proof.*\); return 1 ;;$#\1 ;;#'
mut lib-launch-status $L 's#>/dev/null 2>&1 || :; return 0; }$#>/dev/null 2>\&1; }#'
# ---- (R18b, Sol R13-P) the PC side ----
mut own-pipe-unchecked $L 's#^\t\t{ : >&7; } 2>/dev/null || return 1\t.*$#\t\t:#'
mut own-keeper-no-eof $L 's#^my \$b; while (sysread(STDIN, \$b, 4096)) {}$#sleep 600;#'
mut own-not-rechecked $L 's#^\t_rtj_lockprobe 2>/dev/null; rc=\$?$#\treturn 0#'
mut lib-verify-rc-ignored $L 's#^\tok) \[ "\$RTJ_RC" = 0 \] && \[ "\$st" = clear \]#\tok) [ "$st" = clear ]#'
mut lib-no-deadline-cap $L 's#^\t\tif \[ "\$r" -lt \$((t + k)) \]; then \[ "\$r" -lt 4 \] && k=1; t=\$((r - k)); fi$#\t\t:#'
mut lib-deadline-grace-outside $L 's#^\t\tif \[ "\$r" -lt \$((t + k)) \]; then \[ "\$r" -lt 4 \] && k=1; t=\$((r - k)); fi$#\t\t[ "$r" -lt "$t" ] \&\& t=$r#'
mut lib-inner-verdict-off $L 's#^\t\tif \[ "\${RTJ_INHERITED:-0}" = 1 \]; then log "check before handing back: RECOVERY verified#\t\tif false; then log "check before handing back: RECOVERY verified#'
mut rt-no-kill-adb $R 's#^  rtj_kill_adb\t\# (R18b P5) no adb client acts after this exit$#  :#'
mut rt-rc3-kept $R 's#^      rc=1$#      :#'
mut rt-no-updater-check $R 's#^rtj_no_updater || { log "refused: \$RTJ_WHY"; exit 1; }$#:#'
mut sup-grace-pid-ignored $R 's#; while kill -0 "\$cp" 2>/dev/null && \[ "\$SECONDS" -lt "\$g" \]; do readpid; sleep 0.2; done$#; while kill -0 "$cp" 2>/dev/null \&\& [ "$SECONDS" -lt "$g" ]; do sleep 0.2; done#;s#^    readpid$#    :#'
mut rah-no-updater-check $H 's#^if ! rtj_no_updater; then$#if false; then#'
# ---- restore-after-hang.sh ----
# (R18 A, C, S104, S108) the owner lock, the final verdict (also after --init-journal), the handoff
mut rah-no-owner $H 's#^rtj_own restore-after-hang || {#true || {#'
mut rah-no-verdict $H 's#^  if \[ "\$VERDICT" = 1 \]; then$#  if false; then#'
mut rah-init-no-verdict $H 's#^  OK=1; exit 0\t\# the final verdict (fenced) follows$#  trap - EXIT; exit 0#'
mut rah-ok-ignored $H 's#{ \[ "\$vr" = 0 \] && \[ "\$OK" = 1 \] && \[ -z "\$STOPSIG" \]; } && exit 0#[ "$vr" = 0 ] \&\& exit 0#'
mut rah-no-handoff $H 's#^  HANDOFF="the normal reboot .*$#  HANDOFF=#'
mut rah-not-pinned $H 's#^RTJ_S=PHONE_SERIAL$#RTJ_S=#'
mut rah-no-wait-bound $H 's#^  \[ "\$up" = 1 \] || {#  true || {#'
mut rah-accepts-any-id $H 's#grep -q "\^\$ACCEPT \[a-z-\]\* unfinished " <<< "\$RTJ_ITEMS" || {#true || {#'
mut rah-reboot-any-id $H 's#grep -q "\^\$REBOOT \[a-z-\]\* reboot-pending " <<< "\$RTJ_ITEMS" || {#true || {#'
mut rah-reboot-no-new-boot $H 's#\[ -n "\$b" \] && \[ "\$b" != "\$OLD" \] && { new=1; break; }#{ new=1; break; }#'
mut rah-status-ignores-journal $H 's#^  if \[ "\$RTJ_STATE" = clear \] && rtj_verify "\$CB" "\$RESTORE"; then$#  if [ "$(rtj_recovery_sha)" = "$RESTORE" ]; then#'
mut rah-init-over-armed $H 's#^  \[ "\$RH" = "\$RESTORE" \] || { log "refused: RECOVERY is not the normal image#  true || { log "refused: RECOVERY is not the normal image#'
mut rah-accepts-pending $H 's#^  reboot-pending) log "RECOVERY STILL ARMED: reboot \$RTJ_WID is requested on this boot: it cannot be accepted.*$#  reboot-pending) ;;#'
# ---- (R18c, Sol R14-D/R14-P) ----
mut op-init-no-lockid $O 's#^\tlockid_ok || { echo "refused: the lock file was replaced while init held it (run it again)"; end 3; }$#\t:#'
mut op-init-not-exclusive $O 's#^\t( set -C; { printf#\t( { printf#'
mut op-init-marker-not-exclusive $O 's#^\t( set -C; printf .lock %s\\n. "\$fdid" > "\$M" )#\t( printf "lock %s\\n" "$fdid" > "$M" )#'
mut op-init-no-final-lockid $O 's#^\tlockid_ok || { echo "init failed: the lock file was replaced during init (manual repair: run sheet)"; end 4; }$#\t:#'
mut op-reboot-no-cmd-check $O 's#^\t\trbp=\$(command -v "\$RB" 2>/dev/null) && \[ -f "\$rbp" \] && \[ -x "\$rbp" \] || fail no-reboot-cmd$#\t\t:#'
mut op-reboot-exec-launched $O 's#^\t\t\t126|127) diag "\$NONCE rejected \$OP \$\$ reboot-cmd-exec"; i=\$HOLD ;;#\t\t\t126|127) diag "$NONCE launched $OP $$"; i=$HOLD ;;#'
mut op-slot-cached-read $O 's#dd if="\$T" iflag=direct bs=1048576#dd if="$T" bs=1048576#'
mut op-marker-full-id $O 's#\[ "\$mark_ino" = "\${fdid\#\#\*:}" \]#[ "$mid" = "$fdid" ]#'
mut op-marker-id-unchecked $O 's#marker_id && \[ "\$mark_ino" = "\${fdid\#\#\*:}" \]#marker_id#'
mut lib-kill-no-reap $L 's#^\tfor ((i = 0; i < (\${RTJ_ADBK:-2} + 2) \* 10; i++)); do kill -0 "\$p" 2>/dev/null || break; sleep 0.1; done$#\treturn 0#'
mut lib-adb-holds-fd7 $L 's#"\$@" 7>&- & p=\$!$#"$@" \& p=$!#'
mut own-current-token-unchecked $L 's#^\t\[ "\$rc" = 1 \] && _rtj_token_ok && return 0$#\t[ "$rc" = 1 ] \&\& return 0#'
mut own-probe-error-ok $L 's#^\t\[ "\$rc" = 1 \] && _rtj_token_ok && return 0$#\t[ "$rc" != 0 ] \&\& _rtj_token_ok \&\& return 0#'
mut own-keeper-no-token $L 's#^my \$record = "\$tok\\n"; .*exit 3;$#1;#'
mut lib-reboot-exec-ignored $L 's#^\t\t\t\t\[\[ " \$rest " == \*" last=reboot-cmd-exec "\* \]\] && {.*$#\t\t\t\t:#'
mut lib-verdict-not-final $L 's#^\t\ttrap .. HUP INT TERM\t\# (R18c PB2) decided: from here.*$#\t\t:#'
mut rt-own-not-deferred $R 's#^CRIT="the owner step"$#CRIT=#'
mut rah-own-not-deferred $H 's#^CRIT="the owner step"$#CRIT=#'
mut rah-exit-no-kill $H 's#^  rtj_kill_adb\t\# (R18c PS1) the call in flight is ended and reaped first$#  :#'
mut rah-updater-after-push $H 's#^if ! rtj_no_updater; then$#if false; then#'

# ---- (R18d) ----
mut op-marker-legacy-format $O '/^marker_id() {$/,/^}$/c\marker_id() { read -r _ mid < "$M"; mark_ino=${mid##*:}; [ -n "$mid" ]; }'
mut op-header-promises-durability $O 's/nothing is proven durable/the flush proves the journal is durable/'
mut op-init-write-is-contention $O 's#echo "init failed: the journal could not be written (a lone journal: manual repair)"; end 4#echo "refused: the journal appeared meanwhile (another init)"; end 3#'
mut lib-reports-exec-failure $L 's#launch failed or helper exited 126/127#restart command could not be executed#'
mut lib-launch-is-boot $L 's#RTJ_REQ=launched; return 4#RTJ_REQ=launched; return 0#'
mut lib-probe-io-is-contention $L 's#exit((\$! == EAGAIN || \$! == EWOULDBLOCK) ? 1 : 2);#exit 1;#'
mut own-unpublished-token-ok $L 's#^\t_rtj_lockprobe "\$RTJ_OWNER_LOCK.owner" 2>/dev/null; \[ "\$?" = 1 \] || return 1$#\t:#'
mut rah-contention-verdict $H 's#^    if \[ "\$RTJ_OWNED" != 1 \]; then$#    if false; then#'
mut lib-cancel-clears-pid-early $L 's#^\tlocal p=\${RTJ_ADBPID:-} i$#\tlocal p=${RTJ_ADBPID:-} i; RTJ_ADBPID=#'
mut lib-deadline-no-margin $L 's#RTJ_DEADLINE - SECONDS - 1#RTJ_DEADLINE - SECONDS#'
mut sup-stop-winpid-is-start $R 's#^      cur=\$(cat "\$PR/\$cp/winpid" 2>/dev/null)$#      cur=$(cat "$PR/$cp/winpid" 2>/dev/null); [ -n "$swp" ] || swp=$cur#'
mut sup-grace-winpid-is-start $R 's#^\(    g=.*; do readpid;\) sleep 0.2; done$#\1 spawnwin; sleep 0.2; done#'
mut rah-preflight-exit-verifies $H 's#^    if \[ "\$PREFLIGHT" != passed \]; then rtj_cleanup; exit 3; fi$#    :#'
# ---- (R18e) ----
mut lib-owner-token-read-once $L 's#^\t.*	\# confirm after the probe$#\treturn 0#'
mut lib-no-final-fence $L 's#if \[ -z "\$why" \] && rtj_final "\$cb"; then#if [ -z "$why" ] \&\& false; then#'
mut op-unscoped-readback-header $O 's/^# The dispatched and start records are read back before the slot write\.$/# Every record is read back before the slot write./'
# ---- (R18f) ----
mut rt-return-from-capture $R 's#^\[ "\$RDL" -le "\$DL" \] || DL=\$RDL$#:#'
mut rt-return-from-capture-start $R 's#^RDL=\$((REQ_T0 + SECS#RDL=$((CAPT0 + SECS#'
# ---- (panic r8) rt-op.sh: the slot check, the E7 boundary, verify's boot line ----
mut op-panic-no-slot-check $O 's#^\t\t\t\[ "\$hr" = "\$wantr" \] \&\& \[ "\$hb" = "\$wantb" \] || fail slot-check$#\t\t\t:#'
mut op-panic-boot-not-compared $O 's#\[ "\$hr" = "\$wantr" \] \&\& \[ "\$hb" = "\$wantb" \] || fail slot-check#[ "$hr" = "$wantr" ] || fail slot-check#'
mut op-panic-boot-cached $O 's#^bootslothash() { HO=; ho=\$(dd if="\$TB" iflag=direct#bootslothash() { HO=; ho=$(dd if="$TB"#'
mut op-panic-boot-no-flushbufs $O 's#; blockdev --flushbufs "\$TB" 2>/dev/null \&\& bootslothash \&\& printf#; bootslothash \&\& printf#'
# (fix2, finding 1) exec's BOOT read: before the lock, by a child without fd 9, bounded
mut op-panic-bootread-holds-lock-fd $O 's#) 9>\&- < /dev/null > /dev/null 2>\&1 \&$#) < /dev/null > /dev/null 2>\&1 \&#'
mut op-panic-bootread-unbounded $O 's#\[ "\$bi" -ge \$((BOOTWAIT \* 2)) \] \&\& {#false \&\& {#'
mut op-panic-bootread-under-lock $O 's#^\tHB=; HBWHY=; if \[ "\$OP" = reboot-recovery \] \&\& \[ -n "\$wantr" \]; then bootread; fi$#\tHB=; HBWHY=#;s#^\t\t\thr=; hb=\$HB$#\t\t\tbootread; hr=; hb=$HB#'
mut op-panic-boot-timeout-ok $O 's#HBWHY=timeout; return 1; }#HBWHY=timeout; HB=$wantb; return 1; }#'
mut op-panic-no-boundary $O 's#^\t\t\tprintf .<5>rt-boundary %s\\n. "\$NONCE" > "\$KMSG" 2>/dev/null || fail boundary$#\t\t\t:#'
mut op-panic-boundary-unread $O 's#^\t\t\t\[ "\$nb" = 1 \] || fail boundary$#\t\t\t:#'
mut op-panic-boundary-ge1 $O 's#\[ "\$nb" = 1 \] || fail boundary#[ "$nb" -ge 1 ] || fail boundary#'
mut op-panic-one-digest $O 's#\[ "\$\#" = 5 \] \&\& is_sha "\$4" \&\& is_sha "\$5" || exit 2#is_sha "$4" || exit 2#'
# (fix1) rt-op.sh bootsha: BOOT on the named boot, with O_DIRECT after a cache drop, without the lock
mut op-panic-bootsha-locked $O 's#^\tc_bootsha ;;#\tc_bootsha 9>>"$LF" ;;#;s#^c_bootsha() {$#c_bootsha() { lock || { echo busy; end 75; };#'
mut op-panic-bootsha-anyboot $O 's#^\t\[ "\$CB" = "\$ab" \] || { echo "refused: boot \$CB is not \$ab"; end 3; }$#\t:#'
mut op-panic-bootsha-cached $O '/^c_bootsha() {$/,/^}$/s#blockdev --flushbufs "\$TB" 2>/dev/null \&\& bootslothash ||#bootslothash ||#'
mut op-panic-verify-reads-boot $O 's#^\techo "gen \$JGEN"; echo "recovery \$got"$#\techo "gen $JGEN"; echo "recovery $got"; blockdev --flushbufs "$TB" 2>/dev/null \&\& bootslothash \&\& echo "boot $HO"#'
# ---- (panic r8) rt-journal.sh: the digests to the reboot op ----
mut lib-panic-reboot-no-digests $L 's#_rtj_launch "\$op \$id \$cb\${xa:+ \$xa}"#_rtj_launch "$op $id $cb"#'
mut lib-panic-relaunch-no-digests $L 's#_rtj_refused "\$op" "\$id" "\$cb" "\$xa" "\$rest"#_rtj_refused "$op" "$id" "$cb" "" "$rest"#'
# ---- (fix1) panic-lib.sh with the adb functions: the BOOT pin, the whole-transfer check ----
mut plib-bootpin-any $P 's#^\t\[ "\$PT_BOOTV" = "\$PT_DAILY" \] || { PT_WHY="BOOT reads#\ttrue || { PT_WHY="BOOT reads#'
mut plib-xcheck-any $P 's#^\t\[ "\$h" = "\${BASH_REMATCH\[1\]}" \]$#\ttrue#'
# ---- (fix2, finding 5) panic-lib.sh pt_final_pair: one boot id around both reads ----
mut plib-pair-boot-any $P 's#^\t\t\tif pt_bootpin "\$b1"; then PT_PAIR_BOOTV=ok;#\t\t\tif true; then PT_PAIR_BOOTV=ok;#'
mut plib-pair-rec-always $P 's#^\t\t\trtj_final "\$b1" \&\& PT_PAIR_REC=1$#\t\t\tPT_PAIR_REC=1#'
mut plib-pair-unbound-ok $P 's#if rtj_bootv \&\& \[ "\$RTJ_BOOT" = "\$b1" \]; then PT_PAIR=bound#if true; then PT_PAIR=bound#'
mut plib-pair-no-retry $P 's#^\tfor try in 1 2; do$#\tfor try in 1; do#'
# ---- (fix2, finding 4) panic-lib.sh pt_gate: P1/P4 need the P0a PASS's baseline ----
mut plib-gate-no-baseline $P 's#^\t\t\tcase "\$st" in P1|P4)$#\t\t\tcase "$st" in XX)#'
# ---- (panic r8) run-trial.sh: panic mode ----
mut rt-panic-no-expected $R 's#^  \[ -n "\$EXPH" \] || { log "refused: panic mode needs#  true || { log "refused: panic mode needs#'
mut rt-panic-no-manifest $R 's#^  pt_check_manifest "\$D/manifest.json" "\$PSTEP" "\$EXPH" || {#  pt_check_manifest "$D/manifest.json" "${PM[step]:-P0a}" "$EXPH" || {#'
mut rt-panic-no-confirm $R 's#\[\[ ",\${PANIC_CONFIRM:-}," == \*",\$c,"\* \]\] || {#true || {#'
mut rt-panic-no-artifacts $R 's#^  pt_check_artifacts "\$PT_DAILY" || {#  true || {#'
mut rt-panic-no-pre-bootpin $R 's#^  pt_bootpin "\$BOOT0" || { log "refused: BOOT is not verified#  true || { log "refused: BOOT is not verified#'
mut rt-panic-no-gate $R 's#pt_gate "\$PSTEP" || {#true || {#g'
mut rt-panic-no-record $R 's#^      if pt_record "\$PT_NONCE"#      if false \&\& pt_record "$PT_NONCE"#'
mut rt-panic-no-pack-check $R 's#^  \[ "\$ckrc" = 0 \] || {#  true || {#'
mut rt-panic-no-reserve $R 's#^  pt_reserve "\$PT_NONCE" "\$EXPH" "\$PSTEP" || {.*$#  :#'
mut rt-panic-no-postflash-boot $R 's#^if \[ -n "\$PSTEP" \] \&\& ! pt_bootpin "\$BOOT0"; then#if false; then#'
mut rt-panic-postflash-boot-uncertain $R '/SERIES STOP: BOOT is not verified as the daily image after the flash/{n;s#^  exit 1$#  UNCERTAIN=1; exit 3#}'
mut rt-panic-no-exit7 $R 's#^    \[ "\$vr" = 0 \] \&\& \[ "\$pbad" = 1 \] \&\& {#    false \&\& {#'
mut rt-panic-no-capture-poll $R 's#^    if \[ "\$SECONDS" -ge "\$PNEXT" \] || { \[ -z "\$PT_R1A" \] \&\& \[ "\$SECONDS" -ge "\$R1A_S" \]; }; then PNEXT=\$((SECONDS + 10)); pt_seen_back; pt_row1a; pt_dl_note; fi$#    :#'
mut rt6-capture-r1a-late $R 's#^    if \[ "\$SECONDS" -ge "\$PNEXT" \] || { \[ -z "\$PT_R1A" \] \&\& \[ "\$SECONDS" -ge "\$R1A_S" \]; }; then#    if [ "$SECONDS" -ge "$PNEXT" ]; then#'
mut rt-panic-tback-fallback $R 's#^  if \[ -z "\$T_BACK" \]; then pt_seen_back; pt_row1a; pt_dl_note; fi$#  if [ -z "$T_BACK" ]; then T_BACK=$(date -u +%s); T_BACK_BOOT=$BOOT1; fi#'
mut rt-panic-unseen-unrecorded $R 's#^    pt_fact "\$PF" back 0; pt_fact "\$PF" t_unseen "\$(date -u +%s)"$#    pt_fact "$PF" back 0#'
# (fix2, findings 2, 3) the deadline decision
mut rt-panic-dl-order $R 's#^  \[ -z "\$PT_NOTED" \] || return 0$#  [ -z "$T_BACK" ] \&\& [ -z "$PT_NOTED" ] || return 0#'
mut rt-panic-row1a-force $R 's#^  if \[ -z "\$T_BACK" \]; then pt_row1a \&\& return 0; fi$#  :#'	# (fix8) retargeted
mut rt-panic-row1a-no-stop $R 's#^    \[ "\$PT_ROW1A" = 1 \] \&\& break$#    :#'
mut rt-panic-no-dl-note $R 's#^pt_dl_note() {$#pt_dl_note() { return 0;#'
mut rt-panic-dl-no-twrite $R 's#^  if \[ -n "\$tw" \] \&\& \[ "\$cancel" = 0 \]; then PT_DL=#  if false; then PT_DL=#'
mut rt-panic-no-xcheck-e7 $R 's# \&\& pt_xcheck /proc/last_kmsg "\$D/panic/last_kmsg-after.bin"; then pt_fact "\$PF" e7_xfer ok#; then pt_fact "$PF" e7_xfer ok#'
mut rt-panic-no-xcheck-e2 $R 's#^  if \[ "\$E2RC" = 0 \] \&\& pt_xcheck /sys/fs/pstore/pmsg-ramoops-0 "\$D/first-return-pmsg.bin"; then#  if true; then#'
mut rt-panic-e2rc-ignored $R 's#^  if \[ "\$E2RC" = 0 \] \&\& pt_xcheck#  if pt_xcheck#'
mut rt-panic-alarm-date-unrecorded $R 's#; pt_fact "\$af" rtc_alrm_date "\${dt:-unreadable}"##'
mut rt-panic-record-no-after $R 's#pt_record "\$PT_NONCE" "\$PSTEP" "\$EXPH" "\$prt" "\$prc" "\$pah" "\$PT_DIRABS"#pt_record "$PT_NONCE" "$PSTEP" "$EXPH" "$prt" "$prc" "-" "$PT_DIRABS"#'
mut rt-panic-evid-boot-unrecorded $R 's#^  if rtj_bootv; then pt_fact "\$PF" boot_evid_end "\$RTJ_BOOT";#  if false; then :;#'
mut rt-panic-no-tstill $R 's#pt_fact "\$PF" still_boot0 1; pt_fact "\$PF" t_still "\$PT_R1AT"#pt_fact "$PF" still_boot0 1#'
mut rt-panic-sameboot-no-follow $R 's#^  \[ -n "\$PSTEP" \] \&\& pt_follow_6min\t\# (fix1) A10.3 row 1a, as on the other paths that stay on BOOT0#  :#'
mut rt-panic-usb-old $R "s#rtj_q 30 shell \"su -c '\\\$(pt_usb_sh)'\" ||#rtj_q 30 shell \"su -c 'ls /sys/bus/usb/drivers/usb-storage /sys/bus/usb/drivers/uas 2>/dev/null; echo @usbok'\" ||#"
# ---- (fix1) restore-after-hang.sh --status --panic: the fenced closure ----
mut rah-panic-no-bootpin $H 's#^    if ! pt_bootpin "\$CB"; then#    if false; then#'
mut rah-panic-no-xcheck $H 's# \&\& pt_xcheck /proc/last_kmsg "\$PDIR/panic/last_kmsg-handoff.bin"; then#; then#'
mut rah-panic-closure-unrecorded $H 's#^    pt_fact "\$PF" closure ok$#    :#'
mut rt-panic-no-a93 $R 's#^  pt_a93_pre || {#  true || {#'
mut rt-panic-param-e0-unchecked $R 's#\[ "\$((16\#\$PT_E0))" = 0 \] \&\& \[ "\$((16\#\$PT_E2))"#[ "$((16\#$PT_E2))"#'
mut rt-panic-c0-unchecked $R 's#^  c0=\$(perl "\$TOOLS/panic-e7.pl" baseline "\$D/panic/last_kmsg-before.bin") \&\& \[\[ \$c0 =~ ^c0=(\[0-9\]+)\$ \]\] ||$#  c0=c0=42; [[ $c0 =~ ^c0=([0-9]+)$ ]] ||#'
mut rt-panic-no-digests $R 's#write \${PSTEP:+"\$H" "\$PT_DAILY"}; RRC=\$?#write; RRC=$?#'
mut rt-panic-withdrawn-definite $R 's#^  1:cancelled|1:withdrawn|1:rejected-\*) PT_REQ=request;#  1:cancelledX) PT_REQ=request;#'
mut rt-panic-no-follow-indet $R 's#^    \[ -n "\$PSTEP" \] \&\& pt_follow_6min$#    :#'
mut rt-panic-no-follow-refused $R 's#^  \[ -n "\$PSTEP" \] \&\& \[ "\$PT_REQ" = request \] \&\& pt_follow_6min$#  :#'
mut rt-panic-no-wait-extension $R 's#^    pt_a103_dl; PDL=\$((SECONDS + PT_DL + 60 - \$(date -u +%s))); \[ "\$PDL" -le "\$DL" \] || DL=\$PDL$#    :#'
mut rt-panic-back0-unrecorded $R 's#^  else pt_fact "\$PF" back 0; pt_fact "\$PF" t_unseen "\$(date -u +%s)"; fi; }; #  else :; fi; }; #'
# ---- (fix5) Sol harness R3: items 2-4 ----
# (fix6: the fix5 PT_B0T mutants rt-panic-b0t-unset, -b0t-row1a-off, -b0t-not-cleared and
# rt-panic-row1a-gone-back0 are gone with their lines; see the fix6 mutants)
mut rt-panic-follow-no-poll $R '/^pt_follow_6min() {$/,/^}$/s#^    pt_seen_back$#    :#'
# (fix7: the fix5 PT_FBACK mutants retargeted to the return record, T_BACK)
mut rt-panic-follow-back-ignored $R '/^pt_follow_6min() {$/,/^}$/s#^  if \[ -n "\$T_BACK" \]; then$#  if false; then#'
mut rt-panic-follow-back-c-exit $R 's#^    \[ -n "\$T_BACK" \] || {#    false || {#'
mut rt-panic-follow-back-b-exit $R 's#^   \[ -n "\$T_BACK" \] || {#   false || {#'
mut rt-panic-follow-back-d-exit $R 's#^  if \[ -n "\$T_BACK" \]; then \[ "\$RPASS" = 1 \] || { UNCERTAIN=\$PT_U0; pt_back_exit; }; pt_follow_back "\$PT_U0"; continue; fi$#  if false; then :; fi#'	# (fix8) retargeted
mut rt-panic-follow-back-uncertain $R 's#^  UNCERTAIN=\$1; CRIT=return; REQ=1$#  UNCERTAIN=1; CRIT=return; REQ=1#'
mut rt-panic-follow-back-grace $R 's#^\[ -n "\$T_BACK" \] \&\& { gone=1; DL=\$SECONDS; }$#:#'
mut rt-panic-follow-refused-unscored $R 's#^  \[ -n "\$T_BACK" \] \&\& { pt_fact "\$PF" back unknown;#  false \&\& { pt_fact "$PF" back unknown;#'
mut rt-panic-evboot-pre-missing $R 's#^\[ -n "\$PSTEP" \] \&\& { pt_bootid; PT_EB0=\$RTJ_BOOT; }$#PT_EB0=#'
mut rt-panic-evboot-e2-post-missing $R 's#^  pt_bootid; PT_EB1=\$RTJ_BOOT; pt_evboot e2#  PT_EB1=$PT_EB0; pt_evboot e2#'
mut rt-panic-evboot-e7-post-missing $R 's#^  pt_bootid; pt_evboot e7 "\$PT_EB1" "\$RTJ_BOOT"$#  pt_evboot e7 "$PT_EB1" "$PT_EB1"#'
mut rt-panic-evboot-any $R 's#^  if \[\[ \$2 =~ \$BOOTID_RE \]\] \&\& \[ "\$2" = "\$3" \]; then#  if [[ $2 =~ $BOOTID_RE ]]; then#'

# ---- (fix6) Sol harness R4: the one row 1a decision (pt_poll, pt_r1a_take, pt_row1a) and the closure ----
mut rt6-r1a-early $R 's#^  \[ -z "\$PT_R1A" \] \&\& \[ "\$PT_PT" -ge \$((T_DISP + PT_T6)) \] || return 0$#  [ -z "$PT_R1A" ] || return 0#'
mut rt6-r1a-last-wins $R 's#^  \[ -z "\$PT_R1A" \] \&\& \[ "\$PT_PT" -ge \$((T_DISP + PT_T6)) \] || return 0$#  [ "$PT_PT" -ge $((T_DISP + PT_T6)) ] || return 0#'
mut rt6-r1a-none-is-b0 $R 's#^  if \[ "\$up" = 1 \]; then PT_PC=none$#  if [ "$up" = 1 ]; then PT_PC=boot0#'
mut rt6-r1a-noid-is-b0 $R 's#^  elif ! rtj_bootv; then PT_PC=noid$#  elif ! rtj_bootv; then PT_PC=boot0#'
mut rt6-seen-back-no-decide $R 's#^  pt_poll\t\# (fix6) the first poll at or after T_disp + 6 min also decides row 1a (pt_r1a_take)$#  T_DISP0=$T_DISP; T_DISP=9999999999; pt_poll; T_DISP=$T_DISP0#'
mut rt6-bootid-plain $R 's#^pt_bootid() { if \[ -n "\$PSTEP" \]; then pt_poll; \[ -n "\$RTJ_BOOT" \]; else rtj_bootv; fi; }$#pt_bootid() { rtj_bootv; }#'
mut rt6-follow-no-a104 $R '/^pt_follow_6min() {$/,/^}$/s#^    pt_dl_note\t\# (fix7) .*$#    :#'
mut rt6-exit-row1a-off $R 's#{ if \[ "\$PT_R1RC" = 0 \]; then log "panic: A10.3 row 1a#{ if false; then log "panic: A10.3 row 1a#'
mut rt6-unread-no-follow $R 's#^  \[ -n "\$PSTEP" \] \&\& pt_follow_6min$#  :#'
mut rt6-unread-follow-back-ignored $R '/the 4.9 boot id after the return is unreadable/,/^elif/s#^  if \[ -n "\$T_BACK" \]; then \[ "\$RPASS" = 1 \]#  if false; then [ "$RPASS" = 1 ]#'	# (fix8) retargeted
mut rah6-refuse-files-off $H 's#^    \[ -e "\$PDIR/panic/\$f" \] \&\& { log "status: refused:#    false \&\& { log "status: refused:#'
mut rah6-refuse-closure-off $H "s#^  if grep -qx 'closure=ok' \"\\\$PF\" 2>/dev/null; then#  if false; then#"
mut rah6-cbind-any $H 's#^  if \[\[ \$2 =~ \$RTJ_BOOTID_RE \]\] \&\& \[ "\$2" = "\$CB" \] \&\& \[ "\$3" = "\$CB" \]; then#  if true; then#'
mut rah6-cbind-before-only $H 's# \&\& \[ "\$2" = "\$CB" \] \&\& \[ "\$3" = "\$CB" \]; then# \&\& [ "$2" = "$CB" ]; then#'
mut rah6-lk-no-after-read $H 's#^    rtj_bootv; cb1=\$RTJ_BOOT; rah_cbind lk "\$cb0" "\$cb1"$#    cb1=$cb0; rah_cbind lk "$cb0" "$cb1"#'
mut rah6-pmsg-no-after-read $H 's#^    rtj_bootv; rah_cbind pmsg "\$cb1" "\$RTJ_BOOT"$#    rah_cbind pmsg "$cb1" "$cb1"#'

# ---- (fix7) Sol harness R5: the one return record (pt_poll, pt_back_take), the BOOT0 reply time, the bounded
# rereads after a recorded return, the closure guard under the owner lock ----
mut rt7-b0-transport-time $R 's#PT_PC=boot0; PT_PT=\$(date -u +%s)\t\# (fix7, item 3) timed by the boot id reply$#PT_PC=boot0#'
mut rt7-follow-dlnote-ignored $R '/^pt_follow_6min() {$/,/^}$/s#^    pt_dl_note\t\# (fix7) .*$#    PT_TB0=$T_BACK; pt_dl_note; T_BACK=$PT_TB0#'
mut rt7-back-take-bc-unchecked $R '/^pt_back_take() {$/,/^}$/s#^  rtj_q 10 shell getprop sys.boot_completed \&\& \[ "\$RTJ_Q" = 1 \] || return 0$#  :#'
mut rt7-same-off $R 's#^  \[ "\$PT_PC" != boot0 \] || PT_SAME=1$#  :#'
mut rt7-boot1-no-wait $R 's#^if \[ -n "\$PSTEP" \] \&\& \[ -n "\$T_BACK" \] \&\& { \[ -z "\$K1" \] || ! \[\[ \$BOOT1 =~ \$BOOTID_RE \]\]; }; then$#if false; then#'
mut rt7-boot1-wait-no-k1cond $R 's#\&\& { \[ -z "\$K1" \] || ! \[\[ \$BOOT1 =~ \$BOOTID_RE \]\]; }; then$#\&\& ! [[ $BOOT1 =~ $BOOTID_RE ]]; then#'
mut rt7-boot1-wait-no-k1read $R 's#^    \[ -n "\$K1" \] || { kernel; K1=\$KERNEL; }$#    :#'
mut rt7-boot1-wait-no-bidread $R 's#^    \[\[ \$BOOT1 =~ \$BOOTID_RE \]\] || { pt_bootid; BOOT1=\$RTJ_BOOT; }$#    :#'
mut rt7-back-exit-off $R 's#^  \[ -z "\$T_BACK" \] || pt_back_exit$#  :#'
mut rt7-back-exit-boot0-off $R 's#^  \[ -z "\$T_BACK" \] || pt_back_exit\t\# (fix7) BOOT0 read.*$#  :#'
mut rt7-back-exit-uncertain $R '/^pt_back_exit() {$/,/^}$/s#^  exit 3$#  UNCERTAIN=1; exit 3#'
mut rt7-k1-uncertain $R 's#\[ -n "\$T_BACK" \] || UNCERTAIN=1; exit 3 ;; esac$#UNCERTAIN=1; exit 3 ;; esac#'
mut rah7-guard-before-lock $H 's#^\[ -z "\$PDIR" \] || rah_closure_once\t\# (fix7, item 4) under the owner lock$#:#;s#^CRIT="the owner step"$#[ -z "$PDIR" ] || rah_closure_once; CRIT="the owner step"#'
# ---- (fix8) Sol harness R6: the return record read again right before each force-restart / wait line ----
# the old order: pt_dl_note tests a copy of T_BACK taken before pt_row1a (its poll's record is not seen)
mut rt8-dlnote-tback-before-row1a $R '/^pt_dl_note() {$/,/^}$/{s#^  if \[ -z "\$T_BACK" \]; then pt_row1a \&\& return 0; fi$#  PT_TB0=$T_BACK; if [ -z "$T_BACK" ]; then pt_row1a \&\& return 0; fi#;s#^  if \[ -n "\$T_BACK" \]; then$#  if [ -n "$PT_TB0" ]; then#}'
# the row 1a handoff line printed after a recorded return
mut rt8-r1a-back-handoff $R 's#^    if \[ -n "\$T_BACK" \]; then log "A10.3: 4.9 answers with boot \$BOOT0#    if false; then log "A10.3: 4.9 answers with boot $BOOT0#'

mut rt-panic-no-lastkmsg $R 's#^  if ab 120 shell "su -c .cat /proc/last_kmsg." > "\$D/panic/last_kmsg-after.bin" 2>/dev/null \&\& #  if #'
mut rt-panic-e7-wrong-id $R 's#window "\$D/panic/last_kmsg-after.bin" "\$NR"#window "$D/panic/last_kmsg-after.bin" "$NF"#'
mut rt-panic-no-score $R 's#^      perl "\$TOOLS/panic-score.pl" "\$D" > "\$RTJ_TMPD/score" 2>\&1$#      :#'
mut rt-panic-score-after-verdict $R 's#^    cat "\$vf" >\&5$#    cat "$vf" >\&5; [ -s "${RTJ_TMPD:-/nonexistent}/score" ] \&\& cat "$RTJ_TMPD/score" >\&5#'
mut rt-panic-after-boot-unchecked $R 's#^  if pt_bootpin "\$BOOT1"; then pt_fact "\$PF" boot_after ok#  if true; then pt_fact "$PF" boot_after ok#'
mut rt-panic-e6-unrecorded $R 's#pt_fact "\$af" e6 "\$v"; pt_fact "\$PF" e6 "\$v"#pt_fact "$af" e6 "$v"#'
# (fix3, items 1 and 4)
mut rt-panic-param-magic-ignored $R 's#^  pt_param_parse "\$RTJ_Q" || return 1$#  pt_param_parse "$RTJ_Q" || { [ "$PT_PARAM_BAD" = magic ] \&\& PT_E0=0 PT_E2=4f4c PT_E4=0 PT_E28=0 || return 1; }#'
mut rt-panic-e6-nomagic-unrecorded $R 's#^  elif \[ "\${PT_PARAM_BAD:-}" = magic \]; then v=nomagic;#  elif false; then v=nomagic;#'
mut rt-panic-a104-text-old $R 's#the owner force-restarts after my go: \\"hold Power + Volume Down; release as soon as the screen goes black\\" (fix3: A0 run-sheet rule);#the owner force-restarts after my go (Power + Volume Down, 7-10 s);#'
mut rt-panic-no-archive $R 's# supervisor.log ${PSTEP:+panic press.flag}; do# supervisor.log; do#'
# run the prepared mutants, JOBS at a time
grep -v ' broken$' "$W/list" | xargs -P "$JOBS" -I{} bash -c '
	d="$1/$2"; env $4 RT_STOP_AT_FAIL=1 timeout "$3" bash "$d/run-trial-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; rc=$?
	if [ "$rc" = 0 ]; then c=SURVIVED
	elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then c=KILLED-WATCHDOG
	elif grep -q "^FAIL \[" "$d/test.log"; then c=KILLED-ASSERT
	else c=HARNESS; fi
	echo "$c" > "$d/class"; [ "$c" = KILLED-ASSERT ] || echo "$c $2 (rc $rc): $(tail -2 "$d/test.log" | tr "\n" " " | cut -c1-200)"' _ "$W" {} "$MUT_WATCHDOG" "$MUT_TEST_ENV"
total=$(wc -l < "$W/list"); ka=0; kw=0; sv=0; hn=0; br=0
while read -r n rest; do
	[ "$rest" = broken ] && { br=$((br + 1)); continue; }
	case "$(cat "$W/$n/class" 2>/dev/null)" in
	KILLED-ASSERT) ka=$((ka + 1)) ;; KILLED-WATCHDOG) kw=$((kw + 1)) ;; SURVIVED) sv=$((sv + 1)) ;; *) hn=$((hn + 1)) ;;
	esac
done < "$W/list"
echo "run-trial-mutants: $((ka + kw))/$total killed ($ka by an assertion, $kw by the watchdog); survived $sv, harness errors $hn, broken $br"
[ "$ka" = "$total" ]

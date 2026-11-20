#!/bin/bash
# Mutation check of run-trial-test.sh (round 17, 17b): each mutant of run-trial.sh, restore-after-hang.sh,
# rt-journal.sh or rt-op.sh (a safety-relevant line removed or weakened) must make the test fail.
# The unmutated test must pass first. Mutants run JOBS at a time (default 6); (R17b) each stops at
# its first failing check (RT_STOP_AT_FAIL).
# usage: run-trial-mutants.sh <dir with the scripts and the test> <empty workdir>
# Prints "run-trial-mutants: <killed>/<total> killed"; exit 1 unless all.
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
JOBS=${JOBS:-6}
FILES="run-trial.sh restore-after-hang.sh rt-journal.sh rt-op.sh run-trial-test.sh"
mkdir -p "$W/baseline"; for f in $FILES; do cp "$SRC/$f" "$W/baseline/"; done
bash "$W/baseline/run-trial-test.sh" "$W/baseline" "$W/baseline/tw" > "$W/baseline.log" 2>&1 ||
	{ echo "baseline FAILS: $(tail -3 "$W/baseline.log" | tr '\n' ' ')"; exit 1; }
echo "baseline: $(tail -1 "$W/baseline.log")"
: > "$W/list"
mut() { # name file sed-expression: prepared now, run in parallel below
	local name=$1 f=$2 expr=$3 d=$W/$1 g
	mkdir -p "$d"
	for g in $FILES; do cp "$SRC/$g" "$d/"; done
	sed "$expr" "$SRC/$f" > "$d/$f"
	if cmp -s "$SRC/$f" "$d/$f"; then echo "BROKEN mutant $name: no change"; echo "$name broken" >> "$W/list"; return; fi
	echo "$name" >> "$W/list"
}
R=run-trial.sh; H=restore-after-hang.sh; L=rt-journal.sh; O=rt-op.sh
# ---- rt-op.sh: the lock ----
mut op-no-lock $O 's#^\ttake || rej busy$#\ttake || true#'
mut op-breaks-live-lock $O 's#^\talive "\$h" && return 1$#\t:#;s# && ! alive "\$h"; then rm -f# ; then rm -f#'
mut op-lock-shell-only $O 's#^alive() { kill -0 "\$1" 2>/dev/null || kill -0 -- "-\$1" 2>/dev/null; }$#alive() { kill -0 "$1" 2>/dev/null; }#'
mut op-garbage-holder-broken $O 's#^\tis_pid "\$h" || return 1$#\t:#'
mut op-brk-forced $O 's#^\tln -s "\$\$" "\$LK.brk" 2>/dev/null || return 1$#\tln -sf "$$" "$LK.brk" 2>/dev/null || return 1#'
# ---- rt-op.sh: admission ----
mut op-not-dispatched-ok $O 's#^\t\[ "\$st" = D \] && \[ "\$o0" = "\$OP" \] && \[ "\$b0" = "\$ab" \] || rej not-dispatched$#\ttrue || rej not-dispatched#'
mut op-stale-boot-ok $O 's#^\t\[ "\$ab" = "\$CB" \] || fail stale-boot$#\t:#'
mut op-open-op-ok $O 's#^\t\tS) fail open-op ;;$#\t\tS) ;;#'
mut op-unconfirmed-ok $O 's#\[ "\$b" = "\$CB" \] || fail unconfirmed-reboot#true || fail unconfirmed-reboot#'
mut op-pending-admits-all $O 's#\[ "\$OP" = reboot-system \] || fail reboot-pending ;;#: ;;#'
mut op-not-superseded $O 's#^\t\[ "\$after" = 0 \] || fail superseded$#\t:#'
mut op-no-conflict $O 's#^\t\[ -z "\$older" \] || \[ "\$OP" = restore \] || \[ "\$OP" = reboot-system \] || fail conflict$#\t:#'
mut op-no-cancel $O 's#^\t\tfor x in \$older; do jput .*cancelled.*$#\t\t:#'
# ---- rt-op.sh: journal appends and the bytes written ----
mut op-start-unchecked $O 's#^\tjput "\$NONCE start \$OP \$\$ \$CB" || { rel; exit 4; }$#\tjput "$NONCE start $OP $$ $CB" || true#'
mut op-jput-no-sync $O 's#>> "\$J" && sync && tail -n 4#>> "$J" \&\& tail -n 4#'
mut op-jput-no-readback $O 's#&& sync && tail -n 4 "\$J" | grep -qxF -- "\$1"; }#\&\& sync; }#'
mut op-dd-from-source $O 's#dd if="\$PD/img" of=#dd if="$src" of=#'
mut op-no-source-check $O 's#^\t\t\[ "\$have" = "\$want" \] || wfail source-sha$#\t\t:#'
mut op-no-request-line $O 's#^\t\tjput "\$NONCE requested \$OP \$CB" || fail journal$#\t\t:#'
# (R17b, Sol R11c e) a reboot command that started may have queued the reboot, whatever its status
mut op-reboot-cmd-fail-closes $O 's#\[ "\$rc" = 0 \] || jput "\$NONCE rejected \$OP \$\$ reboot-cmd"#[ "$rc" = 0 ] || fail reboot-cmd#'
mut v-failed-after-request-ok $O 's#case "\$st" in D|S) ;; Q) bad="line \$n: failed of a requested reboot"; break ;;#case "$st" in D|S|Q) ;;#'
# ---- rt-op.sh: the validator ----
mut v-unknown-verb-ok $O 's#\*) bad="line \$n: unknown verb"; break ;;#*) ;;#'
mut v-sameboot-confirm-ok $O 's# && \[ "\$4" != "\$b0" \] || { bad="line \$n: bad confirm"# || { bad="line $n: bad confirm"#'
mut v-boot-back-ok $O 's#\*" \$1 "\*) return 1 ;;#*" $1 "*) return 0 ;;#'
mut v-unterminated-ok $O 's#\[ -n "\$line" \] && bad="line \$((n + 1)): unterminated last line"; break#break#'
mut v-missing-is-uninitialized $O 's#if \[ -e "\$M" \]; then JERR="the journal is missing#if false; then JERR="the journal is missing#'
mut v-id-reuse-ok $O 's# && is_boot "\$4" && \[ -z "\$st" \] || { bad="line \$n: bad dispatch"# \&\& is_boot "$4" || { bad="line $n: bad dispatch"#'
mut v-start-without-dispatch $O 's|start) \[ "\$#" = 5 \] && \[ "\$st" = D \] && \[ "\$3" = "\$o0" \] && is_pid "\$4" && \[ "\$5" = "\$b0" \] && |start) [ "$#" = 5 ] \&\& is_pid "$4" \&\& |'
mut v-current-boot-earlier-ok $O 's#\[ "\$cb" = "\$LB" \] || { JERR="the current boot appears before a later boot"; return 1; }#:#'
mut v-cancel-by-anything $O 's#\[ "\$cs" = S \] && \[ "\$co" = restore \] || {#true || {#'
mut v-dispatch-not-open $O 's#D) \[ "\$b" = "\$cb" \] && { jq=1;#D) false \&\& { jq=1;#'
mut v-scan-state-kept $O 's#^	for id in \$ALLIDS; do unset .*$#	:#'
mut v-running-ignored $O 's#elif alive "\$p"; then jr=1;#elif false; then jr=1;#'
# ---- rt-journal.sh ----
mut hash-rc-ignored $L '/^\to=\$(rtj_adb 60 shell .su -c .sha256sum/s# || return 1$##'
mut own-readback-skipped $L 's#^\t\t\t\trtj_verify "\$cb" "\$RTJ_SHA"; vr=\$?$#\t\t\t\tvr=0#'
mut dispatch-failure-ignored $L '/rtj_admin dispatch "\$id" "\$op" "\$cb" ||/s#|| {.*$#|| true#'
mut write-mode-allows-dispatch $L 's#^\t\t\t\[ "\$mode" = restore \] && return 0$#\t\t\treturn 0#'
mut pending-allows-all $L 's#^\t\t\t\[ "\$mode" = reboot-system \] && return 0$#\t\t\treturn 0#'
mut final-not-clear $L 's#^rtj_final() { rtj_verify "\$1" "\$RTJ_RESTORE"; }$#rtj_final() { RTJ_HASH=$(rtj_recovery_sha); [ "$RTJ_HASH" = "$RTJ_RESTORE" ]; }#;s#if \[ "\$RTJ_STATE" = clear \] && rtj_final "\$cb"; then#if rtj_final "$cb"; then#'
# ---- (R17b) the fenced verification (Sol R11 #1) ----
mut lib-final-unfenced $L 's#^rtj_final() { rtj_verify "\$1" "\$RTJ_RESTORE"; }$#rtj_final() { RTJ_HASH=; rtj_state "$1" \&\& [ "$RTJ_STATE" = clear ] \&\& RTJ_HASH=$(rtj_recovery_sha) \&\& [ "$RTJ_HASH" = "$RTJ_RESTORE" ]; }#'
mut lib-no-gen-compare $L 's#^\t\tif \[ "\$g1" != "\$RTJ_VGEN" \]; then#\t\tif false; then#'
mut lib-no-second-check $L '/^\t\trh=\$(rtj_recovery_sha)$/{n;d}'
mut lib-no-own-read $L 's#^\t\t\[ "\$rh" = "\$want" \] || {.*$#\t\t:#'
mut lib-unverified-uncertain $L 's#^\t\t\t\t\[ "\$vr" = 1 \] && { RTJ_FAIL=unverified; return 1; }$#\t\t\t\t:#'
mut op-verify-no-lock $O '/^verify)$/,/^exec)$/s#^\ttake || { echo "busy"; end 75; }$#\t:#'
mut op-verify-not-clear-ok $O 's#^\tif \[ "\$JSTATE" != clear \]; then$#\tif false; then#'
mut op-verify-no-compare $O 's#^\tif is_sha "\$got" && \[ "\$got" = "\$want" \]; then echo ok; end 0; fi$#\techo ok; end 0#'
mut op-verify-gen-constant $O 's#^\tJGEN="\$n \$jl"$#\tJGEN=1#'
mut op-verify-read-unlocked $O '/^verify)$/,/^exec)$/{s#^\tgot=\$(sha256sum "\$T" | cut -c1-64)$#\trel; got=$(sha256sum "$T" | cut -c1-64)#}'
mut rt-preflight-unfenced $R 's#^rtj_verify "\$BOOT0" "\$RESTORE" || {#[ "$(rtj_recovery_sha)" = "$RESTORE" ] || {#'
mut rah-status-unfenced $H 's#^  if \[ "\$RTJ_STATE" = clear \] && rtj_verify "\$CB" "\$RESTORE"; then$#  if [ "$RTJ_STATE" = clear ] \&\& [ "$(rtj_recovery_sha)" = "$RESTORE" ]; then#'
# ---- (R17b, rehearsal A2) the lock is tried again before busy ----
mut lib-ignores-rejected-dispatch $L '/^rtj_dispatch() {/,/^}/s|^\t\t\tdispatched)\t# (R17b, A2)|\t\t\tnever)\t# (R17b, A2)|'
mut lib-ignores-rejected-reboot $L '/^rtj_reboot() {/,/^}/s|^\t\t\tdispatched)\t# (R17b, A2)|\t\t\tnever)\t# (R17b, A2)|'
mut rah-status-trusts-journal $H 's#^  if \[ "\$RTJ_STATE" = clear \] && rtj_verify "\$CB" "\$RESTORE"; then$#  if [ "$RTJ_STATE" = clear ]; then#'
mut op-take-no-retry $O 's#^\t\tk=\$((k + 1)); \[ "\$k" -gt "\$TAKEWAIT" \] && return 1$#\t\treturn 1#'
# ---- run-trial.sh: signals ----
mut no-deferral $R 's#^  if \[ -n "\$CRIT" \]; then$#  if false; then#'
mut hup-not-trapped $R "s#^trap 'on_sig HUP' HUP\$#:#"
mut no-stop-after-flash $R '0,/^stop_if_asked$/s/^stop_if_asked$/:/'
# (R17b, Sol R11 #2) a signal after the reboot request: the return path, a second signal, the message
mut sig-no-return-deferral $R 's#^if \[ "\$RRC" = 0 \]; then CRIT=return; else CRIT=; fi$#CRIT=#'
mut sig-no-second-stop $R 's#^    if { \[ "\$CRIT" = return \] || \[ "\$CRIT" = reboot \]; } && \[ -n "\$STOPSIG" \]; then$#    if false; then#'
mut sig-capture-not-stopped $R 's#^if \[ -n "\$STOPSIG" \] && \[ -n "\$SUP" \] && kill -0 "\$SUP" 2>/dev/null; then$#if false; then#'
mut sig-no-armed-message $R 's#^      log "RECOVERY MAY BE ARMED: this run was interrupted#      : "RECOVERY MAY BE ARMED: this run was interrupted#'
mut sig-req-not-recorded $R 's#^REQ=1\t#REQ=0\t#'
mut sig-not-consumed $R 's#^  if \[ -n "\$STOPSIG" \] && \[ "\$rc" != 2 \]#  if false \&\& [ "$rc" != 2 ]#'
# ---- run-trial.sh: the reboot, the return, launch evidence ----
mut gone-on-first-none $R 's#\[ "\$nones" -ge 3 \] && { gone=1; break; }#[ "$nones" -ge 1 ] \&\& { gone=1; break; }#'
mut offline-is-none $R 's#^    \*offline\*) echo offline ;;$#    *offline*) echo none ;;#'
mut flash-not-started-uncertain $R 's#^\*) if \[ "\$RTJ_STARTED" = 1 \]; then UNCERTAIN=1;#*) if true; then UNCERTAIN=1;#'
mut boot0-unchecked $R 's#^\[\[ \$BOOT0 =~ \$BOOTID_RE \]\] || {#true || {#'
mut bytes0-ok $R 's#^  elif \[ "\${BASH_REMATCH\[1\]}" = 0 \]; then$#  elif false; then#'
mut probe-unchecked $R 's#^    if \[\[ \$CLINE != \*"probeSent=True"\* \]\]; then$#    if false; then#'
mut container-record-unchecked $R 's#^    elif ! grep -aqE "crownlte-diag: ROMRAM container outer_pid=\[0-9\]+ started" "\$CAPBIN" 2>/dev/null; then$#    elif false; then#'
mut capture-rc-ignored $R 's#^  \[ "\$CAPEXIT" = 0 \] || CAPFAIL=#  true || CAPFAIL=#'
mut journal-not-checked $R 's#^rtj_ready "\$BOOT0" || {#true || {#'
mut rc2-lost $R 's#restore_recovery || { \[ "\$rc" = 2 \] || \[ "\$rc" = 6 \] || rc=3; }#restore_recovery || rc=3#'
mut no-archive $R 's#^  \[ -e "\$D/\$f" \] && OLD="\$OLD \$f"$#  :#'
mut serial-not-pinned $R 's#^export ANDROID_SERIAL=\${ANDROID_SERIAL:-PHONE_SERIAL}$#:#'
# ---- run-trial.sh: the capture supervisor (S76, S77) ----
mut sup-no-deadline $R 's#^    while kill -0 "\$cp" 2>/dev/null \&\& \[ "\$SECONDS" -lt "\$dl" \] \&\& \[ "\$stop" = 0 \]; do$#    while kill -0 "$cp" 2>/dev/null \&\& [ "$stop" = 0 ]; do#'
mut sup-deadline-wrong $R 's#dl=\$((t0 + SECS + CAP_MARGIN))#dl=$((t0 + 2 * SECS + CAP_MARGIN))#'
mut sup-margin-60 $R 's#^CAP_MARGIN=15\t#CAP_MARGIN=60\t#'
mut sup-grace-30 $R 's#^CAP_GRACE=5\t#CAP_GRACE=30\t#'
mut sup-no-taskkill $R 's#^    \[ -n "\$w" \] && timeout -k 1 3 "\$TK" /PID "\$w" /T /F > /dev/null 2>&1$#    :#'
mut sup-taskkill-bash-pid $R 's#^    \[ -n "\$w" \] || w=\$(winpid "\$cp").*$#    [ -n "$w" ] || w=$cp#'
mut sup-term-root-only $R 's#^    kill -TERM \$tree 2>/dev/null$#    kill -TERM "$cp" 2>/dev/null#'
mut sup-survivors-root-only $R 's#left=; wl=; for p in \$tree; do#left=; wl=; for p in $cp; do#'
# (R17b, Sol R11c f) the capture's whole Windows process tree, by Windows pid
mut sup-exit-tree-unchecked $R 's#^      if \[ -z "\$w" \] || ! wsnap; then echo "tree unknown" >> "\$SUPF"; exit 0; fi$#      echo "tree clear" >> "$SUPF"; exit 0#'
mut sup-tree-unknown-ok $R 's#^  if \[ -n "\$CAPTREEUNK" \]; then$#  if false; then#'
mut sup-native-ignored $R 's#^  elif \[ -n "\$CAPNATIVE" \]; then$#  elif false; then#'
mut sup-native-no-taskkill $R 's#^      for x in \$WALIVE; do timeout -k 1 3 "\$TK" /PID "\$x" /T /F > /dev/null 2>&1; done$#      :#'
mut sup-stop-native-unchecked $R 's#^      walive; nat=\$WALIVE$#      nat=#'
mut sup-no-isolation $R 's#^  \[ -n "\$CAPSURV" \] || return 0$#  return 0#'
mut octal $R 's|SECS=\$((10#\$SECS))|SECS=$(($SECS))|'
# ---- run-trial.sh: the digests (S79) ----
mut cap-not-private $R 's#-File "\$(\$CYG -w "\$CAPX")"#-File "$($CYG -w "$CAP")"#'
mut cap-digest-unchecked $R 's#^  \[ "\$CAPH" = "\$EXPC" \] || {#  true || {#'
mut exp-img-unchecked $R 's#^  \[ "\$H" = "\$EXPH" \] || {#  true || {#'
mut exp-conflict-ignored $R 's#^\[ -n "\$EI" \] && \[ -n "\$EE" \] && \[ "\$EI" != "\$EE" \] && {.*$#:#'
mut exp-format-unchecked $R 's#^  \[\[ \$EXPH =~ \^\[0-9a-f\]{64}\$ \]\] || {#  true || {#'
mut exp-not-lowercased $R 's#^EI=\${4:-}; EI=\${EI,,}; #EI=${4:-}; #'
mut staged-unchecked $R 's#^\[ "\$PH" = "\$H" \] || {#true || {#'
# ---- restore-after-hang.sh ----
mut rah-no-process-check $H 's#^  if \[\[ \$l =~ \$PROC_RE \]\]; then$#  if false; then#'
mut rah-not-pinned $H 's#^RTJ_S=PHONE_SERIAL$#RTJ_S=#'
mut rah-no-wait-bound $H 's#^  \[ "\$up" = 1 \] || {#  true || {#'
mut rah-accepts-any-id $H 's#grep -q "\^\$ACCEPT \[a-z-\]\* unfinished " <<< "\$RTJ_ITEMS" || {#true || {#'
mut rah-reboot-any-id $H 's#grep -q "\^\$REBOOT \[a-z-\]\* reboot-pending " <<< "\$RTJ_ITEMS" || {#true || {#'
mut rah-reboot-no-new-boot $H 's#\[ -n "\$b" \] && \[ "\$b" != "\$OLD" \] && { new=1; break; }#{ new=1; break; }#'
mut rah-status-ignores-journal $H 's#^  if \[ "\$RTJ_STATE" = clear \] && rtj_verify "\$CB" "\$RESTORE"; then$#  if [ "$(rtj_recovery_sha)" = "$RESTORE" ]; then#'
mut rah-init-over-armed $H 's#^  \[ "\$RH" = "\$RESTORE" \] || { log "refused: RECOVERY is not the normal image#  true || { log "refused: RECOVERY is not the normal image#'
mut rah-accepts-pending $H 's#^  reboot-pending) log "RECOVERY STILL ARMED: reboot \$RTJ_WID is requested on this boot: it cannot be accepted.*$#  reboot-pending) ;;#'
# run the prepared mutants, JOBS at a time
grep -v ' broken$' "$W/list" | xargs -P "$JOBS" -I{} bash -c 'd="$1/$2"; if RT_STOP_AT_FAIL=1 timeout 2400 bash "$d/run-trial-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; then echo "SURVIVED $2"; touch "$d/survived"; fi' _ "$W" {}
total=$(wc -l < "$W/list"); killed=0
while read -r n rest; do
	[ "$rest" = broken ] && continue
	[ -e "$W/$n/survived" ] || killed=$((killed + 1))
done < "$W/list"
echo "run-trial-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

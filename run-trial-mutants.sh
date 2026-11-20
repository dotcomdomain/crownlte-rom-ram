#!/bin/bash
# Mutation check of run-trial-test.sh (rounds 14-15): each mutant of run-trial.sh,
# restore-after-hang.sh, rt-journal.sh or rt-op.sh (a safety-relevant line removed or weakened)
# must make the test fail.
# The unmutated test must pass first. Mutants run JOBS at a time (default 6).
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
# signals: deferred over a write and the reboot
mut no-deferral $R 's/^  if \[ -n "\$CRIT" \]; then$/  if false; then/'
mut hup-not-trapped $R "s/^trap 'on_sig HUP' HUP\$/:/"
mut no-stop-after-flash $R '0,/^stop_if_asked$/s/^stop_if_asked$/:/'
# the reboot: status, definite refusal, the watch, the pending entry
mut reboot-status-lost $R 's/; RBC=\$?\t# adb.s own status (not a pipe.s)$/; RBC=0/'
mut any-error-is-refusal $R 's/ && \[\[ \$RBOUT =~ ^error:.*\]\]; then$/; then/'
mut gone-on-first-none $R 's/\[ "\$nones" -ge 3 \] && { gone=1; break; }/[ "$nones" -ge 1 ] \&\& { gone=1; break; }/'
mut offline-is-none $R 's/^    \*offline\*) echo offline ;;$/    *offline*) echo none ;;/'
mut no-pending-entry $R 's/^if ! rtj_append "\$RID reboot pending \$BOOT0"; then$/if false; then/'
# (R15) a flash that did not start, a flash that was not launched
mut not-started-uncertain $R 's/^\*) if \[ "\$RTJ_STARTED" = 1 \]; then UNCERTAIN=1;/*) if true; then UNCERTAIN=1;/'
# launch evidence and identity
mut boot0-unchecked $R 's/^\[\[ \$BOOT0 =~ \$BOOTID_RE \]\] || {/true || {/'
mut bytes0-ok $R 's/^  elif \[ "\${BASH_REMATCH\[1\]}" = 0 \]; then$/  elif false; then/'
mut probe-unchecked $R 's/^    if \[\[ \$CLINE != \*"probeSent=True"\* \]\]; then$/    if false; then/'
mut container-record-unchecked $R 's/^    elif ! grep -aqE "crownlte-diag: ROMRAM container outer_pid=\[0-9\]+ started".*; then$/    elif false; then/'
mut capture-rc-ignored $R 's/^\[ -n "\$CAPFAIL" \] || \[ "\$CRC" = 0 \] || CAPFAIL=/true || CAPFAIL=/'
# (R16) the capture supervisor
mut sup-no-deadline $R 's/^    \[ "\$SECONDS" -ge "\$dl" \] \&\& return 1$/    :/'
mut sup-deadline-from-wait $R 's/^  local dl=\$((CAPT0 + SECS + CAP_MARGIN))$/  local dl=$((SECONDS + SECS + CAP_MARGIN))/'
mut sup-margin-60 $R 's/^CAP_MARGIN=15\t/CAP_MARGIN=60\t/'
mut sup-no-grace-bound $R 's/^  while kill -0 "\$CP" 2>\/dev\/null \&\& \[ "\$SECONDS" -lt "\$dl" \]; do sleep 0.5; done$/  while kill -0 "$CP" 2>\/dev\/null; do sleep 0.5; done/'
mut sup-grace-30 $R 's/^CAP_GRACE=5\t/CAP_GRACE=30\t/'
mut sup-no-taskkill $R 's/^  timeout -k 1 3 "\$TK" \/PID "\$w" \/T \/F > \/dev\/null 2>&1$/  :/'
mut sup-term-root-only $R 's/^  kill -TERM \$CAPTREE 2>\/dev\/null$/  kill -TERM "$CP" 2>\/dev\/null/'
mut sup-timeout-not-failure $R 's/^  CAPFAIL="capture timed out after \${CTO}s (\$CAPSTOP)"$/  :/'
mut sup-exit-unbounded $R 's/^  if \[ -n "\$CP" \]; then cap_stop; .*$/  if [ -n "$CP" ] \&\& kill -0 "$CP" 2>\/dev\/null; then kill "$CP" 2>\/dev\/null; wait "$CP" 2>\/dev\/null; fi/'
mut secs-unchecked $R 's/^\[\[ \$SECS =~ \^\[0-9\]+\$ \]\] || {/true || {/'
# (R16) the expected digests
mut exp-img-unchecked $R 's/^  \[ "\$H" = "\$EXPH" \] || {/  true || {/'
mut exp-conflict-ignored $R 's/^\[ -n "\$EI" \] \&\& \[ -n "\$EE" \] \&\& \[ "\$EI" != "\$EE" \] \&\& {.*$/:/'
mut exp-format-unchecked $R 's/^  \[\[ \$EXPH =~ \^\[0-9a-f\]{64}\$ \]\] || {/  true || {/'
mut exp-not-lowercased $R 's/^EI=\${4:-}; EI=\${EI,,}; /EI=${4:-}; /'
mut exp-cap-unchecked $R 's/^  cap_ok || { log "refused: the capture script \$CAP is not the expected one/  true || { log "refused: the capture script $CAP is not the expected one/'
mut exp-cap-not-rechecked $R 's/^\[ -z "\$EXPC" \] || cap_ok || {/true || {/'
mut staged-unchecked $R 's/^\[ "\$PH" = "\$H" \] || {/true || {/'
mut journal-not-checked $R 's/^rtj_append "\$RID preflight \$BOOT0" || {/true || {/'
mut rc2-lost $R 's/restore_recovery || { \[ "\$rc" = 2 \] || \[ "\$rc" = 6 \] || rc=3; }/restore_recovery || rc=3/'
mut no-archive $R 's/^  \[ -e "\$D\/\$f" \] && OLD="\$OLD \$f"$/  :/'
mut serial-not-pinned $R 's/^export ANDROID_SERIAL=\${ANDROID_SERIAL:-PHONE_SERIAL}$/:/'
# the journal library
mut other-boot-not-unfinished $L 's/^\t\t\tif \[ "\${sb\[\$k\]}" != "\$cb" \]; then$/\t\t\tif false; then/'
mut running-ignored $L 's/^\t\trtj_alive "\${sp\[\$k\]}"; w=\$?$/\t\tw=1/'
mut alive-shell-only $L 's/if kill -0 \$1 2>\/dev\/null || kill -0 -- -\$1 2>\/dev\/null; then echo alive=0/if kill -0 $1 2>\/dev\/null; then echo alive=0/'
mut pending-not-fence $L 's/^\t\tif \[ "\${rb\[\$id\]}" = "\$cb" \]; then$/\t\tif false; then/'
# (R15) dispatches, reads, appends, liveness
mut dispatch-failure-ignored $L 's/rtj_append "\$id \$op dispatched \$cb" || {/rtj_append "$id $op dispatched $cb" || true || {/'
mut dispatch-not-open $L 's/^\t\t\tRTJ_DISP+="\$k"\$.\\n.$/\t\t\t:/'
mut other-boot-dispatch-open $L 's/^\t\telif \[ "\${dboot\[\$k\]}" = "\$cb" \]; then$/\t\telif true; then/'
mut write-mode-allows-dispatch $L 's/^\t\t\t\[ "\$mode" = restore \] && return 0$/\t\t\treturn 0/'
mut no-final-check $L 's/^rtj_final() { rtj_state "\$1" && \[ "\$RTJ_STATE" = clear \] && /rtj_final() { /;s/^\t\tif \[ "\$RTJ_STATE" = clear \]; then$/\t\tif true; then/'
mut read-marker-always $L 's/then cat \$RTJ_J \&\& printf/then cat $RTJ_J; printf/'
mut read-last-80 $L 's/then cat \$RTJ_J \&\& printf/then tail -n 80 $RTJ_J \&\& printf/'
mut append-sync-unchecked $L 's/^\t\[ "\${out##\*\$.\\n.}" = @rtj-ok \] || return 1$/\t:/'
mut append-no-readback $L 's/^\trtj_read \&\& grep -qxF -- "\$1" <<< "\$RTJ_LINES"$/\ttrue/'
mut alive-unknown-is-dead $L 's/^\t\[\[ \$1 =~ \^\[0-9\]+\$ \]\] || return 2$/\t[[ $1 =~ ^[0-9]+$ ]] || return 1/'
mut client-status-trusted $L "s/^\\trtj_adb 30 shell \"su -c 'setsid sh \\\$RTJ_OP .*\" >\\/dev\\/null 2>&1\$/& || return 1/"
mut ready-no-wait $L 's/^\t\t\tsleep "\$RTJ_POLL" ;;$/\t\t\treturn 0 ;;/'
mut bright-unchecked $L 's/^\t\t\[ "\$(rtj_bright_sha)" = "\$RTJ_RESTORE" \] || {/\t\ttrue || {/'
# the phone-side op (R15: the lock and the dispatch rules)
mut op-no-lock $O 's/^take || no busy 3$/take || true/'
mut op-breaks-live-lock $O 's/^\talive "\$lh" \&\& return 1$/\t:/;s/ \&\& ! alive "\$lh"; then rm -f/; then rm -f/'
mut op-lock-shell-only $O 's/^alive() { kill -0 "\$1" 2>\/dev\/null || kill -0 -- "-\$1" 2>\/dev\/null; }$/alive() { kill -0 "$1" 2>\/dev\/null; }/'
mut op-breaks-ownerless-lock $O 's/^\tcase "\$lh" in .*) return 1 ;; esac.*$/\t:/'
mut op-no-dispatch-ok $O 's/^0) no no-dispatch 3 ;;$/0) ;;/'
mut op-stale-boot-ok $O 's/if \[ "\$ja" = "\$bid" \]; then mine=1; else mine=2; fi/mine=1/'
mut op-duplicate-ok $O 's/^3) no duplicate 3 ;;$/3) ;;/'
mut op-cancel-ignored $O 's/^4) no cancelled 3 ;;$/4) ;;/'
mut op-not-superseded $O 's/^case "\$OPEN" in \*:A\*) no cancelled 3 ;; esac.*$/:/'
mut op-flash-no-conflict $O 's/^\t\[ "\$op" = restore \] || no conflict 3$/\t:/'
mut op-no-cancel-lines $O 's/^\t\tjput "\${x%\/\*} \${x#\*\/} cancelled \$id" || no journal 4$/\t\t:/'
mut op-start-unchecked $O 's/^jput "\$id \$op start \$\$ \$bid" || no journal 4$/jput "$id $op start $$ $bid" || true/'
mut op-jput-no-readback $O 's/^jput() { printf .%s\\n. "\$1" >> "\$J" \&\& sync \&\& grep -qxF -- "\$1" "\$J"; }$/jput() { printf "%s\\n" "$1" >> "$J"; }/'
mut op-no-source-check $O 's/^\[ "\$have" = "\$want" \] || fin "failed source-sha" 1$/:/'
# the hang restorer
mut rah-no-process-check $H 's/^  if \[\[ \$l =~ \$PROC_RE \]\]; then$/  if false; then/'
mut rah-accepts-any-id $H 's/^  unfinished) \[ "\$RTJ_WID" = "\$ACCEPT" \] ||/  unfinished) true ||/'
mut rah-no-wait-bound $H 's/^  \[ "\$up" = 1 \] || {/  true || {/'
mut rah-not-pinned $H 's/^RTJ_S=PHONE_SERIAL$/RTJ_S=/'
# (R15 B2) no same-boot override; --reboot-first; --status
mut rah-accepts-pending $H 's/^  reboot-pending) log "RECOVERY STILL ARMED: reboot \$RTJ_RID is pending on this boot: it cannot be accepted.*$/  reboot-pending) rtj_append "$RTJ_RID reboot resolved $CB"; log "journal: reboot $RTJ_RID closed as resolved (reviewed)" ;;/'
mut rah-reboot-any-id $H 's/^  \[\[ " \$RTJ_RPEND" == \*" \$REBOOT "\* \]\] || {/  true || {/'
mut rah-reboot-not-journaled $H 's/^  rtj_append "\$NR reboot pending \$OLD" || {/  true || {/'
mut rah-reboot-no-new-boot $H 's/^    \[\[ \$b =~ \$RTJ_BOOTID_RE \]\] \&\& \[ "\$b" != "\$OLD" \] \&\& { new=1; break; }$/    new=1; break/'
mut rah-status-ignores-journal $H 's/^  \[ "\$RTJ_STATE" = clear \] \&\& \[ "\$RH" = "\$RESTORE" \] \&\& {/  [ "$RH" = "$RESTORE" ] \&\& {/'
# run the prepared mutants, JOBS at a time
grep -v ' broken$' "$W/list" | xargs -P "$JOBS" -I{} bash -c 'd="$1/$2"; if timeout 1800 bash "$d/run-trial-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; then echo "SURVIVED $2"; touch "$d/survived"; fi' _ "$W" {}
total=$(wc -l < "$W/list"); killed=0
while read -r n rest; do
	[ "$rest" = broken ] && continue
	[ -e "$W/$n/survived" ] || killed=$((killed + 1))
done < "$W/list"
echo "run-trial-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

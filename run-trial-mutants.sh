#!/bin/bash
# Mutation check of run-trial-test.sh: each mutant of run-trial.sh, restore-after-hang.sh,
# rt-journal.sh or rt-op.sh (a safety-relevant line removed or weakened) must make the test fail.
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
# launch evidence and identity
mut boot0-unchecked $R 's/^\[\[ \$BOOT0 =~ \$BOOTID_RE \]\] || {/true || {/'
mut bytes0-ok $R 's/^  elif \[ "\${BASH_REMATCH\[1\]}" = 0 \]; then$/  elif false; then/'
mut probe-unchecked $R 's/^    if \[\[ \$CLINE != \*"probeSent=True"\* \]\]; then$/    if false; then/'
mut container-record-unchecked $R 's/^    elif ! grep -aqE "crownlte-diag: ROMRAM container outer_pid=\[0-9\]+ started".*; then$/    elif false; then/'
mut capture-rc-ignored $R 's/^\[ "\$CRC" = 0 \] || CAPFAIL=/true || CAPFAIL=/'
mut journal-not-checked $R 's/^rtj_append "\$RID preflight \$BOOT0" || {/true || {/'
mut rc2-lost $R 's/restore_recovery || { \[ "\$rc" = 2 \] || \[ "\$rc" = 6 \] || rc=3; }/restore_recovery || rc=3/'
mut no-archive $R 's/^  \[ -e "\$D\/\$f" \] && OLD="\$OLD \$f"$/  :/'
mut serial-not-pinned $R 's/^export ANDROID_SERIAL=\${ANDROID_SERIAL:-PHONE_SERIAL}$/:/'
# the journal library
mut other-boot-not-unfinished $L 's/if \[ "\$RTJ_WBOOT" != "\$cb" \]; then RTJ_STATE=unfinished/if false; then RTJ_STATE=unfinished/'
mut running-ignored $L 's/elif rtj_alive "\$RTJ_WPID"; then RTJ_STATE=running/elif false; then RTJ_STATE=running/'
mut alive-shell-only $L 's/kill -0 \$1 2>\/dev\/null || kill -0 -- -\$1 2>\/dev\/null; echo alive=/kill -0 $1 2>\/dev\/null; echo alive=/'
mut pending-not-fence $L 's/\[ "\$RTJ_RBOOT" = "\$cb" \] && RTJ_STATE=reboot-pending || RTJ_STATE=reboot-happened/RTJ_STATE=reboot-happened/'
mut client-status-trusted $L "s/^\\trtj_adb 30 shell \"su -c 'setsid sh \\\$RTJ_OP .*\" >\\/dev\\/null 2>&1\$/& || return 1/"
mut ready-no-wait $L 's/^\t\t\tsleep "\$RTJ_POLL" ;;$/\t\t\treturn 0 ;;/'
mut bright-unchecked $L 's/^\t\t\[ "\$(rtj_bright_sha)" = "\$RTJ_RESTORE" \] || {/\t\ttrue || {/'
# the phone-side op
mut op-no-busy-check $O 's/^\t\techo "\$id \$op failed busy" >> "\$J"; sync; exit 3$/\t\t:/'
mut op-no-source-check $O 's/^\[ "\$have" = "\$want" \] || fin "failed source-sha" 1$/:/'
# the hang restorer
mut rah-no-process-check $H 's/^  if \[\[ \$l =~ \$PROC_RE \]\]; then$/  if false; then/'
mut rah-accepts-any-id $H 's/^  unfinished) \[ "\$RTJ_WID" = "\$ACCEPT" \] ||/  unfinished) true ||/'
mut rah-no-wait-bound $H 's/^\[ "\$up" = 1 \] || {/true || {/'
mut rah-not-pinned $H 's/^RTJ_S=PHONE_SERIAL$/RTJ_S=/'
# run the prepared mutants, JOBS at a time
grep -v ' broken$' "$W/list" | xargs -P "$JOBS" -I{} bash -c 'd="$1/$2"; if timeout 1800 bash "$d/run-trial-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; then echo "SURVIVED $2"; touch "$d/survived"; fi' _ "$W" {}
total=$(wc -l < "$W/list"); killed=0
while read -r n rest; do
	[ "$rest" = broken ] && continue
	[ -e "$W/$n/survived" ] || killed=$((killed + 1))
done < "$W/list"
echo "run-trial-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

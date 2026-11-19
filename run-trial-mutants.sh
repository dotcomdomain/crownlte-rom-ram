#!/bin/bash
# Mutation check of run-trial-test.sh: each mutant of run-trial.sh or restore-after-hang.sh (a
# safety-relevant line removed or weakened) must make the test fail.
# usage: run-trial-mutants.sh <dir with the scripts and the test> <empty workdir>
# Prints "run-trial-mutants: <killed>/<total> killed"; exit 1 unless all.
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
total=0; killed=0
# the unmutated test must pass here first, or every mutant would count as killed
mkdir -p "$W/baseline"; cp "$SRC/run-trial.sh" "$SRC/restore-after-hang.sh" "$SRC/run-trial-test.sh" "$W/baseline/"
bash "$W/baseline/run-trial-test.sh" "$W/baseline" "$W/baseline/tw" > "$W/baseline.log" 2>&1 ||
	{ echo "baseline FAILS: $(tail -3 "$W/baseline.log" | tr '\n' ' ')"; exit 1; }
echo "baseline: $(tail -1 "$W/baseline.log")"
mut() { # name file sed-expression: the expression must change the file
	local name=$1 f=$2 expr=$3 d=$W/$1
	total=$((total + 1))
	mkdir -p "$d"
	cp "$SRC/run-trial.sh" "$SRC/restore-after-hang.sh" "$SRC/run-trial-test.sh" "$d/"
	sed "$expr" "$SRC/$f" > "$d/$f"
	if cmp -s "$SRC/$f" "$d/$f"; then echo "BROKEN mutant $name: no change"; return; fi
	if timeout 900 bash "$d/run-trial-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; then
		echo "SURVIVED $name"
	else
		killed=$((killed + 1))
	fi
}
R=run-trial.sh
# S53: deferral of INT/TERM during a write or the reboot
mut no-deferral $R 's/^  if \[ -n "\$CRIT" \]; then$/  if false; then/'
mut no-stop-after-flash $R '0,/^stop_if_asked$/s/^stop_if_asked$/:/'
mut uncertain-ignored $R 's/^  \[ "\$UNCERTAIN" = 1 \] && {/  false \&\& {/'
mut flash-timeout-not-uncertain $R 's/^if \[ \$? = 124 \]; then$/if false; then/'
# S55: boot ids and launch evidence
mut boot0-unchecked $R 's/^\[\[ \$BOOT0 =~ \$BOOTID_RE \]\] || {/true || {/'
mut boot1-unreadable-ok $R 's/^if ! \[\[ \$BOOT1 =~ \$BOOTID_RE \]\]; then$/if false; then/'
mut bytes0-ok $R 's/^  elif \[ "\${BASH_REMATCH\[1\]}" = 0 \]; then$/  elif false; then/'
mut probe-unchecked $R 's/\[\[ \$CLINE == \*"probeSent="\* \]\] && \[\[ \$CLINE != \*"probeSent=True"\* \]\]/false/'
mut capture-rc-ignored $R 's/^\[ "\$CRC" = 0 \] || CAPFAIL=/true || CAPFAIL=/'
# S56: the reboot watch
mut no-reboot-watch $R 's/^if \[ "\$gone" = 0 \] && \[ "\$(boot_id)" = "\$BOOT0" \]; then$/if false; then/'
# exit codes and the existing behaviour
mut rc2-lost $R 's/restore_recovery || { \[ "\$rc" = 2 \] || rc=3; }/restore_recovery || rc=3/'
mut preflight-recovery-unchecked $R 's/^\[ "\$RH0" = "\$RESTORE" \] || {/true || {/'
mut bright-unchecked-before-restore $R '0,/^    bright_ok || {/s/^    bright_ok || {/    true || {/'
mut no-archive $R 's/^  \[ -e "\$D\/\$f" \] && OLD="\$OLD \$f"$/  :/'
mut serial-not-pinned $R 's/^export ANDROID_SERIAL=\${ANDROID_SERIAL:-PHONE_SERIAL}$/:/'
# restore-after-hang.sh
H=restore-after-hang.sh
mut rah-bright-unchecked $H 's/^  \[ "\$BH" = "\$RESTORE" \] || {/  true || {/'
mut rah-no-wait-bound $H 's/^\[ "\$up" = 1 \] || {/true || {/'
mut rah-not-pinned $H 's/ -s PHONE_SERIAL "\$@"/ "$@"/'
echo "run-trial-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

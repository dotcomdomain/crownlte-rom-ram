#!/bin/bash
# Mutation check of modem-m1-dumps-test.sh: each mutant of modem-m1-dumps.sh
# (a safety-relevant line removed or weakened) must make the test fail.
# usage: modem-m1-dumps-mutants.sh <romram-src> <empty workdir> [<parallel tests, default 1>]
# Prints "modem-m1-dumps-mutants: <killed>/<total> killed"; exit 1 unless all.
# Each mutant's test output stays in <workdir>/<mutant>/test.log (its FAIL lines show what
# killed it).
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
JOBS=${3:-1}
total=0; killed=0; names=()
# the unmutated test must pass here first, or every mutant would count as killed
mkdir -p "$W/baseline"; cp "$SRC/modem-m1-dumps.sh" "$SRC/modem-m1-dumps-test.sh" "$W/baseline/"
bash "$W/baseline/modem-m1-dumps-test.sh" "$W/baseline" "$W/baseline/tw" > "$W/baseline.log" 2>&1 ||
	{ echo "baseline FAILS: $(tail -3 "$W/baseline.log" | tr '\n' ' ')"; exit 1; }
echo "baseline: $(tail -1 "$W/baseline.log")"
mut() { # name sed-expression: the expression must change the script
	local name=$1 expr=$2 d=$W/$1
	total=$((total + 1))
	mkdir -p "$d"
	cp "$SRC/modem-m1-dumps-test.sh" "$d/"
	sed "$expr" "$SRC/modem-m1-dumps.sh" > "$d/modem-m1-dumps.sh"
	if cmp -s "$SRC/modem-m1-dumps.sh" "$d/modem-m1-dumps.sh"; then
		echo "BROKEN mutant $name: no change"; return
	fi
	names+=("$name")
	run_one "$d" &
	while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
}
run_one() { # $1 mutant dir: its result (killed or survived) in $1/result
	if bash "$1/modem-m1-dumps-test.sh" "$1" "$1/tw" > "$1/test.log" 2>&1; then
		echo survived > "$1/result"
	else
		echo killed > "$1/result"
	fi
}
CYG=; [ -e "/proc/$$/winpid" ] && CYG=1	# Git Bash (Cygwin /proc): Windows pids exist
# transport (S34)
mut unpinned 's/"\$CT" "\$A" -s "\$E" "\$@"/"$CT" "$A" "$@"/'
mut keeps-android-serial 's/^unset ANDROID_SERIAL$/:/; s/"\$CT" "\$A" -s "\$E" "\$@"/"$CT" "$A" "$@"/'
mut usb49-allowed 's/if \[ "\$E" = "\$USB49" \] || ! \[\[/if ! [[ $E = "$USB49" || /'
mut any-endpoint 's/):5555\$ \]\]/):5555$|. ]]/'
mut helper-rc-ignored 's/\[ "\$hrc" = 0 \] ||/true ||/'
# identity before root (S42)
mut helper-root 's/-CallTimeoutSec 30 > /-CallTimeoutSec 30 -Root > /'
mut helper-calls-unbounded 's/ -CallTimeoutSec 30 > / > /'
mut pre-root-model-unchecked 's/\[ "\$IDM" = 1 \] ||/true ||/'
mut pre-root-kernel-unchecked 's/\[\[ \$IDK == 6\.12\.\* \]\] ||/true ||/'
mut post-root-boot-unchecked 's/\[ "\$IDB" = "\$B" \] && //'
mut always-root 's/if \[ "\$IDU" = 0 \]; then/if false; then/'
mut no-root-at-all 's/^\tat root >> "\$L" 2>&1$/\t:/'
# the phone-side guard of every command (S42). The host-side header check
# (HDR_RE) is defence in depth behind it: weakening HDR_RE alone is an
# equivalent mutant while the guard skips the payload, so it is not listed.
mut guard-no-kernel 's/ && case "\$k" in 6\.12\.\*) true ;; \*) false ;; esac; then/; then/'
mut guard-no-boot 's/ && \[ "\$b" = "\$want_b" \]//'
mut guard-no-uid 's/ && \[ "\$i" = 0 \]//'
mut guard-no-model 's/if \[ "\$mm" = 1 \] && /if /'
mut dump-unguarded 's/^DUMP="\$(pre "\$B")\$HEAD; \$GUARD"/DUMP="$(pre "$B")$HEAD; if true; then"/'
mut sample-unguarded 's/^SAMPLE="\$(pre "\$B")\$HEAD; \$GUARD"/SAMPLE="$(pre "$B")$HEAD; if true; then"/'
mut no-identity-stop 's/if \[\[ \$L1 == "@m1d model_ok="\* \]\] && ! hdr_ok "\$K"; then/if false; then/'
# dumps
mut no-cat-rc-check 's/{ \[ "\$crc" = 124 \] || \[ "\$crc" = 0 \]; } && //'
mut empty-dump-ok 's/\[ "\$nrec" -gt 0 \] && kok=1/kok=1/'
mut no-drop-warn 's/\[ "\$drop" -gt "\$prev_drop" \]/false/'
mut no-first-drop-warn 's/\[ -z "\$prev_drop" \] && \[ "\$drop" -gt 0 \]/false/'
mut no-gap-warn 's/\[ "\$first" -gt \$((prev_last + 1)) \]/false/'
mut no-disconnect-stop 's/if \[ "\$st" != device \]; then/if false; then/'
mut no-bad-limit 's/\[ "\$bad" -ge 3 \]/false/'
mut rc0-without-dump 's/^exit 2$/exit 0/'
# samples (S41)
mut no-sample-end-check 's/hdr_ok "\$S" && \[ "\$send" = 1 \] && /hdr_ok "$S" \&\& /'
mut sample-irq-not-required 's/ && \[ "\$mrows" -gt 0 \] && sok=1/ \&\& sok=1/'
mut sample-any-irq-row 's/\[ "\$mrows" -gt 0 \] && sok=1/[ "$rows" -gt 0 ] \&\& sok=1/'
mut pair-validity-unchecked 's/ || \[ "\$dn" -lt 0 \]//'
mut pair-not-online 's/\[ "\$pms" = ONLINE \] && \[ "\$ms" = ONLINE \]/true/'
# INT/TERM (R12 S50)
mut no-term-cleanup "s/^trap 'on_signal TERM 143' TERM\$/:/"
mut no-int-cleanup "s/^trap 'on_signal INT 130' INT\$/:/"
mut signal-no-disconnect 's/^\t\ttimeout -k "\$KA" "\$QT" "\$A" disconnect "\$E" > "\$O\/adb-disconnect.txt" 2>&1; rc=\$?$/\t\t: > "$O\/adb-disconnect.txt"; rc=0/'
mut discovery-endpoint-not-recovered 's/\[\[ \$l =~ \$NCM_RE \]\] && E=\$l; }/:; }/'
mut calls-in-foreground 's/^bg() { "\$@" & CHILD=\$!; wait "\$CHILD"; local rc=\$?; CHILD=; return "\$rc"; }$/bg() { "$@"; }/'
mut sample-state-not-checked 's/ && \[\[ \$ms =~ \^\[A-Z\]\[A-Z_\]\*\$ \]\]//'
mut no-storm-warn 's/\[ \$((dn \* 100)) -ge \$((1000 \* dcs)) \]/false/'
mut no-five 's/-ge 300 \]; then/-ge 3000 ]; then/'
# budgets (S43) and run directories
mut no-budget-stop 's/if \[ "\$left" -le 0 \]; then reason/if false; then reason/'
mut sleep-uncapped 's/\[ "\$wait_s" -gt "\$left" \] && wait_s=\$left/:/'
mut overwrite-series 's/\[ -e "\$RUN\/m1-adb\$s" \] && continue/:/'
mut no-run-dir-check 's/case "\$b" in run-\*) ;;/case x in x) ;;/'
# R13 S60-S62
mut storm-threshold-strict 's/\[ \$((dn \* 100)) -ge \$((1000 \* dcs)) \]/[ $((dn * 100)) -gt $((1000 * dcs)) ]/'
mut root-on-endpoint 's/^\tat root >> /\ta root >> /'
mut ident-on-endpoint 's/^\tat shell "\$(pre .*)\$HEAD"/\ta shell "$(pre "")$HEAD"/'
mut no-tid-reacquire 's/^\ttid_of || { note "refused: adb lists no transport id for \$E after adb root"; quit 1; }$/\t:/'
mut helperfail-no-cleanup 's/; E=; drop_endpoint; write_summary; exit 1; }/; write_summary; exit 1; }/'
# R17 S80: hard bounds (KILL after the TERM) on every external call
mut no-kill-after 's/^KA=5\t/KA=0\t/'
mut helper-no-kill-after 's/bg timeout -k "\$KA" \$((WAIT + SLACK))/bg timeout $((WAIT + SLACK))/'
mut shell-no-kill-after 's/^a() { bg timeout -k "\$KA" "\$CT"/a() { bg timeout "$CT"/'
mut ident-no-kill-after 's/^at() { bg timeout -k "\$KA" "\$CT"/at() { bg timeout "$CT"/'
mut devices-no-kill-after 's/bg timeout -k "\$KA" "\$QT" "\$A" devices/bg timeout "$QT" "$A" devices/'
mut getstate-no-kill-after 's/bg timeout -k "\$KA" "\$QT" "\$A" -s "\$E" get-state/bg timeout "$QT" "$A" -s "$E" get-state/'
mut disconnect-no-kill-after 's/^\t\ttimeout -k "\$KA" "\$QT" "\$A" disconnect/\t\ttimeout "$QT" "$A" disconnect/'
mut connect-no-kill-after 's/bg timeout -k "\$KA" "\$QT" "\$A" connect/bg timeout "$QT" "$A" connect/'
# adb output read through a pipe again: a leftover grandchild holding it blocks the collector
mut devices-through-pipe '/^\tbg timeout -k "\$KA" "\$QT" "\$A" devices -l/d; s/^\tdone < "\$O\/adb-devices.txt"$/\tdone < <(timeout -k "$KA" "$QT" "$A" devices -l 2>\/dev\/null)/'
mut getstate-through-pipe 's/^\t\tbg timeout -k "\$KA" "\$QT" "\$A" -s "\$E" get-state > "\$O\/adb-get-state.txt" 2>\/dev\/null$/\t\tst=$(timeout -k "$KA" "$QT" "$A" -s "$E" get-state 2>\/dev\/null); echo "$st" > "$O\/adb-get-state.txt"/'
mut disconnect-through-pipe 's/^\t\ttimeout -k "\$KA" "\$QT" "\$A" disconnect "\$E" > "\$O\/adb-disconnect.txt" 2>&1; rc=\$?$/\t\tx=$(timeout -k "$KA" "$QT" "$A" disconnect "$E" 2>\&1); rc=$?; echo "$x" > "$O\/adb-disconnect.txt"/'
# R17 S80: the bounded process-tree cleanup on INT/TERM. (The bounded settle wait of an
# in-flight connect is defence in depth behind the connect's own hard bound: `wait` there
# instead is an equivalent mutant, so it is not listed.)
mut tree-root-only 's/for q in \${kids\[\$p\]:-}; do todo+=("\$q"); done/:/'
mut tree-after-settle 's/^\t\tTREE=(); tree_of "\$CHILD"\t/\t\tTREE=()\t/; s/^\t\tstop_tree\t/\t\ttree_of "$CHILD"; stop_tree\t/'
mut no-grow 's/^grow() {$/grow() { return 0/'
mut no-term-to-tree 's/do member_alive "\$m" && kill -TERM/do false \&\& kill -TERM/'
mut grace-unbounded 's/\[ "\$SECONDS" -ge "\$t" \] && break/:/'
mut no-kill-after-grace 's/member_alive "\$m" && { kill -KILL/false \&\& { kill -KILL/'
mut taskkill-cygwin-pid 's/\[\[ \$w =~ \^\[1-9\]\[0-9\]\*\$ \]\] && wp+=(\/PID "\$w")/wp+=(\/PID "${m%%:*}")/'
# observable only where the test can see them: a failed winpid mapping only on Linux (no
# winpid at all there); taskkill itself only on Git Bash
[ -z "$CYG" ] && mut taskkill-unmapped-fallback 's/\[\[ \$w =~ \^\[1-9\]\[0-9\]\*\$ \]\] && wp+=(\/PID "\$w")/wp+=(\/PID "${w:-${m%%:*}}")/'
[ -n "$CYG" ] && mut taskkill-no-tree 's/"\${wp\[@\]}" \/T \/F/"${wp[@]}" \/F/'
[ -n "$CYG" ] && mut no-taskkill 's/^\t\ttimeout -k "\$KA" 10 "\$TASKKILL"/\t\t: "$TASKKILL"/'
wait
for name in "${names[@]}"; do
	r=; [ -e "$W/$name/result" ] && read -r r < "$W/$name/result"
	if [ "$r" = killed ]; then killed=$((killed + 1)); else echo "SURVIVED $name"; fi
done
echo "modem-m1-dumps-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

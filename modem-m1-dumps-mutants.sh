#!/bin/bash
# Mutation check of modem-m1-dumps-test.sh: each mutant of modem-m1-dumps.sh
# (a safety-relevant line removed or weakened) must make the test fail.
# usage: modem-m1-dumps-mutants.sh <romram-src> <empty workdir>
# Prints "modem-m1-dumps-mutants: <killed>/<total> killed"; exit 1 unless all.
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
total=0; killed=0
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
	if bash "$d/modem-m1-dumps-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; then
		echo "SURVIVED $name"
	else
		killed=$((killed + 1))
	fi
}
# transport (S34)
mut unpinned 's/timeout 40 "\$A" -s "\$E" "\$@"/timeout 40 "$A" "$@"/'
mut keeps-android-serial 's/^unset ANDROID_SERIAL$/:/; s/timeout 40 "\$A" -s "\$E" "\$@"/timeout 40 "$A" "$@"/'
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
mut signal-no-disconnect 's/^\t\tout=\$(timeout 20 "\$A" disconnect "\$E" 2>&1); rc=\$?$/\t\tout=skipped; rc=0/'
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
echo "modem-m1-dumps-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

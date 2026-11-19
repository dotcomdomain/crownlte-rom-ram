#!/bin/bash
# Mutation check for modem-m1-run-test.sh: every mutant of modem-m1-run.sh
# (the M1 wrapper's RECOVERY handling, Sol R3 S10) must make the test FAIL.
# usage: modem-m1-run-mutants.sh <romram-src> <workdir>
set -u
SRC=$(cd "$1" && pwd); W=$2
mkdir -p "$W/src"
W=$(cd "$W" && pwd)
k=0
run() { # $1: dir with modem-m1-run.sh and the test
	k=$((k + 1))
	timeout 300 bash "$1/modem-m1-run-test.sh" "$1" "$W/t.$k" > "$W/run.log" 2>&1
}
cp "$SRC/modem-m1-run.sh" "$SRC/modem-m1-run-test.sh" "$W/src/"
run "$W/src" || { echo "baseline FAILS"; cat "$W/run.log"; exit 1; }
echo "baseline: $(tail -1 "$W/run.log")"
MUT=(
'rc-not-propagated|s/\nexit "\$rc"\t# on_exit/\nexit 0\t# on_exit/'
'no-verify-at-exit|s/\telif \[ "\$ARMED" = 1 \]; then\n\t\tverify_recovery/\telif false; then\n\t\tverify_recovery/'
'verify-trusts-run-trial|s/\t\trh=\$\(recovery_sha\)/\t\trh=\$RESTORE/'
'armed-cleared-after-run-trial|s/\nCHILD=\nrm -f "\$PATCHED"/\nCHILD=\nARMED=0\nrm -f "\$PATCHED"/'
'never-armed|s/\nARMED=1\n"\$RT"/\n"\$RT"/'
'no-term-trap|s/\ntrap .log "terminated \(TERM\)"; exit 143. TERM//'
'no-int-trap|s/\ntrap .log "interrupted \(INT\)"; exit 130. INT//'
'child-not-stopped|s/\t\tkill -TERM "\$CHILD" 2>\/dev\/null\n//'
'run-trial-in-foreground|s/"\$RT" "\$RUN" "\$SECS" "\$CAP" &\nCHILD=\$!\nwait "\$CHILD"/"\$RT" "\$RUN" "\$SECS" "\$CAP"/'
'patched-kept-on-exit|s/\t\[ -n "\$PATCHED" \] && rm -f "\$PATCHED"\n//'
'patched-kept-after-run|s/\nrm -f "\$PATCHED"\nPATCHED=\n/\nPATCHED=\n/'
'restore-off-4.9|s/\tif ! on_49; then\n/\tif false; then\n/'
'kernel-not-checked|s/4\.9\.\*\) return 0 ;; \*\) return 1 ;;/*) return 0 ;;/'
'bright-not-checked|s/\t\tif \[ "\$bh" != "\$RESTORE" \]; then/\t\tif false; then/'
'single-restore-attempt|s/for try in 0 1 2 3; do/for try in 0 3; do/'
'armed-reported-as-clean|s/RESULT: rc=\$rc; RECOVERY MAY STILL BE ARMED/RESULT: rc=\$rc; RECOVERY not armed/'
'run-trial-unchecked|s/\ngrep -q "RECOVERY STILL ARMED" "\$RT" \|\|[^\n]*//'
'restore-image-unchecked|s/\ngrep -q "\^RESTORE=\$RESTORE\\\$" "\$RT" \|\|[^\n]*//'
'recovery-not-checked-before|s/if \[ "\$\(recovery_sha\)" = "\$RESTORE" \]; then\n\tVERIFIED=1/if true; then\n\tVERIFIED=1/'
'r4-result-from-armed-only|s/\telif \[ "\$VERIFIED" = 1 \] && \[ "\$ARMED" = 0 \]; then/\telif [ "\$ARMED" = 0 ]; then/'
'r4-verified-from-start|s/\nVERIFIED=0\t# 1: this/\nVERIFIED=1\t# 1: this/'
'r4-preflight-auto-restore|s/\tlog "RECOVERY is not the normal image before the trial: refusing/\tverify_recovery\n\tlog "RECOVERY is not the normal image before the trial: refusing/'
'r4-verify-success-not-recorded|s/\t\t\tARMED=0\n\t\t\tVERIFIED=1\n/\t\t\tARMED=0\n/'
'single-nv-sample|s/\[ "\$R1" = "\$R2" \] \|\|/[ "\$R1" = "\$R1" ] ||/'
'go-gate-dropped|s/\n\[ "\$\{M1_GO:-\}" = 1 \] \|\|[^\n]*//'
'record-not-written|s/\ndd if="\$RUN\/nvref.rec" of="\$PATCHED"[^\n]*//'
'clean-exit-stays-armed-quiet|s/\t\t\tARMED=0\n\t\t\tVERIFIED=1\n\t\t\tlog "RECOVERY verified/\t\t\tVERIFIED=1\n\t\t\tlog "RECOVERY verified/'
'hash-printed|s/sha256 kept out of logs\)"/sha256 \$NVSHA)"/'
'r11-serial-not-pinned|s/\nexport ANDROID_SERIAL=PHONE_SERIAL\t[^\n]*//'
'r12-capture-hash-unchecked|s/\[ "\$\(sha256sum < "\$CAP" \| cut -c1-64\)" = "\$CAPSHA" \] \|\|/true ||/'
'r12-third-argument-accepted|s/\[ \$# -le 2 \] \|\|/true ||/'
'r12-rc4-not-reported|s/\n4\) log "M1 DID NOT RUN[^\n]*//'
'r13-inflight-ignored|s/if \[ "\$ARMED" = 1 \] && in_flight; then/if false; then/'
'r13-uncertain-not-inflight|s/-\(start\|uncertain\)\$/-(start)\$/'
'r13-start-unchecked|s/if \[ "\$rc" = 0 \] && ! grep -q "PROBE \+ ROMRAM-START sent"/if false \&\& ! grep -q "PROBE + ROMRAM-START sent"/'
'r11-capture-secs-unchecked|s/\[ "\$SECS" -ge 700 \] && \[ "\$SECS" -le 900 \] \|\|/true ||/'
)
n=0; c=0
for m in "${MUT[@]}"; do
	name=${m%%|*}; e=${m#*|}; n=$((n + 1))
	mkdir -p "$W/m.$n"
	cp "$SRC/modem-m1-run.sh" "$SRC/modem-m1-run-test.sh" "$W/m.$n/"
	perl -0pi -e "$e" "$W/m.$n/modem-m1-run.sh"
	if cmp -s "$SRC/modem-m1-run.sh" "$W/m.$n/modem-m1-run.sh"; then echo "MUTANT $name: NOT APPLIED"; continue; fi
	if run "$W/m.$n"; then echo "MUTANT $name: SURVIVED"; else c=$((c + 1)); echo "MUTANT $name: caught ($(tail -1 "$W/run.log"))"; fi
done
echo "modem-m1-run-mutants: $c/$n caught"
[ $c -eq $n ]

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
cp "$SRC/modem-m1-run.sh" "$SRC/modem-m1-run-test.sh" "$SRC/rt-journal.sh" "$SRC/rt-op.sh" "$W/src/"
run "$W/src" || { echo "baseline FAILS"; cat "$W/run.log"; exit 1; }
echo "baseline: $(tail -1 "$W/run.log")"
# (R17) four mutants for S78/S79/S80; four patterns follow the round-17 lines.
# (R17b) two mutants for the fenced verification (preflight, final); two patterns follow the
# round-17b lines.
# (R14) r13-uncertain-not-inflight is dropped: in_flight (trial-progress.log) only logs now; the
# phone journal decides, and the journal mutants are in run-trial-mutants.sh.
MUT=(
'rc-not-propagated|s/\nexit "\$rc"\t# on_exit/\nexit 0\t# on_exit/'
'armed-cleared-after-run-trial|s/\nCHILD=\nrm -f "\$PATCHED"/\nCHILD=\nARMED=0\nrm -f "\$PATCHED"/'
'never-armed|s/\nARMED=1; TRIAL=1\n/\nTRIAL=1\n/'
'no-term-trap|s/\ntrap .log "terminated \(TERM\)"; exit 143. TERM//'
'no-int-trap|s/\ntrap .log "interrupted \(INT\)"; exit 130. INT//'
'child-not-stopped|s/\t\tkill -TERM "\$CHILD" 2>\/dev\/null\n//'
'run-trial-in-foreground|s/"\$RT" "\$RUN" "\$SECS" "\$CAP" "\$IMGSHA" &\nCHILD=\$!\nwait "\$CHILD"/"\$RT" "\$RUN" "\$SECS" "\$CAP" "\$IMGSHA"/'
'patched-kept-on-exit|s/\t\[ -n "\$PATCHED" \] && rm -f "\$PATCHED"\n//'
'patched-kept-after-run|s/\nrm -f "\$PATCHED"\nPATCHED=\n/\nPATCHED=\n/'
'restore-off-4.9|s/\tif ! on_49; then\n/\tif false; then\n/'
'kernel-not-checked|s/4\.9\.\*\) return 0 ;; \*\) return 1 ;;/*) return 0 ;;/'
'armed-reported-as-clean|s/RESULT: rc=\$rc; RECOVERY MAY STILL BE ARMED/RESULT: rc=\$rc; RECOVERY not armed/'
'run-trial-unchecked|s/\ngrep -q "RECOVERY STILL ARMED" "\$RT" \|\|[^\n]*//'
'restore-image-unchecked|s/\ngrep -q "\^RESTORE=\$RESTORE\\\$" "\$RT" \|\|[^\n]*//'
'recovery-not-checked-before|s/if rtj_ready "\$PCB" && rtj_final "\$PCB"; then\n\tVERIFIED=1/if true; then\n\tVERIFIED=1/'
'r17b-preflight-unfenced|s/if rtj_ready "\$PCB" && rtj_final "\$PCB"; then\n\tVERIFIED=1/if [ "\$(recovery_sha)" = "\$RESTORE" ]; then\n\tVERIFIED=1/'
'r4-result-from-armed-only|s/\telif \[ "\$VERIFIED" = 1 \] && \[ "\$ARMED" = 0 \]; then/\telif [ "\$ARMED" = 0 ]; then/'
'r4-verified-from-start|s/\nVERIFIED=0\t# 1: this/\nVERIFIED=1\t# 1: this/'
'r4-preflight-auto-restore|s/\tlog "RECOVERY is not the normal image before the trial: refusing/\tverify_recovery\n\tlog "RECOVERY is not the normal image before the trial: refusing/'
'single-nv-sample|s/\[ "\$R1" = "\$R2" \] \|\|/[ "\$R1" = "\$R1" ] ||/'
'go-gate-dropped|s/\n\[ "\$\{M1_GO:-\}" = 1 \] \|\|[^\n]*//'
'record-not-written|s/\ndd if="\$RUN\/nvref.rec" of="\$PATCHED"[^\n]*//'
'hash-printed|s/sha256 kept out of logs\)"/sha256 \$NVSHA)"/'
'r11-serial-not-pinned|s/\nexport ANDROID_SERIAL=PHONE_SERIAL\t[^\n]*//'
'r12-capture-hash-unchecked|s/\[ "\$\(sha256sum < "\$CAP" \| cut -c1-64\)" = "\$CAPSHA" \] \|\|/true ||/'
'r12-third-argument-accepted|s/\[ \$# -le 2 \] \|\|/true ||/'
'r12-rc4-not-reported|s/\n4\) log "M1 DID NOT RUN[^\n]*//'
'r13-start-unchecked|s/if \[ "\$rc" = 0 \] && ! grep -q "PROBE \+ ROMRAM-START sent"/if false \&\& ! grep -q "PROBE + ROMRAM-START sent"/'
'r11-capture-secs-unchecked|s/\[ "\$SECS" -ge 700 \] && \[ "\$SECS" -le 900 \] \|\|/true ||/'
'no-verify-at-exit|s/else verify_recovery \|\| \{ \[ "\$rc" = 0 \] && rc=3; \}; fi/else :; fi/'
'verify-trusts-restore|s/\tif \[ "\$rc" = 0 \] && \[ "\$RTJ_HASH" = "\$RESTORE" \]; then/\tif true; then/'
'r17b-final-unfenced|s/\trtj_restore m1w "\$cb"; rc=\$\?\n/\tif [ "\$(recovery_sha)" = "\$RESTORE" ]; then rc=0; RTJ_HASH=\$RESTORE; else rtj_restore m1w "\$cb"; rc=\$?; fi\n/'
'r4-verify-success-not-recorded|s/\t\tARMED=0\n\t\tVERIFIED=1\n/\t\tARMED=0\n/'
'clean-exit-stays-armed-quiet|s/\t\tARMED=0\n\t\tVERIFIED=1\n\t\tlog "RECOVERY verified/\t\tVERIFIED=1\n\t\tlog "RECOVERY verified/'
'r14-journal-fence-ignored|s/\t\t\[ "\$ARMED" = 1 \] && \[ "\$VFENCE" = 1 \] && INFLIGHT=1/\t\t:/'
'r14-library-unchecked|s/\[ "\$RTLIB" = 1 \] \|\| \{ log "refused: /true || { log "refused: /'
'r17-exit-not-from-verification|s/if \[ "\$TRIAL" = 1 \] && ! \{/if false \&\& ! {/'
'r17-child-wait-unbounded|s/while kill -0 "\$CHILD" 2>\/dev\/null && \[ "\$SECONDS" -lt "\$dl" \]; do sleep 1; done/while kill -0 "\$CHILD" 2>\/dev\/null; do sleep 1; done/'
'r17-verify-beside-child|s/if \[ "\$CHILDLEFT" = 1 \]; then VFENCE=1/if false; then VFENCE=1/'
'r17-no-digests|s/EXPECT_CAP_SHA256=\$CAPSHA "\$RT" "\$RUN" "\$SECS" "\$CAP" "\$IMGSHA" &/"\$RT" "\$RUN" "\$SECS" "\$CAP" &/'
'r14-unbounded-calls|s/ba\(\) \{ local t=\$1; shift; timeout -k 5 "\$t" "\$A" "\$@"; \}/ba() { local t=\$1; shift; "\$A" "\$@"; }/'
)
n=0; c=0
for m in "${MUT[@]}"; do
	name=${m%%|*}; e=${m#*|}; n=$((n + 1))
	mkdir -p "$W/m.$n"
	cp "$SRC/modem-m1-run.sh" "$SRC/modem-m1-run-test.sh" "$SRC/rt-journal.sh" "$SRC/rt-op.sh" "$W/m.$n/"
	perl -0pi -e "$e" "$W/m.$n/modem-m1-run.sh"
	if cmp -s "$SRC/modem-m1-run.sh" "$W/m.$n/modem-m1-run.sh"; then echo "MUTANT $name: NOT APPLIED"; continue; fi
	if run "$W/m.$n"; then echo "MUTANT $name: SURVIVED"; else c=$((c + 1)); echo "MUTANT $name: caught ($(tail -1 "$W/run.log"))"; fi
done
echo "modem-m1-run-mutants: $c/$n caught"
[ $c -eq $n ]

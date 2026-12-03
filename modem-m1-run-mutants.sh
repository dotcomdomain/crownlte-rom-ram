#!/bin/bash
# Mutation check for modem-m1-run-test.sh: every mutant of modem-m1-run.sh
# (the M1 wrapper's RECOVERY handling, Sol R3 S10) must make the test FAIL.
# usage: modem-m1-run-mutants.sh <romram-src> <workdir>
#   (MUT_WATCHDOG=<seconds>, 1-86400: the time limit of the baseline and of each mutant, default
#   1200 s; timeout sends TERM then)
set -u
MUT_WATCHDOG=${MUT_WATCHDOG-1200}
# whole seconds, 1 to 86400 (leading zeros dropped), checked before any work
if [[ $MUT_WATCHDOG =~ ^0*([0-9]{1,9})$ ]]; then MUT_WATCHDOG=$((10#${BASH_REMATCH[1]})); else MUT_WATCHDOG=0; fi
if [ "$MUT_WATCHDOG" -lt 1 ] || [ "$MUT_WATCHDOG" -gt 86400 ]; then
	echo "MUT_WATCHDOG must be a whole number of seconds from 1 to 86400" >&2
	exit 1
fi
SRC=$(cd "$1" && pwd); W=$2
mkdir -p "$W/src"
W=$(cd "$W" && pwd)
JOBS=${JOBS:-6}
run() { # $1: dir with modem-m1-run.sh and the test (its log: $1/run.log)
	timeout "$MUT_WATCHDOG" bash "$1/modem-m1-run-test.sh" "$1" "$1/t" > "$1/run.log" 2>&1
}
cp "$SRC/modem-m1-run.sh" "$SRC/modem-m1-run-test.sh" "$SRC/modem-m1-make-record.sh" "$SRC/rt-journal.sh" "$SRC/rt-op.sh" "$W/src/"
run "$W/src" || { echo "baseline FAILS"; cat "$W/src/run.log"; exit 1; }
echo "baseline: $(tail -1 "$W/src/run.log")"
# (R18c) signals held during the owner step (PB2), counted so that a second escalates (PS4).
# (R18b) the second signal forwarded as a TERM (P4), 3 only without a verified RECOVERY (P9), the
# recovery-update preflight (P2).
# (R17, R17b) S78-S80 and the fenced verifications; (R18, Sol R12-P) the owner lock, the final
# verdict printed last and never reused from the preflight (S101), the second signal forwarded and
# final (S103), the bounded waits (S104), --make-record moved out (S108). A mutant that leaves the
# file unchanged or does not parse fails this run. Not covered by a mutant (no test can schedule
# it): the signal deferral between starting run-trial.sh and recording its pid (LAUNCHING), and the
# outer deadline on the restore step (RTJ_DEADLINE; the library's own waits are bounded anyway).
# Equivalent, so not listed: removing on_exit's ESC guard ([ "$ESC" = 1 ] && exit 3): in the wrapper a
# second signal always arrives while on_exit already runs, and an exit inside the EXIT trap ends at once.
MUT=(
'r18f-child-wait-short|s/^(CHILDWAIT=.*:-)3600}/${1}2400}/m'
'r18e-refusal-result-not-final|s/\n\t\ttrap .. HUP INT TERM\t# the refusal result and exit status are decided//'
'r18d-childleft-verdict-not-final|s/\n\t\ttrap .. HUP INT TERM\t# the final verdict and exit status are decided//'
'rc-not-propagated|s/\nexit "\$rc"\t# on_exit/\nexit 0\t# on_exit/'
'armed-cleared-after-run-trial|s/\nCHILD=\nrm -f "\$PATCHED"/\nCHILD=\nARMED=0\nrm -f "\$PATCHED"/'
'never-armed|s/\nARMED=1\n/\n/'
'no-term-trap|s/\ntrap .on_sig TERM. TERM//'
'no-int-trap|s/\ntrap .on_sig INT. INT//'
'child-not-stopped|s/\{ kill -TERM "\$CHILD" 2>\/dev\/null; log "run-trial.sh \(pid/{ log "run-trial.sh (pid/'
'run-trial-in-foreground|s/ "\$IMGSHA" &\nCHILD=\$!/ "\$IMGSHA"\nCHILD=/'
'patched-kept-on-exit|s/\t\[ -n "\$PATCHED" \] && rm -f "\$PATCHED"\n//'
'patched-kept-after-run|s/\nrm -f "\$PATCHED"\nPATCHED=\n/\nPATCHED=\n/'
'restore-off-4.9|s/\ton_49 \|\| \{ log "restore step: the phone is not reachable/\ttrue || { log "restore step: the phone is not reachable/'
'kernel-not-checked|s/4\.9\.\*\) return 0 ;; \*\) return 1 ;;/*) return 0 ;;/'
'armed-reported-as-clean|s/\t\tlog "RESULT: rc=3; RECOVERY MAY BE ARMED \(see the final verdict below\)"\n\telse/\t\tlog "RESULT: rc=3; RECOVERY not armed (verified by the final verdict below)"\n\telse/'
'run-trial-unchecked|s/\ngrep -q "RECOVERY MAY BE ARMED" "\$RT" \|\|[^\n]*//'
'restore-image-unchecked|s/\ngrep -q "\^RESTORE=\$RESTORE\\\$" "\$RT" \|\|[^\n]*//'
'recovery-not-checked-before|s/\nrtj_ready "\$PCB" && rtj_final "\$PCB" \|\|\n/\ntrue ||\n/'
'r17b-preflight-unfenced|s/\nrtj_ready "\$PCB" && rtj_final "\$PCB" \|\|\n/\n[ "\$(rtj_recovery_sha)" = "\$RESTORE" ] ||\n/'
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
'r14-library-unchecked|s/\[ "\$RTLIB" = 1 \] \|\| \{ log "refused: /true || { log "refused: /'
'r14-unbounded-calls|s/\trtj_q 20 get-state && \[ "\$RTJ_Q" = device \] \|\| return 1/\t"\$A" get-state > \/dev\/null 2>&1 || return 1/'
'r17-no-digests|s/EXPECT_CAP_SHA256=\$CAPSHA "\$RT" "\$RUN" "\$SECS" "\$CAP" "\$IMGSHA" &/"\$RT" "\$RUN" "\$SECS" "\$CAP" &/'
'r17-exit-not-from-verification|s/\tif \[ "\$vr" != 0 \]; then\n\t\t\[ "\$rc" = 3 \]/\tif false; then\n\t\t[ "\$rc" = 3 ]/'
'r18-no-restore-step|s/\t\tRTJ_DEADLINE=\$EXDL restore_step\n//'
'r18-no-owner|s/\nrtj_own modem-m1-run \|\| \{/\ntrue || {/'
'r18-owner-not-inherited|s/EXPECT_CAP_SHA256=\$CAPSHA "\$RT"/EXPECT_CAP_SHA256=\$CAPSHA env -u RT_OWNER_TOKEN "\$RT"/'
'r18-preflight-reused|s/\tLOGF=\$vf rtj_verdict; vr=\$\?\n/\tif [ "\$ARMED" = 0 ]; then LOGF=\$vf log "RECOVERY restored (verified \$RESTORE)"; vr=0; else LOGF=\$vf rtj_verdict; vr=\$?; fi\n/'
'r18-verdict-not-last|s/LOGF=\$vf rtj_verdict/rtj_verdict/'
'r18-second-sig-not-forwarded|s/\t\t\tkill -TERM "\$CHILD" 2>\/dev\/null\t# \(R18b P4\)[^\n]*\n//'
'r18b-int-forwarded-as-int|s/\t\t\tkill -TERM "\$CHILD" 2>\/dev\/null\t# \(R18b P4\)[^\n]*/\t\t\tkill -"\$1" "\$CHILD" 2>\/dev\/null/'
'r18b-rc3-kept|s/; rc=1; fi\t# \(R18b P9\)/; fi\t# (R18b P9)/'
'r18b-no-updater-check|s/\nrtj_no_updater \|\| \{ log "refused: \$RTJ_WHY"; exit 1; \}[^\n]*//'
'r18c-own-not-deferred|s/\nLAUNCHING=1\nrtj_own modem-m1-run/\nrtj_own modem-m1-run/'
'r18c-pending-not-counted|s/ PENDN=\$\(\(PENDN \+ 1\)\);//'
'r18c-pending-second-dropped|s/\tif \[ "\$n" -ge 2 \]; then/\tif false; then/'
'r18-second-sig-goes-on|s/; rtj_cleanup\n\t\texit 3/; rtj_cleanup\n\t\tESC=0; return/'
'r18-trial-unbounded|s/\nwait_child "\$TDL" \|\| \{/\ntrue || {/'
'r18-exit-wait-unbounded|s/\t\tif wait_child "\$EXDL"; then/\t\twhile kill -0 "\$CHILD" 2>\/dev\/null; do sleep 1; done; if true; then/'
'r18-childleft-verified|s/\tif \[ "\$CHILDLEFT" = 1 \]; then\t/\tif false; then\t/'
'r18-nv-pause-foreground|s/\nnap "\$SAMPLE"\n/\nsleep "\$SAMPLE"\n/'
'r18-make-record-cli|s/\[ "\$D" != --make-record \] \|\|/[ "\$D" != --make-recordX ] ||/'
)
n=0; c=0; cw=0; bad=0; : > "$W/list"
for m in "${MUT[@]}"; do
	name=${m%%|*}; e=${m#*|}; n=$((n + 1))
	mkdir -p "$W/m.$n"
	cp "$SRC/modem-m1-run.sh" "$SRC/modem-m1-run-test.sh" "$SRC/modem-m1-make-record.sh" "$SRC/rt-journal.sh" "$SRC/rt-op.sh" "$W/m.$n/"
	perl -0pi -e "$e" "$W/m.$n/modem-m1-run.sh"
	if cmp -s "$SRC/modem-m1-run.sh" "$W/m.$n/modem-m1-run.sh"; then echo "MUTANT $name: NOT APPLIED"; bad=$((bad + 1)); continue; fi
	if ! bash -n "$W/m.$n/modem-m1-run.sh" 2>/dev/null; then echo "MUTANT $name: DOES NOT PARSE"; bad=$((bad + 1)); continue; fi
	echo "$n $name" >> "$W/list"
done
# (R18 S110) run JOBS at a time; each mutant ends SURVIVED (test passed), ASSERT (a failed check),
# WATCHDOG (timeout exited 124 or 137) or a harness error; the run passes only if every mutant is
# ASSERT
export W
cut -d' ' -f1 "$W/list" | xargs -P "$JOBS" -I{} bash -c '
	d="$W/m.$1"; timeout "$2" bash "$d/modem-m1-run-test.sh" "$d" "$d/t" > "$d/run.log" 2>&1; rc=$?
	if [ "$rc" = 0 ]; then c=SURVIVED
	elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then c=WATCHDOG
	elif grep -q "^FAIL \[" "$d/run.log"; then c=ASSERT
	else c="HARNESS rc $rc"; fi
	echo "$c" > "$d/class"' _ {} "$MUT_WATCHDOG"
while read -r k name; do
	cl=$(cat "$W/m.$k/class" 2>/dev/null)
	case "$cl" in
	SURVIVED) echo "MUTANT $name: SURVIVED" ;;
	WATCHDOG) c=$((c + 1)); cw=$((cw + 1)); echo "MUTANT $name: caught by the watchdog" ;;
	ASSERT) c=$((c + 1)); echo "MUTANT $name: caught ($(grep -m1 "^FAIL \[" "$W/m.$k/run.log" | cut -c1-160))" ;;
	*) bad=$((bad + 1)); echo "MUTANT $name: HARNESS ERROR (${cl:-no result}, no failed check): $(tail -2 "$W/m.$k/run.log" | tr "\n" " " | cut -c1-200)" ;;
	esac
done < "$W/list"
echo "modem-m1-run-mutants: $c/$n caught ($cw by the watchdog); harness errors or broken mutants: $bad"
[ $c -eq $n ] && [ $cw = 0 ] && [ $bad = 0 ]

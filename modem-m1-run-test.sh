#!/bin/bash
# Host test of modem-m1-run.sh (Sol R3 S10) against a mocked phone: a fake
# adb that keeps the phone's state in files, and fake run-trial.sh scripts
# with selectable behaviours. No phone, no adb, no real image. (R17) The fake
# phone runs the REAL rt-op.sh (its journal, its validator, its restore) with
# the phone's paths mapped to the state files. (R17b, Sol R11) A competing flash dispatched and
# in flight at this script's own RECOVERY read (race_read = the read's number).
# usage: modem-m1-run-test.sh <romram-src> <empty workdir>
# Prints "modem-m1-run-test: PASS <n> checks".
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
WR=$SRC/modem-m1-run.sh
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
NVSHA=1111111111111111111111111111111111111111111111111111111111111111
checks=0; fails=0; n=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; }

# ---- the fake phone ---------------------------------------------------------
cat > "$W/adb" <<'EOF'
#!/bin/bash
# fake adb: state in $PHONE (online, kernel, recovery, bright, nv, nv2, dd_works)
P=$PHONE
echo "adb $*" >> "$P/calls.log"
echo "${ANDROID_SERIAL-unset}" >> "$P/serial.log"	# R11: every call pinned to the 4.9 phone
case "$1" in
get-state) [ -e "$P/hang_getstate" ] && sleep 100; [ -e "$P/online" ] && { echo device; exit 0; }; echo "error: no devices" >&2; exit 1 ;;
push) src=${2//\\//}; sha256sum < "$src" | cut -c1-64 > "$P/opsha"; echo "1 file pushed" ;;
shell)
	[ -e "$P/online" ] || exit 1
	[ "$2" = uname ] && { cat "$P/kernel"; exit 0; }
	c="${*:2}"
	case "$c" in
	"cat /proc/sys/kernel/random/boot_id") cat "$P/boot" ;;
	*"sha256sum /data/local/tmp/rt-op.sh"*) [ -e "$P/opsha" ] && echo "$(cat "$P/opsha")  /data/local/tmp/rt-op.sh" ;;
	# (R17) rt-op.sh runs for real: its subcommands, and its detached launches
	*"setsid sh /data/local/tmp/rt-op.sh exec "*)
		a=${c#*rt-op.sh exec }; a=${a%% </dev/null*}; a=${a%\'}; read -r op id b src sha <<< "$a"
		src=${src/\/data\/local\/tmp\/bright-recovery.img/$P/bright}
		bash -c 'set -m; ( PATH=$W_FBIN:$W_TOOLBIN exec "$BASH_BIN" "$PHONE/rt-op.sh" exec "$@" ) > /dev/null 2>&1 < /dev/null &' _ $op $id $b $src $sha
		exit 0 ;;
	*"sh /data/local/tmp/rt-op.sh "*)
		a=${c#*sh /data/local/tmp/rt-op.sh }; a=${a%\'}
		PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$P/rt-op.sh" $a ;;
	*nv_data.bin*)
		k=$(cat "$P/nvreads" 2>/dev/null || echo 0); echo $((k + 1)) > "$P/nvreads"
		if [ "$k" -ge 1 ] && [ -e "$P/nv2" ]; then cat "$P/nv2"; else cat "$P/nv"; fi ;;
	*"sha256sum /dev/block/by-name/RECOVERY"*)
		# slow_recovery_read: a read that takes 2 s and then fails (interrupt it)
		if [ -e "$P/slow_recovery_read" ]; then touch "$P/reading_recovery"; sleep 2; exit 1; fi
		# (R17b) race_read N: at the N-th read a flash "cf" of $P/racesrc is dispatched through the
		# real rt-op.sh and launched; this read answers while its dd is under way
		if [ -e "$P/race_read" ]; then
			k=$(( $(cat "$P/nread" 2>/dev/null || echo 0) + 1 )); echo $k > "$P/nread"
			if [ "$k" = "$(cat "$P/race_read")" ]; then
				b=$(cat "$P/boot"); PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$P/rt-op.sh" dispatch cf flash $b > "$P/race.out" 2>&1
				bash -c 'set -m; ( PATH=$W_FBIN:$W_TOOLBIN exec "$BASH_BIN" "$PHONE/rt-op.sh" exec "$@" ) > /dev/null 2>&1 < /dev/null &' _ flash cf $b "$P/racesrc" "$(cat "$P/racesrc")"
				for i in $(seq 1 150); do grep -q "^cf start " "$P/journal" && break; sleep 0.1; done
			fi
		fi
		echo "$(cat "$P/recovery")  /dev/block/by-name/RECOVERY" ;;
	*"sha256sum /data/local/tmp/bright-recovery.img"*) echo "$(cat "$P/bright")  /data/local/tmp/bright-recovery.img" ;;
	*"dd if=/data/local/tmp/bright-recovery.img of=/dev/block/by-name/RECOVERY"*)
		echo "UNEXPECTED direct dd (R14: only journaled writes)" >> "$P/calls.log"; exit 1 ;;
	*"rm -f /data/local/tmp/trial-recovery.img"*) touch "$P/trial_removed" ;;
	*) echo "UNEXPECTED $2" >> "$P/calls.log"; exit 1 ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
# the phone's tools for the mapped rt-op.sh (no reboot anywhere on its PATH)
mkdir -p "$W/fbin" "$W/toolbin"
for t in cat tail grep ln readlink rm mkdir chmod cp cut sleep mv head; do MSYS=winsymlinks:sys ln -s "$(command -v $t)" "$W/toolbin/$t"; done
printf '#!/bin/bash\nfor f; do [ -f "$f" ] || exit 1; read -r h < "$f"; echo "$h  $f"; done\n' > "$W/fbin/sha256sum"
printf '#!/bin/bash\nfor a; do case "$a" in if=*) i=${a#if=} ;; of=*) o=${a#of=} ;; esac; done\necho dd >> "$PHONE/dd.log"\n[ -e "$PHONE/dd_slow" ] && sleep "$(cat "$PHONE/dd_slow")"\n[ -e "$PHONE/dd_works" ] && cp "$i" "$o"\nexit 0\n' > "$W/fbin/dd"
printf '#!/bin/bash\nexit 0\n' > "$W/fbin/sync"
chmod 755 "$W/fbin/"*
export W_FBIN=$W/fbin W_TOOLBIN=$W/toolbin BASH_BIN=$(command -v bash) MSYS=winsymlinks:sys
# fake run-trial.sh: the lines the wrapper requires of the real one, then the mode
{
	echo '#!/bin/bash'
	echo "RESTORE=$RESTORE"
	echo '# (the real script logs "RECOVERY STILL ARMED" when its verified restore fails)'
	cat <<'EOF'
P=$PHONE; D=$1
echo "run-trial $*" >> "$P/calls.log"
echo "expect_cap=${EXPECT_CAP_SHA256:-}" >> "$P/calls.log"
echo $$ > "$P/rt.pid"
# a capture that started the container (R13: the wrapper checks it after rc 0)
[ "$(cat "$P/rt_mode")" = nostart ] || echo "PROBE + ROMRAM-START sent at 65.8s" > "$D/capture.log"
# the flashed image must carry the reference record of the phone's NV
[ "$(tail -c 4096 "$D/recovery.img" | head -c 17)" = "CROWNLTE-NVREF-1" ] || { echo "no record"; exit 9; }
tail -c 4096 "$D/recovery.img" | sed -n 2p | grep -q "^nv_sha256=$(cut -d' ' -f2 "$P/nv")\$" || { echo "wrong record"; exit 9; }
sha256sum "$D/recovery.img" | cut -c1-64 > "$P/recovery"	# flashed: RECOVERY is armed
case $(cat "$P/rt_mode") in
ok) cp "$P/bright" "$P/recovery"; exit 0 ;;
diesmidflash)	# killed hard mid-write: the phone-side flash goes on for 3 s and finishes
	echo "12:00:00 flash-start" >> "$D/trial-progress.log"
	echo "xf dispatched flash $(cat "$P/boot")" >> "$P/journal"
	( sleep 3; echo "xf done flash $(cat "$P/recovery")" >> "$P/journal" ) > /dev/null 2>&1 < /dev/null &
	echo "xf start flash $! $(cat "$P/boot")" >> "$P/journal"
	exit 143 ;;
uncertain)	# a flash whose writer never ends (within the test)
	printf '%s\n' "12:00:00 flash-start" "12:00:02 flash-uncertain" >> "$D/trial-progress.log"
	sleep 60 > /dev/null 2>&1 < /dev/null &
	printf '%s\n' "xf dispatched flash $(cat "$P/boot")" "xf start flash $! $(cat "$P/boot")" >> "$P/journal"
	exit 3 ;;
diesdispatched)	# (R15 B1) killed after journaling a flash dispatch whose launch may still arrive
	echo "12:00:00 flash-start" >> "$D/trial-progress.log"
	cp "$P/bright" "$P/recovery"
	echo "xf dispatched flash $(cat "$P/boot")" >> "$P/journal"
	exit 143 ;;
pending)	# a reboot requested on this boot
	b=$(cat "$P/boot"); printf '%s\n' "x dispatched reboot-recovery $b" "x start reboot-recovery 999999 $b" "x requested reboot-recovery $b" >> "$P/journal"; exit 3 ;;
indeterminate) cp "$P/bright" "$P/recovery"; exit 6 ;;	# restored; boot id unreadable
nostart) cp "$P/bright" "$P/recovery"; exit 0 ;;	# restored, but no START in the capture
noreboot) cp "$P/bright" "$P/recovery"; echo "TRIAL FAILED: the 4.9 boot id did not change"; exit 4 ;;	# restored, did not run
capfail) cp "$P/bright" "$P/recovery"; echo "TRIAL FAILED: capture script exited 1"; exit 5 ;;	# restored, not captured
lie) exit 0 ;;
rc4armed) echo "TRIAL FAILED: reboot request refused"; exit 4 ;;	# (S78) left armed, rc 4
ignoreterm) trap '' TERM; touch "$P/rt_running"; for i in $(seq 1 40); do sleep 1; done; exit 3 ;;	# (S80)
restore_fail) echo "RECOVERY STILL ARMED: restore failed 3 times"; exit 3 ;;
back_on_trial_kernel) echo 6.12.0-crownlte > "$P/kernel"; echo "RECOVERY STILL ARMED: not on 4.9"; exit 3 ;;
noreturn) rm -f "$P/online"; echo "RECOVERY STILL ARMED: phone not reachable over adb"; exit 3 ;;
hang) [ -e "$P/in_recovery" ] && echo 6.12.0-crownlte > "$P/kernel"; touch "$P/rt_running"; sleep 60 & wait $! ;;
esac
EOF
} > "$W/run-trial.sh"
grep -v "RECOVERY STILL ARMED" "$W/run-trial.sh" > "$W/rt-no-verified-restore.sh"
sed "s/^RESTORE=.*/RESTORE=$NVSHA/" "$W/run-trial.sh" > "$W/rt-other-image.sh"
chmod 755 "$W/adb" "$W/run-trial.sh" "$W/rt-no-verified-restore.sh" "$W/rt-other-image.sh"

printf '#!/bin/bash\n[ "$1" = -w ] && shift\necho "$1"\n' > "$W/cygpath"; chmod 755 "$W/cygpath"
# ---- a fake pack: 60 KiB of data and the zero 4 KiB tail -----------------------
mkpack() { # dir
	mkdir -p "$1"
	head -c 61440 /dev/urandom > "$1/recovery.img"
	head -c 4096 /dev/zero >> "$1/recovery.img"
	echo '{}' > "$1/manifest.json"
	(cd "$1" && sha256sum recovery.img manifest.json > SHA256SUMS)
}
mkpack "$W/pack"
# R11 S37: a capture that sends READY, PROBE and START (as romram-capture.ps1)
printf '%s\n' CROWNLTE-UFS-READY-1 CROWNLTE-UFS-PROBE-1 CROWNLTE-ROMRAM-START-1 > "$W/cap.ps1"
printf '%s\n' CROWNLTE-UFS-READY-1 > "$W/cap-ready-only.ps1"
CSECS=720; XARG=
CAPSHA=$(sha256sum < "$W/cap.ps1" | cut -c1-64)	# R12 S49: the wrapper pins the capture by path and hash

# a fresh phone: online on 4.9, normal RECOVERY and bright image, stable NV
mkphone() { # rt mode
	n=$((n + 1)); P=$W/phone.$n; mkdir -p "$P"
	touch "$P/online" "$P/calls.log"
	echo 4.9.118-lineage > "$P/kernel"
	echo $RESTORE > "$P/recovery"
	echo $RESTORE > "$P/bright"
	echo "1048576 $NVSHA" > "$P/nv"
	echo "$1" > "$P/rt_mode"
	echo 0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0 > "$P/boot"
	echo "i0 init 0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0" > "$P/journal"; : > "$P/journal.init"
	sed -e "s#^D=/data/local/tmp\$#D=$P#" -e "s#^J=/data/local/tmp/rt-journal2\$#J=$P/journal#" \
	    -e "s#^M=/data/local/tmp/rt-journal2.init\$#M=$P/journal.init#" -e "s#^T=/dev/block/by-name/RECOVERY\$#T=$P/recovery#" \
	    -e "s#^BF=/proc/sys/kernel/random/boot_id\$#BF=$P/boot#" -e "s#^PRIV=/data/local/tmp/rt-priv\$#PRIV=$P/rt-priv#" \
	    -e "s#^HOLD=120\$#HOLD=4#" "$SRC/rt-op.sh" > "$P/rt-op.sh"
	grep -qx 'RB=reboot' "$P/rt-op.sh" && ! grep -v '^[[:space:]]*#' "$P/rt-op.sh" | grep -q '/data/local/tmp\|/dev/block\|/proc/sys' ||
		{ echo "ABORT: the mapped rt-op.sh is not safe to run here"; exit 2; }
}
PACK=$W/pack; RTF=$W/run-trial.sh; SAMPLE=0
wenv() { echo CROWNLTE_M1_TOOLS="$SRC" CROWNLTE_M1_CYGPATH="$W/cygpath" RTJ_OPWAIT=${TOPW:-10} RTJ_POLL=0.5 ANDROID_SERIAL=emulator-5554 PHONE="$P" CROWNLTE_M1_ADB="$W/adb" CROWNLTE_M1_RUN_TRIAL="$RTF" CROWNLTE_M1_SAMPLE_SECS="$SAMPLE" CROWNLTE_M1_CAPTURE="${CAPF:-$W/cap.ps1}" CROWNLTE_M1_CAPTURE_SHA256="$CAPSHA"; }
runw() { # $1: extra env (M1_GO=1 or empty)
	runs0=$(nruns)
	env $(wenv) $1 timeout 120 bash "$WR" "$PACK" "$CSECS" $XARG > "$W/out" 2>&1
	RC=$?
}
runw_kill() { # $1 env, $2 signal, $3 file that shows the moment has come
	runs0=$(nruns)
	set -m	# job control: a background job keeps SIGINT (non-interactive shells ignore it)
	env $(wenv) $1 bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1 &
	local p=$! i
	set +m
	for i in $(seq 1 100); do [ -e "$3" ] && break; sleep 0.1; done
	sleep 0.3
	local t0=$SECONDS
	kill -"$2" $p
	wait $p
	RC=$?
	KILLSECS=$((SECONDS - t0))	# the wrapper must act at once, not after its child
}
nruns() { ls -d "$PACK"/run-* 2>/dev/null | wc -l; }
patched_left() { ls "$PACK"/run-*/recovery.img >/dev/null 2>&1; }
last() { tail -1 "$W/out"; }
has() { grep -q -- "$1" "$W/out"; }
ndd() { if [ -e "$P/dd.log" ]; then wc -l < "$P/dd.log"; else echo 0; fi; }
started() { grep -q "^run-trial" "$P/calls.log"; }

T=success; mkphone ok; runw M1_GO=1
check '[ $RC = 0 ]' "rc $RC"
check 'last | grep -q "RESULT: rc=0; RECOVERY not armed"' "result line: $(last)"
check 'has "RECOVERY verified: the normal image"' "not verified"
check '! patched_left' "patched copy left"
check '[ $(nruns) = $((runs0 + 1)) ]' "run dir"
check '[ -e "$P/trial_removed" ]' "staged trial image not removed on the phone"
check '[ "$(ndd)" = 0 ]' "restore without need"
check '! grep -q UNEXPECTED "$P/calls.log"' "unexpected adb call"
check '! grep -q "$NVSHA" "$W/out"' "the NV hash was printed"
check '[ -s "$P/serial.log" ] && ! grep -qv "^PHONE_SERIAL$" "$P/serial.log"' "an adb call not pinned to the 4.9 phone: $(sort -u "$P/serial.log" | tr "\n" " ")"
check 'grep -q "^run-trial .*/run-[^ ]* 720 .*cap.ps1 [0-9a-f]\{64\}$" "$P/calls.log"' "run-trial not given 720 s, the capture script and the image digest"

T=restore-fails; mkphone restore_fail; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check 'has "M1 run FAILED: run-trial.sh rc=3"' "failure not reported"
check 'has "RECOVERY STILL ARMED: restore failed 3 times"' "armed not reported"
check 'last | grep -q "RESULT: rc=3; RECOVERY MAY STILL BE ARMED"' "result line: $(last)"
check '[ "$(ndd)" = 3 ]' "dd attempts $(ndd)"
check '! patched_left' "patched copy left"

T=restore-fails-wrapper-restores; mkphone restore_fail; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 3 ]' "run-trial status not propagated: rc $RC"
check 'last | grep -q "RESULT: rc=3; RECOVERY not armed"' "result line: $(last)"
check '[ "$(cat $P/recovery)" = $RESTORE ]' "RECOVERY not restored"

T=never-returns; mkphone noreturn; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check 'has "RECOVERY STILL ARMED: the phone is not reachable on 4.9"' "unreachable not reported"
check 'last | grep -q "RESULT: rc=3; RECOVERY MAY STILL BE ARMED"' "result line: $(last)"
check '! patched_left' "patched copy left"

T=back-on-trial-kernel; mkphone back_on_trial_kernel; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '[ "$(ndd)" = 0 ]' "restored while not on 4.9"
check 'last | grep -q "RECOVERY MAY STILL BE ARMED"' "result line: $(last)"

T=run-trial-lies-restored; mkphone lie; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 0 ]' "rc $RC"
check 'has "RECOVERY is not the normal image: restoring"' "no independent check"
check 'last | grep -q "RESULT: rc=0; RECOVERY not armed"' "result line: $(last)"

T=run-trial-lies-unrestorable; mkphone lie; runw M1_GO=1
check '[ $RC = 3 ]' "rc 0 with RECOVERY armed: rc $RC"
check 'last | grep -q "RESULT: rc=3; RECOVERY MAY STILL BE ARMED"' "result line: $(last)"

T=bright-image-wrong; mkphone restore_fail; echo 0000 > "$P/bright"; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '[ "$(ndd)" = 0 ]' "dd of a wrong bright image"
check 'has "is missing or not the normal image; not writing it"' "not reported"

T=terminated-during-trial; mkphone hang; touch "$P/dd_works"
runw_kill M1_GO=1 TERM "$P/rt_running"
check 'has "terminated (TERM)"' "TERM not reported"
check '[ $KILLSECS -le 30 ]' "reacted after $KILLSECS s (the child would run 60 s)"
check '[ $RC = 143 ]' "rc $RC"
check '! kill -0 $(cat $P/rt.pid) 2>/dev/null' "run-trial.sh left running"
check '! patched_left' "patched copy left"
check 'last | grep -q "RESULT: rc=143; RECOVERY not armed"' "result line: $(last)"
check '[ "$(cat $P/recovery)" = $RESTORE ]' "RECOVERY not restored"

T=interrupted-during-trial; mkphone hang; touch "$P/dd_works"
runw_kill M1_GO=1 INT "$P/rt_running"
check 'has "interrupted (INT)"' "INT not reported"
check '[ $KILLSECS -le 30 ]' "reacted after $KILLSECS s (the child would run 60 s)"
check '[ $RC = 130 ]' "rc $RC"
check '! kill -0 $(cat $P/rt.pid) 2>/dev/null' "run-trial.sh left running"
check '! patched_left' "patched copy left"
check 'last | grep -q "RESULT: rc=130; RECOVERY not armed"' "result line: $(last)"

T=terminated-phone-on-trial-kernel; mkphone hang; touch "$P/in_recovery" "$P/dd_works"
runw_kill M1_GO=1 TERM "$P/rt_running"
check '[ $KILLSECS -le 30 ]' "reacted after $KILLSECS s (the child would run 60 s)"
# (R17 S78) the exit status follows the final verification: not verified, so 3 (not 143)
check '[ $RC = 3 ] && has "exit status 3: RECOVERY is not verified (this run had ended with 143)"' "rc $RC"
check '[ "$(ndd)" = 0 ]' "restored while on the trial kernel"
check 'last | grep -q "RESULT: rc=3; RECOVERY MAY STILL BE ARMED"' "result line: $(last)"
check '! patched_left' "patched copy left"

# ---- before arming (R4 S11): the RESULT line says "not armed" only after this
# invocation read RECOVERY = 8763860c; a refusal never writes to the phone
UNVERIFIED='RECOVERY MAY STILL BE ARMED (not verified in this run'
VERIFIED_OK='RECOVERY not armed (verified normal in this run)'
nowrite() { ! grep -qE "dd if=|rm -f" "$P/calls.log"; }

T=terminated-before-arming-after-verify; mkphone ok; SAMPLE=30
runw_kill M1_GO=1 TERM "$P/nvreads"
SAMPLE=0
check '[ $KILLSECS -le 30 ]' "reacted after $KILLSECS s (the child would run 60 s)"
check '[ $RC = 143 ]' "rc $RC"
check 'last | grep -qF "RESULT: rc=143; $VERIFIED_OK"' "result line: $(last)"
check '! started' "run-trial.sh started"
check '[ $(nruns) = $runs0 ]' "run dir created"
check 'nowrite' "wrote to the phone"

T=terminated-before-verify; mkphone ok; touch "$P/slow_recovery_read"
runw_kill M1_GO=1 TERM "$P/reading_recovery"
check '[ $KILLSECS -le 30 ]' "reacted after $KILLSECS s (the child would run 60 s)"
check '[ $RC = 143 ]' "rc $RC"
check 'last | grep -qF "RESULT: rc=143; $UNVERIFIED"' "result line: $(last)"
check '! started' "run-trial.sh started"
check 'nowrite' "wrote to the phone"

T=interrupted-before-verify; mkphone ok; touch "$P/slow_recovery_read"
runw_kill M1_GO=1 INT "$P/reading_recovery"
check '[ $RC = 130 ]' "rc $RC"
check 'last | grep -qF "RESULT: rc=130; $UNVERIFIED"' "result line: $(last)"
check 'nowrite' "wrote to the phone"

T=no-go; mkphone ok; runw ""
check '[ $RC = 1 ]' "rc $RC"
check '[ ! -s "$P/calls.log" ]' "adb used without M1_GO"
check 'has refused' "not refused"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"

T=nv-unstable; mkphone ok; echo "1048576 2222222222222222222222222222222222222222222222222222222222222222" > "$P/nv2"; runw M1_GO=1
check '[ $RC = 1 ]' "rc $RC"
check '! started' "run-trial.sh started"
check '[ $(nruns) = $runs0 ]' "run dir created"
check 'last | grep -qF "RESULT: rc=1; $VERIFIED_OK"' "result line: $(last)"
check 'nowrite' "wrote to the phone"

T=recovery-not-normal-before; mkphone ok; echo abcd > "$P/recovery"; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 1 ]' "rc $RC"
check '! started' "run-trial.sh started"
check 'has "RECOVERY is not the normal image before the trial: refusing"' "not refused"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"
check '[ "$(ndd)" = 0 ] && nowrite' "preflight refusal wrote to the phone"
check '[ "$(cat $P/recovery)" = abcd ]' "RECOVERY changed"

T=phone-unreachable-before; mkphone ok; rm -f "$P/online"; runw M1_GO=1
check '[ $RC = 1 ]' "rc $RC"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"
check 'nowrite' "wrote to the phone"

T=phone-not-on-4.9-before; mkphone ok; echo 6.12.0-crownlte > "$P/kernel"; runw M1_GO=1
check '[ $RC = 1 ]' "rc $RC"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"
check '! grep -q "by-name/RECOVERY" "$P/calls.log" && nowrite' "touched RECOVERY off 4.9"

T=run-trial-without-verified-restore; mkphone ok; RTF=$W/rt-no-verified-restore.sh; runw M1_GO=1; RTF=$W/run-trial.sh
check '[ $RC = 1 ]' "rc $RC"
check 'has "has no verified restore"' "not refused"
check '! started' "run-trial.sh started"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"

T=run-trial-other-restore-image; mkphone ok; RTF=$W/rt-other-image.sh; runw M1_GO=1; RTF=$W/run-trial.sh
check '[ $RC = 1 ]' "rc $RC"
check '! started' "run-trial.sh started"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"

T=pack-tampered; mkphone ok; mkpack "$W/pack-t"; printf x >> "$W/pack-t/manifest.json"; PACK=$W/pack-t; runw M1_GO=1; PACK=$W/pack
check '[ $RC = 1 ]' "rc $RC"
check '! started' "run-trial.sh started"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"

T=pack-tail-not-zero; mkphone ok; mkpack "$W/pack-z"; printf x >> "$W/pack-z/recovery.img"; head -c 4095 /dev/zero >> "$W/pack-z/recovery.img"
(cd "$W/pack-z" && sha256sum recovery.img manifest.json > SHA256SUMS); PACK=$W/pack-z; runw M1_GO=1; PACK=$W/pack
check '[ $RC = 1 ]' "rc $RC"
check 'has "image tail is not zero padding"' "not refused"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"

T=capture-script-missing; mkphone ok; CAPSAVE=1; mv "$W/cap.ps1" "$W/cap.ps1.away"; runw M1_GO=1; mv "$W/cap.ps1.away" "$W/cap.ps1"
check '[ $RC = 1 ]' "rc $RC"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"

# R11 S37: a capture without PROBE/START, or too short or too long, is refused before any write
T=capture-ready-only; mkphone ok; CAPF=$W/cap-ready-only.ps1; runw M1_GO=1; CAPF=
check '[ $RC = 1 ] && has "is not the M0-tested romram-capture.ps1"' "another capture script not refused (rc $RC)"
check '[ $(nruns) = $runs0 ] && ! started' "READY-only capture: trial started"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"
for c in 600 699 901 abc; do
	T=capture-secs-$c; mkphone ok; CSECS=$c; runw M1_GO=1; CSECS=720
	check '[ $RC = 1 ] && has "capture-seconds" && [ $(nruns) = $runs0 ] && ! started' "capture-seconds $c not refused (rc $RC)"
done
# R12 S49: no third argument (the capture is fixed)
T=third-argument; mkphone ok; XARG=$W/cap.ps1; runw M1_GO=1; XARG=
check '[ $RC = 1 ] && has "no third argument" && [ $(nruns) = $runs0 ] && ! started' "a third argument not refused (rc $RC)"
check 'last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "result line: $(last)"
# R12: run-trial.sh exit 4 (did not run) and 5 (capture failed): reported, RECOVERY verified, never rc=0
T=trial-did-not-run; mkphone noreboot; runw M1_GO=1
check '[ $RC = 4 ] && has "M1 DID NOT RUN: run-trial.sh rc=4"' "rc 4 not reported (rc $RC)"
check 'last | grep -qF "RESULT: rc=4; $VERIFIED_OK"' "result line: $(last)"
check '! grep -q "RESULT: rc=0" "$W/out" && ! patched_left' "rc 4: rc=0 printed or patched copy left"
T=capture-failed; mkphone capfail; runw M1_GO=1
check '[ $RC = 5 ] && has "M1 FAILED: run-trial.sh rc=5"' "rc 5 not reported (rc $RC)"
check 'last | grep -qF "RESULT: rc=5; $VERIFIED_OK"' "result line: $(last)"
check '! grep -q "RESULT: rc=0" "$W/out"' "rc 5: rc=0 printed"

# R13 S53: a write in flight when run-trial.sh stopped: RECOVERY is not read, possibly armed
# (R14) the phone journal decides: a flash still running when run-trial.sh died is waited for
# (bounded), then RECOVERY is restored through a journaled write after it
T=dies-mid-flash; mkphone diesmidflash; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 143 ] && last | grep -qF "RESULT: rc=143; $VERIFIED_OK"' "in-flight flash not awaited / not restored (rc $RC): $(last)"
jl() { grep -n -- "$1" "$P/journal" | head -1 | cut -d: -f1; }
check '[ "$(ndd)" = 1 ] && [ -n "$(jl " start restore ")" ] && [ "$(jl "^xf done flash")" -lt "$(jl " start restore ")" ]' "the restore did not follow the flash's end: $(tr "\n" "|" < "$P/journal")"
# (R15 B1) an open dispatch with RECOVERY still normal is not "verified": a journaled restore
# (which cancels the dispatch on the phone) is written first
T=dies-dispatched; mkphone diesdispatched; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 143 ] && last | grep -qF "RESULT: rc=143; $VERIFIED_OK" && [ "$(ndd)" = 1 ] && has "xf flash dispatched .* open on this boot: a restore cancels it" && grep -q "^xf cancelled flash " "$P/journal"' "an open dispatch taken as verified (rc $RC, $(ndd) writes): $(last)"
T=write-uncertain; mkphone uncertain; TOPW=3 runw M1_GO=1
check '[ $RC = 3 ] && last | grep -qF "RECOVERY MAY STILL BE ARMED (the phone journal shows a write in flight or unfinished, or a reboot pending)"' "uncertain write (rc $RC): $(last)"
check '[ "$(ndd)" = 0 ] && has "is still running"' "written while a write ran"
T=reboot-pending; mkphone pending; runw M1_GO=1
check '[ $RC = 3 ] && last | grep -qF "RECOVERY MAY STILL BE ARMED (the phone journal shows" && [ "$(ndd)" = 0 ] && has "reboot x requested on this boot"' "pending reboot (rc $RC): $(last)"
# (R14 S69) a hanging adb call is bounded (timeout -k): the wrapper ends, with its RESULT line
T=adb-hangs; mkphone ok; touch "$P/hang_getstate"; t0=$SECONDS; runw M1_GO=1; DUR=$((SECONDS - t0))
check '[ $RC = 1 ] && [ $DUR -lt 60 ] && last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "hanging adb not bounded (rc $RC, $DUR s): $(last)"
T=no-library; mkphone ok; mkdir -p "$W/nolib"; runw "M1_GO=1 CROWNLTE_M1_TOOLS=$W/nolib"
check '[ $RC = 1 ] && has "rt-journal.sh or rt-op.sh missing" && ! started' "missing journal library not refused (rc $RC)"
T=indeterminate; mkphone indeterminate; runw M1_GO=1
check '[ $RC = 6 ] && has "M1 INDETERMINATE: run-trial.sh rc=6" && last | grep -qF "RESULT: rc=6; $VERIFIED_OK"' "rc 6 (rc $RC): $(last)"
T=no-start; mkphone nostart; runw M1_GO=1
check '[ $RC = 5 ] && has "M1 FAILED: the capture shows no" && last | grep -qF "RESULT: rc=5; $VERIFIED_OK"' "no START after rc 0 (rc $RC): $(last)"

T=capture-secs-700; mkphone ok; CSECS=700; runw M1_GO=1; CSECS=720
check '[ $RC = 0 ] && started' "capture-seconds 700 refused (rc $RC)"

# after a trial the RESULT line keeps its meaning
T=success-result-text; mkphone ok; runw M1_GO=1
check 'last | grep -qF "RESULT: rc=0; $VERIFIED_OK"' "result line: $(last)"

# ==== Sol R10c reproductions for the wrapper (S78, S79, S80) ====
# S78: the exit status follows the final verification (never 4/5 with RECOVERY possibly armed)
T=s78-rc4-armed; mkphone rc4armed; runw M1_GO=1
check '[ $RC = 3 ] && last | grep -q "RESULT: rc=3; RECOVERY MAY STILL BE ARMED" && has "run-trial.sh rc=4"' "S78: rc $RC with $(last)"
# S79: the wrapper passes the completed image digest and the pinned capture digest
T=s79-digests; mkphone ok; runw M1_GO=1
check 'grep -q "^run-trial .*cap.ps1 [0-9a-f]\{64\}$" "$P/calls.log" && grep -q "^expect_cap=$CAPSHA$" "$P/calls.log"' "S79: digests not passed: $(grep -E "^run-trial|^expect_cap" "$P/calls.log" | tr "\n" " ")"
# S80: the cleanup wait for run-trial.sh is bounded
T=s80-child-ignores-term; mkphone ignoreterm; touch "$P/dd_works"
runw_kill "M1_GO=1 CROWNLTE_M1_CHILD_WAIT=5" TERM "$P/rt_running"
check '[ $KILLSECS -le 20 ] && [ $RC = 3 ] && has "still running 5s after TERM"' "S80: the wrapper waited $KILLSECS s for a child that ignores TERM (rc $RC)"
pid=$(cat "$P/rt.pid" 2>/dev/null); [ -n "$pid" ] && kill -KILL "$pid" 2>/dev/null

# ==== Sol R11 #1 for the wrapper (R17b): verification beside a competing flash ====
R4=4444444444444444444444444444444444444444444444444444444444444444
jw() { local i; for i in $(seq 1 300); do grep -q -- "$1" "$P/journal" && return 0; sleep 0.1; done; return 1; }
# in flight at the final verification's own read: not "verified", restored after it, then verified
T=r11-final-race; mkphone ok; touch "$P/dd_works"; echo $R4 > "$P/racesrc"; echo 3 > "$P/race_read"; echo 3 > "$P/dd_slow"; runw M1_GO=1
jw "^cf done flash"; sleep 0.5
check '[ $RC = 0 ] && last | grep -qF "RESULT: rc=0; $VERIFIED_OK" && grep -q "^cf done flash $R4" "$P/journal" && [ "$(cat "$P/recovery")" = $RESTORE ] && [ "$(grep -n "^cf done flash" "$P/journal" | cut -d: -f1)" -lt "$(grep -n " start restore " "$P/journal" | head -1 | cut -d: -f1)" ]' "R11 #1: the wrapper verified beside a flash in flight (rc $RC, RECOVERY $(cut -c1-8 "$P/recovery")): $(tr "\n" "|" < "$P/journal")"
# in flight at the preflight's own read: refused, run-trial.sh not started
T=r11-preflight-race; mkphone ok; touch "$P/dd_works"; echo $R4 > "$P/racesrc"; echo 1 > "$P/race_read"; echo 3 > "$P/dd_slow"; runw M1_GO=1
jw "^cf done flash"
check '[ $RC = 1 ] && ! started && has "RECOVERY is not the normal image before the trial: refusing (not verified"' "R11 #1: the preflight verified beside a flash in flight (rc $RC): $(grep -i recovery "$W/out" | tail -2 | tr "\n" " ")"

if [ $fails != 0 ]; then echo "modem-m1-run-test: FAIL $fails of $checks checks"; exit 1; fi
echo "modem-m1-run-test: PASS $checks checks"

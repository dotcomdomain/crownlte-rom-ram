#!/bin/bash
# Host test of modem-m1-run.sh (Sol R3 S10) against a mocked phone: a fake
# adb that keeps the phone's state in files, and fake run-trial.sh scripts
# with selectable behaviours. No phone, no adb, no real image. (R17) The fake
# phone runs the REAL rt-op.sh (its journal, its validator, its restore) with
# the phone's paths mapped to the state files. (R17b, Sol R11) A competing flash dispatched and
# in flight at this script's own RECOVERY read (race_read = the read's number). (R18, Sol R12-P) The
# owner lock (inherited by run-trial.sh), the final verdict as the last line (S101, S108, S109), a
# second TERM forwarded (S103), the outer deadline on run-trial.sh (S104), --make-record moved out.
# (R18b, Sol R13-P) two INTs forwarded as TERMs (P4), exactly one final verdict per run (P8), the
# recovery-update preflight (P2), the exit status from the final verdict alone (P9).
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
	"getprop persist.vendor.recovery_update") cat "$P/recovery_update" 2>/dev/null || : ;;	# (R18b P2)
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
for t in cat tail grep ln readlink rm mkdir chmod cp cut sleep mv head tr od cmp wc stat; do MSYS=winsymlinks:sys ln -s "$(command -v $t)" "$W/toolbin/$t"; done
# (R18) the phone's kernel lock: the host's flock or, on Git Bash, a stand-in calling flock(2)
if command -v flock > /dev/null; then ln -s "$(command -v flock)" "$W/toolbin/flock"
else cat > "$W/fbin/flock" <<'EOF'
#!/usr/bin/perl
use strict; use Fcntl qw(:flock);
my ($mode, $nb) = (LOCK_EX, 0); my $fd;
for (@ARGV) { if (/^-([sxun]+)$/) { for my $c (split //, $1) { $mode = LOCK_SH if $c eq 's'; $mode = LOCK_EX if $c eq 'x'; $mode = LOCK_UN if $c eq 'u'; $nb = 1 if $c eq 'n'; } } elsif (/^\d+$/) { $fd = $_; } else { exit 2; } }
defined $fd or exit 2;
my $fh;
open($fh, ">>&=", $fd) or exit 1;
flock($fh, $mode | ($nb ? LOCK_NB : 0)) or exit 1;
exit 0;
EOF
fi
printf '#!/bin/bash\nif [ $# = 0 ]; then read -r h || h=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855; echo "$h  -"; exit 0; fi\nfor f; do [ -f "$f" ] || exit 1; read -r h < "$f"; echo "$h  $f"; done\n' > "$W/fbin/sha256sum"	# (R18c S1) also stdin
printf '#!/bin/bash\no=; for a; do case "$a" in if=*) i=${a#if=} ;; of=*) o=${a#of=} ;; esac; done\nif [ -z "$o" ]; then [ -f "$i" ] || exit 1; head -1 "$i"; exit 0; fi\necho dd >> "$PHONE/dd.log"\n[ -e "$PHONE/dd_slow" ] && sleep "$(cat "$PHONE/dd_slow")"\n[ -e "$PHONE/dd_works" ] && cp "$i" "$o"\nexit 0\n' > "$W/fbin/dd"
printf '#!/bin/bash\nexit 0\n' > "$W/fbin/sync"
printf '#!/bin/bash\nexit 0\n' > "$W/fbin/fsync"	# (R18b) toybox fsync <file>
printf '#!/bin/bash\nexit 0\n' > "$W/fbin/blockdev"	# (R18b) toybox blockdev --flushbufs <dev>
chmod 755 "$W/fbin/"*
export W_FBIN=$W/fbin W_TOOLBIN=$W/toolbin BASH_BIN=$(command -v bash) MSYS=winsymlinks:sys
# fake run-trial.sh: the lines the wrapper requires of the real one, then the mode
{
	echo '#!/bin/bash'
	echo "RESTORE=$RESTORE"
	echo '# (the real script ends with its final verdict, "RECOVERY MAY BE ARMED" when it cannot verify)'
	cat <<'EOF'
P=$PHONE; D=$1
echo "run-trial $*" >> "$P/calls.log"
echo "expect_cap=${EXPECT_CAP_SHA256:-}" >> "$P/calls.log"
echo $$ > "$P/rt.pid"
# (R18 A) the ownership is inherited from the wrapper (its token and its open lock)
if ( A=/bin/false; log() { :; }; . "$CROWNLTE_M1_TOOLS/rt-journal.sh"; rtj_own fake-run-trial ); then echo "owner inherited" >> "$P/calls.log"; else echo "owner NOT inherited" >> "$P/calls.log"; fi
# a capture that started the container (R13: the wrapper checks it after rc 0)
[ "$(cat "$P/rt_mode")" = nostart ] || echo "PROBE + ROMRAM-START sent at 65.8s" > "$D/capture.log"
# the flashed image must carry the reference record of the phone's NV
[ "$(tail -c 4096 "$D/recovery.img" | head -c 17)" = "CROWNLTE-NVREF-1" ] || { echo "no record"; exit 9; }
tail -c 4096 "$D/recovery.img" | sed -n 2p | grep -q "^nv_sha256=$(cut -d' ' -f2 "$P/nv")\$" || { echo "wrong record"; exit 9; }
sha256sum "$D/recovery.img" | cut -c1-64 > "$P/recovery"	# flashed: RECOVERY is armed
case $(cat "$P/rt_mode") in
ok) cp "$P/bright" "$P/recovery"; exit 0 ;;
diesmidflash)	# killed hard mid-write: the phone-side flash goes on for 3 s and finishes
	# (R18) the phone-side writer holds the phone's kernel lock while it runs, as rt-op.sh does
	FL=$(command -v flock || echo "$W_FBIN/flock"); h=$(cat "$P/recovery")
	echo "12:00:00 flash-start" >> "$D/trial-progress.log"
	echo "xf dispatched flash $(cat "$P/boot")" >> "$P/journal"
	( { "$FL" -x 9; : > "$P/held"; sleep 3; echo "xf done flash $h" >> "$P/journal"; } 9>>"$P/rt-lock" ) > /dev/null 2>&1 < /dev/null &
	for i in $(seq 1 50); do [ -e "$P/held" ] && break; sleep 0.1; done
	echo "xf start flash $! $(cat "$P/boot") $h -" >> "$P/journal"
	exit 143 ;;
uncertain)	# a flash whose writer never ends (within the test)
	FL=$(command -v flock || echo "$W_FBIN/flock")
	printf '%s\n' "12:00:00 flash-start" "12:00:02 flash-uncertain" >> "$D/trial-progress.log"
	( { "$FL" -x 9; : > "$P/held"; exec sleep 60; } 9>>"$P/rt-lock" ) > /dev/null 2>&1 < /dev/null &
	for i in $(seq 1 50); do [ -e "$P/held" ] && break; sleep 0.1; done
	printf '%s\n' "xf dispatched flash $(cat "$P/boot")" "xf start flash $! $(cat "$P/boot") $(cat "$P/recovery") -" >> "$P/journal"
	exit 3 ;;
diesdispatched)	# (R15 B1) killed after journaling a flash dispatch whose launch may still arrive
	echo "12:00:00 flash-start" >> "$D/trial-progress.log"
	cp "$P/bright" "$P/recovery"
	echo "xf dispatched flash $(cat "$P/boot")" >> "$P/journal"
	exit 143 ;;
pending)	# a reboot requested on this boot
	b=$(cat "$P/boot"); printf '%s\n' "x dispatched reboot-recovery $b" "x start reboot-recovery 999999 $b - -" "x requested reboot-recovery $b" >> "$P/journal"; exit 3 ;;
indeterminate) cp "$P/bright" "$P/recovery"; echo "check before handing back: RECOVERY not verified: the 4.9 boot id after the return is unreadable"; exit 3 ;;	# (R18 S109) no rc 6 any more
nostart) cp "$P/bright" "$P/recovery"; exit 0 ;;	# restored, but no START in the capture
noreboot) cp "$P/bright" "$P/recovery"; echo "TRIAL FAILED: the 4.9 boot id did not change"; exit 4 ;;	# restored, did not run
capfail) cp "$P/bright" "$P/recovery"; echo "TRIAL FAILED: capture script exited 1"; exit 5 ;;	# restored, not captured
lie) exit 0 ;;
rc4armed) echo "TRIAL FAILED: reboot request refused"; exit 4 ;;	# (S78) left armed, rc 4
extended-wait)
	trap ': > "$P/got1"' TERM
	touch "$P/rt_running"
	for i in $(seq 1 100); do
		[ -e "$P/got1" ] && [ -e "$P/can-return" ] && break
		sleep 0.1 & wait $!
	done
	[ -e "$P/got1" ] && [ -e "$P/can-return" ] || exit 3
	touch "$P/rt_returned"; exit 143 ;;
ignoreterm) trap '' TERM; touch "$P/rt_running"; for i in $(seq 1 40); do sleep 1; done; exit 3 ;;	# (S80)
ignoreterm-clean) cp "$P/bright" "$P/recovery"; trap '' TERM; touch "$P/rt_running"; for i in $(seq 1 40); do sleep 1; done; exit 3 ;;	# (R18) RECOVERY normal meanwhile
restore_fail) echo "RECOVERY STILL ARMED: restore failed 3 times"; exit 3 ;;
back_on_trial_kernel) echo 6.12.0-crownlte > "$P/kernel"; echo "RECOVERY STILL ARMED: not on 4.9"; exit 3 ;;
noreturn) rm -f "$P/online"; echo "RECOVERY STILL ARMED: phone not reachable over adb"; exit 3 ;;
hang) [ -e "$P/in_recovery" ] && echo 6.12.0-crownlte > "$P/kernel"; touch "$P/rt_running"; sleep 60 & wait $!; touch "$P/rt_natural_end" ;;	# (R18b) killed by the stop: no natural end
twostage)	# (S103) the first TERM is deferred (restored later), the second stops it at once with a handoff
	trap 'if [ -e "$P/got1" ]; then echo "handoff (stopped by a second signal): restore-after-hang.sh --reboot-first rtX"; exit 3; fi; touch "$P/got1"' TERM
	touch "$P/rt_running"; for i in $(seq 1 60); do sleep 1 & wait $!; done; exit 0 ;;
esac
EOF
} > "$W/run-trial.sh"
grep -v "RECOVERY MAY BE ARMED" "$W/run-trial.sh" > "$W/rt-no-verified-restore.sh"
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
	echo "i0 init 0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0" > "$P/journal"; : > "$P/rt-lock"; echo "lock $(stat -c %d:%i "$P/rt-lock")" > "$P/journal.init"	# (R18b D4)
	sed -e "s#^D=/data/local/tmp\$#D=$P#" -e "s#^J=/data/local/tmp/rt-journal2\$#J=$P/journal#" \
	    -e "s#^M=/data/local/tmp/rt-journal2.init\$#M=$P/journal.init#" -e "s#^T=/dev/block/by-name/RECOVERY\$#T=$P/recovery#" \
	    -e "s#^BF=/proc/sys/kernel/random/boot_id\$#BF=$P/boot#" -e "s#^PRIV=/data/local/tmp/rt-priv\$#PRIV=$P/rt-priv#" \
	    -e "s#^LF=/data/local/tmp/rt-lock\$#LF=$P/rt-lock#" -e "s#^DIAG=/data/local/tmp/rt-diag.log\$#DIAG=$P/rt-diag.log#" \
	    -e "s#^HOLD=120\$#HOLD=4#" "$SRC/rt-op.sh" > "$P/rt-op.sh"
	grep -qx 'RB=reboot' "$P/rt-op.sh" && ! grep -v '^[[:space:]]*#' "$P/rt-op.sh" | grep -q '/data/local/tmp\|/dev/block\|/proc/sys' ||
		{ echo "ABORT: the mapped rt-op.sh is not safe to run here"; exit 2; }
}
PACK=$W/pack; RTF=$W/run-trial.sh; SAMPLE=0
wenv() { echo CROWNLTE_M1_TOOLS="$SRC" CROWNLTE_M1_CYGPATH="$W/cygpath" RTJ_OPWAIT=${TOPW:-10} RTJ_POLL=0.5 ANDROID_SERIAL=emulator-5554 PHONE="$P" RTJ_OWNER_LOCK="$P/pc-owner.lock" CROWNLTE_M1_ADB="$W/adb" CROWNLTE_M1_RUN_TRIAL="$RTF" CROWNLTE_M1_SAMPLE_SECS="$SAMPLE" CROWNLTE_M1_CAPTURE="${CAPF:-$W/cap.ps1}" CROWNLTE_M1_CAPTURE_SHA256="$CAPSHA"; }
runw() { # $1: extra env (M1_GO=1 or empty)
	runs0=$(nruns)
	env $(wenv) $1 timeout 120 bash "$WR" "$PACK" "$CSECS" $XARG > "$W/out" 2>&1
	RC=$?
}
runw_kill() { # $1 env, $2 signal, $3 file that shows the moment has come
	runs0=$(nruns)
	set -m	# job control: a background job keeps SIGINT; (R18b) and env resets an INT this test inherited as ignored
	env --default-signal=INT,TERM,HUP $(wenv) $1 bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1 &
	local p=$! i
	set +m
	for i in $(seq 1 1800); do [ -e "$3" ] && break; kill -0 $p 2>/dev/null || break; sleep 0.1; done	# (R18b) up to 180 s: a slow host must not signal early
	KMARK=$3; check '[ -e "$KMARK" ]' "the moment to signal ($KMARK) never came"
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
# (R18 C) res: the RESULT line (the one before the final verdict); vok / varmed: the final verdict last
res() { grep "RESULT:" "$W/out" | tail -1; }
nverdict() { grep -c "RECOVERY restored (verified\|RECOVERY MAY BE ARMED: " "$W/out"; }
vok() { last | grep -q "RECOVERY restored (verified $RESTORE)" && [ "$(nverdict)" = 1 ]; }
varmed() { last | grep -q "RECOVERY MAY BE ARMED: " && [ "$(nverdict)" = 1 ]; }
UNVERIFIED='refused before touching the phone; RECOVERY not checked by this run'
VERIFIED_OK='RECOVERY not armed (verified by the final verdict below)'
ARMEDR='RECOVERY MAY BE ARMED (see the final verdict below)'
has() { grep -q -- "$1" "$W/out"; }
ndd() { if [ -e "$P/dd.log" ]; then wc -l < "$P/dd.log"; else echo 0; fi; }
started() { grep -q "^run-trial" "$P/calls.log"; }

T=success; mkphone ok; runw M1_GO=1
check '[ $RC = 0 ]' "rc $RC"
check '{ res | grep -qF "RESULT: rc=0; $VERIFIED_OK" && vok; }' "result line: $(last)"
check 'vok && grep -q "^owner inherited$" "$P/calls.log"' "(R18) not verified last, or run-trial.sh did not inherit the ownership: $(last); $(grep owner "$P/calls.log")"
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
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check '[ "$(ndd)" = 3 ]' "dd attempts $(ndd)"
check '! patched_left' "patched copy left"

T=restore-fails-wrapper-restores; mkphone restore_fail; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 1 ]' "(R18b P9) rc $RC: run-trial.sh ended unverified, the final verdict verified RECOVERY: 1"
check '{ res | grep -qF "RESULT: rc=1; $VERIFIED_OK" && vok; }' "result line: $(last)"
check '[ "$(cat $P/recovery)" = $RESTORE ]' "RECOVERY not restored"

T=never-returns; mkphone noreturn; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check 'has "restore step: the phone is not reachable on 4.9" && has "RECOVERY MAY BE ARMED: the phone is not reachable on its normal 4.9 system"' "unreachable not reported"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check '! patched_left' "patched copy left"

T=back-on-trial-kernel; mkphone back_on_trial_kernel; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '[ "$(ndd)" = 0 ]' "restored while not on 4.9"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"

T=run-trial-lies-restored; mkphone lie; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 0 ]' "rc $RC"
check 'has "restore step: RECOVERY restored through the phone journal"' "no independent check"
check '{ res | grep -qF "RESULT: rc=0; $VERIFIED_OK" && vok; }' "result line: $(last)"

T=run-trial-lies-unrestorable; mkphone lie; runw M1_GO=1
check '[ $RC = 3 ]' "rc 0 with RECOVERY armed: rc $RC"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"

T=bright-image-wrong; mkphone restore_fail; echo 0000 > "$P/bright"; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '[ "$(ndd)" = 0 ]' "dd of a wrong bright image"
check 'has "is missing or not the normal image; not writing it"' "not reported"

T=terminated-during-trial; mkphone hang; touch "$P/dd_works"
runw_kill M1_GO=1 TERM "$P/rt_running"
check 'has "terminated (TERM)"' "TERM not reported"
check '[ ! -e "$P/rt_natural_end" ]' "the child ran to its own end: not stopped at once (reacted after $KILLSECS s)"	# (R18b) load-independent
check '[ $RC = 143 ]' "rc $RC"
check '! kill -0 $(cat $P/rt.pid) 2>/dev/null' "run-trial.sh left running"
check '! patched_left' "patched copy left"
check '{ res | grep -qF "RESULT: rc=143; $VERIFIED_OK" && vok; }' "result line: $(last)"
check '[ "$(cat $P/recovery)" = $RESTORE ]' "RECOVERY not restored"

T=interrupted-during-trial; mkphone hang; touch "$P/dd_works"
runw_kill M1_GO=1 INT "$P/rt_running"
check 'has "interrupted (INT)"' "INT not reported"
check '[ ! -e "$P/rt_natural_end" ]' "the child ran to its own end: not stopped at once (reacted after $KILLSECS s)"	# (R18b) load-independent
check '[ $RC = 130 ]' "rc $RC"
check '! kill -0 $(cat $P/rt.pid) 2>/dev/null' "run-trial.sh left running"
check '! patched_left' "patched copy left"
check '{ res | grep -qF "RESULT: rc=130; $VERIFIED_OK" && vok; }' "result line: $(last)"

T=terminated-phone-on-trial-kernel; mkphone hang; touch "$P/in_recovery" "$P/dd_works"
runw_kill M1_GO=1 TERM "$P/rt_running"
check '[ ! -e "$P/rt_natural_end" ]' "the child ran to its own end: not stopped at once (reacted after $KILLSECS s)"	# (R18b) load-independent
# (R17 S78) the exit status follows the final verification: not verified, so 3 (not 143)
check '[ $RC = 3 ] && has "exit status 3: RECOVERY is not verified (this run had ended with 143)"' "rc $RC"
check '[ "$(ndd)" = 0 ]' "restored while on the trial kernel"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check '! patched_left' "patched copy left"

# ---- before arming (R4 S11): the RESULT line says "not armed" only after this
# invocation read RECOVERY = 8763860c; a refusal never writes to the phone
nowrite() { ! grep -qE "dd if=|rm -f" "$P/calls.log"; }

T=terminated-before-arming-after-verify; mkphone ok; SAMPLE=30
runw_kill M1_GO=1 TERM "$P/nvreads"
SAMPLE=0
check '[ $KILLSECS -le 15 ]' "reacted after $KILLSECS s (the NV sampling pause is 30 s: not interruptible?)"
check '[ $RC = 143 ]' "rc $RC"
check '{ res | grep -qF "RESULT: rc=143; $VERIFIED_OK" && vok; }' "result line: $(last)"
check '! started' "run-trial.sh started"
check '[ $(nruns) = $runs0 ]' "run dir created"
check 'nowrite' "wrote to the phone"

T=terminated-before-verify; mkphone ok; touch "$P/slow_recovery_read"
runw_kill M1_GO=1 TERM "$P/reading_recovery"
check '[ $KILLSECS -le 30 ]' "reacted after $KILLSECS s (the child would run 60 s)"
# (R18) RECOVERY cannot be read: the final verdict does not verify it: 3, not 143
check '[ $RC = 3 ]' "rc $RC"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check '! started' "run-trial.sh started"
check 'nowrite' "wrote to the phone"

T=interrupted-before-verify; mkphone ok; touch "$P/slow_recovery_read"
runw_kill M1_GO=1 INT "$P/reading_recovery"
check '[ $RC = 3 ]' "rc $RC"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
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
check '{ res | grep -qF "RESULT: rc=1; $VERIFIED_OK" && vok; }' "result line: $(last)"
check 'nowrite' "wrote to the phone"

T=recovery-not-normal-before; mkphone ok; echo abcd > "$P/recovery"; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '! started' "run-trial.sh started"
check 'has "RECOVERY is not the normal image before the trial: refusing"' "not refused"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check '[ "$(ndd)" = 0 ] && nowrite' "preflight refusal wrote to the phone"
check '[ "$(cat $P/recovery)" = abcd ]' "RECOVERY changed"

T=phone-unreachable-before; mkphone ok; rm -f "$P/online"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check 'nowrite' "wrote to the phone"

T=phone-not-on-4.9-before; mkphone ok; echo 6.12.0-crownlte > "$P/kernel"; runw M1_GO=1
check '[ $RC = 3 ]' "rc $RC"
check '{ res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "result line: $(last)"
check '! grep -q "by-name/RECOVERY" "$P/calls.log" && nowrite' "touched RECOVERY off 4.9"

T=run-trial-without-verified-restore; mkphone ok; RTF=$W/rt-no-verified-restore.sh; runw M1_GO=1; RTF=$W/run-trial.sh
check '[ $RC = 1 ]' "rc $RC"
check 'has "has no final verdict (R18)"' "not refused"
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
check '{ res | grep -qF "RESULT: rc=4; $VERIFIED_OK" && vok; }' "result line: $(last)"
check '! grep -q "RESULT: rc=0" "$W/out" && ! patched_left' "rc 4: rc=0 printed or patched copy left"
T=capture-failed; mkphone capfail; runw M1_GO=1
check '[ $RC = 5 ] && has "M1 FAILED: run-trial.sh rc=5"' "rc 5 not reported (rc $RC)"
check '{ res | grep -qF "RESULT: rc=5; $VERIFIED_OK" && vok; }' "result line: $(last)"
check '! grep -q "RESULT: rc=0" "$W/out"' "rc 5: rc=0 printed"

# R13 S53: a write in flight when run-trial.sh stopped: RECOVERY is not read, possibly armed
# (R14) the phone journal decides: a flash still running when run-trial.sh died is waited for
# (bounded), then RECOVERY is restored through a journaled write after it
T=dies-mid-flash; mkphone diesmidflash; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 143 ] && { res | grep -qF "RESULT: rc=143; $VERIFIED_OK" && vok; }' "in-flight flash not awaited / not restored (rc $RC): $(last)"
jl() { grep -n -- "$1" "$P/journal" | head -1 | cut -d: -f1; }
check '[ "$(ndd)" = 1 ] && [ -n "$(jl " start restore ")" ] && [ "$(jl "^xf done flash")" -lt "$(jl " start restore ")" ]' "the restore did not follow the flash's end: $(tr "\n" "|" < "$P/journal")"
# (R15 B1) an open dispatch with RECOVERY still normal is not "verified": a journaled restore
# (which cancels the dispatch on the phone) is written first
T=dies-dispatched; mkphone diesdispatched; touch "$P/dd_works"; runw M1_GO=1
check '[ $RC = 143 ] && { res | grep -qF "RESULT: rc=143; $VERIFIED_OK" && vok; } && [ "$(ndd)" = 1 ] && has "xf flash dispatched .* open on this boot: a restore cancels it" && grep -q " start restore [0-9]* [^ ]* [0-9a-f]* xf$" "$P/journal"' "an open dispatch taken as verified (rc $RC, $(ndd) writes): $(last)"
T=write-uncertain; mkphone uncertain; TOPW=3 runw M1_GO=1
check '[ $RC = 3 ] && { res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; }' "uncertain write (rc $RC): $(last)"
check '[ "$(ndd)" = 0 ] && has "is still running"' "written while a write ran"
T=reboot-pending; mkphone pending; runw M1_GO=1
check '[ $RC = 3 ] && varmed && [ "$(ndd)" = 0 ] && has "reboot x requested on this boot"' "pending reboot (rc $RC): $(last)"
# (R14 S69) a hanging adb call is bounded (timeout -k): the wrapper ends, with its RESULT line
T=adb-hangs; mkphone ok; touch "$P/hang_getstate"; t0=$SECONDS; runw M1_GO=1; DUR=$((SECONDS - t0))
check '[ $RC = 1 ] && [ $DUR -lt 60 ] && { res | grep -qF "RESULT: rc=1; $VERIFIED_OK" && vok; }' "hanging adb not bounded (rc $RC, $DUR s): $(last)"
T=no-library; mkphone ok; mkdir -p "$W/nolib"; runw "M1_GO=1 CROWNLTE_M1_TOOLS=$W/nolib"
check '[ $RC = 1 ] && has "rt-journal.sh or rt-op.sh missing" && ! started' "missing journal library not refused (rc $RC)"
T=indeterminate; mkphone indeterminate; runw M1_GO=1
check '[ $RC = 1 ] && has "M1 run FAILED: run-trial.sh rc=3" && { res | grep -qF "RESULT: rc=1; $VERIFIED_OK" && vok; }' "(S109, R18b P9) run-trial.sh's rc 3 for an unreadable boot id, then verified (rc $RC): $(last)"
T=no-start; mkphone nostart; runw M1_GO=1
check '[ $RC = 5 ] && has "M1 FAILED: the capture shows no" && { res | grep -qF "RESULT: rc=5; $VERIFIED_OK" && vok; }' "no START after rc 0 (rc $RC): $(last)"

T=capture-secs-700; mkphone ok; CSECS=700; runw M1_GO=1; CSECS=720
check '[ $RC = 0 ] && started' "capture-seconds 700 refused (rc $RC)"

# after a trial the RESULT line keeps its meaning
T=success-result-text; mkphone ok; runw M1_GO=1
check '{ res | grep -qF "RESULT: rc=0; $VERIFIED_OK" && vok; }' "result line: $(last)"

# ==== Sol R10c reproductions for the wrapper (S78, S79, S80) ====
# S78: the exit status follows the final verification (never 4/5 with RECOVERY possibly armed)
T=s78-rc4-armed; mkphone rc4armed; runw M1_GO=1
check '[ $RC = 3 ] && { res | grep -qF "RESULT: rc=3; $ARMEDR" && varmed; } && has "run-trial.sh rc=4"' "S78: rc $RC with $(last)"
# S79: the wrapper passes the completed image digest and the pinned capture digest
T=s79-digests; mkphone ok; runw M1_GO=1
check 'grep -q "^run-trial .*cap.ps1 [0-9a-f]\{64\}$" "$P/calls.log" && grep -q "^expect_cap=$CAPSHA$" "$P/calls.log"' "S79: digests not passed: $(grep -E "^run-trial|^expect_cap" "$P/calls.log" | tr "\n" " ")"
# S80: the cleanup wait for run-trial.sh is bounded
T=s80-child-ignores-term; mkphone ignoreterm; touch "$P/dd_works"
runw_kill "M1_GO=1 CROWNLTE_M1_CHILD_WAIT=5" TERM "$P/rt_running"
check '[ $KILLSECS -le 20 ] && [ $RC = 3 ] && has "still running 5s after the stop request" && varmed && ! has "RECOVERY restored (verified"' "S80: the wrapper waited $KILLSECS s for a child that ignores TERM, or verified beside it (rc $RC)"
pid=$(cat "$P/rt.pid" 2>/dev/null); [ -n "$pid" ] && kill -KILL "$pid" 2>/dev/null
# (R18) ... even while RECOVERY reads normal: never verified beside a run-trial.sh that may still act
T=s80-child-clean; mkphone ignoreterm-clean
runw_kill "M1_GO=1 CROWNLTE_M1_CHILD_WAIT=5" TERM "$P/rt_running"
check '[ $RC = 3 ] && has "still running 5s after the stop request" && varmed && last | grep -q "run-trial.sh (pid [0-9]*) is still running" && ! has "RECOVERY restored (verified"' "R18: verified beside a run-trial.sh that is still running (rc $RC): $(last)"
pid=$(cat "$P/rt.pid" 2>/dev/null); [ -n "$pid" ] && kill -KILL "$pid" 2>/dev/null

# (R18f) A trial can still be finishing its restore work 2500 s after TERM.
# Advance only the wrapper's clock at its first exit poll and let the child finish
# once the wrapper proceeds with that poll. The wrapper must restore the slot.
T=r18f-extended-child-wait; mkphone extended-wait; touch "$P/dd_works"
cat > "$W/child-wait-clock" <<'GATE'
function [ {
	if [[ ${FUNCNAME[1]:-} = wait_child && ${ONEXIT:-0} = 1 && ${2:-} = -lt && ! -e "$PHONE/wait-advanced" ]]; then
		SECONDS=$((SECONDS + 2500))
		shift; set -- "$SECONDS" "$@"
		: > "$PHONE/wait-advanced"
	fi
	if [[ ${FUNCNAME[1]:-} = restore_step && ${RTJ_WHY:-} = 'RECOVERY restored' &&
	      -n ${EXDL:-} && ${RTJ_DEADLINE:-} = "$EXDL" && "$SECONDS" -lt "$EXDL" ]]; then
		: > "$PHONE/restore-before-deadline"
	fi
	builtin [ "$@"
}
sleep() {
	if [[ ${FUNCNAME[1]:-} = nap && -e "$PHONE/wait-advanced" ]]; then
		: > "$PHONE/can-return"
	fi
	command sleep "$@"
}
GATE
runw_kill "M1_GO=1 BASH_ENV=$W/child-wait-clock" TERM "$P/rt_running"
check '[ -e "$P/wait-advanced" ] && [ -e "$P/rt_returned" ] && [ "$RC" = 143 ] && vok && ! has "left alone"' "R18f: wrapper gave up during the extended wait (rc $RC): $(last)"
check '[ -e "$P/restore-before-deadline" ] && [ "$(ndd)" = 1 ] && grep -q "^m1wr1_.* done restore $RESTORE$" "$P/journal"' "R18f: wrapper restore did not complete within the shared deadline (rc $RC, $(ndd) writes)"

# ==== Sol R11 #1 for the wrapper (R17b): verification beside a competing flash ====
R4=4444444444444444444444444444444444444444444444444444444444444444
jw() { local i; for i in $(seq 1 300); do grep -q -- "$1" "$P/journal" && return 0; sleep 0.1; done; return 1; }
# in flight at the final verification's own read: not "verified", restored after it, then verified
T=r11-final-race; mkphone ok; touch "$P/dd_works"; echo $R4 > "$P/racesrc"; echo 2 > "$P/race_read"; echo 3 > "$P/dd_slow"; runw M1_GO=1
jw "^cf done flash"; sleep 0.5
check '[ $RC = 0 ] && { res | grep -qF "RESULT: rc=0; $VERIFIED_OK" && vok; } && grep -q "^cf done flash $R4" "$P/journal" && [ "$(cat "$P/recovery")" = $RESTORE ] && [ "$(grep -n "^cf done flash" "$P/journal" | cut -d: -f1)" -lt "$(grep -n " start restore " "$P/journal" | head -1 | cut -d: -f1)" ]' "R11 #1: the wrapper verified beside a flash in flight (rc $RC, RECOVERY $(cut -c1-8 "$P/recovery")): $(tr "\n" "|" < "$P/journal")"
# in flight at the preflight's own read: refused, run-trial.sh not started
T=r11-preflight-race; mkphone ok; touch "$P/dd_works"; echo $R4 > "$P/racesrc"; echo 1 > "$P/race_read"; echo 3 > "$P/dd_slow"; runw M1_GO=1
jw "^cf done flash"
check '[ $RC = 3 ] && ! started && has "RECOVERY is not the normal image before the trial: refusing (not verified" && varmed' "R11 #1: the preflight verified beside a flash in flight (rc $RC): $(grep -i recovery "$W/out" | tail -2 | tr "\n" " ")"
# (R18 C) in flight at the final verdict's own read: never verified, nothing written after it
T=r11-verdict-race; mkphone ok; touch "$P/dd_works"; echo $R4 > "$P/racesrc"; echo 3 > "$P/race_read"; echo 3 > "$P/dd_slow"; runw M1_GO=1
jw "^cf done flash"; sleep 0.5
check '[ $RC = 3 ] && varmed && ! has "RECOVERY restored (verified" && [ "$(cat "$P/recovery")" = $R4 ]' "R18: verified beside a flash in flight at the verdict (rc $RC): $(last)"

# ==== Sol R12-P (R18) ====
# S101: one owner per phone: a wrapper beside another owner touches nothing
T=s101-owner; mkphone ok; rm -f "$P/oheld"
perl -MFcntl=:flock -e 'open(my $f, ">>", $ARGV[0]) or exit 2; flock($f, LOCK_EX | LOCK_NB) or exit 1; open(my $o, ">", $ARGV[1]); close $o; sleep 30; exit 0' "$P/pc-owner.lock" "$P/oheld" > /dev/null 2>&1 < /dev/null & OH=$!
for i in $(seq 1 50); do [ -e "$P/oheld" ] && break; sleep 0.1; done
runw M1_GO=1; kill $OH 2>/dev/null; wait $OH 2>/dev/null
check '[ $RC = 1 ] && has "refused: another tool owns the phone on this PC" && [ ! -s "$P/calls.log" ] && ! started && last | grep -qF "RESULT: rc=1; $UNVERIFIED"' "S101: a second controller touched the phone (rc $RC): $(head -2 "$P/calls.log" | tr "\n" " ")"
# S101: RECOVERY changed during the NV sampling (after the preflight check): never reported verified
T=s101-nv-race; mkphone ok; echo "1048576 2222222222222222222222222222222222222222222222222222222222222222" > "$P/nv2"; SAMPLE=3
( for i in $(seq 1 100); do [ -e "$P/nvreads" ] && break; sleep 0.1; done; echo abcd > "$P/recovery" ) & runw M1_GO=1; wait; SAMPLE=0
check '[ $RC = 3 ] && has "nv_data.bin changed" && varmed && ! has "RECOVERY not armed"' "S101: the preflight verification reused after the NV sampling (rc $RC): $(last)"
# S103: a second TERM is forwarded to run-trial.sh, which stops at once; the wrapper too (no restore)
T=s103-second-term; mkphone twostage; touch "$P/dd_works"
env --default-signal=INT,TERM,HUP $(wenv) M1_GO=1 bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1 & WP=$!
for i in $(seq 1 1800); do [ -e "$P/rt_running" ] && break; kill -0 $WP 2>/dev/null || break; sleep 0.1; done; sleep 0.3	# (R18b) load-independent
t0=$SECONDS; kill -TERM $WP; for i in $(seq 1 600); do [ -e "$P/got1" ] && break; kill -0 $WP 2>/dev/null || break; sleep 0.1; done; sleep 0.3; kill -TERM $WP; wait $WP; RC=$?; D2=$((SECONDS - t0))
check '[ $RC = 3 ] && has "interrupted again (TERM): forwarded to run-trial.sh" && has "restore-after-hang.sh --reboot-first rtX" && varmed && [ "$(ndd)" = 0 ] && ! has "restore step" && ! kill -0 "$(cat "$P/rt.pid")" 2>/dev/null' "S103: the second TERM not forwarded, or the wrapper went on (rc $RC, $D2 s): $(tail -3 "$W/out" | tr "\n" " ")"
# (R18b P4) two INTs: the child runs in the background (INT ignored there), so the wrapper forwards
# each signal as a TERM; the child stops at once on its second; one verdict
T=p4-double-int; mkphone twostage; touch "$P/dd_works"
set -m	# job control: the wrapper keeps SIGINT (a background job of a non-interactive shell ignores it)
env --default-signal=INT,TERM,HUP $(wenv) M1_GO=1 bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1 & WP=$!
set +m
for i in $(seq 1 1800); do [ -e "$P/rt_running" ] && break; kill -0 $WP 2>/dev/null || break; sleep 0.1; done; sleep 0.3	# (R18b) load-independent
t0=$SECONDS; kill -INT $WP; for i in $(seq 1 600); do [ -e "$P/got1" ] && break; kill -0 $WP 2>/dev/null || break; sleep 0.1; done; sleep 0.3; kill -INT $WP
wait $WP; RC=$?; D2=$((SECONDS - t0)); CHILDDEAD=$(kill -0 "$(cat "$P/rt.pid")" 2>/dev/null && echo no || echo yes)
check '[ $RC = 3 ] && [ "$CHILDDEAD" = yes ] && [ -e "$P/got1" ] && has "restore-after-hang.sh --reboot-first rtX" && varmed && [ "$(ndd)" = 0 ] && ! has "restore step"' "P4: two INTs through the wrapper (rc $RC, child stopped by the time the wrapper exited: $CHILDDEAD, $D2 s): $(tail -3 "$W/out" | tr "\n" " ")"
pid=$(cat "$P/rt.pid" 2>/dev/null); [ -n "$pid" ] && kill -KILL "$pid" 2>/dev/null
# (R18b P2) Lineage's recovery updater enabled: refused before the trial
T=p2-updater; mkphone ok; echo true > "$P/recovery_update"; runw M1_GO=1
check '[ $RC = 1 ] && has "recovery update" && ! started && vok' "P2: the wrapper ran with the recovery updater enabled (rc $RC)"
# (R18c PB2, PS4) signals while the owner lock is being taken (after its keeper holds it): they
# are counted and handled right after it; one TERM: one final verdict, rc 143; two TERMs: the
# second escalates (one verdict, rc 3); a TERM after the final verdict was printed changes nothing
cat > "$W/own-gate" <<'EOF'
_og() { [ -e "$PHONE/own.gated" ] && return 0; : > "$PHONE/own.gated"; : > "$PHONE/own.inflight"; local sp; sleep 6 & sp=$!; while kill -0 $sp 2>/dev/null; do wait $sp; done; return 0; }	# the signals are handled meanwhile (main shell)
read() { [[ ${FUNCNAME[1]:-} == rtj_own && ${BASH_SOURCE[1]:-} == */rt-journal.sh ]] && _og; builtin read "$@"; }
printf() { [[ " $* " == *" modem-m1-run-"* && ${BASH_SOURCE[1]:-} == */rt-journal.sh ]] && _og; builtin printf "$@"; }
cat() {
	[[ "$*" == *.owner && ${BASH_SOURCE[1]:-} == */rt-journal.sh && ${FUNCNAME[1]:-} == rtj_own ]] && _og
	if [[ "${1:-}" == */verdict && -e "$PHONE/verdict_gate" && ! -e "$PHONE/printed" ]]; then
		command cat "$@"; : > "$PHONE/printed"; local i; for ((i = 0; i < 100; i++)); do [ -e "$PHONE/exitcat" ] && break; command sleep 0.1; done; return 0
	fi
	command cat "$@"
}
EOF
owngo() { env --default-signal=INT,TERM,HUP $(wenv) M1_GO=1 BASH_ENV="$W/own-gate" bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1 & WP=$!
	for i in $(seq 1 1800); do [ -e "$P/own.inflight" ] && break; kill -0 $WP 2>/dev/null || break; sleep 0.1; done; }
T=pb2-term-during-own; mkphone ok; owngo; kill -TERM $WP; wait $WP; RC=$?
check '[ -e "$P/own.inflight" ] && [ $RC = 143 ] && vok && ! started' "PB2: a TERM during the owner step (rc $RC, $(nverdict) verdicts): $(tail -2 "$W/out" | tr "\n" " ")"
T=ps4-two-during-own; mkphone ok; owngo; kill -TERM $WP; sleep 0.3; kill -TERM $WP; wait $WP; RC=$?
check '[ -e "$P/own.inflight" ] && [ $RC = 3 ] && varmed && has "interrupted again (TERM)" && ! started' "PS4: the second of two pending TERMs did not escalate (rc $RC, $(nverdict) verdicts): $(tail -2 "$W/out" | tr "\n" " ")"
T=pb2-after-verdict; mkphone ok; touch "$P/verdict_gate"; owngo; kill -TERM $WP
for i in $(seq 1 1800); do [ -e "$P/printed" ] && break; kill -0 $WP 2>/dev/null || break; sleep 0.1; done
kill -TERM $WP; sleep 1; touch "$P/exitcat"; wait $WP; RC=$?
check '[ -e "$P/printed" ] && [ $RC = 143 ] && vok && ! has "interrupted again"' "PB2: a TERM after the printed verdict added one or changed the rc (rc $RC, $(nverdict) verdicts): $(tail -2 "$W/out" | tr "\n" " ")"
# S104: run-trial.sh as a whole is bounded (CROWNLTE_M1_TRIAL_MAX)
T=s104-trial-max; mkphone hang; touch "$P/dd_works"; t0=$SECONDS; runw "M1_GO=1 CROWNLTE_M1_TRIAL_MAX=3"; DUR=$((SECONDS - t0))
check '[ $DUR -lt 90 ] && has "run-trial.sh still running after 3s: stopping it" && ! kill -0 "$(cat "$P/rt.pid")" 2>/dev/null && vok' "S104: no outer deadline on run-trial.sh (rc $RC, $DUR s)"
# S108: --make-record is not an option of the operational tool; the separate writer works
T=s108-make-record; mkphone ok; env $(wenv) M1_GO=1 bash "$WR" --make-record $NVSHA 1048576 "$W/rec.bin" > "$W/out" 2>&1; RC=$?
check '[ $RC = 1 ] && has "not an option of this tool" && [ ! -e "$W/rec.bin" ] && [ ! -s "$P/calls.log" ]' "S108: --make-record accepted (rc $RC)"
rm -f "$W/rec2.bin"; bash "$SRC/modem-m1-make-record.sh" $NVSHA 1048576 "$W/rec2.bin"; RC=$?
check '[ $RC = 0 ] && [ "$(stat -c %s "$W/rec2.bin")" = 4096 ] && [ "$(head -c 17 "$W/rec2.bin")" = CROWNLTE-NVREF-1 ] && grep -aq "^nv_sha256=$NVSHA$" "$W/rec2.bin"' "S108: modem-m1-make-record.sh (rc $RC)"

# A TERM after the child-still-running verdict reaches stdout must leave that verdict and rc final.
T=r18d-childleft-verdict; mkphone ignoreterm-clean
cat > "$W/childleft-gate" <<'EOF'
echo() {
	builtin echo "$@"
	if [[ "$*" == *'RECOVERY MAY BE ARMED: run-trial.sh'* ]]; then
		: > "$PHONE/printed"
		while [ ! -e "$PHONE/release" ]; do sleep 0.1 & wait $!; done
	fi
}
EOF
env --default-signal=INT,TERM,HUP $(wenv) M1_GO=1 CROWNLTE_M1_CHILD_WAIT=2 BASH_ENV="$W/childleft-gate" bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1 & WP=$!
for i in $(seq 1 600); do [ -e "$P/rt_running" ] && break; sleep 0.1; done
kill -TERM "$WP"
for i in $(seq 1 300); do [ -e "$P/printed" ] && break; kill -0 "$WP" 2>/dev/null || break; sleep 0.1; done
kill -TERM "$WP"; sleep 0.3; touch "$P/release"; wait "$WP"; RC=$?
check '[ -e "$P/printed" ] && [ $RC = 3 ] && varmed && [ "$(nverdict)" = 1 ] && ! has "interrupted again"' "PB2: a TERM during the child-still-running verdict caused another verdict (rc $RC, $(nverdict) verdicts)"
pid=$(cat "$P/rt.pid"); kill -KILL "$pid" 2>/dev/null


# A TERM during pre-ownership EXIT and a second after its RESULT reaches stdout.
T=r18e-refusal-result; mkphone ok
cat > "$W/refusal-result-gate" <<'EOF'
function [ {
	if [[ ${ONEXIT:-0} = 1 && ! -e "$PHONE/exit-term" ]]; then
		: > "$PHONE/exit-term"; kill -TERM "$BASHPID"
	fi
	builtin [ "$@"
}
echo() {
	builtin echo "$@"
	if [[ "$*" == *'RESULT: rc=1; refused before touching'* ]]; then
		: > "$PHONE/result-term"; kill -TERM "$BASHPID"
	fi
}
EOF
env --default-signal=INT,TERM,HUP $(wenv) M1_GO=0 BASH_ENV="$W/refusal-result-gate" bash "$WR" "$PACK" "$CSECS" > "$W/out" 2>&1
RC=$?
check '[ -e "$P/exit-term" ] && [ -e "$P/result-term" ] && [ $RC = 1 ] && [ "$(grep -c "RESULT:" "$W/out")" = 1 ] && ! has "RECOVERY MAY BE ARMED" && [ ! -s "$P/calls.log" ]' "18e: refusal printed a second RESULT or changed rc (rc $RC, $(grep -c "RESULT:" "$W/out") results)"

if [ $fails != 0 ]; then echo "modem-m1-run-test: FAIL $fails of $checks checks"; exit 1; fi
echo "modem-m1-run-test: PASS $checks checks"

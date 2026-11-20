#!/bin/bash
# Host test of run-trial.sh, restore-after-hang.sh, rt-journal.sh and rt-op.sh (round 17, 17b) against a
# mocked phone. The fake adb keeps the phone's state in files and runs the REAL rt-op.sh for every
# journal subcommand (state, dispatch, abandon, confirm, init) and every launch (exec: detached,
# its own process group, optionally late or twice), with the phone's paths mapped to those files.
# The phone's reboot is rt-op.sh's own op: a fake `reboot` command (the only one on rt-op.sh's
# restricted PATH, never the host's) schedules the reboot, ends the phone's running processes and
# brings it back on a new boot id. Images are files that hold their own sha256 (a fake sha256sum
# prints that, a fake dd copies it). Modelled (Sol R9, R10, R10c): late launches, duplicate
# launches, a reboot op that arrives on a later boot, clients failing while the phone goes on,
# transient transport states, journal damage, failing syncs, a hash answer from a failed adb call,
# corruption after read-back, a replaced staged image, captures that never end, signals.
# (R17b, Sol R11) a competing flash dispatched or in flight at this side's RECOVERY read, a device
# read that lies, signals after the reboot request (once, twice); (rehearsal A2) a newer op that
# meets a lock held briefly by an older one, the device rehearsal's own reproduction (phone/a2.sh),
# a worker refused while the lock stays held (the PC reacts at once); (R17b d) a power cut that
# loses or damages journal lines: never a false "nothing open, RECOVERY normal". (Sol R11c) A
# reboot command that queued the reboot and then failed or was killed (e); a capture whose native
# Windows child outlives it, or a Windows process query that fails (f).
# usage: run-trial-test.sh <dir with the scripts> <empty workdir>
# Prints "run-trial-test: PASS <n> checks".
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
RT=$SRC/run-trial.sh
RAH=$SRC/restore-after-hang.sh
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BOOT0=0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0
BOOTX=77777777-6666-5555-4444-333322221111
BOOTH=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
export MSYS=winsymlinks:sys	# Git Bash: ln -s makes (exclusive) symlinks, as on the phone
checks=0; fails=0
# every capture stub this test started ends with it (some ignore TERM by design)
endstubs() { local f p; for f in "$W"/*/capture.pid "$W"/*/capchild.pid; do [ -e "$f" ] || continue; read -r p < "$f" && kill -KILL "$p" 2>/dev/null; done; return 0; }
trap endstubs EXIT
# RT_STOP_AT_FAIL=1 (the mutation runner): stop at the first failing check
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; [ -n "${RT_STOP_AT_FAIL:-}" ] && exit 1; fi; return 0; }
WINPIDS=0; [ -r /proc/$$/winpid ] && WINPIDS=1

# identity cygpath (the fakes turn \ into /)
printf '#!/bin/bash\n[ "$1" = -w ] || [ "$1" = -u ] && shift\necho "$1"\n' > "$W/cygpath"
# fake capture: -File <script> -Seconds <n> -Out <file>; behaviour from $PHONE/cap_mode
cat > "$W/ps" <<'EOF'
#!/bin/bash
P=$PHONE
f=; secs=; out=
while [ $# -gt 0 ]; do case "$1" in -File) f=$2; shift ;; -Seconds) secs=$2; shift ;; -Out) out=${2//\\//}; shift ;; esac; shift; done
echo "capture file=$f seconds=$secs out=$out" >> "$P/calls.log"
echo "capture sha=$(sha256sum < "$f" | cut -c1-64)" >> "$P/calls.log"
echo $$ > "$P/capture.pid"
winpid() { [ -e "$P/nowinpid" ] || { mkdir -p "$WINPROC/$1"; echo "7$1" > "$WINPROC/$1/winpid"; }; }
winpid $$
# the mock Windows process table: "<windows pid> <parent windows pid> <creation ticks> <real pid>"
echo "7$$ 1 $(date +%s%N) $$" >> "$P/winprocs"
# a native (non-MSYS) Windows child: detached, so neither /proc's parent links nor a TERM to the
# capture's own tree reach it; only the Windows process table knows it
native() { local c; c=$(bash -c 'sleep "$0" > /dev/null 2>&1 < /dev/null & echo $!' "$1"); echo "$c" > "$P/nativechild.pid"; echo "7$c 7$$ $(date +%s%N) $c" >> "$P/winprocs"; }
mode=ok; [ -e "$P/cap_mode" ] && read -r mode < "$P/cap_mode"
cs=3; [ -e "$P/cap_secs" ] && read -r cs < "$P/cap_secs"
[ "$mode" = fail ] && { echo "port: failed"; exit 1; }
echo "READY sent at 0.5s"
case $mode in	# captures that never end on their own
hangwrite) sleep 600; exit 0 ;;
hangtree) sleep 600 & echo $! > "$P/capchild.pid"; winpid $!; wait; exit 0 ;;
hangtreeign) bash -c "trap '' TERM; while :; do sleep 1; done" & echo $! > "$P/capchild.pid"; winpid $!; wait; exit 0 ;;
hangclose)
	echo "PROBE + ROMRAM-START sent at 1.0s"
	printf '%s\n' '14,2025,36023837,-;crownlte-diag: ROMRAM container outer_pid=142 started at 33834 ms' >> "$out"
	echo "done bytes=120 probeSent=True"; sleep 600; exit 0 ;;
ignoreterm) trap '' TERM; while :; do sleep 1; done ;;
hangnative) native 600; sleep 600; exit 0 ;;
esac
case $mode in nativechild) native 40; mode=ok ;; nativeends) native 1; mode=ok ;; esac
[ "$mode" != probefalse ] && echo "PROBE + ROMRAM-START sent at 1.0s"
sleep "$cs"
rec='14,2025,36023837,-;crownlte-diag: ROMRAM container outer_pid=142 started at 33834 ms; SIGKILL at 575 s; restart at 600 s'
case $mode in
ok) printf '%s\n' "$rec" >> "$out"; echo "done bytes=120 probeSent=True" ;;
nostart) printf 'serial without the container record\n' >> "$out"; echo "done bytes=34 probeSent=True" ;;
ready) printf 'serial' >> "$out"; echo "done bytes=6" ;;
bytes0) : >> "$out"; echo "done bytes=0 probeSent=True" ;;
probefalse) printf 'serial' >> "$out"; echo "done bytes=6 probeSent=False" ;;
noline) echo "port: something" ;;
failafter) printf '%s\n' "$rec" >> "$out"; echo "done bytes=120 probeSent=True"; exit 1 ;;
esac
exit 0
EOF
# the mock Windows process query (RUN_TRIAL_WINPS): "<pid> <parent pid> <ticks>" of every live
# process of the mock table; winps_fail: the query fails
cat > "$W/winps" <<'EOF'
#!/bin/bash
[ -e "$PHONE/winps_fail" ] && exit 1
[ -e "$PHONE/winprocs" ] || exit 0
while read -r w pp t r; do kill -0 "$r" 2>/dev/null && echo "$w $pp $t"; done < "$PHONE/winprocs"
exit 0
EOF
chmod +x "$W/winps"
# the phone's tools for the mapped rt-op.sh (fbin) and a toolbin with only what it needs (no reboot)
mkdir -p "$W/fbin/nosync" "$W/fbin/nogrep" "$W/toolbin"
for t in cat tail grep ln readlink rm mkdir chmod cp cut sleep mv head; do ln -s "$(command -v $t)" "$W/toolbin/$t"; done
cat > "$W/fbin/sha256sum" <<'EOF'
#!/bin/bash
for f; do [ -f "$f" ] || { echo "sha256sum: $f: No such file" >&2; exit 1; }; read -r h < "$f"
	# R17b: the device-side read of RECOVERY lies (always the normal image)
	[ -e "$PHONE/opsha_lie" ] && [[ $f == */RECOVERY ]] && h=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
	# R17b: every device-side read of RECOVERY happens under a lock
	# (the lock of the current boot, held by a live process; builtins only: rt-op.sh's PATH is short)
	if [[ $f == */RECOVERY ]]; then
		read -r cb < "$PHONE/boot"; t=; [ -L "$PHONE/rt-lk.$cb" ] && t=$(readlink "$PHONE/rt-lk.$cb")
		{ [ -n "$t" ] && kill -0 "${t%%:*}" 2>/dev/null; } || echo "unlocked-recovery-read" >> "$PHONE/events"
	fi
	echo "$h  $f"
	# S79: the staged image replaced right after the worker hashed an image
	[ -e "$PHONE/swap_after_hash" ] && [[ $f != */RECOVERY ]] && { echo 2222222222222222222222222222222222222222222222222222222222222222 > "$PHONE/staged"; rm -f "$PHONE/swap_after_hash"; }
	# S75: RECOVERY corrupted right after the worker read it back
	[ -e "$PHONE/corrupt_after_readback" ] && [[ $f == */RECOVERY ]] && [ "$h" != 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e ] && { echo baadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaad > "$f"; rm -f "$PHONE/corrupt_after_readback"; }
done
EOF
cat > "$W/fbin/dd" <<'EOF'
#!/bin/bash
export PATH=/usr/bin:/bin:$PATH	# the mock's own machinery (rt-op.sh runs with a restricted PATH)
for a; do case "$a" in if=*) i=${a#if=} ;; of=*) o=${a#of=} ;; esac; done
read -r h < "$i"; k=flash; [ "$h" = 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e ] && k=restore
echo "dd-$k-start" >> "$PHONE/events"; touch "$PHONE/dd_${k}_started"
[ -e "$PHONE/cap_mutate_dd" ] && [ $k = flash ] && echo "# changed during the flash" >> "$PHONE/mycap.ps1"
s=0; [ -e "$PHONE/dd_slow" ] && read -r s < "$PHONE/dd_slow"
[ -e "$PHONE/dd_hang" ] && s=30
sleep "$s"
cp "$i" "$o" || exit 1
echo "dd-$k-wrote $(head -c 64 "$o")" >> "$PHONE/events"
echo "dd-$k-end" >> "$PHONE/events"
EOF
printf '#!/bin/bash\nexit 0\n' > "$W/fbin/sync"
printf '#!/bin/bash\nexit 1\n' > "$W/fbin/nosync/sync"
printf '#!/bin/bash\nexit 2\n' > "$W/fbin/nogrep/grep"
# the phone's reboot command (rt-op.sh's op): $1 recovery or nothing (the system)
cat > "$W/fbin/reboot" <<'EOF'
#!/bin/bash
export PATH=/usr/bin:/bin:$PATH	# the mock's own machinery (rt-op.sh runs with a restricted PATH)
P=$PHONE
rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
if [ "${1:-}" = recovery ]; then mode=$(rd reboot_mode ok); tgt=recovery; else mode=$(rd sys_reboot_mode ok); tgt=system; fi
echo "reboot-cmd $tgt" >> "$P/events"
case $mode in cmdfail) exit 1 ;; noop) exit 0 ;; esac	# (queuefail, queuekill: below)
export mode tgt
bash -c 'set -m; (
	P=$PHONE
	rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
	sleep "$(rd late_delay 0)"
	if [ "$tgt" = recovery ]; then echo "rebooted recovery=$(rd RECOVERY)" >> "$P/events"; else echo "rebooted system" >> "$P/events"; fi
	touch "$P/rebooted_flag"
	[ -e "$P/pgids" ] && while read -r g; do kill -KILL -- "-$g" 2>/dev/null; done < "$P/pgids"
	: > "$P/pgids"
	rm -f "$P/online"
	[ "$mode" = noreturn ] && exit 0
	sleep "$(rd return_delay 2)"
	case $mode in
	sameboot) ;;
	emptyboot) touch "$P/bootid_unreadable"; echo 1111aaaa-2222-3333-4444-$(printf "%012d" $RANDOM) > "$P/boot" ;;
	*) echo 1111aaaa-2222-3333-4444-$(printf "%012d" $RANDOM) > "$P/boot" ;;
	esac
	touch "$P/online" ) > /dev/null 2>&1 < /dev/null &'
# (Sol R11c e) the reboot is queued, and then the command fails or is killed
case $mode in queuefail) exit 1 ;; queuekill) kill -KILL $$ ;; esac
exit 0
EOF
# launch <delay> <args for rt-op.sh exec>: as on the phone: detached, its own process group
# (setsid there, job control here); recorded so that a reboot ends it once it runs
cat > "$W/launch" <<'EOF'
#!/bin/bash
d=$1; shift
path=$W_FBIN:$W_TOOLBIN; [ -e "$PHONE/journal_nosync" ] && path=$W_FBIN/nosync:$path
[ -e "$PHONE/op_nogrep" ] && path=$W_FBIN/nogrep:$path
bash -c 'set -m; d=$0; p=$1; shift; ( sleep "$d"; echo $BASHPID >> "$PHONE/pgids"; echo "launch $1 $2" >> "$PHONE/events"; PATH=$p exec "$BASH_BIN" "$PHONE/rt-op.sh" exec "$@" ) > /dev/null 2>&1 < /dev/null &' "$d" "$path" "$@"
EOF
# fake adb. State files: online, tseq, kernel, RECOVERY, bright, staged, boot, journal,
# journal.init, reboot_mode, sys_reboot_mode, return_delay, late_delay, dispatch_rc, nolaunch,
# dup_launch, launch_delay_<op>, slow_launch, bootid_unreadable, journal_nosync, op_nogrep,
# sha_lie, state_fail, push_swap, race_read, race_launch_delay, racesrc, hold_lock, hold_secs.
cat > "$W/adb" <<'EOF'
#!/bin/bash
P=$PHONE
echo "[${ANDROID_SERIAL-unset}] $*" >> "$P/calls.log"
[ "$1" = -s ] && shift 2
rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
state() {
	if [ -s "$P/tseq" ]; then local s; s=$(head -1 "$P/tseq"); sed -i 1d "$P/tseq"; echo "$s"; return; fi
	[ -e "$P/online" ] && echo device || echo none
}
case "$1" in
get-state)
	case $(state) in
	device) echo device ;;
	offline) echo "error: device offline" >&2; exit 1 ;;
	unauthorized) echo "error: device unauthorized." >&2; exit 1 ;;
	*) echo "error: no devices/emulators found" >&2; exit 1 ;;
	esac ;;
push)
	[ -e "$P/online" ] || exit 1; src=${2//\\//}
	case "$3" in
	*/rt-op.sh) sha256sum < "$src" | cut -c1-64 > "$P/opsha" ;;
	*) sha256sum < "$src" | cut -c1-64 > "$P/staged"
	   [ -e "$P/push_swap" ] && echo 1111111111111111111111111111111111111111111111111111111111111111 > "$P/staged" ;;
	esac
	echo "1 file pushed" ;;
reboot) echo "UNEXPECTED adb reboot (R17: only the phone's rt-op.sh reboots)" >> "$P/calls.log"; exit 1 ;;
shell)
	[ -e "$P/online" ] || { echo "error: device offline" >&2; exit 1; }
	shift; c="$*"
	inner=; case "$c" in "su -c '"*"'") inner=${c#"su -c '"}; inner=${inner%"'"} ;; esac
	path=$W_FBIN:$W_TOOLBIN; [ -e "$P/journal_nosync" ] && path=$W_FBIN/nosync:$path
	case "$c" in
	"uname -r") rd kernel 4.9.337-lineage ;;
	"getprop sys.boot_completed") echo 1 ;;
	"cat /proc/sys/kernel/random/boot_id") [ -e "$P/bootid_unreadable" ] && exit 1; rd boot "" ;;
	*"setsid sh /data/local/tmp/rt-op.sh exec "*)
		a=${inner#setsid sh /data/local/tmp/rt-op.sh exec }; a=${a%% </dev/null*}
		read -r op id b src sha <<< "$a"
		src=${src/\/data\/local\/tmp\/trial-recovery.img/$P/staged}
		src=${src/\/data\/local\/tmp\/bright-recovery.img/$P/bright}
		echo "dispatch $op $id" >> "$P/events"
		[ -e "$P/slow_launch" ] && sleep "$(rd slow_launch 0)"
		# (R17b, A2) hold_lock <op>: at this launch a live process holds the lock for hold_secs
		if [ -e "$P/hold_lock" ] && [ "$(rd hold_lock "")" = "$op" ]; then
			rm -f "$P/hold_lock"
			hp=$(bash -c 'sleep "$0" > /dev/null 2>&1 < /dev/null & echo $!' "$(rd hold_secs 16)")
			ln -s "$hp:hold" "$P/rt-lk.$b"
		fi
		if [ ! -e "$P/nolaunch" ]; then
			"$W_FBIN/../launch" "$(rd launch_delay_$op 0)" $op $id $b $src $sha
			[ -e "$P/dup_launch" ] && "$W_FBIN/../launch" 1 $op $id $b $src $sha
		fi
		exit "$(rd dispatch_rc 0)" ;;
	*"sh /data/local/tmp/rt-op.sh "*)
		[ -e "$P/state_fail" ] && exit 1
		a=${inner#sh /data/local/tmp/rt-op.sh }
		PATH=$path "$BASH_BIN" "$P/rt-op.sh" $a ;;
	*"sha256sum /dev/block/by-name/RECOVERY"*)
		[ -e "$P/sha_lie" ] && { echo "8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e  /dev/block/by-name/RECOVERY"; exit 124; }
		# (Sol R11 #1) a competing flash "cf" of $P/racesrc, dispatched through the real rt-op.sh at
		# this side's N-th RECOVERY read (race_read = N) and launched: in flight (started, its dd
		# under way) or, with race_launch_delay, only dispatched when this read answers
		if [ -e "$P/race_read" ]; then
			n=$(( $(rd nread 0) + 1 )); echo $n > "$P/nread"
			if [ "$n" = "$(rd race_read 1)" ]; then
				b=$(rd boot ""); PATH=$path "$BASH_BIN" "$P/rt-op.sh" dispatch cf flash $b > "$P/race.out" 2>&1
				"$W_FBIN/../launch" "$(rd race_launch_delay 0)" flash cf $b "$P/racesrc" "$(rd racesrc "")"
				if [ "$(rd race_launch_delay 0)" = 0 ]; then for i in $(seq 1 150); do grep -q "^cf start " "$P/journal" && break; sleep 0.1; done; fi
			fi
		fi
		echo "$(rd RECOVERY)  /dev/block/by-name/RECOVERY" ;;
	*"sha256sum /data/local/tmp/bright-recovery.img"*) echo "$(rd bright)  /data/local/tmp/bright-recovery.img" ;;
	*"sha256sum /data/local/tmp/trial-recovery.img"*) echo "$(rd staged)  /data/local/tmp/trial-recovery.img" ;;
	*"sha256sum /data/local/tmp/rt-op.sh"*) [ -e "$P/opsha" ] && echo "$(rd opsha)  /data/local/tmp/rt-op.sh" ;;
	*"sha256sum /dev/block/by-name/BOOT"*) echo "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  /dev/block/by-name/BOOT" ;;
	*"cat /data/local/tmp/rt-journal2"*) cat "$P/journal" ;;
	*"grep ^boot="*) echo "boot=booted" ;;
	*"rm -f /data/local/tmp/trial-recovery.img"*) touch "$P/trial_removed" ;;
	*pmsg-ramoops*) echo "[  602.284874] reboot: Restarting system" ;;
	*reset_reason*) echo "reason" ;;
	*) echo "UNEXPECTED shell $c" >> "$P/calls.log"; exit 1 ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
# fake taskkill: records the call only (a stub that ignores TERM models TerminateProcess delayed
# by pending serial I/O)
printf '#!/bin/bash\necho "taskkill $*" >> "$PHONE/calls.log"\n' > "$W/taskkill"
chmod +x "$W/cygpath" "$W/ps" "$W/adb" "$W/launch" "$W/taskkill" "$W/fbin/"* "$W/fbin/"*/* 2>/dev/null
printf 'capture script\n' > "$W/cap.ps1"
mkdir -p "$W/tmp" "$W/winproc"
export W_FBIN=$W/fbin W_TOOLBIN=$W/toolbin BASH_BIN=$(command -v bash)

# setup <name>: a phone on 4.9 with the normal RECOVERY and bright image, an initialized journal,
# and a trial dir. The phone's rt-op.sh is the real one with its paths mapped to the state files.
setup() {
	T=$1
	PHONE=$W/$T; export PHONE
	mkdir -p "$PHONE/trial"
	TD=$PHONE/trial
	head -c 4096 /dev/urandom > "$TD/recovery.img"
	IMG=$(sha256sum < "$TD/recovery.img" | cut -c1-64)
	: > "$PHONE/calls.log"; : > "$PHONE/events"; : > "$PHONE/pgids"
	printf 'i0 init %s\n' $BOOT0 > "$PHONE/journal"; : > "$PHONE/journal.init"
	touch "$PHONE/online"
	echo 4.9.337-lineage > "$PHONE/kernel"
	echo $RESTORE > "$PHONE/RECOVERY"; echo $RESTORE > "$PHONE/bright"
	echo $BOOT0 > "$PHONE/boot"
	sed -e "s#^D=/data/local/tmp\$#D=$PHONE#" -e "s#^J=/data/local/tmp/rt-journal2\$#J=$PHONE/journal#" \
	    -e "s#^M=/data/local/tmp/rt-journal2.init\$#M=$PHONE/journal.init#" -e "s#^T=/dev/block/by-name/RECOVERY\$#T=$PHONE/RECOVERY#" \
	    -e "s#^BF=/proc/sys/kernel/random/boot_id\$#BF=$PHONE/boot#" -e "s#^PRIV=/data/local/tmp/rt-priv\$#PRIV=$PHONE/rt-priv#" \
	    -e "s#^HOLD=120\$#HOLD=4#" "$SRC/rt-op.sh" > "$PHONE/rt-op.sh"
	# never the host's own reboot (the build host runs this as root): rt-op.sh's RB is the bare
	# name, found only on its restricted PATH (fbin, toolbin)
	grep -qx 'RB=reboot' "$PHONE/rt-op.sh" && ! grep -v '^[[:space:]]*#' "$PHONE/rt-op.sh" | grep -q '/data/local/tmp\|/dev/block\|/proc/sys' ||
		{ echo "ABORT: the mapped rt-op.sh is not safe to run here"; exit 2; }
	[ ! -e "$W/toolbin/reboot" ] || { echo "ABORT: a reboot in toolbin"; exit 2; }
}
renv() { echo RUN_TRIAL_WINPS="$W/winps" RUN_TRIAL_WINPROC="$W/winproc" WINPROC="$W/winproc" TMPDIR="$W/tmp" PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RUN_TRIAL_TASKKILL="$W/taskkill" RUN_TRIAL_ADB="$W/adb" RUN_TRIAL_PS="$W/ps" RUN_TRIAL_CYGPATH="$W/cygpath" RUN_TRIAL_TOOLS="$SRC" RUN_TRIAL_REBOOT_GRACE=${TGRACE:-4} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 RETURN_SECS=${TRET:-15}; }
go() { local t0=$SECONDS; env $(renv) ${GOENV:-} timeout 300 bash "$RT" "$TD" ${GOSECS:-3} "${GOCAP:-$W/cap.ps1}" ${GO4:-} > "$PHONE/out" 2>&1; RC=$?; DUR=$((SECONDS - t0)); }
go_sig() { # $1 signal, $2 file that marks the moment
	local p i
	env --default-signal=INT,TERM,HUP $(renv) ${GOENV:-} bash "$RT" "$TD" ${GOSECS:-3} "$W/cap.ps1" > "$PHONE/out" 2>&1 &
	p=$!
	for i in $(seq 1 300); do [ -e "$2" ] && break; sleep 0.1; done
	sleep 0.3
	SIGT0=$SECONDS; kill -"$1" "$p"
	wait "$p"; RC=$?; SIGDUR=$((SECONDS - SIGT0))
}
# the restorer's process guard looks only at this test's own processes
rah() { env PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RAH_POLL=1 RAH_PROC_RE="$W/.*(run-trial|modem-m1-run)[.]sh( |\$)" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=${RWAIT:-20} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RAH" "$@" > "$PHONE/out" 2>&1; RC=$?; }
has() { grep -q -- "$1" "$PHONE/out"; }
ev() { grep -c -- "^$1\$" "$PHONE/events"; }
rec() { cat "$PHONE/RECOVERY"; }
jr() { grep -q -- "$1" "$PHONE/journal"; }
jline() { grep -n -- "$1" "$PHONE/journal" | head -1 | cut -d: -f1; }
jbefore() { local a b; a=$(jline "$1"); b=$(jline "$2"); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
before() { local a b; a=$(grep -n -- "^$1" "$PHONE/events" | head -1 | cut -d: -f1); b=$(grep -n -- "^$2" "$PHONE/events" | head -1 | cut -d: -f1); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
pinned() { ! grep -v '^\[PHONE_SERIAL\] ' "$PHONE/calls.log" | grep -q '^\['; }
pinned_s() { ! grep '^\[' "$PHONE/calls.log" | grep -vq -- ' -s PHONE_SERIAL '; }
capdead() { local p; read -r p < "$PHONE/capture.pid" 2>/dev/null || return 0; ! kill -0 "$p" 2>/dev/null; }
prog() { grep -q -- "$1" "$TD/trial-progress.log"; }
waitfor() { local i; for i in $(seq 1 ${2:-200}); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
jwait() { local i; for i in $(seq 1 $((${2:-30} * 10))); do grep -q -- "$1" "$PHONE/journal" && return 0; sleep 0.1; done; return 1; }
nrestore() { grep -c " start restore " "$PHONE/journal"; }
noadbreboot() { ! grep -q "UNEXPECTED adb reboot" "$PHONE/calls.log"; }
# disp <id> <op> [boot]: a dispatch line; op <op> <id> [src sha]: rt-op.sh exec in the foreground
disp() { echo "$1 dispatched $2 ${3:-$BOOT0}" >> "$PHONE/journal"; }
op() { ( PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" exec "$1" "$2" "${OPBOOT:-$BOOT0}" ${3:+"$3"} ${4:+"$4"} ) > /dev/null 2>&1 < /dev/null; }
opstate() { PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" state "$(cat "$PHONE/boot")" "$@" 2>/dev/null; }
lockpid() { local t; t=$(readlink "$PHONE/rt-lk.$BOOT0" 2>/dev/null); echo "${t%%:*}"; }
tsec() { local t; t=$(grep -m1 -- "$2" "$1" | grep -o '[0-9][0-9]:[0-9][0-9]:[0-9][0-9]' | head -1); [ -n "$t" ] && echo $((10#${t:0:2} * 3600 + 10#${t:3:2} * 60 + 10#${t:6:2})); }
# killrt <signal> [all|twice]: one signal to this test's run-trial.sh, its main process only (the child of
# its timeout wrapper, as the M1 wrapper's kill -TERM <pid>); never to the timeout wrapper, which
# would forward a second one. "all": to every process with its command line (its subshells too,
# the capture supervisor among them), as a pkill -f would.
killrt() {
	local c l p q pl
	for c in /proc/[0-9]*/cmdline; do
		l=$( { tr '\0' ' ' < "$c"; } 2>/dev/null) || continue
		[[ $l == timeout* ]] && continue
		[[ $l == *"run-trial.sh $TD "* ]] || continue
		p=${c#/proc/}; p=${p%/cmdline}
		if [ "${2:-}" != all ]; then
			if [ -r "/proc/$p/ppid" ]; then q=$( { cat "/proc/$p/ppid"; } 2>/dev/null) || continue	# Cygwin/MSYS
			else q=$( { cut -d' ' -f4 < "/proc/$p/stat"; } 2>/dev/null) || continue; fi
			pl=$( { tr '\0' ' ' < "/proc/$q/cmdline"; } 2>/dev/null) || continue
			[[ $pl == timeout* ]] || continue
		fi
		kill -"$1" "$p" 2>/dev/null
		# "twice": the second signal to the same pid once the first was acknowledged in its log
		if [ "${2:-}" = twice ]; then
			for q in $(seq 1 100); do grep -q "interrupted ($1)" "$PHONE/out" 2>/dev/null && break; sleep 0.1; done
			sleep 0.5; kill -"$1" "$p" 2>/dev/null
		fi
	done
	return 0
}
# opv <sha256>: rt-op.sh verify on the phone, in the foreground (VB: the boot it names)
opv() { PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" verify "${VB:-$BOOT0}" "$1" 2>/dev/null; }
killcap() { local p; { read -r p < "$PHONE/capture.pid"; } 2>/dev/null && kill -KILL "$p" 2>/dev/null; { read -r p < "$PHONE/capchild.pid"; } 2>/dev/null && kill -KILL "$p" 2>/dev/null; return 0; }

# ---- the normal run ---------------------------------------------------------------------
T=normal; setup normal; go
check '[ $RC = 0 ]' "rc $RC: $(tail -3 "$PHONE/out" | tr "\n" " ")"
check '[ "$(rec)" = $RESTORE ] && [ -e "$PHONE/trial_removed" ]' "RECOVERY not restored, or staged image left"
check 'has "preflight: 4.9 phone, normal RECOVERY, verified restore source" && has "RECOVERY=$IMG BOOT=$BOOTH"' "preflight/readback lines"
check 'has "capture 3s + reboot recovery" && has "capture done (rc 0): done bytes=120 probeSent=True" && has "capture exited after [0-9]*s, before its deadline"' "capture lines"
check 'has "wait for Lineage" && has "kernel 4.9.337-lineage" && has "RECOVERY restored (verified $RESTORE)" && has "serial bytes"' "return lines"
check 'pinned && noadbreboot' "an adb call not pinned to PHONE_SERIAL, or adb itself rebooted the phone"
check 'jr " start flash " && jr " done flash $IMG" && jr " requested reboot-recovery $BOOT0" && jr " confirmed reboot-recovery " && jr " done restore $RESTORE"' "journal lines: $(tr "\n" "|" < "$PHONE/journal")"
check 'jbefore " done flash " " requested reboot-recovery " && jbefore " confirmed reboot-recovery " " start restore "' "journal order"
check 'grep -q "^rebooted recovery=$IMG" "$PHONE/events" && grep -q "^reboot-cmd recovery" "$PHONE/events"' "the phone did not reboot itself with the trial image"
check 'prog flash-start && prog "flash-done rc=0" && prog reboot-start && prog "restore-done rc=0" && [ -s "$TD/journal-tail.txt" ] && [ -s "$TD/supervisor.log" ]' "progress log / journal tail / supervisor log"
check '! grep -q UNEXPECTED "$PHONE/calls.log" && ! has "capture timed out" && ! grep -q "^taskkill" "$PHONE/calls.log"' "unexpected call: $(grep UNEXPECTED "$PHONE/calls.log" | head -1)"
check '[ "$(grep -c "^dd-flash-wrote $IMG" "$PHONE/events")" = 1 ] && [ ! -e "$PHONE/rt-priv" -o -z "$(ls -A "$PHONE/rt-priv" 2>/dev/null)" ]' "the private copies were not written or not removed"
check '[ "$(opstate | grep "^state ")" = "state clear" ]' "the journal is not clear after the run: $(opstate | tr "\n" "|")"
check '! grep -q unlocked-recovery-read "$PHONE/events"' "R17b: a device-side RECOVERY read outside the lock"
T=serial-preset; setup serial-preset
env $(renv) ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && ! grep -v "^\[emulator-5554\] " "$PHONE/calls.log" | grep -q "^\["' "a preset ANDROID_SERIAL is kept (default pin only)"
T=ready-capture; setup ready-capture; echo ready > "$PHONE/cap_mode"; go
check '[ $RC = 0 ]' "a READY-only capture (legacy, no container record needed) passes (rc $RC)"
T=archive; setup archive; for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log journal-tail.txt; do echo old > "$TD/$f"; done; go
check '[ $RC = 0 ] && has "earlier attempt.s files moved to $TD/attempt-" && [ "$(cat "$TD"/attempt-*/done.flag)" = old ] && [ "$(cat "$TD"/attempt-*/journal-tail.txt)" = old ]' "archiving (rc $RC)"
T=sleep-call; setup sleep-call; cp "$W/cap.ps1" "$PHONE/romram-capture.ps1"
(cd "$PHONE" && env $(renv) RETURN_SECS=600 timeout 300 bash "$RT" "$TD" 470 romram-capture.ps1) > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && grep -q " seconds=470 " "$PHONE/calls.log" && has "capture 470s + reboot recovery" && has "capture script romram-capture.ps1: private copy "' "sleep-trial call (rc $RC)"

# ---- refusals before arming (nothing written) ----------------------------------------------
T=not-49; setup not-49; echo 6.12.93-crownlte > "$PHONE/kernel"; go
check '[ $RC = 1 ] && has "refused: the phone is not on its normal 4.9 system" && [ "$(ev dd-flash-start)" = 0 ]' "not on 4.9 (rc $RC)"
T=recovery-not-normal; setup recovery-not-normal; echo abcd > "$PHONE/RECOVERY"; go
check '[ $RC = 1 ] && has "refused: RECOVERY is not the normal image before the trial" && [ "$(ev dd-flash-start)" = 0 ]' "RECOVERY not normal (rc $RC)"
T=bright-wrong; setup bright-wrong; echo 0000 > "$PHONE/bright"; go
check '[ $RC = 1 ] && has "refused: /data/local/tmp/bright-recovery.img on the phone is missing or not the normal image" && [ "$(ev dd-flash-start)" = 0 ]' "bad source (rc $RC)"
T=boot0-unreadable; setup boot0-unreadable; touch "$PHONE/bootid_unreadable"; go
check '[ $RC = 1 ] && has "refused: the 4.9 boot id is unreadable" && [ "$(ev dd-flash-start)" = 0 ]' "unreadable boot id (rc $RC)"
T=unfinished-other-boot; setup unfinished-other-boot; printf 'old dispatched flash %s\nold start flash 999999 %s\n' $BOOTX $BOOTX > "$PHONE/journal"
sed -i "1i i0 init $BOOTX" "$PHONE/journal"; go
check '[ $RC = 1 ] && has "refused: the journal shows old flash started on an earlier boot" && [ "$(ev dd-flash-start)" = 0 ]' "an unfinished write from another boot (rc $RC)"
T=pending-this-boot; setup pending-this-boot; printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 999999 %s\nr requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"; go
check '[ $RC = 1 ] && has "refused: the journal shows reboot r requested on this boot" && [ "$(ev dd-flash-start)" = 0 ]' "a reboot requested on this boot (rc $RC)"
T=pending-happened; setup pending-happened; printf 'i0 init %s\nr dispatched reboot-recovery %s\nr start reboot-recovery 999999 %s\nr requested reboot-recovery %s\n' $BOOTX $BOOTX $BOOTX $BOOTX > "$PHONE/journal"; go
check '[ $RC = 0 ] && jr "^r confirmed reboot-recovery $BOOT0"' "a reboot requested on an earlier boot is confirmed (rc $RC)"
T=open-dispatch; setup open-dispatch; disp old flash; go
check '[ $RC = 1 ] && has "refused: the journal shows old flash dispatched on this boot without a start" && [ "$(ev dd-flash-start)" = 0 ]' "an open dispatch did not fence the preflight (rc $RC)"
T=dispatch-other-boot; setup dispatch-other-boot; printf 'i0 init %s\nold dispatched flash %s\n' $BOOTX $BOOTX > "$PHONE/journal"; go
check '[ $RC = 0 ]' "a dispatch of an earlier boot (it can never start) fenced (rc $RC)"
# S74: the journal grammar is strict; damage fences; a missing journal is never recreated
for d in truncated sameboot unterminated unknown startnodisp doneofreboot reuse bootback empty cancelbyflash currentearlier failedafterrequest; do
	T=s74-$d; setup s74-$d
	case $d in
	truncated) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s\nr requeste reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	sameboot) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s\nr requested reboot-recovery %s\nr confirmed reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	unterminated) printf 'f dispatched flash %s' $BOOT0 >> "$PHONE/journal" ;;
	unknown) printf 'f resolved flash %s\n' $BOOT0 >> "$PHONE/journal" ;;
	startnodisp) printf 'f start flash 9 %s\n' $BOOT0 >> "$PHONE/journal" ;;
	doneofreboot) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s\nr done reboot-recovery %s\n' $BOOT0 $BOOT0 $RESTORE >> "$PHONE/journal" ;;
	reuse) printf 'f dispatched flash %s\nf failed flash busy\nf dispatched flash %s\n' $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	bootback) printf 'i0 init %s\nx dispatched flash %s\ny dispatched flash %s\n' $BOOT0 $BOOTX $BOOT0 > "$PHONE/journal"
		echo 99999999-8888-7777-6666-555555555555 > "$PHONE/boot" ;;	# a third boot: only the going-back rule applies
	empty) : > "$PHONE/journal" ;;
	currentearlier) printf 'i0 init %s\nx dispatched flash %s\n' $BOOT0 $BOOTX > "$PHONE/journal" ;;	# the phone is on B0 again
	failedafterrequest) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s\nr requested reboot-recovery %s\nr failed reboot-recovery reboot-cmd\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;	# (R17b e)
	cancelbyflash) printf 'f dispatched flash %s\ng dispatched flash %s\ng start flash 9 %s\nf cancelled flash g\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	esac
	rah --status
	check '[ $RC = 3 ] && has "journal: damaged"' "S74 $d: damage not fenced (rc $RC): $(grep journal: "$PHONE/out" | head -2 | tr "\n" " ")"
	rah
	check '[ $RC = 3 ] && has "the phone journal is damaged" && [ "$(ev dd-restore-start)" = 0 ]' "S74 $d: the restorer acted on a damaged journal (rc $RC)"
done
go
check '[ $RC = 1 ] && has "refused: the phone journal is damaged" && [ "$(ev dd-flash-start)" = 0 ]' "S74: a trial over a damaged journal (rc $RC)"
T=s74-missing; setup s74-missing; rm -f "$PHONE/journal"; go
check '[ $RC = 1 ] && has "missing although it was initialized" && [ ! -e "$PHONE/journal" ] && [ "$(ev dd-flash-start)" = 0 ]' "S74: a missing journal recreated or not refused (rc $RC)"
T=uninitialized; setup uninitialized; rm -f "$PHONE/journal" "$PHONE/journal.init"; go
check '[ $RC = 1 ] && has "not initialized (restore-after-hang.sh --init-journal" && [ ! -e "$PHONE/journal" ]' "an uninitialized journal (rc $RC)"
rah --init-journal
check '[ $RC = 0 ] && has "journal initialized on boot $BOOT0" && [ -e "$PHONE/journal.init" ] && [ "$(wc -l < "$PHONE/journal")" = 1 ]' "--init-journal (rc $RC)"
rah --init-journal
check '[ $RC = 3 ] && has "the journal or its marker exists"' "--init-journal twice (rc $RC)"
go
check '[ $RC = 0 ]' "a trial after --init-journal (rc $RC)"
T=init-armed; setup init-armed; rm -f "$PHONE/journal" "$PHONE/journal.init"; echo abcd > "$PHONE/RECOVERY"; rah --init-journal
check '[ $RC = 3 ] && has "initialized only over a verified normal RECOVERY" && [ ! -e "$PHONE/journal" ]' "--init-journal over an armed RECOVERY (rc $RC)"
T=state-fail; setup state-fail; touch "$PHONE/state_fail"; go
check '[ $RC = 1 ] && has "no complete answer from rt-op.sh" && [ "$(ev dd-flash-start)" = 0 ]' "no answer from the validator (rc $RC)"

# ---- the flash ---------------------------------------------------------------------------------
# signals in the middle of the flash write: the write finishes (journal), then the restore
T=hup-mid-flash; setup hup-mid-flash; echo 3 > "$PHONE/dd_slow"
go_sig HUP "$PHONE/dd_flash_started"
check '[ $RC = 129 ] && has "interrupted (HUP) during flash: finishing it first"' "HUP mid-flash (rc $RC)"
check 'before dd-flash-end dd-restore-start && jbefore " done flash " " start restore " && [ "$(rec)" = $RESTORE ] && [ "$(grep -c "^rebooted" "$PHONE/events")" = 0 ]' "restore over a live flash, or rebooted: $(tr "\n" " " < "$PHONE/events")"
T=term-mid-flash; setup term-mid-flash; echo 3 > "$PHONE/dd_slow"
go_sig TERM "$PHONE/dd_flash_started"
check '[ $RC = 143 ] && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "TERM mid-flash (rc $RC)"
T=int-mid-flash; setup int-mid-flash; echo 3 > "$PHONE/dd_slow"
set -m; go_sig INT "$PHONE/dd_flash_started"; set +m
check '[ $RC = 130 ] && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "INT mid-flash (rc $RC)"
# S78: a TERM during the final restore is consumed after it (not dropped)
T=s78-term-restore; setup s78-term-restore; echo 3 > "$PHONE/dd_slow"
go_sig TERM "$PHONE/dd_restore_started"
check '[ $RC = 143 ] && has "interrupted (TERM) during restore: finishing it first" && [ "$(rec)" = $RESTORE ] && jr " done restore "' "S78: a TERM during the restore ended with rc $RC"
# the adb client fails while the phone-side write goes on and finishes later
T=client-rc1; setup client-rc1; echo 1 > "$PHONE/dispatch_rc"; echo 2 > "$PHONE/dd_slow"; go
check '[ $RC = 0 ] && jbefore " done flash " " requested reboot-recovery " && [ "$(rec)" = $RESTORE ] && before dd-flash-end rebooted' "client rc 1, write finished later (rc $RC)"
# a write that never ends within the bound: uncertain, nothing written over it
T=flash-uncertain; setup flash-uncertain; touch "$PHONE/dd_hang"; TOPW=3 go
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED" && [ "$(nrestore)" = 0 ] && prog flash-uncertain' "uncertain flash (rc $RC)"
# a flash launch that arrives late: the exit restore cancels it, the late launch refuses
T=flash-late-launch; setup flash-late-launch; echo 20 > "$PHONE/launch_delay_flash"; TOPW=8 go
jwait " rejected flash [0-9]* \(not-dispatched\|busy\)" 45
check '[ $RC = 1 ] && has "has not started within 8s" && jr " cancelled flash .*r1_" && ! jr " start flash " && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "a late flash launch (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# the dispatch cannot be journaled (a failing sync): nothing is launched, RECOVERY not armed
T=journal-nosync; setup journal-nosync; touch "$PHONE/journal_nosync"; go
check '[ $RC = 3 ] && has "could not be journaled" && ! grep -q "^dispatch flash" "$PHONE/events" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "a dispatch whose sync fails (rc $RC)"
# S75: the worker's done is not enough: this side's own read-back must match
T=s75-own-readback; setup s75-own-readback; touch "$PHONE/corrupt_after_readback"; go
check '[ $RC = 1 ] && has "journaled done ($IMG) but not verified: RECOVERY reads back .baad" && [ "$(grep -c "^rebooted" "$PHONE/events")" = 0 ] && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && [ "$(rec)" = $RESTORE ]' "S75: rebooted with a RECOVERY that does not read back as the image, or not restored (rc $RC)"
# S79: the image written is the copy the worker verified (a replaced staged file is not written)
T=s79-swap; setup s79-swap; touch "$PHONE/swap_after_hash"; go
check '[ $RC = 0 ] && ! grep -q "^dd-flash-wrote 2222" "$PHONE/events" && grep -q "^dd-flash-wrote $IMG" "$PHONE/events"' "S79: an image replaced after the worker's hash was written (rc $RC): $(grep wrote "$PHONE/events" | tr "\n" " ")"
T=s79-staged-differs; setup s79-staged-differs; touch "$PHONE/push_swap"; GO4=$IMG go
check '[ $RC = 1 ] && has "staged hash mismatch" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "a staged copy that is not the verified image (rc $RC)"

# ---- the reboot (the phone's own op) -------------------------------------------------------------
# accepted late: no restore under the requested reboot; later restore-after-hang restores
T=reboot-late; setup reboot-late; echo 8 > "$PHONE/late_delay"; echo 2 > "$PHONE/return_delay"; go
NR=$(grep " requested reboot-recovery " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the reboot request may have been accepted" && [ "$(nrestore)" = 0 ] && has "restore-after-hang.sh --reboot-first $NR"' "late reboot: restored or wrong rc ($RC)"
waitfor "$PHONE/rebooted_flag" 150; waitfor "$PHONE/online" 100; sleep 1
check 'grep -q "^rebooted recovery=$IMG" "$PHONE/events" && [ "$(rec)" = $IMG ]' "RECOVERY changed before the late reboot"
rah
check '[ $RC = 0 ] && has "journal: reboot-happened" && jr "^$NR confirmed reboot-recovery " && [ "$(rec)" = $RESTORE ]' "after the late reboot restore-after-hang restores (rc $RC)"
# a reboot that does not happen, transient offline/unauthorized/none: indeterminate
T=transient; setup transient; echo noop > "$PHONE/reboot_mode"; printf 'offline\noffline\noffline\nunauthorized\n' > "$PHONE/tseq"; TGRACE=10 go
check '[ $RC = 3 ] && has "is still there after" && [ "$(nrestore)" = 0 ] && [ "$(rec)" = $IMG ]' "transient offline/unauthorized taken as gone (rc $RC)"
T=transient-none; setup transient-none; echo noop > "$PHONE/reboot_mode"; printf 'none\ndevice\nnone\n' > "$PHONE/tseq"; go
check '[ $RC = 3 ] && has "is still there after" && [ "$(nrestore)" = 0 ]' "a transient none taken as gone (rc $RC)"
# the reboot command fails on the phone: definite, restore now, rc 4 (the capture stopped)
# (R17b e) a reboot command that fails after "requested" may still have queued the reboot: the
# request stays open (only a new boot ends it): INDETERMINATE, nothing written under it
T=reboot-cmdfail; setup reboot-cmdfail; echo cmdfail > "$PHONE/reboot_mode"; echo 120 > "$PHONE/cap_secs"; go
NR=$(grep " requested reboot-recovery " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE" && has "restore-after-hang.sh --reboot-first $NR" && [ "$(nrestore)" = 0 ] && jr "^$NR rejected reboot-recovery [0-9]* reboot-cmd$" && ! jr "^$NR failed" && capdead' "a failed reboot command closed the request (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
rah --reboot-first $NR
check '[ $RC = 0 ] && jr "^$NR confirmed reboot-recovery " && [ "$(rec)" = $RESTORE ]' "after a failed reboot command, --reboot-first did not restore (rc $RC)"
killcap
# the reboot op never starts within the wait: the restore cancels it, its late launch refuses
T=reboot-late-launch; setup reboot-late-launch; echo 25 > "$PHONE/launch_delay_reboot-recovery"; TOPW=8 go
jwait " rejected reboot-recovery [0-9]* " 45; sleep 1
check '[ $RC = 4 ] && jr " cancelled reboot-recovery " && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && [ "$(rec)" = $RESTORE ]' "a late reboot launch (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# S73: a reboot op of an earlier boot arriving on a later boot is refused (stale boot), also in
# the middle of a restore
T=s73-late-reboot; setup s73-late-reboot; echo $IMG > "$PHONE/RECOVERY"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s\nx1 requested reboot-recovery %s\nx2 dispatched reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
"$W/launch" 9 reboot-recovery x2 $BOOT0
echo 6 > "$PHONE/dd_slow"; RWAIT=60 rah --reboot-first x1; R1=$RC; sleep 6
check '[ $R1 = 0 ] && [ "$(grep -c "^reboot-cmd recovery" "$PHONE/events")" = 0 ] && ! grep -q "^rebooted recovery" "$PHONE/events" && [ "$(rec)" = $RESTORE ]' "S73: a reboot of an earlier boot fired later (rc $R1): $(tr "\n" " " < "$PHONE/events")"
check 'jr "^x2 rejected reboot-recovery [0-9]* \(busy\|not-dispatched\)\|^x2 failed reboot-recovery \(stale-boot\|reboot-pending\)" && ! jr "^x2 start"' "S73: the late reboot op was not refused: $(tr "\n" "|" < "$PHONE/journal")"
# no return, empty or unchanged boot id after it
T=no-return; setup no-return; echo noreturn > "$PHONE/reboot_mode"; TRET=3 go
check '[ $RC = 2 ] && has "PHONE DID NOT RETURN (hang?)" && has "RECOVERY STILL ARMED"' "no return (rc $RC)"
T=empty-boot1; setup empty-boot1; echo emptyboot > "$PHONE/reboot_mode"; echo bytes0 > "$PHONE/cap_mode"; go
check '[ $RC = 6 ] && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && [ "$(nrestore)" = 0 ] && has "RECOVERY STILL ARMED"' "empty BOOT1 (rc $RC)"
T=same-boot1; setup same-boot1; echo sameboot > "$PHONE/reboot_mode"; echo 14 > "$PHONE/return_delay"; TGRACE=10 go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the 4.9 boot id did not change" && [ "$(nrestore)" = 0 ]' "same boot after the return (rc $RC)"
# a failing restore source, TERM during the capture and right after the request
T=restore-fails; setup restore-fails
( waitfor "$PHONE/rebooted_flag" 300; echo 0000 > "$PHONE/bright" ) & go; wait
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing or not the normal image" && [ "$(rec)" = $IMG ]' "restore refused on a bad source (rc $RC)"
# (R17b) a TERM during the capture after the reboot: the capture is stopped, the phone followed;
# one that does not return in time stays rc 2 (nothing restored)
T=term-capture; setup term-capture; echo 60 > "$PHONE/cap_secs"; echo 60 > "$PHONE/return_delay"; TRET=5
go_sig TERM "$PHONE/rebooted_flag"; TRET=
check '[ $RC = 2 ] && has "interrupted (TERM) .*following the phone through its reboot and return" && has "stopping the capture now" && has "PHONE DID NOT RETURN" && has "RECOVERY STILL ARMED" && capdead && [ "$(nrestore)" = 0 ]' "TERM during the capture, no return (rc $RC)"
# a late reboot (beyond the grace): INDETERMINATE, nothing restored under it, the run sheet step named
T=term-after-request; setup term-after-request; echo 30 > "$PHONE/late_delay"; echo 30 > "$PHONE/return_delay"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM ) & go; wait
NR=$(grep " requested reboot-recovery " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED" && [ "$(nrestore)" = 0 ] && jr " requested reboot-recovery " && has "RECOVERY MAY BE ARMED: .*Interrupted after the reboot request.*restore-after-hang.sh --reboot-first $NR"' "TERM after a late request (rc $RC)"
killcap
# (Sol R11 #2) a TERM right after the request: the phone is followed through the trial and its
# return, RECOVERY restored and verified, then the signal's status
T=r11-term-pending; setup r11-term-pending; echo 2 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM ) & go; wait
check '[ $RC = 143 ] && [ "$(rec)" = $RESTORE ] && jr " confirmed reboot-recovery " && jr " done restore $RESTORE" && grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "R11 #2: TERM during the pending reboot (rc $RC), RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
check 'has "interrupted (TERM) .*following the phone through its reboot and return" && has "stopping the capture now" && has "RECOVERY restored (verified $RESTORE)" && capdead && prog "capture-stop signal"' "R11 #2: the return path did not run as described"
killcap
# the same TERM sent to every process with run-trial.sh's command line (the capture supervisor too)
T=r11-term-all; setup r11-term-all; echo 2 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM all ) & go; wait
check '[ $RC = 143 ] && [ "$(rec)" = $RESTORE ] && jr " done restore $RESTORE" && ! has "capture timed out" && { has "stopping the capture now" || has "capture stopped by a termination request to its supervisor"; } && capdead' "R11 #2: TERM to every run-trial.sh process (rc $RC): $(grep -i capture "$PHONE/out" | tail -3 | tr "\n" " ")"
killcap
# a TERM while the reboot op is dispatched, before its request (CRIT reboot): the same
T=r11-term-reboot-op; setup r11-term-reboot-op; echo 2 > "$PHONE/launch_delay_reboot-recovery"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( for i in $(seq 1 600); do grep -q "^dispatch reboot-recovery" "$PHONE/events" && break; sleep 0.1; done; sleep 0.3; killrt TERM ) & go; wait
check '[ $RC = 143 ] && [ "$(rec)" = $RESTORE ] && jr " confirmed reboot-recovery " && jr " done restore $RESTORE" && has "interrupted (TERM) during reboot: finishing it first"' "R11 #2: TERM before the request was journaled (rc $RC), RECOVERY $(rec | cut -c1-8)"
killcap
# a second TERM after the request: stops at once; nothing written under the pending request;
# rc 3 and the run sheet step; the restorer restores once the phone is back
T=r11-term-twice; setup r11-term-twice; echo 40 > "$PHONE/late_delay"; echo 2 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM twice ) & TGRACE=30 go; wait
NR=$(grep " requested reboot-recovery " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "interrupted again (TERM) during the reboot step: stopping now" && has "RECOVERY MAY BE ARMED: .*Interrupted after the reboot request.*restore-after-hang.sh --reboot-first $NR" && [ "$(nrestore)" = 0 ] && capdead' "R11 #2: a second TERM (rc $RC)"
waitfor "$PHONE/rebooted_flag" 600; waitfor "$PHONE/online" 100; sleep 1
rah
check '[ $RC = 0 ] && jr "^$NR confirmed reboot-recovery " && [ "$(rec)" = $RESTORE ]' "R11 #2: after a second TERM the restorer did not restore (rc $RC)"
killcap

# ---- launch evidence ---------------------------------------------------------------------------
for m in bytes0 probefalse noline fail failafter nostart; do
	T=capture-$m; setup capture-$m; echo $m > "$PHONE/cap_mode"; go
	case $m in
	bytes0) why="the capture received 0 bytes" ;;
	probefalse) why="never sent PROBE/START" ;;
	noline) why="no 'done bytes=' line" ;;
	fail|failafter) why="capture script exited 1" ;;
	nostart) why="ROMRAM container outer_pid=... started' record" ;;
	esac
	check '[ $RC = 5 ] && has "TRIAL FAILED: .*$why" && [ "$(rec)" = $RESTORE ] && has "RECOVERY restored, but the trial itself FAILED (rc 5)"' "capture $m: rc $RC, or not '$why'"
done

# ---- the capture supervisor (capture-loss 16.2, Sol S76/S77) -----------------------------------
for m in hangwrite hangclose hangtree ignoreterm hangtreeign; do
	T=capture-$m; setup capture-$m; echo $m > "$PHONE/cap_mode"; go
	CPID=$(cat "$PHONE/capture.pid" 2>/dev/null)
	t1=$(tsec "$PHONE/out" "capture timed out after"); t2=$(tsec "$PHONE/out" "^\[.*\] capture \(exited after\|still running\)")
	check '[ $RC = 5 ] && has "capture timed out after 1[89]s (deadline: 3s + 15s)" && has "TRIAL FAILED: capture timed out after" && prog "capture-timeout" && prog "capture-stop"' "$m: timeout not recorded as a capture failure (rc $RC)"
	check 'grep -q "^timeout 1[89]$" "$TD/supervisor.log"' "$m: the supervisor did not stop it at its deadline: $(tr "\n" "|" < "$TD/supervisor.log")"
	check 'has "RECOVERY restored, but the trial itself FAILED (rc 5)" && jr " confirmed reboot-recovery " && [ "$(rec)" = $RESTORE ] && grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "$m: the RECOVERY steps did not run as usual"
	# S77: native taskkill gets the capture's Windows pid only (the fake Windows pids are 7<pid>)
	check '[ "$(grep -c "^taskkill /PID 7$CPID /T /F$" "$PHONE/calls.log")" = 1 ] && [ "$(grep -c "^taskkill" "$PHONE/calls.log")" = 1 ]' "$m: no single tree termination by the Windows pid: $(grep taskkill "$PHONE/calls.log" | tr "\n" " ")"
	case $m in
	ignoreterm|hangtreeign)
		check 'has "capture still running 5s after the termination request (Windows pid 7$CPID; survivors: " && [ -s "$TD/capture.at-stop.log" ] && has "not judged: the snapshot at the stop"' "$m: survivors not reported by Windows pid, or the output not isolated"
		[ $m = hangtreeign ] && check 'has "survivors: .* windows .*7$(cat "$PHONE/capchild.pid")" && ! has "survivors: $CPID "' "S77: the surviving child is not named by its Windows pid (only the root checked?)"
		killcap ;;
	*) check 'has "capture exited after the termination request" && ! kill -0 "$CPID" 2>/dev/null' "$m: the capture was not stopped" ;;
	esac
	[ -n "$t1" ] && [ -n "$t2" ] && check '[ $((t2 - t1)) -le 6 ]' "$m: the stop recorded later than the grace ($t1 -> $t2)"
	[ $m = hangtree ] && check '! kill -0 "$(cat "$PHONE/capchild.pid")" 2>/dev/null' "$m: the capture's child was left running"
	[ $m = hangclose ] && check 'grep -q "ROMRAM container outer_pid=142 started" "$TD/serial-ready.bin" && grep -q "done bytes=120" "$TD/capture.log"' "$m: the bytes so far were not kept"
done
# S77: no Windows pid for the capture: native taskkill is not called with a bash pid
T=capture-nowinpid; setup capture-nowinpid; echo hangwrite > "$PHONE/cap_mode"; touch "$PHONE/nowinpid"; go
check '[ $RC = 5 ] && ! grep -q "^taskkill" "$PHONE/calls.log" && grep -q "^launch [0-9]* -$" "$TD/supervisor.log" && has "capture exited after the termination request"' "S77: taskkill without a Windows pid (rc $RC): $(grep taskkill "$PHONE/calls.log" | tr "\n" " ")"
# S76: the deadline is enforced from the launch, not after the reboot step (a slow launch call)
T=s76-slow-reboot-step; setup s76-slow-reboot-step; echo hangwrite > "$PHONE/cap_mode"; echo 23 > "$PHONE/slow_launch"; GOSECS=1 go
check 'grep -q "^timeout 1[67]$" "$TD/supervisor.log" && has "capture timed out after 1[67]s"' "S76: the deadline (16 s) not enforced during the reboot step: $(tr "\n" "|" < "$TD/supervisor.log")"
killcap
T=s76-late-finish; setup s76-late-finish; echo 18 > "$PHONE/cap_secs"; echo 23 > "$PHONE/slow_launch"; GOSECS=1 go
check '[ $RC = 5 ] && has "capture timed out"' "S76: a capture still running at its deadline (it would end at 18 s) accepted (rc $RC)"
T=s76-octal; setup s76-octal; GOSECS=09 go
check '[ $RC = 0 ] && has "capture 9s + reboot recovery" && grep -q " seconds=9 " "$PHONE/calls.log"' "S76: capture-seconds 09 (rc $RC)"
T=secs-bad; setup secs-bad; GOSECS=abc go
check '[ $RC = 1 ] && has "refused: capture-seconds .abc. is not a number" && ! grep -q "\] push " "$PHONE/calls.log"' "a non-numeric capture-seconds (rc $RC)"
# a signal while a capture that ignores termination runs: bounded cleanup
T=capture-ignoreterm-sig; setup capture-ignoreterm-sig; echo ignoreterm > "$PHONE/cap_mode"; echo 3 > "$PHONE/return_delay"
go_sig TERM "$PHONE/rebooted_flag"
check '[ $RC = 143 ] && has "capture still running 5s after the termination request" && [ "$(rec)" = $RESTORE ] && [ $SIGDUR -lt 45 ]' "TERM with a capture that ignores termination (rc $RC, $SIGDUR s from the TERM)"
killcap

# ---- the expected digests (S34 follow-up, S79) ------------------------------------------------
Z=0000000000000000000000000000000000000000000000000000000000000000
nopush() { ! grep -q "\] push .*recovery.img" "$PHONE/calls.log" && [ "$(ev dd-flash-start)" = 0 ]; }
T=exp-env-ok; setup exp-env-ok; GOENV="EXPECT_IMG_SHA256=$IMG" go
check '[ $RC = 0 ] && has "recovery.img is the expected image ($IMG)"' "the expected image (env) refused (rc $RC)"
T=exp-arg-ok; setup exp-arg-ok; GO4=${IMG^^} go
check '[ $RC = 0 ] && has "recovery.img is the expected image ($IMG)"' "the expected image (4th argument, upper case) refused (rc $RC)"
T=exp-env-bad; setup exp-env-bad; GOENV="EXPECT_IMG_SHA256=$Z" go
check '[ $RC = 1 ] && has "refused: recovery.img has sha256 .$IMG., not the expected $Z" && nopush' "a different image (env) not refused before the push (rc $RC)"
T=exp-arg-bad; setup exp-arg-bad; GO4=$Z go
check '[ $RC = 1 ] && has "not the expected $Z" && nopush' "a different image (argument) not refused (rc $RC)"
T=exp-conflict; setup exp-conflict; GO4=$IMG GOENV="EXPECT_IMG_SHA256=$Z" go
check '[ $RC = 1 ] && has "differs between the 4th argument" && nopush' "disagreeing expectations (rc $RC)"
T=exp-invalid; setup exp-invalid; GO4=abc go
check '[ $RC = 1 ] && has "is not 64 hex digits" && nopush' "an invalid expected digest (rc $RC)"
CAPSHA=$(sha256sum < "$W/cap.ps1" | cut -c1-64)
T=exp-cap-ok; setup exp-cap-ok; GOENV="EXPECT_CAP_SHA256=$CAPSHA" go
check '[ $RC = 0 ] && has "capture script is the expected one" && grep -q "^capture sha=$CAPSHA" "$PHONE/calls.log"' "the expected capture script refused (rc $RC)"
T=exp-cap-bad; setup exp-cap-bad; GOENV="EXPECT_CAP_SHA256=$Z" go
check '[ $RC = 1 ] && has "refused: the capture script .* is not the expected one" && nopush' "a different capture script not refused (rc $RC)"
T=s79-capchange; setup s79-capchange; cp "$W/cap.ps1" "$PHONE/mycap.ps1"; touch "$PHONE/cap_mutate_dd"
GOCAP=$PHONE/mycap.ps1 GOENV="EXPECT_CAP_SHA256=$CAPSHA" go
check '[ $RC = 0 ] && grep -q "^capture sha=$CAPSHA" "$PHONE/calls.log" && grep -q "changed during the flash" "$PHONE/mycap.ps1"' "S79: the capture ran a script changed after its check (rc $RC)"
check '! ls -d "$W/tmp"/rt-cap.* 2>/dev/null | grep -q .' "the private capture copies were left behind"

# ---- rt-op.sh on the phone: admission, duplicates, the lock, journal failures --------------------
T=op-protocol; setup op-protocol; echo $IMG > "$PHONE/staged"
disp p1 flash; disp p2 restore; op flash p1 "$PHONE/staged" $IMG
check 'jr "^p1 failed flash superseded$" && ! jr "^p1 start" && [ "$(rec)" = $RESTORE ]' "a superseded flash ran: $(tr "\n" "|" < "$PHONE/journal")"
op restore p2 "$PHONE/bright" $RESTORE
check 'jr "^p2 done restore $RESTORE$"' "the newest restore did not run"
disp p3 flash; disp p4 restore; op restore p4 "$PHONE/bright" $RESTORE; op flash p3 "$PHONE/staged" $IMG
check 'jr "^p3 cancelled flash p4$" && jbefore "^p4 start restore" "^p3 cancelled flash p4" && jr "^p3 rejected flash [0-9]* not-dispatched$" && ! jr "^p3 start" && [ "$(rec)" = $RESTORE ]' "a restore did not cancel the earlier dispatch: $(tr "\n" "|" < "$PHONE/journal")"
disp p5 restore; disp p6 flash; op flash p6 "$PHONE/staged" $IMG
check 'jr "^p6 failed flash conflict$" && ! jr "^p6 start"' "a flash ran beside another open dispatch"
op flash p7 "$PHONE/staged" $IMG
check 'jr "^p7 rejected flash [0-9]* not-dispatched$" && ! jr "^p7 start"' "an undispatched op ran"
OPBOOT=$BOOTX op flash p5 "$PHONE/bright" $RESTORE
check 'jr "^p5 rejected flash [0-9]* not-dispatched$"' "an op with another authorized boot ran"
printf 'q1 dispatched restore %s\n' $BOOT0 >> "$PHONE/journal"
op restore p5 "$PHONE/bright" $RESTORE
check 'jr "^p5 failed restore superseded$"' "an older restore ran under a newer open dispatch"
op restore q1 "$PHONE/bright" $RESTORE; op restore q1 "$PHONE/bright" $RESTORE
check '[ "$(grep -c "^q1 start" "$PHONE/journal")" = 1 ] && jr "^q1 rejected restore [0-9]* not-dispatched$"' "a dispatch ran twice"
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ ! -L "$PHONE/rt-lk.$BOOT0" ] && [ "$(opstate | grep "^state ")" = "state clear" ]' "protocol: a flash was written, the lock was left, or the journal not clear: $(opstate | tr "\n" "|")"
# a dispatch whose boot is not the current one fails (stale boot) under the lock
T=op-stale-boot; setup op-stale-boot; disp s1 restore $BOOT0; echo 99999999-8888-7777-6666-555555555555 > "$PHONE/boot"
OPBOOT=$BOOT0 op restore s1 "$PHONE/bright" $RESTORE
check 'jr "^s1 failed restore stale-boot$" && [ "$(ev dd-restore-start)" = 0 ]' "an op of an earlier boot ran: $(tr "\n" "|" < "$PHONE/journal")"
# the device fences a started op that has no end (defence in depth: the PC closes or refuses it
# first): an unfinished write of an earlier boot, a dead writer of this boot not yet abandoned
T=op-open-fence; setup op-open-fence
printf 'i0 init %s\nu1 dispatched flash %s\nu1 start flash 9 %s\n' $BOOTX $BOOTX $BOOTX > "$PHONE/journal"
disp r1 restore; op restore r1 "$PHONE/bright" $RESTORE
check 'jr "^r1 failed restore open-op$" && [ "$(ev dd-restore-start)" = 0 ]' "a restore admitted beside an unfinished write of an earlier boot: $(tr "\n" "|" < "$PHONE/journal")"
T=op-open-fence2; setup op-open-fence2; echo $IMG > "$PHONE/staged"
printf 'u2 dispatched flash %s\nu2 start flash 999999 %s\n' $BOOT0 $BOOT0 >> "$PHONE/journal"
disp f2 flash; op flash f2 "$PHONE/staged" $IMG
check 'jr "^f2 failed flash open-op$" && [ "$(ev dd-flash-start)" = 0 ]' "a flash admitted beside a dead writer not yet closed: $(tr "\n" "|" < "$PHONE/journal")"
# the device refuses a source whose private copy does not have the expected hash (nothing written)
T=op-badsrc; setup op-badsrc; echo abcd > "$PHONE/staged"; disp c1 flash; op flash c1 "$PHONE/staged" $IMG
check 'jr "^c1 failed flash source-sha$" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ -z "$(ls -A "$PHONE/rt-priv" 2>/dev/null)" ]' "a source of the wrong hash written, or its private copy left: $(tr "\n" "|" < "$PHONE/journal")"
# the device refuses any op while a reboot requested on an earlier boot is not confirmed yet
T=op-unconfirmed; setup op-unconfirmed
printf 'i0 init %s\nr dispatched reboot-recovery %s\nr start reboot-recovery 9 %s\nr requested reboot-recovery %s\n' $BOOTX $BOOTX $BOOTX $BOOTX > "$PHONE/journal"
disp w1 restore; op restore w1 "$PHONE/bright" $RESTORE
check 'jr "^w1 failed restore unconfirmed-reboot$" && [ "$(ev dd-restore-start)" = 0 ]' "an op admitted before an earlier boot's reboot was confirmed: $(tr "\n" "|" < "$PHONE/journal")"
# S72: a duplicate launch of the same id never closes the live op; the restorer waits for it
T=s72-dup; setup s72-dup; echo $IMG > "$PHONE/staged"; echo 16 > "$PHONE/dd_slow"
disp f1 flash; "$W/launch" 0 flash f1 $BOOT0 "$PHONE/staged" $IMG; waitfor "$PHONE/dd_flash_started"
"$W/launch" 0 flash f1 $BOOT0 "$PHONE/staged" $IMG; jwait "^f1 rejected flash [0-9]* busy$" 25
rah; R1=$RC; sleep 1
check '[ $R1 = 0 ] && [ "$(rec)" = $RESTORE ] && jr "^f1 done flash $IMG" && jbefore "^f1 done flash" " start restore " && ! jr "^f1 failed"' "S72: the restorer (rc $R1) and the original dd: RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
# the lock: live, dead, garbage, group alive, another boot, a stale break lock
T=op-lock; setup op-lock
sleep 30 & lp=$!
ln -s "$lp:x" "$PHONE/rt-lk.$BOOT0"; disp k1 restore; op restore k1 "$PHONE/bright" $RESTORE
check 'jr "^k1 rejected restore [0-9]* busy$" && ! jr "^k1 start" && [ "$(lockpid)" = $lp ]' "a live lock was not respected"
kill $lp; wait $lp 2>/dev/null
op restore k1 "$PHONE/bright" $RESTORE
check 'jr "^k1 done restore" && [ ! -L "$PHONE/rt-lk.$BOOT0" ]' "a dead holder's lock was not broken: $(tr "\n" "|" < "$PHONE/journal")"
ln -s "garbage" "$PHONE/rt-lk.$BOOT0"; disp k2 restore; op restore k2 "$PHONE/bright" $RESTORE
check 'jr "^k2 rejected restore [0-9]* busy$"' "a lock without a holder pid was broken"
rm -f "$PHONE/rt-lk.$BOOT0"
bash -c 'set -m; bash -c "sleep 17 & echo \$\$ > \"$PHONE/grp\"; exit 0" & wait' > /dev/null 2>&1
ln -s "$(cat "$PHONE/grp"):x" "$PHONE/rt-lk.$BOOT0"; op restore k2 "$PHONE/bright" $RESTORE
check '[ "$(grep -c "^k2 rejected restore" "$PHONE/journal")" = 2 ] && ! kill -0 "$(cat "$PHONE/grp")" 2>/dev/null' "a lock whose holder's group still runs (its dd) was broken"
sleep 9; op restore k2 "$PHONE/bright" $RESTORE
check 'jr "^k2 done restore"' "the lock was not broken once the group had ended"
ln -s "1:x" "$PHONE/rt-lk.$BOOTX"; disp k3 restore; op restore k3 "$PHONE/bright" $RESTORE
check 'jr "^k3 done restore"' "another boot's lock blocked"
ln -s "999999:x" "$PHONE/rt-lk.$BOOT0"; ln -s "999998" "$PHONE/rt-lk.$BOOT0.brk"; disp k4 restore; op restore k4 "$PHONE/bright" $RESTORE
check 'jr "^k4 rejected restore [0-9]* busy$" && [ -L "$PHONE/rt-lk.$BOOT0.brk" ]' "a stale break lock was broken (it must fail closed)"
rm -f "$PHONE/rt-lk.$BOOT0" "$PHONE/rt-lk.$BOOT0.brk"
# racing restores: never two writers, the older never writes
for i in 1 2 3 4; do
	disp q${i}a restore; disp q${i}b restore
	"$W/launch" 0 restore q${i}a $BOOT0 "$PHONE/bright" $RESTORE; "$W/launch" 0 restore q${i}b $BOOT0 "$PHONE/bright" $RESTORE
	jwait "^q${i}a \(rejected\|failed\|cancelled\)" 20; jwait "^q${i}b \(rejected\|failed\|done\)" 20; sleep 0.5
	check '! jr "^q${i}a start" && [ "$(grep -c "^q${i}b start" "$PHONE/journal")" = 1 ] && jr "^q${i}b done restore"' "racing restores (A2: exactly the newer one starts): $(grep "^q$i" "$PHONE/journal" | tr "\n" "|")"
done
check '[ ! -L "$PHONE/rt-lk.$BOOT0" ]' "racing restores left the lock"
# (rehearsal A2) a newer op that meets a lock held briefly (an older op refusing itself) runs
T=a2-brief-lock; setup a2-brief-lock
sleep 2 & lp=$!
ln -s "$lp:x" "$PHONE/rt-lk.$BOOT0"; disp b1 restore; op restore b1 "$PHONE/bright" $RESTORE; wait $lp 2>/dev/null
check 'jr "^b1 done restore $RESTORE$" && ! jr "^b1 rejected" && [ ! -L "$PHONE/rt-lk.$BOOT0" ]' "A2: a newer op gave up on a briefly held lock: $(tr "\n" "|" < "$PHONE/journal")"
# (R17b) rt-op.sh verify: under the lock, refused while anything is dispatched or open, no journal line
T=op-verify; setup op-verify
o=$(opv $RESTORE); r=$?
check '[ $r = 0 ] && grep -qx "state clear" <<< "$o" && grep -qx "gen 1 i0 init $BOOT0" <<< "$o" && grep -qx "recovery $RESTORE" <<< "$o" && grep -qx ok <<< "$o" && [ "$(wc -l < "$PHONE/journal")" = 1 ] && [ ! -L "$PHONE/rt-lk.$BOOT0" ]' "verify on a clear journal (rc $r): $(tr "\n" "|" <<< "$o")"
o=$(opv $IMG); r=$?
check '! grep -q unlocked-recovery-read "$PHONE/events"' "R17b: verify read RECOVERY outside the lock"
check '[ $r = 3 ] && grep -qx mismatch <<< "$o" && grep -qx "recovery $RESTORE" <<< "$o"' "verify of another hash (rc $r): $(tr "\n" "|" <<< "$o")"
disp v1 flash; o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "^refused: the journal is dispatched" <<< "$o" && ! grep -q "^recovery " <<< "$o" && ! grep -qx ok <<< "$o"' "verify beside an open dispatch (rc $r): $(tr "\n" "|" <<< "$o")"
sleep 30 & lp=$!
printf 'v1 start flash %s %s\n' $lp $BOOT0 >> "$PHONE/journal"; o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "^refused: the journal is running" <<< "$o" && ! grep -q "^recovery " <<< "$o"' "verify beside a running write (rc $r): $(tr "\n" "|" <<< "$o")"
kill $lp; wait $lp 2>/dev/null
printf 'v1 done flash %s\n' $RESTORE >> "$PHONE/journal"; o=$(opv $RESTORE); r=$?
check '[ $r = 0 ] && grep -qx "gen 4 v1 done flash $RESTORE" <<< "$o"' "verify after the op ended (rc $r): $(tr "\n" "|" <<< "$o")"
sleep 30 & lp=$!
ln -s "$lp:x" "$PHONE/rt-lk.$BOOT0"; o=$(opv $RESTORE); r=$?
check '[ $r = 75 ] && grep -qx busy <<< "$o" && ! grep -q "^recovery " <<< "$o" && [ "$(readlink "$PHONE/rt-lk.$BOOT0")" = "$lp:x" ]' "verify without the lock (rc $r): $(tr "\n" "|" <<< "$o")"
kill $lp; wait $lp 2>/dev/null; rm -f "$PHONE/rt-lk.$BOOT0"
o=$(VB=$BOOTX opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "^refused: boot $BOOT0 is not $BOOTX" <<< "$o"' "verify for another boot (rc $r)"
printf 'v2 resolved flash\n' >> "$PHONE/journal"; o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -qx "state damaged" <<< "$o" && ! grep -q "^recovery " <<< "$o"' "verify on a damaged journal (rc $r): $(tr "\n" "|" <<< "$o")"
# (Sol R11 #1) a competing flash in flight at the restorer's own read: not "already normal"
T=r11-race-inflight; setup r11-race-inflight; echo $IMG > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"
rah; jwait "^cf \(done\|failed\)" 30; sleep 0.5
check '[ $RC = 0 ] && ! has "already the normal image" && jr "^cf done flash $IMG" && jbefore "^cf done flash" " start restore " && [ "$(rec)" = $RESTORE ]' "R11 #1: verified beside a flash in flight (rc $RC), RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
# ... only dispatched at the read (it starts later): the restore cancels it
T=r11-race-dispatched; setup r11-race-dispatched; echo $IMG > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 8 > "$PHONE/race_launch_delay"
rah; jwait "^cf \(rejected\|failed\|done\)" 30; sleep 0.5
check '[ $RC = 0 ] && ! has "already the normal image" && jr "^cf cancelled flash " && ! jr "^cf start" && [ "$(rec)" = $RESTORE ]' "R11 #1: verified beside a dispatched flash (rc $RC), RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
# ... at the trial's own read-back after its flash: never rebooted into another image
Z3=3333333333333333333333333333333333333333333333333333333333333333
T=r11-race-trial; setup r11-race-trial; echo $Z3 > "$PHONE/racesrc"; echo 2 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; go
check '[ $RC = 1 ] && has "flash failed on the phone: unverified" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && ! grep -q "^rebooted" "$PHONE/events" && jr "^cf done flash $Z3" && [ "$(rec)" = $RESTORE ]' "R11 #1: the trial went on after a competing flash (rc $RC): $(grep -E "reboot|wrote" "$PHONE/events" | tr "\n" " ")"
# ... at the trial's preflight read: refused, nothing flashed
T=r11-race-preflight; setup r11-race-preflight; echo $Z3 > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; go; jwait "^cf \(done\|failed\)" 30
check '[ $RC = 1 ] && has "refused: RECOVERY is not the normal image before the trial (not verified" && ! grep -q "^dispatch flash" "$PHONE/events" && ! grep -q "^dd-flash-wrote $IMG" "$PHONE/events"' "R11 #1: a trial armed beside a competing flash at its preflight (rc $RC): $(grep -E "^dispatch|wrote" "$PHONE/events" | tr "\n" " ")"
# ... with a device read that lies: this side's read between two checks of the same journal
T=r11-gen-liar; setup r11-gen-liar; echo $IMG > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; touch "$PHONE/opsha_lie"
rah --status; jwait "^cf \(done\|failed\)" 30
check '[ $RC = 3 ] && ! has "status: nothing open" && [ "$(rec)" = $IMG ]' "R17b: a status verified around a write (a lying device read, rc $RC)"
# mkdir/ln exclusivity of the mock (one of several racing creators wins), as toybox on the phone
for i in 1 2 3; do
	rm -f "$PHONE/lk"; for j in 1 2 3 4 5 6; do ( ln -s "$j:t" "$PHONE/lk" 2>/dev/null && echo won ) & done > "$PHONE/lk.out"; wait
	check '[ "$(grep -c won "$PHONE/lk.out")" = 1 ]' "ln -s is not exclusive in the mock"
done
rm -f "$PHONE/lk"
# journal failures in rt-op.sh: nothing is written when an append cannot be synced or read back;
# a done that cannot be journaled leaves the op open (dead), and the PC closes it after review
T=op-nosync; setup op-nosync; echo $IMG > "$PHONE/staged"; disp n1 flash; touch "$PHONE/journal_nosync"
"$W/launch" 0 flash n1 $BOOT0 "$PHONE/staged" $IMG; sleep 3
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ ! -L "$PHONE/rt-lk.$BOOT0" ]' "rt-op wrote although its journal sync failed: $(tr "\n" "|" < "$PHONE/journal")"
T=op-nogrep; setup op-nogrep; echo $IMG > "$PHONE/staged"; disp n2 flash; touch "$PHONE/op_nogrep"
"$W/launch" 0 flash n2 $BOOT0 "$PHONE/staged" $IMG; sleep 3
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "rt-op wrote although its journal read-back failed: $(tr "\n" "|" < "$PHONE/journal")"
# reboot admission: a write and reboot-recovery refused under a requested reboot; reboot-system admitted
T=op-reboot-admission; setup op-reboot-admission
printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 999999 %s\nr requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
disp w1 restore; op restore w1 "$PHONE/bright" $RESTORE
check 'jr "^w1 failed restore reboot-pending$" && [ "$(ev dd-restore-start)" = 0 ]' "a write admitted under a requested reboot"
disp w2 reboot-recovery; op reboot-recovery w2
check 'jr "^w2 failed reboot-recovery reboot-pending$"' "a second reboot-recovery admitted"
echo noop > "$PHONE/sys_reboot_mode"; disp w3 reboot-system; op reboot-system w3
check 'jr "^w3 requested reboot-system $BOOT0$" && grep -q "^reboot-cmd system" "$PHONE/events"' "reboot-system not admitted under a requested reboot: $(tr "\n" "|" < "$PHONE/journal")"
# a liveness answer that cannot be had is not "gone"; a dead writer is closed (abandoned)
T=dead-writer; setup dead-writer; printf 'y1 dispatched flash %s\ny1 start flash 999999 %s\n' $BOOT0 $BOOT0 >> "$PHONE/journal"; echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 0 ] && jr "^y1 abandoned flash $BOOT0$" && [ "$(rec)" = $RESTORE ]' "a dead writer not closed and restored (rc $RC)"

# ---- restore-after-hang.sh --------------------------------------------------------------------
# (rehearsal A2) phone/a2.sh as a mock case: 10 rounds of two restores, a then b, dispatched and
# launched at the same instant: exactly one start each round, b's; the journal clear after each
T=a2-phone-repro; setup a2-phone-repro; ok=0; bad=
for r in 1 2 3 4 5 6 7 8 9 10; do
	disp a$r restore; disp b$r restore
	"$W/launch" 0 restore a$r $BOOT0 "$PHONE/bright" $RESTORE; "$W/launch" 0 restore b$r $BOOT0 "$PHONE/bright" $RESTORE
	jwait "^b$r \(done\|rejected\|failed\)" 40; jwait "^a$r \(failed\|cancelled\|rejected\)" 40
	for i in $(seq 1 150); do [ -L "$PHONE/rt-lk.$BOOT0" ] || break; sleep 0.1; done
	if [ "$(grep -c "^[ab]$r start " "$PHONE/journal")" = 1 ] && jr "^b$r start restore" && jr "^b$r done restore $RESTORE" && [ "$(opstate | grep "^state ")" = "state clear" ]; then ok=$((ok + 1)); else bad="$bad $r"; fi
done
check '[ $ok = 10 ]' "A2 (phone/a2.sh): rounds without exactly the newer start:$bad: $(grep -E "^[ab]($(echo $bad | tr " " "|")) " "$PHONE/journal" | tr "\n" "|")"
# (R17b, A2) a worker refused while the lock stays held: the PC sees "rejected" at once (not after
# its op wait) and reacts: a restore is dispatched again, a flash fails clearly, a reboot is refused
T=a2-pc-restore; setup a2-pc-restore; echo abcd > "$PHONE/RECOVERY"; echo restore > "$PHONE/hold_lock"; echo 16 > "$PHONE/hold_secs"
t0=$SECONDS; TOPW=100 rah; D=$((SECONDS - t0))
check '[ $RC = 0 ] && jr "^rahr1_[^ ]* rejected restore [0-9]* busy$" && jr "^rahr2_[^ ]* done restore $RESTORE$" && [ "$(rec)" = $RESTORE ] && [ $D -lt 70 ]' "A2: the restorer did not react to a refused worker (rc $RC, $D s): $(tr "\n" "|" < "$PHONE/journal")"
T=a2-pc-flash; setup a2-pc-flash; echo flash > "$PHONE/hold_lock"; echo 16 > "$PHONE/hold_secs"; TOPW=100 go
check '[ $RC = 1 ] && has "flash failed on the phone: rejected-busy" && jr " rejected flash [0-9]* busy$" && jr " cancelled flash " && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ $DUR -lt 90 ]' "A2: a refused flash worker (rc $RC, $DUR s)"
T=a2-pc-reboot; setup a2-pc-reboot; echo reboot-recovery > "$PHONE/hold_lock"; echo 16 > "$PHONE/hold_secs"; TOPW=100 go
check '[ $RC = 4 ] && has "TRIAL FAILED: reboot request refused (rt-op.sh: rejected-busy)" && ! grep -q "^reboot-cmd" "$PHONE/events" && [ "$(rec)" = $RESTORE ] && [ $DUR -lt 90 ]' "A2: a refused reboot worker (rc $RC, $DUR s)"
# (R17b d) a power cut with /data fsync_mode=nobarrier: the journal of a trial (flash done, reboot
# requested) loses its tail at every line, is cut in the middle of every line, or has a line
# zeroed; the phone is on a new boot and RECOVERY still holds the trial image. Neither --status
# nor the restorer may report success unless RECOVERY reads normal
BN=99999999-8888-7777-6666-555555555555
pc_case() { # <name> : the journal is in $PHONE/journal already
	echo $BN > "$PHONE/boot"; echo $IMGP > "$PHONE/RECOVERY"
	cp "$PHONE/journal" "$PHONE/journal.cut"
	rah --status; S1=$RC; has "status: nothing open" && S1=bad
	cp "$PHONE/journal.cut" "$PHONE/journal"; rah; R1=$RC
	check '[ "$S1" = 3 ] && { [ $R1 = 3 ] || { [ $R1 = 0 ] && [ "$(rec)" = $RESTORE ]; }; } && ! { [ $R1 = 0 ] && [ "$(rec)" != $RESTORE ]; }' "power cut $1: --status rc $S1, restorer rc $R1 with RECOVERY $(rec | cut -c1-8)"
}
IMGP=5555555555555555555555555555555555555555555555555555555555555555
JL=("i0 init $BOOT0" "f1 dispatched flash $BOOT0" "f1 start flash 999999 $BOOT0" "f1 done flash $IMGP" "b1 dispatched reboot-recovery $BOOT0" "b1 start reboot-recovery 999999 $BOOT0" "b1 requested reboot-recovery $BOOT0")
for k in 1 2 3 4 5 6 7; do
	T=powercut-keep$k; setup powercut-keep$k; printf '%s\n' "${JL[@]:0:$k}" > "$PHONE/journal"; pc_case "keep $k lines"
	T=powercut-torn$k; setup powercut-torn$k; { [ $k -gt 1 ] && printf '%s\n' "${JL[@]:0:$((k - 1))}"; l=${JL[$((k - 1))]}; printf '%s' "${l:0:$(( ${#l} / 2 ))}"; } > "$PHONE/journal"; pc_case "line $k torn"
	T=powercut-hole$k; setup powercut-hole$k; { for i in 0 1 2 3 4 5 6; do if [ $i = $((k - 1)) ]; then head -c $(( ${#JL[$i]} + 1 )) /dev/zero; else printf '%s\n' "${JL[$i]}"; fi; done; } > "$PHONE/journal"; pc_case "line $k zeroed"
done
# (Sol R11c e) the reboot command queued the reboot and was then killed (or failed): the request
# stays open, nothing is written on that boot; the reboot then happens; the restorer restores
for m in queuekill queuefail; do
	T=e-$m; setup e-$m; echo $m > "$PHONE/reboot_mode"; echo 8 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; TGRACE=4 go
	check '[ $RC = 3 ] && has "TRIAL INDETERMINATE" && ! jr "start restore [0-9]* $BOOT0" && ! jr " failed reboot-recovery " && jr " rejected reboot-recovery [0-9]* reboot-cmd$"' "R11c e ($m): a write admitted, or the request closed, after the reboot command (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
	waitfor "$PHONE/rebooted_flag" 300; waitfor "$PHONE/online" 100; sleep 1
	rah
	check '[ $RC = 0 ] && jr " confirmed reboot-recovery " && [ "$(rec)" = $RESTORE ] && grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "R11c e ($m): after the queued reboot the restorer did not restore (rc $RC)"
	killcap
done
# ... on the phone itself: after a killed reboot command no write is admitted on that boot
T=e-op; setup e-op; echo queuekill > "$PHONE/reboot_mode"; echo 30 > "$PHONE/late_delay"
disp r1 reboot-recovery; op reboot-recovery r1; disp w1 restore; op restore w1 "$PHONE/bright" $RESTORE
check 'jr "^r1 requested reboot-recovery $BOOT0$" && jr "^r1 rejected reboot-recovery [0-9]* reboot-cmd$" && ! jr "^r1 failed" && jr "^w1 failed restore reboot-pending$" && [ "$(ev dd-restore-start)" = 0 ] && [ "$(opstate | grep "^state ")" = "state reboot-pending" ]' "R11c e: a write admitted after a killed reboot command: $(tr "\n" "|" < "$PHONE/journal")"
# (Sol R11c f) a native Windows child of the capture still running when the capture exits: not a
# success; it is terminated by its Windows pid, survivors reported; rc 5, RECOVERY steps as usual
T=f-nativechild; setup f-nativechild; echo nativechild > "$PHONE/cap_mode"; go; NCH=$(cat "$PHONE/nativechild.pid")
check '[ $RC = 5 ] && has "TRIAL FAILED: .*native.*7$NCH" && grep -q "^taskkill /PID 7$NCH /T /F$" "$PHONE/calls.log" && [ "$(rec)" = $RESTORE ] && jr " done restore $RESTORE"' "R11c f: success with a native child still running (rc $RC): $(grep -i "capture\|FAILED" "$PHONE/out" | tr "\n" " ")"
check 'grep -q "^tree .*7$NCH" "$TD/supervisor.log" && grep -q "^survivor .*7$NCH" "$TD/supervisor.log" && [ -s "$TD/capture.at-stop.log" ]' "R11c f: the supervisor record does not name the native child: $(tr "\n" "|" < "$TD/supervisor.log")"
kill -KILL "$NCH" 2>/dev/null
T=f-nativeends; setup f-nativeends; echo nativeends > "$PHONE/cap_mode"; go
check '[ $RC = 0 ] && ! grep -q "^taskkill" "$PHONE/calls.log"' "R11c f: a native child that ended before the capture failed the trial (rc $RC)"
T=f-hangnative; setup f-hangnative; echo hangnative > "$PHONE/cap_mode"; go; NCH=$(cat "$PHONE/nativechild.pid")
check '[ $RC = 5 ] && has "survivors: .*7$NCH" && ! has "capture exited after the termination request"' "R11c f: a native child surviving the deadline stop not reported (rc $RC): $(grep -i "capture" "$PHONE/out" | tr "\n" " ")"
kill -KILL "$NCH" 2>/dev/null; killcap
T=f-winps-fails; setup f-winps-fails; touch "$PHONE/winps_fail"; go
check '[ $RC = 5 ] && has "TRIAL FAILED: .*Windows process tree.*could not be checked"' "R11c f: an unchecked Windows process tree taken as success (rc $RC)"
T=f-nowinpid-exit; setup f-nowinpid-exit; touch "$PHONE/nowinpid"; go
check '[ $RC = 5 ] && has "TRIAL FAILED: .*Windows process tree.*could not be checked"' "R11c f: no Windows pid for the capture, taken as success (rc $RC)"
T=rah-already; setup rah-already; rah
check '[ $RC = 0 ] && has "RECOVERY already the normal image ($RESTORE)" && [ "$(ev dd-restore-start)" = 0 ] && pinned && pinned_s' "already normal (rc $RC)"
check '! grep -q "^\[..:..:..\] BOOT " "$PHONE/out"' "S75: an extra unchecked hash after the verified result"
T=rah-restore; setup rah-restore; echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 0 ] && has "RECOVERY restored ($RESTORE)" && [ "$(rec)" = $RESTORE ] && jr " done restore $RESTORE" && pinned_s' "restore (rc $RC)"
T=rah-rc124; setup rah-rc124; echo abcd > "$PHONE/RECOVERY"; touch "$PHONE/sha_lie"; rah
check '[ $RC = 3 ] && ! has "RECOVERY already the normal image"' "S75: a hash from an adb call that returned 124 accepted (rc $RC)"
T=rah-bright-wrong; setup rah-bright-wrong; echo abcd > "$PHONE/RECOVERY"; echo 0000 > "$PHONE/bright"; rah
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing" && [ "$(ev dd-restore-start)" = 0 ]' "bad source (rc $RC)"
T=rah-no-adb; setup rah-no-adb; rm -f "$PHONE/online"; RWAIT=3 rah
check '[ $RC = 3 ] && has "did not come back on adb within 15 min; use the Odin fallback"' "no adb (rc $RC)"
T=rah-not-49; setup rah-not-49; echo 6.12.93-crownlte > "$PHONE/kernel"; rah
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: not the normal 4.9 system"' "not 4.9 (rc $RC)"
T=rah-dispatch; setup rah-dispatch; echo $IMG > "$PHONE/staged"; disp f9 flash; "$W/launch" 60 flash f9 $BOOT0 "$PHONE/staged" $IMG
rah; R1=$RC; jwait "^f9 \(rejected\|failed\)" 90
check '[ $R1 = 0 ] && { jr "^f9 cancelled flash " || jr "^f9 failed flash superseded$"; } && ! jr "^f9 start" && [ "$(rec)" = $RESTORE ] && [ "$(ev dd-flash-start)" = 0 ]' "B1: a late flash after the restorer (rc $R1): $(tr "\n" "|" < "$PHONE/journal")"
T=rah-pending; setup rah-pending; echo $IMG > "$PHONE/RECOVERY"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s\nx1 requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "reboot x1 requested on this boot" && [ "$(ev dd-restore-start)" = 0 ]' "a reboot requested on this boot (rc $RC)"
rah --accept-unfinished x1
check '[ $RC = 3 ] && has "it cannot be accepted, only a new boot ends it: restore-after-hang.sh --reboot-first x1" && [ "$(ev dd-restore-start)" = 0 ]' "B2: --accept-unfinished overrides a requested reboot (rc $RC)"
rah --reboot-first wrong
check '[ $RC = 3 ] && has "does not name a reboot requested on this boot" && ! grep -q "^reboot-cmd" "$PHONE/events"' "--reboot-first with a wrong id (rc $RC)"
rah --reboot-first x1
check '[ $RC = 0 ] && has "new boot .* (was $BOOT0)" && before "rebooted system" dd-restore-start && [ "$(rec)" = $RESTORE ] && jr "^x1 confirmed reboot-recovery " && jr " requested reboot-system $BOOT0" && jr " confirmed reboot-system "' "--reboot-first (rc $RC): $(tr "\n" " " < "$PHONE/events")"
T=rah-reboot-ignored; setup rah-reboot-ignored; echo $IMG > "$PHONE/RECOVERY"; echo noop > "$PHONE/sys_reboot_mode"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s\nx1 requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
RWAIT=4 rah --reboot-first x1
check '[ $RC = 3 ] && has "no new boot within 15 min after the normal reboot" && [ "$(ev dd-restore-start)" = 0 ] && [ "$(rec)" = $IMG ]' "a normal reboot that did not happen (rc $RC)"
T=rah-unfinished; setup rah-unfinished; echo abcd > "$PHONE/RECOVERY"; printf 'i0 init %s\nx2 dispatched flash %s\nx2 start flash 999999 %s\n' $BOOTX $BOOTX $BOOTX > "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "x2 flash started on an earlier boot" && [ "$(ev dd-restore-start)" = 0 ]' "an unfinished write from another boot (rc $RC)"
rah --accept-unfinished wrong-id
check '[ $RC = 3 ] && has "does not name an unfinished write"' "a wrong id accepted (rc $RC)"
rah --accept-unfinished x2
check '[ $RC = 0 ] && jr "^x2 abandoned flash $BOOT0" && [ "$(rec)" = $RESTORE ]' "--accept-unfinished for a write (rc $RC)"
T=rah-status; setup rah-status; rah --status
check '[ $RC = 0 ] && has "status: nothing open, RECOVERY the normal image" && [ "$(wc -l < "$PHONE/journal")" = 1 ]' "--status on a clear journal (rc $RC)"
disp s1 flash; rah --status
check '[ $RC = 3 ] && has "status: NOT clear (journal dispatched" && [ "$(wc -l < "$PHONE/journal")" = 2 ]' "--status with an open dispatch (rc $RC)"
rah --status extra
check '[ $RC = 3 ] && has "usage: restore-after-hang.sh"' "--status with an argument (rc $RC)"
T=rah-trial-running; setup rah-trial-running; mkdir -p "$PHONE/x"; printf 'sleep 20\n' > "$PHONE/x/run-trial.sh"
bash "$PHONE/x/run-trial.sh" & p=$!; sleep 0.5; rah; kill $p 2>/dev/null; wait $p 2>/dev/null
check '[ $RC = 3 ] && has "a run-trial.sh / modem-m1-run.sh is still running"' "restorer while a trial runs (rc $RC)"

if [ "$fails" = 0 ]; then echo "run-trial-test: PASS $checks checks"; else echo "run-trial-test: FAIL $fails of $checks"; exit 1; fi

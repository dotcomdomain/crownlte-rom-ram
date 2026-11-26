#!/bin/bash
# Host test of run-trial.sh, restore-after-hang.sh, rt-journal.sh and rt-op.sh (round 17, 17b, 18) against a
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
# loses or damages journal lines: never a false "nothing open, RECOVERY normal". (R18, Sol R12d)
# The phone's lock is a kernel lock (flock on fd 9; Git Bash has no flock: a perl stand-in that
# calls the same flock(2)); refused workers go to the phone's diagnostics log; S81-S91. (Sol R11c) A
# reboot command that queued the reboot and then failed or was killed (e); a capture whose native
# Windows child outlives it (f). (R18, Sol R12-P) The capture runs under the job launcher (a fake
# powershell models capture-launcher.ps1: its self-reported Windows pid, its stop file, its job that
# kills every child once the launcher is gone, and its failure modes); the PC-side owner lock;
# the final verdict as the last line; S101-S109. (R18b, Sol R13-D/R13-P) D1-D8 and P1-P10: durable
# appends (fsync per file), an exact append check, the read-back past the page cache, an old-boot
# write dispatch after a newer boot, false reboot success, a replaced lock file, lost launches,
# shell options, the owner handover race, the recovery-update preflight, a failing verify status,
# signals during a slow transport query and through the wrapper, a call past the deadline, a late
# launcher pid, one verdict per invocation, the exit status from the final verdict.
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

# identity cygpath (the fakes turn \ into /)
printf '#!/bin/bash\n[ "$1" = -w ] || [ "$1" = -u ] && shift\necho "$1"\n' > "$W/cygpath"
# (R18) the fake powershell: the capture LAUNCHER (capture-launcher.ps1: -File <launcher> -Script
# <capture> -Seconds <n> -Out <file> -PidFile <file> -StopFile <file>) and the capture it runs in
# its own process. Its job object is modelled: every process the capture starts is recorded in the
# job file, and a reaper kills them all once the launcher has ended, however it ended. The fake
# Windows pid of the launcher is 7<pid> (R18b: or its real one on Cygwin/MSYS, in capture.winpid;
# $WINPROC/<it> maps it back for the fake taskkill).
# Launcher modes ($PHONE/launch_mode): ok | nojob (exit 97, nothing started) | jobfail (it reports
# "<pid> -": no job) | nopid (no pid file, no job) | ignorestop (its stop file is ignored).
# (R18c PS3) stall (stalled before its first report: no report, no job, its stop file ignored) |
# wrongpid (it reports another Windows pid than its own) | winpidvanish (its Windows pid becomes
# unreadable after its report); the last two ignore the stop file too.
# Capture modes ($PHONE/cap_mode), as before.
cat > "$W/ps" <<'EOF'
#!/bin/bash
P=$PHONE
# (panic r8) panic-ledger.ps1's contract: reserve = CreateNew (noclobber), append = an existing file
case "$*" in *panic-ledger.ps1*)
	a=; d=; n=; l=
	while [ $# -gt 0 ]; do case "$1" in -Action) a=$2; shift ;; -Dir) d=$2; shift ;; -Nonce) n=$2; shift ;; -Line) l=$2; shift ;; esac; shift; done
	echo "ledger $a $n" >> "$P/events"
	[ -e "$P/ledger_fail" ] && { echo "refused: forced"; exit 3; }
	[ -d "$d" ] || { echo "refused: no dir"; exit 3; }
	if [ "$a" = reserve ]; then ( set -C; printf '%s\n' "$l" > "$d/$n" ) 2>/dev/null || { echo "refused: reserved"; exit 3; }
	elif [ "$a" = verdict ]; then [ -f "$d/$n" ] || { echo "refused: no reservation"; exit 3; }	# (fix1) CreateNew beside it
		( set -C; printf '%s\n' "$l" > "$d/$n.verdict" ) 2>/dev/null || { echo "refused: recorded"; exit 3; }
	else [ -f "$d/$n" ] || { echo "refused: none"; exit 3; }; printf '%s\n' "$l" >> "$d/$n"; fi
	echo ok; exit 0 ;;
esac
f=; scr=; secs=; out=; pidf=; stopf=
while [ $# -gt 0 ]; do case "$1" in -File) f=$2; shift ;; -Script) scr=$2; shift ;; -Seconds) secs=$2; shift ;; -Out) out=${2//\\//}; shift ;; -PidFile) pidf=$2; shift ;; -StopFile) stopf=$2; shift ;; esac; shift; done
echo "launcher file=$f sha=$(sha256sum < "$f" | cut -c1-64)" >> "$P/calls.log"
echo $$ > "$P/capture.pid"
{ : >&7; } 2>/dev/null && echo "launcher-holds-fd7" >> "$P/events"	# (R18c PS2) not an owner of the phone
WP=7$$; [ -r "/proc/$$/winpid" ] && WP=$(cat "/proc/$$/winpid")	# (R18b P7) the real one where Cygwin shows it
# (R18c PS3) without Cygwin's /proc, the supervisor reads RUN_TRIAL_PROCROOT/<pid>/winpid
[ -n "${RUN_TRIAL_PROCROOT:-}" ] && { WP=7$$; mkdir -p "$RUN_TRIAL_PROCROOT/$$"; echo "$WP" > "$RUN_TRIAL_PROCROOT/$$/winpid"; }
echo "$WP" > "$P/capture.winpid"
lmode=ok; [ -e "$P/launch_mode" ] && read -r lmode < "$P/launch_mode"
[ "$lmode" = nojob ] && { echo "capture-launcher: job object setup failed (mock): nothing started"; exit 97; }
echo "capture file=$scr seconds=$secs out=$out" >> "$P/calls.log"
echo "capture sha=$(sha256sum < "$scr" | cut -c1-64)" >> "$P/calls.log"
J=$P/job.$$; : > "$J"
echo "$$" > "$WINPROC/$WP"
if [ "$lmode" != jobfail ] && [ "$lmode" != nopid ] && [ "$lmode" != stall ]; then
	( trap '' TERM HUP INT; while kill -0 $$ 2>/dev/null; do sleep 0.2; done
	  while read -r c; do kill -KILL "$c" 2>/dev/null; done < "$J"; echo "job-closed $$" >> "$P/events" ) > /dev/null 2>&1 < /dev/null &
fi
case $lmode in nopid|stall) ;; jobfail) echo "$WP -" > "$pidf" ;; latepid)
	( while kill -0 $$ 2>/dev/null; do
	    if [ -e "$stopf" ]; then echo "$WP job" > "$pidf"; exit 0; fi
	    sleep 0.1
	  done ) > /dev/null 2>&1 < /dev/null & ;;
wrongpid) echo "9$$ job" > "$pidf" ;; winpidvanish) echo "$WP job" > "$pidf"; rm -f "$RUN_TRIAL_PROCROOT/$$/winpid" ;; *) echo "$WP job" > "$pidf" ;; esac
case $lmode in ignorestop|latepid|stall|wrongpid|winpidvanish) false ;; esac && ( while kill -0 $$ 2>/dev/null; do [ -e "$stopf" ] && { echo "stopfile $$" >> "$P/events"; kill -KILL $$; exit 0; }; sleep 0.2; done ) > /dev/null 2>&1 < /dev/null &
echo "capture-launcher: pid $WP in a kill-on-close job; running $scr"
# ---- the capture script, in the launcher's process: its children are in the job ----
injob() { echo "$1" >> "$J"; }
zz() { sleep "$1" & injob $!; wait $!; }
native() { local c; c=$(bash -c 'sleep "$0" > /dev/null 2>&1 < /dev/null & echo $!' "$1"); echo "$c" > "$P/nativechild.pid"; injob "$c"; }
mode=ok; [ -e "$P/cap_mode" ] && read -r mode < "$P/cap_mode"
cs=3; [ -e "$P/cap_secs" ] && read -r cs < "$P/cap_secs"
[ "$mode" = fail ] && { echo "port: failed"; exit 1; }
echo "READY sent at 0.5s"
case $mode in	# captures that never end on their own
hangwrite) zz 600; exit 0 ;;
hangtree) sleep 600 & echo $! > "$P/capchild.pid"; injob $!; wait; exit 0 ;;
hangtreeign) bash -c "trap '' TERM; while :; do sleep 1; done" & echo $! > "$P/capchild.pid"; injob $!; wait; exit 0 ;;
hangclose)
	echo "PROBE + ROMRAM-START sent at 1.0s"
	printf '%s\n' '14,2025,36023837,-;crownlte-diag: ROMRAM container outer_pid=142 started at 33834 ms' >> "$out"
	echo "done bytes=120 probeSent=True"; zz 600; exit 0 ;;
hangnative) native 600; zz 600; exit 0 ;;
esac
case $mode in nativechild) native 40; mode=ok ;; nativeends) native 1; mode=ok ;; esac
[ "$mode" != probefalse ] && echo "PROBE + ROMRAM-START sent at 1.0s"
zz "$cs"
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
# the phone's tools for the mapped rt-op.sh (fbin) and a toolbin with only what it needs (no reboot)
mkdir -p "$W/fbin/nosync" "$W/fbin/nogrep" "$W/fbin/notail" "$W/toolbin"
for t in cat tail grep ln readlink rm mkdir chmod cp cut sleep mv head tr od cmp wc stat; do ln -s "$(command -v $t)" "$W/toolbin/$t"; done
# (R18) flock: the host's (util-linux) or, on Git Bash, a stand-in calling flock(2) on the fd
if command -v flock > /dev/null; then ln -s "$(command -v flock)" "$W/toolbin/flock"
else cat > "$W/fbin/flock" <<'EOF'
#!/usr/bin/perl
# test stand-in for toybox "flock [-sxun] fd": flock(2) on the inherited fd
use strict; use Fcntl qw(:flock);
my ($mode, $nb) = (LOCK_EX, 0); my $fd;
for (@ARGV) { if (/^-([sxun]+)$/) { for my $c (split //, $1) { $mode = LOCK_SH if $c eq 's'; $mode = LOCK_EX if $c eq 'x'; $mode = LOCK_UN if $c eq 'u'; $nb = 1 if $c eq 'n'; } } elsif (/^\d+$/) { $fd = $_; } else { exit 2; } }
defined $fd or exit 2;
my $fh;
open($fh, ">>&=", $fd) or do { print STDERR "flock: bad fd\n"; exit 1; };
flock($fh, $mode | ($nb ? LOCK_NB : 0)) or exit 1;
exit 0;
EOF
fi
FLOCK=$(command -v flock || echo "$W/fbin/flock")
# (R18c B1) stat: the real one; with init_pause (holding N, default 2), the N-th read of fd 9's
# identity waits for init_resume
printf '#!/bin/bash
if [ -e "$PHONE/init_pause" ] && [ "$*" = "-L -c %%d:%%i /proc/self/fd/9" ]; then
	n=0; [ -e "$PHONE/init_stats" ] && read -r n < "$PHONE/init_stats"; n=$((n + 1)); echo $n > "$PHONE/init_stats"
	at=2; [ -s "$PHONE/init_pause" ] && read -r at < "$PHONE/init_pause"
	if [ $n = "$at" ]; then : > "$PHONE/init_paused"; for ((i = 0; i < 300; i++)); do [ -e "$PHONE/init_resume" ] && break; sleep 0.1; done; fi
fi
exec %s "$@"
' "$(command -v stat)" > "$W/fbin/stat"
cat > "$W/fbin/sha256sum" <<'EOF'
#!/bin/bash
if [ $# = 0 ]; then	# (R18c S1) stdin; empty input has the empty hash, as the real one
	read -r h || h=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
	echo "$h  -"; exit 0
fi
for f; do [ -f "$f" ] || { echo "sha256sum: $f: No such file" >&2; exit 1; }; read -r h < "$f"
	# R17b: the device-side read of RECOVERY lies (always the normal image)
	[ -e "$PHONE/opsha_lie" ] && [[ $f == */RECOVERY ]] && h=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
	# R18: ... only once a flash is journaled done (its own read-back was honest)
	[ -e "$PHONE/opsha_lie_after_done" ] && [[ $f == */RECOVERY ]] && grep -q " done flash " "$PHONE/journal" && h=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
	# R17b, R18: every device-side read of RECOVERY happens under the lock: a lock taken on a new
	# open of the lock file must fail (another description holds it)
	if [[ $f == */RECOVERY ]]; then
		if ( flock -x -n 8 ) 8>>"$PHONE/rt-lock" 2>/dev/null; then echo "unlocked-recovery-read" >> "$PHONE/events"; fi
		# R18 S88: a read-back of RECOVERY that fails
		[ -e "$PHONE/opsha_fail" ] && [ -e "$PHONE/dd_flash_started" ] && { rm -f "$PHONE/opsha_fail"; exit 1; }
	fi
	echo "$h  $f"
	# S79: the staged image replaced right after the worker hashed an image
	[ -e "$PHONE/swap_after_hash" ] && [[ $f != */RECOVERY ]] && { echo 2222222222222222222222222222222222222222222222222222222222222222 > "$PHONE/staged"; rm -f "$PHONE/swap_after_hash"; }
	# S75: RECOVERY corrupted right after the worker read it back
	[ -e "$PHONE/corrupt_after_readback" ] && [[ $f == */RECOVERY ]] && [ "$h" != 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e ] && { echo baadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaad > "$f"; rm -f "$PHONE/corrupt_after_readback"; }
done
exit 0	# (R18 S88) its status is checked now: a hash that was printed is a success
EOF
cat > "$W/fbin/dd" <<'EOF'
#!/bin/bash
export PATH=/usr/bin:/bin:$PATH	# the mock's own machinery (rt-op.sh runs with a restricted PATH)
o=; dir=; for a; do case "$a" in if=*) i=${a#if=} ;; of=*) o=${a#of=} ;; iflag=direct) dir=1 ;; esac; done
if [ -z "$o" ]; then	# (R18c S1) a read of the slot to stdout (the read-back), the RECOVERY hooks here
	echo "dd-read${dir:+-direct} $i" >> "$PHONE/events"
	# (panic fix2) a BOOT read by a process holding fd 9 (rt-op.sh's lock) is recorded; boot_hang_exec
	# <secs>: the next BOOT read after a reboot-recovery dispatch (exec's slot check) hangs, once
	if [[ $i == */BOOT ]]; then
		{ : >&9; } 2>/dev/null && echo "boot-read-holds-fd9" >> "$PHONE/events"
		if [ -e "$PHONE/boot_hang_exec" ] && grep -q " dispatched reboot-recovery " "$PHONE/journal" 2>/dev/null; then
			hs=$(cat "$PHONE/boot_hang_exec"); rm -f "$PHONE/boot_hang_exec"; echo "boot-read-hang" >> "$PHONE/events"
			# while it hangs: the lock is sampled 5 times (0.5 s apart); held every time = read under the lock
			lk=0; for k in 1 2 3 4 5; do sleep 0.5; ( flock -x -n 8 ) 8>>"$PHONE/rt-lock" 2>/dev/null || lk=$((lk + 1)); done
			[ "$lk" = 5 ] && echo "boot-read-under-lock" >> "$PHONE/events"
			sleep "$hs"
		fi
	fi
	# (panic fix1) BOOT reads after a completed flash: slow (boot_read_slow: seconds) or failing
	if [[ $i == */BOOT ]] && grep -q " done flash " "$PHONE/journal" 2>/dev/null; then
		[ -e "$PHONE/boot_read_slow" ] && sleep "$(cat "$PHONE/boot_read_slow")"
		[ -e "$PHONE/boot_read_fail" ] && exit 1
	fi
	[ -f "$i" ] || exit 1
	read -r h < "$i"
	if [[ $i == */RECOVERY ]]; then
		[ -e "$PHONE/opsha_lie" ] && h=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
		[ -e "$PHONE/opsha_lie_after_done" ] && grep -q " done flash " "$PHONE/journal" && h=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
		if ( flock -x -n 8 ) 8>>"$PHONE/rt-lock" 2>/dev/null; then echo "unlocked-recovery-read" >> "$PHONE/events"; fi
		[ -e "$PHONE/opsha_fail" ] && [ -e "$PHONE/dd_flash_started" ] && { rm -f "$PHONE/opsha_fail"; exit 1; }
	fi
	echo "$h"
	[ -e "$PHONE/corrupt_after_readback" ] && [[ $i == */RECOVERY ]] && [ "$h" != 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e ] && { echo baadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaadbaad > "$i"; rm -f "$PHONE/corrupt_after_readback"; }
	exit 0
fi
read -r h < "$i"; k=flash; [ "$h" = 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e ] && k=restore
echo "dd-$k-start" >> "$PHONE/events"; touch "$PHONE/dd_${k}_started"
[ -e "$PHONE/cap_mutate_dd" ] && [ $k = flash ] && echo "# changed during the flash" >> "$PHONE/mycap.ps1"
s=0; [ -e "$PHONE/dd_slow" ] && read -r s < "$PHONE/dd_slow"
[ -e "$PHONE/dd_hang" ] && s=30
sleep "$s"
# R18 S82: part of the image written, then an error
[ -e "$PHONE/dd_partial" ] && { echo 9999999999999999999999999999999999999999999999999999999999999999 > "$o"; echo "dd-$k-partial" >> "$PHONE/events"; exit 1; }
[ -e "$PHONE/dd_partial_once" ] && { rm -f "$PHONE/dd_partial_once"; echo 9999999999999999999999999999999999999999999999999999999999999999 > "$o"; echo "dd-$k-partial" >> "$PHONE/events"; exit 1; }
cp "$i" "$o" || exit 1
[ -e "$PHONE/boot_change_on_flash" ] && [ $k = flash ] && echo dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd > "$PHONE/BOOT"
echo "dd-$k-wrote $(head -c 64 "$o")" >> "$PHONE/events"
echo "dd-$k-end" >> "$PHONE/events"
EOF
cat > "$W/fbin/sync" <<'EOF'
#!/bin/bash
# R18 S88: the sync after a write fails (once the flash dd has ended)
if [ -e "$PHONE/sync_fail_after_start" ] && grep -q "^dd-flash-end" "$PHONE/events" 2>/dev/null; then rm -f "$PHONE/sync_fail_after_start"; exit 1; fi
# R18b D2: the final byte (the newline) of a just-appended start record is lost
if [ -e "$PHONE/tear_start" ] && tail -n 1 "$PHONE/journal" | grep -q " start flash "; then rm -f "$PHONE/tear_start"; "$TRUNCATE_BIN" -s -1 "$PHONE/journal"; fi
# R18b D3: the sync after the request record fails (the restart command must not be issued)
if [ -e "$PHONE/sync_fail_after_requested" ] && tail -n 1 "$PHONE/journal" | grep -q " requested reboot-recovery "; then rm -f "$PHONE/sync_fail_after_requested"; exit 1; fi
# R18b D8: the sync after a "failed" record fails
if [ -e "$PHONE/sync_fail_on_failed" ] && tail -n 1 "$PHONE/journal" | grep -q " failed "; then rm -f "$PHONE/sync_fail_on_failed"; exit 1; fi
# R18 S83: a sync that outlives the call that started it (its caller is killed meanwhile)
if [ -e "$PHONE/sync_slow" ]; then rm -f "$PHONE/sync_slow"; echo "sync-slow-start" >> "$PHONE/events"; sleep 5; echo "sync-slow-end" >> "$PHONE/events"; fi
exit 0
EOF
printf '#!/bin/bash\nexit 1\n' > "$W/fbin/nosync/sync"
# (panic r8) the phone's dmesg for rt-op.sh's boundary read-back: the lines written to its /dev/kmsg
# (PHONE/kmsg) in 4.9's form; kmsg_drop: the write is dropped (rate limit); kmsg_dup: it shows twice;
# dmesg_fail: dmesg fails
cat > "$W/fbin/dmesg" <<'EOF'
#!/bin/bash
export PATH=/usr/bin:/bin:$PATH
[ -e "$PHONE/dmesg_fail" ] && exit 1
echo "[   10.000000] init: an unrelated line"
[ -f "$PHONE/kmsg" ] && [ ! -e "$PHONE/kmsg_drop" ] && while IFS= read -r l; do
	echo "[  100.000000] ${l#<[0-9]>}"; [ -e "$PHONE/kmsg_dup" ] && echo "[  100.000001] ${l#<[0-9]>}"
done < "$PHONE/kmsg"
exit 0
EOF
# R18b D1: toybox fsync <file> (per-file flush; fsync_fail: it fails) and blockdev --flushbufs <dev>
# (the slot's page cache dropped before its read-back; flushbufs_fail: it fails)
printf '#!/bin/bash\necho "fsync $*" >> "$PHONE/fsyncs"\n[ -e "$PHONE/fsync_fail" ] && exit 1\nexit 0\n' > "$W/fbin/fsync"
printf '#!/bin/bash\necho "flushbufs $2" >> "$PHONE/events"\n[ -e "$PHONE/flushbufs_fail" ] && exit 1\nexit 0\n' > "$W/fbin/blockdev"
printf '#!/bin/bash\nexit 2\n' > "$W/fbin/nogrep/grep"
printf '#!/bin/bash
[ "$1" = -c ] && [ "$2" != 1 ] && exit 2
exec %s "$@"
' "$(command -v tail)" > "$W/fbin/notail/tail"	# (R18, R18b D2) only the read-back of the record fails (tail -c <length>)
# the phone's reboot command (rt-op.sh's op): $1 recovery or nothing (the system)
cat > "$W/fbin/reboot" <<'EOF'
#!/bin/bash
export PATH=/usr/bin:/bin:$PATH	# the mock's own machinery (rt-op.sh runs with a restricted PATH)
P=$PHONE
rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
if [ "${1:-}" = recovery ]; then mode=$(rd reboot_mode ok); tgt=recovery; else mode=$(rd sys_reboot_mode ok); tgt=system; fi
echo "reboot-cmd $tgt" >> "$P/events"
case $mode in exit127) exit 127 ;; cmdfail) exit 1 ;; noop) exit 0 ;; slowcmd) sleep 6 ;; esac	# (queuefail, queuekill: below; (R18c) slowcmd: it runs 6 s first)
export mode tgt
bash -c 'set -m; (
	P=$PHONE
	rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
	sleep "$(rd late_delay 0)"
	if [ "$tgt" = recovery ]; then echo "rebooted recovery=$(rd RECOVERY)" >> "$P/events"; else echo "rebooted system" >> "$P/events"; fi
	touch "$P/rebooted_flag"
	# (panic fix1) fake_twrite: panic-trial.sh recorded a fire write (its T_write) as the trial came up
	[ -e "$P/fake_twrite" ] && [ "$tgt" = recovery ] && { mkdir -p "$P/trial/panic"; echo "t_write1=$(date -u +%s)" >> "$P/trial/panic/trial-facts.txt"; }
	[ -e "$P/boot_change_on_reboot" ] && echo dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd > "$P/BOOT"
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
	touch "$P/online" ) > /dev/null 2>&1 < /dev/null 9>&- &'	# the kernel's reboot: not a holder of rt-op.sh's lock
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
[ -e "$PHONE/op_notail" ] && path=$W_FBIN/notail:$path
[ -e "$PHONE/rb_missing" ] && path=${path//"$W_FBIN:"/"$W_FBIN/../fbin-norb:"}	# (R18c B2)
[ -e "$PHONE/rb_badexec" ] && path=${path//"$W_FBIN:"/"$W_FBIN/../fbin-badrb:"}
bash -c 'set -m; d=$0; p=$1; shift; ( sleep "$d"; echo $BASHPID >> "$PHONE/pgids"; echo "launch $1 $2" >> "$PHONE/events"; PATH=$p exec "$BASH_BIN" "$PHONE/rt-op.sh" exec "$@" ) > /dev/null 2>&1 < /dev/null &' "$d" "$path" "$@"
EOF
# fake adb. State files: online, tseq, kernel, RECOVERY, bright, staged, boot, journal,
# journal.init, reboot_mode, sys_reboot_mode, return_delay, late_delay, dispatch_rc, nolaunch,
# dup_launch, launch_delay_<op>, slow_launch, bootid_unreadable, journal_nosync, op_nogrep,
# sha_lie, state_fail, push_swap, race_read, race_launch_delay, racesrc, hold_lock, hold_secs;
# (R18) nolaunch_<op> (the launch is held back: held_launch), start_before_withdraw (a held launch
# runs and starts before the withdrawal), race_on_cleanup (a competing flash at the staged-image
# cleanup), slow_dispatch (2 s, marker "dispatching"), state_slow (every state call takes 20 s),
# abandon_noop (abandon answers ok and changes nothing).
cat > "$W/adb" <<'EOF'
#!/bin/bash
P=$PHONE
echo "[${ANDROID_SERIAL-unset}] $*" >> "$P/calls.log"
{ : >&7; } 2>/dev/null && echo "adb-holds-fd7 $*" >> "$P/events"	# (R18c PS2) the transport is not an owner
[ "$1" = -s ] && shift 2
rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
state() {
	if [ -s "$P/tseq" ]; then local s; s=$(head -1 "$P/tseq"); sed -i 1d "$P/tseq"; echo "$s"; return; fi
	[ -e "$P/online" ] && echo device || echo none
}
case "$1" in
get-state)
	# (panic fix6) the time of the latest get-state (rr_loss); drop_until <n>: after the first drop, every
	# get-state finds no device until T_disp + n; rr_loss: the get-state after the arming read finds none
	date -u +%s > "$P/gs_time"
	# (panic fix8) dl_straddle "<t3> <t6>": the first get-state at or after T_write + t3 - 1 (armed a second
	# early) answers only after T_write + t3 (the fire deadline passes during that poll); the get-state
	# after it is marked (.b, its time), and the boot id read after that one fails, only after T_disp + t6
	if [ -e "$P/dl_straddle" ] && [ ! -e "$P/dl_straddle.b" ]; then
		read -r s3 s6 < "$P/dl_straddle"; tw=$(sed -n 's/^t_write1=//p' "$P/trial/panic/trial-facts.txt" 2>/dev/null | tail -1)
		td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1); now=$(date -u +%s)
		if [ -e "$P/dl_straddle.a" ]; then echo $((now - td)) > "$P/dl_straddle.b"
		elif [ -n "$tw" ] && [ -n "$td" ] && [ "$now" -ge $((tw + s3 - 1)) ]; then
			touch "$P/dl_straddle.a"; while [ "$(date -u +%s)" -le $((tw + s3)) ]; do sleep 0.2; done
			echo "dl-straddle-a gs=$((now - td)) reply=$(( $(date -u +%s) - td )) fire_dl=$((tw + s3 - td))" >> "$P/events"
		fi
	fi
	if [ -e "$P/rr_loss.gs" ]; then rm -f "$P/rr_loss.gs"; echo getstate-lost >> "$P/events"; echo "error: no devices/emulators found" >&2; exit 1; fi
	# (panic fix7) gs_none_msg: after the reboot, every get-state finds no device until the run has printed
	# the text in PHONE/gs_none_msg. rr_drop <n>: from the reset_reason read after the reboot on (once), the
	# transport is lost (shell calls fail too) for n get-states, or, with rr_drop_msg, until the run has
	# printed the text in PHONE/rr_drop_msg; the get-state after that finds the phone again
	if [ -e "$P/gs_none_msg" ] && [ -e "$P/rebooted_flag" ] && ! grep -qF -- "$(cat "$P/gs_none_msg")" "$P/out" 2>/dev/null; then echo getstate-none-msg >> "$P/events"; echo "error: no devices/emulators found" >&2; exit 1; fi
	if [ -e "$P/rr_drop.on" ]; then
		n=$(( $(rd rr_drop.n 0) + 1 )); echo $n > "$P/rr_drop.n"
		if { [ -e "$P/rr_drop_msg" ] && ! grep -qF -- "$(cat "$P/rr_drop_msg")" "$P/out" 2>/dev/null; } || { [ ! -e "$P/rr_drop_msg" ] && [ "$n" -le "$(rd rr_drop 0)" ]; }; then
			echo getstate-rrdrop >> "$P/events"; echo "error: no devices/emulators found" >&2; exit 1
		fi
		rm -f "$P/rr_drop.on"; touch "$P/online"; echo rr-drop-end >> "$P/events"
	fi
	if [ -e "$P/drop_until" ] && [ -e "$P/drop_done" ] && [ "$(date -u +%s)" -le $(( $(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1) + $(rd drop_until 0) )) ]; then
		echo getstate-dropped >> "$P/events"; echo "error: no devices/emulators found" >&2; exit 1
	fi
	# (panic fix5, item 2) drop_after_b0: the first get-state after a boot id read past T_disp + n finds no
	# device, once (drop_forever: every one after it); see the boot id read
	if [ -e "$P/drop_pending" ] || { [ -e "$P/drop_forever" ] && [ -e "$P/drop_done" ]; }; then
		rm -f "$P/drop_pending"; touch "$P/drop_done"; echo getstate-dropped >> "$P/events"; echo "error: no devices/emulators found" >&2; exit 1
	fi
	[ -e "$P/getstate_slow" ] && { sleep 20; echo late-client >> "$P/events"; }	# (R18 S104) a hanging transport query (R18b P5: it writes after its wait)
	if [ -e "$P/getstate_slow6" ] || [ "${HOLD_RETURN_POLL:-0}" = 1 ]; then touch "$P/getstate_inflight"; sleep 6; echo late-client >> "$P/events"; fi	# (R18b P5) slow, but within its 10 s cap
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
	# (panic fix7) k1_once <fail|kernel>: the first uname -r after the return record (t_back_seen) fails or
	# answers that kernel, once
	"uname -r") if [ -e "$P/k1_once" ] && [ ! -e "$P/k1_once.done" ] && grep -q '^t_back_seen=' "$P/trial/panic/facts.txt" 2>/dev/null; then
			touch "$P/k1_once.done"; echo "k1-once $(cat "$P/k1_once")" >> "$P/events"; [ "$(cat "$P/k1_once")" = fail ] && exit 1; cat "$P/k1_once"; exit 0
		fi
		rd kernel 4.9.337-lineage ;;
	# (panic fix2) bc_after <n>: sys.boot_completed is 1 only after the run's T_disp + n (panic/facts.txt)
	"getprop sys.boot_completed") if [ -e "$P/bc_after" ]; then td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1)
			if [ -n "$td" ] && [ "$(date -u +%s)" -gt $((td + $(rd bc_after 0))) ]; then echo 1; else echo 0; fi; else echo 1; fi ;;
	"getprop persist.vendor.recovery_update") [ -e "$P/getprop_slow" ] && { touch "$P/getprop_inflight"; sleep 6; }	# (R18c PB2)
		rd recovery_update "" ;;	# (R18b P2) Lineage's recovery updater
	"sleep5") sleep 5; echo done ;;	# (R18b P5) a call that outlives its deadline
	"cat /proc/sys/kernel/random/boot_id") [ -e "$P/bootid_unreadable" ] && exit 1
		# (panic fix6) rr_loss <n>: the first boot id read after a get-state at or past T_disp + n answers,
		# then the next get-state and the next boot id read fail (once each): a reread loss right after the
		# deadline poll. bootid_fail_after_pmsg <n>: from the first pmsg read on, boot id reads fail until
		# T_disp + n (the transport still answers)
		if [ -e "$P/rr_loss.bi" ]; then rm -f "$P/rr_loss.bi"; echo bootid-lost >> "$P/events"; exit 1; fi
		if [ -e "$P/rr_loss" ] || [ -e "$P/bootid_fail_on" ]; then
			td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1)
			if [ -n "$td" ] && [ -e "$P/rr_loss" ] && [ ! -e "$P/rr_loss.armed" ] && [ "$(rd gs_time 0)" -ge $((td + $(rd rr_loss 0))) ]; then
				touch "$P/rr_loss.armed" "$P/rr_loss.gs" "$P/rr_loss.bi"; echo rr-loss-armed >> "$P/events"
			fi
			if [ -n "$td" ] && [ -e "$P/bootid_fail_on" ] && [ "$(date -u +%s)" -lt $((td + $(rd bootid_fail_after_pmsg 0))) ]; then echo bootid-fail >> "$P/events"; exit 1; fi
		fi
		# (panic fix5) past T_disp + n: drop_after_b0 <n> (item 2: the next get-state finds no device,
		# once); newboot_after <n> (item 3: a late reboot's return, a new boot id, once)
		if [ -e "$P/drop_after_b0" ] || [ -e "$P/newboot_after" ]; then
			td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1); now=$(date -u +%s)
			[ -n "$td" ] && [ -e "$P/drop_after_b0" ] && [ ! -e "$P/drop_done" ] && [ "$now" -gt $((td + $(rd drop_after_b0 0))) ] && touch "$P/drop_pending"
			if [ -n "$td" ] && [ -e "$P/newboot_after" ] && [ ! -e "$P/newboot_done" ] && [ "$now" -gt $((td + $(rd newboot_after 0))) ]; then
				touch "$P/newboot_done"; echo 3333aaaa-2222-3333-4444-$(printf "%012d" $RANDOM) > "$P/boot"; echo late-newboot >> "$P/events"
			fi
		fi
		# (panic fix7, item 3) bid_straddle "<a> <d>": the first boot id read after a get-state made in
		# [T_disp + a, T_disp + d) answers (with the boot id as it is) only after T_disp + d, and from then
		# on every get-state finds no device
		if [ -e "$P/bid_straddle" ] && [ ! -e "$P/bid_straddle.done" ]; then
			td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1); read -r sa sd < "$P/bid_straddle"; gt=$(rd gs_time 0)
			if [ -n "$td" ] && [ "$gt" -ge $((td + sa)) ] && [ "$gt" -lt $((td + sd)) ]; then
				touch "$P/bid_straddle.done"; while [ "$(date -u +%s)" -le $((td + sd)) ]; do sleep 0.2; done
				touch "$P/drop_forever" "$P/drop_done"; echo "bid-straddle gs=$((gt - td)) reply=$(( $(date -u +%s) - td ))" >> "$P/events"
			fi
		fi
		# (panic fix8) dl_straddle: the boot id read after the marked get-state fails, after T_disp + t6
		if [ -s "$P/dl_straddle.b" ] && [ ! -e "$P/dl_straddle.done" ]; then
			touch "$P/dl_straddle.done"; read -r s3 s6 < "$P/dl_straddle"; td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1)
			while [ "$(date -u +%s)" -le $((td + s6)) ]; do sleep 0.2; done
			echo "dl-straddle-b gs=$(cat "$P/dl_straddle.b") reply=$(( $(date -u +%s) - td ))" >> "$P/events"; exit 1
		fi
		rd boot "" ;;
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
			if [ -e "$P/hold_until_busy" ]; then	# (R18b) load-independent: held until <n> workers of <op> were refused busy
				PATH=$W_FBIN:$W_TOOLBIN:$PATH bash -c '{ flock -x 9 && for i in $(seq 1 3000); do [ "$(grep -c " rejected $2 [0-9]* busy$" "$3" 2>/dev/null)" -ge "$0" ] && break; sleep 0.1; done; } 9>>"$1" > /dev/null 2>&1 < /dev/null &' "$(rd hold_until_busy 3)" "$P/rt-lock" "$op" "$P/rt-diag.log"
			else
			PATH=$W_FBIN:$W_TOOLBIN:$PATH bash -c '{ flock -x 9 && exec sleep "$0"; } 9>>"$1" > /dev/null 2>&1 < /dev/null &' "$(rd hold_secs 16)" "$P/rt-lock"
			fi
		fi
		if [ -e "$P/nolaunch_$op" ]; then echo "$op $id $b $src $sha" > "$P/held_launch"
		elif [ ! -e "$P/nolaunch" ]; then
			"$W_FBIN/../launch" "$(rd launch_delay_$op 0)" $op $id $b $src $sha
			[ -e "$P/dup_launch" ] && "$W_FBIN/../launch" 1 $op $id $b $src $sha
		fi
		exit "$(rd dispatch_rc 0)" ;;
	*"sh /data/local/tmp/rt-op.sh "*)
		[ -e "$P/state_fail" ] && exit 1
		a=${inner#sh /data/local/tmp/rt-op.sh }
		case "$a" in
		"state "*) [ -e "$P/state_slow" ] && { sleep 20; echo late-client >> "$P/events"; } ;;	# (R18b P5) it writes after its wait
		"dispatch "*) [ -e "$P/slow_dispatch" ] && { rm -f "$P/slow_dispatch"; touch "$P/dispatching"; sleep 2; } ;;
		# (panic fix2) flip_bootsha: at the bootsha calls it lists (1, 2, ...) the phone has rebooted first
		"bootsha "*) n=$(( $(rd nbootsha 0) + 1 )); echo $n > "$P/nbootsha"
			[ -e "$P/flip_bootsha" ] && grep -qx "$n" "$P/flip_bootsha" && { echo "2222aaaa-2222-3333-4444-$(printf %012d $n)" > "$P/boot"; echo "boot-flip $n" >> "$P/events"; } ;;
		"abandon "*) [ -e "$P/abandon_noop" ] && { printf 'ok\n@rtj-end\n'; exit 0; } ;;
		"verify "*)
			if [ -e "$P/watch_final_verify" ] && grep -q "TRIAL INDETERMINATE:" "$P/out"; then
				echo fenced-after-reboot-wait >> "$P/events"
			fi
			if [ -e "$P/verify_rc42" ]; then PATH=$path "$BASH_BIN" "$P/rt-op.sh" $a; exit 42; fi ;;	# (R18b P3)
		"withdraw "*)	# (S102) the held launch runs first and starts before the withdrawal
			[ -e "$P/withdraw_fail_once" ] && { rm -f "$P/withdraw_fail_once"; exit 1; }	# (R18b D5) no answer once
			[ -e "$P/withdraw_fail" ] && exit 1	# (R18b D5) no answer at all
			if [ -e "$P/start_before_withdraw" ] && [ -s "$P/held_launch" ]; then
				read -r hop hid hb hsrc hsha < "$P/held_launch"; rm -f "$P/held_launch" "$P/start_before_withdraw"
				"$W_FBIN/../launch" 0 $hop $hid $hb $hsrc $hsha
				for i in $(seq 1 150); do grep -q "^$hid start " "$P/journal" && break; sleep 0.1; done
			fi ;;
		esac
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
	*"sha256sum /data/local/tmp/bright-recovery.img"*)
		if [ -e "$P/bright_bad_once" ] && grep -q " confirmed reboot-recovery " "$P/journal"; then rm -f "$P/bright_bad_once"; echo "0000000000000000000000000000000000000000000000000000000000000000  /data/local/tmp/bright-recovery.img"
		else echo "$(rd bright)  /data/local/tmp/bright-recovery.img"; fi ;;
	*"sha256sum /data/local/tmp/trial-recovery.img"*) echo "$(rd staged)  /data/local/tmp/trial-recovery.img" ;;
	*"sha256sum /data/local/tmp/rt-op.sh"*) [ -e "$P/opsha" ] && echo "$(rd opsha)  /data/local/tmp/rt-op.sh" ;;
	*"sha256sum /dev/block/by-name/BOOT"*) [ -e "$P/boot_sha_bad" ] && grep -q " done flash " "$P/journal" && { echo "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc  /dev/block/by-name/BOOT"; exit 0; }
		echo "$(rd BOOT "")  /dev/block/by-name/BOOT" ;;
	# (panic r8) the A9.3 reads on 4.9 and the E7 save
	"su -c 'cat /proc/partitions'") if [ -e "$P/partitions" ]; then cat "$P/partitions"; else printf 'major minor  #blocks  name\n\n   8        0  1 sda\n   8       11  1 sda11\n   8       16  1 sdb\n'; fi ;;
	# (panic fix1) panic-lib.sh pt_usb_sh: usb_fail: the usb-storage directory cannot be listed
	*"; b=/sys/bus; if bl="*)
		if [ -e "$P/usb_fail" ]; then echo "@usbfail usb-storage"; else echo "@usbdrv usb-storage"; [ -e "$P/usbls" ] && cat "$P/usbls"; fi
		echo "@usbabsent uas"; [ -e "$P/usb_fail" ] || echo "@usbok" ;;
	# (panic fix1) the phone's own sha256 of a saved file (pt_xcheck); lk_xfer_bad / pmsg_xfer_bad: another digest
	*"sha256sum /proc/last_kmsg"*) if [ -e "$P/lk_xfer_bad" ] && [ -e "$P/rebooted_flag" ]; then echo "$(printf '0%.0s' {1..64})  /proc/last_kmsg"; else echo "$("$W_FBIN/../lastkmsg" | sha256sum | cut -c1-64)  /proc/last_kmsg"; fi ;;
	*"sha256sum /sys/fs/pstore/pmsg-ramoops-0"*) if [ -e "$P/pmsg_xfer_bad" ]; then echo "$(printf '0%.0s' {1..64})  /sys/fs/pstore/pmsg-ramoops-0"; else echo "$(echo "[  602.284874] reboot: Restarting system" | sha256sum | cut -c1-64)  /sys/fs/pstore/pmsg-ramoops-0"; fi ;;
	*"grep -ci alarm; echo @end"*) printf '0\n@end\n' ;;
	# (fix3, item 1) panic-lib.sh PT_PARAM_CMD run for real on a sparse PARAM image whose raw env block
	# at 0x700000 holds the magic (param_magic / param_magic_after: another one), env[0] (param_e0 /
	# param_e0_after), env[2] 0x4f4c; the factory copy at the start holds REBOOT_MODE 4 (never read)
	*"dd if=/dev/block/by-name/PARAM "*) [ -e "$P/param_fail" ] && exit 1
		[ -e "$P/rec_change_at_param" ] && echo 5555555555555555555555555555555555555555555555555555555555555555 > "$P/RECOVERY"
		[ -e "$P/boot_change_at_param" ] && echo dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd > "$P/BOOT"
		[ -e "$P/boot_vanish_at_param" ] && rm -f "$P/BOOT"
		w0=0; [ -e "$P/param_e0" ] && read -r w0 < "$P/param_e0"; [ -e "$P/param_e0_after" ] && [ -e "$P/rebooted_flag" ] && read -r w0 < "$P/param_e0_after"
		mg=cafe0003; [ -e "$P/param_magic" ] && read -r mg < "$P/param_magic"; [ -e "$P/param_magic_after" ] && [ -e "$P/rebooted_flag" ] && read -r mg < "$P/param_magic_after"
		pb() { perl -e 'my $b = "\0" x 4096; substr($b, 0, 4) = pack("V", hex $ARGV[0]); substr($b, 0x200, 4) = pack("V", $ARGV[1]); substr($b, 0x208, 4) = pack("V", 0x4f4c); print $b' "$@"; }
		pb cafe0003 4 > "$P/param.img"; truncate -s $((0x700000)) "$P/param.img"; pb "$mg" $((w0)) >> "$P/param.img"
		[ -e "$P/param_short" ] && truncate -s $((0x700000 + 1024)) "$P/param.img"	# (panic fix5, item 6) only 1 KiB of the block
		ic=${c#su -c \'}; ic=${ic%\'}; sh -c "${ic//\/dev\/block\/by-name\/PARAM/$P/param.img}" ;;
	"su -c 'cat /proc/last_kmsg'") "$W_FBIN/../lastkmsg"
		# (panic fix5, item 4) flip_at_lk: after the return, the phone resets right after the E7 pull (once)
		if [ -e "$P/flip_at_lk" ] && [ -e "$P/rebooted_flag" ] && [ ! -e "$P/flip_at_lk.done" ]; then touch "$P/flip_at_lk.done"; echo 4444aaaa-2222-3333-4444-$(printf %012d $RANDOM) > "$P/boot"; echo boot-flip-lk >> "$P/events"; fi ;;
	"su -c 'cat /sys/class/power_supply/battery/status'") echo Charging ;;
	# (panic fix2) rtc_alarm_after: the alarm time after the reboot
	"su -c 'cat /proc/driver/rtc'") at=00:00:00; [ -e "$P/rtc_alarm_after" ] && [ -e "$P/rebooted_flag" ] && at=$(cat "$P/rtc_alarm_after")
		printf 'rtc_time\t: 10:00:00\nalrm_time\t: %s\nalrm_date\t: 1970-01-01\nalarm_IRQ\t: no\nalrm_pending\t: no\n' "$at" ;;
	*"grep -c -i alarm"*) echo 0 ;;
	*"cat /data/local/tmp/rt-journal2"*) cat "$P/journal" ;;
	*"grep ^boot="*) echo "boot=booted" ;;
	*"rm -f /data/local/tmp/trial-recovery.img"*) touch "$P/trial_removed"
		# (S101) a competing flash dispatched and run during the staged-image cleanup
		if [ -e "$P/race_on_cleanup" ]; then
			rm -f "$P/race_on_cleanup"; b=$(rd boot "")
			PATH=$path "$BASH_BIN" "$P/rt-op.sh" dispatch cf flash $b > "$P/race.out" 2>&1
			"$W_FBIN/../launch" 0 flash cf $b "$P/racesrc" "$(rd racesrc "")"
			for i in $(seq 1 150); do grep -q "^cf done " "$P/journal" && break; sleep 0.1; done
		fi ;;
	*pmsg-ramoops*) echo "[  602.284874] reboot: Restarting system"
		[ -e "$P/bootid_fail_after_pmsg" ] && touch "$P/bootid_fail_on"	# (panic fix6)
		# (panic fix5, item 4) flip_at_pmsg: after the return, the phone resets during the E2 pull (once)
		if [ -e "$P/flip_at_pmsg" ] && [ -e "$P/rebooted_flag" ] && [ ! -e "$P/flip_at_pmsg.done" ]; then touch "$P/flip_at_pmsg.done"; echo 6666aaaa-2222-3333-4444-$(printf %012d $RANDOM) > "$P/boot"; echo boot-flip-pmsg >> "$P/events"; fi
		[ ! -e "$P/pmsg_cat_fail" ] || exit 1 ;;	# (fix2) the content, then a failure
	*reset_reason*) echo "reason"
		# (panic fix7) rr_drop: the transport is lost right after this read (see get-state); boot_revert: the
		# boot id reads as the file's content (BOOT0) from here on (once)
		if [ -e "$P/rr_drop" ] && [ -e "$P/rebooted_flag" ] && [ ! -e "$P/rr_drop.done" ]; then touch "$P/rr_drop.done" "$P/rr_drop.on"; rm -f "$P/online"; echo rr-drop >> "$P/events"; fi
		if [ -e "$P/boot_revert" ] && [ -e "$P/rebooted_flag" ] && [ ! -e "$P/boot_revert.done" ]; then touch "$P/boot_revert.done"; cp "$P/boot_revert" "$P/boot"; echo boot-revert >> "$P/events"; fi
		# (panic fix8) rr_wait <n>: this read (after the reboot) answers only after T_disp + n (once)
		if [ -e "$P/rr_wait" ] && [ -e "$P/rebooted_flag" ] && [ ! -e "$P/rr_wait.done" ]; then touch "$P/rr_wait.done"; td=$(sed -n 's/^t_disp=//p' "$P/trial/panic/facts.txt" 2>/dev/null | tail -1)
			while [ "$(date -u +%s)" -le $((td + $(rd rr_wait 0))) ]; do sleep 0.2; done; echo "rr-wait $(( $(date -u +%s) - td ))" >> "$P/events"; fi
		# (panic fix5, item 4) flip_at_rr: the phone resets after both evidence pulls, before BOOT1 is read (once)
		if [ -e "$P/flip_at_rr" ] && [ ! -e "$P/flip_at_rr.done" ]; then touch "$P/flip_at_rr.done"; echo 5555aaaa-2222-3333-4444-$(printf %012d $RANDOM) > "$P/boot"; echo boot-flip-rr >> "$P/events"; fi ;;
	*) echo "UNEXPECTED shell $c" >> "$P/calls.log"; exit 1 ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
# fake taskkill /PID <windows pid> /F: kills the process the fake Windows pid maps to (taskkill_noop:
# it does nothing, as a TerminateProcess held up by pending serial I/O)
cat > "$W/taskkill" <<'EOF'
#!/bin/bash
echo "taskkill $*" >> "$PHONE/calls.log"
[ -e "$PHONE/taskkill_noop" ] && exit 0
[ $# = 3 ] && [ "$1" = /PID ] && [ "$3" = /F ] || exit 1
r=$(cat "$WINPROC/$2" 2>/dev/null) && kill -KILL "$r" 2>/dev/null
exit 0
EOF
chmod +x "$W/cygpath" "$W/ps" "$W/adb" "$W/launch" "$W/taskkill" "$W/fbin/"* "$W/fbin/"*/* 2>/dev/null
# (R18c B2) rt-op.sh's PATH without its restart command (fbin-norb), or with one that cannot be
# executed (fbin-badrb: a missing interpreter)
mkdir -p "$W/fbin-norb" "$W/fbin-badrb"
for f in "$W/fbin/"*; do case "${f##*/}" in reboot) ;; *) ln -s "$f" "$W/fbin-norb/"; ln -s "$f" "$W/fbin-badrb/" ;; esac; done
printf '#!/nonexistent/interpreter\necho never\n' > "$W/fbin-badrb/reboot"; chmod +x "$W/fbin-badrb/reboot"
printf 'capture script\n' > "$W/cap.ps1"
mkdir -p "$W/tmp" "$W/winproc"
export TRUNCATE_BIN=$(command -v truncate) W_FBIN=$W/fbin W_TOOLBIN=$W/toolbin BASH_BIN=$(command -v bash)

# (R18b D4) mkmarker: the lock file and the init marker that records its identity (device:inode)
mkmarker() { [ -f "$PHONE/rt-lock" ] || : > "$PHONE/rt-lock"; echo "lock $(stat -c %d:%i "$PHONE/rt-lock")" > "$PHONE/journal.init"; }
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
	printf 'i0 init %s\n' $BOOT0 > "$PHONE/journal"; mkmarker
	touch "$PHONE/online"
	echo 4.9.337-lineage > "$PHONE/kernel"
	echo $RESTORE > "$PHONE/RECOVERY"; echo $RESTORE > "$PHONE/bright"
	echo $BOOT0 > "$PHONE/boot"
	sed -e "s#^D=/data/local/tmp\$#D=$PHONE#" -e "s#^J=/data/local/tmp/rt-journal2\$#J=$PHONE/journal#" \
	    -e "s#^M=/data/local/tmp/rt-journal2.init\$#M=$PHONE/journal.init#" -e "s#^T=/dev/block/by-name/RECOVERY\$#T=$PHONE/RECOVERY#" \
	    -e "s#^BF=/proc/sys/kernel/random/boot_id\$#BF=$PHONE/boot#" -e "s#^PRIV=/data/local/tmp/rt-priv\$#PRIV=$PHONE/rt-priv#" \
	    -e "s#^LF=/data/local/tmp/rt-lock\$#LF=$PHONE/rt-lock#" -e "s#^DIAG=/data/local/tmp/rt-diag.log\$#DIAG=$PHONE/rt-diag.log#" \
	    -e "s#^TB=/dev/block/by-name/BOOT\$#TB=$PHONE/BOOT#" -e "s#^KMSG=/dev/kmsg\$#KMSG=$PHONE/kmsg#" \
	    -e "s#^HOLD=120\$#HOLD=${SETUP_HOLD:-4}#" -e "s#^BOOTWAIT=60#BOOTWAIT=${SETUP_BOOTWAIT:-3}#" -e "s#^TAKEWAIT=10\$#TAKEWAIT=${SETUP_TAKEWAIT:-10}#" "$SRC/rt-op.sh" > "$PHONE/rt-op.sh"
	echo $BOOTH > "$PHONE/BOOT"
	# never the host's own reboot (the build host runs this as root): rt-op.sh's RB is the bare
	# name, found only on its restricted PATH (fbin, toolbin)
	grep -qx 'RB=reboot' "$PHONE/rt-op.sh" && ! grep -v '^[[:space:]]*#' "$PHONE/rt-op.sh" | grep -q '/data/local/tmp\|/dev/block\|/proc/sys\|/dev/kmsg' ||
		{ echo "ABORT: the mapped rt-op.sh is not safe to run here"; exit 2; }
	[ ! -e "$W/toolbin/reboot" ] || { echo "ABORT: a reboot in toolbin"; exit 2; }
}
PROCROOT=; [ -r "/proc/$$/winpid" ] || PROCROOT=$W/proc	# (R18c PS3) gekko: the fake launcher's Windows pid lives here
renv() { echo ${PROCROOT:+RUN_TRIAL_PROCROOT=$PROCROOT} RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" WINPROC="$W/winproc" TMPDIR="$W/tmp" PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RUN_TRIAL_TASKKILL="$W/taskkill" RUN_TRIAL_ADB="$W/adb" RUN_TRIAL_PS="$W/ps" RUN_TRIAL_CYGPATH="$W/cygpath" RUN_TRIAL_TOOLS="$SRC" RUN_TRIAL_REBOOT_GRACE=${TGRACE:-4} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 RETURN_SECS=${TRET:-15}; }
go() { local t0=$SECONDS; env $(renv) ${GOENV:-} timeout 300 bash "$RT" "$TD" ${GOSECS:-3} "${GOCAP:-$W/cap.ps1}" ${GO4:-} > "$PHONE/out" 2>&1; RC=$?; DUR=$((SECONDS - t0)); }
go_sig() { # $1 signal, $2 file that marks the moment
	local p i
	env --default-signal=INT,TERM,HUP $(renv) ${GOENV:-} bash "$RT" "$TD" ${GOSECS:-3} "$W/cap.ps1" > "$PHONE/out" 2>&1 &
	p=$!
	for i in $(seq 1 3000); do [ -e "$2" ] && break; kill -0 "$p" 2>/dev/null || break; sleep 0.1; done	# (R18b) up to 300 s: a slow host must not signal early
	GOMARK=$2; check '[ -e "$GOMARK" ]' "the moment to signal ($GOMARK) never came"
	sleep 0.3
	SIGT0=$SECONDS; kill -"$1" "$p"
	wait "$p"; RC=$?; SIGDUR=$((SECONDS - SIGT0))
}
# the restorer's process guard looks only at this test's own processes
rah() { env PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RAH_POLL=1 RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=${RWAIT:-20} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RAH" "$@" > "$PHONE/out" 2>&1; RC=$?; }
has() { grep -q -- "$1" "$PHONE/out"; }
# (R18 C) the last line is the final verdict: lastv ok | armed
lastv() { case $1 in ok) tail -1 "$PHONE/out" | grep -q "RECOVERY restored (verified $RESTORE)" ;; *) tail -1 "$PHONE/out" | grep -q "RECOVERY MAY BE ARMED: " ;; esac; }
nverdicts() { grep -c "^\[[0-9:]*\] \(RECOVERY restored (verified\|RECOVERY MAY BE ARMED: \|check before handing back: \)" "$PHONE/out"; }
ev() { grep -c -- "^$1\$" "$PHONE/events"; }
rec() { cat "$PHONE/RECOVERY"; }
# jr/jwait: the journal or (R18) the phone's diagnostics log (refused workers, the reboot command)
jr() { cat "$PHONE/journal" "$PHONE/rt-diag.log" 2>/dev/null | grep -q -- "$1"; }
jonly() { grep -q -- "$1" "$PHONE/journal"; }
# (R18 S90) jcancelled <id>: a restore's start line cancels it; jcanc <op>: some dispatch of <op> is
jcancelled() { awk -v id="$1" '$2 == "start" && $3 == "restore" { n = split($7, a, ","); for (i = 1; i <= n; i++) if (a[i] == id) f = 1 } END { exit !f }' "$PHONE/journal"; }
jcanc() { local x; for x in $(grep " dispatched $1 " "$PHONE/journal" | cut -d' ' -f1); do jcancelled "$x" && return 0; done; return 1; }
jline() { grep -n -- "$1" "$PHONE/journal" | head -1 | cut -d: -f1; }
jbefore() { local a b; a=$(jline "$1"); b=$(jline "$2"); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
before() { local a b; a=$(grep -n -- "^$1" "$PHONE/events" | head -1 | cut -d: -f1); b=$(grep -n -- "^$2" "$PHONE/events" | head -1 | cut -d: -f1); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
pinned() { ! grep -v '^\[PHONE_SERIAL\] ' "$PHONE/calls.log" | grep -q '^\['; }
pinned_s() { ! grep '^\[' "$PHONE/calls.log" | grep -vq -- ' -s PHONE_SERIAL '; }
capdead() { local p; read -r p < "$PHONE/capture.pid" 2>/dev/null || return 0; ! kill -0 "$p" 2>/dev/null; }
prog() { grep -q -- "$1" "$TD/trial-progress.log"; }
# (R18 A) ownerfree: the PC-side owner lock is free (its keeper ends within 0.5 s of its owners);
# holdowner <secs>: another tool's keeper holds it (HOLDER); a perl process holding flock(2) itself,
# which also works where flock(2) is released with the process that took it (Git Bash)
ownerfree() { local i; for i in $(seq 1 30); do perl -MFcntl=:flock -e 'open(my $f, ">>", $ARGV[0]) or exit 2; flock($f, LOCK_EX | LOCK_NB) or exit 1; exit 0' "$PHONE/pc-owner.lock" && return 0; sleep 0.1; done; return 1; }
holdowner() { rm -f "$PHONE/oheld"; perl -MFcntl=:flock -e 'open(my $f, ">>", $ARGV[0]) or exit 2; flock($f, LOCK_EX | LOCK_NB) or exit 1; open(my $o, ">", $ARGV[1]); close $o; sleep $ARGV[2]; exit 0' "$PHONE/pc-owner.lock" "$PHONE/oheld" "$1" > /dev/null 2>&1 < /dev/null & HOLDER=$!; waitfor "$PHONE/oheld" 50; }
# (R18 A) fake-owner.sh <src> <command...>: a stand-in for the wrapper: it takes the ownership and
# runs the command as its child (written once, before any case uses it)
cat > "$W/fake-owner.sh" <<'EOF'
log() { :; }; A=/bin/false; . "$1/rt-journal.sh"; shift
rtj_own fake-wrapper || exit 9
# FAKE_KILL_KEEPER=1: its keeper dies first (the lock is free although the owner still runs)
[ "${FAKE_KILL_KEEPER:-0}" = 1 ] && { kill -KILL "$RTJ_KEEPER"; wait "$RTJ_KEEPER" 2>/dev/null; sleep 0.5; }
"$@"
EOF
waitfor_gone() { local i; [ -n "$1" ] || return 1; for i in $(seq 1 50); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }
waitfor() { local i; for i in $(seq 1 ${2:-200}); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
jwait() { local i; for i in $(seq 1 $((${2:-30} * 10))); do jr "$1" && return 0; sleep 0.1; done; return 1; }
nrestore() { grep -c " start restore " "$PHONE/journal"; }
noadbreboot() { ! grep -q "UNEXPECTED adb reboot" "$PHONE/calls.log"; }
# disp <id> <op> [boot]: a dispatch line; op <op> <id> [src sha]: rt-op.sh exec in the foreground
disp() { echo "$1 dispatched $2 ${3:-$BOOT0}" >> "$PHONE/journal"; }
op() { ( PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" exec "$1" "$2" "${OPBOOT:-$BOOT0}" ${3:+"$3"} ${4:+"$4"} ) > /dev/null 2>&1 < /dev/null; }
opstate() { PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" state "$(cat "$PHONE/boot")" "$@" 2>/dev/null; }
# (R18) lockfree: nobody holds the phone's lock; holdlock <secs>: a live holder of it (HOLDER, the
# process itself holds fd 9: killing it releases the lock), plus, for the round-17 scripts, its
# symlink marker (ignored by round 18)
lockfree() { ( "$FLOCK" -x -n 9 ) 9>>"$PHONE/rt-lock"; }
holdlock() {
	rm -f "$PHONE/held"
	bash -c '{ "$2" -x 9 && : > "$3" && exec sleep "$0"; } 9>>"$1"' "$1" "$PHONE/rt-lock" "$FLOCK" "$PHONE/held" > /dev/null 2>&1 < /dev/null &
	HOLDER=$!; waitfor "$PHONE/held" 50
	ln -s "$HOLDER:hold" "$PHONE/rt-lk.$(cat "$PHONE/boot")" 2>/dev/null
}
unhold() { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; rm -f "$PHONE"/rt-lk.*; }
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
		[[ $l == *"${KPAT:-run-trial.sh $TD }"* ]] || continue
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
# opx <args>: rt-op.sh in the foreground, as root on the phone (any subcommand)
opx() { PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" "$@" 2>/dev/null; }
# opv <sha256>: rt-op.sh verify on the phone, in the foreground (VB: the boot it names)
opv() { PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" verify "${VB:-$BOOT0}" "$1" 2>/dev/null; }
killcap() { local p; { read -r p < "$PHONE/capture.pid"; } 2>/dev/null && kill -KILL "$p" 2>/dev/null; { read -r p < "$PHONE/capchild.pid"; } 2>/dev/null && kill -KILL "$p" 2>/dev/null; return 0; }

# RT_PANIC_ONLY=1 (the panic mutants): only the panic-mode cases at the end
if [ "${RT_PANIC_ONLY:-0}" != 1 ]; then
# ---- the normal run ---------------------------------------------------------------------
T=normal; setup normal; go
check '[ $RC = 0 ]' "rc $RC: $(tail -3 "$PHONE/out" | tr "\n" " ")"
check '[ "$(rec)" = $RESTORE ] && [ -e "$PHONE/trial_removed" ]' "RECOVERY not restored, or staged image left"
check 'has "preflight: 4.9 phone, normal RECOVERY, verified restore source" && has "RECOVERY=$IMG BOOT=$BOOTH"' "preflight/readback lines"
check 'has "capture 3s + reboot recovery" && has "capture done (rc 0): done bytes=120 probeSent=True" && has "capture exited after [0-9]*s, before its deadline"' "capture lines"
check 'has "wait for Lineage" && has "kernel 4.9.337-lineage" && lastv ok && has "serial bytes"' "return lines / the final verdict last: $(tail -1 "$PHONE/out")"
check 'grep -q "^launcher file=$W/tmp/rt-cap\.[^ ]*/capture-launcher\.ps1 sha=5b9b0ca8ce499e08f2493125bb3b43b46d5f03d581f742919b26071468d2d638$" "$PHONE/calls.log" && grep -q "^launcher $(cat "$PHONE/capture.winpid" 2>/dev/null) job$" "$TD/supervisor.log" && grep -q "^tree job-closed$" "$TD/supervisor.log"' "(R18 B) not the pinned launcher's private copy, or no job: $(grep launcher "$PHONE/calls.log"; tr "\n" "|" < "$TD/supervisor.log")"
check 'ownerfree' "(R18 A) the owner lock still held after the run"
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
check '[ $RC = 3 ] && has "refused: the phone is not on its normal 4.9 system" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "not on 4.9 (rc $RC: the final verdict cannot verify off 4.9)"
T=recovery-not-normal; setup recovery-not-normal; echo abcd > "$PHONE/RECOVERY"; go
check '[ $RC = 3 ] && has "refused: RECOVERY is not the normal image before the trial" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "RECOVERY not normal (rc $RC)"
T=bright-wrong; setup bright-wrong; echo 0000 > "$PHONE/bright"; go
check '[ $RC = 1 ] && has "refused: /data/local/tmp/bright-recovery.img on the phone is missing or not the normal image" && [ "$(ev dd-flash-start)" = 0 ] && lastv ok' "bad source (rc $RC)"
T=boot0-unreadable; setup boot0-unreadable; touch "$PHONE/bootid_unreadable"; go
check '[ $RC = 3 ] && has "refused: the 4.9 boot id is unreadable" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "unreadable boot id (rc $RC)"
T=unfinished-other-boot; setup unfinished-other-boot; printf 'old dispatched flash %s\nold start flash 999999 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOTX $BOOTX > "$PHONE/journal"
sed -i "1i i0 init $BOOTX" "$PHONE/journal"; go
check '[ $RC = 3 ] && has "refused: the journal shows old flash started on an earlier boot" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "an unfinished write from another boot (rc $RC)"
T=pending-this-boot; setup pending-this-boot; printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 999999 %s - -\nr requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"; go
check '[ $RC = 3 ] && has "refused: the journal shows reboot r requested on this boot" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "a reboot requested on this boot (rc $RC)"
T=pending-happened; setup pending-happened; printf 'i0 init %s\nr dispatched reboot-recovery %s\nr start reboot-recovery 999999 %s - -\nr requested reboot-recovery %s\n' $BOOTX $BOOTX $BOOTX $BOOTX > "$PHONE/journal"; go
check '[ $RC = 0 ] && jr "^r confirmed reboot-recovery $BOOT0"' "a reboot requested on an earlier boot is confirmed (rc $RC)"
T=open-dispatch; setup open-dispatch; disp old flash
o=$(opv "$RESTORE"); r=$?
check '[ $r = 3 ] && grep -q "^refused: the journal is dispatched" <<< "$o" && ! grep -q "^recovery " <<< "$o"' "verify read the slot during an open dispatch (rc $r): $o"
go
check '[ $RC = 3 ] && has "refused: the journal shows old flash dispatched on this boot without a start" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "an open dispatch did not fence the preflight (rc $RC)"
T=dispatch-other-boot; setup dispatch-other-boot; printf 'i0 init %s\nold dispatched flash %s\n' $BOOTX $BOOTX > "$PHONE/journal"; go
check '[ $RC = 0 ]' "a dispatch of an earlier boot (it can never start) fenced (rc $RC)"
# S74: the journal grammar is strict; damage fences; a missing journal is never recreated
for d in truncated sameboot unterminated unknown startnodisp doneofreboot reuse bootback empty cancelbyflash currentearlier failedafterrequest nultail nulline nomarker initreuse pid0 donenewboot wrongcancels failedafterstart verifiedclean nulinside startafterfailed failedafternewboot markerdir markerempty markerlink startbeside; do
	T=s74-$d; setup s74-$d
	case $d in
	truncated) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s - -\nr requeste reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	sameboot) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s - -\nr requested reboot-recovery %s\nr confirmed reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	unterminated) printf 'f dispatched flash %s' $BOOT0 >> "$PHONE/journal" ;;
	unknown) printf 'f resolved flash %s\n' $BOOT0 >> "$PHONE/journal" ;;
	startnodisp) printf 'f start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 >> "$PHONE/journal" ;;
	doneofreboot) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s - -\nr done reboot-recovery %s\n' $BOOT0 $BOOT0 $RESTORE >> "$PHONE/journal" ;;
	reuse) printf 'f dispatched flash %s\nf failed flash busy\nf dispatched flash %s\n' $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	bootback) printf 'i0 init %s\nx dispatched flash %s\ny dispatched flash %s\n' $BOOT0 $BOOTX $BOOT0 > "$PHONE/journal"
		echo 99999999-8888-7777-6666-555555555555 > "$PHONE/boot" ;;	# a third boot: only the going-back rule applies
	empty) : > "$PHONE/journal" ;;
	currentearlier) printf 'i0 init %s\nx dispatched flash %s\n' $BOOT0 $BOOTX > "$PHONE/journal" ;;	# the phone is on B0 again
	failedafterrequest) printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 9 %s - -\nr requested reboot-recovery %s\nr failed reboot-recovery reboot-cmd\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;	# (R17b e)
	nultail) printf '\0' >> "$PHONE/journal" ;;	# (R18 S85) a NUL-only unterminated tail
	nulline) printf 'f dispatched flash %s\n\0\0\0\n' $BOOT0 >> "$PHONE/journal" ;;	# a zeroed line
	nomarker) rm -f "$PHONE/journal.init" ;;	# (S87) a journal without its init marker
	initreuse) printf 'i0 dispatched flash %s\n' $BOOT0 >> "$PHONE/journal" ;;	# the init id reused
	pid0) printf 'f dispatched flash %s\nf start flash 0 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	donenewboot) printf 'f dispatched flash %s\nf start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\nx dispatched flash %s\nf done flash 1111111111111111111111111111111111111111111111111111111111111111\n' $BOOT0 $BOOT0 $BOOTX >> "$PHONE/journal"
		echo $BOOTX > "$PHONE/boot" ;;	# a done after a newer boot (on the newest boot)
	wrongcancels) printf 'o dispatched flash %s\nr dispatched restore %s\nr start restore 9 %s %s -\n' $BOOT0 $BOOT0 $BOOT0 $RESTORE >> "$PHONE/journal" ;;
	failedafterstart) printf 'f dispatched flash %s\nf start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\nf failed flash dd\n' $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	verifiedclean) printf 'v1 verified %s %s\n' $RESTORE $BOOT0 >> "$PHONE/journal" ;;	# a resolution of nothing
	nulinside) printf 'f dispatched fl\0ash %s\n' $BOOT0 >> "$PHONE/journal" ;;	# (R18 S85) a NUL inside a line that is valid without it
	failedafternewboot) printf 'i0 init %s\nf dispatched reboot-recovery %s\ng dispatched restore %s\nf failed reboot-recovery no-source\n' $BOOTX $BOOTX $BOOT0 > "$PHONE/journal" ;;	# (R18b D7) only stale-boot
	markerdir) rm -f "$PHONE/journal.init"; mkdir "$PHONE/journal.init" ;;	# (R18b D7) a directory as the marker
	markerempty) : > "$PHONE/journal.init" ;;	# (R18b D4) a marker that records no lock file
	markerlink) mv "$PHONE/journal.init" "$PHONE/marker.real"; ln -s "$PHONE/marker.real" "$PHONE/journal.init" ;;	# (R18b D7) a symlink as the marker
	startafterfailed) printf 'f dispatched flash %s\nf failed flash conflict\nf start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 $BOOT0 >> "$PHONE/journal" ;;	# a start whose dispatch had ended
	startbeside) printf 'f dispatched flash %s\nf start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\ng dispatched flash %s\ng start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;	# two writes at once
	cancelbyflash) printf 'f dispatched flash %s\ng dispatched flash %s\ng start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\nf cancelled flash g\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal" ;;
	esac
	rah --status
	check '[ $RC = 3 ] && has "journal: damaged"' "S74 $d: damage not fenced (rc $RC): $(grep journal: "$PHONE/out" | head -2 | tr "\n" " ")"
	[ $d = nomarker ] && check 'has "journal: damaged (the journal has no init marker)"' "S74 nomarker: the reason not named: $(grep journal: "$PHONE/out" | head -1)"	# (R18b) not only "not a regular file"
	[ $d = markerdir ] && check 'has "journal: damaged (the init marker is not a regular file)"' "S74 markerdir: the reason not named: $(grep journal: "$PHONE/out" | head -1)"	# (R18c) not only "does not record the lock file"
	rah
	check '[ $RC = 3 ] && has "the phone journal is damaged" && [ "$(ev dd-restore-start)" = 0 ]' "S74 $d: the restorer acted on a damaged journal (rc $RC)"
done
go
check '[ $RC = 3 ] && has "refused: the phone journal is damaged" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "S74: a trial over a damaged journal (rc $RC)"
T=s74-missing; setup s74-missing; rm -f "$PHONE/journal"; go
check '[ $RC = 3 ] && has "missing although it was initialized" && [ ! -e "$PHONE/journal" ] && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "S74: a missing journal recreated or not refused (rc $RC)"
T=uninitialized; setup uninitialized; rm -f "$PHONE/journal" "$PHONE/journal.init"; go
check '[ $RC = 3 ] && has "not initialized (restore-after-hang.sh --init-journal" && [ ! -e "$PHONE/journal" ] && lastv armed' "an uninitialized journal (rc $RC)"
rah --init-journal
check '[ $RC = 0 ] && has "journal initialized on boot $BOOT0" && [ -e "$PHONE/journal.init" ] && [ "$(wc -l < "$PHONE/journal")" = 1 ]' "--init-journal (rc $RC)"
# (R18 S108) --init-journal ends with the final verdict (fenced), printed last
check 'lastv ok && ! has "RECOVERY verified"' "S108: --init-journal without the final fenced verdict last: $(tail -1 "$PHONE/out")"
rah --init-journal
check '[ $RC = 3 ] && has "the journal or its marker exists" && lastv ok' "--init-journal twice (rc $RC)"
go
check '[ $RC = 0 ]' "a trial after --init-journal (rc $RC)"
T=init-armed; setup init-armed; rm -f "$PHONE/journal" "$PHONE/journal.init"; echo abcd > "$PHONE/RECOVERY"; rah --init-journal
check '[ $RC = 3 ] && has "initialized only over a verified normal RECOVERY" && [ ! -e "$PHONE/journal" ] && lastv armed' "--init-journal over an armed RECOVERY (rc $RC)"
T=state-fail; setup state-fail; touch "$PHONE/state_fail"; go
check '[ $RC = 3 ] && has "no complete answer from rt-op.sh" && [ "$(ev dd-flash-start)" = 0 ] && lastv armed' "no answer from the validator (rc $RC: nothing can be verified)"

# ---- the flash ---------------------------------------------------------------------------------
# signals in the middle of the flash write: the write finishes (journal), then the restore
T=hup-mid-flash; setup hup-mid-flash; echo 3 > "$PHONE/dd_slow"
go_sig HUP "$PHONE/dd_flash_started"
check '[ $RC = 129 ] && has "interrupted (HUP) during flash: finishing it first" && ! grep -q "^launcher file=" "$PHONE/calls.log"' "HUP mid-flash (rc $RC), or a capture started after it"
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
# a flash launch that arrives late: (R18b D5) withdrawn on the phone at the deadline, the late launch refuses
T=flash-late-launch; setup flash-late-launch; echo 20 > "$PHONE/launch_delay_flash"; TOPW=8 go
jwait " rejected flash [0-9]* \(not-dispatched\|busy\)" 45
check '[ $RC = 1 ] && has "had not started within 8s: withdrawn on the phone" && jr " withdrawn flash " && ! jr " start flash " && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "a late flash launch (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# (R18b D5) the same, but the withdrawal gets no answer: the flash may still start; the exit
# restore cancels its open dispatch under the phone's lock (not "uncertain": it never started)
T=flash-late-nowithdraw; setup flash-late-nowithdraw; echo 20 > "$PHONE/launch_delay_flash"; touch "$PHONE/withdraw_fail"; TOPW=8 go
jwait " \(rejected flash [0-9]* \(not-dispatched\|busy\)\|failed flash superseded\)" 45	# the late worker: refused, or (it came before the restore started) superseded
check '[ $RC = 1 ] && has "could not be withdrawn: it may still start; the restore cancels it" && { jcanc flash || jr " failed flash superseded$"; } && ! jr " start flash " && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && lastv ok' "a late flash launch whose withdrawal fails (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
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
check '[ $RC = 4 ] && jonly " withdrawn reboot-recovery " && has "withdrawn on the phone (it can never run)" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && [ "$(rec)" = $RESTORE ] && lastv ok' "a late reboot launch (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# S73: a reboot op of an earlier boot arriving on a later boot is refused (stale boot), also in
# the middle of a restore
T=s73-late-reboot; setup s73-late-reboot; echo $IMG > "$PHONE/RECOVERY"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s - -\nx1 requested reboot-recovery %s\nx2 dispatched reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
"$W/launch" 9 reboot-recovery x2 $BOOT0
echo 6 > "$PHONE/dd_slow"; RWAIT=60 rah --reboot-first x1; R1=$RC; sleep 6
check '[ $R1 = 0 ] && [ "$(grep -c "^reboot-cmd recovery" "$PHONE/events")" = 0 ] && ! grep -q "^rebooted recovery" "$PHONE/events" && [ "$(rec)" = $RESTORE ]' "S73: a reboot of an earlier boot fired later (rc $R1): $(tr "\n" " " < "$PHONE/events")"
# (refused on the phone, or, on a slow host, killed by the normal reboot it raced, before any start)
check '{ jr "^x2 rejected reboot-recovery [0-9]* \(busy\|not-dispatched\)\|^x2 failed reboot-recovery \(stale-boot\|reboot-pending\)" || before "launch reboot-recovery x2" "rebooted system"; } && ! jr "^x2 start"' "S73: the late reboot op was not refused: $(tr "\n" "|" < "$PHONE/journal")"
# (R18 S102) a reboot op that has not started within the wait is withdrawn first; a worker that
# arrives while the capture is being stopped (a launcher that needs its taskkill) can never run
T=s102-late-reboot; setup s102-late-reboot; echo 20 > "$PHONE/launch_delay_reboot-recovery"; echo hangwrite > "$PHONE/cap_mode"; echo ignorestop > "$PHONE/launch_mode"; TOPW=8 go
jwait " rejected reboot-recovery [0-9]* " 30; sleep 1
check '[ $RC = 4 ] && jonly " withdrawn reboot-recovery " && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && [ "$(grep -c "^rebooted" "$PHONE/events")" = 0 ] && [ "$(rec)" = $RESTORE ] && lastv ok' "S102: a refused reboot ran later (rc $RC): $(tr "\n" "|" < "$PHONE/journal"); $(tr "\n" " " < "$PHONE/events")"
killcap
# ... and one that starts just before its withdrawal: not refused, INDETERMINATE, nothing written
T=s102-start-before-withdraw; setup s102-start-before-withdraw; touch "$PHONE/nolaunch_reboot-recovery" "$PHONE/start_before_withdraw"; echo 4 > "$PHONE/late_delay"; echo 2 > "$PHONE/return_delay"; TOPW=8 go
NR=$(grep " dispatched reboot-recovery " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE" && has "restore-after-hang.sh --reboot-first $NR" && ! jonly " withdrawn " && [ "$(nrestore)" = 0 ] && lastv armed' "S102: a started reboot op announced as refused (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
waitfor "$PHONE/rebooted_flag" 150; waitfor "$PHONE/online" 100; sleep 1; rah
check '[ $RC = 0 ] && [ "$(rec)" = $RESTORE ] && lastv ok' "S102: the restorer after the late reboot (rc $RC)"
killcap
# (R18 S103) a second TERM during the restore after the trial: no more restore, rc 3 and the handoff
T=s103-term2-restore; setup s103-term2-restore; echo 8 > "$PHONE/dd_slow"
( waitfor "$PHONE/dd_restore_started" 600; killrt TERM twice; date +%s > "$PHONE/t2" ) & go; wait; D2=$(( $(date +%s) - $(cat "$PHONE/t2") ))
check '[ $D2 -le 3 ]' "S103: the second TERM did not stop the run at once ($D2 s after it; the restore write had seconds to go)"
check '[ $RC = 3 ] && has "interrupted again (TERM) during the reboot step or its restore: stopping now" && has "RECOVERY MAY BE ARMED: stopped by a second signal" && [ "$(nrestore)" = 1 ] && ! has "RECOVERY restored (verified"' "S103: a second TERM during the restore (rc $RC)"
# (R18 S104) a TERM while the flash dispatch is in flight: dispatched, never launched; the exit
# restore cancels it; the signal's status
T=s104-sig-dispatch; setup s104-sig-dispatch; touch "$PHONE/slow_dispatch"
( waitfor "$PHONE/dispatching" 600; killrt TERM ) & go; wait
check '[ $RC = 143 ] && jonly " dispatched flash " && ! jonly " start flash " && [ "$(ev dd-flash-start)" = 0 ] && jcanc flash && has "stopped by a signal after the dispatch" && lastv ok' "S104: an op launched after the signal (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# ... a second TERM while a state call hangs (20 s): it stops at once
T=s104-slow-state; setup s104-slow-state; echo 30 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( jwait " requested reboot-recovery " 100; touch "$PHONE/state_slow" "$PHONE/getstate_slow"; sleep 2; killrt TERM twice; date +%s > "$PHONE/t1" ) & go; wait	# (R18c PS6) from the signals
check '[ $RC = 3 ] && has "interrupted again (TERM)" && [ $(( $(date +%s) - $(cat "$PHONE/t1") )) -lt 9 ]' "S104: the two TERMs waited for a hanging adb call (rc $RC, $(( $(date +%s) - $(cat "$PHONE/t1") )) s from the first)"
rm -f "$PHONE/state_slow" "$PHONE/getstate_slow"; waitfor "$PHONE/rebooted_flag" 300; waitfor "$PHONE/online" 100; killcap
# ... the readiness deadline holds in every state: an abandon that changes nothing ends at it
T=s104-abandon-noop; setup s104-abandon-noop; echo abcd > "$PHONE/RECOVERY"
printf 'u2 dispatched flash %s\nu2 start flash 999999 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 $BOOT0 >> "$PHONE/journal"
# A finite fallback exposes the missed deadline before the restorer can wait indefinitely.
o=$(bash -c '
	. "$1/rt-journal.sh"; RTJ_OPWAIT=1; calls=0
	log() { :; }
	rtj_state() {
		calls=$((calls + 1)); RTJ_STATE=dead; RTJ_ITEMS="u2 restore dead $1 9"
		[ "$calls" -lt 3 ] || RTJ_STATE=clear
	}
	rtj_admin() { sleep 1.1; }
	rtj_ready "$2" restore; echo "$? $calls $RTJ_WHY"
' _ "$SRC" "$BOOT0")
check '[[ $o == "2 1 "*"at the deadline"* ]]' "S104: readiness polled after the deadline: $o"
touch "$PHONE/abandon_noop"; t0=$SECONDS; TOPW=5 rah; D=$((SECONDS - t0))
check '[ $RC = 3 ] && has "at the deadline" && [ $D -lt 60 ] && lastv armed' "S104: the readiness wait in 'dead' had no deadline (rc $RC after $D s)"
# ... restore-after-hang interrupted after its --reboot-first request: the handoff
T=s104-rah-handoff; setup s104-rah-handoff; echo $IMG > "$PHONE/RECOVERY"; echo noop > "$PHONE/sys_reboot_mode"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s - -\nx1 requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
( jwait " requested reboot-system " 100; sleep 0.5; KPAT="restore-after-hang.sh --reboot-first x1" killrt TERM twice ) & RWAIT=120 rah --reboot-first x1; wait
check '[ $RC = 3 ] && has "interrupted again (TERM)" && has "RECOVERY MAY BE ARMED: stopped by a second signal .*the normal reboot .* requested on boot $BOOT0 .*restore-after-hang.sh once the phone is back on 4.9 with a NEW boot id" && [ "$(ev dd-restore-start)" = 0 ]' "S104: no handoff after --reboot-first was interrupted (rc $RC): $(tail -2 "$PHONE/out" | tr "\n" " ")"
# no return, empty or unchanged boot id after it
T=no-return; setup no-return; echo noreturn > "$PHONE/reboot_mode"; TRET=3 go
check '[ $RC = 3 ] && has "PHONE DID NOT RETURN (hang?)" && lastv armed' "S109: no return (rc $RC): not rc 3 with RECOVERY MAY BE ARMED last"
T=empty-boot1; setup empty-boot1; echo emptyboot > "$PHONE/reboot_mode"; echo bytes0 > "$PHONE/cap_mode"; go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && [ "$(nrestore)" = 0 ] && lastv armed' "S109: empty BOOT1 (rc $RC): not rc 3 with RECOVERY MAY BE ARMED last"
T=same-boot1; setup same-boot1; echo sameboot > "$PHONE/reboot_mode"; echo 14 > "$PHONE/return_delay"; TGRACE=10 go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the 4.9 boot id did not change" && [ "$(nrestore)" = 0 ]' "same boot after the return (rc $RC)"
# a failing restore source, TERM during the capture and right after the request
T=restore-fails; setup restore-fails
( waitfor "$PHONE/rebooted_flag" 300; echo 0000 > "$PHONE/bright" ) & go; wait
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing or not the normal image" && [ "$(rec)" = $IMG ]' "restore refused on a bad source (rc $RC)"
# (R18f) TERM just after the request stops the capture. The mock returns 19 s after
# rebooting, past the old 3 s return wait but inside 16 + 15 + 3 s from the request.
T=r18f-term-late-return; setup r18f-term-late-return; echo hangwrite > "$PHONE/cap_mode"; echo 19 > "$PHONE/return_delay"
TRET=3 GOSECS=16 go_sig TERM "$PHONE/rebooted_flag"
check '[ "$RC" = 143 ] && has "stopping the capture now" && capdead && jr " done restore $RESTORE" && [ "$(rec)" = "$RESTORE" ] && lastv ok && [ "$(nverdicts)" = 1 ]' "R18f: late return after TERM (rc $RC): $(tail -1 "$PHONE/out")"
# (R18f) Make the capture-to-request gap large enough to distinguish the anchors.
# Measure the timeout itself from the request-start marker, before exit cleanup.
T=r18f-term-no-return; setup r18f-term-no-return; echo hangwrite > "$PHONE/cap_mode"; echo noreturn > "$PHONE/reboot_mode"
cat > "$W/delay-request" <<'GATE'
sleep() {
	if [[ ${BASH_SOURCE[1]:-} == */run-trial.sh && ${FUNCNAME[1]:-} = main && $1 = 2 && -z ${REQ_T0:-} ]]; then
		command sleep 8
	else
		command sleep "$@"
	fi
}
GATE
GOENV="BASH_ENV=$W/delay-request" TRET=3 GOSECS=8 go_sig TERM "$PHONE/rebooted_flag"
check '[ "$RC" = 3 ] && has "stopping the capture now" && has "PHONE DID NOT RETURN" && lastv armed && capdead && [ "$(nrestore)" = 0 ] && [ "$(nverdicts)" = 1 ]' "R18f: no return after TERM (rc $RC): $(tail -1 "$PHONE/out")"
awk -F '[][ :]' '
  function secs(h, m, s) { return h * 3600 + m * 60 + s }
  / capture-start$/ { capture = secs($1, $2, $3); saw_capture = 1 }
  / reboot-start$/ { request = secs($1, $2, $3); saw_request = 1 }
  / PHONE DID NOT RETURN/ { timeout = secs($2, $3, $4); saw_timeout = 1 }
  END {
    if (!(saw_capture && saw_request && saw_timeout)) exit 1
    print (request - capture + 86400) % 86400, (timeout - request + 86400) % 86400
  }
' "$TD/trial-progress.log" "$PHONE/out" > "$PHONE/elapsed"
read -r gap elapsed < "$PHONE/elapsed" || { gap=-1; elapsed=-1; }
check '[ "$gap" -ge 7 ] && [ "$elapsed" -ge 24 ] && [ "$elapsed" -le 29 ]' "R18f: timeout $elapsed s from request (expected 8 + 15 + 3 s), capture-to-request gap $gap s"

# An early capture failure needs the same return budget without a signal.
T=r18f-capture-fails-late-return; setup r18f-capture-fails-late-return; echo fail > "$PHONE/cap_mode"; echo 19 > "$PHONE/return_delay"
TRET=3 GOSECS=16 go
check '[ "$RC" = 5 ] && has "TRIAL FAILED: capture script exited 1" && jr " done restore $RESTORE" && lastv ok && [ "$(nverdicts)" = 1 ]' "R18f: late return after capture failure (rc $RC): $(tail -1 "$PHONE/out")"

# The second TERM lands in a transport poll after the old return window would have elapsed.
T=r18f-term-twice-waiting; setup r18f-term-twice-waiting; echo hangwrite > "$PHONE/cap_mode"; echo noreturn > "$PHONE/reboot_mode"
cat > "$W/return-poll-hook" <<'GATE'
timeout() {
	if [[ ${FUNCNAME[1]:-} = rtj_adb ]]; then
		# online called directly from main is the return loop. Cleanup calls it from a function.
		if [[ ${FUNCNAME[3]:-} = online && ${FUNCNAME[4]:-} = main && -e "$PHONE/hold-return-poll" ]]; then
			export HOLD_RETURN_POLL=1
		fi
		exec timeout "$@"
	fi
	command timeout "$@"
}
GATE
env --default-signal=INT,TERM,HUP $(TRET=1 renv) BASH_ENV="$W/return-poll-hook" bash "$RT" "$TD" 16 "$W/cap.ps1" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/rebooted_flag" 300 && kill -TERM "$RP"
for i in $(seq 1 300); do has "wait for Lineage" && break; kill -0 "$RP" 2>/dev/null || break; sleep 0.1; done
sleep 2
touch "$PHONE/hold-return-poll"
for i in $(seq 1 50); do [ -e "$PHONE/getstate_inflight" ] && break; kill -0 "$RP" 2>/dev/null || break; sleep 0.1; done
t0=$SECONDS
[ -e "$PHONE/getstate_inflight" ] && ! has "PHONE DID NOT RETURN" && kill -TERM "$RP" 2>/dev/null
wait "$RP"; RC=$?; D2=$((SECONDS - t0))
check '[ -e "$PHONE/getstate_inflight" ] && [ "$D2" -le 3 ] && [ "$RC" = 3 ] && [ "$(nrestore)" = 0 ] && [ "$(nverdicts)" = 1 ] && ! has "PHONE DID NOT RETURN" && lastv armed && has "RECOVERY MAY BE ARMED: stopped by a second signal"' "R18f: second TERM during the extended wait (rc $RC, $D2 s): $(tail -1 "$PHONE/out")"
# a late reboot (beyond the grace): INDETERMINATE, nothing restored under it, the run sheet step named
T=term-after-request; setup term-after-request; echo 30 > "$PHONE/late_delay"; echo 30 > "$PHONE/return_delay"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM ) & go; wait
NR=$(grep " requested reboot-recovery " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED" && [ "$(nrestore)" = 0 ] && jr " requested reboot-recovery " && lastv armed && has "RECOVERY MAY BE ARMED: .*Interrupted after the reboot request.*restore-after-hang.sh --reboot-first $NR"' "TERM after a late request (rc $RC)"
killcap
# (Sol R11 #2) a TERM right after the request: the phone is followed through the trial and its
# return, RECOVERY restored and verified, then the signal's status
T=r11-term-pending; setup r11-term-pending; echo 2 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM ) & GOSECS=40 go; wait
check '[ $RC = 143 ] && [ "$(rec)" = $RESTORE ] && jr " confirmed reboot-recovery " && jr " done restore $RESTORE" && grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "R11 #2: TERM during the pending reboot (rc $RC), RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
check '{ has "interrupted (TERM) .*waiting for a new boot and return" || has "interrupted (TERM) after the reboot request: following the phone"; } && has "stopping the capture now" && has "RECOVERY restored (verified $RESTORE)" && capdead && prog "capture-stop signal"' "R11 #2: the return path did not run as described"
killcap
# (R18) a TERM only after the reboot step has returned (its "reboot-done" progress line): the return
# path too (deferred: the reboot may still come), not an exit under the pending request
T=r18-term-after-handoff; setup r18-term-after-handoff; echo 8 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( for i in $(seq 1 600); do grep -q "reboot-done rc=[04]" "$TD/trial-progress.log" 2>/dev/null && break; sleep 0.1; done; sleep 0.3; killrt TERM ) & TGRACE=20 go; wait
check '[ $RC = 143 ] && [ "$(rec)" = $RESTORE ] && jr " done restore $RESTORE" && has "interrupted (TERM) after the reboot request: following the phone" && lastv ok' "R18: a TERM after the reboot step returned (rc $RC), RECOVERY $(rec | cut -c1-8): $(grep -i "interrupted\|ARMED" "$PHONE/out" | head -3 | tr "\n" " ")"
killcap
# the same TERM sent to every process with run-trial.sh's command line (the capture supervisor too)
T=r11-term-all; setup r11-term-all; echo 2 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 60 > "$PHONE/cap_secs"
( jwait " requested reboot-recovery " 100; sleep 0.2; killrt TERM all ) & GOSECS=40 go; wait	# (R18b) load-independent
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
check '[ $RC = 3 ] && has "interrupted again (TERM) during the reboot step or its restore: stopping now" && has "RECOVERY MAY BE ARMED: .*Interrupted after the reboot request.*restore-after-hang.sh --reboot-first $NR" && [ "$(nrestore)" = 0 ]' "R11 #2: a second TERM (rc $RC)"
waitfor_dead() { local i p; read -r p < "$PHONE/capture.pid" 2>/dev/null || return 0; for i in $(seq 1 100); do kill -0 "$p" 2>/dev/null || return 0; sleep 0.1; done; return 1; }
check 'waitfor_dead' "R11 #2 (S103): the capture was not cancelled after the second TERM"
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
	check '[ $RC = 5 ] && has "TRIAL FAILED: .*$why" && [ "$(rec)" = $RESTORE ] && has "the trial itself FAILED (rc 5)" && lastv ok' "capture $m: rc $RC, or not '$why'"
done

# ---- the capture supervisor (capture-loss 16.2, Sol S76/S77; R18 S105-S107: the job launcher) -----
for m in hangwrite hangclose hangtree hangtreeign hangnative; do
	T=capture-$m; setup capture-$m; echo $m > "$PHONE/cap_mode"; go
	LP=$(cat "$PHONE/capture.pid" 2>/dev/null); WPID=$(cat "$PHONE/capture.winpid" 2>/dev/null)
	t1=$(tsec "$PHONE/out" "capture timed out after"); t2=$(tsec "$PHONE/out" "^\[.*\] capture \(exited after\|still running\)")
	check '[ $RC = 5 ] && has "capture timed out after 1[89]s (deadline: 3s + 15s)" && has "TRIAL FAILED: capture timed out after" && prog "capture-timeout" && prog "capture-stop"' "$m: timeout not recorded as a capture failure (rc $RC)"
	check 'grep -q "^timeout 1[89]$" "$TD/supervisor.log" && grep -q "^launcher $WPID job$" "$TD/supervisor.log" && grep -q "^stopped$" "$TD/supervisor.log"' "$m: the supervisor record: $(tr "\n" "|" < "$TD/supervisor.log")"
	check 'has "the trial itself FAILED (rc 5)" && jr " confirmed reboot-recovery " && [ "$(rec)" = $RESTORE ] && grep -q "^rebooted recovery=$IMG" "$PHONE/events" && lastv ok' "$m: the RECOVERY steps did not run as usual"
	# (R18) the stop is the launcher's own stop file: no taskkill needed; its job took every child down
	check 'grep -q "^stopfile $LP$" "$PHONE/events" && ! grep -q "^taskkill" "$PHONE/calls.log" && has "capture exited after the termination request (its job closed with it)" && ! kill -0 "$LP" 2>/dev/null' "$m: not stopped through its stop file: $(grep -i capture "$PHONE/out" | tail -2 | tr "\n" " ")"
	[ -n "$t1" ] && [ -n "$t2" ] && check '[ $((t2 - t1)) -le 6 ]' "$m: the stop recorded later than the grace ($t1 -> $t2)"
	case $m in
	hangtree|hangtreeign) check 'waitfor_gone "$(cat "$PHONE/capchild.pid")"' "$m: the capture's child outlived the launcher's job" ;;
	hangnative) check 'waitfor_gone "$(cat "$PHONE/nativechild.pid")"' "S105: the native child outlived the launcher's job" ;;
	hangclose) check 'grep -q "ROMRAM container outer_pid=142 started" "$TD/serial-ready.bin" && grep -q "done bytes=120" "$TD/capture.log"' "$m: the bytes so far were not kept" ;;
	esac
done
# (R18 S106) a launcher that ignores its stop file: taskkill /F on the Windows pid IT reported, once
T=s106-ignorestop; setup s106-ignorestop; echo hangwrite > "$PHONE/cap_mode"; echo ignorestop > "$PHONE/launch_mode"; go; LP=$(cat "$PHONE/capture.pid"); WPID=$(cat "$PHONE/capture.winpid" 2>/dev/null)
check '[ $RC = 5 ] && [ "$(grep -c "^taskkill" "$PHONE/calls.log")" = 1 ] && grep -q "^taskkill /PID $WPID /F$" "$PHONE/calls.log" && grep -q "^taskkill $WPID$" "$TD/supervisor.log" && grep -q "^stopped$" "$TD/supervisor.log" && ! kill -0 "$LP" 2>/dev/null && lastv ok' "S106: the launcher not killed once by its own Windows pid (rc $RC): $(grep taskkill "$PHONE/calls.log" | tr "\n" " ")"
# ... that survives the taskkill too: reported, left alone, its output judged from the snapshot
T=s106-survivor; setup s106-survivor; echo hangwrite > "$PHONE/cap_mode"; echo ignorestop > "$PHONE/launch_mode"; touch "$PHONE/taskkill_noop"; go; LP=$(cat "$PHONE/capture.pid"); WPID=$(cat "$PHONE/capture.winpid" 2>/dev/null)
check '[ $RC = 5 ] && has "capture still running 5s after the termination request (Windows pid $WPID; survivors: the launcher $WPID): left alone" && grep -q "^survivor $WPID$" "$TD/supervisor.log" && [ -s "$TD/capture.at-stop.log" ] && has "not judged: the snapshot at the stop" && lastv ok' "S106: a surviving launcher not reported (rc $RC)"
killcap
# (R18 S105) the launcher's own failures are capture failures (rc 5), whatever the capture did
for lm in nojob jobfail nopid; do
	T=s105-$lm; setup s105-$lm; echo $lm > "$PHONE/launch_mode"; go
	case $lm in nojob) why="the capture launcher could not set up its job object" ;; *) why="its launcher reported no job object" ;; esac
	check '[ $RC = 5 ] && has "TRIAL FAILED: .*$why" && [ "$(rec)" = $RESTORE ] && lastv ok' "S105 $lm: rc $RC, or not '$why'"
done
check '! grep -q "^capture sha" "$W/s105-nojob/calls.log"' "S105: a launcher without its job ran the capture"
# no pid and a hang: stopped through its stop file; never a taskkill without a reported pid
T=s106-nopid-hang; setup s106-nopid-hang; echo hangwrite > "$PHONE/cap_mode"; echo nopid > "$PHONE/launch_mode"; go
check '[ $RC = 5 ] && ! grep -q "^taskkill" "$PHONE/calls.log" && grep -q "^stopped tree unknown$" "$TD/supervisor.log" && has "its launcher reported no job: its children are not known to have ended"' "S106: no pid reported (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
# a launcher that is not the pinned one is refused before anything touches the phone
T=launcher-not-pinned; setup launcher-not-pinned; mkdir -p "$PHONE/tools"; cp "$SRC/rt-op.sh" "$SRC/rt-journal.sh" "$SRC/capture-launcher.ps1" "$PHONE/tools/"
echo "# changed" >> "$PHONE/tools/capture-launcher.ps1"; GOENV="RUN_TRIAL_TOOLS=$PHONE/tools" go
check '[ $RC = 1 ] && has "is not the pinned launcher" && ! grep -q "^\[" "$PHONE/calls.log"' "(R18 B) another launcher not refused (rc $RC)"
# S76: the deadline is enforced from the launch, not after the reboot step (a slow launch call)
T=s76-slow-reboot-step; setup s76-slow-reboot-step; echo hangwrite > "$PHONE/cap_mode"; echo 23 > "$PHONE/slow_launch"; GOSECS=1 go
check 'grep -q "^timeout 1[67]$" "$TD/supervisor.log" && has "capture timed out after 1[67]s"' "S76: the deadline (16 s) not enforced during the reboot step: $(tr "\n" "|" < "$TD/supervisor.log")"
# (R18 S105) a capture that would end at 19 s against its 16 s deadline is stopped and failed
T=s105-late-exit; setup s105-late-exit; echo 19 > "$PHONE/cap_secs"; GOSECS=1 go
check '[ $RC = 5 ] && has "capture timed out after 1[67]s" && ! grep -q "^exit " "$TD/supervisor.log"' "S105: a capture past its deadline accepted (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
killcap
T=s76-late-finish; setup s76-late-finish; echo 18 > "$PHONE/cap_secs"; echo 23 > "$PHONE/slow_launch"; GOSECS=1 go
check '[ $RC = 5 ] && has "capture timed out"' "S76: a capture still running at its deadline (it would end at 18 s) accepted (rc $RC)"
T=s76-octal; setup s76-octal; GOSECS=09 go
check '[ $RC = 0 ] && has "capture 9s + reboot recovery" && grep -q " seconds=9 " "$PHONE/calls.log"' "S76: capture-seconds 09 (rc $RC)"
T=secs-bad; setup secs-bad; GOSECS=abc go
check '[ $RC = 1 ] && has "refused: capture-seconds .abc. is not a number" && ! grep -q " push " "$PHONE/calls.log"' "a non-numeric capture-seconds (rc $RC)"
# a signal while a capture that ignores termination runs: bounded cleanup
T=capture-ignorestop-sig; setup capture-ignorestop-sig; echo hangwrite > "$PHONE/cap_mode"; echo ignorestop > "$PHONE/launch_mode"; touch "$PHONE/taskkill_noop"; echo 3 > "$PHONE/return_delay"
go_sig TERM "$PHONE/rebooted_flag"
check '[ $RC = 143 ] && has "capture still running 5s after the termination request" && [ "$(rec)" = $RESTORE ] && [ $SIGDUR -lt 90 ] && lastv ok' "TERM with a capture that cannot be stopped (rc $RC, $SIGDUR s from the TERM)"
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
o=$(opx withdraw p2 $BOOT0)
check 'grep -q "^refused: p2 is not a dispatch" <<< "$o" && ! jonly "^p2 withdrawn"' "(R18) a started op was withdrawn: $(tr "\n" "|" <<< "$o")"
disp p3 flash; disp p4 restore; op restore p4 "$PHONE/bright" $RESTORE; op flash p3 "$PHONE/staged" $IMG
check 'jonly "^p4 start restore [0-9]* $BOOT0 $RESTORE p3$" && jr "^p3 rejected flash [0-9]* not-dispatched$" && ! jr "^p3 start" && [ "$(rec)" = $RESTORE ]' "a restore did not cancel the earlier dispatch: $(tr "\n" "|" < "$PHONE/journal")"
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
check '[ "$(grep -c "^q1 start" "$PHONE/journal")" = 1 ] && jr "^q1 rejected restore [0-9]* not-dispatched$" && ! jonly " rejected "' "a dispatch ran twice, or a refusal written into the journal"
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && lockfree && [ "$(opstate | grep "^state ")" = "state clear" ]' "protocol: a flash was written, the lock was left, or the journal not clear: $(opstate | tr "\n" "|")"
# a dispatch whose boot is not the current one fails (stale boot) under the lock
# (R18b D1) a write dispatch of an earlier boot is closed as unresolved by the newer boot: its
# worker finds no open dispatch; (D7) a reboot dispatch of an earlier boot fails stale-boot
T=op-stale-boot; setup op-stale-boot; disp s1 restore $BOOT0; echo 99999999-8888-7777-6666-555555555555 > "$PHONE/boot"
OPBOOT=$BOOT0 op restore s1 "$PHONE/bright" $RESTORE
check 'jr "^s1 rejected restore [0-9]* not-dispatched$" && ! jonly "^s1 \(start\|failed\)" && [ "$(ev dd-restore-start)" = 0 ] && opstate | grep -q unresolved' "an op of an earlier boot ran: $(tr "\n" "|" < "$PHONE/journal"; opstate | tr "\n" "|")"
T=op-stale-boot-reboot; setup op-stale-boot-reboot; disp s2 reboot-system $BOOT0; echo 99999999-8888-7777-6666-555555555555 > "$PHONE/boot"
OPBOOT=$BOOT0 op reboot-system s2
check 'jonly "^s2 failed reboot-system stale-boot$" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "a reboot op of an earlier boot ran: $(tr "\n" "|" < "$PHONE/journal")"
# the device fences a started op that has no end (defence in depth: the PC closes or refuses it
# first): an unfinished write of an earlier boot, a dead writer of this boot not yet abandoned
T=op-open-fence; setup op-open-fence
printf 'i0 init %s\nu1 dispatched flash %s\nu1 start flash 9 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOTX $BOOTX $BOOTX > "$PHONE/journal"
disp r1 restore; op restore r1 "$PHONE/bright" $RESTORE
check 'jr "^r1 failed restore open-op$" && [ "$(ev dd-restore-start)" = 0 ]' "a restore admitted beside an unfinished write of an earlier boot: $(tr "\n" "|" < "$PHONE/journal")"
T=op-open-fence2; setup op-open-fence2; echo $IMG > "$PHONE/staged"
printf 'u2 dispatched flash %s\nu2 start flash 999999 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 $BOOT0 >> "$PHONE/journal"
disp f2 flash; op flash f2 "$PHONE/staged" $IMG
check 'jr "^f2 failed flash open-op$" && [ "$(ev dd-flash-start)" = 0 ]' "a flash admitted beside a dead writer not yet closed: $(tr "\n" "|" < "$PHONE/journal")"
# the device refuses a source whose private copy does not have the expected hash (nothing written)
T=op-badsrc; setup op-badsrc; echo abcd > "$PHONE/staged"; disp c1 flash; op flash c1 "$PHONE/staged" $IMG
check 'jr "^c1 failed flash source-sha$" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ -z "$(ls -A "$PHONE/rt-priv" 2>/dev/null)" ]' "a source of the wrong hash written, or its private copy left: $(tr "\n" "|" < "$PHONE/journal")"
# the device refuses any op while a reboot requested on an earlier boot is not confirmed yet
T=op-unconfirmed; setup op-unconfirmed
printf 'i0 init %s\nr dispatched reboot-recovery %s\nr start reboot-recovery 9 %s - -\nr requested reboot-recovery %s\n' $BOOTX $BOOTX $BOOTX $BOOTX > "$PHONE/journal"
disp w1 restore; op restore w1 "$PHONE/bright" $RESTORE
check 'jr "^w1 failed restore unconfirmed-reboot$" && [ "$(ev dd-restore-start)" = 0 ]' "an op admitted before an earlier boot's reboot was confirmed: $(tr "\n" "|" < "$PHONE/journal")"
# S72: a duplicate launch of the same id never closes the live op; the restorer waits for it
T=s72-dup; setup s72-dup; echo $IMG > "$PHONE/staged"; echo 16 > "$PHONE/dd_slow"
disp f1 flash; "$W/launch" 0 flash f1 $BOOT0 "$PHONE/staged" $IMG; waitfor "$PHONE/dd_flash_started"
"$W/launch" 0 flash f1 $BOOT0 "$PHONE/staged" $IMG; jwait "^f1 rejected flash [0-9]* busy$" 25
TOPW=45 rah; R1=$RC; sleep 1	# (the 16 s mock dd applies to the restore too)
check '[ $R1 = 0 ] && [ "$(rec)" = $RESTORE ] && jr "^f1 done flash $IMG" && jbefore "^f1 done flash" " start restore " && ! jr "^f1 failed"' "S72: the restorer (rc $R1) and the original dd: RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
# (R18) the lock is a kernel lock: a live holder is respected; its end releases it; a holder killed
# while its child (a dd) still holds fd 9 keeps it (S83); a lock file that is a directory or a
# symlink is refused, never stalled on or redirected (S86)
T=op-lock; setup op-lock
holdlock 60
check 'opstate | grep -qx "lock held"' "S89: state reported the lock free while a holder was active"
disp k1 restore; op restore k1 "$PHONE/bright" $RESTORE
check 'jr "^k1 rejected restore [0-9]* busy$" && ! jr "^k1 start" && ! lockfree' "a live lock was not respected"
unhold; op restore k1 "$PHONE/bright" $RESTORE
check 'jr "^k1 done restore" && lockfree' "the lock not free once its holder ended: $(tr "\n" "|" < "$PHONE/journal")"
bash -c '{ "$1" -x 9 && { sleep 14 < /dev/null > /dev/null 2>&1 & echo $! > "$2"; }; exec sleep 60; } 9>>"$0"' "$PHONE/rt-lock" "$FLOCK" "$PHONE/child.pid" > /dev/null 2>&1 < /dev/null &
hsh=$!; waitfor "$PHONE/child.pid"; sleep 0.3; kill -KILL $hsh; wait $hsh 2>/dev/null; cpid=$(cat "$PHONE/child.pid")
disp k2 restore; op restore k2 "$PHONE/bright" $RESTORE
check 'jr "^k2 rejected restore [0-9]* busy$" && ! jr "^k2 start" && kill -0 $cpid 2>/dev/null' "S83: a lock whose holder was killed while its child holds fd 9 was taken"
while kill -0 $cpid 2>/dev/null; do sleep 0.5; done
op restore k2 "$PHONE/bright" $RESTORE
check 'jr "^k2 done restore"' "the lock not free once the child had ended"
mv "$PHONE/rt-lock" "$PHONE/rt-lock.keep"; mkdir "$PHONE/rt-lock"; disp k3 restore 2>/dev/null; o=$(opstate); op restore k3 "$PHONE/bright" $RESTORE
check '! jr "^k3 \(start\|rejected\)" && grep -q "refused: the lock file .* is not a regular file" <<< "$o" && [ -d "$PHONE/rt-lock" ] && [ -z "$(ls -A "$PHONE/rt-lock")" ]' "S86: a directory as the lock file was used: $(tr "\n" "|" <<< "$o")"
rmdir "$PHONE/rt-lock"; : > "$PHONE/elsewhere"; ln -s "$PHONE/elsewhere" "$PHONE/rt-lock"; o=$(opstate)
check '[ -L "$PHONE/rt-lock" ] && grep -q "refused: the lock file .* is not a regular file" <<< "$o" && [ ! -s "$PHONE/elsewhere" ]' "S86: a symlink as the lock file was followed: $(tr "\n" "|" <<< "$o")"
rm -f "$PHONE/rt-lock"; mv "$PHONE/rt-lock.keep" "$PHONE/rt-lock"
# racing restores: never two writers, the older never writes
for i in 1 2 3 4; do
	disp q${i}a restore; disp q${i}b restore
	"$W/launch" 0 restore q${i}a $BOOT0 "$PHONE/bright" $RESTORE; "$W/launch" 0 restore q${i}b $BOOT0 "$PHONE/bright" $RESTORE
	jwait "^q${i}b \(rejected\|failed\|done\)" 30; jwait "^q${i}a \(rejected\|failed\)" 30; sleep 0.5
	check '! jr "^q${i}a start" && [ "$(grep -c "^q${i}b start" "$PHONE/journal")" = 1 ] && jr "^q${i}b done restore" && { jonly "^q${i}a failed restore superseded$" || jcancelled q${i}a; }' "racing restores (A2: exactly the newer one starts): $(grep "^q$i" "$PHONE/journal" | tr "\n" "|")"
done
check 'lockfree' "racing restores left the lock held"
# (rehearsal A2) a newer op that meets a lock held briefly (an older op refusing itself) runs
T=a2-brief-lock; setup a2-brief-lock
disp b1 restore; holdlock 2; op restore b1 "$PHONE/bright" $RESTORE; unhold
check 'jr "^b1 done restore $RESTORE$" && ! jr "^b1 rejected" && lockfree' "A2: a newer op gave up on a briefly held lock: $(tr "\n" "|" < "$PHONE/journal")"
# (R17b) rt-op.sh verify: under the lock, refused while anything is dispatched or open, no journal line
T=op-verify; setup op-verify
o=$(opv $RESTORE); r=$?
check '[ $r = 0 ] && grep -qx "state clear" <<< "$o" && grep -qx "gen 1 i0 init $BOOT0" <<< "$o" && grep -qx "recovery $RESTORE" <<< "$o" && grep -qx ok <<< "$o" && [ "$(wc -l < "$PHONE/journal")" = 1 ] && lockfree' "verify on a clear journal (rc $r): $(tr "\n" "|" <<< "$o")"
o=$(opv $IMG); r=$?
check '! grep -q unlocked-recovery-read "$PHONE/events"' "R17b: verify read RECOVERY outside the lock"
check '[ $r = 3 ] && grep -qx mismatch <<< "$o" && grep -qx "recovery $RESTORE" <<< "$o"' "verify of another hash (rc $r): $(tr "\n" "|" <<< "$o")"
disp v1 flash; o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "^refused: the journal is dispatched" <<< "$o" && ! grep -q "^recovery " <<< "$o" && ! grep -qx ok <<< "$o"' "verify beside an open dispatch (rc $r): $(tr "\n" "|" <<< "$o")"
printf 'v1 start flash 4242 %s %s -\n' $BOOT0 $RESTORE >> "$PHONE/journal"; o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "^refused: the journal is dead" <<< "$o" && ! grep -q "^recovery " <<< "$o"' "verify beside a started write (rc $r): $(tr "\n" "|" <<< "$o")"
printf 'v1 done flash %s\n' $RESTORE >> "$PHONE/journal"; o=$(opv $RESTORE); r=$?
check '[ $r = 0 ] && grep -qx "gen 4 v1 done flash $RESTORE" <<< "$o"' "verify after the op ended (rc $r): $(tr "\n" "|" <<< "$o")"
holdlock 60; o=$(opv $RESTORE); r=$?
check '[ $r = 75 ] && grep -qx busy <<< "$o" && ! grep -q "^recovery " <<< "$o" && ! lockfree' "verify without the lock (rc $r): $(tr "\n" "|" <<< "$o")"
unhold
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
check '[ $RC = 0 ] && ! has "already the normal image" && jcancelled cf && ! jr "^cf start" && [ "$(rec)" = $RESTORE ]' "R11 #1: verified beside a dispatched flash (rc $RC), RECOVERY $(rec | cut -c1-8): $(tr "\n" "|" < "$PHONE/journal")"
# ... at the trial's own read-back after its flash: never rebooted into another image
Z3=3333333333333333333333333333333333333333333333333333333333333333
T=r11-race-trial; setup r11-race-trial; echo $Z3 > "$PHONE/racesrc"; echo 2 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; go
check '[ $RC = 1 ] && has "flash failed on the phone: unverified" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && ! grep -q "^rebooted" "$PHONE/events" && jr "^cf done flash $Z3" && [ "$(rec)" = $RESTORE ]' "R11 #1: the trial went on after a competing flash (rc $RC): $(grep -E "reboot|wrote" "$PHONE/events" | tr "\n" " ")"
# ... at the trial's preflight read: refused, nothing flashed
T=r11-race-preflight; setup r11-race-preflight; echo $Z3 > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; go; jwait "^cf \(done\|failed\)" 30
check '[ $RC = 3 ] && has "refused: RECOVERY is not the normal image before the trial (not verified" && lastv armed && ! grep -q "^dispatch flash" "$PHONE/events" && ! grep -q "^dd-flash-wrote $IMG" "$PHONE/events"' "R11 #1: a trial armed beside a competing flash at its preflight, or verified after it (rc $RC): $(grep -E "^dispatch|wrote" "$PHONE/events" | tr "\n" " ")"
# ... with a device read that lies: this side's read between two checks of the same journal
T=r11-gen-liar; setup r11-gen-liar; echo $IMG > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; touch "$PHONE/opsha_lie"
rah --status; jwait "^cf \(done\|failed\)" 30
check '[ $RC = 3 ] && ! has "status: nothing open" && [ "$(rec)" = $IMG ]' "R17b: a status verified around a write (a lying device read, rc $RC)"
# (R18) the competing flash ends honestly (done) while this side waits; the device's later reads lie:
# only the journal generation, which changed around this side's read, stops the verification
T=r18-gen-liar; setup r18-gen-liar; echo $IMG > "$PHONE/racesrc"; echo 1 > "$PHONE/race_read"; echo 3 > "$PHONE/dd_slow"; touch "$PHONE/opsha_lie_after_done"
rah --status; jwait "^cf \(done\|unresolved\)" 30
check '[ $RC = 3 ] && ! has "status: nothing open" && jonly "^cf done flash $IMG" && [ "$(rec)" = $IMG ]' "R18: a status verified across a write that ended between the two checks (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# (R18) a clear journal and a device read that lies: only this side's own read-back stops it
T=r18-own-read; setup r18-own-read; echo $IMG > "$PHONE/RECOVERY"; touch "$PHONE/opsha_lie"
rah --status
check '[ $RC = 3 ] && ! has "status: nothing open" && has "not verified"' "R18: a status verified on the device's word alone (rc $RC)"
# (R18) flock exclusivity in the mock (one of several racing holders wins), as toybox on the phone
for i in 1 2 3; do
	for j in 1 2 3 4 5 6; do ( { "$FLOCK" -x -n 9 && { echo won; sleep 1; }; } 9>>"$PHONE/lk" ) & done > "$PHONE/lk.out"; wait
	check '[ "$(grep -c won "$PHONE/lk.out")" = 1 ]' "flock is not exclusive in the mock"
done
rm -f "$PHONE/lk"
# journal failures in rt-op.sh: nothing is written when an append cannot be synced or read back;
# a done that cannot be journaled leaves the op open (dead), and the PC closes it after review
T=op-nosync; setup op-nosync; echo $IMG > "$PHONE/staged"; disp n1 flash; touch "$PHONE/journal_nosync"
"$W/launch" 0 flash n1 $BOOT0 "$PHONE/staged" $IMG; sleep 3
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && lockfree' "rt-op wrote although its journal sync failed: $(tr "\n" "|" < "$PHONE/journal")"
T=op-notail; setup op-notail; echo $IMG > "$PHONE/staged"; disp n2 flash; touch "$PHONE/op_notail"	# (R18) jput reads its line back with tail
"$W/launch" 0 flash n2 $BOOT0 "$PHONE/staged" $IMG; sleep 3
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "rt-op wrote although its journal read-back failed: $(tr "\n" "|" < "$PHONE/journal")"
# reboot admission: a write and reboot-recovery refused under a requested reboot; reboot-system admitted
T=op-reboot-admission; setup op-reboot-admission
printf 'r dispatched reboot-recovery %s\nr start reboot-recovery 999999 %s - -\nr requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
disp w1 restore; op restore w1 "$PHONE/bright" $RESTORE
check 'jr "^w1 failed restore reboot-pending$" && [ "$(ev dd-restore-start)" = 0 ]' "a write admitted under a requested reboot"
disp w2 reboot-recovery; op reboot-recovery w2
check 'jr "^w2 failed reboot-recovery reboot-pending$"' "a second reboot-recovery admitted"
echo noop > "$PHONE/sys_reboot_mode"; disp w3 reboot-system; op reboot-system w3
check 'jr "^w3 requested reboot-system $BOOT0$" && grep -q "^reboot-cmd system" "$PHONE/events"' "reboot-system not admitted under a requested reboot: $(tr "\n" "|" < "$PHONE/journal")"
# a liveness answer that cannot be had is not "gone"; a dead writer is closed (abandoned)
T=dead-writer; setup dead-writer; printf 'y1 dispatched flash %s\ny1 start flash 999999 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOT0 $BOOT0 >> "$PHONE/journal"; echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 0 ] && jr "^y1 abandoned flash $BOOT0$" && jbefore "^y1 abandoned" " start restore " && [ "$(rec)" = $RESTORE ] && [ "$(opstate | grep "^state ")" = "state clear" ]' "a dead writer not closed and restored (rc $RC)"

# ==== (R18, Sol R12d) S81-S91: reproduced against round 17b first (see the round-18 report) ====
# oexec: exec (opx: see the helpers above)
# S81: init checks under the lock: a delayed init never replaces a journal made meanwhile
T=s81-init-race; setup s81-init-race; rm -f "$PHONE/journal" "$PHONE/journal.init"
holdlock 4
( exec env PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" init late > "$PHONE/late.out" 2>&1 ) & lp=$!
sleep 1; printf 'i9 init %s\ni9r dispatched reboot-system %s\n' $BOOT0 $BOOT0 > "$PHONE/journal"; mkmarker
wait $lp; unhold
check 'grep -q "refused: the journal or its marker exists" "$PHONE/late.out" && [ "$(head -1 "$PHONE/journal")" = "i9 init $BOOT0" ] && jonly "^i9r dispatched"' "S81: a delayed init replaced the journal: $(tr "\n" "|" < "$PHONE/journal") / $(tr "\n" "|" < "$PHONE/late.out")"
# S82: a write that ended without proof leaves the slot unresolved: no flash, no clean status,
# until a restore is done (or a verification reads the original)
T=s82-partial; setup s82-partial; echo $IMG > "$PHONE/staged"; touch "$PHONE/dd_partial"
disp p1 flash; op flash p1 "$PHONE/staged" $IMG; rm -f "$PHONE/dd_partial"
st=$(opstate | grep "^state ")
check 'jonly "^p1 unresolved flash dd$" && [ "$st" = "state unresolved" ] && opstate | grep -q "^slot unresolved p1"' "S82: a partial write left '$st': $(tr "\n" "|" < "$PHONE/journal")"
disp p2 flash; op flash p2 "$PHONE/staged" $IMG
check 'jonly "^p2 failed flash unresolved$" && [ "$(ev dd-flash-start)" = 1 ]' "S82: a flash admitted on an unresolved slot"
rah --status
check '[ $RC = 3 ] && ! has "status: nothing open"' "S82: --status passed an unresolved slot (rc $RC)"
rah
check '[ $RC = 0 ] && [ "$(rec)" = $RESTORE ] && [ "$(opstate | grep "^state ")" = "state clear" ] && jonly " done restore $RESTORE$"' "S82: the restorer did not resolve the slot (rc $RC)"
T=s82-abandoned; setup s82-abandoned
printf 'y1 dispatched flash %s\ny1 start flash 4242 %s %s -\n' $BOOT0 $BOOT0 $IMG >> "$PHONE/journal"
opx abandon y1 $BOOT0 > /dev/null
l0=$(wc -l < "$PHONE/journal"); rah --status; R0=$RC
check '[ $R0 = 3 ] && [ "$(wc -l < "$PHONE/journal")" = $l0 ] && ! has "status: nothing open"' "(R18) --status resolved or passed an unresolved slot (rc $R0)"
o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "^refused: the slot is unresolved" <<< "$o" && [ "$(wc -l < "$PHONE/journal")" = $l0 ] && [ "$(opstate | grep "^state ")" = "state unresolved" ]' "(R18) a verify without an id resolved or touched an unresolved slot (rc $r): $(tr "\n" "|" <<< "$o")"
check 'jonly "^y1 abandoned flash $BOOT0$" && [ "$(opstate | grep "^state ")" = "state unresolved" ]' "S82: an abandoned write left the slot resolved: $(opstate | tr "\n" "|")"
rah
check '[ $RC = 0 ] && has "RECOVERY already the normal image" && jonly " verified $RESTORE $BOOT0$" && [ "$(opstate | grep "^state ")" = "state clear" ] && [ "$(ev dd-restore-start)" = 0 ]' "S82: a verification of the original did not resolve the slot (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# S83: a call killed while its child (a sync) runs: the child keeps the lock; nobody else writes
T=s83-orphan; setup s83-orphan; touch "$PHONE/sync_slow"
( exec env PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" dispatch o1 restore $BOOT0 > /dev/null 2>&1 ) & ap=$!
for i in $(seq 1 100); do grep -q "^sync-slow-start" "$PHONE/events" && break; sleep 0.1; done
kill -KILL $ap; wait $ap 2>/dev/null
"$W/launch" 0 restore o1 $BOOT0 "$PHONE/bright" $RESTORE
jwait "^o1 \(done\|failed\|rejected\)" 40; sleep 0.5
check 'grep -q "^sync-slow-end" "$PHONE/events" && before sync-slow-end dd-restore-start' "S83: a write ran while the killed call's child still held the lock: $(tr "\n" " " < "$PHONE/events")"
# S84: workers refused during a reboot's hold never write the journal; the request stays verified
T=s84-busy-workers; SETUP_HOLD=16 setup s84-busy-workers; echo noop > "$PHONE/sys_reboot_mode"
for i in 1 2 3 4; do disp w$i restore; done
disp r1 reboot-system; "$W/launch" 0 reboot-system r1 $BOOT0; jwait "^r1 requested" 20
for i in 1 2 3 4; do "$W/launch" 0 restore w$i $BOOT0 "$PHONE/bright" $RESTORE; done
sleep 12
check '! jonly " rejected " && [ "$(grep -c "^w[1-4] rejected restore [0-9]* busy$" "$PHONE/rt-diag.log" 2>/dev/null)" = 4 ] && [ "$(opstate | grep "^state ")" = "state reboot-pending" ]' "S84: refused workers wrote into the journal: $(tr "\n" "|" < "$PHONE/journal")"
sleep 6
# S88: the restore source is pinned to the original; every status is checked
T=s88-restore-digest; setup s88-restore-digest; echo $IMG > "$PHONE/staged"
disp r1 restore; op restore r1 "$PHONE/staged" $IMG
check 'jonly "^r1 failed restore not-original$" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "S88: a restore from another image ran: $(tr "\n" "|" < "$PHONE/journal")"
T=s88-sync; setup s88-sync; echo $IMG > "$PHONE/staged"; touch "$PHONE/sync_fail_after_start"
disp f1 flash; op flash f1 "$PHONE/staged" $IMG
check 'jonly "^f1 unresolved flash sync$" && ! jonly "^f1 done"' "S88: a failed sync ignored: $(tr "\n" "|" < "$PHONE/journal")"
T=s88-readback; setup s88-readback; echo $IMG > "$PHONE/staged"; touch "$PHONE/opsha_fail"
disp f1 flash; op flash f1 "$PHONE/staged" $IMG
check 'jonly "^f1 unresolved flash readback-unreadable$" && [ "$(opstate | grep "^state ")" = "state unresolved" ]' "S88: a read-back that failed taken as a clean failure: $(tr "\n" "|" < "$PHONE/journal")"
# S89: an admin call waits for the lock longer than any hold (here a 1 s worker wait, a 40 s hold)
T=s89-admin-wait; SETUP_TAKEWAIT=1 setup s89-admin-wait; echo abcd > "$PHONE/RECOVERY"
holdlock 40; t0=$SECONDS; rah; D=$((SECONDS - t0)); unhold
check '[ $RC = 0 ] && [ "$(rec)" = $RESTORE ] && [ $D -ge 35 ]' "S89: an admin call gave up while the lock was held (rc $RC after $D s)"
# S90: a restore checks its source before it cancels anything (one start line records it)
T=s90-cancel-order; setup s90-cancel-order
disp o1 flash; disp r1 restore; op restore r1 "$PHONE/missing.img" $RESTORE
check 'jonly "^r1 failed restore no-source$" && ! jcancelled o1 && ! jonly "^o1 cancelled" && opstate | grep -q "^item o1 flash dispatched"' "S90: an older dispatch cancelled by a restore that never started: $(tr "\n" "|" < "$PHONE/journal")"
# S91: the boot is read after the lock is taken: a worker that waited across a reboot is stale
T=s91-boot-after-lock; setup s91-boot-after-lock	# (R18b D1/D7) as op-stale-boot
disp s1 restore; holdlock 4; "$W/launch" 0 restore s1 $BOOT0 "$PHONE/bright" $RESTORE; sleep 1.5
echo $BOOTX > "$PHONE/boot"; jwait "^s1 \(done\|failed\|rejected\)" 30; unhold
check 'jr "^s1 rejected restore [0-9]* not-dispatched$" && ! jonly "^s1 \(start\|failed\|done\)" && [ "$(ev dd-restore-start)" = 0 ]' "S91: a worker admitted with the boot read before its lock: $(tr "\n" "|" < "$PHONE/journal"; tr "\n" "|" 2>/dev/null < "$PHONE/rt-diag.log")"
T=s91-boot-after-lock-reboot; setup s91-boot-after-lock-reboot
disp s2 reboot-system; holdlock 4; "$W/launch" 0 reboot-system s2 $BOOT0; sleep 1.5
echo $BOOTX > "$PHONE/boot"; jwait "^s2 \(failed\|rejected\|requested\)" 30; unhold
check 'jonly "^s2 failed reboot-system stale-boot$" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "S91: a reboot worker admitted with the boot read before its lock: $(tr "\n" "|" < "$PHONE/journal"; tr "\n" "|" 2>/dev/null < "$PHONE/rt-diag.log")"

# ---- restore-after-hang.sh --------------------------------------------------------------------
# (rehearsal A2) phone/a2.sh as a mock case: 10 rounds of two restores, a then b, dispatched and
# launched at the same instant: exactly one start each round, b's; the journal clear after each
T=a2-phone-repro; setup a2-phone-repro; ok=0; bad=
for r in 1 2 3 4 5 6 7 8 9 10; do
	disp a$r restore; disp b$r restore
	"$W/launch" 0 restore a$r $BOOT0 "$PHONE/bright" $RESTORE; "$W/launch" 0 restore b$r $BOOT0 "$PHONE/bright" $RESTORE
	jwait "^b$r \(done\|rejected\|failed\)" 40; jwait "^a$r \(failed\|rejected\)" 40
	for i in $(seq 1 150); do lockfree && break; sleep 0.1; done
	if [ "$(grep -c "^[ab]$r start " "$PHONE/journal")" = 1 ] && jr "^b$r start restore" && jr "^b$r done restore $RESTORE" && [ "$(opstate | grep "^state ")" = "state clear" ]; then ok=$((ok + 1)); else bad="$bad $r"; fi
done
check '[ $ok = 10 ]' "A2 (phone/a2.sh): rounds without exactly the newer start:$bad: $(grep -E "^[ab]($(echo $bad | tr " " "|")) " "$PHONE/journal" | tr "\n" "|")"
# (R17b, A2) a worker refused while the lock stays held: the PC sees "rejected" at once (not after
# its op wait) and reacts: a restore is dispatched again, a flash fails clearly, a reboot is refused
T=a2-pc-restore; setup a2-pc-restore; echo abcd > "$PHONE/RECOVERY"; echo restore > "$PHONE/hold_lock"; echo 16 > "$PHONE/hold_secs"
t0=$SECONDS; TOPW=100 rah; D=$((SECONDS - t0))
check '[ $RC = 0 ] && jr "^rahr1_[^ ]* rejected restore [0-9]* busy$" && jr "^rahr1_[^ ]* done restore $RESTORE$" && [ "$(rec)" = $RESTORE ] && [ $D -lt 120 ]' "A2: the restorer did not react to a refused worker (rc $RC, $D s): $(tr "\n" "|" < "$PHONE/journal")"
T=a2-pc-flash; setup a2-pc-flash; echo flash > "$PHONE/hold_lock"; echo 3 > "$PHONE/hold_until_busy"; TOPW=150 go	# (R18b) held until all three were refused
check '[ $RC = 1 ] && has "flash failed on the phone: rejected-busy" && jr " rejected flash [0-9]* busy$" && jr " withdrawn flash " && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ $DUR -lt 150 ]' "A2: a refused flash worker (rc $RC, $DUR s)"
T=a2-pc-reboot; setup a2-pc-reboot; echo reboot-recovery > "$PHONE/hold_lock"; echo 3 > "$PHONE/hold_until_busy"; TOPW=150 go	# (R18b) as a2-pc-flash
check '[ $RC = 4 ] && has "TRIAL FAILED: reboot request refused (rt-op.sh: rejected-busy)" && jr " withdrawn reboot-recovery " && ! grep -q "^reboot-cmd" "$PHONE/events" && [ "$(rec)" = $RESTORE ] && [ $DUR -lt 150 ]' "A2: a refused reboot worker (rc $RC, $DUR s)"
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
JL=("i0 init $BOOT0" "f1 dispatched flash $BOOT0" "f1 start flash 999999 $BOOT0 $IMGP -" "f1 done flash $IMGP" "b1 dispatched reboot-recovery $BOOT0" "b1 start reboot-recovery 999999 $BOOT0 - -" "b1 requested reboot-recovery $BOOT0")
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
# (Sol R11c f, R18) a native Windows child of the capture still running when the capture exits: the
# launcher's job kills it when the launcher exits (the capture's end is the job's end)
T=f-nativechild; setup f-nativechild; echo nativechild > "$PHONE/cap_mode"; go; NCH=$(cat "$PHONE/nativechild.pid")
check '[ $RC = 0 ] && grep -q "^tree job-closed$" "$TD/supervisor.log" && waitfor_gone "$NCH" && lastv ok' "R11c f: the native child outlived the capture's job (rc $RC)"
T=f-nativeends; setup f-nativeends; echo nativeends > "$PHONE/cap_mode"; go
check '[ $RC = 0 ] && ! grep -q "^taskkill" "$PHONE/calls.log"' "R11c f: a native child that ended before the capture failed the trial (rc $RC)"
# ==== (R18b, Sol R13-D / R13-P) ====
# D1: a valid prefix ending at a write's dispatch, then a newer boot: the slot is unresolved, never
# clear; no device-side verify of a changed slot without an id; the restorer restores
T=d1-prefix; setup d1-prefix; printf 'f1 dispatched flash %s\n' $BOOT0 >> "$PHONE/journal"; echo $BOOTX > "$PHONE/boot"; echo $IMG > "$PHONE/RECOVERY"
check '[ "$(opstate | grep "^state ")" = "state unresolved" ]' "D1: an old boot's write dispatch read as clear: $(opstate | tr "\n" "|")"
o=$(VB=$BOOTX opv $IMG); r=$?
check '[ $r = 3 ] && ! grep -qx ok <<< "$o"' "D1: a changed slot verified on the device after a newer boot (rc $r): $(tr "\n" "|" <<< "$o")"
printf 'x1 dispatched reboot-system %s\n' $BOOTX >> "$PHONE/journal"
check 'opstate | grep -q "^slot unresolved f1"' "D1: the old dispatch resolved by a newer boot's line: $(opstate | tr "\n" "|")"
sed -i '$d' "$PHONE/journal"
rah
check '[ $RC = 0 ] && [ "$(rec)" = $RESTORE ] && lastv ok' "D1: the restorer after the prefix (rc $RC)"
# D1: a verification drops RECOVERY's cache before its read (a failed drop refuses)
T=d1-verify-cache; setup d1-verify-cache; touch "$PHONE/flushbufs_fail"; o=$(opv $RESTORE); r=$?
check '[ $r = 3 ] && grep -q "cache could not be dropped" <<< "$o" && ! grep -qx ok <<< "$o"' "D1: a verify read RECOVERY without dropping its cache (rc $r): $(tr "\n" "|" <<< "$o")"
# D1: every append is flushed per file (a failing fsync: nothing journaled as done, nothing launched)
T=d1-fsync; setup d1-fsync; touch "$PHONE/fsync_fail"; o=$(opx dispatch z1 flash $BOOT0)
check '! grep -qx ok <<< "$o" && ! grep -q "^dispatch flash" "$PHONE/events"' "D1: a dispatch accepted although its fsync failed: $(tr "\n" "|" <<< "$o")"
check 'grep -q "fsync .*journal" "$PHONE/fsyncs" 2>/dev/null' "D1: the journal append was not fsynced"
# D1: the slot's read-back comes after its page cache was dropped (blockdev --flushbufs)
T=d1-flushbufs; setup d1-flushbufs; echo $IMG > "$PHONE/staged"; disp f1 flash; op flash f1 "$PHONE/staged" $IMG
check 'jonly "^f1 done flash $IMG" && grep -q "^flushbufs .*RECOVERY" "$PHONE/events" && before dd-flash-end "flushbufs "' "D1: the read-back did not drop the slot's cache first: $(tr "\n" " " < "$PHONE/events")"
T=d1-flushbufs-fail; setup d1-flushbufs-fail; echo $IMG > "$PHONE/staged"; touch "$PHONE/flushbufs_fail"; disp f1 flash; op flash f1 "$PHONE/staged" $IMG
check 'jonly "^f1 unresolved flash " && ! jonly "^f1 done"' "D1: a failed cache drop taken as a valid read-back: $(tr "\n" "|" < "$PHONE/journal")"
# D2: a start record whose newline is lost after its append: no write
T=d2-torn-start; setup d2-torn-start; echo $IMG > "$PHONE/staged"; touch "$PHONE/tear_start"; disp f1 flash; op flash f1 "$PHONE/staged" $IMG
check '[ "$(ev dd-flash-start)" = 0 ]' "D2: the slot written after an unterminated start record: $(tr "\n" " " < "$PHONE/events")"
# D3: the request record visible but its sync failed (no restart command): never "under way"
T=d3-request-sync; setup d3-request-sync; touch "$PHONE/sync_fail_after_requested"; TOPW=6 go
check '[ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && ! prog "reboot-done rc=[04]" && [ $RC = 3 ] && lastv armed' "D3: a reboot taken as under way although its command was never issued (rc $RC): $(grep reboot "$TD/trial-progress.log" | tr "\n" " ")"
killcap
# D3: an unreadable boot during the reboot poll is not a boot change
T=d3-boot-unreadable; setup d3-boot-unreadable; touch "$PHONE/nolaunch_reboot-recovery"
( for i in $(seq 1 600); do grep -q "^dispatch reboot-recovery" "$PHONE/events" && break; sleep 0.1; done; echo garbage > "$PHONE/boot"; sleep 15; echo $BOOT0 > "$PHONE/boot" ) & TOPW=6 go; wait
check '! prog "reboot-done rc=[04]" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "D3: an unreadable boot taken as a reboot (rc $RC): $(grep reboot "$TD/trial-progress.log" | tr "\n" " ")"
killcap
# D4: the lock file replaced while a write holds the lock: a second op never runs beside it
T=d4-lock-replaced; setup d4-lock-replaced; echo 8 > "$PHONE/dd_slow"; disp k1 restore; "$W/launch" 0 restore k1 $BOOT0 "$PHONE/bright" $RESTORE; waitfor "$PHONE/dd_restore_started"
mv "$PHONE/rt-lock" "$PHONE/rt-lock.old"; : > "$PHONE/rt-lock"; disp k2 restore; op restore k2 "$PHONE/bright" $RESTORE
check '! jonly "^k2 \(start\|failed\|done\|unresolved\)" && jr "^k2 rejected restore [0-9]* \(busy\|lock-replaced\)"' "D4: an op ran on a replaced lock file beside a live writer: $(tr "\n" "|" < "$PHONE/journal")"
jwait "^k1 done restore" 30
# D5: a lost launch (never launched): withdrawn under the phone's lock, a definite failure
T=d5-lost-launch; setup d5-lost-launch; touch "$PHONE/nolaunch_flash"; TOPW=6 go
check '[ $RC = 1 ] && jonly " withdrawn flash " && [ "$(ev dd-flash-start)" = 0 ] && lastv ok' "D5: a lost flash launch not withdrawn (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"
# D5: a withdrawal that fails once does not use up the rejection: it is tried again
T=d5-withdraw-retry; setup d5-withdraw-retry; echo flash > "$PHONE/hold_lock"; echo 3 > "$PHONE/hold_until_busy"; touch "$PHONE/withdraw_fail_once"; TOPW=150 go
check '[ $RC = 1 ] && jonly " withdrawn flash " && [ "$(ev dd-flash-start)" = 0 ] && [ $DUR -lt 120 ]' "D5: a failed withdrawal consumed the rejection (rc $RC, $DUR s): $(tr "\n" "|" < "$PHONE/journal")"
# D6: a write that ends unresolved at the first poll is a definite failure, reported at once
T=d6-unresolved; setup d6-unresolved; touch "$PHONE/dd_partial_once"; TOPW=20 go
check '[ $RC = 1 ] && has "flash failed on the phone: unresolved" && [ "$(rec)" = $RESTORE ] && lastv ok' "D6: an unresolved write not reported as such (rc $RC)"
# D8: under "set -e" a failed launch call does not end the client before it polls
T=d8-errexit; setup d8-errexit; echo 1 > "$PHONE/dispatch_rc"
o=$(env $(renv) bash -c 'set -e; A=$RUN_TRIAL_ADB; log() { :; }; . "$0/rt-journal.sh"; b=$(cat "$PHONE/boot"); rtj_dispatch restore d8x_1 "$b" restore /data/local/tmp/bright-recovery.img 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e; echo "returned $?"' "$SRC" 2>&1)
check 'grep -qx "returned 0" <<< "$o" && jonly "^d8x_1 done restore"' "D8: set -e ended the client at a failed launch call: $(tr "\n" "|" <<< "$o" | cut -c1-200)"
# D8: a "failed" record that cannot be journaled is reported (diagnostics), not dropped
T=d8-failed-append; setup d8-failed-append; disp p1 flash; disp p2 restore; touch "$PHONE/sync_fail_on_failed"; echo $IMG > "$PHONE/staged"; op flash p1 "$PHONE/staged" $IMG
check 'jr "^p1 rejected flash [0-9]* journal-failed"' "D8: a lost failed record went unreported: $(cat "$PHONE/rt-diag.log" 2>/dev/null | tr "\n" "|")"
# P1: the owner's child is paused before it checks; the owner ends; another tool tries: refused
T=p1-handover; setup p1-handover
env $(renv) bash "$W/fake-owner.sh" "$SRC" bash -c 'touch "$PHONE/child-started"; sleep 7; log() { :; }; A=/bin/false; . "$0/rt-journal.sh"; rtj_own child && touch "$PHONE/child-owns"; sleep 2' "$SRC" > /dev/null 2>&1 & FO=$!
waitfor "$PHONE/child-started" 300; kill -KILL $FO 2>/dev/null; : > "$PHONE/calls.log"; go; R1=$RC; waitfor "$PHONE/child-owns" 150
check '[ $R1 = 1 ] && has "refused: another tool owns the phone" && ! grep -q "^\[" "$PHONE/calls.log" && [ -e "$PHONE/child-owns" ]' "P1: a second owner while the owner's child still ran (rc $R1; child owns: $([ -e "$PHONE/child-owns" ] && echo yes || echo no))"
# P6: an owner whose keeper has ended (the lock free) dispatches nothing more
T=p6-keeper-lost; setup p6-keeper-lost
o=$(env $(renv) bash -c 'A=$RUN_TRIAL_ADB; log() { :; }; . "$0/rt-journal.sh"; rtj_own p6 || exit 9; kill -KILL "$RTJ_KEEPER"; sleep 0.5; b=$(cat "$PHONE/boot"); rtj_dispatch restore p6x_1 "$b" restore /data/local/tmp/bright-recovery.img 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e; echo "rc $? $RTJ_WHY"' "$SRC" 2>&1)
check 'grep -q "^rc 2 .*no longer holds the PC owner lock" <<< "$o" && ! jonly "^p6x_1 "' "P6: dispatched after the owner lock was lost: $o"
# P2: Lineage's recovery updater enabled: refused before anything is written
T=p2-updater; setup p2-updater; echo true > "$PHONE/recovery_update"; go
check '[ $RC != 0 ] && has "recovery update" && [ "$(ev dd-flash-start)" = 0 ] && ! grep -q "^dispatch flash" "$PHONE/events"' "P2: a trial with the recovery updater enabled (rc $RC)"
echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 3 ] && has "recovery update" && [ "$(ev dd-restore-start)" = 0 ]' "P2: a restore with the recovery updater enabled (rc $RC)"
# (R18c PS5) ... checked before anything is pushed (rt-op.sh not yet on the phone), in every mode
T=ps5-rah-no-push; setup ps5-rah-no-push; echo true > "$PHONE/recovery_update"; rm -f "$PHONE/opsha"; rah
check '[ $RC = 3 ] && has "recovery update" && ! grep -q " push " "$PHONE/calls.log"' "PS5: the restorer pushed before its updater preflight (rc $RC)"
T=ps5-status-no-push; setup ps5-status-no-push; echo true > "$PHONE/recovery_update"; rm -f "$PHONE/opsha"; rah --status
check '[ $RC = 3 ] && has "recovery update" && ! grep -q " push " "$PHONE/calls.log"' "PS5: --status pushed before its updater preflight (rc $RC)"
# P3: a verify call that exits non-zero after a complete success reply is not a verification
T=p3-verify-rc; setup p3-verify-rc; touch "$PHONE/verify_rc42"; rah
check '[ $RC = 3 ] && lastv armed' "P3: verified on a verify call that exited 42 (rc $RC): $(tail -1 "$PHONE/out")"
# P4: a slow transport query (20 s) during the reboot poll: two TERMs stop at once
T=p4-slow-getstate; setup p4-slow-getstate; touch "$PHONE/nolaunch_reboot-recovery"
( for i in $(seq 1 600); do grep -q "^dispatch reboot-recovery" "$PHONE/events" && break; sleep 0.1; done; touch "$PHONE/state_fail" "$PHONE/getstate_slow"; sleep 2; killrt TERM twice; date +%s > "$PHONE/t1" ) & TOPW=60 go; wait	# (R18c PS6) from the signals
check '[ $RC = 3 ] && has "interrupted again (TERM)" && [ $(( $(date +%s) - $(cat "$PHONE/t1") )) -lt 6 ]' "P4: the TERMs waited for a slow get-state ($(( $(date +%s) - $(cat "$PHONE/t1") )) s, rc $RC)"
rm -f "$PHONE/state_fail" "$PHONE/getstate_slow"
# P5: the client of a slow call is ended with its owner (it never acts after the owner's exit)
T=p5-late-client; setup p5-late-client; echo 30 > "$PHONE/late_delay"; echo 60 > "$PHONE/cap_secs"
# the query is slower than the exit but within its own 10 s cap: only ending it on the exit keeps
# it from acting afterwards; the signals come once it is in flight
( jwait " requested reboot-recovery " 100; touch "$PHONE/getstate_slow6"; waitfor "$PHONE/getstate_inflight" 600; killrt TERM twice ) & TGRACE=40 go; wait; rm -f "$PHONE/getstate_slow6"; sleep 10
check '[ -e "$PHONE/getstate_inflight" ] && ! grep -q "^late-client" "$PHONE/events"' "P5: an adb client acted after its owner had exited (in flight: $([ -e "$PHONE/getstate_inflight" ] && echo yes || echo no))"
waitfor "$PHONE/rebooted_flag" 300; waitfor "$PHONE/online" 100; killcap
# P5: the absolute deadline caps a single call
T=p5-deadline; setup p5-deadline
o=$(env $(renv) bash -c 'A=$RUN_TRIAL_ADB; log() { :; }; . "$0/rt-journal.sh"; t0=$SECONDS; RTJ_DEADLINE=$((SECONDS + 1)); rtj_q 20 shell sleep5; echo "rc $? after $((SECONDS - t0))"' "$SRC" 2>&1)
check 'grep -q "^rc [1-9][0-9]* after [0-2]$" <<< "$o"' "P5: a call ran past the absolute deadline: $o"
# P7: a launcher whose pid arrives only during the stop grace (and that ignores its stop file)
T=p7-late-pid; setup p7-late-pid; echo hangwrite > "$PHONE/cap_mode"; echo latepid > "$PHONE/launch_mode"; go; LP=$(cat "$PHONE/capture.pid"); WPID=$(cat "$PHONE/capture.winpid" 2>/dev/null)
check '[ $RC = 5 ] && grep -qx "launcher $WPID job" "$TD/supervisor.log" && grep -q "^taskkill /PID $WPID /F$" "$PHONE/calls.log" && ! kill -0 "$LP" 2>/dev/null && ! grep -q "^survivor" "$TD/supervisor.log"' "P7: a pid reported during the grace was ignored (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
killcap
# P8: run by an owner (the wrapper), run-trial.sh prints no final verdict of its own
T=p8-inner; setup p8-inner
env $(renv) bash "$W/fake-owner.sh" "$SRC" bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && ! grep -q "RECOVERY restored (verified\|RECOVERY MAY BE ARMED:" "$PHONE/out" && has "check before handing back: RECOVERY verified"' "P8: a second verdict from run-trial.sh under its owner (rc $RC): $(tail -1 "$PHONE/out")"
# P8: an error right after the owner lock still ends with the final verdict
T=p8-archive; setup p8-archive; echo old > "$TD/capture.log"
for k in $(seq 0 12); do mkdir -p "$TD/attempt-$(date -d "+$k sec" +%Y%m%d-%H%M%S)"; done; go
check '[ $RC != 0 ] && has "cannot create" && lastv ok' "P8: no final verdict after an archive failure (rc $RC): $(tail -1 "$PHONE/out")"
# P9: the exit status follows the final verdict: a restore that failed once, then succeeded
T=p9-rc; setup p9-rc; touch "$PHONE/bright_bad_once"; go
check '[ $RC = 1 ] && lastv ok' "P9: rc $RC with the final verdict $(tail -1 "$PHONE/out" | cut -c1-80)"

# ---- (R18c, Sol R14-D/R14-P) -----------------------------------------------------------------
opx() { ( PATH=$1 "$BASH_BIN" "$PHONE/rt-op.sh" "${@:2}" ) 2>&1; }	# rt-op.sh with a given PATH, its output
# B1: an init that took the old lock file resumes after the lock file was replaced and a new
# journal (with a write) was created under the new one: it never replaces it
T=b1-init-race; setup b1-init-race; rm -f "$PHONE/journal" "$PHONE/journal.init"; touch "$PHONE/init_pause"
( opx "$W_FBIN:$W_TOOLBIN" init first > "$PHONE/init1.out"; echo $? > "$PHONE/init1.rc" ) &
waitfor "$PHONE/init_paused" 100
mv "$PHONE/rt-lock" "$PHONE/rt-lock.old"
opx "$W_FBIN:$W_TOOLBIN" init second > "$PHONE/init2.out"
opx "$W_FBIN:$W_TOOLBIN" dispatch w1 restore $BOOT0 > /dev/null
op restore w1 "$PHONE/bright" $RESTORE
touch "$PHONE/init_resume"; wait
check '[ "$(cat "$PHONE/init1.rc")" != 0 ] && ! grep -qx ok "$PHONE/init1.out" && [ "$(head -1 "$PHONE/journal")" = "second init $BOOT0" ] && jonly "^w1 done restore " && [ "$(cut -d: -f2 "$PHONE/journal.init")" = "$(stat -c %i "$PHONE/rt-lock")" ] && opstate | grep -q "^state clear$"' "B1: the delayed init replaced the newer journal (rc $(cat "$PHONE/init1.rc"), $(tr "\n" " " < "$PHONE/init1.out")): $(tr "\n" "|" < "$PHONE/journal")"
# B1: a journal that appears while init waits (outside the lock): never replaced; the lock file
# replaced while init holds the old one (no other init): refused, nothing created; replaced at the
# very end of init: reported (not "ok")
T=b1-journal-appears; setup b1-journal-appears; rm -f "$PHONE/journal" "$PHONE/journal.init"; touch "$PHONE/init_pause"
( opx "$W_FBIN:$W_TOOLBIN" init first > "$PHONE/init1.out"; echo $? > "$PHONE/init1.rc" ) &
waitfor "$PHONE/init_paused" 100; echo "x init $BOOT0" > "$PHONE/journal"; touch "$PHONE/init_resume"; wait
check '[ "$(cat "$PHONE/init1.rc")" != 0 ] && [ "$(cat "$PHONE/journal")" = "x init $BOOT0" ] && [ ! -e "$PHONE/journal.init" ]' "B1: init replaced a journal that appeared meanwhile (rc $(cat "$PHONE/init1.rc")): $(tr "\n" "|" < "$PHONE/journal")"
T=b1-lock-replaced; setup b1-lock-replaced; rm -f "$PHONE/journal" "$PHONE/journal.init"; touch "$PHONE/init_pause"
( opx "$W_FBIN:$W_TOOLBIN" init first > "$PHONE/init1.out"; echo $? > "$PHONE/init1.rc" ) &
waitfor "$PHONE/init_paused" 100; mv "$PHONE/rt-lock" "$PHONE/rt-lock.old"; touch "$PHONE/rt-lock"; touch "$PHONE/init_resume"; wait
check '[ "$(cat "$PHONE/init1.rc")" = 3 ] && grep -q "replaced while init held it" "$PHONE/init1.out" && [ ! -e "$PHONE/journal" ] && [ ! -e "$PHONE/journal.init" ]' "B1: init went on under a replaced lock file (rc $(cat "$PHONE/init1.rc")): $(tr "\n" " " < "$PHONE/init1.out")"
T=b1-late-replace; setup b1-late-replace; rm -f "$PHONE/journal" "$PHONE/journal.init"; echo 4 > "$PHONE/init_pause"
( opx "$W_FBIN:$W_TOOLBIN" init first > "$PHONE/init1.out"; echo $? > "$PHONE/init1.rc" ) &
waitfor "$PHONE/init_paused" 100; mv "$PHONE/rt-lock" "$PHONE/rt-lock.old"; touch "$PHONE/rt-lock"; touch "$PHONE/init_resume"; wait
check '[ "$(cat "$PHONE/init1.rc")" = 4 ] && grep -q "replaced during init" "$PHONE/init1.out" && ! grep -qx ok "$PHONE/init1.out"' "B1: init said ok although its lock file was replaced at its end (rc $(cat "$PHONE/init1.rc")): $(tr "\n" " " < "$PHONE/init1.out")"
# B2: a restart command that runs for a while (6 s) before the reboot: "launched" while it runs
T=b2-slow-cmd; setup b2-slow-cmd; echo slowcmd > "$PHONE/reboot_mode"; TOPW=60 go
check '[ $RC = 0 ] && prog "reboot-done rc=4 (launched)" && jr "launched reboot-recovery"' "B2: a running restart command not seen launched (rc $RC): $(grep reboot-done "$TD/trial-progress.log")"
# B2: the restart command missing: refused before "start" (no request, no "launched")
T=b2-reboot-missing; setup b2-reboot-missing; disp r1 reboot-recovery; opx "$W/fbin-norb:$W_TOOLBIN" exec reboot-recovery r1 $BOOT0 > /dev/null
check 'jonly "^r1 failed reboot-recovery no-reboot-cmd$" && ! jonly "^r1 \(start\|requested\) " && ! jr "^r1 launched "' "B2: a missing restart command was requested or reported launched: $(tr "\n" "|" < "$PHONE/journal") $(tr "\n" "|" < "$PHONE/rt-diag.log" 2>/dev/null)"
T=b2-reboot-missing-run; setup b2-reboot-missing-run; touch "$PHONE/rb_missing"; go
check '[ $RC = 4 ] && has "reboot request refused (rt-op.sh: no-reboot-cmd)" && ! prog "reboot-done rc=[04]" && lastv ok' "B2: a trial without a restart command (rc $RC): $(grep -i reboot "$PHONE/out" | tail -2 | tr "\n" " ")"
# B2: the restart command could not be executed (its exec failed): never "launched"; the PC says so
T=b2-exec-fail; setup b2-exec-fail; disp r1 reboot-recovery; opx "$W/fbin-badrb:$W_TOOLBIN" exec reboot-recovery r1 $BOOT0 > /dev/null
check 'jr "^r1 rejected reboot-recovery [0-9]* reboot-cmd-exec$" && ! jr "^r1 launched "' "B2: a failed exec of the restart command reported launched: $(tr "\n" "|" < "$PHONE/rt-diag.log" 2>/dev/null)"
T=b2-exec-fail-run; setup b2-exec-fail-run; touch "$PHONE/rb_badexec"; TOPW=60 go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE" && has "launch failed or helper exited 126/127" && ! prog "reboot-done rc=[04]" && [ $DUR -lt 60 ] && lastv armed' "B2: a failed restart exec taken as under way, or not reported at once (rc $RC, $DUR s): $(grep -i "reboot\|INDETERMINATE" "$PHONE/out" | tail -2 | tr "\n" " ")"
# S1: every device-side read-back of the slot goes through O_DIRECT (past the page cache)
T=s1-direct; setup s1-direct; go
check '[ $RC = 0 ] && grep -q "^dd-read-direct .*/RECOVERY$" "$PHONE/events" && ! grep -q "^dd-read .*/RECOVERY$" "$PHONE/events"' "S1: a read-back of the slot without O_DIRECT: $(grep "^dd-read" "$PHONE/events" | sort | uniq -c | tr "\n" " ")"
# S2: the marker's device number may differ (the device numbers of /data's block device can change
# across boots); the inode and the live fd-vs-path check decide
T=s2-dev-moved; setup s2-dev-moved; echo "lock 4242:$(stat -c %i "$PHONE/rt-lock")" > "$PHONE/journal.init"
opx "$W_FBIN:$W_TOOLBIN" dispatch w1 restore $BOOT0 > "$PHONE/d.out"
check 'grep -qx ok "$PHONE/d.out" && opstate | grep -q "^state dispatched$"' "S2: a marker from another device number refused: $(tr "\n" " " < "$PHONE/d.out")"
T=s2-ino-differs; setup s2-ino-differs; echo "lock $(stat -c %d "$PHONE/rt-lock"):999999999" > "$PHONE/journal.init"
opx "$W_FBIN:$W_TOOLBIN" dispatch w1 restore $BOOT0 > "$PHONE/d.out"
check 'grep -q "manual repair" "$PHONE/d.out" && ! jonly "^w1 "' "S2: a marker that records another inode accepted: $(tr "\n" " " < "$PHONE/d.out")"
# PB1: an old owner whose keeper was killed is not the owner once another tool holds the lock
# (the lock record holds the new owner's token); a probe error is not ownership either
T=pb1-replaced; setup pb1-replaced
RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" bash -c '. "$1/rt-journal.sh"; log() { :; }
	rtj_own old || exit 10; kill -KILL "$RTJ_KEEPER"
	env -u RT_OWNER_TOKEN bash -c ". \"\$1/rt-journal.sh\"; rtj_own new || exit 10; : > \"\$2/new.ready\"; for i in \$(seq 1 100); do [ -e \"\$2/new.done\" ] && break; sleep 0.1; done" _ "$1" "$2" &
	for i in $(seq 1 100); do [ -e "$2/new.ready" ] && break; sleep 0.1; done
	rtj_owner_ok; echo $? > "$2/old.rc"; : > "$2/new.done"; wait' _ "$SRC" "$PHONE" > /dev/null 2>&1
check '[ -s "$PHONE/old.rc" ] && [ "$(cat "$PHONE/old.rc")" != 0 ]' "PB1: the old owner still acts under the new owner's keeper (rc $(cat "$PHONE/old.rc" 2>/dev/null))"
T=pb1-probe-error; setup pb1-probe-error
RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" bash -c '. "$1/rt-journal.sh"; log() { :; }
	rtj_own old || exit 10; mv "$RTJ_OWNER_LOCK" "$RTJ_OWNER_LOCK.moved"; mkdir "$RTJ_OWNER_LOCK"
	rtj_owner_ok; echo $? > "$2/old.rc"; rtj_own inherited; echo $? > "$2/inherit.rc"' _ "$SRC" "$PHONE" > /dev/null 2>&1
check '[ "$(cat "$PHONE/old.rc")" = 1 ] && [ "$(cat "$PHONE/inherit.rc")" = 1 ]' "PB1: a failing lock probe taken as ownership"
# PB2: a TERM while the owner lock is being taken (after its keeper holds it): one final verdict
cat > "$W/own-gate" <<'EOF'
_og() { [ -e "$PHONE/own.gated" ] && return 0; : > "$PHONE/own.gated"; : > "$PHONE/own.inflight"; local sp; sleep 6 & sp=$!; while kill -0 $sp 2>/dev/null; do wait $sp; done; return 0; }	# the signals are handled meanwhile (main shell)
read() { [[ ${FUNCNAME[1]:-} == rtj_own && ${BASH_SOURCE[1]:-} == */rt-journal.sh ]] && _og; builtin read "$@"; }
printf() { [[ " $* " == *" run-trial-"* && ${BASH_SOURCE[1]:-} == */rt-journal.sh ]] && _og; builtin printf "$@"; }
cat() { [[ "$*" == *.owner && ${BASH_SOURCE[1]:-} == */rt-journal.sh && ${FUNCNAME[1]:-} == rtj_own ]] && _og; command cat "$@"; }
EOF
T=pb2-term-during-own; setup pb2-term-during-own; GOENV="BASH_ENV=$W/own-gate" go_sig TERM "$PHONE/own.inflight"
check '[ $RC = 143 ] && [ "$(nverdicts)" = 1 ] && lastv ok && [ "$(ev dd-flash-start)" = 0 ]' "PB2: a TERM during the owner step gave $(nverdicts) verdicts (rc $RC): $(tail -2 "$PHONE/out" | tr "\n" " ")"
# PB2: a second TERM right after the final verdict was printed changes neither the verdict nor the rc
cat > "$W/verdict-gate" <<'EOF'
cat() { if [[ "${1:-}" == */verdict && ! -e "$PHONE/printed" ]]; then command cat "$@"; : > "$PHONE/printed"; local i; for ((i = 0; i < 100; i++)); do [ -e "$PHONE/exitcat" ] && break; command sleep 0.1; done; return 0; fi; command cat "$@"; }
EOF
T=pb2-after-verdict; setup pb2-after-verdict; touch "$PHONE/getprop_slow"
env --default-signal=INT,TERM,HUP $(renv) BASH_ENV="$W/verdict-gate" bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/getprop_inflight" 600; kill -TERM $RP; waitfor "$PHONE/printed" 600; kill -TERM $RP; sleep 1; touch "$PHONE/exitcat"; wait $RP; RC=$?
check '[ $RC = 143 ] && [ "$(nverdicts)" = 1 ] && lastv ok && ! has "interrupted again"' "PB2: a TERM after the verdict was printed added a verdict or changed the rc (rc $RC, $(nverdicts) verdicts): $(tail -2 "$PHONE/out" | tr "\n" " ")"
# PB2: the restorer too: a TERM while it takes the owner lock: one final verdict (exit 3: interrupted)
T=pb2-rah-term-during-own; setup pb2-rah-term-during-own
env PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RAH_POLL=1 RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=20 RTJ_OPWAIT=20 RTJ_POLL=0.5 BASH_ENV="$W/own-gate" env --default-signal=INT,TERM,HUP bash "$RAH" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/own.inflight" 600; kill -TERM $RP; wait $RP; RC=$?
check '[ -e "$PHONE/own.inflight" ] && [ $RC = 3 ] && [ "$(nverdicts)" = 1 ] && lastv ok' "PB2: a TERM during the restorer's owner step gave $(nverdicts) verdicts (rc $RC): $(tail -2 "$PHONE/out" | tr "
" " ")"
# PS1: a transport client that ignores TERM: the deadline covers TERM, grace and KILL, and an
# exit ends and reaps the call in flight (it never acts afterwards)
printf '#!/bin/bash\ntrap "" TERM\necho $$ > "$PHONE/tp.pid"\n: > "$PHONE/tp.started"\nsleep 4\n: > "$PHONE/tp.acted"\nsleep 6\n' > "$W/tp-transport"; chmod +x "$W/tp-transport"
T=ps1-deadline; setup ps1-deadline
PHONE=$PHONE A="$W/tp-transport" bash -c '. "$1/rt-journal.sh"; log() { :; }; s=$SECONDS; RTJ_DEADLINE=$((SECONDS + 3)); rtj_adb 20 shell x; echo "$? $((SECONDS - s))" > "$PHONE/tp.rc"' _ "$SRC" > /dev/null 2>&1
sleep 3
check '[ -e "$PHONE/tp.started" ] && [ "$(cut -d" " -f2 "$PHONE/tp.rc")" -le 4 ] && [ ! -e "$PHONE/tp.acted" ]' "PS1: a call ran past its deadline or acted after it ($(cat "$PHONE/tp.rc" 2>/dev/null))"
T=ps1-kill; setup ps1-kill
( PHONE=$PHONE A="$W/tp-transport" exec bash -c '. "$1/rt-journal.sh"; log() { :; }; trap "rtj_kill_adb; exit 3" TERM; rtj_adb 20 shell x' _ "$SRC" ) > /dev/null 2>&1 & TP=$!
waitfor "$PHONE/tp.started" 100; kill -TERM $TP; wait $TP; TPALIVE=$(kill -0 "$(cat "$PHONE/tp.pid")" 2>/dev/null && echo yes || echo no); sleep 5
check '[ -e "$PHONE/tp.started" ] && [ "$TPALIVE" = no ] && [ ! -e "$PHONE/tp.acted" ]' "PS1: the transport outlived its caller (alive at its return: $TPALIVE) or acted afterwards"
T=ps1-rah-exit; setup ps1-rah-exit; touch "$PHONE/getstate_slow6"
env PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RAH_POLL=1 RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=20 RTJ_OPWAIT=20 RTJ_POLL=0.5 env --default-signal=INT,TERM,HUP bash "$RAH" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/getstate_inflight" 300; rm -f "$PHONE/getstate_slow6"; kill -TERM $RP; wait $RP; RC=$?; sleep 7
check '! grep -q "^late-client" "$PHONE/events" && [ "$(nverdicts)" = 1 ]' "PS1: the restorer's exit left its transport call running (rc $RC, $(nverdicts) verdicts)"
# PS2: neither the transport nor the capture launcher holds the owner's keeper pipe
check '! grep -q "holds-fd7" "$W/normal/events" "$W/s1-direct/events"' "PS2: a helper holds the owner's pipe: $(grep -h "holds-fd7" "$W/normal/events" "$W/s1-direct/events" | head -2 | tr "\n" " ")"
# PS3: a launcher stalled before its first report is stopped through the Windows pid read at its
# spawn; a reported pid that differs from it, or a Windows pid that became unreadable: no taskkill
T=ps3-stall; setup ps3-stall; echo hangwrite > "$PHONE/cap_mode"; echo stall > "$PHONE/launch_mode"; go; WPID=$(cat "$PHONE/capture.winpid" 2>/dev/null)
check '[ $RC = 5 ] && grep -q "^taskkill /PID $WPID /F$" "$PHONE/calls.log" && grep -q "^stopped tree unknown$" "$TD/supervisor.log" && ! grep -q "^survivor" "$TD/supervisor.log" && capdead' "PS3: a launcher stalled before its report survived the stop (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
killcap
T=ps3-wrongpid; setup ps3-wrongpid; echo hangwrite > "$PHONE/cap_mode"; echo wrongpid > "$PHONE/launch_mode"; go
check '[ $RC = 5 ] && ! grep -q "^taskkill" "$PHONE/calls.log" && grep -q "^survivor" "$TD/supervisor.log"' "PS3: a taskkill on a reported pid that is not the launcher's (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
killcap
if [ -n "$PROCROOT" ]; then	# a /proc entry cannot be made unreadable on Cygwin itself
	T=ps3-winpid-vanish; setup ps3-winpid-vanish; echo hangwrite > "$PHONE/cap_mode"; echo winpidvanish > "$PHONE/launch_mode"; go
	check '[ $RC = 5 ] && ! grep -q "^taskkill" "$PHONE/calls.log" && grep -q "^survivor" "$TD/supervisor.log"' "PS3: a taskkill although the launcher's Windows pid became unreadable (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
	killcap
fi
T=rah-already; setup rah-already; rah
check '[ $RC = 0 ] && has "RECOVERY already the normal image ($RESTORE)" && [ "$(ev dd-restore-start)" = 0 ] && pinned && pinned_s && lastv ok' "already normal (rc $RC)"
check '! grep -q "^\[..:..:..\] BOOT " "$PHONE/out"' "S75: an extra unchecked hash after the verified result"
T=rah-restore; setup rah-restore; echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 0 ] && has "RECOVERY restored ($RESTORE)" && [ "$(rec)" = $RESTORE ] && jr " done restore $RESTORE" && pinned_s && lastv ok' "restore (rc $RC)"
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
check '[ $R1 = 0 ] && { jcancelled f9 || jr "^f9 failed flash superseded$"; } && ! jr "^f9 start" && [ "$(rec)" = $RESTORE ] && [ "$(ev dd-flash-start)" = 0 ]' "B1: a late flash after the restorer (rc $R1): $(tr "\n" "|" < "$PHONE/journal")"
T=rah-pending; setup rah-pending; echo $IMG > "$PHONE/RECOVERY"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s - -\nx1 requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "reboot x1 requested on this boot" && [ "$(ev dd-restore-start)" = 0 ]' "a reboot requested on this boot (rc $RC)"
rah --accept-unfinished x1
check '[ $RC = 3 ] && has "it cannot be accepted, only a new boot ends it: restore-after-hang.sh --reboot-first x1" && [ "$(ev dd-restore-start)" = 0 ]' "B2: --accept-unfinished overrides a requested reboot (rc $RC)"
rah --reboot-first wrong
check '[ $RC = 3 ] && has "does not name a reboot requested on this boot" && ! grep -q "^reboot-cmd" "$PHONE/events"' "--reboot-first with a wrong id (rc $RC)"
rah --reboot-first x1
check '[ $RC = 0 ] && has "new boot .* (was $BOOT0)" && before "rebooted system" dd-restore-start && [ "$(rec)" = $RESTORE ] && jr "^x1 confirmed reboot-recovery " && jr " requested reboot-system $BOOT0" && jr " confirmed reboot-system "' "--reboot-first (rc $RC): $(tr "\n" " " < "$PHONE/events")"
T=rah-reboot-ignored; setup rah-reboot-ignored; echo $IMG > "$PHONE/RECOVERY"; echo noop > "$PHONE/sys_reboot_mode"
printf 'x1 dispatched reboot-recovery %s\nx1 start reboot-recovery 999999 %s - -\nx1 requested reboot-recovery %s\n' $BOOT0 $BOOT0 $BOOT0 >> "$PHONE/journal"
RWAIT=4 rah --reboot-first x1
check '[ $RC = 3 ] && has "no new boot within 15 min after the normal reboot" && [ "$(ev dd-restore-start)" = 0 ] && [ "$(rec)" = $IMG ]' "a normal reboot that did not happen (rc $RC)"
T=rah-unfinished; setup rah-unfinished; echo abcd > "$PHONE/RECOVERY"; printf 'i0 init %s\nx2 dispatched flash %s\nx2 start flash 999999 %s 1111111111111111111111111111111111111111111111111111111111111111 -\n' $BOOTX $BOOTX $BOOTX > "$PHONE/journal"; rah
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
# ---- (R18 A, S101) one owner per phone on the PC ---------------------------------------------
T=s101-owner; setup s101-owner; holdowner 60; go
check '[ $RC = 1 ] && has "refused: another tool owns the phone on this PC" && ! grep -q "^\[" "$PHONE/calls.log"' "S101: a second controller touched the phone (rc $RC): $(head -3 "$PHONE/calls.log" | tr "\n" " ")"
echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 3 ] && has "refused: another tool owns the phone on this PC" && ! grep -q "^\[" "$PHONE/calls.log" && [ "$(rec)" = abcd ]' "S101: the restorer ran beside the owner (rc $RC)"
unhold; echo $RESTORE > "$PHONE/RECOVERY"; go
check '[ $RC = 0 ] && lastv ok' "the owner lock not free once its holder ended (rc $RC)"
# the ownership is inherited only with the owner's token, while the owner's keeper holds the lock,
# by a process its owner started (fake-owner.sh stands in for the wrapper: it takes the ownership
# and runs the given command as its child)
T=s101-token; setup s101-token
env $(renv) bash "$W/fake-owner.sh" "$SRC" bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && has "check before handing back: RECOVERY verified"' "S101: the ownership not inherited by the owner's child (rc $RC): $(tail -2 "$PHONE/out" | tr "\n" " ")"
ownerfree; : > "$PHONE/calls.log"
env $(renv) bash "$W/fake-owner.sh" "$SRC" env RT_OWNER_TOKEN=other-tok bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 1 ] && has "refused: another tool owns the phone" && ! grep -q "^\[" "$PHONE/calls.log"' "S101: a foreign token accepted (rc $RC)"
ownerfree; : > "$PHONE/calls.log"
env $(renv) bash "$W/fake-owner.sh" "$SRC" bash -c 'echo $$ > "$PHONE/sleeper.pid"; exec sleep 20' > /dev/null 2>&1 & FO=$!
for i in $(seq 1 50); do [ -s "$PHONE/pc-owner.lock.owner" ] && ! ownerfree 2>/dev/null && break; sleep 0.1; done
env $(renv) RT_OWNER_TOKEN="$(cat "$PHONE/pc-owner.lock.owner")" bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
kill $FO "$(cat "$PHONE/sleeper.pid" 2>/dev/null)" 2>/dev/null; wait $FO 2>/dev/null
check '[ $RC = 1 ] && has "refused: another tool owns the phone" && ! grep -q "^\[" "$PHONE/calls.log"' "S101: the owner's token accepted from a process the owner did not start (rc $RC)"
ownerfree; : > "$PHONE/calls.log"
env $(renv) RT_OWNER_TOKEN="$(cat "$PHONE/pc-owner.lock.owner")" bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 1 ] && has "refused: another tool owns the phone" && ! grep -q "^\[" "$PHONE/calls.log"' "S101: a stale token accepted after its owner ended (rc $RC)"
ownerfree; : > "$PHONE/calls.log"
env $(renv) FAKE_KILL_KEEPER=1 bash "$W/fake-owner.sh" "$SRC" bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 1 ] && has "refused: another tool owns the phone" && ! grep -q "^\[" "$PHONE/calls.log"' "S101: the ownership inherited while nobody held the lock (rc $RC)"
# the owner's child keeps the ownership after the owner itself is gone (killed): nobody else can start
env $(renv) bash "$W/fake-owner.sh" "$SRC" bash -c 'log() { :; }; A=/bin/false; . "$0/rt-journal.sh"; rtj_own child && touch "$PHONE/child-owns" && sleep 15; touch "$PHONE/child-done"' "$SRC" > /dev/null 2>&1 & FO=$!
waitfor "$PHONE/child-owns" 100; kill -KILL $FO 2>/dev/null; wait $FO 2>/dev/null; sleep 1.5; : > "$PHONE/calls.log"
rah; R1=$RC
check '[ $R1 = 3 ] && has "refused: another tool owns the phone" && ! grep -q "^\[" "$PHONE/calls.log"' "S101: the lock released while the owner's child still ran (rc $R1)"
waitfor "$PHONE/child-done" 300; check 'ownerfree' "S101: the lock not released after the owner and its child ended"
# S101: a competing flash dispatched during the staged-image cleanup: the final verdict, taken
# after every cleanup, does not verify it
T=s101-race-cleanup; setup s101-race-cleanup; R4=4444444444444444444444444444444444444444444444444444444444444444
echo $R4 > "$PHONE/racesrc"; touch "$PHONE/race_on_cleanup"; go
check '[ $RC = 3 ] && grep -q "^cf done flash $R4" "$PHONE/journal" && ! has "RECOVERY restored (verified" && lastv armed' "S101: verified although a competing flash ran in the cleanup (rc $RC): $(tail -2 "$PHONE/out" | tr "\n" " ")"

# ---- (R18d) regression schedules ---------------------------------------------------------------
T=r18d-delayed-launch; SETUP_HOLD=12 setup r18d-delayed-launch; touch "$PHONE/rb_badexec" "$PHONE/watch_final_verify"
# Suspend the background child before exec. Leave it there until after the host's reboot deadline.
sed 's#"$RB" recovery \&#( : > "$PHONE/preexec"; while [ ! -e "$PHONE/resume-exec" ]; do sleep 0.1; done; exec "$RB" recovery ) \&#' \
	"$PHONE/rt-op.sh" > "$PHONE/gated.sh"
mv "$PHONE/gated.sh" "$PHONE/rt-op.sh"
( for i in $(seq 1 300); do has "TRIAL INDETERMINATE" && break; sleep 0.1; done; touch "$PHONE/resume-exec" ) & gate=$!
TGRACE=4 TOPW=16 go
wait "$gate"
check '[ -e "$PHONE/preexec" ] && jr " launched reboot-recovery " && prog "reboot-done rc=4 (launched)" && [ $RC = 3 ] && [ "$(cat "$PHONE/boot")" = "$BOOT0" ] && has "TRIAL INDETERMINATE" && lastv armed && [ "$(nrestore)" = 0 ]' "D-B1: an unconfirmed launch was not reported and fenced as indeterminate (rc $RC)"

check '[ "$(ev fenced-after-reboot-wait)" -ge 1 ]' "18e: no fenced verification after the reboot wait ended"

T=r18d-helper-127; setup r18d-helper-127
echo exit127 > "$PHONE/reboot_mode"; TOPW=20 go
check '[ "$(ev "reboot-cmd recovery")" = 1 ] && [ $RC = 3 ] && prog "reboot-done rc=3" && has "launch failed or helper exited 126/127" && lastv armed && [ "$(nrestore)" = 0 ]' "D-S1: a helper that ran and exited 127 was reported as a definite exec failure (rc $RC)"

T=r18d-marker-format; setup r18d-marker-format
ino=$(stat -c %i "$PHONE/rt-lock")
for bad in "$ino" "1:2:$ino" "bad:$ino" ":$ino" "1:$ino " $'1:'"$ino"$'\nextra' $'1:'"$ino"$'\n'; do
	printf 'lock %s\n' "$bad" > "$PHONE/journal.init"
	o=$(opv "$RESTORE"); r=$?
	check '[ $r = 3 ] && grep -q "^refused:" <<< "$o"' "D-S2: malformed marker accepted: $bad"
done
printf 'lock 1:%s' "$ino" > "$PHONE/journal.init"
o=$(opv "$RESTORE"); r=$?
check '[ $r = 3 ] && grep -q "^refused:" <<< "$o"' "D-S2: marker without the final newline accepted"

T=r18d-durability; setup r18d-durability
check 'grep -q "nothing is proven durable" "$SRC/rt-op.sh" && ! grep -q "^# durable before" "$SRC/rt-op.sh"' "D-S3: the header still promises durability before the slot write"

check 'grep -q "^# The dispatched and start records are read back before the slot write\\.$" "$SRC/rt-op.sh"' "18e: the header should scope the pre-write read-back to dispatched and start"

T=r18d-init-write; setup r18d-init-write; rm -f "$PHONE/journal" "$PHONE/journal.init"
o=$(printf() { [ "${2:-}" = "broken init $BOOT0" ] && return 1; builtin printf "$@"; }; export BOOT0; export -f printf
	PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" init broken); r=$?
check '[ $r = 4 ] && grep -q "journal could not be written" <<< "$o" && [ -f "$PHONE/journal" ] && [ ! -s "$PHONE/journal" ] && [ ! -e "$PHONE/journal.init" ] && opstate | grep -q "^error the journal has no init marker$"' "D-NIT: the init write failure was misreported or its lone journal was accepted (rc $r): $o"

# The journal is already exclusive when a competing marker appears during its flush.
setup r18d-init-marker-race; rm -f "$PHONE/journal" "$PHONE/journal.init"
o=$(fsync() {
		[ "$1" != "$PHONE/journal" ] || printf '%s\n' 'competing marker' > "$PHONE/journal.init"
	}; export -f fsync
	PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" init marker); r=$?
check '[ $r = 4 ] && grep -q "the marker appeared meanwhile" <<< "$o" && [ "$(cat "$PHONE/journal.init")" = "competing marker" ]' "init replaced a marker that appeared during the journal flush (rc $r): $o"

T=r18d-owner-unpublished; setup r18d-owner-unpublished
(
	. "$SRC/rt-journal.sh"; RTJ_OWNER_LOCK=$PHONE/pc-owner.lock; unset RT_OWNER_TOKEN
	rtj_own old || exit 10
	kill -KILL "$RTJ_KEEPER"; wait "$RTJ_KEEPER" 2>/dev/null
	# A replacement has the main lock but has not published a token. The old token is still on disk.
	holdowner 20 || exit 11
	rtj_owner_ok; echo $? > "$PHONE/old.rc"
	( unset RTJ_OWNED; rtj_own inherited; echo $? > "$PHONE/inherit.rc" )
	kill "$HOLDER"; wait "$HOLDER" 2>/dev/null
) > /dev/null 2>&1
check '[ "$(cat "$PHONE/old.rc")" = 1 ]' "PB1: stale owner accepted before replacement token publication"
check '[ "$(cat "$PHONE/inherit.rc")" = 1 ]' "PB1: stale inherited owner accepted before replacement token publication"

T=r18e-owner-token-race; setup r18e-owner-token-race
(
	export TMPDIR="$PHONE"
	. "$SRC/rt-journal.sh"; RTJ_OWNER_LOCK=$PHONE/pc-owner.lock; unset RT_OWNER_TOKEN
	rtj_own old || exit 10
	# Wait for the old token to be sampled, then replace the keeper and publish a new token.
	exec 8> >(exec 7>&-; waitfor "$PHONE/token-sampled" 300 || exit 11
		kill -KILL "$RTJ_KEEPER" || exit 12
		for ((i = 0; i < 300; i++)); do
			perl -e "$_RTJ_KEEPER" "$RTJ_OWNER_LOCK" "$PHONE/replacement-held" replacement && exit 0
			sleep 0.05
		done)
	# Keep the old keeper's pipe open in this caller, as during loss of the lock.
	replacement=$!
	cat() {
		local token
		if [ "$1" = "$RTJ_OWNER_LOCK.owner" ] && [ ! -e "$PHONE/token-sampled" ]; then
			token=$(command cat "$@") || return
			[ "$token" = "$RT_OWNER_TOKEN" ] || return 1
			: > "$PHONE/token-sampled"
			waitfor "$PHONE/replacement-held" 300 || return 1
			printf '%s\n' "$token"
		else
			command cat "$@"
		fi
	}
	if rtj_owner_ok; then echo 0; else echo 1; fi > "$PHONE/race.rc"
	exec 8>&-
	wait "$replacement"
	wait "$RTJ_KEEPER" 2>/dev/null
	rtj_cleanup
) > /dev/null 2>&1
check '[ -s "$PHONE/replacement-held" ] && [ "$(cat "$PHONE/pc-owner.lock.owner")" = replacement ] && [ "$(cat "$PHONE/race.rc")" = 1 ]' "18e: the stale owner passed after a replacement published its token (rc $(cat "$PHONE/race.rc" 2>/dev/null))"

T=r18d-owner-ioerror; setup r18d-owner-ioerror
cat > "$PHONE/FlockFail.pm" <<'EOF'
package FlockFail;
use Errno qw(EIO);
BEGIN { *CORE::GLOBAL::flock = sub { $! = EIO; return 0; }; }
1;
EOF
(
	. "$SRC/rt-journal.sh"; RTJ_OWNER_LOCK=$PHONE/pc-owner.lock; unset RT_OWNER_TOKEN
	rtj_own old || exit 10
	export PERL5LIB=$PHONE PERL5OPT=-MFlockFail
	_rtj_lockprobe; echo $? > "$PHONE/probe.rc"
	rtj_owner_ok; echo $? > "$PHONE/old.rc"
	( unset RTJ_OWNED; rtj_own inherited; echo $? > "$PHONE/inherit.rc" )
)
check '[ "$(cat "$PHONE/probe.rc")" = 2 ] && [ "$(cat "$PHONE/old.rc")" = 1 ] && [ "$(cat "$PHONE/inherit.rc")" = 1 ]' "PB1: EIO was treated as lock contention"

T=r18d-rah-contended-term; setup r18d-rah-contended-term
cat > "$PHONE/contention-gate" <<'EOF'
set -T
trap 'if [[ $BASH_COMMAND == "rtj_own restore-after-hang" ]]; then : > "$PHONE/acquiring"; fi' DEBUG
EOF
holdowner 30
env $(renv) RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" BASH_ENV="$PHONE/contention-gate" \
	env --default-signal=INT,TERM,HUP bash "$RAH" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/acquiring" 100; kill -TERM "$RP"
for i in $(seq 1 50); do has "during the owner step" && break; sleep 0.05; done
kill -TERM "$RP"; wait "$RP"; RC=$?
check '[ $RC = 3 ] && kill -0 "$HOLDER" && has "not started: another owner" && ! has "RECOVERY MAY BE ARMED:" && [ ! -s "$PHONE/calls.log" ]' "PB2: contended restorer printed a slot verdict (rc $RC)"
kill "$HOLDER"; wait "$HOLDER" 2>/dev/null

T=r18d-cancel-reentry; setup r18d-cancel-reentry
cat > "$PHONE/transport" <<'EOF'
#!/bin/bash
[ "${3:-}" = get-state ] || exit 1
trap ': > "$PHONE/term-seen"' TERM
echo $$ > "$PHONE/client.pid"
while [ ! -e "$PHONE/act" ]; do sleep 0.05 & wait $!; done
: > "$PHONE/acted"
EOF
chmod +x "$PHONE/transport"
env $(renv) RAH_ADB="$PHONE/transport" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" \
	env --default-signal=INT,TERM,HUP bash "$RAH" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/client.pid" 100; kill -TERM "$RP"
waitfor "$PHONE/term-seen" 100; kill -TERM "$RP"; wait "$RP"; RC=$?
client=$(cat "$PHONE/client.pid")
alive=0; kill -0 "$client" 2>/dev/null && alive=1
touch "$PHONE/act"; sleep 0.3
check '[ -e "$PHONE/term-seen" ] && [ $RC = 3 ] && [ "$alive" = 0 ] && [ ! -e "$PHONE/acted" ]' "PS1: second TERM let the transport outlive the restorer (rc $RC, client alive $alive)"

T=r18d-deadline-fraction; setup r18d-deadline-fraction
cat > "$PHONE/transport" <<'EOF'
#!/bin/bash
trap '' TERM
: > "$PHONE/started"
sleep 2.65
: > "$PHONE/acted"
sleep 1
EOF
chmod +x "$PHONE/transport"
(
	. "$SRC/rt-journal.sh"; A=$PHONE/transport
	while :; do us=${EPOCHREALTIME#*.}; ((10#$us >= 700000 && 10#$us <= 850000)) && break; sleep 0.03; done
	RTJ_DEADLINE=$((SECONDS + 3))
	rtj_adb 20 shell x
)
check '[ -e "$PHONE/started" ] && [ ! -e "$PHONE/acted" ]' "PS1: a transport call acted after the whole-second deadline"

T=r18d-winpid-late; setup r18d-winpid-late; echo hangwrite > "$PHONE/cap_mode"; echo ignorestop > "$PHONE/launch_mode"
cat > "$PHONE/winpid-gate" <<'EOF'
cat() { if [[ "${FUNCNAME[1]:-}" = spawnwin && "${1:-}" = */winpid && ! -e "$CAPSTOPF" ]]; then return 1; fi; command cat "$@"; }
EOF
GOENV="BASH_ENV=$PHONE/winpid-gate" go
check '[ $RC = 5 ] && ! grep -q "^winpid " "$TD/supervisor.log" && ! grep -q "^taskkill" "$PHONE/calls.log" && grep -q "^survivor " "$TD/supervisor.log"' "PS3: stop-time Windows pid was used as its own start-time sample (rc $RC): $(tr "\n" "|" < "$TD/supervisor.log")"
killcap

T=r18d-updater-journal; setup r18d-updater-journal
disp stale flash "$BOOT0"; echo "$BOOTX" > "$PHONE/boot"; echo true > "$PHONE/recovery_update"
cp "$PHONE/journal" "$PHONE/before"
rah
check '[ $RC = 3 ] && has "refused: Lineage.*recovery update" && cmp -s "$PHONE/before" "$PHONE/journal" && ! grep -Eq "rt-op.sh (verify|dispatch|init|exec)| push |rm -f" "$PHONE/calls.log"' "PS5: an updater preflight refusal wrote to the journal or device"

fi	# RT_PANIC_ONLY

# ---- (panic r8) PANIC MODE: run-trial.sh --panic-step, rt-op.sh's slot check and E7 boundary -------
# (fix1) rt-op.sh on the mock phone with its normal PATH (the non-panic section redefines opx)
opp() { PATH=$W_FBIN:$W_TOOLBIN "$BASH_BIN" "$PHONE/rt-op.sh" "$@" 2>/dev/null; }
# The pack is the test's recovery.img with a manifest for the step; the phone's BOOT holds the daily
# image DBOOT (a small file's digest, so that daily-boot.tar can carry it); gekko's check is a fake
# ssh; the ledger, the rollback directory and the confirmations are the test's. (fix1) Also: rt-op.sh
# bootsha (no lock, its own budget) at every BOOT check, the series gate and the verdict record,
# the 4.9 return polled during the capture, the A10.4 step at the deadline, whole E2/E7 transfers,
# and restore-after-hang.sh --status --panic (the row 1a closure); legacy-noslot proves that a run
# without --panic-step does none of it.
NONCE=0123456789abcdef
mkdir -p "$W/prb/mk" "$W/prb-pending"
printf 'test bright recovery\n' > "$W/prb/mk/recovery.img"; printf 'test daily boot\n' > "$W/prb/mk/boot.img"
tar --format=ustar -cf "$W/prb/bright-recovery.tar" -C "$W/prb/mk" recovery.img
tar --format=ustar -cf "$W/prb/daily-boot.tar" -C "$W/prb/mk" boot.img
shaf() { sha256sum < "$1" | cut -c1-64; }
BRSHA=$(shaf "$W/prb/mk/recovery.img"); DBOOT=$(shaf "$W/prb/mk/boot.img")
mkal() { printf '# test\nbright-recovery.tar %s recovery.img %s %s RECOVERY established\ndaily-boot.tar %s boot.img %s %s BOOT %s\n' \
	"$(shaf "$W/prb/bright-recovery.tar")" "$(stat -c %s "$W/prb/mk/recovery.img")" "$BRSHA" "$(shaf "$W/prb/daily-boot.tar")" "$(stat -c %s "$W/prb/mk/boot.img")" "$DBOOT" "$1"; }
mkal established > "$W/prb/ODIN-ALLOWLIST.txt"; ALSHA=$(shaf "$W/prb/ODIN-ALLOWLIST.txt")
cp "$W/prb/bright-recovery.tar" "$W/prb/daily-boot.tar" "$W/prb-pending/"; mkal pending > "$W/prb-pending/ODIN-ALLOWLIST.txt"
# (fix1, finding 6) each rollback dir's odin-ui.ps1 pins that dir's allowlist digest
for x in prb prb-pending; do sed "s/^\$AllowSha256 = '[0-9a-f]*'\$/\$AllowSha256 = '$(shaf "$W/$x/ODIN-ALLOWLIST.txt")'/" "$SRC/odin-ui.ps1" > "$W/$x/odin-ui.ps1"; done
# the fake ssh: gekko's check-panic-pack.sh (PHONE/ssh_mode: pass | fail)
cat > "$W/pssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$4" > "$PHONE/ssh.cmd"; tar -tf - > "$PHONE/ssh.in" 2>/dev/null
echo "ssh-check" >> "$PHONE/events"
case "$(cat "$PHONE/ssh_mode" 2>/dev/null)" in
fail) printf 'FAIL   S2 the marker\nRESULT FAIL\n@checker-rc 1\n'; exit 1 ;;
*) printf 'PASS   S1 x\nRESULT PASS\n@checker-rc 0\n'; exit 0 ;;
esac
EOF
# /proc/last_kmsg of the mock: an earlier session and the pass that booted this one; after a reboot,
# every boundary line written to the phone's kmsg, framed as 4.9 renders it, 4.9's shutdown and the
# passes of PHONE/lk_mode (two: entry + normal SWRESET; three: entry, MRST, normal; none)
cat > "$W/lastkmsg" <<'EOF'
#!/bin/bash
P=$PHONE
k() { printf '<6>[ %4d.%06d]  [1:    kworker/1:1:  99] %s\n' "$1" 1 "$2"; }
sb() { printf '[0:       %s] %s\r\n' "$1" "$2"; }
entry() { sb 0.010 "check_reset_reason: RamBase: 0 / INF2: 12345678 / INF3: 12345674 / RST: 20000000"; sb 0.011 "update_rcnt: no reset for update rstcnt"
	sb 0.020 "s5p_check_reboot_mode: INFORM3 = 12345674 ... setting REBOOT_MODE to 4"; sb 0.100 "mach_board_main: recovery set!(0x1)"; sb 1.200 "check_rcnt: CURRENT: 42"; sb 1.300 "BOOTING TIME : 1300"; }
mrst() { sb 0.009 "check_reset_reason: RamBase: 0 / INF2: 0 / INF3: 0 / RST: 10000"; sb 0.011 "update_rcnt: no reset for update rstcnt"
	sb 0.012 "PMIC_PWRONSRC	= 0x08 MRST"; sb 0.020 "s5p_check_reboot_mode: INFORM3 = 0 ... skip"; sb 0.100 "mach_board_main: recovery set!(0x1)"; sb 1.200 "check_rcnt: CURRENT: 42"; sb 1.300 "BOOTING TIME : 1300"; }
normal() { sb 0.008 "check_reset_reason: RamBase: 0 / INF2: 12345678 / INF3: 12345670 / RST: 20000000"; sb 0.011 "update_rcnt: no reset for update rstcnt"
	sb 0.020 "s5p_check_reboot_mode: INFORM3 = 12345670 ... setting REBOOT_MODE to 0"; sb 1.200 "check_rcnt: CURRENT: 42"; sb 1.300 "BOOTING TIME : 1300"; }
k 1 "an earlier session"
[ -e "$P/lk_nobase" ] || normal
k 5 "this 4.9 session"
if [ -e "$P/rebooted_flag" ] && [ -f "$P/kmsg" ]; then
	while IFS= read -r l; do printf '<13>[  200.000000]  [2:           sh: 4321] %s\n' "${l#<[0-9]>}"; done < "$P/kmsg"
	k 201 "reboot: Restarting system"
	m=two; [ -e "$P/lk_mode" ] && read -r m < "$P/lk_mode"
	case $m in two) entry; normal ;; three) entry; mrst; normal ;; handoff) normal ;; esac	# (fix1) handoff: one orderly reboot pass
fi
exit 0
EOF
chmod +x "$W/pssh" "$W/lastkmsg"
# pman <step> [key=value...]: the pack's manifest ("key=" drops the key)
pman() {
	local st=$1 v=no-sleep r=off; shift
	case $st in P0b|N1|N2|P1) r=on ;; P4) v=s2i; r=on ;; esac
	perl -MJSON::PP -e '
		my %m = (step => $ARGV[0], dtb_variant => $ARGV[1], panic_reset => $ARGV[2], panic_test => "on", panic_test_nonce => $ARGV[3],
			recovery_sha256 => $ARGV[4], daily_boot_sha256 => $ARGV[5], restore_recovery_sha256 => $ARGV[6],
			kernel_commit => "c" x 40, Image_sha256 => "d" x 64, dtb_sha256 => "e" x 64, kernel_build_dir => "/mnt/ssd/r13-opus-out",
			kernel_release => "6.12.93-crownlte-diag-gf5c107e529a0", kernel_banner => "Linux version 6.12.93-crownlte-diag-gf5c107e529a0 (root\@gekko) # SMP PREEMPT_DYNAMIC ",
			kernel_source => "/mnt/ssd/r13-opus at " . ("c" x 40));
		for (@ARGV[7 .. $#ARGV]) { my ($k, $x) = split /=/, $_, 2; if ($x eq "") { delete $m{$k} } else { $m{$k} = $x } }
		print JSON::PP->new->canonical->encode(\%m), "\n";' "$st" "$v" "$r" $NONCE "$IMG" "$DBOOT" $RESTORE "$@" > "$TD/manifest.json"
}
psetup() { setup "$1"; echo "$DBOOT" > "$PHONE/BOOT"; mkdir -p "$PHONE/ledger"; pman "${2:-P0a}"; PSTEP=${2:-P0a}; }
penv() { echo PANIC_ROLLBACK=${PRB:-$W/prb} PANIC_LEDGER_DIR=${PLED:-$PHONE/ledger} PANIC_SSH=$W/pssh PANIC_ALLOWLIST_SHA256=${PALSHA:-$ALSHA} \
	PANIC_BRIGHT_MEMBER_SHA256=$BRSHA PANIC_CONFIRM=${PCONF:-A0-accepted,owner-present,nothing-attached} PANIC_T6=${PT6:-20}; }	# (fix2) 20: the mock returns within it (the scorer takes the same deadlines)
pgo() { local t0=$SECONDS; env $(renv) $(penv) ${GOENV:-} timeout 400 bash "$RT" --panic-step "$PSTEP" "$TD" ${GOSECS:-3} "$W/cap.ps1" ${PNOEXP:-$IMG} > "$PHONE/out" 2>&1; RC=$?; DUR=$((SECONDS - t0)); }
pf() { grep -qx -- "$1" "$TD/panic/facts.txt"; }
nothing_written() { ! grep -q " dispatched flash " "$PHONE/journal" && [ "$(rec)" = $RESTORE ] && [ ! -e "$PHONE/ledger/$NONCE" ]; }
retbefore() { local a b; a=$(grep -n "RETURNED " "$PHONE/out" | head -1 | cut -d: -f1); b=$(wc -l < "$PHONE/out"); [ -n "$a" ] && [ "$a" -lt "$b" ]; }

T=panic-p0a; psetup panic-p0a P0a; pgo
check '[ $RC = 0 ] && lastv ok' "P0a mock run (rc $RC): $(tail -4 "$PHONE/out" | tr "\n" " ")"
check 'has "panic preflight: check-panic-pack.sh PASS" && grep -q "panic-check P0a $IMG /mnt/ssd/r13-opus-out /mnt/ssd/r13-opus c\{40\} e\{64\} " "$PHONE/ssh.cmd" && grep -qx pack/recovery.img "$PHONE/ssh.in"' "the gekko check with --step P0a on this pack: $(head -c 300 "$PHONE/ssh.cmd")"
check 'grep -qE "^[0-9T:-]+Z $IMG $NONCE P0a arm\$" "$PHONE/ledger/$NONCE" && before "ledger reserve" dd-flash-start && before ssh-check "ledger reserve"' "the reservation after the check, before the flash: $(cat "$PHONE/ledger/$NONCE" 2>/dev/null)"
NRID=$(grep -o "[^ ]* dispatched reboot-recovery" "$PHONE/journal" | cut -d" " -f1)
check 'grep -q "^$NRID slots reboot-recovery [0-9]* recovery=$IMG boot=$DBOOT\$" "$PHONE/rt-diag.log" && [ "$(cat "$PHONE/kmsg")" = "<5>rt-boundary $NRID" ] && jonly "^$NRID start reboot-recovery " && jonly "^$NRID requested reboot-recovery "' "rt-op.sh read both slots and wrote one boundary before start: $(cat "$PHONE/rt-diag.log" 2>/dev/null | tr "\n" "|")"
check 'awk -v l="launch reboot-recovery $NRID" -v f="flushbufs $PHONE/BOOT" -v r="dd-read-direct $PHONE/BOOT" '"'"'$0 == l { on = 1; next } on && $0 == f && !fb { fb = NR } on && $0 == r && !rb { rb = NR } on && /^reboot-cmd recovery/ { c = NR; exit } END { exit !(fb && rb && fb < rb && rb < c) }'"'"' "$PHONE/events"' "exec reboot-recovery dropped BOOT's cache before its O_DIRECT read, before the reboot: $(tr "\n" " " < "$PHONE/events")"
check 'grep -q "launch reboot-recovery $NRID" "$PHONE/events" && grep -q "dispatch reboot-recovery $NRID" "$PHONE/events" && grep -q "rt-op.sh exec reboot-recovery $NRID $BOOT0 $IMG $DBOOT" "$PHONE/calls.log"' "exec reboot-recovery carried both digests"
check 'pf a93_pre=ok && pf c0=42 && pf request=request && pf back=1 && pf e6=0 && pf boot_after=ok && grep -q "^t_disp=[0-9]*$" "$TD/panic/facts.txt" && grep -q "^t_disp=" "$TD/panic/run.txt"' "facts: $(tr "\n" " " < "$TD/panic/facts.txt")"
check 'pf boot_final=ok && pf e2_xfer=ok && pf e7_xfer=ok && grep -q "^t_back=[0-9]*$" "$TD/panic/facts.txt" && has "panic: BOOT is the daily image $DBOOT (final, rt-op.sh bootsha)"' "(fix1) the final BOOT pin, the whole E2/E7 transfers, T_back"
check 'grep -qE "^[0-9T:-]+Z verdict P0a $NONCE $IMG RETURNED (PASS|FAIL|INCONCLUSIVE) CAUSE (FAIL|INCONCLUSIVE) after $(sha256sum < "$TD/panic/after-checks.txt" | cut -c1-64) dir $(cd "$TD" && pwd -P)\$" "$PHONE/ledger/$NONCE.verdict" && has "verdict recorded in"' "(fix1, finding 1) the verdict recorded once beside the reservation: $(cat "$PHONE/ledger/$NONCE.verdict" 2>/dev/null)"
check 'grep -q "^rtc_alarm_irq=no$" "$TD/panic/after-checks.txt" && grep -q "^rtc_alrm_pending=no$" "$TD/panic/after-checks.txt" && grep -qx rtc_alrm_time=00:00:00 "$TD/panic/after-checks.txt" && grep -qx rtc_alrm_date=1970-01-01 "$TD/panic/after-checks.txt" && grep -q "^rtc_dmesg=0$" "$TD/panic/after-checks.txt" && grep -q "^battery=Charging$" "$TD/panic/after-checks.txt"' "(fix1, finding 10) the A9.3 after-checks with the RTC alarm state: $(tr "\n" " " < "$TD/panic/after-checks.txt")"
check 'has "A9.3: PARAM env\[0\]=0 env\[2\]=0x4f4c env\[4\]=0 env\[0x1c\]=0" && has "A9.3: E7 baseline C0=42" && [ -s "$TD/panic/last_kmsg-before.bin" ] && [ -s "$TD/panic/last_kmsg-after.bin" ]' "A9.3 lines and the saved last_kmsg"
check 'grep -qx w1=pass "$TD/panic/e7.txt" && grep -qx pattern=two-pass "$TD/panic/e7.txt" && grep -qx w5=pass "$TD/panic/e7.txt"' "E7 of the mock return: $(tr "\n" " " < "$TD/panic/e7.txt" 2>/dev/null)"
check 'has "RETURNED " && has "CAUSE INCONCLUSIVE" && retbefore && [ -s "$TD/panic/verdict.txt" ]' "RETURNED/CAUSE printed before the final verdict"
check 'has "panic preflight: BOOT is the daily image $DBOOT (rt-op.sh bootsha" && [ "$(opp bootsha "$(cat "$PHONE/boot")" | grep "^boot ")" = "boot $DBOOT" ] && ! VB=$(cat "$PHONE/boot") opv $RESTORE | grep -q "^boot "' "(fix1) the BOOT pin by rt-op.sh bootsha; verify is 18f's (no BOOT line)"
check '[ "$(grep -c "rt-op.sh bootsha " "$PHONE/calls.log")" -ge 4 ] && ! grep -q "rt-op.sh verify .*boot" "$PHONE/calls.log"' "(fix1, finding 5) BOOT read in calls of its own (preflight, after the flash, after the return, final): $(grep -c "rt-op.sh bootsha " "$PHONE/calls.log")"
check 'pinned && noadbreboot && ! grep -q UNEXPECTED "$PHONE/calls.log"' "unexpected call: $(grep UNEXPECTED "$PHONE/calls.log" | head -2)"
check 'grep -q "^dd-read-direct $PHONE/BOOT$" "$PHONE/events" && ! grep -q "^dd-read $PHONE/BOOT$" "$PHONE/events" && before "flushbufs $PHONE/BOOT" "dd-read-direct $PHONE/BOOT" && pf recovery_verified=1' "BOOT read with O_DIRECT after its cache was dropped; recovery_verified"
fv() { sed -n "s/^$1=//p" "$TD/panic/facts.txt" | tail -1; }
check '[ -n "$(fv boot1)" ] && [ "$(fv e2_boot)" = "$(fv boot1)" ] && [ "$(fv e7_boot)" = "$(fv boot1)" ]' "(fix5, item 4) E2 and E7 bound to the return's boot: $(grep -E "^(boot1|e[27]_boot)=" "$TD/panic/facts.txt" | tr "\n" " ")"
check '! grep -q "^boot-read-holds-fd9$" "$PHONE/events" && pf final_pair=bound && [ -n "$(fv boot1)" ] && [ "$(fv final_boot)" = "$(fv boot1)" ] && [ "$(fv boot_evid_end)" = "$(fv boot1)" ] && [ "$(fv boot_seen)" = "$(fv boot1)" ]' "(fix2, findings 1, 5) no BOOT read held the lock's fd; the final pair and the return evidence on one boot: $(grep -E "^(boot|final_)" "$TD/panic/facts.txt" | tr "\n" " ")"
T=panic-archive; psetup panic-archive; mkdir -p "$TD/panic"; echo old > "$TD/panic/facts.txt"; echo x > "$TD/press.flag"; pgo
check '[ $RC = 0 ] && [ "$(cat "$TD"/attempt-*/panic/facts.txt)" = old ] && [ -e "$TD"/attempt-*/press.flag ] && pf step=P0a && [ ! -e "$TD/press.flag" ]' "an earlier attempt's panic dir and press flag are archived (rc $RC)"
T=panic-relaunch; psetup panic-relaunch; echo reboot-recovery > "$PHONE/hold_lock"; echo 1 > "$PHONE/hold_until_busy"; pgo
check '[ "$(grep -c " rejected reboot-recovery [0-9]* busy$" "$PHONE/rt-diag.log")" -ge 1 ] && grep -q " slots reboot-recovery .* recovery=$IMG boot=$DBOOT$" "$PHONE/rt-diag.log" && [ "$(grep -c "rt-op.sh exec reboot-recovery [^ ]* $BOOT0 $IMG $DBOOT" "$PHONE/calls.log")" -ge 2 ]' "a refused reboot worker is launched again with both digests (rc $RC): $(tr "\n" "|" < "$PHONE/rt-diag.log")"

# refusals before the phone (nothing written, no reservation, no score)
pref() { PR1=$1; check '[ $RC = 1 ] && has "refused: $PR1" && nothing_written && ! has "RETURNED "' "$2 (rc $RC): $(grep refused "$PHONE/out" | head -1)"; }
T=panic-noexp; psetup panic-noexp; PNOEXP=" " pgo; pref "panic mode needs the expected recovery.img sha256" "no expected digest"
T=panic-nodaily; psetup panic-nodaily; pman P0a daily_boot_sha256=; pgo; pref "the pack.s manifest has no daily_boot_sha256" "a pack without daily_boot_sha256"
T=panic-otherstep; psetup panic-otherstep P0b; PSTEP=P0a; pgo; pref "the pack was built for step .P0b., not P0a" "a pack of another step"
T=panic-badstep; psetup panic-badstep; PSTEP=P9; pgo; pref "'P9' is not a step" "an unknown step"
T=panic-confirm; psetup panic-confirm; PCONF=A0-accepted,owner-present pgo; pref "PANIC_CONFIRM does not name nothing-attached" "no owner confirmation"
T=panic-noallow; psetup panic-noallow; mkdir -p "$W/prb-empty"; PRB=$W/prb-empty pgo; pref ".*ODIN-ALLOWLIST.txt is missing" "no allowlist"
T=panic-pin; psetup panic-pin; PALSHA=$BOOTH pgo; pref ".*not the pinned" "an allowlist that is not the pinned one"
T=panic-pending; psetup panic-pending; PRB=$W/prb-pending PALSHA=$(shaf "$W/prb-pending/ODIN-ALLOWLIST.txt") pgo; pref "the boot.img -> BOOT mapping of daily-boot.tar is not established" "the boot.img -> BOOT mapping pending"
T=panic-noledger; psetup panic-noledger; PLED=$PHONE/no-ledger pgo; pref "the ledger directory .* does not exist" "no ledger directory"
check '[ ! -e "$PHONE/no-ledger" ]' "the ledger directory was created"
T=panic-reserved; psetup panic-reserved; echo old > "$PHONE/ledger/$NONCE"; pgo
check '[ $RC = 1 ] && has "refused: nonce $NONCE is already reserved" && ! grep -q " dispatched flash " "$PHONE/journal" && [ "$(cat "$PHONE/ledger/$NONCE")" = old ]' "a reserved nonce (rc $RC)"
T=panic-checkfail; psetup panic-checkfail; echo fail > "$PHONE/ssh_mode"; pgo; pref "check-panic-pack.sh --step P0a on gekko did not pass" "the gekko check fails"
check '! grep -q " push \|persist.vendor.recovery_update" "$PHONE/calls.log" && [ -s "$TD/panic/check-pack.log" ]' "the preflight touched the phone before the pack check passed (only the final verdict may read it)"
T=panic-args; setup panic-args; env $(renv) timeout 60 bash "$RT" --panic-step P0a > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 1 ] && has "refused: --panic-step"' "--panic-step without a trial dir"

# BOOT pinned: the preflight, after the flash, after the return, at the end; (fix1, finding 5) in
# calls of its own: a BOOT problem never makes the RECOVERY flash or restore look uncertain
T=panic-boot-pre; psetup panic-boot-pre; echo $BOOTH > "$PHONE/BOOT"; pgo
check '[ $RC = 1 ] && has "refused: BOOT is not verified as the daily image before the trial" && ! grep -q " dispatched flash " "$PHONE/journal" && [ ! -e "$PHONE/ledger/$NONCE" ] && lastv ok' "BOOT not daily at the preflight: refused, nothing written (rc $RC): $(tail -2 "$PHONE/out" | tr "\n" " ")"
T=panic-boot-flash; psetup panic-boot-flash; touch "$PHONE/boot_change_on_flash"; pgo
check '[ $RC = 7 ] && has "SERIES STOP: BOOT is not verified as the daily image after the flash" && pf boot_flash=bad && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ] && lastv ok && pf boot_final=bad' "BOOT changed by the flash: no trial boot, the normal restore, exit 7 (rc $RC): $(grep -E "SERIES|BOOT|exit status" "$PHONE/out" | head -4 | tr "\n" " ")"
check '! has "RECOVERY STILL ARMED" && ! has "flash failed" && grep -q " done flash " "$PHONE/journal" && grep -q "verdict P0a $NONCE $IMG RETURNED INCONCLUSIVE " "$PHONE/ledger/$NONCE.verdict"' "the flash itself is verified and done; the run is recorded INCONCLUSIVE"
T=panic-boot-slow; psetup panic-boot-slow; echo 8 > "$PHONE/boot_read_slow"; GOENV="PANIC_BOOT_SECS=3" pgo; GOENV=
check '[ $RC = 7 ] && has "SERIES STOP: BOOT is not verified as the daily image after the flash (no complete answer from rt-op.sh bootsha" && pf boot_flash=unreadable && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ] && lastv ok' "(fix1, finding 5) a BOOT read that outlives its budget after the flash: no trial boot, RECOVERY restored and verified, exit 7 (rc $RC): $(grep -E "SERIES|STILL|exit status" "$PHONE/out" | head -4 | tr "\n" " ")"
check '! has "RECOVERY STILL ARMED" && ! has "UNCERTAIN" && pf recovery_verified=1' "the slow BOOT read never made the flash or the restore uncertain"
T=panic-boot-fail; psetup panic-boot-fail; touch "$PHONE/boot_read_fail"; pgo
check '[ $RC = 7 ] && pf boot_flash=unreadable && [ "$(rec)" = $RESTORE ] && lastv ok && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "an unreadable BOOT after the flash: its own outcome (rc $RC)"
T=panic-boot-own; psetup panic-boot-own; touch "$PHONE/boot_sha_bad"; pgo
check '[ $RC = 0 ] && lastv ok && pf boot_final=ok' "(fix1) 18f's own sha256sum of BOOT after the flash is a log line only; the pin is rt-op.sh bootsha (rc $RC)"
T=panic-boot-final; psetup panic-boot-final; touch "$PHONE/boot_change_on_reboot"; pgo
check '[ $RC = 7 ] && lastv ok && pf boot_after=bad && pf boot_final=bad && pf recovery_verified=1 && has "NOTE SERIES STOP: BOOT" && has "exit status 7" && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ]' "BOOT changed during the trial: RECOVERY restored and verified, exit 7 (rc $RC): $(tail -3 "$PHONE/out" | tr "\n" " ")"

# A9.3 before the reboot request: no trial boot
a93() { PR1=$1; check '[ $RC = 1 ] && has "refused (A9.3, no trial boot): $PR1" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && ! jonly " dispatched reboot-recovery " && [ "$(rec)" = $RESTORE ] && lastv ok' "$2 (rc $RC): $(grep refused "$PHONE/out" | head -1)"; }
T=panic-a93-sd; psetup panic-a93-sd; printf 'major\n 8 0 1 sda\n 179 0 1 mmcblk1\n' > "$PHONE/partitions"; pgo; a93 "/proc/partitions shows mmcblk1" "an SD card"
T=panic-a93-usb; psetup panic-a93-usb; printf '/sys/bus/usb/drivers/usb-storage:\n1-1:1.0\n' > "$PHONE/usbls"; pgo; a93 "a USB interface is bound" "a usb-storage interface"
T=panic-a93-param; psetup panic-a93-param; echo 4 > "$PHONE/param_e0"; pgo; a93 "PARAM env" "REBOOT_MODE 4 before the request"
check 'has "A9.3: PARAM env\[0\]=4 "' "only the four PARAM values printed"
T=panic-a93-paramread; psetup panic-a93-paramread; touch "$PHONE/param_fail"; pgo; a93 "PARAM.s raw env block could not be read" "PARAM unreadable"
# (fix3, item 1) the live raw env block at 0x700000 without its magic: no trial boot, the value not printed
T=fix3-a93-magic; psetup fix3-a93-magic; echo 0badc0de > "$PHONE/param_magic"; pgo; a93 "PARAM.s raw env block at 0x700000 has no 0xcafe0003 magic" "no 0xcafe0003 magic at PARAM 0x700000"
check '! grep -qi badc0de "$PHONE/out" && ! has "A9.3: PARAM env"' "the wrong magic is not printed, nor any env value"
check 'grep -q "dd if=/dev/block/by-name/PARAM bs=4096 skip=1792 count=1" "$PHONE/calls.log" && ! grep -q "adv-env" "$PHONE/calls.log"' "the A9.3 read is the raw block at 0x700000, never adv-env.img"
# after the return: E6 from a block without the magic is a series stop
T=fix3-e6-magic; psetup fix3-e6-magic; echo 0 > "$PHONE/param_magic_after"; pgo
check 'pf e6=nomagic && has "SERIES STOP: E6: PARAM.s raw env block at 0x700000 has no 0xcafe0003 magic" && has "NOTE SERIES STOP: E6: PARAM.s raw env block has no 0xcafe0003 magic" && ! has "RETURNED PASS" && lastv ok && [ "$(rec)" = $RESTORE ]' "E6 without the magic after the return: series stop, no PASS, RECOVERY restored (rc $RC): $(grep -E "E6|RETURNED" "$PHONE/out" | tr "\n" " ")"
T=fix3-e6-four; psetup fix3-e6-four; echo 4 > "$PHONE/param_e0_after"; pgo
check 'pf e6=4 && has "E6 env\[0\]=4" && has "NOTE SERIES STOP: E6 (PARAM env\[0\] after the return) is 4" && ! has "RETURNED PASS"' "E6 4 after the return (REBOOT_MODE save lost): series stop (rc $RC): $(grep -E "E6|RETURNED" "$PHONE/out" | tr "\n" " ")"
T=panic-a93-c0; psetup panic-a93-c0; touch "$PHONE/lk_nobase"; pgo; a93 "the E7 baseline C0" "no baseline pass in last_kmsg"

# rt-op.sh exec reboot-recovery: the slot check and the boundary refuse before "start" (row 1)
slotref() { PR1=$1; check '[ $RC = 4 ] && jonly " failed reboot-recovery $PR1\$" && ! jonly " start reboot-recovery " && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ] && pf request=refused && pf rtj_fail=$PR1 && has "RETURNED INCONCLUSIVE (row 1)" && retbefore' "$2 (rc $RC): $(tr "\n" "|" < "$PHONE/journal")"; }
T=panic-slot-rec; psetup panic-slot-rec; touch "$PHONE/rec_change_at_param"; pgo; slotref slot-check "RECOVERY changed after the flash"
check '[ ! -e "$PHONE/kmsg" ]' "a boundary written after a failed slot check"
T=panic-slot-boot; psetup panic-slot-boot; touch "$PHONE/boot_change_at_param"; pgo
check '[ $RC = 7 ] && pf boot_final=bad && lastv ok && jonly " failed reboot-recovery slot-check$" && ! jonly " start reboot-recovery " && [ ! -e "$PHONE/kmsg" ] && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "BOOT changed before the request: slot-check (rc $RC)"
T=panic-slot-unread; psetup panic-slot-unread; touch "$PHONE/boot_vanish_at_param"; pgo
check 'jonly " failed reboot-recovery slot-check$" && grep -q " slots reboot-recovery .* boot=unreadable$" "$PHONE/rt-diag.log" && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "BOOT unreadable in exec: slot-check"
T=panic-kmsg-drop; psetup panic-kmsg-drop; touch "$PHONE/kmsg_drop"; pgo; slotref boundary "a dropped boundary write"
T=panic-kmsg-dup; psetup panic-kmsg-dup; touch "$PHONE/kmsg_dup"; pgo; slotref boundary "a boundary line twice"
T=panic-kmsg-fail; psetup panic-kmsg-fail; mkdir "$PHONE/kmsg"; pgo; slotref boundary "a failed /dev/kmsg write"
T=panic-dmesg-fail; psetup panic-dmesg-fail; touch "$PHONE/dmesg_fail"; pgo; slotref boundary "dmesg failing"
T=op-args; setup op-args
check 'opp exec reboot-recovery x1 $BOOT0 $IMG; [ $? = 2 ] && opp exec reboot-recovery x1 $BOOT0 $IMG ZZ; [ $? = 2 ] && opp exec reboot-recovery x1 $BOOT0 $IMG $IMG extra; [ $? = 2 ]' "exec reboot-recovery takes no digest or exactly two"
check '! opv $RESTORE | grep -q "^boot " && [ "$(opp bootsha $BOOT0 | grep "^boot ")" = "boot $BOOTH" ] && opp bootsha $BOOTX | grep -q "^refused: boot" && { opp bootsha $BOOT0 extra; [ $? = 2 ]; }' "(fix1) verify does not read BOOT (18f); bootsha reports BOOT on the named boot only"
holdlock 20; check 'opp bootsha $BOOT0 | grep -qx "boot $BOOTH"' "(fix1, finding 5) bootsha answers while another process holds the phone's lock (it takes none)"; unhold
rm -f "$PHONE/BOOT"; check '[ "$(opp bootsha $BOOT0 | grep "^boot ")" = "boot unreadable" ]' "bootsha: BOOT unreadable"
T=legacy-noslot; setup legacy-noslot; go
check '[ $RC = 0 ] && ! grep -q " slots " "$PHONE/rt-diag.log" 2>/dev/null && [ ! -e "$PHONE/kmsg" ] && ! grep -q "exec reboot-recovery [^ ]* $BOOT0 [0-9a-f]" "$PHONE/calls.log" && ! has "RETURNED "' "a run without --panic-step has no slot check, marker or score"
check '! grep -q "rt-op.sh bootsha" "$PHONE/calls.log" && ! grep -q "^dd-read[a-z-]* $PHONE/BOOT$" "$PHONE/events" && ! grep -q "sha256sum /proc/last_kmsg\|for d in usb-storage" "$PHONE/calls.log"' "(fix1, deviation 11 reverted) a run without --panic-step never reads BOOT through rt-op.sh, nor any panic-mode check"

# A10.3 row 1a, a withdrawn request, a phone that does not return
T=panic-1a; psetup panic-1a; echo noop > "$PHONE/reboot_mode"; PT6=8 pgo
check '[ $RC = 3 ] && pf still_boot0=1 && has "RETURNED INCONCLUSIVE (row 1a)" && retbefore && has "following boot $BOOT0 until T_disp + 6 min" && pf recovery_verified=0 && pf final_pair=bound' "a request that never left boot $BOOT0 (rc $RC): $(grep -E "RETURNED|following" "$PHONE/out" | tr "\n" " ")"
check 'pf t_still=[0-9]* || grep -q "^t_still=[0-9]*$" "$TD/panic/facts.txt"' "(fix1) the moment 4.9 still answered with BOOT0 is recorded (t_still)"
# (fix1, finding 3) the fenced closure of a row 1a run: restore-after-hang.sh --status --panic
NR1A=$(grep -o "[^ ]* dispatched reboot-recovery" "$PHONE/journal" | cut -d" " -f1)
echo handoff > "$PHONE/lk_mode"; rah --reboot-first "$NR1A"
check '[ $RC = 0 ] && lastv ok' "the row 1a handoff: the normal reboot and the restore (rc $RC): $(tail -2 "$PHONE/out" | tr "\n" " ")"
n0=$(grep -c "rt-op.sh bootsha" "$PHONE/calls.log"); rah --status
check '[ $RC = 0 ] && has "status: nothing open, RECOVERY the normal image" && [ "$(grep -c "rt-op.sh bootsha" "$PHONE/calls.log")" = "$n0" ] && [ ! -e "$TD/panic/closure.txt" ]' "--status without --panic is 18f's: no BOOT read, no closure record (rc $RC)"
rah --status --panic "$TD"; CB1=$(cat "$PHONE/boot")
check '[ "$(grep -c "" "$TD/panic/closure.txt")" -ge 1 ] && grep -qx "closure_boot=$CB1" "$TD/panic/closure.txt" && grep -qx "lk_boot=$CB1" "$TD/panic/closure.txt" && grep -qx "pmsg_boot=$CB1" "$TD/panic/closure.txt" && [ "$CB1" != "$BOOT0" ]' "(fix6, item 3) the closure's evidence bound to the boot it verified: $(grep _boot= "$TD/panic/closure.txt" 2>/dev/null | tr "
" " ")"
check '[ $RC = 0 ] && has "panic closure recorded" && grep -qx closure=ok "$TD/panic/closure.txt" && grep -qx "boot=$DBOOT" "$TD/panic/closure.txt" && grep -qx lk_xfer=ok "$TD/panic/closure.txt" && grep -qx pmsg_xfer=ok "$TD/panic/closure.txt" && grep -qx w1=pass "$TD/panic/e7-handoff.txt" && grep -qx handoff_only=1 "$TD/panic/e7-handoff.txt"' "--status --panic: BOOT pinned, the closure window saved whole (rc $RC): $(tr "\n" " " < "$TD/panic/closure.txt" 2>/dev/null) / $(tr "\n" " " < "$TD/panic/e7-handoff.txt" 2>/dev/null)"
PANIC_T6=8 perl "$SRC/panic-score.pl" "$TD" > "$PHONE/score" 2>&1	# (fix6) the run's own T6 (row 1a needs t_still at or after T_disp + 6 min)
check 'grep -q "^RETURNED INCONCLUSIVE (row 1a): no trial boot" "$PHONE/score" && grep -q "RETURNED INCONCLUSIVE " "$PHONE/ledger/$NONCE.verdict"' "rescored after the closure: no trial boot; the recorded verdict stays the run's own: $(head -1 "$PHONE/score")"
# (fix6, item 3) a second closure of the same run is refused: the retained evidence is never restamped
CSUM=$(cat "$TD/panic/closure.txt" "$TD/panic/"*-handoff.* | sha256sum); n0=$(grep -c "" "$PHONE/calls.log"); rah --status --panic "$TD"
check '[ $RC = 3 ] && has "status: refused: .*last_kmsg-handoff.bin exists: this run.s closure evidence is recorded already and is never restamped" && [ "$(cat "$TD/panic/closure.txt" "$TD/panic/"*-handoff.* | sha256sum)" = "$CSUM" ] && [ "$(grep -c "" "$PHONE/calls.log")" = "$n0" ]' "(fix6) a rerun of the closure: refused before touching the phone, nothing restamped (rc $RC): $(grep refused "$PHONE/out")"
mv "$TD/panic/last_kmsg-handoff.bin" "$TD/panic/lk.moved"; mv "$TD/panic/pmsg-handoff.bin" "$TD/panic/pm.moved"; mv "$TD/panic/e7-handoff.txt" "$TD/panic/e7.moved"; rah --status --panic "$TD"
check '[ $RC = 3 ] && has "status: refused: .*closure.txt records a closure already: never restamped" && [ ! -e "$TD/panic/last_kmsg-handoff.bin" ]' "(fix6) a recorded closure without its files: refused too (rc $RC): $(grep refused "$PHONE/out")"
# clos_reset: the closure record and its files moved aside by hand (as the refusal says), for a new closure
clos_reset() { mkdir -p "$TD/panic/old-$1"; mv "$TD/panic/closure.txt" "$TD/panic/"*-handoff.* "$TD/panic/old-$1/" 2>/dev/null; return 0; }
clos_reset 1
# (fix2, findings 6, 8) the closure's pmsg command fails (its output matches the phone's hash): no E2,
# so never "no trial boot"
touch "$PHONE/pmsg_cat_fail"; rah --status --panic "$TD"; rm -f "$PHONE/pmsg_cat_fail"
check '[ $RC = 0 ] && [ "$(grep "^pmsg_xfer=" "$TD/panic/closure.txt" | tail -1)" = pmsg_xfer=fail ] && [ ! -e "$TD/panic/pmsg-handoff.bin" ]' "(fix2) a closure whose pmsg transfer command failed: pmsg_xfer=fail (rc $RC)"
PANIC_T6=8 perl "$SRC/panic-score.pl" "$TD" > "$PHONE/score" 2>&1	# (fix6) the run's own T6 (row 1a needs t_still at or after T_disp + 6 min)
check 'grep -q "^RETURNED INCONCLUSIVE (row 1a): unresolved: .*E2 (pmsg) is not available whole" "$PHONE/score"' "(fix2, finding 6) without a whole E2 the closure never gives 'no trial boot': $(head -1 "$PHONE/score")"
clos_reset 2; touch "$PHONE/lk_xfer_bad"; rah --status --panic "$TD"; rm -f "$PHONE/lk_xfer_bad"
check '[ $RC = 0 ] && [ "$(grep "^lk_xfer=" "$TD/panic/closure.txt" | tail -1)" = lk_xfer=fail ] && [ ! -e "$TD/panic/last_kmsg-handoff.bin" ] && [ ! -e "$TD/panic/e7-handoff.txt" ]' "a closure window that is not saved whole is dropped, not evaluated (rc $RC)"
PANIC_T6=8 perl "$SRC/panic-score.pl" "$TD" > "$PHONE/score" 2>&1	# (fix6) the run's own T6 (row 1a needs t_still at or after T_disp + 6 min)
check 'grep -q "^RETURNED INCONCLUSIVE (row 1a): unresolved" "$PHONE/score"' "a closure with a partial window decides nothing: $(head -1 "$PHONE/score")"
clos_reset 3; echo $BOOTH > "$PHONE/BOOT"; rah --status --panic "$TD"
check '[ $RC = 3 ] && has "status: NOT clear: BOOT is not verified as the daily image" && [ "$(grep "^closure=" "$TD/panic/closure.txt" | tail -1)" = closure=not-clear ]' "--status --panic with BOOT not the daily image: not clear (rc $RC)"
PANIC_T6=8 perl "$SRC/panic-score.pl" "$TD" > "$PHONE/score" 2>&1	# (fix6) the run's own T6 (row 1a needs t_still at or after T_disp + 6 min)
check 'grep -q "^RETURNED INCONCLUSIVE (row 1a): unresolved" "$PHONE/score"' "without a verified closure the handoff window decides nothing: $(head -1 "$PHONE/score")"
# (fix6) a closure that ended not-clear (nothing collected) may run again
echo $DBOOT > "$PHONE/BOOT"; rah --status --panic "$TD"
check '[ $RC = 0 ] && [ "$(grep "^closure=" "$TD/panic/closure.txt" | tail -1)" = closure=ok ]' "(fix6) a closure after a not-clear one runs (rc $RC)"
# (fix6, item 3) a reset during the closure: RECOVERY and BOOT verified on boot A and E7 read on A, the
# phone resets right after it, the pmsg is read on B: neither is closure evidence
clos_reset 4; touch "$PHONE/flip_at_lk"; CBA=$(cat "$PHONE/boot"); rah --status --panic "$TD"
check '[ $RC = 0 ] && grep -qx boot-flip-lk "$PHONE/events" && grep -qx "closure_boot=$CBA" "$TD/panic/closure.txt" && grep -qx lk_boot=mismatch "$TD/panic/closure.txt" && grep -qx pmsg_boot=mismatch "$TD/panic/closure.txt" && grep -qx lk_xfer=ok "$TD/panic/closure.txt" && has "not closure evidence"' "a reset during the closure: E7 and E2 unbound (rc $RC): $(grep -E "_boot=|_xfer=" "$TD/panic/closure.txt" | tr "
" " ")"
PANIC_T6=8 perl "$SRC/panic-score.pl" "$TD" > "$PHONE/score" 2>&1	# (fix6) the run's own T6 (row 1a needs t_still at or after T_disp + 6 min)
check 'grep -q "^RETURNED INCONCLUSIVE (row 1a): unresolved" "$PHONE/score" && grep -q "^NOTE E7 (closure last_kmsg) is not bound to the closure.s boot" "$PHONE/score" && ! grep -q "no trial boot" "$PHONE/score"' "(fix6) a closure across a reset decides nothing: $(head -1 "$PHONE/score")"
# (fix6, item 3) a reset during the closure's pmsg read (E7 read on the closure's boot): the pmsg is not
# closure evidence (the boot id after the read is checked too)
clos_reset 5; touch "$PHONE/flip_at_pmsg"; CBA=$(cat "$PHONE/boot"); rah --status --panic "$TD"
check '[ $RC = 0 ] && grep -qx boot-flip-pmsg "$PHONE/events" && grep -qx "closure_boot=$CBA" "$TD/panic/closure.txt" && grep -qx "lk_boot=$CBA" "$TD/panic/closure.txt" && grep -qx pmsg_boot=mismatch "$TD/panic/closure.txt" && grep -qx pmsg_xfer=ok "$TD/panic/closure.txt"' "a reset during the closure's pmsg read: E7 bound, the pmsg not (rc $RC): $(grep -E "_boot=|_xfer=" "$TD/panic/closure.txt" | tr "
" " ")"
PANIC_T6=8 perl "$SRC/panic-score.pl" "$TD" > "$PHONE/score" 2>&1
check 'grep -q "^RETURNED INCONCLUSIVE (row 1a): unresolved: .*E2 (pmsg) is not available whole" "$PHONE/score" && grep -q "^NOTE E2 (closure pmsg) is not bound to the closure.s boot" "$PHONE/score"' "(fix6) the closure's pmsg across a reset: no E2, unresolved: $(head -1 "$PHONE/score")"
# (fix7, item 4) two closures of one run: the second starts while none is recorded and waits for the PC
# owner lock, which the first one holds while it records its closure (here: another holder; the record
# put back while the second waits); once the second has the lock it refuses, nothing restamped, the
# phone untouched (the fix6 guard ran before the lock: the second closure then ran and restamped)
clos_reset 6
cat > "$PHONE/closure-gate" <<'EOF'
set -T
trap 'if [[ $BASH_COMMAND == "rtj_own restore-after-hang" ]]; then : > "$PHONE/acquiring"; fi' DEBUG
EOF
rm -f "$PHONE/acquiring"; holdowner 30
env PHONE="$PHONE" W_FBIN="$W_FBIN" W_TOOLBIN="$W_TOOLBIN" BASH_BIN="$BASH_BIN" MSYS="$MSYS" RAH_POLL=1 RTJ_OWNER_LOCK="$PHONE/pc-owner.lock" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=20 RTJ_OPWAIT=20 RTJ_POLL=0.5 \
	BASH_ENV="$PHONE/closure-gate" timeout 300 bash "$RAH" --status --panic "$TD" > "$PHONE/out" 2>&1 & RP=$!
waitfor "$PHONE/acquiring" 100; GATED=$([ -e "$PHONE/acquiring" ] && echo yes || echo no)
cp -p "$TD/panic/old-6/"* "$TD/panic/"; CSUM=$(cat "$TD/panic/closure.txt" "$TD/panic/"*-handoff.* | sha256sum); n0=$(grep -c "" "$PHONE/calls.log")
kill "$HOLDER" 2>/dev/null; wait "$RP"; RC=$?
check '[ "$GATED" = yes ] && [ $RC = 3 ] && has "status: refused: .*-handoff.* exists: this run.s closure evidence is recorded already" && [ "$(cat "$TD/panic/closure.txt" "$TD/panic/"*-handoff.* | sha256sum)" = "$CSUM" ] && [ "$(grep -c "" "$PHONE/calls.log")" = "$n0" ]' "(fix7, item 4) a closure that waited for the owner lock while another one recorded: refused under the lock, nothing restamped (gated $GATED, rc $RC): $(grep -E "refused|closure recorded" "$PHONE/out" | head -2 | tr "\n" " ")"
rah --status --panic "$PHONE/nonexistent"; check '[ $RC = 3 ] && has "has no run record"' "--status --panic without a run record: refused"
T=panic-withdrawn; psetup panic-withdrawn; touch "$PHONE/nolaunch_reboot-recovery"; pgo
check '[ $RC = 4 ] && pf request=request && pf rtj_fail=withdrawn && pf still_boot0=1 && has "RETURNED INCONCLUSIVE (row 1a)"' "a withdrawn request is not a definite refusal (rc $RC): $(grep RETURNED "$PHONE/out")"
T=panic-noreturn; psetup panic-noreturn; echo noreturn > "$PHONE/reboot_mode"; PT6=3 TRET=5 pgo
check '[ $RC = 3 ] && pf back=0 && has "RETURNED FAIL (row 9)" && has "CAUSE FAIL" && retbefore && [ "$DUR" -ge 60 ]' "not back: row 9 after the A10.3 deadline (rc $RC, ${DUR}s): $(grep -E "RETURNED|DID NOT" "$PHONE/out" | tr "\n" " ")"
check 'has "A10.3: NOT BACK on Lineage by T_disp + 6 min" && [ "$(grep -c "A10.3: NOT BACK" "$PHONE/out")" = 1 ]' "(fix1, finding 4) the A10.4 step printed once at the deadline"
check 'has "the owner force-restarts after my go: \"hold Power + Volume Down; release as soon as the screen goes black\"" && ! has "7-10 s"' "(fix3, item 4) the force-restart step in the A0 run-sheet words"
check 'pf recovery_verified=0 && pf boot_final=unbound && pf final_pair=unbound && lastv armed' "(fix1, finding 2) a final verdict that did not verify RECOVERY is recorded as such; (fix2) the final pair unbound (no 4.9)"

# (fix1, finding 4) the return is seen during a long capture; T_back is its first sighting
lnum() { grep -n -- "$1" "$PHONE/out" | head -1 | cut -d: -f1; }
T=panic-late; psetup panic-late; echo 25 > "$PHONE/cap_secs"; GOSECS=25 pgo
TB=$(sed -n 's/^t_back=//p' "$TD/panic/facts.txt" | tail -1); TDP=$(sed -n 's/^t_disp=//p' "$TD/panic/facts.txt" | tail -1)
check '[ $RC = 0 ] && [ -n "$(lnum "panic: back on Lineage")" ] && [ "$(lnum "panic: back on Lineage")" -lt "$(lnum "capture done")" ] && [ -n "$TB" ] && [ $((TB - TDP)) -le 20 ]' "the return seen during a 25 s capture: T_back - T_disp = $((${TB:-0} - ${TDP:-0})) s (rc $RC)"
T=panic-late-dl; psetup panic-late-dl; echo noreturn > "$PHONE/reboot_mode"; echo 25 > "$PHONE/cap_secs"; PT6=3 TRET=5 GOSECS=25 pgo
check '[ $RC = 3 ] && pf back=0 && [ -n "$(lnum "A10.3: NOT BACK")" ] && [ "$(lnum "A10.3: NOT BACK")" -lt "$(lnum "capture done")" ]' "a deadline that passes during a long capture: the A10.4 step at once, before the capture ends (rc $RC)"
T=panic-dl-twrite; psetup panic-dl-twrite; echo noreturn > "$PHONE/reboot_mode"; touch "$PHONE/fake_twrite"; PT6=40 TRET=5 GOENV="PANIC_T3=3" pgo; GOENV=
check '[ $RC = 3 ] && has "A10.3: NOT BACK on Lineage by T_write + 3 min" && has "RETURNED FAIL (row 5)"' "a fire write's deadline (T_write + 3 min) drives the A10.4 step (rc $RC): $(grep -E "NOT BACK|RETURNED" "$PHONE/out" | tr "\n" " ")"
T=panic-sameboot; psetup panic-sameboot; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; PT6=20 pgo
check '[ $RC = 3 ] && pf still_boot0=1 && has "RETURNED INCONCLUSIVE (row 1a)"' "(fix1) BOOT0 answering again after the transport dropped: row 1a, followed to T_disp + 6 min (rc $RC): $(grep -E "INDETERMINATE|RETURNED" "$PHONE/out" | tr "\n" " ")"
# (fix6) the same drop spanning the deadline (BOOT0 again only after it): no transport at the deadline poll, not row 1a
T=fix6-sameboot-late; psetup fix6-sameboot-late; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; PT6=6 pgo
check '[ $RC = 3 ] && pf r1a_poll=none && pf still_boot0=0 && has "force-restarts" && ! has "A10.3 row 1a" && has "TRIAL INDETERMINATE: the 4.9 boot id did not change" && has "RETURNED INCONCLUSIVE (row -)"' "a transport drop spanning the deadline, BOOT0 only after it: not row 1a (rc $RC): $(grep -E "A10.3|RETURNED" "$PHONE/out" | tr "\n" " ")"
# (fix1, finding 10) a failed or partial E7/E2 transfer is not evidence
T=panic-lkbad; psetup panic-lkbad; touch "$PHONE/lk_xfer_bad"; pgo
check '[ $RC = 0 ] && pf e7_xfer=fail && has "E7: the last_kmsg transfer is not whole" && ! has "RETURNED PASS"' "a last_kmsg whose digest differs from the phone's (rc $RC): $(grep RETURNED "$PHONE/out")"
T=panic-pmsgbad; psetup panic-pmsgbad; touch "$PHONE/pmsg_xfer_bad"; pgo
check '[ $RC = 0 ] && pf e2_xfer=fail && ! has "RETURNED PASS"' "a pmsg whose digest differs from the phone's (rc $RC)"
# (fix1, finding 1) the series gate
T=panic-gate; psetup panic-gate P0x; pgo
check '[ $RC = 1 ] && has "refused (series gate): step P0x needs a RETURNED PASS of P0a first" && nothing_written' "P0x before any P0a: refused by the gate, nothing written (rc $RC)"
T=panic-gate2; psetup panic-gate2 P0x
printf '2026-11-26T01:00:00Z %s 1111111111111111 P0a arm\n' $IMG > "$PHONE/ledger/1111111111111111"
printf '2026-11-26T02:00:00Z verdict P0a 1111111111111111 %s RETURNED INCONCLUSIVE CAUSE INCONCLUSIVE after - dir -\n' $IMG > "$PHONE/ledger/1111111111111111.verdict"; pgo
check '[ $RC = 1 ] && has "refused (series gate): step P0x needs P0a.s latest result to be RETURNED PASS, and it is INCONCLUSIVE" && ! grep -q " dispatched flash " "$PHONE/journal"' "P0x after an INCONCLUSIVE P0a: refused (rc $RC)"
sed -i 's/RETURNED INCONCLUSIVE/RETURNED PASS/' "$PHONE/ledger/1111111111111111.verdict"; pgo
check 'has "panic preflight: series gate open for P0x (latest results PASS: P0a)" && grep -q " dispatched flash " "$PHONE/journal" && [ -s "$PHONE/ledger/$NONCE.verdict" ]' "P0x after a P0a PASS: the gate opens; the run is recorded (rc $RC)"
T=panic-a93-usbfail; psetup panic-a93-usbfail; touch "$PHONE/usb_fail"; pgo; a93 "the USB driver directories could not be listed" "(fix1, finding 7) a usb-storage directory that cannot be listed"

# ---- (fix2) Sol harness R2 findings 1-8 ------------------------------------------------------------------
# finding 1: exec reboot-recovery's BOOT read hangs: bounded, without the lock; the restore stays automatic
T=fix2-boot-hang; psetup fix2-boot-hang; echo 20 > "$PHONE/boot_hang_exec"; pgo
check '[ $RC = 4 ] && jonly " failed reboot-recovery slot-check$" && grep -q " slots reboot-recovery .* boot=timeout$" "$PHONE/rt-diag.log" && ! jonly " start reboot-recovery " && [ "$(grep -c "^reboot-cmd" "$PHONE/events")" = 0 ]' "a hung BOOT read in exec reboot-recovery: slot-check after BOOTWAIT, nothing requested (rc $RC): $(tr "\n" "|" < "$PHONE/journal") / $(tr "\n" "|" < "$PHONE/rt-diag.log")"
check 'grep -q "^boot-read-hang$" "$PHONE/events" && ! grep -q "^boot-read-holds-fd9$" "$PHONE/events" && ! grep -q "^boot-read-under-lock$" "$PHONE/events" && [ "$(nrestore)" = 1 ] && [ "$(rec)" = $RESTORE ] && lastv ok && ! has "TRIAL INDETERMINATE" && ! has "RECOVERY STILL ARMED"' "the hung BOOT reader never held the lock: RECOVERY restored automatically and verified: $(grep -E "INDETERMINATE|STILL|refused" "$PHONE/out" | head -3 | tr "\n" " ")"
check 'has "BOOT UNVERIFIED" && pf request=refused && pf rtj_fail=slot-check && has "RETURNED INCONCLUSIVE (row 1)" && pf boot_final=ok' "the operator is told: BOOT unverified, no trial; row 1; BOOT pinned again at the end"
# finding 2: 4.9 still on BOOT0 at the deadline during a long capture: row 1a, no force restart
T=fix2-boot0-capture; psetup fix2-boot0-capture; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 40 > "$PHONE/cap_secs"; PT6=14 GOSECS=40 pgo
check '[ $RC = 3 ] && has "A10.3 row 1a: 4.9 answers with boot $BOOT0" && ! has "force-restarts" && has "stopping the capture now" && prog "capture-stop row-1a" && pf still_boot0=1 && has "RETURNED INCONCLUSIVE (row 1a)"' "BOOT0 seen at the deadline during a 40 s capture: row 1a, the capture stopped, no force restart (rc $RC, ${DUR}s): $(grep -E "A10.3|RETURNED|capture" "$PHONE/out" | tr "\n" " ")"
# finding 3: a return first seen after the deadline; a boot that never completes
T=fix2-late-seen; psetup fix2-late-seen; echo 5 > "$PHONE/bc_after"; PT6=5 pgo
check '[ $RC = 0 ] && has "first seen back at" && ! has "force-restarts" && [ "$(grep -c "A10.3: NOT BACK" "$PHONE/out")" = 1 ] && pf back=1 && [ "$(fv t_back)" -gt "$(( $(fv t_disp) + 5 ))" ] && has "RETURNED FAIL (row 9)"' "a return first seen after the deadline: the late note, scored not back (rc $RC): $(grep -E "NOT BACK|RETURNED" "$PHONE/out" | tr "\n" " ")"
T=fix2-bc-never; psetup fix2-bc-never; echo 100000 > "$PHONE/bc_after"; PT6=3 GOENV="PANIC_BOOTC_SECS=5" pgo; GOENV=
check 'pf back=0 && grep -q "^t_unseen=[0-9]*$" "$TD/panic/facts.txt" && ! grep -q "^t_back=" "$TD/panic/facts.txt" && has "was never seen with sys.boot_completed 1" && has "RETURNED FAIL (row 9)"' "a new boot whose sys.boot_completed never reads 1: not back, no T_back (rc $RC): $(grep -E "never seen|RETURNED" "$PHONE/out" | tr "\n" " ")"
# finding 4: P1's A9.3 baseline only from the record of the P0a PASS that opened the gate
p1led() { # <after sha256|-> <dir|->: PASS records of P0a..N2 (P0a's with that baseline)
	local i=1 st a d
	for st in P0a P0x P0b P8 N1 N2; do
		a=-; d=-; [ $st = P0a ] && { a=$1; d=$2; }
		printf '2026-11-26T0%d:00:00Z %s 100000000000000%d %s arm\n' $i $IMG $i $st > "$PHONE/ledger/100000000000000$i"
		printf '2026-11-26T0%d:30:00Z verdict %s 100000000000000%d %s RETURNED PASS CAUSE INCONCLUSIVE after %s dir %s\n' $i $st $i $IMG "$a" "$d" > "$PHONE/ledger/100000000000000$i.verdict"
		i=$((i + 1))
	done
}
T=fix2-p1-base; psetup fix2-p1-base P1; mkdir -p "$PHONE/p0a/panic" "$PHONE/other/panic"
printf 'battery=Charging\nrtc_alarm_irq=no\nrtc_alrm_pending=no\nrtc_alrm_time=00:00:00\nrtc_alrm_date=1970-01-01\nrtc_dmesg=0\ne6=0\n' > "$PHONE/p0a/panic/after-checks.txt"
cp "$PHONE/p0a/panic/after-checks.txt" "$PHONE/other/panic/after-checks.txt"; P0AS=$(shaf "$PHONE/p0a/panic/after-checks.txt")
gref() { PR1=$1; check '[ $RC = 1 ] && has "refused (series gate): $PR1" && nothing_written && ! has "RETURNED "' "$2 (rc $RC): $(grep refused "$PHONE/out" | head -1)"; }
p1led - -; GOENV="PANIC_P0A_DIR=$PHONE/other" pgo; GOENV=
gref "step P1 needs the A9.3 baseline of the P0a PASS 1000000000000001, and its verdict record names none" "P1 whose P0a record names no baseline (PANIC_P0A_DIR is no source)"
p1led "$P0AS" "$PHONE/p0a"; echo "battery=Charging" >> "$PHONE/p0a/panic/after-checks.txt"; pgo
gref "step P1: the P0a A9.3 baseline .* (a stale or changed attempt)" "P1 whose P0a baseline changed since its record (a stale attempt)"
cp "$PHONE/other/panic/after-checks.txt" "$PHONE/p0a/panic/after-checks.txt"; pgo
check '[ $RC = 0 ] && has "kept as panic/p0a-after-checks.txt" && cmp -s "$TD/panic/p0a-after-checks.txt" "$PHONE/p0a/panic/after-checks.txt" && pf p0a_after=$P0AS && pf p0a_nonce=1000000000000001' "P1 with the P0a PASS's baseline: kept with the run, pinned (rc $RC): $(grep -E "refused|baseline" "$PHONE/out" | head -2 | tr "\n" " ")"
# finding 5: a reboot between the final RECOVERY verification and the BOOT pin
T=fix2-pair-flip; psetup fix2-pair-flip; echo 4 > "$PHONE/flip_bootsha"; pgo
check '[ $RC = 0 ] && grep -q "^boot-flip 4$" "$PHONE/events" && has "reading it again once" && pf final_pair=bound && [ -n "$(fv final_boot)" ] && [ "$(fv final_boot)" != "$(fv boot1)" ] && ! has "RETURNED PASS" && lastv ok' "the pair read again on one boot, which is not the return's boot (rc $RC): $(grep -E "^(boot1|final_)" "$TD/panic/facts.txt" | tr "\n" " ")"
T=fix2-pair-unbound; psetup fix2-pair-unbound; printf '4\n5\n' > "$PHONE/flip_bootsha"; pgo
check '[ $RC = 7 ] && pf final_pair=unbound && pf recovery_verified=0 && pf boot_final=unbound && has "SERIES STOP" && lastv ok' "a pair that never binds to one boot: unverified, exit 7 (rc $RC): $(grep -E "pair|exit status" "$PHONE/out" | tr "\n" " ")"
# finding 8: a failed E2 transfer command (its output has the phone's hash); the RTC alarm time recorded
T=fix2-pmsg-cmdfail; psetup fix2-pmsg-cmdfail; touch "$PHONE/pmsg_cat_fail"; pgo
check '[ $RC = 0 ] && pf e2_xfer=fail && has "E2: the pmsg transfer is not whole"' "a pmsg transfer command that failed is not evidence, whatever its hash (rc $RC)"
T=fix2-rtc-time; psetup fix2-rtc-time; echo 07:30:00 > "$PHONE/rtc_alarm_after"; pgo
check '[ $RC = 0 ] && grep -qx rtc_alrm_time=07:30:00 "$TD/panic/after-checks.txt" && grep -qx rtc_alrm_date=1970-01-01 "$TD/panic/after-checks.txt" && has "alarm 1970-01-01 07:30:00"' "the RTC alarm's time and date in the A9.3 after-checks: $(tr "\n" " " < "$TD/panic/after-checks.txt")"

# ---- (fix5) Sol harness R3 findings ----------------------------------------------------------------------
# item 2 (R2-2): BOOT0 seen at the deadline, then the immediate second poll loses USB: row 1a stays, no
# force-restart step
T=fix5-b0-drop; psetup fix5-b0-drop; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 40 > "$PHONE/cap_secs"; echo 14 > "$PHONE/drop_after_b0"; PT6=14 GOSECS=40 pgo
check '[ $RC = 3 ] && grep -qx getstate-dropped "$PHONE/events" && has "A10.3 row 1a: 4.9 answers with boot $BOOT0" && pf r1a_poll=boot0 && ! has "force-restarts" && ! has "A10.3: NOT BACK" && has "stopping the capture now" && prog "capture-stop row-1a" && pf still_boot0=1 && has "RETURNED INCONCLUSIVE (row 1a)"' "a lost transport right after a BOOT0 sighting at the deadline keeps row 1a (rc $RC, ${DUR}s): $(grep -E "A10.3|RETURNED" "$PHONE/out" | tr "\n" " ")"
# and the phone never answers again after that decision: still row 1a (the fenced handoff), never "not back"
# ((fix6) the drop begins after the read past td+13, so that the deadline poll at td+14 sees BOOT0 and the
# transport is gone from the next get-state on, whatever second the deadline poll falls in)
T=fix5-b0-gone; psetup fix5-b0-gone; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 40 > "$PHONE/cap_secs"; echo 13 > "$PHONE/drop_after_b0"; touch "$PHONE/drop_forever"; PT6=14 GOSECS=40 pgo
check '[ $RC = 3 ] && has "A10.3 row 1a: 4.9 answers with boot $BOOT0" && ! has "force-restarts" && has "not scored as not back" && pf still_boot0=1 && grep -q "^t_still=[0-9]*$" "$TD/panic/facts.txt" && ! pf back=0 && has "RETURNED INCONCLUSIVE (row 1a)" && ! has "RETURNED FAIL"' "row 1a decided, then no answer at all: row 1a, not FAIL row 9 (rc $RC): $(grep -E "A10.3|RETURNED|DID NOT" "$PHONE/out" | tr "\n" " ")"
# item 2: a BOOT0 sighting, then a new boot id (not yet booted), then the transport lost at the deadline:
# the BOOT0 sighting no longer counts (another boot answered since): the A10.4 step, not row 1a
T=fix5-b0-then-newboot; psetup fix5-b0-then-newboot; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 50 > "$PHONE/cap_secs"
echo 20 > "$PHONE/newboot_after"; echo 100000 > "$PHONE/bc_after"; echo 30 > "$PHONE/drop_after_b0"; touch "$PHONE/drop_forever"; PT6=30 GOSECS=50 GOENV="PANIC_BOOTC_SECS=5" pgo; GOENV=
check 'grep -qx late-newboot "$PHONE/events" && grep -qx getstate-dropped "$PHONE/events" && has "force-restarts" && ! has "A10.3 row 1a"' "BOOT0, then a new boot id, then a lost transport at the deadline: the A10.4 step (rc $RC, ${DUR}s): $(grep -E "A10.3|back on" "$PHONE/out" | tr "\n" " ")"
# item 3 (R2-3): the reboot comes after the grace period and the phone is back before T_disp + 6 min:
# the follow sees it and the normal restore runs (no RECOVERY left armed)
T=fix5-late-reboot; psetup fix5-late-reboot; echo 8 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 30 > "$PHONE/cap_secs"; PT6=60 GOSECS=30 pgo
check '[ $RC = 5 ] && has "TRIAL INDETERMINATE: the reboot request may have been accepted" && has "during the follow (the reboot came late)" && pf back=1 && [ "$(fv follow_back)" = "$(fv boot1)" ] && [ $(( $(fv t_back) - $(fv t_disp) )) -lt 40 ] && ! has "RECOVERY STILL ARMED" && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ] && lastv ok && has "RETURNED "' "a late reboot during the follow (after the grace): the return checks and the normal restore (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|follow|STILL|RETURNED" "$PHONE/out" | tr "\n" " ")"
check 'pf e2_xfer=ok && [ "$(fv e7_boot)" = "$(fv boot1)" ] && pf boot_after=ok && pf final_pair=bound' "the return evidence and the A9.3 after-checks were taken on the late boot"
# the request unresolved (the op started before its withdrawal), the reboot after it: the follow sees the
# return, no grace wait, the normal restore
T=fix5-unresolved-late; psetup fix5-unresolved-late; touch "$PHONE/nolaunch_reboot-recovery" "$PHONE/start_before_withdraw"; echo 4 > "$PHONE/late_delay"; echo 2 > "$PHONE/return_delay"; echo 30 > "$PHONE/cap_secs"; TOPW=8 PT6=60 GOSECS=30 pgo
check '[ $RC = 5 ] && has "TRIAL INDETERMINATE" && has "during the follow (the reboot came late)" && ! has "reboot ambiguous" && pf back=1 && [ "$(fv follow_back)" = "$(fv boot1)" ] && ! has "RECOVERY STILL ARMED" && [ "$(rec)" = $RESTORE ] && lastv ok' "an unresolved request whose reboot comes during the follow: the return checks and the normal restore (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|follow|STILL|ambiguous" "$PHONE/out" | tr "\n" " ")"
# a withdrawn request (18f: definite) and a new boot during its follow: no return evidence, unresolved, restored
T=fix5-refused-newboot; psetup fix5-refused-newboot; touch "$PHONE/nolaunch_reboot-recovery"; echo 25 > "$PHONE/newboot_after"; PT6=60 pgo
check '[ $RC = 4 ] && grep -qx late-newboot "$PHONE/events" && pf request=request && has "not scored as a return (unresolved)" && [ "$(fv back)" = unknown ] && [ "$(rec)" = $RESTORE ] && lastv ok && has "RETURNED INCONCLUSIVE"' "a new boot in the follow of a withdrawn request: restored, unresolved (rc $RC, ${DUR}s): $(grep -E "follow|scored|RETURNED" "$PHONE/out" | tr "\n" " ")"
# BOOT0 answering again after the return, then the late reboot's return within the window (the return
# checks once more, on the new boot)
T=fix5-late-newboot; psetup fix5-late-newboot; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 25 > "$PHONE/newboot_after"; PT6=60 pgo
check '[ $RC = 0 ] && grep -qx late-newboot "$PHONE/events" && has "TRIAL INDETERMINATE: the 4.9 boot id did not change" && has "during the follow (the reboot came late)" && pf back=1 && [ "$(fv boot1)" = "$(fv follow_back)" ] && [ "$(fv boot1)" != "$BOOT0" ] && [ "$(fv e7_boot)" = "$(fv boot1)" ] && [ "$(fv e2_boot)" = "$(fv boot1)" ] && ! has "RECOVERY STILL ARMED" && [ "$(rec)" = $RESTORE ] && lastv ok' "BOOT0 again, then the late return during the follow: the return checks on the new boot, the normal restore (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|follow|STILL|RETURNED" "$PHONE/out" | tr "\n" " ")"
# item 4 (R2-5): the evidence bound to the boot it was pulled on
T=fix5-ev-flip-lk; psetup fix5-ev-flip-lk; touch "$PHONE/flip_at_lk"; pgo
check 'grep -qx boot-flip-lk "$PHONE/events" && pf e7_boot=mismatch && [ -n "$(fv e2_boot)" ] && [ "$(fv e2_boot)" != "$(fv boot1)" ] && has "around the e7 pull" && has "NOTE E2 (pmsg) is not bound to the return.s boot" && ! has "RETURNED PASS" && lastv ok' "a reset right after the E7 pull: E7 mismatch, E2 on the old boot, neither evidence (rc $RC): $(grep -E "^(boot1|e[27]_boot)=" "$TD/panic/facts.txt" | tr "\n" " ")"
T=fix5-ev-flip-pmsg; psetup fix5-ev-flip-pmsg; touch "$PHONE/flip_at_pmsg"; pgo
check 'grep -qx boot-flip-pmsg "$PHONE/events" && pf e2_boot=mismatch && [ "$(fv e7_boot)" = "$(fv boot1)" ] && has "around the e2 pull" && has "NOTE E2 (pmsg) is not bound" && ! has "NOTE E7 (last_kmsg) is not bound" && ! has "RETURNED PASS"' "a reset during the E2 pull: E2 mismatch, E7 bound to the new boot (rc $RC): $(grep -E "^(boot1|e[27]_boot)=" "$TD/panic/facts.txt" | tr "\n" " ")"
T=fix5-ev-flip-rr; psetup fix5-ev-flip-rr; touch "$PHONE/flip_at_rr"; pgo
check 'grep -qx boot-flip-rr "$PHONE/events" && [ -n "$(fv e2_boot)" ] && [ "$(fv e2_boot)" = "$(fv e7_boot)" ] && [ "$(fv e2_boot)" != mismatch ] && [ "$(fv e2_boot)" != "$(fv boot1)" ] && has "NOTE E2 (pmsg) is not bound to the return.s boot" && has "NOTE E7 (last_kmsg) is not bound to the return.s boot" && ! has "RETURNED PASS"' "a reset after both pulls, before BOOT1: E2/E7 bound to the old boot, not the return's (rc $RC): $(grep -E "^(boot1|e[27]_boot)=" "$TD/panic/facts.txt" | tr "\n" " ")"
# item 5 (R2-4): a P0a PASS whose baseline has battery=unreadable: P1 refuses to start (the scorer's rule)
T=fix5-p1-battery; psetup fix5-p1-battery P1; mkdir -p "$PHONE/p0a/panic"
printf 'battery=unreadable\nrtc_alarm_irq=no\nrtc_alrm_pending=no\nrtc_alrm_time=00:00:00\nrtc_alrm_date=1970-01-01\nrtc_dmesg=0\ne6=0\n' > "$PHONE/p0a/panic/after-checks.txt"
p1led "$(shaf "$PHONE/p0a/panic/after-checks.txt")" "$PHONE/p0a"; pgo
gref "step P1: the P0a A9.3 baseline has no readable battery (panic-score.pl.s rule)" "a P0a baseline with battery=unreadable (the scorer would never compare it)"
# item 6: only 1 KiB of PARAM's block 1792 (dd exits 0): not read whole, no trial boot
T=fix5-a93-param1k; psetup fix5-a93-param1k; touch "$PHONE/param_short"; pgo; a93 "PARAM.s raw env block was not read whole" "a 1 KiB PARAM block (the old 628-byte check passed it)"

# ---- (fix6) Sol harness R4: one row 1a decision, the first poll at or after T_disp + 6 min ----------------
# r1a_once: the decision recorded exactly once
r1a_once() { [ "$(grep -c "^r1a_poll=" "$TD/panic/facts.txt")" = 1 ] && [ "$(grep -c "^still_boot0=" "$TD/panic/facts.txt")" = 1 ]; }
# item 1: BOOT0 seen early (td+16), then no transport until td+45, past the deadline (td+30): not row 1a,
# the A10.4 step; BOOT0 answering again later changes nothing (unresolved, never row 1a)
T=fix6-early-b0-silent; psetup fix6-early-b0-silent; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 40 > "$PHONE/cap_secs"
echo 9 > "$PHONE/drop_after_b0"; echo 45 > "$PHONE/drop_until"; PT6=30 GOSECS=40 pgo
check '[ $RC = 3 ] && grep -qx getstate-dropped "$PHONE/events" && pf r1a_poll=none && pf still_boot0=0 && r1a_once && has "A10.3: no transport at the poll of" && has "force-restarts" && ! has "A10.3 row 1a" && ! prog "capture-stop row-1a" && has "RETURNED INCONCLUSIVE (row -)" && ! has "RETURNED INCONCLUSIVE (row 1a)"' "an early BOOT0 sighting, then no transport at the deadline: not row 1a, the A10.4 step (rc $RC, ${DUR}s): $(grep -E "A10.3|RETURNED|r1a" "$PHONE/out" | tr "\n" " ")"
check 'has "TRIAL INDETERMINATE: the 4.9 boot id did not change" && has "panic: not row 1a (the poll at T_disp + 6 min: none)" && [ "$(fv back)" = unknown ] && lastv armed' "BOOT0 again after the silent deadline: unresolved, RECOVERY left to the handoff"
check '[ "$(fv t_r1a)" -ge $(( $(fv t_disp) + 30 )) ] && [ "$(fv t_r1a)" -le $(( $(fv t_disp) + 33 )) ]' "(fix6) the capture loop polls in the deadline second, not up to 10 s later: t_r1a - t_disp = $(( $(fv t_r1a) - $(fv t_disp) )) s"
# item 2: the deadline poll of the follow reads BOOT0, then the next get-state and boot id read are lost:
# row 1a stands (the old code reread the boot id after the loop)
T=fix6-follow-rr-loss; psetup fix6-follow-rr-loss; echo noop > "$PHONE/reboot_mode"; echo 12 > "$PHONE/rr_loss"; PT6=12 pgo
check '[ $RC = 3 ] && grep -qx rr-loss-armed "$PHONE/events" && pf r1a_poll=boot0 && pf still_boot0=1 && r1a_once && [ "$(fv t_still)" -ge $(( $(fv t_disp) + 12 )) ] && has "A10.3 row 1a: 4.9 answers with boot $BOOT0" && ! has "force-restarts" && has "RETURNED INCONCLUSIVE (row 1a)"' "BOOT0 at the follow's deadline poll, the reread lost: row 1a (rc $RC, ${DUR}s): $(grep -E "A10.3|RETURNED|lost" "$PHONE/out" | tr "\n" " ") / $(grep -E "lost|armed" "$PHONE/events" | tr "\n" " ")"
# item 2: the transport answers but the boot id is unreadable after the return (the old BOOT1 exit):
# the follow decides at the deadline; BOOT0 readable again by then: row 1a
T=fix6-noid-then-b0; psetup fix6-noid-then-b0; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 28 > "$PHONE/bootid_fail_after_pmsg"; PT6=40 pgo
check '[ $RC = 3 ] && grep -qx bootid-fail "$PHONE/events" && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && has "following boot $BOOT0" && pf r1a_poll=boot0 && pf still_boot0=1 && r1a_once && has "RETURNED INCONCLUSIVE (row 1a)" && ! has "force-restarts"' "an unreadable boot id after the return, BOOT0 again at the deadline: row 1a (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|A10.3|RETURNED" "$PHONE/out" | tr "\n" " ")"
# ... and still unreadable at the deadline: an answer without a boot id is not a BOOT0 answer (noid)
T=fix6-noid-at-dl; psetup fix6-noid-at-dl; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 100 > "$PHONE/bootid_fail_after_pmsg"; PT6=30 pgo
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && pf r1a_poll=noid && pf still_boot0=0 && r1a_once && has "but no boot id could be read: not a BOOT0 answer, not row 1a" && has "force-restarts" && ! has "A10.3 row 1a" && has "RETURNED INCONCLUSIVE (row -)" && [ "$(fv back)" = unknown ]' "the transport answers without a boot id at the deadline: not row 1a, the A10.4 step (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|A10.3|RETURNED" "$PHONE/out" | tr "\n" " ")"
# item 2: the first poll at or after the deadline is a boot id read of the return checks (the boot completes
# only at td+25); it reads BOOT0, then the transport is lost for good: row 1a (not the follow's later poll)
T=fix6-b0-in-checks; psetup fix6-b0-in-checks; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 24 > "$PHONE/bc_after"; echo 20 > "$PHONE/drop_after_b0"; touch "$PHONE/drop_forever"; PT6=20 pgo
check 'grep -qx getstate-dropped "$PHONE/events" && pf r1a_poll=boot0 && pf still_boot0=1 && r1a_once && [ "$(fv t_still)" -ge $(( $(fv t_disp) + 24 )) ] && has "RETURNED INCONCLUSIVE (row 1a)" && ! has "force-restarts"' "BOOT0 read at the deadline by the return checks, the transport lost after it: row 1a (rc $RC, ${DUR}s): $(grep -E "A10.3|RETURNED|INDETERMINATE" "$PHONE/out" | tr "\n" " ")"
# an unreadable boot id after the return, then the late reboot's return during the follow: the return
# checks once more on the new boot and the normal restore
T=fix6-noid-late-newboot; psetup fix6-noid-late-newboot; echo sameboot > "$PHONE/reboot_mode"; echo 8 > "$PHONE/return_delay"; echo 28 > "$PHONE/bootid_fail_after_pmsg"; echo 30 > "$PHONE/newboot_after"; PT6=60 pgo
check '[ $RC = 0 ] && grep -qx late-newboot "$PHONE/events" && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && has "during the follow (the reboot came late)" && pf back=1 && [ "$(fv boot1)" = "$(fv follow_back)" ] && [ "$(fv boot1)" != "$BOOT0" ] && ! has "RECOVERY STILL ARMED" && [ "$(rec)" = $RESTORE ] && lastv ok && ! grep -q "^r1a_poll=" "$TD/panic/facts.txt"' "an unreadable boot id, then the late return in the follow: the return checks on the new boot, the normal restore (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|follow|STILL|RETURNED" "$PHONE/out" | tr "\n" " ")"
# the decision is recorded once in the paths of fix5 too
T=fix6-once; for t in fix5-b0-drop fix5-b0-gone fix2-boot0-capture panic-1a panic-sameboot fix6-b0-in-checks; do TD=$W/$t/trial; check 'r1a_once' "$t: row 1a recorded once: $(grep -E "^(r1a_poll|still_boot0|t_still)=" "$TD/panic/facts.txt" | tr "\n" " ")"; done

# ---- (fix7) Sol harness R5: one return record (pt_poll), the restore decided by it --------------------------
# item 1: the late reboot's return (after the grace) is missed by every poll of the follow (no transport until
# the follow has decided "not row 1a") and seen by pt_dl_note's poll right after: the return checks and the
# normal restore (the old code promised the restore, then exited "RECOVERY STILL ARMED" with UNCERTAIN)
T=fix7-dlnote-back; psetup fix7-dlnote-back; echo 8 > "$PHONE/late_delay"; echo 3 > "$PHONE/return_delay"; echo 30 > "$PHONE/cap_secs"
echo "panic: not row 1a (the poll at T_disp + 6 min" > "$PHONE/gs_none_msg"; PT6=16 GOSECS=30 pgo
check 'grep -qx getstate-none-msg "$PHONE/events" && has "TRIAL INDETERMINATE: the reboot request may have been accepted" && pf r1a_poll=none && [ -n "$(lnum "first seen back at")" ] && [ "$(lnum "first seen back at")" -gt "$(lnum "panic: not row 1a (the poll at T_disp + 6 min: none)")" ] && [ -n "$(fv follow_back)" ] && [ "$(fv follow_back)" = "$(fv boot1)" ] && ! has "RECOVERY STILL ARMED" && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ] && lastv ok' "the return seen only by pt_dl_note after the follow: the normal restore (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|not row 1a|seen back|follow|STILL" "$PHONE/out" | tr "\n" " ")"
check 'pf back=1 && [ "$(fv t_back)" -gt $(( $(fv t_disp) + 16 )) ] && pf e2_xfer=ok && [ "$(fv e7_boot)" = "$(fv boot1)" ] && has "RETURNED "' "the return checks on the late boot, T_back after the deadline: $(grep -E "^(t_disp|t_back|boot1|e7_boot)=" "$TD/panic/facts.txt" | tr "\n" " ")"
# item 2: the return recorded, then the transport lost from the reset_reason read on, through the three BOOT1
# reads and 6 more polls (back only after the old code's second pass, at its exit): the reads retried with
# their own bound, never the follow, the restore after them
T=fix7-boot1-usb; psetup fix7-boot1-usb; echo 9 > "$PHONE/rr_drop"; GOENV="PANIC_BOOTC_SECS=60" pgo; GOENV=
check 'grep -qx rr-drop "$PHONE/events" && grep -qx rr-drop-end "$PHONE/events" && [ "$(grep -cx getstate-rrdrop "$PHONE/events")" = 9 ] && has "reading them again for up to 60s" && ! has "following boot" && ! has "TRIAL INDETERMINATE" && ! has "RECOVERY STILL ARMED" && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ] && lastv ok' "USB lost after the recorded return, back after 9 polls: no follow, RECOVERY restored (rc $RC, ${DUR}s): $(grep -E "again|INDETERMINATE|follow|STILL" "$PHONE/out" | tr "\n" " ")"
check '[ $RC = 0 ] && pf back=1 && [ "$(fv boot1)" = "$(fv boot_seen)" ] && pf boot_after=ok' "the return checks end on the recorded boot (rc $RC): $(grep -E "^(boot_seen|boot1|back)=" "$TD/panic/facts.txt" | tr "\n" " ")"
# the transport still lost after that bound: no follow, UNCERTAIN unchanged; it comes back as the run exits:
# the exit's restore restores RECOVERY (the old code had set UNCERTAIN, which refused it)
T=fix7-back-exit; psetup fix7-back-exit; echo 1 > "$PHONE/rr_drop"; echo "panic: the return was confirmed on the new boot" > "$PHONE/rr_drop_msg"; GOENV="PANIC_BOOTC_SECS=8" pgo; GOENV=
check '[ $RC = 1 ] && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && has "RECOVERY is restored on exit" && ! has "following boot" && [ "$(fv back)" = unknown ] && grep -qx rr-drop-end "$PHONE/events" && [ "$(rec)" = $RESTORE ] && lastv ok' "USB still lost after the bound, back at the exit: the exit's restore (rc $RC, ${DUR}s): $(grep -E "again|INDETERMINATE|confirmed|STILL" "$PHONE/out" | tr "\n" " ")"
# one lost kernel read after the recorded return: read again (the old code: "not on 4.9", UNCERTAIN, armed)
T=fix7-k1-lost; psetup fix7-k1-lost; echo fail > "$PHONE/k1_once"; GOENV="PANIC_BOOTC_SECS=30" pgo; GOENV=
check '[ $RC = 0 ] && grep -qx "k1-once fail" "$PHONE/events" && has "reading them again" && ! has "not on 4.9" && ! has "RECOVERY STILL ARMED" && pf back=1 && [ "$(rec)" = $RESTORE ] && lastv ok' "a lost kernel read after the recorded return: read again, RECOVERY restored (rc $RC): $(grep -E "kernel|again|STILL" "$PHONE/out" | tr "\n" " ")"
# a kernel read that answers another kernel after the recorded return: no return checks, UNCERTAIN unchanged:
# the exit's restore decides (it checks 4.9 itself)
T=fix7-k1-other; psetup fix7-k1-other; echo 6.12.93-crownlte > "$PHONE/k1_once"; pgo
check '[ $RC = 1 ] && grep -qx "k1-once 6.12.93-crownlte" "$PHONE/events" && has "RECOVERY STILL ARMED: back on .6.12.93-crownlte., not on 4.9" && [ "$(rec)" = $RESTORE ] && lastv ok' "another kernel read once after the recorded return: the exit's restore (rc $RC): $(grep -E "kernel|STILL" "$PHONE/out" | tr "\n" " ")"
# BOOT0 read again after a return recorded on another boot: no follow, the exit's restore asks rt-op.sh,
# which refuses it while the reboot is requested on that boot
T=fix7-boot0-again; psetup fix7-boot0-again; echo "$BOOT0" > "$PHONE/boot_revert"; pgo
check '[ $RC = 3 ] && grep -qx boot-revert "$PHONE/events" && has "a later read answered with the old boot id" && ! has "the trial did not run" && has "RECOVERY is restored on exit" && ! has "following boot" && [ "$(fv back)" = unknown ] && lastv armed' "BOOT0 again after the recorded return: no did-not-run line (R7), no follow; rt-op.sh decides on exit (rc $RC, ${DUR}s): $(grep -E "INDETERMINATE|confirmed|STILL|journal" "$PHONE/out" | tr "\n" " ")"
# item 3: the transport answers just before the deadline, the boot id (BOOT0) just after it, then no transport:
# a BOOT0 answer at the deadline (timed by its boot id reply): row 1a (the old code took the transport's time,
# so the next poll, with no transport, decided "not row 1a")
T=fix7-b0-straddle; psetup fix7-b0-straddle; echo noop > "$PHONE/reboot_mode"; echo "8 12" > "$PHONE/bid_straddle"; PT6=12 pgo
check '[ $RC = 3 ] && grep -q "^bid-straddle gs=\([89]\|1[01]\) reply=1[3-9]$" "$PHONE/events" && pf r1a_poll=boot0 && pf still_boot0=1 && r1a_once && [ "$(fv t_still)" -gt $(( $(fv t_disp) + 12 )) ] && has "A10.3 row 1a: 4.9 answers with boot $BOOT0" && ! has "force-restarts" && has "RETURNED INCONCLUSIVE (row 1a)"' "a BOOT0 reply just after the deadline to a transport reply just before it: row 1a (rc $RC, ${DUR}s): $(grep bid-straddle "$PHONE/events") $(grep -E "A10.3|RETURNED" "$PHONE/out" | tr "\n" " ")"

# ---- (fix8) Sol harness R6: the return record read again right before every force-restart / wait line ------
# The fire deadline (T_write + 20) passes during a poll; pt_dl_note's own poll then straddles T_disp + 30 with
# an unreadable boot id (no decision), and pt_row1a's poll right after it sees the new boot complete on 4.9: the
# late note, no A10.4 step (the old code tested T_BACK only before pt_row1a and printed the force restart)
T=fix8-dlnote-straddle; psetup fix8-dlnote-straddle; touch "$PHONE/fake_twrite"; echo "20 30" > "$PHONE/dl_straddle"; echo 30 > "$PHONE/bc_after"
PT6=30 GOENV="PANIC_T3=20" pgo; GOENV=
SB=$(sed -n 's/^dl-straddle-b gs=\([0-9]*\) reply=\([0-9]*\)$/\1 \2/p' "$PHONE/events"); read -r SBG SBR <<< "${SB:-99 0}"
check 'grep -q "^dl-straddle-a " "$PHONE/events" && [ "$SBG" -lt 30 ] && [ "$SBR" -gt 30 ] && pf r1a_poll=other && r1a_once && [ "$(fv t_r1a)" -gt $(( $(fv t_disp) + 30 )) ]' "the sequence: fire deadline passed in a poll, pt_dl_note's poll at td+$SBG answered (no boot id) at td+$SBR, pt_row1a's poll decided: $(grep dl-straddle "$PHONE/events" | tr "\n" " ") $(grep -E "^(r1a_poll|t_r1a|t_disp)=" "$TD/panic/facts.txt" | tr "\n" " ")"
check '[ $RC = 0 ] && ! has "force-restarts" && has "first seen back at" && [ "$(grep -c "A10.3: NOT BACK" "$PHONE/out")" = 1 ] && pf back=1 && [ "$(fv t_back)" -gt $(( $(fv t_disp) + 30 )) ] && [ "$(rec)" = $RESTORE ] && [ "$(nrestore)" = 1 ] && lastv ok' "the return written by pt_row1a's poll inside pt_dl_note: the late note, no force-restart step, the normal restore (rc $RC, ${DUR}s): $(grep -E "NOT BACK|back on Lineage|RETURNED" "$PHONE/out" | tr "\n" " ")"
# A return recorded, then BOOT0 read again by the first poll at or after T_disp + 20 (the BOOT1 read, after a
# reset_reason read held past it): recorded as the row 1a poll, but no fenced-handoff line; pt_back_exit
T=fix8-b0-after-back; psetup fix8-b0-after-back; echo "$BOOT0" > "$PHONE/boot_revert"; echo 20 > "$PHONE/rr_wait"; pgo
check '[ $RC = 3 ] && grep -q "^rr-wait 2[1-9]$" "$PHONE/events" && grep -qx boot-revert "$PHONE/events" && [ -n "$(fv t_back_seen)" ] && [ "$(fv t_back_seen)" -lt $(( $(fv t_disp) + 20 )) ] && pf r1a_poll=boot0 && r1a_once && has "after the return was recorded on the new boot" && ! has "A10.3 row 1a: 4.9 answers" && ! has "fenced handoff" && has "RECOVERY is restored on exit" && ! has "following boot" && has "does not undo it" && ! has "the trial did not run"' "BOOT0 at the row 1a deadline after a recorded return: no handoff line, no did-not-run line (R7), the exit's restore decides (rc $RC, ${DUR}s): $(grep -E "A10.3|confirmed|handoff" "$PHONE/out" | tr "\n" " ")"

if [ "$fails" = 0 ]; then echo "run-trial-test: PASS $checks checks"; else echo "run-trial-test: FAIL $fails of $checks"; exit 1; fi

#!/bin/bash
# Host test of run-trial.sh, restore-after-hang.sh, rt-journal.sh and rt-op.sh (round 14) against a
# mocked phone. The fake adb keeps the phone's state in files and runs the REAL rt-op.sh, detached
# like on the phone, with the phone's paths mapped to those files. Images are modelled as files
# that hold their own sha256 (a fake sha256sum prints that, a fake dd copies it, optionally
# slowly), so the normal image 8763860c... can be modelled. Modelled timings (Sol R9): the adb
# client returning before the remote write ends or failing although the write goes on; a reboot
# accepted late; transient offline/unauthorized states; HUP; SIGKILL of the PC script and of the
# phone-side writer.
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
checks=0; fails=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; }

# identity cygpath (the fakes turn \ into /)
printf '#!/bin/bash\n[ "$1" = -w ] || [ "$1" = -u ] && shift\necho "$1"\n' > "$W/cygpath"
# fake capture: -File <script> -Seconds <n> -Out <file>; behaviour from $PHONE/cap_mode
cat > "$W/ps" <<'EOF'
#!/bin/bash
P=$PHONE
f=; secs=; out=
while [ $# -gt 0 ]; do case "$1" in -File) f=$2; shift ;; -Seconds) secs=$2; shift ;; -Out) out=${2//\\//}; shift ;; esac; shift; done
echo "capture file=$f seconds=$secs out=$out" >> "$P/calls.log"
echo $$ > "$P/capture.pid"
mode=ok; [ -e "$P/cap_mode" ] && read -r mode < "$P/cap_mode"
cs=3; [ -e "$P/cap_secs" ] && read -r cs < "$P/cap_secs"
[ "$mode" = fail ] && { echo "port: failed"; exit 1; }
echo "READY sent at 0.5s"
[ "$mode" != probefalse ] && echo "PROBE + ROMRAM-START sent at 1.0s"
sleep "$cs"
rec='14,2025,36023837,-;crownlte-diag: ROMRAM container outer_pid=142 started at 33834 ms; SIGKILL at 575 s; restart at 600 s'
case $mode in
ok) printf '%s\n' "$rec" >> "$out"; echo "done bytes=120 probeSent=True" ;;
nostart) printf 'serial without the container record\n' >> "$out"; echo "done bytes=34 probeSent=True" ;;
ready) printf 'serial' >> "$out"; echo "done bytes=6" ;;	# a READY-only capture (older packs)
bytes0) : >> "$out"; echo "done bytes=0 probeSent=True" ;;
probefalse) printf 'serial' >> "$out"; echo "done bytes=6 probeSent=False" ;;
noline) echo "port: something" ;;
failafter) printf '%s\n' "$rec" >> "$out"; echo "done bytes=120 probeSent=True"; exit 1 ;;
esac
exit 0
EOF
# the phone's tools for the mapped rt-op.sh: images hold their own hash
mkdir -p "$W/fbin"
cat > "$W/fbin/sha256sum" <<'EOF'
#!/bin/bash
for f; do [ -f "$f" ] || { echo "sha256sum: $f: No such file" >&2; exit 1; }; read -r h < "$f"; echo "$h  $f"; done
EOF
cat > "$W/fbin/dd" <<'EOF'
#!/bin/bash
for a; do case "$a" in if=*) i=${a#if=} ;; of=*) o=${a#of=} ;; esac; done
k=restore; [[ $i == */staged ]] && k=flash
echo "dd-$k-start" >> "$PHONE/events"; touch "$PHONE/dd_${k}_started"; echo $$ > "$PHONE/dd.pid"
s=0; [ -e "$PHONE/dd_slow" ] && read -r s < "$PHONE/dd_slow"
[ -e "$PHONE/dd_hang" ] && s=30
sleep "$s"
cp "$i" "$o" || exit 1
echo "dd-$k-end" >> "$PHONE/events"
EOF
printf '#!/bin/bash\nexit 0\n' > "$W/fbin/sync"
# fake adb. State files: online, tseq (transport states to return first), kernel, RECOVERY,
# bright, staged, boot, journal, journal_ro, journal_unreadable, reboot_mode, return_delay,
# late_delay, reboot_slow, dispatch_rc, nolaunch, bootid_unreadable, bright_after_flash.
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
newboot() { echo 1111aaaa-2222-3333-4444-$(printf '%012d' $RANDOM) > "$P/boot"; }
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
	*) sha256sum < "$src" | cut -c1-64 > "$P/staged" ;;
	esac
	echo "1 file pushed" ;;
reboot)
	[ -e "$P/online" ] || { echo "error: no devices/emulators found"; exit 1; }
	mode=$(rd reboot_mode ok); d=$(rd return_delay 2); late=$(rd late_delay 0)
	[ -e "$P/reboot_slow" ] && { touch "$P/reboot_started"; sleep "$(rd reboot_slow 2)"; }
	case $mode in
	refused) echo "error: device offline"; exit 1 ;;
	noop) exit 0 ;;
	esac
	( sleep "$late"
	  echo "rebooted recovery=$(rd RECOVERY)" >> "$P/events"; touch "$P/rebooted_flag"
	  rm -f "$P/online"
	  [ "$mode" = noreturn ] && exit 0
	  sleep "$d"
	  case $mode in
	  sameboot) ;;
	  emptyboot) touch "$P/bootid_unreadable"; newboot ;;
	  *) newboot ;;
	  esac
	  touch "$P/online" ) > /dev/null 2>&1 < /dev/null &
	[ "$mode" = clientfail ] && { echo "error: protocol fault (couldn't read status): connection reset"; exit 1; }
	exit 0 ;;
shell)
	[ -e "$P/online" ] || { echo "error: device offline" >&2; exit 1; }
	shift; c="$*"
	J=/data/local/tmp/trial-journal
	case "$c" in
	"uname -r") rd kernel 4.9.337-lineage ;;
	"getprop sys.boot_completed") echo 1 ;;
	"cat /proc/sys/kernel/random/boot_id") [ -e "$P/bootid_unreadable" ] && exit 1; rd boot "" ;;
	*"sha256sum /data/local/tmp/bright-recovery.img"*) echo "$(rd bright)  /data/local/tmp/bright-recovery.img" ;;
	*"sha256sum /dev/block/by-name/RECOVERY"*) echo "$(rd RECOVERY)  /dev/block/by-name/RECOVERY" ;;
	*"sha256sum /data/local/tmp/trial-recovery.img"*) echo "$(rd staged)  /data/local/tmp/trial-recovery.img" ;;
	*"sha256sum /data/local/tmp/rt-op.sh"*) [ -e "$P/opsha" ] && echo "$(rd opsha)  /data/local/tmp/rt-op.sh" ;;
	*"sha256sum /dev/block/by-name/BOOT"*) echo "bbbb  /dev/block/by-name/BOOT" ;;
	*"grep ^boot="*) echo "boot=booted" ;;
	*"tail -n 80 $J"*) [ -e "$P/journal_unreadable" ] && exit 1; touch "$P/journal"; tail -n 80 "$P/journal"; echo @rtj-end ;;
	*"echo \""*"\" >> $J && sync"*)
		[ -e "$P/journal_ro" ] && { echo "sh: can't create $J: Read-only file system"; exit 1; }
		l=${c#*echo \"}; l=${l%%\" >> *}; echo "$l" >> "$P/journal" ;;
	*"kill -0 "*" || kill -0 -- -"*)	# the writer's shell or its dd (its process group on the phone)
		p=${c#*kill -0 }; p=${p%% *}; a=1
		kill -0 "$p" 2>/dev/null && a=0
		[ -e "$P/dd.pid" ] && kill -0 "$(cat "$P/dd.pid")" 2>/dev/null && a=0
		echo "alive=$a" ;;
	*"setsid sh /data/local/tmp/rt-op.sh "*)
		a=${c#*rt-op.sh }; a=${a%% </dev/null*}
		read -r op id src sha <<< "$a"
		src=${src/\/data\/local\/tmp\/trial-recovery.img/$P/staged}
		src=${src/\/data\/local\/tmp\/bright-recovery.img/$P/bright}
		echo "dispatch $op $id" >> "$P/events"
		if [ ! -e "$P/nolaunch" ]; then
			( PATH=$W_FBIN:$PATH exec bash "$P/rt-op.sh" "$op" "$id" "$src" "$sha" ) > /dev/null 2>&1 < /dev/null &
		fi
		exit "$(rd dispatch_rc 0)" ;;
	*"rm -f /data/local/tmp/trial-recovery.img"*) touch "$P/trial_removed" ;;
	*pmsg-ramoops*) echo "[  602.284874] reboot: Restarting system" ;;
	*reset_reason*) echo "reason" ;;
	*) echo "UNEXPECTED shell $c" >> "$P/calls.log"; exit 1 ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
chmod +x "$W/cygpath" "$W/ps" "$W/adb" "$W/fbin/"*
printf 'capture script\n' > "$W/cap.ps1"
export W_FBIN=$W/fbin

# setup <name>: a phone on 4.9 with the normal RECOVERY and bright image, and a trial dir. The
# phone's rt-op.sh is the real one with the phone's paths mapped to the state files.
setup() {
	T=$1
	PHONE=$W/$T; export PHONE
	mkdir -p "$PHONE/trial"
	TD=$PHONE/trial
	head -c 4096 /dev/urandom > "$TD/recovery.img"
	IMG=$(sha256sum < "$TD/recovery.img" | cut -c1-64)
	: > "$PHONE/calls.log"; : > "$PHONE/events"; : > "$PHONE/journal"
	touch "$PHONE/online"
	echo 4.9.337-lineage > "$PHONE/kernel"
	echo $RESTORE > "$PHONE/RECOVERY"; echo $RESTORE > "$PHONE/bright"
	echo $BOOT0 > "$PHONE/boot"
	sed -e "s#/data/local/tmp/trial-journal#$PHONE/journal#" -e "s#/data/local/tmp/rt-op.pid#$PHONE/rt-op.pid#" \
	    -e "s#/dev/block/by-name/RECOVERY#$PHONE/RECOVERY#" -e "s#/proc/sys/kernel/random/boot_id#$PHONE/boot#" \
	    "$SRC/rt-op.sh" > "$PHONE/rt-op.sh"
}
renv() { echo PHONE="$PHONE" W_FBIN="$W_FBIN" RUN_TRIAL_ADB="$W/adb" RUN_TRIAL_PS="$W/ps" RUN_TRIAL_CYGPATH="$W/cygpath" RUN_TRIAL_TOOLS="$SRC" RUN_TRIAL_REBOOT_GRACE=${TGRACE:-4} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 RETURN_SECS=${TRET:-15}; }
go() { local t0=$SECONDS; env $(renv) timeout 300 bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?; DUR=$((SECONDS - t0)); }
go_sig() { # $1 signal, $2 file that marks the moment
	local p i
	# --default-signal: the signal may arrive ignored (nohup, a background runner)
	env --default-signal=INT,TERM,HUP $(renv) bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1 &
	p=$!
	for i in $(seq 1 300); do [ -e "$2" ] && break; sleep 0.1; done
	sleep 0.3
	kill -"$1" "$p"
	wait "$p"; RC=$?
}
# the restorer's process guard looks only at this test's own processes (other test runs may run alongside)
rah() { env PHONE="$PHONE" W_FBIN="$W_FBIN" RAH_PROC_RE="$W/.*(run-trial|modem-m1-run)[.]sh( |\$)" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=${RWAIT:-20} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RAH" "$@" > "$PHONE/out" 2>&1; RC=$?; }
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
nrestore() { grep -c " restore start " "$PHONE/journal"; }

# ---- the normal run ---------------------------------------------------------------------
T=normal; setup normal; go
check '[ $RC = 0 ]' "rc $RC: $(tail -3 "$PHONE/out" | tr "\n" " ")"
check '[ "$(rec)" = $RESTORE ] && [ -e "$PHONE/trial_removed" ]' "RECOVERY not restored, or staged image left"
check 'has "preflight: 4.9 phone, normal RECOVERY, verified restore source" && has "RECOVERY=$IMG BOOT=bbbb"' "preflight/readback lines"
check 'has "capture 3s + reboot recovery" && has "capture done (rc 0): done bytes=120 probeSent=True"' "capture lines"
check 'has "wait for Lineage" && has "kernel 4.9.337-lineage" && has "RECOVERY restored" && has "serial bytes"' "return lines"
check 'pinned' "an adb call not pinned to PHONE_SERIAL"
check 'jr " flash start " && jr " flash done $IMG" && jr " reboot pending $BOOT0" && jr " reboot confirmed " && jr " restore done $RESTORE"' "journal lines: $(tr "\n" "|" < "$PHONE/journal")"
check 'jbefore " flash done " " reboot pending " && jbefore " reboot confirmed " " restore start "' "journal order"
check 'grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "the reboot did not happen with the trial image"
check 'prog flash-start && prog "flash-done rc=0" && prog reboot-start && prog "restore-done rc=0" && [ -s "$TD/journal-tail.txt" ]' "progress log / journal tail"
check '! grep -q UNEXPECTED "$PHONE/calls.log"' "unexpected adb call: $(grep UNEXPECTED "$PHONE/calls.log" | head -1)"

T=serial-preset; setup serial-preset
env $(renv) ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && ! grep -v "^\[emulator-5554\] " "$PHONE/calls.log" | grep -q "^\["' "a preset ANDROID_SERIAL is kept (default pin only)"
T=ready-capture; setup ready-capture; echo ready > "$PHONE/cap_mode"; go
check '[ $RC = 0 ]' "a READY-only capture (legacy, no container record needed) passes (rc $RC)"
T=archive; setup archive; for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log journal-tail.txt; do echo old > "$TD/$f"; done; go
check '[ $RC = 0 ] && has "earlier attempt.s files moved to $TD/attempt-" && [ "$(cat "$TD"/attempt-*/done.flag)" = old ] && [ "$(cat "$TD"/attempt-*/journal-tail.txt)" = old ]' "archiving (rc $RC)"

# ---- refusals before arming (nothing written) ----------------------------------------------
T=not-49; setup not-49; echo 6.12.93-crownlte > "$PHONE/kernel"; go
check '[ $RC = 1 ] && has "refused: the phone is not on its normal 4.9 system" && [ "$(ev dd-flash-start)" = 0 ]' "not on 4.9 (rc $RC)"
T=recovery-not-normal; setup recovery-not-normal; echo abcd > "$PHONE/RECOVERY"; go
check '[ $RC = 1 ] && has "refused: RECOVERY is not the normal image before the trial" && [ "$(ev dd-flash-start)" = 0 ]' "RECOVERY not normal (rc $RC)"
T=bright-wrong; setup bright-wrong; echo 0000 > "$PHONE/bright"; go
check '[ $RC = 1 ] && has "refused: /data/local/tmp/bright-recovery.img on the phone is missing or not the normal image" && [ "$(ev dd-flash-start)" = 0 ]' "bad source (rc $RC)"
T=boot0-unreadable; setup boot0-unreadable; touch "$PHONE/bootid_unreadable"; go
check '[ $RC = 1 ] && has "refused: the 4.9 boot id is unreadable" && [ "$(ev dd-flash-start)" = 0 ]' "unreadable boot id (rc $RC)"
T=journal-ro; setup journal-ro; touch "$PHONE/journal_ro"; go
check '[ $RC = 1 ] && has "refused: the phone journal /data/local/tmp/trial-journal is missing or unwritable" && [ "$(ev dd-flash-start)" = 0 ]' "R14: unwritable journal (rc $RC)"
T=journal-unreadable; setup journal-unreadable; touch "$PHONE/journal_unreadable"; go
check '[ $RC = 1 ] && [ "$(ev dd-flash-start)" = 0 ]' "R14: unreadable journal (rc $RC)"
T=unfinished-other-boot; setup unfinished-other-boot; echo "old-f flash start 999999 $BOOTX" > "$PHONE/journal"; go
check '[ $RC = 1 ] && has "refused: the journal shows old-f flash started on another boot" && [ "$(ev dd-flash-start)" = 0 ]' "R14: unfinished write from another boot (rc $RC)"
T=pending-this-boot; setup pending-this-boot; echo "old reboot pending $BOOT0" > "$PHONE/journal"; go
check '[ $RC = 1 ] && has "refused: the journal shows reboot old pending on this boot" && [ "$(ev dd-flash-start)" = 0 ]' "R14: reboot pending on this boot (rc $RC)"
T=pending-happened; setup pending-happened; echo "old reboot pending $BOOTX" > "$PHONE/journal"; go
check '[ $RC = 0 ] && jr "old reboot confirmed $BOOT0"' "R14: a pending reboot from an earlier boot is confirmed (rc $RC)"

# ---- Sol R9 reproductions -------------------------------------------------------------------
# HUP in the middle of the flash write: the write finishes (journal), then the restore
T=hup-mid-flash; setup hup-mid-flash; echo 3 > "$PHONE/dd_slow"
go_sig HUP "$PHONE/dd_flash_started"
check '[ $RC = 129 ] && has "interrupted (HUP) during flash: finishing it first"' "HUP mid-flash (rc $RC)"
check 'before dd-flash-end dd-restore-start && jbefore " flash done " " restore start " && [ "$(rec)" = $RESTORE ]' "restore over a live flash: $(tr "\n" " " < "$PHONE/events")"
check '[ "$(grep -c "^rebooted" "$PHONE/events")" = 0 ]' "rebooted after HUP"
T=term-mid-flash; setup term-mid-flash; echo 3 > "$PHONE/dd_slow"
go_sig TERM "$PHONE/dd_flash_started"
check '[ $RC = 143 ] && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "TERM mid-flash (rc $RC)"
T=int-mid-flash; setup int-mid-flash; echo 3 > "$PHONE/dd_slow"
set -m; go_sig INT "$PHONE/dd_flash_started"; set +m
check '[ $RC = 130 ] && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "INT mid-flash (rc $RC)"
# the adb client fails (transport loss) while the remote write goes on and finishes later
T=client-rc1; setup client-rc1; echo 1 > "$PHONE/dispatch_rc"; echo 2 > "$PHONE/dd_slow"; go
check '[ $RC = 0 ] && jbefore " flash done " " reboot pending " && [ "$(rec)" = $RESTORE ]' "client rc 1, write finished later (rc $RC)"
check 'before dd-flash-end rebooted && before rebooted dd-restore-start' "a write was not awaited: $(tr "\n" " " < "$PHONE/events")"
# a write that never ends within the bound: uncertain, nothing written over it
T=flash-uncertain; setup flash-uncertain; touch "$PHONE/dd_hang"; TOPW=3 go
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED" && [ "$(nrestore)" = 0 ] && prog flash-uncertain' "uncertain flash (rc $RC)"
# the reboot is accepted late (after the grace): no restore under the pending reboot
T=reboot-late; setup reboot-late; echo 8 > "$PHONE/late_delay"; echo 2 > "$PHONE/return_delay"; go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the reboot request may have been accepted" && [ "$(nrestore)" = 0 ]' "late reboot: restored or wrong rc ($RC)"
check 'jr " reboot indeterminate $BOOT0"' "indeterminate reboot not journaled"
waitfor "$PHONE/rebooted_flag" 150; sleep 3
check 'grep -q "^rebooted recovery=$IMG" "$PHONE/events" && [ "$(rec)" = $IMG ]' "RECOVERY changed before the late reboot"
rah
check '[ $RC = 0 ] && has "journal: reboot-happened" && jr " reboot confirmed " && [ "$(rec)" = $RESTORE ]' "after the late reboot restore-after-hang restores (rc $RC)"
# one transient offline (and unauthorized) does not end the watch: a no-op reboot stays indeterminate
T=transient; setup transient; echo noop > "$PHONE/reboot_mode"; printf 'offline\noffline\noffline\nunauthorized\n' > "$PHONE/tseq"; TGRACE=10 go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the reboot request may have been accepted, but the 4.9 boot .* is still there after" && [ "$(nrestore)" = 0 ] && [ "$(rec)" = $IMG ]' "transient offline/unauthorized taken as gone (rc $RC)"
# a single transient 'none' between device answers does not end the watch either
T=transient-none; setup transient-none; echo noop > "$PHONE/reboot_mode"; printf 'none\ndevice\nnone\n' > "$PHONE/tseq"; go
check '[ $RC = 3 ] && has "is still there after" && [ "$(nrestore)" = 0 ]' "a transient none taken as gone (rc $RC)"
# a refusal that is definite before dispatch: restore now, rc 4
T=refused; setup refused; echo refused > "$PHONE/reboot_mode"; echo 60 > "$PHONE/cap_secs"; go
check '[ $RC = 4 ] && has "TRIAL FAILED: reboot request refused" && jr " reboot refused" && [ "$(rec)" = $RESTORE ] && [ $DUR -lt 40 ] && capdead' "definite refusal (rc $RC, $DUR s)"
# an error from adb that is not a definite refusal: the request may have gone through (it does)
T=clientfail-accepted; setup clientfail-accepted; echo clientfail > "$PHONE/reboot_mode"; go
check '[ $RC = 0 ] && has "it may have been accepted" && grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "non-definite reboot error (rc $RC)"
# SIGKILL of run-trial.sh mid-flash: the phone-side write finishes; the hang restorer waits for it
T=kill9-mid-flash; setup kill9-mid-flash; echo 4 > "$PHONE/dd_slow"
env $(renv) bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1 & p=$!
waitfor "$PHONE/dd_flash_started"
# the run-trial.sh process itself (under Cygwin, $! can be an exec stub): by its command line
for c in /proc/[0-9]*/cmdline; do
	l=$(tr '\0' ' ' < "$c" 2>/dev/null) || continue
	[[ $l == *"run-trial.sh $TD "* ]] && kill -9 "$(basename "$(dirname "$c")")" 2>/dev/null
done
kill -9 $p 2>/dev/null; wait $p 2>/dev/null
check '! grep -qa "run-trial.sh $TD " /proc/[0-9]*/cmdline 2>/dev/null' "run-trial.sh survived SIGKILL"
rah
check '[ $RC = 0 ] && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "after SIGKILL: restore over the live flash, or not restored (rc $RC): $(tr "\n" " " < "$PHONE/events")"
# SIGKILL of the phone-side writer shell mid-dd: its dd goes on (same process group on the
# phone); nothing may be written until that dd has ended too, then the entry is closed
T=writer-killed; setup writer-killed; echo 40 > "$PHONE/dd_slow"
env $(renv) RTJ_OPWAIT=4 bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1 & p=$!
waitfor "$PHONE/dd_flash_started"; kill -9 "$(cat "$PHONE/rt-op.pid")"; wait $p; RC=$?
check '[ $RC = 3 ] && [ "$(nrestore)" = 0 ]' "uncertain after the writer died (rc $RC)"
TOPW=4 rah
check '[ $RC = 3 ] && has "is still running" && [ "$(ev dd-restore-start)" = 0 ]' "restorer wrote while the orphan dd ran (rc $RC)"
TOPW=60 rah
check '[ $RC = 0 ] && jr " flash abandoned " && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "dead writer not closed / not restored after its dd (rc $RC)"
# rt-op.sh itself refuses a second writer while one runs (busy), without a start line
T=op-busy; setup op-busy; echo $IMG > "$PHONE/staged"; echo 4 > "$PHONE/dd_slow"
( PATH=$W_FBIN:$PATH bash "$PHONE/rt-op.sh" flash b1 "$PHONE/staged" $IMG ) > /dev/null 2>&1 & p=$!
waitfor "$PHONE/dd_flash_started"
( PATH=$W_FBIN:$PATH bash "$PHONE/rt-op.sh" restore b2 "$PHONE/bright" $RESTORE ) > /dev/null 2>&1; wait $p
check 'jr "^b2 restore failed busy$" && ! jr "^b2 restore start" && jr "^b1 flash done $IMG" && [ "$(rec)" = $IMG ]' "busy writer not refused: $(tr "\n" "|" < "$PHONE/journal")"
# rt-op.sh refuses a source whose hash is wrong, before writing
T=op-badsrc; setup op-badsrc; echo abcd > "$PHONE/staged"
( PATH=$W_FBIN:$PATH bash "$PHONE/rt-op.sh" flash c1 "$PHONE/staged" $IMG ) > /dev/null 2>&1
check 'jr "^c1 flash failed source-sha$" && [ "$(rec)" = $RESTORE ] && [ "$(ev dd-flash-start)" = 0 ]' "bad source written"
# the boot id after the return is unreadable: rc 6, no restore (also with a failed capture)
T=empty-boot1; setup empty-boot1; echo emptyboot > "$PHONE/reboot_mode"; echo bytes0 > "$PHONE/cap_mode"; go
check '[ $RC = 6 ] && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && [ "$(nrestore)" = 0 ] && has "RECOVERY STILL ARMED"' "empty BOOT1 (rc $RC)"
# the same boot after the return: indeterminate, no restore
T=same-boot1; setup same-boot1; echo sameboot > "$PHONE/reboot_mode"; echo 14 > "$PHONE/return_delay"; TGRACE=10 go
check '[ $RC = 3 ] && has "TRIAL INDETERMINATE: the 4.9 boot id did not change" && [ "$(nrestore)" = 0 ]' "same boot after the return (rc $RC)"
# launch evidence
for m in bytes0 probefalse noline fail failafter nostart; do
	T=capture-$m; setup capture-$m; echo $m > "$PHONE/cap_mode"; go
	case $m in	# each guard by its own message
	bytes0) why="the capture received 0 bytes" ;;
	probefalse) why="never sent PROBE/START" ;;
	noline) why="no 'done bytes=' line" ;;
	fail|failafter) why="capture script exited 1" ;;
	nostart) why="ROMRAM container outer_pid=... started' record" ;;
	esac
	check '[ $RC = 5 ] && has "TRIAL FAILED: .*$why" && [ "$(rec)" = $RESTORE ] && has "RECOVERY restored, but the trial itself FAILED (rc 5)"' "capture $m: rc $RC, or not '$why'"
done
check 'has "no .ROMRAM container outer_pid=... started. record"' "S68: missing container record not named"
# the phone does not come back; a failing restore; TERM during the capture and mid-reboot
T=no-return; setup no-return; echo noreturn > "$PHONE/reboot_mode"; TRET=3 go
check '[ $RC = 2 ] && has "PHONE DID NOT RETURN (hang?)" && has "RECOVERY STILL ARMED"' "no return (rc $RC)"
T=restore-fails; setup restore-fails	# the restore source goes bad while the phone is in the trial
( waitfor "$PHONE/rebooted_flag" 300; echo 0000 > "$PHONE/bright" ) & go; wait
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing or not the normal image" && [ "$(rec)" = $IMG ]' "restore refused on a bad source (rc $RC)"
T=term-capture; setup term-capture; echo 60 > "$PHONE/cap_secs"; echo 60 > "$PHONE/return_delay"
go_sig TERM "$PHONE/rebooted_flag"
check '[ $RC = 3 ] && has "interrupted (TERM)" && has "RECOVERY STILL ARMED" && capdead && [ "$(nrestore)" = 0 ]' "TERM during the capture (rc $RC)"
T=term-mid-reboot; setup term-mid-reboot; echo 3 > "$PHONE/reboot_slow"; echo 30 > "$PHONE/return_delay"
go_sig TERM "$PHONE/reboot_started"
check '[ $RC = 3 ] && has "interrupted (TERM) during reboot: finishing it first" && has "RECOVERY STILL ARMED" && [ "$(nrestore)" = 0 ] && jr " reboot pending "' "TERM mid-reboot (rc $RC)"
# the sleep trials' call
T=sleep-call; setup sleep-call; cp "$W/cap.ps1" "$PHONE/romram-capture.ps1"
(cd "$PHONE" && env $(renv) RETURN_SECS=600 timeout 300 bash "$RT" "$TD" 470 romram-capture.ps1) > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && grep -q "^capture file=romram-capture.ps1 seconds=470 " "$PHONE/calls.log" && has "capture 470s + reboot recovery"' "sleep-trial call (rc $RC)"

# ---- restore-after-hang.sh --------------------------------------------------------------------
T=rah-already; setup rah-already; rah
check '[ $RC = 0 ] && has "RECOVERY already the normal image" && [ "$(ev dd-restore-start)" = 0 ] && pinned && pinned_s' "already normal (rc $RC)"
T=rah-restore; setup rah-restore; echo abcd > "$PHONE/RECOVERY"; rah
check '[ $RC = 0 ] && has "RECOVERY restored ($RESTORE)" && [ "$(rec)" = $RESTORE ] && jr " restore done $RESTORE" && pinned_s' "restore (rc $RC)"
T=rah-bright-wrong; setup rah-bright-wrong; echo abcd > "$PHONE/RECOVERY"; echo 0000 > "$PHONE/bright"; rah
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing" && [ "$(ev dd-restore-start)" = 0 ]' "bad source (rc $RC)"
T=rah-no-adb; setup rah-no-adb; rm -f "$PHONE/online"; RWAIT=3 rah
check '[ $RC = 3 ] && has "did not come back on adb within 15 min; use the Odin fallback"' "no adb (rc $RC)"
T=rah-not-49; setup rah-not-49; echo 6.12.93-crownlte > "$PHONE/kernel"; rah
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: not the normal 4.9 system"' "not 4.9 (rc $RC)"
T=rah-pending; setup rah-pending; echo abcd > "$PHONE/RECOVERY"; echo "x1 reboot pending $BOOT0" > "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "reboot x1 pending on this boot" && [ "$(ev dd-restore-start)" = 0 ]' "S66: reboot pending on this boot (rc $RC)"
rah --accept-unfinished x1
check '[ $RC = 0 ] && jr "x1 reboot resolved $BOOT0" && [ "$(rec)" = $RESTORE ]' "--accept-unfinished for a pending reboot (rc $RC)"
T=rah-unfinished; setup rah-unfinished; echo abcd > "$PHONE/RECOVERY"; echo "x2 flash start 999999 $BOOTX" > "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "x2 flash started on another boot" && [ "$(ev dd-restore-start)" = 0 ]' "S66: unfinished write from another boot (rc $RC)"
rah --accept-unfinished wrong-id
check '[ $RC = 3 ] && has "does not name the open entry"' "a wrong id accepted (rc $RC)"
rah --accept-unfinished x2
check '[ $RC = 0 ] && jr "x2 flash abandoned abcd $BOOT0" && [ "$(rec)" = $RESTORE ]' "--accept-unfinished for a write (rc $RC)"
T=rah-trial-running; setup rah-trial-running; mkdir -p "$PHONE/x"; printf 'sleep 20\n' > "$PHONE/x/run-trial.sh"
bash "$PHONE/x/run-trial.sh" & p=$!; sleep 0.5; rah; kill $p 2>/dev/null; wait $p 2>/dev/null
check '[ $RC = 3 ] && has "a run-trial.sh / modem-m1-run.sh is still running"' "S66: restorer while a trial runs (rc $RC)"

if [ "$fails" = 0 ]; then echo "run-trial-test: PASS $checks checks"; else echo "run-trial-test: FAIL $fails of $checks"; exit 1; fi

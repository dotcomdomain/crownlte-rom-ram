#!/bin/bash
# Host test of run-trial.sh and restore-after-hang.sh (Sol modem R8, round 13) against a mocked
# phone: a fake adb (phone state in files; the reboot takes the phone away and brings it back
# with a new boot id after a delay), a fake capture (the powershell stand-in) and an identity
# cygpath. No phone, no adb, no PowerShell, no serial port.
# usage: run-trial-test.sh <dir with run-trial.sh and restore-after-hang.sh> <empty workdir>
# Prints "run-trial-test: PASS <n> checks".
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
RT=$SRC/run-trial.sh
RAH=$SRC/restore-after-hang.sh
RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
BOOT0=0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0
checks=0; fails=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; }

# identity cygpath (the scripts' Windows paths become the same POSIX paths; the fakes turn \ into /)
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
case $mode in
ok) printf 'serial' >> "$out"; echo "done bytes=6 probeSent=True" ;;
ready) printf 'serial' >> "$out"; echo "done bytes=6" ;;	# a READY-only capture (older packs)
bytes0) : >> "$out"; echo "done bytes=0 probeSent=True" ;;
probefalse) printf 'serial' >> "$out"; echo "done bytes=6 probeSent=False" ;;
noline) echo "port: something" ;;
failafter) printf 'serial' >> "$out"; echo "done bytes=6 probeSent=True"; exit 1 ;;	# good line, bad exit
esac
exit 0
EOF
# fake adb. State: online, kernel, recovery, bright, staged, boot, reboot_mode
# (ok|refused|noop|noreturn|sameboot|emptyboot), return_delay, dd_slow, dd_hang,
# bright_after_flash, bootid_unreadable.
cat > "$W/adb" <<'EOF'
#!/bin/bash
P=$PHONE
echo "[${ANDROID_SERIAL-unset}] $*" >> "$P/calls.log"
[ "$1" = -s ] && shift 2
rd() { local v=$2; [ -e "$P/$1" ] && read -r v < "$P/$1"; echo "$v"; }
case "$1" in
get-state) [ -e "$P/online" ] && { echo device; exit 0; }; echo "error: no devices" >&2; exit 1 ;;
push) [ -e "$P/online" ] || exit 1; src=${2//\\//}; sha256sum < "$src" | cut -c1-64 > "$P/staged"; echo "1 file pushed" ;;
reboot)
	[ -e "$P/online" ] || exit 1
	mode=$(rd reboot_mode ok); d=$(rd return_delay 2)
	[ -e "$P/reboot_slow" ] && { touch "$P/reboot_started"; sleep "$(rd reboot_slow 2)"; }
	case $mode in
	refused) echo "error: reboot refused"; exit 1 ;;
	noop) exit 0 ;;
	noreturn) rm -f "$P/online"; exit 0 ;;
	*)
		rm -f "$P/online"; echo rebooted >> "$P/events"; touch "$P/rebooted_flag"
		( sleep "$d"
		  case $mode in
		  sameboot) ;;
		  emptyboot) touch "$P/bootid_unreadable"; echo 1111aaaa-2222-3333-4444-555566667777 > "$P/boot" ;;
		  *) echo 1111aaaa-2222-3333-4444-555566667777 > "$P/boot" ;;
		  esac
		  touch "$P/online" ) > /dev/null 2>&1 < /dev/null &
		exit 0 ;;
	esac ;;
shell)
	[ -e "$P/online" ] || { echo "error: device offline" >&2; exit 1; }
	shift; c="$*"
	case "$c" in
	"uname -r") rd kernel 4.9.337-lineage ;;
	"getprop sys.boot_completed") echo 1 ;;
	"cat /proc/sys/kernel/random/boot_id") [ -e "$P/bootid_unreadable" ] && exit 1; rd boot "" ;;
	*"sha256sum /data/local/tmp/bright-recovery.img"*) echo "$(rd bright)  /data/local/tmp/bright-recovery.img" ;;
	*"sha256sum /dev/block/by-name/RECOVERY"*) echo "$(rd recovery)  /dev/block/by-name/RECOVERY" ;;
	*"sha256sum /data/local/tmp/trial-recovery.img"*) echo "$(rd staged)  /data/local/tmp/trial-recovery.img" ;;
	*"sha256sum /dev/block/by-name/BOOT"*) echo "bbbb  /dev/block/by-name/BOOT" ;;
	*"grep ^boot="*) echo "boot=booted" ;;
	*"dd if=/data/local/tmp/trial-recovery.img"*)
		echo dd-flash-start >> "$P/events"; touch "$P/dd_flash_started"
		[ -e "$P/dd_hang" ] && sleep 30
		sleep "$(rd dd_slow 0)"
		cp "$P/staged" "$P/recovery"; echo dd-flash-end >> "$P/events"
		[ -e "$P/bright_after_flash" ] && cp "$P/bright_after_flash" "$P/bright"
		echo "68149248 bytes copied" ;;
	*"dd if=/data/local/tmp/bright-recovery.img"*)
		echo dd-restore-start >> "$P/events"
		[ -e "$P/restore_hang" ] && sleep 30
		cp "$P/bright" "$P/recovery"; echo dd-restore-end >> "$P/events"
		echo "68149248 bytes copied" ;;
	*"rm -f /data/local/tmp/trial-recovery.img"*) touch "$P/trial_removed" ;;
	*pmsg-ramoops*) echo "[  602.284874] reboot: Restarting system" ;;
	*reset_reason*) echo "reason" ;;
	*) echo "UNEXPECTED shell $c" >> "$P/calls.log"; exit 1 ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
chmod +x "$W/cygpath" "$W/ps" "$W/adb"
printf 'capture script\n' > "$W/cap.ps1"

# setup <name>: a phone on 4.9 with the normal RECOVERY and bright image, and a trial dir
setup() {
	T=$1
	PHONE=$W/$T; export PHONE
	mkdir -p "$PHONE/trial"
	TD=$PHONE/trial
	head -c 4096 /dev/urandom > "$TD/recovery.img"
	IMG=$(sha256sum < "$TD/recovery.img" | cut -c1-64)
	: > "$PHONE/calls.log"; : > "$PHONE/events"
	touch "$PHONE/online"
	echo 4.9.337-lineage > "$PHONE/kernel"
	echo $RESTORE > "$PHONE/recovery"; echo $RESTORE > "$PHONE/bright"
	echo $BOOT0 > "$PHONE/boot"
}
renv() { echo PHONE="$PHONE" RUN_TRIAL_ADB="$W/adb" RUN_TRIAL_PS="$W/ps" RUN_TRIAL_CYGPATH="$W/cygpath" RUN_TRIAL_REBOOT_GRACE=${TGRACE:-4} RUN_TRIAL_WRITE_TIMEOUT=${TWT:-20} RETURN_SECS=${TRET:-15}; }
go() { # run-trial.sh <trial dir> <secs> <capture>, synchronously
	local t0=$SECONDS
	env $(renv) timeout 300 bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1
	RC=$?; DUR=$((SECONDS - t0))
}
go_sig() { # $1 signal, $2 file that marks the moment
	local p i t0
	# --default-signal: SIGINT may arrive ignored (nohup, a background runner); a shell cannot
	# trap a signal ignored at its start, so the script under test starts with it reset
	env --default-signal=INT,TERM $(renv) bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1 &
	p=$!
	for i in $(seq 1 300); do [ -e "$2" ] && break; sleep 0.1; done
	sleep 0.3
	kill -"$1" "$p"
	wait "$p"; RC=$?
}
has() { grep -q -- "$1" "$PHONE/out"; }
ev() { grep -c -- "^$1\$" "$PHONE/events"; }
rec() { cat "$PHONE/recovery"; }
before() { local a b; a=$(grep -n -- "^$1\$" "$PHONE/events" | head -1 | cut -d: -f1); b=$(grep -n -- "^$2\$" "$PHONE/events" | head -1 | cut -d: -f1); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
pinned() { ! grep -v '^\[PHONE_SERIAL\] ' "$PHONE/calls.log" | grep -q '^\['; }
capdead() { local p; read -r p < "$PHONE/capture.pid" 2>/dev/null || return 0; ! kill -0 "$p" 2>/dev/null; }
prog() { grep -q -- "$1" "$TD/trial-progress.log"; }

# ---- the normal run --------------------------------------------------------------------
T=normal; setup normal; go
check '[ $RC = 0 ]' "rc $RC"
check '[ "$(rec)" = $RESTORE ] && [ -e "$PHONE/trial_removed" ]' "RECOVERY not restored, or staged image left"
check 'has "preflight: 4.9 phone, normal RECOVERY, verified restore source" && has "RECOVERY=$IMG BOOT=bbbb"' "preflight/readback lines"
check 'has "capture 3s + reboot recovery" && has "capture done (rc 0): done bytes=6 probeSent=True"' "capture lines"
check 'has "wait for Lineage" && has "kernel 4.9.337-lineage" && has "RECOVERY restored" && has "serial bytes 6"' "return lines"
check 'pinned' "an adb call not pinned to PHONE_SERIAL"
check 'before dd-flash-end rebooted && before rebooted dd-restore-start' "order flash, reboot, restore"
check 'prog flash-start && prog "flash-done rc=0" && prog reboot-start && prog "reboot-done rc=0" && prog "restore-done rc=0"' "progress log"
check 'grep -q "^capture file=$W/cap.ps1 seconds=3 out=$TD/serial-ready.bin" "$PHONE/calls.log"' "capture arguments"
check '[ -s "$TD/first-return-pmsg.bin" ] && [ -s "$TD/reset-reason.txt" ]' "pstore tail / reset reason not kept"
check '! grep -q UNEXPECTED "$PHONE/calls.log"' "unexpected adb call: $(grep UNEXPECTED "$PHONE/calls.log" | head -1)"

T=serial-preset; setup serial-preset
env $(renv) ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && ! grep -v "^\[emulator-5554\] " "$PHONE/calls.log" | grep -q "^\["' "a preset ANDROID_SERIAL is kept (default pin only)"

T=ready-capture; setup ready-capture; echo ready > "$PHONE/cap_mode"; go
check '[ $RC = 0 ]' "a READY-only capture (done bytes=6, no probeSent) still passes (rc $RC)"

T=archive; setup archive; for f in serial-ready.bin first-return-pmsg.bin reset-reason.txt capture.log done.flag helper.out trial-progress.log; do echo old > "$TD/$f"; done; go
check '[ $RC = 0 ] && has "earlier attempt.s files moved to $TD/attempt-"' "archiving line (rc $RC)"
check '[ "$(cat "$TD"/attempt-*/done.flag)" = old ] && [ "$(cat "$TD"/attempt-*/helper.out)" = old ] && [ "$(cat "$TD/serial-ready.bin")" = serial ]' "earlier files not moved or overwritten"

# ---- preflight refusals (nothing written) -------------------------------------------------
T=not-49; setup not-49; echo 6.12.93-crownlte > "$PHONE/kernel"; go
check '[ $RC = 1 ] && has "refused: the phone is not on its normal 4.9 system" && ! grep -q push "$PHONE/calls.log"' "not on 4.9 (rc $RC)"
T=recovery-not-normal; setup recovery-not-normal; echo abcd > "$PHONE/recovery"; go
check '[ $RC = 1 ] && has "refused: RECOVERY is not the normal image before the trial" && [ "$(ev dd-flash-start)" = 0 ]' "RECOVERY not normal (rc $RC)"
T=bright-wrong; setup bright-wrong; echo 0000 > "$PHONE/bright"; go
check '[ $RC = 1 ] && has "refused: /data/local/tmp/bright-recovery.img on the phone is missing or not the normal image" && [ "$(ev dd-flash-start)" = 0 ]' "bright source wrong (rc $RC)"
T=boot0-unreadable; setup boot0-unreadable; touch "$PHONE/bootid_unreadable"; go
check '[ $RC = 1 ] && has "refused: the 4.9 boot id is unreadable" && [ "$(ev dd-flash-start)" = 0 ]' "S55: unreadable boot id before arming (rc $RC)"

# ---- Sol R8 targeted cases ---------------------------------------------------------------
# S53: TERM in the middle of the flash write: the write finishes, then RECOVERY is restored
T=term-mid-flash; setup term-mid-flash; echo 3 > "$PHONE/dd_slow"
go_sig TERM "$PHONE/dd_flash_started"
check '[ $RC = 143 ]' "rc $RC"
check 'has "interrupted (TERM) during flash: finishing it first"' "deferral not logged"
check 'before dd-flash-end dd-restore-start && [ "$(ev dd-flash-end)" = 1 ]' "restore started before the flash write ended: $(tr "\n" " " < "$PHONE/events")"
check '[ "$(rec)" = $RESTORE ] && has "RECOVERY restored"' "RECOVERY not restored after the deferred flash"
check '[ "$(ev rebooted)" = 0 ]' "rebooted after TERM"
check 'prog "flash-done rc=0" && ! tail -1 "$TD/trial-progress.log" | grep -q -- "-start$"' "progress ends in flight"
# S53: INT likewise
T=int-mid-flash; setup int-mid-flash; echo 3 > "$PHONE/dd_slow"
set -m; go_sig INT "$PHONE/dd_flash_started"; set +m
check '[ $RC = 130 ] && has "interrupted (INT) during flash: finishing it first" && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "INT mid-flash (rc $RC)"
# S53: TERM during the reboot request: the request finishes; the phone is gone, RECOVERY STILL ARMED
T=term-mid-reboot; setup term-mid-reboot; echo 3 > "$PHONE/reboot_slow"; echo 30 > "$PHONE/return_delay"
go_sig TERM "$PHONE/reboot_started"
check '[ $RC = 3 ] && has "interrupted (TERM) during reboot: finishing it first" && has "RECOVERY STILL ARMED"' "TERM mid-reboot (rc $RC)"
check '[ "$(ev rebooted)" = 1 ] && capdead' "reboot not finished, or the capture left running"
# a write that does not finish in time: nothing is written over it
T=flash-uncertain; setup flash-uncertain; touch "$PHONE/dd_hang"; TWT=2 go
check '[ $RC = 3 ] && has "the flash write did not finish within 2 s and may still land" && [ "$(ev dd-restore-start)" = 0 ]' "uncertain flash (rc $RC)"
check 'prog flash-uncertain && has "RECOVERY STILL ARMED"' "uncertain flash not recorded"
# S55: the boot id after the return is unreadable
T=empty-boot1; setup empty-boot1; echo emptyboot > "$PHONE/reboot_mode"; go
check '[ $RC = 6 ] && has "TRIAL INDETERMINATE: the 4.9 boot id after the return is unreadable" && [ "$(rec)" = $RESTORE ]' "empty BOOT1 (rc $RC)"
check 'has "RECOVERY restored, but the trial itself FAILED (rc 6)"' "rc 6 summary line"
T=same-boot1; setup same-boot1; echo sameboot > "$PHONE/reboot_mode"; go
check '[ $RC = 4 ] && has "TRIAL FAILED: the 4.9 boot id did not change" && [ "$(rec)" = $RESTORE ]' "boot id unchanged (rc $RC)"
# S55: no launch evidence in this attempt's capture
for m in bytes0 probefalse noline fail failafter; do
	T=capture-$m; setup capture-$m; echo $m > "$PHONE/cap_mode"; go
	check '[ $RC = 5 ] && has "TRIAL FAILED: " && [ "$(rec)" = $RESTORE ] && has "RECOVERY restored, but the trial itself FAILED (rc 5)"' "capture $m: rc $RC"
done
# S56: a refused and a no-op reboot stop at once (not after the whole capture), restore, rc 4
T=reboot-refused; setup reboot-refused; echo refused > "$PHONE/reboot_mode"; echo 60 > "$PHONE/cap_secs"; go
check '[ $RC = 4 ] && has "TRIAL FAILED: reboot request refused" && [ "$(rec)" = $RESTORE ]' "refused reboot (rc $RC)"
check '[ $DUR -lt 30 ] && capdead && has "capture stopped; restoring RECOVERY now"' "refused reboot waited for the capture ($DUR s) or left it running"
T=reboot-noop; setup reboot-noop; echo noop > "$PHONE/reboot_mode"; echo 60 > "$PHONE/cap_secs"; go
check '[ $RC = 4 ] && has "TRIAL FAILED: the reboot did nothing" && [ "$(rec)" = $RESTORE ] && [ $DUR -lt 30 ] && capdead' "no-op reboot (rc $RC, $DUR s)"
T=reboot-refused-capture-bad; setup reboot-refused-capture-bad; echo refused > "$PHONE/reboot_mode"; echo bytes0 > "$PHONE/cap_mode"; go
check '[ $RC = 4 ] && has "TRIAL FAILED: reboot request refused"' "reboot failure and a bad capture: the reboot message and rc 4 (rc $RC)"
# the phone does not come back
T=no-return; setup no-return; echo noreturn > "$PHONE/reboot_mode"; TRET=3 go
check '[ $RC = 2 ] && has "PHONE DID NOT RETURN (hang?)" && has "RECOVERY STILL ARMED"' "no return (rc $RC)"
# the restore fails at the end
T=restore-fails; setup restore-fails; echo 0000 > "$PHONE/bright_after_flash"; go
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing or not the normal image" && [ "$(rec)" = $IMG ]' "restore refused on a bad source (rc $RC)"
# TERM during the capture (not deferred): prompt exit, the capture stopped, RECOVERY STILL ARMED
T=term-capture; setup term-capture; echo 60 > "$PHONE/cap_secs"; echo 60 > "$PHONE/return_delay"
go_sig TERM "$PHONE/rebooted_flag"
check '[ $RC = 3 ] && has "interrupted (TERM)" && has "RECOVERY STILL ARMED" && capdead' "TERM during the capture (rc $RC)"
# the sleep trials' call: RETURN_SECS=600, 470 s, a capture script given relative to the cwd
T=sleep-call; setup sleep-call; cp "$W/cap.ps1" "$PHONE/romram-capture.ps1"
(cd "$PHONE" && env $(renv) RETURN_SECS=600 timeout 300 bash "$RT" "$TD" 470 romram-capture.ps1) > "$PHONE/out" 2>&1; RC=$?
check '[ $RC = 0 ] && grep -q "^capture file=romram-capture.ps1 seconds=470 " "$PHONE/calls.log" && has "capture 470s + reboot recovery"' "sleep-trial call (rc $RC)"

# ---- restore-after-hang.sh -----------------------------------------------------------------
# restore-after-hang names the phone with -s on every call (not only through ANDROID_SERIAL)
pinned_s() { ! grep '^\[' "$PHONE/calls.log" | grep -vq -- ' -s PHONE_SERIAL '; }
rah() { env PHONE="$PHONE" RAH_ADB="$W/adb" RAH_ADB_WAIT=${RWAIT:-20} ANDROID_SERIAL=emulator-5554 timeout 120 bash "$RAH" > "$PHONE/out" 2>&1; RC=$?; }
T=rah-already; setup rah-already; rah
check '[ $RC = 0 ] && has "RECOVERY already the normal image" && [ "$(ev dd-restore-start)" = 0 ] && pinned && pinned_s' "already normal (rc $RC)"
T=rah-restore; setup rah-restore; echo abcd > "$PHONE/recovery"; rah
check '[ $RC = 0 ] && has "RECOVERY restored ($RESTORE)" && [ "$(rec)" = $RESTORE ] && pinned && pinned_s' "restore (rc $RC)"
T=rah-bright-wrong; setup rah-bright-wrong; echo abcd > "$PHONE/recovery"; echo 0000 > "$PHONE/bright"; rah
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: /data/local/tmp/bright-recovery.img is missing" && [ "$(ev dd-restore-start)" = 0 ]' "bad source (rc $RC)"
T=rah-no-adb; setup rah-no-adb; rm -f "$PHONE/online"; RWAIT=3 rah
check '[ $RC = 3 ] && has "did not come back on adb within 15 min; use the Odin fallback" && [ $(grep -c get-state "$PHONE/calls.log") -ge 1 ]' "no adb (rc $RC)"
T=rah-not-49; setup rah-not-49; echo 6.12.93-crownlte > "$PHONE/kernel"; rah
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED: not the normal 4.9 system"' "not 4.9 (rc $RC)"

if [ "$fails" = 0 ]; then echo "run-trial-test: PASS $checks checks"; else echo "run-trial-test: FAIL $fails of $checks"; exit 1; fi

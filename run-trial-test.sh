#!/bin/bash
# Host test of run-trial.sh, restore-after-hang.sh, rt-journal.sh and rt-op.sh (rounds 14-16)
# against a mocked phone. The fake adb keeps the phone's state in files and runs the REAL rt-op.sh,
# detached like on the phone (its own process group), with the phone's paths mapped to those files;
# the phone-side journal, lock and liveness commands are run for real (bash) on the mapped paths,
# so their shell logic is what is tested. Images are modelled as files that hold their own sha256
# (a fake sha256sum prints that, a fake dd copies it, optionally slowly), so the normal image
# 8763860c... can be modelled. Modelled timings (Sol R9, R10): the adb client returning before the
# remote write ends or failing although the write goes on; a launch that reaches the phone late
# (after the PC gave up waiting, R10 B1); a reboot accepted late (R10 B2); transient
# offline/unauthorized states; HUP; SIGKILL of the PC script and of the phone-side writer; a
# journal that cannot be read, appended, synced or read back. (R16) A capture that never ends:
# its write never returns, its close never returns, it has a child, it ignores termination;
# the expected recovery.img and capture-script digests.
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
# (R16) captures that never end on their own
case $mode in
hangwrite) sleep 600; exit 0 ;;	# a write that never returns
hangtree) sleep 600 & echo $! > "$P/capchild.pid"; wait; exit 0 ;;	# ... with a child process
hangclose)	# everything received, then the close never returns
	echo "PROBE + ROMRAM-START sent at 1.0s"
	printf '%s\n' '14,2025,36023837,-;crownlte-diag: ROMRAM container outer_pid=142 started at 33834 ms' >> "$out"
	echo "done bytes=120 probeSent=True"; sleep 600; exit 0 ;;
ignoreterm) trap '' TERM; while :; do sleep 1; done ;;	# termination does not take effect
esac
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
# failing tools for the journal-failure cases: an unreadable journal, a failing sync, a failing read-back
mkdir -p "$W/fbin/unread" "$W/fbin/nosync" "$W/fbin/nogrep"
printf '#!/bin/bash\necho "cat: I/O error" >&2; exit 1\n' > "$W/fbin/unread/cat"
printf '#!/bin/bash\necho "tail: I/O error" >&2; exit 1\n' > "$W/fbin/unread/tail"
printf '#!/bin/bash\nexit 1\n' > "$W/fbin/nosync/sync"
printf '#!/bin/bash\nexit 2\n' > "$W/fbin/nogrep/grep"
# launch <delay> <op> <id> <src> <sha>: rt-op.sh as on the phone, detached and in its own process
# group (setsid there; job control here), after <delay> seconds (a launch that arrives late)
cat > "$W/launch" <<'EOF'
#!/bin/bash
d=$1; shift
path=$W_FBIN; [ -e "$PHONE/journal_nosync" ] && path=$W_FBIN/nosync:$path
[ -e "$PHONE/op_nogrep" ] && path=$W_FBIN/nogrep:$path
bash -c 'set -m; ( sleep "$0"; echo "launch $2 $3" >> "$PHONE/events"; PATH=$1:$PATH exec bash "$PHONE/rt-op.sh" "$2" "$3" "$4" "$5" ) > /dev/null 2>&1 < /dev/null &' "$d" "$path" "$@"
EOF
# fake adb. State files: online, tseq (transport states to return first), kernel, RECOVERY,
# bright, staged, boot, journal, journal_ro (appends fail), journal_drop (appends are lost although
# confirmed), journal_drop_dispatch (only the dispatch lines), journal_unreadable (cat/tail fail),
# journal_nosync (sync fails), reboot_mode, sys_reboot_mode, return_delay, late_delay,
# reboot_slow, dispatch_rc, nolaunch, launch_delay_<op>, bootid_unreadable.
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
# a phone-side command run for real (bash, as root on the phone), the journal mapped to its file
gen() {
	local x=$1 jw=$P/journal path=$W_FBIN
	case "$x" in *">> /data/local/tmp/trial-journal"*)
		[ -e "$P/journal_ro" ] && jw=$P/no-such-dir/journal
		[ -e "$P/journal_drop" ] && jw=$P/journal.lost
		[ -e "$P/journal_drop_dispatch" ] && [[ $x == *" dispatched "* ]] && jw=$P/journal.lost ;;
	esac
	[ -e "$P/journal_unreadable" ] && path=$W_FBIN/unread:$path
	[ -e "$P/journal_nosync" ] && path=$W_FBIN/nosync:$path
	x=${x//\/data\/local\/tmp\/trial-journal/$jw}
	PATH=$path:$PATH bash -c "$x"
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
	   [ -e "$P/push_swap" ] && echo 1111111111111111111111111111111111111111111111111111111111111111 > "$P/staged"
	   [ -e "$P/cap_mutate" ] && echo "# changed" >> "$P/mycap.ps1" ;;
	esac
	echo "1 file pushed" ;;
reboot)
	[ -e "$P/online" ] || { echo "error: no devices/emulators found"; exit 1; }
	if [ -z "${2:-}" ]; then	# a normal reboot to the system (BOOT): RECOVERY is not started
		echo "reboot-system-request" >> "$P/events"
		[ "$(rd sys_reboot_mode ok)" = noop ] && exit 0
		( sleep 1; echo "rebooted system" >> "$P/events"; rm -f "$P/online"; sleep 1; newboot; touch "$P/online" ) > /dev/null 2>&1 < /dev/null &
		exit 0
	fi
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
	inner=; case "$c" in "su -c '"*"'") inner=${c#"su -c '"}; inner=${inner%"'"} ;; esac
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
	*"setsid sh /data/local/tmp/rt-op.sh "*)
		a=${c#*rt-op.sh }; a=${a%% </dev/null*}
		read -r op id src sha <<< "$a"
		src=${src/\/data\/local\/tmp\/trial-recovery.img/$P/staged}
		src=${src/\/data\/local\/tmp\/bright-recovery.img/$P/bright}
		echo "dispatch $op $id" >> "$P/events"
		[ -e "$P/nolaunch" ] || "$W_FBIN/../launch" "$(rd launch_delay_$op 0)" "$op" "$id" "$src" "$sha"
		exit "$(rd dispatch_rc 0)" ;;
	# the journal and the liveness check (the writer's shell or its process group, with its dd)
	*"$J"*|*"kill -0 "*) gen "$inner" ;;
	*"rm -f /data/local/tmp/trial-recovery.img"*) touch "$P/trial_removed" ;;
	*pmsg-ramoops*) echo "[  602.284874] reboot: Restarting system" ;;
	*reset_reason*) echo "reason" ;;
	*) echo "UNEXPECTED shell $c" >> "$P/calls.log"; exit 1 ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
# fake taskkill: records the call only (the TERM that follows stops a normal stub; a stub that
# ignores TERM models TerminateProcess delayed by pending serial I/O)
printf '#!/bin/bash\necho "taskkill $*" >> "$PHONE/calls.log"\n' > "$W/taskkill"
chmod +x "$W/cygpath" "$W/ps" "$W/adb" "$W/launch" "$W/taskkill" "$W/fbin/"* "$W/fbin/"*/*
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
	    -e "s#^D=/data/local/tmp\$#D=$PHONE#" "$SRC/rt-op.sh" > "$PHONE/rt-op.sh"
}
renv() { echo PHONE="$PHONE" W_FBIN="$W_FBIN" RUN_TRIAL_TASKKILL="$W/taskkill" RUN_TRIAL_ADB="$W/adb" RUN_TRIAL_PS="$W/ps" RUN_TRIAL_CYGPATH="$W/cygpath" RUN_TRIAL_TOOLS="$SRC" RUN_TRIAL_REBOOT_GRACE=${TGRACE:-4} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 RETURN_SECS=${TRET:-15}; }
go() { local t0=$SECONDS; env $(renv) ${GOENV:-} timeout 300 bash "$RT" "$TD" ${GOSECS:-3} "${GOCAP:-$W/cap.ps1}" ${GO4:-} > "$PHONE/out" 2>&1; RC=$?; DUR=$((SECONDS - t0)); }
go_sig() { # $1 signal, $2 file that marks the moment
	local p i
	# --default-signal: the signal may arrive ignored (nohup, a background runner)
	env --default-signal=INT,TERM,HUP $(renv) ${GOENV:-} bash "$RT" "$TD" 3 "$W/cap.ps1" > "$PHONE/out" 2>&1 &
	p=$!
	for i in $(seq 1 300); do [ -e "$2" ] && break; sleep 0.1; done
	sleep 0.3
	kill -"$1" "$p"
	wait "$p"; RC=$?
}
# the restorer's process guard looks only at this test's own processes (other test runs may run alongside)
rah() { env PHONE="$PHONE" W_FBIN="$W_FBIN" RAH_POLL=1 RAH_PROC_RE="$W/.*(run-trial|modem-m1-run)[.]sh( |\$)" RAH_ADB="$W/adb" RAH_TOOLS="$SRC" RAH_CYGPATH="$W/cygpath" RAH_ADB_WAIT=${RWAIT:-20} RTJ_OPWAIT=${TOPW:-20} RTJ_POLL=0.5 ANDROID_SERIAL=emulator-5554 timeout 300 bash "$RAH" "$@" > "$PHONE/out" 2>&1; RC=$?; }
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
# jwait <regex> [s]: wait for a journal line (a delayed phone-side op ending)
jwait() { local i; for i in $(seq 1 $((${2:-30} * 10))); do grep -q -- "$1" "$PHONE/journal" && return 0; sleep 0.1; done; return 1; }
# disp <id> <op> [boot]: the PC's dispatch line; op <op> <id> <src> <sha>: rt-op.sh in the foreground
disp() { echo "$1 $2 dispatched ${3:-$BOOT0}" >> "$PHONE/journal"; }
op() { ( PATH=$W_FBIN:$PATH bash "$PHONE/rt-op.sh" "$@" ) > /dev/null 2>&1 < /dev/null; }
lockpid() { cat "$PHONE/rt-lock.$BOOT0/pid" 2>/dev/null; }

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
waitfor "$PHONE/dd_flash_started"; kill -9 "$(lockpid)"; wait $p; RC=$?
check '[ $RC = 3 ] && [ "$(nrestore)" = 0 ]' "uncertain after the writer died (rc $RC)"
TOPW=4 rah
check '[ $RC = 3 ] && has "is still running" && [ "$(ev dd-restore-start)" = 0 ]' "restorer wrote while the orphan dd ran (rc $RC)"
TOPW=60 rah
check '[ $RC = 0 ] && jr " flash abandoned " && before dd-flash-end dd-restore-start && [ "$(rec)" = $RESTORE ]' "dead writer not closed / not restored after its dd (rc $RC)"
# rt-op.sh itself refuses a second writer while one runs (busy: its lock), without a start line
T=op-busy; setup op-busy; echo $IMG > "$PHONE/staged"; echo 4 > "$PHONE/dd_slow"
disp b1 flash; "$W/launch" 0 flash b1 "$PHONE/staged" $IMG
waitfor "$PHONE/dd_flash_started"
disp b2 restore; op restore b2 "$PHONE/bright" $RESTORE; jwait "^b1 flash done"
check 'jr "^b2 restore failed busy$" && ! jr "^b2 restore start" && jr "^b1 flash done $IMG" && [ "$(rec)" = $IMG ]' "busy writer not refused: $(tr "\n" "|" < "$PHONE/journal")"
# rt-op.sh refuses a source whose hash is wrong, before writing
T=op-badsrc; setup op-badsrc; echo abcd > "$PHONE/staged"
disp c1 flash; op flash c1 "$PHONE/staged" $IMG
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

# ---- round 16: the capture supervisor (capture-loss 16.2) ------------------------------------
# tsec <file> <pattern>: the HH:MM:SS of the first matching line, in seconds
tsec() { local t; t=$(grep -m1 -- "$2" "$1" | grep -o '[0-9][0-9]:[0-9][0-9]:[0-9][0-9]' | head -1); [ -n "$t" ] && echo $((10#${t:0:2} * 3600 + 10#${t:3:2} * 60 + 10#${t:6:2})); }
check 'has "capture done (rc 0): done bytes=120" && ! has "timed out" && ! grep -q "^taskkill" "$W/normal/calls.log"' "R16: a normal capture is not supervised away"
for m in hangwrite hangclose hangtree ignoreterm; do
	T=capture-$m; setup capture-$m; echo $m > "$PHONE/cap_mode"; go
	CPID=$(cat "$PHONE/capture.pid" 2>/dev/null)
	t1=$(tsec "$PHONE/out" "capture timed out after"); t2=$(tsec "$PHONE/out" "^\[.*\] capture \(exited\|still running\)")
	check '[ $RC = 5 ] && has "capture timed out after \(1[89]\|20\)s (deadline: 3s + 15s)" && has "TRIAL FAILED: capture timed out after" && prog "capture-timeout" && prog "capture-stop"' "R16 $m: timeout not recorded as a capture failure (rc $RC)"
	check '[ -n "$t1" ] && [ -n "$t2" ] && [ $((t2 - t1)) -le 6 ]' "R16 $m: waited past the grace ($t1 -> $t2)"
	check '[ "$(grep -c "^taskkill /PID [0-9]* /T /F$" "$PHONE/calls.log")" = 1 ]' "R16 $m: no tree termination requested"
	check 'has "RECOVERY restored, but the trial itself FAILED (rc 5)" && jr " reboot confirmed " && [ "$(rec)" = $RESTORE ] && grep -q "^rebooted recovery=$IMG" "$PHONE/events"' "R16 $m: the RECOVERY steps did not run as usual"
	case $m in
	ignoreterm)
		check 'has "capture still running 5s after the termination request (pid .*): left alone" && kill -0 "$CPID" 2>/dev/null' "R16 $m: not left alone and recorded"
		kill -KILL "$CPID" 2>/dev/null ;;
	*) check 'has "capture exited after the termination request" && ! kill -0 "$CPID" 2>/dev/null' "R16 $m: the capture was not stopped" ;;
	esac
	[ $m = hangtree ] && check '! kill -0 "$(cat "$PHONE/capchild.pid")" 2>/dev/null' "R16 $m: the capture's child was left running"
	[ $m = hangclose ] && check 'grep -q "ROMRAM container outer_pid=142 started" "$TD/serial-ready.bin" && grep -q "done bytes=120" "$TD/capture.log"' "R16 $m: the bytes so far were not kept"
done
# a signal while the supervisor waits: the cleanup stops the capture, bounded as well
T=capture-ignoreterm-sig; setup capture-ignoreterm-sig; echo ignoreterm > "$PHONE/cap_mode"; echo 60 > "$PHONE/return_delay"
t0=$SECONDS; go_sig TERM "$PHONE/rebooted_flag"; DUR=$((SECONDS - t0)); CPID=$(cat "$PHONE/capture.pid" 2>/dev/null)
check '[ $RC = 3 ] && has "capture stopped on exit: still running 5s after the termination request" && [ $DUR -lt 40 ]' "R16: TERM with a capture that ignores termination (rc $RC, $DUR s)"
kill -KILL "$CPID" 2>/dev/null
T=capture-secs-bad; setup capture-secs-bad; GOSECS=abc go
check '[ $RC = 1 ] && has "refused: capture-seconds .abc. is not a number" && ! grep -q " push " "$PHONE/calls.log"' "R16: a non-numeric capture-seconds (rc $RC)"

# ---- round 16: the expected digests (capture-loss S34 follow-up) -----------------------------
Z=0000000000000000000000000000000000000000000000000000000000000000
nopush() { ! grep -q "\] push " "$PHONE/calls.log" && [ "$(ev dd-flash-start)" = 0 ]; }
T=exp-env-ok; setup exp-env-ok; GOENV="EXPECT_IMG_SHA256=$IMG" go
check '[ $RC = 0 ] && has "recovery.img is the expected image ($IMG)"' "R16: the expected image (env) refused (rc $RC)"
T=exp-arg-ok; setup exp-arg-ok; GO4=${IMG^^} go
check '[ $RC = 0 ] && has "recovery.img is the expected image ($IMG)"' "R16: the expected image (4th argument, upper case) refused (rc $RC)"
T=exp-env-bad; setup exp-env-bad; GOENV="EXPECT_IMG_SHA256=$Z" go
check '[ $RC = 1 ] && has "refused: recovery.img has sha256 .$IMG., not the expected $Z" && nopush' "R16: a different image (env) not refused before the push (rc $RC)"
T=exp-arg-bad; setup exp-arg-bad; GO4=$Z go
check '[ $RC = 1 ] && has "not the expected $Z" && nopush' "R16: a different image (argument) not refused (rc $RC)"
T=exp-conflict; setup exp-conflict; GO4=$IMG GOENV="EXPECT_IMG_SHA256=$Z" go
check '[ $RC = 1 ] && has "differs between the 4th argument" && nopush' "R16: disagreeing expectations (rc $RC)"
T=exp-invalid; setup exp-invalid; GO4=abc go
check '[ $RC = 1 ] && has "is not 64 hex digits" && nopush' "R16: an invalid expected digest (rc $RC)"
T=exp-staged-differs; setup exp-staged-differs; touch "$PHONE/push_swap"; GO4=$IMG go
check '[ $RC = 1 ] && has "staged hash mismatch" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "R16: a staged copy that is not the verified image was flashed (rc $RC)"
T=exp-cap-ok; setup exp-cap-ok; GOENV="EXPECT_CAP_SHA256=$(sha256sum < "$W/cap.ps1" | cut -c1-64)" go
check '[ $RC = 0 ] && has "capture script is the expected one"' "R16: the expected capture script refused (rc $RC)"
T=exp-cap-bad; setup exp-cap-bad; GOENV="EXPECT_CAP_SHA256=$Z" go
check '[ $RC = 1 ] && has "refused: the capture script .* is not the expected one" && nopush' "R16: a different capture script not refused (rc $RC)"
T=exp-cap-changed; setup exp-cap-changed; cp "$W/cap.ps1" "$PHONE/mycap.ps1"; touch "$PHONE/cap_mutate"
GOCAP=$PHONE/mycap.ps1 GOENV="EXPECT_CAP_SHA256=$(sha256sum < "$W/cap.ps1" | cut -c1-64)" go
check '[ $RC = 1 ] && has "changed before the flash" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "R16: a capture script changed before the flash (rc $RC)"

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
# (R15 B2) no same-boot override of a pending reboot any more
rah --accept-unfinished x1
check '[ $RC = 3 ] && has "it cannot be accepted, only a new boot ends it: restore-after-hang.sh --reboot-first x1" && ! jr "x1 reboot resolved" && [ "$(ev dd-restore-start)" = 0 ]' "B2: --accept-unfinished still overrides a pending reboot (rc $RC)"
T=rah-unfinished; setup rah-unfinished; echo abcd > "$PHONE/RECOVERY"; echo "x2 flash start 999999 $BOOTX" > "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "x2 flash started on another boot" && [ "$(ev dd-restore-start)" = 0 ]' "S66: unfinished write from another boot (rc $RC)"
rah --accept-unfinished wrong-id
check '[ $RC = 3 ] && has "does not name the open entry"' "a wrong id accepted (rc $RC)"
rah --accept-unfinished x2
check '[ $RC = 0 ] && jr "x2 flash abandoned abcd $BOOT0" && [ "$(rec)" = $RESTORE ]' "--accept-unfinished for a write (rc $RC)"
T=rah-trial-running; setup rah-trial-running; mkdir -p "$PHONE/x"; printf 'sleep 20\n' > "$PHONE/x/run-trial.sh"
bash "$PHONE/x/run-trial.sh" & p=$!; sleep 0.5; rah; kill $p 2>/dev/null; wait $p 2>/dev/null
check '[ $RC = 3 ] && has "a run-trial.sh / modem-m1-run.sh is still running"' "S66: restorer while a trial runs (rc $RC)"

# ---- round 15: Sol R10 B1, a dispatch that has not written its start line yet ----------------
# B1 (Sol's reproduction): a flash was dispatched (by a run-trial.sh since killed) and its launch
# reaches the phone late. The restorer must not take "RECOVERY normal, journal clear" as final;
# the late flash must not change RECOVERY after the restorer's rc 0.
T=b1-restorer; setup b1-restorer; echo $IMG > "$PHONE/staged"
disp f1 flash; "$W/launch" 8 flash f1 "$PHONE/staged" $IMG
rah; R1=$RC; jwait "^f1 flash \(done\|failed\)" 30
check '[ $R1 = 0 ] && [ "$(rec)" = $RESTORE ] && [ "$(ev dd-flash-start)" = 0 ]' "B1: the restorer returned rc $R1 and a delayed flash changed RECOVERY afterwards ($(rec | cut -c1-8)): $(tr "\n" "|" < "$PHONE/journal")"
# the late launch refuses: cancelled (the restore ran first) or busy (it still held its lock)
check 'has "dispatched on this boot without a start: a restore cancels it" && jr "^f1 flash cancelled rah-" && jr "^f1 flash failed \(cancelled\|busy\)$" && ! jr "^f1 flash start"' "B1: the open dispatch not cancelled: $(tr "\n" "|" < "$PHONE/journal")"
# B1 in run-trial.sh: the flash launch arrives after the wait; the exit restore cancels it
T=b1-trial; setup b1-trial; echo 6 > "$PHONE/launch_delay_flash"; TOPW=3 go
jwait " flash failed \(cancelled\|busy\)$" 30
# the late launch refuses: superseded by the restore's newer dispatch, cancelled by it, or busy
check '[ $RC = 1 ] && has "has not started within 3s" && jr " flash failed \(cancelled\|busy\)$" && ! jr " flash start " && jr "r-1 restore done $RESTORE" && [ "$(rec)" = $RESTORE ] && [ "$(ev dd-flash-start)" = 0 ] && [ "$(grep -c "^rebooted" "$PHONE/events")" = 0 ]' "B1: a late flash launch (rc $RC, RECOVERY $(rec | cut -c1-8)): $(tr "\n" "|" < "$PHONE/journal")"
rah
check '[ $RC = 0 ] && has "RECOVERY already the normal image" && [ "$(rec)" = $RESTORE ]' "B1: after the cancelled flash (rc $RC)"
# an open dispatch fences a new trial (write mode) until a restore cancels it
T=b1-preflight; setup b1-preflight; disp old-f flash; go
check '[ $RC = 1 ] && has "refused: the journal shows old-f flash dispatched on this boot without a start or an end" && [ "$(ev dd-flash-start)" = 0 ]' "an open dispatch did not fence the preflight (rc $RC)"
# a dispatch stamped with another boot can never start: it does not fence
T=b1-dispatch-other-boot; setup b1-dispatch-other-boot; disp old-f flash $BOOTX; go
check '[ $RC = 0 ]' "a dispatch from another boot fenced (rc $RC)"
# the dispatch line could not be journaled: the launch is never sent, nothing is armed
T=b1-dispatch-lost; setup b1-dispatch-lost; touch "$PHONE/journal_drop_dispatch"; go
check '[ $RC = 1 ] && has "could not be journaled; not launched" && ! grep -q "^dispatch flash" "$PHONE/events" && [ "$(rec)" = $RESTORE ]' "dispatch not journaled (rc $RC)"
# the PC's own wait ends before a started write ends: uncertain as before (no restore over it)
# rt-op.sh under its lock: superseded, cancelled, conflicting, duplicate, stale and unknown dispatches
T=op-protocol; setup op-protocol; echo $IMG > "$PHONE/staged"
disp p1 flash; disp p2 restore; op flash p1 "$PHONE/staged" $IMG
check 'jr "^p1 flash failed cancelled$" && ! jr "^p1 flash start" && [ "$(rec)" = $RESTORE ]' "a superseded flash ran: $(tr "\n" "|" < "$PHONE/journal")"
op restore p2 "$PHONE/bright" $RESTORE
check 'jr "^p2 restore done $RESTORE$"' "the newest restore did not run"
disp p3 flash; disp p4 restore; op restore p4 "$PHONE/bright" $RESTORE; op flash p3 "$PHONE/staged" $IMG
check 'jr "^p3 flash cancelled p4$" && jbefore "^p3 flash cancelled p4" "^p4 restore start" && jr "^p3 flash failed cancelled$" && ! jr "^p3 flash start" && [ "$(rec)" = $RESTORE ]' "a restore did not cancel the earlier dispatch: $(tr "\n" "|" < "$PHONE/journal")"
disp p5 restore; disp p6 flash; op flash p6 "$PHONE/staged" $IMG
check 'jr "^p6 flash failed conflict$" && ! jr "^p6 flash start"' "a flash ran beside another open dispatch"
op restore p5 "$PHONE/bright" $RESTORE
check 'jr "^p5 restore done"' "the open restore did not run once the flash had failed"
disp p10 restore; disp p11 restore; op restore p10 "$PHONE/bright" $RESTORE
check 'jr "^p10 restore failed cancelled$" && ! jr "^p10 restore start"' "an older restore ran under a newer open dispatch"
op restore p11 "$PHONE/bright" $RESTORE
check 'jr "^p11 restore done"' "the newer restore did not run"
op flash p7 "$PHONE/staged" $IMG
check 'jr "^p7 flash failed no-dispatch$" && ! jr "^p7 flash start"' "an undispatched op ran"
disp p8 flash $BOOTX; op flash p8 "$PHONE/staged" $IMG
check 'jr "^p8 flash failed stale-boot$" && ! jr "^p8 flash start"' "a dispatch of another boot ran"
disp p9 restore; op restore p9 "$PHONE/bright" $RESTORE; op restore p9 "$PHONE/bright" $RESTORE
check '[ "$(grep -c "^p9 restore start" "$PHONE/journal")" = 1 ] && jr "^p9 restore failed duplicate$"' "a dispatch ran twice"
check '[ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ ! -e "$PHONE/rt-lock.$BOOT0" ]' "protocol: a flash was written, or the lock was left"
# the lock: held by a live writer (busy), by a dead one (broken), with no holder (busy), by a
# dead shell whose process group lives on (its dd: busy), from another boot (ignored, removed)
T=op-lock; setup op-lock
sleep 30 & lp=$!
mkdir "$PHONE/rt-lock.$BOOT0"; echo $lp > "$PHONE/rt-lock.$BOOT0/pid"
disp k1 restore; op restore k1 "$PHONE/bright" $RESTORE
check 'jr "^k1 restore failed busy$" && ! jr "^k1 restore start" && [ "$(lockpid)" = $lp ]' "a live lock was not respected"
kill $lp; wait $lp 2>/dev/null
disp k2 restore; op restore k2 "$PHONE/bright" $RESTORE
check 'jr "^k2 restore done" && [ ! -e "$PHONE/rt-lock.$BOOT0" ]' "a dead holder's lock was not broken: $(tr "\n" "|" < "$PHONE/journal")"
mkdir "$PHONE/rt-lock.$BOOT0"; disp k3 restore; op restore k3 "$PHONE/bright" $RESTORE
check 'jr "^k3 restore failed busy$"' "a lock without a holder was broken"
rmdir "$PHONE/rt-lock.$BOOT0"
bash -c 'set -m; bash -c "sleep 6 & echo \$\$ > \"$PHONE/grp\"; exit 0" & wait' > /dev/null 2>&1
mkdir "$PHONE/rt-lock.$BOOT0"; cp "$PHONE/grp" "$PHONE/rt-lock.$BOOT0/pid"
disp k4 restore; op restore k4 "$PHONE/bright" $RESTORE
check 'jr "^k4 restore failed busy$" && ! kill -0 "$(cat "$PHONE/grp")" 2>/dev/null' "a lock whose holder's group still runs (its dd) was broken"
sleep 6.5; disp k5 restore; op restore k5 "$PHONE/bright" $RESTORE
check 'jr "^k5 restore done"' "the lock was not broken once the group had ended"
mkdir "$PHONE/rt-lock.$BOOTX"; echo 1 > "$PHONE/rt-lock.$BOOTX/pid"; disp k6 restore; op restore k6 "$PHONE/bright" $RESTORE
check 'jr "^k6 restore done" && [ ! -e "$PHONE/rt-lock.$BOOTX" ]' "another boot's lock blocked, or was left"
# mkdir in the mock is atomic like toybox mkdir on the phone (one of several racing creators wins)
for i in 1 2 3; do
	rm -rf "$PHONE/mk"; for j in 1 2 3 4 5 6; do ( mkdir "$PHONE/mk" 2>/dev/null && echo won ) & done > "$PHONE/mk.out"; wait
	check '[ "$(grep -c won "$PHONE/mk.out")" = 1 ]' "mkdir is not exclusive in the mock"
done
rm -rf "$PHONE/mk"
# two restores launched together: never two writers, and the older never writes
for i in 1 2 3 4; do
	disp q$i-a restore; disp q$i-b restore
	"$W/launch" 0 restore q$i-a "$PHONE/bright" $RESTORE; "$W/launch" 0 restore q$i-b "$PHONE/bright" $RESTORE
	jwait "^q$i-a restore \(failed\|done\)" 20; jwait "^q$i-b restore \(failed\|done\)" 20
	check '! jr "^q$i-a restore start" && [ "$(grep -c "^q$i-[ab] restore start" "$PHONE/journal")" -le 1 ]' "racing restores: $(grep "^q$i-" "$PHONE/journal" | tr "\n" "|")"
done
check '[ ! -e "$PHONE/rt-lock.$BOOT0" ]' "racing restores left the lock"

# ---- round 15: Sol R10 B2, the same-boot override of a pending reboot -------------------------
# B2 (Sol's reproduction): a reboot request accepted late; a manual override on the SAME boot let
# a restore run while that reboot could still fire (here it fires in the middle of the restore)
T=b2-override; setup b2-override; echo 12 > "$PHONE/late_delay"; echo 2 > "$PHONE/return_delay"; go
RIDP=$(grep " reboot pending " "$PHONE/journal" | head -1 | cut -d' ' -f1)
check '[ $RC = 3 ] && has "only a new boot ends it: restore-after-hang.sh --reboot-first $RIDP"' "B2: late reboot (rc $RC)"
echo 8 > "$PHONE/dd_slow"; rah --accept-unfinished "$RIDP"; R2=$RC
waitfor "$PHONE/rebooted_flag" 300; sleep 1
check '[ $R2 = 3 ] && ! jr "$RIDP reboot resolved" && ! before dd-restore-start rebooted' "B2: the pending reboot was overridden on its boot, or a restore ran under it (rc $R2): $(tr "\n" " " < "$PHONE/events")"
rm -f "$PHONE/dd_slow"; waitfor "$PHONE/online" 100; rah
check '[ $RC = 0 ] && jr "$RIDP reboot confirmed " && [ "$(rec)" = $RESTORE ]' "B2: after the late reboot (rc $RC)"
# the one same-boot resolution: a normal reboot to the system, a NEW 4.9 boot, then the restore
T=b2-reboot-first; setup b2-reboot-first; echo $IMG > "$PHONE/RECOVERY"; echo "x1 reboot pending $BOOT0" > "$PHONE/journal"
rah --reboot-first wrong
check '[ $RC = 3 ] && has "does not name a reboot pending on this boot" && [ "$(grep -c reboot-system-request "$PHONE/events")" = 0 ]' "--reboot-first with a wrong id (rc $RC)"
rah --reboot-first x1
check '[ $RC = 0 ] && has "normal reboot to the system" && has "new boot .* (was $BOOT0)" && before "rebooted system" dd-restore-start && [ "$(rec)" = $RESTORE ]' "--reboot-first (rc $RC): $(tr "\n" " " < "$PHONE/events")"
check 'jr "^x1 reboot confirmed " && jr "^rah-.*-reboot reboot pending $BOOT0" && jr "^rah-.*-reboot reboot confirmed " && [ "$(grep -c "^rebooted recovery" "$PHONE/events")" = 0 ]' "--reboot-first journal: $(tr "\n" "|" < "$PHONE/journal")"
T=b2-reboot-ignored; setup b2-reboot-ignored; echo $IMG > "$PHONE/RECOVERY"; echo "x1 reboot pending $BOOT0" > "$PHONE/journal"; echo noop > "$PHONE/sys_reboot_mode"
RWAIT=4 rah --reboot-first x1
check '[ $RC = 3 ] && has "no new boot within 15 min after the normal reboot" && [ "$(ev dd-restore-start)" = 0 ] && [ "$(rec)" = $IMG ]' "a normal reboot that did not happen (rc $RC)"
T=b2-reboot-first-clear; setup b2-reboot-first-clear; rah --reboot-first x1
check '[ $RC = 3 ] && has "shows no reboot pending on this boot" && [ "$(grep -c reboot-system-request "$PHONE/events")" = 0 ]' "--reboot-first without a pending reboot (rc $RC)"

# ---- round 15: journal failures ---------------------------------------------------------------
# an unreadable journal: the restorer never reports normal (round 14 printed its end marker anyway)
T=j-unreadable-rah; setup j-unreadable-rah; touch "$PHONE/journal_unreadable"; rah
check '[ $RC = 3 ] && has "the phone journal /data/local/tmp/trial-journal could not be read" && [ "$(ev dd-restore-start)" = 0 ]' "unreadable journal taken as clear (rc $RC)"
T=j-missing-rah; setup j-missing-rah; rm -f "$PHONE/journal"; rah
check '[ $RC = 3 ] && has "could not be read (it is missing)"' "a missing journal taken as clear (rc $RC)"
T=j-missing-trial; setup j-missing-trial; rm -f "$PHONE/journal"; go
check '[ $RC = 0 ] && jr " preflight $BOOT0"' "run-trial.sh does not create a missing journal (rc $RC)"
# a sync that fails, an append that is lost: refused before arming
T=j-nosync; setup j-nosync; touch "$PHONE/journal_nosync"; go
check '[ $RC = 1 ] && has "refused: the phone journal /data/local/tmp/trial-journal is missing or unwritable" && [ "$(ev dd-flash-start)" = 0 ]' "a failing sync not refused (rc $RC)"
T=j-drop; setup j-drop; touch "$PHONE/journal_drop"; go
check '[ $RC = 1 ] && has "missing or unwritable" && [ "$(ev dd-flash-start)" = 0 ]' "a lost append not refused (rc $RC)"
# the journal becomes unwritable after the flash: never rc 0 or 4, RECOVERY STILL ARMED
T=j-ro-after-flash; setup j-ro-after-flash
( jwait " flash done " 100 && touch "$PHONE/journal_ro" ) & go; wait
check '[ $RC = 3 ] && has "RECOVERY STILL ARMED" && [ "$(grep -c "^rebooted" "$PHONE/events")" = 0 ] && [ "$(rec)" = $IMG ]' "journal unwritable after the flash (rc $RC)"
# an open entry far up the journal is still seen (round 14 read only the last 80 lines)
T=j-long; setup j-long; echo abcd > "$PHONE/RECOVERY"; echo "x2 flash start 999999 $BOOTX" > "$PHONE/journal"
for i in $(seq 1 120); do echo "rt-$i preflight $BOOT0" >> "$PHONE/journal"; done
rah
check '[ $RC = 3 ] && has "x2 flash started on another boot" && [ "$(ev dd-restore-start)" = 0 ]' "an open entry beyond the last 80 lines missed (rc $RC)"
# rt-op.sh: a journal append or its read-back that fails stops it before RECOVERY is touched
T=op-nosync; setup op-nosync; echo $IMG > "$PHONE/staged"; disp n1 flash; touch "$PHONE/journal_nosync"
"$W/launch" 0 flash n1 "$PHONE/staged" $IMG; jwait "^n1 flash failed" 20
check 'jr "^n1 flash failed journal$" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ] && [ ! -e "$PHONE/rt-lock.$BOOT0" ]' "rt-op wrote although its journal sync failed: $(tr "\n" "|" < "$PHONE/journal")"
T=op-nogrep; setup op-nogrep; echo $IMG > "$PHONE/staged"; disp n2 flash; touch "$PHONE/op_nogrep"
"$W/launch" 0 flash n2 "$PHONE/staged" $IMG; jwait "^n2 flash failed" 20
check 'jr "^n2 flash failed" && [ "$(ev dd-flash-start)" = 0 ] && [ "$(rec)" = $RESTORE ]' "rt-op wrote although its journal read-back failed: $(tr "\n" "|" < "$PHONE/journal")"
# --status only reads: clear, then an open dispatch, then a reboot of an earlier boot (not confirmed by it)
T=rah-status; setup rah-status; rah --status
check '[ $RC = 0 ] && has "status: nothing open, RECOVERY the normal image" && [ ! -s "$PHONE/journal" ]' "--status on a clear journal (rc $RC)"
disp s1 flash; rah --status
check '[ $RC = 3 ] && has "status: NOT clear (journal dispatched; open dispatches: s1 flash" && [ "$(wc -l < "$PHONE/journal")" = 1 ] && [ "$(ev dd-restore-start)" = 0 ]' "--status with an open dispatch (rc $RC)"
echo "s2 reboot pending $BOOTX" > "$PHONE/journal"; echo abcd > "$PHONE/RECOVERY"; rah --status
check '[ $RC = 3 ] && has "status: NOT clear (journal reboot-happened" && [ "$(wc -l < "$PHONE/journal")" = 1 ] && [ "$(rec)" = abcd ]' "--status wrote or passed (rc $RC)"
rah --status extra
check '[ $RC = 3 ] && has "usage: restore-after-hang.sh"' "--status with an argument (rc $RC)"
# a liveness answer that cannot be had is not "gone"
T=alive-unknown; setup alive-unknown; echo "y1 flash start notapid $BOOT0" > "$PHONE/journal"; TOPW=2 rah
check '[ $RC = 3 ] && has "could not be checked" && ! jr "y1 flash abandoned"' "an unknown liveness taken as dead (rc $RC)"

if [ "$fails" = 0 ]; then echo "run-trial-test: PASS $checks checks"; else echo "run-trial-test: FAIL $fails of $checks"; exit 1; fi

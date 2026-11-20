#!/bin/bash
# Host test of modem-m1-dumps.sh (Sol 6.2 R5 S34, R6 S42/S43) against a mocked
# trial: a fake NCM helper (romram-adb.ps1 stand-in) and a fake adb that keeps
# the trial's state in files. The fake adb RUNS the script's remote commands
# (bash -c) with the device paths mapped to state files, so the phone-side
# identity guard is exercised for real; reads of /dev/kmsg and of the sample
# files are logged only when the payload actually runs. No phone, no adb, no
# PowerShell.
# usage: modem-m1-dumps-test.sh <romram-src> <empty workdir>
# Prints "modem-m1-dumps-test: PASS <n> checks".
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
S=$SRC/modem-m1-dumps.sh
EP='[fe80::1%12]:5555'
MODEL=$(sed -n "s/^MODEL='\(.*\)'\$/\1/p" "$S")	# the M1 DTB /model the script expects
M0MODEL='Samsung Note9 ROM-in-RAM v23a modem m0 (int14 r6 trial + modem_v1 port; M0 read-only discovery, G-CP closed; G-CHG-RESTART open, other owner gates closed; PMIC RTC off)'
BOOT1=0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0
BOOT2=9f8e7d6c-5b4a-3928-1706-f5e4d3c2b1a0
checks=0; fails=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; }

# The fakes use bash builtins where they can: under Git Bash every process
# start costs about 0.1 s.
# (R17 S80) hang <what>: a stub that ignores TERM (and INT), with a child in its own process
# group and, with $PHONE/escape, one more child in a process group of its own (set -m), both
# ignoring TERM too; it sits for 60 s. With $PHONE/late it survives TERM by starting one more
# such child outside its group at its first TERM. Every pid goes to $PHONE/stub.pids ("grp <pid>"
# or "esc <pid>") before $PHONE/hung_<what> appears; the test kills what is left by these pids.
cat > "$W/hang.sh" <<'EOF'
late() {	# once: the guard is set before any process starts (a second TERM can run it meanwhile)
	[ -n "${LATE:-}" ] && return
	LATE=1
	set -m; (trap '' TERM; exec sleep 60) & echo "esc $!" >> "$PHONE/stub.pids"; set +m
}
hang() {
	trap '' TERM INT
	[ -e "$PHONE/late" ] && trap late TERM
	echo "grp $$" >> "$PHONE/stub.pids"
	sleep 60 & echo "grp $!" >> "$PHONE/stub.pids"
	if [ -e "$PHONE/escape" ]; then set -m; sleep 60 & echo "esc $!" >> "$PHONE/stub.pids"; set +m; fi
	touch "$PHONE/hung_$1"
	while :; do wait; [ $? -gt 128 ] || break; done	# a trapped TERM ends a wait early
	exit 1
}
EOF
# taskkill.exe stand-in: records the call and kills nothing. Every /PID must be the Windows pid
# (/proc/<pid>/winpid) of a live Cygwin process below the collector (the parent of this stub's
# timeout) or of a stub process (stub.pids: one whose parent already ended); anything else (a
# Cygwin pid, an unmapped one, any call on Linux) is logged BAD.
cat > "$W/taskkill" <<'EOF'
#!/bin/bash
pp() { local st; PP=; { read -r st < "/proc/$1/stat"; } 2>/dev/null || return 1; st=${st##*) }; st=${st#* }; PP=${st%% *}; }
pp "$PPID"; col=$PP
echo "taskkill $*" >> "$PHONE/taskkill.log"
while [ $# -gt 0 ]; do
	[ "$1" = /PID ] || { shift; continue; }
	n=$2; shift 2; c=
	for f in /proc/[0-9]*/winpid; do
		w=; { read -r w < "$f"; } 2>/dev/null
		[ "$w" = "$n" ] && { c=${f#/proc/}; c=${c%/winpid}; break; }
	done
	ok=; x=$c; k=0
	[ -n "$c" ] && [ -e "$PHONE/stub.pids" ] && while read -r _ q; do [ "$q" = "$c" ] && ok=1; done < "$PHONE/stub.pids"
	while [ -z "$ok" ] && [ -n "$x" ] && [ "$k" -lt 64 ] && pp "$x" && [ -n "$PP" ]; do
		[ "$PP" = "$col" ] && { ok=1; break; }
		x=$PP; k=$((k + 1))
	done
	if [ -n "$ok" ]; then echo "ok $n (pid $c)" >> "$PHONE/taskkill.log"; else echo "BAD $n" >> "$PHONE/taskkill.log"; fi
done
exit 0
EOF
cat > "$W/ps" <<'EOF'
#!/bin/bash
. "${0%/*}/hang.sh"
echo "ps $*" >> "$PHONE/calls.log"
[ -e "$PHONE/helper" ] && while IFS= read -r l; do echo "$l"; done < "$PHONE/helper"
[ -e "$PHONE/helper_ignore" ] && hang helper	# (R17 S80) discovery hangs, ignoring TERM
[ -e "$PHONE/helper_stall" ] && { touch "$PHONE/helper_stalled"; sleep 60; }	# discovery hangs
rc=1; [ -e "$PHONE/helper_rc" ] && read -r rc < "$PHONE/helper_rc"
exit "$rc"
EOF
# fake adb. State files: online, kernel, uid, model, boot, root_works,
# root_boot (boot id after adb root), dumps_left (dumps before the trial
# changes), and once dumps_left reaches 0: kernel_after / boot_after / uid_after
# / model_after (else the trial goes offline); empty (no records), gapstep,
# drops (cache_dropped per dump), catrc, noend (samples cut off), noirq,
# nostate (modem_state unreadable), irqstep (mcu_ipc interrupts per dump).
# (R17 S80) hang_<what> (connect, disconnect, devices, getstate, ident, sample): that call
# hangs once, ignoring TERM (hang.sh).
cat > "$W/adb" <<'EOF'
#!/bin/bash
. "${0%/*}/hang.sh"
P=$PHONE
echo "$*" >> "$P/calls.log"
hang1() { [ -e "$P/hang_$1" ] && { rm -f "$P/hang_$1"; hang "$1"; }; }
tid=5; [ -e "$P/tid" ] && read -r tid < "$P/tid"
ep='[fe80::1%12]:5555'; [ -e "$P/ep" ] && read -r ep < "$P/ep"	# the endpoint adb lists
if [ "$1" = -s ]; then ser=$2; shift 2; else ser=; fi
if [ "$1" = -t ]; then	# adb -t <transport id>: the trial's current transport, or another device
	case "$2" in
	"$tid") ;;
	1|2) echo "OTHER DEVICE (transport $2): $*" >> "$P/calls.log"; echo "other device"; exit 0 ;;
	*) echo "error: no device with transport id '$2'" >&2; exit 1 ;;
	esac
	shift 2
fi
case "$1" in
connect)
	hang1 connect
	[ -e "$P/connect_slow" ] && { touch "$P/connect_started"; sleep 6; }
	echo "connect-done $2" >> "$P/calls.log"; echo "$1 $2"; exit 0 ;;
disconnect) hang1 disconnect; echo "$1 $2"; exit 0 ;;
devices)
	hang1 devices
	echo "List of devices attached"
	# other devices adb may list: the 4.9 phone's USB serial and an emulator (never to be used)
	printf '%s device usb:1-1 product:crownltexx model:SM_N960F device:crownlte transport_id:1\n' PHONE_SERIAL
	printf '%s device product:sdk model:sdk device:generic transport_id:2\n' emulator-5554
	[ -e "$P/online" ] && [ ! -e "$P/no_tid" ] && printf '%s device product:crownlte model:SM_N960F device:crownlte transport_id:%s\n' "$ep" "$tid"
	exit 0 ;;
get-state) hang1 getstate; [ -e "$P/online" ] && { echo device; exit 0; }; echo offline; exit 1 ;;
root)
	[ -e "$P/root_works" ] && echo 0 > "$P/uid"
	[ -e "$P/root_boot" ] && { read -r x < "$P/root_boot"; echo "$x" > "$P/boot"; }
	echo $((tid + 1)) > "$P/tid"	# adbd restarts: a new transport
	echo "restarting adbd as root"; exit 0 ;;
shell)
	[ -e "$P/online" ] || { echo "error: device offline" >&2; exit 1; }
	case "$2" in *modem_state*) hang1 sample ;; *kmsg*) ;; *) hang1 ident ;; esac
	read -r k < "$P/k" 2>/dev/null || k=0
	echo "$((200 + 60 * (k + 1))).12 100.00" > "$P/uptime"
	step=600; [ -e "$P/irqstep" ] && read -r step < "$P/irqstep"
	tot=$((k * step)); [ -e "$P/irqback" ] && tot=$(( (3 - k) * 600 ))	# a count going backwards
	if [ -e "$P/noirq" ]; then : > "$P/interrupts"
	elif [ -e "$P/nomcu" ]; then printf ' 78: 0 0 0 0 GICv3 cp_wdt\n' > "$P/interrupts"	# no mcu_ipc row
	else printf ' 77: %d 0 0 0 GICv3 mcu_ipc\n 78: 0 0 0 0 GICv3 cp_wdt\n' $tot > "$P/interrupts"; fi
	if [ -e "$P/nostate" ]; then rm -f "$P/modem_state"
	elif [ -e "$P/offline2" ] && [ "$k" = 1 ]; then echo OFFLINE > "$P/modem_state"	# sample 2 not ONLINE
	else echo ONLINE > "$P/modem_state"; fi
	c=$2
	c=${c//\/proc\/uptime/$P\/uptime}
	c=${c//\/proc\/device-tree\/model/$P\/model}
	c=${c//\/proc\/sys\/kernel\/random\/boot_id/$P\/boot}
	c=${c//\/sys\/devices\/platform\/10000.mif_pdata\/modem_state/$P\/modem_state}
	c=${c//\/proc\/interrupts/$P\/interrupts}
	c=${c//timeout 3 cat \/dev\/kmsg/kread}
	# the phone's tools as builtins-only functions
	cat() { local f l; for f; do [ -e "$f" ] || { echo "cat: $f: No such file or directory" >&2; return 1; }
		while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$f"; done; }
	uname() { local x; read -r x < "$P/kernel"; echo "$x"; }
	id() { local x; read -r x < "$P/uid"; echo "$x"; }
	kread() { # one ring read: logged, then the records
		local k step d base j c x
		echo "READ kmsg" >> "$P/calls.log"
		read -r k < "$P/k" 2>/dev/null || k=0; k=$((k + 1)); echo $k > "$P/k"
		local up=$((200 + 60 * k))
		c=124
		if [ ! -e "$P/empty" ]; then
			read -r step < "$P/gapstep" 2>/dev/null || step=90
			d=0; [ -e "$P/drops" ] && { mapfile -t dl < "$P/drops"; d=${dl[k - 1]:-0}; }
			base=$(( (k - 1) * step ))
			for ((j = 0; j < 100; j++)); do
				echo "6,$((base + j)),$(( (up - 60) * 1000000 + j * 600000 )),-;line $j"
			done
			echo "14,$((base + 100)),$(( up * 1000000 )),-;crownlte-diag: alive elapsed_ms=1 deadline_s=600 cache=1 sent=1 cache_dropped=$d kmsg_lost=0 kernel=x"
			[ -e "$P/catrc" ] && read -r c < "$P/catrc"
		fi
		read -r left < "$P/dumps_left"
		left=$((left - 1)); echo $left > "$P/dumps_left"
		if [ "$left" -le 0 ]; then
			x=0
			for f in kernel boot uid model; do
				[ -e "$P/${f}_after" ] && { read -r v < "$P/${f}_after"; echo "$v" > "$P/$f"; x=1; }
			done
			[ "$x" = 1 ] || rm -f "$P/online"
		fi
		return "$c"
	}
	grep() { [[ $* == *interrupts* ]] && echo "READ sample" >> "$P/calls.log"; command grep "$@"; }
	export -f cat uname id kread grep
	export P
	if [ -e "$P/noend" ] && [[ $c == *modem_state* ]]; then	# a sample cut off before its end line
		bash -c "$c" | command grep -v '^@m1d end$'
	else
		bash -c "$c"
	fi ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
chmod +x "$W/ps" "$W/adb" "$W/taskkill"
touch "$W/helper.ps1"
: > "$W/times"

# setup <name>: a fresh trial (the M1 DTB, 6.12, root, one boot) and run dir
setup() {
	T=$1
	PHONE=$W/$T; export PHONE
	mkdir -p "$PHONE"; RUN=$PHONE/pack/run-20261119-120000-1; mkdir -p "$RUN"
	: > "$PHONE/calls.log"
	printf '[  1.0s] adapter ...\n[  2.0s] PASS tcp %s answers\n[  3.0s] PASS adb device %s\n' "$EP" "$EP" > "$PHONE/helper"
	echo 0 > "$PHONE/helper_rc"
	echo 6.12.93-crownlte-diag+ > "$PHONE/kernel"; echo 0 > "$PHONE/uid"; echo 3 > "$PHONE/dumps_left"
	printf '%s\n' "$MODEL" > "$PHONE/model"; echo $BOOT1 > "$PHONE/boot"
	touch "$PHONE/online"
}
# go <args>: run the script; TMAX (collection budget, default 60 s: every case
# but the budget cases ends on its own within a few iterations) and TSLEEP
# (wait between dumps, default 0) per case; 120 s hard stop. Each case's
# duration goes to $W/times.
go() {
	local t0=$SECONDS
	ANDROID_SERIAL=PHONE_SERIAL CROWNLTE_M1D_ADB=$W/adb CROWNLTE_M1D_PS=$W/ps CROWNLTE_M1D_HELPER=$W/helper.ps1 CROWNLTE_M1D_TASKKILL=$W/taskkill \
	CROWNLTE_M1D_WAIT=5 CROWNLTE_M1D_MAXRUN=${TMAX:-60} CROWNLTE_M1D_SLEEPMAX=${TSLEEP:-0} CROWNLTE_M1D_SLEEPMIN=${TSLEEP:-0} \
		timeout 120 bash "$S" "$@" > "$PHONE/out" 2>&1
	echo $? > "$PHONE/rc"
	DUR=$((SECONDS - t0))
	echo "$T $DUR" >> "$W/times"
}
rc() { cat "$PHONE/rc"; }
nshell() { grep -c ' shell ' "$PHONE/calls.log"; }
nread() { grep -c '^READ kmsg$' "$PHONE/calls.log"; }
nk() { grep -c "cmd kmsg-.* records=[1-9][0-9]* seq=" "$RUN/m1-adb/dumps.log" 2>/dev/null; }	# valid dumps
nkf() { ls "$RUN/m1-adb"/kmsg-*.txt 2>/dev/null | wc -l; }
nroot() { grep -c -- " root$" "$PHONE/calls.log"; }
summ() { grep -q -- "$1" "$RUN/m1-adb/summary.txt"; }
# every adb call except connect/disconnect is pinned to the endpoint
# (R13 S62: identity and adb root go over -t <transport id>)
pinned() { ! grep -v '^ps \|^connect \|^connect-done \|^disconnect \|^READ \|^devices -l$' "$PHONE/calls.log" | grep -vF -- "-s $EP " | grep -vq -- '^-t [0-9][0-9]* '; }
none49() { ! grep -q PHONE_SERIAL "$PHONE/calls.log"; }
# the first identity command came before the first adb root
id_before_root() { local f r; f=$(grep -n ' shell ' "$PHONE/calls.log" | head -1 | cut -d: -f1); r=$(grep -n -- ' root$' "$PHONE/calls.log" | head -1 | cut -d: -f1); [ -n "$f" ] && [ -n "$r" ] && [ "$f" -lt "$r" ]; }

check '[ -n "$MODEL" ] && [[ $MODEL == "Samsung Note9 ROM-in-RAM v23a modem m1 ("* ]]' "MODEL not found in the script"

setup absent; echo 1 > "$PHONE/helper_rc"; echo '[ 5.0s] FAIL no adbd reachable within 5s' > "$PHONE/helper"; rm -f "$PHONE/online"
go "$RUN"
check '[ "$(rc)" = 1 ]' "phone absent: rc 1 (got $(rc))"
check '[ "$(nshell)" = 0 ] && [ "$(nkf)" = 0 ]' "phone absent: no adb shell, no dump"
check 'grep -q "refused: no trial adb over NCM" "$PHONE/out"' "phone absent: refusal line"
check 'none49' "phone absent: 4.9 serial never addressed"

setup usb49; echo '[ 3.0s] PASS adb device PHONE_SERIAL' > "$PHONE/helper"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nshell)" = 0 ] && none49' "USB serial endpoint refused"

setup otherep; echo '[ 3.0s] PASS adb device emulator-5554' > "$PHONE/helper"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nshell)" = 0 ]' "non-NCM endpoint refused"

setup v4ep; printf '[ 3.0s] PASS adb device 169.254.42.1:5555\r\n' > "$PHONE/helper"; echo 169.254.42.1:5555 > "$PHONE/ep"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ]' "IPv4 NCM endpoint (CRLF output) accepted"

setup k49; echo 4.9.337-crownlte > "$PHONE/kernel"; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nread)" = 0 ] && [ "$(nroot)" = 0 ]' "4.9 kernel: refused before adb root, no read"

setup m0model; printf '%s\n' "$M0MODEL" > "$PHONE/model"; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works"
go "$RUN"
check '[ "$(rc)" = 1 ] && grep -q "does not run the M1 trial DTB" "$PHONE/out"' "M0 DTB refused"
check '[ "$(nread)" = 0 ] && [ "$(nroot)" = 0 ]' "M0 DTB: no adb root, no read"

setup noroot; echo 2000 > "$PHONE/uid"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nread)" = 0 ]' "no root: refused, no read"
check 'id_before_root' "no root: identity checked before adb root"
check 'grep -q -- "^-t 5 root$" "$PHONE/calls.log"' "no root: adb root tried on the identified transport (-t 5)"

setup rootok; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ] && id_before_root' "identity, adb root, then dumps"
# (R13 S62) identity and adb root over the same transport id; reacquired after the restart
check 'grep -q -- "^-t 5 shell" "$PHONE/calls.log" && grep -q -- "^-t 5 root$" "$PHONE/calls.log" && grep -q -- "^-t 6 shell" "$PHONE/calls.log"' "identity/root not on -t 5, or the post-root check not on the new -t 6"
check 'grep -qF "transport [fe80::1%12]:5555 after adb root: transport_id 6" "$RUN/m1-adb/dumps.log" && grep -q "^connect " "$PHONE/calls.log" && pinned' "transport not reacquired / reconnect missing / unpinned call"

setup notid; touch "$PHONE/no_tid"
go "$RUN"
check '[ "$(rc)" = 1 ] && grep -q "refused: adb lists no transport id" "$PHONE/out" && [ "$(nread)" = 0 ] && [ "$(nroot)" = 0 ]' "no transport id: refused before anything"

# (R13 S61) the helper connected, then failed: its endpoint is disconnected and that is logged
setup helperfail; printf '[  2.0s] PASS tcp %s answers\n[ 22.0s] FAIL adb state unauthorized\n' "$EP" > "$PHONE/helper"; echo 2 > "$PHONE/helper_rc"
go "$RUN"
check '[ "$(rc)" = 1 ] && grep -qF -- "disconnect $EP" "$PHONE/calls.log" && grep -qF "disconnect $EP: rc=0" "$RUN/m1-adb/dumps.log" && [ "$(nshell)" = 0 ]' "helper failure: endpoint not disconnected or not logged"

setup rootreboot; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works"; echo $BOOT2 > "$PHONE/root_boot"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nread)" = 0 ] && grep -q "not the same M1 trial boot" "$PHONE/out"' "another boot after adb root: refused, no read"

setup alreadyroot
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ] && [ "$(nroot)" = 0 ]' "adbd already root: no adb root sent"
check 'grep -q "already runs as root" "$PHONE/out"' "adbd already root: noted"

setup normal
go "$RUN"
check '[ "$(rc)" = 0 ]' "normal: rc 0"
check '[ "$(nk)" = 3 ] && [ "$(nread)" = 3 ]' "normal: 3 dumps then disconnect (got $(nk) / $(nread) reads)"
check 'grep -q "^ps " "$PHONE/calls.log" && ! grep -q "^ps .*-Root" "$PHONE/calls.log"' "normal: helper called without -Root"
check 'pinned' "normal: every adb call pinned with -s endpoint despite ANDROID_SERIAL"
check 'none49' "normal: 4.9 serial never addressed"
check 'summ "stop: trial disconnected"' "normal: stop reason disconnect"
check 'summ "identity: model_ok=1 boot=$BOOT1 uname=6.12.93-crownlte-diag+ uid=0"' "normal: identity in the summary"
check 'summ "five-minute sample: sample-02, uptime 320.12 s, modem_state=ONLINE"' "normal: five-minute sample"
check 'summ "usable samples: 3; ONLINE intervals with a valid mcu_ipc rate: 2; invalid pairs (uptime or counter not increasing): 0; highest mcu_ipc rate: 10/s"' "normal: usable samples and the interrupt rate"
check 'grep -q "^ps .*-CallTimeoutSec 30" "$PHONE/calls.log"' "normal: the helper bounds its adb calls"
check 'summ "coverage gaps (WARN): 0; cache_dropped increases (WARN, leads only): 0"' "normal: no WARN"
check '[ "$(grep -c "cmd kmsg-.* rc=0 cat_rc=124 records=101 " "$RUN/m1-adb/dumps.log")" = 3 ]' "normal: statuses logged"
check '! grep -q "line 5" "$PHONE/out"' "normal: no kmsg text on the terminal"
check 'grep -qF -- "disconnect $EP" "$PHONE/calls.log"' "normal: disconnects the endpoint"
h1=$(sha256sum "$RUN/m1-adb/dumps.log")
touch "$PHONE/online"; echo 3 > "$PHONE/dumps_left"; echo 0 > "$PHONE/k"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(grep -c "cmd kmsg-.* records=101 " "$RUN/m1-adb-2/dumps.log")" = 3 ]' "second series goes to m1-adb-2"
check '[ "$(sha256sum "$RUN/m1-adb/dumps.log")" = "$h1" ]' "second series leaves m1-adb untouched"
for s in 3 4 5 6 7 8 9; do mkdir "$RUN/m1-adb-$s"; done
go "$RUN"
check '[ "$(rc)" = 1 ] && grep -q "cannot create a new m1-adb directory" "$PHONE/out"' "all ten series directories taken: refused"

# identity changes mid-run: the phone-side guard skips the reads
for c in kernel boot uid model; do
	setup change-$c; echo 2 > "$PHONE/dumps_left"
	case $c in
	kernel) echo 4.9.337-crownlte > "$PHONE/kernel_after" ;;
	boot) echo $BOOT2 > "$PHONE/boot_after" ;;
	uid) echo 2000 > "$PHONE/uid_after" ;;
	model) printf '%s\n' "$M0MODEL" > "$PHONE/model_after" ;;
	esac
	go "$RUN"
	check '[ "$(rc)" = 0 ] && [ "$(nread)" = 2 ]' "$c change: only the 2 reads before it ($(nread))"
	check '[ "$(grep -c "^READ sample" "$PHONE/calls.log")" = 2 ]' "$c change: sample read skipped"
	check 'summ "stop: the endpoint no longer passes the identity check"' "$c change: stops"
	check '[ "$(grep -c "cmd kmsg-.*INVALID" "$RUN/m1-adb/dumps.log")" = 1 ]' "$c change: one skipped dump"
done

setup drop; printf '0\n0\n4096\n' > "$PHONE/drops"
go "$RUN"
check '[ "$(grep -c "WARN cache_dropped 0 -> 4096" "$RUN/m1-adb/dumps.log")" = 1 ]' "cache_dropped increase warned"
check 'summ "cache_dropped increases (WARN, leads only): 1"' "cache_dropped increase in summary"

setup drop0; printf '512\n512\n512\n' > "$PHONE/drops"
go "$RUN"
check '[ "$(grep -c "WARN cache_dropped already 512 at the first dump" "$RUN/m1-adb/dumps.log")" = 1 ] && summ "leads only): 1"' "cache_dropped > 0 at the first dump warned once"

setup gap; echo 200 > "$PHONE/gapstep"
go "$RUN"
check '[ "$(grep -c "WARN dump coverage gap" "$RUN/m1-adb/dumps.log")" = 2 ]' "coverage gaps warned"
check 'grep -q "seq 101-199 is in no dump" "$RUN/m1-adb/dumps.log"' "coverage gap range"

setup storm; echo 90000 > "$PHONE/irqstep"
go "$RUN"
check 'summ "highest mcu_ipc rate: 1500/s" && summ "1000/s or more (WARN): 2"' "mailbox interrupt storm warned"
# (R13 S60) the threshold in integers: exactly 1000/s warns, 999.98/s does not
setup rate1000; echo 60000 > "$PHONE/irqstep"
go "$RUN"
check 'summ "highest mcu_ipc rate: 1000/s" && summ "1000/s or more (WARN): 2"' "exactly 1000/s not warned"
setup rate999; echo 59999 > "$PHONE/irqstep"
go "$RUN"
check 'summ "highest mcu_ipc rate: 999/s" && summ "1000/s or more (WARN): 0"' "999.98/s warned"
check 'grep -qF "disconnect $EP: rc=0" "$RUN/m1-adb/dumps.log"' "normal end: disconnect not logged"

setup nomcu; touch "$PHONE/nomcu"
go "$RUN"
check '[ "$(nk)" = 3 ] && summ "usable samples: 0;" && summ "five-minute sample: none"' "samples with interrupt rows but no mcu_ipc row are not usable"

setup irqback; touch "$PHONE/irqback"
go "$RUN"
check 'summ "ONLINE intervals with a valid mcu_ipc rate: 0; invalid pairs (uptime or counter not increasing): 2;" && summ "highest mcu_ipc rate: -/s"' "a decreasing count gives invalid pairs, no rate"

setup offline2; touch "$PHONE/offline2"
go "$RUN"
check 'summ "usable samples: 3; ONLINE intervals with a valid mcu_ipc rate: 0;"' "intervals touching a non-ONLINE sample give no rate"

# INT/TERM: the running command is stopped at once, only the own endpoint is
# disconnected, the partial summary is written (R12 S50)
go_sig() { # $1 signal, $2 file whose appearance is the moment, $3 grep pattern in it (or -)
	local t0 i p
	set -m	# job control: a background job keeps SIGINT (non-interactive shells ignore it)
	# --default-signal: SIGINT may arrive ignored (nohup, a background runner); a shell cannot
	# trap a signal ignored at its start, so the script under test starts with it reset
	env --default-signal=INT,TERM \
	ANDROID_SERIAL=PHONE_SERIAL CROWNLTE_M1D_ADB=$W/adb CROWNLTE_M1D_PS=$W/ps CROWNLTE_M1D_HELPER=$W/helper.ps1 CROWNLTE_M1D_TASKKILL=$W/taskkill \
	CROWNLTE_M1D_WAIT=5 CROWNLTE_M1D_MAXRUN=600 CROWNLTE_M1D_SLEEPMAX=60 CROWNLTE_M1D_SLEEPMIN=60 \
		bash "$S" "$RUN" > "$PHONE/out" 2>&1 &
	p=$!
	set +m
	for i in $(seq 1 300); do
		[ -e "$2" ] && { [ "$3" = - ] || grep -q "$3" "$2"; } && break
		sleep 0.1
	done
	sleep 0.5
	t0=$SECONDS
	kill -"$1" "$p"
	wait "$p"; echo $? > "$PHONE/rc"
	DUR=$((SECONDS - t0))
	echo "$T $DUR" >> "$W/times"
}
for sig in TERM INT; do
	setup sig-$sig; echo 999 > "$PHONE/dumps_left"
	go_sig $sig "$RUN/m1-adb/dumps.log" "cmd kmsg-01"
	code=143; [ $sig = INT ] && code=130
	check '[ "$(rc)" = $code ] && [ "$DUR" -lt 10 ]' "$sig while waiting: rc $(rc) after $DUR s (want $code, under 10 s)"
	check 'summ "stop: interrupted ($sig)" && summ "valid dumps: 1"' "$sig: partial summary written"
	check 'grep -qF -- "disconnect $EP" "$PHONE/calls.log" && [ "$(grep -c "^disconnect " "$PHONE/calls.log")" = 1 ]' "$sig: only the own endpoint disconnected"
	# (R17 S80) the running sleep ends on the TERM to its tree: nothing left for the KILL
	check 'grep -q "stopped the running command: 1 processes in its tree, taskkill .*, 0 killed after the 5s grace" "$RUN/m1-adb/dumps.log"' "$sig: the sleep was not stopped by the TERM: $(grep "stopped the running" "$RUN/m1-adb/dumps.log")"
done
# (R14 S71) TERM while the post-root reconnect is in flight: it settles before the disconnect
setup sig-connect; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works" "$PHONE/connect_slow"
go_sig TERM "$PHONE/connect_started" -
check '[ "$(rc)" = 143 ] && grep -q "waiting for the in-flight adb connect to settle" "$PHONE/out"' "TERM during the reconnect: rc $(rc), no settle"
cl() { grep -n -- "$1" "$PHONE/calls.log" | tail -1 | cut -d: -f1; }
check '[ -n "$(cl "^connect-done")" ] && [ -n "$(cl "^disconnect ")" ] && [ "$(cl "^connect-done")" -lt "$(cl "^disconnect ")" ]' "the disconnect overtook the in-flight connect: $(tr "\n" "|" < "$PHONE/calls.log" | tail -c 300)"
setup sig-discovery; touch "$PHONE/helper_stall"
go_sig TERM "$PHONE/helper_stalled" -
check '[ "$(rc)" = 143 ] && [ "$DUR" -lt 10 ]' "TERM during discovery: rc $(rc) after $DUR s"
check 'grep -qF -- "disconnect $EP" "$PHONE/calls.log" && summ "stop: interrupted (TERM)"' "TERM during discovery: the endpoint the helper named is disconnected, summary written"
check '[ "$(nread)" = 0 ]' "TERM during discovery: no read"

# (R17 S80) hard bounds and the bounded process-tree cleanup. go_bg <bound s> [<signal> <file>
# <pattern or ->]: runs the script in the background (TCALLT, TWAIT, TSLACK: the bounds it gets)
# and kills it if it still runs <bound> s after its start (or after the signal): the case then
# fails on its rc. BDUR = tenths of a second it ran (from the signal); LEFT = the stub processes
# (stub.pids) still alive afterwards, as "grp:<pid>" / "esc:<pid>"; all of them are then killed
# by their own pid.
ds() { local t=${EPOCHREALTIME/[.,]/}; DS=$((10#$t / 100000)); }
live() { local st; { read -r st < "/proc/$1/stat"; } 2>/dev/null || return 1; st=${st##*) }; [ "${st%% *}" != Z ]; }
go_bg() {
	local b=$1 p i t0 x pid
	set -m
	env --default-signal=INT,TERM \
	ANDROID_SERIAL=PHONE_SERIAL CROWNLTE_M1D_ADB=$W/adb CROWNLTE_M1D_PS=$W/ps CROWNLTE_M1D_HELPER=$W/helper.ps1 CROWNLTE_M1D_TASKKILL=$W/taskkill \
	CROWNLTE_M1D_WAIT=${TWAIT:-5} CROWNLTE_M1D_SLACK=${TSLACK:-120} ${TCALLT:+CROWNLTE_M1D_CALLT=$TCALLT} \
	CROWNLTE_M1D_MAXRUN=600 CROWNLTE_M1D_SLEEPMAX=0 CROWNLTE_M1D_SLEEPMIN=0 \
		bash "$S" "$RUN" > "$PHONE/out" 2>&1 &
	p=$!
	set +m
	ds; t0=$DS
	if [ $# -gt 1 ]; then
		for i in $(seq 1 300); do
			[ -e "$3" ] && { [ "$4" = - ] || grep -q "$4" "$3"; } && break
			sleep 0.1
		done
		sleep 0.5
		ds; t0=$DS
		kill -"$2" "$p"
	fi
	while kill -0 "$p" 2>/dev/null; do
		ds; [ $((DS - t0)) -ge $((b * 10)) ] && break
		sleep 0.2
	done
	ds; BDUR=$((DS - t0))
	if kill -0 "$p" 2>/dev/null; then
		kill -KILL "$p"; wait "$p" 2>/dev/null; echo "still running at the ${b}s bound" > "$PHONE/rc"
	else
		wait "$p"; echo $? > "$PHONE/rc"
	fi
	for i in 1 2 3 4 5 6; do	# a killed process may take a moment to vanish
		LEFT=
		[ -e "$PHONE/stub.pids" ] && while read -r x pid; do live "$pid" && LEFT+=" $x:$pid"; done < "$PHONE/stub.pids"
		[ -z "$LEFT" ] && break
		sleep 0.2
	done
	[ -e "$PHONE/stub.pids" ] && while read -r x pid; do live "$pid" && kill -KILL "$pid" 2>/dev/null; done < "$PHONE/stub.pids"
	echo "$T $((BDUR / 10))" >> "$W/times"
}
grpleft() { [[ $LEFT == *grp:* ]]; }	# a stub process of the hung call's own process group
nstubs() { [ -e "$PHONE/stub.pids" ] && grep -c . "$PHONE/stub.pids" || echo 0; }
# discovery: a helper that ignores TERM, bound 2 s (wait 2, no slack): KILL 5 s later, then refused
setup hard-helper; touch "$PHONE/helper_ignore"
TWAIT=2 TSLACK=0 go_bg 25
check '[ "$(rc)" = 1 ] && [ "$BDUR" -le 200 ]' "TERM-ignoring helper, 2 s bound: collector ended after $BDUR ds, rc $(rc) (want 1 within 2+5 s, at most 20 s)"
check '[ "$(nstubs)" = 2 ] && ! grpleft' "TERM-ignoring helper: still alive after the bound:$LEFT"
check 'grep -q "refused: no trial adb over NCM (helper rc=137" "$PHONE/out" && grep -qF -- "disconnect $EP" "$PHONE/calls.log"' "TERM-ignoring helper: not refused with rc 137 / endpoint not disconnected"
# an adb shell (sample, over -s) that ignores TERM, bound 4 s: KILL 5 s later, the run goes on
setup hard-sample; touch "$PHONE/hang_sample"; echo 1 > "$PHONE/dumps_left"
TCALLT=4 go_bg 50
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 1 ] && [ "$(nstubs)" = 2 ] && ! grpleft' "TERM-ignoring adb shell: rc $(rc), $(nk) dumps, left:$LEFT"
check 'grep -q "cmd sample-01 rc=137 usable=0" "$RUN/m1-adb/dumps.log" && [ "$BDUR" -le 400 ]' "TERM-ignoring adb shell: sample not KILLed at 4+5 s (took $BDUR ds)"
# the identity command (over -t) ignores TERM: KILL, refused
setup hard-ident; touch "$PHONE/hang_ident"
TCALLT=4 go_bg 40
check '[ "$(rc)" = 1 ] && grep -q "refused: no identity line" "$PHONE/out" && [ "$(nstubs)" = 2 ] && ! grpleft && [ "$BDUR" -le 300 ]' "TERM-ignoring identity call: rc $(rc) after $BDUR ds, left:$LEFT"
# adb devices and then adb disconnect ignore TERM, each with a child outside its process group
# that keeps the output open: both are KILLed and the collector does not wait for that child
setup hard-devices; touch "$PHONE/hang_devices" "$PHONE/hang_disconnect" "$PHONE/escape"
TCALLT=4 go_bg 55
check '[ "$(rc)" = 1 ] && grep -q "refused: adb lists no transport id" "$PHONE/out" && [ "$(nread)" = 0 ]' "TERM-ignoring adb devices: rc $(rc), not refused"
check '[ "$(nstubs)" = 6 ] && ! grpleft && [ "$BDUR" -le 450 ]' "TERM-ignoring devices/disconnect: collector took $BDUR ds, left:$LEFT"
check 'grep -qF "disconnect $EP: rc=137" "$RUN/m1-adb/dumps.log"' "TERM-ignoring disconnect: rc 137 not logged"
# adb get-state ignores TERM: KILLed, read as no state: the trial counts as disconnected
setup hard-getstate; touch "$PHONE/empty" "$PHONE/hang_getstate" "$PHONE/escape"; echo 99 > "$PHONE/dumps_left"
TCALLT=4 go_bg 50
check '[ "$(rc)" = 2 ] && summ "stop: trial disconnected (get-state '"'none'"')" && [ "$(nstubs)" = 3 ] && ! grpleft && [ "$BDUR" -le 400 ]' "TERM-ignoring get-state: rc $(rc) after $BDUR ds, left:$LEFT"
# the post-root adb connect ignores TERM: KILLed, the run goes on
setup hard-connect; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works" "$PHONE/hang_connect"; echo 1 > "$PHONE/dumps_left"
TCALLT=4 go_bg 50
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 1 ] && [ "$(nstubs)" = 2 ] && ! grpleft && [ "$BDUR" -le 400 ]' "TERM-ignoring adb connect: rc $(rc) after $BDUR ds, left:$LEFT"
# TERM to the collector while a TERM-ignoring helper / adb shell runs, each with a child in its
# process group and one outside it: the collector ends within 10 s and the whole tree is gone
setup sig-hard-helper; touch "$PHONE/helper_ignore" "$PHONE/escape"
go_bg 25 TERM "$PHONE/hung_helper" -
check '[ "$(rc)" = 143 ] && [ "$BDUR" -lt 150 ]' "TERM during a TERM-ignoring helper: rc $(rc) after $BDUR ds (want 143, under 15 s)"
check '[ "$(nstubs)" = 3 ] && [ -z "$LEFT" ]' "TERM during a TERM-ignoring helper: process tree left:$LEFT"
check 'grep -qF -- "disconnect $EP" "$PHONE/calls.log" && summ "stop: interrupted (TERM)" && grep -q "stopped the running command: [4-9] processes in its tree" "$RUN/m1-adb/dumps.log"' "TERM during a TERM-ignoring helper: no disconnect / summary / tree line"
# (and the adb shell starts a child outside its process group on each TERM: it joins the tree)
setup sig-hard-sample; touch "$PHONE/hang_sample" "$PHONE/escape" "$PHONE/late"; echo 99 > "$PHONE/dumps_left"
go_bg 25 TERM "$PHONE/hung_sample" -
check '[ "$(rc)" = 143 ] && [ "$BDUR" -lt 150 ] && [ "$(nstubs)" = 4 ] && [ -z "$LEFT" ]' "TERM during a TERM-ignoring adb shell: rc $(rc) after $BDUR ds, $(nstubs) stub processes, tree left:$LEFT"
check 'grep -qF -- "disconnect $EP" "$PHONE/calls.log" && summ "stop: interrupted (TERM)"' "TERM during a TERM-ignoring adb shell: no disconnect / summary"
# TERM while the post-root connect hangs, ignoring TERM: the settle wait is bounded, the connect
# is KILLed by its own bound, the child that left its process group is stopped by the tree cleanup
setup sig-hard-connect; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works" "$PHONE/hang_connect" "$PHONE/escape"
TCALLT=4 go_bg 40 TERM "$PHONE/hung_connect" -
check '[ "$(rc)" = 143 ] && grep -q "waiting for the in-flight adb connect to settle" "$PHONE/out" && [ "$BDUR" -lt 300 ]' "TERM during a hung connect: rc $(rc) after $BDUR ds"
check '[ "$(nstubs)" = 3 ] && [ -z "$LEFT" ] && grep -qF -- "disconnect $EP" "$PHONE/calls.log"' "TERM during a hung connect: tree left:$LEFT, or no disconnect"
# taskkill: only Windows pids of the collector's own tree (Git Bash); never on Linux
check '! grep -qs BAD "$W"/*/taskkill.log' "taskkill got a pid that is not a Windows pid of the collector's tree: $(grep -hs BAD "$W"/*/taskkill.log | head -3 | tr "\n" " ")"
if [ -e "/proc/$$/winpid" ]; then
	check 'grep -qs "^ok " "$W/sig-hard-helper/taskkill.log" && grep -qs "^taskkill .*/T /F$" "$W/sig-hard-helper/taskkill.log"' "Git Bash: no taskkill /T /F on the helper's tree"
else
	check '! ls "$W"/*/taskkill.log > /dev/null 2>&1' "Linux: taskkill called"
fi

setup noirq; touch "$PHONE/noirq"
go "$RUN"
check '[ "$(nk)" = 3 ] && summ "usable samples: 0;" && summ "five-minute sample: none"' "samples without interrupt rows are not usable"

setup nostate; touch "$PHONE/nostate"
go "$RUN"
check '[ "$(nk)" = 3 ] && summ "usable samples: 0;" && summ "five-minute sample: none"' "samples with a modem_state read error are not usable"

setup sampletrunc; touch "$PHONE/noend"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ] && summ "five-minute sample: none"' "cut-off samples (no end line) are not usable"

setup empty; touch "$PHONE/empty"; echo 99 > "$PHONE/dumps_left"
go "$RUN"
check '[ "$(rc)" = 2 ]' "no records: rc 2 (got $(rc))"
check 'summ "stop: 3 failed iterations in a row"' "no records: stops after 3"

setup catfail; echo 1 > "$PHONE/catrc"; echo 99 > "$PHONE/dumps_left"
go "$RUN"
check '[ "$(rc)" = 2 ] && [ "$(nk)" = 0 ]' "cat failing with records: no valid dump, rc 2"

setup budget; echo 999 > "$PHONE/dumps_left"
TMAX=3 TSLEEP=1 go "$RUN/"
check '[ "$(rc)" = 0 ] && summ "stop: collection budget 3s spent"' "a trial that never disconnects: stops when the budget is spent (run dir with a trailing slash)"
check '[ "$(nk)" -ge 1 ] && [ "$(nk)" -le 4 ]' "budget: 1-4 dumps in 3 s with 1 s waits (got $(nk))"

setup budgetcap; echo 999 > "$PHONE/dumps_left"
TMAX=4 TSLEEP=40 go "$RUN"
check '[ "$(rc)" = 0 ] && summ "stop: collection budget 4s spent" && [ "$DUR" -lt 30 ]' "the wait is capped to the remaining budget (took $DUR s with 40 s waits)"

setup baddir
go "$PHONE/pack"
check '[ "$(rc)" = 1 ] && [ "$(nshell)" = 0 ] && [ ! -e "$PHONE/pack/m1-adb" ]' "pack dir (not run-*) refused"
go "$PHONE/nonexistent"
check '[ "$(rc)" = 1 ]' "missing run dir refused"
go
check '[ "$(rc)" = 1 ]' "no argument refused"

setup nohelper
ANDROID_SERIAL= CROWNLTE_M1D_ADB=$W/adb CROWNLTE_M1D_PS=$W/ps CROWNLTE_M1D_HELPER=$W/missing.ps1 CROWNLTE_M1D_TASKKILL=$W/taskkill bash "$S" "$RUN" > "$PHONE/out" 2>&1
echo $? > "$PHONE/rc"
check '[ "$(rc)" = 1 ] && grep -q "NCM helper .* missing" "$PHONE/out"' "missing helper refused"

echo "modem-m1-dumps-test: case durations (s): $(sort -k2,2nr "$W/times" | head -5 | tr '\n' ' ')(slowest first), total $SECONDS s"
if [ "$fails" = 0 ]; then echo "modem-m1-dumps-test: PASS $checks checks"; else echo "modem-m1-dumps-test: FAIL $fails of $checks"; exit 1; fi

#!/bin/bash
# Host test of modem-m1-dumps.sh (Sol 6.2 R5 S34) against a mocked trial: a
# fake NCM helper (romram-adb.ps1 stand-in) and a fake adb that keeps the
# trial's state in files. No phone, no adb, no PowerShell.
# usage: modem-m1-dumps-test.sh <romram-src> <empty workdir>
# Prints "modem-m1-dumps-test: PASS <n> checks".
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
S=$SRC/modem-m1-dumps.sh
EP='[fe80::1%12]:5555'
checks=0; fails=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; }

# fake helper: prints what $PHONE/helper says, exits with $PHONE/helper_rc
# The fakes use bash builtins only (no cat, sed, seq or cp): under Git Bash
# every process start costs about 0.1 s, and a fake must stay instant.
cat > "$W/ps" <<'EOF'
#!/bin/bash
echo "ps $*" >> "$PHONE/calls.log"
[ -e "$PHONE/helper" ] && while IFS= read -r l; do echo "$l"; done < "$PHONE/helper"
rc=1; [ -e "$PHONE/helper_rc" ] && read -r rc < "$PHONE/helper_rc"
exit "$rc"
EOF
# fake adb. State: online, kernel, uid, root_works, dumps_left (dumps before
# the trial goes away), kernel_after (kernel once dumps_left reaches 0, instead
# of going offline), empty (dumps without records), gapstep, drops (one
# cache_dropped per dump), catrc.
cat > "$W/adb" <<'EOF'
#!/bin/bash
P=$PHONE
echo "$*" >> "$P/calls.log"
if [ "$1" = -s ]; then ser=$2; shift 2; else ser=; fi
case "$1" in
connect|disconnect) echo "$1 $2"; exit 0 ;;
get-state) [ -e "$P/online" ] && { echo device; exit 0; }; echo offline; exit 1 ;;
root) [ -e "$P/root_works" ] && echo 0 > "$P/uid"; echo "restarting adbd as root"; exit 0 ;;
shell)
	[ -e "$P/online" ] || { echo "error: device offline" >&2; exit 1; }
	read -r k < "$P/k" 2>/dev/null || k=0
	up=$((200 + 60 * (k + 1)))
	read -r kern < "$P/kernel"; read -r uid < "$P/uid"
	echo "@m1d uname=$kern uid=$uid up=$up.12"
	case "$2" in
	*"cat /dev/kmsg"*)
		k=$((k + 1)); echo $k > "$P/k"
		if [ ! -e "$P/empty" ]; then
			read -r step < "$P/gapstep" 2>/dev/null || step=90
			d=0; [ -e "$P/drops" ] && { mapfile -t dl < "$P/drops"; d=${dl[k - 1]:-0}; }
			base=$(( (k - 1) * step ))
			for ((j = 0; j < 100; j++)); do
				echo "6,$((base + j)),$(( (up - 60) * 1000000 + j * 600000 )),-;line $j"
			done
			echo "14,$((base + 100)),$(( up * 1000000 )),-;crownlte-diag: alive elapsed_ms=1 deadline_s=600 cache=1 sent=1 cache_dropped=$d kmsg_lost=0 kernel=x"
			c=124; [ -e "$P/catrc" ] && read -r c < "$P/catrc"
			echo "@m1d cat_rc=$c"
		else	# a ring read that returns nothing before the timeout
			echo "@m1d cat_rc=124"
		fi
		read -r left < "$P/dumps_left"
		left=$((left - 1)); echo $left > "$P/dumps_left"
		if [ "$left" -le 0 ]; then
			if [ -e "$P/kernel_after" ]; then read -r ka < "$P/kernel_after"; echo "$ka" > "$P/kernel"; else rm -f "$P/online"; fi
		fi ;;
	*modem_state*) echo "modem_state=ONLINE"; echo " 77: 12 0 mcu_ipc"; [ -e "$P/noend" ] || echo "@m1d end" ;;
	*) ;;
	esac ;;
*) echo "UNEXPECTED $*" >> "$P/calls.log"; exit 1 ;;
esac
EOF
chmod +x "$W/ps" "$W/adb"
touch "$W/helper.ps1"
: > "$W/times"

# setup <name>: a fresh phone and run dir
setup() {
	T=$1
	PHONE=$W/$T; export PHONE
	mkdir -p "$PHONE"; RUN=$PHONE/pack/run-20261119-120000-1; mkdir -p "$RUN"
	: > "$PHONE/calls.log"
	printf '[  1.0s] adapter ...\n[  2.0s] PASS tcp %s answers\n[  3.0s] PASS adb device %s\n' "$EP" "$EP" > "$PHONE/helper"
	echo 0 > "$PHONE/helper_rc"
	echo 6.12.93-crownlte-diag+ > "$PHONE/kernel"; echo 0 > "$PHONE/uid"; echo 3 > "$PHONE/dumps_left"
	touch "$PHONE/online"
}
# go <args>: run the script; TMAX (time limit, default 60 s: every case but
# "timelimit" ends on its own within a few iterations) and TSLEEP (wait between
# dumps, default 0) per case. Each case's duration goes to $W/times.
go() {
	local t0=$SECONDS
	ANDROID_SERIAL=PHONE_SERIAL CROWNLTE_M1D_ADB=$W/adb CROWNLTE_M1D_PS=$W/ps CROWNLTE_M1D_HELPER=$W/helper.ps1 \
	CROWNLTE_M1D_WAIT=5 CROWNLTE_M1D_MAXRUN=${TMAX:-60} CROWNLTE_M1D_SLEEPMAX=${TSLEEP:-0} CROWNLTE_M1D_SLEEPMIN=${TSLEEP:-0} \
		bash "$S" "$@" > "$PHONE/out" 2>&1
	echo $? > "$PHONE/rc"
	echo "$T $((SECONDS - t0))" >> "$W/times"
}
rc() { cat "$PHONE/rc"; }
nshell() { grep -c ' shell ' "$PHONE/calls.log"; }
nk() { grep -c "cmd kmsg-.* records=[1-9][0-9]* seq=" "$RUN/m1-adb/dumps.log" 2>/dev/null; }	# valid dumps
nkf() { ls "$RUN/m1-adb"/kmsg-*.txt 2>/dev/null | wc -l; }
# every adb call except connect/disconnect is pinned to the endpoint
pinned() { ! grep -v '^ps \|^connect \|^disconnect ' "$PHONE/calls.log" | grep -vqF -- "-s $EP "; }
none49() { ! grep -q PHONE_SERIAL "$PHONE/calls.log"; }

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

setup v4ep; printf '[ 3.0s] PASS adb device 169.254.42.1:5555\r\n' > "$PHONE/helper"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ]' "IPv4 NCM endpoint (CRLF output) accepted"

setup k49; echo 4.9.337-crownlte > "$PHONE/kernel"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nk)" = 0 ]' "4.9 kernel at the endpoint: refused, no dump"
check '[ "$(grep -c "cat /dev/kmsg" "$PHONE/calls.log")" = 0 ]' "4.9 kernel: no kmsg read"

setup noroot; echo 2000 > "$PHONE/uid"
go "$RUN"
check '[ "$(rc)" = 1 ] && [ "$(nk)" = 0 ]' "no root: refused"
check 'grep -qF -- "-s $EP root" "$PHONE/calls.log"' "no root: adb root tried on the endpoint"

setup rootok; echo 2000 > "$PHONE/uid"; touch "$PHONE/root_works"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ]' "adb root then dumps"

setup normal
go "$RUN"
check '[ "$(rc)" = 0 ]' "normal: rc 0"
check '[ "$(nk)" = 3 ]' "normal: 3 dumps then disconnect (got $(nk))"
check 'pinned' "normal: every adb call pinned with -s endpoint despite ANDROID_SERIAL"
check 'none49' "normal: 4.9 serial never addressed"
check 'grep -q "stop: trial disconnected" "$RUN/m1-adb/summary.txt"' "normal: stop reason disconnect"
check 'grep -q "five-minute sample: sample-02, uptime 320.12 s, modem_state=ONLINE" "$RUN/m1-adb/summary.txt"' "normal: five-minute sample"
check 'grep -q "coverage gaps (WARN): 0; cache_dropped increases (WARN): 0" "$RUN/m1-adb/summary.txt"' "normal: no WARN"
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

setup drop; printf '0\n0\n4096\n' > "$PHONE/drops"
go "$RUN"
check '[ "$(grep -c "WARN cache_dropped 0 -> 4096" "$RUN/m1-adb/dumps.log")" = 1 ]' "cache_dropped increase warned"
check 'grep -q "cache_dropped increases (WARN): 1" "$RUN/m1-adb/summary.txt"' "cache_dropped increase in summary"

setup drop0; printf '512\n512\n512\n' > "$PHONE/drops"
go "$RUN"
check '[ "$(grep -c "WARN cache_dropped already 512 at the first dump" "$RUN/m1-adb/dumps.log")" = 1 ] && grep -q "increases (WARN): 1" "$RUN/m1-adb/summary.txt"' "cache_dropped > 0 at the first dump warned once"

setup gap; echo 200 > "$PHONE/gapstep"
go "$RUN"
check '[ "$(grep -c "WARN dump coverage gap" "$RUN/m1-adb/dumps.log")" = 2 ]' "coverage gaps warned"
check 'grep -q "seq 101-199 is in no dump" "$RUN/m1-adb/dumps.log"' "coverage gap range"

setup kchange; echo 2 > "$PHONE/dumps_left"; echo 4.9.337-crownlte > "$PHONE/kernel_after"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(grep -c "cmd kmsg-.*INVALID" "$RUN/m1-adb/dumps.log")" = 1 ]' "kernel change: one invalid dump"
check 'grep -q "stop: the endpoint no longer runs the trial kernel" "$RUN/m1-adb/summary.txt"' "kernel change: stops"
check '[ "$(grep -c "cat /dev/kmsg" "$PHONE/calls.log")" = 3 ]' "kernel change: no further dump"

setup empty; touch "$PHONE/empty"; echo 99 > "$PHONE/dumps_left"
go "$RUN"
check '[ "$(rc)" = 2 ]' "no records: rc 2 (got $(rc))"
check 'grep -q "stop: 3 failed iterations in a row" "$RUN/m1-adb/summary.txt"' "no records: stops after 3"

setup catfail; echo 1 > "$PHONE/catrc"; echo 99 > "$PHONE/dumps_left"
go "$RUN"
check '[ "$(rc)" = 2 ] && [ "$(nk)" = 0 ]' "cat failing with records: no valid dump, rc 2"

setup sampletrunc; touch "$PHONE/noend"
go "$RUN"
check '[ "$(rc)" = 0 ] && [ "$(nk)" = 3 ] && grep -q "five-minute sample: none" "$RUN/m1-adb/summary.txt"' "cut-off samples (no end line) are not valid samples"
check '[ "$(grep -c "cmd sample-.* valid=0" "$RUN/m1-adb/dumps.log")" -ge 3 ]' "cut-off samples logged as invalid"

setup timelimit; echo 999 > "$PHONE/dumps_left"
TMAX=3 TSLEEP=1 go "$RUN/"
check '[ "$(rc)" = 0 ] && grep -q "stop: time limit 3s" "$RUN/m1-adb/summary.txt"' "a trial that never disconnects: stops at the time limit (run dir with a trailing slash)"
check '[ "$(nk)" -ge 1 ] && [ "$(nk)" -le 4 ]' "time limit: 1-4 dumps in 3 s with 1 s waits (got $(nk))"

setup baddir
go "$PHONE/pack"
check '[ "$(rc)" = 1 ] && [ "$(nshell)" = 0 ] && [ ! -e "$PHONE/pack/m1-adb" ]' "pack dir (not run-*) refused"
go "$PHONE/nonexistent"
check '[ "$(rc)" = 1 ]' "missing run dir refused"
go
check '[ "$(rc)" = 1 ]' "no argument refused"

setup nohelper
ANDROID_SERIAL= CROWNLTE_M1D_ADB=$W/adb CROWNLTE_M1D_PS=$W/ps CROWNLTE_M1D_HELPER=$W/missing.ps1 bash "$S" "$RUN" > "$PHONE/out" 2>&1
echo $? > "$PHONE/rc"
check '[ "$(rc)" = 1 ] && grep -q "NCM helper .* missing" "$PHONE/out"' "missing helper refused"

echo "modem-m1-dumps-test: case durations (s): $(sort -k2,2nr "$W/times" | head -5 | tr '\n' ' ')(slowest first), total $SECONDS s"
if [ "$fails" = 0 ]; then echo "modem-m1-dumps-test: PASS $checks checks"; else echo "modem-m1-dumps-test: FAIL $fails of $checks"; exit 1; fi

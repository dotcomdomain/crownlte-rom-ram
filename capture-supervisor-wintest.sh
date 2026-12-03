#!/bin/bash
# Real-Windows test of run-trial.sh's capture supervisor (round 18, Sol R12-P B/E): no phone. The
# supervisor functions (cap_start, sup_result, cap_stop, isolate) are taken unchanged from
# run-trial.sh and run with the real powershell.exe, the real capture-launcher.ps1 (pinned digest
# checked), cygpath and taskkill. A test capture script starts a child (ping -t) and a grandchild
# (cmd /c ping -t) and records their Windows pids. Cases: the capture exits by itself; it hangs past
# its deadline; it is stopped early (cap_stop, as on a signal); the main script escalates and exits
# (a second signal): the supervisor stops the capture and then removes the private copies itself.
# Every time the supervisor's record must be complete and every process of the capture must be gone.
# usage: capture-supervisor-wintest.sh <dir with run-trial.sh and capture-launcher.ps1> <empty workdir>
# Prints "capture-supervisor-wintest: PASS <n> checks".
set -u
export MSYS_NO_PATHCONV=1
SRC=$(cd "$1" && pwd); mkdir -p "$2"; T0=$(cd "$2" && pwd)
checks=0; fails=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$C] $2"; fi; }
alive() { tasklist /FI "PID eq $1" /NH 2>/dev/null | tr -d '\r' | grep -q " $1 "; }
gone_all() { local p i x; for i in $(seq 1 50); do p=; for x in "$@"; do [ -n "$x" ] && alive "$x" && p="$p $x"; done; [ -z "$p" ] && return 0; sleep 0.2; done; echo "  still alive:$p"; return 1; }
# the supervisor, exactly as in run-trial.sh
f=$(sed -n '/^rm_capdirs() {$/,/^}$/p;/^# ---- (R18) the capture supervisor/,/^# ---- the exit: cleanup first/p' "$SRC/run-trial.sh")
[ -n "$f" ] && grep -q '^cap_start() {' <<< "$f" && grep -q '^sup_result() {' <<< "$f" || { echo "capture-supervisor-wintest: the supervisor block was not found in run-trial.sh"; exit 2; }
want=$(sed -n 's/^LAUNCHER_SHA=\([0-9a-f]\{64\}\).*/\1/p' "$SRC/run-trial.sh")
[ "$(sha256sum < "$SRC/capture-launcher.ps1" | cut -c1-64)" = "$want" ] || { echo "capture-supervisor-wintest: capture-launcher.ps1 is not the pinned launcher"; exit 2; }
D=$T0; eval "$f"	# (its top-level lines name $D; each case sets its own below)
log() { echo "[$(date +%H:%M:%S)] $*"; }
progress() { :; }
CYG=cygpath; PSH=powershell.exe; TK=taskkill.exe; CAP_MARGIN=15; CAP_GRACE=5
cat > "$T0/cap.ps1" <<'EOF'
param([int]$Seconds = 5, [string]$Out = "")
$c = Start-Process -FilePath ping.exe -ArgumentList '-t', '127.0.0.1' -WindowStyle Hidden -PassThru
$g = Start-Process -FilePath cmd.exe -ArgumentList '/c', 'ping -t 127.0.0.2' -WindowStyle Hidden -PassThru
Start-Sleep -Milliseconds 800
$gc = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($g.Id)" | Select-Object -First 1
[System.IO.File]::WriteAllText("$Out.kids", "$($c.Id) $($g.Id) $($gc.ProcessId)`n")
Write-Output "READY sent at 0.5s"
if ($env:CAP_HANG -eq "1") { Start-Sleep -Seconds 600 } else { Start-Sleep -Seconds 2 }
Write-Output "done bytes=6"
exit 0
EOF
setup() { # <case> <capture-seconds> <hang 0|1>
	C=$1; D=$T0/$C; mkdir -p "$D"; WD=$(cygpath -w "$D"); SECS=$2; export CAP_HANG=$3
	CAPDIR=$D/cap; CTLDIR=$D/ctl; mkdir -p "$CAPDIR" "$CTLDIR"
	CAPX=$CAPDIR/capture-script.ps1; LAUNCHX=$CAPDIR/capture-launcher.ps1
	cp "$T0/cap.ps1" "$CAPX"; cp "$SRC/capture-launcher.ps1" "$LAUNCHX"
	CAPPIDF=$CTLDIR/launcher.pid; CAPSTOPF=$CTLDIR/launcher.stop; SUPF=$D/supervisor.log; : > "$SUPF"
	CAPLOG=$D/capture.log; CAPBIN=$D/serial-ready.bin
}
kids() { local i; for i in $(seq 1 100); do [ -s "$D/serial-ready.bin.kids" ] && break; sleep 0.2; done; read -r K1 K2 K3 < "$D/serial-ready.bin.kids" 2>/dev/null; }
rec() { tr '\n' '|' < "$SUPF"; }
# 1. the capture exits by itself (rc 0): its job closes, every child ends
setup exits 20 0; cap_start; kids; sup_result $((SECONDS + 60))
check '[ "$CAPEXIT" = 0 ] && [ "$CAPTREE" = job-closed ] && [ "$CAPJOB" = job ] && [ -n "$CAPWIN" ]' "no complete record of a capture that exited: $(rec)"
check 'gone_all $CAPWIN $K1 $K2 $K3' "the capture's processes outlived it (launcher $CAPWIN, kids $K1 $K2 $K3)"
# 2. it hangs past its deadline (2 s + 15 s): the stop file ends it and its job
setup deadline 2 1; t0=$SECONDS; cap_start; kids; sup_result $((SECONDS + 60)); d=$((SECONDS - t0))
check '[ -n "$CAPTO" ] && [ "$CAPTO" -ge 17 ] && [ "$CAPTO" -le 19 ] && grep -qx stopped "$SUPF" && ! grep -q "^taskkill" "$SUPF" && [ -z "$CAPSURV" ] && [ $d -le 30 ]' "the deadline stop ($d s): $(rec)"
check 'gone_all $CAPWIN $K1 $K2 $K3' "processes survived the deadline stop (launcher $CAPWIN, kids $K1 $K2 $K3)"
# 3. stopped early, as on a signal (cap_stop): promptly, completely
setup stop 120 1; cap_start; kids; sleep 1; t0=$SECONDS; cap_stop; d=$((SECONDS - t0))
check '[ "$CAPSTOP" = 1 ] && grep -qx stopped "$SUPF" && [ -z "$CAPSURV" ] && [ $d -le 10 ]' "the early stop ($d s): $(rec)"
check 'gone_all $CAPWIN $K1 $K2 $K3' "processes survived the early stop (launcher $CAPWIN, kids $K1 $K2 $K3)"
# 4. an escalation (run-trial.sh's escalate(): the orphan flag, the stop file, a TERM, no waiting):
#    the supervisor ends the capture and removes the private copies (read-only) when it ends
setup orphan 120 1; cap_start; kids; sleep 1; attrib +R "$(cygpath -w "$CAPX")" > /dev/null 2>&1; attrib +R "$(cygpath -w "$LAUNCHX")" > /dev/null 2>&1
: > "$CTLDIR/orphan"; : > "$CAPSTOPF"; kill -TERM "$SUP"; t0=$SECONDS
for i in $(seq 1 100); do kill -0 "$SUP" 2>/dev/null || break; sleep 0.2; done; d=$((SECONDS - t0))
check '! kill -0 "$SUP" 2>/dev/null && [ ! -e "$CAPDIR" ] && [ ! -e "$CTLDIR" ] && [ $d -le 15 ]' "after an escalation the private copies were left ($d s): $(ls -la "$CAPDIR" "$CTLDIR" 2>&1 | tr "
" " " | cut -c1-200)"
check 'gone_all $(cut -d" " -f1 "$SUPF" 2>/dev/null | head -0) $K1 $K2 $K3' "processes survived the escalation stop (kids $K1 $K2 $K3)"
if [ "$fails" = 0 ]; then echo "capture-supervisor-wintest: PASS $checks checks"; else echo "capture-supervisor-wintest: FAIL $fails of $checks"; exit 1; fi

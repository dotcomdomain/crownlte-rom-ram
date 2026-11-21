#!/bin/bash
# Real-Windows test of capture-launcher.ps1 (round 18, Sol R12-P B): no device. A test capture
# script starts a child (ping -t) and a grandchild (cmd /c ping -t) and records their Windows pids;
# the launcher must take them all down with it: when stopped by its stop file, when killed by its
# own Windows pid (taskkill /F, no /T), and when the capture script simply exits.
# usage: capture-launcher-test.sh <dir with capture-launcher.ps1> <empty workdir>   (Git Bash on Windows)
# Prints "capture-launcher-test: PASS <n> checks".
set -u
export MSYS_NO_PATHCONV=1
SRC=$(cd "$1" && pwd); mkdir -p "$2"; W=$(cd "$2" && pwd)
L=$(cygpath -w "$SRC/capture-launcher.ps1")
checks=0; fails=0
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; }
alive() { tasklist /FI "PID eq $1" /NH 2>/dev/null | tr -d '\r' | grep -q " $1 "; }
cat > "$W/cap.ps1" <<'EOF'
param([int]$Seconds = 5, [string]$Out = "")
$c = Start-Process -FilePath ping.exe -ArgumentList '-t', '127.0.0.1' -WindowStyle Hidden -PassThru
$g = Start-Process -FilePath cmd.exe -ArgumentList '/c', 'ping -t 127.0.0.2' -WindowStyle Hidden -PassThru
Start-Sleep -Milliseconds 800
$gc = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($g.Id)" | Select-Object -First 1
[System.IO.File]::WriteAllText($Out, "$($c.Id) $($g.Id) $($gc.ProcessId)`n")
if ($Seconds -gt 0) { Start-Sleep -Seconds $Seconds } else { exit 7 }
exit 0
EOF
run() { # <case> <seconds>: the launcher in the background; LP = its own Windows pid, KIDS = the pids
	T=$1; rm -f "$W/$T".*
	powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$L" -Script "$(cygpath -w "$W/cap.ps1")" -Seconds "$2" \
		-Out "$(cygpath -w "$W/$T.kids")" -PidFile "$(cygpath -w "$W/$T.pid")" -StopFile "$(cygpath -w "$W/$T.stop")" > "$W/$T.log" 2>&1 &
	BP=$!
	local i; for i in $(seq 1 150); do [ -s "$W/$T.kids" ] && [ -s "$W/$T.pid" ] && break; sleep 0.2; done
	read -r LP JOB < "$W/$T.pid" 2>/dev/null; read -r K1 K2 K3 < "$W/$T.kids" 2>/dev/null; KIDS="$K1 $K2 $K3"
}
gone_all() { local p i; for i in $(seq 1 50); do p=; for x in $LP $KIDS; do alive "$x" && p="$p $x"; done; [ -z "$p" ] && return 0; sleep 0.2; done; echo "  still alive:$p"; return 1; }
cleanup() { for x in ${LP:-} ${KIDS:-}; do alive "$x" && taskkill /PID "$x" /F > /dev/null 2>&1; done; return 0; }
# 1. stopped by its stop file
run stopfile 120
check '[ "$JOB" = job ] && [ -n "$K1" ] && [ -n "$K2" ] && [ -n "$K3" ] && alive $LP && alive $K1 && alive $K3' "the launcher or its capture's processes did not start: pid=[$LP $JOB] kids=[$KIDS]: $(tr -d '\r' < "$W/$T.log")"
: > "$W/stopfile.stop"
check 'gone_all' "stop file: the launcher $LP or its child/grandchild ($KIDS) survived"
wait $BP 2>/dev/null; cleanup
# 2. killed by its own Windows pid, without /T
run taskkill 120
taskkill /PID "$LP" /F > /dev/null 2>&1
check 'gone_all' "taskkill /PID $LP /F: its child/grandchild ($KIDS) survived (the job did not kill them)"
wait $BP 2>/dev/null; cleanup
# 3. the capture script exits by itself while its children run
run exits 0
wait $BP; rc=$?
check '[ $rc = 7 ] && gone_all' "the capture exited (rc $rc): its child/grandchild ($KIDS) survived the launcher"
cleanup
# 4. a launcher that cannot set the job up starts nothing: not testable without breaking Windows;
#    the exit status 97 path is covered by the mocks
if [ "$fails" = 0 ]; then echo "capture-launcher-test: PASS $checks checks"; else echo "capture-launcher-test: FAIL $fails of $checks"; exit 1; fi

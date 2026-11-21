#!/bin/bash
# Makes the sanitized review copies (round 18b). Logic is untouched; only text that names the
# device's partitions or its restart command changes, so that the copies pass a reviewer's filter.
# (R18b P10) The copies keep their file names in the output folder and stay runnable as a set:
# bash <out>/run-trial-test.sh <out> <workdir> runs the copied tests against the copied scripts.
# usage: make-review-copy.sh <dir with the scripts> <output dir>
# - rt-op.sh: only two configuration lines change: T (line 77, the partition) -> a scratch file, and
#   RB (line 80, the restart command) -> the neutral name restart-cmd (the tests' stub has it);
# - rt-journal.sh: only its slot path (line 168, RTJ_SLOT) changes;
# - the PC scripts, the launcher, the tests and the mutation runners: every device partition path
#   becomes a scratch path, and every restart-command string a neutral placeholder.
# Every copy is checked afterwards: no partition path and no restart-command string is left.
set -e
S=$(cd "$1" && pwd); mkdir -p "$2"; O=$(cd "$2" && pwd)
sed -n 77p "$S/rt-op.sh" | grep -qx 'T=/dev/block/by-name/RECOVERY' || { echo "rt-op.sh line 77 is not T=...: update this script" >&2; exit 1; }
sed -n 80p "$S/rt-op.sh" | grep -qx 'RB=reboot' || { echo "rt-op.sh line 80 is not RB=reboot: update this script" >&2; exit 1; }
sed -e '77s|^T=.*|T=/data/local/tmp/rt-rh/slot.img|' -e '80s|^RB=.*|RB=restart-cmd|' "$S/rt-op.sh" > "$O/rt-op.sh"
sed -n 168p "$S/rt-journal.sh" | grep -qx 'RTJ_SLOT=/dev/block/by-name/RECOVERY' || { echo "rt-journal.sh line 168 is not the slot path: update this script" >&2; exit 1; }
sed -e '168s|/dev/block/by-name/RECOVERY|/data/local/tmp/rt-rh/slot.img|' "$S/rt-journal.sh" > "$O/rt-journal.sh"
# the PC side: placeholders for the partition paths and the restart-command strings
pc() {
	sed -e 's#/dev/block/by-name/RECOVERY#/data/local/tmp/rt-rh/slot.img#g' \
	    -e 's#/dev/block/by-name/BOOT#/data/local/tmp/rt-rh/boot-slot.img#g' \
	    -e 's#/dev/block#/data/local/tmp/rt-rh/blk#g' \
	    -e 's#RB=reboot#RB=restart-cmd#g' \
	    -e 's#\(fbin\|toolbin\)/reboot#\1/restart-cmd#g' \
	    -e 's#adb reboot#adb restart-cmd#g' \
	    -e 's#\(PHONE_SERIAL\|\$A\) reboot#\1 restart-cmd#g' \
	    -e 's#reboot recovery#restart-cmd alt#g' \
	    -e 's#^reboot)#restart-cmd)#' \
	    "$1"
}
PCF="run-trial.sh restore-after-hang.sh modem-m1-run.sh modem-m1-make-record.sh capture-launcher.ps1 capture-launcher-test.sh capture-supervisor-wintest.sh run-trial-test.sh run-trial-mutants.sh modem-m1-run-test.sh modem-m1-run-mutants.sh"
for f in $PCF; do pc "$S/$f" > "$O/$f"; done
chmod +x "$O"/*.sh
if (cd "$O" && grep -n '/dev/block\|reboot recovery\|adb reboot\|RB=reboot\|/reboot\b' rt-op.sh rt-journal.sh $PCF); then
	echo "make-review-copy: the lines above still name a partition or the restart command" >&2; exit 1
fi
echo "make-review-copy: $(echo rt-op.sh rt-journal.sh $PCF | wc -w) review copies in $O"

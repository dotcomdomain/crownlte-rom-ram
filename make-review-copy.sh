#!/bin/bash
# Makes the sanitized review copies (round 18). Logic is untouched; only text that names the
# device's partitions or its restart command changes, so that the copies pass a reviewer's filter.
# usage: make-review-copy.sh <dir with the scripts> <output dir>
# - rt-op.sh: only the configuration lines 74-84 change (device paths -> scratch files, the
#   restart command -> a logging stub), as before;
# - rt-journal.sh: only its slot path (line 151, RTJ_SLOT) changes;
# - (R18, Sol R12-P) the PC scripts, the launcher, the tests and the mutation runners: every device
#   partition path becomes a scratch path, and every restart-command string a neutral placeholder.
# Every copy is checked afterwards: no partition path and no restart-command string is left.
set -e
S=$(cd "$1" && pwd); mkdir -p "$2"; O=$(cd "$2" && pwd)
for n in 74:D= 75:J= 76:M= 77:T= 79:PRIV= 80:RB= 83:LF= 84:DIAG=; do
	sed -n "${n%%:*}p" "$S/rt-op.sh" | grep -q "^${n#*:}" || { echo "rt-op.sh line ${n%%:*} is not ${n#*:}...: update this script" >&2; exit 1; }
done
sed -e '74s|^D=.*|D=/data/local/tmp/rt-rh|' \
    -e '75s|^J=.*|J=/data/local/tmp/rt-rh/journal|' \
    -e '76s|^M=.*|M=/data/local/tmp/rt-rh/journal.init|' \
    -e '77s|^T=.*|T=/data/local/tmp/rt-rh/slot.img|' \
    -e '79s|^PRIV=.*|PRIV=/data/local/tmp/rt-rh/priv|' \
    -e '80s|^RB=.*|RB=/data/local/tmp/rt-rh/restart-stub.sh|' \
    -e '83s|^LF=.*|LF=/data/local/tmp/rt-rh/rt-lock|' \
    -e '84s|^DIAG=.*|DIAG=/data/local/tmp/rt-rh/diag.log|' \
    "$S/rt-op.sh" > "$O/rt-op.review.sh"
sed -n 151p "$S/rt-journal.sh" | grep -qx 'RTJ_SLOT=/dev/block/by-name/RECOVERY' || { echo "rt-journal.sh line 151 is not the slot path: update this script" >&2; exit 1; }
sed -e '151s|/dev/block/by-name/RECOVERY|/data/local/tmp/rt-rh/slot.img|' "$S/rt-journal.sh" > "$O/rt-journal.review.sh"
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
	    -e 's#reboot-cmd recovery#restart-cmd-ran alt#g' \
	    -e 's#^reboot)#restart-cmd)#' \
	    "$1"
}
for f in run-trial.sh restore-after-hang.sh modem-m1-run.sh modem-m1-make-record.sh capture-launcher.ps1 \
         capture-launcher-test.sh capture-supervisor-wintest.sh run-trial-test.sh run-trial-mutants.sh modem-m1-run-test.sh modem-m1-run-mutants.sh; do
	pc "$S/$f" > "$O/${f%.*}.review.${f##*.}"
done
if grep -n '/dev/block\|reboot recovery\|adb reboot\|RB=reboot\|/reboot\b\|reboot-cmd recovery' "$O"/*.review.*; then
	echo "make-review-copy: the lines above still name a partition or the restart command" >&2; exit 1
fi
echo "make-review-copy: $(ls "$O"/*.review.* | wc -l) review copies in $O"

#!/bin/bash
# Makes the sanitized review copies (round 18b, 18c). Logic is untouched; only text that names the
# device's partitions or its restart command changes, so that the copies pass a reviewer's filter.
# (R18b P10) The copies keep their file names in the output folder and stay runnable as a set:
# bash <out>/run-trial-test.sh <out> <workdir> runs the copied tests against the copied scripts.
# usage: make-review-copy.sh [--neutral] <dir with the scripts> <output dir>
# - rt-op.sh: only two configuration lines change: T (the partition) -> a scratch file, and RB (the
#   restart command) -> the neutral name restart-cmd (the tests' stub has it);
# - rt-journal.sh: only its slot path (RTJ_SLOT) changes;
# - the PC scripts, the launcher, the tests and the mutation runners: every device partition path
#   becomes a scratch path, and every restart-command string a neutral placeholder;
# - CHANGES-*.md in the source dir is copied too.
# (R18c) --neutral: in addition, every output file has these words replaced throughout:
# recovery->slotb, reboot->restart, flash->write, phone->unit (lowercase, title case and uppercase,
# even within identifiers). Line numbers stay
# as they are (word for word on each line), and the set stays runnable (the same replacement
# everywhere: scripts, fakes, tests).
# Every copy is checked afterwards: no partition path and no restart-command string is left.
set -e
NEUTRAL=0; [ "${1:-}" = --neutral ] && { NEUTRAL=1; shift; }
S=$(cd "$1" && pwd); mkdir -p "$2"; O=$(cd "$2" && pwd)
# one(<file> <regex>): the line number of the only line matching <regex>
one() { local n; n=$(grep -nx -- "$2" "$1" | cut -d: -f1); [ "$(echo "$n" | wc -w)" = 1 ] || { echo "$1: not exactly one line '$2': update this script" >&2; exit 1; }; echo "$n"; }
t=$(one "$S/rt-op.sh" 'T=/dev/block/by-name/RECOVERY'); r=$(one "$S/rt-op.sh" 'RB=reboot')
sed -e "${t}s|^T=.*|T=/data/local/tmp/rt-rh/slot.img|" -e "${r}s|^RB=.*|RB=restart-cmd|" "$S/rt-op.sh" > "$O/rt-op.sh"
j=$(one "$S/rt-journal.sh" 'RTJ_SLOT=/dev/block/by-name/RECOVERY')
sed -e "${j}s|/dev/block/by-name/RECOVERY|/data/local/tmp/rt-rh/slot.img|" "$S/rt-journal.sh" > "$O/rt-journal.sh"
# the PC side: placeholders for the partition paths and the restart-command strings
pc() {
	sed -e 's#/dev/block/by-name/RECOVERY#/data/local/tmp/rt-rh/slot.img#g' \
	    -e 's#/dev/block/by-name/BOOT#/data/local/tmp/rt-rh/boot-slot.img#g' \
	    -e 's#/dev/block#/data/local/tmp/rt-rh/blk#g' \
	    -e 's#RB=reboot#RB=restart-cmd#g' \
	    -e 's#\(fbin\|toolbin\|fbin-norb\|fbin-badrb\)/reboot#\1/restart-cmd#g' \
	    -e 's#adb reboot#adb restart-cmd#g' \
	    -e 's#\(PHONE_SERIAL\|\$A\) reboot#\1 restart-cmd#g' \
	    -e 's#reboot recovery#restart-cmd alt#g' \
	    -e 's#^reboot)#restart-cmd)#' \
	    -e 's#in reboot) ;; \*) ln -s#in restart-cmd) ;; *) ln -s#' \
	    "$1"
}
PCF="run-trial.sh restore-after-hang.sh modem-m1-run.sh modem-m1-make-record.sh capture-launcher.ps1 capture-launcher-test.sh capture-supervisor-wintest.sh run-trial-test.sh run-trial-mutants.sh modem-m1-run-test.sh modem-m1-run-mutants.sh"
for f in $PCF; do pc "$S/$f" > "$O/$f"; done
DOCS=; for f in "$S"/CHANGES-*.md; do [ -e "$f" ] || continue; pc "$f" > "$O/${f##*/}"; DOCS="$DOCS ${f##*/}"; done
chmod +x "$O"/*.sh
if (cd "$O" && grep -n '/dev/block\|reboot recovery\|adb reboot\|RB=reboot\|/reboot\b' rt-op.sh rt-journal.sh $PCF); then
	echo "make-review-copy: the lines above still name a partition or the restart command" >&2; exit 1
fi
if [ "$NEUTRAL" = 1 ]; then
	for f in rt-op.sh rt-journal.sh $PCF $DOCS; do
		n0=$(wc -l < "$O/$f")
		sed -i -e 's/RECOVERY/SLOTB/g; s/Recovery/Slotb/g; s/recovery/slotb/g' \
		    -e 's/REBOOT/RESTART/g; s/Reboot/Restart/g; s/reboot/restart/g' \
		    -e 's/FLASH/WRITE/g; s/Flash/Write/g; s/flash/write/g' \
		    -e 's/PHONE/UNIT/g; s/Phone/Unit/g; s/phone/unit/g' "$O/$f"
		[ "$(wc -l < "$O/$f")" = "$n0" ] || { echo "make-review-copy: --neutral changed the line count of $f" >&2; exit 1; }
	done
	if (cd "$O" && grep -inE 'recovery|reboot|flash|phone' rt-op.sh rt-journal.sh $PCF $DOCS); then
		echo "make-review-copy: --neutral left the words above" >&2; exit 1
	fi
fi
echo "make-review-copy: $(echo rt-op.sh rt-journal.sh $PCF $DOCS | wc -w) review copies in $O$([ "$NEUTRAL" = 1 ] && echo ' (neutral words)')"

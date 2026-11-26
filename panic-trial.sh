#!/bin/bash
# panic-trial.sh <trial dir>: the in-trial half of one panic-restart run (design r8 A8.4, A3.5,
# A9.3). Started like modem-m1-dumps.sh: when run-trial.sh --panic-step <S> prints
# "capture <n>s + reboot recovery" (it wrote <trial dir>/panic/run.txt before the dispatch), in a
# second window: bash panic-trial.sh <trial dir>. It talks only to the trial's own adb over NCM.
#
# 1. Once per run and per trial boot: refused if <trial dir>/panic/trial/ exists (a second start)
#    or if the pack's ledger file already holds a binding line (a second trial boot, A10.4: no write,
#    not even the arm write). No retry anywhere: each write is sent at most once.
# 2. Transport: the NCM helper romram-adb.ps1 without -Root (as modem-m1-dumps.sh), then only
#    `adb -s <that endpoint>`; the endpoint must be [fe80::1%<if>]:5555 or 169.254.42.1:5555, never
#    the 4.9 phone's USB serial. Identity before root: the /chosen nonce is the reserved one, uname
#    6.12.*, the boot id recorded; then `adb root` only if the shell is not root, and the same boot
#    id, nonce and uid 0 again.
# 3. Binding (A8.4, read once per trial boot, before any write; any mismatch: no write, the run is
#    INCONCLUSIVE): the /chosen nonce; /proc/version equals the manifest's kernel_banner; dmesg has
#    "panic-test: pack <nonce>" and exactly one setup-outcome line, the mode-appropriate one
#    ("standby token T" for panic_reset on, "not ready: no gate token T" for off), T recorded; the
#    A9.3 in-trial checks (/proc/partitions only the UFS LUNs, no usb-storage/uas interface, no
#    block device mounted read-write; RTC wakealarm and battery status recorded). (fix1) A read of
#    /proc/partitions or /proc/mounts that fails, or a USB driver enumeration that fails or does
#    not finish, is a binding failure, never a clean result. Then the ledger
#    gets "<UTC> binding <boot_id> <token> <kernel_release>"; a failed append: no write.
# 4. Writes, the step's plan only (A10.2, A8.4): each preceded by an "intent" ledger line (a failed
#    append: no write) and followed by an "outcome" line; each one device-side command with its own
#    boot_id check, its whole output and stderr kept with the PC UTC (T_arm, T_write):
#      P0a, P0b: the arm command.   P0x: no write; the press time is taken from <trial dir>/press.flag
#      P8: the arm command; only after "refused" errno 19 "not set up" (kernel line and shell
#          text): "<nonce> p1".
#      N1: armed -> "<nonce> px"; only after its errno 22 with the kernel reason "malformed" (and
#          the matching shell text) -> "<nonce> p1".
#      N2: armed -> "<16 other hex> p1".   P1: armed -> "<nonce> p1".   P4: armed -> "<nonce> p4".
#    An arm outcome other than the planned one ends all writes for the boot ("unknown" is live
#    exposure: recorded, no fire write, no retry).
# 5. Facts for panic-score.pl go to <trial dir>/panic/trial-facts.txt; files to panic/trial/.
#    Nothing of dmesg is printed. INT/TERM: no new write after it; the running call ends within its
#    bound; exit 130/143.
# PANIC_TRIAL_ADB, _PS, _CYGPATH, _HELPER, _WAIT, _CALLT exist for the host test; leave them unset.
set -u
export MSYS_NO_PATHCONV=1
unset ANDROID_SERIAL
A=${PANIC_TRIAL_ADB:-/c/Users/Patrick/tools/platform-tools/adb.exe}
PSH=${PANIC_TRIAL_PS:-powershell.exe}
CYG=${PANIC_TRIAL_CYGPATH:-cygpath}
HELPER=${PANIC_TRIAL_HELPER:-/c/Users/Patrick/tools/trial-romram-20261104/romram-adb.ps1}
WAIT=${PANIC_TRIAL_WAIT:-300}
CT=${PANIC_TRIAL_CALLT:-90}	# one device command (the arm command reads BOOT and RECOVERY in full)
QT=20; KA=5
USB49=PHONE_SERIAL
NCM_RE='^(\[fe80::1%[0-9]+\]|169\.254\.42\.1):5555$'
TOOLS=$(cd "$(dirname "$0")" && pwd)
D=${1:-}; P=$D/panic; O=$P/trial; TF=$P/trial-facts.txt
log() { local l; l="[$(date +%H:%M:%S)] $*"; echo "$l"; [ -d "$O" ] && echo "$l" >> "$O/trial.log"; return 0; }
[ -n "$D" ] && [ -f "$P/run.txt" ] || { log "refused: usage: panic-trial.sh <trial dir> (with panic/run.txt from run-trial.sh --panic-step)"; exit 1; }
[ -f "$TOOLS/panic-lib.sh" ] || { log "refused: panic-lib.sh missing in $TOOLS"; exit 1; }
PT_PSH=$PSH; PT_CYG=$CYG; PT_TOOLS=$TOOLS
. "$TOOLS/panic-lib.sh"
declare -A R
while IFS= read -r l; do l=${l%$'\r'}; [[ $l =~ ^([a-z_0-9]+)= ]] && R[${BASH_REMATCH[1]}]=${l#*=}; done < "$P/run.txt"
STEP=${R[step]:-}; NONCE=${R[nonce]:-}; RESET=${R[reset]:-}; RECSHA=${R[recovery]:-}; DAILY=${R[daily]:-}
BANNER=${R[banner]:-}; RELEASE=${R[release]:-}; PT_LEDGER=${R[ledger]:-$PT_LEDGER}
pt_is_step "$STEP" && [[ $NONCE =~ $PT_HEX16 ]] && [[ $RECSHA =~ $PT_HEX64 ]] && [[ $DAILY =~ $PT_HEX64 ]] &&
	{ [ "$RESET" = on ] || [ "$RESET" = off ]; } && [ -n "$BANNER" ] && [ -n "$RELEASE" ] ||
	{ log "refused: $P/run.txt is incomplete"; exit 1; }
mkdir "$O" 2>/dev/null || { log "refused: $O exists: panic-trial.sh already ran for this run (no second start, no write)"; exit 1; }
fact() { pt_fact "$TF" "$1" "$2"; }
STOP=
trap 'STOP=INT; log "interrupted (INT): no new write"' INT
trap 'STOP=TERM; log "interrupted (TERM): no new write"' TERM
E=
bye() { # $1 exit status: disconnect only this script's endpoint
	if [ -n "$E" ] && [[ $E =~ $NCM_RE ]]; then timeout -k "$KA" "$QT" "$A" disconnect "$E" > "$O/adb-disconnect.txt" 2>&1; fi
	fact done 1
	case $STOP in INT) exit 130 ;; TERM) exit 143 ;; esac
	exit "$1"
}
LEDF=$PT_LEDGER/$NONCE
[ -f "$LEDF" ] || { fact binding "refused:no-reservation"; log "refused: the pack's nonce $NONCE has no reservation in $PT_LEDGER: no write"; bye 1; }
if grep -q '^[^ ]* binding ' "$LEDF"; then
	fact binding "refused:second-boot"
	log "refused: the ledger already binds a trial boot for nonce $NONCE (a second trial boot or a second start: A10.4, no write)"
	bye 1
fi

# ---- 2. the transport, identity before root ----------------------------------------------------------
log "step $STEP, nonce $NONCE: waiting up to ${WAIT}s for the trial's adb over NCM (romram-adb.ps1, no root)"
timeout -k "$KA" $((WAIT + 120)) "$PSH" -NoProfile -ExecutionPolicy Bypass -File "$("$CYG" -w "$HELPER")" -TimeoutSec "$WAIT" -CallTimeoutSec 30 > "$O/connect.log" 2>&1
hrc=$?
while IFS= read -r l || [ -n "$l" ]; do l=${l%$'\r'}; [[ $l == *"PASS adb device "* ]] && E=${l##*PASS adb device }; done < "$O/connect.log"
if [ "$hrc" != 0 ] || [ "$E" = "$USB49" ] || ! [[ $E =~ $NCM_RE ]]; then
	log "refused: no trial adb over NCM (helper rc=$hrc, endpoint '$E')"; E=; fact binding "fail:no-transport"; bye 1
fi
ash() { timeout -k "$KA" "$1" "$A" -s "$E" shell -T "$2"; }	# one bounded device command
IDC="printf '@pi boot=%s\n' \"\$(cat $PT_ROOT/proc/sys/kernel/random/boot_id)\"; printf '@pi uname=%s\n' \"\$(uname -r)\"; printf '@pi uid=%s\n' \"\$(id -u)\"; printf '@pi nonce=%s\n' \"\$(tr -d '\\000' < $PT_ROOT/proc/device-tree/chosen/crownlte,panic-test-nonce 2>/dev/null)\""
ident() { # -> IB IK IU IN
	IB=; IK=; IU=; IN=
	ash "$QT" "$IDC" > "$O/id.txt" 2> "$O/id.err" || return 1
	while IFS= read -r l; do l=${l%$'\r'}
		case "$l" in "@pi boot="*) IB=${l#@pi boot=} ;; "@pi uname="*) IK=${l#@pi uname=} ;; "@pi uid="*) IU=${l#@pi uid=} ;; "@pi nonce="*) IN=${l#@pi nonce=} ;; esac
	done < "$O/id.txt"
	[[ $IB =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] && [[ $IU =~ ^[0-9]+$ ]]
}
ident || { log "refused: no identity from $E"; fact binding "fail:identity"; bye 1; }
[ "$IN" = "$NONCE" ] || { log "refused: $E carries nonce '$IN', not the reserved $NONCE"; fact binding "fail:nonce"; bye 1; }
[[ $IK == 6.12.* ]] || { log "refused: $E runs kernel $IK, not the 6.12 trial"; fact binding "fail:kernel"; bye 1; }
B=$IB
if [ "$IU" != 0 ]; then
	log "identified: nonce $NONCE, kernel $IK, boot $B, uid $IU: adb root on $E"
	timeout -k "$KA" "$QT" "$A" -s "$E" root >> "$O/trial.log" 2>&1
	sleep 4; timeout -k "$KA" "$QT" "$A" connect "$E" >> "$O/trial.log" 2>&1; sleep 2
	ident && [ "$IB" = "$B" ] && [ "$IN" = "$NONCE" ] && [ "$IU" = 0 ] ||
		{ log "refused: after adb root $E is not the same trial boot with a root shell"; fact binding "fail:root"; bye 1; }
fi
fact trial_boot "$B"

# ---- 3. the binding ------------------------------------------------------------------------------------
BC="printf '@pb boot %s\n' \"\$(cat $PT_ROOT/proc/sys/kernel/random/boot_id)\"; printf '@pb uid %s\n' \"\$(id -u)\"; printf '@pb nonce %s\n' \"\$(tr -d '\\000' < $PT_ROOT/proc/device-tree/chosen/crownlte,panic-test-nonce)\"; printf '@pb version %s\n' \"\$(cat $PT_ROOT/proc/version)\"; echo '@pb partitions'; cat $PT_ROOT/proc/partitions || echo '@pbfail partitions'; echo '@pb usb'; $(pt_usb_sh); echo '@pb mounts'; cat $PT_ROOT/proc/mounts || echo '@pbfail mounts'; printf '@pb wakealarm %s\n' \"\$(cat $PT_ROOT/sys/class/rtc/rtc0/wakealarm 2>/dev/null)\"; echo '@pb battery'; for p in $PT_ROOT/sys/class/power_supply/*; do printf '%s %s\n' \"\${p##*/}\" \"\$(cat \$p/status 2>/dev/null)\"; done; echo '@pb dmesg'; dmesg; echo '@pb end'"
ash "$CT" "$BC" > "$O/binding.out" 2> "$O/binding.err"; brc=$?
sec=; bboot=; buid=; bnonce=; bver=; bend=0
: > "$O/b-partitions.txt"; : > "$O/b-usb.txt"; : > "$O/b-mounts.txt"; : > "$O/b-dmesg.txt"; : > "$O/b-battery.txt"
while IFS= read -r l; do l=${l%$'\r'}
	case "$l" in
	"@pb boot "*) bboot=${l#@pb boot }; continue ;; "@pb uid "*) buid=${l#@pb uid }; continue ;;
	"@pb nonce "*) bnonce=${l#@pb nonce }; continue ;; "@pb version "*) bver=${l#@pb version }; continue ;;
	"@pb wakealarm "*) fact wakealarm "${l#@pb wakealarm }"; continue ;;
	"@pb partitions"|"@pb usb"|"@pb mounts"|"@pb battery"|"@pb dmesg") sec=${l#@pb }; continue ;;
	"@pb end") bend=1; sec=; continue ;;
	esac
	[ -n "$sec" ] && printf '%s\n' "$l" >> "$O/b-$sec.txt"
done < "$O/binding.out"
# E1 facts (the binding dmesg is E1's adb part): kept even when the binding fails
grep -q "panic-test: pack $NONCE\$" "$O/b-dmesg.txt" && fact e1_pack 1 || fact e1_pack 0
grep -q 'Kernel panic' "$O/b-dmesg.txt" && fact e1_panic 1 || fact e1_panic 0
nset=$(grep -cE 'trial panic reset: (standby|not ready: .*) token [0-9a-f]{16}$' "$O/b-dmesg.txt")
SL=; TOK=
if [ "$nset" = 1 ]; then
	SL=$(grep -E 'trial panic reset: (standby|not ready: .*) token [0-9a-f]{16}$' "$O/b-dmesg.txt"); SL=${SL##*trial panic reset: }
	TOK=${SL##* token }; fact e1_setup "$SL"; fact token "$TOK"
fi
if [ "$RESET" = on ]; then SETUP=standby; else SETUP="not ready: no gate"; fi
bwhy=
if [ "$brc" != 0 ] || [ "$bend" != 1 ]; then bwhy="the binding command did not complete (rc $brc)"
elif [ "$bboot" != "$B" ]; then bwhy="boot id $bboot is not the identified $B"
elif [ "$buid" != 0 ]; then bwhy="not a root shell (uid $buid)"
elif [ "$bnonce" != "$NONCE" ]; then bwhy="nonce '$bnonce' is not $NONCE"
elif [ "$bver" != "$BANNER" ]; then bwhy="/proc/version is not the manifest's kernel_banner"
elif ! grep -q "panic-test: pack $NONCE\$" "$O/b-dmesg.txt"; then bwhy="dmesg has no 'panic-test: pack $NONCE'"
elif [ "$nset" != 1 ]; then bwhy="dmesg has $nset setup-outcome lines, not exactly one"
elif grep -q '^@pbfail ' "$O/binding.out"; then bwhy="A9.3: $(grep -m1 '^@pbfail ' "$O/binding.out" | cut -d' ' -f2 | tr -cd 'a-z') could not be read"
elif [ "$SL" != "$SETUP token $TOK" ]; then bwhy="the setup line is '${SL% token *}', not '$SETUP' (panic_reset $RESET)"
elif ! pt_partitions_ok "$O/b-partitions.txt"; then bwhy="A9.3: $PT_WHY"
elif ! pt_usb_ok "$O/b-usb.txt"; then bwhy="A9.3: $PT_WHY"
elif ! pt_mounts_ok "$O/b-mounts.txt"; then bwhy="A9.3: $PT_WHY"
fi
fact battery "$(tr '\n' ' ' < "$O/b-battery.txt")"
if [ -n "$bwhy" ]; then log "BINDING FAILED: $bwhy: no write (INCONCLUSIVE)"; fact binding "fail:$bwhy"; bye 1; fi
pt_ledger "$NONCE" "binding $B $TOK $RELEASE" || { log "BINDING FAILED: the ledger binding line could not be written ($PT_WHY): no write"; fact binding "fail:ledger"; bye 1; }
fact binding ok
log "binding passed: boot $B, token $TOK, setup '${SL% token *}'"

# ---- 4. the writes ------------------------------------------------------------------------------------
now() { date -u +%s; }
# do_arm: the A3.5 command; PT_OUT etc. from pt_classify_arm
do_arm() {
	PT_OUT=none
	[ -z "$STOP" ] || { log "no arm command: interrupted"; fact arm none; return 1; }
	pt_ledger "$NONCE" "intent arm $B" || { log "no arm command: the ledger intent line could not be written ($PT_WHY)"; fact arm none; return 1; }
	fact t_arm "$(now)"
	log "arm command (T_arm $(date -u +%H:%M:%SZ))"
	ash "$CT" "$(pt_arm_script "$B" "$SETUP" "$TOK" "$DAILY" "$RECSHA")" > "$O/arm.out" 2> "$O/arm.err"; local rc=$?
	pt_classify_arm "$O/arm.out" "$O/arm.err" "$TOK"
	fact arm "$PT_OUT"; fact arm_errno "${PT_ERRNO:-}"; fact arm_why "${PT_WHYK:-}"; fact arm_code "${PT_CODE:-}"; fact arm_rc "$rc"
	pt_ledger "$NONCE" "outcome arm $PT_OUT${PT_ERRNO:+ errno $PT_ERRNO}${PT_CODE:+ exit $PT_CODE}" || log "WARNING: the ledger outcome line could not be written ($PT_WHY)"
	log "arm outcome: $PT_OUT${PT_ERRNO:+ errno $PT_ERRNO ($PT_WHYK)}${PT_CODE:+ exit $PT_CODE} (adb rc $rc)"
	[ "$PT_OUT" = unknown ] && log "ARM OUTCOME UNKNOWN: live exposure; no fire write, no retry, no second arm command"
	return 0
}
# do_fire <n> <payload>: one write
do_fire() {
	PT_OUT=none
	[ -z "$STOP" ] || { log "no write $1: interrupted"; return 1; }
	pt_ledger "$NONCE" "intent fire$1 $B ${2// /_}" || { log "no write $1: the ledger intent line could not be written ($PT_WHY)"; return 1; }
	fact "fire${1}_payload" "$2"; fact "t_write$1" "$(now)"
	log "write $1 (T_write $(date -u +%H:%M:%SZ))"
	ash "$CT" "$(pt_fire_script "$B" "$2")" > "$O/fire$1.out" 2> "$O/fire$1.err"; local rc=$?
	pt_classify_fire "$O/fire$1.out" "$O/fire$1.err"
	fact "fire$1" "$PT_OUT"; fact "fire${1}_errno" "${PT_ERRNO:-}"; fact "fire${1}_why" "${PT_WHYK:-}"; fact "fire${1}_rc" "$rc"
	pt_ledger "$NONCE" "outcome fire$1 $PT_OUT${PT_ERRNO:+ errno $PT_ERRNO}" || log "WARNING: the ledger outcome line could not be written ($PT_WHY)"
	log "write $1 outcome: $PT_OUT${PT_ERRNO:+ errno $PT_ERRNO ($PT_WHYK)} (adb rc $rc)"
	return 0
}
case "$STEP" in
P0a|P0b) do_arm ;;
P0x)
	# (fix3, item 4) the owner's A0 acceptance run-sheet rule, in the words the owner accepted
	log "P0x: binding passed. Give the owner the go now: \"hold Power + Volume Down; release as soon as the screen goes black\". At the press, create $D/press.flag (touch it)"
	# T_disp as run-trial.sh recorded it (read again: it is written just before the dispatch)
	td=; while IFS= read -r l; do l=${l%$'\r'}; [[ $l == t_disp=* ]] && td=${l#t_disp=}; done < "$P/run.txt"
	dl=$(( $(now) + WAIT ))
	[[ $td =~ ^[0-9]+$ ]] && dl=$((td + 360))
	while [ -z "$STOP" ] && [ "$(now)" -le "$dl" ]; do
		[ -e "$D/press.flag" ] && { fact t_press "$(now)"; log "press recorded (T_press $(date -u +%H:%M:%SZ))"; break; }
		sleep 1
	done
	[ -e "$D/press.flag" ] || log "no press recorded by T_disp + 6 min (A10.3 row 7a)" ;;
P8)
	do_arm
	if [ "$PT_OUT" = refused ] && [ "$PT_ERRNO" = 19 ] && [ "$PT_WHYK" = "not set up" ]; then do_fire 1 "$NONCE p1"
	else log "P8: the arm outcome is not the confirmed refusal errno 19 'not set up': no fire write"; fi ;;
N1)
	do_arm
	if [ "$PT_OUT" = armed ]; then
		do_fire 1 "$NONCE px"
		if [ "$PT_OUT" = errno ] && [ "$PT_ERRNO" = 22 ] && [ "$PT_WHYK" = malformed ]; then do_fire 2 "$NONCE p1"
		else log "N1: the first write did not return errno 22 'malformed': no second write"; fi
	fi ;;
N2) do_arm; [ "$PT_OUT" = armed ] && do_fire 1 "$(pt_other_nonce "$NONCE") p1" ;;
P1) do_arm; [ "$PT_OUT" = armed ] && do_fire 1 "$NONCE p1" ;;
P4) do_arm; [ "$PT_OUT" = armed ] && do_fire 1 "$NONCE p4" ;;
esac
log "done: facts in $TF"
bye 0

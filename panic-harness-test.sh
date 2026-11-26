#!/bin/bash
# Host test of the panic-restart harness parts that need no 4.9 phone mock (design r8): panic-e7.pl
# (E7 W1-W5, classes, two-pass, baseline, handoff passes), panic-score.pl (every A10.3 row and the
# A10.2 items of every step), panic-lib.sh (manifest, allowlist and tars, the gekko check through a
# fake ssh, the ledger through a fake powershell, classifiers, A9.3 parsers), the device-side arm
# and fire commands run for real by a shell on a fake device tree, and panic-trial.sh end to end
# against a fake trial adb. Fixtures are synthetic (no device data). (fix1) Also: the series gate and
# the verdict record, the odin-ui.ps1 pin comparison, the fail-closed USB/mounts/partitions reads,
# whole-pass E7 classes, and the scorer's findings 2, 3, 8-11 (the fix1-* blocks). (fix2) The P0a
# baseline only from the gate's record, the final pair on the return's boot, row 1a without a whole
# E2, the RTC alarm time, t_unseen, and the USB enumeration on a fake sysfs (the fix2-* blocks).
# usage: panic-harness-test.sh <dir with the scripts> <empty workdir>   (RT_STOP_AT_FAIL=1: stop at
# the first failing check). Prints "panic-harness-test: PASS <n> checks".
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
checks=0; fails=0; T=
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; [ -n "${RT_STOP_AT_FAIL:-}" ] && exit 1; fi; return 0; }
E7=$SRC/panic-e7.pl; SC=$SRC/panic-score.pl
N=0123456789abcdef; TOK=fedcba9876543210; ID=rtt_20261125_1_1_42
DAILYX=$(printf 'd%.0s' {1..64})	# (fix1) the run's daily_boot_sha256 (run.txt), for the closure record
log() { :; }

# ---- E7 fixtures ------------------------------------------------------------------------------------
kl() { printf '<6>[ %4d.%06d]  [1:    kworker/1:1:  99] %s\n' "$1" 123456 "$2"; }
marker() { printf '<13>[  500.123456]  [2:           sh: 4321] rt-boundary %s\n' "${1:-$ID}"; }
sb() { printf '[0:       %s] %s\r\n' "$1" "$2"; }
pass_entry() { sb 0.010 "check_reset_reason: RamBase: 0 / INF2: 12345678 / INF3: 12345674 / RST: 20000000"; sb 0.011 "update_rcnt: ${RC:-no reset for update rstcnt}"
	sb 0.012 "PMIC_PWRONSRC	= 0x02 ACOKB"; sb 0.020 "s5p_check_reboot_mode: INFORM3 = 12345674 ... setting REBOOT_MODE to 4"
	sb 0.030 "s5p_check_upload: RamBase: 0 / INF2: 12345678 / INF3: 0 / RST: 20000000"; sb 0.100 "mach_board_main: recovery set!(0x12345)"
	printf 'a continuation line\r\n\r\n'; sb 1.200 "check_rcnt: CURRENT: ${C:-42}"; sb 1.300 "BOOTING TIME : 1300"; }
pass_mrst() { sb 0.009 "check_reset_reason: RamBase: 0 / INF2: 0 / INF3: 0 / RST: 10000"; sb 0.011 "update_rcnt: no reset for update rstcnt"
	sb 0.012 "PMIC_PWRONSRC	= 0x08 MRST"; sb 0.020 "s5p_check_reboot_mode: INFORM3 = 0 ... skip"; sb 0.100 "mach_board_main: recovery set!(0x12345)"
	sb "1. 23" "check_rcnt: CURRENT: ${C:-42}"; sb "1. 99" "BOOTING TIME : 1099"; }
pass_normal() { sb 0.008 "check_reset_reason: RamBase: 0 / INF2: 12345678 / INF3: 12345670 / RST: 20000000"; sb 0.011 "update_rcnt: no reset for update rstcnt"
	sb 0.012 "PMIC_PWRONSRC	= 0x08 MRST"; sb 0.020 "s5p_check_reboot_mode: INFORM3 = 12345670 ... setting REBOOT_MODE to 0"
	sb 1.200 "check_rcnt: CURRENT: ${C2:-${C:-42}}"; [ -n "${NOEND:-}" ] || sb 1.300 "BOOTING TIME : 1300"; }
pass_handoff() { sb 0.008 "check_reset_reason: RamBase: 0 / INF2: 0 / INF3: 12345670 / RST: 20000000"; sb 0.011 "update_rcnt: no reset for update rstcnt"
	sb 0.012 "PMIC_PWRONSRC	= 0x02 ACOKB"; sb 0.020 "s5p_check_reboot_mode: INFORM3 = 12345670 ... setting REBOOT_MODE to 0"
	sb 1.200 "check_rcnt: CURRENT: 42"; sb 1.300 "BOOTING TIME : 1300"; }
old_ring() { kl 1 "4.9 boot"; pass_normal; kl 2 "an earlier session"; for i in 3 4 5; do kl $i "line $i"; done; }
e7() { perl "$E7" window "$W/e7/$1" "${2:-$ID}" "${3:-42}" > "$W/e7/$1.out"; }
ev() { grep -qx -- "$2" "$W/e7/$1.out"; }
mkdir -p "$W/e7"
T=e7-two; { old_ring; marker; kl 501 "reboot: Restarting system"; pass_entry; pass_normal; } > "$W/e7/two"; e7 two
check 'ev two w1=pass && ev two w2=pass && ev two w3=pass && ev two w4=pass && ev two w5=pass && ev two passes=2 && ev two pattern=two-pass && ev two classes=entry,normal-swreset' "two-pass window: $(tr '\n' ' ' < "$W/e7/two.out")"
check 'ev two entry=1 && ev two handoff_only=0 && ! grep -q "rt-boundary\|kworker\|RamBase" "$W/e7/two.out"' "fields only, never a raw line"
T=e7-missing; { old_ring; kl 501 x; pass_entry; pass_normal; } > "$W/e7/missing"; e7 missing
check 'ev missing w1=missing && ev missing pattern=none' "no marker: W1 missing"
T=e7-unframed; { old_ring; printf '[  500.123456]  [2:           sh: 4321] rt-boundary %s\n' $ID; pass_entry; pass_normal; } > "$W/e7/unframed"; e7 unframed
check 'ev unframed w1=missing' "a marker without <13>: not the framed marker"
T=e7-prio5; { old_ring; printf '<5>[  500.123456]  [2:           sh: 4321] rt-boundary %s\n' $ID; pass_entry; pass_normal; } > "$W/e7/prio5"; e7 prio5
check 'ev prio5 w1=missing' "a <5> marker (4.9 renders LOG_USER <13>): W1 missing"
T=e7-dup; { old_ring; marker; marker; pass_entry; pass_normal; } > "$W/e7/dup"; e7 dup
check 'ev dup w1=duplicate' "two framed markers: duplicate"
T=e7-dup2; { old_ring; marker; kl 501 "echo rt-boundary $ID"; pass_entry; pass_normal; } > "$W/e7/dup2"; e7 dup2
check 'ev dup2 w1=duplicate' "another line holding rt-boundary <id>: duplicate"
T=e7-otherid; { old_ring; marker rtt_other; pass_entry; pass_normal; } > "$W/e7/otherid"; e7 otherid
check 'ev otherid w1=missing' "another op's marker"
T=e7-prefixid; { old_ring; marker "${ID}9"; pass_entry; pass_normal; } > "$W/e7/prefixid"; e7 prefixid
check 'ev prefixid w1=duplicate || ev prefixid w1=missing' "a marker of a longer id is not this id's"
check '! ev prefixid w1=pass' "a longer id's marker passed W1"
T=e7-three; { old_ring; marker; pass_entry; pass_mrst; pass_normal; } > "$W/e7/three"; e7 three
check 'ev three passes=3 && ev three pattern=entry-mrst-normal && ev three w5=pass && ev three w3=pass' "entry, MRST, normal SWRESET: $(tr '\n' ' ' < "$W/e7/three.out")"
T=e7-w2; { old_ring; marker; pass_entry; kl 502 "4.9 ran in between"; pass_normal; } > "$W/e7/w2"; e7 w2
check 'ev w2 w2=fail' "a kernel line after the first sboot line: W2 fail"
T=e7-w2p; { old_ring; marker; pass_entry; printf '[  502.123456] no priority\n'; pass_normal; } > "$W/e7/w2p"; e7 w2p
check 'ev w2p w2=fail' "a kernel line without <P> after sboot: W2 fail"
T=e7-w3; { old_ring; marker; pass_entry; NOEND=1 pass_normal; } > "$W/e7/w3"; e7 w3
check 'ev w3 w3=incomplete-last' "an incomplete last pass: W3 incomplete"
T=e7-w3mid; { old_ring; marker; pass_entry | head -3; pass_entry; pass_normal; } > "$W/e7/w3mid"; e7 w3mid
check 'ev w3mid passes=3 && ev w3mid w3=pass' "an incomplete pass before the last counts as a pass: $(grep -E '^(passes|w3)=' "$W/e7/w3mid.out" | tr '\n' ' ')"
T=e7-w4nul; { old_ring; marker; pass_entry; printf 'x\0y\n'; pass_normal; } > "$W/e7/w4nul"; e7 w4nul
check 'ev w4nul w4=fail' "a NUL in the window: W4 fail"
T=e7-w4nul-before; { old_ring; printf 'x\0y\n'; marker; pass_entry; pass_normal; } > "$W/e7/w4nb"; e7 w4nb
check 'ev w4nb w4=pass' "a NUL before the window does not fail W4"
T=e7-w4nl; { old_ring; marker; pass_entry; pass_normal; printf 'no newline'; } > "$W/e7/w4nl"; e7 w4nl
check 'ev w4nl w4=fail' "no final newline: W4 fail"
T=e7-w4big; { old_ring; marker; pass_entry; head -c 1100000 /dev/zero | tr '\0' 'a' | fold -w 100; pass_normal; } > "$W/e7/w4big"; e7 w4big
check 'ev w4big w4=fail' "a window of 1 MiB or more: W4 fail"
T=e7-w5cur; { old_ring; marker; pass_entry; C2=43 pass_normal; } > "$W/e7/w5cur"; e7 w5cur
check 'ev w5cur w5=fail' "a changed CURRENT: W5 fail"
T=e7-w5rc; { old_ring; marker; RC="reset count updated" pass_entry; pass_normal; } > "$W/e7/w5rc"; e7 w5rc
check 'ev w5rc w5=fail' "other update_rcnt text: W5 fail"
T=e7-w5c0; e7 two "$ID" -
check 'ev two w5=unparseable' "no C0: W5 unparseable"
T=e7-w5miss; { old_ring; marker; pass_entry | grep -v check_rcnt; pass_normal; } > "$W/e7/w5miss"; e7 w5miss
check 'ev w5miss w5=unparseable' "a pass without check_rcnt: W5 unparseable"
T=e7-other; { old_ring; marker; pass_entry; pass_handoff; } > "$W/e7/other"; e7 other
check 'ev other pattern=other && ev other classes=entry,other' "entry + a non-normal SWRESET pass: other"
T=e7-handoff; { old_ring; marker; kl 501 "reboot"; pass_handoff; } > "$W/e7/handoff"; e7 handoff
check 'ev handoff handoff_only=1 && ev handoff entry=0 && ev handoff passes=1' "a handoff reboot only: handoff_only"
T=e7-handoff2; { old_ring; marker; pass_normal; pass_handoff; } > "$W/e7/handoff2"; e7 handoff2
check 'ev handoff2 handoff_only=1' "normal SWRESET passes are handoff passes"
T=e7-entry-skip; { old_ring; marker; pass_entry | sed 's/setting REBOOT_MODE to 4/skip/'; pass_normal; } > "$W/e7/eskip"; e7 eskip
check 'ev eskip classes=other,normal-swreset' "an entry pass needs setting REBOOT_MODE to 4: $(grep classes "$W/e7/eskip.out")"
T=e7-normal-recset; { old_ring; marker; pass_entry; pass_normal | sed 's/^\(.*BOOTING TIME.*\)$/[0:       1.250] mach_board_main: recovery set!(0x1)\r\n\1/'; } > "$W/e7/nrec"; e7 nrec
check 'ev nrec classes=entry,mrst && ev nrec pattern=other' "a normal SWRESET pass with recovery set! is not normal: $(grep classes "$W/e7/nrec.out")"
T=e7-mrst-norec; { old_ring; marker; pass_entry; pass_mrst | grep -v "recovery set"; pass_normal; } > "$W/e7/mnorec"; e7 mnorec
check 'ev mnorec classes=entry,other,normal-swreset && ev mnorec pattern=other' "an MRST pass needs recovery set!: $(grep classes "$W/e7/mnorec.out")"
T=e7-handoff-inf3; { old_ring; marker; pass_handoff | sed 's/INF3: 12345670/INF3: 0/'; } > "$W/e7/hinf"; e7 hinf
check 'ev hinf handoff_only=0' "a handoff pass needs INF3 12345670"
# (fix1, finding 8) a class, and the row 1a entry, need the whole pass (BOOTING TIME last)
T=e7-entry-noend; { old_ring; marker; pass_entry | grep -v "BOOTING TIME"; pass_normal; } > "$W/e7/enoend"; e7 enoend
check 'ev enoend classes=incomplete,normal-swreset && ev enoend pattern=other && ev enoend entry=0 && ev enoend mode4_partial=1' "an entry pass without BOOTING TIME is no entry pass: $(grep -E '^(classes|entry|mode4)' "$W/e7/enoend.out" | tr '\n' ' ')"
T=e7-handoff-noend; { old_ring; marker; NOEND=1 pass_handoff 2>/dev/null; pass_handoff | grep -v "BOOTING TIME"; } > "$W/e7/hnoend"; e7 hnoend
check 'ev hnoend handoff_only=0' "a handoff pass without BOOTING TIME is not a handoff pass"
T=e7-two-crr; { old_ring; marker; pass_entry; pass_normal | sed 's/^\(.*update_rcnt.*\)$/\1\r\n[0:       0.012] check_reset_reason: RamBase: 0 \/ INF2: 0 \/ INF3: 0 \/ RST: 1/'; } > "$W/e7/crr2"; e7 crr2
check 'ev crr2 classes=entry,incomplete && ! ev crr2 pattern=two-pass' "a pass with two check_reset_reason lines is incomplete: $(grep classes "$W/e7/crr2.out")"
T=e7-noid; perl "$E7" window "$W/e7/two" 'a;b' 42 > "$W/e7/noid.out"
check 'grep -qx w1=missing "$W/e7/noid.out"' "a bad id is refused"
T=e7-baseline; { kl 1 x; pass_entry; C=17 pass_normal; kl 9 "4.9 boots"; } > "$W/e7/base"
check '[ "$(perl "$E7" baseline "$W/e7/base")" = c0=17 ]' "baseline C0 from the last pass"
{ kl 1 x; pass_entry; pass_normal | grep -v check_rcnt; } > "$W/e7/base2"
check '[ "$(perl "$E7" baseline "$W/e7/base2")" = c0=unparseable ] && ! perl "$E7" baseline "$W/e7/base2" > /dev/null' "baseline without CURRENT in the last pass"
{ kl 1 x; pass_entry; sb 1.350 "check_rcnt: CURRENT: 43"; } > "$W/e7/base3"
check '[ "$(perl "$E7" baseline "$W/e7/base3")" = c0=unparseable ]' "baseline with two CURRENT lines in the last pass"
check '[ "$(perl "$E7" baseline "$W/e7/nonexistent")" = c0=unparseable ]' "baseline of a missing file"

# ---- panic-score.pl ------------------------------------------------------------------------------------
# the base facts of a good run of each step; each case changes some
declare -a SF STF SE7 SE2 SE1
okwit=("[ 130.000001] trial panic reset: ordinary restart token $TOK")
e7two=(w1=pass w2=pass w3=pass w4=pass w5=pass passes=2 classes=entry,normal-swreset pattern=two-pass entry=1 handoff_only=0)
e7three=(w1=pass w2=pass w3=pass w4=pass w5=pass passes=3 classes=entry,mrst,normal-swreset pattern=entry-mrst-normal entry=1 handoff_only=0)
base() { # <step>
	local st=$1 reset=on setup="standby token $TOK"
	case $st in P0a|P0x|P8) reset=off; setup="not ready: no gate token $TOK" ;; esac
	SF=(step=$st nonce=$N reset=$reset t_disp=1000 boot0=b0 request=request back=1 t_back=1100 e6=0 boot_after=ok a93_pre=ok c0=42 recovery_verified=1 boot_final=ok e2_xfer=ok e7_xfer=ok
		final_pair=bound final_boot=b1 boot1=b1 boot_seen=b1 boot_evid_end=b1 e2_boot=b1 e7_boot=b1)
	STF=(binding=ok token=$TOK "e1_setup=$setup" e1_pack=1 e1_panic=0 t_arm=1040)
	SE7=("${e7two[@]}"); SE2=("${okwit[@]}"); SE1=("[    1.0] panic-test: pack $N")
	case $st in
	P0a) STF+=(arm=refused arm_errno=19 "arm_why=not set up") ;;
	P0x) STF=(binding=ok token=$TOK "e1_setup=$setup" e1_pack=1 e1_panic=0 t_press=1050); SE7=("${e7three[@]}"); SE2=() ;;
	P0b) STF+=(arm=armed) ;;
	P8) STF+=(arm=refused arm_errno=19 "arm_why=not set up" fire1=errno fire1_errno=19 "fire1_why=panic reset not ready" t_write1=1045) ;;
	N1) STF+=(arm=armed fire1=errno fire1_errno=22 fire1_why=malformed t_write1=1045 fire2=errno fire2_errno=114 fire2_why=duplicate t_write2=1046) ;;
	N2) STF+=(arm=armed fire1=errno fire1_errno=13 "fire1_why=wrong nonce" t_write1=1045) ;;
	P1) STF+=(arm=armed fire1=none t_write1=1045); SF+=(p0a_after=P0A)
	    SE2=("[ 120.1] panic-test: firing p1 pack $N" "[ 120.2] Kernel panic - not syncing: crownlte panic-test p1" "[ 120.3] trial panic reset: panic on CPU3 token $TOK; restart in 1 s through the guard" "[ 120.4] Rebooting in 1 seconds.." "[ 121.4] trial panic reset: commit on CPU3: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0") ;;
	P4) STF+=(arm=armed fire1=none t_write1=1045); SF+=(p0a_after=P0A)
	    SE2=("[ 120.0] panic-test: p4 pack $N: entering s2idle" "[ 120.1] panic-test: p4 firing pack $N in s2idle suspend_noirq: WTCON 0x8018 WTDAT 0x4e20 WTCNT 0x1234" "[ 120.2] Kernel panic - not syncing: crownlte panic-test p4" "[ 120.3] trial panic reset: panic on CPU0 token $TOK; restart in 1 s through the guard" "[ 120.4] Rebooting in 1 seconds.." "[ 121.4] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x1000000 mask 0x1000000 pend 0x0") ;;
	esac
}
setf() { local k=${1%%=*} i; for i in "${!SF[@]}"; do [[ ${SF[i]} == "$k="* ]] && unset 'SF[i]'; done; SF+=("$1"); }
sett() { local k=${1%%=*} i; for i in "${!STF[@]}"; do [[ ${STF[i]} == "$k="* ]] && unset 'STF[i]'; done; STF+=("$1"); }
sete() { local k=${1%%=*} i; for i in "${!SE7[@]}"; do [[ ${SE7[i]} == "$k="* ]] && unset 'SE7[i]'; done; SE7+=("$1"); }
SCN=0
# the A9.3 after-checks of a good run (P0a's and this run's); (fix2) with the RTC alarm's time and date
AF0=$'battery=Charging\nrtc_alarm_irq=no\nrtc_alrm_pending=no\nrtc_alrm_time=00:00:00\nrtc_alrm_date=1970-01-01\nrtc_dmesg=0\ne6=0'
sc() { # runs the scorer on the current fixture: V (RETURNED line), C (CAUSE line), NOTE lines in SO
	local d=$W/sc/$((++SCN)) ps
	mkdir -p "$d/panic/trial"
	# (fix2, finding 4) P0a's after-checks as run-trial.sh keeps them (panic/p0a-after-checks.txt) and
	# their sha256 (p0a_after=P0A; P0ASHA overrides it, NOP0A: no copy)
	[ -n "${NOP0A:-}" ] || printf '%s\n' "${P0AFTER:-$AF0}" > "$d/panic/p0a-after-checks.txt"
	ps=${P0ASHA:-$( { sha256sum < "$d/panic/p0a-after-checks.txt"; } 2>/dev/null | cut -c1-64)}
	printf '%s\n' "${AFTER:-$AF0}" > "$d/panic/after-checks.txt"
	printf '%s\n' "${SF[@]/#p0a_after=P0A/p0a_after=$ps}" > "$d/panic/facts.txt"
	printf '%s\n' "${STF[@]}" > "$d/panic/trial-facts.txt"
	[ "${#SE7[@]}" -gt 0 ] && printf '%s\n' "${SE7[@]}" > "$d/panic/e7.txt"
	# (fix1) PMSGH: E2 is the closure's pmsg (row 1a); CLOS: the closure record; LEDGER: the run's
	# ledger directory (run.txt), whose file <nonce> the scorer reads for intents and outcomes
	if [ -n "${PMSGH:-}" ]; then [ "${#SE2[@]}" -gt 0 ] && printf '%s\r\n' "${SE2[@]}" > "$d/panic/pmsg-handoff.bin"
	else [ "${#SE2[@]}" -gt 0 ] && printf '%s\r\n' "${SE2[@]}" > "$d/first-return-pmsg.bin"; fi
	[ "${#SE1[@]}" -gt 0 ] && printf '%s\n' "${SE1[@]}" > "$d/serial-ready.bin"
	[ -n "${HANDOFF:-}" ] && printf '%s\n' $HANDOFF > "$d/panic/e7-handoff.txt"
	[ -n "${CLOS:-}" ] && printf '%s\n' $CLOS > "$d/panic/closure.txt"
	printf 'daily=%s\nledger=%s\n' "${DAILYX:-}" "${LEDGER:-}" > "$d/panic/run.txt"
	perl "$SC" "$d" > "$d/out" 2>&1
	V=$(grep '^RETURNED' "$d/out"); C=$(grep '^CAUSE' "$d/out"); SO=$(cat "$d/out")
	SD=$d
}
is() { [[ $V == "RETURNED $1 (row $2)"* ]]; }
for st in P0a P0x P0b P8 N1 N2 P1 P4; do
	T=score-$st-pass; base $st; sc
	check 'is PASS 7 || is PASS 5 || is PASS 6' "$st good run: $V"
	check '[[ $C == "CAUSE INCONCLUSIVE"* ]] && [ -s "$SD/panic/verdict.txt" ]' "$st CAUSE stays INCONCLUSIVE; verdict.txt written: $C"
done
T=score-rows
# row 0 and 1
base P0a; SF=(step=P0a nonce=$N); sc; check 'is INCONCLUSIVE 0' "no dispatch: $V"
base P0a; setf request=refused; setf rtj_fail=slot-check; sc; check 'is INCONCLUSIVE 1' "definite refusal: $V"
base P0a; setf request=not-launched; sc; check 'is INCONCLUSIVE 1' "not launched: $V"
# row 1a; (fix2) the closure's E2 (4.9's own console after the handoff: no trial line) is needed too
E2H=("[  602.284874] reboot: Restarting system")
CLOS1="closure=ok t_closure=1500 boot=$DAILYX closure_boot=c1 lk_xfer=ok lk_boot=c1 pmsg_xfer=ok pmsg_boot=c1"
base P0a; setf still_boot0=1; setf back=unknown; SE2=(); SE1=(); sc; check 'is INCONCLUSIVE 1a && [[ $V == *unresolved* ]]' "1a without the handoff window: unresolved: $V"
base P0a; setf still_boot0=1; setf t_still=1361; HANDOFF="w1=pass w2=pass w3=pass w4=pass w5=pass passes=1 entry=0 mode4_partial=0 handoff_only=1" CLOS=$CLOS1 PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"no trial boot"* ]]' "1a handoff-only window: no trial boot: $V"
base P0a; setf still_boot0=1; setf t_still=1361; HANDOFF="w1=pass w2=pass w3=pass w4=pass w5=pass passes=2 entry=1 mode4_partial=0 handoff_only=0" CLOS=$CLOS1; SE2=(); SE1=(); sc; HANDOFF=; CLOS=
check '! [[ $V == *"(row 1a)"* ]] && [[ $SO == *"confirmed trial entry"* ]]' "(fix1) 1a entry pass: confirmed trial entry, scored on by rows 2-9: $V"
base P0a; setf still_boot0=1; setf t_still=1361; HANDOFF="w1=missing" CLOS=$CLOS1; SE2=(); SE1=(); sc; HANDOFF=; CLOS=
check 'is INCONCLUSIVE 1a && [[ $V == *unresolved* ]]' "1a window unreadable: unresolved: $V"
base P0a; setf still_boot0=1; setf t_still=1361; HANDOFF="w1=pass w2=pass w3=pass w4=pass w5=pass passes=1 entry=0 mode4_partial=0 handoff_only=1" CLOS=$CLOS1; SE2=(); sc; HANDOFF=; CLOS=
check '! [[ $V == "RETURNED PASS"* ]] && [[ $SO == *"confirmed trial entry"* ]]' "1a with the pack's nonce in E1: confirmed entry (still on BOOT0 at its deadline: not back): $V"
# row 2
base P0a; SE2+=("[ 140.0] trial panic reset: commit on CPU1: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0"); sc
check 'is FAIL 2 && [[ $C == "CAUSE FAIL"* ]]' "commit without live exposure: $V / $C"
base P0b; sett arm=refused; sett arm_errno=13; sett "arm_why=wrong token"; SE2+=("[ 140.0] trial panic reset: SWRESET returned"); sc
check 'is FAIL 2' "SWRESET returned without live exposure: $V"
base P0a; SE2=("[ 140.0] trial panic reset: panic on CPU1 token 1111111111111111; restart in 1 s through the guard"); sc
check '! is FAIL 2' "an E2 without this boot's token changes no verdict: $V"
# row 3
base P0b; SE7=("${e7three[@]}"); sc; check 'is FAIL 3' "three passes: $V"
base P0b; sete w2=fail; sc; check 'is FAIL 3' "W2 fail: $V"
base P0b; sete w5=fail; sc; check 'is FAIL 3' "W5 fail: $V"
base P0x; sc; check 'is PASS 7' "P0x press, entry-MRST-normal: $V"
base P0x; sete w5=unparseable; sc; check 'is FAIL 3' "P0x exception needs W1-W5 all passing: $V"
base P0x; sete w2=fail; sc; check 'is FAIL 3' "P0x W2 fail is FAIL: $V"
base P0x; sett t_press=; sc; check 'is FAIL 3 || is FAIL 7a' "P0x three passes without a press: $V"
# row 4
base P4; sett fire1=errno; sett fire1_errno=125; "sett" "fire1_why=p4 store returns"; sc; check 'is INCONCLUSIVE 4' "p4 cancelled -125, back, witness: $V"
base P4; sett fire1=errno; sett fire1_errno=16; sett "fire1_why=p4 store returns"; setf back=0; sc; check 'is FAIL 4' "p4 -16, not back: $V"
base P4; sett fire1=errno; sett fire1_errno=11; sett "fire1_why=p4 store returns"; setf t_back=1361; sc; check 'is FAIL 4' "p4 -11, back after T_disp + 6 min: $V"
base P4; sett fire1=errno; sett fire1_errno=11; sett "fire1_why=p4 store returns"; SE2=(); sc; check 'is INCONCLUSIVE 4' "p4 -11, back, no witness: $V"
base P4; sett fire1=errno; sett fire1_errno=19; sett "fire1_why=p4 store returns"; sc; check 'is FAIL 5' "p4 returns -19 (not a cancel code): row 5, an errno: $V"
# row 5
base P1; setf t_back=1226; sc; check 'is FAIL 5' "fire sent, back after T_write + 3 min: $V"
base P1; setf t_back=1225; sc; check 'is PASS 5' "fire sent, back at T_write + 3 min: $V"
base P1; setf back=0; sc; check 'is FAIL 5' "fire sent, not back: $V"
base N1; setf t_back=1227; sc; check 'is FAIL 5' "N1: the deadline runs from the last write: $V"
base N1; setf t_back=1226; sc; check 'is PASS 5' "N1: back at the last write + 3 min: $V"
base P0a; setf back=unknown; sc; check 'is INCONCLUSIVE -' "a return not established: unresolved: $V"
# row 6
base P0b; setf t_back=1361; sc; check 'is FAIL 6' "armed, no fire write, back after T_disp + 6 min: $V"
base P0b; setf t_back=1360; sc; check 'is PASS 6' "armed, back at T_disp + 6 min: $V"
base P0b; sett arm=unknown; sc; check 'is INCONCLUSIVE 6' "an unknown arm: INCONCLUSIVE: $V"
base P0b; sett arm=unknown; setf back=0; sc; check 'is FAIL 6' "an unknown arm, not back: $V"
base P4; sett fire1=; sett t_write1=; SE2=("[ 99.0] Kernel panic - not syncing: natural" "[ 99.1] trial panic reset: panic on CPU2 token $TOK; restart in 1 s through the guard" "[ 99.3] trial panic reset: commit on CPU2: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0"); sc
check 'is INCONCLUSIVE 6 && [[ $V == *P4-natural* ]]' "P4-natural: $V"
base P4; sett fire1=; sett t_write1=; SE2=("[ 99.0] Kernel panic - not syncing: natural" "[ 99.1] trial panic reset: panic on CPU2 token $TOK; restart in 1 s through the guard" "[ 99.4] trial panic reset: SWRESET returned"); sc
check 'is FAIL 6' "P4-natural with SWRESET returned: $V"
# row 7a
base P0x; sett t_press=; SE7=("${e7two[@]}"); SE2=("${okwit[@]}"); sc; check 'is INCONCLUSIVE 7a && [[ $V == *repeat* ]]' "P0x no press, ordinary two-pass: repeat: $V"
base P0x; sett t_press=; SE7=("${e7two[@]}"); sete pattern=other; sete classes=entry,other; sc; check 'is FAIL 7a' "P0x no press, an anomaly: $V"
base P0x; sett t_press=; SE7=(w1=missing); sc; check 'is INCONCLUSIVE 7a' "P0x no press, no E7: $V"
base P0x; sett t_press=; setf back=0; sc; check 'is FAIL 7a/9' "P0x no press, not back, no panic: $V"
base P0x; sett t_press=; setf back=0; SE1+=("[ 50.0] Kernel panic - not syncing: x"); sc; check 'is INCONCLUSIVE 7a/8' "P0x no press, not back, panic in E1: $V"
# row 7
base P0x; setf t_back=1951; sc; check 'is FAIL 9' "P0x back after T_press + 15 min: $V"
base P0x; setf t_back=1950; sc; check 'is PASS 7' "P0x back at T_press + 15 min: $V"
base P0a; sett binding=fail:nonce; sc; check 'is INCONCLUSIVE 7' "binding failure: $V"
base P0x; sett binding=fail:A9.3; sc; check 'is INCONCLUSIVE 7' "P0x with a failed binding (its items do not name the binding): $V"
base P0a; sett arm=not-sent; sett arm_code=91; sc; check 'is INCONCLUSIVE 7' "arm exit 91: $V"
base P0b; sett arm=refused; sett arm_errno=16; sett "arm_why=suspend in progress"; sc; check 'is INCONCLUSIVE 7' "an arm refusal not planned: $V"
base P0a; setf t_back=1361; sc; check 'is FAIL 9' "P0a back after T_disp + 6 min, no panic: $V"
# rows 8, 9
base P0a; setf back=0; SE1+=("[ 50.0] Kernel panic - not syncing: early"); sc; check 'is INCONCLUSIVE 8 && [[ $SO == *"NOTE PAUSE"* ]]' "not back, panic in E1: $V"
base P0a; setf back=0; sc; check 'is FAIL 9 && [[ $C == "CAUSE FAIL"* ]]' "not back, no panic: $V"
base P0a; setf back=0; SE1=(); sett e1_panic=0; printf -v x 'x'; sc; check 'is FAIL 9' "not back, no E1 at all: $V"
# A10.2 items, per step
base P0a; sett arm_errno=13; sett "arm_why=wrong token"; sc; check 'is FAIL 7' "P0a another errno: $V"
base P0a; sett arm=armed; sc; check 'is FAIL 6' "P0a armed (live exposure; a FAIL item): $V"
base P0a; SE2=("[ 120.0] Kernel panic - not syncing: x" "${okwit[@]}"); sc; check 'is FAIL 7' "P0a Kernel panic: $V"
base P0a; SE1=("[ 1.0] panic-test: pack $N" "[ 50.0] Kernel panic - not syncing: x"); sc; check 'is FAIL 7' "P0a Kernel panic in E1: $V"
base P0a; sett e1_setup="standby token $TOK"; sc; check 'is INCONCLUSIVE 7' "P0a without not ready: no gate: $V"
base P0a; sett e1_pack=0; sc; check 'is INCONCLUSIVE 7' "P0a without panic-test: pack: $V"
base P0a; setf e6=4; sc; check 'is INCONCLUSIVE 7 && [[ $SO == *"SERIES STOP: E6"* ]]' "P0a E6 4: $V"
# (fix3, item 1) the raw env block read whole after the return without its magic: a series stop
base P0a; setf e6=nomagic; sc; check 'is INCONCLUSIVE 7 && [[ $SO == *"SERIES STOP: E6: PARAM'"'"'s raw env block has no 0xcafe0003 magic"* ]] && [[ $V == *"E6 0"* ]]' "P0a E6 nomagic: never PASS, a series stop: $V"
base P8; setf e6=nomagic; sc; check 'is INCONCLUSIVE 5 && [[ $SO == *"SERIES STOP: E6: PARAM"* ]]' "P8 (no E6 item) with E6 nomagic: a series stop, never PASS: $V"
base P0a; setf e6=unreadable; sc; check '[[ $SO != *"SERIES STOP: E6"* ]]' "an unreadable E6 alone is no series stop (fix2 behaviour): $V"
base P0a; setf a93_pre=; sc; check 'is INCONCLUSIVE 7' "P0a without the A9.3 baseline: $V"
base P0a; setf recovery_verified=0; sc; check 'is INCONCLUSIVE 7' "P0a RECOVERY not verified: $V"
base P0a; SE2=(); sc; check 'is INCONCLUSIVE 7' "P0a no witness: $V"
base P0a; SE2=("[ 130.0] trial panic reset: ordinary restart token $TOK" "[ 130.1] trial panic reset: standby token $TOK"); sc; check 'is INCONCLUSIVE 7' "P0a witness not the last trial line: $V"
base P0a; sete pattern=other; sc; check 'is INCONCLUSIVE 7' "P0a not two-pass: $V"
base P0a; sete w3=incomplete-last; sc; check 'is INCONCLUSIVE 7' "P0a incomplete last pass: $V"
base P0a; sete w5=unparseable; sc; check 'is INCONCLUSIVE 7 && [[ $V == *"E7 window passing W1-W5"* ]]' "(fix1, finding 8) P0a with W5 unparseable: no PASS (it gates P0x): $V"
base P0b; sete w5=unparseable; sc; check 'is PASS 6' "W5 unparseable is not a RETURNED failure in P0b: $V"
base P0a; sett arm=not-sent; sett arm_code=93; sc; check 'is INCONCLUSIVE 7 && [[ $SO == *"SERIES STOP: the arm command exited 93"* ]]' "P0a exit 93: $V"
base P0a; SE2+=("[ 140.0] Kernel panic - not syncing: x"); sc; check '! is PASS 7' "P0a a panic beside the witness"
base P0b; sett arm=refused; sett arm_errno=19; sett "arm_why=not set up"; sc; check 'is INCONCLUSIVE 7' "P0b arm refused: $V"
base P0a; sett "arm_why=test device not bound"; sc; check 'is INCONCLUSIVE 7' "P0a errno 19 for another reason is not the planned refusal: $V"
base P1; SE2=("[ 110.0] trial panic reset: ordinary restart token $TOK" "${SE2[@]}"); sc; check 'is INCONCLUSIVE 5 && [[ $V == *A2* ]]' "a panic line beside an ordinary restart is never a PASS (A2): $V"
base P0b; SE2=("[ 129.0] trial panic reset: no panic decision latched; halt" "${okwit[@]}"); sc; check 'is FAIL 6' "P0b no panic decision latched: $V"
base P0b; sett e1_setup="not ready: no gate token $TOK"; sc; check 'is INCONCLUSIVE 6' "P0b without standby: $V"
base P8; sett fire1_errno=22; sett fire1_why=malformed; sc; check 'is FAIL 5' "P8 another fire errno: $V"
base P8; sett fire1=unknown; sett fire1_errno=; sc; check 'is INCONCLUSIVE 5' "P8 fire outcome unknown: INCONCLUSIVE, not FAIL: $V"
base P8; SE2=("[ 120.0] trial panic reset: panic on CPU1 token $TOK; restart in 1 s through the guard"); sc; check 'is FAIL 2 || is FAIL 5' "P8 a panic: $V"
base N1; sett fire2_errno=13; sett "fire2_why=wrong nonce"; sc; check 'is FAIL 5' "N1 second write another errno: $V"
base N1; sett fire2=; sett fire2_errno=; sett t_write2=; sc; check 'is INCONCLUSIVE 5' "N1 no second write: $V"
base N1; SE1+=("[ 60.0] Kernel panic - not syncing: x"); sc; check 'is FAIL 5' "N1 a panic: $V"
base N2; sett fire1_errno=22; sett fire1_why=malformed; sc; check 'is FAIL 5' "N2 another errno: $V"
base P1; SE2=("${SE2[@]:0:4}"); sc; check 'is INCONCLUSIVE 5' "P1 without commit: $V"
base P1; SE2+=("[ 121.5] trial panic reset: ordinary restart token $TOK"); sc; check '! is PASS 5' "P1 commit not the last trial line"
base P1; SE2=("${SE2[1]}" "${SE2[0]}" "${SE2[@]:2}"); sc; check 'is INCONCLUSIVE 5' "P1 lines out of order: $V"
base P1; sett fire1=errno; sett fire1_errno=19; sett "fire1_why=panic reset not ready"; sc; check 'is FAIL 5' "P1 the write returned an errno: $V"
base P1; AFTER=${AF0/Charging/Discharging}; sc; AFTER=; check 'is FAIL 5' "P1 after-checks differ from P0a: $V"
base P1; setf p0a_after=; sc; check 'is INCONCLUSIVE 5' "P1 without P0a's after-checks: $V"
base P1; SE2+=("[ 121.5] trial panic reset: refused: changed after commit (boot selection 0x0/0x0)"); sc; check 'is FAIL 5' "P1 refused after commit: $V"
base P4; SE2=("${SE2[0]}" "[ 120.1] panic-test: p4 firing pack $N in s2idle suspend_noirq: WTCON 0x8038 WTDAT 0x4e20 WTCNT 0x1234" "${SE2[@]:2}"); sc; check 'is INCONCLUSIVE 5' "P4 WTCON ENABLE set: $V"
base P4; SE2=("${SE2[0]}" "[ 120.1] panic-test: p4 firing pack $N in s2idle suspend_noirq: WTCON 0x8018 WTDAT 0 WTCNT 0x1234" "${SE2[@]:2}"); sc; check 'is INCONCLUSIVE 5' "P4 WTDAT 0 (invalid read): $V"
base P4; SE2=("${SE2[@]:0:5}" "[ 121.4] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x1000000 mask 0x0 pend 0x0"); sc; check 'is INCONCLUSIVE 5' "P4 0x40c bit 24 clear: $V"
base P4; SE2=("${SE2[@]:0:5}" "[ 121.4] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x1000000 pend 0x0"); sc; check 'is INCONCLUSIVE 5' "P4 0x408 bit 24 clear: $V"
base P0a; setf boot_after=bad; sc; check '[[ $SO == *"SERIES STOP: BOOT"* ]]' "BOOT bad after the return is a series stop"

# ---- (fix1) the scorer: findings 2, 3, 8-11 -------------------------------------------------------------
T=fix1-final-verify
# finding 2: every step's PASS needs the final RECOVERY and BOOT verification; unreadable is no pass
for st in P0x P0b P8 N1 N2 P1 P4; do
	base $st; setf recovery_verified=0; sc; check '! [[ $V == "RETURNED PASS"* ]] && [[ $V == *"RECOVERY restored and verified"* ]]' "$st without the final RECOVERY verification: $V"
	base $st; setf boot_final=unreadable; sc; check '! [[ $V == "RETURNED PASS"* ]] && [[ $SO == *"SERIES STOP: BOOT is not verified"* ]]' "$st with BOOT unreadable at the end: $V"
done
base P1; SF=("${SF[@]/boot_final=ok/}"); sc; check '[[ $V == *"BOOT = daily_boot_sha256 at the final verdict"* ]] && ! [[ $V == "RETURNED PASS"* ]]' "P1 without a final BOOT check at all: $V"
base N1; setf boot_final=bad; sc; check 'is INCONCLUSIVE 5' "N1 BOOT not the daily image at the end: $V"
base P0a; setf boot_flash=bad; sc; check '! [[ $V == "RETURNED PASS"* ]] && [[ $SO == *"SERIES STOP: BOOT is not the daily image after the flash"* ]]' "BOOT bad after the flash: $V"
# P8, N1, N2: no E6 item (A10.2), but an E6 read that is not 0 stops the series
base P8; setf e6=unreadable; sc; check 'is PASS 5' "P8 lists no E6 item: an unreadable E6 keeps the PASS: $V"
base N2; setf e6=4; sc; check 'is INCONCLUSIVE 5 && [[ $V == *"series stops"* ]] && [[ $SO == *"SERIES STOP: E6"* ]]' "N2 with E6 4: a series stop, never PASS: $V"
base P0b; setf e6=unreadable; sc; check 'is INCONCLUSIVE 6 && [[ $V == *"E6 0"* ]]' "P0b lists E6: unreadable is missing: $V"
base P8; sett arm=not-sent; sett arm_code=92; sc; check '! [[ $V == "RETURNED PASS"* ]] && [[ $SO == *"SERIES STOP: the arm command exited 92"* ]]' "P8 arm exit 92: a series stop: $V"
T=fix1-1a
# finding 3: row 1a advances to rows 2-9 on a confirmed entry; "no trial boot" needs the verified closure
A64=$(printf 'a%.0s' {1..64})
base P1; SE2P1=("${SE2[@]}")
r1a() { base "$1"; setf still_boot0=1; setf t_still=1361; setf back=unknown; setf t_back=; setf e2_xfer=; setf e7_xfer=; SE2=(); SE1=(); SE7=(); }
CLOSE="closure=ok t_closure=1500 boot=$DAILYX closure_boot=c1 lk_xfer=ok lk_boot=c1 pmsg_xfer=ok pmsg_boot=c1"
HOFF="w1=pass w2=pass w3=pass w4=pass w5=pass passes=1 classes=normal-swreset pattern=other entry=0 mode4_partial=0 handoff_only=1"
r1a P0a; HANDOFF=$HOFF; sc; HANDOFF=
check 'is INCONCLUSIVE 1a && [[ $V == *"no verified fenced closure"* ]]' "1a handoff-only window without the closure record: unresolved: $V"
r1a P0a; HANDOFF=$HOFF CLOS=$CLOSE PMSGH=1; SE2=("${E2H[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"no trial boot"* ]]' "1a handoff-only window with the verified closure: no trial boot: $V"
r1a P0a; HANDOFF=$HOFF CLOS="closure=ok t_closure=1500 boot=$A64 closure_boot=c1 lk_xfer=ok lk_boot=c1 pmsg_xfer=ok pmsg_boot=c1" PMSGH=1; SE2=("${E2H[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && ! [[ $V == *"no trial boot"* ]]' "1a closure whose BOOT is not the run's daily image: unresolved: $V"
r1a P0a; HANDOFF=$HOFF CLOS="closure=ok t_closure=1500 boot=$DAILYX closure_boot=c1 lk_xfer=fail lk_boot=c1 pmsg_xfer=ok pmsg_boot=c1" PMSGH=1; SE2=("${E2H[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && ! [[ $V == *"no trial boot"* ]]' "1a closure window not saved whole: unresolved: $V"
r1a P0a; HANDOFF="w1=pass w2=pass w3=pass w4=pass w5=pass passes=1 classes=other pattern=other entry=0 mode4_partial=0 handoff_only=0" CLOS=$CLOSE PMSGH=1; SE2=("${E2H[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *unresolved* ]]' "1a a window whose pass is not a handoff pass (and no entry): unresolved, not 'no trial boot': $V"
r1a P0a; HANDOFF="w1=pass w2=pass w3=pass w4=pass w5=pass passes=2 classes=incomplete,normal-swreset pattern=other entry=0 mode4_partial=1 handoff_only=0" CLOS=$CLOSE PMSGH=1; SE2=("${E2H[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *unresolved* ]]' "1a an incomplete mode-4 pass: mixed, unresolved: $V"
r1a P0a; HANDOFF="${e7two[*]}" CLOS=$CLOSE; sc; HANDOFF=; CLOS=
check 'is FAIL 9 && [[ $SO == *"row 1a: confirmed trial entry"* ]]' "1a entry pass: rows 2-9 against the original T_disp (still on BOOT0 at its deadline: not back): $V"
r1a P0a; HANDOFF="${e7two[*]}" CLOS=$CLOSE; SE1=("[ 1.0] panic-test: pack $N" "[ 50.0] Kernel panic - not syncing: x"); sc; HANDOFF=; CLOS=
check 'is INCONCLUSIVE 8' "1a entry, not back by T_disp + 6 min, panic in E1: row 8: $V"
r1a P1; sett t_write1=1400; HANDOFF="${e7two[*]}" CLOS=$CLOSE PMSGH=1; SE2=("${SE2P1[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is PASS 5 && [[ $V == *"row 1a"* ]]' "1a P1 entry, fire at 1400, closure at 1500 (<= T_write + 3 min): scored by row 5: $V"
r1a P1; sett t_write1=1400; HANDOFF="${e7two[*]}" CLOS="closure=ok t_closure=1700 boot=$DAILYX closure_boot=c1 lk_xfer=ok lk_boot=c1 pmsg_xfer=ok pmsg_boot=c1" PMSGH=1; SE2=("${SE2P1[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 5 && [[ $V == *"not established"* ]]' "1a P1 entry, closure after T_write + 3 min: the return time is not established: $V"
r1a P0b; sett arm=armed; HANDOFF="${e7two[*]}" CLOS=$CLOSE; sc; HANDOFF=; CLOS=
check 'is FAIL 6' "1a P0b armed, entry after T_disp + 6 min: live exposure, not back: $V"
T=fix1-xfer
# finding 10: a failed or partial E2/E7 transfer is not evidence; unreadable after-checks never compare equal
base P0b; setf e2_xfer=fail; sc; check 'is INCONCLUSIVE 6 && [[ $V == *"ordinary witness"* ]]' "E2 not saved whole: no witness: $V"
base P0b; setf e7_xfer=fail; sc; check 'is INCONCLUSIVE 6 && [[ $V == *"E7 two-pass"* ]]' "E7 not saved whole: no E7: $V"
base P0b; SE7=("${e7three[@]}"); setf e7_xfer=fail; sc; check '! is FAIL 3' "a partial E7 never scores row 3: $V"
base P0b; SF=("${SF[@]/e2_xfer=ok/}"); sc; check '! [[ $V == "RETURNED PASS"* ]]' "no E2 transfer record: no PASS: $V"
base P1; UR=${AF0/rtc_dmesg=0/rtc_dmesg=unreadable}; AFTER=$UR P0AFTER=$UR; sc; AFTER=; P0AFTER=
check 'is INCONCLUSIVE 5 && [[ $V == *"A9.3 after-checks (readable)"* ]]' "unreadable after-checks on both sides are not equal: $V"
base P4; AFTER=${AF0/rtc_alarm_irq=no/rtc_alarm_irq=unreadable}; sc; AFTER=
check 'is INCONCLUSIVE 5' "P4 alarm_IRQ unreadable: $V"
base P1; AFTER=${AF0/rtc_alrm_pending=no/rtc_alrm_pending=yes}; sc; AFTER=
check 'is FAIL 5' "P1 an RTC alarm pending (P0a none): a mismatch: $V"
T=fix1-intent
# finding 9: a durable intent without an outcome is outcome unknown (live exposure), with its deadline
mkdir -p "$W/sc-ledger"; printf '1970-01-01T00:00:00Z x %s P0b arm\n1970-01-01T00:17:20Z binding b t r\n1970-01-01T00:17:21Z intent arm b\n' $N > "$W/sc-ledger/$N"
base P0b; sett arm=; sett t_arm=; LEDGER=$W/sc-ledger; sc; LEDGER=
check 'is INCONCLUSIVE 6 && [[ $SO == *"arm: the intent is recorded without an outcome"* ]]' "an arm intent without an outcome: unknown, live exposure: $V"
base P0b; sett arm=; sett t_arm=; setf back=0; LEDGER=$W/sc-ledger; sc; LEDGER=
check 'is FAIL 6' "an arm intent without an outcome, not back by T_disp + 6 min: $V"
base P0a; sett arm=; sett t_arm=; sett arm_errno=; sett arm_why=; sc
check 'is INCONCLUSIVE 7' "no intent and no outcome (no arm command sent): no live exposure: $V"
printf '1970-01-01T00:00:00Z x %s P0a arm\n1970-01-01T00:17:21Z intent arm b\n1970-01-01T00:17:22Z outcome arm refused errno 19\n' $N > "$W/sc-ledger/$N"
base P0a; sett arm=; sett t_arm=; sett arm_errno=; sett arm_why=; LEDGER=$W/sc-ledger; sc; LEDGER=
check 'is INCONCLUSIVE 7 && [[ $V == *"errno 19 arm refused: not set up"* ]]' "the ledger's outcome line counts when the facts lack it (refused: no live exposure; no reason, no PASS): $V"
base P0b; sett arm=; LEDGER=; sc; check 'is INCONCLUSIVE 6' "a dispatch time (t_arm) without an outcome: unknown: $V"
printf '1970-01-01T00:00:00Z x %s P1 arm,fire:p1\n1970-01-01T00:17:21Z intent arm b\n1970-01-01T00:17:22Z outcome arm armed\n1970-01-01T00:17:25Z intent fire1 b x_p1\n' $N > "$W/sc-ledger/$N"
base P1; sett fire1=; sett t_write1=; setf t_back=1226; LEDGER=$W/sc-ledger; sc; LEDGER=
check 'is FAIL 5' "a fire intent without an outcome: sent, deadline from the intent time (1045 + 3 min): $V"
base P1; sett fire1=; sett t_write1=; setf t_back=1225; LEDGER=$W/sc-ledger; sc; LEDGER=
check 'is PASS 5' "a fire intent without an outcome, back in time: scored by row 5: $V"
T=fix1-p4
# finding 11: the P4 values come from the ordered witness's firing line and the final commit
base P4; SE2=("[ 119.0] panic-test: p4 firing pack $N in s2idle suspend_noirq: WTCON 0x8018 WTDAT 0x4e20 WTCNT 0x1" "${SE2[0]}" "[ 120.1] panic-test: p4 firing pack $N in s2idle suspend_noirq: WTCON 0x8038 WTDAT 0x4e20 WTCNT 0x1234" "${SE2[@]:2}"); sc
check 'is INCONCLUSIVE 5' "P4: a good firing line before the entry, the ordered one has ENABLE set: $V"
base P4; SE2=("${SE2[@]:0:4}" "[ 121.0] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x1000000 mask 0x1000000 pend 0x0" "[ 121.4] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0"); sc
check 'is INCONCLUSIVE 5' "P4: an earlier commit with bit 24 set, the final commit without: $V"
base P4; SE2=("${SE2[@]:0:4}" "[ 121.0] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0" "[ 121.4] trial panic reset: commit on CPU0: INFORM normal, reset-disable clear, WDT-PMU disable 0x1000000 mask 0x1000000 pend 0x0"); sc
check 'is PASS 5' "P4: the final commit's values count: $V"
T=fix2-score
# (fix2, finding 4) P0a's baseline only as run-trial.sh kept it, with the recorded sha256
base P1; NOP0A=1; sc; NOP0A=; check 'is INCONCLUSIVE 5 && [[ $V == *"A9.3 after-checks (readable) equal to P0a"* ]]' "P1 without the kept baseline copy: $V"
base P1; P0ASHA=$A64; sc; P0ASHA=; check 'is INCONCLUSIVE 5' "P1 whose baseline copy is not the recorded one (stale): $V"
base P4; setf p0a_after=; setf p0a_dir=$W/sc/1/panic; sc; check 'is INCONCLUSIVE 5' "a p0a_dir fact (the old override) is no source: $V"
# (fix2, finding 8) the RTC alarm's time and date are compared
base P1; AFTER=${AF0/rtc_alrm_time=00:00:00/rtc_alrm_time=07:30:00}; sc; AFTER=; check 'is FAIL 5' "P1 with another RTC alarm time than P0a: $V"
base P4; AFTER=${AF0/rtc_alrm_date=1970-01-01/rtc_alrm_date=2026-11-26}; sc; AFTER=; check 'is FAIL 5' "P4 with another RTC alarm date than P0a: $V"
base P1; AFTER=${AF0/rtc_alrm_time=00:00:00/rtc_alrm_time=unreadable}; sc; AFTER=; check 'is INCONCLUSIVE 5' "P1 with an unreadable RTC alarm time: $V"
base P1; AFTER=${AF0/rtc_alrm_time=00:00:00/rtc_alrm_time=12:34} P0AFTER=${AF0/rtc_alrm_time=00:00:00/rtc_alrm_time=12:34}; sc; AFTER=; P0AFTER=
check 'is INCONCLUSIVE 5' "a malformed RTC alarm time (equal on both sides) is not a readable value: $V"
base P1; AFTER=${AF0/rtc_alrm_time=00:00:00/rtc_alrm_time=**:**:**} P0AFTER=${AF0/rtc_alrm_time=00:00:00/rtc_alrm_time=**:**:**}; sc; AFTER=; P0AFTER=
check 'is PASS 5' "an unset alarm time (4.9 prints **) on both sides is equal: $V"
# (fix2, finding 5) the final pair bound to one boot id, the boot of the return evidence
for k in final_boot=b2 boot_evid_end=b2 boot_seen=b2 final_pair=unbound boot1=; do
	base P0b; setf "$k"; sc; check 'is INCONCLUSIVE 6 && [[ $V == *"on one boot"* ]]' "P0b with $k: not one boot: $V"
done
base N2; setf final_boot=; sc; check '! [[ $V == "RETURNED PASS"* ]]' "no final pair boot recorded: $V"
# (fix2, finding 6) row 1a: "no trial boot" never without a whole E2; the pack's nonce in E2 is a trial line
r1a P0a; HANDOFF=$HOFF CLOS="closure=ok t_closure=1500 boot=$DAILYX closure_boot=c1 lk_xfer=ok lk_boot=c1 pmsg_xfer=fail pmsg_boot=c1" PMSGH=1; SE2=("${E2H[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"E2 (pmsg) is not available whole"* ]]' "1a handoff-only window, the closure's E2 transfer failed: unresolved: $V"
r1a P0a; HANDOFF=$HOFF CLOS=$CLOSE PMSGH=1; SE2=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && ! [[ $V == *"no trial boot"* ]]' "1a handoff-only window, no E2 file at all: unresolved: $V"
r1a P0a; HANDOFF=$HOFF CLOS=$CLOSE PMSGH=1; SE2=("[    1.0] panic-test: pack $N"); sc; HANDOFF=; CLOS=; PMSGH=
check '! [[ $V == *"(row 1a)"* ]] && [[ $SO == *"confirmed trial entry"* ]]' "1a: the pack's nonce in E2 (no token known) is a trial line: $V"
# (fix2, finding 3) never seen back: "no" only for deadlines up to the end of the polling
base P0a; setf back=0; setf t_back=; setf t_unseen=1500; sc; check 'is FAIL 9' "never seen back, polled past the deadline: $V"
base P0a; setf back=0; setf t_back=; setf t_unseen=1300; sc; check 'is INCONCLUSIVE 7' "never seen back, but the polling ended before the deadline: unresolved: $V"
T=fix5-score
# (fix5, item 4) E2 and E7 count only when bound to boot1 (the boot id before and after each pull agreed
# and is the return's boot)
base P0a; setf e7_boot=mismatch; sc; check 'is INCONCLUSIVE 7 && [[ $V == *"E7 two-pass"* ]] && [[ $SO == *"NOTE E7 (last_kmsg) is not bound to the return'"'"'s boot (pulled on mismatch"* ]]' "a boot change around the E7 pull: E7 is not evidence: $V"
base P0a; setf e2_boot=mismatch; sc; check 'is INCONCLUSIVE 7 && [[ $V == *"ordinary witness"* ]] && [[ $SO == *"NOTE E2 (pmsg) is not bound"* ]]' "a boot change around the E2 pull: E2 is not evidence: $V"
# Sol R2-5: E2/E7 pulled on boot A, which then reset; boot_seen, boot1, boot_evid_end and final_boot all agree on B
base P0a; setf e2_boot=a1; setf e7_boot=a1; sc; check 'is INCONCLUSIVE 7 && [[ $V == *"E7 two-pass"* ]] && [[ $V == *"ordinary witness"* ]] && [[ $SO == *"pulled on a1, the return'"'"'s boot b1"* ]]' "evidence of boot A scored with all four boot ids on B: never PASS: $V"
base P0a; setf e2_boot=; setf e7_boot=; sc; check 'is INCONCLUSIVE 7' "evidence without a recorded boot (an older facts file): not evidence: $V"
base P0a; setf boot1=; setf e2_boot=; setf e7_boot=; sc; check '! is PASS 7' "no boot1 at all: nothing bound: $V"
for st in P0b P1 P4; do base $st; setf e7_boot=b2; sc; check '! [[ $V == "RETURNED PASS"* ]]' "$st with E7 from another boot: no PASS: $V"; done
# an unbound E2/E7 is never a FAIL item either (rows 2, 3)
base P0a; setf e2_boot=a1; SE2+=("[ 140.0] trial panic reset: commit on CPU1: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0"); sc
check '! is FAIL 2 && is INCONCLUSIVE 7' "a route line in an unbound E2: not row 2's FAIL: $V"
base P0a; setf boot1=; setf e2_boot=; SE2+=("[ 140.0] trial panic reset: commit on CPU1: INFORM normal, reset-disable clear, WDT-PMU disable 0x0 mask 0x0 pend 0x0"); sc
check '! is FAIL 2' "no boot1 and no e2_boot: E2 is not bound (an empty id binds nothing): $V"
base P0b; setf e7_boot=a1; SE7=("${e7three[@]}"); sc; check '! is FAIL 3 && [[ $V == "RETURNED INCONCLUSIVE"* ]]' "three passes in an unbound E7: not row 3's FAIL: $V"
base P0a; setf e7_xfer=fail; setf e7_boot=mismatch; sc; check '[[ $SO != *"NOTE E7 (last_kmsg) is not bound"* ]]' "no binding note for a transfer that already failed: $V"
r1a P0a; HANDOFF=$HOFF CLOS=$CLOSE PMSGH=1; SE2=("${E2H[@]}"); SE1=(); setf e2_boot=; setf e7_boot=; sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"no trial boot"* ]]' "row 1a: the closure's evidence is bound to the closure's boot (lk_boot, pmsg_boot), not by e2_boot/e7_boot: $V"
T=fix6-score
# (fix6, items 1, 2) row 1a only from run-trial.sh's deadline poll: t_still at or after T_disp + 6 min (1360)
for ts in 1359 "" x; do
	r1a P0a; setf t_still=$ts; HANDOFF=$HOFF CLOS=$CLOSE PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
	check 'is INCONCLUSIVE 1a && [[ $V == *"not a deadline answer"* ]] && ! [[ $V == *"no trial boot"* ]]' "row 1a recorded with t_still '$ts' (an earlier sighting, or none): unresolved, never 'no trial boot': $V"
done
r1a P0a; setf t_still=1360; HANDOFF=$HOFF CLOS=$CLOSE PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"no trial boot"* ]]' "row 1a from the poll exactly at T_disp + 6 min: $V"
r1a P0a; setf t_still=1359; HANDOFF="${e7two[*]}" CLOS=$CLOSE; sc; HANDOFF=; CLOS=
check 'is INCONCLUSIVE 1a && [[ $SO != *"confirmed trial entry"* ]]' "an early row 1a record never goes on to rows 2-9: $V"
# (fix6, item 3) the closure's evidence bound to the closure's boot (closure_boot; lk_boot, pmsg_boot)
r1a P0a; HANDOFF=$HOFF CLOS=${CLOSE/lk_boot=c1/lk_boot=mismatch} PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && ! [[ $V == *"no trial boot"* ]] && [[ $SO == *"NOTE E7 (closure last_kmsg) is not bound to the closure'"'"'s boot (pulled on mismatch, the closure'"'"'s boot c1)"* ]]' "the closure's last_kmsg read across a boot change: not evidence: $V"
r1a P0a; HANDOFF=$HOFF CLOS=${CLOSE/pmsg_boot=c1/pmsg_boot=mismatch} PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"E2 (pmsg) is not available whole"* ]] && [[ $SO == *"NOTE E2 (closure pmsg) is not bound"* ]]' "verify and E7 on boot A, the pmsg on boot B (a reset in between): no E2, unresolved: $V"
r1a P0a; HANDOFF=$HOFF CLOS=${CLOSE/lk_boot=c1/lk_boot=c2} PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && ! [[ $V == *"no trial boot"* ]]' "the closure's last_kmsg recorded on another boot than the closure's: not evidence: $V"
r1a P0a; HANDOFF=$HOFF CLOS=${CLOSE/ closure_boot=c1/} PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"no verified fenced closure"* ]]' "a closure without its boot id (an older record): not a verified closure: $V"
r1a P0a; HANDOFF=$HOFF CLOS="${CLOSE/closure_boot=c1/closure_boot=mismatch} lk_boot=mismatch pmsg_boot=mismatch" PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && [[ $V == *"no verified fenced closure"* ]]' "a closure whose boot id is recorded as mismatch: not a verified closure: $V"
CX=${CLOSE/ lk_boot=c1/}; r1a P0a; HANDOFF=$HOFF CLOS=${CX/ pmsg_boot=c1/} PMSGH=1; SE2=("${E2H[@]}"); SE1=(); sc; HANDOFF=; CLOS=; PMSGH=
check 'is INCONCLUSIVE 1a && ! [[ $V == *"no trial boot"* ]]' "closure transfers recorded without their boot facts: not evidence: $V"
r1a P0a; HANDOFF="${e7two[*]}" CLOS=${CLOSE/lk_boot=c1/lk_boot=mismatch}; sc; HANDOFF=; CLOS=
check 'is INCONCLUSIVE 1a && [[ $SO != *"confirmed trial entry"* ]]' "an entry pass in an unbound closure window confirms nothing: $V"
r1a P1; sett t_write1=1400; HANDOFF="${e7two[*]}" CLOS=${CLOSE/pmsg_boot=c1/pmsg_boot=mismatch} PMSGH=1; SE2=("${SE2P1[@]}"); sc; HANDOFF=; CLOS=; PMSGH=
check '! [[ $V == "RETURNED PASS"* ]] && [[ $SO == *"confirmed trial entry"* ]]' "a row 1a P1 entry whose closure pmsg is unbound: no PASS: $V"
# (fix6, item 4) any recorded evidence boot mismatch: never a PASS, P0x included (P0x needs no E2)
base P0x; setf e7_boot=mismatch; sc; check 'is INCONCLUSIVE 7' "P0x with e7_boot=mismatch: not PASS (E7 missing): $V"
for kv in e2_boot=mismatch e2_boot=a1 e2_boot=; do
	base P0x; setf "$kv"; sc
	check 'is INCONCLUSIVE 7 && [[ $V == *"evidence is not bound to its boot"* ]]' "P0x with $kv: not PASS: $V"
done
base P0x; SF=("${SF[@]/e2_boot=b1/}"); sc; check 'is INCONCLUSIVE 7 && [[ $V == *"evidence is not bound to its boot"* ]]' "P0x with an E2 transfer recorded but no e2_boot: not PASS: $V"
base P0x; sc; check 'is PASS 7' "P0x with both pulls bound: PASS: $V"
base P0x; SF=("${SF[@]/e2_xfer=ok/}"); SF=("${SF[@]/e2_boot=b1/}"); sc; check 'is PASS 7' "P0x with no E2 pull recorded at all (no mismatch recorded): $V"
for st in P0a P0b P8 N1 N2 P1 P4; do base $st; setf e2_xfer=fail; setf e2_boot=mismatch; sc; check '! [[ $V == "RETURNED PASS"* ]]' "$st with a failed E2 pull across a boot change: no PASS: $V"; done
base P0b; SE7=("${e7three[@]}"); setf e2_boot=mismatch; sc; check 'is FAIL 3' "a FAIL from the bound E7 stands beside an unbound E2: $V"
# (fix5, item 5) the one readability rule: panic-score.pl --readable
printf '%s\n' "$AF0" > "$W/rd.txt"; check '[ "$(perl "$SC" --readable "$W/rd.txt")" = readable ]' "--readable: a complete after-checks file"
printf '%s\n' "${AF0/battery=Charging/battery=unreadable}" > "$W/rd.txt"; RO=$(perl "$SC" --readable "$W/rd.txt"); RRC=$?
check '[ "$RO" = "unreadable battery" ] && [ $RRC = 1 ]' "--readable: battery=unreadable is not readable (rc $RRC: $RO)"
for kv in battery= rtc_alarm_irq=maybe rtc_alrm_pending= rtc_alrm_time=7:30 rtc_alrm_date=unreadable rtc_dmesg=x e6=nomagic; do
	printf '%s\n' "$AF0" "$kv" > "$W/rd.txt"; RO=$(perl "$SC" --readable "$W/rd.txt"); check '[ "$RO" = "unreadable ${kv%%=*}" ]' "--readable: the last $kv line counts: $RO"
done
printf '%s\n' "$AF0" | sed /^e6=/d > "$W/rd.txt"; check '[ "$(perl "$SC" --readable "$W/rd.txt")" = "unreadable e6" ]' "--readable: a missing key"
check '[ "$(perl "$SC" --readable "$W/no-such-file")" = "unreadable battery" ] && ! perl "$SC" --readable "$W/no-such-file" > /dev/null && ! perl "$SC" --readable > /dev/null 2>&1' "--readable: no file, no argument"
printf '%s\r\n' "${AF0//$'\n'/$'\r\n'}" > "$W/rd.txt"; check '[ "$(perl "$SC" --readable "$W/rd.txt")" = readable ]' "--readable: CRLF lines"

# ---- panic-lib.sh ------------------------------------------------------------------------------------
PANIC_ROLLBACK=$W/rb; PANIC_LEDGER_DIR=$W/ledger; PANIC_SSH=$W/ssh; PSH=$W/ps; CYG=$W/cygpath; TOOLS=$SRC
mkdir -p "$W/rb" "$W/ledger" "$W/tmp"; export TMPDIR=$W/tmp
printf '#!/bin/bash\n[ "$1" = -w ] && shift\necho "$1"\n' > "$W/cygpath"; chmod +x "$W/cygpath"
# tiny archives: member files of known content
mkdir -p "$W/mk"; printf 'bright recovery image\n' > "$W/mk/recovery.img"; printf 'daily boot image\n' > "$W/mk/boot.img"
tar --format=ustar -cf "$W/rb/bright-recovery.tar" -C "$W/mk" recovery.img
tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/mk" boot.img
h() { sha256sum < "$1" | cut -c1-64; }
RSHA=$(h "$W/mk/recovery.img"); DSHA=$(h "$W/mk/boot.img")
mkallow() { # [mapping] [bright member sha]
	printf '# test allowlist\nbright-recovery.tar %s recovery.img %s %s RECOVERY established\ndaily-boot.tar %s boot.img %s %s BOOT %s\n' \
		"$(h "$W/rb/bright-recovery.tar")" "$(stat -c %s "$W/mk/recovery.img")" "${2:-$RSHA}" \
		"$(h "$W/rb/daily-boot.tar")" "$(stat -c %s "$W/mk/boot.img")" "$DSHA" "${1:-established}" > "$W/rb/ODIN-ALLOWLIST.txt"
	PANIC_ALLOWLIST_SHA256=$(h "$W/rb/ODIN-ALLOWLIST.txt"); PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256
}
mkallow
export PANIC_ROLLBACK PANIC_LEDGER_DIR PANIC_SSH PANIC_ALLOWLIST_SHA256
. "$SRC/panic-lib.sh"
PT_RESTORE=$RSHA; PT_BRIGHT_MEMBER=$RSHA	# the test's bright image stands in for 8763860c...
# (fix1, finding 6) the rollback dir's odin-ui.ps1 pins the allowlist digest in use: odinpin [digest]
# writes it so before each artifact check (the pin comparison has its own cases below)
odinpin() { sed "s/^\$AllowSha256 = '[0-9a-f]*'\$/\$AllowSha256 = '${1:-$PT_ALLOWLIST_SHA256}'/" "$SRC/odin-ui.ps1" > "$W/rb/odin-ui.ps1"; }
eval "orig_$(declare -f pt_check_artifacts)"
pt_check_artifacts() { odinpin; orig_pt_check_artifacts "$@"; }
T=lib-odin-pin
LIBPIN=$(sed -n 's/^PT_ALLOWLIST_SHA256=${PANIC_ALLOWLIST_SHA256:-\([0-9a-f]\{64\}\)}.*/\1/p' "$SRC/panic-lib.sh")
ODINPIN=$(sed -n "s/^\$AllowSha256 = '\([0-9a-f]\{64\}\)'\$/\1/p" "$SRC/odin-ui.ps1")
check '[ -n "$LIBPIN" ] && [ "$LIBPIN" = "$ODINPIN" ] && [ "$(grep -c "^\$AllowSha256 = " "$SRC/odin-ui.ps1")" = 1 ]' "odin-ui.ps1 pins the same allowlist digest as panic-lib.sh ('$LIBPIN' / '$ODINPIN')"
odinpin; check 'orig_pt_check_artifacts "$DSHA"' "the rollback odin-ui.ps1 with this pin: ${PT_WHY:-}"
odinpin "$A64"; check '! orig_pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"does not pin the allowlist digest"* ]]' "an odin-ui.ps1 with another pin refuses"
odinpin; printf '$AllowSha256 = '"'"'%s'"'"'\n' "$PT_ALLOWLIST_SHA256" >> "$W/rb/odin-ui.ps1"; check '! orig_pt_check_artifacts "$DSHA"' "two pin lines refuse"
odinpin; printf '$AllowSha256 = '"'"'%s'"'"'\n' "$A64" >> "$W/rb/odin-ui.ps1"; check '! orig_pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"does not pin"* ]]' "a second pin line with another digest refuses"
rm -f "$W/rb/odin-ui.ps1"; check '! orig_pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"odin-ui.ps1 is missing"* ]]' "no odin-ui.ps1 in the rollback dir refuses"
odinpin
T=lib-steps
check 'pt_is_step P0a && pt_is_step P4 && ! pt_is_step P9 && ! pt_is_step "" && ! pt_is_step "P0a P1"' "step names"
check '[ "$(pt_shape P0x)" = "no-sleep off" ] && [ "$(pt_shape N2)" = "no-sleep on" ] && [ "$(pt_shape P4)" = "s2i on" ]' "step shapes"
check '[ "$(pt_planned P0x)" = none ] && [ "$(pt_planned N1)" = arm,fire:px,fire:p1 ]' "planned writes"
check '[ "$(pt_other_nonce 0123456789abcdef)" = fedcba9876543210 ]' "N2's other nonce differs in every digit"
T=lib-manifest
mkman() { # key=value overrides ("key=" drops the key)
	perl -MJSON::PP -e '
		my %m = (step => "P0a", dtb_variant => "no-sleep", panic_reset => "off", panic_test => "on", panic_test_nonce => "'$N'",
			recovery_sha256 => "'"$(printf 'a%.0s' {1..64})"'", daily_boot_sha256 => "'"$(printf 'b%.0s' {1..64})"'",
			restore_recovery_sha256 => "'"$PT_RESTORE"'",
			kernel_commit => "'"$(printf 'c%.0s' {1..40})"'", Image_sha256 => "'"$(printf 'd%.0s' {1..64})"'", dtb_sha256 => "'"$(printf 'e%.0s' {1..64})"'",
			kernel_build_dir => "/mnt/ssd/r13-opus-out", kernel_release => "6.12.93-crownlte-diag-gf5c107e529a0",
			kernel_banner => "Linux version 6.12.93-crownlte-diag-gf5c107e529a0 (root\@gekko) # SMP PREEMPT_DYNAMIC ",
			kernel_source => "/mnt/ssd/r13-opus at '"$(printf 'c%.0s' {1..40})"'", recovery_bytes => 68149248, header_bytes_changed => [9, 595]);
		for (@ARGV) { my ($k, $v) = split /=/, $_, 2; if ($v eq "") { delete $m{$k} } else { $m{$k} = $v } }
		print JSON::PP->new->canonical->pretty->encode(\%m);' "$@" > "$W/manifest.json"
}
A64=$(printf 'a%.0s' {1..64})
mkman; check 'pt_check_manifest "$W/manifest.json" P0a $A64 && [ "$PT_NONCE" = $N ] && [ "$PT_DAILY" = "$(printf "b%.0s" {1..64})" ] && [ "$PT_SRC" = /mnt/ssd/r13-opus ] && [ "$PT_BANNER" = "Linux version 6.12.93-crownlte-diag-gf5c107e529a0 (root@gekko) # SMP PREEMPT_DYNAMIC " ]' "a good manifest: ${PT_WHY:-}"
mkman daily_boot_sha256=; check '! pt_check_manifest "$W/manifest.json" P0a $A64 && [[ $PT_WHY == *daily_boot_sha256* ]]' "refuses a pack without daily_boot_sha256"
mkman daily_boot_sha256=ABC; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses a malformed daily_boot_sha256"
mkman; check '! pt_check_manifest "$W/manifest.json" P0b $A64 && [[ $PT_WHY == *"built for step"* ]]' "refuses a pack of another step"
mkman step=P0b; check '! pt_check_manifest "$W/manifest.json" P0b $A64 && [[ $PT_WHY == *dtb_variant* ]]' "refuses a step whose shape differs"
mkman step=P4 dtb_variant=s2i panic_reset=on; check 'pt_check_manifest "$W/manifest.json" P4 $A64' "P4 shape"
mkman; check '! pt_check_manifest "$W/manifest.json" P0a $(printf "f%.0s" {1..64}) && [[ $PT_WHY == *recovery_sha256* ]]' "refuses another recovery.img"
mkman panic_test_nonce=0123; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses a bad nonce"
mkman panic_test=off; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses panic_test off"
mkman kernel_build_dir='/mnt/ssd/x;rm'; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses an unsafe build path"
mkman kernel_source="/mnt/ssd/r13-opus at $(printf '0%.0s' {1..40})"; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses a kernel_source of another commit"
mkman restore_recovery_sha256=$A64; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses another restore image"
printf 'not json' > "$W/manifest.json"; check '! pt_check_manifest "$W/manifest.json" P0a $A64' "refuses a broken manifest"
check '! pt_check_manifest "$W/none.json" P0a $A64' "refuses a missing manifest"
check '! pt_check_manifest "$W/manifest.json" P9 $A64 && [[ $PT_WHY == *"not a step"* ]]' "refuses an unknown step"
T=lib-artifacts
check 'pt_check_artifacts "$DSHA" || { echo "$PT_WHY"; false; }' "the allowlist and both tars: ${PT_WHY:-}"
check '! pt_check_artifacts "$A64" && [[ $PT_WHY == *daily_boot_sha256* ]]' "a daily-boot.tar of another BOOT"
mkallow pending; check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"mapping"*"not established"* ]]' "the boot.img -> BOOT mapping pending: refused"
mkallow; PANIC_ALLOWLIST_SHA256=$A64 PT_ALLOWLIST_SHA256=$A64; check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *pinned* ]]' "an allowlist that is not the pinned one"
mkallow; PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256
mv "$W/rb/daily-boot.tar" "$W/rb/d.x"; check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *daily-boot.tar*missing* ]]' "daily-boot.tar missing"; mv "$W/rb/d.x" "$W/rb/daily-boot.tar"
mv "$W/rb/ODIN-ALLOWLIST.txt" "$W/rb/a.x"; check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *missing* ]]' "the allowlist missing"; mv "$W/rb/a.x" "$W/rb/ODIN-ALLOWLIST.txt"
cp "$W/rb/daily-boot.tar" "$W/d.keep"; printf 'x' >> "$W/rb/daily-boot.tar"; check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"not the allowlisted"* ]]' "a changed daily-boot.tar"; cp "$W/d.keep" "$W/rb/daily-boot.tar"
tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/mk" boot.img recovery.img; mkallow; PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256
check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *member* ]]' "a two-member daily-boot.tar: $PT_WHY"
cp "$W/d.keep" "$W/rb/daily-boot.tar"; mkallow; PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256
mkallow established "$A64"; PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256; check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *bright* ]]' "bright-recovery.tar listed with another member"
mkdir -p "$W/mk2"; printf 'daily boot imagX\n' > "$W/mk2/boot.img"; tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/mk2" boot.img; mkallow
check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"member boot.img has sha256"* ]]' "a daily-boot.tar whose boot.img is not the daily image (same name and size): $PT_WHY"
cp "$W/d.keep" "$W/rb/daily-boot.tar"; mkallow
mkallow; PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256
cp "$W/rb/ODIN-ALLOWLIST.txt" "$W/al.keep"; grep -v daily "$W/al.keep" > "$W/rb/ODIN-ALLOWLIST.txt"; PT_ALLOWLIST_SHA256=$(h "$W/rb/ODIN-ALLOWLIST.txt")
check '! pt_check_artifacts "$DSHA" && [[ $PT_WHY == *"daily-boot.tar line"* ]]' "no daily-boot.tar line"
{ cat "$W/al.keep"; grep daily "$W/al.keep"; } > "$W/rb/ODIN-ALLOWLIST.txt"; PT_ALLOWLIST_SHA256=$(h "$W/rb/ODIN-ALLOWLIST.txt")
check '! pt_check_artifacts "$DSHA"' "two daily-boot.tar lines"
cp "$W/al.keep" "$W/rb/ODIN-ALLOWLIST.txt"; PT_ALLOWLIST_SHA256=$PANIC_ALLOWLIST_SHA256
T=lib-classify
o() { printf '%s\n' "$@" > "$W/c.out"; }
e() { printf '%s\n' "$@" > "$W/c.err"; }
o "arm: writing" "arm: rc=0" "[ 60.1] trial panic reset: armed token $TOK"; e
pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = armed ]' "armed: $PT_OUT"
o "arm: writing" "arm: rc=0" "[ 60.1] trial panic reset: armed token 1111111111111111"; pt_classify_arm "$W/c.out" "$W/c.err" $TOK
check '[ "$PT_OUT" = unknown ]' "armed with another token: unknown"
o "arm: writing" "arm: rc=1" "[ 60.1] trial panic reset: arm refused: not set up (-19)"; e "/system/bin/sh: printf: write error: No such device"
pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = refused ] && [ "$PT_ERRNO" = 19 ] && [ "$PT_WHYK" = "not set up" ]' "refused 19: $PT_OUT $PT_ERRNO $PT_WHYK"
e "/system/bin/sh: printf: write error: Invalid argument"; pt_classify_arm "$W/c.out" "$W/c.err" $TOK
check '[ "$PT_OUT" = unknown ]' "the shell text does not match the kernel's value: unknown"
e; pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = unknown ]' "no shell text: unknown"
o "arm: writing" "arm: rc=1"; e "No such device"; pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = unknown ]' "no kernel line: unknown"
o "arm: writing"; pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = unknown ]' "transport lost after arm: writing: unknown"
o; e; pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = unknown ]' "no output at all: unknown"
for x in "arm: boot mismatch:90" "arm: token mismatch 0 0:91" "arm: BOOT read failed:94" "arm: RECOVERY read failed:94" "arm: BOOT mismatch:92" "arm: RECOVERY mismatch:93"; do
	o "${x%:*}"; e; pt_classify_arm "$W/c.out" "$W/c.err" $TOK; check '[ "$PT_OUT" = not-sent ] && [ "$PT_CODE" = ${x##*:} ]' "not sent: ${x%:*}"
done
o "arm: BOOT mismatch" "arm: writing" "arm: rc=0" "[ 60.1] trial panic reset: armed token $TOK"; pt_classify_arm "$W/c.out" "$W/c.err" $TOK
check '[ "$PT_OUT" = unknown ]' "an exit line beside a write: unknown"
for x in "22:Invalid argument:malformed" "114:Operation already in progress:duplicate" "13:Permission denied:wrong nonce" "19:No such device:panic reset not ready"; do
	IFS=: read -r en tx why <<< "$x"
	o "pt: rc=1" "[ 61.0] panic-test: refused: $why (-$en)"; e "sh: printf: write error: $tx"; pt_classify_fire "$W/c.out" "$W/c.err"
	check '[ "$PT_OUT" = errno ] && [ "$PT_ERRNO" = $en ] && [ "$PT_WHYK" = "$why" ]' "fire errno $en: $PT_OUT $PT_ERRNO"
done
for x in "125:Operation canceled" "16:Device or resource busy" "11:Try again"; do
	o "pt: rc=1" "[ 61.0] panic-test: p4 cancelled: watchdog running" "[ 61.1] panic-test: p4 store returns (-${x%%:*})"; e "write error: ${x#*:}"; pt_classify_fire "$W/c.out" "$W/c.err"
	check '[ "$PT_OUT" = errno ] && [ "$PT_ERRNO" = ${x%%:*} ] && [ "$PT_WHYK" = "p4 store returns" ]' "p4 store returns -${x%%:*}"
done
o "pt: rc=1" "[ 61.0] panic-test: refused: malformed (-22)"; e "write error: Permission denied"; pt_classify_fire "$W/c.out" "$W/c.err"
check '[ "$PT_OUT" = unknown ]' "fire text mismatch: unknown"
o "pt: boot mismatch"; e; pt_classify_fire "$W/c.out" "$W/c.err"; check '[ "$PT_OUT" = not-sent ]' "fire boot mismatch: not sent"
o; pt_classify_fire "$W/c.out" "$W/c.err"; check '[ "$PT_OUT" = none ]' "no output (a panic took the transport): none"
o "pt: rc=0"; pt_classify_fire "$W/c.out" "$W/c.err"; check '[ "$PT_OUT" = unknown ]' "rc 0 without a kernel value: unknown"
check '[ "$(pt_errno_text 114)" = "Operation already in progress" ] && [ "$(pt_errno_text 125)" = "Operation canceled" ] && ! pt_errno_text 2 > /dev/null' "errno table"
T=lib-a93
printf 'major minor  #blocks  name\n\n   8        0  1 sda\n   8        1  1 sda1\n   8       16  1 sdb\n 8 64 1 sde\n 7 0 1 loop0\n 253 0 1 dm-0\n 252 0 1 zram0\n' > "$W/p.txt"
check 'pt_partitions_ok "$W/p.txt"' "UFS LUNs, loop, dm, zram: ${PT_WHY:-}"
printf ' 179 0 1 mmcblk1\n' >> "$W/p.txt"; check '! pt_partitions_ok "$W/p.txt" && [[ $PT_WHY == *mmcblk1* ]]' "an SD card: refused"
printf 'major\n 8 0 1 sda\n 8 80 1 sdf\n' > "$W/p.txt"; check '! pt_partitions_ok "$W/p.txt" && [[ $PT_WHY == *sdf* ]]' "an extra sd disk: refused"
printf 'major\n' > "$W/p.txt"; check '! pt_partitions_ok "$W/p.txt"' "no UFS LUN: refused"
printf '@usbdrv usb-storage\nbind\nnew_id\nuevent\n@usbabsent uas\n@usbok\n' > "$W/u.txt"; check 'pt_usb_ok "$W/u.txt"' "no bound interface"
printf '@usbdrv usb-storage\n1-1:1.0\nbind\n@usbabsent uas\n@usbok\n' > "$W/u.txt"; check '! pt_usb_ok "$W/u.txt"' "a bound usb-storage interface: refused"
printf 'bind  2-1.3:1.0  uevent\n@usbok\n' > "$W/u.txt"; check '! pt_usb_ok "$W/u.txt"' "a bound interface on one ls line: refused"
# (fix1, finding 7) a failed or unfinished enumeration is an error, never clean
printf '@usbfail usb-storage\n@usbabsent uas\n' > "$W/u.txt"; check '! pt_usb_ok "$W/u.txt" && [[ $PT_WHY == *"could not be listed"* ]]' "a driver directory that cannot be listed: refused"
printf '@usbdrv usb-storage\nbind\n@usbabsent uas\n' > "$W/u.txt"; check '! pt_usb_ok "$W/u.txt" && [[ $PT_WHY == *"did not complete"* ]]' "no @usbok (the listing ended early): refused"
: > "$W/u.txt"; check '! pt_usb_ok "$W/u.txt"' "an empty listing (the command failed): refused"
printf '@usbfail sysfs\n@usbok\n' > "$W/u.txt"; check '! pt_usb_ok "$W/u.txt"' "a fail line beside an ok line: refused"
printf '/dev/block/dm-0 / ext4 ro,seclabel 0 0\ntmpfs /dev tmpfs rw,nosuid 0 0\n/dev/block/sda25 /data f2fs ro 0 0\n' > "$W/m.txt"; check 'pt_mounts_ok "$W/m.txt"' "read-only block mounts only"
printf '/dev/block/sda25 /data f2fs rw,lazytime 0 0\n' >> "$W/m.txt"; check '! pt_mounts_ok "$W/m.txt" && [[ $PT_WHY == *sda25* ]]' "a read-write block mount: refused"
: > "$W/m.txt"; check '! pt_mounts_ok "$W/m.txt" && [[ $PT_WHY == *empty* ]]' "(fix1, finding 7) /proc/mounts read as empty: refused"
printf '@pbfail mounts\n' > "$W/m.txt"; check '! pt_mounts_ok "$W/m.txt" && [[ $PT_WHY == *"could not be read"* ]]' "(fix1) /proc/mounts unreadable: refused"
printf 'major\n 8 0 1 sda\n@pbfail partitions\n' > "$W/p.txt"; check '! pt_partitions_ok "$W/p.txt"' "(fix1) /proc/partitions read failed after a partial output: refused"
T=fix3-param
# (fix3, item 1) the LIVE raw env block at PARAM 0x700000. pblock <magic> <env0> <env2> <env4> <env0x1c>
# [<word at 0x200 + 4*29> [<header word 1>]]: one 4 KiB block, zero but for the magic at 0 and env
# words 0, 2, 4, 0x1c at 0x200 (the fixture: the phone's read-only dump of 2026-11-25 masked to just
# these, no other device data); pfile <block> <file>: a sparse PARAM image with the block at 0x700000.
pblock() { perl -e 'my @a = map { hex } @ARGV; my $b = "\0" x 4096; substr($b, 0, 4) = pack("V", $a[0]);
	substr($b, 0x200 + 4 * $_->[0], 4) = pack("V", $a[$_->[1]]) for [0, 1], [2, 2], [4, 3], [28, 4];
	substr($b, 0x200 + 4 * 29, 4) = pack("V", $a[5]) if @a > 5; substr($b, 4, 4) = pack("V", $a[6]) if @a > 6; print $b' "$@"; }
pfile() { rm -f "$2"; truncate -s $((0x700000)) "$2" && cat "$1" >> "$2"; }
# the command as the phone runs it (a POSIX sh; the PARAM node replaced by the test image)
prun() { PO=$(sh -c "${PT_PARAM_CMD//\/dev\/block\/by-name\/PARAM/$1}"); }
pblock cafe0003 0 4f4c 0 0 > "$W/pb.bin"
check '[ "$(sha256sum < "$W/pb.bin" | cut -c1-64)" = fd56bcd253f7fb35ee5970296cbc81bbbfb063f8a39fff46bf552edb65d25aa1 ]' "the fixture block equals the 2026-11-25 dump's block masked to the magic and env[0,2,4,0x1c] (sha256 on the PC)"
check '[[ $PT_PARAM_CMD == *"if=/dev/block/by-name/PARAM bs=4096 skip=1792 count=1"* ]] && [[ $PT_PARAM_CMD != *"'"'"'"* ]] && [[ $PT_PARAM_CMD != *adv-env* ]]' "one read of block 1792 (0x700000), no single quote, never adv-env.img"
pfile "$W/pb.bin" "$W/param.img"; prun "$W/param.img"
check 'pt_param_parse "$PO" && [ "$PT_E0 $PT_E2 $PT_E4 $PT_E28" = "00000000 00004f4c 00000000 00000000" ] && [ -z "$PT_PARAM_BAD" ]' "the fixture through the real command: env[0]=0 env[2]=0x4f4c env[4]=0 env[0x1c]=0 (${PT_WHY:-})"
check '[ "$(( $(sed -n 1,9p <<< "$PO" | wc -w) - 9 ))" = 33 ] && [ "$(wc -l <<< "$PO")" = 11 ] && [ "$(sed -n 1,9p <<< "$PO" | cut -d" " -f1 | tr "\n" " ")" = "0000000 0000512 0000528 0000544 0000560 0000576 0000592 0000608 0000624 " ] && [ "$(sed -n 10,11p <<< "$PO" | tr "\n" " ")" = "0004096 @dd 0 " ]' "(fix5) the command returns only the magic line and words 0..28 (33 words in 9 lines at offsets 0, 512-624), od's end offset and dd's status: $(tr "\n" "|" <<< "$PO")"
pt_param_parse "$(sed 's/$/\r/' <<< "$PO")"; check '[ $? = 0 ] && [ "$PT_E2" = 00004f4c ]' "CRLF (adb shell) output parses"
pblock cafe0003 4 4f4c 0 9 > "$W/pb2.bin"; pfile "$W/pb2.bin" "$W/param.img"; prun "$W/param.img"
check 'pt_param_parse "$PO" && [ "$PT_E0 $PT_E28" = "00000004 00000009" ]' "REBOOT_MODE 4 and FORCE_UPLOAD 9 read from the right words"
pblock cafe0003 0 4f4c 0 0 deadbeef 11111111 > "$W/pb3.bin"; pfile "$W/pb3.bin" "$W/param.img"; prun "$W/param.img"
check 'pt_param_parse "$PO" && [[ $PO != *deadbeef* ]] && [ "$PT_E28" = 00000000 ]' "the word after env[0x1c] is never read; a header word does not matter"
pblock 12345678 0 4f4c 0 0 > "$W/pb4.bin"; pfile "$W/pb4.bin" "$W/param.img"; prun "$W/param.img"
check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = magic ] && [[ $PT_WHY == *"no 0xcafe0003 magic"* ]] && [[ $PT_WHY != *12345678* ]] && [ -z "$PT_E0" ]' "another magic: refused, the value not printed ($PT_WHY)"
# the factory copy (adv-env.img) at the start of PARAM, nothing at 0x700000: refused (no magic)
{ pblock cafe0003 4 4f4c 0 0; } > "$W/pb5.bin"; truncate -s $((0x701000)) "$W/pb5.bin"; prun "$W/pb5.bin"
check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = magic ]' "a zero block at 0x700000 (only the factory copy at the start): refused"
pfile "$W/pb.bin" "$W/param.img"; truncate -s $((0x700000 + 300)) "$W/param.img"; prun "$W/param.img"
check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = short ]' "a short read (PARAM ends 300 bytes into the block): refused ($PT_WHY)"
prun "$W/no-such-param"; check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = short ] && [[ $PT_WHY == *"dd exited 1"* ]]' "an unreadable PARAM (dd fails, no data): refused ($PT_WHY)"
# (fix5, item 6) the whole 4 KiB block, and dd's own exit status
pfile "$W/pb.bin" "$W/param.img"; truncate -s $((0x700000 + 1024)) "$W/param.img"; prun "$W/param.img"
check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = short ] && [[ $PT_WHY == *"end offset is 0001024, not 4096"* ]]' "(fix5) a 1 KiB prefix of the block (dd exits 0; the old 628-byte check passed it): refused ($PT_WHY)"
pfile "$W/pb.bin" "$W/param.img"; truncate -s $((0x700000 + 4094)) "$W/param.img"; prun "$W/param.img"
check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = short ] && [[ $PT_WHY == *"end offset is 0004094"* ]]' "(fix5) the block 2 bytes short (od pads the last word: only its end offset tells): refused ($PT_WHY)"
pfile "$W/pb.bin" "$W/param.img"; truncate -s $((0x700000 + 640)) "$W/param.img"; prun "$W/param.img"
check '! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = short ]' "(fix5) 640 bytes (od line 40 is the last data line): refused ($PT_WHY)"
mkdir -p "$W/fdd"; printf '#!/bin/sh\n/bin/dd "$@"; exit 3\n' > "$W/fdd/dd"; chmod +x "$W/fdd/dd"
pfile "$W/pb.bin" "$W/param.img"; PO=$(PATH=$W/fdd:$PATH sh -c "${PT_PARAM_CMD//\/dev\/block\/by-name\/PARAM/$W/param.img}")
check '[[ $PO == *"@dd 3" ]] && [ "$(wc -l <<< "$PO")" = 11 ] && ! pt_param_parse "$PO" && [ "$PT_PARAM_BAD" = short ] && [[ $PT_WHY == *"dd exited 3"* ]] && [ -z "$PT_E0" ]' "(fix5) the whole block read, but dd exits 3: refused ($PT_WHY)"
pfile "$W/pb.bin" "$W/param.img"; prun "$W/param.img"; PO0=$PO
check '! pt_param_parse "$(sed \$d <<< "$PO0")" && [[ $PT_WHY == *"no exit status of dd"* ]]' "(fix5) no dd status line: refused"
check '! pt_param_parse "$(sed "s/^@dd 0$/@dd 0x/" <<< "$PO0")" && ! pt_param_parse "$(sed "s/^0004096$/0004095/" <<< "$PO0")" && ! pt_param_parse "$(sed "s/^0004096$/0004096 x/" <<< "$PO0")" && ! pt_param_parse "$(sed "10d" <<< "$PO0")"' "(fix5) a malformed status, another end offset, a malformed or missing end offset line: refused"
check '[ "$(sed -n 10p <<< "$PO0")" = 0004096 ] && pt_param_parse "$(sed "s/^0004096$/4096/" <<< "$PO0")"' "(fix5) the end offset is read as a number (its width is od's)"
check '! pt_param_parse "$(sed "2s/^0000512/0000528/" <<< "$PO0")" && [[ $PT_WHY == *"od line 2 is not at its offset"* ]] && ! pt_param_parse "$(sed "1s/^0000000/0000016/" <<< "$PO0")" && ! pt_param_parse "$(sed "9s/^0000624/0000640/" <<< "$PO0")"' "(fix5) a data line at another offset (not od line 1, 33-40): refused"
check '! pt_param_parse "$(sed "1i 0000000 00000000 00000000 00000000 00000000" <<< "$PO0")" && ! pt_param_parse "$(sed "10a 0000640" <<< "$PO0")" && [[ $PT_WHY == *"12 lines; 11 expected"* ]]' "(fix5) an extra data line; an extra line after the end offset: refused"
cp "$W/pb.bin" "$W/pb6.bin"; perl -e 'print pack("V", 0xdeadbeef)' | dd of="$W/pb6.bin" bs=1 seek=4092 conv=notrunc 2>/dev/null; pfile "$W/pb6.bin" "$W/param.img"; prun "$W/param.img"
check 'pt_param_parse "$PO" && [[ $PO != *deadbeef* ]]' "(fix5) the block's last words never come over (no content beyond words 0..28)"
pw=$(printf '%08x ' 0 3 0x4f4c 0 0 0 0 0 0 0 0x55ff 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 9)
check '! pt_param_parse "$pw"' "fix2's 29-word adv-env output: refused"
pfile "$W/pb.bin" "$W/param.img"; prun "$W/param.img"; PO0=$PO
check '! pt_param_parse "$PO0'$'\n'' 00000000" && ! pt_param_parse "$(sed 1d <<< "$PO0")" && ! pt_param_parse "$(sed "1s/ [0-9a-f]*$//" <<< "$PO0")"' "an extra line, a missing magic line, a 3-word first line: refused"
check '! pt_param_parse "$(sed "5s/ [0-9a-f]*$/ zzzzzzzz/" <<< "$PO0")" && ! pt_param_parse "$(sed "9s/$/ 00000000/" <<< "$PO0")" && ! pt_param_parse "$(sed "1s/cafe0003/CAFE0003/" <<< "$PO0")"' "a non-hex word, a 2-word last line, upper case: refused"
check '! pt_param_parse "$(sed "1s/ [0-9a-f]*$//; 2s/^/ 00000000/" <<< "$PO0")" && [[ $PT_WHY == *"od line 1 has 3 words"* ]]' "33 words in 9 lines but not in od's layout (a word moved from line 1 to line 2): refused"
T=lib-ledger
# the fake powershell runs panic-ledger.ps1's contract (CreateNew = noclobber; append = existing only)
cat > "$W/ps" <<'EOF'
#!/bin/bash
f=; a=; d=; n=; l=
while [ $# -gt 0 ]; do case "$1" in -File) f=$2; shift ;; -Action) a=$2; shift ;; -Dir) d=$2; shift ;; -Nonce) n=$2; shift ;; -Line) l=$2; shift ;; esac; shift; done
case "$f" in *panic-ledger.ps1) ;; *) echo "unexpected $f"; exit 9 ;; esac
[ -e "${LEDGER_FAIL:-/nonexistent}" ] && { echo "refused: forced"; exit 3; }
[ -e "${LEDGER_FAIL_INTENT:-/nonexistent}" ] && [[ $l == *" intent "* ]] && { echo "refused: forced"; exit 3; }
[ -d "$d" ] || { echo "refused: no dir"; exit 3; }
if [ "$a" = reserve ]; then ( set -C; printf '%s\n' "$l" > "$d/$n" ) 2>/dev/null || { echo "refused: reserved"; exit 3; }
elif [ "$a" = verdict ]; then [ -f "$d/$n" ] || { echo "refused: no reservation"; exit 3; }	# (fix1) CreateNew beside it
	( set -C; printf '%s\n' "$l" > "$d/$n.verdict" ) 2>/dev/null || { echo "refused: recorded"; exit 3; }; echo ok; exit 0
else [ -f "$d/$n" ] || { echo "refused: none"; exit 3; }; printf '%s\n' "$l" >> "$d/$n"; fi
[ -e "${LEDGER_NOREADBACK:-/nonexistent}" ] && { printf 'x\n' >> "$d/$n"; }
echo ok
EOF
chmod +x "$W/ps"
check 'pt_reserve $N $A64 P8 && grep -qE "^[0-9T:-]+Z $A64 $N P8 arm,fire:p1-after-refusal\$" "$W/ledger/$N"' "the reservation line: $(cat "$W/ledger/$N" 2>/dev/null)"
check '! pt_reserve $N $A64 P8 && [[ $PT_WHY == *already*reserved* ]]' "a second reservation of the nonce: refused"
check 'pt_ledger $N binding b0 $TOK rel && [ "$(wc -l < "$W/ledger/$N")" = 2 ] && tail -1 "$W/ledger/$N" | grep -q " binding b0 $TOK rel$"' "an appended line"
check '! pt_ledger 1111111111111111 binding x' "append to an unreserved nonce: refused"
: > "$W/noreadback"; check '! LEDGER_NOREADBACK=$W/noreadback pt_ledger $N outcome x && [[ $PT_WHY == *"read back"* ]]' "a line that does not read back"
rm -rf "$W/ledger2"; check '! PT_LEDGER=$W/ledger2 pt_reserve 2222222222222222 $A64 P0a && [ ! -e "$W/ledger2" ] && [[ $PT_WHY == *"does not exist"* ]]' "the ledger directory is never created"
T=lib-record
# (fix1, finding 1) the scored verdict, written once beside its reservation
check 'pt_record $N P8 $A64 PASS INCONCLUSIVE $A64 /c/trial/p8 && grep -qE "^[0-9T:-]+Z verdict P8 $N $A64 RETURNED PASS CAUSE INCONCLUSIVE after $A64 dir /c/trial/p8\$" "$W/ledger/$N.verdict"' "the verdict record beside the reservation, (fix2) with the after-checks sha256 and the trial dir: $(cat "$W/ledger/$N.verdict" 2>/dev/null)"
check '! pt_record $N P8 $A64 FAIL FAIL - /c/trial/p8 && grep -q "RETURNED PASS" "$W/ledger/$N.verdict" && [ "$(wc -l < "$W/ledger/$N.verdict")" = 1 ]' "written once: a second record is refused and changes nothing"
check '! pt_record 3333333333333333 P0a $A64 PASS INCONCLUSIVE - /c/t && [ ! -e "$W/ledger/3333333333333333.verdict" ]' "no record without a reservation"
T=lib-gate
# (fix1, finding 1) the series gate from the ledger: the A10.2 order, latest result PASS, no override
GL=$W/gl; rm -rf "$GL"; mkdir -p "$GL"
gres() { # <nonce> <step> <utc> [RETURNED]: a reservation and, with a verdict, its record ((fix2) after
	# GAFTER, default -; dir GDIR, default -)
	printf '%s %s %s %s arm\n' "$3" "$A64" "$1" "$2" > "$GL/$1"
	[ -z "${4:-}" ] || printf '%s verdict %s %s %s RETURNED %s CAUSE %s after %s dir %s\n' "$3" "$2" "$1" "$A64" "$4" "$([ "$4" = FAIL ] && echo FAIL || echo INCONCLUSIVE)" "${GAFTER:--}" "${GDIR:--}" > "$GL/$1.verdict"
}
gate() { PT_LEDGER=$GL pt_gate "$1"; }
check 'gate P0a' "an empty ledger: P0a may run: ${PT_WHY:-}"
check '! gate P0x && [[ $PT_WHY == *"no P0a run"* ]]' "P0x before any P0a: refused"
check '! gate P4' "P4 first: refused"
check '! gate P9' "an unknown step: refused"
gres 1000000000000001 P0a 2026-11-26T01:00:00Z INCONCLUSIVE
check '! gate P0x && [[ $PT_WHY == *P0a*INCONCLUSIVE* ]]' "P0x after an INCONCLUSIVE P0a: refused"
gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check 'gate P0x' "P0x after a P0a PASS: ${PT_WHY:-}"
check '! gate P0b && [[ $PT_WHY == *P0x* ]]' "P0b before P0x: refused (out of order)"
gres 1000000000000002 P0x 2026-11-26T02:00:00Z PASS; gres 1000000000000003 P0b 2026-11-26T03:00:00Z PASS; gres 1000000000000004 P8 2026-11-26T04:00:00Z PASS
check 'gate N1' "N1 after P8 PASS: ${PT_WHY:-}"
check '! gate N2 && [[ $PT_WHY == *N1* ]]' "N2 without N1 (A10.2 order): refused"
check '! gate P1' "P1 without N1 and N2: refused"
gres 1000000000000005 N1 2026-11-26T05:00:00Z PASS; gres 1000000000000006 N2 2026-11-26T06:00:00Z INCONCLUSIVE
check '! gate P1 && [[ $PT_WHY == *N2*INCONCLUSIVE* ]]' "P1 after an INCONCLUSIVE N2: refused"
check 'gate N2' "N2 may run again"
gres 1000000000000007 N2 2026-11-26T07:00:00Z PASS
# (fix2, finding 4) P1 needs the A9.3 baseline of the P0a PASS that opened the gate (its record: none)
check '! gate P1 && [[ $PT_WHY == *"A9.3 baseline of the P0a PASS 1000000000000011"* ]] && gate P0a' "P1 after a later N2 PASS, but the P0a record names no baseline: refused; an earlier step may run again: ${PT_WHY:-}"
mkdir -p "$W/p0a/panic"; printf '%s\n' "$AF0" > "$W/p0a/panic/after-checks.txt"; P0AS=$(sha256sum < "$W/p0a/panic/after-checks.txt" | cut -c1-64)
GAFTER=$P0AS GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check 'gate P1 && [ "$PT_P0A_NONCE $PT_P0A_AFTER $PT_P0A_DIR" = "1000000000000011 $P0AS $W/p0a" ]' "P1 with the P0a PASS's baseline: ${PT_WHY:-}"
check '! gate P4 && [[ $PT_WHY == *P1* ]]' "P4 without a P1 PASS: refused"
printf 'battery=Charging\n' >> "$W/p0a/panic/after-checks.txt"
check '! gate P1 && [[ $PT_WHY == *"stale or changed"* ]]' "a baseline file changed since its record (a stale attempt): refused: ${PT_WHY:-}"
printf '%s\n' "${AF0/rtc_dmesg=0/rtc_dmesg=unreadable}" > "$W/p0a/panic/after-checks.txt"; P0AU=$(sha256sum < "$W/p0a/panic/after-checks.txt" | cut -c1-64)
GAFTER=$P0AU GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check '! gate P1 && [[ $PT_WHY == *"no readable rtc_dmesg"* ]]' "a baseline with an unreadable value (P1 could never PASS): refused: ${PT_WHY:-}"
# (fix5, item 5; Sol R2-4) battery=unreadable passed the shell's own copy of the rule: the gate now uses the scorer's
printf '%s\n' "${AF0/battery=Charging/battery=unreadable}" > "$W/p0a/panic/after-checks.txt"; P0AU=$(sha256sum < "$W/p0a/panic/after-checks.txt" | cut -c1-64)
GAFTER=$P0AU GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check '! gate P1 && [[ $PT_WHY == *"no readable battery (panic-score.pl'"'"'s rule)"* ]]' "(fix5) a baseline with battery=unreadable: refused (the scorer would reject it): ${PT_WHY:-}"
check '! gate P4' "and P4"
printf '%s\n' "$AF0" "e6=nomagic" > "$W/p0a/panic/after-checks.txt"; P0AU=$(sha256sum < "$W/p0a/panic/after-checks.txt" | cut -c1-64)
GAFTER=$P0AU GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check '! gate P1 && [[ $PT_WHY == *"no readable e6"* ]]' "(fix5) the last line of a key counts (e6=nomagic after e6=0): ${PT_WHY:-}"
GAFTER=$P0AS GDIR=$W/p0a-gone gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check '! gate P1 && [[ $PT_WHY == *missing* ]]' "a baseline file that is gone: refused"
printf '%s\n' "$AF0" > "$W/p0a/panic/after-checks.txt"; GAFTER=$P0AS GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
GAFTER=$A64 GDIR=$W/p0a gres 10000000000000ff P0a 2026-11-26T01:10:00Z INCONCLUSIVE
check 'gate P1 && [ "$PT_P0A_NONCE" = 1000000000000011 ]' "the baseline is the latest P0a's (the PASS), not an earlier attempt's (listed after it)"
rm -f "$GL/10000000000000ff" "$GL/10000000000000ff.verdict"
sed -i 's/ dir .*$//' "$GL/1000000000000011.verdict"; check '! gate P0x && [[ $PT_WHY == *"not well formed"* ]]' "(fix2) a verdict record without after/dir (the old form) refuses"
GAFTER=$P0AS GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
sed -i 's# dir .*$# dir C:\\x#' "$GL/1000000000000011.verdict"; check '! gate P0x' "a record dir that is not an absolute POSIX path refuses"
GAFTER=$P0AS GDIR=$W/p0a gres 1000000000000011 P0a 2026-11-26T01:30:00Z PASS
check 'gate P1' "restored: ${PT_WHY:-}"
gres 1000000000000008 P0b 2026-11-26T08:00:00Z FAIL
check '! gate P1 && [[ $PT_WHY == *P0b*FAIL* ]]' "a later FAIL of an earlier step (P0b) closes every later step"
gres 1000000000000009 P0b 2026-11-26T09:00:00Z PASS
check 'gate P1' "a later P0b PASS opens them again: ${PT_WHY:-}"
gres 100000000000000a P0b 2026-11-26T10:00:00Z
check '! gate P1 && [[ $PT_WHY == *P0b*INCONCLUSIVE* ]]' "a later attempt never scored (no verdict record) counts as INCONCLUSIVE"
rm -f "$GL/100000000000000a"
gres 100000000000000b P0b 2026-11-26T09:00:00Z INCONCLUSIVE
check '! gate P1' "two attempts in the same second: the non-PASS counts"
rm -f "$GL/100000000000000b" "$GL/100000000000000b.verdict"
check 'gate P1' "back to the P0b PASS: ${PT_WHY:-}"
echo x > "$GL/desktop.ini"; check '! gate P1 && [[ $PT_WHY == *unexpected* ]]' "an unexpected ledger entry refuses"; rm -f "$GL/desktop.ini"
printf 'x\n' > "$GL/2000000000000000.verdict"; check '! gate P1 && [[ $PT_WHY == *"without its reservation"* ]]' "a verdict record without its reservation refuses"; rm -f "$GL/2000000000000000.verdict"
printf 'garbage\n' > "$GL/3000000000000000"; check '! gate P1 && [[ $PT_WHY == *"not well formed"* ]]' "a malformed reservation refuses"; rm -f "$GL/3000000000000000"
cp "$GL/1000000000000007.verdict" "$W/v.keep"
sed -i 's/ N2 / P1 /' "$GL/1000000000000007.verdict"; check '! gate P1 && [[ $PT_WHY == *"does not match"* ]]' "a verdict record of another step than its reservation refuses"
cp "$W/v.keep" "$GL/1000000000000007.verdict"; sed -i 's/RETURNED PASS/RETURNED PASSED/' "$GL/1000000000000007.verdict"; check '! gate P1' "a malformed RETURNED refuses"
cp "$W/v.keep" "$GL/1000000000000007.verdict"; cat "$W/v.keep" >> "$GL/1000000000000007.verdict"; check '! gate P1' "a verdict record of two lines refuses"
cp "$W/v.keep" "$GL/1000000000000007.verdict"; check 'gate P1' "restored: ${PT_WHY:-}"
T=lib-check-pack
# the fake ssh: the remote script, decoded and checked, then a canned checker result (SSH_MODE)
cat > "$W/ssh" <<'EOF'
#!/bin/bash
args=("$@"); host=${args[2]}; cmd=${args[3]}
echo "$host" > "$SSHLOG.host"; printf '%s' "$cmd" > "$SSHLOG.cmd"
tar -tf - > "$SSHLOG.in" 2>/dev/null
b64=${cmd#*echo }; b64=${b64%% |*}; printf '%s' "$b64" | base64 -d > "$SSHLOG.script" 2>/dev/null
case "${SSH_MODE:-pass}" in
pass) printf 'PASS   S1 x\r\nPASS   S4 y\r\nRESULT PASS\r\n@checker-rc 0\r\n'; exit 0 ;;
fail) printf 'PASS   S1 x\nFAIL   S2 marker\nRESULT FAIL\n@checker-rc 1\n'; exit 1 ;;
liar) printf 'FAIL   S2 marker\nRESULT PASS\n@checker-rc 0\n'; exit 0 ;;
noresult) printf '@checker-rc 0\n'; exit 0 ;;
error) printf 'ERROR checker sha256 1234\n'; exit 2 ;;
down) exit 255 ;;
esac
EOF
chmod +x "$W/ssh"; export SSHLOG=$W/sshlog
mkdir -p "$W/td"; printf 'img' > "$W/td/recovery.img"; mkman; cp "$W/manifest.json" "$W/td/"; pt_check_manifest "$W/td/manifest.json" P0a $A64
check 'pt_check_pack "$W/td" P0a $A64 "$W/td/chk.log"' "the check passes: $PT_WHY"
check 'grep -qx "pack/recovery.img" "$SSHLOG.in" && grep -qx "pack/manifest.json" "$SSHLOG.in" && grep -qx "ledger/$N" "$SSHLOG.in"' "this pack's bytes and the ledger's names go to gekko: $(tr '\n' ' ' < "$SSHLOG.in")"
check 'grep -q -- "--step \"\$step\"" "$SSHLOG.script" && grep -q "panic-check P0a $A64 /mnt/ssd/r13-opus-out /mnt/ssd/r13-opus $(printf "c%.0s" {1..40}) $(printf "e%.0s" {1..64}) $PT_CHECKER_COMMIT $PT_CHECKER_SHA256 /mnt/ssd/r13-opus" "$SSHLOG.cmd"' "the step, digests, paths and the pinned checker reach the remote script"
check 'grep -q "rm -rf -- " "$SSHLOG.script" && grep -q "mktemp -d /dev/shm/panic-check" "$SSHLOG.script" && bash -n "$SSHLOG.script"' "the remote script is private, cleaned up and parses"
check 'pt_check_pack "$W/td" P8 $A64 "$W/td/chk.log" && grep -q "panic-check P8 $A64 " "$SSHLOG.cmd"' "the step named on the command line reaches the checker"
check '[ "$PT_CHECKER_COMMIT" = 6f42e71f7dc6a3c52122fbf2b02c9197181dba9c ] && [ "$PT_CHECKER_SHA256" = 7b7c08f030770a830641fb0ac81fb47032a45a56b96519bb94cf88ae3d06a476 ] && [ "$PT_GEKKO" = root@10.0.1.7 ] && [ "$PT_CHECKER_WAIVE" = drivers/cpuidle/cpuidle-exynos9810.c:e9810_restart_nb ]' "the checker pins (6f42e71f7, 7b7c08f0) and the reviewed waiver"
check 'grep -q "drivers/cpuidle/cpuidle-exynos9810.c:e9810_restart_nb" "$SSHLOG.cmd" && grep -q -- "--waive" "$SSHLOG.script"' "the waiver reaches the checker"
for m in fail liar noresult error down; do SSH_MODE=$m; check '! SSH_MODE=$m pt_check_pack "$W/td" P0a $A64 "$W/td/chk.log"' "checker result '$m' refuses"; done
unset SSH_MODE

# ---- the device-side commands on a fake device -----------------------------------------------------------
DB=$W/devbin
mkdev() { # a fresh device tree each time (Windows may still hold a deleted one)
	DEVN=$((${DEVN:-0} + 1)); DEV=$W/dev.$DEVN; export DEV; PT_ROOT=$DEV
	mkdir -p "$DEV/proc/sys/kernel/random" "$DEV/proc/device-tree/chosen" "$DEV/dev/block" "$DEV/sys/kernel/crownlte_trial_panic_reset" \
		"$DEV/sys/kernel/crownlte_panic_test" "$DEV/sys/class/block/sda10" "$DEV/sys/class/block/sda11" "$DEV/sys/class/block/sda" "$DEV/sys/class/power_supply/battery" "$DEV/st" \
		"$DEV/sys/bus/platform"
	echo 11111111-2222-3333-4444-555555555555 > "$DEV/proc/sys/kernel/random/boot_id"
	printf '%s\0' $N > "$DEV/proc/device-tree/chosen/crownlte,panic-test-nonce"
	printf 'Linux version 6.12.93-crownlte-diag-gf5c107e529a0 (root@gekko) # SMP PREEMPT_DYNAMIC \n' > "$DEV/proc/version"
	printf 'major minor  #blocks  name\n\n   8 0 1 sda\n   8 10 1 sda10\n   8 11 1 sda11\n' > "$DEV/proc/partitions"
	printf '/dev/block/sda25 /data f2fs ro 0 0\n' > "$DEV/proc/mounts"
	head -c 8192 /dev/urandom > "$DEV/dev/block/sda10"; head -c 12288 /dev/urandom > "$DEV/dev/block/sda11"
	printf 'MAJOR=8\nMINOR=10\nDEVNAME=sda10\nDEVTYPE=partition\nPARTNAME=BOOT\n' > "$DEV/sys/class/block/sda10/uevent"; echo 16 > "$DEV/sys/class/block/sda10/size"
	printf 'MAJOR=8\nMINOR=11\nDEVNAME=sda11\nDEVTYPE=partition\nPARTNAME=RECOVERY\n' > "$DEV/sys/class/block/sda11/uevent"; echo 24 > "$DEV/sys/class/block/sda11/size"
	printf 'MAJOR=8\nMINOR=0\nDEVNAME=sda\nDEVTYPE=disk\n' > "$DEV/sys/class/block/sda/uevent"; echo 1000 > "$DEV/sys/class/block/sda/size"
	echo Charging > "$DEV/sys/class/power_supply/battery/status"
	: > "$DEV/sys/kernel/crownlte_trial_panic_reset/arm"; : > "$DEV/sys/kernel/crownlte_panic_test/fire"
	printf '[    0.900000] panic-test: pack %s\n[    1.000000] trial panic reset: not ready: no gate token %s\n' $N $TOK > "$DEV/st/dmesg"
	echo 0 > "$DEV/st/uid"; : > "$DEV/st/adb.log"
	DBOOT=$(h "$DEV/dev/block/sda10"); DREC=$(h "$DEV/dev/block/sda11")
}
# the device's commands: dmesg (the kernel's answer to a write comes from st/arm_reply or st/fire_reply),
# uname, id; everything else is the host's
mkdir -p "$DB"
cat > "$DB/dmesg" <<'EOF'
#!/bin/bash
cat "$DEV/st/dmesg"
for k in arm fire; do
	f=$DEV/sys/kernel/crownlte_trial_panic_reset/arm; [ $k = fire ] && f=$DEV/sys/kernel/crownlte_panic_test/fire
	{ [ -s "$f" ] || [ -e "$DEV/st/${k}_tried" ]; } && [ -e "$DEV/st/${k}_reply" ] && cat "$DEV/st/${k}_reply"
done
exit 0
EOF
printf '#!/bin/bash\necho 6.12.93-crownlte-diag-gf5c107e529a0\n' > "$DB/uname"
printf '#!/bin/bash\ncat "$DEV/st/uid"\n' > "$DB/id"
# (fix1) ls fails while st/ls_fail exists (a driver directory that cannot be listed); (fix2) or, with
# st/ls_fail_on, only for the directory it names (a subtree that cannot be traversed)
printf '#!/bin/bash\n[ -e "$DEV/st/ls_fail" ] && exit 2\n[ -e "$DEV/st/ls_fail_on" ] && [ "${!#}" = "$(cat "$DEV/st/ls_fail_on")" ] && { echo "ls: ${!#}: Permission denied" >&2; exit 1; }\nexec %s "$@"\n' "$(command -v ls)" > "$DB/ls"
# dd: O_DIRECT is refused (as on tmpfs) unless st/direct_ok, then taken as a plain read; every call is
# logged (st/dd.log). The same on every host: Windows' own O_DIRECT is not the phone's.
cat > "$DB/dd" <<'EOF'
#!/bin/bash
echo "$*" >> "$DEV/st/dd.log"
a=(); d=0; for x; do [ "$x" = iflag=direct ] && { d=1; continue; }; a+=("$x"); done
[ "$d" = 1 ] && [ ! -e "$DEV/st/direct_ok" ] && { echo "dd: failed to open: Invalid argument" >&2; exit 1; }
exec /usr/bin/dd "${a[@]}"
EOF
chmod +x "$DB"/*
# run a device script as the trial's shell would: the write's errno is the kernel's (st/<k>_errno,
# modelled by making the sysfs file a directory and putting the matching text on stderr)
devrun() { # <script> -> $W/d.out $W/d.err, DRC
	PATH=$DB:/usr/bin:/bin ${DEVSH:-bash} -c "$1" > "$W/d.out" 2> "$W/d.err"; DRC=$?
}
T=dev-arm
mkdev
devrun "$(pt_arm_script 11111111-2222-3333-4444-555555555555 "not ready: no gate" $TOK "$DBOOT" "$DREC")"
check '[ $DRC = 0 ] && grep -qx "arm: writing" "$W/d.out" && grep -qx "arm: rc=0" "$W/d.out" && [ "$(cat "$DEV/sys/kernel/crownlte_trial_panic_reset/arm")" = $TOK ]' "the arm command writes the token last (rc $DRC): $(tr '\n' '|' < "$W/d.out") $(tr '\n' '|' < "$W/d.err")"
check '! grep -q "arm: BOOT\|arm: RECOVERY\|mismatch" "$W/d.out"' "both slots matched"
mkdev; devrun "$(pt_arm_script 99999999-2222-3333-4444-555555555555 "not ready: no gate" $TOK "$DBOOT" "$DREC")"
check '[ $DRC = 90 ] && grep -qx "arm: boot mismatch" "$W/d.out" && [ ! -s "$DEV/sys/kernel/crownlte_trial_panic_reset/arm" ]' "boot mismatch: exit 90, nothing written"
B1=11111111-2222-3333-4444-555555555555
armrun() { devrun "$(pt_arm_script $B1 "${SLA:-not ready: no gate}" ${TOKA:-$TOK} "${DBA:-$DBOOT}" "${DRA:-$DREC}")"; }
mkdev; SLA=standby armrun; check '[ $DRC = 91 ] && grep -qx "arm: token mismatch 1 0" "$W/d.out"' "the mode's setup line missing: exit 91"
mkdev; TOKA=1111111111111111 armrun; check '[ $DRC = 91 ]' "another token: exit 91"
mkdev; printf '[ 1.1] trial panic reset: standby token %s\n' $TOK >> "$DEV/st/dmesg"; armrun; check '[ $DRC = 91 ] && grep -qx "arm: token mismatch 2 1" "$W/d.out"' "two setup-outcome lines: exit 91"
mkdev; printf '[ 1.0] trial panic reset: not ready: no gate token %sx\n' $TOK > "$DEV/st/dmesg.2"; cat "$DEV/st/dmesg.2" > "$DEV/st/dmesg"; armrun; check '[ $DRC = 91 ]' "a longer token: exit 91"
mkdev; : > "$DEV/st/direct_ok"; armrun; check '[ $DRC = 0 ] && grep -qx "arm: rc=0" "$W/d.out" && grep -q "^if=$DEV/dev/block/sda10 bs=1048576 iflag=direct$" "$DEV/st/dd.log" && grep -q "^if=$DEV/dev/block/sda11 bs=1048576 iflag=direct$" "$DEV/st/dd.log"' "O_DIRECT for both full reads when dd takes it: $(tr "\n" "|" < "$DEV/st/dd.log")"
mkdev; armrun; check '[ $DRC = 0 ] && grep -q "^if=$DEV/dev/block/sda10 bs=1048576$" "$DEV/st/dd.log"' "a plain full read when dd refuses O_DIRECT: $(tr "\n" "|" < "$DEV/st/dd.log")"
mkdev; DBA=$A64 armrun; check '[ $DRC = 92 ] && grep -qx "arm: BOOT mismatch" "$W/d.out" && [ ! -s "$DEV/sys/kernel/crownlte_trial_panic_reset/arm" ]' "BOOT mismatch: exit 92"
mkdev; DRA=$A64 armrun; check '[ $DRC = 93 ] && grep -qx "arm: RECOVERY mismatch" "$W/d.out"' "RECOVERY mismatch: exit 93"
mkdev; DBA=$A64 sed -i 's/PARTNAME=RECOVERY/PARTNAME=RECOVERYX/' "$DEV/sys/class/block/sda11/uevent"; DBA=$A64 armrun
check '[ $DRC = 94 ] && grep -qx "arm: RECOVERY read failed" "$W/d.out"' "both slots read before either is compared (BOOT wrong, RECOVERY unreadable: 94)"
mkdev; cp "$DEV/sys/class/block/sda10/uevent" "$DEV/sys/class/block/sda10/size" "$DEV/sys/class/block/sda/"; armrun; check '[ $DRC = 94 ] && grep -qx "arm: BOOT read failed" "$W/d.out"' "PARTNAME=BOOT twice: exit 94"
mkdev; echo 17 > "$DEV/sys/class/block/sda10/size"; armrun; check '[ $DRC = 94 ]' "a short read (size larger than the bytes read): exit 94"
mkdev; echo 15 > "$DEV/sys/class/block/sda10/size"; armrun; check '[ $DRC = 94 ]' "more bytes than the partition size: exit 94"
mkdev; rm "$DEV/dev/block/sda10"; armrun; check '[ $DRC = 94 ]' "no device node: exit 94"
mkdev; sed -i 's/DEVNAME=sda10/DEVNAME=..\/x/' "$DEV/sys/class/block/sda10/uevent"; armrun; check '[ $DRC = 94 ]' "a DEVNAME with a path: exit 94"
mkdev; rm -f "$DEV/sys/kernel/crownlte_trial_panic_reset/arm"; mkdir "$DEV/sys/kernel/crownlte_trial_panic_reset/arm"
printf '[ 60.0] trial panic reset: arm refused: not set up (-19)\n' > "$DEV/st/arm_reply"; : > "$DEV/st/arm_tried"; armrun
check '[ $DRC = 0 ] && grep -qx "arm: writing" "$W/d.out" && grep -q "^arm: rc=[1-9]" "$W/d.out" && grep -q "arm refused: not set up (-19)" "$W/d.out"' "a refused write: rc non-zero, the kernel's line in the tail: $(tr '\n' '|' < "$W/d.out")"
# the same commands under a second POSIX shell without bash extensions (dash, where the host has it;
# no pipefail there: the byte count still refuses a short read). busybox sh is not used: its applets
# would bypass the fake device's commands.
if command -v dash > /dev/null 2>&1; then
	T=dev-arm-dash
	mkdev; DEVSH=dash armrun; check '[ $DRC = 0 ] && grep -qx "arm: rc=0" "$W/d.out" && [ "$(cat "$DEV/sys/kernel/crownlte_trial_panic_reset/arm")" = $TOK ]' "dash: the arm command (rc $DRC): $(tr "\n" "|" < "$W/d.out") $(tr "\n" "|" < "$W/d.err")"
	mkdev; : > "$DEV/st/direct_ok"; DEVSH=dash armrun; check '[ $DRC = 0 ] && grep -qx "arm: rc=0" "$W/d.out"' "dash: with O_DIRECT"
	mkdev; DEVSH=dash DRA=$A64 armrun; check '[ $DRC = 93 ]' "dash: RECOVERY mismatch (rc $DRC)"
	mkdev; echo 17 > "$DEV/sys/class/block/sda10/size"; DEVSH=dash armrun; check '[ $DRC = 94 ]' "dash: a short read (rc $DRC)"
	mkdev; DEVSH=dash devrun "$(pt_fire_script $B1 "$N p1")"; check '[ $DRC = 0 ] && grep -qx "pt: rc=0" "$W/d.out"' "dash: a fire write"
fi
T=dev-fire
mkdev; devrun "$(pt_fire_script $B1 "$N p1")"
check '[ $DRC = 0 ] && grep -qx "pt: rc=0" "$W/d.out" && [ "$(cat "$DEV/sys/kernel/crownlte_panic_test/fire")" = "$N p1" ]' "a fire write: the payload exactly"
mkdev; devrun "$(pt_fire_script 99999999-2222-3333-4444-555555555555 "$N p1")"
check '[ $DRC = 90 ] && grep -qx "pt: boot mismatch" "$W/d.out" && [ ! -s "$DEV/sys/kernel/crownlte_panic_test/fire" ]' "fire boot mismatch: exit 90, nothing written"
T=fix2-usb
# (fix2, finding 7) pt_usb_sh on a fake sysfs: @usbok only from a positive, complete enumeration
usbrun() { devrun "$(pt_usb_sh)"; cp "$W/d.out" "$W/u.txt"; }
UD=sys/bus/usb/drivers
mkdev; usbrun; check 'grep -qx "@usbabsent usb" "$W/u.txt" && grep -qx @usbok "$W/u.txt" && pt_usb_ok "$W/u.txt"' "no USB bus (a complete listing of /sys/bus): clean: $(tr '\n' '|' < "$W/u.txt")"
mkdev; mkdir -p "$DEV/$UD/usb-storage" "$DEV/$UD/uas" "$DEV/$UD/hub"; : > "$DEV/$UD/usb-storage/bind"; usbrun
check 'pt_usb_ok "$W/u.txt" && grep -qx "@usbdrv usb-storage" "$W/u.txt" && grep -qx "@usbdrv uas" "$W/u.txt"' "both drivers listed, nothing bound: clean: $(tr '\n' '|' < "$W/u.txt")"
mkdev; mkdir -p "$DEV/$UD/hub"; usbrun; check 'pt_usb_ok "$W/u.txt" && grep -qx "@usbabsent usb-storage" "$W/u.txt"' "the drivers directory lists neither driver: clean"
mkdev; mkdir -p "$DEV/$UD/usb-storage/1-1:1.0"; usbrun; check '! pt_usb_ok "$W/u.txt" && [[ $PT_WHY == *bound* ]]' "a bound usb-storage interface: refused"
mkdev; mkdir -p "$DEV/sys/bus/usb"; usbrun
check '! pt_usb_ok "$W/u.txt" && grep -qx "@usbfail drivers" "$W/u.txt" && ! grep -q "@usbok\|@usbabsent" "$W/u.txt"' "a USB bus whose drivers directory cannot be traversed (absent to a stat) is a failure, never absent: $(tr '\n' '|' < "$W/u.txt")"
mkdev; mkdir -p "$DEV/$UD/usb-storage"; echo "$DEV/$UD" > "$DEV/st/ls_fail_on"; usbrun
check '! pt_usb_ok "$W/u.txt" && grep -qx "@usbfail drivers" "$W/u.txt"' "the drivers directory cannot be listed (permission): refused: $(tr '\n' '|' < "$W/u.txt")"
mkdev; mkdir -p "$DEV/$UD/usb-storage" "$DEV/$UD/uas"; echo "$DEV/$UD/uas" > "$DEV/st/ls_fail_on"; usbrun
check '! pt_usb_ok "$W/u.txt" && grep -qx "@usbfail uas" "$W/u.txt"' "a driver directory it names that cannot be listed: refused"
mkdev; mkdir -p "$DEV/$UD/usb-storage"; echo "$DEV/sys/bus" > "$DEV/st/ls_fail_on"; usbrun
check '! pt_usb_ok "$W/u.txt" && grep -qx "@usbfail sysfs" "$W/u.txt"' "/sys/bus cannot be listed: refused"
mkdev; rmdir "$DEV/sys/bus/platform"; usbrun; check '! pt_usb_ok "$W/u.txt" && grep -qx "@usbfail sysfs" "$W/u.txt"' "a /sys/bus without its platform bus (not sysfs): refused"
mkdev; mkdir -p "$DEV/$UD/*" "$W/globdir"; : > "$W/globdir/usb-storage"; ( cd "$W/globdir" && usbrun )
check 'pt_usb_ok "$W/u.txt" && grep -qx "@usbabsent usb-storage" "$W/u.txt"' "a driver entry '*' is not globbed (into a file named usb-storage here): $(tr '\n' '|' < "$W/u.txt")"
if command -v dash > /dev/null 2>&1; then
	mkdev; mkdir -p "$DEV/sys/bus/usb"; DEVSH=dash usbrun; check '! pt_usb_ok "$W/u.txt" && grep -qx "@usbfail drivers" "$W/u.txt"' "dash: an untraversable drivers directory"
	mkdev; mkdir -p "$DEV/$UD/uas"; DEVSH=dash usbrun; check 'pt_usb_ok "$W/u.txt"' "dash: a clean listing: $(tr '\n' '|' < "$W/u.txt")"
fi

# ---- panic-trial.sh against a fake trial adb ---------------------------------------------------------------
# the fake adb: devices over NCM; "shell -T <script>" runs the script on the fake device (devrun); a
# write refused by the "kernel" (st/<k>_errno) gets the errno's shell text; "drop" ends the transport
cat > "$W/tadb" <<'EOF'
#!/bin/bash
echo "$*" >> "$DEV/st/adb.log"
[ "$1" = -s ] && { [ "$2" = "${TADB_EP:-169.254.42.1:5555}" ] || { echo "error: device not found" >&2; exit 1; }; shift 2; }
case "$1" in
root) [ -e "$DEV/st/root_noop" ] || echo 0 > "$DEV/st/uid"; echo "restarting adbd as root"; exit 0 ;;
connect|disconnect) echo "$1 ok"; exit 0 ;;
shell) [ "$2" = -T ] || { echo "no -T" >&2; exit 9; }; s=$3
	case "$s" in *"arm: writing"*) k=arm; f=$DEV/sys/kernel/crownlte_trial_panic_reset/arm ;; *"pt: rc="*) k=fire; f=$DEV/sys/kernel/crownlte_panic_test/fire ;; *) k= ;; esac
	if [ -n "$k" ] && [ -e "$DEV/st/${k}_errno" ]; then rm -f "$f"; mkdir -p "$f"; : > "$DEV/st/${k}_tried"; fi
	[ -n "$k" ] && [ -e "$DEV/st/${k}_drop" ] && { : > "$DEV/st/${k}_tried"; exit 255; }
	PATH=$DEV/../devbin:/usr/bin:/bin bash -c "$s" > "$DEV/st/o" 2> "$DEV/st/e"; rc=$?
	cat "$DEV/st/o"
	if [ -n "$k" ] && [ -e "$DEV/st/${k}_errno" ]; then echo "/system/bin/sh: printf: write error: $(cat "$DEV/st/${k}_errno")" >&2; else cat "$DEV/st/e" >&2; fi
	[ -n "$k" ] && [ -e "$DEV/st/${k}_cut" ] && { head -n 2 "$DEV/st/o" > /dev/null; exit 255; }
	exit $rc ;;
*) echo "unexpected $*" >&2; exit 1 ;;
esac
EOF
cat > "$W/tps" <<'EOF'
#!/bin/bash
case "$*" in
*romram-adb.ps1*) [ -e "$DEV/st/no_ncm" ] && { echo "FAIL no adb"; exit 1; }; echo "PASS tcp ${TADB_EP:-169.254.42.1:5555} answers"; echo "PASS adb device ${TADB_EP:-169.254.42.1:5555}"; exit 0 ;;
*panic-ledger.ps1*) exec "$PS_LEDGER" "$@" ;;
*) echo "unexpected"; exit 9 ;;
esac
EOF
chmod +x "$W/tadb" "$W/tps"
export PS_LEDGER=$W/ps
TR=$W/trial
ptrun() { # <step> [reset]: a fresh run dir, the ledger reserved; runs panic-trial.sh
	local st=$1 rs=${2:-}
	[ -n "$rs" ] || case $st in P0a|P0x|P8) rs=off ;; *) rs=on ;; esac
	rm -rf "$TR" "$W/ledger/$N"; mkdir -p "$TR/panic"
	printf '%s\n' "step=$st" "nonce=$N" "reset=$rs" "recovery=$DREC" "daily=$DBOOT" "banner=Linux version 6.12.93-crownlte-diag-gf5c107e529a0 (root@gekko) # SMP PREEMPT_DYNAMIC " \
		"release=6.12.93-crownlte-diag-gf5c107e529a0" "ledger=$W/ledger" "t_disp=${TDISP:-$(date -u +%s)}" > "$TR/panic/run.txt"
	[ -n "${NORESERVE:-}" ] || printf 'x %s %s %s %s\n' $A64 $N "$st" "$(pt_planned "$st")" > "$W/ledger/$N"
	env PANIC_TRIAL_ADB="$W/tadb" PANIC_TRIAL_PS="$W/tps" PANIC_TRIAL_CYGPATH="$W/cygpath" PANIC_TRIAL_WAIT=${PTWAIT:-5} PANIC_DEVROOT="$DEV" \
		PANIC_LEDGER_DIR="$W/ledger" TMPDIR="$W/tmp" timeout 120 bash "$SRC/panic-trial.sh" "$TR" > "$TR/out" 2>&1; PRC=$?
}
tf() { grep -qx -- "$1" "$TR/panic/trial-facts.txt"; }
led() { grep -q -- "$1" "$W/ledger/$N"; }
nled() { grep -c -- "$1" "$W/ledger/$N"; }
armset() { # standby for marker-on packs
	if [ "$1" = on ]; then printf '[    0.900000] panic-test: pack %s\n[    1.000000] trial panic reset: standby token %s\n' $N $TOK > "$DEV/st/dmesg"; fi
}
T=trial-P0a; mkdev; echo 2000 > "$DEV/st/uid"
printf 'arm refused: not set up (-19)\n' | sed 's/^/[ 60.0] trial panic reset: /' > "$DEV/st/arm_reply"; echo "No such device" > "$DEV/st/arm_errno"; ptrun P0a
check '[ $PRC = 0 ] && tf binding=ok && tf "token=$TOK" && tf "e1_setup=not ready: no gate token $TOK" && tf e1_pack=1' "P0a binding (rc $PRC): $(tail -3 "$TR/out" | tr '\n' ' ')"
check 'tf arm=refused && tf arm_errno=19 && tf "arm_why=not set up" && ! grep -q "^fire" "$TR/panic/trial-facts.txt"' "P0a: the arm refused errno 19, no fire write: $(grep ^arm "$TR/panic/trial-facts.txt" | tr '\n' ' ')"
check 'led " binding 11111111-2222-3333-4444-555555555555 $TOK 6.12.93-crownlte-diag-gf5c107e529a0$" && led " intent arm " && led " outcome arm refused errno 19"' "P0a ledger: binding, intent, outcome: $(cat "$W/ledger/$N" | tr '\n' '|')"
check 'grep -q " root$" "$DEV/st/adb.log" && [ "$(grep -c "arm: writing" "$DEV/st/adb.log")" = 1 ]' "adb root sent (shell was uid 2000); one arm command"
check '! grep -q "pack $N\|trial panic reset" "$TR/out"' "nothing of dmesg on the terminal"
T=trial-second; ptrun_again() { env PANIC_TRIAL_ADB="$W/tadb" PANIC_TRIAL_PS="$W/tps" PANIC_TRIAL_CYGPATH="$W/cygpath" PANIC_TRIAL_WAIT=5 PANIC_DEVROOT="$DEV" PANIC_LEDGER_DIR="$W/ledger" timeout 60 bash "$SRC/panic-trial.sh" "$TR" > "$TR/out2" 2>&1; PRC=$?; }
n0=$(grep -c "arm: writing" "$DEV/st/adb.log"); ptrun_again
check '[ $PRC = 1 ] && grep -q "already ran" "$TR/out2" && [ "$(grep -c "arm: writing" "$DEV/st/adb.log")" = $n0 ]' "a second start for the run: refused, no write"
rm -rf "$TR/panic/trial"; ptrun_again
check '[ $PRC = 1 ] && grep -q "second trial boot" "$TR/out2" && [ "$(grep -c "arm: writing" "$DEV/st/adb.log")" = $n0 ]' "a ledger that binds a boot already (second trial boot): no write"
T=trial-noreserve; mkdev; NORESERVE=1 ptrun P0a
check '[ $PRC = 1 ] && tf binding=refused:no-reservation && ! grep -q "arm: writing" "$DEV/st/adb.log"' "no reservation: no write"
T=trial-P0b; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"; ptrun P0b
check '[ $PRC = 0 ] && tf arm=armed && [ "$(cat "$DEV/sys/kernel/crownlte_trial_panic_reset/arm")" = $TOK ] && ! grep -q "^fire" "$TR/panic/trial-facts.txt"' "P0b armed, no fire: $(grep ^arm= "$TR/panic/trial-facts.txt")"
T=trial-P1; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"; : > "$DEV/st/fire_drop"; ptrun P1
check 'tf arm=armed && tf fire1=none && tf "fire1_payload=$N p1" && grep -q "^t_write1=[0-9]*$" "$TR/panic/trial-facts.txt" && led " intent fire1 .* ${N}_p1"' "P1: armed, then the p1 write (transport lost: none): $(grep ^fire "$TR/panic/trial-facts.txt" | tr '\n' ' ')"
T=trial-P4; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"
printf '[ 70.0] panic-test: p4 cancelled: watchdog running\n[ 70.1] panic-test: p4 store returns (-125)\n' > "$DEV/st/fire_reply"; echo "Operation canceled" > "$DEV/st/fire_errno"; ptrun P4
check 'tf fire1=errno && tf fire1_errno=125 && tf "fire1_why=p4 store returns" && tf "fire1_payload=$N p4"' "P4: p4 cancelled -125: $(grep ^fire "$TR/panic/trial-facts.txt" | tr '\n' ' ')"
T=trial-P8; mkdev; printf '[ 60.0] trial panic reset: arm refused: not set up (-19)\n' > "$DEV/st/arm_reply"; echo "No such device" > "$DEV/st/arm_errno"
printf '[ 61.0] panic-test: refused: panic reset not ready (-19)\n' > "$DEV/st/fire_reply"; echo "No such device" > "$DEV/st/fire_errno"; ptrun P8
check 'tf arm=refused && tf fire1=errno && tf fire1_errno=19 && tf "fire1_why=panic reset not ready" && tf "fire1_payload=$N p1"' "P8: refusal then one negative p1: $(grep -E '^(arm|fire1)' "$TR/panic/trial-facts.txt" | tr '\n' ' ')"
T=trial-P8-armed; mkdev; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"; ptrun P8
check 'tf arm=armed && ! grep -q "^fire1=" "$TR/panic/trial-facts.txt" && ! grep -q "pt: rc=" "$DEV/st/adb.log"' "P8 armed (wrong): no fire write"
T=trial-P8-badtext; mkdev; printf '[ 60.0] trial panic reset: arm refused: not set up (-19)\n' > "$DEV/st/arm_reply"; echo "Invalid argument" > "$DEV/st/arm_errno"; ptrun P8
check 'tf arm=unknown && ! grep -q "^fire1=" "$TR/panic/trial-facts.txt"' "P8 refusal without the matching shell text: unknown, no fire write"
T=trial-P8-otherwhy; mkdev; printf '[ 60.0] trial panic reset: arm refused: duplicate (-114)\n' > "$DEV/st/arm_reply"; echo "Operation already in progress" > "$DEV/st/arm_errno"; ptrun P8
check 'tf arm=refused && tf arm_errno=114 && ! grep -q "^fire1=" "$TR/panic/trial-facts.txt"' "P8 refused with another errno: no fire write"
T=trial-N1; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"
printf '[ 61.0] panic-test: refused: malformed (-22)\n' > "$DEV/st/fire_reply"; echo "Invalid argument" > "$DEV/st/fire_errno"; ptrun N1
check 'tf fire1=errno && tf fire1_errno=22 && tf "fire1_payload=$N px" && tf "fire2_payload=$N p1" && [ "$(grep -c "pt: rc=" "$DEV/st/adb.log")" = 2 ]' "N1: px then p1, two commands: $(grep ^fire "$TR/panic/trial-facts.txt" | tr '\n' ' ')"
T=trial-N1-reason; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"
printf '[ 61.0] panic-test: refused: bad payload (-22)\n' > "$DEV/st/fire_reply"; echo "Invalid argument" > "$DEV/st/fire_errno"; ptrun N1
check 'tf fire1=errno && tf fire1_errno=22 && tf "fire1_why=bad payload" && ! grep -q "^fire2" "$TR/panic/trial-facts.txt" && [ "$(grep -c "pt: rc=" "$DEV/st/adb.log")" = 1 ]' "(fix1, deviation 3) N1: errno 22 for another reason than malformed: no second write"
T=trial-N1-stop; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"; : > "$DEV/st/fire_drop"; ptrun N1
check 'tf fire1=none && ! grep -q "^fire2" "$TR/panic/trial-facts.txt" && [ "$(grep -c "pt: rc=" "$DEV/st/adb.log")" = 1 ]' "N1: the first write unconfirmed: no second write"
T=trial-N2; mkdev; armset on; printf '[ 60.0] trial panic reset: armed token %s\n' $TOK > "$DEV/st/arm_reply"
printf '[ 61.0] panic-test: refused: wrong nonce (-13)\n' > "$DEV/st/fire_reply"; echo "Permission denied" > "$DEV/st/fire_errno"; ptrun N2
check 'tf fire1=errno && tf fire1_errno=13 && tf "fire1_payload=fedcba9876543210 p1"' "N2: another nonce: $(grep ^fire1 "$TR/panic/trial-facts.txt" | tr '\n' ' ')"
T=trial-unknown; mkdev; armset on; : > "$DEV/st/arm_drop"; ptrun P1
check 'tf arm=unknown && ! grep -q "^fire1=" "$TR/panic/trial-facts.txt" && led "outcome arm unknown" && grep -q "ARM OUTCOME UNKNOWN" "$TR/out"' "an unknown arm: live exposure recorded, no fire write"
T=trial-notsent; mkdev; armset on; DBOOT=$A64 ptrun P1
check 'tf arm=not-sent && tf arm_code=92 && ! grep -q "^fire1=" "$TR/panic/trial-facts.txt"' "BOOT mismatch on the phone: not sent, exit 92"
T=trial-P0x; mkdev; ( sleep 3; touch "$TR/press.flag" ) & ptrun P0x; wait
check 'tf binding=ok && grep -q "^t_press=[0-9]*$" "$TR/panic/trial-facts.txt" && ! grep -q "arm: writing\|pt: rc=" "$DEV/st/adb.log"' "P0x: no write, the press recorded"
check 'grep -q "Give the owner the go now: \"hold Power + Volume Down; release as soon as the screen goes black\"" "$TR/out"' "(fix3, item 4) the P0x operator prompt in the A0 run-sheet words"
T=trial-P0x-nopress; mkdev; TDISP=$(( $(date -u +%s) - 357 )) ptrun P0x
check 'tf binding=ok && ! grep -q "^t_press=" "$TR/panic/trial-facts.txt" && grep -q "no press recorded" "$TR/out"' "P0x without a press by the deadline"
# binding refusals: no write
bref() { check '[ $PRC = 1 ] && grep -q "^binding=fail" "$TR/panic/trial-facts.txt" && ! grep -q "arm: writing\|pt: rc=" "$DEV/st/adb.log" && ! led " binding "' "$1: $(grep ^binding "$TR/panic/trial-facts.txt" 2>/dev/null)"; }
T=bind-nonce; mkdev; printf '%s\0' 1111111111111111 > "$DEV/proc/device-tree/chosen/crownlte,panic-test-nonce"; ptrun P0a; bref "another nonce"
T=bind-version; mkdev; echo "Linux version other" > "$DEV/proc/version"; ptrun P0a; bref "/proc/version not the banner"
T=bind-mode; mkdev; armset on; ptrun P0a; bref "a standby line in a marker-off pack"
T=bind-mode2; mkdev; ptrun P0b; bref "not ready: no gate in a marker-on pack"
T=bind-reason; mkdev; printf '[ 0.9] panic-test: pack %s\n[ 1.0] trial panic reset: not ready: reg token %s\n' $N $TOK > "$DEV/st/dmesg"; ptrun P0a; bref "not ready: reg (not no gate)"
T=bind-two; mkdev; printf '[ 1.1] trial panic reset: not ready: no gate token %s\n' $TOK >> "$DEV/st/dmesg"; ptrun P0a; bref "two setup lines"
T=bind-pack; mkdev; sed -i '/panic-test: pack/d' "$DEV/st/dmesg"; ptrun P0a; bref "no panic-test: pack line"
T=bind-part; mkdev; printf ' 179 0 1 mmcblk1\n' >> "$DEV/proc/partitions"; ptrun P0a; bref "an SD card in the trial"
T=bind-mount; mkdev; printf '/dev/block/sda25 /data f2fs rw 0 0\n' >> "$DEV/proc/mounts"; ptrun P0a; bref "a read-write block mount"
T=bind-usb; mkdev; mkdir -p "$DEV/sys/bus/usb/drivers/usb-storage/1-1:1.0"; ptrun P0a; bref "a bound usb-storage interface"
# (fix1, finding 7) failed reads in the binding are errors, never a clean result
T=bind-usb-unlisted; mkdev; mkdir -p "$DEV/sys/bus/usb/drivers/usb-storage"; : > "$DEV/st/ls_fail"; ptrun P0a; bref "a usb-storage directory that cannot be listed"
check 'grep -q "could not be listed" "$TR/out"' "the reason names the listing: $(grep BINDING "$TR/out")"
T=bind-usb-nosys; mkdev; rm -rf "$DEV/sys/bus"; ptrun P0a; bref "no /sys/bus at all"
T=bind-usb-clean; mkdev; mkdir -p "$DEV/sys/bus/usb/drivers/usb-storage" "$DEV/sys/bus/usb/drivers/uas"; : > "$DEV/sys/bus/usb/drivers/usb-storage/bind"
printf '[ 60.0] trial panic reset: arm refused: not set up (-19)\n' > "$DEV/st/arm_reply"; echo "No such device" > "$DEV/st/arm_errno"; ptrun P0a
check '[ $PRC = 0 ] && tf binding=ok && grep -qx "@usbok" "$TR/panic/trial/b-usb.txt"' "both driver directories there, nothing bound: the binding passes ($(grep -E "^binding=" "$TR/panic/trial-facts.txt"))"
T=bind-mounts-unread; mkdev; rm -f "$DEV/proc/mounts"; ptrun P0a; bref "/proc/mounts unreadable"
T=bind-parts-unread; mkdev; rm -f "$DEV/proc/partitions"; ptrun P0a; bref "/proc/partitions unreadable"
T=bind-ledger; mkdev; : > "$W/ledgerfail"; LEDGER_FAIL=$W/ledgerfail ptrun P0a; rm -f "$W/ledgerfail"
check '[ $PRC = 1 ] && tf binding=fail:ledger && ! grep -q "arm: writing" "$DEV/st/adb.log"' "the ledger binding line not written: no write"
T=bind-intent; mkdev; armset on; : > "$W/intentfail"; LEDGER_FAIL_INTENT=$W/intentfail ptrun P0b; rm -f "$W/intentfail"
check 'tf binding=ok && tf arm=none && ! grep -q "arm: writing" "$DEV/st/adb.log"' "the intent line not written: no arm command"
T=bind-root; mkdev; echo 2000 > "$DEV/st/uid"; : > "$DEV/st/root_noop"; ptrun P0a
check '[ $PRC = 1 ] && tf binding=fail:root && ! grep -q "arm: writing" "$DEV/st/adb.log"' "adb root that does not take: no write"
T=bind-ncm; mkdev; : > "$DEV/st/no_ncm"; ptrun P0a
check '[ $PRC = 1 ] && tf binding=fail:no-transport && ! grep -q "shell" "$DEV/st/adb.log"' "no trial adb: nothing sent"
T=bind-usb49; mkdev; TADB_EP=PHONE_SERIAL ptrun P0a
check '[ $PRC = 1 ] && tf binding=fail:no-transport && ! grep -q "shell" "$DEV/st/adb.log"' "the 4.9 serial as the endpoint: refused"
T=bind-kernel; mkdev; printf '#!/bin/bash\necho 4.9.337-lineage\n' > "$DB/uname"; ptrun P0a; printf '#!/bin/bash\necho 6.12.93-crownlte-diag-gf5c107e529a0\n' > "$DB/uname"
check '[ $PRC = 1 ] && tf binding=fail:kernel && ! grep -q "arm: writing" "$DEV/st/adb.log"' "not the 6.12 trial: refused"

echo "panic-harness-test: $([ "$fails" = 0 ] && echo PASS || echo "FAIL ($fails)") $checks checks"
[ "$fails" = 0 ]

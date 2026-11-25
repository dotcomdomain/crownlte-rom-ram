#!/bin/bash
# Mutation check of panic-harness-test.sh (panic-restart harness, design r8): each mutant of
# panic-lib.sh, panic-e7.pl, panic-score.pl or panic-trial.sh (a safety- or verdict-relevant line
# removed or weakened) must make the test fail. Same classes as run-trial-mutants.sh: KILLED-ASSERT
# (a "FAIL [" line), KILLED-WATCHDOG (timeout), SURVIVED, HARNESS; BROKEN (no change, or it does
# not parse: bash -n / perl -c).
# usage: panic-harness-mutants.sh <dir with the scripts and the test> <empty workdir>
#   (MUT_ONLY="<name> ...": only those; JOBS, default 4; MUT_WATCHDOG seconds, default 600)
# Prints "panic-harness-mutants: <killed>/<total> killed"; exit 1 unless all are KILLED-ASSERT.
set -u
MUT_WATCHDOG=${MUT_WATCHDOG-600}
[[ $MUT_WATCHDOG =~ ^[1-9][0-9]{0,4}$ ]] || { echo "MUT_WATCHDOG must be 1-99999 seconds" >&2; exit 1; }
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
JOBS=${JOBS:-4}
FILES="panic-lib.sh panic-e7.pl panic-score.pl panic-trial.sh panic-harness-test.sh"
mkdir -p "$W/baseline"; for f in $FILES; do cp "$SRC/$f" "$W/baseline/"; done
bash "$W/baseline/panic-harness-test.sh" "$W/baseline" "$W/baseline/tw" > "$W/baseline.log" 2>&1 ||
	{ echo "baseline FAILS: $(tail -3 "$W/baseline.log" | tr '\n' ' ')"; exit 1; }
echo "baseline: $(tail -1 "$W/baseline.log")"
: > "$W/list"
mut() { # name file sed-expression
	local name=$1 f=$2 expr=$3 d=$W/$1 g ok
	[ -n "${MUT_ONLY:-}" ] && ! [[ " $MUT_ONLY " == *" $name "* ]] && return
	mkdir -p "$d"
	for g in $FILES; do cp "$SRC/$g" "$d/"; done
	sed "$expr" "$SRC/$f" > "$d/$f"
	if cmp -s "$SRC/$f" "$d/$f"; then echo "BROKEN mutant $name: no change"; echo "$name broken" >> "$W/list"; return; fi
	case "$f" in *.pl) perl -c "$d/$f" > /dev/null 2>&1; ok=$? ;; *) bash -n "$d/$f" 2>/dev/null; ok=$? ;; esac
	if [ "$ok" != 0 ]; then echo "BROKEN mutant $name: does not parse"; echo "$name broken" >> "$W/list"; return; fi
	echo "$name" >> "$W/list"
}
L=panic-lib.sh; E=panic-e7.pl; S=panic-score.pl; T=panic-trial.sh
# ---- panic-lib.sh: the manifest, the allowlist and tars, the gekko check, the ledger ----
mut l-no-daily $L 's#^\t\[\[ \${PM\[daily_boot_sha256\]:-} =~ \$PT_HEX64 \]\] || {#\ttrue || {#'
mut l-no-step $L 's#^\t\[ "\${PM\[step\]:-}" = "\$st" \] || {#\ttrue || {#'
mut l-no-recsha $L 's#^\t\[ "\${PM\[recovery_sha256\]:-}" = "\$h" \] || {#\ttrue || {#'
mut l-no-shape $L 's#^\t\[ "\${PM\[dtb_variant\]:-} \${PM\[panic_reset\]:-}" = "\$shape" \] ||#\ttrue ||#'
mut l-nonce-unchecked $L 's#^\t\[\[ \${PM\[panic_test_nonce\]:-} =~ \$PT_HEX16 \]\] || {#\ttrue || {#'
mut l-restore-unchecked $L 's#^\t\[ "\${PM\[restore_recovery_sha256\]:-}" = "\$PT_RESTORE" \] || {#\ttrue || {#'
mut l-src-commit-unchecked $L 's# \&\& \[ "\${BASH_REMATCH\[2\]}" = "\${PM\[kernel_commit\]:-}" \] ||# ||#'
mut l-allow-unpinned $L 's#^\t\[ "\$h" = "\$PT_ALLOWLIST_SHA256" \] || {#\ttrue || {#'
mut l-mapping-ignored $L 's#^\t\[ "\$AL_MAP" = established \] || {#\ttrue || {#'
mut l-tar-sha-unchecked $L 's#\[ "\$h" = "\$AL_TAR" \] || { PT_WHY=#true || { PT_WHY=#'
# (no mutant of pt_tar_ok's member name/size/type line: the extraction by name and the member
# sha256 check that follow refuse every such archive too; the line is kept for its message)
mut l-member-sha-unchecked $L 's#^\t\[ "\$h" = "\$AL_MSHA" \] || {#\ttrue || {#'
mut l-daily-not-bound $L 's#\[ "\$AL_MEMBER \$AL_PART \$AL_MSHA" = "boot.img BOOT \$daily" \] ||#true ||#'
mut l-check-rc-ignored $L "s#^\tif \[ \"\\\$rc\" = 0 \] \&\& grep -q '^@checker-rc 0\\\$' \"\\\$lf\" \&\& grep -q '^RESULT' \"\\\$lf\" \&\& ! grep -q '^FAIL' \"\\\$lf\"; then return 0; fi#\treturn 0#"
mut l-check-fail-lines-ignored $L "s# \&\& ! grep -q '^FAIL' \"\\\$lf\"; then return 0; fi#; then return 0; fi#"
mut l-check-step-fixed $L 's#"\$st" "\$exp" "\$PT_BUILD"#"P0a" "$exp" "$PT_BUILD"#'
mut l-checker-unpinned $L 's#^PT_CHECKER_SHA256=7b7c08f0.*$#PT_CHECKER_SHA256=0000000000000000000000000000000000000000000000000000000000000000#'
mut l-no-waiver $L 's#"\$PT_CHECKER_SRC" "\$PT_CHECKER_WAIVE")"#"$PT_CHECKER_SRC")"#'
mut l-remote-no-cleanup $L 's#^trap "rm -rf -- \\"\$d\\"" EXIT$#:#'
mut l-ledger-no-readback $L "s#^\t\[ \"\\\$(tail -n 1 \"\\\$PT_LEDGER/\\\$2\" 2>/dev/null | tr -d '\\\\r')\" = \"\\\$3\" \] || {#\ttrue || {#"
mut l-reserve-mkdir $L 's#^\t\[ -d "\$PT_LEDGER" \] || {#\tmkdir -p "$PT_LEDGER"; [ -d "$PT_LEDGER" ] || {#'
mut l-planned-wrong $L 's#P8) echo "arm,fire:p1-after-refusal"#P8) echo "arm"#'
mut l-other-nonce-same $L 's#\$((15 - c))#$((c))#'
# ---- panic-lib.sh: the device-side commands and the outcome classes ----
mut l-arm-no-boot-check $L 's#^\[ "\\\$b" = "\$b" \] || { echo "arm: boot mismatch"; exit 90; };$#:;#'
mut l-arm-n-unchecked $L 's#\[ "\\\$n" = 1 \] \&\& \[ "\\\$m" = 1 \] ||#[ "\\$m" = 1 ] ||#'
mut l-arm-compare-before-read $L '/^hr=\\\$(slot_sha RECOVERY)/{h;d};/^\[ "\\\$hb" = "\$db" \]/G'
mut l-slot-count-unchecked $L 's#c=\\\${c%% \*}; \[ "\\\$c" = "\\\$want" \] || return 1;#c=\\${c%% *};#'
mut l-slot-dup-partname $L 's#\[ "\\\$n" = 1 \] \&\& \[ -n "\\\$dn" \] || return 1#[ -n "\\$dn" ] || return 1#'
mut l-fire-no-boot-check $L 's#^\[ "\\\$b" = "\$1" \] || { echo "pt: boot mismatch"; exit 90; };$#:;#'
mut l-armed-token-unchecked $L 's#\[ "\${BASH_REMATCH\[1\]}" = "\$t" \] \&\& ar=1#ar=1#'
mut l-refused-text-unchecked $L '/^pt_classify_arm() {$/,/^}$/s# \&\& \[\[ \$e == \*"\$text"\* \]\]; then$#; then#'
mut l-notsent-beside-write $L 's#if \[ -n "\$code" \] \&\& \[ "\$wr" = 0 \] \&\& \[ -z "\$rc" \]; then PT_OUT=not-sent#if [ -n "$code" ]; then PT_OUT=not-sent#'
mut l-fire-text-unchecked $L '/^pt_classify_fire() {$/,/^}$/s# \&\& \[\[ \$e == \*"\$text"\* \]\]; then$#; then#'
mut l-errno-table-wrong $L 's#114) echo "Operation already in progress"#114) echo "Operation in progress"#'
mut l-partitions-mmc-ok $L 's#^\t\t\*) PT_WHY="/proc/partitions shows \$name (only the UFS LUNs may be present)"; return 1 ;;#\t\t*) ;;#'
mut l-partitions-any-sd $L 's#\[\[ " \$PT_UFS_DISKS " == \*" \$dsk "\* \]\] ||#true ||#'
mut l-usb-unchecked $L 's#^pt_usb_ok() {$#pt_usb_ok() { return 0;#'
mut l-mounts-rw-ok $L 's#\*,rw,\*) PT_WHY=#*,rwX,*) PT_WHY=#'
mut l-param-count $L 's#^\t\[ "\${\#w\[@\]}" = 29 \] || return 1$#\t:#'
# ---- panic-e7.pl ----
mut e-prio-any $E 's#\^<13>\\\[#^<[0-9]+>\\[#'
mut e-w1-no-dup $E 's#if (\$nf != 1 || \$nany != 1) {#if ($nf != 1) {#'
mut e-w4-nul-ok $E 's#\$win !~ /\\0/ \&\& ##'
mut e-w4-nl-ok $E 's#substr(\$data, -1) eq "\\n" \&\& ##'
mut e-w4-size-ok $E 's# \&\& length(\$win) < 1048576##'
mut e-w2-off $E "s#elsif (\$l =~ \$KERN \&\& \$seen_sboot) { \$w2 = 'fail' }#elsif (0) { }#"
mut e-w3-last-ok $E "s#\$p\[-1\]{f}{complete} \&\& \$p\[-1\]{f}{crr} == 1 ? 'pass'#1 ? 'pass'#"
mut e-no-restart-split $E 's#if (!\$cur || (defined \$prev \&\& \$t < \$prev))#if (!$cur)#'
mut e-w5-current-unchecked $E 's#\$bad = 1 if \$f->{rcnt_bad} || grep { \$_ ne \$c0 } @{\$f->{cur}};#$bad = 1 if $f->{rcnt_bad};#'
mut e-w5-rcnt-unchecked $E 's#\$bad = 1 if \$f->{rcnt_bad} || grep#$bad = 1 if grep#'
mut e-entry-no-mode $E 's#== 0x12345674 \&\& \$f{mode} eq .4. \&\& \$f{recset}#== 0x12345674 \&\& $f{recset}#'
mut e-normal-recset $E 's#\$f{mode} eq .0. \&\& !\$f{recset}) { \$c = .normal-swreset. }#$f{mode} eq "0") { $c = "normal-swreset" }#'
mut e-mrst-no-recset $E 's#elsif (\$f{pwron} eq .MRST. \&\& \$f{recset})#elsif ($f{pwron} eq "MRST")#'
mut e-pattern-three-off $E "s#^\$pat = 'entry-mrst-normal' if .*\$#1;#"
mut e-baseline-first-pass $E 's#my \$f = @p ? \$p\[-1\]{f} : undef;#my $f = @p ? $p[0]{f} : undef;#'
mut e-handoff-inf3 $E 's#\$f{handoff} = (\$sw \&\& defined \$i3 \&\& \$i3 == 0x12345670 \&\& #$f{handoff} = ($sw \&\& #'
# ---- panic-score.pl ----
mut s-e2-token-unchecked $S 's#\$e2acc = 1 if \$tok ne .. \&\& grep { /token \\Q\$tok\\E\\b/ } @e2;#$e2acc = 1;#'
mut s-witness-anywhere $S 's#my \$witness = \$e2acc \&\& \$last_series =~ /trial panic reset: ordinary restart token \\Q\$tok\\E\$/#my $witness = $e2acc \&\& grep { /ordinary restart token/ } @e2a#'
mut s-row1-off $S "s#^elsif ((\$F{request} // '') eq 'refused') {#elsif (0) {#"
mut s-row1-notlaunched-off $S "s#^elsif ((\$F{request} // '') eq 'not-launched') {#elsif (0) {#"
mut s-row1a-off $S "s#^elsif ((\$F{still_boot0} // '') eq '1') {#elsif (0) {#"
mut s-unknown-back-off $S "s#^elsif ((\$F{back} // '') ne '1' \&\& (\$F{back} // '') ne '0') {#elsif (0) {#"
mut s-row2-off $S 's#^elsif (\$e2acc \&\& !\$live \&\& e2has#elsif (0 \&\& e2has#'
mut s-row3-off $S 's#^elsif (\$back \&\& \$e7bad \&\& !#elsif (0 \&\& !#'
mut s-row3-p0x-w5 $S "s# \&\& defined \$tpress \&\& \$w15 \&\& (\$E{pattern} // '') eq 'entry-mrst-normal'))# \&\& defined \$tpress \&\& (\$E{pattern} // '') eq 'entry-mrst-normal'))#"
mut s-row4-off $S 's#^elsif (@sent \&\& \$p4cancel) {#elsif (0) {#'
mut s-row5-deadline $S 's#back_by(\$twrite + 180)#back_by($twrite + 360)#'
mut s-row6-deadline $S 's#^\tif (back_by(\$tdisp + 360)) {$#\tif (back_by($tdisp + 3600)) {#'
# (no mutant of row 6's "an unknown arm makes the step INCONCLUSIVE": no step can reach PASS with an
# arm outcome other than armed or refused, so the rule is redundant in this series; kept as stated)
mut s-row7a-off $S "s#^elsif (\$step eq 'P0x' \&\& !defined \$tpress) {#elsif (0) {#"
mut s-row7-binding-ignored $S "s#if (!\$binding_ok) { done('INCONCLUSIVE', '7'#if (0) { done('INCONCLUSIVE', '7'#"
mut s-row7-unplanned-ok $S "s#elsif (\$arm_steps \&\& \$arm eq 'refused') {#elsif (0) {#"
mut s-row8-off $S "s#} elsif (\$e1panic) { done('INCONCLUSIVE', '8'#} elsif (0) { done('INCONCLUSIVE', '8'#"
mut s-cause-pass $S "s#my \$cause = \$verdict eq 'FAIL' ? 'FAIL' : 'INCONCLUSIVE';#my \$cause = \$verdict;#"
mut s-p0a-reason-unchecked $S "s#push @miss, 'errno 19 arm refused: not set up after both slot reads' unless .*\$#1;#"
mut s-p1-order-unchecked $S 's#ordered(qr/panic-test: firing p1#1 || ordered(qr/panic-test: firing p1#'
mut s-p4-wtcon-unchecked $S 's#\$wok = ((\$c \& 0x20) == 0 \&\& \$d != 0);#$wok = 1;#'
mut s-p4-commit-bits $S 's#\$cok = ((\$a >> 24) \& 1) \&\& ((\$b >> 24) \& 1);#$cok = 1;#'
mut s-after-diff-ok $S "s#push @fail, 'A9.3 after-checks differ from P0a' if defined \$ae \&\& !\$ae;#1;#"
mut s-a2-residual-off $S 's#if (e2has(qr/Kernel panic|trial panic reset: panic on CPU/) \&\& e2has(qr/trial panic reset: ordinary restart token/));#if (0);#'
mut s-e6-note-off $S 's#^push @note, "SERIES STOP: E6.*$#1;#'
mut s-fire-empty-counted $S "s#next unless defined \$o \&\& \$o ne '';#next unless defined \$o;#"
mut s-p8-other-errno-ok $S "s#push @fail, 'another errno' if (\$arm eq 'refused' \&\& \$T{arm_errno} ne '19') || any_other_errno(1 => '19');#1;#"
# ---- panic-trial.sh ----
mut t-second-boot-ok $T "s#^if grep -q '^\[^ \]\* binding ' \"\\\$LEDF\"; then#if false; then#"
mut t-second-start-ok $T 's#^mkdir "\$O" 2>/dev/null || {#mkdir -p "$O" 2>/dev/null || {#'
mut t-no-reservation-ok $T 's#^\[ -f "\$LEDF" \] || {#true || {#'
mut t-version-unchecked $T 's#^elif \[ "\$bver" != "\$BANNER" \]; then#elif false; then#'
mut t-setup-mode-unchecked $T 's#^elif \[ "\$SL" != "\$SETUP token \$TOK" \]; then#elif false; then#'
mut t-pack-line-unchecked $T 's#^elif ! grep -q "panic-test: pack \$NONCE\\\$" "\$O/b-dmesg.txt"; then#elif false; then#'
mut t-partitions-off $T 's#^elif ! pt_partitions_ok "\$O/b-partitions.txt"; then#elif false; then#'
mut t-usb-off $T 's#^elif ! pt_usb_ok "\$O/b-usb.txt"; then#elif false; then#'
mut t-mounts-off $T 's#^elif ! pt_mounts_ok "\$O/b-mounts.txt"; then#elif false; then#'
mut t-binding-ledger-ignored $T 's#^pt_ledger "\$NONCE" "binding \$B \$TOK \$RELEASE" || {#{ pt_ledger "$NONCE" "binding $B $TOK $RELEASE"; true; } || {#'
mut t-intent-ignored $T 's#pt_ledger "\$NONCE" "intent arm \$B" || {#true || {#'
mut t-p8-fire-always $T 's#if \[ "\$PT_OUT" = refused \] \&\& \[ "\$PT_ERRNO" = 19 \] \&\& \[ "\$PT_WHYK" = "not set up" \]; then do_fire 1#if true; then do_fire 1#'
mut t-n1-second-always $T 's#if \[ "\$PT_OUT" = errno \] \&\& \[ "\$PT_ERRNO" = 22 \]; then do_fire 2#if true; then do_fire 2#'
mut t-p1-fire-unarmed $T 's#^P1) do_arm; \[ "\$PT_OUT" = armed \] \&\& do_fire#P1) do_arm; do_fire#'
mut t-n2-same-nonce $T 's#do_fire 1 "\$(pt_other_nonce "\$NONCE") p1"#do_fire 1 "$NONCE p1"#'
mut t-usb49-ok $T 's#if \[ "\$hrc" != 0 \] || \[ "\$E" = "\$USB49" \] || ! \[\[ \$E =~ \$NCM_RE \]\]; then#if [ "$hrc" != 0 ]; then#'
mut t-root-unchecked $T 's#ident \&\& \[ "\$IB" = "\$B" \] \&\& \[ "\$IN" = "\$NONCE" \] \&\& \[ "\$IU" = 0 \] ||#true ||#'
mut t-kernel-unchecked $T 's#^\[\[ \$IK == 6.12.\* \]\] || {#true || {#'
# run the prepared mutants, JOBS at a time
grep -v ' broken$' "$W/list" | xargs -P "$JOBS" -I{} bash -c '
	d="$1/$2"; RT_STOP_AT_FAIL=1 timeout "$3" bash "$d/panic-harness-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; rc=$?
	if [ "$rc" = 0 ]; then c=SURVIVED
	elif [ "$rc" = 124 ] || [ "$rc" = 137 ]; then c=KILLED-WATCHDOG
	elif grep -q "^FAIL \[" "$d/test.log"; then c=KILLED-ASSERT
	else c=HARNESS; fi
	echo "$c" > "$d/class"; [ "$c" = KILLED-ASSERT ] || echo "$c $2 (rc $rc): $(tail -2 "$d/test.log" | tr "\n" " " | cut -c1-200)"' _ "$W" {} "$MUT_WATCHDOG"
total=$(wc -l < "$W/list"); ka=0; kw=0; sv=0; hn=0; br=0
while read -r n rest; do
	[ "$rest" = broken ] && { br=$((br + 1)); continue; }
	case "$(cat "$W/$n/class" 2>/dev/null)" in
	KILLED-ASSERT) ka=$((ka + 1)) ;; KILLED-WATCHDOG) kw=$((kw + 1)) ;; SURVIVED) sv=$((sv + 1)) ;; *) hn=$((hn + 1)) ;;
	esac
done < "$W/list"
echo "panic-harness-mutants: $((ka + kw))/$total killed ($ka by an assertion, $kw by the watchdog); survived $sv, harness errors $hn, broken $br"
[ "$ka" = "$total" ]

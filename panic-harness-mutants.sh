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
FILES="panic-lib.sh panic-e7.pl panic-score.pl panic-trial.sh panic-harness-test.sh odin-ui.ps1"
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
mut l-ledger-no-readback $L "s#^\t\[ \"\\\$(tail -n 1 \"\\\$f\" 2>/dev/null | tr -d '\\\\r')\" = \"\\\$3\" \] || {#\ttrue || {#"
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
# (fix3, item 1) the live raw env block at PARAM 0x700000
mut l-param-count $L 's#^\t\[ "\${\#ls\[@\]}" = 11 \] ||#\ttrue ||#'
mut l-param-layout-unchecked $L 's#^\t\t\[ "\$((\${\#l\[@\]} - 1))" = "\$(\[ "\$i" = 8 \] \&\& echo 1 || echo 4)" \] ||#\t\ttrue ||#'
mut l-param-hex-unchecked $L 's#for x in "\${w\[@\]}"; do \[\[ \$x =~ ^\[0-9a-f\]{8}\$ \]\] ||#for x in "${w[@]}"; do true ||#'
mut l-param-magic-unchecked $L 's#^\t\[ "\${w\[0\]-}" = "\$PT_PARAM_MAGIC" \] ||#\ttrue ||#'
mut l-param-magic-kind $L 's#{ PT_PARAM_BAD=magic; PT_WHY="PARAM#{ PT_PARAM_BAD=short; PT_WHY="PARAM#'
mut l-param-e28-word $L 's#PT_E28=\${w\[32\]-}#PT_E28=${w[31]-}#'
mut l-param-e0-word $L 's#PT_E0=\${w\[4\]-}#PT_E0=${w[5]-}#'
mut l-param-block-wrong $L 's#bs=4096 skip=1792 count=1#bs=4096 skip=0 count=1#'
mut l-param-lines-wrong $L 's#sed -n "1p;33,39p;40s#sed -n "1p;2,8p;9s#'
# (fix5, item 6) dd's exit status and the whole 4096-byte block
mut l-param-dd-status-ignored $L 's#^\t\[ "\${BASH_REMATCH\[1\]}" = 0 \] || { PT_WHY="PARAM.s raw env block: dd exited#\ttrue || { PT_WHY="PARAM raw env block: dd exited#'
mut l-param-dd-status-faked $L 's#count=1 2>/dev/null; echo \$? >\&3; }#count=1 2>/dev/null; echo 0 >\&3; }#'
mut l-param-endoffset-unchecked $L 's#^\t\[\[ \$x =~ ^\[0-9\]{1,12}\$ \]\] \&\& \[ "\$((10\#\$x))" = 4096 \] ||#\ttrue ||#'
mut l-param-od-N628 $L 's#od -Ad -tx4 -v |#od -Ad -tx4 -v -N 628 |#'
mut l-param-line-offset-unchecked $L 's#^\t\t\[\[ \${l\[0\]} =~ ^\[0-9\]{1,12}\$ \]\] \&\& \[ "\$((10\#\${l\[0\]}))" = .*\] ||#\t\ttrue ||#'
mut l-param-word29-sent $L 's#40s/^\\(\[0-9\]\* \*\[0-9a-f\]\*\\).\*/\\1/p#40p#'
mut l-param-magic-printed $L 's#has no 0xcafe0003 magic (sboot#has no 0xcafe0003 magic (it is ${w[0]}; sboot#'
# ---- (fix1) panic-lib.sh: findings 1, 6, 7 ----
mut l-usb-ok-not-required $L 's#^\t\[ "\$ok" = 1 \] || { PT_WHY="the USB driver enumeration did not complete#\ttrue || { PT_WHY="the USB driver enumeration did not complete#'
mut l-usb-fail-ignored $L 's#"@usbfail "\*) PT_WHY="the USB driver directories could not be listed (\${l\#@usbfail })"; return 1 ;;#"@usbfail "*) continue ;;#'
# (fix2, finding 7) a positive, complete enumeration
mut l-usbsh-drivers-unlisted $L 's#elif dl=\\\$(ls -1 \\\$b/usb/drivers); then#elif dl=\\$(ls -1 \\$b/usb/drivers 2>/dev/null; true); then#'
mut l-usbsh-bus-unlisted $L 's#if bl=\\\$(ls -1 \\\$b); then#if bl=\\$(ls -1 \\$b 2>/dev/null; echo platform); then#'
mut l-usbsh-driver-unlisted $L 's#elif o=\\\$(ls -1 \\\$b/usb/drivers/\\\$d); then#elif o=\\$(ls -1 \\$b/usb/drivers/\\$d; true); then#'
mut l-usbsh-no-platform $L 's#if \[ \\\$hp = 0 \]; then echo#if false; then echo#'
mut l-usbsh-glob $L 's#printf .%s. "set -f; f=0;#printf "%s" "f=0;#'
mut l-mounts-empty-ok $L 's#^\t\[ "\$n" -gt 0 \] || { PT_WHY="/proc/mounts read as empty"#\ttrue || { PT_WHY="/proc/mounts read as empty"#'
mut l-mounts-pbfail-ok $L 's#case "\$dev" in @pbfail\*) PT_WHY="/proc/mounts could not be read"; return 1 ;; esac#:#'
mut l-partitions-pbfail-ok $L 's#case "\$maj" in @pbfail\*) PT_WHY="/proc/partitions could not be read"; return 1 ;; esac#:#'
mut l-odin-pin-unchecked $L '/does not pin the allowlist digest/s#^\t\t{ PT_WHY=#\t\ttrue || { PT_WHY=#'
mut l-odin-pin-count $L '/AllowSha256 = .)" = 1 \] &&$/s#.*#\ttrue \&\&#'
mut l-gate-off $L 's#^pt_gate() {$#pt_gate() { PT_GATE=; return 0;#'
mut l-gate-first-wins $L 's#if \[ -z "\${lt\[\$sp\]:-}" \] || \[\[ \$u > \${lt\[\$sp\]} \]\]; then#if [ -z "${lt[$sp]:-}" ]; then#'
mut l-gate-tie-pass $L 's#^\t\telif \[ "\$u" = "\${lt\[\$sp\]}" \] \&\& \[ "\$v" != PASS \]; then lv\[\$sp\]=\$v; fi#\t\tfi#'
mut l-gate-unscored-pass $L 's#^\t\tv=INCONCLUSIVE\t\# an attempt without#\t\tv=PASS\t\# an attempt without#'
mut l-gate-step-unmatched $L 's#\[ "\$vw" = verdict \] \&\& \[ "\$vs" = "\$sp" \] \&\&#[ "$vw" = verdict ] \&\&#'
mut l-gate-foreign-ok $L 's#\[\[ \$b =~ ^\[0-9a-f\]{16}\$ \]\] || { PT_WHY="the ledger holds an unexpected entry#[[ $b =~ ^[0-9a-f]{16}$ ]] || continue; { PT_WHY="the ledger holds an unexpected entry#'
mut l-gate-orphan-ok $L 's# \&\& \[ -f "\${f%.verdict}" \] || { PT_WHY="the ledger holds the verdict record# || { PT_WHY="the ledger holds the verdict record#'
mut l-gate-not-pass-ok $L 's#^\t\t\[ "\${lv\[\$s\]}" = PASS \] || {#\t\ttrue || {#'
mut l-gate-lines-unchecked $L 's#\[ "\$n" = 1 \] \&\& \[\[ \$vu =~#[[ $vu =~#'
mut l-record-not-createnew $L 's#^pt_record() { pt_ps_ledger verdict "\$1"#pt_record() { pt_ps_ledger append "$1"#'
# (fix2, finding 4) the P0a baseline in the record and the gate
mut l-record-no-dir $L 's# after \$6 dir \$7"; }# after $6"; }#'
mut l-gate-no-baseline $L 's#^\t\t\tcase "\$st" in P1|P4)$#\t\t\tcase "$st" in XX)#'
mut l-gate-baseline-unpinned $L 's#^\t\[ "\$h" = "\$want" \] || { PT_WHY="the P0a A9.3 baseline#\ttrue || { PT_WHY="the P0a A9.3 baseline#'
mut l-gate-baseline-unreadable-ok $L 's#^\tif ! o=\$(perl "\$PT_LIBDIR/panic-score.pl" --readable "\$f" 2>\&1) || \[ "\$o" != readable \]; then#\tif false; then#'
mut l-gate-p0a-any-record $L 's#^\t\tif \[ -z "\${lt\[\$sp\]:-}" \] || \[\[ \$u > \${lt\[\$sp\]} \]\]; then lt\[\$sp\]=\$u; lv\[\$sp\]=\$v$#\t\t[ "$sp" = P0a ] \&\& { PT_P0A_NONCE=$b; PT_P0A_AFTER=$vah; PT_P0A_DIR=$vdir; }; if [ -z "${lt[$sp]:-}" ] || [[ $u > ${lt[$sp]} ]]; then lt[$sp]=$u; lv[$sp]=$v#'
mut l-gate-afterdir-unchecked $L 's#^\t\t\t\t\[ "\$va" = after \] \&\& .* ||$#\t\t\t\ttrue ||#'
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
mut e-handoff-inf3 $E 's#\$f{handoff} = (\$whole \&\& \$sw \&\& defined \$i3 \&\& \$i3 == 0x12345670 \&\& #$f{handoff} = ($whole \&\& $sw \&\& #'
# (fix1, finding 8) a class, a handoff pass and a row 1a entry need the whole pass
mut e-incomplete-classed $E "s#if (!\$whole) { \$c = 'incomplete' }#if (0) { }#"
mut e-handoff-partial $E 's#\$f{handoff} = (\$whole \&\& \$sw#$f{handoff} = ($sw#'
mut e-entry-partial $E "s#\$_->{f}{mode} eq '4' \&\& \$_->{f}{class} ne 'incomplete' } @p), \"\\\\n\";#\$_->{f}{mode} eq '4' } @p), \"\\\\n\";#"
mut e-whole-no-crr $E 's#my \$whole = \$f{complete} \&\& \$f{crr} == 1;#my $whole = $f{complete};#'
# ---- panic-score.pl ----
mut s-e2-token-unchecked $S 's#\$e2acc = 1 if \$tok ne .. \&\& grep { /token \\Q\$tok\\E\\b/ } @e2;#$e2acc = 1;#'
mut s-witness-anywhere $S 's#my \$witness = \$e2acc \&\& \$last_series =~ /trial panic reset: ordinary restart token \\Q\$tok\\E\$/#my $witness = $e2acc \&\& grep { /ordinary restart token/ } @e2a#'
mut s-row1-off $S "s#^if ((\$F{request} // '') eq 'refused') {#if (0) {#"
mut s-row1-notlaunched-off $S "s#^elsif ((\$F{request} // '') eq 'not-launched') {#elsif (0) {#"
mut s-row1a-off $S "s#^elsif (\$r1a) {#elsif (0) {#"
mut s-unknown-back-off $S "s#^elsif (!\$r1a \&\& (\$F{back} // '') ne '1' \&\& (\$F{back} // '') ne '0') {#elsif (0) {#"
mut s-row2-off $S 's#^elsif (\$e2acc \&\& !\$live \&\& e2has#elsif (0 \&\& e2has#'
mut s-row3-off $S 's#^elsif (\$is_back \&\& \$e7bad \&\& !#elsif (0 \&\& !#'
mut s-row3-p0x-w5 $S "s# \&\& defined \$tpress \&\& \$w15 \&\& (\$E{pattern} // '') eq 'entry-mrst-normal'))# \&\& defined \$tpress \&\& (\$E{pattern} // '') eq 'entry-mrst-normal'))#"
mut s-row4-off $S 's#^elsif (@sent \&\& \$p4cancel) {#elsif (0) {#'
mut s-row5-deadline $S 's#back_state(\$twrite + \$T3)#back_state($twrite + 2 * $T3)#'
mut s-row6-deadline $S '/^elsif (\$live) {$/,/^}$/s#back_state(\$tdisp + \$T6)#back_state($tdisp + 10 * $T6)#'
# (no mutant of row 6's "an unknown arm makes the step INCONCLUSIVE": no step can reach PASS with an
# arm outcome other than armed or refused, so the rule is redundant in this series; kept as stated)
mut s-row7a-off $S "s#^elsif (\$step eq 'P0x' \&\& !defined \$tpress) {#elsif (0) {#"
mut s-row7-binding-ignored $S "s#if (!\$binding_ok) { done('INCONCLUSIVE', '7'#if (0) { done('INCONCLUSIVE', '7'#"
mut s-row7-unplanned-ok $S "s#elsif (\$arm_steps \&\& \$arm eq 'refused') {#elsif (0) {#"
mut s-row8-off $S "s#^\telsif (\$e1panic) { done('INCONCLUSIVE', '8'#\telsif (0) { done('INCONCLUSIVE', '8'#"
mut s-cause-pass $S "s#my \$cause = \$verdict eq 'FAIL' ? 'FAIL' : 'INCONCLUSIVE';#my \$cause = \$verdict;#"
mut s-p0a-reason-unchecked $S "s#push @miss, 'errno 19 arm refused: not set up after both slot reads' unless .*\$#1;#"
mut s-p1-order-unchecked $S 's#ordered(qr/panic-test: firing p1#1 || ordered(qr/panic-test: firing p1#'
mut s-p4-wtcon-unchecked $S 's#\$wok = ((\$c \& 0x20) == 0 \&\& \$d != 0);#$wok = 1;#'
mut s-p4-commit-bits $S 's#\$cok = ((\$a >> 24) \& 1) \&\& ((\$b >> 24) \& 1);#$cok = 1;#'
mut s-after-diff-ok $S "s#push @fail, 'A9.3 after-checks differ from P0a' if defined \$ae \&\& !\$ae;#1;#"
mut s-a2-residual-off $S 's#if (e2has(qr/Kernel panic|trial panic reset: panic on CPU/) \&\& e2has(qr/trial panic reset: ordinary restart token/));#if (0);#'
mut s-e6-note-off $S 's#^push @stop, "E6 .*$#1;#'
mut s-fire-empty-counted $S "s#next unless (\$T{\"fire\$i\"} // '') ne '' ||#next unless defined \$T{\"fire\$i\"} ||#"
mut s-p8-other-errno-ok $S "s#push @fail, 'another errno' if (\$arm eq 'refused' \&\& \$arm_errno ne '19') || any_other_errno(1 => '19');#1;#"
# ---- (fix1) panic-score.pl: findings 2, 3, 8-11 and the series stop ----
mut s-final-recovery-unchecked $S "s#^\tpush @miss, 'RECOVERY restored and verified by the final verdict' unless .*\$#\t1;#"
mut s-final-boot-unchecked $S "s#^\tpush @miss, 'BOOT = daily_boot_sha256 at the final verdict' unless .*\$#\t1;#"
mut s-stop-keeps-pass $S "s#^if (\$verdict eq 'PASS' \&\& @stop) {#if (0) {#"
mut s-boot-final-no-stop $S 's#^push @stop, "BOOT is not verified as the daily image at the final verdict .*$#1;#'
mut s-boot-flash-no-stop $S 's#^push @stop, "BOOT is not the daily image after the flash .*$#1;#'
mut s-arm92-no-stop $S 's#^push @stop, "the arm command exited .*$#1;#'
mut s-intent-ignored $S 's#^\tif (defined \$intent{\$k} || defined num(\$t)) {#\tif (0) {#'
mut s-ledger-outcome-ignored $S 's#^\tif (defined \$lout{\$k}) {#\tif (0) {#'
mut s-empty-fact-shadows $S "s#^sub nz { for (@_) { return \$_ if defined \$_ \&\& \$_ ne '' } return ''; }#sub nz { return \$_[0] // \$_[1] // ''; }#"
mut s-readable-any $S 's#^sub readable { my (\$k, \$v) = @_;#sub readable { return 1; my ($k, $v) = @_;#'
# (fix5, item 5) the one readability rule and its --readable mode
mut s-readable-unreadable-ok $S "s#^sub readable { my (\$k, \$v) = @_; return 0 unless defined \$v \&\& \$v ne '' \&\& \$v ne 'unreadable';#sub readable { my (\$k, \$v) = @_; return 0 unless defined \$v \&\& \$v ne '';#"
mut s-readable-mode-any $S 's#unless (readable(\$k, \$a{\$k})) {#if (0) {#'
mut s-after-keys-no-battery $S 's#^my @AFTER_KEYS = qw(battery #my @AFTER_KEYS = qw(#'
# (fix5, item 4) E2/E7 only when bound to the return's boot
mut s-e2-unbound-ok $S 's#^my \$e2bound = .*;$#my $e2bound = 1;#'
mut s-e7-unbound-ok $S 's#^my \$e7bound = .*;$#my $e7bound = 1;#'
mut s-e2bound-unused $S "s#if (\$e2xfer eq 'ok' \&\& \$e2bound \&\& defined#if (\$e2xfer eq 'ok' \&\& defined#"
mut s-e7bound-unused $S "s#// '') eq 'ok' \&\& \$e7bound;#// '') eq 'ok';#"
mut s-bound-any-boot $S "s#: (\$b1f ne '' \&\& (\$F{e2_boot} // '') eq \$b1f);#: ((\$F{e2_boot} // '') ne 'mismatch');#"
mut s-bound-empty-boot1 $S "s#: (\$b1f ne '' \&\& (\$F{e2_boot}#: ((\$F{e2_boot}#"
mut s-bound-r1a-too $S "s#^my \$e2bound = \$r1a ? (\$closure_ok \&\& (\$C{pmsg_boot} // '') eq \$cboot)#my \$e2bound = \$r1a ? (\$b1f ne '' \&\& (\$F{e2_boot} // '') eq \$b1f)#"
mut s-after-missing-equal $S 's#^\treturn \$miss ? undef : 1;#\treturn 1;#'
mut s-closure-any $S "s#^my \$closure_ok = (\$C{closure} // '') eq 'ok' \&\& #my \$closure_ok = 1 || #"
mut s-closure-boot-unchecked $S "s# \&\& (\$C{boot} // '') eq \$R{daily} \&\&\$# \&\&#"
mut s-1a-no-advance $S 's#^	} elsif ($entry || $trial_lines) {#	} elsif (0) {#'
mut s-1a-handoff-any $S "s#^\t} elsif (\$w14 \&\& (\$E{handoff_only} // '') eq '1' \&\& #\t} elsif (\$w14 \&\& #"
mut s-tstill-ignored $S 's#^\t\treturn .no. if defined \$tstill \&\& \$dl <= \$tstill;#\t\t1;#'
mut s-closure-time-ignored $S 's#return .yes. if \$closure_ok \&\& defined \$tclos \&\& \$tclos <= \$dl;#return "yes" if $closure_ok;#'
mut s-e2xfer-ignored $S "s#if (\$e2xfer eq 'ok' \&\& \$e2bound \&\& defined(my \$d = slurp(\$e2file))) {#if (\$e2bound \&\& defined(my \$d = slurp(\$e2file))) {#"
mut s-e7xfer-ignored $S 's#^%E = () unless \$e7xfer;#1;#'
mut s-p0a-w5-ok $S "s#^\t\tpush @miss, 'E7 window passing W1-W5 (the P0x gate)' unless \$w15;#\t\t1;#"
mut s-p4-first-firing $S 's#if (@ix \&\& \$e2a\[\$ix\[1\]\] =~ /panic-test#if (@ix \&\& (grep { /p4 firing/ } @e2a)[0] =~ /panic-test#'
mut s-p4-first-commit $S 's#if (\$commit_last \&\& \$last_series =~ /disable#if ($commit_last \&\& (grep { /commit on CPU/ } @e2a)[0] =~ /disable#'
# ---- (fix2) panic-score.pl: findings 3-6, 8 ----
mut s-1a-e2-unavailable-ok $S 's#^\t} elsif (!\$e2avail) {#\t} elsif (0) {#'
mut s-1a-nonce-e2-ignored $S 's# || (\$nonce ne .. \&\& grep { /\\Q\$nonce\\E/ } @e2);#;#'
mut s-unseen-ignored $S 's#return (!defined \$tu || \$dl <= \$tu) ? .no. : .unknown.;#return "no";#'
mut s-oneboot-off $S 's#unless (\$F{final_pair} // ..) eq .bound. \&\& \$b1 ne .. \&\&#unless 1 ||#'
mut s-oneboot-evid-unchecked $S 's#(\$F{boot_evid_end} // ..) eq \$b1 \&\& ##'
mut s-oneboot-seen-unchecked $S 's# \&\& (\$F{boot_seen} // ..) eq \$b1;#;#'
mut s-p0a-sha-unchecked $S 's#return undef unless defined \$raw \&\& sha256_hex(\$raw) eq \$want;#return undef unless defined $raw;#'
mut s-alarm-time-uncompared $S 's#qw(battery rtc_alarm_irq rtc_alrm_pending rtc_alrm_time rtc_alrm_date rtc_dmesg e6)#qw(battery rtc_alarm_irq rtc_alrm_pending rtc_dmesg e6)#'
mut s-alarm-time-any $S 's#return \$v =~ /^\[0-9\*\]{2}:\[0-9\*\]{2}:\[0-9\*\]{2}\$/ if \$k eq .rtc_alrm_time.;#return 1 if $k eq "rtc_alrm_time";#'
# (fix3, item 1) E6 read whole without the magic: a series stop
mut s-e6-nomagic-off $S 's#^push @stop, "E6: PARAM.s raw env block has no 0xcafe0003 magic.*$#1;#'
mut s-p8-e6-required $S "s#^\t\tpush @miss, 'errno 19 refused: panic reset not ready' unless#\t\tpush @miss, 'E6 0' unless \$e6ok; push @miss, 'errno 19 refused: panic reset not ready' unless#"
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
mut t-n1-second-always $T 's#if \[ "\$PT_OUT" = errno \] \&\& \[ "\$PT_ERRNO" = 22 \] \&\& \[ "\$PT_WHYK" = malformed \]; then do_fire 2#if true; then do_fire 2#'
mut t-n1-reason-unchecked $T 's# \&\& \[ "\$PT_WHYK" = malformed \]; then do_fire 2#; then do_fire 2#'
# (no mutant of the "@pbfail" line in the binding: pt_partitions_ok and pt_mounts_ok refuse the same
# lines; the line is kept for its message)
mut t-p1-fire-unarmed $T 's#^P1) do_arm; \[ "\$PT_OUT" = armed \] \&\& do_fire#P1) do_arm; do_fire#'
mut t-n2-same-nonce $T 's#do_fire 1 "\$(pt_other_nonce "\$NONCE") p1"#do_fire 1 "$NONCE p1"#'
mut t-usb49-ok $T 's#if \[ "\$hrc" != 0 \] || \[ "\$E" = "\$USB49" \] || ! \[\[ \$E =~ \$NCM_RE \]\]; then#if [ "$hrc" != 0 ]; then#'
mut t-root-unchecked $T 's#ident \&\& \[ "\$IB" = "\$B" \] \&\& \[ "\$IN" = "\$NONCE" \] \&\& \[ "\$IU" = 0 \] ||#true ||#'
# (fix3, item 4) the P0x prompt in the owner's A0 run-sheet words
mut t-p0x-prompt-old $T 's#Give the owner the go now: \\"hold Power + Volume Down; release as soon as the screen goes black\\". At the press#Give the owner the go now; at the press#'
mut t-kernel-unchecked $T 's#^\[\[ \$IK == 6.12.\* \]\] || {#true || {#'
# ---- (fix6) panic-score.pl: row 1a only from the deadline poll; the closure's evidence on its boot; a
# recorded evidence boot mismatch never a PASS ----
mut s6-1a-early-ok $S 's#^\tmy \$atdl = defined \$tstill \&\& \$tstill >= \$tdisp + \$T6;$#\tmy $atdl = 1;#'
mut s6-1a-any-tstill $S 's#^\tmy \$atdl = defined \$tstill \&\& \$tstill >= \$tdisp + \$T6;$#\tmy $atdl = defined $tstill \&\& $tstill >= $tdisp;#'
mut s6-1a-gt $S 's#\$tstill >= \$tdisp + \$T6;$#$tstill > $tdisp + $T6;#'
mut s6-closure-noboot-ok $S "s#^\t\$cboot ne '' \&\& \$cboot ne 'mismatch';\$#\t1;#"
mut s6-closure-mismatch-boot-ok $S "s#^\t\$cboot ne '' \&\& \$cboot ne 'mismatch';\$#\t\$cboot ne '';#"
mut s6-r1a-lk-unbound-ok $S "s#(\$closure_ok \&\& (\$C{lk_boot} // '') eq \$cboot)#(\$closure_ok)#"
mut s6-r1a-pmsg-unbound-ok $S "s#(\$closure_ok \&\& (\$C{pmsg_boot} // '') eq \$cboot)#(\$closure_ok)#"
mut s6-evmis-off $S "s#^if (\$verdict eq 'PASS' \&\& @evmis) {.*\$#1;#"
mut s6-evmis-xfer-only-boot $S 's# if defined \$ef->{"\${k}_boot"} || defined \$ef->{"\${k}_xfer"};$# if defined $ef->{"${k}_boot"};#'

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

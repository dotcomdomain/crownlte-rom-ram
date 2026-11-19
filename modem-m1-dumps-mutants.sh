#!/bin/bash
# Mutation check of modem-m1-dumps-test.sh: each mutant of modem-m1-dumps.sh
# (a safety-relevant line removed or weakened) must make the test fail.
# usage: modem-m1-dumps-mutants.sh <romram-src> <empty workdir>
# Prints "modem-m1-dumps-mutants: <killed>/<total> killed"; exit 1 unless all.
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
total=0; killed=0
mut() { # name sed-expression: the expression must change the script
	local name=$1 expr=$2 d=$W/$1
	total=$((total + 1))
	mkdir -p "$d"
	cp "$SRC/modem-m1-dumps-test.sh" "$d/"
	sed "$expr" "$SRC/modem-m1-dumps.sh" > "$d/modem-m1-dumps.sh"
	if cmp -s "$SRC/modem-m1-dumps.sh" "$d/modem-m1-dumps.sh"; then
		echo "BROKEN mutant $name: no change"; return
	fi
	if bash "$d/modem-m1-dumps-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; then
		echo "SURVIVED $name"
	else
		killed=$((killed + 1))
	fi
}
mut unpinned 's/timeout 40 "\$A" -s "\$E" "\$@"/timeout 40 "$A" "$@"/'
mut usb49-allowed 's/if \[ "\$E" = "\$USB49" \] || ! \[\[/if ! [[ $E = "$USB49" || /'
mut any-endpoint 's/):5555\$ \]\]/):5555$|. ]]/'
mut helper-rc-ignored 's/\[ "\$hrc" = 0 \] ||/true ||/'
mut any-kernel 's/\^@m1d uname=6\\\.12\\\.\[\^ \]+ uid=0/^@m1d uname=[^ ]+ uid=0/'
mut any-uid 's/\[\^ \]+ uid=0 up=/[^ ]+ uid=[0-9]+ up=/'
mut no-cat-rc-check 's/{ \[ "\$crc" = 124 \] || \[ "\$crc" = 0 \]; } && //'
mut empty-dump-ok 's/\[ "\$nrec" -gt 0 \] && kok=1/kok=1/'
mut no-drop-warn 's/\[ "\$drop" -gt "\$prev_drop" \]/false/'
mut no-first-drop-warn 's/\[ -z "\$prev_drop" \] && \[ "\$drop" -gt 0 \]/false/'
mut no-gap-warn 's/\[ "\$first" -gt \$((prev_last + 1)) \]/false/'
mut no-disconnect-stop 's/if \[ "\$st" != device \]; then/if false; then/'
mut no-kernel-change-stop 's/if \[\[ \$L1 == "@m1d uname="\* \]\] && ! hdr_ok "\$K"; then/if false; then/'
mut no-bad-limit 's/\[ "\$bad" -ge 3 \]/false/'
mut overwrite-series 's/\[ -e "\$RUN\/m1-adb\$s" \] && continue/:/'
mut no-run-dir-check 's/case "\$b" in run-\*) ;;/case x in x) ;;/'
mut keeps-android-serial 's/^unset ANDROID_SERIAL$/:/; s/timeout 40 "\$A" -s "\$E" "\$@"/timeout 40 "$A" "$@"/'
mut no-five 's/-ge 300 \]; then/-ge 3000 ]; then/'
mut no-time-limit 's/-ge "\$MAXRUN" \]; then reason/-ge 999999 ]; then reason/'
mut no-sample-end-check 's/hdr_ok "\$S" && \[ "\$send" = 1 \] && sok=1/hdr_ok "$S" \&\& sok=1/'
mut rc0-without-dump 's/^exit 2$/exit 0/'
echo "modem-m1-dumps-mutants: $killed/$total killed"
[ "$killed" = "$total" ]

#!/bin/bash
# Mutation check for modem-nvcheck-test.c: every mutant of romram-nvcheck.h
# (the M1 NV guard) must make the test FAIL.
# Usage: modem-nvcheck-mutants.sh <romram-src> <workdir>
set -u
SRC=$1; W=$2
mkdir -p "$W/inc" "$W/tmp"
build_run() { # $1: dir holding romram-nvcheck.h
	cc -O1 -Wall -Wextra -Werror -I"$1" "$1/modem-nvcheck-test.c" -o "$W/t" 2>"$W/cc.log" || return 2
	"$W/t" "$W/tmp" > "$W/run.log" 2>&1
}
build_run "$SRC" || { echo "baseline FAILS"; cat "$W/run.log" "$W/cc.log"; exit 1; }
echo "baseline: $(tail -1 "$W/run.log")"
MUT=(
'len-limit-20-bits|s/#define RR_NV_LEN_SHIFT\t19/#define RR_NV_LEN_SHIFT\t20/'
'data-offset|s/#define RR_NV_DATA\t0x80010/#define RR_NV_DATA\t0x80000/'
'header-offset|s/#define RR_NV_HDR\t0x80000/#define RR_NV_HDR\t0x80004/'
'length-big-endian|s/len = \(uint32_t\)hdr\[8\] \| \(uint32_t\)hdr\[9\] << 8 \| \(uint32_t\)hdr\[10\] << 16 \|\n\t      \(uint32_t\)hdr\[11\] << 24;/len = (uint32_t)hdr[11] | (uint32_t)hdr[10] << 8 | (uint32_t)hdr[9] << 16 |\n\t      (uint32_t)hdr[8] << 24;/'
'words-big-endian|s/sum \+= \(uint32_t\)buf\[2 \* i\] \| \(uint32_t\)buf\[2 \* i \+ 1\] << 8;/sum += (uint32_t)buf[2 * i] << 8 | (uint32_t)buf[2 * i + 1];/'
'odd-quirk-dropped|s/ \| 0xffffff00u;/;/'
'odd-word-skipped|s/\tif \(len & 1\) \{/\tif (0) {/'
'checksum-after-pad-missed|s/\t\tpos \+= 2;\n\t\}/\t\tpos += 1;\n\t}/'
'sum-not-masked|s/return \(sum & 0xffff\) ==/return sum ==/'
'checksum-ignored|s/\? RR_NV_OK : RR_NV_CHECKSUM;/? RR_NV_OK : RR_NV_OK;/'
'short-check-dropped|s/\tif \(\(off_t\)RR_NV_DATA \+ len \+ \(len & 1\) \+ 2 > st.st_size\)\n\t\treturn RR_NV_SHORT;\n//'
'regular-check-dropped|s/\tif \(!S_ISREG\(st.st_mode\)\)\n\t\treturn RR_NV_NOT_REGULAR;\n//'
'missing-not-reported|s/errno == ENOENT \? RR_NV_MISSING : RR_NV_READ/RR_NV_READ/'
'length-check-dropped|s/\tif \(len >> RR_NV_LEN_SHIFT\)\n\t\treturn RR_NV_LENGTH;\n//'
)
n=0; c=0
for m in "${MUT[@]}"; do
	name=${m%%|*}; e=${m#*|}; n=$((n + 1))
	cp "$SRC/romram-nvcheck.h" "$SRC/modem-nvcheck-test.c" "$W/inc/"
	perl -0pi -e "$e" "$W/inc/romram-nvcheck.h"
	if cmp -s "$SRC/romram-nvcheck.h" "$W/inc/romram-nvcheck.h"; then echo "MUTANT $name: NOT APPLIED"; continue; fi
	if build_run "$W/inc"; then echo "MUTANT $name: SURVIVED"; else c=$((c + 1)); echo "MUTANT $name: caught ($(tail -1 "$W/run.log"))"; fi
done
echo "modem-nvcheck-mutants: $c/$n caught"
[ $c -eq $n ]

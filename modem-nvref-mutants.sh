#!/bin/bash
# Mutation check for modem-nvref-test.c: every mutant of romram-nvref.h (the
# M1 NV reference barrier) must make the test FAIL.
# Usage: modem-nvref-mutants.sh <romram-src> <dir with romram-sha256.h> <workdir>
set -u
SRC=$1; SHA=$2; W=$3
mkdir -p "$W/inc" "$W/tmp"
build_run() { # $1: dir holding romram-nvref.h and the test
	cc -O1 -Wall -Wextra -Werror -I"$SHA" -I"$1" "$1/modem-nvref-test.c" -o "$W/t" 2>"$W/cc.log" || return 2
	"$W/t" "$W/tmp" > "$W/run.log" 2>&1
}
cp "$SRC/romram-nvref.h" "$SRC/romram-nvcheck.h" "$SRC/modem-nvref-test.c" "$W/inc/"
build_run "$W/inc" || { echo "baseline FAILS"; cat "$W/run.log" "$W/cc.log"; exit 1; }
echo "baseline: $(tail -1 "$W/run.log")"
MUT=(
'selfcheck-skipped|s/\tif \(strcmp\(hex, rec\)\)\n\t\treturn RR_NVREF_SELFCHECK;\n//'
'selfcheck-partial|s/rom_sha_update\(&sh, s, \(size_t\)\(body_end - s\)\);/rom_sha_update(\&sh, s, 17);/'
'padding-not-checked|s/\tfor \(; p < end; p\+\+\)\n\t\tif \(\*p\)\n\t\t\treturn RR_NVREF_FORMAT;\n//'
'size-not-compared|s/\tif \(n != ref.size\)\n\t\treturn RR_NVREF_SIZE;\n//'
'content-not-compared|s/return strcmp\(hex, ref.sha\) \? RR_NVREF_MISMATCH : RR_NVREF_OK;/return RR_NVREF_OK;/'
'content-prefix-only|s/return strcmp\(hex, ref.sha\) \?/return strncmp(hex, ref.sha, 8) ?/'
'first-chunk-only|s/\t\tn \+= \(unsigned long long\)r;\n/\t\tn += (unsigned long long)r;\n\t\tbreak;\n/'
'absent-accepted|s/\t\treturn RR_NVREF_ABSENT;/\t\treturn RR_NVREF_OK;/'
'wrong-block|s/\(off_t\)\(refbytes - RR_NVREF_BLOCK\)/(off_t)(refbytes - 2 * RR_NVREF_BLOCK)/'
'alignment-not-checked|s/ \|\| refbytes % RR_NVREF_BLOCK//'
'uppercase-accepted|s/"0123456789abcdef", ref->sha/"0123456789abcdefABCDEF", ref->sha/'
'leading-zero-accepted|s/ \|\| size\[0\] == .0.//'
'magic-not-checked|s/\tif \(memcmp\(p, RR_NVREF_MAGIC, sizeof\(RR_NVREF_MAGIC\) - 1\)\)\n\t\treturn RR_NVREF_FORMAT;\n//'
'size-digits-13|s/"nv_size=", 1, 12,/"nv_size=", 1, 13,/'
)
n=0; c=0
for m in "${MUT[@]}"; do
	name=${m%%|*}; e=${m#*|}; n=$((n + 1))
	cp "$SRC/romram-nvref.h" "$SRC/romram-nvcheck.h" "$SRC/modem-nvref-test.c" "$W/inc/"
	perl -0pi -e "$e" "$W/inc/romram-nvref.h"
	if cmp -s "$SRC/romram-nvref.h" "$W/inc/romram-nvref.h"; then echo "MUTANT $name: NOT APPLIED"; continue; fi
	if build_run "$W/inc"; then echo "MUTANT $name: SURVIVED"; else c=$((c + 1)); echo "MUTANT $name: caught ($(tail -1 "$W/run.log"))"; fi
done
echo "modem-nvref-mutants: $c/$n caught"
[ $c -eq $n ]

#!/bin/bash
# Mutation check for modem-vehicle-check.py: each mutant of romram.h's
# RR_MODEM block must make the check FAIL.
# Usage: modem-vehicle-mutants.sh <romram.h> <workdir>
set -u
H=$1; W=$2; C=$(dirname "$0")/modem-vehicle-check.py
mkdir -p "$W"
python3 -I "$C" "$H" > "$W/base.log" || { cat "$W/base.log"; exit 1; }
echo "baseline: $(tail -1 "$W/base.log")"
MUT=(
'rdwr-source|s/in = open\(node, O_RDONLY \| O_CLOEXEC \| O_NOFOLLOW\);/in = open(node, O_RDWR | O_CLOEXEC | O_NOFOLLOW);/g'
'no-blkroget|s/ioctl\(in, BLKROGET, &ro\) \|\| ro != 1 \|\| //'
'loop-rw|s/cfg.info.lo_flags = LO_FLAGS_READ_ONLY;/cfg.info.lo_flags = 0;/g'
'no-loop-roget|s/if \(ioctl\(loop, BLKROGET, &ro\) \|\| ro != 1\) \{ error = -EROFS; goto done; \}//'
'no-third-read|s/if \(n3 != \*bytes \|\| strcmp\(hash, lhash\)\) \{ error = -EBADMSG; goto done; \}//'
'efs-rw-mount|s/MS_RDONLY \| MS_NOSUID \| MS_NODEV \| MS_NOEXEC, "noload"\)/MS_NOSUID | MS_NODEV | MS_NOEXEC, "noload")/g'
'no-ro-recheck|s/\tif \(\(error = rr_ro_mounted\(RR_EFS_DST\)\)\)\n\t\treturn error;\n//'
'radio-0666|s/S_IFBLK \| 0440/S_IFBLK | 0666/'
'radio-in-m0|s/#else\n\trr_log\("modem: M0 build: RADIO not provided/\tnum = rr_modem_ram_copy(nblk, "RADIO", 0, 0, hash, \&bytes);\n#else\n\trr_log("modem: M0 build: RADIO not provided/'
'no-t2-exclusion|s/#error "MODEM builds cannot be combined with TEE_T2"//'
'setup-nonfatal|s/RR_DO\("modem-efs-radio", rr_modem_setup\(nblk\)\);/(void)rr_modem_setup(nblk);/'
'pwrite|s/\tif \(\(error = rr_copy_fd\(in, out, \*bytes\)\)\) goto done;/\tif ((error = rr_copy_fd(in, out, *bytes))) goto done;\n\tpwrite(in, hash, 1, 0);/'
)
n=0; c=0
for m in "${MUT[@]}"; do
	name=${m%%|*}; e=${m#*|}; n=$((n + 1))
	cp "$H" "$W/m.h"; perl -0pi -e "$e" "$W/m.h"
	if cmp -s "$H" "$W/m.h"; then echo "MUTANT $name: NOT APPLIED"; continue; fi
	if python3 -I "$C" "$W/m.h" > "$W/run.log"; then echo "MUTANT $name: SURVIVED"; else c=$((c + 1)); echo "MUTANT $name: caught ($(tail -1 "$W/run.log"))"; fi
done
echo "modem-vehicle-mutants: $c/$n caught"
[ $c -eq $n ]

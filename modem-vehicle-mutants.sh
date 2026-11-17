#!/bin/bash
# Mutation check for modem-vehicle-check.py: each mutant of romram.h's
# RR_MODEM block, romram-nvcheck.h, templates/modem-check.sh or
# gen_payload.py must make the check FAIL.
# Usage: modem-vehicle-mutants.sh <romram.h> <workdir>
set -u
H=$1; W=$2; C=$(dirname "$0")/modem-vehicle-check.py
S=$(dirname "$H")
mkdir -p "$W/src/templates"
fresh() {
	cp "$S/romram.h" "$S/romram-nvcheck.h" "$S/gen_payload.py" "$W/src/"
	cp "$S/templates/modem-check.sh" "$W/src/templates/"
}
fresh
python3 -I "$C" "$W/src/romram.h" > "$W/base.log" || { cat "$W/base.log"; exit 1; }
echo "baseline: $(tail -1 "$W/base.log")"
R=romram.h; N=romram-nvcheck.h; T=templates/modem-check.sh; G=gen_payload.py
MUT=(
"rdwr-source|$R|s/in = open\(node, O_RDONLY \| O_CLOEXEC \| O_NOFOLLOW\);/in = open(node, O_RDWR | O_CLOEXEC | O_NOFOLLOW);/g"
"no-blkroget|$R|s/ioctl\(in, BLKROGET, &ro\) \|\| ro != 1 \|\| //"
"loop-rw|$R|s/cfg.info.lo_flags = LO_FLAGS_READ_ONLY;/cfg.info.lo_flags = 0;/g"
"no-loop-roget|$R|s/if \(ioctl\(loop, BLKROGET, &ro\) \|\| ro != 1\) \{ error = -EROFS; goto done; \}//"
"no-third-read|$R|s/if \(n3 != \*bytes \|\| strcmp\(hash, lhash\)\) \{ error = -EBADMSG; goto done; \}//"
"efs-rw-mount|$R|s/MS_RDONLY \| MS_NOSUID \| MS_NODEV \| MS_NOEXEC, \"noload\"\)/MS_NOSUID | MS_NODEV | MS_NOEXEC, \"noload\")/g"
"no-ro-recheck|$R|s/\tif \(\(error = rr_ro_mounted\(RR_EFS_DST\)\)\)\n\t\treturn error;\n//"
"radio-0666|$R|s/S_IFBLK \| 0440/S_IFBLK | 0666/"
"radio-in-m0|$R|s/#else\n\trr_log\(\"modem: M0 build: RADIO not provided/\tnum = rr_modem_ram_copy(nblk, \"RADIO\", 0, 0, hash, \&bytes);\n#else\n\trr_log(\"modem: M0 build: RADIO not provided/"
"no-t2-exclusion|$R|s/#error \"MODEM builds cannot be combined with TEE_T2\"//"
"setup-nonfatal|$R|s/RR_DO\(\"modem-efs-radio\", rr_modem_setup\(nblk\)\);/(void)rr_modem_setup(nblk);/"
"pwrite|$R|s/\tif \(\(error = rr_copy_fd\(in, out, \*bytes\)\)\) goto done;/\tif ((error = rr_copy_fd(in, out, *bytes))) goto done;\n\tpwrite(in, hash, 1, 0);/"
"nv-guard-nonfatal|$R|s/rr_nv_reason\(nv\)\);\n\t\treturn -EBADMSG;/rr_nv_reason(nv));/"
"nv-guard-skipped|$R|s/nv = rr_nv_check_path\(RR_EFS_DST \"\/nv_data.bin\"\);/nv = 0;/"
"nv-guard-wrong-file|$R|s/nv = rr_nv_check_path\(RR_EFS_DST \"\/nv_data.bin\"\);/nv = rr_nv_check_path(RR_EFS_DST \"\/factory.prop\");/"
"nv-guard-m0-fatal|$R|s/\t       nv \? \"FAILS\" : \"passes\", rr_nv_reason\(nv\)\);/\t       nv ? \"FAILS\" : \"passes\", rr_nv_reason(nv));\n\tif (nv)\n\t\treturn -EBADMSG;/"
"nv-guard-header-dropped|$R|s/#include \"romram-nvcheck.h\"\n//"
"nvcheck-writes|$N|s/int fd = open\(path, O_RDONLY \| O_CLOEXEC \| O_NOFOLLOW\);/int fd = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW);/"
"nvcheck-wrong-offset|$N|s/#define RR_NV_DATA\t0x80010/#define RR_NV_DATA\t0x80000/"
"check-erofs-not-required|$T|s/\*\) bad \"create in \\\$m failed without EROFS\" ;;/*) ;;/"
"check-mkdir-erofs-not-required|$T|s/\*\) bad \"mkdir in \\\$m failed without EROFS\" ;;/*) ;;/"
"check-write-success-passes|$T|s/rm -f \"\\\$T\"; bad \"a file could be created in \\\$m\"/rm -f \"\\\$T\"/"
"check-efs-alias-only|$T|s/for m in \"\\\$P\" \/efs; do/for m in \"\\\$P\"; do/"
"check-aliases-not-compared|$T|s/\[ -n \"\\\$D1\" \] && \[ \"\\\$D1\" = \"\\\$D2\" \] \|\| bad[^\n]*\n//"
"check-fs-not-compared|$T|s/\[ -n \"\\\$S1\" \] && \[ \"\\\$S1\" = \"\\\$S2\" \] \|\| bad[^\n]*\n//"
"check-loop-ro-not-checked|$T|s/\[ \"\\\$\(cat \/sys\/block\/\\\$LP\/ro 2>\/dev\/null\)\" = 1 \] \|\| bad[^\n]*\n//"
"check-ds-detect-free|$T|s/\[ \"\\\$DS\" = 2 \] \|\| bad[^\n]*\n//"
"check-rmnet-free|$T|s/\[ \"\\\$RM\" = 8 \] \|\| bad[^\n]*\n//"
"check-m0-radio-allowed|$T|s/if \[ -e \"\\\$R\" \]; then bad \"by-name\/RADIO exists in M0\"; else/if false; then :; else/"
"check-m0-state-free|$T|s/\[ \"\\\$MS\" = OFFLINE \] \|\| bad[^\n]*\n//"
"check-m1-online-free|$T|s/\[ \"\\\$STAGE\" != late \] \|\| \[ \"\\\$MS\" = ONLINE \] \|\| bad[^\n]*\n//"
"check-m1-radio-mode-free|$T|s/\[ \"\\\$RS\" = \"440 root:radio\" \] \|\| bad[^\n]*\n//"
"check-nv-list-short|$T|s/Def Nv restored\|//"
"check-nv-hits-ignored|$T|s/\[ \"\\\$N\" = 0 \] \|\| bad[^\n]*\n//"
"check-nv-watch-no-exit|$T|s/(log \"FAIL NV fallback path seen[^\n]*\n\s*)exit 1/\1exit 0/"
"check-logcat-printed|$T|s/a=\\\$\(logcat -d -b all 2>\/dev\/null \| grep -cE \"\\\$NV_FALLBACK\"\)/a=\\\$(logcat -d -b all 2>\/dev\/null | grep -E \"\\\$NV_FALLBACK\")/"
"check-efs-content-read|$T|s/(log \"ok \\\$P\/\\\$f present)/log \"\\\$(head -c 16 \\\$P\/\\\$f)\"\n    \1/"
"gen-no-stage-arg|$G|s/modem-check.sh boot \{MODEM\}/modem-check.sh boot/"
"gen-nv-watch-no-reboot|$G|s/    reboot_on_failure reboot,crownlte-modem-nv\n//"
"gen-nv-watch-not-started|$G|s/else \"    start crownlte_modem_nv_watch\"/else \"\"/"
)
n=0; c=0
for m in "${MUT[@]}"; do
	name=${m%%|*}; r=${m#*|}; f=${r%%|*}; e=${r#*|}; n=$((n + 1))
	fresh
	perl -0pi -e "$e" "$W/src/$f"
	if cmp -s "$S/$f" "$W/src/$f"; then echo "MUTANT $name: NOT APPLIED"; continue; fi
	if python3 -I "$C" "$W/src/romram.h" > "$W/run.log"; then echo "MUTANT $name: SURVIVED"; else c=$((c + 1)); echo "MUTANT $name: caught ($(tail -1 "$W/run.log"))"; fi
done
echo "modem-vehicle-mutants: $c/$n caught"
[ $c -eq $n ]

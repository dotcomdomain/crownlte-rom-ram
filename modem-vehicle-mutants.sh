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
	cp "$S/romram.h" "$S/romram-nvcheck.h" "$S/romram-nvref.h" "$S/modem-m1-run.sh" "$S/gen_payload.py" \
	   "$S/modem-m0-probe.c" "$W/src/"
	cp "$S/templates/modem-check.sh" "$W/src/templates/"
}
fresh
python3 -I "$C" "$W/src/romram.h" > "$W/base.log" || { cat "$W/base.log"; exit 1; }
echo "baseline: $(tail -1 "$W/base.log")"
R=romram.h; N=romram-nvcheck.h; T=templates/modem-check.sh; G=gen_payload.py; F=romram-nvref.h; P=modem-m1-run.sh
Q=modem-m0-probe.c
MUT=(
"kcal-always|$R|s/ {24}rr_efs_kcal\(RR_EFS_LIST, RR_EFS_DST\);\n {16}\}\n {16}error = 0;/                }\n                error = 0;\n                rr_efs_kcal(RR_EFS_LIST, RR_EFS_DST);/"
"kcal-on-failure|$R|s/\(copy kept, list not used, no calibration import\)\", -error, efs_n\);\n/(copy kept, list not used, no calibration import)\", -error, efs_n);\n                        rr_efs_kcal(RR_EFS_LIST, RR_EFS_DST);\n/"
"live-in-every-check|$R|s/error = check == RR_EFS_CHECK_COPY && rr_efs_is_live\(rel\) \?/error = rr_efs_is_live(rel) ?/"
"live-not-from-k|$R|s/if \(l\[0\] != 'K' \|\| sscanf/if ((l[0] != 'K' \&\& l[0] != 'F') || sscanf/"
"live-any-slot|$R|s/if \(canonical && !other && rr_efs_nlive/if ((canonical || other) \&\& rr_efs_nlive/"
"live-other-slot-ignored|$R|s/if \(canonical && !other && rr_efs_nlive/if (canonical \&\& rr_efs_nlive/"
"nv-watch-bounded|$T|s/  while :; do\n/  while [ \\\$i -lt 18 ]; do\n/"
"nv-watch-silent-polls|$T|s/      0\) log \"nv poll \\\$i: NV fallback lines 0\" ;;/      0) ;;/"
"live-extra-pair|$R|s/\{ \"FactoryApp\/baro_delta\", \"baro_delta\" \},/{ \"FactoryApp\/baro_delta\", \"baro_delta\" },\n                        { \"maxim\/rdc_cal\", \"hw_offset\" },/"
"check-runs-twice|$T|s/if \[ -e \"\\\$RAN\" \]; then\n  log \"already ran in this boot: second start skipped \(framework restart\)\"\n  exit 0\nfi\n//"
"probe-runs-twice|$Q|s/\t\tif \(errno == EEXIST\) \{\n\t\t\tsay\(\"already ran in this boot: second start skipped \(framework restart\)\"\);\n\t\t\treturn 0;\n\t\t\}\n//"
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
"check-nv-hits-ignored|$T|s/  \*\) bad \"NV fallback path seen \(\\\$N lines\)\" ;;/  *) ;;/"
"check-blind-ignored|$T|s/  blind\*\) bad \"NV fallback lines cannot be counted \(\\\$N\)\" ;;/  blind*) ;;/"
"check-nv-watch-blind-continues|$T|s/(log \"FAIL NV watch is blind[^\n]*\n\s*)exit 1 ;;/\1;;/"
"check-logcat-capture-unchecked|$T|s/L=\\\$\(logcat -d -b all 2>\/dev\/null\) \|\| \{ echo blind-logcat; return; \}/L=\\\$(logcat -d -b all 2>\/dev\/null)/"
"check-kmsg-capture-unchecked|$T|s/K=\\\$\(dmesg 2>\/dev\/null\) \|\| \{ echo blind-kmsg; return; \}/K=\\\$(dmesg 2>\/dev\/null)/"
"check-empty-capture-ok|$T|s/\*\) echo blind-logcat; return ;; esac/*) ;; esac/"
"check-grep-failure-ok|$T|s/  \[ -n \"\\\$a\" \] && \[ -n \"\\\$k\" \] \|\| \{ echo blind-grep; return; \}\n//"
"nvref-nonfatal|$R|s/rr_nvref_reason\(nv\)\);\n\t\treturn -EBADMSG;/rr_nvref_reason(nv));/"
"nvref-skipped|$R|s/\tnv = rr_modem_nvref\(nblk\);/\tnv = 0;/"
"nvref-no-roget|$R|s/ioctl\(in, BLKROGET, &ro\) \|\| ro != 1 \|\| ioctl\(in, BLKGETSIZE64, &bytes\)\) \{\n\t\tclose\(in\);\n\t\treturn RR_NVREF_READ;/ioctl(in, BLKGETSIZE64, \&bytes)) {\n\t\tclose(in);\n\t\treturn RR_NVREF_READ;/"
"nvref-m0-too|$R|s/#ifdef RR_MODEM_RADIO\n#include \"romram-nvref.h\"/#include \"romram-nvref.h\"\n#ifdef RR_MODEM_RADIO/"
"nvref-size-only|$F|s/\treturn strcmp\(hex, ref.sha\) \? RR_NVREF_MISMATCH : RR_NVREF_OK;/\treturn RR_NVREF_OK;/"
"nvref-hash-logged|$R|s/RADIO withheld, M1 stops here \(no CP boot\)\",\n\t\t       rr_nvref_reason\(nv\)\);/RADIO withheld, M1 stops here (no CP boot) %s\",\n\t\t       rr_nvref_reason(nv), ref.sha);/"
"nvref-writable|$F|s/#include <unistd.h>/#include <unistd.h>\n#define RR_NVREF_TOUCH(f) open(f, O_RDWR)/"
"wrapper-no-go-gate|$P|s/\[ \"\\\$\{M1_GO:-\}\" = 1 \] \|\| \{[^\n]*\n//"
"wrapper-single-sample|$P|s/\[ \"\\\$R1\" = \"\\\$R2\" \] \|\|[^\n]*\n//"
"wrapper-tail-unchecked|$P|s/\[ \"\\\$\(tail -c 4096 [^\n]*\n//"
"wrapper-hash-printed|$P|s/sha256 kept out of logs\)\"/sha256 \\\$NVSHA)\"/"
"wrapper-image-kept|$P|s/\t\[ -n \"\\\$PATCHED\" \] && rm -f \"\\\$PATCHED\"\n//"
"wrapper-dd-other-partition|$P|s/of=\/dev\/block\/by-name\/RECOVERY bs=4194304/of=\/dev\/block\/by-name\/BOOT bs=4194304/"
"wrapper-restore-off-4.9|$P|s/\tif ! on_49; then\n/\tif false; then\n/"
"wrapper-bright-unchecked|$P|s/\t\tif \[ \"\\\$bh\" != \"\\\$RESTORE\" \]; then/\t\tif false; then/"
"wrapper-trusts-run-trial|$P|s/\t\trh=\\\$\(recovery_sha\)/\t\trh=\\\$RESTORE/"
"wrapper-rc-dropped|$P|s/\nexit \"\\\$rc\"\t# on_exit/\nexit 0\t# on_exit/"
"wrapper-no-exit-verify|$P|s/\tif \[ \"\\\$ARMED\" = 1 \]; then\n\t\tverify_recovery/\tif false; then\n\t\tverify_recovery/"
"wrapper-no-term-trap|$P|s/\ntrap .log \"terminated \(TERM\)\"; exit 143. TERM//"
"wrapper-armed-late|$P|s/\nARMED=1\n(\"\\\$RT\" \"\\\$RUN\")/\n\1/"
"wrapper-run-trial-unchecked|$P|s/\ngrep -q \"RECOVERY STILL ARMED\" \"\\\$RT\" \|\|[^\n]*//"
"wrapper-recovery-not-checked-before|$P|s/if \[ \"\\\$\(recovery_sha\)\" = \"\\\$RESTORE\" \]; then\n\tVERIFIED=1/if true; then\n\tVERIFIED=1/"
"wrapper-r4-result-from-armed-only|$P|s/\tif \[ \"\\\$VERIFIED\" = 1 \] && \[ \"\\\$ARMED\" = 0 \]; then/\tif [ \"\\\$ARMED\" = 0 ]; then/"
"wrapper-r4-verified-from-start|$P|s/\nVERIFIED=0\t# 1: this/\nVERIFIED=1\t# 1: this/"
"wrapper-r4-preflight-auto-restore|$P|s/\tlog \"RECOVERY is not the normal image before the trial: refusing/\tverify_recovery\n\tlog \"RECOVERY is not the normal image before the trial: refusing/"
"wrapper-child-not-stopped|$P|s/\t\tkill -TERM \"\\\$CHILD\" 2>\/dev\/null\n//"
"wrapper-pulls-file|$P|s/sha256sum \\\\\\\$f \| cut -c1-64/cat \\\\\\\$f/"
"check-nv-watch-no-exit|$T|s/(log \"FAIL NV fallback path seen[^\n]*\n\s*)exit 1/\1exit 0/"
"check-logcat-printed|$T|s/a=\\\$\(printf '%s\\\\n' \"\\\$L\" \| grep -cE \"\\\$NV_FALLBACK\"\)/a=\\\$(printf '%s\\\\n' \"\\\$L\" | grep -E \"\\\$NV_FALLBACK\")/"
"check-logcat-echoed|$T|s/(  a=\\\$\(printf)/  echo \"\\\$L\" > \/dev\/kmsg\n\1/"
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

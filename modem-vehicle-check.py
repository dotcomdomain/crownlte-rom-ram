#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""
crownlte ROM-in-RAM MODEM builds: static safety check of the PID1 modem code
(romram.h RR_MODEM block, romram-nvcheck.h), of templates/modem-check.sh and
gen_payload.py next to it, and of built MODEM ramdisk directories.

 V1 the block devices (EFS, RADIO) are opened O_RDONLY only, after
    BLKROGET == 1 is checked; no O_WRONLY/O_RDWR/O_TRUNC on them;
 V2 the RAM copies sit on read-only loop devices (LO_FLAGS_READ_ONLY,
    BLKROGET on the loop) and are verified by a third read through the loop;
 V3 EFS is mounted MS_RDONLY with "noload" and checked read-only;
 V4 RADIO is exposed only in RR_MODEM_RADIO (M1) builds, as a 0440 node;
 V5 MODEM cannot be built with TEE_T2; a failed copy ends the ROM stage
    (RR_DO), so cbd never runs without the RAM copies;
 V6 the built rootfs holds no EFS file bytes (only efs-ro/list), the m0
    build has the probe and no RADIO code path, the m1 build no probe;
 V7 the NV guard (fix round 1): rild's nv_data.bin check runs on the EFS
    copy before RADIO exists; in M1 a failure ends the stage (no RADIO, no
    CP boot), in M0 it is logged only; the guard only reads;
 V8 modem-check.sh (fix round 1, S5): /efs and /mnt/vendor/efs must be the
    same read-only loop ext4 mount, creating a file and a directory must
    fail with EROFS on both, the RUN-SHEET values are enforced per stage
    (ds_detect 2, simslotcount 2, 8 rmnet; m0 RADIO absent + OFFLINE; m1
    RADIO 0440 root:radio ro + ONLINE late), the NV fallback lines are
    counted and fail the check, the nv watch exits 1 on a hit; a failed or
    empty logcat/kmsg capture FAILs (R2 S7); no EFS content and no logcat
    text is printed;
 V9 gen_payload.py and the built rc pass the stage to modem-check.sh and
    (m1 only) run the nv watch with reboot_on_failure;
 V10 (R2 S6) M1 only: the NV reference barrier (romram-nvref.h) reads the
    record in the last 4 KiB of the RECOVERY partition and the EFS copy's
    nv_data.bin read-only, compares size and sha256 of the whole file, logs
    no hash or size, and a failure ends the stage before RADIO exists;
 V12 (R3 S10) modem-m1-run.sh's RECOVERY handling: run-trial.sh and its
    restore image checked, RECOVERY normal before, armed from run-trial.sh
    on, the only phone write is dd of the verified bright image to RECOVERY
    on 4.9, verified independently, traps on EXIT/INT/TERM clean up and
    verify, run-trial.sh's status propagated;
 V11 (R2 S6) modem-m1-run.sh: M1_GO gate, pack checksum, zero image tail,
    4.9 only, two equal size/sha256 samples (the only values leaving the
    phone; never printed), run-trial.sh unchanged, patched copy deleted.
usage: modem-vehicle-check.py <romram.h> [<build-dir> m0|m1]...
       (romram-nvcheck.h, templates/modem-check.sh and gen_payload.py are
       read from the directory of <romram.h>)
"""
import os, re, sys

fails, checks = [], 0
def check(c, m):
    global checks
    checks += 1
    if not c:
        fails.append(m)

D = os.path.dirname(os.path.abspath(sys.argv[1]))
src = open(sys.argv[1]).read()
nvh = open(os.path.join(D, "romram-nvcheck.h")).read()
tpl = open(os.path.join(D, "templates", "modem-check.sh")).read()
gen = open(os.path.join(D, "gen_payload.py")).read()

m = re.search(r"#ifdef RR_MODEM\n#if defined\(RR_TEE_T2\).*?#endif /\* RR_MODEM \*/", src, re.S)
check(m is not None, "RR_MODEM block not found")
blk = m.group(0) if m else ""
code = re.sub(r"/\*.*?\*/", "", blk, flags=re.S)

check("#error" in blk, "V5 TEE_T2 exclusion missing")
opens = re.findall(r"open\(([^;]*?)\)", code)
for o in opens:
    if "node" in o:      # the real partition
        check("O_RDONLY" in o and "O_RDWR" not in o and "O_WRONLY" not in o,
              "V1 partition open not read-only: " + o)
copyfn = re.search(r"static int rr_modem_ram_copy\(.*?\n\}\n", code, re.S)
check(copyfn is not None and re.search(r"ioctl\(in, BLKROGET, &ro\) \|\| ro != 1", copyfn.group(0)) is not None,
      "V1 BLKROGET on the source")
check(not re.search(r"\b(O_WRONLY|O_TRUNC|BLKROSET\s*,\s*&zero|pwrite|BLKDISCARD|BLKZEROOUT)\b", code),
      "V1 write-capable call in the modem block")
check("LO_FLAGS_READ_ONLY" in code, "V2 loop not read-only")
check(re.search(r"ioctl\(loop, BLKROGET, &ro\) \|\| ro != 1", code) is not None, "V2 loop BLKROGET")
check(re.search(r"rr_sha_at0\(loop, lhash", code) and "strcmp(hash, lhash)" in code, "V2 third read")
check(re.search(r'rr_mount\(lnode, RR_EFS_DST, "ext4",\s*MS_RDONLY \| MS_NOSUID \| MS_NODEV \| MS_NOEXEC, "noload"\)', code)
      is not None, "V3 EFS mount flags")
check("rr_ro_mounted(RR_EFS_DST)" in code, "V3 read-only re-check")
radio = None
for r in re.finditer(r"#ifdef RR_MODEM_RADIO(.*?)#else", code, re.S):
    if '"RADIO"' in r.group(1):
        radio = r
check(radio is not None and "S_IFBLK | 0440" in radio.group(1) and "chmod(dst, 0440)" in radio.group(1),
      "V4 RADIO node mode")
check(code.count('"RADIO"') == 1 and radio is not None and '"RADIO"' in radio.group(1), "V4 RADIO only in M1")
check(re.search(r'RR_DO\("modem-efs-radio", rr_modem_setup\(nblk\)\);', src) is not None,
      "V5 modem setup is not fatal on failure")

# V7 the NV guard
check('#include "romram-nvcheck.h"' in blk, "V7 NV guard header not included in the modem block")
g = re.search(r'nv = rr_nv_check_path\(RR_EFS_DST "/nv_data.bin"\);\n#ifdef RR_MODEM_RADIO\n(.*?)\n#else\n(.*?)\n#endif',
              code, re.S)
check(g is not None, "V7 NV guard call on the EFS copy's nv_data.bin not found")
if g:
    check(re.search(r'\tif \(nv\) \{\n\t\trr_log\("modem: NV guard FAIL[^;]*;\n\t\treturn -EBADMSG;\n\t\}',
                    g.group(1)) is not None,
          "V7 M1 NV guard failure does not end the stage")
    check("return" not in g.group(2), "V7 M0 NV guard must log only")
    check(code.find("rr_nv_check_path") < code.find('rr_modem_ram_copy(nblk, "RADIO"'),
          "V7 NV guard runs after RADIO is exposed")
nvc = re.sub(r"/\*.*?\*/", "", nvh, flags=re.S)
check(not re.search(r"\b(O_RDWR|O_WRONLY|O_CREAT|O_TRUNC)\b|\b(write|pwrite|unlink|rename|ftruncate|fopen)\s*\(",
                    nvc), "V7 the NV guard can write")
check("O_RDONLY | O_CLOEXEC | O_NOFOLLOW" in nvc, "V7 NV guard open flags")
for k, v in (("RR_NV_HDR", "0x80000"), ("RR_NV_DATA", "0x80010"), ("RR_NV_LEN_SHIFT", "19")):
    check(re.search(r"#define %s\t%s\b" % (k, v), nvc) is not None, "V7 %s is not rild's %s" % (k, v))

# V8 modem-check.sh
t = "\n".join(l for l in tpl.splitlines() if not l.lstrip().startswith("#"))
check(len(re.findall(r'\*"Read-only file system"\*\) log "ok (create|mkdir) in \$m refused: EROFS" ;;', t)) == 2,
      "V8 EROFS is not required for both create and mkdir")
check(t.count('*) bad "create in $m failed without EROFS" ;;') == 1 and
      t.count('*) bad "mkdir in $m failed without EROFS" ;;') == 1, "V8 a non-EROFS failure passes")
check('rm -f "$T"; bad "a file could be created in $m"' in t and
      'rmdir "$T.d"; bad "a directory could be created in $m"' in t, "V8 a successful write passes")
check('for m in "$P" /efs; do' in t, "V8 the write tests do not cover both aliases")
check('E1=$(mnt_line $P)' in t and 'E2=$(mnt_line /efs)' in t and 'for l in "$E1" "$E2"; do' in t,
      "V8 both mounts are not checked")
check('[ -n "$D1" ] && [ "$D1" = "$D2" ] || bad' in t, "V8 the two aliases are not compared")
check('[ -n "$S1" ] && [ "$S1" = "$S2" ] || bad' in t, "V8 the two file systems are not compared")
check(re.search(r'\*\) bad "EFS mount is not a read-only loop ext4', t) is not None and
      '" ext4 ro,"*' in t, "V8 the mount type/flags are not enforced")
check('[ "$(cat /sys/block/$LP/ro 2>/dev/null)" = 1 ] || bad' in t, "V8 the loop is not checked read-only")
for want, msg in (('[ "$DS" = 2 ] || bad', "ds_detect"), ('[ "$SC" = 2 ] || bad', "simslotcount"),
                  ('[ "$RM" = 8 ] || bad', "rmnet count"),
                  ('if [ -e "$R" ]; then bad "by-name/RADIO exists in M0"', "m0 RADIO absent"),
                  ('[ "$MS" = OFFLINE ] || bad', "m0 OFFLINE"),
                  ('[ "$RS" = "440 root:radio" ] || bad', "m1 RADIO mode"),
                  ('[ "$RO" = 1 ] || bad', "m1 RADIO read-only"),
                  ('bad "by-name/RADIO missing in M1"', "m1 RADIO present"),
                  ('[ "$STAGE" != late ] || [ "$MS" = ONLINE ] || bad', "m1 ONLINE late"),
                  ('  *) bad "NV fallback path seen ($N lines)" ;;', "NV fallback fails the check"),
                  ('  blind*) bad "NV fallback lines cannot be counted ($N)" ;;', "blind capture fails the check")):
    check(want in t, "V8 %s not enforced" % msg)
nvl = re.search(r"NV_FALLBACK='([^']*)'", t)
check(nvl is not None, "V8 NV fallback list missing")
need = ("Create default Nv data", "Create Def Nv failed", "Def Nv restored", "Nv restored", "NvBackup rebuilt",
        "check sum NvDataPath invalid", "No valid backup data", "RFS_NV_RESTORE", "create default NV",
        "default nv file create fail", r"create NV\(", "create_empty_nv", r"ERR! NV\(", "nv not exist",
        "EFS filesystem error")
for s in need:
    check(nvl is not None and s in nvl.group(1).split("|"), "V8 NV fallback list lacks %r" % s)
# R2 S7: the captures are checked; their text is only counted, never printed
cmds = [l.strip() for l in t.splitlines() if re.search(r"(?:^|\$\(|[;|&(]\s*)\s*(?:logcat|dmesg)\s", l)]
check(cmds == ['L=$(logcat -d -b all 2>/dev/null) || { echo blind-logcat; return; }',
               'K=$(dmesg 2>/dev/null) || { echo blind-kmsg; return; }'], "V8 logcat/kmsg capture unchecked")
check('case "$L" in *"beginning of main"*) ;; *) echo blind-logcat; return ;; esac' in t and
      'case "$K" in *"crownlte-romram: modem-check"*) ;; *) echo blind-kmsg; return ;; esac' in t,
      "V8 an empty capture is not blindness")
check("a=$(printf '%s\\n' \"$L\" | grep -cE \"$NV_FALLBACK\")" in t and
      "k=$(printf '%s\\n' \"$K\" | grep -cE \"$NV_FALLBACK\")" in t and
      '[ -n "$a" ] && [ -n "$k" ] || { echo blind-grep; return; }' in t, "V8 NV lines not counted")
uses = re.findall(r'[^\n]*"\$[LK]"[^\n]*', t)
check(len(uses) == 4 and all(re.search(r'^\s*(?:case "\$[LK]" in|[ak]=\$\(printf \'%s\\n\' "\$[LK]" \| grep -cE )', u)
                             for u in uses), "V8 logcat/kmsg text printed")
check(re.search(r'blind\*\)\n\s*log "FAIL NV watch is blind \(\$n\): M1 stops now"\n\s*exit 1 ;;', t) is not None,
      "V8 a blind nv watch does not exit 1")
check(re.search(r'log "FAIL NV fallback path seen[^\n]*\n\s*exit 1', t) is not None, "V8 nv watch does not exit 1")
check(not re.search(r"\b(cat|od|xxd|hexdump|strings|head|tail|dd|md5sum|sha\w*sum|base64|cp)\b[^\n|;]*"
                    r"(\$P/|/efs/|/mnt/vendor/efs/)", t), "V8 EFS file content read")
check(re.search(r"\b(sha\w*sum|md5sum|xxd|od|hexdump|base64)\b", t) is None, "V8 content digests/dumps")

# V10 the NV reference barrier (R2 S6), M1 only
nrh = open(os.path.join(D, "romram-nvref.h")).read()
nrc = re.sub(r"/\*.*?\*/", "", nrh, flags=re.S)
gm = g.group(1) if g else ""
check(re.search(r'\tnv = rr_modem_nvref\(nblk\);\n\tif \(nv\) \{\n\t\trr_log\("modem: NV reference FAIL[^;]*;\n\t\treturn -EBADMSG;\n\t\}',
                gm) is not None, "V10 an NV reference failure does not end the M1 stage")
check(gm.find("rr_nv_check_path") < 0 and gm.find("rr_modem_nvref(nblk)") >= 0 and
      code.find("rr_modem_nvref(nblk)") < code.find('rr_modem_ram_copy(nblk, "RADIO"'),
      "V10 the NV reference runs after RADIO is exposed")
rf = re.search(r"#ifdef RR_MODEM_RADIO\n#include \"romram-nvref.h\"\n(.*?)\n#endif", code, re.S)
check(rf is not None and 'strcmp(rr_blocks[i].partname, "RECOVERY")' in rf.group(1) and
      "in = open(node, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);" in rf.group(1) and
      "ioctl(in, BLKROGET, &ro) || ro != 1" in rf.group(1) and
      'open(RR_EFS_DST "/nv_data.bin", O_RDONLY | O_CLOEXEC | O_NOFOLLOW)' in rf.group(1),
      "V10 RECOVERY/nv_data.bin not read read-only, or the reader not M1-only")
check(not re.search(r"\b(O_RDWR|O_WRONLY|O_CREAT|O_TRUNC)\b|\b(write|pwrite|unlink|rename|ftruncate|fopen)\s*\(", nrc),
      "V10 the NV reference code can write")
check("#define RR_NVREF_BLOCK\t4096" in nrc and '#define RR_NVREF_MAGIC\t"CROWNLTE-NVREF-1\\n"' in nrc and
      "(off_t)(refbytes - RR_NVREF_BLOCK)" in nrc, "V10 record location/magic")
check(re.search(r"\tif \(n != ref.size\)\n\t\treturn RR_NVREF_SIZE;\n\treturn strcmp\(hex, ref.sha\) \? RR_NVREF_MISMATCH : RR_NVREF_OK;", nrc)
      is not None, "V10 the whole file (size and sha256) is not compared")
gm_args = re.sub(r'"(?:\\.|[^"\\])*"', '""', gm)   # the log text itself is not an argument
check(not re.search(r'rr_log\([^;]*(ref\.sha|\bhex\b|\bbytes\b|\bsize\b)', gm_args),
      "V10 a hash or size is logged")

# V11 the PC wrapper modem-m1-run.sh (R2 S6)
wr = open(os.path.join(D, "modem-m1-run.sh")).read()
wrc = "\n".join(l for l in wr.splitlines() if not l.lstrip().startswith("#"))
for want, msg in (('[ "${M1_GO:-}" = 1 ] || {', "M1_GO gate"),
                  ("sha256sum -c --quiet SHA256SUMS", "pack checksum"),
                  ("[ \"$(tail -c 4096 \"$D/recovery.img\" | tr -d '\\000' | wc -c)\" = 0 ]", "zero tail"),
                  ('[ "$R1" = "$R2" ] ||', "two equal samples"),
                  ('case "$($A shell uname -r 2>/dev/null | tr -d \'\\r\')" in 4.9.*) return 0 ;; *) return 1 ;; esac',
                   "4.9 only"),
                  ('"$RT" "$RUN" "$SECS" "$CAP" &\nCHILD=$!\nwait "$CHILD"', "run-trial.sh unchanged, waited for"),
                  ('cmp -s -n $((SZ - 4096)) "$D/recovery.img" "$PATCHED"', "only the tail patched")):
    check(want in wrc, "V11 modem-m1-run.sh: %s" % msg)
su = re.findall(r"su -c '([^']*)'", wrc)
nvsu = [s for s in su if "nv_data" in s or "efs" in s]
check(len(nvsu) == 1 and not re.search(r"\b(cat|cp|dd|od|xxd|base64|head|tail|adb pull)\b", nvsu[0]) and
      "sha256sum" in nvsu[0] and "stat -c %s" in nvsu[0], "V11 the phone command reads more than NV size and hash")
check(not re.search(r"(log|echo|printf)[^\n]*\$\{?(NVSHA|R1|R2)\b", wrc), "V11 the NV hash is printed")
check("pull" not in wrc, "V11 something is pulled off the phone")

# V12 the wrapper's RECOVERY handling (R3 S10)
RESTORE = "8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e"
check("\nRESTORE=%s\n" % RESTORE in wrc and 'grep -q "^RESTORE=$RESTORE\\$" "$RT" ||' in wrc and
      'grep -q "RECOVERY STILL ARMED" "$RT" ||' in wrc, "V12 run-trial.sh and its restore image not checked")
dds = [s for s in su if re.search(r"\bdd\b", s)]
check(dds == ["dd if=$BRIGHT of=/dev/block/by-name/RECOVERY bs=4194304 conv=fsync 2>&1 | tail -1; sync"] and
      "\nBRIGHT=/data/local/tmp/bright-recovery.img\n" in wrc, "V12 the wrapper writes anything but the normal RECOVERY")
vr = re.search(r"\nverify_recovery\(\) \{\n(.*?)\n\}\n", wrc, re.S)
check(vr is not None and vr.group(1).find("if ! on_49; then") >= 0 and
      vr.group(1).find("if ! on_49; then") < vr.group(1).find("dd if=$BRIGHT") and
      0 <= vr.group(1).find('if [ "$bh" != "$RESTORE" ]; then') < vr.group(1).find("dd if=$BRIGHT") and
      'rh=$(recovery_sha)' in vr.group(1) and 'if [ "$rh" = "$RESTORE" ]; then' in vr.group(1) and
      vr.group(1).count("ARMED=0") == 1, "V12 RECOVERY not independently verified on 4.9 before/after a restore")
ox = re.search(r"\non_exit\(\) \{\n(.*?)\n\}\n", wrc, re.S)
check(ox is not None and 'kill -TERM "$CHILD"' in ox.group(1) and '[ -n "$PATCHED" ] && rm -f "$PATCHED"' in ox.group(1) and
      re.search(r'if \[ "\$ARMED" = 1 \]; then\n\t\tverify_recovery \|\| \{ \[ "\$rc" = 0 \] && rc=3; \}', ox.group(1))
      is not None and "RECOVERY MAY STILL BE ARMED" in ox.group(1), "V12 the exit path does not clean up and verify")
check("\ntrap on_exit EXIT\n" in wrc and "exit 130' INT" in wrc and "exit 143' TERM" in wrc,
      "V12 the traps are missing")
check(wrc.find("\nARMED=1\n") >= 0 and wrc.find("\nARMED=1\n") < wrc.find('"$RT" "$RUN"'),
      "V12 RECOVERY is not marked armed before run-trial.sh")
check(re.search(r'\nexit "\$rc"\t# on_exit', wrc) is not None, "V12 run-trial.sh's status is not propagated")
pre = re.search(r'\nif \[ "\$\(recovery_sha\)" = "\$RESTORE" \]; then\n\tVERIFIED=1\nelse[^\n]*\n(.*?)\nfi\n', wrc, re.S)
check(pre is not None and wrc.find(pre.group(0)) < wrc.find("\nARMED=1\n") and "exit 1" in pre.group(1) and
      not re.search(r"\$A |verify_recovery|\bdd\b", pre.group(1)),
      "V12 RECOVERY not checked normal before the trial, or the refusal writes")
# R4 S11: "not armed" only after a hash verification in this invocation
check("\nVERIFIED=0\t" in wrc and wrc.count("VERIFIED=1") == 2 and wrc.count("RECOVERY not armed") == 1 and
      ox is not None and re.search(r'\tif \[ "\$VERIFIED" = 1 \] && \[ "\$ARMED" = 0 \]; then\n\t\tlog "RESULT: rc=\$rc; '
                                   r'RECOVERY not armed', ox.group(1)) is not None and
      vr is not None and "\t\t\tARMED=0\n\t\t\tVERIFIED=1\n" in vr.group(1) and
      "\nVERIFIED=0\t# from here RECOVERY may change" in wrc,
      "V12 the RESULT line can say not armed without a verification (R4 S11)")

# V9 gen_payload.py
for want, msg in (("/dev/crownlte/modem-check.sh boot {MODEM}", "boot stage arg"),
                  ("/dev/crownlte/modem-check.sh late {MODEM}", "late stage arg"),
                  ("service crownlte_modem_nv_watch /system/bin/sh /dev/crownlte/modem-check.sh nv m1", "nv watch"),
                  ("    reboot_on_failure reboot,crownlte-modem-nv\n", "nv watch reboot_on_failure"),
                  ("\"    start crownlte_modem_nv_watch\"", "nv watch start")):
    check(want in gen, "V9 gen_payload.py: %s" % msg)

# V13 (R6, Sol R1 S4): the calibration import runs only after a passing list
# check of the whole-EFS copy; the live-calibration rule (content of the K
# files not compared) applies only to that copy check.
mstart = src.find("/* 5e-modem: whole-EFS read-only RAM copy")
mpart = src[mstart:src.find("#else", mstart)] if mstart >= 0 else ""
check(re.search(r"error = rr_efs_apply\(RR_EFS_LIST, NULL, RR_EFS_DST, RR_EFS_CHECK_COPY, &efs_n\);\n"
                r"\s*if \(error\) \{\n\s*rr_log\([^\n]*\);\n\s*\} else \{\n"
                r"(?:\s*rr_log\([^\n]*\n[^\n]*\);\n|\s*/\*.*?\*/\n)*?"
                r"\s*rr_efs_kcal\(RR_EFS_LIST, RR_EFS_DST\);\n\s*\}\n", mpart, re.S) is not None,
      "V13 the calibration import is not confined to a passing list check")
check(mpart.count("rr_efs_kcal(") == 1, "V13 more than one calibration import in the modem path")
check("error = check == RR_EFS_CHECK_COPY && rr_efs_is_live(rel) ? rr_efs_size_is(fd, size)" in src,
      "V13 the live-calibration rule is not limited to the copy check")
check(re.search(r"rr_efs_nlive = 0;\n\s*if \(check == RR_EFS_CHECK_COPY\) \{", src) is not None and
      re.search(r"if \(l\[0\] != 'K' \|\| sscanf\(l, \"K %255s %31s\", rel, slot\) != 2 \|\|", src) is not None,
      "V13 live files not taken from the K lines of the copy check only")
# R7 (Sol R2 S13): exactly the two path/slot pairs, both compared
live_tab = re.search(r"static const char \*const live\[\]\[2\] = \{\n(.*?)\n\s*\};", src, re.S)
check(live_tab is not None and
      re.findall(r'\{ "([^"]+)", "([^"]+)" \}', live_tab.group(1)) ==
      [("FactoryApp/gyro_cal_data", "gyro_cal_data"), ("FactoryApp/baro_delta", "baro_delta")],
      "V13 the live-calibration pairs are not exactly gyro_cal_data and baro_delta")
check(re.search(r"strcmp\(rel, live\[j\]\[0\]\)\)\n\s*continue;\n\s*if \(!strcmp\(slot, live\[j\]\[1\]\)\)\n"
                r"\s*canonical = 1;\n\s*else\n\s*other = 1;", src) is not None and
      "if (canonical && !other && rr_efs_nlive < RR_EFS_KCAL_MAX)" in src,
      "V13 the live rule does not require every K use of the file to target its own slot (R8 S23)")

# V15 (R8, Sol R3 S22): the M1 NV watch polls until the namespace teardown
# kills it, and logs its start and every poll (positive evidence)
nvb = re.search(r'if \[ "\$STAGE" = nv \]; then\n(.*?)\nfi\n', tpl, re.S)
nvt = nvb.group(1) if nvb else ""
check("\n  while :; do\n" in nvt and "sleep 30\n  done" in nvt and "exit 0" not in nvt,
      "V15 the nv watch ends before the teardown")
check('log "nv watch started' in nvt and re.search(r'0\) log "nv poll \$i: NV fallback lines 0" ;;', nvt)
      is not None and "i=$((i + 1))" in nvt, "V15 the nv watch does not log its start and every poll")

# V14 (R7, M0 HW r6): the boot-time checks and the M0 probe run once per boot;
# a second start after a framework restart only says so and exits.
check(re.search(r'RAN=/dev/crownlte/\.modem-check-\$STAGE\.ran\nif \[ -e "\$RAN" \]; then\n'
                r'  log "already ran in this boot: second start skipped \(framework restart\)"\n  exit 0\nfi\n'
                r'mkdir "\$RAN" 2>/dev/null \|\| \{ log "FAIL cannot record the first run"; exit 1; \}\n', tpl)
      is not None, "V14 modem-check.sh can run twice in one boot")
check(tpl.find('RAN=/dev/crownlte/') < tpl.find('if [ "$STAGE" = nv ]; then'),
      "V14 the once-per-boot guard is not before the first check")
probe_c = os.path.join(D, "modem-m0-probe.c")
if os.path.exists(probe_c):
    pc = open(probe_c).read()
    check(re.search(r'if \(mkdir\("/dev/crownlte/\.modem-m0-probe\.ran", 0700\)\) \{\n\t\tif \(errno == EEXIST\) \{\n'
                    r'\t\t\tsay\("already ran in this boot: second start skipped \(framework restart\)"\);\n'
                    r'\t\t\treturn 0;\n\t\t\}', pc) is not None and
          pc.find('.modem-m0-probe.ran') < pc.find('say("start (M0'),
          "V14 modem-m0-probe can run twice in one boot")
else:
    check(False, "V14 modem-m0-probe.c not found next to romram.h")

for i in range(2, len(sys.argv) - 1, 2):
    b, stage = sys.argv[i], sys.argv[i + 1]
    root = os.path.join(b, "rootfs", "crownlte")
    efs = os.path.join(root, "efs-ro")
    files = sorted(os.listdir(efs)) if os.path.isdir(efs) else []
    check(files in ([], ["list"]), "V6 %s: EFS bytes in the ramdisk: %s" % (b, files))
    # V13 (R9, Sol R4 S30): the live-calibration selection in PID1 parses K lines
    # more leniently than the importer (rr_efs_kcal: "K %255s %31s%n" and nothing
    # after); every K line actually packed must be exactly "K <path> <slot>", one
    # slot per path, so no shipped list can reach the difference.
    if files == ["list"]:
        kl = [l for l in open(os.path.join(efs, "list")).read().split("\n") if l.startswith("K")]
        check(all(re.fullmatch(r"K [^\s]{1,255} [^\s]{1,31}", l) for l in kl),
              "V13 %s: a packed K line is not exactly 'K <path> <slot>'" % b)
        check(len({l.split(" ")[1] for l in kl}) == len(kl), "V13 %s: a packed file is fed to two slots" % b)
    check(open(os.path.join(root, "modem")).read().strip() == stage, "V6 %s: stage file" % b)
    probe = os.path.exists(os.path.join(root, "modem-m0-probe"))
    check(probe == (stage == "m0"), "V6 %s: probe presence" % b)
    init = open(os.path.join(b, "init"), "rb").read()
    check((b"RADIO RAM copy on read-only loop" in init) == (stage == "m1"), "V6 %s: RADIO path" % b)
    check(b"EFS RAM copy on read-only loop" in init, "V6 %s: EFS path" % b)
    check((b"modem: NV reference FAIL" in init) == (stage == "m1") and
          (b"NV reference ok: nv_data.bin equals the 4.9 reference" in init) == (stage == "m1"),
          "V10 %s: NV reference barrier only in m1" % b)
    check((b"modem: NV guard FAIL" in init) == (stage == "m1") and
          (b"NV guard (M0, log only)" in init) == (stage == "m0"), "V7 %s: NV guard variant" % b)
    rc = open(os.path.join(root, "init.diag.rc")).read()
    check("crownlte_efs_ro" not in rc, "V6 %s: efs-ro tmpfs helper still in rc" % b)
    check("/dev/crownlte/modem-check.sh boot %s\n" % stage in rc and
          "/dev/crownlte/modem-check.sh late %s\"\n" % stage in rc, "V9 %s: rc stage args" % b)
    nvw = re.search(r"service crownlte_modem_nv_watch [^\n]*\n((?:    [^\n]*\n)*)", rc)
    if stage == "m1":
        check(nvw is not None and "modem-check.sh nv m1" in rc and
              "    reboot_on_failure reboot,crownlte-modem-nv\n" in nvw.group(1) and
              "\n    start crownlte_modem_nv_watch\n" in rc, "V9 %s: nv watch service" % b)
    else:
        check(nvw is None and "crownlte_modem_nv_watch" not in rc, "V9 %s: nv watch in m0" % b)
    check(open(os.path.join(root, "modem-check.sh")).read() == tpl, "V8 %s: modem-check.sh differs" % b)

for f in fails:
    print("FAIL", f)
print("modem-vehicle-check: %s %d checks" % ("FAIL %d of" % len(fails) if fails else "PASS", checks))
sys.exit(1 if fails else 0)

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
    counted and fail the check, the nv watch exits 1 on a hit; no EFS
    content and no logcat text is printed;
 V9 gen_payload.py and the built rc pass the stage to modem-check.sh and
    (m1 only) run the nv watch with reboot_on_failure.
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
check(re.search(r"ioctl\(in, BLKROGET, &ro\) \|\| ro != 1", code) is not None, "V1 BLKROGET on the source")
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
    check(re.search(r"\tif \(nv\) \{\n.*?\n\t\treturn -EBADMSG;\n\t\}", g.group(1), re.S) is not None,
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
                  ('[ "$N" = 0 ] || bad "NV fallback path seen', "NV fallback fails the check")):
    check(want in t, "V8 %s not enforced" % msg)
nvl = re.search(r"NV_FALLBACK='([^']*)'", t)
check(nvl is not None, "V8 NV fallback list missing")
need = ("Create default Nv data", "Create Def Nv failed", "Def Nv restored", "Nv restored", "NvBackup rebuilt",
        "check sum NvDataPath invalid", "No valid backup data", "RFS_NV_RESTORE", "create default NV",
        "default nv file create fail", r"create NV\(", "create_empty_nv", r"ERR! NV\(", "nv not exist",
        "EFS filesystem error")
for s in need:
    check(nvl is not None and s in nvl.group(1).split("|"), "V8 NV fallback list lacks %r" % s)
check(re.search(r'logcat -d -b all 2>/dev/null \| grep -cE "\$NV_FALLBACK"', t) is not None and
      re.search(r'dmesg 2>/dev/null \| grep -cE "\$NV_FALLBACK"', t) is not None, "V8 NV lines not counted")
# every logcat/dmesg command (not the words in log text) ends in a count
cmds = [l for l in t.splitlines() if re.search(r"(?:^|\$\(|[;|&(]\s*)\s*(?:logcat|dmesg)\s", l)]
check(len(cmds) == 2 and all(re.search(r"\|\s*grep -cE ", l) for l in cmds), "V8 logcat/kmsg text printed")
check(re.search(r'log "FAIL NV fallback path seen[^\n]*\n\s*exit 1', t) is not None, "V8 nv watch does not exit 1")
check(not re.search(r"\b(cat|od|xxd|hexdump|strings|head|tail|dd|md5sum|sha\w*sum|base64|cp)\b[^\n|;]*"
                    r"(\$P/|/efs/|/mnt/vendor/efs/)", t), "V8 EFS file content read")
check(re.search(r"\b(sha\w*sum|md5sum|xxd|od|hexdump|base64)\b", t) is None, "V8 content digests/dumps")

# V9 gen_payload.py
for want, msg in (("/dev/crownlte/modem-check.sh boot {MODEM}", "boot stage arg"),
                  ("/dev/crownlte/modem-check.sh late {MODEM}", "late stage arg"),
                  ("service crownlte_modem_nv_watch /system/bin/sh /dev/crownlte/modem-check.sh nv m1", "nv watch"),
                  ("    reboot_on_failure reboot,crownlte-modem-nv\n", "nv watch reboot_on_failure"),
                  ("\"    start crownlte_modem_nv_watch\"", "nv watch start")):
    check(want in gen, "V9 gen_payload.py: %s" % msg)

for i in range(2, len(sys.argv) - 1, 2):
    b, stage = sys.argv[i], sys.argv[i + 1]
    root = os.path.join(b, "rootfs", "crownlte")
    efs = os.path.join(root, "efs-ro")
    files = sorted(os.listdir(efs)) if os.path.isdir(efs) else []
    check(files in ([], ["list"]), "V6 %s: EFS bytes in the ramdisk: %s" % (b, files))
    check(open(os.path.join(root, "modem")).read().strip() == stage, "V6 %s: stage file" % b)
    probe = os.path.exists(os.path.join(root, "modem-m0-probe"))
    check(probe == (stage == "m0"), "V6 %s: probe presence" % b)
    init = open(os.path.join(b, "init"), "rb").read()
    check((b"RADIO RAM copy on read-only loop" in init) == (stage == "m1"), "V6 %s: RADIO path" % b)
    check(b"EFS RAM copy on read-only loop" in init, "V6 %s: EFS path" % b)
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

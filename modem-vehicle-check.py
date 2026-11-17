#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""
crownlte ROM-in-RAM MODEM builds: static safety check of the PID1 modem code
(romram.h RR_MODEM block) and of a built MODEM ramdisk directory.

 V1 the block devices (EFS, RADIO) are opened O_RDONLY only, after
    BLKROGET == 1 is checked; no O_WRONLY/O_RDWR/O_TRUNC on them;
 V2 the RAM copies sit on read-only loop devices (LO_FLAGS_READ_ONLY,
    BLKROGET on the loop) and are verified by a third read through the loop;
 V3 EFS is mounted MS_RDONLY with "noload" and checked read-only;
 V4 RADIO is exposed only in RR_MODEM_RADIO (M1) builds, as a 0440 node;
 V5 MODEM cannot be built with TEE_T2; a failed copy ends the ROM stage
    (RR_DO), so cbd never runs without the RAM copies;
 V6 the built rootfs holds no EFS file bytes (only efs-ro/list), the m0
    build has the probe and no RADIO code path, the m1 build no probe.
usage: modem-vehicle-check.py <romram.h> [<build-dir> m0|m1]...
"""
import os, re, sys

fails, checks = [], 0
def check(c, m):
    global checks
    checks += 1
    if not c:
        fails.append(m)

src = open(sys.argv[1]).read()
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
radio = re.search(r"#ifdef RR_MODEM_RADIO(.*?)#else", code, re.S)
check(radio is not None and "S_IFBLK | 0440" in radio.group(1) and "chmod(dst, 0440)" in radio.group(1),
      "V4 RADIO node mode")
check(code.count('"RADIO"') == 1 and radio and '"RADIO"' in radio.group(1), "V4 RADIO only in M1")
check(re.search(r'RR_DO\("modem-efs-radio", rr_modem_setup\(nblk\)\);', src) is not None,
      "V5 modem setup is not fatal on failure")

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
    rc = open(os.path.join(root, "init.diag.rc")).read()
    check("crownlte_efs_ro" not in rc, "V6 %s: efs-ro tmpfs helper still in rc" % b)

for f in fails:
    print("FAIL", f)
print("modem-vehicle-check: %s %d checks" % ("FAIL %d of" % len(fails) if fails else "PASS", checks))
sys.exit(1 if fails else 0)

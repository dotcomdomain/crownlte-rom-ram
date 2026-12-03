#!/bin/bash
# crownlte ROM-in-RAM diagnostic ramdisk build (gekko; scratch in /dev/shm).
# Usage: build.sh <build-dir>   (build-dir must not exist)
set -euo pipefail
SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
B=$1
K=/mnt/ssd/host-builds/kernel-upgrade
P=$K/backups-20261103/partitions
TR=$K/rom-ram/testroot
test ! -e "$B"
mkdir -p "$B"
cd "$B"
exec > >(tee build.log) 2>&1

# 0. SHA256 helper reused verbatim from Codex rom-read.h (hardware-tested 2026-10-16).
{
  echo '/* SPDX-License-Identifier: GPL-2.0 */'
  echo '/* SHA-256 reused verbatim from diagnostic-init-rom-exec-fix1-20261016-build/rom-read.h */'
  echo '#ifndef ROMRAM_SHA256_H'
  echo '#define ROMRAM_SHA256_H'
  echo '#include <errno.h>'; echo '#include <stdint.h>'
  echo '#include <stdio.h>'
  echo '#include <string.h>'
  sed -n '/^struct rom_sha {/,/^struct rom_part {/p' /root/kernel-upgrade/diagnostic-init-rom-exec-fix1-20261016-build/rom-read.h | sed '$d'
  echo '#endif'
} > romram-sha256.h
cp "$SRC"/init.c "$SRC"/romram.h "$SRC"/romram-host-test.c "$SRC"/gen_payload.py .
cp "$SRC"/romram-handshake.h "$SRC"/romram-cache.h "$SRC"/romram-handshake-test.c "$SRC"/romram-handshake-mutants.sh .
cp -r "$SRC"/templates .
if [ "${TEE_T2:-0}" = 1 ]; then cp "$SRC"/tee-t2-run.c "$SRC"/t2-seccomp-fixture.c .; fi
# MODEM=m0|m1: kernel Documentation/crownlte/modem-1.md (gen_payload.py checks the value)
if [ -n "${MODEM:-}" ]; then
  cp "$SRC"/modem-m0-probe.c "$SRC"/romram-nvcheck.h "$SRC"/modem-nvcheck-test.c "$SRC"/modem-nvcheck-mutants.sh .
  cp "$SRC"/romram-nvref.h "$SRC"/modem-nvref-test.c "$SRC"/modem-nvref-mutants.sh "$SRC"/modem-m1-run.sh .
  echo "MODEM=$MODEM"
fi

# 1. Composite read-only root from the partition backups (as the phone mounts them).
if ! mountpoint -q "$TR"; then
  mkdir -p "$TR"
  mount -o ro,loop,noload "$P/SYSTEM.img" "$TR"
  mount -o ro,loop,noload "$P/VENDOR.img" "$TR/vendor"
  mount -o ro,loop,noload "$P/ODM.img" "$TR/odm"
fi

# 2. Payload. ADB=1 needs ADB_PUBKEY (host adbkey.pub; public key only).
if [ "${ADB:-0}" = 1 ]; then
  test -f "${ADB_PUBKEY:-}"
  ADB_PUBKEY=$(readlink -f "$ADB_PUBKEY"); export ADB_PUBKEY
  echo "ADB=1 ADB_ROOT=${ADB_ROOT:-0} pubkey $ADB_PUBKEY sha256 $(sha256sum < "$ADB_PUBKEY" | cut -c1-64)"
fi
# EFS_RO_DIR=<dir with MANIFEST>: read-only RAM copies of selected EFS files
# (gen_payload.py checks every sha256; file bytes are never printed).
if [ -n "${EFS_RO_DIR:-}" ]; then
  test -f "$EFS_RO_DIR/MANIFEST"
  EFS_RO_DIR=$(readlink -f "$EFS_RO_DIR"); export EFS_RO_DIR
  echo "EFS_RO_DIR=$EFS_RO_DIR MANIFEST sha256 $(sha256sum < "$EFS_RO_DIR/MANIFEST" | cut -c1-64)"
fi
# Shell templates must at least parse (POSIX sh; the phone runs mksh).
for s in templates/*.sh; do sh -n "$s"; done
DEADLINE=${DEADLINE:-600} python3 gen_payload.py "$TR" payload

# 3a. Host test of the PID1 handshake, kernel log drain, forwarding writer and
# log cache (romram-handshake.h, romram-cache.h), then its mutation check.
gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined \
    -fno-sanitize-recover=all -fno-omit-frame-pointer romram-handshake-test.c -o romram-handshake-test
if ! ./romram-handshake-test > handshake-test.log 2>&1; then cat handshake-test.log; exit 1; fi
tail -n 2 handshake-test.log
bash romram-handshake-mutants.sh > handshake-mutants.log 2>&1 || { cat handshake-mutants.log; exit 1; }
tail -n 1 handshake-mutants.log

# 3b. Host test of the manifest verifier against the real images (+ negatives).
# MODEM: also the whole-EFS copy check (RR_EFS_CHECK_COPY, M0 HW 2026-11-19)
gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined \
    -fno-omit-frame-pointer ${MODEM:+-DRR_MODEM} romram-host-test.c -o romram-host-test
M=payload/crownlte/manifest.txt
python3 - "$M" <<'EOF'
import sys
lines = open(sys.argv[1]).read().splitlines()
def w(name, ls): open(name, 'w').write('\n'.join(ls) + '\n')
i = next(k for k, l in enumerate(lines) if l.startswith('F ') and ' keep /vendor/etc/init/' in l)
bad = lines[:]; f = bad[i].split(' '); f[1] = '0' * 64; bad[i] = ' '.join(f); w('neg-sha.txt', bad)
i = next(k for k, l in enumerate(lines) if l.startswith('F ') and '/system/etc/init/' in l and ' keep ' in l)
w('neg-unknown.txt', lines[:i] + lines[i + 1:])
w('neg-absent.txt', lines + ['A /system/etc/init/hw/init.rc'])
EOF
EFS_ARGS=()
EL=payload/crownlte/efs-ro/list
if [ -f "$EL" ]; then
  # efs-ro: populate + re-check into empty dirs, and a wrong-sha list that must be refused.
  awk '/^F / && !d { $7 = "0000000000000000000000000000000000000000000000000000000000000000"; d = 1 } 1' \
    "$EL" > neg-efs-sha.txt
  EFS_OK=$(mktemp -d efs-host-ok-XXXXXX); EFS_BAD=$(mktemp -d efs-host-bad-XXXXXX)
  EFS_ARGS=("$EL" payload/crownlte/efs-ro "$EFS_OK" neg-efs-sha.txt "$EFS_BAD")
fi
# MODEM: the copy-check fixture (R6, Sol R1 S9), last argument, also without
# EFS_RO_DIR (R7, Sol R2 S12)
if [ -n "${MODEM:-}" ]; then EFS_CP=$(mktemp -d efs-host-copy-XXXXXX); EFS_ARGS+=("$EFS_CP"); fi
rc=0
./romram-host-test "$M" "$TR" payload/crownlte/sanitized neg-sha.txt neg-unknown.txt neg-absent.txt \
  "${EFS_ARGS[@]}" > host-test.log || rc=$?
if [ -f "$EL" ]; then rm -rf -- "$EFS_OK" "$EFS_BAD"; fi
if [ -n "${EFS_CP:-}" ]; then rm -rf -- "$EFS_CP"; fi
if [ $rc != 0 ]; then grep -v '^  log:' host-test.log; exit $rc; fi
cat host-test.log | grep -v '^  log:'

# 3c. MODEM: host test of the NV guard (romram-nvcheck.h), then its mutation
# check; synthetic 1 MiB files in a RAM directory (no phone data).
if [ -n "${MODEM:-}" ]; then
  NVT=/dev/shm/crownlte-romram-nvcheck
  mkdir "$NVT" "$NVT/test"
  gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined \
      -fno-sanitize-recover=all -fno-omit-frame-pointer -I. modem-nvcheck-test.c -o modem-nvcheck-test
  ./modem-nvcheck-test "$NVT/test" > nvcheck-test.log 2>&1 || { cat nvcheck-test.log; exit 1; }
  tail -n 1 nvcheck-test.log
  bash modem-nvcheck-mutants.sh . "$NVT/mut" > nvcheck-mutants.log 2>&1 || { cat nvcheck-mutants.log; exit 1; }
  tail -n 1 nvcheck-mutants.log
  # the M1 NV reference barrier (romram-nvref.h, R2 S6), fed a record made by
  # the PC wrapper modem-m1-run.sh for a random hash, then its mutation check
  NVH=$(head -c 4096 /dev/urandom | sha256sum | cut -c1-64)
  bash modem-m1-run.sh --make-record "$NVH" 1048576 "$NVT/nvref.rec"
  gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined \
      -fno-sanitize-recover=all -fno-omit-frame-pointer -I. modem-nvref-test.c -o modem-nvref-test
  ./modem-nvref-test "$NVT/test" "$NVT/nvref.rec" "$NVH" 1048576 > nvref-test.log 2>&1 ||
    { cat nvref-test.log; exit 1; }
  tail -n 1 nvref-test.log
  bash modem-nvref-mutants.sh . . "$NVT/nrm" > nvref-mutants.log 2>&1 || { cat nvref-mutants.log; exit 1; }
  tail -n 1 nvref-mutants.log
  rm -f "$NVT/mut/inc/romram-nvcheck.h" "$NVT/mut/inc/modem-nvcheck-test.c" "$NVT/mut/t" \
        "$NVT/mut/run.log" "$NVT/mut/cc.log" "$NVT/mut/tmp/nv_data.bin" "$NVT/test/nv_data.bin" \
        "$NVT/nvref.rec" "$NVT/test/recovery.img" "$NVT/nrm/inc/romram-nvref.h" \
        "$NVT/nrm/inc/romram-nvcheck.h" "$NVT/nrm/inc/modem-nvref-test.c" "$NVT/nrm/t" \
        "$NVT/nrm/run.log" "$NVT/nrm/cc.log" "$NVT/nrm/tmp/recovery.img" "$NVT/nrm/tmp/nv_data.bin"
  rmdir "$NVT/test" "$NVT/mut/inc" "$NVT/mut/tmp" "$NVT/mut" "$NVT/nrm/inc" "$NVT/nrm/tmp" "$NVT/nrm" "$NVT"
fi

# 4. Static PID1.
T2_CFLAGS=()
if [ "${TEE_T2:-0}" = 1 ]; then
  test "${DEADLINE:-600}" = 600
  T2_CFLAGS=(-DRR_TEE_T2)
fi
if [ "${ADB:-0}" = 1 ]; then T2_CFLAGS+=(-DRR_ADB); fi
case "${MODEM:-}" in
  m0) T2_CFLAGS+=(-DRR_MODEM -DRR_MODEM_PROBE) ;;
  m1) T2_CFLAGS+=(-DRR_MODEM -DRR_MODEM_RADIO) ;;
  "") ;;
  *) echo "MODEM=$MODEM"; exit 1 ;;
esac
aarch64-linux-gnu-gcc "${T2_CFLAGS[@]}" -static -std=gnu11 -Os -Wall -Wextra -Werror -Wno-format-truncation init.c -o init
aarch64-linux-gnu-readelf -h -l init > init-readelf.txt
if grep -q INTERP init-readelf.txt; then echo "init is dynamic"; exit 1; fi

# 5. Reproducible initramfs: /init + /crownlte payload.
mkdir rootfs
cp init rootfs/init; chmod 0755 rootfs/init
cp -r payload/crownlte rootfs/crownlte
if [ "${TEE_T2:-0}" = 1 ]; then
  gcc -I. -O1 -Wall -Wextra -Werror -Wno-unused-function t2-seccomp-fixture.c -o t2-seccomp-fixture
  ./t2-seccomp-fixture | tee t2-seccomp-fixture.log
  aarch64-linux-gnu-gcc -static -Os -Wall -Wextra -Werror tee-t2-run.c -o tee-t2-run
  cp tee-t2-run rootfs/crownlte/tee-t2-run
fi
if [ "${MODEM:-}" = m0 ]; then
  aarch64-linux-gnu-gcc -static -Os -Wall -Wextra -Werror modem-m0-probe.c -o modem-m0-probe
  cp modem-m0-probe rootfs/crownlte/modem-m0-probe
fi
if [ -n "${MODEM:-}" ] && [ -d rootfs/crownlte/efs-ro ]; then
  # MODEM: the efs-ro list stays (checked against the phone's own EFS copy);
  # the EFS file bytes are not packed (owner D4: EFS stays on the phone)
  find rootfs/crownlte/efs-ro -maxdepth 1 -type f -name "f*" -delete
  test -z "$(find rootfs/crownlte/efs-ro -type f ! -name list)"
fi
chmod 0644 rootfs/crownlte/* rootfs/crownlte/sanitized/*
chmod 0755 rootfs/crownlte/probe.sh rootfs/crownlte/init_user0.sh rootfs/crownlte rootfs/crownlte/sanitized
if [ -n "${MODEM:-}" ]; then chmod 0755 rootfs/crownlte/modem-check.sh; fi
if [ "${MODEM:-}" = m0 ]; then chmod 0755 rootfs/crownlte/modem-m0-probe; fi
chmod 0444 rootfs/crownlte/empty
if [ -d rootfs/crownlte/efs-ro ]; then
  chmod 0700 rootfs/crownlte/efs-ro; chmod 0400 rootfs/crownlte/efs-ro/*
fi
find rootfs -exec touch -h -d @0 {} +
(cd rootfs; find . -mindepth 1 | LC_ALL=C sort | sed 's|^\./||' | (echo .; cat) |
   cpio -o -H newc --reproducible --owner=0:0 2>/dev/null) | gzip -n -9 > diagnostic-initramfs.cpio.gz
(cd rootfs; find . -type f | LC_ALL=C sort | xargs sha256sum) > rootfs-SHA256SUMS
sha256sum init.c romram.h $(ls romram-nvcheck.h romram-nvref.h modem-m1-run.sh 2>/dev/null) romram-sha256.h romram-handshake.h romram-cache.h gen_payload.py templates/* init diagnostic-initramfs.cpio.gz \
  payload/crownlte/manifest.txt $(ls payload/crownlte/efs-ro/list 2>/dev/null) > SHA256SUMS
cat SHA256SUMS
echo BUILD-OK

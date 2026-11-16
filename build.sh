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
# TEE_T3=<stage> (needs TEE_T2=1): stage runner + one dedicated client
# (r1b: two, keymaster then gatekeeper). r1a/r1b are TEE R1 (read-only RPMB
# relay; kernel Documentation/crownlte/tee-r1.md).
T3_CLIENT2=
case "${TEE_T3:-}" in
  '') ;;
  a0|a1|a2|r1a) T3_CLIENT=km ;;
  b0|b1) T3_CLIENT=gk ;;
  r1b) T3_CLIENT=km; T3_CLIENT2=gk ;;
  *) echo "TEE_T3 must be a0|a1|a2|b0|b1|r1a|r1b"; exit 1 ;;
esac
if [ -n "${TEE_T3:-}" ]; then
  test "${TEE_T2:-0}" = 1
  cp "$SRC"/tee-t3-run.c "$SRC"/t3-seccomp-fixture.c "$SRC"/t3-pidns-fixture.c .
  cp "$SRC"/t3-rpmb-fixture.c "$SRC"/t3-rpmb-mutants.sh "$SRC"/t3-r1-gate-shtest.sh .
  cp -r "$SRC"/t3 .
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
gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -fsanitize=address,undefined \
    -fno-omit-frame-pointer romram-host-test.c -o romram-host-test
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
rc=0
./romram-host-test "$M" "$TR" payload/crownlte/sanitized neg-sha.txt neg-unknown.txt neg-absent.txt \
  "${EFS_ARGS[@]}" > host-test.log || rc=$?
if [ -f "$EL" ]; then rm -rf -- "$EFS_OK" "$EFS_BAD"; fi
if [ $rc != 0 ]; then grep -v '^  log:' host-test.log; exit $rc; fi
cat host-test.log | grep -v '^  log:'

# 4. Static PID1.
T2_CFLAGS=()
if [ "${TEE_T2:-0}" = 1 ]; then
  test "${DEADLINE:-600}" = 600
  T2_CFLAGS=(-DRR_TEE_T2)
  if [ -n "${TEE_T3:-}" ]; then T2_CFLAGS+=(-DRR_TEE_T3); fi
fi
if [ "${ADB:-0}" = 1 ]; then T2_CFLAGS+=(-DRR_ADB); fi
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
T3_SUMS=()
if [ -n "${TEE_T3:-}" ]; then
  # Bionic link inputs: libc.so/libdl.so of the verified SYSTEM image's runtime APEX.
  mkdir bionic
  unzip -p "$TR/system/apex/com.android.runtime.apex" apex_payload.img > bionic/rt.img
  debugfs -R 'dump /lib64/bionic/libc.so bionic/libc.so' bionic/rt.img
  debugfs -R 'dump /lib64/bionic/libdl.so bionic/libdl.so' bionic/rt.img
  rm bionic/rt.img
  printf '%s  %s\n' cbfa5f1675a5c009860223c0bdc042e6b3a1f65460419eff3f170f27dc796e9f bionic/libc.so \
    29d52f966a5fe42d412566402459b5a657f6fc73f859c94f6d2256bcbba8345c bionic/libdl.so | sha256sum -c
  # t3_client <km|gk> <output>: one bionic PIE client, checked like T3.
  t3_client() {
    local EXP=()
    if [ "$1" = km ]; then EXP=(-Wl,--export-dynamic-symbol=mc*); fi
    clang-18 --target=aarch64-linux-android30 -std=gnu11 -O2 -Wall -Wextra -Werror \
      -ffreestanding -nostdinc -isystem "$(clang-18 -print-resource-dir)/include" -fPIE \
      -fno-stack-protector -ffixed-x18 -fno-exceptions -fno-asynchronous-unwind-tables \
      -fuse-ld=lld -nostdlib -pie -Wl,--dynamic-linker=/system/bin/linker64 -Wl,-z,now \
      -Wl,-z,relro -Wl,-z,noexecstack -Wl,--hash-style=gnu -Wl,--no-undefined -Wl,--build-id=none \
      "${EXP[@]}" "t3/crownlte-t3-$1.c" bionic/libc.so bionic/libdl.so -o "$2"
    llvm-readelf-18 -h -l -d --dyn-syms "$2" > "$2-readelf.txt"
    grep -q 'Requesting program interpreter: /system/bin/linker64' "$2-readelf.txt"
    test "$(grep -c '(NEEDED)' "$2-readelf.txt")" = 2
    grep -q 'Shared library: \[libc.so\]' "$2-readelf.txt"
    grep -q 'Shared library: \[libdl.so\]' "$2-readelf.txt"
    grep -q 'FLAGS_1.*PIE' "$2-readelf.txt"
    if grep -qE 'TEXTREL|RUNPATH|RPATH' "$2-readelf.txt"; then echo "$2: TEXTREL/RPATH"; exit 1; fi
    NMC=$(awk '$7!="UND" && $5=="GLOBAL" && $8 ~ /^mc[A-Z]/' "$2-readelf.txt" | wc -l)
    if [ "$1" = km ]; then test "$NMC" = 9; else test "$NMC" = 0; fi
  }
  t3_client "$T3_CLIENT" t3-client
  T3_SHA=$(sha256sum t3-client | cut -c1-64)
  echo "t3-client ($T3_CLIENT) sha256 $T3_SHA"
  T3_DEFS=(-DT3_STAGE="\"$TEE_T3\"" -DT3_CLIENT_SHA="\"$T3_SHA\"")
  if [ -n "$T3_CLIENT2" ]; then
    t3_client "$T3_CLIENT2" t3-client2
    T3_SHA2=$(sha256sum t3-client2 | cut -c1-64)
    echo "t3-client2 ($T3_CLIENT2) sha256 $T3_SHA2"
    T3_DEFS+=(-DT3_CLIENT2_SHA="\"$T3_SHA2\"")
  fi
  gcc -I. -O2 -Wall -Wextra -Werror -Wno-unused-function "${T3_DEFS[@]}" t3-seccomp-fixture.c -o t3-seccomp-fixture
  ./t3-seccomp-fixture | tee t3-seccomp-fixture.log
  # TEE R1 relay accounting (gate + retry-aware end verdict), with mutants.
  gcc -I. -O1 -Wall -Wextra -Werror -Wno-unused-function "${T3_DEFS[@]}" t3-rpmb-fixture.c -o t3-rpmb-fixture
  ./t3-rpmb-fixture | tee t3-rpmb-fixture.log
  T3_DEFS="${T3_DEFS[*]}" bash ./t3-rpmb-mutants.sh | tee t3-rpmb-mutants.log
  grep -q '^t3 rpmb mutants: PASS' t3-rpmb-mutants.log
  # Sol R2-S3: do_client() runs the R1 STOP gate after its setup, right before
  # the client starts (close_extra_fds + client_pidns follow the gate)
  awk "/^static int do_client\(int idx\)/,/^}/" tee-t3-run.c > t3-do-client.txt
  grep -n -E "r1_stop_gate\(when\)|close_extra_fds\(\);|return client_pidns" t3-do-client.txt | cut -d: -f2- | tr -d "\t" > t3-do-client-order.txt
  printf "%s\n" "if (r1_stop_gate(when))" "close_extra_fds();" "return client_pidns(target, c->name, c->arg, &p, empty);" | cmp - t3-do-client-order.txt
  echo "t3 do_client order: R1 STOP gate, then close_extra_fds, then the client (checked)"
  # the real tee-t3.sh R1 gate functions with mocked dmesg/runner (Sol R2-S3)
  bash ./t3-r1-gate-shtest.sh templates/tee-t3.sh | tee t3-r1-gate-shtest.log
  grep -q '^t3 r1 gate shtest: PASS' t3-r1-gate-shtest.log
  # Client /proc isolation for real (root; private mount ns twice over).
  gcc -I. -O1 -Wall -Wextra -Werror -Wno-unused-function "${T3_DEFS[@]}" t3-pidns-fixture.c -o t3-pidns-fixture
  unshare --mount --propagation private ./t3-pidns-fixture | tee t3-pidns-fixture.log
  aarch64-linux-gnu-gcc -static -Os -Wall -Wextra -Werror -I. "${T3_DEFS[@]}" tee-t3-run.c -o tee-t3-run
  cp tee-t3-run rootfs/crownlte/tee-t3-run
  cp t3-client rootfs/crownlte/t3-client
  T3_SUMS=(tee-t3-run.c t3-seccomp-fixture.c t3-pidns-fixture.c t3-rpmb-fixture.c t3-rpmb-mutants.sh t3-r1-gate-shtest.sh t3/* bionic/libc.so bionic/libdl.so tee-t3-run t3-client)
  if [ -n "$T3_CLIENT2" ]; then
    cp t3-client2 rootfs/crownlte/t3-client2
    T3_SUMS+=(t3-client2)
  fi
fi
chmod 0644 rootfs/crownlte/* rootfs/crownlte/sanitized/*
chmod 0755 rootfs/crownlte/probe.sh rootfs/crownlte/init_user0.sh rootfs/crownlte rootfs/crownlte/sanitized
chmod 0444 rootfs/crownlte/empty
if [ -d rootfs/crownlte/efs-ro ]; then
  chmod 0700 rootfs/crownlte/efs-ro; chmod 0400 rootfs/crownlte/efs-ro/*
fi
find rootfs -exec touch -h -d @0 {} +
(cd rootfs; find . -mindepth 1 | LC_ALL=C sort | sed 's|^\./||' | (echo .; cat) |
   cpio -o -H newc --reproducible --owner=0:0 2>/dev/null) | gzip -n -9 > diagnostic-initramfs.cpio.gz
(cd rootfs; find . -type f | LC_ALL=C sort | xargs sha256sum) > rootfs-SHA256SUMS
sha256sum init.c romram.h romram-sha256.h romram-handshake.h romram-cache.h gen_payload.py templates/* init diagnostic-initramfs.cpio.gz   payload/crownlte/manifest.txt $(ls payload/crownlte/efs-ro/list 2>/dev/null) "${T3_SUMS[@]}" > SHA256SUMS
cat SHA256SUMS
echo BUILD-OK

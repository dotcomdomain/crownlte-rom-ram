#!/usr/bin/env python3
"""Generate the crownlte ROM-in-RAM payload (/crownlte in the initramfs).

Input: a read-only composite root laid out as on the phone after first-stage
mount: SYSTEM image at ROOT, VENDOR at ROOT/vendor, ODM at ROOT/odm (loop-mounted
read-only from the 2026-11-03 partition backups, which match the phone).

Output (OUT/crownlte):
  manifest.txt      P/W/D/F/L/A/R lines verified by romram.h before init runs
  sanitized/*.rc    disarmed copies, bind-mounted read-only over originals
  init.diag.rc, probe.sh, init_user0.sh, cmdline-extra, deadline_seconds,
  bypass_enabled, empty, payload-id
and OUT/sanitize-report.txt (unified diffs + every dangerous-pattern decision).

The generator refuses to finish if any rc line matches a storage-mutating
pattern that no explicit rule handles.
"""
import base64, difflib, hashlib, os, re, shlex, stat, struct, sys
from pathlib import Path

ROOT = Path(sys.argv[1])
OUT = Path(sys.argv[2])
TEMPLATES = Path(__file__).resolve().parent / 'templates'
DEADLINE = os.environ.get('DEADLINE', '300')
# SHOWCASE=1: probe.sh marks setup complete (RAM /data only) and opens Settings
# About phone, then the Android version page, for photos of the running build.
TEE_T2 = os.environ.get('TEE_T2', '0') == '1'
if TEE_T2 and DEADLINE != '600':
    raise SystemExit('TEE_T2 requires DEADLINE=600')
SHOWCASE = os.environ.get('SHOWCASE', '0') == '1'
# ADB=1: adb over the USB NCM link PID1 adds to its gadget (init.c, -DRR_ADB).
# ADB_PUBKEY names the host's adb PUBLIC key (adbkey.pub format); it is the
# only key installed (RAM /data/misc/adb/adb_keys). ADB_ROOT=1 additionally
# makes the container debuggable (ro.debuggable 0 -> 1) so `adb root` works.
ADB = os.environ.get('ADB', '0') == '1'
ADB_ROOT = os.environ.get('ADB_ROOT', '0') == '1'
if ADB_ROOT and not ADB:
    raise SystemExit('ADB_ROOT=1 requires ADB=1')
# EFS_RO_DIR=<dir>: read-only RAM copies of selected EFS files (the EFS
# partition is never mounted in ROM-RAM; the vendor Bluetooth HAL aborts
# without /efs/bluetooth/bt_addr). <dir>/MANIFEST, one entry per line:
#   D <path under efs, or .> <owner> <group> <mode> [<label>]
#   F <path under efs> <owner> <group> <mode> <sha256> <file in dir> [<label>]
#   K <path of an F entry> <slot>   (sensor hub S2: PID1 writes that read-only
#        copy once into the kernel's write-once calibration import
#        /sys/bus/spi/devices/spi20.0/efs_cal/<slot>, then seals it; slots
#        gyro_cal_data, calibration_data, baro_delta, hw_offset)
# Every file must match its sha256 here (build time) and again in PID1 (boot).
# An optional <label> must be what file_contexts gives /mnt/vendor/efs/<path>.
# File bytes are never printed.
EFS_RO_DIR = os.environ.get('EFS_RO_DIR', '')
# MODEM=m0|m1 (kernel Documentation/crownlte/modem-1.md, owner D2-D4): PID1
# copies the phone's own EFS (whole partition) into RAM, read-only loop,
# ext4 ro,noload on /mnt/vendor/efs; m1 also RADIO (CP firmware) as the
# container by-name/RADIO. An EFS_RO_DIR list is then only checked against
# that copy and feeds the kernel calibration; its file bytes are not packed.
MODEM = os.environ.get('MODEM', '')
if MODEM not in ('', 'm0', 'm1'):
    raise SystemExit('MODEM must be m0 or m1')
if MODEM and TEE_T2:
    raise SystemExit('MODEM cannot be combined with TEE_T2')
if MODEM and DEADLINE != '600':
    raise SystemExit('MODEM requires DEADLINE=600')
if EFS_RO_DIR and TEE_T2:
    raise SystemExit('EFS_RO_DIR cannot be combined with TEE_T2 (T2 mounts a real EFS copy there)')
EFS_AIDS = {'root': 0, 'system': 1000, 'radio': 1001, 'bluetooth': 1002, 'audio': 1005, 'wifi': 1010,
            'nfc': 1027, 'audioserver': 1041}
EFS_FILE_MAX = 4096  # romram.h RR_EFS_FILE_MAX
EFS_MAX = 48         # romram.h RR_EFS_MAX (D and F lines)
EFS_KCAL_MAX = 4     # romram.h RR_EFS_KCAL_MAX (K lines)
# K slot -> accepted size (crownlte_shub_s2.c s2_cal[] min/max)
EFS_KCAL_SLOTS = {'gyro_cal_data': (25, 25), 'calibration_data': (12, 64),
                  'baro_delta': (1, 10), 'hw_offset': (3, 3)}
# SHUB_S2=1 (sensor hub stage S2, owner decision 2026-11-14): the vendor lhd
# binary and lhd.conf are pinned by sha256 at build time and verified again by
# PID1 at boot (manifest F entries + /crownlte/shub-pins); lhd.conf must stream
# the patch from /dev/bbd_patch only, with no UrgentPatch and 3 MCU resets.
SHUB_S2 = os.environ.get('SHUB_S2', '0') == '1'
# AUDIO_A5=1 (audio stage A5, kernel crownlte-audio-a5): the vendor audio HAL
# needs nothing new in the container (HAL, mixer_paths.xml and the calliope
# firmware are on the read-only VENDOR image; /dev/vts_fio_dev stays absent).
# It requires EFS_RO_DIR to carry the Maxim DSM speaker calibration exactly as
# the phone has it (D maxim audioserver audio 0770 + F maxim/rdc_cal,
# rdc_cal_r, temp_cal audioserver audio 0660) and logs the sha256 of the
# vendor audio files this ramdisk was built against. Nothing is pinned or
# replaced; nothing in A5 reads the calibration (amps unbound until A6).
AUDIO_A5 = os.environ.get('AUDIO_A5', '0') == '1'
AUDIO_A5_EFS = {'maxim': 'D', 'maxim/rdc_cal': 'F', 'maxim/rdc_cal_r': 'F',
                'maxim/temp_cal': 'F'}
AUDIO_A5_VENDOR = ['/vendor/etc/mixer_paths.xml', '/vendor/etc/audio_policy_configuration.xml',
                   '/vendor/lib64/hw/audio.primary.universal9810.so',
                   '/vendor/lib/hw/audio.primary.universal9810.so',
                   '/vendor/lib64/libaudioproxy.so', '/vendor/lib/libaudioproxy.so',
                   '/vendor/firmware/calliope_sram.bin', '/vendor/firmware/calliope_dram.bin',
                   '/vendor/firmware/calliope_iva.bin']
SHUB_PINS = {
    '/vendor/bin/hw/lhd': (318024, 'b31c108021a42b641dfd09bf3b0c94b593c5a4fd5092a54f1d6df378d3931032'),
    '/vendor/etc/sensor/lhd.conf': (1263, '19a120f1b0076fa1491d8a254394879bc8fc9b767fdcd97fbb155f413d73eb0d'),
}

PARTS = [('SYSTEM', '/', 'SYSTEM.img'), ('VENDOR', '/vendor', 'VENDOR.img'), ('ODM', '/odm', 'ODM.img')]
BACKUPS = Path('/mnt/ssd/host-builds/kernel-upgrade/backups-20261103/partitions')
WALKS = ['/system/etc/init', '/system/system_ext/etc/init', '/system/product/etc/init', '/vendor/etc/init']
ABSENT = ['/odm/etc/init', '/init.samsungexynos9810.rc', '/init.samsung.rc']
EXTRA_FILES = ['/init.environ.rc', '/system/build.prop', '/vendor/build.prop', '/odm/etc/build.prop',
               '/vendor/etc/fstab.samsungexynos9810', '/system/bin/init', '/system/etc/ueventd.rc',
               '/vendor/etc/ueventd.rc', '/system/etc/selinux/plat_sepolicy.cil',
               '/vendor/etc/selinux/vendor_sepolicy.cil',
               # v6: TEE client chokepoints and VINTF manifests (see EMPTY / VINTF_DROP)
               '/vendor/lib64/hw/keystore.mdfpp.so', '/vendor/lib64/libMcClient.so',
               '/vendor/lib/libMcClient.so', '/vendor/etc/vintf/manifest.xml',
               '/vendor/etc/vintf/manifest/android.hardware.biometrics.fingerprint-service.samsung.xml',
               # v11: feature file whose service would wait for an absent HAL (see FEATURE_DROP)
               '/vendor/etc/permissions/android.hardware.fingerprint.xml']
EMPTY = {
    '/vendor/etc/init/vendor_flash_recovery.rc': 'service runs /vendor/bin/install-recovery.sh (rewrites RECOVERY)',
    '/system/etc/init/misctrl.rc': 'service misctrl (root, writes the misc partition)',
    '/system/etc/init/uncrypt.rc': 'services uncrypt/setup-bcb/clear-bcb (write the misc partition BCB)',
    # v6: Trustonic TEE clients. The ROM stage already refuses to run if a TEE
    # is present; these keep every TEE client from starting at all.
    '/vendor/etc/init/mobicore.rc': 'service mobicore (mcDriverDaemon, Trustonic TEE daemon)',
    '/vendor/etc/init/android.hardware.gatekeeper@1.0-service.rc':
        'service vendor.gatekeeper-1-0 (gatekeeper.exynos9810.so, Trustonic TA client)',
    '/vendor/etc/init/android.hardware.drm@1.2-service.widevine.rc':
        'service vendor.drm-widevine-hal-1-2 (liboemcrypto, Widevine L1 TA client)',
    '/vendor/etc/init/vendor.samsung.hardware.security.widevine.keyprovisioning@1.0-service.rc':
        'service vendor.wvkprov_server_hal (Widevine key provisioning, TEE)',
    '/vendor/etc/init/android.hardware.biometrics.fingerprint-service.samsung.rc':
        'service vendor.fingerprint-default (libbauthserver/libbauthtzcommon, fingerprint TA client)',
    '/vendor/lib64/hw/keystore.mdfpp.so':
        'MDFPP keymaster TA client module (ro.hardware.keystore=mdfpp). Masked, hw_get_module_by_class() '
        'fails and android.hardware.keymaster@3.0-impl logs "Could not find any keystore module, using '
        'software-only implementation."; km_compat then uses that insecure HAL as the TEE device',
    '/vendor/lib64/libMcClient.so': 'Trustonic client library (64-bit): every TEE client fails to load',
    '/vendor/lib/libMcClient.so': 'Trustonic client library (32-bit): every TEE client fails to load',
    # v11: Lineage HALs whose hardware nodes do not exist on 6.12. They keep
    # running but register nothing, so LineageHardwareManager's
    # waitForDeclaredService() blocked system_server's main thread (Watchdog).
    '/vendor/etc/init/vendor.lineage.touch-service.samsung.rc':
        'service vendor.touch-hal (needs /sys/class/sec/tsp/cmd, /sys/class/sec/sec_epen; touch is off in the DT)',
    '/vendor/etc/init/vendor.lineage.livedisplay-service.samsung-exynos.rc':
        'service vendor.livedisplay-hal-samsung-exynos (needs /sys/class/mdnie/mdnie/*; no mdnie driver on 6.12)',
}
# v6: HALs whose services are disabled above are also removed from the device
# VINTF manifest, so nothing blocks in getService()/waitForDeclaredService().
VINTF_DROP = {
    '/vendor/etc/vintf/manifest.xml': ['android.hardware.drm', 'android.hardware.gatekeeper',
                                       'vendor.samsung.hardware.security.widevine.keyprovisioning',
                                       # v11: hardware absent, see EMPTY
                                       'vendor.lineage.touch', 'vendor.lineage.livedisplay'],
    '/vendor/etc/vintf/manifest/android.hardware.biometrics.fingerprint-service.samsung.xml':
        ['android.hardware.biometrics.fingerprint'],
}
# v11: system features whose framework service would wait forever for a HAL
# that cannot exist in this boot. android.hardware.fingerprint makes SystemServer
# start FingerprintService; with no real IFingerprint declared (its HAL is a TEE
# client, disabled since v6) it falls back to the "virtual" instance and waits
# for IVirtualHal/virtual, which this build does not ship. Removing the feature
# is what a device without a usable fingerprint sensor declares.
FEATURE_DROP = {
    '/vendor/etc/permissions/android.hardware.fingerprint.xml': ['android.hardware.fingerprint'],
}
# v14: read-only property overrides, applied by replacing the verified prop
# file in the container. Each key must be defined exactly once in that file,
# with the expected old value, and in no other prop file init loads. The
# replacement differs from the original in exactly those lines.
#  - ro.vendor.ddk.set.afbc 1 -> 0: libexynosdisplay (HWC client target) and
#    gralloc.universal9810 allocate AFBC-compressed buffers when it is 1. The
#    6.12 DPU path shows a black panel with the AFBC client target while the
#    q48 kernel display matrix reaches the panel on every window/channel, so
#    v14 tests the linear (uncompressed) client target.
PROP_SET = {
    '/vendor/build.prop': [('ro.vendor.ddk.set.afbc', '1', '0')],
}
# ADB_ROOT=1: this Lineage userdebug build ships ro.debuggable=0 (system/build.prop),
# so adbd answers `adb root` with "cannot run as root in production builds".
if ADB_ROOT:
    PROP_SET['/system/build.prop'] = [('ro.debuggable', '0', '1')]
# Other prop files init loads (must not define a PROP_SET key).
PROP_FILES = ['/system/build.prop', '/system/system_ext/etc/build.prop',
              '/system/product/etc/build.prop', '/system/etc/prop.default', '/vendor/default.prop',
              '/vendor/build.prop', '/odm/etc/build.prop', '/vendor/odm/etc/build.prop']
# v6: init.rc execs that would block boot on a TEE-backed HAL run in the background.
BACKGROUND_EXECS = {('/system/bin/vdc', 'keymaster', 'earlyBootEnded')}
DISARM_CMDS = {'mount_all', 'swapon_all', 'umount_all', 'remount_userdata'}
# int14 (kernel Documentation/crownlte/int13-fix.md section 4): PID1 owns the
# USB gadget (crownlte_diag bound to 10c00000.dwc3). The vendor usb.rc binds
# Android's configfs gadget g1 to the UDC: while PID1's gadget is bound that
# write fails (EBUSY, about once a second from the adb ffs-ready action), and
# if the UDC is ever re-created (a dwc3 role change or error recovery) g1
# could win the race and take adb's link. Disarmed: every write to g1/UDC in
# that file, and the android_usb writes of the adb ffs-ready action (no
# android_usb on 6.12: EACCES each time). Section headers stay, so no command
# moves to another trigger; setprop sys.usb.state and the g1 ID writes stay.
USB_RC = '/vendor/etc/init/init.samsungexynos9810.usb.rc'
USB_UDC = '/sys/kernel/config/usb_gadget/g1/UDC'
USB_ADB_ACTION = 'on property:sys.usb.ffs.ready=1 && property:sys.usb.config=adb'
DANGER_BINS = re.compile(r'(install-recovery|flash_recovery|misctrl|e2fsck|fsck|mke2fs|make_f2fs|mkfs|'
                         r'resize2fs|tune2fs|sgdisk|blkdiscard|sload_f2fs|e2fsdroid|uncrypt|^dd$)')
INIT_USER0 = '    exec u:r:su:s0 root root -- /system/bin/sh /dev/crownlte/init_user0.sh'
CMDLINE_EXTRA = ('androidboot.hardware=samsungexynos9810 androidboot.selinux=permissive '
                 'androidboot.init_rc=/dev/crownlte/init.diag.rc androidboot.mode=normal '
                 'androidboot.verifiedbootstate=orange androidboot.flash.locked=0 '
                 'androidboot.serialno=CROWNLTEROMRAM androidboot.bootloader=N960FROMRAMDIAG '
                 'androidboot.debug_level=0x4f4c androidboot.boot_devices=11120000.ufs')

sha = lambda b: hashlib.sha256(b).hexdigest()
report = []


def adb_pubkey(path):
    # One line "<base64 of the 524-byte RSA-2048 adb public key> <comment>".
    # Anything else, in particular a PEM private key, is refused.
    if not path:
        raise SystemExit('ADB=1 needs ADB_PUBKEY=<path of adbkey.pub>')
    raw = Path(path).read_bytes()
    if b'PRIVATE' in raw or b'BEGIN' in raw:
        raise SystemExit('ADB_PUBKEY looks like a private key; refusing')
    lines = raw.decode('ascii').splitlines()
    if len(lines) != 1 or ' ' not in lines[0]:
        raise SystemExit('ADB_PUBKEY: expected exactly one "<base64> <comment>" line')
    b64, comment = lines[0].split(' ', 1)
    blob = base64.b64decode(b64, validate=True)
    if len(blob) != 524:
        raise SystemExit(f'ADB_PUBKEY: not an adb RSA-2048 public key (decoded length {len(blob)})')
    words, exponent = struct.unpack_from('<I', blob, 0)[0], struct.unpack_from('<I', blob, 520)[0]
    if words != 64 or exponent != 65537:
        raise SystemExit(f'ADB_PUBKEY: not an adb RSA-2048 public key (words {words}, e {exponent})')
    if not comment or not all(0x20 < ord(c) < 0x7f or c == ' ' for c in comment):
        raise SystemExit('ADB_PUBKEY: bad comment')
    return lines[0]


ADB_KEY = adb_pubkey(os.environ.get('ADB_PUBKEY', '')) if ADB else None


def fc_label(cpath, is_dir):
    # file_contexts lookup as libselinux does it: last matching spec wins,
    # specs without regex meta characters (exact paths) win over regexes.
    exact = regex = None
    for f in ('/system/etc/selinux/plat_file_contexts', '/vendor/etc/selinux/vendor_file_contexts'):
        for l in host(f).read_text().splitlines():
            t = l.strip().split()
            if not t or t[0].startswith('#') or len(t) not in (2, 3):
                continue
            rx, ftype, ctx = (t[0], None, t[1]) if len(t) == 2 else t
            if ftype and ftype != ('-d' if is_dir else '--'):
                continue
            if re.fullmatch(rx, cpath):
                if re.search(r'[.^$?*+|\[({\\]', rx):
                    regex = ctx
                else:
                    exact = ctx
    return exact or regex


def efs_ro(src_dir):
    # Parse and verify EFS_RO_DIR/MANIFEST. Returns (list text for romram.h, {payload name: bytes}).
    d = Path(src_dir)
    name_re = re.compile(r'[A-Za-z0-9._-]+')
    out = ['# crownlte efs-ro list (generated by gen_payload.py from EFS_RO_DIR/MANIFEST)']
    files, dirs, seen = {}, set(), set()
    fsizes, kslots, klines = {}, set(), []
    for no, l in enumerate((d / 'MANIFEST').read_text().splitlines(), 1):
        t = l.split()
        if not t or t[0].startswith('#'):
            continue
        where = f'EFS_RO MANIFEST:{no}'
        if t[0] == 'K' and len(t) == 3:
            path, slot = t[1:3]
            if slot not in EFS_KCAL_SLOTS:
                raise SystemExit(f'{where}: unknown kernel cal slot {slot!r} (known: {sorted(EFS_KCAL_SLOTS)})')
            if path not in fsizes:
                raise SystemExit(f'{where}: K {path}: needs an earlier F line')
            lo, hi = EFS_KCAL_SLOTS[slot]
            if not lo <= fsizes[path] <= hi:
                raise SystemExit(f'{where}: K {path} -> {slot}: size {fsizes[path]} outside {lo}..{hi}')
            if slot in kslots:
                raise SystemExit(f'{where}: duplicate kernel cal slot {slot}')
            # R8 (Sol R3 S23): one slot per file (the copy check's exemption
            # for live calibration assumes it; PID1 also checks it)
            if any(l.split(' ')[1] == path for l in klines):
                raise SystemExit(f'{where}: K {path}: the file is already fed to a slot')
            kslots.add(slot)
            klines.append(f'K {path} {slot}')
            report.append(f'EFS_RO K {path} -> kernel efs_cal/{slot} ({fsizes[path]} bytes)')
            continue
        if t[0] == 'D' and len(t) in (5, 6):
            path, own, grp, mode = t[1:5]
            label = t[5] if len(t) == 6 else None
        elif t[0] == 'F' and len(t) in (7, 8):
            path, own, grp, mode, want, src = t[1:7]
            label = t[7] if len(t) == 8 else None
        else:
            raise SystemExit(f'{where}: expected D (4-5 fields) or F (6-7 fields)')
        if (path == '.') != (not out[1:]):
            raise SystemExit(f'{where}: "D ." must be the first entry, exactly once')
        if path != '.':
            parts = path.split('/')
            if any(not name_re.fullmatch(p) or p in ('.', '..') for p in parts):
                raise SystemExit(f'{where}: bad path {path!r}')
            parent = '/'.join(parts[:-1]) or '.'
            if parent not in dirs:
                raise SystemExit(f'{where}: parent {parent} needs an earlier D line')
        if path in seen:
            raise SystemExit(f'{where}: duplicate {path}')
        seen.add(path)
        if own not in EFS_AIDS or grp not in EFS_AIDS:
            raise SystemExit(f'{where}: unknown owner/group {own}:{grp} (known: {sorted(EFS_AIDS)})')
        if not re.fullmatch(r'0?[0-7]{3}', mode):
            raise SystemExit(f'{where}: mode must be octal 0000..0777')
        cpath = '/mnt/vendor/efs' + ('' if path == '.' else '/' + path)
        got = fc_label(cpath, t[0] == 'D')
        if label and got != label:
            raise SystemExit(f'{where}: file_contexts gives {cpath} {got}, MANIFEST expects {label}')
        efs_path = '/efs' + ('' if path == '.' else '/' + path)
        report.append(f'EFS_RO {t[0]} {path} {own}:{grp} {mode} label {got} '
                      f'(/efs alias rule: {fc_label(efs_path, t[0] == "D")})')
        ids = f'{EFS_AIDS[own]} {EFS_AIDS[grp]} {int(mode, 8):04o}'
        if t[0] == 'D':
            dirs.add(path)
            out.append(f'D {path} {ids}')
            continue
        if not re.fullmatch(r'[0-9a-f]{64}', want) or not name_re.fullmatch(src) or src in ('.', '..'):
            raise SystemExit(f'{where}: bad sha256 or source name')
        st = os.lstat(d / src)
        if not stat.S_ISREG(st.st_mode) or not 0 < st.st_size <= EFS_FILE_MAX:
            raise SystemExit(f'{where}: {src} must be a regular file of 1..{EFS_FILE_MAX} bytes')
        data = (d / src).read_bytes()
        if sha(data) != want:
            raise SystemExit(f'{where}: {src} sha256 does not match MANIFEST (bytes not printed)')
        pname = f'f{len(files)}'
        files[pname] = data
        fsizes[path] = len(data)
        out.append(f'F {path} {ids} {len(data)} {want} {pname}')
    if not files:
        raise SystemExit('EFS_RO MANIFEST: no F entries')
    if len(out) - 1 > EFS_MAX:
        raise SystemExit(f'EFS_RO MANIFEST: more than {EFS_MAX} entries')
    if len(klines) > EFS_KCAL_MAX:
        raise SystemExit(f'EFS_RO MANIFEST: more than {EFS_KCAL_MAX} K entries')
    out.extend(klines)
    return '\n'.join(out) + '\n', files


def prop_set(cpath, text):
    # Change 'key=old' to 'key=new'; the key must appear exactly once in cpath.
    lines = text.splitlines(keepends=True)
    out = list(lines)
    for key, old, new in PROP_SET[cpath]:
        hits = [i for i, l in enumerate(lines)
                if l.split('#', 1)[0].strip().split('=', 1)[0].strip() == key]
        if len(hits) != 1:
            raise SystemExit(f'PROP {cpath} {key}: {len(hits)} definitions')
        i = hits[0]
        if lines[i].rstrip('\r\n') != f'{key}={old}':
            raise SystemExit(f'PROP {cpath} {key}: line is {lines[i]!r}, expected {key}={old}')
        out[i] = f'{key}={new}\n'
        report.append(f'{cpath}:{i + 1}: PROP {key}={old} -> {key}={new}')
    changed = [i for i in range(len(lines)) if lines[i] != out[i]]
    if len(changed) != len(PROP_SET[cpath]) or len(out) != len(lines):
        raise SystemExit(f'PROP {cpath}: unexpected change set {changed}')
    return ''.join(out)


def feature_drop(cpath, text):
    # Remove <feature name="X" .../> lines from a permissions file; each exactly once.
    new = text
    for name in FEATURE_DROP[cpath]:
        pat = re.compile(r'[ \t]*<feature\s+name="' + re.escape(name) + r'"\s*/>[ \t]*\n')
        if len(pat.findall(new)) != 1:
            raise SystemExit(f'FEATURE drop {cpath} {name}: not exactly one match')
        new = pat.sub('', new)
        report.append(f'{cpath}: FEATURE drop {name}')
    import xml.dom.minidom
    xml.dom.minidom.parseString(new.encode())
    if '<permissions>' not in new:
        raise SystemExit('FEATURE result lost the permissions element ' + cpath)
    return new


def vintf_drop(cpath, text):
    # Remove whole <hal>...</hal> blocks by <name>; each name exactly once.
    names = VINTF_DROP[cpath]
    hit = {n: 0 for n in names}

    def cut(m):
        nm = re.search(r'<name>\s*([^<\s]+)\s*</name>', m.group(0))
        if nm and nm.group(1) in hit:
            hit[nm.group(1)] += 1
            report.append(f'{cpath}: VINTF drop {nm.group(1)}: ' + ' '.join(m.group(0).split()))
            return ''
        return m.group(0)

    new = re.sub(r'[ \t]*<hal\b[^>]*>.*?</hal>[ \t]*\n', cut, text, flags=re.S)
    for n, c in hit.items():
        if c != 1:
            raise SystemExit(f'VINTF drop {cpath} {n}: {c} matches')
    if '<manifest' not in new or '</manifest>' not in new:
        raise SystemExit('VINTF result lost the manifest element ' + cpath)
    return new


def host(cpath):
    return ROOT / cpath.lstrip('/')


def sanitize(cpath, text):
    """Return (new_text or None, decisions). Raises on unhandled danger."""
    out, changed, decisions = [], False, []
    section = ''
    for no, line in enumerate(text.splitlines(keepends=True), 1):
        s = line.strip()
        if not s or s.startswith('#'):
            out.append(line)
            continue
        try:
            tok = shlex.split(s, comments=False, posix=True)
        except ValueError:
            tok = s.split()
        cmd = tok[0] if tok else ''
        if cmd in ('on', 'service', 'import'):
            section = s
        why = None
        if cmd in DISARM_CMDS:
            why = 'disarm ' + cmd
        elif cpath == USB_RC and cmd == 'write' and len(tok) > 1 and tok[1] == USB_UDC:
            why = 'disarm g1 UDC write (PID1 owns the USB gadget)'
        elif (cpath == USB_RC and section == USB_ADB_ACTION and cmd == 'write' and len(tok) > 1
              and tok[1].startswith('/sys/class/android_usb/')):
            why = 'disarm android_usb write of the adb ffs-ready action (no android_usb on 6.12)'
        elif cmd == 'mount' and any(t.startswith('/dev/block') for t in tok[1:]):
            why = 'disarm block-device mount'
        elif cmd == 'write' and len(tok) > 1 and tok[1].startswith('/dev/block'):
            why = 'disarm block-device write'
        elif cmd in ('exec', 'exec_background') and any(DANGER_BINS.search(os.path.basename(t)) for t in tok[1:] if t.startswith('/')):
            why = 'disarm storage tool exec'
        elif cmd == 'exec' and '--' in tok and tuple(tok[tok.index('--') + 1:]) in BACKGROUND_EXECS:
            new = line.replace('exec ', 'exec_background ', 1)
            out.append('    # crownlte-rom-ram: ' + s + ' -> exec_background (TEE-backed HAL must not block boot)\n')
            out.append(new)
            decisions.append(f'{cpath}:{no}: exec -> exec_background: {s}')
            changed = True
            continue
        elif cmd == 'init_user0':
            out.append('    # crownlte-rom-ram: ' + s + ' -> bounded vdc call without reboot-to-recovery\n')
            out.append(INIT_USER0 + '\n')
            decisions.append(f'{cpath}:{no}: replace init_user0 with {INIT_USER0.strip()}')
            changed = True
            continue
        elif cmd == 'service' and len(tok) > 2 and DANGER_BINS.search(os.path.basename(tok[2])):
            if cpath not in EMPTY:
                raise SystemExit(f'UNHANDLED dangerous service {cpath}:{no}: {s}')
            decisions.append(f'{cpath}:{no}: service handled by EMPTY overlay: {s}')
        elif cmd in ('installkey',):
            decisions.append(f'{cpath}:{no}: keep {s} (no-op: ro.crypto.type never set)')
        if why:
            out.append('    # crownlte-rom-ram ' + why + ': ' + s + '\n')
            decisions.append(f'{cpath}:{no}: {why}: {s}')
            changed = True
        else:
            out.append(line)
    if cpath == USB_RC and not any('disarm g1 UDC write' in d for d in decisions):
        raise SystemExit(f'{USB_RC}: no g1 UDC write found to disarm (vendor file changed?)')
    return (''.join(out) if changed else None), decisions


def shub_s2_pins():
    # G6 (sensor hub S2): the exact 4.9 lhd and lhd.conf, checked here and by PID1.
    out = ['# crownlte sensor hub S2 pins (gen_payload.py SHUB_PINS): <path> <size> <sha256>']
    for c, (size, want) in sorted(SHUB_PINS.items()):
        data = host(c).read_bytes()
        if len(data) != size or sha(data) != want:
            raise SystemExit(f'SHUB_S2: {c} is {len(data)} bytes sha256 {sha(data)}, pinned {size} {want}')
        out.append(f'{c} {size} {want}')
        report.append(f'SHUB_S2 pin {c} {size} {want} ok')
    conf = host('/vendor/etc/sensor/lhd.conf').read_text()
    act = [l.strip() for l in conf.splitlines() if l.strip() and not l.strip().startswith('#')]
    keys = {}
    for l in act:
        k, _, v = l.partition('=')
        keys[k.strip()] = v.strip()   # the last assignment wins, as 4.9 lhd.conf:44 overrides :13
    want = {'LhePatch': '/dev/bbd_patch', 'LheMaxMcuResetTries': '3',
            'GpioNPowerPath': '/sys/class/sec/sensorhub/mcu_power',
            'GpioNStdbyPath': '/sys/class/sec/gps/GPS_PWR_EN/value'}
    for k, v in want.items():
        if keys.get(k) != v:
            raise SystemExit(f'SHUB_S2: lhd.conf {k}={keys.get(k)!r}, expected {v!r}')
    if any(k.lower().startswith('urgentpatch') for k in keys):
        raise SystemExit('SHUB_S2: lhd.conf has an UrgentPatch key')
    report.append('SHUB_S2 lhd.conf: LhePatch=/dev/bbd_patch, LheMaxMcuResetTries=3 (last), no UrgentPatch')
    return '\n'.join(out) + '\n'


def audio_a5_check(efs_list):
    # efs_list: the generated efs-ro list ("D path uid gid mode" / "F path uid gid mode ...")
    have = {}
    for l in efs_list.splitlines():
        t = l.split()
        if t and t[0] in ('D', 'F'):
            have[t[1]] = (t[0], t[2], t[3], t[4])
    for path, kind in AUDIO_A5_EFS.items():
        want = (kind, str(EFS_AIDS['audioserver']), str(EFS_AIDS['audio']),
                '0770' if kind == 'D' else '0660')
        if have.get(path) != want:
            raise SystemExit(f'AUDIO_A5: EFS_RO entry {path} is {have.get(path)}, expected {want}')
    report.append('AUDIO_A5 efs-ro: maxim 0770 + rdc_cal, rdc_cal_r, temp_cal 0660 audioserver:audio (read-only)')
    for cpath in AUDIO_A5_VENDOR:
        p = host(cpath)
        if not p.is_file():
            raise SystemExit(f'AUDIO_A5: {cpath} missing on the vendor image')
        data = p.read_bytes()
        report.append(f'AUDIO_A5 vendor {cpath} {len(data)} {sha(data)}')


def main():
    assert not OUT.exists(), OUT
    efs = efs_ro(EFS_RO_DIR) if EFS_RO_DIR else None
    if AUDIO_A5:
        if not efs:
            raise SystemExit('AUDIO_A5=1 needs EFS_RO_DIR with the /efs/maxim entries')
        audio_a5_check(efs[0])
    pay = OUT / 'crownlte'
    (pay / 'sanitized').mkdir(parents=True)
    lines = ['# crownlte ROM-in-RAM manifest (generated by gen_payload.py)']
    if TEE_T2:
        # Pin the executable and tracing tool in the verified manifest.
        EXTRA_FILES.extend(['/vendor/bin/mcDriverDaemon', '/system/bin/strace'])
    shub_pins = shub_s2_pins() if SHUB_S2 else None
    if SHUB_S2:
        EXTRA_FILES.extend(sorted(SHUB_PINS))
    for name, mp, img in PARTS:
        size = (BACKUPS / img).stat().st_size
        lines.append(f'P {name} {size} {mp}')
    for w in WALKS:
        lines.append(f'W {w}')
    repls = {}
    seen = set()

    def add_file(cpath, action_override=None):
        p = host(cpath)
        data = p.read_bytes()
        action = 'keep'
        if cpath in EMPTY:
            action = 'empty'
            report.append(f'{cpath}: EMPTY overlay: {EMPTY[cpath]}')
            if cpath.endswith('.rc'):
                sanitize(cpath, data.decode('utf-8', 'replace'))
        elif cpath in VINTF_DROP or cpath in FEATURE_DROP or cpath in PROP_SET:
            if cpath in VINTF_DROP:
                new = vintf_drop(cpath, data.decode('utf-8'))
                kind, ext = 'vintf_', '.xml'
            elif cpath in FEATURE_DROP:
                new = feature_drop(cpath, data.decode('utf-8'))
                kind, ext = 'feature_', '.xml'
            else:
                new = prop_set(cpath, data.decode('utf-8'))
                kind, ext = 'prop_', '.prop'
            # romram.h reads replacement names with %63s: keep them short
            rname = kind + sha(cpath.encode())[:16] + ext
            report.append(f'{cpath}: replacement sanitized/{rname}')
            (pay / 'sanitized' / rname).write_text(new)
            repls[rname] = new.encode()
            action = 'replace:' + rname
            report.append(''.join(difflib.unified_diff(
                data.decode().splitlines(True), new.splitlines(True), cpath, 'sanitized/' + rname)))
        elif cpath.endswith('.rc') or cpath == '/init.environ.rc':
            new, dec = sanitize(cpath, data.decode('utf-8'))
            report.extend(dec)
            if new is not None:
                rname = cpath.strip('/').replace('/', '_')
                (pay / 'sanitized' / rname).write_text(new)
                repls[rname] = new.encode()
                action = 'replace:' + rname
                report.append(''.join(difflib.unified_diff(
                    data.decode().splitlines(True), new.splitlines(True), cpath, 'sanitized/' + rname)))
        lines.append(f'F {sha(data)} {len(data)} {action} {cpath}')
        seen.add(cpath)

    for w in WALKS:
        for dirpath, dirnames, filenames in os.walk(host(w), followlinks=False):
            dirnames.sort()
            rel = '/' + str(Path(dirpath).relative_to(ROOT))
            lines.append(f'D {rel}')
            for fn in sorted(filenames + [d for d in dirnames if os.path.islink(os.path.join(dirpath, d))]):
                full = Path(dirpath) / fn
                c = rel + '/' + fn
                st = os.lstat(full)
                if stat.S_ISLNK(st.st_mode):
                    lines.append(f'L {c} {os.readlink(full)}')
                elif stat.S_ISREG(st.st_mode):
                    add_file(c)
                else:
                    raise SystemExit('unexpected type ' + c)
    for c in EXTRA_FILES:
        if c not in seen:
            add_file(c)
    for c in ABSENT:
        assert not os.path.lexists(host(c)), c
        lines.append(f'A {c}')
    for c in EMPTY:
        assert c in seen, 'EMPTY target not found ' + c
    for c in VINTF_DROP:
        assert c in seen, 'VINTF target not found ' + c
    for c in FEATURE_DROP:
        assert c in seen, 'FEATURE target not found ' + c
    assert not set(VINTF_DROP) & set(FEATURE_DROP)
    assert not set(PROP_SET) & (set(VINTF_DROP) | set(FEATURE_DROP))
    for c in PROP_SET:
        assert c in seen, 'PROP target not found ' + c
    keys = {k for v in PROP_SET.values() for k, _, _ in v}
    for f in PROP_FILES:
        if f in PROP_SET or not os.path.lexists(host(f)):
            continue
        for l in host(f).read_text(errors='replace').splitlines():
            k = l.split('#', 1)[0].strip().split('=', 1)[0].strip()
            assert k not in keys, f'PROP key {k} also defined in {f}'
    assert any('exec -> exec_background' in r and 'earlyBootEnded' in r for r in report), \
        'vdc keymaster earlyBootEnded not found'
    # build type must allow androidboot.selinux=permissive
    bp = host('/system/build.prop').read_text()
    assert 'ro.build.type=userdebug' in bp, 'system is not userdebug'
    for name, body in sorted(repls.items()):
        assert len(name) <= 63, 'replacement name too long for romram.h: ' + name
        lines.append(f'R {sha(body)} {len(body)} {name}')
    manifest = ('\n'.join(lines) + '\n').encode()
    (pay / 'manifest.txt').write_bytes(manifest)
    for t in ('init.diag.rc', 'probe.sh', 'init_user0.sh'):
        (pay / t).write_bytes((TEMPLATES / t).read_bytes())
    if TEE_T2:
        (pay / 'tee_t2').write_text('1\n')
        (pay / 'tee-t2.sh').write_bytes((TEMPLATES / 'tee-t2.sh').read_bytes())
        with (pay / 'init.diag.rc').open('a') as f:
            f.write('''
# T2: original mobicore.rc stays empty; no vendor driver preload list.
on post-fs-data
    start crownlte_tee_t2

service crownlte_tee_t2 /system/bin/sh /dev/crownlte/tee-t2.sh
    user root
    group root system log readproc
    seclabel u:r:su:s0
    disabled
    oneshot
''')
    if ADB:
        (pay / 'adb_keys').write_text(ADB_KEY + '\n')
        (pay / 'adb.sh').write_bytes((TEMPLATES / 'adb.sh').read_bytes())
        with (pay / 'init.diag.rc').open('a') as f:
            f.write('''
# ADB=1: adb over the USB NCM link (crownadb0) in PID1's composite gadget; the
# ACM log port is unchanged. adbd listens on TCP 5555 (no USB functionfs path:
# PID1 owns the UDC, so Android's g1 gadget never binds). adb.sh installs the
# host's public key into the RAM /data and configures the link.
on post-fs-data
    setprop service.adb.tcp.port 5555
    setprop persist.sys.usb.config adb
    start crownlte_adb
''' + ('''    # ADB_ROOT=1: Lineage gates adb root on its root-access setting (2 = ADB only)
    setprop persist.sys.root_access 2
''' if ADB_ROOT else '') + '''

# sys.usb.config=none (UsbDeviceManager switching functions) stops adbd; start
# it again so TCP adb survives. adbd's own restarts (adb root) are "restarting".
on property:init.svc.adbd=stopped && property:ro.boot.crownlte_adb=1
    start adbd

on property:init.svc.adbd=*
    write /dev/kmsg "<6>crownlte-romram: ADB init.svc.adbd=${init.svc.adbd}"

service crownlte_adb /system/bin/sh /dev/crownlte/adb.sh
    user root
    group root system shell log readproc inet net_admin net_raw
    seclabel u:r:su:s0
    disabled
    oneshot
''')
    if efs:
        efs_list, efs_files = efs
        (pay / 'efs-ro').mkdir()
        (pay / 'efs-ro' / 'list').write_text(efs_list)
        for pname, data in efs_files.items():
            (pay / 'efs-ro' / pname).write_bytes(data)
    if efs and not MODEM:
        (pay / 'efs-ro.sh').write_bytes((TEMPLATES / 'efs-ro.sh').read_bytes())
        with (pay / 'init.diag.rc').open('a') as f:
            f.write('''
# EFS_RO_DIR: PID1 made /mnt/vendor/efs a RAM tmpfs holding sha256-verified
# copies of a few EFS files and remounted it read-only; the EFS partition is
# never mounted. Labels need the loaded policy, so efs-ro.sh remounts rw, runs
# restorecon -R, remounts ro and then requires ro (mount flags + an EROFS write
# test). exec_start blocks init until it exits; reboot_on_failure turns any
# failure into a namespace reboot (ROM stage ends, the deadline restarts the
# phone), so the actions below and the vendor's never run on a writable efs.
# wait_for_prop covers a helper that never ran (exec_start error, e.g. a
# service parse failure): init then blocks here until the deadline.
# This file is parsed before its imports, so this runs before the vendor's
# "on fs" action, whose "mount none /mnt/vendor/efs /efs bind" then shows the
# same read-only mount at /efs (its restorecon/chown there fail with EROFS).
on fs
    exec_start crownlte_efs_ro
    wait_for_prop crownlte.efs_ro ok
    write /dev/kmsg "<6>crownlte-romram: efs-ro crownlte.efs_ro=ok; vendor on fs may proceed"

service crownlte_efs_ro /system/bin/sh /dev/crownlte/efs-ro.sh
    user root
    group root
    seclabel u:r:su:s0
    disabled
    oneshot
    reboot_on_failure reboot,crownlte-efs-ro
''')
    if MODEM:
        (pay / 'modem').write_text(MODEM + '\n')
        (pay / 'modem-check.sh').write_bytes((TEMPLATES / 'modem-check.sh').read_bytes())
        probe_svc = ('''
service crownlte_modem_probe /dev/crownlte/modem-m0-probe
    user root
    group root system radio log readproc
    seclabel u:r:su:s0
    disabled
    oneshot
''' if MODEM == 'm0' else '')
        # M1: the NV watch ends the stage (namespace reboot, then the usual
        # return to 4.9) on any rild/cbd NV restore or default-NV line
        nv_svc = ('''
service crownlte_modem_nv_watch /system/bin/sh /dev/crownlte/modem-check.sh nv m1
    user root
    group root system radio log readproc
    seclabel u:r:su:s0
    disabled
    oneshot
    reboot_on_failure reboot,crownlte-modem-nv
''' if MODEM == 'm1' else '')
        with (pay / 'init.diag.rc').open('a') as f:
            f.write(f'''
# MODEM={MODEM}: modem trial (kernel Documentation/crownlte/modem-1.md). PID1
# mounted the phone's own EFS as a read-only RAM copy on /mnt/vendor/efs
# {"and exposed the RADIO RAM copy as by-name/RADIO" if MODEM == 'm1' else "(no RADIO: G-CP is closed in M0)"}.
# modem-check.sh logs metadata only (mount flags, sizes, states).
on property:sys.boot_completed=1
    start crownlte_modem_check
    start crownlte_modem_check_late
{"    start crownlte_modem_probe" if MODEM == 'm0' else "    start crownlte_modem_nv_watch"}

service crownlte_modem_check /system/bin/sh /dev/crownlte/modem-check.sh boot {MODEM}
    user root
    group root system radio log readproc
    seclabel u:r:su:s0
    disabled
    oneshot

service crownlte_modem_check_late /system/bin/sh -c "sleep 300; /system/bin/sh /dev/crownlte/modem-check.sh late {MODEM}"
    user root
    group root system radio log readproc
    seclabel u:r:su:s0
    disabled
    oneshot
{probe_svc}{nv_svc}''')
    if shub_pins:
        (pay / 'shub-pins').write_text(shub_pins)
    extra = (' androidboot.crownlte_showcase=1' if SHOWCASE else '') + (' androidboot.crownlte_adb=1' if ADB else '')
    (pay / 'cmdline-extra').write_text(CMDLINE_EXTRA + extra + '\n')
    (pay / 'deadline_seconds').write_text(DEADLINE + '\n')
    (pay / 'bypass_enabled').write_text('1\n')
    (pay / 'empty').write_bytes(b'')
    adb_id = (f'; adb 1 key sha256 {sha((ADB_KEY + chr(10)).encode())} root {int(ADB_ROOT)}' if ADB else '')
    efs_id = (f'; efs-ro {len(efs[1])} files list sha256 {sha(efs[0].encode())}' if efs else '')
    efs_id += (f'; shub-s2 pins sha256 {sha(shub_pins.encode())}' if shub_pins else '')
    efs_id += (f'; modem {MODEM} (whole-EFS read-only RAM copy' + (', RADIO RAM copy' if MODEM == 'm1' else '') + '; efs-ro list check only)' if MODEM else '')
    (pay / 'payload-id').write_text(
        f'crownlte-rom-ram payload; manifest sha256 {sha(manifest)}; deadline {DEADLINE}s; '
        f'bypass enabled; showcase {int(SHOWCASE)}; rc replacements {sorted(repls)}; empties {sorted(EMPTY)}'
        f'{adb_id}{efs_id}\n')
    (OUT / 'sanitize-report.txt').write_text('\n'.join(report) + '\n')
    n = sum(1 for l in lines if l[:1] in 'FLDA')
    print(f'manifest entries={n} replacements={len(repls)} empties={len(EMPTY)} sha={sha(manifest)}')
    if efs:
        print(f'efs-ro: {len(efs[1])} files, sha ok (build time); list sha256 {sha(efs[0].encode())}')
    if shub_pins:
        print(f'shub-s2: lhd and lhd.conf pinned (sha ok, build time); pins sha256 {sha(shub_pins.encode())}')


main()

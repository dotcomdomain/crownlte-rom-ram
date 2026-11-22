# Run sheet: crownlte ROM-in-RAM diagnostic (q-romram, 2026-11-04)

Image: gekko `/mnt/ssd/host-builds/kernel-upgrade/rom-ram/pack-romram-20261104/recovery.img`
sha256 `829f8f183b394605526e8bf771f587b771af2e0ad19abbfb196feffa0145e8a4` (68,149,248 bytes).
Windows copy: `C:\Users\Patrick\tools\trial-romram-20261104\recovery.img`.

| input | sha256 |
|---|---|
| kernel Image (integration 31caf697c, build/integration-android-6.12.93; same as q25) | a3f7f56f71320edb30dad1fde1258c5dc2a885a3722271f9d4bcfc190ce2af8c |
| DTB exynos9810-crownlte-delayed-ufs-diag.dtb (same as q25; has crownlte,read-only-diagnostic, bootargs "panic=30 ro") | 7767600a4df2f6c04a04d88aa19266b6abb8143d3be8cc1d8a5834a039ef928d |
| ramdisk rom-ram/build-1/diagnostic-initramfs.cpio.gz (reproducible) | 7806c3592d3374cae23fdbfad94b3c9a142639883066944ea7bc40694c2fb88b |
| shim 3a3284e (INFORM normal fix) | loader 7bd73971fb484e1d0b96e0257f25c8da74a020d218e3006157350a6f4b0f94b8 |
| restore image (bright RECOVERY) | 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e |

## Before
- The phone must still run the Lineage build in the 2026-11-03 backups. The ROM stage checks SYSTEM/VENDOR/ODM
  partition sizes and the sha256 of 139 files (all init rc files, build.prop files, fstab, /system/bin/init,
  sepolicy cil). After an OTA it refuses to start Lineage init and logs `verify MISMATCH`/`UNKNOWN`. Nothing breaks,
  but the payload has to be regenerated: `rom-ram/src/build.sh <new dir>`.
- Hang risk is higher than in kernel-only trials, because Lineage userspace pokes much more hardware. Have Odin and
  bright-recovery.tar ready (RECOVERY-LOOP lesson).
- Flash RECOVERY and boot recovery with the usual procedure. The kernel, DTB and shim are the q25 ones.

## Serial (COM4, 1d6b:0104), exact frames, in order
1. Open the port. Send `CROWNLTE-UFS-READY-1\n`. The cached log starts flowing.
2. Wait for `UFS readiness snapshot complete; probe remains held` **and for it to arrive on the host**.
   Then send `CROWNLTE-UFS-PROBE-1\n`. In this trial the UFS probe is intended: it is the read-only guarded probe.
3. Send `CROWNLTE-ROMRAM-START-1\n`. It may follow PROBE right away. PID1 latches it and starts the ROM stage
   only after `UFS probe child reaped status=0 ok=1`.
   - Any other byte, or a wrong order, disables the UFS and ROM stages for this boot. Logging continues, and the
     restart still happens at 300 s.
   - The ROM stage refuses to start later than 240 s after PID1 start.
   - Do not close the port between the frames. EOF or a read error after READY also disables the stage.
   - Build-39 and later: when the stage is disabled, PID1 says so on the port with one line
     `CROWNLTE-UFS-DISABLED-1 reason=<reason> errno=<n>`, written at a line boundary. It is the answer to a
     READY sent while the stage is disabled (the cached log follows, so the capture holds the cause; before
     build-39 such a READY got no answer and no log), and it is also sent when the stage fails after READY,
     and again after PID1 reopens its end of the port (build-40: then after a newline, since the capture
     may still hold a partial line; a restarted log likewise starts on a new line). Build-41: such a newline is
     added only after a reopen or a loss of unsent log (`cache_dropped`); otherwise the stream is byte-exact,
     also across the cache compaction after the probe. On that line stop the
     frame sequence: PROBE and START are
     ignored. DONE still restarts early. The stage stays disabled for the boot.
4. Keep reading until the phone resets. Afterwards PID1 ignores all input.

## Timeline (PID1 clock, from /init start)
- `default restart planned after 300s (source=1 ...)`: deadline read from /crownlte/deadline_seconds.
  It is clamped to 60–900 s and enforced by the independent timer child. The container is killed at 275 s.
- About 1–3 s: `USB result stage=gadget-bound`, `serial open errno=0`.
- After PROBE: `UFS probe bind end errno=0`. The SCSI scan then adds sda… and the guard logs
  `diagnostic rejects SCSI opcode` lines if anything tries to write.
- After START: `crownlte-romram:` stage lines, in this order:
  `UFS host bound with crownlte,read-only-diagnostic`, `found N sd* nodes; SYSTEM=sda18 VENDOR=sda19 ODM=sdaX`,
  `BLKROSET=1 verified on all N sd* nodes`, three `mount ... ext4 ro noload`,
  `manifest verified: 139 files hashed`, five `rc overlay ...` lines, `masked dir/file ...` lines,
  `container /proc/cmdline: ...`, and finally `exec /system/bin/init selinux_setup`.
  A failure prints `ROM stage STOPPED stage=<name> errno=<n>`, then
  `ROMRAM container reaped ... exited=1 code=1`. Nothing is retried.
- Lineage init: `init: ...` kernel-log lines. SELinux policy is compiled on the device with secilc,
  because there is no precompiled_sepolicy. Allow 10–40 s.
  Then come the markers `crownlte-romram: Lineage init second stage reached early-init`, `on fs (mount_all disarmed...)`,
  `post-fs-data reached`, `init_user0 begin/end rc=`, `derive_classpath running/stopped`, `zygote-start reached`,
  `zygote running`, and `sys.boot_completed=1`.
- `L;` lines are logcat (`-b all -v threadtime`) and `P;` lines are probe snapshots every 10 s:
  getprop (init.svc.*, apexd.*, keystore.*, odsign.*, crypto), enforce, meminfo, plus ps and df every 30 s.
- `P;CROWNLTE-BYPASS ...` means a diagnostic bypass fired (see below). The thing it bypassed is a blocker in its own
  right and should be reported as one.
- 275 s: `ROMRAM deadline teardown ... SIGKILL`. 300 s: timer restart, normal boot to Lineage.
- Every 15 s: an `alive` line with `cache_dropped` / `kmsg_lost` counters. The printk ring was only 128 KiB
  until int14 r1 (512 KiB from int14 r2), so non-zero `kmsg_lost` means kernel lines were lost during floods.
  logcat still has them. Before the probe, any loss disables the stage (`kernel-log-loss`).
  Build-39 adds `ufs_stage=ok` or `ufs_stage=disabled:<reason>` and `ufs_errno=<n>` at the end of the line,
  and drains /dev/kmsg until it is empty right after opening it and before every gadget bind and serial open.
  That reduces the exposure to ring overflow during those steps; it does not remove it.

## Reading the container exit
`ROMRAM container reaped ... exited/signaled`:
- `signaled=1 signal=1` (SIGHUP): Lineage init requested a reboot (RESTART/RESTART2) inside the PID namespace.
  Look just above for `init: ... reboot` / `sys.powerctl` / `reboot_on_failure` / `critical process ... crashed`.
  In a namespace this only kills the namespace. The phone keeps running until 300 s.
- `signal=2` (SIGINT): Lineage asked for power-off or halt.
- `signal=9` with `killed=1`: our 275 s teardown, so the boot was still in progress.
- `exited=1`: the ROM stage refused, before init ran.

## Diagnostic deviations from a real boot (all logged)
- First-stage init is emulated by the namespace child. Lineage's own `/system/bin/init selinux_setup` and
  `second_stage` run unmodified.
- androidboot.* come from a substituted container /proc/cmdline: hardware=samsungexynos9810,
  selinux=permissive (the build is userdebug), init_rc=/dev/crownlte/init.diag.rc, mode=normal,
  verifiedbootstate=orange, flash.locked=0, debug_level=0x4f4c, boot_devices=11120000.ufs, and placeholder
  serialno/bootloader. These were not captured from SBoot, so they are not the phone's real values.
- init.diag.rc imports init.rc plus the same five rc dirs as the default boot-script loader. It adds the probe and
  logcat services, and in `on fs` it sets `ro.crypto.state=unencrypted` and triggers `nonencrypted`, which is what
  mount_all would publish for an unencrypted /data.
- rc overlays:
  - vendor `init.samsungexynos9810.rc`: `mount_all` and `swapon_all` commented out.
  - `cppreopts.rc`: postinstall `mount_all`/`umount_all` commented out.
  - `init.rc`: `init_user0` replaced by `vdc --wait cryptfs init_user0`, bounded to 60 s and without
    reboot-to-recovery.
  - `vendor_flash_recovery.rc` and `misctrl.rc` replaced by empty files.
- Bypasses: `keystore.module_hash.sent=true` after 40 s of apexd activated/ready. `odsign.key.done=1` and
  `odsign.verification.done=1` after 60 s each. To disable them, remove /crownlte/bypass_enabled and rebuild.
- EFS, USERDATA, CACHE, PERSISTENT, CPEFS and MISC are never mounted or opened. /data is a 1.5 GiB tmpfs, /cache a
  64 MiB tmpfs, /dev a 512 MiB tmpfs.

## Expected next-blocker candidates (rough order)
1. SELinux setup: secilc compile/load of the A16 policy on 6.12, or `restorecon` of init_exec on the read-only fs.
   Any fatal error makes init reboot, which shows as a namespace SIGHUP.
2. Early-init `reboot_on_failure`/`critical` services: boringssl self-tests, apexd-bootstrap (loop, dm-verity,
   BLK_DEV_WRITE_MOUNTED), linkerconfig, ueventd coldboot, servicemanager/hwservicemanager.
3. keystore2 on keymaster@3.0/Trustonic (no /dev/mobicore): `keystore.module_hash.sent` never set (bypassed after
   40 s), or keystore2 `critical` crash loop → namespace reboot.
4. vold `init_user0` with the FBE fstab against a tmpfs /data (rc logged, not fatal here). vold itself is
   `reboot_on_failure`.
5. **derive_classpath**, the previous crash, now on a kernel with SECCOMP, USERFAULTFD, TMPFS_XATTR and IKCONFIG.
   Look for `derive_classpath stopped` and a tombstone or `F DEBUG` lines in `L;`.
6. art_boot / odsign / odrefresh (keystore-dependent; possibly long dex2oat into RAM).
7. netbpfload/bpfloader `reboot_on_failure` (eBPF feature checks on 6.12).
8. zygote → system_server, then SurfaceFlinger/HWC without Mali or DECON fbdev (`critical` → namespace reboot).
   lmkd needs PSI (present).

## After the run (integrator)
- Save the full serial log. Split it into kernel/PID1 records, `L;` and `P;` with
  `grep -a '^L;'` / `grep -a '^P;'`.
- In Lineage: `/sys/fs/pstore/` as usual. Lineage-in-RAM cannot write /dev/pmsg0 (shadowed), so pmsg keeps the
  kernel tail.
- Restore bright RECOVERY (8763860c) and wait for boot=booted as usual.

---

# v4 (q47 kernel, no fbcon/VT): ROM-in-RAM on the hardware-verified display kernel (2026-11-04)

Supersedes v3 (`pack-romram-20261104c`, recovery ff972eac). The v3 sections above (frames, timeline, container
exit codes, deviations, blocker list) still apply. This section covers only the differences and the new display
milestones.

Image: gekko `rom-ram/pack-romram-20261104d/recovery.img`
sha256 `2fc2756aa4fd4f88002232c0c30a4c04a94ee76622d98409abb11bb9e1533fcf` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v4-q47\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image: crownlte-display-flipfix e39c11f1e (= q47 source), q47 config with CONFIG_VT=n, build/romram-6.12.93 | f5e46ef73342ab0181c34a7929cb49e893da1460cc4bb20db407514104a21e28 |
| .config (snapshot build/romram-6.12.93/v4/config) | 69518817c3e0abac54223269d59d01366e2a4f5d5fecf2481b6cb8ed4f1dec39 |
| DTB exynos9810-crownlte-romram.dtb (rom-ram src 6b2bfb5 dts/, on top of the q47 combined DTS 4530f0c5) | 8c5ec543fd753e7addc3bc37777765a5628a8dc109e7f1c99882507a234bc18a |
| ramdisk rom-ram/build-3/diagnostic-initramfs.cpio.gz (src 6b2bfb5) | cd8dbf8c14bc97e6fed91d9a736bda7585d17d37553bf2307ba2926779e36298 |
| shim bbea959 (loader) | 42a66811f0b7adcf24706e7291bacbca86963f4c35946f8136db61012a107d5d |
| restore image (bright RECOVERY) | 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e |

## What changed vs v3
- Kernel: q25 integration 31caf697c (Image a3f7f56f) -> crownlte-display-flipfix e39c11f1e. This is the q45/q47
  hardware-verified set: ACPM DVFS/cpufreq/devfreq/TMU, PMIC+RTC read-only (RTC read latch), watchdog + restart
  guard, DECON stage 2 adopt with WIN_CONFIG and a verified active IDMA base, panel brightness 44700 at 1 s, Mali
  r38p1 with the runtime G3D domain, SoC ADC + MAX77705 read-only battery, MCT broadcast. The TEE and touch drivers
  are built, but their DT nodes are disabled.
- Config vs q47: `VT` y->n. This also drops FRAMEBUFFER_CONSOLE, VT_CONSOLE(_SLEEP), VT_HW_CONSOLE_BINDING,
  DUMMY_CONSOLE, CONSOLE_TRANSLATIONS and the FONTS menu (FONT_TER16x32 goes; FONT_AUTOSELECT/8x16 stay).
  Reason: fbcon printk with IRQs off cost 20-130 ms per line (in q46 the brightness window took 4.9 s and the MCT
  probe was refused). 4.9 had no VT.
  Config vs v3 (taken from the v3 image's IKCONFIG): only additions (cpuidle + MCT broadcast + menu governor,
  NO_HZ_IDLE, DPU fbdev + panel RO backlight, IIO + EXYNOS_ADC, MAX77705 battery RO, Mali midgard r38p1,
  SEC_TS touch driver) plus the VT/fbcon removal. Nothing ROM-RAM needs was lost. Binder/binderfs, memfd, dm, loop,
  erofs/f2fs/ext4, SELinux, seccomp, userfaultfd, PSI, dma-buf heaps, sync_file, uhid and evdev are unchanged.
- DTB vs q47 combined (4530f0c5): removed `samsung,decon-selftest` (HWC owns WIN_CONFIG), `samsung,cpuidle-selftest`
  (+soak), `samsung,mali-selftest` (+selftest-khz), `samsung,cpufreq-selftest` and `samsung,devfreq-selftest`. The
  model string is new. The decompiled diff shows nothing else.
  Kept:
  - UFS `crownlte,read-only-diagnostic` (held first probe + SCSI write guard). The UFS node is identical to v3
    apart from phandle numbers, and drivers/ufs is unchanged since 31caf697c.
  - Stage 2 adopt + `samsung,fb-takeover`, and brightness 44700 at 1000 ms.
  - Watchdog `samsung,start-at-boot`, 30 s, pinged by the kernel. No expiry test.
  - Read-only reports: MCT at 86 s, TMU, PMIC/RTC at 106 s, ADC at 104 s, battery at 107 s.
  - TEE, touch, DPU SysMMU and the handover helper stay disabled; bootargs stay `panic=30 ro`.
  **C2 cpuidle is OFF (WFI only).** The driver arms C2 only from the staged self-test or from
  `samsung,c2-boot-cpus`, and the boot path is always refused. cpuidle/ links before clocksource/, so when cpuidle
  probes, the MCT broadcast is not ready yet. Big-only C2 without the self-test needs a kernel change (arm once the
  MCT is ready, or from a late initcall).
- Ramdisk: only `/init` changed (src 6b2bfb5). Without a console tty, the kernel cannot open /dev/console for PID1.
  fds 0-2 then start closed, and the kmsg/serial fds could become stdio (announce() writes every line to fd 2).
  PID1 now pins fds 0-2 to /dev/null. Everything else is byte-identical to v3: the payload, the manifest (139 files,
  5b3170e6), the rc overlays (uncrypt EMPTY, mount_all disarmed, ...), the TEE refusal and all ROM-stage checks.

## How to run
Same procedure and frames as v3. Capture to a separate output file:
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Out C:\Users\Patrick\tools\trial-romram-20261104\v4-q47\serial-romram-v4.bin
```
The script runs 330 s by default. It sends READY, then PROBE + CROWNLTE-ROMRAM-START-1 after `probe remains held`.
The run takes about 5.5 min, followed by the normal Lineage boot. Someone should watch the screen, because the
display result can only be judged visually.

## Expected milestones (serial, in order)
Kernel, first seconds (printk time):
- `adopted: win.. dpp.. IDMA format .. at 0xcc000000`, `fb0 takeover: ... latched after .. us`,
  `adopt mode ready: TE irq N, fb0 window owned`. No `decon selftest:` line should appear.
- `panel-bright: start at 1.0xx s`, then `panel-bright: RESULT PASS ... brightness 44700, read-back ...`.
  No console prints with IRQs off any more, so the window should stay well under 1 s (q47: 718 ms). On the panel,
  the flicker should stop at about 1 s.
- `exynos9810-mct-bc: tick broadcast device registered` and `exynos9810-cpuidle: registered: ... C2 disarmed on
  every CPU`. No `cpuidle selftest: scheduled` line should appear.
- `watchdog active, reset enabled ...`, `mali exynos9810: GPU_ID ...` and `G3D power control "runtime"`.
  No `mali selftest: armed` line should appear. Then `diagnostic first probe held for USB host`.
- "Warning: unable to open an initial console." is expected (no VT).

PID1:
- New: `crownlte-diag: no /dev/console (errno=19, kernel without VT); stdio pinned to /dev/null fd0=1 fd1=1 fd2=1`.
- Then the v3 sequence: gadget bound, `probe remains held`, PROBE, `UFS probe child reaped status=0 ok=1`, and the
  ROM stage (`Trustonic TEE absent`, `BLKROSET=1 verified`, 3 ro mounts, `manifest verified: 139 files`, overlays,
  masks, `exec /system/bin/init selinux_setup`).

Lineage (markers from init.diag.rc, then `L;` logcat and `P;` probe lines):
- secilc + policy load (10-40 s), `second stage reached early-init`, `on fs`, `post-fs-data`, `zygote-start`.
- Display (new in v4), read from `L;`/`P;` and the kernel lines:
  1. ueventd creates `/dev/graphics/fb0` and `/dev/mali0`. `P;` getprop shows `init.svc.vendor.hwcomposer-3`
     (HWC3 slsi), `init.svc.vendor.gralloc-2-0` and `init.svc.surfaceflinger` = running.
  2. HWC opens fb0. Blank/power-mode requests are accepted and ignored (`blank N ignored (adopt mode, no panel
     driver)`), so Android cannot switch the panel off. Vsync comes from TE.
  3. WIN_CONFIG commits. Likely blocker: gralloc (libion_exynos, via /dev/dma_heap) hands out scattered system-heap
     buffers, and without the DPU SysMMU the driver refuses them. The kernel logs `buffer not contiguous (segment
     N); needs the DPU SysMMU` and `win.. rejected (...)`. A rejected config is not applied, so the panel keeps the
     last good frame (the SBoot image). This is a known, safe outcome. The fix is the dpu-iommu work (q28).
  4. If commits are accepted (contiguous/CMA buffers): `init.svc.bootanim=running` and the boot animation shows on
     the panel.
- `sys.boot_completed=1` is the stretch goal. `P;CROWNLTE-BYPASS ...` lines mark keystore/odsign blockers, as in v3.
- Kernel read-only reports interleave at about 86 s (MCT) and 104-107 s (ADC, battery, TMU, PMIC/RTC). They are
  harmless.
- adb: **not expected.** PID1's ACM gadget owns the only UDC, so Android's `write /config/usb_gadget/g1/UDC` fails
  (EBUSY) and the serial link stays up. All observation goes over serial (`L;`, `P;`, kernel).
- Touch: disabled, so there is no input.

## Success levels
1. Kernel, PID1 and the ROM stage reach `exec /system/bin/init selinux_setup` with `Trustonic TEE absent`, and the
   write guard rejects nothing unexpected.
2. Lineage reaches zygote/system_server (`zygote running`).
3. surfaceflinger + HWC are running, fb0 is opened, and WIN_CONFIG attempts are visible (accepted, or rejected with
   the reason).
4. The boot animation shows on the panel (needs contiguous buffers) and/or `sys.boot_completed=1`.
The panel flicker stopping at about 1 s is a pass on its own (owner-visible).

## Abort / return path
- Normal: container SIGKILL at 275 s, then the independent timer restarts at 300 s through the watchdog restart
  guard (`restart: armed for 30 s and no longer petted`). Shim bbea959 then boots normally into Lineage (4.9, BOOT).
- Kernel hang: the CL0 watchdog (30 s, pinged by the kernel) resets the phone. Android cannot open /dev/watchdog*
  (shadowed). After a panic, `panic=30` reboots.
- Stuck with no reset: hold Power + Volume Down for about 10 s. If the phone loops into RECOVERY, use Odin with
  bright-recovery.tar.
- After return: save the serial log and read `/sys/fs/pstore/` as usual. Restore bright RECOVERY (8763860c) and
  wait for boot=booted (~8 min) before the next reboot.
- Never run this with a TEE-enabled DTB. The ROM stage refuses it anyway (`Trustonic TEE present` /
  `DT /tee status=okay`).

---

# v6: keymaster without the TEE, TEE clients off, fb0 colours fixed (2026-11-04)

Builds on v5 (`pack-romram-20261104e`, recovery c8cf058d: UFS LRB fix 900d76030). The v3/v4 sections above still
apply. This section covers only the differences.

Image: gekko `rom-ram/pack-romram-20261104f/recovery.img`
sha256 `db96d05d8fa314d4ec0c7da9acd2c15c5a230a6c2f33a91421df02a4ded942c3` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v6\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image: crownlte-display-flipfix 550660610 (900d76030 + fb0 format fix), config = v4 (VT=n), build/romram-6.12.93 (snapshot v6/) | 1d98cee711f8f2acc0fddb629aa882ca01d0fa269636dfbcfa1a8164c3b0a654 |
| .config (unchanged since v4) | 69518817c3e0abac54223269d59d01366e2a4f5d5fecf2481b6cb8ed4f1dec39 |
| DTB exynos9810-crownlte-romram.dtb (unchanged since v4) | 8c5ec543fd753e7addc3bc37777765a5628a8dc109e7f1c99882507a234bc18a |
| ramdisk rom-ram/build-4/diagnostic-initramfs.cpio.gz (src 34fcf4c) | 2a4263f0c67e720f5b194c808fdb9d029bcece72a5b080682db9d3bb450051ac |
| payload manifest (152 entries, 146 files hashed) | d727af14e82eb8644ba653ab753edb18755b55ce4d56ffc6b01e0e345cf22c9a |
| shim bbea959 (loader) | 19865d47b276c07bd176c2a0002196cdb04f1783c721b58b2f0c7533a24b9c11 |
| restore image (bright RECOVERY) | 8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e |

## What changed vs v5
- **Keymaster without the TEE.** The v5 block was keystore2 (`critical`), which builds its mandatory TEE security
  level through km_compat. km_compat blocked in HIDL `getService()` for the declared keymaster@3.0, whose MDFPP
  module could not open the TEE. `android.security.maintenance` never registered, so vold's earlyBootEnded never
  returned.
  v6 masks `/vendor/lib64/hw/keystore.mdfpp.so` (the module selected by `ro.hardware.keystore=mdfpp`; it loads
  libkeymaster2_mdfpp -> libkeymaster_helper_vendor -> libMcClient). `hw_get_module_by_class("keystore")` then
  fails, and the stock keymaster@3.0-impl uses its built-in SoftKeymasterDevice. km_compat (system) uses that
  insecure HAL as the TEE device. This is the stock software path; both log strings are in the shipped binaries.
  The vendor.keymaster-3-0 service therefore still runs, but as pure software. Keys exist only in keystore2's
  database on the tmpfs /data.
- **TEE clients disabled** with EMPTY rc overlays: `mobicore` (mcDriverDaemon), `vendor.gatekeeper-1-0`,
  `vendor.drm-widevine-hal-1-2`, `vendor.wvkprov_server_hal` and `vendor.fingerprint-default`. `libMcClient.so`
  (lib64 + lib) is EMPTY as well, so any client that is still left fails to load instead of calling the TEE. No
  enabled service links it.
- **VINTF:** the drm/widevine, gatekeeper and widevine-keyprovisioning HALs are removed from
  `/vendor/etc/vintf/manifest.xml`, and the fingerprint HAL from its fragment, so gatekeeperd and system_server do
  not wait for them. keymaster@3.0 stays declared.
- **init.rc:** `exec vdc keymaster earlyBootEnded` -> `exec_background`, so a slow HAL can never block boot again.
- **Deadline 600 s** (was 300). The container is killed at 575 s.
- New kmsg markers for keymaster, keystore2, module hash, HWC3, surfaceflinger, bootanim and system_server. Probe
  lines also show `service.bootanim.*` and `sys.system_server.*`.
- **Kernel, fb0 colours (550660610):**
  - Cause: SBoot scans the boot buffer with IDMA format 0 (ARGB8888, bytes A,R,G,B). The takeover committed the
    4.9 default DPP BGRA_8888, which produced the blue background and pink logo.
  - Fix: adopt now records the SBoot format, and the takeover (and the self-test restore) keep it. fb0 reports the
    matching fb_bitfield layout. The buffer is not rewritten, so the panel should not change at the takeover.
  - The A/B self-test buffers keep BGRA_8888.

## Why it is safe
- `init.c` and `romram.h` are byte-identical to v4/v5. The SCSI write guard check, BLKROSET on every sd* node, the
  TEE refusal (`/dev/mobicore*`, mcd binding, DT /tee) and the read-only mounts are unchanged.
- The overlays still disarm mount_all/swapon_all; uncrypt, misctrl and vendor_flash_recovery stay EMPTY.
  init_user0 is still bounded, and nothing writes misc/BCB or any partition. The generator still refuses unhandled
  storage-mutating rc lines.
- Every file the overlays replace or mask is sha256-verified before init runs (146 files). A changed vendor or
  system image means `verify MISMATCH` and no Lineage start.
- v6 only removes TEE contact. The TEE is absent anyway (DT /tee disabled; the ROM stage refuses otherwise). Now no
  TEE daemon starts, no TA client library can load, and keymaster never tries the secure world. The software
  keymaster writes nothing outside the tmpfs /data, so there is no key upgrade or rewrap that 4.9 could see.

## How to run
Same frames as before. Capture longer:
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Seconds 630 -Out C:\Users\Patrick\tools\trial-romram-20261104\v6\serial-romram-v6.bin
```
The run takes about 10.5 min, followed by the normal Lineage boot. Watch the screen.

## Expected milestones
Kernel:
- `adopted: win.. dpp.. IDMA format 0 at 0xcc000000; fb0 keeps it (DPP format 0)`.
- `fb0 takeover: ... DPP format 0 (SBoot IDMA format 0 kept) ...: 0, latched ...`. **On the panel, the SBoot logo
  keeps its original colours.** No blue background or pink logo.
- `panel-bright: RESULT PASS` at about 1 s (flicker stops). UFS as in v5: sda + sdb..sde.

PID1 / ROM stage:
- `default restart planned after 600s ... container SIGKILL at 575s`.
- `BLKROSET=1 verified on all 31 sd* nodes`, `Trustonic TEE absent`, `manifest verified: 146 files hashed`.
- 11 `rc overlay ... -> empty` lines (5 new: fingerprint, widevine, gatekeeper, mobicore, wvkprov; plus
  keystore.mdfpp.so and both libMcClient.so) and 5 `-> replace` lines (init.rc, init.samsungexynos9810.rc,
  cppreopts.rc, 2 VINTF files).

Lineage (`crownlte-romram:` kmsg markers and `L;` logcat):
- `L; ... android.hardware.keymaster@3.0-impl: Could not find any keystore module, using software-only
  implementation.` and the marker `keymaster@3.0 HAL running (software-only, no TEE module)`.
- In keystore2: `No secure Keymaster implementation found, but device offers insecure Keymaster HAL. Using as
  default.`, then `keystore2 running`. The `vdc keymaster earlyBootEnded` background exec exits with status 0.
- Absent: `TeeMcDaemon`, `starting service 'mobicore'`, `mkdir /efs/TEE`, `keymaster_tee`, `nwd_tz_open`.
- `keystore.module_hash.sent=true`, or `P;CROWNLTE-BYPASS keystore.module_hash.sent` after 40 s (init waits on it
  before class main).
- `zygote-start reached`, `zygote running`, `system_server started`.
- `HWC3 (vendor.hwcomposer-3) running`, `surfaceflinger running`, `bootanim running`. On the kernel side, fb0 is
  opened and the WIN_CONFIG commits follow. They are either accepted (boot animation on the panel) or rejected
  with `buffer not contiguous (segment N); needs the DPU SysMMU` / `win.. rejected`. When rejected, the panel keeps
  the SBoot logo, now in the right colours.
- Expected, harmless: gatekeeperd `Could not find Gatekeeper device, which makes me very sad.`
- Stretch: `sys.boot_completed=1`.

Likely next blockers:
- keystore2 still refuses the software device. Watch for a keystore2 panic plus a namespace SIGHUP: it is
  `critical`, so 4 crashes reboot the namespace only.
- system_server pieces that need gatekeeper/fingerprint (LockSettings, biometrics). The HALs are now undeclared, so
  these should fail fast instead of hanging.
- odsign/odrefresh (bypassed after 60 s), netbpfload, and the display buffer path above.
- No adb (PID1's ACM owns the UDC). Touch is off.

## Success levels
1. Past `vdc keymaster earlyBootEnded`, with keystore2 running on the software keymaster.
2. zygote and system_server start.
3. surfaceflinger + HWC3 running, fb0 WIN_CONFIG attempts logged (accepted or rejected with the reason). Mali in
   use: `G3D domain on` lines from the runtime power domain.
4. Boot animation on the panel and/or `sys.boot_completed=1`.
Panel colours correct after takeover: pass on its own (owner-visible).

## Abort / return path
Unchanged, with the new times:
- The container is killed at 575 s, and the timer restarts the phone at 600 s via the watchdog restart guard. The
  shim then boots normal Lineage (4.9).
- The 30 s watchdog and `panic=30` cover kernel hangs. Otherwise hold Power + Volume Down; use Odin with
  bright-recovery.tar if it loops into RECOVERY.
- Afterwards restore bright RECOVERY (8763860c) and wait for boot=booted.

---

# v7: 32-bit time syscalls, thermal-isp-0 stub, /dev/input (2026-11-04)

Builds on v6 (recovery db96d05d, ran 2026-11-04 21:11-21:23). The earlier sections still apply. This section
covers only the differences.

Image: gekko `rom-ram/pack-romram-20261104g/recovery.img`
sha256 `22aef45a620679f5ec6df2c910622721f8d4c5df648974cc405ceab31aa2e197` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v7\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image: crownlte-display-flipfix 8dc0a362b, v6 config + COMPAT_32BIT_TIME=y, build/romram-6.12.93 (snapshot v7/) | 05b3d3f38235d9ddf977a5c6fed8c0ec90cfc73fa44355334637aee946552f82 |
| .config | 5d0e8bc9b0fa8bb254d5b174d2d30179323ec6582f771646d8ad585c19954884 |
| DTB exynos9810-crownlte-romram.dtb (src a38f49e) | a6a888a8b7c92b1242949e43a74791c6ff492407595dd65fcfa3698e223f3ac4 |
| ramdisk rom-ram/build-5/diagnostic-initramfs.cpio.gz (src a38f49e) | 623bb9dbe480f6ac818c49562790eff55c4fafa16128ebd3cbb00760fc697b9b |
| payload manifest (unchanged since v6) | d727af14e82eb8644ba653ab753edb18755b55ce4d56ffc6b01e0e345cf22c9a |
| shim bbea959 (loader) | c74f6841352ce15b70472b0a827835841f408afe7ba33ff5276ce9f12a07d15f |

The display agent's WIN_CONFIG fix is **not** included. HWC frames will still be rejected (`win0 rejected (state 2
fmt 6 idma 4 ...): -22`).

## v6 findings and v7 fixes
1. **32-bit zygote crash loop (the main blocker). Kernel config, not a CPU or JIT problem.**
   - `CONFIG_COMPAT_32BIT_TIME` was off (crownlte defconfig since 4c9c96c18), so 32-bit tasks got ENOSYS for
     futex, clock_gettime past the vDSO, nanosleep, ppoll, pselect6, utimensat, timerfd_* and others.
   - zygote_secondary's ART logged `futex wait failed ...: Function not implemented` (117,912 lines, most of the
     180 MB log) and `Failed to get thread cpu time: Function not implemented`, then aborted.
   - Its abort path also uses futex, so it recursed until the "Jit thread pool" stack hit its guard page:
     `SEGV_ACCERR` at `0xda3d0ff8`, a 32-bit address ending in `ff8`. That is the 8 SIGSEGV + 54 SIGABRT
     zygote_secondary deaths.
   - Each death restarted zygote (64-bit) via onrestart, and with it audioserver, cameraserver, media, netd,
     wificond and vendor.audio-hal (~60 cycles each).
   - system_server (pid 361) never ran SystemServer: it sat in `waitForSecondaryZygote` ("Got error connecting
     to zygote" every 50 ms) until the cascade SIGKILLed it. `sys.system_server.start_count` was never set and
     `sys.boot_completed` was **not** reached.
   - Fix: f950da396 drops the `# CONFIG_COMPAT_32BIT_TIME is not set` line (default y with COMPAT, as in GKI).
     `__arm64_sys_futex_time32`, `clock_gettime32`, `nanosleep_time32` and `ppoll_time32` are now present in
     System.map. Config delta vs v6: exactly `COMPAT_32BIT_TIME n -> y`.
   - Ruled out: the M3/A55 CPU-feature mismatch, JIT memfd dual-mapping, userfaultfd, MTE/PAC and the compat vDSO.
     Every failing call is a time32 syscall that returned ENOSYS.
2. **Vibrator HAL** (`android.hardware.vibrator-service.samsung`, 63 SIGABRT): its `Vibrator()` constructor runs
   `std::filesystem::directory_iterator("/dev/input")`. There is no input device (no gpio-keys/touch), so ueventd
   never created the directory. Fix: init.diag.rc creates an empty `/dev/input` at early-init.
   gpio-keys for vol up/down, Bixby and power (4.9: alive-bank EINT pins) is left for a hardware-tested step.
3. **Thermal HAL** (`android.hardware.thermal-service.pixel`, 60 SIGABRT): `Could not find thermal-isp-0 in CDEV
   sysfs` -> `Failed to initialize throttling map` -> abort. thermal_info_config.json wants:
   - sensors BIG, LITTLE, G3D, ISP, ac, battery: all present (TMU zones; `ac`/`battery` from max77705-ro-battery);
   - cdevs thermal-cpufreq-0/1, thermal-gpufreq-0: present;
   - cdev **thermal-isp-0: missing**.
   Fix: 8dc0a362b adds an opt-in stub cooling device to the ACPM TMU driver. It has a single state 0, refuses any
   other state, touches no hardware and is not bound to any zone. The ROM-RAM DTB sets
   `samsung,stub-cooling-device = "thermal-isp-0"` on tmu-isp. The base diagnostic DTBs are unchanged
   (combined 4530f0c5).
4. Not addressed, not boot-blocking:
   - vendor.camera.provider (32-bit): SIGSEGV after "static information is NULL" (no camera sensors);
   - RIL/cpboot (no modem), wificond (no wifi), audio HAL routes;
   - HWC WIN_CONFIG rejects (display agent).

## How to run
Same as v6 (600 s deadline):
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Seconds 630 -Out C:\Users\Patrick\tools\trial-romram-20261104\v7\serial-romram-v7.bin
```

## Expected milestones
- Kernel: `exynos9810-tmu 10074000.tmu-isp: stub cooling device thermal-isp-0 = cooling_deviceN, max_state 0`.
  N is probably 1: the TMU sensors probe (~0.32 s) before cpufreq (~0.44 s), so the cpufreq devices move to 2/3.
  This is harmless; thermal_symlinks and the HAL go by name.
- Everything that passed in v6 again: colours kept, brightness PASS, 146 files verified, software keymaster,
  keystore2, HWC3, surfaceflinger, bootanim.
- New markers: `zygote_secondary (32-bit) running` (and it stays running), `thermal HAL running`,
  `vibrator HAL running`, `system_server started`.
- Absent: `futex wait failed`, `Function not implemented` from zygote, `ThermalHAL could not be initialized`,
  `directory_iterator ... /dev/input`, the zygote/audioserver/netd restart cascade.
- system_server boot phases in `L;` (`SystemServerTiming`, `ActivityManager: System now ready`), then
  `sys.boot_completed=1` (marker `crownlte-romram: sys.boot_completed=1`).
- The panel shows the SBoot logo in correct colours. bootanim is running, but its frames are rejected until the
  WIN_CONFIG fix lands.

Likely next blockers:
- system_server services whose HALs are missing or crashing (camera provider, audio, sensors, wifi);
- LockSettings with no gatekeeper (fails fast now);
- odsign/odrefresh (bypassed after 60 s);
- the `updatable_crashing` path if an updatable service keeps exiting.

## Abort / return path
Unchanged from v6: container SIGKILL at 575 s, restart at 600 s, watchdog/panic fallbacks, then restore bright
RECOVERY (8763860c).

---

# v9: /dev/ashmem through a C ashmem driver (2026-11-05)

Builds on v8 (owner-packed, recovery 34aa0385 = v7 + display 4e8632cae AFBC/bounce). The DTB and ramdisk are
unchanged since v7. Only the kernel differs.

Image: gekko `rom-ram/pack-romram-20261104i/recovery.img`
sha256 `d7e1b46db521ea60c7fda1efed433059350ebab023b9b12b37234db126e8534f` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v9\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image: crownlte-display-flipfix 314998e83/ab8a0940e (v8 source + C ashmem), config = v8 + STAGING + ASHMEM_C, build/romram-6.12.93 (snapshot v9/) | 79ac61fa1d6f998adbe6e09bf855ca76c074e963c768ad700f89ee19c9e72be6 |
| .config | cc02f2ea7b8d7cf8d57c2a8140afb2a3f2433a0071da5cf77577b9fde75b4b4f |
| DTB (as v7/v8) | a6a888a8b7c92b1242949e43a74791c6ff492407595dd65fcfa3698e223f3ac4 |
| ramdisk build-5 (as v7/v8) | 623bb9dbe480f6ac818c49562790eff55c4fafa16128ebd3cbb00760fc697b9b |
| shim bbea959 (loader) | 1a7a34d6ea6e011506802276eb375fb06d252ae1ea946f9acd2f34390b5761a8 |

## Root cause and choice
In v8, system_server died every ~5 s right after InitBeforeStartServices with `Failed to create ashmem: No such
file or directory` (ApplicationSharedMemory.nativeCreate), after libcutils logged `Unable to stat ashmem device`.
android16-6.12 only has the Rust ashmem (`CONFIG_ASHMEM depends on SHMEM && RUST`), so there was no /dev/ashmem.

- **(a) userspace only: not possible.** The Lineage system libcutils.so (disassembled `has_memfd_support()`) uses
  memfd only if `GetBoolProperty("sys.use_memfd", false)` is true **and** a test memfd (MFD_CLOEXEC |
  MFD_ALLOW_SEALING, F_SEAL_FUTURE_WRITE, ftruncate) answers `ioctl(ASHMEM_GET_SIZE)` with the page size.
  Otherwise it opens `/dev/ashmem<boot_id>` (fallback `/dev/ashmem`). On 6.12 that memfd ioctl exists only under
  CONFIG_ASHMEM, through the Rust `ashmem_memfd_ioctl()` hook in mm/shmem.c. Setting sys.use_memfd would still end
  at /dev/ashmem.
- **(b) chosen: C ashmem driver**, `drivers/staging/android/ashmem_c.c`, `CONFIG_ASHMEM_C` (depends on
  SHMEM && !ASHMEM), commit 314998e83. It is the mainline-staging/ACK (≤ android15-6.6) C driver: one
  ashmem_mutex, preallocated ranges, a shrinker that drops the lock around the punch-hole, ASHMEM_GET_FILE_ID and
  fdinfo as in ACK.
  - 6.12 updates: shrinker_alloc/register/free, vm_flags_clear, read_iter via vfs_iter_read,
    mm_get_unmapped_area, and the 32-bit GET_FILE_ID writes a compat_ulong_t.
  - mmap keeps the upstream shmem_zero_setup()/vma_set_anonymous() + vma_set_file() sequence; 6.12
    __mmap_region() explicitly supports ->mmap replacing vm_file.
  - The 4.9 crownlte driver was a cross-reference only: its split-lock variant reads asma->file/size unlocked.
  - checkpatch --strict: 0 errors, 1 warning (non-const runtime copy of the shmem fops, as upstream). W=1
    clang-18 compile clean, full build 0 warnings.
  - Also enabled in crownlte_android_defconfig (ab8a0940e), so the real Lineage kernel gets it too.
- (c) Rust toolchain: not needed.

Config delta vs v8: `STAGING n -> y`, `ASHMEM_C y`. Every other staging driver stays n.

## How to run
As v6/v7 (600 s deadline):
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Seconds 630 -Out C:\Users\Patrick\tools\trial-romram-20261104\v9\serial-romram-v9.bin
```
Note: `C:\Users\Patrick\tools\run-trial.sh` refuses to start trials after 2026-11-05 06:10 (owner deadline 06:30).
Do not edit it while a trial is running.

## Expected milestones
- Kernel: `ashmem: initialized (C driver, /dev/ashmem minor N)`.
- ueventd creates `/dev/ashmem<boot_id>` (rule `/dev/ashmem* 0666 root root`, sepolicy ashmem_device /
  ashmem_libcutils_device; permissive anyway).
- Absent: `Unable to stat ashmem device`, `Failed to create ashmem`, the ~5 s system_server restart loop.
- Everything that passed in v8 again: 32-bit zygote stable, surfaceflinger, HWC3, bootanim with the AFBC bounce
  copies (`win0: scattered buffer (... AFBC) copied to 0xed000000`).
- system_server gets past InitBeforeStartServices: `SystemServerTiming` StartServices, bootstrap/core/other
  services, `ActivityManager: System now ready`. Then the stretch goal: `crownlte-romram: sys.boot_completed=1`
  and bootanim exit (`bootanim exit requested`), after which the launcher would be next.
- Likely next blockers: system_server services whose HALs are missing (camera, audio, sensors, wifi, gatekeeper /
  LockSettings), PackageManager first-boot scan time in RAM (dexopt), and odsign (bypassed after 60 s).

## Abort / return path
Unchanged: container SIGKILL at 575 s, restart at 600 s, watchdog/panic fallbacks, then restore bright RECOVERY
(8763860c).

---

# v10: real FRP block for PersistentDataBlockService, as a verified RAM copy (2026-11-05)

Builds on v9 (recovery d7e1b46d, ran 22:06-22:18). The kernel (79ac61fa) and DTB (a6a888a8) are unchanged. Only
the ROM stage (ramdisk) changed.

Image: gekko `rom-ram/pack-romram-20261104j/recovery.img`
sha256 `be1f1b4c6cf8ada6a03dd32c294003f900257e37f8b90fd01bf754f2a4b42fde` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v10\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image (as v9; build/romram-6.12.93/v9/) | 79ac61fa1d6f998adbe6e09bf855ca76c074e963c768ad700f89ee19c9e72be6 |
| DTB (as v7-v9) | a6a888a8b7c92b1242949e43a74791c6ff492407595dd65fcfa3698e223f3ac4 |
| ramdisk rom-ram/build-6 (src f057a31) | 6615c508a263f48cd863b77fa0dcaa76aa7fcafbe6a76b7f15abf47db5c7e4fa |
| /init (PID1 + ROM stage) | 8c7545800448d2d5ef0ef705281338c7ecb5de4c61ebb6373fd705cb23accb33 |
| payload manifest (unchanged) | d727af14e82eb8644ba653ab753edb18755b55ce4d56ffc6b01e0e345cf22c9a |
| shim bbea959 (loader) | 2e63b23eefad84597d40ce74d00de1fee2fbf81f2fc813a84afdaa0054c7e382 |

## v9 finding
system_server died 33x in boot phase 500: `IllegalStateException: Service PersistentDataBlockService init timeout`.
The chain was:
1. `/dev/block/persistent: open failed: ENOENT`;
2. "persistent partition not readable" / "Formatting FRP partition..." / "failed to format block";
3. onStart never signalled, so phase 500 waited 10 s and threw.

`ro.frp.pst=/dev/block/persistent` (vendor build.prop). init.samsungexynos9810.rc creates it `on init` as a symlink
to `/dev/block/platform/11120000.ufs/by-name/PERSISTENT`. That target never existed: the ROM stage hides the UFS from
Android (masks `/sys/devices/platform/soc@0/11120000.ufs`, `/sys/bus/scsi`, the scsi/bsg classes), so ueventd sees
no sd* devices and creates no by-name links. Every other service phase-500 service completed.

## What v10 does for FRP (not a bypass)
- **Untouched:** `ro.frp.pst`, PersistentDataBlockService and its FRP logic. The service reads the device's real
  FRP block and decides FRP state with stock code.
- **ROM stage (`rr_frp_setup`, romram.h):**
  1. Find exactly one partition named PERSISTENT among the scanned UFS nodes (`rr_blocks`). BLKROSET=1 is already
     set and verified on every sd* node.
  2. Open it `O_RDONLY`. Check it is the expected block device, `BLKROGET == 1`, and 4 KiB ≤ size ≤ 4 MiB
     (the backup is 524288 bytes).
  3. Read 1: sha256 of the partition. Read 2: copy into `/crownlte-frp/persistent.img`. That is a private tmpfs
     outside the container root: after the chroot Android cannot reach it, and only the loop device holds it.
     The copy is re-hashed and must match.
  4. Attach the copy **read-write** to a free loop device (LOOP_CONFIGURE, file name `crownlte-frp-ram-copy`, no
     autoclear). Read 3: sha256 through the loop device must match.
  5. Create only `/dev/block/platform/11120000.ufs/by-name/PERSISTENT` in the container (0660 system:system, as the
     vendor ueventd rule), pointing at that loop. init's own symlink then makes `/dev/block/persistent` work.
- **Writes** by the service (format, OEM-unlock bit, FRP data) go into the RAM copy and are gone at the restart.
  The real PERSISTENT is never opened writable; BLKRO and the SCSI write guard are unchanged.
- **Failure handling:** on any failure the node is just absent (v9 behaviour), never a fake or empty block. The log
  says `FRP: /dev/block/persistent NOT provided: step ...`.
- **Not exposed (listed on purpose):**
  - `by-name/RADIO`: cbd/cpboot-daemon, modem boot; no modem driver.
  - `by-name/MISC`: kcmdlinectrl; misc/BCB must never be touched.
  - `/dev/block/steady` (init symlink to STEADY): no reader seen.
  - PARAM and everything else.
- **Host test on gekko:**
  - Setup: the 2026-11-03 PERSISTENT backup behind a read-only loop, private mount namespace, test paths.
  - Hashes: 3x sha256 `81e8d623…` (= backup). Header: PDB magic `19901873`, data_len 77, OEM-unlock byte 1.
  - Node: `brw-rw---- 1000 1000 7,4`.
  - A 4 KiB write through the node changed only the RAM copy. The source stayed `81e8d623…`, and a write to it
    failed with EPERM.

Note: this device has OEM unlocking enabled (last byte 1). On unlocked devices, stock PersistentDataBlockService may
format the block at boot. Under 4.9 that write goes to the real partition; here it goes to the RAM copy. Either FRP
outcome the service reaches (active or not) is the device's real one.

## How to run
As v6-v9:
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Seconds 630 -Out C:\Users\Patrick\tools\trial-romram-20261104\v10\serial-romram-v10.bin
```
`C:\Users\Patrick\tools\run-trial.sh` refuses to start trials after 2026-11-05 06:10. Do not edit it during a trial.

## Expected milestones
- ROM stage, after `BLKROSET=1 verified on all 31 sd* nodes`:
  - `FRP: real PERSISTENT (sdaN, 524288 bytes) sha256=... read read-only (BLKRO=1), copied to a private RAM tmpfs
    and verified 3x`
  - `FRP: RAM copy attached read-write as loopN (7:N, ...); ... by-name/PERSISTENT -> loopN (0660 system:system)`
    (N is probably 0: the APEXes take the next loops)
  - `FRP: PDB header magic=19901873 data_len=... oem_unlock_byte=...`
- First probe (`P;`): `--- frp ro.frp.pst=/dev/block/persistent`, the symlink and `brw-rw---- system system 7, N`.
- Kernel, everything from v9: `ashmem: initialized (C driver ...)`, colours kept, brightness PASS, AFBC bounce.
- system_server: no `/dev/block/persistent: open failed`, no `PersistentDataBlockService init timeout`.
  `OnBootPhase_500` completes, followed by phases 520/550/600: `ActivityManager: System now ready`, then
  `crownlte-romram: sys.boot_completed=1` and `bootanim exit requested`.
- Possible next blockers (not visible in v9 because it died at 500):
  - the setup wizard stopping at FRP if FRP is active (acceptable for a diag boot);
  - LockSettings/gatekeeper (no gatekeeper HAL: credential checks fail fast);
  - missing HALs (camera, audio, wifi, USB gadget HAL: handled, logged as "service not found");
  - the PackageManager/dexopt first-boot time in RAM.

## Abort / return path
Unchanged: container SIGKILL at 575 s, restart at 600 s, watchdog/panic fallbacks, then restore bright RECOVERY
(8763860c). The loop device and the RAM copy disappear with the restart.

---

# v11: undeclare absent Lineage HALs and the fingerprint feature (2026-11-05)

Builds on v10 (recovery be1f1b4c, ran 22:27-22:38). The kernel (79ac61fa) and DTB (a6a888a8) are unchanged. Only
the payload overlays changed. Code under review: rom-ram src `75d4c56..4903522` (one commit, `gen_payload.py`).
No kernel commits.

Image: gekko `rom-ram/pack-romram-20261104k/recovery.img`
sha256 `d888449d502362c969287cecf583361b09ec6bbaa5a0e993ce8c6bdcc78f3759` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v11\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image (as v9/v10) | 79ac61fa1d6f998adbe6e09bf855ca76c074e963c768ad700f89ee19c9e72be6 |
| DTB (as v7-v10) | a6a888a8b7c92b1242949e43a74791c6ff492407595dd65fcfa3698e223f3ac4 |
| ramdisk rom-ram/build-7 (src 4903522; reproducible) | 18767af1219dff8e8087c49114a70b8553c345e9fed3f73bfd394833213a5049 |
| /init (unchanged since v10) | 8c7545800448d2d5ef0ef705281338c7ecb5de4c61ebb6373fd705cb23accb33 |
| payload manifest (153 entries, 148 hashed) | 999770c65483f52b1e7123cc074a1f3d3ef10583d8ba84209dd7c02dbd037c11 |
| shim bbea959 (loader) | 662216b31cd47426f0125fe2b2ccb52f69ce2c60100ce8215042aaaf0885d366 |

## v10 findings
- FRP worked: stock PersistentDataBlockService read the real block and logged "FRP secret matched, FRP
  deactivated". Phases 480/500/520 passed and "System now ready" was reached.
- **Watchdog kills (~90 s):** the main thread was stuck in `waitForDeclaredService(vendor.lineage.touch.IGloveMode/default)`
  (InputMethodManagerService.updateTouchSensitivity -> LineageHardwareManager). `vendor.touch-hal` runs but
  registers nothing without `/sys/class/sec/tsp/cmd`, because touch is off in the DT. servicemanager logged
  ~1,000 failed lazy starts.
- **Second permanent wait:** system_server thread 981 (FingerprintService/FingerprintSensorConfigurations) waited
  for `android.hardware.biometrics.fingerprint.virtualhal.IVirtualHal/virtual` (~1,000 lazy-start failures).
  FingerprintService adds a "virtual" instance; with no real IFingerprint declared (its HAL is a TEE client,
  undeclared since v6) it maps to IVirtualHal/virtual, which this build does not ship.
- Every other AIDL instance system_server queried resolved: IHealth, ILights, IMemtrack, IPower, IThermal, IUsb,
  IVibrator, IWifi, ISupplicant (lazy), ISystemSuspend, IStats, lineage IChargingControl/IFastCharge, ... No HIDL
  wait persisted (sensors/audio resolved after one retry).
- **Not yet queried, same failure mode:** `vendor.lineage.livedisplay` (Samsung exynos impl). It runs but registers
  nothing: each interface needs a `/sys/class/mdnie/mdnie/*` node, and there is no mdnie driver on 6.12.
  LiveDisplayService/LineageHardwareService would block on it next.

## v11 changes (RAM overlay only; each one listed)
| item | change | reason |
|---|---|---|
| `/vendor/etc/vintf/manifest.xml` | drop `<hal>` vendor.lineage.touch (IGloveMode, ITouchscreenGesture) | touch hardware off; declared, never registered -> main-thread Watchdog |
| same | drop `<hal>` vendor.lineage.livedisplay (IDisplayColorCalibration, IDisplayModes, IReadingEnhancement, ISunlightEnhancement) | no mdnie on 6.12; would be the next stall |
| `vendor.lineage.touch-service.samsung.rc` | EMPTY | undeclared service must not try to register |
| `vendor.lineage.livedisplay-service.samsung-exynos.rc` | EMPTY | same |
| `/vendor/etc/permissions/android.hardware.fingerprint.xml` | drop `<feature name="android.hardware.fingerprint"/>` (now `<permissions></permissions>`) | SystemServer then does not start FingerprintService, so no IVirtualHal wait. This is what a device without a usable fingerprint sensor declares |

LineageHardwareManager reports the touch/livedisplay features as unsupported (not declared -> no wait). The
generator asserts each removal matches exactly once and that every XML still parses. All replacements are
sha256-verified before init runs. Unchanged: FRP (rr_frp_setup), TEE refusal and keymaster, storage guards,
init.c, romram.h, kernel, DTB.

## How to run
As v6-v10:
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Seconds 630 -Out C:\Users\Patrick\tools\trial-romram-20261104\v11\serial-romram-v11.bin
```
`C:\Users\Patrick\tools\run-trial.sh` refuses to start trials after 2026-11-05 06:10. Do not edit it during a trial.

## Expected milestones
- ROM stage:
  - `manifest verified: 148 files hashed`;
  - `rc overlay` lines now include `vendor.lineage.touch-service.samsung.rc -> empty`,
    `vendor.lineage.livedisplay-service.samsung-exynos.rc -> empty` and
    `/vendor/etc/permissions/android.hardware.fingerprint.xml -> replace`;
  - the FRP lines as in v10.
- No `init.svc.vendor.touch-hal` or `init.svc.vendor.livedisplay-hal-samsung-exynos` in the probe getprop.
- No `IGloveMode` or `IVirtualHal` lazy-start spam, no `StartFingerprintSensor`, no Watchdog `Blocked in handler on
  main thread`.
- system_server: "System now ready", then `systemRunning` completes, then boot phase 1000. Watch for
  `crownlte-romram: sys.boot_completed=1` and `bootanim exit requested`. After that, the launcher/setup wizard
  should be on screen via the AFBC bounce path.
- Possible next blockers:
  - another system_server waiter (look for `Waited one second for` / Watchdog traces);
  - SystemUI/launcher crashes on missing HALs (camera, audio);
  - the setup wizard.

## Abort / return path
Unchanged: container SIGKILL at 575 s, restart at 600 s, watchdog/panic fallbacks, then restore bright RECOVERY
(8763860c).

---

# v14: linear HWC client target (ro.vendor.ddk.set.afbc=0) on display kernel 15b1c256c (2026-11-05)

Builds on v11 (recovery d888449d: sys.boot_completed=1, SystemUI and launcher3 up) and the owner's v12/v13
display-kernel runs, in which the panel was black during keyguard. q48 proved that every window/channel reaches the
panel, so the suspect is AFBC decoding of the HWC client target.

Image: gekko `rom-ram/pack-romram-20261105a/recovery.img`
sha256 `d8a47b079d79492b53c34fe9e97587da003cfcd3b8194ca5aad9fa72518b3ca0` (68,149,248 bytes).
Windows: `C:\Users\Patrick\tools\trial-romram-20261104\v14\recovery.img` (+ manifest.json, hash verified).

| input | sha256 |
|---|---|
| kernel Image: crownlte-display-flipfix 15b1c256c (display agent; in Sol review; not rebuilt), snapshot build/romram-6.12.93/v14/ | b65ff284d67252c0d4647353d383d4b650cdd318e48c22f4cececa4ecd96b8d6 |
| .config (= v9) | cc02f2ea7b8d7cf8d57c2a8140afb2a3f2433a0071da5cf77577b9fde75b4b4f |
| DTB (as v7-v11) | a6a888a8b7c92b1242949e43a74791c6ff492407595dd65fcfa3698e223f3ac4 |
| ramdisk rom-ram/build-8 (src ed0813d) | 18279f131d7441c25cd8bc8d1b7dfc9afecb814e74765dace9056f4361da74be |
| /init (unchanged since v10) | 8c7545800448d2d5ef0ef705281338c7ecb5de4c61ebb6373fd705cb23accb33 |
| payload manifest (153 entries, 149 hashed, 7 replacements) | ae90ab38d936d5faf471fd0ba1bdd4d27dac68fa7e67e22e303e5245c57fcf9d |
| vendor build.prop: original (verified) / replacement | 00aa1914... / c218ba0d1dab4badf233e5e29ca7bbd789baaaa0f8695e8eb4dee3053f409a4c |
| shim bbea959 (loader) | 9e8b9e345a489b7c109e8de6f686703e649d5fff90493fd4bc7bdf98292e7aa3 |

## Change (rom-ram src e8c5f72..ed0813d; no kernel commits from this agent)
- **gen_payload.py, PROP_SET:** `/vendor/build.prop` (already a sha256-verified `keep` entry) becomes a replacement
  that differs only in line 70: `ro.vendor.ddk.set.afbc=1` -> `=0`. The ROM stage bind-mounts it read-only over
  the original before init, so init's first and only value is 0. The generator refuses unless:
  - the key is defined exactly once in that file with the expected old value;
  - exactly those lines change;
  - no other prop file init loads (system, system_ext, product, prop.default, vendor default.prop, odm) defines
    the key. Today it exists only at vendor/build.prop:70.
- **Readers of the property:** libexynosdisplay.so (HWC, client composition) and gralloc.universal9810.so (64/32-bit),
  plus libGrallocMapperCamera.so.
- **Evidence lines:**
  - `probe.sh` (first probe): `--- afbc ro.vendor.ddk.set.afbc=0`;
  - `init.diag.rc`: kmsg `crownlte-romram: ro.vendor.ddk.set.afbc=0`.
- **Unchanged:** init.c and romram.h (FRP RAM copy, TEE refusal, storage guards), all v6-v11 overlays.

Checks run:
- The ramdisk build passes the host verifier (positive + 3 negatives).
- Manifest delta vs v11: only `/vendor/build.prop keep -> replace:prop_a338da37ac40683d.prop` and its `R` line.
- `diff` of the original vs replacement: exactly 1 changed line (70).
- Negative test: a wrong expected old value aborts generation (`PROP ... line is 'ro.vendor.ddk.set.afbc=1', expected ...=9`).
- Image, DTB and ramdisk are each embedded once; IKCONFIG = the v14 snapshot config; the Windows copy hash matches.

## How to run
As v6-v11 (600 s):
```
powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1 -Seconds 630 -Out C:\Users\Patrick\tools\trial-romram-20261104\v14\serial-romram-v14.bin
```
`C:\Users\Patrick\tools\run-trial.sh` refuses to start trials after 2026-11-05 06:10. Do not edit it during a trial.

## Expected milestones
- ROM stage:
  - `manifest verified: 149 files hashed`;
  - `rc overlay /vendor/build.prop -> replace`;
  - the FRP lines as in v10/v11.
- kmsg `crownlte-romram: ro.vendor.ddk.set.afbc=0`; first probe `--- afbc ro.vendor.ddk.set.afbc=0`.
- DECON bounce lines: the HWC client target arrives with `comp 0` (linear, no AFBC).
- Boot as in v11 (sys.boot_completed=1, SystemUI, launcher3), with the keyguard/launcher **visible** on the panel
  instead of black. Colours should be right with the 15b1c256c format-layout fix.
- If it is still black with `comp 0`, AFBC is ruled out and the problem is in the linear bounce or the format path.

## Abort / return path
Unchanged: container SIGKILL at 575 s, restart at 600 s, watchdog/panic fallbacks, then restore bright RECOVERY
(8763860c).

## TEE T2 (build-only, 2026-11-06)

Opt in with `TEE_T2=1 DEADLINE=600 ./build.sh /dev/shm/<fresh-build-dir>`.
Without TEE_T2 the original ramdisk is byte-identical at the same deadline;
TEE refusal remains. Final artifacts: `rom-ram/build-11` and
`rom-ram/pack-romram-tee-t2/recovery.img`. See `src/TEE-T2-REPORT.md`.

This is the restricted daemon-only T2 stage: **no vendor -r preloads** and no
secure driver/TA loads (seccomp denies MobiCore LOAD_DRIVER/LOAD_CHECK).
It tests daemon/admin-device startup and auth-token reads, not vendor driver
initialization or keymaster. All other TEE clients remain masked. No T3.

For a separately authorized hardware trial, use the existing ROM-RAM serial
capture procedure and its exact READY -> PROBE -> START frames; keep capture
through the independent 600 s deadline restart. No phone action was performed
when preparing this pack. Do not substitute older ramdisks or enable TA clients.
The fallback T1 kernel lacks panel L2 recovery; use serial evidence.

Expected evidence, not hardware results:
- K; `T2 PASS TEE present; UFS guard DT and host binding verified`
- K; `T2 PASS EFS RAM copy ro,noload bytes=... sha256=...`
- K; `T2 PASS forbidden blocks hidden; FRP real partition never opened`
- P; `T2 PASS userspace audit ready; software keymaster masks retained`
- P; `T2 daemon start ... uid=1000 no-preload`, followed by strace evidence
  of successful `/dev/mobicore` open; no successful user-session device opens.
- P; registry before/poll/after, failed writes including EROFS/EACCES/EPERM,
  passive session/counter snapshots if debugfs files exist, McDaemon logcat.
- P; `T2 daemon exit status=...` or signal, then supervisor status. Nonzero
  exit, failed exec, trace failure or absent successful admin open is NOT PASS.
- K; the independent timer restart at 600 s. The T1 selftest may no longer
  say PASS after a daemon creates a client: its zero-client invariant is T1-only.

There is no exported UFS guard counter in this kernel. The audit explicitly
reports unavailable; `diagnostic rejects SCSI opcode` on K; is a ratelimited
lower bound, not a precise counter. Never read trustonic crashdump or active_cpu.
Do not treat absent EFS-write errors as proof that all daemon paths executed.

## ADB over USB NCM (ADB=1, build-only, 2026-11-06)

Branch `romram-adb` 899632d on tee-t2 3259275. Opt-in: `ADB=1 ADB_PUBKEY=<adbkey.pub> ./build.sh <fresh dir>`
(`ADB_ROOT=1` additionally, for `adb root`). Without ADB the ramdisk is byte-identical to tee-t2
(72195507..., checked). TEE_T2 paths are unchanged. ADB together with TEE_T2 compiles but was not
built or run.

| artifact | sha256 |
|---|---|
| host public key `rom-ram/adb-host-key/adbkey.pub` (derived offline with `adb pubkey` from the Windows PC key; the private key never left the PC) | c1082a43... (file); installed line 9b66ffa1... |
| ramdisk ADB=1 `rom-ram/build-18` | 4fe8d2d1afc693fb2be4008714b86db1c2a7da197572c495a80a216a68f6620e |
| ramdisk ADB=1 ADB_ROOT=1 `rom-ram/build-19` | fd11f8fe97f61ec660ef536725a69696c41edd2d1db1e8e5008574b0664909c9 |
| kernel Image (same as T2i, crownlte-tee-3 566ee45af), `panel-bright-work/ko-adb1` (hard link) | dabc09eba0254e1ff90ab6e369f294994a4a43534f4328c1bb72ba19f068d84e |
| DTB `exynos9810-crownlte-romram-adb1-teeoff.dtb` = T2i tee-t3fsd2 (ca9545b4) with `tee/status = "disabled"` and a new model string only (dtc round-trip of ca9545b4 is byte-exact; diff in `panel-bright-work/dtb/...adb1-teeoff.dts.diff`) | 052c23f3a5c503f717d593002e390a9295a28b84ce44ca3b7294a1a6a579f2da |
| `rom-ram/pack-romram-adb1/recovery.img` (ADB=1) | b696c32c34e5524012d7869b25fee08a8fdb5f2acd593838dbce026dfaaf5bde |
| `rom-ram/pack-romram-adb1-root/recovery.img` (ADB=1 ADB_ROOT=1) | f37517066d85082db442d9fe1c6915d1f20099660ec7ffa777c8756fd7309e9a |
| shim bbea9590, parent a8198be0, restore 8763860c (as T2i) | |

Why not the T2i DTB unchanged: it has `tee { status = "okay" }`. Without TEE_T2 the ROM stage
refuses a live TEE (`ROM stage STOPPED stage=tee-must-be-off`), so Lineage and adbd would never start.

### Design
- PID1's gadget `crownlte_diag` (VID/PID 1d6b:0104 unchanged) gets `ncm.usb0` linked **after**
  `acm.usb0`: ACM stays interfaces 0/1 (ttyGS0, same frames), NCM is 2/3. Device class EF/02/01 (IAD
  composite), so Windows loads usbccgp and binds the in-box usbser (ACM) and UsbNcm
  (`USB\Class_02&SubClass_0d&Prot_00`, in `C:\Windows\INF\usbncm.inf` on the test PC). New serial
  `crownlte-romram-adb`, so Windows makes a fresh device node. **The COM number will probably not be 4.**
  `romram-capture.ps1` now finds the present 1d6b:0104 port (prefers MI_00), falls back to COM4, and
  prints `port COMn`. `-Port COMn` forces a port. The old copy is `romram-capture.ps1.pre-adb`.
- Netdev `crownadb0` (no tethering/ethernet regex matches it). Phone MAC 02:43:52:4e:39:44, Windows
  adapter MAC 02-43-52-4E-39-48. NCM can never block the log port. On any NCM setup error, or after two
  UDC bind failures with NCM linked, PID1 drops NCM and binds ACM-only (`ADB NCM dropped ...`).
- Container `/dev/crownlte/adb.sh`, started at post-fs-data as root/su:
  - Installs the public key line into RAM `/data/misc/adb/adb_keys` (system:shell 0640,
    `restorecon` gives adb_keys_file).
  - Sets crownadb0 up with `fe80::1/64` (nodad) and `169.254.42.1/16`. No DHCP, router or DNS is
    offered, so Windows routing and DNS are untouched.
  - Adds `169.254.0.0/16` and `fe80::/64 dev crownadb0` to netd's `local_network` table 97. netd
    deletes the kernel's `lookup main` rule at start (AOSP RouteController::Init, read in source); its
    rule 20000 `fwmark 0x0/0x10000 lookup local_network` serves unmarked replies. Init flushes rules,
    not tables.
  - Re-checks every 10 s, repairs, and reports `ADB REPAIR ...` if anything changed the link.
  - Never touches configfs, the UDC, block devices or mounts.
- init.diag.rc (ADB only), at post-fs-data:
  - `service.adb.tcp.port=5555`.
  - `persist.sys.usb.config=adb`: this build has no default, and then AdbService turns adb off.
  - Keepalive `on property:init.svc.adbd=stopped && ro.boot.crownlte_adb=1 -> start adbd`, because
    `sys.usb.config=none` runs `stop adbd`.
  - Every adbd state change is logged as `crownlte-romram: ADB init.svc.adbd=...`.
- Root: this Lineage "userdebug" build ships **`ro.debuggable=0`** (system/build.prop:89). adbd
  checks that, so on the ADB=1 pack `adb root` answers `adbd cannot run as root in production builds`.
  The ADB_ROOT=1 pack changes exactly that line through the verified PROP_SET overlay. Other
  ro.debuggable=1 effects in the rc files:
  - `start console`, which fails because there is no /dev/console.
  - `chmod` of /data/misc/trace (RAM).
  - The llkd variant, but llkd stays off.
  - `clean_scratch_files` needs dynamic_partitions, which is absent here.

### How to run
1. `run-trial.sh <dir> 630 <trial dir>\romram-capture.ps1`, exactly as for T2: READY -> PROBE ->
   START, 600 s deadline, container SIGKILL at 575 s. `<dir>` is `trial-romram-20261104\adb1` (or
   `adb1-root`).
2. When the reboot starts, run in a second window
   `powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-adb.ps1`
   (add `-Root` on the adb1-root pack). It waits up to 540 s for the adapter and port, then:
   - probes `[fe80::1%<ifIndex>]:5555`, then `169.254.42.1:5555` once Windows has an APIPA address;
   - runs `adb connect` and uses `-s <serial>` for every command;
   - runs `id`, `uname -a` and a few getprops.
   It needs no admin rights and never opens a COM port. Manual fallback:
   `adb connect [fe80::1%N]:5555`, where N is the ifIndex of the adapter with MAC 02-43-52-4E-39-48
   (`Get-NetAdapter`).

### Expected PASS lines (not yet seen on hardware)
- Capture: `port COMn at ...`, `READY sent`, `PROBE + ROMRAM-START sent`.
- K: `crownlte-diag: ADB NCM bound with ACM: ifname=crownadb0 dev_addr=02:43:52:4e:39:44 host_addr=02:43:52:4e:39:48 class=EF/02/01 serial=crownlte-romram-adb`.
  This comes before `USB result stage=gadget-bound` and `serial open errno=0`.
- K: `crownlte-romram: ADB payload: adb.sh and adb_keys (public key) copied ...` (before `exec /system/bin/init`).
- P: `ADB start ...`, then `ADB PASS key installed: -rw-r----- 1 system shell u:object_r:adb_keys_file:s0 ... lines=1`.
- P: `ADB PASS link crownadb0 up: crownadb0 UP 169.254.42.1/16 fe80::1/64 ...`.
- K: `ADB init.svc.adbd=running`. Then P: `ADB PASS adbd listening on tcp 5555`.
- Helper: `PASS tcp [fe80::1%N]:5555 answers`, `PASS adb device ...`, `id: uid=2000(shell) ...`
  (`uid=0(root)` after `-Root` on adb1-root). Then P: `ADB PASS host connected to tcp 5555 (established=1)`.
- P: `ADB status ...` every 30 s. Healthy is `rule20000=1`, `listen>=1`, `link=up/carrier=1`.
  At ~70 s an `--- ADB detail` block dumps `ip rule` and table 97.

### How to verify
- In the adb shell:
  - `getprop ro.boot.crownlte_adb` gives 1.
  - `ip -br addr show crownadb0`, `ip rule`, `ip route show table 97`.
  - `ls /dev/block`: no sd* nodes, same as every ROM-RAM run.
  - `cat /proc/mounts | grep -E ' / | /data '`: ro root, tmpfs /data.
- Serial must keep flowing (K/L/P) while adb is in use, until the 600 s restart, which must still
  happen. Then the phone boots normally. Restore bright RECOVERY as usual.
- Not PASS:
  - `ADB NCM dropped` or `not in the bound gadget`.
  - `ADB REPAIR` lines that repeat. Something keeps reconfiguring the link; note what changed.
  - `unauthorized` in the helper: key not taken. Check `ADB PASS key installed`.
  - Repeated `ADB init.svc.adbd=stopped/running` flips: UsbDeviceManager is toggling sys.usb.config.

### Rules for the adb session
- Root in the container is the same root the rc services already have. The UFS SCSI write guard,
  BLKROSET, storage masks and tmpfs /data are unchanged, and they remain the backstop.
- Still never run anything that writes storage or partitions: no `dd of=`, mkfs, `adb remount`,
  `disable-verity`, sideload/flash, or `adb reboot <target>`. A plain `adb reboot` only ends the PID
  namespace. Lineage is then gone until the outer restart.

### Open risks (untested on hardware)
1. Composite ACM+NCM on dwc3 and the Windows enumeration (usbccgp + usbser + UsbNcm against Linux
   f_ncm). The fallback is ACM-only, logged. If UsbNcm fails, RNDIS (also in-box) would be the next try.
2. The netd routing rule is read from AOSP main source, not checked on this build. If `rule20000=0`
   or SYN-ACKs never leave, an own `ip rule` is the fix.
3. UsbDeviceManager may toggle `sys.usb.config` none/adb. Each toggle restarts adbd, the keepalive
   covers it, and TCP sessions drop and need `adb connect` again.
4. adbd's dual-stack listen (libcutils socket_inaddr_any_server) is not verified. IPv4 needs the
   Windows APIPA address (can take about a minute).
5. Windows getaddrinfo parses `fe80::1%17` with the scope (checked on the test PC). The end-to-end
   `adb connect` to a scoped address is untested.
6. ADB_ROOT side effects beyond the list above. Any adb host on this USB link has key-authorized
   access. The key is the test PC key.

### ADB security notes (Sol R1 S1-S3, 2026-11-06)
- The storage and sysfs masks are NOT a security boundary against the root adb shell (ADB_ROOT=1). Root in the container can mknod block nodes, clear BLKROSET, unmount masks or mount a fresh sysfs, and so can READ real partitions including EFS. Writes are still refused by the kernel UFS SCSI write guard (the backstop). Acceptable only because the adb session is the operators own diagnostic channel; never treat ADB_ROOT packs as containment for untrusted code.
- Default-build identity: compare the default builds by rebuilding with ADB unset and running cmp on diagnostic-initramfs.cpio.gz; record both full hashes and the build flags when claiming identity.
- templates/adb.sh "ESTABLISHED" only means a TCP peer connected, not that adb authenticated. The authenticated PASS is the Windows helper's adb shell check.

## EFS_RO_DIR: read-only RAM copies of selected EFS files (build-only, 2026-11-07)

Why: the B1-hal trial (2026-11-07) showed `android.hardware.bluetooth@1.0-service` aborting with
"Open: No Bluetooth Address!" because ROM-RAM never mounts EFS, so `/efs/bluetooth/bt_addr` is
missing. This option is off by default. Builds without it differ only in `init` (unused code) and
`probe.sh` (an extra block that only runs when `/dev/crownlte/efs-ro.sh` exists).

Input: `EFS_RO_DIR=<dir>` holding `MANIFEST` and the files it names. Keep the dir outside git,
mode 0700. On gekko: `rom-ram/efs-ro/` (bt_addr and wifi.mac.info copied read-only from the phone's 4.9 Lineage).

    D <path under efs, or .> <owner> <group> <mode> [<label>]
    F <path under efs> <owner> <group> <mode> <sha256> <file in dir> [<label>]

Build time (`gen_payload.py`):
- Every file must match its sha256 and be 1..4096 bytes. At most 16 entries.
- `D .` comes first. Each parent needs an earlier D line. Paths are plain names only (no `.`/`..`).
- Owners come from a fixed AID table. Modes must be <= 0777.
- An optional label must equal what plat+vendor file_contexts give `/mnt/vendor/efs/<path>`.
- Refused together with TEE_T2, which mounts a real EFS copy at the same place.
- Output: `/crownlte/efs-ro/list` plus `f0..fN` (0400 in the cpio), `/crownlte/efs-ro.sh`
  (templates/efs-ro.sh), a payload-id suffix, and an `on fs` block plus the `crownlte_efs_ro`
  service appended to init.diag.rc.
- The host test populates and re-checks the list into an empty directory and must refuse a
  wrong-sha list. Its temp dirs are deleted.
- File bytes are never printed.

Boot (PID1, `romram.h` step 5e, before the switch to Lineage init):
1. Mount a tmpfs at `/mnt/vendor/efs` (64 KiB, 64 inodes, nosuid/nodev/noexec).
2. Check each payload file's size and sha256, write it with O_EXCL, set owner/group/mode, then
   re-hash the copy.
3. Remount read-only (MS_REMOUNT|MS_RDONLY) and require ST_RDONLY.
4. Re-check every entry (type, owner, mode, sha256).
5. Copy efs-ro.sh to the container's RAM `/dev/crownlte/efs-ro.sh` (0755).
6. Log exactly one line: `crownlte-romram: efs-ro: N files, sha ok`.

Any failure stops the ROM stage (`stage=efs-ro-*`), like any other manifest failure. The EFS partition is never opened.

Lineage init:
- The EFS_RO `on fs` block in init.diag.rc runs first, because init parses this file before its
  imports. It runs `exec_start crownlte_efs_ro`: init blocks until `efs-ro.sh` exits (fix round
  2026-11-07, Sol R1 #1; before that the init built-ins failed open). The script (su domain):
  1. requires exactly one tmpfs mount at `/mnt/vendor/efs`, first option `ro`, plus
     nosuid/nodev/noexec;
  2. `mount -o remount,rw,nosuid,nodev,noexec`, checks `rw`;
  3. `restorecon -R /mnt/vendor/efs` (labels need the loaded policy; labels set before policy
     load do not survive on tmpfs);
  4. `mount -o remount,ro,nosuid,nodev,noexec`, then requires the step-1 flags again (the kernel
     prints `ro` when `__mnt_is_readonly`, the same test that sets ST_RDONLY) and a new-file
     write refused with EROFS ("Read-only file system");
  5. sets `crownlte.efs_ro=ok` (read back), logs
     `K: crownlte-romram: efs-ro PASS labels restored; ... verified` and exits 0.
  Any failed step logs `efs-ro FAIL stage=<step>` (priority 3), tries a best-effort ro remount
  and exits 1. The service has `reboot_on_failure reboot,crownlte-efs-ro`, so a non-zero exit or a
  failed start makes init reboot: the PID namespace ends (`signaled=1 signal=1`, namespace gone,
  no retry) and the outer deadline restarts the phone. The init queue is cleared, so the rest of
  `on fs` (including the vendor bind) never runs on a writable efs. A hang blocks init until the
  deadline. After `exec_start` the action runs `wait_for_prop crownlte.efs_ro ok`, so a helper
  that never ran (for example an init parse error in the service block, which turns `exec_start`
  into a logged error) also blocks init until the deadline instead of failing open.
- Then the vendor's own `on fs` runs `mount none /mnt/vendor/efs /efs bind`. That line was never
  disarmed. Until now it failed with ENOENT. Now /efs is the same read-only mount, as on the phone.
- The vendor's restorecon/chown/chmod/mkdir on efs then find correct labels or fail with EROFS.
  Harmless.
- The rw window is inside the blocking helper (init runs nothing else meanwhile). It is RAM only.

Artifacts (gekko rom-ram/, build-only, UNTESTED on the phone):
- build-31 (src 39f2eaf, ramdisk 68acee0d...): first EFS_RO build. Its pack
  `pack-romram-bt-b1-hal-r2-efs` (recovery b1f34213...) is SUPERSEDED (Sol R1: the ro remount
  failed open and the probe could report a false PASS); deleted on gekko, a copy is on the PC.
- build-32 (src 46a3670, same flags: `ADB=1 ADB_ROOT=1 ADB_PUBKEY=... EFS_RO_DIR=...`, absolute
  paths in build-32/BUILD-CMD.txt): ramdisk
  `82771399d5af1ff8afc6b575ef8edddd57d5ea5cc30db67084e7a05ec848f3fa`. Differs from build-31 only
  in `init`, `init.diag.rc`, `probe.sh` and the new `efs-ro.sh`; manifest c623622e and efs-ro
  list 430a4c99 unchanged.
- `pack-romram-bt-b1-hal-r2-efs2`: same inputs as the old efs pack (Image c08c45b8, DTB
  romram-bt-b1 adedcd7d, shim bbea959, parent a8198be0) except the ramdisk (build-32). recovery
  `f2a8ee3d2a7d1fe75a682dd662a4a46b38247d2a53ff44a414d8570c498e9721`, mode 0600 (contains the
  MACs). Restore RECOVERY 8763860c afterwards.

Expected (build-31/build-32 EFS set):

| path | owner | mode | label |
|---|---|---|---|
| `/mnt/vendor/efs` = `/efs` | radio:system | 0771 | efs_file |
| `bluetooth/` | system:bluetooth | 0770 | bluetooth_efs_file |
| `bluetooth/bt_addr` | system:bluetooth | 0640 | bluetooth_efs_file |
| `wifi/` | wifi:wifi | 0755 | wifi_efs_file |
| `wifi/.mac.info` | wifi:wifi | 0644 | wifi_efs_file |

PASS lines:
- K: `crownlte-romram: efs-ro: 2 files, sha ok` (before `exec /system/bin/init`).
- K: `crownlte-romram: efs-ro PASS labels restored; /mnt/vendor/efs ro,nosuid,nodev,noexec verified
  (1 tmpfs mount, write refused with EROFS: u:object_r:efs_file:s0 /mnt/vendor/efs)`.
- K: `efs-ro crownlte.efs_ro=ok; vendor on fs may proceed`.
- P (probe n=6, ~60 s): `--- efs-ro`, two `tmpfs ... ro,` mount lines (/mnt/vendor/efs and /efs),
  `ls -laRZ` with the table above, and
  `efs-ro PASS: /mnt/vendor/efs: ro, write refused EROFS; /efs: ro, write refused EROFS`.
  The probe requires both mounts (exactly one tmpfs each, first option `ro`) and EROFS on both.
- logcat: `get_local_address: Trying /efs/bluetooth/bt_addr` with no "No Bluetooth Address!" and no SIGABRT.

Not PASS:
- `stage=efs-ro-*` in the STOPPED line (PID1, before Lineage init).
- `efs-ro FAIL stage=...` from the helper, then a namespace SIGHUP: `reboot_on_failure` ended
  the ROM stage on purpose. Look at the stage name.
- `efs-ro FAIL: ...` from the probe (a mount missing, not `ro`, or writable).
- `efs-ro INCONCLUSIVE: ...`: the write was refused, but not with EROFS (for example ENOSPC or
  EACCES), so it does not prove read-only.
- An `rw` efs mount line.
- `restorecon` labels left as `tmpfs` (the helper checks the restorecon exit status, not each label).

Limits:
- The root adb shell (ADB_ROOT=1) can remount the tmpfs rw. It is RAM only and is gone at the
  next boot. The UFS SCSI write guard stays the backstop.
- The MAC values are in the ramdisk (and thus the RECOVERY image). Do not publish those images.

## AUDIO_A5: audio stage A5 ramdisk (build-only, 2026-11-14)

Branch `romram-adb-audio` (from `romram-adb-shub`, so SHUB_S2 stays), kernel
`crownlte-audio-a5` (Documentation/crownlte/audio-a5.md). The vendor audio HAL
needs nothing new in the container: the HAL (audio.primary.universal9810.so,
libaudioproxy.so), mixer_paths.xml and the calliope firmware are on the read-only
VENDOR image, ueventd serves /vendor/firmware, and /dev/vts_fio_dev stays absent
(no VTS driver; the HAL does not open it). AUDIO_A5=1 (gen_payload.py) only:
- requires EFS_RO_DIR to carry the Maxim DSM speaker calibration as the phone
  has it: `D maxim audioserver audio 0770` + `F maxim/rdc_cal`, `rdc_cal_r`,
  `temp_cal` audioserver:audio 0660 (12 bytes each, copied read-only from
  EFS.img 20261105-215828 add9ce72..., mounted ro from a copy that was deleted);
- logs size + sha256 of the vendor audio files the build saw.
Nothing reads the calibration in A5 (amps unbound until A6); the vendor init
`mkdir /efs/maxim` / chown / chmod lines fail harmlessly on the read-only RAM
copy. EFS input on gekko: /mnt/ssd/a5/efs-ro-a5 (0700; S2 set + 3 maxim files).

Build: `ADB=1 ADB_ROOT=1 ADB_PUBKEY=rom-ram/adb-host-key/adbkey.pub
EFS_RO_DIR=/mnt/ssd/a5/efs-ro-a5 SHUB_S2=1 AUDIO_A5=1 build.sh rom-ram/build-37`.
With a kernel without the sensor hub S2 driver the SHUB_S2 runtime steps only log
(Yama absent: the hub stays closed; no efs_cal import node).

## SLEEP_OK: sleep-capable ramdisk (build-42, 2026-11-16; build-43: 420 s; build-44/45/47: evidence lines; build-54: EINTR fix; build-60: firmware path)

**build-60 (2026-11-19) is the only SLEEP_OK ramdisk to run.** build-54 fixed the timer (below), but
on the int16-sleepu-r2 run (build-54) every suspend attempt still aborted 3-6 ms into freezing user
space (`Abort: Last active Wakeup Source: eventpoll`, `suspend_fail=4`, errno -16, step freeze). At
each `PM: suspend entry` the kernel's firmware cache re-requests the Wi-Fi firmware; the direct load
failed (-2), so it fell back to the sysfs user helper, and that uevent woke an EPOLLWAKEUP listener in
the container. The kernel reads firmware relative to init_task's root, which in this vehicle is PID1's
initramfs, not the container's VENDOR mount. build-60 = build-54 plus one change (200c4f6): right after
the container clone PID1 sets `firmware_class.path` to
`/vendor/firmware,/proc/<pid>/root/vendor/firmware` (the container's VENDOR firmware directory, reached
through its /proc root) and logs `crownlte-diag: firmware_class.path := <value> errno=0; reads <value>:
match`. The int16 trial DTBs from 0158130bf also carry `firmware_class.path=/vendor/firmware` in their
bootargs (the daily path, as on 4.9). Non-SLEEP_OK PID1 is unchanged by build-60.

build-54 fixed this: builds 42-47 end every trial at
Android's first suspend attempt: the freezer interrupts the timer child's `epoll_wait()` with EINTR,
and those builds took that as a restart reason (`independent timer event=2 reason=5 errno=4`,
`verdict=INCONCLUSIVE:not-the-deadline reason=sleep-error`; seen on the 2026-11-19 int16-sleepu run,
restart at 111 s). build-54 = build-47 plus one change (5622e60): an EINTR goes straight back to the
deadline check (not a tick, so the deadline is never missed), bounded at 20000 in a row or 200000 in
all, and is counted as `timer_eintr=` on evidence line 2. Every pack on builds 42-47 has the flaw
(the int14 sleep packs named below included); only int16-sleepu has been repacked
(`int16-sleepu-r2` with build-54, then `int16-sleepu-r3` with build-60). Non-SLEEP_OK PID1 is unchanged.
Build: build-41's options plus `SLEEP_OK=1` (`-DRR_SLEEP_OK`; never the default), from
/mnt/ssd/host-builds/kernel-upgrade with an absolute `ADB_PUBKEY`
(`ADB=1 ADB_ROOT=1 ADB_PUBKEY=/mnt/ssd/host-builds/kernel-upgrade/rom-ram/adb-host-key/adbkey.pub
EFS_RO_DIR=/mnt/ssd/a5/efs-ro-a5 SHUB_S2=1 AUDIO_A5=1 SLEEP_OK=1 /mnt/ssd/int14-tools/romram-src/build.sh rom-ram/build-60`
(build-54 was built with the same command); build.sh
changes into the build dir first, so a relative key path fails silently). **build-47**
(build-46 is not used on this branch) = build-45 with bracketed clock samples, disproven
transients dropped, and the RTC alarm counted from the RTC wakeup source's `event_count` (below; Sol R4
on build-45); build-45 = build-44 with per-cycle deadline evidence and a verdict (Sol R3 on build-44);
build-44 = build-43 plus the first evidence line; build-43 = build-42 with the deadline 420 s (7 min):
build.sh makes a SLEEP_OK ramdisk exactly 420 s and every other ramdisk exactly 600 s. Non-SLEEP_OK
builds are unchanged (their PID1 is byte-identical). The build-45 packs are kept as `-r6-b45`, the
build-44 ones as `-r6-b44`, the build-43 ones as `-r6-b43`. Packs (build-47, int14 r6):
`int14-sleep-r6` (s2idle default
DTB) and `int14-sleep-rtc-deep-r6` (S-RTC + deep default; OWNER GATE S-RTC: attended T3 only). There
is no `-sleep-deep-r6`: the deep and RTC tests run in one boot of the rtc-deep pack (below). The
build-42 packs (`int14-sleep-r5`, `-sleep-deep-r5`, `-sleep-rtc-deep-r5`, 600 s) are superseded.

What changes:
- The container keeps `/sys/power/state`, `/sys/power/wakeup_count` and `/sys/power/mem_sleep`, so
  Android's suspend service suspends the system with the DT's default mem_sleep after a Power blank.
  `/sys/power/disk` and `/sys/power/autosleep` stay masked, as do all UFS, SCSI and typec masks.
- PID1's deadline (420 s with build-43, `deadline_s=420` in every `alive` line; build-42: 600 s) and
  the independent restart timer count on CLOCK_BOOTTIME: suspended time counts. The container is
  killed at 395 s; a ROM start is refused after 360 s. The timer child also arms a CLOCK_BOOTTIME_ALARM at the deadline (EPOLLWAKEUP).
  - `-sleep-rtc-deep`: the S-RTC is a wake alarm RTC, the alarm wakes the phone at the deadline and
    it restarts into Lineage without a key, but only if the timer start line reports
    `deadline wake alarm armed (...) errno=0` and `RTC wake alarms available`. If arming failed
    (errno != 0) the restart falls back to the next wake: **press Power** after the deadline, as below.
  - Every pack: if the phone is still asleep after the deadline (and the RTC pack has not restarted
    by itself within ~1 min of it), **press Power**; the restart follows within ~1 s of the wake.
  - `-sleep` and `-sleep-deep`: no wake alarm RTC. If the phone is asleep at the deadline, the restart
    happens at the next wake: **press Power** (it restarts within ~1 s of the wake, and the container
    is killed at that wake too).
- Identification: `crownlte-diag: sleep_ok=1: SLEEP_OK ramdisk: ...` in the banner, `sleep_ok=1` at the
  end of every `alive` line, `crownlte-diag: sleep_ok=1: deadline on CLOCK_BOOTTIME ...; deadline wake
  alarm armed (...) errno=0; RTC wake alarms available|not available: ...` (the timer start), and
  `crownlte-romram: sleep_ok=1: /sys/power/state, wakeup_count, mem_sleep left visible ...`.
  `/crownlte/payload-id` ends with `; sleep_ok 1`.
- **Deadline evidence lines (build-45; build-47).** The timer child samples at each of its 100 ms ticks the
  kernel's own per-cycle counters: `/sys/power/suspend_stats/{success,fail}` (one per pm_suspend()),
  the sleep platform's outcome counters (`exynos9810-sleep/status`: every cycle, s2idle or deep, counts
  as exactly one of `slept` / `s2idle` / `early` / `aborted` / `refused`; `deep_requests` and `demoted`
  count the arbiter), the RTC cell's wakeup source `event_count` (`rtc0/device/wakeup/wakeupN/`: the
  S2MPS18 alarm handler reports every alarm to it, twice: `pm_wakeup_event()` and `rtc_update_irq()`)
  and CLOCK_BOOTTIME minus CLOCK_MONOTONIC (grows while timekeeping is suspended: deep sleep **and**
  s2idle, so the clock gap alone cannot tell them apart). The clocks are read MONOTONIC, BOOTTIME,
  MONOTONIC and a sample counts only if the two MONOTONIC reads are at most 0.5 ms apart (a delayed
  read, preemption or an interrupt between the reads, would look like suspended time); up to 8 tries,
  rejected ones counted as `clock_rejects`. A gap growth that a later sample disproves (the gap back
  down: suspended time never shrinks) is dropped and counted as `transients`. The RTC cell's
  `power/wakeup_count` is shown too (`rtc_wakeup_count`) but is **not** an alarm counter: the kernel
  counts it only while `events_check_enabled` is set, from a write of `/sys/power/wakeup_count` (Android's
  suspend service writes it before each suspend) until the end of that suspend or the first wakeup
  event `pm_wakeup_pending()` sees; the verdict does not use it. A window between two samples with exactly one pm_suspend() and exactly
  one outcome is one cycle (`single/<mode>`: `deep-slept` only when the platform counted `slept`); two
  cycles in one window (`merged`), a gap with no outcome counted or a gap that grows again after it
  (`unexplained`), or counters out of step (`inconsistent`) are `ambiguous`. A cycle's start is at
  most `start_max_ms` = the sample after it minus its suspended time; sub-20 ms sleeps are separate
  cycles and never add up into a longer one. At the deadline the timer waits up to 1 s for a cycle
  still returning, reads the kernel log (`PM: suspend entry (<mode>)`, printed after the arbiter so a
  demoted request reads `s2idle`; `Resume caused by IRQ <n>, <name>`; `PM: suspend exit`) as a
  cross-check of the last cycle, and writes two lines (each < 1024 bytes) to /dev/kmsg (and /dev/pmsg0
  if present; `pmsg=-2`: the trial DT has no pmsg zone):
  - `crownlte-diag: sleep_ok evidence: verdict=PASS|INCONCLUSIVE:<reason> reason=<restart reason>
    elapsed_ms=... deadline_s=420 kill_ms=395000 cycles=<windows closed> last=[single|ambiguous/<mode>
    t_prev=... t_next=... suspended_ms=... start_max_ms=... calls=<success>+<fail> deep_req=...
    demoted=... slept=... s2idle=... early=... aborted=... refused=... rtc_events=... rtc_wakeup_count=...
    pm_wakeup_irq=...
    irq_name=... last_resume_reason=...] kmsg=[entries=... last_mode=... last_entry_s=... exit=0|1
    s2mps18_resume=0|1 orphan_exit=0|1 lost=0|1]` (`last`: the newest cycle; its counts are the
    deltas over its window; times are PID1 time in ms);
  - `crownlte-diag: sleep_ok evidence 2: boottime_ms=... monotonic_ms=... suspended_ms=...
    cycles_suspended_ms=... pending=... suspend_success=... suspend_fail=... last_failed_dev=...
    last_failed_errno=... last_failed_step=... pmsg=... rtc0=<driver>_<device> clock_rejects=...
    transients=... timer_eintr=... older=[<kind>/<mode> t_prev..t_next Nms],...` (`rtc0` must read
    `s2mps18-acpm-rtc_...`; `clock_rejects` and `transients` are counts over the boot, normally 0;
    `timer_eintr` (build-54) counts the timer child's waits the freezer interrupted: usually one
    per suspend attempt, aborted ones included, but a freeze that finds the child outside its wait
    adds none, so it is not a lower bound on the number of suspends)
    (up to three older cycles, newest first).
  The kernel logs no per-cycle line of its own: `deep cycle: slept ...` is rate-limited and
  `deep request: ...` is logged only when the veto set changes, so neither is used; the per-cycle
  result comes from the counters above and the wake from `/sys/power/pm_wakeup_irq`,
  `/sys/kernel/wakeup_reasons/last_resume_reason` (cleared at each suspend) and `/proc/interrupts`.
  **Where to read them with the cable out:** the trial DT's ramoops console zone is what the returned
  4.9 Lineage exposes as `/sys/fs/pstore/pmsg-ramoops-0`, which run-trial.sh saves as
  `first-return-pmsg.bin` (it holds the trial boot's last ~16 KB of console: every earlier trial dir
  shows PID1's deadline lines there). `grep -a 'sleep_ok evidence' first-return-pmsg.bin`.

PID1 while unplugged:
- **Unplug only after START** (Android running). Before START an EOF after READY disables the ROM stage
  (`serial-eof-after-ready`), as in every pack.
- The unplug hangs up the ACM tty: `serial write errno=5 (Input/output error); closing serial endpoint`.
  PID1 reopens `/dev/ttyGS0` every second (the open works without a host; writes fill the gadget's
  8 KiB buffer, then wait) and keeps caching the kernel log and the `L;`/`P;` lines (4 MiB; an overflow
  drops the oldest unsent bytes, counted in `cache_dropped`, and a newline marks the gap).
- While the system is suspended PID1 is frozen like every task: no `alive` lines for the sleep; they
  resume at the wake. `elapsed_ms` includes the sleep (CLOCK_BOOTTIME).
- Replug: the COM port comes back; restart the capture. The stream restarts at the beginning of the
  cache (after the probe: the unsent part and at most 1 MiB already sent), after a newline, so lines
  repeat. A READY sent after the replug is ignored (after START only DONE counts); no PROBE/START is
  needed. adb over NCM: reconnect (`adb connect`).

Expected kernel lines:
- **s2idle** (`int14-sleep-r5`, or a deep pack with the cable in): `PM: suspend entry (s2idle)`; a deep
  pack with the cable in logs `deep request: s2idle instead, vetoes usb-host (BC_STATUS ...)` first (a
  PC port; a wall charger does not veto); the watchdog is stopped for s2idle (no `kept armed` line); at
  the wake `PM: suspend exit`; the s2idle counters in
  `/sys/devices/system/cpu/cpu*/cpuidle/state*/s2idle/usage` go up.
- **deep** (deep packs, cable out): `deep request: deep allowed (...)` (logged when the veto set
  changes), `PM: suspend entry (deep)`, `s3c2410-wdt 10050000.watchdog: suspend: kept armed, timeout
  60 s, WTCON ...`, `Disabling non-boot CPUs`, `sleep: deep: CPU_SUSPEND fn=0xc4000001 state=0x3000000
  0x60c=...` (the last line before the sleep); after the wake `deep cycle: slept ... psci=0 ...
  WAKEUP_STAT=... EINT_PEND=... N ms`, `s3c2410-wdt ...: resume: armed, timeout 30 s, WTCON ...` (or
  `resume: found WTCON ... restarting` if the block lost its state), `PM: suspend exit`;
  `/sys/devices/platform/exynos9810-sleep/status` shows `slept N`. `/proc/uptime` advances by the real
  time.
- **Watchdog check:** stay asleep for more than 60 s (3 min). A reset about 60 s after the `CPU_SUSPEND`
  line (shim bounce) is sleep-1 failure F5 and a daily blocker: report it at once.
- `deep refused: ...` / `deep cycle: refused: ...`: a late gate refused (two in a row start the
  backoff); the system then sleeps s2idle.

### One boot of `int14-sleep-rtc-deep-r6`: deep sleep, Power wake, sleep again, the alarm restart

Times are PID1 time (`elapsed_ms`, CLOCK_BOOTTIME, from /init start); the restart is at 420 s.
1. Boot, READY / PROBE / START as usual; wait for `sys.boot_completed=1` (about 90-120 s). Check the
   timer start line: `deadline wake alarm armed (...) errno=0; RTC wake alarms available`.
2. By ~150 s: unplug the cable, press Power (screen off). Expected: `deep request: deep allowed`,
   `PM: suspend entry (deep)`, `suspend: kept armed, timeout 60 s`, `sleep: deep: CPU_SUSPEND ...`.
3. Wait 3 min (longer than the 60 s watchdog: a reset ~60 s after `CPU_SUSPEND` is F5, a daily
   blocker), then press Power: `deep cycle: slept ...`, `resume: armed, timeout 30 s`,
   `PM: suspend exit`, the screen comes on. Now ~330-340 s.
4. Replug for ~20 s so the capture gets the deep cycle from PID1's cache (the stream restarts at the
   start of the cache after a newline; lines repeat), then unplug again **by 360 s**. No replug and
   no capture after that.
5. Press Power (screen off) **by ~365 s** and leave the phone alone, unplugged: it must sleep deep
   again **before 395 s** (at 395 s PID1 kills the container; a phone still awake then never sleeps
   again). At 420 s the deadline alarm (CLOCK_BOOTTIME_ALARM on the S-RTC) should wake it and PID1's
   timer restarts the phone into Lineage. If it has not restarted by ~480 s, press Power (the restart
   follows the wake; the run is then inconclusive for the RTC wake).
6. After the return to Lineage, run-trial.sh saves `first-return-pmsg.bin`; read both evidence
   lines.

**A keyless restart at ~420 s alone proves nothing**: the same restart happens with the phone awake
(a late replug, a phone that never slept again), and an s2idle sleep grows the clock gap like a deep
one. The RTC wake **passes** only if line 1 shows `verdict=PASS`. PID1 computes it (tested on the
host) from the newest cycle, and it means all of:
- `reason=deadline`; no cycle still open (`pending=0` on line 2);
- `last=[single/deep-slept ...]`: exactly one pm_suspend() (`calls=1+0`) and one platform outcome in
  the window, and that outcome is `slept=1` (the platform completed deep sleep; a deep request demoted
  to s2idle reads `single/s2idle`, a refused or early-woken one `deep-refused` / `deep-early`);
- `t_next` between 420000 and 422000 (the sample after the wake, within 2 s of the alarm);
- `start_max_ms` <= 395000 (the cycle began before the container kill) and `suspended_ms` >= 20000;
- `rtc_events` >= 1 (the RTC wakeup source's `event_count` rose in that window: an RTC event.
  It is not alarm-only: the RTC core also reports from `rtc_set_time()` and its expired-alarm
  enqueue/remove paths, so it proves an alarm only together with the next two conditions) and the wake IRQ is the S2MPS18 PMIC interrupt, the RTC alarm's chain
  (`irq_name=s2mps18-irq`, or `last_resume_reason` naming it); `rtc_wakeup_count` is information only
  (0 is no failure: it counts only while `events_check_enabled`);
- the kernel log agrees on the same cycle: `kmsg=[... last_mode=deep ... exit=1 s2mps18_resume=1
  orphan_exit=0 lost=0]` (its last entry is deep, it has its exit and an S2MPS18 resume line, and no
  record was lost).
Also check by hand: line 2's `older=` shows step 3's sleep as `single/deep-slept` with about the
`deep cycle: slept ... N ms` time captured at step 4 (a mismatch: report).

**Inconclusive** (report, no verdict on the RTC wake): any `verdict=INCONCLUSIVE:<reason>`, for example
`last-window-ambiguous` (merged sleeps, a gap without its outcome), `last-cycle-not-deep-slept` (s2idle
demotion), `cycle-still-open`, `kmsg-exit-missing`, `kmsg-entry-missing`, `kmsg-lost`,
`entered-after-the-container-kill`, `wake-not-at-the-deadline`, `no-rtc-alarm-event`,
`wake-irq-not-s2mps18`; line 1 missing from `first-return-pmsg.bin`; a replug or capture after 360 s;
a Power press needed after 420 s.

## int15: hardware owner gates open for testing (G-HAPTIC, G-LED, G-SD, G-OTG + G-USBC-IRQ; 2026-11-16)

Owner decision 2026-11-16: each gate goes through its own trial pack, a Sol review and this attended
fail-safe check before it reaches the daily DTB (the daily stays int14 r6's). Kernel
`crownlte-integration-15` (Documentation/crownlte/integration-15.md), ramdisk **build-41** (600 s,
`romram-adb-audio-pid1` 04d7074) in every pack:

| Pack | Gates open (besides G-CHG-RESTART) | Use |
|---|---|---|
| `int15-haptic` | G-HAPTIC | first; isolates the motor |
| `int15-led` | G-LED | |
| `int15-sd` | G-SD | |
| `int15-otg` | G-OTG + G-USBC-IRQ | |
| `int15-gates` | all four | only after the four single packs passed |

Each pack also sets its gate's self-test switch: at boot the kernel prints one
`int15 selftest: <haptic|led|sd-rail|otg> PASS|FAIL ...` line per armed gate (`SKIP` if the switch is
set with the gate closed). Any `FAIL` line: stop, do not run the gate's manual steps, pull the
`kmsg-serial.txt` and report. All register dumps below are reads only (`i2cget`, `cat`); never
`i2cset`. Run with the phone on the cable (serial capture) unless a step says otherwise; adb root is
available (`ADB_ROOT=1`).

### int15-haptic (G-HAPTIC)
1. `dmesg | grep -E "int15 selftest: haptic|hw1 selftest: max77705"`: `int15 selftest: haptic PASS
   intensity0-run: EN+LRA+DIV on, BIASEN, PWM 642/1284 ticks running; stop: EN+LRA off, PWM stopped
   ...` and `hw1 selftest: max77705-pmic PASS ... haptic=armed`. No vibration during boot.
2. **Fail-safe first, intensity 0:** hold the phone, then
   `echo 0 > /sys/class/timed_output/vibrator/intensity; echo 1000 > /sys/class/timed_output/vibrator/enable`.
   Expected: no vibration and no buzz for 1 s; dmesg `haptic: 1000 ms, intensity 0, duty 24414/48828 ns`.
   **If the motor moves or buzzes:** `echo 0 > /sys/class/timed_output/vibrator/enable`, stop, report:
   G-HAPTIC closes again.
3. One tap: `echo 10000 > /sys/class/timed_output/vibrator/intensity; echo 30 > /sys/class/timed_output/vibrator/enable`:
   one short tap; `cat /sys/class/timed_output/vibrator/enable` -> 0 afterwards. Then one keyboard
   tap in Android with haptic feedback on (the vibrator HAL path). `dmesg | grep haptic`: no
   `not confirmed` / `failed` line.
4. Screen off, let it suspend, wake, repeat step 3 (resume re-init). Pass = steps 1-4 as written.

### int15-led (G-LED)
1. `dmesg | grep "int15 selftest: led"`: `led PASS blink: LEDEN=0x80 ... off: LEDEN=0x00 ...`. The blue
   LED may flicker once for a few ms at boot (the self-test), nothing else.
2. Blink through the light HAL's file: `echo "0x00ff0000 500 500" > /sys/class/sec/led/led_blink`:
   red, about 0.5 s on / 0.5 s off; `cat /sys/class/sec/led/led_blink` -> 1.
3. Off: `echo "0x00000000 0 0" > /sys/class/sec/led/led_blink`: LED off, `cat` -> 0; also
   `echo 0 > /sys/class/sec/led/led_pattern`: off.
4. A notification with the screen off: the LED blinks (HAL path). Reboot: the LED goes off during
   the shutdown. Pass = steps 1-4.

### int15-sd (G-SD)
**Prerequisite (Sol R2-S8): an expendable microSD card** with no data of any value, freshly
formatted, and nothing else of value on it during the run: step 4 removes the card during a write,
which can corrupt the filesystem (metadata, not only the file being copied). Never use a card that
holds photos, backups or an adopted-storage volume.
Read-only views: `cat /sys/devices/platform/sd-rails/rail_regs` (self-test DTB only) and
`dmesg | grep -E "sd-rail|sd-rails|sd rail|mmc0|dwmmc|vqmmc|vmmc"`.
1. Boot **without** a card: `int15 selftest: sd-rail PASS gate G-SD OPEN: refused 134/134 with no write
   ..., accepted 3/3 with read-back ...`, `hw3 selftest: sd-rails PASS L31CTRL(0x68)=.. L2CTRL1(0x4a)=..`,
   the dw_mmc probe, and **no** `sd rail update` line (no power-up without a card). If the hw3 line
   says `FAIL unknown state`: stop and report the L2CTRL1 value (its boot value was never read
   before; 0x28 is expected).
2. Insert a card: within ~0.2 s `ACPM-MFD: sd rail update reg=0x68 val=0xc0 ...` (vmmc on), LDO2 at
   vsel 0x28 (or `reg=0x4a val=0x28 mask=0x3f`), `reg=0x4a val=0xc0` (vqmmc on), `mmc0: new ... card`;
   `rail_regs`: `L31CTRL(0x68)=0xe8 vmmc on 2.8 V L2CTRL1(0x4a)=0xe8 vqmmc on 2.8 V`; vold mounts it.
   A UHS card: `mmc0: new ultra high speed SDR104|SDR50 ...` and `reg=0x4a val=0x00 mask=0x3f`
   (1.8 V), `rail_regs` then `L2CTRL1(0x4a)=0xc0 vqmmc on 1.8 V`.
3. Eject while idle: `mmc0: card ... removed`, both rails off (`reg=0x68 val=0x00`, `reg=0x4a val=0x00
   mask=0xc0`); vold unmounts; no `sd rail update` after that.
4. **Expendable card only.** Re-insert, start a large copy to the card, eject during the copy.
   Expected from the kernel: I/O errors for the outstanding requests, `mmc0: card ... removed`, both
   rails off as in 3, no kernel warning or oops. **The filesystem on the card may be corrupted**
   (an interrupted write can leave metadata half-written; vold may report it as damaged at the next
   insert): this is expected and not a kernel failure. Before the card is used again for anything,
   run an offline filesystem check on a PC (`fsck.vfat -a` / `fsck.exfat` / Windows `chkdsk /f`
   with the card in a reader) or reformat it; for the rest of this run, reformat it in the phone
   (Settings -> Storage -> format) at step 5 before relying on its contents.
5. Re-insert (after UHS the power-up first sets LDO2 back to 0x28); suspend with the card in (screen
   off, wake): one off pair and one on pair per cycle, the card stays mounted; insert/remove while
   suspended wakes the phone.
Pass = all as above, and `rail_regs` only ever shows vsel 0x28 (LDO31), 0x28/0x00 (LDO2), modes
0b00/0b11.

### int15-otg (G-OTG + G-USBC-IRQ)
Charger dumps: `i2cget -f -y <bus> 0x69 <reg>`, bus = the adapter of `/sys/bus/i2c/devices/*-0069`.
1. Boot with only the PC cable: `int15 selftest: otg PASS boost off (CNFG_00=..), ... (0 writes), G-OTG
   OPEN, G-USBC-IRQ OPEN CC_INT_M=.. PD_INT_M=.. INTSRC_MASK=.. (saved ..), port dry, ...` and
   `hw4 selftest: typec PASS ... G-OTG OPEN, G-USBC-IRQ OPEN`. Dump 0xB7 0xB9 0xBF 0xC3 ("before"):
   0xB7 & 0x0a == 0.
2. `grep max77705-usbc /proc/interrupts` twice 30 s apart, nothing changing: unchanged. Unplug and
   replug the PC cable: it rises by a few, then stays still; no `interrupt storm`.
3. A **bus-powered** device through the OTG adapter (flash drive or keyboard): `attach: we are source
   ... DFP`, the `G-OTG: 69:..` field lines, `VBUS on (boost, OTG_ILIM 900 mA, FSW 3 MHz, skip off)`,
   `dwc3 role host requested`, `usb 1-1: new high-speed USB device`; the device works. During the
   session (adb over Wi-Fi, or skip the dump): 0xB7 & 0x0a == 0x0a, 0xB9 bits 7:6 = 01, 0xBF bits
   1:0 = 00, 0xC3 bit 0 = 1. `echo mem > /sys/power/state` fails (EBUSY):
   `system sleep refused: VBUS boost on`.
4. Keep the session over 2 min (the charger watchdog is not kicked during OTG, as on 4.9): the
   device stays powered; read 0xB4 and 0xB7 once and report both.
5. Unplug: `detach`, `dwc3 role device requested`, `VBUS off (detach)`, the restore lines; 0xB7/0xB9/
   0xBF/0xC3 equal step 1. No `teardown incomplete`, `charger field restore pending` or `latched`.
6. Only with a PD device that can swap roles: swap to sink (`PR_Swap 1b: now sink`, `VBUS off (now
   sink)`) and back (`PR_Swap 1d: now source`, `VBUS on`). Otherwise skip.
7. Reboot with the device attached: step 1 again (the shutdown switched the boost off and restored
   the fields and masks).
**Abort** on any `FAIL`, `teardown incomplete`, `interrupt storm`, a warm connector, or 0xB7 & 0x0a
!= 0 after step 5: pull the device, reboot to the daily DTB.

### int15-gates
Only after the four single packs passed: boot, all four `int15 selftest: ... PASS` lines, then
haptic 2-3, LED 2-3, SD 2-3 and OTG 3+5 in one boot (the gates share the MAX77705 0x66 owner and the
charger: no interaction expected; any new failure here that the single packs did not show is
reported with the single-pack logs).

### int15 fix round 1 (Sol R1): additions to the checks above

The packs `int15-*` are the fix-round-1 packs; the reviewed ones are kept as `int15-*-s1`
(SUPERSEDED.txt: do not run). Every step above stays; these lines are added.

- **Every pack, a self-test FAIL now blocks the gate for that boot** (Sol R1-S4). After any
  `int15 selftest: ... FAIL` line the matching "blocked" line must follow; stop that gate's steps
  for the boot and report both lines. **Abort** if a FAIL line has no blocked line after it.
  - haptic: `haptic: self-test failed: blocked for this boot` (plus `, MOTOR_EN off unconfirmed:
    retrying, suspend refused` if EN could not be cleared); the hw1 line ends
    `haptic=selftest-failed`; `/sys/class/timed_output/vibrator` is absent.
  - LED: `led: self-test failed: blocked for this boot`; the hw1 line ends `led=selftest-failed`;
    `/sys/class/sec/led` is absent and the LED is off (if still lit, it goes off at the next
    shutdown).
  - SD: `int15 selftest: sd-rail FAIL: rails not registered this boot, no SD host`; no dw_mmc
    probe (no `mmc0`); `rail_regs` is still readable: report it.
  - OTG: `int15 selftest: otg FAIL: VBUS boost and G-USBC-IRQ blocked for this boot (interrupt off,
    masks as saved), USB roles and the path switch unaffected` (or `masks restore pending,
    retried`); dump 0x25 0x0E/0x0F/0x10 and 0x66 0x23 (they must equal the values before the boot;
    with `restore pending` dump again after 10 s); adb must still work. With an OTG device plugged
    in that boot: `VBUS needed (we are source): refused, the int15 self-test failed this boot` and
    0x69 0xB7 & 0x0a == 0.
- **int15-sd steps 2-5** (Sol R1-S1): these lines must **not** appear:
  `1.8 V signalling refused: no CMD11 accepted`, `1.2 V signalling refused: no CMD11 accepted`,
  `vqmmc signal voltage not set: vqmmc not enabled, card I/O blocked`. If one appears, report it
  with `rail_regs`: that power-up does no card I/O, the next insert/power-up retries.
  Step 5 (re-insert after a UHS card), exact order: `sd rail update reg=0x68 val=0xc0 ... -> 0xe8`,
  then `sd rail update reg=0x4a val=0x28 mask=0x3f 0000 -> 0x28` (the 2.8 V restore), then
  `sd rail update reg=0x4a val=0xc0 mask=0xc0 0x28 -> 0xe8`; never `reg=0x4a val=0xc0` while
  L2CTRL1 is 0x00.
- **Home-key click** (Sol R1-S2): no step: it needs the touch force key, which no current DTB
  enables. The click now runs through the normal haptic path (PWM at the current intensity's duty,
  then MOTOR_EN for 7 ms, the normal stop); at intensity 0 it gives no drive
  (`haptic: homekey press at intensity 0: no drive`).

### int15 fix round 2 (Sol R2): additions to the checks above

The `int15-*` packs are now the fix-round-2 packs; the round-1 ones Sol R2 reviewed are kept as
`int15-*-s2` (SUPERSEDED.txt: do not run), the original ones as `int15-*-s1`. Every step above stays
(int15-sd step 4 now needs an expendable card, see its prerequisite); these lines are added.

- **int15-otg step 1** (Sol R2-S6): with G-OTG open, if dmesg shows `VBUS boost found on (CNFG_00 xx)
  without a session of this driver: switching it off`, the next G-OTG line must be `VBUS boost found
  on: switched off (poll)`. If the trial self-test ran, it shows `int15 selftest: otg FAIL CNFG_00
  OTG|BOOST set before any session: ...` and the `blocked for this boot` line. Dump 0x69 0xB7:
  (value & 0x0a) must be 0. Stop the G-OTG steps for this boot and report the lines.
  **Abort:** `VBUS boost found on: switching it off failed` repeating for more than 10 s, or `VBUS
  boost found on could not be switched off: ownership given up`: unplug everything, reboot to the
  daily DTB, report. (G-OTG closed with the self-test switch: report `VBUS boost found on (CNFG_00 xx)
  with G-OTG closed: left as found`; not expected on a normal boot.)
- **int15-sd step 1, self-test FAIL** (Sol R2-S6 for SD): after the FAIL line there is now one of
  `int15 selftest: sd-rail FAIL: rails confirmed off: L2CTRL1(0x4a)=0x.. L31CTRL(0x68)=0x..`
  (expected 0x28 0x28 if the rails were at 4.9's vsel) or `int15 selftest: sd-rail FAIL: rails NOT
  confirmed off: ...` (possibly preceded by `int15 selftest: sd-rail vqmmc|vmmc: off request <err>
  (n/3)`, `... read <err> (n/4)` or `... state 0x.. is not 4.9's: no off request, left as found`),
  then as before `int15 selftest: sd-rail FAIL: rails not registered this boot, no SD host`. Report
  all of them and `rail_regs`; after "confirmed off" it must show `vmmc off` and `vqmmc off`.
- **int15-sd new step 1b** (gate open, self-test PASS, boot without a card): about 30 s after the end
  of boot the log shows `vqmmc: disabling` then `vmmc: disabling`, with two `sd rail update ...
  val=0000 mask=0xc0` lines (0x4a first, then 0x68) if the boot firmware had left the rails on;
  `rail_regs` afterwards: `vmmc off`, `vqmmc off`. Nothing is written if they were already off.
- **int15-led / int15-haptic** (Sol R2-S7): steps and PASS lines unchanged. After a failed LED write
  the LED now goes off instead of staying lit. Two haptic error lines can appear, only on I2C
  trouble: `haptic: register re-init after resume failed, retried before the next run` and
  `haptic: register init not confirmed, MOTOR_EN refused` (report them; the motor stays off).

### int15 fix round 3 (Sol R3): additions to the checks above

The `int15-*` packs are now the fix-round-3 packs; the round-2 ones Sol R3 reviewed are kept as
`int15-*-s3` (and the older `-s2`, `-s1`; SUPERSEDED.txt: do not run). Every step above stays; these
lines are added.

- **Any boot, daily DTB included (gates closed):** two new possible lines, at most once each, log
  only (no write follows): `G-OTG closed: VBUS boost found on (CNFG_00 xx, OTG|BOOST xx): left
  unchanged: gate closed` (battery monitor) and `G-SD closed: SD rails found powered at boot
  (L31CTRL(0x68)=0x.. vmmc ..., L2CTRL1(0x4a)=0x.. vqmmc ...): left unchanged: gate closed`. Record
  them and report; nothing else changes on the daily.
- **int15-otg step 1** (Sol R3-S9): with G-OTG open, if dmesg shows `system sleep refused: VBUS boost
  on (not yet ruled out, CNFG_00 unreadable; ...)` or the G-OTG part keeps logging charger read
  errors, the charger is not readable: the boost is treated as on (no suspend, no session). Report
  it and do not continue the G-OTG steps for this boot. **Abort:** `CNFG_00 unreadable, a boost left
  on could not be ruled out: ownership given up` at reboot or remove: unplug everything, power off
  fully, report.
- **int15-sd steps 3, 4 and 6** (Sol R3-S10; deliberate deviation from 4.9, which switched vmmc off
  first; hardware-unverified, see fix round 4): each power-off logs `sd rail update reg=0x4a val=0000 mask=0xc0 ...` (vqmmc off) **before**
  `sd rail update reg=0x68 val=0000 mask=0xc0 0xe8 -> 0x28` (vmmc off); the reverse order is a FAIL.
  Lines that must not appear in a normal run (report them with `rail_regs`): `vmmc: off refused:
  vqmmc not confirmed off`, `vqmmc: on refused: vmmc not confirmed on`, `vqmmc still on: vmmc left
  on, next power off retries`. **Pass criterion in every int15-sd step:** `rail_regs` never shows
  `vmmc off` together with `vqmmc on`.
- **int15-sd step 1b:** unchanged; if vqmmc cannot be switched off, `vmmc: off refused ...` and
  `vmmc: couldn't disable: -ECANCELED` follow and vmmc stays on (expected and safe).

### int15 fix round 4 (Sol R4): additions to the checks above

The `int15-*` packs are now the fix-round-4 packs; the round-3 ones Sol R4 reviewed are kept as
`int15-*-s4` (and `-s3`; SUPERSEDED.txt: do not run). Every step above stays; these lines are added.

- **int15-sd steps 3, 4 and 6** (Sol R4-S11): `card clock stop not confirmed: rails left on, next
  power off retries` must not appear. If it does: record it with the `Timeout sending command` line
  before it; `rail_regs` must show both rails on; re-insert and eject again: that power-off must
  switch both rails off, vqmmc first.
- **The vqmmc-then-vmmc power-off order is hardware-unverified** (Sol R4-S12): it rests on the
  assumption that a powered host I/O rail into an unpowered card may back-power it. DT49 shows only
  LDO31 = vmmc, LDO2 = vqmmc, the internal CMD/DAT/CLK pulls disabled and a separate card-detect GPIO
  without pull; it does not show the external pull-up supplies, a level shifter, power-off
  isolation, or whether any I/O pull is fed from vmmc. This run is the evidence.
- **G-SD promotion criteria (to the daily DTB)**, all from the attended int15-sd run with an
  expendable card:
  1. the self-test PASS and the hw3 line at boot, without a card and with one;
  2. insert and eject (idle) at least 5 times each, every power-off vqmmc first, `rail_regs` never
     vmmc off with vqmmc on;
  3. eject during a large write (step 4), then the card checked offline on a PC: only the damage of
     the interrupted write, and after a reformat a clean check;
  4. suspend/resume with the card mounted, at least 5 cycles, the card still mounted and readable;
  5. **power-off/on cycles** (full shutdown and boot) with the card in, at least 3, then the card
     checked offline on a PC (`fsck.vfat -n` / `fsck.exfat -n` / `chkdsk` without /f): **fsck
     clean**;
  6. no `refused`, `not confirmed`, `card clock stop not confirmed` or I/O error line outside the
     step-4 eject, and no kernel warning or oops.
  Report the logs, `rail_regs` dumps and the fsck output; G-SD reaches the daily DTB only after
  that and a Sol approval.
- **Daily boot:** each closed-gate warning (`G-OTG closed: ... left unchanged: gate closed`,
  `G-SD closed: ... left unchanged: gate closed`) appears at most once per boot.
- **int15-otg, boost status file** (owner S9 policy, fix round 4): with G-OTG armed,
  `cat /sys/bus/i2c/devices/*-0025/otg_boost_state`.
  - New step 1b, nothing attached: `state=off wakeup=0 sleep_refused=0 deep_veto=0 failures=0
    since_s=0 next_retry_ms=0` (`deep_veto=1` is normal while a host-mode device is attached).
  - Step 3, during the session: `state=session wakeup=1 sleep_refused=1 deep_veto=1 failures=0`.
  - Step 5, after the unplug: back to `state=off ... failures=0`.
  - **Abort:** the file shows `unknown`, `found-on`, `off-unconfirmed` or `given-up`, or dmesg shows
    `VBUS boost state unresolved: ...` (at most one such line per minute). Note it and read the file
    once a minute: `failures` grows and `next_retry_ms` stays at or below 60000; the phone stays
    awake (no suspend) by design. If `VBUS boost state resolved after ...` does not appear within
    5 minutes: unplug everything, reboot to the daily DTB, report the lines and the file content.

### int15 fix round 5 (Sol R5): additions to the checks above

The `int15-*` packs are now the fix-round-5 packs; the round-4 ones Sol R5 reviewed are kept as
`int15-*-s5` (and `-s4`; SUPERSEDED.txt: do not run). Every step above stays; these lines are added
for int15-sd (Sol R5-S14/S15: an incomplete SD power-off is latched and retried until the card has
really been power cycled).

- **Lines that must not appear in a normal run** (steps 2-6): `SD power off incomplete: rails kept
  on, card I/O and power up refused until a confirmed power off`, `SD power off retry N failed, next
  in M ms`, `system suspend refused: SD power off pending (retrying)`, `suspending with SD rails on:
  power off still refused`, `card clock stop not confirmed: rails off in the safe order anyway
  (losing power)`.
- **If `SD power off incomplete` appears:** record `rail_regs` (both rails on is expected) and the
  following lines; expect `SD power off completed (retry N): card power cycled, rescanning` once the
  cause clears, then a new card detection (`mmc0: new ...`) and the vold remount. While it is
  pending, card I/O errors are expected and the phone may refuse to suspend for up to 30 s (after
  that the rails are switched off in the safe order and the suspend proceeds). Report all of it; a
  latched power-off is a G-SD promotion blocker until understood.
- **Shutdown during the run:** a `shutdown: pending SD power off ...` line appears only if a power-off
  was pending; `completed` is expected.

### int15 fix round 6 (Sol R6, owner decision): replaces the fix round 5 SD additions

The `int15-*` packs are now the fix-round-6 packs; the round-5 ones Sol R6 reviewed are kept as
`int15-*-s6` (and `-s5`; SUPERSEDED.txt: do not run). **The fix round 5 int15-sd lines above no
longer apply**: the power-off-pending latch was replaced by a simpler design (an unconfirmed card
clock stop now powers the card off anyway, vqmmc then vmmc; a power-up waits for the minimum off
time). The round-5 lines (`SD power off incomplete ...`, `SD power off retry ...`, `system suspend
refused: SD power off pending ...`, `suspending with SD rails on ...`, `shutdown: pending SD power off
...`) and the round-4 line `card clock stop not confirmed: rails left on ...` no longer exist.

- **int15-sd, line to report if it appears** (it must not appear in a normal run):
  `card clock stop not confirmed after a controller reset: powering off anyway, vqmmc then vmmc`.
  Record it with the `Timeout sending command (cmd ...)` line(s) before it. The next lines must be
  the `sd rail update reg=0x4a ... val=0000 mask=0xc0` (vqmmc off) then `reg=0x68 val=0000
  mask=0xc0` (vmmc off) pair; `rail_regs` must then show `vmmc off` and `vqmmc off`; a re-inserted
  card must come up as new (`mmc0: new ...`). This forced power-off rests on the hardware-unverified
  assumption that with vqmmc (LDO2) off the SD pads cannot drive the card; report every occurrence.
- **Also not in a normal run:** `previous power off incomplete: powering off before the power up` and
  `card not power cycled: power up refused` (a rail change was refused). Report them with
  `rail_regs` (both rails on is expected after the second).
- **Pass criterion unchanged:** `rail_regs` never shows `vmmc off` together with `vqmmc on`.
- **G-SD promotion criterion 6** reads: no `refused`, `not confirmed`, `powering off anyway` or I/O
  error line outside the step-4 eject, and no kernel warning or oops.

## int16: chg-49 merged, G-POWEROFF (4.9 power-off) open for testing (2026-11-16)

Kernel `crownlte-integration-16` `f0f2e7700` (Documentation/crownlte/integration-16.md), Image
`45e00ef4`, ramdisk **build-41** (600 s, `romram-adb-audio-pid1` 04d7074) in every pack. The daily
DTB stays int14 r6's. Do not ship the int14 r6 kernel as the daily: it has int15 Sol R7 S19 (CHG set
at unbind/shutdown during an input UV/OV) and no power-off ("power off" halts and the watchdog
reboots about 30 s later). integration-16.md section 0 has the details.

| Pack (PC: `trial-romram-20261104\<name>`) | Gates open (besides G-CHG-RESTART) | Use |
|---|---|---|
| `int16-poweroff` | G-POWEROFF | first: tests P1-P3 below |
| `int16-chg` | G-CHG-CURRENT 5 V parity + G-CHG-CV | chg-49's attended run (`charger-49.md` section 6) on the merged kernel |
| `int16-gates` | int15's four (with self-tests) + G-CHG-CURRENT/CV + G-POWEROFF | last, only after int16-poweroff, int16-chg and the int15 single packs passed |

### G-POWEROFF: read this before a run

- **A G-POWEROFF trial ends with the phone off or in LPM (off-mode) charging, not in Lineage.**
  - `run-trial.sh` restores RECOVERY only after Lineage answers on adb within `RETURN_SECS`
    (default 420 s, counted after the capture). Otherwise it logs `PHONE DID NOT RETURN (hang?)`
    and exits 2, and the trial RECOVERY stays flashed.
  - So run it with `RETURN_SECS=1200` and bring the phone back (below) inside that window, with
    the cable in.
  - If the window passes, boot the phone and restore by hand, as at the end of `run-trial.sh`:
    `bright-recovery.img` to RECOVERY, then check the sha256 is `8763860c...`.
  - **The restore step needs the phone booted into Lineage again.**
- **Trigger: use sysrq, not the power menu.**
  - In the trial, Lineage runs in PID1's container. Android's "Power off" and `reboot -p` only end
    the container, and PID1 then restarts at its deadline into a normal boot. That is not a
    G-POWEROFF result.
  - Trigger the kernel power-off directly: `echo o > /proc/sysrq-trigger` (commands below). If the
    shell refuses (permission or SELinux), stop and report.
- **Getting back:**
  - **Phone off:** press Power. REBOOT_MODE is still the trial's 4, so sboot boots RECOVERY, the
    shim sees a cold start and bounces, and Lineage boots normally. The trial kernel does not run.
  - **LPM charging screen:** long-press Power, and the charger boots Lineage. LPM runs from BOOT,
    i.e. Lineage's 4.9 kernel, not the trial.
  - **Neither off nor LPM** (dark, no LPM screen, serial silent): the CL0 watchdog resets into a
    normal boot within about 30 s. Nothing after 2 min: Power+VolDown for 7 s.
- **Expected kernel lines:**
  - at boot (`adb shell 'su -c "dmesg | grep G-POWEROFF"'`):
    `G-POWEROFF armed: 4.9 power-off (a charger: reset into LPM; none: PS_HOLD)`.
  - at the power-off: `G-POWEROFF: charger: valid input (confirmed after 500 ms)` or
    `... no valid input`, then either `G-POWEROFF: charger connected: reset into LPM (INFORM2 0)`
    or `G-POWEROFF: PS_HOLD low (try 1)`.
  - These lines reach the serial capture only while the cable is in.
  - Any of these is a FAIL; report it with `kmsg-serial.txt`:
    - `G-POWEROFF: ... failed`, or `not permitted`;
    - `PS_HOLD low (try 2)` or later;
    - `power key is not released` when you did not hold it;
    - `charger status unreadable`.

### P1: power off without a cable: fully off, Power boots
1. Run the trial with the cable in as usual (`RETURN_SECS=1200`). Wait for adb, then check the
   `G-POWEROFF armed` line.
2. Arm a delayed power-off and unplug within 30 s:
   `adb shell 'su -c "nohup sh -c \"sleep 30; echo o > /proc/sysrq-trigger\" >/dev/null 2>&1 &"'`
3. **PASS:**
   - the screen goes dark within about 40 s and the phone is off: no LED, no vibration, no logo;
   - it **stays off for 2 min**. If it boots by itself, that is the watchdog after a halt: FAIL.
4. Press Power, about 1 s. The phone boots: Samsung logo, then a short RECOVERY start and the shim
   bounce, then Lineage. PASS.
5. Plug the cable in. `run-trial.sh` restores RECOVERY.
6. In Lineage, keep `reset-reason.txt` (saved by run-trial.sh) and also save
   `adb shell 'su -c "tr \" \" \"\\n\" < /proc/cmdline | grep -E \"pwronsrc|pwroffsrc|rst_stat\""'`.
   For comparison, take the same after a normal Lineage power-off and a Power-key boot.

### P2: power off with the cable in: LPM charging, still charging after 2 min
1. Run the trial on the PC USB port (charging and serial). Wait for adb and the armed line.
2. `adb shell 'su -c "echo o > /proc/sysrq-trigger"'`. adb drops.
3. **PASS:**
   - the serial capture ends with `charger: valid input (confirmed after 500 ms)` and
     `reset into LPM (INFORM2 0)`;
   - the phone resets into the LPM charging screen (lpm.jpg, then the battery animation), not
     into Lineage and not into the trial.
4. **Still charging after more than 2 min** (past the MAX77705 charger watchdog, 80 s).
   Precondition: start P2 with the battery between 20 % and 85 % and the phone at room temperature
   (not warm from a long run), so neither full-charge termination nor the 4.9 temperature policy
   can legitimately stop charging. Two separate verdicts:
   - **LPM operational:** wait 3 min, then press Power once: the LPM screen responds and shows the
     battery animation (this alone does not prove current is flowing);
   - **actively charging:** with a USB meter, current flows at 3 min and still at 10 min; without
     a meter, the percentage has risen after 10 min. If the battery was outside 20-85 % or warm,
     a flat percentage is inconclusive, not a FAIL.
5. Optional 4.9 reference for P3: still in LPM, unplug. The charger UI powers off (4.9 PS_HOLD,
   REBOOT_MODE now 0). Plug back in: LPM charging should start. Note what happens.
6. Long-press Power: Lineage boots. `run-trial.sh` restores RECOVERY.

### P3: a cable plugged into an off phone
- **After P1's 6.12 power-off (trial):** PARAM REBOOT_MODE is still 4. A cable plugged into the off
  phone powers it on into RECOVERY, the shim bounces, and **Lineage boots normally: no LPM**.
  - This is the trial deployment (the trial kernel lives in RECOVERY; sboot's recovery flag
    cancels LPM), not the 6.12 power-off. Expected result: Lineage boots.
  - Run it as P1 with step 4 replaced by plugging the cable in. If LPM appears instead, note it.
- **The 4.9-parity result** (cable into an off phone, LPM charging) needs REBOOT_MODE 0 at the
  power-off. That holds for P2's optional step 5, and for a 6.12 power-off once 6.12 is in BOOT.
- Record both results.

### int16-chg
chg-49's attended run (`charger-49.md` section 6, the chg49-5v pack's checks) unchanged, on the
merged kernel.

New in the merged kernel: an unbind or shutdown leaves CHG cleared unless the last poll
authorized charging (S19).

### int16-gates
Run only after the single packs passed. In one boot:
1. int15-gates' checks (four `int15 selftest: ... PASS` lines; haptic 2-3, LED 2-3, SD 2-3,
   OTG 3+5);
2. the int16-chg checks;
3. P2 last, since it ends the trial.

The gates share the MAX77705 and the charger, so a new failure that the single packs did not show
is reported with the single-pack logs.

## int16-sleepu: unattended sleep test, phone on the PC cable the whole time (2026-11-17)

Owner decision 2026-11-17: no attended sleep session; only the Power-key wake is left for daily use.
This replaces the attended `int14-sleep-rtc-deep-r6` session above. One boot proves:
- (a) s2idle entry and exit;
- (b) a deep sleep longer than 60 s with the CL0 watchdog kept armed (60 s), no watchdog reset,
  resumed in the same boot;
- (c) an S-RTC alarm wakes the phone from s2idle and from deep.

That decides S-RTC for the daily (owner gate).

**Do not run `int16-sleepu`** (recovery `b8be4471`, ramdisk build-47): it ends at Android's first
suspend attempt (the 2026-11-19 run: PID1's timer restarted the phone at 111 s with `reason=5 errno=4`,
an EINTR from the freezer; SLEEP_OK section above).

**Do not run `int16-sleepu-r2`** (recovery `c5b4c98c`, ramdisk build-54) either: it cannot suspend.
On its 2026-11-19 run the timer fix held (`reason=deadline`, `timer_eintr=4`), but all four suspend
attempts (114, 204, 295, 385 s) aborted while freezing user space: `suspend_success=0
suspend_fail=4 last_failed_errno=-16 last_failed_step=freeze`, because the firmware cache's Wi-Fi
requests fell back to a uevent (SLEEP_OK section above).

**Do not run `int16-sleepu-r3`** (recovery `14e90fe0`) any more either: it cannot suspend. On its
2026-11-19 run (04:01-04:09) the firmware fix held (PID1's `firmware_class.path := ... match`, no
fallback in the three suspend windows, freezing completed in 0.011-0.014 s), but all three attempts
failed in device suspend: the UFS read-only guard rejected sd's SYNCHRONIZE CACHE(10)
(`diagnostic rejects SCSI opcode 35` four times, `scsi_bus_suspend returns -5`,
`last_failed_dev=0:0:0:0`, errno -5, step suspend), and each time `PM: Pending Wakeup Sources:
NETLINK` appeared about 10 ms after dwc3's `crownlte system suspend entry` (cable in, gadget
configured).

**Do not run `int16-sleepu-r4`** (recovery `492003cf`) either: Sol 6.2 R1 on r4 found that the
suspend-abort text, which holds wakeup-source names (with the r4 trial names a task's comm), was used as
a format string, and asked for positive UFS evidence.

**Do not run `int16-sleepu-r5`** (recovery `bdc4477d`) either: Sol 6.2 R2 on r5 found that a relayed
user-space uevent could be shown as kernel-generated, and that two trial log sites printed
synchronously in atomic context.

**Do not run `int16-sleepu-r6`** (recovery `a12cdbc2`) either: Sol 6.2 R3 on r6 found that the
synchronous abort summary still flushed the deferred per-source lines with IRQs off.

**Do not run `int16-sleepu-r7`** (recovery `ac2c2295`) any more: its 2026-11-19 run was clean but
cannot suspend. All four attempts aborted about 9 ms after dwc3's `crownlte system suspend entry`:
- the gadget disconnect sent `change@/devices/virtual/android_usb/android0` (`USB_STATE=DISCONNECTED`)
  during the suspend;
- the health HAL (pid 318, `vendor.health-samsung`) took the wakeup:
  `NETLINK-15:android.hardwar:318/588`.

The S-RTC wake alarm was never armed either, as in every earlier sleepu run: `IRQ mask TOP[0x02] <= 0xff
failed (-5, read back 0x07)`.

**Do not run `int16-sleepu-r8`** (recovery `ee221982`) either: Sol 6.2 R1 on r8 asked for the USB
state reporting to track CONFIGURED -> CONNECTED, for trial markers that do not depend on shared log
limits, and for checked wakeup registration; and the daily now keeps 4.9's USB host-session hold.

**Do not run `int16-sleepu-r9`** (recovery `a526d618`) either: Sol 6.2 R2 on r9 found that its USB
verdict could PASS with a whole window lost in a capture gap or with a `yes` line whose entry frame was
lost (S6), and asked for daily fixes in the USB state reporting (S9, S10), the USB host-session hold
(S7, S8, S11; the owner then chose the design below) and the RTC wakeup unwind (S12), and for an RTC
alarm record tied to its suspend (S13).

**Do not run `int16-sleepu-r10`** (recovery `c6c4bc7c`) either: Sol 6.2 R3 on r10 found a
use-after-free in its USB state uevent retry (S14), host-session reads applied after newer host
activity (S15), and a USB verdict that a suspend count, a non-deadline restart or a bare pmsg could
turn into PASS (S16, S17).

**Do not run `int16-sleepu-r11`** (recovery `9dc20013`) either: Sol 6.2 R4 on r11 found that a slow
host whose BC_STATUS still reads a DCD timeout could lose the daily's host-session hold (S22), and
that the USB verdict could still PASS after a returned restart syscall, a restart return seen only in
the pmsg, or deadline markers in the wrong order (S24). Run `int16-sleepu-r12`.

**Pack:** `int16-sleepu-r12` (PC: `trial-romram-20261104\int16-sleepu-r12`, recovery.img `0d8e9b9d`,
68149248 bytes; on gekko `rom-ram/pack-romram-int16-sleepu-r12`). It is `int16-sleepu-r11` with only the
kernel Image replaced (DTB, ramdisk, shim and parent identical; checked by unpacking and by rebuilding
the shim, PROVENANCE.txt):
- kernel `crownlte-integration-16` `f37b69ccd`, Image `e402489f`: r11's kernel plus
  - `ee891de08`: a DCD-timeout BC_STATUS read (0x85) no longer ends a host session whose setups came on
    the same attachment (a slow host, 4.9 TIMEOUT_OPEN with enumeration); a power-only port still
    never holds. The trial still leaves the hold unregistered;
  - `37c1f0754`: the android_usb device is unregistered directly at gadget teardown (no lookup by
    device number);
  - `f37b69ccd`: the PMIC interrupt is quiesced while a new arm number is published, and each RTC alarm
    record says whether it ran after that suspend's noirq phase (`after its noirq suspend`) or
    before it (`before its noirq suspend: ambiguous`).
- r11's kernel (`3606b5f13`):
  - `c589153ca`: the USB state uevent work no longer retries a failed send (the retry could run on a
    freed gadget); the reported state still advances only on a successful send, and the next state
    change sends what is missing; the work is queued only while the device exists, and the teardown
    cancels it;
  - `d79490c37`: the host-session hold's BC_STATUS reads carry a generation, so a read started
    before a host control request never ends the session; a disconnect drops the cached read; a read
    the hold asks for runs at once; an SDP port with a DCD timeout (no data contact, 4.9
    TIMEOUT_OPEN) is not a host session; the MUIC publishes and tears down in order. The trial still
    leaves the hold unregistered;
  - `3606b5f13`: the RTC alarm record takes the arm number at handler entry, and a new arm waits
    for a handler still running (`synchronize_irq()`).
- r10's kernel (`10cc953f2`):
  - `8285a3a40`: the daily's USB host-session hold (wakeup source `max77705-usb-host`, 4.9's
    `dwc3-otg` wakelock) is now taken by real host activity (a control request from the host, with
    VBUS and no charger class in the last BC_STATUS read) and released by the gadget's disconnect or
    by the BC_STATUS poll (unplug, a charger class, 5 failed reads in a row, the poll switched off).
    In this trial `samsung,trial-deep-on-usb-host` still leaves it unregistered, so the phone sleeps
    on the PC cable;
  - `75067e5ae`: the android `configured` flag follows `cdev->config` (SET_CONFIGURATION 0 or a
    failed one is unconfigured); the USB state user space was told follows the last uevent actually
    sent (r10 also retried a failed send; r11 removes that);
  - `10cc953f2`: a failed RTC wakeup init fully disables the RTC alarm; the PMIC arm line is numbered,
    `crownlte trial: PMIC IRQ wake armed for this suspend #N (irq M, gpa0-1)`, and every RTC alarm 0
    interrupt logs `crownlte trial: RTC alarm 0 interrupt after PMIC wake arm #N (wake still
    armed|disarmed, after resume)`, not rate-limited (the window check ties it to its suspend by #N).
- r9's kernel (`1695000d0`):
  - `959724576`: the USB state uevent work also tracks the last reported CONFIGURED state (a
    re-enumeration that stops after GET_DESCRIPTOR now reports CONNECTED); trial line per uevent sent:
    `crownlte trial: android_usb uevent USB_STATE=... sent; during system suspend: yes|no`;
  - `8b6681455`: the first form of the USB host-session hold (BC_STATUS poll only; r10 replaces
    how it is taken). `samsung,trial-deep-on-usb-host` turns it off;
  - `1695000d0`: wakeup registration checked; the PMIC arm trial line (numbered in r10).
- r8's kernel:
  - `7e83376e4`: the android USB state uevent work runs on the freezable workqueue, so a
    disconnect during a suspend is reported after the thaw (as the state is then), not in the
    middle of the suspend;
  - `4b3f5832a`: the S2MPS18 interrupt-mask read-back compares only the bits the chip implements
    (INTSRC_MASK 0x07, INT6M 0x7f, others 0xff); the writes and the ACPM write policy are unchanged;
    the PMIC interrupt (gpa0-1) gets armed and the RTC alarm IRQ wired;
  - `11b34e838`: at its first step the trial plan logs whether the wake alarm RTC is present.
- r7's kernel: `84cdfb40d` (the abort summary deferred on the trial path) and:
  - `076213954`: a uevent's `action@devpath` is shown only when `alloc_uevent_skb()` marked it
    kernel-generated (the privileged uevent relay sends user payloads with portid 0 too);
  - `aa2928092`: the per-source abort lines and the first-read line use `printk_deferred`; the first
    read must have transferred data and reports `<done> of <bufflen> bytes`; the trial static key
    guards the completion path; `%` is filtered from dentry-derived names too.
- r5's kernel changes, still in:
  - `246f3245e`: the abort text is logged with `"%s"`; at an abort the trial diagnostic also prints
    every active wakeup source on its own line (`PM: crownlte trial: pending wakeup source: ...`);
  - `ff8c163fa`: the trial netlink log checks its rate limit first, shows a uevent's `action@devpath`
    only for kernel uevents, reads the interface name from the message itself;
  - `007758178`: trial lines `crownlte: UFS W-LU system suspend ...`, `... system resume ...` and
    `crownlte: UFS first read after system resume ...` for the UFS verdict below.
- r4's kernel changes, still in:
  - `970a82adb`: the UFS read-only guard completes SYNCHRONIZE CACHE(10) 0x35 and (16) 0x91, in exactly
    sd's form (all bytes after the opcode 0, no data), locally with GOOD; they are never sent. Nothing
    else in the guard changed;
  - `0e751c999`: TEST-ONLY diagnostic (CONFIG_CROWNLTE_TRIAL_WAKEUP_NAMES; acts only with the DT
    property below): epoll wakeup sources are named after the task that registered them, and netlink
    deliveries during a suspend's device phases are logged. The NETLINK source is **not** silenced:
    r4 is the run that names it;
- DTB `romram-v23a-int16-sleepu` `09d59e45` (r4's) = r3's `5d2f63d9` plus one TEST-ONLY property,
  `/chosen crownlte,trial-wakeup-names`: the int14 r6 rtc-deep trial (S-RTC open for testing, deep the
  default mem_sleep, G-CHG-RESTART open), the three TEST-ONLY sleep switches and the firmware bootargs
  (integration-16.md sections 9-11);
- ramdisk **build-60** `2ff23fe1` (as r3).

**New since r4, never run on hardware:** with the SYNCHRONIZE CACHE completed, a suspend now goes on to
the UFS device suspend (SSU POWERDOWN, link off, PHY isolation) and, at resume, a full UFS reset and
init (spm_lvl 5, as 4.9). If UFS does not come back, Android's SYSTEM/VENDOR reads fail (it runs from
UFS, read-only): expect a crash or a hang until PID1's deadline restart. Report it (UFS verdict below).

**If the phone hangs (r4-r12):** if `run-trial.sh` stops with `PHONE DID NOT RETURN` and the phone is
still hung (no screen, no adb, no restart), hold **Power + Volume Down** for about 10 s until it
restarts; let it boot Lineage (4.9, BOOT); then restore by hand as at the end of `run-trial.sh`:
`bright-recovery.img` to RECOVERY, and check the RECOVERY sha256 reads
`8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e`. Keep `serial-ready.bin` (and
`first-return-pmsg.bin` if it was read) and report. If it loops into RECOVERY, use Odin with
`bright-recovery.tar`.

**What runs by itself:**
- the PC helper turns the screen off after `sys.boot_completed`, then disconnects adb;
- Android suspends;
- the kernel's trial plan runs **step 1**: s2idle with an S-RTC alarm at 45 s;
- Android suspends again; **step 2**: deep with an S-RTC alarm at 120 s, twice the watchdog's 60 s;
- Android suspends a third time (deep): PID1's deadline alarm at 420 s wakes the phone, and PID1
  restarts it into Lineage.

While the phone sleeps:
- **The USB link drops:** the PC sounds a disconnect, and a connect after each wake. That is
  expected. `romram-capture.ps1` reopens the COM port by itself.
- **Charging stops** about 80 s into the deep sleep (the charger watchdog), and G-CHG-RESTART
  restarts it at the first poll after the wake.

### Exact PC steps
1. Phone in Lineage, on the PC USB port (the usual `adb devices` entry), screen unlocked or locked,
   either is fine.
2. Git Bash (2026-11-19: the harness log is written fresh, and run-trial.sh's exit status is
   appended to it):
   `T=/c/Users/Patrick/tools/trial-romram-20261104/int16-sleepu-r12; RETURN_SECS=600 bash /c/Users/Patrick/tools/run-trial.sh $T 470 /c/Users/Patrick/tools/trial-romram-20261104/romram-capture.ps1 > $T/run.log 2>&1; echo "run-trial exit $?" >> $T/run.log`
   - 470 s of capture covers the 420 s deadline plus the boot.
   - Each attempt is judged only on its own files (Sol sleepu-r2 R1 S1): `romram-capture.ps1`
     appends to `serial-ready.bin`, so `run-trial.sh` (2026-11-19) first moves any earlier
     attempt's `serial-ready.bin`, `first-return-pmsg.bin`, `reset-reason.txt`, `capture.log`,
     `done.flag` and `helper.out` into `attempt-<date-time>/` in the pack dir, and says so in its
     log. Judge only the files at the top of the pack dir, and only if this attempt's own harness
     log (`run.log`, written fresh with `>`) shows startup got past the archiving: it must contain
     the `push` line (Sol sleepu-r2 R2 S1). If archiving fails, `run-trial.sh` exits before any phone
     action and the pack-root files are the old ones: do not judge them. If `run-trial.sh` stops
     with `PHONE DID NOT RETURN`, the pmsg and reset-reason files of that attempt are missing, not
     stale. Run attempts one at a time, never two `run-trial.sh` at once.
   - `RETURN_SECS=600` gives the restarted phone 10 min to come back.
   - **`run-trial.sh` since 2026-11-19 (modem rounds 13-15).** Every RECOVERY write is a
     phone-side journaled operation (`rt-op.sh`, journal `/data/local/tmp/trial-journal`), and the
     reboot request is journaled as pending. RECOVERY is restored only after a confirmed NEW 4.9
     boot, or after a refusal that is definite before the request was sent.
     - (Round 15) Each write is journaled as `dispatched` (and read back) before it is launched;
       `rt-op.sh` runs only under a phone-side lock while that dispatch is open, and a restore
       cancels earlier open dispatches, so a launch that reaches the phone late cannot write
       after a restore.
     - Its preflight also refuses when the phone journal cannot be read, written, synced or read
       back, or shows a dispatch, a write or a reboot still open.
     - It archives `trial-progress.log` and `journal-tail.txt` with the other files.
     - The attempt also needs launch evidence: `done bytes=` above 0, `probeSent=True`, and the
       device's own `ROMRAM container outer_pid=... started` record in this attempt's
       `serial-ready.bin`.
     - (Round 16, 17) The capture is supervised from its launch: past 470 + 15 s,
       `run-trial.sh` logs `capture timed out after <n>s`, requests termination of the capture's
       process tree, waits at most 5 s, and goes on with the RECOVERY steps; that is rc 5.
       - If it logs `capture still running ... (Windows pid <w>; survivors: ...)`, end it with
         `taskkill /PID <w> /F` (round 18: the launcher's own Windows pid from that line; its job
         object ends its children; never a bash pid) before the next attempt: it holds the serial
         port. The evidence of that attempt is the snapshot `serial-ready.at-stop.bin` /
         `capture.at-stop.log`.
       - An optional 4th argument (or `EXPECT_IMG_SHA256`) names the expected `recovery.img`
         sha256; `EXPECT_CAP_SHA256` the capture script's. The script runs from a private,
         read-only copy.
     - (Round 17, 2026-11-20) **On hold until the round-17 rehearsal has passed** (modem
       `REHEARSAL-r17.md`, owner approval).
       - The phone's `rt-op.sh` now also performs the reboot request, and every op is admitted
         under one lock against the current boot.
       - The journal is a new file, `/data/local/tmp/rt-journal2`, created once by
         `restore-after-hang.sh --init-journal` (right after a normal reboot, RECOVERY verified
         normal). A damaged journal fences everything: see the modem RUN-SHEET, "M1: restore
         RECOVERY by hand".
       - rc 4 is now only a definite refusal before the reboot was issued; an unchanged boot id
         is rc 3; a signal is consumed after the restore (129/130/143 once RECOVERY is
         verified).
     - (Round 18, 2026-11-20) **Still on hold until the rehearsal, with its round-18 changes, has
       passed** (modem `REHEARSAL-r17.md`).
       - The phone's lock is a kernel `flock`; refused workers go to `/data/local/tmp/rt-diag.log`,
         not the journal; a write that ends without proof leaves RECOVERY `unresolved` until a
         restore or a verification of the normal image.
       - **One owner on the PC:** `run-trial.sh` and `restore-after-hang.sh` take the PC-side owner
         lock of the phone and refuse (`refused: another tool owns the phone on this PC`) while
         another one holds it.
       - **The capture runs inside a Windows job object** (`capture-launcher.ps1`, pinned by its
         sha256, must be in `C:\Users\Patrick\tools` next to `run-trial.sh`): when the capture
         ends or is stopped, every process it started ends with it.
       - **One final verdict, the LAST line of `run-trial.sh`'s output**: `RECOVERY restored
         (verified 8763860c…)` or `RECOVERY MAY BE ARMED: <why> (...)`. rc 2 and rc 6 are gone:
         every unverified end is rc 3 with the `RECOVERY MAY BE ARMED` line.
     - (Round 18c, 2026-11-21) Still on hold until the rehearsal has run again. One final verdict on
       every path (also a signal while the owner lock is taken); a missing restart command on the
       phone is a definite refusal (rc 4); `run-trial.sh` is called as before.
     - (Round 18b, 2026-11-21) Still on hold until the rehearsal has run again.
       - `run-trial.sh` refuses while Lineage's recovery updater is enabled
         (`persist.vendor.recovery_update`; it rewrites RECOVERY outside every lock); the verdict
         holds "as of the fence".
       - Exit status 3 only when the final verdict cannot verify RECOVERY: a run that ended
         unverified but whose final verdict verified RECOVERY is 1.
       - A second signal always stops `run-trial.sh` at once (exit 3, `RECOVERY MAY BE ARMED`).
     - Exit status (the last line of `run.log`, `run-trial exit <n>`; round 18b):

       | rc | Meaning | RECOVERY |
       |---|---|---|
       | 0 | the trial ran | verified by the final verdict |
       | 1 | refused or failed (before the reboot; round 18b: also a run that ended unverified, e.g. a restore that failed once, when the final verdict then verified RECOVERY) | verified by the final verdict (refusals of the arguments, digests or owner touch nothing and print no verdict) |
       | 3 | only when the final verdict could not verify RECOVERY (`RECOVERY MAY BE ARMED`), whatever happened before: the phone did not return, an unreadable or unchanged boot id after the return (**TRIAL INDETERMINATE**), a reboot op that may have started, a journal that cannot be read or is damaged, a second signal | possibly armed |
       | 4 | the reboot request was refused definitely before the reboot command started (refused by `rt-op.sh`, or not started within the wait and withdrawn under the phone's lock) | verified by the final verdict |
       | 5 | the capture failed, timed out, lost its job object, or shows no launch evidence | verified by the final verdict |
       | 129/130/143 | interrupted (a write or the reboot request in flight is finished first; after the reboot request, the phone's return and the restore too) | verified by the final verdict |
   - **Before interpreting any evidence, and before any retry**, keep from the pack dir:
     - `run.log`, with its final verdict (`RECOVERY restored (verified ...)` / `RECOVERY MAY BE
       ARMED: ...`, the last line before `run-trial exit <n>`) and any `TRIAL ...` lines;
     - `trial-progress.log`, the PC's record of every write and reboot step;
     - `journal-tail.txt`, the phone journal (since round 15 all of it), written when
       `run-trial.sh` ends.
     Judge the evidence only after rc 0, and also after rc 5 (the trial ran, the capture is
     incomplete).
   - **rc 3, a final verdict `RECOVERY MAY BE ARMED`, no final verdict, or no `run-trial exit`
     line:** do not retry. First restore RECOVERY with
     `bash /c/Users/Patrick/tools/restore-after-hang.sh`, after `run-trial.sh` has exited (round
     18: it refuses while another tool owns the phone). It refuses on an open journal entry until
     that entry is reviewed: see the modem RUN-SHEET, "M1: restore RECOVERY by hand". Its own last
     line is its final verdict.
     - `bash /c/Users/Patrick/tools/restore-after-hang.sh --status` shows the journal state and
       RECOVERY's hash, and writes nothing.
     - (Round 18) The capture's child processes end with its job object. A launcher that survived
       its stop is rc 5 (`capture still running ... (Windows pid <w>; survivors: the launcher
       <w>)`): end it with `taskkill /PID <w> /F` before the next try (it holds the serial port).
     - (Round 17b, 18) A `RECOVERY MAY BE ARMED: ... the trial reboot <id> was launched on boot
       <boot> ...` line (exit 3; a second signal stopped `run-trial.sh` after the reboot request):
       follow "Interrupted after the reboot request" in the modem RUN-SHEET ("M1: restore RECOVERY
       by hand", step 5).
     - (Round 15) After `TRIAL INDETERMINATE` the reboot request stays pending on the current
       boot, and there is no override for it any more: only a new boot ends it.
       `bash /c/Users/Patrick/tools/restore-after-hang.sh --reboot-first <id>` (the id is in the
       `RECOVERY STILL ARMED: ... --reboot-first <id>` line) requests a normal reboot to the
       system (round 17: the phone's own `reboot-system` op, which boots BOOT, not the trial
       RECOVERY), waits for a NEW 4.9 boot id, and then restores.
3. As soon as it logs `capture 470s + reboot recovery`, start in a second window (PowerShell):
   `powershell -ExecutionPolicy Bypass -File C:\Users\Patrick\tools\trial-romram-20261104\romram-sleepu.ps1`
   It:
   - waits up to 420 s for adb over NCM, then for `sys.boot_completed=1`, then 5 s;
   - as the **non-root adb shell**, sets `stay_on_while_plugged_in` to 0 if it is on (RAM /data);
   - sends `input keyevent 223` (KEYCODE_SLEEP: screen off, never on), and only if Android is
     still Awake, `input keyevent 26` once;
   - logs `mWakefulness`, the sleep platform status and the wake locks;
   - runs `adb disconnect`.

   It must end with `PASS screen off (mWakefulness=Asleep)` (or `=Dozing`). Its log is
   `trial-romram-20261104\sleepu-<date>.log`.
4. Do not touch the phone or the cable until `run-trial.sh` has exited (the `run-trial exit <n>`
   line in `run.log`), about 8-10 min after step 2. (Round 18) The final verdict `RECOVERY restored
   (verified 8763860c…)` as the last line before it means RECOVERY is normal again.
5. Keep from the trial dir:
   - `serial-ready.bin` (capture);
   - `first-return-pmsg.bin` (the trial's last ~16 KB of console, read back on Lineage);
   - `reset-reason.txt`;
   - `capture.log`;
   - `run.log` (with the `run-trial exit <n>` line), `trial-progress.log` and
     `journal-tail.txt`;
   - the helper log.

If the helper fails (no adb, screen still on): the plan still starts when the screen times out by
itself. Leave the run alone and report the helper log with the result.

### Greps (Git Bash, in the trial dir)
- Identification (serial):
  `grep -a "TRIAL ONLY" serial-ready.bin`
  - the boot lines: `trial-deep-on-usb-host`, `trial-sleep-plan): 2 steps: s2idle 45 s, then deep
    120 s; default mem_sleep deep; wake alarm RTC ...`, `trial-suspend-on-charger`. The plan's boot
    line is printed before the RTC registers, so it says `NOT present yet` even when all is well;
  - (r8) at the first plan step: `trial-sleep-plan): trial plan: wake alarm RTC present (step 1)`.
    `... NOT present (step N): the step alarm cannot wake the system` means the S-RTC is not usable
    (see the PMIC item below): the plan alarm then cannot wake the phone. Report it together with the
    actual attempt lines (`trial plan: step N/2 attempt K: ...`), whatever they say (r7, with no wake
    RTC: s2idle attempts `RETRY: woken-before-the-alarm` with 0 ms suspended, the deep attempt
    `aborted+1`).
  - (r9-r12) `TRIAL ONLY (samsung,trial-deep-on-usb-host): no USB host-session wakeup hold (4.9
    dwc3-otg); the system may sleep with a USB host attached` (from the MUIC), and **no**
    `wakeup source max77705-usb-host held` line: `grep -a "max77705-usb-host" serial-ready.bin`. A
    `held` line means the trial switch did not reach the MUIC and the hold keeps the phone awake
    while the PC is attached (since r10 it would be taken at the PC's first control request): report it
    (the plan then shows no sleep).
- **PMIC interrupt armed (r8, S-RTC):** all of
  `grep -a -E "PMIC IRQ armed on irq|PMIC IRQ not armed|IRQ mask (TOP|PMIC)\[|alarm IRQ NOT wired|wake alarms through the PMIC interrupt|wake enabled for irq [0-9]+ \(gpa0-1\)|PMIC interrupt:" serial-ready.bin`
  - `s2mps18-acpm s2mps18-pmic: PMIC IRQ armed on irq N (gpa0-1, wake-capable): INT2M 0xfb (RTCA0
    only), INTSRC_MASK 0xfe (PMIC source), others 0xff`, and no `IRQ mask ...[...] failed` and no
    `PMIC IRQ not armed`;
  - `s2mps18-acpm-rtc ...: rtc0: read_time + alarm 0 (no set_time), wake alarms through the PMIC
    interrupt (OWNER GATE S-RTC)` (not `alarm IRQ NOT wired`);
  - per suspend window (the window check below): `PMIC wake arm: #N` (r10 trial line `crownlte trial:
    PMIC IRQ wake armed for this suspend #N`, printed by the PMIC's own suspend callback after
    `enable_irq_wake()` worked; N counts the arms since boot; the pinctrl `wake enabled for irq N
    (gpa0-1)` line is only a hint, it drops to debug after 32 records). A window that aborted before
    the device suspend reached the PMIC has no such line;
  - when the alarm wakes a window: `RTC wake: corroborated (arm #N, ...)` from the window check, that
    is, the attempt's plan line says `wake irq N s2mps18-irq` **and** a `crownlte trial: RTC alarm 0
    interrupt after PMIC wake arm #N` record carries that window's arm number (Sol R2 S13: the record
    comes from the PMIC's IRQ thread, which can run after `PM: suspend exit`, so it is tied to its
    suspend by #N, not by where it lands; `wake still armed` means the thread ran before the PMIC's
    resume callback, `disarmed, after resume` after it). r11 (Sol R3 S18): the thread takes the arm
    number and that state when it starts, a new arm waits for a running thread, and the check rejects
    a record that appears after a later arm line. r12 (S23): the record ends with `after its noirq
    suspend` (the handler ran after that suspend's noirq phase: the wake interrupt) or `before its
    noirq suspend: ambiguous` (an interrupt already pending at the arm, or one during the suspend
    entry); only the first corroborates. The rate-limited `PMIC interrupt: ... (RTC alarm 0)` line is
    only a hint now.
  A failure here is a finding (report the lines); the sleep verdict's alarm items then cannot PASS.
- **Per-window markers (r12): USB state uevent during a suspend, PMIC wake arm, RTC alarm (Sol 6.2
  R2 S6, S13; R3 S16-S18; R4 S23, S24).** Run in the trial dir: it reads `serial-ready.bin` and
  `first-return-pmsg.bin`; the window part uses the same deduplicated kernel-frame stream as the UFS
  check.
  ```
  M='crownlte trial: android_usb uevent .*during system suspend: yes'
  SY=$(grep -a -c "$M" serial-ready.bin); PY=$(grep -a -c "$M" first-return-pmsg.bin 2>/dev/null)
  grep -a "$M" serial-ready.bin first-return-pmsg.bin 2>/dev/null | cut -c1-240
  ND=$(grep -a -H -E 'crownlte-diag: sleep_ok evidence: |crownlte-diag: independent timer event=2 reason=' serial-ready.bin first-return-pmsg.bin 2>/dev/null | grep -a -v -E ' reason=deadline([^a-z_-]|$)|event=2 reason=1 ')
  RR=$(grep -a -H -E 'independent timer restart returned|independent restart syscall returned|independent timer event=3 |independent timer child reaped|independent timer child cannot be waited for' serial-ready.bin first-return-pmsg.bin 2>/dev/null)
  printf '%s\n' "$ND" | sed '/^$/d; s/^/NOT THE DEADLINE: /' | cut -c1-240
  printf '%s\n' "$RR" | sed '/^$/d; s/^/RESTART RETURNED: /' | cut -c1-240
  NDN=$(printf '%s' "$ND" | grep -c .); RRN=$(printf '%s' "$RR" | grep -c .)
  grep -a -E '^[0-9]+,[0-9]+,[0-9]+,[^;]*;' serial-ready.bin | sort -t, -k2,2n -u | awk -F, -v sy="${SY:-0}" -v py="${PY:-0}" -v nd="${NDN:-0}" -v rr="${RRN:-0}" '
    function num(p, key,   v) { v = p; if (!sub(".*" key, "", v)) return -1; sub(/[^0-9].*/, "", v); return v == "" ? -1 : v + 0 }
    BEGIN { prev = -1 }
    { seq = $2 + 0; miss = seq - prev - 1; prev = seq; p = substr($0, index($0, ";") + 1) }
    miss > 0 && inw { gap[w] = 1 }
    miss >= 3 && !inw { if (init) { og++; print "GAP of " miss " records outside the windows, before: " substr($0, 1, 160) } else pre++ }
    p ~ /^Run .* as init process/ { init = 1 }
    p ~ /^PM: suspend entry/ { if (inw) unp[w] = 1; w++; inw = 1; lastent = NR; if (!ev) ent++ }
    p ~ /^crownlte trial: android_usb uevent / { marks++; if (p ~ /during system suspend: yes/) { if (inw) yw[w]++; print (inw ? "w" w : "outside every window:") " USB STATE UEVENT DURING SUSPEND: " substr($0, 1, 200) } }
    inw && p ~ /crownlte trial: PMIC IRQ wake armed for this suspend #[0-9]/ { k = num(p, "for this suspend #"); arm[w] = k; armw[k] = w }
    p ~ /crownlte trial: PMIC IRQ wake armed for this suspend #[0-9]/ { k = num(p, "for this suspend #"); if (k > maxarm) maxarm = k }
    p ~ /crownlte trial: RTC alarm 0 interrupt after PMIC wake arm #[0-9]/ { k = num(p, "after PMIC wake arm #"); a = p !~ /after its noirq suspend/; if (k < maxarm) { if (!(k in cross)) cross[k] = maxarm } else if (!(k in how) || (amb[k] && !a)) { if (!(k in how)) recs[++nr] = k; how[k] = p ~ /wake still armed/ ? "still armed" : "after resume"; amb[k] = a } }
    inw && p ~ /trial plan: step [0-9]+\/[0-9]+ attempt [0-9]+:/ { plan[w] = p; s2[w] = (p ~ / wake irq [0-9]+ s2mps18-irq /) }
    !ev && p ~ /^crownlte-diag: sleep_ok evidence 2: / { a = num(p, " suspend_success="); b = num(p, " suspend_fail="); if (a >= 0 && b >= 0) { ev = 1; tot = a + b } }
    p ~ /^crownlte-diag: sleep_ok evidence: .* reason=deadline( |$)/ { dl1 = NR }
    p ~ /^crownlte-diag: diagnostic deadline reached/ { dlr = NR }
    p ~ /^PM: suspend exit/ { if (inw) closed[w] = 1; else { orphan++; print "EXIT WITHOUT AN ENTRY: " substr($0, 1, 160) } inw = 0 }
    END {
      tail = dl1 > lastent && dlr > dl1 && !nd && !rr
      for (i = 1; i <= w; i++) {
        r = ""
        if (gap[i]) r = r "; sequence gap in the window"
        if (unp[i]) r = r "; exit missing before the next entry"
        if (!closed[i] && !unp[i] && !tail) r = r "; exit missing and no deadline restart after its entry"
        u = yw[i] ? "FAIL" : r != "" ? "INCONCLUSIVE (" substr(r, 3) ")" : closed[i] ? "PASS" : "PASS (cut by the deadline restart; serial gap-free from its entry through the restart lines)"
        if (u == "FAIL") nf++; else if (u !~ /^PASS/) ni++
        k = arm[i]
        if (s2[i]) rw = (k && (k in how) && !amb[k]) ? "corroborated (arm #" k ", " how[k] ")" : "INCONCLUSIVE (" (!k ? "no PMIC wake arm line in this window" : (k in how) ? "the RTC alarm record for arm #" k " ran before that suspend reached its noirq phase" : (k in cross) ? "the RTC alarm record for arm #" k " comes after arm #" cross[k] : "no RTC alarm record for arm #" k) ")"
        else rw = plan[i] == "" ? "- (no plan line)" : "- (not an s2mps18-irq wake)"
        printf "window %d: USB state uevent during suspend: %s; PMIC wake arm: %s; RTC alarm record: %s; RTC wake: %s\n", i, u, k ? "#" k : "none", k && (k in how) ? "#" k " " how[k] (amb[k] ? ", ambiguous" : "") : "none", rw
        if (plan[i] != "") print "  " substr(plan[i], 1, 240)
      }
      for (j = 1; j <= nr; j++) if (!(recs[j] in armw)) print "RTC alarm record for arm #" recs[j] " (" how[recs[j]] "): no window shows that arm line"
      for (k in cross) print "RTC alarm record for arm #" k " after arm #" cross[k] ": rejected (crosses a later arm)"
      why = ""
      if (!marks) why = why "; no android_usb marker line in the whole capture"
      if (orphan) why = why "; " orphan " exit line(s) without an entry"
      if (og) why = why "; " og " gap(s) of 3+ records outside the windows after init"
      if (!init && pre) why = why "; no init line and " pre " gap(s) of 3+ records"
      if (w && !tail) why = why "; no deadline restart after the last entry (framed serial: evidence line 1 reason=deadline, then diagnostic deadline reached; neither capture with another reason or a restart return)"
      if (ni) why = why "; " ni " window(s) INCONCLUSIVE"
      if (!w) why = why "; no window"
      printf "diagnostic only: suspend_stats %s, entries before PID1 evidence line 2: %d; yes lines: serial %d, pmsg %d\n", ev ? tot " suspends" : "not printed", ent, sy, py
      printf "USB state uevent verdict: %s (windows %d, android_usb marker lines %d)\n", (sy || py || nf) ? "FAIL" : why != "" ? "INCONCLUSIVE (" substr(why, 3) ")" : "PASS", w, marks + 0
    }'
  ```
  - **USB state uevent verdict.** The trial line `crownlte trial: android_usb uevent USB_STATE=...
    sent; during system suspend: yes|no` (r9) is printed for every USB state uevent sent, not behind
    a shared log limit. `yes` means `pm_suspend_target_state` was set, which the kernel does only
    between `PM: suspend entry` and `PM: suspend exit`.
    - **FAIL** if any `during system suspend: yes` line appears anywhere: in a window, outside every
      window (its entry frame lost), as a logcat copy, or in `first-return-pmsg.bin`. All such lines
      are printed first.
    - **PASS** only with all of:
      - no `yes` line, and at least one marker line (the boot's `USB_STATE=CONFIGURED ... during
        system suspend: no` is expected);
      - every window closed by its own exit, with no sequence gap inside it, and no exit line
        without an entry;
      - no gap of 3 or more records outside the windows after the kernel's `Run /init as init
        process` (3 = entry, `yes` line, exit: the smallest window that could hide a FAIL; before
        init there is no user space and no suspend; with no init line in the capture, every such
        gap counts), whatever the suspend count says (r11, S16; the count from PID1's evidence
        line 2 is printed as a diagnostic only);
      - the deadline restart after the last entry, in the framed serial (kernel frames, not logcat
        copies or the pmsg): evidence line 1 with `reason=deadline`, and after it (r12, S24)
        `crownlte-diag: diagnostic deadline reached`;
      - nothing against it in either capture (r12, S24: `serial-ready.bin` and
        `first-return-pmsg.bin`, any form): no evidence line 1 with another reason and no
        `independent timer event=2` with a reason other than 1 (printed as `NOT THE DEADLINE:
        <file>:<line>`), and no restart return: the timer child's `independent timer restart
        returned`, or PID1's `independent timer event=3` / `independent restart syscall returned`,
        or (Sol R5 S26) PID1's `independent timer child reaped` / `independent timer child cannot be
        waited for`: the child exits only after `reboot()` returned (`init.c:780`, `:872`), so its
        reap proves the restart failed even when the three return records were lost in a gap
        (printed as `RESTART RETURNED: <file>:<line>`). A sleep-error restart is not a PASS here (the
        sleep verdict FAILs it);
      - the last window may be open (cut by the restart) only when that deadline restart follows
        its entry and the framed serial has no gap from its entry through it: PID1 prints those
        lines after the thaw, when `pm_suspend_target_state` is already back to on, and the reboot
        then blocks any further suspend, so nothing after them can say `yes`. `first-return-pmsg.bin`
        alone never proves the tail; it is only searched for `yes` lines, other reasons and restart
        returns.
    - **INCONCLUSIVE** otherwise; the reasons are on the verdict line and the window lines.
  - **RTC wake** per window: `corroborated (arm #N, still armed|after resume)` when the attempt's plan
    line says `wake irq N s2mps18-irq` and an RTC alarm record with that window's arm number exists,
    was logged before any later arm line, and ran after that suspend's noirq phase (r12, S23: `after
    its noirq suspend`; a later such record replaces an ambiguous one). Otherwise, with that plan
    line, `INCONCLUSIVE (...)` with the reason: no record for arm #N, a record that comes after arm
    #M (S18), a record that ran before the noirq phase (S23: `, ambiguous` on the record), or no PMIC
    wake arm line in the window. The step's `wake irq s2mps18-irq` is then not shown to be the RTC
    alarm, and the sleep verdict cannot PASS on that step (Verdicts). `RTC alarm record for arm #N
    ...: no window shows that arm line` (for example `#0`, an alarm before the first suspend) is
    information.
  - **Checked (2026-11-19, this exact command):**
    - `int16-sleepu-r7` -> `INCONCLUSIVE (no android_usb marker line in the whole capture; 1 exit
      line(s) without an entry; 2 gap(s) of 3+ records outside the windows after init)`;
      `int16-sleepu-r3` -> windows 1 and 3 PASS, window 2 `INCONCLUSIVE (sequence gap in the
      window)`, verdict INCONCLUSIVE (no marker lines; the 9-record gap 1785 -> 1795 after init).
      Both end with the deadline restart in order, with no other reason and no restart return in
      either capture;
    - 46 synthetic logs as expected (int16-tools/synth12b.py; each of 22 rule mutants fails at least
      one, int16-tools/wmut12b.py). Sol R5 (S26): both deadline markers and PID1's `independent
      timer child reaped status=0` with the return records lost in a 1-record and in a 2-record gap:
      the check before S26 `PASS`, this one `INCONCLUSIVE` (`RESTART RETURNED`); also the ECHILD
      form only in the pmsg. Earlier cases, replayed with the r11 check and this one:
      - R4 (S24): both deadline markers followed by PID1's `independent timer event=3` and
        `independent restart syscall returned`: r11 `PASS`, r12 `INCONCLUSIVE` with `RESTART
        RETURNED`; the timer child's `restart returned` only in `first-return-pmsg.bin`: r11
        `PASS`, r12 `INCONCLUSIVE`; the two deadline markers reversed: r11 `PASS`, r12
        `INCONCLUSIVE`;
      - R3 traces 1-3 (a gap after an exit with a matching count; a sleep-error restart; an open
        final window with only a watchdog line and a pmsg) and the R2 cases: INCONCLUSIVE (R2 `yes`
        with its entry lost: FAIL) with both checks;
    - also: a sleep-error line 1 only in the pmsg, the deadline evidence only as unframed copies
      (both INCONCLUSIVE); an alarm record only before the noirq phase (RTC wake INCONCLUSIVE) and
      an ambiguous record followed by the wake record (corroborated); and the r11 set (gaps, cut
      windows, restart forms, RTC records, continuation records, unanchored text).
  The RTM_NEWLINK lines for `crownadb0` (carrier lost when the NCM function disconnects) in the netlink
  log are expected and held no wakeup in r7.
- The plan (serial; the summary is also repeated near the end of the pmsg):
  `grep -a "trial plan:" serial-ready.bin; grep -a "trial plan: done" first-return-pmsg.bin | tail -1`
- PID1's deadline cycle (the third sleep: deep, the deadline alarm):
  `grep -a "sleep_ok evidence" first-return-pmsg.bin`
  - line 2's `timer_eintr=` counts interrupted timer waits: usually about one per suspend attempt
    (aborted ones and Android retries add more; a freeze that finds the timer child outside its wait
    adds none, so a low count is not a finding). Information only.
- The build-47 failure must be gone: line 1 reads `reason=deadline` (enough to identify the
  restart cause; the third sleep's own verdict is still line 1's `verdict=`), and
  `grep -a "independent timer event=2" serial-ready.bin first-return-pmsg.bin` shows only
  `reason=1` (the deadline), never `reason=5` (sleep error). PID1 may not get to print that numeric
  event before the restart: if it is absent, `reason=deadline` on line 1 identifies the restart
  cause.
- Mode, watchdog, charger:
  `grep -aE "PM: suspend (entry|exit)|deep request:|kept armed|resume: armed|resume: found WTCON|deep cycle:|CPU_SUSPEND|G-CHG-RESTART|charger wdt kick" serial-ready.bin`
- Reset cause: `cat reset-reason.txt`.
- **UFS verdict (r7, simplified), stated separately from the sleep verdict.** One kernel-frame
  stream (no logcat `L;` copies), deduplicated by sequence number and in sequence order; the filter
  keeps continuation (`c`) records, so it never makes a sequence gap itself. Window boundaries match
  only at the start of the record text (`PM: suspend entry`, `PM: suspend exit`). `PM: suspend exit`
  is printed after the resume callbacks, so the W-LU suspend and resume lines and the UFS re-init lines
  belong inside the window; the first read may come before or after the exit.
  ```
  grep -a -E '^[0-9]+,[0-9]+,[0-9]+,[^;]*;' serial-ready.bin | sort -t, -k2,2n -u | awk -F, '
    function ufs(l) { return l ~ /11120000\.ufs|[ []0:0:0:[0-9]|dev sd[a-z]|\[sd[a-z]\]|\(sd[a-z][0-9]*\)/ && l !~ /by-name\// }
    function bad(l) { return l ~ /fail|FAIL|timeout|rejects|returns -|Sense Key|I\/O error|EXT4-fs error|error -[0-9]|err=-|Error / && l !~ /errors PA=|CAL errors 0/ }
    function restart(p) { return p ~ /^crownlte-diag: (sleep_ok evidence: |independent timer event=2 |diagnostic deadline reached)/ || p ~ /restart: armed for [0-9]+ s and no longer petted/ }
    { seq = $2 + 0; g = (prev && seq != prev + 1); prev = seq; p = substr($0, index($0, ";") + 1) }
    g && inw { gap[w] = 1 }
    g && !inw && pend { gap[pend] = 1 }
    p ~ /^PM: suspend entry/ { pend = 0; w++; inw = 1 }
    inw && p ~ /diagnostic completes SCSI opcode/ { loc[w]++ }
    inw && ufs($0) && bad($0) && !(p ~ /diagnostic rejects SCSI opcode/ && p !~ /opcode (35|91)( |$)/) { fail[w]++; print "w" w " UFS FAILURE: " $0; next }
    inw && ufs($0) && bad($0) { look[w] = look[w] "\nw" w " look (UFS line in the window): " $0 }
    !inw && w && ufs($0) && bad($0) { look[w] = look[w] "\nw" w " look (UFS line after the exit): " $0 }
    inw && p ~ /crownlte: UFS W-LU system suspend/ { sus[w] = (p ~ /suspend done: ret 0, dev pwr mode 3, link state 0/) ? "ok" : (p ~ /skipped/ ? "skip" : "bad"); print "w" w " " $0 }
    inw && p ~ /crownlte: UFS W-LU system resume/ { res[w] = (p ~ /resume done: ret 0, dev pwr mode 1, link state 1/) ? "ok" : (p ~ /skipped/ ? "skip" : "bad"); if (res[w] == "ok") pend = w; print "w" w " " $0 }
    p ~ /crownlte: UFS first read after system resume/ { if (pend) { rd[pend] = 1; print "w" pend " " $0; pend = 0 } }
    w && restart(p) { rst[w] = 1 }
    w && p ~ /^crownlte-diag: independent timer restart returned/ { rst[w] = 0 }
    p ~ /^PM: suspend exit/ { if (inw) closed[w] = 1; inw = 0 }
    END {
      for (i = 1; i <= w; i++) {
        r = ""
        if (!closed[i]) r = r "; exit missing" (i == w ? ", no restart evidence" : "")
        if (gap[i]) r = r "; sequence gap between the entry and the read"
        if (sus[i] == "skip" || res[i] == "skip") r = r "; W-LU runtime-suspended"
        if (sus[i] == "ok" && res[i] == "") r = r "; no W-LU resume line"
        if (res[i] == "ok" && !rd[i]) r = r "; no first-read GOOD before the next entry"
        if (look[i] != "") r = r "; UFS lines to look at (listed above)"
        if (fail[i] || sus[i] == "bad" || res[i] == "bad") v = "FAIL"
        else if (!closed[i] && i == w && rst[i]) v = "ended by the deadline restart (not judged)"
        else if (sus[i] == "" && r == "") v = "not reached (no UFS W-LU suspend in this attempt)"
        else if (sus[i] == "") v ="INCONCLUSIVE (no W-LU suspend line" r ")"
        else if (r != "") v = "INCONCLUSIVE (" substr(r, 3) ")"
        else v = "PASS"
        if (look[i] != "") print substr(look[i], 2)
        printf "UFS window %d: %s (W-LU suspend %s, resume %s, read %s, local SYNC CACHE lines %d)\n", i, v, sus[i] ? sus[i] : "-", res[i] ? res[i] : "-", rd[i] ? "yes" : "no", loc[i] + 0
        if (v == "FAIL") nf++; else if (v == "PASS") np++; else if (v ~ /^INCONCLUSIVE/) ni++
      }
      printf "UFS verdict: %s (windows %d: PASS %d, FAIL %d, INCONCLUSIVE %d)\n", nf ? "FAIL" : (np && !ni ? "PASS" : "INCONCLUSIVE"), w, np + 0, nf + 0, ni + 0
    }'
  ```
  The rules are deliberately simple (Sol 6.2 R3, S16/S17): the check only decides what it saw
  directly; everything else goes to a human.
  - **FAIL** only on a failure seen directly inside a window (entry to exit): a W-LU suspend or resume
    line that says `FAILED` or a wrong state, the sd suspend errors (`scsi_bus_suspend returns -N`,
    `failed to suspend async`, `Synchronize Cache(10) failed`, `Sense Key`), a guard reject of a
    SYNCHRONIZE CACHE (`diagnostic rejects SCSI opcode 35` or `91`), or another UFS host or UFS SCSI
    device error line (`11120000.ufs`, `0:0:0:<n>`, `[sdX]`, `dev sdX`, `(sdX..)`; not the modem's
    `/dev/block/.../by-name/` paths) inside the span. Each such line is printed as `wN UFS FAILURE:`.
  - **PASS** only with `UFS W-LU system suspend done: ret 0, dev pwr mode 3, link state 0` and
    `UFS W-LU system resume done: ret 0, dev pwr mode 1, link state 1` inside the window, the line
    `UFS first read after system resume: ... GOOD` before the next `PM: suspend entry`, no sequence gap
    from the entry to that read, and nothing in the "look" list for that window.
  - **INCONCLUSIVE** for everything else, with the reasons on the window line: no read seen, any gap,
    a missing resume line, a missing exit, and any UFS error line after the exit (until the next entry)
    or a guard reject of another opcode inside the window. Those lines are printed as `wN look (...)`
    for a human to judge; they never decide FAIL. No inference is drawn from errors after the exit.
  - **not reached:** a closed window with no W-LU suspend line, no gap and nothing to look at (the
    attempt stopped before UFS suspended).
  - **The last window** without its exit is `ended by the deadline restart (not judged)` only if a
    restart line follows its entry (`crownlte-diag: sleep_ok evidence: `, `crownlte-diag: independent
    timer event=2 `, `crownlte-diag: diagnostic deadline reached`, or the watchdog's `restart: armed
    for N s and no longer petted`) and no later `crownlte-diag: independent timer restart returned`
    line says the restart did not happen (S18); otherwise it is INCONCLUSIVE. A failure line inside it
    still makes it FAIL.
  - **Overall:** `UFS verdict: FAIL` if any window FAILs; `PASS` if at least one window PASSes and
    none is INCONCLUSIVE; otherwise `INCONCLUSIVE`.
  - `local SYNC CACHE lines` is information only (the guard's counter is global and rate-limited; it
    identifies neither the attempt nor the LUN).
  - **Checked (2026-11-19, this exact command):** `int16-sleepu-r3` -> windows 1-3 `FAIL`,
    `UFS verdict: FAIL`; `int16-sleepu-r2` -> windows 1-3 `not reached`, window 4 `INCONCLUSIVE`
    with the restart-time `diagnostic rejects SCSI opcode 35` and `Synchronize Cache(10) failed` lines
    after its exit listed (sd shutdown at the 422 s restart, before the r4 guard fix), `UFS verdict:
    INCONCLUSIVE`; 18 synthetic logs as expected (PASS; gaps inside the window and between the exit
    and the read; missing read; final exit missing with and without restart evidence, with a gap, and
    with `restart returned`; continuation records; unanchored text; errors after the exit before and
    after the read; a failed resume; a SYNC CACHE reject with the sd suspend error; another guard
    reject in the window; not reached).
  - Report the whole output, the `look` lines included, with the result.
- **Wakeup source names (r4-r12 diagnostic; information for the next step, no verdict):** same frame
  filter (`grep -a -E '^[0-9]+,[0-9]+,[0-9]+,[^;]*;' serial-ready.bin | sort -t, -k2,2n -u | ...`):
  - on: `grep -a "crownlte trial: epoll wakeup sources named"` (one boot line);
  - every abort: `grep -a -E "Pending Wakeup Sources:|Last active Wakeup Source:|Abort:|crownlte trial: pending wakeup source:"`.
    The `Pending Wakeup Sources:` summary is cut at 256 bytes, so with long names it can be
    truncated and hide a source; the `crownlte trial: pending wakeup source: <name> (event_count N
    active_count M)` lines list the active sources (up to 32) in full. They are a snapshot, taken only
    for counter-triggered aborts (when `pm_wakeup_pending()` finds the wakeup counters changed): an
    abort through `pm_abort_suspend` alone (`pm_system_wakeup()`) has no such lines (r7: the summary
    line itself is deferred on the trial path, same text), and a source can
    relax between the abort decision and the scan, so a source may be missing from them and `none
    active (an event was counted)` can appear.
    Names read `<name>[-<netlink protocol>]:<comm>:<tgid>[/<global tgid>]`, e.g.
    `NETLINK-15:healthd:412/1735` (protocol 15 = NETLINK_KOBJECT_UEVENT, uevents; 0 = NETLINK_ROUTE,
    link and address changes), or `eventpoll:<comm>:<tgid>` for an epoll set's own source. The tgid
    is the one the process sees (logcat and Android init use it); `/<n>` is the global one;
  - the netlink deliveries while devices suspend: `grep -a "crownlte trial: netlink during suspend"`.
    Each line has the receiving protocol and portid, the sender portid, the group, and for a uevent
    the kernel marked as its own (`(kernel uevent)`, set in `alloc_uevent_skb()`) its
    `action@devpath`; any other uevent, the relay's user payloads (portid 0 too) included, shows
    `uevent not marked kernel-generated (relay or user space), N bytes`; else
    the nlmsg type (RTM_NEWLINK 16 / RTM_DELLINK 17 also with ifindex, the interface name from the
    message, e.g. `crownadb0`, flags and change). At most 32 lines per 5 s;
  - report all of them with the result. If the sleep steps now PASS, NETLINK did not abort on its own.
- **The firmware fix held (r3, checked again in r4-r12)**, all of (r6: the kernel-frame filter in
  these commands keeps continuation records, `[^;]*;` instead of `-;`, so it makes no gap itself; on
  the r3 log the old filter reported `GAP` in windows 1-3, the new one only in window 2, a real gap,
  sequence 10318 -> 10328):
  - PID1 set the path: `grep -a "firmware_class.path :=" serial-ready.bin` shows
    `firmware_class.path := /vendor/firmware,/proc/<pid>/root/vendor/firmware errno=0; reads
    /vendor/firmware,/proc/<pid>/root/vendor/firmware: match` (the same pid twice);
  - no firmware fallback while Android is suspending (Sol sleepu-r3 R1 S2). Kernel frames only
    (logcat `L;` copies of kernel lines arrive late and out of order), deduplicated by sequence
    number (a USB replug can replay frames); a window runs from each `PM: suspend entry` to its
    `PM: suspend exit`; a sequence gap inside a window makes that window unjudgeable:
    ```
    grep -a -E '^[0-9]+,[0-9]+,[0-9]+,[^;]*;' serial-ready.bin | sort -t, -k2,2n -u | awk -F, '
      { seq = $2 + 0 }
      /PM: suspend entry/ { s = 1; n++; gap = 0 }
      s && prev && seq != prev + 1 { gap = 1 }
      s && /Falling back to sysfs fallback/ { print "FALLBACK in window " n ": " $0 }
      /PM: suspend exit/ { if (s && gap) print "GAP in window " n; if (s) done++; s = 0 }
      { prev = seq }
      END { print "windows " n ", closed " done + 0; if (s) print "window " n " not closed (capture ended)" }'
    ```
    PASS for this item: no `FALLBACK` and no `GAP` line, and `closed` equals `windows`. A `GAP` or
    an unclosed window (other than the last one, cut by the deadline restart) with no `FALLBACK` line
    is INCONCLUSIVE for this item; any `FALLBACK` line is a FAIL (the fix did not hold).
  - no fallback at any time (boot or suspend) for the Wi-Fi or audio (abox) firmware (Sol sleepu-r3 R1 S1: in r2, ueventd
    served four abox files, `APBargeIn_AUDIO_SLSI.bin`, `SoundBoosterParam.bin`,
    `APDV_AUDIO_SLSI.bin`, `APBiBF_AUDIO_SLSI.bin`, from /vendor/firmware). Match the abox device
    prefix and the three Wi-Fi names explicitly:
    `grep -a -E '^[0-9]+,[0-9]+,[0-9]+,[^;]*;' serial-ready.bin | sort -t, -k2,2n -u | grep -a 'Falling back to sysfs fallback for:' | grep -a -c -E 'exynos9810-abox-boot|nvram\.txt_r02b_b2|bcmdhd_sta\.bin_b2|bcmdhd_clm\.blob'`
    prints 0. Before the first suspend, fallbacks for `regulatory.db` and `logstrs.bin` are
    expected (those files do not exist in /vendor/firmware; a failed load does not enter the
    firmware cache), so they are not counted; an awake-time `logstrs.bin` retry after a
    `PM: suspend exit` is outside every window above and is also not a finding.
  - suspends completed: `grep -a "sleep_ok evidence 2" first-return-pmsg.bin` shows
    `suspend_success=` greater than 0, and the plan lines are present
    (`grep -a "trial plan:" serial-ready.bin` as above).
  If any of these fails, the fix did not hold: report these lines with
  `grep -aE "Freezing user space processes|Last active Wakeup Source|PM: suspend entry" serial-ready.bin`
  (the verdicts below then read as they would; `int16-sleepu-r2`'s run had no plan lines and
  `suspend_success=0`).
- **Information only (not a finding):** `read descriptors` and `init: processing action
  (sys.usb.config=adb && sys.usb.ffs.ready=1)` about once a second for the whole boot are Lineage's
  adbd retrying its USB FunctionFS bind every second (`timed out while waiting for FUNCTIONFS_BIND,
  trying again` in logcat): PID1 owns the UDC, so Android's gadget never binds; adb runs over NCM/TCP.
  It raises no uevent and holds no wakeup source; adbd is frozen like any task during a suspend.

### Verdicts
Each attempt prints one line:

`trial plan: step N/2 attempt K: want s2idle|deep S s: s2idle+a slept+b early+c aborted+d refused+e suspended X ms back +Y ms from the alarm (fired F) wake irq I NAME wdt armed|not armed T s: PASS|RETRY|INCONCLUSIVE|FAIL[: reason]`

When the plan is done:

`trial plan: done: verdict=V: step1 s2idle 45s R1[:why], step2 deep 120s R2[:why] (cycles without a platform outcome n)`

**PASS (all of a, b, c)** needs all of:
- the summary `verdict=PASS`:
  - **step 1:** `s2idle+1`, suspended >= 40000 ms, back within -2000..+10000 ms of the alarm, wake
    irq `s2mps18-irq`;
  - **step 2:** `slept+1` (the platform completed deep), suspended >= 115000 ms, back within the
    same window, wake irq `s2mps18-irq`, `wdt armed 60 s`. A sleep longer than the 60 s the
    watchdog was armed for, resumed in the same boot, means no watchdog reset.
- (r10-r12, Sol R2 S13, R3 S18, R4 S23) the window check above shows `RTC wake: corroborated (arm #N,
  ...)` for the PASS attempt of step 1 and of step 2: the S-RTC alarm of that very suspend woke it.
- the serial shows, for step 2:
  - `PM: suspend entry (deep)`, `s3c2410-wdt ...: suspend: kept armed, timeout 60 s`,
    `sleep: deep: CPU_SUSPEND ...`;
  - after the wake, `deep cycle: slept ... N ms` with N >= 115000, then
    `resume: armed, timeout 30 s` (or `resume: found WTCON ...; restarting`, also fine), then
    `PM: suspend exit`;
  - for step 1, `PM: suspend entry (s2idle)` and `PM: suspend exit`.
- line 1 of `sleep_ok evidence` has `verdict=PASS`: the third sleep was deep, the deadline alarm
  woke it, `reason=deadline` (the build-47 criteria in the SLEEP_OK section above, unchanged in
  build-54 and build-60).
  `older=` on line 2 should show the two plan sleeps (`single/s2idle ...`, `single/deep-slept ...`).
The sleep verdict (a, b, c) above does not depend on charging. **Charging has its own verdict**
(Sol sleepu-r2 R2 S3):

**Charging PASS** (Sol sleepu R1 S1: a resumed kick alone is NOT enough), all of:
  - after step 2's `PM: suspend exit`, a successful restart line:
    `G-CHG-RESTART: charger restarted after CHG_DTLS ... restarts=N` or
    `G-CHG-RESTART: CHG set again (...)`;
  - after that restart line, a fresh sample confirming charging: a later
    `healthd: battery ... st=2 ... chg=u` line (st=2 = charging, chg=u = USB);
  - none of the restart-failure lines after step 2:
    `G-CHG-RESTART: charger restart (CHG_DTLS ...) failed`,
    `G-CHG-RESTART: setting CHG again (...) failed`.
  `charger wdt kick: resumed` may appear but proves nothing on its own: it is printed before the
  restart is attempted.
**Charging FAIL** (each is safe, charging just stays off for the boot, but each is a finding; the
sleep verdict is unaffected), any of:
  - a permanent kick fault: `CNFG_06 bits 7:2 changed since probe`, `CNFG_06 bits 7:2 changed by the
    kick`, or `CNFG_06 CHGPROT locked` (would mean the charger watchdog expiry changed CNFG_06);
  - a chg-49 safety stop: `chg-49: no safe charger state could be verified` or
    `chg-49: ... during the recovery: no kick and no CHG-on for the rest of the boot`;
  - a restart failure line from the list above.

**INCONCLUSIVE** (report; no verdict on that item; rerun the same pack):
- **Charging only:** neither Charging PASS nor Charging FAIL: e.g. a successful restart line but
  no later `healthd: battery ... st=2 ... chg=u` sample in the capture (the deadline came first),
  or no restart line and no fault line at all after step 2. Charging is INCONCLUSIVE; the sleep
  verdict stands on its own.
- **Summary `verdict=INCONCLUSIVE`.** The step's reason names the gap:
  - `suspended-time-short`: s2idle did not suspend timekeeping, or the sleep was cut;
  - `wake-irq-not-s2mps18`;
  - `watchdog-not-tested`: the watchdog was not armed in deep, or the sleep was not longer than its
    timeout;
  - `deep-demoted-to-s2idle`: the `deep request: s2idle instead, vetoes ...` line names the veto;
    `usb-host` must not appear;
  - `deep-refused`: the `deep cycle: refused: <check>` line names it, e.g.
    `usb-phy-not-isolated`;
  - `woken-before-the-alarm`: another wake source, three times;
  - `not-run`: the deadline came first.
- **`RTC wake: INCONCLUSIVE (...)`** (r10-r12) on the window of a step's PASS attempt: the summary may
  say PASS, but the alarm wake is not corroborated; the sleep verdict is INCONCLUSIVE.
- **The summary is missing** from the serial capture and the pmsg, with no reset in between:
  Android did not suspend. Report the helper log; its `wake locks held` shows the holder.
- **PID1's `verdict=INCONCLUSIVE:<reason>`**: its own criteria, except with `reason=sleep-error`
  on the same line: that is a FAIL (below), and it overrides the INCONCLUSIVE verdict.

**FAIL** (report at once):
- **A step `FAIL: alarm-did-not-wake`:** the phone slept past its alarm by more than 10 s. The S-RTC
  did not wake it from that mode: S-RTC is not ready for the daily.
- **Watchdog reset in deep (F5, a daily blocker).** The signs:
  - the serial and the pmsg end after `sleep: deep: CPU_SUSPEND ...` of step 2, with no
    `deep cycle: slept` and no `trial plan: done`;
  - no `sleep_ok evidence` lines in `first-return-pmsg.bin`;
  - the phone came back to Lineage about 60-70 s after the deep entry (shim bounce), not at the
    deadline;
  - `reset-reason.txt` shows the watchdog reset.
- **PID1's `reason=sleep-error`** in the evidence (or `independent timer event=2 reason=5`), even
  though line 1 says `verdict=INCONCLUSIVE:not-the-deadline`: the timer still ended the trial early.
  Report with `timer_eintr=`, and the errno from `independent timer event=2 reason=5 errno=N` if it
  was captured (PID1 may not print it before the restart; then the errno is unknown). The fix did
  not hold, or the wrong pack ran: check `recovery.img` is `0d8e9b9d`.
- **Any other reset or hang:** the phone back before the deadline without the PID1 evidence lines,
  or not back at all within `RETURN_SECS`: follow **If the phone hangs (r4-r12)** above (Power +
  Volume Down if it is still hung, boot Lineage, restore RECOVERY by hand and verify `8763860c`).

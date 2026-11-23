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

## modem: M0 (unattended) and M1 (2026-11-17; M0 r2, r5, r6, r7, r8 ran 2026-11-19; round 8 packs)

**M0 r8 hardware run, 2026-11-19 06:25-06:38 (`modem-m0-r8`, recovery `d8aca0f2`): warm PASS** on
every line of the M0 verdict below, all of them in the serial kmsg stream (modem-1.md "M0 r8
hardware run and round 9"). NV guard `passes (valid)`. No F1 this time (no overflow, no abort, no
zygote exit), although the storm was the largest yet (53,079 + 49,377 failed ALLOW_DATA replies on
`[PHONE0]` + `[PHONE1]`). The serial kmsg stream lost about 1,700 records between 495 s and 546 s
(after `modem-check[late]` at 364 s): recorded; the `alive` heartbeat continued to 573.0 s and the
teardown came at 577.2 s, so no fatal failure hides there (an unobserved interval for non-fatal
oopses). **This run qualifies M1** (the r8 packs stay current: round 9 changed only rules).

**Round 17b (Sol R11 and R11c, both partial, on round 17; and rehearsal A2), 2026-11-20: a
fenced verification, the return path after a signal, a reboot that may happen once its command
started, the capture's whole Windows process tree, and a lock that is tried again; no rebuild, no
repack.** The r8 packs and the `modem-m0-r8` qualification are unchanged. Sleep trials and M1 stay
on hold (the rehearsal, `REHEARSAL-r17.md`, must pass first).
- **R11 #1: every RECOVERY verification is fenced.**
  - Before, a verification could pass while a competing flash was dispatched or in flight, and
    that flash landed right after. Reproduced in the mocks: `restore-after-hang.sh` said `RECOVERY
    already the normal image`, the wrapper said `RECOVERY not armed`, and a trial rebooted into
    the competing image.
  - Now the phone's `rt-op.sh verify` reads RECOVERY under the same lock as every write, and only
    when the journal shows nothing dispatched or open.
  - The PC's own read-back sits between two such checks, and both must see the same journal
    generation (no op dispatched, started or ended in between).
  - This applies to the final check, every `done`, the preflights, the wrapper and
    `restore-after-hang.sh --status`.
  - A `done` that is then not verified is a definite failure (rc 1 for the flash): RECOVERY is
    restored and verified, and nothing reboots.
- **R11 #2: a signal after the reboot request.**
  - Before, a TERM while the reboot was pending ended the run, and the phone came back from the
    trial with the trial image still in RECOVERY.
  - Now the first signal after the reboot op was launched does not end the run: the capture is
    stopped, the phone is followed through its reboot and return, and RECOVERY is restored and
    verified. The exit status is then 129/130/143; 2, 3 and 6 keep their meaning.
  - A second signal (during the reboot step or after it) stops at once. Nothing is written under a
    reboot that is still pending. Unless RECOVERY is verified, the exit status is 3 with the line
    `RECOVERY MAY BE ARMED: ... 'Interrupted after the reboot request' ...`; follow that step under
    "M1: restore RECOVERY by hand".
- **R11c (e): a reboot command that started may have queued the reboot.**
  - Before, a reboot command that queued the reboot and then failed or was killed closed the
    request (`failed reboot-cmd`), and a restore was written while the reboot could still come.
  - Now, once `requested` is journaled and the command has started, only a confirmed new boot
    closes the request, whatever the command's exit status. A non-zero status is only noted
    (`rejected reboot-recovery <pid> reboot-cmd`). The journal reader treats a `failed` after
    `requested` as damage.
  - `run-trial.sh`: such a run is TRIAL INDETERMINATE, rc 3 (no longer rc 4), with
    `restore-after-hang.sh --reboot-first <id>`. rc 4 is now only a refusal before the reboot
    command started.
  - If `--reboot-first` then also ends `no new boot within 15 min` and the journal shows the
    `reboot-cmd` note: reboot the phone normally by hand (`$A -s <SERIAL> reboot`: it
    boots BOOT), or ask the owner to force-restart it, then run `restore-after-hang.sh`.
- **R11c (f): the capture's whole Windows process tree.**
  - Before, a capture whose native (non-MSYS) child was still running when it exited counted as
    a success.
  - Now the supervisor follows the capture's Windows process tree by Windows pid (Win32_Process
    ParentProcessId, each child no older than its parent), snapshotted while it runs and again at
    its end. Members still running are terminated by their Windows pids and reported.
  - The capture is then a failure (rc 5), and so is a tree that cannot be checked (no Windows
    pid, or a failed process query).
  - Before the next attempt, end any survivor by its Windows pid (`taskkill /PID <pid> /F`).
  - The supervisor log has a `tree clear | tree <pids> | tree unknown` line.
- **Durability on `/data` (`fsync_mode=nobarrier`).** Checked in the 4.9 source (modem-1.md,
  round 17b).
  - RECOVERY: `dd conv=fsync` on the block device flushes the device cache, whatever the /data
    mount options; a failed flush is `failed dd`.
  - The journal: `sync` writes an f2fs checkpoint with a cache flush; `fsync_mode=nobarrier`
    only weakens fsync(), which the journal does not use.
  - A power cut that still loses or tears journal lines only fails closed: every verdict reads
    RECOVERY itself (tested by cutting a trial's journal at every line).
- **Rehearsal A2: liveness.**
  - An op that finds the lock busy now tries again once a second for 10 s before `busy`.
  - The PC sees a refused worker (`rejected ... busy`) through the phone's `state` at once, not
    after its 240 s op wait. A restore is dispatched again with a new nonce. A flash fails
    clearly (rc 1, `flash failed on the phone: rejected-busy`, RECOVERY restored). A reboot is a
    definite refusal (rc 4).
  - On the phone, the newer of two racing restores sometimes gave up while the older one held the
    lock only to refuse itself (6 of 10 rounds), so nothing ran.

**Round 17 (Sol 6.2 R10c on rounds 14-16, CHANGES: hold sleep and M1), 2026-11-20: one
device-side authority; no rebuild, no repack.** The r8 packs and the `modem-m0-r8` qualification are
unchanged. **Sleep trials and M1 stay on hold until the rehearsal in `REHEARSAL-r17.md` has passed
(owner approval).**
- **The design (the owner's).** The phone's `rt-op.sh` performs every RECOVERY write AND every
  reboot request (ops `flash`, `restore`, `reboot-recovery`, `reboot-system`).
  - Each op is dispatched by the PC with a fresh nonce, journaled before its launch.
  - It is admitted under one device lock against the boot the PC authorized, read inside the
    lock.
  - A busy or duplicate worker is journaled as `rejected` and never closes an op (S72).
  - A requested reboot blocks every write until a different boot is confirmed (S73).
- **Strict journal.**
  - It lives in a new file, `/data/local/tmp/rt-journal2`, with an init marker. One validator, in
    `rt-op.sh`, serves every reader; the PC no longer parses the journal.
  - Any malformed line, unknown verb, same-boot confirm, boot going back, unterminated last line,
    or missing journal after init is `damaged`: everything is fenced (S74).
  - A missing journal is never recreated: `restore-after-hang.sh --init-journal` is the explicit
    first step.
- **Durable results (S75).**
  - `done` is written only after dd, sync and a matching read-back, and its own append is
    verified.
  - The PC accepts a `done` only when its own read-back of RECOVERY matches. A hash counts only
    from an adb call that succeeded and an exact 64-hex answer.
  - The messages show only verified hashes.
- **The bytes written (S79).**
  - `rt-op.sh` copies the staged image into the root-only `/data/local/tmp/rt-priv/<nonce>/`,
    hashes that copy, and writes from it.
  - `run-trial.sh` executes a private, read-only copy of the capture script.
  - The wrapper passes the image digest and the pinned capture digest.
- **The capture supervisor (S76, S77).**
  - It launches and owns the capture from its start; the deadline holds whatever the main flow
    is doing.
  - `09` is nine seconds.
  - At the deadline, `taskkill /T /F` receives only the capture's Windows pid, never a bash pid.
    Every process of the tree is checked, and survivors are reported by Windows pid.
  - A survivor's output is judged only from the snapshot taken at the stop
    (`*.at-stop.*`).
- **Exit status (S78).**
  - A signal deferred over the restore is consumed after it: 129/130/143 once RECOVERY is
    verified.
  - The wrapper's exit status follows its final verification. After a trial it is 3 whenever its
    RESULT says RECOVERY may still be armed; `run-trial.sh`'s own status is logged as
    `run-trial.sh rc=<n>`.
  - rc 4 is only a definite refusal before a reboot could occur. The device's `launched`
    diagnostic is unconfirmed. If the boot id does not change by the deadline, the trial is
    indeterminate (rc 3) and ends with the fenced verification;
    rc 1 before the preflight's RECOVERY check verified nothing about RECOVERY.
- **S80.**
  - The dumps helper escalates TERM to KILL and cleans up its whole process tree, within bounds.
  - The wrapper waits for `run-trial.sh` at most 15 min after a signal, and never verifies beside
    a `run-trial.sh` that is still running.

**Round 16, 2026-11-20: a capture supervisor and the expected image digest in `run-trial.sh`
(capture-loss investigation 16.2 and the S34 follow-up); no rebuild, no repack.** The r8 packs and
the `modem-m0-r8` qualification are unchanged.
- **The capture supervisor.** `run-trial.sh` never waits for the capture past capture-seconds
  + 15 s from its start. At that deadline it logs `capture timed out after <n>s`, requests the
  termination of the capture's process tree (`taskkill /T /F`, and TERM), waits at most 5 s
  more, and goes on either way: `capture exited after the termination request`, or `capture
  still running 5s after the termination request (pid <n>): left alone`. A timed-out capture is
  a capture failure (rc 5, `TRIAL FAILED: capture timed out after ...`). The journal, the reboot
  request, the return wait and the RECOVERY restore run exactly as after a normal capture.
- **The expected image digest.** An optional 4th argument, or `EXPECT_IMG_SHA256`, gives the
  expected sha256 of `<trial-dir>/recovery.img`; anything else is refused before the phone is
  touched. The copy staged on the phone must have that digest, and it is what is flashed.
  `EXPECT_CAP_SHA256` (optional) does the same for the capture script, checked again right
  before the flash. Without them nothing changes; `modem-m1-run.sh` passes neither (it pins the
  capture itself).
- **A capture left running** (R17: the log names its Windows pid and the Windows pids of the
  survivors; never use the bash pid it may also show) holds the serial port: before any further attempt, end it
  (`taskkill /PID <its Windows pid> /T /F`, or Task Manager) and confirm the port is free.
- The rc numbers, their precedence and every log line the run sheets use are unchanged.

**Round 15 (Sol 6.2 R10 of round 14), 2026-11-19: two release blockers closed in the RECOVERY
journal; no rebuild, no repack.** The r8 packs and the `modem-m0-r8` qualification are unchanged.
- **B1, a dispatch that has not written its start line yet.** A flash whose launch reached the
  phone late was invisible to the journal: a restorer saw RECOVERY normal and the journal clear,
  reported rc 0, and the late flash landed afterwards. Now:
  - the PC journals `<id> <op> dispatched <boot>` and reads it back BEFORE it launches `rt-op.sh`;
    an open dispatch counts as open everywhere;
  - `rt-op.sh` runs under a phone-side lock (`mkdir /data/local/tmp/rt-lock.<boot_id>`, holding
    its pid; a stale lock only through the pid/process-group test on the same boot; the boot id
    in the name makes an earlier boot's lock irrelevant). It writes only while its own dispatch
    is open, stamped with this boot, and the newest;
  - a restore, holding the lock, cancels every earlier open dispatch
    (`<id> <op> cancelled <restore id>`), so a late launch refuses without writing;
  - a restorer returns 0 only when the journal shows nothing open (no dispatch, no write, no
    pending reboot) and RECOVERY, read after that, is `8763860c…`. An open dispatch is never
    "nothing to do": a restore is written to cancel it.
- **B2, no same-boot override of a pending reboot.** `--accept-unfinished` no longer closes a
  `reboot pending`/`indeterminate` of the current boot. Only a new boot ends it:
  `restore-after-hang.sh --reboot-first <id>` requests a normal reboot to the system (`adb reboot`
  boots BOOT, so a trial image still in RECOVERY is not started by it), waits for a NEW 4.9 boot
  id, and then restores.
- **Journal failures.** Every append, on the PC and on the phone, is synced and read back. The
  whole journal is read (round 14 read the last 80 lines, and an unreadable journal could read as
  empty). `rt-op.sh` stops with `failed journal` before touching RECOVERY; the PC reports
  `RECOVERY STILL ARMED` (rc 3), never 0. A liveness check without an answer counts as running.
- `restore-after-hang.sh --status` reads the journal state and RECOVERY's hash; it writes nothing.
- **Exit codes:** the numbers and their precedence are unchanged. rc 1 now also covers a flash
  that did not start within the wait (the exit restore cancels it); rc 3 also covers a journal
  that cannot be read or written.

**Round 14 (Sol 6.2 R9 of round 13), 2026-11-19: phone-side journaled RECOVERY writes (the owner's
design); no rebuild, no repack.** The r8 packs and the `modem-m0-r8` qualification are unchanged.
- **The design.** Every RECOVERY write is ONE phone-side operation, `rt-op.sh`, started detached
  with `setsid`. It appends `start`, then `done <hash>` or `failed <reason>`, to
  `/data/local/tmp/trial-journal`, with a `sync` after each line. `run-trial.sh`,
  `modem-m1-run.sh` and `restore-after-hang.sh` all use it through one library, `rt-journal.sh`.
- **The rules:**
  - no adb client's exit status is trusted for a write;
  - no write is dispatched while the journal shows a write running, an unfinished write from
    another boot, or a reboot pending on the current boot;
  - the reboot request is journaled as pending, and RECOVERY is restored only after a confirmed
    NEW 4.9 boot or a definite refusal before dispatch. A reboot that may have been accepted
    while the old boot is still there is INDETERMINATE: nothing is restored (rc 3);
  - transport states are parsed exactly; HUP/INT/TERM are deferred over a write and the reboot;
  - every adb call is bounded (`timeout -k`), the wrapper's too;
  - a missing or unwritable journal refuses before arming.
- **Also:**
  - S66: the owner's go-ahead comes only after window 1 has exited, and the journal state
    carries into the manual recovery (`restore-after-hang.sh` refuses, `--accept-unfinished`
    after review);
  - S68: ROM-RAM captures need the device's `ROMRAM container outer_pid=... started` record; the
    precedence is rc 4, then 6, then 5;
  - S70: every `cache_dropped` increase that could overlap C20-L's interval makes it
    INCONCLUSIVE unless independently bounded outside it;
  - S71: the dump cleanup lets an in-flight connect settle.

**Round 13 (Sol 6.2 R8 of round 12), 2026-11-19: the RECOVERY handoff fenced; run-trial.sh and
restore-after-hang.sh tested; no rebuild, no repack.** The r8 packs (`modem-m0-r8` `d8aca0f2`,
`modem-m1-r8` `e1929131`; kernel `bcc34d087`, Image `57b67241`; ramdisks build-70/71) are unchanged
and stay valid, and the `modem-m0-r8` run still qualifies M1. The owner handed over `run-trial.sh`
and `restore-after-hang.sh`; both are now in rom-ram `modem-m0m1` with a mocked test
(`run-trial-test.sh`, run on the PC) and installed on the PC with dated backups.
- **S53:**
  - `run-trial.sh` defers INT/TERM while its flash write, the reboot request or a restore write is
    in flight, and logs every such step in `trial-progress.log`; a write that times out is
    `-uncertain`, and nothing is written over it;
  - the wrapper does not read RECOVERY when that log ends in flight or uncertain, and reports it
    possibly armed;
  - the owner acts on the phone only after the agent's go-ahead.
- **S54:** the extra-transition FAIL rule now covers (T_on, T_td] only, like C16. Crash lines fail
  from T_launch on, during boot too.
- **S55:**
  - two valid 4.9 boot ids that differ, else rc 4; an unreadable boot id after the return is
    rc 6 (INDETERMINATE); an unreadable one before arming is a refusal;
  - launch evidence in `capture.log` (`done bytes=` above 0, `probeSent=True` when reported),
    else rc 5; the wrapper also requires `PROBE + ROMRAM-START sent`.
- **S56:** a refused or no-op reboot is detected within 60 s (the same 4.9 boot still there): the
  capture is stopped, and RECOVERY is restored and verified at once, rc 4.
- **S57:** elapsed-time deadlines and time-bounded adb calls in `run-trial.sh` and
  `restore-after-hang.sh`.
- **S58:** an unexplained `cache_dropped` increase that could hide logcat loss in C20-L's window
  makes C20-L INCONCLUSIVE (recorded as unresolved). The 2.0 s tail allowance stays.
- **S59:** the owner section has the Download-mode key sequence, Odin's ID:COM check, the verified
  AP only, and Auto Reboot, Re-Partition and Nand Erase unticked.
- **S60-S62:** `modem-m1-dumps.sh` uses an integer rate threshold, one logged endpoint cleanup,
  and `-t <transport_id>` for identity and `adb root`.

**Round 12 (Sol 6.2 R7 of round 11), 2026-11-19: the agent runs M1, the owner watches the phone;
no rebuild, no repack.** The r8 packs (`modem-m0-r8` `d8aca0f2`, `modem-m1-r8` `e1929131`; kernel
`bcc34d087`, Image `57b67241`; ramdisks build-70/71) are unchanged and stay valid, and the
`modem-m0-r8` run still qualifies M1.
- **Owner decision:** in the attended M1 the owner types no commands. The agent runs window 1
  (wrapper) and window 2 (dumps) ("M1: agent steps"). The owner watches the phone and handles a
  hang ("M1: owner, if the phone hangs": a bounded wait, the force restart, Download mode and Odin
  with `rollback/bright-recovery.tar`) (S44).
- **Owner changes to PC scripts** (not edited here, reflected in this sheet):
  - `run-trial.sh` exits 4 when the trial did not run (the reboot request failed, or the 4.9 boot
    id did not change) and 5 when the capture failed. Both come after RECOVERY is restored and
    verified; only 0 means the trial ran.
  - `restore-after-hang.sh` always names `<SERIAL>`, waits at most 15 min, checks the
    partition hash first and the source hash right before its single write.
- **PC side changed in this round** (none of these files is in the pack's `SHA256SUMS`):
  - `modem-m1-run.sh` accepts only the M0-tested capture (path and sha256 `ca9eeb86`; no third
    argument) and reports rc 4/5 as M1 not run or failed (S49);
  - `modem-m1-dumps.sh` uses the rate rules of S48 and handles INT/TERM (S50);
  - `romram-adb.ps1` bounds each adb call (S50).
- **This sheet:** the checklist is corrected for a healthy run (S45-S48):
  - C1 uses the literal M1 lines; C2 holds the three barrier records only; C16 exempts the ONLINE
    transition; C21 is anchored to PID1's timer;
  - each item has start and end markers, and a verified dump may extend kernel coverage;
  - C22 is bracketed by the teardown and `reboot: Restarting system`;
  - **C20's logcat tail after the last forwarded frame is not observable with build-71.** Owner
    decision (R12): that tail is a recorded, bounded limitation, and C20-L PASSes when the tail is
    2.0 s or less (see the note under the checklist).
  - Window 2 starts at the capture/reboot line, and no restorer runs while window 1 runs (S50,
    S51).

**Round 11 (Sol 6.2 R6 of round 10), 2026-11-19: M1 procedure and checklist; no rebuild, no
repack.** The r8 packs (`modem-m0-r8` `d8aca0f2`, `modem-m1-r8` `e1929131`; kernel `bcc34d087`,
Image `57b67241`; ramdisks build-70/71) are unchanged and stay valid, and the `modem-m0-r8` run
still qualifies M1. Changed on the PC side only:
- the M1 wrapper `modem-m1-run.sh`, which is not in the pack's `SHA256SUMS`. Its capture now
  sends READY, PROBE and START and runs 720 s (S37). Its adb calls are pinned to the 4.9 phone.
- `modem-m1-dumps.sh`: it connects without root, checks the M1 DTB model, the 6.12 kernel and the
  boot id before `adb root` and inside every remote command, counts usable samples and the mailbox
  interrupt rate, and has separate discovery and collection budgets (S42, S43).
This sheet:
- one authoritative M1 checklist (C1-C23) with the evidence source and interval of every item,
  including the xmit_bin stages, the timing bounds, cbd's `NV validation done`, two usable
  samples, the scheduled teardown and the ordered same-boot CP stop. The decision order is
  confirmed failure, then observed unmet requirement, then insufficient evidence, then PASS (S41);
- NV coverage from the first cbd/rild record through the teardown (S38);
- capture-loss rules bracketing both ends against independent markers, with `cache_dropped` as a
  lead only (S40);
- the restore-by-hand commands pinned to the 4.9 phone's serial.
The owner fixed S39 in `run-trial.sh` and `restore-after-hang.sh`.

**Round 10 (Sol 6.2 R5 of round 9), 2026-11-19: the M1 verdict simplified; rules and a PC
script only, no rebuild, no repack.** The r8 packs (`modem-m0-r8` `d8aca0f2`, `modem-m1-r8`
`e1929131`; kernel `bcc34d087`, Image `57b67241`; ramdisks build-70/71) are unchanged and stay
valid, and the `modem-m0-r8` run above still qualifies M1. M1 PASS/FAIL is now decided only by
what the kernel and the vehicle prove (gates and NV barrier, CP boot to ONLINE, stability through
the teardown, the NV watch with a scan of all evidence including the recovered kernel records
(S36), the CP stop lines, NV guard/reference not FAIL); telephony is recorded for a human review
("M1: recorded observations": radio availability per phone, the populated slot from positive SIM
evidence (S31), the ALLOW_DATA storm with the success-reply pattern fixed (S32) and wrapping
serials paired in time order (S35), framework restarts) and can only turn a PASS into "PASS with
findings". The automated telephony decision table is gone. Capture loss makes only the affected
check INCONCLUSIVE unless the kmsg dumps cover it (S33). The kmsg dumps and samples now run
through `modem-m1-dumps.sh`, pinned to the trial's NCM adb endpoint (S34; "M1: how to run" step 4).

**Round 9 (Sol 6.2 R4 of round 8), 2026-11-19: rules only, no rebuild, no repack.** The r8 packs,
kernel `bcc34d087` (Image `57b67241`) and ramdisks build-70/71 are unchanged and stay valid. This
sheet: the real Android 16 RILJ patterns, verified on the M0 r7/r8 captures (S25); per-slot rules
with the populated slot found from M1's own lines and a defined empty-slot storm (S26); evidence
usability, restart attribution and F1 timing (S27); the uptime/wall-clock conversion through the
mirrored `alive` heartbeat, capture-loss handling and periodic kmsg dumps in M1 (S28); the scan of
the tail after the last NV poll (S29). S30 (the exemption's K-line parse) is resolved without a
ramdisk change: modem-1.md "M0 r8 hardware run and round 9".

**M0 r7 hardware run, 2026-11-19 05:35-05:47 (`modem-m0-r7`, recovery `eccba0fd`): warm PASS** on
every line of the M0 verdict below (modem-1.md "M0 r7 hardware run and fix round 8"). Four kmsg
lines (`... CP memory map table found (warm)`, `CP_STAT = 0x00000001`, `mailbox writes refused so
far: 0`, `--- G-CP closed, read-only discovery (M0)`) were missing from the serial kmsg stream and
are in the logcat kernel buffer (any capture counts). F1 happened again, later: the weak global
table overflowed at 10:44:55.4 (about 2.7 s before the 577.2 s teardown), on 86,624 failed
`ALLOW_DATA` replies; crash_dump was still running at the teardown, so no zygote exit and no second
start of the checks followed. A recorded finding under the F1 rule; the verdict is PASS. The kernel
changed in round 8 (S24), so this PASS does not qualify M1 (below).

**Round 8 (Sol 6.2 R3 of round 7), 2026-11-19:** kernel `crownlte-modem-1` `bcc34d087` (Image
`57b67241`, DTBs unchanged): DL zero-copy rings need at least 2 slots (S24). Ramdisks build-70 (m0)
and build-71 (m1) from rom-ram `modem-m0m1` `fd71519`: the M1 NV watch polls until the teardown and
logs every poll (S22); the live-calibration exemption needs every K use of the file to target its
own slot (S23). This sheet: one qualification rule for M1 (S19), the precedence between failure and
framework-restart rules (S20), and timestamped telephony evidence for M1 (S21). Packs
`modem-m0-r8` (recovery `d8aca0f2`) and `modem-m1-r8` (recovery `e1929131`); r7 superseded.
**M1 now needs a warm PASS of `modem-m0-r8` with the NV guard passing**, and Sol's approval of
round 8.

**M0 r6 hardware run, 2026-11-19 04:37-04:48 (`modem-m0-r6`, recovery `3b432419`): warm PASS** on
every line of the r6 M0 verdict (modem-1.md "M0 r6 hardware run and fix round 7"). Two of the
discovery lines (`... CP memory map table found (warm)`, `CP_STAT = 0x00000001`) were missing from
the serial kmsg stream (kmsg seq 740-742 lost) and are taken from the logcat kernel buffer (any
capture counts). One framework finding, F1 below: system_server aborted at about 555 s (after
`modem-check[late]` at 332 s) and the boot-time checks and the probe started a second time at
572-574 s.

**F1, system_server JNI weak global reference table overflow (M0 only, known signature).** In M0
the CP is never powered, so rild reports the radio unavailable (`radioStateChanged: 2` for both
`[PHONE0]` and `[PHONE1]`) and telephony's
PhoneSwitcher retries `ALLOW_DATA` without pause: every reply is `RADIO_NOT_AVAILABLE` (r5 82,574,
r6 97,808 failures, 7,000-47,000 RIL lines a minute). Each RIL request acquires a wakelock;
Android 16's PowerManagerService adds a binder frozen-state callback per acquisition
(`acquireWakeLockInternal` -> `addFrozenStateChangeCallback`, one JNI weak global each). In r6 the
51,200-entry table overflowed: `F system_server: java_vm_ext.cc:766] JNI ERROR (app bug): weak
global reference table overflow (max=51200)` (top entry `android.os.BinderProxy$$ExternalSyntheticLambda0`),
`runtime.cc:714] Runtime aborting...` on a binder thread in `PowerManagerService.acquireWakeLock`,
then `Exit zygote because system server ... has terminated`. r5 had the same storm (about 15 %
fewer requests) and ended before overflowing. It is neither the modem driver (no kernel modem
line changes; the abort is in Java on the AP) nor the RAM vehicle (the audio and camera noise is
equal in r5 and r6 and not in the abort path); it is the telephony framework's reaction to a
radio that M0 keeps unavailable by design. r7 overflowed too, at about 574 s, on fewer failed
requests (86,624): F1 is expected in most 600 s M0 runs.

**Precedence (R8, Sol R3 S20), in this order, for M0 and M1:**
1. **A confirmed independent failure wins:** any line of the stage's FAIL list (a kernel abort or
   oops (`Internal error`, `Unable to handle`), an SError, a kernel panic, a CP_FAIL/CP_WDOG/CRASH,
   a CP init or stop failure, an NV guard/reference FAIL, a `modem-check[...] FAIL`, a probe FAIL,
   ...) makes the run a FAIL, whatever framework restart happened.
2. **Otherwise, M0:** a system_server abort with exactly the F1 signature (the `weak global
   reference table overflow (max=51200)` line and an aborting thread whose stack has
   `PowerManagerService.addFrozenStateChangeCallbacksLocked` / `acquireWakeLockInternal`) during the
   `RADIO_NOT_AVAILABLE` storm is a recorded finding: the verdict uses the first-boot lines. Any
   other system_server or zygote restart in M0 is INCONCLUSIVE (report its abort lines).
3. **Otherwise, M1 (R10):** a system_server or zygote restart between ONLINE and the scheduled
   return, F1 or not, does not decide M1: it is recorded prominently ("M1: recorded
   observations", O1) and makes a PASS "PASS with findings". The checklist's own evidence (kernel
   lines, the NV watch, which run outside the framework) must still hold over the whole window.
An F1 abort counts as F1 from its overflow line and aborting stack, even when the teardown comes
before the zygote exits (M0 r7). A check whose evidence interval is not fully observed (capture
loss, clock step) is INCONCLUSIVE, never a PASS and never a FAIL, unless a confirmed FAIL line
decides first (R9 S27, S28; for M1 the capture-loss rules of "M1: verdict", R10 S33, R11 S40).
"Abort" in the stability and FAIL rules means a kernel abort; a Java/ART abort in userspace
(system_server, an app) is a framework restart and falls under rules 2-3.
- **Repeated boot-time lines:** the framework sets `sys.boot_completed=1` again after such a
  restart and init re-runs the actions that start `modem-check` and `modem-m0-probe`. From round 7
  each runs once per boot: a second start logs only `already ran in this boot: second start
  skipped (framework restart)`. With older packs (r6 and before) judge only the first occurrence of
  each check and probe line.

**Round 7 (Sol 6.2 R2 of round 6), 2026-11-19:** kernel `crownlte-modem-1` `7fa4ca6f0` (Image
`d0fd3f37`, DTBs unchanged): ZMB must start where IPC ends (S18); reservations must be whole pages
(S14); explicit duplicate flags, no channel-table overflow (S15); SBD ring lengths/buffer sizes
must fit 16 bits and DL zero-copy slots hold 8 bytes (S16); strict gate/framing mutants (S17).
Ramdisks build-68 (m0) and build-69 (m1) from rom-ram `modem-m0m1` `e4ce623`: the live-calibration
exemption is limited to `gyro_cal_data`/`baro_delta` on their own slots (S13), MODEM builds without
EFS_RO_DIR build again (S12), and the checks and the probe run once per boot. Packs `modem-m0-r7`
(recovery `eccba0fd`) and `modem-m1-r7` (recovery `ebf5e474`); r6 superseded. (Round 7 packs:
superseded by round 8, above.)

**M0 r5 hardware run, 2026-11-19 03:24-03:37 (`modem-m0-r5`, recovery `81152619`): every kernel
and safety line PASS; one vehicle finding, fixed in round 6.** Nothing was powered or written.
- All of section 9 M0 #1-#11, #13-#16, #18-#21 as required: the warm MEM0 table with exactly the
  4.9 values, `CP memory map table found (warm)`, CP_STAT 0x1, RESET_SEQUENCER_STATUS 0,
  `CP_CTRL_NS` 0x002016a2 / `CP_CTRL_S` 0x00000000 status 0, GICD bit 28 0, the mailbox snapshot
  (all 0, 0 writes refused), `modem-m0-probe: PASS 41`, `modem-check[boot]` and `[late]` PASS,
  the NV guard `passes (valid)`, no SError, no CP power-on line, no task name.
- #12 FAIL (a finding): `efs-ro: list line 25 rejected errno=74 (check)` after 19 files. Line 25
  is `FactoryApp/gyro_cal_data`, a live calibration file that 4.9's sensor hub driver rewrites in
  place (gyro bytes 0-11, magnetometer bytes 12-24), so the list's sha256 is stale by design. The
  calibration import still ran (`fed 2 of 2`) although the log said "list not used" (Sol R1 S4).
- #17 as written cannot appear in M0: rild opens `umts_ipc0` only after the CP boots, so only cbd's
  `umts_boot0 opened, no INIT_END (G-CP closed)` lines appear (the rule, no INIT_END, holds).

**Round 6 (Sol R1 of round 5, and the r5 finding), 2026-11-19:**
- Kernel `crownlte-modem-1` `b34f9b49e` (Image `a32242fa`; DTBs unchanged):
  - S1: an IPC window below the fixed 4 MiB IPC layout is refused (shm_ipc and before mapping);
    the whole SBD layout must fit the IPC window before INIT_START writes anything, and the SBD
    allocators stop at their region;
  - S3: the MEM decoder, the table-to-window extraction and the window check are shared with the
    host test;
  - S5: a second modem_if or cp_ram_logging reservation is refused or unused, and both must be
    absent from the linear map in effect.
- Ramdisks build-57 (m0) and build-58 (m1) from rom-ram `modem-m0m1` `2c06822`:
  - the copy check compares the K-fed calibration files (gyro_cal_data, baro_delta) by type,
    owner, mode and size, not content;
  - it names every rejected entry with a reason class before it fails;
  - S4: the calibration import runs only after a passing check.
- Packs `modem-m0-r6` (recovery `3b432419`) and `modem-m1-r6` (recovery `e4635e02`); r5 packs
  superseded. `modem-m1-run.sh` unchanged (`2a54a9ba`).
- (Round 6 packs: superseded by round 7, above.)

**M0 hardware run, 2026-11-19 (pack `modem-m0`, recovery `c9fd2d0b`): FAIL, safe.** Nothing was
powered and nothing was written; the phone returned to 4.9.
- `shm_ipc shmem@f6e00000: CP memory map verification: FAIL!` at 0.248 s, probe -22, then
  `mif: modem_probe: waiting for mcu_ipc/shm_ipc` for the rest of the run: no `/dev/umts_*`, no
  rmnet, no `modem_state`, no discovery lines. The MEM table was present (warm reboot from 4.9).
  The port required every bin inside `modem_if` (0x09200000); the LOG bin (0x09200000 + 0x02000000)
  lies in the separate `cp-ram-logging@f9200000` reservation after it, as on 4.9.
- `efs-ro: list line 2 rejected errno=74 (check)`: the list's root entry `D . radio system 0771`
  describes the EFS_RO tmpfs root; the phone's EFS root is system:radio 0771 (the vendor rc's
  `chown system radio /efs` at post-fs-data, init.samsung.rc:94, wins).
- `modem: NV guard (M0, log only): nv_data.bin passes rild's NV check (valid)`: the M1
  precondition line was seen.

**Round 5 (M0 hardware fix, 2026-11-19).** Only these two defects:
- Kernel `crownlte-modem-1` `7ad610baa` (Image `f53199ca`): the CP memory map check keeps 4.9's
  count and contiguity rules; IPC, VSS, VPA and ZMC must lie inside the no-map `modem_if`; the LOG
  bin only inside the no-map `cp_ram_logging` reservation (found by its 4.9 compatible, never
  mapped, D10); an unknown tag only inside one of the two. A failure names the bin and the check.
  The DTBs differ from round 2 only by `compatible = "exynos,cp_ram_logging"` on that node.
- Ramdisks build-55 (m0) and build-56 (m1) from rom-ram `modem-m0m1` `0fba66e`: for the phone's
  EFS root only the type and the mode are compared; every other list entry as before. Only `/init`
  differs from build-66/67.
- Packs `modem-m0-r5` (recovery `81152619`) and `modem-m1-r5` (recovery `d002a292`).
  `modem-m1-run.sh` is unchanged (`2a54a9ba`); it checks the pack against its own `SHA256SUMS`.
- `modem-m0` and `modem-m1` (round 2) are superseded (`SUPERSEDED.txt`).
- (Round 5 packs: superseded by round 6, above.)

Rounds 3 and 4 (Sol R3 S10, R4 S11) changed only `modem-m1-run.sh` (sha256 `2a54a9ba`) and this
section.
- RECOVERY is verified after every M1 run, with a manual restore when it cannot be.
- "not armed" is printed only after a verification in that invocation.
- The packs, kernel and ramdisks are those of round 2.
- Sol R4: M1 is approved once this is fixed. It runs only with the owner present, after an M0
  PASS that includes `modem: NV guard (M0, log only): nv_data.bin passes rild's NV check (valid)`.

Kernel `crownlte-modem-1` `bcc34d087` (Documentation/crownlte/modem-1.md), Image `57b67241` (round
7: `7fa4ca6f0`, `d0fd3f37`; round 6: `b34f9b49e`, `a32242fa`; round 5: `7ad610baa`, `f53199ca`;
round 2: `e337bfc3f`, `3943f87b`). It is the int16 kernel plus the 4.9 modem_v1 port with fix
rounds 1, 2 (Sol R1, R2), 5 (the CP memory map check), 6 (the IPC/SBD layout bounds, shared window
checks), 7 (ZMB after IPC, page-aligned reservations, ring limits) and 8 (2-slot zero-copy rings):
- no CP or userspace text in kmsg, task names included;
- a failed mailbox arm leaves the mailbox disarmed;
- probe failures unwind the CP interrupts and the mailbox callbacks;
- a failed CP init skips the secure-boot SMC;
- CP stops are confirmed or reported as failed.

The trial base is the int16 one (int14 r6 trial). Ramdisks build-70 (MODEM=m0, `321a1961`) and
build-71 (MODEM=m1, `50ac1e90`), from rom-ram `modem-m0m1` `fd71519`: build-41 + MODEM, the NV guard, the M1 NV
reference barrier, the `modem-check.sh` stage asserts, (round 5) the EFS root check and (round 6)
the live calibration rule and the import only after a passing check, (round 7) the two exact
live pairs and the once-per-boot checks, (round 8) the NV watch until the teardown and the
canonical-slot rule.

| Pack (PC: `trial-romram-20261104\<name>`) | Gate | Run |
|---|---|---|
| `modem-m0-r8` (recovery `d8aca0f2`; ran 2026-11-19 06:25: warm PASS, NV guard valid, **the M1 qualifier**) | G-CP **closed**; read-only discovery; whole-EFS read-only RAM copy; NV guard logged only; no RADIO | **unattended**, with `run-trial.sh`, when the phone is idle on the cable (phone-use rule: idle, no call, battery 30 % or more) |
| `modem-m1-r8` (recovery `e1929131`) | **G-CP open**: CP power-on and boot from the RADIO RAM copy, **only if the EFS copy's `nv_data.bin` equals the 4.9 reference**; EFS read-only RAM copy | **attended, only through `modem-m1-run.sh`. Do not run until modem-m0-r8 has PASSED (warm variant, NV guard passing) and Sol has approved the M1 code including round 8** (owner D1) |
| `modem-m0-r7` (ran once: warm PASS, F1 at ~574 s), `modem-m1-r7` (round 7) | - | **superseded: do not run** (`SUPERSEDED.txt`) |
| `modem-m0-r6` (ran once: warm PASS, F1 finding), `modem-m1-r6` (round 6) | - | **superseded: do not run** (`SUPERSEDED.txt`) |
| `modem-m0-r5` (ran once: PASS except the line-25 finding), `modem-m1-r5` (round 5) | - | **superseded: do not run** (`SUPERSEDED.txt`) |
| `modem-m0` (round 2, ran once: FAIL, safe), `modem-m1` (round 2) | - | **superseded: do not run** (`SUPERSEDED.txt`) |
| `modem-m0-s1`, `-m1-s1` (round 0), `modem-m0-s2`, `-m1-s2` (round 1) | - | **superseded: never run** (`SUPERSEDED.txt`) |

Both packs:
- a 600 s deadline, ADB over NCM (ADB=1, adb root);
- the usual return to 4.9 Lineage and the RECOVERY restore (`8763860c`).

Nothing in M0 or M1 writes the phone's storage:
- EFS and RADIO are RAM copies on read-only loop devices; the real partitions are only read
  (BLKROSET=1);
- the UFS SCSI write guard stays armed.

The only extra write in M1 is the NV reference record inside the RECOVERY image that run-trial.sh
flashes anyway. The full RECOVERY restore erases it.

**Privacy rules for every capture and note:**
- never copy EFS files, `nv_data.bin`, `factory.prop` contents, the IMEI or modem payload bytes
  off the phone;
- the kernel logs no CP or userspace text: CP_UPLOAD and the CP boot log by length only, processes
  by TGID, never by task name;
- `modem-check.sh` logs metadata only (mounts, sizes, states, line counts);
- the NV guard and the NV reference log only their verdicts;
- `modem-m1-run.sh` reads only the size and sha256 of `nv_data.bin` on 4.9, never prints the hash,
  and deletes the image copy that holds it;
- logcat may carry RIL text: grep it on the phone or on the PC for the listed strings only; do not
  publish it.

### M0: how to run (unattended)
M0 does not use the M1 NV reference flow.
1. Pre-checks as for every ROM-RAM trial: adb `device`, screen off, no call, battery 30 % or more,
   BOOT untouched.
2. Flash `modem-m0-r8\recovery.img` to RECOVERY with `run-trial.sh` (default `RETURN_SECS`), exactly
   as with the int16 packs. (Corrected in R11.) The capture must send READY, PROBE and START, as
   `romram-capture.ps1` does: the M0 r8 run used it (`PROBE + ROMRAM-START sent at 65.8s`). With
   READY alone the container never starts.
3. Let it run to the deadline (600 s) and return to Lineage. `run-trial.sh` restores RECOVERY.
   (R12) Since the owner's S49 change, `run-trial.sh` exits 4 when the trial did not run (the
   reboot request failed, or the 4.9 boot id did not change) and 5 when the capture failed,
   both after restoring and verifying RECOVERY. (R13) It exits 6 when the 4.9 boot id after the
   return is unreadable, and stops a refused or no-op reboot within 60 s. Only exit 0 means the
   trial ran. (R14) Since the journal rework: a no-op or late-accepted reboot, or an unchanged boot
   id, is rc 3 (TRIAL INDETERMINATE: nothing restored under a reboot that may still happen); rc 4
   is a refusal before dispatch; rc 6 restores nothing; every write goes through the phone
   journal. (R15) A flash that did not start within the wait is cancelled by the restore (rc 1);
   a journal that cannot be read or written gives rc 3. (R17) rc 4 is only a definite refusal
   before the reboot command started (the phone refused the reboot op, or it never started and
   the restore cancelled it); an unchanged boot id is rc 3. (R17b) A reboot command that started
   and then failed or was killed may have queued the reboot: rc 3, TRIAL INDETERMINATE.
4. Keep `kmsg-serial.txt` and the pstore tail. (R11) The earlier optional
   `adb shell 'su -c "dmesg"'` named no device and is withdrawn. M0's evidence is the serial
   capture and the pstore tail; the M1 dumps go only through `modem-m1-dumps.sh`.

### M0: verdict
Judge each line of modem-1.md section 9 "M0" (#1-#21). Three outcomes: **PASS**, **FAIL**, and
**INCONCLUSIVE** (a required line is missing without any FAIL line, for example a capture gap, a
truncated serial or pstore, or the run ending before `modem-check[late]`: rerun; it is neither a
PASS nor a FAIL and does not count for M1). A framework restart is judged by the precedence rules
at the top of this section (a confirmed FAIL line wins; exact F1 is a recorded finding; any other
framework restart in M0 is INCONCLUSIVE).

**Common requirements (both variants):**
- `shm_ipc: modem_if reserved: paddr=0xf0000000 size=0x9200000 no-map`;
- `shm_ipc: cp_ram_logging reserved: paddr=0x00000000f9200000 size=0x0000000002000000 no-map, never mapped (D10)`;
- the two window summary lines (prefix `shm_ipc shmem@f6e00000: `), exactly:
  - `paddr=0xF0000000, total_size=0x09200000, ipc_off=0x08000000, ipc_size=0x00500000, cp_size=0x07900000, vss_size=0x00700000`
  - `zmb_off=0x08500000, zmb_size=0x00B00000`
- `discovery: CP_CTRL_NS ... status 0` and `CP_CTRL_S ... status 0`;
- `RESET_SEQUENCER_STATUS = 0x00000000` and `CP_STAT = 0x00000001`;
- the mailbox snapshot printed without a hang, `mailbox writes refused so far: 0`;
- `modem: EFS RAM copy on read-only loop... sha256=<h>` (round 7, Sol R2 S10: the hash is recorded
  for each run; it is not compared across runs, since 4.9 rewrites EFS whenever it runs in between);
- (round 6) `modem: efs-ro list: 24 files match the whole-EFS copy (sha ok; 2 live calibration
  files by type, owner, mode and size)`, then `efs-ro: kernel cal fed 2 of 2, import sealed`;
- `modem-check[boot] PASS` and `modem-check[late] PASS`, with no `modem-check[...] FAIL` line. That
  covers both EFS aliases on one read-only loop, EROFS for create and mkdir, `ds_detect=2`,
  `simslotcount=2`, OFFLINE, 8 rmnet, RADIO absent, and `NV fallback lines ...: 0` from working
  captures (a `blind-...` capture is a FAIL);
- `modem-m0-probe: PASS 41`, and the phone kept running after the line
  `IOCTL_MODEM_CP_UPLOAD by pid <n>: log only, no panic (D5), text not logged (28 bytes)`;
- cbd's `umts_boot0 opened, no INIT_END (G-CP closed)` lines and no INIT_END sent (rild opens
  `umts_ipc0` only after a CP boot, so no rild line is expected in M0);
- no task name and no probe text in the modem lines of kmsg; no CP power-on line, no SError.

**Then exactly one of the two log sequences (prefix `shm_ipc shmem@f6e00000: `):**
- **Warm** (a reboot from 4.9, which leaves the MEM table; this is how every trial starts, and
  the variant M1 will use): `CP memory map verification: PASS!`, `table_id_ver: MEM, version byte
  0x30`, `bin_count: 5`, `cp dram_size: 0x07900000`, `ext_mem_size: 0x01900000`, `VSS: 0x07900000:
  0x00700000`, `IPC: 0x08000000: 0x00500000`, `ZMC: 0x08500000: 0x00B00000`, `VSS PARAM:
  0x09000000: 0x00200000`, `LOG: 0x09200000: 0x02000000 (in the cp_ram_logging reservation, not
  mapped: D10)`, then the two summary lines; and in the discovery line `CP memory map table found
  (warm)`.
- **Cold** (no MEM table, e.g. after a power-off): `CP memory map: no MEM table (cold boot), DT
  sizes`, then the two summary lines; and in the discovery line `CP memory map table absent (DT
  sizes)`. No `verification`, `table_id_ver`, `bin_count` or bin lines.
- A mix (for example the warm lines with `absent (DT sizes)`) is a FAIL.

**M1 qualification (R8, Sol R3 S19; the only rule, also in "M1: before running"):** a **warm** M0
PASS of **`modem-m0-r8`** (the kernel and vehicle M1 runs) whose NV guard line is `modem: NV guard
(M0, log only): nv_data.bin passes rild's NV check (valid)`. No other run qualifies: not a cold
PASS (it shows the DT fallback works; recorded, but M1 starts by a warm reboot from 4.9 and uses
the table), not an INCONCLUSIVE run, and not any r2, r5, r6 or r7 run (older kernels). If the NV
guard says `FAILS (<reason>)`, M0 can still pass but M1 stays blocked; report the reason class only.
Met by the `modem-m0-r8` run of 2026-11-19 06:25-06:38 (warm PASS, NV guard valid; round 9 changed
only rules, so the r8 packs stay current).

**FAIL:** any of these:
- `CP memory map verification: FAIL!`, any `CP memory map: bin ...` line, `windows outside the
  reservation (...)`, `modem_if reservation is not no-map`, `more than one exynos,modem_if`,
  `second exynos,cp_ram_logging`, `probe with driver shm_ipc failed`, `ipc_size ... < the IPC
  layout`, `SBD layout does not fit the IPC window`, or `waiting for mcu_ipc/shm_ipc` without a
  later probe (report the line: it names the bin, window or check);
- `CP first Init!`, `PMUCAL: smc_write`, `AP2CP_CFG` or `CP_CPU will work`;
- an SError, a kernel abort or oops (`Internal error`, `Unable to handle`) or a kernel panic (a
  userspace/ART abort is a framework restart: precedence rules above);
- a probe `FAIL`;
- any `modem-check[...] FAIL` line;
- EFS not on the read-only loop copy;
- the stage stopping at `modem-efs-radio`.

**Findings (report, not a FAIL; the run still needs every PASS line):** `efs-ro: list line <n>
rejected errno=<e> (copy check: <reason>)` lines, then `copy check: <k> list entries rejected`
and `... (copy kept, list not used, no calibration import)`. Report each line number and reason
class (missing, type, owner/group, mode, size, content (sha256)). As the list match is a common
requirement, such a run is not a PASS: the list or its rule needs fixing first.

**Record:** the variant (warm/cold), the `CP_CTRL_NS/S` values, the EFS copy sha256 of this run
(no cross-run comparison: it changes whenever 4.9 Lineage ran in between, rild rewrites
`nv_data.bin`, the sensor hub its calibration), the NV guard verdict, any F1 restart (above) and
its time.

**kmsg loss (R9):** the serial kmsg stream can lose records (sequence gaps in field 2; M0 r6/r7
lost a few at boot, which the logcat kernel buffer covered; M0 r8 lost about 1,700 between 495 s
and 546 s, after `modem-check[late]`). Required lines are judged from any capture. A gap before
`modem-check[late] PASS` that hides a required line the other captures also lack is INCONCLUSIVE.
After `modem-check[late]`, M0 has no modem activity besides cbd's refused retries; gaps there are
recorded, and fatal failures there are excluded only if the `crownlte-diag: alive` heartbeat
continues every 15 s up to the teardown and the teardown line is present (a panic or SError would
stop both). A non-fatal oops inside such a gap cannot be seen (panic_on_oops is off): record it as
an unobserved interval in the report.

**Which occurrence counts:** each required line is judged at its first occurrence in this boot
(serial kmsg, the logcat kernel buffer or pstore; any capture counts). From round 7 a second start
of a check or of the probe only logs `already ran in this boot: second start skipped (framework
restart)`; with older packs a second set of check/probe lines after a framework restart is ignored.

A watchdog reset during discovery (an unclocked read) also returns to 4.9 by itself: report the
last `discovery:` line.

### M1: before running
- The M1 qualification of the M0 verdict holds: a **warm** PASS of **`modem-m0-r8`** with the NV
  guard `passes (valid)`; and Sol approved the M1 code including round 8. Owner present. (No r2,
  r5, r6 or r7 M0 run counts: r2 failed shm_ipc, r5 missed the list match, r6 and r7 (warm PASS)
  ran older kernels; round 8 changed the zero-copy ring check.)
- With the MEM table, cbd's mode-0 secure-boot SMC gets `mode | 0xF0000000` as on 4.9; the
  `mode=0, size=0x1e40, addr=0x2410ec0` line prints the mode before that, as 4.9 did.
- The phone runs 4.9 Lineage with root adb (as for every trial).
- (R12, owner decision) The agent runs every command ("M1: agent steps"). The owner is present,
  watches the phone and acts only as in "M1: owner, if the phone hangs".
- (R10, R11) Beside the pack (rom-ram `modem-m0m1`):
  - `modem-m1-r8\modem-m1-dumps.sh` (agent step 3) uses the NCM helper
    `C:\Users\Patrick\tools\trial-romram-20261104\romram-adb.ps1`, without `-Root`;
  - `modem-m1-r8\modem-m1-run.sh` (round 12) accepts only the capture
    `C:\Users\Patrick\tools\trial-romram-20261104\romram-capture.ps1` with sha256 `ca9eeb86`
    (agent step 2).
- SIM in slot 1 (D11) or no SIM; no calls, no SMS, never dial emergency numbers. The CP may register
  on the network (rild runs): that is expected.
- **The barrier is the NV reference.** PID1 exposes RADIO, and so lets the CP be powered, only if
  the EFS copy's `nv_data.bin` has exactly the size and sha256 that `modem-m1-run.sh` read on 4.9
  right before the trial. Otherwise the stage ends before CP power.
- The NV guard (rild's checksum) must also pass.
- EFS stays read-only, so rild's NV writes fail with EROFS (`NvBackup backup failed` and similar
  are expected).
- **The NV watch is detection only.** It starts at boot_completed, after cbd has booted the CP,
  and polls every 30 s until the namespace teardown kills it (R8 S22), logging `nv poll <n>: NV
  fallback lines 0` each time. It cannot prevent a first transmission (LTE random access precedes
  registration). It ends M1 early on any rild/cbd NV restore or default-NV line, or if it is
  blind.
- Open question (modem-1.md 10.1): whether this CP transmits only after a specific RIL command.

### M1: agent steps (R12-R15: the agent runs every command; the owner only watches the phone)
Owner decision (R12): during the attended M1 the owner types no commands. The agent runs window 1
(the wrapper) and window 2 (the dumps) as background commands on the PC and reads their logs. The
owner stays with the phone, ready for "M1: owner, if the phone hangs" below. **The owner acts on
the phone only after an explicit go-ahead from the agent** (R13 S53). `A` below is
`/c/Users/Patrick/tools/platform-tools/adb.exe`; every adb command names its device with `-s`.

1. **Before starting.**
   - The owner confirms:
     - they are present;
     - the phone is on the cable and shows normal Lineage (4.9);
     - the SIM is in slot 1, or there is no SIM;
     - no call is active, and the battery is at 30 % or more.
   - The agent checks:
     - `$A -s <SERIAL> shell uname -r` prints `4.9.*`;
     - `$A devices` lists only `<SERIAL>`. A leftover NCM endpoint
       (`[fe80::1%<n>]:5555` or `169.254.42.1:5555`) is removed with `$A disconnect <that
       endpoint>` (that one only);
     - `ps -ef | grep -E "run-trial|modem-m1-run|restore-after-hang" | grep -v grep` shows
       nothing. (R18) This is a courtesy check only: the tools themselves take the PC-side
       **owner lock** of the phone (`C:\Users\Patrick\tools\.rt-owner-<SERIAL>.lock`)
       and refuse with `refused: another tool owns the phone on this PC` while another one holds
       it; `run-trial.sh` inherits it from the wrapper. (R18b) The lock is held by a small `perl`
       keeper process that lives exactly as long as the owning tool or any process it started
       (they hold its pipe); a tool tries for 4 s before it refuses. If a tool refuses although no
       tool runs, check `ps -ef | grep -E "perl|adb"` (a leftover process of the last tool still
       holds it) and report it; do not delete the lock file. (R18c PB1) The lock's record
       (`<lock>.owner`) names the owning run's random token: a tool whose keeper ended stops at its
       next step (`nothing more is sent`), even when another tool holds the lock by then. (R18c PS2)
       The adb client and the capture launcher never hold the keeper's pipe, so an adb server that
       adb starts does not keep the lock;
     - (R18b P2) **Lineage's recovery updater is off:**
       `$A -s <SERIAL> shell getprop persist.vendor.recovery_update` prints nothing,
       `false` or `0`. When it is `true`, the vendor service `vendor_flash_recovery`
       (`/vendor/bin/install-recovery.sh`) rewrites RECOVERY from `/vendor/etc/recovery.img`
       outside every lock; the tools refuse while it is enabled. Never enable "update recovery"
       on this phone. (Read on 2026-11-21: not set.) Every verdict holds "as of the fence": it
       certifies RECOVERY against the writers that go through `rt-op.sh`, the only writer this
       harness has. (R18c PS5) `restore-after-hang.sh` checks this first, before it pushes or
       writes anything, in every mode; `--status` reports `status: NOT clear (Lineage's recovery
       update is enabled ...)` and exits 3 without pushing;
     - in `/c/Users/Patrick/tools/trial-romram-20261104/modem-m1-r8`, `sha256sum -c SHA256SUMS`
       is OK. `modem-m1-run.sh` and `modem-m1-dumps.sh` have the sha256 that modem-1.md section 8
       lists, as do `/c/Users/Patrick/tools/run-trial.sh`, `restore-after-hang.sh`,
       `rt-journal.sh`, `rt-op.sh` and (R18) `capture-launcher.ps1`;
     - (R14, R15) **the phone journal has nothing open:**
       `bash /c/Users/Patrick/tools/restore-after-hang.sh --status` ends with
       `status: nothing open, RECOVERY the normal image` (exit 0). It only reads.
       - (R17) The journal is `/data/local/tmp/rt-journal2`, judged only by `rt-op.sh`'s
         validator. Open means:
         - a `dispatched` without its `start`, an end or a `cancelled`;
         - a `start` without its `done`/`failed`/`abandoned`;
         - a `requested` reboot without its `confirmed`/`failed`.
         A `damaged` or `uninitialized` journal fences everything.
       - `run-trial.sh` refuses before arming otherwise. A reboot requested on an earlier boot is
         confirmed automatically. An open entry is resolved only through "M1: restore RECOVERY by
         hand".
     - (R17, R18) **before the first round-17 (and round-18) trial:**
       - the rehearsal in `REHEARSAL-r17.md`, with its round-18 changes, has passed (owner
         approval);
       - right after a normal reboot, with RECOVERY verified normal,
         `bash /c/Users/Patrick/tools/restore-after-hang.sh --init-journal` has created the
         journal (once).
       The round-15 `mkdir` probe is replaced by the rehearsal's `ln -s` checks (A1).
     - the Odin fallback is at hand: `C:\Users\Patrick\Downloads\Codex
       Projects\kernel-upgrade\Odin3-v3.14.1\Odin3 v3.14.1.exe` and
       `C:\Users\Patrick\tools\rollback\bright-recovery.tar`, which holds the `8763860c…` image
       (Sol R7 checked it).
2. **Window 1, the wrapper** (background command, from `/c/Users/Patrick/tools/trial-romram-20261104`):
   ```
   W1=modem-m1-r8/window1-$(date +%Y%m%d-%H%M%S).log; M1_GO=1 bash modem-m1-r8/modem-m1-run.sh modem-m1-r8 720 > "$W1" 2>&1; echo "window 1 exit $?" >> "$W1"
   ```
   It takes about 25 minutes. In order:
   - it checks the pack;
   - it takes the 4.9 NV reference, twice, 10 s apart;
   - it writes the reference record into a copy of the image in a new
     `modem-m1-r8/run-<time>-<pid>/`, and prints `running run-trial.sh on <that dir>`.
   `run-trial.sh` (R13, R14: tested with mocks, `run-trial-test.sh`) then works through the phone
   journal (R14). **Every RECOVERY write is one phone-side operation** (`rt-op.sh`, started
   detached), which journals `start` and then `done <hash>` (or, after the start, `unresolved
   <reason>`) in `/data/local/tmp/rt-journal2`. The PC waits for that line and never trusts its
   adb client's exit status. (R15) Before each launch the PC journals `dispatched`;
   (R18) `rt-op.sh` writes only under its phone-side kernel lock (`flock` on
   `/data/local/tmp/rt-lock`) while that dispatch is open, and a restore cancels earlier open
   dispatches. In order, `run-trial.sh`:
   - does a preflight before arming: 4.9, RECOVERY `8763860c…`, bright source `8763860c…`, a
     readable 4.9 boot id, a writable journal with nothing open, and `rt-op.sh` on the phone (by
     hash);
   - stages the image, flashes it through the journal, and reads it back. (R15) A flash that has
     not started within the wait is cancelled by the restore that follows (rc 1);
   - prints `capture 720s + reboot recovery`;
   - (R17) asks the phone's `rt-op.sh` for the reboot (op `reboot-recovery`, bound to this
     boot); the phone journals `requested` and issues the reboot itself. (R18 S102) rc 4 only
     for a **definite** refusal before the reboot command started: `rt-op.sh` refused the op, or
     the op had not started within the wait and was **withdrawn** under the phone's lock (then
     it can never run). It stops the capture, restores RECOVERY and exits 4 after the final
     verdict. An op that may have started is never "refused": TRIAL INDETERMINATE, exit 3;
   - watches for the 4.9 transport to be gone: `none` three polls in a row. Transient
     `offline`/`unauthorized` states do not count. If the same 4.9 boot is still there after
     60 s, the request may still be pending: **TRIAL INDETERMINATE**, nothing is restored, and it
     exits 3. (R15) Only a new boot ends that entry (`restore-after-hang.sh --reboot-first <id>`,
     after window 1 has exited);
   - (R16-R18) supervises the capture from its launch. (R18) The capture runs inside a Windows
     **job object**: the pinned `capture-launcher.ps1` (its own sha256, checked; a private copy
     runs) puts itself into a kill-on-close job and runs the capture in its own process, so every
     process the capture starts dies with it. At capture-seconds + 15 s it records `capture timed
     out after <n>s` and creates the launcher's stop file (the launcher kills itself, and its job
     every child); if the launcher is still there 5 s later, `taskkill /PID <the Windows pid it
     reported> /F`. A timed-out capture, a launcher without its job, or one that survives the
     stop is rc 5 (the survivor is named; its output is judged from the snapshot at the stop);
     the RECOVERY steps below are unchanged;
   - after the capture, requires launch evidence: `done bytes=` above 0, `probeSent=True`, and
     the device's own `ROMRAM container outer_pid=… started` record in this attempt's serial;
   - waits for 4.9 again and keeps the pstore tail. It requires a confirmed NEW 4.9 boot (a valid
     boot id that differs from the one before); the phone's `confirmed` follows. (R18 S109) A
     phone that does not return in time, an unreadable boot id and an unchanged one are all exit
     3 (`RECOVERY MAY BE ARMED`); nothing is restored;
   - restores RECOVERY through the journal;
   - (R18) **ends with ONE final verdict, printed last**, after every cleanup (the capture
     stopped, the journal tail kept, the staged copy removed): the fenced verification of
     RECOVERY on the current boot, `RECOVERY restored (verified 8763860c…)` or `RECOVERY MAY BE
     ARMED: <why> (...)`. Exit 0 only with a verified RECOVERY and a trial that ran.
     An owner acquisition refusal touches nothing on the phone and prints no slot verdict.
   HUP/INT/TERM are deferred while a write or the reboot request is in flight. Every step that
   writes or reboots goes to `run-<...>/trial-progress.log`, and the journal's tail goes to
   `journal-tail.txt` at the end. The wrapper then:
   - checks the capture for `PROBE + ROMRAM-START sent`;
   - restores RECOVERY through the journal if it may be armed (bounded);
   - prints its `RESULT:` line and, last, its own final verdict (the same fenced verification,
     taken fresh; a preflight check is never reused).
   Every adb command of the wrapper and of `run-trial.sh` names the 4.9 phone
   (`ANDROID_SERIAL=<SERIAL>`) and is time-bounded (`timeout -k`). The capture is fixed:
   `romram-capture.ps1`, sha256 `ca9eeb86`.
3. **Window 2, the dumps.** Start it when window 1's log shows `capture 720s + reboot recovery`, not
   before: until then nothing is flashed and no trial adb can exist (R12 S50). Take the run
   directory from the log line `running run-trial.sh on modem-m1-r8/run-<time>-<pid>`. Background
   command, same folder:
   ```
   R=modem-m1-r8/run-<time>-<pid>; bash modem-m1-r8/modem-m1-dumps.sh "$R" > "$R/window2.log" 2>&1; echo "window 2 exit $?" >> "$R/window2.log"
   ```
   - **Expect** within a few minutes, in this order:
     - `identified: M1 trial DTB, kernel 6.12..., boot <id>`;
     - `adb root on ...` (unless adbd is already root);
     - `endpoint ...: model_ok=1 boot=<id> ... uid=0`;
     - one `dump NN: ...` line per dump.
     Identity and `adb root` use the same `-t <transport_id>`; after the restart the script
     reacquires the transport and repeats the identity check (R13 S62).
   - It ends by itself when the trial disconnects (the teardown at about 575 s after PID1). Its
     endpoint disconnect is logged in `dumps.log` (`disconnect <endpoint>: rc=...`).
   - If it ends with `refused: ...` before the teardown, start it once more (it writes
     `m1-adb-2/`). Without dumps, the kernel items rely on the serial capture alone.
   - It never addresses `<SERIAL>`. If it has to be stopped, use `kill -TERM <its
     pid>`: it disconnects only its own endpoint and writes its partial summary.
4. **During the run.**
   - Tell the owner when the phone reboots into the trial (the capture line).
   - The phone should be back on the Lineage lock screen about 11 minutes later: in M0 r8 the
     return came 635 s after the capture started, plus the Lineage boot.
   - If the owner reports a hang, or the phone is not back on Lineage 15 minutes after the capture
     line, follow "M1: owner, if the phone hangs" together with the owner. Window 1 is still
     running then: it waits for the phone for up to `RETURN_SECS` (default 420 s) after the capture.
     After an interruption, the deadline is the later of that wait and capture-seconds + 15 s
     + `RETURN_SECS` from the reboot request.
   - **Give the owner an explicit go-ahead before each phone action:** before the force restart,
     before Download mode, and before Odin's Start.
   - (R14 S66) **Give any of these go-aheads only after window 1 has EXITED** (`window 1 exit`
     in its log). If the phone hangs while window 1 still waits for it, either wait for it to
     end (exit 3, `RECOVERY MAY BE ARMED`), or stop it with `kill -TERM <wrapper pid>`.
     It finishes any write or reboot request in flight first, and the
     phone journal keeps the state.
   - Before Odin, read the journal tail if the phone answers adb. The state it shows carries over
     into "M1: restore RECOVERY by hand".
5. **Never start a restorer while window 1 runs** (R12 S51). That means neither
   `restore-after-hang.sh` nor the by-hand commands; window 1 and `run-trial.sh` restore and
   verify RECOVERY themselves. A restorer starts only after window 1 has exited (`window 1 exit`
   in its log).
   - **Stopping window 1:** only `kill -TERM <wrapper pid>`, never Ctrl-C or `kill -9`.
     `run-trial.sh` finishes a flash write, the reboot request or a restore write that is in
     flight before it stops (R13 S53).
     - (R17b) Once the trial reboot was requested, it also stops the capture, follows the phone
       through the trial and its return, and restores RECOVERY before it stops. That can take
       the whole return wait.
     - Send a second TERM only if it must stop at once. (R18 S103, R18b P4) The wrapper forwards
       it (as a TERM: a background `run-trial.sh` ignores INT) to `run-trial.sh`, which stops at
       once, at any point of the run: the capture is told to stop (not waited for), the adb call
       in flight is ended, nothing more is restored or waited for, and it prints `handoff
       (stopped by a second signal): ...` with the step to take ("Interrupted after the reboot
       request" below, with the reboot's journal id). The wrapper then stops too: its own
       `RECOVERY MAY BE ARMED: stopped by a second signal` line, exit 3, no restore, no
       verification.
     - (R18c PB2, PS4) A signal while a tool takes the owner lock is held for that moment (at most
       4 s) and handled right after it: the run still ends with its one final verdict. Two signals
       held that way count as two (the second stops at once). Once the final verdict is decided,
       later signals change nothing: the printed verdict and the exit status are final. (R18c PS1)
       Every exit ends the adb call in flight and waits for it (a 2 s grace, then KILL).
   - (R14, R15) The phone journal, not the PC, decides. If it shows a `dispatched` without a start
     or an end, a write `start` without its end, or a `reboot pending`/`indeterminate` on the
     current boot, RECOVERY counts as possibly armed. `restore-after-hang.sh` waits (bounded) for
     a write that is still running, cancels an open dispatch with its own journaled restore, and
     refuses on the rest until the state is resolved: see "M1: restore RECOVERY by hand".
6. **Window 1's LAST line decides whether RECOVERY is safe** (R18 C: the wrapper's final verdict,
   a fresh fenced verification taken after every cleanup; the line before it is the RESULT line).
   - Last line `RECOVERY restored (verified 8763860c…)` with `RESULT: rc=0; RECOVERY not armed
     (verified by the final verdict below)` before it: the trial ran, and RECOVERY is the normal
     image again. Only this lets the verdict below start.
   - Last line `RECOVERY restored (verified 8763860c…)` with `RESULT: rc=<n>` and n ≠ 0: RECOVERY
     is safe, but M1 failed or did not run (the reason is printed above, separately; it never
     changes the RECOVERY verdict):
     - rc 4, `M1 DID NOT RUN: run-trial.sh rc=4`: the reboot request was refused definitely
       before the reboot command started (R18 S102: refused by `rt-op.sh`, or withdrawn under the
       phone's lock before it could start);
     - rc 5, `M1 FAILED`: the capture failed, timed out, lost its job object or shows no launch
       evidence, or the wrapper found no `PROBE + ROMRAM-START sent`;
     - rc 1, `M1 run FAILED: run-trial.sh rc=3`: (R18b P9) `run-trial.sh` ended unverified (for
       example the phone came back late), and the wrapper's own restore and verdict then
       verified RECOVERY;
     - rc 130/143: interrupted;
     - rc 1: refused or failed before the trial, for example an unstable NV.
   - (R18b P8) Exactly one final verdict per run: `run-trial.sh`, run by the wrapper, prints only
     `check before handing back: RECOVERY verified|not verified ...`; the wrapper's last line is
     the verdict.
   - `RECOVERY MAY BE ARMED: <why> (...)` (exit 3) or the absence of a verified verdict means
     RECOVERY is possibly armed, except when the run explicitly refused before acquiring ownership.
     In the possibly armed case, do not boot into recovery or start another trial. Restore it first, after window 1 has exited ("M1:
     restore RECOVERY by hand"). `TRIAL INDETERMINATE` and `RECOVERY STILL ARMED` lines above it
     say why.
   - A refusal before the wrapper touched the phone (M1_GO, the pack, the capture, the arguments,
     `run-trial.sh`, the journal library, another owner) ends with `RESULT: rc=1; refused before
     touching the phone; RECOVERY not checked by this run` and no slot verdict. An owner
     acquisition refusal leaves the slot and journal to the current owner.
   - (R18, R18b P9) Exit status: 3 when, and only when, the final verdict does not verify
     RECOVERY; otherwise the run's own (0, 1, 4, 5, 130/143; a run that ended unverified but whose
     final verdict verified RECOVERY is 1). rc 2 and rc 6 no longer exist (S109).
     `restore-after-hang.sh` is different on purpose: an interrupted restorer exits 3 even when its
     verdict verified RECOVERY (the restore, reboot or init it was asked for did not finish: run
     it again).
   - (R18c B2) `TRIAL FAILED: reboot request refused (rt-op.sh: no-reboot-cmd)` (rc 4): the phone's
     restart command is missing or not executable; nothing was requested, RECOVERY was restored.
     Report it. `TRIAL INDETERMINATE: ... its restart command could not be started on the phone
     (exec failed)` (rc 3): the request is open on the phone but no restart came from it; follow
     "Interrupted after the reboot request" (`restore-after-hang.sh --reboot-first <id>`; if that
     refuses for the same reason, force-restart the phone, then `restore-after-hang.sh`).
7. **Keep the run folder whole:**
   - `serial-ready.bin`;
   - `first-return-pmsg.bin`, the pstore tail; the CP stop lines may be only there;
   - `capture.log`, `reset-reason.txt`, `trial-progress.log` and `journal-tail.txt` (the phone
     journal's tail);
   - every `m1-adb*/`;
   - `window2.log`, and the window 1 log in `modem-m1-r8/`.
   Do not trim anything. Then judge the run with "M1: verdict".

### M1: owner, if the phone hangs (R12, R13 S44, S59)
You do not type anything on the PC; the agent does that. You watch the phone. **Do each step
below only when the agent says "go" for it.** The agent says go only after its trial program
(window 1) has finished, so nothing on the PC can write to the phone while you act (R14).

1. **Normal run.** When the agent says the trial starts, the phone restarts by itself. About 11
   minutes later it restarts again and comes back to the normal Lineage lock screen.
2. **It is hung** when, 15 minutes after the agent said the trial started, the phone is not back on
   the Lineage lock screen: it is stuck on the logo, black, or restarting again and again. Tell
   the agent, and wait for the go.
3. **Force restart** (after the agent's go). Hold **Power + Volume Down** together until the screen
   goes black (about 7-10 seconds). Let go and let it start. Tell the agent what you see.
   - Back on the Lineage lock screen: that's all. The agent checks and, if needed, restores
     RECOVERY.
   - This phone's bootloader keeps the "start recovery" request, so it can start the trial again,
     or stay on the logo. Wait up to 15 minutes. If it is still not on Lineage, tell the agent and
     wait for the go for step 4.
4. **Download mode** (after the agent's go). Hold **Power + Volume Down**, and **keep holding
   them**. As the screen goes black, also press and hold **Bixby**, so you are holding Power +
   Volume Down + Bixby. Hold until the blue warning screen appears. Then let go and **tap Volume
   Up once** to continue to the Download mode screen. Keep the cable connected. Tell the agent.
5. **Odin.** The agent can run Odin from the PC once the phone shows the Download mode screen;
   otherwise do it yourself, only after the agent's go for each part:
   - open `C:\Users\Patrick\Downloads\Codex Projects\kernel-upgrade\Odin3-v3.14.1\Odin3
     v3.14.1.exe`;
   - **check the ID:COM box at the top left: it must show a COM port** (for example
     `0:[COM5]`). If it is empty, Odin does not see the phone: stop and tell the agent;
   - **AP** = `C:\Users\Patrick\tools\rollback\bright-recovery.tar` only. That is the verified
     file holding the `8763860c…` image. Leave BL, CP and CSC empty;
   - Options: **untick Auto Reboot**, and leave **Re-Partition** and **Nand Erase** unticked.
     **F. Reset Time** may stay ticked;
   - press **Start** and wait for **PASS** (green).
6. **After PASS,** leave Download mode into Lineage: hold **Power + Volume Down** until the screen
   goes black, let go, and let it start normally. Tell the agent. The agent then checks that
   RECOVERY is `8763860c…`.

### M1: restore RECOVERY by hand (agent, R12-R17; only after window 1 has exited)
(R14) Every RECOVERY write goes through the phone journal. Nobody writes RECOVERY with a bare
`dd` any more; the only other way is Odin.

1. **Run** `bash /c/Users/Patrick/tools/restore-after-hang.sh`. It:
   - (R18) takes the PC-side owner lock of the phone first, and refuses (exit 3, nothing touched)
     while a `run-trial.sh`, `modem-m1-run.sh` or another `restore-after-hang.sh` holds it;
   - addresses `<SERIAL>` only, with `-s` on every call;
   - waits at most 15 min (elapsed time) for adb, then says `RECOVERY STILL ARMED ... use the
     Odin fallback` and exits 3, and waits at most 10 min for boot_completed. Every adb call is
     bounded;
   - acts only on 4.9, and reads the whole journal: `journal: <state>`;
   - waits (bounded) for a write that is still running. A write whose writer and `dd` are gone on
     this boot is closed as `abandoned`, and a reboot pending from an earlier boot as
     `confirmed`;
   - (R15) takes a `dispatched` on this boot without a start or an end as open: it writes a
     journaled restore even over a normal RECOVERY, and that restore cancels the dispatch on the
     phone (`<id> <op> cancelled <restore id>`), so a launch that arrives later refuses;
   - refuses (exit 3) on a write started on another boot without an end, a reboot pending on
     this boot, or a journal it cannot read or write;
   - otherwise checks the partition hash first and the source hash before its single journaled
     write, then verifies RECOVERY. It reports `RECOVERY restored` / `RECOVERY already the normal
     image` when the journal then shows nothing open;
   - (R18 C) **ends with its final verdict, printed last**: `RECOVERY restored (verified
     8763860c…)` (exit 0, also after `--init-journal`) or `RECOVERY MAY BE ARMED: <why> (...)`
     (exit 3). Owner and updater preflight refusals have exit 3 and no slot verdict. An updater
     refusal skips the verifier. `--status` prints a status report without a slot verdict.
     Both the updater refusal and `--status` leave the slot and journal untouched;
   - (R18 S104) HUP/INT/TERM: deferred while its restore write or its normal reboot is in flight,
     otherwise it stops and the final verdict follows; a second signal stops it at once (exit 3)
     with `RECOVERY MAY BE ARMED: stopped by a second signal; <what to run next>`. During
     owner contention it reports `not started: another owner holds the PC lock` instead.
2. **If it refuses on an open journal entry**, the agent reviews it before anything else:
   - read `bash /c/Users/Patrick/tools/restore-after-hang.sh --status`, the journal
     (`$A -s <SERIAL> shell "su -c 'cat /data/local/tmp/rt-journal2'"`),
     `journal-tail.txt` and window 1's log;
   - (R17) **`journal: damaged`** (or `missing although it was initialized`): nothing writes, and
     no option overrides it. Manual recovery, in this order:
     1. check that no `rt-op.sh` or `dd` runs on the phone:
        `$A -s <SERIAL> shell "su -c 'ps -A -o PID,ARGS | grep -E \"rt-op|dd \"'"`;
     2. reboot normally, `$A -s <SERIAL> reboot`. It boots BOOT; any request of the old
        boot dies with it;
     3. read RECOVERY's hash (step 4 below);
     4. if it is `8763860c…`:
        - keep the damaged journal:
          `mv /data/local/tmp/rt-journal2 /data/local/tmp/rt-journal2.damaged-<date>`;
        - remove the marker `/data/local/tmp/rt-journal2.init`;
        - run `restore-after-hang.sh --init-journal`;
     5. otherwise, the Odin fallback, then the same three steps.
     Report it with the damaged journal attached.
     - (R18) **A lone marker or a lone journal is damaged too:** the marker without the journal
       (`the journal is missing although it was initialized`), or the journal without its marker
       (`the journal has no init marker`). `--init-journal` refuses while either exists. The same
       repair applies: steps 1-3; then, with RECOVERY `8763860c…`, move a lone journal aside
       (`mv ... rt-journal2.damaged-<date>`), remove a lone marker, and run `--init-journal` (it
       creates both under the phone's lock and ends with its final verdict).
     - (R18b D4) **`refused: the lock file is not the one the journal was initialized with`** (or
       `rejected ... lock-replaced` in `/data/local/tmp/rt-diag.log`; `--status` shows `lock
       replaced`): `/data/local/tmp/rt-lock` was renamed, replaced or removed. The marker records
       the lock file's identity, so every tool refuses until it is repaired. Repair as for a
       damaged journal: steps 1-3 (nothing running on the phone, a normal reboot, RECOVERY's
       hash), then move the journal aside (`mv ... rt-journal2.damaged-<date>`), remove the
       marker, and run `--init-journal` (it records the lock file as it is now). Never delete the
       lock file while any tool may run.
     - (R18b D1) After a power cut, a write dispatch of an earlier boot without an end leaves the
       slot `unresolved` (`state unresolved`, `slot unresolved <id>`): `restore-after-hang.sh`
       resolves it with a journaled restore or a verification of the normal image.
     - (R18c B1) `--init-journal` refuses (`refused: the lock file was replaced while init held
       it` or `the journal appeared meanwhile`) instead of replacing anything; run it again once
       nothing else runs. `init failed: the lock file was replaced during init` or `... the marker
       appeared meanwhile`: repair as for a damaged journal.
     - (R18c S2) The lock check compares the lock file's inode with the marker (its device number
       may change across boots); a different inode still means `lock replaced`.
     - (R18c B3, S1) Durability: on this phone (f2fs `fsync_mode=nobarrier`) no command proves
       that a journal line reached the flash; a power cut is handled by the boot replay (an open
       write dispatch of an earlier boot is `unresolved`) and by the final verdict's fenced read of
       RECOVERY. Every read-back of RECOVERY on the phone reads it with O_DIRECT (past the page
       cache).
   - (R15) a `reboot pending`/`indeterminate` on the current boot: the request may still be
     carried out, and nothing may write RECOVERY under it. There is no override for it any more;
     only a new boot ends it:
     `bash /c/Users/Patrick/tools/restore-after-hang.sh --reboot-first <the entry's id>`.
     - (R17) It asks the phone's `rt-op.sh` for a `reboot-system` op. That op is admitted while
       the request is open, journals its own `requested`, and issues a normal reboot to the
       system: it boots BOOT, not RECOVERY, so a trial image still in RECOVERY is not started by
       it. The script then waits at most 15 min for a NEW 4.9 boot id, confirms both entries and
       restores.
     - If the late trial reboot comes first, the trial image starts, with no capture running. If
       the phone then hangs, the owner force-restarts it after the agent's go ("M1: owner, if the
       phone hangs", step 3); then run `restore-after-hang.sh` again. If it does not come back,
       the Odin fallback.
     - A phone restarted by hand since the entry needs no option: the new boot id is confirmed
       by itself;
   - a write `start` from another boot without an end: the phone rebooted during a write, so the
     partition may be partial. `--accept-unfinished <id>` records it as `abandoned` with the
     hash RECOVERY has now, and then restores normally. (R15) It no longer accepts a pending
     reboot;
   - each `--accept-unfinished` / `--reboot-first` is reported with the journal lines it closed.
3. (R15, R17, R18) **If every attempt ends `rejected ... busy`** (the phone's diagnostics,
   `/data/local/tmp/rt-diag.log`) while `--status` shows no write running: (R18) the lock is a
   kernel `flock` on `/data/local/tmp/rt-lock`, held only while a process keeps that file open
   (an `rt-op.sh`, or a `dd`, `sync` or `reboot` it started). Look for it:
   `$A -s <SERIAL> shell "su -c 'ps -A -o PID,ARGS | grep -E \"rt-op|dd \"'"`. Never
   delete the lock file to "break" it (it is not the lock; a live holder keeps the lock on the
   old file). If no holder ends within a few minutes, reboot the phone normally
   (`$A -s <SERIAL> reboot`: it boots BOOT, not RECOVERY) and run
   `restore-after-hang.sh` again once the phone is back. **If it says the restore source is not
   the normal image, or it still fails:** use the Odin fallback (owner steps 4-6).
4. **Check by reading only** (no writes):
   `$A -s <SERIAL> shell "su -c 'sha256sum /dev/block/by-name/RECOVERY'"` must print
   `8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e`. After Odin, run
   `restore-after-hang.sh` once more. It finds RECOVERY normal, and its journal check shows
   anything still open (`--status` shows it without writing).
5. On the PC, delete `modem-m1-r8/run-*/recovery.img` if one was left. `restore-after-hang.sh`
   removes the staged phone copy.
   - (R17b, R18) **Interrupted after the reboot request** (a `RECOVERY MAY BE ARMED: ...` line
     that says `the trial reboot <id> was launched on boot <boot>: run sheet, 'Interrupted after
     the reboot request' ...`, exit 3). The trial image may still be in RECOVERY, and the reboot
     into it may still come. (`restore-after-hang.sh --reboot-first` interrupted in the same way
     names its own normal reboot and what to run next.)
     1. Wait until window 1 has exited.
     2. Read `bash /c/Users/Patrick/tools/restore-after-hang.sh --status`.
     3. Then act on the phone's state:
        - **It is back on 4.9 with a NEW boot id** (the trial ran, or the phone was restarted):
          run `restore-after-hang.sh`. It confirms the reboot and restores.
        - **Boot `<boot>` is still up and the journal shows `reboot-pending`:** run
          `restore-after-hang.sh --reboot-first <id>`. It reboots to the system, not into the
          trial image, then restores.
        - **The phone is in the trial (no adb) or hangs:** the owner steps ("M1: owner, if the
          phone hangs"), then `restore-after-hang.sh`.
     4. Report it like any interrupted run.
6. Report it with the run's logs. M1 counts as failed.

### M1: verdict (R11, corrected in R12: the authoritative checklist)
This checklist is **the only M1 PASS list**. modem-1.md section 9 "M1" points here and keeps no
copy. The agent judges the run with it after window 1 has printed `RESULT: rc=0; RECOVERY not armed
(verified by the final verdict below)` and, last, `RECOVERY restored (verified 8763860c…)`. The result is one
of **FAIL**, **INCONCLUSIVE**, **PASS** or **PASS with findings**. Telephony behaviour (the
framework and rild's radio traffic) never decides it: it is recorded under "M1: recorded
observations" below.

**Evidence sources** (the "Source" column):
- **Ks**: the serial capture's kmsg records in `serial-ready.bin`
  (`<pri>,<seq>,<uptime_us>,<flags>;<text>`). cbd logs into kmsg (`mif : cbd: ...`), so cbd's
  lines are kernel records.
- **Kd**: the kmsg dumps `m1-adb*/kmsg-NN.txt` of every series, **verified for the same boot**:
  the series' `summary.txt` identity line shows `model_ok=1` and a boot id, and the dump shares at
  least one record with Ks (same seq, same uptime, same text). A verified Kd does two things:
  - it fills Ks sequence gaps;
  - (R12 S47) it **extends kernel coverage beyond the last Ks record**. Its records with higher
    sequence numbers are the same boot's and count as observed, up to the dump's last record. This
    applies when the serial capture ends or loses its tail before the end of an interval, and only
    for records the dump actually holds.
  Kd holds no logcat.
- **L**: the serial capture's logcat `L;` frames (wall clock; all buffers).
- **Sm**: the samples `m1-adb*/sample-NN.txt` with `usable=1` in `dumps.log`, as summed up in
  `summary.txt`.
- **Pt**: `first-return-pmsg.bin`, the pstore tail: console kernel records `[<uptime>] <text>` of
  the boot's last ~30 s. In M0 r8 it ran from 574.39 s to `reboot: Restarting system` at 602.28 s.
  - It is the same boot only when one of its records equals a Ks record with the same uptime and
    text (in M0 r8: the teardown line at 577.189957).
  - It holds console kernel records only (KERN_ERR such as `mif_err` is included), so it never
    proves logcat coverage.
- **W**: window 1's log (the wrapper and `run-trial.sh`).

**Markers and times** (each is a record written independently of what it brackets):
- **T_pid1:** PID1's timer start, `uptime - elapsed_ms` of any `crownlte-diag: alive
  elapsed_ms=<n>` heartbeat. In M0 r8 that was 2.19 s, matching the `default restart planned after
  600s ...; container SIGKILL at 575s` line at 2.190559 s.
- **T_launch:** `crownlte-diag: ROMRAM container outer_pid=<p> started at <ms> ms; SIGKILL at 575 s;
  restart at 600 s`; M0 r8: 36.024 s. Nothing of Android, so no cbd or rild, runs before it.
- **T_boot_off:** `IOCTL_MODEM_BOOT_OFF`.
- **T_on:** `state changed (BOOTING -> ONLINE)`.
- **T_td:** `crownlte-diag: ROMRAM deadline teardown outer_pid=<p> SIGKILL errno=0 (kills whole PID
  namespace)`; M0 r8: 577.190 s = T_pid1 + 575 s.
- **T_reap:** `crownlte-diag: ROMRAM container reaped outer_pid=<p> ... signaled=1 signal=9 ...
  namespace gone; no retry`; M0 r8: 578.542 s.
- **T_end:** `reboot: Restarting system`, the boot's last kernel record (Pt); M0 r8: 602.284 s.
- Kernel times are uptime; L times are wall clock. Convert them with the heartbeat offset (clock
  rules under "M1: recorded observations").

| ID | Requirement (exact lines as in LOG49 unless stated) | Source | Interval, timing (start marker → end marker) | LOG49 |
|---|---|---|---|---|
| C1 | `discovery (read only): G-CP armed, ds_detect 1, board_rev 28, CP memory map table found (warm)` (`absent (DT sizes)` after a cold boot); the discovery snapshot lines as M0 #6-#9; `mcu_ipc ...: armed (G-CP): writes allowed, irq <N>, wakeup`; `mif_sipc5: --- G-CP ARMED (trial DTB)` | Ks/Kd | the boot's first record → T_launch | - |
| C2 | **the barrier, before CP power**, in this order, these three records only: `modem: NV guard ok: nv_data.bin passes rild's NV check (RIL compatibility)`, `modem: NV reference ok: nv_data.bin equals the 4.9 reference (size and sha256); RADIO may be exposed`, `modem: RADIO RAM copy on read-only loopN ... bytes=<n> sha256=<h>` (the same `<h>` on every M1 run) | Ks/Kd | the boot's first record → the C6 `shmem_security_request: mode=2` line (CP power); all three before it | - |
| C3 | cbd `start_shannon310_boot: NV validation done` (not `TIMEOUT`) and `prepare_boot_args: NV(/mnt/vendor/efs/nv_data.bin) opened` | Ks/Kd (cbd) | T_launch → C6 | 918, 928 |
| C4 | cbd `toc[1].name = BOOT ... size=0x00001e40`, `MAIN ... m_off=0x40010000 size=0x02410ec0`, `VSS ... size=0x0055ce10`, `NV ... size=0x00100000` | Ks/Kd (cbd) | T_launch → C6 | 924-927, identical |
| C5 | `shmem_ioctl: get srinfo:umts_boot0, size = 4092` | Ks/Kd | T_launch → C6 | 935 |
| C6 | `shmem_security_request: mode=2, size=0x0, addr=0x0, cp_base_addr=0xf0000000`; `PMUCAL: raw_read RESET_SEQUENCER_STATUS = 0x00000000`; `CP first Init!`; `smc_write CP_CTRL_NS = 0x002016a2`; `smc_write CP_CTRL_S = 0x00000008`; `RESET_SEQUENCER_STATUS = 0x00000005`; `INTERRUPT_SET_PENDING = 0x10000000`; `return_value=0x0000000b(CP_NOT_WORKING)` | Ks/Kd | T_launch → T_td (before C7; its time is recorded) | 943-955, identical values |
| C7 | the four `xmit_bin` stages BOOT, MAIN, VSS, NV (m_off 0, 0x10000, 0x7900000, 0x4900000), no refusal line | Ks/Kd | C6 → C8 | 959, 961, 1110, 1135 |
| C8 | `BOOT window unmapped before the secure-boot SMC`, `mode=0, size=0x1e40, addr=0x2410ec0`, `return_value=0x00000000(CP_NO_ERROR)` | Ks/Kd | CP_NO_ERROR **within 1 s** of the `mode=0` line | 1141-1162 (130 ms) |
| C9 | `IOCTL_MODEM_ON`, `Dual SIM detect = 2`, `sys_rev:28, ds_det:1 (0x4700)`, `__raw_readl(AP2CP_CFG): 0x00000000` then `0x00000001`, `CP_CPU will work right now!!!` | Ks/Kd | C8 → T_boot_off | 1221-1229 |
| C10 | `IOCTL_MODEM_BOOT_ON`, `state changed (OFFLINE -> BOOTING)`, `cp_status=1` | Ks/Kd | C9 → T_boot_off | 1275-1280 |
| C11 | `IOCTL_MODEM_DL_START`; cbd `OK!! resp 0xA00D == exp`, `OK!! resp 0xAF00 == exp` | Ks/Kd | C10 → T_boot_off | 1283-1293 |
| C12 | `IOCTL_MODEM_BOOT_OFF` (T_boot_off), `smc_write CP_CTRL_NS = 0x002016a2` (4.9 printed 0xc02016a2 here: no drift on 6.12) | Ks/Kd | C11 → T_on | 1295-1299 |
| C13 | `INIT_START <- ss360ap`, `PIF_INIT_DONE -> ss360ap`, `CP_START <- ss360ap`, `state changed (BOOTING -> ONLINE)` (T_on) | Ks/Kd | T_on **within 15 s** of T_boot_off (T_boot_off → T_boot_off + 15 s) | 1418-1472 (1.1 s) |
| C14 | `Clear CP boot log`; cbd `Boot up process done!!!` | Ks/Kd | T_on → T_td (times recorded; no bound is validated) | 1478, 1500 |
| C15 | `write_clk_table_to_shmem`: `TABLE_COUNT[1]: 14`, `[2]: 21`, `MIF: CP table = 6.12 devfreq levels (8) instead of ECT (11)`, `TABLE_COUNT[3]: 8`, INT count as 6.12; `umts_ipc1->INIT_END->ss360ap`; `umts_ipc0` and `umts_rfs0` opened | Ks/Kd | T_on → T_td (times recorded; no bound is validated) | 1505-1580 (MIF 11) |
| C16 | **stable**: no `CP_FAIL`, `CP_WDOG`, `CRASH_*`, SError, `Internal error`, `Unable to handle`, `Kernel panic`, and no `state changed` line after T_on (the defining `state changed (BOOTING -> ONLINE)` at T_on itself is exempt) | Ks, gaps filled and the tail extended by Kd | **(T_on, T_td]**, fully observed (R13 S54) | - |
| C17 | `modem-check[boot]` and `modem-check[late]` PASS lines with every sub-line: the RADIO node `by-name/RADIO: block node 7:N mode 440 root:radio ... ro=1`, EROFS on both aliases, `NV fallback lines ...: 0`, `modem_state` ONLINE at late | Ks/Kd | T_launch → T_td | - |
| C18 | (R12 S48) **mailbox rate and ONLINE**, from Sm: (1) at least two usable samples with `modem_state=ONLINE`, the later at uptime 300 s or more (the five-minute sample); (2) each usable sample has an actual `mcu_ipc` row; (3) consecutive samples carry the same boot id (the identity check), increasing uptime and a nondecreasing mcu_ipc count (else `invalid pair`); (4) every interval between consecutive usable ONLINE samples counts, and every one of them is below 1000/s (any interval at 1000/s or more is a FAIL) | Sm | T_on → T_td (the samples' own uptimes) | - |
| C19 | NV watch: `modem-check[nv] nv watch started` and numbered `nv poll <n>: NV fallback lines 0` lines, the last **within 60 s** before T_td; no `modem-check[nv] FAIL` | Ks/Kd | T_launch → T_td | - |
| C20 | **NV scan** (R12 S46): zero NV fallback strings (section 10.1 list, the `NV_FALLBACK` list of `modem-check.sh`), counted and never printed. Scan every source: Ks, L, every Kd of every `m1-adb*` series, and Pt. **Any hit is a FAIL.** Coverage is proven separately for the two parts. **C20-K** (cbd's strings, kernel records): Ks/Kd/Pt rules over T_launch → T_reap. **C20-L** (rild's strings, logcat) PASSes when (i) there is no fallback hit anywhere, (ii) logcat coverage is complete per the capture-loss rules from T_launch to the last forwarded `L;` frame, and (iii) that last frame is **within 2.0 s of T_td** (converted with the heartbeat offset); the measured tail is recorded. A tail over 2.0 s is INCONCLUSIVE. See the note below the table | Ks, Kd, L, Pt | **T_launch** (independent: before cbd or rild can run) → **T_td** (L) / **T_reap** (kernel) | DESIGN 3.1 |
| C21 | **the scheduled teardown succeeded**, for the same `outer_pid=<p>`, in this order: T_launch, then T_td `... SIGKILL errno=0 ...`, then T_reap `... signaled=1 signal=9 ... namespace gone`. **T_td = T_pid1 + 575 s ± 1 s** (M0 r8: launch 36.024 s, teardown 577.190 s, T_pid1 2.19 s) | Ks/Kd/Pt | T_pid1 → the first `alive` heartbeat after T_reap | - |
| C22 | **the CP stop at the return, ordered, in the same boot**: `mif: ss310ap_shutdown: +++`, then `CP stopped: reset asserted and confirmed`, then `--- CP stopped` (all `mif_err`, so on the console and in Pt), after T_td and before T_end. Ks, or Pt verified for the same boot. In M0 r8 the shutdown records reached only Pt. **A missing marker is INCONCLUSIVE unless the interval is independently bracketed**: a same-boot record at or before T_td and `reboot: Restarting system` (T_end) after it, both in the same source (Pt, or Ks). With those brackets present and the lines absent, it is an observed unmet requirement (FAIL) | Ks/Pt | T_td → T_end | 4.9 `modem_shutdown` |
| C23 | (R18) window 1's **last** line is the final verdict `RECOVERY restored (verified 8763860c…)`, and the line before it `RESULT: rc=0; RECOVERY not armed (verified by the final verdict below)`. Any other last line means RECOVERY is possibly armed, except for an explicit refusal before owner acquisition | W | end of window 1 | - |

**C20 and the logcat tail (R12 S46), stated plainly.** PID1 forwards logcat continuously, but
whatever logd held after the last forwarded frame is lost at the SIGKILL. In M0 r8 the last `L;`
frame came 0.16 s before T_td; in M0 r7, 0.94 s before. No capture of build-71 observes that tail:
- Kd holds no logcat;
- Pt holds only console kernel records;
- the NV watch's last poll lies up to ~30 s before T_td.
**Owner decision (R12): for build-71 that tail is a recorded, bounded limitation, not an
INCONCLUSIVE.** C20-L PASSes if all three hold:
- (i) no fallback hit anywhere (any hit in any source is a FAIL);
- (ii) logcat coverage is otherwise complete per the capture-loss rules, from the independent start
  marker T_launch to the last forwarded `L;` frame, with no unresolved `cache_dropped` increase
  (rule 5, R13 S58);
- (iii) the last forwarded `L;` frame is within **2.0 s** of T_td, converted with the heartbeat
  offset. **Record the measured tail length in the verdict.** A tail over 2.0 s is INCONCLUSIVE.
Rationale: the NV guard and the NV reference barrier protect `nv_data.bin` independently of this
scan (the EFS copy is read-only, and RADIO is exposed only when the file equals the 4.9
reference), and the observed tails were 0.16 s (M0 r8) and 0.94 s (M0 r7). C20-K is unaffected.
The vehicle change that would remove the limitation, (b) in the R12 decision, is modem-1.md
section 10, item 13, for the next ramdisk rebuild.

**FAIL list** (confirmed failures; each found in any source, with Kd/Pt verified for the same
boot):
- a non-zero wrapper status, or a last line other than `RECOVERY restored (verified 8763860c…)`
  (`RECOVERY MAY BE ARMED`, no final verdict: restore first);
- `M1 DID NOT RUN` (rc 4) or `M1 FAILED` (rc 5): M1 did not run or was not captured (`M1
  INDETERMINATE`, rc 6, is not a PASS either: whether the trial ran is unknown; R14: nor is rc 3
  with `TRIAL INDETERMINATE`, where RECOVERY is not restored);
- `modem: NV reference FAIL (<reason>)` or `modem: NV guard FAIL` (the stage ended; no CP boot);
- `CP init failed (...): secure-boot SMC skipped`; `CP stop FAILED`, `--- CP stop FAILED: CP
  possibly powered at reboot` or `CP reset FAILED`;
- an SMC error code other than 0xb at mode 2;
- an SError (protected memory touched), a kernel abort/oops or a kernel panic;
- a CP_FAIL/CP_WDOG/CRASH at any time from T_launch on (during the boot too), or a CP crash loop;
- (R13 S54) any `state changed` line in **(T_on, T_td]**. The boot transitions before and at T_on,
  `OFFLINE -> BOOTING` (C10) and the defining `BOOTING -> ONLINE` (C13), are required, not
  failures;
- a mailbox interrupt storm: any interval between consecutive usable ONLINE samples at 1000/s or
  more (`WARN mcu_ipc interrupts` in `dumps.log`);
- any `modem-check[...] FAIL`, any NV fallback string found in any source, or a blind NV watch.

**Order of decision** (Sol R6 S41):
1. **A confirmed failure decides first:** any FAIL-list line makes M1 a FAIL.
2. **An observed unmet requirement** makes M1 a FAIL. This means a checklist item whose own
   interval is fully observed between its markers and whose requirement is not met: a line
   missing, a wrong value, a timing bound exceeded, or a wrong order. It is a FAIL even when
   another item is INCONCLUSIVE.
3. **Insufficient evidence:** otherwise, any item whose requirement is not shown and whose
   interval is not fully observed makes M1 **INCONCLUSIVE**. A positive line that is shown counts
   even when other parts of the capture were lost. A negative item (C16, C20) over a not fully
   observed interval is INCONCLUSIVE.
4. Otherwise M1 is a **PASS**, or **PASS with findings** when "M1: recorded observations" lists a
   finding (a framework restart after ONLINE always is one; Sol R6 agreed).

**Capture-loss rules (R11 S40, R12 S47).** Each item is judged over its own interval, between the
start and end markers in the table. It is fully observed only when all of these hold:
1. **Both markers present** as whole records, in a source independent of the item. A truncated
   capture can be gap-free inside and still end early.
   - For kernel records: the start marker, and the end marker or a whole later record, in Ks or a
     verified Kd (rule 6). An interval ending at T_td also needs T_reap or a later `alive`
     heartbeat.
   - For L frames: a whole L frame at or before the start, and a whole Ks record after the end.
     The serial stream is one FIFO, so a later Ks record shows the stream went past the end.
2. **No internal gap.**
   - Kernel: every kmsg sequence number between the markers is present, in Ks or in a verified
     Kd.
   - L: the mirrored `crownlte-diag: alive elapsed_ms=<n>` heartbeats (every 15 s, kmsg and L) are
     all present as L frames, and the time-sorted L frames have no gap over 30 s.
3. **Valid frames.** Every line of the capture inside the interval is a whole kmsg record or a
   whole `L;`/`P;` frame. A malformed or spliced line is a cut: the span from the last whole
   record before it to the first whole record after it is lost.
   - Kernel records in a lost span are recovered only from a verified Kd, by sequence number.
   - L frames in a lost span are lost.
4. **Unassignable loss is uncertainty.** A loss whose span cannot be bounded by whole records on
   both sides makes every item whose interval it could touch INCONCLUSIVE.
5. **`cache_dropped` is only a lead.** build-71 counts every evicted byte, whether already sent or
   not (`romram-cache.h`). An increase means: look for cuts, sequence gaps and missing mirrored
   heartbeats before the heartbeat that reported it.
   - If one is found, rules 3-4 apply.
   - If none is found:
     - for kernel items, record the increase as eviction of bytes already sent. The kmsg
       sequence numbers still prove continuity;
     - (R13 S58, R14 S70) **for C20-L the increase is unresolved.** A cut at an exact frame
       boundary leaves no malformed line: `romram-handshake.h` marks a gap with a newline only
       when the stream is mid-line.
       - So **every** increase that could overlap C20-L's interval makes C20-L **INCONCLUSIVE
         (unresolved `cache_dropped` increase)**. That includes increases reported after the
         interval, since the cache drops its oldest unsent bytes and those may be the interval's.
       - Every increase reported at or after T_launch counts, up to the end of the capture.
       - It is cleared only when the affected span is **independently bounded** outside T_launch
         → the last forwarded `L;` frame: whole records on both sides of the cut, with continuous
         kmsg sequence numbers and the mirrored heartbeats around it, all outside that interval.
6. **Same boot only.**
   - Kd counts only when verified (above). It fills kernel sequence gaps and extends kernel
     coverage past the last Ks record, up to its own last record.
   - Pt counts only for kernel records, when verified. Its records are console output without
     sequence numbers, so Pt brackets an interval (C22) but cannot prove that no record is
     missing between two of its records, except for messages at console level as the CP stop
     lines are.
7. **Clock step:** a heartbeat offset spread over 100 ms inside an interval judged in wall time
   leaves that interval not fully observed.

**Record:**
- the NV reference verdict; the RADIO copy sha256;
- the SMC return codes and their times;
- T_pid1, T_launch, T_boot_off, T_on, T_td, T_reap, T_end;
- `mode=0` → CP_NO_ERROR, and T_boot_off → T_on;
- `NV validation done` or `TIMEOUT` (cbd);
- each `m1-adb*/summary.txt` (identity, stop reason, valid dumps, usable samples, valid and invalid
  intervals, highest rate, coverage gaps, `cache_dropped` leads);
- C20-K's coverage, and C20-L's last forwarded frame against T_td: **the measured tail length**
  (2.0 s at most for a PASS);
- every INCONCLUSIVE item with its interval and the lost span.

### M1: recorded observations (R10; telephony, judged by a human after the run)
These are recorded for the owner's review. They **cannot make M1 a PASS** (only the checklist
C1-C23 can) and they do not make it a FAIL; any finding turns a PASS into **PASS with findings**. Never
print SIM identifiers (ICCID, IMSI) or phone numbers from these lines: record the fields named
below, counts and times.

**O1. Framework restarts after ONLINE, recorded prominently** (at the top of the report, with
times): any system_server or zygote restart between T_online and the teardown (`Runtime
aborting`, `Exit zygote because system server ... has terminated`, `system_server` start lines
after boot), F1 signature or not (the F1 rule at the top of this section names its lines). Always a
finding. RIL lines between such a restart and the first RILJ line of the new phone process belong
to the restart, not to the radio.

**O2. Radio availability per phone.** Pattern (extended regex on the `L;` frames; `[`/`]`
escaped as shown):
`RILJ    : \[UNSL\]< UNSOL_RESPONSE_RADIO_STATE_CHANGED radioStateChanged: ([012]) \[PHONE([01])\]`
(0 OFF, 1 ON, 2 UNAVAILABLE; M0 r7 PHONE0 35 / PHONE1 35 lines, r8 30 / 32, value 2 only). Record
per phone: T_avail = the first value 0 or 1 after T_online, every later return to 2, the last value
before the teardown. Do not use `RILC    : radioStateChangedInd: radioState <n>` (the vendor RIL
client: r7 shows value 1 while RILJ says 2) or the `radioState=` lines of other classes. Findings:
a phone that never becomes available; a return to 2 on the populated phone.

**O3. Populated slot** (owner D11: SIM in tray slot 1; expected slot index 0 = `[PHONE0]`).
Mapping evidence in M0 r7/r8: `PhoneFactory: Creating Phone phoneId = 0` and `= 1`;
`UiccController: Adjusting numPhysicalSlots for firstApiLevel = 27 based on mCis.length` (no
slot-mapping HAL: slot index = phoneId = `[PHONE<n>]`). (S31) The populated slot is identified
**only from positive SIM-presence evidence tied to a phone id, independent of radio
availability**: `ImsStack: [s<n>] SIM: updateSimState: cardState=<X>` with X other than `INVALID`
and `ABSENT`, and `SlotState :: slotId=<n>` with a `simState` other than `ABSENT` (in M0 both slots
show `cardState=INVALID` / `simState=ABSENT`, the SIM is never read without a CP). A phone that
becomes available is not thereby populated. Record P (and the field values, not the identifiers).
Findings: no populated slot, two, or P other than 0.

**O4. ALLOW_DATA storm and settling.** Patterns (RILJ only, phone-tagged; one line per request or
reply):
- request: `RILJ    : \[([0-9]+)\]> ALLOW_DATA allowed = (true|false) \[PHONE([01])\]` (M0 r7
  PHONE0 45,408 / PHONE1 41,211; r8 53,096 / 49,400);
- failed reply: `RILJ    : \[([0-9]+)\]< ALLOW_DATA error ([0-9]+) \[PHONE([01])\]` (`error 1` =
  RADIO_NOT_AVAILABLE; r7 45,379 / 41,187; r8 53,079 / 49,377, all `error 1`);
- success reply (S32: one or more blanks before the phone tag, e.g. `ALLOW_DATA  [PHONE0]`):
  `RILJ    : \[([0-9]+)\]< ALLOW_DATA +\[PHONE([01])\]` (not yet seen: M0 never succeeds).
- Not used: the untagged `RilRequest: [<serial>]< ALLOW_DATA error: ... RADIO_NOT_AVAILABLE`
  duplicates (r7 86,623, r8 102,496).
- (S35) RIL serials wrap modulo 10,000 (r8 sent over 100,000 requests), so a serial alone does
  not identify a request: pair each reply with the most recent earlier unanswered request with
  the same serial, the same `[PHONE<n>]` and the same process (the pid of the `L;` frame), going
  through the frames in time order. A reply with no such request, or a reply line matching
  neither reply form, is "unclassified".
- Record per phone: requests, failed and successful replies before and after T_avail + 5 s
  (requests classified by their own time, not by when the reply came), the last failed reply,
  the largest number of failed replies in any 60 s window after T_avail + 5 s, requests without a
  reply before the teardown, unclassified lines. Findings: failed replies on the populated phone
  for requests sent at or after its T_avail + 5 s; a sustained storm on either phone (10 or more
  failed replies in a 60 s window after T_avail + 5 s; M0 ran thousands a minute per phone);
  unclassified lines.

**Clocks.** `L;` times are wall clock; kmsg times are uptime. Convert with the heartbeat PID1
writes to kmsg every 15 s and logd mirrors into the kernel buffer: `crownlte-diag: alive
elapsed_ms=<n> ...` is a kmsg record `14,<seq>,<uptime_us>,-;...` and an `L;<wall> 0 0 I
crownlte-diag: alive elapsed_ms=<n>` frame. For every pair with the same `elapsed_ms`, offset =
wall - uptime. Worked on M0 r7: 39 mirrored pairs, offset 38121.873-38121.874 s (spread 1 ms);
`modem-check[late] PASS` at uptime 346.211 s and wall 10:41:08.085 (38468.085 s of the day) gives
38121.874 s; the teardown at uptime 577.192 s is wall 10:44:59.065, and the last `L;` frame
(10:44:58.128) is 0.94 s before it. M0 r8: 35 pairs, 41136.882-41136.883 s. A spread over 100 ms
inside an interval judged in wall time is a clock step (capture-loss rule). The r7 largest sorted
`L;` gap is 8.0 s (10:35:31, during boot; Sol 8.03 s).

**Record for the observations:** T_online, the offset and its spread, per phone T_avail, returns
to 2 and the counts above, P with its field values, every framework restart with its times, and
every capture loss that touches these intervals (an observation over lost frames is reported as
"not observed", not as a finding).
- Note on F1 timing (S27): the M0 r7 abort counts as the M0 F1 finding although the teardown came
  before the zygote exited (crash_dump was still running); the overflow line and the aborting
  stack are what identify it.

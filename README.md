# crownlte ROM-in-RAM initramfs

Initramfs that boots LineageOS 23 from RAM on the Linux 6.12 kernel, without writing to
UFS. It restarts into normal LineageOS after a fixed time.

## Build

```sh
./build.sh <new-build-dir>        # initramfs; needs your SYSTEM/VENDOR/ODM images
./pack-rom-ram.py <pack-dir> ...  # shim + kernel + DTB + initramfs -> recovery.img
```

The scripts use the original build host's paths (`K`, `P`, `SHIM_REPO`, `PARENT`). Edit
them first. Options (`ADB=1`, `ADB_ROOT=1`, `EFS_RO_DIR=`, `MODEM=`) are in `RUN-SHEET.md`.

Do not publish packed images: they can contain your device's EFS data.

## Trial harness

`run-trial.sh` (Windows, Git Bash) flashes a pack to RECOVERY, captures the serial log and
restores RECOVERY afterwards. `rt-op.sh` is the only on-phone writer of RECOVERY and the only
reboot path, `rt-journal.sh` records every step, and `restore-after-hang.sh` restores RECOVERY
after a hang. `PHONE_SERIAL` in these scripts stands for your device's adb serial. The tests
are `*-test.sh` and `*-mutants.sh`.

## Branches

- `main`: PID1 with ADB, EFS read-only copies, sensor hub and audio stages, the modem M0/M1
  vehicle and the trial harness.
- `romram-adb-audio-pid1-sleep`: the sleep vehicle (`SLEEP_OK=1`) used by the int16 sleep trials.
- `tee-r1`: TEE stage R1 (read-only RPMB relay). `tee-t3`: TEE stage T3.
- `panic-harness`: harness for the kernel panic-restart trials. Built and reviewed, not run.

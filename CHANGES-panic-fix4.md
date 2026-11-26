# panic-harness fix round 4 (lead item: the daily BOOT changed), for review

Branch `panic-harness`, on top of 433e520. Brief: `C:\Users\Patrick\tools\BRIEF-panic-harness-fix4.md`.

The owner's daily BOOT changed on 2026-11-25 ~20:25 (Magisk core 30.7 -> 31.1, owner-approved).
New BOOT: sha256 `4588811e3de251a99e4aa93f25a771926b2f0b339c1ecbe2e6a48fcd17b5c0b4`, 57671680
bytes (same size as before), gekko
`/mnt/ssd/host-builds/kernel-upgrade/backups-20261125-boot-magisk31/BOOT.img` (its SHA256SUMS
agrees; the PC copy `tools\magisk-diag\boot-31.1\new-boot-magisk31.1.img` has the same digest).

## Changes

| What | Where |
|---|---|
| staging `rollback\daily-boot.tar` rebuilt: one ustar member `boot.img` = the new BOOT (verified before and after: the member's sha256 is 4588811e...c0b4), owner/group 0, mode 0644; tar sha256 `c18409b310b2d7d5a6b241be152b2db23359aba84118556087f2b8f8e4ba5fde`, 57681920 bytes | staging only (device data, not in git) |
| staging `rollback\ODIN-ALLOWLIST.txt`: the daily-boot.tar line carries the new tar and member digests, still `BOOT established` (same PIT evidence: 14080 x 4 KiB = 57671680 = the new BOOT's size); a fix4 comment says what changed. No reference to the 20261103 BOOT digest is left. New sha256 `8dc52365cb9c80d3a643dbb9e2586ec3415c3308e9e06e9dfd1a00085a5bd5aa` | staging only |
| the allowlist pin, both copies together | panic-lib.sh `PT_ALLOWLIST_SHA256`; odin-ui.ps1 `$AllowSha256` |

No logic changed (two pin values and two comments), so no mutant runs. Every test uses synthetic
digests and builds its own allowlist; none pins the real value, so no test changed. The pin
agreement check (panic-harness-test.sh, panic-pc-test.sh) covers the two copies.

The packs pack-panic-test-{P0a,P0b,P4}-20261125 carry the old daily_boot_sha256: run-trial.sh now
refuses them (the daily-boot.tar line no longer matches), as it should. New packs come from
pack-panic.py at its fix4 commit (gekko /mnt/ssd/r13-opus, branch panic-a-opus), which pins the new
digest.

## Tests

- panic-harness-test.sh (fast suite, gekko): PASS 449 checks.
- run-trial-test.sh, panic section (RT_PANIC_ONLY=1, gekko): PASS 108 checks.
- panic-pc-test.sh (PC, Git Bash + Windows PowerShell 5.1, incl. odin-ui-guitest.ps1 29 cases): PASS 32 checks.

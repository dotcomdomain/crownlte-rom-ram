# panic-harness round 1 (design r8 Part A harness), for review

Branch `panic-harness` from `modem-m0m1` e2c4863. Spec: `C:\Users\Patrick\tools\panic-restart-design-r8.md`.

## Spec item -> code

| Spec | Where |
|---|---|
| A3.4 item 2: `exec reboot-recovery <id> <boot> <rsha> <bsha>`: flushbufs + O_DIRECT reads of RECOVERY and BOOT under the lock, both before either is compared, `failed reboot-recovery slot-check`; `<5>rt-boundary <id>` to /dev/kmsg, exactly one dmesg line ending in it, else `failed ... boundary`; all before `start`; `verify` boot line | rt-op.sh `c_exec` reboot branch, `bootslothash`, `c_verify`, arg parsing (0 or exactly 2 digests) |
| A3.4 item 3, A6 S4: BOOT = daily_boot_sha256 in the preflight, after the flash, in the final fenced verify | rt-journal.sh `rtj_verify` (`RTJ_BOOTPIN`, both verify calls' boot line), run-trial.sh (`RTJ_BOOTPIN=$PT_DAILY`, own BOOT read after the flash), `rtj_verdict` BOOT line, `rtj_restore` stops rewriting RECOVERY when only BOOT fails |
| A6 S4: refuse a pack without daily_boot_sha256; manifest recovery_sha256 = expected digest | panic-lib.sh `pt_check_manifest`; run-trial.sh panic preflight (expected digest required) |
| check-panic-pack.sh `--step S` on gekko, refuse on FAIL | panic-lib.sh `pt_check_pack` + `PT_REMOTE`: private /dev/shm dir, this pack's bytes uploaded, DTB taken from the loader by dtb_sha256, checker from git at 6f42e71f7 checked by sha256 7b7c08f0, ledger names as empty files, reviewed waiver |
| A10 preflight: refuse while daily-boot.tar / ODIN-ALLOWLIST.txt missing or failing its hash; mapping established | panic-lib.sh `pt_check_artifacts` (allowlist pinned by sha256 `PT_ALLOWLIST_SHA256`, both tars: tar sha256, one member, name, size, member sha256; daily member = manifest daily_boot_sha256) |
| A8.4 reservation `[IO.File]::Open(path,'CreateNew')`, binding line, flushed | panic-ledger.ps1 (reserve/append, Flush($true), read-back); panic-lib.sh `pt_reserve`/`pt_ledger` (and a bash read-back); never creates the directory |
| A3.5 arm command, A8.4 per-write command, outcomes, exit 90-94, no retry, one write per boot, P8 exception | panic-lib.sh `pt_arm_script`, `pt_slot_sha_fn`, `pt_fire_script`, `pt_classify_arm/fire`, errno table; panic-trial.sh (binding, intent/outcome ledger lines, step plans) |
| A9.3 checks before the trial boot, in the trial, after the return | run-trial.sh `pt_a93_pre`, `pt_after`; panic-trial.sh binding; panic-lib.sh parsers |
| A10.1 E7 W1-W5, classes, two-pass, baseline C0 | panic-e7.pl |
| A10.2 / A10.3 RETURNED and CAUSE | panic-score.pl; run-trial.sh prints it before the final verdict |
| A3.4 item 4, A10.4 odin-ui checked setap/start incl. Auto Reboot | odin-ui.ps1 (+ offline `verify`, `check`) |

## Interpretations and deviations (each listed in the report)

1. A0 acceptance, owner present, nothing attached: the operator asserts them in `PANIC_CONFIRM` (all three tokens); run-trial.sh refuses otherwise.
2. A10.3 row 7's "binding failure, exit 90/91 or a refusal not planned -> INCONCLUSIVE" is applied before the A10.2 items; "refusal not planned" = an arm refusal in a step that arms (P0b, N1, N2, P1, P4). A P0a/P8 refusal with another errno stays an A10.2 FAIL item.
3. N1's second write is sent only after the first returned the confirmed errno 22 (stricter than "each with its own boot_id check"; an unconfirmed `px` could leave the one-shot unconsumed and `p1` would fire).
4. A10.3 definite refusal = `failed <reason>` for the dispatch id on the same boot (literal). A withdrawn/cancelled/rejected dispatch counts as a request: run-trial.sh follows 4.9 until T_disp + 6 min (row 1a) before its usual exit 4. rt-journal rc 2 (never launched) is scored as row 1 "not launched".
5. "Back on Lineage" = the 4.9 adb transport online, then a new 4.9 boot id and kernel 4.9.*; T_back = the first online poll (10 s granularity). A return run-trial.sh did not establish is INCONCLUSIVE "unresolved", never rows 8/9.
6. E2 "trial lines" (last trial line) = lines with `trial panic reset: ` or `panic-test: `.
7. Row 1a handoff pass (carried to this review): RST 20000000, INF3 12345670, `setting REBOOT_MODE to 0`, no `recovery set!`, any INF2 (4.9's orderly reboot writes INFORM3 0x12345670, RE doc section 2). The handoff window is evaluated by hand after the closure (`panic\e7-handoff.txt`).
8. E7 W2: lines that are neither kernel- nor sboot-format before the first sboot line are allowed (4.9 continuation lines); after it they are continuation lines of sboot.
9. A10.2 "E7 two-pass" uses RETURNED's rule (W1-W4 pass, W5 not failing); the row 3 P0x exception requires W1-W5 all passing, as written.
10. The in-trial half is a separate tool (panic-trial.sh, like modem-m1-dumps.sh), started at "capture ... + reboot recovery"; transport romram-adb.ps1 + `adb root` with identity checks before and after. The trial adbd's root and `/dev/block/<DEVNAME>` nodes are hardware items for P0a.
11. check-panic-pack.sh gets the reviewed S1 waiver `drivers/cpuidle/cpuidle-exynos9810.c:e9810_restart_nb` (lead decision; without it every series pack fails S1). Pinned in panic-lib.sh.
12. A9.3 "only the UFS LUNs": sda..sde (backup-full 2026-11-05) and their partitions, plus loop, ram, zram, dm; anything else refuses.
13. PARAM env read on 4.9 as `tar -xOf /dev/block/by-name/PARAM adv-env.img | od -An -tx4 -v -j 1024 -N 116` (29 words; only env[0,2,4,0x1c] printed) [hw: P0a].
14. odin-ui.ps1's BL/CP/CSC and option-box IDs are empty until the status dump: check/start refuse.
15. Test hooks (leave unset): PANIC_ALLOWLIST_SHA256, PANIC_BRIGHT_MEMBER_SHA256, PANIC_T6, PANIC_DEVROOT, PANIC_SSH, PANIC_GEKKO, PANIC_ROLLBACK, PANIC_LEDGER_DIR, PANIC_CHECKER_SRC, PANIC_TRIAL_*.

## Tests

- panic-harness-test.sh (fast, gekko/WSL/Git Bash): E7 fixtures, every A10.3 row and the A10.2 items of every step, panic-lib, the device commands executed on a fake device tree, panic-trial.sh end to end against a fake trial adb.
- run-trial-test.sh: the existing suite unchanged, plus a PANIC MODE section (mock phone with BOOT, /dev/kmsg, dmesg, last_kmsg, PARAM, fake gekko ssh); `RT_PANIC_ONLY=1` runs only that section.
- panic-pc-test.sh (PC only): panic-ledger.ps1 and odin-ui.ps1 offline checks with real PowerShell.
- panic-harness-mutants.sh (fast suite); run-trial-mutants.sh gained the panic mutants and `MUT_TEST_ENV`.

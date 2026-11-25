# panic-harness fix round 2 (Sol harness R2 on 103fefb), for review

Branch `panic-harness`, on top of 103fefb. Brief: `C:\Users\Patrick\tools\BRIEF-panic-harness-fix2.md`.
Spec: `C:\Users\Patrick\tools\panic-restart-design-r8.md`.

## Non-panic runs (18f) unchanged

`git diff 103fefb -- run-trial.sh rt-op.sh rt-journal.sh restore-after-hang.sh`: rt-journal.sh and
restore-after-hang.sh are untouched. Outside panic-only functions and `[ -n "$PSTEP" ]` blocks the
only change is `; E2RC=$?` after the first-return pmsg `ab` call (the status is kept; nothing reads
it without `--panic-step`). rt-op.sh: `bootread` runs only for `exec reboot-recovery` with both
digests (panic); without them `c_exec` is 103fefb's (plus `HB=; HBWHY=`). legacy-noslot and the whole
non-panic run-trial-test.sh section pass unchanged.

## Findings (Sol R2 numbering) -> code

| # | Fix | Where |
|---|---|---|
| 1 | exec reboot-recovery reads BOOT FIRST, before taking the lock, in a child with fd 9 (the lock) closed, waited for at most `BOOTWAIT` (60 s); RECOVERY is still read under the lock after admission, then both are compared. A hung or failed BOOT read: `<id> failed reboot-recovery slot-check` (diag `boot=timeout`), nothing requested; the PC sees a definite refusal (row 1), says "BOOT UNVERIFIED ... do not start the trial", restores RECOVERY automatically (the lock is free) and pins BOOT again at the end. Closest safe form of A3.4 item 2's "under the lock": no rt-op op writes BOOT (A3.4 trust boundary), so the lock never fenced BOOT; the read stays inside the op, before `start`, both digests before either is compared | rt-op.sh `bootread`, `c_exec`; run-trial.sh `refused_reboot` |
| 2 | at the deadline, a fresh poll first; 4.9 still answering with BOOT0 (latest poll; PT_SAME is per poll now) is A10.3 row 1a: "NO force restart", the capture is stopped at once and the run goes to the row 1a follow and the fenced handoff | run-trial.sh `pt_seen_back`, `pt_dl_note`, capture loop |
| 3 | `pt_dl_note` decides from T_back vs the deadline (late first sighting: "first seen back at ..., after it", no force restart), whichever loop or order saw it, and runs after every poll and once more after the loops; T_back only from `pt_seen_back` (new boot id + `sys.boot_completed` 1 + 4.9); none: `back=0` with `t_unseen` (end of the polling; the scorer says "not back" only for deadlines up to it). Panic mode's boot_completed wait is `PT_BOOTC` (600 s; the test shortens it) | run-trial.sh fallback after BOOT1, `back=0` exit; panic-score.pl `back_state` |
| 4 | the verdict record carries `after <sha256 of panic/after-checks.txt, or -> dir <trial dir>` (trial dir: absolute, `[A-Za-z0-9._/+@-]`, refused otherwise); `pt_gate` keeps the LATEST P0a record (the PASS that opened the gate) and, for P1/P4, refuses unless it names a baseline whose file still has that sha256 and a readable value for every compared key; run-trial.sh copies it to `panic/p0a-after-checks.txt` (re-checked; the second gate must name the same one); the scorer compares only with that copy and only with the recorded sha256 (`p0a_after`). `PANIC_P0A_DIR` removed | panic-lib.sh `pt_record`, `pt_gate`, `pt_baseline_ok`, `pt_after_readable`; run-trial.sh preflight/before the reservation/`on_exit`; panic-score.pl `after_equal` |
| 5 | `pt_final_pair`: boot id read, fenced RECOVERY verification (`rtj_final`) and BOOT pin (`bootsha`) on that id, boot id read again; a change or unreadable id: once more, then unbound (recovery_verified 0, boot_final unbound: exit 7 when the 18f verdict verified RECOVERY). Facts final_pair/final_boot; boot_evid_end after the after-checks. PASS needs final_pair bound and boot_seen = boot1 = boot_evid_end = final_boot. The 18f final verdict (printed last) is unchanged | panic-lib.sh `pt_final_pair`; run-trial.sh `on_exit`, return block; panic-score.pl `a102` |
| 6 | row 1a: "no trial boot" needs a whole E2 (pmsg transferred and readable); otherwise "unresolved"; the pack's nonce in a whole E2 counts as a trial line without the token | panic-score.pl row 1a |
| 7 | `pt_usb_sh`: absence only from successful listings: `/sys/bus` is listed (must name `platform`), no `usb`: `@usbabsent usb`; else `/sys/bus/usb/drivers` is listed and only a driver it names is listed in turn; any failed listing is `@usbfail`; no `-e`/stat tests; `set -f` while splitting names | panic-lib.sh `pt_usb_sh` |
| 8 | the first-return pmsg transfer's status is kept (`E2RC`): a failed command is no evidence whatever its hash; `/proc/driver/rtc` `alrm_time` and `alrm_date` recorded and compared with P0a's (shapes `hh:mm:ss`/`yyyy-mm-dd`, `*` allowed) | run-trial.sh return block, `pt_after`; panic-score.pl `readable`, `after_equal` |

Also: panic-score.pl takes PANIC_T6/T3/T15 like panic-lib.sh (the host test shortens them so that
the run's polling and the scoring agree; unset = 360/180/900).

## Tests

- panic-harness-test.sh: fix2-score (baseline copy/sha/old p0a_dir, RTC time/date, one-boot facts,
  row 1a without E2 / nonce in E2, t_unseen), lib-record/lib-gate (record format, P1 baseline: none,
  stale, unreadable, gone, latest P0a), fix2-usb (pt_usb_sh on a fake sysfs: no bus, clean, bound,
  untraversable drivers dir, unlistable drivers/driver//sys/bus, no platform, no globbing; dash).
- run-trial-test.sh: fix2-boot-hang, fix2-boot0-capture, fix2-late-seen, fix2-bc-never,
  fix2-p1-base (no baseline + PANIC_P0A_DIR, stale, good), fix2-pair-flip, fix2-pair-unbound,
  fix2-pmsg-cmdfail, fix2-rtc-time; row 1a closure whose pmsg command fails; P0a: no BOOT read with
  the lock's fd, the one-boot facts, the record format.
- Mutants: new ones for every new check; the changed functions' existing ones updated.

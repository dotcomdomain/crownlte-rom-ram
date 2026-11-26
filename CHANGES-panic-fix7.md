# panic-harness fix round 7 (Sol harness R5 on a8aaa14), for review

Branch `panic-harness`, on top of a8aaa14; the code is c6a7b2c + 97adaf6 (the pass bound kept). Brief:
`C:\Users\Patrick\tools\BRIEF-panic-harness-fix7.md`. Spec: design r8 A10.3, A10.4.

## The one return record (lead direction)

The restore decision no longer depends on which loop saw the return. `pt_poll` (run-trial.sh:707)
writes the record itself: for a poll of class `other` (a readable boot id that is not BOOT0) it calls
`pt_back_take` (:726), which checks `sys.boot_completed` = 1 and `uname -r` = 4.9.* and, the first
time all of them hold, sets `T_BACK` / `T_BACK_BOOT` and the facts `t_back_seen` / `boot_seen`. Every
poll after the dispatch is a `pt_poll`: the capture loop, the follow, `pt_row1a`'s and `pt_dl_note`'s
own polls, the return wait, the return checks' boot id reads. `pt_seen_back` (:772) is now one poll
plus `[ -n "$T_BACK" ]`. The fix5 flag `PT_FBACK` (set only inside the follow loop) is gone; every
exit path tests `T_BACK`:

- the follow (:660): its loop ends on `T_BACK`; after the loop `pt_row1a` / `pt_dl_note` may poll
  once more, and the follow tests `T_BACK` only after them (return: `follow_back`, the return checks
  and the normal restore);
- the callers: refused request :919, unresolved request :936, the grace skip :944, BOOT0 still there
  after the grace :964, the two BOOT1 branches :1145, :1154, the return wait's end :1080-1083.

## Items -> code

| # | Change | Where |
|---|---|---|
| 1 | Follow's last poll misses the return, `pt_dl_note`'s poll sees it: the follow now ends as a return (T_BACK), the run restores RECOVERY. Also the return wait's end: if `pt_row1a`'s own poll there writes the record, the phone is back (`PT_R1RC`) | run-trial.sh:660-684, :936, :964, :1080-1083 |
| 2 | After a recorded return, an unreadable kernel or boot id in the return checks is read again with its own bound (`PT_BOOTC`, 600 s; every 5 s), never the follow, never UNCERTAIN. Still unreadable at the bound (or BOOT0 read again, an anomaly): `pt_back_exit` exits 3 with UNCERTAIN as it was, so the exit's restore (`on_exit` -> `restore_recovery`) restores RECOVERY once 4.9 answers with a boot id; rt-op.sh still refuses it while a reboot is requested on the current boot (shown by `fix7-boot0-again`). A kernel read as another kernel after a recorded return: exit 3, UNCERTAIN unchanged (restore_recovery checks 4.9 itself). The return checks run at most twice: the follow is entered only while no return is recorded, a second pass only with one, and `pt_back_exit` ends that pass before any follow; 97adaf6 keeps the fix5 `RPASS` bound as well (never reached otherwise; without it the mutant that drops `pt_back_exit` looped until the watchdog) | run-trial.sh:1088-1090, :1115-1162 |
| 3 | A BOOT0 answer is timed by its boot id reply (`PT_PT` taken again after `rtj_bootv`); `none`/`noid`/`other` keep the transport's moment (a transport reply before the deadline whose boot id is not BOOT0 decides nothing; the next poll does) | run-trial.sh:713 |
| 4 | `rah_closure_once` (the fix6 guard, unchanged) runs right after `rtj_own`, under the PC owner lock and before anything touches the phone; it no longer runs before the lock | restore-after-hang.sh:118-125, :193 |

## Non-panic runs (18f)

`T_BACK` is only ever set in panic mode (`pt_poll` is panic-only), so every changed exit test is
18f's without `--panic-step`: `[ -n "$T_BACK" ] || UNCERTAIN=1` (:1162) sets UNCERTAIN as 18f did, the
bounded reread and `pt_back_exit` are panic-only. restore-after-hang.sh: only `--status --panic`.
rt-op.sh, rt-journal.sh, panic-lib.sh, panic-score.pl, capture-launcher.ps1 untouched.

## Tests

New mock hooks (run-trial-test.sh): `gs_none_msg` (after the reboot, get-state finds nothing until the
run printed a text), `rr_drop` / `rr_drop_msg` (from the reset_reason read on the transport is lost,
shell too, for n get-states or until a text), `k1_once` (the first `uname -r` after `t_back_seen`
fails or answers another kernel), `boot_revert` (BOOT0 again at the reset_reason read), `bid_straddle`
(a boot id read after a get-state in [td+a, td+d) answers only after td+d, then no transport).
New cases: `fix7-dlnote-back` (item 1, the exact sequence), `fix7-boot1-usb` (item 2: drop through
the BOOT1 reads, back after 9 polls, i.e. after the old code's second pass, at its exit),
`fix7-back-exit` (still lost at the bound, back at the exit), `fix7-k1-lost`, `fix7-k1-other`,
`fix7-boot0-again`, `fix7-b0-straddle` (item 3: get-state at td+8..11, BOOT0 reply at td+13, deadline
td+12), and in `panic-1a` the closure race (item 4: the second closure gated at `rtj_own` by a DEBUG
trap while another holder has the lock; the record put back meanwhile; then the lock freed).
The same cases with a8aaa14's scripts: all FAIL (9 of 9 fix7 checks; the closure race restamps, rc 0).

Results (every suite from a frozen copy, never the worktree):
- panic-harness-test.sh (gekko, c6a7b2c): PASS 515 (unchanged; the scorer is untouched).
- run-trial-test.sh panic section (RT_PANIC_ONLY=1, WSL, the mutant baselines): PASS 155 at c6a7b2c
  and at 97adaf6 (was 145).
- whole run-trial-test.sh (gekko): PASS 585 at c6a7b2c and again at 97adaf6 (was 575).
- panic-pc-test.sh (PC, c6a7b2c; its PowerShell files are unchanged at 97adaf6): PASS 32.

## Mutants (run-trial-mutants.sh, WSL, MUT_TEST_ENV=RT_PANIC_ONLY=1, MUT_WATCHDOG=4800)

40 = 14 new (`rt7-*` 13, `rah7-guard-before-lock`), 9 retargeted from `PT_FBACK` / the old lines
(`rt-panic-follow-back-ignored`, `-c-exit`, `-b-exit`, `-d-exit`, `-grace`,
`rt-panic-follow-refused-unscored`, `rt6-follow-no-a104`, `rt6-exit-row1a-off`,
`rt6-unread-follow-back-ignored`) and 17 existing ones of the changed functions (pt_poll, pt_r1a_take,
pt_seen_back, pt_bootid, the follow, the return checks, the return wait's end, the closure guard).
- c6a7b2c, JOBS=8: 38 KILLED-ASSERT; `rt7-back-exit-off` KILLED-WATCHDOG only: without `pt_back_exit`
  the return checks looped (follow -> continue, no pass bound), and run-trial.sh defers the test's
  TERM during the return, so only the watchdog ended it; `rt7-back-exit-boot0-off` the same (stopped).
  Fix: 97adaf6 keeps the fix5 `RPASS` bound (a second pass only once).
- 97adaf6, JOBS=13: the 13 mutants of the return checks' passes and the bounded rereads again:
  13/13 KILLED-ASSERT, both back-exit mutants among them. Each first failure is in the case aimed at
  the mutant or an older case of the same path (none by an unrelated timing check).
- Not a mutant: the return wait's end `[ -z "$T_BACK" ] || back=1` (:1081). It acts only when the
  wait's last poll came before T_disp + 6 min and its end after it, so that `pt_row1a` polls there
  itself: a window of about a second that the mocked clock cannot place. Without it that run would
  exit "PHONE DID NOT RETURN" and the exit's restore would still restore RECOVERY (UNCERTAIN is not set
  on that path); only the score would differ.

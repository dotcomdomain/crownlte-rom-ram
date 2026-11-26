# panic-harness fix round 8 (Sol harness R6 on 9ff975c), for review

Branch `panic-harness`, on top of 9ff975c; the code is ef49246. One finding (HIGH): run-trial.sh:822 (9ff975c). Rule applied
(lead): every line that prints a force-restart or wait/handoff instruction reads the return record
(`T_BACK`) again right before it is printed, after the last poll that could have written it; with a
recorded return the run takes the restore path instead.

## The finding

An earlier fire deadline (T_write + 3 min) has passed; `pt_dl_note`'s own poll (`pt_seen_back`) gets the
transport before T_disp + 6 min and no boot id (it answers after the deadline, or not at all): no row 1a
decision, no record. `pt_row1a` then polls once itself (the deadline has passed, nothing decided) and that
poll sees the new boot complete on 4.9: `pt_back_take` sets `T_BACK`. 9ff975c tested `T_BACK` only before
`pt_row1a` and printed the A10.4 force-restart step anyway (the run then restored RECOVERY normally, so
the operator was told to force-restart a phone that was back).

## Every instruction-printing site (run-trial.sh, line numbers at fix8)

Changed:
| Site | Before | Now |
|---|---|---|
| `pt_dl_note` :826-831 (force restart) | `T_BACK` tested before `pt_row1a` | `pt_row1a` only while no record; the record read again after it: the late note ("first seen back ... No force restart: the phone is back"), never the A10.4 line |
| `pt_r1a_take` :749-750 (row 1a: "NO force restart ... fenced handoff, restore-after-hang.sh --reboot-first") | printed for a BOOT0 answer at the deadline even after a recorded return (BOOT0 read again, an anomaly) | with a record: the row 1a poll is still recorded (facts unchanged), but the line says the return record decides; no handoff instruction. The callers then exit through `pt_back_exit` (as fix7) |
| the two return-check exits :1156-1157, :1165-1166 ("RECOVERY STILL ARMED ... --reboot-first") | `[ -n "$T_BACK" ] && [ "$RPASS" = 1 ]`: with a record on a later pass, the instruction was printed | the record alone guards the instruction; a later pass with a record (never reached: `pt_back_exit` ends that pass before the follow) exits through `pt_back_exit` with UNCERTAIN put back |

Checked, unchanged (the record is tested with no poll between the test and the line):
- :672 follow's row 1a line: `T_BACK` tested at :668; `pt_row1a` returns 0 only on a BOOT0 answer, and a
  BOOT0 poll never writes the record (comment added at :669).
- :685 "no return seen in the follow": tested at :679, no poll between.
- :944, :972 "RECOVERY STILL ARMED ... --reboot-first" (unresolved request; BOOT0 after the grace): the
  test is on the same line, after the follow.
- :1090-1091 row 1a handoff / "PHONE DID NOT RETURN": `back=1` set from the record right after
  `pt_row1a` (:1087).
- Not instructions tied to the return record: `restore_recovery`'s own "RECOVERY STILL ARMED" lines
  (:299-315, they read the phone themselves), the pre-trial refusals (:543-607), :1173 (another kernel:
  exits with UNCERTAIN as it was after a record; the exit's restore decides), the second-signal
  `handoff()` / `escalate` (:244, :263; printed for any state). restore-after-hang.sh has no return
  record (it is its own run). panic-trial.sh, rt-op.sh, rt-journal.sh, panic-lib.sh, the scorer: untouched.

Non-panic runs (18f): `T_BACK` is never set without `--panic-step`; the :1156/:1165 lines behave as 18f
(no record: the instruction and exit 3); `pt_dl_note` / `pt_r1a_take` are panic-only.

## Tests (run-trial-test.sh)

New mock hooks: `dl_straddle "<t3> <t6>"` (the first get-state at or after T_write + t3 - 1, armed a second
early, answers only after T_write + t3; the next get-state is marked; the boot id read after it fails only
after T_disp + t6) and `rr_wait <n>` (the reset_reason read after the reboot answers only after T_disp + n).
- `fix8-dlnote-straddle` (the exact sequence): PANIC_T3=20, PT6=30, a fire write, the new boot completes
  only after td+30. Checks the sequence itself (pt_dl_note's poll at td+<30 answered after td+30 with no
  boot id; `r1a_poll=other`, `t_r1a` > td+30) and the outcome: the late note, no "force-restarts", one
  "A10.3: NOT BACK" line, back=1, RECOVERY restored once and verified, rc 0.
- `fix8-b0-after-back`: return recorded before td+20, the reset_reason read held past it, BOOT0 read
  again by the BOOT1 read (the first poll at or after the deadline): recorded as the row 1a poll, no
  "A10.3 row 1a" / "fenced handoff" line, `pt_back_exit`, no follow.
- With 9ff975c's scripts and the new test: FAIL 2 of 3 (the sequence check passes; both outcome checks
  fail: the force-restart line, the fenced-handoff line).

Results (every suite from a frozen copy):
- panic-harness-test.sh (WSL): PASS 515 (scorer untouched).
- run-trial-test.sh panic section (RT_PANIC_ONLY=1, WSL, the mutant baseline, ef49246): PASS 158 (was 155).
- whole run-trial-test.sh (WSL, ef49246): PASS 588 (was 585).
- panic-pc-test.sh (PC Git Bash): PASS 32 (PowerShell files untouched).

## Mutants (run-trial-mutants.sh, WSL, MUT_TEST_ENV=RT_PANIC_ONLY=1, MUT_WATCHDOG=4800, JOBS=16)

15 = 2 new (`rt8-dlnote-tback-before-row1a`: the 9ff975c order, a copy of `T_BACK` taken before
`pt_row1a`; `rt8-r1a-back-handoff`: the handoff line after a record), 3 retargeted to the changed lines
(`rt-panic-row1a-force`, `rt-panic-follow-back-d-exit`, `rt6-unread-follow-back-ignored`) and 10 existing
ones of the changed functions and their callers (`rt-panic-no-dl-note`, `rt-panic-a104-text-old`,
`rt6-r1a-early`, `rt6-r1a-last-wins`, `rt7-back-exit-off`, `rt7-back-exit-boot0-off`,
`rt7-back-exit-uncertain`, `rt-panic-tback-fallback`, `rt7-follow-dlnote-ignored`, `rt6-follow-no-a104`).
ef49246: 15/15 KILLED-ASSERT, 0 by the watchdog (59 min with the baseline). The two rt8 mutants fail first in
fix8-dlnote-straddle and fix8-b0-after-back; every other first failure is in the case aimed at that
mutant or an older case of the same path (none by an unrelated timing check).

Not a mutant: `[ "$RPASS" = 1 ] || { UNCERTAIN=$PT_U0; pt_back_exit; }` (:1156, :1165) acts only on a
second pass with a record, which `pt_back_exit` at :1151/:1161 ends before the follow; removing it
changes nothing reachable (it is the fix7 pass bound, now taking the restore path).

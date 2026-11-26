# panic-harness fix round 6 (Sol harness R4 on 5e5778a), for review

Branch `panic-harness`, on top of 5e5778a. Brief: `C:\Users\Patrick\tools\BRIEF-panic-harness-fix6.md`.
Spec: `C:\Users\Patrick\tools\panic-restart-design-r8.md` A10.3 row 1a, A10.4.

## The one row 1a rule (lead direction)

Row 1a (A10.3) applies only if 4.9 answers with BOOT0 at the six-minute deadline. In run-trial.sh the
decision now lives in one place:

- `pt_poll` (run-trial.sh:698): one poll = the transport (`get-state`), then the boot id (`rtj_bootv`).
  Its moment `PT_PT` is the transport's answer (or failure), so the boot id read always follows it.
  Class `PT_PC`: `boot0`, `other` (another readable boot id), `noid` (the transport answered, no boot
  id), `none` (no transport).
- `pt_r1a_take` (:708), the only writer of `still_boot0` / `t_still` / `r1a_poll` / `t_r1a` and of
  `PT_ROW1A`: it takes the **first** poll whose moment is at or after T_disp + 6 min and records its
  class once; later polls change nothing; earlier polls never decide.
- `pt_row1a` (:727): the decision as recorded (0 row 1a, 1 not, 2 deadline still ahead); if the
  deadline has passed and no poll has decided yet, it polls once itself.

Every poll after the dispatch goes through `pt_poll`: `pt_seen_back` (capture loop, return wait,
follow window, the post-return T_back check) and, in panic mode, the boot id reads of the return
checks (`pt_bootid`, :733: before/after E2 and E7 and the three BOOT1 reads). Without
`--panic-step`, `pt_bootid` is 18f's `rtj_bootv`. The capture loop also polls as soon as the deadline
comes (:956, `R1A_S`), not up to 10 s after it. `pt_dl_note` (:790) no longer decides row 1a: it
takes `pt_row1a`'s answer and otherwise prints the A10.4 step. The fix5 `PT_B0T` (an earlier BOOT0
sighting carried to the deadline) is gone.

**"Answered but boot id unreadable" = `noid` = not a BOOT0 answer, so not row 1a** (A10.4 step).
Row 1a needs 4.9 to answer *with the boot id recorded before dispatch*: that id is the only thing that
shows the phone never left Lineage; a transport answer without it could be a new 4.9 boot still
starting or anything else on the pinned serial. So it is treated like no answer (the lead's rule for
a transport loss), never as row 1a.

## Items -> code

| # | Change | Where |
|---|---|---|
| 1 | An early BOOT0 sighting decides nothing; no transport at the deadline poll = `none`, not row 1a, A10.4 step | run-trial.sh:698-729, :748, :790, :956 |
| 2 | The deadline poll's BOOT0 stands even if the next read loses USB (recorded once). The follow (:657) no longer rereads after its loop and no longer writes `still_boot0`; at the end it reports `pt_row1a`'s decision and, when not row 1a, prints the A10.4 step (`pt_dl_note`, tail text for a path that exits). The BOOT1-unreadable branch (:1091) now follows to the deadline in panic mode too (`noid` or a late return seen there, as the BOOT0 branch); the "not back" exit (:1058) asks `pt_row1a` | run-trial.sh:657, :1058, :1088-1098 |
| 3 | Closure (`restore-after-hang.sh --status --panic`): refused when `closure=ok` is recorded or any handoff evidence file exists (no restamp; checked before anything touches the phone, :114-117; a `not-clear` closure may run again); each read bound to the closure's boot: the boot id right before and right after the last_kmsg read and the pmsg read must both be CB (`lk_boot`, `pmsg_boot` = CB, else `mismatch`; `closure_boot` = CB). Scorer: a closure counts only with a `closure_boot`; its E7/E2 only when `lk_boot`/`pmsg_boot` = `closure_boot` | restore-after-hang.sh:114-125, :254-268; panic-score.pl:128-148, :168 |
| 4 | Any recorded evidence boot mismatch (return: `e2_boot`/`e7_boot` not boot1, or a transfer recorded without its boot fact; row 1a: the same for the closure) turns a PASS into INCONCLUSIVE in every step, P0x included. A FAIL stays a FAIL: unbound evidence is never used, so a FAIL comes only from bound evidence | panic-score.pl:140-148, :434 |
| + | Scorer: row 1a only with `t_still` at or after T_disp + 6 min (an early or missing `t_still` = INCONCLUSIVE 1a, never "no trial boot" nor rows 2-9) | panic-score.pl:355-359 |

## Non-panic runs (18f)

rt-op.sh, rt-journal.sh, panic-lib.sh, capture-launcher.ps1 untouched. In run-trial.sh the shared
lines changed are the BOOT1 read (`pt_bootid` = `rtj_bootv` without `--panic-step`) and the
BOOT1-unreadable branch (the follow and the late-return check are panic-only: `PSTEP`, `PT_FBACK=0`);
both behave as 18f. restore-after-hang.sh changes only `--status --panic`.

## Tests

- panic-harness-test.sh (gekko): PASS 515 checks (was 487). New `fix6-score`: row 1a with t_still
  before the deadline / missing / malformed (unresolved, never "no trial boot", never rows 2-9), exactly
  at the deadline; closure E7/E2 across a boot change, on another boot, without boot facts, a closure
  without `closure_boot` or with `mismatch`, an entry pass in an unbound window, a row 1a P1 entry
  with an unbound pmsg; P0x with `e2_boot` mismatch / another boot / empty / missing beside a recorded
  transfer (INCONCLUSIVE), P0x bound and with no E2 pull at all (PASS), every step with a failed E2
  pull across a boot change, a bound E7 FAIL beside an unbound E2 (stays FAIL 3). Existing row 1a
  fixtures now carry `t_still` and the closure's boot facts.
- run-trial-test.sh panic section (RT_PANIC_ONLY=1): PASS 142 checks at bccdc1c (gekko; was 122),
  143 at 017fc33 and 145 at 5c8de69 (WSL, the mutant baselines). Whole run-trial-test.sh (non-panic
  part included) at 017fc33 in WSL: PASS 573. New mock
  hooks: `drop_until`, `rr_loss` (armed by a boot id read after a get-state at or past td+n; then the
  next get-state and boot id read fail), `bootid_fail_after_pmsg`. New cases: `fix6-early-b0-silent`
  (item 1: BOOT0 at td+16, no transport td+26..45, deadline td+30), `fix6-follow-rr-loss` (item 2,
  the follow), `fix6-b0-in-checks` (item 2: the deadline poll is a return-check boot id read, then the
  transport is gone), `fix6-noid-then-b0` and `fix6-noid-at-dl` (item 2: answered without a boot id,
  the old BOOT1 exit), `fix6-noid-late-newboot`, `fix6-sameboot-late`, `fix6-once` (one record in the
  row 1a paths), and in `panic-1a` the closure: bound facts, a rerun refused before any phone call
  with nothing restamped, a closure record without files refused, a not-clear closure rerun, a reset
  during the closure (E7 on A, pmsg on B: unbound, scored unresolved). Changed: `panic-sameboot` now
  PT6=20 (BOOT0 back before the deadline: row 1a); the same drop spanning the deadline is
  `fix6-sameboot-late` (not row 1a); `fix5-b0-gone` arms its drop at td+13 (the capture loop now polls
  in the deadline second itself).
- The same panic section with 5e5778a's run-trial.sh, restore-after-hang.sh and panic-score.pl: FAIL
  22 of 142, every fix6 case among them (the fixtures fire on the old code); the fast suite with
  5e5778a's panic-score.pl: FAIL 14, every new scorer case.
- panic-pc-test.sh (PC): PASS 32 (its PowerShell files are unchanged).
- 017fc33 (test only): `fix6-early-b0-silent` also checks that the capture loop's deadline poll lands
  within 3 s of T_disp + 6 min. 5c8de69 (test only): `panic-1a` also resets the phone during the
  closure's pmsg read (lk_boot bound, pmsg_boot mismatch, scored unresolved).

## Mutants (new and retargeted, plus those of the changed functions), all KILLED-ASSERT

- panic-harness-mutants.sh subset (gekko, at 017fc33): 26/26 (`s6-*` 9 new: t_still before/at the
  deadline, closure_boot missing or `mismatch`, lk/pmsg unbound, the PASS downgrade, a transfer without
  its boot fact; retargeted `s-e7bound-unused`, `s-bound-any-boot`, `s-bound-empty-boot1`,
  `s-bound-r1a-too`, `s-closure-boot-unchecked`, `s-1a-no-advance`; 11 existing ones of the changed
  lines). A first run found `s-closure-boot-unchecked` alive (two row 1a fixtures lacked the closure's
  boot facts, so they failed for that reason first): fixed in the fixtures before the commit.
- run-trial-mutants.sh panic subset (WSL, MUT_TEST_ENV=RT_PANIC_ONLY=1, JOBS=16, MUT_WATCHDOG=4800, at
  017fc33): 45/46: 11 `rt6-*` (the deadline check, last-wins, none/noid taken as BOOT0, pt_seen_back's
  poll not deciding, plain boot id reads in the return checks, no A10.4 step in the follow, the exit
  path, the BOOT1-unreadable follow and its late return, the capture loop's deadline poll), 6 `rah6-*`
  (both refusals, the binding condition, the reads after last_kmsg and pmsg), 7 retargeted, 22 existing
  ones of the changed paths. Survivor `rah6-pmsg-no-after-read` (no case reset the phone during the
  closure's pmsg read): case added in 5c8de69; the six `rah6-*` again at 5c8de69: 6/6. Each first
  failure is in the case aimed at the mutant (none by an unrelated timing check).


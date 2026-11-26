# panic-harness fix round 5 (Sol harness R3 on 786b431), for review

Branch `panic-harness`, on top of 786b431. Brief: `C:\Users\Patrick\tools\BRIEF-panic-harness-fix5.md`.
Spec: `C:\Users\Patrick\tools\panic-restart-design-r8.md` (A3.4 item 4, A9.3, A10.1, A10.3 row 1a, A10.4).

## Non-panic runs (18f) unchanged

rt-op.sh, rt-journal.sh, restore-after-hang.sh and capture-launcher.ps1 are untouched. In run-trial.sh
every new branch is taken only in panic mode: `PT_FBACK` is set only by `pt_follow_6min` (called only
with `--panic-step`), the evidence boot reads run under `[ -n "$PSTEP" ]`, and the return section's new
`while :; do ... break; done` wrapper loops again only when `PT_FBACK=1`. The non-panic part of
run-trial-test.sh is unchanged (its mock gained hooks that only the new panic cases switch on).

## Items -> code (line numbers in this commit)

| # | Change | Where |
|---|---|---|
| 1 | Odin's USERDATA field 1049 must be empty, and the enable checkbox beside each file field is read and checked: AP's 1031 **ticked** (Odin flashes a slot only while its box is ticked; setap's file choice ticks it), BL 1034, CP 1032, CSC 1033, USERDATA 1047 **unticked**; their WM_GETTEXT name must be empty (the map lists them without text). All in `Get-GuiState`, so in both reads before Start (the check and the pre-Start comparison). `Test-GuiState` also refuses a state that lacks any expected control or has one twice | odin-ui.ps1:56 `$Ids` (with `Want`), :70 `$Fields`/`$Boxes`, :209 `Get-GuiState`, :218 `Test-GuiState` |
| 2 | `PT_B0T`: the time of the latest poll that read BOOT0, kept while later polls only lose the transport or read no boot id, cleared by a poll that reads another boot id. `pt_dl_note` decides row 1a from it too (new log line "4.9 last answered with boot ..."), never the force-restart step on a transport loss alone. If after that decision the phone never answers again, the run records `still_boot0=1`, `t_still=<PT_B0T>` (row 1a, the fenced handoff decides) instead of `back=0` (which the scorer would call FAIL row 9) | run-trial.sh:687 `pt_seen_back`, :751 `pt_dl_note`, :1010 |
| 3 | `pt_follow_6min` polls `pt_seen_back` at least once and then every 2 s until T_disp + 6 min (event-based); a return to Lineage on a new boot (new id, boot completed, 4.9) ends it with `PT_FBACK=1` (`follow_back` fact). Callers: unresolved request (:869) and BOOT0 after the grace (:897) go on to the return checks via `pt_follow_back` (UNCERTAIN back to its earlier value, CRIT return, REQ 1; the grace wait is skipped); BOOT0 again after the return (:1052) runs the return section once more on the new boot; a refusal 18f calls definite records `back=unknown` and restores as before | run-trial.sh:652, :840, :869, :897, :1014, :1052 |
| 4 | The boot id is read right before the E2 pull, between E2 and E7, and right after E7; `pt_evboot` records `e2_boot` / `e7_boot` (the id when the reads before and after agree, else `mismatch`). The scorer takes E2/E7 only when that id is `boot1` (row 1a: the closure's own fence); otherwise they are missing evidence (never a PASS item, never a FAIL item: INCONCLUSIVE) with a NOTE | run-trial.sh:705, :1026-1036; panic-score.pl:127-135, :152 |
| 5 | One readability rule: `panic-score.pl --readable <file>` applies the scorer's own `readable` to its own key list (`@AFTER_KEYS`, also used by `after_equal`); `pt_baseline_ok` calls it (panic-score.pl found beside panic-lib.sh, `PT_LIBDIR`). The shell copy (`pt_after_readable`, `PT_AFTER_KEYS`) is gone: it let `battery=unreadable` through | panic-score.pl:55-61; panic-lib.sh:58, :293 |
| 6 | `PT_PARAM_CMD`: dd's exit status goes through fd 3 and is printed last (`@dd <rc>`, after the whole pipeline ended; od and sed write to fd 4); od runs with `-Ad` over the whole block and its end-offset line comes over. `pt_param_parse`: last line `@dd 0`, exactly 11 lines, end offset 4096, the 9 data lines at offsets 0, 512..624 (4 words each, the last 1). Word counting alone would not do: GNU od pads a partial last word (4094 bytes give 1024 words); the end offset is exact. Still only words 0..28 and the header line leave the phone | panic-lib.sh:534, :542 |

## Tests

- panic-harness-test.sh (gekko): PASS 487 checks (was 449). New: `fix5-score` (E2/E7 bound or not:
  mismatch, the R2-5 case of evidence on A with all four ids on B, no record, no boot1, rows 2/3 with
  unbound evidence, row 1a unaffected; `--readable` per key, last line wins, CRLF, no file), the gate
  with `battery=unreadable` and `e6=nomagic` after `e6=0`, the PARAM read (1 KiB prefix, 4094 and 640
  bytes, dd exiting 3 after a whole read through a fake dd, no/malformed status, another end offset,
  lines at wrong offsets, extra lines, the block's last words never sent).
- run-trial-test.sh, panic section (RT_PANIC_ONLY=1, gekko): PASS 122 checks. New mock hooks:
  `drop_after_b0` (+`drop_forever`), `newboot_after`, `flip_at_pmsg` / `flip_at_lk` / `flip_at_rr`,
  `param_short`. New cases: `fix5-b0-drop`, `fix5-b0-gone`, `fix5-b0-then-newboot` (item 2);
  `fix5-late-reboot` (BOOT0 after the grace), `fix5-unresolved-late` (unresolved request),
  `fix5-late-newboot` (BOOT0 again after the return), `fix5-refused-newboot` (withdrawn) (item 3);
  `fix5-ev-flip-pmsg`, `-lk`, `-rr` and the P0a run's binding check (item 4); `fix5-p1-battery`
  (item 5); `fix5-a93-param1k` (item 6).
- panic-pc-test.sh (PC, Git Bash + Windows PowerShell 5.1): PASS 32 checks; odin-ui-guitest.ps1 now
  49 cases (USERDATA field, each enable box ticked/unticked/indeterminate, a named box, missing and
  duplicate ids, BM_GETCHECK failure, a missing or doubled state entry, a named field entry, the
  pre-Start comparison, and real hidden Win32 windows with the boxes).
- Mutants (new mutants plus those of the changed functions), all KILLED-ASSERT, none by the
  watchdog, each first failure in the case aimed at it:
  - panic-harness-mutants.sh subset (gekko, at 146a537): 36/36 (`l-param-*` 16, `l-gate-baseline-*`
    2, `s-readable-*`/`s-after-*` 6, the E2/E7 binding `s-e2*`/`s-e7*`/`s-bound-*` 9, rows 2/3 and
    the E2 token 3). A first run found `l-param-count` alive (no case had an extra line after od's
    end offset): the case was added before the commit.
  - run-trial-mutants.sh panic subset (MUT_TEST_ENV=RT_PANIC_ONLY=1): 39/39 (16 new `rt-panic-b0t-*`,
    `-follow-*`, `-evboot-*`, `-row1a-gone-back0`; 23 existing ones of the changed paths, incl.
    `rt-panic-back0-unrecorded` retargeted). 20 ran on gekko (JOBS=4), 19 in WSL Ubuntu-24.04
    (JOBS=10, MUT_WATCHDOG=4800) from `git archive 146a537`; both baselines PASS 122.
  - panic-pc-mutants.sh (PC): 28/28 (13 new for item 1; `o-tick-ok`, `o-indeterminate-ok`,
    `o-field-not-empty-ok`, `o-name-no-space`, `o-ap-unchecked` retargeted).

## Residual

- Item 6 depends on the phone's od printing the end-offset line with `-Ad` (POSIX; GNU od does,
  toybox od is expected to). If it does not, the A9.3 pre-check refuses every trial (fail closed);
  the first panic preflight shows it before any trial boot.

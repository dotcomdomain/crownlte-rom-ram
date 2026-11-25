# panic-harness fix round 1 (Sol harness R1 on cd4fc5c), for review

Branch `panic-harness`, on top of cd4fc5c. Brief: `C:\Users\Patrick\tools\BRIEF-panic-harness-fix1.md`.
Spec: `C:\Users\Patrick\tools\panic-restart-design-r8.md`.

## Lead decisions

- **Deviation 11 reverted.** rt-journal.sh is 18f's except `rtj_reboot`'s optional digests (empty
  without `--panic-step`); rt-op.sh `verify` is 18f's again (no BOOT read). BOOT is read only by the
  new `rt-op.sh bootsha <boot>`, which only panic mode calls. Non-panic proof: the
  `legacy-noslot` case (no `bootsha` call, no BOOT dd read, no panic check) and `git diff e2c4863`
  (every other change is inside `if [ -n "$PSTEP" ]`, a panic-only function, a `${PSTEP:+...}`
  expansion that is empty without it, or `restore-after-hang.sh --status --panic`).
- **BOOT's own budget (finding 5).** `pt_bootpin` = one `rtj_call` of `bootsha` with
  `PANIC_BOOT_SECS` (120 s), apart from every RECOVERY verification. `bootsha` takes NO lock (no op
  writes BOOT; a hung BOOT read must never hold the lock a restore needs) and checks the boot id.
  Outcomes: preflight mismatch/unreadable refuses (nothing written); after the flash it is its own
  outcome (`boot_flash`, "SERIES STOP", exit 1: the exit restores RECOVERY as for any exit after a
  flash; the flash stays verified and done); after the return and at the end it is a series stop,
  and a run whose RECOVERY verified but whose final BOOT did not exits **7** (new, panic mode only).
- **Series gate (finding 1).** run-trial.sh records each scored run once beside its reservation:
  `<nonce>.verdict` via `panic-ledger.ps1 -Action verdict` (CreateNew; refused without the
  reservation), `<UTC> verdict <step> <nonce> <pack sha256> RETURNED <v> CAUSE <c>`. `pt_gate`
  (preflight, and again right before the reservation) refuses unless every step before S in
  P0a P0x P0b P8 N1 N2 P1 P4 has RETURNED PASS as its LATEST result (latest = by reservation time;
  a tie counts as not PASS; a reservation without a record = INCONCLUSIVE; any other ledger entry,
  a malformed or inconsistent line, a record without its reservation: refused). This holds every
  listed gate; reading "the A10.2 order" literally, N2 also needs N1 PASS. No override.

## Findings (Sol R1 numbering) -> code

| # | Fix | Where |
|---|---|---|
| 1 | verdict record + gate | panic-lib.sh `pt_record`, `pt_gate`; panic-ledger.ps1 `verdict`; run-trial.sh preflight, before `pt_reserve`, `on_exit` |
| 2 | every step's PASS needs `recovery_verified=1` and `boot_final=ok` (unreadable = not PASS); series-stop items (E6 read and not 0, arm exit 92-94, BOOT bad/unreadable at any check) turn a PASS into INCONCLUSIVE; P8/N1/N2 keep A10.2's items (no E6 item; E6 != 0 still stops) | panic-score.pl `a102` top, `@stop`, end of scoring |
| 3 | row 1a: a confirmed entry (closure window entry pass, or E1/E2 trial lines) goes on to rows 2-9 with the original T_disp; `back_state`: "no" for a deadline at or before `t_still` (4.9 still on BOOT0 then), "yes" only for a verified closure at or before it, else "unknown" (INCONCLUSIVE). "No trial boot" needs `closure.txt` closure=ok with BOOT = the run's daily digest, the closure window saved whole, W1-W4 and only handoff passes. `restore-after-hang.sh --status --panic <trial dir>` pins BOOT (non-panic `--status` unchanged) and records the closure, saving last_kmsg/pmsg whole once | panic-score.pl row 1a, `back_state`; restore-after-hang.sh; run-trial.sh `pt_follow_6min` (`t_still`), the BOOT0==BOOT1 path now follows to T_disp + 6 min too |
| 4 | return polled during the capture (every 10 s) and after it: `pt_seen_back` (new boot id, boot_completed 1, kernel 4.9); T_back = first sighting; `pt_a103_dl` (T_disp+6, T_write+3 from panic-trial.sh's facts unless a p4 cancel, T_press+15) drives the wait and `pt_dl_note` prints the A10.4 step once, at the deadline, during the capture too | run-trial.sh |
| 5 | as above (lead decision) | rt-op.sh `c_bootsha`; panic-lib.sh `pt_bootpin`; run-trial.sh |
| 6 | odin-ui.ps1 pins the allowlist (`$AllowSha256`, read once, hashed, parsed from the hashed bytes, ASCII only); `pt_check_artifacts` refuses unless rollback\odin-ui.ps1 has exactly that pin line; `start`: AP read, archive hashed FIRST, then one GUI read checked (AP unchanged, BL/CP/CSC empty, options off, names), then every checked control and AP read again right before Start and compared | odin-ui.ps1 `Read-Allow`, `Get-GuiState`, `Test-GuiState`, `Test-Start`, `start`; panic-lib.sh `pt_check_artifacts` |
| 7 | /proc/mounts or /proc/partitions read failure -> `@pbfail` -> binding failure; USB: `pt_usb_sh` (absent driver dir = clean, unlistable dir or no /sys/bus = `@usbfail`, `@usbok` only when complete), `pt_usb_ok` requires `@usbok`; same command on 4.9 (A9.3 pre) | panic-lib.sh; panic-trial.sh binding; run-trial.sh `pt_a93_pre` |
| 8 | E7 classes only for complete passes (one check_reset_reason, BOOTING TIME last; else `incomplete`); `entry=` counts complete mode-4 passes, `mode4_partial=` the rest; handoff pass needs the whole pass; P0a PASS needs W1-W5 all pass (deviation 9 adjusted: the P0x gate); test at old line 244 now expects INCONCLUSIVE | panic-e7.pl; panic-score.pl P0a |
| 9 | intent without outcome: arm -> `unknown` (live exposure, row 6 deadline); fire -> sent without confirmation (row 5, T_write = t_write fact or the intent's ledger time); from the durable ledger file or the dispatch time in trial-facts | panic-score.pl `outcome()` |
| 10 | after-checks: values only from complete reads (battery, `alarm_IRQ`, `alrm_pending` (A9.3 "alarm and alarm_IRQ"; `alrm_time` recorded, not compared), dmesg count with `@end`, E6); unreadable never equal (missing); E2/E7 saved files checked whole (`pt_xcheck`: sha256 on the phone vs the PC copy; also last_kmsg-before); a failed transfer is not evidence | run-trial.sh `pt_after`, return block; panic-lib.sh `pt_xcheck`; panic-score.pl `readable`, `after_equal`, `e2_xfer`/`e7_xfer` |
| 11 | P4: WTCON/WTDAT from the firing line the ordered witness matched; 0x408/0x40c from the final commit (the last trial line) | panic-score.pl `ordered_idx`, P4 |

Deviation tightenings: (3) N1's second write needs errno 22 AND reason `malformed` (panic-trial.sh).
(5) = finding 4. (7) handoff signature: checked against the only retained last_kmsg (r13,
`int16-sleepu-r13-run-20261124-001041/last_kmsg-after-reset.bin`; fields only): its three window
passes are entry (rst 20000000, inf3 12345674, mode 4, recset 1), MRST (rst 10000, skip, recset 1,
MRST) and the shim bounce (rst 20000000, inf2 12345678, inf3 12345670, mode 0, recset 0), each with
BOOTING TIME. No retained last_kmsg holds a 4.9 `reboot-system` pass (the rehearsal logs record
handoffs but no last_kmsg), so the handoff predicate (RST 20000000, INF3 12345670, mode 0, no
recovery set!, any INF2, whole pass) matches r13's shim bounce but stays [inf] for the 4.9 reboot
until the first handoff; "no trial boot" also requires the verified closure.

## Tests

- panic-harness-test.sh: new cases per finding (fix1-* blocks, lib-gate, lib-record, lib-odin-pin,
  the USB/mounts/partitions failures, bind-usb-unlisted/nosys/mounts-unread/parts-unread,
  trial-N1-reason, e7 incomplete passes).
- run-trial-test.sh (panic section): bootsha (lock-free, boot-bound), BOOT pre/flash/slow/fail/final,
  closure (--status --panic, BOOT bad, partial window), gate (order, INCONCLUSIVE, PASS), late return
  during a 25 s capture, deadline note during the capture, T_write deadline, same-boot return,
  E2/E7 transfer failures, USB enumeration failure; legacy-noslot proves the non-panic path.
- panic-pc-test.sh: ledger `verdict`, odin pin (verify/setap refuse), ASCII, pin equality, start's
  check order; odin-ui-guitest.ps1: `Test-GuiState` on synthetic GUI states (no Odin).
- Mutants: panic-harness-mutants.sh and run-trial-mutants.sh updated for the changed lines; new
  mutants for every new check.

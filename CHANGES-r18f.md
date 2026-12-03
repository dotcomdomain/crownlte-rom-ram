# Round 18f

- run-trial.sh:496 records the start of the host's reboot request attempt on
  the Bash elapsed clock. run-trial.sh:616 always uses the later of the
  post-capture return deadline and the request time plus capture seconds,
  CAP_MARGIN and RETURN_SECS.
- run-trial-test.sh:815 checks a late return after TERM with a verified restore
  and rc 143. run-trial-test.sh:820 pins the no-return timeout to the request
  marker with a deliberate gap after capture start. run-trial-test.sh:846
  checks rc 5 and a verified restore after an early capture failure.
  run-trial-test.sh:851 checks prompt second-TERM escalation during a return-loop poll,
  before the timeout, with rc 3 and zero restores. Each case requires one final verdict.
- modem-m1-run.sh:117 allows 3600 s from the first signal for the runner and
  wrapper to finish their return, boot-completed and restore work.
  modem-m1-run-test.sh:489 advances the wrapper's clock to exercise a child
  at 2500 s and checks that the wrapper completes its restore before the shared deadline.
- run-trial-mutants.sh:281 and run-trial-mutants.sh:282 check the return anchors.
  modem-m1-run-mutants.sh:28 checks the old 2400 s wrapper deadline.
- run-trial.sh:6 and RUN-SHEET.md:1902 document the return budget. The run sheet
  calls for a status check at 15 minutes, both processes to exit before any
  go-ahead, and the second-TERM procedure when an immediate stop is needed.
  RUN-SHEET.md:2002 tells the owner to report the phone's state at 15 minutes and wait.

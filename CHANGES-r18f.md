# Round 18f

- run-trial.sh:496 records the reboot request time on the Bash elapsed clock.
  run-trial.sh:616 keeps the usual return wait and, for a run interrupted before
  the wait starts, extends its deadline to at least capture-seconds + CAP_MARGIN
  + RETURN_SECS from the request. The signal and final verdict paths are unchanged.
- run-trial-test.sh:815 checks a late return after TERM with a verified restore
  and rc 143. run-trial-test.sh:820 checks that a mock that never returns reaches
  the anchored deadline and exits 3. Both cases require exactly one final verdict.
- run-trial-mutants.sh:281 drops the reboot-request deadline extension.
- run-trial.sh:6 and RUN-SHEET.md:1904 document the return budget.

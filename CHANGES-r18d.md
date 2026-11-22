# Round 18d

The restart helper reports its launch as unconfirmed. A changed boot ID is the evidence of a restart. The trial keeps the final fenced verification when the restart remains indeterminate.

| ID | Change | Regression case |
| --- | --- | --- |
| D-B1 | The device reports launched. The host watches for a boot ID change after a launch or transport loss. An unchanged boot ID at the deadline leads to the fenced verifier. | r18d-delayed-launch |
| D-S1 | The fast 126/127 path reports “launch failed or helper exited 126/127” and leaves the request indeterminate. | r18d-helper-127 |
| D-S2 | The device requires a complete marker line with exactly two decimal fields. It compares the inode with the live lock and allows the recorded device number to differ across boots. | r18d-marker-format |
| D-S3 | The header explains the f2fs nobarrier limit and the reliance on boot replay and the final fenced verification. | r18d-durability |
| D-NIT | Init distinguishes a failed journal write after exclusive creation from an exclusive open lost to another init. Replay refuses the resulting lone journal. | r18d-init-write |
| PB1 | The keeper locks its token record for its lifetime. Both ownership checks require a held lock and the matching, locked token record. Only EAGAIN and EWOULDBLOCK count as contention. | r18d-owner-unpublished, r18d-owner-ioerror |
| PB2 | The wrapper makes its fallback verdict final before printing. A restorer interrupted twice before it owns the lock reports that it did not start. | r18d-childleft-verdict, r18d-rah-contended-term |
| PS1 | The transport PID stays visible until reap. The deadline budget includes a one-second margin for the granularity of SECONDS. | r18d-cancel-reentry, r18d-deadline-fraction |
| PS3 | Taskkill needs a Windows PID sampled before stopping and matched at stop time. The stop file and job close handle stops without such a sample. | r18d-winpid-late |
| PS5 | Updater preflight refusal exits before the journal-writing verifier. | r18d-updater-journal |
| Mutants NIT | The inherited and current owner token mutants use distinct directory names. Runners require assertion kills for a passing result. | Mutant preparation and assertion results |

The neutral review generator maps uppercase, title case and lowercase forms throughout the output, including identifiers. Both sets preserve source line numbers.

## Known, deferred

- Verdict output can block on a full stdout pipe after signals are disabled.
- Wrapper signal replay can coalesce signals (PS4).
- A test starts timing after the /proc scan (PS6).

# Round 18c: changes for Sol R14-D (device) and R14-P (PC)

Line numbers are those of the files in this folder. The neutral copies
(`make-review-copy.sh --neutral`) replace RECOVERY, recovery, reboot, flash and phone by SLOTB,
slotb, restart, write and unit in every file, this one included, and keep every line where it is;
the plain copies (no `--neutral`) have the same line numbers. Each set runs as a set:
`bash run-trial-test.sh . <workdir>` in the folder (both passed on gekko: see "Results").

Every reproduced case got a test first; the new cases were run against the unchanged round-18b
scripts and fail there (gekko: 20 run-trial-test cases, then the 3 extra init cases; 3 wrapper
cases). Two new checks guard the fixes and pass on 18b on purpose: s2-ino-differs (a different
inode is still refused) and b2-slow-cmd (a running restart command is "issued").

Read-only phone checks (2026-11-21, `adb -s <SERIAL>`, phone asleep, USB power, no
call; nothing written):
- S1: toybox 0.8.12 `dd --help` lists `iflag=direct`; `dd if=<RECOVERY> iflag=direct bs=1048576 |
  sha256sum` gives `8763860c…` (the normal image), the same as the cached `sha256sum`; RECOVERY is
  sda11, 68149248 bytes, 4096-byte sectors.
- S2: `/data` is f2fs on sda25, device 259:9; `/proc/devices` lists 259 as `blkext` (numbers handed
  out at boot in probe order): st_dev may change across boots and kernels.
- B3: toybox `sync` takes no arguments; `fsync [-d] FILE` is the only checked per-file call (used
  for every journal append); the kernel is 4.9.337 (its syncfs reports no writeback error).

## Device side (rt-op.sh unless noted)

| ID | Fix | Where | Test (run-trial-test.sh unless noted) |
|---|---|---|---|
| B1 | init: after taking the lock and the existence check, fd 9 must still be the file at the lock path (lockid_ok); the journal, then the marker, are created exclusively (`set -C`: O_EXCL, never replacing a file another init created); the lock's identity is checked again before `ok` | header 119-121; c_init 368-373 | b1-init-race (1344: Sol's schedule: the delayed init refuses, the newer journal and its write stay, the marker names the current lock), b1-journal-appears (1356), b1-lock-replaced (1360), b1-late-replace (1364); mutants op-init-no-lockid, op-init-not-exclusive, op-init-marker-not-exclusive, op-init-no-final-lockid |
| B2 | A reboot op is refused before `start` (`failed ... no-reboot-cmd`) unless its restart command resolves to an executable file. After `requested`, the command is watched for 2 s: an exit with 126/127 (it could not be executed) is logged `rejected ... reboot-cmd-exec`, never `issued`; a command that runs, or ends otherwise, is `issued`. On the PC, rtj_reboot returns 3 at once for `last=reboot-cmd-exec` (indeterminate: the request stays open), and `requested` alone was already never success (it needs `issued`; only a confirmed boot change counts as the reboot) | header 122-125; exec 474, 479-494; rt-journal 475 | b2-reboot-missing (1372), b2-reboot-missing-run (1374: rc 4, nothing requested), b2-exec-fail (1377), b2-exec-fail-run (1379: TRIAL INDETERMINATE within the wait, not taken as under way), b2-slow-cmd (1369: a command that runs 6 s is issued while it runs); d3-request-sync still covers `requested` without `issued`; mutants op-reboot-no-cmd-check, op-reboot-exec-issued, op-no-issued, op-no-issued-quick, lib-reboot-exec-ignored, lib-requested-without-issued |
| B3 | Documentation only (ruling): no userspace call proves durability on f2fs `fsync_mode=nobarrier`; `sync` reports nothing; correctness rests on the boot replay (an open write dispatch of an earlier boot is unresolved) and on the PC's final fenced hash of the slot. No other checked per-file call exists in toybox 0.8.12 (read-only check above) | header 100-105; modem-1.md; RUN-SHEET | - |
| S1 | Every read-back of the slot (the write's own and verify's) reads it with O_DIRECT (`dd iflag=direct bs=1048576 | sha256sum`, both statuses through pipefail); the cache is still dropped first | header 106-109; slothash 138; verify 428; exec 467 | s1-direct (1382: every slot read in a full trial is an O_DIRECT read); mutants op-slot-cached-read, op-readback-status-ignored, op-verify-read-unlocked |
| S2 | The marker is compared by its inode only; the live check that fd 9's device:inode equals the path's keeps the device | header 114-118; lockid_ok 152 | s2-dev-moved (1386: another device number in the marker is accepted), s2-ino-differs (1389: another inode is refused); d4-lock-replaced; mutants op-marker-full-id, op-marker-id-unchecked |

## PC side

| ID | Fix | Where | Test |
|---|---|---|---|
| PB1 | The token is a fresh random nonce of the acquisition; the keeper writes it into the lock record (`<lock>.owner`) once it holds the lock, and rtj_own reads it back; rtj_owner_ok needs the lock held (probe status 1: a probe error is not "held") and the record naming our token; an inheritor also needs probe status 1 | rt-journal 113-116, keeper 126, rtj_own 136, 141, 154, rtj_owner_ok 160-169 | pb1-replaced (1394: Sol's schedule: the old owner's check fails under the new keeper), pb1-probe-error (1401); s101-token, p1-handover, p6-keeper-lost; mutants own-token-unchecked, own-probe-error-ok, own-keeper-no-token, own-not-rechecked, own-lock-unchecked |
| PB2 | One verdict on every path: the owner step runs with signals deferred (run-trial and the restorer: CRIT; the wrapper: LAUNCHING), so an exit that holds the lock prints the verdict; rtj_verdict ignores HUP/INT/TERM once the verdict is decided, so neither a second verdict nor another exit status can follow | run-trial 24-27, 386-390; restore-after-hang 53-55, 137-141; modem-m1-run 51-58, 284-287; rt-journal 538, 545 | pb2-term-during-own (1413), pb2-after-verdict (1419: Sol's schedule: a TERM after the printed verdict), pb2-rah-term-during-own (1424: the restorer); wrapper pb2-term-during-own (541), pb2-after-verdict (1419); mutants rt-own-not-deferred, rah-own-not-deferred, lib-verdict-not-final, r18c-own-not-deferred |
| PS1 | rtj_adb: TERM, a 2 s grace and KILL all fit before RTJ_DEADLINE; rtj_kill_adb ends the call (TERM, wait for the timeout's KILL, KILL it if still there) and reaps it; the restorer's EXIT handler calls it first (run-trial and the wrapper already did) | rt-journal 59-89 (cap 69, kill 78); restore-after-hang 121 | ps1-deadline (1432: a TERM-ignoring client with 3 s left: done in 4 s, never acts), ps1-kill (1436: the client is gone when its caller returns), ps1-rah-exit (1440: Sol's schedule: TERM during the restorer's slow query); p5-late-client, p5-deadline; mutants lib-kill-no-reap, lib-no-deadline-cap, lib-deadline-grace-outside, rah-exit-no-kill, rt-no-kill-adb |
| PS2 | The adb client (and the adb server it may start), attrib and the capture launcher run without fd 7; the PB1 token covers the early-close side | rt-journal 72; run-trial 146, cap_start (exec 7>&-) | the fake adb and launcher record holding fd 7: check at 1445 over full runs; mutant lib-adb-holds-fd7 |
| PS3 | The supervisor reads the launcher's Windows pid as Cygwin shows it for the process it spawned (after about a second, past the exec; `winpid <n>` in the supervisor log); at the stop the taskkill target is that pid, readable now, equal to the one read at spawn and to the report if any: a launcher that never reported is stopped through it; an unreadable or different pid gets no taskkill. On a host without Windows pids (gekko) the test supplies RUN_TRIAL_PROCROOT | run-trial 75-80, 263-268, 286-296 | ps3-stall (1448), ps3-wrongpid (1451), ps3-winpid-vanish (1455, gekko only); capture-supervisor-wintest (real Windows: the spawn pid equals the launcher's report); mutants sup-taskkill-unguarded, sup-taskkill-dead, sup-taskkill-needs-report, sup-no-taskkill, sup-taskkill-tree |
| PS4 | Signals held while LAUNCHING (run-trial.sh starting, or the owner step) are counted; pending() handles the first as a first signal, and a second escalates (run-trial.sh gets both TERMs). The INT delayed by a foreground command is known and accepted (header) | modem-m1-run 51-58, 176, 202-211 | wrapper ps4-two-during-own (543); mutants r18c-pending-not-counted, r18c-pending-second-dropped |
| PS5 | The restorer runs rtj_no_updater first, before rtj_ensure_op (a push) and anything else, in every mode; --status reports it and exits 3 without pushing | restore-after-hang 24-27, 178-183 | ps5-rah-no-push (1300), ps5-status-no-push (1302); mutants rah-updater-after-push, rah-no-updater-check |
| PS6 | The P4 and S104 timing checks count from the moment the signals were sent (after killrt) | run-trial-test 764, 1308 | - |
| P9 note | The restorer's rc 3 for an interrupted action stays, now said in its header and the run sheet | restore-after-hang 57-60 | - |
| --neutral | make-review-copy.sh --neutral (word replacements everywhere, line counts checked, no word left); the slot and restart-command lines are found by content, not by line number | make-review-copy.sh 13-17, 19, 21-25, 48-57 | the neutral set's own suites on gekko (Results) |

Test-harness changes (not weakened): the fake dd prints the slot for a read (the RECOVERY hooks
moved there) and the fake sha256sum reads stdin; a stat wrapper can pause the N-th read of fd 9's
identity (B1); fbin-norb / fbin-badrb give rt-op.sh a PATH without a restart command or with one
that cannot be executed (B2); the fake launcher writes its Windows pid under RUN_TRIAL_PROCROOT on
gekko and has the modes stall, wrongpid and winpidvanish (PS3); BASH_ENV gates pause the owner step
and the verdict print in the main shell (PB2, PS4).

Found by the mutation run and fixed in the tests: v-marker-type-unchecked survived because the
marker's content check also refuses a directory (same verdict, other reason); s74 markerdir now
pins the reason (638). rah-own-not-deferred survived: no test signalled the restorer during its
owner step; pb2-rah-term-during-own covers it.

Not covered by a test: the 126/127 window against a restart command that takes longer than 2 s to
fail to execute (an exec failure is immediate); attrib without fd 7 (attrib exists only on Windows;
the launcher and adb are checked); the spawn-time Windows pid differing from a later one (Windows
does not reuse a pid while this shell holds the process's handle).

## Results

- gekko, final scripts: `run-trial-test.sh` PASS 398; the plain copies as a set PASS 398; the
  neutral copies as a set PASS 398; `modem-m1-run-test.sh` PASS 156 (and the neutral set: 156).
- PC (Git Bash): the affected cases PASS (run-trial-test 54 checks, modem-m1-run-test 24);
  real Windows: capture-launcher-test PASS 4, capture-supervisor-wintest PASS 8 (the Windows pid
  read at spawn equals the launcher's own report in every run). The full 3-hour PC suite was not
  run this round.
- `run-trial-mutants.sh`: 199 mutants: 197 killed by an assertion, 2 survived (see above: fixed in
  the tests), 0 by the watchdog, 0 harness errors, 0 broken; the 2 on the final test: 2/2 killed.
- `modem-m1-run-mutants.sh`: 48/48 caught by an assertion (0 by the watchdog, 0 broken).

# Round 18b: changes for Sol R13-D (device) and R13-P (PC)

Line numbers are those of the files in this folder (the sanitized copies keep every line where it
is; only rt-op.sh lines 77 and 80 and rt-journal.sh line 168 differ in text). The copies keep their
real names and run as a set: `bash run-trial-test.sh . <workdir>` in this folder runs the suite
against these copies (done on gekko: see "Results").

Every reproduced case got a test first; the new cases were run against the unchanged round-18
scripts and fail there (run-trial-test: 25 of the 27 new D/P checks, and the corrected P1, P8, D4,
D6 cases 4 of 4; d2-torn-start again after its fake was fixed; modem-m1-run-test: 5 of 145, the
P9, P4 and P2 cases).

Test changes forced by the new behaviour (not weakened): op-stale-boot and s91-boot-after-lock
expect D1's closure of a restore dispatch of an earlier boot (no open dispatch, no `dd`); a
reboot-system variant of each keeps the `failed stale-boot` path (D7). flash-late-launch expects
D5's withdrawal at the deadline. op-notail's fake now fails `tail -c <length>` (D2's read-back).
d2-torn-start's fake sync now has a real `truncate` (it is not on the phone's restricted PATH; the
first version never tore the record). The wrapper test's fake getprop of an unset property exits 0,
as the phone's does.

Made load-independent once (they flaked on the loaded PC; round 18 was just as slow there):
the wrapper's signal cases wait for their moment as long as the wrapper lives (up to 180 s,
and a check that it came) and show "at once" by what did not happen (the child did not run to
its own end, no dd), not by wall time; run-trial-test's go_sig waits up to 300 s for its moment
(with the same check); term-capture and r11-term-all use a 40 s capture, as r11-term-pending
already did, so a slow host does not reach the capture deadline first. a2-pc-flash, a2-pc-reboot and
d5-withdraw-retry hold the phone's lock until all three launches (the first and RTJ_RELAUNCH=2)
were refused busy, not for 45 s: on the loaded PC the third launch came just as the 45 s ended
and ran (correctly) on a free lock. The wrapper test starts
the wrapper with `env --default-signal=INT,TERM,HUP` (as run-trial-test already does): a test
started in the background inherits INT as ignored, and `set -m` does not undo that.

Found by the mutation run and fixed in the tests: v-marker-unchecked survived because D4's
regular-file check refuses a missing marker too (same verdict, other reason); s74 nomarker now
pins the reason. flash-not-started-uncertain survived because D5 made "not started" reachable
only when the late withdrawal fails; flash-late-nowithdraw covers it. rt-no-kill-adb survived
because p5-late-client's slow query (20 s) outlived its own 10 s cap, so the cap ended it either
way; the query is now 6 s and the signals wait until it is in flight. On the PC, the fake
launcher's made-up Windows pid (7<pid>) was refused by P7's cross-check against Cygwin's
/proc/<pid>/winpid (no taskkill): the fake now reports the real one where Cygwin shows it.

## Device side (rt-op.sh unless noted)

| ID | Fix | Where | Test (run-trial-test.sh unless noted) |
|---|---|---|---|
| D1 | Each append: record written, `fsync <journal>` (per-file status), then `sync` (f2fs checkpoint with the device cache flush), then the exact read-back. dispatch/start are therefore durable before `dd`. The slot: `dd conv=fsync` (blkdev fsync flushes the device cache), then `blockdev --flushbufs` before the read-back, so the hash comes from the device; verify drops the cache too. A write dispatch of an earlier boot without an end, once a newer boot is known (journaled, or the current boot), becomes `unresolved` (boot-changed), never `clear`. toybox 0.8.12 on the phone has `fsync`, `blockdev --flushbufs` and `stat` (read on 2026-11-21) | jput 140-148; durability notes 92-100; flushbufs in exec 435, in verify 396; bootmoved 167-174, called from fwd 164 and for the current boot 275 | d1-prefix (1185: state unresolved, no device verify of a changed slot, also after a newer boot's line, restorer restores), d1-fsync (1198), d1-flushbufs (1202), d1-flushbufs-fail (1204), d1-verify-cache (1195), op-stale-boot (910: a restore dispatch of an earlier boot finds no open dispatch, state unresolved), s91-boot-after-lock (1113); mutants op-jput-no-fsync, op-jput-no-sync, v-fwd-no-unresolve, v-cb-no-unresolve, op-no-flushbufs, op-verify-no-flushbufs |
| D2 | The read-back compares the record's exact bytes, newline included (tail -c of the record's length against the record file) | jput 140-148 | d2-torn-start (1207: the start record's newline lost after its append: no dd), op-notail (1031: the record's read-back fails); mutants op-jput-line-compare, op-jput-no-readback |
| D3 | (a) After `requested` and the restart command's start, the worker writes `<id> issued` to the diagnostics; `state <id>` reports it; rtj_reboot counts a request as under way only with `issued` (else it waits and ends indeterminate). (b) A state reply whose boot is not a boot id ("boot unreadable") is no answer, never a boot change | rt-op issued 447, idstate 307-313; rt-journal requested 445, boot check 281 | d3-request-sync (1210: request visible, its sync failed, no command: rtj_reboot not 0), d3-boot-unreadable (1214); mutants op-no-issued, lib-requested-without-issued, lib-boot-unreadable-changed |
| D4 | init records the lock file's device:inode in the marker (`lock <dev>:<ino>`); every lock taken checks fd 9 against the path and that record (lockid_ok); a renamed, replaced or removed lock file is refused by everyone (`lock-replaced`, admin calls "refused ... manual repair") until the run sheet's repair. **Design addition**: the marker now carries content (a fd-vs-path check alone cannot catch a rename during a write: the new taker's fd and the path agree). The lock file is never removed | lockid_ok 120-131, lock 133-137, init 341-343, admin_start 347, marker checks in jscan 206-210 | d4-lock-replaced (1219), s74 markerempty / markerlink / markerdir (556 loop); mutants op-lockid-unchecked, v-marker-content-unchecked, v-marker-type-unchecked |
| D5 | A dispatch that has not started at the op deadline (lost launch, or a worker that died before its diagnostics) is withdrawn under the phone's lock (`_rtj_withdraw_late`): definite failure (`withdrawn`), else indeterminate. A rejection is used up only by a withdrawal that succeeded (a failed one is tried again at the next poll) | rt-journal _rtj_withdraw_late 413-421, used by rtj_dispatch and rtj_reboot; _rtj_refused 352-357; run-trial case 1 488 | d5-lost-launch (1224), d5-withdraw-retry (1227: withdrawal fails once; done well before the deadline), flash-late-launch (638), flash-late-nowithdraw (643: the withdrawal gets no answer: the flash "may still start", run-trial exits 1 and its exit restore cancels the open dispatch; not "uncertain"); mutants lib-no-late-withdraw, lib-seen-early, flash-not-started-uncertain |
| D6 | `unresolved` seen at any poll ends rtj_dispatch at once: 1, RTJ_FAIL=unresolved-<reason>, STARTED=1 (also `withdrawn`) | rt-journal 391-396 | d6-unresolved (1230); mutant lib-unresolved-ignored |
| D7 | After a newer boot, a dispatch of an earlier boot may end only as `failed stale-boot` (write dispatches are already unresolved by D1); the marker must be a regular file (no directory, no symlink) with the lock record | 248; 207-210 | op-stale-boot-reboot (913), s91-boot-after-lock-reboot (1117), s74 failedafternewboot, markerdir, markerlink, markerempty, nomarker with its reason (556 loop, 592); mutants v-failed-newboot-ok, v-marker-type-unchecked, v-marker-content-unchecked, v-marker-unchecked |
| D8 | `set -o pipefail`; the snapshot's NUL and last-byte checks use files and single commands, no pipelines; `fail` and `unres` check their journal append (diag `journal-failed`, exit 4); the launch call's status is ignored explicitly (`|| :`), so a `set -e` caller polls | pipefail 91; snapshot 156-159; fail 414, unres 432; rt-journal _rtj_launch 336 | d8-errexit (1233), d8-failed-append (1237); mutants lib-launch-status, op-fail-status-ignored, v-nul-ok, v-lastbyte-ok |
| (found while testing) | The validator checked "slot unresolved" before `fwd` in `verified`, so the `verified` that resolves a D1 slot as the first line of a newer boot read as damage | 264-266 | dispatch-other-boot (553); mutant v-verified-anytime |
| Note (fd 9 held by dd/sync/restart and descendants) | No change; documented in the header (the journal fences a queued restart until a new boot; HOLD bounds the hold) | header 21-28 | - |

## PC side

| ID | Fix | Where | Test |
|---|---|---|---|
| P1, P6 | The keeper holds the lock while any holder of its pipe lives: the owner's fd 7 is the pipe's only write end, every process the owner starts inherits it, the keeper reads its stdin until EOF. No pids, no registration: a child started by the owner holds the ownership from its start (no handover window), and no reused pid can keep a lock. An inheritor needs the token, fd 7 and the held lock. rtj_owner_ok: nothing is dispatched once the lock is lost (keeper killed). The retry is one 4 s deadline in total. **Design change** inside rtj_own (requested by P6) | rt-journal _RTJ_KEEPER 101-108, rtj_own 110-136, rtj_owner_ok 138-143; run-trial supervisor closes fd 7: 247 | p1-handover (1240), p6-keeper-lost (1245), s101-token (1338: inherit, foreign token, stranger with the token, stale token, dead keeper, child keeps the lock after the owner's SIGKILL); mutants own-pipe-unchecked, own-keeper-no-eof, own-not-rechecked, own-no-retry, own-token-unchecked, own-lock-unchecked, own-keeper-no-lock |
| P2 | Out of scope by design (ruling). Documented: run-trial header 24-34, restore-after-hang header 23-25, wrapper header 46-50, RUN-SHEET (agent pre-checks), modem-1.md. Read-only preflight `rtj_no_updater`: refuses unless `persist.vendor.recovery_update` is empty, `false` or `0` (on this phone `/vendor/etc/init/vendor_flash_recovery.rc` starts `install-recovery.sh`, which rewrites RECOVERY from `/vendor/etc/recovery.img`, on `=true`; read on 2026-11-21: not set) | rt-journal 146-152; run-trial 393; restore-after-hang 166-169 (--status only warns); wrapper 268 | p2-updater (1249; wrapper test 522); mutants rt-no-updater-check, rah-no-updater-check, r18b-no-updater-check |
| P3 | A reply counts only with its exit status: verify ok needs 0 (mismatch 3, else no answer), admin ok needs 0, state needs 0 | rt-journal 193, 230, 232, 269 | p3-verify-rc (1254); mutant lib-verify-rc-ignored |
| P4 | The reboot poll's transport query goes through rtj_q (background + wait); a second signal always escalates at once in run-trial (sticky from the first signal to the exit, also outside the reboot step) and ends the adb call in flight; the wrapper forwards every signal as TERM (a background job ignores INT) | rt-journal 452; run-trial 157-182; wrapper 175 | p4-slow-getstate (1257), s103/s104 cases; wrapper p4-double-int (512); mutants lib-adb-foreground, sig-not-sticky, r18b-int-forwarded-as-int, r18-second-sig-not-forwarded |
| P5 | rtj_adb caps every call at RTJ_DEADLINE and records the call in flight (RTJ_ADBPID); escalations and exits end it (rtj_kill_adb) | rt-journal 62-70; run-trial 161, on_exit; restore-after-hang 95; wrapper 172, 196 | p5-late-client (1262: a get-state slower than the exit but within its 10 s cap, the signals sent once it is in flight), p5-deadline (1269); mutants lib-no-deadline-cap, rt-no-kill-adb |
| P7 | The supervisor reads the launcher's report until the very end (also in the stop grace) and takes the latest; the launcher writes `<pid> nojob` before Add-Type and `<pid> job` after the job is in place (a stalled setup can still be stopped by its pid); taskkill only while this shell's process of the launcher is alive and not reaped (it holds a handle: Windows does not reuse that pid), and where Cygwin shows its Windows pid it must be the reported one. New launcher digest 5b9b0ca8 | run-trial readpid 254, winpid_ok 255, grace 268-275; capture-launcher.ps1 8-10, 17 | p7-late-pid (1273), s106-ignorestop (821; on the PC the fake launcher reports its real Windows pid, so the winpid cross-check passes there for the right pid); capture-launcher-test.sh, capture-supervisor-wintest.sh (real Windows); mutants sup-grace-pid-ignored, sup-launcher-pid-ignored, sup-taskkill-unguarded |
| P8 | One verdict per invocation: a child that inherited the ownership prints "check before handing back: RECOVERY verified|not verified" (and "handoff (stopped by a second signal)") instead of a verdict; run-trial installs its EXIT trap before taking the owner lock (the archive step after it) | rt-journal 500-515; run-trial 363-380, escalate 157-178 | p8-inner (1277), p8-archive (1281); wrapper tests: every verdict check also requires exactly one verdict line (nverdict 228); mutant lib-inner-verdict-off |
| P9 | 3 only when the final verdict does not verify RECOVERY; a run that ended unverified but whose final verdict verified RECOVERY exits 1 (run-trial and wrapper); headers and run sheets updated | run-trial 352-356, header 36-44; wrapper 229-230 | p9-rc (1285); wrapper restore-fails-wrapper-restores (259), indeterminate (447); mutants rt-rc3-kept, r18b-rc3-kept |
| P10 | The review copies run as a set (only T and RB change in rt-op.sh; RB becomes the stub's name). The earlier failure was a review-copy artifact (the copies mapped every rt-op path, which the tests' path guard rejected, and a reboot-event label was renamed on one side only). The wrapper checks one verdict per run; the double INT is tested; mutation results are classified (assertion, watchdog, survived, harness; broken mutants fail the run) | make-review-copy.sh | the review folder's own suite run on gekko (Results) |

Not covered by a test: the launcher's pid-before-Add-Type order (a stalled Add-Type cannot be
produced on demand; the real-Windows tests check the final report); the winpid cross-check's
refusal of a different Windows pid (its matching path runs on the PC; gekko has no /proc winpid);
the pipefail line; admin replies with ok and a non-zero status (the verify case is tested).

## Results

- gekko, final scripts: `run-trial-test.sh` PASS 370 checks; this folder's copies as a set
  (`bash run-trial-test.sh . <dir>`): PASS 370; `modem-m1-run-test.sh` PASS 153 (also started in
  the background, where INT arrives ignored).
- PC (Git Bash): `run-trial-test.sh` 367 of 370 (the 3 below, each fixed and re-run alone);
  `modem-m1-run-test.sh` PASS 153 (started in the background); real Windows:
  `capture-launcher-test.sh` PASS 4, `capture-supervisor-wintest.sh` PASS 8 (final launcher and
  run-trial.sh).
- `run-trial-mutants.sh`: 175 mutants: 172 killed by an assertion, 3 survived (see above: fixed in
  the tests), 0 by the watchdog, 0 harness errors, 0 broken; then on the final test the 3 and the
  17 whose killing case had changed since: 20/20 killed by an assertion.
- `modem-m1-run-mutants.sh`: 45/45 caught by an assertion (0 by the watchdog, 0 broken), on the
  final test.
- Two test-only edits came after the full runs, each re-run on both hosts by itself: `normal`
  reads the launcher's reported Windows pid from the fake (PC), and flash-late-nowithdraw also
  accepts the late worker closing itself as `superseded` (it reached the phone before the restore
  started; the flash still never ran).
- The PC full run (3 h) failed 3 of 370: `normal` and flash-late-nowithdraw (the two edits above,
  before them) and a2-pc-flash (the 45 s hold above); the event-driven hold then passed on gekko
  for a2-pc-flash, a2-pc-reboot and d5-withdraw-retry (1227 checks).

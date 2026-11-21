# Round 17 harness: real-device and Windows rehearsal (plan; round 17b and round 18 updates)

**(Round 18, 2026-11-20) What changes in this plan.** Parts A and B ran with 17b on 2026-11-20 and
passed (B2 could not run). Round 18 (Sol R12d, R12-P) replaced the lock and the capture
supervision, so these steps change before the rehearsal is repeated with the round-18 scripts:
- A0: the rehearsal copy also maps `LF` (the lock file) and `DIAG` (the diagnostics log) into
  `rt-rh/`; the `/dev/block` / `^RB=reboot` grep must still print nothing.
- A1: the `ln -s` checks are gone (no symlink lock any more). Instead, with toybox `flock`. These
  were measured on this phone on 2026-11-20 in `rt-rh/` (logs
  `rehearsal-20261120-r18-flock/`, 11 of 12 plus P1, which settles N8's timing): toybox 0.8.12
  `flock`; `exec 9>>` descriptors are closed on exec in mksh, the group and function forms are
  inherited; exactly one winner in 20 of 20 rounds; `-n` while held fails, after the holder
  exits succeeds; a SIGKILLed holder's child keeps the lock and the lock is free once the child
  exits; a directory as the lock file is refused. The repeat checks the same with the
  round-18 `rt-op.sh` copy: one winner per round, "busy" while held, the child's hold after a
  `kill -9` of its parent, free after the last holder.
- A2: refused workers write nothing into the journal: they appear only in `rt-rh/rt-diag.log`
  (`<id> rejected <op> <pid> busy|not-dispatched`); the journal check counts `start` lines only.
- A3: the killed shell's `dd` holds the lock through its inherited fd 9: a second exec is
  `rejected busy` (diagnostics) until the `dd` ends; after it, `dead`, `abandon` works, and the
  slot is `unresolved` until a restore or a `verify <boot> 8763860c... <id>` resolves it.
- A4: replaced. There is no lock file to break: a lock file that is a directory or a symlink is
  refused (`refused: the lock file ... is not a regular file`), and a held lock is released only by
  its holders' exit.
- A5: a journal write that fails after `start` leaves the op open (`dead`, then `unresolved`).
- A6: also a NUL-only tail, a zeroed line, a journal without its marker and a marker without its
  journal: each says `damaged`; only "neither" is `uninitialized`.
- B1: replaced by the real-Windows job test, `capture-launcher-test.sh <tools dir> <scratch dir>`
  (no phone): a capture's child `ping -t` and grandchild `cmd /c ping -t` die when the launcher
  is stopped by its stop file, when it is killed by its own Windows pid (`taskkill /F`, no `/T`),
  and when the capture exits by itself. It passed 4/4 on this PC on 2026-11-20. The
  `Get-CimInstance` timing is no longer needed (no CIM queries).
- B2 (COM reopen) and B3 (private copies; now two: the capture and the launcher) stay.
- C: the last line of every run is the final verdict; C3's two independent reads stay. C5's
  second-signal path stays mock-only.

(Round 17b) Parts A0-A2 ran on 2026-11-20 (`rehearsal-20261120/`). A0 and A1 passed; A2 stopped
on a liveness defect, fixed in 17b (an op that finds the lock busy tries again for 10 s, and the PC reacts to a refused worker at once). The
rehearsal starts again from A0 with the 17b `rt-op.sh`; A2's expectation is now stricter, and
A2b (the fenced verification), A2c (a reboot command that fails after the request), B1's
Windows-tree record and C5 (a signal after the reboot request) are new.

Sol 6.2 R10c asked for this before any further trial (sleep or M1). The mocks of
`run-trial-test.sh` model the phone and Windows; this plan checks the same things on the real
phone (4.9 Lineage, mksh, toybox) and on the PC. **Nothing here runs without the owner's
approval**; the owner is present for part C.

Rules for parts A and B:
- **No RECOVERY write.** Every phone step uses a rehearsal copy of `rt-op.sh` (A0) whose device
  paths all point into `/data/local/tmp/rt-rh/`. The partition path becomes a scratch file there.
- **No `reboot recovery`.** The only real reboot is a normal one (A7). It boots BOOT, the normal
  4.9 system.
- **Logging:** every step logs to `rehearsal-<date>/` on the PC, and every command and its
  output is kept.
- **Any unexpected result stops the rehearsal.** It is reported; nothing is improvised.

## A. The phone (scratch files only)

A0. **Setup.**
- Push the installed `rt-op.sh` to `/data/local/tmp/rt-rh/rt-op.sh` and check its sha256.
- Make the rehearsal copy on the PC with `sed`. It maps:
  - `D`, `J`, `M` and `PRIV` into `/data/local/tmp/rt-rh/`;
  - `T` to `/data/local/tmp/rt-rh/fake-recovery.img`;
  - `RB` to `/data/local/tmp/rt-rh/fake-reboot.sh`, which only logs.
- Push the copy and check it:
  - `grep -n '/dev/block\|^RB=reboot' rt-rh-op.sh` prints nothing;
  - `grep -n 'rt-rh' rt-rh-op.sh` shows every path line.
- Read back its sha256 on the phone.

A1. **Primitives** (mksh R59, toybox), one line each, output kept:
- `ln -s` exclusivity: 20 rounds, each starting 6 background `ln -s "$i:x" lk` at once. Exactly one
  `ln` succeeds per round, and `readlink lk` names it.
- An `ln -s` over an existing dangling symlink fails, and `rm -f` removes a symlink in one step.
- `setsid sh -c 'sleep 30 & sleep 2' &`: when the leader exits, `kill -0 -- -<pgid>` still
  succeeds while the background sleep lives, and fails after it.
- toybox details:
  - `tail -n 4 | grep -qxF -- <line>`;
  - `sha256sum` output is exactly `<64 hex>  <path>`;
  - `dd conv=fsync` to a scratch file;
  - `cp`, `chmod 700`, `mkdir -p`, `rm -rf`;
  - `read -r` on an unterminated last line returns non-zero with the text kept;
  - `set -f; set -- $line` splits on single spaces.

A2. **Competing claims.**
- In a fresh rehearsal journal (`rt-rh-op.sh init <id>`), dispatch two restores, `a` then `b`, with
  a scratch source of the right hash.
- Launch both execs at the same instant, 10 times.
- Each time: exactly one `start`, and it is `b`'s (17b: before, `b` could give up `rejected busy`
  while `a` held the lock only to refuse itself, and nothing ran); `a` ends `failed superseded`
  or `cancelled`, plus at most a `rejected ... not-dispatched`.
- `rt-rh-op.sh state` shows `clear` after each round.
- The check uses only `grep -F`/`grep -x` patterns (toybox grep has no `\|`).

A2b. **The fenced verification (17b).** In the rehearsal journal, with the scratch RECOVERY
holding the source image:
- `verify <boot> <its sha256>` on a clear journal prints `state clear`, `gen <n> <last line>`,
  `recovery <sha256>`, `ok`; the journal's line count is unchanged;
- with another hash: `mismatch`;
- after a `dispatch` without a launch: `refused: the journal is dispatched ...`, no `recovery`
  line; then a restore cancels it, and `verify` passes again with a new `gen`;
- with the lock held by a live `sleep 30` (made by hand, literal path): `busy` after about 10 s,
  the lock untouched; removed by hand afterwards.

A2c. **A reboot command that fails after the request (17b, Sol R11c e).** With a second fake
reboot script that logs and exits 1 (mapped `RB`, literal path in `rt-rh/`): dispatch and exec a
`reboot-recovery` op. The journal shows `requested`, then `rejected reboot-recovery <pid>
reboot-cmd`, never `failed`; `state` says `reboot-pending`; a restore dispatched after it ends
`failed restore reboot-pending` and the scratch target is untouched.

A3. **A killed writer whose process group lives on.**
- Make the scratch `dd` slow: a 1 GiB source written with `bs=4k`.
- Kill -9 only the `rt-rh-op.sh` shell, not its group.
- While its `dd` runs:
  - `state` shows the op `running`;
  - a second exec is `rejected busy`;
  - `abandon` is refused (writer alive).
- After the `dd` ends: `dead`, `abandon` works, and the next exec breaks the stale lock.

A4. **Lock crash windows.**
- The owner is published with the lock in one `ln -s`, and released by one `rm`, so there is no
  window between creating the lock and publishing its pid, nor between removing the pid and
  removing the lock.
- On the device:
  - a lock left by a dead pid (created by hand) is broken;
  - a lock whose target is not a pid stays busy;
  - a stale `.brk` stays busy (fails closed);
  - each is removed by hand afterwards (literal paths).

A5. **Terminal journal failures.**
- `chattr +i` the rehearsal journal (toybox `chattr`; if the filesystem refuses, record that and
  skip) at three moments:
  - before `dispatch`: refused, nothing launched;
  - after `start`, during a slow scratch `dd`: the write completes, no `done` appears, the op
    stays open and becomes `dead`;
  - before `requested` of a reboot op: `failed journal` is attempted and the fake reboot is
    never called.
- `chattr -i` afterwards.

A6. **Damage.**
- Append each damaged-line form of the test suite to a copy of the rehearsal journal:
  - a truncated verb;
  - a confirm on the same boot;
  - an unterminated last line;
  - a boot going back;
  - a dispatch id reused.
- `state` must say `damaged` each time. A missing journal with its marker present must say
  `damaged`; without the marker, `uninitialized`.

A7. **A delayed request across a normal reboot.**
- In the rehearsal journal, dispatch a `reboot-recovery` op on boot B0 and do NOT launch it.
- Normal reboot: `adb -s <SERIAL> reboot`.
- On B1:
  - launch the B0 dispatch's exec; it must journal `failed reboot-recovery stale-boot` (or
    `rejected`) and the fake reboot must log nothing;
  - `state` treats the B0 dispatch as dead, and an earlier `requested` entry (made with the fake
    reboot) as `reboot-happened`, closed by `confirm`.

## B. Windows (the PC; no phone needed)

B1. **Survivor identification.**
- Run the supervisor (a copy of `run-trial.sh`'s `cap_start` / `sup_result` in a scratch script)
  over a PowerShell stub that:
  - opens the serial adapter's COM port;
  - writes with no reader (or `Start-Sleep` in a `try`/`finally` that never finishes);
  - starts a child `ping -t`.
- At the deadline:
  - one `taskkill /PID <its Windows pid> /T /F`, never a bash pid;
  - the record names the Windows pids of any survivors;
  - `tasklist` agrees.
- (17b, Sol R11c f) A second stub exits by itself while its `ping -t` child keeps running: the
  record says `tree <the ping's Windows pid>`, the ping is ended by its Windows pid, the run
  counts the capture as failed, and `tasklist` shows no ping left. A stub whose child ends first:
  `tree clear`. Time one `Get-CimInstance Win32_Process` query on this PC (the supervisor runs one
  every 10 s during a capture).

B2. **COM reopen.**
- After B1 (and after ending any survivor by its Windows pid), the installed
  `romram-capture.ps1` opens the same COM port at once.
- If it cannot, record the time until it can: the run sheet's "end the survivor before the next
  attempt" rule depends on it.

B3. **Private copies.** One `run-trial.sh` dry start with a phone that is absent: it refuses in
the preflight; check that it left no `rt-cap.*` directory in `%TEMP%`.

## C. Attended end-to-end rehearsal (owner present; not M1)

C1. **Pack.** A pack that has run before and returns by itself: `modem-m0-r8` (warm PASS
2026-11-19).
- `restore-after-hang.sh --init-journal` once, right after a normal reboot, over a verified normal
  RECOVERY.
- Then the agent's full pre-check, including `--status`.

C2. **Run.** `run-trial.sh <copy of modem-m0-r8> 600 romram-capture.ps1 <its recovery.img sha256>`
with `EXPECT_CAP_SHA256` set. Watch:
- the dispatch, start, done and requested lines of the phone journal;
- the supervisor record;
- the return;
- the confirm and restore lines.

C3. **Independent read-back.** After rc 0:
- `sha256sum /dev/block/by-name/RECOVERY`;
- a second path: `dd if=/dev/block/by-name/RECOVERY bs=4194304 | sha256sum`;
- both read as root over the USB serial.

Both must be `8763860c…`, and `--status` must say nothing is open. Keep the journal
(`journal-tail.txt`) and every log.

C4. **Interruption.** One more run of the same pack, with `kill -TERM` sent to `run-trial.sh` (not
to its children) during the flash write.
- It must finish the write, restore, verify, and exit 143.
- The journal must show `done flash`, then a `done restore`, and nothing open.

C5. **A signal after the reboot request (17b).** One more run of the same pack, with one
`kill -TERM` sent to `run-trial.sh` (not to its children) right after the phone journal shows
`requested reboot-recovery`.
- It logs `interrupted (TERM) after the reboot request: following the phone ...` and stops the
  capture.
- It follows the trial and the return, confirms the reboot, restores and verifies RECOVERY, and
  exits 143.
- The second-signal path (exit 3, `RECOVERY MAY BE ARMED`) is tested only in the mocks: on the
  phone it would leave the trial image in RECOVERY.

Only after A, B and C pass do the sleep trials and M1 resume.

# panic-harness fix round 3 (lead items, preflight facts of 2026-11-25), for review

Branch `panic-harness`, on top of 2597379. Brief: `C:\Users\Patrick\tools\BRIEF-panic-harness-fix3.md`.
Spec: `C:\Users\Patrick\tools\panic-restart-design-r8.md` (A1.4 as corrected 2026-11-25, A3.4 item 4,
A10 preflight, A10.4, A0 acceptance).

## Non-panic runs (18f) unchanged

rt-op.sh, rt-journal.sh, restore-after-hang.sh and capture-launcher.ps1 are untouched. run-trial.sh
changes only `pt_a93_pre`, `pt_after`, `pt_dl_note` (all called only with `--panic-step`) and a
header comment. The non-panic run-trial-test.sh section is unchanged.

## Items -> code

| # | Change | Where |
|---|---|---|
| 1 | PARAM env from the LIVE raw block at 0x700000: `PT_PARAM_CMD` = one `dd bs=4096 skip=1792 count=1`, `od -An -tx4 -v -N 628`, `sed -n "1p;33,40p"` (line 1 = magic + 3 header words, lines 33-40 = int array words 0..28 at 0x200; 33 words, nothing else). `pt_param_parse` fails closed unless exactly 9 lines in od's layout (4 words each, the last 1), every word 8 lowercase hex digits, and word 0 is `cafe0003` (`PT_PARAM_BAD=magic`, the wrong value never printed; else `short`). A9.3 pre-check: no magic or not read whole = refused, no trial boot. E6 after a return: `nomagic` (read whole, bad magic) is recorded and is a series stop in panic-score.pl; unreadable stays fix2's "E6 0 missing" | panic-lib.sh `PT_PARAM_CMD`, `pt_param_parse`; run-trial.sh `pt_a93_pre`, `pt_after`; panic-score.pl series-stop list |
| 2 | odin-ui.ps1 reads Odin by Win32: child windows by `GetDlgCtrlID` (EnumChildWindows covers the hidden Options tab), text by `WM_GETTEXTLENGTH`+`WM_GETTEXT`, checkboxes by `BM_GETCHECK` (both via `SendMessageTimeout`, 3 s, abort if hung; any failure refuses), AP and Start by a posted `BM_CLICK` (as rollback\odin-click.ps1). `$Ids` from the map: BL 1045, CP 1043, CSC 1044 (empty), AP 1036/1042, Start 1028, Re-Partition 1018, Nand Erase 1051, Auto Reboot 1019 with names ' Re-Partition', ' Nand Erase', ' Auto Reboot' (exact, leading space). Required: all three **unticked** (BM_GETCHECK 0; 1 and 2 refuse). Auto Reboot off: A3.4 item 4 and A10.4 list it among the controls that must be unticked; the phone stays in Download Mode after PASS and the A10.4 "leaving Download Mode" force restart follows. `status` dumps child windows (id, class, text, check). Only setap's Windows file dialog still uses UI Automation | odin-ui.ps1 `OdinW32`, `Find-Hwnds`, `One-Hwnd`, `Read-Text`, `Read-Check`, `Post-Click`, `Get-GuiState`, `Test-GuiState`, `setap`, `start` |
| 3 | `daily-boot.tar` established: stock N960FXXU9FVG2 `CROWNLTE_EUR_OPEN.pit` (sha256 e9777131...f594) maps BOOT (id 10) <- boot.img, 14080 x 4 KiB = 57671680 = the BOOT backup; RECOVERY (id 11) <- recovery.img. ODIN-ALLOWLIST.txt (staging) carries the evidence; new pin f35b6a08...748b in both `PT_ALLOWLIST_SHA256` and `$AllowSha256` | panic-lib.sh:30-32; odin-ui.ps1 `$AllowSha256`; staging rollback\ODIN-ALLOWLIST.txt |
| 4 | Forced-restart wording of the owner's A0 acceptance: P0x prompt and the A10.4 step after a missed deadline say "hold Power + Volume Down; release as soon as the screen goes black" (the old "7-10 s" removed) | panic-trial.sh P0x; run-trial.sh `pt_dl_note`; staging INSTALL.md 3b |

## Tests

- panic-harness-test.sh `fix3-param`: a 4 KiB fixture block (zero but for the magic and env[0,2,4,0x1c])
  whose sha256 equals the 2026-11-25 read-only dump's block masked the same way (computed on the PC;
  the dump never leaves the PC), placed at 0x700000 of a sparse image; the real `PT_PARAM_CMD` run by
  `sh`; REBOOT_MODE 4 / FORCE_UPLOAD 9 from the right words; word 29 never read; wrong magic (not
  printed); only the factory copy at the start; short read; no output; fix2's 29-word output; layout,
  hex, case. Scorer: E6 `nomagic` is a series stop (P0a, P8), unreadable alone is not. P0x prompt words.
- run-trial-test.sh: the mock runs `PT_PARAM_CMD` for real on a sparse image (factory copy with
  REBOOT_MODE 4 at the start, raw block at 0x700000); `fix3-a93-magic`, `fix3-e6-magic`, `fix3-e6-four`,
  the A10.4 words; the A9.3 read is the raw block, never adv-env.img.
- odin-ui-guitest.ps1 (PC): the control table against the map; Get-GuiState/Test-GuiState with
  mocked HWND reads (each field, each box ticked/indeterminate, wrong/unspaced names, missing and
  duplicate ids, WM_GETTEXT/BM_GETCHECK failures, the pre-Start comparison); and odin-ui.ps1's own
  `OdinW32` and unmocked Find-Hwnds/One-Hwnd/Read-Text/Read-Check on hidden test windows (EDITs,
  BS_AUTOCHECKBOX buttons inside a hidden child, a duplicate id, a destroyed window).
  The real-window cases found a bug before commit (Find-Hwnds returned a wrapped array: any id
  counted once).
- Mutants: panic-harness-mutants.sh `l-param-*` (10), `s-e6-nomagic-off`, `t-p0x-prompt-old`;
  run-trial-mutants.sh `rt-panic-param-magic-ignored`, `rt-panic-e6-nomagic-unrecorded`,
  `rt-panic-a104-text-old`; new panic-pc-mutants.sh (PC, 17 mutants of odin-ui.ps1's Win32 reads and
  start checks, run against panic-pc-test.sh).

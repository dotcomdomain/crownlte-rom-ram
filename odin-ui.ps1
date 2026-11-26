# odin-ui.ps1 (panic r8 A3.4 item 4, A10.4): Odin3 v3.14.1, restores only. (fix3, item 2) UI
# Automation shows every Odin control as a Pane with no Value/Toggle/Invoke pattern (control map of
# 2026-11-25, panic-harness-staging\odin-controls-win32-20261125.txt), so Odin's controls are found
# as child windows by GetDlgCtrlID, text fields and names are read with WM_GETTEXT, checkboxes with
# BM_GETCHECK, and the AP and Start buttons are pressed by posting BM_CLICK (as
# rollback\odin-click.ps1 does). Only the Windows file dialog of setap still uses UI Automation.
#   launch               start Odin
#   status               dump every child window of Odin (id, class, text, BM_GETCHECK): with Odin
#                        open and NO phone attached it shows the control IDs below (A10 preflight)
#   setap <name>         put <this dir>\<name> into the AP field; <name> must be an entry of
#                        ODIN-ALLOWLIST.txt (this dir) whose file is there
#   verify <name>        offline (no Odin): the allowlist entry and its archive (sha256, the single
#                        member, its sha256) as start checks them; prints the mapping state
#   check                every check of "start", without pressing Start
#   start                presses Start (control 1028) only if: the AP field (1042) holds the full
#                        path of an allowlisted file whose boot.img/recovery.img -> partition mapping
#                        is established; (fix1) that file is hashed FIRST (its sha256, its single tar
#                        member (name, size) and the member's sha256 as listed); THEN the GUI state
#                        is read once and checked: the AP path unchanged, BL, CP, CSC and (fix5)
#                        USERDATA empty, (fix5) AP's enable checkbox ticked and those of BL, CP,
#                        CSC and USERDATA unticked, Re-Partition, Nand Erase and Auto Reboot
#                        unticked (BM_GETCHECK 0; each checkbox's WM_GETTEXT name is checked too:
#                        Odin's labels, or empty for the enable boxes); then, immediately before
#                        pressing Start, every checked control and the AP path are read again and
#                        must equal what was checked. Anything else: refused, nothing pressed (exit 3).
# ODIN-ALLOWLIST.txt: '#' comments; one line per archive: <name> <tar sha256> <member> <member
# bytes> <member sha256> <partition> <established|pending>. (fix1, finding 6) The file is pinned
# here by its sha256 ($AllowSha256, the same pin as panic-lib.sh PT_ALLOWLIST_SHA256, which
# run-trial.sh compares with this line): it is read once, hashed, and parsed from the bytes hashed;
# any other content refuses every action that uses it. A change of the allowlist (e.g. the
# boot.img -> BOOT mapping established) is a reviewed change of both pins.
param(
  [ValidateSet('launch', 'setap', 'status', 'verify', 'check', 'start', 'log')] [string]$Action = 'status',
  [string]$Name = ''
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$OdinDir = 'C:\Users\Patrick\Downloads\Codex Projects\kernel-upgrade\Odin3-v3.14.1'
$Here = $PSScriptRoot
$AllowFile = Join-Path $Here 'ODIN-ALLOWLIST.txt'
# (fix1, finding 6) the pinned allowlist; (fix3, item 3) both mappings established (daily-boot.tar:
# boot.img -> BOOT from the stock PIT CROWNLTE_EUR_OPEN.pit; the evidence is in the allowlist)
# (fix4) daily-boot.tar rebuilt for the Magisk 31.1 daily BOOT (4588811e...c0b4, backups-20261125-boot-magisk31)
$AllowSha256 = '8dc52365cb9c80d3a643dbb9e2586ec3415c3308e9e06e9dfd1a00085a5bd5aa'
# (fix3, item 2) Control IDs (GetDlgCtrlID) of Odin3 v3.14.1 from the Win32 control map read
# 2026-11-25 with Odin open and no phone attached: AP button 1036, AP field 1042, Start 1028; the
# entries below with the expected WM_GETTEXT name of each checkbox (Odin's labels start with a
# space; checked exactly, so a wrong id cannot pass). The file fields are Edits whose text is the
# path (no name of their own). Auto Reboot must be UNTICKED (A3.4 item 4, A10.4: after the flash the
# phone stays in Download Mode and the owner leaves it by the A10.4 force restart).
$ApButton = '1036'; $ApField = '1042'; $StartButton = '1028'
# (fix5, item 1) also the USERDATA file field (1049, empty) and the enable checkbox beside each file
# field (no text of their own in the map, so their WM_GETTEXT name must be empty): AP's 1031 TICKED
# (Odin flashes a slot only while its box is ticked; setap's file choice ticks it), BL 1034, CP
# 1032, CSC 1033 and USERDATA 1047 UNTICKED. Want: the BM_GETCHECK value start requires.
$Ids = @{
  BL          = @{ Id = '1045'; Name = '' }	# the BL file field (an Edit): must be empty
  CP          = @{ Id = '1043'; Name = '' }	# the CP file field: must be empty
  CSC         = @{ Id = '1044'; Name = '' }	# the CSC file field: must be empty
  USERDATA    = @{ Id = '1049'; Name = '' }	# the USERDATA file field: must be empty
  APOn        = @{ Id = '1031'; Name = ''; Want = '1' }	# AP's enable checkbox: ticked
  BLOn        = @{ Id = '1034'; Name = ''; Want = '0' }	# BL's enable checkbox: unticked
  CPOn        = @{ Id = '1032'; Name = ''; Want = '0' }	# CP's enable checkbox: unticked
  CSCOn       = @{ Id = '1033'; Name = ''; Want = '0' }	# CSC's enable checkbox: unticked
  USERDATAOn  = @{ Id = '1047'; Name = ''; Want = '0' }	# USERDATA's enable checkbox: unticked
  RePartition = @{ Id = '1018'; Name = ' Re-Partition'; Want = '0' }	# Options checkbox: unticked
  NandErase   = @{ Id = '1051'; Name = ' Nand Erase'; Want = '0' }	# Options checkbox: unticked
  AutoReboot  = @{ Id = '1019'; Name = ' Auto Reboot'; Want = '0' }	# Options checkbox: unticked
}
$Fields = 'BL', 'CP', 'CSC', 'USERDATA'
$Boxes = 'APOn', 'BLOn', 'CPOn', 'CSCOn', 'USERDATAOn', 'RePartition', 'NandErase', 'AutoReboot'
$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$PC = [System.Windows.Automation.PropertyCondition]
Add-Type @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public static class OdinW32 {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr p, EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, StringBuilder l, uint f, uint t, out IntPtr r);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  const uint SMTO = 0x0003, WAIT = 3000;	// SMTO_BLOCK | SMTO_ABORTIFHUNG, 3 s
  public static IntPtr[] Children(IntPtr p) {
    List<IntPtr> l = new List<IntPtr>();
    EnumChildWindows(p, delegate(IntPtr h, IntPtr x) { l.Add(h); return true; }, IntPtr.Zero);
    return l.ToArray();
  }
  public static IntPtr[] ChildrenById(IntPtr p, int id) {
    List<IntPtr> l = new List<IntPtr>();
    foreach (IntPtr h in Children(p)) { if (GetDlgCtrlID(h) == id) l.Add(h); }
    return l.ToArray();
  }
  public static string Class(IntPtr h) { StringBuilder s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  // WM_GETTEXTLENGTH, then WM_GETTEXT, which must copy exactly that many characters; null when
  // either call fails or times out
  public static string Text(IntPtr h) {
    IntPtr r;
    if (SendMessageTimeout(h, 0x000E, IntPtr.Zero, IntPtr.Zero, SMTO, WAIT, out r) == IntPtr.Zero) return null;
    long n = r.ToInt64(); if (n < 0 || n > 32767) return null;
    StringBuilder s = new StringBuilder((int)n + 2);
    if (SendMessageTimeout(h, 0x000D, (IntPtr)(n + 1), s, SMTO, WAIT, out r) == IntPtr.Zero) return null;
    if (r.ToInt64() != n || s.Length != n) return null;
    return s.ToString();
  }
  // BM_GETCHECK: 0 unticked, 1 ticked, 2 indeterminate; -1 when the call fails or times out
  public static int Check(IntPtr h) {
    IntPtr r;
    if (SendMessageTimeout(h, 0x00F0, IntPtr.Zero, IntPtr.Zero, SMTO, WAIT, out r) == IntPtr.Zero) return -1;
    return (int)r.ToInt64();
  }
}
"@

function Refuse([string]$why) { [Console]::Out.WriteLine("refused: $why (nothing pressed)"); exit 3 }
function Get-Odin {
  $p = Get-Process | Where-Object { $_.ProcessName -like 'Odin3*' } | Select-Object -First 1
  if (-not $p) { return $null }
  $c = New-Object $PC ($AE::ProcessIdProperty, $p.Id)
  return $AE::RootElement.FindFirst($TS::Children, $c)
}
# (fix3, item 2) Win32 access to Odin's controls. Find-Hwnds, Read-Text, Read-Check and Post-Click are
# the only functions that touch Odin's controls (odin-ui-guitest.ps1 replaces them with mocks).
function Odin-Hwnd($w) {
  $h = [IntPtr]$w.Current.NativeWindowHandle
  if ($h -eq [IntPtr]::Zero) { Refuse 'the Odin window has no window handle' }
  return $h
}
# (unrolled on output: the caller collects the handles with @(...))
function Find-Hwnds($w, [int]$id) { return [OdinW32]::ChildrenById((Odin-Hwnd $w), $id) }
# One-Hwnd: the one child window of Odin with that control ID (none or several: refused)
function One-Hwnd($w, [string]$id) {
  if ($id -notmatch '^[1-9][0-9]*$') { Refuse "control ID '$id' is not a number" }
  $all = @(Find-Hwnds $w ([int]$id))
  if ($all.Count -ne 1) { Refuse "control $id found $($all.Count) times, not once" }
  return $all[0]
}
function Read-Text($h) { $t = [OdinW32]::Text($h); if ($null -eq $t) { Refuse "WM_GETTEXT failed on window $h" }; return $t }
function Read-Check($h) { $c = [OdinW32]::Check($h); if ($c -lt 0) { Refuse "BM_GETCHECK failed on window $h" }; return [string]$c }
# BM_CLICK, posted (a modal file dialog or the flash must not block this script)
function Post-Click($h) { if (-not [OdinW32]::PostMessage($h, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)) { Refuse "BM_CLICK could not be posted to window $h" } }
function Show-State($w) {
  foreach ($h in [OdinW32]::Children((Odin-Hwnd $w))) {
    $c = [OdinW32]::Class($h); $t = [OdinW32]::Text($h); $k = ''
    if ($c -eq 'Button') { $k = [OdinW32]::Check($h) }
    '{0,-6} {1,-14} text="{2}" check={3}' -f ([OdinW32]::GetDlgCtrlID($h)), $c, $t, $k
  }
}
# the allowlist: name -> entry
function Read-Allow {
  if (-not (Test-Path -LiteralPath $AllowFile -PathType Leaf)) { Refuse "$AllowFile is missing" }
  # (fix1, finding 6) read once, hashed, and parsed from exactly the bytes that were hashed
  $raw = [IO.File]::ReadAllBytes($AllowFile)
  $sha = [Security.Cryptography.SHA256]::Create()
  $ah = Hex ($sha.ComputeHash($raw))
  if ($ah -cne $AllowSha256) { Refuse "$AllowFile has sha256 $ah, not the pinned $AllowSha256" }
  foreach ($b in $raw) { if (($b -lt 0x20 -or $b -gt 0x7e) -and $b -ne 0x0a -and $b -ne 0x0d -and $b -ne 0x09) { Refuse "$AllowFile is not plain ASCII" } }
  $h = @{}
  foreach ($l in ([Text.Encoding]::ASCII.GetString($raw) -split "`n")) {
    $t = $l.Trim()
    if ($t -eq '' -or $t.StartsWith('#')) { continue }
    $f = $t -split '\s+'
    if ($f.Count -ne 7 -or $f[1] -cnotmatch '^[0-9a-f]{64}$' -or $f[4] -cnotmatch '^[0-9a-f]{64}$' -or $f[3] -notmatch '^[1-9][0-9]*$' -or
        ($f[6] -cne 'established' -and $f[6] -cne 'pending') -or $f[0] -cnotmatch '^[a-z0-9._-]+\.tar$') { Refuse "malformed allowlist line: $t" }
    if ($h.ContainsKey($f[0])) { Refuse "allowlist names $($f[0]) twice" }
    $h[$f[0]] = @{ Name = $f[0]; TarSha = $f[1]; Member = $f[2]; Bytes = [int64]$f[3]; MemberSha = $f[4]; Part = $f[5]; Map = $f[6] }
  }
  return $h
}
function Hex($bytes) { return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '') }
# the archive: its sha256, then exactly one regular member (ustar header), its sha256, and only zero
# bytes after it
function Test-Tar($path, $ent) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $fs = [IO.File]::OpenRead($path)
  try { $h = Hex ($sha.ComputeHash($fs)) } finally { $fs.Dispose() }
  if ($h -cne $ent.TarSha) { Refuse "${path} has sha256 $h, not the allowlisted $($ent.TarSha)" }
  $fs = [IO.File]::OpenRead($path)
  try {
    $hdr = New-Object byte[] 512
    if ($fs.Read($hdr, 0, 512) -ne 512) { Refuse "${path}: no tar header" }
    $nm = [Text.Encoding]::ASCII.GetString($hdr, 0, 100).TrimEnd([char]0)
    $pre = [Text.Encoding]::ASCII.GetString($hdr, 345, 155).TrimEnd([char]0)
    if ($pre -ne '') { $nm = "$pre/$nm" }
    $szs = [Text.Encoding]::ASCII.GetString($hdr, 124, 12).Trim([char]0, ' ')
    if ($szs -notmatch '^[0-7]+$') { Refuse "${path}: bad member size field" }
    $sz = [Convert]::ToInt64($szs, 8)
    $type = [char]$hdr[156]
    if (($type -ne '0' -and $type -ne [char]0) -or $nm -cne $ent.Member -or $sz -ne $ent.Bytes) { Refuse "${path} member '$nm' ($sz bytes, type '$type') is not $($ent.Member) ($($ent.Bytes) bytes)" }
    $m = [Security.Cryptography.SHA256]::Create(); $buf = New-Object byte[] 1048576; $left = $sz
    while ($left -gt 0) {
      $n = $fs.Read($buf, 0, [int][Math]::Min($buf.Length, $left))
      if ($n -le 0) { Refuse "${path}: member truncated" }
      [void]$m.TransformBlock($buf, 0, $n, $null, 0); $left -= $n
    }
    [void]$m.TransformFinalBlock($buf, 0, 0)
    $mh = Hex $m.Hash
    if ($mh -cne $ent.MemberSha) { Refuse "${path} member $nm has sha256 $mh, not $($ent.MemberSha)" }
    $pad = (512 - ($sz % 512)) % 512
    [void]$fs.Seek($pad, [IO.SeekOrigin]::Current)
    while (($n = $fs.Read($buf, 0, $buf.Length)) -gt 0) { for ($i = 0; $i -lt $n; $i++) { if ($buf[$i] -ne 0) { Refuse "${path} holds more than one member" } } }
  } finally { $fs.Dispose() }
}
# Get-GuiState: one read of every control start checks: an ordered list of "<key>|<name>|<value>"
# (AP and the BL, CP, CSC, USERDATA fields: no name, the field's WM_GETTEXT; (fix5, item 1) the
# five enable checkboxes and the options: the checkbox's WM_GETTEXT name and its BM_GETCHECK)
function Get-GuiState($w) {
  $s = New-Object 'System.Collections.Generic.List[string]'
  $h = One-Hwnd $w $ApField; $v = Read-Text $h; $s.Add("AP||$v")
  foreach ($k in $Fields) { $h = One-Hwnd $w $Ids[$k].Id; $v = Read-Text $h; $s.Add("$k||$v") }
  foreach ($k in $Boxes) { $h = One-Hwnd $w $Ids[$k].Id; $n = Read-Text $h; $v = Read-Check $h; $s.Add("$k|$n|$v") }
  return ,$s.ToArray()
}
# Test-GuiState <state> <AP path>: the checks of A3.4 item 4 on one read of the GUI; (fix5, item 1)
# every expected control exactly once (a state without one refuses too)
function Test-GuiState($st, [string]$tar) {
  $seen = @{}
  foreach ($e in $st) {
    $p = $e.Split('|', 3); $k = $p[0]; $n = $p[1]; $v = $p[2]
    if ($seen.ContainsKey($k)) { Refuse "control state '$k' read twice" }
    $seen[$k] = 1
    if ($k -ceq 'AP') { if ($v -cne $tar) { Refuse "the AP field holds '$v', not $tar" } }
    elseif ($k -cin $Fields) {
      if ($n -cne '') { Refuse "control $($Ids[$k].Id) is '$n', not the $k field" }
      if ($v -cne '') { Refuse "$k is not empty ('$v')" } }
    elseif ($k -cin $Boxes) {
      $lbl = if ($Ids[$k].Name -ne '') { $Ids[$k].Name.Trim() } else { "the $($k -replace 'On$', '') enable checkbox ($($Ids[$k].Id))" }
      if ($n -cne $Ids[$k].Name) { Refuse "control $($Ids[$k].Id) is '$n', not '$($Ids[$k].Name)'" }
      if ($v -cne $Ids[$k].Want) {
        if ($Ids[$k].Want -ceq '1') { Refuse "$lbl is not ticked (BM_GETCHECK $v): Odin flashes AP only while it is ticked" }
        Refuse "$lbl is not unticked (BM_GETCHECK $v): untick it first" } }
    else { Refuse "unexpected control state '$k'" }
  }
  foreach ($k in @('AP') + $Fields + $Boxes) { if (-not $seen.ContainsKey($k)) { Refuse "control state '$k' was not read" } }
}
# Test-Start: (fix1, finding 6) the allowlist (pinned), the AP field's file hashed FIRST, then one
# read of the GUI checked; returns the entry and that checked state
function Test-Start($w) {
  foreach ($k in $Ids.Keys) { if ($Ids[$k].Id -eq '') { Refuse "control ID of $k not yet fixed from the status dump (A10 preflight)" } }
  $allow = Read-Allow
  $ap = Read-Text (One-Hwnd $w $ApField)
  $ent = $null
  foreach ($e in $allow.Values) { if ($ap -ceq (Join-Path $Here $e.Name)) { $ent = $e } }
  if (-not $ent) { Refuse "the AP field holds '$ap', not the full path of an allowlisted file in $Here" }
  if ($ent.Map -cne 'established') { Refuse "$($ent.Name): its $($ent.Member) -> $($ent.Part) mapping is not established (A10 preflight)" }
  $tar = Join-Path $Here $ent.Name
  if (-not (Test-Path -LiteralPath $tar -PathType Leaf)) { Refuse "$tar is missing" }
  Test-Tar $tar $ent
  $st = Get-GuiState $w
  Test-GuiState $st $tar
  return @{ Ent = $ent; State = $st }
}

switch ($Action) {
  'launch' {
    if (-not (Get-Odin)) { Start-Process -FilePath (Join-Path $OdinDir 'Odin3 v3.14.1.exe') -WorkingDirectory $OdinDir; Start-Sleep 4 }
    $w = Get-Odin; if (-not $w) { throw 'Odin window not found' }
    "window: $($w.Current.Name)"
  }
  'setap' {
    $allow = Read-Allow
    if (-not $allow.ContainsKey($Name)) { Refuse "'$Name' is not in $AllowFile" }
    $tar = Join-Path $Here $Name
    if (-not (Test-Path -LiteralPath $tar -PathType Leaf)) { Refuse "$tar is missing" }
    $w = Get-Odin; if (-not $w) { throw 'Odin not running' }
    # (fix3, item 2) the AP button by a posted BM_CLICK (it has no Invoke pattern)
    Post-Click (One-Hwnd $w $ApButton)
    Start-Sleep 2
    $dlg = $null
    for ($i = 0; $i -lt 20 -and -not $dlg; $i++) {
      $c = New-Object $PC ($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
      $dlg = $w.FindFirst($TS::Children, $c)
      if (-not $dlg) { $dlg = $AE::RootElement.FindFirst($TS::Children, (New-Object $PC ($AE::NameProperty, 'Open'))) }
      if (-not $dlg) { Start-Sleep -Milliseconds 500 }
    }
    if (-not $dlg) { throw 'file dialog not found' }
    $fn = $dlg.FindFirst($TS::Descendants, (New-Object $PC ($AE::AutomationIdProperty, '1148')))
    $fn.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($tar)
    $open = $dlg.FindFirst($TS::Descendants, (New-Object $PC ($AE::AutomationIdProperty, '1')))
    $open.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Start-Sleep 4
    $v = Read-Text (One-Hwnd $w $ApField)
    "AP set: $v"
    if ($v -cne $tar) { Refuse "the AP field holds '$v', not $tar" }
  }
  'status' { $w = Get-Odin; if (-not $w) { 'Odin not running' } else { Show-State $w } }
  'verify' {
    $allow = Read-Allow
    if (-not $allow.ContainsKey($Name)) { Refuse "'$Name' is not in $AllowFile" }
    $ent = $allow[$Name]
    if (-not (Test-Path -LiteralPath (Join-Path $Here $Name) -PathType Leaf)) { Refuse "$(Join-Path $Here $Name) is missing" }
    Test-Tar (Join-Path $Here $Name) $ent
    "verified: $Name = $($ent.Member) -> $($ent.Part), mapping $($ent.Map)"
  }
  'check' {
    $w = Get-Odin; if (-not $w) { Refuse 'Odin not running' }
    $r = Test-Start $w; $ent = $r.Ent
    "check passed: $($ent.Name) ($($ent.Member) -> $($ent.Part)); Start not pressed"
  }
  'start' {
    $w = Get-Odin; if (-not $w) { Refuse 'Odin not running' }
    $r = Test-Start $w; $ent = $r.Ent
    $btn = One-Hwnd $w $StartButton
    # (fix1, finding 6) immediately before Start: every checked control and the AP path, read again,
    # must equal the state that was checked
    $now = Get-GuiState $w
    if (($now -join "`n") -cne ($r.State -join "`n")) { Refuse 'the Odin controls changed after they were checked' }
    Post-Click $btn
    "Start pressed (BM_CLICK posted): $($ent.Name) ($($ent.Member) -> $($ent.Part))"
  }
}

# odin-ui-guitest.ps1 -Src <odin-ui.ps1> (panic fix1; fix3 item 2: the Win32 reads; used by
# panic-pc-test.sh): parses odin-ui.ps1 and runs its own functions with no Odin and no phone. One
# "ok <case>" line per case, "FAIL <case>" otherwise, then "cases <n>".
#  - the control table ($Ids, AP button/field, Start) against the Win32 control map of 2026-11-25;
#  - mocked: Find-Hwnds, Read-Text and Read-Check (the only functions that touch Odin's windows)
#    replaced by a fake window table; Get-GuiState + Test-GuiState on it; the pre-Start comparison;
#  - real: odin-ui.ps1's OdinW32 class (EnumChildWindows/GetDlgCtrlID, WM_GETTEXT, BM_GETCHECK)
#    and its unmocked Find-Hwnds/One-Hwnd/Read-Text/Read-Check on hidden windows this script
#    creates (EDIT fields and BS_AUTOCHECKBOX buttons with Odin's control IDs; the options inside
#    a hidden child, as on Odin's hidden Options tab).
param([string]$Src)
$errs = $null; $tok = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Src, [ref]$tok, [ref]$errs)
if ($errs.Count) { "PARSE ERRORS: $($errs.Count)"; $errs | ForEach-Object { $_.Message }; exit 1 }
"parse ok"
$script:n = 0
function Ok($name, [bool]$c, $why = '') { $script:n++; if ($c) { "ok   $name" } else { "FAIL $name $why" } }
# odin-ui.ps1's own definitions: the functions, the control table, the OdinW32 class
$want = 'Test-GuiState', 'Get-GuiState', 'One-Hwnd', 'Find-Hwnds', 'Odin-Hwnd', 'Read-Text', 'Read-Check'
$fns = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($f in $fns) { if ($f.Name -in $want) { Invoke-Expression $f.Extent.Text } }
$asg = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Parent -is [System.Management.Automation.Language.NamedBlockAst] }, $false)
foreach ($a in $asg) { if ($a.Left.Extent.Text -in '$Ids', '$ApButton', '$ApField', '$StartButton') { Invoke-Expression $a.Extent.Text } }
$at = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -eq 'Add-Type' -and $args[0].Extent.Text -like '*class OdinW32*' }, $true)
foreach ($a in $at) { Invoke-Expression $a.Extent.Text }
function Refuse([string]$why) { throw "refused: $why" }
function T($name, [scriptblock]$body, $want) {
  $r = 'pass'; try { & $body } catch { $r = "$_" }
  Ok $name (($want -eq 'pass' -and $r -eq 'pass') -or ($want -ne 'pass' -and $r -like "*$want*")) "-> $r"
}

# ---- the control table (Win32 map, odin-controls-win32-20261125.txt) ----
$map = @{ BL = '1045|'; CP = '1043|'; CSC = '1044|'; RePartition = '1018| Re-Partition'; NandErase = '1051| Nand Erase'; AutoReboot = '1019| Auto Reboot' }
$tab = $true
foreach ($k in $map.Keys) { if ("$($Ids[$k].Id)|$($Ids[$k].Name)" -cne $map[$k]) { $tab = $false } }
Ok 'control table = the Win32 map (BL 1045, CP 1043, CSC 1044, Re-Partition 1018, Nand Erase 1051, Auto Reboot 1019, names with the leading space)' ($tab -and $Ids.Count -eq 6)
Ok 'AP button 1036, AP field 1042, Start 1028' ("$ApButton $ApField $StartButton" -eq '1036 1042 1028')

# ---- mocked HWND reads ----
$tar = 'C:\x\daily-boot.tar'
function New-Fake {
  # id -> handles; handle -> text / check state
  $script:FH = @{ 1042 = @(42); 1045 = @(45); 1043 = @(43); 1044 = @(44); 1018 = @(18); 1051 = @(51); 1019 = @(19) }
  $script:FT = @{ 42 = $tar; 45 = ''; 43 = ''; 44 = ''; 18 = ' Re-Partition'; 51 = ' Nand Erase'; 19 = ' Auto Reboot' }
  $script:FC = @{ 18 = 0; 51 = 0; 19 = 0 }
}
function Find-Hwnds($w, [int]$id) { if ($script:FH.ContainsKey($id)) { return [IntPtr[]]@($script:FH[$id] | ForEach-Object { [IntPtr]$_ }) }; return [IntPtr[]]@() }
function Read-Text($h) { $k = [int]$h.ToInt64(); if (-not $script:FT.ContainsKey($k) -or $null -eq $script:FT[$k]) { Refuse "WM_GETTEXT failed on window $h" }; return $script:FT[$k] }
function Read-Check($h) { $k = [int]$h.ToInt64(); if (-not $script:FC.ContainsKey($k) -or $script:FC[$k] -lt 0) { Refuse "BM_GETCHECK failed on window $h" }; return [string]$script:FC[$k] }
$W0 = $null
function G { $st = Get-GuiState $W0; Test-GuiState $st $tar }
New-Fake; $st = Get-GuiState $W0
Ok 'Get-GuiState: AP, BL, CP, CSC by WM_GETTEXT; the options by WM_GETTEXT name and BM_GETCHECK, in order' (($st -join ';') -ceq "AP||$tar;BL||;CP||;CSC||;RePartition| Re-Partition|0;NandErase| Nand Erase|0;AutoReboot| Auto Reboot|0") ($st -join ';')
New-Fake; T 'good state' { G } 'pass'
New-Fake; $FT[42] = 'C:\x\other.tar'; T 'AP holds another file' { G } 'AP field'
New-Fake; $FT[45] = 'C:\bl.tar'; T 'BL not empty' { G } 'BL is not empty'
New-Fake; $FT[43] = 'C:\cp.tar'; T 'CP not empty' { G } 'CP is not empty'
New-Fake; $FT[44] = 'C:\csc.tar'; T 'CSC not empty' { G } 'CSC is not empty'
New-Fake; $FC[19] = 1; T 'Auto Reboot ticked (BM_GETCHECK 1)' { G } 'Auto Reboot is not unticked'
New-Fake; $FC[18] = 1; T 'Re-Partition ticked' { G } 'Re-Partition is not unticked'
New-Fake; $FC[51] = 2; T 'Nand Erase indeterminate (BM_GETCHECK 2)' { G } 'Nand Erase is not unticked'
New-Fake; $FT[18] = ' F. Reset Time'; T 'another checkbox at the Re-Partition id' { G } "is ' F. Reset Time'"
New-Fake; $FT[19] = 'Auto Reboot'; T 'the name without the leading space is not accepted' { G } "not ' Auto Reboot'"
New-Fake; $FH.Remove(1019); T 'Auto Reboot not found' { G } 'control 1019 found 0 times'
New-Fake; $FH[1044] = @(44, 46); T 'two windows with the CSC id' { G } 'control 1044 found 2 times'
New-Fake; $FH.Remove(1042); T 'AP field not found' { G } 'control 1042 found 0 times'
New-Fake; $FT[44] = $null; T 'WM_GETTEXT fails on CSC' { G } 'WM_GETTEXT failed'
New-Fake; $FC[51] = -1; T 'BM_GETCHECK fails on Nand Erase' { G } 'BM_GETCHECK failed'
New-Fake; T 'an unexpected entry in the state' { Test-GuiState ((Get-GuiState $W0) + 'X|y|z') $tar } 'unexpected'
# the pre-Start comparison as start does it
New-Fake; $a = Get-GuiState $W0; $FC[19] = 1; $b = Get-GuiState $W0
Ok 'a change after the check is detected (Auto Reboot ticked in between)' (($a -join "`n") -cne ($b -join "`n"))
New-Fake; $a = Get-GuiState $W0; $b = Get-GuiState $W0
Ok 'an unchanged GUI compares equal' (($a -join "`n") -ceq ($b -join "`n"))

# ---- real windows: odin-ui.ps1's OdinW32 and its unmocked Win32 functions ----
foreach ($f in $fns) { if ($f.Name -in 'Find-Hwnds', 'Read-Text', 'Read-Check') { Invoke-Expression $f.Extent.Text } }
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class FakeOdin {
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr CreateWindowEx(uint ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr id, IntPtr inst, IntPtr p);
  [DllImport("user32.dll")] public static extern bool DestroyWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  const uint CHILD = 0x40000000;
  public static IntPtr Top() { return CreateWindowEx(0, "STATIC", "fake odin", 0x00C00000, 0, 0, 400, 300, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero); }
  public static IntPtr Edit(IntPtr p, int id, string t) { return CreateWindowEx(0, "EDIT", t, CHILD | 0x80, 0, 0, 100, 20, p, (IntPtr)id, IntPtr.Zero, IntPtr.Zero); }
  public static IntPtr Box(IntPtr p, int id, string t) { return CreateWindowEx(0, "BUTTON", t, CHILD | 0x3, 0, 0, 100, 20, p, (IntPtr)id, IntPtr.Zero, IntPtr.Zero); }
  public static IntPtr Pane(IntPtr p, int id) { return CreateWindowEx(0, "STATIC", "", CHILD, 0, 0, 100, 100, p, (IntPtr)id, IntPtr.Zero, IntPtr.Zero); }
  public static void SetCheck(IntPtr h, int v) { SendMessage(h, 0x00F1, (IntPtr)v, IntPtr.Zero); }
}
"@
$top = [FakeOdin]::Top()
if ($top -eq [IntPtr]::Zero) { 'FAIL real: no window could be created'; "cases $($script:n + 1)"; exit 1 }
try {
  [void][FakeOdin]::Edit($top, 1042, $tar); [void][FakeOdin]::Edit($top, 1045, ''); [void][FakeOdin]::Edit($top, 1043, ''); [void][FakeOdin]::Edit($top, 1044, '')
  $opt = [FakeOdin]::Pane($top, 2000)	# the hidden Options tab
  [void][FakeOdin]::Box($opt, 1018, ' Re-Partition'); [void][FakeOdin]::Box($opt, 1051, ' Nand Erase'); $ar = [FakeOdin]::Box($opt, 1019, ' Auto Reboot')
  [void][FakeOdin]::Box($top, 1028, 'Start')
  $W0 = [pscustomobject]@{ Current = [pscustomobject]@{ NativeWindowHandle = [int]$top.ToInt64() } }
  T 'real windows: Get-GuiState + Test-GuiState pass on a correct GUI' { G } 'pass'
  $st = Get-GuiState $W0
  Ok 'real windows: the state read by WM_GETTEXT/BM_GETCHECK (options found inside the hidden child)' (($st -join ';') -ceq "AP||$tar;BL||;CP||;CSC||;RePartition| Re-Partition|0;NandErase| Nand Erase|0;AutoReboot| Auto Reboot|0") ($st -join ';')
  [FakeOdin]::SetCheck($ar, 1); T 'real windows: Auto Reboot ticked (BM_GETCHECK 1)' { G } 'Auto Reboot is not unticked'
  [FakeOdin]::SetCheck($ar, 0); T 'real windows: unticked again' { G } 'pass'
  $dup = [FakeOdin]::Edit($top, 1043, ''); T 'real windows: two windows with the CP id' { G } 'control 1043 found 2 times'; [void][FakeOdin]::DestroyWindow($dup)
  $gone = [FakeOdin]::Edit($top, 3000, 'x'); [void][FakeOdin]::DestroyWindow($gone)
  T 'real windows: WM_GETTEXT on a destroyed window refuses' { Read-Text $gone } 'WM_GETTEXT failed'
  T 'real windows: BM_GETCHECK on a destroyed window refuses' { Read-Check $gone } 'BM_GETCHECK failed'
  T 'real windows: a missing control refuses' { One-Hwnd $W0 '1099' } 'control 1099 found 0 times'
} finally { [void][FakeOdin]::DestroyWindow($top) }
"cases $script:n"

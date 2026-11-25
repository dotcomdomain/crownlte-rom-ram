# odin-ui-guitest.ps1 -Src <odin-ui.ps1> (panic fix1, used by panic-pc-test.sh): parses odin-ui.ps1
# and runs its Test-GuiState on synthetic GUI states (no Odin, no phone): one "ok <case>" line per
# case, "FAIL <case>" otherwise; the pre-Start comparison as start does it.
param([string]$Src)
$errs = $null; $tok = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($Src, [ref]$tok, [ref]$errs)
if ($errs.Count) { "PARSE ERRORS: $($errs.Count)"; $errs | ForEach-Object { $_.Message }; exit 1 }
"parse ok"
$fns = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($f in $fns) { if ($f.Name -in 'Test-GuiState') { Invoke-Expression $f.Extent.Text } }
function Refuse([string]$why) { throw "refused: $why" }
$Ids = @{ BL = @{ Id = '1'; Name = '' }; CP = @{ Id = '2'; Name = '' }; CSC = @{ Id = '3'; Name = '' }
  RePartition = @{ Id = '4'; Name = 'Re-Partition' }; NandErase = @{ Id = '5'; Name = 'Nand Erase' }; AutoReboot = @{ Id = '6'; Name = 'Auto Reboot' } }
$tar = 'C:\x\daily-boot.tar'
$good = @("AP||$tar", 'BL||', 'CP||', 'CSC||', 'RePartition|Re-Partition|Off', 'NandErase|Nand Erase|Off', 'AutoReboot|Auto Reboot|Off')
function T($name, $st, $want) {
  $r = 'pass'; try { Test-GuiState $st $tar } catch { $r = "$_" }
  if (($want -eq 'pass' -and $r -eq 'pass') -or ($want -ne 'pass' -and $r -like "*$want*")) { "ok   $name" } else { "FAIL $name -> $r" }
}
T 'good state' $good 'pass'
$s = $good.Clone(); $s[0] = 'AP||C:\x\other.tar'; T 'AP changed' $s 'AP field'
$s = $good.Clone(); $s[1] = 'BL||C:\bl.tar'; T 'BL not empty' $s 'BL is not empty'
$s = $good.Clone(); $s[6] = 'AutoReboot|Auto Reboot|On'; T 'Auto Reboot ticked' $s 'ticked'
$s = $good.Clone(); $s[4] = 'RePartition|F. Reset Time|Off'; T 'wrong control name' $s 'not Re-Partition'
$s = $good.Clone(); $s[5] = 'NandErase|Nand Erase|Indeterminate'; T 'indeterminate toggle' $s 'ticked'
$s = $good + 'X|y|z'; T 'unexpected key' $s 'unexpected'
# the pre-Start comparison as start does it
$now = $good.Clone(); $now[6] = 'AutoReboot|Auto Reboot|On'
if (($now -join "`n") -cne ($good -join "`n")) { 'ok   a change after the check is detected' } else { 'FAIL change not detected' }

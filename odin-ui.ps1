# odin-ui.ps1 (panic r8 A3.4 item 4, A10.4): Odin3 v3.14.1 by UI Automation, restores only.
#   launch               start Odin
#   status               dump every control (id, type, name, value, toggle): with Odin open and NO
#                        phone attached, this dump fixes the control IDs below (A10 preflight)
#   setap <name>         put <this dir>\<name> into the AP field; <name> must be an entry of
#                        ODIN-ALLOWLIST.txt (this dir) whose file is there
#   verify <name>        offline (no Odin): the allowlist entry and its archive (sha256, the single
#                        member, its sha256) as start checks them; prints the mapping state
#   check                every check of "start", without pressing Start
#   start                presses Start (control 1028) only if: the AP field (1042) holds the full
#                        path of an allowlisted file whose boot.img/recovery.img -> partition mapping
#                        is established; (fix1) that file is hashed FIRST (its sha256, its single tar
#                        member (name, size) and the member's sha256 as listed); THEN the GUI state
#                        is read once and checked: the AP path unchanged, BL, CP and CSC empty,
#                        Re-Partition, Nand Erase and Auto Reboot unticked (each control's name is
#                        checked too); then, immediately before pressing Start, every checked
#                        control and the AP path are read again and must equal what was checked.
#                        Anything else: refused, nothing pressed (exit 3).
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
# (fix1, finding 6) the pinned allowlist (the draft: daily-boot.tar mapping pending)
$AllowSha256 = '5564f05968276a09956906da14309c588ec71292e90c486e268e1871e0f7e326'
# Control IDs (AutomationId) of Odin3 v3.14.1: AP button 1036, AP field 1042, Start 1028 (used since
# 2026-11-04). The others come from one `status` dump with Odin open and no phone attached
# (A10 preflight): until they are filled in, check/start refuse. Each entry: id and the control's
# expected Name (checked at start, so a wrong id cannot pass).
$Ids = @{
  BL          = @{ Id = ''; Name = '' }	# the BL file field (an Edit): must be empty
  CP          = @{ Id = ''; Name = '' }	# the CP file field
  CSC         = @{ Id = ''; Name = '' }	# the CSC file field
  RePartition = @{ Id = ''; Name = 'Re-Partition' }	# Options checkbox: unticked
  NandErase   = @{ Id = ''; Name = 'Nand Erase' }	# Options checkbox: unticked
  AutoReboot  = @{ Id = ''; Name = 'Auto Reboot' }	# Options checkbox: unticked
}
$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$PC = [System.Windows.Automation.PropertyCondition]

function Refuse([string]$why) { [Console]::Out.WriteLine("refused: $why (nothing pressed)"); exit 3 }
function Get-Odin {
  $p = Get-Process | Where-Object { $_.ProcessName -like 'Odin3*' } | Select-Object -First 1
  if (-not $p) { return $null }
  $c = New-Object $PC ($AE::ProcessIdProperty, $p.Id)
  return $AE::RootElement.FindFirst($TS::Children, $c)
}
function Find-ById($root, [string]$id) {
  $c = New-Object $PC ($AE::AutomationIdProperty, $id)
  return $root.FindAll($TS::Descendants, $c)
}
function One-ById($root, [string]$id) {
  $all = Find-ById $root $id
  if ($all.Count -ne 1) { Refuse "control $id found $($all.Count) times, not once" }
  return $all[0]
}
function Get-Value($e) { try { return $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { Refuse "control $($e.Current.AutomationId) has no value" } }
function Get-Toggle($e) { try { return [string]$e.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState } catch { Refuse "control $($e.Current.AutomationId) is not a checkbox" } }
function Show-State($w) {
  $all = $w.FindAll($TS::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) {
    $id = $e.Current.AutomationId; $n = $e.Current.Name; $t = $e.Current.ControlType.ProgrammaticName
    $v = ''
    try { $vp = $e.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern); $v = $vp.Current.Value } catch {}
    $tg = ''
    try { $tp = $e.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern); $tg = $tp.Current.ToggleState } catch {}
    '{0,-6} {1,-28} name="{2}" value="{3}" toggle={4}' -f $id, $t, $n, $v, $tg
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
# (AP: the field's value; BL, CP, CSC: name and value; the options: name and toggle state)
function Get-GuiState($w) {
  $s = New-Object 'System.Collections.Generic.List[string]'
  $s.Add('AP||' + (Get-Value (One-ById $w '1042')))
  foreach ($k in 'BL', 'CP', 'CSC') { $c = One-ById $w $Ids[$k].Id; $s.Add("$k|$($c.Current.Name)|" + (Get-Value $c)) }
  foreach ($k in 'RePartition', 'NandErase', 'AutoReboot') { $c = One-ById $w $Ids[$k].Id; $s.Add("$k|$($c.Current.Name)|" + (Get-Toggle $c)) }
  return ,$s.ToArray()
}
# Test-GuiState <state> <AP path>: the checks of A3.4 item 4 on one read of the GUI
function Test-GuiState($st, [string]$tar) {
  foreach ($e in $st) {
    $p = $e.Split('|', 3); $k = $p[0]; $n = $p[1]; $v = $p[2]
    switch ($k) {
      'AP' { if ($v -cne $tar) { Refuse "the AP field holds '$v', not $tar" } }
      { $_ -in 'BL', 'CP', 'CSC' } {
        if ($Ids[$k].Name -ne '' -and $n -cne $Ids[$k].Name) { Refuse "control $($Ids[$k].Id) is '$n', not $k" }
        if ($v -ne '') { Refuse "$k is not empty ('$v')" } }
      { $_ -in 'RePartition', 'NandErase', 'AutoReboot' } {
        if ($n -cne $Ids[$k].Name) { Refuse "control $($Ids[$k].Id) is '$n', not $($Ids[$k].Name)" }
        if ($v -ne 'Off') { Refuse "$($Ids[$k].Name) is ticked ($v): untick it first" } }
      default { Refuse "unexpected control state '$k'" }
    }
  }
}
# Test-Start: (fix1, finding 6) the allowlist (pinned), the AP field's file hashed FIRST, then one
# read of the GUI checked; returns the entry and that checked state
function Test-Start($w) {
  foreach ($k in $Ids.Keys) { if ($Ids[$k].Id -eq '') { Refuse "control ID of $k not yet fixed from the status dump (A10 preflight)" } }
  $allow = Read-Allow
  $ap = Get-Value (One-ById $w '1042')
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
    $ap = One-ById $w '1036'
    $ap.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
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
    $v = Get-Value (One-ById $w '1042')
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
    $btn = One-ById $w '1028'
    $inv = $btn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    # (fix1, finding 6) immediately before Start: every checked control and the AP path, read again,
    # must equal the state that was checked
    $now = Get-GuiState $w
    if (($now -join "`n") -cne ($r.State -join "`n")) { Refuse 'the Odin controls changed after they were checked' }
    $inv.Invoke()
    "Start pressed: $($ent.Name) ($($ent.Member) -> $($ent.Part))"
  }
}

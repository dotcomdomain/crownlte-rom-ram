# panic-ledger.ps1: the panic-restart reservation ledger (design r8 A8.4), one file per nonce in
# <Dir> (C:\Users\Patrick\tools\panic-test-ledger on the PC; never created here).
#   -Action reserve : [IO.File]::Open(<Dir>\<Nonce>, CreateNew): atomic, refused if the file exists;
#                     writes <Line> (the reservation: "<UTC> pack-sha256 nonce step planned-writes")
#   -Action append  : an existing reservation only; appends <Line> (binding, intents, outcomes)
#   -Action verdict : (fix1) the run's scored verdict beside an existing reservation:
#                     [IO.File]::Open(<Dir>\<Nonce>.verdict, CreateNew), written once; refused if it
#                     exists or the reservation does not ("<UTC> verdict <step> <nonce> <pack sha256>
#                     RETURNED <v> CAUSE <c> after <sha256|-> dir <trial dir>", (fix2) the trial dir
#                     and its A9.3 after-checks' sha256; read by run-trial.sh's series gate)
# Each write is flushed to disk (FileStream.Flush($true)) and the file is read back: its last line
# must be <Line>. Prints "ok" last and exits 0 only then; any refusal or failure exits 3.
param(
  [Parameter(Mandatory)] [ValidateSet('reserve', 'append', 'verdict')] [string]$Action,
  [Parameter(Mandatory)] [string]$Dir,
  [Parameter(Mandatory)] [string]$Nonce,
  [Parameter(Mandatory)] [string]$Line
)
$ErrorActionPreference = 'Stop'
function Refuse([string]$why) { "refused: $why"; exit 3 }
if ($Nonce -cnotmatch '^[0-9a-f]{16}$') { Refuse 'the nonce is not 16 lowercase hex' }
if ($Line -cnotmatch '^[\x20-\x7e]+$') { Refuse 'the line is not one line of printable ASCII' }
if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { Refuse "the ledger directory $Dir does not exist" }
$res = Join-Path $Dir $Nonce
$path = $res
if ($Action -eq 'verdict') {
  if (-not (Test-Path -LiteralPath $res -PathType Leaf)) { Refuse "nonce $Nonce has no reservation" }
  $path = Join-Path $Dir "$Nonce.verdict"
}
$bytes = [Text.Encoding]::ASCII.GetBytes($Line + "`n")
$fs = $null
try {
  if ($Action -eq 'reserve' -or $Action -eq 'verdict') {
    $fs = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
  } else {
    $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::None)
    [void]$fs.Seek(0, [IO.SeekOrigin]::End)
  }
  $fs.Write($bytes, 0, $bytes.Length)
  $fs.Flush($true)
} catch {
  if ($Action -eq 'reserve' -and (Test-Path -LiteralPath $path)) { Refuse "nonce $Nonce is already reserved" }
  if ($Action -eq 'verdict' -and (Test-Path -LiteralPath $path)) { Refuse "nonce $Nonce has a verdict record already" }
  Refuse "$Action failed: $($_.Exception.Message)"
} finally {
  if ($fs) { $fs.Dispose() }
}
$all = [IO.File]::ReadAllBytes($path)
if ($all.Length -lt $bytes.Length) { Refuse 'the ledger file does not read back' }
for ($i = 0; $i -lt $bytes.Length; $i++) {
  if ($all[$all.Length - $bytes.Length + $i] -ne $bytes[$i]) { Refuse 'the ledger line does not read back' }
}
'ok'
exit 0

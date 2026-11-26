#!/bin/bash
# (panic fix3) Mutation check of panic-pc-test.sh for odin-ui.ps1 (PC only: Git Bash with Windows
# PowerShell 5.1; no Odin, no phone): each mutant of odin-ui.ps1's Win32 control reads and start
# checks must make panic-pc-test.sh fail with a "FAIL [" line (KILLED-ASSERT); SURVIVED, HARNESS
# (non-zero without a failed check) and BROKEN (no change, or it does not parse) fail the run.
# usage: panic-pc-mutants.sh <dir with the scripts and the tests> <empty workdir>
#   (MUT_ONLY="<name> ...": only those; JOBS, default 3)
# Prints "panic-pc-mutants: <killed>/<total> killed"; exit 1 unless all are KILLED-ASSERT.
set -u
SRC=$(cd "$1" && pwd)
mkdir -p "$2"
W=$(cd "$2" && pwd)
JOBS=${JOBS:-3}
FILES="odin-ui.ps1 odin-ui-guitest.ps1 panic-ledger.ps1 panic-lib.sh panic-pc-test.sh"
mkdir -p "$W/baseline"; for f in $FILES; do cp "$SRC/$f" "$W/baseline/"; done
bash "$W/baseline/panic-pc-test.sh" "$W/baseline" "$W/baseline/tw" > "$W/baseline.log" 2>&1 ||
	{ echo "baseline FAILS: $(tail -3 "$W/baseline.log" | tr '\n' ' ')"; exit 1; }
echo "baseline: $(tail -1 "$W/baseline.log")"
: > "$W/list"
mut() { # name sed-expression (on odin-ui.ps1)
	local name=$1 expr=$2 d=$W/$1 g e t
	[ -n "${MUT_ONLY:-}" ] && ! [[ " $MUT_ONLY " == *" $name "* ]] && return
	mkdir -p "$d"
	for g in $FILES; do cp "$SRC/$g" "$d/"; done
	sed "$expr" "$SRC/odin-ui.ps1" > "$d/odin-ui.ps1"
	if cmp -s "$SRC/odin-ui.ps1" "$d/odin-ui.ps1"; then echo "BROKEN mutant $name: no change"; echo "$name broken" >> "$W/list"; return; fi
	e=$(powershell.exe -NoProfile -Command "\$t=\$null;\$e=\$null;[void][System.Management.Automation.Language.Parser]::ParseFile('$(cygpath -w "$d/odin-ui.ps1")',[ref]\$t,[ref]\$e);\$e.Count" 2>&1 | tr -d '\r')
	if [ "$e" != 0 ]; then echo "BROKEN mutant $name: does not parse"; echo "$name broken" >> "$W/list"; return; fi
	echo "$name" >> "$W/list"
}
# ---- the Win32 reads (fix3, item 2) ----
mut o-findhwnds-wrapped 's#^function Find-Hwnds(\$w, \[int\]\$id) { return \[OdinW32\]#function Find-Hwnds($w, [int]$id) { return ,[OdinW32]#'
mut o-onehwnd-many-ok 's#if (\$all.Count -ne 1) { Refuse "control \$id found#if ($all.Count -lt 1) { Refuse "control $id found#'
mut o-text-fail-ignored 's#if (\$null -eq \$t) { Refuse "WM_GETTEXT failed#if ($false) { Refuse "WM_GETTEXT failed#'
mut o-check-fail-ignored 's#if (\$c -lt 0) { Refuse "BM_GETCHECK failed#if ($false) { Refuse "BM_GETCHECK failed#'
mut o-check-not-read 's#\$n = Read-Text \$h; \$v = Read-Check \$h;#$n = Read-Text $h; $v = "0";#'
mut o-name-not-read 's#\$n = Read-Text \$h; \$v = Read-Check \$h; \$s.Add("\$k|\$n|\$v")#$n = Read-Text $h; $v = Read-Check $h; $s.Add("$k|$($Ids[$k].Name)|$v")#'
mut o-autoreboot-id 's#AutoReboot  = @{ Id = .1019.#AutoReboot  = @{ Id = '"'"'1020'"'"'#'
mut o-csc-id 's#CSC         = @{ Id = .1044.#CSC         = @{ Id = '"'"'1049'"'"'#'
mut o-name-no-space 's#Name = . Nand Erase.;#Name = '"'"'Nand Erase'"'"';#'
mut o-apfield-id 's#\$ApField = .1042.;#$ApField = '"'"'1041'"'"';#'
# ---- the start checks (A3.4 item 4) ----
mut o-tick-ok 's#if (\$v -cne \$Ids\[\$k\].Want) {#if ($false) {#'
mut o-indeterminate-ok 's#if (\$v -cne \$Ids\[\$k\].Want) {#if (($v -cne $Ids[$k].Want) -and ($v -cne "2")) {#'
mut o-name-unchecked 's#if (\$n -cne \$Ids\[\$k\].Name) { Refuse#if ($false) { Refuse#'
mut o-field-not-empty-ok 's#if (\$v -cne ..) { Refuse "\$k is not empty#if ($false) { Refuse "$k is not empty#'
mut o-ap-unchecked 's#-ceq .AP.) { if ($v -cne $tar) { Refuse#-ceq '"'"'AP'"'"') { if ($false) { Refuse#'
mut o-recheck-dropped 's#if ((\$now -join "`n") -cne (\$r.State -join "`n")) { Refuse#if ($false) { Refuse#'
mut o-start-unposted 's#^    Post-Click \$btn$#    $null = $btn#'
# ---- (fix5, item 1) the USERDATA field and the enable checkboxes ----
mut o-userdata-field-dropped 's#^\$Fields = .BL., .CP., .CSC., .USERDATA.$#$Fields = '"'"'BL'"'"', '"'"'CP'"'"', '"'"'CSC'"'"'#'
mut o-userdata-id 's#USERDATA    = @{ Id = .1049.#USERDATA    = @{ Id = '"'"'1048'"'"'#'
mut o-userdataon-dropped 's#.CSCOn., .USERDATAOn., #'"'"'CSCOn'"'"', #'
mut o-apon-dropped 's#^\$Boxes = .APOn., #$Boxes = #'
mut o-apon-want-0 's#APOn        = @{ Id = .1031.; Name = ..; Want = .1. }#APOn        = @{ Id = '"'"'1031'"'"'; Name = '"'"''"'"'; Want = '"'"'0'"'"' }#'
mut o-userdataon-id 's#USERDATAOn  = @{ Id = .1047.#USERDATAOn  = @{ Id = '"'"'1048'"'"'#'
mut o-blon-id 's#BLOn        = @{ Id = .1034.#BLOn        = @{ Id = '"'"'1035'"'"'#'
mut o-cpon-want-any 's#CPOn        = @{ Id = .1032.; Name = ..; Want = .0. }#CPOn        = @{ Id = '"'"'1032'"'"'; Name = '"'"''"'"'; Want = '"'"'1'"'"' }#'
mut o-missing-unchecked 's#if (-not \$seen.ContainsKey(\$k)) { Refuse#if ($false) { Refuse#'
mut o-twice-ok 's#if (\$seen.ContainsKey(\$k)) { Refuse#if ($false) { Refuse#'
mut o-field-name-unchecked 's#if (\$n -cne ..) { Refuse "control#if ($false) { Refuse "control#'
grep -v ' broken$' "$W/list" | xargs -P "$JOBS" -I{} bash -c '
	d="$1/$2"; bash "$d/panic-pc-test.sh" "$d" "$d/tw" > "$d/test.log" 2>&1; rc=$?
	if [ "$rc" = 0 ]; then c=SURVIVED; elif grep -q "^FAIL \[" "$d/test.log"; then c=KILLED-ASSERT; else c=HARNESS; fi
	echo "$c" > "$d/class"; [ "$c" = KILLED-ASSERT ] || echo "$c $2 (rc $rc): $(tail -2 "$d/test.log" | tr "\n" " " | cut -c1-200)"' _ "$W" {}
total=$(wc -l < "$W/list"); ka=0; sv=0; hn=0; br=0
while read -r n rest; do
	[ "$rest" = broken ] && { br=$((br + 1)); continue; }
	case "$(cat "$W/$n/class" 2>/dev/null)" in KILLED-ASSERT) ka=$((ka + 1)) ;; SURVIVED) sv=$((sv + 1)) ;; *) hn=$((hn + 1)) ;; esac
done < "$W/list"
echo "panic-pc-mutants: $ka/$total killed; survived $sv, harness errors $hn, broken $br"
[ "$ka" = "$total" ]

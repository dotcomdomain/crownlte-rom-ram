#!/bin/bash
# PC-only test (Git Bash with Windows PowerShell 5.1) of the two PowerShell parts of the panic-restart
# harness, run for real: panic-ledger.ps1 (CreateNew reservation, append, read-back, refusals) and
# odin-ui.ps1's offline checks (verify: the allowlist and the archives; check/start refuse without
# Odin). No Odin, no phone. usage: panic-pc-test.sh <dir with the scripts> <empty workdir>
set -u -o pipefail
SRC=$(cd "$1" && pwd); mkdir -p "$2"; W=$(cd "$2" && pwd)
checks=0; fails=0; T=
check() { checks=$((checks + 1)); if ! eval "$1"; then fails=$((fails + 1)); echo "FAIL [$T] $2"; fi; return 0; }
PS="powershell.exe -NoProfile -ExecutionPolicy Bypass -File"
win() { cygpath -w "$1"; }; CR=$''
N=0123456789abcdef; NL=$(printf '\nx'); NL=${NL%x}
led() { O=$($PS "$(win "$SRC/panic-ledger.ps1")" "$@" 2>&1 | tr -d '\r'); LRC=$?; }
mkdir -p "$W/ledger"
T=ledger
led -Action reserve -Dir "$(win "$W/ledger")" -Nonce $N -Line "2026-11-25T00:00:00Z abc $N P0a arm"
check '[ $LRC = 0 ] && [ "${O##*$NL}" = ok ] && [ "$(cat "$W/ledger/$N")" = "2026-11-25T00:00:00Z abc $N P0a arm" ]' "reserve (rc $LRC): $O"
check '[ "$(tail -c 1 "$W/ledger/$N" | od -An -tx1 | tr -d " ")" = 0a ] && [ "$(tr -dc "$CR" < "$W/ledger/$N" | wc -c)" = 0 ]' "the line ends in LF only"
led -Action reserve -Dir "$(win "$W/ledger")" -Nonce $N -Line "second"
check '[ $LRC = 3 ] && [[ $O == *"already reserved"* ]] && [ "$(cat "$W/ledger/$N")" = "2026-11-25T00:00:00Z abc $N P0a arm" ]' "a second reservation is refused and changes nothing (rc $LRC): $O"
led -Action append -Dir "$(win "$W/ledger")" -Nonce $N -Line "2026-11-25T00:01:00Z binding b t r"
check '[ $LRC = 0 ] && [ "$(wc -l < "$W/ledger/$N")" = 2 ] && [ "$(tail -1 "$W/ledger/$N")" = "2026-11-25T00:01:00Z binding b t r" ]' "append (rc $LRC): $O"
led -Action append -Dir "$(win "$W/ledger")" -Nonce 1111111111111111 -Line "x"
check '[ $LRC = 3 ] && [ ! -e "$W/ledger/1111111111111111" ]' "append without a reservation is refused and creates nothing (rc $LRC): $O"
led -Action reserve -Dir "$(win "$W/ledger")" -Nonce 0123 -Line "x"
check '[ $LRC = 3 ] && [[ $O == *nonce* ]]' "a malformed nonce (rc $LRC)"
led -Action reserve -Dir "$(win "$W/ledger")" -Nonce 2222222222222222 -Line "$(printf 'a\nb')"
check '[ $LRC = 3 ] && [ ! -e "$W/ledger/2222222222222222" ]' "a line with a newline (rc $LRC)"
led -Action reserve -Dir "$(win "$W/no-ledger")" -Nonce 2222222222222222 -Line "x"
check '[ $LRC = 3 ] && [ ! -e "$W/no-ledger" ]' "a missing ledger directory is never created (rc $LRC)"
# ---- odin-ui.ps1 verify / check / start without Odin ----
T=odin
mkdir -p "$W/rb/mk"; cp "$SRC/odin-ui.ps1" "$W/rb/"
printf 'test bright\n' > "$W/rb/mk/recovery.img"; printf 'test daily\n' > "$W/rb/mk/boot.img"
tar --format=ustar -cf "$W/rb/bright-recovery.tar" -C "$W/rb/mk" recovery.img
tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/rb/mk" boot.img
h() { sha256sum < "$1" | cut -c1-64; }
al() { printf '# test\nbright-recovery.tar %s recovery.img %s %s RECOVERY established\ndaily-boot.tar %s boot.img %s %s BOOT %s\n' \
	"$(h "$W/rb/bright-recovery.tar")" "$(stat -c %s "$W/rb/mk/recovery.img")" "$(h "$W/rb/mk/recovery.img")" \
	"$(h "$W/rb/daily-boot.tar")" "$(stat -c %s "$W/rb/mk/boot.img")" "$(h "$W/rb/mk/boot.img")" "${1:-pending}" > "$W/rb/ODIN-ALLOWLIST.txt"; }
od() { O=$($PS "$(win "$W/rb/odin-ui.ps1")" "$@" 2>&1 | tr -d '\r'); ORC=$?; }
al
od verify -Name bright-recovery.tar; check '[ $ORC = 0 ] && [[ $O == *"verified: bright-recovery.tar = recovery.img -> RECOVERY, mapping established"* ]]' "verify bright (rc $ORC): $O"
od verify -Name daily-boot.tar; check '[ $ORC = 0 ] && [[ $O == *"mapping pending"* ]]' "verify daily, mapping pending (rc $ORC): $O"
od verify -Name other.tar; check '[ $ORC = 3 ] && [[ $O == *"not in"* ]]' "a name not in the allowlist (rc $ORC)"
cp "$W/rb/daily-boot.tar" "$W/keep.tar"; printf 'x' >> "$W/rb/daily-boot.tar"
od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *"not the allowlisted"* ]]' "a changed archive (rc $ORC): $O"
tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/rb/mk" boot.img recovery.img; al
od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *"more than one member"* ]]' "two members (rc $ORC): $O"
mkdir -p "$W/rb/mk2"; printf 'test daily\n' > "$W/rb/mk2/boot.imx"; tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/rb/mk2" boot.imx
sed -i "s/^daily-boot.tar [0-9a-f]*/daily-boot.tar $(h "$W/rb/daily-boot.tar")/" "$W/rb/ODIN-ALLOWLIST.txt"
od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *"is not boot.img"* ]]' "another member name (rc $ORC): $O"
printf 'test dailY\n' > "$W/rb/mk2/boot.img"; tar --format=ustar -cf "$W/rb/daily-boot.tar" -C "$W/rb/mk2" boot.img
sed -i "s/^daily-boot.tar [0-9a-f]*/daily-boot.tar $(h "$W/rb/daily-boot.tar")/" "$W/rb/ODIN-ALLOWLIST.txt"
od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *"member boot.img has sha256"* ]]' "the member's content differs (rc $ORC): $O"
cp "$W/keep.tar" "$W/rb/daily-boot.tar"; al
rm "$W/rb/daily-boot.tar"; od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *missing* ]]' "a missing archive (rc $ORC): $O"
cp "$W/keep.tar" "$W/rb/daily-boot.tar"
printf 'daily-boot.tar zz boot.img 1 zz BOOT established\n' >> "$W/rb/ODIN-ALLOWLIST.txt"
od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *"malformed allowlist line"* ]]' "a malformed line (rc $ORC): $O"
al; grep daily "$W/rb/ODIN-ALLOWLIST.txt" > "$W/dup.txt"; cat "$W/dup.txt" >> "$W/rb/ODIN-ALLOWLIST.txt"
od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *twice* ]]' "a name listed twice (rc $ORC): $O"
al; od check; check '[ $ORC = 3 ] && [[ $O == *"Odin not running"* ]]' "check without Odin (rc $ORC): $O"
od start; check '[ $ORC = 3 ] && [[ $O == *"nothing pressed"* ]]' "start without Odin (rc $ORC): $O"
od setap -Name other.tar; check '[ $ORC = 3 ] && [[ $O == *"not in"* ]]' "setap of a name not in the allowlist (rc $ORC): $O"
rm -f "$W/rb/ODIN-ALLOWLIST.txt"; od verify -Name daily-boot.tar; check '[ $ORC = 3 ] && [[ $O == *missing* ]]' "no allowlist (rc $ORC): $O"
echo "panic-pc-test: $([ "$fails" = 0 ] && echo PASS || echo "FAIL ($fails)") $checks checks"
[ "$fails" = 0 ]

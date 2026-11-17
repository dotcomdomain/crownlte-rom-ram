#!/bin/bash
# crownlte modem M1 trial (kernel Documentation/crownlte/modem-1.md 10.1,
# Sol R2 S6): the NV reference, then the usual run-trial.sh.
#
# usage (PC, Git Bash; the phone runs 4.9 Lineage with root adb):
#   M1_GO=1 modem-m1-run.sh <modem-m1 pack dir> [capture-seconds] [capture-script]
#   modem-m1-run.sh --make-record <nv-sha256> <nv-size> <out-file>   (tests)
#
# 1. Refuses unless M1_GO=1 (owner D1: M0 passed with the NV guard, Sol
#    approved the M1 code) and the pack matches its SHA256SUMS.
# 2. On the running 4.9 phone: size and sha256 of nv_data.bin, twice, 10 s
#    apart; they must agree. Only these two values leave the phone (owner
#    D7); they are not printed.
# 3. Writes the CROWNLTE-NVREF-1 record (romram-nvref.h) into the last 4 KiB
#    of a private copy of recovery.img (zero padding in every pack; checked)
#    in a new run directory, and runs run-trial.sh on that directory: it
#    flashes, checks the readback, captures, returns to 4.9 and restores
#    RECOVERY in full (which erases the record). The copy is then deleted.
# PID1 exposes RADIO only if the EFS RAM copy's nv_data.bin has exactly this
# size and sha256; otherwise M1 ends before any CP power-on.
set -u
export MSYS_NO_PATHCONV=1
A=/c/Users/Patrick/tools/platform-tools/adb.exe
RT=/c/Users/Patrick/tools/run-trial.sh
log() { echo "[$(date +%H:%M:%S)] modem-m1-run: $*"; }

make_record() { # sha size out
	[[ $1 =~ ^[0-9a-f]{64}$ ]] || { echo "bad sha256" >&2; return 1; }
	[[ $2 =~ ^[1-9][0-9]{0,11}$ ]] || { echo "bad size" >&2; return 1; }
	[ ! -e "$3" ] || { echo "$3 exists" >&2; return 1; }
	printf 'CROWNLTE-NVREF-1\nnv_sha256=%s\nnv_size=%s\n' "$1" "$2" > "$3.body" || return 1
	local rs n
	rs=$(sha256sum < "$3.body" | cut -c1-64)
	{ cat "$3.body"; printf 'record_sha256=%s\n' "$rs"; } > "$3"
	rm -f "$3.body"
	n=$(stat -c %s "$3")
	head -c $((4096 - n)) /dev/zero >> "$3"
	[ "$(stat -c %s "$3")" = 4096 ]
}

if [ "${1:-}" = --make-record ]; then
	make_record "$2" "$3" "$4"
	exit $?
fi

D=${1:?usage: M1_GO=1 modem-m1-run.sh <modem-m1 dir> [secs] [capture-script]}
SECS=${2:-600}
CAP=${3:-/c/Users/Patrick/tools/ready-capture-auto.ps1}
[ "${M1_GO:-}" = 1 ] || { log "refused: set M1_GO=1 only after M0 PASSED (NV guard passes) and Sol approved M1"; exit 1; }
(cd "$D" && sha256sum -c --quiet SHA256SUMS) || { log "pack does not match SHA256SUMS"; exit 1; }
SZ=$(stat -c %s "$D/recovery.img")
[ $((SZ % 4096)) = 0 ] || { log "image size not 4 KiB aligned"; exit 1; }
[ "$(tail -c 4096 "$D/recovery.img" | tr -d '\000' | wc -c)" = 0 ] || { log "image tail is not zero padding"; exit 1; }
[ -f "$CAP" ] || { log "capture script $CAP missing"; exit 1; }

$A get-state 2>/dev/null | grep -q device || { log "no adb device"; exit 1; }
K=$($A shell uname -r | tr -d '\r')
case "$K" in 4.9.*) ;; *) log "phone is not on 4.9 (uname $K)"; exit 1 ;; esac
nvref() { # prints "<size> <sha256>" of the 4.9 nv_data.bin, or nothing
	$A shell "su -c 'for f in /mnt/vendor/efs/nv_data.bin /efs/nv_data.bin; do if [ -f \$f ]; then echo \$(stat -c %s \$f) \$(sha256sum \$f | cut -c1-64); break; fi; done'" | tr -d '\r'
}
R1=$(nvref); sleep 10; R2=$(nvref)
[[ $R1 =~ ^[1-9][0-9]{0,11}\ [0-9a-f]{64}$ ]] || { log "could not read the 4.9 NV reference"; exit 1; }
[ "$R1" = "$R2" ] || { log "nv_data.bin changed within 10 s on 4.9: retry (airplane mode first)"; exit 1; }
NVSIZE=${R1%% *}; NVSHA=${R1##* }
log "4.9 NV reference taken (size $NVSIZE bytes; sha256 kept out of logs)"

RUN="$D/run-$(date +%Y%m%d-%H%M%S)"
mkdir "$RUN" || exit 1
make_record "$NVSHA" "$NVSIZE" "$RUN/nvref.rec" || { log "record failed"; exit 1; }
cp "$D/recovery.img" "$RUN/recovery.img"
dd if="$RUN/nvref.rec" of="$RUN/recovery.img" bs=4096 seek=$((SZ / 4096 - 1)) conv=notrunc status=none
rm -f "$RUN/nvref.rec"
[ "$(stat -c %s "$RUN/recovery.img")" = "$SZ" ] &&
	cmp -s -n $((SZ - 4096)) "$D/recovery.img" "$RUN/recovery.img" ||
	{ log "patched image check failed"; rm -f "$RUN/recovery.img"; exit 1; }
log "running run-trial.sh on $RUN (image = pack + NV reference record)"
"$RT" "$RUN" "$SECS" "$CAP"
rc=$?
rm -f "$RUN/recovery.img"
log "run-trial.sh rc=$rc; patched image deleted; results in $RUN"
exit $rc

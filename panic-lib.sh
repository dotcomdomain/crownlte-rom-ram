# panic-lib.sh: the PC side of the panic-restart series (design r8; sourced, bash). Used by
# run-trial.sh in panic mode (--panic-step <S>) and by panic-trial.sh (the in-trial half). The
# caller defines log(). Nothing here talks to the phone by itself except through the caller's adb
# function; the pack check talks to gekko over ssh (read-only there, a private temp dir).
#
# What lives here (design sections in brackets):
#   pt_manifest / pt_check_manifest   the pack's manifest.json, bound to the step [A6 S4, A10.2]
#   pt_check_artifacts                ODIN-ALLOWLIST.txt (pinned by sha256) and both tars it lists,
#                                     incl. the boot.img -> BOOT mapping state [A3.4 item 4, A10]
#   pt_check_pack                     check-panic-pack.sh on gekko, pinned by commit and sha256,
#                                     on a private copy of exactly this pack, with --step [A6]
#   pt_reserve / pt_ledger            the reservation ledger (panic-ledger.ps1: CreateNew, append
#                                     with flush) [A8.4]
#   pt_arm_script / pt_fire_script    the device-side commands, as A3.5 / A8.4 write them
#   pt_classify_arm / pt_classify_fire  outcomes from the output alone [A8.4]
#   pt_partitions_ok / pt_usb_ok / pt_mounts_ok / pt_param_parse   the read-only checks [A9.3]
#   (fix1) pt_gate                    the series order and gates from the ledger's verdict records
#   (fix1) pt_record                  the run's verdict record, written once (CreateNew)
#   (fix1) pt_bootpin                 BOOT = daily_boot_sha256, read by rt-op.sh bootsha (no lock) in its
#                                     own call and time budget
#   (fix1) pt_xcheck                  a saved E2/E7 file equals the phone's (sha256 on both sides)
#   (fix2) pt_final_pair              the final RECOVERY verification and BOOT pin bound to one boot id
#   (fix2) pt_baseline_ok             the P0a A9.3 baseline (P1, P4): pinned by sha256, every value readable
# PANIC_* variables exist for the host tests (panic-harness-test.sh, run-trial-test.sh) and for
# a ledger or rollback directory elsewhere; leave them unset on the PC.

PT_STEPS="P0a P0x P0b P8 N1 N2 P1 P4"
# ODIN-ALLOWLIST.txt is pinned: a change to it (e.g. the boot.img -> BOOT mapping established) is a
# deliberate, reviewed change of this digest.
# (fix3, item 3) both mappings established (daily-boot.tar: boot.img -> BOOT from the stock PIT
# CROWNLTE_EUR_OPEN.pit, sha256 e9777131...f594; the allowlist's comment holds the evidence)
# (fix4) daily-boot.tar rebuilt for the Magisk 31.1 daily BOOT (4588811e...c0b4, backups-20261125-boot-magisk31)
PT_ALLOWLIST_SHA256=${PANIC_ALLOWLIST_SHA256:-8dc52365cb9c80d3a643dbb9e2586ec3415c3308e9e06e9dfd1a00085a5bd5aa}
# check-panic-pack.sh as reviewed (Sol R10): gekko /mnt/ssd/r13-opus at 6f42e71f7
PT_CHECKER_COMMIT=6f42e71f7dc6a3c52122fbf2b02c9197181dba9c
PT_CHECKER_SHA256=7b7c08f030770a830641fb0ac81fb47032a45a56b96519bb94cf88ae3d06a476
PT_CHECKER_SRC=${PANIC_CHECKER_SRC:-/mnt/ssd/r13-opus}
# the reviewed S1 waivers the series' packs are built with (pack-panic.py --waive): the cpuidle C2
# record's INT_MAX restart notifier (lead decision 2026-11-25: it writes only the reserved-RAM C2
# record and skips on panic). Passed to every check; a change is a reviewed change of this list.
PT_CHECKER_WAIVE="drivers/cpuidle/cpuidle-exynos9810.c:e9810_restart_nb"
PT_GEKKO=${PANIC_GEKKO:-root@10.0.1.7}
PT_SSH=${PANIC_SSH:-ssh}
PT_ROLLBACK=${PANIC_ROLLBACK:-/c/Users/Patrick/tools/rollback}
PT_LEDGER=${PANIC_LEDGER_DIR:-/c/Users/Patrick/tools/panic-test-ledger}
PT_RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
PT_BRIGHT_MEMBER=${PANIC_BRIGHT_MEMBER_SHA256:-$PT_RESTORE}	# bright-recovery.tar's member (the host test's stand-in)
# A10.3's 6 min after T_disp, 3 min after T_write, 15 min after T_press (the host test shortens them)
PT_T6=${PANIC_T6:-360}
PT_T3=${PANIC_T3:-180}
PT_T15=${PANIC_T15:-900}
# (fix1, finding 5) the BOOT read's own time budget (one rt-op.sh bootsha call: 57 MB with O_DIRECT)
PT_BOOTT=${PANIC_BOOT_SECS:-120}
# (fix2) run-trial.sh's wait for sys.boot_completed after the return in panic mode (18f: 600 s)
PT_BOOTC=${PANIC_BOOTC_SECS:-600}
# (fix5, item 5) this file's directory: panic-score.pl beside it holds the one readability rule of
# the A9.3 after-checks (pt_baseline_ok)
PT_LIBDIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# the phone's UFS LUNs (backup-full 2026-11-05: sda..sde); anything else in /proc/partitions but
# loop, ram, zram and dm devices refuses (A9.3: no mmcblk, no extra sd*)
PT_UFS_DISKS="sda sdb sdc sdd sde"
PT_HEX64='^[0-9a-f]{64}$'
PT_HEX16='^[0-9a-f]{16}$'

pt_is_step() { [[ " $PT_STEPS " == *" $1 "* ]] && [ -n "$1" ]; }
# pt_shape <step>: "<dtb_variant> <panic_reset>" the step needs (A10.2 Pack column)
pt_shape() {
	case "$1" in
	P0a|P0x|P8) echo "no-sleep off" ;;
	P0b|N1|N2|P1) echo "no-sleep on" ;;
	P4) echo "s2i on" ;;
	*) return 1 ;;
	esac
}
# pt_planned <step>: the planned writes, one token (the ledger's reservation line, A8.4)
pt_planned() {
	case "$1" in
	P0a) echo "arm" ;;
	P0x) echo "none" ;;
	P0b) echo "arm" ;;
	P8) echo "arm,fire:p1-after-refusal" ;;
	N1) echo "arm,fire:px,fire:p1" ;;
	N2) echo "arm,fire:other-nonce-p1" ;;
	P1) echo "arm,fire:p1" ;;
	P4) echo "arm,fire:p4" ;;
	*) return 1 ;;
	esac
}
# pt_other_nonce <nonce>: N2's 16 hex that differ from the nonce in every digit (15 - digit)
pt_other_nonce() {
	local n=$1 o= i c
	for ((i = 0; i < 16; i++)); do c=$((16#${n:i:1})); o+=$(printf '%x' $((15 - c))); done
	echo "$o"
}

# ---- the manifest -------------------------------------------------------------------------------
# pt_manifest <manifest.json>: PM[<key>] for every top-level scalar (string or number) whose value
# is printable ASCII without tabs; 1 if the file is not one JSON object
declare -A PM
pt_manifest() {
	local k v out
	PM=()
	out=$(perl -MJSON::PP -e '
		local $/; open(my $f, "<:raw", $ARGV[0]) or exit 2; my $t = <$f>;
		my $j = eval { JSON::PP->new->decode($t) }; ref($j) eq "HASH" or exit 3;
		for my $k (sort keys %$j) { my $v = $j->{$k}; next if ref $v;
			next unless defined $v && $k =~ /^[a-z_0-9A-Z]+$/ && $v =~ /^[\x20-\x7e]*$/;
			print "$k\t$v\n"; }' "$1" 2>/dev/null) || return 1
	while IFS=$'\t' read -r k v; do PM[$k]=$v; done <<< "$out"
	return 0
}
# pt_check_manifest <manifest.json> <step> <recovery sha256 (this script's own)>: PT_WHY on refusal.
# Sets PT_NONCE, PT_DAILY, PT_RESET, PT_VARIANT, PT_BANNER, PT_RELEASE, PT_COMMIT, PT_BUILD, PT_SRC,
# PT_DTBSHA, PT_IMGSHA.
pt_check_manifest() {
	local m=$1 st=$2 h=$3 shape ks
	pt_is_step "$st" || { PT_WHY="'$st' is not a step of this series ($PT_STEPS)"; return 1; }
	[ -f "$m" ] || { PT_WHY="the pack has no manifest.json"; return 1; }
	pt_manifest "$m" || { PT_WHY="manifest.json is not one JSON object"; return 1; }
	# (A6 S4) run-trial.sh refuses a pack without daily_boot_sha256
	[[ ${PM[daily_boot_sha256]:-} =~ $PT_HEX64 ]] || { PT_WHY="the pack's manifest has no daily_boot_sha256 (64 lowercase hex)"; return 1; }
	[ "${PM[step]:-}" = "$st" ] || { PT_WHY="the pack was built for step '${PM[step]:-none}', not $st"; return 1; }
	[ "${PM[recovery_sha256]:-}" = "$h" ] || { PT_WHY="manifest recovery_sha256 '${PM[recovery_sha256]:-none}' is not recovery.img's $h"; return 1; }
	[[ ${PM[panic_test_nonce]:-} =~ $PT_HEX16 ]] || { PT_WHY="manifest panic_test_nonce is not 16 lowercase hex"; return 1; }
	[ "${PM[panic_test]:-}" = on ] || { PT_WHY="manifest panic_test is not on"; return 1; }
	shape=$(pt_shape "$st")
	[ "${PM[dtb_variant]:-} ${PM[panic_reset]:-}" = "$shape" ] ||
		{ PT_WHY="manifest dtb_variant/panic_reset '${PM[dtb_variant]:-} ${PM[panic_reset]:-}' is not step $st's '$shape'"; return 1; }
	[ "${PM[restore_recovery_sha256]:-}" = "$PT_RESTORE" ] || { PT_WHY="manifest restore_recovery_sha256 is not the bright image"; return 1; }
	for ks in kernel_commit:'^[0-9a-f]{40}$' Image_sha256:"$PT_HEX64" dtb_sha256:"$PT_HEX64" \
		kernel_build_dir:'^/mnt/ssd/[A-Za-z0-9._/-]+$' kernel_release:'^[A-Za-z0-9._+-]+$' kernel_banner:'^Linux version .+'; do
		[[ ${PM[${ks%%:*}]:-} =~ ${ks#*:} ]] || { PT_WHY="manifest ${ks%%:*} is missing or malformed"; return 1; }
	done
	[[ ${PM[kernel_source]:-} =~ ^(/mnt/ssd/[A-Za-z0-9._/-]+)\ at\ ([0-9a-f]{40})$ ]] && [ "${BASH_REMATCH[2]}" = "${PM[kernel_commit]:-}" ] ||
		{ PT_WHY="manifest kernel_source is not '<gekko path> at <kernel_commit>'"; return 1; }
	PT_SRC=${BASH_REMATCH[1]}
	PT_NONCE=${PM[panic_test_nonce]:-}; PT_DAILY=${PM[daily_boot_sha256]:-}; PT_RESET=${PM[panic_reset]:-}
	PT_VARIANT=${PM[dtb_variant]:-}; PT_BANNER=${PM[kernel_banner]:-}; PT_RELEASE=${PM[kernel_release]:-}
	PT_COMMIT=${PM[kernel_commit]:-}; PT_BUILD=${PM[kernel_build_dir]:-}; PT_DTBSHA=${PM[dtb_sha256]:-}; PT_IMGSHA=${PM[Image_sha256]:-}
	return 0
}

# ---- ODIN-ALLOWLIST.txt and the two tars (A3.4 item 4, A10 preflight) ----------------------------
# Format (one archive per line, '#' comments): <name> <tar sha256> <member> <member bytes>
# <member sha256> <partition> <mapping established|pending>. Exactly bright-recovery.tar
# (recovery.img -> RECOVERY, the bright image) and daily-boot.tar (boot.img -> BOOT).
# pt_allow_line <file> <name>: AL_* fields of that entry (exactly one line)
pt_allow_line() {
	local f=$1 want=$2 n=0 a b c d e g h x
	AL_TAR=; AL_MEMBER=; AL_BYTES=; AL_MSHA=; AL_PART=; AL_MAP=
	while read -r a b c d e g h x; do
		case "$a" in ''|'#'*) continue ;; esac
		[ "$a" = "$want" ] || continue
		n=$((n + 1)); [ -z "$x" ] || return 1
		AL_TAR=$b; AL_MEMBER=$c; AL_BYTES=$d; AL_MSHA=$e; AL_PART=$g; AL_MAP=$h
	done < "$f"
	[ "$n" = 1 ] && [[ $AL_TAR =~ $PT_HEX64 ]] && [[ $AL_MSHA =~ $PT_HEX64 ]] && [[ $AL_BYTES =~ ^[1-9][0-9]*$ ]] &&
		[[ $AL_MEMBER =~ ^[a-z0-9._-]+$ ]] && { [ "$AL_MAP" = established ] || [ "$AL_MAP" = pending ]; }
}
# pt_tar_ok <tar> : the tar's sha256 is AL_TAR, it holds exactly one member, AL_MEMBER, a regular
# file of AL_BYTES bytes whose sha256 is AL_MSHA
pt_tar_ok() {
	local t=$1 h l n=0 nm sz
	h=$(sha256sum < "$t" 2>/dev/null | cut -c1-64); [ "$h" = "$AL_TAR" ] || { PT_WHY="$t has sha256 '${h:-unreadable}', not the allowlisted $AL_TAR"; return 1; }
	l=$(tar -tvf "$t" 2>/dev/null) || { PT_WHY="$t cannot be listed"; return 1; }
	while read -r perm own sz rest; do
		n=$((n + 1)); nm=${rest##* }
		[ "${perm:0:1}" = - ] && [ "$nm" = "$AL_MEMBER" ] && [ "$sz" = "$AL_BYTES" ] || { PT_WHY="$t member '$nm' ($perm, $sz bytes) is not $AL_MEMBER ($AL_BYTES bytes)"; return 1; }
	done <<< "$l"
	[ "$n" = 1 ] || { PT_WHY="$t holds $n members, not exactly one"; return 1; }
	h=$(tar -xOf "$t" "$AL_MEMBER" 2>/dev/null | sha256sum | cut -c1-64)
	[ "$h" = "$AL_MSHA" ] || { PT_WHY="$t member $AL_MEMBER has sha256 '$h', not $AL_MSHA"; return 1; }
}
# pt_check_artifacts <daily boot sha256>: refuses while ODIN-ALLOWLIST.txt or either tar is
# missing or fails its hash, or while the boot.img -> BOOT mapping is not established
pt_check_artifacts() {
	local daily=$1 al=$PT_ROLLBACK/ODIN-ALLOWLIST.txt h
	[ -f "$al" ] || { PT_WHY="$al is missing (A10 preflight)"; return 1; }
	h=$(sha256sum < "$al" | cut -c1-64)
	[ "$h" = "$PT_ALLOWLIST_SHA256" ] || { PT_WHY="$al has sha256 $h, not the pinned $PT_ALLOWLIST_SHA256"; return 1; }
	# (fix1, finding 6) odin-ui.ps1 pins the same digest itself: exactly one pin line, this one
	[ -f "$PT_ROLLBACK/odin-ui.ps1" ] || { PT_WHY="$PT_ROLLBACK/odin-ui.ps1 is missing"; return 1; }
	[ "$(tr -d '\r' < "$PT_ROLLBACK/odin-ui.ps1" | grep -c '^\$AllowSha256 = ')" = 1 ] &&
		[ "$(tr -d '\r' < "$PT_ROLLBACK/odin-ui.ps1" | grep -c "^\\\$AllowSha256 = '$PT_ALLOWLIST_SHA256'\$")" = 1 ] ||
		{ PT_WHY="$PT_ROLLBACK/odin-ui.ps1 does not pin the allowlist digest $PT_ALLOWLIST_SHA256 (\$AllowSha256)"; return 1; }
	pt_allow_line "$al" bright-recovery.tar || { PT_WHY="$al has no single well-formed bright-recovery.tar line"; return 1; }
	[ "$AL_MEMBER $AL_PART $AL_MSHA $AL_MAP" = "recovery.img RECOVERY $PT_BRIGHT_MEMBER established" ] ||
		{ PT_WHY="$al: bright-recovery.tar is not recovery.img -> RECOVERY (the bright image, mapping established)"; return 1; }
	[ -f "$PT_ROLLBACK/bright-recovery.tar" ] || { PT_WHY="$PT_ROLLBACK/bright-recovery.tar is missing"; return 1; }
	pt_tar_ok "$PT_ROLLBACK/bright-recovery.tar" || return 1
	pt_allow_line "$al" daily-boot.tar || { PT_WHY="$al has no single well-formed daily-boot.tar line"; return 1; }
	[ "$AL_MEMBER $AL_PART $AL_MSHA" = "boot.img BOOT $daily" ] ||
		{ PT_WHY="$al: daily-boot.tar is not boot.img -> BOOT with the pack's daily_boot_sha256 $daily"; return 1; }
	[ -f "$PT_ROLLBACK/daily-boot.tar" ] || { PT_WHY="$PT_ROLLBACK/daily-boot.tar is missing (A10 preflight)"; return 1; }
	pt_tar_ok "$PT_ROLLBACK/daily-boot.tar" || return 1
	[ "$AL_MAP" = established ] || { PT_WHY="the boot.img -> BOOT mapping of daily-boot.tar is not established (A10 preflight: P0a does not start)"; return 1; }
	return 0
}

# ---- check-panic-pack.sh on gekko (A6; --step = the step named on the command line) ---------------
# The remote side: a private dir under /dev/shm, this pack's recovery.img and manifest.json (from the
# PC: the bytes that will be flashed), an empty-file copy of the PC ledger, the DTB taken from the
# loader by the manifest's dtb_sha256 (exactly one match), the checker from git at the pinned commit
# and checked by sha256. Removed on every exit.
PT_REMOTE='set -u
step=$1; exp=$2; build=$3; src=$4; commit=$5; dtbsha=$6; ccommit=$7; csha=$8; csrc=$9; wa=()
for x in ${10:-}; do case "$x" in *[!A-Za-z0-9._/:-]*|*..*) echo "ERROR waiver $x"; exit 2 ;; esac; wa+=(--waive "$x"); done
for x in "$build" "$src" "$csrc"; do case "$x" in /mnt/ssd/*) ;; *) echo "ERROR path $x"; exit 2 ;; esac
	case "$x" in *[!A-Za-z0-9._/-]*|*..*) echo "ERROR path $x"; exit 2 ;; esac; done
umask 077
d=$(mktemp -d /dev/shm/panic-check.XXXXXXXX) || { echo "ERROR no private dir"; exit 2; }
case "$d" in /dev/shm/panic-check.????????) ;; *) echo "ERROR private dir $d"; exit 2 ;; esac
trap "rm -rf -- \"$d\"" EXIT
mkdir "$d/in" "$d/pack" || exit 2
tar -xf - -C "$d/in" --no-same-owner || { echo "ERROR input"; exit 2; }
[ -f "$d/in/pack/recovery.img" ] && [ -f "$d/in/pack/manifest.json" ] && [ -d "$d/in/ledger" ] || { echo "ERROR input layout"; exit 2; }
mv "$d/in/pack/recovery.img" "$d/in/pack/manifest.json" "$d/pack/" && mv "$d/in/ledger" "$d/ledger" || exit 2
python3 -I - "$d/pack/recovery.img" "$dtbsha" "$d/dtb.dtb" <<"PY" || { echo "ERROR no single DTB with the manifest dtb_sha256 in recovery.img"; exit 2; }
import hashlib, struct, sys
b = open(sys.argv[1], "rb").read(); hit = []; i = b.find(b"\xd0\x0d\xfe\xed")
while i >= 0:
    if i + 8 <= len(b):
        n = struct.unpack(">I", b[i + 4:i + 8])[0]
        if 40 <= n <= len(b) - i and hashlib.sha256(b[i:i + n]).hexdigest() == sys.argv[2]:
            hit.append(b[i:i + n])
    i = b.find(b"\xd0\x0d\xfe\xed", i + 1)
if len(hit) != 1: sys.exit(1)
open(sys.argv[3], "xb").write(hit[0])
PY
git -C "$csrc" show "$ccommit:Documentation/crownlte/check-panic-pack.sh" > "$d/check-panic-pack.sh" || { echo "ERROR checker"; exit 2; }
h=$(sha256sum < "$d/check-panic-pack.sh" | cut -c1-64)
[ "$h" = "$csha" ] || { echo "ERROR checker sha256 $h"; exit 2; }
sh "$d/check-panic-pack.sh" --mode trial --image "$build/arch/arm64/boot/Image" --dtb "$d/dtb.dtb" \
	--src "$src" --commit "$commit" --vmlinux "$build/vmlinux" --ledger-dir "$d/ledger" \
	--pack "$d/pack" --expect-recovery-sha256 "$exp" --step "$step" "${wa[@]}"
rc=$?
echo "@checker-rc $rc"
exit $rc'
# pt_check_pack <trial dir> <step> <recovery sha256> <log file>: 0 only for the checker's exit 0
# with a "RESULT" line and no FAIL line. The ledger's file names go as empty files.
pt_check_pack() {
	local d=$1 st=$2 exp=$3 lf=$4 s rc f
	s=$(mktemp -d "${TMPDIR:-/tmp}/pt-pack.XXXXXXXX") || { PT_WHY="no private temp directory"; return 1; }
	mkdir "$s/pack" "$s/ledger" && cp "$d/recovery.img" "$d/manifest.json" "$s/pack/" ||
		{ rm -rf "$s"; PT_WHY="the pack could not be staged for the check"; return 1; }
	for f in "$PT_LEDGER"/*; do [ -f "$f" ] && : > "$s/ledger/${f##*/}"; done
	tar -cf "$s/in.tar" -C "$s" pack ledger || { rm -rf "$s"; PT_WHY="the check input could not be packed"; return 1; }
	timeout -k 10 1200 "$PT_SSH" -o BatchMode=yes "$PT_GEKKO" "bash -c \"\$(echo $(printf %s "$PT_REMOTE" | base64 -w0) | base64 -d)\" panic-check $(printf '%q ' \
		"$st" "$exp" "$PT_BUILD" "$PT_SRC" "$PT_COMMIT" "$PT_DTBSHA" "$PT_CHECKER_COMMIT" "$PT_CHECKER_SHA256" "$PT_CHECKER_SRC" "$PT_CHECKER_WAIVE")" \
		< "$s/in.tar" > "$lf" 2>&1 7>&-
	rc=$?
	rm -rf "$s"
	tr -d '\r' < "$lf" > "$lf.n" 2>/dev/null && mv "$lf.n" "$lf"
	if [ "$rc" = 0 ] && grep -q '^@checker-rc 0$' "$lf" && grep -q '^RESULT' "$lf" && ! grep -q '^FAIL' "$lf"; then return 0; fi
	PT_WHY="check-panic-pack.sh --step $st on gekko did not pass (exit $rc; $(grep -c '^FAIL' "$lf") FAIL lines; $(grep -m1 '^ERROR' "$lf")): see $lf"
	return 1
}

# ---- the reservation ledger (A8.4) -------------------------------------------------------------
# panic-ledger.ps1 (beside this file) does the file work: reserve = [IO.File]::Open(<dir>\<nonce>,
# CreateNew), append = an existing file only; each write flushed to disk and read back. The PC
# ledger directory is never created here.
pt_ps_ledger() { # <reserve|append|verdict> <nonce> <line>   (verdict: <nonce>.verdict, CreateNew)
	local o rc f=$PT_LEDGER/$2
	[ "$1" = verdict ] && f=$f.verdict
	o=$("$PT_PSH" -NoProfile -ExecutionPolicy Bypass -File "$("$PT_CYG" -w "$PT_TOOLS/panic-ledger.ps1")" -Action "$1" \
		-Dir "$("$PT_CYG" -w "$PT_LEDGER")" -Nonce "$2" -Line "$3" 2>&1 7>&-); rc=$?
	o=${o//$'\r'/}
	[ "$rc" = 0 ] && [ "${o##*$'\n'}" = ok ] || { PT_WHY="panic-ledger.ps1 $1 failed (rc $rc: ${o##*$'\n'})"; return 1; }
	# read back from here too: the file holds the line as its last line
	[ "$(tail -n 1 "$f" 2>/dev/null | tr -d '\r')" = "$3" ] || { PT_WHY="the ledger line for $2 does not read back"; return 1; }
}
pt_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
# pt_reserve <nonce> <pack sha256> <step>: the reservation, before any write for the pack
pt_reserve() {
	[ -d "$PT_LEDGER" ] || { PT_WHY="the ledger directory $PT_LEDGER does not exist (it is created once by hand, INSTALL.md)"; return 1; }
	[ -e "$PT_LEDGER/$1" ] && { PT_WHY="nonce $1 is already reserved in $PT_LEDGER: a new attempt needs a new pack"; return 1; }
	pt_ps_ledger reserve "$1" "$(pt_utc) $2 $1 $3 $(pt_planned "$3")"
}
# pt_ledger <nonce> <words...>: one more line, "<UTC> <words>"
pt_ledger() { local n=$1; shift; pt_ps_ledger append "$n" "$(pt_utc) $*"; }
# (fix1, finding 1) pt_record <nonce> <step> <pack sha256> <RETURNED> <CAUSE> <after sha256|-> <dir>:
# the run's scored verdict beside its reservation, <nonce>.verdict, written once (CreateNew):
# "<UTC> verdict <step> <nonce> <pack sha256> RETURNED <v> CAUSE <c> after <sha256|-> dir <dir>";
# (fix2, finding 4) <dir> is the trial dir and <after> the sha256 of its panic/after-checks.txt: a P0a
# PASS record is the only source of P1's and P4's A9.3 baseline
pt_record() { pt_ps_ledger verdict "$1" "$(pt_utc) verdict $2 $1 $3 RETURNED $4 CAUSE $5 after $6 dir $7"; }
# (fix2, finding 4) pt_baseline_ok <after-checks file> <sha256>: the file has that sha256 and a readable
# value for every compared key (its last line of each, as the scorer reads it). (fix5, item 5) The
# readability rule is the scorer's own: panic-score.pl --readable (beside this file) judges the file
# with the very keys and rule its after_equal uses (a shell copy of the rule had let
# battery=unreadable through), so a baseline that passes here is one the scorer can compare.
pt_baseline_ok() {
	local f=$1 want=$2 h o
	[ -f "$f" ] || { PT_WHY="the P0a A9.3 baseline $f is missing"; return 1; }
	h=$(sha256sum < "$f" 2>/dev/null | cut -c1-64)
	[ "$h" = "$want" ] || { PT_WHY="the P0a A9.3 baseline $f has sha256 '$h', not the recorded $want (a stale or changed attempt)"; return 1; }
	if ! o=$(perl "$PT_LIBDIR/panic-score.pl" --readable "$f" 2>&1) || [ "$o" != readable ]; then
		if [[ $o =~ ^unreadable\ ([a-z0-9_]+)$ ]]; then PT_WHY="the P0a A9.3 baseline has no readable ${BASH_REMATCH[1]} (panic-score.pl's rule)"
		else PT_WHY="the P0a A9.3 baseline could not be judged by panic-score.pl --readable ($(head -c 200 <<< "$o" | tr '\n' ' '))"; fi
		return 1
	fi
}
# (fix1, finding 1) pt_gate <step>: the A10.2 order and gates, from the ledger alone. The order is
# P0a P0x P0b P8 N1 N2 P1 P4; a step runs only when every step before it has RETURNED PASS as its
# LATEST result (the latest attempt by reservation time; a tie counts as not PASS). That holds the
# listed gates (P0x after a full P0a PASS, P0b after P0x PASS, P8 after P0b PASS, N1 and N2 after P8
# PASS, P1 after N2 PASS, P4 after P1 PASS) and refuses a later step while any earlier step's latest
# result is INCONCLUSIVE or FAIL. A reservation without a verdict record (an attempt never scored)
# counts as INCONCLUSIVE. Anything unexpected in the ledger (another name, a malformed or
# inconsistent line, a verdict without its reservation) refuses. No override. (fix2, finding 4) PT_P0A_*
# = the latest P0a record (nonce, after-checks sha256, trial dir); P1 and P4 also need its A9.3
# baseline: recorded, and its file still with that sha256 and readable (pt_baseline_ok).
pt_gate() {
	local st=$1 s f b line u ps nn sp pl x vu vw vs vn vp vr v vc vx va vah vd vdir n
	local -A lt lv
	PT_P0A_NONCE=; PT_P0A_AFTER=; PT_P0A_DIR=
	pt_is_step "$st" || { PT_WHY="'$st' is not a step of this series ($PT_STEPS)"; return 1; }
	[ -d "$PT_LEDGER" ] || { PT_WHY="the ledger directory $PT_LEDGER does not exist"; return 1; }
	for f in "$PT_LEDGER"/* "$PT_LEDGER"/.[!.]* "$PT_LEDGER"/..?*; do
		[ -e "$f" ] || [ -L "$f" ] || continue
		b=${f##*/}
		if [[ $b =~ ^[0-9a-f]{16}\.verdict$ ]]; then
			[ -f "$f" ] && [ ! -L "$f" ] && [ -f "${f%.verdict}" ] || { PT_WHY="the ledger holds the verdict record $b without its reservation"; return 1; }
			continue
		fi
		[[ $b =~ ^[0-9a-f]{16}$ ]] || { PT_WHY="the ledger holds an unexpected entry '$b'"; return 1; }
		[ -f "$f" ] && [ ! -L "$f" ] || { PT_WHY="the reservation $b is not a regular file"; return 1; }
		line=; IFS= read -r line < "$f"; line=${line%$'\r'}
		read -r u ps nn sp pl x <<< "$line"
		[[ $u =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && [[ $ps =~ $PT_HEX64 ]] && [ "$nn" = "$b" ] &&
			pt_is_step "$sp" && [ -n "$pl" ] && [ -z "$x" ] || { PT_WHY="the reservation $b is not well formed"; return 1; }
		v=INCONCLUSIVE	# an attempt without a verdict record was never scored
		vah=-; vdir=-
		if [ -e "$f.verdict" ] || [ -L "$f.verdict" ]; then
			[ -f "$f.verdict" ] && [ ! -L "$f.verdict" ] || { PT_WHY="the verdict record of $b is not a regular file"; return 1; }
			n=$(grep -c '' "$f.verdict"); line=; IFS= read -r line < "$f.verdict"; line=${line%$'\r'}
			read -r vu vw vs vn vp vr v vc vx va vah vd vdir x <<< "$line"
			[ "$n" = 1 ] && [[ $vu =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && [ "$vw" = verdict ] && [ "$vs" = "$sp" ] &&
				[ "$vn" = "$b" ] && [ "$vp" = "$ps" ] && [ "$vr" = RETURNED ] && [ "$vc" = CAUSE ] && [ -z "$x" ] &&
				[[ $v =~ ^(PASS|FAIL|INCONCLUSIVE)$ ]] && [[ $vx =~ ^(FAIL|INCONCLUSIVE)$ ]] &&
				[ "$va" = after ] && [[ $vah =~ ^([0-9a-f]{64}|-)$ ]] && [ "$vd" = dir ] && [[ $vdir =~ ^(/[A-Za-z0-9._/+@-]+|-)$ ]] ||
				{ PT_WHY="the verdict record of $b is not well formed or does not match its reservation"; return 1; }
		fi
		if [ -z "${lt[$sp]:-}" ] || [[ $u > ${lt[$sp]} ]]; then lt[$sp]=$u; lv[$sp]=$v
			[ "$sp" = P0a ] && { PT_P0A_NONCE=$b; PT_P0A_AFTER=$vah; PT_P0A_DIR=$vdir; }
		elif [ "$u" = "${lt[$sp]}" ] && [ "$v" != PASS ]; then lv[$sp]=$v; fi
	done
	PT_GATE=
	for s in $PT_STEPS; do
		if [ "$s" = "$st" ]; then
			# (fix2, finding 4) P1, P4: the A9.3 baseline of the P0a PASS that opened the gate, or no run
			case "$st" in P1|P4)
				[[ $PT_P0A_AFTER =~ $PT_HEX64 ]] && [ "$PT_P0A_DIR" != - ] ||
					{ PT_WHY="step $st needs the A9.3 baseline of the P0a PASS $PT_P0A_NONCE, and its verdict record names none"; return 1; }
				pt_baseline_ok "$PT_P0A_DIR/panic/after-checks.txt" "$PT_P0A_AFTER" || { PT_WHY="step $st: $PT_WHY"; return 1; } ;;
			esac
			return 0
		fi
		[ -n "${lv[$s]:-}" ] || { PT_WHY="step $st needs a RETURNED PASS of $s first (A10.2 order; the ledger has no $s run)"; return 1; }
		[ "${lv[$s]}" = PASS ] || { PT_WHY="step $st needs $s's latest result to be RETURNED PASS, and it is ${lv[$s]} (A10.2 gates)"; return 1; }
		PT_GATE="$PT_GATE $s"
	done
	PT_WHY="step $st is not in the order"; return 1
}

# ---- device-side commands (A3.5, A8.4); PT_ROOT prefixes the device paths for the host tests ------
PT_ROOT=${PANIC_DEVROOT:-}
PT_PSH=${PT_PSH:-${PSH:-powershell.exe}}; PT_CYG=${PT_CYG:-${CYG:-cygpath}}; PT_TOOLS=${PT_TOOLS:-${TOOLS:-.}}
# slot_sha <PARTNAME>: the sha256 of the whole partition named so in exactly one
# /sys/class/block/*/uevent; O_DIRECT if dd takes it; non-zero unless the byte count dd reports is
# the partition size and every stage succeeded. dd's statistics (stderr) and the digest are captured
# in a fixed order: the inner substitution holds only sha256sum's output and ends after the whole
# pipeline (dd's statistics are already written to the outer capture by then), the digest follows as
# "H <sha256>" (one shared pipe interleaved them: seen on Git Bash, possible on the phone)
pt_slot_sha_fn() {
	cat <<EOF
slot_sha() { n=0; dn=; sd=; for u in $PT_ROOT/sys/class/block/*/uevent; do grep -qx "PARTNAME=\$1" "\$u" 2>/dev/null || continue; n=\$((n + 1)); dn=\$(grep '^DEVNAME=' "\$u"); dn=\${dn#DEVNAME=}; sd=\${u%/uevent}; done; [ "\$n" = 1 ] && [ -n "\$dn" ] || return 1; case "\$dn" in *[!a-z0-9]*) return 1 ;; esac; dev=$PT_ROOT/dev/block/\$dn; [ -e "\$dev" ] || return 1; sz=\$(cat "\$sd/size") || return 1; case "\$sz" in ''|*[!0-9]*) return 1 ;; esac; want=\$((sz * 512)); fl=; dd if="\$dev" of=/dev/null bs=4096 count=1 iflag=direct 2>/dev/null && fl=iflag=direct; o=\$( { hs=\$(dd if="\$dev" bs=1048576 \$fl 2>&3 | sha256sum) || exit 1; printf 'H %s\n' "\$hs"; } 3>&1 ) || return 1; h=\$(printf '%s\n' "\$o" | grep -E '^H [0-9a-f]{64}( |\$)'); c=\$(printf '%s\n' "\$o" | grep -E '^[0-9]+ bytes'); [ "\$(printf '%s\n' "\$h" | grep -c .)" = 1 ] && [ "\$(printf '%s\n' "\$c" | grep -c .)" = 1 ] || return 1; c=\${c%% *}; [ "\$c" = "\$want" ] || return 1; h=\${h#H }; echo "\${h%% *}"; }
EOF
}
# pt_arm_script <boot_id> <setup line> <token> <daily_boot_sha256> <recovery_sha256>: the A3.5 arm
# command, verbatim but for the values and slot_sha
pt_arm_script() {
	local b=$1 sl=$2 t=$3 db=$4 rs=$5
	printf '%s; ' '(set -o pipefail) 2>/dev/null && set -o pipefail'	# mksh has it; a shell without it must not exit here
	pt_slot_sha_fn | tr '\n' ' '
	printf '; '
	cat <<EOF | tr '\n' ' '
b=\$(cat $PT_ROOT/proc/sys/kernel/random/boot_id);
[ "\$b" = "$b" ] || { echo "arm: boot mismatch"; exit 90; };
d=\$(dmesg);
n=\$(printf '%s\n' "\$d" | grep -cE 'trial panic reset: (standby|not ready: .*) token [0-9a-f]{16}\$');
m=\$(printf '%s\n' "\$d" | grep -cE 'trial panic reset: $sl token $t\$');
[ "\$n" = 1 ] && [ "\$m" = 1 ] || { echo "arm: token mismatch \$n \$m"; exit 91; };
hb=\$(slot_sha BOOT) || { echo "arm: BOOT read failed"; exit 94; };
hr=\$(slot_sha RECOVERY) || { echo "arm: RECOVERY read failed"; exit 94; };
[ "\$hb" = "$db" ] || { echo "arm: BOOT mismatch"; exit 92; };
[ "\$hr" = "$rs" ] || { echo "arm: RECOVERY mismatch"; exit 93; };
echo "arm: writing";
printf '%s' "$t" > $PT_ROOT/sys/kernel/crownlte_trial_panic_reset/arm; echo "arm: rc=\$?";
dmesg | grep 'trial panic reset: ' | tail -n 3
EOF
}
# pt_fire_script <boot_id> <payload>: one write (A8.4)
pt_fire_script() {
	cat <<EOF | tr '\n' ' '
b=\$(cat $PT_ROOT/proc/sys/kernel/random/boot_id);
[ "\$b" = "$1" ] || { echo "pt: boot mismatch"; exit 90; };
printf '%s' "$2" > $PT_ROOT/sys/kernel/crownlte_panic_test/fire; echo "pt: rc=\$?";
dmesg | grep 'panic-test: ' | tail -n 3
EOF
}
# the fixed errno table (A8.4): the shell's error text that must match the kernel's returned value
pt_errno_text() {
	case "$1" in
	22) echo "Invalid argument" ;; 13) echo "Permission denied" ;; 114) echo "Operation already in progress" ;;
	19) echo "No such device" ;; 125) echo "Operation canceled" ;; 16) echo "Device or resource busy" ;;
	11) echo "Try again" ;; 5) echo "I/O error" ;; 1) echo "Operation not permitted" ;;
	*) return 1 ;;
	esac
}
# _pt_lines <file>: its lines, CR removed
_pt_lines() { tr -d '\r' < "$1" 2>/dev/null; }
# pt_classify_arm <stdout file> <stderr file> <token>: PT_OUT = armed | refused | unknown |
# not-sent; PT_ERRNO (refused), PT_WHYK (the kernel's reason), PT_CODE (not-sent: 90-94)
pt_classify_arm() {
	local o e t=$3 l rc= k= kw= code= wr=0 ar=0 text
	PT_OUT=unknown; PT_ERRNO=; PT_WHYK=; PT_CODE=
	o=$(_pt_lines "$1"); e=$(_pt_lines "$2")
	while IFS= read -r l; do
		case "$l" in
		"arm: boot mismatch") code=90 ;;
		"arm: token mismatch "*) code=91 ;;
		"arm: BOOT read failed"|"arm: RECOVERY read failed") code=94 ;;
		"arm: BOOT mismatch") code=92 ;;
		"arm: RECOVERY mismatch") code=93 ;;
		"arm: writing") wr=1 ;;
		"arm: rc="*) rc=${l#arm: rc=} ;;
		esac
		[[ $l =~ trial\ panic\ reset:\ armed\ token\ ([0-9a-f]{16})$ ]] && [ "${BASH_REMATCH[1]}" = "$t" ] && ar=1
		[[ $l =~ trial\ panic\ reset:\ arm\ refused:\ (.+)\ \((-[0-9]+)\)$ ]] && { kw=${BASH_REMATCH[1]}; k=${BASH_REMATCH[2]#-}; }
	done <<< "$o"
	if [ -n "$code" ] && [ "$wr" = 0 ] && [ -z "$rc" ]; then PT_OUT=not-sent; PT_CODE=$code; return 0; fi
	[ "$wr" = 1 ] && [ -z "$code" ] || return 0
	if [ "$rc" = 0 ] && [ "$ar" = 1 ] && [ -z "$k" ]; then PT_OUT=armed; return 0; fi
	if [[ $rc =~ ^[1-9][0-9]*$ ]] && [ -n "$k" ] && [ "$ar" = 0 ] && text=$(pt_errno_text "$k") && [[ $e == *"$text"* ]]; then
		PT_OUT=refused; PT_ERRNO=$k; PT_WHYK=$kw
	fi
	return 0
}
# pt_classify_fire <stdout file> <stderr file>: PT_OUT = errno | not-sent | none (no confirmation:
# no rc line, e.g. the transport was lost) | unknown (an rc line but no matching kernel value and
# shell text); PT_ERRNO, PT_WHYK (the kernel's reason, or "p4 store returns")
pt_classify_fire() {
	local o e l rc= k= kw= nb=0 text
	PT_OUT=none; PT_ERRNO=; PT_WHYK=; PT_CODE=
	o=$(_pt_lines "$1"); e=$(_pt_lines "$2")
	while IFS= read -r l; do
		case "$l" in "pt: boot mismatch") nb=1 ;; "pt: rc="*) rc=${l#pt: rc=} ;; esac
		[[ $l =~ panic-test:\ refused:\ (.+)\ \((-[0-9]+)\)$ ]] && { kw=${BASH_REMATCH[1]}; k=${BASH_REMATCH[2]#-}; }
		[[ $l =~ panic-test:\ p4\ store\ returns\ \((-[0-9]+)\)$ ]] && { kw="p4 store returns"; k=${BASH_REMATCH[1]#-}; }
	done <<< "$o"
	if [ "$nb" = 1 ] && [ -z "$rc" ]; then PT_OUT=not-sent; PT_CODE=90; return 0; fi
	[ -n "$rc" ] || return 0
	PT_OUT=unknown
	if [[ $rc =~ ^[1-9][0-9]*$ ]] && [ "$nb" = 0 ] && [ -n "$k" ] && text=$(pt_errno_text "$k") && [[ $e == *"$text"* ]]; then
		PT_OUT=errno; PT_ERRNO=$k; PT_WHYK=$kw
	fi
	return 0
}

# ---- read-only checks (A9.3) ----------------------------------------------------------------------
# pt_partitions_ok <file with /proc/partitions>: only the UFS LUNs (and their partitions), loop,
# ram, zram and dm devices; at least sda
pt_partitions_ok() {
	local maj min blk name seen=0 dsk
	while read -r maj min blk name; do
		case "$maj" in @pbfail*) PT_WHY="/proc/partitions could not be read"; return 1 ;; esac
		[[ $maj =~ ^[0-9]+$ ]] || continue
		case "$name" in
		loop[0-9]*|ram[0-9]*|zram[0-9]*|dm-[0-9]*) continue ;;
		sd[a-z]|sd[a-z][0-9]*) dsk=${name:0:3}; [[ " $PT_UFS_DISKS " == *" $dsk "* ]] || { PT_WHY="/proc/partitions shows $name (not a UFS LUN of this phone)"; return 1; }; seen=1 ;;
		*) PT_WHY="/proc/partitions shows $name (only the UFS LUNs may be present)"; return 1 ;;
		esac
	done < "$1"
	[ "$seen" = 1 ] || { PT_WHY="/proc/partitions shows no UFS LUN (unreadable?)"; return 1; }
}
# (fix1, finding 7) pt_usb_sh: the device-side listing of the usb-storage and uas driver
# directories (root; no single quotes, so it also runs inside su -c '...'). (fix2, finding 7) A
# positive, complete enumeration: absence is taken only from a listing that succeeded, never from a
# failed test or stat: /sys/bus is listed (it must name "platform", which every sysfs has); no "usb"
# in it: "@usbabsent usb" (no USB bus); else /sys/bus/usb/drivers is listed, and a driver it names is
# listed in turn ("@usbdrv <driver>" and its entries), one it does not name is "@usbabsent
# <driver>". Any listing that fails: "@usbfail <what>". "@usbok" last only when nothing failed. Names
# are split without globbing (set -f, undone at its end: it runs inside panic-trial.sh's binding).
pt_usb_sh() {
	printf '%s' "set -f; f=0; b=$PT_ROOT/sys/bus; if bl=\$(ls -1 \$b); then hp=0; hu=0; for e in \$bl; do [ \"\$e\" = platform ] && hp=1; [ \"\$e\" = usb ] && hu=1; done; if [ \$hp = 0 ]; then echo \"@usbfail sysfs\"; f=1; elif [ \$hu = 0 ]; then echo \"@usbabsent usb\"; elif dl=\$(ls -1 \$b/usb/drivers); then for d in usb-storage uas; do h=0; for e in \$dl; do [ \"\$e\" = \"\$d\" ] && h=1; done; if [ \$h = 0 ]; then echo \"@usbabsent \$d\"; elif o=\$(ls -1 \$b/usb/drivers/\$d); then echo \"@usbdrv \$d\"; printf \"%s\\n\" \"\$o\"; else echo \"@usbfail \$d\"; f=1; fi; done; else echo \"@usbfail drivers\"; f=1; fi; else echo \"@usbfail sysfs\"; f=1; fi; set +f; [ \"\$f\" = 0 ] && echo @usbok"
}
# pt_usb_ok <file with pt_usb_sh's output>: no interface bound; (fix1, finding 7) an enumeration
# that failed or did not finish ("@usbok" missing, any "@usbfail") is an error, never clean
pt_usb_ok() {
	local l ok=0
	while IFS= read -r l; do l=${l%$'\r'}
		case "$l" in "@usbfail "*) PT_WHY="the USB driver directories could not be listed (${l#@usbfail })"; return 1 ;; @usbok) ok=1; continue ;; esac
		[[ $l =~ (^|[[:space:]])[0-9]+-[0-9.]+:[0-9]+\.[0-9]+($|[[:space:]]) ]] && { PT_WHY="a USB interface is bound to usb-storage or uas ($l)"; return 1; }
	done < "$1"
	[ "$ok" = 1 ] || { PT_WHY="the USB driver enumeration did not complete (no @usbok)"; return 1; }
	return 0
}
# pt_mounts_ok <file with /proc/mounts>: no block device mounted read-write; (fix1, finding 7) a
# failed read ("@pbfail" from the binding command) or a list without a single mount is an error
pt_mounts_ok() {
	local dev mp fs opt rest n=0
	while read -r dev mp fs opt rest; do
		case "$dev" in @pbfail*) PT_WHY="/proc/mounts could not be read"; return 1 ;; esac
		[ -n "$opt" ] && n=$((n + 1))
		case "$dev" in /dev/block/*|/dev/sd*|/dev/mmcblk*|/dev/dm-*|/dev/mapper/*) ;; *) continue ;; esac
		case ",$opt," in *,rw,*) PT_WHY="$dev is mounted read-write on $mp"; return 1 ;; esac
	done < "$1"
	[ "$n" -gt 0 ] || { PT_WHY="/proc/mounts read as empty"; return 1; }
	return 0
}
# (fix3, item 1; design r8 A1.4 as corrected 2026-11-25) PARAM env: sboot's LIVE env is the raw block
# at PARAM offset 0x700000 (4 KiB block 1792): magic 0xcafe0003 at offset 0, the int array at offset
# 0x200. (adv-env.img at the start of PARAM is the factory fallback copy, REBOOT_MODE 4 forever; it is
# never read.) PT_PARAM_CMD (on 4.9, root): ONE read of that block (4096 bytes) as 32-bit words
# (od -Ad -tx4 -v: 256 lines of a decimal offset and 4 words, then a line with the end offset), of
# which only line 1 (offset 0: the magic and 3 header words), lines 33-39 and the offset and first
# word of line 40 (offsets 512-624: words 0..28 of the int array at 0x200) are kept: 4 + 29 words.
# (fix5, item 6) The read is checked whole: od's last line, the end offset (4096 exactly: od
# counts the bytes it got, a partial last word included), then "@dd <dd's exit status>" as the last
# line (dd's status goes through fd 3 and is printed after the whole pipeline ended; od and sed write
# to fd 4, the command's stdout). No single quote in it (it runs inside su -c '...').
PT_PARAM_CMD='{ r=$( { { dd if=/dev/block/by-name/PARAM bs=4096 skip=1792 count=1 2>/dev/null; echo $? >&3; } | od -Ad -tx4 -v | sed -n "1p;33,39p;40s/^\([0-9]* *[0-9a-f]*\).*/\1/p;\$p" >&4; } 3>&1 ); echo "@dd $r"; } 4>&1'
PT_PARAM_MAGIC=cafe0003
# pt_param_parse <PT_PARAM_CMD output>: PT_E0 PT_E2 PT_E4 PT_E28 (hex words of the int array);
# PT_PARAM_BAD = magic | short. 1 (PT_WHY set) unless (fix5, item 6) the last line is "@dd 0", there
# are exactly 11 lines, od's end offset is 4096 (the whole block), and the 9 data lines are od's
# lines 1, 33-39 and 40 (their offsets 0, 512, 528, ... 624) with 4 words each but the last (1: 33
# words), every word 8 lowercase hex digits, and the first word is the magic 0xcafe0003 (fail closed:
# sboot falls back to the factory copy without it). The magic's actual value is never printed.
pt_param_parse() {
	local -a w=() l=() ls=()
	local x i line
	PT_E0=; PT_E2=; PT_E4=; PT_E28=; PT_PARAM_BAD=short
	while IFS= read -r line; do
		line=${line%$'\r'}; [ -n "${line//[[:space:]]/}" ] || continue
		ls+=("$line")
	done <<< "$1"
	# (fix5, item 6) dd's own exit status (the last line): anything but 0 is a failed read
	x=; [ "${#ls[@]}" -gt 0 ] && x=${ls[${#ls[@]}-1]}
	[[ $x =~ ^@dd\ ([0-9]+)$ ]] || { PT_WHY="PARAM's raw env block: no exit status of dd (the read did not finish)"; return 1; }
	[ "${BASH_REMATCH[1]}" = 0 ] || { PT_WHY="PARAM's raw env block: dd exited ${BASH_REMATCH[1]}"; return 1; }
	[ "${#ls[@]}" = 11 ] || { PT_WHY="PARAM's raw env block was not read whole (${#ls[@]} lines; 11 expected)"; return 1; }
	# (fix5, item 6) the whole 4096-byte block: od's end offset
	# ("-": a weakened line-count check must not abort under set -u)
	x=${ls[9]-}
	[[ $x =~ ^[0-9]{1,12}$ ]] && [ "$((10#$x))" = 4096 ] || { PT_WHY="PARAM's raw env block was not read whole (od's end offset is ${x//[^0-9]/}, not 4096)"; return 1; }
	for i in 0 1 2 3 4 5 6 7 8; do
		read -r -a l <<< "${ls[i]-}"
		# od's layout: an offset and 4 words per line; line 9 (word 28 of the int array) holds 1
		[ "$((${#l[@]} - 1))" = "$([ "$i" = 8 ] && echo 1 || echo 4)" ] || { PT_WHY="PARAM's raw env block: od line $((i + 1)) has $((${#l[@]} - 1)) words"; return 1; }
		[[ ${l[0]} =~ ^[0-9]{1,12}$ ]] && [ "$((10#${l[0]}))" = "$([ "$i" = 0 ] && echo 0 || echo $((496 + 16 * i)))" ] || { PT_WHY="PARAM's raw env block: od line $((i + 1)) is not at its offset"; return 1; }
		w+=("${l[@]:1}")
	done
	[ "${#w[@]}" = 33 ] || { PT_WHY="PARAM's raw env block was not read whole (${#w[@]} words; 33 expected)"; return 1; }
	for x in "${w[@]}"; do [[ $x =~ ^[0-9a-f]{8}$ ]] || { PT_WHY="PARAM's raw env block: a word is not 8 hex digits"; return 1; }; done
	[ "${w[0]-}" = "$PT_PARAM_MAGIC" ] || { PT_PARAM_BAD=magic; PT_WHY="PARAM's raw env block at 0x700000 has no 0xcafe0003 magic (sboot would use the factory fallback copy, A1.4)"; return 1; }
	# ("-": never unset after the checks above; it keeps a weakened check from aborting under set -u)
	PT_PARAM_BAD=; PT_E0=${w[4]-}; PT_E2=${w[6]-}; PT_E4=${w[8]-}; PT_E28=${w[32]-}
}
# pt_fact <file> <key> <value>: one fact line (the scorer takes the last line of a key)
pt_fact() { printf '%s=%s\n' "$2" "$3" >> "$1"; }

# ---- (fix1) with rt-journal.sh's adb functions (run-trial.sh, restore-after-hang.sh) --------------
# (fix1, finding 5; A3.4 item 3, A6 S4) pt_bootpin <boot id>: BOOT as rt-op.sh bootsha reads it on
# that boot (O_DIRECT after its cache is dropped), in one call of its own with its own time budget
# PT_BOOTT, apart from every RECOVERY verification; bootsha takes no lock, so a slow, failed or
# hung BOOT read never makes a RECOVERY write or restore look uncertain or wait.
# PT_BOOTV = the digest or "unreadable"; 0 only when it is PT_DAILY. No retry.
pt_bootpin() {
	local l
	PT_BOOTV=unreadable
	rtj_call "$PT_BOOTT" bootsha "$1" || { PT_WHY="no complete answer from rt-op.sh bootsha within ${PT_BOOTT}s"; return 1; }
	while IFS= read -r l; do [[ $l =~ ^boot\ ([0-9a-f]{64})$ ]] && PT_BOOTV=${BASH_REMATCH[1]}; done <<< "$RTJ_OUT"
	[ "$RTJ_RC" = 0 ] && [ "$PT_BOOTV" != unreadable ] ||
		{ PT_BOOTV=unreadable; PT_WHY="rt-op.sh bootsha gave no digest (exit $RTJ_RC: $(tr '\n' ' ' <<< "$RTJ_OUT"))"; return 1; }
	[ "$PT_BOOTV" = "$PT_DAILY" ] || { PT_WHY="BOOT reads $PT_BOOTV, not the daily image $PT_DAILY"; return 1; }
}
# (fix2, finding 5) pt_final_pair: the final RECOVERY verification (rtj_final: fenced, on the named boot)
# and the BOOT pin (pt_bootpin: on the named boot) as one step bound to one boot: the 4.9 boot id is
# read before and after both and must be the same (a boot id is never reused, so nothing rebooted in
# between and both reads, and the return evidence on that id, are of one boot). A different or
# unreadable id: the pair is read once more; then it stays unbound (not verified).
# PT_PAIR = bound | unbound; PT_PAIR_BOOT (bound: the boot id); PT_PAIR_REC = 1 (RECOVERY verified in
# a bound pair) | 0; PT_PAIR_BOOTV = ok | bad | unreadable | unbound. 0 only when bound.
pt_final_pair() {
	local try b1
	PT_PAIR=unbound; PT_PAIR_BOOT=
	for try in 1 2; do
		PT_PAIR_REC=0; PT_PAIR_BOOTV=unreadable; b1=
		if rtj_q 20 shell uname -r && [[ $RTJ_Q == 4.9.* ]] && rtj_bootv; then
			b1=$RTJ_BOOT
			rtj_final "$b1" && PT_PAIR_REC=1
			if pt_bootpin "$b1"; then PT_PAIR_BOOTV=ok; elif [ "$PT_BOOTV" != unreadable ]; then PT_PAIR_BOOTV=bad; fi
			if rtj_bootv && [ "$RTJ_BOOT" = "$b1" ]; then PT_PAIR=bound; PT_PAIR_BOOT=$b1; return 0; fi
			log "panic: the final RECOVERY/BOOT pair is not on one boot (boot id $b1 before, ${RTJ_BOOT:-unreadable} after)$([ "$try" = 1 ] && echo ': reading it again once')"
		else
			log "panic: the final RECOVERY/BOOT pair: the phone is not on its 4.9 system with a readable boot id$([ "$try" = 1 ] && echo ': trying again once')"
		fi
	done
	PT_PAIR_REC=0; PT_PAIR_BOOTV=unbound
	PT_WHY="the final RECOVERY verification and BOOT pin could not be bound to one boot"
	return 1
}
# (fix1, finding 10) pt_xcheck <device path> <local file>: the file saved from the phone is whole:
# not empty, and its sha256 equals the phone's own sha256sum of the same path (read again)
pt_xcheck() {
	local h
	[ -s "$2" ] || return 1
	rtj_q 60 shell "su -c 'sha256sum $1'" || return 1
	[[ ${RTJ_Q//$'\r'/} =~ ^([0-9a-f]{64})\ \ (.*)$ ]] && [ "${BASH_REMATCH[2]}" = "$1" ] || return 1
	h=$(sha256sum < "$2" | cut -c1-64)
	[ "$h" = "${BASH_REMATCH[1]}" ]
}

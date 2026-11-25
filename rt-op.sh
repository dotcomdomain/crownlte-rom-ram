#!/system/bin/sh
# rt-op.sh (round 18c): the ONE device-side authority over RECOVERY writes and reboot requests on
# the 4.9 phone (as root). The PC (rt-journal.sh) never writes the journal or RECOVERY and never
# sends a reboot itself; it calls this script, which is pushed to /data/local/tmp/rt-op.sh and
# checked by hash. POSIX sh (mksh R59), toybox 0.8.12.
#
# Subcommands (all but exec print @rtj-end last when they ran to completion):
#   state <boot> [<id>]          read only: validate the journal, print its state (and <id>'s)
#   init <id>                    create the journal and its marker (refused if either exists)
#   dispatch <id> <op> <boot>    journal "<id> dispatched <op> <boot>" BEFORE the launch
#   abandon <id> <boot> [reviewed]  close a started op whose worker is gone (same boot), or, with
#                                "reviewed", a write started on an earlier boot
#   withdraw <id> <boot>         close a dispatch of this boot that never started (its worker was
#                                refused): it can never run
#   confirm <boot>               close every requested reboot of an EARLIER boot (a new boot)
#   verify <boot> <sha256> [<id>]  the fenced verification (see below)
#   bootsha <boot>               (panic fix1) BOOT's sha256, without the lock (see below); read only
#   exec <op> <id> <boot> [<src> <sha256>]   run one dispatched op (started detached:
#        su -c 'setsid sh /data/local/tmp/rt-op.sh exec ... </dev/null >/dev/null 2>&1 &')
#   exec reboot-recovery <id> <boot> [<recovery_sha256> <daily_boot_sha256>]   (panic r8 A3.4
#        item 2) with both digests: the slot check and the E7 boundary marker before "start"
# <op>: flash | restore (RECOVERY from <src>, which must have <sha256>; a restore only from the
# pinned original ORIG) | reboot-recovery | reboot-system. <id>: a nonce from the PC, never reused.
#
# (R18) THE LOCK is a kernel lock: every participant (workers, admin calls, init, verify, state)
# runs its body with fd 9 opened on the lock file LF by a redirection on the call (mksh opens the
# fds of "exec 9>>" close-on-exec, so toybox flock would not see them) and takes "flock -x -n 9",
# tried once a second for TAKEWAIT seconds. Children inherit fd 9, so the lock lasts until the
# shell AND its dd, sync or reboot command are gone; the kernel releases it with the last fd.
# Nothing is reclaimed, unlocked or removed by hand. A lock file that is not a regular file is
# refused. Every journal append happens under the lock (one writer); a worker that is refused
# (busy, not dispatched...) and the reboot command's exit status go to the non-authoritative log
# DIAG, which no decision on the device reads.
#
# The journal J (marker M), one line per event, appended, synced and read back as the exact last
# line, under the lock. A lone journal or a lone marker is damaged; neither is "uninitialized".
# The validator first copies the journal (checked cat) and refuses anything that is not
# byte-exact text: a NUL byte, a last byte that is not a newline, a line count that the parser
# does not reach. The strict grammar (anything else is "damaged": everything is fenced):
#   <id> init <boot>                                  first line only; <id> unique like all ids
#   <id> dispatched <op> <boot>                       a new id; boots only move forward
#   <id> start <op> <pid> <boot> <sha256|-> <cancels> after "dispatched", same op, on its boot,
#        which is the latest; pid > 0; flash/restore carry their intended digest (restore: ORIG),
#        reboots "-"; it must satisfy the admission rules below at that point, and a restore's
#        <cancels> ("-" or "a,b,...") is exactly the older open dispatches of its boot
#   <id> done <op> <sha256>                           flash/restore after start, its digest, its boot
#   <id> unresolved <op> <reason>                     flash/restore after start, its boot: the write
#        ended without proof (dd, sync or read-back failed): the slot content is unknown
#   <id> failed <op> <reason>                         after dispatched only: nothing was written
#   <id> withdrawn <op> <boot>                        after dispatched, on its boot: never runs
#   <id> abandoned <op> <boot>                        after start: its worker is gone; for a write
#        the slot content is unknown (unresolved)
#   <id> requested <op> <boot>                        reboot op after start, its boot
#   <id> confirmed <op> <boot>                        after requested, on a DIFFERENT (newer) boot
#   <id> verified <sha256> <boot>                     a new id; ORIG read back under the lock while
#        the slot was unresolved and nothing was open: it resolves the slot
# (R18) Write intent is unresolved until proven: once a write has started, any end but "done"
# leaves the slot "unresolved" until a later "done restore" or "verified".
#
# Admission (exec, under the lock, against the boot read AFTER taking it): the journal is valid;
# <id> is dispatched for this op and this boot and has not started; no newer dispatch of this
# boot (superseded); no started op open (open-op); a request of an earlier boot is confirmed
# (unconfirmed-reboot); a request of this boot admits only reboot-system (reboot-pending); older
# dispatches of this boot are cancelled by a restore (in its start line), left by reboot-system,
# refused otherwise (conflict); an unresolved slot refuses flash and reboot-recovery.
# Writes: the source is copied into the root-only PRIV/<id>/, that copy is hashed against
# <sha256> (a restore: ORIG only), all BEFORE "start"; then dd conv=fsync, sync, read-back,
# every status checked; "done" only when the read-back matches.
# Reboots: "start", "requested", then the reboot command from here; the lock is held while the
# phone shuts down (HOLD s). Once the command has started the reboot may happen whatever its exit
# status: only a confirmed different boot closes the request.
#
# verify <boot> <sha256> [<id>]: under the lock; refused unless the journal is valid and nothing is
# dispatched or open. RECOVERY is read and compared ("recovery <sha256>", "ok" or "mismatch");
# "gen <lines> <last line>" is the journal's generation. On an unresolved slot only ORIG can be
# verified, and only with an <id>: then "<id> verified ORIG <boot>" is journaled (it resolves it).
# (panic fix1, A3.4 item 3) bootsha <boot>: on that boot, BOOT is read in full with O_DIRECT after
# its cache is dropped and reported ("boot <sha256>", or "boot unreadable" and exit 3); never
# compared here: run-trial.sh in panic mode pins it in its own call, apart from every RECOVERY
# verification. It takes NO lock and writes nothing: no op writes BOOT, and a BOOT read that hangs
# must never hold the lock a RECOVERY restore needs (fix1, finding 5). verify does not read BOOT.
D=/data/local/tmp
J=/data/local/tmp/rt-journal2
M=/data/local/tmp/rt-journal2.init
T=/dev/block/by-name/RECOVERY
TB=/dev/block/by-name/BOOT
KMSG=/dev/kmsg
BF=/proc/sys/kernel/random/boot_id
PRIV=/data/local/tmp/rt-priv
RB=reboot
HOLD=120
TAKEWAIT=10
BOOTWAIT=60	# (panic fix2) the BOOT read of exec reboot-recovery, at most (57 MB: about a second)
LF=/data/local/tmp/rt-lock
DIAG=/data/local/tmp/rt-diag.log
ORIG=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
SNAP=$D/rt-snap.$$
JREC=$D/rt-rec.$$
trap 'rm -f "$SNAP" "$SNAP.z" "$SNAP.l" "$SNAP.n" "$SNAP.k" "$SNAP.b" "$JREC" "$JREC.b"' EXIT
# (R18b D8) a pipeline fails when any of its commands fails (mksh, bash); every status that a
# decision needs is also taken from single commands, not from pipelines
set -o pipefail 2>/dev/null
# (R18b) DURABILITY. /data is f2fs with fsync_mode=nobarrier and the UFS write cache is write-back.
# Each journal append is flushed per file (toybox fsync: f2fs writes the file and reports an error)
# and then globally (sync: the f2fs checkpoint goes with a cache flush, REQ_PREFLUSH|REQ_FUA), and
# is read back as the journal's exact last bytes, newline included.
# The dispatched and start records are read back before the slot write.
# The slot is written with dd conv=fsync (blkdev_fsync flushes the device cache), then its page
# cache is dropped (blockdev --flushbufs) before read-back from the device.
# A write dispatch of an earlier boot without an end, once a newer boot
# is known, leaves the slot unresolved (a lost "start" after a power cut cannot hide a write).
# (R18c B3, R18d D-S3) THE LIMIT: sync(2) reports no error. On f2fs with fsync_mode=nobarrier,
# nothing is proven durable. The checked per-file call is used where one exists (toybox
# fsync for the journal; dd conv=fsync for the slot; toybox 0.8.12's sync takes no file, and the 4.9
# kernel's syncfs reports no writeback error); correctness does not rest on them: after a power cut,
# boot replay treats a surviving dispatch of an earlier boot as "unresolved", and the PC's final
# fenced verification of the slot's hash is the authority.
# (R18c S1) Every read-back of the slot (the write's own, and verify's) reads it with O_DIRECT
# (toybox dd iflag=direct; read-only check on the phone on 2026-11-21: RECOVERY, sda11, 68149248
# bytes, 4096-byte sectors, the same hash as a cached read), so pages pinned in the cache that
# BLKFLSBUF could not drop are never hashed; the cache is still dropped first.
# (R18b D4) THE LOCK FILE'S IDENTITY: init records the lock file's device:inode in the marker
# ("lock <dev>:<ino>"), and every lock taken is checked against it (fd 9, the path and the record
# must agree). A lock file renamed, replaced or removed is refused by everyone ("lock-replaced"):
# two holders on two inodes cannot happen silently. The lock file is never removed.
# (R18c S2) /data is the block device sda25, device 259:9 ("blkext": numbers handed out at boot, in probe
# order; read-only check on 2026-11-21), so its st_dev may change across boots or kernels: the
# record is compared by its inode only, and the live check (fd 9's device:inode equals the path's)
# keeps the device. (An inode reused by a new lock file after the old one was deleted would pass;
# the lock file is never deleted.)
# (R18c B1) init takes the lock, checks that fd 9 is the file at LF, creates the journal and then
# the marker exclusively (noclobber: O_EXCL; it never replaces a file another init created), and
# checks the lock's identity again before its "ok".
# (panic r8 A3.4 item 2, A10.1) THE SLOT CHECK AND THE E7 BOUNDARY. exec reboot-recovery with two
# digests, before "start": both slots are read in full with O_DIRECT after their caches are dropped
# (RECOVERY as slothash, BOOT the same way), both before either is compared; a read failure or a
# mismatch journals "<id> failed reboot-recovery slot-check" and nothing is requested. (panic fix2,
# finding 1) BOOT is read FIRST, before the lock is taken, by a child that does not hold the lock's
# fd 9, and waited for at most BOOTWAIT s (bootread): a BOOT read that hangs can never hold the lock
# that the PC's automatic RECOVERY restore needs; the worker then takes the lock and journals the
# slot-check failure as for any unreadable BOOT ("boot=timeout" in the diagnostics). No op writes
# BOOT (A3.4 trust boundary), so the lock never fenced BOOT; RECOVERY is still read under the lock,
# after admission and the restart-command check. Then "<5>rt-boundary <id>" is
# written to /dev/kmsg and dmesg must hold exactly one line ending in "rt-boundary <id>" (4.9
# returns the full count even when it drops a rate-limited write); otherwise "<id> failed
# reboot-recovery boundary". The digests read go to the diagnostics log only. Without digests the
# op is today's reboot-recovery (no slot check, no marker).
# (R18c B2) A reboot op is refused before "start" unless its restart command is present and
# executable. After "requested", "launched" reports an unconfirmed launch. Exit 126/127 seen in
# the short watch means launch failed or helper exited 126/127. Only a new boot proves a reboot.
is_boot() { case "$1" in ????????-????-????-????-????????????) case "$1" in *[!0-9a-f-]*) return 1 ;; esac; return 0 ;; esac; return 1; }
is_id() { case "$1" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac; [ "${#1}" -le 64 ]; }
is_sha() { [ "${#1}" = 64 ] || return 1; case "$1" in *[!0-9a-f]*) return 1 ;; esac; }
is_pid() { case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 10 ]; }
is_tok() { case "$1" in ''|*[!a-z0-9-]*) return 1 ;; esac; }
is_op() { case "$1" in flash|restore|reboot-recovery|reboot-system) return 0 ;; esac; return 1; }
curboot() { CB=$(cat "$BF" 2>/dev/null) || return 1; is_boot "$CB"; }
end() { echo @rtj-end; exit "${1:-0}"; }
# hashof <file>: HO = its sha256, from sha256sum's own status and an exact 64-hex answer
hashof() { HO=; ho=$(sha256sum "$1" 2>/dev/null) || return 1; HO=${ho%% *}; is_sha "$HO"; }
# slothash: HO = the slot's sha256 read with O_DIRECT (R18c S1), from both commands' status
# (pipefail) and an exact 64-hex answer
slothash() { HO=; ho=$(dd if="$T" iflag=direct bs=1048576 2>/dev/null | sha256sum 2>/dev/null) || return 1; HO=${ho%% *}; is_sha "$HO"; }
# bootslothash: HO = BOOT's sha256, read as slothash reads RECOVERY (panic r8 A3.4 item 2)
bootslothash() { HO=; ho=$(dd if="$TB" iflag=direct bs=1048576 2>/dev/null | sha256sum 2>/dev/null) || return 1; HO=${ho%% *}; is_sha "$HO"; }
# (panic fix2, finding 1) bootread: HB = BOOT's sha256 (bootslothash after its cache is dropped),
# read by a child with fd 9 (the lock) closed, waited for at most BOOTWAIT s; else HB empty and
# HBWHY = timeout | unreadable. A hung child is signalled and left behind: it holds no lock.
bootread() {
	HB=; HBWHY=unreadable; rm -f "$SNAP.b"
	( trap - EXIT; blockdev --flushbufs "$TB" 2>/dev/null && bootslothash && printf '%s\n' "$HO" > "$SNAP.b" ) 9>&- < /dev/null > /dev/null 2>&1 &
	bp=$!; bi=0
	while kill -0 "$bp" 2>/dev/null; do
		[ "$bi" -ge $((BOOTWAIT * 2)) ] && { kill "$bp" 2>/dev/null; HBWHY=timeout; return 1; }
		sleep 0.5; bi=$((bi + 1))
	done
	wait "$bp" || return 1
	IFS= read -r HB < "$SNAP.b" 2>/dev/null && is_sha "$HB" || { HB=; return 1; }
}
# diag <line>: the non-authoritative log (refused workers, the reboot command's status)
diag() { printf '%s\n' "$*" >> "$DIAG" 2>/dev/null; return 0; }
# the lock file must be a regular file (or not exist yet): never a directory or a symlink
lockfile_ok() { [ ! -L "$LF" ] && { [ ! -e "$LF" ] || [ -f "$LF" ]; }; }
# marker_id: parse the exact init record into mid. The length check includes the one final newline.
marker_id() {
	IFS= read -r mark_line < "$M" 2>/dev/null || return 1
	case "$mark_line" in 'lock '*:*) ;; *) return 1 ;; esac
	mid=${mark_line#lock }; mark_dev=${mid%%:*}; mark_ino=${mid#*:}
	case "$mark_dev" in ''|*[!0-9]*) return 1 ;; esac
	case "$mark_ino" in ''|*[!0-9]*) return 1 ;; esac
	[ "$(wc -c < "$M" 2>/dev/null)" -eq "$((${#mark_line} + 1))" ] 2>/dev/null
}
# lockid_ok: fd 9 is the lock file at LF (a regular file), and, once the journal exists, the very
# file its marker records (R18b D4)
lockid_ok() {
	fdid=$(stat -L -c '%d:%i' /proc/self/fd/9 2>/dev/null) && [ -n "$fdid" ] || return 1
	lockfile_ok || return 1
	paid=$(stat -c '%d:%i' "$LF" 2>/dev/null) && [ "$fdid" = "$paid" ] || return 1
	if [ -e "$M" ] || [ -L "$M" ]; then
		[ -f "$M" ] && [ ! -L "$M" ] || return 1
		marker_id && [ "$mark_ino" = "${fdid##*:}" ] || return 1	# (R18c S2) the inode; the device may move
	fi
	return 0
}
# lock [<seconds>]: the exclusive kernel lock on fd 9 (opened by the caller's redirection), tried
# once a second; then its identity (lockid_ok). LKWHY: busy | lock-replaced
lock() {
	lk_=0; LKWHY=busy
	while ! flock -x -n 9 2>/dev/null; do lk_=$((lk_ + 1)); [ "$lk_" -gt "${1:-$TAKEWAIT}" ] && return 1; sleep 1; done
	lockid_ok || { LKWHY=lock-replaced; return 1; }
}
# jput <line>: append, flush (fsync of the journal, then sync), and read the record back as the
# journal's exact last bytes, newline included (R18b D1, D2); under the lock
jput() {
	printf '%s\n' "$1" > "$JREC" || return 1
	cat "$JREC" >> "$J" || return 1
	fsync "$J" || return 1
	sync || return 1
	jn=$(wc -c < "$JREC") || return 1
	tail -c "$((jn))" "$J" > "$JREC.b" || return 1
	cmp -s "$JREC" "$JREC.b"
}

# ---- the validator --------------------------------------------------------------------------
# snapshot: SNAP = a checked, byte-exact copy of the journal; NL its line count
snapshot() {
	rm -f "$SNAP"
	cat "$J" > "$SNAP" 2>/dev/null || { JERR="the journal could not be read"; return 1; }
	[ -s "$SNAP" ] || { JERR="the journal is empty"; return 1; }
	tr -d '\000' < "$SNAP" > "$SNAP.z" || { JERR="the journal could not be checked"; return 1; }
	cmp -s "$SNAP.z" "$SNAP" || { JERR="the journal holds a NUL byte"; return 1; }
	tail -c 1 "$SNAP" > "$SNAP.l" && printf '\n' > "$SNAP.n" || { JERR="the journal could not be checked"; return 1; }
	cmp -s "$SNAP.l" "$SNAP.n" || { JERR="the journal's last byte is not a newline"; return 1; }
	NL=$(wc -l < "$SNAP") || { JERR="the journal could not be counted"; return 1; }
	NL=$((NL + 0))
}
# fwd <boot>: boots only move forward (the latest one, or a new one)
fwd() { [ "$1" = "$LB" ] && return 0; case "$BOOTS" in *" $1 "*) return 1 ;; esac; BOOTS="$BOOTS$1 "; LB=$1; bootmoved "$1"; }
# bootmoved <boot>: (R18b D1) every write dispatch of another boot that never ended is closed as
# unresolved ("boot-changed"): after a power cut its "start" may be lost while the slot changed
bootmoved() {
	for x in $IDS; do
		eval "xs=\$S_$x; xo=\$O_$x; xb=\$B_$x"
		[ "$xs" = D ] && [ "$xb" != "$1" ] || continue
		case "$xo" in flash|restore) eval "S_$x=U; V_$x=unresolved; X_$x=boot-changed"; UNRES=1; UNRESBY=$x ;; esac
	done
}
# admit <id> <op> <boot>: AREASON = why <id> may not start on <boot> now ("" = admitted);
# ACANCEL = the older open dispatches of <boot> (a restore cancels them)
admit() {
	a_id=$1; a_op=$2; a_b=$3; AREASON=; ACANCEL=; aseen=0
	for x in $IDS; do
		[ "$x" = "$a_id" ] && { aseen=1; continue; }
		eval "xs=\${S_$x:-}; xb=\${B_$x:-}"
		case "$xs" in
		D) [ "$xb" = "$a_b" ] || continue
		   [ "$aseen" = 1 ] && { AREASON=superseded; return 0; }
		   ACANCEL="$ACANCEL $x" ;;
		S) AREASON=open-op; return 0 ;;
		Q) [ "$xb" = "$a_b" ] || { AREASON=unconfirmed-reboot; return 0; }
		   [ "$a_op" = reboot-system ] || { AREASON=reboot-pending; return 0; } ;;
		esac
	done
	if [ -n "$ACANCEL" ]; then case "$a_op" in restore) ;; reboot-system) ACANCEL= ;; *) AREASON=conflict; return 0 ;; esac; fi
	[ "$UNRES" = 1 ] && case "$a_op" in flash|reboot-recovery) AREASON=unresolved ;; esac
	return 0
}
# jscan <current boot>: JOK=1 valid (JERR otherwise); per id S_ D|S|Q|X|U, O_ op, B_ boot, P_ pid,
# H_ intended digest, V_ closing verb, X_ its detail; IDS in dispatch order; UNRES (the slot);
# JSTATE and JITEMS relative to <boot> and LOCKED (1: we hold the lock, a started op is dead)
jscan() {
	cb=$1; JOK=0; JERR=; JSTATE=damaged; JITEMS=; JGEN=
	for id in $ALLIDS; do unset "S_$id" "O_$id" "B_$id" "P_$id" "H_$id" "V_$id" "X_$id"; done
	ALLIDS=; IDS=; BOOTS=; LB=; UNRES=0; UNRESBY=; n=0; jl=
	if [ -L "$J" ] || [ -L "$M" ]; then JERR="the journal or its marker is a symlink"; return 1; fi
	if [ ! -e "$J" ]; then
		if [ -e "$M" ]; then JERR="the journal is missing although it was initialized"; else JERR="the journal is not initialized"; JSTATE=uninitialized; fi
		return 1
	fi
	[ -e "$M" ] || { JERR="the journal has no init marker"; return 1; }
	[ -f "$M" ] && [ ! -L "$M" ] || { JERR="the init marker is not a regular file"; return 1; }
	marker_id || { JERR="the init marker does not record the lock file"; return 1; }
	[ -f "$J" ] || { JERR="the journal is not a regular file"; return 1; }
	snapshot || return 1
	bad=
	while IFS= read -r line; do
		n=$((n + 1)); jl=$line
		set -f; set -- $line; set +f
		[ "$#" -ge 3 ] && [ "$*" = "$line" ] || { bad="line $n: malformed"; break; }
		id=$1; v=$2
		is_id "$id" || { bad="line $n: bad id"; break; }
		if [ "$n" = 1 ]; then
			[ "$v" = init ] && [ "$#" = 3 ] && is_boot "$3" || { bad="line 1: not an init line"; break; }
			eval "S_$id=I"; ALLIDS=" $id"; BOOTS=" $3 "; LB=$3; continue
		fi
		eval "st=\${S_$id:-}; o0=\${O_$id:-}; b0=\${B_$id:-}; h0=\${H_$id:-}"
		case "$v" in
		dispatched) [ "$#" = 4 ] && is_op "$3" && is_boot "$4" && [ -z "$st" ] || { bad="line $n: bad dispatch"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }
			eval "S_$id=D; O_$id=$3; B_$id=$4"; IDS="$IDS $id"; ALLIDS="$ALLIDS $id" ;;
		start) [ "$#" = 7 ] && [ "$st" = D ] && [ "$3" = "$o0" ] && is_pid "$4" && [ "$5" = "$b0" ] && [ "$5" = "$LB" ] || { bad="line $n: bad start"; break; }
			case "$o0" in
			flash) is_sha "$6" && [ "$7" = - ] || { bad="line $n: bad start of a write"; break; } ;;
			restore) [ "$6" = "$ORIG" ] || { bad="line $n: a restore not from the original"; break; } ;;
			*) [ "$6" = - ] && [ "$7" = - ] || { bad="line $n: bad start of a reboot"; break; } ;;
			esac
			admit "$id" "$o0" "$LB"
			[ -z "$AREASON" ] || { bad="line $n: a start the rules refuse ($AREASON)"; break; }
			wcx=-; [ -n "$ACANCEL" ] && wcx=$(echo $ACANCEL | tr ' ' ',')
			[ "$7" = "$wcx" ] || { bad="line $n: cancellations differ from the older open dispatches"; break; }
			if [ "$wcx" != - ]; then for x in $ACANCEL; do eval "S_$x=X; V_$x=cancelled; X_$x=$id"; done; fi
			eval "S_$id=S; P_$id=$4; H_$id=$6" ;;
		done) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && [ "$4" = "$h0" ] && [ "$b0" = "$LB" ] || { bad="line $n: bad done"; break; }
			case "$o0" in flash|restore) ;; *) bad="line $n: done of a reboot"; break ;; esac
			eval "S_$id=X; V_$id=done; X_$id=$4"
			[ "$o0" = restore ] && { UNRES=0; UNRESBY=; } ;;
		unresolved) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && is_tok "$4" && [ "$b0" = "$LB" ] || { bad="line $n: bad unresolved"; break; }
			case "$o0" in flash|restore) ;; *) bad="line $n: unresolved of a reboot"; break ;; esac
			eval "S_$id=U; V_$id=unresolved; X_$id=$4"; UNRES=1; UNRESBY=$id ;;
		failed) [ "$#" = 4 ] && [ "$st" = D ] && [ "$3" = "$o0" ] && is_tok "$4" || { bad="line $n: bad failed"; break; }
			[ "$b0" = "$LB" ] || [ "$4" = stale-boot ] || { bad="line $n: a dispatch of an earlier boot failed for another reason than stale-boot"; break; }
			eval "S_$id=X; V_$id=failed; X_$id=$4" ;;
		withdrawn) [ "$#" = 4 ] && [ "$st" = D ] && [ "$3" = "$o0" ] && [ "$4" = "$b0" ] && [ "$4" = "$LB" ] || { bad="line $n: bad withdrawal"; break; }
			eval "S_$id=X; V_$id=withdrawn; X_$id=$4" ;;
		abandoned) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && is_boot "$4" || { bad="line $n: bad abandon"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }
			case "$o0" in
			flash|restore) eval "S_$id=U; V_$id=abandoned; X_$id=$4"; UNRES=1; UNRESBY=$id ;;
			*) eval "S_$id=X; V_$id=abandoned; X_$id=$4" ;;
			esac ;;
		requested) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && [ "$4" = "$b0" ] && [ "$4" = "$LB" ] || { bad="line $n: bad request"; break; }
			case "$o0" in reboot-*) ;; *) bad="line $n: request of a write"; break ;; esac
			eval "S_$id=Q" ;;
		confirmed) [ "$#" = 4 ] && [ "$st" = Q ] && [ "$3" = "$o0" ] && is_boot "$4" && [ "$4" != "$b0" ] || { bad="line $n: bad confirm"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }
			eval "S_$id=X; V_$id=confirmed; X_$id=$4" ;;
		verified) [ "$#" = 4 ] && [ -z "$st" ] && [ "$3" = "$ORIG" ] && is_boot "$4" || { bad="line $n: bad verified"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }	# first: a newer boot may leave the slot unresolved (R18b D1)
			[ "$UNRES" = 1 ] || { bad="line $n: verified while the slot was not unresolved"; break; }
			for x in $IDS; do eval "xs=\$S_$x; xb=\$B_$x"; case "$xs" in S|Q) bad="line $n: verified beside an open op"; break ;; D) [ "$xb" = "$4" ] && { bad="line $n: verified beside a dispatch"; break; } ;; esac; done
			[ -z "$bad" ] || break
			eval "S_$id=X; V_$id=verified; X_$id=$4"; ALLIDS="$ALLIDS $id"; UNRES=0; UNRESBY= ;;
		*) bad="line $n: unknown verb"; break ;;
		esac
	done < "$SNAP"
	[ -z "$bad" ] || { JERR=$bad; return 1; }
	[ "$n" = "$NL" ] || { JERR="the journal was not read to its end ($n of $NL lines)"; return 1; }
	case "$BOOTS" in *" $cb "*) [ "$cb" = "$LB" ] || { JERR="the current boot appears before a later boot"; return 1; } ;; *) bootmoved "$cb" ;; esac
	JOK=1; JGEN="$n $jl"
	ju=; jr=; jd=; jp=; jh=; jq=
	for id in $IDS; do
		eval "st=\$S_$id; o=\$O_$id; b=\$B_$id; p=\${P_$id:-}"
		case "$st" in
		D) [ "$b" = "$cb" ] && { jq=1; JITEMS="$JITEMS$id $o dispatched $b -
"; } ;;
		S) if [ "$b" != "$cb" ]; then
				case "$o" in flash|restore) ju=1; JITEMS="$JITEMS$id $o unfinished $b $p
" ;; *) jd=1; JITEMS="$JITEMS$id $o dead $b $p
" ;; esac
			elif [ "$LOCKED" = 1 ]; then jd=1; JITEMS="$JITEMS$id $o dead $b $p
"
			else jr=1; JITEMS="$JITEMS$id $o running $b $p
"; fi ;;
		Q) if [ "$b" = "$cb" ]; then jp=1; JITEMS="$JITEMS$id $o reboot-pending $b -
"; else jh=1; JITEMS="$JITEMS$id $o reboot-happened $b -
"; fi ;;
		esac
	done
	if [ -n "$ju" ]; then JSTATE=unfinished; elif [ -n "$jr" ]; then JSTATE=running; elif [ -n "$jd" ]; then JSTATE=dead
	elif [ -n "$jp" ]; then JSTATE=reboot-pending; elif [ -n "$jh" ]; then JSTATE=reboot-happened
	elif [ -n "$jq" ]; then JSTATE=dispatched; elif [ "$UNRES" = 1 ]; then JSTATE=unresolved; else JSTATE=clear; fi
	return 0
}
# idstate <id>: one line about <id>, with the diagnostics of its refused workers (non-authoritative)
idstate() {
	eval "st=\${S_$1:-}; v=\${V_$1:-}; x=\${X_$1:-}"
	case "$st" in
	'') s=none ;; I) s=init ;; D) s=dispatched ;; S) s=started ;; Q) s=requested ;; X|U) s="$v $x" ;;
	esac
	r=0; rx=; is=
	if [ -f "$DIAG" ]; then
		r=$(grep -c "^$1 rejected " "$DIAG" 2>/dev/null); rx=$(grep "^$1 rejected " "$DIAG" 2>/dev/null | tail -n 1 | cut -d' ' -f5)
		grep -q "^$1 launched " "$DIAG" 2>/dev/null && is=1
	fi
	echo "id $1 $s rejected=${r:-0}${rx:+ last=$rx}${is:+ launched}"
}
LOCKED=0; ALLIDS=; NONCE=

# ---- the subcommands (each body runs with fd 9 on the lock file) ----------------------------
c_state() {
	# a short wait for the lock; while an op holds it (a write, a reboot's hold) the journal is
	# read without it (a line being appended is waited for), and a started op of this boot counts
	# as running
	if lock 2; then LOCKED=1; else LOCKED=0; fi
	curboot || { echo "boot unreadable"; end 0; }
	echo "boot $CB"; if [ "$LOCKED" = 1 ]; then echo "lock free"; elif [ "${LKWHY:-}" = lock-replaced ]; then echo "lock replaced"; else echo "lock held"; fi
	k=0; while :; do
		jscan "$CB" && break
		[ "$LOCKED" = 0 ] && [ "$k" -lt 3 ] && case "$JERR" in *"last byte"*|*NUL*|*"not read to its end"*) k=$((k + 1)); sleep 1; continue ;; esac
		break
	done
	if [ "$JOK" = 1 ]; then echo "state $JSTATE"; printf '%s' "$JITEMS" | while read -r a; do echo "item $a"; done
		[ "$UNRES" = 1 ] && echo "slot unresolved ${UNRESBY:--}"
	else echo "state $JSTATE"; echo "error $JERR"; fi
	[ -n "${SID:-}" ] && [ "$JOK" = 1 ] && idstate "$SID"
	end 0
}
c_init() {
	lock || { [ "$LKWHY" = lock-replaced ] && { echo "refused: the lock file is not a regular file it can identify"; end 3; }; echo busy; end 75; }
	curboot || { echo "boot unreadable"; end 3; }
	# (R18 S81) checked under the lock: a delayed init can never replace a journal
	if [ -e "$J" ] || [ -L "$J" ] || [ -e "$M" ] || [ -L "$M" ] || [ -e "$J.tmp" ] || [ -L "$J.tmp" ]; then echo "refused: the journal or its marker exists"; end 3; fi
	fdid=$(stat -L -c '%d:%i' /proc/self/fd/9 2>/dev/null) && [ -n "$fdid" ] || { echo "init failed: the lock file's identity is unreadable"; end 4; }
	# (R18c B1) fd 9 is still the file at LF (it was not replaced since the lock was taken), and the
	# journal and the marker are created exclusively: an init that lost a race refuses, never replaces
	lockid_ok || { echo "refused: the lock file was replaced while init held it (run it again)"; end 3; }
	# An exclusive open can succeed even when writing to the new file fails.
	( set -C; { printf '%s\n' "$NONCE init $CB" >&8 || exit 4; } 8>"$J" ) 2>/dev/null
	rc=$?
	if [ "$rc" = 4 ]; then
		echo "init failed: the journal could not be written (a lone journal: manual repair)"; end 4
	elif [ "$rc" != 0 ]; then
		if [ -e "$J" ] || [ -L "$J" ]; then echo "refused: the journal appeared meanwhile (another init)"; end 3; fi
		echo "init failed: the journal could not be created"; end 4
	fi
	fsync "$J" && sync || { echo "init failed: the journal could not be flushed (a lone journal: manual repair)"; end 4; }
	( set -C; printf 'lock %s\n' "$fdid" > "$M" ) 2>/dev/null || { echo "init failed: the marker appeared meanwhile (manual repair)"; end 4; }
	fsync "$M" && sync && [ "$(cat "$J")" = "$NONCE init $CB" ] || { echo "init failed"; end 4; }
	lockid_ok || { echo "init failed: the lock file was replaced during init (manual repair: run sheet)"; end 4; }
	echo ok; end 0
}
# the admin calls: lock, boot read after it (S91), a valid journal
admin_start() {
	lock || { [ "$LKWHY" = lock-replaced ] && { echo "refused: the lock file is not the one the journal was initialized with (manual repair: run sheet)"; end 3; }; echo busy; end 75; }
	curboot || { echo "boot unreadable"; end 3; }
	[ "$CB" = "$ab" ] || { echo "refused: boot $CB is not $ab"; end 3; }
	LOCKED=1; jscan "$CB" || { echo "state $JSTATE"; echo "refused: $JERR"; end 3; }
}
c_dispatch() {
	admin_start
	eval "st=\${S_$NONCE:-}"
	[ -z "$st" ] || { echo "refused: id $NONCE exists"; end 3; }
	jput "$NONCE dispatched $op $CB" || { echo "journal write failed"; end 4; }
	echo ok; end 0
}
c_abandon() {
	admin_start
	eval "st=\${S_$NONCE:-}; o=\${O_$NONCE:-}; b=\${B_$NONCE:-}"
	[ "$st" = S ] || { echo "refused: $NONCE is not a started op"; end 3; }
	# on this boot its worker is gone: we hold the lock, which it (and its dd) would still hold
	if [ "$b" != "$CB" ]; then case "$o" in flash|restore) [ "$rv" = reviewed ] || { echo "refused: an unfinished write of another boot needs review"; end 3; } ;; esac; fi
	jput "$NONCE abandoned $o $CB" || { echo "journal write failed"; end 4; }
	echo ok; end 0
}
c_withdraw() {
	admin_start
	eval "st=\${S_$NONCE:-}; o=\${O_$NONCE:-}; b=\${B_$NONCE:-}"
	[ "$st" = D ] && [ "$b" = "$CB" ] || { echo "refused: $NONCE is not a dispatch of this boot that has not started"; end 3; }
	jput "$NONCE withdrawn $o $CB" || { echo "journal write failed"; end 4; }
	echo ok; end 0
}
c_confirm() {
	admin_start
	for id in $IDS; do
		eval "st=\$S_$id; o=\$O_$id; b=\$B_$id"
		[ "$st" = Q ] && [ "$b" != "$CB" ] && { jput "$id confirmed $o $CB" || { echo "journal write failed"; end 4; }; echo "confirmed $id"; }
	done
	echo ok; end 0
}
c_verify() {
	admin_start
	echo "state $JSTATE"
	case "$JSTATE" in clear|unresolved) ;; *)
		printf '%s' "$JITEMS" | while read -r a; do echo "item $a"; done
		echo "refused: the journal is $JSTATE (something is dispatched or open)"; end 3 ;;
	esac
	if [ "$JSTATE" = unresolved ]; then
		echo "slot unresolved ${UNRESBY:--}"
		[ "$want" = "$ORIG" ] && [ -n "$NONCE" ] || { echo "refused: the slot is unresolved (only the original, with an id, resolves it)"; end 3; }
		eval "st=\${S_$NONCE:-}"; [ -z "$st" ] || { echo "refused: id $NONCE exists"; end 3; }
	fi
	# read under the lock (no write can start, run or end while it is held), from the device
	blockdev --flushbufs "$T" 2>/dev/null || { echo "refused: RECOVERY's cache could not be dropped"; end 3; }
	slothash || { echo "refused: RECOVERY could not be read"; end 3; }
	got=$HO
	if [ "$JSTATE" = unresolved ] && [ "$got" = "$ORIG" ]; then
		jput "$NONCE verified $ORIG $CB" || { echo "journal write failed"; end 4; }
		jscan "$CB" || { echo "refused: $JERR"; end 3; }
		echo "resolved $NONCE"; echo "state $JSTATE"
	fi
	echo "gen $JGEN"; echo "recovery $got"
	if [ "$JSTATE" = clear ] && [ "$got" = "$want" ]; then echo ok; end 0; fi
	echo mismatch; end 3
}
# (panic fix1) BOOT's digest for the PC's pin, on the named boot; no lock, nothing is written
c_bootsha() {
	curboot || { echo "boot unreadable"; end 3; }
	[ "$CB" = "$ab" ] || { echo "refused: boot $CB is not $ab"; end 3; }
	blockdev --flushbufs "$TB" 2>/dev/null && bootslothash || { echo "boot unreadable"; end 3; }
	echo "boot $HO"; end 0
}
c_exec() {
	# (panic fix2, finding 1) BOOT first, bounded, without the lock (bootread)
	HB=; HBWHY=; if [ "$OP" = reboot-recovery ] && [ -n "$wantr" ]; then bootread; fi
	lock || { diag "$NONCE rejected $OP $$ $LKWHY"; exit 3; }
	curboot || { diag "$NONCE rejected $OP $$ boot-unreadable"; exit 3; }
	LOCKED=1; jscan "$CB" || { diag "$NONCE rejected $OP $$ damaged"; exit 3; }	# nothing may be appended
	eval "st=\${S_$NONCE:-}; o0=\${O_$NONCE:-}; b0=\${B_$NONCE:-}"
	[ "$st" = D ] && [ "$o0" = "$OP" ] && [ "$b0" = "$ab" ] || { diag "$NONCE rejected $OP $$ not-dispatched"; exit 3; }
	fail() { jput "$NONCE failed $OP $1" || { diag "$NONCE rejected $OP $$ journal-failed"; exit 4; }; exit 3; }	# before "start": nothing was written
	[ "$ab" = "$CB" ] || fail stale-boot
	admit "$NONCE" "$OP" "$CB"
	[ -z "$AREASON" ] || fail "$AREASON"
	cancels=-; [ -n "$ACANCEL" ] && cancels=$(echo $ACANCEL | tr ' ' ',')
	case "$OP" in
	flash|restore)
		# (R18 S88, S90) the source is pinned (a restore: the original only) and checked before
		# anything is recorded: no cancellation, no start for a source that is not the one
		[ "$OP" = flash ] || [ "$want" = "$ORIG" ] || fail not-original
		PD=$PRIV/$NONCE
		pfail() { rm -rf "$PD"; fail "$1"; }
		mkdir -p "$PRIV" && chmod 700 "$PRIV" && rm -rf "$PD" && mkdir "$PD" && chmod 700 "$PD" || pfail priv-dir
		[ -f "$src" ] || pfail no-source
		cp "$src" "$PD/img" && chmod 600 "$PD/img" || pfail copy
		hashof "$PD/img" && [ "$HO" = "$want" ] || pfail source-sha
		jput "$NONCE start $OP $$ $CB $want $cancels" || { rm -rf "$PD"; exit 4; }
		# from here the slot may change: any end but "done" leaves it unresolved
		unres() { rm -rf "$PD"; jput "$NONCE unresolved $OP $1" || { diag "$NONCE rejected $OP $$ journal-failed"; exit 4; }; exit 3; }
		dd if="$PD/img" of="$T" bs=4194304 conv=fsync 2>/dev/null || unres dd
		sync || unres sync
		blockdev --flushbufs "$T" 2>/dev/null || unres flushbufs	# the read-back from the device, not the page cache
		slothash || unres readback-unreadable
		[ "$HO" = "$want" ] || unres readback
		rm -rf "$PD"
		jput "$NONCE done $OP $HO" || exit 4	# the op stays open (dead): abandoned = unresolved
		exit 0 ;;
	reboot-*)
		# (R18c B2) the restart command must be there and executable, before anything is recorded
		rbp=$(command -v "$RB" 2>/dev/null) && [ -f "$rbp" ] && [ -x "$rbp" ] || fail no-reboot-cmd
		if [ "$OP" = reboot-recovery ] && [ -n "$wantr" ]; then
			# (panic r8 A3.4 item 2) both slots read in full before either is compared; (fix2) BOOT
			# was read before the lock (bootread), RECOVERY is read now, under it
			hr=; hb=$HB
			blockdev --flushbufs "$T" 2>/dev/null && slothash && hr=$HO
			diag "$NONCE slots $OP $$ recovery=${hr:-unreadable} boot=${hb:-${HBWHY:-unreadable}}"
			[ -n "$hr" ] && [ -n "$hb" ] || fail slot-check
			[ "$hr" = "$wantr" ] && [ "$hb" = "$wantb" ] || fail slot-check
			# (A10.1) the E7 boundary marker, read back from dmesg before anything is requested
			printf '<5>rt-boundary %s\n' "$NONCE" > "$KMSG" 2>/dev/null || fail boundary
			rm -f "$SNAP.k"; dmesg > "$SNAP.k" 2>/dev/null || fail boundary
			nb=$(grep -c "rt-boundary $NONCE\$" "$SNAP.k" 2>/dev/null)
			[ "$nb" = 1 ] || fail boundary
		fi
		jput "$NONCE start $OP $$ $CB - -" || exit 4
		jput "$NONCE requested $OP $CB" || exit 4	# not requested: the command is never issued
		# from here the reboot may happen, whatever the command's exit status
		if [ "$OP" = reboot-recovery ]; then "$RB" recovery & else "$RB" & fi
		rp=$!; i=0; k=0
		# (R18d D-B1/D-S1) The 2 s watch catches a quick 126/127. "launched" after the watch
		# says only that a child was spawned: even its exec can still be pending.
		while [ "$k" -lt 4 ] && kill -0 "$rp" 2>/dev/null; do sleep 0.5; k=$((k + 1)); done
		if ! kill -0 "$rp" 2>/dev/null; then
			wait "$rp"; rc=$?
			case "$rc" in
			126|127) diag "$NONCE rejected $OP $$ reboot-cmd-exec"; i=$HOLD ;;	# launch failed or helper exited 126/127
			*) diag "$NONCE launched $OP $$"; [ "$rc" = 0 ] || diag "$NONCE rejected $OP $$ reboot-cmd"; i=$((k / 2)) ;;	# then the hold
			esac
			rp=
		else
			diag "$NONCE launched $OP $$"	# unconfirmed until a new boot
			i=$((k / 2))
		fi
		while [ -n "$rp" ] && [ "$i" -lt "$HOLD" ]; do
			if ! kill -0 "$rp" 2>/dev/null; then
				wait "$rp"; rc=$?
				[ "$rc" = 0 ] || diag "$NONCE rejected $OP $$ reboot-cmd"
				break
			fi
			sleep 1; i=$((i + 1))
		done
		while [ "$i" -lt "$HOLD" ]; do sleep 1; i=$((i + 1)); done
		exit 0 ;;
	esac
}

sub=${1:-}; shift 2>/dev/null
lockfile_ok || { echo "refused: the lock file $LF is not a regular file"; [ "$sub" = exec ] && exit 3; end 3; }
case "$sub" in
state) [ "$#" -ge 1 ] && [ "$#" -le 2 ] || exit 2; SID=; [ "$#" = 2 ] && is_id "$2" && SID=$2
	c_state 9>>"$LF" ;;
init) NONCE=${1:-}; is_id "$NONCE" || exit 2
	c_init 9>>"$LF" ;;
dispatch) NONCE=${1:-}; op=${2:-}; ab=${3:-}
	is_id "$NONCE" && is_op "$op" && is_boot "$ab" || exit 2
	c_dispatch 9>>"$LF" ;;
abandon) NONCE=${1:-}; ab=${2:-}; rv=${3:-}
	is_id "$NONCE" && is_boot "$ab" || exit 2
	c_abandon 9>>"$LF" ;;
withdraw) NONCE=${1:-}; ab=${2:-}
	is_id "$NONCE" && is_boot "$ab" || exit 2
	c_withdraw 9>>"$LF" ;;
confirm) ab=${1:-}; is_boot "$ab" || exit 2
	c_confirm 9>>"$LF" ;;
verify) ab=${1:-}; want=${2:-}; NONCE=${3:-}
	is_boot "$ab" && is_sha "$want" || exit 2
	[ -z "$NONCE" ] || is_id "$NONCE" || exit 2
	c_verify 9>>"$LF" ;;
bootsha) ab=${1:-}; [ "$#" = 1 ] && is_boot "$ab" || exit 2
	c_bootsha ;;
exec) OP=${1:-}; NONCE=${2:-}; ab=${3:-}; src=${4:-}; want=${5:-}; wantr=; wantb=
	is_op "$OP" && is_id "$NONCE" && is_boot "$ab" || exit 2
	case "$OP" in flash|restore) is_sha "$want" && [ -n "$src" ] || exit 2 ;; esac
	# (panic r8 A3.4 item 2) reboot-recovery: no digest (today's op) or both; nothing else
	if [ "$OP" = reboot-recovery ] && [ "$#" -gt 3 ]; then
		[ "$#" = 5 ] && is_sha "$4" && is_sha "$5" || exit 2
		wantr=$4; wantb=$5
	fi
	c_exec 9>>"$LF"
	exit 3 ;;	# the lock file could not be opened
*) exit 2 ;;
esac
# only reached when the redirection on the lock file failed (the body always ends with end/exit)
echo "refused: the lock file $LF could not be opened"; end 3

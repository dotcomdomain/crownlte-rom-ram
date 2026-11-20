#!/system/bin/sh
# rt-op.sh (round 17, 17b): the ONE device-side authority over RECOVERY writes and reboot requests on
# the 4.9 phone (as root). The PC (rt-journal.sh) never writes the journal or RECOVERY and never
# sends a reboot itself; it calls this script, which is pushed to /data/local/tmp/rt-op.sh and
# checked by hash.
#
# Subcommands (all print @rtj-end last when they ran to completion):
#   state <boot> [<id>]          read only: validate the journal, print its state (and <id>'s)
#   init <id>                    create the journal (explicit step; refused if it or its init
#                                marker exists)
#   dispatch <id> <op> <boot>    journal "<id> dispatched <op> <boot>" (the PC's intent, BEFORE
#                                the launch); <boot> must be the current boot
#   abandon <id> <boot> [reviewed]  close a started op whose writer is gone (same boot), or,
#                                with "reviewed", an unfinished write of an earlier boot
#   confirm <boot>               close every requested reboot of an EARLIER boot (a new boot)
#   verify <boot> <sha256>       (R17b) the fenced verification, under the same lock as every
#                                write: refused unless the journal is valid and clear (nothing
#                                dispatched or open); then RECOVERY is read and compared. Prints
#                                "state", "gen <lines> <last line>" (the journal's generation:
#                                every op appends lines, so an unchanged generation between two
#                                verifications means no op was dispatched or run in between),
#                                "recovery <sha256>" and "ok" or "mismatch". Writes no journal line.
#   exec <op> <id> <boot> [<src> <sha256>]   run one dispatched op (started detached:
#        su -c 'setsid sh /data/local/tmp/rt-op.sh exec ... </dev/null >/dev/null 2>&1 &')
# <op>: flash | restore (RECOVERY from <src>, which must have <sha256>) | reboot-recovery |
# reboot-system. <id>: a nonce the PC generates for every dispatch ([A-Za-z0-9_], never reused).
#
# Journal /data/local/tmp/rt-journal2 (marker rt-journal2.init), one line per event, appended,
# synced and read back. The strict grammar (anything else is "damaged": everything is fenced):
#   <id> init <boot>                    first line only
#   <id> dispatched <op> <boot>         a new id; its boot is the current boot
#   <id> start <op> <pid> <boot>        after "dispatched" of that id and op, same boot
#   <id> done <op> <sha256>             flash/restore after "start": written, fsynced, read back
#   <id> failed <op> <reason>           after dispatched/start: nothing (more) happens. (R17b e)
#                                       Never after "requested": the reboot may already be queued
#   <id> cancelled <op> <restore id>    a dispatched, never started op, cancelled by a started
#                                       restore: it can never run
#   <id> abandoned <op> <boot>          after start: its writer is gone (closed by the PC)
#   <id> requested <op> <boot>          reboot op after start: the reboot command is issued next
#   <id> confirmed <op> <new boot>      after requested: a DIFFERENT boot exists, so it happened
#   <id> rejected <op> <pid> <reason>   a worker that did not run (no lock, a duplicate, no
#                                       dispatch...), or (R17b e) "reboot-cmd": the reboot command
#                                       of a requested op exited non-zero or was killed:
#                                       informational, it never closes <id>
# Boots only move forward: a line may name the latest boot or a new one, never an earlier one.
#
# Admission (in exec, under the lock, against the CURRENT boot read inside the lock): the journal
# is valid; <id> is dispatched, not started, for this op and this boot; nothing is open but older
# dispatches (a restore cancels them; reboot-system leaves them to die with the boot; anything
# else refuses) or, for reboot-system only, a reboot requested on this boot; no reboot of an earlier boot is still unconfirmed.
# Writes: the source is copied into the root-only /data/local/tmp/rt-priv/<id>/, that copy is
# hashed against <sha256> and written with dd conv=fsync; RECOVERY is read back; "done" is
# written only if the read-back matches, and its append is verified (else the op stays open).
# Reboots: "requested" is journaled, then the reboot command is issued from here; the lock is
# held while the phone shuts down (at most 120 s). A requested reboot is closed only by a
# confirmed different boot. (R17b e) Once the command has started, the reboot may happen whatever
# its exit status (it may have queued the reboot and then failed, or been killed): a non-zero
# status is only noted ("rejected ... reboot-cmd"), and no write is admitted on this boot.
# The lock: the symlink /data/local/tmp/rt-lk.<boot_id> -> "<pid>:<id>", created atomically by
# ln -s (owner published with the lock, no window) and removed by one rm. A lock of another boot
# is a different name. On the same boot it is stale only when its holder pid is gone as a process
# and as a process group (its dd); it is broken under <lock>.brk after a re-check. A stale .brk
# is never broken (fail closed; a normal reboot clears it). (R17b, rehearsal A2) A lock that is
# busy is tried again once a second for TAKEWAIT (10) seconds before "busy" (well under the PC's
# op wait): a newer op that meets an older one holding the lock only to refuse itself still runs.
# A worker that still finds it busy journals "rejected"; the PC sees that through "state" at once. POSIX sh (mksh), toybox.
D=/data/local/tmp
J=/data/local/tmp/rt-journal2
M=/data/local/tmp/rt-journal2.init
T=/dev/block/by-name/RECOVERY
BF=/proc/sys/kernel/random/boot_id
PRIV=/data/local/tmp/rt-priv
RB=reboot
HOLD=120
TAKEWAIT=10
HELD=0; LK=; NONCE=; ALLIDS=; JGEN=
is_boot() { case "$1" in ????????-????-????-????-????????????) case "$1" in *[!0-9a-f-]*) return 1 ;; esac; return 0 ;; esac; return 1; }
is_id() { case "$1" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac; [ "${#1}" -le 64 ]; }
is_sha() { [ "${#1}" = 64 ] || return 1; case "$1" in *[!0-9a-f]*) return 1 ;; esac; }
is_pid() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
is_tok() { case "$1" in ''|*[!a-z0-9-]*) return 1 ;; esac; }
is_op() { case "$1" in flash|restore|reboot-recovery|reboot-system) return 0 ;; esac; return 1; }
alive() { kill -0 "$1" 2>/dev/null || kill -0 -- "-$1" 2>/dev/null; }
curboot() { CB=$(cat "$BF" 2>/dev/null); is_boot "$CB"; }
# jput <line>: append, sync, and find it among the last lines (a lockless "rejected" may follow)
jput() { printf '%s\n' "$1" >> "$J" && sync && tail -n 4 "$J" | grep -qxF -- "$1"; }
end() { echo @rtj-end; exit "${1:-0}"; }

# ---- the lock --------------------------------------------------------------------------------
take() {
	LK=$D/rt-lk.$CB; k=0
	while :; do
		take1 && return 0
		k=$((k + 1)); [ "$k" -gt "$TAKEWAIT" ] && return 1
		sleep 1
	done
}
take1() {
	if ln -s "$$:$NONCE" "$LK" 2>/dev/null; then HELD=1; return 0; fi
	t=$(readlink "$LK" 2>/dev/null); h=${t%%:*}
	is_pid "$h" || return 1
	alive "$h" && return 1
	ln -s "$$" "$LK.brk" 2>/dev/null || return 1
	if [ "$(readlink "$LK" 2>/dev/null)" = "$t" ] && ! alive "$h"; then rm -f "$LK"; fi
	rm -f "$LK.brk"
	ln -s "$$:$NONCE" "$LK" 2>/dev/null && { HELD=1; return 0; }
	return 1
}
rel() { [ "$HELD" = 1 ] && [ "$(readlink "$LK" 2>/dev/null)" = "$$:$NONCE" ] && rm -f "$LK"; HELD=0; }

# ---- the validator: jscan <current boot> -----------------------------------------------------
# JOK=1 valid (JERR otherwise); per id: S_<id> D|S|Q|X, O_ op, B_ boot, P_ pid, V_ closing verb,
# X_ its detail, R_ rejections; IDS in dispatch order; JSTATE and JITEMS relative to <boot>.
jscan() {
	cb=$1; JOK=0; JERR=; JSTATE=damaged; JITEMS=; IDS=; BOOTS=; LB=; n=0; JGEN=; jl=
	# a second scan in the same process starts from nothing (the per-id variables of the last one)
	for id in $ALLIDS; do unset "S_$id" "O_$id" "B_$id" "P_$id" "V_$id" "X_$id" "R_$id" "RX_$id"; done
	ALLIDS=
	if [ ! -f "$J" ]; then
		if [ -e "$M" ]; then JERR="the journal is missing although it was initialized"; else JERR="the journal is not initialized"; JSTATE=uninitialized; fi
		return 1
	fi
	bad=
	while :; do
		if ! IFS= read -r line; then [ -n "$line" ] && bad="line $((n + 1)): unterminated last line"; break; fi
		n=$((n + 1)); jl=$line
		set -f; set -- $line; set +f
		[ "$#" -ge 3 ] && [ "$*" = "$line" ] || { bad="line $n: malformed"; break; }
		id=$1; v=$2
		is_id "$id" || { bad="line $n: bad id"; break; }
		case " $ALLIDS " in *" $id "*) ;; *) ALLIDS="$ALLIDS $id" ;; esac
		if [ "$n" = 1 ]; then
			[ "$v" = init ] && [ "$#" = 3 ] && is_boot "$3" || { bad="line 1: not an init line"; break; }
			BOOTS=" $3 "; LB=$3; continue
		fi
		eval "st=\${S_$id:-}; o0=\${O_$id:-}; b0=\${B_$id:-}"
		case "$v" in
		dispatched) [ "$#" = 4 ] && is_op "$3" && is_boot "$4" && [ -z "$st" ] || { bad="line $n: bad dispatch"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }
			eval "S_$id=D; O_$id=$3; B_$id=$4"; IDS="$IDS $id" ;;
		start) [ "$#" = 5 ] && [ "$st" = D ] && [ "$3" = "$o0" ] && is_pid "$4" && [ "$5" = "$b0" ] && [ "$5" = "$LB" ] || { bad="line $n: bad start"; break; }
			eval "S_$id=S; P_$id=$4" ;;
		done) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && is_sha "$4" || { bad="line $n: bad done"; break; }
			case "$o0" in flash|restore) ;; *) bad="line $n: done of a reboot"; break ;; esac
			eval "S_$id=X; V_$id=done; X_$id=$4" ;;
		failed) [ "$#" = 4 ] && [ "$3" = "$o0" ] && is_tok "$4" || { bad="line $n: bad failed"; break; }
			case "$st" in D|S) ;; Q) bad="line $n: failed of a requested reboot"; break ;; *) bad="line $n: failed of a closed or unknown id"; break ;; esac
			eval "S_$id=X; V_$id=failed; X_$id=$4" ;;
		cancelled) [ "$#" = 4 ] && [ "$st" = D ] && [ "$3" = "$o0" ] && is_id "$4" || { bad="line $n: bad cancel"; break; }
			eval "cs=\${S_$4:-}; co=\${O_$4:-}"
			[ "$cs" = S ] && [ "$co" = restore ] || { bad="line $n: cancelled by a non-running restore"; break; }
			eval "S_$id=X; V_$id=cancelled; X_$id=$4" ;;
		abandoned) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && is_boot "$4" || { bad="line $n: bad abandon"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }
			eval "S_$id=X; V_$id=abandoned; X_$id=$4" ;;
		requested) [ "$#" = 4 ] && [ "$st" = S ] && [ "$3" = "$o0" ] && [ "$4" = "$b0" ] && [ "$4" = "$LB" ] || { bad="line $n: bad request"; break; }
			case "$o0" in reboot-*) ;; *) bad="line $n: request of a write"; break ;; esac
			eval "S_$id=Q" ;;
		confirmed) [ "$#" = 4 ] && [ "$st" = Q ] && [ "$3" = "$o0" ] && is_boot "$4" && [ "$4" != "$b0" ] || { bad="line $n: bad confirm"; break; }
			fwd "$4" || { bad="line $n: boot goes back"; break; }
			eval "S_$id=X; V_$id=confirmed; X_$id=$4" ;;
		rejected) [ "$#" = 5 ] && is_op "$3" && is_pid "$4" && is_tok "$5" || { bad="line $n: bad reject"; break; }
			eval "R_$id=\$((\${R_$id:-0} + 1)); RX_$id=$5" ;;
		*) bad="line $n: unknown verb"; break ;;
		esac
	done < "$J"
	[ -z "$bad" ] || { JERR=$bad; return 1; }
	[ "$n" -ge 1 ] || { JERR="the journal is empty"; return 1; }
	JGEN="$n $jl"
	# the current boot may be the latest one or a new one, never an earlier one
	case "$BOOTS" in *" $cb "*) [ "$cb" = "$LB" ] || { JERR="the current boot appears before a later boot"; return 1; } ;; esac
	JOK=1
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
			elif alive "$p"; then jr=1; JITEMS="$JITEMS$id $o running $b $p
"
			else jd=1; JITEMS="$JITEMS$id $o dead $b $p
"; fi ;;
		Q) if [ "$b" = "$cb" ]; then jp=1; JITEMS="$JITEMS$id $o reboot-pending $b -
"; else jh=1; JITEMS="$JITEMS$id $o reboot-happened $b -
"; fi ;;
		esac
	done
	if [ -n "$ju" ]; then JSTATE=unfinished; elif [ -n "$jr" ]; then JSTATE=running; elif [ -n "$jd" ]; then JSTATE=dead
	elif [ -n "$jp" ]; then JSTATE=reboot-pending; elif [ -n "$jh" ]; then JSTATE=reboot-happened
	elif [ -n "$jq" ]; then JSTATE=dispatched; else JSTATE=clear; fi
	return 0
}
fwd() { [ "$1" = "$LB" ] && return 0; case "$BOOTS" in *" $1 "*) return 1 ;; esac; BOOTS="$BOOTS$1 "; LB=$1; }
# idstate <id>: one line about <id>
idstate() {
	eval "st=\${S_$1:-}; v=\${V_$1:-}; x=\${X_$1:-}; r=\${R_$1:-0}; rx=\${RX_$1:-}"
	case "$st" in
	'') s=none ;; D) s=dispatched ;; S) s=started ;; Q) s=requested ;; X) s="$v $x" ;;
	esac
	echo "id $1 $s rejected=$r${rx:+ last=$rx}"
}

sub=${1:-}; shift 2>/dev/null
case "$sub" in
state)
	[ "$#" -ge 1 ] && [ "$#" -le 2 ] || exit 2
	curboot || { echo "boot unreadable"; end 0; }
	echo "boot $CB"
	if jscan "$CB"; then echo "state $JSTATE"; printf '%s' "$JITEMS" | while read -r a; do echo "item $a"; done
	else echo "state $JSTATE"; echo "error $JERR"; fi
	[ "$#" = 2 ] && is_id "$2" && [ "$JOK" = 1 ] && idstate "$2"
	end 0 ;;
init)
	NONCE=${1:-}; is_id "$NONCE" || exit 2
	curboot || { echo "boot unreadable"; end 3; }
	[ ! -e "$J" ] && [ ! -e "$M" ] || { echo "refused: the journal or its marker exists"; end 3; }
	take || { echo "busy"; end 75; }
	printf '%s\n' "$NONCE init $CB" > "$J.tmp" && sync && mv "$J.tmp" "$J" && : > "$M" && sync &&
		[ "$(cat "$J")" = "$NONCE init $CB" ] || { rel; echo "init failed"; end 4; }
	rel; echo ok; end 0 ;;
dispatch)
	NONCE=${1:-}; op=${2:-}; ab=${3:-}
	is_id "$NONCE" && is_op "$op" && is_boot "$ab" || exit 2
	curboot || { echo "boot unreadable"; end 3; }
	[ "$CB" = "$ab" ] || { echo "refused: boot $CB is not $ab"; end 3; }
	take || { echo "busy"; end 75; }
	jscan "$CB" || { rel; echo "refused: $JERR"; end 3; }
	eval "st=\${S_$NONCE:-}"
	[ -z "$st" ] || { rel; echo "refused: id $NONCE exists"; end 3; }
	jput "$NONCE dispatched $op $CB" || { rel; echo "journal write failed"; end 4; }
	rel; echo ok; end 0 ;;
abandon)
	NONCE=${1:-}; ab=${2:-}; rv=${3:-}
	is_id "$NONCE" && is_boot "$ab" || exit 2
	curboot || { echo "boot unreadable"; end 3; }
	[ "$CB" = "$ab" ] || { echo "refused: boot $CB is not $ab"; end 3; }
	take || { echo "busy"; end 75; }
	jscan "$CB" || { rel; echo "refused: $JERR"; end 3; }
	eval "st=\${S_$NONCE:-}; o=\${O_$NONCE:-}; b=\${B_$NONCE:-}; p=\${P_$NONCE:-}"
	[ "$st" = S ] || { rel; echo "refused: $NONCE is not a started op"; end 3; }
	if [ "$b" = "$CB" ]; then alive "$p" && { rel; echo "refused: its writer $p is alive"; end 3; }
	else case "$o" in flash|restore) [ "$rv" = reviewed ] || { rel; echo "refused: an unfinished write of another boot needs review"; end 3; } ;; esac; fi
	jput "$NONCE abandoned $o $CB" || { rel; echo "journal write failed"; end 4; }
	rel; echo ok; end 0 ;;
confirm)
	ab=${1:-}; NONCE=confirm; is_boot "$ab" || exit 2
	curboot || { echo "boot unreadable"; end 3; }
	[ "$CB" = "$ab" ] || { echo "refused: boot $CB is not $ab"; end 3; }
	take || { echo "busy"; end 75; }
	jscan "$CB" || { rel; echo "refused: $JERR"; end 3; }
	for id in $IDS; do
		eval "st=\$S_$id; o=\$O_$id; b=\$B_$id"
		[ "$st" = Q ] && [ "$b" != "$CB" ] && { jput "$id confirmed $o $CB" || { rel; echo "journal write failed"; end 4; }; echo "confirmed $id"; }
	done
	rel; echo ok; end 0 ;;
verify)
	ab=${1:-}; want=${2:-}; NONCE=verify
	is_boot "$ab" && is_sha "$want" || exit 2
	curboot || { echo "boot unreadable"; end 3; }
	[ "$CB" = "$ab" ] || { echo "refused: boot $CB is not $ab"; end 3; }
	take || { echo "busy"; end 75; }
	if ! jscan "$CB"; then rel; echo "state $JSTATE"; echo "refused: $JERR"; end 3; fi
	echo "state $JSTATE"; echo "gen $JGEN"
	if [ "$JSTATE" != clear ]; then
		rel; printf '%s' "$JITEMS" | while read -r a; do echo "item $a"; done
		echo "refused: the journal is $JSTATE (something is dispatched or open)"; end 3
	fi
	# read under the lock: no write can start, run or end while it is held
	got=$(sha256sum "$T" | cut -c1-64)
	rel
	echo "recovery $got"
	if is_sha "$got" && [ "$got" = "$want" ]; then echo ok; end 0; fi
	echo mismatch; end 3 ;;
exec)
	OP=${1:-}; NONCE=${2:-}; ab=${3:-}; src=${4:-}; want=${5:-}
	is_op "$OP" && is_id "$NONCE" && is_boot "$ab" || exit 2
	case "$OP" in flash|restore) is_sha "$want" && [ -n "$src" ] || exit 2 ;; esac
	curboot || exit 3
	rej() { jscan "$CB" >/dev/null 2>&1; [ "$JOK" = 1 ] && jput "$NONCE rejected $OP $$ $1"; rel; exit 3; }
	take || rej busy
	jscan "$CB" || { rel; exit 3; }	# a damaged journal: nothing may be appended
	eval "st=\${S_$NONCE:-}; o0=\${O_$NONCE:-}; b0=\${B_$NONCE:-}"
	[ "$st" = D ] && [ "$o0" = "$OP" ] && [ "$b0" = "$ab" ] || rej not-dispatched
	fail() { jput "$NONCE failed $OP $1"; rel; exit 3; }
	[ "$ab" = "$CB" ] || fail stale-boot
	older=; after=0; seen=0
	for id in $IDS; do
		[ "$id" = "$NONCE" ] && { seen=1; continue; }
		eval "st=\$S_$id; b=\$B_$id; o=\$O_$id"
		case "$st" in
		D) [ "$b" = "$CB" ] || continue
		   if [ "$seen" = 1 ]; then after=1; else older="$older $id:$o"; fi ;;
		S) fail open-op ;;
		Q) [ "$b" = "$CB" ] || fail unconfirmed-reboot
		   [ "$OP" = reboot-system ] || fail reboot-pending ;;
		esac
	done
	[ "$after" = 0 ] || fail superseded
	[ -z "$older" ] || [ "$OP" = restore ] || [ "$OP" = reboot-system ] || fail conflict
	jput "$NONCE start $OP $$ $CB" || { rel; exit 4; }
	if [ "$OP" = restore ]; then
		for x in $older; do jput "${x%%:*} cancelled ${x#*:} $NONCE" || { rel; exit 4; }; done
	fi
	case "$OP" in
	flash|restore)
		PD=$PRIV/$NONCE
		wfail() { rm -rf "$PD"; fail "$1"; }
		mkdir -p "$PRIV" && chmod 700 "$PRIV" && rm -rf "$PD" && mkdir "$PD" && chmod 700 "$PD" || wfail priv-dir
		[ -f "$src" ] || wfail no-source
		cp "$src" "$PD/img" && chmod 600 "$PD/img" || wfail copy
		have=$(sha256sum "$PD/img" | cut -c1-64)
		[ "$have" = "$want" ] || wfail source-sha
		dd if="$PD/img" of="$T" bs=4194304 conv=fsync 2>/dev/null || wfail dd
		sync
		got=$(sha256sum "$T" | cut -c1-64)
		rm -rf "$PD"
		[ "$got" = "$want" ] || fail readback
		# done only after the verified write; if this append fails the op stays open
		jput "$NONCE done $OP $got" || { rel; exit 4; }
		rel; exit 0 ;;
	reboot-*)
		jput "$NONCE requested $OP $CB" || fail journal
		# (R17b e) from here the reboot may happen: whatever the command's exit status (it may have
		# queued the reboot and then failed, or been killed), only a confirmed new boot closes this
		if [ "$OP" = reboot-recovery ]; then "$RB" recovery & else "$RB" & fi
		rp=$!; i=0
		while [ "$i" -lt "$HOLD" ]; do
			if ! kill -0 "$rp" 2>/dev/null; then
				wait "$rp"; rc=$?
				[ "$rc" = 0 ] || jput "$NONCE rejected $OP $$ reboot-cmd"
				break
			fi
			sleep 1; i=$((i + 1))
		done
		# the reboot is under way, or never comes: the request stays open until a new boot
		while [ "$i" -lt "$HOLD" ]; do sleep 1; i=$((i + 1)); done
		rel; exit 0 ;;
	esac ;;
*) exit 2 ;;
esac

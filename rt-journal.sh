# rt-journal.sh: the phone-side RECOVERY journal and its journaled writes (round 14).
# Sourced (bash) by run-trial.sh, restore-after-hang.sh and modem-m1-run.sh. The caller sets
# A (adb, with the device pinned by ANDROID_SERIAL or a wrapper) and defines log().
#
# Every RECOVERY write goes through rt-op.sh on the phone (see that file for the journal lines).
# The PC never trusts an adb client's exit status for a write: rtj_dispatch waits for the
# operation's own done/failed line in /data/local/tmp/trial-journal. Reboot requests are
# journaled too:
#   <id> reboot pending <boot_id>        written (and read back) before `adb reboot recovery`
#   <id> reboot confirmed <new boot_id>  after the phone is back on a NEW 4.9 boot
#   <id> reboot refused                  the request was refused before it was sent
#   <id> reboot indeterminate <boot_id>  the old boot was still there after the grace period
#   <id> reboot resolved <boot_id>       a reviewed manual resolution (restore-after-hang.sh)
#   <id> <op> abandoned <sha256> <boot_id>  a write whose writer died on this boot (or, after
#                                        review, an unfinished one from an earlier boot)
#   <id> preflight <boot_id>             the journal is writable (ignored by the state)
# State (rtj_state <current boot id>), in this order:
#   unreadable       the journal could not be read
#   running          a write's start line, this boot, its writer or its dd still alive (kill -0)
#   dead             a write's start line, this boot, its writer gone: nothing is in flight
#   unfinished       a write's start line from another boot: possibly armed, fence everything
#   reboot-pending   a pending/indeterminate reboot from this boot: a reboot may still happen
#   reboot-happened  a pending reboot from another boot: the phone did reboot since
#   clear            nothing open
RTJ_J=/data/local/tmp/trial-journal
RTJ_OP=/data/local/tmp/rt-op.sh
RTJ_BRIGHT=/data/local/tmp/bright-recovery.img
RTJ_RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
RTJ_OPWAIT=${RTJ_OPWAIT:-240}	# seconds to wait for an operation's done/failed line
RTJ_POLL=${RTJ_POLL:-2}
RTJ_BOOTID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# one adb call, at most $1 seconds, killed 5 s after its TERM if it does not stop (S69);
# with RTJ_S set (restore-after-hang.sh), every call also names the device with -s
rtj_adb() { local t=$1; shift; [ "$t" -lt 1 ] && return 124; timeout -k 5 "$t" "$A" ${RTJ_S:+-s "$RTJ_S"} "$@"; }
rtj_boot() { rtj_adb 20 shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r'; }
rtj_recovery_sha() { rtj_adb 60 shell "su -c 'sha256sum /dev/block/by-name/RECOVERY'" 2>/dev/null | tr -d '\r' | cut -d' ' -f1; }
rtj_bright_sha() { rtj_adb 60 shell "su -c 'sha256sum $RTJ_BRIGHT'" 2>/dev/null | tr -d '\r' | cut -d' ' -f1; }
# RTJ_LINES = the journal's last lines; 1 if it could not be read (the end marker proves a full read)
rtj_read() {
	local out
	RTJ_LINES=
	out=$(rtj_adb 30 shell "su -c 'touch $RTJ_J && tail -n 80 $RTJ_J; echo @rtj-end'" 2>/dev/null | tr -d '\r')
	[[ $out == *"@rtj-end" ]] || return 1
	RTJ_LINES=${out%@rtj-end}
}
# append one line and sync, then read it back; 1 if it is not there
rtj_append() {
	rtj_adb 30 shell "su -c 'echo \"$1\" >> $RTJ_J && sync'" >/dev/null 2>&1
	rtj_read && grep -qxF -- "$1" <<< "$RTJ_LINES"
}
# a writer is alive while its shell or anything in its process group (its dd) is (setsid)
rtj_alive() { rtj_adb 20 shell "su -c 'kill -0 $1 2>/dev/null || kill -0 -- -$1 2>/dev/null; echo alive=\$?'" 2>/dev/null | tr -d '\r' | grep -qx 'alive=0'; }
# the local rt-op.sh ($1, POSIX path; $2 the same file as adb.exe must see it) on the phone, by sha256
rtj_ensure_op() {
	local want
	want=$(sha256sum < "$1" | cut -c1-64)
	[ "$(rtj_adb 30 shell "su -c 'sha256sum $RTJ_OP'" 2>/dev/null | tr -d '\r' | cut -c1-64)" = "$want" ] && return 0
	rtj_adb 60 push "$2" "$RTJ_OP" >/dev/null 2>&1
	[ "$(rtj_adb 30 shell "su -c 'sha256sum $RTJ_OP'" 2>/dev/null | tr -d '\r' | cut -c1-64)" = "$want" ]
}

rtj_state() { # $1 current boot id -> RTJ_STATE (+ RTJ_WID RTJ_WOP RTJ_WPID RTJ_WBOOT, RTJ_RID RTJ_RBOOT)
	local cb=$1 id op ev a b
	RTJ_STATE=unreadable; RTJ_WID=; RTJ_WOP=; RTJ_WPID=; RTJ_WBOOT=; RTJ_RID=; RTJ_RBOOT=
	rtj_read || return 1
	while read -r id op ev a b; do
		case "$op" in
		flash|restore)
			case "$ev" in
			start) RTJ_WID=$id; RTJ_WOP=$op; RTJ_WPID=$a; RTJ_WBOOT=$b ;;
			done|failed|abandoned) [ "$id" = "$RTJ_WID" ] && [ "$op" = "$RTJ_WOP" ] && { RTJ_WID=; RTJ_WOP=; RTJ_WPID=; RTJ_WBOOT=; } ;;
			esac ;;
		reboot)
			case "$ev" in
			pending|indeterminate) RTJ_RID=$id; RTJ_RBOOT=$a ;;
			confirmed|refused|resolved) [ "$id" = "$RTJ_RID" ] && { RTJ_RID=; RTJ_RBOOT=; } ;;
			esac ;;
		esac
	done <<< "$RTJ_LINES"
	if [ -n "$RTJ_WID" ]; then
		if [ "$RTJ_WBOOT" != "$cb" ]; then RTJ_STATE=unfinished
		elif rtj_alive "$RTJ_WPID"; then RTJ_STATE=running
		else RTJ_STATE=dead; fi
	elif [ -n "$RTJ_RID" ]; then
		[ "$RTJ_RBOOT" = "$cb" ] && RTJ_STATE=reboot-pending || RTJ_STATE=reboot-happened
	else
		RTJ_STATE=clear
	fi
	return 0
}
# Make the journal ready for a new write on boot $1: wait (bounded) for a running writer, close a
# dead one (abandoned, with RECOVERY's hash now) and confirm a reboot that has happened.
# 0 ready; 2 fenced (RTJ_WHY says why, RTJ_FENCED=1: nothing may be written).
rtj_ready() { RTJ_FENCED=0; _rtj_ready "$@" || { RTJ_FENCED=1; return 2; }; }
_rtj_ready() {
	local cb=$1 dl=$((SECONDS + RTJ_OPWAIT))
	RTJ_WHY=
	while :; do
		rtj_state "$cb" || { RTJ_WHY="the phone journal could not be read"; return 2; }
		case $RTJ_STATE in
		running)
			[ "$SECONDS" -ge "$dl" ] && { RTJ_WHY="a RECOVERY write ($RTJ_WID $RTJ_WOP, pid $RTJ_WPID) is still running"; return 2; }
			sleep "$RTJ_POLL" ;;
		dead)
			log "journal: $RTJ_WID $RTJ_WOP started on this boot and its writer is gone: closing it as abandoned"
			rtj_append "$RTJ_WID $RTJ_WOP abandoned $(rtj_recovery_sha) $cb" || { RTJ_WHY="the phone journal could not be written"; return 2; } ;;
		reboot-happened)
			log "journal: reboot $RTJ_RID from boot $RTJ_RBOOT happened (now $cb): confirming it"
			rtj_append "$RTJ_RID reboot confirmed $cb" || { RTJ_WHY="the phone journal could not be written"; return 2; } ;;
		unfinished) RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP started on another boot ($RTJ_WBOOT) without an end: possibly armed"; return 2 ;;
		reboot-pending) RTJ_WHY="the journal shows reboot $RTJ_RID pending on this boot: a reboot may still happen"; return 2 ;;
		clear) return 0 ;;
		esac
	done
}
# One journaled write. $1 op, $2 id, $3 phone source path, $4 its sha256, $5 current boot id.
# 0 done (RTJ_SHA = RECOVERY's hash after it); 1 failed (RTJ_FAIL; for no-source, source-sha,
# busy, bad-* nothing was written); 2 fenced, nothing dispatched (RTJ_WHY); 3 uncertain: no
# done/failed line within RTJ_OPWAIT (RTJ_WHY) - the write may still land.
rtj_dispatch() {
	local op=$1 id=$2 src=$3 sha=$4 cb=$5 dl started=0 l
	RTJ_SHA=; RTJ_FAIL=
	rtj_ready "$cb" || return 2
	rtj_adb 30 shell "su -c 'setsid sh $RTJ_OP $op $id $src $sha </dev/null >/dev/null 2>&1 &'" >/dev/null 2>&1
	# the client's exit status is not used: only the journal says what happened
	dl=$((SECONDS + RTJ_OPWAIT))
	while :; do
		if rtj_read; then
			while read -r l; do
				case "$l" in
				"$id $op done "*) RTJ_SHA=${l#"$id $op done "}; RTJ_SHA=${RTJ_SHA%% *}; return 0 ;;
				"$id $op failed "*) RTJ_FAIL=${l#"$id $op failed "}; return 1 ;;
				"$id $op start "*) started=1 ;;
				esac
			done <<< "$RTJ_LINES"
		fi
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL"
	done
	RTJ_WHY="$id $op: no done/failed line in the journal within ${RTJ_OPWAIT}s (started=$started): the write may still land"
	return 3
}
# The shared restore: RECOVERY back to the normal image, verified. The caller has checked that the
# phone is on 4.9. $1 operation id, $2 current boot id. 0 RECOVERY verified normal (already, or
# written); 3 not (RTJ_WHY; RTJ_UNCERTAIN=1 when a write may still land).
rtj_restore() {
	local id=$1 cb=$2 rh try rc
	RTJ_UNCERTAIN=0
	for try in 1 2 3; do
		rtj_ready "$cb" || return 3
		rh=$(rtj_recovery_sha)
		[ "$rh" = "$RTJ_RESTORE" ] && { RTJ_WHY="RECOVERY is the normal image"; return 0; }
		[ "$(rtj_bright_sha)" = "$RTJ_RESTORE" ] || { RTJ_WHY="$RTJ_BRIGHT is missing or not the normal image; not writing it (restore by hand: Odin bright-recovery.tar)"; return 3; }
		rtj_dispatch restore "$id-$try" "$RTJ_BRIGHT" "$RTJ_RESTORE" "$cb"; rc=$?
		case $rc in
		0) [ "$RTJ_SHA" = "$RTJ_RESTORE" ] && [ "$(rtj_recovery_sha)" = "$RTJ_RESTORE" ] && { RTJ_WHY="RECOVERY restored"; return 0; }
		   log "RECOVERY restore attempt $try mismatch ${RTJ_SHA:-?}" ;;
		1) log "RECOVERY restore attempt $try failed: $RTJ_FAIL"
		   case $RTJ_FAIL in source-sha|no-source|bad-*) RTJ_WHY="the restore source was refused on the phone ($RTJ_FAIL)"; return 3 ;; esac ;;
		2) return 3 ;;
		3) RTJ_UNCERTAIN=1; return 3 ;;
		esac
	done
	RTJ_WHY="restore failed 3 times (RECOVERY=$(rtj_recovery_sha))"
	return 3
}

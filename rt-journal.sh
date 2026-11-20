# rt-journal.sh: the phone-side RECOVERY journal and its journaled writes (rounds 14-15).
# Sourced (bash) by run-trial.sh, restore-after-hang.sh and modem-m1-run.sh. The caller sets
# A (adb, with the device pinned by ANDROID_SERIAL or a wrapper) and defines log().
#
# Every RECOVERY write goes through rt-op.sh on the phone (see that file for its lines and its
# lock). The PC never trusts an adb client's exit status for a write: rtj_dispatch first journals
# the intent ("<id> <op> dispatched <boot_id>", read back), only then launches rt-op.sh, and waits
# for the operation's own end line. Reboot requests are journaled too:
#   <id> reboot pending <boot_id>        written (and read back) before a reboot request is sent
#   <id> reboot confirmed <new boot_id>  after the phone is back on a NEW 4.9 boot
#   <id> reboot refused                  the request was refused by adb before it was sent
#   <id> reboot indeterminate <boot_id>  the old boot was still there after the grace period
#   <id> reboot resolved <boot_id>       (round 14 only; still read as an end, never written now)
#   <id> <op> abandoned <sha256> <boot_id>  a write whose writer died on this boot (or, after
#                                        review, an unfinished one from an earlier boot)
#   <id> preflight <boot_id>             the journal is writable (ignored by the state)
# The whole journal is read (round 14 read the last 80 lines: later lines, such as refused
# preflights, could hide an open entry). Every append is synced and read back; a journal that
# cannot be read or written fences everything (nothing is written, nothing is reported normal).
# State (rtj_state <current boot id>), the first that applies:
#   unreadable       the journal could not be read (or is missing)
#   unfinished       a write's start from another boot without an end: possibly armed, fence
#   running          a write's start, this boot, its writer or its dd alive (or not checkable)
#   dead             a write's start, this boot, its writer and its group gone: nothing in flight
#   reboot-pending   a pending/indeterminate reboot from this boot: a reboot may still happen.
#                    Only a NEW boot ends it (round 15, Sol R10 B2: no same-boot override)
#   reboot-happened  a pending reboot from another boot: the phone did reboot since
#   dispatched       a dispatch on this boot without a start or an end: rt-op.sh may still start
#                    (Sol R10 B1). Only a restore ends it (rt-op.sh cancels it under its lock).
#                    A dispatch stamped with another boot can never start (rt-op.sh checks the boot)
#   clear            nothing open
RTJ_J=/data/local/tmp/trial-journal
RTJ_OP=/data/local/tmp/rt-op.sh
RTJ_BRIGHT=/data/local/tmp/bright-recovery.img
RTJ_RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
RTJ_OPWAIT=${RTJ_OPWAIT:-240}	# seconds to wait for an operation's end (or a running write)
RTJ_POLL=${RTJ_POLL:-2}
RTJ_BOOTID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# one adb call, at most $1 seconds, killed 5 s after its TERM if it does not stop (S69);
# with RTJ_S set (restore-after-hang.sh), every call also names the device with -s
rtj_adb() { local t=$1; shift; [ "$t" -lt 1 ] && return 124; timeout -k 5 "$t" "$A" ${RTJ_S:+-s "$RTJ_S"} "$@"; }
rtj_boot() { rtj_adb 20 shell cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '\r'; }
rtj_recovery_sha() { rtj_adb 60 shell "su -c 'sha256sum /dev/block/by-name/RECOVERY'" 2>/dev/null | tr -d '\r' | cut -d' ' -f1; }
rtj_bright_sha() { rtj_adb 60 shell "su -c 'sha256sum $RTJ_BRIGHT'" 2>/dev/null | tr -d '\r' | cut -d' ' -f1; }
# RTJ_LINES = the whole journal; 1 if it could not be read or is missing (RTJ_MISSING=1). The end
# marker is printed only after a successful cat, on its own line.
rtj_read() {
	local out
	RTJ_LINES=; RTJ_MISSING=0
	out=$(rtj_adb 30 shell "su -c 'if [ -f $RTJ_J ]; then cat $RTJ_J && printf \"\\\\n@rtj-end\\\\n\"; else echo @rtj-missing; fi'" 2>/dev/null | tr -d '\r')
	[ "$out" = @rtj-missing ] && { RTJ_MISSING=1; return 1; }
	[[ $out == *$'\n'"@rtj-end" || $out == "@rtj-end" ]] || return 1
	RTJ_LINES=${out%@rtj-end}
}
# append one line, sync, and read it back; 1 unless the phone confirmed the append and the sync
# AND the line is in the journal
rtj_append() {
	local out
	out=$(rtj_adb 30 shell "su -c 'echo \"$1\" >> $RTJ_J && sync && echo @rtj-ok'" 2>/dev/null | tr -d '\r')
	[ "${out##*$'\n'}" = @rtj-ok ] || return 1
	rtj_read && grep -qxF -- "$1" <<< "$RTJ_LINES"
}
# a writer is alive while its shell or anything in its process group (its dd) is (setsid):
# 0 alive, 1 gone, 2 not known (no answer, or not a pid)
rtj_alive() {
	local o
	[[ $1 =~ ^[0-9]+$ ]] || return 2
	o=$(rtj_adb 20 shell "su -c 'if kill -0 $1 2>/dev/null || kill -0 -- -$1 2>/dev/null; then echo alive=0; else echo alive=1; fi'" 2>/dev/null | tr -d '\r')
	case $o in alive=0) return 0 ;; alive=1) return 1 ;; *) return 2 ;; esac
}
# the local rt-op.sh ($1, POSIX path; $2 the same file as adb.exe must see it) on the phone, by sha256
rtj_ensure_op() {
	local want
	want=$(sha256sum < "$1" | cut -c1-64)
	[ "$(rtj_adb 30 shell "su -c 'sha256sum $RTJ_OP'" 2>/dev/null | tr -d '\r' | cut -c1-64)" = "$want" ] && return 0
	rtj_adb 60 push "$2" "$RTJ_OP" >/dev/null 2>&1
	[ "$(rtj_adb 30 shell "su -c 'sha256sum $RTJ_OP'" 2>/dev/null | tr -d '\r' | cut -c1-64)" = "$want" ]
}

# $1 current boot id -> RTJ_STATE, and for it: RTJ_WID RTJ_WOP RTJ_WPID RTJ_WBOOT (a write),
# RTJ_RID RTJ_RBOOT (a reboot), RTJ_DISP ("<id> <op>" of the open dispatches on this boot, one per
# line), RTJ_RPEND (the ids of the reboots pending on this boot)
rtj_state() {
	local cb=$1 id op ev a b k w
	local -A dboot=() sp=() sb=() wclosed=() rb=() rclosed=()
	local -a order=() rorder=() here=()
	RTJ_STATE=unreadable; RTJ_WID=; RTJ_WOP=; RTJ_WPID=; RTJ_WBOOT=; RTJ_RID=; RTJ_RBOOT=; RTJ_DISP=; RTJ_RPEND=; RTJ_ALIVE_UNKNOWN=0
	rtj_read || return 1
	while read -r id op ev a b; do
		[ -n "$id" ] && [ -n "$op" ] || continue
		k="$id $op"
		case "$op" in
		flash|restore)
			case "$ev" in
			dispatched) [ -n "${dboot[$k]+x}" ] || { dboot[$k]=$a; order+=("$k"); } ;;
			start) [ -n "${sp[$k]+x}" ] || { sp[$k]=$a; sb[$k]=$b; [ -n "${dboot[$k]+x}" ] || order+=("$k"); } ;;
			done|failed|cancelled|abandoned) wclosed[$k]=1 ;;
			esac ;;
		reboot)
			case "$ev" in
			pending|indeterminate) [ -n "${rb[$id]+x}" ] || { rb[$id]=$a; rorder+=("$id"); } ;;
			confirmed|refused|resolved) rclosed[$id]=1 ;;
			esac ;;
		esac
	done <<< "$RTJ_LINES"
	# writes: a start from another boot without an end first, then the starts of this boot
	for k in "${order[@]}"; do
		[ -n "${wclosed[$k]+x}" ] && continue
		if [ -n "${sp[$k]+x}" ]; then
			if [ "${sb[$k]}" != "$cb" ]; then
				[ "$RTJ_STATE" = unfinished ] || { RTJ_STATE=unfinished; RTJ_WID=${k% *}; RTJ_WOP=${k#* }; RTJ_WPID=${sp[$k]}; RTJ_WBOOT=${sb[$k]}; }
			else here+=("$k"); fi
		elif [ "${dboot[$k]}" = "$cb" ]; then
			RTJ_DISP+="$k"$'\n'
		fi
	done
	[ "$RTJ_STATE" = unfinished ] && return 0
	for k in "${here[@]}"; do	# alive (or not checkable) before gone
		rtj_alive "${sp[$k]}"; w=$?
		[ "$w" = 1 ] && continue
		[ "$w" = 2 ] && RTJ_ALIVE_UNKNOWN=1
		RTJ_STATE=running; RTJ_WID=${k% *}; RTJ_WOP=${k#* }; RTJ_WPID=${sp[$k]}; RTJ_WBOOT=$cb
		return 0
	done
	if [ "${#here[@]}" -gt 0 ]; then
		k=${here[0]}; RTJ_STATE=dead; RTJ_WID=${k% *}; RTJ_WOP=${k#* }; RTJ_WPID=${sp[$k]}; RTJ_WBOOT=$cb
		return 0
	fi
	for id in "${rorder[@]}"; do
		[ -n "${rclosed[$id]+x}" ] && continue
		if [ "${rb[$id]}" = "$cb" ]; then
			RTJ_RPEND+="$id "
			[ "$RTJ_STATE" = reboot-pending ] || { RTJ_STATE=reboot-pending; RTJ_RID=$id; RTJ_RBOOT=$cb; }
		elif [ "$RTJ_STATE" = unreadable ]; then
			RTJ_STATE=reboot-happened; RTJ_RID=$id; RTJ_RBOOT=${rb[$id]}
		fi
	done
	[ "$RTJ_STATE" = unreadable ] || return 0
	if [ -n "$RTJ_DISP" ]; then RTJ_STATE=dispatched; RTJ_WID=${RTJ_DISP%% *}; RTJ_WOP=$(head -1 <<< "$RTJ_DISP"); RTJ_WOP=${RTJ_WOP#* }
	else RTJ_STATE=clear; fi
	return 0
}
# Make the journal ready for a new write on boot $1: wait (bounded) for a running writer, close a
# dead one (abandoned, with RECOVERY's hash now) and confirm a reboot that has happened. $2 is
# "write" (default: an open dispatch fences) or "restore" (an open dispatch is left for the
# restore to cancel). 0 ready; 2 fenced (RTJ_WHY says why, RTJ_FENCED=1: nothing may be written).
rtj_ready() { RTJ_FENCED=0; _rtj_ready "$@" || { RTJ_FENCED=1; return 2; }; }
_rtj_ready() {
	local cb=$1 mode=${2:-write} dl=$((SECONDS + RTJ_OPWAIT))
	RTJ_WHY=
	while :; do
		rtj_state "$cb" || { RTJ_WHY="the phone journal could not be read$([ "$RTJ_MISSING" = 1 ] && echo " (it is missing)")"; return 2; }
		case $RTJ_STATE in
		running)
			[ "$SECONDS" -ge "$dl" ] && {
				if [ "$RTJ_ALIVE_UNKNOWN" = 1 ]; then RTJ_WHY="whether the writer of $RTJ_WID $RTJ_WOP (pid $RTJ_WPID) still runs could not be checked"
				else RTJ_WHY="a RECOVERY write ($RTJ_WID $RTJ_WOP, pid $RTJ_WPID) is still running"; fi
				return 2; }
			sleep "$RTJ_POLL" ;;
		dead)
			log "journal: $RTJ_WID $RTJ_WOP started on this boot and its writer is gone: closing it as abandoned"
			rtj_append "$RTJ_WID $RTJ_WOP abandoned $(rtj_recovery_sha) $cb" || { RTJ_WHY="the phone journal could not be written"; return 2; } ;;
		reboot-happened)
			log "journal: reboot $RTJ_RID from boot $RTJ_RBOOT happened (now $cb): confirming it"
			rtj_append "$RTJ_RID reboot confirmed $cb" || { RTJ_WHY="the phone journal could not be written"; return 2; } ;;
		unfinished) RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP started on another boot ($RTJ_WBOOT) without an end: possibly armed"; return 2 ;;
		reboot-pending) RTJ_WHY="the journal shows reboot $RTJ_RID pending on this boot: a reboot may still happen (only a new boot ends it)"; return 2 ;;
		dispatched)
			[ "$mode" = restore ] && return 0
			RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP dispatched on this boot without a start or an end: it may still start (a restore cancels it)"; return 2 ;;
		clear) return 0 ;;
		esac
	done
}
# One journaled write. $1 op, $2 id, $3 phone source path, $4 its sha256, $5 current boot id,
# $6 write|restore (rtj_ready's mode). The dispatch is journaled and read back BEFORE the launch.
# 0 done (RTJ_SHA = RECOVERY's hash after it); 1 failed (RTJ_FAIL; for every reason but dd
# nothing was written); 2 not launched (RTJ_WHY; RTJ_LAUNCHED=0); 3 uncertain: no end line within
# RTJ_OPWAIT (RTJ_WHY; RTJ_STARTED=1 if its start line was seen: then the write may still land;
# without one the open dispatch is ended only by a restore, which cancels it).
rtj_dispatch() {
	local op=$1 id=$2 src=$3 sha=$4 cb=$5 mode=${6:-write} dl l
	RTJ_SHA=; RTJ_FAIL=; RTJ_STARTED=0; RTJ_LAUNCHED=0
	rtj_ready "$cb" "$mode" || return 2
	rtj_append "$id $op dispatched $cb" || { RTJ_WHY="the dispatch of $id $op could not be journaled; not launched"; return 2; }
	RTJ_LAUNCHED=1
	rtj_adb 30 shell "su -c 'setsid sh $RTJ_OP $op $id $src $sha </dev/null >/dev/null 2>&1 &'" >/dev/null 2>&1
	# the client's exit status is not used: only the journal says what happened
	dl=$((SECONDS + RTJ_OPWAIT))
	while :; do
		if rtj_read; then
			while read -r l; do
				case "$l" in
				"$id $op done "*) RTJ_SHA=${l#"$id $op done "}; RTJ_SHA=${RTJ_SHA%% *}; return 0 ;;
				"$id $op failed "*) RTJ_FAIL=${l#"$id $op failed "}; return 1 ;;
				"$id $op cancelled "*) RTJ_FAIL=cancelled; return 1 ;;
				"$id $op start "*) RTJ_STARTED=1 ;;
				esac
			done <<< "$RTJ_LINES"
		fi
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL"
	done
	if [ "$RTJ_STARTED" = 1 ]; then RTJ_WHY="$id $op started but has no end line in the journal within ${RTJ_OPWAIT}s: the write may still land"
	else RTJ_WHY="$id $op has not started within ${RTJ_OPWAIT}s: its dispatch stays open until a restore cancels it"; fi
	return 3
}
# 0 if the journal has no open entry of any kind and RECOVERY (read after it) is the normal image
rtj_final() { rtj_state "$1" && [ "$RTJ_STATE" = clear ] && [ "$(rtj_recovery_sha)" = "$RTJ_RESTORE" ]; }
# The shared restore: RECOVERY back to the normal image, verified. The caller has checked that the
# phone is on 4.9. $1 operation id, $2 current boot id. 0 only when the journal shows nothing open
# (no dispatch, no write, no pending reboot) and RECOVERY, read after that, is the normal image;
# 3 otherwise (RTJ_WHY; RTJ_UNCERTAIN=1 when a write may still land). An open dispatch is never
# taken as "nothing to do": a restore is written, and rt-op.sh cancels the dispatch under its lock.
rtj_restore() {
	local id=$1 cb=$2 rh try rc
	RTJ_UNCERTAIN=0
	for try in 1 2 3; do
		rtj_ready "$cb" restore || return 3
		if [ "$RTJ_STATE" = clear ]; then
			rh=$(rtj_recovery_sha)
			[ "$rh" = "$RTJ_RESTORE" ] && rtj_final "$cb" && { RTJ_WHY="RECOVERY is the normal image"; return 0; }
		else
			log "journal: $(tr '\n' ' ' <<< "${RTJ_DISP%$'\n'}")dispatched on this boot without a start: a restore cancels it"
		fi
		[ "$(rtj_bright_sha)" = "$RTJ_RESTORE" ] || { RTJ_WHY="$RTJ_BRIGHT is missing or not the normal image; not writing it (restore by hand: Odin bright-recovery.tar)"; return 3; }
		rtj_dispatch restore "$id-$try" "$RTJ_BRIGHT" "$RTJ_RESTORE" "$cb" restore; rc=$?
		case $rc in
		0) [ "$RTJ_SHA" = "$RTJ_RESTORE" ] && rtj_final "$cb" && { RTJ_WHY="RECOVERY restored"; return 0; }
		   log "RECOVERY restore attempt $try: ${RTJ_SHA:-?}, journal $RTJ_STATE: not final" ;;
		1) log "RECOVERY restore attempt $try failed: $RTJ_FAIL"
		   case $RTJ_FAIL in source-sha|no-source|bad-*) RTJ_WHY="the restore source was refused on the phone ($RTJ_FAIL)"; return 3 ;; esac ;;
		2) return 3 ;;
		3) RTJ_UNCERTAIN=1; return 3 ;;
		esac
	done
	RTJ_WHY="restore failed 3 times (RECOVERY=$(rtj_recovery_sha), journal $RTJ_STATE)"
	return 3
}

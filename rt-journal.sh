# rt-journal.sh (round 17, 17b): the PC side of the RECOVERY journal. Sourced (bash) by run-trial.sh,
# restore-after-hang.sh and modem-m1-run.sh; the caller sets A (adb, the device pinned by
# ANDROID_SERIAL or RTJ_S) and defines log().
#
# The phone's rt-op.sh is the one authority (see that file for the journal grammar). This side
# never writes the journal, RECOVERY or a reboot request itself, and never parses the journal:
# every state comes from rt-op.sh's own validator ("state"), and every change is an rt-op.sh
# subcommand (dispatch, exec, abandon, confirm, init). Each dispatch has a fresh nonce.
# A result is accepted only from a complete answer (adb's own exit status 0 and the @rtj-end
# marker). (R17b) Every verification of RECOVERY (a "done", the final check, a preflight) is
# fenced (rtj_verify): rt-op.sh verify, under the same lock as the writes, refuses unless the
# journal shows nothing dispatched or open and reads RECOVERY; this side's own, independent
# read-back (checked exit status, exact 64-hex parse) is taken between two such verifications
# that see the same journal generation (no op dispatched, started or ended in between).
# States (rtj_state <current boot>):
#   unreadable       no complete answer; damaged: the journal breaks the grammar (or is missing
#   after init); uninitialized: never initialized (restore-after-hang.sh --init-journal)
#   unfinished       a write started on an earlier boot without an end: possibly armed
#   running / dead   an op started on this boot, its writer (pid or group) alive / gone
#   reboot-pending   a reboot requested on this boot: only a new boot ends it
#   reboot-happened  a reboot requested on an earlier boot: confirmed by this side
#   dispatched       a dispatch of this boot without a start: only a restore ends it (cancel)
#   clear            nothing open
RTJ_OP=/data/local/tmp/rt-op.sh
RTJ_BRIGHT=/data/local/tmp/bright-recovery.img
RTJ_RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
RTJ_OPWAIT=${RTJ_OPWAIT:-240}	# seconds to wait for an op's end (or a running write)
RTJ_POLL=${RTJ_POLL:-2}
RTJ_BOOTID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
RTJ_SEQ=0

# one adb call, at most $1 seconds, killed 5 s after its TERM; RTJ_S adds -s <serial>
rtj_adb() { local t=$1; shift; [ "$t" -lt 1 ] && return 124; timeout -k 5 "$t" "$A" ${RTJ_S:+-s "$RTJ_S"} "$@"; }
# a fresh nonce for every dispatch: <prefix>_<time>_<pid>_<seq>_<random>
rtj_nonce() { RTJ_SEQ=$((RTJ_SEQ + 1)); echo "${1}_$(date +%Y%m%d%H%M%S)_$$_${RTJ_SEQ}_$RANDOM$RANDOM"; }
rtj_boot() { local o; o=$(rtj_adb 20 shell cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 0; o=${o//$'\r'/}; [[ $o =~ $RTJ_BOOTID_RE ]] && echo "$o"; }
# rtj_hash <path>: its sha256 on the phone, only from a successful call and an exact answer
rtj_hash() {
	local o
	o=$(rtj_adb 60 shell "su -c 'sha256sum $1'" 2>/dev/null) || return 1
	o=${o//$'\r'/}
	[[ $o =~ ^([0-9a-f]{64})\ \ (.*)$ ]] && [ "${BASH_REMATCH[2]}" = "$1" ] || return 1
	echo "${BASH_REMATCH[1]}"
}
rtj_recovery_sha() { rtj_hash /dev/block/by-name/RECOVERY; }
rtj_bright_sha() { rtj_hash "$RTJ_BRIGHT"; }
# rtj_call <secs> <rt-op.sh args...>: RTJ_OUT = its output, RTJ_RC = rt-op.sh's exit status (a
# refusal exits non-zero); 0 only for a complete answer: the @rtj-end marker, and no timeout or kill
# of the call (status 124 and above)
rtj_call() {
	local t=$1 o; shift
	RTJ_OUT=
	o=$(rtj_adb "$t" shell "su -c 'sh $RTJ_OP $*'" 2>/dev/null); RTJ_RC=$?
	[ "$RTJ_RC" -lt 124 ] || return 1
	o=${o//$'\r'/}
	[[ $o == *$'\n'"@rtj-end" || $o == "@rtj-end" ]] || return 1
	RTJ_OUT=${o%@rtj-end}
}
# rtj_admin <rt-op.sh args...>: a journal change; retried while rt-op.sh reports its lock busy
rtj_admin() {
	local i
	for i in 1 2 3 4 5 6 7 8 9 10; do
		rtj_call 30 "$@" || return 1
		[[ $RTJ_OUT == *$'\n'busy$'\n'* || $RTJ_OUT == busy$'\n'* ]] || break
		sleep "$RTJ_POLL"
	done
	[[ $RTJ_OUT == *ok$'\n' ]]
}
# the local rt-op.sh ($1, POSIX path; $2 the same file as adb.exe must see it) on the phone
rtj_ensure_op() {
	local want
	want=$(sha256sum < "$1" | cut -c1-64)
	[ "$(rtj_hash "$RTJ_OP")" = "$want" ] && return 0
	rtj_adb 60 push "$2" "$RTJ_OP" >/dev/null 2>&1
	[ "$(rtj_hash "$RTJ_OP")" = "$want" ]
}

# (R17b) _rtj_vcall <boot> <sha256>: one rt-op.sh verify (retried while its lock is busy).
# 0 verified (RTJ_VGEN: the journal's generation); 1 answered, not verified (RTJ_WHY; RTJ_STATE:
# the journal's state; RTJ_VREC: RECOVERY as rt-op.sh read it); 2 no complete answer.
_rtj_vcall() {
	local i l st= gen= rec= res=
	RTJ_VGEN=; RTJ_VREC=
	for i in 1 2 3 4 5 6 7 8 9 10; do
		rtj_call 90 verify "$1" "$2" || { RTJ_STATE=unreadable; RTJ_WHY="no complete answer from rt-op.sh verify"; return 2; }
		[[ $RTJ_OUT == *$'\n'busy$'\n'* || $RTJ_OUT == busy$'\n'* ]] || break
		sleep "$RTJ_POLL"
	done
	while IFS= read -r l; do
		case "$l" in
		"state "*) st=${l#state } ;;
		"gen "*) gen=${l#gen } ;;
		"recovery "*) rec=${l#recovery } ;;
		ok|mismatch|busy|"refused: "*) res=$l ;;
		esac
	done <<< "$RTJ_OUT"
	RTJ_STATE=${st:-unreadable}; RTJ_VREC=$rec
	case "$res" in
	ok) [ "$st" = clear ] && [ -n "$gen" ] && [[ $rec =~ ^[0-9a-f]{64}$ ]] && [ "$rec" = "$2" ] && { RTJ_VGEN=$gen; return 0; }
	    RTJ_WHY="rt-op.sh verify gave an inconsistent answer"; return 2 ;;
	mismatch) RTJ_WHY="RECOVERY reads back '${rec:-unreadable}' on the phone (not $2)"; return 1 ;;
	busy) RTJ_WHY="the phone's lock stayed busy (an op holds it)"; return 1 ;;
	"refused: "*) RTJ_WHY=${res#refused: }; return 1 ;;
	*) RTJ_WHY="no verdict from rt-op.sh verify"; return 2 ;;
	esac
}
# (R17b) rtj_verify <boot> <sha256>: the fenced verification. 0 only when rt-op.sh verify (under
# its lock: the journal clear, RECOVERY = <sha256>) passes, then this side's own read-back is
# <sha256>, then rt-op.sh verify passes again with the SAME journal generation (so no op was
# dispatched, started or ended around this side's read); RTJ_HASH = the verified hash.
# 1: answered, not verified (RTJ_WHY, RTJ_STATE); 2: no complete or checked answer.
# A journal that changed in between is checked again (3 times at most).
rtj_verify() {
	local cb=$1 want=$2 g1 rh i rc
	RTJ_HASH=
	for i in 1 2 3; do
		_rtj_vcall "$cb" "$want"; rc=$?; [ "$rc" = 0 ] || return "$rc"
		g1=$RTJ_VGEN
		rh=$(rtj_recovery_sha)
		_rtj_vcall "$cb" "$want"; rc=$?; [ "$rc" = 0 ] || return "$rc"
		if [ "$g1" != "$RTJ_VGEN" ]; then RTJ_WHY="the phone journal changed during the verification"; continue; fi
		[ -n "$rh" ] || { RTJ_WHY="this side's own RECOVERY read-back gave no checked answer"; return 2; }
		[ "$rh" = "$want" ] || { RTJ_VREC=$rh; RTJ_WHY="RECOVERY reads back '$rh' (not $want)"; return 1; }
		RTJ_HASH=$rh; return 0
	done
	return 1
}

# rtj_state <current boot> [<id>]: RTJ_STATE, RTJ_ITEMS ("<id> <op> <kind> <boot> <pid>" lines),
# RTJ_ERR, RTJ_ID (the id's line), RTJ_WID/RTJ_WOP/RTJ_WKIND (the first item). 1: no answer.
rtj_state() {
	local cb=$1 l b=
	RTJ_STATE=unreadable; RTJ_ITEMS=; RTJ_ERR=; RTJ_ID=; RTJ_WID=; RTJ_WOP=; RTJ_WKIND=
	rtj_call 60 state "$cb" ${2:+"$2"} || return 1
	while IFS= read -r l; do
		case "$l" in
		"boot "*) b=${l#boot } ;;
		"state "*) RTJ_STATE=${l#state } ;;
		"item "*) RTJ_ITEMS+="${l#item }"$'\n' ;;
		"error "*) RTJ_ERR=${l#error } ;;
		"id "*) RTJ_ID=${l#id } ;;
		esac
	done <<< "$RTJ_OUT"
	if [ "$b" != "$cb" ]; then RTJ_ERR="the phone's boot is '${b:-unreadable}', not $cb"; RTJ_STATE=boot-changed; return 0; fi
	case "$RTJ_STATE" in clear|dispatched|reboot-happened|reboot-pending|dead|running|unfinished|damaged|uninitialized) ;; *) RTJ_STATE=unreadable; return 1 ;; esac
	if [ -n "$RTJ_ITEMS" ]; then read -r RTJ_WID RTJ_WOP RTJ_WKIND _ <<< "$RTJ_ITEMS"; fi
	return 0
}
# Make the journal ready on boot $1: wait (bounded) for a running op, close a dead one (abandon)
# and confirm a reboot of an earlier boot. $2: write (default: an open dispatch fences), restore
# (an open dispatch is left for the restore to cancel) or reboot-system (a reboot requested on
# this boot is allowed). 0 ready; 2 fenced (RTJ_WHY, RTJ_FENCED=1).
rtj_ready() { RTJ_FENCED=0; _rtj_ready "$@" || { RTJ_FENCED=1; return 2; }; }
_rtj_ready() {
	local cb=$1 mode=${2:-write} dl=$((SECONDS + RTJ_OPWAIT)) id op kind b p
	RTJ_WHY=
	while :; do
		rtj_state "$cb" || { RTJ_WHY="the phone journal could not be read (no complete answer from rt-op.sh)"; return 2; }
		case $RTJ_STATE in
		damaged) RTJ_WHY="the phone journal is damaged ($RTJ_ERR): manual recovery (run sheet)"; return 2 ;;
		uninitialized) RTJ_WHY="the phone journal is not initialized (restore-after-hang.sh --init-journal, run sheet)"; return 2 ;;
		boot-changed) RTJ_WHY="$RTJ_ERR"; return 2 ;;
		unfinished) RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP started on an earlier boot without an end: possibly armed"; return 2 ;;
		running)
			[ "$SECONDS" -ge "$dl" ] && { RTJ_WHY="$RTJ_WID $RTJ_WOP is still running"; return 2; }
			sleep "$RTJ_POLL" ;;
		dead)
			while read -r id op kind b p; do
				[ "$kind" = dead ] || continue
				log "journal: $id $op started and its writer is gone: closing it (abandoned)"
				rtj_admin abandon "$id" "$cb" || { RTJ_WHY="$id could not be closed ($(tr '\n' ' ' <<< "$RTJ_OUT"))"; return 2; }
			done <<< "$RTJ_ITEMS" ;;
		reboot-happened)
			log "journal: a reboot requested on an earlier boot happened (now $cb): confirming it"
			rtj_admin confirm "$cb" || { RTJ_WHY="the earlier reboot could not be confirmed"; return 2; } ;;
		reboot-pending)
			[ "$mode" = reboot-system ] && return 0
			RTJ_WHY="the journal shows reboot $RTJ_WID requested on this boot: only a new boot ends it"; return 2 ;;
		dispatched)
			[ "$mode" = restore ] && return 0
			RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP dispatched on this boot without a start: it may still start (a restore cancels it)"; return 2 ;;
		clear) return 0 ;;
		*) RTJ_WHY="the phone journal state is '$RTJ_STATE'"; return 2 ;;
		esac
	done
}
# rtj_dispatch <op> <id> <boot> <mode> [<src> <sha256>]: one op, journaled ("dispatch") before
# its launch, run by rt-op.sh exec. 0: done and verified (rtj_verify: fenced, with this side's
# own read-back) (RTJ_SHA); 1 failed or cancelled (RTJ_FAIL), or (R17b) done but answered as not
# verified: another op dispatched or open, or RECOVERY not the hash written (RTJ_FAIL=unverified,
# RTJ_WHY), or (R17b, A2) its worker was refused while the op was still only dispatched
# (RTJ_FAIL=rejected-<reason>: nothing will run it; seen at once, not after RTJ_OPWAIT);
# 2 not launched (RTJ_WHY); 3 uncertain: no end within RTJ_OPWAIT, or no checked answer to the
# verification (RTJ_STARTED=1 if it started).
rtj_dispatch() {
	local op=$1 id=$2 cb=$3 mode=$4 src=${5:-} sha=${6:-} dl s vr
	RTJ_SHA=; RTJ_FAIL=; RTJ_STARTED=0; RTJ_LAUNCHED=0; RTJ_WHY=
	rtj_ready "$cb" "$mode" || return 2
	rtj_admin dispatch "$id" "$op" "$cb" || { RTJ_WHY="the dispatch of $id $op could not be journaled ($(tr '\n' ' ' <<< "$RTJ_OUT")); not launched"; return 2; }
	RTJ_LAUNCHED=1
	rtj_adb 30 shell "su -c 'setsid sh $RTJ_OP exec $op $id $cb $src $sha </dev/null >/dev/null 2>&1 &'" >/dev/null 2>&1
	# the client's exit status is not used: only rt-op.sh's journal says what happened
	dl=$((SECONDS + RTJ_OPWAIT))
	while :; do
		if rtj_state "$cb" "$id" && [ -n "$RTJ_ID" ]; then
			read -r _ s rest <<< "$RTJ_ID"
			case "$s" in
			done)
				RTJ_SHA=${rest%% *}; RTJ_STARTED=1
				rtj_verify "$cb" "$RTJ_SHA"; vr=$?
				[ "$vr" = 0 ] && return 0
				RTJ_WHY="$id $op is journaled done ($RTJ_SHA) but not verified: $RTJ_WHY"
				[ "$vr" = 1 ] && { RTJ_FAIL=unverified; return 1; }
				return 3 ;;
			failed) RTJ_FAIL=${rest%% *}; return 1 ;;
			cancelled) RTJ_FAIL=cancelled; return 1 ;;
			abandoned) RTJ_STARTED=1; RTJ_WHY="$id $op was closed as abandoned"; return 3 ;;
			requested) RTJ_STARTED=1; case "$op" in reboot-*) return 0 ;; esac ;;
			started) RTJ_STARTED=1 ;;
			dispatched)	# (R17b, A2) a worker refused (busy...) never runs; nothing else will run this id
				case "$rest" in rejected=0*) ;; *) RTJ_FAIL=rejected-${rest##*last=}; RTJ_WHY="$id $op: its worker was refused ($rest) and nothing else will run it; its dispatch stays open until a restore cancels it"; return 1 ;; esac ;;
			esac
		elif [ "$RTJ_STATE" = boot-changed ]; then
			RTJ_STARTED=1; RTJ_WHY="the phone's boot changed while $id $op ran"; return 3
		fi
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL"
	done
	if [ "$RTJ_STARTED" = 1 ]; then RTJ_WHY="$id $op started but has no end within ${RTJ_OPWAIT}s: it may still act"
	else RTJ_WHY="$id $op has not started within ${RTJ_OPWAIT}s: its dispatch stays open until a restore cancels it"; fi
	return 3
}
# rtj_reboot <op> <id> <boot> <mode>: a reboot op (reboot-recovery / reboot-system), dispatched and
# launched like a write; the phone journals "requested" and issues the reboot itself.
# 0: under way (RTJ_REQ: requested, boot-changed, or no-answer while the transport is gone);
# 1 refused definitely (RTJ_FAIL: failed before the reboot command, cancelled, or (R17b) its
# worker refused while only dispatched: rejected-<reason>). (R17b e) Once "requested", never 1:
# the command may have queued the reboot whatever its exit status;
# 2 not launched (RTJ_WHY); 3 no request within RTJ_OPWAIT (RTJ_STARTED=1 if it started).
rtj_reboot() {
	local op=$1 id=$2 cb=$3 mode=$4 dl s rest
	RTJ_FAIL=; RTJ_STARTED=0; RTJ_REQ=; RTJ_LAUNCHED=0
	rtj_ready "$cb" "$mode" || return 2
	rtj_admin dispatch "$id" "$op" "$cb" || { RTJ_WHY="the dispatch of $id $op could not be journaled ($(tr '\n' ' ' <<< "$RTJ_OUT")); not launched"; return 2; }
	RTJ_LAUNCHED=1
	rtj_adb 30 shell "su -c 'setsid sh $RTJ_OP exec $op $id $cb </dev/null >/dev/null 2>&1 &'" >/dev/null 2>&1
	dl=$((SECONDS + RTJ_OPWAIT))
	while :; do
		if rtj_state "$cb" "$id"; then
			[ "$RTJ_STATE" = boot-changed ] && { RTJ_REQ=boot-changed; return 0; }
			read -r _ s rest <<< "$RTJ_ID"
			case "$s" in
			requested) RTJ_REQ=requested; return 0 ;;
			failed) RTJ_FAIL=${rest%% *}; return 1 ;;
			cancelled) RTJ_FAIL=cancelled; return 1 ;;
			started) RTJ_STARTED=1 ;;
			dispatched)	# (R17b, A2) a worker refused (busy...) never runs; nothing else will run this id
				case "$rest" in rejected=0*) ;; *) RTJ_FAIL=rejected-${rest##*last=}; RTJ_WHY="$id $op: its worker was refused ($rest) and nothing else will run it; its dispatch stays open until a restore cancels it"; return 1 ;; esac ;;
			esac
		elif [ "$(rtj_adb 10 get-state 2>/dev/null | tr -d '\r')" != device ]; then
			RTJ_REQ=no-answer; return 0	# the phone is going down (or gone): the transport watch decides
		fi
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL"
	done
	if [ "$RTJ_STARTED" = 1 ]; then RTJ_WHY="$id $op started but journaled no request within ${RTJ_OPWAIT}s: it may still reboot"
	else RTJ_WHY="$id $op has not started within ${RTJ_OPWAIT}s: its dispatch stays open until a restore cancels it"; fi
	return 3
}
# rtj_final <boot>: 0 if RECOVERY is verified (fenced, rtj_verify) to be the normal image while
# the journal shows nothing dispatched or open (RTJ_HASH = the verified hash)
rtj_final() { rtj_verify "$1" "$RTJ_RESTORE"; }
# The shared restore: RECOVERY back to the normal image, verified. The caller has checked that
# the phone is on 4.9. $1 id prefix, $2 current boot. 0 only when the journal shows nothing open
# and RECOVERY, read after that, is the normal image (RTJ_HASH); 3 otherwise (RTJ_WHY;
# RTJ_UNCERTAIN=1 when a write may still act). An open dispatch is never "nothing to do": a
# restore is written, which cancels it on the phone.
rtj_restore() {
	local pfx=$1 cb=$2 try rc
	RTJ_UNCERTAIN=0
	for try in 1 2 3; do
		rtj_ready "$cb" restore || return 3
		if [ "$RTJ_STATE" = clear ] && rtj_final "$cb"; then RTJ_WHY="RECOVERY is the normal image"; return 0; fi
		[ "$RTJ_STATE" = dispatched ] && log "journal: $(tr '\n' ' ' <<< "${RTJ_ITEMS%$'\n'}") open on this boot: a restore cancels it"
		[ "$(rtj_bright_sha)" = "$RTJ_RESTORE" ] || { RTJ_WHY="$RTJ_BRIGHT is missing or not the normal image; not writing it (restore by hand: Odin bright-recovery.tar)"; return 3; }
		rtj_dispatch restore "$(rtj_nonce "${pfx}r$try")" "$cb" restore "$RTJ_BRIGHT" "$RTJ_RESTORE"; rc=$?
		case $rc in
		0) rtj_final "$cb" && { RTJ_WHY="RECOVERY restored"; return 0; }
		   log "RECOVERY restore attempt $try: done, but not final (journal $RTJ_STATE: $RTJ_WHY)" ;;
		1) log "RECOVERY restore attempt $try failed: $RTJ_FAIL${RTJ_WHY:+ ($RTJ_WHY)}"
		   case $RTJ_FAIL in source-sha|no-source|copy|priv-dir) RTJ_WHY="the restore source was refused on the phone ($RTJ_FAIL)"; return 3 ;; esac ;;
		2) return 3 ;;
		3) [ "$RTJ_STARTED" = 1 ] && { RTJ_UNCERTAIN=1; return 3; }
		   log "RECOVERY restore attempt $try did not start: $RTJ_WHY" ;;
		esac
	done
	rtj_final "$cb" && { RTJ_WHY="RECOVERY restored"; return 0; }
	RTJ_WHY="restore failed 3 times (journal $RTJ_STATE: $RTJ_WHY)"
	return 3
}

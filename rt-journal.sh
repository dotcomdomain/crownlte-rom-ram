# rt-journal.sh (round 17, 17b, 18, 18b, 18c): the PC side of the RECOVERY journal. Sourced (bash) by run-trial.sh,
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
#   unresolved       (R18) nothing open, but a write ended without proof: RECOVERY's content is
#                    unknown until a restore is done or a verification reads the original
#   clear            nothing open
RTJ_OP=/data/local/tmp/rt-op.sh
RTJ_BRIGHT=/data/local/tmp/bright-recovery.img
RTJ_RESTORE=8763860c11a272cb6c341f2fc561e38adb5ea621a16ef7a5b083d9b6d28a8a0e
RTJ_OPWAIT=${RTJ_OPWAIT:-240}	# seconds to wait for an op's end (or a running write)
RTJ_POLL=${RTJ_POLL:-2}
# (R18 S89) an admin call is retried while the phone's lock is busy for longer than the reboot op
# holds it (HOLD 120 s on the phone), and a refused worker is launched again RTJ_RELAUNCH times
RTJ_ADMINWAIT=${RTJ_ADMINWAIT:-200}
RTJ_RELAUNCH=${RTJ_RELAUNCH:-2}
RTJ_BOOTID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
# (R18 S104) RTJ_DEADLINE (a value of $SECONDS, set by the caller): one absolute deadline over
# every wait of this library (readiness, op waits, busy retries, restore attempts); unset: none.
# _rtj_dl <secs>: _RTJ_DL = now + <secs>, capped to RTJ_DEADLINE
_rtj_dl() { _RTJ_DL=$((SECONDS + $1)); [ -n "${RTJ_DEADLINE:-}" ] && [ "$_RTJ_DL" -gt "$RTJ_DEADLINE" ] && _RTJ_DL=$RTJ_DEADLINE; return 0; }
_rtj_late() { [ -n "${RTJ_DEADLINE:-}" ] && [ "$SECONDS" -ge "$RTJ_DEADLINE" ]; }
RTJ_SEQ=0
# (R18 A, R18b P1/P6) the PC-side owner of the phone: one lock per device serial, held by a keeper
# while the outermost tool or any process it started still holds the keeper's pipe (fd 7)
RTJ_OWNER_LOCK=${RTJ_OWNER_LOCK:-/c/Users/Patrick/tools/.rt-owner-PHONE_SERIAL.lock}

# (R18 D) rtj_wait <pid>: wait for a background child, interruptibly: a trapped signal runs its
# handler at once (a deferred one returns here and the wait goes on); the child's own status
rtj_wait() {
	local p=$1 rc r2
	while :; do
		wait "$p"; rc=$?
		[ "$rc" -le 128 ] && return "$rc"
		kill -0 "$p" 2>/dev/null && continue	# interrupted by a handled signal: wait on
		wait "$p" 2>/dev/null; r2=$?
		[ "$r2" = 127 ] && return "$rc"
		return "$r2"
	done
}
# one adb call, at most $1 seconds, TERM then KILL after a grace (2 s); (R18c PS1) never past
# RTJ_DEADLINE: the TERM, the grace and the KILL all fit in the time left (R18b P5); RTJ_S adds
# -s <serial>; (R18 D) run in the background and waited for interruptibly; RTJ_ADBPID = the call in
# flight, RTJ_ADBK its grace (rtj_kill_adb ends and reaps it: an exit never leaves a client).
# (R18c PS2) The client never holds the owner's keeper pipe (fd 7 closed): adb.exe may start the adb
# server, a native process that would otherwise keep the PC owner lock as long as it runs.
rtj_adb() {
	local t=$1 k=2 p rc r; shift
	if [ -n "${RTJ_DEADLINE:-}" ]; then
		r=$((RTJ_DEADLINE - SECONDS - 1))	# leave one tick for SECONDS' whole-second rounding
		if [ "$r" -lt $((t + k)) ]; then [ "$r" -lt 4 ] && k=1; t=$((r - k)); fi
	fi
	[ "$t" -lt 1 ] && return 124
	timeout -k "$k" "$t" "$A" ${RTJ_S:+-s "$RTJ_S"} "$@" 7>&- & p=$!
	RTJ_ADBPID=$p; RTJ_ADBK=$k; rtj_wait "$p"; rc=$?; RTJ_ADBPID=
	return "$rc"
}
# rtj_kill_adb: (R18c PS1) end the call in flight and reap it: TERM to its timeout (which passes it
# on and KILLs the client after its grace), wait for it (bounded), KILL it if it is still there
rtj_kill_adb() {
	local p=${RTJ_ADBPID:-} i
	[ -n "$p" ] || return 0	# keep the PID visible to a signal handler until the client is reaped
	kill -TERM "$p" 2>/dev/null
	for ((i = 0; i < (${RTJ_ADBK:-2} + 2) * 10; i++)); do kill -0 "$p" 2>/dev/null || break; sleep 0.1; done
	kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null
	rtj_wait "$p" 2>/dev/null
	[ "${RTJ_ADBPID:-}" != "$p" ] || RTJ_ADBPID=
	return 0
}
# _rtj_tmp: RTJ_F = a private temp file of this shell (the long calls write there, not into $(...),
# so that the calling shell stays interruptible)
_rtj_tmp() { [ -n "${RTJ_TMPD:-}" ] && [ -d "$RTJ_TMPD" ] || RTJ_TMPD=$(mktemp -d "${TMPDIR:-/tmp}/rtj.XXXXXXXX"); RTJ_F=$RTJ_TMPD/out.${BASHPID:-$$}; }
rtj_cleanup() { [ -n "${RTJ_TMPD:-}" ] && [ -d "$RTJ_TMPD" ] && rm -rf "$RTJ_TMPD"; RTJ_TMPD=; return 0; }
# (R18 S104) rtj_q <secs> <adb args...>: one bounded adb call through a temp file (the caller stays
# interruptible: no $(...) or pipeline around the adb call): RTJ_Q = its stdout, \r removed;
# RTJ_QE = its stderr; the call's status
rtj_q() {
	local rc
	RTJ_Q=; RTJ_QE=; _rtj_tmp
	rtj_adb "$@" > "$RTJ_F.q" 2> "$RTJ_F.qe"; rc=$?
	RTJ_Q=$(tr -d '\r' < "$RTJ_F.q" 2>/dev/null); RTJ_QE=$(tr -d '\r' < "$RTJ_F.qe" 2>/dev/null)
	return "$rc"
}
# (R18 A, R18b P1/P6) rtj_own <tool>: 0 when this process owns the phone on this PC. The lock is
# flock(2) on RTJ_OWNER_LOCK, held by a KEEPER: a small perl process that takes the lock and then
# reads its stdin, a pipe whose only write end is this tool's fd 7. Every process this tool starts
# inherits fd 7, so the keeper (and the lock) lives exactly as long as the tool or any process it
# started is alive, however they end: the kernel closes the pipe with the last holder, the keeper
# reads EOF and exits, and the lock goes with it. No pid is checked or registered, so no reused pid
# can keep a lock and no handover can slip between an owner's end and its child's check: a child
# started by the owner holds fd 7 from its start. (On Git Bash (Cygwin) a lock left on an
# inherited descriptor was lost once another process locked that descriptor and exited (measured on
# the PC), so the lock is held by a process of its own, which nothing else locks through.)
# A child inherits the ownership with the owner's token (RT_OWNER_TOKEN, exported; the same in
# RTJ_OWNER_LOCK.owner) while it holds fd 7 and the lock is held. (R18c PB1) The token is a fresh
# random nonce of this acquisition, written into the lock record by the keeper itself once it holds
# the lock. The keeper also holds a lock on the token record itself, so a record left by a killed
# keeper gives no ownership even before its replacement publishes a token. 1: another tool owns the phone,
# or the lock cannot be had within 4 s (the keeper of a tool that has just ended lets go at once).
# The keeper ignores INT/HUP/TERM/QUIT (a Ctrl-C reaches the whole terminal group).
# RTJ_OWNED=1 (RTJ_INHERITED=1 for a child); rtj_owner_ok checks later that the lock is still held.
_rtj_lockprobe() {
	perl -MFcntl=:flock -MErrno=EAGAIN,EWOULDBLOCK -e '
		open(my $f, "<", $ARGV[0]) or exit 2;
		-f $f or exit 2;
		exit 0 if flock($f, LOCK_EX | LOCK_NB);
		exit(($! == EAGAIN || $! == EWOULDBLOCK) ? 1 : 2);
	' "${1:-$RTJ_OWNER_LOCK}"
}
_rtj_token_ok() {
	local tok
	[ -n "${RT_OWNER_TOKEN:-}" ] || return 1
	tok=$(cat "$RTJ_OWNER_LOCK.owner" 2>/dev/null) && [ "$tok" = "$RT_OWNER_TOKEN" ] || return 1
	# A keeper only holds the record lock while it holds the main lock. A fresh token on
	# every acquisition brackets this probe with the identity of the keeper we checked.
	_rtj_lockprobe "$RTJ_OWNER_LOCK.owner" 2>/dev/null; [ "$?" = 1 ] || return 1
	tok=$(cat "$RTJ_OWNER_LOCK.owner" 2>/dev/null) && [ "$tok" = "$RT_OWNER_TOKEN" ]	# confirm after the probe
}
_RTJ_KEEPER='use Fcntl qw(:flock);
$SIG{INT} = $SIG{HUP} = $SIG{TERM} = $SIG{QUIT} = $SIG{PIPE} = "IGNORE";
my ($lock, $held, $tok) = @ARGV;
open(my $f, ">>", $lock) or exit 2;
flock($f, LOCK_EX | LOCK_NB) or exit 1;
open(my $o, ">", "$lock.owner") or exit 3;
flock($o, LOCK_EX | LOCK_NB) or exit 3;
my $record = "$tok\n"; (syswrite($o, $record) // 0) == length($record) or exit 3;
open(my $h, ">", $held) or exit 3; print $h "held\n"; close $h;
my $b; while (sysread(STDIN, $b, 4096)) {}
exit 0;'
RTJ_OWNED=0; RTJ_INHERITED=0
rtj_own() {
	local tok dl t
	if [ -n "${RT_OWNER_TOKEN:-}" ]; then
		{ : >&7; } 2>/dev/null || return 1	# it holds the owner's keeper pipe (inherited at its start)
		_rtj_lockprobe 2>/dev/null; [ "$?" = 1 ] || return 1	# held by somebody (a probe error is not "held")
		_rtj_token_ok || return 1
		RTJ_OWNED=1; RTJ_INHERITED=1
		return 0
	fi
	_rtj_tmp; dl=$((SECONDS + 4))
	tok="$1-$$-$RANDOM$RANDOM$RANDOM-$(date +%s)"
	while :; do
		rm -f "$RTJ_TMPD/held"
		exec 7> >(exec perl -e "$_RTJ_KEEPER" "$RTJ_OWNER_LOCK" "$RTJ_TMPD/held" "$tok" > /dev/null 2>&1 5>&- 9>&-)
		RTJ_KEEPER=$!
		while [ ! -s "$RTJ_TMPD/held" ] && kill -0 "$RTJ_KEEPER" 2>/dev/null && [ "$SECONDS" -lt "$dl" ]; do sleep 0.05; done
		[ -s "$RTJ_TMPD/held" ] && break
		exec 7>&-; kill -KILL "$RTJ_KEEPER" 2>/dev/null
		[ "$SECONDS" -lt "$dl" ] || return 1
		sleep 0.2
	done
	RTJ_OWNED=1; RTJ_INHERITED=0	# the keeper holds the lock (from here every exit owes its verdict)
	RT_OWNER_TOKEN=$tok; export RT_OWNER_TOKEN
	t=; read -r t < "$RTJ_OWNER_LOCK.owner" 2>/dev/null; [ "$t" = "$tok" ] || return 1	# the keeper wrote our token
	return 0
}
# rtj_owner_ok: 0 unless this process owned the phone and no longer does: (R18c PB1) the lock must
# be held (a probe error is not "held") and its record must name our token (a replacement keeper
# writes its own). Then nothing more is dispatched (RTJ_WHY)
rtj_owner_ok() {
	[ "${RTJ_OWNED:-0}" = 1 ] || return 0
	local rc
	_rtj_lockprobe 2>/dev/null; rc=$?
	[ "$rc" = 1 ] && _rtj_token_ok && return 0
	if [ "$rc" = 1 ]; then RTJ_WHY="another tool's keeper holds the PC owner lock now: nothing more is sent"
	elif [ "$rc" = 0 ]; then RTJ_WHY="this tool no longer holds the PC owner lock (its keeper ended): nothing more is sent"
	else RTJ_WHY="the PC owner lock cannot be checked (probe error $rc): nothing more is sent"; fi
	return 1
}
# (R18b P2) rtj_no_updater: 0 only when Lineage's own recovery updater is off: the vendor service
# vendor_flash_recovery (install-recovery.sh) rewrites RECOVERY from /vendor/etc/recovery.img on
# persist.vendor.recovery_update=true (vendor_flash_recovery.rc), outside every lock. Read only.
rtj_no_updater() {
	rtj_q 20 shell getprop persist.vendor.recovery_update || { RTJ_WHY="the recovery update setting (persist.vendor.recovery_update) could not be read"; return 1; }
	case "$RTJ_Q" in ''|false|0) return 0 ;; esac
	RTJ_WHY="Lineage's recovery update is enabled (persist.vendor.recovery_update=$RTJ_Q): it rewrites RECOVERY outside every lock; turn it off first"
	return 1
}
# a fresh nonce for every dispatch: <prefix>_<time>_<pid>_<seq>_<random>
rtj_nonce() { RTJ_SEQ=$((RTJ_SEQ + 1)); echo "${1}_$(date +%Y%m%d%H%M%S)_$$_${RTJ_SEQ}_$RANDOM$RANDOM"; }
# rtj_bootv: RTJ_BOOT = the current boot id (empty: unreadable); rtj_boot prints it
rtj_bootv() { RTJ_BOOT=; rtj_q 20 shell cat /proc/sys/kernel/random/boot_id || return 1; [[ $RTJ_Q =~ $RTJ_BOOTID_RE ]] && RTJ_BOOT=$RTJ_Q; [ -n "$RTJ_BOOT" ]; }
rtj_boot() { rtj_bootv && echo "$RTJ_BOOT"; return 0; }
# rtj_hashv <path>: RTJ_HV = its sha256 on the phone, only from a successful call and an exact
# answer; rtj_hash <path> prints it
rtj_hashv() {
	local o
	RTJ_HV=; _rtj_tmp
	rtj_adb 60 shell "su -c 'sha256sum $1'" > "$RTJ_F" 2>/dev/null || return 1
	o=$(cat "$RTJ_F"); o=${o//$'\r'/}
	[[ $o =~ ^([0-9a-f]{64})\ \ (.*)$ ]] && [ "${BASH_REMATCH[2]}" = "$1" ] || return 1
	RTJ_HV=${BASH_REMATCH[1]}
}
rtj_hash() { rtj_hashv "$1" && echo "$RTJ_HV"; }
RTJ_SLOT=/dev/block/by-name/RECOVERY
rtj_recovery_sha() { rtj_hash "$RTJ_SLOT"; }
rtj_bright_sha() { rtj_hash "$RTJ_BRIGHT"; }
# rtj_call <secs> <rt-op.sh args...>: RTJ_OUT = its output, RTJ_RC = rt-op.sh's exit status (a
# refusal exits non-zero); 0 only for a complete answer: the @rtj-end marker, and no timeout or kill
# of the call (status 124 and above)
rtj_call() {
	local t=$1 o; shift
	RTJ_OUT=; _rtj_tmp
	rtj_adb "$t" shell "su -c 'sh $RTJ_OP $*'" > "$RTJ_F" 2>/dev/null; RTJ_RC=$?
	[ "$RTJ_RC" -lt 124 ] || return 1
	o=$(cat "$RTJ_F"); o=${o//$'\r'/}
	[[ $o == *$'\n'"@rtj-end" || $o == "@rtj-end" ]] || return 1
	RTJ_OUT=${o%@rtj-end}
}
# rtj_admin <rt-op.sh args...>: a journal change; retried while rt-op.sh reports its lock busy
rtj_admin() {
	local dl
	_rtj_dl "$RTJ_ADMINWAIT"; dl=$_RTJ_DL
	while :; do
		rtj_call 30 "$@" || return 1
		[[ $RTJ_OUT == *$'\n'busy$'\n'* || $RTJ_OUT == busy$'\n'* ]] || break
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL" & rtj_wait $!
	done
	[ "$RTJ_RC" = 0 ] && [[ $RTJ_OUT == *ok$'\n' ]]	# (R18b P3) "ok" counts only with exit status 0
}
# the local rt-op.sh ($1, POSIX path; $2 the same file as adb.exe must see it) on the phone
rtj_ensure_op() {
	local want
	want=$(sha256sum < "$1" | cut -c1-64)
	rtj_hashv "$RTJ_OP" && [ "$RTJ_HV" = "$want" ] && return 0
	rtj_adb 60 push "$2" "$RTJ_OP" >/dev/null 2>&1
	rtj_hashv "$RTJ_OP" && [ "$RTJ_HV" = "$want" ]
}

# (R17b) _rtj_vcall <boot> <sha256> [<id>]: one rt-op.sh verify (retried while its lock is busy;
# (R18) with an <id> it may resolve an unresolved slot that reads the original).
# 0 verified (RTJ_VGEN: the journal's generation); 1 answered, not verified (RTJ_WHY; RTJ_STATE:
# the journal's state; RTJ_VREC: RECOVERY as rt-op.sh read it); 2 no complete answer.
_rtj_vcall() {
	local l st= gen= rec= res= dl vb=
	_rtj_dl "$RTJ_ADMINWAIT"; dl=$_RTJ_DL
	RTJ_VGEN=; RTJ_VREC=; RTJ_UNRES=0; RTJ_VBOOT=
	while :; do
		rtj_call 90 verify "$1" "$2" ${3:+"$3"} || { RTJ_STATE=unreadable; RTJ_WHY="no complete answer from rt-op.sh verify"; return 2; }
		[[ $RTJ_OUT == *$'\n'busy$'\n'* || $RTJ_OUT == busy$'\n'* ]] || break
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL" & rtj_wait $!
	done
	while IFS= read -r l; do
		case "$l" in
		"state "*) st=${l#state } ;;
		"gen "*) gen=${l#gen } ;;
		"recovery "*) rec=${l#recovery } ;;
		"boot "*) vb=${l#boot } ;;	# (panic r8 A3.4 item 2) BOOT as rt-op.sh read it under the lock
		"slot unresolved "*) RTJ_UNRES=1 ;;
		"resolved "*) RTJ_UNRES=0; log "journal: the unresolved slot was verified as the original (${l#resolved })" ;;
		ok|mismatch|busy|"refused: "*) res=$l ;;
		esac
	done <<< "$RTJ_OUT"
	RTJ_STATE=${st:-unreadable}; RTJ_VREC=$rec; RTJ_VBOOT=$vb
	case "$res" in
	ok) [ "$RTJ_RC" = 0 ] && [ "$st" = clear ] && [ -n "$gen" ] && [[ $rec =~ ^[0-9a-f]{64}$ ]] && [ "$rec" = "$2" ] && { RTJ_VGEN=$gen; return 0; }
	    RTJ_WHY="rt-op.sh verify gave an inconsistent answer"; return 2 ;;
	mismatch) [ "$RTJ_RC" = 3 ] || { RTJ_WHY="rt-op.sh verify answered mismatch with exit status $RTJ_RC"; return 2; }
	    RTJ_WHY="RECOVERY reads back '${rec:-unreadable}' on the phone (not $2)"; return 1 ;;
	busy) RTJ_WHY="the phone's lock stayed busy (an op holds it)"; return 1 ;;
	"refused: "*) RTJ_WHY=${res#refused: }; return 1 ;;
	*) RTJ_WHY="no verdict from rt-op.sh verify"; return 2 ;;
	esac
}
# (R17b) rtj_verify <boot> <sha256> [<id prefix>]: the fenced verification. (R18) With an id
# prefix, each check carries a fresh nonce, so an unresolved slot that reads the original is
# resolved (journaled "verified") by it. 0 only when rt-op.sh verify (under
# its lock: the journal clear, RECOVERY = <sha256>) passes, then this side's own read-back is
# <sha256>, then rt-op.sh verify passes again with the SAME journal generation (so no op was
# dispatched, started or ended around this side's read); RTJ_HASH = the verified hash.
# 1: answered, not verified (RTJ_WHY, RTJ_STATE); 2: no complete or checked answer.
# A journal that changed in between is checked again (3 times at most).
# (panic r8 A3.4 item 2, A6 S4) RTJ_BOOTPIN (set by run-trial.sh in panic mode: the pack's
# daily_boot_sha256): then BOOT, as both rt-op.sh verify calls read it under the lock ("boot"
# line), must be that digest too, checked after RECOVERY; otherwise 1 with RTJ_BOOTBAD=1 (RECOVERY
# itself was verified: RTJ_VREC is its hash).
rtj_verify() {
	local cb=$1 want=$2 pfx=${3:-} g1 rh i rc vb1
	RTJ_HASH=; RTJ_BOOTBAD=0
	for i in 1 2 3; do
		_rtj_vcall "$cb" "$want" ${pfx:+"$(rtj_nonce "$pfx")"}; rc=$?; [ "$rc" = 0 ] || return "$rc"
		g1=$RTJ_VGEN; vb1=$RTJ_VBOOT
		rtj_hashv "$RTJ_SLOT"; rh=$RTJ_HV
		_rtj_vcall "$cb" "$want" ${pfx:+"$(rtj_nonce "$pfx")"}; rc=$?; [ "$rc" = 0 ] || return "$rc"
		if [ "$g1" != "$RTJ_VGEN" ]; then RTJ_WHY="the phone journal changed during the verification"; continue; fi
		[ -n "$rh" ] || { RTJ_WHY="this side's own RECOVERY read-back gave no checked answer"; return 2; }
		[ "$rh" = "$want" ] || { RTJ_VREC=$rh; RTJ_WHY="RECOVERY reads back '$rh' (not $want)"; return 1; }
		if [ -n "${RTJ_BOOTPIN:-}" ] && { [ "$vb1" != "$RTJ_BOOTPIN" ] || [ "$RTJ_VBOOT" != "$RTJ_BOOTPIN" ]; }; then
			RTJ_BOOTBAD=1; RTJ_VREC=$rh
			RTJ_WHY="BOOT reads '${RTJ_VBOOT:-unreadable}' on the phone under its lock, not the daily image $RTJ_BOOTPIN"
			return 1
		fi
		RTJ_HASH=$rh; return 0
	done
	return 1
}

# rtj_state <current boot> [<id>]: RTJ_STATE, RTJ_ITEMS ("<id> <op> <kind> <boot> <pid>" lines),
# RTJ_ERR, RTJ_ID (the id's line), RTJ_WID/RTJ_WOP/RTJ_WKIND (the first item). 1: no answer.
rtj_state() {
	local cb=$1 l b=
	RTJ_STATE=unreadable; RTJ_ITEMS=; RTJ_ERR=; RTJ_ID=; RTJ_WID=; RTJ_WOP=; RTJ_WKIND=; RTJ_UNRES=0; RTJ_LOCK=
	rtj_call 60 state "$cb" ${2:+"$2"} || return 1
	[ "$RTJ_RC" = 0 ] || return 1	# (R18b P3) state always exits 0
	while IFS= read -r l; do
		case "$l" in
		"boot "*) b=${l#boot } ;;
		"state "*) RTJ_STATE=${l#state } ;;
		"item "*) RTJ_ITEMS+="${l#item }"$'\n' ;;
		"error "*) RTJ_ERR=${l#error } ;;
		"id "*) RTJ_ID=${l#id } ;;
		"slot unresolved "*) RTJ_UNRES=1 ;;
		"lock "*) RTJ_LOCK=${l#lock } ;;
		esac
	done <<< "$RTJ_OUT"
	[[ $b =~ $RTJ_BOOTID_RE ]] || { RTJ_ERR="the phone's boot id is unreadable"; return 1; }	# (R18b D3) not a boot change
	if [ "$b" != "$cb" ]; then RTJ_ERR="the phone's boot is '$b', not $cb"; RTJ_STATE=boot-changed; return 0; fi
	case "$RTJ_STATE" in clear|unresolved|dispatched|reboot-happened|reboot-pending|dead|running|unfinished|damaged|uninitialized) ;; *) RTJ_STATE=unreadable; return 1 ;; esac
	if [ -n "$RTJ_ITEMS" ]; then read -r RTJ_WID RTJ_WOP RTJ_WKIND _ <<< "$RTJ_ITEMS"; fi
	return 0
}
# Make the journal ready on boot $1: wait (bounded) for a running op, close a dead one (abandon)
# and confirm a reboot of an earlier boot. $2: write (default: an open dispatch fences), restore
# (an open dispatch is left for the restore to cancel) or reboot-system (a reboot requested on
# this boot and open dispatches are allowed: (R18 S89) the device's own admission rule).
# (R18) An unresolved slot is not an open op: it is ready, and the verification (or the device's
# admission, which refuses a flash or reboot-recovery on it) decides. 0 ready; 2 fenced (RTJ_WHY,
# RTJ_FENCED=1).
rtj_ready() { RTJ_FENCED=0; _rtj_ready "$@" || { RTJ_FENCED=1; return 2; }; }
_rtj_ready() {
	local cb=$1 mode=${2:-write} dl id op kind b p it=0
	_rtj_dl "$RTJ_OPWAIT"; dl=$_RTJ_DL
	RTJ_WHY=
	while :; do
		# (R18 S104) one absolute deadline for every state, not only while a write runs
		[ "$it" -gt 0 ] && [ "$SECONDS" -ge "$dl" ] && { case $RTJ_STATE in running) RTJ_WHY="$RTJ_WID $RTJ_WOP is still running (at the deadline)" ;; *) RTJ_WHY="the phone journal is still '$RTJ_STATE' at the deadline (${RTJ_OPWAIT}s, or the caller's)" ;; esac; return 2; }
		it=$((it + 1))
		rtj_state "$cb" || { RTJ_WHY="the phone journal could not be read (no complete answer from rt-op.sh)"; return 2; }
		case $RTJ_STATE in
		damaged) RTJ_WHY="the phone journal is damaged ($RTJ_ERR): manual recovery (run sheet)"; return 2 ;;
		uninitialized) RTJ_WHY="the phone journal is not initialized (restore-after-hang.sh --init-journal, run sheet)"; return 2 ;;
		boot-changed) RTJ_WHY="$RTJ_ERR"; return 2 ;;
		unfinished) RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP started on an earlier boot without an end: possibly armed"; return 2 ;;
		running)
			[ "$SECONDS" -ge "$dl" ] && { RTJ_WHY="$RTJ_WID $RTJ_WOP is still running"; return 2; }
			sleep "$RTJ_POLL" & rtj_wait $! ;;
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
			[ "$mode" = restore ] || [ "$mode" = reboot-system ] && return 0
			RTJ_WHY="the journal shows $RTJ_WID $RTJ_WOP dispatched on this boot without a start: it may still start (a restore cancels it)"; return 2 ;;
		clear|unresolved) return 0 ;;
		*) RTJ_WHY="the phone journal state is '$RTJ_STATE'"; return 2 ;;
		esac
	done
}
# (R18 S104) _rtj_stopped <where>: a signal is pending (the caller's STOPSIG) and this op is not a
# restore the caller must still run (RTJ_NOSTOP=1): nothing new is dispatched or launched
_rtj_stopped() { [ -n "${STOPSIG:-}" ] && [ "${RTJ_NOSTOP:-0}" != 1 ] || return 1; RTJ_WHY="stopped by a signal $1"; return 0; }
# _rtj_launch "<exec args>": one detached rt-op.sh exec on the phone
_rtj_launch() { rtj_adb 30 shell "su -c 'setsid sh $RTJ_OP exec $1 </dev/null >/dev/null 2>&1 &'" >/dev/null 2>&1 || :; return 0; }
# (R18 S89) _rtj_refused <op> <id> <boot> <src sha> <"rejected=<n> last=<reason>">: the dispatch of
# <id> has not started and its worker was refused (the phone's non-authoritative diagnostics).
# Launched again (RTJ_RELAUNCH times); after that the dispatch is withdrawn under the phone's lock,
# so it can never run: 0 (RTJ_FAIL=rejected-<reason>). 1: go on waiting (relaunched, or the
# withdrawal refused because it started meanwhile).
_rtj_refused() {
	local op=$1 id=$2 cb=$3 args=$4 rest=$5 n
	n=${rest#rejected=}; n=${n%% *}
	[[ $n =~ ^[0-9]+$ ]] && [ "$n" -gt "${_RTJ_SEEN:-0}" ] || return 1
	if [ "${_RTJ_RL:-0}" -lt "$RTJ_RELAUNCH" ]; then
		_RTJ_SEEN=$n; _RTJ_RL=$((${_RTJ_RL:-0} + 1))
		log "journal: the worker of $id $op was refused (${rest#* }): launching it again ($_RTJ_RL of $RTJ_RELAUNCH)"
		_rtj_launch "$op $id $cb${args:+ $args}"
		return 1
	fi
	# (R18b D5) the rejection is used up only by a withdrawal that succeeded: a failed one is tried
	# again at the next poll
	rtj_admin withdraw "$id" "$cb" || return 1
	_RTJ_SEEN=$n
	rx=${rest##*last=}; RTJ_FAIL=rejected-${rx%% *}
	RTJ_WHY="$id $op: its worker was refused ($rest) $((RTJ_RELAUNCH + 1)) times; withdrawn on the phone (it can never run)"
	return 0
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
	RTJ_SHA=; RTJ_FAIL=; RTJ_STARTED=0; RTJ_LAUNCHED=0; RTJ_WHY=; _RTJ_SEEN=0; _RTJ_RL=0
	rtj_owner_ok || return 2
	rtj_ready "$cb" "$mode" || return 2
	_rtj_stopped "before the dispatch of $id $op" && return 2
	rtj_admin dispatch "$id" "$op" "$cb" || { RTJ_WHY="the dispatch of $id $op could not be journaled ($(tr '\n' ' ' <<< "$RTJ_OUT")); not launched"; return 2; }
	_rtj_stopped "after the dispatch of $id $op, before its launch (the dispatch stays open: a restore cancels it)" && return 2
	RTJ_LAUNCHED=1
	_rtj_launch "$op $id $cb $src $sha"
	# the client's exit status is not used: only rt-op.sh's journal says what happened
	_rtj_dl "$RTJ_OPWAIT"; dl=$_RTJ_DL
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
			withdrawn) RTJ_FAIL=withdrawn; return 1 ;;
			unresolved) RTJ_STARTED=1; RTJ_FAIL=unresolved-${rest%% *}	# (R18b D6) ended without proof
				RTJ_WHY="$id $op ended without proof (${rest%% *}): RECOVERY's content is unknown until a restore"; return 1 ;;
			abandoned) RTJ_STARTED=1; RTJ_WHY="$id $op was closed as abandoned"; return 3 ;;
			requested) RTJ_STARTED=1 ;;
			started) RTJ_STARTED=1 ;;
			dispatched) _rtj_refused "$op" "$id" "$cb" "$src $sha" "$rest" && return 1 ;;
			esac
		elif [ "$RTJ_STATE" = boot-changed ]; then
			RTJ_STARTED=1; RTJ_WHY="the phone's boot changed while $id $op ran"; return 3
		fi
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL" & rtj_wait $!
	done
	if [ "$RTJ_STARTED" = 1 ]; then RTJ_WHY="$id $op started but has no end within ${RTJ_OPWAIT}s: it may still act"; return 3; fi
	_rtj_withdraw_late "$op" "$id" "$cb"
}
# _rtj_withdraw_late <op> <id> <boot>: (R18b D5) a dispatch that has not started at the deadline (a
# lost launch, or a worker that died before its diagnostics) is withdrawn under the phone's lock:
# 1 (RTJ_FAIL=withdrawn: it can never run); 3 if the withdrawal is refused (it started meanwhile)
_rtj_withdraw_late() {
	if rtj_admin withdraw "$2" "$3"; then
		RTJ_FAIL=withdrawn; RTJ_WHY="$2 $1 had not started within ${RTJ_OPWAIT}s: withdrawn on the phone (it can never run)"; return 1
	fi
	RTJ_WHY="$2 $1 had not started within ${RTJ_OPWAIT}s and could not be withdrawn: it may still start"
	return 3
}
# rtj_reboot <op> <id> <boot> <mode>: a reboot op (reboot-recovery / reboot-system), dispatched and
# launched like a write; the phone journals "requested" and launches the helper itself.
# 0: confirmed boot change; 4: unconfirmed (helper launched or transport unavailable), watch for a new boot;
# 1 refused definitely (RTJ_FAIL: failed before the reboot command, cancelled, or (R17b) its
# worker refused while only dispatched: rejected-<reason>). (R17b e) Once "requested", never 1:
# the command may have queued the reboot whatever its exit status;
# 2 not launched (RTJ_WHY); 3 no request within RTJ_OPWAIT (RTJ_STARTED=1 if it started).
# (panic r8 A3.4 item 2) <rsha> <bsha>: reboot-recovery with the slot check and the E7 boundary
# (rt-op.sh refuses before "start" with "failed slot-check" or "failed boundary": 1, RTJ_FAIL)
rtj_reboot() {
	local op=$1 id=$2 cb=$3 mode=$4 dl s rest xa=
	[ -n "${5:-}" ] && xa="$5 ${6:-}"
	RTJ_FAIL=; RTJ_STARTED=0; RTJ_REQ=; RTJ_LAUNCHED=0; _RTJ_SEEN=0; _RTJ_RL=0
	rtj_owner_ok || return 2
	rtj_ready "$cb" "$mode" || return 2
	_rtj_stopped "before the dispatch of $id $op" && return 2
	rtj_admin dispatch "$id" "$op" "$cb" || { RTJ_WHY="the dispatch of $id $op could not be journaled ($(tr '\n' ' ' <<< "$RTJ_OUT")); not launched"; return 2; }
	_rtj_stopped "after the dispatch of $id $op, before its launch (the dispatch stays open: a restore cancels it)" && return 2
	RTJ_LAUNCHED=1
	_rtj_launch "$op $id $cb${xa:+ $xa}"
	_rtj_dl "$RTJ_OPWAIT"; dl=$_RTJ_DL
	while :; do
		if rtj_state "$cb" "$id"; then
			[ "$RTJ_STATE" = boot-changed ] && { RTJ_REQ=boot-changed; return 0; }
			read -r _ s rest <<< "$RTJ_ID"
			case "$s" in
			requested) RTJ_STARTED=1
				[[ " $rest " == *" last=reboot-cmd-exec "* ]] && { RTJ_WHY="$id $op: launch failed or helper exited 126/127; the request stays open: a new boot closes it"; return 3; }
				[[ " $rest " == *" launched "* ]] && { RTJ_REQ=launched; return 4; } ;;
			failed) RTJ_FAIL=${rest%% *}; return 1 ;;
			cancelled) RTJ_FAIL=cancelled; return 1 ;;
			withdrawn) RTJ_FAIL=withdrawn; return 1 ;;
			started) RTJ_STARTED=1 ;;
			dispatched) _rtj_refused "$op" "$id" "$cb" "$xa" "$rest" && return 1 ;;
			esac
		elif rtj_q 10 get-state; [ "$RTJ_Q" != device ]; then
			RTJ_REQ=no-answer; return 4	# transport loss is unconfirmed; watch for a new boot
		fi
		[ "$SECONDS" -ge "$dl" ] && break
		sleep "$RTJ_POLL" & rtj_wait $!
	done
	if [ "$RTJ_STARTED" = 1 ]; then RTJ_WHY="$id $op started but no helper launch was seen within ${RTJ_OPWAIT}s: it may still reboot"; return 3; fi
	_rtj_withdraw_late "$op" "$id" "$cb"
}
# rtj_final <boot>: 0 if RECOVERY is verified (fenced, rtj_verify) to be the normal image while
# the journal shows nothing dispatched or open (RTJ_HASH = the verified hash)
rtj_final() { rtj_verify "$1" "$RTJ_RESTORE" fin; }
# The shared restore: RECOVERY back to the normal image, verified. The caller has checked that
# the phone is on 4.9. $1 id prefix, $2 current boot. 0 only when the journal shows nothing open
# and RECOVERY, read after that, is the normal image (RTJ_HASH); 3 otherwise (RTJ_WHY;
# RTJ_UNCERTAIN=1 when a write may still act). An open dispatch is never "nothing to do": a
# restore is written, which cancels it on the phone.
rtj_restore() {
	local pfx=$1 cb=$2 try rc RTJ_NOSTOP=1
	RTJ_UNCERTAIN=0
	for try in 1 2 3; do
		_rtj_late && { RTJ_WHY="the deadline passed before restore attempt $try"; return 3; }
		rtj_ready "$cb" restore || return 3
		if { [ "$RTJ_STATE" = clear ] || [ "$RTJ_STATE" = unresolved ]; } && rtj_final "$cb"; then RTJ_WHY="RECOVERY is the normal image"; return 0; fi
		# (panic r8) RECOVERY verified as the normal image, BOOT not the daily one: nothing to write
		[ "${RTJ_BOOTBAD:-0}" = 1 ] && [ "${RTJ_VREC:-}" = "$RTJ_RESTORE" ] && return 3
		[ "$RTJ_STATE" = dispatched ] && log "journal: $(tr '\n' ' ' <<< "${RTJ_ITEMS%$'\n'}") open on this boot: a restore cancels it"
		rtj_hashv "$RTJ_BRIGHT" && [ "$RTJ_HV" = "$RTJ_RESTORE" ] || { RTJ_WHY="$RTJ_BRIGHT is missing or not the normal image; not writing it (restore by hand: Odin bright-recovery.tar)"; return 3; }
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
# (R18 C) rtj_verdict [<what to do>]: the ONE final verdict of every entry point, printed last.
# (R18c PB2) Once it is decided, HUP/INT/TERM are ignored in the calling shell: the verdict and the
# exit status that follows it are final (the caller only prints and exits after it):
# the fenced verification (rtj_final) on the current boot, after every cleanup. 0: "RECOVERY
# restored (verified <sha256>)"; 3: "RECOVERY MAY BE ARMED: <why> ..." (RTJ_VERDICT_WHY), with
# <what to do> (default: the run sheet's manual restore step).
rtj_verdict() {
	local cb= why= RTJ_NOSTOP=1
	rtj_q 20 shell uname -r
	case "$RTJ_Q" in
	4.9.*) rtj_bootv; cb=$RTJ_BOOT; [ -n "$cb" ] || why="the 4.9 boot id is unreadable" ;;
	*) why="the phone is not reachable on its normal 4.9 system" ;;
	esac
	[ -z "$why" ] && ! rtj_owner_ok && why=$RTJ_WHY
	if [ -z "$why" ] && rtj_final "$cb"; then
		trap '' HUP INT TERM	# (R18c PB2) decided: from here no signal adds a verdict or changes the status
		# (R18b P8) one verdict per invocation: a child that inherited the ownership reports to its
		# owner, whose final verdict follows
		if [ "${RTJ_INHERITED:-0}" = 1 ]; then log "check before handing back: RECOVERY verified ($RTJ_HASH)"
		else log "RECOVERY restored (verified $RTJ_HASH)"; fi
		return 0
	fi
	trap '' HUP INT TERM	# (R18c PB2) decided
	RTJ_VERDICT_WHY=${why:-$RTJ_WHY}
	if [ -z "$why" ] && [ "${RTJ_BOOTBAD:-0}" = 1 ]; then
		# (panic r8 A10.4) RECOVERY reads the normal image; BOOT is not the daily image
		if [ "${RTJ_INHERITED:-0}" = 1 ]; then log "check before handing back: BOOT not verified: $RTJ_VERDICT_WHY (RECOVERY reads the normal image)"
		else log "BOOT IS NOT THE DAILY IMAGE: $RTJ_VERDICT_WHY (RECOVERY reads the normal image ${RTJ_VREC:-}; not verified: Download Mode and Odin daily-boot.tar, run sheet A10.4)"; fi
		return 3
	fi
	if [ "${RTJ_INHERITED:-0}" = 1 ]; then log "check before handing back: RECOVERY not verified: $RTJ_VERDICT_WHY (${1:-the final verdict of the owner follows})"
	else log "RECOVERY MAY BE ARMED: $RTJ_VERDICT_WHY (not verified; ${1:-run sheet \"M1: restore RECOVERY by hand\": restore-after-hang.sh once this tool has exited})"; fi
	return 3
}

#!/system/bin/sh
# rt-op.sh: ONE journaled RECOVERY write, run on the phone (4.9 Lineage, as root), detached:
#   su -c 'setsid sh /data/local/tmp/rt-op.sh <op> <id> <source image> <source sha256> \
#          </dev/null >/dev/null 2>&1 &'
# <op> is flash (the trial image) or restore (the normal image); <id> is unique per operation.
# Journal /data/local/tmp/trial-journal, one line per event, each appended, synced and read back:
#   <id> <op> dispatched <boot_id>     written by the PC (rt-journal.sh) BEFORE it launches this
#                                      script; until a start or an end follows, the dispatch is
#                                      OPEN: this script may still start (round 15, Sol R10 B1)
#   <id> <op> start <pid> <boot_id>    before anything is read or written
#   <id> <op> done <sha256 of RECOVERY>  the write finished (dd conv=fsync, sync) and was read back
#   <id> <op> failed <reason>          nothing written: no-boot, bad-op, bad-sha, busy, journal,
#                                      no-dispatch, stale-boot, duplicate, cancelled, conflict,
#                                      no-source, source-sha; dd: a partial write is possible
#   <id> <op> cancelled <by id>        written by a restore for an earlier open dispatch: that
#                                      dispatch can never start any more
# Serialized by a lock, /data/local/tmp/rt-lock.<boot_id> (mkdir is atomic), holding the writer's
# pid. The name carries the boot id, so a lock left by a writer that died with the phone has no
# effect on a later boot. On the same boot a lock is stale only when its holder pid is gone, as a
# process and as a process group (setsid makes the writer a group leader, so this includes its dd);
# a stale lock is removed under a second lock (<lock>.brk) after re-checking its holder.
# Holding the lock, this script runs only if the journal shows its own dispatch: stamped with this
# boot, nothing else for its id yet, not cancelled, and the newest open dispatch on this boot (a
# flash also needs to be the only one). A restore first cancels every other open dispatch on this
# boot, so a delayed launch of an earlier flash refuses ("failed cancelled") instead of writing.
# Any journal append that cannot be synced and read back stops it before RECOVERY is touched
# ("failed journal", best effort; exit 4). POSIX sh (mksh on the phone, toybox tools).
D=/data/local/tmp
J=/data/local/tmp/trial-journal
T=/dev/block/by-name/RECOVERY
BF=/proc/sys/kernel/random/boot_id
op=$1; id=$2; src=$3; want=$4
HELD=0
# jput <line>: append, sync, read back; 1 if any step fails
jput() { printf '%s\n' "$1" >> "$J" && sync && grep -qxF -- "$1" "$J"; }
rel() { [ "$HELD" = 1 ] || return 0; rm -f "$L/pid"; rmdir "$L" 2>/dev/null; HELD=0; }
# fin <end> <rc>: the end line, then release the lock
fin() { jput "$id $op $1"; rel; exit "$2"; }
# a refusal before the start line (nothing written); the journal may be what failed
no() { printf '%s\n' "$id $op failed $1" >> "$J" 2>/dev/null; sync; rel; exit "$2"; }
alive() { kill -0 "$1" 2>/dev/null || kill -0 -- "-$1" 2>/dev/null; }
bid=$(cat "$BF" 2>/dev/null)
case "$bid" in ''|*[!0-9a-f-]*) L=; no no-boot 2 ;; esac
L=$D/rt-lock.$bid
case "$op" in flash|restore) ;; *) no bad-op 2 ;; esac
case "$want" in *[!0-9a-f]*|'') no bad-sha 2 ;; esac
[ "${#want}" = 64 ] || no bad-sha 2

# ---- the lock ------------------------------------------------------------------------------
take() {
	if mkdir "$L" 2>/dev/null; then
		printf '%s\n' $$ > "$L/pid" && { HELD=1; return 0; }
		rm -f "$L/pid"; rmdir "$L" 2>/dev/null; return 1
	fi
	lh=$(cat "$L/pid" 2>/dev/null)
	case "$lh" in ''|*[!0-9]*) return 1 ;; esac	# being taken, or no holder recorded: busy
	alive "$lh" && return 1
	mkdir "$L.brk" 2>/dev/null || return 1
	if [ "$(cat "$L/pid" 2>/dev/null)" = "$lh" ] && ! alive "$lh"; then rm -f "$L/pid"; rmdir "$L" 2>/dev/null; fi
	rmdir "$L.brk"
	mkdir "$L" 2>/dev/null || return 1
	printf '%s\n' $$ > "$L/pid" && { HELD=1; return 0; }
	rm -f "$L/pid"; rmdir "$L" 2>/dev/null; return 1
}
take || no busy 3
# locks of earlier boots are left-overs (no process of an earlier boot runs)
for d in "$D"/rt-lock.*; do
	case "$d" in "$L"|"$L.brk") continue ;; esac
	[ -d "$d" ] || continue
	rm -f "$d/pid"; rmdir "$d" 2>/dev/null
done

# ---- may this dispatch still run? ----------------------------------------------------------
# mine: 0 no dispatch line, 1 dispatched on this boot, 2 on another boot, 3 started or ended
# already, 4 cancelled. OPEN: the other open dispatches on this boot, as <id>/<op>:B (before
# mine) or :A (after mine).
drop() { r=; k=$1; shift; for x; do [ "${x%:?}" = "$k" ] || r="$r $x"; done; OPEN=$r; }
mine=0; OPEN=
while read -r jid jop jev ja jb; do
	case "$jop" in flash|restore) ;; *) continue ;; esac
	k=$jid/$jop
	case "$jev" in
	dispatched)
		if [ "$k" = "$id/$op" ]; then
			if [ "$mine" = 0 ]; then if [ "$ja" = "$bid" ]; then mine=1; else mine=2; fi; fi
		elif [ "$ja" = "$bid" ]; then
			if [ "$mine" = 0 ]; then OPEN="$OPEN $k:B"; else OPEN="$OPEN $k:A"; fi
		fi ;;
	cancelled) if [ "$k" = "$id/$op" ]; then mine=4; else drop "$k" $OPEN; fi ;;
	start|done|failed|abandoned) if [ "$k" = "$id/$op" ]; then [ "$mine" = 4 ] || mine=3; else drop "$k" $OPEN; fi ;;
	esac
done < "$J"
case $mine in
0) no no-dispatch 3 ;;
2) no stale-boot 3 ;;
3) no duplicate 3 ;;
4) no cancelled 3 ;;
esac
case "$OPEN" in *:A*) no cancelled 3 ;; esac	# a newer dispatch supersedes this one
if [ -n "$OPEN" ]; then
	[ "$op" = restore ] || no conflict 3
	for x in $OPEN; do
		x=${x%:?}
		jput "${x%/*} ${x#*/} cancelled $id" || no journal 4
	done
fi

# ---- the write -----------------------------------------------------------------------------
jput "$id $op start $$ $bid" || no journal 4
[ -f "$src" ] || fin "failed no-source" 1
have=$(sha256sum "$src" | cut -c1-64)
[ "$have" = "$want" ] || fin "failed source-sha" 1
dd if="$src" of="$T" bs=4194304 conv=fsync 2>/dev/null || fin "failed dd" 1
sync
got=$(sha256sum "$T" | cut -c1-64)
fin "done $got" 0

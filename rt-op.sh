#!/system/bin/sh
# rt-op.sh: ONE journaled RECOVERY write, run on the phone (4.9 Lineage, as root), detached:
#   su -c 'setsid sh /data/local/tmp/rt-op.sh <op> <id> <source image> <source sha256> \
#          </dev/null >/dev/null 2>&1 &'
# <op> is flash (the trial image) or restore (the normal image); <id> is unique per operation.
# Journal /data/local/tmp/trial-journal, one line per event, each followed by sync:
#   <id> <op> start <pid> <boot_id>        before anything is read or written
#   <id> <op> done <sha256 of RECOVERY>    the write finished (dd conv=fsync, sync) and was read back
#   <id> <op> failed <reason>              no-source / source-sha (nothing written), dd (partial
#                                          write possible), busy (another rt-op runs; nothing
#                                          written, and no start line), bad-op / bad-sha
# The PC never trusts its adb client's exit status for a write: it waits for this script's
# done/failed line (rt-journal.sh). The pid in the start line is also the process group of the
# writer and its dd (setsid), so the PC can tell, on the same boot, whether anything of a writer
# is still running (kill -0 on the pid and on the group). POSIX sh (mksh on the phone).
J=/data/local/tmp/trial-journal
PIDF=/data/local/tmp/rt-op.pid
T=/dev/block/by-name/RECOVERY
op=$1; id=$2; src=$3; want=$4
# another writer still running (its shell, or anything in its process group such as its dd:
# setsid makes the writer a process-group leader): refuse without touching anything
if [ -f "$PIDF" ]; then
	other=$(cat "$PIDF" 2>/dev/null)
	if [ -n "$other" ] && { kill -0 "$other" 2>/dev/null || kill -0 -- "-$other" 2>/dev/null; }; then
		echo "$id $op failed busy" >> "$J"; sync; exit 3
	fi
fi
bid=$(cat /proc/sys/kernel/random/boot_id)
echo $$ > "$PIDF"
echo "$id $op start $$ $bid" >> "$J"; sync
fin() { echo "$id $op $1" >> "$J"; sync; rm -f "$PIDF"; exit "$2"; }
case "$op" in flash|restore) ;; *) fin "failed bad-op" 2 ;; esac
case "$want" in *[!0-9a-f]*|'') fin "failed bad-sha" 2 ;; esac
[ "${#want}" = 64 ] || fin "failed bad-sha" 2
[ -f "$src" ] || fin "failed no-source" 1
have=$(sha256sum "$src" | cut -c1-64)
[ "$have" = "$want" ] || fin "failed source-sha" 1
dd if="$src" of="$T" bs=4194304 conv=fsync 2>/dev/null || fin "failed dd" 1
sync
got=$(sha256sum "$T" | cut -c1-64)
fin "done $got" 0

#!/system/bin/sh
# crownlte ROM-in-RAM, MODEM=m0|m1 builds: modem trial checks, run by
# init.diag.rc (as root, su domain). Metadata only: no EFS, NV or CP byte
# is read or printed (sizes, modes, mount flags, states and line counts
# only), per owner D2-D4.
#   modem-check.sh boot|late m0|m1   once Lineage has booted / 300 s later:
#                                    PASS or FAIL <n> (RUN-SHEET section modem)
#   modem-check.sh nv m1             M1 NV watch: exits 1 (the rc service
#                                    then ends M1) on an NV fallback line
# Checks (kernel Documentation/crownlte/modem-1.md sections 9 and 10):
#   - /mnt/vendor/efs and /efs are the same read-only loop ext4 mount (the
#     PID1 RAM copy), the loop block device is read-only, and creating a
#     file or a directory on each fails with EROFS;
#   - nv_data.bin and factory.prop exist (size only);
#   - ds_detect 2, ro.vendor.multisim.simslotcount 2, 11 nodes, 8 rmnet;
#   - m0: by-name/RADIO absent, modem_state OFFLINE;
#   - m1: by-name/RADIO a read-only 0440 root:radio block node, modem_state
#     ONLINE at "late";
#   - both: no rild/cbd line of an NV restore, rebuild or default-NV path
#     in logcat or kmsg (counted, never printed).
P=/mnt/vendor/efs
STAGE=${1:-boot}
MODEM=${2:-}
log() { echo "<6>crownlte-romram: modem-check[$STAGE] $1" > /dev/kmsg; }
fail=0
bad() { log "FAIL $1"; fail=$((fail + 1)); }

# rild (libsec-ril-impl.so Nv::*) and cbd (check_nv_file, create_empty_nv)
# lines of the NV restore / rebuild / default-NV paths (modem-1.md section 10)
NV_FALLBACK='Create default Nv data|Create Def Nv failed|Def Nv restored|Nv restored|NvBackup rebuilt|check sum NvDataPath invalid|Nv checksum fail|No valid backup data|RFS_NV_RESTORE|IMEI_CERT_FAIL|create default NV|default nv file create fail|create NV\(|create_empty_nv|ERR! NV\(|nv not exist|EFS filesystem error'
nv_hits() {
  a=$(logcat -d -b all 2>/dev/null | grep -cE "$NV_FALLBACK")
  k=$(dmesg 2>/dev/null | grep -cE "$NV_FALLBACK")
  echo $((${a:-0} + ${k:-0}))
}

case "$MODEM" in
  m0|m1) ;;
  *) log "FAIL unknown modem stage '$MODEM'"; exit 1 ;;
esac

if [ "$STAGE" = nv ]; then
  # M1 NV watch: every 30 s until the 600 s deadline
  i=0
  while [ $i -lt 18 ]; do
    n=$(nv_hits)
    if [ "$n" != 0 ]; then
      log "FAIL NV fallback path seen ($n lines): M1 stops now (modem-1.md section 10)"
      exit 1
    fi
    sleep 30
    i=$((i + 1))
  done
  log "ok no NV fallback line in 540 s"
  exit 0
fi

# the last /proc/self/mounts line for a mount point: "dev type opts"
mnt_line() {
  l=
  while read -r dev mp ty op rest; do
    [ "$mp" = "$1" ] && l="$dev $ty $op"
  done < /proc/self/mounts
  echo "$l"
}
E1=$(mnt_line $P)
E2=$(mnt_line /efs)
log "mount $P: $E1"
log "mount /efs: $E2"
for l in "$E1" "$E2"; do
  case "$l" in
    /dev/block/loop[0-9]*" ext4 ro,"*|/dev/loop[0-9]*" ext4 ro,"*|/dev/block/loop[0-9]*" ext4 ro"|/dev/loop[0-9]*" ext4 ro") ;;
    *) bad "EFS mount is not a read-only loop ext4: '$l'" ;;
  esac
done
D1=${E1%% *}
D2=${E2%% *}
[ -n "$D1" ] && [ "$D1" = "$D2" ] || bad "/efs ($D2) and $P ($D1) are not the same loop device"
S1=$(stat -c %d "$P/." 2>/dev/null)
S2=$(stat -c %d /efs/. 2>/dev/null)
[ -n "$S1" ] && [ "$S1" = "$S2" ] || bad "/efs and $P are not the same file system"
LP=${D1##*/}
case "$LP" in
  loop[0-9]*)
    [ "$(cat /sys/block/$LP/ro 2>/dev/null)" = 1 ] || bad "$LP is not a read-only block device"
    log "$LP: ro=$(cat /sys/block/$LP/ro 2>&1) backing=$(cat /sys/block/$LP/loop/backing_file 2>&1)" ;;
  *) bad "no loop device behind $P" ;;
esac
for m in "$P" /efs; do
  T=$m/.crownlte-modem-ro-test
  if err=$( (: > "$T") 2>&1 ); then
    rm -f "$T"; bad "a file could be created in $m"
  else
    case "$err" in
      *"Read-only file system"*) log "ok create in $m refused: EROFS" ;;
      *) bad "create in $m failed without EROFS" ;;
    esac
  fi
  if err=$(mkdir "$T.d" 2>&1); then
    rmdir "$T.d"; bad "a directory could be created in $m"
  else
    case "$err" in
      *"Read-only file system"*) log "ok mkdir in $m refused: EROFS" ;;
      *) bad "mkdir in $m failed without EROFS" ;;
    esac
  fi
done
for f in factory.prop nv_data.bin; do
  if [ -f "$P/$f" ]; then
    log "ok $P/$f present, $(stat -c '%s bytes, mode %a %U:%G' "$P/$f")"
  else
    bad "$P/$f missing"
  fi
done

DS=$(cat /sys/module/modem_ctrl_ss310ap/parameters/ds_detect 2>&1)
SC=$(getprop ro.vendor.multisim.simslotcount)
MS=$(cat /sys/devices/platform/10000.mif_pdata/modem_state 2>&1)
RM=$(ls /sys/class/net | grep -c '^rmnet')
log "ds_detect=$DS simslotcount=$SC"
log "modem_state=$MS"
log "rmnet: $RM interfaces"
[ "$DS" = 2 ] || bad "ds_detect '$DS' != 2"
[ "$SC" = 2 ] || bad "simslotcount '$SC' != 2"
[ "$RM" = 8 ] || bad "rmnet count $RM != 8"
for n in umts_boot0 umts_ipc0 umts_ipc1 umts_rfs0 umts_ramdump0 umts_csd umts_router umts_dm0 umts_cass multipdp multipdp_hiprio; do
  [ -c /dev/$n ] || bad "/dev/$n missing"
done
log "nodes: $(ls -l /dev/umts_* /dev/multipdp* 2>&1 | awk '{print $1, $3, $4, $NF}' | tr '\n' ';')"
log "services: cbd=$(getprop init.svc.cpboot-daemon) rild=$(getprop init.svc.vendor.ril-daemon)$(getprop init.svc.ril-daemon) restarts cbd=$(getprop init.svc_debug.cpboot-daemon.restarts)"

R=/dev/block/platform/11120000.ufs/by-name/RADIO
case "$MODEM" in
  m0)
    if [ -e "$R" ]; then bad "by-name/RADIO exists in M0"; else log "by-name/RADIO: absent"; fi
    [ "$MS" = OFFLINE ] || bad "modem_state '$MS' != OFFLINE"
    ;;
  m1)
    if [ -b "$R" ]; then
      RS=$(stat -c '%a %U:%G' "$R")
      RO=$(blockdev --getro "$R" 2>/dev/null)
      log "by-name/RADIO: block node $(stat -c '%t:%T' "$R") mode $RS, $(blockdev --getsize64 "$R" 2>/dev/null) bytes, ro=$RO"
      [ "$RS" = "440 root:radio" ] || bad "by-name/RADIO mode/owner '$RS' != 440 root:radio"
      [ "$RO" = 1 ] || bad "by-name/RADIO is not read-only"
    else
      bad "by-name/RADIO missing in M1"
    fi
    [ "$STAGE" != late ] || [ "$MS" = ONLINE ] || bad "modem_state '$MS' != ONLINE"
    ;;
esac
N=$(nv_hits)
log "NV fallback lines in logcat/kmsg: $N"
[ "$N" = 0 ] || bad "NV fallback path seen ($N lines)"

if [ $fail = 0 ]; then log "PASS"; else log "FAIL $fail"; fi
exit 0

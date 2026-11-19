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
#     in logcat or kmsg (counted, never printed; a failed or empty capture
#     FAILs, R2 S7).
P=/mnt/vendor/efs
STAGE=${1:-boot}
MODEM=${2:-}
log() { echo "<6>crownlte-romram: modem-check[$STAGE] $1" > /dev/kmsg; }
fail=0
bad() { log "FAIL $1"; fail=$((fail + 1)); }

# rild (libsec-ril-impl.so Nv::*) and cbd (check_nv_file, create_empty_nv)
# lines of the NV restore / rebuild / default-NV paths (modem-1.md section 10)
NV_FALLBACK='Create default Nv data|Create Def Nv failed|Def Nv restored|Nv restored|NvBackup rebuilt|check sum NvDataPath invalid|Nv checksum fail|No valid backup data|RFS_NV_RESTORE|IMEI_CERT_FAIL|create default NV|default nv file create fail|create NV\(|create_empty_nv|ERR! NV\(|nv not exist|EFS filesystem error'
# The captured text stays in shell variables and is only counted, never
# printed. A capture that fails, or that lacks the lines every capture has
# (logcat's "beginning of main" header, this script's own kmsg line), means
# the check is blind: "blind-*" FAILs instead of counting as 0 (R2 S7).
nv_hits() {
  L=$(logcat -d -b all 2>/dev/null) || { echo blind-logcat; return; }
  case "$L" in *"beginning of main"*) ;; *) echo blind-logcat; return ;; esac
  K=$(dmesg 2>/dev/null) || { echo blind-kmsg; return; }
  case "$K" in *"crownlte-romram: modem-check"*) ;; *) echo blind-kmsg; return ;; esac
  a=$(printf '%s\n' "$L" | grep -cE "$NV_FALLBACK")
  k=$(printf '%s\n' "$K" | grep -cE "$NV_FALLBACK")
  [ -n "$a" ] && [ -n "$k" ] || { echo blind-grep; return; }
  echo $((a + k))
}

case "$MODEM" in
  m0|m1) ;;
  *) log "FAIL unknown modem stage '$MODEM'"; exit 1 ;;
esac

# R7 (M0 HW r6): once per boot and stage. After a system_server restart the
# framework sets sys.boot_completed=1 again and init re-runs the action that
# starts these services; the first run is the evidence, a second start only
# says so. The marker is a directory in the RAM /dev (mkdir is atomic).
RAN=/dev/crownlte/.modem-check-$STAGE.ran
if [ -e "$RAN" ]; then
  log "already ran in this boot: second start skipped (framework restart)"
  exit 0
fi
mkdir "$RAN" 2>/dev/null || { log "FAIL cannot record the first run"; exit 1; }

if [ "$STAGE" = nv ]; then
  # M1 NV watch, every 30 s. Detection only: it starts at boot_completed and
  # cannot prevent a first transmission; the NV reference match in PID1
  # (romram-nvref.h) is the barrier. R8 (Sol R3 S22): it polls until the
  # namespace teardown kills it (575 s after PID1 start), so no late
  # fallback line escapes, and every poll logs a numbered line: a PASS needs
  # the start line and a poll within 60 s of the teardown line.
  log "nv watch started (secondary check, every 30 s until the teardown)"
  i=0
  while :; do
    n=$(nv_hits)
    i=$((i + 1))
    case "$n" in
      0) log "nv poll $i: NV fallback lines 0" ;;
      blind*)
        log "FAIL NV watch is blind ($n): M1 stops now"
        exit 1 ;;
      *)
        log "FAIL NV fallback path seen ($n lines): M1 stops now (modem-1.md section 10.1)"
        exit 1 ;;
    esac
    sleep 30
  done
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
case "$N" in
  0) log "NV fallback lines in logcat/kmsg: 0" ;;
  blind*) bad "NV fallback lines cannot be counted ($N)" ;;
  *) bad "NV fallback path seen ($N lines)" ;;
esac

if [ $fail = 0 ]; then log "PASS"; else log "FAIL $fail"; fi
exit 0

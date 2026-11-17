#!/system/bin/sh
# crownlte ROM-in-RAM, MODEM=m0|m1 builds: modem trial checks, run by
# init.diag.rc (as root, su domain) once Lineage has booted, then again
# after the M1 observation window. Metadata only: no EFS, NV or CP byte is
# read or printed (sizes, modes and mount flags only), per owner D2-D4.
#   - /mnt/vendor/efs (and /efs): exactly the read-only loop ext4 RAM copy,
#     a write test that must fail with EROFS;
#   - the files the modem stack needs exist (factory.prop, nv_data.bin):
#     existence and size only;
#   - by-name/RADIO: present (M1) or absent (M0);
#   - ds_detect, ro.vendor.multisim.simslotcount, modem_state, services.
P=/mnt/vendor/efs
STAGE=${1:-boot}
log() { echo "<6>crownlte-romram: modem-check[$STAGE] $1" > /dev/kmsg; }
fail=0
bad() { log "FAIL $1"; fail=$((fail + 1)); }

# mounts at $P and /efs
for m in $P /efs; do
  n=0; line=
  while read -r dev mp ty op rest; do
    [ "$mp" = "$m" ] && { n=$((n + 1)); line="$dev $ty $op"; }
  done < /proc/self/mounts
  log "mount $m: count $n: $line"
  case "$line" in
    /dev/block/loop*" ext4 ro,"*|/dev/loop*" ext4 ro,"*) ;;
    *) [ "$m" = "$P" ] && bad "$m is not the read-only loop ext4 RAM copy" ;;
  esac
done
T=$P/.crownlte-modem-ro-test
if ( : > "$T" ) 2>/dev/null; then
  rm -f "$T"; bad "a file could be created in $P"
else
  log "ok write to $P refused (read-only)"
fi
for f in factory.prop nv_data.bin; do
  if [ -f "$P/$f" ]; then
    log "ok $P/$f present, $(stat -c '%s bytes, mode %a %U:%G' "$P/$f")"
  else
    bad "$P/$f missing"
  fi
done
R=/dev/block/platform/11120000.ufs/by-name/RADIO
if [ -b "$R" ]; then
  log "by-name/RADIO: block node $(stat -c '%t:%T mode %a %U:%G' "$R"), $(blockdev --getsize64 "$R" 2>/dev/null) bytes, ro=$(blockdev --getro "$R" 2>/dev/null)"
else
  log "by-name/RADIO: absent"
fi
log "ds_detect=$(cat /sys/module/modem_ctrl_ss310ap/parameters/ds_detect 2>&1) simslotcount=$(getprop ro.vendor.multisim.simslotcount)"
log "modem_state=$(cat /sys/devices/platform/10000.mif_pdata/modem_state 2>&1)"
log "services: cbd=$(getprop init.svc.cpboot-daemon) rild=$(getprop init.svc.vendor.ril-daemon)$(getprop init.svc.ril-daemon) restarts cbd=$(getprop init.svc_debug.cpboot-daemon.restarts)"
for n in umts_boot0 umts_ipc0 umts_ipc1 umts_rfs0 umts_ramdump0 umts_csd umts_router umts_dm0 umts_cass multipdp multipdp_hiprio; do
  [ -c /dev/$n ] || bad "/dev/$n missing"
done
log "nodes: $(ls -l /dev/umts_* /dev/multipdp* 2>&1 | awk '{print $1, $3, $4, $NF}' | tr '\n' ';')"
log "rmnet: $(ls /sys/class/net | grep -c '^rmnet') interfaces"
if [ $fail = 0 ]; then log "PASS"; else log "FAIL $fail"; fi

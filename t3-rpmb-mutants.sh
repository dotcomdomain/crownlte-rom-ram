#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Mutants of tee-t3-run.c's TEE R1 relay accounting (Sol R1-S2/S3): each one
# weakens one rule and must make t3-rpmb-fixture fail. Run by build.sh from
# the build directory with T3_DEFS set (the runner's -D flags).
set -u
B=$(pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
caught=0; total=0; bad=0
m() {
	total=$((total + 1))
	rm -rf "$t/m"; mkdir "$t/m"
	cp "$B/tee-t3-run.c" "$B/t3-rpmb-fixture.c" "$t/m/"
	if ! python3 -I - "$t/m/tee-t3-run.c" "$2" "$3" <<'PYEOF'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
if s.count(old) != 1:
    sys.exit("anchor count %d: %s" % (s.count(old), old))
open(p, "w").write(s.replace(old, new))
PYEOF
	then echo "MUT $1: NOT APPLIED"; bad=$((bad + 1)); return; fi
	# shellcheck disable=SC2086
	if ! gcc -I"$B" -O1 -w $T3_DEFS "$t/m/t3-rpmb-fixture.c" -o "$t/m/f" 2> "$t/m/cc"; then
		echo "MUT $1: does not compile"; bad=$((bad + 1)); return
	fi
	if "$t/m/f" > "$t/m/log" 2>&1; then
		echo "MUT $1: NOT caught"; bad=$((bad + 1))
	else
		caught=$((caught + 1))
		echo "MUT $1: caught ($(grep -c '^FAIL' "$t/m/log") FAIL lines; $(grep -m1 '^FAIL' "$t/m/log" | cut -c1-80))"
	fi
}
m old-equality-checked-vs-logical '	if (v[K_GOUT_CHK] < v[K_GOUT_SUB] || v[K_GIN_CHK] < v[K_GIN_SUB])' '	if (v[K_GOUT_CHK] != v[K_OUT] || v[K_GIN_CHK] != v[K_IN])'
m no-unsubmitted-check '	if (v[K_GOUT_SUB] < v[K_OUT] || v[K_GIN_SUB] < v[K_IN])
		p |= RP_UNSUBMITTED;' ''
m no-unchecked-check '	if (v[K_GOUT_CHK] < v[K_GOUT_SUB] || v[K_GIN_CHK] < v[K_GIN_SUB])
		p |= RP_UNCHECKED;' ''
m in-unchecked-ignored '	if (v[K_GOUT_CHK] < v[K_GOUT_SUB] || v[K_GIN_CHK] < v[K_GIN_SUB])' '	if (v[K_GOUT_CHK] < v[K_GOUT_SUB])'
m gate-ignores-read-failed '	if (v[K_FAILED])
		p |= RP_READ_FAIL;' ''
m gate-ignores-guard '	if (v[K_GREF])
		p |= RP_GUARD;' ''
m gate-ignores-suspended '	if (v[K_SUSPENDED])
		p |= RP_SUSPENDED;' ''
m gate-total-only '	if (v[K_REFUSED] || sum)' '	if (v[K_REFUSED])'
m no-refusal-sum '	if (sum != v[K_REFUSED])
		p |= RP_REFUSAL_SUM;' ''
m no-negative-check '			p |= RP_NEGATIVE;' '			(void)0;'
m no-logical-check '	if (v[K_OUT] != v[K_SERVED] || v[K_IN] != v[K_OUT])
		p |= RP_LOGICAL;' ''
m no-read-required '	if (!v[K_OK] || v[K_OK] != v[K_SERVED])' '	if (v[K_OK] != v[K_SERVED])'
m prefix-match '		if ((p == buf || p[-1] == '"' '"') && p[kl] == '"'='"') {' '		if (p[kl] == '"'='"') {'
m sum-skips-frame-other '	for (int i = K_WSM_COUNTER; i <= K_FRAME_OTHER; i++)
		sum += v[i];' '	for (int i = K_WSM_COUNTER; i < K_FRAME_OTHER; i++)
		sum += v[i];'
# R1 STOP gate (Sol review R2-S3)
m gate-no-sticky-check '	if (read_text(R1_STICKY, buf, sizeof(buf)) > 0 || !access(R1_STICKY, F_OK)) {' '	if (0) {'
m gate-no-sticky-record '	int fd = open(R1_STICKY, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0600);' '	int fd = -1;'
m gate-ignores-latched '	else if (latched != 0)' '	else if (0)'
m gate-ignores-armed '	else if (stat_field(buf, "armed", &armed) || stat_field(buf, "latched", &latched) || armed != 1)' '	else if (stat_field(buf, "armed", &armed) || stat_field(buf, "latched", &latched))'
m gate-no-kmsg-scan '	else if ((n = r1_fatal_count(log, len, first, sizeof(first))))' '	else if ((n = 0))'
m gate-unreadable-log-ok '	else if (T3_READ_KMSG(&log, &len))' '	else if (T3_READ_KMSG(&log, &len) && 0)'
m gate-no-relay-check '	else if (rpmb_relay_check())
		snprintf(why, sizeof(why), "RPMB relay not clean");' ''
m fatal-drop-check-magic '	"check magic fail",
' ''
m fatal-drop-res32 '	"open session: res 32/",
' ''
m fatal-drop-guard-b5 '	"diagnostic rejects SCSI opcode b5",
' ''
m fatal-armed-line '	"tee r1-stop: LATCHED",' '	"tee r1-stop:",'
m fatal-last-line-lost '		while (j < n && log[j] != '"'"'\n'"'"')
			j++;' '		while (j < n && log[j] != '"'"'\n'"'"')
			j++;
		if (j == n)
			break;'
m end-ignores-latch '	if (r1_stop_end())
		p |= 1u << 31;' ''
m end-ignores-sticky '		T3("FAIL r1-stop sticky: %s", buf[0] ? buf : "(empty)\n");
		bad = 1;' '		T3("FAIL r1-stop sticky: %s", buf[0] ? buf : "(empty)\n");'
if [ $bad -eq 0 ] && [ $caught -eq $total ]; then
	echo "t3 rpmb mutants: PASS ($caught/$total caught)"
else
	echo "t3 rpmb mutants: FAIL ($caught/$total caught, $bad not applied/compiled/caught)"
	exit 1
fi

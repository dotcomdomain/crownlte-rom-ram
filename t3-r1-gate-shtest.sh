#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Shell harness for the R1 gate of templates/tee-t3.sh (Sol review R2-S3):
# the real r1_fatal/r1_gate functions (extracted between their markers),
# with dmesg and the runner mocked:
#  - clean log + runner gate passes: 0;
#  - each fatal line (SWd patterns, MCP 32, guard a2/b5, latch lines): 1,
#    and the runner is not asked;
#  - near misses and the latch's "armed" line: 0;
#  - the runner gate refusing (sticky STOP, kernel latch, late fatal line
#    seen only by the runner's own scan): 1;
#  - a late injection between the shell gate and the launch: the shell gate
#    passed, the launch's own gate (mocked as the runner) refuses.
# Usage: t3-r1-gate-shtest.sh <tee-t3.sh>   (build.sh runs it)
set -u
S=${1:?tee-t3.sh}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
sed -n '/^# --- r1 gate begin ---$/,/^# --- r1 gate end ---$/p' "$S" > "$T/fn.sh"
if ! grep -q '^r1_gate()' "$T/fn.sh" || ! grep -q '^r1_fatal()' "$T/fn.sh"; then
	echo "t3 r1 gate shtest: FAIL (gate functions not found between the markers)"; exit 1
fi
cat > "$T/R" <<EOF
#!/bin/bash
echo "\$*" >> "$T/calls"
# the runner's gate: refuses when told to, or when the log has a fatal line
# the shell scan did not see yet (late injection)
if [ "\$1" = rpmb-gate ] || [ "\$1" = client ]; then
	[ -e "$T/runner_refuses" ] && exit 1
	grep -q 'check magic fail' "$T/kmsg" && exit 1
	exit 0
fi
exit 2
EOF
chmod +x "$T/R"
dmesg() { cat "$T/kmsg"; }
R=$T/R
# shellcheck disable=SC1091
. "$T/fn.sh"
fails=0; n=0
ck() { n=$((n + 1)); if [ "$1" != "$2" ]; then fails=$((fails + 1)); echo "FAIL: $3 (got $1 want $2)"; fi; }
BOOT='<6>[ 7.6] tee r1-stop: armed (samsung,tee-r1-stop): ...
<6>[ 7.7] mcd mcd: mtk|Kinibi boot'
reset() { printf '%s\n' "$BOOT" > "$T/kmsg"; rm -f "$T/runner_refuses" "$T/calls"; }

reset; r1_gate x > /dev/null; ck $? 0 "clean gate"
ck "$(grep -c rpmb-gate "$T/calls")" 1 "clean gate asked the runner once"
while IFS= read -r line; do
	reset; printf '%s\n' "$line" >> "$T/kmsg"
	r1_gate x > /dev/null; ck $? 1 "fatal line: $line"
	ck "$( [ -e "$T/calls" ] && echo asked || echo not-asked)" not-asked "runner asked despite: $line"
done <<'EOF'
<6>[ 9.1] mcd mcd: 7f0|[srpmb] check magic fail
<6>[ 9.1] mcd mcd: 7f0|[srpmb] Initialized magic number to RPMB
<6>[ 9.1] mcd mcd: 7f0|[srpmb] partition ctx loading fail
<6>[ 9.1] mcd mcd: 7f0|[srpmb] RPMB work is out of retry_cnt
<6>[ 9.1] mcd mcd: 7f0|[srpmb] read data error in LDFW F/W
<6>[ 9.1] mcd mcd: 7f0|[srpmb] write error in LDFW F/W
<6>[ 9.1] mcd mcd: 7f1|RPMB: error in CryptoManager F/W
<6>[ 9.1] mcd mcd: 7f1|RPMB: exceed maximum SMC retry count
<3>[ 9.2] mcd mcd: mcp_cmd: open session: res 32/ret -1
<4>[ 9.3] ufshcd 11120000.ufs: diagnostic rejects SCSI opcode b5
<4>[ 9.3] ufshcd 11120000.ufs: diagnostic rejects SCSI opcode a2
<3>[ 9.4] tee r1-stop: LATCHED by mcp: result 32 DOWNGRADE_NOT_AUTHORIZED; every new open ...
<4>[ 9.5] tee r1-stop: refused open-trustlet by crownlte-t3-gk[2] (latched by ...)
<4>[ 9.6] tee r1-stop: trigger rpmb relay: read failed (already latched)
EOF
while IFS= read -r line; do
	reset; printf '%s\n' "$line" >> "$T/kmsg"
	r1_gate x > /dev/null; ck $? 0 "benign line stopped: $line"
done <<'EOF'
<3>[ 9.2] mcd mcd: mcp_cmd: open session: res 3/ret -1
<3>[ 9.2] mcd mcd: mcp_cmd: open session: res 320 x
<6>[ 9.2] tee r1-stop: armed (samsung,tee-r1-stop)
<4>[ 9.3] ufshcd: diagnostic rejects SCSI opcode 2a
<6>[ 9.1] mcd mcd: 7f0|[srpmb] check magic ok
EOF
reset; touch "$T/runner_refuses"; r1_gate x > /dev/null; ck $? 1 "runner gate refusal ignored"
# late injection: the shell gate passed; the line arrives before the launch;
# the launch's own gate (the runner) refuses
reset; r1_gate gatekeeper > /dev/null; ck $? 0 "late injection: shell gate"
printf '%s\n' '<6>[ 9.8] mcd mcd: 7f0|[srpmb] check magic fail' >> "$T/kmsg"
"$R" client 1; ck $? 1 "late injection: launch gate did not refuse"
if [ $fails = 0 ]; then
	echo "t3 r1 gate shtest: PASS ($n checks)"
else
	echo "t3 r1 gate shtest: FAIL ($fails of $n)"; exit 1
fi

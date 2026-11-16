/* SPDX-License-Identifier: GPL-2.0 */
/* Host test of tee-t3-run.c's TEE R1 relay accounting (Sol R1-S2/S3), using
 * the runner's own rpmb_parse(), rpmb_gate_problems() and
 * rpmb_end_problems() on stats lines in the kernel's exact format:
 *  - a clean run, and clean runs with retries/requeues (more validated
 *    attempts and submissions than logical commands) PASS;
 *  - each refusal type, guard refusal, read failure, suspend, unavailable
 *    counter, refusal-sum mismatch, logical mismatch, no read, fewer
 *    submissions than logical commands, a submission without a validated
 *    attempt FAIL with the right problem bit;
 *  - the gate (pre-flight and before every client) accepts a fresh relay
 *    and refuses any refusal, guard refusal, read failure or suspend;
 *  - parsing: missing fields, prefixes (guard_refused vs refused), junk.
 *  - the R1 STOP gate (Sol review R2-S3) on fixture files and a mocked
 *    kernel log: clean passes; a fatal line injected after a passing gate
 *    (the late-injection case) stops the next launch; the STOP is sticky
 *    once the line is gone; a latched, unarmed or unreadable kernel latch,
 *    each fatal pattern, an unreadable log and dirty counters stop it;
 *    near misses and the latch's "armed" line do not; the end verdict
 *    fails on a latch or a sticky STOP.
 * Built and run by build.sh for every T3 stage (t3-rpmb-mutants.sh runs
 * its mutants). */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <sys/stat.h>
/* the gate's inputs: files under a scratch dir, a mocked kernel log */
#define RPMB_DT "fx/dt"
#define RPMB_SYS "fx/sys"
#define R1_STOP_SYS "fx/r1_stop"
#define R1_STICKY "fx/sticky"
static int mock_klog(char **out, size_t *len);
#define T3_READ_KMSG mock_klog
#define main t3_runner_main
#include "tee-t3-run.c"
#undef main

static unsigned long checks, fails;
#define CHECK(c, ...) do { checks++; if (!(c)) { fails++; printf("FAIL %d: ", __LINE__); \
	printf(__VA_ARGS__); printf("\n"); } } while (0)

static char line[1024];

static const char *mock_log;	/* NULL: unreadable */

static int mock_klog(char **out, size_t *len)
{
	if (!mock_log)
		return -1;
	*out = strdup(mock_log);
	*len = strlen(mock_log);
	return *out ? 0 : -1;
}

static void wfile(const char *path, const char *data, size_t n)
{
	FILE *f = fopen(path, "w");

	if (!f || fwrite(data, 1, n, f) != n || fclose(f)) {
		printf("FAIL fixture cannot write %s\n", path);
		exit(2);
	}
}
#define WSTR(p, s) wfile((p), (s), strlen(s))

static const char *mk(const long v[RPMB_NKEYS])
{
	/* the kernel's stats_show() order and spelling */
	snprintf(line, sizeof(line),
		 "irqs=%ld served=%ld reads_ok=%ld reads_failed=%ld out_sent=%ld in_sent=%ld "
		 "refused=%ld wsm_counter=%ld wsm_write=%ld wsm_unknown=%ld read_len=%ld "
		 "frame_key=%ld frame_counter=%ld frame_write=%ld frame_result=%ld "
		 "frame_config=%ld frame_other=%ld suspended=%ld "
		 "guard_out_checked=%ld guard_in_checked=%ld guard_refused=%ld "
		 "guard_out_submitted=%ld guard_in_submitted=%ld\n",
		 v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7], v[8], v[9], v[10], v[11], v[12],
		 v[13], v[14], v[15], v[16], v[17], v[18], v[19], v[20], v[21], v[22]);
	return line;
}

static void clean(long v[RPMB_NKEYS], long n)
{
	memset(v, 0, sizeof(long) * RPMB_NKEYS);
	v[K_IRQS] = v[K_SERVED] = v[K_OK] = v[K_OUT] = v[K_IN] = n;
	v[K_GOUT_CHK] = v[K_GIN_CHK] = v[K_GOUT_SUB] = v[K_GIN_SUB] = n;
}

/* parse the formatted line, then both verdicts */
static void verdict(const long in[RPMB_NKEYS], unsigned *gate, unsigned *end)
{
	long v[RPMB_NKEYS];
	const char *missing = NULL;

	if (rpmb_parse(mk(in), v, &missing)) {
		CHECK(0, "own line does not parse (%s)", missing);
		*gate = *end = ~0u;
		return;
	}
	CHECK(!memcmp(v, in, sizeof(v)), "parse round trip differs");
	*gate = rpmb_gate_problems(v);
	*end = rpmb_end_problems(v);
}

static void expect(const char *what, const long v[RPMB_NKEYS], unsigned want_gate, unsigned want_end)
{
	unsigned g, e;

	verdict(v, &g, &e);
	CHECK(g == want_gate, "%s: gate problems 0x%x, want 0x%x", what, g, want_gate);
	CHECK(e == want_end, "%s: end problems 0x%x, want 0x%x", what, e, want_end);
}

#define BOOT_LOG "<6>[    7.60] tee r1-stop: armed (samsung,tee-r1-stop): a relay refusal ...\n" \
	"<6>[    7.66] tee session-guard: admin-load-driver uuid=ffffffff000000000000000000000001 type=1: allowed\n" \
	"<6>[    7.70] mcd mcd: mtk|Kinibi boot\n" \
	"<6>[    7.71] crownlte-srpmb-ro ufs-srpmb: #3 read addr 0x0010 blocks 1 len 512: ok (status 0xbaba)\n"
static char logbuf[8192];

static void fx_clean(void)
{
	long v[RPMB_NKEYS];
	static const char armed[] = "armed=1 latched=0 triggers=0 refused=0 reason=none\n";

	mkdir("fx", 0700);
	mkdir("fx/dt", 0700);
	mkdir("fx/sys", 0700);
	wfile("fx/dt/compatible", "samsung,ufs-srpmb-ro", sizeof("samsung,ufs-srpmb-ro"));
	wfile("fx/dt/status", "okay", sizeof("okay"));
	wfile("fx/sys/state", "ready\n", 6);
	clean(v, 18);
	mk(v);
	wfile("fx/sys/stats", line, strlen(line));
	wfile("fx/r1_stop", armed, sizeof(armed) - 1);
	unlink("fx/sticky");
	snprintf(logbuf, sizeof(logbuf), "%s", BOOT_LOG);
	mock_log = logbuf;
}

static int sticky(void)
{
	struct stat sb;

	return !stat("fx/sticky", &sb);
}

static void test_r1_gate(void)
{
	static const char *const fatal_lines[] = {
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] check magic fail",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] Initialized magic number to RPMB",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] partition ctx loading fail",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] RPMB work is out of retry_cnt",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] read data error in LDFW F/W",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] write error in LDFW F/W",
		"<6>[ 9.1] mcd mcd: 7f1|RPMB: error in CryptoManager F/W",
		"<6>[ 9.1] mcd mcd: 7f1|RPMB: exceed maximum SMC retry count",
		"<3>[ 9.2] mcd mcd: mcp_cmd: open session: res 32/ret -1",
		"<4>[ 9.3] ufshcd-exynos9810 11120000.ufs: diagnostic rejects SCSI opcode b5",
		"<4>[ 9.3] ufshcd-exynos9810 11120000.ufs: diagnostic rejects SCSI opcode a2",
		"<3>[ 9.4] tee r1-stop: LATCHED by swd log: check magic fail; every new open ...",
		"<4>[ 9.5] tee r1-stop: refused open-trustlet by crownlte-t3-gk[2] (latched by ...)",
		"<4>[ 9.6] tee r1-stop: trigger rpmb relay: read failed (already latched)",
	};
	static const char *const benign[] = {
		"<3>[ 9.2] mcd mcd: mcp_cmd: open session: res 3/ret -1",
		"<3>[ 9.2] mcd mcd: mcp_cmd: open session: res 320 odd",
		"<6>[ 9.2] tee r1-stop: armed (samsung,tee-r1-stop)",
		"<4>[ 9.3] ufshcd: diagnostic rejects SCSI opcode 2a",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] check magic ok",
		"<6>[ 9.1] mcd mcd: 7f0|[srpmb] RPMB partition 3 loaded",
	};
	char buf[512];
	long v[RPMB_NKEYS];

	for (unsigned i = 0; i < sizeof(STAGES) / sizeof(STAGES[0]); i++)
		if (!strcmp(STAGES[i].name, "r1a"))
			st = &STAGES[i];
	CHECK(st && st->rpmb_ro, "no r1a stage");

	/* 1. clean boot log (incl. the latch's armed line): passes */
	fx_clean();
	CHECK(r1_stop_gate("shell gate") == 0 && !sticky(), "clean gate refused");

	/* 2. late injection: the shell gate passed, then a fatal SWd line arrives
	 * before the client launch (the reviewer's case: counters stay clean) */
	fx_clean();
	CHECK(r1_stop_gate("shell gate") == 0, "late injection: shell gate refused");
	snprintf(logbuf, sizeof(logbuf), "%s%s\n", BOOT_LOG, fatal_lines[0]);
	CHECK(r1_stop_gate("client 1 launch") == -1, "late injection: client launch NOT stopped");
	CHECK(sticky(), "late injection: no sticky STOP");
	/* 3. sticky: the line rotated out of the ring, every later gate refuses */
	snprintf(logbuf, sizeof(logbuf), "%s", BOOT_LOG);
	CHECK(r1_stop_gate("client 1 launch") == -1, "sticky STOP forgotten once the line is gone");
	CHECK(do_rpmb_stats("end") == 1, "end verdict passes with a sticky STOP");

	/* 4. kernel latch states */
	fx_clean();
	WSTR("fx/r1_stop", "armed=1 latched=1 triggers=1 refused=0 reason=swd log: check magic fail\n");
	CHECK(r1_stop_gate("client 1 launch") == -1 && sticky(), "latched kernel latch not honoured");
	CHECK(do_rpmb_stats("end") == 1, "end verdict passes with a latched kernel latch");
	fx_clean();
	WSTR("fx/r1_stop", "armed=0 latched=0 triggers=0 refused=0 reason=none\n");
	CHECK(r1_stop_gate("pre-flight") == -1, "unarmed kernel latch accepted");
	fx_clean();
	unlink("fx/r1_stop");
	CHECK(r1_stop_gate("pre-flight") == -1, "missing kernel latch accepted");
	fx_clean();
	WSTR("fx/r1_stop", "garbage\n");
	CHECK(r1_stop_gate("pre-flight") == -1, "garbage kernel latch state accepted");
	/* the kernel latched between the shell gate and the launch */
	fx_clean();
	CHECK(r1_stop_gate("shell gate") == 0, "kernel-latch race: shell gate refused");
	WSTR("fx/r1_stop", "armed=1 latched=1 triggers=1 refused=0 reason=mcp: result 32\n");
	CHECK(r1_stop_gate("client 0 launch") == -1, "kernel latched after the shell gate: launch NOT stopped");

	/* 5. every fatal line alone stops; near misses do not */
	for (unsigned i = 0; i < sizeof(fatal_lines) / sizeof(fatal_lines[0]); i++) {
		fx_clean();
		snprintf(logbuf, sizeof(logbuf), "%s%s\n<6>[ 9.9] later line\n", BOOT_LOG, fatal_lines[i]);
		CHECK(r1_stop_gate("client 0 launch") == -1 && sticky(), "fatal line %u not stopping: %s",
		      i, fatal_lines[i]);
		/* also as the very last line without a newline */
		fx_clean();
		snprintf(logbuf, sizeof(logbuf), "%s%s", BOOT_LOG, fatal_lines[i]);
		CHECK(r1_stop_gate("client 0 launch") == -1, "fatal last line %u not stopping", i);
	}
	for (unsigned i = 0; i < sizeof(benign) / sizeof(benign[0]); i++) {
		fx_clean();
		snprintf(logbuf, sizeof(logbuf), "%s%s\n", BOOT_LOG, benign[i]);
		CHECK(r1_stop_gate("client 0 launch") == 0 && !sticky(), "benign line %u stopped: %s", i, benign[i]);
	}
	/* 6. unreadable kernel log, dirty counters, relay not ready */
	fx_clean();
	mock_log = NULL;
	CHECK(r1_stop_gate("client 0 launch") == -1, "unreadable kernel log accepted");
	fx_clean();
	clean(v, 18);
	v[K_FAILED] = 1;
	v[K_OK] = 17;
	mk(v);
	wfile("fx/sys/stats", line, strlen(line));
	CHECK(r1_stop_gate("client 0 launch") == -1, "read failure accepted by the gate");
	fx_clean();
	WSTR("fx/sys/state", "waiting\n");
	CHECK(r1_stop_gate("pre-flight") == -1, "relay not ready accepted");

	/* 7. clean end verdict */
	fx_clean();
	CHECK(do_rpmb_stats("end") == 0, "clean end verdict failed");
	(void)buf;
	/* scratch files */
	unlink("fx/dt/compatible"); unlink("fx/dt/status"); unlink("fx/sys/state");
	unlink("fx/sys/stats"); unlink("fx/r1_stop"); unlink("fx/sticky");
	rmdir("fx/dt"); rmdir("fx/sys"); rmdir("fx");
}

int main(void)
{
	long v[RPMB_NKEYS];
	char dir[] = "/tmp/t3-r1-fixture-XXXXXX";

	if (!mkdtemp(dir) || chdir(dir)) {
		printf("FAIL fixture scratch dir\n");
		return 2;
	}

	/* fresh relay: the gate passes, the end verdict wants a read */
	clean(v, 0);
	expect("fresh relay", v, 0, RP_NO_READ);
	clean(v, 18);
	expect("clean 18 reads", v, 0, 0);
	/* retries and requeues (Sol R1-S2): extra validated attempts/submissions */
	clean(v, 18);
	v[K_GOUT_CHK] = 21; v[K_GOUT_SUB] = 20; v[K_GIN_CHK] = 19; v[K_GIN_SUB] = 19;
	expect("UNIT ATTENTION retries", v, 0, 0);
	clean(v, 18);
	v[K_GOUT_CHK] = 30; v[K_GIN_CHK] = 25;
	expect("HOST_BUSY requeues (validated, not submitted)", v, 0, 0);

	/* every refusal counter alone (refused total kept consistent) */
	for (int k = K_WSM_COUNTER; k <= K_FRAME_OTHER; k++) {
		clean(v, 18);
		v[k] = 1;
		v[K_REFUSED] = 1;
		expect(RPMB_KEYS[k], v, RP_REFUSED, RP_REFUSED);
		clean(v, 18);
		v[k] = 1;
		expect("type counter without total", v, RP_REFUSED | RP_REFUSAL_SUM, RP_REFUSED | RP_REFUSAL_SUM);
	}
	clean(v, 18);
	v[K_REFUSED] = 2;
	expect("total without type", v, RP_REFUSED | RP_REFUSAL_SUM, RP_REFUSED | RP_REFUSAL_SUM);
	clean(v, 18);
	v[K_GREF] = 1;
	expect("guard refusal", v, RP_GUARD, RP_GUARD);
	/* a failed read: logical counts still OUT == IN only if the IN was sent */
	clean(v, 18);
	v[K_FAILED] = 1; v[K_OK] = 17;
	expect("read failed after IN", v, RP_READ_FAIL, RP_READ_FAIL | RP_NO_READ);
	clean(v, 18);
	v[K_FAILED] = 1; v[K_OK] = 17; v[K_IN] = 17; v[K_GIN_CHK] = 17; v[K_GIN_SUB] = 17;
	expect("read failed at OUT", v, RP_READ_FAIL, RP_READ_FAIL | RP_NO_READ | RP_LOGICAL);
	clean(v, 18);
	v[K_SUSPENDED] = 1;
	expect("suspended", v, RP_SUSPENDED, RP_SUSPENDED);
	clean(v, 18);
	v[K_GOUT_SUB] = -1;
	expect("guard counter unavailable", v, RP_NEGATIVE, RP_NEGATIVE | RP_UNSUBMITTED);
	clean(v, 18);
	v[K_OUT] = 19;
	expect("out_sent > served", v, 0, RP_LOGICAL | RP_UNSUBMITTED);
	clean(v, 18);
	v[K_IN] = 17; v[K_GIN_SUB] = 17; v[K_GIN_CHK] = 17;
	expect("in_sent < out_sent", v, 0, RP_LOGICAL);
	clean(v, 18);
	v[K_OK] = 17;
	expect("reads_ok != served", v, 0, RP_NO_READ);
	clean(v, 18);
	v[K_GOUT_SUB] = 17; v[K_GOUT_CHK] = 17;
	expect("an OUT never submitted", v, 0, RP_UNSUBMITTED);
	clean(v, 18);
	v[K_GIN_SUB] = 17;
	expect("an IN never submitted", v, 0, RP_UNSUBMITTED);
	clean(v, 18);
	v[K_GOUT_CHK] = 17;
	expect("OUT submission without validated attempt", v, 0, RP_UNCHECKED);
	clean(v, 18);
	v[K_GIN_CHK] = 17;
	expect("IN submission without validated attempt", v, 0, RP_UNCHECKED);

	/* parsing */
	{
		long w[RPMB_NKEYS];
		const char *missing = NULL;

		clean(v, 3);
		mk(v);
		line[strlen(line) - 1] = 0;	/* no trailing newline */
		CHECK(!rpmb_parse(line, w, &missing) && !memcmp(v, w, sizeof(w)), "no newline");
		CHECK(rpmb_parse("irqs=1 served=1", w, &missing) && missing, "short line parsed");
		CHECK(rpmb_parse("guard_refused=0 irqs=0", w, &missing) == -1, "partial line parsed");
		/* guard_refused before refused must not satisfy "refused" */
		CHECK(stat_field("guard_refused=7 refused=0", "refused", &w[0]) == 0 && w[0] == 0,
		      "refused taken from guard_refused");
		CHECK(stat_field("guard_refused=7", "refused", &w[0]) == -1, "refused found in guard_refused only");
		CHECK(stat_field("refused=1x", "refused", &w[0]) == -1, "junk after value accepted");
		CHECK(stat_field("refused=", "refused", &w[0]) == -1, "empty value accepted");
		CHECK(stat_field("xrefused=4 refused=5", "refused", &w[0]) == 0 && w[0] == 5, "prefix match");
	}
	test_r1_gate();
	if (!chdir("/"))
		rmdir(dir);
	printf("t3 rpmb fixture: %s (%lu checks, %lu failures)\n", fails ? "FAIL" : "PASS", checks, fails);
	return fails ? 1 : 0;
}

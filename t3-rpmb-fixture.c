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
 * Built and run by build.sh for TEE_T3=r1a|r1b (t3-rpmb-mutants.sh runs
 * its mutants). */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#define main t3_runner_main
#include "tee-t3-run.c"
#undef main

static unsigned long checks, fails;
#define CHECK(c, ...) do { checks++; if (!(c)) { fails++; printf("FAIL %d: ", __LINE__); \
	printf(__VA_ARGS__); printf("\n"); } } while (0)

static char line[1024];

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

int main(void)
{
	long v[RPMB_NKEYS];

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
	printf("t3 rpmb fixture: %s (%lu checks, %lu failures)\n", fails ? "FAIL" : "PASS", checks, fails);
	return fails ? 1 : 0;
}

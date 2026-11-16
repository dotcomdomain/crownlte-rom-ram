// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of romram-sleep-evidence.h (build-45, SLEEP_OK): per-cycle
 * windows from the kernel's counters, the kernel log cross-check and the
 * RTC-wake verdict. Cases (Sol R3 on build-44): one deep cycle woken by the
 * RTC at the deadline (PASS); two sleeps merged into one sampling window; a
 * deep request demoted to s2idle; a missing exit; a missing entry; kmsg
 * loss; short sleeps that must not accumulate; a cycle entered after the
 * container kill; a power-key wake; no RTC event; a cycle still open at the
 * deadline; unreadable counters; a refused suspend. Plus the file reads, the
 * /proc/interrupts lookup and the line lengths (/dev/kmsg: 1024 bytes).
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "romram-sleep-evidence.h"

static int checks, fails;
#define CHECK(c) do { checks++; if (!(c)) { fails++; \
	printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); } } while (0)

/* the newest cycle, writable (rr_newest() is const) */
static struct rr_cycle *newest(struct rr_cycles *s)
{
	return s->n ? &s->ring[(s->n - 1) % RR_RING] : NULL;
}

/* ---------------------------------------------- a simulated kernel ---- */
struct sim {
	struct rr_counters c;
	unsigned long long gap_us, t;		/* t: PID1 time, ms */
	struct rr_cycles s;
	struct rr_kmsg k;
	unsigned long long kts_us;
	unsigned int seq;
};

static void sim_init(struct sim *m)
{
	memset(m, 0, sizeof(*m));
	m->c.ok = 1;
	m->gap_us = 5000;
	m->t = 1000;
	rr_kmsg_init(&m->k);
}

static void klog(struct sim *m, const char *msg)
{
	char rec[256];
	int n = snprintf(rec, sizeof(rec), "6,%u,%llu,-;%s\n", ++m->seq, m->kts_us, msg);

	m->kts_us += 1000;
	rr_kmsg_record(&m->k, rec, (size_t)n);
}

/* the timer child's tick */
static struct rr_cycle *tick(struct sim *m, unsigned long long dt_ms)
{
	struct rr_cycle *y;

	m->t += dt_ms;
	y = rr_cycles_tick(&m->s, &m->c, m->gap_us, m->t);
	if (y) {
		snprintf(y->wake_irq, sizeof(y->wake_irq), "%s", "-");
		snprintf(y->wake_irq_name, sizeof(y->wake_irq_name), "-");
	}
	return y;
}

/* awake for @ms (100 ms ticks) */
static void awake(struct sim *m, unsigned long long ms)
{
	for (unsigned long long i = 0; i < ms / 100; i++)
		tick(m, 100);
}

enum mode { DEEP, DEMOTED, S2IDLE, REFUSED };
/*
 * One pm_suspend(): entry, sleeping @sleep_ms (timekeeping suspended),
 * the wake (@rtc: an RTC alarm event and its resume line), exit, then
 * success++ (pm_suspend_account() runs after the thaw). @ticks_between:
 * whether the timer child gets a tick between the thaw and success++.
 */
static void cycle(struct sim *m, enum mode md, unsigned long long sleep_ms, int rtc,
		  const char *wake_irq_name, int log_entry, int log_exit, int tick_before_success)
{
	if (md == DEEP || md == DEMOTED || md == REFUSED)
		m->c.deep_req++;
	if (md == DEMOTED)
		m->c.demoted++;
	if (log_entry)
		klog(m, md == DEEP || md == REFUSED ? "PM: suspend entry (deep)" : "PM: suspend entry (s2idle)");
	if (md != REFUSED) {
		m->gap_us += sleep_ms * 1000ULL;
		m->t += sleep_ms;		/* BOOTTIME runs on */
	}
	if (rtc) {
		char l[96];

		m->c.rtc++;
		snprintf(l, sizeof(l), "Resume caused by IRQ 123, %s", wake_irq_name);
		klog(m, l);
	} else if (md != REFUSED) {
		char l[96];

		snprintf(l, sizeof(l), "Resume caused by IRQ 456, %s", wake_irq_name);
		klog(m, l);
	}
	if (md == DEEP)
		m->c.slept++;
	else if (md == REFUSED)
		m->c.refused++;
	else
		m->c.s2idle++;
	if (tick_before_success)
		tick(m, 20);			/* thawed: the gap is there, success not yet */
	if (md == REFUSED)
		m->c.fail++;
	else
		m->c.success++;
	if (log_exit)
		klog(m, "PM: suspend exit");
}

static void set_wake(struct sim *m, const char *irq_name)
{
	struct rr_cycle *y = newest(&m->s);

	if (!y)
		return;
	snprintf(y->wake_irq, sizeof(y->wake_irq), "123");
	snprintf(y->wake_irq_name, sizeof(y->wake_irq_name), "%s", irq_name);
	snprintf(y->resume_reason, sizeof(y->resume_reason), "123_%s", irq_name);
}

static const char *verdict(struct sim *m, const char *reason)
{
	static struct rr_sleep_evidence ev;

	memset(&ev, 0, sizeof(ev));
	ev.reason = reason;
	ev.deadline_s = 420;
	ev.kill_ms = 395000;
	ev.kmsg = m->k;
	return rr_ev_verdict(&ev, &m->s);
}

/*
 * The one-boot RTC run: boot, a 180 s deep sleep woken by Power, awake,
 * the second deep sleep from @entry_ms (PID1 time) until the alarm at 420 s.
 */
static void rtc_run(struct sim *m, unsigned long long entry_ms, enum mode second, int rtc,
		    const char *irq_name)
{
	sim_init(m);
	awake(m, 149000);				/* t = 150 s */
	cycle(m, DEEP, 180000, 0, "gpio-keys:_KEY_POWER", 1, 1, 1);
	tick(m, 30);					/* closes cycle 1 */
	set_wake(m, "KEY_POWER");
	awake(m, entry_ms - m->t);			/* to the second entry */
	cycle(m, second, 420000 - entry_ms, rtc, irq_name, 1, 1, 1);
	tick(m, 30);					/* t ~ 420.05 s: closes cycle 2 */
	set_wake(m, irq_name);
}

int main(void)
{
	struct sim m;
	struct rr_cycle *y;
	char v[128], tmpl[] = "/tmp/rr-ev-XXXXXX", *root;
	static char irqbuf[65536], l1[1100], l2[1100];
	struct rr_sleep_evidence ev;

	/* 1. the run that passes */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	y = newest(&m.s);
	CHECK(m.s.n == 2 && y->kind == RR_SINGLE && !strcmp(y->mode, "deep-slept"));
	CHECK(y->gap_us == 55000000ULL && y->d_rtc == 1 && y->d_slept == 1 && y->d_success == 1);
	CHECK(y->t_next - y->gap_us / 1000 <= 365100);
	CHECK(!strcmp(verdict(&m, "deadline"), "PASS"));
	printf("pass case: %s\n", verdict(&m, "deadline"));

	/* 2. two sleeps between two samples: one ambiguous window */
	sim_init(&m);
	awake(&m, 10000);
	cycle(&m, DEEP, 30000, 0, "x", 1, 1, 0);
	cycle(&m, DEEP, 25000, 1, RR_RTC_IRQ_NAME, 1, 1, 0);	/* no tick between them */
	tick(&m, 50);
	y = newest(&m.s);
	CHECK(m.s.n == 1 && y->kind == RR_AMBIGUOUS && !strcmp(y->mode, "merged"));
	CHECK(y->d_success == 2 && y->gap_us == 55000000ULL);
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:last-window-ambiguous"));
	/* the same in the RTC run: the second sleep merged with an earlier one */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	m.s.ring[(m.s.n - 1) % RR_RING].kind = RR_AMBIGUOUS;	/* as produced above */
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:last-window-ambiguous"));

	/* 3. s2idle demotion of the second deep request (the cable, a veto) */
	rtc_run(&m, 365000, DEMOTED, 1, RR_RTC_IRQ_NAME);
	y = newest(&m.s);
	CHECK(y->kind == RR_SINGLE && !strcmp(y->mode, "s2idle") && y->d_demoted == 1);
	CHECK(y->gap_us == 55000000ULL);			/* s2idle grows the gap too */
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:last-cycle-not-deep-slept"));
	CHECK(!strcmp(m.k.last_mode, "s2idle"));

	/* 4. a missing exit (kernel log) */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	m.k.last_exit = 0;
	m.k.open = 1;
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:kmsg-exit-missing"));
	{
		struct rr_kmsg k;

		rr_kmsg_init(&k);
		rr_kmsg_record(&k, "6,1,100,-;PM: suspend entry (deep)", 34);
		CHECK(k.open && !k.last_exit && k.entries == 1 && !strcmp(k.last_mode, "deep"));
	}

	/* 5. a missing entry: the exit without its entry */
	{
		struct rr_kmsg k;

		rr_kmsg_init(&k);
		rr_kmsg_record(&k, "6,1,100,-;PM: suspend entry (deep)", 34);
		rr_kmsg_record(&k, "6,2,200,-;PM: suspend exit", 26);
		rr_kmsg_record(&k, "6,9,900,-;PM: suspend exit", 26);	/* its entry lost */
		CHECK(k.orphan_exit && !k.open);
		rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
		m.k = k;
		CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:kmsg-entry-missing"));
	}

	/* 6. kmsg loss */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	m.k.lost = 1;
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:kmsg-lost"));

	/* 7. short sleeps (< 20 ms) are separate cycles and do not accumulate */
	sim_init(&m);
	awake(&m, 1000);
	for (int i = 0; i < 5; i++) {
		cycle(&m, S2IDLE, 10, 0, "x", 1, 1, 0);
		tick(&m, 100);
		awake(&m, 500);
	}
	CHECK(m.s.n == 5);
	for (unsigned int i = 0; i < RR_RING; i++)
		CHECK(m.s.ring[i].kind == RR_SINGLE && m.s.ring[i].gap_us == 10000ULL);
	cycle(&m, DEEP, 40000, 1, RR_RTC_IRQ_NAME, 1, 1, 0);
	tick(&m, 50);
	y = newest(&m.s);
	CHECK(y->gap_us == 40000000ULL);			/* not 40 s + 5 x 10 ms */
	/* clock-read jitter below RR_GAP_MIN_US slides the base: not counted either */
	for (int i = 0; i < 10; i++) {
		m.gap_us += 1500;
		tick(&m, 100);
	}
	CHECK(!m.s.pending && m.s.n == 6);
	cycle(&m, DEEP, 30000, 1, RR_RTC_IRQ_NAME, 1, 1, 0);
	tick(&m, 50);
	CHECK(newest(&m.s)->gap_us == 30000000ULL);
	/* a gap without a counted pm_suspend() is unexplained when a cycle closes it */
	m.gap_us += 5000000ULL;
	tick(&m, 100);
	CHECK(m.s.pending);
	cycle(&m, DEEP, 30000, 1, RR_RTC_IRQ_NAME, 1, 1, 0);
	tick(&m, 50);
	y = newest(&m.s);
	CHECK(y->gap_us == 35000000ULL && y->kind == RR_AMBIGUOUS && !strcmp(y->mode, "unexplained"));
	/* the gap grows again after the outcome was counted: not one cycle */
	m.c.deep_req++;
	m.gap_us += 30000000ULL;
	m.c.slept++;
	m.c.rtc++;
	tick(&m, 20);					/* pending with its outcome */
	m.gap_us += 9000000ULL;
	tick(&m, 20);
	m.c.success++;
	tick(&m, 20);
	y = newest(&m.s);
	CHECK(y->kind == RR_AMBIGUOUS && !strcmp(y->mode, "unexplained"));
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:last-window-ambiguous"));
	/* the gap seen before any outcome was counted, then a cycle with no gap of its own */
	m.gap_us += 30000000ULL;
	tick(&m, 20);					/* pending, no outcome counted */
	m.c.deep_req++;
	m.c.slept++;
	m.c.rtc++;
	m.c.success++;
	tick(&m, 20);
	y = newest(&m.s);
	CHECK(y->kind == RR_AMBIGUOUS && !strcmp(y->mode, "unexplained"));
	/* counters unreadable for a tick: the open window is kept, not lost */
	sim_init(&m);
	awake(&m, 1000);
	cycle(&m, DEEP, 30000, 1, RR_RTC_IRQ_NAME, 1, 1, 0);
	m.c.ok = 0;
	tick(&m, 100);
	m.c.ok = 1;
	tick(&m, 100);
	y = newest(&m.s);
	CHECK(m.s.n == 1 && y && y->kind == RR_SINGLE && y->gap_us == 30000000ULL);

	/* 8. the second sleep entered after the container kill (400 s) */
	rtc_run(&m, 400000, DEEP, 1, RR_RTC_IRQ_NAME);
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:entered-after-the-container-kill"));
	/* too short: with the 25 s margin the kill check catches it first; alone: */
	rtc_run(&m, 410000, DEEP, 1, RR_RTC_IRQ_NAME);
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:entered-after-the-container-kill"));
	memset(&ev, 0, sizeof(ev));
	ev.reason = "deadline";
	ev.deadline_s = 420;
	ev.kill_ms = 415000;
	ev.kmsg = m.k;
	CHECK(!strcmp(rr_ev_verdict(&ev, &m.s), "INCONCLUSIVE:shorter-than-20s"));
	/* the alarm did not wake it: Power at ~480 s */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	y = newest(&m.s);
	y->t_next += 60000;
	y->gap_us += 60000000ULL;
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:wake-not-at-the-deadline"));
	/* the kernel log's mode and resume IRQ */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	snprintf(m.k.last_mode, sizeof(m.k.last_mode), "s2idle");
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:kmsg-mode-not-deep"));
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	m.k.last_rtc = 0;
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:kmsg-resume-not-s2mps18"));
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	rr_kmsg_init(&m.k);
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:kmsg-entry-missing"));

	/* 9. woken by the power key, 10. no RTC alarm event */
	rtc_run(&m, 365000, DEEP, 0, "gpio-keys:_KEY_POWER");
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:no-rtc-alarm-event"));
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	set_wake(&m, "KEY_POWER");
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:wake-irq-not-s2mps18"));

	/* 11. the deadline cycle still open (thawed, pm_suspend() not returned) */
	sim_init(&m);
	awake(&m, 364000);
	m.c.deep_req++;
	m.gap_us += 55000000ULL;
	m.t += 55000;
	tick(&m, 20);
	CHECK(m.s.pending);
	CHECK(!strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:cycle-still-open"));

	/* 12. unreadable counters: no window, no verdict */
	sim_init(&m);
	m.c.ok = 0;
	awake(&m, 10000);
	CHECK(m.s.n == 0 && !strcmp(verdict(&m, "deadline"), "INCONCLUSIVE:no-cycle"));
	CHECK(!strcmp(verdict(&m, "tick-bound"), "INCONCLUSIVE:not-the-deadline"));

	/* 13. a refused deep cycle: one failed pm_suspend() */
	sim_init(&m);
	awake(&m, 1000);
	cycle(&m, REFUSED, 0, 0, "x", 1, 1, 0);
	tick(&m, 100);
	y = newest(&m.s);
	CHECK(y->kind == RR_SINGLE && !strcmp(y->mode, "deep-refused") && y->d_fail == 1);

	/* classify: the shapes the tick cannot close on its own */
	{
		struct rr_cycle c = { 0 };

		rr_classify(&c);
		CHECK(c.kind == RR_AMBIGUOUS && !strcmp(c.mode, "unexplained"));
		c.d_success = 1;
		c.d_slept = 1;
		c.d_s2idle = 1;
		rr_classify(&c);
		CHECK(c.kind == RR_AMBIGUOUS && !strcmp(c.mode, "inconsistent"));
		c.d_success = 0;
		c.d_fail = 1;				/* one failed call, two outcomes */
		rr_classify(&c);
		CHECK(c.kind == RR_AMBIGUOUS && !strcmp(c.mode, "inconsistent"));
		c.d_s2idle = 0;
		c.d_slept = 0;
		c.d_refused = 1;
		rr_classify(&c);
		CHECK(c.kind == RR_SINGLE && !strcmp(c.mode, "deep-refused"));
		memset(&c, 0, sizeof(c));
		c.d_success = 1;			/* a call with no outcome */
		rr_classify(&c);
		CHECK(c.kind == RR_AMBIGUOUS && !strcmp(c.mode, "inconsistent"));
	}

	/* an RTC event while awake is not the next cycle's */
	sim_init(&m);
	awake(&m, 1000);
	m.c.rtc++;
	awake(&m, 1000);
	cycle(&m, DEEP, 30000, 0, "gpio-keys:_KEY_POWER", 1, 1, 0);
	tick(&m, 100);
	CHECK(newest(&m.s)->d_rtc == 0);

	/* a resume line outside a cycle does not count for the last one */
	{
		struct rr_kmsg k;

		rr_kmsg_init(&k);
		rr_kmsg_record(&k, "6,1,100,-;PM: suspend entry (deep)", 34);
		rr_kmsg_record(&k, "6,2,200,-;Resume caused by IRQ 456, KEY_POWER", 45);
		rr_kmsg_record(&k, "6,3,300,-;PM: suspend exit", 26);
		rr_kmsg_record(&k, "6,4,400,-;Resume caused by IRQ 123, s2mps18-irq", 47);
		CHECK(k.last_exit && !k.last_rtc && !k.open);
		/* an RTC resume in an earlier cycle does not count for the last one */
		rr_kmsg_init(&k);
		rr_kmsg_record(&k, "6,1,100,-;PM: suspend entry (deep)", 34);
		rr_kmsg_record(&k, "6,2,200,-;Resume caused by IRQ 123, s2mps18-irq", 47);
		rr_kmsg_record(&k, "6,3,300,-;PM: suspend exit", 26);
		CHECK(k.last_rtc);
		rr_kmsg_record(&k, "6,4,400,-;PM: suspend entry (deep)", 34);
		rr_kmsg_record(&k, "6,5,500,-;Resume caused by IRQ 456, KEY_POWER", 45);
		rr_kmsg_record(&k, "6,6,600,-;PM: suspend exit", 26);
		CHECK(k.entries == 2 && k.last_exit && !k.last_rtc);
	}

	/* the platform status line */
	{
		struct rr_counters c = { 0 };

		CHECK(!rr_parse_status("deep_requests 4 demoted 1 s2idle 2 slept 3 early 0 aborted 0 refused 0 slept_ms 180000\nvetoes_now\n", &c));
		CHECK(c.deep_req == 4 && c.demoted == 1 && c.s2idle == 2 && c.slept == 3);
		CHECK(rr_parse_status("garbage", &c) == -EINVAL);
	}

	/* files under a fake root, /proc/interrupts */
	root = mkdtemp(tmpl);
	CHECK(root != NULL);
	{
		char p[512];
		const char *files[][2] = {
			{ "/sys/power/suspend_stats/success", "7\n" },
			{ "/sys/power/suspend_stats/fail", "1\n" },
			{ "/sys/devices/platform/exynos9810-sleep/status",
			  "deep_requests 5 demoted 2 s2idle 3 slept 2 early 0 aborted 0 refused 1 slept_ms 1\n" },
			{ "/sys/class/rtc/rtc0/device/power/wakeup_count", "4\n" },
			{ "/sys/power/pm_wakeup_irq", "123\n" },
			{ "/sys/kernel/wakeup_reasons/last_resume_reason", "123 s2mps18-irq\n" },
			{ "/proc/interrupts", " 123:  3  0  gpa0-gpio-bank 1 Level  s2mps18-irq\n" },
		};
		for (size_t i = 0; i < sizeof(files) / sizeof(files[0]); i++) {
			char d[512];
			FILE *f;

			snprintf(p, sizeof(p), "%s%s", root, files[i][0]);
			snprintf(d, sizeof(d), "%s", p);
			for (char *s = d + strlen(root) + 1; *s; s++)
				if (*s == '/') {
					*s = 0;
					mkdir(d, 0755);
					*s = '/';
				}
			f = fopen(p, "w");
			if (!f)
				abort();
			fputs(files[i][1], f);
			fclose(f);
		}
		struct rr_counters c;

		rr_read_counters(root, &c);
		CHECK(c.ok && c.success == 7 && c.fail == 1 && c.slept == 2 && c.refused == 1 && c.rtc == 4);
		struct rr_cycle cy;

		memset(&cy, 0, sizeof(cy));
		rr_cycle_wake(&cy, root, irqbuf, sizeof(irqbuf));
		CHECK(!strcmp(cy.wake_irq, "123") && !strcmp(cy.wake_irq_name, "s2mps18-irq") &&
		      !strcmp(cy.resume_reason, "123_s2mps18-irq"));
		memset(&ev, 0, sizeof(ev));
		rr_ev_collect_stats(&ev, root);
		CHECK(!strcmp(ev.success, "7") && ev.failed_dev[0] == '?');	/* absent file: ?2 */
		snprintf(p, sizeof(p), "%s/sys/devices/platform/exynos9810-sleep/status", root);
		unlink(p);
		rr_read_counters(root, &c);
		CHECK(!c.ok);
	}
	rr_ev_irq_name(" 11: 1 0 GICv3 27 Level arch_timer\n1123: 1 0 gpa2 4 Edge gpio-keys: KEY_POWER\n",
		       "1123", v, sizeof(v));
	CHECK(!strcmp(v, "KEY_POWER"));
	rr_ev_irq_name(" 11: 1 0 GICv3 27 Level arch_timer\n", "1", v, sizeof(v));
	CHECK(!strcmp(v, "-"));
	{
		char cmd[600];

		snprintf(cmd, sizeof(cmd), "rm -rf -- '%s'", root);
		CHECK(system(cmd) == 0);
	}

	/* the lines: the pass case, then the worst case under the kmsg limit */
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	memset(&ev, 0, sizeof(ev));
	ev.reason = "deadline";
	ev.deadline_s = 420;
	ev.kill_ms = 395000;
	ev.elapsed_ms = 420050;
	ev.boot_ms = 425000;
	ev.mono_ms = 190000;
	ev.kmsg = m.k;
	ev.pmsg = -2;
	snprintf(ev.success, sizeof(ev.success), "2");
	snprintf(ev.fail, sizeof(ev.fail), "0");
	snprintf(ev.failed_dev, sizeof(ev.failed_dev), "-");
	snprintf(ev.failed_errno, sizeof(ev.failed_errno), "0");
	snprintf(ev.failed_step, sizeof(ev.failed_step), "-");
	rr_ev_format1(l1, sizeof(l1), &ev, &m.s);
	rr_ev_format2(l2, sizeof(l2), &ev, &m.s);
	printf("%s\n%s\n", l1, l2);
	CHECK(strstr(l1, "verdict=PASS ") && strstr(l1, "single/deep-slept") &&
	      strstr(l1, "irq_name=s2mps18-irq") && strstr(l1, "last_mode=deep") && !strchr(l1, '\n'));
	CHECK(strstr(l2, "older=[single/deep-slept") && !strchr(l2, '\n'));
	for (char *p = l1; *p; p++)
		CHECK(*p >= 0x20 && *p < 0x7f);

	/* The longest lines: every string field full, every number at its maximum. */
	memset(&ev, 0, sizeof(ev));
	ev.reason = "initial-clock-error";
	ev.deadline_s = ~0U;
	ev.kill_ms = ev.elapsed_ms = ev.boot_ms = ~0ULL;
	ev.pmsg = -2147483647;
	ev.kmsg.entries = ev.kmsg.lost = -2147483647;
	memset(ev.kmsg.last_mode, 'm', sizeof(ev.kmsg.last_mode) - 1);
	memset(ev.kmsg.last_entry_s, '9', sizeof(ev.kmsg.last_entry_s) - 1);
	memset(ev.success, '9', sizeof(ev.success) - 1);
	memset(ev.fail, '9', sizeof(ev.fail) - 1);
	memset(ev.failed_dev, 'd', sizeof(ev.failed_dev) - 1);
	memset(ev.failed_errno, '9', sizeof(ev.failed_errno) - 1);
	memset(ev.failed_step, 's', sizeof(ev.failed_step) - 1);
	{
		static struct rr_cycles s;
		static char cyc[2048];

		memset(&s, 0, sizeof(s));
		s.n = ~0U;
		s.sum_gap_us = ~0ULL;
		s.pending = 1;
		for (int i = 0; i < RR_RING; i++) {
			struct rr_cycle *c = &s.ring[i];

			c->kind = RR_AMBIGUOUS;
			c->mode = "inconsistent";
			c->t_prev = c->t_next = c->gap_us = c->d_success = c->d_fail = ~0ULL;
			c->d_deep_req = c->d_demoted = c->d_s2idle = c->d_slept = ~0ULL;
			c->d_early = c->d_aborted = c->d_refused = c->d_rtc = ~0ULL;
			memset(c->wake_irq, '9', sizeof(c->wake_irq) - 1);
			memset(c->wake_irq_name, 'n', sizeof(c->wake_irq_name) - 1);
			memset(c->resume_reason, 'r', sizeof(c->resume_reason) - 1);
		}
		int nc = rr_ev_format_cycle(cyc, sizeof(cyc), &s.ring[0]);
		int n1 = rr_ev_format1(l1, sizeof(l1), &ev, &s);
		int n2 = rr_ev_format2(l2, sizeof(l2), &ev, &s);

		printf("worst-case lengths %d and %d (+ \"<6>\" and newline; /dev/kmsg limit 1024), cycle %d\n",
		       n1, n2, nc);
		CHECK(nc > 0 && nc < 512);			/* rr_ev_format1's cyc[512]: never cut */
		CHECK(n1 > 0 && n1 < RR_LINE_MAX && RR_LINE_MAX + 4 <= 1024);
		CHECK(n2 > 0 && n2 < RR_LINE_MAX);
	}

	printf("romram-sleep-evidence-test: %d checks, %d failures\n", checks, fails);
	return fails ? 1 : 0;
}

// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of romram-sleep-evidence.h (build-45/47, SLEEP_OK): per-cycle
 * windows from the kernel's counters, the kernel log cross-check and the
 * RTC-wake verdict. Cases (Sol R3 on build-44): one deep cycle woken by the
 * RTC at the deadline (PASS); two sleeps merged into one sampling window; a
 * deep request demoted to s2idle; a missing exit; a missing entry; kmsg
 * loss; short sleeps that must not accumulate; a cycle entered after the
 * container kill; a power-key wake; no RTC event; a cycle still open at the
 * deadline; unreadable counters; a refused suspend. Plus the file reads, the
 * /proc/interrupts lookup and the line lengths (/dev/kmsg: 1024 bytes).
 * build-47 (Sol R4 on build-45): every tick goes through rr_clock_sample()
 * on fake clocks; a delayed clock read (Sol's case: 3 ms between MONOTONIC
 * and BOOTTIME, then a valid deep sleep ending at 420 s) and its variants;
 * a transient gap fed past the sampler is dropped once disproven; the RTC
 * verdict uses event_count, with power/wakeup_count counting or not.
 * build-54: rr_timer_wait(): EINTR (the freezer, every suspend attempt)
 * retried and not a tick, other errors fatal, both bounds; timer_eintr=.
 * build-60: rr_fw_path_format() and rr_fw_path_readback_ok(), and the value
 * through a model of the kernel's firmware_class.path set/get (6.12
 * drivers/base/firmware_loader/main.c, 10 entries of 255 bytes) after the
 * bootargs entry, after no entry, and after a longer bootargs list.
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
	int evcheck;	/* events_check_enabled during the cycles (Android wrote wakeup_count) */
};

/*
 * Fake clocks for rr_clock_sample(), read from the sim: BOOTTIME = FK_BOOT0 +
 * PID1 time + the delays so far, MONOTONIC = BOOTTIME - the suspended time.
 * fk_push() queues a delay before each of the next reads (0: none).
 */
#define FK_BOOT0 1000000ULL
static struct sim *fk_sim;
static unsigned long long fk_skew_us, fk_delay[64];
static unsigned int fk_n, fk_head;
static int fk_fail;

static void fk_push(unsigned long long d)
{
	if (fk_n >= sizeof(fk_delay) / sizeof(fk_delay[0]))
		abort();
	fk_delay[fk_n++] = d;
}

static void fk_reset(void)
{
	fk_skew_us = 0;
	fk_n = fk_head = 0;
	fk_fail = 0;
}

static int fake_get(clockid_t id, struct timespec *ts)
{
	unsigned long long boot, v;

	if (fk_fail)
		return -1;
	if (fk_head < fk_n) {
		fk_skew_us += fk_delay[fk_head++];
		if (fk_head == fk_n)
			fk_n = fk_head = 0;
	}
	boot = FK_BOOT0 + fk_sim->t * 1000ULL + fk_skew_us;
	v = id == CLOCK_BOOTTIME ? boot : boot - fk_sim->gap_us;
	ts->tv_sec = (time_t)(v / 1000000ULL);
	ts->tv_nsec = (long)(v % 1000000ULL) * 1000L;
	return 0;
}

static void sim_init(struct sim *m)
{
	memset(m, 0, sizeof(*m));
	m->c.ok = 1;
	m->gap_us = 5000;
	m->t = 1000;
	m->evcheck = 1;
	rr_kmsg_init(&m->k);
	fk_reset();
}

static void klog(struct sim *m, const char *msg)
{
	char rec[256];
	int n = snprintf(rec, sizeof(rec), "6,%u,%llu,-;%s\n", ++m->seq, m->kts_us, msg);

	m->kts_us += 1000;
	rr_kmsg_record(&m->k, rec, (size_t)n);
}

/* the timer child's tick (timer_cycle_tick(): the clock sample, then the counters) */
static struct rr_cycle *tick(struct sim *m, unsigned long long dt_ms)
{
	unsigned long long gap, boot;
	struct rr_cycle *y;

	m->t += dt_ms;
	fk_sim = m;
	if (rr_clock_sample(fake_get, &gap, &boot, &m->s.clock_rejects))
		return NULL;
	y = rr_cycles_tick(&m->s, &m->c, gap, (boot - FK_BOOT0) / 1000ULL);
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

		m->c.rtc_ev += 2;		/* pm_wakeup_event() + rtc_update_irq() */
		if (m->evcheck)
			m->c.rtc_wc += 2;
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
static void rtc_run_at(struct sim *m, unsigned long long entry_ms, enum mode second, int rtc,
		       const char *irq_name, unsigned long long at_ms, const unsigned long long *pat,
		       unsigned int npat)
{
	sim_init(m);
	awake(m, 149000);				/* t = 150 s */
	cycle(m, DEEP, 180000, 0, "gpio-keys:_KEY_POWER", 1, 1, 1);
	tick(m, 30);					/* closes cycle 1 */
	set_wake(m, "KEY_POWER");
	if (npat) {
		awake(m, at_ms - m->t);
		for (unsigned int i = 0; i < npat; i++)
			fk_push(pat[i]);
	}
	awake(m, entry_ms - m->t);			/* to the second entry */
	cycle(m, second, 420000 - entry_ms, rtc, irq_name, 1, 1, 1);
	tick(m, 30);					/* t ~ 420.05 s: closes cycle 2 */
	set_wake(m, irq_name);
}

static void rtc_run(struct sim *m, unsigned long long entry_ms, enum mode second, int rtc,
		    const char *irq_name)
{
	rtc_run_at(m, entry_ms, second, rtc, irq_name, 0, NULL, 0);
}

/* scripted clock values for rr_clock_sample() alone */
static unsigned long long seq_v[32];
static unsigned int seq_i;

static int seq_get(clockid_t id, struct timespec *ts)
{
	unsigned long long v = seq_v[seq_i++ % 32];

	(void)id;
	ts->tv_sec = (time_t)(v / 1000000ULL);
	ts->tv_nsec = (long)(v % 1000000ULL) * 1000L;
	return 0;
}

/* -------------- a model of the kernel's firmware_class.path (build-60) ---- */
#define K_COUNT 10
#define K_SIZE 255
static char k_para[K_COUNT][K_SIZE];

/* strscpy(): copy at most size - 1 bytes, always terminated */
static void k_strscpy(char *dst, const char *src, size_t size)
{
	size_t len = strnlen(src, size - 1);

	memcpy(dst, src, len);
	dst[len] = 0;
}

static int k_space(char ch)
{
	return ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '\v' || ch == '\f';
}

/* firmware_param_path_set(): strscpy, strim, split at ',', skip empty tokens */
static void k_set(const char *val)
{
	static char strpath[K_SIZE * K_COUNT];
	char *path, *end;
	int i;

	k_strscpy(strpath, val, sizeof(strpath));
	path = strpath;
	while (k_space(*path))
		path++;
	end = path + strlen(path);
	while (end > path && k_space(end[-1]))
		*--end = 0;
	for (i = 0; path && i < K_COUNT; i++) {
		end = strchr(path, ',');
		if (end == path) {
			i--;
			path = ++end;
			continue;
		}
		if (end != NULL)
			*end = '\0';
		else {
			k_strscpy(k_para[i], path, K_SIZE);
			break;
		}
		k_strscpy(k_para[i], path, K_SIZE);
		path = ++end;
	}
}

/* firmware_param_path_get() + param_attr_show()'s '\n' */
static void k_show(char *buf, size_t n)
{
	size_t count = 0;

	buf[0] = 0;
	for (int i = 0; i < K_COUNT; i++)
		if (strlen(k_para[i]) && count < n)
			count += (size_t)snprintf(buf + count, n - count, "%s,", k_para[i]);
	if (!count || count >= n)
		return;
	buf[count - 1] = '\n';
}

static int k_entry(int i, const char *want)
{
	return !strcmp(k_para[i], want);
}

static void fw_path_tests(void)
{
	char out[96], small[64], show[K_SIZE * K_COUNT + 2];
	const char *want = "/vendor/firmware,/proc/1234/root/vendor/firmware";
	int r;

	/* the value */
	memset(out, 'x', sizeof(out));
	CHECK(rr_fw_path_format(out, sizeof(out), 1234) == 0);
	CHECK(!strcmp(out, want));
	CHECK(rr_fw_path_format(out, sizeof(out), 2) == 0);
	CHECK(!strcmp(out, "/vendor/firmware,/proc/2/root/vendor/firmware"));
	/* the longest pid fits the caller's 96 bytes and the kernel's entry size */
	CHECK(rr_fw_path_format(out, sizeof(out), 9223372036854775807L) == 0);
	CHECK(!strcmp(out, "/vendor/firmware,/proc/9223372036854775807/root/vendor/firmware"));
	CHECK(strlen(out) < sizeof(out) && strlen(strchr(out, ',') + 1) < K_SIZE);
	/* no container pid; pid 1 is PID1 itself */
	for (long bad = -5; bad <= 1; bad++) {
		memset(out, 'x', sizeof(out));
		CHECK(rr_fw_path_format(out, sizeof(out), bad) == -EINVAL);
		CHECK(out[0] == 0);
	}
	CHECK(rr_fw_path_format(NULL, sizeof(out), 1234) == -EINVAL);
	out[0] = 'x';
	CHECK(rr_fw_path_format(out, 0, 1234) == -EINVAL);
	CHECK(out[0] == 'x');
	/* exactly too short / exactly long enough (strlen(want) = 48) */
	CHECK(strlen(want) == 48);
	memset(small, 'x', sizeof(small));
	CHECK(rr_fw_path_format(small, 48, 1234) == -ENAMETOOLONG);
	CHECK(small[0] == 0);
	CHECK(rr_fw_path_format(small, 49, 1234) == 0);
	CHECK(!strcmp(small, want));
	r = rr_fw_path_format(small, 1, 1234);
	CHECK(r == -ENAMETOOLONG && small[0] == 0);

	/* the read-back check */
	CHECK(rr_fw_path_readback_ok(want, want));
	CHECK(rr_fw_path_readback_ok("/vendor/firmware,/proc/1234/root/vendor/firmware\n", want));
	CHECK(!rr_fw_path_readback_ok("/vendor/firmware,/proc/1234/root/vendor/firmware\n\n", want));
	CHECK(!rr_fw_path_readback_ok("/vendor/firmware,/proc/1234/root/vendor/firmware,", want));
	CHECK(!rr_fw_path_readback_ok("/vendor/firmware,/proc/1234/root/vendor/firmware,/c\n", want));
	CHECK(!rr_fw_path_readback_ok("/vendor/firmware,/proc/123/root/vendor/firmware\n", want));
	CHECK(!rr_fw_path_readback_ok("/vendor/firmware\n", want));
	CHECK(!rr_fw_path_readback_ok("", want));
	CHECK(!rr_fw_path_readback_ok(NULL, want));
	CHECK(!rr_fw_path_readback_ok(want, NULL));
	CHECK(!rr_fw_path_readback_ok("", ""));
	CHECK(!rr_fw_path_readback_ok("\n", ""));

	/* the kernel: bootargs firmware_class.path=/vendor/firmware, then PID1's write */
	memset(k_para, 0, sizeof(k_para));
	k_set("/vendor/firmware");
	CHECK(k_entry(0, "/vendor/firmware") && !k_para[1][0]);
	k_set(want);
	k_show(show, sizeof(show));
	CHECK(rr_fw_path_readback_ok(show, want));
	CHECK(k_entry(0, "/vendor/firmware") && k_entry(1, "/proc/1234/root/vendor/firmware"));
	for (int i = 2; i < K_COUNT; i++)
		CHECK(!k_para[i][0]);
	/* a trailing newline on the write (echo) is trimmed by the kernel */
	{
		char nl[100];

		snprintf(nl, sizeof(nl), "%s\n", want);
		memset(k_para, 0, sizeof(k_para));
		k_set(nl);
		k_show(show, sizeof(show));
		CHECK(rr_fw_path_readback_ok(show, want));
	}
	/* an old DTB without the bootargs entry: the write alone gives the same */
	memset(k_para, 0, sizeof(k_para));
	k_set(want);
	k_show(show, sizeof(show));
	CHECK(rr_fw_path_readback_ok(show, want));
	/* a longer bootargs list keeps its third entry: reported as MISMATCH */
	memset(k_para, 0, sizeof(k_para));
	k_set("/vendor/firmware,/a,/c");
	k_set(want);
	k_show(show, sizeof(show));
	CHECK(!strcmp(show, "/vendor/firmware,/proc/1234/root/vendor/firmware,/c\n"));
	CHECK(!rr_fw_path_readback_ok(show, want));
	/* nothing written (write failed): the bootargs value alone is a MISMATCH */
	memset(k_para, 0, sizeof(k_para));
	k_set("/vendor/firmware");
	k_show(show, sizeof(show));
	CHECK(!rr_fw_path_readback_ok(show, want));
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
	CHECK(y->gap_us == 55000000ULL && y->d_rtc_ev == 2 && y->d_rtc_wc == 2 && y->d_slept == 1 &&
	      y->d_success == 1);
	CHECK(m.s.clock_rejects == 0 && m.s.transients == 0);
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
	m.c.rtc_ev += 2;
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
	m.c.rtc_ev += 2;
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
	m.c.rtc_ev++;
	m.c.rtc_wc++;
	awake(&m, 1000);
	cycle(&m, DEEP, 30000, 0, "gpio-keys:_KEY_POWER", 1, 1, 0);
	tick(&m, 100);
	CHECK(newest(&m.s)->d_rtc_ev == 0 && newest(&m.s)->d_rtc_wc == 0);

	/*
	 * The RTC's power/wakeup_count counts only while events_check_enabled:
	 * without a wakeup_count write it stays, and the verdict does not need
	 * it; event_count is what it needs.
	 */
	sim_init(&m);
	rtc_run(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME);
	{
		struct sim m2;

		sim_init(&m2);
		m2.evcheck = 0;
		awake(&m2, 149000);
		cycle(&m2, DEEP, 180000, 0, "gpio-keys:_KEY_POWER", 1, 1, 1);
		tick(&m2, 30);
		set_wake(&m2, "KEY_POWER");
		awake(&m2, 365000 - m2.t);
		cycle(&m2, DEEP, 55000, 1, RR_RTC_IRQ_NAME, 1, 1, 1);
		tick(&m2, 30);
		set_wake(&m2, RR_RTC_IRQ_NAME);
		y = newest(&m2.s);
		CHECK(y->d_rtc_ev == 2 && y->d_rtc_wc == 0);
		CHECK(!strcmp(verdict(&m2, "deadline"), "PASS"));
		/* wakeup_count without event_count (cannot happen): not enough */
		y->d_rtc_ev = 0;
		y->d_rtc_wc = 2;
		CHECK(!strcmp(verdict(&m2, "deadline"), "INCONCLUSIVE:no-rtc-alarm-event"));
	}

	/*
	 * Sol R4 on build-45: a delayed clock read must not poison the next
	 * cycle. Through rr_clock_sample(), as the timer child reads them.
	 */
	{
		static const unsigned long long sol[] = { 0, 3000 };		/* MONOTONIC, 3 ms, BOOTTIME */
		static const unsigned long long after_b[] = { 0, 0, 3000 };	/* BOOTTIME, 3 ms, MONOTONIC */
		static const unsigned long long at_bound[] = { 0, 500 };
		static const unsigned long long over_bound[] = { 0, 501 };
		static const unsigned long long before[] = { 3000 };		/* before the first read */
		unsigned long long all[3 * RR_CLOCK_TRIES];

		/* Sol's exact case: 3 ms before the BOOTTIME read, then a valid deep sleep ending at 420 s */
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, sol, 2);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS"));
		CHECK(m.s.clock_rejects == 1 && m.s.transients == 0 && !m.s.pending);
		y = newest(&m.s);
		CHECK(y->kind == RR_SINGLE && y->gap_us == 55000000ULL);
		/* the same during the replug (~340 s), and on the last tick before the entry */
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 340000, sol, 2);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == 1);
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364900, sol, 2);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == 1);
		/* the delay between BOOTTIME and the second MONOTONIC */
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, after_b, 3);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == 1);
		/* at the bound: taken (error 0.5 ms < RR_GAP_MIN_US); just over: rejected */
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, at_bound, 2);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == 0 && !m.s.transients);
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, over_bound, 2);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == 1);
		/* a delay before the first read is no error */
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, before, 1);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == 0);
		/* every try delayed: no sample that tick */
		for (unsigned int i = 0; i < 3 * RR_CLOCK_TRIES; i++)
			all[i] = i % 3 == 1 ? 3000 : 0;
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, all, 3 * RR_CLOCK_TRIES);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS") && m.s.clock_rejects == RR_CLOCK_TRIES);
		/* the same at the deadline tick: that window closes one tick later */
		rtc_run_at(&m, 365000, DEEP, 1, RR_RTC_IRQ_NAME, 364000, sol, 2);
		{
			unsigned int n0 = m.s.n;

			sim_init(&m);
			awake(&m, 364000);
			m.c.deep_req++;
			m.gap_us += 56000000ULL;
			m.t += 56000;
			m.c.rtc_ev += 2;
			m.c.rtc_wc += 2;
			m.c.slept++;
			m.c.success++;
			for (unsigned int i = 0; i < 3 * RR_CLOCK_TRIES; i++)
				fk_push(all[i]);
			CHECK(tick(&m, 20) == NULL);			/* skipped */
			y = tick(&m, 20);
			CHECK(y && y->kind == RR_SINGLE && y->gap_us == 56000000ULL && n0 == 2);
		}
		/* a clock read error: no sample, nothing counted */
		sim_init(&m);
		awake(&m, 1000);
		fk_fail = 1;
		CHECK(tick(&m, 100) == NULL && m.s.clock_rejects == 0);
		fk_fail = 0;
	}

	/* rr_clock_sample() alone: a suspend between the reads, MONOTONIC backwards */
	{
		unsigned long long gap = 0, boot = 0;
		unsigned int rej = 0;

		/* suspended between MONOTONIC and BOOTTIME: MONOTONIC stood still, the gap is the new one */
		seq_i = 0;
		seq_v[0] = 100000000ULL;
		seq_v[1] = 100000000ULL + 5000ULL + 60000000ULL + 2;
		seq_v[2] = 100000003ULL;
		CHECK(!rr_clock_sample(seq_get, &gap, &boot, &rej) && rej == 0);
		CHECK(gap == 60004999ULL && boot == 160005002ULL);
		/* suspended between BOOTTIME and the second MONOTONIC: the gap before it */
		seq_i = 0;
		seq_v[0] = 100000000ULL;
		seq_v[1] = 100005001ULL;
		seq_v[2] = 100000002ULL;
		CHECK(!rr_clock_sample(seq_get, &gap, &boot, &rej) && rej == 0 && gap == 4999ULL);
		/* MONOTONIC backwards, then a good try */
		seq_i = 0;
		seq_v[0] = 100000000ULL;
		seq_v[1] = 100005000ULL;
		seq_v[2] = 99999000ULL;
		seq_v[3] = 100000010ULL;
		seq_v[4] = 100005011ULL;
		seq_v[5] = 100000011ULL;
		CHECK(!rr_clock_sample(seq_get, &gap, &boot, &rej) && rej == 1 && gap == 5000ULL);
		/* BOOTTIME below MONOTONIC (impossible): rejected */
		seq_i = 0;
		for (int i = 0; i < 3 * RR_CLOCK_TRIES; i++)
			seq_v[i] = i % 3 == 1 ? 90000000ULL : 100000000ULL;
		rej = 0;
		CHECK(rr_clock_sample(seq_get, &gap, &boot, &rej) == -1 && rej == RR_CLOCK_TRIES);
	}

	/*
	 * Defence in depth: a transient gap fed to rr_cycles_tick() past the
	 * sampler (the build-45 one-way read) is dropped once a later sample
	 * disproves it, and the next genuine deep RTC sleep still passes.
	 */
	{
		unsigned long long g;

		sim_init(&m);
		awake(&m, 149000);
		cycle(&m, DEEP, 180000, 0, "gpio-keys:_KEY_POWER", 1, 1, 1);
		tick(&m, 30);
		set_wake(&m, "KEY_POWER");
		awake(&m, 364000 - m.t);
		m.t += 100;
		g = m.gap_us + 3000;
		CHECK(rr_cycles_tick(&m.s, &m.c, g, m.t) == NULL && m.s.pending);
		tick(&m, 100);
		CHECK(!m.s.pending && m.s.transients == 1);
		awake(&m, 365000 - m.t);
		cycle(&m, DEEP, 420000 - m.t, 1, RR_RTC_IRQ_NAME, 1, 1, 1);
		tick(&m, 30);
		set_wake(&m, RR_RTC_IRQ_NAME);
		CHECK(!strcmp(verdict(&m, "deadline"), "PASS"));
		/* a transient over several samples, then disproven */
		sim_init(&m);
		awake(&m, 10000);
		for (int i = 0; i < 3; i++) {
			m.t += 100;
			rr_cycles_tick(&m.s, &m.c, m.gap_us + 3000 + (unsigned long long)i * 1000, m.t);
		}
		CHECK(m.s.pending);
		tick(&m, 100);
		CHECK(!m.s.pending && m.s.transients == 1);
		cycle(&m, DEEP, 30000, 1, RR_RTC_IRQ_NAME, 1, 1, 1);
		tick(&m, 30);
		CHECK(newest(&m.s)->kind == RR_SINGLE && newest(&m.s)->gap_us == 30000000ULL);
		/* repeated transients: each dropped and counted */
		for (int i = 0; i < 5; i++) {
			m.t += 100;
			rr_cycles_tick(&m.s, &m.c, m.gap_us + 2500, m.t);
			tick(&m, 100);
		}
		CHECK(m.s.transients == 6 && !m.s.pending);
		/*
		 * A transient on the last sample before the sleep cannot be
		 * disproven before the cycle closes: ambiguous (conservative;
		 * rr_clock_sample()'s error, < RR_GAP_MIN_US, never makes one).
		 */
		m.t += 100;
		rr_cycles_tick(&m.s, &m.c, m.gap_us + 3000, m.t);
		cycle(&m, DEEP, 30000, 1, RR_RTC_IRQ_NAME, 1, 1, 0);
		tick(&m, 30);
		CHECK(newest(&m.s)->kind == RR_AMBIGUOUS && !strcmp(newest(&m.s)->mode, "unexplained"));
	}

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
			{ "/sys/class/rtc/rtc0/device/wakeup/wakeup7/event_count", "9\n" },
			{ "/sys/class/rtc/rtc0/name", "s2mps18-rtc\n" },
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
		CHECK(c.ok && c.success == 7 && c.fail == 1 && c.slept == 2 && c.refused == 1 &&
		      c.rtc_ev == 9 && c.rtc_wc == 4);
		/* two wakeup sources under the RTC: not one, no events */
		snprintf(p, sizeof(p), "%s/sys/class/rtc/rtc0/device/wakeup/wakeup8", root);
		CHECK(!mkdir(p, 0755));
		rr_read_counters(root, &c);
		CHECK(c.ok && c.rtc_ev == 0 && c.rtc_wc == 4);
		CHECK(!rmdir(p));
		rr_read_counters(root, &c);
		CHECK(c.rtc_ev == 9);
		struct rr_cycle cy;

		memset(&cy, 0, sizeof(cy));
		rr_cycle_wake(&cy, root, irqbuf, sizeof(irqbuf));
		CHECK(!strcmp(cy.wake_irq, "123") && !strcmp(cy.wake_irq_name, "s2mps18-irq") &&
		      !strcmp(cy.resume_reason, "123_s2mps18-irq"));
		memset(&ev, 0, sizeof(ev));
		rr_ev_collect_stats(&ev, root);
		CHECK(!strcmp(ev.success, "7") && ev.failed_dev[0] == '?');	/* absent file: ?2 */
		CHECK(!strcmp(ev.rtc_name, "s2mps18-rtc"));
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

	/*
	 * build-54: the timer child's wait. EINTR (the freezer's fake signal at
	 * each suspend attempt) is retried and not a tick; any other error ends
	 * the loop; the bounds: more than RR_EINTR_RUN_MAX in a row, more than
	 * RR_EINTR_MAX in all.
	 */
	{
		static struct rr_cycles s;
		static const int fatal[] = { EBADF, EINVAL, EFAULT, ENOMEM, EPERM, -1 };
		int ok;

		memset(&s, 0, sizeof(s));
		CHECK(rr_timer_wait(&s, 0) == RR_WAIT_TICK && s.eintr == 0 && s.eintr_run == 0);
		/* the int16-sleepu case: one freeze at 111 s, the wait loop goes on */
		CHECK(rr_timer_wait(&s, EINTR) == RR_WAIT_RETRY && s.eintr == 1 && s.eintr_run == 1);
		CHECK(rr_timer_wait(&s, 0) == RR_WAIT_TICK && s.eintr == 1 && s.eintr_run == 0);
		for (unsigned int i = 0; i < sizeof(fatal) / sizeof(fatal[0]); i++) {
			struct rr_cycles f = s;

			CHECK(rr_timer_wait(&f, fatal[i]) == RR_WAIT_FAIL && f.eintr == 1 && f.eintr_run == 0);
		}
		/* exactly RR_EINTR_RUN_MAX in a row are retried; one more ends the loop */
		memset(&s, 0, sizeof(s));
		ok = 1;
		for (unsigned int i = 0; i < RR_EINTR_RUN_MAX; i++)
			ok &= rr_timer_wait(&s, EINTR) == RR_WAIT_RETRY;
		CHECK(ok && s.eintr_run == RR_EINTR_RUN_MAX);
		{
			struct rr_cycles f = s;

			CHECK(rr_timer_wait(&f, EINTR) == RR_WAIT_FAIL && f.eintr == RR_EINTR_RUN_MAX + 1);
		}
		/* a completed wait restarts the run, not the total */
		CHECK(rr_timer_wait(&s, 0) == RR_WAIT_TICK && s.eintr_run == 0 && s.eintr == RR_EINTR_RUN_MAX);
		CHECK(rr_timer_wait(&s, EINTR) == RR_WAIT_RETRY && s.eintr_run == 1);
		/* many freezes with ticks between: retried up to RR_EINTR_MAX in all */
		memset(&s, 0, sizeof(s));
		ok = 1;
		for (unsigned int i = 0; i < 2 * RR_EINTR_MAX && s.eintr < RR_EINTR_MAX; i++) {
			ok &= rr_timer_wait(&s, EINTR) == RR_WAIT_RETRY;
			if (s.eintr % 7 == 0)
				ok &= rr_timer_wait(&s, 0) == RR_WAIT_TICK;
		}
		CHECK(ok && s.eintr == RR_EINTR_MAX && s.eintr_run < 7);
		CHECK(rr_timer_wait(&s, 0) == RR_WAIT_TICK);
		CHECK(rr_timer_wait(&s, EINTR) == RR_WAIT_FAIL && s.eintr == RR_EINTR_MAX + 1);
		/* the bounds stay far above a real run: 900 s of attempts every 10 ms */
		CHECK(RR_EINTR_MAX > 900U * 100U && RR_EINTR_RUN_MAX >= 20000U);
		/* the count is in line 2 */
		memset(&s, 0, sizeof(s));
		memset(&ev, 0, sizeof(ev));
		ev.reason = "deadline";
		s.eintr = 3;
		rr_ev_format2(l2, sizeof(l2), &ev, &s);
		CHECK(strstr(l2, " transients=0 timer_eintr=3 older=none") != NULL);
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
	CHECK(strstr(l2, " timer_eintr=0 older=") != NULL);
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
	memset(ev.rtc_name, 'n', sizeof(ev.rtc_name) - 1);
	{
		static struct rr_cycles s;
		static char cyc[2048];

		memset(&s, 0, sizeof(s));
		s.n = ~0U;
		s.sum_gap_us = ~0ULL;
		s.pending = 1;
		s.clock_rejects = s.transients = s.eintr = s.eintr_run = ~0U;
		for (int i = 0; i < RR_RING; i++) {
			struct rr_cycle *c = &s.ring[i];

			c->kind = RR_AMBIGUOUS;
			c->mode = "inconsistent";
			c->t_prev = c->t_next = c->gap_us = c->d_success = c->d_fail = ~0ULL;
			c->d_deep_req = c->d_demoted = c->d_s2idle = c->d_slept = ~0ULL;
			c->d_early = c->d_aborted = c->d_refused = c->d_rtc_ev = c->d_rtc_wc = ~0ULL;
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

	fw_path_tests();

	printf("romram-sleep-evidence-test: %d checks, %d failures\n", checks, fails);
	return fails ? 1 : 0;
}

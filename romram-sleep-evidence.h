/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-RAM PID1, SLEEP_OK only: the deadline restart's evidence
 * (build-44; per-cycle from build-45, Sol R3 on build-44; bracketed clock
 * samples and the RTC event_count from build-47, Sol R4 on build-45).
 *
 * The independent timer child samples, at each of its 100 ms ticks, the
 * kernel's own per-cycle counters: /sys/power/suspend_stats/{success,fail}
 * (one pm_suspend() = exactly one of them), the sleep platform's outcome
 * counters (/sys/devices/platform/exynos9810-sleep/status: e9s_end() counts
 * every cycle, s2idle or deep, as exactly one of slept/s2idle/early/
 * aborted/refused; deep_requests/demoted count the arbiter), the RTC cell's
 * wakeup source event_count (every event it reports; the S2MPS18 alarm
 * handler reports each alarm) and CLOCK_BOOTTIME minus CLOCK_MONOTONIC
 * (grows only while timekeeping is suspended: deep sleep AND s2idle, whose
 * tick_freeze() suspends it too), read between two MONOTONIC reads so that
 * a delayed read is rejected (rr_clock_sample()). build-54: a wait the
 * freezer interrupts (EINTR, about once per suspend attempt) is retried,
 * not fatal, and counted (rr_timer_wait(); line 2 timer_eintr=).
 * build-60: PID1 adds the container's /vendor/firmware to the kernel's
 * firmware search path (rr_fw_path_format(), end of this file). A window
 * between two ticks
 * that holds exactly one pm_suspend() and exactly one platform outcome is
 * one complete cycle: its suspended time is the exact gap growth, its start
 * is at most (tick after) - (suspended time). Anything else (two cycles in
 * one window, a gap without a counted cycle, counters out of step) is
 * recorded as ambiguous; a gap growth that a later sample disproves (the
 * gap back down: a suspended gap never shrinks) is dropped and counted as
 * a transient. The RTC cell's power/wakeup_count is reported too, but it
 * counts only while events_check_enabled is set (from a write of
 * /sys/power/wakeup_count, as Android's suspend service does before each
 * suspend, until the end of that suspend or the first wakeup event
 * pm_wakeup_pending() sees), so the verdict does not use it. The kernel log gives a cross-check of the last
 * cycle: "PM: suspend entry (<mode>)" (printed after the arbiter, so a
 * demoted request reads s2idle), "Resume caused by IRQ <n>, <name>" and
 * "PM: suspend exit"; an exit without its entry, an entry without its exit
 * or a lost record make it incomplete. rr_ev_verdict() turns the last cycle
 * into PASS or INCONCLUSIVE:<reason> for the RTC-wake run (RUN-SHEET).
 *
 * The lines go to /dev/kmsg (the trial DT has no pmsg zone; its console zone
 * is what the returned 4.9 Lineage reads as pmsg-ramoops-0, run-trial.sh
 * first-return-pmsg.bin). Included by init.c (with RR_SLEEP_OK) and
 * romram-sleep-evidence-test.c.
 */
#ifndef ROMRAM_SLEEP_EVIDENCE_H
#define ROMRAM_SLEEP_EVIDENCE_H
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* a gap growth below this is clock-read jitter, not a suspend (us) */
#define RR_GAP_MIN_US		2000ULL
/* a clock sample counts only if its two MONOTONIC reads are this close (us) */
#define RR_CLOCK_BRACKET_US	500ULL
#define RR_CLOCK_TRIES		8
#define RR_RING			4
#define RR_RTC_IRQ_NAME		"s2mps18-irq"
/* a line's buffer: with "<6>" and "\n" it stays under /dev/kmsg's 1024-byte record limit */
#define RR_LINE_MAX		1016

/* ---------------------------------------------------- the counters ---- */
struct rr_counters {
	int ok;				/* every source read */
	unsigned long long success, fail;
	unsigned long long deep_req, demoted, s2idle, slept, early, aborted, refused;
	unsigned long long rtc_ev;	/* the RTC cell's wakeup source event_count */
	unsigned long long rtc_wc;	/* its power/wakeup_count (only while events_check_enabled) */
};

/* The platform status' first line: "deep_requests %u demoted %u s2idle %u slept %u early %u aborted %u refused %u ..." */
static int rr_parse_status(const char *text, struct rr_counters *c)
{
	unsigned long long v[7];

	if (sscanf(text, "deep_requests %llu demoted %llu s2idle %llu slept %llu early %llu aborted %llu refused %llu",
		   &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6]) != 7)
		return -EINVAL;
	c->deep_req = v[0];
	c->demoted = v[1];
	c->s2idle = v[2];
	c->slept = v[3];
	c->early = v[4];
	c->aborted = v[5];
	c->refused = v[6];
	return 0;
}

static int rr_read_text(const char *root, const char *path, char *buf, size_t n)
{
	char p[256];
	int fd;
	ssize_t r;

	snprintf(p, sizeof(p), "%s%s", root, path);
	fd = open(p, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
	if (fd < 0)
		return -errno;
	r = read(fd, buf, n - 1);
	close(fd);
	if (r < 0)
		return -errno;
	buf[r] = 0;
	return 0;
}

static int rr_read_ull(const char *root, const char *path, unsigned long long *v)
{
	char buf[64], *end;

	if (rr_read_text(root, path, buf, sizeof(buf)))
		return -EIO;
	*v = strtoull(buf, &end, 10);
	return end == buf ? -EINVAL : 0;
}

/*
 * The RTC cell's wakeup source event_count, from its one wakeup class device
 * (<rtc0's parent>/wakeup/wakeupN/event_count): wakeup_source_report_event()
 * increments it for every event, whatever events_check_enabled is. The
 * S2MPS18 alarm handler reports each alarm twice (pm_wakeup_event() and
 * rtc_update_irq()'s pm_stay_awake()). It is not an alarm-only counter: the
 * RTC core also reports on it from rtc_set_time() (even when the driver
 * rejects the write) and from its expired-alarm enqueue/remove paths. So a
 * rise only says "an RTC event happened"; the verdict pairs it with the
 * S2MPS18 wake IRQ and the kmsg resume line (Sol R5 S1).
 */
static int rr_read_rtc_events(const char *root, unsigned long long *v)
{
	static const char dir[] = "/sys/class/rtc/rtc0/device/wakeup";
	char p[256], q[sizeof(dir) + 300];
	struct dirent *e;
	int found = 0;
	DIR *d;

	snprintf(p, sizeof(p), "%s%s", root, dir);
	d = opendir(p);
	if (!d)
		return -ENOENT;
	while ((e = readdir(d)))
		if (!strncmp(e->d_name, "wakeup", 6) && strlen(e->d_name) < 32 && !found++)
			snprintf(q, sizeof(q), "%s/%s/event_count", dir, e->d_name);
	closedir(d);
	if (found != 1)
		return -ENOENT;		/* none, or not one source: no RTC events */
	return rr_read_ull(root, q, v);
}

static void rr_read_counters(const char *root, struct rr_counters *c)
{
	char st[512];

	memset(c, 0, sizeof(*c));
	c->ok = !rr_read_ull(root, "/sys/power/suspend_stats/success", &c->success) &&
		!rr_read_ull(root, "/sys/power/suspend_stats/fail", &c->fail) &&
		!rr_read_text(root, "/sys/devices/platform/exynos9810-sleep/status", st, sizeof(st)) &&
		!rr_parse_status(st, c);
	/* no wake alarm RTC (no wakeup source): both stay 0 */
	if (rr_read_rtc_events(root, &c->rtc_ev))
		c->rtc_ev = 0;
	if (rr_read_ull(root, "/sys/class/rtc/rtc0/device/power/wakeup_count", &c->rtc_wc))
		c->rtc_wc = 0;
}

/* ------------------------------------------------------- the cycles ---- */
enum rr_kind { RR_SINGLE = 1, RR_AMBIGUOUS };

struct rr_cycle {
	int kind;
	const char *mode;	/* deep-slept, s2idle, deep-early, deep-aborted, deep-refused, failed; merged, unexplained, inconsistent */
	unsigned long long t_prev, t_next;	/* PID1 time (ms) of the ticks around it */
	unsigned long long gap_us;		/* timekeeping suspended in the window */
	unsigned long long d_success, d_fail, d_deep_req, d_demoted;
	unsigned long long d_s2idle, d_slept, d_early, d_aborted, d_refused, d_rtc_ev, d_rtc_wc;
	char wake_irq[16], wake_irq_name[48], resume_reason[96];
};

struct rr_cycles {
	int valid, pending;
	struct rr_counters base;
	unsigned long long base_gap_us, base_t;
	/* when the window went pending: the gap, and the platform outcomes already counted */
	unsigned long long pend_gap_us, pend_outs;
	unsigned int n;				/* windows closed */
	unsigned long long sum_gap_us;		/* over the closed windows */
	unsigned int clock_rejects;		/* clock reads rejected (rr_clock_sample) */
	unsigned int transients;		/* gap growths disproven by a later sample */
	unsigned int eintr;			/* timer waits ended by EINTR (rr_timer_wait()) */
	unsigned int eintr_run;			/* of them in a row, no completed wait between */
	struct rr_cycle ring[RR_RING];		/* ring[(n - 1) % RR_RING] = the newest */
};

static const struct rr_cycle *rr_newest(const struct rr_cycles *s)
{
	return s->n ? &s->ring[(s->n - 1) % RR_RING] : NULL;
}

static unsigned long long rr_ts_us(const struct timespec *t)
{
	return (unsigned long long)t->tv_sec * 1000000ULL + (unsigned long long)t->tv_nsec / 1000ULL;
}

typedef int (*rr_clock_fn)(clockid_t, struct timespec *);

/*
 * One clock sample for rr_cycles_tick(): MONOTONIC, BOOTTIME, MONOTONIC.
 * BOOTTIME - MONOTONIC is the suspended time only if both are read at the
 * same instant; a delay between the reads (preemption, an interrupt) adds to
 * it. The sample counts only if the two MONOTONIC reads are at most
 * RR_CLOCK_BRACKET_US apart; the gap is then BOOTTIME - the second read,
 * at most RR_CLOCK_BRACKET_US below the true one (< RR_GAP_MIN_US).
 * MONOTONIC stands still in suspend, so a suspend between the reads keeps
 * them close, and the gap is that of an instant before or after it.
 * Up to RR_CLOCK_TRIES tries; each rejected one counts in *rejects. Returns
 * 0 with the gap and BOOTTIME (us), or -1: no sample this tick.
 */
static int rr_clock_sample(rr_clock_fn get, unsigned long long *gap_us, unsigned long long *boot_us,
			   unsigned int *rejects)
{
	for (int i = 0; i < RR_CLOCK_TRIES; i++) {
		struct timespec m1, b, m2;
		unsigned long long um1, ub, um2;

		if (get(CLOCK_MONOTONIC, &m1) || get(CLOCK_BOOTTIME, &b) || get(CLOCK_MONOTONIC, &m2))
			return -1;
		um1 = rr_ts_us(&m1);
		ub = rr_ts_us(&b);
		um2 = rr_ts_us(&m2);
		if (um2 < um1 || um2 - um1 > RR_CLOCK_BRACKET_US || ub < um2) {
			(*rejects)++;
			continue;
		}
		*gap_us = ub - um2;
		*boot_us = ub;
		return 0;
	}
	return -1;
}

static void rr_classify(struct rr_cycle *y)
{
	unsigned long long outs = y->d_s2idle + y->d_slept + y->d_early + y->d_aborted + y->d_refused;
	unsigned long long calls = y->d_success + y->d_fail;

	y->kind = RR_AMBIGUOUS;
	if (calls == 0) {
		y->mode = "unexplained";	/* timekeeping suspended without a counted pm_suspend() */
		return;
	}
	if (calls > 1) {
		y->mode = "merged";		/* several cycles between two samples */
		return;
	}
	if (outs > 1 || (y->d_success && outs != 1)) {
		y->mode = "inconsistent";
		return;
	}
	y->kind = RR_SINGLE;
	y->mode = y->d_slept ? "deep-slept" : y->d_s2idle ? "s2idle" : y->d_early ? "deep-early" :
		  y->d_aborted ? "deep-aborted" : y->d_refused ? "deep-refused" : "failed";
}

/*
 * One sample. @c: the counters now (c->ok false: unreadable, the open window
 * is kept), @gap_us: CLOCK_BOOTTIME - CLOCK_MONOTONIC (rr_clock_sample()),
 * @t: PID1 time (ms). Returns the cycle closed by this sample, or NULL.
 */
static struct rr_cycle *rr_cycles_tick(struct rr_cycles *s, const struct rr_counters *c,
				       unsigned long long gap_us, unsigned long long t)
{
	struct rr_cycle *y;
	unsigned long long calls;

	if (!s->valid || !c->ok || !s->base.ok) {
		if (s->valid && s->base.ok && !c->ok)
			return NULL;		/* keep the window; read again next tick */
		s->valid = 1;
		s->base = *c;
		s->base_gap_us = gap_us;
		s->base_t = t;
		s->pending = 0;
		return NULL;
	}
	calls = (c->success + c->fail) - (s->base.success + s->base.fail);
	if (!calls) {
		if (gap_us >= s->base_gap_us + RR_GAP_MIN_US) {
			/*
			 * Suspended; pm_suspend() not returned yet. User space
			 * runs again only after the thaw, and e9s_end() has
			 * counted the cycle's outcome before it: a gap seen
			 * with no outcome counted is not a platform cycle.
			 */
			if (!s->pending) {
				s->pend_gap_us = gap_us;
				s->pend_outs = (c->s2idle + c->slept + c->early + c->aborted + c->refused) -
					       (s->base.s2idle + s->base.slept + s->base.early +
						s->base.aborted + s->base.refused);
			}
			s->pending = 1;
		} else {
			/*
			 * Awake, no growth. A pending growth with the gap back
			 * down was no suspend (a suspended gap never shrinks):
			 * a delayed clock read. Drop it, count it.
			 */
			if (s->pending) {
				s->pending = 0;
				s->transients++;
			}
			s->base_gap_us = gap_us;
			s->base_t = t;
			s->base.rtc_ev = c->rtc_ev;
			s->base.rtc_wc = c->rtc_wc;
		}
		return NULL;
	}
	y = &s->ring[s->n % RR_RING];
	memset(y, 0, sizeof(*y));
	y->t_prev = s->base_t;
	y->t_next = t;
	y->gap_us = gap_us > s->base_gap_us ? gap_us - s->base_gap_us : 0;
	y->d_success = c->success - s->base.success;
	y->d_fail = c->fail - s->base.fail;
	y->d_deep_req = c->deep_req - s->base.deep_req;
	y->d_demoted = c->demoted - s->base.demoted;
	y->d_s2idle = c->s2idle - s->base.s2idle;
	y->d_slept = c->slept - s->base.slept;
	y->d_early = c->early - s->base.early;
	y->d_aborted = c->aborted - s->base.aborted;
	y->d_refused = c->refused - s->base.refused;
	y->d_rtc_ev = c->rtc_ev >= s->base.rtc_ev ? c->rtc_ev - s->base.rtc_ev : 0;
	y->d_rtc_wc = c->rtc_wc >= s->base.rtc_wc ? c->rtc_wc - s->base.rtc_wc : 0;
	snprintf(y->wake_irq, sizeof(y->wake_irq), "-");
	snprintf(y->wake_irq_name, sizeof(y->wake_irq_name), "-");
	snprintf(y->resume_reason, sizeof(y->resume_reason), "-");
	rr_classify(y);
	/* the gap grew before its outcome was counted, or again after: not one cycle */
	if (s->pending && (!s->pend_outs || gap_us >= s->pend_gap_us + RR_GAP_MIN_US)) {
		y->kind = RR_AMBIGUOUS;
		y->mode = "unexplained";
	}
	s->n++;
	s->sum_gap_us += y->gap_us;
	s->base = *c;
	s->base_gap_us = gap_us;
	s->base_t = t;
	s->pending = 0;
	return y;
}

/* ------------------------------------------------ the timer's waits --- */
/*
 * build-54: the timer child's 100 ms wait (epoll_wait() on the deadline
 * alarm; nanosleep() where the alarm is not armed). Every suspend attempt
 * freezes user space, and the freezer wakes a task sleeping in epoll_wait()
 * with a fake signal: ep_poll() returns plain -EINTR, which is not restarted
 * (nanosleep() is, through its restart_block). Builds 42-47 took that EINTR
 * as fatal (TIMER_SLEEP_ERROR) and restarted the phone at Android's first
 * suspend attempt (int16-sleepu, 2026-11-19: reason=5 errno=4 at 111 s).
 * An EINTR is now retried: the caller goes straight back to its deadline
 * check, so the deadline is never missed, and it is not a 100 ms tick (a
 * burst of freezes must not trip the tick bound early). @error: the wait's
 * errno, 0 if it completed (timeout or alarm). Bounded, so the loop keeps a
 * clock-independent end: more than RR_EINTR_RUN_MAX EINTRs in a row or
 * RR_EINTR_MAX in all end it (TIMER_SLEEP_ERROR, errno EINTR). A suspend
 * attempt gives about one; 900 s (the longest deadline) of attempts every
 * 10 ms would be 90000 in all.
 */
#define RR_EINTR_RUN_MAX	20000U
#define RR_EINTR_MAX		200000U
enum rr_wait { RR_WAIT_TICK, RR_WAIT_RETRY, RR_WAIT_FAIL };

static enum rr_wait rr_timer_wait(struct rr_cycles *s, int error)
{
	if (!error) {
		s->eintr_run = 0;
		return RR_WAIT_TICK;
	}
	if (error != EINTR)
		return RR_WAIT_FAIL;
	s->eintr++;
	s->eintr_run++;
	return s->eintr_run > RR_EINTR_RUN_MAX || s->eintr > RR_EINTR_MAX ? RR_WAIT_FAIL : RR_WAIT_RETRY;
}

/* ------------------------------------------------- text helpers ----- */
/* First line of @src, every byte outside 0x21..0x7e as '_', "-" if empty. */
static void rr_ev_clean(char *dst, size_t n, const char *src, size_t len)
{
	size_t j = 0;

	for (size_t i = 0; i < len && src[i] != '\n' && src[i] && j + 1 < n; i++)
		dst[j++] = (src[i] > 0x20 && src[i] < 0x7f) ? src[i] : '_';
	while (j && dst[j - 1] == '_')
		j--;
	if (!j && n > 1)
		dst[j++] = '-';
	dst[j] = 0;
}

/* @root + @path, its first line cleaned; "?<errno>" when unreadable. */
static void rr_ev_read(const char *root, const char *path, char *dst, size_t n)
{
	char buf[256];
	int e = rr_read_text(root, path, buf, sizeof(buf));

	if (e)
		snprintf(dst, n, "?%d", -e);
	else
		rr_ev_clean(dst, n, buf, strlen(buf));
}

/* /proc/interrupts text: the name of IRQ @irq (the last field of its line); "-" if absent. */
static void rr_ev_irq_name(const char *text, const char *irq, char *dst, size_t n)
{
	size_t il = strlen(irq);
	const char *l = text;

	snprintf(dst, n, "-");
	if (!il || irq[0] < '0' || irq[0] > '9')
		return;
	while (l && *l) {
		const char *e = strchr(l, '\n'), *s = l, *last = NULL;
		size_t len = e ? (size_t)(e - l) : strlen(l);

		while (s < l + len && *s == ' ')
			s++;
		if ((size_t)(l + len - s) > il && !strncmp(s, irq, il) && s[il] == ':') {
			for (const char *p = s; p < l + len; p++)
				if (*p != ' ' && (p == s || p[-1] == ' '))
					last = p;
			if (last)
				rr_ev_clean(dst, n, last, (size_t)(l + len - last));
			return;
		}
		l = e ? e + 1 : NULL;
	}
}

/* The wake facts of the newest cycle (read right after it closed). */
static void rr_cycle_wake(struct rr_cycle *y, const char *root, char *irqbuf, size_t irqbuf_size)
{
	char p[256];
	int fd;
	ssize_t r, total = 0;

	rr_ev_read(root, "/sys/power/pm_wakeup_irq", y->wake_irq, sizeof(y->wake_irq));
	rr_ev_read(root, "/sys/kernel/wakeup_reasons/last_resume_reason", y->resume_reason,
		   sizeof(y->resume_reason));
	snprintf(p, sizeof(p), "%s/proc/interrupts", root);
	fd = open(p, O_RDONLY | O_CLOEXEC);
	if (fd < 0 || irqbuf_size < 2)
		return;
	while (total + 1 < (ssize_t)irqbuf_size &&
	       (r = read(fd, irqbuf + total, irqbuf_size - 1 - (size_t)total)) > 0)
		total += r;
	close(fd);
	irqbuf[total] = 0;
	rr_ev_irq_name(irqbuf, y->wake_irq, y->wake_irq_name, sizeof(y->wake_irq_name));
}

/* ------------------------------------------ the kernel log cross-check -- */
struct rr_kmsg {
	int entries;			/* "PM: suspend entry" records seen */
	int open;			/* the last entry has no exit yet */
	int last_exit;			/* the last cycle's exit was seen */
	int last_rtc;			/* "Resume caused by IRQ ..., s2mps18-irq" inside the last cycle */
	int orphan_exit;		/* the last exit had no entry before it */
	int lost;			/* records lost (EPIPE) while scanning */
	char last_mode[12];		/* the last entry's mode */
	char last_entry_s[24];		/* its kernel timestamp */
};

static void rr_kmsg_init(struct rr_kmsg *k)
{
	memset(k, 0, sizeof(*k));
	snprintf(k->last_mode, sizeof(k->last_mode), "-");
	snprintf(k->last_entry_s, sizeof(k->last_entry_s), "-");
}

/* One /dev/kmsg record "pri,seq,ts_us,flags;message", in order. */
static void rr_kmsg_record(struct rr_kmsg *k, const char *rec, size_t n)
{
	const char *semi = memchr(rec, ';', n), *msg, *c1, *c2;
	size_t ml;

	if (!semi)
		return;
	c1 = memchr(rec, ',', (size_t)(semi - rec));
	c2 = c1 ? memchr(c1 + 1, ',', (size_t)(semi - c1 - 1)) : NULL;
	if (!c2)
		return;
	msg = semi + 1;
	ml = n - (size_t)(msg - rec);
	if (ml >= 19 && !memcmp(msg, "PM: suspend entry (", 19)) {
		unsigned long long us = strtoull(c2 + 1, NULL, 10);
		size_t i = 0;

		while (i + 19 < ml && msg[19 + i] != ')' && i + 1 < sizeof(k->last_mode)) {
			k->last_mode[i] = msg[19 + i];
			i++;
		}
		k->last_mode[i] = 0;
		snprintf(k->last_entry_s, sizeof(k->last_entry_s), "%llu.%06llu",
			 us / 1000000ULL, us % 1000000ULL);
		k->entries++;
		k->open = 1;
		k->last_exit = 0;
		k->last_rtc = 0;
		k->orphan_exit = 0;
	} else if (ml >= 16 && !memcmp(msg, "PM: suspend exit", 16)) {
		if (k->open) {
			k->last_exit = 1;
			k->orphan_exit = 0;
		} else {
			k->orphan_exit = 1;	/* its entry was lost or never seen */
		}
		k->open = 0;
	} else if (k->open && memmem(msg, ml, "Resume caused by IRQ ", 21) &&
		   memmem(msg, ml, RR_RTC_IRQ_NAME, strlen(RR_RTC_IRQ_NAME))) {
		k->last_rtc = 1;
	}
}

/* ------------------------------------------------ the evidence lines ---- */
struct rr_sleep_evidence {
	const char *reason;		/* the timer's restart reason */
	unsigned int deadline_s;
	unsigned long long kill_ms;	/* the container kill (deadline - CONTAINER_MARGIN) */
	unsigned long long elapsed_ms, boot_ms, mono_ms;
	int pending;			/* a suspend still open when the evidence was taken */
	char success[16], fail[16], failed_dev[48], failed_errno[16], failed_step[24];
	char rtc_name[32];		/* /sys/class/rtc/rtc0/name */
	struct rr_kmsg kmsg;
	int pmsg;
};

/*
 * The RTC-wake run (RUN-SHEET): the newest cycle must be one complete deep
 * sleep (platform slept), entered before the container kill, at least 20 s
 * long, woken within 2 s after the deadline by the S2MPS18 RTC alarm, and the
 * kernel log must show the same cycle complete with that wake.
 */
static const char *rr_ev_verdict(const struct rr_sleep_evidence *ev, const struct rr_cycles *s)
{
	const struct rr_cycle *y = rr_newest(s);
	unsigned long long d = (unsigned long long)ev->deadline_s * 1000ULL;

	if (strcmp(ev->reason, "deadline"))
		return "INCONCLUSIVE:not-the-deadline";
	if (ev->pending || s->pending)
		return "INCONCLUSIVE:cycle-still-open";
	if (!y)
		return "INCONCLUSIVE:no-cycle";
	if (y->kind != RR_SINGLE)
		return "INCONCLUSIVE:last-window-ambiguous";
	if (!y->d_slept)
		return "INCONCLUSIVE:last-cycle-not-deep-slept";
	if (y->t_next < d || y->t_next > d + 2000)
		return "INCONCLUSIVE:wake-not-at-the-deadline";
	if (y->t_next < y->gap_us / 1000ULL || y->t_next - y->gap_us / 1000ULL > ev->kill_ms)
		return "INCONCLUSIVE:entered-after-the-container-kill";
	if (y->gap_us < 20000000ULL)
		return "INCONCLUSIVE:shorter-than-20s";
	if (!y->d_rtc_ev)	/* event_count, not wakeup_count (events_check_enabled only) */
		return "INCONCLUSIVE:no-rtc-alarm-event";
	if (strcmp(y->wake_irq_name, RR_RTC_IRQ_NAME) && !strstr(y->resume_reason, RR_RTC_IRQ_NAME))
		return "INCONCLUSIVE:wake-irq-not-s2mps18";
	if (ev->kmsg.lost)
		return "INCONCLUSIVE:kmsg-lost";
	if (ev->kmsg.orphan_exit || !ev->kmsg.entries)
		return "INCONCLUSIVE:kmsg-entry-missing";
	if (!ev->kmsg.last_exit)
		return "INCONCLUSIVE:kmsg-exit-missing";
	if (strcmp(ev->kmsg.last_mode, "deep"))
		return "INCONCLUSIVE:kmsg-mode-not-deep";
	if (!ev->kmsg.last_rtc)
		return "INCONCLUSIVE:kmsg-resume-not-s2mps18";
	return "PASS";
}

static int rr_ev_format_cycle(char *out, size_t n, const struct rr_cycle *y)
{
	unsigned long long ms = y->gap_us / 1000ULL;

	return snprintf(out, n,
		"%s/%s t_prev=%llu t_next=%llu suspended_ms=%llu start_max_ms=%llu calls=%llu+%llu "
		"deep_req=%llu demoted=%llu slept=%llu s2idle=%llu early=%llu aborted=%llu refused=%llu rtc_events=%llu rtc_wakeup_count=%llu",
		y->kind == RR_SINGLE ? "single" : "ambiguous", y->mode, y->t_prev, y->t_next, ms,
		y->t_next >= ms ? y->t_next - ms : 0, y->d_success, y->d_fail, y->d_deep_req,
		y->d_demoted, y->d_slept, y->d_s2idle, y->d_early, y->d_aborted, y->d_refused, y->d_rtc_ev, y->d_rtc_wc);
}

/* Line 1: the verdict, the newest cycle with its wake, the kernel log cross-check. */
static int rr_ev_format1(char *out, size_t n, const struct rr_sleep_evidence *ev,
			 const struct rr_cycles *s)
{
	const struct rr_cycle *y = rr_newest(s);
	char cyc[512];

	if (y)
		rr_ev_format_cycle(cyc, sizeof(cyc), y);
	else
		snprintf(cyc, sizeof(cyc), "none");
	return snprintf(out, n,
		"crownlte-diag: sleep_ok evidence: verdict=%s reason=%s elapsed_ms=%llu deadline_s=%u "
		"kill_ms=%llu cycles=%u last=[%s pm_wakeup_irq=%s irq_name=%s last_resume_reason=%s] "
		"kmsg=[entries=%d last_mode=%s last_entry_s=%s exit=%d s2mps18_resume=%d orphan_exit=%d lost=%d]",
		rr_ev_verdict(ev, s), ev->reason, ev->elapsed_ms, ev->deadline_s, ev->kill_ms, s->n,
		cyc, y ? y->wake_irq : "-", y ? y->wake_irq_name : "-", y ? y->resume_reason : "-",
		ev->kmsg.entries, ev->kmsg.last_mode, ev->kmsg.last_entry_s, ev->kmsg.last_exit,
		ev->kmsg.last_rtc, ev->kmsg.orphan_exit, ev->kmsg.lost);
}

/* Line 2: the cross-check totals, suspend_stats and the older cycles (short form). */
static int rr_ev_format2(char *out, size_t n, const struct rr_sleep_evidence *ev,
			 const struct rr_cycles *s)
{
	int len = snprintf(out, n,
		"crownlte-diag: sleep_ok evidence 2: boottime_ms=%llu monotonic_ms=%llu suspended_ms=%llu "
		"cycles_suspended_ms=%llu pending=%d suspend_success=%s suspend_fail=%s last_failed_dev=%s "
		"last_failed_errno=%s last_failed_step=%s pmsg=%d rtc0=%s clock_rejects=%u transients=%u "
		"timer_eintr=%u older=",
		ev->boot_ms, ev->mono_ms, ev->boot_ms >= ev->mono_ms ? ev->boot_ms - ev->mono_ms : 0,
		s->sum_gap_us / 1000ULL, ev->pending || s->pending, ev->success, ev->fail,
		ev->failed_dev, ev->failed_errno, ev->failed_step, ev->pmsg, ev->rtc_name,
		s->clock_rejects, s->transients, s->eintr);

	for (unsigned int i = 2; i <= RR_RING && i <= s->n && len > 0 && (size_t)len < n; i++) {
		const struct rr_cycle *y = &s->ring[(s->n - i) % RR_RING];
		unsigned long long ms = y->gap_us / 1000ULL;

		len += snprintf(out + len, n - (size_t)len, "%s[%s/%s %llu..%llu %llums]",
				i > 2 ? "," : "", y->kind == RR_SINGLE ? "single" : "ambiguous",
				y->mode, y->t_prev, y->t_next, ms);
	}
	if (s->n < 2 && len > 0 && (size_t)len < n)
		len += snprintf(out + len, n - (size_t)len, "none");
	return len;
}

static void rr_ev_collect_stats(struct rr_sleep_evidence *ev, const char *root)
{
	rr_ev_read(root, "/sys/power/suspend_stats/success", ev->success, sizeof(ev->success));
	rr_ev_read(root, "/sys/power/suspend_stats/fail", ev->fail, sizeof(ev->fail));
	rr_ev_read(root, "/sys/power/suspend_stats/last_failed_dev", ev->failed_dev, sizeof(ev->failed_dev));
	rr_ev_read(root, "/sys/power/suspend_stats/last_failed_errno", ev->failed_errno,
		   sizeof(ev->failed_errno));
	rr_ev_read(root, "/sys/power/suspend_stats/last_failed_step", ev->failed_step,
		   sizeof(ev->failed_step));
	rr_ev_read(root, "/sys/class/rtc/rtc0/name", ev->rtc_name, sizeof(ev->rtc_name));
}

/* ------------------------------------ firmware_class.path (build-60) ---- */
/*
 * int16-sleepu-r2 on hardware: every suspend attempt aborted while freezing
 * user space ("Last active Wakeup Source: eventpoll", errno -16, step
 * freeze). At PM_SUSPEND_PREPARE the firmware cache (fw_pm_notify() ->
 * device_cache_fw_images()) requests the Wi-Fi firmware again. A direct load
 * failed with -2, so each request fell back to the sysfs user helper; its
 * uevent (answered by the container's ueventd) woke an EPOLLWAKEUP listener
 * (healthd's uevent socket), and pm_wakeup_pending() aborted the freeze.
 *
 * Where the kernel looks (6.12): fw_get_filesystem_firmware() reads
 * "<entry>/<name>" for each firmware_class.path entry, then /lib/firmware*,
 * through kernel_read_file_from_path_initns(), which opens the path relative
 * to init_task's fs root (fs/kernel_read_file.c: get_fs_root(init_task.fs)),
 * with kernel credentials (_request_firmware() overrides them with
 * prepare_kernel_cred(&init_task)). init_task's fs_struct is this PID1's:
 * kernel_init is started with CLONE_FS (init/main.c rest_init()) and PID1
 * never chroots, pivots or unshares. Its root is the initramfs, in the
 * initial mount namespace. The container was cloned without CLONE_FS and
 * with CLONE_NEWNS, so VENDOR (mounted by the stage child at /rom/vendor,
 * then its root after MS_MOVE + chroot) exists only in the container's
 * namespace: the bootargs entry /vendor/firmware (DT, as on 4.9) names
 * nothing for the kernel here.
 *
 * Fix: PID1 sets the parameter to "/vendor/firmware,/proc/<pid>/root/vendor/
 * firmware", pid = the container's outer (global) pid. The second entry is
 * resolved in PID1's /proc (initial PID namespace) and the magic link jumps
 * into the container's root, i.e. its VENDOR mount: the directory ueventd
 * serves from. PID1 already reads the container's files the same way
 * (forward_poll(): /proc/<pid>/root/dev/crownlte/...). The link needs
 * ptrace read access, which the kernel credentials have (CAP_SYS_PTRACE;
 * Yama only restricts attach; SELinux is permissive in ROM-RAM). The first
 * entry keeps the bootargs value, so the change is purely additive. Once
 * the container is gone the second entry names a pid that is gone or one of
 * PID1's own children (no other process exists then), whose root is the
 * initramfs: -ENOENT, the same as the bootargs entry. Each entry must fit
 * the kernel's PATH_SIZE (255 bytes, NUL included).
 */
#define RR_FW_PARAM		"/sys/module/firmware_class/parameters/path"
#define RR_FW_DIR		"/vendor/firmware"
#define RR_FW_ENTRY_SIZE	255

/*
 * @out = "/vendor/firmware,/proc/<pid>/root/vendor/firmware". 0, or -EINVAL
 * (no buffer; pid <= 1: no container, and pid 1 is this PID1, whose root has
 * no /vendor/firmware) or -ENAMETOOLONG; @out is "" on any error.
 */
static int rr_fw_path_format(char *out, size_t n, long pid)
{
	char entry[RR_FW_ENTRY_SIZE];
	int len;

	if (!out || !n)
		return -EINVAL;
	out[0] = 0;
	if (pid <= 1)
		return -EINVAL;
	len = snprintf(entry, sizeof(entry), "/proc/%ld/root" RR_FW_DIR, pid);
	if (len < 0 || (size_t)len >= sizeof(entry))
		return -ENAMETOOLONG;
	len = snprintf(out, n, RR_FW_DIR ",%s", entry);
	if (len < 0 || (size_t)len >= n) {
		out[0] = 0;
		return -ENAMETOOLONG;
	}
	return 0;
}

/*
 * The parameter as read back from sysfs (the kernel joins its non-empty
 * entries with ',', sysfs appends '\n'): 1 if it is exactly @want, with or
 * without that one newline; else 0 (an entry left over from the bootargs, a
 * failed write, a short read).
 */
static int rr_fw_path_readback_ok(const char *got, const char *want)
{
	size_t n;

	if (!got || !want || !*want)
		return 0;
	n = strlen(want);
	return !strncmp(got, want, n) && (!got[n] || (got[n] == '\n' && !got[n + 1]));
}
#endif

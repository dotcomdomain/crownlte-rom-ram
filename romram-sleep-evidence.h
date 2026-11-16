/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-RAM PID1, SLEEP_OK only: the deadline restart's evidence
 * (build-44; per-cycle from build-45, Sol R3 on build-44).
 *
 * The independent timer child samples, at each of its 100 ms ticks, the
 * kernel's own per-cycle counters: /sys/power/suspend_stats/{success,fail}
 * (one pm_suspend() = exactly one of them), the sleep platform's outcome
 * counters (/sys/devices/platform/exynos9810-sleep/status: e9s_end() counts
 * every cycle, s2idle or deep, as exactly one of slept/s2idle/early/
 * aborted/refused; deep_requests/demoted count the arbiter), the RTC cell's
 * wakeup_count (one per RTC alarm event) and CLOCK_BOOTTIME minus
 * CLOCK_MONOTONIC (grows only while timekeeping is suspended: deep sleep AND
 * s2idle, whose tick_freeze() suspends it too). A window between two ticks
 * that holds exactly one pm_suspend() and exactly one platform outcome is
 * one complete cycle: its suspended time is the exact gap growth, its start
 * is at most (tick after) - (suspended time). Anything else (two cycles in
 * one window, a gap without a counted cycle, counters out of step) is
 * recorded as ambiguous. The kernel log gives a cross-check of the last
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
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* a gap growth below this is clock-read jitter, not a suspend (us) */
#define RR_GAP_MIN_US		2000ULL
#define RR_RING			4
#define RR_RTC_IRQ_NAME		"s2mps18-irq"
/* a line's buffer: with "<6>" and "\n" it stays under /dev/kmsg's 1024-byte record limit */
#define RR_LINE_MAX		1016

/* ---------------------------------------------------- the counters ---- */
struct rr_counters {
	int ok;				/* every source read */
	unsigned long long success, fail;
	unsigned long long deep_req, demoted, s2idle, slept, early, aborted, refused;
	unsigned long long rtc;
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

static void rr_read_counters(const char *root, struct rr_counters *c)
{
	char st[512];

	memset(c, 0, sizeof(*c));
	c->ok = !rr_read_ull(root, "/sys/power/suspend_stats/success", &c->success) &&
		!rr_read_ull(root, "/sys/power/suspend_stats/fail", &c->fail) &&
		!rr_read_text(root, "/sys/devices/platform/exynos9810-sleep/status", st, sizeof(st)) &&
		!rr_parse_status(st, c);
	if (rr_read_ull(root, "/sys/class/rtc/rtc0/device/power/wakeup_count", &c->rtc))
		c->rtc = 0;	/* no wake alarm RTC: d_rtc stays 0 */
}

/* ------------------------------------------------------- the cycles ---- */
enum rr_kind { RR_SINGLE = 1, RR_AMBIGUOUS };

struct rr_cycle {
	int kind;
	const char *mode;	/* deep-slept, s2idle, deep-early, deep-aborted, deep-refused, failed; merged, unexplained, inconsistent */
	unsigned long long t_prev, t_next;	/* PID1 time (ms) of the ticks around it */
	unsigned long long gap_us;		/* timekeeping suspended in the window */
	unsigned long long d_success, d_fail, d_deep_req, d_demoted;
	unsigned long long d_s2idle, d_slept, d_early, d_aborted, d_refused, d_rtc;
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
	struct rr_cycle ring[RR_RING];		/* ring[(n - 1) % RR_RING] = the newest */
};

static const struct rr_cycle *rr_newest(const struct rr_cycles *s)
{
	return s->n ? &s->ring[(s->n - 1) % RR_RING] : NULL;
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
 * One sample. @c: the counters now (c->ok false: unreadable, the window is
 * then ambiguous when it closes), @gap_us: CLOCK_BOOTTIME - CLOCK_MONOTONIC,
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
		} else if (!s->pending) {
			s->base_gap_us = gap_us;
			s->base_t = t;
			s->base.rtc = c->rtc;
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
	y->d_rtc = c->rtc >= s->base.rtc ? c->rtc - s->base.rtc : 0;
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
	if (!y->d_rtc)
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
		"deep_req=%llu demoted=%llu slept=%llu s2idle=%llu early=%llu aborted=%llu refused=%llu rtc=%llu",
		y->kind == RR_SINGLE ? "single" : "ambiguous", y->mode, y->t_prev, y->t_next, ms,
		y->t_next >= ms ? y->t_next - ms : 0, y->d_success, y->d_fail, y->d_deep_req,
		y->d_demoted, y->d_slept, y->d_s2idle, y->d_early, y->d_aborted, y->d_refused, y->d_rtc);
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
		"last_failed_errno=%s last_failed_step=%s pmsg=%d older=",
		ev->boot_ms, ev->mono_ms, ev->boot_ms >= ev->mono_ms ? ev->boot_ms - ev->mono_ms : 0,
		s->sum_gap_us / 1000ULL, ev->pending || s->pending, ev->success, ev->fail,
		ev->failed_dev, ev->failed_errno, ev->failed_step, ev->pmsg);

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
}
#endif

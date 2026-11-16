/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-RAM PID1, SLEEP_OK only (build-44): the deadline restart's
 * evidence line. The independent timer child tracks suspends (CLOCK_BOOTTIME
 * minus CLOCK_MONOTONIC grows only while the system is suspended) and, right
 * before its deadline reboot, writes one line saying why the system was
 * awake: the suspend statistics, the wake IRQ and its name, the last resume
 * reason, the RTC's wakeup count, the last suspend entry/exit in the kernel
 * log, and its own record of the last sleep. The line goes to /dev/kmsg; the
 * trial DT has no pmsg zone (pmsg-size 0), but its console zone is what the
 * returned 4.9 Lineage reads as pmsg-ramoops-0 (run-trial.sh
 * first-return-pmsg.bin), so the line survives with the cable out.
 * Included by init.c (with RR_SLEEP_OK) and romram-sleep-evidence-test.c.
 */
#ifndef ROMRAM_SLEEP_EVIDENCE_H
#define ROMRAM_SLEEP_EVIDENCE_H
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* a suspend shorter than this is not counted (two clock reads jitter < 1 ms) */
#define RR_SLEEP_MIN_MS		20ULL

struct rr_sleep_track {
	int valid;
	unsigned int sleeps;			/* suspends seen by the timer */
	unsigned long long gap_ms;		/* BOOTTIME - MONOTONIC at the last count */
	unsigned long long last_sleep_ms;	/* length of the last suspend */
	unsigned long long last_wake_ms;	/* PID1 time (elapsed) of the tick after it */
};

/* One timer tick: @gap_ms = BOOTTIME - MONOTONIC now, @elapsed_ms = PID1 time. */
static void rr_sleep_tick(struct rr_sleep_track *t, unsigned long long gap_ms,
			  unsigned long long elapsed_ms)
{
	if (!t->valid) {
		t->valid = 1;
		t->gap_ms = gap_ms;
		return;
	}
	if (gap_ms >= t->gap_ms + RR_SLEEP_MIN_MS) {
		t->sleeps++;
		t->last_sleep_ms = gap_ms - t->gap_ms;
		t->last_wake_ms = elapsed_ms;
		t->gap_ms = gap_ms;
	}
}

struct rr_sleep_evidence {
	const char *reason;
	unsigned int deadline_s;
	unsigned long long elapsed_ms, boot_ms, mono_ms;
	struct rr_sleep_track track;
	char success[16], fail[16], failed_dev[48], failed_errno[16], failed_step[24];
	char wake_irq[16], wake_irq_name[48], rtc_wakeups[16], resume_reason[96];
	char kmsg_entry[24], kmsg_exit[24];
	int pmsg;				/* 0 written, else -errno */
};

/* First line of @src, every byte outside 0x21..0x7e as '_', "-" if empty. */
static void rr_ev_clean(char *dst, size_t n, const char *src, size_t len)
{
	size_t j = 0;

	for (size_t i = 0; i < len && src[i] != '\n' && src[i] && j + 1 < n; i++)
		dst[j++] = (src[i] > 0x20 && src[i] < 0x7f) ? src[i] : '_';
	while (j && dst[j - 1] == '_')		/* trailing blanks */
		j--;
	if (!j && n > 1)
		dst[j++] = '-';
	dst[j] = 0;
}

/* @root + @path, its first line cleaned; "?<errno>" when unreadable. */
static void rr_ev_read(const char *root, const char *path, char *dst, size_t n)
{
	char p[256], buf[256];
	int fd;
	ssize_t r;

	snprintf(p, sizeof(p), "%s%s", root, path);
	fd = open(p, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
	if (fd < 0) {
		snprintf(dst, n, "?%d", errno);
		return;
	}
	r = read(fd, buf, sizeof(buf) - 1);
	if (r < 0)
		snprintf(dst, n, "?%d", errno);
	else
		rr_ev_clean(dst, n, buf, (size_t)r);
	close(fd);
}

/*
 * /proc/interrupts text: the name of IRQ @irq, the last field of its line
 * (" 123:  0  0 ... chip hwirq type  name"); "-" when absent.
 */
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
			for (const char *c = s; c < l + len; c++)
				if (*c != ' ' && (c == s || c[-1] == ' '))
					last = c;
			if (last)
				rr_ev_clean(dst, n, last, (size_t)(l + len - last));
			return;
		}
		l = e ? e + 1 : NULL;
	}
}

/* One /dev/kmsg record "pri,seq,ts_us,flags;message": the last suspend entry/exit. */
static void rr_ev_kmsg_record(struct rr_sleep_evidence *ev, const char *rec, size_t n)
{
	const char *semi = memchr(rec, ';', n), *c1, *c2;
	unsigned long long us;
	char *dst = NULL;
	size_t ml;

	if (!semi)
		return;
	c1 = memchr(rec, ',', (size_t)(semi - rec));
	c2 = c1 ? memchr(c1 + 1, ',', (size_t)(semi - c1 - 1)) : NULL;
	if (!c2)
		return;
	ml = n - (size_t)(semi + 1 - rec);
	if (ml >= 17 && !memcmp(semi + 1, "PM: suspend entry", 17))
		dst = ev->kmsg_entry;
	else if (ml >= 16 && !memcmp(semi + 1, "PM: suspend exit", 16))
		dst = ev->kmsg_exit;
	if (!dst)
		return;
	us = strtoull(c2 + 1, NULL, 10);
	snprintf(dst, sizeof(ev->kmsg_entry), "%llu.%06llu", us / 1000000ULL, us % 1000000ULL);
}

/* The line, without a newline or log level; returns its length (snprintf rules). */
static int rr_ev_format(char *out, size_t n, const struct rr_sleep_evidence *ev)
{
	return snprintf(out, n,
		"crownlte-diag: sleep_ok evidence: reason=%s elapsed_ms=%llu deadline_s=%u "
		"boottime_ms=%llu monotonic_ms=%llu suspended_ms=%llu timer_sleeps=%u "
		"last_sleep_ms=%llu last_wake_elapsed_ms=%llu last_sleep_start_elapsed_ms=%llu "
		"suspend_success=%s suspend_fail=%s last_failed_dev=%s last_failed_errno=%s "
		"last_failed_step=%s pm_wakeup_irq=%s irq_name=%s rtc0_wakeups=%s "
		"last_resume_reason=%s kmsg_last_suspend_entry_s=%s kmsg_last_suspend_exit_s=%s pmsg=%d",
		ev->reason, ev->elapsed_ms, ev->deadline_s, ev->boot_ms, ev->mono_ms,
		ev->boot_ms >= ev->mono_ms ? ev->boot_ms - ev->mono_ms : 0, ev->track.sleeps,
		ev->track.last_sleep_ms, ev->track.last_wake_ms,
		ev->track.last_wake_ms >= ev->track.last_sleep_ms ?
		ev->track.last_wake_ms - ev->track.last_sleep_ms : 0,
		ev->success, ev->fail, ev->failed_dev, ev->failed_errno, ev->failed_step,
		ev->wake_irq, ev->wake_irq_name, ev->rtc_wakeups, ev->resume_reason,
		ev->kmsg_entry, ev->kmsg_exit, ev->pmsg);
}

/*
 * The files (under @root: "" on the phone, a directory in the host test).
 * The kernel log scan and the clocks are the caller's.
 */
static void rr_ev_collect_files(struct rr_sleep_evidence *ev, const char *root,
				char *irqbuf, size_t irqbuf_size)
{
	char p[256];
	int fd;
	ssize_t r, total = 0;

	rr_ev_read(root, "/sys/power/suspend_stats/success", ev->success, sizeof(ev->success));
	rr_ev_read(root, "/sys/power/suspend_stats/fail", ev->fail, sizeof(ev->fail));
	rr_ev_read(root, "/sys/power/suspend_stats/last_failed_dev", ev->failed_dev,
		   sizeof(ev->failed_dev));
	rr_ev_read(root, "/sys/power/suspend_stats/last_failed_errno", ev->failed_errno,
		   sizeof(ev->failed_errno));
	rr_ev_read(root, "/sys/power/suspend_stats/last_failed_step", ev->failed_step,
		   sizeof(ev->failed_step));
	rr_ev_read(root, "/sys/power/pm_wakeup_irq", ev->wake_irq, sizeof(ev->wake_irq));
	rr_ev_read(root, "/sys/class/rtc/rtc0/device/power/wakeup_count", ev->rtc_wakeups,
		   sizeof(ev->rtc_wakeups));
	rr_ev_read(root, "/sys/kernel/wakeup_reasons/last_resume_reason", ev->resume_reason,
		   sizeof(ev->resume_reason));
	snprintf(ev->wake_irq_name, sizeof(ev->wake_irq_name), "-");
	snprintf(p, sizeof(p), "%s/proc/interrupts", root);
	fd = open(p, O_RDONLY | O_CLOEXEC);
	if (fd < 0 || !irqbuf_size)
		return;
	while (total + 1 < (ssize_t)irqbuf_size &&
	       (r = read(fd, irqbuf + total, irqbuf_size - 1 - (size_t)total)) > 0)
		total += r;
	close(fd);
	irqbuf[total] = 0;
	rr_ev_irq_name(irqbuf, ev->wake_irq, ev->wake_irq_name, sizeof(ev->wake_irq_name));
}
#endif

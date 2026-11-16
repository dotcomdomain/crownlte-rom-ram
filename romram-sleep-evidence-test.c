// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of romram-sleep-evidence.h (build-44, SLEEP_OK): the suspend
 * record, the file reads and cleaning, the /proc/interrupts name lookup,
 * the /dev/kmsg record parse, and the evidence line (one line, every field
 * present, under the 1024-byte /dev/kmsg record limit with the "<6>" prefix).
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

static void put(const char *root, const char *path, const char *text)
{
	char p[512], d[512];

	snprintf(p, sizeof(p), "%s%s", root, path);
	snprintf(d, sizeof(d), "%s", p);
	for (char *s = d + strlen(root) + 1; *s; s++)
		if (*s == '/') {
			*s = 0;
			mkdir(d, 0755);
			*s = '/';
		}
	FILE *f = fopen(p, "w");
	if (!f)
		abort();
	fputs(text, f);
	fclose(f);
}

static const char *field(const char *line, const char *key, char *out, size_t n)
{
	char k[64];
	const char *p;
	size_t i = 0;

	snprintf(k, sizeof(k), " %s=", key);
	p = strstr(line, k);
	if (!p)
		return NULL;
	p += strlen(k);
	while (p[i] && p[i] != ' ' && i + 1 < n) {
		out[i] = p[i];
		i++;
	}
	out[i] = 0;
	return out;
}

int main(void)
{
	struct rr_sleep_track t = { 0 };
	struct rr_sleep_evidence ev;
	char buf[1200], v[128], tmpl[] = "/tmp/rr-ev-XXXXXX", *root;
	static char irqbuf[65536];
	int n;

	/* the suspend record: jitter ignored, sleeps counted with length and wake time */
	rr_sleep_tick(&t, 1000, 2000);			/* first tick: baseline */
	CHECK(t.valid && t.sleeps == 0 && t.gap_ms == 1000);
	rr_sleep_tick(&t, 1001, 2100);			/* 1 ms clock-read jitter */
	rr_sleep_tick(&t, 1019, 2200);
	CHECK(t.sleeps == 0 && t.gap_ms == 1000);
	rr_sleep_tick(&t, 181000, 182300);		/* a 180 s deep sleep */
	CHECK(t.sleeps == 1 && t.last_sleep_ms == 180000 && t.last_wake_ms == 182300);
	rr_sleep_tick(&t, 181000, 182400);
	rr_sleep_tick(&t, 241000, 420050);		/* 60 s, woken at the 420 s deadline */
	CHECK(t.sleeps == 2 && t.last_sleep_ms == 60000 && t.last_wake_ms == 420050);

	/* cleaning */
	rr_ev_clean(v, sizeof(v), "123 s2mps18-irq\nsecond line", 27);
	CHECK(!strcmp(v, "123_s2mps18-irq"));
	rr_ev_clean(v, sizeof(v), "\n", 1);
	CHECK(!strcmp(v, "-"));
	rr_ev_clean(v, 6, "abcdefgh", 8);
	CHECK(!strcmp(v, "abcde"));
	rr_ev_clean(v, sizeof(v), "x\t\x01y  ", 6);
	CHECK(!strcmp(v, "x__y"));

	/* /proc/interrupts */
	{
		const char *pi =
			"           CPU0       CPU1\n"
			"  11:      12345      0     GICv3  27 Level     arch_timer\n"
			" 123:          3      0  gpa0-gpio-bank   1 Level     s2mps18-irq\n"
			"1123:          1      0  gpa2   4 Edge      gpio-keys: KEY_POWER\n";
		rr_ev_irq_name(pi, "123", v, sizeof(v));
		CHECK(!strcmp(v, "s2mps18-irq"));
		rr_ev_irq_name(pi, "1123", v, sizeof(v));
		CHECK(!strcmp(v, "KEY_POWER"));
		rr_ev_irq_name(pi, "12", v, sizeof(v));
		CHECK(!strcmp(v, "-"));
		rr_ev_irq_name(pi, "?61", v, sizeof(v));
		CHECK(!strcmp(v, "-"));
	}

	/* /dev/kmsg records */
	memset(&ev, 0, sizeof(ev));
	snprintf(ev.kmsg_entry, sizeof(ev.kmsg_entry), "-");
	snprintf(ev.kmsg_exit, sizeof(ev.kmsg_exit), "-");
	{
		const char *r1 = "6,900,150123456,-;PM: suspend entry (deep)\n";
		const char *r2 = "6,950,151000001,-;PM: suspend exit\n";
		const char *r3 = "6,960,160000000,-;PM: suspend entry (s2idle)\n";
		const char *r4 = "4,961,160000001,-;something else PM: suspend exit\n";
		const char *r5 = "garbage without separators";
		rr_ev_kmsg_record(&ev, r1, strlen(r1));
		rr_ev_kmsg_record(&ev, r2, strlen(r2));
		rr_ev_kmsg_record(&ev, r3, strlen(r3));
		rr_ev_kmsg_record(&ev, r4, strlen(r4));
		rr_ev_kmsg_record(&ev, r5, strlen(r5));
		CHECK(!strcmp(ev.kmsg_entry, "160.000000"));
		CHECK(!strcmp(ev.kmsg_exit, "151.000001"));
	}

	/* files under a fake root */
	root = mkdtemp(tmpl);
	CHECK(root != NULL);
	put(root, "/sys/power/suspend_stats/success", "2\n");
	put(root, "/sys/power/suspend_stats/fail", "0\n");
	put(root, "/sys/power/suspend_stats/last_failed_dev", "\n");
	put(root, "/sys/power/suspend_stats/last_failed_errno", "0\n");
	put(root, "/sys/power/suspend_stats/last_failed_step", "\n");
	put(root, "/sys/power/pm_wakeup_irq", "123\n");
	put(root, "/sys/kernel/wakeup_reasons/last_resume_reason", "123 s2mps18-irq\n");
	put(root, "/proc/interrupts", " 123:  3  0  gpa0-gpio-bank 1 Level  s2mps18-irq\n");
	/* rtc0 wakeup_count absent: "?2" (ENOENT) */
	rr_ev_collect_files(&ev, root, irqbuf, sizeof(irqbuf));
	CHECK(!strcmp(ev.success, "2") && !strcmp(ev.fail, "0") && !strcmp(ev.failed_dev, "-"));
	CHECK(!strcmp(ev.wake_irq, "123") && !strcmp(ev.wake_irq_name, "s2mps18-irq"));
	CHECK(!strcmp(ev.resume_reason, "123_s2mps18-irq"));
	CHECK(!strcmp(ev.rtc_wakeups, "?2"));

	/* the line */
	ev.reason = "deadline";
	ev.deadline_s = 420;
	ev.elapsed_ms = 420050;
	ev.boot_ms = 425000;
	ev.mono_ms = 185000;
	ev.track = t;
	ev.pmsg = -2;
	n = rr_ev_format(buf, sizeof(buf), &ev);
	printf("%s\n", buf);
	CHECK(n > 0 && (size_t)n < sizeof(buf) && !strchr(buf, '\n'));
	CHECK(field(buf, "suspended_ms", v, sizeof(v)) && !strcmp(v, "240000"));
	CHECK(field(buf, "last_sleep_start_elapsed_ms", v, sizeof(v)) && !strcmp(v, "360050"));
	CHECK(field(buf, "last_wake_elapsed_ms", v, sizeof(v)) && !strcmp(v, "420050"));
	CHECK(field(buf, "irq_name", v, sizeof(v)) && !strcmp(v, "s2mps18-irq"));
	CHECK(field(buf, "pmsg", v, sizeof(v)) && !strcmp(v, "-2"));
	CHECK(field(buf, "kmsg_last_suspend_exit_s", v, sizeof(v)) && !strcmp(v, "151.000001"));
	for (char *p = buf; *p; p++)
		CHECK(*p >= 0x20 && *p < 0x7f);

	/* worst case: every string field full, every number at its maximum */
	memset(&ev, 0, sizeof(ev));
	memset(ev.success, '9', sizeof(ev.success) - 1);
	memset(ev.fail, '9', sizeof(ev.fail) - 1);
	memset(ev.failed_dev, 'd', sizeof(ev.failed_dev) - 1);
	memset(ev.failed_errno, '9', sizeof(ev.failed_errno) - 1);
	memset(ev.failed_step, 's', sizeof(ev.failed_step) - 1);
	memset(ev.wake_irq, '9', sizeof(ev.wake_irq) - 1);
	memset(ev.wake_irq_name, 'n', sizeof(ev.wake_irq_name) - 1);
	memset(ev.rtc_wakeups, '9', sizeof(ev.rtc_wakeups) - 1);
	memset(ev.resume_reason, 'r', sizeof(ev.resume_reason) - 1);
	memset(ev.kmsg_entry, '9', sizeof(ev.kmsg_entry) - 1);
	memset(ev.kmsg_exit, '9', sizeof(ev.kmsg_exit) - 1);
	ev.reason = "initial-clock-error";
	ev.deadline_s = ~0U;
	ev.elapsed_ms = ev.boot_ms = ev.track.last_sleep_ms = ev.track.last_wake_ms = ~0ULL;
	ev.track.sleeps = ~0U;
	ev.pmsg = -2147483647;
	n = rr_ev_format(buf, sizeof(buf), &ev);
	printf("worst-case line length %d (+ \"<6>\" and newline: %d; /dev/kmsg limit 1024)\n", n, n + 4);
	CHECK(n > 0 && n + 4 <= 1024);

	{
		char cmd[600];
		snprintf(cmd, sizeof(cmd), "rm -rf -- '%s'", root);
		CHECK(system(cmd) == 0);
	}
	printf("romram-sleep-evidence-test: %d checks, %d failures\n", checks, fails);
	return fails ? 1 : 0;
}

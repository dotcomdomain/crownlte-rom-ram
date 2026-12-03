// SPDX-License-Identifier: GPL-2.0
/*
 * crownlte ROM-in-RAM, MODEM=m0 builds only: the M0 refusal probe
 * (kernel Documentation/crownlte/modem-1.md section 5, M0 PASS lines).
 *
 * Runs once in the container (init.diag.rc, after sys.boot_completed) on the
 * M0 kernel/DTB (G-CP closed). It checks the user ABI the modem stack sees
 * and drives the boot ioctls cbd cannot reach without RADIO, each chosen so
 * that TWO independent kernel rules refuse it (the closed gate, and a
 * second rule that would refuse it even with the gate open), so a broken
 * gate still cannot power the CP:
 *   SECURITY_REQ mode 1 (dump: refused when armed too), XMIT_BOOT mode 1
 *   (dump: refused when armed too), MODEM_ON / BOOT_ON / DL_START (need a
 *   CP powered in this boot), MODEM_OFF (stops only a powered CP), a 4-byte
 *   write on umts_boot0 (needs a powered CP), CP_UPLOAD (D5: log only,
 *   returns 0, no panic).
 * Never: SECURITY_REQ mode 0/2, XMIT_BOOT mode 0, FORCE_CRASH_EXIT, RESET.
 * Output: one kmsg line per check and "modem-m0-probe: PASS <n>" or
 * "FAIL <k> of <n>". No CP memory or EFS content is read or printed.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#define IO(nr) _IO('o', nr)

static int kmsg = -1, checks, fails;

static void say(const char *fmt, ...)
{
	char buf[512];
	va_list ap;
	int n;

	n = snprintf(buf, sizeof(buf), "<6>modem-m0-probe: ");
	va_start(ap, fmt);
	n += vsnprintf(buf + n, sizeof(buf) - n, fmt, ap);
	va_end(ap);
	if (n > (int)sizeof(buf) - 2)
		n = sizeof(buf) - 2;
	buf[n++] = '\n';
	if (kmsg >= 0)
		if (write(kmsg, buf, n) < 0)
			kmsg = -1;
	fwrite(buf + 3, 1, n - 3, stdout);
}

static void check(int ok, const char *what, const char *detail)
{
	checks++;
	if (!ok)
		fails++;
	say("%s %s%s%s", ok ? "ok" : "FAIL", what, detail ? ": " : "", detail ? detail : "");
}

static void exists(const char *path, int want_chr)
{
	struct stat st;
	char d[64];
	int ok = !stat(path, &st) && (!want_chr || S_ISCHR(st.st_mode));

	snprintf(d, sizeof(d), ok ? "mode %o uid %u gid %u" : "errno %d",
		 ok ? (unsigned)(st.st_mode & 07777) : (unsigned)errno, ok ? st.st_uid : 0, ok ? st.st_gid : 0);
	check(ok, path, d);
}

static void sysfs_eq(const char *path, const char *want)
{
	char buf[64] = "";
	int fd = open(path, O_RDONLY | O_CLOEXEC), n = -1;

	if (fd >= 0) {
		n = read(fd, buf, sizeof(buf) - 1);
		close(fd);
	}
	if (n > 0)
		buf[n] = 0;
	buf[strcspn(buf, "\n")] = 0;
	check(n > 0 && (!want || !strcmp(buf, want)), path, n > 0 ? buf : "unreadable");
}

/* the ioctl must fail with EPERM (refused by the gate) */
static void refused(int fd, unsigned long cmd, void *arg, const char *name)
{
	int r = ioctl(fd, cmd, arg), e = errno;
	char d[64];

	snprintf(d, sizeof(d), "ret %d errno %d", r, r < 0 ? e : 0);
	check(r == -1 && e == EPERM, name, d);
}

int main(void)
{
	static const char *const nodes[] = {
		"/dev/umts_boot0", "/dev/umts_ramdump0", "/dev/umts_ipc0", "/dev/umts_ipc1",
		"/dev/umts_rfs0", "/dev/umts_csd", "/dev/umts_router", "/dev/umts_dm0",
		"/dev/umts_cass", "/dev/multipdp", "/dev/multipdp_hiprio",
	};
	struct { unsigned long long binary; unsigned size, m_offset, b_offset, mode, len; }
		__attribute__((packed)) fw = { 0, 0, 0x10000, 0, 1, 0 };
	struct { unsigned mode, size_boot, size_main, dummy; } __attribute__((packed)) sec = { 1, 0, 0, 0 };
	char crash[512];
	char path[96];
	int fd, r, i;

	kmsg = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
	/*
	 * R7 (M0 HW r6): once per boot. After a system_server restart the
	 * framework sets sys.boot_completed=1 again and init re-runs the
	 * action that starts this probe; the first run is the evidence, a
	 * second start only says so (the marker is in the RAM /dev).
	 */
	if (mkdir("/dev/crownlte/.modem-m0-probe.ran", 0700)) {
		if (errno == EEXIST) {
			say("already ran in this boot: second start skipped (framework restart)");
			return 0;
		}
		say("FAIL cannot record the first run (errno %d)", errno);
		return 1;
	}
	say("start (M0: G-CP closed expected)");

	for (i = 0; i < (int)(sizeof(nodes) / sizeof(nodes[0])); i++)
		exists(nodes[i], 1);
	for (i = 0; i < 8; i++) {
		snprintf(path, sizeof(path), "/sys/class/net/rmnet%d", i);
		exists(path, 0);
	}
	exists("/sys/devices/platform/10000.mif_pdata/do_cp_crash", 0);
	sysfs_eq("/sys/devices/platform/10000.mif_pdata/modem_state", "OFFLINE");
	sysfs_eq("/sys/module/modem_ctrl_ss310ap/parameters/ds_detect", NULL);
	exists("/sys/devices/virtual/misc/multipdp/waketime", 0);
	exists("/sys/devices/virtual/misc/multipdp/loopback", 0);
	exists("/sys/devices/virtual/misc/multipdp/txlink", 0);
	exists("/sys/class/net/rmnet0/type", 0);
	sysfs_eq("/sys/class/net/rmnet0/type", "519");	/* ARPHRD_RAWIP */

	fd = open("/dev/umts_boot0", O_RDWR | O_CLOEXEC);
	check(fd >= 0, "open /dev/umts_boot0", fd < 0 ? strerror(errno) : NULL);
	if (fd < 0)
		goto out;

	r = ioctl(fd, IO(0x27), 0);	/* STATUS */
	{
		char d[32];

		snprintf(d, sizeof(d), "%d (0 = STATE_OFFLINE)", r);
		check(r == 0, "IOCTL_MODEM_STATUS", d);
	}
	refused(fd, IO(0x53), &sec, "SECURITY_REQ mode 1 refused");
	refused(fd, IO(0x40), &fw, "XMIT_BOOT mode 1 refused");
	refused(fd, IO(0x19), NULL, "MODEM_ON refused");
	refused(fd, IO(0x22), NULL, "BOOT_ON refused");
	refused(fd, IO(0x28), NULL, "DL_START refused");
	refused(fd, IO(0x20), NULL, "MODEM_OFF refused");
	refused(fd, IO(0x32), NULL, "DUMP_START refused");
	refused(fd, IO(0x54), NULL, "SHMEM_FULL_DUMP refused");
	{
		unsigned char hs[4] = { 0x0d, 0x90, 0x00, 0x00 };
		int w = write(fd, hs, sizeof(hs)), e = errno;
		char d[48];

		snprintf(d, sizeof(d), "ret %d errno %d", w, w < 0 ? e : 0);
		check(w == -1 && e == EPERM, "umts_boot0 write refused", d);
	}
	/* D5: log only, returns 0, the phone keeps running */
	memset(crash, 0, sizeof(crash));
	snprintf(crash, sizeof(crash), "M0 probe: D5 log-only check\x01");
	r = ioctl(fd, IO(0x35), crash);
	check(r == 0, "IOCTL_MODEM_CP_UPLOAD returned 0 (no panic, D5)", NULL);
	r = ioctl(fd, IO(0x27), 0);
	check(r == 0, "IOCTL_MODEM_STATUS after the probe (still OFFLINE)", NULL);
	close(fd);
	sysfs_eq("/sys/devices/platform/10000.mif_pdata/modem_state", "OFFLINE");
out:
	if (fails)
		say("FAIL %d of %d", fails, checks);
	else
		say("PASS %d", checks);
	return fails ? 1 : 0;
}

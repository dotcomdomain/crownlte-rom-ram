/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-in-RAM diagnostic PID1 (RECOVERY trial image).
 *
 * Reused from diagnostic-init-delayed-ufs-20261016 (hardware-tested):
 *   - independent restart timer child forked before any mount or I/O,
 *   - USB ACM gadget "crownlte_diag" (1d6b:0104) carrying /dev/kmsg,
 *   - exact-frame serial handshake; UFS first probe held until the host asks.
 * Reused from diagnostic-android-adb-20261017: Lineage init runs in its own
 * PID + mount namespace (+ cgroup namespace), owned and killed by this PID1.
 *
 * Changes for the ROM-in-RAM trial:
 *   - deadline is configurable (/crownlte/deadline_seconds, default 300 s,
 *     clamped to 60..900 s); the timer child still owns the only restart;
 *   - third host frame CROWNLTE-ROMRAM-START-1 starts the ROM stage
 *     (romram.h) once the read-only UFS probe child exited 0;
 *   - container is SIGKILLed CONTAINER_MARGIN seconds before the restart;
 *   - logcat/probe text files written by the container to its RAM /dev are
 *     forwarded over the same serial stream ("L;" and "P;" line prefixes);
 *   - larger log cache, faster drain (printk ring 128 KiB until int14 r1,
 *     512 KiB from int14 r2).
 * Build-39 (romram-handshake.h): /dev/kmsg is drained until EAGAIN right
 * after it is opened and before every gadget bind and serial open; the
 * heartbeat names the stage state (ufs_stage=ok|disabled:<reason>); a READY
 * while the stage is disabled is answered with one CROWNLTE-UFS-DISABLED-1
 * line and the cached log. The gates themselves are unchanged.
 *
 * This process never opens a block device and never writes to storage.
 * The ROM stage child opens UFS block devices read-only (BLKROSET) and mounts
 * SYSTEM/VENDOR/ODM read-only; see romram.h.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

/*
 * SLEEP_OK=1 (build.sh, -DRR_SLEEP_OK; a separate ramdisk, never the
 * default): Android may suspend the system (s2idle or deep), so the
 * container keeps /sys/power/{state,wakeup_count,mem_sleep} (romram.h 5c).
 * The deadline then runs on CLOCK_BOOTTIME: suspended time counts, and the
 * first wake after the deadline restarts the phone. The timer child also
 * arms a CLOCK_BOOTTIME_ALARM at the deadline, which wakes the system for
 * the restart where alarmtimer has a wake-capable RTC (the S-RTC DTBs);
 * elsewhere the restart waits for the next wake (press Power).
 * build-54: each suspend attempt freezes the timer child, and its wait
 * returns EINTR; that is retried (back to the deadline check, not a tick),
 * not a restart reason (rr_timer_wait() in romram-sleep-evidence.h).
 * build-60: right after the container clone, PID1 sets firmware_class.path
 * to "/vendor/firmware,/proc/<pid>/root/vendor/firmware" (fw_path_container()):
 * the kernel reads firmware relative to init_task's root, which is this
 * PID1's initramfs, not the container's VENDOR mount; without it every
 * suspend's firmware cache fell back to a uevent that aborted the freeze.
 */
#ifdef RR_SLEEP_OK
#include <stdint.h>
#include <sys/epoll.h>
#include <sys/timerfd.h>
#define RR_CLOCK		CLOCK_BOOTTIME
#define RR_SLEEP_OK_VAL		1
#else
#define RR_CLOCK		CLOCK_MONOTONIC
#define RR_SLEEP_OK_VAL		0
#endif

static int kmsg = -1;
#include "romram-cache.h"   /* history[], remember(), forward_line() */
static unsigned long long deadline_sample_elapsed_ms;
static int deadline_sample_valid;
static int timer_wait_previous_error;

#define DEADLINE_DEFAULT 300
#define DEADLINE_MIN 60
#define DEADLINE_MAX 900
#define CONTAINER_MARGIN 25     /* container SIGKILL this long before restart */
#define START_LATEST_MARGIN 60  /* refuse a ROM start this close to restart */
static unsigned int deadline_seconds = DEADLINE_DEFAULT;
static int deadline_source;     /* 0 default, 1 file, -errno file error */

static int announce(const char *fmt, ...)
{
        char buf[1024];
        va_list ap;
        int n;
        va_start(ap, fmt);
        n = vsnprintf(buf, sizeof(buf), fmt, ap);
        va_end(ap);
        if (n < 0)
                return -EINVAL;
        if ((size_t)n >= sizeof(buf))
                n = sizeof(buf) - 1;
        dprintf(STDERR_FILENO, "crownlte-diag: %s\n", buf);
        if (kmsg >= 0) {
                int written = dprintf(kmsg, "<6>crownlte-diag: %s\n", buf);
                return written < 0 ? -errno :
                       written == n + (int)strlen("<6>crownlte-diag: ") + 1 ? 0 : -EIO;
        }
        return -ENODEV;
}

static int put(const char *path, const char *value)
{
        int fd = open(path, O_WRONLY | O_CLOEXEC);
        ssize_t n;
        int error;
        if (fd < 0)
                return -errno;
        n = write(fd, value, strlen(value));
        error = n < 0 ? -errno : (n == (ssize_t)strlen(value) ? 0 : -EIO);
        close(fd);
        return error;
}

/* Read the optional deadline file from the initramfs. Called before the timer
 * fork; touches nothing but one regular ramdisk file. Any error keeps the
 * compiled default. The value is clamped, so no file can remove the deadline. */
static void load_deadline(void)
{
        char buf[32] = {0};
        int fd = open("/crownlte/deadline_seconds", O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
        ssize_t n;
        char *end;
        unsigned long v;
        if (fd < 0) {
                deadline_source = errno == ENOENT ? 0 : -errno;
                return;
        }
        n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n <= 0) {
                deadline_source = -EIO;
                return;
        }
        buf[n] = 0;
        errno = 0;
        v = strtoul(buf, &end, 10);
        if (errno || end == buf || (*end && *end != '\n')) {
                deadline_source = -EINVAL;
                return;
        }
        if (v < DEADLINE_MIN)
                v = DEADLINE_MIN;
        if (v > DEADLINE_MAX)
                v = DEADLINE_MAX;
        deadline_seconds = (unsigned int)v;
        deadline_source = 1;
}

struct devkmsg_status {
        int write_error, read_error;
        char value[16];
};

static struct devkmsg_status enable_devkmsg(void)
{
        struct devkmsg_status status = {0};
        const char *path = "/proc/sys/kernel/printk_devkmsg";
        int fd;
        ssize_t n;
        status.write_error = put(path, "on\n");
        fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) {
                status.read_error = -errno;
                return status;
        }
        n = read(fd, status.value, sizeof(status.value) - 1);
        status.read_error = n < 0 ? -errno : (n ? 0 : -EIO);
        close(fd);
        if (n > 0) {
                status.value[n] = 0;
                status.value[strcspn(status.value, "\n")] = 0;
        }
        return status;
}

static int mk(const char *path)
{
        if (mkdir(path, 0755) && errno != EEXIST)
                return -errno;
        return 0;
}

/* ------------------------------------------------------------------ USB -- */
struct usb_result {
        const char *stage;
        const char *operation;
        int error;
        char udc[256];
};

static int usb_fail(struct usb_result *result, const char *stage,
                    const char *operation, int error)
{
        result->stage = stage;
        result->operation = operation;
        result->error = error;
        return error;
}

static void usb_begin(int trace, const char *operation)
{
        if (trace)
                announce("USB begin op=%s", operation);
}

static void usb_report(const struct usb_result *result,
                       struct usb_result *previous, int *valid)
{
        if (!*valid || result->error != previous->error ||
            strcmp(result->stage, previous->stage) ||
            strcmp(result->operation, previous->operation) ||
            strcmp(result->udc, previous->udc)) {
                announce("USB result stage=%s op=%s errno=%d (%s) udc=%s",
                         result->stage, result->operation, -result->error,
                         result->error ? strerror(-result->error) : "success",
                         result->udc[0] ? result->udc : "none-enumerated");
                *previous = *result;
                *valid = 1;
        }
}

#ifdef RR_ADB
/*
 * ADB=1: a CDC NCM function next to the ACM log port in the same gadget.
 * ACM stays first (interfaces 0/1, ttyGS0, unchanged frame protocol); NCM is
 * interfaces 2/3. The device class becomes IAD/composite (EF/02/01) so the
 * host binds each function separately (Windows: usbser + in-box UsbNcm), and
 * the serial number differs so Windows creates a fresh device node instead of
 * reusing the single-function usbser binding. The NCM netdev gets a name no
 * Android tethering/ethernet regex matches. This process only creates the
 * link; the container's adb.sh configures addresses. NCM never blocks the
 * serial log: any NCM setup error, or two UDC bind failures with NCM linked,
 * drops NCM and the gadget binds ACM-only as before.
 */
#define ADB_FN "/sys/kernel/config/usb_gadget/crownlte_diag/functions/ncm.usb0"
#define ADB_LINK "/sys/kernel/config/usb_gadget/crownlte_diag/configs/c.1/ncm.usb0"
#define ADB_IFNAME "crownadb%d"
#define ADB_DEV_ADDR "02:43:52:4e:39:44"  /* phone side */
#define ADB_HOST_ADDR "02:43:52:4e:39:48" /* host side: Windows adapter MAC */
static int adb_ncm;             /* 0 not yet set up, 1 set up, -1 dropped (ACM only) */
static int adb_ncm_bind_failures;

static void adb_ncm_drop(const char *why, int error)
{
        int unlinked = unlink(ADB_LINK) ? -errno : 0;
        adb_ncm = -1;
        announce("ADB NCM dropped reason=%s errno=%d unlink=%d; gadget continues ACM-only (serial log unaffected)",
                 why, -error, -unlinked);
}

/* Attributes are written once, before the first bind; never again (an
 * earlier bind may already have registered the netdev). */
static void adb_ncm_add(int trace)
{
        static const struct { const char *attr, *value; } attrs[] = {
                { ADB_FN "/ifname", ADB_IFNAME },
                { ADB_FN "/dev_addr", ADB_DEV_ADDR },
                { ADB_FN "/host_addr", ADB_HOST_ADDR },
        };
        int error;
        if (adb_ncm < 0)
                return;
        if (!adb_ncm) {
                usb_begin(trace, "ADB mkdir ncm.usb0");
                error = mk(ADB_FN);
                if (error) {
                        adb_ncm_drop("mkdir-ncm", error);
                        return;
                }
                for (size_t i = 0; i < sizeof(attrs) / sizeof(attrs[0]); i++) {
                        usb_begin(trace, attrs[i].attr);
                        error = put(attrs[i].attr, attrs[i].value);
                        if (error) {
                                adb_ncm_drop(attrs[i].attr, error);
                                return;
                        }
                }
                adb_ncm = 1;
        }
        usb_begin(trace, "ADB link ncm.usb0");
        if (symlink(ADB_FN, ADB_LINK) && errno != EEXIST)
                adb_ncm_drop("symlink-ncm", -errno);
}

static void adb_ncm_bind_failed(int error)
{
        if (adb_ncm > 0 && ++adb_ncm_bind_failures >= 2)
                adb_ncm_drop("udc-bind-failed-twice", error);
}

static void adb_ncm_report(void)
{
        char ifname[32] = "";
        int fd;
        if (adb_ncm <= 0) {
                announce("ADB NCM not in the bound gadget (ACM only); no adb link this boot");
                return;
        }
        fd = open(ADB_FN "/ifname", O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
                ssize_t n = read(fd, ifname, sizeof(ifname) - 1);
                close(fd);
                ifname[n > 0 ? n : 0] = 0;
                ifname[strcspn(ifname, "\n")] = 0;
        }
        announce("ADB NCM bound with ACM: ifname=%s dev_addr=%s host_addr=%s class=EF/02/01 serial=crownlte-romram-adb",
                 ifname[0] ? ifname : "unreadable", ADB_DEV_ADDR, ADB_HOST_ADDR);
}
#endif

static int gadget(struct usb_result *result, int config_error, int trace)
{
        const char *base = "/sys/kernel/config/usb_gadget/crownlte_diag";
        struct dirent *de;
        DIR *udcs;
        char name[256] = {0}, path[512];
        int error;
        memset(result, 0, sizeof(*result));
        if (config_error)
                return usb_fail(result, "configfs-mount-failed", "mount configfs", config_error);
        usb_begin(trace, "open /sys/class/udc");
        udcs = opendir("/sys/class/udc");
        if (!udcs)
                return usb_fail(result, "udc-directory-open-failed", "opendir /sys/class/udc", -errno);
        errno = 0;
        while ((de = readdir(udcs))) {
                if (de->d_name[0] != '.') {
                        snprintf(name, sizeof(name), "%s", de->d_name);
                        break;
                }
        }
        error = de ? 0 : -errno;
        closedir(udcs);
        if (error)
                return usb_fail(result, "udc-enumeration-failed", "readdir /sys/class/udc", error);
        if (!name[0])
                return usb_fail(result, "udc-enumeration-empty", "readdir /sys/class/udc", -ENODEV);
        snprintf(result->udc, sizeof(result->udc), "%s", name);
#define MAKE(dir) do { \
        usb_begin(trace, "mkdir " dir); \
        error = mk(dir); \
        if (error) return usb_fail(result, "configfs-directory-failed", "mkdir " dir, error); \
} while (0)
        MAKE("/sys/kernel/config/usb_gadget/crownlte_diag");
#define SET(attr, value) do { \
        usb_begin(trace, "write " attr); \
        snprintf(path, sizeof(path), "%s/%s", base, attr); \
        int err = put(path, value); \
        if (err) return usb_fail(result, "configfs-attribute-failed", "write " attr, err); \
} while (0)
        SET("idVendor", "0x1d6b");
        SET("idProduct", "0x0104");
#ifdef RR_ADB
        SET("bDeviceClass", "0xef");
        SET("bDeviceSubClass", "0x02");
        SET("bDeviceProtocol", "0x01");
#else
        SET("bDeviceClass", "0x02");
        SET("bDeviceSubClass", "0");
        SET("bDeviceProtocol", "0");
#endif
        MAKE("/sys/kernel/config/usb_gadget/crownlte_diag/strings/0x409");
#ifdef RR_ADB
        SET("strings/0x409/serialnumber", "crownlte-romram-adb");
        SET("strings/0x409/manufacturer", "Kernel bring-up");
        SET("strings/0x409/product", "Note9 kernel diagnostic serial + adb NCM");
#else
        SET("strings/0x409/serialnumber", "crownlte-source-diagnostic");
        SET("strings/0x409/manufacturer", "Kernel bring-up");
        SET("strings/0x409/product", "Note9 kernel diagnostic serial");
#endif
        MAKE("/sys/kernel/config/usb_gadget/crownlte_diag/configs/c.1");
        MAKE("/sys/kernel/config/usb_gadget/crownlte_diag/configs/c.1/strings/0x409");
        SET("configs/c.1/strings/0x409/configuration", "Read-only diagnostic logs");
        SET("configs/c.1/MaxPower", "100");
        MAKE("/sys/kernel/config/usb_gadget/crownlte_diag/functions/acm.usb0");
        usb_begin(trace, "link acm.usb0");
        if (symlink("/sys/kernel/config/usb_gadget/crownlte_diag/functions/acm.usb0",
                    "/sys/kernel/config/usb_gadget/crownlte_diag/configs/c.1/acm.usb0")
            && errno != EEXIST)
                return usb_fail(result, "configfs-link-failed", "symlink acm.usb0", -errno);
#ifdef RR_ADB
        adb_ncm_add(trace);
#endif
        usb_begin(trace, "bind UDC");
        snprintf(path, sizeof(path), "%s/UDC", base);
        error = put(path, name);
        if (error) {
#ifdef RR_ADB
                adb_ncm_bind_failed(error);
#endif
                return usb_fail(result, "udc-bind-failed", "write UDC", error);
        }
#undef SET
#undef MAKE
        result->stage = "gadget-bound";
        result->operation = "write UDC";
#ifdef RR_ADB
        adb_ncm_report();
#endif
        return 0;
}

static void report(const char *path)
{
        char buf[4096];
        int fd;
        ssize_t n;
        fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) {
                announce("read %s: %s", path, strerror(errno));
                return;
        }
        n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n > 0) {
                buf[n] = 0;
                announce("%s:\n%s", path, buf);
        }
}

static int serial_open(int trace)
{
        struct termios tio;
        usb_begin(trace, "open /dev/ttyGS0");
        int fd = open("/dev/ttyGS0", O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0)
                return -1;
        if (!tcgetattr(fd, &tio)) {
                cfmakeraw(&tio);
                tio.c_cflag |= CLOCAL | CREAD;
                tcsetattr(fd, TCSANOW, &tio);
        }
        return fd;
}

/* ---------------------------------------------------------- deadline ----- */
static unsigned long long elapsed_ms(const struct timespec *start)
{
        struct timespec now;
        long long ms;
        if (clock_gettime(RR_CLOCK, &now))
                return 0;
        ms = (long long)(now.tv_sec - start->tv_sec) * 1000LL +
             (long long)(now.tv_nsec - start->tv_nsec) / 1000000LL;
        return ms < 0 ? 0 : (unsigned long long)ms;
}

static int deadline_reached(const struct timespec *start)
{
        struct timespec now;
        time_t seconds;
        long nanoseconds;
        if (clock_gettime(RR_CLOCK, &now)) {
                deadline_sample_valid = 0;
                return 2;
        }
        if (now.tv_sec < start->tv_sec ||
            (now.tv_sec == start->tv_sec && now.tv_nsec < start->tv_nsec)) {
                deadline_sample_valid = 0;
                return 3;
        }
        seconds = now.tv_sec - start->tv_sec;
        nanoseconds = now.tv_nsec - start->tv_nsec;
        if (nanoseconds < 0) {
                seconds--;
                nanoseconds += 1000000000;
        }
        deadline_sample_elapsed_ms = (unsigned long long)seconds * 1000 +
                                     nanoseconds / 1000000;
        deadline_sample_valid = 1;
        return now.tv_sec - start->tv_sec > (time_t)deadline_seconds ||
               (now.tv_sec - start->tv_sec == (time_t)deadline_seconds &&
                now.tv_nsec >= start->tv_nsec);
}

/* Unchanged ownership model: only this child calls reboot after fork succeeds.
 * Tick bound is a second, clock-independent limit (deadline + 30 s of ticks). */
enum deadline_event_kind { TIMER_STARTED = 1, TIMER_RESTART, TIMER_RETURNED };
enum deadline_reason { TIMER_EXPIRED = 1, TIMER_CLOCK_ERROR, TIMER_BACKWARDS,
                       TIMER_TICK_BOUND, TIMER_SLEEP_ERROR, TIMER_INITIAL_CLOCK_ERROR };
struct deadline_event {
        int kind, reason, error, sample_valid;
        unsigned long long elapsed_ms;
};
_Static_assert(sizeof(struct deadline_event) <= PIPE_BUF, "timer event must fit atomic pipe write");
static void timer_event(int fd, int kind, int reason, int error)
{
        const struct deadline_event event = {
                .kind = kind, .reason = reason, .error = error,
                .sample_valid = deadline_sample_valid,
                .elapsed_ms = deadline_sample_elapsed_ms,
        };
        ssize_t written = write(fd, &event, sizeof(event));
        if (written != (ssize_t)sizeof(event))
                return;
}

#ifdef RR_SLEEP_OK
/*
 * SLEEP_OK: a CLOCK_BOOTTIME_ALARM timerfd at the deadline (absolute, the
 * same CLOCK_BOOTTIME instant deadline_reached() tests), in an epoll set
 * with EPOLLWAKEUP: once it expires the system stays awake until this child
 * has run its next check, so a wake by the alarm cannot be lost to an
 * immediate re-suspend. Returns 0 (armed, *ep_out set) or an errno; the
 * plain 100 ms tick loop is the fallback. Whether the alarm can wake the
 * system from suspend depends on a wake-capable RTC (PID1 reports that).
 */
static int timer_wake_alarm(const struct timespec *start, int *ep_out)
{
        struct itimerspec its = { 0 };
        struct epoll_event ev = { .events = EPOLLIN | EPOLLWAKEUP };
        int tfd, ep, error;

        tfd = timerfd_create(CLOCK_BOOTTIME_ALARM, TFD_CLOEXEC | TFD_NONBLOCK);
        if (tfd < 0)
                return errno;
        its.it_value.tv_sec = start->tv_sec + (time_t)deadline_seconds;
        its.it_value.tv_nsec = start->tv_nsec;
        if (timerfd_settime(tfd, TFD_TIMER_ABSTIME, &its, NULL)) {
                error = errno;
                close(tfd);
                return error;
        }
        ep = epoll_create1(EPOLL_CLOEXEC);
        if (ep < 0) {
                error = errno;
                close(tfd);
                return error;
        }
        ev.data.fd = tfd;
        if (epoll_ctl(ep, EPOLL_CTL_ADD, tfd, &ev)) {
                error = errno;
                close(ep);
                close(tfd);
                return error;
        }
        *ep_out = ep;
        return 0;
}

#include "romram-sleep-evidence.h"

/*
 * build-60: the container's /vendor/firmware in the kernel's firmware search
 * path (why and how: romram-sleep-evidence.h, rr_fw_path_format()). Called
 * once, right after the clone, long before Android runs (the stage child
 * still has its UFS checks, mounts and rc hashing ahead). Its order against
 * the child's VENDOR mount does not matter: the kernel resolves the path at
 * each request. A failure is logged only; firmware requests then fall back
 * to the container's ueventd as before build-60.
 */
static void fw_path_container(pid_t pid)
{
        char want[96], raw[512] = { 0 }, got[512];
        int fd, error;
        ssize_t n = -1;

        error = rr_fw_path_format(want, sizeof(want), (long)pid);
        if (!error)
                error = put(RR_FW_PARAM, want);
        fd = open(RR_FW_PARAM, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
                n = read(fd, raw, sizeof(raw) - 1);
                close(fd);
        }
        if (n < 0)
                n = 0;
        raw[n] = 0;
        rr_ev_clean(got, sizeof(got), raw, (size_t)n);
        announce("firmware_class.path := %s errno=%d; reads %s: %s",
                 want[0] ? want : "-", -error, got,
                 rr_fw_path_readback_ok(raw, want) ? "match" : "MISMATCH");
}

static struct rr_cycles timer_cycles;
static char timer_irqbuf[65536];

/*
 * build-45 (Sol R3 on build-44): one sample of the per-cycle counters
 * (romram-sleep-evidence.h); a window that closes gets its wake facts.
 * build-47 (Sol R4): the clocks are read MONOTONIC, BOOTTIME, MONOTONIC and
 * a delayed sample is rejected (rr_clock_sample()); no sample, no tick.
 */
static void timer_cycle_tick(const struct timespec *start)
{
        struct rr_counters c;
        struct rr_cycle *y;
        unsigned long long gap, boot, t;

        if (rr_clock_sample(clock_gettime, &gap, &boot, &timer_cycles.clock_rejects))
                return;
        t = (boot - (rr_ts_us(start) <= boot ? rr_ts_us(start) : 0)) / 1000ULL;
        rr_read_counters("", &c);
        y = rr_cycles_tick(&timer_cycles, &c, gap, t);
        if (y)
                rr_cycle_wake(y, "", timer_irqbuf, sizeof(timer_irqbuf));
}

/* One pass over /dev/kmsg into @k (non-blocking; EPIPE = records lost). */
static void timer_kmsg_scan(struct rr_kmsg *k)
{
        static char rec[8192];
        int fd = open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC);

        rr_kmsg_init(k);
        if (fd < 0) {
                k->lost = 1;
                return;
        }
        for (int i = 0; i < 65536; i++) {
                ssize_t r = read(fd, rec, sizeof(rec));

                if (r > 0)
                        rr_kmsg_record(k, rec, (size_t)r);
                else if (r < 0 && errno == EPIPE)
                        k->lost = 1;
                else
                        break;
        }
        close(fd);
}

/*
 * build-44/45: right before the restart, the evidence lines (verdict, the
 * newest cycle, the kernel log cross-check; then totals and older cycles)
 * to /dev/kmsg, whose console copy is what the returned Lineage reads as
 * pmsg-ramoops-0, and to /dev/pmsg0 if the kernel has one. A cycle still
 * open (woken, pm_suspend() not returned yet) is waited for, up to 1 s.
 * Bounded; nothing here can stop the restart.
 */
static void timer_evidence(int reason, const struct timespec *start)
{
        static const char * const names[] = {
                [TIMER_EXPIRED] = "deadline", [TIMER_CLOCK_ERROR] = "clock-error",
                [TIMER_BACKWARDS] = "clock-backwards", [TIMER_TICK_BOUND] = "tick-bound",
                [TIMER_SLEEP_ERROR] = "sleep-error", [TIMER_INITIAL_CLOCK_ERROR] = "initial-clock-error",
        };
        const struct timespec step = { .tv_sec = 0, .tv_nsec = 50000000 };
        static struct rr_sleep_evidence ev;
        static char l1[RR_LINE_MAX], l2[RR_LINE_MAX];
        struct timespec m, b;
        int fd;

        memset(&ev, 0, sizeof(ev));
        ev.reason = reason > 0 && reason <= TIMER_INITIAL_CLOCK_ERROR ? names[reason] : "?";
        ev.deadline_s = deadline_seconds;
        ev.kill_ms = (unsigned long long)(deadline_seconds - CONTAINER_MARGIN) * 1000ULL;
        for (int i = 0; i < 20; i++) {
                timer_cycle_tick(start);
                timer_kmsg_scan(&ev.kmsg);
                if (!timer_cycles.pending && !ev.kmsg.open)
                        break;
                nanosleep(&step, NULL);
        }
        ev.pending = timer_cycles.pending;
        ev.elapsed_ms = deadline_sample_elapsed_ms;
        if (!clock_gettime(CLOCK_MONOTONIC, &m) && !clock_gettime(CLOCK_BOOTTIME, &b)) {
                ev.mono_ms = rr_ts_us(&m) / 1000ULL;
                ev.boot_ms = rr_ts_us(&b) / 1000ULL;
        }
        rr_ev_collect_stats(&ev, "");
        fd = open("/dev/pmsg0", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        ev.pmsg = fd < 0 ? -errno : 0;
        rr_ev_format1(l1, sizeof(l1), &ev, &timer_cycles);
        rr_ev_format2(l2, sizeof(l2), &ev, &timer_cycles);
        if (fd >= 0) {
                if (dprintf(fd, "%s\n%s\n", l1, l2) < 0)
                        ev.pmsg = -errno;
                close(fd);
        }
        fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
        if (fd >= 0) {
                /* one record per write */
                int w1 = dprintf(fd, "<6>%s\n", l1);
                int w2 = dprintf(fd, "<6>%s\n", l2);

                (void)w1;
                (void)w2;
                close(fd);
        }
}
#endif

static void timer_child(int fd, const struct timespec *start, int clock_failed)
{
        const struct timespec delay = { .tv_sec = 0, .tv_nsec = 100000000 };
        const unsigned int max_ticks = (deadline_seconds + 30) * 10;
        unsigned int ticks = 0;
        int reason = 0, error = 0, sample;
        int ep = -1, alarm_error = 0;
        close(STDIN_FILENO); close(STDOUT_FILENO); close(STDERR_FILENO);
#ifdef RR_SLEEP_OK
        alarm_error = clock_failed ? clock_failed : timer_wake_alarm(start, &ep);
#endif
        /* reason: 1 = the SLEEP_OK deadline wake alarm is armed (errno: why not) */
        timer_event(fd, TIMER_STARTED, ep >= 0, alarm_error);
        for (;;) {
                if (clock_failed) {
                        error = clock_failed;
                        reason = TIMER_INITIAL_CLOCK_ERROR;
                        break;
                }
                sample = deadline_reached(start);
                error = sample == 2 ? errno : 0;
#ifdef RR_SLEEP_OK
                if (sample != 2)
                        timer_cycle_tick(start);
#endif
                if (sample) {
                        reason = sample == 2 ? TIMER_CLOCK_ERROR :
                                 sample == 3 ? TIMER_BACKWARDS : TIMER_EXPIRED;
                        break;
                }
                if (ticks >= max_ticks) {
                        reason = TIMER_TICK_BOUND;
                        break;
                }
#ifdef RR_SLEEP_OK
                if (ep >= 0) {
                        struct epoll_event ev;
                        int n = epoll_wait(ep, &ev, 1, 100);
                        int wait_error = n < 0 ? errno : 0;
                        enum rr_wait outcome = rr_timer_wait(&timer_cycles, wait_error);

                        /* EINTR: the freezer (a suspend attempt); check again, no tick */
                        if (outcome == RR_WAIT_RETRY)
                                continue;
                        if (outcome == RR_WAIT_FAIL) {
                                error = wait_error;
                                reason = TIMER_SLEEP_ERROR;
                                break;
                        }
                        if (n > 0) {
                                uint64_t expiries;
                                ssize_t r = read(ev.data.fd, &expiries, sizeof(expiries));

                                (void)r;        /* the check above runs next */
                        }
                        ticks++;
                        continue;
                }
#endif
                if (nanosleep(&delay, NULL)) {
                        error = errno;
#ifdef RR_SLEEP_OK
                        if (rr_timer_wait(&timer_cycles, error) == RR_WAIT_RETRY)
                                continue;
#endif
                        reason = TIMER_SLEEP_ERROR;
                        break;
                }
#ifdef RR_SLEEP_OK
                (void)rr_timer_wait(&timer_cycles, 0);
#endif
                ticks++;
        }
#ifdef RR_SLEEP_OK
        timer_evidence(reason, start);
#endif
        timer_event(fd, TIMER_RESTART, reason, error);
        /* Default reboot only; no sync, no recovery command. */
        int result = reboot(RB_AUTOBOOT);
        error = result ? errno : 0;
        timer_event(fd, TIMER_RETURNED, reason, error);
        close(fd);
        int logfd = open("/dev/kmsg", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        if (logfd >= 0) {
                char text[256];
                int n = snprintf(text, sizeof(text),
                        "<3>crownlte-diag: independent timer restart returned result=%d errno=%d reason=%d elapsed_ms=%llu clock_sample_valid=%d; physical fallback required\n",
                        result, error, reason, deadline_sample_elapsed_ms,
                        deadline_sample_valid);
                if (n > 0 && (size_t)n < sizeof(text)) {
                        ssize_t written = write(logfd, text, n);
                        (void)written;
                }
                close(logfd);
        }
        _exit(0);
}

static pid_t timer_start(int *reader, const struct timespec *start, int clock_failed)
{
        int pipefd[2];
        struct sigaction ignore = { .sa_handler = SIG_IGN };
        pid_t child;
        sigemptyset(&ignore.sa_mask);
        if (sigaction(SIGPIPE, &ignore, NULL))
                return -1;
        if (pipe2(pipefd, O_NONBLOCK | O_CLOEXEC))
                return -1;
        for (int i = 0; i < 2; i++) {
                if (pipefd[i] >= 3)
                        continue;
                int promoted = fcntl(pipefd[i], F_DUPFD_CLOEXEC, 3);
                if (promoted < 0) {
                        int error = errno;
                        close(pipefd[0]); close(pipefd[1]);
                        errno = error;
                        return -1;
                }
                close(pipefd[i]);
                pipefd[i] = promoted;
        }
        child = fork();
        if (child < 0) {
                int error = errno;
                close(pipefd[0]); close(pipefd[1]);
                errno = error;
                return -1;
        }
        if (!child) {
                close(pipefd[0]);
                timer_child(pipefd[1], start, clock_failed);
                _exit(1);
        }
        close(pipefd[1]);
        *reader = pipefd[0];
        return child;
}

static void timer_report(int reader, pid_t child, int *reaped)
{
        struct deadline_event event;
        for (int i = 0; i < 8; i++) {
                ssize_t n = read(reader, &event, sizeof(event));
                if (n != (ssize_t)sizeof(event))
                        break;
                announce("independent timer event=%d reason=%d errno=%d elapsed_ms=%llu clock_sample_valid=%d",
                         event.kind, event.reason, event.error,
                         event.elapsed_ms, event.sample_valid);
#ifdef RR_SLEEP_OK
                if (event.kind == TIMER_STARTED) {
                        /* alarmtimer uses an RTC only if it has wake alarms */
                        int rtc = !access("/sys/class/rtc/rtc0/wakealarm", F_OK);

                        announce("sleep_ok=1: deadline on CLOCK_BOOTTIME (suspended time counts); deadline wake alarm %s errno=%d; RTC wake alarms %s: %s",
                                 event.reason ? "armed (CLOCK_BOOTTIME_ALARM, EPOLLWAKEUP)" : "NOT armed",
                                 event.error, rtc ? "available" : "not available",
                                 event.reason && rtc ? "the alarm wakes the phone for the restart" :
                                 "after the deadline the restart happens at the next wake (press Power)");
                }
#endif
                if (event.kind == TIMER_RESTART)
                        announce("diagnostic deadline reached; independent child requesting default restart; physical fallback may be required");
                if (event.kind == TIMER_RETURNED)
                        announce("independent restart syscall returned errno=%d; use physical fallback", event.error);
        }
        if (!*reaped) {
                int status;
                pid_t result = waitpid(child, &status, WNOHANG);
                if (result == child) {
                        *reaped = 1;
                        announce("independent timer child reaped status=%d; no second restart attempt will be made; physical fallback required", status);
                } else if (result < 0 && errno == ECHILD) {
                        *reaped = 1;
                        announce("independent timer child cannot be waited for errno=%d; physical fallback required", ECHILD);
                } else if (result < 0 && errno != EINTR) {
                        int error = errno;
                        if (error != timer_wait_previous_error)
                                announce("independent timer waitpid failed errno=%d; child ownership unchanged", error);
                        timer_wait_previous_error = error;
                } else if (result >= 0) {
                        timer_wait_previous_error = 0;
                }
        }
}

static void timer_start_failed(int error)
{
        int result = reboot(RB_AUTOBOOT);
        int reboot_error = result ? errno : 0;
        announce("independent timer creation failed errno=%d; immediate default restart returned result=%d errno=%d; physical fallback required",
                 error, result, reboot_error);
        for (;;) pause();
}

/* --------------------------------------------------------- handshake ----- */
/* Frames, the disabled-stage reply, the kernel log drain and the forwarding
 * writer live in romram-handshake.h (host-tested: romram-handshake-test.c). */
#include "romram-handshake.h"

/* Drain /dev/kmsg until EAGAIN before a step that can block for a while (the
 * gadget bind, the serial open), so the printk ring holds as little unread
 * log as possible while it runs. This reduces the exposure; it does not
 * remove it: a step that blocks long enough can still overflow the ring, and
 * that EPIPE still disables the stage. The bound only stops a livelock (the
 * 512 KiB ring holds at most 16384 records). */
#define KMSG_PREDRAIN_MAX 65536u
static void kmsg_predrain(struct kmsg_drain *d, struct ufs_handshake *ufs, const char *before)
{
        static int limit_reported;
        if (kmsg_drain(d, ufs, KMSG_PREDRAIN_MAX, 0) == KMSG_LIMIT && !limit_reported) {
                limit_reported = 1;
                announce("kernel log drain before %s stopped after %u records without EAGAIN; the main loop keeps draining",
                         before, KMSG_PREDRAIN_MAX);
        }
}

static void ufs_close_inherited(int serial, int reader, int timer_reader)
{
        const int fds[] = { serial, reader, timer_reader, kmsg, 0, 1, 2 };
        for (size_t i = 0; i < sizeof(fds) / sizeof(fds[0]); i++) {
                int duplicate = 0;
                if (fds[i] < 0)
                        continue;
                for (size_t j = 0; j < i; j++)
                        if (fds[j] == fds[i])
                                duplicate = 1;
                if (!duplicate)
                        close(fds[i]);
        }
        kmsg = -1;
}

static int ufs_probe_child(int serial, int reader, int timer_reader)
{
        int error;
        ufs_close_inherited(serial, reader, timer_reader);
        kmsg = open("/dev/kmsg", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        if (kmsg < 0)
                return 1;
        if (announce("UFS probe gate begin path=/sys/module/ufs_exynos9810/parameters/diagnostic_probe value=1"))
                return 1;
        error = put("/sys/module/ufs_exynos9810/parameters/diagnostic_probe", "1\n");
        if (announce("UFS probe gate end errno=%d", -error) || error)
                return 1;
        if (announce("UFS probe bind begin path=/sys/bus/platform/drivers/exynos9810-ufs/bind device=11120000.ufs"))
                return 1;
        error = put("/sys/bus/platform/drivers/exynos9810-ufs/bind", "11120000.ufs\n");
        if (announce("UFS probe bind end errno=%d", -error) || error)
                return 1;
        return 0;
}

static void ufs_start_probe(struct ufs_handshake *state, int serial, int reader,
                            int timer_reader)
{
        if (state->failed || state->attempted || !state->requested)
                return;
        state->attempted = 1;
        state->child = fork();
        if (state->child < 0) {
                ufs_fail(state, "fork", errno);
                return;
        }
        if (!state->child) {
                int result = ufs_probe_child(serial, reader, timer_reader);
                if (kmsg >= 0)
                        close(kmsg);
                _exit(result);
        }
        announce("UFS probe child pid=%ld; independent timer retains sole restart ownership",
                 (long)state->child);
}

static void ufs_reap_probe(struct ufs_handshake *state)
{
        int status;
        pid_t result;
        if (state->child <= 0 || state->reaped)
                return;
        result = waitpid(state->child, &status, WNOHANG);
        if (result == state->child) {
                state->reaped = 1;
                state->probe_status_ok = WIFEXITED(status) && !WEXITSTATUS(status);
                announce("UFS probe child reaped status=%d ok=%d; no retry", status,
                         state->probe_status_ok);
        } else if (result < 0 && errno == ECHILD) {
                state->reaped = 1;
                announce("UFS probe child unavailable errno=%d; no retry", ECHILD);
        } else if (result < 0 && errno != EINTR) {
                int error = errno;
                if (state->wait_error != error)
                        announce("UFS probe wait errno=%d; no retry", error);
                state->wait_error = error;
        }
}

static int mount_virtual(const char *type, const char *path,
                         unsigned long flags, const char *options)
{
        if (mount(type, path, type, flags, options))
                return -errno;
        return 0;
}

/* ------------------------------------------------- ROM stage container -- */
#include "romram-sha256.h"
#include "romram.h"

struct container {
        pid_t pid;
        int started, reaped, killed, wait_error, shub_done;
        unsigned long long start_ms;
};

/*
 * Sensor hub S2 (Sol R2 #2): the ROM stage runs in the CLONE_NEWPID child,
 * which is pid 1 of its own namespace only. This process is the global pid
 * 1, and only it may authorise that exact child (by its global pid) as the
 * setup task in the hub driver. After that the child, and nothing else, may
 * hand over the pinned lhd identity and the calibration; it later execs
 * Android init, the parent the kernel requires of lhd. Retried each loop
 * until the node exists (10 s at most); no authorisation = hub stays closed.
 */
/*
 * Sensor hub S2 (Sol R3 #1): ROM-RAM runs SELinux permissive, so without
 * Yama a same-uid process (gpsd, gllogd) could ptrace lhd or write its
 * memory (/proc/<pid>/mem, process_vm_writev(): all PTRACE_MODE_ATTACH).
 * Before the container that becomes Android exists (no Android process has
 * run yet), raise kernel.yama.ptrace_scope to 2: attach only with
 * CAP_SYS_PTRACE. Yama applies it inside ptrace admission for every later
 * process, every lhd start and re-exec included. The hub driver refuses the
 * setup authorisation (and every hub open and I/O) while the scope is < 2,
 * so a failure here fails closed. Read back and logged.
 */
#define SHUB_PTRACE_SCOPE "/proc/sys/kernel/yama/ptrace_scope"
static void shub_lock_ptrace(void)
{
        char v[8] = { 0 };
        int fd, error;
        if (access("/crownlte/shub-pins", F_OK))
                return;
        error = put(SHUB_PTRACE_SCOPE, "2\n");
        fd = open(SHUB_PTRACE_SCOPE, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
                if (read(fd, v, sizeof(v) - 1) < 0)
                        v[0] = 0;
                close(fd);
        }
        announce("shub ptrace lock: kernel.yama.ptrace_scope := 2 errno=%d, reads %c (needs >= 2 before Android starts)",
                 -error, v[0] ? v[0] : '?');
}

#define SHUB_SETUP_TASK "/sys/bus/spi/devices/spi20.0/setup_task"
static void shub_authorize(struct container *c, const struct timespec *start)
{
        char line[32];
        int error;
        if (!c->started || c->pid <= 0 || c->reaped || c->shub_done)
                return;
        if (access("/crownlte/shub-pins", F_OK)) {
                c->shub_done = 1;
                return;
        }
        if (access(SHUB_SETUP_TASK, W_OK)) {
                if (elapsed_ms(start) - c->start_ms > 10000) {
                        c->shub_done = 1;
                        announce("shub setup authorisation: %s absent after 10 s; the hub stays closed",
                                 SHUB_SETUP_TASK);
                }
                return;
        }
        snprintf(line, sizeof(line), "%ld\n", (long)c->pid);
        error = put(SHUB_SETUP_TASK, line);
        c->shub_done = 1;
        announce("shub setup task authorised by global pid 1: outer_pid=%ld errno=%d",
                 (long)c->pid, -error);
}

static void container_spawn(struct container *c, struct ufs_handshake *ufs,
                            const struct timespec *start)
{
        static char stack_area[1024 * 1024] __attribute__((aligned(16)));
        unsigned long long now = elapsed_ms(start);
        if (c->started || ufs->failed || !ufs->start_requested || !ufs->reaped)
                return;
        c->started = 1; /* exactly one attempt, success or not */
        if (!ufs->probe_status_ok) {
                announce("ROMRAM not started: UFS probe child did not exit 0; no retry");
                return;
        }
        if (now + (unsigned long long)START_LATEST_MARGIN * 1000ULL >
            (unsigned long long)deadline_seconds * 1000ULL) {
                announce("ROMRAM not started: only %llu ms left before restart (need >= %d s)",
                         (unsigned long long)deadline_seconds * 1000ULL - now, START_LATEST_MARGIN);
                return;
        }
        shub_lock_ptrace();     /* before any Android process exists (Sol R3 #1) */
        c->pid = clone(romram_child, stack_area + sizeof(stack_area),
                       CLONE_NEWPID | CLONE_NEWNS | CLONE_NEWUTS | SIGCHLD, NULL);
        if (c->pid < 0) {
                announce("ROMRAM clone failed errno=%d; no retry", errno);
                return;
        }
        c->start_ms = now;
        announce("ROMRAM container outer_pid=%ld started at %llu ms; SIGKILL at %u s; restart at %u s",
                 (long)c->pid, now, deadline_seconds - CONTAINER_MARGIN, deadline_seconds);
        shub_authorize(c, start);
#ifdef RR_SLEEP_OK
        fw_path_container(c->pid);      /* build-60, before Android starts */
#endif
}

static void container_poll(struct container *c, const struct timespec *start)
{
        int status;
        pid_t result;
        if (!c->started || c->pid <= 0 || c->reaped)
                return;
        result = waitpid(c->pid, &status, WNOHANG);
        if (result == c->pid) {
                c->reaped = 1;
                announce("ROMRAM container reaped outer_pid=%ld status=0x%x exited=%d code=%d signaled=%d signal=%d after %llu ms; namespace gone; no retry",
                         (long)c->pid, status, WIFEXITED(status), WIFEXITED(status) ? WEXITSTATUS(status) : -1,
                         WIFSIGNALED(status), WIFSIGNALED(status) ? WTERMSIG(status) : -1,
                         elapsed_ms(start) - c->start_ms);
                return;
        }
        if (result < 0 && errno == ECHILD) {
                c->reaped = 1;
                announce("ROMRAM container unavailable errno=ECHILD");
                return;
        }
        if (!c->killed && elapsed_ms(start) >=
            (unsigned long long)(deadline_seconds - CONTAINER_MARGIN) * 1000ULL) {
                c->killed = 1;
                int error = kill(c->pid, SIGKILL) ? errno : 0;
                announce("ROMRAM deadline teardown outer_pid=%ld SIGKILL errno=%d (kills whole PID namespace)",
                         (long)c->pid, error);
        }
}

static void forward_poll(struct forward *f, pid_t pid)
{
        char path[128], buf[65536];
        struct stat st;
        int fd;
        ssize_t n;
        snprintf(path, sizeof(path), "/proc/%ld/root/dev/crownlte/%s", (long)pid, f->name);
        fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
        if (fd < 0) {
                if (errno != f->last_error && errno != ENOENT)
                        announce("forward %s open errno=%d", f->name, errno);
                f->last_error = errno;
                return;
        }
        f->last_error = 0;
        if (!fstat(fd, &st) && st.st_size < f->offset) {
                announce("forward %s shrank (%lld < %lld); restarting at 0", f->name,
                         (long long)st.st_size, (long long)f->offset);
                f->offset = 0;
                f->partial_len = 0;
        }
        n = pread(fd, buf, sizeof(buf), f->offset);
        close(fd);
        if (n <= 0)
                return;
        f->offset += n;
        for (ssize_t i = 0; i < n; i++) {
                if (buf[i] == '\n' || f->partial_len == sizeof(f->partial)) {
                        forward_line(f, f->partial, f->partial_len);
                        f->partial_len = 0;
                        if (buf[i] == '\n')
                                continue;
                }
                f->partial[f->partial_len++] = buf[i];
        }
}

/* ------------------------------------------------------------- main ----- */
int main(void)
{
        int console, console_error = 0, reader, serial = -1, bound = 0, uname_valid;
        int mount_errors[3], directory_errors[3], config_error;
        struct devkmsg_status devkmsg;
        int usb_previous_valid = 0, serial_previous_error = 0;
        int serial_write_previous_error = 0;
        struct usb_result usb_state = { .stage = "not-attempted", .operation = "none" };
        struct usb_result usb_previous;
        const char *mount_paths[] = { "/proc", "/sys", "/dev" };
        struct timespec start = {0};
        int timer_reader = -1, timer_reaped = 0;
        pid_t timer_pid;
        int clock_failed;
        unsigned long long last_gadget = 0, last_alive = 0, last_devkmsg = 0, last_forward = 0;
        int first = 1;
        int serial_tail_nl = 1, serial_endpoints = 0;
        char record[8192], stage_text[64];
        struct kmsg_drain drain = {
                .fd = -1, .record = record, .record_size = sizeof(record),
                .rd = read, .keep = remember, .cache_len = history_length,
        };
        struct utsname uts;
        struct container box = {0};
        struct forward fwd[2] = {
                { .name = "logcat.txt", .prefix = 'L' },
                { .name = "probe.txt", .prefix = 'P' },
        };

        load_deadline();
        clock_failed = clock_gettime(RR_CLOCK, &start) ? errno : 0;
        deadline_sample_elapsed_ms = 0;
        deadline_sample_valid = !clock_failed;
        /* Fork before mounts, console output, proc reads or configfs setup. */
        timer_pid = timer_start(&timer_reader, &start, clock_failed);
        if (timer_pid < 0)
                timer_start_failed(errno);
        struct ufs_handshake ufs = {0};
        directory_errors[0] = mk("/proc");
        directory_errors[1] = mk("/sys");
        directory_errors[2] = mk("/dev");
        mount_errors[0] = mount_virtual("proc", "/proc", MS_NOSUID | MS_NOEXEC | MS_NODEV, NULL);
        devkmsg = enable_devkmsg();
        mount_errors[1] = mount_virtual("sysfs", "/sys", MS_NOSUID | MS_NOEXEC | MS_NODEV, NULL);
        mount_errors[2] = mount_virtual("devtmpfs", "/dev", MS_NOSUID, "mode=0755");
        console = open("/dev/console", O_RDWR | O_NOCTTY);
        console_error = console < 0 ? errno : 0;
        if (console >= 0) {
                dup2(console, 0); dup2(console, 1); dup2(console, 2);
                if (console > 2) close(console);
        } else {
                /*
                 * v4 kernel has CONFIG_VT=n (as 4.9): no console tty, so the
                 * kernel could not hand PID1 fds 0-2 either. Pin them to
                 * /dev/null before kmsg/serial are opened, so no later fd
                 * becomes stdio (announce() copies every line to fd 2).
                 */
                int null = open("/dev/null", O_RDWR | O_NOCTTY);
                if (null >= 0) {
                        for (int fd = 0; fd < 3; fd++)
                                if (fd != null && fcntl(fd, F_GETFD) < 0)
                                        dup2(null, fd);
                        if (null > 2) close(null);
                }
        }
        kmsg = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
        if (console < 0)
                announce("no /dev/console (errno=%d, kernel without VT); stdio pinned to /dev/null fd0=%d fd1=%d fd2=%d",
                         console_error, fcntl(0, F_GETFD) >= 0, fcntl(1, F_GETFD) >= 0,
                         fcntl(2, F_GETFD) >= 0);
        announce("printk_devkmsg write_errno=%d read_errno=%d mode=%s unlimited_confirmed=%d",
                 -devkmsg.write_error, -devkmsg.read_error,
                 devkmsg.read_error ? "unavailable" : devkmsg.value,
                 !devkmsg.write_error && !devkmsg.read_error &&
                 !strcmp(devkmsg.value, "on"));
        for (int i = 0; i < 3; i++) {
                if (directory_errors[i])
                        announce("mkdir %s: %s", mount_paths[i], strerror(-directory_errors[i]));
                if (mount_errors[i])
                        announce("mount %s: %s", mount_paths[i], strerror(-mount_errors[i]));
        }
        announce("ROMRAM PID1 running; UFS first probe held for host handshake; PID1 never opens block devices");
        announce("independent child pid=%ld owns the sole default restart attempt", (long)timer_pid);
        announce("default restart planned after %us (source=%d: 1 file, 0 default, <0 file error); container SIGKILL at %us; this message is not a restart attempt",
                 deadline_seconds, deadline_source, deadline_seconds - CONTAINER_MARGIN);
        announce("frames: %s then (after snapshot) %s then %s",
                 "CROWNLTE-UFS-READY-1", "CROWNLTE-UFS-PROBE-1", "CROWNLTE-ROMRAM-START-1");
        announce("while the stage is disabled, READY is answered with one line %s reason=<r> errno=<e> plus the cached log; PROBE and START stay ignored",
                 UFS_DISABLED);
        announce("sleep_ok=%d: %s", RR_SLEEP_OK_VAL, RR_SLEEP_OK_VAL ?
                 "SLEEP_OK ramdisk: Android may suspend (container /sys/power/state, wakeup_count, mem_sleep visible; disk, autosleep masked); deadline on CLOCK_BOOTTIME" :
                 "suspend entry points masked in the container (/sys/power/state, wakeup_count, mem_sleep, disk, autosleep)");
        uname_valid = uname(&uts) == 0;
        if (uname_valid)
                announce("kernel %s %s %s", uts.release, uts.version, uts.machine);
        report("/proc/cmdline"); report("/proc/meminfo");
        report("/crownlte/payload-id");
        config_error = mk("/sys/kernel/config");
        if (config_error)
                announce("mkdir /sys/kernel/config: %s", strerror(-config_error));
        config_error = mount_virtual("configfs", "/sys/kernel/config",
                                     MS_NOSUID | MS_NOEXEC | MS_NODEV, NULL);
        if (config_error)
                announce("mount /sys/kernel/config: %s", strerror(-config_error));
        reader = open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (reader < 0)
                announce("kernel log reader: %s", strerror(errno));
        drain.fd = reader;
        kmsg_predrain(&drain, &ufs, "the main loop (reader just opened)");
        if (reader < 0 || kmsg < 0 || devkmsg.write_error || devkmsg.read_error ||
            strcmp(devkmsg.value, "on"))
                ufs_fail(&ufs, "logging-unavailable", ENODEV);
        for (;;) {
                unsigned long long now = elapsed_ms(&start);
                if (!clock_failed)
                        (void)deadline_reached(&start);
                timer_report(timer_reader, timer_pid, &timer_reaped);
                if (!bound && (first || now - last_gadget >= 1000)) {
                        kmsg_predrain(&drain, &ufs, "gadget bind");
                        last_gadget = now;
                        bound = gadget(&usb_state, config_error, first) == 0;
                        usb_report(&usb_state, &usb_previous, &usb_previous_valid);
                }
                if (serial < 0 && bound && (first || now - last_gadget >= 1000)) {
                        kmsg_predrain(&drain, &ufs, "serial open");
                        last_gadget = now;
                        serial = serial_open(first);
                        int error = serial < 0 ? errno : 0;
                        if (error != serial_previous_error || (!error && first))
                                announce("serial open errno=%d (%s)", error,
                                         error ? strerror(error) : "success");
                        serial_previous_error = error;
                        /* After an earlier endpoint the host may hold a
                         * partial line: a gap is pending, the restart
                         * begins with a newline. */
                        ufs_serial_reopened(&ufs, &history_sent, &serial_tail_nl,
                                            &history_gap, serial_endpoints > 0);
                        if (serial >= 0)
                                serial_endpoints++;
                }
                ufs_input_poll(&ufs, serial);
                if (ufs.done_requested == 1) {
                        int result, error;

                        ufs.done_requested = 2;	/* one attempt; the deadline stays armed */
                        announce("host DONE frame accepted after %llu ms; early default restart", now);
                        result = reboot(RB_AUTOBOOT);
                        error = result ? errno : 0;
                        announce("early restart returned result=%d errno=%d; deadline restart still armed", result, error);
                }
                /* Drain the printk ring fast (romram-handshake.h; 512 KiB
                 * since int14 r2); Lineage init is chatty. The first EAGAIN
                 * here announces the readiness snapshot. */
                (void)kmsg_drain(&drain, &ufs, 4096, 1);
                if (box.started && box.pid > 0 && !box.reaped && now - last_forward >= 200) {
                        last_forward = now;
                        for (int i = 0; i < 2; i++)
                                forward_poll(&fwd[i], box.pid);
                }
                /* After READY (or READY while the stage is disabled): owed
                 * DISABLED lines first, at a line boundary, then the log. */
                if (serial >= 0) {
                        size_t written;
                        int error = ufs_forward(&ufs, serial, write, history, history_len,
                                                &history_sent, &serial_tail_nl, &history_gap,
                                                &written);
                        if (written)
                                serial_write_previous_error = 0;
                        if (error) {
                                if (error != serial_write_previous_error)
                                        announce("serial write errno=%d (%s); closing serial endpoint",
                                                 error, strerror(error));
                                serial_write_previous_error = error;
                                if (!ufs.attempted)
                                        ufs_fail(&ufs, "serial-write", error);
                                close(serial); serial = -1;
                        }
                }
                /* After the probe stage the snapshot offsets are no longer
                 * used: drop bytes the host already received so the cache
                 * only ever discards unsent data, and rarely memmoves
                 * (romram-cache.h; the stream continues byte-exact). */
                if (ufs.attempted)
                        history_compact(1024 * 1024);
                ufs_start_probe(&ufs, serial, reader, timer_reader);
                ufs_reap_probe(&ufs);
                container_spawn(&box, &ufs, &start);
                container_poll(&box, &start);
                shub_authorize(&box, &start);
                if (now - last_devkmsg >= 5000) {
                        last_devkmsg = now;
                        char value[16] = {0};
                        int fd = open("/proc/sys/kernel/printk_devkmsg", O_RDONLY | O_CLOEXEC);
                        if (fd >= 0) {
                                ssize_t r = read(fd, value, sizeof(value) - 1);
                                close(fd);
                                if (r > 0 && strncmp(value, "on", 2)) {
                                        int error = put("/proc/sys/kernel/printk_devkmsg", "on\n");
                                        announce("printk_devkmsg was %.*s; rewrite on errno=%d",
                                                 (int)strcspn(value, "\n"), value, -error);
                                }
                        }
                }
                if (first || now - last_alive >= 15000) {
                        last_alive = now;
                        announce("alive elapsed_ms=%llu deadline_s=%u USB stage=%s errno=%d udc=%s ready=%d probe_req=%d probe_ok=%d start_req=%d container=%ld reaped=%d killed=%d cache=%zu sent=%zu cache_dropped=%llu kmsg_lost=%llu kernel=%s ufs_stage=%s ufs_errno=%d sleep_ok=%d",
                                 now, deadline_seconds, usb_state.stage, -usb_state.error,
                                 usb_state.udc[0] ? usb_state.udc : "none", ufs.ready,
                                 ufs.requested, ufs.probe_status_ok, ufs.start_requested,
                                 (long)box.pid, box.reaped, box.killed, history_len, history_sent,
                                 history_dropped, drain.lost,
                                 uname_valid ? uts.release : "unavailable",
                                 ufs_stage_text(&ufs, stage_text, sizeof(stage_text)),
                                 ufs.failed ? ufs.fail_errno : 0, RR_SLEEP_OK_VAL);
                }
                first = 0;
                {
                        /* Short sleep while a backlog exists, else 50 ms. */
                        int backlog = serial >= 0 && (ufs.ready || ufs.forward) &&
                                      (history_sent < history_len || ufs.dis_owed);
                        const struct timespec delay = { .tv_sec = 0,
                                .tv_nsec = backlog ? 2000000 : 50000000 };
                        nanosleep(&delay, NULL);
                }
        }
}

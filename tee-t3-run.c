/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte TEE T3 runner (static, root, started by tee-t3.sh). Extends the T2
 * runner (tee-t2-run.c, unchanged) for the stages of tee-t3-design.md:
 *
 *   a0 a1 a2  keymaster TA via the dedicated client crownlte-t3-km
 *   b0 b1     gatekeeper TA via the dedicated client crownlte-t3-gk
 *   r1a       TEE R1 (Documentation/crownlte/tee-r1.md in the kernel): the
 *             read-only RPMB relay must be ready; drivers sec/TIMA/
 *             CryptoManager; keymaster TA open/close (client stage a0)
 *   r1b       r1a + gatekeeper TA open/close (second client, stage b0)
 *
 * Modes:
 *   check              pre-flight: stage file == compiled stage, kernel guard
 *                      on, DT pin lists byte-exact for this stage, pin counts,
 *                      vendor blob hashes, container masks, no /dev/bsg|sg*.
 *   supervise TAG SECS TRACE ARGS...
 *                      bounded strace of "tee-t3-run ARGS..." (own process
 *                      group; time, trace-size and SIGTERM stop it).
 *   daemon             T2 daemon (private user node, uid 1000, no_new_privs,
 *                      seccomp) plus -r preloads of exactly the pinned drivers
 *                      of this stage; LOAD_DRIVER allowed only then.
 *   client [IDX]       private mount namespace for stage client IDX (0, or 1
 *                      for r1b), own pid namespace + fresh /proc
 *                      (hidepid=invisible), then pid 2: uid 1000 + seccomp +
 *                      exec of the client.
 *   rpmb-wait SECS     R1 stages: wait until the relay reports ready=1.
 *   rpmb-gate          R1 stages: the R1 STOP gate (r1_stop_gate(): no sticky
 *                      STOP, kernel latch armed and clear, relay clean, no
 *                      fatal kmsg line); also run by check and inside every
 *                      client launch right before the client starts; exit 0
 *                      only when it passes.
 *   rpmb-stats TAG     R1 stages: print the relay counters; with TAG "end"
 *                      also the retry-aware R1 verdict (rpmb_end_problems).
 *
 * Every line on stdout starts with "T3 " (stdout is /dev/crownlte/probe.txt).
 */
#define _GNU_SOURCE
#include <sys/types.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/mount.h>
#include <sys/sysmacros.h>
#include <sys/syscall.h>
#include <grp.h>
#include <unistd.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <stdlib.h>
#include <stddef.h>
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <dirent.h>
#include <linux/seccomp.h>
#include <linux/filter.h>
#include <linux/audit.h>
#include <sys/klog.h>
#include "romram-sha256.h"

#ifndef T3_STAGE
#error "build with -DT3_STAGE=\"a0|a1|a2|b0|b1|r1a|r1b\""
#endif
#ifndef T3_CLIENT_SHA
#error "build with -DT3_CLIENT_SHA=\"<sha256 of t3-client>\""
#endif
/* r1b only: the second client (gatekeeper), /dev/crownlte/t3-client2 */
#ifndef T3_CLIENT2_SHA
#define T3_CLIENT2_SHA ""
#endif

#define T3(...) printf("T3 " __VA_ARGS__)
#define T3E(...) fprintf(stderr, "T3 " __VA_ARGS__)

/* aarch64 syscall numbers (asm-generic); the fixture runs on the build host. */
#define T3_NR_ioctl		29
#define T3_NR_mknodat		33
#define T3_NR_umount2		39
#define T3_NR_mount		40
#define T3_NR_pivot_root	41
#define T3_NR_chroot		51
#define T3_NR_unshare		97
#define T3_NR_kexec_load	104
#define T3_NR_init_module	105
#define T3_NR_delete_module	106
#define T3_NR_ptrace		117
#define T3_NR_reboot		142
#define T3_NR_socket		198
#define T3_NR_socketpair	199
#define T3_NR_add_key		217
#define T3_NR_request_key	218
#define T3_NR_keyctl		219
#define T3_NR_swapon		224
#define T3_NR_swapoff		225
#define T3_NR_perf_event_open	241
#define T3_NR_open_by_handle_at	265
#define T3_NR_setns		268
#define T3_NR_process_vm_writev	271
#define T3_NR_finit_module	273
#define T3_NR_bpf		280
#define T3_NR_kexec_file_load	294
#define T3_NR_clone		220
#define T3_NR_process_vm_readv	270
#define T3_NR_io_uring_setup	425
#define T3_NR_io_uring_enter	426
#define T3_NR_io_uring_register	427
#define T3_NR_open_tree		428
#define T3_NR_move_mount	429
#define T3_NR_fsopen		430
#define T3_NR_fsconfig		431
#define T3_NR_fsmount		432
#define T3_NR_fspick		433
#define T3_NR_pidfd_open	434
#define T3_NR_clone3		435
#define T3_NR_pidfd_getfd	438
#define T3_NR_mount_setattr	442
/* clone() flags that create namespaces (CLONE_NEWNS|NEWCGROUP|NEWUTS|NEWIPC|
 * NEWUSER|NEWPID|NEWNET); clone() only takes the low 32 bits. */
#define T3_CLONE_NEWNS_ANY	0x7e020000u
#ifdef __aarch64__
_Static_assert(T3_NR_clone == __NR_clone && T3_NR_clone3 == __NR_clone3 &&
	       T3_NR_process_vm_readv == __NR_process_vm_readv &&
	       T3_NR_io_uring_setup == __NR_io_uring_setup &&
	       T3_NR_io_uring_enter == __NR_io_uring_enter &&
	       T3_NR_io_uring_register == __NR_io_uring_register &&
	       T3_NR_open_tree == __NR_open_tree && T3_NR_move_mount == __NR_move_mount &&
	       T3_NR_fsopen == __NR_fsopen && T3_NR_fsconfig == __NR_fsconfig &&
	       T3_NR_fsmount == __NR_fsmount && T3_NR_fspick == __NR_fspick &&
	       T3_NR_pidfd_open == __NR_pidfd_open && T3_NR_pidfd_getfd == __NR_pidfd_getfd &&
	       T3_NR_mount_setattr == __NR_mount_setattr,
	       "aarch64 syscall numbers (T3 S2)");
_Static_assert(T3_CLONE_NEWNS_ANY == (CLONE_NEWNS | CLONE_NEWCGROUP | CLONE_NEWUTS | CLONE_NEWIPC |
				      CLONE_NEWUSER | CLONE_NEWPID | CLONE_NEWNET), "clone ns flags");
#endif
#ifdef __aarch64__
_Static_assert(T3_NR_ioctl == __NR_ioctl && T3_NR_socket == __NR_socket &&
	       T3_NR_mount == __NR_mount && T3_NR_umount2 == __NR_umount2 &&
	       T3_NR_ptrace == __NR_ptrace && T3_NR_unshare == __NR_unshare &&
	       T3_NR_setns == __NR_setns && T3_NR_bpf == __NR_bpf &&
	       T3_NR_mknodat == __NR_mknodat && T3_NR_socketpair == __NR_socketpair &&
	       T3_NR_pivot_root == __NR_pivot_root && T3_NR_chroot == __NR_chroot &&
	       T3_NR_kexec_load == __NR_kexec_load && T3_NR_kexec_file_load == __NR_kexec_file_load &&
	       T3_NR_init_module == __NR_init_module && T3_NR_finit_module == __NR_finit_module &&
	       T3_NR_delete_module == __NR_delete_module && T3_NR_reboot == __NR_reboot &&
	       T3_NR_swapon == __NR_swapon && T3_NR_swapoff == __NR_swapoff &&
	       T3_NR_perf_event_open == __NR_perf_event_open &&
	       T3_NR_process_vm_writev == __NR_process_vm_writev &&
	       T3_NR_open_by_handle_at == __NR_open_by_handle_at && T3_NR_keyctl == __NR_keyctl &&
	       T3_NR_add_key == __NR_add_key && T3_NR_request_key == __NR_request_key,
	       "aarch64 syscall numbers");
#endif

/* MobiCore ioctls (6.12 public mc_admin.h / mc_user.h). */
#define MC_GET_DRIVER_REQUEST	0x80204d00u	/* admin */
#define MC_GET_INFO		0x80084d01u
#define MC_LOAD_DRIVER		0x40184d02u
#define MC_LOAD_TOKEN		0x40184d03u
#define MC_LOAD_CHECK		0x40184d04u
#define MC_OPEN_SESSION		0xc0404d00u	/* user node */
#define MC_OPEN_TRUSTLET	0xc0284d01u
#define MC_CLOSE		0x00004d02u
#define MC_NOTIFY		0x00004d03u
#define MC_WAIT			0x400c4d04u
#define MC_MAP			0xc0284d05u
#define MC_UNMAP		0x40284d06u
#define MC_ERR			0xc0084d07u
#define MC_HAS_SESSIONS		0x00004d08u
#define MC_VERSION		0x80604d09u

/* ------------------------------------------------------------ pins */
struct t3_blob {
	const char *file;	/* in /vendor/app/mcRegistry */
	const char *sha;
	unsigned char uuid[16];
};
static const struct t3_blob KM = {"ffffffff00000000000000000000003e.tlbin",
	"40dbc984ecd447995b7a0021a1e0c8e621573089422fe74814b42d5c84211ea7",
	{0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x3e}};
static const struct t3_blob GK = {"08130000000000000000000000000000.tlbin",
	"5062a6b0d27a8ebd891f51abd11533247bc6c6009c5f5ace0b98ffdbd07c3f57",
	{0x08, 0x13, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}};
static const struct t3_blob SEC = {"FFFFFFFF000000000000000000000001.drbin",
	"7f64cbdd78e2da8cb5f2d8b951b1cb3c7e5a3e15badc1263883bb9c973f21caf",
	{0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01}};
static const struct t3_blob TIMA = {"ffffffffd0000000000000000000000a.tlbin",
	"a78e0c874a99d79e96af5c464d093ae41f31f07e885c7de30cb4effab0d64fa8",
	{0xff, 0xff, 0xff, 0xff, 0xd0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x0a}};
static const struct t3_blob CM = {"ffffffffd00000000000000000000016.tlbin",
	"baa9a8cd23afa8db5afec1a21a3f38fef3e2ae96776868b093740a7864667a1e",
	{0xff, 0xff, 0xff, 0xff, 0xd0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x16}};

/* Vendor client libraries (tee-t3-design.md Appendix A). */
struct t3_file { const char *path, *sha; };
static const struct t3_file KM_LIBS[] = {
	{"/vendor/lib64/hw/keystore.mdfpp.so", "9f3f1567ccf9a24e00b111b9a08fc885147e497a964f2a0a0729fb6fc423f02b"},
	{"/vendor/lib64/libkeymaster2_mdfpp.so", "24e981206e9fd001f07ba76a3f7c39781b142f796e6f69d0a5202edba87def12"},
	{"/vendor/lib64/libkeymaster_helper_vendor.so", "b79741c2de3c925aa63f7768a9dfe145788b5167da19c09f90058d51603049f6"},
	{"/vendor/lib64/libMcClient.so", "3606fe238f5a93d89578139c346d08840a7d2745dcc2ebecef048a5ef4e669d1"},
	{NULL, NULL},
};
static const struct t3_file GK_LIBS[] = {
	{"/vendor/lib64/libMcClient.so", "3606fe238f5a93d89578139c346d08840a7d2745dcc2ebecef048a5ef4e669d1"},
	{NULL, NULL},
};
#define DAEMON_SHA "c7f6275bfa7715c4eb927f16123e90d6ad9bafeae8c7e5f03e8f720da8875073"

struct t3_client {
	const char *name;			/* basename under /vendor/bin */
	const char *arg;			/* the client's own stage argument */
	const struct t3_blob *trustlet;		/* the TA it opens (pinned) */
	const struct t3_file *libs;		/* unmasked in its namespace */
};
#define KMC(a) {"crownlte-t3-km", a, &KM, KM_LIBS}
#define GKC(a) {"crownlte-t3-gk", a, &GK, GK_LIBS}

struct t3_stage {
	const char *name;
	struct t3_client clients[2];		/* run in this order; name NULL = none */
	const struct t3_blob *drivers[4];	/* pinned = preloaded, in this order */
	const char *what;
	int rpmb_ro;				/* TEE R1: read-only RPMB relay required */
};
static const struct t3_stage STAGES[] = {
	{"a0", {KMC("a0")}, {NULL}, "keymaster TA open/close; no drivers", 0},
	{"a1", {KMC("a1")}, {NULL}, "keymaster TA open, addRngEntropy, close; no drivers", 0},
	{"a2", {KMC("a2")}, {&SEC, &TIMA, &CM, NULL},
	 "drivers sec/TIMA/CryptoManager; keymaster open, configure(160000, 202608), addRngEntropy, close", 0},
	{"b0", {GKC("b0")}, {NULL}, "gatekeeper TA open/close only; no command; no drivers", 0},
	{"b1", {GKC("b1")}, {&CM, NULL},
	 "driver CryptoManager; gatekeeper TA + ONE verify (fake uid 0x7ffffff0, bounded 15 s)", 0},
	{"r1a", {KMC("a0")}, {&SEC, &TIMA, &CM, NULL},
	 "TEE R1-a: read-only RPMB relay; drivers sec/TIMA/CryptoManager; keymaster TA open/close, no command", 1},
	{"r1b", {KMC("a0"), GKC("b0")}, {&SEC, &TIMA, &CM, NULL},
	 "TEE R1-b: read-only RPMB relay; drivers sec/TIMA/CryptoManager; keymaster TA open/close, then gatekeeper TA open/close; no command", 1},
};
static const struct t3_stage *st;
static const char *const CLIENT_BIN[2] = {"/dev/crownlte/t3-client", "/dev/crownlte/t3-client2"};
static const char *const CLIENT_SHA[2] = {T3_CLIENT_SHA, T3_CLIENT2_SHA};

static int nclients(const struct t3_stage *s)
{
	return s->clients[1].name ? 2 : 1;
}

static int ndrivers(const struct t3_stage *s)
{
	int n = 0;

	while (n < 4 && s->drivers[n])
		n++;
	return n;
}

/* ------------------------------------------------------------ helpers */
static int read_text(const char *path, char *buf, size_t n)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	ssize_t r;

	if (fd < 0)
		return -1;
	r = read(fd, buf, n - 1);
	close(fd);
	if (r < 0)
		return -1;
	buf[r] = 0;
	return (int)r;
}

static int read_bin(const char *path, unsigned char *buf, size_t n)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	ssize_t r;

	if (fd < 0)
		return -1;
	r = read(fd, buf, n);
	close(fd);
	return (int)r;
}

/* sha256 hex of a regular file (no symlinks), -1 on error */
static int sha_file(const char *path, char hex[65], unsigned long long *size)
{
	static unsigned char buf[65536];
	struct rom_sha s;
	struct stat sb;
	ssize_t r;
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);

	if (fd < 0)
		return -1;
	if (fstat(fd, &sb) || !S_ISREG(sb.st_mode)) {
		close(fd);
		return -1;
	}
	rom_sha_init(&s);
	*size = 0;
	while ((r = read(fd, buf, sizeof(buf))) > 0) {
		rom_sha_update(&s, buf, (size_t)r);
		*size += (unsigned long long)r;
	}
	close(fd);
	if (r < 0)
		return -1;
	rom_sha_hex(&s, hex);
	return 0;
}

static int check_sha(const char *path, const char *want)
{
	char hex[65];
	unsigned long long size = 0;

	if (sha_file(path, hex, &size)) {
		T3("FAIL cannot hash %s errno=%d\n", path, errno);
		return -1;
	}
	if (strcmp(hex, want)) {
		T3("FAIL %s sha256 %s != pinned %s\n", path, hex, want);
		return -1;
	}
	T3("verified %s bytes=%llu sha256=%s\n", path, size, hex);
	return 0;
}

static int blob_path(const struct t3_blob *b, char *out, size_t n)
{
	return snprintf(out, n, "/vendor/app/mcRegistry/%s", b->file) >= (int)n ? -1 : 0;
}

static int hexval(char c)
{
	return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/* DT pin bytes = uuid(16) + sha256(32) */
static void pin_bytes(const struct t3_blob *b, unsigned char out[48])
{
	memcpy(out, b->uuid, 16);
	for (int i = 0; i < 32; i++)
		out[16 + i] = (unsigned char)(hexval(b->sha[2 * i]) << 4 | hexval(b->sha[2 * i + 1]));
}

/* No storage pass-through nodes may exist: /dev/bsg/ (SCSI generic over bsg,
 * the RPMB W-LU path) and /dev/sg* (CHR_DEV_SG is off; checked anyway). */
static int no_scsi_passthrough(void)
{
	DIR *d;
	struct dirent *e;
	int bad = 0, n = 0;

	d = opendir("/dev/bsg");
	if (d) {
		while ((e = readdir(d)))
			if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) {
				T3("FAIL /dev/bsg/%s exists\n", e->d_name);
				bad++;
			}
		closedir(d);
	} else if (errno != ENOENT) {
		T3("FAIL cannot list /dev/bsg errno=%d\n", errno);
		return -1;
	}
	d = opendir("/dev");
	if (!d) {
		T3("FAIL cannot list /dev errno=%d\n", errno);
		return -1;
	}
	while ((e = readdir(d))) {
		n++;
		if (!strncmp(e->d_name, "sg", 2) || !strncmp(e->d_name, "bsg", 3) ||
		    !strncmp(e->d_name, "sd", 2) || !strcmp(e->d_name, "ufs-srpmb")) {
			struct stat sb;
			char p[300];

			snprintf(p, sizeof(p), "/dev/%s", e->d_name);
			if (!lstat(p, &sb) && (S_ISCHR(sb.st_mode) || S_ISBLK(sb.st_mode))) {
				T3("FAIL storage pass-through node %s exists\n", p);
				bad++;
			}
		}
	}
	closedir(d);
	if (bad || n < 3)
		return -1;
	return 0;
}

/* ------------------------------------------------------------ seccomp */
struct t3_prog {
	struct sock_filter f[256];
	unsigned n;
};
static void ins(struct t3_prog *p, unsigned short code, unsigned k, unsigned char jt, unsigned char jf)
{
	if (p->n < sizeof(p->f) / sizeof(p->f[0]))
		p->f[p->n] = (struct sock_filter){code, jt, jf, k};
	p->n++;
}
static void ret(struct t3_prog *p, unsigned k)
{
	ins(p, BPF_RET | BPF_K, k, 0, 0);
}
static void if_eq_ret(struct t3_prog *p, unsigned k, unsigned r)
{
	ins(p, BPF_JMP | BPF_JEQ | BPF_K, k, 0, 1);
	ret(p, r);
}
static void ld(struct t3_prog *p, unsigned off)
{
	ins(p, BPF_LD | BPF_W | BPF_ABS, off, 0, 0);
}
/* "if (nr == X) { ...block that always returns... }" */
static unsigned begin_nr(struct t3_prog *p, unsigned nr)
{
	ld(p, offsetof(struct seccomp_data, nr));
	ins(p, BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 0);
	return p->n - 1;
}
static int end_nr(struct t3_prog *p, unsigned at)
{
	unsigned skip = p->n - at - 1;

	if (skip > 255 || p->n > sizeof(p->f) / sizeof(p->f[0]))
		return -1;
	p->f[at].jf = (unsigned char)skip;
	return 0;
}
static void arch_check(struct t3_prog *p)
{
	ld(p, offsetof(struct seccomp_data, arch));
	ins(p, BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_AARCH64, 1, 0);
	ret(p, SECCOMP_RET_KILL_PROCESS);
}
/* ioctl block: exact 'M' allow list, any other 'M' (type byte 0x4d) -> EPERM */
static void mc_ioctls(struct t3_prog *p, const unsigned *allow, unsigned n)
{
	ld(p, offsetof(struct seccomp_data, args[1]));	/* low 32 bits (LE) */
	for (unsigned i = 0; i < n; i++)
		if_eq_ret(p, allow[i], SECCOMP_RET_ALLOW);
	ins(p, BPF_ALU | BPF_AND | BPF_K, 0xff00, 0, 0);
	if_eq_ret(p, 0x4d00, SECCOMP_RET_ERRNO | EPERM);
	ret(p, SECCOMP_RET_ALLOW);
}

/* io_uring would run socket/file operations without the filtered syscalls
 * (IORING_OP_SOCKET etc.): ENOSYS, as on a kernel without io_uring. Neither
 * the vendor daemon/HAL libraries nor bionic use it (no syscall() import, no
 * svc with these numbers). */
static void no_io_uring(struct t3_prog *p)
{
	ld(p, offsetof(struct seccomp_data, nr));
	if_eq_ret(p, T3_NR_io_uring_setup, SECCOMP_RET_ERRNO | ENOSYS);
	if_eq_ret(p, T3_NR_io_uring_enter, SECCOMP_RET_ERRNO | ENOSYS);
	if_eq_ret(p, T3_NR_io_uring_register, SECCOMP_RET_ERRNO | ENOSYS);
}

/* Daemon: the T2 v3 list; LOAD_DRIVER only in stages with pinned drivers.
 * LOAD_CHECK, OPEN_TRUSTLET and all GP_* stay refused. No io_uring. */
static int build_daemon_filter(struct t3_prog *p, int load_driver)
{
	unsigned allow[16] = {MC_GET_DRIVER_REQUEST, MC_GET_INFO, MC_LOAD_TOKEN, MC_VERSION,
			      MC_HAS_SESSIONS, MC_OPEN_SESSION, MC_CLOSE, MC_NOTIFY, MC_WAIT,
			      MC_MAP, MC_UNMAP, MC_ERR};
	unsigned n = 12, at;

	if (load_driver)
		allow[n++] = MC_LOAD_DRIVER;
	p->n = 0;
	arch_check(p);
	at = begin_nr(p, T3_NR_ioctl);
	mc_ioctls(p, allow, n);
	if (end_nr(p, at))
		return -1;
	no_io_uring(p);
	ret(p, SECCOMP_RET_ALLOW);
	return p->n <= sizeof(p->f) / sizeof(p->f[0]) ? 0 : -1;
}

/* Client: user-node session ioctls only (no OPEN_SESSION, no GP, no admin);
 * sockets only AF_UNIX/SOCK_DGRAM (liblog), and no io_uring (ENOSYS), which
 * could open sockets without socket(); no mount (old and new API)/ptrace/
 * namespace (unshare, setns, clone with CLONE_NEW*, clone3 -> ENOSYS)/
 * module/key/bpf/mknod/cross-process memory or fd (process_vm_*, pidfd_open,
 * pidfd_getfd) syscalls. execve stays possible for the one exec of the
 * client; the client then adds its own no-exec layer (t3-bionic.h). */
static int build_client_filter(struct t3_prog *p)
{
	static const unsigned allow[] = {MC_VERSION, MC_HAS_SESSIONS, MC_OPEN_TRUSTLET, MC_CLOSE,
					 MC_NOTIFY, MC_WAIT, MC_MAP, MC_UNMAP, MC_ERR};
	static const unsigned deny[] = {
		T3_NR_mount, T3_NR_umount2, T3_NR_pivot_root, T3_NR_chroot, T3_NR_ptrace,
		T3_NR_setns, T3_NR_unshare, T3_NR_bpf, T3_NR_init_module, T3_NR_finit_module,
		T3_NR_delete_module, T3_NR_kexec_load, T3_NR_kexec_file_load, T3_NR_reboot,
		T3_NR_swapon, T3_NR_swapoff, T3_NR_perf_event_open, T3_NR_process_vm_writev,
		T3_NR_open_by_handle_at, T3_NR_socketpair, T3_NR_keyctl, T3_NR_add_key,
		T3_NR_request_key, T3_NR_mknodat, T3_NR_process_vm_readv, T3_NR_pidfd_open,
		T3_NR_pidfd_getfd, T3_NR_open_tree, T3_NR_move_mount, T3_NR_fsopen,
		T3_NR_fsconfig, T3_NR_fsmount, T3_NR_fspick, T3_NR_mount_setattr,
	};
	unsigned at;

	p->n = 0;
	arch_check(p);
	at = begin_nr(p, T3_NR_ioctl);
	mc_ioctls(p, allow, sizeof(allow) / sizeof(allow[0]));
	if (end_nr(p, at))
		return -1;
	at = begin_nr(p, T3_NR_socket);
	ld(p, offsetof(struct seccomp_data, args[0]));
	ins(p, BPF_JMP | BPF_JEQ | BPF_K, 1 /* AF_UNIX */, 1, 0);
	ret(p, SECCOMP_RET_ERRNO | EPERM);
	ld(p, offsetof(struct seccomp_data, args[1]));
	ins(p, BPF_ALU | BPF_AND | BPF_K, 0xf /* SOCK_TYPE_MASK */, 0, 0);
	if_eq_ret(p, 2 /* SOCK_DGRAM */, SECCOMP_RET_ALLOW);
	ret(p, SECCOMP_RET_ERRNO | EPERM);
	if (end_nr(p, at))
		return -1;
	/* fork/threads yes, new namespaces no */
	at = begin_nr(p, T3_NR_clone);
	ld(p, offsetof(struct seccomp_data, args[0]));	/* low 32 bits (LE) */
	ins(p, BPF_ALU | BPF_AND | BPF_K, T3_CLONE_NEWNS_ANY, 0, 0);
	if_eq_ret(p, 0, SECCOMP_RET_ALLOW);
	ret(p, SECCOMP_RET_ERRNO | EPERM);
	if (end_nr(p, at))
		return -1;
	no_io_uring(p);
	/* clone3 flags are behind a pointer: ENOSYS (bionic does not use clone3) */
	if_eq_ret(p, T3_NR_clone3, SECCOMP_RET_ERRNO | ENOSYS);
	for (unsigned i = 0; i < sizeof(deny) / sizeof(deny[0]); i++)
		if_eq_ret(p, deny[i], SECCOMP_RET_ERRNO | EPERM);
	ret(p, SECCOMP_RET_ALLOW);
	return p->n <= sizeof(p->f) / sizeof(p->f[0]) ? 0 : -1;
}

static int install(const struct t3_prog *p)
{
	struct sock_fprog prog = {(unsigned short)p->n, (struct sock_filter *)p->f};

	return prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &prog);
}

/* ------------------------------------------------------------ check */
static int guard_state(void)
{
	char g[8] = {0}, n[16];
	int tl, drv;

	if (read_text("/sys/module/mcDrvModule/parameters/session_guard", g, sizeof(g)) < 1 || g[0] != 'Y') {
		T3("FAIL kernel TEE session guard not active\n");
		return -1;
	}
	if (read_text("/sys/module/mcDrvModule/parameters/trustlet_pins", n, sizeof(n)) < 1)
		return T3("FAIL kernel has no blob guard (trustlet_pins missing)\n"), -1;
	tl = atoi(n);
	if (read_text("/sys/module/mcDrvModule/parameters/driver_pins", n, sizeof(n)) < 1)
		return T3("FAIL kernel has no blob guard (driver_pins missing)\n"), -1;
	drv = atoi(n);
	T3("kernel guard on, trustlet_pins=%d driver_pins=%d\n", tl, drv);
	if (tl != nclients(st) || drv != ndrivers(st)) {
		T3("FAIL pin counts for stage %s must be trustlet=%d driver=%d\n", st->name,
		   nclients(st), ndrivers(st));
		return -1;
	}
	return 0;
}

static int dt_pins(void)
{
	static const char *base = "/sys/firmware/devicetree/base/tee/";
	unsigned char got[4 * 48 + 1], want[4 * 48];
	char path[256];
	int n, nd = ndrivers(st), nc = nclients(st);

	snprintf(path, sizeof(path), "%ssamsung,tee-trustlet-allow", base);
	for (int i = 0; i < nc; i++)
		pin_bytes(st->clients[i].trustlet, want + 48 * i);
	n = read_bin(path, got, sizeof(got));
	if (n != 48 * nc || memcmp(got, want, (size_t)(48 * nc))) {
		T3("FAIL DT samsung,tee-trustlet-allow is not exactly the stage %s pins (%d bytes, want %d)\n",
		   st->name, n, 48 * nc);
		return -1;
	}
	snprintf(path, sizeof(path), "%ssamsung,tee-driver-allow", base);
	for (int i = 0; i < nd; i++)
		pin_bytes(st->drivers[i], want + 48 * i);
	n = read_bin(path, got, sizeof(got));
	if (nd ? (n != 48 * nd || memcmp(got, want, (size_t)(48 * nd))) : !(n < 0 && errno == ENOENT)) {
		T3("FAIL DT samsung,tee-driver-allow does not match stage %s (%d bytes, want %d)\n",
		   st->name, n, 48 * nd);
		return -1;
	}
	for (int i = 0; i < nc; i++)
		T3("DT pins exact: trustlet %s\n", st->clients[i].trustlet->file);
	T3("DT pins exact: %d driver(s)\n", nd);
	return 0;
}

static int masked_in_container(const char *path)
{
	struct stat sb;

	if (lstat(path, &sb) || !S_ISREG(sb.st_mode) || sb.st_size != 0) {
		T3("FAIL %s is not the empty container mask\n", path);
		return -1;
	}
	return 0;
}

/* "key=value" (decimal, may be negative) from the relay's one-line stats */
static int stat_field(const char *buf, const char *key, long *val)
{
	size_t kl = strlen(key);

	for (const char *p = buf; (p = strstr(p, key)); p += kl)
		if ((p == buf || p[-1] == ' ') && p[kl] == '=') {
			char *end;

			errno = 0;
			*val = strtol(p + kl + 1, &end, 10);
			return (errno || end == p + kl + 1 || (*end != ' ' && *end != '\n' && *end)) ? -1 : 0;
		}
	return -1;
}

/*
 * The relay's counters (kernel crownlte-srpmb-ro.c stats, Sol R1-S2 levels):
 * out_sent/in_sent = logical commands; guard_*_checked = queue attempts the
 * UFS guard validated (requeues and retries again); guard_*_submitted =
 * commands handed to the controller.
 */
enum rpmb_key {
	K_IRQS, K_SERVED, K_OK, K_FAILED, K_OUT, K_IN, K_REFUSED,
	K_WSM_COUNTER, K_WSM_WRITE, K_WSM_UNKNOWN, K_READ_LEN, K_FRAME_KEY,
	K_FRAME_COUNTER, K_FRAME_WRITE, K_FRAME_RESULT, K_FRAME_CONFIG,
	K_FRAME_OTHER, K_SUSPENDED, K_GOUT_CHK, K_GIN_CHK, K_GREF, K_GOUT_SUB,
	K_GIN_SUB, RPMB_NKEYS
};
static const char *const RPMB_KEYS[RPMB_NKEYS] = {
	"irqs", "served", "reads_ok", "reads_failed", "out_sent", "in_sent", "refused",
	"wsm_counter", "wsm_write", "wsm_unknown", "read_len", "frame_key",
	"frame_counter", "frame_write", "frame_result", "frame_config",
	"frame_other", "suspended", "guard_out_checked", "guard_in_checked",
	"guard_refused", "guard_out_submitted", "guard_in_submitted",
};

static int rpmb_parse(const char *buf, long v[RPMB_NKEYS], const char **missing)
{
	for (int i = 0; i < RPMB_NKEYS; i++)
		if (stat_field(buf, RPMB_KEYS[i], &v[i])) {
			*missing = RPMB_KEYS[i];
			return -1;
		}
	return 0;
}

/* Problems, as bits; the names are printed. 0 = none. */
#define RP_REFUSED	(1u << 0)	/* the relay refused a request (any type) */
#define RP_GUARD	(1u << 1)	/* the UFS guard refused a SECURITY PROTOCOL attempt */
#define RP_READ_FAIL	(1u << 2)	/* a served read failed (SCSI error) */
#define RP_SUSPENDED	(1u << 3)	/* a request arrived during system suspend */
#define RP_NEGATIVE	(1u << 4)	/* a counter unavailable (-1) or negative */
#define RP_REFUSAL_SUM	(1u << 5)	/* refused != sum of the per-type refusals */
#define RP_LOGICAL	(1u << 6)	/* out_sent != served or in_sent != out_sent */
#define RP_NO_READ	(1u << 7)	/* reads_ok == 0 or reads_ok != served */
#define RP_UNSUBMITTED	(1u << 8)	/* fewer submissions than successful logical commands */
#define RP_UNCHECKED	(1u << 9)	/* a submission without a validated attempt */
static const char *const RP_NAMES[] = {
	"relay-refusal", "guard-refusal", "read-failed", "suspended", "counter-unavailable",
	"refusal-sum", "logical-mismatch", "no-successful-read", "unsubmitted-command",
	"unchecked-submission",
};

/* Before the daemon and before every client: nothing refused, failed or odd so far. */
static unsigned rpmb_gate_problems(const long v[RPMB_NKEYS])
{
	unsigned p = 0;
	long sum = 0;

	for (int i = 0; i < RPMB_NKEYS; i++)
		if (v[i] < 0)
			p |= RP_NEGATIVE;
	for (int i = K_WSM_COUNTER; i <= K_FRAME_OTHER; i++)
		sum += v[i];
	if (v[K_REFUSED] || sum)
		p |= RP_REFUSED;
	if (sum != v[K_REFUSED])
		p |= RP_REFUSAL_SUM;
	if (v[K_GREF])
		p |= RP_GUARD;
	if (v[K_FAILED])
		p |= RP_READ_FAIL;
	if (v[K_SUSPENDED])
		p |= RP_SUSPENDED;
	return p;
}

/*
 * End of run, retry-aware: every logical command succeeded (no read failed),
 * so each one reached the controller at least once (submitted >= logical);
 * retries and requeues may add submissions and validated attempts, and every
 * submission was validated in the same queuecommand call (checked >=
 * submitted). Each served read is exactly one logical OUT (0x0004 frame)
 * and one logical IN.
 */
static unsigned rpmb_end_problems(const long v[RPMB_NKEYS])
{
	unsigned p = rpmb_gate_problems(v);

	if (v[K_OUT] != v[K_SERVED] || v[K_IN] != v[K_OUT])
		p |= RP_LOGICAL;
	if (!v[K_OK] || v[K_OK] != v[K_SERVED])
		p |= RP_NO_READ;
	if (v[K_GOUT_SUB] < v[K_OUT] || v[K_GIN_SUB] < v[K_IN])
		p |= RP_UNSUBMITTED;
	if (v[K_GOUT_CHK] < v[K_GOUT_SUB] || v[K_GIN_CHK] < v[K_GIN_SUB])
		p |= RP_UNCHECKED;
	return p;
}

static void rpmb_print_problems(const char *what, unsigned p)
{
	for (unsigned i = 0; i < sizeof(RP_NAMES) / sizeof(RP_NAMES[0]); i++)
		if (p & (1u << i))
			T3("FAIL rpmb %s: %s\n", what, RP_NAMES[i]);
}

/* ------------------------------------------------------------ TEE R1 relay */
#ifndef RPMB_DT
#define RPMB_DT "/sys/firmware/devicetree/base/ufs-srpmb"
#endif
#ifndef RPMB_SYS
#define RPMB_SYS "/sys/bus/platform/devices/ufs-srpmb"
#endif

static int rpmb_read_stats(char *buf, size_t n, long v[RPMB_NKEYS])
{
	const char *missing = NULL;

	if (read_text(RPMB_SYS "/stats", buf, n) < 1) {
		T3("FAIL cannot read %s/stats errno=%d\n", RPMB_SYS, errno);
		return -1;
	}
	if (rpmb_parse(buf, v, &missing)) {
		T3("FAIL rpmb stats field %s missing\n", missing);
		return -1;
	}
	return 0;
}

/*
 * Non-R1 stages run without the relay (as T3); R1 stages need it ready and
 * clean (no refusal, guard refusal, read failure or suspend so far). Run
 * at the pre-flight and before every client (Sol R1-S3).
 */
static int rpmb_relay_check(void)
{
	char buf[1024], state[64] = "";
	long v[RPMB_NKEYS];
	unsigned p;
	struct stat sb;

	if (!st->rpmb_ro) {
		if (!lstat(RPMB_DT, &sb) || !lstat(RPMB_SYS, &sb)) {
			T3("FAIL stage %s runs without an RPMB relay, but %s exists\n", st->name, RPMB_DT);
			return -1;
		}
		T3("no RPMB relay (stage %s, as T3)\n", st->name);
		return 0;
	}
	if (read_text(RPMB_DT "/compatible", buf, sizeof(buf)) < 1 || strcmp(buf, "samsung,ufs-srpmb-ro") ||
	    read_text(RPMB_DT "/status", state, sizeof(state)) < 1 || strcmp(state, "okay")) {
		T3("FAIL DT %s is not an enabled samsung,ufs-srpmb-ro node\n", RPMB_DT);
		return -1;
	}
	if (read_text(RPMB_SYS "/state", state, sizeof(state)) < 1 || strcmp(state, "ready\n")) {
		T3("FAIL RPMB relay state %s", state[0] ? state : "unreadable\n");
		return -1;
	}
	if (rpmb_read_stats(buf, sizeof(buf), v))
		return -1;
	T3("rpmb gate %s", buf);
	p = rpmb_gate_problems(v);
	if (p) {
		rpmb_print_problems("gate", p);
		T3("FAIL RPMB relay not clean (STOP rule): nothing more is started\n");
		return -1;
	}
	T3("PASS RPMB relay ready, read-only, nothing refused or failed so far\n");
	return 0;
}

static int do_rpmb_wait(int secs)
{
	char state[64] = "";

	if (!st->rpmb_ro) {
		T3("FAIL rpmb-wait: stage %s has no relay\n", st->name);
		return 2;
	}
	for (int i = 0; i <= secs * 5; i++) {
		state[0] = 0;
		if (read_text(RPMB_SYS "/state", state, sizeof(state)) > 0 && !strcmp(state, "ready\n")) {
			T3("rpmb relay ready after %d.%d s\n", i / 5, (i % 5) * 2);
			return 0;
		}
		if (!strncmp(state, "failed", 6))
			break;
		usleep(200000);
	}
	T3("FAIL RPMB relay not ready: %s", state[0] ? state : "no state\n");
	return 1;
}

/* ------------------------------------------------------------ R1 STOP gate */
#ifndef R1_STOP_SYS
#define R1_STOP_SYS "/sys/module/mcDrvModule/parameters/r1_stop"
#endif
#ifndef R1_STICKY
#define R1_STICKY "/dev/crownlte/t3-r1-stop"
#endif

/*
 * kmsg lines that stop an R1 stage (Sol review R2-S3): the kernel latch's
 * SWd patterns (kernel r1_stop.h mc_r1_stop_patterns[], same strings) plus
 * the kernel's own lines for MCP 32, a UFS guard refusal of SECURITY
 * PROTOCOL and the latch itself (latched / refused / further trigger; the
 * "armed" line is not fatal).
 */
static const char *const R1_FATAL[] = {
	"check magic fail",
	"Initialized magic number",
	"partition ctx loading fail",
	"RPMB work is out of retry_cnt",
	"read data error in LDFW",
	"write error in LDFW",
	"error in CryptoManager F/W",
	"exceed maximum SMC retry count",
	"open session: res 32/",
	"diagnostic rejects SCSI opcode a2",
	"diagnostic rejects SCSI opcode b5",
	"tee r1-stop: LATCHED",
	"tee r1-stop: refused",
	"tee r1-stop: trigger",
};

/* Fatal lines in @log; the first one (truncated) in @first. */
static int r1_fatal_count(const char *log, size_t n, char *first, size_t fl)
{
	int count = 0;

	first[0] = 0;
	for (size_t i = 0; i < n;) {
		size_t j = i;
		char line[512];
		size_t ll;

		while (j < n && log[j] != '\n')
			j++;
		ll = j - i < sizeof(line) - 1 ? j - i : sizeof(line) - 1;
		memcpy(line, log + i, ll);
		line[ll] = 0;
		for (unsigned k = 0; k < sizeof(R1_FATAL) / sizeof(R1_FATAL[0]); k++)
			if (strstr(line, R1_FATAL[k])) {
				if (!count++)
					snprintf(first, fl, "%.*s", (int)(fl - 1), line);
				break;
			}
		i = j + 1;
	}
	return count;
}

/* The whole kernel log ring (malloc'd). 0, or -1 when it cannot be read. */
static int t3_klog_read(char **out, size_t *len)
{
	int size = klogctl(10 /* SYSLOG_ACTION_SIZE_BUFFER */, NULL, 0), n;
	char *buf;

	if (size <= 0 || size > (64 << 20))
		return -1;
	buf = malloc((size_t)size);
	if (!buf)
		return -1;
	n = klogctl(3 /* SYSLOG_ACTION_READ_ALL */, buf, size);
	if (n < 0) {
		free(buf);
		return -1;
	}
	*out = buf;
	*len = (size_t)n;
	return 0;
}
#ifndef T3_READ_KMSG
#define T3_READ_KMSG t3_klog_read
#endif

static void r1_sticky_set(const char *when, const char *why)
{
	char msg[1024];
	int fd = open(R1_STICKY, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0600);

	if (fd < 0) {
		T3("FAIL cannot record the sticky R1 STOP in %s errno=%d\n", R1_STICKY, errno);
		return;
	}
	snprintf(msg, sizeof(msg), "R1 STOP before %s: %s\n", when, why);
	if (write(fd, msg, strlen(msg)) < 0)
		T3("FAIL cannot write %s errno=%d\n", R1_STICKY, errno);
	close(fd);
}

/*
 * R1 STOP gate (Sol review R2-S3). Run at the pre-flight, by "rpmb-gate"
 * (tee-t3.sh before each client) and inside every client launch after the
 * namespace setup, immediately before the client is started. Sticky: the
 * first failure is recorded in R1_STICKY and every later gate refuses.
 *   1. no sticky STOP yet;
 *   2. the kernel latch (R1_STOP_SYS) is armed and not latched;
 *   3. the relay is ready and its counters are clean (rpmb_relay_check());
 *   4. no fatal kmsg line (R1_FATAL), and the log could be read.
 * An open that slips past this check is refused by the kernel latch.
 */
static int r1_stop_gate(const char *when)
{
	char buf[512] = "", why[400] = "", first[300];
	long armed = -1, latched = -1;
	char *log = NULL;
	size_t len = 0;
	int n;

	if (read_text(R1_STICKY, buf, sizeof(buf)) > 0 || !access(R1_STICKY, F_OK)) {
		T3("FAIL R1 STOP is sticky (before %s): %s", when, buf[0] ? buf : "(empty)\n");
		return -1;
	}
	if (read_text(R1_STOP_SYS, buf, sizeof(buf)) < 1)
		snprintf(why, sizeof(why), "kernel r1-stop state %s unreadable (errno %d)", R1_STOP_SYS, errno);
	else if (stat_field(buf, "armed", &armed) || stat_field(buf, "latched", &latched) || armed != 1)
		snprintf(why, sizeof(why), "kernel r1-stop latch not armed: %.200s", buf);
	else if (latched != 0)
		snprintf(why, sizeof(why), "kernel r1-stop latch is LATCHED: %.200s", buf);
	else if (rpmb_relay_check())
		snprintf(why, sizeof(why), "RPMB relay not clean");
	else if (T3_READ_KMSG(&log, &len))
		snprintf(why, sizeof(why), "kernel log unreadable (errno %d)", errno);
	else if ((n = r1_fatal_count(log, len, first, sizeof(first))))
		snprintf(why, sizeof(why), "%d fatal kmsg line(s), first: %.250s", n, first);
	free(log);
	if (why[0]) {
		r1_sticky_set(when, why);
		T3("FAIL R1 STOP before %s: %s\n", when, why);
		return -1;
	}
	T3("PASS R1 gate before %s: kernel latch armed and clear, relay clean, no fatal kmsg line\n", when);
	return 0;
}

/* End of run: the kernel latch never latched and no gate stopped. */
static int r1_stop_end(void)
{
	char buf[512] = "";
	long armed = -1, latched = -1;
	int bad = 0;

	if (read_text(R1_STOP_SYS, buf, sizeof(buf)) < 1 || stat_field(buf, "armed", &armed) ||
	    stat_field(buf, "latched", &latched) || armed != 1 || latched != 0) {
		T3("FAIL r1-stop kernel: %s", buf[0] ? buf : "unreadable\n");
		bad = 1;
	} else {
		T3("r1-stop kernel: %s", buf);
	}
	if (!access(R1_STICKY, F_OK)) {
		buf[0] = 0;
		read_text(R1_STICKY, buf, sizeof(buf));
		T3("FAIL r1-stop sticky: %s", buf[0] ? buf : "(empty)\n");
		bad = 1;
	}
	return bad;
}

/*
 * R1 evidence. "end" adds the retry-aware verdict (rpmb_end_problems());
 * other tags print the counters only.
 */
static int do_rpmb_stats(const char *tag)
{
	long v[RPMB_NKEYS];
	char buf[1024];
	unsigned p;

	if (!st->rpmb_ro || rpmb_read_stats(buf, sizeof(buf), v))
		return 2;
	T3("rpmb %s %s", tag, buf);
	if (strcmp(tag, "end"))
		return 0;
	T3("rpmb refusals by type: wsm_counter=%ld wsm_write=%ld wsm_unknown=%ld read_len=%ld frame_key=%ld frame_counter=%ld frame_write=%ld frame_result=%ld frame_config=%ld frame_other=%ld total=%ld guard=%ld\n",
	   v[K_WSM_COUNTER], v[K_WSM_WRITE], v[K_WSM_UNKNOWN], v[K_READ_LEN], v[K_FRAME_KEY],
	   v[K_FRAME_COUNTER], v[K_FRAME_WRITE], v[K_FRAME_RESULT], v[K_FRAME_CONFIG],
	   v[K_FRAME_OTHER], v[K_REFUSED], v[K_GREF]);
	T3("rpmb commands: logical out=%ld in=%ld; validated attempts out=%ld in=%ld; submitted out=%ld in=%ld (retries/requeues out=%ld in=%ld)\n",
	   v[K_OUT], v[K_IN], v[K_GOUT_CHK], v[K_GIN_CHK], v[K_GOUT_SUB], v[K_GIN_SUB],
	   v[K_GOUT_SUB] - v[K_OUT], v[K_GIN_SUB] - v[K_IN]);
	p = rpmb_end_problems(v);
	rpmb_print_problems("end", p);
	/* Sol review R2-S3: the kernel latch stayed clear, no gate stopped */
	if (r1_stop_end())
		p |= 1u << 31;
	T3("rpmb no-write evidence: %ld logical OUT, each a classified 0x0004 read request (out_sent=served); %ld submitted OUT, each validated as 0x0004 in the same queue attempt (%ld validated attempts); relay refusals=%ld, guard refusals=%ld\n",
	   v[K_OUT], v[K_GOUT_SUB], v[K_GOUT_CHK], v[K_REFUSED], v[K_GREF]);
	T3("%s rpmb stage=%s reads_ok=%ld (4.9 boot: about 15-20)\n", p ? "FAIL" : "PASS", st->name, v[K_OK]);
	return p ? 1 : 0;
}

static int do_check(void)
{
	char stage[8] = {0}, path[256];
	size_t sl = strlen(st->name);

	T3("STAGE %s: %s\n", st->name, st->what);
	if (read_text("/dev/crownlte/tee_t3", stage, sizeof(stage)) < (int)sl || strncmp(stage, st->name, sl) ||
	    (stage[sl] && (stage[sl] != '\n' || stage[sl + 1]))) {
		T3("FAIL stage file /dev/crownlte/tee_t3 does not say %s\n", st->name);
		return 1;
	}
	if ((nclients(st) == 2) != (CLIENT_SHA[1][0] != 0)) {
		T3("FAIL stage %s built with the wrong number of clients\n", st->name);
		return 1;
	}
	if (guard_state() || dt_pins() || no_scsi_passthrough() ||
	    (st->rpmb_ro ? r1_stop_gate("pre-flight") : rpmb_relay_check()))
		return 1;
	for (int i = 0; i < nclients(st); i++)
		if (blob_path(st->clients[i].trustlet, path, sizeof(path)) ||
		    check_sha(path, st->clients[i].trustlet->sha) ||
		    check_sha(CLIENT_BIN[i], CLIENT_SHA[i]))
			return 1;
	for (int i = 0; i < ndrivers(st); i++)
		if (blob_path(st->drivers[i], path, sizeof(path)) || check_sha(path, st->drivers[i]->sha))
			return 1;
	if (check_sha("/vendor/bin/mcDriverDaemon", DAEMON_SHA))
		return 1;
	/* The real HALs stay masked for the whole container (software keymaster). */
	if (masked_in_container("/vendor/lib64/hw/keystore.mdfpp.so") ||
	    masked_in_container("/vendor/lib64/libMcClient.so") ||
	    masked_in_container("/vendor/lib/libMcClient.so") ||
	    masked_in_container("/dev/mobicore-user"))
		return 1;
	T3("PASS pre-flight stage=%s (guard, DT pins, blob hashes, masks, no bsg/sg%s)\n", st->name,
	   st->rpmb_ro ? ", read-only RPMB relay ready" : ", no RPMB relay");
	return 0;
}

/* ------------------------------------------------------------ namespaces */
static int t3_read_devt(const char *path, unsigned *ma, unsigned *mi)
{
	char b[32] = {0};

	return (read_text(path, b, sizeof(b)) > 0 && sscanf(b, "%u:%u", ma, mi) == 2) ? 0 : -1;
}

static int bind_ro(const char *src, const char *dst)
{
	if (mount(src, dst, NULL, MS_BIND, NULL) ||
	    mount(NULL, dst, NULL, MS_REMOUNT | MS_BIND | MS_RDONLY | MS_NOSUID | MS_NODEV, NULL))
		return -1;
	return 0;
}

/* Private namespace + private tmpfs DIR holding the real user node (uid 1000). */
static int private_user_node(const char *dir)
{
	char node[256];
	unsigned ama, ami, uma, umi;

	if (t3_read_devt("/sys/class/trustonic_tee/mobicore/dev", &ama, &ami) ||
	    t3_read_devt("/sys/class/trustonic_tee/mobicore-user/dev", &uma, &umi) ||
	    uma != ama || umi == ami) {
		T3("FAIL user node: bad devt\n");
		return -1;
	}
	snprintf(node, sizeof(node), "%s/mobicore-user", dir);
	if (unshare(CLONE_NEWNS) || mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL))
		return -1;
	if ((mkdir(dir, 0700) && errno != EEXIST) ||
	    mount("tmpfs", dir, "tmpfs", MS_NOSUID | MS_NOEXEC, "mode=0711,size=64k"))
		return -1;
	if (mknod(node, S_IFCHR | 0600, makedev(uma, umi)) || chown(node, 1000, 1000))
		return -1;
	if (umount2("/dev/mobicore-user", MNT_DETACH) || mount(node, "/dev/mobicore-user", NULL, MS_BIND, NULL))
		return -1;
	T3("user node %u:%u private to this namespace\n", uma, umi);
	return 0;
}

static void close_extra_fds(void)
{
	for (int fd = 3; fd < 1024; fd++)
		close(fd);
}

static int drop_to_system(const gid_t *groups, size_t ng)
{
	if (setgroups(ng, groups) || setgid(1000) || setuid(1000) ||
	    getuid() != 1000 || geteuid() != 1000 || getgid() != 1000)
		return -1;
	return prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
}

static int do_daemon(void)
{
	struct t3_prog p;
	char paths[4][256];
	char *argv[12];
	int a = 0, nd = ndrivers(st);

	if (private_user_node("/dev/crownlte/t3-dnode")) {
		perror("T3 daemon namespace");
		return 124;
	}
	argv[a++] = "mcDriverDaemon";
	for (int i = 0; i < nd; i++) {
		if (blob_path(st->drivers[i], paths[i], sizeof(paths[i])))
			return 124;
		argv[a++] = "-r";
		argv[a++] = paths[i];
	}
	argv[a] = NULL;
	if (build_daemon_filter(&p, nd > 0))
		return 125;
	close_extra_fds();
	if (drop_to_system(NULL, 0) || install(&p))
		return 125;
	setenv("MC_AUTH_TOKEN_PATH", "/efs", 1);
	T3("daemon exec uid=1000 preloads=%d load_driver=%s\n", nd, nd ? "allowed (kernel pins)" : "refused");
	for (int i = 0; i < nd; i++)
		T3("daemon -r %s\n", paths[i]);
	execv("/vendor/bin/mcDriverDaemon", argv);
	perror("T3 daemon exec");
	return 127;
}

static int child_status(pid_t pid)
{
	int status;

	while (waitpid(pid, &status, 0) < 0)
		if (errno != EINTR)
			return 125;
	if (WIFEXITED(status))
		return WEXITSTATUS(status);
	if (WIFSIGNALED(status))
		return 128 + WTERMSIG(status);
	return 125;
}

/*
 * Pid 1 of the client pid namespace, in the client mount namespace (made
 * MS_PRIVATE by private_user_node, so nothing propagates out): replace /proc
 * by a procfs of this pid namespace with hidepid=invisible (and no gid=3009
 * readproc exception). The container's /proc masks (romram.h step 5b) are
 * re-applied: substituted /proc/cmdline, empty /proc/sysrq-trigger and
 * /proc/bootconfig. Then prove it: exactly one proc mount in this namespace,
 * at /proc, hidepid=invisible, and the only pid it lists is 1. Other
 * processes (and their /proc/<pid>/root, fd/, ns/ aliases into other
 * namespaces) do not exist here.
 */
static int fresh_proc(const char *empty)
{
	char *line = NULL;
	size_t cap = 0;
	FILE *f;
	DIR *d;
	struct dirent *e;
	int procs = 0, at_proc = 0, hide = 0, pids = 0, bad = 0;

	if (getpid() != 1)
		return T3("FAIL client pid namespace: pid %d, not 1\n", (int)getpid()), -1;
	if (umount2("/proc", MNT_DETACH))
		return T3("FAIL umount old /proc errno=%d\n", errno), -1;
	if (mount("proc", "/proc", "proc", MS_NOSUID | MS_NODEV | MS_NOEXEC, "hidepid=invisible"))
		return T3("FAIL mount fresh /proc errno=%d\n", errno), -1;
	if (!access("/dev/crownlte/cmdline", F_OK) && bind_ro("/dev/crownlte/cmdline", "/proc/cmdline"))
		return T3("FAIL fresh /proc: cmdline substitution errno=%d\n", errno), -1;
	if (bind_ro(empty, "/proc/sysrq-trigger"))
		return T3("FAIL fresh /proc: sysrq-trigger mask errno=%d\n", errno), -1;
	if (!access("/proc/bootconfig", F_OK) && bind_ro(empty, "/proc/bootconfig"))
		return T3("FAIL fresh /proc: bootconfig mask errno=%d\n", errno), -1;
	f = fopen("/proc/self/mountinfo", "re");
	if (!f)
		return T3("FAIL fresh /proc: no mountinfo errno=%d\n", errno), -1;
	while (getline(&line, &cap, f) > 0) {
		char mp[512], fstype[64], opts[512];
		const char *sep = strstr(line, " - ");

		if (!sep || sscanf(line, "%*s %*s %*s %*s %511s", mp) != 1 ||
		    sscanf(sep + 3, "%63s %*s %511s", fstype, opts) != 2) {
			bad++;
			continue;
		}
		if (strcmp(fstype, "proc"))
			continue;
		procs++;
		if (!strcmp(mp, "/proc")) {
			at_proc++;
			hide += strstr(opts, "hidepid=invisible") != NULL;
		}
	}
	free(line);
	fclose(f);
	d = opendir("/proc");
	if (!d)
		return T3("FAIL fresh /proc: opendir errno=%d\n", errno), -1;
	while ((e = readdir(d))) {
		if (e->d_name[0] < '0' || e->d_name[0] > '9')
			continue;
		pids++;
		if (strcmp(e->d_name, "1"))
			bad++;
	}
	closedir(d);
	if (bad || procs != 1 || at_proc != 1 || hide != 1 || pids != 1) {
		T3("FAIL fresh /proc: proc mounts=%d at /proc=%d hidepid=%d pids=%d unparsed/foreign=%d\n",
		   procs, at_proc, hide, pids, bad);
		return -1;
	}
	T3("client pid namespace: runner pid 1, fresh /proc (1 proc mount, hidepid=invisible, only pid 1; "
	   "cmdline %s, sysrq-trigger masked)\n",
	   access("/dev/crownlte/cmdline", F_OK) ? "kernel's (no substitute)" : "substituted");
	return 0;
}

/*
 * The client runs as pid 2 of a new pid namespace whose pid 1 is this runner
 * (root, not dumpable, invisible to uid 1000 through hidepid). pid 1 only
 * reaps; the client is not pid 1, so its alarm()/default signals still work.
 * When pid 1 exits, the kernel kills the whole namespace.
 */
static int client_pidns(const char *target, const char *argv0, const char *arg,
			const struct t3_prog *p, const char *empty)
{
	static const gid_t drmrpc[] = {1026};
	pid_t init, client;

	if (unshare(CLONE_NEWPID)) {
		T3("FAIL client pid namespace errno=%d; client NOT started\n", errno);
		return 124;
	}
	fflush(stdout);
	fflush(stderr);
	init = fork();
	if (init < 0) {
		T3("FAIL fork pid 1 errno=%d; client NOT started\n", errno);
		return 124;
	}
	if (init)
		return child_status(init);

	/* pid 1 of the client pid namespace */
	if (prctl(PR_SET_DUMPABLE, 0, 0, 0, 0) || prctl(PR_SET_PDEATHSIG, SIGKILL, 0, 0, 0) ||
	    fresh_proc(empty)) {
		T3("FAIL client pid namespace setup; client NOT started\n");
		fflush(stdout);
		_exit(124);
	}
	fflush(stdout);
	fflush(stderr);
	client = fork();
	if (client < 0) {
		T3("FAIL fork client errno=%d; client NOT started\n", errno);
		fflush(stdout);
		_exit(124);
	}
	if (!client) {
		if (getpid() != 2 || drop_to_system(drmrpc, 1) || install(p)) {
			T3("FAIL client drop/seccomp errno=%d; client NOT started\n", errno);
			fflush(stdout);
			_exit(124);
		}
		T3("client exec %s %s uid=1000 groups=drmrpc pid=2 seccomp=client(%u insns)\n",
		   target, arg, p->n);
		fflush(stdout);
		execl(target, argv0, arg, (char *)NULL);
		T3("FAIL client exec errno=%d\n", errno);
		fflush(stdout);
		_exit(127);
	}
	_exit(child_status(client));
}

static int empty_ro_dir(const char *path)
{
	struct stat sb;

	if (lstat(path, &sb))
		return errno == ENOENT ? 0 : -1;
	if (!S_ISDIR(sb.st_mode))
		return -1;
	return mount("tmpfs", path, "tmpfs", MS_RDONLY | MS_NOSUID | MS_NODEV | MS_NOEXEC, "size=4k,mode=0555");
}

static int do_client(int idx)
{
	const char *dir = "/dev/crownlte/t3-cns";
	const struct t3_client *c = &st->clients[idx];
	char empty[256], target[256], path[256];
	struct t3_prog p;
	int fd;

	if (guard_state() || dt_pins() || no_scsi_passthrough() || rpmb_relay_check())
		return 124;
	T3("client %d of stage %s: %s %s (%s)\n", idx, st->name, c->name, c->arg, c->trustlet->file);
	if (private_user_node(dir))
		goto fail;
	/* The admin node and the property service are not reachable from here. */
	snprintf(empty, sizeof(empty), "%s/empty", dir);
	fd = open(empty, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0000);
	if (fd < 0 || close(fd))
		goto fail;
	if (bind_ro(empty, "/dev/mobicore"))
		goto fail;
	if (bind_ro(empty, "/dev/socket/property_service")) {
		T3("FAIL cannot mask /dev/socket/property_service errno=%d\n", errno);
		goto fail;
	}
	/* No EFS at all for the client: gk_context/DAK/TEE files cannot be read or written. */
	if (empty_ro_dir("/efs") || empty_ro_dir("/mnt/vendor/efs"))
		goto fail;
	/* Unmask exactly this stage's libraries, then verify the real bytes. */
	for (const struct t3_file *f = c->libs; f->path; f++) {
		struct stat sb;

		if (!lstat(f->path, &sb) && S_ISREG(sb.st_mode) && sb.st_size == 0 &&
		    umount2(f->path, MNT_DETACH)) {
			T3("FAIL cannot unmask %s errno=%d\n", f->path, errno);
			goto fail;
		}
		if (check_sha(f->path, f->sha))
			goto fail;
	}
	if (blob_path(c->trustlet, path, sizeof(path)) || check_sha(path, c->trustlet->sha))
		goto fail;
	/* /vendor/bin becomes a read-only tmpfs holding only the verified client,
	 * so the vendor linker namespace applies to it. */
	if (check_sha(CLIENT_BIN[idx], CLIENT_SHA[idx]))
		goto fail;
	if (mount("tmpfs", "/vendor/bin", "tmpfs", MS_NOSUID | MS_NODEV, "mode=0755,size=64k"))
		goto fail;
	snprintf(target, sizeof(target), "/vendor/bin/%s", c->name);
	fd = open(target, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0755);
	if (fd < 0 || close(fd) || bind_ro(CLIENT_BIN[idx], target) ||
	    mount(NULL, "/vendor/bin", NULL, MS_REMOUNT | MS_RDONLY | MS_NOSUID | MS_NODEV, NULL))
		goto fail;
	if (check_sha(target, CLIENT_SHA[idx]))
		goto fail;
	if (build_client_filter(&p))
		goto fail;
	{
		struct rlimit core = {0, 0};

		setrlimit(RLIMIT_CORE, &core);
	}
	/*
	 * Sol review R2-S3: the last user-space STOP check, after all setup and
	 * immediately before the client starts; the kernel latch covers what
	 * happens after it.
	 */
	if (st->rpmb_ro) {
		char when[48];

		snprintf(when, sizeof(when), "client %d launch", idx);
		if (r1_stop_gate(when))
			return 124;
	}
	close_extra_fds();
	/* Own pid namespace + fresh /proc: no other process is reachable. */
	return client_pidns(target, c->name, c->arg, &p, empty);
fail:
	T3("FAIL client namespace setup errno=%d; client NOT started\n", errno);
	return 124;
}

/* ------------------------------------------------------------ supervise */
static volatile sig_atomic_t stop_req;
static void on_term(int sig)
{
	(void)sig;
	stop_req = 1;
}

static int do_supervise(int argc, char **argv)
{
	const char *tag = argv[2], *trace = argv[4];
	int secs = atoi(argv[3]);
	char *args[16];
	int a = 0, status = 0, bounded = 0, reaped = 0;
	struct sigaction sa;
	pid_t child;
	time_t start;

	if (secs <= 0 || secs > 540 || argc - 5 > 4) {
		T3("FAIL supervise usage\n");
		return 2;
	}
	args[a++] = "strace";
	args[a++] = "-f";
	args[a++] = "-y";
	args[a++] = "-s";
	args[a++] = "0";
	args[a++] = "-e";
	args[a++] = "trace=file,ioctl,write,pwrite64,writev,fsync,close,socket,connect,mount,umount2,unshare,execve";
	args[a++] = "-o";
	args[a++] = (char *)trace;
	args[a++] = "/dev/crownlte/tee-t3-run";
	for (int i = 5; i < argc; i++)
		args[a++] = argv[i];
	args[a] = NULL;

	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_term;
	sigaction(SIGTERM, &sa, NULL);
	sigaction(SIGINT, &sa, NULL);
	child = fork();
	if (child < 0)
		return 125;
	if (!child) {
		struct rlimit limit = {16 * 1024 * 1024, 16 * 1024 * 1024};

		if (setpgid(0, 0) || setrlimit(RLIMIT_FSIZE, &limit))
			_exit(125);
		execv("/system/bin/strace", args);
		_exit(127);
	}
	(void)setpgid(child, child);
	T3("%s start trace_pid=%d bound=%ds trace=%s\n", tag, child, secs, trace);
	start = time(NULL);
	for (;;) {
		struct stat sb;
		pid_t got = waitpid(child, &status, WNOHANG);

		if (got == child) {
			reaped = 1;
			break;
		}
		if (got < 0 && errno != EINTR)
			break;
		if (stop_req || (!stat(trace, &sb) && sb.st_size >= 8 * 1024 * 1024) ||
		    time(NULL) - start >= secs) {
			bounded = stop_req ? 2 : 1;
			break;
		}
		usleep(200000);
	}
	/* Always kill/reap the whole trace group, including descendants. */
	kill(-child, SIGKILL);
	if (!reaped && waitpid(child, &status, 0) != child)
		return 125;
	if (WIFEXITED(status))
		T3("%s exit status=%d bounded=%d%s\n", tag, WEXITSTATUS(status), bounded,
		   bounded == 2 ? " (stopped by runner)" : "");
	else if (WIFSIGNALED(status))
		T3("%s exit signal=%d bounded=%d%s\n", tag, WTERMSIG(status), bounded,
		   bounded == 2 ? " (stopped by runner)" : "");
	return WIFEXITED(status) && !bounded ? WEXITSTATUS(status) : 125;
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	for (unsigned i = 0; i < sizeof(STAGES) / sizeof(STAGES[0]); i++)
		if (!strcmp(STAGES[i].name, T3_STAGE))
			st = &STAGES[i];
	if (!st) {
		T3("FAIL unknown compiled stage\n");
		return 2;
	}
	if (argc == 2 && !strcmp(argv[1], "check"))
		return do_check();
	if (argc == 2 && !strcmp(argv[1], "daemon"))
		return do_daemon();
	if ((argc == 2 || argc == 3) && !strcmp(argv[1], "client")) {
		int idx = argc == 3 ? atoi(argv[2]) : 0;

		if (idx < 0 || idx >= nclients(st) || (argc == 3 && strcmp(argv[2], idx ? "1" : "0"))) {
			T3("FAIL client index %s for stage %s\n", argv[2], st->name);
			return 2;
		}
		return do_client(idx);
	}
	if (argc == 3 && !strcmp(argv[1], "rpmb-wait"))
		return do_rpmb_wait(atoi(argv[2]) > 0 && atoi(argv[2]) <= 300 ? atoi(argv[2]) : 60);
	if (argc == 3 && !strcmp(argv[1], "rpmb-stats"))
		return do_rpmb_stats(argv[2]);
	if (argc == 2 && !strcmp(argv[1], "rpmb-gate"))
		return st->rpmb_ro && !r1_stop_gate("shell gate") ? 0 : 1;
	if (argc >= 6 && !strcmp(argv[1], "supervise"))
		return do_supervise(argc, argv);
	T3("FAIL usage: tee-t3-run check|daemon|client [IDX]|rpmb-wait SECS|rpmb-gate|rpmb-stats TAG|supervise TAG SECS TRACE ARGS...\n");
	return 2;
}

/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-in-RAM MODEM=m1: the NV reference barrier (kernel
 * Documentation/crownlte/modem-1.md section 10.1, Sol R2 S6). Pure libc plus
 * romram-sha256.h (struct rom_sha); read-only; the host test
 * modem-nvref-test.c builds this exact file.
 *
 * Before RADIO exists, the EFS RAM copy's nv_data.bin must be exactly (size
 * and sha256 of the complete file) the nv_data.bin the 4.9 modem was running
 * with. rild's checksum (romram-nvcheck.h) only shows RIL compatibility: an
 * all-zero file passes it, and half the image is not covered.
 *
 * The reference is taken on the running 4.9 phone by modem-m1-run.sh right
 * before the trial (sha256 and size only leave the phone, owner rule D7) and
 * travels in the last 4 KiB of the flashed RECOVERY image, which is zero
 * padding in every ROM-RAM pack. run-trial.sh restores the whole partition
 * afterwards. The record:
 *   "CROWNLTE-NVREF-1\n"
 *   "nv_sha256=<64 lowercase hex>\n"
 *   "nv_size=<1-12 decimal digits, no leading zero>\n"
 *   "record_sha256=<64 lowercase hex: sha256 of the three lines above>\n"
 * then zero bytes up to 4096. Anything else is refused. PID1 logs only the
 * verdict, never a hash or a size.
 */
#ifndef ROMRAM_NVREF_H
#define ROMRAM_NVREF_H

#include <errno.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

#define RR_NVREF_BLOCK	4096
#define RR_NVREF_MAGIC	"CROWNLTE-NVREF-1\n"

enum rr_nvref_verdict {
	RR_NVREF_OK = 0,
	RR_NVREF_ABSENT,
	RR_NVREF_FORMAT,
	RR_NVREF_SELFCHECK,
	RR_NVREF_SIZE,
	RR_NVREF_MISMATCH,
	RR_NVREF_READ,
	RR_NVREF_NR
};

static const char *const rr_nvref_reasons[RR_NVREF_NR] = {
	"match",
	"no reference record (not flashed by modem-m1-run.sh)",
	"malformed reference record",
	"reference record self-check failed",
	"nv_data.bin size differs from the 4.9 reference",
	"nv_data.bin content differs from the 4.9 reference",
	"read error",
};

static inline const char *rr_nvref_reason(int v)
{
	return (v >= 0 && v < RR_NVREF_NR) ? rr_nvref_reasons[v] : "?";
}

struct rr_nvref {
	char sha[65];
	unsigned long long size;
};

/* @p holds "<prefix><field>\n": copy the field (exactly @len chars of @set) */
static int rr_nvref_field(const char **p, const char *end, const char *prefix,
			  size_t minlen, size_t maxlen, const char *set, char *out)
{
	size_t pl = strlen(prefix), n = 0;

	if ((size_t)(end - *p) < pl || memcmp(*p, prefix, pl))
		return -1;
	*p += pl;
	while (*p + n < end && (*p)[n] != '\n') {
		if (!(*p)[n] || !strchr(set, (*p)[n]) || n >= maxlen)
			return -1;
		n++;
	}
	if (n < minlen || *p + n >= end)
		return -1;
	memcpy(out, *p, n);
	out[n] = '\0';
	*p += n + 1;
	return 0;
}

static int rr_nvref_parse(const unsigned char b[RR_NVREF_BLOCK], struct rr_nvref *ref)
{
	const char *s = (const char *)b, *end = s + RR_NVREF_BLOCK, *p = s, *body_end;
	char size[13], rec[65], hex[65];
	struct rom_sha sh;
	size_t i;

	for (i = 0; i < RR_NVREF_BLOCK && !b[i]; i++)
		;
	if (i == RR_NVREF_BLOCK)
		return RR_NVREF_ABSENT;
	if (memcmp(p, RR_NVREF_MAGIC, sizeof(RR_NVREF_MAGIC) - 1))
		return RR_NVREF_FORMAT;
	p += sizeof(RR_NVREF_MAGIC) - 1;
	if (rr_nvref_field(&p, end, "nv_sha256=", 64, 64, "0123456789abcdef", ref->sha) ||
	    rr_nvref_field(&p, end, "nv_size=", 1, 12, "0123456789", size) || size[0] == '0')
		return RR_NVREF_FORMAT;
	body_end = p;
	if (rr_nvref_field(&p, end, "record_sha256=", 64, 64, "0123456789abcdef", rec))
		return RR_NVREF_FORMAT;
	for (; p < end; p++)
		if (*p)
			return RR_NVREF_FORMAT;
	rom_sha_init(&sh);
	rom_sha_update(&sh, s, (size_t)(body_end - s));
	rom_sha_hex(&sh, hex);
	if (strcmp(hex, rec))
		return RR_NVREF_SELFCHECK;
	ref->size = 0;
	for (i = 0; size[i]; i++)
		ref->size = ref->size * 10 + (unsigned long long)(size[i] - '0');
	return RR_NVREF_OK;
}

static int rr_nvref_pread_all(int fd, void *buf, size_t n, off_t off)
{
	size_t done = 0;

	while (done < n) {
		ssize_t r = pread(fd, (char *)buf + done, n - done, off + (off_t)done);

		if (r < 0 && errno == EINTR)
			continue;
		if (r <= 0)
			return -1;
		done += (size_t)r;
	}
	return 0;
}

/*
 * @refd: the RECOVERY partition (@refbytes long), @nvfd: the EFS copy's
 * nv_data.bin. RR_NVREF_OK only when the record is valid and the file's size
 * and sha256 (whole file, read to EOF) equal the reference.
 */
static int rr_nvref_verify(int refd, unsigned long long refbytes, int nvfd)
{
	static unsigned char buf[65536];
	unsigned char blk[RR_NVREF_BLOCK];
	struct rr_nvref ref;
	unsigned long long n = 0;
	struct rom_sha sh;
	char hex[65];
	int v;

	if (refbytes < RR_NVREF_BLOCK || refbytes % RR_NVREF_BLOCK)
		return RR_NVREF_READ;
	if (rr_nvref_pread_all(refd, blk, sizeof(blk), (off_t)(refbytes - RR_NVREF_BLOCK)))
		return RR_NVREF_READ;
	v = rr_nvref_parse(blk, &ref);
	if (v)
		return v;
	rom_sha_init(&sh);
	for (;;) {
		ssize_t r = pread(nvfd, buf, sizeof(buf), (off_t)n);

		if (r < 0 && errno == EINTR)
			continue;
		if (r < 0)
			return RR_NVREF_READ;
		if (r == 0)
			break;
		rom_sha_update(&sh, buf, (size_t)r);
		n += (unsigned long long)r;
	}
	rom_sha_hex(&sh, hex);
	if (n != ref.size)
		return RR_NVREF_SIZE;
	return strcmp(hex, ref.sha) ? RR_NVREF_MISMATCH : RR_NVREF_OK;
}

#endif

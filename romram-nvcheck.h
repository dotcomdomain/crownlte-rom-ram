/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-in-RAM MODEM builds: the NV guard (kernel
 * Documentation/crownlte/modem-1.md section 10). Pure libc, read-only; the
 * host test modem-nvcheck-test.c builds this exact file.
 *
 * rr_nv_check_path() makes the check rild makes on /mnt/vendor/efs/
 * nv_data.bin before it lets cbd boot the CP (Nv::CheckNvDataCheck(0) in
 * the vendor libsec-ril-impl.so, static analysis, fix round 1):
 *  - header at 0x80000: three little-endian u32, the third is the data
 *    length L; L >= 0x80000 is invalid ("Invalid NvDataPath size");
 *  - data at 0x80010: the 16-bit sum of its little-endian u16 words; for
 *    an odd L the last word read is or'ed with 0xff00 (rild's quirk);
 *  - the sum must equal the little-endian u16 stored right after the data,
 *    at 0x80010 + L + (L & 1).
 * rild restores an invalid nv_data.bin from its backup or writes a default
 * NV; on the read-only EFS copy both writes fail and cbd would hand the CP
 * the invalid file. The M1 vehicle therefore requires a valid file before
 * it exposes RADIO. Nothing is logged but the verdict and the reason class.
 */
#ifndef ROMRAM_NVCHECK_H
#define ROMRAM_NVCHECK_H

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#define RR_NV_HDR	0x80000
#define RR_NV_DATA	0x80010
#define RR_NV_LEN_SHIFT	19	/* L >> 19 != 0: invalid, as rild */

enum rr_nv_verdict {
	RR_NV_OK = 0,
	RR_NV_MISSING,
	RR_NV_NOT_REGULAR,
	RR_NV_SHORT,
	RR_NV_LENGTH,
	RR_NV_READ,
	RR_NV_CHECKSUM,
	RR_NV_NR
};

static const char *const rr_nv_reasons[RR_NV_NR] = {
	"valid", "missing", "not a regular file", "file too short",
	"data length out of range", "read error", "checksum mismatch",
};

static inline const char *rr_nv_reason(int v)
{
	return (v >= 0 && v < RR_NV_NR) ? rr_nv_reasons[v] : "?";
}

static int rr_nv_pread_all(int fd, void *buf, size_t n, off_t off)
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

static int rr_nv_check_fd(int fd)
{
	unsigned char hdr[12], b[2], buf[4096];
	struct stat st;
	uint32_t len, sum = 0, words;
	off_t pos;

	if (fstat(fd, &st))
		return RR_NV_READ;
	if (!S_ISREG(st.st_mode))
		return RR_NV_NOT_REGULAR;
	if (st.st_size < (off_t)RR_NV_DATA + 2)
		return RR_NV_SHORT;
	if (rr_nv_pread_all(fd, hdr, sizeof(hdr), RR_NV_HDR))
		return RR_NV_READ;
	len = (uint32_t)hdr[8] | (uint32_t)hdr[9] << 8 | (uint32_t)hdr[10] << 16 |
	      (uint32_t)hdr[11] << 24;
	if (len >> RR_NV_LEN_SHIFT)
		return RR_NV_LENGTH;
	if ((off_t)RR_NV_DATA + len + (len & 1) + 2 > st.st_size)
		return RR_NV_SHORT;

	pos = RR_NV_DATA;
	for (words = len / 2; words; ) {
		uint32_t n = words > sizeof(buf) / 2 ? (uint32_t)(sizeof(buf) / 2) : words;

		if (rr_nv_pread_all(fd, buf, n * 2, pos))
			return RR_NV_READ;
		for (uint32_t i = 0; i < n; i++)
			sum += (uint32_t)buf[2 * i] | (uint32_t)buf[2 * i + 1] << 8;
		pos += (off_t)n * 2;
		words -= n;
	}
	if (len & 1) {
		if (rr_nv_pread_all(fd, b, 2, pos))
			return RR_NV_READ;
		sum += ((uint32_t)b[0] | (uint32_t)b[1] << 8) | 0xffffff00u;
		pos += 2;
	}
	if (rr_nv_pread_all(fd, b, 2, pos))
		return RR_NV_READ;
	return (sum & 0xffff) == ((uint32_t)b[0] | (uint32_t)b[1] << 8) ? RR_NV_OK : RR_NV_CHECKSUM;
}

static int rr_nv_check_path(const char *path)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	int v;

	if (fd < 0)
		return errno == ENOENT ? RR_NV_MISSING : RR_NV_READ;
	v = rr_nv_check_fd(fd);
	close(fd);
	return v;
}

#endif

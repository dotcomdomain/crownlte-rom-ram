// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of romram-nvref.h (the M1 NV reference barrier, Sol R2 S6) and,
 * for contrast, romram-nvcheck.h. Synthetic files only: no phone data.
 *   cc -O1 -Wall -Wextra -Werror -I<dir with romram-sha256.h> -I<romram-src> \
 *      modem-nvref-test.c -o t && ./t <tmpdir> [<record made by modem-m1-run.sh
 *      --make-record> <its sha256> <its size>]
 * Prints "modem-nvref-test: PASS <n> checks".
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "romram-sha256.h"
#include "romram-nvcheck.h"
#include "romram-nvref.h"

static unsigned long checks, fails;
#define CHECK(c, ...) do { checks++; if (!(c)) { fails++; if (fails < 30) { \
	printf("FAIL %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } } while (0)

#define IMG 65536		/* a small "RECOVERY partition" */
static char dir[400], refp[512], nvp[512];
static unsigned char img[IMG];
static unsigned char nv[0x100000 + 8];

static void put(const char *p, const void *b, size_t n)
{
	FILE *o = fopen(p, "wb");

	if (!o || fwrite(b, 1, n, o) != n || fclose(o)) {
		perror(p);
		exit(2);
	}
}

static void sha_hex(const void *b, size_t n, char out[65])
{
	struct rom_sha s;

	rom_sha_init(&s);
	rom_sha_update(&s, b, n);
	rom_sha_hex(&s, out);
}

/* the record, written here independently of romram-nvref.h's parser */
static size_t record(unsigned char *blk, const char *sha, const char *size)
{
	char body[256], rs[65];
	int n = snprintf(body, sizeof(body), "CROWNLTE-NVREF-1\nnv_sha256=%s\nnv_size=%s\n", sha, size);

	sha_hex(body, (size_t)n, rs);
	memset(blk, 0, RR_NVREF_BLOCK);
	return (size_t)snprintf((char *)blk, RR_NVREF_BLOCK, "%srecord_sha256=%s\n", body, rs);
}

/* write img (with @blk at its end) and nv[0..nvlen), then verify */
static int run(const unsigned char *blk, size_t imglen, size_t nvlen)
{
	int r, f, g;

	memcpy(img + imglen - RR_NVREF_BLOCK, blk, RR_NVREF_BLOCK);
	put(refp, img, imglen);
	put(nvp, nv, nvlen);
	f = open(refp, O_RDONLY);
	g = open(nvp, O_RDONLY);
	r = rr_nvref_verify(f, imglen, g);
	close(f);
	close(g);
	return r;
}

int main(int argc, char **argv)
{
	unsigned char blk[RR_NVREF_BLOCK], b2[RR_NVREF_BLOCK];
	char sha[65], s2[65], size[24];
	const size_t NV = 0x100000;
	size_t rl;
	int v;

	snprintf(dir, sizeof(dir), "%s", argc > 1 ? argv[1] : ".");
	snprintf(refp, sizeof(refp), "%s/recovery.img", dir);
	snprintf(nvp, sizeof(nvp), "%s/nv_data.bin", dir);
	srand(77);

	sha_hex("abc", 3, sha);
	CHECK(!strcmp(sha, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"), "sha256 vector");

	for (size_t i = 0; i < NV; i++)
		nv[i] = (unsigned char)rand();
	sha_hex(nv, NV, sha);
	snprintf(size, sizeof(size), "%zu", NV);
	rl = record(blk, sha, size);

	CHECK(run(blk, IMG, NV) == RR_NVREF_OK, "valid record, same file");
	memset(b2, 0, sizeof(b2));
	CHECK(run(b2, IMG, NV) == RR_NVREF_ABSENT, "no record");

	/* the complete file is covered: one byte anywhere, first half included */
	{
		static const size_t pos[] = { 0, 1, 0x7ffff, 0x80000, 0x80008, 0x80010, 0x80011, 0xfffff };

		for (size_t i = 0; i < sizeof(pos) / sizeof(pos[0]); i++) {
			nv[pos[i]] ^= 0x01;
			v = run(blk, IMG, NV);
			CHECK(v == RR_NVREF_MISMATCH, "byte 0x%zx changed: %s", pos[i], rr_nvref_reason(v));
			nv[pos[i]] ^= 0x01;
		}
	}
	CHECK(run(blk, IMG, NV - 1) == RR_NVREF_SIZE, "one byte shorter");
	CHECK(run(blk, IMG, NV + 1) == RR_NVREF_SIZE, "one byte longer");

	/* the S6 case: an all-zero NV passes rild's checksum, not the reference */
	{
		static unsigned char zero[0x100000];
		int fd;

		memcpy(nv, zero, NV);
		put(nvp, nv, NV);
		fd = open(nvp, O_RDONLY);
		CHECK(rr_nv_check_fd(fd) == RR_NV_OK, "all-zero NV passes rild's checksum (as Sol showed)");
		close(fd);
		CHECK(rr_nv_check_path(nvp) == RR_NV_OK, "the same through the path API");
		CHECK(run(blk, IMG, NV) == RR_NVREF_MISMATCH, "all-zero NV fails the reference");
		for (size_t i = 0; i < NV; i++)
			nv[i] = (unsigned char)rand();
		sha_hex(nv, NV, sha);
		rl = record(blk, sha, size);
		CHECK(run(blk, IMG, NV) == RR_NVREF_OK, "fresh reference");
	}

	/* every byte of the record changed: never accepted */
	for (size_t i = 0; i < rl; i++) {
		memcpy(b2, blk, sizeof(b2));
		b2[i] = (unsigned char)(b2[i] == 'a' ? 'b' : (b2[i] == '\n' ? 'x' : 'a'));
		v = run(b2, IMG, NV);
		CHECK(v == RR_NVREF_FORMAT || v == RR_NVREF_SELFCHECK, "record byte %zu: %s", i, rr_nvref_reason(v));
		memcpy(b2, blk, sizeof(b2));
		b2[i] = 0;
		v = run(b2, IMG, NV);
		CHECK(v == RR_NVREF_FORMAT || v == RR_NVREF_SELFCHECK, "record byte %zu NUL: %s", i, rr_nvref_reason(v));
	}
	/* a stray byte in the zero padding */
	for (size_t i = rl; i < RR_NVREF_BLOCK; i += 97) {
		memcpy(b2, blk, sizeof(b2));
		b2[i] = 'x';
		CHECK(run(b2, IMG, NV) == RR_NVREF_FORMAT, "padding byte %zu", i);
	}
	/* well-formed but wrong: uppercase hex, leading zero, 13 digits, other magic */
	{
		char up[65];

		for (int i = 0; i < 65; i++)
			up[i] = (char)((sha[i] >= 'a' && sha[i] <= 'f') ? sha[i] - 32 : sha[i]);
		record(b2, up, size);
		CHECK(run(b2, IMG, NV) == RR_NVREF_FORMAT, "uppercase hex");
		record(b2, sha, "01048576");
		CHECK(run(b2, IMG, NV) == RR_NVREF_FORMAT, "leading zero");
		record(b2, sha, "1048576000000");
		CHECK(run(b2, IMG, NV) == RR_NVREF_FORMAT, "13 digits");
		record(b2, sha, "0");
		CHECK(run(b2, IMG, NV) == RR_NVREF_FORMAT, "size 0");
		memcpy(b2, blk, sizeof(b2));
		b2[15] = '2';	/* CROWNLTE-NVREF-2 */
		CHECK(run(b2, IMG, NV) == RR_NVREF_FORMAT, "other version");
		/* a consistent record for another file: the content check decides */
		snprintf(s2, sizeof(s2), "%s", sha);
		s2[0] = s2[0] == '0' ? '1' : '0';
		record(b2, s2, size);
		CHECK(run(b2, IMG, NV) == RR_NVREF_MISMATCH, "valid record, other sha256");
		snprintf(s2, sizeof(s2), "%s", sha);
		s2[63] = s2[63] == '0' ? '1' : '0';	/* only the last digit differs */
		record(b2, s2, size);
		CHECK(run(b2, IMG, NV) == RR_NVREF_MISMATCH, "valid record, last sha256 digit differs");
		record(b2, sha, "1048575");
		CHECK(run(b2, IMG, NV) == RR_NVREF_SIZE, "valid record, other size");
	}
	/* the record must be the partition's last 4 KiB */
	{
		int f, g;

		memset(img, 0, sizeof(img));
		memcpy(img + IMG - 2 * RR_NVREF_BLOCK, blk, RR_NVREF_BLOCK);
		put(refp, img, IMG);
		put(nvp, nv, NV);
		f = open(refp, O_RDONLY);
		g = open(nvp, O_RDONLY);
		CHECK(rr_nvref_verify(f, IMG, g) == RR_NVREF_ABSENT, "record one block early");
		CHECK(rr_nvref_verify(f, IMG - 512, g) == RR_NVREF_READ, "unaligned partition");
		CHECK(rr_nvref_verify(f, 2048, g) == RR_NVREF_READ, "tiny partition");
		CHECK(rr_nvref_verify(f, IMG + RR_NVREF_BLOCK, g) == RR_NVREF_READ, "past the end");
		close(f);
		close(g);
		memset(img, 0, sizeof(img));
	}
	/* the record modem-m1-run.sh --make-record wrote */
	if (argc > 4) {
		int fd = open(argv[2], O_RDONLY);
		struct rr_nvref r;

		CHECK(fd >= 0 && read(fd, b2, sizeof(b2)) == (ssize_t)sizeof(b2), "read %s", argv[2]);
		if (fd >= 0)
			close(fd);
		CHECK(rr_nvref_parse(b2, &r) == RR_NVREF_OK && !strcmp(r.sha, argv[3]) &&
		      r.size == strtoull(argv[4], NULL, 10), "wrapper record parses to its inputs");
		record(blk, argv[3], argv[4]);
		CHECK(!memcmp(b2, blk, RR_NVREF_BLOCK),
		      "wrapper and test records are byte-identical for the same inputs");
	}

	unlink(refp);
	unlink(nvp);
	if (fails) {
		printf("modem-nvref-test: FAIL %lu of %lu checks\n", fails, checks);
		return 1;
	}
	printf("modem-nvref-test: PASS %lu checks\n", checks);
	return 0;
}

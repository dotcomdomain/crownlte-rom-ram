// SPDX-License-Identifier: GPL-2.0
/*
 * Host test of romram-nvcheck.h (the M1 NV guard). Synthetic files only:
 * no EFS or NV byte of any phone is used. The reference below is written
 * from the disassembly notes of rild's Nv::CheckNvDataCheck, independently
 * of romram-nvcheck.h: it loads the whole file and walks it with a cursor.
 *   cc -O1 -Wall -Werror -I<romram-src> modem-nvcheck-test.c -o t && ./t <tmpdir>
 * Prints "modem-nvcheck-test: PASS <n> checks".
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "romram-nvcheck.h"

static unsigned long checks, fails;
#define CHECK(c, ...) do { checks++; if (!(c)) { fails++; if (fails < 30) { \
	printf("FAIL %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } } while (0)

static char path[512];

/* reference: 0 valid, 1 invalid (any reason), -1 file too short to decide */
static int ref_check(const unsigned char *f, size_t size)
{
	size_t cur;
	unsigned int len, sum = 0, stored;

	if (size < 0x80000 + 12)
		return 1;
	len = f[0x80008] | f[0x80009] << 8 | f[0x8000a] << 16 | (unsigned int)f[0x8000b] << 24;
	if (len >= 0x80000)
		return 1;
	cur = 0x80010;
	for (unsigned int k = 0; k < len / 2; k++, cur += 2) {
		if (cur + 2 > size)
			return 1;
		sum += f[cur] | f[cur + 1] << 8;
	}
	if (len % 2) {
		if (cur + 2 > size)
			return 1;
		sum += 0xff00 | f[cur];	/* the high byte is forced to 0xff */
		cur += 2;
	}
	if (cur + 2 > size)
		return 1;
	stored = f[cur] | f[cur + 1] << 8;
	return (sum & 0xffff) == stored ? 0 : 1;
}

static void put(const unsigned char *f, size_t size)
{
	FILE *o = fopen(path, "wb");

	if (!o || fwrite(f, 1, size, o) != size || fclose(o)) {
		perror(path);
		exit(2);
	}
}

/* a valid file of @size with data length @len and random contents */
static void make(unsigned char *f, size_t size, unsigned int len)
{
	size_t cur;
	unsigned int sum = 0;

	for (size_t i = 0; i < size; i++)
		f[i] = (unsigned char)rand();
	f[0x80008] = len; f[0x80009] = len >> 8; f[0x8000a] = len >> 16; f[0x8000b] = len >> 24;
	cur = 0x80010;
	for (unsigned int k = 0; k < len / 2; k++, cur += 2)
		sum += f[cur] | f[cur + 1] << 8;
	if (len % 2) {
		sum += 0xff00 | f[cur];
		cur += 2;
	}
	f[cur] = sum & 0xff;
	f[cur + 1] = (sum >> 8) & 0xff;
}

int main(int argc, char **argv)
{
	static unsigned char f[0x100000 + 64];
	const size_t full = 0x100000;
	int v;

	snprintf(path, sizeof(path), "%s/nv_data.bin", argc > 1 ? argv[1] : ".");
	srand(4242);

	unlink(path);
	CHECK(rr_nv_check_path(path) == RR_NV_MISSING, "missing");
	CHECK(rr_nv_check_path(argc > 1 ? argv[1] : ".") == RR_NV_NOT_REGULAR, "directory");

	/* fixed cases */
	{
		static const unsigned int lens[] = { 0, 1, 2, 3, 0x7ffee, 0x7ffed, 0x7ffec, 0x1000, 0x7fff0 - 0x10 };

		for (unsigned int i = 0; i < sizeof(lens) / sizeof(lens[0]); i++) {
			make(f, full, lens[i]);
			put(f, full);
			v = rr_nv_check_path(path);
			CHECK(v == RR_NV_OK && ref_check(f, full) == 0, "len 0x%x valid: %s", lens[i], rr_nv_reason(v));
		}
	}
	/* the largest lengths run past a 1 MiB file: invalid (rild would read stale bytes) */
	make(f, full, 0x7fff0);
	put(f, full);
	CHECK(rr_nv_check_path(path) == RR_NV_SHORT, "len 0x7fff0 in 1 MiB");
	make(f, full, 0x80000);
	put(f, full);
	CHECK(rr_nv_check_path(path) == RR_NV_LENGTH, "len 0x80000");
	f[0x8000b] = 0x80;
	put(f, full);
	CHECK(rr_nv_check_path(path) == RR_NV_LENGTH, "len high bit");
	make(f, full, 0x100);
	put(f, 0x80010 + 0x100 + 1);	/* the checksum word cut in half */
	CHECK(rr_nv_check_path(path) == RR_NV_SHORT, "short checksum");
	put(f, 0x80005);
	CHECK(rr_nv_check_path(path) == RR_NV_SHORT, "short header");
	put(f, 0x80010 + 0x100 + 2);	/* exactly long enough */
	CHECK(rr_nv_check_path(path) == RR_NV_OK, "exact size");
	/* an odd length: the byte after the data is not part of the sum */
	make(f, full, 0x101);
	f[0x80010 + 0x101] ^= 0x5a;
	put(f, full);
	CHECK(rr_nv_check_path(path) == RR_NV_OK && ref_check(f, full) == 0, "odd pad byte ignored");
	/* the first half of the file and the bytes after the checksum are not checked */
	make(f, full, 0x200);
	f[0] ^= 1; f[0x7ffff] ^= 1; f[0x80000] ^= 1; f[0x80004] ^= 1; f[0x80010 + 0x202] ^= 1;
	put(f, full);
	CHECK(rr_nv_check_path(path) == RR_NV_OK, "unchecked regions");

	/* every single-bit flip inside the data or the checksum is caught */
	make(f, full, 0x40);
	for (unsigned int i = 0x80008; i < 0x80010 + 0x40 + 2; i++) {
		if (i >= 0x8000c && i < 0x80010)
			continue;	/* bytes between header and data: unchecked */
		for (int bit = 0; bit < 8; bit++) {
			f[i] ^= 1 << bit;
			put(f, full);
			v = rr_nv_check_path(path);
			CHECK(v != RR_NV_OK, "flip 0x%x bit %d not caught", i, bit);
			CHECK((v == RR_NV_OK) == (ref_check(f, full) == 0), "flip 0x%x bit %d vs reference", i, bit);
			f[i] ^= 1 << bit;
		}
	}

	/* random files, valid and corrupted, against the reference */
	for (int n = 0; n < 1500; n++) {
		unsigned int len = (n % 7 == 0) ? (unsigned int)rand() : (unsigned int)rand() % 0x80000;
		size_t size = (n % 5 == 0) ? 0x80000 + (size_t)(rand() % 0x80020) : full;

		make(f, sizeof(f) < size ? sizeof(f) : full, len < 0x80000 ? len : 0);
		f[0x80008] = len; f[0x80009] = len >> 8; f[0x8000a] = len >> 16; f[0x8000b] = len >> 24;
		if (n % 3 == 0)
			f[0x80010 + (size_t)(rand() % 0x80000)] ^= (unsigned char)(1 + rand() % 255);
		put(f, size);
		v = rr_nv_check_path(path);
		CHECK((v == RR_NV_OK) == (ref_check(f, size) == 0), "random %d len 0x%x size 0x%zx: %s", n, len,
		      size, rr_nv_reason(v));
	}

	unlink(path);
	if (fails) {
		printf("modem-nvcheck-test: FAIL %lu of %lu checks\n", fails, checks);
		return 1;
	}
	printf("modem-nvcheck-test: PASS %lu checks\n", checks);
	return 0;
}

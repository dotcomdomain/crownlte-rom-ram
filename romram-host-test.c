/* SPDX-License-Identifier: GPL-2.0 */
/* Host test: run romram.h manifest parsing/verification against the
 * read-only loop-mounted partition backups, plus negative cases.
 * EFS_RO_DIR builds add: efs-ro list populate + check into an empty
 * directory, and a list with a wrong sha256 that must be refused.
 * MODEM builds (-DRR_MODEM) add the whole-EFS copy check (RR_EFS_CHECK_COPY):
 * the populated directory's root made system:radio 0771 as the vendor rc
 * leaves the phone's EFS root, which the plain check refuses (M0 HW
 * 2026-11-19) and the copy check accepts; a changed root mode and a
 * changed owner of a listed file stay refused. */
#define _GNU_SOURCE
#define ROMRAM_HOST_TEST
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "romram-sha256.h"
#include "romram.h"

static int verbose = 1;
static void rr_log(const char *fmt, ...)
{
        va_list ap;
        if (!verbose)
                return;
        va_start(ap, fmt);
        printf("  log: ");
        vprintf(fmt, ap);
        printf("\n");
        va_end(ap);
}

static struct rr_manifest m;

#ifdef RR_MODEM
/* the vendor rc's EFS root on the phone: system:radio 0771 */
#define EFS_ROOT_UID 1000
#define EFS_ROOT_GID 1001

static int copy_case(const char *name, const char *list, const char *dir, int check, int want_ok, unsigned want_n)
{
        unsigned n = 0;
        int e = rr_efs_apply(list, NULL, dir, check, &n);
        int ok = want_ok ? !e && n == want_n : e == -EBADMSG;
        printf("efs-ro copy check %s: errno=%d files=%u (%s)\n", name, -e, n, ok ? "ok" : "FAIL");
        return !ok;
}

static int efs_copy_check(const char *list, const char *dir, unsigned files)
{
        char text[8192], rel[256], path[4096];
        struct stat st;
        int fails = 0, fd, k = -1;
        ssize_t got;
        if ((fd = open(list, O_RDONLY | O_CLOEXEC)) < 0)
                return 1;
        got = read(fd, text, sizeof(text) - 1);
        close(fd);
        if (got <= 0)
                return 1;
        text[got] = 0;
        /* the first F entry (a listed file) */
        for (char *l = text; l && *l; l = strchr(l, '\n') ? strchr(l, '\n') + 1 : NULL) {
                if (l[0] == 'F' && sscanf(l, "F %255s", rel) == 1) {
                        k = 1;
                        break;
                }
        }
        if (k < 0 || (size_t)snprintf(path, sizeof(path), "%s/%s", dir, rel) >= sizeof(path) ||
            stat(dir, &st) || (st.st_mode & 07777) != 0771)
                return 1;
        if (chown(dir, EFS_ROOT_UID, EFS_ROOT_GID))
                return 1;
        fails += copy_case("root system:radio, plain check (M0 HW)", list, dir, 1, 0, 0);
        fails += copy_case("root system:radio, copy check", list, dir, RR_EFS_CHECK_COPY, 1, files);
        if (chmod(dir, 0770))
                return 1;
        fails += copy_case("root mode 0770", list, dir, RR_EFS_CHECK_COPY, 0, 0);
        if (chmod(dir, 0771) || stat(path, &st) || chown(path, st.st_uid + 1, st.st_gid))
                return 1;
        fails += copy_case("listed file owner changed", list, dir, RR_EFS_CHECK_COPY, 0, 0);
        if (chown(path, st.st_uid, st.st_gid))
                return 1;
        fails += copy_case("restored", list, dir, RR_EFS_CHECK_COPY, 1, files);
        return fails;
}
#endif

static int run(const char *manifest, const char *root, const char *repl)
{
        int e = rr_parse(&m, manifest);
        if (e)
                return e;
        return rr_verify(&m, root, repl);
}

int main(int argc, char **argv)
{
        int fails = 0, e;
        if (argc != 7 && argc != 12) {
                fprintf(stderr, "usage: %s manifest root repl bad-sha bad-unknown bad-absent"
                        " [efs-list efs-src efs-out efs-bad-list efs-bad-out]\n", argv[0]);
                return 2;
        }
        e = run(argv[1], argv[2], argv[3]);
        printf("positive: errno=%d files_hashed=%u entries=%d walks=%d repl=%d\n",
               -e, m.files_hashed, m.n, m.nwalks, m.nrepl);
        if (e) fails++;
        for (int i = 4; i < 7; i++) {
                e = run(argv[i], argv[2], argv[3]);
                printf("negative %s: errno=%d (%s)\n", argv[i], -e, e ? "rejected, ok" : "ACCEPTED, FAIL");
                if (!e) fails++;
        }
        if (argc == 12) {
                unsigned n = 0, n2 = 0;
                e = rr_efs_apply(argv[7], argv[8], argv[9], 0, &n);
                if (!e)
                        e = rr_efs_apply(argv[7], NULL, argv[9], 1, &n2);
                printf("efs-ro positive: errno=%d files=%u checked=%u\n", -e, n, n2);
                if (e || n != n2) fails++;
#ifdef RR_MODEM
                fails += efs_copy_check(argv[7], argv[9], n);
#endif
                e = rr_efs_apply(argv[10], argv[8], argv[11], 0, &n);
                printf("efs-ro negative %s: errno=%d (%s)\n", argv[10], -e, e ? "rejected, ok" : "ACCEPTED, FAIL");
                if (!e) fails++;
        }
        printf("result: %s\n", fails ? "FAIL" : "PASS");
        return fails ? 1 : 0;
}

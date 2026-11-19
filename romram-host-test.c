/* SPDX-License-Identifier: GPL-2.0 */
/* Host test: run romram.h manifest parsing/verification against the
 * read-only loop-mounted partition backups, plus negative cases.
 * EFS_RO_DIR builds add: efs-ro list populate + check into an empty
 * directory, and a list with a wrong sha256 that must be refused.
 * MODEM builds (-DRR_MODEM) add the whole-EFS copy check (RR_EFS_CHECK_COPY)
 * on its own fixture (R6, efs_copy_check()). */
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
/*
 * R6 (Sol R1 S9): a dedicated fixture instead of the build's manifest. The
 * copy check (RR_EFS_CHECK_COPY) against what the phone does to its EFS:
 * the vendor rc's root owner (M0 HW r2, line 2) and 4.9 rewriting a live
 * calibration file in place (M0 HW r5, line 25); and what must still fail.
 */
static int fx_write(const char *path, const char *data, size_t n)
{
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        ssize_t w;
        if (fd < 0)
                return -1;
        w = write(fd, data, n);
        close(fd);
        return w == (ssize_t)n ? 0 : -1;
}

static int fx_sha(const char *path, char *hex)
{
        unsigned long long got;
        int fd = open(path, O_RDONLY | O_CLOEXEC), e;
        if (fd < 0)
                return -1;
        e = rr_sha_fd(fd, hex, &got);
        close(fd);
        return e;
}

static int fx_poke(const char *path, off_t at, char c)
{
        int fd = open(path, O_WRONLY | O_CLOEXEC);
        ssize_t w;
        if (fd < 0)
                return -1;
        w = pwrite(fd, &c, 1, at);
        close(fd);
        return w == 1 ? 0 : -1;
}

static int copy_case(const char *name, const char *list, const char *dir, int check, int want_err, unsigned want_n)
{
        unsigned n = 0;
        int e = rr_efs_apply(list, NULL, dir, check, &n);
        int ok = e == want_err && n == want_n;
        printf("efs-ro copy check %s: errno=%d files=%u (%s)\n", name, -e, n, ok ? "ok" : "FAIL");
        return !ok;
}

static int efs_copy_check(const char *fx)
{
        static const char plain[] = "abc\n", live[] = "0123456789abcdefghijklmno", rdc[] = "ABCDEFGHIJKL";
        char src[512], dst[512], list[512], f[3][600], h[3][65], text[2048], p_plain[700], p_live[700], p_rdc[700],
             p_moved[700];
        unsigned n = 0;
        int fails = 0;
        snprintf(src, sizeof(src), "%s/src", fx);
        snprintf(dst, sizeof(dst), "%s/dst", fx);
        snprintf(list, sizeof(list), "%s/list", fx);
        if (mkdir(src, 0700) || mkdir(dst, 0700))
                return 1;
        for (int i = 0; i < 3; i++)
                snprintf(f[i], sizeof(f[i]), "%s/f%d", src, i);
        if (fx_write(f[0], plain, 4) || fx_write(f[1], live, 25) || fx_write(f[2], rdc, 12) ||
            fx_sha(f[0], h[0]) || fx_sha(f[1], h[1]) || fx_sha(f[2], h[2]))
                return 1;
        snprintf(text, sizeof(text),
                 "# fixture\n"
                 "D . 1001 1000 0771\n"
                 "D FactoryApp 1000 1000 0775\n"
                 "F FactoryApp/plain 1000 1001 0660 4 %s f0\n"
                 "F FactoryApp/gyro_cal_data 0 1000 0600 25 %s f1\n"
                 "D maxim 1041 1005 0770\n"
                 "F maxim/rdc_cal 1041 1005 0660 12 %s f2\n"
                 "K FactoryApp/gyro_cal_data gyro_cal_data\n", h[0], h[1], h[2]);
        if (fx_write(list, text, strlen(text)))
                return 1;
        if (rr_efs_apply(list, src, dst, 0, &n) || n != 3)
                return 1;
        snprintf(p_plain, sizeof(p_plain), "%s/FactoryApp/plain", dst);
        snprintf(p_live, sizeof(p_live), "%s/FactoryApp/gyro_cal_data", dst);
        snprintf(p_rdc, sizeof(p_rdc), "%s/maxim/rdc_cal", dst);
        snprintf(p_moved, sizeof(p_moved), "%s/FactoryApp/moved", dst);
        fails += copy_case("populated, plain check", list, dst, 1, 0, 3);
        fails += copy_case("populated, copy check", list, dst, RR_EFS_CHECK_COPY, 0, 3);
        /* the phone: root system:radio (vendor rc) and the live file rewritten in place */
        if (chown(dst, 1000, 1001))
                return 1;
        fails += copy_case("root system:radio, plain check (M0 HW r2 line 2)", list, dst, 1, -EBADMSG, 0);
        if (fx_poke(p_live, 13, 'Z'))
                return 1;
        fails += copy_case("live calibration rewritten, copy check", list, dst, RR_EFS_CHECK_COPY, 0, 3);
        if (chown(dst, 1001, 1000))
                return 1;
        fails += copy_case("live calibration rewritten, plain check (M0 HW r5 line 25)", list, dst, 1, -EBADMSG, 1);
        if (chown(dst, 1000, 1001))
                return 1;
        /* still refused in the copy check */
        if (truncate(p_live, 26))
                return 1;
        fails += copy_case("live size changed", list, dst, RR_EFS_CHECK_COPY, -EBADMSG, 2);
        if (truncate(p_live, 25) || chown(p_live, 1000, 1000))
                return 1;
        fails += copy_case("live owner changed", list, dst, RR_EFS_CHECK_COPY, -EBADMSG, 2);
        if (chown(p_live, 0, 1000) || chmod(p_live, 0640))
                return 1;
        fails += copy_case("live mode changed", list, dst, RR_EFS_CHECK_COPY, -EBADMSG, 2);
        if (chmod(p_live, 0600) || rename(p_live, p_moved))
                return 1;
        fails += copy_case("live missing", list, dst, RR_EFS_CHECK_COPY, -ENOENT, 2);
        if (rename(p_moved, p_live) || fx_poke(p_plain, 1, 'X') || chmod(p_rdc, 0640))
                return 1;
        fails += copy_case("plain content and another mode changed (both named)", list, dst, RR_EFS_CHECK_COPY,
                           -EBADMSG, 1);
        if (fx_poke(p_plain, 1, 'b') || chmod(p_rdc, 0660) || chmod(dst, 0770))
                return 1;
        fails += copy_case("root mode 0770", list, dst, RR_EFS_CHECK_COPY, -EBADMSG, 3);
        if (chmod(dst, 0771))
                return 1;
        fails += copy_case("restored", list, dst, RR_EFS_CHECK_COPY, 0, 3);
        /*
         * R7 (Sol R2 S13): only gyro_cal_data -> gyro_cal_data and
         * baro_delta -> baro_delta are exempt from the content hash; any
         * other K entry keeps full sha256 verification. gyro_cal_data still
         * holds the rewritten byte 13 here.
         */
        {
                static const char *const klines[][2] = {
                        { "K FactoryApp/gyro_cal_data baro_delta\n", "live file fed to another slot" },
                        { "K FactoryApp/gyro_cal_data calibration_data\n", "live file fed to an unexpected slot" },
                        { "K maxim/rdc_cal gyro_cal_data\n", "another file fed to the gyro slot" },
                };
                char list2[600], t2[2048 + 64];
                char *k = strstr(text, "K FactoryApp/gyro_cal_data gyro_cal_data\n");
                if (!k)
                        return fails + 1;
                snprintf(list2, sizeof(list2), "%s/list2", fx);
                for (size_t i = 0; i < sizeof(klines) / sizeof(klines[0]); i++) {
                        snprintf(t2, sizeof(t2), "%.*s%s", (int)(k - text), text, klines[i][0]);
                        if (fx_write(list2, t2, strlen(t2)))
                                return fails + 1;
                        fails += copy_case(klines[i][1], list2, dst, RR_EFS_CHECK_COPY, -EBADMSG, 2);
                }
                /*
                 * R8 (Sol R3 S23): gyro_cal_data fed to its own slot and also to
                 * calibration_data loses the exemption (its content is hashed).
                 */
                snprintf(t2, sizeof(t2), "%sK FactoryApp/gyro_cal_data calibration_data\n", text);
                if (fx_write(list2, t2, strlen(t2)))
                        return fails + 1;
                fails += copy_case("live file fed to its slot and to calibration_data", list2, dst,
                                   RR_EFS_CHECK_COPY, -EBADMSG, 2);
                snprintf(t2, sizeof(t2), "K FactoryApp/gyro_cal_data calibration_data\n%s", text);
                if (fx_write(list2, t2, strlen(t2)))
                        return fails + 1;
                fails += copy_case("the other slot listed first", list2, dst, RR_EFS_CHECK_COPY, -EBADMSG, 2);
                /* the expected pair plus an extra K line for a changed plain file */
                if (fx_poke(p_plain, 1, 'X'))
                        return fails + 1;
                snprintf(t2, sizeof(t2), "%sK FactoryApp/plain hw_offset\n", text);
                if (fx_write(list2, t2, strlen(t2)))
                        return fails + 1;
                fails += copy_case("K line on a plain file (content still hashed)", list2, dst, RR_EFS_CHECK_COPY,
                                   -EBADMSG, 2);
                if (fx_poke(p_plain, 1, 'b'))
                        return fails + 1;
                fails += copy_case("restored, with the extra K line", list2, dst, RR_EFS_CHECK_COPY, 0, 3);
        }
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
#ifdef RR_MODEM
        /* R7 (Sol R2 S12): the copy-check fixture is the last argument, with or
         * without the optional efs-ro list arguments (MODEM without EFS_RO_DIR) */
        const char *fixture = argc == 8 || argc == 13 ? argv[--argc] : NULL;
#endif
        if (argc != 7 && argc != 12) {
                fprintf(stderr, "usage: %s manifest root repl bad-sha bad-unknown bad-absent"
                        " [efs-list efs-src efs-out efs-bad-list efs-bad-out] [copy-fixture-dir (MODEM)]\n", argv[0]);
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
                e = rr_efs_apply(argv[10], argv[8], argv[11], 0, &n);
                printf("efs-ro negative %s: errno=%d (%s)\n", argv[10], -e, e ? "rejected, ok" : "ACCEPTED, FAIL");
                if (!e) fails++;
        }
#ifdef RR_MODEM
        if (!fixture) {
                printf("efs-ro copy check: no fixture directory: FAIL\n");
                fails++;
        } else {
                fails += efs_copy_check(fixture);
        }
#endif
        printf("result: %s\n", fails ? "FAIL" : "PASS");
        return fails ? 1 : 0;
}

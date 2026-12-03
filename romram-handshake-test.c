/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Host test of romram-handshake.h (ROM-RAM PID1 handshake, kernel log drain,
 * forwarding writer): the accepted frame order and its gates, the drain until
 * EAGAIN and its stage failures, the disabled-stage READY reply and where it
 * lands in the stream, and the serial-reopen and partial-write paths.
 * Built with ASan/UBSan by build.sh step 3; exit 0 = PASS.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char alog[256][512];
static int nalog, announce_rc;
static int announce(const char *fmt, ...)
{
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(alog[nalog % 256], sizeof(alog[0]), fmt, ap);
        va_end(ap);
        nalog++;
        return announce_rc;
}
#include "romram-cache.h"
#include "romram-handshake.h"

static int checks, fails;
#define CHECK(c) do { checks++; if (!(c)) { fails++; \
        printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); } } while (0)

static int logged(const char *needle)
{
        for (int i = 0; i < nalog && i < 256; i++)
                if (strstr(alog[i], needle))
                        return 1;
        return 0;
}

/* ------------------------------------------------ fake serial writer -- */
static char out[8 << 20];
static size_t outlen;
static size_t wmax = (size_t)-1;   /* bytes per write() */
static long wbudget = -1;          /* bytes until EAGAIN, -1 unlimited */
static int werr;                   /* errno of a hard failure */
static int wagain;                 /* the next N writes return EAGAIN */

static ssize_t fake_write(int fd, const void *b, size_t n)
{
        (void)fd;
        if (werr) {
                errno = werr;
                return -1;
        }
        if (wagain) {
                wagain--;
                errno = EAGAIN;
                return -1;
        }
        if (wbudget == 0) {
                errno = EAGAIN;
                return -1;
        }
        if (n > wmax)
                n = wmax;
        if (wbudget > 0 && n > (size_t)wbudget)
                n = (size_t)wbudget;
        if (wbudget > 0)
                wbudget -= (long)n;
        if (outlen + n > sizeof(out))
                abort();
        memcpy(out + outlen, b, n);
        outlen += n;
        return (ssize_t)n;
}

static void out_reset(void)
{
        outlen = 0;
        wmax = (size_t)-1;
        wbudget = -1;
        werr = wagain = 0;
}

/* ------------------------------------------------- fake kmsg reader --- */
struct step { int err; const char *text; };   /* err 0 + text NULL = EOF */
static const struct step *script;
static size_t nscript, pos;
static int endless;                /* after the script: records forever */

static ssize_t fake_read(int fd, void *b, size_t n)
{
        (void)fd;
        if (pos >= nscript) {
                if (endless) {
                        memcpy(b, "x\n", 2);
                        return 2;
                }
                errno = EAGAIN;
                return -1;
        }
        const struct step s = script[pos++];
        if (s.text) {
                size_t l = strlen(s.text);
                if (l > n)
                        abort();
                memcpy(b, s.text, l);
                return (ssize_t)l;
        }
        if (!s.err)
                return 0;
        errno = s.err;
        return -1;
}

static char cache[1 << 16];
static size_t clen, ccap = sizeof(cache);
static size_t fake_keep(const char *s, size_t n)
{
        size_t d = 0;
        if (clen + n > ccap) {
                d = clen + n - ccap;
                memmove(cache, cache + d, clen - d);
                clen -= d;
        }
        memcpy(cache + clen, s, n);
        clen += n;
        return d;
}
static size_t fake_len(void) { return clen; }

static char rec[8192];
static struct kmsg_drain drain_new(void)
{
        struct kmsg_drain d = { .fd = 3, .record = rec, .record_size = sizeof(rec),
                                .rd = fake_read, .keep = fake_keep, .cache_len = fake_len };
        return d;
}

#define RUN(steps) do { script = (steps); nscript = sizeof(steps) / sizeof((steps)[0]); \
        pos = 0; } while (0)

/* The fake-cache stream state (the production one is history_sent and
 * history_gap, with a local tail). */
static size_t sent;
static int tail_nl, gap;

static void reset(struct ufs_handshake *s)
{
        memset(s, 0, sizeof(*s));
        nalog = 0;
        announce_rc = 0;
        clen = 0;
        ccap = sizeof(cache);
        endless = 0;
        out_reset();
        history_len = history_sent = 0;
        history_dropped = 0;
        history_gap = 0;
        gap = 0;
}

/* Production cache (romram-cache.h): forward one container line and keep the
 * bytes it should add to the host stream in stream[]. */
static char stream[8 << 20];
static size_t slen;
static void container_line(struct forward *f, unsigned int seq)
{
        static char payload[2000];
        memset(payload, 'q', sizeof(payload));
        snprintf(payload, sizeof(payload), "seq=%07u ", seq);
        payload[strlen(payload)] = 'q';
        forward_line(f, payload, sizeof(payload));
        stream[slen++] = f->prefix;
        stream[slen++] = ';';
        memcpy(stream + slen, payload, sizeof(payload));
        slen += sizeof(payload);
        stream[slen++] = '\n';
}

static int pump_history(struct ufs_handshake *s, int *tail)
{
        int error = 0;
        for (int i = 0; i < 4096; i++) {
                size_t written;
                error = ufs_forward(s, 5, fake_write, history, history_len, &history_sent, tail,
                                    &history_gap, &written);
                if (error || !written)
                        break;
        }
        return error;
}

static void feed(struct ufs_handshake *s, const char *t)
{
        ufs_input(s, t, strlen(t));
}

/* Forward until nothing moves (bounded). Returns the last error. */
static int pump(struct ufs_handshake *s)
{
        int error = 0;
        for (int i = 0; i < 4096; i++) {
                size_t written;
                error = ufs_forward(s, 5, fake_write, cache, clen, &sent, &tail_nl, &gap, &written);
                if (error || (!written && !wagain))
                        break;
        }
        return error;
}

static void set_cache(const char *t)
{
        clen = strlen(t);
        memcpy(cache, t, clen);
}

static int out_is(const char *want)
{
        size_t l = strlen(want);
        if (outlen == l && !memcmp(out, want, l))
                return 1;
        printf("  got  [%.*s]\n  want [%s]\n", (int)outlen, out, want);
        return 0;
}

int main(void)
{
        struct ufs_handshake s;
        struct kmsg_drain d;
        char want[512], buf[64];

        /* 1. Normal order: READY, PROBE (only after the snapshot was sent),
         * START, then DONE. */
        reset(&s);
        CHECK(!strcmp(ufs_stage_text(&s, buf, sizeof(buf)), "ok"));
        feed(&s, UFS_READY);
        CHECK(s.ready && !s.failed && !s.dis_owed && !s.forward);
        s.snapshot_sent = 1;
        feed(&s, UFS_PROBE);
        CHECK(s.requested && !s.failed);
        feed(&s, ROM_START);
        CHECK(s.start_requested && s.input_done && !s.failed);
        feed(&s, ROM_DONE);
        CHECK(s.done_requested == 1);

        /* 1b. PROBE before the snapshot reached the host: gate unchanged, and
         * the host (ready) is told. */
        reset(&s);
        feed(&s, UFS_READY);
        feed(&s, UFS_PROBE);
        CHECK(s.failed && !s.requested && !strcmp(s.fail_reason, "probe-before-snapshot-sent"));
        CHECK(s.fail_errno == EPROTO && s.dis_owed == 1);

        /* 2. The int14 r0 case: EPIPE before READY. The drain still runs until
         * EAGAIN, the stage is disabled, READY gets one line and the log. */
        reset(&s);
        {
                static const struct step st[] = {
                        { 0, "6,1,0,-;a\n" }, { EPIPE, NULL }, { 0, "6,3,0,-;b\n" }, { EAGAIN, NULL },
                };
                RUN(st);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 65536, 0) == KMSG_EMPTY);
        CHECK(pos == 4 && d.lost == 1);
        CHECK(clen == 20 && !memcmp(cache, "6,1,0,-;a\n6,3,0,-;b\n", 20));
        CHECK(s.failed && !strcmp(s.fail_reason, "kernel-log-loss") && s.fail_errno == EPIPE);
        CHECK(!s.snapshot_announced && !logged(UFS_SNAPSHOT));
        CHECK(!strcmp(ufs_stage_text(&s, buf, sizeof(buf)), "disabled:kernel-log-loss"));
        CHECK(logged("UFS/ROM stage disabled reason=kernel-log-loss errno=32; no retry"));
        CHECK(!s.dis_owed);             /* nobody asked yet */
        sent = 0; tail_nl = 1;
        CHECK(pump(&s) == 0 && outlen == 0);    /* host silent: nothing is written */
        feed(&s, UFS_READY);
        CHECK(!s.ready && s.forward && s.dis_owed == 1);
        CHECK(logged("UFS host ready while the stage is disabled (reason=kernel-log-loss errno=32)"));
        CHECK(pump(&s) == 0);
        CHECK(out_is("CROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\n"
                     "6,1,0,-;a\n6,3,0,-;b\n"));
        CHECK(!s.dis_owed && sent == clen);
        /* The stage stays disabled: PROBE and START change nothing. */
        s.snapshot_sent = 1;
        feed(&s, UFS_PROBE);
        feed(&s, ROM_START);
        CHECK(!s.requested && !s.start_requested && !s.ready && !s.input_done);
        feed(&s, ROM_DONE);
        CHECK(s.done_requested == 1);

        /* 3. Sol R3-S2: an EPIPE on the very first read still disables. */
        reset(&s);
        {
                static const struct step st[] = { { EPIPE, NULL }, { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 65536, 0) == KMSG_EMPTY);
        CHECK(s.failed && !strcmp(s.fail_reason, "kernel-log-loss") && d.lost == 1);

        /* 4. After the probe was attempted, loss is counted, not a failure. */
        reset(&s);
        s.attempted = 1;
        {
                static const struct step st[] = { { EPIPE, NULL }, { 0, "r\n" }, { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 4096, 1) == KMSG_EMPTY);
        CHECK(!s.failed && d.lost == 1 && clen == 2);

        /* 5. Until EAGAIN: 5000 records in one call; the bound stops a flood. */
        reset(&s);
        {
                static struct step many[5001];
                for (int i = 0; i < 5000; i++)
                        many[i] = (struct step){ 0, "x\n" };
                many[5000] = (struct step){ EAGAIN, NULL };
                RUN(many);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 65536, 0) == KMSG_EMPTY);
        CHECK(pos == 5001 && clen == 10000 && !s.failed);
        reset(&s);
        endless = 1;
        nscript = pos = 0;
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 10, 0) == KMSG_LIMIT && clen == 20);
        endless = 0;
        d.fd = -1;
        CHECK(kmsg_drain(&d, &s, 10, 0) == KMSG_NO_READER);

        /* 6. Snapshot: only the main-loop drain announces it, once; the record
         * carrying it sets the end offset. A failed announce disables. */
        reset(&s);
        {
                static const struct step st[] = { { 0, "a\n" }, { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 4096, 1) == KMSG_EMPTY);
        CHECK(s.snapshot_announced && logged(UFS_SNAPSHOT) && !s.snapshot_seen);
        {
                static const struct step st[] = {
                        { 0, "6,9,0,-;crownlte-diag: " UFS_SNAPSHOT "\n" }, { 0, "z\n" }, { EAGAIN, NULL },
                };
                RUN(st);
        }
        CHECK(kmsg_drain(&d, &s, 4096, 1) == KMSG_EMPTY);
        CHECK(s.snapshot_seen && s.snapshot_end == clen - 2);
        reset(&s);
        announce_rc = -EIO;
        {
                static const struct step st[] = { { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        kmsg_drain(&d, &s, 4096, 1);
        CHECK(s.failed && !strcmp(s.fail_reason, "snapshot-log-write"));

        /* 7. Cache drop before the probe disables; after it, it does not. */
        reset(&s);
        ccap = 4;
        {
                static const struct step st[] = { { 0, "abc\n" }, { 0, "de\n" }, { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        kmsg_drain(&d, &s, 4096, 0);
        CHECK(s.failed && !strcmp(s.fail_reason, "history-drop") && s.fail_errno == ENOBUFS);
        reset(&s);
        ccap = 4;
        s.attempted = 1;
        {
                static const struct step st[] = { { 0, "abc\n" }, { 0, "de\n" }, { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        kmsg_drain(&d, &s, 4096, 0);
        CHECK(!s.failed);

        /* 8. Read errors: EIO and EOF disable and stop; EINTR is retried. */
        reset(&s);
        {
                static const struct step st[] = { { EINTR, NULL }, { 0, "a\n" }, { EIO, NULL }, { 0, "b\n" } };
                RUN(st);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 4096, 0) == KMSG_STOP);
        CHECK(pos == 3 && clen == 2 && s.failed && !strcmp(s.fail_reason, "kernel-log-read") &&
              s.fail_errno == EIO);
        reset(&s);
        {
                static const struct step st[] = { { 0, NULL } };
                RUN(st);
        }
        d = drain_new();
        CHECK(kmsg_drain(&d, &s, 4096, 0) == KMSG_STOP);
        CHECK(s.failed && s.fail_errno == EIO);

        /* 9. READY while disabled: byte by byte, after noise, after a false
         * start; repeated READY owes at most two lines. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        {
                const char *t = "zzCROWNLTE-UFS-READCROWNLTE-UFS-READY-1\n";
                for (size_t i = 0; t[i]; i++)
                        ufs_input(&s, t + i, 1);
        }
        CHECK(s.dis_owed == 1 && s.forward && !s.ready);
        for (int i = 0; i < 5; i++)
                feed(&s, UFS_READY);
        CHECK(s.dis_owed == 2);
        feed(&s, "CROWNLTE-UFS-READY-2\n");
        CHECK(s.dis_owed == 2 && s.dis_ready_len == 0);

        /* 10. A READY the host was half-way through when the stage failed. */
        reset(&s);
        feed(&s, "CROWNLTE-UFS-");
        CHECK(!s.failed && s.line_len == 13);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        feed(&s, "READY-1\n");
        CHECK(s.dis_owed == 1 && s.forward);

        /* 11. Invalid frame: no carry over the bad byte; a later READY is
         * answered with the reason. */
        reset(&s);
        feed(&s, "CROWNLTE-UFS-X");
        CHECK(s.failed && !strcmp(s.fail_reason, "invalid-frame") && s.fail_errno == EPROTO);
        feed(&s, "READY-1\n");
        CHECK(!s.dis_owed);
        feed(&s, UFS_READY);
        CHECK(s.dis_owed == 1);
        set_cache("k\n");
        sent = 0; tail_nl = 1;
        pump(&s);
        snprintf(want, sizeof(want), "CROWNLTE-UFS-DISABLED-1 reason=invalid-frame errno=%d\nk\n", EPROTO);
        CHECK(out_is(want));

        /* 12. Failure after READY with the stream mid-record: the record is
         * finished first, then the line, then the rest. */
        reset(&s);
        feed(&s, UFS_READY);
        set_cache("abc\ndef\nghi\n");
        sent = 5; tail_nl = 0;
        ufs_fail(&s, "history-drop", ENOBUFS);
        CHECK(s.dis_owed == 1 && !s.forward);
        pump(&s);
        snprintf(want, sizeof(want), "ef\nCROWNLTE-UFS-DISABLED-1 reason=history-drop errno=%d\nghi\n", ENOBUFS);
        CHECK(out_is(want));

        /* 13. Mid-line with nothing left to send: leading newline. */
        reset(&s);
        feed(&s, UFS_READY);
        set_cache("abc");
        sent = 3; tail_nl = 0;
        ufs_fail(&s, "serial-read", EIO);
        pump(&s);
        snprintf(want, sizeof(want), "\nCROWNLTE-UFS-DISABLED-1 reason=serial-read errno=%d\n", EIO);
        CHECK(out_is(want));

        /* 14. One byte per write with EAGAIN in between: same stream. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        feed(&s, UFS_READY);
        set_cache("6,1,0,-;a\n6,3,0,-;b\n");
        sent = 0; tail_nl = 1;
        wmax = 1;
        for (int i = 0; i < 200 && (sent < clen || s.dis_owed); i++) {
                size_t written;
                wagain = i % 3 == 0;
                CHECK(ufs_forward(&s, 5, fake_write, cache, clen, &sent, &tail_nl, &gap, &written) == 0);
        }
        CHECK(out_is("CROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\n"
                     "6,1,0,-;a\n6,3,0,-;b\n"));

        /* 15. Sol R1-S1: a reply cut by a write error after "CROWN" reached
         * the host, then a reopen. The captured output is kept, as the host
         * keeps it: the restarted reply must start on a new line. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        feed(&s, UFS_READY);
        set_cache("a\n");
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 0);    /* first endpoint */
        CHECK(sent == 0 && tail_nl == 1);
        wbudget = 5;
        pump(&s);
        CHECK(out_is("CROWN") && s.dis_off == 5 && s.dis_owed == 1);
        werr = EIO;
        {
                size_t written;
                CHECK(ufs_forward(&s, 5, fake_write, cache, clen, &sent, &tail_nl, &gap, &written) == EIO);
        }
        werr = 0;
        wbudget = -1;
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 1);
        CHECK(s.dis_owed == 1 && !s.dis_len && !tail_nl && sent == 0);
        pump(&s);
        CHECK(out_is("CROWN\nCROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\na\n"));
        /* 15b. The same with nothing cached: the line carries the newline. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        feed(&s, UFS_READY);
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 0);
        wbudget = 5;
        pump(&s);
        wbudget = -1;
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 1);
        pump(&s);
        CHECK(out_is("CROWN\nCROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\n"));

        /* 16. Reopen after the whole line and the log went out: told again
         * (after a newline, the tail being unknown), then the log from 0. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        feed(&s, UFS_READY);
        set_cache("a\n");
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 0);
        pump(&s);
        CHECK(out_is("CROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\na\n"));
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 1);
        pump(&s);
        CHECK(out_is("CROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\na\n"
                     "\nCROWNLTE-UFS-DISABLED-1 reason=kernel-log-loss errno=32\na\n"));
        /* 16b. Stage fine, the log cut mid-record by a write error: the log
         * restarts at 0 (as before) on a new line. */
        reset(&s);
        feed(&s, UFS_READY);
        set_cache("abc\ndef\n");
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 0);
        wbudget = 5;
        pump(&s);
        CHECK(out_is("abc\nd"));
        wbudget = -1;
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 1);
        CHECK(!s.dis_owed);
        pump(&s);
        CHECK(out_is("abc\nd\nabc\ndef\n"));
        /* 16c. First endpoint, stage fine: the stream is unchanged. */
        reset(&s);
        feed(&s, UFS_READY);
        set_cache("a\n");
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 0);
        pump(&s);
        CHECK(!s.dis_owed && out_is("a\n"));
        /* Failed before READY and never asked: a reopen owes nothing. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        ufs_serial_reopened(&s, &sent, &tail_nl, &gap, 1);
        CHECK(!s.dis_owed);

        /* 17. A hard write error is returned; nothing counted as written. */
        reset(&s);
        feed(&s, UFS_READY);
        set_cache("a\n");
        sent = 0; tail_nl = 1;
        werr = EIO;
        {
                size_t written = 99;
                CHECK(ufs_forward(&s, 5, fake_write, cache, clen, &sent, &tail_nl, &gap, &written) == EIO);
                CHECK(written == 0 && sent == 0);
                CHECK(ufs_forward(&s, -1, fake_write, cache, clen, &sent, &tail_nl, &gap, &written) == 0);
                CHECK(written == 0);
        }

        /* 18. The snapshot counts as sent once the host has it. */
        reset(&s);
        feed(&s, UFS_READY);
        set_cache("abcd\nef\n");
        s.snapshot_seen = 1;
        s.snapshot_end = 5;
        sent = 0; tail_nl = 1;
        wbudget = 4;
        pump(&s);
        CHECK(!s.snapshot_sent);
        wbudget = -1;
        pump(&s);
        CHECK(s.snapshot_sent);

        /* 19. Serial input through a real pipe: READY, then EOF after READY
         * disables and owes the line; in the disabled stage only DONE and
         * READY count, and read errors are not failures. */
        reset(&s);
        {
                int p[2];
                CHECK(!pipe2(p, O_NONBLOCK));
                CHECK(write(p[1], UFS_READY, strlen(UFS_READY)) == (ssize_t)strlen(UFS_READY));
                ufs_input_poll(&s, p[0]);
                CHECK(s.ready && !s.failed);
                ufs_input_poll(&s, p[0]);       /* EAGAIN: nothing */
                CHECK(!s.failed);
                close(p[1]);
                ufs_input_poll(&s, p[0]);
                CHECK(s.failed && !strcmp(s.fail_reason, "serial-eof-after-ready") && s.dis_owed == 1);
                close(p[0]);
                CHECK(!pipe2(p, O_NONBLOCK));
                CHECK(write(p[1], "junk" ROM_DONE, 4 + strlen(ROM_DONE)) == (ssize_t)(4 + strlen(ROM_DONE)));
                ufs_input_poll(&s, p[0]);
                CHECK(s.done_requested == 1);
                close(p[0]);
                close(p[1]);
        }

        /* 20. Heartbeat text never overruns a short buffer. */
        reset(&s);
        ufs_fail(&s, "probe-before-snapshot-sent", EPROTO);
        CHECK(!strcmp(ufs_stage_text(&s, buf, 8), "disable"));
        CHECK(!strcmp(ufs_stage_text(&s, buf, sizeof(buf)), "disabled:probe-before-snapshot-sent"));

        /* 21. ufs_fail keeps the first reason. */
        reset(&s);
        ufs_fail(&s, "kernel-log-loss", EPIPE);
        ufs_fail(&s, "history-drop", ENOBUFS);
        CHECK(!strcmp(s.fail_reason, "kernel-log-loss") && s.fail_errno == EPIPE && nalog == 1);

        /* 22. Sol R1-S2: the production cache (romram-cache.h, fix 35619be).
         * Container L;/P; lines overflow the 4 MiB cache.
         * pass 0: the dropped bytes were all sent: history_sent moves back by
         *         the drop, the host gets the rest with no gap and no repeat.
         * pass 1: the drop includes unsent bytes: history_sent clamps to 0,
         *         the host gets a newline (its line was cut) and then exactly
         *         what the cache still holds; the gap is the counted drop. */
        for (int pass = 0; pass < 2; pass++) {
                struct forward fl = { .name = "logcat.txt", .prefix = 'L' };
                struct forward fp = { .name = "probe.txt", .prefix = 'P' };
                const size_t host_has = pass ? 1000 : 1000000;
                unsigned int seq = 0;
                size_t before, dropped;
                int tail;
                reset(&s);
                slen = 0;
                feed(&s, UFS_READY);
                ufs_serial_reopened(&s, &history_sent, &tail, &history_gap, 0);
                while (history_len + 2003 <= sizeof(history))
                        container_line(&fl, seq++);
                CHECK(history_dropped == 0 && history_len == slen);
                wbudget = (long)host_has;
                pump_history(&s, &tail);
                CHECK(outlen == host_has && history_sent == host_has);
                before = history_len;
                for (int i = 0; i < 10; i++)
                        container_line(i & 1 ? &fp : &fl, seq++);
                dropped = before + 10 * 2003 - sizeof(history);
                CHECK(history_len == sizeof(history));
                CHECK(history_dropped == dropped);
                CHECK(history_sent == (host_has > dropped ? host_has - dropped : 0));
                CHECK(!memcmp(history, stream + dropped, history_len));
                wbudget = -1;
                CHECK(pump_history(&s, &tail) == 0);
                CHECK(history_sent == history_len);
                if (!pass) {
                        CHECK(outlen == slen && !memcmp(out, stream, slen));
                } else {
                        CHECK(outlen == host_has + 1 + slen - dropped);
                        CHECK(!memcmp(out, stream, host_has) && out[host_has] == '\n' &&
                              !memcmp(out + host_has + 1, stream + dropped, slen - dropped));
                }
        }

        /* 23. Kernel records through kmsg_drain() into the production cache:
         * a drop before the probe disables the stage and is counted, and
         * history_sent moves back with it. */
        reset(&s);
        history_len = history_sent = sizeof(history) - 4;
        {
                static const struct step st[] = { { 0, "6,1,0,-;k\n" }, { EAGAIN, NULL } };
                RUN(st);
        }
        d = drain_new();
        d.keep = remember;
        d.cache_len = history_length;
        CHECK(kmsg_drain(&d, &s, 4096, 0) == KMSG_EMPTY);
        CHECK(s.failed && !strcmp(s.fail_reason, "history-drop"));
        CHECK(history_dropped == 6 && history_sent == sizeof(history) - 10);
        CHECK(history_len == sizeof(history) &&
              !memcmp(history + sizeof(history) - 10, "6,1,0,-;k\n", 10));

        /* 24. One input larger than the cache: its cut head counts as dropped
         * too (never sent), with the whole old cache. */
        reset(&s);
        history_len = 100;
        memset(stream, 'b', sizeof(history) + 7);
        CHECK(remember(stream, sizeof(history) + 7) == 107);
        CHECK(history_dropped == 107 && history_len == sizeof(history) && history_sent == 0);
        CHECK(history_gap == 1);
        /* The cut head alone (empty cache, nothing else discarded) is a gap. */
        reset(&s);
        CHECK(remember(stream, sizeof(history) + 7) == 7);
        CHECK(history_dropped == 7 && history_len == sizeof(history) && history_gap == 1);

        /* 25. Sol R2-S3: a partial nonblocking write stops in the middle of a
         * record past 1 MiB, the cache compacts (init.c's call, after the
         * probe), forwarding resumes. Nothing unsent was lost: the host
         * stream is byte-exact, no newline inserted.
         * 25b: the same cut with a DISABLED line owed: the record is finished
         * first, then the line, then the rest; still no newline inserted. */
        for (int owed = 0; owed < 2; owed++) {
                struct forward fl = { .name = "logcat.txt", .prefix = 'L' };
                const size_t cut = 1050000, rec_end = 525 * 2003;   /* cut is mid-record */
                const char *line = "CROWNLTE-UFS-DISABLED-1 reason=fork errno=11\n";
                unsigned int seq = 0;
                int tail;
                reset(&s);
                slen = 0;
                feed(&s, UFS_READY);
                s.attempted = 1;
                ufs_serial_reopened(&s, &history_sent, &tail, &history_gap, 0);
                for (int i = 0; i < 1000; i++)
                        container_line(&fl, seq++);
                wbudget = (long)cut;
                pump_history(&s, &tail);
                CHECK(history_sent == cut && !tail && out[outlen - 1] != '\n');
                history_compact(1024 * 1024);
                CHECK(history_sent == 0 && history_len == slen - cut && !history_gap);
                if (owed)
                        ufs_fail(&s, "fork", EAGAIN);
                for (int i = 0; i < 10; i++)
                        container_line(&fl, seq++);
                wbudget = -1;
                CHECK(pump_history(&s, &tail) == 0);
                if (!owed) {
                        CHECK(outlen == slen && !memcmp(out, stream, slen));
                } else {
                        CHECK(outlen == slen + strlen(line));
                        CHECK(!memcmp(out, stream, rec_end) &&
                              !memcmp(out + rec_end, line, strlen(line)) &&
                              !memcmp(out + rec_end + strlen(line), stream + rec_end, slen - rec_end));
                }
        }
        /* Below the threshold, and with nothing sent, compaction is a no-op. */
        reset(&s);
        remember("abc\n", 4);
        history_sent = 2;
        history_compact(3);
        CHECK(history_sent == 2 && history_len == 4);
        history_sent = 0;
        history_compact(0);
        CHECK(history_sent == 0 && history_len == 4 && !history_gap);

        /* 26. Reopen in the middle of a record (production cache): exactly one
         * newline, then the log again from its start. */
        {
                struct forward fl = { .name = "logcat.txt", .prefix = 'L' };
                int tail;
                reset(&s);
                slen = 0;
                feed(&s, UFS_READY);
                ufs_serial_reopened(&s, &history_sent, &tail, &history_gap, 0);
                for (unsigned int i = 0; i < 10; i++)
                        container_line(&fl, i);
                wbudget = 3000;
                pump_history(&s, &tail);
                CHECK(!tail && outlen == 3000);
                ufs_serial_reopened(&s, &history_sent, &tail, &history_gap, 1);
                CHECK(history_gap && !tail && history_sent == 0);
                wbudget = -1;
                pump_history(&s, &tail);
                CHECK(outlen == 3000 + 1 + slen && !memcmp(out, stream, 3000) &&
                      out[3000] == '\n' && !memcmp(out + 3001, stream, slen));
                CHECK(!history_gap);
        }

        /* 27. Loss of unsent bytes: with the host mid-line, exactly one
         * newline (pass 1 of test 22 checks the bytes); with the host at a
         * line start, none. A drop of sent bytes only is no gap. */
        for (int at_start = 0; at_start < 2; at_start++) {
                struct forward fl = { .name = "logcat.txt", .prefix = 'L' };
                const size_t host_has = at_start ? 2003 : 2000;
                unsigned int seq = 0;
                size_t before, dropped, nl;
                int tail;
                reset(&s);
                slen = 0;
                feed(&s, UFS_READY);
                ufs_serial_reopened(&s, &history_sent, &tail, &history_gap, 0);
                while (history_len + 2003 <= sizeof(history))
                        container_line(&fl, seq++);
                wbudget = (long)host_has;
                pump_history(&s, &tail);
                CHECK(tail == at_start);
                before = history_len;
                for (int i = 0; i < 10; i++)
                        container_line(&fl, seq++);
                dropped = before + 10 * 2003 - sizeof(history);
                CHECK(history_gap && history_sent == 0);
                wbudget = -1;
                pump_history(&s, &tail);
                nl = at_start ? 0 : 1;
                CHECK(outlen == host_has + nl + slen - dropped);
                CHECK(!memcmp(out, stream, host_has) && (at_start || out[host_has] == '\n') &&
                      !memcmp(out + host_has + nl, stream + dropped, slen - dropped));
                CHECK(!history_gap);
        }
        reset(&s);
        {
                struct forward fl = { .name = "logcat.txt", .prefix = 'L' };
                int tail;
                unsigned int seq = 0;
                slen = 0;
                feed(&s, UFS_READY);
                ufs_serial_reopened(&s, &history_sent, &tail, &history_gap, 0);
                while (history_len + 2003 <= sizeof(history))
                        container_line(&fl, seq++);
                wbudget = 1000000;
                pump_history(&s, &tail);
                for (int i = 0; i < 10; i++)
                        container_line(&fl, seq++);
                CHECK(history_dropped > 0 && history_sent > 0 && !history_gap);
        }

        printf("romram-handshake-test: %d checks, %d failures\n", checks, fails);
        printf("result: %s\n", fails ? "FAIL" : "PASS");
        return fails ? 1 : 0;
}

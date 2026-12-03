/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-RAM PID1: the host serial handshake, the kernel log drain and
 * the log forwarding writer. Included by init.c and by romram-handshake-test.c
 * (host). The includer defines, before including this file:
 *   static int announce(const char *fmt, ...);   0 = the line reached kmsg
 *
 * Only these exact frames are accepted, in this order. Input is never a
 * command language. Any other byte disables the UFS and ROM stages for the
 * boot; so does any loss of kernel-log records before the probe (the host must
 * hold the complete log from boot before it may ask for the probe).
 *
 * While the stage is disabled (build-39), nothing that starts a stage is
 * accepted again; READY is still matched, but only to tell the host why:
 * the reply is one line, "CROWNLTE-UFS-DISABLED-1 reason=<r> errno=<e>\n",
 * written at a line boundary of the serial stream, followed by the cached log
 * (read-only forwarding, so the capture holds the cause). The same line is
 * sent when the stage fails after READY was accepted, and again after the
 * serial endpoint is reopened, then after a newline because the host may
 * still hold a partial line from the earlier endpoint. PROBE and START stay
 * ignored; DONE still asks for the early default restart.
 */
#ifndef ROMRAM_HANDSHAKE_H
#define ROMRAM_HANDSHAKE_H
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

#define UFS_READY "CROWNLTE-UFS-READY-1\n"
#define UFS_PROBE "CROWNLTE-UFS-PROBE-1\n"
#define ROM_START "CROWNLTE-ROMRAM-START-1\n"
/* After START (or after the stage was disabled): exactly this frame asks for
 * an early default restart, the same reboot(RB_AUTOBOOT) the deadline uses.
 * Any other byte only resets the match; the deadline stays the safety net. */
#define ROM_DONE "CROWNLTE-ROMRAM-DONE-1\n"
#define UFS_SNAPSHOT "UFS readiness snapshot complete; probe remains held"
/* Device -> host only, never accepted as input. */
#define UFS_DISABLED "CROWNLTE-UFS-DISABLED-1"

struct ufs_handshake {
        int ready, failed, requested, attempted, start_requested, input_done;
        int snapshot_announced, snapshot_seen, snapshot_sent;
        size_t snapshot_end, line_len;
        char line[64];
        pid_t child;
        int reaped, wait_error, probe_status_ok;
        int done_requested;
        size_t done_len;
        /* Disabled stage (build-39). fail_reason is a string literal. */
        const char *fail_reason;
        int fail_errno;
        size_t dis_ready_len;   /* READY match progress while disabled */
        int forward;            /* READY seen while disabled: forward the log */
        int dis_owed;           /* DISABLED lines owed to the host, 0..2 */
        char dis_line[128];
        size_t dis_len, dis_off; /* line in progress: dis_off < dis_len */
};

static void ufs_owe_disabled(struct ufs_handshake *state)
{
        if (state->dis_owed < 2)
                state->dis_owed++;
}

static void ufs_fail(struct ufs_handshake *state, const char *reason, int error)
{
        if (state->failed)
                return;
        state->failed = 1;
        state->fail_reason = reason;
        state->fail_errno = error;
        /* A READY the host was half-way through still gets its answer. */
        if (!state->ready)
                state->dis_ready_len = state->line_len;
        if (state->ready)
                ufs_owe_disabled(state);        /* the host is listening now */
        announce("UFS/ROM stage disabled reason=%s errno=%d; no retry", reason, error);
}

/* "ok" or "disabled:<reason>", for the heartbeat. */
static const char *ufs_stage_text(const struct ufs_handshake *state, char *buf, size_t size)
{
        if (!state->failed)
                return "ok";
        snprintf(buf, size, "disabled:%s", state->fail_reason ? state->fail_reason : "unknown");
        return buf;
}

static void done_input(struct ufs_handshake *state, const char *input, size_t n)
{
        for (size_t i = 0; i < n && !state->done_requested; i++) {
                if (input[i] != ROM_DONE[state->done_len]) {
                        state->done_len = input[i] == ROM_DONE[0] ? 1 : 0;
                        continue;
                }
                if (++state->done_len == strlen(ROM_DONE))
                        state->done_requested = 1;
        }
}

/* Stage disabled: DONE as before, and READY only to owe the host a reply. */
static void disabled_input(struct ufs_handshake *state, const char *input, size_t n)
{
        done_input(state, input, n);
        for (size_t i = 0; i < n; i++) {
                if (input[i] != UFS_READY[state->dis_ready_len]) {
                        state->dis_ready_len = input[i] == UFS_READY[0] ? 1 : 0;
                        continue;
                }
                if (++state->dis_ready_len < strlen(UFS_READY))
                        continue;
                state->dis_ready_len = 0;
                ufs_owe_disabled(state);
                if (!state->forward)
                        announce("UFS host ready while the stage is disabled (reason=%s errno=%d); answering %s, cached log forwarding enabled; the stage stays disabled",
                                 state->fail_reason, state->fail_errno, UFS_DISABLED);
                state->forward = 1;
        }
}

static void ufs_input(struct ufs_handshake *state, const char *input, size_t n)
{
        if (state->failed) {
                disabled_input(state, input, n);
                return;
        }
        if (state->input_done) {
                done_input(state, input, n);
                return;
        }
        for (size_t i = 0; i < n; i++) {
                const char *expected = !state->ready ? UFS_READY :
                                       !state->requested ? UFS_PROBE : ROM_START;
                if (state->line_len >= sizeof(state->line) - 1 ||
                    state->line_len >= strlen(expected) ||
                    input[i] != expected[state->line_len]) {
                        ufs_fail(state, "invalid-frame", EPROTO);
                        state->dis_ready_len = 0;       /* no carry over a bad byte */
                        return;
                }
                state->line[state->line_len++] = input[i];
                if (input[i] != '\n')
                        continue;
                state->line_len = 0;
                if (!state->ready) {
                        state->ready = 1;
                        announce("UFS host ready; cached log forwarding enabled");
                } else if (!state->requested) {
                        if (!state->snapshot_sent) {
                                ufs_fail(state, "probe-before-snapshot-sent", EPROTO);
                                return;
                        }
                        state->requested = 1;
                        announce("UFS probe frame accepted; read-only guarded probe will start");
                } else {
                        state->start_requested = 1;
                        state->input_done = 1;
                        announce("ROMRAM start frame accepted; ROM stage starts after UFS probe child exits 0");
                        return; /* further input is ignored */
                }
        }
}

static void ufs_input_poll(struct ufs_handshake *state, int serial)
{
        char input[64];
        ssize_t n;
        if (serial < 0 || state->done_requested)
                return;
        n = read(serial, input, sizeof(input));
        if ((state->failed || state->input_done) && n > 0) {
                ufs_input(state, input, n);     /* DONE (and READY while disabled) only */
                return;
        }
        if (state->failed || state->input_done)
                return; /* read errors after START are not stage failures */
        if (n > 0)
                ufs_input(state, input, n);
        else if (n < 0 && errno != EAGAIN && errno != EINTR)
                ufs_fail(state, "serial-read", errno);
        else if (!n && state->ready)
                ufs_fail(state, "serial-eof-after-ready", EPIPE);
}

/*
 * A serial endpoint was (re)opened. For PID1 it is a new stream: the cached
 * log restarts at 0 and a half-written DISABLED line restarts whole. For the
 * host it is not (Sol R1-S1): after an earlier endpoint it may still hold a
 * partial line, e.g. "CROWN" of a reply cut by a write error. So the tail
 * counts as mid-line and a gap is pending: whatever comes first (the
 * restarted reply, or the restarted log) is preceded by a newline. A host
 * that was told about the disabled stage is told again first.
 */
static void ufs_serial_reopened(struct ufs_handshake *state, size_t *sent, int *tail_nl,
                                int *gap, int earlier_endpoint)
{
        *sent = 0;
        *tail_nl = !earlier_endpoint;
        *gap = earlier_endpoint;
        state->dis_off = state->dis_len = 0;
        if (state->failed && (state->ready || state->forward) && !state->dis_owed)
                state->dis_owed = 1;
}

/*
 * Write owed DISABLED lines and the cached log [*sent, cache_len) to the
 * host, at most 64 writes. *tail_nl: the last byte this endpoint carried was
 * '\n' (1 after open). A DISABLED line starts only at a line boundary; while
 * one is owed, log writes stop at the end of the current record, and when the
 * stream ends mid-line with nothing left to send, the line gets a leading
 * '\n'. *gap: a discontinuity is pending (a reopen after an earlier
 * endpoint, or unsent bytes lost to a cache drop; see history_gap): if the
 * tail is mid-line, the next log bytes get a '\n' first. Only the flag
 * decides this, never the offset: compaction also brings *sent back to 0,
 * mid-record, and that stream must continue byte-exact (Sol R2-S3).
 * *written: bytes written by this call. Returns 0, or the errno of a
 * failed write (the caller closes the endpoint).
 */
static int ufs_forward(struct ufs_handshake *state, int fd,
                       ssize_t (*wr)(int, const void *, size_t),
                       const char *cache, size_t cache_len, size_t *sent, int *tail_nl,
                       int *gap, size_t *written)
{
        *written = 0;
        if (fd < 0 || (!state->ready && !state->forward))
                return 0;
        for (int i = 0; i < 64; i++) {
                const char *buf;
                size_t len;
                enum { W_LOG, W_LINE, W_NEWLINE } kind = W_LOG;
                ssize_t n;
                if (*gap && *tail_nl)
                        *gap = 0;       /* at a line start: the gap is marked */
                if (state->dis_owed && (state->dis_len || *tail_nl || *sent >= cache_len)) {
                        if (!state->dis_len) {
                                int k = snprintf(state->dis_line, sizeof(state->dis_line),
                                                 "%s%s reason=%s errno=%d\n",
                                                 *tail_nl ? "" : "\n", UFS_DISABLED,
                                                 state->fail_reason ? state->fail_reason : "unknown",
                                                 state->fail_errno);
                                if (k < 0 || (size_t)k >= sizeof(state->dis_line))
                                        k = snprintf(state->dis_line, sizeof(state->dis_line),
                                                     "\n%s reason=unknown errno=%d\n",
                                                     UFS_DISABLED, state->fail_errno);
                                state->dis_len = (size_t)k;
                                state->dis_off = 0;
                        }
                        buf = state->dis_line + state->dis_off;
                        len = state->dis_len - state->dis_off;
                        kind = W_LINE;
                } else if (*sent < cache_len && *gap && !*tail_nl) {
                        buf = "\n";
                        len = 1;
                        kind = W_NEWLINE;
                } else if (*sent < cache_len) {
                        buf = cache + *sent;
                        len = cache_len - *sent;
                        if (state->dis_owed) {
                                const char *nl = memchr(buf, '\n', len);
                                if (nl)
                                        len = (size_t)(nl - buf) + 1;
                        }
                } else {
                        break;
                }
                n = wr(fd, buf, len);
                if (n > 0) {
                        *written += (size_t)n;
                        *tail_nl = buf[n - 1] == '\n';
                        if (kind == W_LINE) {
                                state->dis_off += (size_t)n;
                                if (state->dis_off >= state->dis_len) {
                                        state->dis_off = state->dis_len = 0;
                                        state->dis_owed--;
                                }
                        } else if (kind == W_LOG) {
                                *sent += (size_t)n;
                                if (state->snapshot_seen && *sent >= state->snapshot_end)
                                        state->snapshot_sent = 1;
                        }
                        continue;
                }
                if (n < 0 && errno != EAGAIN && errno != EINTR)
                        return errno;
                break;
        }
        return 0;
}

/* ------------------------------------------------- kernel log drain ----- */
struct kmsg_drain {
        int fd;
        char *record;
        size_t record_size;
        ssize_t (*rd)(int, void *, size_t);
        size_t (*keep)(const char *, size_t);   /* append; returns bytes discarded */
        size_t (*cache_len)(void);
        unsigned long long lost;                /* EPIPE: records overwritten unread */
};

enum kmsg_drain_end { KMSG_EMPTY, KMSG_LIMIT, KMSG_STOP, KMSG_NO_READER };

/*
 * Read /dev/kmsg into the cache until EAGAIN, at most max_reads records.
 * The gates are unchanged: before the probe was attempted, a cache drop, an
 * EPIPE (even on the first read: records that were there at open were
 * overwritten before they were read) or a read error disables the stage.
 * snapshot_ok: the first EAGAIN announces the readiness snapshot (main loop
 * only; the early drains before blocking setup steps never do).
 */
static enum kmsg_drain_end kmsg_drain(struct kmsg_drain *d, struct ufs_handshake *ufs,
                                      unsigned int max_reads, int snapshot_ok)
{
        if (d->fd < 0)
                return KMSG_NO_READER;
        for (unsigned int i = 0; i < max_reads; i++) {
                ssize_t n = d->rd(d->fd, d->record, d->record_size);
                if (n > 0) {
                        size_t dropped = d->keep(d->record, (size_t)n);
                        if (dropped && !ufs->attempted)
                                ufs_fail(ufs, "history-drop", ENOBUFS);
                        if (ufs->snapshot_announced && !ufs->snapshot_seen &&
                            memmem(d->record, (size_t)n, UFS_SNAPSHOT, strlen(UFS_SNAPSHOT))) {
                                ufs->snapshot_seen = 1;
                                ufs->snapshot_end = d->cache_len();
                        }
                } else if (n < 0 && errno == EPIPE) {
                        d->lost++;
                        if (!ufs->attempted)
                                ufs_fail(ufs, "kernel-log-loss", EPIPE);
                } else if (n < 0 && errno == EAGAIN) {
                        if (snapshot_ok && !ufs->snapshot_announced) {
                                ufs->snapshot_announced = 1;
                                if (announce(UFS_SNAPSHOT))
                                        ufs_fail(ufs, "snapshot-log-write", EIO);
                        }
                        return KMSG_EMPTY;
                } else if (n < 0 && errno == EINTR) {
                        continue;
                } else {
                        if (!ufs->attempted)
                                ufs_fail(ufs, "kernel-log-read", n < 0 ? errno : EIO);
                        return KMSG_STOP;
                }
        }
        return KMSG_LIMIT;
}
#endif

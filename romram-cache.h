/* SPDX-License-Identifier: GPL-2.0 */
/*
 * crownlte ROM-RAM PID1: the log cache the host is fed from. Kernel records
 * (kmsg_drain() in romram-handshake.h) and the container's forwarded
 * logcat/probe lines ("L;" / "P;") are appended with remember(). Included by
 * init.c and by romram-handshake-test.c (host), so the test runs this code.
 */
#ifndef ROMRAM_CACHE_H
#define ROMRAM_CACHE_H
#include <string.h>
#include <sys/types.h>

static char history[4 * 1024 * 1024];
static size_t history_len;
/* history_sent: bytes of history[] already written to the serial endpoint.
 * history_dropped: bytes remember() discarded to make room (the heartbeat's
 * cache_dropped). remember() keeps both right for every caller: kernel
 * records and the container's forwarded L;/P; lines alike. */
static size_t history_sent;
static unsigned long long history_dropped;
/* history_gap: the stream to the host has a discontinuity that has not been
 * marked yet. Set only by a loss of unsent bytes (here) and by reopening the
 * serial endpoint after an earlier one (ufs_serial_reopened()); cleared by
 * ufs_forward() once the host stream is at a line start (Sol R2-S3). */
static int history_gap;

/* Append; returns the bytes discarded (oldest first) to make room. */
static size_t remember(const char *s, size_t n)
{
        size_t discarded = 0;
        if (n > sizeof(history)) {
                discarded = n - sizeof(history);        /* never sent */
                history_dropped += discarded;
                history_gap = 1;                        /* lost unsent: oversize head */
                s += discarded;
                n = sizeof(history);
        }
        if (history_len + n > sizeof(history)) {
                size_t discard = history_len + n - sizeof(history);
                memmove(history, history + discard, history_len - discard);
                history_len -= discard;
                discarded += discard;
                if (discard > history_sent)
                        history_gap = 1;                /* lost unsent: cache full */
                history_sent = history_sent > discard ? history_sent - discard : 0;
                history_dropped += discard;
        }
        memcpy(history + history_len, s, n);
        history_len += n;
        return discarded;
}

static size_t history_length(void)
{
        return history_len;
}

/* Drop bytes the host already received once there are at least min of them,
 * so the cache only ever discards unsent data and rarely memmoves. Nothing
 * unsent is lost: the stream continues exactly where it was, even in the
 * middle of a record, so this never marks a gap. */
static void history_compact(size_t min)
{
        if (history_sent < min || !history_sent)
                return;
        memmove(history, history + history_sent, history_len - history_sent);
        history_len -= history_sent;
        history_sent = 0;
}

/* Forward text files the container writes into its RAM /dev/crownlte. */
struct forward {
        const char *name;
        char prefix;
        off_t offset;
        size_t partial_len;
        char partial[2048];
        int last_error;
};

static void forward_line(struct forward *f, const char *s, size_t n)
{
        char line[2200];
        if (n > sizeof(line) - 4)
                n = sizeof(line) - 4;
        line[0] = f->prefix;
        line[1] = ';';
        memcpy(line + 2, s, n);
        line[2 + n] = '\n';
        remember(line, n + 3);
}
#endif

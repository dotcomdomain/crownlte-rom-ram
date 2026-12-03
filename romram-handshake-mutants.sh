#!/bin/bash
# Mutation check of romram-handshake-test.c: every mutant of
# romram-handshake.h or romram-cache.h below must make the host test fail.
# Run in the directory that holds the files (build.sh step 3a).
# Exit 0 = every mutant caught.
set -euo pipefail
T=$(mktemp -d mut-XXXXXX)
trap 'rm -rf -- "$T"' EXIT
n=0
caught=0
mut() { # name file sed-script
  n=$((n + 1))
  cp romram-handshake.h romram-cache.h romram-handshake-test.c "$T/"
  sed "$3" "$2" > "$T/$2"
  if cmp -s "$2" "$T/$2"; then
    echo "mutant $1: anchor not found"
    exit 1
  fi
  gcc -std=gnu11 -O1 -w "$T/romram-handshake-test.c" -o "$T/t"
  if timeout 60 "$T/t" > "$T/log" 2>&1; then
    echo "mutant $1: SURVIVED"
  else
    echo "mutant $1: caught"
    caught=$((caught + 1))
  fi
}
H=romram-handshake.h
C=romram-cache.h
mut epipe-ignored $H 's/ufs_fail(ufs, "kernel-log-loss", EPIPE);/(void)0;/'
mut epipe-first-read-forgiven $H 's/d->lost++;/if (++d->lost == 1) continue;/'
mut drain-stops-at-epipe $H 's/d->lost++;/d->lost++; return KMSG_STOP;/'
mut eintr-stops $H '/errno == EINTR) {/{n;s/continue;/return KMSG_STOP;/}'
mut history-drop-ignored $H 's/if (dropped && !ufs->attempted)/if (0)/'
mut read-error-ignored $H 's/ufs_fail(ufs, "kernel-log-read", n < 0 ? errno : EIO);/(void)0;/'
mut snapshot-in-early-drain $H 's/if (snapshot_ok && !ufs->snapshot_announced)/if (!ufs->snapshot_announced)/'
mut disabled-frames-parsed $H '/^static void ufs_input(/,/^}/s/if (state->failed) {/if (0) {/'
mut no-ready-carry $H 's/state->dis_ready_len = state->line_len;/state->dis_ready_len = 0;/'
mut carry-over-bad-byte $H '/no carry over a bad byte/s/state->dis_ready_len = 0;/(void)0;/'
mut owe-uncapped $H 's/if (state->dis_owed < 2)/if (1)/'
mut fail-after-ready-silent $H '/the host is listening now/s/ufs_owe_disabled(state);/(void)0;/'
mut forward-unasked $H 's/(!state->ready && !state->forward)/(0)/'
mut no-record-boundary $H 's/if (nl)/if (0)/'
mut no-leading-newline $H 's/\*tail_nl ? "" : "\\n"/""/'
mut reopen-keeps-half-line $H '/^static void ufs_serial_reopened/,/^}/s/state->dis_off = state->dis_len = 0;/(void)0;/'
mut reopen-not-told $H 's/state->dis_owed = 1;/(void)0;/'
mut snapshot-sent-never $H 's/state->snapshot_sent = 1;/(void)0;/'
# Sol R1-S1: a reopen must not assume the host is at a line start.
mut reopen-tail-assumed-clean $H 's/\*tail_nl = !earlier_endpoint;/*tail_nl = 1;/'
mut no-newline-before-restart $H 's/\*sent < cache_len && \*gap && !\*tail_nl/0/'
mut reopen-keeps-sent $H '/^static void ufs_serial_reopened/,/^}/s/\*sent = 0;/(void)0;/'
# Sol R2-S3: only an explicit gap (reopen after an earlier endpoint, loss of
# unsent bytes) gets the newline; compaction continues byte-exact.
mut sent-zero-heuristic $H 's/\*sent < cache_len && \*gap && !\*tail_nl/*sent < cache_len \&\& *sent == 0 \&\& !*tail_nl/'
mut gap-never-cleared $H '/at a line start: the gap is marked/s/\*gap = 0;/(void)0;/'
mut reopen-no-gap $H 's/\*gap = earlier_endpoint;/*gap = 0;/'
mut unsent-loss-no-gap $C '/lost unsent: cache full/s/history_gap = 1;/(void)0;/'
mut oversize-loss-no-gap $C '/lost unsent: oversize head/s/history_gap = 1;/(void)0;/'
mut sent-loss-is-gap $C 's/if (discard > history_sent)/if (discard)/'
mut compaction-marks-gap $C '/^static void history_compact/,/^}/s/history_sent = 0;/history_sent = 0; history_gap = 1;/'
mut compaction-ignores-threshold $C 's/if (history_sent < min || !history_sent)/if (!history_sent)/'
# Sol R1-S2: revert 35619be (remember() adjusts history_sent and
# history_dropped for every caller), whole and in parts.
mut revert-35619be $C '/history_sent = history_sent > discard ? history_sent - discard : 0;/d; /history_dropped += discard;/d'
mut drop-keeps-sent $C '/history_sent = history_sent > discard ? history_sent - discard : 0;/d'
mut drop-not-counted $C '/history_dropped += discard;/d'
mut oversize-head-not-counted $C 's/history_dropped += discarded;/(void)0;/'
echo "mutants: $caught caught of $n"
test "$caught" = "$n"

#!/bin/bash
# Mutation check of romram-handshake-test.c: every mutant of
# romram-handshake.h below must make the host test fail. Run in the directory
# that holds both files (build.sh step 3). Exit 0 = every mutant caught.
set -euo pipefail
T=$(mktemp -d mut-XXXXXX)
trap 'rm -rf -- "$T"' EXIT
n=0
caught=0
mut() { # name sed-script
  n=$((n + 1))
  sed "$2" romram-handshake.h > "$T/romram-handshake.h"
  if cmp -s romram-handshake.h "$T/romram-handshake.h"; then
    echo "mutant $1: anchor not found"
    exit 1
  fi
  cp romram-handshake-test.c "$T/"
  gcc -std=gnu11 -O1 -w "$T/romram-handshake-test.c" -o "$T/t"
  if timeout 30 "$T/t" > "$T/log" 2>&1; then
    echo "mutant $1: SURVIVED"
  else
    echo "mutant $1: caught"
    caught=$((caught + 1))
  fi
}
mut epipe-ignored 's/ufs_fail(ufs, "kernel-log-loss", EPIPE);/(void)0;/'
mut epipe-first-read-forgiven 's/d->lost++;/if (++d->lost == 1) continue;/'
mut drain-stops-at-epipe 's/d->lost++;/d->lost++; return KMSG_STOP;/'
mut eintr-stops '/errno == EINTR) {/{n;s/continue;/return KMSG_STOP;/}'
mut history-drop-ignored 's/if (dropped && !ufs->attempted)/if (0)/'
mut read-error-ignored 's/ufs_fail(ufs, "kernel-log-read", n < 0 ? errno : EIO);/(void)0;/'
mut snapshot-in-early-drain 's/if (snapshot_ok && !ufs->snapshot_announced)/if (!ufs->snapshot_announced)/'
mut disabled-frames-parsed '/^static void ufs_input(/,/^}/s/if (state->failed) {/if (0) {/'
mut no-ready-carry 's/state->dis_ready_len = state->line_len;/state->dis_ready_len = 0;/'
mut carry-over-bad-byte '/no carry over a bad byte/s/state->dis_ready_len = 0;/(void)0;/'
mut owe-uncapped 's/if (state->dis_owed < 2)/if (1)/'
mut fail-after-ready-silent '/the host is listening now/s/ufs_owe_disabled(state);/(void)0;/'
mut forward-unasked 's/(!state->ready && !state->forward)/(0)/'
mut no-record-boundary 's/if (nl)/if (0)/'
mut no-leading-newline 's/\*tail_nl ? "" : "\\n"/""/'
mut reopen-keeps-half-line '/^static void ufs_serial_reopened/,/^}/s/state->dis_off = state->dis_len = 0;/(void)0;/'
mut reopen-not-told 's/state->dis_owed = 1;/(void)0;/'
mut snapshot-sent-never 's/state->snapshot_sent = 1;/(void)0;/'
echo "mutants: $caught caught of $n"
test "$caught" = "$n"

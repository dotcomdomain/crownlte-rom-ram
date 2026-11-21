#!/bin/bash
# modem-m1-make-record.sh <nv-sha256> <nv-size> <out-file>: writes the 4 KiB CROWNLTE-NVREF-1 record
# exactly as modem-m1-run.sh embeds it (its make_record function, taken from that file), for tests
# and inspection. (R18 S108) It touches no phone and says nothing about RECOVERY; it is not an
# option of the operational tool any more.
set -u
W=${MODEM_M1_RUN:-$(cd "$(dirname "$0")" && pwd)/modem-m1-run.sh}
[ $# = 3 ] || { echo "usage: modem-m1-make-record.sh <nv-sha256> <nv-size> <out-file>" >&2; exit 2; }
f=$(sed -n '/^make_record() {/,/^}/p' "$W")
[ -n "$f" ] || { echo "no make_record in $W" >&2; exit 2; }
eval "$f"
make_record "$1" "$2" "$3"

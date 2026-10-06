#!/usr/bin/env bash
#
# report.sh <path-prefix> <path-to-log-file>
#
# Prints how many requests each client address made to paths starting with
# <path-prefix>. Output: one line per address, "<address>: <count>", sorted
# by count descending; ties broken by address in plain ascending order.
# Only addresses with at least one match are printed. Blank lines and lines
# that don't match the access-log format are ignored.

set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "Usage: $0 <path-prefix> <path-to-log-file>" >&2
  exit 1
fi

prefix="$1"
logfile="$2"

awk -v prefix="$prefix" '
{
  # Log line format:
  #   <addr> - - [ts] "<METHOD> <path> <proto>" <status> <bytes> "<ref>" "<ua>"
  # Splitting on the double-quote character, field p[2] is the request line.
  n = split($0, p, "\"")
  if (n < 2) next                 # no quoted request -> not our format, skip

  split(p[1], h, " ")             # the client address is the first token
  addr = h[1]
  if (addr == "") next

  nr = split(p[2], r, " ")        # request = "METHOD PATH PROTOCOL"
  if (nr < 3) next                # malformed request -> skip
  path = r[2]                     # the path is the second token

  if (index(path, prefix) == 1)   # case-sensitive "starts with" test
    count[addr]++
}
END {
  for (a in count) print count[a] "\t" a
}
' "$logfile" \
| LC_ALL=C sort -k1,1nr -k2,2 \
| awk -F'\t' '{ print $2 ": " $1 }'

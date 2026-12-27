#!/usr/bin/env bash
# Runs every suite with the given bash (default: the one running this). Exit 1 if any suite fails.
#   bash tests/run.sh            /bin/bash tests/run.sh
B=${BASH:-bash}; rc=0
for s in "$(dirname "$0")"/*.test.sh; do
  echo "== $(basename "$s")"
  "$B" "$s" || rc=1
done
exit $rc

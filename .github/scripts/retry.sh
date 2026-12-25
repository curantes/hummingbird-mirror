#!/usr/bin/env bash
# Runs a command up to 3 times, waiting 15 and then 30 seconds in between.
#
# For steps that read from a registry or download something: a full mirror
# run has over a hundred jobs, so a single dropped connection would fail it.
# A command that keeps failing still fails the step, so wrapping a
# verification delays a rejection but never turns it into a pass.
#
# The command's stdout is passed through and the warnings go to stderr, so
# the output can be captured. Capture it only from commands that print
# nothing before they fail: the output of failed attempts isn't removed.
#
# RETRY_DELAY overrides the 15 seconds (for the tests).
#
# Exit codes: that of the last attempt, 2 without a command.
set -uo pipefail

if [ $# -eq 0 ]; then
  echo "Usage: retry.sh <command> [arguments...]" >&2
  exit 2
fi

ATTEMPTS=3
DELAY="${RETRY_DELAY:-15}"
for ((attempt = 1; ; attempt++)); do
  "$@" && exit 0
  code=$?
  if [ "$attempt" -ge "$ATTEMPTS" ]; then
    echo "$1 failed after $ATTEMPTS attempts" >&2
    exit "$code"
  fi
  echo "::warning::$1 failed (attempt $attempt); retrying" >&2
  sleep $((attempt * DELAY))
done

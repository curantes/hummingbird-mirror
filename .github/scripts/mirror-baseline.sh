#!/usr/bin/env bash
# Prints the digest a mirror stream tag points at, or nothing when the tag
# doesn't exist. Without a baseline an entry counts as a new stream, which
# skips the rollback guard, so a tag that can't be read must not look like a
# missing one. The repository has to exist: GHCR denies access to one that
# doesn't, as it does when a login fails.
#
# A tag is missing only if the registry answers 404 and the tag list, which
# has to be readable, doesn't have it. Anything else is retried.
#
# RETRY_DELAY overrides the 5 seconds between attempts (for the tests).
#
# Exit codes: 0 digest or nothing printed, 1 the tag can't be read, 2 usage
# error.
set -uo pipefail

if [ $# -ne 2 ]; then
  echo "Usage: mirror-baseline.sh <repository> <tag>" >&2
  exit 2
fi
REPO="$1"
TAG="$2"
ATTEMPTS=3
DELAY="${RETRY_DELAY:-5}"

ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT

# Succeeds when the tag was read, DIGEST being empty if it is missing.
lookup() {
  local tags
  if DIGEST="$(regctl image digest "$REPO:$TAG" 2> "$ERR")"; then
    [[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]]
    return
  fi
  DIGEST=""
  grep -qF '[http 404]' "$ERR" && tags="$(regctl tag ls "$REPO" 2>> "$ERR")" \
    && ! grep -qxF -- "$TAG" <<< "$tags"
}

for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
  if [ "$attempt" -gt 1 ]; then sleep "$DELAY"; fi
  if lookup; then
    if [ -n "$DIGEST" ]; then echo "$DIGEST"; fi
    exit 0
  fi
done

cat "$ERR" >&2
echo "Can't read $REPO:$TAG" >&2
exit 1

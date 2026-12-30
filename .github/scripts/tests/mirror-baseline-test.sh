#!/usr/bin/env bash
# Tests for mirror-baseline.sh with a stub regctl.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../mirror-baseline.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stub answers the nth digest request with the nth word of $ANSWERS (the
# last one repeats) and lists $TAGS, or fails to when $TAGS is "error".
mkdir "$WORK/bin"
cat > "$WORK/bin/regctl" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = "tag ls" ]; then
  if [ "$TAGS" = "error" ]; then echo "failed to list tags" >&2; exit 1; fi
  printf '%s\n' $TAGS
  exit 0
fi
echo x >> "$CALLS"
read -ra answers <<< "$ANSWERS"
n="$(wc -l < "$CALLS")"
if [ "$n" -gt "${#answers[@]}" ]; then n="${#answers[@]}"; fi
case "${answers[n - 1]}" in
  404) echo "request failed: not found [http 404]: " >&2; exit 1 ;;
  denied) echo "failed to request manifest head: unauthorized" >&2; exit 1 ;;
  500) echo "request failed: Internal Server Error [http 500]" >&2; exit 1 ;;
  *) echo "${answers[n - 1]}" ;;
esac
STUB
chmod +x "$WORK/bin/regctl"
export PATH="$WORK/bin:$PATH" CALLS="$WORK/calls" RETRY_DELAY=0
DIGEST="sha256:$(printf 'a%.0s' {1..64})"

FAILED=0
CASES=0
# run <description> <answers> <tags> <expected exit code> <expected stdout>
run() {
  local desc="$1" want="$4" stdout="$5" got
  export ANSWERS="$2" TAGS="$3"
  CASES=$((CASES + 1))
  : > "$CALLS"
  "$SCRIPT" example.test/img 1.27 > "$WORK/out" 2> "$WORK/err"
  got=$?
  if [ "$got" -eq "$want" ] && [ "$(cat "$WORK/out")" = "$stdout" ]; then
    echo "ok   - $desc"
  else
    echo "FAIL - $desc: exit code $got, expected $want"
    sed 's/^/       /' "$WORK/out" "$WORK/err"
    FAILED=$((FAILED + 1))
  fi
}

run "prints the digest of an existing tag" "$DIGEST" "1.27" 0 "$DIGEST"
run "a missing tag gives no digest" "404" "1.26 1.27-builder" 0 ""
run "a listed tag that answers 404 is unreadable" "404" "1.26 1.27" 1 ""
run "a 404 without a readable tag list is unreadable" "404" "error" 1 ""
run "a server error is not a missing tag" "500" "1.26" 1 ""
run "a transient error is retried" "500 $DIGEST" "1.27" 0 "$DIGEST"
run "denied access is not a missing tag" "denied" "error" 1 ""
run "output that is no digest is unreadable" "garbage" "1.27" 1 ""

echo
if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED check(s) failed in $CASES cases"
  exit 1
fi
echo "All $CASES cases passed"

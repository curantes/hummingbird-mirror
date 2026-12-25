#!/usr/bin/env bash
# Tests for retry.sh with a stub that fails a given number of times.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../retry.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stub logs its arguments, exits 7 for the first $FAILURES calls and
# prints a payload after that.
cat > "$WORK/stub" <<'STUB'
#!/usr/bin/env bash
printf '[%s]' "$@" >> "$CALLS"
echo >> "$CALLS"
if [ "$(wc -l < "$CALLS")" -le "$FAILURES" ]; then
  echo "connection reset" >&2
  exit 7
fi
echo "payload"
STUB
chmod +x "$WORK/stub"
export CALLS="$WORK/calls" RETRY_DELAY=0

FAILED=0
CASES=0
# run <description> <failures> <expected exit code> <expected calls> <expected stdout>
run() {
  local desc="$1" want="$3" calls="$4" stdout="$5" got ran
  export FAILURES="$2"
  CASES=$((CASES + 1))
  : > "$CALLS"
  "$SCRIPT" "$WORK/stub" "two words" --flag > "$WORK/out" 2> "$WORK/err"
  got=$?
  ran="$(grep -cxF '[two words][--flag]' "$CALLS")"
  if [ "$got" -eq "$want" ] && [ "$ran" -eq "$calls" ] && [ "$(cat "$WORK/out")" = "$stdout" ]; then
    echo "ok   - $desc"
  else
    echo "FAIL - $desc: exit code $got (expected $want), $ran calls (expected $calls)"
    sed 's/^/       /' "$WORK/out" "$WORK/err"
    FAILED=$((FAILED + 1))
  fi
}

run "a command that succeeds runs once" 0 0 1 payload
run "a transient failure is retried, stdout stays clean" 1 0 2 payload
run "the third attempt can still succeed" 2 0 3 payload
run "a lasting failure keeps its exit code" 9 7 3 ""

CASES=$((CASES + 1))
"$SCRIPT" > /dev/null 2>&1
if [ $? -eq 2 ]; then
  echo "ok   - no command is a usage error"
else
  echo "FAIL - no command is a usage error"
  FAILED=$((FAILED + 1))
fi

echo
if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED of $CASES cases failed"
  exit 1
fi
echo "All $CASES cases passed"

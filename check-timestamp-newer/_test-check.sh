#!/usr/bin/env bash
# Offline test for check-timestamp-newer/check.sh.
#
#   bash check-timestamp-newer/_test-check.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d -t check-timestamp-newer-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fail=0

run() {
  : >"$tmp/out"
  LATEST="$1" SINCE="$2" GITHUB_OUTPUT="$tmp/out" bash "$HERE/check.sh" >"$tmp/log" 2>&1
}

expect_newer() {
  local name="$1" latest="$2" since="$3" expected="$4"
  if run "$latest" "$since" && [[ "$(cat "$tmp/out")" == "newer=$expected" ]]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name: expected newer=$expected, got '$(cat "$tmp/out")'"
    fail=1
  fi
}

expect_error() {
  local name="$1" latest="$2" since="$3"
  if run "$latest" "$since"; then
    echo "FAIL: $name should have failed"
    fail=1
  elif grep -q '^::error::' "$tmp/log"; then
    echo "PASS: $name rejected"
  else
    echo "FAIL: $name failed without ::error::"
    fail=1
  fi
}

expect_newer "later Z time" "2024-01-01T12:00:01Z" "2024-01-01T12:00:00Z" true
expect_newer "equal Z time" "2024-01-01T12:00:00Z" "2024-01-01T12:00:00Z" false
# 12:30+01:00 is 11:30Z: older than 12:00Z although it sorts after it as a string.
expect_newer "+01:00 offset older than Z" "2024-01-01T12:30:00+01:00" "2024-01-01T12:00:00Z" false
# 12:30+01:00 is 11:30Z: newer than 11:00Z.
expect_newer "+01:00 offset newer than Z" "2024-01-01T12:30:00+01:00" "2024-01-01T11:00:00Z" true
# '...00.5Z' sorts before '...00Z' as a string, but is the same second.
expect_newer "fractional seconds, same second" "2024-01-01T12:00:00.5Z" "2024-01-01T12:00:00Z" false
expect_newer "fractional seconds, later second" "2024-01-01T12:00:01.5Z" "2024-01-01T12:00:00Z" true
expect_newer "empty since is fail-open" "2024-01-01T12:00:00Z" "" true
expect_error "unparsable latest" "not-a-date" "2024-01-01T12:00:00Z"
expect_error "unparsable since" "2024-01-01T12:00:00Z" "garbage"

exit "$fail"

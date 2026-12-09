#!/usr/bin/env bash
# Offline test for render-system-stage-summary/validate.sh.
#
#   bash render-system-stage-summary/_test-validate.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0

check() {
  local name="$1" expected="$2" result="$3" version="$4"
  STAGE_RESULT="$result" SUCCESS_VERSION="$version" bash "$HERE/validate.sh" >/dev/null 2>&1
  local rc=$?
  if [[ "$rc" -eq "$expected" ]]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name: expected exit $expected, got $rc"
    fail=1
  fi
}

check "success with version" 0 success "v1.0.0-rc.1"
check "success without version" 1 success ""
check "success with blank version" 1 success "   "
check "failure without version" 0 failure ""
check "skipped without version" 0 skipped ""

exit "$fail"

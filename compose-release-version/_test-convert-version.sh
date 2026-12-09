#!/usr/bin/env bash
# Offline test for compose-release-version/convert-version.sh.
#
#   bash compose-release-version/_test-convert-version.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d -t convert-version-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fail=0

run() {
  : >"$tmp/out"
  PRERELEASE_VERSION="$1" GITHUB_OUTPUT="$tmp/out" bash "$HERE/convert-version.sh" >"$tmp/log" 2>&1
}

expect_version() {
  local input="$1" expected="$2"
  if run "$input" && [[ "$(cat "$tmp/out")" == "version=$expected" ]]; then
    echo "PASS: $input -> $expected"
  else
    echo "FAIL: $input -> expected $expected, got '$(cat "$tmp/out")'"
    fail=1
  fi
}

expect_failure() {
  local input="$1"
  if run "$input"; then
    echo "FAIL: '$input' should have failed"
    fail=1
  else
    echo "PASS: '$input' rejected"
  fi
}

expect_version "v1.0.4-rc.1" "v1.0.4"
expect_version "v2.1.0-alpha.3" "v2.1.0"
expect_version "3.2.1-beta.2" "3.2.1"
expect_version "v4.0.0-preview.2" "v4.0.0"
expect_version "v1.0.0-nightly.42" "v1.0.0"
expect_version "v1.0.0" "v1.0.0"

expect_failure ""
expect_failure "-rc.1"

exit "$fail"

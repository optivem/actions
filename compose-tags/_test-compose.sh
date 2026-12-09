#!/usr/bin/env bash
# Offline test for compose-tags/compose.sh.
#
#   bash compose-tags/_test-compose.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d -t compose-tags-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fail=0

run() {
  : >"$tmp/out"
  VERSIONS="$1" TEMPLATE="$2" GITHUB_OUTPUT="$tmp/out" bash "$HERE/compose.sh" >"$tmp/log" 2>&1
}

expect_tags() {
  local name="$1" versions="$2" template="$3" expected="$4"
  if run "$versions" "$template" && [[ "$(cat "$tmp/out")" == "tags=$expected" ]]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name: expected $expected, got '$(cat "$tmp/out")'"
    fail=1
  fi
}

expect_failure() {
  local name="$1" versions="$2" template="$3"
  if run "$versions" "$template"; then
    echo "FAIL: $name should have failed"
    fail=1
  else
    echo "PASS: $name rejected"
  fi
}

expect_tags "default-style template" '[{"key":"api","version":"1.2.3"}]' 'v{version}' '[{"key":"api","tag":"v1.2.3"}]'
expect_tags "keys preserved, several entries" '[{"key":"a","version":"1.0.0"},{"key":"b","version":"2.1.3"}]' '{version}-qa-passed' '[{"key":"a","tag":"1.0.0-qa-passed"},{"key":"b","tag":"2.1.3-qa-passed"}]'
expect_tags "empty list" '[]' 'v{version}' '[]'

expect_failure "versions not an array" '{"key":"a","version":"1"}' 'v{version}'
expect_failure "template without placeholder" '[{"key":"a","version":"1"}]' 'latest'
expect_failure "entry without version" '[{"key":"a"}]' 'v{version}'
expect_failure "entry without key" '[{"version":"1"}]' 'v{version}'

exit "$fail"

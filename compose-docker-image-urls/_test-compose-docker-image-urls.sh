#!/usr/bin/env bash
# Offline test for compose-docker-image-urls/compose-docker-image-urls.sh.
# Covers newline and JSON-array input, the always-array JSON output (empty
# lines dropped, a single item still an array) and the input validation.
#
#   bash compose-docker-image-urls/_test-compose-docker-image-urls.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d -t compose-urls-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

fail=0

run() {
  : >"$tmp/out"
  TAG="$1" BASE_IMAGE_URLS="$2" GITHUB_OUTPUT="$tmp/out" bash "$HERE/compose-docker-image-urls.sh" >"$tmp/log" 2>&1
}

expect_urls() {
  local name="$1" tag="$2" input="$3" expected="$4"
  if run "$tag" "$input" && [[ "$(grep '^image-urls=' "$tmp/out")" == "image-urls=$expected" ]]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name: expected $expected, got '$(cat "$tmp/out")'"
    fail=1
  fi
}

expect_failure() {
  local name="$1" tag="$2" input="$3"
  if run "$tag" "$input"; then
    echo "FAIL: $name should have failed"
    fail=1
  else
    echo "PASS: $name rejected"
  fi
}

expect_urls "newline format, multiple" "v1.0.0" $'nginx\nredis\npostgres' '["nginx:v1.0.0","redis:v1.0.0","postgres:v1.0.0"]'
expect_urls "newline format, blank lines and spaces" "v1" $'  nginx  \n\nredis\n' '["nginx:v1","redis:v1"]'
expect_urls "JSON array, multiple" "v1.0.0" '["nginx", "redis"]' '["nginx:v1.0.0","redis:v1.0.0"]'
expect_urls "JSON array, single item stays an array" "v1.0.0" '["nginx"]' '["nginx:v1.0.0"]'
expect_urls "single newline item stays an array" "v1.0.0" 'ghcr.io/o/app' '["ghcr.io/o/app:v1.0.0"]'

expect_failure "empty tag" " " "nginx"
expect_failure "empty base-image-urls" "v1" "   "
expect_failure "empty JSON array" "v1" "[]"

exit "$fail"

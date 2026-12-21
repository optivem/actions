#!/usr/bin/env bash
# Offline test for check-commit-status-exists/check.sh (gh is stubbed).
#
#   bash check-commit-status-exists/_test-check.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d -t check-commit-status-test.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

# Stub gh: prints the two pages from $PAGE1 / $PAGE2, as --paginate does.
cat >"$tmp/bin/gh" <<'S'
#!/usr/bin/env bash
echo "$PAGE1"
echo "$PAGE2"
S
chmod +x "$tmp/bin/gh"

fail=0

run() {
  : >"$tmp/out"
  PATH="$tmp/bin:$PATH" GITHUB_ACTION_PATH="$HERE" GITHUB_OUTPUT="$tmp/out" \
    REPOSITORY=o/r HEAD_SHA=abc COMMIT_SHA=sha1 STATUS_CONTEXT=ctx \
    PAGE1="$1" PAGE2="$2" bash "$HERE/check.sh" >"$tmp/log" 2>&1
}

check() {
  local name="$1" expected="$2"
  if [[ "$(cat "$tmp/out")" == "$expected" ]]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name: expected '$expected', got '$(cat "$tmp/out")'"
    fail=1
  fi
}

other='[{"context":"x","description":"sha1","state":"success","created_at":"2020-01-01T00:00:00Z"}]'
match='[{"context":"ctx","description":"sha1","state":"success","created_at":"2024-05-06T07:08:09Z"}]'

run "$other" "$match"
check "match on second page" $'exists=true\ncreated-at=2024-05-06T07:08:09Z'

run "$match" "$other"
check "match on first page" $'exists=true\ncreated-at=2024-05-06T07:08:09Z'

run "$other" "[]"
check "no match" $'exists=false\ncreated-at='

exit "$fail"

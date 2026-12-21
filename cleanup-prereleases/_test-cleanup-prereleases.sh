#!/usr/bin/env bash
# Local test harness for cleanup-prereleases.sh.
#
# Builds a throwaway git repo with a scripted tag set, shadows the GitHub CLI
# with a stub on PATH (empty release list), runs the cleanup in DRY_RUN mode
# and asserts which tags it would delete. Run by CI (test-actions.yml); run it locally with:
#
#   bash cleanup-prereleases/_test-cleanup-prereleases.sh
#
# Regression covered: pipelines with different prefixes share version numbers
# (e.g. multitier-typescript-v1.0.226 and meta-v1.0.226-rc.N). A release of
# one prefix must clear only that prefix's RCs, never another pipeline's.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/cleanup-prereleases.sh"

work=$(mktemp -d -t cleanup-prereleases-test.XXXXXX)
trap 'rm -rf "$work"' EXIT

# ── Stub CLI: an empty release list, anything else fails loudly ─────
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == "api" && "$2" == repos/*/releases ]]; then
  if [[ -n "${STUB_FAIL_RELEASES:-}" ]]; then
    echo "gh: Bad credentials (HTTP 401)" >&2
    exit 1
  fi
  echo '[]'
  exit 0
fi
echo "stub: unexpected call: $*" >&2
exit 1
STUB
chmod +x "$work/bin/gh"

# ── Fixture repo ─────────────────────────────────────────────────────
repo="$work/repo"
git init -q "$repo"
git -C "$repo" config user.email test@example.invalid
git -C "$repo" config user.name test

old_date="2020-01-01T00:00:00Z"   # well past the retention window
GIT_AUTHOR_DATE="$old_date" GIT_COMMITTER_DATE="$old_date" \
  git -C "$repo" commit -q --allow-empty -m old

tag() { git -C "$repo" tag "$1"; }

# multitier-typescript released 1.0.226: its RC + status tag must go.
tag multitier-typescript-v1.0.226
tag multitier-typescript-v1.0.226-rc.5
tag multitier-typescript-v1.0.226-rc.5-qa-approved
# meta shares version 1.0.226 but is NOT released: the latest RC must stay
# (it is being promoted), only the older superseded RC may go.
tag meta-v1.0.226-rc.1549
tag meta-v1.0.226-rc.1550
# Unprefixed pipeline, also at 1.0.226, unreleased with a single RC: stays.
tag v1.0.226-rc.1
# Unprefixed release at another version: its RC must go.
tag v1.0.100
tag v1.0.100-rc.2

# ── Run ──────────────────────────────────────────────────────────────
out="$work/out.log"
if ! (cd "$repo" && PATH="$work/bin:$PATH" REPOSITORY=acme/shop DRY_RUN=true \
      DELETE_DELAY_SECONDS=0 RATE_LIMIT_THRESHOLD=0 RETRY_DISABLE=1 \
      bash "$SCRIPT") >"$out" 2>&1; then
  cat "$out"
  echo "FAIL: cleanup-prereleases.sh exited non-zero"
  exit 1
fi

fail=0
expect_deleted() {
  if grep -qxF "  [DRY RUN] Would delete git tag: $1" "$out"; then
    echo "ok   deleted:  $1"
  else
    echo "FAIL expected deletion of $1"
    fail=1
  fi
}
expect_kept() {
  if grep -qxF "  [DRY RUN] Would delete git tag: $1" "$out"; then
    echo "FAIL expected $1 to be kept"
    fail=1
  else
    echo "ok   kept:     $1"
  fi
}

expect_deleted multitier-typescript-v1.0.226-rc.5
expect_deleted multitier-typescript-v1.0.226-rc.5-qa-approved
expect_deleted meta-v1.0.226-rc.1549
expect_deleted v1.0.100-rc.2
expect_kept    meta-v1.0.226-rc.1550
expect_kept    v1.0.226-rc.1
expect_kept    multitier-typescript-v1.0.226
expect_kept    v1.0.100

# A failed releases fetch ends red before anything is deleted (real run, not dry).
out_fail="$work/out-fail.log"
if (cd "$repo" && PATH="$work/bin:$PATH" STUB_FAIL_RELEASES=1 REPOSITORY=acme/shop \
      DELETE_DELAY_SECONDS=0 RATE_LIMIT_THRESHOLD=0 RETRY_DISABLE=1 \
      bash "$SCRIPT") >"$out_fail" 2>&1; then
  echo "FAIL: a failed releases fetch must exit non-zero"
  fail=1
else
  echo "ok   failed releases fetch exits non-zero"
fi
if grep -q '^::error::.*acme/shop' "$out_fail" && ! grep -q 'Deleted git tag' "$out_fail"; then
  echo "ok   failed releases fetch reports ::error:: and deletes nothing"
else
  echo "FAIL expected ::error:: naming acme/shop and no deletes"
  fail=1
fi
# (a repo with no releases is the main run above: stub returns '[]', exit 0)

# ── Real run: deleted-count counts each tag once, only when removed ──
# Remote = bare repo. `gh release delete --cleanup-tag` is stubbed to drop the
# tag from the remote, as the real command does.
rt="$work/rt"
mkdir -p "$rt/bin"
cat >"$rt/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == "api" && "$2" == repos/*/releases ]]; then
  cat "$STUB_RELEASES"
  exit 0
fi
if [[ "$1 $2" == "release delete" ]]; then
  if [[ " ${STUB_FAIL_DELETE:-} " == *" $3 "* ]]; then
    echo "gh: HTTP 403" >&2
    exit 1
  fi
  git --git-dir="$STUB_REMOTE" tag -d "$3" >/dev/null
  exit 0
fi
echo "stub: unexpected call: $*" >&2
exit 1
STUB
chmod +x "$rt/bin/gh"
git init -q --bare "$rt/remote.git"
git init -q "$rt/repo"
git -C "$rt/repo" config user.email test@example.invalid
git -C "$rt/repo" config user.name test
git -C "$rt/repo" remote add origin "$rt/remote.git"
GIT_AUTHOR_DATE="$old_date" GIT_COMMITTER_DATE="$old_date" \
  git -C "$rt/repo" commit -q --allow-empty -m old
for t in v2.0.0 v2.0.0-rc.1 v2.0.0-rc.2 v2.0.0-rc.3; do git -C "$rt/repo" tag "$t"; done
git -C "$rt/repo" push -q origin --tags
# The remote refuses to delete rc.3 (a push that fails, e.g. missing rights).
cat >"$rt/remote.git/hooks/update" <<'HOOK'
#!/usr/bin/env bash
[[ "$1" == "refs/tags/v2.0.0-rc.3" ]] && { echo "delete refused" >&2; exit 1; }
exit 0
HOOK
chmod +x "$rt/remote.git/hooks/update"
cat >"$rt/releases.json" <<'JSON'
[{"tag_name":"v2.0.0-rc.1","id":1,"created_at":"2020-01-01T00:00:00Z","prerelease":true,"draft":false}]
JSON

run_real() {   # run_real <out-file> <output-file> [failing release tags]
  (cd "$rt/repo" && PATH="$rt/bin:$PATH" STUB_RELEASES="$rt/releases.json" \
     STUB_REMOTE="$rt/remote.git" STUB_FAIL_DELETE="${3:-}" GITHUB_OUTPUT="$2" \
     REPOSITORY=acme/shop DELETE_DELAY_SECONDS=0 RATE_LIMIT_THRESHOLD=0 \
     RETRY_DISABLE=1 bash "$SCRIPT") >"$1" 2>&1
}
check() {   # check <description> <command...>
  local desc="$1"; shift
  if "$@"; then echo "ok   $desc"; else echo "FAIL $desc"; fail=1; fi
}

# Second fixture for the failing-delete run (same state, own remote).
rt_ok="$rt"
rt_fail="$work/rt-fail"
cp -r "$rt" "$rt_fail"
git -C "$rt_fail/repo" remote set-url origin "$rt_fail/remote.git"

out_real="$rt/out.log"
: >"$rt/gh-output"
if ! run_real "$out_real" "$rt/gh-output"; then
  cat "$out_real"; echo "FAIL: real run exited non-zero"; exit 1
fi
check "release delete counted once (rc.1)" grep -qxF "  Deleted GitHub release: v2.0.0-rc.1" "$out_real"
check "rc.1 is not reported as a git tag delete" bash -c '! grep -qF "Deleted git tag: v2.0.0-rc.1" "$1"' _ "$out_real"
check "rc.1 raises no warning for the already-removed tag" bash -c '! grep -qF "Could not delete remote tag v2.0.0-rc.1" "$1"' _ "$out_real"
check "rc.2 deleted from the remote" grep -qxF "  Deleted git tag: v2.0.0-rc.2" "$out_real"
check "failed remote delete (rc.3) is not reported as deleted" bash -c '! grep -qF "Deleted git tag: v2.0.0-rc.3" "$1"' _ "$out_real"
check "failed remote delete (rc.3) warns" grep -qF "Warning: Could not delete remote tag v2.0.0-rc.3" "$out_real"
check "deleted-count is 2 (rc.1 once, rc.2 once)" grep -qxF "deleted-count=2" "$rt/gh-output"

# Any failed delete: the run finishes, then ends red naming the item.
rt="$rt_fail"
out_bad="$rt/out.log"
: >"$rt/gh-output"
if run_real "$out_bad" "$rt/gh-output" "v2.0.0-rc.1"; then
  echo "FAIL: a failed release delete must exit non-zero"; fail=1
else
  echo "ok   failed release delete exits non-zero"
fi
check "failure ::error:: names the failed release" grep -q '^::error::.*release v2.0.0-rc.1' "$out_bad"
check "rest of the run still finished (rc.2 deleted)" grep -qxF "  Deleted git tag: v2.0.0-rc.2" "$out_bad"
rt="$rt_ok"

if (( fail )); then
  echo "--- script output ---"
  cat "$out"
  exit 1
fi
echo "All assertions passed."

#!/usr/bin/env bash
# Local test harness for cleanup-deployments.sh.
#
# Builds a throwaway git repo with a scripted tag set, shadows the GitHub CLI
# with a stub on PATH (deployments read from a fixture file), runs the cleanup
# in DRY_RUN mode and asserts which deployments it would delete.
#
#   bash cleanup-deployments/_test-cleanup-deployments.sh
#
# Regression covered: pipelines with different prefixes share version numbers
# (e.g. meta-v1.0.226 and monolith-java-v1.0.226-rc.N). A release of one
# prefix must clear only that prefix's RC deployments.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/cleanup-deployments.sh"

work=$(mktemp -d -t cleanup-deployments-test.XXXXXX)
trap 'rm -rf "$work"' EXIT

# ── Stub CLI: deployments from $work/deployments.json, anything else fails ──
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == "api" && "$2" == /repos/*/deployments ]]; then
  if [[ -n "${STUB_FAIL:-}" ]]; then
    echo "gh: Bad credentials (HTTP 401)" >&2
    exit 1
  fi
  cat "$STUB_DEPLOYMENTS"
  exit 0
fi
echo "stub: unexpected call: $*" >&2
exit 1
STUB
chmod +x "$work/bin/gh"

# ── Fixture repo: one commit per tag, so each tag has its own SHA ───
repo="$work/repo"
git init -q "$repo"
git -C "$repo" config user.email test@example.invalid
git -C "$repo" config user.name test

declare -A sha_of
mk() {
  git -C "$repo" commit -q --allow-empty -m "$1"
  git -C "$repo" tag "$1"
  sha_of[$1]=$(git -C "$repo" rev-parse HEAD)
}

mk meta-v1.0.226-rc.1
mk meta-v1.0.226
mk monolith-java-v1.0.226-rc.2
mk v1.0.100-rc.1
mk v1.0.100

dep_id=0
deployments=()
dep() {   # dep <tag> -> deployment id N on the tag's SHA, env "qa"
  dep_id=$((dep_id + 1))
  ids[$1]=$dep_id
  deployments+=("{\"id\":$dep_id,\"environment\":\"qa\",\"sha\":\"${sha_of[$1]}\",\"created_at\":\"2024-01-0${dep_id}T00:00:00Z\"}")
}
declare -A ids
dep meta-v1.0.226-rc.1
dep monolith-java-v1.0.226-rc.2
dep v1.0.100-rc.1

run() {   # run <out-file>; prints nothing, returns the script's exit code
  (cd "$repo" && PATH="$work/bin:$PATH" STUB_DEPLOYMENTS="$work/deployments.json" \
     REPOSITORY=acme/shop DRY_RUN=true KEEP_COUNT=10 \
     DELETE_DELAY_SECONDS=0 RATE_LIMIT_THRESHOLD=0 RETRY_DISABLE=1 \
     bash "$SCRIPT") >"$1" 2>&1
}

fail=0
would_delete() { grep -qE "^  \[DRY RUN\] Would delete deployment ${ids[$1]} " "$2"; }
expect_deleted() {
  if would_delete "$1" "$out"; then echo "ok   deleted:  $1"; else echo "FAIL expected deletion of $1"; fail=1; fi
}
expect_kept() {
  if would_delete "$1" "$out"; then echo "FAIL expected $1 to be kept"; fail=1; else echo "ok   kept:     $1"; fi
}

# ── Case 1: a release of one prefix clears only that prefix's RCs ───
printf '[%s]' "$(IFS=,; echo "${deployments[*]}")" >"$work/deployments.json"
out="$work/out1.log"
if ! run "$out"; then
  cat "$out"; echo "FAIL: cleanup-deployments.sh exited non-zero"; exit 1
fi
expect_deleted meta-v1.0.226-rc.1
expect_deleted v1.0.100-rc.1
expect_kept    monolith-java-v1.0.226-rc.2

# -- Case 2: a failed deployments fetch ends red, naming the repo ----
out="$work/out2.log"
if STUB_FAIL=1 run "$out"; then
  echo "FAIL: a failed fetch must exit non-zero"; fail=1
else
  echo "ok   failed fetch exits non-zero"
fi
if grep -q '^::error::.*acme/shop' "$out"; then
  echo "ok   failed fetch reports ::error:: naming the repo"
else
  echo "FAIL expected an ::error:: line naming acme/shop"; fail=1
fi

# -- Case 3: an empty list is not a failure ---------------------------
echo '[]' >"$work/deployments.json"
out="$work/out3.log"
if run "$out" && grep -q 'No deployments found' "$out"; then
  echo "ok   empty list: No deployments found, exit 0"
else
  echo "FAIL empty list must report 'No deployments found' and exit 0"; fail=1
fi

# -- Case 4: protected environments match case-insensitively; a SHA in
#    production clears the same SHA in a non-protected environment ----
sha="${sha_of[meta-v1.0.226]}"
printf '[%s,%s]' \
  "{\"id\":91,\"environment\":\"Production\",\"sha\":\"$sha\",\"created_at\":\"2024-02-01T00:00:00Z\"}" \
  "{\"id\":92,\"environment\":\"qa\",\"sha\":\"$sha\",\"created_at\":\"2024-02-02T00:00:00Z\"}" \
  >"$work/deployments.json"
out="$work/out4.log"
run "$out" || { cat "$out"; echo "FAIL: case 4 exited non-zero"; exit 1; }
if grep -q 'Would delete deployment 91 ' "$out"; then
  echo "FAIL protected deployment 91 (Production) must not be deleted"; fail=1
else
  echo "ok   protected env matched case-insensitively"
fi
if grep -q 'Would delete deployment 92 ' "$out"; then
  echo "ok   scenario 1.5: qa copy of a production SHA deleted"
else
  echo "FAIL expected deployment 92 to be deleted (SHA already in production)"; fail=1
fi
if grep -qE 'Excluded 1 deployment\(s\) in protected' "$out"; then
  echo "ok   one deployment excluded as protected"
else
  echo "FAIL expected 'Excluded 1 deployment(s)'"; fail=1
fi

if (( fail )); then
  echo "--- script output ---"
  cat "$out"
  exit 1
fi
echo "All assertions passed."

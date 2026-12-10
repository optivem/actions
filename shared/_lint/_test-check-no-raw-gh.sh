#!/usr/bin/env bash
# Offline test for shared/_lint/check-no-raw-gh.sh.
#
# Builds a throwaway git repo with scripts that call `gh` wrapped in
# retry_run and raw, runs the lint inside it, and checks which lines it
# flags. Run: bash shared/_lint/_test-check-no-raw-gh.sh

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINT="$HERE/check-no-raw-gh.sh"

work=$(mktemp -d -t no-raw-gh-test.XXXXXX)
trap 'rm -rf "$work"' EXIT

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

# run_lint <dir> -> sets lint_out and lint_rc
run_lint() {
  lint_rc=0
  lint_out=$(cd "$1" && bash "$LINT" 2>&1) || lint_rc=$?
}

new_repo() {
  local dir="$work/$1"
  mkdir -p "$dir/act"
  git -C "$dir" init -q
  git -C "$dir" config core.autocrlf false
  echo "$dir"
}

# Case 1: only wrapped calls -> passes.
repo=$(new_repo wrapped)
cat >"$repo/act/run.sh" <<'EOF'
#!/usr/bin/env bash
out=$(retry_run gh api "repos/o/r/issues" --paginate)
retry_run gh release create v1 --repo o/r
echo "$out" | retry_run gh api graphql --input -
EOF
git -C "$repo" add act/run.sh
run_lint "$repo"
if [[ $lint_rc -eq 0 ]]; then pass "wrapped calls are not flagged"; else fail "wrapped calls flagged: $lint_out"; fi

# Case 2: one wrapped and one raw call in separate lines -> only the raw one is flagged.
repo=$(new_repo raw)
cat >"$repo/act/run.sh" <<'EOF'
#!/usr/bin/env bash
retry_run gh api "repos/o/r/issues"
gh api "repos/o/r/pulls"
EOF
git -C "$repo" add act/run.sh
run_lint "$repo"
if [[ $lint_rc -ne 0 ]]; then pass "raw call fails the lint"; else fail "raw call not flagged: $lint_out"; fi
if grep -q 'file=act/run.sh,line=3::' <<<"$lint_out"; then pass "raw call flagged at line 3"; else fail "line 3 not flagged: $lint_out"; fi
if grep -q 'file=act/run.sh,line=2::' <<<"$lint_out"; then fail "wrapped call at line 2 flagged: $lint_out"; else pass "wrapped call at line 2 not flagged"; fi

# Case 3: a wrapped and a raw call on one line -> flagged.
repo=$(new_repo mixed)
cat >"$repo/act/run.sh" <<'EOF'
#!/usr/bin/env bash
x=$(retry_run gh api a) y=$(gh api b)
EOF
git -C "$repo" add act/run.sh
run_lint "$repo"
if grep -q 'file=act/run.sh,line=2::' <<<"$lint_out"; then pass "mixed line flagged"; else fail "mixed line not flagged: $lint_out"; fi

if (( failures > 0 )); then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All check-no-raw-gh tests passed."

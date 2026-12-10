#!/usr/bin/env bash
# check-no-raw-gh.sh — fail PRs that call `gh` without the retry wrapper.
#
# Policy (see README.md "Calling `gh` — use the retry wrapper"):
#   Every `gh <verb>` invocation in production code must go through
#   `retry_run gh` (shared/retry.sh) so transient 5xx/network errors are
#   retried transparently. The only exceptions are purely local probes:
#     - `gh auth status`
#     - `gh api rate_limit` (read-only, used by caller-side rate-limit checks)
#
# A call is wrapped when `gh` directly follows an approved wrapper
# (APPROVED_WRAPPERS below, e.g. `retry_run gh api ...`). Wrapped calls are
# removed from a matched line before it is judged, so a line is flagged only
# when a raw call is left over (a line with one wrapped and one raw call is
# still flagged).
#
# Scope: action.yml / action.yaml / *.sh under the repo root,
# excluding shared/, .github/, .tmp/, plans/, .claude/. Matches are
# filtered to ignore bash comments and YAML `description:`/`name:` prose.

set -euo pipefail

errors=0

# Commands that retry a `gh` call; `<wrapper> gh <verb>` is not a raw call.
APPROVED_WRAPPERS=(retry_run)
wrapper_re="($(IFS='|'; echo "${APPROVED_WRAPPERS[*]}"))"
raw_gh_re='(^|[^[:alnum:]_-])gh[[:space:]]+(api|release|workflow|run|repo|pr|issue)([^[:alnum:]_-]|$)'

# Find candidate files (tracked + untracked, excluding ignored).
mapfile -t files < <(
  git ls-files -- \
    '*.sh' '**/action.yml' '**/action.yaml' \
    | grep -Ev '^(shared/|\.github/|\.tmp/|plans/|\.claude/)' \
    || true
)

for file in "${files[@]}"; do
  [[ -z "$file" ]] && continue
  [[ -f "$file" ]] || continue

  # Match `gh <verb>` where verb is a real subcommand that hits the API.
  # Exit 1 from grep = no matches; normal when file is clean.
  while IFS= read -r hit; do
    [[ -z "$hit" ]] && continue
    lineno="${hit%%:*}"
    content="${hit#*:}"

    # Skip bash comment lines (leading `#`).
    if [[ "$content" =~ ^[[:space:]]*# ]]; then
      continue
    fi

    # Skip YAML scalar fields that routinely mention `gh` in prose.
    if [[ "$content" =~ ^[[:space:]]*(description|name|-[[:space:]]+description|-[[:space:]]+name):[[:space:]] ]]; then
      continue
    fi

    # Drop every wrapped call; flag the line only if a raw call is left.
    unwrapped=$(sed -E "s/(^|[^[:alnum:]_-])${wrapper_re}[[:space:]]+gh([[:space:]]|$)/\\1\\2 __wrapped_gh__\\3/g" <<<"$content")
    if ! [[ "$unwrapped" =~ $raw_gh_re ]]; then
      continue
    fi

    # Whitelist: read-only local probes that never hit the retry surface.
    if [[ "$content" =~ gh[[:space:]]+auth[[:space:]]+status ]]; then
      continue
    fi
    if [[ "$content" =~ gh[[:space:]]+api[[:space:]]+rate_limit ]]; then
      continue
    fi

    echo "::error file=${file},line=${lineno}::Raw 'gh' call — must use 'retry_run gh' (source shared/retry.sh). Whitelist is 'gh auth status' and 'gh api rate_limit'."
    errors=$((errors + 1))
  done < <(grep -nE '\bgh[[:space:]]+(api|release|workflow|run|repo|pr|issue)\b' "$file" || true)
done

if (( errors > 0 )); then
  echo "::error::Raw gh usage violations: $errors. Wrap with retry_run gh — see shared/retry.sh."
  exit 1
fi

echo "gh-usage lint passed: all gh calls in scanned files use retry_run gh (or the read-only whitelist)."

#!/usr/bin/env bash
# gh-rate-limit.sh — rate-limit pre-check for `gh` API loops.
#
# Source this file when a step makes many `gh` calls in quick succession
# (loops, pagination, fan-outs). Call `wait_for_rate_limit` before each
# iteration. If the remaining core-API quota is below RATE_LIMIT_THRESHOLD
# (default 50; 0 or less disables the check), the function sleeps until the
# reset time so the next call lands in a fresh window rather than hitting 403.
#
#   source "$GITHUB_ACTION_PATH/../shared/gh-rate-limit.sh"
#   for repo in "${repos[@]}"; do
#     wait_for_rate_limit
#     retry_run gh api "repos/$repo/releases"
#   done
#
# Why this is separate from retry.sh: retry.sh retries transient 5xx/network
# errors but hard-fails on rate-limit 403 (retrying would burn quota faster).
# This helper is the caller-side complement that prevents hitting the 403.
#
# The probe is best-effort: a failed probe does not abort the caller, but it
# logs a warning saying why the budget check was skipped. `gh api rate_limit`
# is called raw, not through retry_run (the lint whitelists it): the probe is
# cheap and idempotent.

wait_for_rate_limit() {
  local threshold="${RATE_LIMIT_THRESHOLD:-50}"
  (( threshold <= 0 )) && return 0
  local rl rl_err remaining reset now wait_secs
  rl_err=$(mktemp)
  if ! rl=$(gh api rate_limit --jq '.resources.core | "\(.remaining) \(.reset)"' 2>"$rl_err"); then
    echo "::warning::Rate-limit probe failed; continuing without the budget check: $(cat "$rl_err")"
    rm -f "$rl_err"
    return 0
  fi
  rm -f "$rl_err"
  read -r remaining reset <<<"$rl"
  if ! [[ "$remaining" =~ ^[0-9]+$ && "$reset" =~ ^[0-9]+$ ]]; then
    echo "::warning::Rate-limit probe returned unexpected output '$rl'; continuing without the budget check"
    return 0
  fi
  (( remaining >= threshold )) && return 0
  now=$(date +%s)
  wait_secs=$((reset - now + 5))
  (( wait_secs <= 0 )) && return 0
  echo "::warning::Rate limit low ($remaining remaining, threshold $threshold). Waiting ${wait_secs}s for reset..."
  sleep "$wait_secs"
}

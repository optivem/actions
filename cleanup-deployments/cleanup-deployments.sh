#!/usr/bin/env bash
#
# cleanup-deployments.sh — delete superseded GitHub deployments.
#
# Three scenarios run in sequence on non-protected environments:
#
# Scenario 1 — Released versions (final tag vX.Y.Z exists):
#   - Immediately delete deployments whose SHA corresponds to any
#     vX.Y.Z-rc.* tag (bypassing keep-count)
#   - Tag prefixes (meta-, <flavor>-, etc.) are supported; tags are
#     keyed by prefix and version, so a final release only marks the RCs
#     of its own prefix as eligible for deletion
#
# Scenario 1.5 — SHA already promoted to a protected environment:
#   - Any deployment in a non-protected env whose SHA is also present
#     in a protected (production) deployment is obsolete; the prod
#     copy is the source of truth, so delete the pre-prod copy
#     (bypassing keep-count)
#
# Scenario 2 — Superseded per environment (count cap):
#   - For each remaining environment, keep the newest KEEP_COUNT
#     deployments; anything beyond the cap is deleted
#
# GitHub requires a deployment to be inactive before deletion, so each
# deployment gets a new "inactive" status created before the DELETE call.
#
# IMPORTANT: run this action BEFORE cleanup-prereleases — Scenario 1
# relies on the RC git tags still being present to resolve SHAs.

set -euo pipefail
shopt -s nocasematch

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
# shellcheck source=../shared/retry.sh
source "$SCRIPT_DIR/../shared/retry.sh"

# jq.exe under Windows Git Bash ends lines with CRLF; strip the \r so local
# runs parse the same values as CI (a stray \r corrupts digests and URLs).
jq() { command jq "$@" | tr -d '\r'; }

: "${KEEP_COUNT:=3}"
: "${PROTECTED_ENVIRONMENTS:=*-production,production}"
: "${DELETE_DELAY_SECONDS:=10}"
: "${RATE_LIMIT_THRESHOLD:=50}"
: "${DRY_RUN:=false}"
: "${REPOSITORY:=${GITHUB_REPOSITORY:-}}"

if [[ -z "$REPOSITORY" ]]; then
  echo "::error::REPOSITORY env var is required"
  exit 1
fi

# Build protected-environment pattern array (comma-separated, trimmed).
IFS=',' read -r -a protected_patterns_raw <<<"$PROTECTED_ENVIRONMENTS"
protected_patterns=()
for p in "${protected_patterns_raw[@]}"; do
  trimmed=$(echo "$p" | xargs)
  [[ -n "$trimmed" ]] && protected_patterns+=("$trimmed")
done

is_protected() {
  local env_name="$1"
  [[ -z "$env_name" ]] && return 1
  local pat
  for pat in "${protected_patterns[@]}"; do
    # shellcheck disable=SC2053
    [[ "$env_name" == $pat ]] && return 0
  done
  return 1
}

wait_for_rate_limit_budget() {
  (( RATE_LIMIT_THRESHOLD <= 0 )) && return
  local rl rl_err remaining reset now wait_secs
  # Best-effort: a failed probe must not abort the cleanup, but it must say why
  # the budget check was skipped instead of failing silently.
  rl_err=$(mktemp)
  if ! rl=$(gh api rate_limit --jq '.resources.core | "\(.remaining) \(.reset)"' 2>"$rl_err"); then
    echo "::warning::Rate-limit probe failed; continuing without the budget check: $(cat "$rl_err")"
    rm -f "$rl_err"
    return
  fi
  rm -f "$rl_err"
  read -r remaining reset <<<"$rl"
  if ! [[ "$remaining" =~ ^[0-9]+$ && "$reset" =~ ^[0-9]+$ ]]; then
    echo "::warning::Rate-limit probe returned unexpected output '$rl'; continuing without the budget check"
    return
  fi
  (( remaining >= RATE_LIMIT_THRESHOLD )) && return
  now=$(date +%s)
  wait_secs=$((reset - now + 5))
  (( wait_secs <= 0 )) && return
  echo "::warning::Rate limit low ($remaining remaining, threshold $RATE_LIMIT_THRESHOLD). Waiting ${wait_secs}s for reset..."
  sleep "$wait_secs"
}

echo "========================================"
echo "  Deployment Cleanup"
echo "========================================"
echo
echo "Repository:             $REPOSITORY"
echo "Keep Count:             $KEEP_COUNT"
if (( ${#protected_patterns[@]} > 0 )); then
  echo "Protected Environments: $(IFS=,; echo "${protected_patterns[*]}")"
else
  echo "Protected Environments: (none)"
fi
echo "Delete Delay:           ${DELETE_DELAY_SECONDS}s"
if (( RATE_LIMIT_THRESHOLD > 0 )); then
  echo "Rate-Limit Threshold:   $RATE_LIMIT_THRESHOLD"
else
  echo "Rate-Limit Threshold:   (disabled)"
fi
echo "Dry Run:                $DRY_RUN"
echo

# ── Step 1: Categorize tags (local, no API calls) ───────────────────
echo "Categorizing tags..."

# Keyed by version (X.Y.Z) — values are space-separated tags. Prefixes
# (meta-, <flavor>-, etc.) collapse onto the same key: a final release at any
# prefix marks that version as released for cleanup purposes.
declare -A final_releases=()    # "1.0.0" -> "v1.0.0 meta-v1.0.0 ..."
declare -A prerelease_tags=()   # "1.0.0" -> "v1.0.0-rc.1 monolith-java-v1.0.0-rc.2 ..."

while IFS= read -r tag; do
  [[ -z "$tag" ]] && continue
  # Final release (optional prefix): "v1.0.0", "meta-v1.0.0", "monolith-java-v1.0.0"
  if [[ "$tag" =~ ^([a-z][a-z0-9-]*-)?v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
    key="${BASH_REMATCH[1]}|${BASH_REMATCH[2]}"
    existing="${final_releases[$key]:-}"
    final_releases[$key]="${existing:+$existing }$tag"
  # Prerelease (optional prefix, no trailing status suffix):
  #   "v1.0.0-rc.1", "meta-v1.0.0-rc.5", "monolith-java-v1.0.0-rc.2"
  # Status tags like "...-rc.5-qa-approved" point to the same SHA as their
  # parent RC, so we don't need to track them separately for SHA enumeration.
  elif [[ "$tag" =~ ^([a-z][a-z0-9-]*-)?v([0-9]+\.[0-9]+\.[0-9]+)-[a-zA-Z0-9_]+\.[0-9]+$ ]]; then
    key="${BASH_REMATCH[1]}|${BASH_REMATCH[2]}"
    existing="${prerelease_tags[$key]:-}"
    prerelease_tags[$key]="${existing:+$existing }$tag"
  fi
done < <(git tag -l)

echo "  Final releases:  ${#final_releases[@]}"
echo "  RC versions:     ${#prerelease_tags[@]}"

# ── Step 2: Build set of "released-RC SHAs" ─────────────────────────
declare -A released_rc_shas=()    # "<sha>" -> "<rc-tag>"

for key in "${!final_releases[@]}"; do
  rc_list="${prerelease_tags[$key]:-}"
  [[ -z "$rc_list" ]] && continue
  for rc_tag in $rc_list; do
    sha=$(git rev-list -n 1 "$rc_tag" 2>/dev/null || true)
    if [[ -n "$sha" ]]; then
      released_rc_shas[$sha]="$rc_tag"
    fi
  done
done
echo "  Released-RC SHAs: ${#released_rc_shas[@]}"
echo

# Check rate-limit headroom before the paginated fetch. Prevents starting
# a long run that would hit the per-delete throttle only after burning quota
# on enumeration.
wait_for_rate_limit_budget

# ── Step 3: Fetch all deployments (paginated) ───────────────────────
echo "Fetching all deployments..."

# --paginate concatenates JSON arrays; `jq -s 'add'` merges into one array.
# A failed fetch is not an empty list: stop instead of ending green with nothing deleted.
if ! deployments_raw=$(retry_run gh api "/repos/$REPOSITORY/deployments" --paginate); then
  echo "::error::Could not list deployments for $REPOSITORY - check the token has read access to deployments (repo scope) and that the repository input is correct"
  exit 1
fi
deployments_json=$(jq -s 'add // []' <<<"$deployments_raw")

total=$(jq 'length' <<<"$deployments_json")
if (( total == 0 )); then
  echo "  No deployments found"
  exit 0
fi
echo "  Found $total deployment(s)"

# Filter out deployments in protected environments up-front (belt + suspenders;
# remove_deployment also enforces this). Track their SHAs for Scenario 1.5
# (any non-prod deployment of a SHA already in production is obsolete).
declare -A released_to_prod_shas=()
protected_count=0
filtered_json='[]'
for (( i=0; i<total; i++ )); do
  env=$(jq -r ".[$i].environment" <<<"$deployments_json")
  if is_protected "$env"; then
    protected_count=$((protected_count + 1))
    sha=$(jq -r ".[$i].sha" <<<"$deployments_json")
    released_to_prod_shas[$sha]="$env"
  else
    filtered_json=$(jq ". + [$(jq ".[$i]" <<<"$deployments_json")]" <<<"$filtered_json")
  fi
done
if (( protected_count > 0 )); then
  echo "  Excluded $protected_count deployment(s) in protected environment(s)"
fi
echo "  Protected SHAs (already in production): ${#released_to_prod_shas[@]}"
echo

deployments_json="$filtered_json"
total=$(jq 'length' <<<"$deployments_json")

# ── Helper: delete a deployment ─────────────────────────────────────
remove_deployment() {
  local dep_json="$1"
  local reason="$2"

  local id env sha short_sha
  id=$(jq -r '.id' <<<"$dep_json")
  env=$(jq -r '.environment' <<<"$dep_json")
  sha=$(jq -r '.sha' <<<"$dep_json")
  short_sha="${sha:0:7}"

  if is_protected "$env"; then
    echo "  Protected: skipping deployment ${id} (env=${env}, sha=${short_sha}) — ${reason}"
    return
  fi

  if [[ "$DRY_RUN" == "true" ]]; then
    echo "  [DRY RUN] Would delete deployment ${id} (env=${env}, sha=${short_sha}) — ${reason}"
    dry_run_count=$((dry_run_count + 1))
    return
  fi

  # Mark inactive first — GitHub rejects DELETE on an active deployment.
  wait_for_rate_limit_budget
  if ! retry_run gh api --method POST "/repos/$REPOSITORY/deployments/$id/statuses" \
      -f state=inactive >/dev/null; then
    echo "  Warning: Could not mark deployment ${id} inactive — skipping delete"
    return
  fi

  wait_for_rate_limit_budget
  if retry_run gh api --method DELETE "/repos/$REPOSITORY/deployments/$id" >/dev/null; then
    echo "  Deleted deployment ${id} (env=${env}, sha=${short_sha}) — ${reason}"
    deleted_count=$((deleted_count + 1))
  else
    echo "  Warning: Could not delete deployment ${id}"
  fi
  sleep "$DELETE_DELAY_SECONDS"
}

deleted_count=0
dry_run_count=0

# ── Step 4: Scenario 1 — released-RC deployments ────────────────────
echo "--- Scenario 1: Released-RC Deployments ---"

remaining_json='[]'
scenario1_deleted=0
for (( i=0; i<total; i++ )); do
  dep=$(jq ".[$i]" <<<"$deployments_json")
  dep_sha=$(jq -r '.sha' <<<"$dep")
  rc_tag="${released_rc_shas[$dep_sha]:-}"
  if [[ -n "$rc_tag" ]]; then
    remove_deployment "$dep" "RC $rc_tag (released)"
    scenario1_deleted=$((scenario1_deleted + 1))
  else
    remaining_json=$(jq ". + [$dep]" <<<"$remaining_json")
  fi
done

if (( scenario1_deleted == 0 )); then
  echo "  No released-RC deployments found"
fi
echo

# ── Step 4.5: Scenario 1.5 — SHA already deployed to a protected env ─
echo "--- Scenario 1.5: SHA Already in Production ---"

after_scenario15='[]'
scenario15_deleted=0
remaining_total=$(jq 'length' <<<"$remaining_json")
for (( i=0; i<remaining_total; i++ )); do
  dep=$(jq ".[$i]" <<<"$remaining_json")
  dep_sha=$(jq -r '.sha' <<<"$dep")
  prod_env="${released_to_prod_shas[$dep_sha]:-}"
  if [[ -n "$prod_env" ]]; then
    remove_deployment "$dep" "SHA already deployed to protected env $prod_env"
    scenario15_deleted=$((scenario15_deleted + 1))
  else
    after_scenario15=$(jq ". + [$dep]" <<<"$after_scenario15")
  fi
done
remaining_json="$after_scenario15"

if (( scenario15_deleted == 0 )); then
  echo "  No deployments matched"
fi
echo

# ── Step 5: Scenario 2 — superseded per environment ─────────────────
echo "--- Scenario 2: Superseded Per Environment ---"

# Bucket remaining deployments by environment.
readarray -t sorted_envs < <(jq -r '[.[].environment] | unique | .[]' <<<"$remaining_json" | sort)

for env in "${sorted_envs[@]}"; do
  env_deployments=$(jq --arg e "$env" '[.[] | select(.environment == $e)]' <<<"$remaining_json")
  env_count=$(jq 'length' <<<"$env_deployments")
  if (( env_count <= KEEP_COUNT )); then
    continue
  fi

  # Sort newest-first for cap calculation, then reverse candidates so oldest go first.
  # If the run is rate-limited mid-sweep, the boundary (freshest-of-candidates) survives.
  candidates=$(jq --argjson keep "$KEEP_COUNT" '
    sort_by(.created_at) | reverse | .[$keep:] | sort_by(.created_at)
  ' <<<"$env_deployments")
  candidate_count=$(jq 'length' <<<"$candidates")

  echo
  echo "Environment: $env (total=$env_count, keep-cap=$KEEP_COUNT, candidates=$candidate_count, oldest-first)"

  for (( i=0; i<candidate_count; i++ )); do
    dep=$(jq ".[$i]" <<<"$candidates")
    remove_deployment "$dep" "superseded, beyond keep-count=$KEEP_COUNT"
  done
done

echo
echo "========================================"
if [[ "$DRY_RUN" == "true" ]]; then
  echo "  Dry run complete. $dry_run_count deployment(s) would be deleted."
else
  echo "  Cleanup complete. $deleted_count deployment(s) deleted."
fi
echo "========================================"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "deleted-count=$deleted_count"
    echo "dry-run-count=$dry_run_count"
  } >>"$GITHUB_OUTPUT"
fi

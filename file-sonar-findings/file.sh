#!/usr/bin/env bash
# file.sh — file-sonar-findings: keep one open "SonarCloud: <project>" ticket
# per SonarCloud project key. Opens it when findings appear, updates it (and
# comments) when they change, closes it on a clean analysis, and warns when a
# project's last analysis is stale. Every SonarCloud or GitHub API error fails
# the job (::error::): an unreadable project is never taken for "no findings".
set -euo pipefail

# shellcheck source=../shared/retry.sh
source "$GITHUB_ACTION_PATH/../shared/retry.sh"
# shellcheck source=./lib.sh
source "$GITHUB_ACTION_PATH/lib.sh"

die() { echo "::error::$*"; exit 1; }
summary() { [[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && printf '%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"; return 0; }

[[ -n "${PROJECT_KEYS//[[:space:],]/}" ]] || die "project-keys is empty: pass the SonarCloud project key(s) the repo's scan publishes to."
[[ -n "$(severity_rank "$MIN_SEVERITY")" ]] || die "min-severity must be BLOCKER, CRITICAL, MAJOR, MINOR or INFO, got '$MIN_SEVERITY'."
[[ "$STALE_DAYS" =~ ^[0-9]+$ ]] || die "stale-days must be a number (0: no check), got '$STALE_DAYS'."
[[ "$MAX_FINDINGS" =~ ^[1-9][0-9]*$ ]] || die "max-findings must be a positive number, got '$MAX_FINDINGS'."
[[ "$TITLE_TEMPLATE" == *'{project}'* ]] || die "title-template must contain {project}, so each project key keeps its own ticket."
SONAR_URL="${SONAR_URL%/}"
MIN_SEVERITY="${MIN_SEVERITY^^}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# The token goes in a curl config file, never on the command line.
: > "$tmp/curl.cfg"
chmod 600 "$tmp/curl.cfg"
if [[ -n "${SONAR_TOKEN:-}" ]]; then
  printf 'header = "Authorization: Bearer %s"\n' "$SONAR_TOKEN" > "$tmp/curl.cfg"
fi

# sonar_fetch <url> <out-file>: writes the body to <out-file> and the HTTP
# status to <out-file>.code; fails with "HTTP <code>" so retry_run retries a
# 5xx and passes a 4xx straight through.
sonar_fetch() {
  local code
  code="$(curl -sS --max-time 60 -K "$tmp/curl.cfg" -o "$2" -w '%{http_code}' "$1")" || return $?
  printf '%s' "$code" > "$2.code"
  [[ "$code" == 200 ]] && return 0
  echo "HTTP $code from $1" >&2
  return 1
}

# sonar_get <path-and-query> <out-file> <what>: dies with an actionable message on anything but a 200 with JSON.
sonar_get() {
  local url="$SONAR_URL/$1" code
  rm -f "$2.code"
  if ! retry_run sonar_fetch "$url" "$2" 2> "$tmp/curl.err"; then
    code="$(cat "$2.code" 2>/dev/null || echo none)"
    case "$code" in
      401) die "SonarCloud refused $3 (HTTP 401): sonar-token is missing, expired or wrong. A private project needs a token from https://sonarcloud.io/account/security." ;;
      403) die "SonarCloud refused $3 (HTTP 403): the sonar-token user lacks Browse permission on the project." ;;
      404) die "SonarCloud has no $3 (HTTP 404): check the project key in project-keys and sonar-url ($SONAR_URL)." ;;
      none) die "Could not reach SonarCloud for $3: $(tail -n 2 "$tmp/curl.err" | tr '\n' ' ')" ;;
      *) die "SonarCloud answered HTTP $code for $3 (after retries): $(head -c 300 "$2" 2>/dev/null | tr '\n' ' ')" ;;
    esac
  fi
  jq -e 'type == "object"' "$2" > /dev/null 2>&1 || die "SonarCloud returned malformed JSON for $3."
}

retry_run gh api --paginate "repos/$REPOSITORY/issues?state=open&per_page=100" \
  --jq '.[] | select(.pull_request | not) | {number, title}' > "$tmp/open.jsonl" \
  || die "Could not list the open issues of $REPOSITORY (token needs issues: read)."

post_comment() { # <number> <body-file>
  retry_run gh api "repos/$REPOSITORY/issues/$1/comments" -F "body=@$2" > /dev/null \
    || die "Could not comment on $REPOSITORY#$1 (token needs issues: write)."
}

add_to_project() { # <issue-url>
  [[ -n "$PROJECT" ]] || return 0
  [[ -n "$PROJECT_TOKEN" ]] || die "project is set ($PROJECT) but project-token is empty: pass a token with the project scope."
  local owner="${PROJECT%/*}" num="${PROJECT#*/}" item pid fields fid oid
  item="$(GH_TOKEN="$PROJECT_TOKEN" retry_run gh project item-add "$num" --owner "$owner" --url "$1" --format json --jq '.id')" \
    || die "Could not add $1 to project $PROJECT (project-token needs the project scope)."
  [[ -n "$PROJECT_STATUS" ]] || return 0
  pid="$(GH_TOKEN="$PROJECT_TOKEN" retry_run gh project view "$num" --owner "$owner" --format json --jq '.id')" \
    || die "Could not read project $PROJECT."
  fields="$(GH_TOKEN="$PROJECT_TOKEN" retry_run gh project field-list "$num" --owner "$owner" --limit 100 --format json)" \
    || die "Could not read the fields of project $PROJECT."
  fid="$(jq -r '.fields[] | select(.name == "Status") | .id' <<< "$fields")"
  oid="$(jq -r --arg s "$PROJECT_STATUS" '.fields[] | select(.name == "Status") | .options[]? | select(.name == $s) | .id' <<< "$fields")"
  [[ -n "$fid" && -n "$oid" ]] || die "Project $PROJECT has no Status option '$PROJECT_STATUS': fix project-status."
  GH_TOKEN="$PROJECT_TOKEN" retry_run gh project item-edit --id "$item" --project-id "$pid" \
    --field-id "$fid" --single-select-option-id "$oid" > /dev/null \
    || die "Could not set Status '$PROJECT_STATUS' on the project item for $1."
}

# render_body <project-key> <findings-file> <total> <analysis-date> <out-file>
render_body() {
  local key="$1" shown
  shown="$(wc -l < "$2" | tr -d ' ')"
  {
    echo "## Why"
    echo "SonarCloud project \`$key\` has $3 open finding(s) at or above $MIN_SEVERITY in its last analysis ($4)."
    echo
    counts "$2"
    echo
    echo "Filed and kept up to date by CI (optivem/actions file-sonar-findings): this body is rewritten after each analysis."
    echo
    echo "## Done when"
    echo "- The next analysis of \`$key\` shows no open finding at or above $MIN_SEVERITY: this ticket then closes itself."
    echo
    echo "## Findings"
    if (( shown < $3 )); then
      echo "Showing the $shown most severe of $3: see $SONAR_URL/project/issues?id=$key&resolved=false for the rest."
    else
      echo "All $3, as \`<key> <severity> <rule> <path>:<line> <message>\` ($SONAR_URL/project/issues?id=$key&resolved=false):"
    fi
    echo
    echo "$BEGIN_MARK"
    echo '```text'
    cat "$2"
    echo '```'
    echo "$END_MARK"
  } > "$5"
}

actions=()
numbers=()
stale=()
type_failed=()
now="$(date -u +%s)"

mapfile -t keys < <(printf '%s\n' "$PROJECT_KEYS" | tr ',' '\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$' | awk '!seen[$0]++')

for key in "${keys[@]}"; do
  enc="$(jq -rn --arg k "$key" '$k | @uri')"

  # Last analysis: a project never analysed has no definitive finding list.
  sonar_get "api/project_analyses/search?project=$enc&ps=1" "$tmp/analyses.json" "project '$key'"
  analysis="$(jq -r '.analyses[0].date // ""' "$tmp/analyses.json")"
  [[ -n "$analysis" ]] || die "SonarCloud project '$key' has no analysis yet: run its scan on the default branch first (its findings cannot be read)."
  age="$(age_days "$analysis" "$now")" || die "Could not parse the analysis date '$analysis' of '$key'."
  if (( STALE_DAYS > 0 && age > STALE_DAYS )); then
    stale+=("$key")
    echo "::warning::SonarCloud project '$key' was last analysed $age days ago ($analysis), more than stale-days ($STALE_DAYS): its scan may no longer run on the default branch."
    summary "Stale: \`$key\` last analysed $age days ago ($analysis)."
  fi

  # Open findings, every page.
  : > "$tmp/pages.json"
  page=1
  while :; do
    sonar_get "api/issues/search?componentKeys=$enc&resolved=false&ps=500&p=$page" "$tmp/page.json" "the findings of '$key'"
    jq -e '(.issues | type) == "array"' "$tmp/page.json" > /dev/null || die "SonarCloud's findings answer for '$key' has no issues list."
    cat "$tmp/page.json" >> "$tmp/pages.json"
    total="$(jq -r '.paging.total // .total // 0' "$tmp/page.json")"
    (( page * 500 < total && page < 20 )) || break
    page=$((page + 1))
    sleep 2
  done
  findings_from_json "$key" "$MIN_SEVERITY" < "$tmp/pages.json" > "$tmp/all.txt"
  count="$(wc -l < "$tmp/all.txt" | tr -d ' ')"

  title="$(render_title "$TITLE_TEMPLATE" "$key")"
  mapfile -t open_nums < <(jq -r --arg t "$title" 'select(.title == $t) | .number' "$tmp/open.jsonl" | sort -n)
  existing="${open_nums[0]:-}"
  (( ${#open_nums[@]} > 1 )) && echo "::warning::${#open_nums[@]} open issues titled '$title' (${open_nums[*]}): keeping #$existing up to date; close the others."

  if (( count == 0 )); then
    if [[ -z "$existing" ]]; then
      actions+=(clean); numbers+=("")
      summary "\`$key\`: no open finding at or above $MIN_SEVERITY, no ticket."
      continue
    fi
    printf 'The analysis of %s shows no open finding at or above %s for `%s`: closing.\n' "$analysis" "$MIN_SEVERITY" "$key" > "$tmp/comment.md"
    post_comment "$existing" "$tmp/comment.md"
    retry_run gh api -X PATCH "repos/$REPOSITORY/issues/$existing" -f state=closed -f state_reason=completed > /dev/null \
      || die "Could not close $REPOSITORY#$existing (token needs issues: write)."
    actions+=(closed); numbers+=("$existing")
    summary "\`$key\`: clean, closed $REPOSITORY#$existing."
    continue
  fi

  # Keep the body under GitHub's 65536-character limit.
  cap="$MAX_FINDINGS"
  while :; do
    head -n "$cap" "$tmp/all.txt" > "$tmp/cur.txt"
    render_body "$key" "$tmp/cur.txt" "$count" "$analysis" "$tmp/body.md"
    (( $(wc -c < "$tmp/body.md") > 60000 && cap > 10 )) || break
    cap=$((cap * 3 / 4))
  done

  if [[ -z "$existing" ]]; then
    args=(-f "title=$title" -F "body=@$tmp/body.md")
    IFS=',' read -ra lbls <<< "$LABELS"
    for l in "${lbls[@]}"; do l="$(printf '%s' "$l" | xargs)"; [[ -n "$l" ]] && args+=(-f "labels[]=$l"); done
    IFS=',' read -ra asg <<< "$ASSIGNEES"
    for a in "${asg[@]}"; do a="$(printf '%s' "$a" | xargs)"; [[ -n "$a" ]] && args+=(-f "assignees[]=$a"); done
    created="$(retry_run gh api "repos/$REPOSITORY/issues" "${args[@]}" --jq '"\(.number) \(.html_url)"')" \
      || die "Could not create the issue '$title' in $REPOSITORY (token needs issues: write)."
    number="${created%% *}"; url="${created#* }"
    actions+=(created); numbers+=("$number")
    summary "\`$key\`: $count finding(s), filed $REPOSITORY#$number."
    if [[ -n "$ISSUE_TYPE" ]]; then
      if ! retry_run gh api -X PATCH "repos/$REPOSITORY/issues/$number" -f "type=$ISSUE_TYPE" > /dev/null 2> "$tmp/type.err"; then
        type_failed+=("$number")
        echo "::warning::Could not set issue type '$ISSUE_TYPE' on $REPOSITORY#$number: $(tail -n 2 "$tmp/type.err")"
      fi
    fi
    add_to_project "$url"
    continue
  fi

  old_body="$(retry_run gh api "repos/$REPOSITORY/issues/$existing" --jq '.body // ""')" \
    || die "Could not read $REPOSITORY#$existing."
  findings_from_body "$old_body" > "$tmp/prev.txt"
  diff_findings "$tmp/prev.txt" "$tmp/cur.txt" > "$tmp/diff.txt"
  new_n="$(grep -c '^new' "$tmp/diff.txt" || true)"
  gone_n="$(grep -c '^gone' "$tmp/diff.txt" || true)"

  if [[ "$(printf '%s' "$old_body" | tr -d '\r')" == "$(cat "$tmp/body.md")" ]]; then
    actions+=(unchanged); numbers+=("$existing")
    summary "\`$key\`: $count finding(s), $REPOSITORY#$existing unchanged."
    continue
  fi
  retry_run gh api -X PATCH "repos/$REPOSITORY/issues/$existing" -F "body=@$tmp/body.md" > /dev/null \
    || die "Could not update the body of $REPOSITORY#$existing (token needs issues: write)."
  if (( new_n + gone_n == 0 )); then
    # Same findings (re-keyed or moved lines at most): the body is refreshed, nobody is notified.
    actions+=(refreshed); numbers+=("$existing")
    summary "\`$key\`: $count finding(s), same as listed; refreshed $REPOSITORY#$existing."
    continue
  fi
  {
    echo "Findings changed in the analysis of $analysis: $new_n new, $gone_n gone, $count open now. The body lists them all."
    for kind in new gone; do
      n="$(grep -c "^$kind" "$tmp/diff.txt" || true)"
      (( n )) || continue
      echo
      echo "**${kind^}:**"
      echo '```text'
      grep "^$kind" "$tmp/diff.txt" | cut -f2- | head -n 50
      (( n > 50 )) && echo "... and $((n - 50)) more"
      echo '```'
    done
  } > "$tmp/comment.md"
  post_comment "$existing" "$tmp/comment.md"
  actions+=(updated); numbers+=("$existing")
  summary "\`$key\`: $count finding(s) ($new_n new, $gone_n gone), updated $REPOSITORY#$existing."
done

{
  echo "action=$(IFS=','; echo "${actions[*]}")"
  echo "issue-numbers=$(IFS=','; echo "${numbers[*]}")"
  echo "stale-projects=$(IFS=','; echo "${stale[*]:-}")"
} >> "$GITHUB_OUTPUT"

if (( ${#type_failed[@]} )); then
  die "Filed issue(s) ${type_failed[*]} in $REPOSITORY without the '$ISSUE_TYPE' type: pass a token allowed to set issue types (issues: write in an organization repo), or set issue-type to empty."
fi

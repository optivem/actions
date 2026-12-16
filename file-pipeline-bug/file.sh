#!/usr/bin/env bash
# file.sh — file-pipeline-bug: file, comment on or close the pipeline Bug for
# one completed workflow run. Every API error fails the job (::error::); a run
# that is not reported (other branch, cancelled) is a stated skip.
set -euo pipefail

# shellcheck source=../shared/retry.sh
source "$GITHUB_ACTION_PATH/../shared/retry.sh"
# shellcheck source=./lib.sh
source "$GITHUB_ACTION_PATH/lib.sh"

die() { echo "::error::$*"; exit 1; }
summary() { [[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && printf '%s\n' "$*" >> "$GITHUB_STEP_SUMMARY"; return 0; }

SWEEP_HOURS="${SWEEP_HOURS:-}"
if [[ -n "$SWEEP_HOURS" ]]; then
  [[ "$SWEEP_HOURS" =~ ^[0-9]+$ ]] || die "sweep-hours must be a number, got '$SWEEP_HOURS'."
  sweep_branches="$BRANCHES"
  if [[ -z "$sweep_branches" ]]; then
    sweep_branches="$(retry_run gh api "repos/$RUN_REPO" --jq '.default_branch')" \
      || die "Could not read the default branch of $RUN_REPO."
  fi
  cutoff="$(date -u -d "$SWEEP_HOURS hours ago" +%Y-%m-%dT%H:%M:%SZ)"
  sweep_tmp="$(mktemp -d)"
  trap 'rm -rf "$sweep_tmp"' EXIT
  retry_run gh api --paginate "repos/$RUN_REPO/actions/runs?status=completed&per_page=100&created=>=$cutoff" \
    --jq '.workflow_runs[] | {id, name, conclusion, head_branch, created_at}' > "$sweep_tmp/runs.jsonl" \
    || die "Could not list the completed runs of $RUN_REPO (token needs actions: read)."
  mapfile -t sweep_ids < <(sweep_select "$(cat "$sweep_tmp/runs.jsonl")" "$cutoff" "$sweep_branches" "${SWEEP_WORKFLOWS:-}")
  echo "Sweep: ${#sweep_ids[@]} startup_failure run(s) since $cutoff."
  sweep_failed=()
  for id in "${sweep_ids[@]}"; do
    [[ -n "$id" ]] || continue
    if ! SWEEP_HOURS="" SWEEP_SKIP_FILED=1 RUN_ID="$id" bash "$GITHUB_ACTION_PATH/file.sh"; then
      echo "::error::Could not report run $id."
      sweep_failed+=("$id")
    fi
  done
  [[ -n "${GITHUB_OUTPUT:-}" ]] && { echo "action=swept"; echo "issue-numbers="; } >> "$GITHUB_OUTPUT"
  (( ${#sweep_failed[@]} )) && die "Sweep could not report run(s) ${sweep_failed[*]} (the others were reported)."
  exit 0
fi

[[ -n "${RUN_ID:-}" ]] || die "run-id is empty: call this action from an 'on: workflow_run' workflow, or pass run-id."
case "$GROUP_BY" in workflow|job) ;; *) die "group-by must be workflow or job, got '$GROUP_BY'." ;; esac
case "$ON_REPEAT" in comment|ignore) ;; *) die "on-repeat must be comment or ignore, got '$ON_REPEAT'." ;; esac
case "$ON_GREEN" in close-flaky|close-if-fixed|comment|close|ignore) ;; *) die "on-green must be close-flaky, close-if-fixed, comment, close or ignore, got '$ON_GREEN'." ;; esac
[[ "$ERROR_TAIL_LINES" =~ ^[0-9]+$ ]] || die "error-tail-lines must be a number, got '$ERROR_TAIL_LINES'."

TARGET="${TARGET_REPO:-$RUN_REPO}"
same_repo=0
[[ "${TARGET,,}" == "${RUN_REPO,,}" ]] && same_repo=1

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

retry_run gh api "repos/$RUN_REPO/actions/runs/$RUN_ID" > "$tmp/run.json" \
  || die "Could not read run $RUN_ID of $RUN_REPO (token needs actions: read)."
workflow="$(jq -r '.name' "$tmp/run.json")"
conclusion="$(jq -r '.conclusion // ""' "$tmp/run.json")"
branch="$(jq -r '.head_branch // ""' "$tmp/run.json")"
head_sha="$(jq -r '.head_sha' "$tmp/run.json")"
run_url="$(jq -r '.html_url' "$tmp/run.json")"
attempt="$(jq -r '.run_attempt // 1' "$tmp/run.json")"

if [[ -z "$BRANCHES" ]]; then
  BRANCHES="$(retry_run gh api "repos/$RUN_REPO" --jq '.default_branch')" \
    || die "Could not read the default branch of $RUN_REPO."
fi
watched=0
IFS=',' read -ra branch_list <<< "$BRANCHES"
for b in "${branch_list[@]}"; do
  b="$(printf '%s' "$b" | xargs)"
  [[ "$b" == "$branch" ]] && watched=1
done
if (( ! watched )); then
  echo "::notice::Run $RUN_ID ($workflow) is on branch '$branch', not in '$BRANCHES': not reported."
  echo "action=skipped" >> "$GITHUB_OUTPUT"; echo "issue-numbers=" >> "$GITHUB_OUTPUT"
  exit 0
fi

case "$conclusion" in
  failure|timed_out|startup_failure) state=red ;;
  success) state=green ;;
  *)
    echo "::notice::Run $RUN_ID ($workflow) ended '$conclusion': neither red nor green, not reported."
    echo "action=skipped" >> "$GITHUB_OUTPUT"; echo "issue-numbers=" >> "$GITHUB_OUTPUT"
    exit 0 ;;
esac

retry_run gh api --paginate "repos/$TARGET/issues?state=open&per_page=100" \
  --jq '.[] | select(.pull_request | not) | {number, title}' > "$tmp/open.jsonl" \
  || die "Could not list the open issues of $TARGET (token needs issues: read on it)."

actions=()
numbers=()
type_failed=()

post_comment() { # <number> <body-file>
  retry_run gh api "repos/$TARGET/issues/$1/comments" -F "body=@$2" > /dev/null \
    || die "Could not comment on $TARGET#$1 (token needs issues: write)."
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

if [[ "$state" == "red" ]]; then
  retry_run gh api --paginate "repos/$RUN_REPO/actions/runs/$RUN_ID/jobs?per_page=100" \
    --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "timed_out")
          | {name, url: .html_url, steps: [.steps[]? | select(.conclusion == "failure") | .name]}' \
    > "$tmp/jobs.jsonl" || die "Could not read the jobs of run $RUN_ID."
  log_failed=""
  if retry_run gh run view "$RUN_ID" --repo "$RUN_REPO" --log-failed > "$tmp/log.txt" 2> "$tmp/log.err"; then
    # No fence breaks and no @mentions from the log (a zero-width space after @).
    sed -i -e 's/```/'"'''"'/g' -e 's/@/@\xe2\x80\x8b/g' "$tmp/log.txt"
  else
    # A startup failure or expired logs have no failed-step log: file the Bug anyway, then fail the job.
    log_failed="$(tail -n 3 "$tmp/log.err" | tr '\n' ' ')"
    echo "::warning::Could not read the failed-step log of run $RUN_ID: $log_failed"
    printf '(failed-step log unavailable: %s)\n' "$log_failed" > "$tmp/log.txt"
  fi

  if [[ "$GROUP_BY" == "job" ]]; then
    mapfile -t groups < <(jq -r '.name' "$tmp/jobs.jsonl")
    (( ${#groups[@]} )) || groups=("")
  else
    groups=("")
  fi

  for job in "${groups[@]}"; do
    title="$(render_title "$TITLE_TEMPLATE" "$workflow" "$job" "$branch")"
    {
      echo "**Run:** $run_url (attempt $attempt)"
      echo "**Commit:** $head_sha on \`$branch\`"
      echo
      echo "**Failing jobs:**"
      jq -r --arg j "$job" 'select($j == "" or .name == $j)
        | "- [\(.name)](\(.url))" + (if (.steps | length) > 0 then ": " + (.steps | join(", ")) else "" end)' "$tmp/jobs.jsonl"
      echo
      echo "**Error tail** (last $ERROR_TAIL_LINES lines of the failed steps):"
      echo
      echo '```text'
      if [[ -n "$job" ]]; then
        awk -F'\t' -v j="$job" '$1 == j || index($0, "(failed-step log unavailable") == 1' "$tmp/log.txt" \
          | tail -n "$ERROR_TAIL_LINES" | tail -c 20000
      else
        tail -n "$ERROR_TAIL_LINES" "$tmp/log.txt" | tail -c 20000
      fi
      echo '```'
      echo
      marker red "$RUN_ID" "$head_sha"
    } > "$tmp/details.md"

    if [[ -n "${SWEEP_SKIP_FILED:-}" ]]; then
      # A person may have closed the Bug already: a run marked on a closed Bug of this title is filed.
      run_created="$(jq -r '.created_at' "$tmp/run.json")"
      retry_run gh api --paginate "repos/$TARGET/issues?state=closed&since=$run_created&per_page=100" \
        --jq '.[] | select(.pull_request | not) | {number, title, body: (.body // "")}' > "$tmp/closed.jsonl" \
        || die "Could not list the closed issues of $TARGET (token needs issues: read on it)."
      while IFS= read -r cn; do
        [[ -n "$cn" ]] || continue
        closed_body="$(jq -r --argjson n "$cn" 'select(.number == $n) | .body' "$tmp/closed.jsonl")"
        closed_comments="$(retry_run gh api --paginate "repos/$TARGET/issues/$cn/comments?per_page=100" --jq '.[].body')" \
          || die "Could not read the comments of $TARGET#$cn."
        if run_already_filed "$closed_body"$'\n'"$closed_comments" "$RUN_ID"; then
          actions+=(ignored); numbers+=("$cn")
          summary "Run $RUN_ID already filed on closed $TARGET#$cn: ignored."
          continue 2
        fi
      done < <(issues_with_title "$(jq -c '{number, title}' "$tmp/closed.jsonl")" "$title")
    fi

    existing="$(jq -r --arg t "$title" 'select(.title == $t) | .number' "$tmp/open.jsonl" | head -n 1)"
    if [[ -n "$existing" ]]; then
      if [[ -n "${SWEEP_SKIP_FILED:-}" ]]; then
        sweep_body="$(retry_run gh api "repos/$TARGET/issues/$existing" --jq '.body // ""')" \
          || die "Could not read $TARGET#$existing."
        sweep_comments="$(retry_run gh api --paginate "repos/$TARGET/issues/$existing/comments?per_page=100" --jq '.[].body')" \
          || die "Could not read the comments of $TARGET#$existing."
        if run_already_filed "$sweep_body"$'\n'"$sweep_comments" "$RUN_ID"; then
          actions+=(ignored); numbers+=("$existing")
          summary "Run $RUN_ID already filed on $TARGET#$existing: ignored."
          continue
        fi
      fi
      if [[ "$ON_REPEAT" == "ignore" ]]; then
        actions+=(ignored); numbers+=("$existing")
        summary "Red again, $TARGET#$existing already open: ignored (on-repeat: ignore)."
        continue
      fi
      { echo "Failed again."; echo; cat "$tmp/details.md"; } > "$tmp/comment.md"
      post_comment "$existing" "$tmp/comment.md"
      actions+=(commented); numbers+=("$existing")
      summary "Red again: commented on $TARGET#$existing."
      continue
    fi

    args=(-f "title=$title" -F "body=@$tmp/details.md")
    IFS=',' read -ra lbls <<< "$LABELS"
    for l in "${lbls[@]}"; do l="$(printf '%s' "$l" | xargs)"; [[ -n "$l" ]] && args+=(-f "labels[]=$l"); done
    IFS=',' read -ra asg <<< "$ASSIGNEES"
    for a in "${asg[@]}"; do a="$(printf '%s' "$a" | xargs)"; [[ -n "$a" ]] && args+=(-f "assignees[]=$a"); done
    created="$(retry_run gh api "repos/$TARGET/issues" "${args[@]}" --jq '"\(.number) \(.html_url)"')" \
      || die "Could not create the issue '$title' in $TARGET (token needs issues: write)."
    number="${created%% *}"; url="${created#* }"
    actions+=(created); numbers+=("$number")
    summary "Red: filed $TARGET#$number ($title)."

    if [[ -n "$ISSUE_TYPE" ]]; then
      if ! retry_run gh api -X PATCH "repos/$TARGET/issues/$number" -f "type=$ISSUE_TYPE" > /dev/null 2> "$tmp/type.err"; then
        type_failed+=("$number")
        echo "::warning::Could not set issue type '$ISSUE_TYPE' on $TARGET#$number: $(tail -n 2 "$tmp/type.err")"
      fi
    fi
    add_to_project "$url"
  done
else
  if [[ "$GROUP_BY" == "job" ]]; then
    re="$(title_regex "$TITLE_TEMPLATE" "$workflow" "$branch")"
    mapfile -t matches < <(jq -r --arg re "$re" 'select(.title | test($re)) | .number' "$tmp/open.jsonl")
  else
    title="$(render_title "$TITLE_TEMPLATE" "$workflow" "" "$branch")"
    mapfile -t matches < <(jq -r --arg t "$title" 'select(.title == $t) | .number' "$tmp/open.jsonl")
  fi

  for number in "${matches[@]}"; do
    [[ -n "$number" ]] || continue
    if [[ "$ON_GREEN" == "ignore" ]]; then
      actions+=(ignored); numbers+=("$number"); continue
    fi
    body="$(retry_run gh api "repos/$TARGET/issues/$number" --jq '.body // ""')" \
      || die "Could not read $TARGET#$number."
    comments="$(retry_run gh api --paginate "repos/$TARGET/issues/$number/comments?per_page=100" --jq '.[].body')" \
      || die "Could not read the comments of $TARGET#$number."
    history="$body"$'\n'"$comments"

    # Events come in completion order: a green run created before the Bug's last
    # red run says nothing about the pipeline now, so it leaves the Bug alone.
    red_run="$(last_red_run "$history")"
    if [[ -n "$red_run" ]]; then
      if ! retry_run gh api "repos/$RUN_REPO/actions/runs/$red_run" \
          --jq '{id, workflow_id, run_number, created_at}' > "$tmp/red-run.json" 2> "$tmp/red-run.err"; then
        # 404: the red run was deleted, so it can't be newer; anything else is no answer.
        [[ "$(label_probe_decision "$(cat "$tmp/red-run.err")")" == "create" ]] \
          || die "Could not read run $red_run of $RUN_REPO (the last red run on $TARGET#$number; token needs actions: read): $(tail -n 2 "$tmp/red-run.err")"
        echo "::notice::Run $red_run, the last red run on $TARGET#$number, no longer exists (404): not compared."
        printf '{}' > "$tmp/red-run.json"
      fi
      if [[ "$(cat "$tmp/red-run.json")" != "{}" ]] && green_is_older "$(jq -c '{id, workflow_id, run_number, created_at}' "$tmp/run.json")" "$(cat "$tmp/red-run.json")"; then
        echo "::notice::Run $RUN_ID ($workflow) is older than run $red_run, the last red run on $TARGET#$number: it finished later but started earlier, so it says nothing about the pipeline now and $TARGET#$number is left open."
        actions+=(ignored); numbers+=("$number")
        summary "Green: run $RUN_ID is older than run $red_run, the last red run on $TARGET#$number: left open."
        continue
      fi
    fi

    last="$(last_marker "$history")"
    green_marker="$(marker green "$RUN_ID" "$head_sha")"

    fixed_by=""
    if [[ "$ON_GREEN" == "close-if-fixed" || "$ON_GREEN" == "close-flaky" ]]; then
      # From the first red run, so a referencing commit that stayed red still counts.
      red_sha="$(first_red_sha "$history")"
      if [[ -n "$red_sha" && "$red_sha" != "$head_sha" ]]; then
        retry_run gh api --paginate "repos/$RUN_REPO/compare/$red_sha...$head_sha" \
          --jq '.commits[] | {sha, message: .commit.message}' > "$tmp/commits.jsonl" \
          || die "Could not compare $red_sha...$head_sha in $RUN_REPO."
        while IFS= read -r c; do
          msg="$(jq -r '.message' <<< "$c")"
          if references_issue "$msg" "$number" "$TARGET" "$same_repo"; then
            fixed_by="$(jq -r '.sha' <<< "$c")"
          fi
        done < "$tmp/commits.jsonl"
      fi
    fi

    if [[ "$ON_GREEN" == "close-flaky" && -z "$fixed_by" ]]; then
      flaky_comment "$head_sha" "$run_url" "$green_marker" > "$tmp/comment.md"
      post_comment "$number" "$tmp/comment.md"
      # Read the label first: exists -> go on; 404 -> create it; anything else fails loudly.
      if ! retry_run gh api "repos/$TARGET/labels/flaky" > /dev/null 2> "$tmp/label.err"; then
        [[ "$(label_probe_decision "$(cat "$tmp/label.err")")" == "create" ]] \
          || die "Could not read the flaky label of $TARGET: $(tail -n 2 "$tmp/label.err")"
        if ! retry_run gh api "repos/$TARGET/labels" -f name=flaky -f color=fbca04 \
            -f description="Went green without a fix commit" > /dev/null 2> "$tmp/label.err"; then
          # A 422 already_exists is a race with another run: fine.
          grep -qi 'already_exists' "$tmp/label.err" \
            || die "Could not create the flaky label in $TARGET (token needs issues: write): $(tail -n 2 "$tmp/label.err")"
        fi
      fi
      retry_run gh api "repos/$TARGET/issues/$number/labels" -f "labels[]=flaky" > /dev/null \
        || die "Could not add the flaky label to $TARGET#$number."
      retry_run gh api -X PATCH "repos/$TARGET/issues/$number" -f state=closed -f state_reason=completed > /dev/null \
        || die "Could not close $TARGET#$number."
      actions+=(closed); numbers+=("$number")
      summary "Green: closed $TARGET#$number as flaky (no fix commit)."
      continue
    fi

    if [[ "$ON_GREEN" == "close" || -n "$fixed_by" ]]; then
      if [[ -n "$fixed_by" ]]; then
        printf 'Green again in %s, with %s referencing this issue: closing.\n\n%s\n' "$run_url" "$fixed_by" "$green_marker" > "$tmp/comment.md"
      else
        printf 'Green again in %s: closing.\n\n%s\n' "$run_url" "$green_marker" > "$tmp/comment.md"
      fi
      post_comment "$number" "$tmp/comment.md"
      retry_run gh api -X PATCH "repos/$TARGET/issues/$number" -f state=closed -f state_reason=completed > /dev/null \
        || die "Could not close $TARGET#$number."
      actions+=(closed); numbers+=("$number")
      summary "Green: closed $TARGET#$number."
      continue
    fi

    if [[ "$last" == green* ]]; then
      actions+=(ignored); numbers+=("$number")
      summary "Green: $TARGET#$number already says green again since its last red run."
      continue
    fi
    if [[ "$ON_GREEN" == "close-if-fixed" ]]; then
      printf 'Green again in %s, but no commit since the last red run references this issue: left open (a flaky pass?). A fix commit naming it closes it on its first green run.\n\n%s\n' "$run_url" "$green_marker" > "$tmp/comment.md"
    else
      printf 'Green again in %s.\n\n%s\n' "$run_url" "$green_marker" > "$tmp/comment.md"
    fi
    post_comment "$number" "$tmp/comment.md"
    actions+=(commented); numbers+=("$number")
    summary "Green: commented on $TARGET#$number."
  done
  (( ${#actions[@]} )) || summary "Green: no open pipeline Bug for $workflow."
fi

{
  echo "action=$(IFS=','; echo "${actions[*]:-skipped}")"
  echo "issue-numbers=$(IFS=','; echo "${numbers[*]:-}")"
} >> "$GITHUB_OUTPUT"

# A startup_failure run has no failed-step log to read: that is expected, not a failure.
if [[ "$state" == "red" && -n "$log_failed" && "$conclusion" != "startup_failure" ]]; then
  echo "::error::Reported run $RUN_ID without its failed-step log: $log_failed"
  (( ${#type_failed[@]} )) || exit 1
fi
if (( ${#type_failed[@]} )); then
  die "Filed issue(s) ${type_failed[*]} in $TARGET without the '$ISSUE_TYPE' type: pass a token allowed to set issue types (issues: write in an organization repo), or set issue-type to empty."
fi

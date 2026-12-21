#!/usr/bin/env bash
# issue-helpers.sh — GitHub issue helpers shared by file-pipeline-bug and
# file-sonar-findings. Source it after shared/retry.sh; the caller defines
# die() and sets PROJECT, PROJECT_TOKEN and PROJECT_STATUS for add_to_project.

# post_comment <repo> <number> <body-file>
post_comment() {
  retry_run gh api "repos/$1/issues/$2/comments" -F "body=@$3" > /dev/null \
    || die "Could not comment on $1#$2 (token needs issues: write)."
}

# add_to_project <issue-url>
add_to_project() {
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

#!/usr/bin/env bash
# lib.sh — pure helpers for file-pipeline-bug (no network), sourced by file.sh
# and by test.sh.

# render_title <template> <workflow> <job> <branch>
render_title() {
  local t="$1"
  t="${t//\{workflow\}/$2}"
  t="${t//\{job\}/$3}"
  t="${t//\{branch\}/$4}"
  printf '%s' "$t"
}

# title_regex <template> <workflow> <branch>: an anchored ERE matching every
# title the template renders for this workflow and branch, whatever the job.
title_regex() {
  local rest part out="" sep=""
  rest="$(render_title "$1" "$2" '{job}' "$3")"
  while :; do
    part="${rest%%\{job\}*}"
    out="$out$sep$(printf '%s' "$part" | sed 's/[][\.^$*+?(){}|\\/]/\\&/g')"
    sep='.+'
    [[ "$rest" == *'{job}'* ]] || break
    rest="${rest#*\{job\}}"
  done
  printf '^%s$' "$out"
}

# references_issue <message> <issue-number> <issue-repo> <same-repo: 1|0>
# True when a commit message references the issue: a bare #N (only when the
# commit lives in the issue's repo), owner/repo#N, or the issue URL.
references_issue() {
  local msg="$1" num="$2" repo="$3" same="$4" r
  r="$(printf '%s' "$repo" | sed 's/[][\.^$*+?(){}|\\/]/\\&/g')"
  if printf '%s' "$msg" | grep -qiE "(^|[^[:alnum:]_/.-])${r}#${num}([^0-9]|$)"; then return 0; fi
  if printf '%s' "$msg" | grep -qiE "github\.com/${r}/issues/${num}([^0-9]|$)"; then return 0; fi
  if [[ "$same" == "1" ]] && printf '%s' "$msg" | grep -qE "(^|[^[:alnum:]_/.-])#${num}([^0-9]|$)"; then return 0; fi
  return 1
}

# marker <state: red|green> <run-id> <sha>: the hidden line every body and
# comment of this action carries, so the next run knows the last red sha.
marker() {
  printf '<!-- pipeline-bug state=%s run=%s sha=%s -->' "$1" "$2" "$3"
}

# last_marker <text>: prints "state run sha" of the last marker in the text.
last_marker() {
  printf '%s' "$1" | grep -oE '<!-- pipeline-bug state=(red|green) run=[0-9]+ sha=[0-9a-f]+ -->' \
    | tail -n 1 | sed -E 's/.*state=([a-z]+) run=([0-9]+) sha=([0-9a-f]+).*/\1 \2 \3/'
}

# last_red_sha <text>: the sha of the last red marker in the text.
last_red_sha() {
  printf '%s' "$1" | grep -oE '<!-- pipeline-bug state=red run=[0-9]+ sha=[0-9a-f]+ -->' \
    | tail -n 1 | sed -E 's/.*sha=([0-9a-f]+).*/\1/'
}

# first_red_sha <text>: the sha of the first red marker in the text (the run that opened the issue).
first_red_sha() {
  printf '%s' "$1" | grep -oE '<!-- pipeline-bug state=red run=[0-9]+ sha=[0-9a-f]+ -->' \
    | head -n 1 | sed -E 's/.*sha=([0-9a-f]+).*/\1/'
}

# flaky_comment <sha> <run-url> <green-marker>: the comment that closes a Bug
# whose workflow went green without a fix commit.
flaky_comment() {
  printf 'Green again in %s: went green on %s without a fix commit, so closing as flaky (labelled `flaky`).\n\n%s\n' "$2" "$1" "$3"
}

# label_probe_decision <gh-stderr>: after a failed label read, "create" when it
# was a 404 (the label is missing), else "fail" (403, 5xx, network: not an answer).
label_probe_decision() {
  if printf '%s' "$1" | grep -qiE 'HTTP 404|Not Found'; then echo create; else echo fail; fi
}

# sweep_select <runs-jsonl> <cutoff-iso> <branches-csv> <workflows-csv>: prints the
# ids of the startup_failure runs that are the LATEST completed run of their
# workflow and branch (a later success or red run supersedes them: that one is
# reported by workflow_run or already filed, and a closed Bug must not reopen),
# created at or after the cutoff, on one of the branches, of one of the
# workflows (empty workflows: any). Input lines are completed runs
# {id, name, conclusion, head_branch, created_at}.
sweep_select() {
  jq -rs --arg cutoff "$2" --arg branches "$3" --arg wfs "$4" '
    ($branches | split(",") | map(gsub("^\\s+|\\s+$"; ""))) as $b
    | ($wfs | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $w
    | map(select(.created_at >= $cutoff
                 and (.head_branch as $h | any($b[]; . == $h))
                 and (($w | length) == 0 or (.name as $n | any($w[]; . == $n)))))
    | group_by([.name, .head_branch])
    | map(sort_by([.created_at, .id]) | last)
    | .[] | select(.conclusion == "startup_failure") | .id' <<< "$1" | tr -d '\r'
}

# run_already_filed <text> <run-id>: true when the issue text (body and
# comments) already carries a marker for this run, so a repeat sweep adds nothing.
run_already_filed() {
  printf '%s' "$1" | grep -qE "<!-- pipeline-bug state=red run=$2 sha="
}

# issues_with_title <issues-jsonl> <title>: numbers of the issues ({number, title})
# whose title is exactly <title>.
issues_with_title() {
  jq -r --arg t "$2" 'select(.title == $t) | .number' <<< "$1" | tr -d '\r'
}

# dispatch_fix <workflow-repo> <workflow> <ref> <fix-repo> <issue-number>: starts the fix run
# for a new Bug by dispatching <workflow> in <workflow-repo> with inputs repo=<fix-repo> and
# issue=<issue-number>. Non-zero when the dispatch is refused (the caller fails the step).
dispatch_fix() {
  retry_run gh api -X POST "repos/$1/actions/workflows/$2/dispatches" \
    -f "ref=$3" -f "inputs[repo]=$4" -f "inputs[issue]=$5" > /dev/null
}

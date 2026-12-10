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

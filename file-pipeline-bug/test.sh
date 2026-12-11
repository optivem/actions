#!/usr/bin/env bash
# test.sh — unit tests for file-pipeline-bug/lib.sh (no network).
#   bash file-pipeline-bug/test.sh
set -euo pipefail

# shellcheck source=./lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

fails=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
expect_eq() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }
expect_ref() { if references_issue "$2" "$3" "$4" "$5"; then ok "$1"; else bad "$1"; fi; }
expect_noref() { if references_issue "$2" "$3" "$4" "$5"; then bad "$1"; else ok "$1"; fi; }

expect_eq "title: workflow" "$(render_title 'Pipeline red: {workflow}' 'commit-stage' 'build' 'main')" 'Pipeline red: commit-stage'
expect_eq "title: job and branch" "$(render_title '{workflow} / {job} ({branch})' 'ci' 'test' 'main')" 'ci / test (main)'

re="$(title_regex 'Pipeline red: {workflow} / {job}' 'ci (x)' 'main')"
if [[ 'Pipeline red: ci (x) / build' =~ $re ]]; then ok "regex: matches any job"; else bad "regex: matches any job ($re)"; fi
if [[ 'Pipeline red: ci (x)' =~ $re ]]; then bad "regex: needs a job"; else ok "regex: needs a job"; fi
if [[ 'Pipeline red: other / build' =~ $re ]]; then bad "regex: other workflow"; else ok "regex: other workflow"; fi

expect_ref   "ref: bare #N, same repo"        "Fix the build (#12)"                 12 optivem/greeter 1
expect_noref "ref: bare #N, other repo"       "Fix the build (#12)"                 12 optivem/greeter 0
expect_ref   "ref: owner/repo#N"              "Fix (optivem/greeter#12)"            12 optivem/greeter 0
expect_ref   "ref: owner/repo#N, any case"    "Fix (Optivem/Greeter#12)"            12 optivem/greeter 0
expect_ref   "ref: issue URL"                 "See https://github.com/optivem/greeter/issues/12" 12 optivem/greeter 0
expect_noref "ref: #120 is not #12"           "Fix (#120)"                          12 optivem/greeter 1
expect_noref "ref: other repo#12"             "Fix (optivem/shop#12)"               12 optivem/greeter 1
expect_noref "ref: none"                      "Tidy the README"                     12 optivem/greeter 1
expect_ref   "ref: in the body line"          $'Fix CRLF\n\nCloses #12'             12 optivem/greeter 1

history="$(marker red 1 aaa)"$'\nFailed again.\n'"$(marker red 2 bbb)"$'\n'"$(marker green 3 ccc)"
expect_eq "marker: last" "$(last_marker "$history")" "green 3 ccc"
expect_eq "marker: last red sha" "$(last_red_sha "$history")" "bbb"
expect_eq "marker: first red sha" "$(first_red_sha "$history")" "aaa"
expect_eq "marker: none" "$(last_marker 'no markers here')" ""

expect_eq "flaky comment: wording" "$(flaky_comment abc123 https://x/run/1 '<!-- m -->' | head -n 1)" 'Green again in https://x/run/1: went green on abc123 without a fix commit, so closing as flaky (labelled `flaky`).'

expect_eq "label probe: 404 creates" "$(label_probe_decision 'gh: Not Found (HTTP 404)')" create
expect_eq "label probe: 403 fails" "$(label_probe_decision 'gh: Forbidden (HTTP 403)')" fail
expect_eq "label probe: 502 fails" "$(label_probe_decision 'gh: Bad Gateway (HTTP 502)')" fail

runs='{"id":1,"name":"acceptance-stage","conclusion":"startup_failure","head_branch":"main","created_at":"2026-12-10T10:00:00Z"}
{"id":2,"name":"acceptance-stage","conclusion":"startup_failure","head_branch":"main","created_at":"2026-12-08T10:00:00Z"}
{"id":3,"name":"acceptance-stage","conclusion":"failure","head_branch":"main","created_at":"2026-12-10T09:00:00Z"}
{"id":4,"name":"acceptance-stage","conclusion":"startup_failure","head_branch":"feature","created_at":"2026-12-10T10:00:00Z"}
{"id":5,"name":"other","conclusion":"startup_failure","head_branch":"main","created_at":"2026-12-10T11:00:00Z"}'
expect_eq "sweep: latest startup_failure per workflow on main" "$(sweep_select "$runs" 2026-12-09T12:00:00Z main '' | tr '\n' ' ')" "1 5 "
expect_eq "sweep: watched workflow only" "$(sweep_select "$runs" 2026-12-09T12:00:00Z main 'acceptance-stage, commit-stage' | tr '\n' ' ')" "1 "
expect_eq "sweep: an older startup_failure is superseded by a later run" "$(sweep_select "$runs" 2026-12-07T00:00:00Z main acceptance-stage | tr '\n' ' ')" "1 "
expect_eq "sweep: none" "$(sweep_select "$runs" 2026-12-11T00:00:00Z main '')" ""
runs_green="$runs"$'\n''{"id":6,"name":"acceptance-stage","conclusion":"success","head_branch":"main","created_at":"2026-12-10T12:00:00Z"}'
expect_eq "sweep: a later success supersedes the startup_failure" "$(sweep_select "$runs_green" 2026-12-09T12:00:00Z main '' | tr '\n' ' ')" "5 "
runs_red="$runs"$'\n''{"id":7,"name":"acceptance-stage","conclusion":"failure","head_branch":"main","created_at":"2026-12-10T12:00:00Z"}'
expect_eq "sweep: a later red run supersedes the startup_failure" "$(sweep_select "$runs_red" 2026-12-09T12:00:00Z main acceptance-stage)" ""

runs_sub='{"id":8,"name":"stage","conclusion":"startup_failure","head_branch":"main-old","created_at":"2026-12-10T10:00:00Z"}'
expect_eq "sweep: workflow name is matched exactly" "$(sweep_select "$runs_sub" 2026-12-09T12:00:00Z main-old commit-stage)" ""
expect_eq "sweep: branch is matched exactly" "$(sweep_select "$runs_sub" 2026-12-09T12:00:00Z main stage)" ""
expect_eq "sweep: exact name and branch match" "$(sweep_select "$runs_sub" 2026-12-09T12:00:00Z main-old stage)" "8"

issues='{"number":10,"title":"Pipeline red: ci"}
{"number":11,"title":"Pipeline red: ci / build"}
{"number":12,"title":"Pipeline red: ci"}'
expect_eq "issues with title: exact" "$(issues_with_title "$issues" 'Pipeline red: ci' | tr '\n' ' ')" "10 12 "

history="$(marker red 77 aaa)"
if run_already_filed "$history" 77; then ok "filed: same run"; else bad "filed: same run"; fi
if run_already_filed "$history" 7; then bad "filed: run 7 is not 77"; else ok "filed: run 7 is not 77"; fi

# dispatch_fix: the request it sends, and a refused dispatch returns non-zero.
retry_run() { "$@"; }
gh() { dispatch_calls+=("$*"); [[ "${GH_FAIL:-0}" != 1 ]]; }
dispatch_calls=()
if dispatch_fix optivem/home fix.yml main optivem/shop 7; then ok "dispatch: succeeds"; else bad "dispatch: succeeds"; fi
expect_eq "dispatch: request" "${dispatch_calls[0]}" 'api -X POST repos/optivem/home/actions/workflows/fix.yml/dispatches -f ref=main -f inputs[repo]=optivem/shop -f inputs[issue]=7'
if GH_FAIL=1 dispatch_fix optivem/home fix.yml main optivem/shop 7; then bad "dispatch: failure is reported"; else ok "dispatch: failure is reported"; fi
unset -f gh

if (( fails )); then echo "$fails test(s) failed"; exit 1; fi
echo "all tests passed"

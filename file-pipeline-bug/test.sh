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

expect_eq "title: file" "$(render_title 'Pipeline red: {file}' 'gh Acceptance Stage' '' 'main' 'gh-acceptance-stage.yml')" 'Pipeline red: gh-acceptance-stage.yml'
expect_eq "file: path" "$(workflow_file '.github/workflows/gh-acceptance-stage.yml')" 'gh-acceptance-stage.yml'
expect_eq "file: path with ref" "$(workflow_file '.github/workflows/ci.yml@refs/heads/main')" 'ci.yml'
expect_eq "legacy: {file} becomes {workflow}" "$(legacy_template 'Pipeline red: {file}')" 'Pipeline red: {workflow}'
expect_eq "legacy: none without {file}" "$(legacy_template 'Pipeline red: {workflow}')" ''
legacy="$(render_title "$(legacy_template 'Pipeline red: {file}')" 'gh Acceptance Stage' '' 'main')"
expect_eq "legacy: old-style title found among open Bugs" "$(issues_with_title '{"number":5,"title":"Pipeline red: gh Acceptance Stage"}' "$legacy")" "5"
re="$(title_regex 'Pipeline red: {file} / {job}' 'x' 'main' 'ci.yml')"
if [[ 'Pipeline red: ci.yml / build' =~ $re ]]; then ok "regex: {file} with job"; else bad "regex: {file} with job ($re)"; fi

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
expect_eq "marker: first red sha" "$(first_red_sha "$history")" "aaa"
expect_eq "marker: none" "$(last_marker 'no markers here')" ""
# Assigned under `set -euo pipefail` (as file.sh does), no marker must not end the script.
none_first="$(first_red_sha 'no markers here')"
none_marker="$(last_marker 'no markers here')"
expect_eq "marker: none, assigned under set -e" "$none_first|$none_marker" "|"

expect_eq "flaky comment: wording" "$(flaky_comment abc123 https://x/run/1 '<!-- m -->' | head -n 1)" 'Green again in https://x/run/1: went green on abc123 without a fix commit, so closing as flaky (labelled `flaky`).'

if is_not_found 'gh: Not Found (HTTP 404)'; then ok "not found: 404"; else bad "not found: 404"; fi
if is_not_found 'gh: Forbidden (HTTP 403)'; then bad "not found: 403 is not a 404"; else ok "not found: 403 is not a 404"; fi
if is_not_found 'gh: Bad Gateway (HTTP 502)'; then bad "not found: 502 is not a 404"; else ok "not found: 502 is not a 404"; fi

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

# Out of order (optivem/actions#28): run 177 started first and went green, run 178
# started later and went red, but 177 completed last. Its green must not touch the Bug.
history="$(marker red 49781566753 c68d45b)"
expect_eq "last red run: id from the marker" "$(last_red_run "$history")" "49781566753"
expect_eq "last red run: none" "$(last_red_run 'no markers here')" ""
red_run='{"id":49781566753,"workflow_id":9,"run_number":178,"created_at":"2026-12-16T11:03:47Z"}'
green_177='{"id":49781167136,"workflow_id":9,"run_number":177,"created_at":"2026-12-16T11:01:34Z"}'
green_179='{"id":49781999999,"workflow_id":9,"run_number":179,"created_at":"2026-12-16T11:05:00Z"}'
green_rerun='{"id":49781566753,"workflow_id":9,"run_number":178,"created_at":"2026-12-16T11:03:47Z"}'
other_wf_old='{"id":1,"workflow_id":5,"run_number":900,"created_at":"2026-12-16T11:00:00Z"}'
other_wf_new='{"id":2,"workflow_id":5,"run_number":1,"created_at":"2026-12-16T11:10:00Z"}'
if green_is_older "$green_177" "$red_run"; then ok "order: green started first, completed last is older"; else bad "order: green started first, completed last is older"; fi
if green_is_older "$green_179" "$red_run"; then bad "order: a later green run is not older"; else ok "order: a later green run is not older"; fi
if green_is_older "$green_rerun" "$red_run"; then bad "order: a re-run of the red run is not older"; else ok "order: a re-run of the red run is not older"; fi
if green_is_older "$other_wf_old" "$red_run"; then ok "order: other workflow, earlier created_at is older"; else bad "order: other workflow, earlier created_at is older"; fi
if green_is_older "$other_wf_new" "$red_run"; then bad "order: other workflow, later created_at is not older"; else ok "order: other workflow, later created_at is not older"; fi

if (( fails )); then echo "$fails test(s) failed"; exit 1; fi
echo "all tests passed"

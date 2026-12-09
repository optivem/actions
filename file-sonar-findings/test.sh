#!/usr/bin/env bash
# test.sh — tests for file-sonar-findings (no network): the pure helpers in
# lib.sh, then file.sh end to end against stub curl and gh commands.
#   bash file-sonar-findings/test.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./lib.sh
source "$here/lib.sh"

fails=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
expect_eq() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# --- lib.sh ---------------------------------------------------------------

expect_eq "title" "$(render_title 'SonarCloud: {project}' 'optivem_shop')" 'SonarCloud: optivem_shop'
expect_eq "rank: blocker" "$(severity_rank blocker)" 4
expect_eq "rank: unknown" "$(severity_rank HUGE)" ''

page1='{"paging":{"total":3},"issues":[
 {"key":"K1","severity":"MINOR","rule":"java:S100","component":"p:src/A.java","line":3,"message":"Rename it"},
 {"key":"K2","severity":"BLOCKER","rule":"java:S200","component":"p:src/My File.java","line":9,"message":"Bad\nthing ```x```"},
 {"key":"K3","severity":"INFO","rule":"java:S300","component":"p","message":"Project level"}]}'
expect_eq "findings: all, most severe first" "$(findings_from_json p INFO <<< "$page1")" \
"K2 BLOCKER java:S200 src/My%20File.java:9 Bad thing '''x'''
K1 MINOR java:S100 src/A.java:3 Rename it
K3 INFO java:S300 (project) Project level"
expect_eq "findings: floor MINOR" "$(findings_from_json p MINOR <<< "$page1" | cut -d' ' -f1 | tr '\n' ' ')" 'K2 K1 '
expect_eq "findings: two pages" "$(printf '%s\n%s' '{"issues":[{"key":"A","severity":"MAJOR","rule":"r","component":"p:f","line":1,"message":"m"}]}' '{"issues":[{"key":"B","severity":"MAJOR","rule":"r","component":"p:f","line":2,"message":"m"}]}' | findings_from_json p INFO | cut -d' ' -f1 | tr '\n' ' ')" 'A B '
expect_eq "findings: none" "$(findings_from_json p INFO <<< '{"issues":[]}')" ''

body=$'## Findings\r\n\r\n'"$BEGIN_MARK"$'\r\n```text\r\nK1 MINOR java:S100 src/A.java:3 Rename it\r\n```\r\n'"$END_MARK"$'\r\n'
expect_eq "body: findings back (CRLF)" "$(findings_from_body "$body")" 'K1 MINOR java:S100 src/A.java:3 Rename it'
expect_eq "body: no markers" "$(findings_from_body 'free text')" ''

printf '%s\n' 'K1 MAJOR r1 a.sh:10 one' 'K2 MAJOR r2 b.sh:5 two' 'K3 MINOR r3 c.sh:7 three' 'K4 MINOR r4 d.sh:1 four' > "$work/prev"
printf '%s\n' 'K1 MAJOR r1 a.sh:10 one' 'X2 MAJOR r2 b.sh:5 two' 'X3 MINOR r3 c.sh:9 three' 'K5 INFO r5 e.sh:2 five' > "$work/cur"
expect_eq "diff: key, re-keyed, moved line, new, gone" "$(diff_findings "$work/prev" "$work/cur")" \
$'new\tK5 INFO r5 e.sh:2 five\ngone\tK4 MINOR r4 d.sh:1 four'
printf '%s\n' 'K1 MAJOR r1 a.sh:1 x' > "$work/prev"
printf '%s\n' 'X1 MAJOR r1 a.sh:1 x' 'X2 MAJOR r1 a.sh:8 x' > "$work/cur"
expect_eq "diff: one match per finding" "$(diff_findings "$work/prev" "$work/cur")" $'new\tX2 MAJOR r1 a.sh:8 x'
printf '%s\n' 'K1 MAJOR r1 a.sh:1 x' > "$work/prev"
printf '%s\n' 'X1 MAJOR r9 a.sh:1 x' > "$work/cur"
expect_eq "diff: other rule is not a match" "$(diff_findings "$work/prev" "$work/cur" | cut -f1 | tr '\n' ' ')" 'new gone '
: > "$work/empty"
expect_eq "diff: first listing" "$(diff_findings "$work/empty" "$work/cur" | cut -f1)" 'new'

expect_eq "epoch: +0100" "$(iso_epoch '2026-12-01T10:00:00+0100')" "$(iso_epoch '2026-12-01T09:00:00Z')"
expect_eq "epoch: -05:30" "$(iso_epoch '2026-12-01T00:00:00-05:30')" "$(iso_epoch '2026-12-01T05:30:00Z')"
expect_eq "age: 10 days" "$(age_days '2026-11-21T09:00:00+0000' "$(iso_epoch '2026-12-01T10:00:00Z')")" 10

printf '%s\n' 'a BLOCKER r1 x:1 m' 'b MAJOR r1 x:2 m' 'c MAJOR r2 y:1 m' > "$work/counts"
expect_eq "counts" "$(counts "$work/counts")" $'By severity: 1 BLOCKER, 2 MAJOR\nTop rules: r1 (2), r2 (1)'

# --- file.sh against stubs -------------------------------------------------
# The stub curl answers from $FIX/<analyses|issues>.json with $FIX/<name>.code
# (default 200); the stub gh logs each call and answers from $FIX/gh-*.

stubs="$work/bin"; mkdir -p "$stubs"
cat > "$stubs/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
while (( $# )); do case "$1" in -o) out="$2"; shift 2 ;; -K|-w|--max-time) shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
echo "$url" >> "$FIX/curl.log"
case "$url" in *project_analyses*) name=analyses ;; *issues/search*) name=issues ;; *) name=other ;; esac
[[ -f "$FIX/$name.json" ]] && cp "$FIX/$name.json" "$out" || echo '{}' > "$out"
printf '%s' "$(cat "$FIX/$name.code" 2>/dev/null || echo 200)"
EOF
cat > "$stubs/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FIX/gh.log"
for a in "$@"; do [[ "$a" == body=@* ]] && cp "${a#body=@}" "$FIX/posted-$(wc -l < "$FIX/gh.log" | tr -d ' ').md"; done
case "$*" in
  *"issues?state=open"*) cat "$FIX/gh-open.jsonl" 2>/dev/null; exit 0 ;;
  "api repos/o/r/issues -f title="*) echo "7 https://github.com/o/r/issues/7" ;;
  "api repos/o/r/issues/5 --jq .body // \"\"") cat "$FIX/gh-body.md" ;;
esac
exit 0
EOF
chmod +x "$stubs/curl" "$stubs/gh"

analysis_now="$(date -u +%Y-%m-%dT%H:%M:%S+0000)"
run_action() { # <case-name>: runs file.sh with $FIX set up; sets rc, out
  export FIX="$work/$1"
  : > "$FIX/gh.log"; : > "$FIX/out"
  set +e
  out="$(PATH="$stubs:$PATH" RETRY_DISABLE=1 GITHUB_ACTION_PATH="$here" GITHUB_OUTPUT="$FIX/out" GITHUB_STEP_SUMMARY="$FIX/summary" \
    PROJECT_KEYS="p" SONAR_TOKEN="s3cret" SONAR_URL="https://sonar.test/" REPOSITORY="o/r" MIN_SEVERITY="info" STALE_DAYS=30 \
    MAX_FINDINGS=250 TITLE_TEMPLATE='SonarCloud: {project}' LABELS="P3" ISSUE_TYPE="Task" ASSIGNEES="" PROJECT="" \
    PROJECT_STATUS="" PROJECT_TOKEN="" bash "$here/file.sh" 2>&1)"
  rc=$?
  set -e
}
fixture() { # <case-name> <issues-json> [<open-jsonl>] [<analysis-date>]
  mkdir -p "$work/$1"
  printf '{"analyses":[{"date":"%s"}]}' "${4:-$analysis_now}" > "$work/$1/analyses.json"
  printf '%s' "$2" > "$work/$1/issues.json"
  printf '%s\n' "${3:-}" | grep -v '^$' > "$work/$1/gh-open.jsonl" || true
}
expect_out() { if grep -qx "$3" "$work/$2/out"; then ok "$1"; else bad "$1: no '$3' in outputs: $(tr '\n' ' ' < "$work/$2/out") / $out"; fi; }
expect_log() { if grep -qF -- "$3" "$work/$2/gh.log"; then ok "$1"; else bad "$1: no '$3' in gh calls: $(tr '\n' '|' < "$work/$2/gh.log")"; fi; }
expect_nolog() { if grep -qF -- "$3" "$work/$2/gh.log"; then bad "$1: unexpected '$3' in gh calls"; else ok "$1"; fi; }
expect_fail() { if (( rc != 0 )) && grep -q "::error::.*$2" <<< "$out"; then ok "$1"; else bad "$1: rc=$rc, no ::error:: matching '$2': $out"; fi; }

# New findings, no open issue: created with labels and type.
fixture create "$page1"
run_action create
expect_out "create: action" create 'action=created'
expect_out "create: number" create 'issue-numbers=7'
expect_log "create: title and label" create 'title=SonarCloud: p'
expect_log "create: issue type" create 'type=Task'
created_body="$(cat "$work"/create/posted-*.md)"
expect_eq "create: body lists the findings" "$(findings_from_body "$created_body" | cut -d' ' -f1 | tr '\n' ' ')" 'K2 K1 K3 '
if grep -q s3cret "$work/create/curl.log"; then bad "create: token on the curl command line"; else ok "create: token not on the command line"; fi

# The same findings re-keyed by SonarCloud: body refreshed, no comment.
rekeyed="$(sed 's/"K1"/"N1"/; s/"K2"/"N2"/' <<< "$page1")"
fixture rekey "$rekeyed" '{"number":5,"title":"SonarCloud: p"}'
cp "$work/create/posted-"*.md "$work/rekey/gh-body.md"
run_action rekey
expect_out "rekey: refreshed" rekey 'action=refreshed'
expect_nolog "rekey: no comment" rekey 'issues/5/comments'
expect_log "rekey: body rewritten" rekey '-X PATCH repos/o/r/issues/5 -F body=@'

# The same analysis again: nothing to do.
fixture same "$page1" '{"number":5,"title":"SonarCloud: p"}'
cp "$work/create/posted-"*.md "$work/same/gh-body.md"
run_action same
expect_out "same: unchanged" same 'action=unchanged'
expect_nolog "same: no edit" same 'PATCH'

# One finding fixed, one new: body updated and a comment.
changed="$(sed 's/"K3","severity":"INFO","rule":"java:S300"/"K9","severity":"MAJOR","rule":"java:S900"/' <<< "$page1")"
fixture change "$changed" '{"number":5,"title":"SonarCloud: p"}'
cp "$work/create/posted-"*.md "$work/change/gh-body.md"
run_action change
expect_out "change: updated" change 'action=updated'
expect_log "change: commented" change 'api repos/o/r/issues/5/comments'
if grep -q 'K9 MAJOR java:S900' "$work"/change/posted-*.md && grep -q 'K3 INFO java:S300' "$work"/change/posted-*.md; then ok "change: comment names new and gone"; else bad "change: comment names new and gone"; fi

# A clean analysis closes the open issue.
fixture clean '{"paging":{"total":0},"issues":[]}' '{"number":5,"title":"SonarCloud: p"}'
run_action clean
expect_out "clean: closed" clean 'action=closed'
expect_log "clean: close call" clean 'state=closed'

# Clean and no issue: nothing filed.
fixture none '{"paging":{"total":0},"issues":[]}'
run_action none
expect_out "none: clean" none 'action=clean'
expect_nolog "none: no issue call" none 'title='

# Stale analysis: a warning and the stale-projects output.
fixture stale '{"issues":[]}' '' '2026-01-01T00:00:00+0000'
run_action stale
expect_out "stale: output" stale 'stale-projects=p'
if grep -q '::warning::.*last analysed' <<< "$out"; then ok "stale: warning"; else bad "stale: warning: $out"; fi

# Auth and API errors fail loudly, never "no findings".
fixture auth '{"errors":[]}' '{"number":5,"title":"SonarCloud: p"}'
echo 401 > "$work/auth/issues.code"
run_action auth
expect_fail "auth: 401 fails" 'HTTP 401'
expect_nolog "auth: issue not closed" auth 'state=closed'
fixture forbidden '{}'
echo 403 > "$work/forbidden/analyses.code"
run_action forbidden
expect_fail "auth: 403 fails" 'HTTP 403'
fixture missing '{}'
echo 404 > "$work/missing/analyses.code"
run_action missing
expect_fail "api: unknown project fails" 'HTTP 404'
fixture server '{}'
echo 500 > "$work/server/issues.code"
run_action server
expect_fail "api: 5xx fails" 'HTTP 500'
fixture malformed 'not json'
run_action malformed
expect_fail "api: malformed answer fails" 'malformed JSON'
fixture never '{"issues":[]}'
echo '{"analyses":[]}' > "$work/never/analyses.json"
run_action never
expect_fail "api: never analysed fails" 'no analysis yet'

if (( fails )); then echo "$fails test(s) failed"; exit 1; fi
echo "all tests passed"

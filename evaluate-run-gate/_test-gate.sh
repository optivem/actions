#!/usr/bin/env bash
# Offline test for evaluate-run-gate/gate.sh: normal and force-run modes.
# Image timestamps are mocked through env vars (IMAGE_TS, LAST_RUN_TS, FORCE_RUN); no registry is contacted.
# The caller composes each "when" before the gate runs, so this test composes them the same way
# from the mocked timestamps and then feeds the resulting JSON to the gate.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
failures=0

# run_gate <name> <expected should-run> <expected skip-reason> with env IMAGE_TS, LAST_RUN_TS, FORCE_RUN
run_case() {
  local name="$1" want_run="$2" want_reason="$3"
  local stale="false" forced="false"
  [[ "${IMAGE_TS:-0}" -le "${LAST_RUN_TS:-0}" ]] && stale="true"
  [[ "${FORCE_RUN:-false}" == "true" ]] && forced="true"
  # force-run bypasses the staleness check
  local stale_when="$stale"
  [[ "$forced" == "true" ]] && stale_when="false"

  local out; out="$(mktemp)"
  SKIP_CONDITIONS="[{\"when\": $stale_when, \"reason\": \"No new image since last run\"}]" \
    GITHUB_OUTPUT="$out" bash "$here/gate.sh" >/dev/null 2>&1
  local rc=$?
  local got_run got_reason
  got_run="$(grep '^should-run=' "$out" | cut -d= -f2)"
  got_reason="$(sed -n '/^skip-reason/,$p' "$out" | sed '1s/^skip-reason<<GATE_REASON_EOF//;1s/^skip-reason=//' | grep -v '^GATE_REASON_EOF$' | grep -v '^$' || true)"
  rm -f "$out"

  if [[ $rc -eq 0 && "$got_run" == "$want_run" && "$got_reason" == "$want_reason" ]]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name (rc=$rc should-run='$got_run' reason='$got_reason'; want '$want_run' / '$want_reason')"
    failures=$((failures + 1))
  fi
}

IMAGE_TS=200 LAST_RUN_TS=100 FORCE_RUN=false run_case "normal: newer image runs" true ""
IMAGE_TS=100 LAST_RUN_TS=100 FORCE_RUN=false run_case "normal: unchanged image skips" false "No new image since last run"
IMAGE_TS=50  LAST_RUN_TS=100 FORCE_RUN=false run_case "normal: older image skips" false "No new image since last run"
IMAGE_TS=100 LAST_RUN_TS=100 FORCE_RUN=true  run_case "force-run: unchanged image runs" true ""
IMAGE_TS=200 LAST_RUN_TS=100 FORCE_RUN=true  run_case "force-run: newer image runs" true ""

# first-match-wins ordering and invalid input
out="$(mktemp)"
SKIP_CONDITIONS='[{"when":false,"reason":"a"},{"when":true,"reason":"b"},{"when":true,"reason":"c"}]' GITHUB_OUTPUT="$out" bash "$here/gate.sh" >/dev/null 2>&1
if grep -q '^should-run=false' "$out" && grep -qx 'b' "$out" && ! grep -qx 'c' "$out"; then echo "PASS: first match wins"; else echo "FAIL: first match wins"; failures=$((failures + 1)); fi
rm -f "$out"

for bad in 'not json' '{"when":true}'; do
  SKIP_CONDITIONS="$bad" GITHUB_OUTPUT=/dev/null bash "$here/gate.sh" >/dev/null 2>&1
  if [[ $? -ne 0 ]]; then echo "PASS: rejects invalid input ($bad)"; else echo "FAIL: accepted invalid input ($bad)"; failures=$((failures + 1)); fi
done

if [[ $failures -ne 0 ]]; then echo "$failures case(s) failed"; exit 1; fi
echo "All cases passed"

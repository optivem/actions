#!/usr/bin/env bash
# ping.sh — entry point for the optivem/actions/ping-deploy-hook@v1 composite.
# Reads HOOK and HOOK_NAME from env (set by action.yml) and POSTs the hook; the URL is never printed.
set -euo pipefail

if [ -z "${HOOK:-}" ]; then
  echo "::error::The ${HOOK_NAME:-deploy hook secret} is empty on ${GITHUB_REPOSITORY:-this repo}: set it as a repo secret (an org secret does not reach a private repo on the free plan)."
  exit 1
fi
code="$(curl -sS -X POST "$HOOK" -o /dev/null -w '%{http_code}')" || {
  echo "::error::The deploy hook POST failed (network error); the site was not rebuilt."
  exit 1
}
case "$code" in
  2??) echo "deploy hook POST -> HTTP $code" ;;
  *) echo "::error::The deploy hook POST answered HTTP $code; the site was not rebuilt (an expired or deleted hook? create a new one and update ${HOOK_NAME:-the secret})."; exit 1 ;;
esac

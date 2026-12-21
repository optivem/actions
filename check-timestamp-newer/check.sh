#!/usr/bin/env bash
set -euo pipefail

if [[ -z "$LATEST" ]]; then
  echo "::error::latest is empty"
  exit 1
fi

echo "Latest: $LATEST"

if [[ -z "$SINCE" ]]; then
  echo "Since is empty â€” reporting newer=true (fail-open)."
  echo "newer=true" >> "$GITHUB_OUTPUT"
  exit 0
fi

echo "Since:  $SINCE"

# Parse both to epoch seconds: the values may carry different UTC offsets
# (git %cI gives the committer's offset) or fractional seconds, so a string
# comparison can give the wrong answer. Fractions are dropped (second precision).
to_epoch() {
  local name="$1" value="$2" normalized
  normalized=$(echo "$value" | sed -E 's/([0-9]{2}:[0-9]{2}:[0-9]{2})[.,][0-9]+/\1/')
  if ! epoch=$(date -u -d "$normalized" +%s 2>/dev/null); then
    echo "::error::Cannot parse $name timestamp '$value' as ISO 8601."
    exit 1
  fi
}

# Sets the global $epoch (a command substitution would swallow the error line).
to_epoch latest "$LATEST"
latest_epoch=$epoch
to_epoch since "$SINCE"
since_epoch=$epoch

if (( latest_epoch > since_epoch )); then
  echo "Latest is newer than since — newer=true"
  newer=true
else
  echo "Latest is not newer than since — newer=false"
  newer=false
fi

echo "newer=$newer" >> "$GITHUB_OUTPUT"

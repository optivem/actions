#!/usr/bin/env bash
set -euo pipefail

: "${MIRROR:?MIRROR is required}"

DAEMON_JSON="/etc/docker/daemon.json"
WAIT_SECONDS=60

# Merge registry-mirrors into the existing daemon.json, keeping existing keys.
sudo mkdir -p "$(dirname "$DAEMON_JSON")"
if ! sudo test -s "$DAEMON_JSON"; then
  echo '{}' | sudo tee "$DAEMON_JSON" > /dev/null
fi

merged="$(sudo cat "$DAEMON_JSON" | jq --arg m "$MIRROR" '. + {"registry-mirrors": [$m]}')" || {
  echo "::error::Could not merge registry-mirrors into $DAEMON_JSON (is the existing file valid JSON?)."
  exit 1
}
printf '%s\n' "$merged" | sudo tee "$DAEMON_JSON" > /dev/null
echo "Wrote $DAEMON_JSON:"
sudo cat "$DAEMON_JSON"

sudo systemctl restart docker

ready=false
for ((i = 0; i < WAIT_SECONDS; i += 2)); do
  if docker info > /dev/null; then
    ready=true
    break
  fi
  sleep 2
done
if [[ "$ready" != "true" ]]; then
  echo "::error::Docker daemon did not become ready within ${WAIT_SECONDS}s after restart with registry mirror '$MIRROR'. Check $DAEMON_JSON for invalid settings and 'journalctl -u docker' on the runner."
  exit 1
fi

info="$(docker info)"
echo "$info" | sed -n '/Registry Mirrors:/,/^ [A-Z]/p'

if ! echo "$info" | grep -qF "${MIRROR%/}"; then
  echo "::error::Registry mirror '$MIRROR' is not listed under 'Registry Mirrors' in 'docker info' after restart. Check $DAEMON_JSON."
  exit 1
fi

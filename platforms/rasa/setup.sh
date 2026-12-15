#!/usr/bin/env bash
# Trains the order-support bot and starts Rasa, its action server, MongoDB and Redis.
#
#   TOOL_URL=http://<mock>:11434 bash setup.sh        (from this directory)
#
# Environment: RASA_WORKERS [8], RASA_BIND [0.0.0.0], RASA_VERSION [3.6.21].
set -euo pipefail
cd "$(dirname "$0")"
: "${TOOL_URL:?set TOOL_URL to the mock, e.g. http://10.0.0.5:11434}"
export TOOL_URL
chmod -R a+rwX project
if [[ -z "$(ls -A project/models 2>/dev/null)" ]]; then
  docker compose run --rm --no-deps rasa train --fixed-model-name order-support
fi
docker compose up -d
for _ in $(seq 1 60); do
  curl -sf -o /dev/null http://localhost:5005/status && break
  sleep 5
done
curl -s http://localhost:5005/status | head -c 300; echo

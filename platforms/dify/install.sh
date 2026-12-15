#!/usr/bin/env bash
# Dify Community Edition from its release tag, with the docker compose setup it ships
# (docker/ in the Dify repository), and three kinds of change in docker/.env:
#
#  1. Required: SECRET_KEY and the agent sandbox token, generated here.
#  2. Required for the tool step: Dify sends tool HTTP calls through its SSRF proxy, which
#     refuses private addresses. SSRF_PROXY_ALLOW_PRIVATE_IPS lets exactly the mock through.
#  3. Tuning (DIFY_TUNED=1, the default), as Dify's docs recommend for load: one API worker
#     per vCPU instead of 1, 100 connections per worker, and Postgres connections to match.
#     DIFY_TUNED=0 keeps Dify's defaults.
#
#   MOCK_IP=10.0.0.5 bash install.sh [DIR]              (default DIR /opt/dify)
#
# Environment: DIFY_VERSION [1.21.0], DIFY_PORT [80], DIFY_TUNED [1]. Needs Docker Compose
# 2.35 or later (for the SSRF proxy setting).
set -euo pipefail
: "${MOCK_IP:?set MOCK_IP to the mock address Dify calls, e.g. 10.0.0.5}"
DIR="${1:-/opt/dify}"
VERSION="${DIFY_VERSION:-1.21.0}"
[[ -d "$DIR/.git" ]] || git clone -q --depth 1 --branch "$VERSION" https://github.com/langgenius/dify.git "$DIR"
cd "$DIR/docker"
[[ -f .env ]] || cp .env.example .env

set_env() {  # KEY VALUE: replace the line in .env, or append it
  if grep -q "^$1=" .env; then sed -i "s|^$1=.*|$1=$2|" .env; else echo "$1=$2" >> .env; fi
}
grep -q '^SECRET_KEY=sk-' .env && set_env SECRET_KEY "sk-$(openssl rand -hex 32)"
grep -q '^DIFY_AGENT_LOCAL_SANDBOX_AUTH_TOKEN=.\+' .env || set_env DIFY_AGENT_LOCAL_SANDBOX_AUTH_TOKEN "$(openssl rand -hex 32)"
[[ "$MOCK_IP" == */* ]] || MOCK_IP="${MOCK_IP}/32"
set_env SSRF_PROXY_ALLOW_PRIVATE_IPS "$MOCK_IP"
set_env EXPOSE_NGINX_PORT "${DIFY_PORT:-80}"
if [[ "${DIFY_TUNED:-1}" == 1 ]]; then
  set_env SERVER_WORKER_AMOUNT "$(nproc)"
  set_env SERVER_WORKER_CONNECTIONS 100
  set_env POSTGRES_MAX_CONNECTIONS 1000
fi
docker compose up -d
P="${DIFY_PORT:-80}"
for _ in $(seq 1 90); do
  curl -sf -o /dev/null "http://localhost:$P/console/api/setup" && { echo "Dify $VERSION ready on :$P"; exit 0; }
  sleep 5
done
echo "Dify did not become ready" >&2
exit 1

#!/usr/bin/env bash
# EDDI as its project ships it: the docker-compose.yml of the release tag (EDDI + MongoDB,
# authentication off), unchanged. The only settings made here are the ones the compose file
# asks for in .env: passwords, the version, and publishing the port on the benchmark's
# private network instead of loopback.
#
#   bash install.sh [DIR]            (default /opt/eddi; needs Docker with compose v2)
#
# Environment: EDDI_VERSION [6.7.1], EDDI_BIND [0.0.0.0]. EDDI then has no authentication
# on that address: run it only on a network that nobody else can reach.
set -euo pipefail
DIR="${1:-/opt/eddi}"
VERSION="${EDDI_VERSION:-6.7.1}"
mkdir -p "$DIR" && cd "$DIR"
curl -fsSL "https://raw.githubusercontent.com/labsai/EDDI/${VERSION}/docker-compose.yml" -o docker-compose.yml
if [[ ! -f .env ]]; then
  cat > .env <<EOF
EDDI_VERSION=${VERSION}
EDDI_BIND=${EDDI_BIND:-0.0.0.0}
EDDI_I_UNDERSTAND_PUBLIC=true
EDDI_UPDATE_CHECK_ENABLED=false
MONGO_INITDB_ROOT_PASSWORD=$(openssl rand -hex 24)
MONGO_APP_PASSWORD=$(openssl rand -hex 24)
EOF
  chmod 600 .env
fi
docker compose up -d
for _ in $(seq 1 60); do
  curl -sf -o /dev/null http://localhost:7070/q/health/ready && { echo "EDDI ${VERSION} ready"; exit 0; }
  sleep 5
done
docker compose logs --tail 50 eddi
echo "EDDI did not become ready" >&2
exit 1

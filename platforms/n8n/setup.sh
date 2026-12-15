#!/usr/bin/env bash
# n8n in the setup n8n uses for its own benchmarks ("scaling-single-main": queue mode, one
# main + two workers with task runners, Redis, Postgres), fetched from the n8n repository
# at the release tag at run time and used unchanged, except that its benchmark container is not started and
# Redis is not published. (Its Wiremock container starts as a dependency of the main
# process; nothing calls it.) Then: owner account, API key, the two credentials
# (the mock as "OpenAI", Postgres for chat memory) and the order-support workflow, published.
#
#   MOCK_URL=http://<mock>:11434 bash setup.sh [DIR]          (default DIR /opt/n8n)
#
# The workflow (order-support.workflow.json): Webhook -> AI Agent (OpenAI Chat Model on the
# mock, Postgres Chat Memory keyed by the request's sessionId, HTTP Request tool
# "lookup_order") -> Respond to Webhook. Queue mode needs a shared memory store; n8n's
# in-process "Simple Memory" does not work across workers.
#
# Environment: N8N_VERSION [3.6.4], N8N_WORKERS [2: n8n's own setup], N8N_PW (owner password;
# generated if unset, written to DIR/owner-password).
set -euo pipefail
: "${MOCK_URL:?set MOCK_URL, e.g. http://10.0.0.5:11434}"
HERE="$(cd "$(dirname "$0")" && pwd)"
DIR="${1:-/opt/n8n}"
export N8N_VERSION="${N8N_VERSION:-3.6.4}"
SRC="https://raw.githubusercontent.com/n8n-io/n8n/n8n%40${N8N_VERSION}/packages/quality/efficiency/scale/benchmark/scripts/n8n-setups/scaling-single-main"
mkdir -p "$DIR" && cd "$DIR"
curl -fsSL "$SRC/docker-compose.yml" -o docker-compose.yml
cat > docker-compose.override.yml <<'YML'
services:
  redis:
    ports: !reset []
YML
# Tuning: n8n scales by adding queue workers (each one Node.js process). N8N_WORKERS > 2
# adds workers 3..N, defined exactly like n8n's own worker 2.
WORKERS="${N8N_WORKERS:-2}"
SERVICES=(redis postgres n8n_worker1 n8n_worker1_runners n8n_worker2 n8n_worker2_runners n8n)
for i in $(seq 3 "$WORKERS"); do
  mkdir -p "run/n8n-worker$i"
  SERVICES+=("n8n_worker$i" "n8n_worker${i}_runners")
  cat >> docker-compose.override.yml <<YML
  n8n_worker$i:
    image: ghcr.io/n8n-io/n8n:\${N8N_VERSION:-latest}
    user: root:root
    environment:
      - N8N_DIAGNOSTICS_ENABLED=false
      - N8N_USER_FOLDER=/n8n/worker$i
      - N8N_ENCRYPTION_KEY=\${N8N_ENCRYPTION_KEY}
      - EXECUTIONS_MODE=queue
      - QUEUE_BULL_REDIS_HOST=redis
      - QUEUE_HEALTH_CHECK_ACTIVE=true
      - N8N_CONCURRENCY_PRODUCTION_LIMIT=10
      - DB_TYPE=postgresdb
      - DB_POSTGRESDB_HOST=postgres
      - DB_POSTGRESDB_PASSWORD=password
      - N8N_RUNNERS_MODE=external
      - N8N_RUNNERS_BROKER_LISTEN_ADDRESS=0.0.0.0
      - N8N_RUNNERS_AUTH_TOKEN=test
    command: worker
    volumes:
      - \${RUN_DIR}/n8n-worker$i:/n8n
    depends_on:
      n8n_worker1:
        condition: service_healthy
    healthcheck:
      test: ['CMD-SHELL', 'wget --spider -q http://n8n_worker$i:5678/healthz || exit 1']
      interval: 5s
      timeout: 5s
      retries: 10
  n8n_worker${i}_runners:
    image: ghcr.io/n8n-io/runners:\${N8N_VERSION:-latest}
    environment:
      - N8N_RUNNERS_TASK_BROKER_URI=http://n8n_worker$i:5679
      - N8N_RUNNERS_AUTH_TOKEN=test
      - NO_COLOR=1
    depends_on:
      n8n_worker$i:
        condition: service_healthy
YML
done
mkdir -p run/n8n-worker1 run/n8n-worker2 run/n8n-main run/postgres mock/mappings
# n8n wants 8+ characters with a digit and a capital letter.
[[ -s owner-password ]] || { umask 077; echo "${N8N_PW:-Bench-$(openssl rand -hex 12)}" > owner-password; }
PW=$(cat owner-password)
[[ -f .env ]] || cat > .env <<ENV
RUN_DIR=$DIR/run
MOCK_API_DATA_PATH=$DIR/mock
N8N_ENCRYPTION_KEY=$(openssl rand -hex 16)
N8N_VERSION=$N8N_VERSION
ENV
docker compose up -d "${SERVICES[@]}"

B=http://localhost:5678; H='Content-Type: application/json'; J="$DIR/.cookies"
for _ in $(seq 1 60); do curl -sf -o /dev/null "$B/healthz" && break; sleep 5; done
# healthz answers before the REST API is ready: retry until the owner can log in.
for _ in $(seq 1 30); do
  curl -s -o /dev/null -X POST "$B/rest/owner/setup" -H "$H" \
    -d "{\"email\":\"owner@benchmark.invalid\",\"firstName\":\"Bench\",\"lastName\":\"Mark\",\"password\":\"$PW\"}"
  code=$(curl -s -c "$J" -o /dev/null -w '%{http_code}' -X POST "$B/rest/login" -H "$H" \
    -d "{\"emailOrLdapLoginId\":\"owner@benchmark.invalid\",\"password\":\"$PW\"}")
  [[ "$code" == 200 ]] && break
  sleep 10
done
[[ "$code" == 200 ]] || { echo "cannot log in to n8n (HTTP $code)" >&2; exit 1; }
SCOPES=$(curl -sf -b "$J" "$B/rest/api-keys/scopes" | jq -c .data)
KEY=$(curl -sf -b "$J" -X POST "$B/rest/api-keys" -H "$H" \
  -d "{\"label\":\"benchmark-$(date +%s)\",\"scopes\":$SCOPES,\"expiresAt\":null}" | jq -r .data.rawApiKey)
api() { curl -s -H "X-N8N-API-KEY: $KEY" -H "$H" "$@"; }

for id in mockllm chatpg; do api -X DELETE "$B/api/v1/credentials/$id" >/dev/null || true; done
api -X POST "$B/api/v1/credentials" -d "$(jq -n --arg url "${MOCK_URL%/}/v1" \
  '{id:"mockllm", name:"mock-llm", type:"openAiApi", data:{apiKey:"not-needed", url:$url}}')" | jq -c '{id,name}'
api -X POST "$B/api/v1/credentials" -d '{"id":"chatpg","name":"chat-pg","type":"postgres","data":{"host":"postgres","port":5432,
  "database":"n8n","user":"postgres","password":"password","ssl":"disable","maxConnections":20}}' | jq -c '{id,name}'

for old in $(api "$B/api/v1/workflows?name=order-support" | jq -r '.data[]?.id'); do
  api -X POST "$B/api/v1/workflows/$old/deactivate" >/dev/null || true
  api -X DELETE "$B/api/v1/workflows/$old" >/dev/null
done
WF=$(sed "s|MOCK_URL|${MOCK_URL%/}|" "$HERE/order-support.workflow.json" | api -X POST "$B/api/v1/workflows" --data @- | jq -r .id)
[[ -n "$WF" && "$WF" != null ]] || { echo "workflow import failed" >&2; exit 1; }
api -X POST "$B/api/v1/workflows/$WF/activate" | jq -c '{id, active}'
docker compose exec -T n8n n8n --version
echo "WEBHOOK_PATH=/webhook/order-support"

#!/usr/bin/env bash
# One load test of one platform, run from the load generator (needs Docker).
#
#   ./run.sh LABEL PLATFORM BASE_URL
#
#   PLATFORM  eddi | dify | n8n | rasa | openclaw
#   BASE_URL  the platform's address as the load generator sees it (comma-separated for
#             several servers, e.g. one per OpenClaw gateway)
#
# Environment: MOCK_URL (the mock, for its counters before and after), LEVELS, RAMP, HOLD,
# THINK_MS, HTTP_TIMEOUT, and the platform's key: AGENT_ID (eddi), APP_KEY (dify),
# TOKEN (openclaw), WEBHOOK_PATH (n8n). K6_IMAGE [grafana/k6:1.0.0].
#
# First a warm-up conversation (up to three tries: some platforms load things on first
# use), then the load test. Results go to results/LABEL/: the k6 table (LABEL.md) and
# summary (LABEL-summary.json), k6's log, and the mock's counters before and after.
set -euo pipefail
LABEL="${1:?LABEL}"; PLATFORM="${2:?PLATFORM}"; BASE_URL="${3:?BASE_URL}"
cd "$(dirname "$0")"
OUT="results/$LABEL"; mkdir -p "$OUT"; chmod 777 "$OUT"
IMG="${K6_IMAGE:-grafana/k6:1.0.0}"
DOCKER=(docker); docker info >/dev/null 2>&1 || DOCKER=(sudo docker)

K6_ENV=(-e PLATFORM="$PLATFORM" -e BASE_URL="$BASE_URL" -e OUT="$LABEL" -e OUT_DIR="/bench/$OUT"
  -e SCENARIO=/bench/scenario/order-support.json)
for v in LEVELS RAMP HOLD THINK_MS HTTP_TIMEOUT AGENT_ID APP_KEY TOKEN WEBHOOK_PATH DIFY_MODE OPENCLAW_MODEL; do
  [[ -n "${!v:-}" ]] && K6_ENV+=(-e "$v=${!v}")
done
k6() {
  "${DOCKER[@]}" run --rm --network host --ulimit nofile=1048576:1048576 -v "$PWD:/bench" -w /bench \
    "$IMG" run "${K6_ENV[@]}" "$@" /bench/k6/workflow.js
}

for try in 1 2 3; do
  if k6 -q -e SMOKE=1 2>&1 | tee "$OUT/warmup-$try.log" | grep -q 'SMOKE OK'; then break; fi
  [[ $try == 3 ]] && { echo "warm-up conversation failed three times, see $OUT/warmup-*.log" >&2; exit 1; }
  sleep 5
done
echo "warm-up ok (try $try)"

[[ -n "${MOCK_URL:-}" ]] && curl -sf "$MOCK_URL/metrics" > "$OUT/mock-before.prom"
k6 2>&1 | tee "$OUT/k6.log" | sed -n '/^[a-z0-9]* (.*): /,/^Totals/p' || true
grep -o 'START .*' "$OUT/k6.log" | head -n 1 > "$OUT/start.txt" || true
[[ -n "${MOCK_URL:-}" ]] && curl -sf "$MOCK_URL/metrics" > "$OUT/mock-after.prom"
echo "results in $OUT"

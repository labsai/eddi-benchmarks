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
# First a warm-up: one conversation on every server in BASE_URL (up to three tries: some
# platforms load things on first use), then the load test. Each k6 run has its own RUN_ID,
# so the warm-up and the load test share no session and no order number. Results go to
# results/LABEL/: the k6 table (LABEL.md) and summary (LABEL-summary.json), k6's log, the
# mock's settings and counters before and after, and run.json (what was run, with what).
set -euo pipefail
LABEL="${1:?LABEL}"; PLATFORM="${2:?PLATFORM}"; BASE_URL="${3:?BASE_URL}"
cd "$(dirname "$0")"
OUT="results/$LABEL"; mkdir -p "$OUT"; chmod 777 "$OUT"
IMG="${K6_IMAGE:-grafana/k6:1.0.0}"
DOCKER=(docker); docker info >/dev/null 2>&1 || DOCKER=(sudo docker)
RUN="$(date -u +%Y%m%dT%H%M%SZ)"

K6_ENV=(-e PLATFORM="$PLATFORM" -e BASE_URL="$BASE_URL" -e OUT="$LABEL" -e OUT_DIR="/bench/$OUT"
  -e SCENARIO=/bench/scenario/order-support.json)
for v in LEVELS RAMP HOLD THINK_MS HTTP_TIMEOUT AGENT_ID APP_KEY TOKEN WEBHOOK_PATH DIFY_MODE OPENCLAW_MODEL; do
  [[ -n "${!v:-}" ]] && K6_ENV+=(-e "$v=${!v}")
done
k6() {
  "${DOCKER[@]}" run --rm --network host --ulimit nofile=1048576:1048576 -v "$PWD:/bench" -w /bench \
    "$IMG" run "${K6_ENV[@]}" "$@" /bench/k6/workflow.js
}

# The log goes to a file first and is searched afterwards: `grep -q` at the end of a pipe
# can stop the pipe early, and with pipefail a passing warm-up would then count as failed.
for try in 1 2 3; do
  k6 -q -e SMOKE=1 -e RUN_ID="$RUN-warmup$try" > "$OUT/warmup-$try.log" 2>&1 || true
  grep -q 'SMOKE ALL OK' "$OUT/warmup-$try.log" && break
  [[ $try == 3 ]] && { echo "warm-up failed three times, see $OUT/warmup-*.log" >&2; exit 1; }
  sleep 5
done
echo "warm-up ok (try $try): $(grep -o 'SMOKE ALL OK.*' "$OUT/warmup-$try.log")"

jq -n --arg label "$LABEL" --arg platform "$PLATFORM" --arg base "$BASE_URL" --arg run "$RUN" \
  --arg levels "${LEVELS:-}" --arg ramp "${RAMP:-}" --arg hold "${HOLD:-}" --arg think "${THINK_MS:-}" \
  --arg image "$IMG" --arg digest "$("${DOCKER[@]}" image inspect -f '{{join .RepoDigests ","}}' "$IMG" 2>/dev/null || true)" \
  --arg bench "$(tr '\n' ' ' < BENCH_VERSION 2>/dev/null || echo unknown)" --arg warmups "$try" \
  '{label: $label, platform: $platform, base_url: $base, run_id: $run, warmup_tries: ($warmups|tonumber),
    levels: $levels, ramp: $ramp, hold: $hold, think_ms: $think, k6_image: $image, k6_image_digest: $digest,
    bench_version: $bench}' > "$OUT/run.json"

if [[ -n "${MOCK_URL:-}" ]]; then
  # reset_max: the in-flight maximum then covers this run only.
  curl -sf -X POST "$MOCK_URL/admin/config?reset_max=1" > "$OUT/mock-config.txt"
  curl -sf "$MOCK_URL/metrics" > "$OUT/mock-before.prom"
fi
k6 -e RUN_ID="$RUN" 2>&1 | tee "$OUT/k6.log" | sed -n '/^[a-z0-9]* (.*): /,/^Totals/p' || true
grep -o 'START .*' "$OUT/k6.log" | head -n 1 > "$OUT/start.txt" || true
[[ -n "${MOCK_URL:-}" ]] && curl -sf "$MOCK_URL/metrics" > "$OUT/mock-after.prom"
echo "results in $OUT"

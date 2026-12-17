#!/usr/bin/env bash
# Tests the benchmark itself, end to end and without any platform: the mock, a fake
# platform that speaks each platform's API (selftest/fakeplatform), k6/workflow.js, run.sh
# and tools/report.py.
#
#  1. Each platform's API: a conversation must pass, so k6 reads every API's answers right.
#  2. Faults, on each API: lost history, a wrong history, no tool, a made-up tool result,
#     HTTP 500 and an empty answer must each fail the conversation, for the right reason.
#     Every published run had no failure at all; this shows that the checks can fail.
#  3. Two servers in BASE_URL: the warm-up must reach both.
#  4. A short load test through run.sh, then report.py: the mock must have counted 6 LLM
#     calls and 1 tool request per conversation, and nothing missing.
#
#   bash selftest/run.sh        (needs Go, Docker for k6, curl, jq, python3)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
WORK=$(mktemp -d)
LABEL="local-selftest-$$"
PIDS=()
cleanup() { for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$WORK"; }
trap cleanup EXIT
IMG="${K6_IMAGE:-grafana/k6:1.0.0}"
MOCK=127.0.0.1:18434; FAKE1=127.0.0.1:18099; FAKE2=127.0.0.1:18100

(cd mock && go build -o "$WORK/mock" .)
(cd selftest && go build -o "$WORK/fake" ./fakeplatform)
MOCK_ADDR=$MOCK MOCK_SCENARIO=scenario/order-support.json "$WORK/mock" > "$WORK/mock.log" 2>&1 & PIDS+=($!)
for a in $FAKE1 $FAKE2; do FAKE_ADDR=$a MOCK_URL=http://$MOCK "$WORK/fake" > "$WORK/fake-$a.log" 2>&1 & PIDS+=($!); done
for a in $MOCK $FAKE1 $FAKE2; do
  for _ in $(seq 1 50); do curl -sf -o /dev/null "http://$a/healthz" && break; sleep 0.1; done
  curl -sf -o /dev/null "http://$a/healthz" || { echo "server $a did not start" >&2; cat "$WORK"/*.log >&2; exit 1; }
done

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok    $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL  $*"; }
fault() { curl -sf -X POST "http://$FAKE1/fake/fault?mode=$1" >/dev/null; curl -sf -X POST "http://$FAKE2/fake/fault?mode=$1" >/dev/null; }
smoke() {  # PLATFORM BASE_URL -> k6 log on stdout
  docker run --rm --network host -v "$ROOT:/bench" -w /bench "$IMG" run -q -e SMOKE=1 -e PLATFORM="$1" -e BASE_URL="$2" \
    -e AGENT_ID=agent-1 -e APP_KEY=app-test -e TOKEN=token-test -e RUN_ID="selftest-$RANDOM" \
    -e SCENARIO=/bench/scenario/order-support.json /bench/k6/workflow.js 2>&1 || true
}

echo "1+2. every API, correct and with each fault"
for p in eddi dify n8n rasa openclaw; do
  fault none
  out=$(smoke "$p" "http://$FAKE1")
  grep -q 'SMOKE ALL OK 1/1' <<<"$out" && ok "$p: correct platform passes" || { bad "$p: correct platform did not pass"; echo "$out" | tail -n 8; }
  for case in drop_history:3:context wrong_history:3:context no_tool:3:tool fake_tool:3:tool http500:4:s5xx empty:2:empty; do
    IFS=: read -r mode turn reason <<<"$case"
    fault "$mode"
    out=$(smoke "$p" "http://$FAKE1")
    if grep -q 'SMOKE NOT OK 0/1' <<<"$out" && grep -q "turn $turn: $reason" <<<"$out"; then
      ok "$p: $mode fails turn $turn as '$reason'"
    else
      bad "$p: $mode should fail turn $turn as '$reason'"; echo "$out" | grep -E 'SMOKE|turn' | tail -n 4
    fi
  done
done
fault none

echo "3. the warm-up reaches every server in BASE_URL"
before1=$(curl -sf "http://$FAKE1/fake/stats" | jq '.openclaw.sessions // 0')
before2=$(curl -sf "http://$FAKE2/fake/stats" | jq '.openclaw.sessions // 0')
out=$(smoke openclaw "http://$FAKE1,http://$FAKE2")
after1=$(curl -sf "http://$FAKE1/fake/stats" | jq '.openclaw.sessions // 0')
after2=$(curl -sf "http://$FAKE2/fake/stats" | jq '.openclaw.sessions // 0')
if grep -q 'SMOKE ALL OK 2/2' <<<"$out" && (( after1 == before1 + 1 && after2 == before2 + 1 )); then
  ok "one warm-up conversation on each of two servers"
else
  bad "warm-up with two servers: $(grep -o 'SMOKE.*' <<<"$out" | head -n 3 | tr '\n' ' ') sessions +$((after1 - before1)) / +$((after2 - before2))"
fi

echo "4. a short load test through run.sh, and report.py"
printf 'selftest\nclean\n' > "$WORK/BENCH_VERSION"
[[ -e BENCH_VERSION ]] || { cp "$WORK/BENCH_VERSION" BENCH_VERSION; trap 'cleanup; rm -f "$ROOT/BENCH_VERSION"' EXIT; }
if LEVELS=2,4 RAMP=2s HOLD=5s AGENT_ID=agent-1 MOCK_URL=http://$MOCK ./run.sh "$LABEL" eddi "http://$FAKE1" > "$WORK/run.log" 2>&1; then
  rep=$(python3 -I tools/report.py "results/$LABEL" --json)
  check() {  # DESCRIPTION JQ-EXPRESSION
    if jq -e "$2" <<<"$rep" >/dev/null; then ok "$1"; else bad "$1: $(jq -c "$2" <<<"$rep" 2>&1)"; fi
  }
  check "conversations completed, none failed" '.conversations_ok > 10 and .conversations == .conversations_ok'
  check "6 LLM calls per conversation" '.mock.llm_calls_per_conversation == 6'
  check "1 tool request per conversation" '.mock.tool_requests_per_conversation == 1'
  check "nothing missing, nothing unmatched" '.mock.answers_missing_context == 0 and .mock.unmatched_requests == 0'
  check "in-flight maximum reset for the run" '.mock.in_flight_max != null'
  check "both load levels have throughput" '[.levels[].turns_per_s > 0] | all and length == 2'
  check "run.json written" '.run.run_id != null and .run.warmup_tries == 1'
  [[ -s "results/$LABEL/$LABEL.md" ]] && ok "k6 table written" || bad "k6 table missing"
else
  bad "run.sh failed"; tail -n 20 "$WORK/run.log"
fi
rm -rf "results/$LABEL"

echo "passed $pass, failed $fail"
(( fail == 0 ))

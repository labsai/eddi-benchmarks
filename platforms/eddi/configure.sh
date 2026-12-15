#!/usr/bin/env bash
# Creates and deploys the order-support agent on EDDI and prints AGENT_ID=... for k6.
#
#   bash configure.sh EDDI_URL MOCK_URL      e.g. http://localhost:7070 http://10.0.0.5:11434
#
# The agent: every user message goes to the LLM (behavior rule "send_message" on any input),
# the LLM is the mock through the openai-compatible provider, and the order lookup is an
# httpcalls step. EDDI offers every httpcall of the agent's workflow to the model as a
# tool; one without "actions" runs only when the model calls it. Built-in tools are off,
# so the model is offered exactly this one tool. Everything else is EDDI's default,
# including conversation history (the last 10 steps) and the tool-result guardrail that
# wraps what the tool returned before the model sees it.
set -euo pipefail
EDDI="${1:?EDDI_URL}"; MOCK="${2:?MOCK_URL}"
EDDI="${EDDI%/}"; MOCK="${MOCK%/}"

# POST a resource, print the URI from the Location header (eddi://...?version=1).
create() {
  local out loc
  out=$(curl -s -D - -o /tmp/eddi-configure.body -X POST "$EDDI$1" -H 'Content-Type: application/json' -d "$2")
  loc=$(tr -d '\r' <<<"$out" | awk 'tolower($1)=="location:" {print $2}')
  [[ -n "$loc" ]] || { echo "POST $1 failed:" >&2; head -n 1 <<<"$out" >&2; cat /tmp/eddi-configure.body >&2; exit 1; }
  echo "$loc"
}

SYSTEM="You are the customer support assistant of an online shop. Answer briefly. Use the lookup_order tool to find out where an order is."

PARSER=$(create /parserstore/parsers '{"extensions":{"dictionaries":[],"corrections":[]}}')
RULES=$(create /rulestore/rulesets '{"behaviorGroups":[{"behaviorRules":[{"name":"Send Message to LLM",
  "actions":["send_message"],"conditions":[{"type":"inputmatcher","configs":{"expressions":"*"}}]}]}]}')
TOOL=$(create /apicallstore/apicalls "$(jq -n --arg url "$MOCK" '{targetServerUrl: $url, httpCalls: [{
  name: "lookup_order",
  description: "Look up the shipping status of an order by its order number.",
  parameters: {order_id: "The order number, digits only, e.g. 483920"},
  saveResponse: true, responseObjectName: "orderStatus", timeoutInMillis: 10000,
  request: {method: "get", path: "/tools/orders/{order_id}", headers: {}, queryParams: {}}}]}')")
LLM=$(create /llmstore/llms "$(jq -n --arg url "$MOCK/v1" --arg sys "$SYSTEM" '{tasks: [{
  actions: ["send_message"], id: "openai-compatible", type: "openai-compatible",
  parameters: {baseUrl: $url, modelName: "mock-1", apiKey: "not-needed", systemMessage: $sys,
    addToOutput: "true", timeout: "60000"},
  enableBuiltInTools: false, enableHttpCallTools: true, enableMcpCallTools: false}]}')")
WORKFLOW=$(create /workflowstore/workflows "$(jq -n --arg p "$PARSER" --arg r "$RULES" --arg t "$TOOL" --arg l "$LLM" '{workflowSteps: [
  {type: "eddi://ai.labs.parser", config: {uri: $p}},
  {type: "eddi://ai.labs.behavior", config: {uri: $r}},
  {type: "eddi://ai.labs.httpcalls", config: {uri: $t}},
  {type: "eddi://ai.labs.llm", config: {uri: $l}}]}')")
AGENT=$(create /agentstore/agents "$(jq -n --arg w "$WORKFLOW" '{workflows: [$w]}')")
AGENT_ID=$(basename "${AGENT%%\?*}")
VERSION=$(sed -n 's/.*version=\([0-9]*\).*/\1/p' <<<"$AGENT")
curl -sf -X POST "$EDDI/administration/production/deploy/$AGENT_ID?version=${VERSION:-1}&waitForCompletion=true" >/dev/null
for _ in $(seq 1 30); do
  status=$(curl -s "$EDDI/administration/production/deploymentstatus/$AGENT_ID?version=${VERSION:-1}" || true)
  grep -q READY <<<"$status" && break
  sleep 2
done
echo "deployment: ${status:-unknown}" >&2
echo "AGENT_ID=$AGENT_ID"

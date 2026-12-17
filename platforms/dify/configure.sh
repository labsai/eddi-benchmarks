#!/usr/bin/env bash
# Creates the order-support agent on Dify and prints APP_KEY=... for k6.
#
#   bash configure.sh DIFY_URL MOCK_URL        e.g. http://localhost http://10.0.0.5:11434
#
# The app is Dify's Agent app ("agent-chat"): a system prompt, conversation memory, the
# model, and tools the model may call with function calling, run in Dify's API process.
#  - Model: the OpenAI-API-compatible plugin, pointed at the mock, with function calling
#    set to "Tool Call" (the OpenAI tools format).
#  - Tool: a custom tool from an OpenAPI schema (openapi.json), GET /tools/orders/{order_id},
#    named lookup_order by its operationId.
# Agent apps answer in streaming mode only, so k6 reads Dify's event stream for this app.
#
# Environment: DIFY_PW (admin password; generated if unset and printed as DIFY_PW=...),
# DIFY_EMAIL [admin@benchmark.invalid], DIFY_PLUGIN_VERSION [0.0.89] (the version of the
# OpenAI-API-compatible plugin, pinned: the marketplace's "latest" changes under a benchmark).
set -euo pipefail
B="${1:?DIFY_URL}"; MOCK="${2:?MOCK_URL}"; B="${B%/}"; MOCK="${MOCK%/}"
HERE="$(cd "$(dirname "$0")" && pwd)"
EMAIL="${DIFY_EMAIL:-admin@benchmark.invalid}"
PW="${DIFY_PW:-Bench$(openssl rand -hex 10)}"
J=$(mktemp); trap 'rm -f "$J"' EXIT

if curl -s "$B/console/api/setup" | grep -q not_started; then
  curl -sf -X POST "$B/console/api/setup" -H 'Content-Type: application/json' \
    -d "$(jq -n --arg e "$EMAIL" --arg p "$PW" '{email:$e, name:"benchmark", password:$p}')" >/dev/null
  echo "DIFY_PW=$PW"
fi
# The login takes the password base64-encoded; the session needs the CSRF token as a header.
curl -sf -c "$J" -X POST "$B/console/api/login" -H 'Content-Type: application/json' \
  -d "$(jq -n --arg e "$EMAIL" --arg p "$(printf '%s' "$PW" | base64 -w0)" '{email:$e, password:$p, remember_me:true}')" >/dev/null
CSRF=$(awk '$6 ~ /csrf_token/ {print $7}' "$J" | tail -n 1)
api() { local m="$1" p="$2"; shift 2
  curl -s -b "$J" -c "$J" -X "$m" "$B/console/api$p" -H 'Content-Type: application/json' -H "X-CSRF-Token: $CSRF" "$@"; }

# 1. The model provider plugin, from Dify's marketplace, at a pinned version.
PROVIDER=langgenius/openai_api_compatible/openai_api_compatible
PLUGIN_VERSION="${DIFY_PLUGIN_VERSION:-0.0.89}"
if ! api GET /workspaces/current/plugin/list | grep -q openai_api_compatible; then
  ID=$(curl -sf "https://marketplace.dify.ai/api/v1/plugins/langgenius/openai_api_compatible/versions?page=1&page_size=100" \
    | jq -r --arg v "$PLUGIN_VERSION" '.data.versions[] | select(.version == $v) | .unique_identifier')
  [[ -n "$ID" ]] || { echo "plugin version $PLUGIN_VERSION not found in the marketplace" >&2; exit 1; }
  TASK=$(api POST /workspaces/current/plugin/install/marketplace -d "{\"plugin_unique_identifiers\":[\"$ID\"]}" | jq -r '.task_id // empty')
  for _ in $(seq 1 60); do
    [[ -z "$TASK" ]] && break
    S=$(api GET "/workspaces/current/plugin/tasks/$TASK" | jq -r '.task.status // empty')
    [[ "$S" == success ]] && break
    [[ "$S" == failed ]] && { api GET "/workspaces/current/plugin/tasks/$TASK"; exit 1; }
    sleep 5
  done
fi
echo "plugins: $(api GET /workspaces/current/plugin/list | jq -c '[.plugins[]? | "\(.plugin_id) \(.version)"]')"

# 2. The model, with function calling in the OpenAI tools format.
CREDS=$(jq -n --arg url "$MOCK/v1" '{mode:"chat", endpoint_url:$url, context_size:"8192",
  max_tokens_to_sample:"512", function_calling_type:"tool_call", stream_function_calling:"not_supported",
  vision_support:"no_support", stream_mode_delimiter:"\n\n"}')
R=$(api POST "/workspaces/current/model-providers/$PROVIDER/models/credentials" \
  -d "$(jq -n --argjson c "$CREDS" '{model:"mock-1", model_type:"llm", name:"mock", credentials:$c}')")
grep -q -E '"result": *"success"' <<<"$R" || R=$(api POST "/workspaces/current/model-providers/$PROVIDER/models" \
  -d "$(jq -n --argjson c "$CREDS" '{model:"mock-1", model_type:"llm", credentials:$c}')")
echo "model: $(head -c 200 <<<"$R")"
api POST /workspaces/current/default-model \
  -d "{\"model_settings\":[{\"model_type\":\"llm\",\"provider\":\"$PROVIDER\",\"model\":\"mock-1\"}]}" >/dev/null

# 3. The tool: a custom tool provider from the OpenAPI schema, pointed at the mock.
api POST /workspaces/current/tool-provider/api/delete -d '{"provider":"orders"}' >/dev/null || true
SCHEMA=$(jq --arg url "$MOCK" '.servers = [{url: $url}]' "$HERE/openapi.json")
R=$(api POST /workspaces/current/tool-provider/api/add -d "$(jq -n --arg s "$SCHEMA" '{provider:"orders",
  icon:{background:"#FFEAD5", content:"📦"}, credentials:{auth_type:"none"}, schema_type:"openapi",
  schema:$s, privacy_policy:"", custom_disclaimer:"", labels:[]}')")
echo "tool provider: $R"
TOOL_PROVIDER=$(api GET /workspaces/current/tools/api | jq -r '.[] | select(.name=="orders") | .id')
[[ -n "$TOOL_PROVIDER" ]] || { echo "tool provider not found" >&2; exit 1; }

# 4. The agent app.
APP=$(api POST /apps -d '{"name":"order-support","mode":"agent-chat","icon_type":"emoji","icon":"🤖","icon_background":"#FFEAD5"}' | jq -r .id)
R=$(api POST "/apps/$APP/model-config" -d "$(jq -n --arg p "$PROVIDER" --arg tp "$TOOL_PROVIDER" '{
  pre_prompt: "You are the customer support assistant of an online shop. Answer briefly. Use the lookup_order tool to find out where an order is.",
  prompt_type: "simple", chat_prompt_config: {}, completion_prompt_config: {},
  model: {provider: $p, name: "mock-1", mode: "chat", completion_params: {}},
  user_input_form: [], dataset_query_variable: "", opening_statement: "", suggested_questions: [],
  more_like_this: {enabled: false}, suggested_questions_after_answer: {enabled: false},
  speech_to_text: {enabled: false}, text_to_speech: {enabled: false},
  retriever_resource: {enabled: false}, sensitive_word_avoidance: {enabled: false},
  agent_mode: {enabled: true, strategy: "function_call", max_iteration: 5, tools: [
    {enabled: true, provider_type: "api", provider_id: $tp, provider_name: "orders",
     tool_name: "lookup_order", tool_parameters: {}}]},
  dataset_configs: {retrieval_model: "multiple", datasets: {datasets: []}},
  file_upload: {image: {enabled: false, number_limits: 3, detail: "high", transfer_methods: ["local_file"]}}}')")
echo "app $APP: $R"
echo "APP_KEY=$(api POST "/apps/$APP/api-keys" | jq -r .token)"

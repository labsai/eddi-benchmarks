# Workflow benchmark: a five-turn support conversation with one tool call

A reproducible load test of conversational AI platforms on the same small workflow: a
customer asks about a late order. The conversation takes five turns, and one turn needs a
tool call (an order lookup). The model is a deterministic mock, so every platform gets
exactly the same answers, nothing depends on a model provider, and what is measured is the
platform: conversation state, the tool round trip, and its own overhead.

**First results (December 2026, 16 vCPU, model latency 0 ms).** Every platform completed
every conversation it started. In conversations per second: EDDI 295, Rasa Open Source 60
(without an LLM), Dify 23.5, n8n 22, OpenClaw 6.8. Details, configurations and caveats are in
[RESULTS.md](RESULTS.md).

| Platform | Version | How the workflow is built |
|---|---|---|
| [EDDI](https://github.com/labsai/EDDI) | 6.7.1 | Agent with an LLM task (openai-compatible provider) and an httpcalls step that EDDI offers to the model as a tool |
| [Dify](https://github.com/langgenius/dify) | 1.21.0 | Agent app (function calling) with a custom OpenAPI tool |
| [n8n](https://github.com/n8n-io/n8n) | 3.6.4 | Webhook → AI Agent (OpenAI Chat Model, Postgres Chat Memory, HTTP Request tool) → Respond to Webhook |
| [Rasa Open Source](https://github.com/RasaHQ/rasa) | 3.6.21 | Intents, rules and a custom action that calls the tool. **No LLM**: Rasa OSS classifies intents with its own trained model |
| [OpenClaw](https://github.com/openclaw/openclaw) | 2026.12.12 | Gateway with its OpenAI-compatible endpoint; the built-in `web_fetch` tool calls the order endpoint |

## The workflow

[`scenario/order-support.json`](scenario/order-support.json) defines it. The load generator
and the mock both read that one file.

| Turn | The user says | The assistant answers |
|---|---|---|
| 1 | Hello, I need help with one of my orders. | [S1] … Could you tell me your order number? |
| 2 | The order number is *483920*. | [S2] … I have noted order *483920* … |
| 3 | Can you check where the order is right now? | **tool call** `lookup_order(order_id=483920)` → `GET /tools/orders/483920`, then [S3] Order *483920* is in transit … Reference *TOOLREF-483920-17*. |
| 4 | That is later than promised. What can you offer me? | [S4] … the delay of order *483920* … a 10 percent voucher … |
| 5 | I will take the voucher, thank you. | [S5] Done. A 10 percent voucher for order *483920* … |

Per conversation that makes 5 turns, 6 LLM calls (two in turn 3) and 1 tool call. Every
conversation has its own order number.

**What counts as success.** A turn counts only if its answer contains all of these:

- the step's tag (`[S1]` … `[S5]`);
- the conversation's own order number, which the user gave once, in turn 2. The mock reads it
  from the history the platform sends, so a platform that loses history fails here;
- in turn 3, the tool's reference `TOOLREF-<order>-<n>`. Only the tool endpoint produces it,
  and the mock copies it from the tool result, so it proves the tool really ran.

A conversation counts only if all five turns did. It stops at the first bad turn.

## The mock

[`mock/`](mock) is a small Go server. It plays both the LLM and the tool.

- **LLM.** `POST /v1/chat/completions` is OpenAI-compatible: JSON or server-sent events,
  `tools` or legacy `functions`. It is stateless:
  - It finds the step from the last user message and the order number from the conversation
    the platform sent.
  - In turn 3 it answers with a tool call for the tool the platform offers. It prefers a tool
    named `lookup_order`, then any tool with "order" in its name, then a generic fetch tool
    with a `url` parameter.
  - Once the tool result comes back, it answers with text built from that result.
- **Tool.** `GET /tools/orders/{id}` returns the order status as JSON, with a reference
  unique to each call.
- **Counters.** `GET /metrics` counts LLM calls per step, how much history each platform
  sends, tool calls, tool requests, and answers that lacked something. The report compares
  these with what k6 saw.
- **Timing.** By default the mock answers at once (`MOCK_DELAY_MS=0`): the benchmark measures
  the platform, not a model. Delays for the model and the tool can be set (see the top of
  `mock/main.go`).
- **Tests.** `cd mock && go test ./...` plays the whole scenario: as JSON and as a stream,
  with lost history, without a tool, and with a URL-style tool.

## Running it

You need bash, curl, jq, openssl and Docker with compose v2 (2.35 or later for Dify). Go is
only needed to run the mock's tests; the mock itself builds in Docker.

### On one machine, to try it

Start the mock and one platform, then run one conversation with k6. With EDDI:

```bash
docker build -f mock/Dockerfile -t workflow-mock .
docker network create bench
docker run -d --name mock --network bench -p 127.0.0.1:11434:11434 workflow-mock

EDDI_BIND=127.0.0.1 bash platforms/eddi/install.sh ~/eddi    # EDDI's own compose file
docker network connect bench eddi-eddi-1
bash platforms/eddi/configure.sh http://localhost:7070 http://mock:11434   # prints AGENT_ID=...

docker run --rm --network host -v "$PWD:/bench" -w /bench grafana/k6:1.0.0 run \
  -e SMOKE=1 -e PLATFORM=eddi -e BASE_URL=http://localhost:7070 -e AGENT_ID=<id> k6/workflow.js
```

`SMOKE=1` prints each turn and its answer. The other platforms follow the same pattern; each
directory under [`platforms/`](platforms) has its setup script, which says what it needs at
the top. Some platforms check the tool's address, so give them the mock's IP address on
their network:

| Platform | Setup | k6 needs |
|---|---|---|
| EDDI | `install.sh`, then `configure.sh EDDI_URL MOCK_URL` | `AGENT_ID` |
| Dify | `MOCK_IP=… install.sh`, then `configure.sh DIFY_URL MOCK_URL` | `APP_KEY` |
| n8n | `MOCK_URL=… setup.sh` (`N8N_WORKERS=6` for more queue workers) | – (webhook `/webhook/order-support`) |
| Rasa | `TOOL_URL=… setup.sh` | – |
| OpenClaw | `setup.sh MOCK_IP [GATEWAYS]` | `TOKEN` (from `/opt/openclaw/token`) |

### On Google Cloud, as the published run was done

[`cloud/gcp/rig.sh`](cloud/gcp/rig.sh) creates the VMs (mock, load generator, one VM per
platform), copies this repository to them, runs a test, and deletes everything. Your project
is a parameter; nothing else is assumed.

```bash
export PROJECT=my-project ZONE=europe-west3-a NETWORK=default PREFIX=bench   # USE_IAP=1 if SSH goes through IAP
cloud/gcp/rig.sh up                    # firewall rule, bench-mock, bench-loadgen
cloud/gcp/rig.sh sut bench-eddi        # one VM per platform
cloud/gcp/rig.sh wait bench-mock bench-loadgen bench-eddi
cloud/gcp/rig.sh push bench-mock bench-loadgen bench-eddi && cloud/gcp/rig.sh mock
MOCK=$(cloud/gcp/rig.sh ip bench-mock)
cloud/gcp/rig.sh ssh bench-eddi "sudo bash ~/bench/platforms/eddi/install.sh && bash ~/bench/platforms/eddi/configure.sh http://localhost:7070 http://$MOCK:11434"
cloud/gcp/rig.sh run eddi-1 eddi bench-eddi AGENT_ID=<id> LEVELS=10,50,100,200,400
cloud/gcp/rig.sh down                  # deletes every VM labelled bench=bench, and the rule
```

`run` samples the platform VM's CPU each second, runs [`run.sh`](run.sh) on the load
generator (a warm-up conversation, then k6), copies the results to `results/LABEL/`, and
prints the report ([`tools/report.py`](tools/report.py)): throughput and latency per load
level, CPU time per turn, and the mock's counters.

### Load shape

k6 runs a closed loop: each virtual user (VU) holds one conversation at a time and sends each
turn as soon as the previous answer arrives, with no think time. `LEVELS` lists VU counts.
Each level ramps for `RAMP` (15 s) and holds for `HOLD` (60 s); only turns that start, and
conversations that end, inside a hold count for that level.

## What this benchmark does not tell you

- **How good the answers are.** The mock answers the same for everyone.
- **Latency with a real model.** At 0 ms model latency, throughput shows what a platform
  costs per turn. With a real model, a turn waits seconds for it, and how many conversations
  a platform can hold open at once matters as well.
- **Every way to build this.** Each platform has other ways to build the same workflow
  (Dify chatflows, n8n's other memory stores, Rasa Pro's LLM-based CALM, OpenClaw MCP
  servers). The ones here are the most direct, as each project documents them. Improvements
  are welcome as pull requests.

## Licences and names

This repository is under the [Apache License 2.0](LICENSE). The platforms are not part of
it: the setup scripts download each one at run time, from its own project, under its own
licence. EDDI is Apache-2.0. Dify is under the Dify Open Source License, n8n under the
Sustainable Use License, Rasa Open Source under Apache-2.0 and OpenClaw under MIT. The
product names are trademarks of their owners, used here only to name what was measured. No
platform vendor endorses or sponsors this benchmark.

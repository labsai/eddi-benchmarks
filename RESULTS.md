# Results: December 2026

The order-support workflow (five turns, one tool call; see the [README](README.md)) on five
platforms, each alone on the same machine. Measured on 15 December 2026.

## Bottom line

- **Every platform completed every conversation it started: 0 failed turns** out of
  836,000. In every completed conversation the order number survived all five turns and the
  tool really ran. The mock counted exactly 6 LLM calls and 1 tool call per conversation
  (Rasa: 0 LLM calls, it has no LLM).
- **EDDI completed 295 conversations per second, 1,475 turns per second.** That is 12.5×
  Dify, 13× n8n (with six workers), 4.9× Rasa Open Source (which makes no LLM calls) and 43×
  OpenClaw.
- **EDDI needed 10 ms of CPU per turn.** Rasa needed 35 ms, n8n 56–91 ms, Dify 133 ms and
  OpenClaw 380 ms.
- **Latency at light load (median turn):** EDDI 8 ms, Rasa 21 ms, n8n 59 ms, Dify 138 ms,
  OpenClaw 307 ms. The mock answers at once, so this is the platform's own time per turn,
  tool call included.

| Platform | Configuration | Conversations/s | Turns/s | Turn p95 at that load | CPU per turn | What limits it |
|---|---|---:|---:|---:|---:|---|
| **EDDI 6.7.1** | as shipped | **294.9** | **1,474.7** | 95 ms (100 VUs) | **10.4 ms** | CPU, machine at 96 % |
| Rasa OSS 3.6.21 (no LLM) | 8 Sanic workers | 60.0 | 299.5 | 520 ms (50 VUs) | 35.2 ms | its 8 workers, each at a full core; machine at 66 % |
| Dify 1.21.0 | 16 API workers | 23.5 | 117.8 | 641 ms (50 VUs) | 132.9 ms | CPU, machine at 98 % |
| n8n 3.6.4 | 6 queue workers | 22.1 | 110.4 | 222 ms (20 VUs) | 90.6 ms | main process at 100 % of a core, Postgres at ~8 cores; machine at 63 % |
| n8n 3.6.4 | n8n's own benchmark setup (2 workers) | 17.6 | 88.3 | 167 ms (10 VUs) | 56.2 ms | its 2 workers, each at a full core; machine at 31 % |
| OpenClaw 2026.12.12 | 8 gateways | 6.8 | 34.0 | 2,435 ms (64 VUs) | 378.2 ms | CPU, machine at 81 % |

Each row is the load level with the highest throughput. "CPU per turn" is the machine's CPU
time over all its cores during that level, divided by the turns completed.

## Setup

- **Google Cloud, one zone (europe-west3-a), one VPC network.** Every machine ran Ubuntu
  24.04 with Docker.
  - **Platform:** `n2-custom-16-32768` (16 vCPU, 32 GB), a fresh VM per platform.
  - **Mock:** `e2-standard-4`. It answered at once: 0 ms model latency, 0 ms tool latency.
  - **Load generator:** `e2-standard-16`, k6 1.0.0.
- **Load shape: a closed loop.** Each virtual user (VU) runs one conversation at a time and
  sends each turn as soon as the previous answer arrives. Each level ramps for 15 s and holds
  for 60 s. Only turns that start, and conversations that end, within a hold count.
- **Every run started with a warm-up conversation, which is not counted.** For OpenClaw there
  was one per gateway.
- **Configurations:**
  - **EDDI:** the docker-compose file of its release tag, as shipped.
  - **Competitors:** their documented scaling settings, so that each could use the 16 vCPUs
    (see below).
  - **n8n:** also run in the setup n8n itself benchmarks with.
- **Run with [`cloud/gcp/rig.sh`](cloud/gcp/rig.sh), as in the README.** Raw data for every
  run is in [`results/`](results): the k6 summary, the per-level table, CPU samples and the
  mock's counters.

## Per platform

### EDDI 6.7.1

**Setup:**
- EDDI's own `docker-compose.yml` at tag 6.7.1: EDDI plus MongoDB 7.0, authentication off.
  Requests went straight to port 7070. No tuning.
- The agent:
  - a behavior rule sends every input to the LLM task (openai-compatible provider, the mock);
  - an httpcalls step `lookup_order` is offered to the model as its only tool;
  - built-in tools are off;
  - history and the tool-result guardrail are at their defaults.
- Every conversation is created (`POST /agents/{id}/start`) and ended (`endConversation`)
  explicitly. That is 7 HTTP requests per conversation, hence "HTTP req/s".

| VUs | Conversations/s | Turns/s | HTTP req/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 155.9 | 779.5 | 1,091.4 | 8 | 16 | 22 | 22 | 79 | 57 | 11.7 |
| 50 | 281.3 | 1,406.8 | 1,969.3 | 23 | 49 | 60 | 59 | 205 | 92 | 10.5 |
| 100 | 294.9 | 1,474.7 | 2,064.4 | 48 | 95 | 115 | 114 | 396 | 96 | 10.4 |
| 200 | 293.5 | 1,468.0 | 2,055.1 | 97 | 233 | 327 | 290 | 930 | 96 | 10.4 |
| 400 | 286.6 | 1,433.3 | 2,006.5 | 158 | 705 | 1,073 | 817 | 2,375 | 95 | 10.6 |
| 800 | 283.6 | 1,419.1 | 1,986.0 | 276 | 1,672 | 2,569 | 1,868 | 5,204 | 95 | 10.7 |

120,431 conversations completed, none failed. The rate held flat to 800 VUs.

### Rasa Open Source 3.6.21 (no LLM)

**Setup:**
- Rasa with 8 Sanic workers (`SANIC_WORKERS=8`), the most Rasa's sizing guidance names. Rasa
  requires a Redis lock store for more than one worker.
- A MongoDB tracker store and the REST channel.
- The rasa-sdk 3.6.2 action server for the tool.

**The bot:**
- Five intents, recognised by Rasa's trained DIET classifier.
- The order number comes from a regular expression.
- The dialogue follows rules. Step 3 is a custom action that calls the tool.

**Rasa OSS has no LLM, so this run does far less work than the others: no model calls and no
prompt history.** It shows what a classic intent-based bot costs per turn.

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 57.6 | 287.8 | 21 | 79 | 121 | 121 | 275 | 63 | 35.2 |
| 25 | 59.5 | 297.8 | 58 | 243 | 427 | 427 | 669 | 65 | 35.1 |
| 50 | 60.0 | 299.5 | 102 | 520 | 694 | 694 | 1,077 | 66 | 35.2 |
| 100 | 59.3 | 296.5 | 196 | 1,116 | 1,307 | 1,307 | 1,919 | 66 | 35.5 |
| 200 | 59.1 | 296.0 | 367 | 2,098 | 2,497 | 2,497 | 4,073 | 66 | 35.6 |

**What limits it:** all eight Rasa worker processes ran at 100–136 % CPU each (one Python
process per worker). The action server used 14 % and MongoDB 36 %.

### Dify 1.21.0

**Setup:**
- Dify's docker compose at tag 1.21.0, tuned as Dify's docs recommend for load:
  - `SERVER_WORKER_AMOUNT=16` (one API worker per vCPU; the default is 1);
  - `SERVER_WORKER_CONNECTIONS=100`;
  - `POSTGRES_MAX_CONNECTIONS=1000`.
- `SSRF_PROXY_ALLOW_PRIVATE_IPS` lets the tool call through Dify's SSRF proxy to the mock's
  address.

**The app:**
- An Agent app with function calling (`function_call` strategy).
- The model is the `openai_api_compatible` plugin 0.0.89 with "Tool Call" function calling.
- The tool is a custom OpenAPI tool with the single operation `lookup_order`.
- Agent apps only stream, so k6 reads the event stream until it ends.
- Requests set `auto_generate_name: false`. Dify otherwise asks the LLM for a conversation
  title after the first message, a seventh LLM call that is not part of the workflow.

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 13.9 | 69.4 | 138 | 205 | 251 | 236 | 849 | 50 | 114.6 |
| 25 | 21.9 | 109.3 | 220 | 331 | 384 | 371 | 1,334 | 87 | 126.8 |
| 50 | 23.5 | 117.8 | 409 | 641 | 771 | 724 | 2,577 | 98 | 132.9 |
| 100 | 23.4 | 117.5 | 835 | 1,223 | 1,415 | 1,380 | 5,023 | 100 | 135.8 |
| 200 | 22.0 | 110.5 | 1,733 | 2,725 | 3,664 | 2,998 | 10,658 | 99 | 143.8 |

### n8n 3.6.4

**Setup:**
- The setup n8n uses for its own benchmarks (`scaling-single-main` at tag `n8n@3.6.4`):
  queue mode, one main process, two workers with task runners, Redis and Postgres.
- Run twice:
  - unchanged (2 workers);
  - with 6 workers, since n8n scales by adding queue workers. Each extra worker is defined
    like n8n's own.

**The workflow:**
- Webhook → AI Agent → Respond to Webhook.
- The AI Agent has an OpenAI Chat Model (the mock, Chat Completions API), Postgres Chat
  Memory keyed by the session id (in-process memory does not work across workers), and an
  HTTP Request tool `lookup_order`.

**2 workers (n8n's own setup):**

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 5 | 16.2 | 81.1 | 59 | 91 | 105 | 104 | 358 | 28 | 55.7 |
| 10 | 17.6 | 88.3 | 110 | 167 | 195 | 195 | 657 | 31 | 56.2 |
| 20 | 17.5 | 87.8 | 219 | 290 | 305 | 305 | 1,195 | 32 | 58.8 |
| 40 | 17.4 | 87.3 | 451 | 525 | 554 | 553 | 2,380 | 34 | 61.6 |
| 80 | 17.4 | 87.4 | 910 | 987 | 1,021 | 1,018 | 4,703 | 36 | 65.2 |

**What limits it:** both workers ran at 120–140 % CPU each, meaning their Node.js event loops
were saturated. The main process used 71 % and Postgres about 2 cores.

**6 workers:**

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 19.8 | 99.2 | 100 | 128 | 140 | 137 | 582 | 54 | 87.1 |
| 20 | 22.1 | 110.4 | 183 | 222 | 245 | 239 | 1,004 | 63 | 90.6 |
| 40 | 21.1 | 105.5 | 374 | 444 | 475 | 470 | 2,087 | 70 | 106.3 |
| 80 | 19.1 | 95.6 | 833 | 919 | 970 | 958 | 4,345 | 72 | 121.1 |
| 160 | 18.6 | 93.3 | 1,707 | 1,840 | 1,929 | 1,885 | 8,807 | 73 | 124.5 |

**What limits it:** the main process, which receives every webhook, ran at 100 % of a core,
and Postgres used about 8 cores. n8n saves every execution by default.
- The workers dropped to about 65 % each.
- Going further would need n8n's separate webhook processes behind a load balancer, and
  probably not saving execution data. We did not try either.

### OpenClaw 2026.12.12

**Setup:**
- Eight gateways on the machine, each with its own state directory: OpenClaw scales by one
  gateway per state volume.
- `maxConcurrent` 1024. Each VU is pinned to one gateway.
- Token auth and the OpenAI-compatible endpoint `/v1/chat/completions`. The server keeps the
  history of each session, and the client sends only the new message.

**The tool:**
- OpenClaw has no custom HTTP tool in configuration, so the model calls the built-in
  `web_fetch` tool with the order URL.
- `web_fetch` refuses private addresses by default. The SSRF policy allows exactly the
  mock's address.
- Tool profile `minimal` plus `web_fetch`, with Tool Search off, so the model is offered
  `web_fetch` directly.
- Skills, bootstrap files, memory and compaction are off.

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 8 | 4.7 | 23.7 | 307 | 513 | 627 | 498 | 2,430 | 55 | 371.6 |
| 16 | 6.2 | 30.8 | 490 | 778 | 992 | 767 | 3,565 | 76 | 396.5 |
| 32 | 6.6 | 32.9 | 943 | 1,368 | 1,646 | 1,358 | 6,055 | 79 | 386.5 |
| 64 | 6.8 | 34.0 | 1,845 | 2,435 | 2,925 | 2,384 | 10,975 | 81 | 378.2 |
| 128 | 6.7 | 33.8 | 3,732 | 4,599 | 5,114 | 4,603 | 20,423 | 81 | 382.8 |

**OpenClaw sends a much larger prompt:** 9–11 KB per model request, against 1–2 KB for the
others (see below). Most of it is its own system prompt and tool description.

## What the mock counted

Over each whole run (ramps included, warm-up excluded):

| Platform | LLM calls per conversation | Tool requests per conversation | Messages in the turn-5 request | Size of the turn-5 request |
|---|---:|---:|---:|---:|
| EDDI | 6.00 | 1.00 | 10 | 1.7 KB |
| Dify | 6.00 | 1.00 | 12 | 1.8 KB |
| n8n (both runs) | 6.00 | 1.00 | 12 | 1.8 KB |
| Rasa OSS | 0 | 1.00 | – | – |
| OpenClaw | 6.00 | 1.00 | 13 | 11.1 KB |

- **History and the tool exchange.** Dify, n8n and OpenClaw send turn 3's tool call and tool
  result again with every later turn. EDDI sends the earlier turns as user and assistant
  text. This works for this workflow: the order number and the tool's answer reach the model
  either way.
- **Nothing was lost.** No answer had to say UNKNOWN, which is how the mock reports lost
  history or a lost tool result.
- **One stray request.** In EDDI's run, 1 of 722,588 LLM requests matched no step. No turn
  failed, and we did not find out what it was.

## Caveats

- **0 ms model latency measures what each platform costs per turn, not real-world
  latency.** With a real model, every turn also waits for the model, typically 0.5–5 s per
  call, and two calls in turn 3.
  - A platform must then keep many more conversations open at once for the same throughput.
  - How well it does that (memory per open conversation, connection limits) was not part of
    this test.
- **Each platform was built the most direct way its documentation describes.** Other ways
  exist: Dify chatflows, n8n webhook processes or other memory stores, OpenClaw MCP servers,
  Rasa Pro's LLM-based CALM. Better configurations are welcome as pull requests.
- **EDDI ran as shipped.** That includes its default audit trail, which records every turn.
  The competitors ran with the scaling settings their documentation recommends.
- **Each run was done once.** Repeat runs of this kind usually differ by a few percent.

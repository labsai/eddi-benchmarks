# Results: 17 December 2026

The order-support workflow (five turns, one tool call; see the [README](README.md)) on five
platforms, each alone on the same kind of machine. Measured on 17 December 2026 with the
corrected harness described below. This replaces the first run of 15 December
([RESULTS-2026-12-15.md](RESULTS-2026-12-15.md)).

## Bottom line

- **No turn failed: 0 out of 2,307,490 turns, in all 8 runs.** In every conversation, the
  order number survived all five turns and the tool really ran. For every LLM platform, the mock
  counted exactly 6.00 LLM calls and 1.00 tool request per conversation (Rasa: 0 and 1.00).
- **EDDI 6.7.1 completed 372.5 conversations per second (1,862 turns per second).** That is
  5.9× Rasa Open Source (which makes no LLM calls), 13.5× Dify, 15.5× n8n with six workers and
  50× OpenClaw.
- **EDDI's newest development build is 12 % slower than the 6.7.1 release.**
  - `6.7.0-b6475`, built from `main` at commit `6144986c` on 16 December, ran twice: 329.8 and
    323.9 conversations per second.
  - The runs were on one VM in the order build, release, build, so the order of the runs does
    not explain the gap.
  - Both EDDI and MongoDB spent more CPU per turn: 9.1–9.5 ms in total, against 8.1 ms for 6.7.1.
- **CPU per turn:** EDDI 8.1 ms (development build 9.1–9.5 ms), Rasa 32 ms, n8n 59–76 ms,
  Dify 113 ms, OpenClaw 346 ms.
- **Median turn at the first load level:** EDDI 7 ms, Rasa 21 ms, n8n 60 ms, Dify 119 ms,
  OpenClaw 260 ms. The mock answers at once, so this is the platform's own time, tool call included.
- **Every platform was faster than on 15 December**, by 0–26 %, on the same versions. The
  first run's VMs had no fixed CPU platform; these ran on Intel Ice Lake. Results from
  different days or machines should not be compared with each other (see the
  [comparison](#compared-with-15-december)).

| Platform | Configuration | Conversations/s | Turns/s | Turn p95 at that load | CPU per turn | Machine CPU | What limits it (cores per container) |
|---|---|---:|---:|---:|---:|---:|---|
| **EDDI 6.7.1** (release) | as shipped | **372.5** | **1,862.5** | 76 ms (100 VUs) | **8.1 ms** | 95 % | CPU: EDDI 8.8, MongoDB 6.1 |
| EDDI 6.7.0-b6475 (development build) | as shipped | 329.8 / 323.9 | 1,648.3 / 1,619.4 | 77 ms (100 VUs) | 9.1 / 9.5 ms | 94–96 % | CPU: EDDI 8.8–8.9, MongoDB 6.1–6.3 |
| Rasa OSS 3.6.21 (no LLM) | 8 Sanic workers | 63.1 | 315.7 | 188 ms (25 VUs) | 32.3 ms | 64 % | its 8 workers: Rasa 9.3 (1.16 per worker); MongoDB 0.35 |
| Dify 1.21.0 | 16 API workers | 27.5 | 138.1 | 535 ms (50 VUs) | 112.9 ms | 97 % | CPU: API 11.7, Postgres 2.6, plugin daemon 1.0 |
| n8n 3.6.4 | 6 queue workers | 24.1 | 120.4 | 374 ms (40 VUs) | 75.8 ms | 57 % | main process 1.05 (one event loop); Postgres 2.7; workers 0.78 each |
| n8n 3.6.4 | n8n's own benchmark setup (2 workers) | 17.6 | 87.6 | 292 ms (20 VUs) | 59.3 ms | 32 % | its 2 workers, 1.24 each; Postgres 1.5; main 0.76 |
| OpenClaw 2026.12.12 | 8 gateways | 7.5 | 37.1 | 2,351 ms (64 VUs) | 345.7 ms | 80 % | its 8 gateways, 1.56 each |

Each row is the load level with the highest throughput (for the development build: run 1 /
run 2). "CPU per turn" is the machine's CPU time over all its cores during that level, divided
by the turns completed. Cores per container are read from the cgroups during the same level.

## What changed since 15 December

**The harness** (all of it in this repository; CI tests it, see the README):

- **Sessions and order numbers.** Every k6 run has its own id, used in every session id and as
  the seed of the order numbers. On 15 December the warm-up and the first measured
  conversation shared both.
- **Warm-up.** One conversation on every server: for OpenClaw, on each of the 8 gateways
  (`SMOKE ALL OK 8/8`). On 15 December that was done by hand.
- **Fixed inputs.**
  - Every platform VM has the same minimum CPU platform (Intel Ice Lake).
  - Dify's model plugin is pinned to the version of the first run, 0.0.89. The marketplace
    released 0.0.90 during the day.
- **More measured.**
  - CPU and memory per container on the platform VM.
  - I/O wait, steal and memory for the whole platform VM.
  - The CPU of the mock and of the load generator.
  - Each VM's environment, with image digests.
  - The mock's in-flight maximum, reset for each run.
- **Every run is listed** in [`results/runs.log`](results/runs.log). The mock's counters
  between consecutive runs grew by exactly the next run's warm-up, so nothing else hit the mock.

**The procedure.**

- **Fresh VMs.** Every configuration ran on its own fresh VM, n8n with 6 workers included.
- **EDDI.** The three EDDI runs shared one VM, in the order development build, 6.7.1,
  development build. Between runs everything was removed: the containers, the MongoDB volume
  and the image, and the page cache was dropped.
- **Run times.** The runs followed each other between 13:00 and 14:06 UTC, against one mock and
  one load generator.

## Setup

- **Google Cloud, one zone (europe-west3-a), one VPC network.** Every machine ran Ubuntu 24.04,
  kernel 7.0.0-1021-gcp and Docker 29.10.2.
  - **Platform:** `n2-custom-16-32768` (16 vCPU, 32 GB), minimum CPU platform Intel Ice Lake, a
    fresh VM per platform.
  - **Mock:** `e2-standard-4` (Intel Broadwell). It answered at once: 0 ms model latency, 0 ms tool latency. Its
    own time per LLM request was 0.18–0.23 ms (0.86 ms for OpenClaw's 9–11 KB requests). Its
    CPU peaked at 45 % (during EDDI).
  - **Load generator:** `e2-standard-16` (Intel Broadwell), k6 1.0.0. Its CPU peaked at 17 % (during EDDI).
- **Load shape: a closed loop.** Each virtual user (VU) runs one conversation at a time and
  sends each turn as soon as the previous answer arrives. Each level ramps for 15 s and holds for
  60 s. Only turns that start, and conversations that end, within a hold count.
- **A warm-up before every run, not counted:** one conversation per server.
- **Configurations:** as on 15 December.
  - **EDDI:** the docker-compose file of its release tag, as shipped. For the development
    build: the compose file of the commit it was built from.
  - **The other platforms:** their documented scaling settings.
  - **n8n:** also in the setup n8n itself benchmarks with.
- **Raw data** for every run is in `results/dec17-*`: the k6 summary and log, the per-level
  table, CPU each second on all three VMs, CPU and memory per container, each VM's
  environment, the mock's settings and counters, and `report.json`.

## Per platform

### EDDI 6.7.1 and the development build 6.7.0-b6475

**Setup:**
- EDDI's own `docker-compose.yml`: EDDI plus MongoDB 7.0.43, authentication off. Requests went
  straight to port 7070. No tuning.
  - 6.7.1: the image `labsai/eddi@sha256:3f2a38d1…`, with the compose file at tag `6.7.1`.
  - 6.7.0-b6475: `labsai/eddi@sha256:75deb58f…`, with the compose file at commit `6144986c`.
    This was the newest image published on 17 December. `main` has newer commits, but none of
    them was published as an image.
- The agent:
  - a behavior rule sends every input to the LLM task (openai-compatible provider, the mock);
  - an httpcalls step `lookup_order` is offered to the model as its only tool;
  - built-in tools are off;
  - history and the tool-result guardrail are at their defaults.
- Every conversation is created (`POST /agents/{id}/start`) and ended (`endConversation`)
  explicitly. That is 7 HTTP requests per conversation, hence "HTTP req/s".

**6.7.1:**

| VUs | Conversations/s | Turns/s | HTTP req/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 181.9 | 909.1 | 1,272.9 | 7 | 14 | 17 | 17 | 65 | 52 | 9.2 |
| 50 | 354.1 | 1,770.9 | 2,479.1 | 18 | 39 | 50 | 49 | 165 | 92 | 8.3 |
| 100 | 372.5 | 1,862.5 | 2,607.5 | 37 | 76 | 94 | 92 | 311 | 95 | 8.1 |
| 200 | 372.3 | 1,862.2 | 2,606.9 | 77 | 180 | 250 | 223 | 727 | 96 | 8.2 |
| 400 | 360.8 | 1,804.1 | 2,525.6 | 127 | 555 | 865 | 641 | 1,895 | 94 | 8.4 |
| 800 | 357.7 | 1,790.0 | 2,505.4 | 223 | 1,304 | 2,043 | 1,472 | 4,144 | 94 | 8.4 |

151,063 conversations completed, none failed.

**6.7.0-b6475, run 1 (before 6.7.1):**

| VUs | Conversations/s | Turns/s | HTTP req/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 133.0 | 665.0 | 931.1 | 10 | 18 | 24 | 23 | 95 | 50 | 12.2 |
| 50 | 304.6 | 1,523.2 | 2,132.3 | 22 | 40 | 50 | 49 | 186 | 90 | 9.5 |
| 100 | 329.8 | 1,648.3 | 2,307.8 | 43 | 77 | 93 | 91 | 348 | 94 | 9.1 |
| 200 | 328.8 | 1,643.4 | 2,300.8 | 89 | 188 | 251 | 224 | 792 | 96 | 9.3 |
| 400 | 323.0 | 1,615.3 | 2,261.2 | 145 | 580 | 877 | 662 | 2,030 | 95 | 9.4 |
| 800 | 313.4 | 1,567.1 | 2,193.9 | 265 | 1,404 | 2,166 | 1,551 | 4,592 | 94 | 9.6 |

**6.7.0-b6475, run 2 (after 6.7.1):**

| VUs | Conversations/s | Turns/s | HTTP req/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 131.6 | 657.8 | 921.0 | 10 | 19 | 25 | 25 | 98 | 52 | 12.6 |
| 50 | 301.7 | 1,509.2 | 2,112.7 | 23 | 41 | 50 | 50 | 189 | 91 | 9.6 |
| 100 | 322.8 | 1,613.5 | 2,259.0 | 44 | 78 | 95 | 93 | 356 | 95 | 9.4 |
| 200 | 323.9 | 1,619.4 | 2,267.1 | 90 | 190 | 254 | 227 | 807 | 96 | 9.5 |
| 400 | 319.8 | 1,598.0 | 2,237.6 | 143 | 600 | 918 | 675 | 2,076 | 95 | 9.5 |
| 800 | 310.0 | 1,553.1 | 2,173.7 | 256 | 1,467 | 2,282 | 1,635 | 4,715 | 94 | 9.7 |

**The development build against the release.**
- The two runs of the development build differ by 1.8 %. They are 11–13 % below 6.7.1, which
  ran between them on the same VM.
- At the same CPU use (about 95 %), the build does less:
  - EDDI's container used 8.8 cores in all three runs and MongoDB 6.1 cores.
  - Per turn, that is 5.4 ms (EDDI) plus 3.7 ms (MongoDB) for the build, against 4.7 plus 3.3
    ms for 6.7.1.
- Both parts grew by the same share, which points to more database work per turn rather than
  to EDDI's own code alone.
- The build's request at the tool step is slightly larger (1.55 KB against 1.50 KB). The
  history is otherwise identical.
- **What limits it:** CPU. The machine was at 94–96 %, split between EDDI (8.8 cores) and
  MongoDB (6.1–6.3 cores).
- **Memory:** at most 3.6 GB for EDDI and 6.3 GB for MongoDB. MongoDB's cache grows with the
  stored conversations: 151,000 in the 6.7.1 run.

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
| 10 | 56.2 | 281.0 | 21 | 100 | 115 | 115 | 255 | 55 | 31.5 |
| 25 | 63.1 | 315.7 | 57 | 188 | 280 | 280 | 636 | 64 | 32.3 |
| 50 | 63.0 | 315.4 | 107 | 510 | 662 | 662 | 1,148 | 64 | 32.4 |
| 100 | 63.1 | 315.3 | 189 | 977 | 1,182 | 1,182 | 2,164 | 64 | 32.5 |
| 200 | 62.3 | 311.9 | 365 | 1,989 | 2,287 | 2,287 | 3,507 | 64 | 32.8 |

**What limits it:** its eight worker processes.
- The Rasa container used 9.3 cores, 1.16 per worker.
- MongoDB used 0.35 cores and the action server 0.12. The machine stayed at 64 %.
- More workers than the 8 that Rasa's guidance names were not tried.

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
- The model is the `openai_api_compatible` plugin 0.0.89 (pinned) with "Tool Call" function
  calling.
- The tool is a custom OpenAPI tool with the single operation `lookup_order`.
- Agent apps only stream, so k6 reads the event stream until it ends.
- Requests set `auto_generate_name: false`. Dify otherwise asks the LLM for a conversation
  title after the first message, a seventh LLM call that is not part of the workflow.

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 16.1 | 80.9 | 119 | 177 | 210 | 204 | 715 | 49 | 96.8 |
| 25 | 25.3 | 126.7 | 191 | 280 | 332 | 320 | 1,149 | 85 | 107.8 |
| 50 | 27.5 | 138.1 | 349 | 535 | 656 | 615 | 2,175 | 97 | 112.9 |
| 100 | 27.3 | 137.3 | 713 | 1,029 | 1,219 | 1,156 | 4,262 | 100 | 116.2 |
| 200 | 26.4 | 132.5 | 1,407 | 2,528 | 3,432 | 2,907 | 9,685 | 99 | 119.0 |

**What limits it:** CPU, almost all of it Dify's API process.
- The API used 11.7 cores, Postgres 2.6 and the plugin daemon, which makes the model calls, 1.0.
- **Memory:** at most 9.2 GB for the API container, 12.4 GB for all of Dify.

### n8n 3.6.4

**Setup:**
- The setup n8n uses for its own benchmarks (`scaling-single-main` at tag `n8n@3.6.4`): queue
  mode, one main process, two workers with task runners, Redis and Postgres.
- Run twice, each on its own fresh VM:
  - unchanged (2 workers);
  - with 6 workers, since n8n scales by adding queue workers. Each extra worker is defined like
    n8n's own.

**The workflow:**
- Webhook → AI Agent → Respond to Webhook.
- The AI Agent has an OpenAI Chat Model (the mock, Chat Completions API), Postgres Chat Memory
  keyed by the session id (in-process memory does not work across workers), and an HTTP Request
  tool `lookup_order`.

**2 workers (n8n's own setup):**

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 5 | 15.9 | 79.6 | 60 | 92 | 106 | 105 | 366 | 28 | 57.2 |
| 10 | 17.2 | 86.0 | 113 | 180 | 212 | 212 | 704 | 31 | 57.6 |
| 20 | 17.6 | 87.6 | 218 | 292 | 312 | 312 | 1,212 | 32 | 59.3 |
| 40 | 17.3 | 86.4 | 456 | 533 | 564 | 564 | 2,415 | 34 | 62.6 |
| 80 | 17.1 | 85.7 | 929 | 1,007 | 1,041 | 1,041 | 4,792 | 36 | 66.7 |

**What limits it:** its two workers, at 1.24 cores each, meaning their Node.js event loops were
saturated. Postgres used 1.5 cores and the main process 0.76.

**6 workers:**

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 22.4 | 111.7 | 88 | 117 | 130 | 128 | 496 | 48 | 69.1 |
| 20 | 23.5 | 117.3 | 168 | 199 | 217 | 213 | 911 | 52 | 70.8 |
| 40 | 24.1 | 120.4 | 329 | 374 | 396 | 395 | 1,738 | 57 | 75.8 |
| 80 | 23.4 | 117.5 | 675 | 743 | 788 | 782 | 3,520 | 60 | 81.7 |
| 160 | 22.2 | 110.6 | 1,438 | 1,542 | 1,599 | 1,590 | 7,454 | 61 | 88.9 |

**What limits it:** the main process, which receives every webhook.
- The main process ran at 1.0–1.1 cores, a saturated event loop.
- The six workers were at 0.78 cores each. Postgres used 2.7 cores at the best level and up to
  3.9 at 160 VUs. The 15 December report said "about 8 cores": the per-container data does not
  confirm that.
- n8n saves every execution by default. Going further would need n8n's separate webhook
  processes behind a load balancer, and probably not saving execution data. We did not try
  either.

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
- `web_fetch` refuses private addresses by default. The SSRF policy allows exactly the mock's
  address.
- Tool profile `minimal` plus `web_fetch`, with Tool Search off, so the model is offered
  `web_fetch` directly.
- Skills, bootstrap files, memory and compaction are off.

| VUs | Conversations/s | Turns/s | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | CPU % | CPU ms/turn |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 8 | 5.6 | 28.1 | 260 | 455 | 538 | 459 | 2,086 | 62 | 352.0 |
| 16 | 6.9 | 34.4 | 442 | 738 | 895 | 707 | 3,263 | 75 | 350.4 |
| 32 | 7.4 | 37.1 | 822 | 1,229 | 1,589 | 1,214 | 5,752 | 79 | 341.9 |
| 64 | 7.5 | 37.1 | 1,690 | 2,351 | 2,677 | 2,363 | 9,744 | 80 | 345.7 |
| 128 | 7.4 | 37.6 | 3,355 | 4,166 | 4,721 | 4,182 | 18,218 | 80 | 342.2 |

**What limits it:** the gateways.
- Each of the eight ran at 1.56 cores, so it is bound by its Node.js main thread. The machine
  was at 80 %. More gateways were not tried.
- **OpenClaw sends a much larger prompt:** 9–11 KB per model request, against 1–2 KB for the
  others. Most of it is its own system prompt and tool description.
- **Memory:** about 2.8 GB per gateway, 22.3 GB in all.

## What the mock counted

Over each whole run (ramps included, warm-up excluded):

| Platform | LLM calls per conversation | Tool requests per conversation | Messages in the turn-5 request | Size of the turn-5 request |
|---|---:|---:|---:|---:|
| EDDI (6.7.1 and the development build) | 6.00 | 1.00 | 10 | 1.7 KB |
| Dify | 6.00 | 1.00 | 12 | 1.8 KB |
| n8n (both runs) | 6.00 | 1.00 | 12 | 1.8 KB |
| Rasa OSS | 0 | 1.00 | – | – |
| OpenClaw | 6.00 | 1.00 | 13 | 11.1 KB |

- **History and the tool exchange.** Dify, n8n and OpenClaw send turn 3's tool call and tool
  result again with every later turn. EDDI sends the earlier turns as user and assistant text.
  This works for this workflow, because no later turn needs anything that only the tool result
  holds. It is also less for EDDI to send.
- **Nothing was lost.** No answer had to say UNKNOWN, no request matched no step, and the mock
  rejected no request.

## Compared with 15 December

The same versions (for EDDI: 6.7.1), the same configurations and the same load levels:

| Platform | Conversations/s, 15 Dec | 17 Dec | Change | CPU per turn, 15 Dec | 17 Dec |
|---|---:|---:|---:|---:|---:|
| EDDI 6.7.1 | 294.9 | 372.5 | +26 % | 10.4 ms | 8.1 ms |
| Rasa OSS (no LLM) | 60.0 | 63.1 | +5 % | 35.2 ms | 32.3 ms |
| Dify | 23.5 | 27.5 | +17 % | 132.9 ms | 112.9 ms |
| n8n, 6 workers | 22.1 | 24.1 | +9 % | 90.6 ms | 75.8 ms |
| n8n, 2 workers | 17.6 | 17.6 | 0 % | 56.2 ms | 59.3 ms |
| OpenClaw | 6.8 | 7.5 | +10 % | 378.2 ms | 345.7 ms |

- **What changed between the two days:**
  - the machines: no fixed CPU platform on 15 December, Intel Ice Lake on 17 December;
  - the harness fixes above, which do not change the work per conversation;
  - and chance: each configuration ran once (EDDI's development build twice, 1.8 % apart).
- **What it means.** The gains differ by platform, from 0 to 26 %, so ratios between platforms
  depend on the machine as well. Within one day, on one CPU platform, they are comparable.
  Across days they are not.
- **How to check the harness.** The selftest (see the README) is the check that the harness
  changes did not change what is measured. Comparing these two days is not.

## Runs

Every run of 17 December, from [`results/runs.log`](results/runs.log):

| Time (UTC) | Run | Platform VM | Result |
|---|---|---|---|
| 13:00 | `dec17-eddi-b6475` | bench-eddi (fresh) | ok |
| 13:09 | `dec17-dify` | bench-dify (fresh) | ok |
| 13:17 | `dec17-eddi-6.7.1` | bench-eddi (reinstalled) | ok |
| 13:26 | `dec17-n8n-6w` | bench-n8n6 (fresh) | ok |
| 13:34 | `dec17-eddi-b6475-r2` | bench-eddi (reinstalled) | ok |
| 13:43 | `dec17-openclaw-8gw` | bench-openclaw (fresh) | ok |
| 13:50 | `dec17-rasa-8w` | bench-rasa (fresh) | ok |
| 13:58 | `dec17-n8n-2w` | bench-n8n2 (fresh) | ok |

**No other traffic.**
- Before the first run, the mock had answered 7 requests: the first run's warm-up (6) and Dify's
  credential check during setup (1).
- Between runs it answered exactly the next run's warm-up conversations.

## Caveats

- **0 ms model latency measures what each platform costs per turn, not real-world latency.**
  With a real model, every turn also waits for the model, typically 0.5–5 s per call, and two
  calls in turn 3.
  - A platform must then keep many more conversations open at once for the same throughput.
  - How well it does that (memory per open conversation, connection limits) was not part of
    this test. The memory figures above are peaks under this load, not per open conversation.
- **The competitors' throughput is the throughput of these configurations.** Rasa (64 %), n8n
  (32 % and 57 %) and OpenClaw (80 %) did not use the whole machine.
  - Their limits are named above: Rasa's 8 workers, n8n's main process and OpenClaw's
    gateways.
  - More workers or gateways, or n8n's webhook processes, were not tried.
  - CPU per turn compares the platforms better than throughput does.
- **Authentication was not the same.**
  - EDDI ran as shipped, with authentication off.
  - Dify checks an API key on every request, behind its nginx.
  - OpenClaw checks a token.
  - n8n's webhook and Rasa's REST channel had no authentication.
- **Latency depends on the load level.** In a closed loop, latency grows with the number of
  VUs. The "p95 at that load" column compares different VU counts and says nothing about one
  platform against another. Compare latencies at the same VU count, in the tables above.
- **EDDI's development build is unreleased.** It is the newest EDDI there is, but `main` keeps
  changing. Commits after `6144986c` touch the conversation store, and their effect is not
  measured here.
- **Each platform was built the most direct way its documentation describes.** Other ways
  exist: Dify chatflows, n8n webhook processes or other memory stores, OpenClaw MCP servers,
  Rasa Pro's LLM-based CALM. Better configurations are welcome as pull requests.
- **EDDI ran as shipped.** That includes its default audit trail, which records every turn.
  The competitors ran with the scaling settings their documentation recommends.

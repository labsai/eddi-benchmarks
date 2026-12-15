openclaw (openclaw-8gw): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 8 | 4.7 | 23.7 | 23.7 | 0.00 | 307 | 513 | 627 | 498 | 2430 |  |
| 16 | 6.2 | 30.8 | 30.8 | 0.00 | 490 | 778 | 992 | 767 | 3565 |  |
| 32 | 6.6 | 32.9 | 32.9 | 0.00 | 943 | 1368 | 1646 | 1358 | 6055 |  |
| 64 | 6.8 | 34.0 | 34.0 | 0.00 | 1845 | 2435 | 2925 | 2384 | 10975 |  |
| 128 | 6.7 | 33.8 | 33.8 | 0.00 | 3732 | 4599 | 5114 | 4603 | 20423 |  |

Totals over the whole run: {"turns_ok":11840,"turns_failed":0,"conversations_ok":2368,"conversations_failed":0,"requests":11840}

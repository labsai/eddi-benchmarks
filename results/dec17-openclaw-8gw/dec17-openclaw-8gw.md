openclaw (dec17-openclaw-8gw, run 20261217T134307Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 8 | 5.6 | 28.1 | 28.1 | 0.00 | 260 | 455 | 538 | 459 | 2086 |  |
| 16 | 6.9 | 34.4 | 34.4 | 0.00 | 442 | 738 | 895 | 707 | 3263 |  |
| 32 | 7.4 | 37.1 | 37.1 | 0.00 | 822 | 1229 | 1589 | 1214 | 5752 |  |
| 64 | 7.5 | 37.1 | 37.1 | 0.00 | 1690 | 2351 | 2677 | 2363 | 9744 |  |
| 128 | 7.4 | 37.6 | 37.6 | 0.00 | 3355 | 4166 | 4721 | 4182 | 18218 |  |

Totals over the whole run: {"turns_ok":13280,"turns_failed":0,"conversations_ok":2656,"conversations_failed":0,"requests":13280}

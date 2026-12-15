n8n (n8n-6w): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 19.8 | 99.2 | 99.2 | 0.00 | 100 | 128 | 140 | 137 | 582 |  |
| 20 | 22.1 | 110.4 | 110.4 | 0.00 | 183 | 222 | 245 | 239 | 1004 |  |
| 40 | 21.1 | 105.5 | 105.5 | 0.00 | 374 | 444 | 475 | 470 | 2087 |  |
| 80 | 19.1 | 95.6 | 95.6 | 0.00 | 833 | 919 | 970 | 958 | 4345 |  |
| 160 | 18.6 | 93.3 | 93.3 | 0.00 | 1707 | 1840 | 1929 | 1885 | 8807 |  |

Totals over the whole run: {"turns_ok":38095,"turns_failed":0,"conversations_ok":7619,"conversations_failed":0,"requests":38095}

eddi (dec17-eddi-b6475, run 20261217T130045Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 133.0 | 665.0 | 931.1 | 0.00 | 10 | 18 | 24 | 23 | 95 |  |
| 50 | 304.6 | 1523.2 | 2132.3 | 0.00 | 22 | 40 | 50 | 49 | 186 |  |
| 100 | 329.8 | 1648.3 | 2307.8 | 0.00 | 43 | 77 | 93 | 91 | 348 |  |
| 200 | 328.8 | 1643.4 | 2300.8 | 0.00 | 89 | 188 | 251 | 224 | 792 |  |
| 400 | 323.0 | 1615.3 | 2261.2 | 0.00 | 145 | 580 | 877 | 662 | 2030 |  |
| 800 | 313.4 | 1567.1 | 2193.9 | 0.00 | 265 | 1404 | 2166 | 1551 | 4592 |  |

Totals over the whole run: {"turns_ok":654425,"turns_failed":0,"conversations_ok":130885,"conversations_failed":0,"requests":916195}

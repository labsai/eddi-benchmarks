dify (dec17-dify, run 20261217T130958Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 16.1 | 80.9 | 80.9 | 0.00 | 119 | 177 | 210 | 204 | 715 |  |
| 25 | 25.3 | 126.7 | 126.7 | 0.00 | 191 | 280 | 332 | 320 | 1149 |  |
| 50 | 27.5 | 138.1 | 138.1 | 0.00 | 349 | 535 | 656 | 615 | 2175 |  |
| 100 | 27.3 | 137.3 | 137.3 | 0.00 | 713 | 1029 | 1219 | 1156 | 4262 |  |
| 200 | 26.4 | 132.5 | 132.5 | 0.00 | 1407 | 2528 | 3432 | 2907 | 9685 |  |

Totals over the whole run: {"turns_ok":46560,"turns_failed":0,"conversations_ok":9312,"conversations_failed":0,"requests":46560}

eddi (eddi-1): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 155.9 | 779.5 | 1091.4 | 0.00 | 8 | 16 | 22 | 22 | 79 |  |
| 50 | 281.3 | 1406.8 | 1969.3 | 0.00 | 23 | 49 | 60 | 59 | 205 |  |
| 100 | 294.9 | 1474.7 | 2064.4 | 0.00 | 48 | 95 | 115 | 114 | 396 |  |
| 200 | 293.5 | 1468.0 | 2055.1 | 0.00 | 97 | 233 | 327 | 290 | 930 |  |
| 400 | 286.6 | 1433.3 | 2006.5 | 0.00 | 158 | 705 | 1073 | 817 | 2375 |  |
| 800 | 283.6 | 1419.1 | 1986.0 | 0.00 | 276 | 1672 | 2569 | 1868 | 5204 |  |

Totals over the whole run: {"turns_ok":602155,"turns_failed":0,"conversations_ok":120431,"conversations_failed":0,"requests":843017}

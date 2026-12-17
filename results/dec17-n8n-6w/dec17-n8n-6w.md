n8n (dec17-n8n-6w, run 20261217T132628Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 22.4 | 111.7 | 111.7 | 0.00 | 88 | 117 | 130 | 128 | 496 |  |
| 20 | 23.5 | 117.3 | 117.3 | 0.00 | 168 | 199 | 217 | 213 | 911 |  |
| 40 | 24.1 | 120.4 | 120.4 | 0.00 | 329 | 374 | 396 | 395 | 1738 |  |
| 80 | 23.4 | 117.5 | 117.5 | 0.00 | 675 | 743 | 788 | 782 | 3520 |  |
| 160 | 22.2 | 110.6 | 110.6 | 0.00 | 1438 | 1542 | 1599 | 1590 | 7454 |  |

Totals over the whole run: {"turns_ok":43755,"turns_failed":0,"conversations_ok":8751,"conversations_failed":0,"requests":43755}

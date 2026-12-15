dify (dify-1): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 13.9 | 69.4 | 69.4 | 0.00 | 138 | 205 | 251 | 236 | 849 |  |
| 25 | 21.9 | 109.3 | 109.3 | 0.00 | 220 | 331 | 384 | 371 | 1334 |  |
| 50 | 23.5 | 117.8 | 117.8 | 0.00 | 409 | 641 | 771 | 724 | 2577 |  |
| 100 | 23.4 | 117.5 | 117.5 | 0.00 | 835 | 1223 | 1415 | 1380 | 5023 |  |
| 200 | 22.0 | 110.5 | 110.5 | 0.00 | 1733 | 2725 | 3664 | 2998 | 10658 |  |

Totals over the whole run: {"turns_ok":39695,"turns_failed":0,"conversations_ok":7939,"conversations_failed":0,"requests":39695}

n8n (dec17-n8n-2w, run 20261217T135835Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 5 | 15.9 | 79.6 | 79.6 | 0.00 | 60 | 92 | 106 | 105 | 366 |  |
| 10 | 17.2 | 86.0 | 86.0 | 0.00 | 113 | 180 | 212 | 212 | 704 |  |
| 20 | 17.6 | 87.6 | 87.6 | 0.00 | 218 | 292 | 312 | 312 | 1212 |  |
| 40 | 17.3 | 86.4 | 86.4 | 0.00 | 456 | 533 | 564 | 564 | 2415 |  |
| 80 | 17.1 | 85.7 | 85.7 | 0.00 | 929 | 1007 | 1041 | 1041 | 4792 |  |

Totals over the whole run: {"turns_ok":32110,"turns_failed":0,"conversations_ok":6422,"conversations_failed":0,"requests":32110}

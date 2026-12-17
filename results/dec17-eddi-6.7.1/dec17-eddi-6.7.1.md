eddi (dec17-eddi-6.7.1, run 20261217T131733Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 181.9 | 909.1 | 1272.9 | 0.00 | 7 | 14 | 17 | 17 | 65 |  |
| 50 | 354.1 | 1770.9 | 2479.1 | 0.00 | 18 | 39 | 50 | 49 | 165 |  |
| 100 | 372.5 | 1862.5 | 2607.5 | 0.00 | 37 | 76 | 94 | 92 | 311 |  |
| 200 | 372.3 | 1862.2 | 2606.9 | 0.00 | 77 | 180 | 250 | 223 | 727 |  |
| 400 | 360.8 | 1804.1 | 2525.6 | 0.00 | 127 | 555 | 865 | 641 | 1895 |  |
| 800 | 357.7 | 1790.0 | 2505.4 | 0.00 | 223 | 1304 | 2043 | 1472 | 4144 |  |

Totals over the whole run: {"turns_ok":755315,"turns_failed":0,"conversations_ok":151063,"conversations_failed":0,"requests":1057441}

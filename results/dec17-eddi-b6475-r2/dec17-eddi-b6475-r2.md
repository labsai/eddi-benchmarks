eddi (dec17-eddi-b6475-r2, run 20261217T133415Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 131.6 | 657.8 | 921.0 | 0.00 | 10 | 19 | 25 | 25 | 98 |  |
| 50 | 301.7 | 1509.2 | 2112.7 | 0.00 | 23 | 41 | 50 | 50 | 189 |  |
| 100 | 322.8 | 1613.5 | 2259.0 | 0.00 | 44 | 78 | 95 | 93 | 356 |  |
| 200 | 323.9 | 1619.4 | 2267.1 | 0.00 | 90 | 190 | 254 | 227 | 807 |  |
| 400 | 319.8 | 1598.0 | 2237.6 | 0.00 | 143 | 600 | 918 | 675 | 2076 |  |
| 800 | 310.0 | 1553.1 | 2173.7 | 0.00 | 256 | 1467 | 2282 | 1635 | 4715 |  |

Totals over the whole run: {"turns_ok":645455,"turns_failed":0,"conversations_ok":129091,"conversations_failed":0,"requests":903637}

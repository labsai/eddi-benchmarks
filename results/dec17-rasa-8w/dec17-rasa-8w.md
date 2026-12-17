rasa (dec17-rasa-8w, run 20261217T135052Z): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 56.2 | 281.0 | 281.0 | 0.00 | 21 | 100 | 115 | 115 | 255 |  |
| 25 | 63.1 | 315.7 | 315.7 | 0.00 | 57 | 188 | 280 | 280 | 636 |  |
| 50 | 63.0 | 315.4 | 315.4 | 0.00 | 107 | 510 | 662 | 662 | 1148 |  |
| 100 | 63.1 | 315.3 | 315.3 | 0.00 | 189 | 977 | 1182 | 1182 | 2164 |  |
| 200 | 62.3 | 311.9 | 311.9 | 0.00 | 365 | 1989 | 2287 | 2287 | 3507 |  |

Totals over the whole run: {"turns_ok":116590,"turns_failed":0,"conversations_ok":23318,"conversations_failed":0,"requests":116590}

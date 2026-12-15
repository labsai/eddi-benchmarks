rasa (rasa-8w): order-support, 5 turns per conversation, closed loop, 15s ramp + 60s hold per level, think time 0 ms

| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 57.6 | 287.8 | 287.8 | 0.00 | 21 | 79 | 121 | 121 | 275 |  |
| 25 | 59.5 | 297.8 | 297.8 | 0.00 | 58 | 243 | 427 | 427 | 669 |  |
| 50 | 60.0 | 299.5 | 299.5 | 0.00 | 102 | 520 | 694 | 694 | 1077 |  |
| 100 | 59.3 | 296.5 | 296.5 | 0.00 | 196 | 1116 | 1307 | 1307 | 1919 |  |
| 200 | 59.1 | 296.0 | 296.0 | 0.00 | 367 | 2098 | 2497 | 2497 | 4073 |  |

Totals over the whole run: {"turns_ok":111850,"turns_failed":0,"conversations_ok":22370,"conversations_failed":0,"requests":111850}

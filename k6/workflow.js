// The order-support workflow as a closed-loop load test. One iteration of a virtual user
// (VU) is one complete conversation: the five user turns of scenario/order-support.json,
// each sent only after the previous answer arrived, with no pause in between (THINK_MS).
// A turn counts as OK only if the answer has the step's markers: the step tag ([S1]..[S5]),
// the conversation's own order number (proves the platform kept the history) and, in
// step 3, the reference only the tool returns (proves the tool was really called).
// A conversation counts as OK only if all five turns did; it stops at the first bad turn.
//
// MODE=steps (default)  LEVELS is a list of VU counts; each is ramped to in RAMP and held
//                       for HOLD. Only turns that start, and conversations that end,
//                       inside a hold count for that level.
// SMOKE=1               one conversation per server in BASE_URL, printing every answer;
//                       for checking a setup, and as the warm-up before a load test.
//                       Prints SMOKE ALL OK n/n when every one of them completed.
//
// PLATFORM  eddi | dify | n8n | rasa | openclaw     BASE_URL (comma-separated: several
// servers with separate state, each VU sticks to one)   AGENT_ID (eddi)   APP_KEY (dify)
// WEBHOOK_PATH (n8n, /webhook/order-support)   TOKEN (openclaw)   THINK_MS [0]
// HTTP_TIMEOUT [60s]   OUT (label for result files)   OUT_DIR [results]
// RUN_ID (names this k6 run; run.sh sets it): part of every session id and the seed of
// the order numbers, so that no two runs, such as the warm-up and the load test, share a
// conversation or an order number.
import http from 'k6/http';
import { sleep } from 'k6';
import { Counter, Trend } from 'k6/metrics';
import exec from 'k6/execution';

const SCENARIO = JSON.parse(open(__ENV.SCENARIO || '../scenario/order-support.json'));
const PLATFORM = __ENV.PLATFORM || 'eddi';
const BASES = (__ENV.BASE_URL || '').split(',').map((s) => s.replace(/\/+$/, ''));
const SMOKE = __ENV.SMOKE === '1';
const LEVELS = (__ENV.LEVELS || '10,50,100,200').split(',').map((s) => parseInt(s, 10));
const RAMP = __ENV.RAMP || '15s';
const HOLD = __ENV.HOLD || '60s';
const THINK_MS = parseInt(__ENV.THINK_MS || '0', 10);
const TIMEOUT = __ENV.HTTP_TIMEOUT || '60s';
const OUT = __ENV.OUT || `${PLATFORM}-workflow`;
const OUT_DIR = __ENV.OUT_DIR || 'results';
const RUN_ID = __ENV.RUN_ID || String(Date.now());
const TURNS = SCENARIO.steps.length;

// FNV-1a: a stable number from RUN_ID, to offset the order numbers of this run.
function hash(str) {
  let h = 2166136261;
  for (let i = 0; i < str.length; i++) { h ^= str.charCodeAt(i); h = Math.imul(h, 16777619) >>> 0; }
  return h;
}
const ORDER_SALT = hash(RUN_ID) % 900000;

const turnDuration = new Trend('turn_duration', true);
const convDuration = new Trend('conversation_duration', true);
const turnsOk = new Counter('turns_ok');
const turnsFailed = new Counter('turns_failed');
const convOk = new Counter('conversations_ok');
const convFailed = new Counter('conversations_failed');
const requests = new Counter('requests');

function seconds(d) {
  const m = /^(\d+)(s|m|h)$/.exec(d);
  if (!m) throw new Error(`bad duration ${d}`);
  return parseInt(m[1], 10) * { s: 1, m: 60, h: 3600 }[m[2]];
}

const WINDOWS = [];
{
  let t = 0;
  for (const level of LEVELS) {
    t += seconds(RAMP);
    WINDOWS.push({ level, from: t, to: t + seconds(HOLD) });
    t += seconds(HOLD);
  }
}

// setup() runs outside the scenario, where k6 has no scenario start time or iteration.
let phase = '';

function level() {
  if (phase) return phase;
  if (SMOKE) return 'smoke';
  const t = (Date.now() - exec.scenario.startTime) / 1000;
  for (const w of WINDOWS) if (t >= w.from && t < w.to) return String(w.level);
  return 'ramp';
}

const REASONS = ['marker', 'context', 'tool', 'empty', 's4xx', 's5xx', 'no_response', 'start'];
const TURN_IDS = SCENARIO.steps.map((s) => String(s.id));

function thresholds() {
  const t = {};
  for (const l of SMOKE ? ['smoke'] : LEVELS.map(String)) {
    const k = `level:${l}`;
    for (const m of ['turns_ok', 'turns_failed', 'conversations_ok', 'conversations_failed', 'requests']) {
      t[`${m}{${k}}`] = ['count>=0'];
    }
    t[`turn_duration{${k}}`] = ['max>=0'];
    t[`conversation_duration{${k}}`] = ['max>=0'];
    for (const id of TURN_IDS) t[`turn_duration{${k},turn:${id}}`] = ['max>=0'];
    for (const r of REASONS) t[`turns_failed{${k},reason:${r}}`] = ['count>=0'];
  }
  return t;
}

export const options = {
  scenarios: {
    // Smoke: one VU per server, and VU n uses server n % servers, so each gets one.
    workflow: SMOKE
      ? { executor: 'per-vu-iterations', vus: BASES.length, iterations: 1 }
      : {
        executor: 'ramping-vus', startVUs: 0,
        stages: [...LEVELS.flatMap((l) => [{ duration: RAMP, target: l }, { duration: HOLD, target: l }]),
          { duration: '10s', target: 0 }],
        gracefulRampDown: '60s', gracefulStop: '60s',
      },
  },
  thresholds: thresholds(),
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  userAgent: 'workflow-benchmark/k6',
  // No url/name tags: conversation ids are in URLs, and a time series per URL would grow
  // k6's memory with every conversation.
  systemTags: ['proto', 'status', 'method', 'check', 'error', 'error_code', 'scenario', 'expected_response'],
};

// --- platforms: start() -> state | null, turn(state, text, tags) -> {res, text}, end(state, tags)

const JSON_HEADERS = { 'Content-Type': 'application/json' };
const base = () => BASES[exec.vu.idInTest % BASES.length];
const parse = (body) => { try { return JSON.parse(body); } catch (e) { return null; } };
const post = (url, body, tags, headers) => {
  requests.add(1, { level: tags.level });
  return http.post(url, body === null ? null : JSON.stringify(body),
    { headers: Object.assign({}, JSON_HEADERS, headers || {}), timeout: TIMEOUT, tags, responseType: 'text' });
};
let conversations = 0;
const sessionId = () => `${OUT}-${RUN_ID}-${exec.vu.idInTest}-${++conversations}`;

const platforms = {
  // EDDI: the conversation is created explicitly and ended explicitly; both are requests
  // EDDI pays for and that count in "HTTP req/s".
  eddi: {
    start(tags) {
      const res = post(`${base()}/agents/${__ENV.AGENT_ID}/start?environment=production`, null, Object.assign({ kind: 'start' }, tags));
      const m = /conversations\/([0-9a-zA-Z-]+)/.exec(res.headers.Location || res.headers.location || '');
      return res.status === 201 && m ? { conv: m[1] } : null;
    },
    turn(state, text, tags) {
      const res = post(`${base()}/agents/${state.conv}?returnDetailed=false&returnCurrentStepOnly=true`, { input: text }, tags);
      const j = parse(res.body);
      const outs = (j && j.conversationOutputs) || [];
      const out = outs.length ? outs[outs.length - 1].output : null;
      const parts = Array.isArray(out) ? out : (out ? [out] : []);
      return { res, text: parts.map((p) => (typeof p === 'string' ? p : (p && p.text) || '')).join('\n') };
    },
    end(state, tags) {
      post(`${base()}/agents/${state.conv}/endConversation`, null, Object.assign({ kind: 'end' }, tags));
    },
  },
  // Dify: the first message creates the conversation, conversation_id continues it. Agent
  // apps answer only in streaming mode (server-sent events); the turn's time is until the
  // stream ends, like a blocking answer. DIFY_MODE=blocking for apps that allow it.
  dify: {
    start() { return { conv: '', user: sessionId() }; },
    turn(state, text, tags) {
      const mode = __ENV.DIFY_MODE || 'streaming';
      const res = post(`${base()}/v1/chat-messages`,
        // auto_generate_name off: by default Dify asks the LLM for a conversation title after
        // the first message, a seventh LLM call that is not part of the workflow.
        { inputs: {}, query: text, response_mode: mode, conversation_id: state.conv, user: state.user, auto_generate_name: false },
        tags, { Authorization: `Bearer ${__ENV.APP_KEY}` });
      let answer = '';
      let conv = '';
      if (mode === 'blocking') {
        const j = parse(res.body) || {};
        answer = j.answer || '';
        conv = j.conversation_id || '';
      } else {
        for (const line of String(res.body || '').split('\n')) {
          if (!line.startsWith('data:')) continue;
          const e = parse(line.slice(5).trim());
          if (!e) continue;
          if (e.conversation_id) conv = e.conversation_id;
          if ((e.event === 'agent_message' || e.event === 'message') && e.answer) answer += e.answer;
          if (e.event === 'error') answer = '';
        }
      }
      if (!state.conv && conv) state.conv = conv;
      return { res, text: answer };
    },
    end() {},
  },
  // n8n: a webhook-triggered workflow; the session id keys the agent's chat memory.
  n8n: {
    start() { return { conv: sessionId() }; },
    turn(state, text, tags) {
      const res = post(`${base()}${__ENV.WEBHOOK_PATH || '/webhook/order-support'}`, { sessionId: state.conv, message: text }, tags);
      const j = parse(res.body);
      const o = Array.isArray(j) ? j[0] : j;
      return { res, text: (o && (o.output || o.text)) || '' };
    },
    end() {},
  },
  // Rasa Open Source, REST channel: the sender id is the conversation.
  rasa: {
    start() { return { conv: sessionId() }; },
    turn(state, text, tags) {
      const res = post(`${base()}/webhooks/rest/webhook`, { sender: state.conv, message: text }, tags);
      const j = parse(res.body);
      return { res, text: Array.isArray(j) ? j.map((m) => m.text || '').join('\n') : '' };
    },
    end() {},
  },
  // OpenClaw: its OpenAI-compatible gateway endpoint; the server keeps the history of the
  // session named in `user`, so the client sends only the new message.
  openclaw: {
    start() { return { conv: sessionId() }; },
    turn(state, text, tags) {
      const res = post(`${base()}/v1/chat/completions`,
        { model: __ENV.OPENCLAW_MODEL || 'openclaw/default', user: state.conv, messages: [{ role: 'user', content: text }] },
        tags, { Authorization: `Bearer ${__ENV.TOKEN}` });
      const j = parse(res.body);
      return { res, text: (j && j.choices && j.choices[0] && j.choices[0].message && j.choices[0].message.content) || '' };
    },
    end() {},
  },
};

const P = platforms[PLATFORM];
if (!P) throw new Error(`unknown PLATFORM ${PLATFORM}`);

function failure(res, text, step, order) {
  if (res.status === 0) return 'no_response';
  if (res.status >= 500) return 's5xx';
  if (res.status >= 400) return 's4xx';
  if (!text) return 'empty';
  for (const e of step.expect) {
    const want = e.replace('{order}', order);
    if (!text.includes(want)) return want.startsWith('TOOLREF') ? 'tool' : (e === '{order}' ? 'context' : 'marker');
  }
  return text.includes('UNKNOWN') ? 'context' : null;
}

// One conversation. Returns the number of OK turns (TURNS when it completed).
function conversation(verbose) {
  const iteration = phase ? 0 : exec.vu.iterationInScenario;
  const order = String(100000 + ((exec.vu.idInTest * 7919 + iteration * 104729 + ORDER_SALT) % 900000));
  const begin = Date.now();
  const state = P.start({ level: level() });
  if (!state) {
    turnsFailed.add(1, { level: level(), reason: 'start' });
    convFailed.add(1, { level: level() });
    return { ok: 0, why: 'start failed' };
  }
  let ok = 0;
  let why = '';
  for (const step of SCENARIO.steps) {
    const tags = { level: level(), turn: String(step.id) };
    const text = step.user.replace('{order}', order);
    const r = P.turn(state, text, tags);
    const bad = failure(r.res, r.text, step, order);
    if (verbose) console.log(`[${base()}] turn ${step.id} > ${text}\n       < ${r.res.status} ${r.text || String(r.res.body).slice(0, 400)}`);
    if (bad) {
      turnsFailed.add(1, { level: tags.level, reason: bad });
      why = `turn ${step.id}: ${bad} (HTTP ${r.res.status}) ${String(r.text || r.res.body).slice(0, 300)}`;
      break;
    }
    turnsOk.add(1, { level: tags.level });
    turnDuration.add(r.res.timings.duration, tags);
    ok++;
    if (THINK_MS > 0) sleep(THINK_MS / 1000);
  }
  P.end(state, { level: level() });
  const l = level();
  if (ok === TURNS) {
    convOk.add(1, { level: l });
    convDuration.add(Date.now() - begin, { level: l });
  } else {
    convFailed.add(1, { level: l });
  }
  return { ok, why };
}

export function setup() {
  if (!BASES[0]) throw new Error('BASE_URL is required');
  if (!SMOKE) {
    phase = 'setup';
    const r = conversation(false);
    phase = '';
    if (r.ok !== TURNS) throw new Error(`smoke conversation failed at ${r.why}`);
    console.log(`START ${new Date().toISOString()} ${PLATFORM} ${OUT} windows ${JSON.stringify(WINDOWS)}`);
  }
  return {};
}

export default function () {
  const r = conversation(SMOKE);
  if (SMOKE) console.log(r.ok === TURNS ? `SMOKE OK [${base()}]` : `SMOKE FAILED [${base()}] ${r.why}`);
  else if (r.ok < TURNS) sleep(0.1);
}

// --- summary ---------------------------------------------------------------------------

function v(data, name) { return (data.metrics[name] && data.metrics[name].values) || {}; }

export function handleSummary(data) {
  const ms = (x) => (x === undefined ? '-' : `${Math.round(x)}`);
  const holdS = seconds(HOLD);
  const rows = [
    '| VUs | Conversations/s | Turns/s | HTTP req/s | Failed turns % | Turn p50 ms | p95 | p99 | Tool turn p95 | Conversation p95 ms | Failures |',
    '|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|',
  ];
  for (const l of SMOKE ? [] : LEVELS) {
    const k = `level:${l}`;
    const ok = v(data, `turns_ok{${k}}`).count || 0;
    const failed = v(data, `turns_failed{${k}}`).count || 0;
    const conv = v(data, `conversations_ok{${k}}`).count || 0;
    const req = v(data, `requests{${k}}`).count || 0;
    const d = v(data, `turn_duration{${k}}`);
    const tool = v(data, `turn_duration{${k},turn:3}`);
    const cd = v(data, `conversation_duration{${k}}`);
    const reasons = REASONS.map((r) => [r, v(data, `turns_failed{${k},reason:${r}}`).count || 0])
      .filter(([, n]) => n > 0).map(([r, n]) => `${r}:${n}`).join(' ');
    const pct = ok + failed > 0 ? (100 * failed) / (ok + failed) : 0;
    rows.push(`| ${l} | ${(conv / holdS).toFixed(1)} | ${(ok / holdS).toFixed(1)} | ${(req / holdS).toFixed(1)} | ${pct.toFixed(2)} | `
      + `${ms(d.med)} | ${ms(d['p(95)'])} | ${ms(d['p(99)'])} | ${ms(tool['p(95)'])} | ${ms(cd['p(95)'])} | ${reasons} |`);
  }
  const totals = {
    turns_ok: v(data, 'turns_ok').count || 0,
    turns_failed: v(data, 'turns_failed').count || 0,
    conversations_ok: v(data, 'conversations_ok').count || 0,
    conversations_failed: v(data, 'conversations_failed').count || 0,
    requests: v(data, 'requests').count || 0,
  };
  const header = `${PLATFORM} (${OUT}, run ${RUN_ID}): ${SCENARIO.name}, ${TURNS} turns per conversation, closed loop, `
    + `${RAMP} ramp + ${HOLD} hold per level, think time ${THINK_MS} ms`;
  const text = `${header}\n\n${rows.join('\n')}\n\nTotals over the whole run: ${JSON.stringify(totals)}\n`;
  if (SMOKE) {
    const n = BASES.length;
    return { stdout: totals.conversations_ok === n ? `SMOKE ALL OK ${n}/${n}\n` : `SMOKE NOT OK ${totals.conversations_ok}/${n}\n` };
  }
  return {
    stdout: `\n${text}\n`,
    [`${OUT_DIR}/${OUT}-summary.json`]: JSON.stringify(data, null, 2),
    [`${OUT_DIR}/${OUT}.md`]: text,
  };
}

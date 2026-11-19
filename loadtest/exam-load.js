// loadtest/exam-load.js - DSO303 Assignment 3 load test (k6)
//
// Simulates the exam peak's traffic mix against the deployed HTTP API:
//   84% autosave (PUT), 8% exam start (GET), 8% submit (POST)
// which is the brief's peak ratio: 100 autosaves/s : 10 starts/s : ~10 submits/s.
//
// Profiles (env PROFILE):
//   probe  constant RATE req/s for DURATION (default 20 req/s, 60 s) - measures normal request duration
//   step   stepped arrival rate: for each value in STEPS, ramp 15 s then hold 60 s
//
// Every request is tagged with route (autosave|get_exam|submit) and step (the target rate held,
// or "ramp"), so the summary shows latency, request count and error counts per step.
// Status codes are counted separately: 5xx and 429 come from AWS, status 0 is the client side
// (laptop or ISP: DNS, network), so a network blip is never mistaken for an AWS bottleneck.
//
// Run through scripts/loadtest.sh, which supplies API_URL, RUN_ID, PROFILE and STEPS.

import http from 'k6/http';
import exec from 'k6/execution';
import { check } from 'k6';
import { Counter } from 'k6/metrics';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.1.0/index.js';

const API = (__ENV.API_URL || '').replace(/\/$/, '');
const RUN = __ENV.RUN_ID || 'L0';
const PROFILE = __ENV.PROFILE || 'probe';
const STEPS = (__ENV.STEPS || '25,50,100,150,200').split(',').map(Number);
const POOL = Number(__ENV.POOL || 3000);          // load-test students: lt-<run>-1 .. lt-<run>-3000
const RAMP_S = 15;
const HOLD_S = 60;
const SUMMARY_JSON = __ENV.SUMMARY_JSON || `evidence/loadtest/${RUN}-k6-summary.json`;

if (!API) {
  throw new Error('API_URL is required (run through scripts/loadtest.sh)');
}

const status5xx = new Counter('status_5xx');
const status429 = new Counter('status_429');
const status4xx = new Counter('status_4xx_other');
const status0 = new Counter('status_0_client');

function buildScenarios() {
  if (PROFILE === 'probe') {
    return {
      probe: {
        executor: 'constant-arrival-rate',
        rate: Number(__ENV.RATE || 20),
        timeUnit: '1s',
        duration: __ENV.DURATION || '60s',
        preAllocatedVUs: 20,
        maxVUs: 100,
      },
    };
  }
  const stages = [];
  for (const target of STEPS) {
    stages.push({ target, duration: `${RAMP_S}s` });   // ramp to the next rate
    stages.push({ target, duration: `${HOLD_S}s` });   // hold it for one CloudWatch minute
  }
  return {
    step: {
      executor: 'ramping-arrival-rate',
      startRate: 0,
      timeUnit: '1s',
      stages,
      preAllocatedVUs: 50,
      maxVUs: 400,
    },
  };
}

// Always-passing thresholds on tagged submetrics: this is how k6 prints per-step
// and per-route figures in the end-of-test summary.
function buildThresholds() {
  const t = {};
  const steps = PROFILE === 'probe' ? ['probe'] : STEPS.map(String);
  for (const s of steps) {
    t[`http_reqs{step:${s}}`] = ['count>=0'];
    t[`http_req_duration{step:${s}}`] = ['p(99)>=0'];
    t[`status_5xx{step:${s}}`] = ['count>=0'];
    t[`status_429{step:${s}}`] = ['count>=0'];
    t[`status_0_client{step:${s}}`] = ['count>=0'];
  }
  for (const r of ['autosave', 'get_exam', 'submit']) {
    t[`http_req_duration{route:${r}}`] = ['p(99)>=0'];
  }
  return t;
}

export const options = {
  scenarios: buildScenarios(),
  thresholds: buildThresholds(),
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  discardResponseBodies: true,
};

// Which step is being held right now ("ramp" while moving between rates).
function currentStep() {
  if (PROFILE === 'probe') return 'probe';
  const elapsed = (Date.now() - exec.scenario.startTime) / 1000;
  const segment = Math.floor(elapsed / (RAMP_S + HOLD_S));
  if (segment >= STEPS.length) return 'tail';
  return (elapsed % (RAMP_S + HOLD_S)) < RAMP_S ? 'ramp' : String(STEPS[segment]);
}

export default function () {
  const step = currentStep();
  const student = `lt-${RUN}-${1 + Math.floor(Math.random() * POOL)}`;
  const answers = { q1: 'A', q2: 'B', q4: `load test ${RUN} ${new Date().toISOString()}` };
  const headers = { 'content-type': 'application/json' };
  const pick = Math.random();

  let route;
  let res;
  if (pick < 0.84) {
    route = 'autosave';
    res = http.put(`${API}/exam/demo/autosave`, JSON.stringify({ studentId: student, answers }),
      { headers, tags: { route, step, name: 'PUT /exam/demo/autosave' } });
  } else if (pick < 0.92) {
    route = 'get_exam';
    res = http.get(`${API}/exam/demo?studentId=${student}`,
      { tags: { route, step, name: 'GET /exam/demo' } });
  } else {
    route = 'submit';
    res = http.post(`${API}/exam/demo/submit`, JSON.stringify({ studentId: student, answers }),
      { headers, tags: { route, step, name: 'POST /exam/demo/submit' } });
  }

  const tags = { route, step };
  if (res.status === 0) status0.add(1, tags);
  else if (res.status === 429) status429.add(1, tags);
  else if (res.status >= 500) status5xx.add(1, tags);
  else if (res.status >= 400) status4xx.add(1, tags);

  check(res, { 'status is 200': (r) => r.status === 200 });
}

export function handleSummary(data) {
  return {
    stdout: textSummary(data, { indent: ' ', enableColors: false }),
    [SUMMARY_JSON]: JSON.stringify(data, null, 2),
  };
}

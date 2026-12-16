// Shared settings and helpers for the petclinic k6 load tests (PETPLAT-102).
// See README.md in this folder. Every setting is an environment variable
// (k6 run -e NAME=value, or the run-in-cluster.sh arguments):
//
//   BASE_URL    api-gateway URL      default http://api-gateway.petclinic-dev:8080
//   VUS         virtual users per scenario (steady phase)   default 5
//   RAMP_UP     ramp-up duration     default 1m
//   STEADY      steady duration      default 5m
//   RAMP_DOWN   ramp-down duration   default 1m
//   THINK_TIME  seconds each VU waits between iterations   default 1
//   ALLOW_PROD  must be "true" to run against a URL containing "prod"
//
// The genai chat endpoint (/api/genai/chatclient) is NEVER called: it costs
// OpenAI money. No scenario uses the /api/genai route.

import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';

export const BASE_URL = (__ENV.BASE_URL || 'http://api-gateway.petclinic-dev:8080').replace(/\/+$/, '');
export const VUS = parseInt(__ENV.VUS || '5', 10);
export const RAMP_UP = __ENV.RAMP_UP || '1m';
export const STEADY = __ENV.STEADY || '5m';
export const RAMP_DOWN = __ENV.RAMP_DOWN || '1m';
export const THINK_TIME = parseFloat(__ENV.THINK_TIME || '1');

// Checked when the script loads, before k6 builds the options.
if (!(Number.isInteger(VUS) && VUS > 0)) {
  throw new Error(`VUS must be a positive whole number, got "${__ENV.VUS}"`);
}
if (!(THINK_TIME >= 0)) {
  throw new Error(`THINK_TIME must be a number of seconds >= 0, got "${__ENV.THINK_TIME}"`);
}

const JSON_PARAMS = { headers: { 'Content-Type': 'application/json', Accept: 'application/json' } };
const GET_PARAMS = { headers: { Accept: 'application/json' } };

// One ramping-vus scenario: ramp up, hold, ramp down.
export function scenario(execName) {
  return {
    executor: 'ramping-vus',
    exec: execName,
    startVUs: 0,
    stages: [
      { duration: RAMP_UP, target: VUS },
      { duration: STEADY, target: VUS },
      { duration: RAMP_DOWN, target: 0 },
    ],
    gracefulRampDown: '30s',
  };
}

// Thresholds follow the spec alert rules (technical-spec.md "Alert Rules"):
// HighLatency p95 > 500ms, HighErrorRate > 5%. Set per scenario, so the
// summary shows one line each. Breaking one fails the run (exit code 99),
// it does not stop it.
export function buildOptions(scenarios) {
  const thresholds = {
    http_req_failed: ['rate<0.05'],
    checks: ['rate>0.95'],
  };
  for (const name of Object.keys(scenarios)) {
    thresholds[`http_req_duration{scenario:${name}}`] = ['p(95)<500'];
    thresholds[`http_req_failed{scenario:${name}}`] = ['rate<0.05'];
  }
  return {
    scenarios,
    thresholds,
    summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
    // Setup creates test records; give a cold service time to answer.
    setupTimeout: '2m',
  };
}

export function guardTarget() {
  if (/prod/i.test(BASE_URL) && __ENV.ALLOW_PROD !== 'true') {
    exec.test.abort(`BASE_URL ${BASE_URL} looks like prod. Set ALLOW_PROD=true to run against it.`);
  }
}

// GET with a fixed `name` tag, so ids in the URL do not create a new metric
// series per request.
export function get(path, name) {
  return http.get(`${BASE_URL}${path}`, Object.assign({ tags: { name } }, GET_PARAMS));
}

export function post(path, body, name) {
  return http.post(`${BASE_URL}${path}`, JSON.stringify(body), Object.assign({ tags: { name } }, JSON_PARAMS));
}

export function today() {
  return new Date().toISOString().slice(0, 10);
}

function mustCreate(res, what) {
  const ok = check(res, { [`setup: ${what} created (201)`]: (r) => r.status === 201 });
  if (!ok) {
    exec.test.abort(`setup: creating ${what} failed: HTTP ${res.status} ${res.error || String(res.body).slice(0, 300)}`);
  }
  return res.json('id');
}

// Creates the test records the scenarios use, once per run (in setup()):
//   - a "write" pet that create-visit adds visits to
//   - a "read" pet with one visit, read by gateway-routing; kept separate so
//     its response size does not grow with the visits created during the run
// The app has no DELETE endpoints: these records stay in the database
// (owner first name "Loadtest"; accepted for dev, see README.md).
export function createTestData() {
  const run = `Run${new Date().toISOString().replace(/[-:TZ.]/g, '').slice(0, 14)}`;
  const types = get('/api/customer/petTypes', 'GET /api/customer/petTypes');
  if (types.status !== 200 || !Array.isArray(types.json()) || types.json().length === 0) {
    exec.test.abort(`setup: GET /api/customer/petTypes failed: HTTP ${types.status} ${types.error || String(types.body).slice(0, 300)}`);
  }
  const typeId = types.json()[0].id;
  const owner = (role) => ({
    firstName: 'Loadtest',
    lastName: `${role}${run}`,
    address: '1 Load Test Street',
    city: 'Testville',
    telephone: '0000000000',
  });
  const pet = { name: 'Loady', birthDate: '2020-01-01', typeId };

  const writeOwnerId = mustCreate(post('/api/customer/owners', owner('Write'), 'POST /api/customer/owners'), 'write owner');
  const writePetId = mustCreate(post(`/api/customer/owners/${writeOwnerId}/pets`, pet, 'POST /api/customer/owners/{id}/pets'), 'write pet');
  const readOwnerId = mustCreate(post('/api/customer/owners', owner('Read'), 'POST /api/customer/owners'), 'read owner');
  const readPetId = mustCreate(post(`/api/customer/owners/${readOwnerId}/pets`, pet, 'POST /api/customer/owners/{id}/pets'), 'read pet');
  mustCreate(
    post(`/api/visit/owners/${readOwnerId}/pets/${readPetId}/visits`, { date: today(), description: `Load test ${run}` },
      'POST /api/visit/owners/{id}/pets/{id}/visits'),
    'read visit');

  console.log(`setup: run ${run}, write owner ${writeOwnerId} pet ${writePetId}, read owner ${readOwnerId} pet ${readPetId}`);
  return { run, writeOwnerId, writePetId, readOwnerId, readPetId };
}

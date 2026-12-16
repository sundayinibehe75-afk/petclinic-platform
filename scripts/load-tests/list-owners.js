// PETPLAT-102 scenario "list owners": GET /api/customer/owners through the
// gateway (customers-service, reads every owner with pets from RDS).
//   k6 run -e BASE_URL=... -e VUS=5 list-owners.js
import { check, sleep } from 'k6';
import { buildOptions, scenario, guardTarget, get, THINK_TIME } from './common.js';

export const options = buildOptions({ list_owners: scenario('listOwners') });

export function setup() {
  guardTarget();
}

export function listOwners() {
  const res = get('/api/customer/owners', 'GET /api/customer/owners');
  check(res, {
    'list owners: 200': (r) => r.status === 200,
    'list owners: non-empty array': (r) => r.status === 200 && Array.isArray(r.json()) && r.json().length > 0,
  });
  sleep(THINK_TIME);
}

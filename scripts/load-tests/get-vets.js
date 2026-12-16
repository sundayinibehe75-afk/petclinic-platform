// PETPLAT-102 scenario "get vets": GET /api/vet/vets through the gateway.
// Note: vets-service caches the list (Caffeine, @Cacheable), so after the
// first request this measures the gateway + service path, not RDS.
//   k6 run -e BASE_URL=... -e VUS=5 get-vets.js
import { check, sleep } from 'k6';
import { buildOptions, scenario, guardTarget, get, THINK_TIME } from './common.js';

export const options = buildOptions({ get_vets: scenario('getVets') });

export function setup() {
  guardTarget();
}

export function getVets() {
  const res = get('/api/vet/vets', 'GET /api/vet/vets');
  check(res, {
    'get vets: 200': (r) => r.status === 200,
    'get vets: non-empty array': (r) => r.status === 200 && Array.isArray(r.json()) && r.json().length > 0,
  });
  sleep(THINK_TIME);
}

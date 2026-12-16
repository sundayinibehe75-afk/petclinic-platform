// PETPLAT-102 scenario "create visit": POST a visit for the test pet created
// in setup (visits-service, one INSERT into RDS per request).
//   k6 run -e BASE_URL=... -e VUS=5 create-visit.js
// Every request adds a row; see README.md "Test data".
import { check, sleep } from 'k6';
import exec from 'k6/execution';
import { buildOptions, scenario, guardTarget, createTestData, post, today, THINK_TIME } from './common.js';

export const options = buildOptions({ create_visit: scenario('createVisit') });

export function setup() {
  guardTarget();
  return createTestData();
}

export function createVisit(data) {
  const res = post(
    `/api/visit/owners/${data.writeOwnerId}/pets/${data.writePetId}/visits`,
    { date: today(), description: `Load test ${data.run} vu${exec.vu.idInTest} it${exec.vu.iterationInScenario}` },
    'POST /api/visit/owners/{id}/pets/{id}/visits',
  );
  check(res, {
    'create visit: 201': (r) => r.status === 201,
    'create visit: has id': (r) => r.status === 201 && r.json('id') > 0,
  });
  sleep(THINK_TIME);
}

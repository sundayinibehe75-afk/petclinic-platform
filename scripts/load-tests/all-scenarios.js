// PETPLAT-102: all four scenarios at the same time, VUS users EACH
// (so 4 x VUS users in total). This is the mixed load used for the baseline.
//   k6 run -e BASE_URL=... -e VUS=5 all-scenarios.js
import { buildOptions, scenario, guardTarget, createTestData } from './common.js';
import { listOwners } from './list-owners.js';
import { createVisit } from './create-visit.js';
import { getVets } from './get-vets.js';
import { gatewayRouting } from './gateway-routing.js';

export const options = buildOptions({
  list_owners: scenario('listOwners'),
  create_visit: scenario('createVisit'),
  get_vets: scenario('getVets'),
  gateway_routing: scenario('gatewayRouting'),
});

export function setup() {
  guardTarget();
  return createTestData();
}

export { listOwners, createVisit, getVets, gatewayRouting };

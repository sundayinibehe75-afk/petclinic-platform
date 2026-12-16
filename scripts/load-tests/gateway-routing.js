// PETPLAT-102 scenario "API gateway routing": one iteration goes through
// every gateway path except genai:
//   GET /api/gateway/owners/{id}       api-gateway's own endpoint; calls
//                                      customers-service and visits-service
//   GET /api/customer/petTypes         route /api/customer/** -> customers-service
//   GET /api/visit/pets/visits?petId=  route /api/visit/**    -> visits-service
//   GET /api/vet/vets                  route /api/vet/**      -> vets-service
// The /api/genai/** route is not called (the chat endpoint costs OpenAI money).
//   k6 run -e BASE_URL=... -e VUS=5 gateway-routing.js
import { check, sleep } from 'k6';
import { buildOptions, scenario, guardTarget, createTestData, get, THINK_TIME } from './common.js';

export const options = buildOptions({ gateway_routing: scenario('gatewayRouting') });

export function setup() {
  guardTarget();
  return createTestData();
}

export function gatewayRouting(data) {
  const details = get(`/api/gateway/owners/${data.readOwnerId}`, 'GET /api/gateway/owners/{id}');
  check(details, {
    'gateway owner details: 200': (r) => r.status === 200,
    'gateway owner details: pet with its visit': (r) =>
      r.status === 200 && (r.json('pets') || []).some((p) => p.id === data.readPetId && (p.visits || []).length > 0),
  });
  check(get('/api/customer/petTypes', 'GET /api/customer/petTypes'), {
    'route customer: 200': (r) => r.status === 200,
  });
  check(get(`/api/visit/pets/visits?petId=${data.readPetId}`, 'GET /api/visit/pets/visits?petId={id}'), {
    'route visit: 200': (r) => r.status === 200,
  });
  check(get('/api/vet/vets', 'GET /api/vet/vets'), {
    'route vet: 200': (r) => r.status === 200,
  });
  sleep(THINK_TIME);
}

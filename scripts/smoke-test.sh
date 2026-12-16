#!/usr/bin/env bash
# No `set -e` on purpose: a failed check must not stop the script; every check
# runs and the exit code is set from the PASS/FAIL count at the end.
set -uo pipefail

#
# smoke-test.sh — Smoke test of the 8 petclinic services in one namespace (PETPLAT-86)
#
# Checks (one PASS/FAIL line each, error details under a FAIL):
#   1. All 8 Deployments have their desired replicas ready
#   2. Config Server /actuator/health is UP
#   3. Discovery Server /eureka/apps lists every Eureka client as UP
#   4. API Gateway routes to each domain service (customers, visits, vets, genai)
#   5. RDS: customers and visits create + read a test record through the gateway;
#      vets is read only (see DEVIATION below)
#
# Usage:
#   ./scripts/smoke-test.sh petclinic-dev
#   ./scripts/smoke-test.sh petclinic-prod
#
# Exit code: 0 if every check passes, 1 if any check fails (or on a usage error).
# Needs: kubectl (with access to the cluster), curl, jq.
#
# How it reaches the services: `kubectl port-forward` from this machine to
# config-server, discovery-server and api-gateway. Port-forward traffic is not
# subject to the NetworkPolicies (PETPLAT-67), and every domain-service call
# goes through api-gateway, which is the path the policies allow
# (allow-domain-services: ingress only from api-gateway, admin-server, Prometheus).
# No pod-to-pod calls from `kubectl exec` are made: a pod other than
# api-gateway cannot reach the domain services.
#
# Endpoints used: only /actuator/health (still exposed after security audit
# HIGH #2, which limits actuator to health,info,prometheus), /eureka/apps and
# the normal application APIs behind the gateway routes.
#
# DEVIATION (accepted 2026-12-16; PETPLAT-86 AC "customers/visits/vets ...
# create + read a test record"): vets-service has no create endpoint (only
# GET /vets) and the app repo is read-only, so for vets the script reads the
# vet list (from RDS) and relies on check 4: vets-service /actuator/health
# includes the datasource health indicator, so it is DOWN when RDS is
# unreachable. GET /vets alone could be served from the Caffeine cache.
#
# NOTE: the app has no DELETE endpoints, so every run leaves one test owner,
# pet and visit in the database (owner first name "Smoketest", last name
# "Run<timestamp>"). Find them with: GET /api/customer/owners.
# Accepted for dev (2026-12-16). Prod is not deployed yet: decide before the
# first prod run whether test records are acceptable there.
#

EXPECTED_DEPLOYMENTS=(config-server discovery-server api-gateway customers-service
  visits-service vets-service genai-service admin-server)
# Eureka clients (config-server is not one; discovery-server is the registry itself)
EXPECTED_EUREKA_APPS=(API-GATEWAY CUSTOMERS-SERVICE VISITS-SERVICE VETS-SERVICE
  GENAI-SERVICE ADMIN-SERVER)
# Gateway route prefix -> service (spring-petclinic-api-gateway application.yml)
ROUTES=("customer:customers-service" "visit:visits-service" "vet:vets-service" "genai:genai-service")

CURL_TIMEOUT=20

usage() {
  echo "Usage: $0 <namespace>"
  echo ""
  echo "Examples:"
  echo "  $0 petclinic-dev"
  echo "  $0 petclinic-prod"
  exit 1
}

[[ $# -eq 1 ]] || usage
NS="$1"

for tool in kubectl curl jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Error: '$tool' is required but not installed." >&2
    exit 1
  fi
done

# --- Output helpers ----------------------------------------------------------

PASSED=0
FAILED=0
FAILED_CHECKS=()

pass() {
  PASSED=$((PASSED + 1))
  echo "  PASS  $1"
}

# fail <check name> <detail...>
fail() {
  local name="$1"
  shift
  FAILED=$((FAILED + 1))
  FAILED_CHECKS+=("$name")
  echo "  FAIL  $name"
  local line
  for line in "$@"; do
    printf '%s\n' "$line" | sed 's/^/          /'
  done
}

section() {
  echo ""
  echo "--- $1 ---"
}

# First 300 characters of a response body, on one line, for error details.
short() {
  printf '%s' "$1" | tr -d '\r' | tr '\n' ' ' | cut -c1-300
}

# --- HTTP helper ---------------------------------------------------------------
# http <METHOD> <URL> [JSON body]  -> sets HTTP_CODE and HTTP_BODY.
# HTTP_CODE is 000 when curl itself failed (connection refused, timeout ...).

HTTP_CODE=""
HTTP_BODY=""

http() {
  local method="$1" url="$2" data="${3:-}" out
  local args=(-sS -m "$CURL_TIMEOUT" -X "$method" -H 'Accept: application/json' -w $'\n%{http_code}')
  if [[ -n "$data" ]]; then
    args+=(-H 'Content-Type: application/json' --data "$data")
  fi
  if ! out=$(curl "${args[@]}" "$url" 2>&1); then
    HTTP_CODE="000"
    HTTP_BODY="$out"
    return 1
  fi
  HTTP_CODE="${out##*$'\n'}"
  HTTP_BODY="${out%$'\n'*}"
  return 0
}

# expect_status <check name> <expected code> <request description>
# Returns 0 if HTTP_CODE matches, else records a FAIL and returns 1.
expect_status() {
  if [[ "$HTTP_CODE" == "$2" ]]; then
    return 0
  fi
  fail "$1" "$3 -> HTTP $HTTP_CODE (expected $2)" "Response: $(short "$HTTP_BODY")"
  return 1
}

# --- Port-forward helper -------------------------------------------------------

WORKDIR="$(mktemp -d)"
PF_PIDS=()

# shellcheck disable=SC2329  # invoked by the EXIT trap below
cleanup() {
  local pid
  for pid in "${PF_PIDS[@]}"; do
    kill "$pid" >/dev/null 2>&1 || true
  done
  wait >/dev/null 2>&1 || true
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

# port_forward <service> <remote port> <variable to receive the local port>
# Lets kubectl pick a free local port and reads it from kubectl's output.
port_forward() {
  local svc="$1" remote="$2" var="$3" log="$WORKDIR/pf-$1.log" pid port _
  kubectl port-forward -n "$NS" "svc/$svc" ":$remote" >"$log" 2>&1 &
  pid=$!
  PF_PIDS+=("$pid")
  for _ in $(seq 1 40); do
    port=$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9][0-9]*\) .*/\1/p' "$log" | head -n1)
    if [[ -n "$port" ]]; then
      printf -v "$var" '%s' "$port"
      return 0
    fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  PF_ERROR="$(short "$(cat "$log")")"
  return 1
}

PF_ERROR=""

# --- Start ------------------------------------------------------------------

echo "============================================"
echo "  Smoke test: namespace ${NS}"
echo "  Context:    $(kubectl config current-context 2>/dev/null || echo unknown)"
echo "  Started:    $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo "============================================"

if ! ns_err=$(kubectl get namespace "$NS" -o name 2>&1); then
  echo ""
  echo "  FAIL  Namespace $NS is not reachable"
  printf '%s\n' "$ns_err" | tail -n 3 | sed 's/^/          /'
  echo ""
  echo "RESULT: FAIL (cannot reach the cluster or the namespace does not exist)"
  exit 1
fi

# --- 1. Deployments ------------------------------------------------------------

section "1. Deployments ready"

if deploy_json=$(kubectl get deployments -n "$NS" -o json 2>&1); then
  for d in "${EXPECTED_DEPLOYMENTS[@]}"; do
    row=$(jq -r --arg d "$d" '.items[] | select(.metadata.name == $d)
      | "\(.spec.replicas // 0) \(.status.readyReplicas // 0) \(.status.updatedReplicas // 0)"' <<<"$deploy_json")
    if [[ -z "$row" ]]; then
      fail "deployment/$d" "Deployment not found in $NS"
      continue
    fi
    read -r desired ready updated <<<"$row"
    if [[ "$desired" -gt 0 && "$ready" -ge "$desired" ]]; then
      pass "deployment/$d ($ready/$desired ready)"
    else
      fail "deployment/$d" "$ready/$desired ready, $updated updated" \
        "Inspect: kubectl get pods -n $NS -l app.kubernetes.io/name=$d; kubectl describe deployment $d -n $NS"
    fi
  done
else
  fail "deployments" "kubectl get deployments failed:" "$deploy_json"
fi

# --- 2. Config Server health ---------------------------------------------------------

section "2. Config Server health"

CONFIG_PORT=""
if port_forward config-server 8888 CONFIG_PORT; then
  if http GET "http://127.0.0.1:${CONFIG_PORT}/actuator/health" &&
    expect_status "config-server /actuator/health" 200 "GET /actuator/health"; then
    status=$(jq -r '.status // empty' <<<"$HTTP_BODY" 2>/dev/null)
    if [[ "$status" == "UP" ]]; then
      pass "config-server /actuator/health is UP"
    else
      fail "config-server /actuator/health" "status '${status:-none}' (expected UP)" "Response: $(short "$HTTP_BODY")"
    fi
  elif [[ "$HTTP_CODE" == "000" ]]; then
    fail "config-server /actuator/health" "Request failed: $(short "$HTTP_BODY")"
  fi
else
  fail "config-server /actuator/health" "kubectl port-forward svc/config-server failed: $PF_ERROR"
fi

# --- 3. Eureka registrations --------------------------------------------------------

section "3. Eureka registrations (discovery-server /eureka/apps)"

EUREKA_PORT=""
if port_forward discovery-server 8761 EUREKA_PORT; then
  if http GET "http://127.0.0.1:${EUREKA_PORT}/eureka/apps" &&
    expect_status "discovery-server /eureka/apps" 200 "GET /eureka/apps"; then
    # Eureka returns a single object instead of an array when there is one entry.
    apps=$(jq -r '[.applications.application // empty] | flatten | .[]
      | "\(.name) \([.instance] | flatten | map(select(.status == "UP")) | length) \([.instance] | flatten | length)"' \
      <<<"$HTTP_BODY" 2>/dev/null)
    for a in "${EXPECTED_EUREKA_APPS[@]}"; do
      row=$(awk -v a="$a" '$1 == a {print $2, $3}' <<<"$apps")
      if [[ -z "$row" ]]; then
        fail "eureka/$a" "Not registered with Eureka" \
          "Registered: $(awk '{printf "%s ", $1}' <<<"$apps")"
        continue
      fi
      read -r up total <<<"$row"
      if [[ "$up" -ge 1 ]]; then
        pass "eureka/$a ($up/$total instances UP)"
      else
        fail "eureka/$a" "Registered, but 0/$total instances UP"
      fi
    done
  elif [[ "$HTTP_CODE" == "000" ]]; then
    fail "discovery-server /eureka/apps" "Request failed: $(short "$HTTP_BODY")"
  fi
else
  fail "discovery-server /eureka/apps" "kubectl port-forward svc/discovery-server failed: $PF_ERROR"
fi

# --- 4. API Gateway routing -----------------------------------------------------------

section "4. API Gateway routes to each domain service"

GW_PORT=""
GW=""
if port_forward api-gateway 8080 GW_PORT; then
  GW="http://127.0.0.1:${GW_PORT}"
  if http GET "$GW/actuator/health" && expect_status "api-gateway /actuator/health" 200 "GET /actuator/health"; then
    pass "api-gateway /actuator/health is $(jq -r '.status // "?"' <<<"$HTTP_BODY" 2>/dev/null)"
  elif [[ "$HTTP_CODE" == "000" ]]; then
    fail "api-gateway /actuator/health" "Request failed: $(short "$HTTP_BODY")"
  fi

  # /api/<prefix>/actuator/health is routed (StripPrefix=2) to the service's
  # own /actuator/health. A body with status UP proves the route, Eureka
  # lookup and the service; for the DB services it also covers the datasource.
  for r in "${ROUTES[@]}"; do
    prefix="${r%%:*}"
    svc="${r#*:}"
    name="gateway -> $svc (/api/$prefix/**)"
    if ! http GET "$GW/api/$prefix/actuator/health"; then
      fail "$name" "Request failed: $(short "$HTTP_BODY")"
      continue
    fi
    expect_status "$name" 200 "GET /api/$prefix/actuator/health" || continue
    status=$(jq -r '.status // empty' <<<"$HTTP_BODY" 2>/dev/null)
    if [[ "$status" == "UP" ]]; then
      pass "$name: $svc health UP"
    else
      fail "$name" "status '${status:-none}' (expected UP)" "Response: $(short "$HTTP_BODY")"
    fi
  done
else
  fail "api-gateway" "kubectl port-forward svc/api-gateway failed: $PF_ERROR" \
    "Skipping the routing and RDS checks"
fi

# --- 5. RDS: create + read through the gateway -------------------------------------------

section "5. RDS: create + read test records through the gateway"

if [[ -n "$GW" ]]; then
  RUN_ID="Run$(date -u '+%Y%m%d%H%M%S')"
  TODAY="$(date -u '+%Y-%m-%d')"
  OWNER_ID=""
  PET_ID=""

  # customers-service: owner
  owner_json=$(jq -nc --arg ln "$RUN_ID" \
    '{firstName: "Smoketest", lastName: $ln, address: "1 Smoke Test Street", city: "Testville", telephone: "0000000000"}')
  if http POST "$GW/api/customer/owners" "$owner_json" &&
    expect_status "customers-service create owner" 201 "POST /api/customer/owners"; then
    OWNER_ID=$(jq -r '.id // empty' <<<"$HTTP_BODY" 2>/dev/null)
    if [[ -n "$OWNER_ID" ]]; then
      pass "customers-service create owner (id $OWNER_ID, lastName $RUN_ID)"
    else
      fail "customers-service create owner" "No id in response: $(short "$HTTP_BODY")"
    fi
  elif [[ "$HTTP_CODE" == "000" ]]; then
    fail "customers-service create owner" "Request failed: $(short "$HTTP_BODY")"
  fi

  if [[ -n "$OWNER_ID" ]]; then
    if http GET "$GW/api/customer/owners/$OWNER_ID" &&
      expect_status "customers-service read owner" 200 "GET /api/customer/owners/$OWNER_ID"; then
      got=$(jq -r '.lastName // empty' <<<"$HTTP_BODY" 2>/dev/null)
      if [[ "$got" == "$RUN_ID" ]]; then
        pass "customers-service read owner (id $OWNER_ID)"
      else
        fail "customers-service read owner" "lastName '$got' (expected $RUN_ID)" "Response: $(short "$HTTP_BODY")"
      fi
    elif [[ "$HTTP_CODE" == "000" ]]; then
      fail "customers-service read owner" "Request failed: $(short "$HTTP_BODY")"
    fi

    # customers-service: pet (needs a pet type id from the database)
    pet_type=""
    if http GET "$GW/api/customer/petTypes" && [[ "$HTTP_CODE" == "200" ]]; then
      pet_type=$(jq -r '.[0].id // empty' <<<"$HTTP_BODY" 2>/dev/null)
    fi
    if [[ -z "$pet_type" ]]; then
      fail "customers-service create pet" "No pet type from GET /api/customer/petTypes (HTTP $HTTP_CODE)" \
        "Response: $(short "$HTTP_BODY")"
    else
      pet_json=$(jq -nc --argjson t "$pet_type" '{name: "Smokey", birthDate: "2020-01-01", typeId: $t}')
      if http POST "$GW/api/customer/owners/$OWNER_ID/pets" "$pet_json" &&
        expect_status "customers-service create pet" 201 "POST /api/customer/owners/$OWNER_ID/pets"; then
        PET_ID=$(jq -r '.id // empty' <<<"$HTTP_BODY" 2>/dev/null)
        if [[ -n "$PET_ID" ]]; then
          pass "customers-service create pet (id $PET_ID)"
        else
          fail "customers-service create pet" "No id in response: $(short "$HTTP_BODY")"
        fi
      elif [[ "$HTTP_CODE" == "000" ]]; then
        fail "customers-service create pet" "Request failed: $(short "$HTTP_BODY")"
      fi
    fi

    if [[ -n "$PET_ID" ]]; then
      if http GET "$GW/api/customer/owners/$OWNER_ID/pets/$PET_ID" &&
        expect_status "customers-service read pet" 200 "GET /api/customer/owners/$OWNER_ID/pets/$PET_ID"; then
        got=$(jq -r '.name // empty' <<<"$HTTP_BODY" 2>/dev/null)
        if [[ "$got" == "Smokey" ]]; then
          pass "customers-service read pet (id $PET_ID)"
        else
          fail "customers-service read pet" "name '$got' (expected Smokey)" "Response: $(short "$HTTP_BODY")"
        fi
      elif [[ "$HTTP_CODE" == "000" ]]; then
        fail "customers-service read pet" "Request failed: $(short "$HTTP_BODY")"
      fi
    fi
  else
    fail "customers-service read owner / pet" "Skipped: no owner was created"
  fi

  # visits-service: visit for the test pet
  if [[ -n "$PET_ID" ]]; then
    visit_desc="Smoke test $RUN_ID"
    visit_json=$(jq -nc --arg d "$TODAY" --arg s "$visit_desc" '{date: $d, description: $s}')
    if http POST "$GW/api/visit/owners/$OWNER_ID/pets/$PET_ID/visits" "$visit_json" &&
      expect_status "visits-service create visit" 201 "POST /api/visit/owners/$OWNER_ID/pets/$PET_ID/visits"; then
      pass "visits-service create visit (id $(jq -r '.id // "?"' <<<"$HTTP_BODY" 2>/dev/null))"
      if http GET "$GW/api/visit/owners/$OWNER_ID/pets/$PET_ID/visits" &&
        expect_status "visits-service read visit" 200 "GET /api/visit/owners/$OWNER_ID/pets/$PET_ID/visits"; then
        if jq -e --arg s "$visit_desc" 'any(.[]; .description == $s)' <<<"$HTTP_BODY" >/dev/null 2>&1; then
          pass "visits-service read visit (pet $PET_ID)"
        else
          fail "visits-service read visit" "Visit '$visit_desc' not in the list" "Response: $(short "$HTTP_BODY")"
        fi
      elif [[ "$HTTP_CODE" == "000" ]]; then
        fail "visits-service read visit" "Request failed: $(short "$HTTP_BODY")"
      fi

      # api-gateway's own endpoint joins customers + visits (gateway -> both services)
      if http GET "$GW/api/gateway/owners/$OWNER_ID" &&
        expect_status "api-gateway owner details" 200 "GET /api/gateway/owners/$OWNER_ID"; then
        if jq -e --argjson p "$PET_ID" --arg s "$visit_desc" \
          'any(.pets[]; .id == $p and any(.visits[]; .description == $s))' <<<"$HTTP_BODY" >/dev/null 2>&1; then
          pass "api-gateway owner details show the test pet with its visit"
        else
          fail "api-gateway owner details" "Pet $PET_ID with visit '$visit_desc' not found" \
            "Response: $(short "$HTTP_BODY")"
        fi
      elif [[ "$HTTP_CODE" == "000" ]]; then
        fail "api-gateway owner details" "Request failed: $(short "$HTTP_BODY")"
      fi
    elif [[ "$HTTP_CODE" == "000" ]]; then
      fail "visits-service create visit" "Request failed: $(short "$HTTP_BODY")"
    fi
  else
    fail "visits-service create + read visit" "Skipped: no test pet was created (customers-service failed)"
  fi

  # vets-service: read only (DEVIATION, see header). Its datasource health is in check 4.
  if http GET "$GW/api/vet/vets" && expect_status "vets-service read vets" 200 "GET /api/vet/vets"; then
    count=$(jq -r 'if type == "array" then length else 0 end' <<<"$HTTP_BODY" 2>/dev/null)
    if [[ "${count:-0}" -gt 0 ]]; then
      pass "vets-service read vets ($count vets; no create API, RDS covered by its health in check 4)"
    else
      fail "vets-service read vets" "Empty or invalid vet list" "Response: $(short "$HTTP_BODY")"
    fi
  elif [[ "$HTTP_CODE" == "000" ]]; then
    fail "vets-service read vets" "Request failed: $(short "$HTTP_BODY")"
  fi
else
  fail "RDS checks" "Skipped: no connection to api-gateway"
fi

# --- Summary -------------------------------------------------------------------

echo ""
echo "============================================"
echo "  Passed: $PASSED   Failed: $FAILED"
if [[ "$FAILED" -eq 0 ]]; then
  echo "  RESULT: PASS"
  echo "============================================"
  exit 0
fi
echo "  RESULT: FAIL"
for c in "${FAILED_CHECKS[@]}"; do
  echo "    - $c"
done
echo "============================================"
exit 1

#!/usr/bin/env bash
# Validate the petclinic-service Helm chart for every service and environment (PETPLAT-110).
#
# For each release (8 services x 2 envs = 16):
#   1. helm lint   helm/petclinic-service/ -f helm-values/{service}.yaml -f helm-values/{env}.yaml
#   2. helm template ... > {out}/{env}/{service}.yaml
#   3. kubectl apply --dry-run=client -f {out}/{env}/{service}.yaml
#   4. check the rendered output: ports, env vars, secrets, probes, replicas,
#      HPA and PDB, against the expectations table below
#      (source: k8s/base/ and k8s/overlays/, docs/technical-spec.md).
# Also runs a plain `helm lint helm/petclinic-service/` once.
#
# Read-only: nothing is installed. Step 3 needs a reachable cluster in the
# current kubectl context, because kubectl downloads the API schema from it
# (it creates nothing). Use --no-dry-run to skip it when offline.
#
# Usage:
#   scripts/validate-helm.sh                       # all 16 releases
#   scripts/validate-helm.sh --env dev             # 8 dev releases
#   scripts/validate-helm.sh --service api-gateway # api-gateway, dev and prod
#   scripts/validate-helm.sh --out /tmp/rendered   # keep the rendered YAML there
#   scripts/validate-helm.sh --no-dry-run          # skip kubectl (no cluster)
#
# Exit code: 0 if everything passed, 1 otherwise.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHART="${REPO_ROOT}/helm/petclinic-service"
VALUES_DIR="${REPO_ROOT}/helm-values"

ALL_SERVICES="config-server discovery-server api-gateway customers-service visits-service vets-service genai-service admin-server"
ALL_ENVS="dev prod"

ENVS="${ALL_ENVS}"
SERVICES="${ALL_SERVICES}"
OUT_DIR=""
DRY_RUN=1

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)        ENVS="${2:?--env needs dev or prod}"; shift 2 ;;
    --service)    SERVICES="${2:?--service needs a service name}"; shift 2 ;;
    --out)        OUT_DIR="${2:?--out needs a directory}"; shift 2 ;;
    --no-dry-run) DRY_RUN=0; shift ;;
    -h|--help)    usage 0 ;;
    *)            echo "Unknown argument: $1" >&2; usage 1 ;;
  esac
done

for e in ${ENVS}; do
  [[ " ${ALL_ENVS} " == *" ${e} "* ]] || { echo "Unknown env: ${e} (dev|prod)" >&2; exit 1; }
done
for s in ${SERVICES}; do
  [[ " ${ALL_SERVICES} " == *" ${s} "* ]] || { echo "Unknown service: ${s}" >&2; exit 1; }
done

command -v helm >/dev/null || { echo "helm not found" >&2; exit 1; }
if [[ ${DRY_RUN} -eq 1 ]]; then
  command -v kubectl >/dev/null || { echo "kubectl not found (or use --no-dry-run)" >&2; exit 1; }
fi

if [[ -z "${OUT_DIR}" ]]; then
  OUT_DIR="$(mktemp -d)"
fi
mkdir -p "${OUT_DIR}"

# ---------------------------------------------------------------------------
# Expected values. Source: k8s/base/{service}/deployment.yaml (ports, profiles,
# secrets, init containers), k8s/overlays/{dev,prod} (replicas, HPA),
# docs/technical-spec.md#pod-disruption-budgets-prod-only (PDB).
# ---------------------------------------------------------------------------
port_of() {
  case "$1" in
    config-server) echo 8888 ;; discovery-server) echo 8761 ;; api-gateway) echo 8080 ;;
    customers-service) echo 8081 ;; visits-service) echo 8082 ;; vets-service) echo 8083 ;;
    genai-service) echo 8084 ;; admin-server) echo 9090 ;;
  esac
}
profiles_of() {
  case "$1" in
    customers-service|visits-service) echo "docker,mysql" ;;
    vets-service) echo "docker,mysql,production" ;;
    genai-service) echo "docker,production" ;;
    *) echo "docker" ;;
  esac
}
# number of wait-for init containers
inits_of() {
  case "$1" in
    config-server) echo 0 ;; discovery-server) echo 1 ;; visits-service) echo 3 ;; *) echo 2 ;;
  esac
}
replicas_of() {  # $1 service, $2 env
  [[ "$2" == dev ]] && { echo 1; return; }
  case "$1" in genai-service|admin-server) echo 1 ;; *) echo 2 ;; esac
}
hpa_of() {       # "min max" or empty
  [[ "$2" == dev ]] && return
  case "$1" in
    api-gateway) echo "2 6" ;;
    customers-service|visits-service|vets-service) echo "2 4" ;;
    genai-service) echo "1 3" ;;
  esac
}
has_pdb() {
  [[ "$2" == prod ]] || return 1
  case "$1" in genai-service|admin-server) return 1 ;; *) return 0 ;; esac
}

# ---------------------------------------------------------------------------
FAILURES=0
pass() { printf '    ok    %s\n' "$1"; }
fail() { printf '    FAIL  %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# expect FILE "description" "fixed string"   -> the rendered file contains the string
expect() {
  if grep -qF -- "$3" "$1"; then pass "$2"; else fail "$2 (expected: $3)"; fi
}
# expect_count FILE "description" "regex" N  -> the regex matches N lines
expect_count() {
  local n; n=$(grep -cE -- "$3" "$1" || true)
  if [[ "${n}" -eq "$4" ]]; then pass "$2"; else fail "$2 (expected $4, found ${n})"; fi
}

echo "Chart:     ${CHART}"
echo "Rendered:  ${OUT_DIR}"
if [[ ${DRY_RUN} -eq 1 ]]; then
  echo "kubectl:   dry-run=client against context '$(kubectl config current-context 2>/dev/null || echo none)' (read-only)"
else
  echo "kubectl:   skipped (--no-dry-run)"
fi
echo

echo "== helm lint (chart defaults)"
if helm lint "${CHART}" >/dev/null 2>&1; then pass "helm lint ${CHART#"${REPO_ROOT}"/}"; else fail "helm lint ${CHART#"${REPO_ROOT}"/}"; fi

for env in ${ENVS}; do
  mkdir -p "${OUT_DIR}/${env}"
  for svc in ${SERVICES}; do
    echo
    echo "== ${svc} (${env})"
    out="${OUT_DIR}/${env}/${svc}.yaml"
    vals=(-f "${VALUES_DIR}/${svc}.yaml" -f "${VALUES_DIR}/${env}.yaml")

    # 1. lint with this service's values
    if lint_out=$(helm lint "${CHART}" "${vals[@]}" 2>&1) && ! grep -qE 'WARN|ERROR' <<<"${lint_out}"; then
      pass "helm lint"
    else
      fail "helm lint"; echo "${lint_out}" | sed 's/^/          /'
    fi

    # 2. render
    if ! helm template "${svc}-${env}" "${CHART}" -n "petclinic-${env}" "${vals[@]}" >"${out}" 2>"${out}.err"; then
      fail "helm template"; sed 's/^/          /' "${out}.err"; continue
    fi
    rm -f "${out}.err"
    pass "helm template -> ${out}"

    # 3. kubectl client-side dry-run
    if [[ ${DRY_RUN} -eq 1 ]]; then
      if dr_out=$(kubectl apply --dry-run=client -f "${out}" 2>&1); then
        pass "kubectl apply --dry-run=client ($(grep -c 'dry run' <<<"${dr_out}") objects)"
      else
        fail "kubectl apply --dry-run=client"; echo "${dr_out}" | sed 's/^/          /'
      fi
    fi

    # 4. content checks
    port=$(port_of "${svc}")
    expect "${out}" "namespace petclinic-${env}"            "namespace: petclinic-${env}"
    expect "${out}" "image petclinic-${env}/${svc}"         "dkr.ecr.eu-central-1.amazonaws.com/petclinic-${env}/${svc}:"
    expect "${out}" "containerPort ${port}"                 "containerPort: ${port}"
    expect "${out}" "service port ${port}"                  "port: ${port}"
    expect "${out}" "SPRING_PROFILES_ACTIVE=$(profiles_of "${svc}")" "value: \"$(profiles_of "${svc}")\""
    expect "${out}" "CONFIG_SERVER_URL in ConfigMap"        'CONFIG_SERVER_URL: "http://config-server:8888"'
    expect "${out}" "replicas $(replicas_of "${svc}" "${env}")" "replicas: $(replicas_of "${svc}" "${env}")"
    expect_count "${out}" "startup/readiness/liveness probes" '^\s+(startupProbe|readinessProbe|livenessProbe):' 3
    if [[ "${svc}" == config-server ]]; then
      expect_count "${out}" "probes use /actuator/health"   'path: /actuator/health$' 3
      expect "${out}" "GIT_REPO"                            'GIT_REPO: "https://github.com/spring-petclinic/spring-petclinic-microservices-config"'
    else
      expect "${out}" "readiness path"                      "path: /actuator/health/readiness"
      expect "${out}" "liveness path"                       "path: /actuator/health/liveness"
    fi
    expect_count "${out}" "$(inits_of "${svc}") wait-for init containers" '^\s+- name: wait-for-' "$(inits_of "${svc}")"

    case "${svc}" in
      customers-service|visits-service|vets-service)
        expect "${out}" "SPRING_DATASOURCE_URL petclinic-${env}-mysql" "SPRING_DATASOURCE_URL: \"jdbc:mysql://petclinic-${env}-mysql."
        expect_count "${out}" "rds-credentials secretKeyRefs (username, password)" 'name: rds-credentials$' 2
        expect "${out}" "SPRING_DATASOURCE_USERNAME from secret" "key: username"
        expect "${out}" "SPRING_DATASOURCE_PASSWORD from secret" "key: password"
        ;;
      genai-service)
        expect "${out}" "OPENAI_API_KEY from openai-api-key"  "name: openai-api-key"
        expect "${out}" "OPENAI_API_KEY key"                  "key: OPENAI_API_KEY"
        ;;
      *)
        expect_count "${out}" "no secretKeyRefs"              'secretKeyRef:' 0
        ;;
    esac

    hpa=$(hpa_of "${svc}" "${env}")
    if [[ -n "${hpa}" ]]; then
      read -r hmin hmax <<<"${hpa}"
      expect "${out}" "HPA min ${hmin}"                     "minReplicas: ${hmin}"
      expect "${out}" "HPA max ${hmax}"                     "maxReplicas: ${hmax}"
      expect "${out}" "HPA CPU 70%"                         "averageUtilization: 70"
    else
      expect_count "${out}" "no HPA"                        '^kind: HorizontalPodAutoscaler' 0
    fi
    if has_pdb "${svc}" "${env}"; then
      expect "${out}" "PDB minAvailable 1"                  "minAvailable: 1"
    else
      expect_count "${out}" "no PDB"                        '^kind: PodDisruptionBudget' 0
    fi
  done
done

echo
if [[ ${FAILURES} -eq 0 ]]; then
  echo "PASSED: all checks OK. Rendered manifests in ${OUT_DIR}"
  exit 0
else
  echo "FAILED: ${FAILURES} check(s) failed. Rendered manifests in ${OUT_DIR}"
  exit 1
fi

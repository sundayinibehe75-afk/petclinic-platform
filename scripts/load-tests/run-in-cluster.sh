#!/usr/bin/env bash
set -euo pipefail

#
# run-in-cluster.sh — Run a k6 load test as a Job in the load-test namespace (PETPLAT-102)
#
# The k6 pod calls api-gateway inside the cluster (http://api-gateway.<target-ns>:8080),
# so the results are not skewed by the internet path or the ALB.
#
# Usage:
#   ./scripts/load-tests/run-in-cluster.sh <scenario> [vus]
#     scenario: list-owners | create-visit | get-vets | gateway-routing | all-scenarios
#     vus:      virtual users per scenario (default 5)
#
# Optional environment variables:
#   TARGET_NS   namespace of the app            (default petclinic-dev)
#   BASE_URL    api-gateway URL                 (default http://api-gateway.$TARGET_NS:8080)
#   RAMP_UP / STEADY / RAMP_DOWN   k6 durations (default 1m / 5m / 1m)
#   THINK_TIME  seconds between iterations      (default 1)
#   ALLOW_PROD  "true" to allow a prod target   (default: refused)
#   KEEP_POLICY "true" to keep the temporary NetworkPolicy after the run
#
# Examples:
#   ./scripts/load-tests/run-in-cluster.sh all-scenarios 5
#   STEADY=10m ./scripts/load-tests/run-in-cluster.sh list-owners 20
#
# What it does:
#   1. Creates the load-test namespace (PSA restricted) and the ConfigMap with the scripts
#   2. Applies the temporary NetworkPolicy allow-load-test-to-api-gateway in $TARGET_NS
#   3. Replaces any earlier k6 Job, starts a new one and follows its log
#   4. Saves the log to scripts/load-tests/results/ and removes the NetworkPolicy
# Exit code: 0 if k6 passed (all thresholds met), 1 otherwise.
#

DIR="$(cd "$(dirname "$0")" && pwd)"
SCENARIOS="list-owners create-visit get-vets gateway-routing all-scenarios"

usage() {
  echo "Usage: $0 <scenario> [vus]"
  echo "  scenario: ${SCENARIOS// / | }"
  echo "  vus:      virtual users per scenario (default 5)"
  exit 1
}

[[ $# -ge 1 && $# -le 2 ]] || usage
SCENARIO="$1"
VUS="${2:-5}"
[[ " $SCENARIOS " == *" $SCENARIO "* ]] || { echo "Error: unknown scenario '$SCENARIO'"; usage; }
[[ "$VUS" =~ ^[1-9][0-9]*$ ]] || { echo "Error: vus must be a positive whole number"; usage; }

TARGET_NS="${TARGET_NS:-petclinic-dev}"
BASE_URL="${BASE_URL:-http://api-gateway.${TARGET_NS}:8080}"
RAMP_UP="${RAMP_UP:-1m}"
STEADY="${STEADY:-5m}"
RAMP_DOWN="${RAMP_DOWN:-1m}"
THINK_TIME="${THINK_TIME:-1}"
ALLOW_PROD="${ALLOW_PROD:-false}"
LT_NS="load-test"

if [[ "$TARGET_NS$BASE_URL" == *prod* && "$ALLOW_PROD" != "true" ]]; then
  echo "Error: target $TARGET_NS / $BASE_URL looks like prod. Set ALLOW_PROD=true to run against it."
  exit 1
fi

for v in BASE_URL RAMP_UP STEADY RAMP_DOWN THINK_TIME; do
  # The values are put into job.yaml with sed: refuse characters that would break it.
  if [[ "${!v}" =~ [\"\|\\] ]]; then
    echo "Error: $v contains a character that is not allowed (\" | \\)"
    exit 1
  fi
done

for tool in kubectl sed; do
  command -v "$tool" >/dev/null 2>&1 || { echo "Error: '$tool' is required"; exit 1; }
done

# shellcheck disable=SC2329  # invoked by the EXIT trap below
cleanup_policy() {
  if [[ "${KEEP_POLICY:-false}" != "true" ]]; then
    echo ""
    echo "Removing the temporary NetworkPolicy from $TARGET_NS"
    kubectl delete -n "$TARGET_NS" -f "$DIR/k8s/allow-load-test-ingress.yaml" --ignore-not-found || true
  fi
}

echo "============================================"
echo "  k6 load test: $SCENARIO, $VUS VUs per scenario"
echo "  Target:  $BASE_URL"
echo "  Phases:  ramp-up $RAMP_UP, steady $STEADY, ramp-down $RAMP_DOWN"
echo "  Context: $(kubectl config current-context)"
echo "============================================"

kubectl get namespace "$TARGET_NS" -o name >/dev/null

# 1. Namespace + scripts
kubectl apply -f "$DIR/k8s/namespace.yaml"
js_args=()
for f in "$DIR"/*.js; do
  js_args+=("--from-file=$f")
done
kubectl create configmap k6-scripts -n "$LT_NS" "${js_args[@]}" --dry-run=client -o yaml | kubectl apply -f -

# 2. Temporary NetworkPolicy (removed on exit, also on Ctrl-C or error)
trap cleanup_policy EXIT
kubectl apply -n "$TARGET_NS" -f "$DIR/k8s/allow-load-test-ingress.yaml"

# 3. Job (Jobs cannot be changed, so an earlier one is deleted first)
kubectl delete job k6 -n "$LT_NS" --ignore-not-found --wait=true
sed -e "s|__SCRIPT__|${SCENARIO}.js|" \
  -e "s|__BASE_URL__|${BASE_URL}|" \
  -e "s|__VUS__|${VUS}|" \
  -e "s|__RAMP_UP__|${RAMP_UP}|" \
  -e "s|__STEADY__|${STEADY}|" \
  -e "s|__RAMP_DOWN__|${RAMP_DOWN}|" \
  -e "s|__THINK_TIME__|${THINK_TIME}|" \
  -e "s|__ALLOW_PROD__|${ALLOW_PROD}|" \
  "$DIR/k8s/job.yaml" | kubectl apply -f -

echo "Waiting for the k6 pod to start ..."
phase=""
for _ in $(seq 1 60); do
  phase=$(kubectl get pods -n "$LT_NS" -l job-name=k6 -o jsonpath='{.items[0].status.phase}' 2>/dev/null || true)
  [[ "$phase" == "Running" || "$phase" == "Succeeded" || "$phase" == "Failed" ]] && break
  sleep 5
done
if [[ "$phase" != "Running" && "$phase" != "Succeeded" && "$phase" != "Failed" ]]; then
  echo "Error: the k6 pod did not start (phase '${phase:-none}'). Events:"
  kubectl get events -n "$LT_NS" --sort-by=.lastTimestamp | tail -n 10
  exit 1
fi

# 4. Follow and save the log
mkdir -p "$DIR/results"
LOG="$DIR/results/$(date -u '+%Y%m%dT%H%M%SZ')-${SCENARIO}-vus${VUS}.log"
kubectl logs -f -n "$LT_NS" job/k6 | tee "$LOG" || true

for _ in $(seq 1 30); do
  succeeded=$(kubectl get job k6 -n "$LT_NS" -o jsonpath='{.status.succeeded}')
  failed=$(kubectl get job k6 -n "$LT_NS" -o jsonpath='{.status.failed}')
  [[ -n "$succeeded" || -n "$failed" ]] && break
  sleep 2
done

echo ""
echo "Log saved to $LOG"
if [[ "${succeeded:-0}" -ge 1 ]]; then
  echo "RESULT: PASS (all thresholds met)"
  exit 0
fi
echo "RESULT: FAIL (thresholds crossed or k6 error; exit code 99 = thresholds, 108 = aborted, see the log)"
exit 1

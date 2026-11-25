#!/usr/bin/env bash
set -euo pipefail

#
# update-eks-ip.sh — Allow your current public IP on the EKS API endpoint (PETPLAT-14)
#
# Your home IP changes often. When it does, kubectl times out because the
# cluster's public endpoint only accepts the CIDRs in its allowlist.
# This script replaces the allowlist with:
#     <your current IP>/32  +  eks_extra_public_access_cidrs (from Terraform)
#
# It calls the EKS API directly, so it is much faster than a full
# `terraform apply`. It does not cause drift: Terraform auto-detects the same
# IP at plan time and computes the same list.
#
# Idempotent: if the allowlist is already correct, nothing is changed.
#
# Usage (from the repo root):
#   ./scripts/update-eks-ip.sh dev
#   ./scripts/update-eks-ip.sh prod
#   ./scripts/update-eks-ip.sh dev 198.51.100.0/24     # also allow extra CIDRs
#                                                    # (replaces the Terraform extras)
#

REGION="eu-central-1"
PROJECT="petclinic"

usage() {
  echo "Usage: $0 <dev|prod> [extra-cidr ...]"
  exit 1
}

[[ $# -ge 1 ]] || usage
ENV="$1"; shift
[[ "$ENV" == "dev" || "$ENV" == "prod" ]] || usage
CLUSTER="${PROJECT}-${ENV}"
TF_DIR="terraform/environments/${ENV}"

command -v aws >/dev/null 2>&1 || { echo "Error: AWS CLI not found"; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "Error: curl not found"; exit 1; }

# --- 1. Current public IP ------------------------------------------------------
MY_IP=$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')
if [[ ! "$MY_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
  echo "Error: could not detect your public IPv4 (got: '${MY_IP}')"
  exit 1
fi
echo "[ip]  Your public IP: ${MY_IP}"

# --- 2. Extra CIDRs ------------------------------------------------------------
# Command-line CIDRs win; otherwise use the extras Terraform last applied.
EXTRAS=()
if [[ $# -gt 0 ]]; then
  EXTRAS=("$@")
elif command -v terraform >/dev/null 2>&1 && \
     TF_OUT=$(terraform -chdir="$TF_DIR" output -json eks_extra_public_access_cidrs 2>/dev/null); then
  # JSON list such as ["198.51.100.0/24"] -> words
  read -r -a EXTRAS <<< "$(echo "$TF_OUT" | tr -d '[]" \r\n' | tr ',' ' ')"
fi

for c in "${EXTRAS[@]}"; do
  [[ "$c" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || { echo "Error: invalid CIDR '$c'"; exit 1; }
  [[ "${c##*/}" -ge 8 ]] || { echo "Error: '$c' is too broad (prefix must be /8 or longer)"; exit 1; }
done

# Desired list: my IP first, then the extras, without duplicates.
DESIRED=("${MY_IP}/32")
for c in "${EXTRAS[@]}"; do
  [[ " ${DESIRED[*]} " == *" $c "* ]] || DESIRED+=("$c")
done

# --- 3. Compare with the cluster -----------------------------------------------
CURRENT=$(aws eks describe-cluster --name "$CLUSTER" --region "$REGION" \
  --query 'cluster.resourcesVpcConfig.publicAccessCidrs' --output text 2>/dev/null) \
  || { echo "Error: cluster ${CLUSTER} not found in ${REGION} (or no access)"; exit 1; }

sorted() { tr ' \t' '\n\n' | grep -v '^$' | sort -u | tr '\n' ' '; }
if [[ "$(echo "$CURRENT" | sorted)" == "$(echo "${DESIRED[*]}" | sorted)" ]]; then
  echo "[eks] ${CLUSTER} already allows: ${DESIRED[*]} — nothing to do"
  exit 0
fi
echo "[eks] Current allowlist: ${CURRENT}"
echo "[eks] New allowlist:     ${DESIRED[*]}"

# --- 4. Update (keeps both endpoints enabled, as Terraform sets them) ----------
CIDRS_JSON=$(printf '"%s",' "${DESIRED[@]}"); CIDRS_JSON="[${CIDRS_JSON%,}]"
UPDATE_ID=$(aws eks update-cluster-config --name "$CLUSTER" --region "$REGION" \
  --resources-vpc-config "{\"endpointPublicAccess\":true,\"endpointPrivateAccess\":true,\"publicAccessCidrs\":${CIDRS_JSON}}" \
  --query 'update.id' --output text)
echo "[eks] Update ${UPDATE_ID} started — waiting for it to finish (usually 2-5 minutes)..."

while true; do
  STATUS=$(aws eks describe-update --name "$CLUSTER" --region "$REGION" --update-id "$UPDATE_ID" \
    --query 'update.status' --output text)
  case "$STATUS" in
    Successful) break ;;
    Failed|Cancelled)
      echo "Error: update ${STATUS}:"
      aws eks describe-update --name "$CLUSTER" --region "$REGION" --update-id "$UPDATE_ID" --query 'update.errors'
      exit 1 ;;
    *) sleep 15 ;;
  esac
done

echo ""
echo "Done. ${CLUSTER} now allows: ${DESIRED[*]}"
echo "Test it: kubectl get nodes"

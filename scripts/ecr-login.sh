#!/usr/bin/env bash
set -euo pipefail

#
# ecr-login.sh — Log Docker in to the private ECR registry (PETPLAT-21)
#
# Gets a temporary ECR password from AWS (valid 12 hours) and pipes it to
# `docker login`, so it never appears in a command line or `ps` output.
# Docker then stores it in its credential store (Docker Desktop: OS keychain).
# Without a credsStore (common on Linux) Docker writes it base64-encoded to
# ~/.docker/config.json; for that case consider amazon-ecr-credential-helper.
#
#   aws ecr get-login-password --region <region> \
#     | docker login --username AWS --password-stdin <account>.dkr.ecr.<region>.amazonaws.com
#
# Works on macOS (bash 3.2+), Linux and Git Bash on Windows.
# Spec: docs/technical-spec.md#ecr-authentication
#
# Usage:
#   ./scripts/ecr-login.sh                       # region eu-central-1
#   ./scripts/ecr-login.sh --region eu-central-1
#
# Then push, e.g.:
#   docker push <account>.dkr.ecr.eu-central-1.amazonaws.com/petclinic-dev/api-gateway:<tag>
#

REGION="eu-central-1"

usage() {
  echo "Usage: $0 [--region <aws-region>]"
  echo "  --region   AWS region of the ECR registry (default: eu-central-1)"
  exit "${1:-1}"
}

# --- Parse arguments ---------------------------------------------------------
while [ $# -gt 0 ]; do
  case "$1" in
    --region)
      [ $# -ge 2 ] && [ -n "$2" ] || usage
      REGION="$2"
      shift 2
      ;;
    --region=*)
      REGION="${1#--region=}"
      [ -n "$REGION" ] || usage
      shift
      ;;
    -h|--help) usage 0 ;;
    *) echo "Unknown argument: $1"; usage ;;
  esac
done

case "$REGION" in
  [a-z][a-z]-*-[0-9]) ;;
  *) echo "Error: invalid region '$REGION' (expected e.g. eu-central-1)"; exit 1 ;;
esac

# --- Pre-flight checks -------------------------------------------------------
command -v aws >/dev/null 2>&1    || { echo "Error: AWS CLI not found"; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "Error: docker not found"; exit 1; }
docker info >/dev/null 2>&1       || { echo "Error: Docker daemon is not running (start Docker Desktop / dockerd)"; exit 1; }

IDENTITY=$(aws sts get-caller-identity --query '[Account,Arn]' --output text) \
  || { echo "Error: AWS credentials not configured (aws sts get-caller-identity failed)"; exit 1; }
ACCOUNT_ID=$(echo "$IDENTITY" | cut -f1)
CALLER_ARN=$(echo "$IDENTITY" | cut -f2)
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

# --- Login -------------------------------------------------------------------
echo "AWS identity: ${CALLER_ARN}"
echo "Logging in to ${REGISTRY} ..."
aws ecr get-login-password --region "$REGION" \
  | docker login --username AWS --password-stdin "$REGISTRY"

echo ""
echo "Done. Docker can now push/pull ${REGISTRY}/petclinic-{env}/{service}:{tag} (token valid ~12 hours)."

#!/usr/bin/env bash
set -euo pipefail

#
# bootstrap-state.sh — Create the Terraform remote state backend (PETPLAT-2)
#
# Creates (once) the shared resources Terraform needs BEFORE it can run:
#   - S3 bucket   petclinic-terraform-state-{account-id}  (stores state files)
#   - DynamoDB    petclinic-terraform-locks               (state locking)
#   - EBS encryption by default for the region (account-wide setting, so it
#     lives here rather than in a dev/prod state that may be destroyed)
#
# Why a script and not Terraform? Terraform needs the bucket to store its own
# state, so the bucket cannot be created by the Terraform that uses it
# ("chicken and egg"). This runs once per AWS account, before `terraform init`.
#
# Idempotent: every step checks or enforces the desired state, so running it
# again changes nothing and is safe.
#
# Spec: docs/technical-spec.md#terraform-state-backend
#
# Usage:
#   ./scripts/bootstrap-state.sh                       # region eu-central-1
#   ./scripts/bootstrap-state.sh --region eu-central-1
#

REGION="eu-central-1"
PROJECT="petclinic"
TABLE_NAME="${PROJECT}-terraform-locks"

usage() {
  echo "Usage: $0 [--region <aws-region>]"
  echo "  --region   AWS region for the state bucket and lock table (default: eu-central-1)"
  exit 1
}

# --- Parse arguments ---------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)
      [[ $# -ge 2 && -n "$2" ]] || usage
      REGION="$2"
      shift 2
      ;;
    -h|--help) usage ;;
    *) echo "Error: unknown argument '$1'"; usage ;;
  esac
done

# --- Pre-flight checks -------------------------------------------------------
command -v aws >/dev/null 2>&1 || { echo "Error: AWS CLI not found"; exit 1; }

# Look up the account ID from the current credentials (no keys are printed).
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text) \
  || { echo "Error: AWS credentials not configured or invalid"; exit 1; }

BUCKET_NAME="${PROJECT}-terraform-state-${ACCOUNT_ID}"

# Tags for these shared bootstrap resources (they serve both dev and prod).
TAG_PROJECT="${PROJECT}"
TAG_ENVIRONMENT="shared"
TAG_MANAGED_BY="bootstrap-script"

echo "Region:         ${REGION}"
echo "State bucket:   ${BUCKET_NAME}"
echo "Lock table:     ${TABLE_NAME}"
echo ""

# --- 1. S3 bucket ------------------------------------------------------------
# head-bucket: exit 0 = exists and we own it; "404" = doesn't exist;
# "403" = exists but belongs to someone else (bucket names are global).
if HEAD_OUT=$(aws s3api head-bucket --bucket "$BUCKET_NAME" 2>&1); then
  echo "[s3]  Bucket already exists — skipping create"
elif grep -q "404" <<<"$HEAD_OUT"; then
  echo "[s3]  Creating bucket..."
  if [[ "$REGION" == "us-east-1" ]]; then
    # us-east-1 is the default and rejects an explicit LocationConstraint.
    aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION" >/dev/null
  else
    aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION" \
      --create-bucket-configuration "LocationConstraint=${REGION}" >/dev/null
  fi
  aws s3api wait bucket-exists --bucket "$BUCKET_NAME"
else
  echo "Error: cannot use bucket ${BUCKET_NAME}: ${HEAD_OUT}"
  exit 1
fi

# The "put" calls below always set the desired config, so re-running is safe.
echo "[s3]  Blocking all public access (4 settings)..."
aws s3api put-public-access-block --bucket "$BUCKET_NAME" \
  --public-access-block-configuration \
  "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"

echo "[s3]  Enabling versioning..."
aws s3api put-bucket-versioning --bucket "$BUCKET_NAME" \
  --versioning-configuration Status=Enabled

echo "[s3]  Enabling default encryption (AES256 / SSE-S3)..."
aws s3api put-bucket-encryption --bucket "$BUCKET_NAME" \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

echo "[s3]  Applying tags..."
aws s3api put-bucket-tagging --bucket "$BUCKET_NAME" --tagging \
  "TagSet=[{Key=Project,Value=${TAG_PROJECT}},{Key=Environment,Value=${TAG_ENVIRONMENT}},{Key=ManagedBy,Value=${TAG_MANAGED_BY}}]"

# --- 2. DynamoDB lock table --------------------------------------------------
if aws dynamodb describe-table --table-name "$TABLE_NAME" --region "$REGION" >/dev/null 2>&1; then
  echo "[ddb] Table already exists — skipping create"
else
  echo "[ddb] Creating table (on-demand billing, LockID String key)..."
  aws dynamodb create-table \
    --region "$REGION" \
    --table-name "$TABLE_NAME" \
    --attribute-definitions AttributeName=LockID,AttributeType=S \
    --key-schema AttributeName=LockID,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST \
    --tags "Key=Project,Value=${TAG_PROJECT}" \
           "Key=Environment,Value=${TAG_ENVIRONMENT}" \
           "Key=ManagedBy,Value=${TAG_MANAGED_BY}" >/dev/null
  echo "[ddb] Waiting for table to become ACTIVE..."
  aws dynamodb wait table-exists --table-name "$TABLE_NAME" --region "$REGION"
fi

# --- 3. EBS encryption by default --------------------------------------------
# Account + region setting: every new EBS volume (node disks, PersistentVolumes
# from the EBS CSI driver) is encrypted with the AWS-managed aws/ebs key.
# Existing volumes are not changed. Spec: Security Controls > Encryption Matrix.
if [[ "$(aws ec2 get-ebs-encryption-by-default --region "$REGION" --query EbsEncryptionByDefault --output text)" == "True" ]]; then
  echo "[ebs] Encryption by default already enabled — skipping"
else
  echo "[ebs] Enabling EBS encryption by default in ${REGION}..."
  aws ec2 enable-ebs-encryption-by-default --region "$REGION" >/dev/null
fi

# --- Summary -----------------------------------------------------------------
echo ""
echo "Done. Use these values in terraform/environments/{dev,prod}/backend.tf:"
echo "  bucket         = \"${BUCKET_NAME}\""
echo "  dynamodb_table = \"${TABLE_NAME}\""
echo "  region         = \"${REGION}\""

#!/usr/bin/env bash
set -euo pipefail

#
# install-lb-controller.sh — Install the AWS Load Balancer Controller on EKS (PETPLAT-29)
#
# 1. Reads the cluster name, VPC ID and IRSA role ARN from Terraform outputs.
# 2. Adds the "eks" Helm repo (https://aws.github.io/eks-charts).
# 3. Applies the controller CRDs from the pinned chart version.
# 4. Runs helm install into kube-system with the service account
#    "aws-load-balancer-controller" annotated with the IRSA role ARN.
#    The chart also creates the "alb" IngressClass.
#
# region and vpcId are passed explicitly: the nodes allow IMDSv2 with hop
# limit 1, so the controller pod cannot look them up from instance metadata.
#
# Prerequisites: aws, kubectl (pointed at the cluster), helm, terraform;
# the environment applied (EKS + module.eks.aws_iam_role.lb_controller).
# Spec: docs/technical-spec.md#aws-load-balancer-controller
#       docs/technical-spec.md#irsa-roles
#
# Usage (from anywhere in the repo):
#   ./scripts/install-lb-controller.sh dev
#   ./scripts/install-lb-controller.sh prod
#

CHART_VERSION="3.7.1" # controller v3.7.1; matches terraform/modules/eks/lb-controller-iam-policy.json
REGION="eu-central-1"
NAMESPACE="kube-system"
SERVICE_ACCOUNT="aws-load-balancer-controller"
RELEASE="aws-load-balancer-controller"

usage() {
  echo "Usage: $0 <dev|prod>"
  exit "${1:-1}"
}

[ $# -eq 1 ] || usage
case "$1" in
  dev|prod) ENV="$1" ;;
  -h|--help) usage 0 ;;
  *) echo "Error: environment must be dev or prod"; usage ;;
esac

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TF_DIR="${REPO_ROOT}/terraform/environments/${ENV}"

# --- Pre-flight checks -------------------------------------------------------
for cmd in aws kubectl helm terraform; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Error: $cmd not found"; exit 1; }
done

tf_output() {
  (cd "$TF_DIR" && terraform output -raw "$1")
}

CLUSTER_NAME=$(tf_output eks_cluster_name) || { echo "Error: no eks_cluster_name output — is ${ENV} applied?"; exit 1; }
VPC_ID=$(tf_output vpc_id)                 || { echo "Error: no vpc_id output"; exit 1; }
ROLE_ARN=$(tf_output eks_lb_controller_role_arn) \
  || { echo "Error: no eks_lb_controller_role_arn output — apply the LB controller IAM role first"; exit 1; }

CURRENT_CONTEXT=$(kubectl config current-context)
case "$CURRENT_CONTEXT" in
  *"$CLUSTER_NAME"*) ;;
  *)
    echo "Error: kubectl context '${CURRENT_CONTEXT}' is not ${CLUSTER_NAME}."
    echo "Run: aws eks update-kubeconfig --name ${CLUSTER_NAME} --region ${REGION}"
    exit 1
    ;;
esac

echo "Cluster:   ${CLUSTER_NAME}"
echo "VPC:       ${VPC_ID}"
echo "IRSA role: ${ROLE_ARN}"
echo "Chart:     eks/aws-load-balancer-controller ${CHART_VERSION}"
echo ""

# --- Helm repo ---------------------------------------------------------------
helm repo add eks https://aws.github.io/eks-charts --force-update
helm repo update eks

# --- CRDs (from the same chart version) ---------------------------------------
# helm install only creates CRDs on first install and never upgrades them,
# so they are applied explicitly.
WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT
helm pull eks/aws-load-balancer-controller --version "$CHART_VERSION" --untar --untardir "$WORK_DIR"
kubectl apply -f "${WORK_DIR}/aws-load-balancer-controller/crds/"

# --- Install -------------------------------------------------------------------
# upgrade --install: installs the first time, and is safe to re-run.
helm upgrade --install "$RELEASE" eks/aws-load-balancer-controller \
  --version "$CHART_VERSION" \
  --namespace "$NAMESPACE" \
  --set clusterName="$CLUSTER_NAME" \
  --set region="$REGION" \
  --set vpcId="$VPC_ID" \
  --set serviceAccount.create=true \
  --set serviceAccount.name="$SERVICE_ACCOUNT" \
  --set-string serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="$ROLE_ARN" \
  --wait --timeout 5m

echo ""
kubectl get deployment "$RELEASE" -n "$NAMESPACE"
kubectl get ingressclass alb
echo ""
echo "Done. The controller now turns Ingresses with class 'alb' into ALBs."

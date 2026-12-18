# Compliance Checklist

**Last Updated:** 2026-12-18

**Purpose:** One place to find the platform's security controls (encryption, access control, audit logging, data protection, vulnerability scanning) and the remediation SLAs (PETPLAT-100). Where the evidence already exists, this page links to it in [security-audit.md](./security-audit.md), the [technical spec](./technical-spec.md) and the Terraform, instead of repeating it.

Status is for the code in this repository and the dev environment. Prod is not applied.

**Status values used below:**
- ✅ in place
- ⚠️ gap or accepted risk, with the finding ID from the [Audit Findings Register](./security-audit.md#audit-findings-register)
- ❌ not in place

## Table of Contents

1. [Encryption at Rest](#encryption-at-rest)
2. [Encryption in Transit](#encryption-in-transit)
3. [IAM Roles](#iam-roles)
4. [Kubernetes RBAC](#kubernetes-rbac)
5. [Audit Logging](#audit-logging)
6. [Data Classification](#data-classification)
7. [GDPR: Data Residency](#gdpr-data-residency)
8. [Vulnerability Scanning Schedule](#vulnerability-scanning-schedule)
9. [Remediation SLAs](#remediation-slas)
10. [Review Cadence](#review-cadence)

---

## Encryption at Rest

Spec: [Encryption Matrix](./technical-spec.md#encryption-matrix). All keys are AWS managed. No customer managed KMS keys are used, for cost (Checkov skips CKV_AWS_149 and CKV_AWS_136, see [Earlier Skips](./security-audit.md#earlier-skips)).

| Resource | Encryption | Key | Set in | Status |
|----------|-----------|-----|--------|--------|
| RDS MySQL (`petclinic-{env}-mysql`), including automated backups | KMS | AWS managed `aws/rds` | `terraform/modules/rds/main.tf` (`storage_encrypted = true`) | ✅ |
| EBS: node root volumes | KMS | AWS managed `aws/ebs` | `terraform/modules/eks/main.tf` (launch template, `encrypted = true`) | ✅ |
| EBS: everything else (Karpenter node volumes, Prometheus/Grafana/Loki PVCs) | EBS encryption by default, account setting for eu-central-1 | AWS managed `aws/ebs` | `scripts/bootstrap-state.sh` (step 3) | ✅ ⚠️ MED-3: Karpenter's EC2NodeClass relies on the default and does not set `encrypted: true` itself |
| S3 state bucket (`petclinic-terraform-state-{account-id}`) | SSE-S3 (AES256) | AWS managed | `scripts/bootstrap-state.sh` (step 1) | ✅ |
| Secrets Manager (`petclinic/{env}/rds-credentials`, `petclinic/{env}/openai-api-key`) | KMS | AWS managed `aws/secretsmanager` | AWS default, no `kms_key_id` in `terraform/modules/rds/` or `terraform/modules/secrets/` | ✅ |

Check the live settings:

```bash
aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].[StorageEncrypted,KmsKeyId]' --output text
aws ec2 get-ebs-encryption-by-default --region eu-central-1 --query EbsEncryptionByDefault --output text
aws s3api get-bucket-encryption --bucket petclinic-terraform-state-{account-id} --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault' --output text
aws secretsmanager describe-secret --region eu-central-1 --secret-id petclinic/{env}/rds-credentials --query KmsKeyId --output text
```

The last command prints `None` when the secret uses the default `aws/secretsmanager` key.

## Encryption in Transit

| Path | Protocol | Status |
|------|----------|--------|
| Users → ALB | HTTPS 443 with the ACM certificate. HTTP 80 is redirected to 443 (`ssl-redirect` annotation in `k8s/base/ingress/ingress.yaml`). | ✅ ⚠️ LOW-1: no TLS policy annotation, so the controller's default TLS policy is used |
| ALB → api-gateway pod | HTTP 8080 inside the VPC (`target-type: ip`). TLS ends at the ALB. | ⚠️ not encrypted |
| Pod → pod (gateway → domain services, Eureka, config-server, admin-server) | HTTP, no service mesh or mTLS. NetworkPolicies limit which pods may connect ([PETPLAT-67](./technical-spec.md#kubernetes-network-policies), HIGH-5, verify at next bring-up). | ⚠️ not encrypted |
| Pods → RDS (3306) | TLS available, not enforced (spec). Whether the JDBC connections negotiate TLS has not been checked. | ⚠️ MED-5, Checkov skip CKV2_AWS_69 |
| Observability (FluentBit → Loki, Prometheus scrapes, traces → Zipkin, Grafana) | HTTP in the cluster, no auth. ClusterIP only, accessed by `kubectl port-forward`. | ⚠️ MED-7 |
| ESO → Secrets Manager, nodes → ECR, genai-service → OpenAI API, config-server → GitHub | HTTPS | ✅ |
| `kubectl` → EKS API | TLS. The public endpoint accepts only the admin CIDRs. | ✅ MED-2: verify at next bring-up |
| Terraform → state bucket | HTTPS by client default, but the bucket has no `aws:SecureTransport` policy, although the spec says "HTTPS enforced" | ⚠️ MED-1: open |

## IAM Roles

The full inventory, with file and line references, trust policies and justifications, is in [PETPLAT-68: IAM Review](./security-audit.md#petplat-68-iam-review). Summary of the scope of each role:

| Role | Used by | Permission scope |
|------|---------|------------------|
| `petclinic-{env}-eks-cluster-role` | EKS control plane | `AmazonEKSClusterPolicy` (AWS managed) |
| `petclinic-{env}-eks-node-role` | Managed node group and Karpenter nodes (through the instance profile `petclinic-{env}-karpenter-node-profile`) | `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly`. Shared with Karpenter nodes: MED-4, accepted risk |
| `petclinic-{env}-ebs-csi-role` (IRSA) | `kube-system/ebs-csi-controller-sa` | `AmazonEBSCSIDriverPolicy` (AWS managed) |
| `petclinic-{env}-lb-controller-role` (IRSA) | `kube-system/aws-load-balancer-controller` | Upstream AWS Load Balancer Controller policy v3.7.1, unchanged. It contains `Resource "*"` statements (LOW-5, accepted risk) |
| `petclinic-{env}-eso-role` (IRSA) | `external-secrets/external-secrets-sa` | `GetSecretValue`, `DescribeSecret` on `secret:petclinic/{env}/*` only |
| `petclinic-{env}-karpenter-role` (IRSA) | `kube-system/karpenter` | Explicit EC2 actions conditioned on this cluster's tags, `iam:PassRole` on the node role only, SQS on the interruption queue only, `ssm:GetParameter`, `pricing:GetProducts`, `eks:DescribeCluster` |
| `petclinic-github-actions-role` | GitHub Actions (OIDC, application repo, `main` branch only) | `ecr:GetAuthorizationToken`, and push to the 8 dev ECR repositories. No Terraform, S3 or EKS access |
| `petclinic-{env}-argocd-role` | Not created | ArgoCD needs no AWS access (public Git repo) |
| Platform admin IAM user (human) | Operator: Terraform, AWS CLI, `kubectl` | Account admin. Cluster admin through EKS access entries (`cluster_admin_principal_arns`). MFA enabled, long-lived access key: HIGH-3, see [HIGH-3 Details](./security-audit.md#high-3-details) |

Every IRSA trust policy is limited to one ServiceAccount (exact `sub`) and `aud = sts.amazonaws.com` ([IRSA Roles](./technical-spec.md#irsa-roles)).

List the live roles:

```bash
aws iam list-roles --query "Roles[?contains(RoleName,'petclinic')].RoleName" --output text
```

## Kubernetes RBAC

### Cluster access (humans)

| Control | Setting | Source |
|---------|---------|--------|
| Authentication mode | `API_AND_CONFIG_MAP` (spec) | `terraform/modules/eks/main.tf` |
| Cluster creator admin | Off (`bootstrap_cluster_creator_admin_permissions = false`), so there is no hidden, untracked admin | `terraform/modules/eks/main.tf` |
| Admins | EKS access entries with `AmazonEKSClusterAdminPolicy`, cluster scope, for each ARN in `cluster_admin_principal_arns` (set in the gitignored `terraform.tfvars`) | `terraform/modules/eks/main.tf` |
| Read-only or namespace-scoped human roles | None. Everyone with cluster access is cluster admin. | ⚠️ |

```bash
aws eks list-access-entries --region eu-central-1 --cluster-name petclinic-{env} --output text
```

### Workloads (ServiceAccounts)

| ServiceAccount | Kubernetes API permissions |
|----------------|----------------------------|
| The 8 application ServiceAccounts in `petclinic-{env}` (`helm/petclinic-service/templates/serviceaccount.yaml`) | None: no Role or RoleBinding. ⚠️ The token is still mounted (MED-6, open). |
| `monitoring/prometheus` | None, and no token mounted (`automountServiceAccountToken: false`, static targets only) |
| `monitoring/fluent-bit` | ClusterRole `fluent-bit-read`: `get`, `list`, `watch` on pods and namespaces (`k8s/base/observability/fluentbit.yaml`) |
| `kube-system/metrics-server` | Upstream metrics-server roles (`k8s/base/karpenter/metrics-server.yaml`) |
| ESO, AWS Load Balancer Controller, Karpenter | The RBAC that ships with each upstream install. Not reviewed separately. |

Pod Security Admission: `enforce: baseline`, `warn` and `audit: restricted` on `petclinic-dev` and `petclinic-prod` ([Pod Security Admission](./technical-spec.md#pod-security-admission), `k8s/base/namespaces.yaml`). The `monitoring` and `tracing` namespaces have no PSA labels (MED-6, open).

### Argo CD

| Control | Setting | Source |
|---------|---------|--------|
| Controller permissions | `argocd-application-controller` has a ClusterRole with all verbs on all resources (upstream default) | `k8s/argocd/install/install.yaml` |
| AppProjects | `petclinic-dev` and `petclinic-prod` replace the `default` project. Each allows only this platform repo as a source, only its own namespace on the in-cluster API server as a destination, and only `Namespace` as a cluster-scoped resource (HIGH-6, verify at next bring-up). | `k8s/argocd/projects/` |
| Sync | Dev auto-sync. Prod manual sync only ([Sync Policies](./technical-spec.md#sync-policies)). | `k8s/argocd/applications/{env}/` |
| Argo CD RBAC (`argocd-rbac-cm`) | `role:admin` (built in) is bound to the local `admin` account. `role:developer` can `get` all applications and `sync` only `petclinic-dev/*`. No users or groups are bound to `role:developer` yet. `policy.default` is unset, so an unbound user sees nothing. | `k8s/argocd/argocd-rbac-cm.yaml` (apply after `install.yaml`, which ships an empty one) |
| Admin password | Auto-generated in `argocd-initial-admin-secret`. Access only through `kubectl port-forward`. | Spec [ArgoCD Installation](./technical-spec.md#argocd-installation) |

## Audit Logging

| Source | Status | Retention |
|--------|--------|-----------|
| CloudTrail trail | ❌ No trail. HIGH-7, accepted risk (cost, learning account); re-evaluate before any real production use. GuardDuty is not enabled either (same finding). | — |
| CloudTrail event history | ✅ Always on, management events only, per region | 90 days (AWS fixed) |
| EKS control plane logs | ✅ `api`, `audit`, `authenticator` to CloudWatch Logs group `/aws/eks/petclinic-{env}/cluster` (`cluster_log_types` in `terraform/modules/eks/variables.tf`). Other types are skipped for cost (CKV_AWS_37). | ⚠️ The log group is not managed by Terraform, so EKS creates it with the CloudWatch default: never expire. It also stays after the cluster is destroyed. |
| Application and pod logs (FluentBit → Loki) | ✅ | Dev 7 days (`retention_period: 168h` in `k8s/base/observability/loki.yaml`). Prod 30 days per the [spec](./technical-spec.md#loki-log-aggregation), but the repo has only the dev manifest. |
| Trivy reports (CI artifacts) | ✅ | 30 days ([runbook](./runbook.md#ci-trivy-image-scanning)) |
| ALB access logs, VPC flow logs, RDS log exports, Route 53 query logs, state bucket access logs | ❌ Not enabled, for cost: LOW-1, CKV2_AWS_11, CKV_AWS_129, CKV2_AWS_39, MED-1 | — |

Check:

```bash
aws cloudtrail describe-trails --region eu-central-1 --query 'trailList[].Name' --output text
aws eks describe-cluster --region eu-central-1 --name petclinic-{env} --query 'cluster.logging.clusterLogging[?enabled].types' --output text
aws logs describe-log-groups --region eu-central-1 --log-group-name-prefix /aws/eks/petclinic-{env}/cluster --query 'logGroups[].[logGroupName,retentionInDays]' --output text
```

An empty `retentionInDays` (`None`) means the logs never expire.

## Data Classification

Schema: [Database Schema](./technical-spec.md#database-schema). All application data is in the shared `petclinic` database on RDS. Today it holds the application's sample data (`db/mysql/data.sql` in each service of the application repo) plus anything entered through the UI.

| Class | Data | Where stored | How protected |
|-------|------|--------------|---------------|
| PII: customers | `owners`: `first_name`, `last_name`, `address`, `city`, `telephone` | RDS (`petclinic` DB) and its automated backups (7 days). Also sent to the OpenAI API by genai-service (see [GDPR](#gdpr-data-residency)). | RDS encrypted at rest (KMS). `rds-sg` allows 3306 only from the EKS node SG. NetworkPolicies limit which pods reach RDS. DB credentials only in Secrets Manager. TLS to RDS not enforced (MED-5). |
| Personal data: staff | `vets`: `first_name`, `last_name` | RDS. genai-service also sends the vet list to the OpenAI API to build its vector store. | Same as above |
| Personal data when linked to an owner | `pets` (`name`, `birth_date`), `visits` (`visit_date`, free-text `description`) | RDS | Same as above |
| Secrets | RDS master credentials, OpenAI API key | Secrets Manager. Synced by ESO into Kubernetes Secrets. Also in Terraform state (LOW-7). | Secrets Manager KMS. Kubernetes Secrets have EKS envelope encryption (AWS-owned key). The state bucket is private, versioned and encrypted (SSE-S3). No secrets in Git ([Secrets Check](./security-audit.md#secrets-check)). |
| Operational | Application logs, metrics, traces | Loki, Prometheus and Zipkin on encrypted EBS volumes, in the cluster | Encrypted EBS, ClusterIP only, no auth (MED-7). ⚠️ Not checked for PII content (for example IDs or names in request paths or log lines). |

## GDPR: Data Residency

- ✅ Every AWS resource that stores application data, secrets, logs or images is in **eu-central-1 (Frankfurt)**: RDS, EBS, Secrets Manager, ECR, CloudWatch Logs, the state bucket and lock table. The provider region is the `aws_region` variable, default `eu-central-1` (`terraform/environments/{env}/variables.tf`). The state backend region is hard-coded in `backend.tf`.
- Global AWS services hold no application data: IAM, Route 53 (DNS records only), AWS Budgets.
- GitHub (source code, CI) holds no application data.
- ⚠️ **genai-service sends personal data outside the AWS region:** its tools (`PetclinicTools.java`, `AIDataProvider.java` in the application repo) pass owner details (names, addresses, telephone numbers) and the vet list to the OpenAI API. Data residency in eu-central-1 does not cover this path. Before any real customer data is stored, decide whether to disable genai-service or to cover the transfer under GDPR.
- Only data residency is covered here. Other GDPR obligations (records of processing, data subject requests, erasure from backups and logs) have not been assessed.

## Vulnerability Scanning Schedule

| Tool | What it scans | When | Gate | Procedure and results |
|------|---------------|------|------|-----------------------|
| Checkov 3.4.15 | Terraform in `terraform/modules/` and `terraform/environments/` | Manually, before committing Terraform changes (`checkov -d terraform/modules/{module}`, CLAUDE.md workflow commands). Last full scan: 2026-12-14. ⚠️ No CI job and no fixed schedule. | None (manual review) | [How to Run the Scan](./security-audit.md#how-to-run-the-scan), [Results Summary](./security-audit.md#results-summary) |
| Trivy | Each image: OS packages and Java libraries | Every image build in the application repo's CI, before the push to ECR | CRITICAL fails the job and nothing is pushed. HIGH is reported only (artifact). | [PETPLAT-70](./security-audit.md#petplat-70-trivy-image-scanning), [runbook: Review Trivy scan results](./runbook.md#procedure-review-trivy-scan-results) |
| ECR scan-on-push (BASIC) | Each pushed image: OS packages only | Every push. Review after every push and before every prod sync. | None (informational) | [PETPLAT-69](./security-audit.md#petplat-69-ecr-image-scanning), [How to Review Scan Results](./security-audit.md#how-to-review-scan-results) |

Not scanned: Kubernetes manifests, Helm templates and CI workflows ([Not Covered by This Scan](./security-audit.md#not-covered-by-this-scan)).

## Remediation SLAs

| Severity | Fix within |
|----------|-----------|
| Critical | 24 hours |
| High | 72 hours |
| Medium | 1 week |
| Low | Next sprint |

These apply to findings from Checkov, Trivy, ECR scan-on-push and security audits. Severities come from the tool (Trivy, ECR) or from the categories used in [security-audit.md](./security-audit.md#how-to-run-the-scan) (Checkov, audit findings). Every finding and its status is tracked in the [Audit Findings Register](./security-audit.md#audit-findings-register).

⚠️ The 18 High OS CVEs in the `eclipse-temurin:17` base image (ECR scan of 2026-12-09, [Latest Scan Findings](./security-audit.md#latest-scan-findings-dev-2026-12-14)) are older than 72 hours and still open. They are fixed by rebuilding the images on a patched base image.

## Review Cadence

| When | Review | Who |
|------|--------|-----|
| Every Terraform change | Run Checkov on the changed modules before committing ([How to Run the Scan](./security-audit.md#how-to-run-the-scan)) | The engineer making the change |
| Every image push, and before every prod sync | Review the ECR scan findings ([How to Review Scan Results](./security-audit.md#how-to-review-scan-results)) | The engineer who merges the change, or the on-call engineer before a prod sync |
| Every sprint | Run the full Checkov scan. Check every open finding in the [Audit Findings Register](./security-audit.md#audit-findings-register) against the [Remediation SLAs](#remediation-slas). Update this checklist and its Last Updated date. | Team lead |
| Before the first prod apply, and before any real customer data is stored | Re-evaluate every accepted risk in the register (for example HIGH-7, CloudTrail) and the genai-service data transfer ([GDPR](#gdpr-data-residency)) | Team lead |

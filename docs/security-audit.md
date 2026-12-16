# Security Audit

**Last Updated:** 2026-12-16

**Purpose:** Security review of the platform for epic E-13: Checkov scan of the Terraform (PETPLAT-66), IAM review (PETPLAT-68), image scanning (PETPLAT-69, PETPLAT-70), security group audit (PETPLAT-71), and the status of every finding from the full security audit of 2026-12-14.

## Table of Contents

PETPLAT-66: Checkov scan of Terraform
1. [How to Run the Scan](#how-to-run-the-scan)
2. [Results Summary](#results-summary)
3. [Fixed Findings](#fixed-findings)
4. [Justified Findings (New Skips)](#justified-findings-new-skips)
5. [Documented, Not Fixed](#documented-not-fixed)
6. [Earlier Skips](#earlier-skips)
7. [Secrets Check](#secrets-check)
8. [Not Covered by This Scan](#not-covered-by-this-scan)

Other E-13 reviews

9. [PETPLAT-68: IAM Review](#petplat-68-iam-review)
10. [PETPLAT-69: ECR Image Scanning](#petplat-69-ecr-image-scanning)
11. [PETPLAT-70: Trivy Image Scanning](#petplat-70-trivy-image-scanning)
12. [PETPLAT-71: Security Group Audit](#petplat-71-security-group-audit)
13. [Audit Findings Register](#audit-findings-register)

---

## How to Run the Scan

Tool: Checkov 3.4.15. Run from the repo root.

```bash
pip install checkov
python -m checkov.main --version
```

Full scan of modules and environments (same command as the results below):

```bash
python -m checkov.main -d terraform/modules -d terraform/environments --framework terraform --skip-path '\.terraform' --compact
```

Check that the EKS endpoint restriction resolves with real values (`terraform.tfvars` is local and gitignored):

```bash
python -m checkov.main -d terraform/environments/{env} --framework terraform --var-file terraform/environments/{env}/terraform.tfvars -c CKV_AWS_38 --compact
```

Secrets scan:

```bash
python -m checkov.main -d terraform --framework secrets --skip-path '\.terraform' --compact
```

The environments scan follows the module calls, so it reports each module finding a second time. The counts below cover `terraform/modules/` once (80 resources).

Severity uses the categories from `.claude/skills/security-scan/SKILL.md`. Checkov open source does not assign severities.

## Results Summary

| Scan | Passed | Failed | Skipped |
|------|--------|--------|---------|
| Before (2026-12-14) | 261 | 13 | 15 |
| After (2026-12-14) | 261 | 7 | 21 |

The 7 failures left after the changes:

| Check | Severity | Status |
|-------|----------|--------|
| CKV_AWS_38 | Critical | Fixed. It still shows as failed only when no tfvars are given (see [Fixed Findings](#fixed-findings)) |
| CKV2_AWS_5 (×4) | High | Documented, not fixed |
| CKV2_AWS_38 | Medium | Documented, not fixed |
| CKV_AWS_233 | Low | Documented, not fixed |

## Fixed Findings

### CKV_AWS_38: EKS public endpoint not accessible to 0.0.0.0/0 (Critical)

- **Resource:** `terraform/modules/eks/main.tf`, `aws_eks_cluster.main`
- **Problem:** `endpoint_public_access = true` was set without `public_access_cidrs`, so AWS defaulted the endpoint to `0.0.0.0/0`.
- **Fix:**
  - The new module variable `public_access_cidrs` (`terraform/modules/eks/variables.tf`) is required and has no default. Validation rejects an empty list (which AWS treats as `0.0.0.0/0`) and rejects `0.0.0.0/0`.
  - The environments pass it as `eks_public_access_cidrs` (`terraform/environments/{env}/variables.tf` and `main.tf`). The value is the admin IP as a `/32`, set in the gitignored `terraform/environments/{env}/terraform.tfvars`. `terraform.tfvars.example` shows the format.
- **Spec:** The endpoint stays **Public**, as `technical-spec.md#cluster-configuration` requires. Only the allowed source IPs are narrowed.
- **Verify:** The dev scan with `--var-file` (see [How to Run the Scan](#how-to-run-the-scan)) passes. The plain scan cannot resolve a variable that has no default, so there it still shows as failed.
- **Operational note:** When the admin's public IP changes, update `eks_public_access_cidrs` in `terraform.tfvars`, then plan and apply. Until then, `kubectl` from the new IP is refused.
- **Prod:** Prod has no value set yet. Add `eks_public_access_cidrs` to `terraform/environments/prod/terraform.tfvars` before the first prod plan.

## Justified Findings (New Skips)

Each of these is a `#checkov:skip` comment on the resource, with the reason given inline.

| Check | Severity | Resource | Reason |
|-------|----------|----------|--------|
| CKV2_AWS_69 | Critical | `terraform/modules/rds/main.tf`, `aws_db_instance.main` | Spec: RDS encryption in transit is "SSL available (not enforced by default)" (`technical-spec.md#encryption-matrix`). The DB is reachable only from the EKS node SG on 3306, and traffic stays in the VPC. |
| CKV_AWS_260 | Critical | `terraform/modules/vpc/main.tf`, `aws_vpc_security_group_ingress_rule.alb_http_from_internet` | Spec: ALB HTTP 80 from `0.0.0.0/0` is allowed (`technical-spec.md#security-groups`, CLAUDE.md security rule 3). The ALB redirects 80 to 443 (`ssl-redirect` annotation). |
| CKV_AWS_37 | High | `terraform/modules/eks/main.tf`, `aws_eks_cluster.main` | Spec: control-plane logs are `api`, `audit`, `authenticator` (`technical-spec.md#cluster-configuration`). The other types are skipped to save CloudWatch cost. |
| CKV_AWS_129 | High | `terraform/modules/rds/main.tf`, `aws_db_instance.main` | RDS log exports are not in the spec (its parameter group covers only charset and collation). Skipped to save CloudWatch cost. |
| CKV2_AWS_39 | High | `terraform/modules/dns/main.tf`, `aws_route53_zone.main` | Route 53 query logging is not in the spec (`technical-spec.md#route-53`). Skipped to save CloudWatch cost. |
| CKV_AWS_339 | Medium | `terraform/modules/eks/main.tf`, `aws_eks_cluster.main` | False positive. Checkov's version list does not include 1.37. AWS lists 1.37 as `STANDARD_SUPPORT` until 2027-12-01. 1.37 is an approved deviation from the spec's 1.29 (E-3). |

Check the EKS version support status:

```bash
aws eks describe-cluster-versions --region eu-central-1 --cluster-versions 1.37 --query 'clusterVersions[].[clusterVersion,versionStatus,endOfStandardSupportDate]' --output text
```

## Documented, Not Fixed

These are recorded here only. There are no skip comments or code changes for them yet.

### CKV2_AWS_5: Security groups not attached (High)

- **Resources:** `terraform/modules/vpc/main.tf`, security groups `eks_cluster`, `eks_node`, `rds`, `alb`.
- **`eks_cluster`, `eks_node` and `rds`: false positives.** Checkov does not follow references across modules. These SGs are attached in `terraform/modules/eks/main.tf` (cluster `security_group_ids`, node launch template `vpc_security_group_ids`) and in `terraform/modules/rds/main.tf` (`vpc_security_group_ids`).
- **`alb`: real gap.** Nothing attaches this SG. The Ingress (`k8s/base/ingress/ingress.yaml`) has no `alb.ingress.kubernetes.io/security-groups` annotation, so the AWS Load Balancer Controller most likely creates and manages its own ALB security group. That means the Terraform ALB SG and the node rule "8080 from ALB SG" are probably not the controls in front of the live ALB. This has not been confirmed on a running cluster.
- **Follow-up:** Decide whether to attach the Terraform ALB SG through the annotation (which goes beyond the spec's annotation list) or to record that the controller manages it. Check a live dev ALB with:

```bash
aws elbv2 describe-load-balancers --region eu-central-1 --query 'LoadBalancers[?contains(LoadBalancerName, `petclinic`)].[LoadBalancerName,SecurityGroups]' --output text
```

### CKV2_AWS_38: DNSSEC signing off on the hosted zone (Medium)

- **Resource:** `terraform/modules/dns/main.tf`, `aws_route53_zone.main`
- **Status:** Not in the spec. Enabling it needs a KMS key (asymmetric, us-east-1) and a DS record at the registrar. Deferred.

### CKV_AWS_233: ACM certificate without `create_before_destroy` (Low)

- **Resource:** `terraform/modules/dns/main.tf`, `aws_acm_certificate.main`
- **Status:** Not in the spec. Without it, replacing the certificate could briefly leave the ALB without a valid certificate. Deferred.

## Earlier Skips

These skip comments were already in the code before PETPLAT-66. They are listed here for completeness.

| Check | Resource | Reason (from the skip comment) |
|-------|----------|-------------------------------|
| CKV_AWS_136 | `terraform/modules/ecr/` repositories | AES256 (AWS-managed) per spec; no CMK (cost) |
| CKV_AWS_51 | `terraform/modules/ecr/` repositories | Tag mutability is variable-driven: MUTABLE in dev, IMMUTABLE in prod (spec) |
| CKV_AWS_58 | `terraform/modules/eks/` cluster | Default EKS envelope encryption (AWS-owned key); no CMK (cost) |
| CKV_AWS_39 | `terraform/modules/eks/` cluster | Public API endpoint per spec (now limited by CIDR, see CKV_AWS_38) |
| CKV_AWS_149 | `terraform/modules/rds/` and `terraform/modules/secrets/` secrets | AWS-managed `aws/secretsmanager` key per spec; no CMK (cost) |
| CKV2_AWS_57 | `terraform/modules/rds/` and `terraform/modules/secrets/` secrets | No automatic rotation (RDS needs a rotation Lambda; the OpenAI key is rotated by hand) |
| CKV_AWS_157 | `terraform/modules/rds/` instance | Multi-AZ off in both envs for cost (spec) |
| CKV_AWS_118 | `terraform/modules/rds/` instance | No enhanced monitoring; basic CloudWatch metrics are enough |
| CKV_AWS_353 | `terraform/modules/rds/` instance | No Performance Insights on db.t4g.micro |
| CKV_AWS_161 | `terraform/modules/rds/` instance | No IAM DB auth; credentials come from Secrets Manager |
| CKV_AWS_293 | `terraform/modules/rds/` instance | Deletion protection is variable-driven (spec: false) |
| CKV2_AWS_11 | `terraform/modules/vpc/` VPC | No VPC flow logs (cost; not in spec) |
| CKV_AWS_130 | `terraform/modules/vpc/` public subnets | All-public subnet design ([ADR-0001](./technical-spec.md#adr-index)) |

## Secrets Check

No secrets were found in the Terraform code (PETPLAT-66 acceptance criterion).

- The Checkov `secrets` framework on `terraform/` found 0 findings.
- A search of the tracked `.tf` files for hard-coded passwords, tokens, API keys, AWS access key IDs and `sk-` keys found nothing.
- The RDS master password is generated by `random_password` and stored in Secrets Manager. The OpenAI key is a `sensitive = true` variable that is set outside Git.
- `*.tfvars`, `*.tfstate*` and `plan.out` are gitignored, and none of them is tracked.

```bash
git ls-files terraform | grep -E '\.tfvars$|\.tfstate|plan\.out$' || echo "none tracked"
```

## Not Covered by This Scan

- **The state bucket and lock table** are created by `scripts/bootstrap-state.sh`, not Terraform. The bucket has no TLS-only (`aws:SecureTransport`) policy, although the spec says "HTTPS enforced".
- **CloudTrail and GuardDuty** are not in the Terraform code, so Checkov has nothing to flag. Neither is enabled in eu-central-1.
- **Kubernetes manifests, Helm and CI workflows** are outside this Terraform scan. Network policies are covered by PETPLAT-67.

---

## PETPLAT-68: IAM Review

Reviewed 2026-12-14 against the Terraform in `terraform/modules/` and the live account.
The dev EKS stack was not running, so the EKS-related roles exist only in code at the moment. The live account has one petclinic role (`petclinic-github-actions-role`) and no customer-managed petclinic policies.

### IAM Roles and Policies

| Role | Defined in | Trusted by | Permissions | Justification |
|------|------------|------------|-------------|---------------|
| `petclinic-{env}-eks-cluster-role` | `terraform/modules/eks/main.tf:34-58` | `eks.amazonaws.com` | `AmazonEKSClusterPolicy` (AWS managed) | Required by EKS to manage the control plane ENIs and load balancers. |
| `petclinic-{env}-eks-node-role` | `terraform/modules/eks/main.tf:154-184` | `ec2.amazonaws.com` | `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy`, `AmazonEC2ContainerRegistryReadOnly` (AWS managed) | The 3 policies the spec lists for nodes (`technical-spec.md#node-iam-role-policies`): join the cluster, manage pod IPs, pull images. Karpenter nodes reuse this role. |
| `petclinic-{env}-ebs-csi-role` (IRSA) | `terraform/modules/eks/main.tf:363-399` | `kube-system/ebs-csi-controller-sa` | `AmazonEBSCSIDriverPolicy` (AWS managed) | Spec IRSA table. Creates and attaches EBS volumes for the Prometheus, Grafana and Loki PVCs. |
| `petclinic-{env}-lb-controller-role` (IRSA) | `terraform/modules/eks/main.tf:409-455`, `terraform/modules/eks/lb-controller-iam-policy.json` | `kube-system/aws-load-balancer-controller` | Upstream AWS Load Balancer Controller policy v3.7.1, unchanged | Spec IRSA table. Creates the ALB, target groups and their security groups for the Ingress. |
| `petclinic-{env}-eso-role` (IRSA) | `terraform/modules/eks/main.tf:468-528` | `external-secrets/external-secrets-sa` | `secretsmanager:GetSecretValue`, `secretsmanager:DescribeSecret` on `secret:petclinic/{env}/*` | Reads only its own environment's secrets. This is narrower than the spec's `petclinic/*` (approved deviation, E-7): dev and prod share one account. |
| `petclinic-{env}-karpenter-role` (IRSA) | `terraform/modules/karpenter/main.tf:53-356` | `kube-system/karpenter` | Explicit EC2, `iam:PassRole`, `iam:ListInstanceProfiles`, `ssm:GetParameter`, `pricing:GetProducts`, SQS, `eks:DescribeCluster` | Launches and terminates its own nodes. EC2 actions are tag-conditioned to this cluster, PassRole is limited to the node role and EC2, and SQS to the interruption queue. Explicit actions replace the spec's `ec2:*` and `sqs:*` (approved deviation, 2026-12-13). |
| Instance profile `petclinic-{env}-karpenter-node-profile` | `terraform/modules/karpenter/main.tf:363-370` | — | Wraps the node role | Lets Karpenter launch nodes with the existing node role. No new permissions. |
| SQS queue policy (interruption queue) | `terraform/modules/karpenter/main.tf:390-413` | `events.amazonaws.com` | `sqs:SendMessage` on the queue | Only this module's EventBridge rules (`aws:SourceArn`) may send. |
| `petclinic-github-actions-role` | `terraform/modules/github-oidc/main.tf:33-99` | GitHub OIDC: application repo, `main` branch only (exact `sub` and `aud`) | `ecr:GetAuthorizationToken` (`*`); push actions on the 8 dev ECR repositories | CI login and image push only. No S3, DynamoDB or EKS access, because CI never runs Terraform or deploys. |
| `petclinic-{env}-argocd-role` | Not created | — | — | Optional in the spec IRSA table. ArgoCD reads a public Git repo and needs no AWS access. |

### Acceptance Criteria

| AC | Status | Evidence |
|----|--------|----------|
| No wildcard (`*`) actions in any policy | ✅ | No `*` in any action in the repo's policies (`terraform/modules/eks/main.tf`, `terraform/modules/karpenter/main.tf`, `terraform/modules/github-oidc/main.tf`) or in `lb-controller-iam-policy.json`. The 5 attached AWS managed policies were checked live (`aws iam get-policy-version`): no wildcard actions. |
| No wildcard (`*`) resources where avoidable | ✅ | `Resource "*"` appears only where AWS has no resource-level permissions: `ecr:GetAuthorizationToken` (`terraform/modules/github-oidc/main.tf:73-78`), Karpenter's `ec2:Describe*` actions (`terraform/modules/karpenter/main.tf`, `AllowRegionalReadActions`, also limited by `aws:RequestedRegion`) and `pricing:GetProducts` (`AllowPricingReadActions`). The upstream LB controller policy has 10 `Resource "*"` statements, accepted as the vendor policy: the resources it creates have no ARN yet, and 4 of those statements are tag-conditioned. |
| EKS node role has only required managed policies | ✅ | Exactly the 3 policies in the spec (`terraform/modules/eks/main.tf:175-184`). |
| IRSA roles scoped to specific Secrets Manager secrets/resources | ✅ | Every IRSA trust policy has an exact `sub` (one ServiceAccount) and `aud` condition. ESO is limited to `secret:petclinic/{env}/*` (`terraform/modules/eks/main.tf:492-504`), and Karpenter to its own cluster's tags, the node role and its queue. |
| No bastion host IAM role | ✅ | No bastion in Terraform (`grep -rni bastion terraform` finds only a comment), and none in the live account (`aws iam list-roles`). |
| All policies documented with justification | ✅ | Table above. |

Commands used:

```bash
aws iam list-roles --query "Roles[?contains(RoleName,'petclinic') || contains(RoleName,'bastion')].RoleName" --output text
aws iam get-policy-version --policy-arn arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy --version-id "$(aws iam get-policy --policy-arn arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy --query Policy.DefaultVersionId --output text)" --query PolicyVersion.Document
```

---

## PETPLAT-69: ECR Image Scanning

### Scan-on-Push

| Check | Status | Evidence |
|-------|--------|----------|
| Terraform | ✅ | `image_scanning_configuration { scan_on_push = true }` for every repository (`terraform/modules/ecr/main.tf:67-69`). |
| Live, dev (8 repositories) | ✅ | `aws ecr describe-repositories` shows `scanOnPush: true` for all 8 `petclinic-dev/*` repositories. Registry scanning type is `BASIC`. |
| Live, prod | — | Prod is not applied, so its repositories don't exist yet. They come from the same module, so the setting is identical. |

```bash
aws ecr describe-repositories --region eu-central-1 --query 'repositories[].[repositoryName,imageScanningConfiguration.scanOnPush]' --output text
```

### Latest Scan Findings (dev, 2026-12-14)

The images are multi-arch indexes pushed by `docker buildx`. ECR scans the `linux/arm64` image inside the index, not the index itself, so `describe-image-scan-findings` needs that image's digest (see [How to Review Scan Results](#how-to-review-scan-results)).

| Service | Tag | Scanned | Critical | High | Medium | Low | Undefined |
|---------|-----|---------|----------|------|--------|-----|-----------|
| config-server | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |
| discovery-server | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |
| api-gateway | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |
| customers-service | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |
| visits-service | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |
| vets-service | `9542494` | 2026-12-10 | 0 | 47 | 15 | 8 | 1 |
| genai-service | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |
| admin-server | `cb1122d` | 2026-12-09 | 0 | 47 | 13 | 8 | 1 |

**Critical:** none.

**High:** the same 18 CVEs in all 8 images (counted 47 times, because one CVE is reported once per affected package). They are all OS packages from the `eclipse-temurin:17` base image:

| Packages | CVEs |
|----------|------|
| `openssl`, `libssl3t64`, `openssl-provider-legacy` | 9 |
| `perl` | 5 |
| `util-linux`, `libmount1`, `libblkid1`, `libsmartcols1`, `libuuid1` | 2 |
| `glibc`, `libc6`, `libc-bin` | 1 |
| `expat`, `libexpat1` | 1 |

**Assessment:** the AC requires only Critical CVEs to be addressed, and there are none. The High findings come from the base image's OS layer, not the application. The Dockerfiles use the moving tag `eclipse-temurin:17`, so the next CI rebuild picks up patched OS packages. Check the counts again after the next build. ECR basic scanning covers OS packages only. Java libraries are covered by Trivy (PETPLAT-70).

### How to Review Scan Results

**When:** After every image push (CI), and before syncing a new tag to prod.
**Who:** The engineer who merges the change, or the on-call engineer before a prod sync.

1. Find the newest image index and its `linux/arm64` image digest:
   ```bash
   aws ecr describe-images --region eu-central-1 --repository-name petclinic-{env}/{service} --query 'sort_by(imageDetails,&imagePushedAt)[-1].[imageTags[0],imageDigest]' --output text
   aws ecr batch-get-image --region eu-central-1 --repository-name petclinic-{env}/{service} --image-ids imageTag={tag} --accepted-media-types application/vnd.oci.image.index.v1+json --query 'images[0].imageManifest' --output text
   ```
   In the manifest, take the `digest` of the entry whose `platform.architecture` is `arm64`.
2. Read the severity counts:
   ```bash
   aws ecr describe-image-scan-findings --region eu-central-1 --repository-name petclinic-{env}/{service} --image-id imageDigest={arm64-digest} --query 'imageScanFindings.findingSeverityCounts' --output json
   ```
3. List the Critical findings, if there are any:
   ```bash
   aws ecr describe-image-scan-findings --region eu-central-1 --repository-name petclinic-{env}/{service} --image-id imageDigest={arm64-digest} --query "imageScanFindings.findings[?severity=='CRITICAL'].[name,uri]" --output text
   ```
4. Decide:
   - **Critical:** do not sync the tag to prod. Fix it by upgrading the dependency or rebuilding on a patched base image, or record an exception in the application repo's `.trivyignore` with the reason, a re-evaluation date and the Jira ticket.
   - **High:** check that the CI Trivy HIGH report (workflow artifact) shows the same findings. Rebuild when the base image has fixes. Record recurring Highs in this document.
5. Compare with the Trivy results for the same commit (see [PETPLAT-70](#petplat-70-trivy-image-scanning)).

The same results are in the AWS Console under ECR → Repositories → `petclinic-{env}/{service}` → the image → Vulnerabilities.

### Acceptance Criteria

| AC | Status |
|----|--------|
| ECR scan-on-push enabled on all repositories | ✅ (Terraform and live dev) |
| Trivy scan integrated into CI for pre-push scanning | ✅ (PETPLAT-105, see [PETPLAT-70](#petplat-70-trivy-image-scanning)) |
| After pushing images, review ECR scan findings | ✅ (table above) |
| Critical CVEs addressed | ✅ (0 Critical in ECR; the Java Critical CVEs were fixed in the application, see PETPLAT-70) |
| Scan results review process documented | ✅ ([How to Review Scan Results](#how-to-review-scan-results)) |

---

## PETPLAT-70: Trivy Image Scanning

### Trivy in CI (PETPLAT-105)

Trivy runs in the application repository's CI. That repository is read-only for this platform; these notes are from reading its workflows.

- `.github/workflows/build-push.yml` builds a matrix of the changed services. All 8 services use the same reusable workflow.
- `.github/workflows/ecr-build-push.yml` builds the `linux/arm64` image, loads it into the runner's Docker daemon and scans it **before** the push:
  - **CRITICAL gate:** `aquasecurity/trivy-action@0.35.0`, `severity: CRITICAL`, `exit-code: "1"`. A Critical finding fails the job and nothing is pushed.
  - **HIGH report:** `severity: HIGH`, `exit-code: "0"`. Warning only; the JSON report is saved as a workflow artifact.
  - **Allowlist:** `.trivyignore`. It currently lists no accepted CVEs.

### Critical CVE Fix (Epic 10, PETPLAT-49)

- **Problem:** The Trivy CRITICAL gate found 14 Critical CVEs in Spring Boot and Spring Cloud dependencies.
- **Temporary allowlist:** commit `2cf736e` in the application repo added them to `.trivyignore`.
- **Fix:** commit `cb1122d` in the application repo upgraded Spring Boot 4.0.1 → 4.0.9 and Spring Cloud 2025.1.0 → 2025.1.4 in the root `pom.xml` (dependency versions only, no code changes) and emptied the allowlist again. This was an exception to the "application repo is read-only" rule, approved by the lead mentor.

All 8 images were then rebuilt at `cb1122d`. vets-service was rebuilt once more at `9542494` (GitOps loop test, PETPLAT-116).

### Trivy Results

| Check | Result |
|-------|--------|
| Images scanned | All 8 (`cb1122d`). The CI matrix rebuilt every service, because all 8 changed in that commit. |
| CRITICAL | 0 not allowlisted. The gate passed with an empty `.trivyignore`, and images are only pushed after the gate. |
| HIGH | Reported as warnings, in the per-service `trivy-high-{service}.json` workflow artifacts. |

The CI run logs were not re-read for this review (the GitHub CLI was not logged in). The evidence that the gate passed: images exist in ECR, pushes happen only after the gate, and `.trivyignore` is empty.

### Trivy vs ECR Scan-on-Push

| | Trivy (CI, before push) | ECR basic scan (after push) |
|---|---|---|
| What it scans | OS packages **and** application libraries (Java JARs) | OS packages only |
| Critical | 14 Java Critical CVEs before `cb1122d`, 0 after | 0 |
| High | Warning only (artifact) | 18 OS CVEs in all 8 images (openssl, perl, util-linux, glibc, expat) |
| Effect | Blocks the push on Critical | Informational, no gate |

**Conclusion:** The two tools agree that there are no Critical findings in the current images. Trivy is the stronger control: it is the only one that sees the Java dependencies, where the 14 Critical CVEs were, and it blocks the push. ECR adds a second look at the OS layer after the push, using its own vulnerability data.

### Acceptance Criteria

| AC | Status |
|----|--------|
| Trivy scan run on all 8 images | ✅ (CI, all 8 at `cb1122d`) |
| Critical findings documented | ✅ (14 Java CVEs, fixed by the upgrade) |
| Pipeline step added for Trivy scan | ✅ (CRITICAL gate + HIGH report in `ecr-build-push.yml`) |
| Results compared with ECR scan-on-push findings | ✅ (table above) |

---

## PETPLAT-71: Security Group Audit

Checked 2026-12-14 against `terraform/modules/vpc/main.tf` and the live security groups in eu-central-1 (`aws ec2 describe-security-groups`). Live state: dev VPC applied, the EKS cluster and ALB not running, prod not applied.

```bash
aws ec2 describe-security-groups --region eu-central-1 --filters Name=tag:Project,Values=petclinic --query 'SecurityGroups[].[GroupName,GroupId]' --output text
```

### Live Security Groups (dev)

| Security group | Ingress | Egress |
|----------------|---------|--------|
| `petclinic-dev-eks-cluster-sg-*` | TCP 443 from node SG | All to `0.0.0.0/0` |
| `petclinic-dev-eks-node-sg-*` | All from the cluster SG and from itself, TCP 10250 from the cluster SG, TCP 30000-32767 and 8080 from the ALB SG | All to `0.0.0.0/0` |
| `petclinic-dev-rds-sg-*` | TCP 3306 from node SG | None |
| `petclinic-dev-alb-sg-*` | TCP 80 and 443 from `0.0.0.0/0` | TCP 30000-32767 and 8080 to node SG |
| `default` (dev VPC) | None | None (deny-all, `terraform/modules/vpc/main.tf:42`) |

The live rules match the Terraform. The account also has the AWS default VPC, whose `default` SG allows traffic only from itself. That VPC is not part of this platform and runs nothing.

### Acceptance Criteria

| AC | Status | Evidence |
|----|--------|----------|
| No security group allows `0.0.0.0/0` on SSH (22) | ✅ | No live SG (6 in the region) has a rule from `0.0.0.0/0` that covers port 22. Terraform has no port 22 rule. |
| RDS SG only allows 3306 from EKS nodes | ✅ | One rule: TCP 3306 from the node SG (`terraform/modules/vpc/main.tf:264-270`, live). |
| ALB SG only allows 80/443 from internet | ✅ with a finding | Ingress is only TCP 80 and 443 (`terraform/modules/vpc/main.tf:277-296`, live). **But this SG is not attached to the ALB:** see the finding below. |
| EKS node SG only allows required ports | ✅ | Matches the spec's node SG table (`technical-spec.md#eks-node-security-group`): cluster SG, self, 10250, NodePorts from ALB. The extra rule, 8080 from the ALB SG (`terraform/modules/vpc/main.tf:240-246`), is the ingress side of the spec's ALB "health checks to nodes (8080)" egress rule. |
| No bastion SG | ✅ | None in Terraform or live. |
| Audit findings documented | ✅ | This section. |

### Finding: Terraform ALB SG Is Not Used (CKV2_AWS_5)

- **What:** Nothing attaches `aws_security_group.alb`. The Ingress (`k8s/base/ingress/ingress.yaml`) has no `alb.ingress.kubernetes.io/security-groups` annotation, so the AWS Load Balancer Controller creates and manages its own frontend SG for the ALB. That SG also allows 80/443 from the internet.
- **Impact:** The ALB is not exposed beyond 80/443. But the Terraform rules that refer to the ALB SG (node ingress 8080 and 30000-32767) match no traffic. The real path is: ALB → pod IP (`target-type: ip`) on 8080, allowed by rules the controller adds to the node SG. Since PETPLAT-67, it is also filtered by the `allow-api-gateway` NetworkPolicy.
- **Status:** Documented, not fixed (decision in PETPLAT-66). Verify at next bring-up:
  ```bash
  aws elbv2 describe-load-balancers --region eu-central-1 --query 'LoadBalancers[?contains(LoadBalancerName, `petclinic`)].[LoadBalancerName,SecurityGroups]' --output text
  aws ec2 describe-security-groups --region eu-central-1 --filters Name=tag-key,Values=elbv2.k8s.aws/cluster --query 'SecurityGroups[].[GroupName,IpPermissions]' --output json
  ```
- **Options:** Attach the Terraform SG with the annotation (beyond the spec's annotation list, needs approval), or remove the unused SG and its rules from the spec and the Terraform.

---

## Audit Findings Register

Status of every finding from the full security audit of 2026-12-14 (security-auditor agent: 7 High, 9 Medium, 9 Low). Commits are in this repository unless noted.

**Status values:**
- **Fixed:** changed, with a commit.
- **Accepted risk:** a known, deliberate trade-off. The reason is given.
- **Verify at next bring-up:** fixed or decided in code, but not yet seen working on a running cluster.
- **Open:** no decision yet.

### High

| ID | Finding | Status | Detail |
|----|---------|--------|--------|
| HIGH-1 | Update-tags workflow injected the unvalidated dispatch payload into `yq` | Fixed (`e57fc1b`) | SHA checked against `^[0-9a-f]{7}$`, services against the 8 names, `strenv(SHA)` in `yq`. The follow-ups are in MED-9. |
| HIGH-2 | Actuator endpoints public through the ALB | Fixed (`4001029`), verify at next bring-up | `MANAGEMENT_ENDPOINTS_WEB_EXPOSURE_INCLUDE=health,info,prometheus` for api-gateway and the 4 domain services. Verify that `curl https://petclinic-dev.{domain}/actuator/env` and `/api/customer/actuator/env` return 404. |
| HIGH-3 | No MFA on root and on the admin IAM user; long-lived access key | Fixed (IAM user MFA), partly accepted risk, root still to verify | See [HIGH-3 Details](#high-3-details). |
| HIGH-4 | Plaintext secrets in local `errored.tfstate` and `plan.out` files | Fixed (files deleted by the account owner on 2026-12-14; local only, no commit) | The files were never committed. Rotating the RDS master password (it was in plaintext in the deleted file) is an **accepted risk**: the file was local only, never committed, and is deleted, and the RDS instance is currently destroyed. A recreated instance gets a new generated password. |
| HIGH-5 | No NetworkPolicies | Fixed (`e515935`, PETPLAT-67), verify at next bring-up | Apply with `kubectl apply -k k8s/base/network-policies/{env}`. Check probes, the ALB, Prometheus targets and Zipkin (runbook). |
| HIGH-6 | All ArgoCD Applications in the `default` AppProject | Fixed (`b0b2fcb`), verify at next bring-up | `petclinic-dev` and `petclinic-prod` AppProjects. Apply them before the Applications. |
| HIGH-7 | No CloudTrail trail and no GuardDuty | Accepted risk | Cost: a learning account. CloudTrail's 90-day event history (always on, free) is the fallback. Re-evaluate before any real production use. |

#### HIGH-3 Details

Checked read-only on 2026-12-14 from the platform admin IAM user:

| Item | Live state | Status |
|------|-----------|--------|
| Admin IAM user, MFA | One virtual MFA device, enabled 2026-12-14 by the account owner | Fixed |
| Admin IAM user, console access | Has a console password (login profile), so it is **not** CLI-only. Console sign-in is now protected by the MFA device above. | Fixed (MFA) |
| Admin IAM user, access key | One active long-lived access key (created 2026-11-18), used for the CLI and Terraform | Accepted risk: learning account with a single operator. Moving to IAM Identity Center or short-lived role sessions is the long-term fix. |
| Member account root user | The account is a member of an AWS Organization (all features). `AccountMFAEnabled` is `0` and there are no root access keys. Whether the organization manages (removes) the member root credentials can only be checked from the management account. | Verify from the management account |

```bash
aws iam get-account-summary --query 'SummaryMap.[AccountMFAEnabled,AccountAccessKeysPresent]' --output text
aws iam get-login-profile --user-name {iam-user}
aws iam list-mfa-devices --user-name {iam-user} --query 'MFADevices[].EnableDate' --output text
aws iam list-access-keys --user-name {iam-user} --query 'AccessKeyMetadata[].[Status,CreateDate]' --output text
aws organizations describe-organization --query 'Organization.FeatureSet' --output text
```

From the management account, check that centralized root access management is on for member accounts:

```bash
aws iam list-organizations-features
```

### Medium

| ID | Finding | Status | Detail |
|----|---------|--------|--------|
| MED-1 | State bucket has no TLS-only (`aws:SecureTransport`) policy and no access logging | Open (planned follow-up) | Gap against the spec: its encryption matrix says "HTTPS enforced" for the state bucket. The bucket is created by `scripts/bootstrap-state.sh`, not Terraform. |
| MED-2 | EKS public endpoint open to `0.0.0.0/0` | Fixed (`4fc9f47`, PETPLAT-66), verify at next bring-up | `public_access_cidrs` from `eks_public_access_cidrs`. Only takes effect after the next dev apply. Prod needs a value in its `terraform.tfvars`. |
| MED-3 | Karpenter EC2NodeClass does not set `encrypted: true` or `metadataOptions` | Accepted risk | EBS encryption by default is on in eu-central-1 (checked live), and Karpenter's defaults are IMDSv2 required with hop limit 1. Both depend on defaults, not explicit settings. |
| MED-4 | Karpenter nodes share the managed node group's IAM role | Accepted risk | By design (the instance profile wraps the existing node role). PassRole is limited to that role and to EC2, and the role has only the 3 spec node policies. |
| MED-5 | RDS: TLS not required, no log exports, prod deletion protection off, no CMK or rotation for secrets | Accepted risk | All of these follow the spec or were justified in PETPLAT-66: CKV2_AWS_69 (spec: "SSL available, not enforced"), CKV_AWS_129 (cost), CKV_AWS_293 (spec: `false`), CKV_AWS_149 and CKV2_AWS_57. |
| MED-6 | Pod hardening: `readOnlyRootFilesystem: false`, PSA `baseline`, ServiceAccount token automount, no PSA labels on `monitoring`/`tracing`, Fluent Bit runs as root | Accepted risk (spec values), partly open | `readOnlyRootFilesystem: false` and PSA enforce `baseline` are the spec's values (`technical-spec.md#securitycontext-all-deployments`, `#pod-security-admission`). Fluent Bit as root is an approved E-11 deviation. Token automount and the observability PSA labels: open, no ticket yet (out of PETPLAT-101 scope). |
| MED-7 | Observability stack has no auth or TLS; Grafana and Slack webhook Secrets created by hand | Accepted risk | All ClusterIP only, with access by `kubectl port-forward`. The hand-created Secrets are documented E-11 exceptions. NetworkPolicies cover only the petclinic namespaces. |
| MED-8 | Claude Code safety hooks can be bypassed (warn hook exits 1, regex gaps, PowerShell not covered, secret-commit gaps) | Open (out of E-13 scope) | Developer tooling, not platform infrastructure. Not in any E-13 acceptance criterion. |
| MED-9 | `actions/checkout` pinned by tag; checkout token persists in `.git/config`; image tags not digest-pinned; chart default tag `latest` | Partly accepted, partly open (out of E-13 scope) | The `latest` chart default was approved in E-16: every service values file overrides it with a commit SHA. Pinning `checkout` by SHA and `persist-credentials: false` are open, and not in any E-13 acceptance criterion. |
| MED-10 | Domain-service actuator `prometheus` and `info` public through the gateway routes (`/api/*/actuator/prometheus`) | Open, verify at next bring-up | Found 2026-12-16 while writing the PETPLAT-86 smoke test (not part of the 2026-12-14 audit). The gateway routes `/api/{customer,visit,vet,genai}/**` with `StripPrefix=2` (spring-petclinic-api-gateway `application.yml`), so `https://petclinic-{env}.{domain}/api/customer/actuator/prometheus` reaches customers-service's `/actuator/prometheus` through the public ALB. HIGH-2 limited the exposure to `health,info,prometheus` but did not close this path. Seen in code only, not yet on a running cluster. Verify: `curl -s -o /dev/null -w '%{http_code}\n' https://petclinic-dev.{domain}/api/{customer,visit,vet,genai}/actuator/prometheus` (200 = exposed). Not fixed, no decision yet. A fix must keep Prometheus scraping working (it scrapes the pods directly) and must account for `scripts/smoke-test.sh` check 4, which calls `/api/{prefix}/actuator/health` through the gateway. |

### Low

| ID | Finding | Status | Detail |
|----|---------|--------|--------|
| LOW-1 | ALB: no TLS policy annotation, no WAF, no access logs | Accepted risk | Cost, and not in the spec's annotation list. Uses the controller's default TLS policy. |
| LOW-2 | Node SG allows all protocols from itself and from the cluster SG | Accepted risk | Spec node SG table, standard EKS pattern. Pod traffic is now limited by NetworkPolicies. |
| LOW-3 | Dev ECR tags mutable, `force_delete = true` | Accepted risk | Spec: mutable in dev, immutable in prod. Prod has `force_delete = false`. |
| LOW-4 | GitHub OIDC trust policy | No action | Already correct: exact `sub` and `aud`, `main` branch only, ECR push to dev repositories only. |
| LOW-5 | IRSA roles; LB controller policy uses `Resource "*"` | Accepted risk | IRSA trust is exact. The LB controller policy is the unchanged vendor policy (see [PETPLAT-68](#petplat-68-iam-review)). |
| LOW-6 | Budget is account-wide, with e-mail alerts only | Accepted risk | Enough for a learning account. |
| LOW-7 | OpenAI key in Terraform state (via `secret_string`) | Accepted risk | State is in an encrypted, versioned, private S3 bucket. The key is a `sensitive` variable, never in Git. |
| LOW-8 | `.claude/settings.local.json` committed; allows `git add *` without a prompt | Open (out of E-13 scope) | Developer tooling. Not in any E-13 acceptance criterion. |
| LOW-9 | Scripts in `scripts/` | No action | No findings: `set -euo pipefail`, quoted variables, `mktemp` with cleanup. |

### Open Items

- **State bucket TLS-only policy** (MED-1): a gap against the spec, planned follow-up.
- **Member account root** (HIGH-3): confirm from the management account that the root credentials are centrally managed (`aws iam list-organizations-features`).
- **ServiceAccount token automount and observability PSA labels** (MED-6): open, no ticket yet (out of PETPLAT-101 scope).
- **Out of E-13 scope** (not in any acceptance criterion): pin `actions/checkout` by SHA and set `persist-credentials: false` (MED-9); safety hooks (MED-8); `settings.local.json` (LOW-8).
- **Actuator through the gateway routes** (MED-10): no decision yet on a fix.
- **At the next dev bring-up:** apply the Terraform (EKS CIDRs), the AppProjects and the NetworkPolicies, then verify HIGH-2, HIGH-5, HIGH-6, MED-2, MED-10 and the ALB SG finding ([PETPLAT-71](#petplat-71-security-group-audit)).

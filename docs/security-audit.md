# Security Audit: Checkov Scan of Terraform

**Last Updated:** 2026-12-14

**Purpose:** Checkov results for all Terraform code (PETPLAT-66). For each finding, this records whether it was fixed, justified with a `#checkov:skip` comment, or documented for later. It also explains how to re-run the scan.

## Table of Contents

1. [How to Run the Scan](#how-to-run-the-scan)
2. [Results Summary](#results-summary)
3. [Fixed Findings](#fixed-findings)
4. [Justified Findings (New Skips)](#justified-findings-new-skips)
5. [Documented, Not Fixed](#documented-not-fixed)
6. [Earlier Skips](#earlier-skips)
7. [Secrets Check](#secrets-check)
8. [Not Covered by This Scan](#not-covered-by-this-scan)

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

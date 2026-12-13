# Cost Breakdown — Petclinic Platform

**Last Updated:** 2026-12-13

**Purpose:** Estimated monthly AWS cost of the full stack per environment, and how to keep it low (PETPLAT-76).

> **All figures are estimates**, taken from [technical-spec.md — Scaling and Cost](technical-spec.md#scaling-and-cost). They assume the AWS free tier and the Graviton free trial apply (see [Assumptions](#assumptions)). Check real spend in AWS Billing → Cost Explorer.

## Table of Contents

- [Monthly cost per environment (estimate)](#monthly-cost-per-environment-estimate)
- [Dev vs prod](#dev-vs-prod)
- [Assumptions](#assumptions)
- [Cost optimization recommendations](#cost-optimization-recommendations)
- [Budget alerts](#budget-alerts)

---

## Monthly cost per environment (estimate)

| Resource | Dev (~, estimate) | Prod (~, estimate) | Free tier / note |
|----------|------------------:|-------------------:|------------------|
| EKS control plane | $73 | $73 | None — unavoidable ($0.10/hr) |
| EC2 nodes (2x t4g.small, ARM) | $0 | $0 | Graviton free trial (750 hrs/mo until Dec 2026) |
| RDS MySQL (db.t4g.micro, single-AZ) | $0 | $0 | RDS free tier (750 hrs/mo, 12 months) |
| ALB | $0 | $0 | Free tier (750 hrs/mo, 12 months) |
| S3 + DynamoDB (Terraform state) | $1 | $1 | Mostly free tier |
| ECR storage | ~$1 | ~$1 | 500 MB free, then $0.10/GB/month |
| EBS (PVs — Prometheus, Grafana, Loki) | $2 | $2 | 30 GB gp2 free (12 months) |
| Route 53 | $1 | $1 | $0.50/zone + queries |
| Secrets Manager | $1 | $1 | $0.40/secret/month (~3 secrets) |
| Data transfer | $1 | $1 | 100 GB/mo free |
| NAT Gateway | $0 | $0 | **None, intentional** — all-public subnets, security groups are the perimeter ([ADR-0001](technical-spec.md#adr-index)). Saves ~$35–65/mo |
| **Total** | **~$80/mo** | **~$80/mo** | EKS control plane is the main cost |

The EKS control plane is charged per hour while the cluster exists, so the ~$73 only applies if it runs all month. At $0.10/hr, running EKS for 10 hours/week is ~$17/month (estimate).

Karpenter's own AWS resources (SQS interruption queue, EventBridge rules) and AWS Budgets cost close to $0 at this volume.

## Dev vs prod

| | Dev | Prod |
|---|---|---|
| Estimated monthly cost | ~$80 | ~$80 |
| EKS nodes | 2x t4g.small | 2x t4g.small |
| RDS | db.t4g.micro, single-AZ | db.t4g.micro, single-AZ |
| Replicas | 1 per service | 2+ per service, HPA |
| Deploy mode | ArgoCD auto-sync | ArgoCD manual sync |
| Monthly budget | $100 | $100 |

Both environments have the same estimate because they use the same instance sizes. Prod runs more pods (2+ replicas and HPA), so it is more likely to need extra nodes. Extra nodes are launched by Karpenter and cost the on-demand (or spot) t4g price once they go beyond the free trial hours.

## Assumptions

- **Free tier hours are per account, not per environment.** The 750 hrs/mo of the Graviton trial, RDS and ALB free tiers are shared across everything in the account. One resource running all month uses ~730 hrs. Running dev and prod at the same time (4 nodes, 2 RDS instances, 2 ALBs), or adding Karpenter nodes, goes beyond the free hours, and the extra hours are billed.
- **The Graviton free trial ends in December 2026.** After that, t4g nodes are billed at the normal on-demand price.
- RDS, ALB and EBS free tiers last 12 months from account creation.
- Prices are for eu-central-1.

## Cost optimization recommendations

1. **Run `terraform destroy` after each session** (with approval — hooks block it otherwise). The EKS control plane is ~$0.10/hr whether or not anything runs on it, so destroying the cluster between sessions is the biggest saving. Target: the entire course under $50 of AWS spend.
2. **Karpenter consolidation** (`k8s/base/karpenter/nodepool.yaml`): `consolidationPolicy: WhenEmptyOrUnderutilized` with `consolidateAfter: 30s` removes empty nodes and moves pods onto fewer nodes, so no idle node keeps running. The NodePool `limits` (cpu 8, memory 16Gi) cap how much Karpenter can launch.
3. **Spot after the Graviton free trial** (`k8s/base/karpenter/nodepool-spot-dev.yaml`, dev): while the trial is active, spot saves nothing. After it ends, apply the spot NodePool (capacity `spot` + `on-demand`, weight 10) for ~60–70% savings on compute (estimate). Spot interruptions are handled through the SQS interruption queue.
4. **No NAT Gateway** (ADR-0001): keep the all-public subnet design for this learning project; a NAT Gateway would add ~$35–65/mo.
5. **Stay on the free-tier sizes**: t4g.small nodes, db.t4g.micro single-AZ RDS. Avoid running dev and prod at the same time unless needed (shared free hours, see [Assumptions](#assumptions)).
6. **Keep ECR small**: lifecycle policies keep a limited number of images per repository (ECR storage beyond 500 MB is billed).

## Budget alerts

Terraform creates one AWS Budget per environment (PETPLAT-75, `aws_budgets_budget.monthly` in `terraform/environments/{env}/main.tf`):

| Environment | Budget name | Monthly limit | Alerts (actual spend) |
|-------------|-------------|--------------:|-----------------------|
| Dev | `petclinic-dev-monthly-budget` | $100 | 50%, 80%, 100% |
| Prod | `petclinic-prod-monthly-budget` | $100 | 50%, 80%, 100% |

Alerts go by e-mail to `budget_alert_email` (set in the gitignored `terraform.tfvars`). The budgets have no cost filter, so each one tracks the **whole account's** spend.

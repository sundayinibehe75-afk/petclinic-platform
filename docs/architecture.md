# Architecture — Petclinic Platform

**Last Updated:** 2026-12-18

**Purpose:** How the Spring Petclinic microservices platform is built on AWS: the infrastructure, the service topology, the network, the main technology decisions and the differences between dev and prod (PETPLAT-77).

## Table of Contents

1. [Infrastructure](#1-infrastructure)
2. [Service topology](#2-service-topology)
3. [Network](#3-network)
4. [Technology decisions and rationale](#4-technology-decisions-and-rationale)
5. [Environment differences (dev vs prod)](#5-environment-differences-dev-vs-prod)

The diagram sources are draw.io files in `docs/diagrams/` (`*.drawio`); the images below are PNG exports of them. Edit the `.drawio` file and export it again when the architecture changes.

---

## 1. Infrastructure

![Infrastructure diagram: in region eu-central-1, users reach an Application Load Balancer (DNS in Route 53, TLS from ACM) inside the VPC. The ALB forwards to the api-gateway pods in the EKS cluster petclinic-{env}, which has a managed node group of 2 t4g.small Graviton nodes plus Karpenter nodes, and runs the petclinic-{env}, argocd, external-secrets, kube-system and monitoring/tracing namespaces. The services use RDS MySQL in the same VPC. Outside the VPC: ECR (images, pushed by GitHub Actions through an OIDC role), Secrets Manager (read by the External Secrets Operator), IAM roles, EventBridge rules feeding the Karpenter SQS interruption queue, CloudWatch Logs for control plane logs, and the S3 bucket and DynamoDB table for Terraform state. ArgoCD watches this Git repository.](diagrams/infrastructure.png)

Source: [`diagrams/infrastructure.drawio`](diagrams/infrastructure.drawio). Everything is created per environment by `terraform/environments/{env}/` from the modules in `terraform/modules/`, except the Terraform state bucket and lock table (`scripts/bootstrap-state.sh`, shared by dev and prod) and the in-cluster components (Kubernetes manifests and Helm, see the runbook).

| AWS resource | Name | Created by |
|--------------|------|------------|
| VPC, subnets, IGW, route table, security groups | `petclinic-{env}-vpc` | `terraform/modules/vpc/` |
| EKS cluster, managed node group, add-ons, IRSA roles (LB controller, ESO, EBS CSI) | `petclinic-{env}`, `petclinic-{env}-nodes` | `terraform/modules/eks/` |
| Karpenter IRSA role, node instance profile, SQS queue, EventBridge rules | `petclinic-{env}-karpenter-*` | `terraform/modules/karpenter/` |
| ECR repositories (8) | `petclinic-{env}/{service}` | `terraform/modules/ecr/` |
| RDS MySQL + credentials secret | `petclinic-{env}-mysql`, `petclinic/{env}/rds-credentials` | `terraform/modules/rds/` |
| OpenAI API key secret | `petclinic/{env}/openai-api-key` | `terraform/modules/secrets/` |
| Route 53 records, ACM certificate | `petclinic-{env}.{domain}`, `*.{domain}` | `terraform/modules/dns/` (dev only so far) |
| GitHub Actions OIDC provider + role | `petclinic-github-actions-role` | `terraform/modules/github-oidc/` (dev root only) |
| ALB | — | AWS Load Balancer Controller, from `k8s/base/ingress/ingress.yaml` |

Details behind the diagram labels:

| Diagram label | Details |
|---------------|---------|
| ALB | Internet-facing, created by the LB Controller from the Ingress; HTTPS 443 with the ACM certificate, HTTP 80 redirects to 443; sends traffic to the `api-gateway` pod IPs on port 8080 (`target-type: ip`) |
| Route 53 / ACM cert | Hosted zone `{domain}`, alias A record `petclinic-{env}.{domain}` → ALB; wildcard certificate `*.{domain}`, DNS-validated |
| EKS cluster | Kubernetes 1.37; control plane with access entries and an OIDC provider for IRSA |
| Node group | Managed node group `petclinic-{env}-nodes`, 2 × `t4g.small` (Graviton, ARM64) |
| Karpenter nodes | Created by Karpenter from the NodePool `default` |
| `petclinic-{env}` | The 8 services, deployed by ArgoCD from the Helm chart (see section 2) |
| `kube-system` | AWS Load Balancer Controller, Karpenter, EBS CSI driver, Metrics Server |
| `monitoring / tracing` | Prometheus, Alertmanager, Grafana, Loki, FluentBit; Zipkin |
| RDS MySQL | MySQL 8.4, `db.t4g.micro`, single-AZ, encrypted, `petclinic-{env}-mysql` |
| EBS volumes | gp2, encrypted by default: node root disks and the observability PVCs |
| ECR | 8 private repositories `petclinic-{env}/{service}`, scan on push |
| Secrets Manager | `petclinic/{env}/rds-credentials`, `petclinic/{env}/openai-api-key`, read by ESO through its IRSA role |
| IAM roles (IRSA) | Cluster role, node role, IRSA roles for LB Controller, ESO, EBS CSI and Karpenter |
| GitHub OIDC role | `petclinic-github-actions-role`; GitHub Actions assumes it with OIDC to push images (dev root only) |
| EventBridge / SQS queue | 4 EventBridge rules (Spot interruption warning, rebalance recommendation, instance state change, AWS Health scheduled change) feed the queue `petclinic-{env}-karpenter-interruption`, which Karpenter reads |
| CloudWatch Logs | EKS control plane logs: `api`, `audit`, `authenticator` |
| S3 state bucket / DynamoDB lock | `petclinic-terraform-state-{account-id}` and `petclinic-terraform-locks`, shared by dev and prod |
| AWS Budgets | `petclinic-{env}-monthly-budget`: $100, alerts at 50/80/100% |
| GitHub Actions / Platform repo | CI builds, scans and pushes images, then commits the new tag to `helm-values/` in this repository; ArgoCD watches the `main` branch |

---

## 2. Service topology

![Service topology diagram: users resolve petclinic-{env}.{domain} in Route 53 and reach the ALB on HTTPS 443 (HTTP 80 redirects to 443). The ALB sends traffic to the api-gateway pods on port 8080. api-gateway routes /api/customer/** to customers-service (8081), /api/visit/** to visits-service (8082), /api/vet/** to vets-service (8083) and /api/genai/** to genai-service (8084). genai-service also calls customers-service and vets-service directly. All services except config-server fetch their configuration from config-server (8888, backed by a GitHub config repository) and register with discovery-server (8761, Eureka). admin-server (9090) reads the Eureka registry. customers, visits and vets use RDS MySQL on port 3306 with credentials from the rds-credentials Secret; genai-service calls the OpenAI API with the openai-api-key Secret; both Secrets are synced from Secrets Manager by the External Secrets Operator. Prometheus scrapes 5 services, services send traces to Zipkin, FluentBit ships logs to Loki, and alerts go to Alertmanager.](diagrams/service-topology.png)

Source: [`diagrams/service-topology.drawio`](diagrams/service-topology.drawio). Spec: [Application Services](technical-spec.md#application-services).

- **Traffic flow:** user → Route 53 → ALB (HTTPS, certificate from ACM) → `api-gateway` pod on port 8080. `api-gateway` serves the frontend and routes every API call to the backend services through Eureka (`lb://`). The backend services are not exposed outside the cluster.
- **Startup order:** `config-server` → `discovery-server` → all others, enforced by init containers. `visits-service` also waits for `customers-service`, which creates the `pets` table it references ([ADR-0012](adr/0012-database-schema-initialization.md)).
- **api-gateway:** serves the AngularJS frontend and runs Spring Cloud Gateway with CircuitBreaker, Retry and a 10-second TimeLimiter on the routes.
- **config-server:** reads its configuration from the GitHub repository `spring-petclinic-microservices-config` (branch `main`) over HTTPS.
- **Eureka clients:** every service except `config-server` and `discovery-server`. They fetch configuration from `config-server` at startup, register with `discovery-server`, and find each other through it (`lb://`). `admin-server` (Spring Boot Admin) reads the registry and polls each instance's actuator.
- **genai-service → customers/vets ("direct"):** `genai-service` calls `customers-service` (owners, through Eureka) and `vets-service` directly, not through the gateway, and calls the OpenAI API over HTTPS.
- **Secrets:** ESO syncs `rds-credentials` from `petclinic/{env}/rds-credentials` into `SPRING_DATASOURCE_USERNAME`/`PASSWORD` of customers, visits and vets, and `openai-api-key` into `OPENAI_API_KEY` of `genai-service`. Refresh interval: 1 hour.
- **Observability:** Prometheus scrapes `/actuator/prometheus` of 5 services (`api-gateway`, `customers`, `visits`, `vets`, `genai`); the services send traces to Zipkin on port 9411; FluentBit (DaemonSet) ships pod logs to Loki; Prometheus and Loki alerts go to Alertmanager (Slack); Grafana shows metrics and logs.
- **Network policies:** ingress to the backend services is only allowed from `api-gateway`, `admin-server` and Prometheus, plus `genai-service` → `customers-service`/`vets-service` (`k8s/base/network-policies/`, PETPLAT-67).

---

## 3. Network

![Network diagram: region eu-central-1 holds the VPC petclinic-{env}-vpc (10.0.0.0/16 in dev, 10.1.0.0/16 in prod) with an Internet Gateway and one public route table (local route plus 0.0.0.0/0 to the Internet Gateway) associated with two public subnets: 10.0.1.0/24 in eu-central-1a and 10.0.2.0/24 in eu-central-1b (prod 10.1.1.0/24 and 10.1.2.0/24). Each subnet holds ALB nodes, EKS nodes in the node security group and EKS control plane network interfaces in the cluster security group; the single-AZ RDS instance is in the RDS security group in one of the subnets. Arrows show the allowed traffic: internet to the ALB on TCP 80 and 443, ALB to the nodes on TCP 8080 and 30000-32767, nodes to the control plane on TCP 443, control plane to nodes on all ports including 10250, nodes to RDS on TCP 3306, and node egress to 0.0.0.0/0 through the Internet Gateway. There is no NAT Gateway and no private subnet.](diagrams/network.png)

Source: [`diagrams/network.drawio`](diagrams/network.drawio). Spec: [VPC Network Design](technical-spec.md#vpc-network-design), [Security Groups](technical-spec.md#security-groups).

- **All-public design:** two public subnets, one route table with `0.0.0.0/0` → Internet Gateway, no NAT Gateway, no VPC endpoints. Security groups are the perimeter ([ADR-0001](adr/0001-public-subnets.md)).
- **Subnets:** `petclinic-{env}-public-eu-central-1a` and `petclinic-{env}-public-eu-central-1b`, public IP on launch. DNS support and DNS hostnames are on in the VPC.
- **Route table** `petclinic-{env}-public-rt`: the VPC CIDR → local, `0.0.0.0/0` → Internet Gateway `petclinic-{env}-igw`; associated with both public subnets.
- **RDS:** single-AZ, `publicly_accessible = false`, in one of the two subnets; its DB subnet group spans both (a Multi-AZ standby would go in the other AZ).
- **Security groups** (`terraform/modules/vpc/`). The default security group `petclinic-{env}-default-sg-deny-all` has no rules.

  | Diagram label | Security group | Inbound | Outbound |
  |---------------|----------------|---------|----------|
  | (ALB) | `petclinic-{env}-alb-sg` | TCP 80, 443 from `0.0.0.0/0` | TCP 30000-32767 and 8080 to the node SG |
  | Cluster SG | `petclinic-{env}-eks-cluster-sg` | TCP 443 from the node SG | All |
  | Node SG | `petclinic-{env}-eks-node-sg` | All from the cluster SG; all from itself (node-to-node, pod-to-pod); TCP 10250 from the cluster SG; TCP 30000-32767 and 8080 from the ALB SG | All to `0.0.0.0/0` through the IGW (ECR, S3, Secrets Manager, STS, GitHub, OpenAI) |
  | RDS SG | `petclinic-{env}-rds-sg` | TCP 3306 from the node SG only | — |

- **Known gap:** the Terraform `alb-sg` is not attached to the ALB. The Ingress has no `security-groups` annotation, so the LB Controller most likely creates its own ALB security group. This is recorded in `docs/security-audit.md` (CKV2_AWS_5) and has not been confirmed on a live cluster yet.

---

## 4. Technology decisions and rationale

Each decision is recorded in an ADR in [`docs/adr/`](adr/), including the deviations from the spec.

| Area | Decision | Why, in short | ADR |
|------|----------|---------------|-----|
| Network | All-public subnets, no NAT Gateway | Saves about $35–65/month per environment; security groups are the perimeter | [ADR-0001](adr/0001-public-subnets.md) |
| Compute | EKS (Kubernetes 1.37) over ECS | Transferable Kubernetes skills; the whole toolchain is Kubernetes-native | [ADR-0002](adr/0002-eks-over-ecs.md) |
| Database | One shared RDS MySQL instance and database | The application's tables have cross-service foreign keys; one instance is cheaper and simpler | [ADR-0003](adr/0003-shared-rds.md) |
| Database | Single-AZ RDS in both environments | Multi-AZ doubles the cost; acceptable for a learning project | [ADR-0006](adr/0006-single-az-rds.md) |
| Database | Schema created by Spring Boot on startup | No extra tooling; idempotent scripts shipped in the service jars | [ADR-0012](adr/0012-database-schema-initialization.md) |
| Packaging | Plain YAML + Kustomize (superseded) | Transparent manifests, replaced two days later | [ADR-0004](adr/0004-plain-yaml-over-helm.md) |
| Packaging | One generic Helm chart for all 8 services | Removes duplication; per-service and per-environment values files | [ADR-0007](adr/0007-helm-over-plain-yaml.md) |
| CI | GitHub Actions with OIDC federation | No long-lived AWS credentials; CI only builds, scans and pushes | [ADR-0005](adr/0005-github-actions-oidc.md) |
| CD | ArgoCD (GitOps) | Git is the source of truth; dev auto-syncs, prod needs manual sync | [ADR-0008](adr/0008-argocd-gitops.md) |
| Registry | ECR Private | Private images, IAM access, scan on push, immutable prod tags, about $1/month | [ADR-0009](adr/0009-ecr-private.md) |
| Secrets | Secrets Manager + External Secrets Operator | No secrets in Git; IAM-scoped access per environment | [ADR-0010](adr/0010-secrets-manager.md) |
| Logging | Loki in the cluster over CloudWatch Logs | No ingestion cost; logs, metrics and alerts in one Grafana/Alertmanager | [ADR-0011](adr/0011-loki-over-cloudwatch.md) |
| Autoscaling | Karpenter over Cluster Autoscaler | Faster scale-up, instance choice per workload, Spot handling | [ADR-0013](adr/0013-karpenter-over-cluster-autoscaler.md) |

---

## 5. Environment differences (dev vs prod)

Both environments are built from the same modules and the same Helm chart; they differ only in variables and values files. Sources: `terraform/environments/{dev,prod}/variables.tf`, `helm-values/dev.yaml`, `helm-values/prod.yaml` and the [technical spec](technical-spec.md).

| Area | Dev | Prod |
|------|-----|------|
| Kubernetes namespace | `petclinic-dev` | `petclinic-prod` |
| VPC CIDR / subnets | `10.0.0.0/16`, `10.0.1.0/24` + `10.0.2.0/24` | `10.1.0.0/16`, `10.1.1.0/24` + `10.1.2.0/24` |
| EKS cluster / nodes | `petclinic-dev`, 2 × `t4g.small` (min 2, max 4); 5 nodes with the observability stack (ADR-0002) | `petclinic-prod`, 2 × `t4g.small` (min 2, max 4) |
| Replicas | 1 per service | 2 per service; `genai-service` and `admin-server` 1 |
| HPA (CPU target 70%) | None | `api-gateway` 2–6; `customers`, `visits`, `vets` 2–4; `genai-service` 1–3 |
| PodDisruptionBudgets | None | `minAvailable: 1` for the 6 services with 2 replicas |
| Container resources | Spec values (128Mi/512Mi memory, 100m/500m CPU; `api-gateway` 200m/1000m CPU) | Same as dev (ADR-0007) |
| ResourceQuota per namespace | 4 CPU, 4Gi memory, 30 pods | Same |
| ArgoCD sync | Automatic (prune + self-heal) | Manual sync after approval |
| ECR | `petclinic-dev/*`, tags `MUTABLE`, `force_delete = true`, keep 10 tagged images | `petclinic-prod/*`, tags `IMMUTABLE`, `force_delete = false`, keep 10 tagged images |
| CI image push | GitHub Actions pushes to dev ECR (OIDC role in the dev root) | No CI push role |
| RDS | `db.t4g.micro`, single-AZ, backups 7 days, no final snapshot | `db.t4g.micro`, single-AZ, backups 30 days, final snapshot on delete (ADR-0006) |
| DNS | `petclinic-dev.{domain}` (dns module in the dev root) | `petclinic.{domain}` in the spec; no dns module in the prod root yet |
| Prometheus (spec) | Retention 7 days, 10Gi | Retention 15 days, 50Gi |
| Loki (spec) | Retention 7 days, 10Gi | Retention 30 days, 50Gi |
| Monthly budget | $100, alerts at 50/80/100% | Same |

Current state: dev is applied when needed and torn down to save cost. The prod Terraform is planned but not applied, the prod ExternalSecrets and Ingress are not built yet, and the prod ArgoCD Applications must not be synced until the prod infrastructure exists.

# Onboarding Guide — Petclinic Platform

**Last Updated:** 2026-12-18

**Purpose:** Get a new engineer from zero to a first verified deployment in about 90 minutes (PETPLAT-80). This guide links to the other docs for the details instead of repeating them.

Before you start, read the [architecture overview](./architecture.md) (10 minutes, not counted below). The commands assume Git Bash on Windows, or any bash shell, run from the repo root. `{env}` is `dev` or `prod`.

## Table of Contents

| Section | Estimated time |
|---------|----------------|
| 1. [Prerequisites checklist](#1-prerequisites-checklist) | 10 min |
| 2. [Set up: clone, install tools, configure AWS, connect to the cluster](#2-set-up-clone-install-tools-configure-aws-connect-to-the-cluster) | 30 min |
| 3. [Explore: the running app, dashboards, logs](#3-explore-the-running-app-dashboards-logs) | 20 min |
| 4. [Make a change, deploy, verify](#4-make-a-change-deploy-verify) | 25 min |
| 5. [Key contacts and escalation](#5-key-contacts-and-escalation) | 5 min |
| **Total** | **90 min** |

---

## 1. Prerequisites checklist

**Time:** 10 min (plus waiting time for access requests)

### Tools

| Tool | Version | Used for |
|------|---------|----------|
| Git (Git Bash on Windows) | any recent | Clone, commit; all commands in the docs are bash |
| Terraform | `>= 1.6.0` (`terraform/environments/{env}/versions.tf`); providers `hashicorp/aws ~> 5.0`, `hashicorp/random ~> 3.6` are downloaded by `terraform init` | Infrastructure |
| AWS CLI | v2 | Credentials, `aws eks update-kubeconfig`, Secrets Manager |
| kubectl | Within one minor version of the cluster (EKS `1.37`) | Cluster access |
| Helm | Not pinned in the repo | `scripts/validate-helm.sh` |
| ArgoCD CLI | `v3.6.6` (same as the server) | Sync and inspect applications |
| curl, jq | any recent | `scripts/smoke-test.sh` |
| Checkov | `3.4.15` | Terraform security scan ([security-audit.md](./security-audit.md#how-to-run-the-scan)) |

### Access and accounts

Ask the team lead for each item. Never share credentials in chat or tickets.

- [ ] **GitHub:** write access to the platform repo (`petclinic-platform`) and to the application repo (`spring-petclinic-microservices`).
- [ ] **AWS:** an IAM user or role in the platform's account, with MFA, and with enough permissions to run Terraform plans.
- [ ] **EKS access entry:** your IAM principal ARN in `eks_cluster_admin_principal_arns` (see [step 2.4](#24-connect-to-the-cluster)).
- [ ] **EKS API allowlist:** your public IP as a `/32` in `eks_public_access_cidrs` (see [step 2.4](#24-connect-to-the-cluster)).
- [ ] **ArgoCD:** a login. Today only the local `admin` account exists ([ArgoCD roles](./runbook.md#argocd-roles-rbac)).
- [ ] **Grafana:** nothing extra; the admin credentials are read from the cluster in [step 3.2](#32-check-the-dashboards).

---

## 2. Set up: clone, install tools, configure AWS, connect to the cluster

**Time:** 30 min

### 2.1 Clone the repositories

```bash
git clone https://github.com/{github-org}/petclinic-platform.git
git clone https://github.com/{github-org}/spring-petclinic-microservices.git
cd petclinic-platform
```

The platform repo holds all infrastructure, Helm values and ArgoCD config. Read `CLAUDE.md` in the repo root for the conventions.

### 2.2 Install the tools

Install the tools from [section 1](#tools), then check them:

```bash
git --version
terraform version
aws --version
kubectl version --client
helm version
curl --version | head -1
jq --version
```

Install the ArgoCD CLI with the checksum check in the runbook: [Install the ArgoCD CLI and log in](./runbook.md#procedure-install-the-argocd-cli-and-log-in).

### 2.3 Configure AWS

1. Configure your credentials (region `eu-central-1`):
   ```bash
   aws configure
   ```
2. Check who you are. Note the `Arn`: it is the value for `eks_cluster_admin_principal_arns`:
   ```bash
   aws sts get-caller-identity --query Arn --output text
   ```
3. Before **any** Terraform command, set `TF_VAR_openai_api_key` from Secrets Manager and check it. Never type a value at Terraform's prompt: it holds the state lock while it waits. Details: [terraform-ops.md §2](./terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key).
   ```bash
   export TF_VAR_openai_api_key="$(aws secretsmanager get-secret-value --secret-id petclinic/{env}/openai-api-key --region eu-central-1 --query SecretString --output text)"
   echo "${TF_VAR_openai_api_key:0:3}"
   ```
   An empty line means it is not set.
4. Initialise Terraform (read-only for the state):
   ```bash
   (cd terraform/environments/{env} && terraform init)
   ```

### 2.4 Connect to the cluster

The EKS API needs **both** of these. Without either one, `kubectl` fails.

| Requirement | Variable in `terraform/environments/{env}/terraform.tfvars` (gitignored) | Without it |
|-------------|--------------------------------------------------------------------------|------------|
| Your public IP is allowed on the public endpoint | `eks_public_access_cidrs` (your IP as `/32`, never `0.0.0.0/0`) | The connection times out |
| Your IAM principal has an access entry | `eks_cluster_admin_principal_arns` (the `Arn` from step 2.3) | `kubectl` returns `Unauthorized` |

1. Find your public IP:
   ```bash
   curl -s https://checkip.amazonaws.com
   ```
2. Someone allowed to apply Terraform for the environment adds both values to `terraform.tfvars` (copy `terraform.tfvars.example` if it is missing) and applies, with `TF_VAR_openai_api_key` set (step 2.3):
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   (cd terraform/environments/{env} && terraform apply plan.out)
   ```
   The plan should change only the EKS public access CIDRs and add `aws_eks_access_entry.admin["<arn>"]` and `aws_eks_access_policy_association.admin["<arn>"]`. Full procedure: [Add a user or role to a cluster](./runbook.md#procedure-add-a-user-or-role-to-a-cluster).
3. Check that the environment is running (dev is sometimes stopped or torn down to save cost):
   ```bash
   ./scripts/env-status.sh {env}
   ```
4. Write your kubeconfig:
   ```bash
   aws eks update-kubeconfig --name petclinic-{env} --region eu-central-1
   ```

**Verify:**
- `kubectl get nodes` lists the nodes as `Ready`.
- `kubectl get pods -n petclinic-{env}` lists the 8 services.

When your public IP changes, `eks_public_access_cidrs` must be updated and applied again, otherwise `kubectl` times out.

---

## 3. Explore: the running app, dashboards, logs

**Time:** 20 min

Every port-forward below runs until you press Ctrl+C. Run each one in its own terminal.

### 3.1 View the running app

- Through the ALB: open `https://petclinic-{env}.{domain}`.
- Or through a port-forward to the API gateway, then open `http://localhost:8080`:
  ```bash
  kubectl port-forward -n petclinic-{env} svc/api-gateway 8080:8080
  ```
- Eureka (registered services), then open `http://localhost:8761`:
  ```bash
  kubectl port-forward -n petclinic-{env} svc/discovery-server 8761:8761
  ```
- Spring Boot Admin, then open `http://localhost:9090`:
  ```bash
  kubectl port-forward -n petclinic-{env} svc/admin-server 9090:9090
  ```
- ArgoCD: [Open the UI](./runbook.md#procedure-open-the-ui-and-change-the-admin-password) (port-forward to `https://localhost:8443`).

How the services fit together: [architecture.md §2](./architecture.md#2-service-topology).

### 3.2 Check the dashboards

1. Start the Grafana port-forward, then open `http://localhost:3000`:
   ```bash
   kubectl port-forward -n monitoring svc/grafana 3000:3000
   ```
2. Read the admin login (this prints it on your screen; don't copy it anywhere):
   ```bash
   kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-user}' | base64 -d; echo
   kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d; echo
   ```
3. Open the dashboards: **Petclinic - Service Overview** first, then **Petclinic - JVM Metrics** and the per-service dashboards (api-gateway, customers-service, visits-service, vets-service, genai-service).

Other UIs:

| UI | Port-forward | Open |
|----|--------------|------|
| Prometheus (targets, alerts) | `kubectl port-forward -n monitoring svc/prometheus 9090:9090` | `http://localhost:9090/targets` |
| Alertmanager | `kubectl port-forward -n monitoring svc/alertmanager 9093:9093` | `http://localhost:9093` |
| Zipkin (traces) | `kubectl port-forward -n tracing svc/zipkin 9411:9411` | `http://localhost:9411` |

Prometheus uses port 9090 like Spring Boot Admin: stop one port-forward before starting the other.

### 3.3 Read logs

**kubectl** (live logs of one service):

```bash
kubectl logs -n petclinic-{env} deploy/customers-service --tail=100
kubectl logs -n petclinic-{env} deploy/customers-service -f
kubectl logs -n petclinic-{env} deploy/customers-service --previous
```

`--previous` shows the logs of the last crashed container.

**Loki** (all pods, searchable, kept 7 days in dev): in Grafana, open **Explore**, choose the **Loki** data source and query by the labels `namespace`, `pod` and `container`:

```logql
{namespace="petclinic-{env}", container="customers-service"} |= "ERROR"
```

---

## 4. Make a change, deploy, verify

**Time:** 25 min (most of it waiting for CI and ArgoCD)

How it works: the application repo's CI builds and pushes the image, then the platform repo's CI commits the new image tag, and ArgoCD deploys it. GitHub Actions never runs `kubectl`. Details: [How deployments work](./rollback-runbook.md#how-deployments-work), [ADR-0008](./adr/0008-argocd-gitops.md).

```
app repo: push to main
  -> build-push.yml: build linux/arm64 image, Trivy scan (CRITICAL fails the job), push petclinic-dev/{service}:{sha} to ECR
  -> repository_dispatch "app-image-built" to the platform repo
platform repo: update-image-tags.yml
  -> commits the new tag to helm-values/{service}.yaml
ArgoCD {service}-dev: auto-sync (prod: manual sync)
```

### Steps

1. In the application repo, make a small change in one service directory (for example a log message in `spring-petclinic-customers-service/`), then get it onto `main`. The workflow runs on every push to `main`: push directly as below, or merge a pull request:
   ```bash
   cd ../spring-petclinic-microservices
   git checkout main && git pull
   git add spring-petclinic-customers-service/
   git commit -m "PETPLAT-xxx: {short description}"
   git push origin main
   ```
2. Watch the **Build and Push Docker Images** workflow in the application repo's **Actions** tab. Only changed services are built. If the Trivy step fails, follow [Review Trivy scan results](./runbook.md#procedure-review-trivy-scan-results).
3. When it is green, check that the platform repo got the tag commit:
   ```bash
   cd ../petclinic-platform
   git pull
   git log -1 --format='%h %s' -- helm-values/customers-service.yaml
   ```
   Expect `ci: update image tags to {sha} (customers-service)`.
4. Watch ArgoCD deploy it (dev auto-syncs within about 3 minutes):
   ```bash
   argocd app get customers-service-dev
   kubectl rollout status deploy/customers-service -n petclinic-dev --timeout=5m
   ```

To change configuration instead of code (environment variables, replicas, resources), edit `helm-values/` in the platform repo: see [helm-guide.md §5](./helm-guide.md#5-how-to-change-resources-replicas-or-environment-variables).

Prod is different: CI pushes images only to the dev ECR repositories, prod is not applied yet, and prod applications are manual sync only (`argocd app sync {service}-prod`), see [ADR-0008](./adr/0008-argocd-gitops.md).

### Verify

1. The pod runs the new tag:
   ```bash
   kubectl get deploy customers-service -n petclinic-dev -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
   ```
2. Run the smoke test. It checks the 8 deployments, config server, Eureka, the gateway routes and RDS reads and writes:
   ```bash
   ./scripts/smoke-test.sh petclinic-dev
   ```
   Exit code `0` and every line `PASS` means the deployment is good.

If something is wrong, roll back with Git: [Rollback Runbook](./rollback-runbook.md).

---

## 5. Key contacts and escalation

**Time:** 5 min

Fill in the placeholders where the team keeps contact details; never in this repo.

| Need | Role | Contact |
|------|------|---------|
| Access (GitHub, AWS, EKS, ArgoCD) | Team lead | `{name}` / `{channel}` |
| Incident or outage | On-call engineer | `{on-call channel or pager}` |

For severities, escalation tiers (L1/L2/L3) and the incident contact list, use the [Incident Playbook](./incident-playbook.md): [Severity classification](./incident-playbook.md#1-severity-classification-and-response-times), [Escalation tiers](./incident-playbook.md#2-escalation-tiers), [Contact information](./incident-playbook.md#3-contact-information).

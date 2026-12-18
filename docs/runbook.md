# Runbook — Petclinic Platform

**Last Updated:** 2026-12-18

**Purpose:** Step-by-step procedures for day-to-day operation of the petclinic EKS platform. Run every command from the repository root.

## Table of Contents

- [EKS: Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster) (PETPLAT-14)
- [EKS: Add a user or role to a cluster](#procedure-add-a-user-or-role-to-a-cluster) (PETPLAT-14)
- [EKS: Upgrade managed add-on versions](#procedure-upgrade-managed-add-on-versions) (PETPLAT-84)
- [EKS: Version upgrade strategy (checklist, add-on matrix, schedule)](#eks-version-upgrades) (PETPLAT-91)
- [EKS: Upgrade the EKS Kubernetes version](#procedure-upgrade-the-eks-kubernetes-version) (PETPLAT-91)
- [EKS: Roll back a failed Kubernetes version upgrade](#procedure-roll-back-a-failed-kubernetes-version-upgrade) (PETPLAT-91)
- [ECR: Build and push the initial images](#procedure-build-and-push-the-initial-images) (PETPLAT-85)
- [Secrets: Install the External Secrets Operator](#procedure-install-the-external-secrets-operator) (PETPLAT-34)
- [Secrets: Add a new secret](#procedure-add-a-new-secret) (PETPLAT-34)
- [CI: Configure OIDC federation for GitHub Actions](#procedure-configure-oidc-federation-for-github-actions) (PETPLAT-52)
- [CI: Review Trivy scan results](#procedure-review-trivy-scan-results) (PETPLAT-105)
- [CI: Accept a CVE in the Trivy allowlist](#procedure-accept-a-cve-in-the-trivy-allowlist) (PETPLAT-105)
- [ArgoCD: Install ArgoCD](#procedure-install-argocd) (PETPLAT-112, 113, 114)
- [ArgoCD: Open the UI and change the admin password](#procedure-open-the-ui-and-change-the-admin-password) (PETPLAT-112, 115)
- [ArgoCD: Install the CLI and log in](#procedure-install-the-argocd-cli-and-log-in) (PETPLAT-112)
- [ArgoCD: Roles (RBAC)](#argocd-roles-rbac) (PETPLAT-115)
- [ArgoCD: Roll back a service](#procedure-roll-back-a-service-with-argocd) (PETPLAT-116)
- [ArgoCD: Deployment time and open items](#argocd-deployment-time-and-open-items) (PETPLAT-116)
- [Observability: Epic 11 notes (dev node count)](#observability-epic-11-notes) (PETPLAT-55..60, 103)
- [Network: Apply the NetworkPolicies](#procedure-apply-the-networkpolicies) (PETPLAT-67)
- [Network: Remove the NetworkPolicies quickly](#procedure-remove-the-networkpolicies-quickly) (PETPLAT-67)
- [Quotas: Apply the ResourceQuota and LimitRange](#procedure-apply-the-resourcequota-and-limitrange) (PETPLAT-89)
- [Quotas: Remove the ResourceQuota and LimitRange quickly](#procedure-remove-the-resourcequota-and-limitrange-quickly) (PETPLAT-89)
- [Pod Security: Verify the PSA labels and securityContext](#procedure-verify-pod-security) (PETPLAT-101)
- Rollback: see [rollback-runbook.md](rollback-runbook.md) (PETPLAT-54)
- [Day-2: Restart a service](#procedure-restart-a-service) (PETPLAT-78)
- [Day-2: Scale a service (manual and HPA)](#procedure-scale-a-service) (PETPLAT-78)
- [Day-2: Access logs (Loki and kubectl)](#procedure-access-logs) (PETPLAT-78)
- [Day-2: Connect to RDS via a debug pod](#procedure-connect-to-rds-via-a-debug-pod) (PETPLAT-78)
- [Day-2: Rotate a secret](#procedure-rotate-a-secret) (PETPLAT-78)
- [Day-2: Destroy and recreate the stack](#procedure-destroy-and-recreate-the-stack) (PETPLAT-78)
- Terraform plan/apply safely: see [terraform-ops.md](terraform-ops.md) (PETPLAT-92)

---

## EKS Access

Cluster access uses **EKS access entries** (authentication mode `API_AND_CONFIG_MAP`), managed in Terraform by `terraform/modules/eks/` (`aws_eks_access_entry` + `aws_eks_access_policy_association`). The `aws-auth` ConfigMap is not used for humans. The cluster creator is **not** automatically an admin (`bootstrap_cluster_creator_admin_permissions = false`), so every admin must be listed in `eks_cluster_admin_principal_arns`.

Nodes reach the API through the private endpoint; `kubectl` uses the public endpoint.

### Procedure: Connect kubectl to a cluster

**When:** First time using a cluster, or after the cluster was recreated
**Who:** An IAM principal listed in `eks_cluster_admin_principal_arns`
**Time:** 1 minute

**Steps:**
1. Print the command for the environment (`dev` shown; use `prod` for prod):
   ```bash
   terraform -chdir=terraform/environments/dev output -raw eks_kubeconfig_command
   ```
2. Run the printed command:
   ```bash
   aws eks update-kubeconfig --name petclinic-dev --region eu-central-1
   ```

**Verify:**
- `kubectl get nodes` lists the nodes as `Ready`.

**Rollback:**
- `kubectl config delete-context arn:aws:eks:eu-central-1:{account}:cluster/petclinic-dev`

### Procedure: Add a user or role to a cluster

**When:** A new engineer, CI role or tool needs Kubernetes API access
**Who:** Someone allowed to run `terraform apply` for the environment
**Time:** 5 minutes

**Steps:**
1. Get the principal's ARN. For a role, copy the ARN **including its path** (for example `arn:aws:iam::{account}:role/managed/AccountFullAccessRole`):
   ```bash
   aws iam get-role --role-name {role-name} --query Role.Arn --output text
   aws iam get-user --user-name {user-name} --query User.Arn --output text
   ```
2. Add the ARN to `eks_cluster_admin_principal_arns` in `terraform/environments/{env}/terraform.tfvars` (gitignored). Then mirror the placeholder in `terraform.tfvars.example` if the change is permanent.
3. Plan and apply:
   ```bash
   terraform -chdir=terraform/environments/{env} plan -out plan.out
   terraform -chdir=terraform/environments/{env} apply plan.out
   ```
   The plan should show only `aws_eks_access_entry.admin["<arn>"]` and `aws_eks_access_policy_association.admin["<arn>"]` being added.

**Verify:**
- `aws eks list-access-entries --cluster-name petclinic-{env} --region eu-central-1` includes the ARN.
- The new principal runs `kubectl auth can-i '*' '*'` and gets `yes`.

**Rollback:**
- Remove the ARN from the list, then plan and apply again.

> **Less than admin:** for read-only access, use `AmazonEKSViewPolicy` (or `AmazonEKSAdminPolicy` scoped to a namespace) instead of `AmazonEKSClusterAdminPolicy`. That needs a second variable and access-policy association in `terraform/modules/eks/main.tf`. Never edit access entries by hand in the console, because Terraform will revert or conflict with the change.

---

## EKS Add-ons

`coredns`, `kube-proxy`, `vpc-cni` and `aws-ebs-csi-driver` are EKS managed add-ons pinned in `var.addon_versions` (`terraform/modules/eks/variables.tf`). Versions are never `latest`. Conflict resolution is `OVERWRITE`, so manual edits to add-on resources in the cluster are replaced on the next apply.

### Procedure: Upgrade managed add-on versions

**When:** After a Kubernetes version upgrade (required), or to pick up add-on fixes (optional, monthly)
**Who:** Someone allowed to run `terraform apply` for the environment
**Time:** 15 minutes per environment

**Steps:**
1. List the default and newest versions for the cluster's Kubernetes version (example: `1.37`):
   ```bash
   for a in vpc-cni kube-proxy coredns aws-ebs-csi-driver; do echo "$a default: $(aws eks describe-addon-versions --region eu-central-1 --kubernetes-version 1.37 --addon-name $a --query 'addons[0].addonVersions[?compatibilities[0].defaultVersion==`true`].addonVersion | [0]' --output text)  newest: $(aws eks describe-addon-versions --region eu-central-1 --kubernetes-version 1.37 --addon-name $a --query 'addons[0].addonVersions[0].addonVersion' --output text)"; done
   ```
2. Update the matching entries in the `addon_versions` default in `terraform/modules/eks/variables.tf`, and the "checked" date in its comment. Prefer the **default** version unless you need a fix in a newer one. Upgrade `vpc-cni` one minor version at a time.
3. Plan dev first and check that only `aws_eks_addon.*` resources change in place:
   ```bash
   terraform -chdir=terraform/environments/dev plan -out plan.out
   terraform -chdir=terraform/environments/dev apply plan.out
   ```
4. Check the add-ons (step "Verify" below), then repeat step 3 for `prod`.

**Kubernetes version upgrades:** follow [Upgrade the EKS Kubernetes version](#procedure-upgrade-the-eks-kubernetes-version) (PETPLAT-91), which uses this procedure in its steps.

**Verify:**
- `aws eks describe-addon --cluster-name petclinic-{env} --addon-name {addon} --region eu-central-1 --query 'addon.[addonVersion,status]'` shows the new version and `ACTIVE`.
- `kubectl get pods -n kube-system` shows all `coredns`, `kube-proxy`, `aws-node` and `ebs-csi-*` pods `Running`.

**Rollback:**
- Set the previous version back in `addon_versions`, then plan and apply. EKS supports downgrading an add-on to an earlier version that is compatible with the cluster's Kubernetes version.

---

## EKS Version Upgrades

Both clusters run the Kubernetes version in `cluster_version` (default `1.37` in `terraform/environments/{env}/variables.tf`). EKS gives each minor version 14 months of standard support. The cluster uses `upgrade_policy { support_type = "STANDARD" }` (`terraform/modules/eks/main.tf`), so it never enters paid extended support: **at the end of standard support, AWS upgrades the control plane automatically**. That auto-upgrade does not upgrade the node groups or the add-ons, so we always upgrade ourselves before that date.

In the commands below, `{current}` is the running version (for example `1.37`) and `{target}` is the next minor version (for example `1.38`). Upgrade **one minor version at a time**. Set `TF_VAR_openai_api_key` before any Terraform command ([terraform-ops.md, section 2](terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key)).

### Schedule

| When | What |
|------|------|
| Monthly | Check for new versions: `aws eks describe-cluster-versions --region eu-central-1 --query 'clusterVersions[].[clusterVersion,versionStatus,endOfStandardSupportDate]' --output table`. Check the add-on versions too ([Upgrade managed add-on versions](#procedure-upgrade-managed-add-on-versions), step 1) and the vendor releases of the components in the matrix below. |
| When a new minor version is available on EKS | Plan the upgrade: dev first, prod after dev has run on it without problems. |
| Deadline | Finish prod before the `endOfStandardSupportDate` of `{current}` (1.37: 2027-12-01). After that date, the `STANDARD` upgrade policy upgrades the control plane automatically, at a time AWS chooses. AWS sends deprecation notices at least 60 days before the end of standard support. |

### Add-on compatibility matrix

Versions pinned in this repo today (cluster `1.37`). Before an upgrade, each line must have a version that supports `{target}`. Where the repo has no confirmed compatibility fact, the matrix says "check vendor release notes".

| Component | Pinned version | Where it is set | Compatibility with Kubernetes |
|-----------|----------------|-----------------|-------------------------------|
| vpc-cni (EKS managed add-on) | `v1.22.4-eksbuild.14` | `var.addon_versions` default, `terraform/modules/eks/variables.tf` | EKS default for 1.37 in eu-central-1 (checked 2026-11-25). For `{target}`: `aws eks describe-addon-versions --kubernetes-version {target} --addon-name vpc-cni` |
| kube-proxy (EKS managed add-on) | `v1.37.0-eksbuild.39` | `var.addon_versions` default, `terraform/modules/eks/variables.tf` | Same as above (`--addon-name kube-proxy`). Its version follows the Kubernetes version |
| coredns (EKS managed add-on) | `v1.14.7-eksbuild.35` | `var.addon_versions` default, `terraform/modules/eks/variables.tf` | Same as above (`--addon-name coredns`) |
| aws-ebs-csi-driver (EKS managed add-on) | `v1.68.1-eksbuild.1` | `var.addon_versions` default, `terraform/modules/eks/variables.tf` | Same as above (`--addon-name aws-ebs-csi-driver`) |
| AWS Load Balancer Controller | chart `3.7.1` (controller v3.7.1) | `CHART_VERSION` in `scripts/install-lb-controller.sh`. Its IAM policy, `terraform/modules/eks/lb-controller-iam-policy.json`, must match the version | Check vendor release notes |
| Karpenter | chart `1.15.4` | `k8s/base/karpenter/karpenter-install.yaml` (`--version`) | 1.37 needs Karpenter 1.15.x (from the Karpenter compatibility matrix, recorded in that file). For `{target}`: check https://karpenter.sh/docs/upgrading/compatibility/ |
| External Secrets Operator | `2.15.0` | `ESO_VERSION` in [Install the External Secrets Operator](#procedure-install-the-external-secrets-operator), step 1 | Check vendor release notes |
| Metrics Server | `v0.9.1` | image tag in `k8s/base/karpenter/metrics-server.yaml` | Check vendor release notes |
| Argo CD | `v3.6.6` | images in `k8s/argocd/install/install.yaml`. The CLI version is in [Install the ArgoCD CLI and log in](#procedure-install-the-argocd-cli-and-log-in) | Check vendor release notes |

### Pre-upgrade checklist

Do all of these before step 3 of the procedure, for each environment:

- [ ] **Test in dev first.** Prod is upgraded only after the same `{current}` → `{target}` upgrade has worked in dev.
- [ ] **Deprecation warnings: EKS upgrade insights.** No `ERROR` insight for `{target}`:
  ```bash
  aws eks list-insights --cluster-name petclinic-{env} --region eu-central-1 --filter '{"categories":["UPGRADE_READINESS"]}' --query 'insights[].[name,insightStatus.status]' --output table
  ```
  For the details of one insight: `aws eks describe-insight --cluster-name petclinic-{env} --region eu-central-1 --id {insight-id}`.
- [ ] **Deprecation warnings: API server.** No deprecated API was called recently (empty output is good):
  ```bash
  kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis
  ```
- [ ] **Deprecation warnings: release notes.** Read the Kubernetes and EKS release notes for `{target}` (removed APIs, changed defaults).
- [ ] **Add-ons.** Every line of the [compatibility matrix](#add-on-compatibility-matrix) has a version that supports `{target}`.
- [ ] **Verify PDBs.** Every PDB must allow at least 1 disruption, otherwise node drains hang:
  ```bash
  kubectl get pdb -A
  ```
  Check the `ALLOWED DISRUPTIONS` column is `1` or more. In prod, the 6 services with 2 replicas have a PDB with `minAvailable: 1` (`helm-values/prod.yaml`). `genai-service` and `admin-server` (1 replica, no PDB) are briefly unavailable while their node is replaced. Dev has no PDBs (1 replica each).
- [ ] **Everything healthy before you start.** `kubectl get nodes` all `Ready`, and ArgoCD apps `Synced / Healthy`.

### Procedure: Upgrade the EKS Kubernetes version

**When:** A new minor version is available and the schedule above says to upgrade, or the end of standard support for `{current}` is coming up
**Who:** A cluster admin who may run `terraform apply` for the environment. Prod needs approval like any prod change
**Time:** About 1–2 hours per environment (the control plane update alone usually takes 15–30 minutes)

**Steps:**
1. **Check release notes.** Confirm `{target}` is in standard support on EKS:
   ```bash
   aws eks describe-cluster-versions --region eu-central-1 --query 'clusterVersions[].[clusterVersion,versionStatus,endOfStandardSupportDate]' --output table
   ```
   Read the Kubernetes and EKS release notes for `{target}`, then work through the [pre-upgrade checklist](#pre-upgrade-checklist).
2. **Upgrade the add-ons (before the control plane).**
   - Components installed outside Terraform: upgrade every component in the [compatibility matrix](#add-on-compatibility-matrix) whose current version does not support `{target}` yet, with its own install method (`scripts/install-lb-controller.sh`, the `helm upgrade` command in `k8s/base/karpenter/karpenter-install.yaml`, the ESO and ArgoCD install procedures in this runbook, `k8s/base/karpenter/metrics-server.yaml`). Update the pinned version in that file.
   - EKS managed add-ons: for each of the four, check the pinned version is also listed for `{target}` (`vpc-cni` shown, the version is the one in `addon_versions`):
     ```bash
     aws eks describe-addon-versions --region eu-central-1 --kubernetes-version {target} --addon-name vpc-cni --query "addons[0].addonVersions[?addonVersion=='v1.22.4-eksbuild.14'].addonVersion" --output text
     ```
     If it prints the version, nothing to do now. If it prints nothing, move that add-on to a version listed for both `{current}` and `{target}` with [Upgrade managed add-on versions](#procedure-upgrade-managed-add-on-versions). Add-ons whose version follows Kubernetes (`kube-proxy`) usually have no such version; they are done in step 4.
3. **Upgrade the control plane.** Set the `cluster_version` default to `{target}` in `terraform/environments/{env}/variables.tf`, then plan:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   ```
   The plan must show only `module.eks.aws_eks_cluster.main` updated in place (`version`). Then apply:
   ```bash
   (cd terraform/environments/{env} && terraform apply plan.out)
   ```
   Check: `aws eks describe-cluster --name petclinic-{env} --region eu-central-1 --query 'cluster.[version,status]'` shows `{target}` and `ACTIVE`.
4. **Upgrade the remaining managed add-ons** to the default versions for `{target}` with [Upgrade managed add-on versions](#procedure-upgrade-managed-add-on-versions) (step 1 with `--kubernetes-version {target}`). Update the "checked" comment in `addon_versions`.
5. **Upgrade the node groups.**
   - Managed node group: it does **not** follow `cluster_version` in Terraform (the node group has no `version` argument), so start a rolling update to `{target}` (one node at a time, `max_unavailable = 1`; the AMI type stays `AL2023_ARM_64_STANDARD`):
     ```bash
     aws eks update-nodegroup-version --cluster-name petclinic-{env} --nodegroup-name petclinic-{env}-nodes --kubernetes-version {target} --region eu-central-1
     ```
     Follow it with `aws eks describe-update --name petclinic-{env} --nodegroup-name petclinic-{env}-nodes --update-id {update-id} --region eu-central-1` until `Successful`.
   - Karpenter nodes: the `EC2NodeClass` uses `amiSelectorTerms: alias: al2023@latest` (`k8s/base/karpenter/nodepool.yaml`), so after the control plane upgrade Karpenter marks its nodes as drifted and replaces them with the AMI for `{target}`, respecting the PDBs. Watch it:
     ```bash
     kubectl get nodeclaims -o wide
     ```
6. Run a plan again. It must show **no changes**; any difference means Terraform and the cluster disagree:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   ```
7. Run the "Verify" checks below. Repeat steps 1–7 for `prod` only after dev is verified.

**Verify:**
- `kubectl version` shows server `{target}`.
- `kubectl get nodes` shows every node `Ready` with kubelet `v{target}.x`.
- `kubectl get pods -A` shows no pod in `CrashLoopBackOff` or `Pending`.
- ArgoCD apps are `Synced / Healthy` and the site returns HTTP 200.
- The step 6 plan shows no changes.

**Rollback:**
- See [Roll back a failed Kubernetes version upgrade](#procedure-roll-back-a-failed-kubernetes-version-upgrade).

### Procedure: Roll back a failed Kubernetes version upgrade

**When:** The upgrade failed, or workloads break on `{target}` and cannot be fixed quickly
**Who:** A cluster admin who may run `terraform apply` for the environment
**Time:** About 1 hour

What can and cannot be undone:

| Part | Rollback possible? |
|------|--------------------|
| Control plane, **within 7 days** of the upgrade | Yes, one minor version back (`{target}` → `{current}`), with EKS version rollback. etcd data, workloads and volumes are kept |
| Control plane, **after 7 days** | **No: it cannot be downgraded.** Fix forward (see below) |
| Managed node group | Yes, with `update-nodegroup-version`. Must be done **before** the control plane rollback |
| EKS managed add-ons | Not rolled back by EKS. Downgrade any add-on that does not support `{current}` **before** the control plane rollback |
| Self-managed components (matrix) | You are responsible. Reinstall the previous version if it no longer works |

**Steps (within 7 days):**
1. If the control plane update itself failed (`describe-update` shows `Failed`), the cluster stays on `{current}`: read the error, fix the cause and try step 3 of the upgrade again. The steps below are for a cluster already on `{target}`.
2. Check the rollback readiness insights. Fix any `ERROR`:
   ```bash
   aws eks list-insights --cluster-name petclinic-{env} --region eu-central-1 --filter '{"categories":["ROLLBACK_READINESS"]}' --query 'insights[].[name,insightStatus.status]' --output table
   ```
3. Roll the managed node group back first (nodes may not be newer than the control plane):
   ```bash
   aws eks update-nodegroup-version --cluster-name petclinic-{env} --nodegroup-name petclinic-{env}-nodes --kubernetes-version {current} --region eu-central-1
   ```
4. Downgrade every EKS managed add-on whose version does not support `{current}` (`kube-proxy` shown):
   ```bash
   aws eks update-addon --cluster-name petclinic-{env} --addon-name kube-proxy --addon-version {previous-addon-version} --region eu-central-1
   ```
5. Roll back the control plane:
   ```bash
   aws eks update-cluster-version --name petclinic-{env} --kubernetes-version {current} --region eu-central-1
   ```
   Follow it with `aws eks describe-update --name petclinic-{env} --update-id {update-id} --region eu-central-1` until `Successful`.
6. Karpenter nodes: after the rollback, Karpenter detects drift again and replaces its nodes with the `{current}` AMI. Watch `kubectl get nodeclaims -o wide`.
7. Put Terraform back in line: set `cluster_version` back to `{current}` and `addon_versions` back to the previous values (`git revert` of the upgrade commit), then plan. The plan must show **no changes**:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   ```

**After 7 days (no rollback possible):** fix forward on `{target}`: fix or upgrade the failing workload or component (check the vendor release notes in the [matrix](#add-on-compatibility-matrix)). As a last resort for dev, the cluster can be rebuilt on `{current}` (EKS destroy needs approval, see the safety hooks).

**Verify:**
- `aws eks describe-cluster --name petclinic-{env} --region eu-central-1 --query 'cluster.[version,status]'` shows `{current}` and `ACTIVE`.
- `kubectl get nodes` shows every node `Ready` on `{current}`, and `kubectl get pods -A` is healthy.
- The step 7 plan shows no changes.

**Rollback:**
- Not applicable. If the rollback fails, stop and fix forward on `{target}`.

---

## ECR

Images are built from the application repo (`../spring-petclinic-microservices`, read-only) and pushed to `{account}.dkr.ecr.eu-central-1.amazonaws.com/petclinic-{env}/{service}:{tag}`. The tag is the app repo's 7-character commit SHA, never `latest`. EKS nodes are Graviton (t4g), so every image must be `linux/arm64`. After the first push, CI builds and pushes new images (E-10).

### Procedure: Build and push the initial images

**When:** First deployment of an environment (no images in ECR yet), or to rebuild by hand when CI is unavailable
**Who:** An IAM principal with ECR push rights on `petclinic-{env}/*`; Docker Desktop (or dockerd + buildx), JDK 17+, AWS CLI v2
**Time:** 10-20 minutes (first Maven run downloads dependencies)

`scripts/build-push-images.sh` clones the app repo at its current `HEAD` into a temporary folder, builds the 8 JARs with Maven (`clean package`, no `buildDocker` profile), then runs `docker buildx build --platform linux/arm64 --provenance=false --sbom=false --push` for each service (attestations off, so ECR gets one plain arm64 manifest instead of an index with extra untagged entries) with the shared `docker/Dockerfile`. It checks every pushed image in ECR (tag present, architecture `arm64`) and deletes the temporary folder. Uncommitted changes in the app repo are not built. On exit it runs `docker logout` for the registry, which also ends any other ECR login on this machine.

**Steps:**
1. One time per machine, on x86 only: check that buildx can build ARM64.
   ```bash
   docker buildx inspect --bootstrap | grep -i platforms
   ```
   If `linux/arm64` is missing, register QEMU emulation (privileged container, changes only the Docker VM; repeat after a Docker Desktop reset):
   ```bash
   docker run --privileged --rm tonistiigi/binfmt --install arm64
   ```
2. Make sure the app repo HEAD is the commit you want to ship (the script builds HEAD and warns about uncommitted changes):
   ```bash
   git -C ../spring-petclinic-microservices log -1 --format='%h %s'
   ```
3. Build and push all 8 services (`dev` shown; `--env prod` for prod):
   ```bash
   ./scripts/build-push-images.sh --env dev
   ```
   Options: `--services api-gateway,vets-service` (subset), `--run-tests` (run unit tests), `--force` (dev only: overwrite a tag that already exists). Re-running skips services whose tag is already in ECR.

**Verify:**
- Set the tag printed by the script (example value shown), then check all 8 repositories have it:
  ```bash
  TAG=37ca5c6
  for s in config-server discovery-server api-gateway customers-service visits-service vets-service genai-service admin-server; do aws ecr describe-images --region eu-central-1 --repository-name petclinic-dev/$s --image-ids imageTag=$TAG --query 'imageDetails[0].[repositoryName,imageTags[0],imagePushedAt]' --output text; done
  ```
- Each image is ARM64 (log in first with `./scripts/ecr-login.sh`):
  ```bash
  ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
  for s in config-server discovery-server api-gateway customers-service visits-service vets-service genai-service admin-server; do printf '%-18s ' $s; docker buildx imagetools inspect $ACCOUNT_ID.dkr.ecr.eu-central-1.amazonaws.com/petclinic-dev/$s:$TAG --format '{{.Image.OS}}/{{.Image.Architecture}}'; done
  ```
  Every line ends in `linux/arm64`.
- Scan-on-push results (the scan is asynchronous: wait until the status is `COMPLETE`):
  ```bash
  aws ecr describe-images --region eu-central-1 --repository-name petclinic-dev/api-gateway --image-ids imageTag=$TAG --query 'imageDetails[0].imageScanStatus.status' --output text
  aws ecr describe-image-scan-findings --region eu-central-1 --repository-name petclinic-dev/api-gateway --image-id imageTag=$TAG --query 'imageScanFindings.findingSeverityCounts'
  ```

**Rollback:**
- Dev (MUTABLE): delete a bad image with `aws ecr batch-delete-image --region eu-central-1 --repository-name petclinic-dev/{service} --image-ids imageTag={tag}`, or fix the code, commit, and re-run (new SHA = new tag).
- Prod (IMMUTABLE): tags cannot be overwritten. Push a new commit (new tag) and point Helm values at it.

---

## Secrets (External Secrets Operator)

Secret values live only in AWS Secrets Manager under `petclinic/{env}/...`, encrypted with the AWS-managed `aws/secretsmanager` key. `petclinic/{env}/rds-credentials` is created by `terraform/modules/rds/`, and `petclinic/{env}/openai-api-key` by `terraform/modules/secrets/` (value from `TF_VAR_openai_api_key`). The External Secrets Operator (ESO) runs in the `external-secrets` namespace as the service account `external-secrets-sa`. That account assumes the IRSA role `petclinic-{env}-eso-role` (`terraform/modules/eks/`), which may only `GetSecretValue`/`DescribeSecret` on `petclinic/{env}/*`. The `ClusterSecretStore` `aws-secrets-manager` (`k8s/base/external-secrets/cluster-secret-store.yaml`) points ESO at Secrets Manager. Each `ExternalSecret` in `k8s/base/external-secrets/` then creates a Kubernetes Secret and refreshes it every hour.

### Procedure: Install the External Secrets Operator

**When:** First setup of a cluster, or after the cluster was recreated
**Who:** A cluster admin; kubectl, helm and terraform installed; the environment applied (EKS and `module.eks.aws_iam_role.eso`)
**Time:** 5 minutes

ESO is installed with `kubectl apply`: the CRDs come from the ESO release bundle, and the controller manifests are rendered from the pinned Helm chart with `helm template`. Helm itself keeps no release in the cluster.

**Steps:**
1. Point kubectl at the cluster (see [Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster)). Set the ESO version and read the IRSA role ARN (`dev` shown; use `prod` for prod):
   ```bash
   ESO_VERSION=2.15.0
   ROLE_ARN=$(cd terraform/environments/dev && terraform output -raw eks_eso_role_arn)
   echo "$ROLE_ARN"
   ```
2. Create the namespace and apply the CRDs (server-side, because the CRDs are too large for a client-side apply):
   ```bash
   kubectl create namespace external-secrets
   kubectl apply --server-side -f "https://raw.githubusercontent.com/external-secrets/external-secrets/v${ESO_VERSION}/deploy/crds/bundle.yaml"
   ```
3. Render the controller, webhook and cert controller, then apply them. The service account `external-secrets-sa` gets the IRSA annotation:
   ```bash
   helm repo add external-secrets https://charts.external-secrets.io
   helm repo update external-secrets
   helm template external-secrets external-secrets/external-secrets --version "$ESO_VERSION" --namespace external-secrets --set installCRDs=false --set serviceAccount.name=external-secrets-sa --set-string "serviceAccount.annotations.eks\.amazonaws\.com/role-arn=${ROLE_ARN}" | kubectl apply -n external-secrets -f -
   kubectl rollout status deployment -n external-secrets --timeout=5m
   ```
4. Create the ClusterSecretStore:
   ```bash
   kubectl apply -f k8s/base/external-secrets/cluster-secret-store.yaml
   ```

**Verify:**
- `kubectl get pods -n external-secrets` shows the `external-secrets`, `external-secrets-webhook` and `external-secrets-cert-controller` pods `Running`.
- `kubectl get sa external-secrets-sa -n external-secrets -o jsonpath='{.metadata.annotations}'` shows the `eks.amazonaws.com/role-arn` annotation.
- `kubectl get clustersecretstore aws-secrets-manager` shows `STATUS Valid` and `READY True`.

**Rollback:**
- Delete what step 3 applied: re-run the same `helm template ... |` command with `kubectl delete -n external-secrets -f -`, then `kubectl delete clustersecretstore aws-secrets-manager`. Existing Kubernetes Secrets stay; they just stop refreshing.

### Procedure: Add a new secret

**When:** A service needs a new secret value (API key, password, token)
**Who:** Someone allowed to run `terraform apply` for the environment, plus kubectl access to the cluster
**Time:** 15 minutes

**Steps:**
1. Add the secret to `terraform/modules/secrets/`. Name it `petclinic/{env}/{name}` so the ESO role can read it. Use an `aws_secretsmanager_secret` plus an `aws_secretsmanager_secret_version`, a `sensitive = true` variable for the value (no default), and an ARN output. Pass the variable through `terraform/environments/{env}/main.tf` and `variables.tf` the same way as `openai_api_key`.
2. Set the value only as an environment variable, never in a file:
   ```bash
   export TF_VAR_{variable_name}='{value}'
   ```
3. Plan and apply. The plan should show only the new `aws_secretsmanager_secret` and `aws_secretsmanager_secret_version`:
   ```bash
   (cd terraform/environments/dev && terraform plan -out plan.out)
   (cd terraform/environments/dev && terraform apply plan.out)
   ```
4. Copy `k8s/base/external-secrets/openai-api-key.yaml` to `k8s/base/external-secrets/{name}.yaml`. Change `metadata.name`, the `app.kubernetes.io/name` label, `target.name`, `data[].secretKey` (the key name the app reads) and `data[].remoteRef.key` (`petclinic/{env}/{name}`). For a JSON secret, add `remoteRef.property` per key, as `rds-credentials.yaml` does.
5. Apply it:
   ```bash
   kubectl apply -f k8s/base/external-secrets/{name}.yaml
   ```

**Verify:**
- `kubectl get externalsecret {name} -n petclinic-{env}` shows `STATUS SecretSynced` and `READY True`.
- `kubectl get secret {name} -n petclinic-{env}` exists. List its key names without printing the values:
  ```bash
  kubectl get secret {name} -n petclinic-{env} -o go-template='{{range $k, $v := .data}}{{$k}}{{"\n"}}{{end}}'
  ```

**Rollback:**
- `kubectl delete externalsecret {name} -n petclinic-{env}` (this also deletes the Kubernetes Secret it owns). Then remove the resources from `terraform/modules/secrets/`, plan and apply.

---

## CI (GitHub Actions OIDC)

GitHub Actions in the application repo fork gets short-lived AWS credentials through OIDC federation: no access keys are stored anywhere. Terraform lives in `terraform/modules/github-oidc/` and is called once, from `terraform/environments/dev/`, because an AWS account can have only one `token.actions.githubusercontent.com` provider.

| Item | Value |
|------|-------|
| OIDC provider | `token.actions.githubusercontent.com`, audience `sts.amazonaws.com` |
| IAM role | `petclinic-github-actions-role` |
| Trust | `sts:AssumeRoleWithWebIdentity`, `sub` = `{prefix}:ref:refs/heads/main` (StringEquals, no wildcards). `{prefix}` is variable `github_app_sub_prefix` in `terraform/environments/dev/variables.tf`. Newer repos use the immutable-ID format `repo:{owner}@{owner_id}/spring-petclinic-microservices@{repo_id}`; older repos use `repo:{owner}/spring-petclinic-microservices` |
| Permissions | `ecr:GetAuthorizationToken` (AWS only accepts `Resource "*"` for it), plus `ecr:BatchCheckLayerAvailability`, `ecr:BatchGetImage`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload`, `ecr:PutImage` on the 8 `petclinic-dev/*` repositories. `ecr:BatchGetImage` is needed for Docker's manifest check (`HEAD /v2/{repo}/manifests/{digest}`) during push; without it the push fails with 403 Forbidden |

### Procedure: Configure OIDC federation for GitHub Actions

**When:** First CI setup, or after the role or the app repo fork changes
**Who:** Someone allowed to run `terraform apply` for dev, and an admin of the application repo fork on GitHub
**Time:** 15 minutes

**Steps:**
1. Check that `github_app_repository` in `terraform/environments/dev/variables.tf` matches the fork's remote:
   ```bash
   git -C ../spring-petclinic-microservices remote get-url origin
   ```
   Then set `github_app_sub_prefix` to the exact `sub` prefix GitHub sends for that repo. Newer repos send the immutable-ID format `repo:{owner}@{owner_id}/{repo}@{repo_id}`, so a trust policy built from `{owner}/{repo}` alone fails with `Not authorized to perform sts:AssumeRoleWithWebIdentity`. Look it up in this order and do not guess the IDs:
   - The repo's OIDC subject settings (`use_immutable_subject`, `sub_claim_prefix`):
     ```bash
     gh api /repos/{owner}/spring-petclinic-microservices/actions/oidc/customization/sub
     ```
   - The `sub` of a failed (`AccessDenied`) role assumption in CloudTrail. Run the workflow once, then read `userIdentity.userName`. This is the value GitHub really sent:
     ```bash
     aws cloudtrail lookup-events --region eu-central-1 --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRoleWithWebIdentity --max-results 20 --query "Events[].CloudTrailEvent" --output text | grep -o '"userName":"repo:[^"]*"'
     ```
   - The owner and repo IDs from the public GitHub API (`.id` in each response; unauthenticated calls are rate-limited):
     ```bash
     curl -s https://api.github.com/users/{owner}
     curl -s https://api.github.com/repos/{owner}/spring-petclinic-microservices
     ```
2. Plan and apply dev. The plan should add `aws_iam_openid_connect_provider.github`, `aws_iam_role.github_actions` and `aws_iam_role_policy.ecr_push` under `module.github_oidc`:
   ```bash
   (cd terraform/environments/dev && terraform plan -out plan.out)
   (cd terraform/environments/dev && terraform apply plan.out)
   ```
3. Read the role ARN:
   ```bash
   (cd terraform/environments/dev && terraform output -raw github_actions_role_arn)
   ```
4. Set the non-sensitive values as GitHub repository variables in the application repo fork:
   ```bash
   gh variable set AWS_REGION     --body eu-central-1 -R {owner}/spring-petclinic-microservices
   gh variable set AWS_ACCOUNT_ID --body "$(aws sts get-caller-identity --query Account --output text)" -R {owner}/spring-petclinic-microservices
   gh variable set PLATFORM_REPO  --body {owner}/petclinic-platform -R {owner}/spring-petclinic-microservices
   ```
5. Set the two GitHub Secrets (`gh` asks for each value, so nothing lands in shell history):
   ```bash
   gh secret set AWS_ROLE_ARN        -R {owner}/spring-petclinic-microservices
   gh secret set PLATFORM_REPO_TOKEN -R {owner}/spring-petclinic-microservices
   ```
   Values: the ARN from step 3, and a fine-grained PAT, created by hand under GitHub → Settings → Developer settings, with **Contents: Read and write** on `{owner}/petclinic-platform` only. `build-push.yml` uses it to send the `app-image-built` dispatch.
6. In the workflow, request an OIDC token and assume the role:
   ```yaml
   permissions:
     id-token: write
     contents: read
   steps:
     - uses: aws-actions/configure-aws-credentials@v4
       with:
         role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
         aws-region: ${{ vars.AWS_REGION }}
   ```

**Verify:**
- The trust policy `sub` is exactly `{prefix}:ref:refs/heads/main` (same as the CloudTrail value), and the action is `sts:AssumeRoleWithWebIdentity`:
  ```bash
  aws iam get-role --role-name petclinic-github-actions-role --query Role.AssumeRolePolicyDocument
  ```
- `gh variable list -R {owner}/spring-petclinic-microservices` shows `AWS_REGION`, `AWS_ACCOUNT_ID` and `PLATFORM_REPO`.
- `gh secret list -R {owner}/spring-petclinic-microservices` shows `AWS_ROLE_ARN` and `PLATFORM_REPO_TOKEN`.
- A workflow run on `main` passes the `configure-aws-credentials` step. A run from any other branch or repo fails with `Not authorized to perform sts:AssumeRoleWithWebIdentity`.

**Rollback:**
- Remove the `github_oidc` module block from `terraform/environments/dev/main.tf` (and its outputs), then plan and apply. Delete the variables with `gh variable delete {name} -R {owner}/spring-petclinic-microservices` and the secrets with `gh secret delete {name} -R {owner}/spring-petclinic-microservices`.

---

## CI (Trivy image scanning)

`build-push.yml` in the application repo fork calls the reusable `.github/workflows/ecr-build-push.yml` once per changed service. After the Maven build, and before the push to ECR, Trivy scans the local image twice:

| Scan | Result | Effect |
|------|--------|--------|
| CRITICAL | `trivy-critical-{service}.txt` (table) | Any finding fails the job (`exit-code: "1"`). The tag and push steps don't run, and no `app-image-built` dispatch is sent |
| HIGH | `trivy-high-{service}.json` | Never blocks. The job shows a `Trivy HIGH ({service})` warning listing the CVE IDs |

Both files are uploaded as the artifact `trivy-results-{service}-{sha}` (kept 30 days), even when the job fails. Accepted CVEs are listed in `.trivyignore` at the root of the application repo; both scans read it.

### Procedure: Review Trivy scan results

**When:** A `Build {service}` job failed at "Trivy scan — CRITICAL", or shows a Trivy HIGH warning
**Who:** Developer or platform engineer with read access to the application repo fork
**Time:** 10 minutes

**Steps:**
1. Find the run:
   ```bash
   gh run list -R {owner}/spring-petclinic-microservices --workflow build-push.yml --limit 5
   ```
2. Download the scan results of that run:
   ```bash
   gh run download {run-id} -R {owner}/spring-petclinic-microservices --pattern 'trivy-results-*' --dir trivy-results
   ```
3. Read the CRITICAL table (CVE, package, installed version, fixed version):
   ```bash
   cat trivy-results/trivy-results-{service}-{sha}/trivy-critical-{service}.txt
   ```
4. List the HIGH findings:
   ```bash
   jq -r '.Results[]?.Vulnerabilities[]? | [.VulnerabilityID, .PkgName, .InstalledVersion, (.FixedVersion // "no fix")] | @tsv' trivy-results/trivy-results-{service}-{sha}/trivy-high-{service}.json
   ```
5. Decide what to do with each CRITICAL CVE:
   - **Fixed version exists in a Maven dependency:** upgrade the dependency in the app, push to `main`, and the pipeline runs again.
   - **Fixed version exists in the base image (`eclipse-temurin:17`):** re-run the job (`gh run rerun {run-id} --failed -R {owner}/spring-petclinic-microservices`). The build pulls the latest patched base image.
   - **No fix, or not exploitable here:** accept it with the next procedure.

**Verify:**
- After the fix, the `Build {service}` job passes "Trivy scan — CRITICAL" and the image `petclinic-dev/{service}:{sha}` is in ECR:
  ```bash
  aws ecr describe-images --repository-name petclinic-dev/{service} --image-ids imageTag={sha} --region eu-central-1
  ```

**Rollback:**
- Nothing to undo: reviewing changes nothing.

### Procedure: Accept a CVE in the Trivy allowlist

**When:** A CRITICAL CVE has no fix, or is reviewed and judged not exploitable in this platform
**Who:** Platform engineer, with sign-off from the team lead (an accepted CVE ships to the cluster)
**Time:** 15 minutes

**Steps:**
1. In the application repo fork, add the CVE ID to `.trivyignore` with a comment above it saying why it is accepted, when to re-check it, and the Jira ticket:
   ```
   # CVE-YYYY-NNNNN: no fix in eclipse-temurin:17 as of YYYY-MM-DD; not reachable (no XML parsing).
   # Re-evaluate: when the base image ships a fix. Ref: PETPLAT-xxx
   CVE-YYYY-NNNNN
   ```
2. Commit and push to `main`:
   ```bash
   git -C ../spring-petclinic-microservices add .trivyignore
   git -C ../spring-petclinic-microservices commit -m "PETPLAT-xxx: accept CVE-YYYY-NNNNN in Trivy allowlist"
   git -C ../spring-petclinic-microservices push origin main
   ```
3. `.trivyignore` is outside the service folders, so `dorny/paths-filter` builds nothing for this push. Re-running the failed run doesn't help either: it checks out the old commit, without the new `.trivyignore`. The allowlist applies from the next push that changes `spring-petclinic-{service}/`. To rebuild now, put the `.trivyignore` change in the same commit as a change to that service's folder.

**Verify:**
- "Trivy scan — CRITICAL" passes for the service, and the CVE no longer appears in `trivy-critical-{service}.txt`.

**Rollback:**
- Delete the line (and its comment) from `.trivyignore`, commit and push. The next build blocks on the CVE again.

---

## ArgoCD (GitOps)

ArgoCD **v3.6.6** runs in the `argocd` namespace and deploys the Helm chart from the `main` branch of this repository. There is one Application per service per environment (16 total). The repository is public, so ArgoCD needs no Git credential.

| Environment | Applications | Sync | Current state |
|-------------|--------------|------|---------------|
| Dev | `{service}-dev` | Automatic (prune + self-heal) | Synced / Healthy |
| Prod | `{service}-prod` | Manual | OutOfSync / Missing. **Do not sync** until prod infrastructure exists |

### Procedure: Install ArgoCD

**When:** First setup of a cluster, or after the cluster was recreated
**Who:** A cluster admin (see [Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster))
**Time:** 15 minutes

**Before you start:** the `petclinic-dev` namespace exists, both ExternalSecrets show `SecretSynced` (see [Install the External Secrets Operator](#procedure-install-the-external-secrets-operator)), and the images are in ECR. ArgoCD adds about 7 pods, so dev uses 4 nodes (`eks_node_desired_size = 4`).

**Steps:**
1. Create the namespace first, then install ArgoCD. `--server-side` is needed because some CRDs are too large for a client-side apply:
   ```bash
   kubectl apply -f k8s/argocd/install/namespace.yaml
   kubectl apply -n argocd --server-side -f k8s/argocd/install/install.yaml
   kubectl rollout status deployment -n argocd --timeout=5m
   kubectl rollout status statefulset/argocd-application-controller -n argocd --timeout=5m
   ```
2. Apply the RBAC policy **after** `install.yaml`, which ships an empty `argocd-rbac-cm`:
   ```bash
   kubectl apply -f k8s/argocd/argocd-rbac-cm.yaml
   ```
3. Apply the AppProjects **before** any Application. An Application whose project does not exist is rejected, and the projects limit apps to this repository and their own namespace (HIGH #6 security audit fix):
   ```bash
   kubectl apply -f k8s/argocd/projects/
   kubectl get appprojects -n argocd
   ```
4. Apply the dev Applications in startup order. Wait until each of the first two is `Healthy` before going on:
   ```bash
   kubectl apply -f k8s/argocd/applications/dev/config-server.yaml
   kubectl wait --for=jsonpath='{.status.health.status}'=Healthy application/config-server-dev -n argocd --timeout=5m
   kubectl apply -f k8s/argocd/applications/dev/discovery-server.yaml
   kubectl wait --for=jsonpath='{.status.health.status}'=Healthy application/discovery-server-dev -n argocd --timeout=5m
   kubectl apply -f k8s/argocd/applications/dev/
   ```
5. Apply the prod Applications. They have no automatic sync, so this deploys nothing:
   ```bash
   kubectl apply -f k8s/argocd/applications/prod/
   ```

**Verify:**
- `kubectl get pods -n argocd` shows all 7 pods `Running`.
- `kubectl get appprojects -n argocd` shows `default`, `petclinic-dev` and `petclinic-prod`.
- `kubectl get applications -n argocd` shows the 8 dev apps `Synced` / `Healthy` and the 8 prod apps `OutOfSync` / `Missing`.

**Rollback:**
- Remove one app from ArgoCD: `kubectl delete application {service}-{env} -n argocd`. The service keeps running, because the Applications have no deletion finalizer.

### Procedure: Open the UI and change the admin password

**When:** Right after installing ArgoCD, or to reset a lost admin password
**Who:** A cluster admin, with the [ArgoCD CLI](#procedure-install-the-argocd-cli-and-log-in) installed
**Time:** 10 minutes

Never write the password or its hash in a file, a ticket or Git. Run these steps in Git Bash.

**Steps:**
1. Start the port-forward and leave it running in its own terminal:
   ```bash
   kubectl port-forward svc/argocd-server -n argocd 8443:443
   ```
2. First login only: read the initial password (this prints it on your screen). Open `https://localhost:8443`, accept the self-signed certificate warning, and log in as `admin`:
   ```bash
   kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' | base64 -d; echo
   ```
3. Type the new password at a hidden prompt and turn it into a bcrypt hash. Nothing lands in the shell history:
   ```bash
   read -rs -p 'New ArgoCD password: ' PW; echo
   HASH=$(printf '%s\n' "$PW" | argocd account bcrypt 2>/dev/null | grep -o '\$2[aby]\$.*'); unset PW
   [ ${#HASH} -eq 60 ] && echo "hash OK" || echo "hash FAILED: stop here"
   ```
4. Save the hash as `admin.password` in `argocd-secret`, then restart the server:
   ```bash
   kubectl -n argocd patch secret argocd-secret -p "{\"stringData\":{\"admin.password\":\"$HASH\",\"admin.passwordMtime\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}}"
   unset HASH
   kubectl -n argocd rollout restart deployment/argocd-server
   kubectl -n argocd rollout status deployment/argocd-server --timeout=3m
   ```
5. The restart ends the port-forward. Start it again (step 1) and log in with the new password.
6. Once the new password works, delete the initial secret:
   ```bash
   kubectl -n argocd delete secret argocd-initial-admin-secret
   ```

**Verify:**
- Login as `admin` works with the new password and fails with the old one.
- `kubectl get secret argocd-initial-admin-secret -n argocd` returns `NotFound`.

**Rollback:**
- Repeat steps 3–5 to set another password. Cluster admin access is enough; the old password is not needed.

### Procedure: Install the ArgoCD CLI and log in

**When:** First time using the CLI on a Windows machine, or after an ArgoCD upgrade
**Who:** Anyone with an ArgoCD login and kubectl access
**Time:** 5 minutes

**Steps:**
1. In Git Bash, download the CLI that matches the server version into `~/bin`:
   ```bash
   mkdir -p ~/bin
   curl -fsSL -o ~/bin/argocd.exe https://github.com/argoproj/argo-cd/releases/download/v3.6.6/argocd-windows-amd64.exe
   ```
2. Compare the checksum. Both commands must print the same value:
   ```bash
   sha256sum ~/bin/argocd.exe
   curl -fsSL https://github.com/argoproj/argo-cd/releases/download/v3.6.6/cli_checksums.txt | grep windows-amd64
   ```
3. With the port-forward running, log in. The CLI asks for the password; don't pass it with `--password`:
   ```bash
   argocd login localhost:8443 --username admin --insecure
   ```
   `--insecure` accepts the self-signed certificate. Use it only through the port-forward.

**Verify:**
- `argocd version` shows `v3.6.6` for both the client and the server.
- `argocd app list` lists the 16 applications.

**Rollback:**
- `argocd logout localhost:8443`, then delete `~/bin/argocd.exe`.

### ArgoCD roles (RBAC)

Roles are defined in `k8s/argocd/argocd-rbac-cm.yaml`. Apply the file again after any change.

| Role | Who has it | View apps | Sync dev | Sync prod | Change settings |
|------|------------|-----------|----------|-----------|-----------------|
| `role:admin` (built in) | Local `admin` account | Yes | Yes | Yes | Yes |
| `role:developer` | Nobody yet | Yes | Yes | **No** | No |

`policy.default` is not set, so a user without a role sees no applications. To give someone the developer role, add `g, {user-or-group}, role:developer` to `policy.csv`.

Check the policy (a warning about `role:admin` not being found is harmless, because that role is built in):

```bash
argocd admin settings rbac can role:developer sync applications petclinic-dev/vets-service-dev --namespace argocd    # Yes
argocd admin settings rbac can role:developer sync applications petclinic-prod/vets-service-prod --namespace argocd   # No
```

**SSO is not configured.** Login through GitHub (using Dex, which ships with ArgoCD) is an optional future enhancement. GitHub teams could then be bound to `role:developer`.

### Procedure: Roll back a service with ArgoCD

**When:** A service is unhealthy after a new image tag was deployed to dev
**Who:** Anyone with push access to this repository
**Time:** 5–10 minutes

Git decides which image runs, so roll back in Git. For other methods (ArgoCD history, emergency `kubectl`), see [rollback-runbook.md](rollback-runbook.md).

**Steps:**
1. Update your clone and find the last good tag:
   ```bash
   git pull origin main
   git log -p --oneline -5 -- helm-values/{service}.yaml
   ```
2. Check that the old image is still in ECR (the lifecycle policy keeps only the newest images):
   ```bash
   aws ecr describe-images --region eu-central-1 --repository-name petclinic-dev/{service} --image-ids imageTag={old-sha} --query 'imageDetails[0].imageTags'
   ```
3. Put the old tag back, using **one** of these:
   - **One service:** set `image.tag` in `helm-values/{service}.yaml` to the old SHA, then commit:
     ```bash
     git add helm-values/{service}.yaml
     git commit -m "Roll back {service} to {old-sha}"
     ```
   - **Everything in the bot's commit:** revert it. This rolls back every service that commit changed:
     ```bash
     git revert --no-edit {commit}
     ```
4. Push. ArgoCD deploys the old image to dev at its next Git check:
   ```bash
   git push origin main
   ```

**Verify:**
- `kubectl get application {service}-dev -n argocd` shows `Synced` / `Healthy`.
- The deployment uses the old tag:
  ```bash
  kubectl get deployment {service} -n petclinic-dev -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
  ```

**Rollback:**
- Put the newer tag back the same way and push.

**Tested:** 2026-12-11 on `vets-service` in dev, `9542494` -> `6eac0e4` (commits `a22d40a` and `8fa64f0`).

### ArgoCD: deployment time and open items

| Measurement (dev) | Result | Target |
|-------------------|--------|--------|
| Git push to new pod running | About 3–5 minutes | < 10 minutes: **met** |

This was measured by hand. Most of it is waiting: by default ArgoCD checks Git about every 3 minutes. It does not include the CI build time before the tag commit.

**Not yet verified** (no prod infrastructure yet):
- Manual sync of a prod application (PETPLAT-114).
- The full prod loop: tag change -> `OutOfSync` -> manual sync -> new version running (PETPLAT-116).

## Observability (Epic 11)

### Observability: Epic 11 notes

**Dev needs 5 worker nodes with the observability stack.** This is a deviation from the spec (`docs/technical-spec.md`, EKS node group: max size 4).

| Setting (dev) | Spec | Dev now |
|---------------|------|---------|
| `eks_node_desired_size` | 2 | 5 |
| `eks_node_max_size` | 4 | 5 |

**Reason:** Too many pods: zipkin Pending on 4 nodes. With the 8 services, the platform add-ons and the observability stack applied, `kubectl describe pod -n tracing -l app.kubernetes.io/name=zipkin` showed `0/4 nodes are available: 4 Too many pods`. Each t4g.small node has a small max-pods limit, so 4 nodes ran out of pod slots.

The values are set in the local, gitignored `terraform/environments/dev/terraform.tfvars` and applied with a targeted plan:

```bash
(cd terraform/environments/dev && TF_VAR_openai_api_key="$(aws secretsmanager get-secret-value --region eu-central-1 --secret-id petclinic/dev/openai-api-key --query SecretString --output text)" terraform plan -target=module.eks -out plan.out)
(cd terraform/environments/dev && terraform apply plan.out)
```

Expected plan: `0 to add, 1 to change, 0 to destroy` (node group `scaling_config` updated in place).

**Verify:**
- `kubectl get nodes` lists 5 nodes `Ready`.
- `kubectl get pods -n tracing` shows the zipkin pod `Running`.

## Network Policies (PETPLAT-67)

The NetworkPolicies are in `k8s/base/network-policies/`: shared rules in `common/`, and one Kustomize overlay per environment (`dev/`, `prod/`) that sets the namespace and the VPC CIDR (dev `10.0.0.0/16`, prod `10.1.0.0/16`). They are enforced by the AWS VPC CNI network policy agent (`enableNetworkPolicy` on the `vpc-cni` add-on, `terraform/modules/eks/`). They are not part of the Helm chart, so ArgoCD does not manage them: apply them with `kubectl`.

| Policy | Allows |
|--------|--------|
| `default-deny-ingress` | Nothing (blocks all ingress to every pod in the namespace) |
| `allow-config-server` | 8888 from all pods in the namespace |
| `allow-discovery-server` | 8761 from all pods in the namespace |
| `allow-api-gateway` | 8080 from the VPC CIDR (ALB, `target-type: ip`), Prometheus and admin-server |
| `allow-domain-services` | 8081-8084 from api-gateway, admin-server and Prometheus |
| `allow-genai-to-customers-vets` | customers-service 8081 and vets-service 8083 from genai-service |
| `allow-admin-server` | 9090 from all pods in the namespace (internal only) |
| `allow-egress` | Same namespace (any port), DNS 53, RDS 3306 (VPC CIDR), HTTPS 443, Zipkin 9411 |

Kubelet liveness and readiness probes are not affected: the VPC CNI agent always allows traffic from the pod's own node. `kubectl port-forward` is not affected either.

### Procedure: Apply the NetworkPolicies

**When:** After the `petclinic-{env}` namespace and services are deployed, or after the cluster was recreated
**Who:** A cluster admin (see [Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster))
**Time:** 5 minutes

**Steps:**
1. Check that the network policy agent runs (2 containers per `aws-node` pod):
   ```bash
   kubectl get pods -n kube-system -l k8s-app=aws-node
   ```
2. Preview, then apply the policies for the environment:
   ```bash
   kubectl diff -k k8s/base/network-policies/{env}
   kubectl apply -k k8s/base/network-policies/{env}
   ```

**Verify:**
- `kubectl get networkpolicy -n petclinic-{env}` lists 8 policies.
- `kubectl get policyendpoints -n petclinic-{env}` lists one PolicyEndpoint per policy (the agent has picked them up).
- `kubectl get pods -n petclinic-{env}` shows every pod `Running` and `READY` (probes still pass).
- The app still loads through the ALB: `curl -s -o /dev/null -w '%{http_code}\n' https://petclinic-dev.{domain}/` returns `200` (dev).
- A pod that is not api-gateway cannot reach a domain service (times out):
  ```bash
  kubectl run np-test -n petclinic-{env} --rm -it --restart=Never --image=busybox:1.36 -- wget -qO- -T 3 http://customers-service:8081/actuator/health
  ```
- Prometheus targets are still `UP` (`kubectl port-forward -n monitoring svc/prometheus 9090:9090`, then open http://localhost:9090/targets), and new traces still appear in Zipkin.

**Rollback:**
- See [Remove the NetworkPolicies quickly](#procedure-remove-the-networkpolicies-quickly).

### Procedure: Remove the NetworkPolicies quickly

**When:** Something breaks after applying the policies (pods not `READY`, timeouts between services, `502` from the ALB)
**Who:** A cluster admin
**Time:** 1 minute

**Steps:**
1. Remove all policies for the environment. With no policy left, all traffic is allowed again (VPC CNI standard mode):
   ```bash
   kubectl delete -k k8s/base/network-policies/{env}
   ```
   If the folder is not at hand, delete them by namespace:
   ```bash
   kubectl delete networkpolicy --all -n petclinic-{env}
   ```
2. Or remove only the policy you suspect, for example egress:
   ```bash
   kubectl delete networkpolicy allow-egress -n petclinic-{env}
   ```

**Verify:**
- `kubectl get networkpolicy -n petclinic-{env}` returns `No resources found`.
- `kubectl get pods -n petclinic-{env}` shows every pod `READY` again.

**Rollback:**
- Re-apply with `kubectl apply -k k8s/base/network-policies/{env}` once the cause is fixed.

## Resource Quotas (PETPLAT-89)

The ResourceQuota and LimitRange are in `k8s/base/resource-quotas/`: shared manifests in `common/`, and one Kustomize overlay per environment (`dev/`, `prod/`) that sets the namespace. Dev and prod use the same values (spec "Resource Quotas"). They are not part of the Helm chart, so ArgoCD does not manage them: apply them with `kubectl`.

| Object | Name | Values |
|--------|------|--------|
| ResourceQuota | `petclinic-quota` | `requests.cpu: 4`, `requests.memory: 4Gi`, `pods: 30` |
| LimitRange | `petclinic-container-defaults` | Containers that set none get requests `100m` / `128Mi` and limits `500m` / `512Mi` |

The 8 services set their own requests and limits in the chart, so the LimitRange only affects pods created another way (for example `kubectl run` test pods). A container that sets a limit but no request gets request = its own limit, not the default.

Deviations (user-approved 2026-12-16), also noted in the manifests:
- **Spec values, not the AC examples:** the AC numbers (dev 8 CPU / 16Gi, prod 32 CPU / 64Gi / 80 pods) are only "e.g."; both environments use the spec's 4 CPU / 4Gi / 30 pods.
- **Requests, not limits:** the quota counts `requests.*`. The limits of the 8 services alone are 4500m CPU in dev and 8000m CPU / 7Gi in prod at normal replica counts, so a `limits.*` quota of 4 / 4Gi would block normal deployments.
- **LimitRange CPU defaults:** CLAUDE.md gives only memory (128Mi / 512Mi). The CPU defaults (100m / 500m) come from the chart (`helm/petclinic-service/values.yaml`); they are needed because the quota counts `requests.cpu` and rejects pods without one.
- **Known prod edge case:** totals from `helm template` of all 8 services:

  | Case | Pods | requests.cpu | requests.memory | Fits |
  |------|------|--------------|-----------------|------|
  | Dev, normal (1 replica each) | 8 | 900m | 1Gi | Yes |
  | Dev, all 8 rolling out at once | 16 | 1800m | 2Gi | Yes |
  | Prod, normal | 14 | 1600m | 1.75Gi | Yes |
  | Prod, every HPA at max | 26 | 3200m | 3.25Gi | Yes |
  | Prod, every HPA at max + one rollout (api-gateway, the largest) | 28 | 3600m | 3.5Gi | Yes |
  | Prod, every HPA at max + all 8 rolling out at once | 35 | 4300m | 4.375Gi | **No** |

  In the last case pods over the quota are refused: rollouts stall (the default rolling update never removes a pod before its replacement is ready, so no service goes down) and the HPA cannot scale up until the rollouts finish. Accepted because the spec sizes the quota to the nodes (2x t4g.small, 4 vCPU / 4 GiB in total), which could not schedule that case anyway. Avoid syncing all 8 prod Applications at once while the HPAs are near max.

### Procedure: Apply the ResourceQuota and LimitRange

**When:** After the `petclinic-{env}` namespace exists, or after the cluster was recreated
**Who:** A cluster admin (see [Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster))
**Time:** 5 minutes

**Steps:**
1. Preview, then apply for the environment:
   ```bash
   kubectl diff -k k8s/base/resource-quotas/{env}
   kubectl apply -k k8s/base/resource-quotas/{env}
   ```
   A quota does not evict running pods; it only checks pods created from now on.

**Verify:**
- `kubectl get resourcequota,limitrange -n petclinic-{env}` lists `petclinic-quota` and `petclinic-container-defaults`.
- `kubectl describe resourcequota petclinic-quota -n petclinic-{env}` shows `Used` below `Hard` (dev about 8 pods / 900m / 1Gi, prod about 14 pods / 1600m / 1792Mi, more if HPAs have scaled up).
- A pod without resources gets the defaults (AC "pod without resource requests gets default applied"):
  ```bash
  kubectl run lr-test -n petclinic-{env} --restart=Never --image=busybox:1.36 -- sleep 30
  kubectl get pod lr-test -n petclinic-{env} -o jsonpath='{.spec.containers[0].resources}{"\n"}'
  kubectl delete pod lr-test -n petclinic-{env}
  ```
  Expected: `{"limits":{"cpu":"500m","memory":"512Mi"},"requests":{"cpu":"100m","memory":"128Mi"}}`.
- A rollout still completes, for example in dev: `argocd app sync api-gateway-dev`, then `kubectl rollout status deployment/api-gateway -n petclinic-dev`.

**Rollback:**
- See [Remove the ResourceQuota and LimitRange quickly](#procedure-remove-the-resourcequota-and-limitrange-quickly).

### Procedure: Remove the ResourceQuota and LimitRange quickly

**When:** Pods are refused with `exceeded quota` (in `kubectl get events -n petclinic-{env}` or the ReplicaSet events), a rollout or HPA scale-up is stuck, or the LimitRange gives a pod the wrong resources
**Who:** A cluster admin
**Time:** 1 minute

**Steps:**
1. Remove both for the environment:
   ```bash
   kubectl delete -k k8s/base/resource-quotas/{env}
   ```
   If the folder is not at hand, delete them by name:
   ```bash
   kubectl delete resourcequota petclinic-quota -n petclinic-{env}
   kubectl delete limitrange petclinic-container-defaults -n petclinic-{env}
   ```
2. Or remove only the quota and keep the defaults (`kubectl delete resourcequota petclinic-quota -n petclinic-{env}`). Stuck rollouts and scale-ups continue on their own within a minute.

**Verify:**
- `kubectl get resourcequota,limitrange -n petclinic-{env}` returns `No resources found`.
- `kubectl get deploy -n petclinic-{env}` shows every Deployment with `READY` equal to its desired replicas.

**Rollback:**
- Re-apply with `kubectl apply -k k8s/base/resource-quotas/{env}` once the cause is fixed. Pods that already run keep their resources; removing the LimitRange does not change them.

## Pod Security (PETPLAT-101)

**PSA mode** (labels on `petclinic-dev` and `petclinic-prod` in `k8s/base/namespaces.yaml`, spec "Pod Security Admission"):

| Mode | Level | Effect |
|------|-------|--------|
| `enforce` | `baseline` | A pod that breaks baseline (privileged, host namespaces or ports, `hostPath`, added capabilities beyond the default set ...) is rejected |
| `warn` | `restricted` | `kubectl` and ArgoCD show a warning for a pod that breaks restricted; the pod is still created |
| `audit` | `restricted` | Such a pod is recorded in the API server audit log (EKS log type `audit`, CloudWatch log group `/aws/eks/petclinic-{env}/cluster`) |

**Why baseline and not restricted:** baseline is the spec's value. The 8 services already meet restricted (see below), so `warn`/`audit` stay quiet for them. Enforcing restricted would also reject the ad-hoc test pods this runbook uses (`kubectl run ... --image=busybox:1.36` for the NetworkPolicy and LimitRange checks run as root without a securityContext) and any debug pod, while adding no protection for the services. `warn` and `audit` show anything that would break restricted, so the switch can be made later with evidence.

**securityContext** (chart defaults in `helm/petclinic-service/values.yaml`, used by every Deployment, main and init containers; the same in `k8s/base/*/deployment.yaml`):

| Setting | Value | Note |
|---------|-------|------|
| Pod `runAsNonRoot` / `runAsUser` / `fsGroup` | `true` / `1000` / `1000` | Spec |
| Pod `seccompProfile` | `RuntimeDefault` | Needed for restricted |
| Container `allowPrivilegeEscalation` | `false` | Spec |
| Container `capabilities` | drop `ALL`, add nothing | All ports are 8080-9090, so `NET_BIND_SERVICE` is not needed |
| Container `privileged` | not set (false) | |
| Container `readOnlyRootFilesystem` | `false` | **Justified exception:** the AC asks for `true` "where possible"; the spec sets `false` because Spring Boot writes to `/tmp` (Tomcat work directories, multipart uploads, caches). Neither baseline nor restricted requires it. |

### Procedure: Verify pod security

**When:** After the namespaces and services are deployed, after a change to `namespaces.yaml` or the chart's securityContext
**Who:** A cluster admin (see [Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster))
**Time:** 10 minutes

**Steps:**
1. Apply the namespaces (adds the `audit` label to existing namespaces; running pods are not affected):
   ```bash
   kubectl diff -f k8s/base/namespaces.yaml
   kubectl apply -f k8s/base/namespaces.yaml
   ```

**Verify:**
- The three labels are set:
  ```bash
  kubectl get ns petclinic-{env} -o jsonpath='{.metadata.labels}{"\n"}' | tr ',' '\n' | grep pod-security
  ```
  Expected: `enforce` `baseline`, `warn` `restricted`, `audit` `restricted`.
- All pods start with the constraints (AC "pods start successfully"): `kubectl get pods -n petclinic-{env}` shows every pod `Running` and `READY`, or run `./scripts/smoke-test.sh petclinic-{env}`.
- The running pods would also pass restricted. This changes nothing (server-side dry run) and prints a warning per pod that would break it; expected: no warnings:
  ```bash
  kubectl label --dry-run=server --overwrite ns petclinic-{env} pod-security.kubernetes.io/enforce=restricted
  ```
- The pods run as UID 1000 with the securityContext from the chart:
  ```bash
  kubectl exec -n petclinic-{env} deploy/customers-service -- id
  kubectl get pod -n petclinic-{env} -l app.kubernetes.io/name=customers-service -o jsonpath='{.items[0].spec.securityContext}{"\n"}{.items[0].spec.containers[0].securityContext}{"\n"}'
  ```
- Baseline is enforced: a privileged pod is rejected with `violates PodSecurity "baseline:latest": privileged`:
  ```bash
  kubectl run psa-test -n petclinic-{env} --restart=Never --image=busybox:1.36 \
    --overrides='{"spec":{"containers":[{"name":"psa-test","image":"busybox:1.36","securityContext":{"privileged":true}}]}}'
  ```
- Restricted is warned about: a plain `kubectl run` pod is created, with a `Warning: would violate PodSecurity "restricted:latest"` line. Delete it afterwards:
  ```bash
  kubectl run psa-warn -n petclinic-{env} --restart=Never --image=busybox:1.36 -- sleep 30
  kubectl delete pod psa-warn -n petclinic-{env}
  ```
- Restricted is audited: in CloudWatch Logs Insights on `/aws/eks/petclinic-{env}/cluster`, the `psa-warn` pod shows up a few minutes later:
  ```
  fields @timestamp, objectRef.namespace, objectRef.name, annotations.pod-security.kubernetes.io/audit-violations
  | filter ispresent(annotations.pod-security.kubernetes.io/audit-violations)
  | sort @timestamp desc
  ```

**Rollback:**
- The `audit` and `warn` labels never block anything. If `enforce: baseline` blocks a needed pod, remove that label for the namespace (`kubectl label ns petclinic-{env} pod-security.kubernetes.io/enforce-`), fix the pod, then re-apply `k8s/base/namespaces.yaml`.

---

## Day-2 Operations (PETPLAT-78)

Rolling back a deployment is in [rollback-runbook.md](rollback-runbook.md). Upgrading the EKS version is in [EKS Version Upgrades](#eks-version-upgrades). Running Terraform plan and apply safely is in [terraform-ops.md](terraform-ops.md): set `TF_VAR_openai_api_key` first ([§2](terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key)), always `plan -out plan.out` then `apply plan.out`.

The 8 services run in `petclinic-{env}`. `{service}` is one of `config-server`, `discovery-server`, `api-gateway`, `customers-service`, `visits-service`, `vets-service`, `genai-service`, `admin-server`.

### Procedure: Restart a service

**When:** A service must re-read something it only reads at startup (a Secret, a config-server change), or it is stuck but not crashing
**Who:** A cluster admin (see [Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster))
**Time:** 2–5 minutes per service

**Steps:**
1. Restart the Deployment:
   ```bash
   kubectl rollout restart deployment/{service} -n petclinic-{env}
   ```
   Expected output: `deployment.apps/{service} restarted`
2. Wait for the new pods:
   ```bash
   kubectl rollout status deployment/{service} -n petclinic-{env} --timeout=5m
   ```
   Expected output: `deployment "{service}" successfully rolled out`

To restart everything, follow the startup order: `config-server`, then `discovery-server`, then the other 6 in one command. The init containers of the other services wait for the first two.

**Verify:**
- The pods are new (low `AGE`) and `READY 1/1`:
  ```bash
  kubectl get pods -n petclinic-{env} -l app.kubernetes.io/name={service}
  ```
- `./scripts/smoke-test.sh petclinic-{env}` exits `0`.

**Rollback:**
- Not needed: a restart changes no spec. If the new pods do not become Ready, follow the [Incident Playbook](incident-playbook.md) (CrashLoopBackOff, Eureka or database scenarios).

### Procedure: Scale a service

**When:** A service needs more or fewer replicas, or the prod autoscaling range must change
**Who:** A cluster admin; for the permanent change, someone who can push to `main` (and sync prod in ArgoCD)
**Time:** 5–10 minutes

Replicas are set in Git and deployed by ArgoCD. The `helm-values` keys are in [helm-guide.md §5](helm-guide.md#5-how-to-change-resources-replicas-or-environment-variables).

| Env | Replicas | HPA |
|-----|----------|-----|
| dev | `replicaCount: 1` for all services (`helm-values/dev.yaml`) | **None** (`autoscaling` disabled) |
| prod | `services.<name>.replicaCount` in `helm-values/prod.yaml` | api-gateway 2–6; customers-, visits-, vets-service 2–4; genai-service 1–3; target 70 % CPU. config-server, discovery-server, admin-server have no HPA. |

**Steps (manual, permanent):**
1. Change the replica count in `helm-values/dev.yaml` (`replicaCount`, all dev services) or `helm-values/prod.yaml` (`services.<name>.replicaCount`).
2. Render it to check:
   ```bash
   scripts/validate-helm.sh --service {service}
   ```
   Expected: every release renders without errors.
3. Commit and push to `main`. Dev auto-syncs. For prod, sync by hand:
   ```bash
   argocd app sync {service}-prod
   ```

**Steps (manual, temporary):** `kubectl scale` works only where ArgoCD does not undo it at once. In dev, self-heal sets the replicas back to Git within seconds. In prod it lasts until the next sync. Do not use it on a service with an HPA: the HPA overrides it.
```bash
kubectl scale deployment/{service} -n petclinic-prod --replicas=3
```
Expected output: `deployment.apps/{service} scaled`

**Steps (HPA, prod only):**
1. Change `services.<name>.autoscaling.minReplicas`, `maxReplicas` or `targetCPUUtilizationPercentage` in `helm-values/prod.yaml`, then do steps 2–3 above.
2. Check the HPA (needs Metrics Server, `kubectl top pods -n petclinic-prod` must work):
   ```bash
   kubectl get hpa -n petclinic-prod
   ```
   Expected: one line per HPA service with `TARGETS cpu: <n>%/70%`, and `MINPODS`/`MAXPODS` as set. `<unknown>` in `TARGETS` means Metrics Server is missing or not ready.

**Verify:**
- `kubectl get deployment {service} -n petclinic-{env}` shows `READY` as the new count, for example `3/3`.
- New pods that stay `Pending` mean the cluster or the namespace quota is full: check `kubectl describe pod` (Karpenter adds nodes; see the "Node not ready" scenario in the [Incident Playbook](incident-playbook.md) for "Too many pods", and [Resource Quotas](#resource-quotas-petplat-89)).

**Rollback:**
- Revert the commit (`git revert`), push, and sync prod.

### Procedure: Access logs

**When:** Debugging a service, or looking for errors after a deploy
**Who:** A cluster admin
**Time:** 5 minutes

**Steps (kubectl, live logs):**
1. Last lines of one service:
   ```bash
   kubectl logs deployment/{service} -n petclinic-{env} --tail=100
   ```
   Expected: Spring Boot log lines with timestamps. With more than one replica, this shows one pod; for all pods:
   ```bash
   kubectl logs -n petclinic-{env} -l app.kubernetes.io/name={service} --prefix --tail=50
   ```
2. Follow live (`Ctrl+C` to stop):
   ```bash
   kubectl logs deployment/{service} -n petclinic-{env} -f
   ```
3. Logs of the previous, crashed container:
   ```bash
   kubectl logs deployment/{service} -n petclinic-{env} --previous
   ```
   `previous terminated container ... not found` means the container has not restarted.

**Steps (Loki in Grafana Explore, all pods, searchable):** Loki keeps logs 7 days in dev. FluentBit adds the labels `namespace`, `pod` and `container`.
1. Start the port-forward and leave it running, then open `http://localhost:3000` and log in (the admin login is in the Secret `grafana-admin`, see [onboarding.md §3.2](onboarding.md#32-check-the-dashboards)):
   ```bash
   kubectl port-forward -n monitoring svc/grafana 3000:3000
   ```
2. Open **Explore**, choose the **Loki** data source, set the time range, and run:
   ```logql
   {namespace="petclinic-{env}", container="{service}"} |= "ERROR"
   ```
   Expected: the matching log lines, newest first.

**Verify:**
- Loki receives logs from the namespace (the list includes `petclinic-{env}`):
  ```bash
  kubectl get --raw /api/v1/namespaces/monitoring/services/loki/proxy/loki/api/v1/label/namespace/values
  ```

**Rollback:**
- Not applicable (read-only). Stop the port-forward with `Ctrl+C`.

### Procedure: Connect to RDS via a debug pod

**When:** Inspect the data or check the database credentials
**Who:** A cluster admin; `jq` installed
**Time:** 5 minutes

RDS accepts 3306 only from the EKS node security group, so the client runs as a pod in the cluster. Run it in `petclinic-{env}`: the `allow-egress` NetworkPolicy allows 3306 to the VPC CIDR and DNS to CoreDNS, and the pod needs no ingress. The username and password come from the Secret `rds-credentials` and are never printed or passed on the command line.

**Steps:**
1. Get the endpoint:
   ```bash
   RDS_HOST="$(aws rds describe-db-instances --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --query 'DBInstances[0].Endpoint.Address' --output text)"
   echo "$RDS_HOST"
   ```
   Expected: `petclinic-{env}-mysql.<id>.eu-central-1.rds.amazonaws.com`
2. Build the pod spec and start the client. The container writes the credentials to a client config file and starts `mysql` with it:
   ```bash
   OVERRIDES="$(jq -n --arg host "$RDS_HOST" '{spec:{containers:[{name:"debug",image:"mysql:8",stdin:true,tty:true,
     command:["sh","-c","printf \"[client]\\nuser=%s\\npassword=%s\\n\" \"$DB_USER\" \"$DB_PASS\" > /tmp/my.cnf && exec mysql --defaults-extra-file=/tmp/my.cnf -h \"$RDS_HOST\" petclinic"],
     env:[{name:"RDS_HOST",value:$host},
          {name:"DB_USER",valueFrom:{secretKeyRef:{name:"rds-credentials",key:"username"}}},
          {name:"DB_PASS",valueFrom:{secretKeyRef:{name:"rds-credentials",key:"password"}}}]}]}}')"
   kubectl run -it --rm debug -n petclinic-{env} --image=mysql:8 --restart=Never --overrides="$OVERRIDES"
   ```
   Expected: a `Warning: would violate PodSecurity "restricted:latest"` line (the namespace only warns at `restricted`), then the `mysql>` prompt.
3. Query read-only unless a change is intended:
   ```sql
   SHOW TABLES;
   SELECT COUNT(*) FROM owners;
   ```
   Expected: 7 tables (`owners`, `pets`, `types`, `vets`, `specialties`, `vet_specialties`, `visits`).
4. Leave with `exit`. Expected: `pod "debug" deleted`.

If the prompt never comes, or `mysql` reports `Can't connect`, follow the "Database connection failures" scenario in the [Incident Playbook](incident-playbook.md) (RDS stopped, security group, NetworkPolicy).

**Verify:**
- The pod is gone: `kubectl get pod debug -n petclinic-{env}` returns `NotFound`.

**Rollback:**
- If the pod was left behind (for example the terminal closed): `kubectl delete pod debug -n petclinic-{env}`.

### Procedure: Rotate a secret

**When:** A secret may be exposed, or on the team's rotation schedule
**Who:** Someone allowed to run `terraform apply` for the environment, and a cluster admin
**Time:** 15 minutes

Both secrets are written by Terraform, so rotate them through Terraform. A value changed in the console or with `aws secretsmanager put-secret-value` is overwritten by the next apply. ESO copies Secrets Manager into Kubernetes every hour (`refreshInterval: 1h`), and the services read the Secret only at startup, so every rotation ends with a force-sync and a restart.

| Secret (Secrets Manager) | Kubernetes Secret | Written by | Used by |
|--------------------------|-------------------|-----------|---------|
| `petclinic/{env}/rds-credentials` | `rds-credentials` | `terraform/modules/rds/` (`random_password.master`) | customers-service, visits-service, vets-service |
| `petclinic/{env}/openai-api-key` | `openai-api-key` | `terraform/modules/secrets/` (`var.openai_api_key`) | genai-service |

**Steps (RDS master password):**
1. Set `TF_VAR_openai_api_key` with the usual method and check it ([terraform-ops.md §2](terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key)).
2. Plan a new password:
   ```bash
   (cd terraform/environments/{env} && terraform plan -target=module.rds -replace=module.rds.random_password.master -out plan.out)
   ```
   Expected: `module.rds.random_password.master` replaced, `module.rds.aws_db_instance.main` **updated in-place** (`~`, the password), and the secret version updated. **Stop** if `aws_db_instance.main` shows `-/+` (replacement).
3. Apply, then wait until RDS is available again:
   ```bash
   (cd terraform/environments/{env} && terraform apply plan.out)
   aws rds wait db-instance-available --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql
   ```
   From here until step 5, new database connections from the running pods fail; open connections keep working.
4. Force ESO to sync now:
   ```bash
   kubectl annotate externalsecret rds-credentials -n petclinic-{env} force-sync="$(date +%s)" --overwrite
   kubectl get externalsecret rds-credentials -n petclinic-{env}
   ```
   Expected: `externalsecret.external-secrets.io/rds-credentials annotated`, then `STATUS SecretSynced`, `READY True`.
5. Restart the three database services:
   ```bash
   kubectl rollout restart deployment/customers-service deployment/visits-service deployment/vets-service -n petclinic-{env}
   kubectl rollout status deployment/customers-service -n petclinic-{env} --timeout=5m
   kubectl rollout status deployment/visits-service -n petclinic-{env} --timeout=5m
   kubectl rollout status deployment/vets-service -n petclinic-{env} --timeout=5m
   ```

**Steps (OpenAI API key):**
1. Create a new key in the OpenAI account. Keep the old key active until step 6.
2. Set `TF_VAR_openai_api_key` to the **new** key with the hidden prompt. Do not load it from Secrets Manager: that returns the old key.
   ```bash
   read -rs -p "New OpenAI API key: " TF_VAR_openai_api_key && export TF_VAR_openai_api_key && echo
   echo "${TF_VAR_openai_api_key:0:3}"
   ```
3. Plan and apply:
   ```bash
   (cd terraform/environments/{env} && terraform plan -target=module.secrets -out plan.out)
   (cd terraform/environments/{env} && terraform apply plan.out)
   ```
   Expected plan: `0 to add, 1 to change, 0 to destroy` (`aws_secretsmanager_secret_version.openai_api_key`).
4. Force the sync, then check it:
   ```bash
   kubectl annotate externalsecret openai-api-key -n petclinic-{env} force-sync="$(date +%s)" --overwrite
   kubectl get externalsecret openai-api-key -n petclinic-{env}
   ```
   Expected: `STATUS SecretSynced`, `READY True`.
5. Restart genai-service:
   ```bash
   kubectl rollout restart deployment/genai-service -n petclinic-{env}
   kubectl rollout status deployment/genai-service -n petclinic-{env} --timeout=5m
   ```
6. After the checks below pass, revoke the old key in the OpenAI account.

**Verify:**
- `./scripts/smoke-test.sh petclinic-{env}` exits `0` (RDS reads and writes through the gateway).
- OpenAI key: the genai-service logs show no `401` since the restart (expected count `0`):
  ```bash
  kubectl logs deployment/genai-service -n petclinic-{env} --since=10m | grep -c " 401 " || true
  ```

**Rollback:**
- RDS: the old password cannot be restored. If the services fail, check the ExternalSecret is synced (step 4) and restart them again (step 5).
- OpenAI: repeat steps 2–5 with the old key, which still works until it is revoked.

### Procedure: Destroy and recreate the stack

**When:** Stop paying for an unused environment, or a disaster-recovery test
**Who:** Someone allowed to run `terraform apply` for the environment, with approval (CLAUDE.md: no destroy without approval); a cluster admin for the `kubectl` steps
**Time:** Destroy about 30 minutes; recreate about 15 minutes of Terraform plus about 1 hour of installs

**What is destroyed:** `module.eks`, `module.karpenter` and `module.rds` only. **Never `module.dns` or `module.secrets`:** a new hosted zone gets new name servers (registrar change, certificate re-validation), and destroying the secrets module loses the OpenAI key. The VPC, ECR, GitHub OIDC and budget stay; they cost nothing or little.

> **Data loss:** RDS has `skip_final_snapshot = true` (spec), so the database content is deleted. Take a manual snapshot first if it is needed: `aws rds create-db-snapshot --region eu-central-1 --db-instance-identifier petclinic-{env}-mysql --db-snapshot-identifier petclinic-{env}-manual-$(date +%Y%m%d)`.
>
> **Prod:** `rds_secret_recovery_window_days` is `30` in prod (dev: `0`). Destroying `module.rds` keeps the name `petclinic/prod/rds-credentials` reserved for 30 days, so recreating fails until the secret is restored (`aws secretsmanager restore-secret --secret-id petclinic/prod/rds-credentials --region eu-central-1`) and imported.

The `kubectl` steps come first because these resources are created by controllers in the cluster, not by Terraform. If EKS is destroyed first, they are left behind in AWS and keep costing money.

**Steps (destroy):**
1. Delete the observability workloads, then their PVCs (the EBS volumes are deleted with them; reclaim policy `Delete`):
   ```bash
   kubectl delete deployment,daemonset --all -n monitoring
   kubectl delete deployment --all -n tracing
   kubectl delete pvc --all -n monitoring
   kubectl delete pvc --all -n tracing
   kubectl get pv
   ```
   Expected: the last command prints `No resources found`.
2. Delete the Ingress, so the LB controller deletes the ALB, its target group and its security groups:
   ```bash
   kubectl delete -f k8s/base/ingress/ingress.yaml
   aws elbv2 describe-load-balancers --region eu-central-1 --query 'LoadBalancers[?contains(LoadBalancerName, `petclini`)].LoadBalancerName' --output text
   ```
   Expected: the second command prints nothing (repeat it until it does, about 30 seconds).
3. Delete the Karpenter NodePools, so Karpenter terminates its nodes:
   ```bash
   kubectl delete nodepool --all
   kubectl get nodeclaims
   ```
   Expected: `No resources found`.
4. Set `TF_VAR_openai_api_key` ([terraform-ops.md §2](terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key); a placeholder is acceptable for a destroy plan), then plan the targeted destroy:
   ```bash
   (cd terraform/environments/{env} && terraform plan -destroy -target=module.eks -target=module.karpenter -target=module.rds -out plan.out)
   ```
   Expected: only `module.eks`, `module.karpenter` and `module.rds` resources (dev on 2026-12-16: `46 to destroy`: eks 26, karpenter 14, rds 6). **Stop** if any `module.dns`, `module.secrets`, `module.vpc`, `module.ecr` or `module.github_oidc` resource is listed.
5. After review and approval, apply the saved plan:
   ```bash
   (cd terraform/environments/{env} && terraform apply plan.out)
   ```

**Verify (destroy):**
- No cluster, no database, and no leftover volumes or instances:
  ```bash
  aws eks list-clusters --region eu-central-1 --output text
  aws rds describe-db-instances --region eu-central-1 --query 'DBInstances[].DBInstanceIdentifier' --output text
  aws ec2 describe-volumes --region eu-central-1 --filters Name=status,Values=available --query 'Volumes[].VolumeId' --output text
  aws ec2 describe-instances --region eu-central-1 --filters Name=tag-key,Values=karpenter.sh/nodepool Name=instance-state-name,Values=running --query 'Reservations[].Instances[].InstanceId' --output text
  ```
  Expected: `petclinic-{env}` is not listed in the first two, and the last two print nothing.

**Steps (recreate, in bring-up order):**
1. Set `TF_VAR_openai_api_key` to the **real** key ([terraform-ops.md §2](terraform-ops.md#2-before-any-terraform-command-set-tf_var_openai_api_key)), then plan and apply the environment:
   ```bash
   (cd terraform/environments/{env} && terraform plan -out plan.out)
   (cd terraform/environments/{env} && terraform apply plan.out)
   ```
   Expected: only the destroyed modules are added (dev: 46 resources, about 15 minutes).
2. [Connect kubectl to the cluster](#procedure-connect-kubectl-to-a-cluster). `kubectl get nodes` shows the nodes `Ready`.
3. AWS Load Balancer Controller:
   ```bash
   ./scripts/install-lb-controller.sh {env}
   ```
4. External Secrets Operator: [Install the External Secrets Operator](#procedure-install-the-external-secrets-operator) (steps up to the ClusterSecretStore). Then apply the namespaces **before** the ExternalSecrets, which target `petclinic-{env}`:
   ```bash
   kubectl apply -f k8s/base/namespaces.yaml
   kubectl apply -f k8s/base/external-secrets/rds-credentials.yaml -f k8s/base/external-secrets/openai-api-key.yaml
   kubectl get externalsecret -n petclinic-{env}
   ```
   Expected: both `SecretSynced`, `READY True`.
5. Metrics Server:
   ```bash
   kubectl apply -f k8s/base/karpenter/metrics-server.yaml
   ```
6. Karpenter: check that `terraform output karpenter_role_arn` and `karpenter_queue_name` match `k8s/base/karpenter/karpenter-install.yaml`, run the `helm upgrade --install` command from that file, then apply the NodePool:
   ```bash
   kubectl apply -f k8s/base/karpenter/nodepool.yaml
   ```
7. ArgoCD and the applications: [Install ArgoCD](#procedure-install-argocd) (RBAC, AppProjects, then the Applications in startup order). Check every image tag in `helm-values/` exists in ECR first.
8. NetworkPolicies and quotas: [Apply the NetworkPolicies](#procedure-apply-the-networkpolicies), [Apply the ResourceQuota and LimitRange](#procedure-apply-the-resourcequota-and-limitrange).
9. Ingress and DNS: check that `terraform output -raw dns_certificate_arn` matches the certificate ARN in `k8s/base/ingress/ingress.yaml`, then apply the Ingress and point DNS at the new ALB:
   ```bash
   kubectl apply -f k8s/base/ingress/ingress.yaml
   kubectl get ingress api-gateway -n petclinic-{env} -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'; echo
   ```
   Set the printed hostname as `dns_alb_dns_name` in `terraform/environments/{env}/terraform.tfvars`, then:
   ```bash
   (cd terraform/environments/{env} && terraform plan -target=module.dns -out plan.out)
   (cd terraform/environments/{env} && terraform apply plan.out)
   ```
   Expected plan: `0 to add, 1 to change, 0 to destroy` (the alias record).
10. Observability: create the namespaces, then the two hand-made Secrets `grafana-admin` and `alertmanager-slack` in `monitoring` (commands in the headers of `k8s/base/observability/grafana.yaml` and `alertmanager.yaml`; never in Git), then the stack:
    ```bash
    kubectl apply -f k8s/base/observability/namespaces.yaml
    ```
    ```bash
    kubectl apply -k k8s/base/observability
    ```
    FluentBit restarts once while Loki starts; that is expected.

**Verify (recreate):**
- `./scripts/smoke-test.sh petclinic-{env}` exits `0`.
- `https://petclinic-{env}.{domain}` returns `200`, and `http://` redirects to `https://`.
- Prometheus shows 5/5 targets `UP` (`http://localhost:9090/targets` through the port-forward) and Loki receives logs ([Access logs](#procedure-access-logs), Verify).

**Rollback:**
- Destroy: recreate with the steps above.
- Recreate: if a step fails, fix it and continue from that step. Every step can be run again.

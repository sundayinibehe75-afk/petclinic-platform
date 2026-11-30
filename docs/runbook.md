# Runbook — Petclinic Platform

**Last Updated:** 2026-11-30

**Purpose:** Step-by-step procedures for day-to-day operation of the petclinic EKS platform. Run every command from the repository root.

## Table of Contents

- [EKS: Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster) (PETPLAT-14)
- [EKS: Add a user or role to a cluster](#procedure-add-a-user-or-role-to-a-cluster) (PETPLAT-14)
- [EKS: Allow your new IP on the API endpoint](#procedure-allow-your-new-ip-on-the-api-endpoint) (PETPLAT-14)
- [EKS: Upgrade managed add-on versions](#procedure-upgrade-managed-add-on-versions) (PETPLAT-84)
- [EKS: Check pod capacity (prefix delegation)](#procedure-check-pod-capacity-prefix-delegation) (PETPLAT-84)
- [RDS: Connect to the database from the cluster](#procedure-connect-to-the-database-from-the-cluster) (PETPLAT-24, PETPLAT-26)
- [RDS: Rotate the RDS master password](#procedure-rotate-the-rds-master-password) (PETPLAT-23)
- [ECR: Build and push the initial images](#procedure-build-and-push-the-initial-images) (PETPLAT-85)

---

## EKS Access

Cluster access uses **EKS access entries** (authentication mode `API_AND_CONFIG_MAP`), managed in Terraform by `terraform/modules/eks/` (`aws_eks_access_entry` + `aws_eks_access_policy_association`). The `aws-auth` ConfigMap is not used for humans. The cluster creator is **not** automatically an admin (`bootstrap_cluster_creator_admin_permissions = false`), so every admin must be listed in `eks_cluster_admin_principal_arns`.

The public API endpoint only accepts connections from an allowlist. At every `terraform plan`, Terraform detects the public IP of the machine running it (`data "http" "my_public_ip"` → checkip.amazonaws.com) and adds it as a `/32`, plus any `eks_extra_public_access_cidrs` from `terraform.tfvars`. Set `eks_auto_detect_my_ip = false` to switch detection off (for example, if a CI runner ever plans this). Nodes use the private endpoint and are not affected by the allowlist.

### Procedure: Connect kubectl to a cluster

**When:** First time using a cluster, or after the cluster was recreated
**Who:** An IAM principal listed in `eks_cluster_admin_principal_arns`, from an allowed IP (see `terraform -chdir=terraform/environments/{env} output eks_public_access_cidrs`)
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

### Procedure: Allow your new IP on the API endpoint

**When:** `kubectl` times out (`dial tcp ...:443: i/o timeout`) because your home IP changed
**Who:** Anyone with AWS CLI access for the environment (`eks:UpdateClusterConfig`); cluster access is not needed
**Time:** 2–5 minutes (EKS endpoint update)

**Steps:**
1. Run the script for the environment:
   ```bash
   ./scripts/update-eks-ip.sh dev
   ```
   It detects your current IP, keeps the extra CIDRs from `eks_extra_public_access_cidrs`, updates the cluster, and waits until the update finishes. If the allowlist is already correct, it changes nothing.
2. Optional, to also allow other CIDRs for now (these replace the Terraform extras until the next apply):
   ```bash
   ./scripts/update-eks-ip.sh dev 198.51.100.0/24
   ```

**Alternative (no script):** a normal plan/apply does the same, because the IP is detected at plan time. The plan shows an in-place update of `public_access_cidrs` on `module.eks.aws_eks_cluster.main`:
```bash
terraform -chdir=terraform/environments/dev plan -out plan.out
terraform -chdir=terraform/environments/dev apply plan.out
```

**Verify:**
- `aws eks describe-cluster --name petclinic-dev --region eu-central-1 --query cluster.resourcesVpcConfig.publicAccessCidrs` shows `<your-ip>/32`.
- `kubectl get nodes` works.
- The next `terraform plan` shows no change to `public_access_cidrs` (no drift).

**Rollback:**
- Run the script again from the previous network, or run plan/apply from there.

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

**Kubernetes version upgrades:** upgrade the control plane one minor version at a time (`cluster_version`), apply, then upgrade the add-ons to versions for the new Kubernetes version, apply again. The node group's AMI follows the cluster version on the next node group update.

**Verify:**
- `aws eks describe-addon --cluster-name petclinic-{env} --addon-name {addon} --region eu-central-1 --query 'addon.[addonVersion,status]'` shows the new version and `ACTIVE`.
- `kubectl get pods -n kube-system` shows all `coredns`, `kube-proxy`, `aws-node` and `ebs-csi-*` pods `Running`.

**Rollback:**
- Set the previous version back in `addon_versions`, then plan and apply. EKS supports downgrading an add-on to an earlier version that is compatible with the cluster's Kubernetes version.

### Procedure: Check pod capacity (prefix delegation)

**When:** Pods stay `Pending` with `Too many pods`, or after a node group is replaced
**Who:** Cluster admin (kubectl)
**Time:** 2 minutes

The `vpc-cni` add-on runs with prefix delegation (`ENABLE_PREFIX_DELEGATION=true`, `WARM_PREFIX_TARGET=1`, variable `enable_prefix_delegation`). Each ENI slot gets a `/28` block (16 pod IPs) instead of one IP. The managed node group reads this when it creates nodes and sets kubelet `maxPods` itself: t4g.small goes from 11 to 110, the EKS cap for instances with fewer than 30 vCPUs. Kubelet reserved memory is still based on the instance's default of 11 pods, so allocatable memory does not drop. With 2 GiB per node, **memory** is now the limit, not pod count.

**Steps:**
1. Check the pod limit and allocatable memory per node:
   ```bash
   kubectl get nodes -o custom-columns=NAME:.metadata.name,PODS:.status.allocatable.pods,MEMORY:.status.allocatable.memory
   ```
2. Check that prefix delegation is on:
   ```bash
   kubectl get daemonset aws-node -n kube-system -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="ENABLE_PREFIX_DELEGATION")].value}'
   ```

**Verify:**
- `PODS` shows `110` and step 2 prints `true`.
- If `PODS` still shows `11`, the nodes were created before prefix delegation was enabled. Roll the nodes with a node group update (see Rollback).

**Rollback / roll nodes:**
- Recreate nodes so EKS recalculates `maxPods`: `aws eks update-nodegroup-version --cluster-name petclinic-{env} --nodegroup-name petclinic-{env}-nodes --region eu-central-1 --force`
- To turn prefix delegation off, set `enable_prefix_delegation = false` in the module call, apply, then roll the nodes the same way.

> Prefix delegation needs free, contiguous `/28` blocks in the subnets. The `/24` public subnets hold 16 such blocks each. That is plenty for 2–4 nodes, but RDS and ALB IPs in the same subnets can fragment them over time.

---

## RDS

`petclinic-{env}-mysql` (MySQL 8.4, `terraform/modules/rds/`) sits in the public subnets but has **no public IP** (`publicly_accessible = false`). Its security group only allows 3306 from the EKS node SG, so you can only reach it from inside the cluster. TLS is required (`require_secure_transport = 1`). Credentials live in Secrets Manager as `petclinic/{env}/rds-credentials` (`{"username","password"}`). Schema initialization: see [ADR-0012](adr/0012-database-schema-initialization.md).

### Procedure: Connect to the database from the cluster

**When:** Verifying a new RDS instance (PETPLAT-26), checking that tables exist (PETPLAT-24), or debugging a service's database errors
**Who:** Cluster admin (kubectl) with `secretsmanager:GetSecretValue` on `petclinic/{env}/*`
**Time:** 5 minutes

**Steps:**
1. Get the endpoint and the username, then copy the password to the clipboard without printing it:
   ```bash
   terraform -chdir=terraform/environments/dev output -raw rds_endpoint
   aws secretsmanager get-secret-value --secret-id petclinic/dev/rds-credentials --region eu-central-1 --query SecretString --output text | jq -r .username
   aws secretsmanager get-secret-value --secret-id petclinic/dev/rds-credentials --region eu-central-1 --query SecretString --output text | jq -r .password | clip      # Windows (Git Bash); macOS: pbcopy; Linux: xclip -selection clipboard
   ```
   Never put the password on a command line (for example `mysql -p<password>`). It would show up in shell history, `ps` and the pod spec.
2. Start a throwaway MySQL client pod. It runs on a node, so it passes the RDS security group:
   ```bash
   kubectl run mysql-client --rm -it --restart=Never --image=mysql:8.4 -n default --      mysql -h <rds-endpoint> -P 3306 -u petclinic -p --ssl-mode=REQUIRED petclinic
   ```
   Enter the password when prompted. It is not stored in the pod spec.
3. Run the checks:
   ```sql
   SELECT VERSION(), @@character_set_server, @@collation_server, @@require_secure_transport;
   SHOW STATUS LIKE 'Ssl_cipher';
   SHOW TABLES;
   ```
4. Type `exit`. The pod is deleted automatically (`--rm`).

**Verify:**
- Step 3 shows `8.4.x`, `utf8mb4`, `utf8mb4_unicode_ci`, `require_secure_transport = 1`, and a non-empty `Ssl_cipher`.
- After the services have started, `SHOW TABLES;` lists 7 tables: `owners`, `pets`, `specialties`, `types`, `vet_specialties`, `vets`, `visits`.
- From your laptop, `nc -vz <rds-endpoint> 3306` times out. That is expected: there is no public IP and the SG blocks it.

**Rollback:**
- Nothing to roll back. If the pod is left behind: `kubectl delete pod mysql-client -n default`.
- Clear the clipboard afterwards (copy something else).

> **Session user:** this logs in as the RDS master user (full DDL/DML), the same user the services use (ADR-0012). Run read-only queries only.

### Procedure: Rotate the RDS master password

**When:** Suspected credential exposure, or on a schedule (no rotation Lambda yet)
**Who:** Someone allowed to run `terraform apply` for the environment
**Time:** 10 minutes, plus a pod restart

The password is **write-only** (`ephemeral "random_password"` → `password_wo` / `secret_string_wo`). It is never stored in Terraform state or plan files. Secrets Manager is its only home. Terraform generates a fresh password in memory on every run, but only *writes* it when `password_version` changes.

**Steps:**
1. Bump the version in `terraform/environments/{env}/terraform.tfvars` (for example from 1 to 2):
   ```hcl
   rds_password_version = 2
   ```
2. Plan and apply with a saved plan:
   ```bash
   terraform -chdir=terraform/environments/{env} plan -out plan.out
   terraform -chdir=terraform/environments/{env} apply plan.out
   ```
   Expect two in-place updates: `aws_db_instance.main` (`password_wo_version`) and `aws_secretsmanager_secret_version.rds` (`secret_string_wo_version`). The password itself shows as `(write-only attribute)`. RDS applies master password changes right away, even when `apply_immediately = false`.
3. Make the K8s Secret pick up the new value now, then restart the database services:
   ```bash
   kubectl annotate externalsecret rds-credentials -n petclinic-{env} force-sync=$(date +%s) --overwrite
   kubectl rollout restart deployment customers-service vets-service visits-service -n petclinic-{env}
   ```

**Verify:**
- Run "Connect to the database from the cluster" with the password from the secret. The login succeeds.
- The three services become Ready.

**Rollback:**
- If the apply failed partway, the instance and the secret can disagree. Bump `rds_password_version` again and re-apply. Both are rewritten with one new password in the same apply.

> Deleted secrets: in prod, a destroyed secret stays "scheduled for deletion" for 30 days (`rds_secret_recovery_window_days`). Re-creating prod during that window fails on the secret name until you restore it (`aws secretsmanager restore-secret --secret-id petclinic/prod/rds-credentials`) or force-delete it. Dev uses 0 days, so dev can be destroyed and recreated freely.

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

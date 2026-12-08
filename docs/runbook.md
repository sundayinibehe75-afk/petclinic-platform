# Runbook — Petclinic Platform

**Last Updated:** 2026-12-08

**Purpose:** Step-by-step procedures for day-to-day operation of the petclinic EKS platform. Run every command from the repository root.

## Table of Contents

- [EKS: Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster) (PETPLAT-14)
- [EKS: Add a user or role to a cluster](#procedure-add-a-user-or-role-to-a-cluster) (PETPLAT-14)
- [EKS: Upgrade managed add-on versions](#procedure-upgrade-managed-add-on-versions) (PETPLAT-84)
- [ECR: Build and push the initial images](#procedure-build-and-push-the-initial-images) (PETPLAT-85)
- [Secrets: Install the External Secrets Operator](#procedure-install-the-external-secrets-operator) (PETPLAT-34)
- [Secrets: Add a new secret](#procedure-add-a-new-secret) (PETPLAT-34)
- [CI: Configure OIDC federation for GitHub Actions](#procedure-configure-oidc-federation-for-github-actions) (PETPLAT-52)
- Rollback: see [rollback-runbook.md](rollback-runbook.md) (PETPLAT-54)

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

**Kubernetes version upgrades:** upgrade the control plane one minor version at a time (`cluster_version`), apply, then upgrade the add-ons to versions for the new Kubernetes version, apply again. The node group's AMI follows the cluster version on the next node group update.

**Verify:**
- `aws eks describe-addon --cluster-name petclinic-{env} --addon-name {addon} --region eu-central-1 --query 'addon.[addonVersion,status]'` shows the new version and `ACTIVE`.
- `kubectl get pods -n kube-system` shows all `coredns`, `kube-proxy`, `aws-node` and `ebs-csi-*` pods `Running`.

**Rollback:**
- Set the previous version back in `addon_versions`, then plan and apply. EKS supports downgrading an add-on to an earlier version that is compatible with the cluster's Kubernetes version.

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
| Trust | `sts:AssumeRoleWithWebIdentity`, `sub` = `repo:{owner}/spring-petclinic-microservices:ref:refs/heads/main` (variable `github_app_repository` in `terraform/environments/dev/variables.tf`) |
| Permissions | `ecr:GetAuthorizationToken` (AWS only accepts `Resource "*"` for it), plus `ecr:BatchCheckLayerAvailability`, `ecr:InitiateLayerUpload`, `ecr:UploadLayerPart`, `ecr:CompleteLayerUpload`, `ecr:PutImage` on the 8 `petclinic-dev/*` repositories |

### Procedure: Configure OIDC federation for GitHub Actions

**When:** First CI setup, or after the role or the app repo fork changes
**Who:** Someone allowed to run `terraform apply` for dev, and an admin of the application repo fork on GitHub
**Time:** 15 minutes

**Steps:**
1. Check that `github_app_repository` in `terraform/environments/dev/variables.tf` matches the fork's remote:
   ```bash
   git -C ../spring-petclinic-microservices remote get-url origin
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
4. Set the GitHub Secrets in the application repo fork (`gh` asks for each value; nothing lands in shell history):
   ```bash
   gh secret set AWS_REGION     -R {owner}/spring-petclinic-microservices
   gh secret set AWS_ROLE_ARN   -R {owner}/spring-petclinic-microservices
   gh secret set AWS_ACCOUNT_ID -R {owner}/spring-petclinic-microservices
   ```
   Values: `eu-central-1`, the ARN from step 3, and the output of `aws sts get-caller-identity --query Account --output text`.
5. In the workflow, request an OIDC token and assume the role:
   ```yaml
   permissions:
     id-token: write
     contents: read
   steps:
     - uses: aws-actions/configure-aws-credentials@v4
       with:
         role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
         aws-region: ${{ secrets.AWS_REGION }}
   ```

**Verify:**
- The trust policy shows the app repo and `refs/heads/main`, and the action is `sts:AssumeRoleWithWebIdentity`:
  ```bash
  aws iam get-role --role-name petclinic-github-actions-role --query Role.AssumeRolePolicyDocument
  ```
- `gh secret list -R {owner}/spring-petclinic-microservices` lists the three secrets.
- A workflow run on `main` passes the `configure-aws-credentials` step. A run from any other branch or repo fails with `Not authorized to perform sts:AssumeRoleWithWebIdentity`.

**Rollback:**
- Remove the `github_oidc` module block from `terraform/environments/dev/main.tf` (and its outputs), then plan and apply. Delete the secrets with `gh secret delete {name} -R {owner}/spring-petclinic-microservices`.

# ADR-0010: Secrets Manager for secrets storage

**Status:** Accepted
**Date:** 2026-11-25
**Context:**
The platform has two secrets per environment: the RDS master credentials and the OpenAI API key for `genai-service`. Secrets must never be stored in Git (CLAUDE.md security rules), so Kubernetes Secrets cannot be committed as YAML. The options were AWS Secrets Manager, SSM Parameter Store (SecureString), or a self-hosted vault.

**Decision:**
Store secrets in **AWS Secrets Manager** with the AWS-managed key `aws/secretsmanager`. Secrets are named `petclinic/{env}/...`:

- `petclinic/{env}/rds-credentials`: created by the RDS module (PETPLAT-23).
- `petclinic/{env}/openai-api-key`: created by the secrets module (`terraform/modules/secrets/`, PETPLAT-33). The value is passed with `TF_VAR_openai_api_key` and never written to a file.

The **External Secrets Operator** (ESO 2.15.0, PETPLAT-34..37) syncs them into Kubernetes Secrets through a `ClusterSecretStore` and one `ExternalSecret` per secret (`k8s/base/external-secrets/`). ESO authenticates with its own IRSA role.

**Consequences:**
- Positive: no secret in Git or in container images; fine-grained IAM; rotation support; about $0.40 per secret per month.
- Negative: secret values are still in the Terraform state (the RDS password and the OpenAI key), so the state bucket must stay encrypted and private, and local state files must be deleted (see `docs/terraform-ops.md`).
- Negative: services read the synced Secret only at startup. After a secret changes, the pods need a restart, and ESO only refreshes every hour unless forced.
- Deviation from the spec: the ExternalSecret and ClusterSecretStore manifests use API version `external-secrets.io/v1` instead of `v1beta1` (spec: ClusterSecretStore Configuration). ESO 2.15.0 no longer serves `v1beta1`.
- Deviation from the spec: the ESO IAM policy is scoped to `secret:petclinic/{env}/*` in `eu-central-1` instead of all secrets. Dev and prod share one AWS account, so without this scope the dev role could read prod secrets.

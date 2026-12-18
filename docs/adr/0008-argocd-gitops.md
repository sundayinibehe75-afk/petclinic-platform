# ADR-0008: ArgoCD for GitOps (CD)

**Status:** Accepted
**Date:** 2026-12-10
**Context:**
Something must deploy new image tags to the clusters. If CI (GitHub Actions) ran `helm upgrade` or `kubectl apply`, it would need cluster credentials, the cluster state could drift from Git without anyone noticing, and prod deploys would have no approval step inside the platform.

**Decision:**
Use **ArgoCD** (v3.6.6, `k8s/argocd/install/`, PETPLAT-112..116) as the only deployment tool. CI only pushes images and commits the new tag to `helm-values/{service}.yaml` (ADR-0005). ArgoCD watches the `main` branch of this repository and renders the Helm chart (ADR-0007) with the service and environment values files.

- One Application per service per environment: 16 in total (`k8s/argocd/applications/{dev,prod}/`).
- Dev: automatic sync with prune and self-heal.
- Prod: no automated sync; a person syncs after approval in the ArgoCD UI or CLI.
- Rollback is a `git revert` of the tag commit (`docs/rollback-runbook.md`).

**Consequences:**
- Positive: Git is the single source of truth; every deploy is a reviewed commit; drift is detected and (in dev) corrected.
- Positive: CI needs no cluster access; prod has a manual approval step.
- Negative: one more component to install, upgrade and secure in each cluster; manual `kubectl` changes are reverted in dev, which can surprise people during an incident.
- Change after the security audit (HIGH #6): the Applications use the AppProjects `petclinic-dev` and `petclinic-prod` (`k8s/argocd/projects/`) instead of `project: default` from the spec's Application template. Each project allows only its own namespace and this repository.
- The prod Applications exist but must not be synced until the prod infrastructure (ECR, RDS, secrets) has been applied.

# ADR-0005: GitHub Actions with OIDC federation

**Status:** Accepted
**Date:** 2026-12-08
**Context:**
CI must build the 8 images, scan them and push them to ECR. The application code is on GitHub. The CI system needs AWS credentials for ECR, and long-lived access keys stored in CI are a common source of leaks: they never expire and must be rotated by hand.

**Decision:**
Use **GitHub Actions** for CI only (build, Trivy scan, push, commit the new image tag to `helm-values/`), and **OIDC federation** for AWS access (`terraform/modules/github-oidc/`, PETPLAT-50..54). GitHub's OIDC provider (`token.actions.githubusercontent.com`, audience `sts.amazonaws.com`) is trusted by the IAM role `petclinic-github-actions-role`. The trust policy only accepts tokens from the application repository's `main` branch. The role can push only to the 8 `petclinic-dev/*` ECR repositories, plus `ecr:GetAuthorizationToken`, which AWS only grants on `*`. CI never deploys: ArgoCD does (ADR-0008).

**Consequences:**
- Positive: no long-lived AWS credentials anywhere; every CI token is short-lived and scoped to one repository and branch.
- Positive: least privilege. The role cannot touch Terraform state, EKS or other repositories.
- Negative: the trust policy depends on the exact `sub` claim format GitHub sends; a mismatch fails with `AccessDenied` and is not obvious to debug (see the runbook procedure "Configure OIDC federation for GitHub Actions").
- Deviation from the spec: the trust policy uses GitHub's **immutable-ID `sub` format** (`repo:{owner}@{owner-id}/{repo}@{repo-id}:ref:refs/heads/main`) instead of `repo:{org}/{repo}:ref:refs/heads/main`. The application repository's tokens carry that format (seen in CloudTrail `AccessDenied` events), so the spec format never matched.
- Deviation from the spec: the role also has **`ecr:BatchGetImage`** (spec permissions: push actions only). The Docker push checks whether the manifest already exists, and that check returned `403` without it.
- Deviation from the spec: `AWS_REGION` and `AWS_ACCOUNT_ID` are GitHub repository **variables**, not secrets (spec: GitHub Secrets). They are not sensitive. Only `AWS_ROLE_ARN` and the platform-repository token are secrets.
- The provider and role are created from the dev root only: an AWS account can have only one OIDC provider for a given URL.

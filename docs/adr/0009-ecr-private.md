# ADR-0009: ECR Private (production-correct pattern)

**Status:** Accepted
**Date:** 2026-11-25
**Context:**
The 8 images need a registry. A public registry (Docker Hub or ECR Public) would be free but publishes the images to everyone, and pulls are rate-limited. ECR Private costs about $1/month at this size (spec: ECR Cost) and uses IAM for access.

**Decision:**
Use **ECR Private** in `eu-central-1` (`terraform/modules/ecr/`, PETPLAT-18..21): 8 repositories per environment, named `petclinic-{env}/{service}`.

- Scan on push is enabled. Encryption is AES256 (AWS-managed).
- Dev tags are `MUTABLE`; prod tags are `IMMUTABLE`, so a deployed tag can never be overwritten.
- A lifecycle policy limits storage.
- Nodes pull with the `AmazonEC2ContainerRegistryReadOnly` policy. CI pushes with the OIDC role (ADR-0005).
- Images are tagged with the 7-character commit SHA, never `latest`.

**Consequences:**
- Positive: images stay private; access is controlled by IAM with no registry passwords; vulnerabilities are reported on push; prod releases are immutable.
- Negative: a small monthly cost, and every image must be built for `linux/arm64` (Graviton nodes) with `docker buildx`.
- Negative: dev keeps only the last 10 tagged images, so an old tag may expire and can no longer be rolled back to.
- Deviation from the spec: the lifecycle policy has **two rules**, as the backlog acceptance criteria ask: untagged images expire after 7 days, and the last 10 tagged images are kept. The spec has a single rule (keep the last 10 images of any status).
- Deviation from the spec: the initial manual push (`scripts/build-push-images.sh`, PETPLAT-85) uses commit-SHA tags instead of `v1.0.0`, so manual and CI images follow the same tag scheme. The backlog allows either.

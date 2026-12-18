# ADR-0007: Helm over plain K8s YAML

**Status:** Accepted
**Date:** 2026-12-07
**Context:**
ADR-0004 chose plain YAML with Kustomize. In practice the 8 services share almost the same manifests (Deployment, Service, ConfigMap, ServiceAccount, probes, init containers, security context), so every change to the common pattern had to be made 8 times. Helm is the industry-standard packaging format and is what ArgoCD deploys most naturally (ADR-0008).

**Decision:**
Use **one generic Helm chart**, `helm/petclinic-service/`, shared by all 8 services (PETPLAT-107..111). Configuration lives in values files:

- `helm-values/{service}.yaml`: per service (port, Spring profiles, env vars, secrets, init containers, image tag).
- `helm-values/{dev,prod}.yaml`: per environment (namespace, registry, RDS URL, replicas, HPA, PDB).

The service file is applied first and the environment file second. `scripts/validate-helm.sh` renders all 16 combinations; see `docs/helm-guide.md`.

**Consequences:**
- Positive: one place to change the common pattern; services differ only in small values files; CI updates a single line (`image.tag`) per service.
- Negative: templates are less transparent than raw YAML. Always check the rendered output with `helm template` before committing.
- Negative: the chart has no ConfigMap checksum annotation, so a ConfigMap change alone does not restart pods (`kubectl rollout restart` is needed).
- Deviation from the backlog: PETPLAT-109 asks for "larger resources" in prod, but `helm-values/prod.yaml` keeps the spec's per-service values (512Mi memory, 500m CPU, `api-gateway` 1000m). The spec sizes them for `t4g.small` nodes (2 GiB), and the spec takes precedence here. The reason is recorded in `helm-values/prod.yaml`.
- Supersedes ADR-0004.

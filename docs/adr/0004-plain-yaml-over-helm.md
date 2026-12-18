# ADR-0004: Plain K8s YAML over Helm

**Status:** Superseded by ADR-0007
**Date:** 2026-12-05
**Context:**
The 8 services needed Kubernetes manifests (Deployment, Service, ConfigMap, ServiceAccount) with small differences between dev and prod (namespace, replicas, image registry, RDS URL, HPAs). The options were plain YAML with Kustomize overlays, or Helm charts. Plain YAML is easier to read and review: what is in Git is exactly what is applied.

**Decision:**
Use **plain Kubernetes YAML with Kustomize** (PETPLAT-38..47): base manifests per service in `k8s/base/{service}/` and environment overlays in `k8s/overlays/dev/` and `k8s/overlays/prod/` (prod adds HPAs). Deploy with `kubectl apply -k k8s/overlays/{env}`.

**Consequences:**
- Positive: fully transparent manifests, no templating language, and `kubectl kustomize` shows the exact output.
- Negative: the 8 services repeat almost the same manifests, so a change to the common pattern must be made 8 times.
- Negative: the base files hold placeholder images, so applying `k8s/base/` directly fails (`InvalidImageName`, 2026-12-05).
- Superseded two days later by ADR-0007 (Helm), which removes the duplication and is the packaging format ArgoCD deploys (ADR-0008). The Kustomize files stay in the repo for reference; they are not what ArgoCD deploys.

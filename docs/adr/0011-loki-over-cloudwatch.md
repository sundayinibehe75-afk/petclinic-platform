# ADR-0011: In-cluster logging (Loki) over CloudWatch Logs

**Status:** Accepted
**Date:** 2026-12-11
**Context:**
Application logs from the 8 services need to be collected, searched and alerted on. The two options were CloudWatch Logs (AWS-managed, billed per GB ingested and stored, needs an IRSA role for the log shipper) and an in-cluster Loki (no AWS service, logs stored on an EBS volume). Metrics already go to an in-cluster Prometheus, and Grafana is already the dashboard tool.

**Decision:**
Use **in-cluster Loki** (`k8s/base/observability/loki.yaml`, PETPLAT-55..60) in the `monitoring` namespace:

- FluentBit runs as a DaemonSet and ships container logs to `http://loki.monitoring:3100`, labelled with `namespace`, `pod` and `container`.
- Loki runs as a single binary with filesystem storage on an EBS PersistentVolume (10Gi in dev). Retention is 7 days in dev (30 days in prod), enforced by the compactor.
- Grafana has Loki as a datasource. The log alert rules (`LogErrorSpike`, `JVMOutOfMemory`) run in the Loki ruler and go through the same Alertmanager as the Prometheus alerts.

**Consequences:**
- Positive: no CloudWatch ingestion or storage cost; FluentBit needs no IRSA role; logs, metrics and alerts are all in Grafana and Alertmanager.
- Negative: the team operates Loki: storage size, retention and upgrades. Logs are lost if the PersistentVolume is lost or the cluster is destroyed, and they are not available while the cluster is down, which is when they are needed most.
- Negative: the single binary is not highly available.
- EKS control plane logs (`api`, `audit`, `authenticator`) still go to CloudWatch Logs; EKS can only send them there.
- Deviation from the spec: the PersistentVolumeClaims set `storageClassName: gp2` explicitly. The cluster has no default StorageClass, so without it the volumes stay `Pending`.
